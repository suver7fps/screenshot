// Перевод текста на снимке встроенными средствами macOS: распознавание — Vision, перевод — Translation.
// Снимок не покидает компьютер; языковые пакеты macOS загружает сама, спросив разрешения.

import Cocoa
import NaturalLanguage
import SwiftUI
import Translation
import Vision

// MARK: - Распознанный абзац

struct TextBlock {
    var text: String
    var rect: CGRect            // пиксели снимка, начало координат слева сверху
    var lineHeight: CGFloat
    var lines = 1
    /// Строки абзаца как на снимке и их общая ширина (nil — строка одна).
    var original: String?
    var textWidth: CGFloat?
}

enum TranslateError: LocalizedError {
    case needsNewerSystem, unsupported(String)
    var errorDescription: String? {
        switch self {
        case .needsNewerSystem: return "Перевод доступен в macOS 15 и новее."
        case .unsupported(let l): return "macOS не умеет переводить с английского на этот язык: \(l)."
        }
    }
}

enum TextLayout {
    /// Соседние строки одного абзаца склеиваются: так перевод связнее. Пункты меню и подписи остаются отдельными.
    static func paragraphs(_ lines: [TextBlock]) -> [TextBlock] {
        var out: [(block: TextBlock, last: CGRect)] = []
        for l in lines.sorted(by: { $0.rect.minY < $1.rect.minY }) {
            let i = out.lastIndex { b in
                let h = b.block.lineHeight, gap = l.rect.minY - b.last.maxY
                return l.lineHeight / h > 0.75 && l.lineHeight / h < 1.33
                    && gap > -0.5 * h && gap < 0.6 * h
                    && abs(l.rect.minX - b.block.rect.minX) < h
                    && b.last.width > 0.75 * max(b.block.rect.width, l.rect.width)   // строка дошла до края — значит, перенос
                    && !(l.text.first?.isLowercase != true && words(l.text) <= 3 && words(b.block.text) <= 3)   // пункты списка, ячейки таблицы
            }
            if let i {
                out[i].block.original = (out[i].block.original ?? out[i].block.text) + "\n" + l.text
                out[i].block.textWidth = (out[i].block.textWidth ?? out[i].last.width) + l.rect.width
                out[i].block.text = join(out[i].block.text, l.text)
                out[i].block.rect = out[i].block.rect.union(l.rect)
                out[i].block.lines += 1
                out[i].last = l.rect
            } else { out.append((l, l.rect)) }
        }
        return out.map(\.block)
    }

    private static func words(_ s: String) -> Int { s.split(separator: " ").count }

    /// Перенос по дефису: «кто-» + «нибудь» → «кто-нибудь».
    private static func join(_ a: String, _ b: String) -> String {
        a.hasSuffix("-") && a.dropLast().last?.isLetter == true && b.first?.isLowercase == true ? a + b : a + " " + b
    }

    /// Строки, которые пользователь размыл, в работу не берём: иначе скрытый текст вылез бы из-под размытия.
    static func visible(_ lines: [TextBlock], hidden: [CGRect]) -> [TextBlock] {
        lines.filter { l in !hidden.contains { $0.intersects(l.rect.insetBy(dx: 0, dy: l.lineHeight * 0.15)) } }
    }

    /// Абзацы, где есть хотя бы одно русское слово; английские подписи и голые цифры остаются как на снимке.
    static func russian(_ lines: [TextBlock]) -> [TextBlock] {
        paragraphs(lines).filter { $0.text.range(of: "[А-Яа-яЁё]{2,}", options: .regularExpression) != nil }.map {
            func fix(_ s: String) -> String { s.replacingOccurrences(of: "Nº", with: "№").replacingOccurrences(of: "N°", with: "№") }
            var b = $0
            b.text = fix(b.text)
            b.original = b.original.map(fix)
            return b
        }
    }

    static func size(_ s: String, _ font: CGFloat) -> CGSize {
        NSAttributedString(string: s, attributes: Annotation.textAttributes(color: .black, fontSize: font))
            .boundingRect(with: CGSize(width: 1e6, height: 1e6), options: [.usesLineFragmentOrigin, .usesFontLeading]).size
    }

