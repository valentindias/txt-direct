// Télétexte : décodage des paquets t42 (Hamming 8/4, parité impaire), reconstitution des pages
// par vote entre leurs répétitions, et rendu « téléviseur » (grille 40 × 25, mosaïques,
// double hauteur, clignotement, texte masqué) dessiné en SwiftUI.
import SwiftUI
import AppKit
import CoreText

// MARK: - Codage

let hamming84Codes: [UInt8] = [0x15, 0x02, 0x49, 0x5E, 0x64, 0x73, 0x38, 0x2F,
                               0xD0, 0xC7, 0x8C, 0x9B, 0xA1, 0xB6, 0xFD, 0xEA]

/// Décodage Hamming 8/4 avec correction d'un bit ; -1 si l'octet est irrécupérable.
let hamming84Table: [Int8] = {
    var t = [Int8](repeating: -1, count: 256)
    for b in 0..<256 {
        var best = -1, bestD = 9
        for (v, c) in hamming84Codes.enumerated() {
            let d = (UInt8(b) ^ c).nonzeroBitCount
            if d < bestD { bestD = d; best = v }
        }
        if bestD <= 1 { t[b] = Int8(best) }
    }
    return t
}()

@inline(__always) func ham(_ b: UInt8) -> Int { Int(hamming84Table[Int(b)]) }
@inline(__always) func oddParity(_ b: UInt8) -> Bool { b.nonzeroBitCount & 1 == 1 }

// MARK: - Jeux de caractères nationaux (ETS 300 706, tableau 36)

enum TTCharset: Int, CaseIterable, Identifiable {
    case english = 0, german, swedish, italian, french, spanish, czech
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .english: return tr("Anglais", "English", "Inglês", "Inglés", "Englisch", "Inglese")
        case .german: return tr("Allemand", "German", "Alemão", "Alemán", "Deutsch", "Tedesco")
        case .swedish: return tr("Suédois / Finnois", "Swedish / Finnish", "Sueco / Finlandês", "Sueco / Finés", "Schwedisch / Finnisch", "Svedese / Finlandese")
        case .italian: return tr("Italien", "Italian", "Italiano", "Italiano", "Italienisch", "Italiano")
        case .french: return tr("Français", "French", "Francês", "Francés", "Französisch", "Francese")
        case .spanish: return tr("Espagnol / Portugais", "Spanish / Portuguese", "Espanhol / Português", "Español / Portugués", "Spanisch / Portugiesisch", "Spagnolo / Portoghese")
        case .czech: return tr("Tchèque / Slovaque", "Czech / Slovak", "Checo / Eslovaco", "Checo / Eslovaco", "Tschechisch / Slowakisch", "Ceco / Slovacco")
        }
    }
}

let ttNationalPositions: [UInt8] = [0x23, 0x24, 0x40, 0x5B, 0x5C, 0x5D, 0x5E, 0x5F, 0x60, 0x7B, 0x7C, 0x7D, 0x7E]
let ttNationalTables: [[Character]] = [
    ["£", "$", "@", "←", "½", "→", "↑", "#", "―", "¼", "‖", "¾", "÷"],   // anglais
    ["#", "$", "§", "Ä", "Ö", "Ü", "^", "_", "°", "ä", "ö", "ü", "ß"],   // allemand
    ["#", "¤", "É", "Ä", "Ö", "Å", "Ü", "_", "é", "ä", "ö", "å", "ü"],   // suédois / finnois / hongrois
    ["£", "$", "é", "°", "ç", "→", "↑", "#", "ù", "à", "ò", "è", "ì"],   // italien
    ["é", "ï", "à", "ë", "ê", "ù", "î", "#", "è", "â", "ô", "û", "ç"],   // français
    ["ç", "$", "¡", "á", "é", "í", "ó", "ú", "¿", "ü", "ñ", "è", "à"],   // espagnol / portugais
    ["#", "ů", "č", "ť", "ž", "ý", "í", "ř", "é", "á", "ě", "ú", "š"],   // tchèque / slovaque
]

