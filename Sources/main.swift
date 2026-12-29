// Скриншотер — снимок выделенной области с редактором в стиле Яндекс Скриншотов.
// Сборка: ./build.sh   Запуск: open Screenshot.app   Горячая клавиша: ⌘⇧4

import Cocoa
import Carbon.HIToolbox
import ImageIO
import UniformTypeIdentifiers
import ScreenCaptureKit

// MARK: - Палитра, инструменты, размеры

let palette: [(name: String, color: NSColor)] = [
    ("Красный", NSColor(srgbRed: 0.96, green: 0.20, blue: 0.20, alpha: 1)),
    ("Оранжевый", NSColor(srgbRed: 1.00, green: 0.55, blue: 0.05, alpha: 1)),
    ("Жёлтый", NSColor(srgbRed: 1.00, green: 0.84, blue: 0.00, alpha: 1)),
    ("Зелёный", NSColor(srgbRed: 0.20, green: 0.75, blue: 0.30, alpha: 1)),
    ("Синий", NSColor(srgbRed: 0.15, green: 0.50, blue: 1.00, alpha: 1)),
    ("Чёрный", NSColor(srgbRed: 0.10, green: 0.10, blue: 0.10, alpha: 1)),
    ("Белый", NSColor.white),
]

enum Tool: Int, CaseIterable {
    case pen, marker, arrow, arrowDashed, arrowTapered, line, rect, ellipse, blur, text, textLight, textDark

    var symbol: String {
        switch self {
        case .pen: return "highlighter"
        case .marker: return "paintbrush.pointed"
        case .arrow: return "arrow.up.right"
        case .arrowDashed, .arrowTapered: return ""   // рисуются вручную
        case .line: return "line.diagonal"
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .blur: return "drop"
        case .text: return "textformat"
        case .textLight, .textDark: return ""   // рисуются вручную
        }
    }

    var title: String {
        switch self {
        case .pen: return "Кисть"
        case .marker: return "Маркер"
        case .arrow: return "Стрелка"
        case .arrowDashed: return "Стрелка пунктиром"
        case .arrowTapered: return "Стрелка, расширяющаяся к острию"
        case .line: return "Линия"
        case .rect: return "Прямоугольник"
        case .ellipse: return "Эллипс"
        case .blur: return "Размытие (blur): выделите область. Сила — ползунком"
        case .text: return "Текст без фона"
        case .textLight: return "Текст на светлой подложке"
        case .textDark: return "Текст на тёмной подложке"
        }
    }

    var kind: Kind {
        switch self {
        case .pen: return .pen
        case .marker: return .marker
        case .arrow: return .arrow
        case .arrowDashed: return .arrowDashed
        case .arrowTapered: return .arrowTapered
        case .line: return .line
        case .rect: return .rect
        case .ellipse: return .ellipse
        case .blur: return .blur
        case .text, .textLight, .textDark: return .text
        }
    }
}

enum Kind { case pen, marker, arrow, arrowDashed, arrowTapered, line, rect, ellipse, text, blur }

/// Вид текста: без фона, на полупрозрачной белой или чёрной подложке.
enum TextStyle {
    case plain, light, dark
    var fill: NSColor? {
        switch self {
        case .plain: return nil
        case .light: return NSColor(white: 1, alpha: 0.75)
        case .dark: return NSColor(white: 0, alpha: 0.6)
        }
    }
}

extension Tool {
    var isText: Bool { self == .text || self == .textLight || self == .textDark }
    var textStyle: TextStyle { self == .textLight ? .light : (self == .textDark ? .dark : .plain) }
}

/// Размер задаётся ползунком (значение t в экранных точках); умножается на масштаб снимка (2× на Retina).
enum Sizes {
    static let minValue: CGFloat = 1, maxValue: CGFloat = 16, initial: CGFloat = 4
    /// Толщина линии; у размытия — его сила (радиус).
    static func stroke(_ kind: Kind, _ t: CGFloat) -> CGFloat {
        switch kind {
        case .marker: return t * 4 + 6
        case .blur: return t * 2
        default: return t
        }
    }
    static func font(_ t: CGFloat) -> CGFloat { 8 + t * 3 }
    /// Обратный пересчёт: какое значение ползунка соответствует элементу.
    static func value(of a: Annotation, scale: CGFloat) -> CGFloat {
        switch a.kind {
        case .text: return (a.fontSize / scale - 8) / 3
        case .marker: return (a.width / scale - 6) / 4
        case .blur: return a.width / scale / 2
        default: return a.width / scale
        }
    }
}

func contrastColor(for c: NSColor) -> NSColor {
    let s = c.usingColorSpace(.sRGB) ?? c
    let lum = 0.299 * s.redComponent + 0.587 * s.greenComponent + 0.114 * s.blueComponent
    return lum > 0.6 ? .black : .white
}

// MARK: - Цвет: полосы оттенка/яркости и гармония по цветовому кругу

enum ColorModel {
    static func hsv(_ h: CGFloat, _ s: CGFloat, _ v: CGFloat) -> NSColor {
        let hh = ((h.truncatingRemainder(dividingBy: 1)) + 1).truncatingRemainder(dividingBy: 1)
        return NSColor(colorSpace: .sRGB, hue: hh, saturation: max(0, min(1, s)), brightness: max(0, min(1, v)), alpha: 1)
    }

    /// Полоса яркости: слева чёрный, на 70% чистый оттенок, справа белый.
    static func color(hue h: CGFloat, brightness b: CGFloat) -> NSColor {
        b <= 0.7 ? hsv(h, 1, b / 0.7) : hsv(h, 1 - (b - 0.7) / 0.3, 1)
    }

    /// Пять цветов по схеме «Compound» цветового круга: базовый, соседний (+30°),
    /// два из противоположной стороны круга и тёмный вариант базового.
    static func compound(_ c: NSColor) -> [NSColor] {
        let rgb = c.usingColorSpace(.sRGB) ?? c
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        rgb.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        if s < 0.12 || v < 0.08 { return Array(repeating: rgb, count: 5) }   // чёрный/белый/серый — без гармонии
        func m(_ deg: CGFloat, _ ks: CGFloat, _ kv: CGFloat) -> NSColor { hsv(h + deg / 360, s * ks, v * kv) }
        return [rgb, m(30, 0.9, 1.0), m(150, 1.0, 0.8), m(195, 1.0, 0.75), m(10, 0.75, 0.55)]
    }
}

/// Полоса-градиент с ручкой (оттенок или яркость).
final class GradientStrip: NSView {
    var colorAt: (CGFloat) -> NSColor { didSet { needsDisplay = true } }
    var value: CGFloat { didSet { needsDisplay = true } }
    var onChange: ((CGFloat) -> Void)?
    var onEnd: (() -> Void)?

    init(value: CGFloat, colorAt: @escaping (CGFloat) -> NSColor) {
        self.value = value
        self.colorAt = colorAt
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private let inset: CGFloat = 6

    override func draw(_ dirtyRect: NSRect) {
        let track = bounds.insetBy(dx: 0, dy: (bounds.height - 10) / 2)
        let path = NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4)
        let n = 24
        let colors = (0...n).map { colorAt(CGFloat($0) / CGFloat(n)) }
        let locs = (0...n).map { CGFloat($0) / CGFloat(n) }
        NSGradient(colors: colors, atLocations: locs, colorSpace: .sRGB)?.draw(in: path, angle: 0)
        NSColor.black.withAlphaComponent(0.12).setStroke()
        path.lineWidth = 0.5; path.stroke()

        let x = inset + value * (bounds.width - 2 * inset)
        let knob = NSBezierPath(roundedRect: NSRect(x: x - 6, y: bounds.midY - 7, width: 12, height: 14), xRadius: 4, yRadius: 4)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow(); sh.shadowBlurRadius = 2; sh.shadowOffset = NSSize(width: 0, height: -0.5)
        sh.shadowColor = NSColor.black.withAlphaComponent(0.35); sh.set()
        colorAt(value).setFill(); knob.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.setStroke(); knob.lineWidth = 2; knob.stroke()
    }

    private func update(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        value = max(0, min(1, (p.x - inset) / (bounds.width - 2 * inset)))
        onChange?(value)
    }
    override func mouseDown(with e: NSEvent) { update(e) }
    override func mouseDragged(with e: NSEvent) { update(e) }
    override func mouseUp(with e: NSEvent) { onEnd?() }
}

/// Пять гармоничных цветов; следующий для нового элемента отмечен рамкой. Клик — выбрать.
final class HarmonyView: NSView {
    var colors: [NSColor] = [] { didSet { needsDisplay = true } }
    var nextIndex = 0 { didSet { needsDisplay = true } }
    var onPick: ((Int) -> Void)?
    private let cell: CGFloat = 20, gap: CGFloat = 4

    override var intrinsicContentSize: NSSize { NSSize(width: 5 * cell + 4 * gap + 4, height: cell + 4) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        for (i, c) in colors.enumerated() {
            let r = NSRect(x: 2 + CGFloat(i) * (cell + gap), y: (bounds.height - cell) / 2, width: cell, height: cell)
            let p = NSBezierPath(roundedRect: r.insetBy(dx: 2, dy: 2), xRadius: 4, yRadius: 4)
            c.setFill(); p.fill()
            NSColor.black.withAlphaComponent(0.15).setStroke(); p.lineWidth = 0.5; p.stroke()
            if i == nextIndex {
                let ring = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5.5, yRadius: 5.5)
                ring.lineWidth = 1.5; NSColor.controlAccentColor.setStroke(); ring.stroke()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x - 2
        let i = Int(x / (cell + gap))
        if i >= 0, i < colors.count { onPick?(i) }
    }
}

// MARK: - Аннотация

/// Откуда взялся текст с подложкой: «Перевести» или «Текст». Повторное нажатие заменяет только свои элементы.
enum CoverSource { case translation, original }

struct Annotation {
    var kind: Kind
    var color: NSColor
    var width: CGFloat = 0
    var points: [CGPoint] = []      // кисть: все точки; фигуры: [начало, конец]; текст: [левый верх]
    var text = ""
    var fontSize: CGFloat = 0
    var textStyle: TextStyle = .plain
    /// Перевод или распознанный текст: непрозрачная подложка под цвет фона, закрывающая исходный текст (размер — не меньше coverSize).
    var cover: NSColor?
    var coverSize: CGSize = .zero
    var coverSource: CoverSource = .translation

    var fill: NSColor? { cover ?? textStyle.fill }
    var pad: CGFloat { Annotation.pad(fontSize, style: textStyle, cover: cover) }
    static func pad(_ fontSize: CGFloat, style: TextStyle, cover: NSColor?) -> CGFloat {
        cover != nil ? (fontSize * 0.12).rounded() : (style.fill != nil ? padding(fontSize) : 0)
    }

    static func font(_ size: CGFloat) -> NSFont { .systemFont(ofSize: size, weight: .semibold) }
    static func padding(_ fontSize: CGFloat) -> CGFloat { (fontSize * 0.35).rounded() }

    static func textAttributes(color: NSColor, fontSize: CGFloat) -> [NSAttributedString.Key: Any] {
        [.font: font(fontSize), .foregroundColor: color]
    }

    var rect: CGRect {
        let a = points[0], b = points[points.count - 1]
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    func draw() {
        guard !points.isEmpty else { return }
        switch kind {
        case .pen, .marker:
            let path = smoothPath(points)
            path.lineWidth = width
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            (kind == .marker ? color.withAlphaComponent(0.4) : color).setStroke()
            path.stroke()

        case .line:
            let path = NSBezierPath()
            path.move(to: points[0]); path.line(to: points[1])
            path.lineWidth = width; path.lineCapStyle = .round
            color.setStroke(); path.stroke()

        case .arrow:
            drawArrow(from: points[0], to: points[1], dashed: false)

        case .arrowDashed:
            drawArrow(from: points[0], to: points[1], dashed: true)

        case .arrowTapered:
            drawTaperedArrow(from: points[0], to: points[1])

        case .rect:
            let path = NSBezierPath(rect: rect)
            path.lineWidth = width; path.lineJoinStyle = .round
            color.setStroke(); path.stroke()

        case .ellipse:
            let path = NSBezierPath(ovalIn: rect)
            path.lineWidth = width
            color.setStroke(); path.stroke()

        case .blur:
            break       // размывает то, что под ним, поэтому рисует его холст: CanvasView.drawBlur

        case .text:
            let attr = NSAttributedString(string: text,
                                          attributes: Annotation.textAttributes(color: color, fontSize: fontSize))
            let size = attr.boundingRect(with: CGSize(width: 1e6, height: 1e6),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading]).size
            let o = points[0]
            if let fill {
                let bg = textFrame
                fill.setFill()
                NSBezierPath(roundedRect: bg, xRadius: pad, yRadius: pad).fill()
                attr.draw(with: CGRect(x: o.x + pad, y: o.y + pad, width: ceil(size.width) + 1, height: ceil(size.height)),
                          options: [.usesLineFragmentOrigin, .usesFontLeading])
            } else {
                attr.draw(with: CGRect(origin: o, size: CGSize(width: ceil(size.width) + 1, height: ceil(size.height))),
                          options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
        }
    }

    private func smoothPath(_ pts: [CGPoint]) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: pts[0])
        if pts.count < 3 {
            path.line(to: pts[pts.count - 1])
        } else {
            for i in 1..<(pts.count - 1) {
                let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2)
                path.curve(to: mid, controlPoint1: pts[i], controlPoint2: pts[i])
            }
            path.line(to: pts[pts.count - 1])
        }
        return path
    }

