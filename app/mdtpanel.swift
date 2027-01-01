// TXT-DIRECT — onglet 6 « MDT » : envoi direct à la Machine du Temps.
// L'interface est la page partagée mdt-panel/mdt.html (identique sous Windows/Linux), affichée dans un WKWebView.
// Ce fichier fournit le pont : connexion par le navigateur (petit serveur local le temps de l'accord),
// clé de session dans le trousseau, requêtes réseau vers MDT/Google uniquement, accès aux fichiers .t42 et aux pages Antiope.
import SwiftUI
import WebKit
import Network
import Security
import AppKit

@MainActor
final class MDTPanel: NSObject, WKScriptMessageHandlerWithReply {
    static let shared = MDTPanel()
    weak var model: AppModel?
    private(set) lazy var webView: WKWebView = makeWebView()

    private static let hosts: Set<String> = [
        "securetoken.googleapis.com",
        "vdias-machine-du-temps-default-rtdb.europe-west1.firebasedatabase.app",
        "www.valentindias.fr",
    ]
    private static let keychainService = "TXT-DIRECT · Machine du Temps"

    private func makeWebView() -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "txt")
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.underPageBackgroundColor = .black
        if let dir = Bundle.main.resourceURL?.appendingPathComponent("mdt-panel") {
            wv.loadFileURL(dir.appendingPathComponent("mdt.html"), allowingReadAccessTo: dir)
        }
        return wv
    }

    // MARK: Événements vers la page
    func languageChanged() { js("window.mdtSetLang && mdtSetLang(\(langIndex))") }
    func capturesChanged() { js("window.mdtRefresh && mdtRefresh()") }
    private func js(_ s: String) { if model != nil { webView.evaluateJavaScript(s, completionHandler: nil) } }
    private var langIndex: Int { Lang.allCases.firstIndex(of: appLang) ?? 0 }

    // MARK: Appels de la page
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard let body = message.body as? [String: Any], let call = body["call"] as? String else { replyHandler(nil, "call"); return }
        let args = body["args"] as? [String: Any] ?? [:]
        Task { @MainActor in
            do { replyHandler(["result": try await self.handle(call, args) ?? NSNull()], nil) }
            catch { replyHandler(nil, (error as? MDTError)?.code ?? error.localizedDescription) }
        }
    }

    struct MDTError: Error { let code: String }

    private func handle(_ call: String, _ a: [String: Any]) async throws -> Any? {
        switch call {
        case "env":
            let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
            return ["lang": langIndex, "version": v]
        case "login":
            guard let url = a["url"] as? String, url.hasPrefix("https://www.valentindias.fr/") else { throw MDTError(code: "url") }
            return try await LoopbackLogin.run(base: url)
        case "secretGet": return keychainGet()
        case "secretSet":
            guard let v = a["value"] as? String else { throw MDTError(code: "value") }
            try keychainSet(v); return true
        case "secretDelete": keychainDelete(); return true
        case "http": return try await http(a)
        case "listT42": return listT42()
        case "pickT42": return pickT42()
        case "readFile":
            guard let p = a["path"] as? String, p.lowercased().hasSuffix(".t42") || p.lowercased().hasSuffix("-antiope.json") else { throw MDTError(code: "fichier") }
            return try Data(contentsOf: URL(fileURLWithPath: p)).base64EncodedString()
        case "openURL":
            if let s = a["url"] as? String, s.hasPrefix("https://www.valentindias.fr/"), let u = URL(string: s) { NSWorkspace.shared.open(u) }
            return true
        default: throw MDTError(code: "call")
        }
    }

    // MARK: Réseau (MDT et Google seulement)
    private func http(_ a: [String: Any]) async throws -> Any {
        guard let s = a["url"] as? String, let url = URL(string: s), url.scheme == "https",
              let h = url.host, Self.hosts.contains(h) else { throw MDTError(code: "host") }
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = a["method"] as? String ?? "GET"
        for (k, v) in a["headers"] as? [String: String] ?? [:] { req.setValue(v, forHTTPHeaderField: k) }
        if let b = a["body"] as? String, let d = Data(base64Encoded: b) { req.httpBody = d }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            return ["status": (resp as? HTTPURLResponse)?.statusCode ?? 0, "body": data.base64EncodedString()]
        } catch { throw MDTError(code: "net") }
    }

    // MARK: Trousseau
    private var kcQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.keychainService, kSecAttrAccount as String: "session"]
    }
    private func keychainGet() -> String? {
        var q = kcQuery; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    private func keychainSet(_ v: String) throws {
        keychainDelete()
        var q = kcQuery
        q[kSecValueData as String] = Data(v.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let st = SecItemAdd(q as CFDictionary, nil)
        if st != errSecSuccess { throw MDTError(code: "trousseau \(st)") }
    }
    private func keychainDelete() { SecItemDelete(kcQuery as CFDictionary) }

    // MARK: Fichiers
    private func entry(_ u: URL) -> [String: Any] {
        let attrs = try? FileManager.default.attributesOfItem(atPath: u.path)
        let sq = u.deletingPathExtension().path + "-squash.t42"
        return ["path": u.path, "name": u.lastPathComponent,
                "size": (attrs?[.size] as? NSNumber)?.intValue ?? 0,
                "mtime": ((attrs?[.modificationDate] as? Date) ?? Date()).timeIntervalSince1970 * 1000,
                "antiope": u.pathExtension.lowercased() == "json",
                "squash": u.pathExtension.lowercased() == "t42" && FileManager.default.fileExists(atPath: sq) ? sq : NSNull()]
    }
    private func listT42() -> [[String: Any]] {
        guard let dir = model?.outFolder,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        let t42 = files.filter { $0.pathExtension.lowercased() == "t42" && !$0.lastPathComponent.lowercased().hasSuffix("-squash.t42") }
        let antiope = files.filter { $0.lastPathComponent.hasSuffix("-antiope") }.map(antiopeFile)
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        // la capture ouverte dans l'app, même si elle est dans un autre dossier
        let current = currentFiles()
        var all = t42 + antiope
        all += current.filter { c in !all.contains { $0.path == c.path } }
        return all
            .map { u in var e = entry(u); e["current"] = current.contains { $0.path == u.path }; return e }.sorted { ($0["mtime"] as? Double ?? 0) > ($1["mtime"] as? Double ?? 0) }
    }
    /// Télétexte et pages Antiope de la capture ouverte (la page en fait une seule entrée).
    private func currentFiles() -> [URL] {
        guard let m = model, let v = m.selectedVBI else { return [] }
        if m.pagesOnly { return [v] }
        let t42 = m.paths(for: v).t42, json = antiopeFile(m.antiopeFolder(v))
        return (fileSize(t42) > 0 ? [t42] : []) + (FileManager.default.fileExists(atPath: json.path) ? [json] : [])
    }
    private func pickT42() -> Any? {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.init(filenameExtension: "t42") ?? .data, .json]
        p.directoryURL = model?.outFolder
        guard p.runModal() == .OK, var u = p.url else { return nil }
        let name = u.lastPathComponent
        if name.lowercased().hasSuffix("-squash.t42") {
            let full = u.deletingLastPathComponent().appendingPathComponent(String(name.dropLast("-squash.t42".count)) + ".t42")
            if FileManager.default.fileExists(atPath: full.path) { u = full }
        }
        return entry(u)
    }
}