func ttCharacter(_ b: UInt8, national: Int) -> Character {
    if let i = ttNationalPositions.firstIndex(of: b) {
        return ttNationalTables[national >= 0 && national < ttNationalTables.count ? national : 0][i]
    }
    return Character(UnicodeScalar(b))
}

// MARK: - Reconstitution des pages

/// Garde les dernières copies d'une rangée et en déduit, colonne par colonne, l'octet le plus fréquent
/// parmi ceux dont la parité est correcte.
final class Votes {
    static let capacity = 24
    private var copies: [[UInt8]] = []
    private var next = 0
    private var cached: [UInt8]?
    var count: Int { copies.count }

    func add(_ bytes: ArraySlice<UInt8>) {
        let a = Array(bytes)
        if copies.count < Votes.capacity { copies.append(a) } else {
            copies[next] = a
            next = (next + 1) % Votes.capacity
        }
        cached = nil
    }

    func result() -> [UInt8] {
        if let c = cached { return c }
        let n = copies.first?.count ?? 0
        var out = [UInt8](repeating: 0x20, count: n)
        var counts = [Int](repeating: 0, count: 128)
        for i in 0..<n {
            var best = -1, bestCount = 0
            for c in copies {
                let b = c[i]
                guard oddParity(b) else { continue }
                let v = Int(b & 0x7F)
                counts[v] += 1
                if counts[v] > bestCount { bestCount = counts[v]; best = v }
            }
            for c in copies { counts[Int(c[i] & 0x7F)] = 0 }
            if best >= 0 { out[i] = UInt8(best) }
        }
        cached = out
        return out
    }
}

/// Vote sur les copies d'une rangée. On garde les 48 copies les plus fiables (et non les dernières
/// reçues), puis chaque copie vote avec un poids qui baisse avec ses désaccords : une copie propre
/// l'emporte sur deux copies abîmées de la même façon.
final class RowVotes {
    static let capacity = 48
    private var data: [UInt8] = []       // copies à la suite, 40 octets chacune
    private var dis: [Int] = []          // désaccords de chaque copie avec la référence
    private var ref: [UInt8]?
    private var refAge = 0
    private var cached: [UInt8]?
    private var n: Int { dis.count }

    private func disagree(_ j: Int, _ r: [UInt8]) -> Int {
        var d = 0
        for i in 0..<40 { let b = data[j * 40 + i]; if !oddParity(b) || (b & 0x7F) != r[i] { d += 1 } }
        return d
    }

    private func vote(weights: [Double]?) -> [UInt8] {
        var out = [UInt8](repeating: 0x20, count: 40)
        var score = [Double](repeating: 0, count: 128)
        for i in 0..<40 {
            var best = -1, bestScore = 0.0
            for j in 0..<n {
                let b = data[j * 40 + i]
                guard oddParity(b) else { continue }
                let v = Int(b & 0x7F)
                score[v] += weights?[j] ?? 1
                if score[v] > bestScore { bestScore = score[v]; best = v }
            }
            for j in 0..<n { score[Int(data[j * 40 + i] & 0x7F)] = 0 }
            if best >= 0 { out[i] = UInt8(best) }
        }
        return out
    }

    /// Consensus simple, recalculé de temps en temps : sert à juger les nouvelles copies.
    func reference() -> [UInt8] {
        if ref == nil || refAge >= 8 {
            let r = vote(weights: nil)
            ref = r
            for j in 0..<n { dis[j] = disagree(j, r) }
            refAge = 0
        }
        return ref!
    }

    func add(_ bytes: [UInt8]) {
        guard bytes.count >= 40 else { return }
        cached = nil
        refAge += 1
        if n < RowVotes.capacity {
            data.append(contentsOf: bytes.prefix(40)); dis.append(0); ref = nil
            return
        }
        let r = reference()
        var d = 0
        for i in 0..<40 { let b = bytes[i]; if !oddParity(b) || (b & 0x7F) != r[i] { d += 1 } }
        guard let worst = dis.indices.max(by: { dis[$0] < dis[$1] }), d < dis[worst] else { return }
        data.replaceSubrange((worst * 40)..<(worst * 40 + 40), with: bytes.prefix(40))
        dis[worst] = d
    }

