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

// MARK: - Белые варианты

/// Белый фон: лёгкий вертикальный градиент и тонкая серая окантовка.
func whiteBase() {
    let r = NSRect(x: 100, y: 100, width: 824, height: 824)
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow()
    sh.shadowBlurRadius = 28; sh.shadowOffset = NSSize(width: 0, height: -12)
    sh.shadowColor = NSColor.black.withAlphaComponent(0.28); sh.set()
    let p = NSBezierPath(roundedRect: r, xRadius: 185, yRadius: 185)
    NSColor.white.setFill(); p.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    p.addClip()
    NSGradient(starting: rgb(236, 239, 244), ending: .white)!.draw(in: r, angle: 90)
    NSGraphicsContext.restoreGraphicsState()
    let edge = NSBezierPath(roundedRect: r.insetBy(dx: 2, dy: 2), xRadius: 183, yRadius: 183)
    edge.lineWidth = 4; rgb(0, 0, 0, 0.08).setStroke(); edge.stroke()
}

let red = rgb(255, 59, 48), blue = rgb(10, 122, 255), ink = rgb(40, 44, 52)
let box = NSRect(x: 250, y: 250, width: 524, height: 524)

// 5 — синие уголки + красная стрелка
let w1 = render("icon5") {
    whiteBase()
    brackets(box, len: 150, width: 52, color: blue)
    arrow(from: NSPoint(x: 380, y: 620), to: NSPoint(x: 640, y: 380), width: 44, color: red)
}

// 6 — тёмные уголки + красный мазок кисти
let w2 = render("icon6") {
    whiteBase()
    brackets(box, len: 150, width: 52, color: ink)
    let m = NSBezierPath(); m.move(to: NSPoint(x: 340, y: 470)); m.curve(to: NSPoint(x: 690, y: 540),
        controlPoint1: NSPoint(x: 450, y: 600), controlPoint2: NSPoint(x: 560, y: 380))
    m.lineWidth = 64; m.lineCapStyle = .round; red.setStroke(); m.stroke()
}

// 7 — красная пунктирная область + синий карандаш
let w3 = render("icon7") {
    whiteBase()
    let r = NSBezierPath(roundedRect: NSRect(x: 230, y: 300, width: 460, height: 400), xRadius: 30, yRadius: 30)
    r.lineWidth = 36; r.setLineDash([70, 44], count: 2, phase: 0); r.lineCapStyle = .round
    red.setStroke(); r.stroke()
    symbol("pencil", in: NSRect(x: 470, y: 200, width: 330, height: 330), color: blue, weight: .bold)
}

// 8 — разноцветные уголки (цвета палитры) + тёмная стрелка
let w4 = render("icon8") {
    whiteBase()
    let colors = [red, rgb(255, 184, 0), rgb(52, 199, 89), blue]
    let len: CGFloat = 150
    for (i, (x, y, dx, dy)) in [(box.minX, box.maxY, 1.0, -1.0), (box.maxX, box.maxY, -1.0, -1.0),
                                (box.maxX, box.minY, -1.0, 1.0), (box.minX, box.minY, 1.0, 1.0)].enumerated() {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: x + dx * len, y: y)); p.line(to: NSPoint(x: x, y: y)); p.line(to: NSPoint(x: x, y: y + dy * len))
        p.lineWidth = 52; p.lineCapStyle = .round; p.lineJoinStyle = .round
        colors[i].setStroke(); p.stroke()
    }
    arrow(from: NSPoint(x: 380, y: 620), to: NSPoint(x: 640, y: 380), width: 44, color: ink)
}

// Лист: каждая иконка в размерах 256…16 на светлом и тёмном фоне
_ = [w1, w2, w3, w4]; let icons = (5...8).map { NSImage(contentsOfFile: "\(out)/icon\($0).png")! }
let rowH: CGFloat = 300, W: CGFloat = 1100
let sheet = NSImage(size: NSSize(width: W, height: rowH * 4), flipped: true) { _ in
    for (i, img) in icons.enumerated() {
        let y0 = CGFloat(i) * rowH
        NSColor(white: 0.93, alpha: 1).setFill(); NSRect(x: 0, y: y0, width: 760, height: rowH).fill()
        NSColor(white: 0.12, alpha: 1).setFill(); NSRect(x: 760, y: y0, width: W - 760, height: rowH).fill()
        NSAttributedString(string: "\(i + 5)", attributes: [.font: NSFont.systemFont(ofSize: 34, weight: .bold),
            .foregroundColor: NSColor.darkGray]).draw(at: NSPoint(x: 16, y: y0 + 12))
        var x: CGFloat = 50
        for s in [256, 128, 64, 32, 16] as [CGFloat] {
            img.draw(in: NSRect(x: x, y: y0 + (rowH - s) / 2, width: s, height: s)); x += s + 30
        }
        var dx: CGFloat = 790
        for s in [128, 64, 32] as [CGFloat] {
            img.draw(in: NSRect(x: dx, y: y0 + (rowH - s) / 2, width: s, height: s)); dx += s + 30
        }
    }
    return true
}
let rep = NSBitmapImageRep(data: sheet.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/white.png"))
print("ok")