    static func wrap(_ s: String, font: CGFloat, width: CGFloat) -> String {
        var lines: [String] = [], cur = ""
        for w in s.split(whereSeparator: \.isWhitespace) {
            let next = cur.isEmpty ? String(w) : cur + " " + w
            if !cur.isEmpty, size(next, font).width > width { lines.append(cur); cur = String(w) } else { cur = next }
        }
        return (lines + [cur]).joined(separator: "\n")
    }

    /// Элемент с переводом: занимает место исходного абзаца, шрифт уменьшается, пока текст не поместится.
    /// room — сколько пустого фона справа: туда одиночная подпись может вырасти, не мельчая.
    static func annotation(for b: TextBlock, text: String, colors: (bg: NSColor, fg: NSColor),
                           room: CGFloat = 0, imageWidth: CGFloat) -> Annotation {
        let m = (b.lineHeight * 0.12).rounded(.up)
        let r = b.rect.insetBy(dx: -m, dy: -m)
        let top = b.lineHeight * 0.82, minFont = top * 0.6
        let maxWidth = r.width + (b.lines == 1 ? min(room, r.width * 0.8) : 0)
        var font = top, wrapped = text
        while true {
            let pad = Annotation.pad(font, style: .plain, cover: colors.bg)
            // одиночную подпись не переносим, а при нехватке места даём ей вырасти вправо
            wrapped = b.lines == 1 ? text : wrap(text, font: font, width: r.width - 2 * pad)
            let s = size(wrapped, font)
            if (s.width + 2 * pad <= maxWidth + 1 && s.height + 2 * pad <= r.height * 1.12) || font <= minFont { break }
            font = max(minFont, font * 0.95)
        }
        var a = Annotation(kind: .text, color: colors.fg, points: [r.origin], text: wrapped, fontSize: font,
                           cover: colors.bg, coverSize: r.size)
        let over = a.textFrame.maxX - imageWidth
        if over > 0 { a.points[0].x = max(0, r.minX - over) }
        return a
    }

    /// Элемент с самим текстом снимка: строки разбиты так же, а шрифт такой, чтобы их ширина совпала с исходной.
    static func original(for b: TextBlock, colors: (bg: NSColor, fg: NSColor), imageWidth: CGFloat) -> Annotation {
        let text = b.original ?? b.text
        let at100 = text.components(separatedBy: "\n").reduce(0) { $0 + size($1, 100).width }
        let font = min(max(100 * (b.textWidth ?? b.rect.width) / max(at100, 1), b.lineHeight * 0.5), b.lineHeight * 1.2)
        let m = (b.lineHeight * 0.12).rounded(.up), r = b.rect.insetBy(dx: -m, dy: -m)
        var a = Annotation(kind: .text, color: colors.fg, points: [r.origin], text: text, fontSize: font,
                           cover: colors.bg, coverSize: r.size, coverSource: .original)
        let f = a.textFrame
        a.points[0] = CGPoint(x: max(0, min(r.minX, imageWidth - f.width)), y: r.minY - (f.height - r.height) / 2)
        return a
    }
}

// MARK: - Выбор языков

enum LanguageChoice {
    static func code(_ s: String) -> String { String(s.prefix { $0 != "-" && $0 != "_" }) }

    /// Похоже ли на английский. Порог низкий: в подписях интерфейса много имён и терминов, и распознаватель в них сомневается.
    static func isEnglish(_ s: String) -> Bool {
        let r = NLLanguageRecognizer()
        r.processString(s)
        return r.dominantLanguage == .english || (r.languageHypotheses(withMaximum: 5)[.english] ?? 0) >= 0.2
    }