    private func drawArrow(from a: CGPoint, to b: CGPoint, dashed: Bool) {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        guard len > 0.5 else { return }
        let ux = dx / len, uy = dy / len
        let headLen = min(len, width * 3.5 + 8)
        let halfW = headLen * 0.55
        let base = CGPoint(x: b.x - ux * headLen, y: b.y - uy * headLen)

        color.setStroke(); color.setFill()
        let shaft = NSBezierPath()
        shaft.move(to: a)
        shaft.line(to: CGPoint(x: base.x + ux * 1, y: base.y + uy * 1))
        shaft.lineWidth = width
        if dashed {
            // штрихи: длина и промежуток зависят от толщины
            shaft.lineCapStyle = .butt
            shaft.setLineDash([width * 2.4, width * 1.6], count: 2, phase: 0)
        } else {
            shaft.lineCapStyle = .round
        }
        shaft.stroke()

        let head = NSBezierPath()
        head.move(to: b)
        head.line(to: CGPoint(x: base.x - uy * halfW, y: base.y + ux * halfW))
        head.line(to: CGPoint(x: base.x + uy * halfW, y: base.y - ux * halfW))
        head.close()
        head.lineJoinStyle = .round
        head.lineWidth = max(1, width / 3)
        head.fill(); head.stroke()
    }

    /// Стрелка-клин: от тонкого начала толщина плавно растёт к острию.
    private func drawTaperedArrow(from a: CGPoint, to b: CGPoint) {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        guard len > 0.5 else { return }
        let ux = dx / len, uy = dy / len
        let nx = -uy, ny = ux                       // перпендикуляр
        let headLen = min(len * 0.6, width * 4.2 + 10)
        let headHalf = headLen * 0.62
        let startHalf = max(0.5, width * 0.12)      // почти точка в начале
        let baseHalf = width * 0.95                 // толщина у основания наконечника
        let base = CGPoint(x: b.x - ux * headLen, y: b.y - uy * headLen)
        func pt(_ p: CGPoint, _ k: CGFloat) -> CGPoint { CGPoint(x: p.x + nx * k, y: p.y + ny * k) }

        let path = NSBezierPath()
        path.move(to: pt(a, startHalf))
        path.line(to: pt(base, baseHalf))
        path.line(to: pt(base, headHalf))
        path.line(to: b)
        path.line(to: pt(base, -headHalf))
        path.line(to: pt(base, -baseHalf))
        path.line(to: pt(a, -startHalf))
        path.close()
        path.lineJoinStyle = .round
        path.lineWidth = max(1, width / 4)
        color.setFill(); color.setStroke()
        path.fill(); path.stroke()
    }
}

// MARK: - Выделение, перемещение, ручки

extension Annotation: Equatable {}

extension Annotation {
    var isLineLike: Bool { [.line, .arrow, .arrowDashed, .arrowTapered].contains(kind) }

    /// Рамка текста (как он рисуется), в пикселях снимка.
    var textFrame: CGRect {
        let attr = NSAttributedString(string: text,
                                      attributes: Annotation.textAttributes(color: color, fontSize: fontSize))
        let size = attr.boundingRect(with: CGSize(width: 1e6, height: 1e6),
                                     options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        return CGRect(x: points[0].x, y: points[0].y,
                      width: max(coverSize.width, ceil(size.width) + 2 * pad + (fill != nil ? 0 : 1)),
                      height: max(coverSize.height, ceil(size.height) + 2 * pad))
    }

    /// Рамка всего элемента — для пунктирного выделения.
    var bounds: CGRect {
        if kind == .text { return textFrame }
        let xs = points.map(\.x), ys = points.map(\.y)
        let r = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        let extra: CGFloat
        switch kind {
        case .arrow, .arrowDashed: extra = (width * 3.5 + 8) * 0.55
        case .arrowTapered: extra = (width * 4.2 + 10) * 0.62
        case .blur: extra = 0
        default: extra = width / 2
        }
        return r.insetBy(dx: -extra, dy: -extra)
    }

    /// Рамка точек штриха кисти/маркера (без учёта толщины) — по ней тянутся углы.
    var strokeBox: CGRect {
        let xs = points.map(\.x), ys = points.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    /// Ручки: концы линий/стрелок, углы прямоугольника/эллипса/текста/рисунка.
    var handles: [CGPoint] {
        if isLineLike { return [points[0], points[1]] }
        if [.rect, .ellipse, .blur, .text, .pen, .marker].contains(kind) {
            let r: CGRect
            switch kind {
            case .text: r = textFrame
            case .pen, .marker: r = strokeBox
            default: r = rect
            }
            return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                    CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
        }
        return []
    }

    /// filled: размытие ловит щелчок всей площадью, иначе — только краем, чтобы поверх него можно было рисовать.
    func hitTest(_ p: CGPoint, tolerance t: CGFloat, filled: Bool = false) -> Bool {
        if kind == .blur, filled { return rect.insetBy(dx: -t, dy: -t).contains(p) }
        if kind == .text { return textFrame.insetBy(dx: -t, dy: -t).contains(p) }
        let path = CGMutablePath()
        switch kind {
        case .pen, .marker: path.addLines(between: points.count == 1 ? [points[0], points[0]] : points)
        case .rect, .blur: path.addRect(rect)
        case .ellipse: path.addEllipse(in: rect)
        default: path.addLines(between: [points[0], points[1]])
        }
        var w = (kind == .blur ? 0 : width) + 2 * t
        if kind == .arrow || kind == .arrowDashed || kind == .arrowTapered { w = max(w, width * 2 + 2 * t) }
        return path.copy(strokingWithWidth: w, lineCap: .round, lineJoin: .round, miterLimit: 10).contains(p)
    }

    mutating func offset(_ dx: CGFloat, _ dy: CGFloat) {
        points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
    }

    mutating func moveHandle(_ h: Int, to p: CGPoint) {
        if isLineLike { points[h] = p; return }
        var r = (minX: rect.minX, minY: rect.minY, maxX: rect.maxX, maxY: rect.maxY)
        if h == 0 || h == 3 { r.minX = p.x } else { r.maxX = p.x }
        if h == 0 || h == 1 { r.minY = p.y } else { r.maxY = p.y }
        points = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY)]
    }

    /// Масштаб текста за угол рамки (как в Фотошопе): противоположный угол стоит на месте,
    /// размер шрифта меняется пропорционально. `orig` — состояние на начало перетаскивания.
    static func scaledText(_ orig: Annotation, handle h: Int, to p: CGPoint, minFont: CGFloat) -> Annotation {
        let f0 = orig.textFrame
        let fixed = orig.handles[(h + 2) % 4]
        let k = max(abs(p.x - fixed.x) / max(f0.width, 1), abs(p.y - fixed.y) / max(f0.height, 1))
        var a = orig
        a.fontSize = max(minFont, orig.fontSize * k)
        let kf = a.fontSize / orig.fontSize
        a.coverSize = CGSize(width: orig.coverSize.width * kf, height: orig.coverSize.height * kf)
        let f = a.textFrame
        let x = (h == 0 || h == 3) ? fixed.x - f.width : fixed.x
        let y = (h == 0 || h == 1) ? fixed.y - f.height : fixed.y
        a.points = [CGPoint(x: x, y: y)]
        return a
    }

    /// Растянуть рисунок за угол рамки: противоположный угол стоит на месте,
    /// точки штриха масштабируются по осям (через противоположный угол — отражение).
    /// `proportional` (Shift) сохраняет пропорции. `orig` — состояние на начало перетаскивания.
    static func scaledStroke(_ orig: Annotation, handle h: Int, to p: CGPoint, proportional: Bool) -> Annotation {
        let hs = orig.handles
        let fixed = hs[(h + 2) % 4], start = hs[h]
        let w0 = start.x - fixed.x, h0 = start.y - fixed.y
        var sx: CGFloat = abs(w0) < 1 ? 1 : (p.x - fixed.x) / w0
        var sy: CGFloat = abs(h0) < 1 ? 1 : (p.y - fixed.y) / h0
        if proportional || abs(w0) < 1 || abs(h0) < 1 {
            // Почти прямой штрих или Shift — одинаковый масштаб по обеим осям
            let k: CGFloat
            if abs(w0) < 1 { k = sy } else if abs(h0) < 1 { k = sx }
            else { k = max(abs(sx), abs(sy)) }
            sx = abs(w0) < 1 ? abs(k) : (sx < 0 ? -abs(k) : abs(k))
            sy = abs(h0) < 1 ? abs(k) : (sy < 0 ? -abs(k) : abs(k))
        }
        var a = orig
        a.points = orig.points.map { CGPoint(x: fixed.x + ($0.x - fixed.x) * sx, y: fixed.y + ($0.y - fixed.y) * sy) }
        return a
    }

    /// Упорядочить углы фигуры после перетаскивания ручки.
    mutating func normalize() {
        guard kind == .rect || kind == .ellipse || kind == .blur else { return }
        let r = rect
        points = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY)]
    }
}

// MARK: - Холст редактора

final class CanvasView: NSView, NSTextViewDelegate {
    /// Снимок меняется только обрезкой (и её отменой).
    private(set) var cgImage: CGImage {
        didSet {
            guard cgImage !== oldValue else { return }
            image = NSImage(cgImage: cgImage, size: pixelSize)
            needsDisplay = true
            onImageChange?()
        }
    }
    private var image: NSImage
    var pixelSize: CGSize { CGSize(width: cgImage.width, height: cgImage.height) }
    var onImageChange: (() -> Void)?
    let imgScale: CGFloat               // пикселей снимка на одну экранную точку

    /// Шаг истории: элементы вместе со снимком, чтобы обрезка отменялась наравне с рисованием.
    private struct State { var image: CGImage; var annotations: [Annotation] }
    private var state: State {
        get { State(image: cgImage, annotations: annotations) }
        set { annotations = newValue.annotations; cgImage = newValue.image }
    }
    private(set) var annotations: [Annotation] = []
    private var undoStack: [State] = []
    private var redoStack: [State] = []
    private var current: Annotation?

    /// Выделенный элемент: его можно двигать, тянуть за ручки, менять ему цвет и размер, удалить.
    private var selected: Int? { didSet { needsDisplay = true; notifySelectionSize() } }

    private func notifySelectionSize() {
        guard let i = selected, i < annotations.count else { return }
        onSelectionSize?(Sizes.value(of: annotations[i], scale: imgScale))
    }

    private enum Drag { case none, draw, move(CGPoint), handle(Int) }
    private var drag: Drag = .none
    private var dragSnapshotTaken = false

    /// Смена инструмента. Если выбрана иконка текста, а выделен (или правится) текст —
    /// этот текст переводится в выбранный вид: без фона, на светлой или на тёмной подложке.
    var tool: Tool = .pen {
        didSet {
            applyCrop()
            if tool.isText, isEditingText {
                textStyle = tool.textStyle
                textCover = nil; textCoverSize = .zero
                restyleText()
                return
            }
            commitText()
            if tool.isText {
                applyToSelected {
                    guard $0.kind == .text else { return }
                    $0.textStyle = self.tool.textStyle
                    $0.cover = nil; $0.coverSize = .zero
                }
            }
        }
    }
    /// Значение ползунка размера.
    var sizeValue: CGFloat = Sizes.initial {
        didSet {
            if isEditingText { textFontSize = fontSize; restyleText() }
            else {
                applyToSelected(coalesce: true) {
                    if $0.kind == .text { $0.fontSize = self.fontSize }
                    else { $0.width = self.strokeWidth(for: $0.kind) }
                }
            }
        }
    }
    /// Сообщает ползунку размер выделенного элемента.
    var onSelectionSize: ((CGFloat) -> Void)?
    private var lastCoalescedUndo = Date.distantPast
    private var coalesceStamp: (index: Int, depth: Int)?
    private var dragOrigin: Annotation?
    /// Выбранный базовый цвет. Из него строится гармоничная палитра; новые элементы
    /// по очереди получают её цвета. Выделенный элемент перекрашивается в выбранный цвет.
    var color: NSColor = ColorModel.color(hue: 0, brightness: 0.7) {
        didSet {
            harmony = ColorModel.compound(color)
            harmonyIndex = 0
            if isEditingText { textColor = color; restyleText() }
            else { applyToSelected(coalesce: true) { if $0.kind != .blur { $0.color = self.color } } }
        }
    }
    private(set) lazy var harmony: [NSColor] = ColorModel.compound(color)
    private(set) var harmonyIndex = 0 { didSet { onHarmonyChange?() } }
    var onHarmonyChange: (() -> Void)?
    /// Цвет, который получит следующий новый элемент.
    var nextColor: NSColor { harmony[harmonyIndex % harmony.count] }

    /// Клик по цвету палитры: он станет следующим и перекрасит выделенный элемент.
    func pickHarmony(_ i: Int) {
        harmonyIndex = i
        if isEditingText { textColor = nextColor; restyleText() }
        else { applyToSelected { if $0.kind != .blur { $0.color = self.nextColor } } }
    }

    // Редактирование текста
    private var textView: NSTextView?
    private var textOrigin: CGPoint = .zero
    private var textStyle: TextStyle = .plain
    private var textCover: NSColor?         // непрозрачная подложка правимого перевода
    private var textCoverSize: CGSize = .zero
    private var textColor: NSColor = palette[0].color
    private var textFontSize: CGFloat = 0
    private var editingIndex: Int?          // индекс правимого существующего текста

