import AppKit
// Icône : écran noir arrondi, bandeau de couleurs télétexte et « TXT » en gros pixels
let size = 1024.0
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
let r = NSRect(x: 100, y: 100, width: 824, height: 824)
NSColor(calibratedWhite: 0.12, alpha: 1).setFill()
NSBezierPath(roundedRect: r, xRadius: 185, yRadius: 185).fill()
NSColor.black.setFill()
NSBezierPath(roundedRect: r.insetBy(dx: 46, dy: 46), xRadius: 140, yRadius: 140).fill()
let colors: [NSColor] = [.red, .green, .yellow, .cyan]
for (i, c) in colors.enumerated() {
    c.setFill(); NSRect(x: 230 + Double(i) * 141, y: 230, width: 120, height: 60).fill()
}
// T X T en pixels 5x7
let glyphs = [
  ["11111","00100","00100","00100","00100","00100","00100"],
  ["10001","10001","01010","00100","01010","10001","10001"],
  ["11111","00100","00100","00100","00100","00100","00100"]]
let px = 30.0
for (g, rows) in glyphs.enumerated() {
  for (y, row) in rows.enumerated() {
    for (x, ch) in row.enumerated() where ch == "1" {
      (g == 1 ? NSColor.white : NSColor.yellow).setFill()
      NSRect(x: 215 + Double(g) * 6 * px + Double(x) * px, y: 760 - Double(y) * px - px, width: px - 3, height: px - 3).fill()
    }
  }
}
// lignes de balayage
NSColor(calibratedWhite: 0, alpha: 0.35).setFill()
var y = 146.0; while y < 878 { NSRect(x: 146, y: y, width: 732, height: 5).fill(); y += 12 }
_ = ctx
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
