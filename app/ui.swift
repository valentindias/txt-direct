// Interface « façon télétexte » : fond noir, police Bedstead (générateur de caractères des téléviseurs),
// les 8 couleurs du télétexte, bandeaux de rubrique, touches Fastext colorées.
import SwiftUI
import AppKit
import CoreText

// MARK: - Thème

/// Majuscules sans accents : la police des téléviseurs n'a pas de capitales accentuées dignes de ce nom
/// (le télétexte français écrivait d'ailleurs « TELETEXTE » en capitales).
func ttUpper(_ s: String) -> String {
    s.uppercased(with: appLang.locale).folding(options: .diacriticInsensitive, locale: appLang.locale)
}

enum TT {
    static let black   = Color(red: 0, green: 0, blue: 0)
    static let red     = Color(red: 1, green: 0.13, blue: 0.13)
    static let green   = Color(red: 0.1, green: 1, blue: 0.1)
    static let yellow  = Color(red: 1, green: 1, blue: 0.1)
    static let blue    = Color(red: 0.1, green: 0.25, blue: 1)
    static let magenta = Color(red: 1, green: 0.15, blue: 1)
    static let cyan    = Color(red: 0.1, green: 1, blue: 1)
    static let orange  = Color(red: 1, green: 0.6, blue: 0.1)
    static let white   = Color(red: 1, green: 1, blue: 1)
    static let dim     = Color(white: 0.55)
    static let panel   = Color(white: 0.09)

    /// Police Bedstead (enregistrée au lancement) ; repli sur Menlo.
    static func font(_ size: CGFloat) -> Font { fontRegistered ? .custom("Bedstead", size: size) : .system(size: size, design: .monospaced) }
    nonisolated(unsafe) static var fontRegistered = false

    static func registerFont() {
        let candidates = [Bundle.main.url(forResource: "bedstead", withExtension: "otf"),
                          webDir.appendingPathComponent("bedstead.otf")]
        for u in candidates.compactMap({ $0 }) where FileManager.default.fileExists(atPath: u.path) {
            var err: Unmanaged<CFError>?
            if CTFontManagerRegisterFontsForURL(u as CFURL, .process, &err) || NSFont(name: "Bedstead", size: 12) != nil {
                fontRegistered = true
                return
            }
        }
    }
}

/// Texte télétexte : police Bedstead, majuscules facultatives.
struct TTText: View {
    let text: String
    var size: CGFloat = 14
    var color: Color = TT.white
    var upper = false
    init(_ text: String, size: CGFloat = 14, color: Color = TT.white, upper: Bool = false) {
        self.text = text; self.size = size; self.color = color; self.upper = upper
    }
    var body: some View {
        Text(upper ? ttUpper(text) : text)
            .font(TT.font(size))
            .foregroundStyle(color)
    }
}

/// Texte en double hauteur, comme le code de contrôle 0x0D du télétexte.
struct TTDoubleHeight: View {
    let text: String
    var size: CGFloat = 16
    var color: Color = TT.yellow
    var body: some View {
        Text(text)
            .font(TT.font(size))
            .foregroundStyle(color)
            .scaleEffect(x: 1, y: 2, anchor: .center)
            .frame(height: size * 2.1)
    }
}

/// Bande décorative en mosaïques (« sextants ») qui s'effiloche vers la droite, comme les bandeaux des pages d'accueil.
struct MosaicStrip: View {
    let color: Color
    var seed: UInt64 = 7
    // motifs de 6 cellules (bits : haut-g, haut-d, milieu-g, milieu-d, bas-g, bas-d), du plein au vide
    private static let ramp: [Int] = [0x3F, 0x3F, 0x3F, 0x2F, 0x3D, 0x2D, 0x1E, 0x25, 0x1A, 0x24, 0x09, 0x20, 0x02, 0x10, 0x00]
    var body: some View {
        Canvas { ctx, size in
            let cw: CGFloat = 10, h = size.height
            let n = Int(size.width / cw)
            guard n > 0 else { return }
            var p = Path()
            for i in 0..<n {
                // position dans la rampe, avec un léger décalage propre à chaque bandeau
                let t = Double(i) / Double(n)
                let k = min(MosaicStrip.ramp.count - 1, Int(t * Double(MosaicStrip.ramp.count) + Double((seed + UInt64(i)) % 2)))
                let bits = MosaicStrip.ramp[k]
                for b in 0..<6 where bits & (1 << b) != 0 {
                    let col = CGFloat(b % 2), row = CGFloat(b / 2)
                    p.addRect(CGRect(x: CGFloat(i) * cw + col * cw / 2, y: row * h / 3, width: cw / 2 + 0.3, height: h / 3 + 0.3))
                }
            }
            ctx.fill(p, with: .color(color))
        }
        .frame(height: 18)
    }
}

/// Bouton plein façon touche Fastext.
struct TTButtonStyle: ButtonStyle {
    var bg: Color
    var fg: Color = TT.black
    var size: CGFloat = 14
    var wide = false
    func makeBody(configuration: Configuration) -> some View {
        TTButtonBody(configuration: configuration, bg: bg, fg: fg, size: size, wide: wide)
    }
    private struct TTButtonBody: View {
        let configuration: Configuration
        let bg: Color, fg: Color, size: CGFloat, wide: Bool
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .font(TT.font(size))
                .foregroundStyle(fg)
                .padding(.horizontal, wide ? 16 : 9)
                .padding(.vertical, wide ? 8 : 4)
                .background(bg.opacity(configuration.isPressed ? 0.65 : 1))
                .opacity(enabled ? 1 : 0.3)
                .contentShape(Rectangle())
        }
    }
}

/// Choix exclusif sous forme de pavés colorés.
struct TTChoice<T: Hashable>: View {
    @Binding var selection: T
    let options: [(T, String)]
    var color: Color = TT.cyan
    var body: some View {
        HStack(spacing: 4) {
            ForEach(options.indices, id: \.self) { i in
                let (v, label) = options[i]
                Button { selection = v } label: { Text(ttUpper(label)) }
                    .buttonStyle(TTButtonStyle(bg: selection == v ? color : TT.panel, fg: selection == v ? TT.black : color, size: 13))
            }
        }
    }
}

