#!/bin/zsh
# Service reconnu dans l'en-tête des pages : mêmes réponses de app/teletext.swift (Mac) et windows/app/teletext.js.
set -e
R="${0:A:h}/.."; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
node "${0:A:h}/service.js" "$T"
cat > "$T/essai.swift" <<'S'
import Foundation
func tr(_ fr: String, _ en: String, _ pt: String, _ es: String, _ de: String, _ it: String) -> String { fr }
@main struct Essai { static func main() {
    for f in CommandLine.arguments.dropFirst() {
        let s = TeletextStore(); s.feed(FileManager.default.contents(atPath: f)!)
        print((f as NSString).lastPathComponent, s.pageList().count, s.broadcast().service ?? "-")
    }
} }
S
sed '/^\/\/ MARK: - Mise en page/,$d' "$R/app/teletext.swift" > "$T/store.swift"   # sans la partie affichage
swiftc -swift-version 5 -parse-as-library -o "$T/essai" "$T/essai.swift" "$T/store.swift"
"$T/essai" "$T"/*.t42 > "$T/mac.txt"
diff "$T/js.txt" "$T/mac.txt" && echo "Mac = Windows/Linux : OK"
