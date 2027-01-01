// Antiope (télétexte français des années 80) : détection, extraction des pages par le décodeur embarqué
// (vendor/teletext/antiope.py) et lecture de son fichier <capture>-antiope.json (aussi accepté par MDT).
import Foundation

let antiopeBin: URL = {
    let u = resDir.appendingPathComponent("decoder/antiope")
    return FileManager.default.fileExists(atPath: u.path) ? u : baseDir.appendingPathComponent("tools/antiope")
}()

struct AntiopePage {
    let version: Int, copies: Int, lost: Int
    let cells: [[TTCell]]
    /// Caractères lus, sans les espaces ni les manques.
    var visible: Int { cells.reduce(0) { $0 + $1.reduce(0) { $0 + ($1.hidden || $1.glyph == "\u{FFFD}" || ($1.ch == 0x20 && $1.glyph == nil) ? 0 : 1) } } }
}

struct AntiopeService {
    let channel: String, name: String
    let pages: [Int: [AntiopePage]]        // numéro → versions, la meilleure d'abord
    var list: [TTPageInfo] { pages.keys.sorted().map { TTPageInfo(page: $0, subs: Array(0..<pages[$0]!.count)) } }
    var count: Int { pages.values.reduce(0) { $0 + $1.count } }
    var label: String { name.isEmpty ? channel : name }
    /// Faux pour une voie mal lue : sans nom, et avec une seule page trouée ou rien que des pages presque vides.
    let readable: Bool

    init(channel: String, name: String, pages: [Int: [AntiopePage]]) {
        self.channel = channel; self.name = name; self.pages = pages
        let all = pages.values.flatMap { $0 }
        readable = !name.isEmpty || all.contains { ($0.lost <= 100 || all.count > 1) && $0.visible >= 40 }
    }
}

/// De vraies pages : au moins trois numéros différents avec du texte sur une même voie. Une mire (« TEST 2 », toujours en
/// page 010) ou l'identification du réseau n'y arrivent pas.
func antiopeReal(_ services: [AntiopeService]) -> Bool {
    services.contains { s in s.pages.filter { $0.key != antiopeUnknownPage && $0.value.contains { $0.visible >= 40 } }.count >= 3 }
}

/// Numéro donné aux pages dont l'en-tête n'a pas pu être lu.
let antiopeUnknownPage = 0xFFF

private struct AntiopeFile: Decodable {
    struct Page: Decodable { let page: String, version: Int, copies: Int, lost: Int, rows: [[String]] }
    struct Service: Decodable { let channel: String, name: String, pages: [Page] }
    let services: [Service]
}

func antiopeCells(_ rows: [[String]]) -> [[TTCell]]? {
    guard rows.count == 25 else { return nil }
    var grid: [[TTCell]] = []
    for row in rows {
        guard row.count == 4 else { return nil }
        let ch = Array(row[0].unicodeScalars), fg = Array(row[1].utf8), bg = Array(row[2].utf8), fl = Array(row[3].utf8)
        guard ch.count == 40, fg.count == 40, bg.count == 40, fl.count == 80 else { return nil }
        func hex(_ b: UInt8) -> Int { b > 57 ? Int(b) - 87 : Int(b) - 48 }
        grid.append((0..<40).map { i in
            let f = hex(fl[2 * i]) << 4 | hex(fl[2 * i + 1])
            var c = TTCell(fg: fg[i] & 7, bg: bg[i] & 7)
            c.mosaic = f & 1 != 0; c.separated = f & 2 != 0; c.flash = f & 4 != 0; c.conceal = f & 8 != 0
            c.doubleHeight = f & 0x10 != 0; c.doubleWidth = f & 0x20 != 0; c.hidden = f & 0x40 != 0; c.underlined = f & 0x80 != 0
            if c.mosaic { c.ch = UInt8(truncatingIfNeeded: ch[i].value) }
            else if ch[i] != " " { c.ch = 0x21; c.glyph = Character(ch[i]) }
            return c
        })
    }
    return grid
}

/// Le dossier et le fichier de pages portent le même nom : <capture>-antiope/<capture>-antiope.json
func antiopeFile(_ folder: URL) -> URL { folder.appendingPathComponent(folder.lastPathComponent + ".json") }

func loadAntiope(_ folder: URL) -> [AntiopeService] { loadAntiopeFile(antiopeFile(folder)) }

