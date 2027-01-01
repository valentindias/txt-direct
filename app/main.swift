// TXT-DIRECT — capture des lignes VBI (télétexte) d'une source vidéo analogique, aperçu vidéo, décodage en direct
// (boîtiers à puce Conexant CX23102 : August VGB100, Hauppauge WinTV USB-Live 2, via le module natif vgbcapture) et en extraire le télétexte.
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import IOKit
import IOKit.usb

// MARK: - Constantes

let home = FileManager.default.homeDirectoryForCurrentUser
let baseDir = home.appendingPathComponent("vm/vgb100")
/// Module de capture natif (libusb) et séquences d'initialisation du boîtier, livrés dans l'app
let captureHelper = Bundle.main.url(forAuxiliaryExecutable: "vgbcapture") ?? baseDir.appendingPathComponent("native/vgbcapture")
let seqDir = Bundle.main.resourceURL.map { $0.appendingPathComponent("vgb") } ?? baseDir.appendingPathComponent("native")
let vbiFrameBytes = 51_840            // 36 lignes × 1440 échantillons
/// Décodeur vhs-teletext installé sur le Mac (décodage sur la puce graphique via OpenCL)
/// Ressources embarquées dans l'app (décodeur, rendu HTML) ; repli sur le dossier de développement.
let resDir: URL = {
    if let r = Bundle.main.resourceURL, FileManager.default.fileExists(atPath: r.appendingPathComponent("decoder/teletext").path) { return r }
    return baseDir
}()
let ttBin = FileManager.default.fileExists(atPath: resDir.appendingPathComponent("decoder/teletext").path)
    ? resDir.appendingPathComponent("decoder/teletext") : baseDir.appendingPathComponent("tt-venv/bin/teletext")
let webDir = resDir.appendingPathComponent("teletext-web")

/// Environnement des commandes : une app lancée depuis le Finder n'a pas Homebrew dans son PATH.
let toolEnvironment: [String: String] = {
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
    return env
}()

// MARK: - Langue de l'interface

enum Lang: String, CaseIterable, Identifiable {
    case fr, en, pt, es, de, it
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fr: return "Français"
        case .en: return "English"
        case .pt: return "Português"
        case .es: return "Español"
        case .de: return "Deutsch"
        case .it: return "Italiano"
        }
    }
    var locale: Locale {
        switch self {
        case .fr: return Locale(identifier: "fr_FR")
        case .en: return Locale(identifier: "en_GB")
        case .pt: return Locale(identifier: "pt_PT")
        case .es: return Locale(identifier: "es_ES")
        case .de: return Locale(identifier: "de_DE")
        case .it: return Locale(identifier: "it_IT")
        }
    }
}

/// Langue courante (mémorisée entre deux lancements)
var appLang: Lang = Lang(rawValue: UserDefaults.standard.string(forKey: "lang") ?? "")
    ?? Lang(rawValue: String((Locale.preferredLanguages.first ?? "fr").prefix(2))) ?? .en   // sinon langue du système

/// Texte dans la langue choisie : français, anglais, portugais, espagnol, allemand, italien.
func tr(_ fr: String, _ en: String, _ pt: String, _ es: String, _ de: String, _ it: String) -> String {
    // langue forcée pour ce fil (utilisé par le journal pour rédiger chaque message dans toutes les langues)
    let lang = (Thread.current.threadDictionary["trLang"] as? String).flatMap(Lang.init(rawValue:)) ?? appLang
    switch lang {
    case .fr: return fr
    case .en: return en
    case .pt: return pt
    case .es: return es
    case .de: return de
    case .it: return it
    }
}

func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

/// Lance une commande zsh (dossier des ressources de l'app), avec délai maximal. Ne bloque pas sur les processus détachés.
@discardableResult
func sh(_ cmd: String, timeout: TimeInterval = 30) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    p.arguments = ["-c", cmd]
    p.currentDirectoryURL = resDir
    p.environment = toolEnvironment
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    p.standardInput = FileHandle.nullDevice
    let lock = NSLock()
    var data = Data()
    pipe.fileHandleForReading.readabilityHandler = { h in
        let d = h.availableData
        lock.lock(); data.append(d); lock.unlock()
    }
    do { try p.run() } catch { return (-1, error.localizedDescription) }
    let deadline = Date().addingTimeInterval(timeout)
    while p.isRunning && Date() < deadline { usleep(50_000) }
    if p.isRunning {
        p.terminate(); usleep(300_000)
        if p.isRunning { kill(p.processIdentifier, SIGKILL) }
    }
    p.waitUntilExit()
    usleep(50_000)
    pipe.fileHandleForReading.readabilityHandler = nil
    lock.lock(); let out = String(decoding: data, as: UTF8.self); lock.unlock()
    return (p.terminationReason == .exit ? p.terminationStatus : -2, out)
}

func fileSize(_ url: URL) -> Int64 {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
}

func pref<T>(_ key: String, _ def: T) -> T { UserDefaults.standard.object(forKey: key) as? T ?? def }
func savePref(_ key: String, _ v: Any) { UserDefaults.standard.set(v, forKey: key) }

func formatDuration(_ t: TimeInterval) -> String {
    let s = Int(t.rounded())
    return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
}

func formatBytes(_ b: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
}

// MARK: - Détection du boîtier sur le Mac (IOKit)

struct HostDevice: Equatable {
    var present = false
    var speed: Int? = nil        // 0 low, 1 full, 2 high (USB 2.0), 3 super
    var hubs = 0                 // nombre de hubs entre le Mac et le boîtier
    var description: String {
        guard present else { return tr("Non branché", "Not connected", "Não ligado", "No conectado", "Nicht verbunden", "Non collegato") }
        var parts = [tr("Branché", "Connected", "Ligado", "Conectado", "Verbunden", "Collegato")]
        switch speed {
        case 2?: parts.append("USB 2.0 (480 Mb/s)")
        case 1?: parts.append(tr("USB 1.1 seulement — trop lent pour la capture", "USB 1.1 only — too slow for capture", "Apenas USB 1.1 — demasiado lento para a captura", "Solo USB 1.1 — demasiado lento para la captura", "Nur USB 1.1 — zu langsam für die Aufnahme", "solo USB 1.1 — troppo lento per la cattura"))
        case let s?: parts.append(tr("vitesse \(s)", "speed \(s)", "velocidade \(s)", "velocidad \(s)", "Geschwindigkeit \(s)", "velocità \(s)"))
        case nil: break
        }
        if hubs > 0 { parts.append(tr("via \(hubs) hub", "via \(hubs) hub", "via \(hubs) hub", "a través de \(hubs) hub", "über \(hubs) Hub", "tramite \(hubs) hub") + (hubs > 1 ? "s" : "")) }
        return parts.joined(separator: " · ")
    }
}

func usbMatching(_ d: CaptureDevice) -> CFMutableDictionary {
    let m = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
    m["idVendor"] = d.vendor
    m["idProduct"] = d.product
    return m as CFMutableDictionary
}

func scanHostDevice(_ d: CaptureDevice) -> HostDevice {
    var it: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, usbMatching(d), &it) == KERN_SUCCESS else { return HostDevice() }
    defer { IOObjectRelease(it) }
    let dev = IOIteratorNext(it)
    guard dev != 0 else { return HostDevice() }
    defer { IOObjectRelease(dev) }
    func prop(_ k: String) -> Int? {
        (IORegistryEntryCreateCFProperty(dev, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
    }
    var h = HostDevice(present: true)
    h.speed = prop("Device Speed")
    if let loc = prop("locationID") {
        // locationID : octet haut = bus, puis un quartet par niveau de port ; profondeur - 1 = nombre de hubs
        var depth = 0
        for i in 0..<6 where (loc >> (20 - 4 * i)) & 0xF != 0 { depth += 1 }
        h.hubs = max(0, depth - 1)
    }
    return h
}

/// Prévient à chaque branchement / débranchement d'un des boîtiers pris en charge.
final class USBWatcher {
    private var port: IONotificationPortRef?
    private var iters: [io_iterator_t] = []
    let onChange: () -> Void

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        port = IONotificationPortCreate(kIOMainPortDefault)
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let cb: IOServiceMatchingCallback = { refcon, iter in
            var o = IOIteratorNext(iter)
            while o != 0 { IOObjectRelease(o); o = IOIteratorNext(iter) }
            guard let refcon else { return }
            Unmanaged<USBWatcher>.fromOpaque(refcon).takeUnretainedValue().onChange()
        }
        for d in CaptureDevice.allCases {
            for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
                var it: io_iterator_t = 0
                IOServiceAddMatchingNotification(port, kind, usbMatching(d), cb, ctx, &it)
                drain(it)
                iters.append(it)
            }
        }
    }
    private func drain(_ it: io_iterator_t) {
        var o = IOIteratorNext(it)
        while o != 0 { IOObjectRelease(o); o = IOIteratorNext(it) }
    }
    deinit {
        for it in iters where it != 0 { IOObjectRelease(it) }
        if let port { IONotificationPortDestroy(port) }
    }
}

// MARK: - Modèle

/// Découpe un flux d'octets en lignes de texte.
final class LineBuffer: @unchecked Sendable {
    private var buf = Data()
    private let lock = NSLock()
    func append(_ d: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        buf.append(d)
        var out: [String] = []
        while let i = buf.firstIndex(of: 0x0a) {
            out.append(String(decoding: buf[buf.startIndex..<i], as: UTF8.self))
            buf.removeSubrange(buf.startIndex...i)
        }
        return out
    }
}

/// Processus fils à arrêter quand l'app se ferme.
final class ChildRegistry: @unchecked Sendable {
    static let shared = ChildRegistry()
    private let lock = NSLock()
    private var procs: [ObjectIdentifier: Process] = [:]
    func add(_ p: Process) { lock.lock(); procs[ObjectIdentifier(p)] = p; lock.unlock() }
    func remove(_ p: Process) { lock.lock(); procs[ObjectIdentifier(p)] = nil; lock.unlock() }
    func terminateAll() {
        lock.lock(); let all = Array(procs.values); lock.unlock()
        for p in all where p.isRunning { p.terminate() }
        // laisse au module de capture le temps de libérer proprement le boîtier USB
        let limit = Date().addingTimeInterval(1.5)
        while all.contains(where: { $0.isRunning }) && Date() < limit { usleep(50_000) }
    }
}

/// Façons de décoder : ligne entière (précis), puis l'ancien décodeur en secours
enum DecodeMode {
    case precise, gpu, cpu
    var arguments: [String] {
        switch self {
        case .precise: return ["-M", "viterbi"]
        case .gpu: return ["-O"]
        case .cpu: return ["-C"]
        }
    }
}

/// Décodage des lignes VBI en paquets télétexte par vhs-teletext, sur le Mac.
/// Le fichier .vbi est lu au fur et à mesure (pendant la capture, il grossit encore) et envoyé au
/// décodeur ; les paquets produits vont dans le .t42 et dans la reconstitution des pages en direct.
final class DecoderJob: @unchecked Sendable {
    let vbi: URL, t42: URL
    let store: TeletextStore
    private let lock = NSLock()
    private var _capturing: Bool
    private var _cancelled = false
    private var _sent: Int64 = 0
    private var process: Process?

