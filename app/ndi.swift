// Sorties NDI : « TXT-DIRECT Video » (image + son du boîtier) et « TXT-DIRECT Teletext » (page affichée).
// La bibliothèque NDI (libndi.dylib, NDI 6) est chargée à la demande : copie embarquée dans l'app,
// sinon celle du SDK ou de NDI Tools. Les structures C sont écrites octet par octet (disposition 64 bits).
import Foundation
import CoreGraphics

// MARK: - Bibliothèque

final class NDILib: @unchecked Sendable {
    static let shared = NDILib()

    typealias FnInit = @convention(c) () -> Bool
    typealias FnVersion = @convention(c) () -> UnsafePointer<CChar>?
    typealias FnCreate = @convention(c) (UnsafeRawPointer) -> OpaquePointer?
    typealias FnDestroy = @convention(c) (OpaquePointer) -> Void
    typealias FnSend = @convention(c) (OpaquePointer, UnsafeRawPointer) -> Void
    typealias FnConns = @convention(c) (OpaquePointer, UInt32) -> Int32

    private(set) var ok = false
    private(set) var path = ""
    private(set) var version = ""
    private(set) var create: FnCreate!
    private(set) var destroy: FnDestroy!
    private(set) var sendVideo: FnSend!
    private(set) var sendAudio16: FnSend!
    private(set) var connections: FnConns!

    private init() {
        var candidates: [String] = []
        if let f = Bundle.main.privateFrameworksPath { candidates.append(f + "/libndi.dylib") }
        candidates += ["/Library/NDI SDK for Apple/lib/macOS/libndi.dylib",
                       "/usr/local/lib/libndi.dylib", "/usr/local/lib/libndi.4.dylib",
                       "/Applications/NDI Launcher.app/Contents/Frameworks/libndi.dylib"]
        for c in candidates where FileManager.default.fileExists(atPath: c) {
            guard let h = dlopen(c, RTLD_NOW | RTLD_LOCAL) else { continue }
            func sym<T>(_ n: String, _ t: T.Type) -> T? { dlsym(h, n).map { unsafeBitCast($0, to: t) } }
            guard let i = sym("NDIlib_initialize", FnInit.self),
                  let cr = sym("NDIlib_send_create", FnCreate.self),
                  let de = sym("NDIlib_send_destroy", FnDestroy.self),
                  let sv = sym("NDIlib_send_send_video_v2", FnSend.self),
                  let sa = sym("NDIlib_util_send_send_audio_interleaved_16s", FnSend.self),
                  let co = sym("NDIlib_send_get_no_connections", FnConns.self) else { dlclose(h); continue }
            guard i() else { continue }            // processeur non pris en charge
            create = cr; destroy = de; sendVideo = sv; sendAudio16 = sa; connections = co
            if let v = sym("NDIlib_version", FnVersion.self), let s = v() { version = String(cString: s) }
            path = c; ok = true
            break
        }
    }
}

/// Un émetteur NDI (une source visible sur le réseau).
final class NDISender: @unchecked Sendable {
    private let inst: OpaquePointer
    private let name: UnsafeMutablePointer<CChar>

    init?(name n: String) {
        let lib = NDILib.shared
        guard lib.ok else { return nil }
        let cname = strdup(n)!
        name = cname
        // NDIlib_send_create_t : p_ndi_name@0, p_groups@8, clock_video@16, clock_audio@17
        var desc = [UInt8](repeating: 0, count: 24)
        let created: OpaquePointer? = desc.withUnsafeMutableBytes { b in
            b.storeBytes(of: UnsafeRawPointer(cname), toByteOffset: 0, as: UnsafeRawPointer.self)
            return lib.create(b.baseAddress!)      // pas d'horloge : le rythme est celui du boîtier
        }
        guard let created else { free(cname); return nil }
        inst = created
    }
    deinit { NDILib.shared.destroy(inst); free(name) }

    var connections: Int { Int(NDILib.shared.connections(inst, 0)) }