    /// Переводится только английский текст — на язык системы (на английской системе — на русский).
    /// Абзацы на других языках не трогаем; nil — английского текста нет.
    static func plan(_ blocks: [TextBlock], home: String) -> (source: String, target: String, blocks: [TextBlock])? {
        let latin = blocks.filter { b in
            let letters = b.text.unicodeScalars.filter { $0.properties.isAlphabetic }
            return letters.filter { $0.value < 0x250 }.count * 2 > letters.count
        }
        // Язык коротких подписей определяется ненадёжно — о них судим по длинным абзацам, а если их нет — по всем подписям вместе
        let long = latin.filter { $0.text.count >= 20 }, longEnglish = long.filter { isEnglish($0.text) }
        let whole = latin.map(\.text).joined(separator: "\n")
        let shortEnglish = long.isEmpty ? whole.count < 20 || isEnglish(whole) : !longEnglish.isEmpty
        let english = latin.filter { $0.text.count < 20 ? shortEnglish : isEnglish($0.text) }
        return english.isEmpty ? nil : ("en", code(home) == "en" ? "ru" : home, english)
    }
}

// MARK: - Цвета фона и текста под абзацем

final class PixelSampler {
    private let w: Int, h: Int
    private var px: [UInt8]

    init?(_ img: CGImage) {
        w = img.width; h = img.height
        px = [UInt8](repeating: 0, count: w * h * 4)
        let (w, h) = (self.w, self.h)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let c = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        if !ok { return nil }
    }

    /// Ширина однотонной полосы цвета bg справа от рамки (до картинки, соседнего текста или края кнопки).
    func freeSpace(rightOf rect: CGRect, bg: NSColor) -> CGFloat {
        let b = [bg.redComponent, bg.greenComponent, bg.blueComponent].map { Int(($0 * 255).rounded()) }
        let start = Int(rect.maxX.rounded(.up)) + 3, y0 = max(0, Int(rect.minY)), y1 = min(h - 1, Int(rect.maxY))
        guard start < w, y0 <= y1 else { return 0 }
        var x = start
        scan: while x < w {
            for y in y0...y1 {
                let i = (y * w + x) * 4
                if (0..<3).contains(where: { abs(Int(px[i + $0]) - b[$0]) > 16 }) { break scan }
            }
            x += 1
        }
        return max(0, CGFloat(x - start) - rect.height * 0.4)
    }

    /// Фон — медиана по краю рамки, текст — самые непохожие на фон пиксели внутри.
    func colors(_ rect: CGRect) -> (bg: NSColor, fg: NSColor) {
        let r = rect.insetBy(dx: -2, dy: -2).integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard r.width >= 2, r.height >= 2 else { return (.white, .black) }
        let x0 = Int(r.minX), x1 = Int(r.maxX) - 1, y0 = Int(r.minY), y1 = Int(r.maxY) - 1
        func at(_ x: Int, _ y: Int) -> [Int] { let i = (y * w + x) * 4; return [Int(px[i]), Int(px[i + 1]), Int(px[i + 2])] }
        var edge: [[Int]] = []
        for x in x0...x1 { edge.append(at(x, y0)); edge.append(at(x, y1)) }
        for y in y0...y1 { edge.append(at(x0, y)); edge.append(at(x1, y)) }
        let bg = (0..<3).map { c in edge.map { $0[c] }.sorted()[edge.count / 2] }
        let step = max(1, Int((r.width * r.height / 20000).squareRoot()))
        var inner: [(d: Int, c: [Int])] = []
        for y in stride(from: y0, through: y1, by: step) {
            for x in stride(from: x0, through: x1, by: step) {
                let c = at(x, y)
                inner.append((abs(c[0] - bg[0]) + abs(c[1] - bg[1]) + abs(c[2] - bg[2]), c))
            }
        }
        inner.sort { $0.d > $1.d }
        let top = inner.prefix(max(1, inner.count / 25))
        let fg = (0..<3).map { c in top.reduce(0) { $0 + $1.c[c] } / top.count }
        func color(_ v: [Int]) -> NSColor {
            NSColor(srgbRed: CGFloat(v[0]) / 255, green: CGFloat(v[1]) / 255, blue: CGFloat(v[2]) / 255, alpha: 1)
        }
        let contrast = zip(fg, bg).reduce(0) { $0 + abs($1.0 - $1.1) }
        return (color(bg), contrast < 120 ? contrastColor(for: color(bg)) : color(fg))
    }
}