    init(vbi: URL, t42: URL, store: TeletextStore, capturing: Bool) {
        self.vbi = vbi; self.t42 = t42; self.store = store; _capturing = capturing
    }

    var capturing: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _capturing }
        set { lock.lock(); _capturing = newValue; lock.unlock() }
    }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
    var sent: Int64 { lock.lock(); defer { lock.unlock() }; return _sent }

    func cancel() {
        lock.lock(); _cancelled = true; let p = process; lock.unlock()
        p?.terminate()
    }

    /// Bloquant. Renvoie nil si tout s'est bien passé, sinon un message d'erreur.
    func run(mode: DecodeMode) -> String? {
        FileManager.default.createFile(atPath: t42.path, contents: nil)
        guard let out = try? FileHandle(forWritingTo: t42), let src = try? FileHandle(forReadingFrom: vbi) else {
            return tr("impossible d'ouvrir les fichiers", "cannot open the files", "impossível abrir os ficheiros", "no se pueden abrir los archivos", "Dateien können nicht geöffnet werden", "impossibile aprire i file")
        }
        defer { try? out.close(); try? src.close() }
        let p = Process()
        p.executableURL = ttBin
        p.arguments = ["deconvolve", "-c", "cx231xx"] + mode.arguments + ["-t", "8", "--no-progress", "-"]
        p.currentDirectoryURL = resDir
        p.environment = toolEnvironment
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe
        let errLock = NSLock()
        var errData = Data()
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            errLock.lock(); errData.append(d); if errData.count > 20_000 { errData = errData.suffix(8_000) }; errLock.unlock()
        }
        do { try p.run() } catch { return tr("décodeur introuvable (\(error.localizedDescription))", "decoder not found (\(error.localizedDescription))", "descodificador não encontrado (\(error.localizedDescription))", "decodificador no encontrado (\(error.localizedDescription))", "Decoder nicht gefunden (\(error.localizedDescription))", "decodificatore non trovato (\(error.localizedDescription))") }
        ChildRegistry.shared.add(p)
        lock.lock(); process = p; _sent = 0; lock.unlock()

        // lecture des paquets produits
        let readerDone = DispatchSemaphore(value: 0)
        let store = self.store
        Thread.detachNewThread {
            let h = outPipe.fileHandleForReading
            while true {
                let d = h.availableData
                if d.isEmpty { break }
                try? out.write(contentsOf: d)
                store.feed(d)
            }
            readerDone.signal()
        }

        // envoi des lignes VBI, en suivant le fichier tant que la capture continue
        let w = inPipe.fileHandleForWriting
        func send(_ chunk: Data) -> Bool {
            do { try w.write(contentsOf: chunk) } catch { return false }
            lock.lock(); _sent += Int64(chunk.count); lock.unlock()
            return true
        }
        while !cancelled {
            let chunk = (try? src.read(upToCount: vbiFrameBytes * 10)) ?? Data()
            if !chunk.isEmpty {
                if !send(chunk) { break }
                continue
            }
            if capturing { usleep(200_000); continue }
            // capture terminée : on lit ce qui a pu être écrit en dernier, puis on s'arrête
            if let rest = try? src.readToEnd(), !rest.isEmpty { _ = send(rest) }
            break
        }
        try? w.close()
        p.waitUntilExit()
        readerDone.wait()
        errPipe.fileHandleForReading.readabilityHandler = nil
        ChildRegistry.shared.remove(p)
        lock.lock(); process = nil; lock.unlock()
        if cancelled { return tr("annulé", "cancelled", "cancelado", "cancelado", "abgebrochen", "annullato") }
        if p.terminationStatus != 0 {
            errLock.lock(); let e = String(decoding: errData, as: UTF8.self); errLock.unlock()
            let last = e.split(separator: "\n").last.map(String.init) ?? "code \(p.terminationStatus)"
            return last
        }
        return nil
    }
}

/// Boîtiers de capture pris en charge (identifiants USB ; le module vgbcapture reçoit `rawValue`
/// et prend les séquences d'initialisation du dossier Resources/vgb/<rawValue>/ s'il existe).
enum CaptureDevice: String, CaseIterable, Identifiable {
    case vgb100, usblive2
    var id: String { rawValue }
    var label: String {
        switch self {
        case .vgb100: "August VGB100"
        case .usblive2: "Hauppauge WinTV USB-Live 2"
        }
    }
    var vendor: Int { self == .vgb100 ? 0x1f4d : 0x2040 }
    var product: Int { self == .vgb100 ? 0x0102 : 0xc200 }
    var chip: String { "Conexant CX23102" }
    var usbID: String { String(format: "USB %04x:%04x", vendor, product) }
    var inputs: [CaptureInput] { [.composite, .svideo] }
    /// Pris en charge d'après le pilote Linux, pas encore essayé sur le matériel.
    var untested: Bool { self == .usblive2 }
}

/// Norme de la source, transmise au module de capture (variable VGB_STD).
enum VideoStd: String, CaseIterable, Identifiable {
    case auto, pal, secam
    var id: String { rawValue }
    var label: String { rawValue.uppercased() }
}

enum CaptureInput: Int, CaseIterable, Identifiable {
    case composite = 0, svideo = 1
    var id: Int { rawValue }
    var label: String { self == .composite ? "Composite" : tr("S-Vidéo", "S-Video", "S-Vídeo", "S-Vídeo", "S-Video", "S-Video") }
}

/// Ligne du journal, rédigée dans toutes les langues au moment où elle est écrite :
/// changer de langue retraduit tout le journal, y compris les messages déjà affichés.
struct LogLine: Identifiable {
    let id = UUID()
    let date = Date()
    let texts: [Lang: String]
    let isError: Bool
    var text: String { texts[appLang] ?? texts[.fr] ?? "" }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var lang: Lang = appLang {
        didSet {
            appLang = lang
            UserDefaults.standard.set(lang.rawValue, forKey: "lang")
            Task { @MainActor in MDTPanel.shared.languageChanged() }
        }
    }

    // Boîtier
    @Published var host = HostDevice()          // boîtier choisi, vu par le Mac
    @Published var plugged: Set<CaptureDevice> = []   // boîtiers pris en charge actuellement branchés
    @Published var deviceBusy = false           // macOS croit le boîtier encore pris par un programme arrêté
    @Published var captureReady = false         // initialisation du boîtier terminée, flux VBI en cours
    @Published var usbErrors: Int64 = 0
    private var usbWatcher: USBWatcher?