    func result() -> [UInt8] {
        if let c = cached { return c }
        let r0 = vote(weights: nil)
        let w = (0..<n).map { j -> Double in let d = Double(disagree(j, r0)); return 1 / ((1 + d) * (1 + d)) }
        let out = vote(weights: w)
        cached = out
        return out
    }
}

/// Une version du contenu d'une sous-page. Une page mise à jour pendant l'enregistrement (actualités,
/// météo…) en a plusieurs : on n'en affiche qu'une, au lieu de mélanger l'ancienne et la nouvelle.
final class TTVersion {
    var rows = [RowVotes?](repeating: nil, count: 25)
    var copies = 0
    var last = 0
    var rowCount: Int { rows.reduce(0) { $0 + ($1 == nil ? 0 : 1) } }
}

final class TTSubPage {
    static let maxVersions = 8
    var seen = 0
    var transmissions = 0      // diffusions reçues avec au moins une rangée
    var real = false           // vu au moins une fois avec son vrai numéro (pas repris du texte de l'en-tête)
    var nationalVotes = [Int](repeating: 0, count: 8)
    let header = Votes()
    var versions: [TTVersion] = []
    var tx: [Int: [UInt8]] = [:]       // rangées de la diffusion en cours de réception
    var national: Int { nationalVotes.indices.max { nationalVotes[$0] < nationalVotes[$1] } ?? 0 }
    var hasRows: Bool { !tx.isEmpty || versions.contains { $0.rowCount > 0 } }

    /// Range la diffusion reçue dans la version qui lui ressemble, ou en ouvre une nouvelle si
    /// son texte diffère de toutes sur plus de la moitié des caractères lisibles (vrai changement de
    /// contenu, pas du bruit).
    func closeTransmission(serial: Int) {
        guard !tx.isEmpty else { return }
        var bestV: TTVersion? = nil, bestRatio = 2.0, overlap = false
        for v in versions {
            var diff = 0, cmp = 0
            for (r, bytes) in tx {
                guard let rv = v.rows[r] else { continue }
                let cons = rv.reference()
                for i in 0..<min(40, bytes.count) where oddParity(bytes[i]) {
                    cmp += 1
                    if cons[i] != bytes[i] & 0x7F { diff += 1 }
                }
            }
            guard cmp >= 20 else { continue }
            overlap = true
            let ratio = Double(diff) / Double(cmp)
            if ratio < bestRatio { bestRatio = ratio; bestV = v }
        }
        var target: TTVersion
        if let v = bestV, bestRatio <= 0.5 { target = v }
        else if !overlap, let v = versions.max(by: { $0.copies < $1.copies }) { target = v }   // diffusion partielle
        else {
            if versions.count >= TTSubPage.maxVersions,
               let i = versions.indices.min(by: { (versions[$0].copies, versions[$0].last) < (versions[$1].copies, versions[$1].last) }) {
                versions.remove(at: i)
            }
            target = TTVersion()
            versions.append(target)
        }
        for (r, bytes) in tx {
            if target.rows[r] == nil { target.rows[r] = RowVotes() }
            target.rows[r]!.add(bytes)
        }
        target.copies += 1
        target.last = serial
        tx = [:]
    }

    /// Version affichée : la plus reçue, puis la plus complète, puis la plus récente.
    var bestVersion: TTVersion? {
        versions.max { ($0.copies, $0.rowCount, $0.last) < ($1.copies, $1.rowCount, $1.last) }
    }
}

struct TTPageInfo: Identifiable, Equatable {
    let page: Int          // 0x100 … 0x899
    let subs: [Int]        // sous-codes retenus
    var id: Int { page }
    var label: String { page == 0xFFF ? "???" : String(format: "%03X", page) }
}

struct TTPageData {
    var rows: [[UInt8]]    // 25 × 40 ; rangée 0 : colonnes 0–7 vides puis l'en-tête
    var national: Int
}