// MARK: - Распознавание

/// Русский — основной язык, английский нужен для названий и терминов внутри русского текста.
let russianText = ["ru-RU", "en-US"]

/// languages: nil — язык определяется сам.
func recognizeText(_ image: CGImage, languages: [String]? = nil) throws -> [TextBlock] {
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.usesLanguageCorrection = true
    req.automaticallyDetectsLanguage = languages == nil
    if let languages { req.recognitionLanguages = languages }
    try VNImageRequestHandler(cgImage: image).perform([req])
    let w = CGFloat(image.width), h = CGFloat(image.height)
    return (req.results ?? []).compactMap { o in
        guard let c = o.topCandidates(1).first, c.confidence >= 0.3 else { return nil }
        let b = o.boundingBox
        let r = CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h)
        return TextBlock(text: c.string, rect: r, lineHeight: r.height)
    }
}

/// После установки или обновления macOS около минуты готовит модель распознавания под нейропроцессор.
/// Запускаем это заранее, при открытии первого редактора, чтобы «Перевести» и «Текст» срабатывали быстро.
let warmUpRecognition: Void = {
    DispatchQueue.global(qos: .utility).async {
        let c = CGContext(data: nil, width: 300, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 300, height: 80))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        ("Hello, привет" as NSString).draw(at: NSPoint(x: 20, y: 20), withAttributes: [.font: NSFont.systemFont(ofSize: 32)])
        if let img = c.makeImage() { _ = try? recognizeText(img); _ = try? recognizeText(img, languages: russianText) }
    }
}()

// MARK: - Перевод

final class ImageTranslator {
    typealias Done = (Result<[Annotation], Error>) -> Void
    private let image: CGImage
    private let hidden: () -> [CGRect]
    private var host: NSView?
    private var done: Done?
    private(set) var isRecognizing = true

    /// hidden — размытые области; спрашиваем после распознавания, ведь размыть могли, пока оно шло.
    init(image: CGImage, hidden: @escaping () -> [CGRect]) { self.image = image; self.hidden = hidden }

    /// Редактируемые элементы на месте абзацев: переводы texts, а без них (кнопка «Текст») — сам распознанный текст.
    static func build(_ blocks: [TextBlock], _ texts: [String]? = nil, image: CGImage) -> [Annotation] {
        let px = PixelSampler(image), width = CGFloat(image.width)
        return blocks.enumerated().map { i, b in
            let colors = px?.colors(b.rect) ?? (.white, .black)
            guard let texts else { return TextLayout.original(for: b, colors: colors, imageWidth: width) }
            return TextLayout.annotation(for: b, text: texts[i], colors: colors, room: px?.freeSpace(rightOf: b.rect, bg: colors.0) ?? 0,
                                         imageWidth: width)
        }
    }