    init(cgImage: CGImage, scale: CGFloat) {
        self.cgImage = cgImage
        self.image = NSImage(cgImage: cgImage, size: CGSize(width: cgImage.width, height: cgImage.height))
        self.imgScale = scale
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var isEditingText: Bool { textView != nil }

    // Размеры в пикселях снимка
    func strokeWidth(for t: Tool) -> CGFloat { strokeWidth(for: t.kind) }
    func strokeWidth(for kind: Kind) -> CGFloat { Sizes.stroke(kind, sizeValue) * imgScale }
    var fontSize: CGFloat { Sizes.font(sizeValue) * imgScale }

    /// coalesce: частые изменения (движение ползунка) склеиваются в один шаг отмены.
    private func applyToSelected(coalesce: Bool = false, _ change: (inout Annotation) -> Void) {
        guard let i = selected, i < annotations.count else { return }
        var a = annotations[i]
        change(&a)
        guard a != annotations[i] else { return }
        // Склеиваем только подряд идущие движения ползунка на том же элементе без других правок между ними
        let sameRun = coalesce && coalesceStamp?.index == i && coalesceStamp?.depth == undoStack.count
            && Date().timeIntervalSince(lastCoalescedUndo) < 0.8
        if !sameRun { pushUndo() }
        if coalesce { lastCoalescedUndo = Date(); coalesceStamp = (i, undoStack.count) } else { coalesceStamp = nil }
        annotations[i] = a
        needsDisplay = true
    }

    // Отображение: снимок вписан в холст, без увеличения сверх реального размера
    var viewScale: CGFloat {
        let m: CGFloat = 28
        let aw = max(bounds.width - 2 * m, 10), ah = max(bounds.height - 2 * m, 10)
        return min(aw / pixelSize.width, ah / pixelSize.height, 1 / imgScale)
    }
    var imageRect: CGRect {
        let s = viewScale
        let w = pixelSize.width * s, h = pixelSize.height * s
        return CGRect(x: ((bounds.width - w) / 2).rounded(), y: ((bounds.height - h) / 2).rounded(), width: w, height: h)
    }
    func toImage(_ p: CGPoint) -> CGPoint {
        let r = imageRect, s = viewScale
        return CGPoint(x: (p.x - r.minX) / s, y: (p.y - r.minY) / s)
    }
    func toView(_ p: CGPoint) -> CGPoint {
        let r = imageRect, s = viewScale
        return CGPoint(x: r.minX + p.x * s, y: r.minY + p.y * s)
    }

    override func setFrameSize(_ newSize: NSSize) {
        commitText()
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    // MARK: Отрисовка

    func drawContent() {
        image.draw(in: CGRect(origin: .zero, size: pixelSize), from: .zero, operation: .copy,
                   fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        for (i, a) in annotations.enumerated() where !(isEditingText && i == editingIndex) { draw(a, above: i) }
        if let current { draw(current, above: annotations.count) }
        blurCache = blurCache.filter { $0.key <= annotations.count }
    }

    private func draw(_ a: Annotation, above n: Int) { if a.kind == .blur { drawBlur(a, above: n) } else { a.draw() } }

    // MARK: Размытие

    /// Размытые области: их текст «Текст» и «Перевести» не распознают.
    var blurAreas: [CGRect] { annotations.filter { $0.kind == .blur }.map(\.rect) }

    /// Готовый размытый кусок и всё, от чего он зависит: пока это не менялось, заново не считаем.
    private struct BlurPatch { var image: CGImage, below: [Annotation], rect: CGRect, radius: CGFloat, result: CGImage }
    private var blurCache: [Int: BlurPatch] = [:]
    private static let blurContext = CIContext(options: [.cacheIntermediates: false])

    /// Размывает снимок вместе с элементами, лежащими ниже (первые n), — иначе они остались бы читаемыми.
    private func drawBlur(_ a: Annotation, above n: Int) {
        let r = a.rect.integral.intersection(fullRect)
        guard r.width >= 1, r.height >= 1 else { return }
        let area = r.insetBy(dx: -3 * a.width, dy: -3 * a.width).integral.intersection(fullRect)
        let below = annotations.indices.prefix(n).filter { !(isEditingText && $0 == editingIndex) && annotations[$0].bounds.intersects(area) }
        let items = below.map { annotations[$0] }
        if let c = blurCache[n], c.image === cgImage, c.rect == r, c.radius == a.width, c.below == items {
            put(c.result, in: r); return
        }
        let under = bitmap(area) {
            if let part = cgImage.cropping(to: area) { put(part, in: area) }
            for i in below { draw(annotations[i], above: i) }
        }
        let result = under.flatMap { u -> CGImage? in
            let blurred = CIImage(cgImage: u).clampedToExtent().applyingGaussianBlur(sigma: Double(a.width))
            // у Core Image начало координат снизу
            let cut = CGRect(x: r.minX - area.minX, y: area.maxY - r.maxY, width: r.width, height: r.height)
            return CanvasView.blurContext.createCGImage(blurred, from: cut, format: .RGBA8, colorSpace: u.colorSpace)
        }
        guard let result else { NSColor.gray.setFill(); r.fill(); return }     // не вышло размыть — хотя бы закрываем
        blurCache[n] = BlurPatch(image: cgImage, below: items, rect: r, radius: a.width, result: result)
        put(result, in: r)
    }

    private func put(_ img: CGImage, in r: CGRect) {
        NSImage(cgImage: img, size: r.size).draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                                                 hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }

    /// Рисует часть снимка (координаты — его пиксели) в отдельную картинку того же разрешения.
    private func bitmap(_ area: CGRect, _ content: () -> Void) -> CGImage? {
        let w = Int(area.width), h = Int(area.height)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: cgImage.colorSpace ?? srgb, bitmapInfo: info)
                ?? CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                             space: srgb, bitmapInfo: info) else { return nil }
        ctx.translateBy(x: -area.minX, y: area.maxY)
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        content()
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    /// Фон панели со снимком: чуть темнее окна, как сгруппированные блоки в «Системных настройках».
    static let panelColor = NSColor(name: nil) { ap in
        ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.05) : NSColor(white: 0, alpha: 0.04)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
    }

    override func draw(_ dirtyRect: NSRect) {
        CanvasView.panelColor.setFill()
        bounds.fill()

        let r = imageRect
        // мягкая тень под снимком
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 16
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
        shadow.set()
        NSColor.white.setFill()
        r.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: r).addClip()
        let t = NSAffineTransform()
        t.translateX(by: r.minX, yBy: r.minY)
        t.scale(by: viewScale)
        t.concat()
        drawContent()
        NSGraphicsContext.restoreGraphicsState()

        if cropRect != nil { drawCrop() } else { drawSelection() }
        if let current, current.kind == .blur { dashedFrame(current.rect) }     // на ровном фоне размытия не видно
    }

    private func dashedFrame(_ b: CGRect) {
        let p = NSBezierPath(rect: viewRect(b))
        p.lineWidth = 1
        p.setLineDash([5, 3], count: 2, phase: 0)
        NSColor.controlAccentColor.setStroke(); p.stroke()
    }