func loadAntiopeFile(_ file: URL) -> [AntiopeService] {
    guard let d = try? Data(contentsOf: file),
          let f = try? JSONDecoder().decode(AntiopeFile.self, from: d) else { return [] }
    return f.services.compactMap { s in
        var pages: [Int: [AntiopePage]] = [:]
        for p in s.pages {
            guard let cells = antiopeCells(p.rows) else { continue }
            pages[Int(p.page, radix: 16) ?? antiopeUnknownPage, default: []].append(
                AntiopePage(version: p.version, copies: p.copies, lost: p.lost, cells: cells))
        }
        return pages.isEmpty ? nil : AntiopeService(channel: s.channel, name: s.name, pages: pages)
    }.sorted { ($0.count, $1.channel) > ($1.count, $0.channel) }
}

/// La capture porte-t-elle des pages Antiope ? `last` : seulement ses dernières images (enregistrement en cours).
func probeAntiope(_ vbi: URL, last: Bool) -> Bool {
    guard FileManager.default.isExecutableFile(atPath: antiopeBin.path) else { return false }
    let r = sh("\(q(antiopeBin.path)) --probe \(last ? "last" : "all") \(q(vbi.path)) 2>/dev/null", timeout: 120)
    return r.0 == 0 && r.1.contains("ANTIOPE 1")
}

/// Lecture pendant l'enregistrement (basse priorité, un à deux cœurs) : pages provisoires dans un dossier temporaire,
/// et paquets déjà lus (live.npz) laissés à l'extraction finale.
final class AntiopeLive: @unchecked Sendable {
    let vbi: URL
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("txt-antiope-" + UUID().uuidString)
    private let process = Process()
    private var pagesFile: URL { folder.appendingPathComponent(vbi.deletingPathExtension().lastPathComponent + "-antiope.json") }

    /// `onSignal` : des paquets Antiope viennent d'être lus ; `onPages` : nouvelle version des pages.
    init?(vbi: URL, onSignal: @escaping @Sendable () -> Void, onPages: @escaping @Sendable ([AntiopeService]) -> Void) {
        self.vbi = vbi
        let file = pagesFile, out = Pipe(), lines = LineBuffer()
        process.executableURL = antiopeBin
        process.arguments = ["--live", vbi.path, folder.path]
        process.currentDirectoryURL = resDir
        process.environment = toolEnvironment
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            var pages = false
            for l in lines.append(d) {
                let w = l.split(separator: " ")
                if w.first == "LIVE", w.count == 3, (Int(w[2]) ?? 0) >= 8 { onSignal() }
                if w.first == "PAGES" { pages = true }
            }
            if pages { onPages(loadAntiopeFile(file)) }
        }
        do { try process.run() } catch { return nil }
        ChildRegistry.shared.add(process)
    }

    /// Bloquant (une à trois secondes) : arrête la lecture et renvoie le fichier des paquets lus.
    func finish() -> URL? {
        if process.isRunning { process.terminate() }
        let limit = Date().addingTimeInterval(20)
        while process.isRunning && Date() < limit { usleep(50_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
        ChildRegistry.shared.remove(process)
        let f = folder.appendingPathComponent("live.npz")
        return FileManager.default.fileExists(atPath: f.path) ? f : nil
    }

    func clean() { try? FileManager.default.removeItem(at: folder) }
}

/// Extraction des pages. Bloquant ; renvoie nil si tout s'est bien passé, sinon un message d'erreur.
final class AntiopeJob: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var _cancelled = false
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }

    func cancel() {
        lock.lock(); _cancelled = true; let p = process; lock.unlock()
        if let p, p.isRunning { p.terminate() }
    }

    func run(vbi: URL, folder: URL, resume: URL? = nil, progress: @escaping @Sendable (Double) -> Void) -> String? {
        let p = Process()
        p.executableURL = antiopeBin
        // deux cœurs laissés libres : le Mac reste utilisable
        p.arguments = ["--progress", "-j", String(max(2, ProcessInfo.processInfo.activeProcessorCount - 2))] + (resume.map { ["--resume", $0.path] } ?? []) + [vbi.path, folder.path]
        p.currentDirectoryURL = resDir
        p.environment = toolEnvironment
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        let lines = LineBuffer(), errLines = LineBuffer()
        let lastLock = NSLock()
        var last = ""
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            for l in lines.append(d) where l.hasPrefix("PROGRESS ") { progress(Double(l.dropFirst(9)) ?? 0) }
        }
        err.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            for l in errLines.append(d) where !l.isEmpty { lastLock.lock(); last = l; lastLock.unlock() }
        }
        lock.lock()
        if _cancelled { lock.unlock(); return "" }
        do { try p.run() } catch { lock.unlock(); return error.localizedDescription }
        process = p
        lock.unlock()
        ChildRegistry.shared.add(p)
        p.waitUntilExit()
        ChildRegistry.shared.remove(p)
        lastLock.lock(); defer { lastLock.unlock() }
        return p.terminationStatus == 0 ? nil : (last.isEmpty ? "code \(p.terminationStatus)" : last)
    }
}