/// Services de la norme B (WST) reconnus par leur nom dans l'en-tête des pages ou le paquet 8/30 : texte cherché
/// (en capitales) → nom affiché. Même liste dans windows/app/teletext.js.
let ttServices: [(String, String)] = [
    ("CEEFAX", "CEEFAX"), ("ORACLE", "ORACLE"), ("4-TEL", "4-TEL"), ("AERTEL", "AERTEL"),
    ("TELETEKST", "TELETEKST"), ("VIDEOTEXT", "VIDEOTEXT"), ("ARDTEXT", "ARDTEXT"), ("ZDFTEXT", "ZDFTEXT"),
    ("RTPTEXTO", "RTP TEXTO"), ("TELEVIDEO", "TELEVIDEO"),
]

struct TTBroadcastInfo: Equatable {
    var service: String?   // service reconnu (CEEFAX, ORACLE…)
    var status: String?    // texte d'état diffusé en paquet 8/30 (souvent la chaîne ou l'émission)
    var date: Date?        // date et heure de diffusion (paquet 8/30 format 1)
    var hasTime = false
}

/// Reçoit le flux t42 (42 octets par paquet), en continu ou d'un bloc, et reconstitue les pages.
/// Utilisable depuis n'importe quel fil d'exécution.
final class TeletextStore: @unchecked Sendable {
    private let lock = NSLock()
    private var subpages: [Int: [Int: TTSubPage]] = [:]   // page → sous-code → contenu
    private var current: [Int: TTSubPage] = [:]           // magazine → page en cours de réception
    private var pending = [UInt8]()
    private let status = Votes()
    private var serviceVotes: [String: Int] = [:]
    private var dayVotes: [Int: Int] = [:]
    private var minuteVotes: [Int: Int] = [:]
    private var _version = 0
    private var _packets = 0
    private var cleanRows = 0
    private var serial = 0
    private var openPages: [ObjectIdentifier: TTSubPage] = [:]
    /// Nombre minimal de réceptions d'une page pour l'afficher (1 pour un fichier déjà corrigé)
    let minSeen: Int

    init(minSeen: Int = 2) { self.minSeen = minSeen }

    var version: Int { lock.lock(); defer { lock.unlock() }; return _version }
    var packets: Int { lock.lock(); defer { lock.unlock() }; return _packets }
    /// De vraies lignes de texte ont été lues. Un signal Antiope décodé comme du télétexte donne des milliers de paquets,
    /// mais aucune ligne faite seulement de lettres et d'espaces (mesuré : 0, contre 143 sur une bande très abîmée).
    var real: Bool { lock.lock(); defer { lock.unlock() }; return cleanRows >= 3 }

    func feed(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        pending.append(contentsOf: data)
        var off = 0
        while pending.count - off >= 42 {
            process(pending, off)
            off += 42
        }
        if off > 0 { pending.removeFirst(off) }
        _version += 1
    }

    private func cleanText(_ row: ArraySlice<UInt8>) -> Bool {
        var letters = 0, blanks = 0, seen = Set<UInt8>()
        for b in row {
            let c = b & 0x7F
            if c <= 0x20 { blanks += 1 } else if (0x61...0x7A).contains(c | 0x20) { letters += 1 }
            seen.insert(c)
        }
        return letters >= 22 && letters + blanks >= 37 && seen.count > 10
    }

