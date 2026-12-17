// Рисует варианты иконки: swift Icon/icons.swift <папка-вывода>
import Cocoa

let S: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

/// Фон в форме macOS-иконки (скруглённый квадрат с полями 100 px) с градиентом и тенью.
func base(_ c1: NSColor, _ c2: NSColor) -> NSRect {
    let r = NSRect(x: 100, y: 100, width: 824, height: 824)
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow()
    sh.shadowBlurRadius = 28; sh.shadowOffset = NSSize(width: 0, height: -12)
    sh.shadowColor = NSColor.black.withAlphaComponent(0.35); sh.set()
    let p = NSBezierPath(roundedRect: r, xRadius: 185, yRadius: 185)
    NSColor.black.setFill(); p.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    p.addClip()
    NSGradient(starting: c1, ending: c2)!.draw(in: r, angle: -60)
    NSGraphicsContext.restoreGraphicsState()
    return r
}

/// Уголки рамки выделения.
func brackets(_ r: NSRect, len: CGFloat, width: CGFloat, color: NSColor) {
    let p = NSBezierPath()
    for (x, y, dx, dy) in [(r.minX, r.minY, 1.0, 1.0), (r.maxX, r.minY, -1.0, 1.0),
                           (r.minX, r.maxY, 1.0, -1.0), (r.maxX, r.maxY, -1.0, -1.0)] {
        p.move(to: NSPoint(x: x + dx * len, y: y)); p.line(to: NSPoint(x: x, y: y)); p.line(to: NSPoint(x: x, y: y + dy * len))
    }
    p.lineWidth = width; p.lineCapStyle = .round; p.lineJoinStyle = .round
    color.setStroke(); p.stroke()
}

func arrow(from a: NSPoint, to b: NSPoint, width: CGFloat, color: NSColor) {
    let dx = b.x - a.x, dy = b.y - a.y, len = hypot(dx, dy), ux = dx / len, uy = dy / len
    let head = width * 3.2, hw = head * 0.6
    let base = NSPoint(x: b.x - ux * head, y: b.y - uy * head)
    color.set()
    let s = NSBezierPath(); s.move(to: a); s.line(to: base); s.lineWidth = width; s.lineCapStyle = .round; s.stroke()
    let h = NSBezierPath(); h.move(to: b)
    h.line(to: NSPoint(x: base.x - uy * hw, y: base.y + ux * hw)); h.line(to: NSPoint(x: base.x + uy * hw, y: base.y - ux * hw)); h.close()
    h.lineJoinStyle = .round; h.lineWidth = width * 0.4; h.fill(); h.stroke()
}

func symbol(_ name: String, in rect: NSRect, color: NSColor, weight: NSFont.Weight = .semibold) {
    let cfg = NSImage.SymbolConfiguration(pointSize: rect.height, weight: weight)
        .applying(.init(paletteColors: [color]))
    guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return }
    let s = img.size, k = min(rect.width / s.width, rect.height / s.height)
    let r = NSRect(x: rect.midX - s.width * k / 2, y: rect.midY - s.height * k / 2, width: s.width * k, height: s.height * k)
    img.draw(in: r)
}

func render(_ name: String, _ draw: @escaping () -> Void) -> NSImage {
    let img = NSImage(size: NSSize(width: S, height: S), flipped: false) { _ in draw(); return true }
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = img.size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    img.draw(in: NSRect(x: 0, y: 0, width: S, height: S))
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
    return img
}

let red = rgb(255, 59, 48)

// 1 — Синий: рамка выделения + красная стрелка
let i1 = render("icon1") {
    _ = base(rgb(64, 156, 255), rgb(20, 70, 200))
    brackets(NSRect(x: 250, y: 250, width: 524, height: 524), len: 150, width: 52, color: .white)
    arrow(from: NSPoint(x: 380, y: 620), to: NSPoint(x: 640, y: 380), width: 44, color: red)
}

// 2 — Графит: рамка + жёлтый маркер
let i2 = render("icon2") {
    _ = base(rgb(72, 76, 86), rgb(28, 30, 36))
    brackets(NSRect(x: 250, y: 250, width: 524, height: 524), len: 150, width: 52, color: .white)
    let m = NSBezierPath(); m.move(to: NSPoint(x: 340, y: 470)); m.curve(to: NSPoint(x: 690, y: 540),
        controlPoint1: NSPoint(x: 450, y: 600), controlPoint2: NSPoint(x: 560, y: 380))
    m.lineWidth = 80; m.lineCapStyle = .round; rgb(255, 214, 10, 0.85).setStroke(); m.stroke()
}

// 3 — Коралловый: пунктирная область + карандаш
let i3 = render("icon3") {
    _ = base(rgb(255, 120, 90), rgb(225, 40, 70))
    let r = NSBezierPath(roundedRect: NSRect(x: 230, y: 300, width: 460, height: 400), xRadius: 30, yRadius: 30)
    r.lineWidth = 36; r.setLineDash([70, 44], count: 2, phase: 0); r.lineCapStyle = .round
    NSColor.white.setStroke(); r.stroke()
    symbol("pencil", in: NSRect(x: 470, y: 200, width: 330, height: 330), color: .white, weight: .bold)
}

// 4 — Фиолетовый: видоискатель камеры + кисть
let i4 = render("icon4") {
    _ = base(rgb(175, 82, 222), rgb(88, 40, 190))
    symbol("camera.viewfinder", in: NSRect(x: 220, y: 240, width: 584, height: 544), color: .white)
    let s = NSBezierPath(); s.move(to: NSPoint(x: 600, y: 230)); s.curve(to: NSPoint(x: 800, y: 330),
        controlPoint1: NSPoint(x: 680, y: 160), controlPoint2: NSPoint(x: 760, y: 260))
    s.lineWidth = 48; s.lineCapStyle = .round; rgb(255, 214, 10).setStroke(); s.stroke()
}

// Лист сравнения
let icons = [i1, i2, i3, i4]
let cell: CGFloat = 300, labelH: CGFloat = 50
let sheet = NSImage(size: NSSize(width: cell * 4, height: cell + labelH), flipped: false) { r in
    rgb(236, 236, 240).setFill(); r.fill()
    for (i, img) in icons.enumerated() {
        img.draw(in: NSRect(x: CGFloat(i) * cell + 20, y: labelH, width: cell - 40, height: cell - 40))
        let t = NSAttributedString(string: "\(i + 1)", attributes: [.font: NSFont.systemFont(ofSize: 30, weight: .bold),
                                                                     .foregroundColor: NSColor.darkGray])
        t.draw(at: NSPoint(x: CGFloat(i) * cell + cell / 2 - t.size().width / 2, y: 10))
    }
    return true
}
let rep = NSBitmapImageRep(data: sheet.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/variants.png"))
print("ok")
