// Скриншотер для Windows — логика редактора без интерфейса (модель, выделение, ручки, отмена, текст).
// Этот файл не зависит от WinForms/GDI+: его же собирают тесты (windows/tests), которые запускаются на любой ОС.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Linq;

namespace Shot
{
    public enum Tool { Pen, Marker, Arrow, ArrowDashed, ArrowTapered, Line, Rect, Ellipse, Text, TextLight, TextDark }
    public enum Kind { Pen, Marker, Arrow, ArrowDashed, ArrowTapered, Line, Rect, Ellipse, Text }
    public enum TextStyle { Plain, Light, Dark }
    public enum EditorKey { Escape, Delete, Backspace, Left, Right, Up, Down, Home, End, Enter }

    public static class ToolInfo
    {
        public static readonly Tool[] All = (Tool[])Enum.GetValues(typeof(Tool));

        public static string Title(this Tool t) => t switch
        {
            Tool.Pen => "Кисть",
            Tool.Marker => "Маркер",
            Tool.Arrow => "Стрелка",
            Tool.ArrowDashed => "Стрелка пунктиром",
            Tool.ArrowTapered => "Стрелка, расширяющаяся к острию",
            Tool.Line => "Линия",
            Tool.Rect => "Прямоугольник",
            Tool.Ellipse => "Эллипс",
            Tool.Text => "Текст без фона",
            Tool.TextLight => "Текст на светлой подложке",
            _ => "Текст на тёмной подложке",
        };

        public static Kind Kind(this Tool t) => t switch
        {
            Tool.Pen => Shot.Kind.Pen,
            Tool.Marker => Shot.Kind.Marker,
            Tool.Arrow => Shot.Kind.Arrow,
            Tool.ArrowDashed => Shot.Kind.ArrowDashed,
            Tool.ArrowTapered => Shot.Kind.ArrowTapered,
            Tool.Line => Shot.Kind.Line,
            Tool.Rect => Shot.Kind.Rect,
            Tool.Ellipse => Shot.Kind.Ellipse,
            _ => Shot.Kind.Text,
        };

        public static bool IsText(this Tool t) => t == Tool.Text || t == Tool.TextLight || t == Tool.TextDark;
        public static TextStyle TextStyle(this Tool t) =>
            t == Tool.TextLight ? Shot.TextStyle.Light : t == Tool.TextDark ? Shot.TextStyle.Dark : Shot.TextStyle.Plain;

        /// Подложка текста: нет, полупрозрачная белая, полупрозрачная чёрная.
        public static Color? Fill(this TextStyle s) => s switch
        {
            Shot.TextStyle.Light => Color.FromArgb(191, 255, 255, 255),
            Shot.TextStyle.Dark => Color.FromArgb(153, 0, 0, 0),
            _ => (Color?)null,
        };
    }

    /// Размер задаётся ползунком (значение t в логических точках); умножается на масштаб снимка (1.5× при 150% и т.п.).
    public static class Sizes
    {
        public const float MinValue = 1, MaxValue = 16, Initial = 4;
        public static float Stroke(Kind kind, float t) => kind == Kind.Marker ? t * 4 + 6 : t;
        public static float Font(float t) => 8 + t * 3;
        /// Обратный пересчёт: какое значение ползунка соответствует элементу.
        public static float ValueOf(Annotation a, float scale) => a.Kind switch
        {
            Kind.Text => (a.FontSize / scale - 8) / 3,
            Kind.Marker => (a.Width / scale - 6) / 4,
            _ => a.Width / scale,
        };
    }

    public static class Geo
    {
        public static float Clamp(float v, float lo, float hi) => v < lo ? lo : v > hi ? hi : v;
        public static float Hypot(float x, float y) => (float)Math.Sqrt(x * x + y * y);
        public static float Dist(PointF a, PointF b) => Hypot(a.X - b.X, a.Y - b.Y);
        public static float RoundAway(float v) => (float)Math.Round(v, MidpointRounding.AwayFromZero);

        public static float SegmentDistance(PointF p, PointF a, PointF b)
        {
            float dx = b.X - a.X, dy = b.Y - a.Y;
            float len2 = dx * dx + dy * dy;
            if (len2 < 1e-6f) return Dist(p, a);
            float t = Clamp(((p.X - a.X) * dx + (p.Y - a.Y) * dy) / len2, 0, 1);
            return Dist(p, new PointF(a.X + t * dx, a.Y + t * dy));
        }