    private func process(_ p: [UInt8], _ o: Int) {
        let a = ham(p[o]), b = ham(p[o + 1])
        guard a >= 0, b >= 0 else { return }
        _packets += 1
        let mag = (a & 7) == 0 ? 8 : (a & 7)
        let row = (a >> 3) | (b << 1)
        if row >= 1 && row <= 23 && cleanRows < 3 && cleanText(p[(o + 2)..<(o + 42)]) { cleanRows += 1 }
        switch row {
        case 0:
            findService(p[(o + 10)..<(o + 42)])
            var h = [Int]()
            for i in 2...9 { h.append(ham(p[o + i])) }
            guard !h.contains(-1) else { if let prev = current[mag] { close(prev) }; current[mag] = nil; return }
            let units = h[0], tens = h[1]
            var page = (mag << 8) | (tens << 4) | units
            var fallback = false
            var sub = h[2] | ((h[3] & 7) << 4) | (h[4] << 8) | ((h[5] & 3) << 12)
            if units == 0xF && tens == 0xF {
                // En-tête « FF » : normalement du remplissage. Sur certaines cassettes, le numéro de page
                // des vrais en-têtes est illisible et ressort en FF ; on le reprend alors dans le texte
                // de l'en-tête (ex. « tt-TV1  454 di 17 jun »), s'il commence par le chiffre du magazine.
                guard let fromText = pageFromHeaderText(p, o, mag: mag) else { if let prev = current[mag] { close(prev) }; current[mag] = nil; return }
                page = fromText
                sub = 0
                fallback = true
            }
            var byPage = subpages[page] ?? [:]
            let sp: TTSubPage
            if let e = byPage[sub] { sp = e } else {
                sp = TTSubPage()
                byPage[sub] = sp
                subpages[page] = byPage
            }
            if let prev = current[mag] { close(prev) }
            close(sp)
            sp.seen += 1
            if !fallback { sp.real = true }
            let c = h[7]   // C11 C12 C13 C14
            sp.nationalVotes[(((c >> 1) & 1) << 2) | (((c >> 2) & 1) << 1) | ((c >> 3) & 1)] += 1
            sp.header.add(p[(o + 10)..<(o + 42)])
            current[mag] = sp
        case 1...24:
            guard let sp = current[mag] else { return }
            sp.tx[row] = Array(p[(o + 2)..<(o + 42)])
            openPages[ObjectIdentifier(sp)] = sp
        case 30 where mag == 8:
            parse830(p, o)
        default:
            break
        }
    }

    private func close(_ sp: TTSubPage) {
        guard !sp.tx.isEmpty else { return }
        serial += 1
        sp.transmissions += 1
        sp.closeTransmission(serial: serial)
        openPages[ObjectIdentifier(sp)] = nil
    }

    /// Range les diffusions encore ouvertes, pour que l'affichage les prenne en compte.
    private func flushOpen() {
        for sp in openPages.values { close(sp) }
    }

    private func pageFromHeaderText(_ p: [UInt8], _ o: Int, mag: Int) -> Int? {
        var digits: [Int] = []
        var found: Int? = nil
        for i in 10..<42 {
            let b = p[o + i]
            let c = Int(b & 0x7F)
            let isDigit = oddParity(b) && c >= 0x30 && c <= 0x39
            if isDigit { digits.append(c - 0x30) }
            if !isDigit || i == 41 {
                if digits.count == 3 && digits[0] == mag % 10 && mag != 0 {
                    found = (mag << 8) | (digits[1] << 4) | digits[2]
                    break
                }
                if !isDigit { digits = [] }
            }
        }
        return found
    }

    /// Cherche un nom de service connu dans un texte reçu (parité fausse : caractère ignoré, donc nom non reconnu).
    private func findService(_ bytes: ArraySlice<UInt8>) {
        let s = String(decoding: bytes.map { oddParity($0) && $0 & 0x7F >= 0x20 ? $0 & 0x7F : 0x20 }, as: UTF8.self).uppercased()
        for (text, name) in ttServices where s.contains(text) { serviceVotes[name, default: 0] += 1 }
    }

    /// Paquet 8/30 : texte d'état et, en format 1, date (jour julien modifié) et heure UTC de diffusion.
    private func parse830(_ p: [UInt8], _ o: Int) {
        let dc = ham(p[o + 2])
        guard dc >= 0 else { return }
        status.add(p[(o + 22)..<(o + 42)])
        findService(p[(o + 22)..<(o + 42)])
        guard dc >> 1 == 0 else { return }
        let b = (12...17).map { Int(p[o + $0]) }
        let nibbles = [b[0] & 15, b[1] >> 4, b[1] & 15, b[2] >> 4, b[2] & 15,
                       b[3] >> 4, b[3] & 15, b[4] >> 4, b[4] & 15]
        // chaque chiffre est transmis augmenté de 1
        let digits = nibbles.compactMap { n -> Int? in let d = (n - 1) & 0xF; return d <= 9 ? d : nil }
        guard digits.count == nibbles.count else { return }
        let mjd = digits[0...4].reduce(0) { $0 * 10 + $1 }
        let hh = digits[5] * 10 + digits[6], mm = digits[7] * 10 + digits[8]
        guard hh < 24, mm < 60, mjd > 44239, mjd < 62502 else { return }   // 1980 … 2030
        dayVotes[mjd, default: 0] += 1
        minuteVotes[(mjd - 40587) * 86400 + hh * 3600 + mm * 60, default: 0] += 1
    }

