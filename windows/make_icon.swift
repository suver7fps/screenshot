// Рисует значок для Windows (белый скруглённый квадрат с чёрными уголками) и пишет AppIcon.ico.
// Запуск на Mac: swift windows/make_icon.swift windows/AppIcon.ico
import Cocoa

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.ico"

/// Пиксели BGRA (сверху вниз) значка размера n.
func render(_ n: Int) -> [UInt8] {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: n * 4, bitsPerPixel: 32)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(n)
    let m = max(0.5, s * 0.04)
    let r = NSRect(x: m, y: m, width: s - 2 * m, height: s - 2 * m)
    let bg = NSBezierPath(roundedRect: r, xRadius: s * 0.2, yRadius: s * 0.2)
    NSColor.white.setFill(); bg.fill()
    NSColor(white: 0, alpha: 0.28).setStroke(); bg.lineWidth = max(1, s / 64); bg.stroke()
    let inset = s * 0.25, len = s * 0.17, w = max(1.4, s * 0.085)
    let b = r.insetBy(dx: inset - m, dy: inset - m)
    let p = NSBezierPath()
    for (x, y, dx, dy) in [(b.minX, b.minY, 1.0, 1.0), (b.maxX, b.minY, -1.0, 1.0), (b.minX, b.maxY, 1.0, -1.0), (b.maxX, b.maxY, -1.0, -1.0)] {
        p.move(to: NSPoint(x: x + dx * len, y: y)); p.line(to: NSPoint(x: x, y: y)); p.line(to: NSPoint(x: x, y: y + dy * len))
    }
    p.lineWidth = w; p.lineCapStyle = .round; p.lineJoinStyle = .round
    NSColor.black.setStroke(); p.stroke()
    NSGraphicsContext.restoreGraphicsState()
    var px = [UInt8](repeating: 0, count: n * n * 4)
    let d = rep.bitmapData!
    for i in 0..<(n * n) {   // RGBA (premultiplied) → BGRA (straight)
        let a = d[i * 4 + 3]
        func un(_ v: UInt8) -> UInt8 { a == 0 ? 0 : UInt8(min(255, Int(v) * 255 / Int(a))) }
        px[i * 4] = un(d[i * 4 + 2]); px[i * 4 + 1] = un(d[i * 4 + 1]); px[i * 4 + 2] = un(d[i * 4]); px[i * 4 + 3] = a
    }
    return px
}

func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)] }
func le32(_ v: Int) -> [UInt8] { le16(v & 0xffff) + le16((v >> 16) & 0xffff) }

/// Запись в формате DIB (32 бита, снизу вверх, плюс маска AND) — понятна всем версиям Windows.
func dib(_ n: Int) -> [UInt8] {
    let px = render(n)
    var d = le32(40) + le32(n) + le32(n * 2) + le16(1) + le16(32) + le32(0) + le32(0) + le32(0) + le32(0) + le32(0) + le32(0)
    for row in (0..<n).reversed() { d += px[(row * n * 4)..<((row + 1) * n * 4)] }
    let maskRow = ((n + 31) / 32) * 4
    d += [UInt8](repeating: 0, count: maskRow * n)
    return d
}

func png(_ n: Int) -> [UInt8] {
    let px = render(n)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bitmapFormat: .alphaNonpremultiplied,
                               bytesPerRow: n * 4, bitsPerPixel: 32)!
    let d = rep.bitmapData!
    for i in 0..<(n * n) { d[i * 4] = px[i * 4 + 2]; d[i * 4 + 1] = px[i * 4 + 1]; d[i * 4 + 2] = px[i * 4]; d[i * 4 + 3] = px[i * 4 + 3] }
    return [UInt8](rep.representation(using: .png, properties: [:])!)
}

let sizes = [16, 20, 24, 32, 40, 48, 64, 256]
let images = sizes.map { $0 == 256 ? png($0) : dib($0) }
var file = le16(0) + le16(1) + le16(sizes.count)
var offset = 6 + 16 * sizes.count
for (n, img) in zip(sizes, images) {
    file += [UInt8(n == 256 ? 0 : n), UInt8(n == 256 ? 0 : n), 0, 0] + le16(1) + le16(32) + le32(img.count) + le32(offset)
    offset += img.count
}
for img in images { file += img }
try! Data(file).write(to: URL(fileURLWithPath: out))
try! Data(png(256)).write(to: URL(fileURLWithPath: out.replacingOccurrences(of: ".ico", with: "-preview.png")))
print("ok \(file.count) bytes")