    /// Рамка и ручки выделенного элемента (только на экране, в файл не попадают).
    private func drawSelection() {
        guard !isEditingText, let i = selected, i < annotations.count else { return }
        let a = annotations[i]
        let accent = NSColor.controlAccentColor
        if a.kind == .pen || a.kind == .marker || a.kind == .blur {
            dashedFrame(a.strokeBox)
        } else if a.handles.isEmpty || a.kind == .text {
            let b = a.bounds
            let o = toView(b.origin)
            let r = CGRect(x: o.x, y: o.y, width: b.width * viewScale, height: b.height * viewScale)
                .insetBy(dx: a.kind == .text ? 0 : -4, dy: a.kind == .text ? 0 : -4)
            let p = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
            p.lineWidth = 1.5
            p.setLineDash([5, 3], count: 2, phase: 0)
            accent.setStroke(); p.stroke()
        }
        for h in a.handles {
            let c = toView(h)
            let p = NSBezierPath(ovalIn: CGRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10))
            NSColor.white.setFill(); p.fill()
            p.lineWidth = 1.5; accent.setStroke(); p.stroke()
        }
    }

    /// Итоговое изображение в полном разрешении снимка.
    func renderCGImage() -> CGImage? {
        commitText()
        applyCrop()     // рамка обрезки на экране — значит, в файл идёт то, что в ней
        return bitmap(fullRect) { drawContent() }
    }

    // MARK: Поиск под курсором

    private func handleAt(_ p: CGPoint) -> Int? {
        guard let i = selected, i < annotations.count else { return nil }
        let r = 8 / viewScale
        return annotations[i].handles.firstIndex { hypot($0.x - p.x, $0.y - p.y) <= r }
    }

    private func elementAt(_ p: CGPoint) -> Int? {
        let tol = 5 / viewScale
        return annotations.indices.reversed().first { annotations[$0].hitTest(p, tolerance: tol, filled: tool == .blur) }
    }

    // MARK: Курсор

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor(event) }
    override func mouseMoved(with event: NSEvent) { updateCursor(event) }

    private func updateCursor(_ event: NSEvent) {
        let vp = convert(event.locationInWindow, from: nil)
        let p = toImage(vp)
        if cropRect != nil { cropCursor(vp).set(); return }
        if handleAt(p) != nil { NSCursor.crosshair.set() }
        else if elementAt(p) != nil { NSCursor.openHand.set() }
        else if imageRect.contains(vp) { (tool.isText ? NSCursor.iBeam : NSCursor.crosshair).set() }
        else { NSCursor.arrow.set() }
    }

    // MARK: Мышь

    override func mouseDown(with event: NSEvent) {
        if isEditingText { commitText(); return }
        window?.makeFirstResponder(self)
        if cropRect != nil { cropMouseDown(event); return }
        let p = toImage(convert(event.locationInWindow, from: nil))
        dragSnapshotTaken = false

        // 1. Ручка выделенного элемента
        if let h = handleAt(p) { dragOrigin = selected.map { annotations[$0] }; drag = .handle(h); return }

        // 2. Существующий элемент: выделить и тащить; двойной клик по тексту — править
        if let i = elementAt(p) {
            selected = i
            if event.clickCount >= 2, annotations[i].kind == .text { editText(at: i); return }
            drag = .move(p)
            NSCursor.closedHand.set()
            return
        }

        // 3. Новый элемент текущим инструментом
        selected = nil
        switch tool {
        case .text, .textLight, .textDark:
            beginText(at: p, style: tool.textStyle)
            drag = .none
        case .pen, .marker:
            current = Annotation(kind: tool.kind, color: nextColor, width: strokeWidth(for: tool), points: [p])
            drag = .draw
        default:
            current = Annotation(kind: tool.kind, color: nextColor, width: strokeWidth(for: tool), points: [p, p])
            drag = .draw
        }
        needsDisplay = true
    }

    private func snapshotOnce() {
        if !dragSnapshotTaken { pushUndo(); dragSnapshotTaken = true }
    }

    override func mouseDragged(with event: NSEvent) {
        if cropRect != nil { cropMouseDragged(event); return }
        let p = toImage(convert(event.locationInWindow, from: nil))
        switch drag {
        case .none:
            return
        case .draw:
            guard var c = current else { return }
            if c.kind == .pen || c.kind == .marker {
                if let last = c.points.last, hypot(last.x - p.x, last.y - p.y) < 1 { return }
                c.points.append(p)
            } else {
                c.points[1] = event.modifierFlags.contains(.shift) ? constrained(c.points[0], p, c.kind) : p
            }
            current = c
        case .move(let last):
            guard let i = selected else { return }
            snapshotOnce()
            annotations[i].offset(p.x - last.x, p.y - last.y)
            drag = .move(p)
        case .handle(let h):
            guard let i = selected else { return }
            snapshotOnce()
            var target = p
            let a = annotations[i]
            if a.kind == .text, let orig = dragOrigin {
                annotations[i] = Annotation.scaledText(orig, handle: h, to: p, minFont: 6 * imgScale)
                needsDisplay = true
                return
            }
            if a.kind == .pen || a.kind == .marker, let orig = dragOrigin {
                annotations[i] = Annotation.scaledStroke(orig, handle: h, to: p,
                                                         proportional: event.modifierFlags.contains(.shift))
                needsDisplay = true
                return
            }
            if event.modifierFlags.contains(.shift) {
                if a.isLineLike { target = constrained(a.points[1 - h], p, a.kind) }
                else { target = constrained(a.handles[(h + 2) % 4], p, a.kind) }
            }
            annotations[i].moveHandle(h, to: target)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if cropRect != nil { cropDrag = .none; updateCursor(event); return }
        defer { drag = .none; needsDisplay = true }
        switch drag {
        case .draw:
            guard let c = current else { return }
            current = nil
            if c.kind == .pen || c.kind == .marker {
                add(c)
            } else if c.kind == .blur ? min(c.rect.width, c.rect.height) > 2
                        : hypot(c.points[0].x - c.points[1].x, c.points[0].y - c.points[1].y) > 2 {
                add(c)
            } else {
                // просто щелчок внутри размытия другим инструментом — выделить его
                selected = annotations.indices.reversed().first { annotations[$0].kind == .blur && annotations[$0].rect.contains(c.points[0]) }
            }
        case .handle:
            if let i = selected { annotations[i].normalize() }
            dragOrigin = nil
            notifySelectionSize()
        case .move:
            updateCursor(event)
        case .none:
            break
        }
    }

    /// Shift: линии/стрелки — шаг 45°, фигуры — квадрат/круг.
    private func constrained(_ a: CGPoint, _ b: CGPoint, _ kind: Kind) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        switch kind {
        case .line, .arrow, .arrowDashed, .arrowTapered:
            let step = CGFloat.pi / 4
            let ang = (atan2(dy, dx) / step).rounded() * step
            let len = hypot(dx, dy)
            return CGPoint(x: a.x + cos(ang) * len, y: a.y + sin(ang) * len)
        case .rect, .ellipse, .blur:
            let m = max(abs(dx), abs(dy))
            return CGPoint(x: a.x + (dx < 0 ? -m : m), y: a.y + (dy < 0 ? -m : m))
        default:
            return b
        }
    }

    // MARK: Клавиатура

    override func keyDown(with event: NSEvent) {
        if cropRect != nil {
            switch Int(event.keyCode) {
            case kVK_Escape: cancelCrop()
            case kVK_Return, kVK_ANSI_KeypadEnter: applyCrop()
            default: super.keyDown(with: event)
            }
            return
        }
        switch Int(event.keyCode) {
        case kVK_Escape:
            if selected != nil { selected = nil } else { window?.performClose(nil) }
        case kVK_Delete, kVK_ForwardDelete:
            deleteSelected()
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
            nudge(event)
        default:
            super.keyDown(with: event)
        }
    }

    private func deleteSelected() {
        guard let i = selected, i < annotations.count else { NSSound.beep(); return }
        pushUndo()
        annotations.remove(at: i)
        selected = nil
    }

    /// Стрелки клавиатуры сдвигают выделенный элемент на 1 точку (с Shift — на 10).
    private func nudge(_ event: NSEvent) {
        guard let i = selected else { return }
        let step = (event.modifierFlags.contains(.shift) ? 10 : 1) * imgScale
        var dx: CGFloat = 0, dy: CGFloat = 0
        switch Int(event.keyCode) {
        case kVK_LeftArrow: dx = -step
        case kVK_RightArrow: dx = step
        case kVK_UpArrow: dy = -step
        default: dy = step
        }
        pushUndo()
        annotations[i].offset(dx, dy)
        needsDisplay = true
    }

    // MARK: История (снимки состояния: отменяются и рисование, и перемещения, и правки)

    private func pushUndo() {
        undoStack.append(state)
        if undoStack.count > 300 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    private func add(_ a: Annotation) {
        pushUndo()
        annotations.append(a)
        selected = annotations.count - 1
        if a.kind != .blur { harmonyIndex = (harmonyIndex + 1) % harmony.count }   // следующий элемент — следующий цвет палитры
        needsDisplay = true
    }

    /// Перевод или распознанный текст: одним шагом отмены кладёт элементы поверх исходного текста (под рисунки пользователя).
    /// Заменяет прежний результат той же кнопки и то, что лежит на том же месте от другой.
    func setRecognized(_ items: [Annotation]) {
        guard let source = items.first?.coverSource else { return }
        commitText()
        pushUndo()
        let frames = items.map(\.textFrame)
        annotations = items + annotations.filter { a in
            guard a.cover != nil else { return true }
            let f = a.textFrame
            return a.coverSource != source && !frames.contains { n in
                let both = n.intersection(f)
                return !both.isNull && both.width * both.height > 0.5 * min(n.width * n.height, f.width * f.height)
            }
        }
        selected = nil
        needsDisplay = true
    }

    func undo() {
        if isEditingText { cancelText(); return }
        if cropRect != nil { cancelCrop(); return }
        guard let prev = undoStack.popLast() else { NSSound.beep(); return }
        redoStack.append(state)
        state = prev
        selected = nil
        needsDisplay = true
    }

    func redo() {
        commitText()
        cancelCrop()
        guard let next = redoStack.popLast() else { NSSound.beep(); return }
        undoStack.append(state)
        state = next
        selected = nil
        needsDisplay = true
    }

    // MARK: Обрезка

    /// Рамка обрезки в пикселях снимка; nil — обычный режим.
    private(set) var cropRect: CGRect? {
        didSet {
            needsDisplay = true
            if (cropRect == nil) != (oldValue == nil) { onCropModeChange?() }
        }
    }
    var onCropModeChange: (() -> Void)?
    var isCropping: Bool { cropRect != nil }

    /// Что тянут: край или угол (-1/0/1 по осям), всю рамку или новую рамку с нуля.
    private enum CropDrag { case none, edge(Int, Int), move(CGPoint), new(CGPoint) }
    private var cropDrag: CropDrag = .none
    private var cropOrigin: CGRect = .zero      // рамка в начале перетаскивания

    private var fullRect: CGRect { CGRect(origin: .zero, size: pixelSize) }
    private var minCropSide: CGFloat { min(16, pixelSize.width, pixelSize.height) }

    func beginCrop() {
        guard cropRect == nil else { return }
        commitText()
        current = nil; drag = .none
        selected = nil
        cropDrag = .none
        cropRect = fullRect
        window?.makeFirstResponder(self)
    }

    func cancelCrop() { cropDrag = .none; if cropRect != nil { cropRect = nil } }

    /// Обрезать по рамке одним шагом отмены. Рамка во весь снимок просто закрывает режим.
    func applyCrop() {
        guard let r = cropRect?.integral.intersection(fullRect) else { return }
        cancelCrop()
        guard r != fullRect, r.width >= 1, r.height >= 1, let cut = cgImage.cropping(to: r) else { return }
        pushUndo()
        // элементы, целиком оставшиеся за рамкой, убираем: их не было бы видно, но они ловили бы щелчки
        let kept = annotations.filter { $0.bounds.intersects(r) }.map { a -> Annotation in
            var a = a
            a.offset(-r.minX, -r.minY)
            return a
        }
        state = State(image: cut, annotations: kept)
        selected = nil
    }

    private func viewRect(_ r: CGRect) -> CGRect {
        CGRect(origin: toView(r.origin), size: CGSize(width: r.width * viewScale, height: r.height * viewScale))
    }

    /// Край или угол рамки под курсором.
    private func cropEdge(at vp: CGPoint) -> (Int, Int)? {
        guard let c = cropRect else { return nil }
        let r = viewRect(c), tol: CGFloat = 8
        guard r.insetBy(dx: -tol, dy: -tol).contains(vp) else { return nil }
        func side(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> Int {
            let a = abs(v - lo), b = abs(v - hi)
            return min(a, b) > tol ? 0 : a < b ? -1 : 1
        }
        let e = (side(vp.x, r.minX, r.maxX), side(vp.y, r.minY, r.maxY))
        return e == (0, 0) ? nil : e
    }

    private func cropCursor(_ vp: CGPoint) -> NSCursor {
        if let (x, y) = cropEdge(at: vp) {
            if #available(macOS 15, *) {
                let pos: NSCursor.FrameResizePosition =
                    x == 0 ? (y < 0 ? .top : .bottom)
                    : y == 0 ? (x < 0 ? .left : .right)
                    : x < 0 ? (y < 0 ? .topLeft : .bottomLeft) : (y < 0 ? .topRight : .bottomRight)
                return .frameResize(position: pos, directions: .all)
            }
            return y == 0 ? .resizeLeftRight : x == 0 ? .resizeUpDown : .crosshair
        }
        if let c = cropRect, c != fullRect, viewRect(c).contains(vp) { return .openHand }
        return .crosshair
    }

    private func clampToImage(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), pixelSize.width).rounded(), y: min(max(p.y, 0), pixelSize.height).rounded())
    }

    private func cropMouseDown(_ event: NSEvent) {
        guard let c = cropRect else { return }
        let vp = convert(event.locationInWindow, from: nil), p = toImage(vp)
        cropOrigin = c
        if let (x, y) = cropEdge(at: vp) { cropDrag = .edge(x, y) }
        else if c.contains(p), event.clickCount >= 2 { applyCrop() }
        else if c != fullRect, c.contains(p) { cropDrag = .move(p); NSCursor.closedHand.set() }
        else { cropDrag = .new(clampToImage(p)) }       // вся картинка или место за рамкой — рисуем рамку заново
    }

    private func cropMouseDragged(_ event: NSEvent) {
        let raw = toImage(convert(event.locationInWindow, from: nil)), p = clampToImage(raw), o = cropOrigin, m = minCropSide
        switch cropDrag {
        case .none:
            return
        case .edge(let x, let y):
            let x0 = x < 0 ? min(p.x, o.maxX - m) : o.minX, x1 = x > 0 ? max(p.x, o.minX + m) : o.maxX
            let y0 = y < 0 ? min(p.y, o.maxY - m) : o.minY, y1 = y > 0 ? max(p.y, o.minY + m) : o.maxY
            cropRect = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        case .move(let from):
            let x = min(max(o.minX + (raw.x - from.x).rounded(), 0), pixelSize.width - o.width)
            let y = min(max(o.minY + (raw.y - from.y).rounded(), 0), pixelSize.height - o.height)
            cropRect = CGRect(x: x, y: y, width: o.width, height: o.height)
        case .new(let a):
            let r = CGRect(x: min(a.x, p.x), y: min(a.y, p.y), width: abs(a.x - p.x), height: abs(a.y - p.y))
            cropRect = r.width >= m && r.height >= m ? r : o    // случайный щелчок рамку не сбивает
        }
    }

    /// Затемнение вокруг рамки, ручки и подсказка под снимком (только на экране).
    private func drawCrop() {
        guard let c = cropRect else { return }
        let r = viewRect(c), all = imageRect
        let dim = NSBezierPath(rect: all)
        dim.appendRect(r)
        dim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.55).setFill(); dim.fill()

        let accent = NSColor.controlAccentColor
        let border = NSBezierPath(rect: r)
        border.lineWidth = 1.5
        accent.setStroke(); border.stroke()
        for x in [r.minX, r.midX, r.maxX] {
            for y in [r.minY, r.midY, r.maxY] where !(x == r.midX && y == r.midY) {
                let h = NSBezierPath(ovalIn: CGRect(x: x - 5, y: y - 5, width: 10, height: 10))
                NSColor.white.setFill(); h.fill()
                h.lineWidth = 1.5; accent.setStroke(); h.stroke()
            }
        }

        let hint = NSAttributedString(string: "\(Int(c.width)) × \(Int(c.height))   ·   Enter — обрезать   ·   Esc — отмена", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor])
        let s = hint.size()
        hint.draw(at: CGPoint(x: (all.midX - s.width / 2).rounded(), y: all.maxY + 8))
    }

    // MARK: Текст

    private func beginText(at p: CGPoint, style: TextStyle) {
        editingIndex = nil
        textOrigin = p
        textStyle = style
        textCover = nil; textCoverSize = .zero
        textColor = nextColor
        textFontSize = fontSize
        openTextView("")
    }

    /// Правка уже добавленного текста (двойной клик).
    private func editText(at i: Int) {
        let a = annotations[i]
        editingIndex = i
        textOrigin = a.points[0]
        textStyle = a.textStyle
        textCover = a.cover; textCoverSize = a.coverSize
        textColor = a.color
        textFontSize = a.fontSize
        openTextView(a.text)
        textView?.selectAll(nil)
        needsDisplay = true
    }

    private func openTextView(_ string: String) {
        let tv = NSTextView(frame: .zero)
        tv.isRichText = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.textContainer?.lineFragmentPadding = 0
        tv.isHorizontallyResizable = true
        tv.isVerticallyResizable = true
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.heightTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: 1e6, height: 1e6)
        tv.maxSize = NSSize(width: 1e6, height: 1e6)
        tv.wantsLayer = true
        tv.string = string
        tv.delegate = self
        textView = tv
        restyleText()
        addSubview(tv)
        window?.makeFirstResponder(tv)
    }

    /// Применяет цвет/размер к редактируемому тексту.
    private func restyleText() {
        guard let tv = textView else { needsDisplay = true; return }
        let s = viewScale
        let font = Annotation.font(textFontSize * s)
        let fg = textColor
        let fill = textCover ?? textStyle.fill
        let hasFill = fill != nil
        tv.font = font
        tv.textColor = fg
        tv.insertionPointColor = fg
        tv.typingAttributes = [.font: font, .foregroundColor: fg]
        tv.drawsBackground = hasFill
        tv.backgroundColor = fill ?? .clear
        let pad = Annotation.pad(textFontSize, style: textStyle, cover: textCover) * s
        tv.textContainerInset = NSSize(width: pad, height: pad)
        tv.layer?.cornerRadius = pad
        tv.layer?.borderWidth = hasFill ? 0 : 1
        tv.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor
        resizeTextView()
    }

    private func resizeTextView() {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer, let font = tv.font else { return }
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc)
        let inset = tv.textContainerInset
        let lineH = lm.defaultLineHeight(for: font)
        let o = toView(textOrigin)
        tv.frame = NSRect(x: o.x, y: o.y,
                          width: max(textCoverSize.width * viewScale, max(used.width, font.pointSize * 0.6) + 2 * inset.width + 2),
                          height: max(textCoverSize.height * viewScale, max(used.height, lineH) + 2 * inset.height))
    }

    func textDidChange(_ notification: Notification) { resizeTextView() }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { commitText(); return true }
        return false
    }

    func commitText() {
        guard let tv = textView else { return }
        let str = tv.string
        textView = nil
        tv.removeFromSuperview()
        if window?.firstResponder == nil || window?.firstResponder === tv { window?.makeFirstResponder(self) }
        let empty = str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var new = Annotation(kind: .text, color: textColor, points: [textOrigin],
                             text: str, fontSize: textFontSize, textStyle: textStyle,
                             cover: textCover, coverSize: textCoverSize)
        if let i = editingIndex, i < annotations.count {
            new.coverSource = annotations[i].coverSource
            if empty {
                pushUndo(); annotations.remove(at: i); selected = nil
            } else {
                if new != annotations[i] { pushUndo(); annotations[i] = new }
                selected = i
            }
        } else if !empty {
            add(new)
        }
        editingIndex = nil
        needsDisplay = true
    }

    private func cancelText() {
        textView?.removeFromSuperview()
        textView = nil
        editingIndex = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    // Для самопроверки без UI
    func addForTest(_ a: Annotation) { add(a) }
    func selectForTest(_ i: Int?) { selected = i }
    var selectedForTest: Int? { selected }
    func cropForTest(_ r: CGRect) { cropRect = r }
}

// MARK: - Плоская кнопка в стиле «Системных настроек»