// MARK: - Connexion par le navigateur

/// Ouvre connect-txt.html dans le navigateur et attend, sur http://127.0.0.1:port, la clé que la page y renvoie
/// après « Autoriser TXT-DIRECT ». Un code aléatoire (state) empêche toute autre page de s'y substituer. 5 min max.
@MainActor
enum LoopbackLogin {
    private static var current: NWListener?

    static func run(base: String) async throws -> String {
        current?.cancel(); current = nil
        var rnd = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, rnd.count, &rnd)
        let state = rnd.map { String(format: "%02x", $0) }.joined()
        guard let page = Bundle.main.url(forResource: "callback", withExtension: "html", subdirectory: "mdt-panel").flatMap({ try? Data(contentsOf: $0) })
        else { throw MDTPanel.MDTError(code: "callback") }

        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        current = listener

        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            var done = false
            func finish(_ r: Result<String, Error>) {
                MainActor.assumeIsolated {   // tout se passe sur la file principale
                    guard !done else { return }
                    done = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { listener.cancel() }
                    if current === listener { current = nil }
                    if case .success = r { NSApp.activate(ignoringOtherApps: true) }
                    cont.resume(with: r)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 300) { finish(.failure(MDTPanel.MDTError(code: "timeout"))) }

            listener.newConnectionHandler = { conn in
                conn.start(queue: .main)
                readRequest(conn, Data()) { method, path, body in
                    func send(_ code: Int, _ type: String, _ data: Data) {
                        let head = "HTTP/1.1 \(code) \(code == 200 ? "OK" : "Error")\r\nContent-Type: \(type)\r\nContent-Length: \(data.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
                        conn.send(content: Data(head.utf8) + data, completion: .contentProcessed { _ in conn.cancel() })
                    }
                    if method == "GET" && path.hasPrefix("/callback") {
                        send(200, "text/html; charset=utf-8", page)
                    } else if method == "POST" && path == "/token" {
                        let j = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
                        let st = j?["state"] as? String ?? "", rt = j?["rt"] as? String ?? ""
                        let ok = st.count == state.count && Data(st.utf8).elementsEqual(Data(state.utf8)) && rt.count > 20
                        send(ok ? 200 : 400, "text/plain", Data((ok ? "ok" : "no").utf8))
                        if ok { MainActor.assumeIsolated { finish(.success(rt)) } }
                    } else {
                        send(404, "text/plain", Data())
                    }
                }
            }
            listener.stateUpdateHandler = { st in
                MainActor.assumeIsolated {
                    switch st {
                    case .ready:
                        guard let port = listener.port?.rawValue,
                              let url = URL(string: "\(base)?port=\(port)&state=\(state)") else { finish(.failure(MDTPanel.MDTError(code: "port"))); return }
                        NSWorkspace.shared.open(url)
                    case .failed(let e): finish(.failure(e))
                    default: break
                    }
                }
            }
            listener.start(queue: .main)
        }
    }

    /// Lit une requête HTTP simple (en-têtes + corps selon Content-Length, 20 ko max).
    private nonisolated static func readRequest(_ c: NWConnection, _ acc: Data, _ done: @escaping (String, String, Data) -> Void) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, eof, err in
            var buf = acc; if let d = data { buf.append(d) }
            if err != nil || buf.count > 20000 { c.cancel(); return }
            if let r = buf.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buf[..<r.lowerBound], as: UTF8.self)
                let lines = head.components(separatedBy: "\r\n")
                let parts = (lines.first ?? "").split(separator: " ")
                let len = lines.dropFirst().compactMap { l -> Int? in
                    let kv = l.split(separator: ":", maxSplits: 1)
                    return kv.count == 2 && kv[0].lowercased() == "content-length" ? Int(kv[1].trimmingCharacters(in: .whitespaces)) : nil
                }.first ?? 0
                let body = buf[r.upperBound...]
                if body.count >= len || eof {
                    done(parts.count > 0 ? String(parts[0]) : "", parts.count > 1 ? String(parts[1]) : "", Data(body.prefix(len)))
                    return
                }
            } else if eof { c.cancel(); return }
            readRequest(c, buf, done)
        }
    }
}

// MARK: - Vue SwiftUI

struct MDTPanelView: NSViewRepresentable {
    @ObservedObject var m: AppModel
    func makeNSView(context: Context) -> NSView {
        let p = MDTPanel.shared
        p.model = m
        let box = NSView()
        let wv = p.webView
        wv.removeFromSuperview()
        wv.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(wv)
        NSLayoutConstraint.activate([wv.leadingAnchor.constraint(equalTo: box.leadingAnchor), wv.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                                     wv.topAnchor.constraint(equalTo: box.topAnchor), wv.bottomAnchor.constraint(equalTo: box.bottomAnchor)])
        p.capturesChanged()
        return box
    }
    func updateNSView(_ v: NSView, context: Context) {}
}