    func pageList() -> [TTPageInfo] {
        lock.lock(); defer { lock.unlock() }
        flushOpen()
        var out: [TTPageInfo] = []
        for (page, subs) in subpages {
            // les pages aux numéros hexadécimaux (A–F) ne sont pas destinées à l'affichage
            guard (page >> 4) & 0xF <= 9, page & 0xF <= 9 else { continue }
            var good = subs.filter { $0.value.transmissions >= minSeen && $0.value.hasRows }
            // en-têtes de remplissage rangés ici d'après leur texte (ex. « RTPtexto 100 ») : écartés
            // dès que la page a été reçue avec son vrai numéro
            if good.values.contains(where: \.real) { good = good.filter { $0.value.real } }
            guard let top = good.values.map(\.transmissions).max() else { continue }
            let keep = good.filter { $0.value.transmissions * 8 >= top }.keys.sorted()
            out.append(TTPageInfo(page: page, subs: keep))
        }
        return out.sorted { $0.page < $1.page }
    }

    func render(page: Int, sub: Int) -> TTPageData? {
        lock.lock(); defer { lock.unlock() }
        flushOpen()
        guard let sp = subpages[page]?[sub] else { return nil }
        var rows = [[UInt8]](repeating: [UInt8](repeating: 0x20, count: 40), count: 25)
        let h = sp.header.result()
        for i in 0..<min(32, h.count) { rows[0][8 + i] = h[i] }
        if let ver = sp.bestVersion {
            for r in 1...24 { if let v = ver.rows[r] { rows[r] = v.result() } }
        }
        return TTPageData(rows: rows, national: sp.national)
    }

    func broadcast() -> TTBroadcastInfo {
        lock.lock(); defer { lock.unlock() }
        var info = TTBroadcastInfo()
        // le plus lu, à partir de 2 lectures ; à égalité, l'ordre de la liste
        var most = 1
        for (_, name) in ttServices { if let n = serviceVotes[name], n > most { most = n; info.service = name } }
        if status.count >= 3 {
            let s = String(status.result().map { $0 < 0x20 ? " " : ttCharacter($0, national: 0) })
                .trimmingCharacters(in: .whitespaces)
            if s.count >= 2 { info.status = s }
        }
        if let (day, n) = dayVotes.max(by: { $0.value < $1.value }), n >= 3 {
            let dayStart = (day - 40587) * 86400
            let firstMinute = minuteVotes.filter { $0.key >= dayStart && $0.key < dayStart + 86400 && $0.value >= 2 }.keys.min()
            info.date = Date(timeIntervalSince1970: TimeInterval(firstMinute ?? dayStart))
            info.hasTime = firstMinute != nil
        }
        return info
    }
}

// MARK: - Mise en page (attributs de la norme)

struct TTCell: Equatable {
    var ch: UInt8 = 0x20
    var fg: UInt8 = 7
    var bg: UInt8 = 0
    var mosaic = false
    var separated = false
    var flash = false
    var conceal = false
    var doubleHeight = false
    var hidden = false        // rangée masquée par une double hauteur au-dessus
    // Antiope seulement
    var doubleWidth = false
    var underlined = false
    var glyph: Character? = nil   // caractère déjà décodé, à la place de `ch` et du jeu national
}