/// Case à cocher télétexte.
struct TTCheck: View {
    @Binding var isOn: Bool
    let label: String
    var color: Color = TT.green
    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 8) {
                ZStack {
                    Rectangle().stroke(color, lineWidth: 2).frame(width: 14, height: 14)
                    if isOn { Rectangle().fill(color).frame(width: 8, height: 8) }
                }
                TTText(label, size: 13, color: isOn ? TT.white : TT.dim)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Rubrique : bandeau coloré numéroté + contenu.
struct TTSection<Content: View>: View {
    let number: Int
    let title: String
    let color: Color
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(" \(number) ")
                    .font(TT.font(17)).foregroundStyle(TT.black)
                    .padding(.vertical, 3)
                    .background(color)
                Text("  " + ttUpper(title))
                    .font(TT.font(17)).foregroundStyle(color)
                    .fixedSize()
                MosaicStrip(color: color, seed: UInt64(number * 97))
                    .padding(.leading, 10)
            }
            VStack(alignment: .leading, spacing: 11) { content }
                .padding(.top, 12)
                .padding(.leading, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TTStat: View {
    let label: String
    let value: String
    var color: Color = TT.white
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            TTText(label, size: 11, color: TT.cyan, upper: true).lineLimit(1)
            TTText(value, size: 19, color: color).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TTHint: View {
    let text: String
    var color: Color = TT.dim
    var body: some View {
        Text(text).font(TT.font(12)).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Bande du signal VBI, sous l'écran vidéo : trame 1 (lignes 6–23) en haut, trame 2 (318–335) en bas.
struct VBIStrip: View {
    let image: NSImage?
    let frame: Int64
    var body: some View {
        ZStack {
            Rectangle().fill(TT.panel)
            if let img = image {
                Image(nsImage: img)          // remplacée sur place, sans fondu
                    .interpolation(.none)
                    .resizable()
            }
            GeometryReader { g in
                Rectangle().fill(TT.magenta.opacity(0.8)).frame(height: 1).offset(y: g.size.height / 2)
            }
        }
        .overlay(Rectangle().stroke(TT.magenta.opacity(0.5), lineWidth: 1))
        .help(tr("Signal VBI : motifs verticaux réguliers = télétexte · lignes grises unies = pas de données. Non enregistré.", "VBI signal: regular vertical patterns = teletext · plain grey lines = no data. Not recorded.", "Sinal VBI: padrões verticais regulares = teletexto · linhas cinzentas lisas = sem dados. Não gravado.", "Señal VBI: patrones verticales regulares = teletexto · líneas grises lisas = sin datos. No se graba.", "VBI-Signal: regelmäßige senkrechte Muster = Videotext · einfarbig graue Zeilen = keine Daten. Wird nicht aufgezeichnet.", "Segnale VBI: motivi verticali regolari = teletext · righe grigie uniformi = nessun dato. Non registrato."))
    }
}

/// Écran carré à contour gris, commun à la vidéo et au télétexte.
struct TTScreenFrame<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ZStack { Rectangle().fill(TT.black); content }
            .aspectRatio(4.0 / 3.0, contentMode: .fit)
            .clipped()
            .padding(2)
            .overlay(Rectangle().stroke(Color(white: 0.45), lineWidth: 2))
    }
}

/// Étiquette pleine (« chip ») façon télétexte.
struct TTChip: View {
    let text: String
    var bg: Color
    var fg: Color = TT.black
    var size: CGFloat = 14
    var body: some View {
        Text(" " + text + " ").font(TT.font(size)).foregroundStyle(fg).padding(.vertical, 1).background(bg)
    }
}

/// Étiquette de même gabarit que les boutons (TTButtonStyle, taille 12) : VIDÉO, TÉLÉTEXTE.
struct TTLabel: View {
    let text: String
    var bg: Color
    var fg: Color = TT.black
    var body: some View {
        Text(text).font(TT.font(12)).foregroundStyle(fg)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(bg)
    }
}

// MARK: - Onglets

enum UITab: Int, CaseIterable, Identifiable {
    case source = 1, capture, teletext, log, settings, mdt
    var id: Int { rawValue }
    var color: Color {
        switch self { case .source: TT.cyan; case .capture: TT.green; case .teletext: TT.yellow; case .log: TT.magenta; case .settings: TT.red; case .mdt: TT.orange }
    }
    var title: String {
        switch self {
        case .source:   tr("Source", "Source", "Fonte", "Fuente", "Quelle", "Sorgente")
        case .capture:  tr("Capture", "Capture", "Captura", "Captura", "Aufnahme", "Cattura")
        case .teletext: tr("Télétexte", "Teletext", "Teletexto", "Teletexto", "Videotext", "Teletext")
        case .log:      tr("Journal", "Log", "Registo", "Registro", "Protokoll", "Registro")
        case .settings: tr("Paramètres", "Settings", "Definições", "Ajustes", "Einstellungen", "Impostazioni")
        case .mdt:      "MDT"
        }
    }
}

// MARK: - Fenêtre

struct ContentView: View {
    @ObservedObject var m: AppModel

    var body: some View {
        VStack(spacing: 0) {
            TTHeaderBar(m: m)
            GeometryReader { g in
                let gap: CGFloat = 16
                let screenW = ((g.size.width - gap * 3) / 2).rounded(.down)
                VStack(spacing: 14) {
                    recordBar
                    // En haut : les écrans
                    if m.uiTab != .mdt {   // onglet MDT : toute la hauteur pour le formulaire d'envoi
                        HStack(alignment: .top, spacing: gap) {
                            VideoPanel(m: m).frame(width: screenW)
                            TeletextPanel(m: m).frame(width: screenW)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    // En bas : les menus, en onglets
                    VStack(spacing: 0) {
                        tabBar
                        Rectangle().fill(m.uiTab.color).frame(height: 3)
                        tabContent
                            .padding(.top, 12)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
                .padding(.horizontal, gap).padding(.top, 14).padding(.bottom, 10)
            }
            TTFooterBar(m: m)
        }
        .background(TT.black)
        .background(WindowConfigurator())
        .ignoresSafeArea(edges: .top)
        .frame(minWidth: 1200, minHeight: 860)   // + barre de titre (≈ 32 pt) = fenêtre 4:3 de 1200 × 900
        .preferredColorScheme(.dark)
        .tint(TT.cyan)
    }

    // Barre d'onglets façon touches Fastext + bouton d'enregistrement toujours accessible
    var tabBar: some View {
        HStack(spacing: 6) {
            ForEach(UITab.allCases) { t in
                let sel = t == m.uiTab
                Button { m.uiTab = t } label: {
                    HStack(spacing: 0) {
                        Text(" \(t.rawValue) ").foregroundStyle(TT.black).background(t.color)
                        Text(" " + (t == .teletext && m.showAntiope ? "ANTIOPE" : ttUpper(t.title)) + " ").foregroundStyle(sel ? TT.black : t.color)
                        if t == .teletext && !m.ttPages.isEmpty {
                            Text("\(m.ttPages.count) ").foregroundStyle(sel ? TT.black : TT.white).font(TT.font(12))
                        }
                        if t == .log, let last = m.log.last, last.isError {
                            Text("! ").foregroundStyle(sel ? TT.black : TT.red)
                        }
                    }
                    .font(TT.font(16))
                    .padding(.vertical, 4)
                    .background(sel ? t.color : TT.panel)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(t.rawValue)")), modifiers: [.command])
                .help("⌘\(t.rawValue)")
            }
            Spacer(minLength: 0)
        }
    }

    // Au-dessus des écrans : état de la capture et bouton d'enregistrement
    var recordBar: some View {
        HStack(spacing: 12) {
            if m.isCapturing {
                Button { m.stopCapture() } label: { Text("■ " + ttUpper(tr("Arrêter", "Stop", "Parar", "Detener", "Stopp", "Arresta"))) }
                    .buttonStyle(TTButtonStyle(bg: TT.red, fg: TT.white, size: 16))
                    .keyboardShortcut(".", modifiers: [.command])
            } else {
                Button { m.startCapture() } label: { Text("● " + ttUpper(tr("Enregistrer", "Record", "Gravar", "Grabar", "Aufnehmen", "Registra"))) }
                    .buttonStyle(TTButtonStyle(bg: TT.green, size: 16))
                    .disabled(!m.deviceReady || m.isDecoding)
                    .keyboardShortcut("r", modifiers: [.command])
            }
            captureHint
            Spacer(minLength: 0)
        }
        .frame(height: 32)
    }

    @ViewBuilder var tabContent: some View {
        switch m.uiTab {
        case .source:   sourceTab
        case .capture:  captureTab
        case .teletext: teletextTab
        case .log:      logTab
        case .settings: settingsTab
        case .mdt:      MDTPanelView(m: m).padding(.horizontal, -16)
        }
    }

    @ViewBuilder var captureHint: some View {
        if !m.isCapturing && !m.host.present {
            TTHint(text: tr("Branche d'abord le boîtier.", "Plug in the device first.", "Liga primeiro o dispositivo.", "Conecta primero el dispositivo.", "Schließe zuerst das Gerät an.", "Collega prima il dispositivo."), color: TT.yellow)
        } else if !m.isCapturing && m.deviceBusy {
            TTHint(text: tr("Débranche puis rebranche le boîtier.", "Unplug and replug the device.", "Desliga e volta a ligar o dispositivo.", "Desconecta y vuelve a conectar el dispositivo.", "Gerät abziehen und wieder anschließen.", "Scollega e ricollega il dispositivo."), color: TT.red)
        } else if m.isCapturing && !m.captureReady {
            TTHint(text: tr("Initialisation du boîtier…", "Initialising the device…", "A inicializar o dispositivo…", "Inicializando el dispositivo…", "Gerät wird initialisiert…", "Inizializzazione del dispositivo…"), color: TT.yellow)
        } else if m.isCapturing {
            HStack(spacing: 10) {
                TTText("● REC", size: 15, color: TT.red)
                TTText(formatDuration(m.elapsed), size: 15, color: TT.yellow).monospacedDigit()
            }
        } else {
            EmptyView()
        }
    }

    // 1. Source : boîtier et entrée
    var sourceTab: some View {
        HStack(alignment: .top, spacing: 30) {
            VStack(alignment: .leading, spacing: 10) {
                TTText(tr("Boîtier de capture", "Capture device", "Dispositivo de captura", "Dispositivo de captura", "Aufnahmegerät", "Dispositivo di cattura"), size: 13, color: TT.cyan, upper: true)
                ForEach(CaptureDevice.allCases) { d in
                    let sel = d == m.device
                    Button { m.device = d } label: {
                        HStack(spacing: 10) {
                            ZStack {
                                Rectangle().stroke(TT.cyan, lineWidth: 2).frame(width: 14, height: 14)
                                if sel { Rectangle().fill(TT.cyan).frame(width: 8, height: 8) }
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 10) {
                                    TTText(d.label, size: 16)
                                    deviceTag(d)
                                    if d.untested {
                                        TTChip(text: ttUpper(tr("Non testé", "Untested", "Não testado", "No probado", "Ungetestet", "Non provato")), bg: TT.yellow, fg: TT.black, size: 13)
                                            .help(tr("Pris en charge d'après le pilote Linux, pas encore essayé sur ce boîtier.", "Supported according to the Linux driver, not yet tried on this device.", "Suportado segundo o controlador Linux, ainda não testado neste dispositivo.", "Compatible según el controlador de Linux, aún no probado con este dispositivo.", "Laut Linux-Treiber unterstützt, mit diesem Gerät noch nicht getestet.", "Supportato in base al driver Linux, non ancora provato su questo dispositivo."))
                                    }
                                }
                                TTText("\(d.chip) · \(d.usbID) · " + deviceStatus(d), size: 12, color: TT.dim)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .background(sel ? TT.blue.opacity(0.35) : TT.panel)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(m.isCapturing && !sel)
                }
                if !m.host.present {
                    TTHint(text: tr("Branche le boîtier sur un port USB du Mac : il sera détecté automatiquement.", "Plug the device into a USB port on the Mac: it will be detected automatically.", "Liga o dispositivo a uma porta USB do Mac: será detetado automaticamente.", "Conecta el dispositivo a un puerto USB del Mac: se detectará automáticamente.", "Schließe das Gerät an einen USB-Anschluss des Mac an: Es wird automatisch erkannt.", "Collega il dispositivo a una porta USB del Mac: sarà rilevato automaticamente."), color: TT.yellow)
                } else if m.deviceBusy {
                    TTHint(text: tr("Bloqué par macOS après un arrêt brutal : débranche puis rebranche le boîtier.", "Locked by macOS after a forced stop: unplug and replug the device.", "Bloqueado pelo macOS após uma paragem forçada: desliga e volta a ligar o dispositivo.", "Bloqueado por macOS tras una parada brusca: desconecta y vuelve a conectar el dispositivo.", "Nach einem abrupten Stopp von macOS gesperrt: Gerät abziehen und wieder anschließen.", "Bloccato da macOS dopo una chiusura brusca: scollega e ricollega il dispositivo."), color: TT.red)
                } else if m.host.hubs > 0 {
                    TTHint(text: tr("Astuce : branche-le directement sur le Mac plutôt que via un hub.", "Tip: plug it directly into the Mac rather than through a hub.", "Dica: liga-o diretamente ao Mac em vez de usar um hub.", "Consejo: conéctalo directamente al Mac en lugar de a través de un hub.", "Tipp: Schließe es direkt am Mac an statt über einen Hub.", "Consiglio: collegalo direttamente al Mac anziché tramite un hub."))
                }
                TTHint(text: tr("Le boîtier branché est choisi automatiquement.", "The plugged-in device is selected automatically.", "O dispositivo ligado é escolhido automaticamente.", "El dispositivo conectado se elige automáticamente.", "Das angeschlossene Gerät wird automatisch ausgewählt.", "Il dispositivo collegato viene scelto automaticamente."))
            }
            .frame(maxWidth: 520, alignment: .leading)
            VStack(alignment: .leading, spacing: 10) {
                TTText(tr("Entrée", "Input", "Entrada", "Entrada", "Eingang", "Ingresso"), size: 13, color: TT.cyan, upper: true)
                TTChoice(selection: $m.input, options: m.device.inputs.map { ($0, $0.label) }, color: TT.cyan)
                    .disabled(m.isCapturing)
                TTText(tr("Norme", "Standard", "Norma", "Norma", "Norm", "Standard"), size: 13, color: TT.cyan, upper: true).padding(.top, 6)
                TTChoice(selection: $m.videoStd, options: VideoStd.allCases.map { ($0, $0.label) }, color: TT.cyan)
                    .disabled(m.isCapturing)
            }
            VStack(alignment: .leading, spacing: 10) {
                TTText(tr("Couleur de l'image", "Picture colour", "Cor da imagem", "Color de la imagen", "Bildfarbe", "Colore dell'immagine"), size: 13, color: TT.cyan, upper: true)
                colorRow(tr("Saturation", "Saturation", "Saturação", "Saturación", "Sättigung", "Saturazione"), value: "\(m.colorSat) %",
                         minus: { m.colorSat = max(0, m.colorSat - 10) }, plus: { m.colorSat = min(200, m.colorSat + 10) })
                colorRow(tr("Bleu / rouge", "Blue / red", "Azul / vermelho", "Azul / rojo", "Blau / Rot", "Blu / rosso"),
                         value: m.colorBal == 0 ? "0" : m.colorBal > 0 ? tr("BLEU", "BLUE", "AZUL", "AZUL", "BLAU", "BLU") + " +\(m.colorBal)" : tr("ROUGE", "RED", "VERMELHO", "ROJO", "ROT", "ROSSO") + " +\(-m.colorBal)",
                         minus: { m.colorBal = max(-50, m.colorBal - 5) }, plus: { m.colorBal = min(50, m.colorBal + 5) })
                colorRow(tr("Teinte", "Hue", "Tonalidade", "Tono", "Farbton", "Tinta"), value: m.colorHue > 0 ? "+\(m.colorHue)" : "\(m.colorHue)",
                         minus: { m.colorHue = max(-128, m.colorHue - 4) }, plus: { m.colorHue = min(127, m.colorHue + 4) })
                HStack(spacing: 10) {
                    Button(ttUpper(tr("Réinitialiser", "Reset", "Repor", "Restablecer", "Zurücksetzen", "Ripristina"))) { m.colorSat = 100; m.colorBal = 0; m.colorHue = 0 }
                        .buttonStyle(TTButtonStyle(bg: TT.panel, fg: TT.white, size: 13))
                }
            }
            .fixedSize()
        }
    }

    func colorRow(_ label: String, value: String, minus: @escaping () -> Void, plus: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            TTText(label, size: 13, color: TT.white, upper: true).frame(width: 140, alignment: .leading)
            Button("−", action: minus).buttonStyle(TTButtonStyle(bg: TT.panel, fg: TT.green, size: 13))
            TTText(value, size: 14, color: TT.yellow).monospacedDigit().frame(width: 84)
            Button("+", action: plus).buttonStyle(TTButtonStyle(bg: TT.panel, fg: TT.green, size: 13))
        }
    }

    func deviceStatus(_ d: CaptureDevice) -> String {
        if d == m.device { return m.host.description.replacingOccurrences(of: " (480 Mb/s)", with: "") }
        return m.plugged.contains(d) ? tr("Branché", "Connected", "Ligado", "Conectado", "Verbunden", "Collegato") : tr("Non branché", "Not connected", "Não ligado", "No conectado", "Nicht verbunden", "Non collegato")
    }

    func deviceTag(_ d: CaptureDevice) -> some View {
        let here = d == m.device ? m.host.present : m.plugged.contains(d)
        let (label, bg, fg): (String, Color, Color) =
            !here ? (tr("ABSENT", "MISSING", "AUSENTE", "AUSENTE", "FEHLT", "ASSENTE"), TT.red, TT.white)
            : d != m.device ? (ttUpper(tr("Branché", "Connected", "Ligado", "Conectado", "Verbunden", "Collegato")), TT.cyan, TT.black)
            : m.deviceBusy ? (ttUpper(tr("BLOQUÉ", "LOCKED", "BLOQUEADO", "BLOQUEADO", "GESPERRT", "BLOCCATO")), TT.red, TT.white)
            : m.host.speed == 1 ? ("USB 1.1", TT.yellow, TT.black)
            : (ttUpper(tr("PRÊT", "READY", "PRONTO", "LISTO", "BEREIT", "PRONTO")), TT.green, TT.black)
        return TTChip(text: label, bg: bg, fg: fg, size: 13)
    }

    // 2. Capture : réglages à gauche, mesures à droite
    var captureTab: some View {
        HStack(alignment: .top, spacing: 30) {
            VStack(alignment: .leading, spacing: 12) {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                    GridRow {
                        TTText(tr("Nom", "Name", "Nome", "Nombre", "Name", "Nome"), size: 13, color: TT.cyan, upper: true)
                        TextField("", text: $m.captureName)
                            .textFieldStyle(.plain)
                            .font(TT.font(15))
                            .foregroundStyle(TT.yellow)
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(TT.blue)
                    }
                    GridRow {
                        TTText(tr("Dossier", "Folder", "Pasta", "Carpeta", "Ordner", "Cartella"), size: 13, color: TT.cyan, upper: true)
                        HStack {
                            TTText(m.outFolder.path.replacingOccurrences(of: home.path, with: "~"), size: 13)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button(ttUpper(tr("Choisir", "Choose", "Escolher", "Elegir", "Wählen", "Scegli"))) { m.chooseFolder() }
                                .buttonStyle(TTButtonStyle(bg: TT.cyan, size: 12))
                        }
                    }
                    GridRow {
                        TTText(tr("Durée", "Duration", "Duração", "Duración", "Dauer", "Durata"), size: 13, color: TT.cyan, upper: true)
                        HStack(spacing: 10) {
                            TTChoice(selection: $m.limitDuration,
                                     options: [(false, tr("Jusqu'à l'arrêt", "Until stopped", "Até parar", "Hasta la parada", "Bis zum Stopp", "Fino all'arresto")), (true, tr("Fixe", "Fixed", "Fixa", "Fija", "Fest", "Fissa"))],
                                     color: TT.green)
                            if m.limitDuration {
                                Button("−") { m.durationMinutes = max(5, m.durationMinutes - 5) }
                                    .buttonStyle(TTButtonStyle(bg: TT.panel, fg: TT.green, size: 13))
                                TTText("\(m.durationMinutes) MIN", size: 14, color: TT.yellow).monospacedDigit()
                                Button("+") { m.durationMinutes = min(600, m.durationMinutes + 5) }
                                    .buttonStyle(TTButtonStyle(bg: TT.panel, fg: TT.green, size: 13))
                            }
                        }
                    }
                }
                TTCheck(isOn: $m.autoDecode, label: tr("Décoder le télétexte en direct", "Decode teletext live", "Descodificar o teletexto em direto", "Decodificar el teletexto en directo", "Videotext live dekodieren", "Decodifica il teletext in diretta"))
                HStack(spacing: 10) {
                    TTCheck(isOn: $m.autoStop, label: tr("Arrêt automatique sans télétexte depuis", "Stop automatically with no teletext for", "Parar automaticamente sem teletexto há", "Parada automática sin teletexto desde hace", "Automatisch stoppen ohne Videotext seit", "Arresto automatico senza teletext da"))
                    Button("−") { m.autoStopMinutes = max(1, m.autoStopMinutes - 1) }
                        .buttonStyle(TTButtonStyle(bg: TT.panel, fg: TT.green, size: 13))
                    TTText("\(m.autoStopMinutes) MIN", size: 14, color: m.autoStop ? TT.yellow : TT.dim).monospacedDigit()
                    Button("+") { m.autoStopMinutes = min(60, m.autoStopMinutes + 1) }
                        .buttonStyle(TTButtonStyle(bg: TT.panel, fg: TT.green, size: 13))
                }
                .disabled(!m.autoDecode)
                .help(tr("Utile en fin de cassette : le magnétoscope n'envoie plus que de l'écran bleu. Nécessite le décodage en direct.", "Useful at the end of a tape: the VCR only sends a blue screen. Requires live decoding.", "Útil no fim da cassete: o videogravador só envia ecrã azul. Requer a descodificação em direto.", "Útil al final de la cinta: el reproductor ya solo envía la pantalla azul. Requiere la decodificación en directo.", "Nützlich am Bandende: Der Videorekorder sendet nur noch ein blaues Bild. Erfordert die Live-Dekodierung.", "Utile a fine cassetta: il videoregistratore invia solo schermo blu. Richiede la decodifica in diretta."))
                TTCheck(isOn: $m.videoPreviewOn, label: tr("Aperçu vidéo et son en direct (rien n'est enregistré)", "Live video and sound preview (nothing is recorded)", "Pré-visualização de vídeo e som em direto (nada é gravado)", "Vista previa de vídeo y sonido en directo (no se graba nada)", "Live-Vorschau von Bild und Ton (es wird nichts aufgezeichnet)", "Anteprima video e audio in diretta (non viene registrato nulla)"))
            }
            .disabled(m.isCapturing)
            .frame(width: 560, alignment: .leading)

            VStack(alignment: .leading, spacing: 12) {
                if m.isCapturing && m.lowRateSeconds >= 15 {
                    TTHint(text: tr("Débit faible : des lignes VBI sont perdues. Le recoupement des pages compensera en partie.", "Low rate: VBI lines are being lost. Page cross-checking will partly make up for it.", "Débito baixo: perdem-se linhas VBI. O cruzamento das páginas compensará em parte.", "Caudal bajo: se pierden líneas VBI. El cotejo de las páginas lo compensará en parte.", "Niedrige Rate: VBI-Zeilen gehen verloren. Der Seitenabgleich gleicht das teilweise aus.", "Flusso debole: alcune righe VBI vanno perse. Il confronto delle pagine compenserà in parte."), color: TT.yellow)
                } else {
                    TTHint(text: tr("Seules les lignes VBI sont enregistrées (fichier .vbi, ≈ 4,7 Go par heure). Le télétexte en est extrait en direct ; l'image n'est qu'un aperçu.", "Only the VBI lines are recorded (.vbi file, ≈ 4.7 GB per hour). Teletext is extracted live; the picture is only a preview.", "Só as linhas VBI são gravadas (ficheiro .vbi, ≈ 4,7 GB por hora). O teletexto é extraído em direto; a imagem é só uma pré-visualização.", "Solo se graban las líneas VBI (archivo .vbi, ≈ 4,7 GB por hora). El teletexto se extrae en directo; la imagen es solo una vista previa.", "Nur die VBI-Zeilen werden aufgezeichnet (.vbi-Datei, ≈ 4,7 GB pro Stunde). Der Videotext wird live extrahiert; das Bild ist nur eine Vorschau.", "Vengono registrate solo le righe VBI (file .vbi, ≈ 4,7 GB all'ora). Il teletext ne viene estratto in diretta; l'immagine è solo un'anteprima."))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // Antiope : choix du service (programmes, météo, route…) ; les voies mal lues sont rangées dans « Autres »
    var antiopeRow: some View {
        let all = Array(m.antiope.enumerated())
        let main = all.filter { $0.element.readable }, others = all.filter { !$0.element.readable }
        return HStack(spacing: 6) {
            ForEach(main, id: \.offset) { i, v in
                let sel = m.showAntiope && i == m.antiopeService
                Button("\(v.label) \(v.pages.count)") { m.pickScreen(antiope: true, service: i) }
                    .buttonStyle(TTButtonStyle(bg: sel ? TT.magenta : TT.panel, fg: sel ? TT.black : TT.magenta, size: 13))
                    .lineLimit(1)
                    .help(tr("Voie \(v.channel)", "Channel \(v.channel)", "Canal \(v.channel)", "Canal \(v.channel)", "Kanal \(v.channel)", "Canale \(v.channel)"))
            }
            if !others.isEmpty {
                let sel = m.showAntiope && others.contains { $0.offset == m.antiopeService }
                Menu {
                    ForEach(others, id: \.offset) { i, v in
                        Button("\(v.label) · \(v.pages.count) p.") { m.pickScreen(antiope: true, service: i) }
                    }
                } label: {
                    Text((sel ? m.currentAntiope?.label ?? "" : ttUpper(tr("Autres", "Others", "Outros", "Otros", "Andere", "Altri")) + " \(others.count)") + " ▼")
                }
                .menuStyle(.button).menuIndicator(.hidden)
                .buttonStyle(TTButtonStyle(bg: sel ? TT.magenta : TT.panel, fg: sel ? TT.black : TT.dim, size: 13))
                .fixedSize()
                .help(tr("Voies très abîmées, souvent des erreurs de lecture", "Badly damaged channels, often reading errors", "Canais muito danificados, muitas vezes erros de leitura", "Canales muy dañados, a menudo errores de lectura", "Stark beschädigte Kanäle, oft Lesefehler", "Canali molto danneggiati, spesso errori di lettura"))
            }
            if m.store.packets > 0 {
                Button(ttUpper(tr("Télétexte", "Teletext", "Teletexto", "Teletexto", "Videotext", "Teletext"))) { m.pickScreen(antiope: false) }
                    .buttonStyle(TTButtonStyle(bg: m.showAntiope ? TT.panel : TT.yellow, fg: m.showAntiope ? TT.yellow : TT.black, size: 13))
                    .help(tr("Afficher ce qui a été décodé en télétexte ordinaire", "Show what was decoded as ordinary teletext", "Mostrar o que foi descodificado como teletexto normal", "Mostrar lo que se decodificó como teletexto normal", "Anzeigen, was als normaler Videotext dekodiert wurde", "Mostra ciò che è stato decodificato come teletext normale"))
            }
            Spacer(minLength: 0)
        }
    }

    // 3. Télétexte : fichier, extraction, index des pages
    var teletextTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TTText(m.selectedVBI?.lastPathComponent ?? tr("Aucun fichier .vbi", "No .vbi file", "Nenhum ficheiro .vbi", "Ningún archivo .vbi", "Keine .vbi-Datei", "Nessun file .vbi"), size: 13)
                    .lineLimit(1).truncationMode(.middle)
                if let v = m.selectedVBI {
                    TTText(formatBytes(fileSize(v)), size: 12, color: TT.cyan)
                }
                if m.packets > 0 && !m.isDecoding {
                    TTText("· \(m.packets) " + tr("paquets", "packets", "pacotes", "paquetes", "Pakete", "pacchetti"), size: 12, color: TT.dim)
                }
                Spacer()
                if m.isDecoding && m.liveDecoding && m.isCapturing {
                    TTText(tr("Décodé", "Decoded", "Descodificado", "Decodificado", "Dekodiert", "Decodificato") + " " + formatDuration(m.decodedSeconds), size: 12, color: TT.cyan)
                    TTText(tr("retard", "lag", "atraso", "retraso", "Verzögerung", "ritardo") + " " + (m.decodeLag < 1 ? "—" : "\(Int(m.decodeLag.rounded())) s"), size: 12,
                           color: m.decodeLag < 15 ? TT.green : (m.decodeLag < 60 ? TT.yellow : TT.red))
                }
                Button(ttUpper(tr("Ouvrir", "Open", "Abrir", "Abrir", "Öffnen", "Apri"))) { m.chooseVBI() }
                    .buttonStyle(TTButtonStyle(bg: TT.cyan, size: 12))
                    .disabled(m.isDecoding || m.isCapturing)
                if m.isDecoding {
                    Button(ttUpper(tr("Annuler", "Cancel", "Cancelar", "Cancelar", "Abbrechen", "Annulla"))) { m.cancelDecode() }
                        .buttonStyle(TTButtonStyle(bg: TT.red, fg: TT.white, size: 12))
                } else {
                    Button(ttUpper(tr("Extraire", "Extract", "Extrair", "Extraer", "Extrahieren", "Estrai"))) { m.decode() }
                        .buttonStyle(TTButtonStyle(bg: TT.yellow, size: 12))
                        .disabled(m.selectedVBI == nil || m.pagesOnly || m.isCapturing || !FileManager.default.fileExists(atPath: m.selectedVBI?.path ?? ""))
                }
                if m.antiopeDetected && !m.pagesOnly && m.store.packets == 0 && !m.isDecoding && !m.isCapturing {
                    Button(ttUpper(tr("Télétexte", "Teletext", "Teletexto", "Teletexto", "Videotext", "Teletext"))) { m.decodeTeletext() }
                        .buttonStyle(TTButtonStyle(bg: TT.panel, fg: TT.yellow, size: 12))
                        .help(tr("Extraire aussi le télétexte ordinaire de ce fichier", "Also extract ordinary teletext from this file", "Extrair também o teletexto normal deste ficheiro", "Extraer también el teletexto normal de este archivo", "Auch normalen Videotext aus dieser Datei extrahieren", "Estrai anche il teletext normale da questo file"))
                }
                if (m.packets > 0 || !m.antiope.isEmpty) && !m.isDecoding {
                    Button("FINDER") { m.revealInFinder() }
                        .buttonStyle(TTButtonStyle(bg: TT.panel, fg: TT.cyan, size: 12))
                    if m.showAntiope ? m.antiopeIndex != nil : m.htmlDir != nil {
                        Button("WEB") { m.openIndex() }
                            .buttonStyle(TTButtonStyle(bg: TT.panel, fg: TT.cyan, size: 12))
                            .help(tr("Pages HTML archivées, au rendu téléviseur", "Archived HTML pages, rendered like a TV", "Páginas HTML arquivadas, com aspeto de televisor", "Páginas HTML archivadas, con aspecto de televisor", "Archivierte HTML-Seiten im Fernseh-Look", "Pagine HTML archiviate, con aspetto da televisore"))
                    }
                }
            }
            if m.isDecoding && !(m.liveDecoding && m.isCapturing) {
                TTProgress(value: m.decodeProgress)
                HStack {
                    TTText(m.decodePhase, size: 12)
                    Spacer()
                    TTText(m.decodeETA, size: 12, color: TT.cyan)
                }
            }
            if m.isDecoding && m.liveDecoding && m.decodeLag >= 60 {
                TTHint(text: tr("Le décodage prend du retard : il continuera après l'arrêt, rien n'est perdu.", "Decoding is falling behind: it will continue after stopping, nothing is lost.", "A descodificação está atrasada: continuará depois de parar, nada se perde.", "La decodificación va con retraso: continuará tras la parada, no se pierde nada.", "Die Dekodierung hängt hinterher: Sie läuft nach dem Stopp weiter, nichts geht verloren.", "La decodifica è in ritardo: continuerà dopo l'arresto, non si perde nulla."), color: TT.yellow)
            }
            if !m.antiope.isEmpty && (!m.isDecoding || m.antiopeProvisional) { antiopeRow }
            if !m.ttPages.isEmpty {
                HStack(spacing: 8) {
                    TTChip(text: ttUpper(tr("INDEX", "INDEX", "ÍNDICE", "ÍNDICE", "INDEX", "INDICE")), bg: TT.yellow)
                    TTText(tr("\(m.ttPages.count) pages reçues", "\(m.ttPages.count) pages received", "\(m.ttPages.count) páginas recebidas", "\(m.ttPages.count) páginas recibidas", "\(m.ttPages.count) Seiten empfangen", "\(m.ttPages.count) pagine ricevute"), size: 13, color: TT.yellow, upper: true)
                    if m.showAntiope && m.antiopeProvisional {
                        TTText(tr("provisoires, elles se complètent encore", "provisional, still filling in", "provisórias, ainda a completar-se", "provisionales, aún se completan", "vorläufig, werden noch ergänzt", "provvisorie, si completano ancora"), size: 11, color: TT.magenta)
                    }
                    Spacer()
                    TTText(tr("3 chiffres = page · ↑↓ · ←→ · R", "3 digits = page · ↑↓ · ←→ · R", "3 algarismos = página · ↑↓ · ←→ · R", "3 cifras = página · ↑↓ · ←→ · R", "3 Ziffern = Seite · ↑↓ · ←→ · R", "3 cifre = pagina · ↑↓ · ←→ · R"), size: 11, color: TT.dim)
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 4)], spacing: 4) {
                        ForEach(m.ttPages) { p in
                            let sel = p.page == m.ttPage
                            Button { m.ttGo(p.page) } label: {
                                HStack(spacing: 1) {
                                    Text(p.label).font(TT.font(16))
                                    if p.subs.count > 1 {
                                        Text("\(p.subs.count)").font(TT.font(9)).baselineOffset(7)
                                            .foregroundStyle(sel ? TT.black : TT.yellow)
                                    }
                                }
                                .foregroundStyle(sel ? TT.black : TT.cyan)
                                .frame(maxWidth: .infinity, minHeight: 26)
                                .background(sel ? TT.cyan : TT.panel)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(p.subs.count > 1 ? tr("Page \(p.label) · \(p.subs.count) sous-pages", "Page \(p.label) · \(p.subs.count) subpages", "Página \(p.label) · \(p.subs.count) subpáginas", "Página \(p.label) · \(p.subs.count) subpáginas", "Seite \(p.label) · \(p.subs.count) Unterseiten", "Pagina \(p.label) · \(p.subs.count) sottopagine") : tr("Page \(p.label)", "Page \(p.label)", "Página \(p.label)", "Página \(p.label)", "Seite \(p.label)", "Pagina \(p.label)"))
                        }
                    }
                }
                .scrollIndicators(.never)
                .frame(maxHeight: .infinity)
            } else if m.packets > 0 && !m.isDecoding {
                TTHint(text: tr("Des paquets ont été décodés, mais aucune page complète n'a été reconstituée.", "Packets were decoded, but no complete page could be rebuilt.", "Foram descodificados pacotes, mas nenhuma página completa foi reconstituída.", "Se han decodificado paquetes, pero no se ha podido reconstruir ninguna página completa.", "Es wurden Pakete dekodiert, aber keine vollständige Seite rekonstruiert.", "Sono stati decodificati dei pacchetti, ma nessuna pagina completa è stata ricostruita."))
            } else if !m.isDecoding {
                TTHint(text: tr("Le télétexte est décodé en direct pendant l'enregistrement (puce graphique du Mac). Pour un ancien fichier : Ouvrir puis Extraire.", "Teletext is decoded live while recording (Mac GPU). For an older file: Open, then Extract.", "O teletexto é descodificado em direto durante a gravação (GPU do Mac). Para um ficheiro antigo: Abrir e Extrair.", "El teletexto se decodifica en directo durante la grabación (GPU del Mac). Para un archivo antiguo: Abrir y luego Extraer.", "Der Videotext wird während der Aufnahme live dekodiert (GPU des Mac). Für eine ältere Datei: Öffnen, dann Extrahieren.", "Il teletext viene decodificato in diretta durante la registrazione (chip grafico del Mac). Per un vecchio file: Apri e poi Estrai."))
            }
        }
    }

    // 5. Paramètres
    var settingsTab: some View {
        HStack(alignment: .top, spacing: 30) {
            VStack(alignment: .leading, spacing: 9) {
                TTText(tr("Langue", "Language", "Idioma", "Idioma", "Sprache", "Lingua"), size: 13, color: TT.red, upper: true)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Lang.allCases) { l in
                        Button { m.lang = l } label: { Text(ttUpper(l.label)).frame(width: 110, alignment: .leading) }
                            .buttonStyle(TTButtonStyle(bg: m.lang == l ? TT.red : TT.panel, fg: m.lang == l ? TT.black : TT.red, size: 13))
                    }
                }
            }
            VStack(alignment: .leading, spacing: 9) {
                TTText(tr("Fichiers produits", "Output files", "Ficheiros produzidos", "Archivos generados", "Erzeugte Dateien", "File prodotti"), size: 13, color: TT.red, upper: true)
                TTCheck(isOn: $m.keepRawT42, label: tr("Paquets bruts (.t42)", "Raw packets (.t42)", "Pacotes brutos (.t42)", "Paquetes brutos (.t42)", "Rohpakete (.t42)", "Pacchetti grezzi (.t42)"), color: TT.red)
                TTCheck(isOn: $m.makeSquash, label: tr("Version corrigée (-squash.t42)", "Corrected version (-squash.t42)", "Versão corrigida (-squash.t42)", "Versión corregida (-squash.t42)", "Korrigierte Fassung (-squash.t42)", "Versione corretta (-squash.t42)"), color: TT.red)
                TTCheck(isOn: $m.makeHTML, label: tr("Pages HTML (-html)", "HTML pages (-html)", "Páginas HTML (-html)", "Páginas HTML (-html)", "HTML-Seiten (-html)", "Pagine HTML (-html)"), color: TT.red)
                TTCheck(isOn: Binding(get: { !m.keepVBI }, set: { m.keepVBI = !$0 }),
                        label: tr("Supprimer le .vbi après extraction", "Delete the .vbi after extraction", "Apagar o .vbi após a extração", "Eliminar el .vbi tras la extracción", ".vbi nach der Extraktion löschen", "Elimina il .vbi dopo l'estrazione"), color: TT.red)
                TTHint(text: !m.keepVBI
                       ? tr("Gagne ≈ 4,7 Go par heure, mais une nouvelle extraction devient impossible. Ne touche qu'aux enregistrements faits ici.", "Saves ≈ 4.7 GB per hour, but re-extracting becomes impossible. Only affects recordings made here.", "Poupa ≈ 4,7 GB por hora, mas uma nova extração torna-se impossível. Só afeta gravações feitas aqui.", "Ahorra ≈ 4,7 GB por hora, pero ya no se podrá volver a extraer. Solo afecta a las grabaciones hechas aquí.", "Spart ≈ 4,7 GB pro Stunde, aber eine erneute Extraktion ist dann unmöglich. Betrifft nur hier erstellte Aufnahmen.", "Risparmia ≈ 4,7 GB all'ora, ma una nuova estrazione diventa impossibile. Riguarda solo le registrazioni fatte qui.")
                       : (!m.keepRawT42 && !m.makeSquash ? tr("Le .t42 brut est conservé tant qu'il n'y a pas de version corrigée.", "The raw .t42 is kept as long as there is no corrected version.", "O .t42 bruto é mantido enquanto não houver versão corrigida.", "El .t42 bruto se conserva mientras no haya versión corregida.", "Die rohe .t42 bleibt erhalten, solange es keine korrigierte Fassung gibt.", "Il .t42 grezzo viene conservato finché non c'è una versione corretta.") : ""),
                       color: !m.keepVBI ? TT.yellow : TT.dim)
            }
            VStack(alignment: .leading, spacing: 9) {
                TTText(tr("Télétexte", "Teletext", "Teletexto", "Teletexto", "Videotext", "Teletext"), size: 13, color: TT.red, upper: true)
                HStack(spacing: 8) {
                    TTText(tr("Page de départ", "Start page", "Página inicial", "Página de inicio", "Startseite", "Pagina iniziale"), size: 13)
                    Button("−") { m.startPage = max(0x100, m.startPage - 1) }
                        .buttonStyle(TTButtonStyle(bg: TT.panel, fg: TT.red, size: 13))
                    TTText(String(format: "%03X", m.startPage), size: 15, color: TT.yellow).monospacedDigit()
                    Button("+") { m.startPage = min(0x899, m.startPage + 1) }
                        .buttonStyle(TTButtonStyle(bg: TT.panel, fg: TT.red, size: 13))
                    Button("= P" + String(format: "%03X", m.ttPage)) { m.startPage = m.ttPage }
                        .buttonStyle(TTButtonStyle(bg: TT.panel, fg: TT.white, size: 12))
                        .fixedSize()
                        .help(tr("Prendre la page affichée comme page de départ", "Use the page on screen as start page", "Usar a página no ecrã como página inicial", "Usar la página mostrada como página de inicio", "Angezeigte Seite als Startseite verwenden", "Usa la pagina visualizzata come pagina iniziale"))
                }
                HStack(spacing: 8) {
                    TTText(tr("Accents par défaut", "Default charset", "Carateres por omissão", "Acentos por defecto", "Standard-Zeichensatz", "Caratteri predefiniti"), size: 13)
                    Menu {
                        Picker("", selection: $m.defaultCharset) {
                            Text(tr("Automatique (indiqué par la chaîne)", "Automatic (signalled by the channel)", "Automático (indicado pelo canal)", "Automático (indicado por la cadena)", "Automatisch (vom Sender angegeben)", "Automatico (indicato dal canale)")).tag(-1)
                            ForEach(TTCharset.allCases) { Text($0.label).tag($0.rawValue) }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Text((m.defaultCharset < 0 ? "AUTO" : ttUpper(TTCharset(rawValue: m.defaultCharset)?.label ?? "?")) + " ▼")
                    }
                    .menuStyle(.button).menuIndicator(.hidden)
                    .buttonStyle(TTButtonStyle(bg: TT.panel, fg: TT.white, size: 12))
                    .fixedSize()
                }
                HStack(spacing: 8) {
                    TTCheck(isOn: $m.autoSubpages, label: tr("Sous-pages auto", "Auto subpages", "Subpáginas auto", "Subpáginas auto", "Unterseiten auto", "Sottopagine auto"), color: TT.red)
                    Button("−") { m.subpageSeconds = max(2, m.subpageSeconds - 1) }
                        .buttonStyle(TTButtonStyle(bg: TT.panel, fg: TT.red, size: 13))
                    TTText("\(m.subpageSeconds) S", size: 14, color: m.autoSubpages ? TT.yellow : TT.dim).monospacedDigit()
                    Button("+") { m.subpageSeconds = min(60, m.subpageSeconds + 1) }
                        .buttonStyle(TTButtonStyle(bg: TT.panel, fg: TT.red, size: 13))
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                TTText(tr("Sorties NDI", "NDI outputs", "Saídas NDI", "Salidas NDI", "NDI-Ausgänge", "Uscite NDI"), size: 13, color: TT.red, upper: true)
                HStack(spacing: 10) {
                    TTCheck(isOn: $m.ndiVideo, label: tr("Source vidéo et son", "Video and sound source", "Fonte de vídeo e som", "Fuente de vídeo y sonido", "Bild- und Tonquelle", "Sorgente video e audio"), color: TT.red)
                    if m.ndiVideo { ndiState(m.ndiVideoConns) }
                }
                HStack(spacing: 10) {
                    TTCheck(isOn: $m.ndiTeletext, label: tr("Page télétexte affichée", "Displayed teletext page", "Página de teletexto mostrada", "Página de teletexto mostrada", "Angezeigte Videotextseite", "Pagina teletext visualizzata"), color: TT.red)
                    if m.ndiTeletext { ndiState(m.ndiTeletextConns) }
                }
                TTCheck(isOn: $m.ndiTransparent, label: tr("Télétexte sur fond transparent (incrustation)", "Teletext on a transparent background (keying)", "Teletexto com fundo transparente (incrustação)", "Teletexto sobre fondo transparente (incrustación)", "Videotext auf transparentem Hintergrund (Keying)", "Teletext su sfondo trasparente (sovrimpressione)"), color: TT.red)
                    .disabled(!m.ndiTeletext).opacity(m.ndiTeletext ? 1 : 0.5)
                TTHint(text: m.ndiMissing
                       ? tr("Bibliothèque NDI introuvable : installe NDI Tools.", "NDI library not found: install NDI Tools.", "Biblioteca NDI não encontrada: instala o NDI Tools.", "Biblioteca NDI no encontrada: instala NDI Tools.", "NDI-Bibliothek nicht gefunden: Installiere NDI Tools.", "Libreria NDI non trovata: installa NDI Tools.")
                       : tr("Sources « TXT-DIRECT Video » (720×576, 25 i/s + son) et « TXT-DIRECT Teletext » (1440×1080) dans OBS, vMix… sur le réseau local.",
                            "Sources “TXT-DIRECT Video” (720×576, 25 fps + sound) and “TXT-DIRECT Teletext” (1440×1080) in OBS, vMix… over the local network.",
                            "Fontes « TXT-DIRECT Video » (720×576, 25 i/s + som) e « TXT-DIRECT Teletext » (1440×1080) no OBS, vMix… na rede local.", "Fuentes «TXT-DIRECT Video» (720×576, 25 i/s + sonido) y «TXT-DIRECT Teletext» (1440×1080) en OBS, vMix… en la red local.", "Quellen „TXT-DIRECT Video“ (720×576, 25 B/s + Ton) und „TXT-DIRECT Teletext“ (1440×1080) in OBS, vMix… im lokalen Netzwerk.", "Sorgenti «TXT-DIRECT Video» (720×576, 25 fot./s + audio) e «TXT-DIRECT Teletext» (1440×1080) in OBS, vMix… sulla rete locale."))
            }
            Spacer(minLength: 0)
        }
    }

    func ndiState(_ n: Int) -> some View {
        TTLabel(text: n == 0 ? ttUpper(tr("En attente", "Waiting", "À espera", "En espera", "Warten", "In attesa"))
                             : ttUpper(tr("\(n) récepteur" + (n > 1 ? "s" : ""), "\(n) receiver" + (n > 1 ? "s" : ""), "\(n) recetor" + (n > 1 ? "es" : ""), "\(n) receptor" + (n > 1 ? "es" : ""), "\(n) Empfänger", "\(n) ricevitor" + (n > 1 ? "i" : "e"))),
                bg: n == 0 ? TT.panel : TT.green, fg: n == 0 ? TT.yellow : TT.black)
    }

    // 4. Journal
    var logTab: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(m.log) { l in
                        HStack(alignment: .top, spacing: 8) {
                            Text(l.date, format: .dateTime.hour().minute().second())
                                .font(TT.font(12)).foregroundStyle(TT.cyan)
                            Text(l.text).font(TT.font(12))
                                .foregroundStyle(l.isError ? TT.red : TT.white)
                                .textSelection(.enabled)
                        }
                        .id(l.id)
                    }
                    if m.log.isEmpty {
                        TTText(tr("Aucun événement.", "No events yet.", "Nenhum evento.", "Ningún evento.", "Noch keine Ereignisse.", "Nessun evento."), size: 12, color: TT.dim)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .scrollIndicators(.never)
            .background(TT.panel)
            .onAppear { if let last = m.log.last { proxy.scrollTo(last.id, anchor: .bottom) } }
            .onChange(of: m.log.count) { _, _ in
                if let last = m.log.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }
}

/// Barre de progression en pavés.
struct TTProgress: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            let n = max(1, Int(g.size.width / 10))
            let filled = Int((Double(n) * min(max(value, 0), 1)).rounded())
            HStack(spacing: 2) {
                ForEach(0..<n, id: \.self) { i in
                    Rectangle().fill(i < filled ? TT.yellow : TT.panel)
                }
            }
        }
        .frame(height: 10)
    }
}

// MARK: - Écran vidéo (aperçu)

struct VideoPanel: View {
    @ObservedObject var m: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                TTLabel(text: ttUpper(tr("Vidéo", "Video", "Vídeo", "Vídeo", "Video", "Video")), bg: TT.blue, fg: TT.white)
                Button { m.audioMuted.toggle() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: m.audioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 11, weight: .bold))
                        Text(m.audioMuted ? ttUpper(tr("Son coupé", "Muted", "Som cortado", "Sonido silenciado", "Ton aus", "Audio disattivato")) : ttUpper(tr("Son", "Sound", "Som", "Sonido", "Ton", "Audio")))
                    }
                }
                .buttonStyle(TTButtonStyle(bg: m.audioMuted ? TT.red : TT.green, fg: m.audioMuted ? TT.white : TT.black, size: 12))
                .help(tr("Couper / rétablir le son de l'aperçu", "Mute / unmute the preview sound", "Cortar / repor o som da pré-visualização", "Silenciar / activar el sonido de la vista previa", "Vorschauton aus- / einschalten", "Disattiva / riattiva l'audio dell'anteprima"))
                Spacer(minLength: 4)
            }
            .frame(height: 24)
            TTScreenFrame {
                if let live = m.live {
                    LiveVideoView(live: live)          // 25 images/s, remplacées sur place
                } else {
                    VStack(spacing: 14) {
                        TTDoubleHeight(text: ttUpper(placeholderTitle), size: 18, color: placeholderColor)
                        TTText(placeholderText, size: 13, color: TT.dim).multilineTextAlignment(.center)
                    }
                    .padding(30)
                }
            }
            HStack(spacing: 8) {
                TTChip(text: "VBI", bg: TT.magenta, size: 13)
                VBIStrip(image: m.vbiPreview, frame: m.previewFrame)
            }
            .frame(height: 56)
        }
    }
    var placeholderTitle: String {
        if !m.isCapturing { return m.host.present ? tr("Prêt", "Ready", "Pronto", "Listo", "Bereit", "Pronto") : tr("Pas de source", "No source", "Sem fonte", "Sin fuente", "Keine Quelle", "Nessuna sorgente") }
        if !m.videoPreviewOn { return tr("Aperçu coupé", "Preview off", "Pré-visualização desligada", "Vista previa desactivada", "Vorschau aus", "Anteprima disattivata") }
        return tr("Pas de signal", "No signal", "Sem sinal", "Sin señal", "Kein Signal", "Nessun segnale")
    }
    var placeholderColor: Color { !m.isCapturing && m.host.present ? TT.green : TT.yellow }
    var placeholderText: String {
        if !m.isCapturing {
            return m.host.present
                ? tr("L'image de la source s'affichera ici\npendant l'enregistrement.", "The source picture will appear here\nwhile recording.", "A imagem da fonte aparecerá aqui\ndurante a gravação.", "La imagen de la fuente aparecerá aquí\ndurante la grabación.", "Das Bild der Quelle erscheint hier\nwährend der Aufnahme.", "L'immagine della sorgente apparirà qui\ndurante la registrazione.")
                : tr("Branche un boîtier de capture.", "Plug in a capture device.", "Liga um dispositivo de captura.", "Conecta un dispositivo de captura.", "Schließe ein Aufnahmegerät an.", "Collega un dispositivo di cattura.")
        }
        if !m.videoPreviewOn { return tr("Active-le dans l'onglet Capture.", "Turn it on in the Capture tab.", "Ativa-a no separador Captura.", "Actívala en la pestaña Captura.", "Aktiviere sie im Tab Aufnahme.", "Attivala nella scheda Cattura.") }
        return m.captureReady ? tr("En attente de l'image…", "Waiting for the picture…", "À espera da imagem…", "Esperando la imagen…", "Warte auf das Bild…", "In attesa dell'immagine…") : tr("Initialisation du boîtier…", "Initialising the device…", "A inicializar o dispositivo…", "Inicializando el dispositivo…", "Gerät wird initialisiert…", "Inizializzazione del dispositivo…")
    }
}