    @available(macOS 15, *)
    func run(in window: NSWindow, done: @escaping Done) {
        self.done = done
        let image = self.image
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let lines = Result { try recognizeText(image) }
            DispatchQueue.main.async { self?.translate(lines, in: window) }
        }
    }

    @available(macOS 15, *)
    private func translate(_ recognized: Result<[TextBlock], Error>, in window: NSWindow) {
        isRecognizing = false
        guard done != nil else { return }
        let blocks: [TextBlock]
        switch recognized {
        case .failure(let e): finish(.failure(e)); return
        case .success(let lines): blocks = TextLayout.paragraphs(TextLayout.visible(lines, hidden: hidden()))
        }
        let home = LanguageChoice.code(Locale.preferredLanguages.first ?? "ru")
        guard let plan = LanguageChoice.plan(blocks, home: home) else { finish(.success([])); return }   // английского нет — молча ничего не делаем
        let source = Locale.Language(identifier: plan.source), target = Locale.Language(identifier: plan.target)

        Task { @MainActor [weak self] in
            let status = await LanguageAvailability().status(from: source, to: target)
            guard let self, self.done != nil else { return }
            if status == .unsupported {
                let name = Locale(identifier: "ru").localizedString(forIdentifier: plan.target) ?? plan.target
                self.finish(.failure(TranslateError.unsupported(name))); return
            }
            // Сессию с запросом на загрузку языков система выдаёт только через SwiftUI — держим невидимый вид в окне
            let view = TranslationRunner(source: source, target: target) { [weak self] session in
                do {
                    try await session.prepareTranslation()
                    let requests = plan.blocks.enumerated().map {
                        TranslationSession.Request(sourceText: $0.element.text, clientIdentifier: String($0.offset))
                    }
                    var texts = plan.blocks.map(\.text)
                    for r in try await session.translations(from: requests) {
                        if let i = r.clientIdentifier.flatMap(Int.init) { texts[i] = r.targetText }
                    }
                    let result = texts
                    await MainActor.run {
                        guard let self else { return }
                        self.finish(.success(ImageTranslator.build(plan.blocks, result, image: self.image)))
                    }
                } catch {
                    await MainActor.run { self?.finish(.failure(error)) }
                }
            }
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: window.contentView!.bounds.midX, y: window.contentView!.bounds.midY, width: 1, height: 1)
            window.contentView!.addSubview(host)
            self.host = host
        }
    }

    private func finish(_ r: Result<[Annotation], Error>) {
        guard let d = done else { return }
        done = nil
        host?.removeFromSuperview(); host = nil
        d(r)
    }

    func cancel() { finish(.failure(CancellationError())) }
}

@available(macOS 15, *)
private struct TranslationRunner: View {
    let source: Locale.Language, target: Locale.Language
    let action: (TranslationSession) async -> Void
    var body: some View {
        Color.clear.translationTask(source: source, target: target) { session in await action(session) }
    }
}

// MARK: - Проверка без языковых пакетов: Screenshot --translatetest out.png