/// Applique les attributs d'espacement (couleurs, mosaïques, double hauteur…) d'une page.
/// `headerPrefix` remplit les colonnes 0–7 de la rangée 0 (numéro de page affiché).
func layoutPage(_ d: TTPageData, headerPrefix: String) -> [[TTCell]] {
    var grid = [[TTCell]](repeating: [TTCell](repeating: TTCell(), count: 40), count: 25)
    var r = 0
    while r < 25 {
        var row = d.rows[r]
        if r == 0 {
            let pre = Array(headerPrefix.utf8.prefix(8))
            for i in 0..<8 { row[i] = i < pre.count ? pre[i] : 0x20 }
        }
        var fg: UInt8 = 7, bg: UInt8 = 0
        var mosaic = false, sep = false, flash = false, conceal = false, dh = false, hold = false
        var held: UInt8 = 0x20, heldSep = false
        var rowHasDH = false
        for c in 0..<40 {
            let b = row[c] & 0x7F
            switch b {                       // attributs « Set-At » : effet sur la case elle-même
            case 0x09: flash = false
            case 0x0C: if dh { held = 0x20 }; dh = false
            case 0x18: conceal = true
            case 0x19: sep = false
            case 0x1A: sep = true
            case 0x1C: bg = 0
            case 0x1D: bg = fg
            case 0x1E: hold = true
            default: break
            }
            var cell = TTCell(fg: fg, bg: bg, flash: flash, conceal: conceal, doubleHeight: dh)
            if b < 0x20 {
                if hold && mosaic && held != 0x20 { cell.ch = held; cell.mosaic = true; cell.separated = heldSep }
            } else if mosaic && (b & 0x20) != 0 {
                cell.ch = b; cell.mosaic = true; cell.separated = sep
                held = b; heldSep = sep
            } else {
                cell.ch = b
            }
            grid[r][c] = cell
            switch b {                       // attributs « Set-After » : effet à partir de la case suivante
            case 0x00...0x07:
                fg = b; if mosaic { held = 0x20 }; mosaic = false; conceal = false
            case 0x08: flash = true
            case 0x0D:
                if r > 0 && r < 23 { if !dh { held = 0x20 }; dh = true; rowHasDH = true }
            case 0x10...0x17:
                fg = b - 0x10; mosaic = true; conceal = false
            case 0x1F: hold = false
            default: break
            }
        }
        if rowHasDH {
            for c in 0..<40 { grid[r + 1][c] = TTCell(bg: grid[r][c].bg, hidden: true) }
            r += 2
        } else {
            r += 1
        }
    }
    return grid
}

// MARK: - Rendu

let ttPalette: [Color] = [
    Color(red: 0, green: 0, blue: 0), Color(red: 1, green: 0, blue: 0),
    Color(red: 0, green: 1, blue: 0), Color(red: 1, green: 1, blue: 0),
    Color(red: 0, green: 0, blue: 1), Color(red: 1, green: 0, blue: 1),
    Color(red: 0, green: 1, blue: 1), Color(red: 1, green: 1, blue: 1),
]

/// Contours des caractères de la police Bedstead (copie du générateur de caractères des téléviseurs),
/// normalisés dans une case unité (0…1, y vers le bas).
final class TTGlyphs: @unchecked Sendable {
    static let shared = TTGlyphs()
    private let lock = NSLock()
    private var cache: [Character: CGPath?] = [:]
    private let fonts: [CTFont]

    private init() {
        var list: [CTFont] = []
        let candidates = [Bundle.main.url(forResource: "bedstead", withExtension: "otf"),
                          webDir.appendingPathComponent("bedstead.otf")]
        for u in candidates.compactMap({ $0 }) {
            if let descs = CTFontManagerCreateFontDescriptorsFromURL(u as CFURL) as? [CTFontDescriptor],
               let d = descs.first {
                list.append(CTFontCreateWithFontDescriptor(d, 100, nil))
                break
            }
        }
        list.append(CTFontCreateWithName("Menlo" as CFString, 100, nil))
        fonts = list
    }

    func path(for ch: Character) -> CGPath? {
        lock.lock(); defer { lock.unlock() }
        if let p = cache[ch] { return p }
        var result: CGPath? = nil
        let utf16 = Array(String(ch).utf16)
        for font in fonts {
            var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
            guard CTFontGetGlyphsForCharacters(font, utf16, &glyphs, utf16.count), glyphs[0] != 0 else { continue }
            var adv = CGSize.zero
            CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphs, &adv, 1)
            let asc = CTFontGetAscent(font), desc = CTFontGetDescent(font)
            guard adv.width > 0, asc + desc > 0 else { continue }
            var t = CGAffineTransform(a: 1 / adv.width, b: 0, c: 0, d: -1 / (asc + desc), tx: 0, ty: asc / (asc + desc))
            result = CTFontCreatePathForGlyph(font, glyphs[0], &t)
            break
        }
        cache[ch] = result
        return result
    }
}