/// Без рамки и подложки. При наведении — едва заметный фон, выбранная — мягкий акцентный фон и акцентная иконка.
class HoverButton: NSButton {
    var onClick: (() -> Void)?
    var baseTint: NSColor = .secondaryLabelColor { didSet { updateLook() } }
    var chosen = false { didSet { updateLook() } }
    private var hovering = false { didSet { updateLook() } }

    static func make(title: String = "", image: NSImage?, tip: String, onClick: @escaping () -> Void) -> HoverButton {
        let b = HoverButton(title: title, image: image ?? NSImage(), target: nil, action: nil)
        b.target = b
        b.action = #selector(fire)
        b.onClick = onClick
        b.isBordered = false
        b.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        b.toolTip = tip
        b.focusRingType = .none
        b.updateLook()
        return b
    }

    @objc private func fire() { onClick?() }

    private var fill: NSColor?

    override func draw(_ dirtyRect: NSRect) {
        if let fill {
            fill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
        super.draw(dirtyRect)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLook()
    }

    func updateLook() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if chosen {
                fill = NSColor.controlAccentColor.withAlphaComponent(0.16)
                contentTintColor = .controlAccentColor
            } else {
                fill = hovering ? NSColor.labelColor.withAlphaComponent(0.06) : nil
                contentTintColor = baseTint
            }
            needsDisplay = true
        }
    }
}

// MARK: - Окно редактора

final class EditorController: NSObject, NSWindowDelegate {
    let window: NSWindow
    let canvas: CanvasView
    var onClose: (() -> Void)?

    init(cgImage: CGImage, scale: CGFloat, screen: NSScreen) {
        canvas = CanvasView(cgImage: cgImage, scale: scale)

        // Окно всегда занимает половину площади экрана (стороны × 1/√2 ≈ 71%), по центру.
        let sf = screen.frame
        let k: CGFloat = 1 / 2.0.squareRoot()
        let size = NSSize(width: (sf.width * k).rounded(), height: (sf.height * k).rounded())
        let frame = NSRect(x: (sf.midX - size.width / 2).rounded(), y: (sf.midY - size.height / 2).rounded(),
                           width: size.width, height: size.height)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.setFrame(frame, display: false)
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .windowBackgroundColor
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 760, height: 480)
        super.init()
        window.delegate = self
        updateTitle()
        canvas.onImageChange = { [weak self] in
            self?.updateTitle()
            self?.translator?.cancel()      // распознавался прежний снимок — перевод лёг бы не туда
            self?.finishText()
        }
        buildUI()
    }

    private func updateTitle() {
        window.title = "Скриншот — \(canvas.cgImage.width)×\(canvas.cgImage.height)"
    }

    func show() {
        // Окно должно появиться на том столе, где сделан снимок, даже поверх чужой полноэкранной программы
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
        // Программу активируем только теперь: если сделать это раньше, а на другом столе есть её окно, macOS уйдёт туда
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Дальше это обычное окно: остаётся на своём столе и раскрывается на весь экран
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak window] in window?.collectionBehavior = [.managed, .fullScreenPrimary] }
    }

    // MARK: Интерфейс

    private let iconConfig = NSImage.SymbolConfiguration(pointSize: 16, weight: .regular)

    private func symbol(_ name: String, _ desc: String) -> NSImage {
        if let img = NSImage(systemSymbolName: name, accessibilityDescription: desc)?.withSymbolConfiguration(iconConfig) {
            return img
        }
        return NSImage(size: NSSize(width: 20, height: 20), flipped: false) { r in
            (desc.prefix(1) as NSString).draw(in: r, withAttributes: [.font: NSFont.systemFont(ofSize: 14)]); return true
        }
    }

    private func dot(_ d: CGFloat) -> NSImage {
        let img = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { r in
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)).fill()
            return true
        }
        img.isTemplate = true
        return img
    }

    private func swatch(_ c: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
            let p = NSBezierPath(roundedRect: r.insetBy(dx: 1.5, dy: 1.5), xRadius: 4, yRadius: 4)
            c.setFill(); p.fill()
            NSColor.tertiaryLabelColor.setStroke(); p.lineWidth = 1; p.stroke()
            return true
        }
    }

    /// Иконки инструментов; две новые стрелки рисуются вручную в стиле SF Symbols.
    private func toolImage(_ t: Tool) -> NSImage {
        if t == .textLight || t == .textDark {
            let img = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { r in
                let box = NSBezierPath(roundedRect: r.insetBy(dx: 1.5, dy: 2), xRadius: 4, yRadius: 4)
                let a = NSAttributedString(string: "A", attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .bold),
                                                                      .foregroundColor: NSColor.black])
                let sz = a.size()
                let at = NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2)
                NSColor.black.set()
                if t == .textLight {
                    box.lineWidth = 1.3; box.stroke(); a.draw(at: at)
                } else {
                    box.fill()
                    NSGraphicsContext.current?.compositingOperation = .destinationOut
                    a.draw(at: at)
                    NSGraphicsContext.current?.compositingOperation = .sourceOver
                }
                return true
            }
            img.isTemplate = true
            return img
        }
        guard t == .arrowDashed || t == .arrowTapered else { return symbol(t.symbol, t.title) }
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let a = NSPoint(x: 3.5, y: 3.5), b = NSPoint(x: 14.5, y: 14.5)
            NSColor.black.set()
            if t == .arrowDashed {
                let s = NSBezierPath(); s.move(to: a); s.line(to: NSPoint(x: 11.5, y: 11.5))
                s.lineWidth = 1.5; s.setLineDash([2.6, 2], count: 2, phase: 0); s.stroke()
                let h = NSBezierPath(); h.move(to: NSPoint(x: 7.5, y: 14.5)); h.line(to: b); h.line(to: NSPoint(x: 14.5, y: 7.5))
                h.lineWidth = 1.5; h.lineCapStyle = .round; h.lineJoinStyle = .round; h.stroke()
            } else {
                let p = NSBezierPath()
                p.move(to: NSPoint(x: 3.2, y: 3.8)); p.line(to: NSPoint(x: 10.2, y: 8.6))
                p.line(to: NSPoint(x: 8.2, y: 12.4)); p.line(to: b); p.line(to: NSPoint(x: 12.4, y: 8.2))
                p.line(to: NSPoint(x: 8.6, y: 10.2)); p.line(to: NSPoint(x: 3.8, y: 3.2)); p.close()
                p.lineJoinStyle = .round; p.lineWidth = 0.6; p.fill(); p.stroke()
            }
            return true
        }
        img.isTemplate = true
        return img
    }

    /// Группа плоских кнопок, из которых выбрана одна.
    private func choiceGroup(_ images: [NSImage], tips: [String], selected: Int,
                             onSelect: @escaping (Int) -> Void) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 2
        for (i, img) in images.enumerated() {
            let b = HoverButton.make(image: img, tip: tips[i]) { [weak stack] in
                stack?.arrangedSubviews.enumerated().forEach { ($0.element as? HoverButton)?.chosen = $0.offset == i }
                onSelect(i)
            }
            b.chosen = i == selected
            b.widthAnchor.constraint(equalToConstant: 36).isActive = true
            b.heightAnchor.constraint(equalToConstant: 32).isActive = true
            stack.addArrangedSubview(b)
        }
        return stack
    }

    private func separator() -> NSView {
        let v = NSBox()
        v.boxType = .separator
        v.heightAnchor.constraint(equalToConstant: 20).isActive = true
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        return v
    }

    private func button(_ title: String, _ sym: String, _ tip: String, _ action: @escaping () -> Void) -> HoverButton {
        let b = HoverButton.make(title: title.isEmpty ? "" : " \(title)", image: symbol(sym, title.isEmpty ? tip : title),
                                 tip: tip, onClick: action)
        b.baseTint = title.isEmpty ? .secondaryLabelColor : .labelColor
        b.font = .systemFont(ofSize: 13, weight: .regular)
        b.imageHugsTitle = true     // иконка рядом с подписью, а не у края кнопки
        b.widthAnchor.constraint(greaterThanOrEqualToConstant: title.isEmpty ? 34 : 116).isActive = true
        b.heightAnchor.constraint(equalToConstant: 30).isActive = true
        return b
    }

    private let translateTip = "Перевести английский текст на снимке (⌘T). Повторно — перевести заново, ⌘Z — вернуть как было"
    private let textTip = "Сделать русский текст на снимке редактируемым (⌘⇧T). Двойной клик по тексту — править, ⌘Z — вернуть как было"
    private var translateButton: HoverButton!
    private var textButton: HoverButton!

    private func buildUI() {
        let tools = choiceGroup(Tool.allCases.map { toolImage($0) }, tips: Tool.allCases.map(\.title),
                                selected: Tool.pen.rawValue) { [weak self] i in
            guard let self else { return }
            self.canvas.tool = Tool(rawValue: i) ?? .pen
            self.window.invalidateCursorRects(for: self.canvas)
        }
        let slider = NSSlider(value: Double(Sizes.initial), minValue: Double(Sizes.minValue), maxValue: Double(Sizes.maxValue),
                              target: self, action: #selector(sliderChanged(_:)))
        slider.isContinuous = true
        slider.controlSize = .small
        slider.toolTip = "Размер: толщина линий, размер текста, сила размытия"
        slider.widthAnchor.constraint(equalToConstant: 120).isActive = true
        canvas.onSelectionSize = { [weak slider] v in slider?.doubleValue = Double(v) }
        let small = NSImageView(image: dot(5)), big = NSImageView(image: dot(13))
        small.contentTintColor = .secondaryLabelColor; big.contentTintColor = .secondaryLabelColor
        let sizes = NSStackView(views: [small, slider, big])
        sizes.spacing = 8
        // Цвет: полоса оттенка + полоса яркости, рядом гармоничная палитра
        var hue: CGFloat = 0, bright: CGFloat = 0.7
        let hueStrip = GradientStrip(value: hue) { ColorModel.hsv($0, 1, 1) }
        let brightStrip = GradientStrip(value: bright) { ColorModel.color(hue: 0, brightness: $0) }
        for st in [hueStrip, brightStrip] {
            st.widthAnchor.constraint(equalToConstant: 150).isActive = true
            st.heightAnchor.constraint(equalToConstant: 16).isActive = true
        }
        hueStrip.toolTip = "Оттенок"
        brightStrip.toolTip = "Яркость: от чёрного до белого"
        hueStrip.onChange = { [weak self, weak brightStrip] v in
            hue = v
            brightStrip?.colorAt = { ColorModel.color(hue: v, brightness: $0) }
            self?.canvas.color = ColorModel.color(hue: hue, brightness: bright)
        }
        brightStrip.onChange = { [weak self] v in
            bright = v
            self?.canvas.color = ColorModel.color(hue: hue, brightness: bright)
        }
        let strips = NSStackView(views: [hueStrip, brightStrip])
        strips.orientation = .vertical
        strips.spacing = 2

        let harmonyView = HarmonyView()
        harmonyView.toolTip = "Гармоничные цвета: каждый новый элемент получает следующий. Клик — выбрать цвет"
        harmonyView.colors = canvas.harmony
        harmonyView.onPick = { [weak self] i in self?.canvas.pickHarmony(i) }
        canvas.onHarmonyChange = { [weak self, weak harmonyView] in
            guard let self else { return }
            harmonyView?.colors = self.canvas.harmony
            harmonyView?.nextIndex = self.canvas.harmonyIndex
        }
        let colors = NSStackView(views: [strips, harmonyView])
        colors.spacing = 10

        let top = NSStackView(views: [tools, separator(), sizes, separator(), colors])
        top.orientation = .horizontal
        top.spacing = 16

        let undo = button("", "arrow.uturn.backward", "Отменить (⌘Z)") { [weak self] in self?.canvas.undo() }
        let redo = button("", "arrow.uturn.forward", "Повторить (⌘⇧Z)") { [weak self] in self?.canvas.redo() }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let copy = button("Копировать", "doc.on.doc", "Скопировать в буфер обмена и закрыть (⌘C)") { [weak self] in self?.copy(nil) }
        let save = button("Сохранить", "square.and.arrow.down", "Сохранить PNG в Загрузки/Screenshots и закрыть (⌘S)") {
            [weak self] in self?.saveImage(nil)
        }
        let translate = button("Перевести", "translate", translateTip) {
            [weak self] in self?.translateImage(nil)
        }
        translateButton = translate
        let crop = button("Обрезать", "crop", "Обрезать снимок (⌘K). Enter — применить, Esc — отмена") { [weak self] in self?.cropImage(nil) }
        canvas.onCropModeChange = { [weak self, weak crop] in
            guard let self, let crop else { return }
            crop.chosen = self.canvas.isCropping
            crop.title = self.canvas.isCropping ? " Готово" : " Обрезать"
        }
        let text = button("Текст", "text.viewfinder", textTip) {
            [weak self] in self?.recognizeImageText(nil)
        }
        textButton = text
        let bottom = NSStackView(views: [undo, redo, spacer, crop, text, translate, copy, save])
        bottom.orientation = .horizontal
        bottom.spacing = 6

        let content = window.contentView!
        for v in [top, canvas, bottom] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            top.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            top.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 20),

            canvas.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 12),
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            canvas.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -12),

            bottom.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
    }

    // MARK: Действия

    @objc func sliderChanged(_ s: NSSlider) { canvas.sizeValue = CGFloat(s.doubleValue) }
    @objc func undoAnnotation(_ sender: Any?) { canvas.undo() }
    @objc func redoAnnotation(_ sender: Any?) { canvas.redo() }

    /// Включает рамку обрезки; повторное нажатие применяет её.
    @objc func cropImage(_ sender: Any?) {
        if canvas.isCropping { canvas.applyCrop() } else { canvas.beginCrop() }
    }

    private func pngData() -> Data? {
        guard let cg = canvas.renderCGImage() else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }

    @objc func copy(_ sender: Any?) {
        guard let cg = canvas.renderCGImage() else { return }
        let rep = NSBitmapImageRep(cgImage: cg)
        rep.size = NSSize(width: CGFloat(cg.width) / canvas.imgScale, height: CGFloat(cg.height) / canvas.imgScale)
        let pb = NSPasteboard.general
        pb.declareTypes([.png, .tiff], owner: nil)
        if let png = rep.representation(using: .png, properties: [:]) { pb.setData(png, forType: .png) }
        if let tiff = rep.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
        window.close()   // скопировали — окно больше не нужно
    }

    @objc func saveImage(_ sender: Any?) {
        guard let data = pngData() else { NSSound.beep(); return }
        let fm = FileManager.default
        let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        let dir = downloads.appendingPathComponent("Screenshots", isDirectory: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'в' HH.mm.ss"
        let base = "Скриншот \(f.string(from: Date()))"
        var url = dir.appendingPathComponent(base + ".png")
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) (\(n)).png"); n += 1
        }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: url)
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        window.close()   // сохранили — окно больше не нужно (при ошибке окно остаётся открытым)
    }

    private var translator: ImageTranslator?

    /// Распознаёт текст снимка и кладёт поверх него перевод обычными текстовыми элементами.
    @objc func translateImage(_ sender: Any?) {
        guard translator == nil else { return }
        guard #available(macOS 15, *) else {
            showFailure(on: translateButton, " Перевести", translateTip, TranslateError.needsNewerSystem); return
        }
        canvas.applyCrop()
        let t = ImageTranslator(image: canvas.cgImage) { [weak self] in self?.canvas.blurAreas ?? [] }
        translator = t
        translateButton.title = " Перевожу…"
        translateButton.isEnabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self, weak t] in
            guard let self, let t, self.translator === t, t.isRecognizing else { return }
            self.translateButton.title = " Готовлю распознавание, около минуты…"
        }
        t.run(in: window) { [weak self] result in
            guard let self else { return }
            self.translator = nil
            self.translateButton.title = " Перевести"
            self.translateButton.isEnabled = true
            guard self.window.isVisible else { return }
            switch result {
            case .success(let items): self.canvas.setRecognized(items)
            case .failure(let e): if !(e is CancellationError) { self.showFailure(on: self.translateButton, " Перевести", self.translateTip, e) }
            }
        }
    }

    private var textJob = 0             // номер текущего распознавания: результат прежнего снимка отбрасывается

    /// Распознаёт русский текст и кладёт его поверх снимка редактируемыми элементами — так же, как «Перевести» кладёт перевод.
    @objc func recognizeImageText(_ sender: Any?) {
        guard textButton.isEnabled else { return }
        canvas.applyCrop()
        textJob += 1
        let job = textJob, image = canvas.cgImage
        textButton.title = " Распознаю…"
        textButton.isEnabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.textJob == job, !self.textButton.isEnabled else { return }
            self.textButton.title = " Готовлю распознавание, около минуты…"
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try recognizeText(image, languages: russianText) }
            DispatchQueue.main.async {
                guard let self, self.textJob == job else { return }
                self.finishText()
                guard self.window.isVisible else { return }
                switch result {
                case .success(let lines):
                    let blocks = TextLayout.russian(TextLayout.visible(lines, hidden: self.canvas.blurAreas))
                    self.canvas.setRecognized(ImageTranslator.build(blocks, image: image))
                case .failure(let e): self.showFailure(on: self.textButton, " Текст", self.textTip, e)
                }
            }
        }
    }

    private func finishText() {
        textJob += 1
        textButton.title = " Текст"
        textButton.isEnabled = true
    }

    /// Окон и уведомлений нет: о настоящей ошибке пару секунд говорит сама кнопка, причина — в её подсказке.
    private func showFailure(on b: HoverButton, _ title: String, _ tip: String, _ error: Error) {
        let failed = " Не удалось"
        b.title = failed
        b.toolTip = error.localizedDescription
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak b] in
            b?.toolTip = tip
            if b?.title == failed { b?.title = title }
        }
    }

    func windowWillClose(_ notification: Notification) { translator?.cancel(); textJob += 1; onClose?() }
}

