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

    static int Main()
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

        Console.WriteLine(failures == 0 ? "ALL PASSED" : $"{failures} FAILED");
        return failures == 0 ? 0 : 1;
    }
}
