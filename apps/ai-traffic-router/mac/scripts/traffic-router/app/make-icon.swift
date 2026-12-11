// Рисует значок AI Traffic Router 1024×1024: символ развилки дорог на плитке с переходом цвета.
// Запуск: make-icon <путь.png> [branch|shield|network]. Зовёт build.sh (вариант branch —
// выбран 07.10.2026; два других — для сравнения).

import AppKit

let size = 1024
let out = CommandLine.arguments[1]
let variant = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "branch"
let styles: [String: (String, NSColor, NSColor)] = [
    "branch": ("arrow.triangle.branch",
               NSColor(calibratedRed: 0.10, green: 0.20, blue: 0.48, alpha: 1),
               NSColor(calibratedRed: 0.00, green: 0.66, blue: 0.62, alpha: 1)),
    "shield": ("lock.shield.fill",
               NSColor(calibratedRed: 0.13, green: 0.15, blue: 0.22, alpha: 1),
               NSColor(calibratedRed: 0.20, green: 0.45, blue: 0.95, alpha: 1)),
    "network": ("point.3.connected.trianglepath.dotted",
                NSColor(calibratedRed: 0.36, green: 0.13, blue: 0.55, alpha: 1),
                NSColor(calibratedRed: 0.95, green: 0.42, blue: 0.30, alpha: 1)),
]
let (symbol, c1, c2) = styles[variant] ?? styles["branch"]!

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.shadowBlurRadius = 24
shadow.set()
NSColor.black.setFill()
tile.fill()
NSShadow().set()
NSGradient(starting: c1, ending: c2)!.draw(in: tile, angle: -65)

let cfg = NSImage.SymbolConfiguration(pointSize: 430, weight: .semibold)
    .applying(NSImage.SymbolConfiguration(paletteColors: variant == "shield" ? [c1, .white] : [.white]))
if let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
    let s = sym.size
    sym.draw(in: NSRect(x: (CGFloat(size) - s.width) / 2, y: (CGFloat(size) - s.height) / 2,
                        width: s.width, height: s.height))
}
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