// MARK: - Выделение области

/// Панель, которая принимает мышь и клавиатуру, не активируя программу. Если активировать программу, пока её редактор
/// открыт на другом рабочем столе, macOS переключится на тот стол, и выделять придётся не то, что было на экране.
final class OverlayWindow: NSPanel {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        isReleasedWhenClosed = false
        hidesOnDeactivate = false          // у панелей по умолчанию true, а программа здесь как раз неактивна
        becomesKeyOnlyIfNeeded = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
    override var canBecomeKey: Bool { true }
}

/// macOS не даёт фоновой программе менять курсор, а при выделении программа фоновая. Разрешение включается только
/// недокументированным свойством, поэтому ищем функции по имени: если их не станет, вместо креста будет стрелка.
let allowBackgroundCursor: Void = {
    typealias MainConnection = @convention(c) () -> Int32
    typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    let all = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
    guard let a = dlsym(all, "CGSMainConnectionID"), let b = dlsym(all, "CGSSetConnectionProperty") else { return }
    let cid = unsafeBitCast(a, to: MainConnection.self)()
    _ = unsafeBitCast(b, to: SetProperty.self)(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
}()

final class SelectionView: NSView {
    let image: NSImage
    let pixelScale: CGFloat
    var onFinish: ((CGRect?) -> Void)?
    private var start: CGPoint?
    private var end: CGPoint?

    init(frame: NSRect, image: NSImage, pixelScale: CGFloat) {
        self.image = image
        self.pixelScale = pixelScale
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    // Программа при выделении неактивна, поэтому курсор ставим и сами
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseMoved, .cursorUpdate], owner: self))
    }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.crosshair.set() }

    private var selection: CGRect? {
        guard let a = start, let b = end else { return nil }
        let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        return r.integral.intersection(bounds)
    }

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        let dim = NSColor.black.withAlphaComponent(0.45)
        guard let r = selection, r.width > 0, r.height > 0 else {
            dim.setFill(); bounds.fill()
            label("Выделите область  ·  Esc — отмена",
                  at: CGPoint(x: bounds.midX, y: bounds.midY), centered: true)
            return
        }
        let path = NSBezierPath(rect: bounds)
        path.append(NSBezierPath(rect: r))
        path.windingRule = .evenOdd
        dim.setFill(); path.fill()

        let border = NSBezierPath(rect: r.insetBy(dx: -0.5, dy: -0.5))
        border.lineWidth = 1
        NSColor.white.setStroke(); border.stroke()

        let text = "\(Int((r.width * pixelScale).rounded())) × \(Int((r.height * pixelScale).rounded()))"
        let y = r.minY > 30 ? r.minY - 26 : r.maxY + 6
        label(text, at: CGPoint(x: r.minX, y: y), centered: false)
    }

    private func label(_ s: String, at p: CGPoint, centered: Bool) {
        let attr = NSAttributedString(string: s, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white])
        let size = attr.size()
        var r = CGRect(x: p.x, y: p.y, width: size.width + 14, height: size.height + 6)
        if centered { r.origin = CGPoint(x: p.x - r.width / 2, y: p.y - r.height / 2) }
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        attr.draw(at: CGPoint(x: r.minX + 7, y: r.minY + 3))
    }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        end = start
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        end = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        end = convert(event.locationInWindow, from: nil)
        // Только область: клик без протягивания ничего не снимает
        if let r = selection, r.width >= 4, r.height >= 4 { onFinish?(r) } else { start = nil; end = nil; needsDisplay = true }
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape) { onFinish?(nil) } else { super.keyDown(with: event) }
    }
}

// MARK: - Захват экрана

/// Снимок экрана целиком внутри процесса (ScreenCaptureKit), в полном разрешении.
func captureScreen(_ screen: NSScreen, completion: @escaping (CGImage?, String?) -> Void) {
    let key = NSDeviceDescriptionKey("NSScreenNumber")
    let displayID = (screen.deviceDescription[key] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    let scale = screen.backingScaleFactor
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, error in
        guard let content,
              let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            DispatchQueue.main.async { completion(nil, error?.localizedDescription) }
            return
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.width = Int(CGFloat(display.width) * scale)
        cfg.height = Int(CGFloat(display.height) * scale)
        cfg.showsCursor = false
        cfg.captureResolution = .best
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { image, error in
            DispatchQueue.main.async { completion(image, error?.localizedDescription) }
        }
    }
}

// MARK: - Приложение

