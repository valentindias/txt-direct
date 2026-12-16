// Aperçu en temps réel : vidéo 25 images/s et son, lus dans la mémoire partagée écrite par le module
// de capture (fichier temporaire projeté en mémoire, supprimé à l'arrêt). Rien n'est enregistré.
import AppKit
import SwiftUI
import AVFoundation
import QuartzCore

/// Mémoire partagée avec vgbcapture. En-tête (voir struct shm_hdr dans vgbcapture.c) :
/// magic@0 version@4 vw@8 vh@12 nslots@16 slot_bytes@20 vseq(u64)@24 arate@32 achannels@36 acap@40 aoffset@44 awrite(u64)@48
final class LivePreview: @unchecked Sendable {
    static let magic: UInt32 = 0x31445854
    let base: UnsafeMutableRawPointer
    let size: Int
    let vw, vh, nslots, slotBytes, acap, aoffset: Int

    init?(path: String) {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size > 4096 else { return nil }
        size = Int(st.st_size)
        guard let p = mmap(nil, size, PROT_READ, MAP_SHARED, fd, 0), p != MAP_FAILED else { return nil }
        base = p
        guard base.load(fromByteOffset: 0, as: UInt32.self) == LivePreview.magic else { munmap(p, size); return nil }
        vw = Int(base.load(fromByteOffset: 8, as: UInt32.self))
        vh = Int(base.load(fromByteOffset: 12, as: UInt32.self))
        nslots = Int(base.load(fromByteOffset: 16, as: UInt32.self))
        slotBytes = Int(base.load(fromByteOffset: 20, as: UInt32.self))
        acap = Int(base.load(fromByteOffset: 40, as: UInt32.self))
        aoffset = Int(base.load(fromByteOffset: 44, as: UInt32.self))
        guard vw > 0, vh > 0, nslots > 0, 4096 + nslots * slotBytes <= size, aoffset + acap <= size else { munmap(p, size); return nil }
    }
    deinit { munmap(base, size) }

    var alive: Bool { base.load(fromByteOffset: 0, as: UInt32.self) == LivePreview.magic }
    var vseq: UInt64 { base.load(fromByteOffset: 24, as: UInt64.self) }
    var awrite: UInt64 { base.load(fromByteOffset: 48, as: UInt64.self) }

    /// Copie de la dernière image publiée (BGRA), sous forme de CGImage.
    func image(seq: UInt64) -> CGImage? {
        let slot = Int(seq % UInt64(nslots))
        let data = Data(bytes: base + 4096 + slot * slotBytes, count: vw * vh * 4)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: vw, height: vh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: vw * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Lecture du son : AVAudioEngine tire les échantillons de l'anneau, avec ≈ 120 ms de marge.
/// Si la lecture prend trop de retard ou d'avance (horloges du boîtier et du Mac légèrement
/// différentes), elle se recale d'un coup.
final class LiveAudio: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private var node: AVAudioSourceNode?
    private let live: LivePreview
    private var readPos: UInt64 = 0
    private var started = false

    init(live: LivePreview) { self.live = live }

    var muted = false { didSet { engine.mainMixerNode.outputVolume = muted ? 0 : 1 } }

    func start() {
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2) else { return }
        let live = self.live
        let acap = UInt64(live.acap)
        let ring = live.base + live.aoffset
        let target: UInt64 = 48000 * 4 * 12 / 100        // 120 ms
        let maxLag: UInt64 = 48000 * 4 * 40 / 100        // au-delà de 400 ms : on se recale
        let n = AVAudioSourceNode(format: fmt) { [unowned self] isSilence, _, frameCount, ablPtr -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(ablPtr)
            guard abl.count >= 2, let l = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = abl[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let frames = Int(frameCount)
            let w = live.alive ? live.awrite : 0
            if !self.started || w < self.readPos || w - self.readPos > maxLag {
                self.readPos = w >= target ? (w - target) & ~3 : 0
                self.started = true
            }
            let avail = Int((w - self.readPos) / 4)
            let take = min(frames, avail)
            var pos = self.readPos
            for i in 0..<take {
                let off = Int(pos % acap)
                let sl = ring.load(fromByteOffset: off, as: Int16.self)
                let sr = ring.load(fromByteOffset: (off + 2) % Int(acap), as: Int16.self)
                l[i] = Float(sl) / 32768; r[i] = Float(sr) / 32768
                pos += 4
            }
            for i in take..<frames { l[i] = 0; r[i] = 0 }       // pas encore de son : silence
            self.readPos = pos
            if take == 0 { isSilence.pointee = true }
            return noErr
        }
        node = n
        engine.attach(n)
        engine.connect(n, to: engine.mainMixerNode, format: fmt)
        engine.mainMixerNode.outputVolume = muted ? 0 : 1
        try? engine.start()
    }

    func stop() {
        engine.stop()
        if let n = node { engine.detach(n) }
        node = nil
    }
}

/// Vue vidéo : un calque dont le contenu est remplacé à chaque nouvelle image (sans fondu).
struct LiveVideoView: NSViewRepresentable {
    let live: LivePreview
    func makeNSView(context: Context) -> LiveVideoNSView { LiveVideoNSView(live: live) }
    func updateNSView(_ v: LiveVideoNSView, context: Context) { v.live = live }
}

final class LiveVideoNSView: NSView {
    var live: LivePreview
    private var timer: Timer?
    private var shown: UInt64 = 0

    init(live: LivePreview) {
        self.live = live
        super.init(frame: .zero)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .resize          // 720 × 288 étiré en 4:3, comme sur un téléviseur
        layer?.magnificationFilter = .linear
        layer?.actions = ["contents": NSNull()]   // pas d'animation implicite : pas de clignotement
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate(); timer = nil
        guard window != nil else { return }
        let t = Timer(timeInterval: 1.0 / 100, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard live.alive else { return }
        let s = live.vseq
        guard s != shown, s > 0, let img = live.image(seq: s) else { return }
        shown = s
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer?.contents = img
        CATransaction.commit()
    }

    deinit { timer?.invalidate() }
}
