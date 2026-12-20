import Foundation

// MARK: - Export HTML des pages télétexte
//
// Les pages sont écrites à partir du même assemblage que l'aperçu (TeletextStore) : toutes les diffusions
// d'une page sont cumulées rangée par rangée, comme sur un téléviseur, et le jeu de caractères est celui
// indiqué par la chaîne (ou choisi dans l'app). Le décodeur vhs-teletext, lui, garde chaque diffusion à part
// (pages à trous quand la chaîne n'envoie qu'une partie des rangées à chaque fois) et ne connaît pas les
// jeux de caractères latins (« £ » au lieu de « ç »).
//
// Format identique à celui de « teletext html » (classes .subpage .row .fN .bN .dh .fl .cn), pour que le
// rendu « téléviseur » de teletext-web (CSS, carrousel, navigation au clavier) s'applique tel quel.

/// Écrit une page HTML par numéro de page dans `dir` ; renvoie le nombre de pages écrites.
/// `charset` : jeu de caractères imposé, ou -1 pour celui annoncé par la chaîne sur chaque page.
@discardableResult
func exportTeletextHTML(store: TeletextStore, to dir: URL, charset: Int) -> Int {
    let list = store.pageList()
    let existing = Set(list.map { String(format: "%03X", $0.page) })
    var written = 0
    for info in list {
        let label = String(format: "%03X", info.page)
        var subs: [String] = []
        for sub in info.subs {
            guard let d = store.render(page: info.page, sub: sub) else { continue }
            let national = charset >= 0 ? charset : d.national
            let cells = layoutPage(d, headerPrefix: "   P\(label)")
            let rows = cells.map { ttHTMLRow($0, national: national, pages: existing) }.joined()
            subs.append("<div class=\"subpage\" id=\"\(String(format: "%04X", sub))\">\(rows)</div>")
        }
        guard !subs.isEmpty else { continue }
        let html = """
        <html>
            <head>
                <meta http-equiv="Content-Type" content="text/html; charset=utf-8">
                <title>Page \(label)</title>
                <link rel="stylesheet" type="text/css" href="teletext.css" title="Default Style"/>
                <link rel="alternative stylesheet" type="text/css" href="teletext-noscanlines.css" title="No Scanlines"/>
                <script type="text/javascript" src="cssswitch.js"></script>
            </head>
            <body onload="set_style_from_cookie()">
            \(subs.joined(separator: "\n    "))
            </body>
        </html>

        """
        if (try? html.write(to: dir.appendingPathComponent("\(label).html"), atomically: true, encoding: .utf8)) != nil {
            written += 1
        }
    }
    return written
}

/// Une rangée : suites de cases aux mêmes attributs regroupées dans un <span>, numéros de page en liens.
private func ttHTMLRow(_ row: [TTCell], national: Int, pages: Set<String>) -> String {
    var out = "<span class=\"row\">"
    var i = 0
    while i < row.count {
        let a = row[i]
        var j = i
        var text = ""
        while j < row.count {
            let c = row[j]
            guard c.fg == a.fg, c.bg == a.bg, c.flash == a.flash, c.conceal == a.conceal,
                  c.doubleHeight == a.doubleHeight else { break }
            text.append(ttHTMLChar(c, national: national))
            j += 1
        }
        var cls = "f\(a.fg) b\(a.bg)"
        if a.doubleHeight { cls += " dh" }
        if a.flash { cls += " fl" }
        if a.conceal { cls += " cn" }
        out += "<span class=\"\(cls)\">\(ttHTMLLinks(text, pages: pages))</span>"
        i = j
    }
    return out + "</span>"
}

/// Caractère d'une case : mosaïques dans la zone privée de la police Bedstead (comme vhs-teletext),
/// sinon le caractère du jeu national.
private func ttHTMLChar(_ c: TTCell, national: Int) -> Character {
    if c.hidden { return " " }
    if c.mosaic {
        let base: UInt32 = c.separated ? 0xEDE0 : 0xEE00
        return Character(UnicodeScalar(base + UInt32(c.ch & 0x7F))!)
    }
    let b = c.ch & 0x7F
    return b < 0x20 ? " " : ttCharacter(b, national: national)
}

/// Échappe le texte et transforme en liens les numéros de page à 3 chiffres qui existent dans l'export.
private func ttHTMLLinks(_ s: String, pages: Set<String>) -> String {
    var out = ""
    let chars = Array(s)
    var k = 0
    func esc(_ ch: Character) -> String {
        switch ch { case "&": return "&amp;"; case "<": return "&lt;"; case ">": return "&gt;"; default: return String(ch) }
    }
    while k < chars.count {
        if k + 3 <= chars.count,
           chars[k...(k + 2)].allSatisfy({ $0.isASCII && $0.isNumber }),
           k == 0 || !(chars[k - 1].isASCII && chars[k - 1].isNumber),
           k + 3 == chars.count || !(chars[k + 3].isASCII && chars[k + 3].isNumber) {
            let n = String(chars[k...(k + 2)])
            if pages.contains(n) {
                out += "<a href=\"\(n).html\">\(n)</a>"
                k += 3
                continue
            }
        }
        out += esc(chars[k])
        k += 1
    }
    return out
}