/// Dessin d'une page, indépendant de la cible : `fill(chemin, couleur 0–7)`.
/// Utilisé par l'écran (SwiftUI) et par la sortie NDI (CGContext hors écran).
func teletextShapes(size: CGSize, cells: [[TTCell]], national: Int, reveal: Bool, flashOn: Bool,
                    fill: (CGPath, Int) -> Void) {
    let cw = size.width / 40, chh = size.height / 25
    // fonds
    for r in 0..<25 {
        for c in 0..<40 {
            let bg = Int(cells[r][c].bg)
            guard bg != 0 else { continue }
            fill(CGPath(rect: CGRect(x: CGFloat(c) * cw, y: CGFloat(r) * chh, width: cw + 0.5, height: chh + 0.5), transform: nil), bg)
        }
    }
    // caractères et mosaïques
    let bits: [UInt8] = [0x01, 0x02, 0x04, 0x08, 0x10, 0x40]
    let ys: [CGFloat] = [0, 0.3, 0.7, 1.0]
    for r in 0..<25 {
        for c in 0..<40 {
            let cell = cells[r][c]
            if cell.hidden || (cell.ch == 0x20 && !cell.underlined) { continue }
            if cell.flash && !flashOn { continue }
            if cell.conceal && !reveal { continue }
            let h = cell.doubleHeight ? chh * 2 : chh
            let rect = CGRect(x: CGFloat(c) * cw, y: CGFloat(r) * chh, width: cell.doubleWidth ? cw * 2 : cw, height: h)
            let fg = Int(cell.fg)
            if cell.underlined {
                fill(CGPath(rect: CGRect(x: rect.minX, y: rect.maxY - h * 0.08, width: rect.width + 0.3, height: h * 0.08), transform: nil), fg)
                if cell.ch == 0x20 { continue }
            }
            if cell.mosaic {
                let p = CGMutablePath()
                for i in 0..<6 where cell.ch & bits[i] != 0 {
                    let col = CGFloat(i % 2), row = i / 2
                    var bx = rect.minX + col * cw / 2, bw = cw / 2
                    let by = rect.minY + ys[row] * h
                    var bh = (ys[row + 1] - ys[row]) * h
                    if cell.separated { bx += cw / 6; bw -= cw / 6; bh -= h / 10 }
                    p.addRect(CGRect(x: bx, y: by, width: bw + (cell.separated ? 0 : 0.3), height: bh + (cell.separated ? 0 : 0.3)))
                }
                fill(p, fg)
            } else if cell.ch == 0x7F {
                fill(CGPath(rect: rect, transform: nil), fg)
            } else if let g = TTGlyphs.shared.path(for: cell.glyph ?? ttCharacter(cell.ch, national: national)) {
                var t = CGAffineTransform(a: rect.width, b: 0, c: 0, d: rect.height, tx: rect.minX, ty: rect.minY)
                if let moved = g.copy(using: &t) { fill(moved, fg) }
            }
        }
    }
}

func drawTeletext(_ ctx: inout GraphicsContext, size: CGSize, cells: [[TTCell]], national: Int,
                  reveal: Bool, flashOn: Bool) {
    let c = ctx
    teletextShapes(size: size, cells: cells, national: national, reveal: reveal, flashOn: flashOn) { p, i in
        c.fill(Path(p), with: .color(ttPalette[i]))
    }
}

/// Écran télétexte (format 4:3), redessiné deux fois par seconde pour le clignotement.
struct TeletextScreen: View {
    let cells: [[TTCell]]?
    let national: Int
    let reveal: Bool
    let placeholder: String?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { tl in
            let flashOn = Int(tl.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
            Canvas { ctx, size in
                if let cells {
                    drawTeletext(&ctx, size: size, cells: cells, national: national, reveal: reveal, flashOn: flashOn)
                }
            }
        }
        .background(Color.black)
        .overlay {
            if let placeholder {
                Text(placeholder)
                    .font(TT.font(16))
                    .foregroundStyle(TT.cyan)
                    .multilineTextAlignment(.center)
                    .padding()
            }
        }
    }
}