    /// Image 8 bits/composante (BGRX ou BGRA), envoi synchrone : le tampon peut être réutilisé au retour.
    func video(_ data: UnsafeRawPointer, width: Int, height: Int, stride: Int, alpha: Bool,
               rateN: Int32, rateD: Int32, aspect: Float) {
        let fourcc: UInt32 = alpha ? 0x4152_4742 /* BGRA */ : 0x5852_4742 /* BGRX */
        var f = [UInt8](repeating: 0, count: 72)
        f.withUnsafeMutableBytes { b in
            b.storeBytes(of: Int32(width), toByteOffset: 0, as: Int32.self)
            b.storeBytes(of: Int32(height), toByteOffset: 4, as: Int32.self)
            b.storeBytes(of: fourcc, toByteOffset: 8, as: UInt32.self)
            b.storeBytes(of: rateN, toByteOffset: 12, as: Int32.self)
            b.storeBytes(of: rateD, toByteOffset: 16, as: Int32.self)
            b.storeBytes(of: aspect, toByteOffset: 20, as: Float.self)
            b.storeBytes(of: Int32(1), toByteOffset: 24, as: Int32.self)           // progressif
            b.storeBytes(of: Int64.max, toByteOffset: 32, as: Int64.self)          // timecode synthétisé
            b.storeBytes(of: data, toByteOffset: 40, as: UnsafeRawPointer.self)
            b.storeBytes(of: Int32(stride), toByteOffset: 48, as: Int32.self)
            NDILib.shared.sendVideo(inst, b.baseAddress!)
        }
    }

    /// Son PCM 16 bits entrelacé.
    func audio(_ data: UnsafeRawPointer, samples: Int, rate: Int = 48000, channels: Int = 2) {
        var f = [UInt8](repeating: 0, count: 40)
        f.withUnsafeMutableBytes { b in
            b.storeBytes(of: Int32(rate), toByteOffset: 0, as: Int32.self)
            b.storeBytes(of: Int32(channels), toByteOffset: 4, as: Int32.self)
            b.storeBytes(of: Int32(samples), toByteOffset: 8, as: Int32.self)
            b.storeBytes(of: Int64.max, toByteOffset: 16, as: Int64.self)
            b.storeBytes(of: Int32(0), toByteOffset: 24, as: Int32.self)           // niveau de référence 0 dB
            b.storeBytes(of: data, toByteOffset: 32, as: UnsafeRawPointer.self)
            NDILib.shared.sendAudio16(inst, b.baseAddress!)
        }
    }
}

// MARK: - Sortie vidéo (image + son lus dans la mémoire partagée du module de capture)

final class NDIVideoOutput: @unchecked Sendable {
    static let width = 720, height = 576          // trame 1 (720 × 288) doublée ligne à ligne
    private let sender: NDISender
    private let lock = NSLock()
    private var _source: LivePreview?
    private var thread: Thread?
    private var running = true
    private var frame: UnsafeMutableRawPointer
    private var audioBuf = [Int16](repeating: 0, count: 48000 * 2)

    init?(name: String) {
        guard let s = NDISender(name: name) else { return nil }
        sender = s
        frame = .allocate(byteCount: Self.width * Self.height * 4, alignment: 64)
        clearFrame()
        let t = Thread { [weak self] in self?.loop() }
        t.name = "NDI vidéo"; t.qualityOfService = .userInteractive
        thread = t
        t.start()
    }

    var source: LivePreview? {
        get { lock.lock(); defer { lock.unlock() }; return _source }
        set { lock.lock(); _source = newValue; lock.unlock() }
    }
    var connections: Int { sender.connections }

    func stop() { lock.lock(); running = false; lock.unlock() }
    private var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    deinit { frame.deallocate() }

    private func clearFrame() {
        let px = frame.bindMemory(to: UInt32.self, capacity: Self.width * Self.height)
        for i in 0..<(Self.width * Self.height) { px[i] = 0xFF00_0000 }    // noir opaque (BGRA little-endian)
    }

    private func loop() {
        var shown: UInt64 = 0
        var aread: UInt64 = 0
        var current: LivePreview?
        var lastIdle = Date.distantPast
        while isRunning {
            let src = source
            if src !== current {                         // nouvelle capture (ou fin)
                current = src; shown = 0; aread = src?.awrite ?? 0
                clearFrame()
            }
            guard let live = current, live.alive else {
                // pas de capture : image noire 5 fois par seconde, la source reste visible
                if Date().timeIntervalSince(lastIdle) >= 0.2 {
                    lastIdle = Date()
                    sender.video(frame, width: Self.width, height: Self.height, stride: Self.width * 4,
                                 alpha: false, rateN: 5, rateD: 1, aspect: 4.0 / 3.0)
                }
                Thread.sleep(forTimeInterval: 0.02)
                continue
            }
            let s = live.vseq
            if s == shown || s == 0 { Thread.sleep(forTimeInterval: 0.004); continue }
            shown = s
            sendAudio(live, &aread)
            copyFrame(live, seq: s)
            sender.video(frame, width: Self.width, height: Self.height, stride: Self.width * 4,
                         alpha: false, rateN: 25, rateD: 1, aspect: 4.0 / 3.0)
        }
    }