var hotKeyRef: EventHotKeyRef?

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var overlay: OverlayWindow?
    private var editors: [EditorController] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        setupStatusItem()
        registerHotKey()
        // При автозапуске (вход в систему) просто ждём хоткея, без выделения области.
        if !startedAtLogin { startCapture() }
    }

    private var startedAtLogin = false

    // Событие запуска доступно только здесь, до didFinishLaunching.
    func applicationWillFinishLaunching(_ notification: Notification) {
        startedAtLogin = launchedAsLoginItem()
    }

    private func launchedAsLoginItem() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if editors.isEmpty { startCapture() }
        return true
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let img = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Скриншот")
        img?.isTemplate = true
        statusItem.button?.image = img
        let menu = NSMenu()
        let shot = NSMenuItem(title: "Сделать скриншот", action: #selector(startCapture), keyEquivalent: "4")
        shot.keyEquivalentModifierMask = [.command, .shift]
        shot.target = self
        menu.addItem(shot)
        menu.addItem(.separator())
        let restart = NSMenuItem(title: "Перезапустить", action: #selector(relaunch), keyEquivalent: "")
        restart.target = self
        menu.addItem(restart)
        menu.addItem(NSMenuItem(title: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    private func setupMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        let shot = NSMenuItem(title: "Сделать скриншот", action: #selector(startCapture), keyEquivalent: "4")
        shot.keyEquivalentModifierMask = [.command, .shift]
        shot.target = self
        appMenu.addItem(shot)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "Файл")
        fileMenu.addItem(NSMenuItem(title: "Сохранить", action: #selector(EditorController.saveImage(_:)), keyEquivalent: "s"))
        fileMenu.addItem(NSMenuItem(title: "Закрыть", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Правка")
        editMenu.addItem(NSMenuItem(title: "Отменить", action: #selector(EditorController.undoAnnotation(_:)), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "Повторить", action: #selector(EditorController.redoAnnotation(_:)), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(NSMenuItem(title: "Обрезать", action: #selector(EditorController.cropImage(_:)), keyEquivalent: "k"))
        let recognize = NSMenuItem(title: "Распознать текст", action: #selector(EditorController.recognizeImageText(_:)), keyEquivalent: "t")
        recognize.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(recognize)
        editMenu.addItem(NSMenuItem(title: "Перевести текст", action: #selector(EditorController.translateImage(_:)), keyEquivalent: "t"))
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "Вырезать", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Копировать", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Вставить", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Выбрать все", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = editMenu
        main.addItem(editItem)

        NSApp.mainMenu = main
    }

    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { (NSApp.delegate as? AppDelegate)?.startCapture() }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x5348_4F54), id: 1) // 'SHOT'
        RegisterEventHotKey(UInt32(kVK_ANSI_4), UInt32(cmdKey | shiftKey), id, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    private var capturing = false

    @objc func startCapture() {
        guard overlay == nil, !capturing else { return }
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            showPermissionAlert(details: nil)
            return
        }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        else { return }
        capturing = true
        captureScreen(screen) { [weak self] shot, error in
            guard let self else { return }
            self.capturing = false
            if let shot { self.showOverlay(shot, screen: screen) } else { self.showPermissionAlert(details: error) }
        }
    }

    private func showPermissionAlert(details: String?) {
        let a = NSAlert()
        a.messageText = "Нет доступа к записи экрана"
        a.informativeText = """
        Откройте «Конфиденциальность и безопасность → Запись экрана», \
        удалите старую строку Screenshot кнопкой «−», добавьте /Applications/Screenshot.app \
        и включите её. Затем перезапустите программу.
        """ + (details.map { "\n\nОшибка: \($0)" } ?? "")
        a.addButton(withTitle: "Открыть настройки")
        a.addButton(withTitle: "Позже")
        a.layout()
        leaveDock()
        defer { returnToDock() }
        a.window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]   // сообщение — на том столе, где нажали хоткей
        a.window.center()
        a.window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Программа со значком в Dock не может показать окно поверх чужой полноэкранной программы и тянет на стол со своим окном,
    /// поэтому на время выделения она становится фоновой. Возвращает .regular показ редактора или отмена.
    private func leaveDock() { if NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) } }
    private func returnToDock() { if !editors.isEmpty { NSApp.setActivationPolicy(.regular) } }

    private func showOverlay(_ shot: CGImage, screen: NSScreen) {
        let wasActive = NSApp.isActive
        leaveDock()
        let size = screen.frame.size
        let pixelScale = CGFloat(shot.width) / size.width
        let w = OverlayWindow(screen: screen)
        let view = SelectionView(frame: NSRect(origin: .zero, size: size),
                                 image: NSImage(cgImage: shot, size: size), pixelScale: pixelScale)
        view.onFinish = { [weak self] rect in
            self?.overlay?.orderOut(nil)
            self?.overlay = nil
            guard let rect else {
                self?.returnToDock()
                if wasActive { NSApp.activate(ignoringOtherApps: true) }   // снимали из самого редактора — вернуться в него
                return
            }
            let px = CGRect(x: rect.minX * pixelScale, y: rect.minY * pixelScale,
                            width: rect.width * pixelScale, height: rect.height * pixelScale).integral
            if let cropped = shot.cropping(to: px) { self?.openEditor(cropped, scale: pixelScale, screen: screen) }
            else { self?.returnToDock() }
        }
        w.contentView = view
        overlay = w
        _ = allowBackgroundCursor
        w.orderFrontRegardless()
        w.makeKey()
        w.makeFirstResponder(view)
        NSCursor.crosshair.set()
    }

    @objc func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 0.7; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }

    private func openEditor(_ image: CGImage, scale: CGFloat, screen: NSScreen) {
        let ed = EditorController(cgImage: image, scale: scale, screen: screen)
        ed.onClose = { [weak self, weak ed] in
            guard let self else { return }
            self.editors.removeAll { $0 === ed }
            if self.editors.isEmpty { NSApp.setActivationPolicy(.accessory) }
        }
        editors.append(ed)
        ed.show()
        _ = warmUpRecognition
    }
}

// MARK: - Самопроверка отрисовки: Screenshot --selftest out.png

func selfTest(_ out: String) {
    let w = 800, h = 500
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let g = CGGradient(colorsSpace: nil, colors: [NSColor.systemTeal.cgColor, NSColor.systemIndigo.cgColor] as CFArray,
                       locations: nil)!
    ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: w, y: h), options: [])
    let c = CanvasView(cgImage: ctx.makeImage()!, scale: 2)
    let red = palette[0].color, blue = palette[4].color, yellow = palette[2].color
    var pts: [CGPoint] = []
    for i in 0..<60 { pts.append(CGPoint(x: 40 + Double(i) * 5, y: 80 + sin(Double(i) / 6) * 30)) }
    c.addForTest(Annotation(kind: .pen, color: red, width: 8, points: pts))
    c.addForTest(Annotation(kind: .marker, color: yellow, width: 36, points: [CGPoint(x: 40, y: 170), CGPoint(x: 360, y: 170)]))
    c.addForTest(Annotation(kind: .arrow, color: red, width: 8, points: [CGPoint(x: 420, y: 40), CGPoint(x: 600, y: 110)]))
    c.addForTest(Annotation(kind: .arrowDashed, color: blue, width: 8, points: [CGPoint(x: 420, y: 110), CGPoint(x: 600, y: 180)]))
    c.addForTest(Annotation(kind: .arrowTapered, color: red, width: 8, points: [CGPoint(x: 620, y: 40), CGPoint(x: 780, y: 200)]))
    c.addForTest(Annotation(kind: .line, color: blue, width: 4, points: [CGPoint(x: 420, y: 250), CGPoint(x: 760, y: 250)]))
    c.addForTest(Annotation(kind: .rect, color: red, width: 8, points: [CGPoint(x: 40, y: 230), CGPoint(x: 260, y: 330)]))
    c.addForTest(Annotation(kind: .ellipse, color: palette[3].color, width: 14, points: [CGPoint(x: 290, y: 230), CGPoint(x: 400, y: 330)]))
    c.addForTest(Annotation(kind: .text, color: red, points: [CGPoint(x: 40, y: 370)], text: "Тёмная подложка", fontSize: 40, textStyle: .dark))
    c.addForTest(Annotation(kind: .text, color: yellow, points: [CGPoint(x: 450, y: 300)], text: "Без фона\nвторая строка", fontSize: 28))
    c.addForTest(Annotation(kind: .text, color: palette[5].color, points: [CGPoint(x: 450, y: 420)], text: "Светлая подложка", fontSize: 28, textStyle: .light))
    guard let img = c.renderCGImage(),
          let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else { exit(1) }
    try? png.write(to: URL(fileURLWithPath: out))
}

/// Снимок окна редактора без захвата экрана: Screenshot --ui-snapshot out.png [light|dark]
func uiSnapshot(_ out: String, dark: Bool) {
    _ = NSApplication.shared
    NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let w = 1400, h = 800
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let g = CGGradient(colorsSpace: nil, colors: [NSColor.systemTeal.cgColor, NSColor.systemIndigo.cgColor] as CFArray,
                       locations: nil)!
    ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: w, y: h), options: [])
    let demo = ProcessInfo.processInfo.environment["DEMO"]
    if demo == "blur" {
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        for (i, s) in ["Почта: name@example.com", "Телефон: +7 000 000-00-00", "Адрес: улица Примерная, 1"].enumerated() {
            (s as NSString).draw(at: NSPoint(x: 700, y: 640 - i * 60), withAttributes: [.font: NSFont.systemFont(ofSize: 32), .foregroundColor: NSColor.white])
        }
    }
    let ed = EditorController(cgImage: ctx.makeImage()!, scale: 2, screen: NSScreen.main!)
    let view = ed.window.contentView!
    ed.window.appearance = NSApp.appearance
    view.layoutSubtreeIfNeeded()
    if demo != nil {
        let c = ed.canvas
        c.addForTest(Annotation(kind: .rect, color: palette[0].color, width: 8, points: [CGPoint(x: 150, y: 150), CGPoint(x: 600, y: 420)]))
        c.addForTest(Annotation(kind: .text, color: palette[0].color, points: [CGPoint(x: 160, y: 470)], text: "Двойной клик — правка",
                                fontSize: 40, textStyle: .light))
        c.addForTest(Annotation(kind: .arrowTapered, color: palette[0].color, width: 8,
                                points: [CGPoint(x: 1100, y: 650), CGPoint(x: 700, y: 330)]))
        c.selectForTest(1)
        if demo == "blur" {
            c.addForTest(Annotation(kind: .blur, color: .clear, width: c.strokeWidth(for: Tool.blur), points: [CGPoint(x: 560, y: 110), CGPoint(x: 1140, y: 225)]))
        }
        if demo == "crop" { c.beginCrop(); c.cropForTest(CGRect(x: 120, y: 110, width: 900, height: 480)) }
    }
    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: rep)
    // Подложить фон окна: cacheDisplay рисует только сами виды
    let out2 = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    out2.size = rep.size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out2)
    ed.window.effectiveAppearance.performAsCurrentDrawingAppearance {
        NSColor.windowBackgroundColor.setFill()
        NSRect(origin: .zero, size: rep.size).fill()
    }
    rep.draw(in: NSRect(origin: .zero, size: rep.size), from: .zero, operation: .sourceOver, fraction: 1,
             respectFlipped: false, hints: nil)
    NSGraphicsContext.restoreGraphicsState()
    try? out2.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
}