        public static float PolylineDistance(PointF p, IList<PointF> pts, bool closed = false)
        {
            if (pts.Count == 1) return Dist(p, pts[0]);
            float best = float.MaxValue;
            int n = closed ? pts.Count : pts.Count - 1;
            for (int i = 0; i < n; i++) best = Math.Min(best, SegmentDistance(p, pts[i], pts[(i + 1) % pts.Count]));
            return best;
        }
    }

    // MARK: Цвет: полосы оттенка/яркости и гармония по цветовому кругу

    public static class ColorModel
    {
        public static Color Hsv(float h, float s, float v)
        {
            h = ((h % 1) + 1) % 1;
            s = Geo.Clamp(s, 0, 1); v = Geo.Clamp(v, 0, 1);
            float r, g, b;
            float hh = h * 6; int i = (int)Math.Floor(hh) % 6; float f = hh - (float)Math.Floor(hh);
            float p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f));
            switch (i)
            {
                case 0: r = v; g = t; b = p; break;
                case 1: r = q; g = v; b = p; break;
                case 2: r = p; g = v; b = t; break;
                case 3: r = p; g = q; b = v; break;
                case 4: r = t; g = p; b = v; break;
                default: r = v; g = p; b = q; break;
            }
            return Color.FromArgb(255, (int)Math.Round(r * 255), (int)Math.Round(g * 255), (int)Math.Round(b * 255));
        }

        public static void ToHsv(Color c, out float h, out float s, out float v)
        {
            float r = c.R / 255f, g = c.G / 255f, b = c.B / 255f;
            float max = Math.Max(r, Math.Max(g, b)), min = Math.Min(r, Math.Min(g, b)), d = max - min;
            v = max;
            s = max <= 0 ? 0 : d / max;
            if (d <= 0) { h = 0; return; }
            if (max == r) h = ((g - b) / d) / 6;
            else if (max == g) h = ((b - r) / d + 2) / 6;
            else h = ((r - g) / d + 4) / 6;
            h = ((h % 1) + 1) % 1;
        }

        /// Полоса яркости: слева чёрный, на 70% чистый оттенок, справа белый.
        public static Color ColorAt(float hue, float brightness) =>
            brightness <= 0.7f ? Hsv(hue, 1, brightness / 0.7f) : Hsv(hue, 1 - (brightness - 0.7f) / 0.3f, 1);

        /// Пять цветов по схеме «Compound» цветового круга: базовый, соседний (+30°),
        /// два из противоположной стороны круга и тёмный вариант базового.
        public static List<Color> Compound(Color c)
        {
            ToHsv(c, out var h, out var s, out var v);
            if (s < 0.12f || v < 0.08f) return Enumerable.Repeat(c, 5).ToList();   // чёрный/белый/серый — без гармонии
            Color M(float deg, float ks, float kv) => Hsv(h + deg / 360f, s * ks, v * kv);
            return new List<Color> { c, M(30, 0.9f, 1.0f), M(150, 1.0f, 0.8f), M(195, 1.0f, 0.75f), M(10, 0.75f, 0.55f) };
        }
    }

    // MARK: Измерение текста (в приложении — GDI+, в тестах — простая модель)

    public interface ITextMeasurer
    {
        /// Размер многострочного текста (строки через \n, пробелы в конце учитываются); пустой текст — высота одной строки.
        SizeF Measure(string text, float fontSize);
    }

    public static class TextMetrics
    {
        public static ITextMeasurer Measurer;
    }

    // MARK: Аннотация

    public sealed class Annotation
    {
        public Kind Kind;
        public Color Color;
        public float Width;
        public List<PointF> Points = new List<PointF>();   // кисть: все точки; фигуры: [начало, конец]; текст: [левый верх]
        public string Text = "";
        public float FontSize;
        public TextStyle TextStyle;
        public Color? Cover;           // перевод: непрозрачная подложка цвета снимка, закрывает исходный текст
        public SizeF CoverSize;        // рамка перевода не меньше исходного текста

        /// Подложка: цвет снимка под переводом или подложка вида текста.
        public Color? Fill => Cover ?? TextStyle.Fill();
        public float Pad => Cover.HasValue ? CoverPadding(FontSize) : TextStyle != TextStyle.Plain ? Padding(FontSize) : 0;

        public Annotation Clone()
        {
            var a = (Annotation)MemberwiseClone();
            a.Points = new List<PointF>(Points);
            return a;
        }

        public bool SameAs(Annotation o) =>
            o != null && Kind == o.Kind && Color.ToArgb() == o.Color.ToArgb() && Width == o.Width && Text == o.Text
            && FontSize == o.FontSize && TextStyle == o.TextStyle
            && Cover == o.Cover && CoverSize == o.CoverSize && Points.SequenceEqual(o.Points);

        public bool IsLineLike => Kind == Kind.Line || Kind == Kind.Arrow || Kind == Kind.ArrowDashed || Kind == Kind.ArrowTapered;
        public bool IsStroke => Kind == Kind.Pen || Kind == Kind.Marker;

        public static float Padding(float fontSize) => Geo.RoundAway(fontSize * 0.35f);
        public static float CoverPadding(float fontSize) => Geo.RoundAway(fontSize * 0.12f);

        public RectangleF Rect
        {
            get
            {
                var a = Points[0]; var b = Points[Points.Count - 1];
                return RectangleF.FromLTRB(Math.Min(a.X, b.X), Math.Min(a.Y, b.Y), Math.Max(a.X, b.X), Math.Max(a.Y, b.Y));
            }
        }

        /// Рамка текста вместе с подложкой.
        public RectangleF TextFrame
        {
            get
            {
                var size = TextMetrics.Measurer.Measure(Text, FontSize);
                float pad = Pad;
                return new RectangleF(Points[0].X, Points[0].Y,
                    Math.Max(CoverSize.Width, (float)Math.Ceiling(size.Width) + 2 * pad + (Fill.HasValue ? 0 : 1)),
                    Math.Max(CoverSize.Height, (float)Math.Ceiling(size.Height) + 2 * pad));
            }
        }

        /// Рамка точек штриха кисти/маркера (без учёта толщины) — по ней тянутся углы.
        public RectangleF StrokeBox =>
            RectangleF.FromLTRB(Points.Min(p => p.X), Points.Min(p => p.Y), Points.Max(p => p.X), Points.Max(p => p.Y));

        /// Рамка всего элемента.
        public RectangleF Bounds
        {
            get
            {
                if (Kind == Kind.Text) return TextFrame;
                var r = StrokeBox;
                float extra = Kind switch
                {
                    Kind.Arrow or Kind.ArrowDashed => (Width * 3.5f + 8) * 0.55f,
                    Kind.ArrowTapered => (Width * 4.2f + 10) * 0.62f,
                    _ => Width / 2,
                };
                r.Inflate(extra, extra);
                return r;
            }
        }

        /// Ручки: концы линий/стрелок; углы прямоугольника/эллипса/текста/рисунка (по часовой с левого верхнего).
        public List<PointF> Handles
        {
            get
            {
                if (IsLineLike) return new List<PointF> { Points[0], Points[1] };
                var r = Kind == Kind.Text ? TextFrame : IsStroke ? StrokeBox : Rect;
                return new List<PointF> { new PointF(r.Left, r.Top), new PointF(r.Right, r.Top),
                                          new PointF(r.Right, r.Bottom), new PointF(r.Left, r.Bottom) };
            }
        }

        public bool HitTest(PointF p, float t)
        {
            if (Kind == Kind.Text) { var f = TextFrame; f.Inflate(t, t); return f.Contains(p); }
            float w = Width + 2 * t;
            if (Kind == Kind.Arrow || Kind == Kind.ArrowDashed || Kind == Kind.ArrowTapered) w = Math.Max(w, Width * 2 + 2 * t);
            float half = w / 2;
            switch (Kind)
            {
                case Kind.Pen:
                case Kind.Marker:
                    return Geo.PolylineDistance(p, Points) <= half;
                case Kind.Rect:
                {
                    var r = Rect;
                    var c = new List<PointF> { new PointF(r.Left, r.Top), new PointF(r.Right, r.Top),
                                               new PointF(r.Right, r.Bottom), new PointF(r.Left, r.Bottom) };
                    return Geo.PolylineDistance(p, c, closed: true) <= half;
                }
                case Kind.Ellipse:
                {
                    var r = Rect;
                    float cx = r.X + r.Width / 2, cy = r.Y + r.Height / 2;
                    var pts = new List<PointF>();
                    for (int i = 0; i < 72; i++)
                    {
                        double a = i * Math.PI * 2 / 72;
                        pts.Add(new PointF(cx + (float)Math.Cos(a) * r.Width / 2, cy + (float)Math.Sin(a) * r.Height / 2));
                    }
                    return Geo.PolylineDistance(p, pts, closed: true) <= half;
                }
                default:
                    return Geo.SegmentDistance(p, Points[0], Points[1]) <= half;
            }
        }

        public void Offset(float dx, float dy)
        {
            for (int i = 0; i < Points.Count; i++) Points[i] = new PointF(Points[i].X + dx, Points[i].Y + dy);
        }

        public void MoveHandle(int h, PointF p)
        {
            if (IsLineLike) { Points[h] = p; return; }
            var r = Rect;
            float minX = r.Left, minY = r.Top, maxX = r.Right, maxY = r.Bottom;
            if (h == 0 || h == 3) minX = p.X; else maxX = p.X;
            if (h == 0 || h == 1) minY = p.Y; else maxY = p.Y;
            Points = new List<PointF> { new PointF(minX, minY), new PointF(maxX, maxY) };
        }

        /// Масштаб текста за угол рамки: противоположный угол стоит на месте, шрифт меняется пропорционально.
        public static Annotation ScaledText(Annotation orig, int h, PointF p, float minFont)
        {
            var f0 = orig.TextFrame;
            var fixedPt = orig.Handles[(h + 2) % 4];
            float k = Math.Max(Math.Abs(p.X - fixedPt.X) / Math.Max(f0.Width, 1), Math.Abs(p.Y - fixedPt.Y) / Math.Max(f0.Height, 1));
            var a = orig.Clone();
            a.FontSize = Math.Max(Math.Min(minFont, orig.FontSize), orig.FontSize * k);
            k = a.FontSize / orig.FontSize;
            a.CoverSize = new SizeF(orig.CoverSize.Width * k, orig.CoverSize.Height * k);
            var f = a.TextFrame;
            float x = (h == 0 || h == 3) ? fixedPt.X - f.Width : fixedPt.X;
            float y = (h == 0 || h == 1) ? fixedPt.Y - f.Height : fixedPt.Y;
            a.Points = new List<PointF> { new PointF(x, y) };
            return a;
        }

        /// Растянуть рисунок за угол рамки: противоположный угол на месте, точки масштабируются по осям
        /// (через противоположный угол — отражение). proportional (Shift) сохраняет пропорции.
        public static Annotation ScaledStroke(Annotation orig, int h, PointF p, bool proportional)
        {
            var hs = orig.Handles;
            var fixedPt = hs[(h + 2) % 4]; var start = hs[h];
            float w0 = start.X - fixedPt.X, h0 = start.Y - fixedPt.Y;
            bool flatX = Math.Abs(w0) < 1, flatY = Math.Abs(h0) < 1;
            float sx = flatX ? 1 : (p.X - fixedPt.X) / w0;
            float sy = flatY ? 1 : (p.Y - fixedPt.Y) / h0;
            if (proportional || flatX || flatY)
            {
                float k = flatX ? sy : flatY ? sx : Math.Max(Math.Abs(sx), Math.Abs(sy));
                sx = flatX ? Math.Abs(k) : (sx < 0 ? -Math.Abs(k) : Math.Abs(k));
                sy = flatY ? Math.Abs(k) : (sy < 0 ? -Math.Abs(k) : Math.Abs(k));
            }
            var a = orig.Clone();
            a.Points = orig.Points.Select(q => new PointF(fixedPt.X + (q.X - fixedPt.X) * sx, fixedPt.Y + (q.Y - fixedPt.Y) * sy)).ToList();
            return a;
        }

        /// Упорядочить углы фигуры после перетаскивания ручки.
        public void Normalize()
        {
            if (Kind != Kind.Rect && Kind != Kind.Ellipse) return;
            var r = Rect;
            Points = new List<PointF> { new PointF(r.Left, r.Top), new PointF(r.Right, r.Bottom) };
        }
    }

    // MARK: Редактируемый текст (свой простой редактор прямо на холсте)

    public sealed class TextEdit
    {
        public PointF Origin;
        public TextStyle Style;
        public Color Color;
        public float FontSize;
        public string Text = "";
        public int Caret;
        public bool AllSelected;          // после двойного клика весь текст выделен: ввод заменяет его
        public int? EditingIndex;         // индекс правимого существующего текста
        public Color? Cover;              // подложка перевода сохраняется при правке
        public SizeF CoverSize;

        public Annotation ToAnnotation() => new Annotation
        {
            Kind = Kind.Text, Color = Color, Points = new List<PointF> { Origin }, Text = Text, FontSize = FontSize, TextStyle = Style,
            Cover = Cover, CoverSize = CoverSize,
        };

        /// Строка с кареткой и текст этой строки до каретки — для отрисовки каретки.
        public void CaretPosition(out int line, out string prefix)
        {
            var before = Text.Substring(0, Caret);
            var parts = before.Split('\n');
            line = parts.Length - 1;
            prefix = parts[parts.Length - 1];
        }
    }

    // MARK: Редактор: состояние, мышь, клавиатура, история

    public sealed class Editor
    {
        public readonly SizeF PixelSize;
        public readonly float ImgScale;          // пикселей снимка на одну логическую точку (масштаб экрана)

        public List<Annotation> Annotations { get; private set; } = new List<Annotation>();
        readonly List<List<Annotation>> undoStack = new List<List<Annotation>>();
        readonly List<List<Annotation>> redoStack = new List<List<Annotation>>();
        public Annotation Current { get; private set; }

        public event Action Changed;                    // нужно перерисовать холст
        public event Action<float> SelectionSizeChanged; // ползунку: размер выделенного элемента
        public event Action HarmonyChanged;
        public event Action CloseRequested;
        public event Action Beep;

        /// Пикселей снимка на одну логическую точку экрана при текущем масштабе отображения (для допусков попадания).
        public float HitScale = 1;
        public Func<DateTime> Now = () => DateTime.UtcNow;

        int? selected;
        /// Выделенный элемент: его можно двигать, тянуть за ручки, менять ему цвет и размер, удалить.
        public int? Selected
        {
            get => selected;
            private set { selected = value; Changed?.Invoke(); NotifySelectionSize(); }
        }

        void NotifySelectionSize()
        {
            if (selected is int i && i < Annotations.Count) SelectionSizeChanged?.Invoke(Sizes.ValueOf(Annotations[i], ImgScale));
        }

        enum DragMode { None, Draw, Move, Handle }
        DragMode drag = DragMode.None;
        PointF dragLast;
        int dragHandle;
        bool dragSnapshotTaken;
        Annotation dragOrigin;

        public Editor(SizeF pixelSize, float imgScale)
        {
            PixelSize = pixelSize;
            ImgScale = imgScale;
            color = ColorModel.ColorAt(0, 0.7f);
            Harmony = ColorModel.Compound(color);
        }

        Tool tool = Tool.Pen;
        /// Смена инструмента. Если выбрана иконка текста, а выделен (или правится) текст —
        /// он переводится в выбранный вид: без фона, на светлой или на тёмной подложке.
        public Tool Tool
        {
            get => tool;
            set
            {
                tool = value;
                if (value.IsText() && IsEditingText) { TextEdit.Style = value.TextStyle(); TextEdit.Cover = null; TextEdit.CoverSize = SizeF.Empty; Changed?.Invoke(); return; }
                CommitText();
                if (value.IsText()) ApplyToSelected(false, a => { if (a.Kind == Kind.Text) { a.TextStyle = value.TextStyle(); a.Cover = null; a.CoverSize = SizeF.Empty; } });
            }
        }

        float sizeValue = Sizes.Initial;
        /// Значение ползунка размера.
        public float SizeValue
        {
            get => sizeValue;
            set
            {
                sizeValue = value;
                if (IsEditingText) { TextEdit.FontSize = FontSize; Changed?.Invoke(); }
                else ApplyToSelected(true, a => { if (a.Kind == Kind.Text) a.FontSize = FontSize; else a.Width = StrokeWidth(a.Kind); });
            }
        }

        DateTime lastCoalescedUndo = DateTime.MinValue;
        (int index, int depth)? coalesceStamp;

        Color color;
        /// Выбранный базовый цвет. Из него строится гармоничная палитра; новые элементы по очереди получают её цвета.
        public Color Color
        {
            get => color;
            set
            {
                color = value;
                Harmony = ColorModel.Compound(value);
                HarmonyIndex = 0;
                if (IsEditingText) { TextEdit.Color = value; Changed?.Invoke(); }
                else ApplyToSelected(true, a => a.Color = value);
            }
        }

        public List<Color> Harmony { get; private set; }
        int harmonyIndex;
        public int HarmonyIndex { get => harmonyIndex; private set { harmonyIndex = value; HarmonyChanged?.Invoke(); } }
        /// Цвет, который получит следующий новый элемент.
        public Color NextColor => Harmony[HarmonyIndex % Harmony.Count];

        /// Клик по цвету палитры: он станет следующим и перекрасит выделенный элемент.
        public void PickHarmony(int i)
        {
            HarmonyIndex = i;
            if (IsEditingText) { TextEdit.Color = NextColor; Changed?.Invoke(); }
            else ApplyToSelected(false, a => a.Color = NextColor);
        }

        public TextEdit TextEdit { get; private set; }
        public bool IsEditingText => TextEdit != null;

        public float StrokeWidth(Kind kind) => Sizes.Stroke(kind, sizeValue) * ImgScale;
        public float FontSize => Sizes.Font(sizeValue) * ImgScale;

        /// coalesce: частые изменения (движение ползунка) склеиваются в один шаг отмены.
        void ApplyToSelected(bool coalesce, Action<Annotation> change)
        {
            if (!(selected is int i) || i >= Annotations.Count) return;
            var a = Annotations[i].Clone();
            change(a);
            if (a.SameAs(Annotations[i])) return;
            bool sameRun = coalesce && coalesceStamp.HasValue && coalesceStamp.Value.index == i
                           && coalesceStamp.Value.depth == undoStack.Count && (Now() - lastCoalescedUndo).TotalSeconds < 0.8;
            if (!sameRun) PushUndo();
            if (coalesce) { lastCoalescedUndo = Now(); coalesceStamp = (i, undoStack.Count); } else coalesceStamp = null;
            Annotations[i] = a;
            Changed?.Invoke();
        }

        /// Что рисовать на холсте (правимый текст рисуется отдельно, из TextEdit).
        public IEnumerable<Annotation> Visible()
        {
            for (int i = 0; i < Annotations.Count; i++)
                if (!(IsEditingText && TextEdit.EditingIndex == i)) yield return Annotations[i];
            if (Current != null) yield return Current;
        }

        // MARK: Поиск под курсором

        public int? HandleAt(PointF p)
        {
            if (!(selected is int i) || i >= Annotations.Count || IsEditingText) return null;
            float r = 8 * HitScale;
            var hs = Annotations[i].Handles;
            for (int k = 0; k < hs.Count; k++) if (Geo.Dist(hs[k], p) <= r) return k;
            return null;
        }

        public int? ElementAt(PointF p)
        {
            float tol = 5 * HitScale;
            for (int i = Annotations.Count - 1; i >= 0; i--) if (Annotations[i].HitTest(p, tol)) return i;
            return null;
        }

        // MARK: Мышь (координаты — пиксели снимка)

        public void MouseDown(PointF p, int clicks = 1)
        {
            if (IsEditingText) { CommitText(); return; }
            dragSnapshotTaken = false;

            // 1. Ручка выделенного элемента
            if (HandleAt(p) is int h)
            {
                dragOrigin = Annotations[selected.Value].Clone();
                drag = DragMode.Handle; dragHandle = h;
                return;
            }
            // 2. Существующий элемент: выделить и тащить; двойной клик по тексту — править
            if (ElementAt(p) is int i)
            {
                Selected = i;
                if (clicks >= 2 && Annotations[i].Kind == Kind.Text) { EditText(i); return; }
                drag = DragMode.Move; dragLast = p;
                return;
            }
            // 3. Новый элемент текущим инструментом
            Selected = null;
            if (tool.IsText())
            {
                BeginText(p, tool.TextStyle());
                drag = DragMode.None;
            }
            else
            {
                Current = new Annotation { Kind = tool.Kind(), Color = NextColor, Width = StrokeWidth(tool.Kind()) };
                Current.Points.Add(p);
                if (!Current.IsStroke) Current.Points.Add(p);
                drag = DragMode.Draw;
            }
            Changed?.Invoke();
        }

        void SnapshotOnce()
        {
            if (!dragSnapshotTaken) { PushUndo(); dragSnapshotTaken = true; }
        }

        public void MouseDrag(PointF p, bool shift = false)
        {
            switch (drag)
            {
                case DragMode.None:
                    return;
                case DragMode.Draw:
                {
                    var c = Current;
                    if (c == null) return;
                    if (c.IsStroke)
                    {
                        if (Geo.Dist(c.Points[c.Points.Count - 1], p) < 1) return;
                        c.Points.Add(p);
                    }
                    else c.Points[1] = shift ? Constrained(c.Points[0], p, c.Kind) : p;
                    break;
                }
                case DragMode.Move:
                {
                    if (!(selected is int i)) return;
                    SnapshotOnce();
                    Annotations[i].Offset(p.X - dragLast.X, p.Y - dragLast.Y);
                    dragLast = p;
                    break;
                }
                case DragMode.Handle:
                {
                    if (!(selected is int i)) return;
                    SnapshotOnce();
                    var a = Annotations[i];
                    if (a.Kind == Kind.Text && dragOrigin != null)
                        Annotations[i] = Annotation.ScaledText(dragOrigin, dragHandle, p, 6 * ImgScale);
                    else if (a.IsStroke && dragOrigin != null)
                        Annotations[i] = Annotation.ScaledStroke(dragOrigin, dragHandle, p, shift);
                    else
                    {
                        var target = p;
                        if (shift)
                            target = a.IsLineLike ? Constrained(a.Points[1 - dragHandle], p, a.Kind)
                                                  : Constrained(a.Handles[(dragHandle + 2) % 4], p, a.Kind);
                        a.MoveHandle(dragHandle, target);
                    }
                    break;
                }
            }
            Changed?.Invoke();
        }

        public void MouseUp()
        {
            switch (drag)
            {
                case DragMode.Draw:
                {
                    var c = Current;
                    Current = null;
                    if (c == null) break;
                    if (c.IsStroke || Geo.Dist(c.Points[0], c.Points[1]) > 2) Add(c);
                    break;
                }
                case DragMode.Handle:
                    if (selected is int i) Annotations[i].Normalize();
                    dragOrigin = null;
                    NotifySelectionSize();
                    break;
            }
            drag = DragMode.None;
            Changed?.Invoke();
        }

        public bool IsDragging => drag != DragMode.None;

        /// Shift: линии/стрелки — шаг 45°, фигуры — квадрат/круг.
        static PointF Constrained(PointF a, PointF b, Kind kind)
        {
            float dx = b.X - a.X, dy = b.Y - a.Y;
            switch (kind)
            {
                case Kind.Line: case Kind.Arrow: case Kind.ArrowDashed: case Kind.ArrowTapered:
                {
                    double step = Math.PI / 4;
                    double ang = Math.Round(Math.Atan2(dy, dx) / step, MidpointRounding.AwayFromZero) * step;
                    float len = Geo.Hypot(dx, dy);
                    return new PointF(a.X + (float)Math.Cos(ang) * len, a.Y + (float)Math.Sin(ang) * len);
                }
                case Kind.Rect: case Kind.Ellipse:
                {
                    float m = Math.Max(Math.Abs(dx), Math.Abs(dy));
                    return new PointF(a.X + (dx < 0 ? -m : m), a.Y + (dy < 0 ? -m : m));
                }
                default:
                    return b;
            }
        }

        // MARK: Клавиатура

        /// Возвращает true, если клавиша обработана.
        public bool KeyDown(EditorKey key, bool shift = false, bool ctrl = false)
        {
            if (IsEditingText) return TextKey(key, ctrl);
            switch (key)
            {
                case EditorKey.Escape:
                    if (selected != null) Selected = null; else CloseRequested?.Invoke();
                    return true;
                case EditorKey.Delete:
                case EditorKey.Backspace:
                    DeleteSelected();
                    return true;
                case EditorKey.Left: case EditorKey.Right: case EditorKey.Up: case EditorKey.Down:
                    Nudge(key, shift);
                    return true;
            }
            return false;
        }

        void DeleteSelected()
        {
            if (!(selected is int i) || i >= Annotations.Count) { Beep?.Invoke(); return; }
            PushUndo();
            Annotations.RemoveAt(i);
            Selected = null;
        }

        /// Стрелки клавиатуры сдвигают выделенный элемент на 1 точку (с Shift — на 10).
        void Nudge(EditorKey key, bool shift)
        {
            if (!(selected is int i)) return;
            float step = (shift ? 10 : 1) * ImgScale;
            float dx = key == EditorKey.Left ? -step : key == EditorKey.Right ? step : 0;
            float dy = key == EditorKey.Up ? -step : key == EditorKey.Down ? step : 0;
            PushUndo();
            Annotations[i].Offset(dx, dy);
            Changed?.Invoke();
        }

        // MARK: История (снимки состояния: отменяются и рисование, и перемещения, и правки)

        List<Annotation> Snapshot() => Annotations.Select(a => a.Clone()).ToList();

        void PushUndo()
        {
            undoStack.Add(Snapshot());
            if (undoStack.Count > 300) undoStack.RemoveAt(0);
            redoStack.Clear();
        }

        void Add(Annotation a)
        {
            PushUndo();
            Annotations.Add(a);
            Selected = Annotations.Count - 1;
            HarmonyIndex = (HarmonyIndex + 1) % Harmony.Count;   // следующий элемент — следующий цвет палитры
            Changed?.Invoke();
        }

        /// Вставить перевод: под рисунками пользователя, вместо прежнего перевода, одним шагом отмены.
        public void SetTranslations(IEnumerable<Annotation> items)
        {
            CommitText();
            drag = DragMode.None; Current = null; dragOrigin = null;
            PushUndo();
            Annotations = items.Concat(Annotations.Where(a => !a.Cover.HasValue)).ToList();
            Selected = null;
        }

        public void Undo()
        {
            if (IsEditingText) { CancelText(); return; }
            if (undoStack.Count == 0) { Beep?.Invoke(); return; }
            redoStack.Add(Annotations);
            Annotations = undoStack[undoStack.Count - 1];
            undoStack.RemoveAt(undoStack.Count - 1);
            Selected = null;
        }

        public void Redo()
        {
            CommitText();
            if (redoStack.Count == 0) { Beep?.Invoke(); return; }
            undoStack.Add(Annotations);
            Annotations = redoStack[redoStack.Count - 1];
            redoStack.RemoveAt(redoStack.Count - 1);
            Selected = null;
        }

        // MARK: Текст

        void BeginText(PointF p, TextStyle style)
        {
            TextEdit = new TextEdit { Origin = p, Style = style, Color = NextColor, FontSize = FontSize };
            Changed?.Invoke();
        }

        /// Правка уже добавленного текста (двойной клик): весь текст выделен.
        void EditText(int i)
        {
            var a = Annotations[i];
            TextEdit = new TextEdit
            {
                Origin = a.Points[0], Style = a.TextStyle, Color = a.Color, FontSize = a.FontSize,
                Text = a.Text, Caret = a.Text.Length, AllSelected = a.Text.Length > 0, EditingIndex = i,
                Cover = a.Cover, CoverSize = a.CoverSize,
            };
            Changed?.Invoke();
        }

        /// Ввод символов (или вставка) в правимый текст.
        public void TypeText(string s)
        {
            var t = TextEdit;
            if (t == null || string.IsNullOrEmpty(s)) return;
            s = s.Replace("\r\n", "\n").Replace('\r', '\n');
            if (t.AllSelected) { t.Text = ""; t.Caret = 0; t.AllSelected = false; }
            t.Text = t.Text.Insert(t.Caret, s);
            t.Caret += s.Length;
            Changed?.Invoke();
        }

        bool TextKey(EditorKey key, bool ctrl)
        {
            var t = TextEdit;
            switch (key)
            {
                case EditorKey.Escape:
                    CommitText(); return true;
                case EditorKey.Enter:
                    if (ctrl) CommitText(); else TypeText("\n");
                    return true;
                case EditorKey.Backspace:
                case EditorKey.Delete:
                    if (t.AllSelected) { t.Text = ""; t.Caret = 0; t.AllSelected = false; }
                    else if (key == EditorKey.Backspace && t.Caret > 0) { t.Text = t.Text.Remove(t.Caret - 1, 1); t.Caret--; }
                    else if (key == EditorKey.Delete && t.Caret < t.Text.Length) t.Text = t.Text.Remove(t.Caret, 1);
                    break;
                case EditorKey.Left:
                case EditorKey.Right:
                    if (t.AllSelected) { t.AllSelected = false; t.Caret = key == EditorKey.Left ? 0 : t.Text.Length; }
                    else t.Caret = Math.Max(0, Math.Min(t.Text.Length, t.Caret + (key == EditorKey.Left ? -1 : 1)));
                    break;
                case EditorKey.Home:
                case EditorKey.End:
                {
                    t.AllSelected = false;
                    int start = t.Caret == 0 ? 0 : t.Text.LastIndexOf('\n', t.Caret - 1) + 1;
                    int end = t.Text.IndexOf('\n', t.Caret); if (end < 0) end = t.Text.Length;
                    t.Caret = key == EditorKey.Home ? start : end;
                    break;
                }
                case EditorKey.Up:
                case EditorKey.Down:
                {
                    t.AllSelected = false;
                    var lines = t.Text.Split('\n');
                    t.CaretPosition(out var line, out var prefix);
                    int target = line + (key == EditorKey.Up ? -1 : 1);
                    if (target < 0) { t.Caret = 0; break; }
                    if (target >= lines.Length) { t.Caret = t.Text.Length; break; }
                    int pos = 0;
                    for (int k = 0; k < target; k++) pos += lines[k].Length + 1;
                    t.Caret = pos + Math.Min(prefix.Length, lines[target].Length);
                    break;
                }
            }
            Changed?.Invoke();
            return true;
        }

        /// Ctrl+A во время ввода: выделить весь текст.
        public void SelectAllText()
        {
            if (TextEdit == null || TextEdit.Text.Length == 0) return;
            TextEdit.AllSelected = true;
            TextEdit.Caret = TextEdit.Text.Length;
            Changed?.Invoke();
        }

        public void CommitText()
        {
            var t = TextEdit;
            if (t == null) return;
            TextEdit = null;
            bool empty = t.Text.Trim().Length == 0;
            var n = t.ToAnnotation();
            if (t.EditingIndex is int i && i < Annotations.Count)
            {
                if (empty) { PushUndo(); Annotations.RemoveAt(i); Selected = null; }
                else
                {
                    if (!n.SameAs(Annotations[i])) { PushUndo(); Annotations[i] = n; }
                    Selected = i;
                }
            }
            else if (!empty) Add(n);
            Changed?.Invoke();
        }

        public void CancelText()
        {
            TextEdit = null;
            Changed?.Invoke();
        }

        // Для тестов
        public void AddForTest(Annotation a) => Add(a);
        public void SelectForTest(int? i) => Selected = i;
    }
}
