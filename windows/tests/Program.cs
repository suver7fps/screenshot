// Тесты логики редактора — порт `--logictest` из версии для Mac плюс тесты текстового редактора.
// Запуск: dotnet run --project windows/tests
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Linq;
using Shot;

/// Простая модель шрифта: ширина 0,6 кегля на символ, высота 1,2 кегля на строку.
sealed class FakeMeasurer : ITextMeasurer
{
    public SizeF Measure(string text, float fontSize)
    {
        var lines = text.Split('\n');
        return new SizeF(lines.Max(l => l.Length) * fontSize * 0.6f, lines.Length * fontSize * 1.2f);
    }
}

static class Program
{
    static int failures;
    static void Check(bool ok, string name) { Console.WriteLine((ok ? "OK   " : "FAIL ") + name); if (!ok) failures++; }
    static PointF P(float x, float y) => new PointF(x, y);
    static bool Near(float a, float b, float eps = 0.5f) => Math.Abs(a - b) < eps;

    static OcrWord W(string t, float x, float y, float w, float h) => new OcrWord(t, new RectangleF(x, y, w, h));

    static void TranslateTests(bool live)
    {
        // Строки → подписи и абзацы
        var menu = TextLayout.SplitLine(new[] { W("File", 10, 10, 30, 14), W("Edit", 80, 10, 30, 14), W("Save", 150, 10, 34, 14), W("as", 189, 14, 14, 10) });
        Check(menu.Count == 3 && menu[2].Text == "Save as", "пункты меню не склеиваются, слова одного пункта — да");
        var noon = TextLayout.SplitLine(new[] { W("on", 0, 100, 20, 10.2f) })[0]; var high = TextLayout.SplitLine(new[] { W("Hi", 0, 95.8f, 20, 14.4f) })[0];
        Check(Near(noon.FontSize, 20) && Near(high.FontSize, 20) && Near(noon.Baseline, high.Baseline), "кегль и базовая линия не зависят от букв");
        List<TextBlock> Lines(params (string t, float x, float y, float w)[] ls) =>
            ls.SelectMany(l => TextLayout.SplitLine(new[] { W(l.t, l.x, l.y, l.w, 18.4f) })).ToList();   // кегль 20
        var par = TextLayout.Paragraphs(Lines(("The quick update changes", 20, 100, 300), ("how your files are kept", 20, 128, 290), ("on this computer", 20, 156, 200), ("Cancel jobs", 20, 260, 90)));
        Check(par.Count == 2 && par[0].Lines == 3 && par[0].Text.EndsWith("kept on this computer"), "строки абзаца склеиваются");
        var list = TextLayout.Paragraphs(Lines(("Copy", 20, 100, 40), ("Paste everything", 20, 128, 160), ("Settings page", 20, 156, 130)));
        Check(list.Count == 3, "короткие пункты списка остаются отдельными");

        // Выбор распознавателя
        Check(OcrChoice.Quality("Настройки проекта") == 1 && OcrChoice.Quality("HacTPOMKM npoeKTa") == 0 && OcrChoice.Quality("Save iPhone") > 0.3f, "мусор отличается от слов");
        var en = Lines(("Project settings", 20, 100, 160), ("HacTpoYlKM npoeKTa", 20, 200, 180));
        var ru = Lines(("Рrоjесt sеttings", 20, 100, 160), ("Настройки проекта", 20, 200, 180));
        var merged = OcrChoice.Merge(new List<List<TextBlock>> { en, ru }).Select(b => b.Text).OrderBy(t => t).ToList();
        Check(merged.Count == 2 && merged[0] == "Project settings" && merged[1] == "Настройки проекта", "каждая строка берётся у своего распознавателя");

        // Цвета
        var data = new byte[600 * 400 * 4];
        void Fill(int x0, int y0, int x1, int y1, Color k)
        {
            for (int y = y0; y < y1; y++) for (int x = x0; x < x1; x++)
            { int i = (y * 600 + x) * 4; data[i] = k.B; data[i + 1] = k.G; data[i + 2] = k.R; data[i + 3] = 255; }
        }
        var navy = Color.FromArgb(30, 36, 50);
        Fill(0, 0, 600, 400, navy);
        for (int x = 22; x < 100; x += 6) Fill(x, 102, x + 3, 114, Color.White);
        Fill(300, 0, 600, 400, Color.Red);
        var px = new Pixels(600, 400, data);
        var label = Lines(("Save changes", 20, 100, 82))[0];
        px.Colors(label.Rect, out var bg, out var fg);
        Check(bg.ToArgb() == navy.ToArgb() && fg.R > 240 && fg.B > 240, "цвета фона и текста взяты со снимка");
        float free = px.FreeSpace(label.Rect, bg);
        Check(free > 150 && free < 200, "свободное место — до другого цвета");

        // Размещение
        var a = TextLayout.Place(label, "Сохранить", bg, fg, free, 600);
        Check(a.TextFrame.Contains(label.Rect) && Near(a.FontSize, label.FontSize), "перевод закрывает исходный текст, кегль тот же");
        var edge = TextLayout.Place(Lines(("Hi", 560, 50, 38))[0], "Очень длинная подпись", bg, fg, 0, 600);
        Check(edge.TextFrame.Right <= 600.5f && edge.TextFrame.Right >= 598, "перевод не выходит за край снимка");
        var wrapped = TextLayout.Place(par[0], "Быстрое обновление меняет то, как файлы хранятся на этом компьютере", bg, fg, 0, 600);
        Check(wrapped.Text.Contains("\n") && wrapped.TextFrame.Contains(par[0].Rect) && wrapped.TextFrame.Width < par[0].Rect.Width + 12, "абзац переносится по ширине");

        // Направление перевода
        var calls = new List<string>();
        Func<IList<string>, string, List<Translated>> fake = (ts, to) =>
        {
            calls.Add(to + ":" + ts.Count);
            return ts.Select(t => new Translated { Text = "<" + to + ">" + t, Language = t.Any(ch => ch > 0x400) ? "ru" : "en" }).ToList();
        };
        var mixed = Lines(("Save changes", 20, 100, 82), ("Отмена", 20, 200, 60), ("12:45", 20, 300, 40));
        var res = ImageTranslator.Build(mixed, px, "ru", fake);
        Check(res.Count == 1 && res[0].Text == "<ru>Save changes" && calls.SequenceEqual(new[] { "ru:2" }), "чужой текст — на язык системы, свой и числа не трогаем");
        calls.Clear(); res = ImageTranslator.Build(Lines(("Сохранить", 20, 100, 82)), px, "ru", fake);
        Check(res.Count == 1 && res[0].Text == "<en>Сохранить" && calls.Count == 2, "русский снимок — на английский");
        res = ImageTranslator.Build(Lines(("Save", 20, 100, 82)), px, "en", fake);
        Check(res[0].Text == "<ru>Save", "на английской системе английский снимок — на русский");
        bool none = false; try { ImageTranslator.Build(Lines(("12:45", 20, 100, 82)), px, "ru", fake); } catch (TranslateException) { none = true; }
        Check(none, "снимок без слов — понятная ошибка");
        Check(ImageTranslator.GoogleCode("ru-RU") == "ru" && ImageTranslator.GoogleCode("zh-TW") == "zh-TW" && ImageTranslator.GoogleCode("nb-NO") == "no", "коды языков Google");

        // Ответ Google
        var p = GoogleTranslate.Parse("[[\"\\u003cb\\u003e «Да»\\n\\\"x\\\"\",\"en\"], [\"Отмена\",\"ru\"]]");
        Check(p.Count == 2 && p[0].Text == "<b> «Да»\n\"x\"" && p[1].Language == "ru", "ответ Google разбирается");
        bool bad = false; try { GoogleTranslate.Parse("<html>"); } catch (TranslateException) { bad = true; }
        Check(bad, "неожиданный ответ — понятная ошибка");

        // Перевод в редакторе
        var ed = new Editor(new SizeF(600, 400), 1);
        ed.AddForTest(new Annotation { Kind = Kind.Arrow, Color = Color.Red, Width = 4, Points = { P(10, 10), P(90, 90) } });
        ed.SetTranslations(new[] { a.Clone() }); ed.SetTranslations(new[] { a.Clone() });
        Check(ed.Annotations.Count == 2 && ed.Annotations[0].Cover.HasValue, "перевод под рисунками, повторный заменяет прежний");
        ed.SelectForTest(0); var h = ed.Annotations[0].Handles;
        ed.MouseDown(h[2]); ed.MouseDrag(P(h[0].X + (h[2].X - h[0].X) * 2, h[0].Y + (h[2].Y - h[0].Y) * 2)); ed.MouseUp();
        Check(Near(ed.Annotations[0].FontSize, a.FontSize * 2) && Near(ed.Annotations[0].CoverSize.Width, a.CoverSize.Width * 2, 1), "подложка растягивается вместе с текстом");
        ed.Undo();
        ed.MouseDown(P(30, 108), 2); ed.TypeText("Записать"); ed.KeyDown(EditorKey.Escape);
        Check(ed.Annotations[0].Text == "Записать" && ed.Annotations[0].Cover.HasValue && ed.Annotations[0].CoverSize == a.CoverSize, "правка сохраняет подложку перевода");
        ed.Tool = Tool.TextDark;
        Check(!ed.Annotations[0].Cover.HasValue && ed.Annotations[0].TextStyle == TextStyle.Dark, "иконка подложки меняет вид перевода");
        ed.Undo(); ed.Undo(); ed.Undo(); ed.Undo();
        Check(ed.Annotations.Count == 1, "перевод отменяется");

        if (!live) return;
        var g = GoogleTranslate.Translate(new[] { "Save changes", "It's <b>bold</b> & \"new\" 100%+1", "Отмена" }.Concat(Enumerable.Repeat("Open file", 120)).ToList(), "ru");
        Console.WriteLine($"     {g[0].Text} | {g[1].Text} | {g[2].Text} | {g[122].Text}");
        Check(g.Count == 123 && g[0].Text.StartsWith("Сохранить") && g[0].Language == "en" && g[2].Language == "ru" && g[1].Text.Contains("100%+1"), "живой запрос к Google");
    }