// MARK: - Écran télétexte

struct TeletextPanel: View {
    @ObservedObject var m: AppModel

    static var dateFormat: DateFormatter {
        let f = DateFormatter()
        f.locale = appLang.locale
        f.timeZone = TimeZone(identifier: "UTC")
        f.setLocalizedDateFormatFromTemplate("EEEEdMMMMyyyy")
        return f
    }
    static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "HH:mm"
        return f
    }()

    var placeholder: String? {
        if m.showAntiope && m.ttPages.isEmpty {
            if m.isCapturing { return tr("Signal Antiope reçu.\n\nPremières pages\ndans la minute…", "Antiope signal received.\n\nFirst pages\nwithin a minute…", "Sinal Antiope recebido.\n\nPrimeiras páginas\ndentro de um minuto…", "Señal Antiope recibida.\n\nPrimeras páginas\nen un minuto…", "Antiope-Signal empfangen.\n\nErste Seiten\ninnerhalb einer Minute…", "Segnale Antiope ricevuto.\n\nPrime pagine\nentro un minuto…") }
            if m.isDecoding { return tr("Reconstitution des pages Antiope…", "Rebuilding the Antiope pages…", "A reconstituir as páginas Antiope…", "Reconstruyendo las páginas Antiope…", "Antiope-Seiten werden rekonstruiert…", "Ricostruzione delle pagine Antiope…") }
            return tr("Aucune page Antiope extraite.", "No Antiope page extracted.", "Nenhuma página Antiope extraída.", "Ninguna página Antiope extraída.", "Keine Antiope-Seite extrahiert.", "Nessuna pagina Antiope estratta.")
        }
        if m.ttPages.isEmpty {
            if m.isDecoding { return tr("En attente des premières pages…", "Waiting for the first pages…", "À espera das primeiras páginas…", "Esperando las primeras páginas…", "Warte auf die ersten Seiten…", "In attesa delle prime pagine…") }
            return tr("Pas de signal télétexte.\n\nEnregistre une source,\nou ouvre un fichier .vbi.", "No teletext signal.\n\nRecord a source,\nor open a .vbi file.", "Sem sinal de teletexto.\n\nGrava uma fonte,\nou abre um ficheiro .vbi.", "Sin señal de teletexto.\n\nGraba una fuente\no abre un archivo .vbi.", "Kein Videotextsignal.\n\nNimm eine Quelle auf\noder öffne eine .vbi-Datei.", "Nessun segnale teletext.\n\nRegistra una sorgente\no apri un file .vbi.")
        }
        if m.ttCurrent == nil { return tr("Page \(String(format: "%03X", m.ttPage)) non reçue", "Page \(String(format: "%03X", m.ttPage)) not received", "Página \(String(format: "%03X", m.ttPage)) não recebida", "Página \(String(format: "%03X", m.ttPage)) no recibida", "Seite \(String(format: "%03X", m.ttPage)) nicht empfangen", "Pagina \(String(format: "%03X", m.ttPage)) non ricevuta") }
        return nil
    }

    var body: some View {
        let _ = m.ttVersion
        let rendered = m.ttRender()
        VStack(alignment: .leading, spacing: 8) {
            // Chaîne, date de diffusion, direct, sous-page
            HStack(spacing: 10) {
                let teletext = ttUpper(tr("Télétexte", "Teletext", "Teletexto", "Teletexto", "Videotext", "Teletext"))
                if !m.antiope.isEmpty && m.store.packets > 0 {
                    // les deux signaux sur la même bande : un bouton chacun
                    Button(teletext) { m.pickScreen(antiope: false) }
                        .buttonStyle(TTButtonStyle(bg: m.showAntiope ? TT.panel : TT.yellow, fg: m.showAntiope ? TT.yellow : TT.black, size: 12))
                    Button("ANTIOPE") { m.pickScreen(antiope: true) }
                        .buttonStyle(TTButtonStyle(bg: m.showAntiope ? TT.magenta : TT.panel, fg: m.showAntiope ? TT.black : TT.magenta, size: 12))
                } else {
                    TTLabel(text: m.showAntiope ? "ANTIOPE" : teletext, bg: TT.yellow)
                }
                if m.showAntiope {
                    if let v = m.currentAntiope { TTText(v.label, size: 13).lineLimit(1) }
                    if let p = m.currentAntiopePage, p.lost > 0 {
                        TTText(tr("\(p.lost) manquants", "\(p.lost) missing", "\(p.lost) em falta", "\(p.lost) perdidos", "\(p.lost) fehlen", "\(p.lost) mancanti"), size: 11, color: p.lost > 100 ? TT.red : TT.dim).lineLimit(1)
                    }
                }
                if let s = m.ttBroadcast.status {
                    TTText(s, size: 13, color: TT.white).lineLimit(1)
                }
                if let d = m.ttBroadcast.date {
                    TTText(TeletextPanel.dateFormat.string(from: d) + (m.ttBroadcast.hasTime ? " · \(TeletextPanel.timeFormat.string(from: d)) UTC" : ""),
                           size: 11, color: TT.cyan)
                        .lineLimit(1)
                        .help(tr("Date et heure diffusées par la chaîne (paquet 8/30)", "Date and time broadcast by the channel (packet 8/30)", "Data e hora difundidas pelo canal (pacote 8/30)", "Fecha y hora emitidas por la cadena (paquete 8/30)", "Vom Sender ausgestrahltes Datum und Uhrzeit (Paket 8/30)", "Data e ora trasmesse dal canale (pacchetto 8/30)"))
                } else if !m.showAntiope && !m.ttSource.isEmpty && m.ttBroadcast.status == nil {
                    TTText(m.ttSource, size: 11, color: TT.dim).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                if m.liveDecoding || (m.showAntiope && m.isCapturing && !m.antiope.isEmpty) {
                    TTChip(text: tr("DIRECT", "LIVE", "DIRETO", "DIRECTO", "LIVE", "DIRETTA"), bg: TT.red, fg: TT.white, size: 12)
                }
                if let info = m.ttCurrent, info.subs.count > 1 {
                    TTText("\(min(m.ttSubIndex, info.subs.count - 1) + 1)/\(info.subs.count)", size: 14, color: TT.cyan)
                        .help(tr("Sous-page", "Subpage", "Subpágina", "Subpágina", "Unterseite", "Sottopagina"))
                }
            }
            .frame(height: 24)

            TTScreenFrame {
                TeletextScreen(cells: rendered?.cells, national: rendered?.national ?? 0,
                               reveal: m.ttReveal, placeholder: placeholder)
            }

            // Touches Fastext
            HStack(spacing: 6) {
                Button("◄ P−") { m.ttStepPage(-1) }
                    .buttonStyle(TTButtonStyle(bg: TT.red, fg: TT.white, size: 13))
                    .help(tr("Page précédente (↓)", "Previous page (↓)", "Página anterior (↓)", "Página anterior (↓)", "Vorherige Seite (↓)", "Pagina precedente (↓)"))
                Button("P+ ►") { m.ttStepPage(1) }
                    .buttonStyle(TTButtonStyle(bg: TT.green, size: 13))
                    .help(tr("Page suivante (↑)", "Next page (↑)", "Página seguinte (↑)", "Página siguiente (↑)", "Nächste Seite (↑)", "Pagina successiva (↑)"))
                Button("◄ " + tr("SOUS-P", "SUB", "SUBP", "SUBP", "UNTER", "SOTTOP")) { m.ttStepSub(-1) }
                    .buttonStyle(TTButtonStyle(bg: TT.yellow, size: 13))
                    .disabled((m.ttCurrent?.subs.count ?? 0) < 2)
                Button(tr("SOUS-P", "SUB", "SUBP", "SUBP", "UNTER", "SOTTOP") + " ►") { m.ttStepSub(1) }
                    .buttonStyle(TTButtonStyle(bg: TT.cyan, size: 13))
                    .disabled((m.ttCurrent?.subs.count ?? 0) < 2)
                Spacer(minLength: 6)
                Button("?" + ttUpper(tr("Révéler", "Reveal", "Revelar", "Revelar", "Aufdecken", "Rivela"))) { m.ttReveal.toggle() }
                    .buttonStyle(TTButtonStyle(bg: m.ttReveal ? TT.magenta : TT.panel, fg: m.ttReveal ? TT.black : TT.magenta, size: 13))
                    .help(tr("Afficher le texte masqué (R)", "Show concealed text (R)", "Mostrar o texto oculto (R)", "Mostrar el texto oculto (R)", "Verdeckten Text anzeigen (R)", "Mostra il testo nascosto (R)"))
                Menu {
                    Picker("", selection: $m.ttCharset) {
                        Text(tr("Automatique (indiqué par la chaîne)", "Automatic (signalled by the channel)", "Automático (indicado pelo canal)", "Automático (indicado por la cadena)", "Automatisch (vom Sender angegeben)", "Automatico (indicato dal canale)")).tag(-1)
                        ForEach(TTCharset.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text(charsetLabel)
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(TTButtonStyle(bg: TT.panel, fg: TT.white, size: 13))
                .fixedSize()
                .help(tr("Jeu de caractères national", "National character set", "Conjunto de carateres nacional", "Juego de caracteres nacional", "Nationaler Zeichensatz", "Set di caratteri nazionale"))
            }
            .frame(height: 28)
        }
    }

    var charsetLabel: String {
        let name = m.ttCharset < 0 ? tr("AUTO", "AUTO", "AUTO", "AUTO", "AUTO", "AUTO") : ttUpper(TTCharset(rawValue: m.ttCharset)?.label ?? "?")
        return tr("ACCENTS", "CHARSET", "CARATERES", "ACENTOS", "ZEICHEN", "CARATTERI") + " : " + name + " ▼"
    }
}

// MARK: - Barre du bas : mesures de capture affichées en permanence

struct TTFooterBar: View {
    @ObservedObject var m: AppModel
    var body: some View {
        let has = m.isCapturing || m.frames > 0
        HStack(spacing: 0) {
            item(tr("Entrée", "Input", "Entrada", "Entrada", "Eingang", "Ingresso"), ttUpper(m.input.label), TT.yellow)
            item(tr("Durée", "Time", "Duração", "Duración", "Zeit", "Durata"), has ? formatDuration(m.elapsed) : "—")
            item(tr("Images VBI", "VBI frames", "Imagens VBI", "Imágenes VBI", "VBI-Bilder", "Fotogr. VBI"), has ? "\(m.frames)" : "—")
            item(tr("Débit", "Rate", "Débito", "Caudal", "Rate", "Flusso"), has ? String(format: "%.1f /s", m.rate) : "—",
                 !has ? TT.white : m.rate >= 20 ? TT.green : (m.rate >= 15 ? TT.yellow : (m.elapsed > 8 ? TT.red : TT.white)))
            item(tr("Taille", "Size", "Tamanho", "Tamaño", "Größe", "Dimensione"), has ? formatBytes(m.frames * Int64(vbiFrameBytes)) : "—")
            item(tr("Err. USB", "USB err.", "Erros USB", "Err. USB", "USB-Fehler", "Err. USB"), has ? "\(m.usbErrors)" : "—", m.usbErrors > 0 ? TT.yellow : TT.white)
            item(tr("Err. vidéo", "Video err.", "Erros vídeo", "Err. vídeo", "Videofehler", "Err. video"), has && m.videoPreviewOn ? "\(m.videoErrors)" : "—", m.videoErrors > 0 ? TT.yellow : TT.white)
        }
        .padding(.horizontal, 16)
        .frame(height: 36)
        .background(TT.black)
        .overlay(alignment: .top) { Rectangle().fill(TT.blue).frame(height: 3) }
    }
    func item(_ label: String, _ value: String, _ color: Color = TT.white) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            TTText(label, size: 11, color: TT.cyan, upper: true).lineLimit(1)
            TTText(value, size: 16, color: color).lineLimit(1).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 3)
    }
}

// MARK: - Barre de titre télétexte (remplace celle de macOS)

func ttHeaderDate(_ d: Date) -> String {
    let f = DateFormatter(); f.locale = appLang.locale; f.setLocalizedDateFormatFromTemplate("EEEdMMM")
    return ttUpper(f.string(from: d)).replacingOccurrences(of: ".", with: "")
}
func ttHeaderTime(_ d: Date) -> String {
    let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f.string(from: d)
}

/// Ligne d'en-tête comme sur un téléviseur : « P610 TXT-DIRECT 610 MER 16 DEC 00:15:43 ».
/// Le numéro de gauche est la page demandée (chiffres tapés compris), celui du milieu la page affichée.
struct TTHeaderBar: View {
    @ObservedObject var m: AppModel
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            HStack(spacing: 0) {
                Color.clear.frame(width: 78)        // place des boutons fermer / réduire / agrandir
                TTText(requested, size: 18, color: m.ttEntry.isEmpty ? TT.white : TT.yellow)
                TTText("  TXT-DIRECT  ", size: 18, color: TT.cyan)
                TTText(String(format: "%03X", m.ttPage), size: 18)
                if m.isCapturing {
                    TTText("  ● REC", size: 18, color: TT.red)
                    TTText("  " + m.sourceStd, size: 18, color: m.sourceStd == "SECAM" ? TT.magenta : TT.green)
                }
                Spacer()
                if let s = standard {
                    TTText(s + "   ", size: 18, color: TT.cyan).lineLimit(1)
                }
                TTText(ttHeaderDate(tl.date) + " ", size: 18)
                TTText(ttHeaderTime(tl.date), size: 18, color: TT.yellow)
            }
            .padding(.trailing, 18)
            .frame(height: 38)
            .background(TT.black)
            .overlay(alignment: .bottom) { Rectangle().fill(TT.blue).frame(height: 3) }
        }
    }
    /// Norme reçue, puis service s'il est reconnu : « TELETEXTE · CEEFAX ». Rien tant qu'aucune page n'est reçue.
    var standard: String? {
        if m.showAntiope { return "ANTIOPE" + (m.currentAntiope.map { $0.name.isEmpty ? "" : " · " + $0.name } ?? "") }
        guard !m.ttPages.isEmpty else { return nil }
        let norm = ttUpper(tr("Télétexte", "Teletext", "Teletexto", "Teletexto", "Videotext", "Teletext"))
        guard let s = m.ttBroadcast.service, s != norm else { return norm }
        return norm + " · " + s
    }
    var requested: String {
        "P" + (m.ttEntry.isEmpty ? String(format: "%03X", m.ttPage) : m.ttEntry.padding(toLength: 3, withPad: "-", startingAt: 0))
    }
}

/// Réglages de la fenêtre que SwiftUI n'expose pas : format 4:3 imposé, déplacement par le fond,
/// barre de titre transparente (remplacée par la ligne d'en-tête télétexte).
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.styleMask.insert(.fullSizeContentView)
            w.isMovableByWindowBackground = true
            w.backgroundColor = .black
            // la barre de titre fait partie du contenu (fullSizeContentView) : le 4:3 porte sur la fenêtre entière
            w.aspectRatio = NSSize(width: 4, height: 3)
            w.minSize = NSSize(width: 1200, height: 900)
            var f = w.frame
            let h = (f.width * 3 / 4).rounded()
            if abs(f.height - h) > 0.5 {
                f.origin.y += f.height - h
                f.size.height = h
                w.setFrame(f, display: true)
            }
        }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