    /// Image 720 × 288 BGRA → 720 × 576, chaque ligne dupliquée (le module ne publie que la trame 1).
    private func copyFrame(_ live: LivePreview, seq: UInt64) {
        let w = min(live.vw, Self.width), h = min(live.vh, Self.height / 2)
        let src = live.base + 4096 + Int(seq % UInt64(live.nslots)) * live.slotBytes
        let rowIn = live.vw * 4, rowOut = Self.width * 4
        for y in 0..<h {
            let s = src + y * rowIn
            memcpy(frame + (2 * y) * rowOut, s, w * 4)
            memcpy(frame + (2 * y + 1) * rowOut, s, w * 4)
        }
    }

    /// Son arrivé depuis l'image précédente (anneau S16LE 48 kHz stéréo).
    private func sendAudio(_ live: LivePreview, _ aread: inout UInt64) {
        let acap = UInt64(live.acap)
        let w = live.awrite
        if w < aread || w - aread > acap / 2 { aread = w >= 48000 * 4 / 25 ? (w - 48000 * 4 / 25) & ~3 : 0 }
        var bytes = Int((w - aread) & ~3)
        bytes = min(bytes, audioBuf.count * 2)
        guard bytes > 0 else { return }
        let ring = live.base + live.aoffset
        audioBuf.withUnsafeMutableBytes { out in
            let off = Int(aread % acap)
            let first = min(bytes, Int(acap) - off)
            memcpy(out.baseAddress!, ring + off, first)
            if first < bytes { memcpy(out.baseAddress! + first, ring, bytes - first) }
            sender.audio(out.baseAddress!, samples: bytes / 4)
        }
        aread += UInt64(bytes)
    }
}

// MARK: - Sortie télétexte (page affichée dans l'app)

final class NDITeletextOutput: @unchecked Sendable {
    static let width = 1440, height = 1080        // 4:3, s'intègre tel quel dans une scène 1080p
    private let sender: NDISender
    private let queue = DispatchQueue(label: "NDI télétexte", qos: .userInitiated)
    private let ctx: CGContext
    private var lastCells: [[TTCell]]?
    private var lastKey = ""

    init?(name: String) {
        guard let s = NDISender(name: name),
              let c = CGContext(data: nil, width: Self.width, height: Self.height, bitsPerComponent: 8,
                                bytesPerRow: Self.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        sender = s; ctx = c
        // y vers le bas, comme le rendu à l'écran
        ctx.translateBy(x: 0, y: CGFloat(Self.height)); ctx.scaleBy(x: 1, y: -1)
    }

    var connections: Int { sender.connections }

    /// Appelé 12,5 fois par seconde : redessine si la page a changé, puis envoie l'image.
    func push(cells: [[TTCell]]?, national: Int, reveal: Bool, flashOn: Bool, transparent: Bool) {
        queue.async { [self] in
            let key = "\(national) \(reveal) \(flashOn) \(transparent)"
            if cells != lastCells || key != lastKey {
                lastCells = cells; lastKey = key
                draw(cells, national: national, reveal: reveal, flashOn: flashOn, transparent: transparent)
            }
            guard let data = ctx.data else { return }
            sender.video(data, width: Self.width, height: Self.height, stride: ctx.bytesPerRow,
                         alpha: transparent, rateN: 25, rateD: 2, aspect: 4.0 / 3.0)
        }
    }

    private func draw(_ cells: [[TTCell]]?, national: Int, reveal: Bool, flashOn: Bool, transparent: Bool) {
        let all = CGRect(x: 0, y: 0, width: Self.width, height: Self.height)
        ctx.clear(all)
        if !transparent { ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); ctx.fill(all) }
        guard let cells else { return }
        ctx.setShouldAntialias(true)
        teletextShapes(size: all.size, cells: cells, national: national, reveal: reveal, flashOn: flashOn) { p, i in
            ctx.setFillColor(ndiPalette[i])
            ctx.addPath(p); ctx.fillPath()
        }
    }
}

private let ndiPalette: [CGColor] = (0..<8).map {
    CGColor(red: $0 & 1 != 0 ? 1 : 0, green: $0 & 2 != 0 ? 1 : 0, blue: $0 & 4 != 0 ? 1 : 0, alpha: 1)
}