    static int Main(string[] args)
    {
        TextMetrics.Measurer = new FakeMeasurer();
        var c = new Editor(new SizeF(1600, 1000), 2);
        void Drag(PointF a, PointF b, int clicks = 1, bool shift = false)
        {
            c.MouseDown(a, clicks);
            c.MouseDrag(P((a.X + b.X) / 2, (a.Y + b.Y) / 2), shift);
            c.MouseDrag(b, shift);
            c.MouseUp();
        }
        Annotation A(Kind k, float w, params PointF[] pts) => new Annotation { Kind = k, Color = Color.Red, Width = w, Points = pts.ToList() };
        var red = Color.Red; var blue = Color.FromArgb(38, 128, 255);

        // Стрелка: выделить кликом и перетащить
        c.AddForTest(A(Kind.Arrow, 8, P(100, 100), P(300, 100)));
        c.SelectForTest(null);
        Drag(P(200, 101), P(200, 151));
        Check(c.Selected == 0, "клик по стрелке выделяет её");
        Check(c.Annotations[0].Points.SequenceEqual(new[] { P(100, 150), P(300, 150) }), "стрелка перемещается целиком");

        // Ручка конца стрелки
        Drag(P(300, 150), P(320, 250));
        Check(c.Annotations[0].Points[1] == P(320, 250) && c.Annotations[0].Points[0] == P(100, 150), "ручка двигает только конец стрелки");

        // Отмена: сначала ручка, потом перемещение
        c.Undo(); Check(c.Annotations[0].Points[1] == P(300, 150), "отмена правки ручкой");
        c.Undo(); Check(c.Annotations[0].Points[0] == P(100, 100), "отмена перемещения");
        c.Redo(); Check(c.Annotations[0].Points[0] == P(100, 150), "повтор перемещения");

        // Цвет и размер применяются к выделенному
        c.SelectForTest(0);
        c.Color = blue; Check(c.Annotations[0].Color.ToArgb() == blue.ToArgb(), "смена цвета у выделенной стрелки");
        c.SizeValue = 7; Check(c.Annotations[0].Width == 14, "ползунок меняет толщину выделенной стрелки");

        // Прямоугольник: угловая ручка
        c.AddForTest(A(Kind.Rect, 8, P(400, 300), P(600, 400)));
        Drag(P(600, 400), P(650, 450));
        Check(c.Annotations[1].Rect == new RectangleF(400, 300, 250, 150), "угол прямоугольника тянется");
        Drag(P(400, 300), P(700, 480));
        Check(c.Annotations[1].Rect == new RectangleF(650, 450, 50, 30), "ручка через противоположный угол");

        // Клик по пустому месту снимает выделение и рисует новое
        c.Tool = Tool.Line;
        Drag(P(50, 450), P(200, 450));
        Check(c.Annotations.Count == 3 && c.Annotations[2].Kind == Kind.Line && c.Selected == 2, "новый элемент рисуется и выделяется");

        // Текст: двойной клик — правка
        c.AddForTest(new Annotation { Kind = Kind.Text, Color = red, Points = { P(100, 250) }, Text = "Привет", FontSize = 40, TextStyle = TextStyle.Dark });
        c.SelectForTest(null);
        c.MouseDown(P(120, 270)); c.MouseUp();
        c.MouseDown(P(120, 270), clicks: 2);
        Check(c.IsEditingText && c.TextEdit.Text == "Привет" && c.TextEdit.AllSelected, "двойной клик открывает текст для правки, текст выделен");
        c.TypeText("Привет, мир");
        c.CommitText();
        Check(c.Annotations.Count == 4 && c.Annotations[3].Text == "Привет, мир", "правка текста сохраняется на месте");
        Drag(P(120, 270), P(170, 290));
        Check(c.Annotations[3].Points[0] == P(150, 270), "текст перетаскивается");
        c.Undo(); Check(c.Annotations[3].Points[0] == P(100, 250), "отмена перемещения текста");
        c.Undo(); Check(c.Annotations[3].Text == "Привет", "отмена правки текста");

        // Клик по иконке вида текста меняет подложку выделенного текста
        c.SelectForTest(3);
        c.Tool = Tool.Text; Check(c.Annotations[3].TextStyle == TextStyle.Plain, "иконка «текст» убирает подложку у выделенного текста");
        c.Tool = Tool.TextLight; Check(c.Annotations[3].TextStyle == TextStyle.Light, "иконка светлой подложки");
        c.Tool = Tool.TextDark; Check(c.Annotations[3].TextStyle == TextStyle.Dark, "иконка тёмной подложки");
        c.Undo(); c.Undo(); c.Undo();
        Check(c.Annotations[3].TextStyle == TextStyle.Dark && c.Annotations[3].Text == "Привет", "смена подложки отменяется");
        c.SelectForTest(0); c.Tool = Tool.TextLight;
        Check(c.Annotations[0].Kind == Kind.Arrow, "у стрелки иконка текста ничего не меняет");

        // Масштаб текста за угол (противоположный угол на месте)
        c.SelectForTest(3);
        var f0 = c.Annotations[3].TextFrame;
        Drag(P(f0.Right, f0.Bottom), P(f0.Left + f0.Width * 2, f0.Top + f0.Height * 2));
        var f1 = c.Annotations[3].TextFrame;
        Check(Near(c.Annotations[3].FontSize, 80, 1) && Near(f1.Left, f0.Left) && Near(f1.Top, f0.Top),
              "угол рамки текста увеличивает шрифт вдвое, левый верх на месте");
        Drag(P(f1.Left, f1.Top), P(f1.Left + f1.Width / 2, f1.Top + f1.Height / 2));
        var f2 = c.Annotations[3].TextFrame;
        Check(Near(c.Annotations[3].FontSize, 40, 1) && Near(f2.Right, f1.Right) && Near(f2.Bottom, f1.Bottom),
              "левый верхний угол уменьшает текст, правый нижний на месте");
        c.SizeValue = 5; Check(Math.Abs(c.Annotations[3].FontSize - Sizes.Font(5) * 2) < 0.01, "ползунок меняет размер выделенного текста");
        c.Undo(); c.Undo(); c.Undo();

        // Гармония: новые элементы по очереди получают цвета палитры
        c.Color = ColorModel.ColorAt(0.33f, 0.7f);
        var pal = c.Harmony;
        c.Tool = Tool.Line;
        c.SelectForTest(null);
        Drag(P(20, 20), P(60, 20));
        Drag(P(20, 40), P(60, 40));
        int n = c.Annotations.Count;
        Check(c.Annotations[n - 2].Color == pal[0] && c.Annotations[n - 1].Color == pal[1] && pal[0] != pal[1],
              "новые элементы получают цвета гармоничной палитры по очереди");
        c.PickHarmony(3); Check(c.Annotations[n - 1].Color == pal[3], "клик по цвету палитры перекрашивает выделенный элемент");
        c.Undo(); c.Undo(); c.Undo();

        // Удаление клавишей Delete
        c.SelectForTest(3);
        c.KeyDown(EditorKey.Delete);
        Check(c.Annotations.Count == 3, "Delete удаляет выделенный элемент");
        c.Undo(); Check(c.Annotations.Count == 4, $"отмена удаления (элементов: {c.Annotations.Count})");

        // Рисунок кистью: углы рамки растягивают штрих, противоположный угол на месте
        int n0 = c.Annotations.Count;
        c.AddForTest(A(Kind.Pen, 4, P(600, 500), P(650, 560), P(700, 520)));
        c.SelectForTest(n0);
        Check(c.Annotations[n0].Handles.Count == 4, "у рисунка есть 4 угловые ручки");
        Drag(P(700, 560), P(800, 620));
        var sb = c.Annotations[n0].StrokeBox;
        Check(sb == new RectangleF(600, 500, 200, 120) && c.Annotations[n0].Points[1] == P(700, 620), $"угол растягивает рисунок ({sb})");
        Check(c.Annotations[n0].Width == 4, "толщина штриха при растягивании не меняется");
        c.Undo(); Check(c.Annotations[n0].StrokeBox == new RectangleF(600, 500, 100, 60), "отмена растягивания рисунка");
        c.SelectForTest(n0);
        c.MouseDown(P(600, 500)); c.MouseDrag(P(400, 480), shift: true); c.MouseUp();
        var sb2 = c.Annotations[n0].StrokeBox;
        Check(Math.Abs(sb2.Width / sb2.Height - 100.0 / 60.0) < 0.01 && sb2.Right == 700 && sb2.Bottom == 560, $"Shift сохраняет пропорции рисунка ({sb2})");
        c.Undo();
        c.AddForTest(A(Kind.Marker, 20, P(100, 700), P(300, 700)));
        int m = c.Annotations.Count - 1;
        c.SelectForTest(m);
        Drag(P(300, 700), P(400, 700));
        Check(c.Annotations[m].Points.SequenceEqual(new[] { P(100, 700), P(400, 700) }), "прямой штрих маркера растягивается");
        c.Undo(); c.Undo();

        // Склейка шагов отмены ползунка только на одном элементе
        c.SelectForTest(0); c.SizeValue = 9; c.SizeValue = 10;
        c.SelectForTest(1); c.SizeValue = 11;
        c.Undo(); Check(c.Annotations[1].Width == 8 && c.Annotations[0].Width == 20, "ползунок на другом элементе — отдельный шаг отмены");
        c.Undo(); Check(c.Annotations[0].Width == 14, "движение ползунка отменяется одним шагом");

        // Свой текстовый редактор: ввод, каретка, строки, Backspace
        c.Tool = Tool.Text; c.SelectForTest(null);
        int before = c.Annotations.Count;
        c.MouseDown(P(900, 100)); c.MouseUp();
        Check(c.IsEditingText && c.TextEdit.Style == TextStyle.Plain, "клик инструментом «текст» начинает ввод");
        c.TypeText("абв"); c.KeyDown(EditorKey.Enter); c.TypeText("где");
        c.KeyDown(EditorKey.Left); c.KeyDown(EditorKey.Backspace);
        Check(c.TextEdit.Text == "абв\nге" && c.TextEdit.Caret == 5, "ввод, Enter, стрелка, Backspace");
        c.KeyDown(EditorKey.Up); c.TextEdit.CaretPosition(out var line, out var prefix);
        Check(line == 0 && prefix == "а", "стрелка вверх держит колонку");
        c.KeyDown(EditorKey.End); c.TypeText("!");
        Check(c.TextEdit.Text == "абв!\nге", "End и ввод в конце строки");
        c.Tool = Tool.TextDark; Check(c.TextEdit.Style == TextStyle.Dark && c.IsEditingText, "иконка подложки меняет вид при вводе");
        c.KeyDown(EditorKey.Escape);
        Check(c.Annotations.Count == before + 1 && c.Annotations[before].Text == "абв!\nге" && c.Annotations[before].TextStyle == TextStyle.Dark,
              "Esc сохраняет текст");
        c.Undo(); Check(c.Annotations.Count == before, "добавление текста отменяется");
        c.MouseDown(P(900, 300)); c.MouseUp(); c.TypeText("   "); c.MouseDown(P(10, 10));
        Check(c.Annotations.Count == before && !c.IsEditingText, "пустой текст не добавляется");
        c.MouseDown(P(900, 300)); c.MouseUp(); c.TypeText("x"); c.Undo();
        Check(c.Annotations.Count == before && !c.IsEditingText, "Ctrl+Z во время ввода отменяет ввод");

        // Esc без выделения просит закрыть окно
        bool closeAsked = false; c.CloseRequested += () => closeAsked = true;
        c.SelectForTest(0); c.KeyDown(EditorKey.Escape);
        Check(c.Selected == null && !closeAsked, "первый Esc снимает выделение");
        c.KeyDown(EditorKey.Escape); Check(closeAsked, "второй Esc закрывает окно");

        // Цветовая модель
        var gray = Color.FromArgb(128, 128, 128);
        Check(ColorModel.Compound(gray).All(x => x == gray), "серый — без гармонии");
        ColorModel.ToHsv(ColorModel.Hsv(0.6f, 0.8f, 0.9f), out var hh, out var ss, out var vv);
        Check(Near(hh, 0.6f, 0.01f) && Near(ss, 0.8f, 0.01f) && Near(vv, 0.9f, 0.01f), "HSV туда и обратно");

        TranslateTests(args.Contains("--live"));

        Console.WriteLine(failures == 0 ? "ALL PASSED" : $"{failures} FAILED");
        return failures == 0 ? 0 : 1;
    }
}