/// Проверка выделения/перемещения/ручек/правки текста настоящими событиями мыши: Screenshot --logictest
func logicTest() {
    _ = NSApplication.shared
    let ctx = CGContext(data: nil, width: 800, height: 500, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 500))
    let ed = EditorController(cgImage: ctx.makeImage()!, scale: 2, screen: NSScreen.main!)
    ed.window.contentView!.layoutSubtreeIfNeeded()
    let c = ed.canvas
    var failures = 0
    func check(_ ok: Bool, _ name: String) { print((ok ? "OK   " : "FAIL ") + name); if !ok { failures += 1 } }
    func ev(_ type: NSEvent.EventType, _ p: CGPoint, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: c.convert(c.toView(p), to: nil), modifierFlags: flags, timestamp: 0,
                           windowNumber: ed.window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }
    func drag(_ a: CGPoint, _ b: CGPoint, clicks: Int = 1) {
        c.mouseDown(with: ev(.leftMouseDown, a, clicks: clicks))
        c.mouseDragged(with: ev(.leftMouseDragged, CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)))
        c.mouseDragged(with: ev(.leftMouseDragged, b))
        c.mouseUp(with: ev(.leftMouseUp, b))
    }
    let red = palette[0].color, blue = palette[4].color

    // Стрелка: выделить кликом и перетащить
    c.addForTest(Annotation(kind: .arrow, color: red, width: 8, points: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100)]))
    c.selectForTest(nil)
    drag(CGPoint(x: 200, y: 101), CGPoint(x: 200, y: 151))
    check(c.selectedForTest == 0, "клик по стрелке выделяет её")
    check(c.annotations[0].points == [CGPoint(x: 100, y: 150), CGPoint(x: 300, y: 150)], "стрелка перемещается целиком")

    // Ручка конца стрелки
    drag(CGPoint(x: 300, y: 150), CGPoint(x: 320, y: 250))
    check(c.annotations[0].points[1] == CGPoint(x: 320, y: 250) && c.annotations[0].points[0] == CGPoint(x: 100, y: 150),
          "ручка двигает только конец стрелки")

    // Отмена: сначала ручка, потом перемещение
    c.undo(); check(c.annotations[0].points[1] == CGPoint(x: 300, y: 150), "отмена правки ручкой")
    c.undo(); check(c.annotations[0].points[0] == CGPoint(x: 100, y: 100), "отмена перемещения")
    c.redo(); check(c.annotations[0].points[0] == CGPoint(x: 100, y: 150), "повтор перемещения")

    // Цвет и размер применяются к выделенному
    c.selectForTest(0)
    c.color = blue; check(c.annotations[0].color == blue, "смена цвета у выделенной стрелки")
    c.sizeValue = 7; check(c.annotations[0].width == 14, "ползунок меняет толщину выделенной стрелки")

    // Прямоугольник: угловая ручка
    c.addForTest(Annotation(kind: .rect, color: red, width: 8, points: [CGPoint(x: 400, y: 300), CGPoint(x: 600, y: 400)]))
    drag(CGPoint(x: 600, y: 400), CGPoint(x: 650, y: 450))
    check(c.annotations[1].rect == CGRect(x: 400, y: 300, width: 250, height: 150), "угол прямоугольника тянется")
    drag(CGPoint(x: 400, y: 300), CGPoint(x: 700, y: 480))
    check(c.annotations[1].rect == CGRect(x: 650, y: 450, width: 50, height: 30), "ручка через противоположный угол")

    // Клик по пустому месту снимает выделение и рисует новое
    c.tool = .line
    drag(CGPoint(x: 50, y: 450), CGPoint(x: 200, y: 450))
    check(c.annotations.count == 3 && c.annotations[2].kind == .line && c.selectedForTest == 2, "новый элемент рисуется и выделяется")

    // Текст: двойной клик — правка
    c.addForTest(Annotation(kind: .text, color: red, points: [CGPoint(x: 100, y: 250)], text: "Привет", fontSize: 40, textStyle: .dark))
    c.selectForTest(nil)
    c.mouseDown(with: ev(.leftMouseDown, CGPoint(x: 120, y: 270)))
    c.mouseUp(with: ev(.leftMouseUp, CGPoint(x: 120, y: 270)))
    c.mouseDown(with: ev(.leftMouseDown, CGPoint(x: 120, y: 270), clicks: 2))
    let tv = c.subviews.compactMap { $0 as? NSTextView }.first
    check(c.isEditingText && tv?.string == "Привет", "двойной клик открывает текст для правки")
    tv?.string = "Привет, мир"
    c.commitText()
    check(c.annotations.count == 4 && c.annotations[3].text == "Привет, мир", "правка текста сохраняется на месте")
    drag(CGPoint(x: 120, y: 270), CGPoint(x: 170, y: 290))
    check(c.annotations[3].points[0] == CGPoint(x: 150, y: 270), "текст перетаскивается")
    c.undo(); check(c.annotations[3].points[0] == CGPoint(x: 100, y: 250), "отмена перемещения текста")
    c.undo(); check(c.annotations[3].text == "Привет", "отмена правки текста")

    // Клик по иконке вида текста меняет подложку выделенного текста
    c.selectForTest(3)
    c.tool = .text; check(c.annotations[3].textStyle == .plain, "иконка «текст» убирает подложку у выделенного текста")
    c.tool = .textLight; check(c.annotations[3].textStyle == .light, "иконка светлой подложки")
    c.tool = .textDark; check(c.annotations[3].textStyle == .dark, "иконка тёмной подложки")
    c.undo(); c.undo(); c.undo()
    check(c.annotations[3].textStyle == .dark && c.annotations[3].text == "Привет", "смена подложки отменяется")
    c.selectForTest(0); c.tool = .textLight
    check(c.annotations[0].kind == .arrow, "у стрелки иконка текста ничего не меняет")

    // Масштаб текста за угол (противоположный угол на месте)
    c.selectForTest(3)
    let f0 = c.annotations[3].textFrame
    drag(CGPoint(x: f0.maxX, y: f0.maxY), CGPoint(x: f0.minX + f0.width * 2, y: f0.minY + f0.height * 2))
    let f1 = c.annotations[3].textFrame
    check(abs(c.annotations[3].fontSize - 80) < 1 && abs(f1.minX - f0.minX) < 0.5 && abs(f1.minY - f0.minY) < 0.5,
          "угол рамки текста увеличивает шрифт вдвое, левый верх на месте")
    drag(CGPoint(x: f1.minX, y: f1.minY), CGPoint(x: f1.minX + f1.width / 2, y: f1.minY + f1.height / 2))
    let f2 = c.annotations[3].textFrame
    check(abs(c.annotations[3].fontSize - 40) < 1 && abs(f2.maxX - f1.maxX) < 0.5 && abs(f2.maxY - f1.maxY) < 0.5,
          "левый верхний угол уменьшает текст, правый нижний на месте")
    c.sizeValue = 5; check(abs(c.annotations[3].fontSize - Sizes.font(5) * 2) < 0.01, "ползунок меняет размер выделенного текста")
    c.undo(); c.undo(); c.undo()
    print("     после трёх отмен: элементов \(c.annotations.count), текст «\(c.annotations.last?.text ?? "")»")

    // Гармония: новые элементы по очереди получают цвета палитры
    c.color = ColorModel.color(hue: 0.33, brightness: 0.7)
    let pal = c.harmony
    c.tool = .line
    c.selectForTest(nil)
    drag(CGPoint(x: 20, y: 20), CGPoint(x: 60, y: 20))
    drag(CGPoint(x: 20, y: 40), CGPoint(x: 60, y: 40))
    let n = c.annotations.count
    check(c.annotations[n - 2].color == pal[0] && c.annotations[n - 1].color == pal[1] && pal[0] != pal[1],
          "новые элементы получают цвета гармоничной палитры по очереди")
    c.pickHarmony(3); check(c.annotations[n - 1].color == pal[3], "клик по цвету палитры перекрашивает выделенный элемент")
    c.undo(); c.undo(); c.undo()

    // Удаление клавишей Delete
    c.selectForTest(3)
    let del = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: ed.window.windowNumber,
                               context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false,
                               keyCode: UInt16(kVK_Delete))!
    c.keyDown(with: del)
    check(c.annotations.count == 3, "Delete удаляет выделенный элемент")
    c.undo(); check(c.annotations.count == 4, "отмена удаления (элементов: \(c.annotations.count))")

    // Рисунок кистью: углы рамки растягивают штрих, противоположный угол на месте
    let n0 = c.annotations.count
    c.addForTest(Annotation(kind: .pen, color: red, width: 4,
                            points: [CGPoint(x: 600, y: 500), CGPoint(x: 650, y: 560), CGPoint(x: 700, y: 520)]))
    c.selectForTest(n0)
    check(c.annotations[n0].handles.count == 4, "у рисунка есть 4 угловые ручки")
    drag(CGPoint(x: 700, y: 560), CGPoint(x: 800, y: 620))   // правый нижний угол: ×2 по X, ×2 по Y
    let sb = c.annotations[n0].strokeBox
    check(sb == CGRect(x: 600, y: 500, width: 200, height: 120) && c.annotations[n0].points[1] == CGPoint(x: 700, y: 620),
          "угол растягивает рисунок (\(sb))")
    check(c.annotations[n0].width == 4, "толщина штриха при растягивании не меняется")
    c.undo(); check(c.annotations[n0].strokeBox == CGRect(x: 600, y: 500, width: 100, height: 60), "отмена растягивания рисунка")
    c.selectForTest(n0)
    c.mouseDown(with: ev(.leftMouseDown, CGPoint(x: 600, y: 500)))
    c.mouseDragged(with: ev(.leftMouseDragged, CGPoint(x: 400, y: 480), flags: .shift))
    c.mouseUp(with: ev(.leftMouseUp, CGPoint(x: 400, y: 480), flags: .shift))
    let sb2 = c.annotations[n0].strokeBox
    check(abs(sb2.width / sb2.height - 100.0 / 60.0) < 0.01 && sb2.maxX == 700 && sb2.maxY == 560,
          "Shift сохраняет пропорции рисунка (\(sb2))")
    c.undo()
    c.addForTest(Annotation(kind: .marker, color: red, width: 20, points: [CGPoint(x: 100, y: 700), CGPoint(x: 300, y: 700)]))
    let m = c.annotations.count - 1
    c.selectForTest(m)
    drag(CGPoint(x: 300, y: 700), CGPoint(x: 400, y: 700))
    check(c.annotations[m].points == [CGPoint(x: 100, y: 700), CGPoint(x: 400, y: 700)], "прямой штрих маркера растягивается")
    c.undo(); c.undo()

    // Итоговый файл не содержит рамок выделения: рендер с выделением и без совпадает
    c.selectForTest(0)
    let withSel = c.renderCGImage()!.dataProvider!.data! as Data
    c.selectForTest(nil)
    let noSel = c.renderCGImage()!.dataProvider!.data! as Data
    check(withSel == noSel, "рамка выделения не попадает в сохранённую картинку")

    // Обрезка: снимок 800×500 с красным квадратом (300…400, 200…300)
    ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 300, y: 200, width: 100, height: 100))
    let ce = EditorController(cgImage: ctx.makeImage()!, scale: 2, screen: NSScreen.main!)
    ce.window.contentView!.layoutSubtreeIfNeeded()
    let k = ce.canvas
    func cev(_ type: NSEvent.EventType, _ p: CGPoint, _ clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: k.convert(k.toView(p), to: nil), modifierFlags: [], timestamp: 0,
                           windowNumber: ce.window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }
    func cdrag(_ a: CGPoint, _ b: CGPoint) {
        let events = [cev(.leftMouseDown, a), cev(.leftMouseDragged, CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)),
                      cev(.leftMouseDragged, b), cev(.leftMouseUp, b)]
        k.mouseDown(with: events[0]); k.mouseDragged(with: events[1]); k.mouseDragged(with: events[2]); k.mouseUp(with: events[3])
    }
    func key(_ code: Int) {
        k.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: ce.window.windowNumber,
                                         context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!)
    }
    func near(_ r: CGRect?, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Bool {
        guard let r else { return false }
        return abs(r.minX - x) <= 1 && abs(r.minY - y) <= 1 && abs(r.width - w) <= 1 && abs(r.height - h) <= 1
    }
    k.addForTest(Annotation(kind: .line, color: blue, width: 4, points: [CGPoint(x: 300, y: 250), CGPoint(x: 500, y: 250)]))
    k.addForTest(Annotation(kind: .rect, color: blue, width: 4, points: [CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 60)]))
    ce.cropImage(nil)
    check(k.isCropping && k.cropRect == CGRect(x: 0, y: 0, width: 800, height: 500) && k.selectedForTest == nil, "обрезка начинается с рамки во весь снимок")
    cdrag(CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 80))
    check(near(k.cropRect, 100, 80, 700, 420), "угол рамки тянется")
    cdrag(CGPoint(x: 800, y: 300), CGPoint(x: 600, y: 330))
    check(near(k.cropRect, 100, 80, 500, 420), "край рамки двигается только по своей оси")
    cdrag(CGPoint(x: 350, y: 300), CGPoint(x: 1350, y: 280))
    check(near(k.cropRect, 300, 60, 500, 420), "рамка перетаскивается и не выходит за снимок")
    cdrag(CGPoint(x: 300, y: 270), CGPoint(x: 5000, y: 270))
    check(near(k.cropRect, 784, 60, 16, 420), "рамку нельзя схлопнуть или вывернуть")
    cdrag(CGPoint(x: 200, y: 150), CGPoint(x: 600, y: 350))
    check(near(k.cropRect, 200, 150, 400, 200), "за рамкой рисуется новая рамка")
    cdrag(CGPoint(x: 50, y: 50), CGPoint(x: 51, y: 51))
    check(near(k.cropRect, 200, 150, 400, 200), "случайный щелчок рамку не сбивает")
    key(kVK_Escape)
    check(!k.isCropping && k.cgImage.width == 800 && k.annotations.count == 2 && ce.window.title.hasSuffix("800×500"), "Esc отменяет обрезку")
    ce.cropImage(nil); k.cropForTest(CGRect(x: 200, y: 150, width: 400, height: 200)); key(kVK_Return)
    check(!k.isCropping && k.pixelSize == CGSize(width: 400, height: 200) && ce.window.title.hasSuffix("400×200"), "Enter обрезает снимок")
    check(k.annotations.count == 1 && k.annotations[0].points == [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100)],
          "элементы остаются на своих местах, оставшиеся за рамкой убираются")
    func isRed(_ x: Int, _ y: Int) -> Bool {
        guard let cg = k.renderCGImage(), let px = NSBitmapImageRep(cgImage: cg).colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
        return px.redComponent > 0.9 && px.greenComponent < 0.3
    }
    check(isRed(110, 60) && isRed(190, 140) && !isRed(90, 60) && !isRed(210, 140), "в файл попадает нужный кусок снимка")
    k.undo()
    check(k.pixelSize == CGSize(width: 800, height: 500) && k.annotations.count == 2 && k.annotations[0].points[0] == CGPoint(x: 300, y: 250),
          "обрезка отменяется одним шагом вместе с элементами")
    k.redo()
    check(k.pixelSize == CGSize(width: 400, height: 200) && k.annotations.count == 1, "обрезка повторяется")
    k.undo(); ce.cropImage(nil); k.undo()
    check(!k.isCropping && k.annotations.count == 2, "⌘Z при открытой рамке только закрывает её")
    ce.cropImage(nil); ce.cropImage(nil); k.undo()
    check(k.annotations.count == 1, "рамка во весь снимок не добавляет шаг отмены")
    ce.cropImage(nil); k.cropForTest(CGRect(x: 0, y: 0, width: 300, height: 100))
    check(k.renderCGImage()?.width == 300, "копирование и сохранение применяют рамку")
    ce.cropImage(nil); k.cropForTest(CGRect(x: 0, y: 0, width: 200, height: 100)); k.tool = .arrow
    check(!k.isCropping && k.pixelSize.width == 200, "выбор инструмента применяет рамку")

    // Размытие: белый снимок 800×500, чёрная правая половина
    ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 500))
    ctx.setFillColor(.black); ctx.fill(CGRect(x: 400, y: 0, width: 400, height: 500))
    let be = EditorController(cgImage: ctx.makeImage()!, scale: 2, screen: NSScreen.main!)
    be.window.contentView!.layoutSubtreeIfNeeded()
    let b = be.canvas
    func bdrag(_ a: CGPoint, _ z: CGPoint) {
        func e(_ t: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: t, location: b.convert(b.toView(p), to: nil), modifierFlags: [], timestamp: 0, windowNumber: be.window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        b.mouseDown(with: e(.leftMouseDown, a)); b.mouseDragged(with: e(.leftMouseDragged, z)); b.mouseUp(with: e(.leftMouseUp, z))
    }
    func gray(_ x: Int, _ y: Int) -> CGFloat {
        b.renderCGImage().flatMap { NSBitmapImageRep(cgImage: $0).colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.greenComponent } ?? -1
    }
    b.tool = .blur
    bdrag(CGPoint(x: 300, y: 100), CGPoint(x: 500, y: 300))
    check(b.annotations.count == 1 && b.annotations[0].kind == .blur && b.selectedForTest == 0 && b.harmonyIndex == 0, "размытие рисуется рамкой и не тратит цвет палитры")
    check(gray(395, 200) < 0.95 && gray(405, 200) > 0.05, "граница под рамкой размывается")
    check(gray(395, 50) > 0.99 && gray(405, 50) < 0.01 && gray(395, 305) > 0.99, "за рамкой снимок не меняется")
    let weak = gray(370, 200)
    be.sliderChanged(NSSlider(value: 16, minValue: 1, maxValue: 16, target: nil, action: nil))
    check(b.annotations[0].width == 64 && gray(370, 200) < weak - 0.05, "ползунок усиливает размытие")
    b.undo(); check(b.annotations[0].width == 16 && abs(gray(370, 200) - weak) < 0.01, "сила размытия отменяется")
    let depth = b.annotations
    b.selectForTest(0); b.color = blue; b.pickHarmony(1)
    check(b.annotations == depth, "цвет к размытию не применяется")
    b.selectForTest(nil); bdrag(CGPoint(x: 400, y: 200), CGPoint(x: 400, y: 260))
    check(b.annotations.count == 1 && b.annotations[0].rect == CGRect(x: 300, y: 160, width: 200, height: 200), "размытие перетаскивается за любое место")
    check(gray(395, 120) > 0.99 && gray(395, 350) < 0.95, "размывается то, что под рамкой теперь")
    b.undo()
    b.tool = .line; bdrag(CGPoint(x: 320, y: 200), CGPoint(x: 360, y: 200))
    check(b.annotations.count == 2 && b.annotations[1].kind == .line && gray(340, 200) < 0.9, "поверх размытия можно рисовать")
    bdrag(CGPoint(x: 350, y: 250), CGPoint(x: 350, y: 250))
    check(b.selectedForTest == 0 && b.annotations.count == 2, "щелчок внутри размытия выделяет его")
    b.undo(); b.undo()
    // Элемент под размытием тоже должен стать нечитаемым: чёрный текст на белом
    b.addForTest(Annotation(kind: .text, color: .black, points: [CGPoint(x: 60, y: 180)], text: "пароль", fontSize: 40))
    func contrast() -> CGFloat {
        guard let cg = b.renderCGImage() else { return 0 }
        let rep = NSBitmapImageRep(cgImage: cg)
        let row = (60..<220).map { rep.colorAt(x: $0, y: 208)?.usingColorSpace(.sRGB)?.greenComponent ?? 0 }
        return zip(row, row.dropFirst()).map { abs($0 - $1) }.max()!
    }
    let sharp = contrast()
    b.addForTest(Annotation(kind: .blur, color: .clear, width: 16, points: [CGPoint(x: 40, y: 160), CGPoint(x: 260, y: 250)]))
    check(sharp > 0.3 && contrast() < 0.05, "размытие закрывает и текст, добавленный раньше него (\(sharp) → \(contrast()))")
    check(b.blurAreas == [CGRect(x: 40, y: 160, width: 220, height: 90)], "размытые области известны распознаванию")
    b.beginCrop(); b.cropForTest(CGRect(x: 20, y: 100, width: 600, height: 300)); b.applyCrop()
    check(b.annotations.last?.rect == CGRect(x: 20, y: 60, width: 220, height: 90), "обрезка сдвигает размытие вместе со снимком")

    // Выделение области не должно активировать программу и должно показываться на любом рабочем столе
    let o = OverlayWindow(screen: NSScreen.main!)
    check(o.styleMask.contains(.nonactivatingPanel) && o.canBecomeKey && !o.hidesOnDeactivate, "выделение не активирует программу")
    check(o.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]), "выделение видно на всех рабочих столах")

    print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
    exit(failures == 0 ? 0 : 1)
}

let args = CommandLine.arguments
if args.count > 2, args[1] == "--translatetest" { translateTest(args[2]) }
if args.count > 1, args[1] == "--logictest" { logicTest() }
if args.count > 2, args[1] == "--ui-snapshot" {
    uiSnapshot(args[2], dark: args.count > 3 && args[3] == "dark")
    exit(0)
}
if args.count > 2, args[1] == "--selftest" {
    selfTest(args[2])
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