    // Capture
    @Published var captureName = AppModel.defaultName()
    @Published var outFolder: URL {
        didSet { UserDefaults.standard.set(outFolder.path, forKey: "outFolder") }
    }
    @Published var input: CaptureInput = .composite
    @Published var videoStd: VideoStd = VideoStd(rawValue: UserDefaults.standard.string(forKey: "videoStd") ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(videoStd.rawValue, forKey: "videoStd") }
    }
    @Published var limitDuration = false
    @Published var durationMinutes = 60
    @Published var autoDecode = true
    @Published var isCapturing = false
    /// Norme de la source pendant la capture : choisie (PAL, SECAM) ou détectée en mode AUTO
    @Published var sourceStd = "PAL"
    @Published var captureStart: Date?
    @Published var elapsed: TimeInterval = 0
    @Published var frames: Int64 = 0
    @Published var rate: Double = 0
    @Published var lowRateSeconds = 0
    private var captureProcess: Process?
    private var captureInput: FileHandle?
    /// Couleur de l'image : saturation (%), équilibre bleu/rouge (−50 … 50), teinte (−128 … 127)
    @Published var colorSat = UserDefaults.standard.object(forKey: "colorSat") as? Int ?? 100 { didSet { colorChanged() } }
    @Published var colorBal = UserDefaults.standard.integer(forKey: "colorBal") { didSet { colorChanged() } }
    @Published var colorHue = UserDefaults.standard.integer(forKey: "colorHue") { didSet { colorChanged() } }
    private var colorArg: String { "\(colorSat) \(colorBal) \(colorHue)" }
    private func colorChanged() {
        UserDefaults.standard.set(colorSat, forKey: "colorSat")
        UserDefaults.standard.set(colorBal, forKey: "colorBal")
        UserDefaults.standard.set(colorHue, forKey: "colorHue")
        try? captureInput?.write(contentsOf: Data("C \(colorArg)\n".utf8))
    }
    private var captureURL: URL?
    private var statsTimer: Timer?
    private var samples: [(Date, Int64)] = []
    // Aperçu éphémère du signal VBI (jamais enregistré) : une image toutes les 5 images capturées
    @Published var device = CaptureDevice(rawValue: pref("device", "vgb100")) ?? .vgb100 {
        didSet { savePref("device", device.rawValue); host = scanHostDevice(device); deviceBusy = false }
    }
    @Published var uiTab: UITab = .capture
    @Published var videoPreviewOn = UserDefaults.standard.object(forKey: "videoPreview") as? Bool ?? true {
        didSet { UserDefaults.standard.set(videoPreviewOn, forKey: "videoPreview") }
    }
    @Published var live: LivePreview?            // aperçu en temps réel (mémoire partagée avec le module)
    var liveAudio: LiveAudio?
    // Paramètres (onglet 5) et arrêt automatique (onglet Capture), mémorisés
    @Published var keepRawT42 = pref("keepRawT42", true)     { didSet { savePref("keepRawT42", keepRawT42) } }
    @Published var makeSquash = pref("makeSquash", true)     { didSet { savePref("makeSquash", makeSquash) } }
    @Published var makeHTML = pref("makeHTML", true)         { didSet { savePref("makeHTML", makeHTML) } }
    @Published var keepVBI = pref("keepVBI", true)           { didSet { savePref("keepVBI", keepVBI) } }
    @Published var startPage = pref("startPage", 0x100)      { didSet { savePref("startPage", startPage) } }
    @Published var defaultCharset = pref("defaultCharset", -1) { didSet { savePref("defaultCharset", defaultCharset); ttCharset = defaultCharset } }
    @Published var autoSubpages = pref("autoSubpages", false) { didSet { savePref("autoSubpages", autoSubpages) } }
    @Published var subpageSeconds = pref("subpageSeconds", 8) { didSet { savePref("subpageSeconds", subpageSeconds) } }
    @Published var autoStop = pref("autoStop", false)        { didSet { savePref("autoStop", autoStop) } }
    @Published var autoStopMinutes = pref("autoStopMinutes", 5) { didSet { savePref("autoStopMinutes", autoStopMinutes) } }
    private var lastPacketCount = 0
    private var lastPacketDate = Date()
    private var lastSubChange = Date()
    private var subTimer: Timer?

    // Sorties NDI (onglet Paramètres)
    @Published var ndiVideo = pref("ndiVideo", false)             { didSet { savePref("ndiVideo", ndiVideo); updateNDI() } }
    @Published var ndiTeletext = pref("ndiTeletext", false)       { didSet { savePref("ndiTeletext", ndiTeletext); updateNDI() } }
    @Published var ndiTransparent = pref("ndiTransparent", false) { didSet { savePref("ndiTransparent", ndiTransparent) } }
    @Published var ndiVideoConns = 0
    @Published var ndiTeletextConns = 0
    @Published var ndiMissing = false
    private var ndiVideoOut: NDIVideoOutput?
    private var ndiTeletextOut: NDITeletextOutput?
    private var ndiTimer: Timer?
    private var ndiTicks = 0
    private var shm: LivePreview?               // mémoire partagée de la capture en cours (aperçu et/ou NDI)

    @Published var audioMuted = UserDefaults.standard.bool(forKey: "audioMuted") {
        didSet { UserDefaults.standard.set(audioMuted, forKey: "audioMuted"); liveAudio?.muted = audioMuted }
    }
    @Published var videoErrors: Int64 = 0
    /// Mémoire partagée de l'aperçu (image courante + 2 s de son), supprimée à l'arrêt.
    let previewPath = NSTemporaryDirectory() + "txt-direct-apercu-\(ProcessInfo.processInfo.processIdentifier).shm"
    @Published var vbiPreview: NSImage?
    @Published var previewFrame: Int64 = 0
    private var previewTimer: Timer?

    // Extraction (sur le Mac, pendant ou après la capture)
    @Published var selectedVBI: URL?
    @Published var isDecoding = false
    @Published var liveDecoding = false
    @Published var decodePhase = ""
    @Published var decodeProgress: Double = 0
    @Published var decodeETA: String = ""
    @Published var decodedSeconds: Double = 0
    @Published var decodeLag: Double = 0
    @Published var packets = 0
    @Published var htmlDir: URL?
    private var job: DecoderJob?
    private var decodeTimer: Timer?
    private var decodeSamples: [(Date, Int64)] = []

    // Télétexte affiché dans l'app
    private(set) var store = TeletextStore(minSeen: 2)
    private var storeVersionShown = -1
    @Published var ttPages: [TTPageInfo] = []
    @Published var ttVersion = 0
    @Published var ttPage = pref("startPage", 0x100)
    @Published var ttSubIndex = 0
    @Published var ttEntry = ""
    @Published var ttReveal = false
    @Published var ttCharset = pref("defaultCharset", -1)   // -1 = automatique (indiqué par la chaîne)
    @Published var ttBroadcast = TTBroadcastInfo()
    @Published var ttSource = ""
    private var ttUserChose = false

    // Antiope : services extraits du fichier choisi, et signal reconnu pendant l'enregistrement ou l'extraction
    @Published var antiope: [AntiopeService] = []
    @Published var antiopeDetected = false
    @Published var showAntiope = false { didSet { if showAntiope != oldValue { screenChanged() } } }
    @Published var antiopeService = 0 { didSet { if antiopeService != oldValue && showAntiope { screenChanged() } } }
    private var antiopeJob: AntiopeJob?
    private var probing = false
    private var antiopeLive: AntiopeLive?
    /// Pages affichées avant la fin de l'extraction : elles se complètent encore.
    @Published var antiopeProvisional = false
    private var lastProbe = Date.distantPast
    /// Télétexte ou Antiope choisi à la main : l'app ne change plus d'elle-même.
    private var screenPicked = false
    private var ttTimer: Timer?
    private var keyMonitor: Any?

    // Journal
    @Published var log: [LogLine] = []
    @Published var showLog = false

    init() {
        let saved = UserDefaults.standard.string(forKey: "outFolder")
        let def = home.appendingPathComponent("Movies/Teletexte")
        outFolder = saved.map { URL(fileURLWithPath: $0) } ?? def
        try? FileManager.default.createDirectory(at: outFolder, withIntermediateDirectories: true)
        selectedVBI = latestVBI()
        if let v = selectedVBI { loadResults(for: v) }
        ttTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshTeletext() }
        }
        subTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickSubpages() }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            guard let self else { return ev }
            return MainActor.assumeIsolated { self.handleKey(ev) } ? nil : ev
        }
        plugged = Set(CaptureDevice.allCases.filter { scanHostDevice($0).present })
        if !plugged.contains(device), let other = CaptureDevice.allCases.first(where: { plugged.contains($0) }) { device = other }
        host = scanHostDevice(device)
        usbWatcher = USBWatcher { [weak self] in
            Task { @MainActor in self?.hostChanged() }
        }
        updateNDI()
    }

    /// Crée ou supprime les sources NDI selon les réglages.
    func updateNDI() {
        if ndiVideo, ndiVideoOut == nil {
            if let o = NDIVideoOutput(name: "TXT-DIRECT Video") {
                o.source = shm
                ndiVideoOut = o
                say(tr("Sortie NDI vidéo active : « TXT-DIRECT Video ».", "NDI video output on: “TXT-DIRECT Video”.", "Saída NDI de vídeo ativa: « TXT-DIRECT Video ».", "Salida NDI de vídeo activa: «TXT-DIRECT Video».", "NDI-Videoausgang aktiv: „TXT-DIRECT Video“.", "Uscita NDI video attiva: «TXT-DIRECT Video»."))
                if isCapturing && shm == nil {
                    say(tr("La vidéo NDI démarrera à la prochaine capture.", "NDI video will start with the next capture.", "O vídeo NDI começará na próxima captura.", "El vídeo NDI se iniciará con la próxima captura.", "Das NDI-Video startet mit der nächsten Aufnahme.", "Il video NDI partirà alla prossima cattura."))
                }
            } else { ndiFailed() }
        } else if !ndiVideo, let o = ndiVideoOut {
            o.stop(); ndiVideoOut = nil; ndiVideoConns = 0
        }
        if ndiTeletext, ndiTeletextOut == nil {
            if let o = NDITeletextOutput(name: "TXT-DIRECT Teletext") {
                ndiTeletextOut = o
                say(tr("Sortie NDI télétexte active : « TXT-DIRECT Teletext ».", "NDI teletext output on: “TXT-DIRECT Teletext”.", "Saída NDI de teletexto ativa: « TXT-DIRECT Teletext ».", "Salida NDI de teletexto activa: «TXT-DIRECT Teletext».", "NDI-Videotextausgang aktiv: „TXT-DIRECT Teletext“.", "Uscita NDI teletext attiva: «TXT-DIRECT Teletext»."))
            } else { ndiFailed() }
        } else if !ndiTeletext, ndiTeletextOut != nil {
            ndiTeletextOut = nil; ndiTeletextConns = 0
        }
        let needTimer = ndiVideoOut != nil || ndiTeletextOut != nil
        if needTimer, ndiTimer == nil {
            ndiTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.ndiTick() }
            }
        } else if !needTimer {
            ndiTimer?.invalidate(); ndiTimer = nil
        }
    }

    private func ndiFailed() {
        ndiMissing = !NDILib.shared.ok
        say(ndiMissing
            ? tr("Bibliothèque NDI introuvable : installe NDI Tools (ndi.video/tools).", "NDI library not found: install NDI Tools (ndi.video/tools).", "Biblioteca NDI não encontrada: instala o NDI Tools (ndi.video/tools).", "Biblioteca NDI no encontrada: instala NDI Tools (ndi.video/tools).", "NDI-Bibliothek nicht gefunden: Installiere NDI Tools (ndi.video/tools).", "Libreria NDI non trovata: installa NDI Tools (ndi.video/tools).")
            : tr("Impossible de créer la source NDI.", "Cannot create the NDI source.", "Impossível criar a fonte NDI.", "No se puede crear la fuente NDI.", "NDI-Quelle kann nicht erstellt werden.", "Impossibile creare la sorgente NDI."), error: true)
        if ndiMissing { ndiVideo = false; ndiTeletext = false }
    }

    /// 12,5 fois par seconde : envoi de la page télétexte, et chaque seconde, nombre de récepteurs.
    private func ndiTick() {
        if let o = ndiTeletextOut {
            let r = ttRender()
            let flashOn = Int(Date().timeIntervalSinceReferenceDate * 2) % 2 == 0
            o.push(cells: r?.cells, national: r?.national ?? 0, reveal: ttReveal, flashOn: flashOn, transparent: ndiTransparent)
        }
        ndiTicks += 1
        if ndiTicks % 12 == 0 {
            let v = ndiVideoOut?.connections ?? 0, t = ndiTeletextOut?.connections ?? 0
            if v != ndiVideoConns { ndiVideoConns = v }
            if t != ndiTeletextConns { ndiTeletextConns = t }
        }
    }

    /// Branchement / débranchement détecté par IOKit.
    func hostChanged() {
        // Pendant l'initialisation d'une capture, le module remet le boîtier à zéro (reset USB) :
        // il disparaît une fraction de seconde. Ce n'est pas un débranchement.
        if isCapturing && !captureReady {
            let h = scanHostDevice(device)
            if h.present { host = h }
            return
        }
        let wasPlugged = plugged
        plugged = Set(CaptureDevice.allCases.filter { scanHostDevice($0).present })
        // un autre boîtier vient d'être branché alors que celui choisi est absent : on bascule dessus
        if !isCapturing, !plugged.contains(device),
           let other = CaptureDevice.allCases.first(where: { plugged.contains($0) && !wasPlugged.contains($0) }) {
            device = other
            say(tr("Boîtier \(other.label) détecté et sélectionné.", "\(other.label) detected and selected.", "\(other.label) detetado e selecionado.", "\(other.label) detectado y seleccionado.", "\(other.label) erkannt und ausgewählt.", "Dispositivo \(other.label) rilevato e selezionato."))
            if other.untested {
                say(tr("Ce boîtier n'a pas encore été essayé avec TXT-DIRECT : signale tout problème (image, son, télétexte).", "This device has not been tried with TXT-DIRECT yet: report any problem (picture, sound, teletext).", "Este dispositivo ainda não foi testado com o TXT-DIRECT: comunica qualquer problema (imagem, som, teletexto).", "Este dispositivo aún no se ha probado con TXT-DIRECT: informa de cualquier problema (imagen, sonido, teletexto).", "Dieses Gerät wurde noch nicht mit TXT-DIRECT getestet: Melde jedes Problem (Bild, Ton, Videotext).", "Questo dispositivo non è ancora stato provato con TXT-DIRECT: segnala qualsiasi problema (immagine, audio, teletext)."), error: true)
            }
        }
        let before = host.present
        host = scanHostDevice(device)
        guard before != host.present else { return }
        if host.present {
            say(tr("Boîtier \(device.label) branché (\(host.description)).", "\(device.label) connected (\(host.description)).", "\(device.label) ligado (\(host.description)).", "\(device.label) conectado (\(host.description)).", "\(device.label) verbunden (\(host.description)).", "Dispositivo \(device.label) collegato (\(host.description))."))
            if host.speed == 1 { say(tr("Le boîtier est connecté en USB 1.1 : utilise un port ou un câble USB 2.0.", "The device is connected at USB 1.1: use a USB 2.0 port or cable.", "O dispositivo está ligado em USB 1.1: usa uma porta ou um cabo USB 2.0.", "El dispositivo está conectado en USB 1.1: usa un puerto o un cable USB 2.0.", "Das Gerät ist über USB 1.1 verbunden: Verwende einen USB-2.0-Anschluss oder ein USB-2.0-Kabel.", "Il dispositivo è collegato in USB 1.1: usa una porta o un cavo USB 2.0."), error: true) }
            deviceBusy = false
        } else {
            say(tr("Boîtier \(device.label) débranché.", "\(device.label) disconnected.", "\(device.label) desligado.", "\(device.label) desconectado.", "\(device.label) getrennt.", "Dispositivo \(device.label) scollegato."), error: true)
            if isCapturing { say(tr("Capture interrompue : le boîtier a été débranché.", "Capture interrupted: the device was unplugged.", "Captura interrompida: o dispositivo foi desligado.", "Captura interrumpida: el dispositivo se ha desconectado.", "Aufnahme unterbrochen: Das Gerät wurde getrennt.", "Cattura interrotta: il dispositivo è stato scollegato."), error: true); stopCapture() }
        }
    }

    var deviceReady: Bool { host.present && !deviceBusy }

    static func defaultName() -> String {
        let f = DateFormatter(); f.dateFormat = "'cassette'-yyyyMMdd-HHmm"
        return f.string(from: Date())
    }

    func say(_ s: @autoclosure () -> String, error: Bool = false) {
        // évalue le message une fois par langue (les valeurs affichées restent celles du moment)
        var texts: [Lang: String] = [:]
        let td = Thread.current.threadDictionary
        for l in Lang.allCases {
            td["trLang"] = l.rawValue
            texts[l] = s()
        }
        td.removeObject(forKey: "trLang")
        log.append(LogLine(texts: texts, isError: error))
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }

    // MARK: Capture

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = outFolder
        panel.prompt = tr("Choisir", "Choose", "Escolher", "Elegir", "Wählen", "Scegli")
        if panel.runModal() == .OK, let u = panel.url { outFolder = u }
    }

    func startCapture() {
        guard !isCapturing else { return }
        guard host.present else { say(tr("Boîtier non branché : branche l'\(device.label) sur un port USB.", "Device not connected: plug the \(device.label) into a USB port.", "Dispositivo não ligado: liga o \(device.label) a uma porta USB.", "Dispositivo no conectado: conecta el \(device.label) a un puerto USB.", "Gerät nicht verbunden: Schließe das \(device.label) an einen USB-Anschluss an.", "Dispositivo non collegato: collega \(device.label) a una porta USB."), error: true); return }
        var name = captureName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = AppModel.defaultName() }
        name = name.replacingOccurrences(of: "/", with: "-")
        try? FileManager.default.createDirectory(at: outFolder, withIntermediateDirectories: true)
        var url = outFolder.appendingPathComponent(name + ".vbi")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = outFolder.appendingPathComponent("\(name)-\(n).vbi"); n += 1
        }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let fh = try? FileHandle(forWritingTo: url) else {
            say(tr("Impossible de créer \(url.path)", "Cannot create \(url.path)", "Impossível criar \(url.path)", "No se puede crear \(url.path)", "\(url.path) kann nicht erstellt werden", "Impossibile creare \(url.path)"), error: true); return
        }
        let secs = limitDuration ? max(1, durationMinutes) * 60 : 0
        let p = Process()
        p.executableURL = captureHelper
        p.arguments = [seqDir.path, String(input.rawValue), String(secs), videoPreviewOn || ndiVideo ? previewPath : "", device.rawValue]
        var helperEnv = ProcessInfo.processInfo.environment
        helperEnv["VGB_STD"] = videoStd.rawValue
        helperEnv["VGB_COLOR"] = colorArg
        p.environment = helperEnv
        p.standardOutput = fh
        let inPipe = Pipe()
        p.standardInput = inPipe
        captureInput = inPipe.fileHandleForWriting
        let errPipe = Pipe()
        p.standardError = errPipe
        let lineBuf = LineBuffer()
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            for line in lineBuf.append(d) {
                Task { @MainActor in self.helperSaid(line) }
            }
        }
        p.terminationHandler = { proc in
            try? fh.close()
            let rc = proc.terminationStatus
            ChildRegistry.shared.remove(proc)
            Task { @MainActor in self.captureEnded(status: rc) }
        }
        do { try p.run() } catch {
            say(tr("Échec du lancement de la capture : \(error.localizedDescription)", "Capture failed to start: \(error.localizedDescription)", "Falha ao iniciar a captura: \(error.localizedDescription)", "No se pudo iniciar la captura: \(error.localizedDescription)", "Aufnahme konnte nicht gestartet werden: \(error.localizedDescription)", "Avvio della cattura non riuscito: \(error.localizedDescription)"), error: true); return
        }
        ChildRegistry.shared.add(p)
        captureProcess = p
        captureURL = url
        captureReady = false; usbErrors = 0; videoErrors = 0
        stopLive()
        isCapturing = true
        sourceStd = videoStd == .secam ? "SECAM" : "PAL"
        captureStart = Date()
        elapsed = 0; frames = 0; rate = 0; lowRateSeconds = 0; samples = []
        lastPacketCount = 0; lastPacketDate = Date()
        say(tr("Initialisation du boîtier (≈ 3 s)…", "Initialising the device (≈ 3 s)…", "A inicializar o dispositivo (≈ 3 s)…", "Inicializando el dispositivo (≈ 3 s)…", "Gerät wird initialisiert (≈ 3 s)…", "Inizializzazione del dispositivo (≈ 3 s)…"))
        say("Capture VBI → \(url.lastPathComponent) (\(input.label)" + (secs > 0 ? ", \(durationMinutes) min" : tr(", jusqu'à l'arrêt", ", until stopped", ", até parar", ", hasta la parada", ", bis zum Stopp", ", fino all'arresto")) + ").")
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateStats() }
        }
        vbiPreview = nil; previewFrame = 0
        previewTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updatePreview() }
        }
        selectedVBI = url
        dropAntiopeLive()
        antiope = []; antiopeDetected = false; showAntiope = false; antiopeProvisional = false; lastProbe = .distantPast
        screenPicked = false
        if autoDecode { startDecoder(for: url, live: true) }
    }

    /// Lit la dernière image VBI complète du fichier en cours d'écriture et la convertit en image
    /// (1440 × 36 niveaux de gris) — gardée en mémoire seulement, remplacée toutes les 5 images.
    func updatePreview() {
        guard isCapturing, let url = captureURL else { return }
        let n = fileSize(url) / Int64(vbiFrameBytes)
        guard n >= 1, n - previewFrame >= 5 || (previewFrame == 0 && n >= 1) else { return }
        guard let fh = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? fh.close() }
        do {
            try fh.seek(toOffset: UInt64((n - 1) * Int64(vbiFrameBytes)))
            guard let d = try fh.read(upToCount: vbiFrameBytes), d.count == vbiFrameBytes,
                  let provider = CGDataProvider(data: d as CFData),
                  let cg = CGImage(width: 1440, height: 36, bitsPerComponent: 8, bitsPerPixel: 8,
                                   bytesPerRow: 1440, space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: false,
                                   intent: .defaultIntent)
            else { return }
            vbiPreview = NSImage(cgImage: cg, size: NSSize(width: 1440, height: 36))
            previewFrame = n
        } catch { }
    }

    func updateStats() {
        guard isCapturing, let url = captureURL, let start = captureStart else { return }
        let now = Date()
        elapsed = now.timeIntervalSince(start)
        probeLive(url)
        // Arrêt automatique : plus aucun paquet télétexte depuis N minutes (fin de cassette, écran bleu…)
        if packets != lastPacketCount { lastPacketCount = packets; lastPacketDate = now }
        if autoStop && autoDecode && captureReady && elapsed > 30,
           now.timeIntervalSince(lastPacketDate) >= Double(autoStopMinutes * 60) {
            say(tr("Arrêt automatique : aucun télétexte depuis \(autoStopMinutes) min.", "Automatic stop: no teletext for \(autoStopMinutes) min.", "Paragem automática: sem teletexto há \(autoStopMinutes) min.", "Parada automática: sin teletexto desde hace \(autoStopMinutes) min.", "Automatischer Stopp: seit \(autoStopMinutes) Min. kein Videotext.", "Arresto automatico: nessun teletext da \(autoStopMinutes) min."))
            lastPacketDate = now
            stopCapture()
        }
        frames = fileSize(url) / Int64(vbiFrameBytes)
        samples.append((now, frames))
        samples = samples.filter { now.timeIntervalSince($0.0) <= 5.5 }
        if let first = samples.first, now.timeIntervalSince(first.0) > 1 {
            rate = Double(frames - first.1) / now.timeIntervalSince(first.0)
        }
        if elapsed > 8 && rate < 15 { lowRateSeconds += 1 } else { lowRateSeconds = 0 }
        if lowRateSeconds == 15 {
            say(tr("Débit VBI faible", "Low VBI rate", "Débito VBI baixo", "Caudal VBI bajo", "Niedrige VBI-Rate", "Flusso VBI debole") + " (\(String(format: "%.1f", rate)) " + tr("images/s au lieu de 25) — des lignes seront perdues.", "frames/s instead of 25) — lines will be lost.", "imagens/s em vez de 25) — perder-se-ão linhas.", "imágenes/s en lugar de 25) — se perderán líneas.", "Bilder/s statt 25) — Zeilen gehen verloren.", "fotogrammi/s invece di 25) — alcune righe andranno perse."), error: true)
        }
    }

    func stopCapture() {
        guard isCapturing else { return }
        say(tr("Arrêt de la capture…", "Stopping capture…", "A parar a captura…", "Deteniendo la captura…", "Aufnahme wird gestoppt…", "Arresto della cattura…"))
        captureProcess?.interrupt()     // SIGINT : le module libère proprement le boîtier
    }

    /// Messages du module de capture (stderr) : READY, STAT, ERR …, WARN …
    func helperSaid(_ line: String) {
        let parts = line.split(separator: " ")
        guard let tag = parts.first else { return }
        switch tag {
        case "READY":
            captureReady = true
            host = scanHostDevice(device)
            say(tr("Flux VBI démarré.", "VBI stream started.", "Fluxo VBI iniciado.", "Flujo VBI iniciado.", "VBI-Datenstrom gestartet.", "Flusso VBI avviato."))
            startLive()
        case "STAT":
            if parts.count >= 5 { usbErrors = (Int64(parts[3]) ?? 0) + (Int64(parts[4]) ?? 0) }
            if parts.count >= 7 { videoErrors = Int64(parts[6]) ?? 0 }

        case "ERR":
            let what = parts.dropFirst().joined(separator: " ")
            switch what {
            case "busy":
                deviceBusy = true
                say(tr("macOS considère le boîtier encore occupé par un programme arrêté brutalement : débranche puis rebranche la clé.", "macOS still considers the device held by a program that was killed: unplug and replug the stick.", "O macOS ainda considera o dispositivo ocupado por um programa terminado à força: desliga e volta a ligar a pen.", "macOS considera que el dispositivo sigue ocupado por un programa cerrado bruscamente: desconecta y vuelve a conectar la llave.", "macOS hält das Gerät noch für belegt durch ein abrupt beendetes Programm: Stick abziehen und wieder einstecken.", "macOS considera il dispositivo ancora occupato da un programma chiuso bruscamente: scollegalo e ricollegalo."), error: true)
            case "nodevice":
                say(tr("Boîtier introuvable : vérifie qu'il est bien branché.", "Device not found: check that it is plugged in.", "Dispositivo não encontrado: verifica se está ligado.", "Dispositivo no encontrado: comprueba que está bien conectado.", "Gerät nicht gefunden: Prüfe, ob es richtig angeschlossen ist.", "Dispositivo non trovato: controlla che sia ben collegato."), error: true)
            case "unplugged":
                say(tr("Le boîtier a été débranché pendant la capture.", "The device was unplugged during capture.", "O dispositivo foi desligado durante a captura.", "El dispositivo se ha desconectado durante la captura.", "Das Gerät wurde während der Aufnahme getrennt.", "Il dispositivo è stato scollegato durante la cattura."), error: true)
            case "init", "start":
                say(tr("Le boîtier a refusé l'initialisation : débranche-le, rebranche-le et réessaie.", "The device refused initialisation: unplug it, plug it back in and try again.", "O dispositivo recusou a inicialização: desliga-o, volta a ligá-lo e tenta de novo.", "El dispositivo ha rechazado la inicialización: desconéctalo, vuelve a conectarlo e inténtalo de nuevo.", "Das Gerät hat die Initialisierung verweigert: Abziehen, wieder einstecken und erneut versuchen.", "Il dispositivo ha rifiutato l'inizializzazione: scollegalo, ricollegalo e riprova."), error: true)
            default:
                say(tr("Erreur du module de capture : ", "Capture module error: ", "Erro do módulo de captura: ", "Error del módulo de captura: ", "Fehler des Aufnahmemoduls: ", "Errore del modulo di cattura: ") + what, error: true)
            }
        case "WARN":
            say(parts.dropFirst().joined(separator: " "), error: true)
        case "STD":
            if parts.count > 1 && parts[1] == "secam" { say(tr("Norme SECAM choisie : image décodée en SECAM, filtre du télétexte actif.", "SECAM standard selected: picture decoded as SECAM, teletext filter on.", "Norma SECAM escolhida: imagem descodificada em SECAM, filtro do teletexto ativo.", "Norma SECAM elegida: imagen decodificada en SECAM, filtro del teletexto activo.", "SECAM-Norm gewählt: Bild in SECAM dekodiert, Videotextfilter aktiv.", "Standard SECAM scelto: immagine decodificata in SECAM, filtro del teletext attivo.")) } else { say(tr("Norme PAL choisie : filtre SECAM du télétexte désactivé.", "PAL standard selected: SECAM teletext filter disabled.", "Norma PAL escolhida: filtro SECAM do teletexto desativado.", "Norma PAL elegida: filtro SECAM del teletexto desactivado.", "PAL-Norm gewählt: SECAM-Videotextfilter deaktiviert.", "Standard PAL scelto: filtro SECAM del teletext disattivato.")) }
        case "VSTD":
            let secam = parts.count > 1 && parts[1] == "secam"
            sourceStd = secam ? "SECAM" : "PAL"
            say(secam ? tr("Image passée en décodage SECAM.", "Picture switched to SECAM decoding.", "Imagem passada para descodificação SECAM.", "Imagen pasada a decodificación SECAM.", "Bild auf SECAM-Dekodierung umgestellt.", "Immagine passata alla decodifica SECAM.")
                      : tr("Image repassée en décodage PAL.", "Picture switched back to PAL decoding.", "Imagem de volta à descodificação PAL.", "Imagen de vuelta a la decodificación PAL.", "Bild zurück auf PAL-Dekodierung.", "Immagine tornata alla decodifica PAL."))
        case "SECAM":
            if videoStd == .auto { sourceStd = parts.count > 1 && parts[1] == "on" ? "SECAM" : "PAL" }
            if parts.count > 1 && parts[1] == "on" {
                say(tr("Source SECAM détectée : filtre anti-sous-porteuse activé sur le télétexte.", "SECAM source detected: subcarrier filter enabled on teletext.", "Fonte SECAM detetada: filtro da subportadora ativado no teletexto.", "Fuente SECAM detectada: filtro de subportadora activado en el teletexto.", "SECAM-Quelle erkannt: Hilfsträgerfilter für den Videotext aktiviert.", "Sorgente SECAM rilevata: filtro della sottoportante attivato sul teletext."))
            } else {
                say(tr("Plus de sous-porteuse SECAM : filtre du télétexte désactivé.", "SECAM subcarrier gone: teletext filter disabled.", "Subportadora SECAM ausente: filtro do teletexto desativado.", "Ya no hay subportadora SECAM: filtro del teletexto desactivado.", "Kein SECAM-Hilfsträger mehr: Videotextfilter deaktiviert.", "Sottoportante SECAM assente: filtro del teletext disattivato."))
            }
        default: break
        }
    }

    func startLive() {
        stopLive()
        guard videoPreviewOn || ndiVideo, let l = LivePreview(path: previewPath) else { return }
        shm = l
        ndiVideoOut?.source = l
        guard videoPreviewOn else { return }
        live = l
        let a = LiveAudio(live: l)
        a.muted = audioMuted
        a.start()
        liveAudio = a
    }

    func stopLive() {
        liveAudio?.stop(); liveAudio = nil
        live = nil
        ndiVideoOut?.source = nil
        shm = nil
    }

    func captureEnded(status: Int32 = 0) {
        guard isCapturing else { return }
        stopLive()
        try? FileManager.default.removeItem(atPath: previewPath)
        captureReady = false
        updateStats()
        statsTimer?.invalidate(); statsTimer = nil
        previewTimer?.invalidate(); previewTimer = nil
        vbiPreview = nil; previewFrame = 0
        isCapturing = false
        captureInput = nil
        captureProcess = nil
        guard let url = captureURL else { return }
        let n = fileSize(url) / Int64(vbiFrameBytes)
        let avg = elapsed > 0 ? Double(n) / elapsed : 0
        say(tr("Capture terminée : \(n) images VBI en \(formatDuration(elapsed))", "Capture finished: \(n) VBI frames in \(formatDuration(elapsed))", "Captura terminada: \(n) imagens VBI em \(formatDuration(elapsed))", "Captura terminada: \(n) imágenes VBI en \(formatDuration(elapsed))", "Aufnahme beendet: \(n) VBI-Bilder in \(formatDuration(elapsed))", "Cattura terminata: \(n) fotogrammi VBI in \(formatDuration(elapsed))") + " (" + tr("moyenne", "average", "média", "media", "Durchschnitt", "media") + " \(String(format: "%.1f", avg)) " + tr("images/s", "frames/s", "imagens/s", "imágenes/s", "Bilder/s", "fotogrammi/s") + "), \(formatBytes(fileSize(url))).")
        captureName = AppModel.defaultName()
        if n == 0 {
            if status == 0 {
                say(tr("Aucune donnée VBI reçue — vérifie que le magnétoscope est relié à l'entrée choisie.", "No VBI data received — check that the VCR is connected to the selected input.", "Nenhum dado VBI recebido — verifica se o videogravador está ligado à entrada escolhida.", "No se han recibido datos VBI — comprueba que el reproductor VHS está conectado a la entrada elegida.", "Keine VBI-Daten empfangen — prüfe, ob der Videorekorder am gewählten Eingang angeschlossen ist.", "Nessun dato VBI ricevuto — controlla che il videoregistratore sia collegato all'ingresso scelto."), error: true)
            }
            if liveDecoding { job?.cancel() }
            dropAntiopeLive()
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: paths(for: url).t42)
            selectedVBI = latestVBI()
            return
        }
        selectedVBI = url
        if antiopeDetected && autoDecode { antiopeWaiting = url }     // après la fin du télétexte
        if liveDecoding, let job {
            job.capturing = false
            decodePhase = tr("Décodage des dernières images capturées…", "Decoding the last captured frames…", "A descodificar as últimas imagens capturadas…", "Decodificando las últimas imágenes capturadas…", "Die letzten aufgenommenen Bilder werden dekodiert…", "Decodifica degli ultimi fotogrammi catturati…")
            decodeSamples = []
        } else if antiopeDetected && autoDecode {
            if job == nil { antiopeWaiting = nil; extractAntiope(url) }
        } else { dropAntiopeLive() }
    }

    // MARK: Antiope

    /// Les deux signaux peuvent partager la bande, sur des lignes différentes : l'extraction Antiope suit celle du télétexte.
    private var antiopeWaiting: URL?

    var currentAntiope: AntiopeService? { antiope.indices.contains(antiopeService) ? antiope[antiopeService] : antiope.first }
    var currentAntiopePage: AntiopePage? {
        guard showAntiope, let v = currentAntiope?.pages[ttPage] else { return nil }
        return v[min(ttSubIndex, v.count - 1)]
    }

    /// Choix fait à la main (boutons TELETEXTE et ANTIOPE).
    func pickScreen(antiope on: Bool, service: Int? = nil) {
        screenPicked = true
        showAntiope = on
        if let service { antiopeService = service }
    }

    /// Affiche l'Antiope d'office si elle a de vraies pages et que le télétexte n'est que du charabia, ou s'il n'y en a pas.
    /// Pendant l'enregistrement, ne quitte jamais l'Antiope.
    private func chooseScreen() {
        guard !screenPicked, !(ttUserChose && isCapturing) else { return }
        let want = !antiope.isEmpty && !store.real && (antiopeReal(antiope) || store.packets == 0)
        if want != showAntiope && (want || !isCapturing) { showAntiope = want }
    }

    func screenChanged() {
        ttUserChose = false; ttSubIndex = 0; ttEntry = ""
        refreshTeletext(force: true)
        if showAntiope { ttPage = (ttPages.first { $0.page == 1 } ?? ttPages.first)?.page ?? 0x001 }
        else if !ttPages.contains(where: { $0.page == ttPage }) { ttPage = ttPages.first?.page ?? startPage }
        ttVersion &+= 1
    }

    /// Antiope reconnue : les pages se construisent pendant que la bande défile.
    private func startAntiopeLive(_ url: URL) {
        guard antiopeLive == nil else { return }
        antiopeLive = AntiopeLive(vbi: url, onSignal: {
            Task { @MainActor in if self.captureURL == url { self.lastPacketDate = Date() } }
        }, onPages: { found in
            Task { @MainActor in if self.antiopeLive?.vbi == url, self.isCapturing { self.updateAntiope(found) } }
        })
    }

    private func dropAntiopeLive() {
        guard let l = antiopeLive else { return }
        antiopeLive = nil
        Task.detached { _ = l.finish(); l.clean() }
    }

    /// Pages provisoires : le service et la page regardés ne changent pas, ni l'ordre des services.
    private func updateAntiope(_ found: [AntiopeService]) {
        guard !found.isEmpty else { return }
        let old = antiope.map(\.channel), watched = currentAntiope?.channel
        let rank = { (s: AntiopeService) in old.firstIndex(of: s.channel) ?? old.count }
        let list = found.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
        antiopeProvisional = true
        antiope = list
        let i = list.firstIndex { $0.channel == watched } ?? 0
        if i != antiopeService { antiopeService = i }
        chooseScreen()
        guard showAntiope else { return }
        refreshTeletext(force: true)
        if let n = currentAntiope?.pages[ttPage]?.count {
            if ttSubIndex >= n { ttSubIndex = 0 }
            if ttPage != antiopeUnknownPage || ttUserChose { return }
        }
        // page disparue au recollage, ou numéro encore illisible : la plus proche
        if let p = ttPages.map(\.page).filter({ $0 != antiopeUnknownPage }).min(by: { abs($0 - ttPage) < abs($1 - ttPage) }) ?? ttPages.first?.page {
            ttPage = ttPage == antiopeUnknownPage ? ttPages.first!.page : p
            ttSubIndex = 0
        }
    }

    /// Pendant l'enregistrement : cherche de l'Antiope dans les dernières images (un seul cœur, ≈ 3 s) : toutes les dix
    /// secondes environ, jusqu'à ce qu'elle soit reconnue ; la lecture en direct prend alors le relais.
    private func probeLive(_ url: URL) {
        guard autoDecode, captureReady, !probing, !antiopeDetected, elapsed > 12, Date().timeIntervalSince(lastProbe) >= 8 else { return }
        probing = true
        Task.detached {
            let hit = probeAntiope(url, last: true)
            await MainActor.run {
                self.probing = false; self.lastProbe = Date()
                guard hit, self.captureURL == url else { return }
                self.lastPacketDate = Date()        // l'arrêt automatique attend aussi la fin de l'Antiope
                guard self.isCapturing, !self.antiopeDetected else { return }
                self.antiopeDetected = true
                self.startAntiopeLive(url)          // le télétexte continue : une bande peut porter les deux
                self.say(tr("Signal Antiope reconnu, lu en même temps que le télétexte. S'il porte des pages, elles arrivent dans la minute et se complètent peu à peu. Laisse tourner, chaque passage compte.", "Antiope signal recognised, read alongside teletext. If it carries pages, they will come within a minute and fill in gradually. Keep recording, every repeat helps.", "Sinal Antiope reconhecido, lido ao mesmo tempo que o teletexto. Se tiver páginas, chegam dentro de um minuto e completam-se aos poucos. Deixa gravar, cada passagem conta.", "Señal Antiope reconocida, leída a la vez que el teletexto. Si lleva páginas, llegan en un minuto y se completan poco a poco. Sigue grabando, cada pasada cuenta.", "Antiope-Signal erkannt, es wird neben dem Videotext gelesen. Falls es Seiten enthält, kommen sie innerhalb einer Minute und werden nach und nach vollständiger. Weiter aufnehmen, jede Wiederholung hilft.", "Segnale Antiope riconosciuto, letto insieme al teletext. Se contiene pagine, arrivano entro un minuto e si completano poco a poco. Continua a registrare, ogni passaggio conta."))
            }
        }
    }

    func antiopeFolder(_ vbi: URL) -> URL { URL(fileURLWithPath: vbi.deletingPathExtension().path + "-antiope") }

    func extractAntiope(_ vbi: URL) {
        guard !isDecoding else { return }
        let job = AntiopeJob(), folder = antiopeFolder(vbi), started = Date()
        antiopeJob = job
        isDecoding = true; liveDecoding = false
        // les paquets lus et les pages montrées pendant l'enregistrement servent encore
        let live = antiopeLive?.vbi == vbi ? antiopeLive : nil
        if live == nil { dropAntiopeLive() }
        antiopeLive = nil
        antiopeDetected = true
        if live == nil { antiope = []; antiopeProvisional = false }
        if !screenPicked && !store.real { showAntiope = true }
        refreshTeletext(force: true)
        decodeProgress = 0; decodeETA = ""
        decodePhase = tr("Antiope : lecture du signal…", "Antiope: reading the signal…", "Antiope: leitura do sinal…", "Antiope: lectura de la señal…", "Antiope: Signal wird gelesen…", "Antiope: lettura del segnale…")
        say(tr("Extraction des pages Antiope de \(vbi.lastPathComponent) : plusieurs minutes.", "Extracting the Antiope pages from \(vbi.lastPathComponent): several minutes.", "A extrair as páginas Antiope de \(vbi.lastPathComponent): vários minutos.", "Extrayendo las páginas Antiope de \(vbi.lastPathComponent): varios minutos.", "Antiope-Seiten werden aus \(vbi.lastPathComponent) extrahiert: mehrere Minuten.", "Estrazione delle pagine Antiope da \(vbi.lastPathComponent): diversi minuti."))
        Task.detached {
            let known = live?.finish()
            defer { live?.clean() }
            let err = job.run(vbi: vbi, folder: folder, resume: known) { x in
                Task { @MainActor in
                    guard self.antiopeJob === job else { return }
                    self.decodeProgress = x
                    if x >= 0.35 { self.decodePhase = tr("Antiope : assemblage des pages…", "Antiope: assembling the pages…", "Antiope: montagem das páginas…", "Antiope: ensamblaje de las páginas…", "Antiope: Seiten werden zusammengesetzt…", "Antiope: assemblaggio delle pagine…") }
                }
            }
            let found = err == nil ? loadAntiope(folder) : []
            await MainActor.run {
                self.antiopeJob = nil
                self.isDecoding = false
                self.decodeProgress = 1
                if job.cancelled || err != nil { self.antiopeProvisional = false }     // celles qui sont affichées restent
                if job.cancelled { return }
                if let err {
                    self.say(tr("Échec de l'extraction Antiope : \(err)", "Antiope extraction failed: \(err)", "Falha na extração Antiope: \(err)", "Error en la extracción Antiope: \(err)", "Antiope-Extraktion fehlgeschlagen: \(err)", "Estrazione Antiope non riuscita: \(err)"), error: true); return
                }
                let n = found.reduce(0) { $0 + $1.count }
                if self.selectedVBI == vbi { self.finalAntiope(found, source: vbi.lastPathComponent) }
                MDTPanel.shared.capturesChanged()   // pages prêtes à envoyer dans l'onglet MDT
                self.say(tr("Antiope extrait : \(n) pages (\(formatDuration(Date().timeIntervalSince(started)))).", "Antiope extracted: \(n) pages (\(formatDuration(Date().timeIntervalSince(started)))).", "Antiope extraído: \(n) páginas (\(formatDuration(Date().timeIntervalSince(started)))).", "Antiope extraído: \(n) páginas (\(formatDuration(Date().timeIntervalSince(started)))).", "Antiope extrahiert: \(n) Seiten (\(formatDuration(Date().timeIntervalSince(started)))).", "Antiope estratto: \(n) pagine (\(formatDuration(Date().timeIntervalSince(started))))."), error: n == 0)
            }
        }
    }

    /// Fin de l'extraction : les pages définitives remplacent les provisoires, sans quitter la page regardée.
    private func finalAntiope(_ found: [AntiopeService], source: String) {
        let channel = antiopeProvisional ? currentAntiope?.channel : nil, page = ttPage
        showAntiopePages(found, source: source)
        guard let channel, let i = found.firstIndex(where: { $0.channel == channel }) else { return }
        if i != antiopeService { antiopeService = i }
        if showAntiope, found[i].pages[page] != nil { ttPage = page; ttVersion &+= 1 }
    }

    func showAntiopePages(_ services: [AntiopeService], source: String) {
        antiope = services
        antiopeProvisional = false
        antiopeService = 0
        let before = showAntiope
        chooseScreen()
        guard showAntiope else { return }       // le télétexte reste affiché, l'Antiope est à un bouton
        ttSource = source
        if before { screenChanged() }
    }

    // MARK: Extraction du télétexte

    func latestVBI() -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: outFolder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.pathExtension == "vbi" }
            .max { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da < db
            }
    }

    func chooseVBI() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "vbi") ?? .data, .json]
        panel.message = tr("Capture .vbi, ou pages Antiope déjà extraites (…-antiope.json)", ".vbi capture, or Antiope pages already extracted (…-antiope.json)", "Captura .vbi, ou páginas Antiope já extraídas (…-antiope.json)", "Captura .vbi, o páginas Antiope ya extraídas (…-antiope.json)", ".vbi-Aufnahme oder bereits extrahierte Antiope-Seiten (…-antiope.json)", "Cattura .vbi, o pagine Antiope già estratte (…-antiope.json)")
        panel.directoryURL = outFolder
        panel.prompt = tr("Choisir", "Choose", "Escolher", "Elegir", "Wählen", "Scegli")
        if panel.runModal() == .OK, let u = panel.url {
            openFile(u)
        }
    }

    /// Pages Antiope ouvertes sans leur capture : le fichier choisi est un .json, il n'y a rien à extraire.
    var pagesOnly: Bool { selectedVBI?.pathExtension.lowercased() == "json" }

    func openFile(_ u: URL) {
        guard u.pathExtension.lowercased() == "json" else { selectedVBI = u; loadResults(for: u); return }
        // <capture>-antiope/<capture>-antiope.json avec sa capture encore à côté : on ouvre la capture
        let folder = u.deletingLastPathComponent(), name = u.deletingPathExtension().lastPathComponent
        if name.hasSuffix("-antiope"), folder.lastPathComponent == name {
            let vbi = folder.deletingLastPathComponent().appendingPathComponent(String(name.dropLast("-antiope".count)) + ".vbi")
            if FileManager.default.fileExists(atPath: vbi.path) { selectedVBI = vbi; loadResults(for: vbi); return }
        }
        Task.detached {
            let found = loadAntiopeFile(u)
            await MainActor.run {
                guard !self.isDecoding, !self.isCapturing else { return }
                guard !found.isEmpty else {      // l'affichage en cours est gardé
                    self.say(tr("\(u.lastPathComponent) n'est pas un fichier de pages Antiope de TXT-DIRECT.", "\(u.lastPathComponent) is not an Antiope page file from TXT-DIRECT.", "\(u.lastPathComponent) não é um ficheiro de páginas Antiope do TXT-DIRECT.", "\(u.lastPathComponent) no es un archivo de páginas Antiope de TXT-DIRECT.", "\(u.lastPathComponent) ist keine Antiope-Seitendatei von TXT-DIRECT.", "\(u.lastPathComponent) non è un file di pagine Antiope di TXT-DIRECT."), error: true)
                    self.uiTab = .log
                    return
                }
                self.selectedVBI = u
                self.packets = 0; self.htmlDir = nil
                self.setStore(TeletextStore(minSeen: 2), source: "")
                self.antiopeDetected = true
                self.showAntiopePages(found, source: u.lastPathComponent)
                self.say(tr("Pages Antiope ouvertes : \(u.lastPathComponent).", "Antiope pages opened: \(u.lastPathComponent).", "Páginas Antiope abertas: \(u.lastPathComponent).", "Páginas Antiope abiertas: \(u.lastPathComponent).", "Antiope-Seiten geöffnet: \(u.lastPathComponent).", "Pagine Antiope aperte: \(u.lastPathComponent)."))
            }
        }
    }

    /// Pages web produites par le décodeur Antiope, si elles sont là.
    var antiopeIndex: URL? {
        guard let v = selectedVBI else { return nil }
        let i = (pagesOnly ? v.deletingLastPathComponent() : antiopeFolder(v)).appendingPathComponent("index.html")
        // un index.html quelconque à côté d'un .json déplacé n'est pas le nôtre
        if pagesOnly && v.deletingLastPathComponent().lastPathComponent != v.deletingPathExtension().lastPathComponent { return nil }
        return FileManager.default.fileExists(atPath: i.path) ? i : nil
    }

    func paths(for vbi: URL) -> (t42: URL, squash: URL, html: URL) {
        let base = vbi.deletingPathExtension().path
        return (URL(fileURLWithPath: base + ".t42"),
                URL(fileURLWithPath: base + "-squash.t42"),
                URL(fileURLWithPath: base + "-html"))
    }

    /// Affiche dans l'app le télétexte déjà extrait d'un fichier .vbi (paquets bruts .t42).
    func loadResults(for vbi: URL) {
        antiopeDetected = false; antiope = []; showAntiope = false; antiopeProvisional = false; screenPicked = false
        let folder = antiopeFolder(vbi)
        if FileManager.default.fileExists(atPath: antiopeFile(folder).path) {
            Task.detached {
                let found = loadAntiope(folder)
                await MainActor.run {
                    guard self.selectedVBI == vbi, !self.isDecoding, !found.isEmpty else { return }
                    self.antiopeDetected = true
                    self.showAntiopePages(found, source: vbi.lastPathComponent)
                }
            }
        }
        let p0 = paths(for: vbi)
        // le .t42 brut a pu être supprimé (réglage) : on relit alors la version corrigée
        let src = fileSize(p0.t42) > 0 ? p0.t42 : p0.squash
        let p = (t42: src, squash: p0.squash, html: p0.html)
        packets = Int(fileSize(p.t42) / 42)
        htmlDir = FileManager.default.fileExists(atPath: p.html.appendingPathComponent("index.html").path) ? p.html : nil
        guard FileManager.default.fileExists(atPath: p.t42.path), packets > 0 else {
            setStore(TeletextStore(minSeen: 2), source: "")
            return
        }
        Task.detached {
            let s = TeletextStore(minSeen: 2)
            if let h = try? FileHandle(forReadingFrom: p.t42) {
                while let d = try? h.read(upToCount: 42 * 50_000), !d.isEmpty { s.feed(d) }
                try? h.close()
            }
            await MainActor.run {
                if self.selectedVBI == vbi && !self.isDecoding { self.setStore(s, source: vbi.lastPathComponent); self.chooseScreen() }
            }
        }
    }

    func cancelDecode() {
        antiopeWaiting = nil
        job?.cancel(); antiopeJob?.cancel(); probing = false
        say(tr("Extraction annulée.", "Extraction cancelled.", "Extração cancelada.", "Extracción cancelada.", "Extraktion abgebrochen.", "Estrazione annullata."), error: true)
    }

    func decode() {
        guard let vbi = selectedVBI, !pagesOnly, !isDecoding, !probing else { return }
        // Antiope ou télétexte ? Quelques instants pris un peu partout dans le fichier suffisent à le savoir.
        probing = true
        isDecoding = true; decodeProgress = 0; decodeETA = ""
        decodePhase = tr("Recherche du type de signal…", "Identifying the signal…", "A identificar o sinal…", "Identificando la señal…", "Signal wird erkannt…", "Identificazione del segnale…")
        Task.detached {
            let hit = probeAntiope(vbi, last: false)
            await MainActor.run {
                self.isDecoding = false
                guard self.probing else { return }      // annulé
                self.probing = false
                guard self.selectedVBI == vbi, !self.isCapturing else { return }
                if hit {
                    self.say(tr("Signal Antiope reconnu dans \(vbi.lastPathComponent).", "Antiope signal recognised in \(vbi.lastPathComponent).", "Sinal Antiope reconhecido em \(vbi.lastPathComponent).", "Señal Antiope reconocida en \(vbi.lastPathComponent).", "Antiope-Signal in \(vbi.lastPathComponent) erkannt.", "Segnale Antiope riconosciuto in \(vbi.lastPathComponent)."))
                    // le télétexte d'abord, bien plus rapide ; l'Antiope suit (decodeFinished)
                    self.screenPicked = false
                    self.antiopeDetected = true
                    self.antiope = []; self.antiopeProvisional = false
                    self.showAntiope = false
                    self.antiopeWaiting = vbi
                    self.startDecoder(for: vbi, live: false)
                    if !self.isDecoding { self.antiopeWaiting = nil; self.extractAntiope(vbi) }   // décodeur de télétexte absent
                } else {
                    self.decodeTeletext()
                }
            }
        }
    }

    func decodeTeletext() {
        guard let vbi = selectedVBI, !pagesOnly else { return }
        screenPicked = true
        showAntiope = false
        startDecoder(for: vbi, live: false)
    }

    /// Décode le télétexte d'un fichier .vbi : en direct (le fichier grossit pendant la capture)
    /// ou d'un bloc. Puis correction par recoupement (squash) et pages HTML pour l'archive.
    func startDecoder(for vbi: URL, live: Bool) {
        guard !isDecoding else { return }
        guard FileManager.default.isExecutableFile(atPath: ttBin.path) else {
            say(tr("Décodeur vhs-teletext introuvable (\(ttBin.path)).", "vhs-teletext decoder not found (\(ttBin.path)).", "Descodificador vhs-teletext não encontrado (\(ttBin.path)).", "Decodificador vhs-teletext no encontrado (\(ttBin.path)).", "vhs-teletext-Decoder nicht gefunden (\(ttBin.path)).", "Decodificatore vhs-teletext non trovato (\(ttBin.path))."), error: true); return
        }
        let p = paths(for: vbi)
        let store = TeletextStore(minSeen: 2)
        setStore(store, source: live ? tr("En direct · \(vbi.lastPathComponent)", "Live · \(vbi.lastPathComponent)", "Em direto · \(vbi.lastPathComponent)", "En directo · \(vbi.lastPathComponent)", "Live · \(vbi.lastPathComponent)", "In diretta · \(vbi.lastPathComponent)") : vbi.lastPathComponent)
        let job = DecoderJob(vbi: vbi, t42: p.t42, store: store, capturing: live)
        self.job = job
        isDecoding = true
        liveDecoding = live
        decodeProgress = 0; decodeETA = ""; decodedSeconds = 0; decodeLag = 0
        decodeSamples = []
        packets = 0; htmlDir = nil
        decodePhase = live ? tr("Décodage en direct pendant la capture…", "Live decoding during capture…", "Descodificação em direto durante a captura…", "Decodificación en directo durante la captura…", "Live-Dekodierung während der Aufnahme…", "Decodifica in diretta durante la cattura…") : tr("Décodage des lignes VBI…", "Decoding VBI lines…", "A descodificar as linhas VBI…", "Decodificando las líneas VBI…", "VBI-Zeilen werden dekodiert…", "Decodifica delle righe VBI…")
        say(live ? tr("Décodage du télétexte en direct.", "Live teletext decoding.", "Descodificação do teletexto em direto.", "Decodificación del teletexto en directo.", "Live-Dekodierung des Videotexts.", "Decodifica del teletext in diretta.")
                 : tr("Extraction du télétexte de \(vbi.lastPathComponent).", "Extracting teletext from \(vbi.lastPathComponent).", "A extrair o teletexto de \(vbi.lastPathComponent).", "Extrayendo el teletexto de \(vbi.lastPathComponent).", "Videotext wird aus \(vbi.lastPathComponent) extrahiert.", "Estrazione del teletext da \(vbi.lastPathComponent)."))
        decodeTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateDecodeStats() }
        }
        let started = Date()

        Task.detached {
            var err = job.run(mode: .precise)
            if err != nil, !job.cancelled, fileSize(p.t42) == 0 {
                let first = err ?? ""
                await MainActor.run {
                    self.say(tr("Décodage précis indisponible (\(first)) — ancien décodeur utilisé.", "Precise decoding unavailable (\(first)) — using the previous decoder.", "Descodificação precisa indisponível (\(first)) — a usar o descodificador anterior.", "Decodificación precisa no disponible (\(first)) — se usa el decodificador anterior.", "Präzise Dekodierung nicht verfügbar (\(first)) — bisheriger Decoder wird verwendet.", "Decodifica precisa non disponibile (\(first)) — uso del decodificatore precedente."), error: true)
                }
                err = job.run(mode: .gpu)
            }
            if err != nil, !job.cancelled, fileSize(p.t42) == 0 {
                let first = err ?? ""
                await MainActor.run {
                    self.say(tr("Puce graphique indisponible (\(first)) — décodage sur le processeur, plus lent.", "GPU unavailable (\(first)) — decoding on the CPU, slower.", "GPU indisponível (\(first)) — descodificação no processador, mais lenta.", "GPU no disponible (\(first)) — decodificación en el procesador, más lenta.", "GPU nicht verfügbar (\(first)) — Dekodierung auf dem Prozessor, langsamer.", "Chip grafico non disponibile (\(first)) — decodifica sul processore, più lenta."), error: true)
                }
                err = job.run(mode: .cpu)
            }
            if job.cancelled {
                await MainActor.run { self.decodeFinished(nil) }
                return
            }
            if let err {
                await MainActor.run { self.decodeFinished(tr("Échec du décodage : \(err)", "Decoding failed: \(err)", "Falha na descodificação: \(err)", "Error de decodificación: \(err)", "Dekodierung fehlgeschlagen: \(err)", "Decodifica non riuscita: \(err)"), error: true) }
                return
            }
            // Antiope : déjà reconnue, ou arrivée trop tard (capture trop courte) pour l'être en direct
            var paired = await MainActor.run { self.antiopeWaiting == vbi }
            if !paired && live && probeAntiope(vbi, last: false) {
                paired = true
                await MainActor.run { self.antiopeDetected = true; self.antiopeWaiting = vbi }
            }
            if paired && !store.real {
                // rien que de l'Antiope : ses paquets lus comme du télétexte ne donnent que du charabia, inutile à archiver
                try? FileManager.default.removeItem(at: p.t42)
                await MainActor.run {
                    self.setStore(TeletextStore(minSeen: 2), source: vbi.lastPathComponent)
                    self.decodeFinished(tr("Pas de télétexte lisible à côté de l'Antiope.", "No readable teletext alongside Antiope.", "Sem teletexto legível ao lado do Antiope.", "No hay teletexto legible junto al Antiope.", "Kein lesbarer Videotext neben Antiope.", "Nessun teletext leggibile accanto ad Antiope."))
                }
                return
            }
            let n = fileSize(p.t42) / 42
            let took = Date().timeIntervalSince(started)
            await MainActor.run {
                self.say(tr("\(n) paquets télétexte décodés (\(formatDuration(took))).", "\(n) teletext packets decoded (\(formatDuration(took))).", "\(n) pacotes de teletexto descodificados (\(formatDuration(took))).", "\(n) paquetes de teletexto decodificados (\(formatDuration(took))).", "\(n) Videotextpakete dekodiert (\(formatDuration(took))).", "\(n) pacchetti teletext decodificati (\(formatDuration(took)))."))
                self.decodePhase = tr("Archivage : correction par recoupement et pages HTML…", "Archiving: error correction and HTML pages…", "Arquivo: correção por cruzamento e páginas HTML…", "Archivado: corrección por cotejo y páginas HTML…", "Archivierung: Fehlerkorrektur durch Abgleich und HTML-Seiten…", "Archiviazione: correzione per confronto e pagine HTML…")
                self.decodeProgress = 0.97
                self.decodeETA = ""
            }
            // archives : version corrigée par vhs-teletext (.t42) et pages HTML au rendu téléviseur
            let bin = q(ttBin.path)
            let (wantSquash, wantHTML, keepRaw, keepV) = await MainActor.run { (self.makeSquash, self.makeHTML, self.keepRawT42, self.keepVBI) }
            if wantSquash {
                sh("\(bin) squash - < \(q(p.t42.path)) > \(q(p.squash.path)) 2>/dev/null", timeout: 7200)
            }
            if wantHTML {
                // pages HTML écrites depuis l'assemblage de l'aperçu (rangées cumulées, accents de la chaîne)
                let charset = await MainActor.run { self.ttCharset }
                try? FileManager.default.removeItem(at: p.html)
                try? FileManager.default.createDirectory(at: p.html, withIntermediateDirectories: true)
                exportTeletextHTML(store: store, to: p.html, charset: charset)
                sh("\(q(webDir.appendingPathComponent("install.sh").path)) \(q(p.html.path)) >/dev/null 2>&1", timeout: 600)
            }
            if !wantSquash { try? FileManager.default.removeItem(at: p.squash) }
            // le .t42 brut n'est supprimé que s'il reste une version corrigée pour rouvrir le fichier
            if !keepRaw && wantSquash && fileSize(p.squash) > 0 { try? FileManager.default.removeItem(at: p.t42) }
            // .vbi supprimé après extraction réussie, seulement pour une capture faite dans l'app (jamais s'il porte de l'Antiope)
            if !keepV && live && n > 0 && !paired {
                try? FileManager.default.removeItem(at: vbi)
                await MainActor.run { self.say(tr("Fichier .vbi supprimé après extraction (réglage).", ".vbi file deleted after extraction (setting).", "Ficheiro .vbi apagado após a extração (definição).", "Archivo .vbi eliminado tras la extracción (ajuste).", ".vbi-Datei nach der Extraktion gelöscht (Einstellung).", "File .vbi eliminato dopo l'estrazione (impostazione).")) }
            }
            await MainActor.run {
                self.decodeFinished(tr("Télétexte extrait : \(store.pageList().count) pages.", "Teletext extracted: \(store.pageList().count) pages.", "Teletexto extraído: \(store.pageList().count) páginas.", "Teletexto extraído: \(store.pageList().count) páginas.", "Videotext extrahiert: \(store.pageList().count) Seiten.", "Teletext estratto: \(store.pageList().count) pagine."))
            }
        }
    }

    private func decodeFinished(_ msg: @autoclosure () -> String?, error: Bool = false) {
        decodeTimer?.invalidate(); decodeTimer = nil
        isDecoding = false
        liveDecoding = false
        decodeProgress = 1
        if msg() != nil { say(msg() ?? "", error: error) }
        Task { @MainActor in MDTPanel.shared.capturesChanged() }   // nouvelle capture pour l'onglet MDT
        if let v = selectedVBI {
            let p = paths(for: v)
            packets = Int(max(fileSize(p.t42), fileSize(p.squash)) / 42)
            htmlDir = FileManager.default.fileExists(atPath: p.html.appendingPathComponent("index.html").path) ? p.html : nil
            ttSource = v.lastPathComponent
        }
        job = nil
        refreshTeletext(force: true)
        if let v = antiopeWaiting { antiopeWaiting = nil; extractAntiope(v) }
    }

    func updateDecodeStats() {
        guard isDecoding, antiopeJob == nil, let job else { return }
        let sent = job.sent
        let total = fileSize(job.vbi)
        decodedSeconds = Double(sent) / Double(vbiFrameBytes) / 25
        let now = Date()
        decodeSamples.append((now, sent))
        decodeSamples = decodeSamples.filter { now.timeIntervalSince($0.0) <= 8 }
        var speed: Double = 0   // octets par seconde
        if let first = decodeSamples.first, now.timeIntervalSince(first.0) > 1 {
            speed = Double(sent - first.1) / now.timeIntervalSince(first.0)
        }
        let remaining = Double(max(0, total - sent))
        if liveDecoding && isCapturing {
            decodeLag = remaining / Double(vbiFrameBytes) / 25
            decodeETA = ""
        } else {
            decodeProgress = total > 0 ? min(0.97, Double(sent) / Double(total) * 0.97) : 0
            decodeETA = speed > 0 && remaining > 0 ? tr("reste ≈ \(formatDuration(remaining / speed))", "≈ \(formatDuration(remaining / speed)) left", "faltam ≈ \(formatDuration(remaining / speed))", "quedan ≈ \(formatDuration(remaining / speed))", "noch ≈ \(formatDuration(remaining / speed))", "restano ≈ \(formatDuration(remaining / speed))") : ""
        }
    }

    // MARK: Télétexte dans l'app

    func setStore(_ s: TeletextStore, source: String) {
        store = s
        ttSource = source
        storeVersionShown = -1
        ttUserChose = false
        ttPage = startPage
        ttSubIndex = 0
        ttEntry = ""
        lastSubChange = Date()
        refreshTeletext(force: true)
    }

    func refreshTeletext(force: Bool = false) {
        let v = store.version
        guard force || v != storeVersionShown else { return }
        storeVersionShown = v
        let list = showAntiope ? currentAntiope?.list ?? [] : store.pageList()
        if list != ttPages { ttPages = list }
        let b = showAntiope ? TTBroadcastInfo() : store.broadcast()
        if b != ttBroadcast { ttBroadcast = b }
        if isDecoding { packets = store.packets }
        if !ttUserChose, let first = list.first, !list.contains(where: { $0.page == ttPage }) {
            ttPage = list.first(where: { $0.page == (showAntiope ? 1 : 0x100) })?.page ?? first.page
            ttSubIndex = 0
        }
        ttVersion &+= 1
    }

    var ttCurrent: TTPageInfo? { ttPages.first { $0.page == ttPage } }

    /// Grille de la page affichée et jeu de caractères à utiliser.
    func ttRender() -> (cells: [[TTCell]], national: Int)? {
        guard let info = ttCurrent, !info.subs.isEmpty else { return nil }
        let sub = info.subs[min(ttSubIndex, info.subs.count - 1)]
        if showAntiope { return currentAntiopePage.map { ($0.cells, 0) } }
        guard let d = store.render(page: ttPage, sub: sub) else { return nil }
        let shown = ttEntry.isEmpty ? String(format: "%03X", ttPage) : ttEntry.padding(toLength: 3, withPad: "-", startingAt: 0)
        let cells = layoutPage(d, headerPrefix: " P\(shown)  ")
        return (cells, ttCharset >= 0 ? ttCharset : d.national)
    }

    /// Défilement automatique des sous-pages (réglage) : appelé chaque seconde.
    func tickSubpages() {
        guard autoSubpages, !showAntiope, let info = ttCurrent, info.subs.count > 1,
              Date().timeIntervalSince(lastSubChange) >= Double(subpageSeconds) else { return }
        ttStepSub(1)
    }

    func ttGo(_ page: Int) {
        ttPage = page; ttSubIndex = 0; ttEntry = ""; ttUserChose = true; lastSubChange = Date()
    }

    func ttStepPage(_ d: Int) {
        guard !ttPages.isEmpty else { return }
        let target = d > 0 ? (ttPages.first { $0.page > ttPage } ?? ttPages.first!)
                           : (ttPages.last { $0.page < ttPage } ?? ttPages.last!)
        ttGo(target.page)
    }

    func ttStepSub(_ d: Int) {
        guard let info = ttCurrent, info.subs.count > 1 else { return }
        let n = info.subs.count
        ttSubIndex = ((min(ttSubIndex, n - 1) + d) % n + n) % n
        lastSubChange = Date()
    }

    func ttType(_ c: Character) {
        guard let v = c.wholeNumberValue else { return }
        if ttEntry.isEmpty && !showAntiope && (v == 0 || v == 9) { return }     // les pages vont de 100 à 899
        ttEntry.append(c)
        if ttEntry.count == 3 {
            if let p = Int(ttEntry, radix: 16) { ttGo(p) }
            ttEntry = ""
        }
    }

    /// Raccourcis clavier du téléviseur, sauf pendant la saisie dans un champ de texte.
    func handleKey(_ ev: NSEvent) -> Bool {
        if ev.window?.firstResponder is NSTextView { return false }
        if !ev.modifierFlags.intersection([.command, .control, .option]).isEmpty { return false }
        if let c = ev.charactersIgnoringModifiers?.first {
            if ("0"..."9").contains(c) { ttType(c); return true }
            if c == "r" || c == "R" || c == "?" { ttReveal.toggle(); return true }
        }
        switch ev.keyCode {
        case 123: ttStepSub(-1)
        case 124: ttStepSub(1)
        case 125: ttStepPage(-1)
        case 126: ttStepPage(1)
        default: return false
        }
        return true
    }

    func openIndex() {
        if showAntiope, let i = antiopeIndex { NSWorkspace.shared.open(i); return }
        guard let d = htmlDir else { return }
        NSWorkspace.shared.open(d.appendingPathComponent("index.html"))
    }

    func revealInFinder() {
        if let v = selectedVBI { NSWorkspace.shared.activateFileViewerSelecting([v]) }
        else { NSWorkspace.shared.open(outFolder) }
    }
}

// MARK: - Interface : voir ui.swift

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // écrire vers un décodeur arrêté ne doit pas faire quitter l'app
        signal(SIGPIPE, SIG_IGN)
        TT.registerFont()
    }
    func applicationWillTerminate(_ notification: Notification) {
        ChildRegistry.shared.terminateAll()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct CaptureTeletexteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject var m = AppModel()
    var body: some Scene {
        WindowGroup("TXT-DIRECT") {
            ContentView(m: m)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1200, height: 900)
        .commands {
            CommandGroup(after: .appSettings) {
                Picker(tr("Langue", "Language", "Idioma", "Idioma", "Sprache", "Lingua"), selection: $m.lang) {
                    ForEach(Lang.allCases) { Text($0.label).tag($0) }
                }
            }
        }
    }
}