/// Рисует картинку с текстом, распознаёт её по-настоящему и подставляет заготовленные переводы.
func translateTest(_ out: String) -> Never {
    _ = NSApplication.shared
    var failures = 0
    func check(_ ok: Bool, _ name: String) { print((ok ? "OK   " : "FAIL ") + name); if !ok { failures += 1 } }
    let W = 1200, H = 700
    let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: CGFloat(H)); ctx.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    NSColor.white.setFill(); NSRect(x: 0, y: 0, width: W, height: H).fill()
    let dark = NSColor(srgbRed: 0.12, green: 0.14, blue: 0.2, alpha: 1)
    dark.setFill(); NSRect(x: 0, y: 0, width: W, height: 110).fill()
    func put(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ c: NSColor) {
        (s as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: c])
    }
    put("Project settings", 40, 28, 44, .white)
    let para = ["The quick update changes how your files are stored on this",
                "computer. Existing documents stay in place, and you can",
                "return to the previous version at any time."]
    for (i, l) in para.enumerated() { put(l, 40, 170 + CGFloat(i) * 40, 30, .black) }
    put("Cancel", 40, 420, 30, .systemBlue)
    put("Save changes", 40, 520, 30, .systemRed)
    put("Уже по-русски", 700, 520, 30, .black)
    let img = ctx.makeImage()!

    let blocks = TextLayout.paragraphs((try? recognizeText(img)) ?? [])
    for b in blocks { print("     [\(b.lines)] \(b.text)") }
    check(blocks.contains { $0.lines == 3 && $0.text.hasPrefix("The quick") }, "строки абзаца склеиваются")
    check(blocks.contains { $0.text == "Cancel" } && blocks.contains { $0.text == "Save changes" }, "отдельные подписи не склеиваются")
    let plan = LanguageChoice.plan(blocks, home: "ru")
    check(plan?.source == "en" && plan?.target == "ru", "английский текст переводится на русский")
    check(plan?.blocks.contains { $0.text.contains("русски") } == false, "русский текст на снимке не трогается")
    func block(_ s: String) -> TextBlock { TextBlock(text: s, rect: CGRect(x: 0, y: 0, width: 100, height: 20), lineHeight: 20) }
    check(LanguageChoice.plan([block("Настройки проекта и файлов"), block("Отмена")], home: "ru") == nil, "русский снимок не переводится")
    check(LanguageChoice.plan([block("Die Einstellungen wurden gespeichert und sind sofort wirksam"), block("Abbrechen")], home: "ru") == nil,
          "немецкий снимок не переводится")
    let mixed = LanguageChoice.plan([block("Your changes were saved and are available now"), block("Open file"),
                                     block("Les modifications ont été enregistrées avec succès")], home: "ru")
    check(mixed?.blocks.map(\.text) == ["Your changes were saved and are available now", "Open file"], "из смешанного снимка берётся только английский")
    check(LanguageChoice.plan([block("OK"), block("Настройки")], home: "ru")?.blocks.count == 1, "короткая английская подпись переводится")
    check(LanguageChoice.plan([block("123 — 45%")], home: "ru") == nil, "одни цифры не переводятся")

    let dict = ["Project": "Настройки проекта", "The": "Быстрое обновление меняет способ хранения ваших файлов на этом компьютере. Существующие документы остаются на месте, и вы можете в любой момент вернуться к предыдущей версии.",
                "Cancel": "Отменить", "Save": "Сохранить изменения"]
    let used = plan?.blocks ?? []
    let items = ImageTranslator.build(used, used.map { b in dict.first { b.text.hasPrefix($0.key) }?.value ?? b.text }, image: img)
    if let head = items.first(where: { $0.text.hasPrefix("Настройки") }) {
        let bg = head.cover!.usingColorSpace(.sRGB)!, fg = head.color.usingColorSpace(.sRGB)!
        check(bg.redComponent < 0.25 && fg.redComponent > 0.8, "цвета фона и текста взяты со снимка")
    } else { check(false, "заголовок переведён") }
    check(zip(used, items).allSatisfy { $1.textFrame.insetBy(dx: -1, dy: -1).contains($0.rect) }, "перевод закрывает исходный текст")
    check(items.first { $0.text.hasPrefix("Сохранить") }.map { $0.fontSize > 24 } == true, "подпись растёт вправо, а не мельчает")
    check(items.allSatisfy { $0.textFrame.maxX <= CGFloat(W) }, "перевод не выходит за край снимка")

    // Кнопка «Текст»: русский абзац с переносом, таблица, список, мелкий текст
    ctx.saveGState()
    NSColor.white.setFill(); NSRect(x: 0, y: 0, width: W, height: H).fill()
    for (i, l) in ["Обновление меняет способ хранения файлов на этом",
                   "компьютере. Документы останутся на месте, а кто-",
                   "нибудь из коллег сможет открыть их в Google Docs."].enumerated() { put(l, 40, 40 + CGFloat(i) * 36, 26, .black) }
    for (s, x, y) in [("Имя", 40, 200), ("Размер", 400, 200), ("Отчёт за март", 40, 245), ("12,5 МБ", 400, 245)] as [(String, CGFloat, CGFloat)] {
        put(s, x, y, 26, .black)
    }
    put("Сохранить", 40, 340, 24, .black); put("Отменить", 40, 374, 24, .black)
    put("подъезд № 7, ёлка, щётка", 40, 460, 18, .darkGray)
    ctx.restoreGState()
    let ruImg = ctx.makeImage()!, ruLines = (try? recognizeText(ruImg, languages: russianText)) ?? []
    let ru = TextLayout.russian(ruLines)
    for b in ru { print("     [\(b.lines)] \(b.text)") }
    let ruTexts = ru.map(\.text)
    check(ruTexts.contains("Обновление меняет способ хранения файлов на этом компьютере. Документы останутся на месте, а кто-нибудь из коллег сможет открыть их в Google Docs."),
          "русский абзац распознаётся целиком, вместе с английскими словами")
    check(["Имя", "Размер", "Отчёт за март", "12,5 МБ", "Сохранить", "Отменить"].allSatisfy(ruTexts.contains), "ячейки таблицы и пункты списка — отдельные элементы")
    check(ruTexts.contains("подъезд № 7, ёлка, щётка"), "мелкий текст, «ё» и «№»")
    check(TextLayout.russian([block("Save changes"), block("12:45"), block("Готово")]).map(\.text) == ["Готово"], "английские подписи и цифры «Текст» не трогает")
    let ruItems = ImageTranslator.build(ru, image: ruImg)
    check(zip(ru, ruItems).allSatisfy { $1.textFrame.insetBy(dx: -1, dy: -1).contains($0.rect) }, "распознанный текст ложится на место исходного")
    let fonts = zip(ruTexts, ruItems).map { t, a in (a.fontSize, t.hasPrefix("подъезд") ? 18.0 : ["Сохранить", "Отменить"].contains(t) ? 24.0 : 26.0) }
    check(fonts.allSatisfy { abs($0.0 / $0.1 - 1) < 0.12 }, "размер шрифта как на снимке: " + fonts.map { String(format: "%.0f/%.0f", $0.0, $0.1) }.joined(separator: " "))
    check(ruItems.contains { $0.text.hasPrefix("Обновление") && $0.text.components(separatedBy: "\n").count == 3 }, "строки абзаца разбиты как на снимке")
    let secret = ruLines.first { $0.text.hasPrefix("компьютере") }?.rect ?? .zero
    let shown = TextLayout.russian(TextLayout.visible(ruLines, hidden: [CGRect(x: secret.midX, y: secret.minY, width: 50, height: secret.height)]))
    check(!shown.contains { $0.text.contains("Документы") } && shown.contains { $0.text.hasPrefix("Обновление") } && shown.contains { $0.text.hasPrefix("нибудь") },
          "размытая строка не распознаётся, соседние — да")

    let c = CanvasView(cgImage: img, scale: 2)
    c.addForTest(Annotation(kind: .arrow, color: .red, width: 8, points: [CGPoint(x: 900, y: 600), CGPoint(x: 900, y: 400)]))
    c.setRecognized(items)
    check(c.annotations.count == items.count + 1 && c.annotations.last?.kind == .arrow, "перевод ложится под рисунки")
    c.setRecognized(items)
    check(c.annotations.count == items.count + 1, "повторный перевод заменяет прежний")
    if let cg = c.renderCGImage() {
        try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
    }
    c.undo(); c.undo()
    check(c.annotations.count == 1, "перевод отменяется одним шагом")
    c.setRecognized(items); c.selectForTest(0); c.tool = .textDark
    check(c.annotations[0].cover == nil && c.annotations[0].textStyle == .dark, "иконка подложки меняет вид перевода")

    // «Текст» и «Перевести» на одном снимке
    let d = CanvasView(cgImage: img, scale: 2)
    func item(_ s: String, _ y: CGFloat, _ src: CoverSource) -> Annotation {
        Annotation(kind: .text, color: .black, points: [CGPoint(x: 40, y: y)], text: s, fontSize: 30, cover: .white, coverSize: CGSize(width: 200, height: 40), coverSource: src)
    }
    d.setRecognized([item("Имя", 100, .original), item("Привет Hello", 200, .original)])
    d.setRecognized([item("Отмена", 300, .translation), item("Привет, привет", 200, .translation)])
    check(d.annotations.map(\.text) == ["Отмена", "Привет, привет", "Имя"], "перевод не стирает распознанный текст, на одном месте остаётся последний")
    d.setRecognized([])
    check(d.annotations.count == 3, "ничего не нашлось — снимок не меняется")
    d.undo(); check(d.annotations.map(\.text) == ["Имя", "Привет Hello"], "пустой результат не добавляет шаг отмены")
    d.beginCrop(); d.cropForTest(CGRect(x: 30, y: 50, width: 400, height: 300)); d.setRecognized([item("Отмена", 300, .translation)])
    check(d.isCropping && d.annotations[0].points[0].y == 300, "открытая рамка обрезки не сдвигает результат")
    d.applyCrop(); check(d.annotations[0].points[0] == CGPoint(x: 10, y: 250), "и обрезка потом сдвигает его вместе со снимком")
    print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
    exit(failures == 0 ? 0 : 1)
}
