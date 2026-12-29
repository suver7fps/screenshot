// Скриншотер для Windows — системные вызовы, тема, отрисовка элементов и иконок (GDI+).
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace Shot
{
    static class Native
    {
        public const int WM_HOTKEY = 0x0312, WM_DPICHANGED = 0x02E0;
        public const uint MOD_SHIFT = 0x4, MOD_CONTROL = 0x2, MOD_NOREPEAT = 0x4000;
        public const uint VK_SNAPSHOT = 0x2C;

        [DllImport("user32.dll", SetLastError = true)] public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint mods, uint vk);
        [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hWnd, int id);
        [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr value);
        [DllImport("shcore.dll")] static extern int SetProcessDpiAwareness(int value);
        [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
        [DllImport("user32.dll")] static extern IntPtr MonitorFromPoint(Point pt, uint flags);
        [DllImport("shcore.dll")] static extern int GetDpiForMonitor(IntPtr hmon, int type, out uint dpiX, out uint dpiY);
        [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
        [DllImport("shell32.dll")] static extern int SHGetKnownFolderPath([MarshalAs(UnmanagedType.LPStruct)] Guid id, uint flags, IntPtr token, out IntPtr path);
        [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
        [DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int processId);

        /// Процесс сам учитывает масштаб каждого монитора: все координаты — физические пиксели.
        public static void EnableDpiAwareness()
        {
            try { if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return; } catch { }   // Per-Monitor v2 (Windows 10 1703+)
            try { if (SetProcessDpiAwareness(2) == 0) return; } catch { }
            try { SetProcessDPIAware(); } catch { }
        }

        /// Масштаб монитора в точке (1 = 100%, 1.5 = 150%).
        public static float ScaleAt(Point p)
        {
            try
            {
                var mon = MonitorFromPoint(p, 2);
                if (GetDpiForMonitor(mon, 0, out var x, out _) == 0 && x > 0) return x / 96f;
            }
            catch { }
            using (var g = Graphics.FromHwnd(IntPtr.Zero)) return g.DpiX / 96f;
        }

        public static void DarkTitleBar(IntPtr hwnd, bool dark)
        {
            int v = dark ? 1 : 0;
            try { DwmSetWindowAttribute(hwnd, 20, ref v, 4); } catch { }
        }

        public static string DownloadsFolder()
        {
            try
            {
                if (SHGetKnownFolderPath(new Guid("374DE290-123F-4565-9164-39C4925E467B"), 0, IntPtr.Zero, out var p) == 0)
                {
                    var s = Marshal.PtrToStringUni(p);
                    Marshal.FreeCoTaskMem(p);
                    if (!string.IsNullOrEmpty(s)) return s;
                }
            }
            catch { }
            return System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
        }
    }

    /// Цвета в духе «Параметров» Windows 11: светлая и тёмная тема, системный акцентный цвет.
    sealed class Theme
    {
        public bool Dark;
        public Color Window, Panel, Text, Secondary, Hover, Separator, Accent;

        public static Theme Current()
        {
            bool dark = false;
            try
            {
                using (var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))
                    dark = k?.GetValue("AppsUseLightTheme") is int v && v == 0;
            }
            catch { }
            var accent = Color.FromArgb(0, 103, 192);
            try
            {
                using (var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\DWM"))
                    if (k?.GetValue("AccentColor") is int a)
                        accent = Color.FromArgb(a & 0xff, (a >> 8) & 0xff, (a >> 16) & 0xff);
            }
            catch { }
            return dark
                ? new Theme { Dark = true, Window = Color.FromArgb(32, 32, 32), Panel = Color.FromArgb(44, 44, 44), Text = Color.FromArgb(240, 240, 240),
                              Secondary = Color.FromArgb(190, 190, 190), Hover = Color.FromArgb(22, 255, 255, 255),
                              Separator = Color.FromArgb(40, 255, 255, 255), Accent = Lighten(accent) }
                : new Theme { Dark = false, Window = Color.FromArgb(243, 243, 243), Panel = Color.FromArgb(233, 233, 233), Text = Color.FromArgb(28, 28, 28),
                              Secondary = Color.FromArgb(92, 92, 92), Hover = Color.FromArgb(15, 0, 0, 0),
                              Separator = Color.FromArgb(30, 0, 0, 0), Accent = accent };
        }

        static Color Lighten(Color c) => Color.FromArgb((c.R + 255) / 2, (c.G + 255) / 2, (c.B + 255) / 2);
    }

    /// Измерение текста шрифтом редактора (тот же, которым он рисуется).
    sealed class GdiMeasurer : ITextMeasurer
    {
        readonly Bitmap bmp = new Bitmap(1, 1);
        readonly Graphics g;
        public GdiMeasurer() { g = Graphics.FromImage(bmp); g.TextRenderingHint = TextRenderingHint.AntiAlias; }

        public SizeF Measure(string text, float fontSize)
        {
            var f = Render.Font(fontSize);
            float lh = f.GetHeight(g);
            var lines = text.Split('\n');
            float w = 0;
            foreach (var l in lines) if (l.Length > 0) w = Math.Max(w, g.MeasureString(l, f, PointF.Empty, Render.TextFormat).Width);
            return new SizeF(w, lh * lines.Length);
        }

        public float LineHeight(float fontSize) => Render.Font(fontSize).GetHeight(g);
        public float Width(string s, float fontSize) => s.Length == 0 ? 0 : g.MeasureString(s, Render.Font(fontSize), PointF.Empty, Render.TextFormat).Width;
    }

    static class Render
    {
        public static readonly StringFormat TextFormat = MakeFormat();
        static StringFormat MakeFormat()
        {
            var f = (StringFormat)StringFormat.GenericTypographic.Clone();
            f.FormatFlags |= StringFormatFlags.MeasureTrailingSpaces | StringFormatFlags.NoWrap;
            return f;
        }

        static readonly Dictionary<int, Font> fonts = new Dictionary<int, Font>();
        static FontFamily family;

        /// Шрифт текста элементов: Segoe UI Semibold, размер в пикселях снимка.
        public static Font Font(float px)
        {
            int key = (int)Math.Round(px * 100);
            if (fonts.TryGetValue(key, out var f)) return f;
            if (family == null)
            {
                try { family = new FontFamily("Segoe UI Semibold"); }
                catch { family = new FontFamily("Segoe UI"); }
            }
            f = new Font(family, Math.Max(1, px), family.Name == "Segoe UI" ? FontStyle.Bold : FontStyle.Regular, GraphicsUnit.Pixel);
            if (fonts.Count > 200) fonts.Clear();
            fonts[key] = f;
            return f;
        }

        public static void Setup(Graphics g)
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.TextRenderingHint = TextRenderingHint.AntiAlias;
        }

        public static GraphicsPath RoundRect(RectangleF r, float rad)
        {
            var p = new GraphicsPath();
            rad = Math.Min(rad, Math.Min(r.Width, r.Height) / 2);
            if (rad <= 0.5f) { p.AddRectangle(r); return p; }
            float d = rad * 2;
            p.AddArc(r.X, r.Y, d, d, 180, 90);
            p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            p.CloseFigure();
            return p;
        }

        static Pen RoundPen(Color c, float w) =>
            new Pen(c, w) { StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round };

        /// Рисует элемент в координатах снимка.
        public static void Draw(Graphics g, Annotation a)
        {
            if (a.Points.Count == 0) return;
            switch (a.Kind)
            {
                case Kind.Pen:
                case Kind.Marker:
                {
                    var c = a.Kind == Kind.Marker ? Color.FromArgb(102, a.Color) : a.Color;
                    var pts = a.Points;
                    bool dot = pts.TrueForAll(p => Geo.Dist(p, pts[0]) < 0.5f);
                    if (dot)
                    {
                        using (var b = new SolidBrush(c))
                            g.FillEllipse(b, pts[0].X - a.Width / 2, pts[0].Y - a.Width / 2, a.Width, a.Width);
                        break;
                    }
                    using (var path = new GraphicsPath())
                    using (var pen = RoundPen(c, a.Width))
                    {
                        var cur = pts[0];
                        if (pts.Count < 3) path.AddLine(pts[0], pts[pts.Count - 1]);
                        else
                        {
                            for (int i = 1; i < pts.Count - 1; i++)
                            {
                                var mid = new PointF((pts[i].X + pts[i + 1].X) / 2, (pts[i].Y + pts[i + 1].Y) / 2);
                                path.AddBezier(cur, pts[i], pts[i], mid);
                                cur = mid;
                            }
                            path.AddLine(cur, pts[pts.Count - 1]);
                        }
                        g.DrawPath(pen, path);
                    }
                    break;
                }
                case Kind.Line:
                    using (var pen = RoundPen(a.Color, a.Width)) g.DrawLine(pen, a.Points[0], a.Points[1]);
                    break;
                case Kind.Arrow:
                    DrawArrow(g, a, false);
                    break;
                case Kind.ArrowDashed:
                    DrawArrow(g, a, true);
                    break;
                case Kind.ArrowTapered:
                    DrawTaperedArrow(g, a);
                    break;
                case Kind.Rect:
                {
                    var r = a.Rect;
                    using (var pen = new Pen(a.Color, a.Width) { LineJoin = LineJoin.Round })
                        g.DrawRectangle(pen, r.X, r.Y, r.Width, r.Height);
                    break;
                }
                case Kind.Ellipse:
                {
                    var r = a.Rect;
                    using (var pen = new Pen(a.Color, a.Width)) g.DrawEllipse(pen, r);
                    break;
                }
                case Kind.Text:
                    DrawText(g, a);
                    break;
            }
        }

        static void DrawArrow(Graphics g, Annotation an, bool dashed)
        {
            PointF a = an.Points[0], b = an.Points[1];
            float dx = b.X - a.X, dy = b.Y - a.Y, len = Geo.Hypot(dx, dy);
            if (len <= 0.5f) return;
            float ux = dx / len, uy = dy / len, w = an.Width;
            float headLen = Math.Min(len, w * 3.5f + 8), halfW = headLen * 0.55f;
            var bs = new PointF(b.X - ux * headLen, b.Y - uy * headLen);
            using (var shaft = new Pen(an.Color, w))
            {
                if (dashed)
                {
                    shaft.StartCap = shaft.EndCap = LineCap.Flat;
                    shaft.DashCap = DashCap.Flat;
                    shaft.DashPattern = new[] { 2.4f, 1.6f };   // в долях толщины
                }
                else { shaft.StartCap = shaft.EndCap = LineCap.Round; }
                g.DrawLine(shaft, a, new PointF(bs.X + ux, bs.Y + uy));
            }
            var head = new[] { b, new PointF(bs.X - uy * halfW, bs.Y + ux * halfW), new PointF(bs.X + uy * halfW, bs.Y - ux * halfW) };
            using (var br = new SolidBrush(an.Color)) g.FillPolygon(br, head);
            using (var pen = new Pen(an.Color, Math.Max(1, w / 3)) { LineJoin = LineJoin.Round }) g.DrawPolygon(pen, head);
        }

        /// Стрелка-клин: от тонкого начала толщина плавно растёт к острию.
        static void DrawTaperedArrow(Graphics g, Annotation an)
        {
            PointF a = an.Points[0], b = an.Points[1];
            float dx = b.X - a.X, dy = b.Y - a.Y, len = Geo.Hypot(dx, dy);
            if (len <= 0.5f) return;
            float ux = dx / len, uy = dy / len, nx = -uy, ny = ux, w = an.Width;
            float headLen = Math.Min(len * 0.6f, w * 4.2f + 10), headHalf = headLen * 0.62f;
            float startHalf = Math.Max(0.5f, w * 0.12f), baseHalf = w * 0.95f;
            var bs = new PointF(b.X - ux * headLen, b.Y - uy * headLen);
            PointF Pt(PointF p, float k) => new PointF(p.X + nx * k, p.Y + ny * k);
            var poly = new[] { Pt(a, startHalf), Pt(bs, baseHalf), Pt(bs, headHalf), b, Pt(bs, -headHalf), Pt(bs, -baseHalf), Pt(a, -startHalf) };
            using (var br = new SolidBrush(an.Color)) g.FillPolygon(br, poly);
            using (var pen = new Pen(an.Color, Math.Max(1, w / 4)) { LineJoin = LineJoin.Round }) g.DrawPolygon(pen, poly);
        }

        static void DrawText(Graphics g, Annotation a)
        {
            var frame = a.TextFrame;
            var fill = a.Fill;
            float pad = a.Pad;
            if (fill.HasValue)
                using (var p = RoundRect(frame, pad))
                using (var b = new SolidBrush(fill.Value)) g.FillPath(b, p);
            var font = Font(a.FontSize);
            float lh = font.GetHeight(g);
            var lines = a.Text.Split('\n');
            using (var b = new SolidBrush(a.Color))
                for (int i = 0; i < lines.Length; i++)
                    if (lines[i].Length > 0) g.DrawString(lines[i], font, b, a.Points[0].X + pad, a.Points[0].Y + pad + i * lh, TextFormat);
        }
    }

    /// Иконки панели: рисуются вручную в квадрате 20×20 логических точек.
    static class Icons
    {
        public delegate void Painter(Graphics g, RectangleF box, Color c, Color bg);

        static PointF L(RectangleF box, float x, float y) => new PointF(box.X + x * box.Width / 20, box.Y + y * box.Height / 20);
        static float K(RectangleF box) => box.Width / 20;
        static Pen P(RectangleF box, Color c, float w = 1.5f) =>
            new Pen(c, w * K(box)) { StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round };

        public static Painter For(Tool t)
        {
            switch (t)
            {
                case Tool.Pen: return Pencil;
                case Tool.Marker: return Marker;
                case Tool.Arrow: return Arrow;
                case Tool.ArrowDashed: return ArrowDashed;
                case Tool.ArrowTapered: return ArrowTapered;
                case Tool.Line: return Line;
                case Tool.Rect: return RectIcon;
                case Tool.Ellipse: return EllipseIcon;
                case Tool.Text: return TextPlain;
                case Tool.TextLight: return TextLight;
                default: return TextDark;
            }
        }

        static void Pencil(Graphics g, RectangleF b, Color c, Color bg)
        {
            const float s = 0.7071f;
            PointF At(float along, float side) => L(b, 4 + along * s + side * s, 16 - along * s + side * s);
            using (var pen = P(b, c, 1.4f))
            {
                g.DrawPolygon(pen, new[] { At(0, 0), At(3.6f, 2.1f), At(15, 2.1f), At(15, -2.1f), At(3.6f, -2.1f) });
                g.DrawLine(pen, At(12, 2.1f), At(12, -2.1f));
            }
        }

        static void Marker(Graphics g, RectangleF b, Color c, Color bg)
        {
            using (var pen = P(b, Color.FromArgb(120, c), 4.5f))
                g.DrawBezier(pen, L(b, 3.5f, 13), L(b, 8, 4), L(b, 11, 18), L(b, 16.5f, 7));
            using (var pen = P(b, c, 1.2f))
                g.DrawBezier(pen, L(b, 3.5f, 13), L(b, 8, 4), L(b, 11, 18), L(b, 16.5f, 7));
        }

        static void Arrow(Graphics g, RectangleF b, Color c, Color bg)
        {
            using (var pen = P(b, c, 1.6f))
            {
                g.DrawLine(pen, L(b, 4.5f, 15.5f), L(b, 15, 5));
                g.DrawLines(pen, new[] { L(b, 8.5f, 5), L(b, 15, 5), L(b, 15, 11.5f) });
            }
        }

        static void ArrowDashed(Graphics g, RectangleF b, Color c, Color bg)
        {
            using (var pen = new Pen(c, 1.5f * K(b)) { DashPattern = new[] { 1.7f, 1.35f } })
                g.DrawLine(pen, L(b, 4.5f, 15.5f), L(b, 12.5f, 7.5f));
            using (var pen = P(b, c, 1.5f))
                g.DrawLines(pen, new[] { L(b, 8.5f, 4.5f), L(b, 15.5f, 4.5f), L(b, 15.5f, 11.5f) });
        }

        static void ArrowTapered(Graphics g, RectangleF b, Color c, Color bg)
        {
            var poly = new[] { L(b, 4.2f, 15.2f), L(b, 11.2f, 10.4f), L(b, 9.2f, 6.6f), L(b, 15.5f, 4.5f),
                               L(b, 13.4f, 10.8f), L(b, 9.6f, 8.8f), L(b, 4.8f, 15.8f) };
            using (var br = new SolidBrush(c)) g.FillPolygon(br, poly);
            using (var pen = P(b, c, 0.6f)) g.DrawPolygon(pen, poly);
        }

        static void Line(Graphics g, RectangleF b, Color c, Color bg)
        {
            using (var pen = P(b, c, 1.6f)) g.DrawLine(pen, L(b, 4.5f, 15.5f), L(b, 15.5f, 4.5f));
        }

        static void RectIcon(Graphics g, RectangleF b, Color c, Color bg)
        {
            var tl = L(b, 3, 5);
            using (var path = Render.RoundRect(new RectangleF(tl.X, tl.Y, 14 * K(b), 10 * K(b)), 1.5f * K(b)))
            using (var pen = P(b, c, 1.5f)) g.DrawPath(pen, path);
        }

        static void EllipseIcon(Graphics g, RectangleF b, Color c, Color bg)
        {
            var tl = L(b, 3.5f, 3.5f);
            using (var pen = P(b, c, 1.5f)) g.DrawEllipse(pen, tl.X, tl.Y, 13 * K(b), 13 * K(b));
        }

        static void Letters(Graphics g, RectangleF b, string s, float size, Color c)
        {
            using (var f = new Font("Segoe UI", size * K(b), FontStyle.Bold, GraphicsUnit.Pixel))
            using (var br = new SolidBrush(c))
            using (var sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center })
                g.DrawString(s, f, br, new RectangleF(b.X - b.Width, b.Y + 0.5f * K(b), b.Width * 3, b.Height), sf);
        }

        static void TextPlain(Graphics g, RectangleF b, Color c, Color bg) => Letters(g, b, "Aa", 12, c);

        static void TextLight(Graphics g, RectangleF b, Color c, Color bg)
        {
            var tl = L(b, 2.5f, 3);
            using (var path = Render.RoundRect(new RectangleF(tl.X, tl.Y, 15 * K(b), 14 * K(b)), 3.5f * K(b)))
            using (var pen = P(b, c, 1.3f)) g.DrawPath(pen, path);
            Letters(g, b, "A", 10.5f, c);
        }

        static void TextDark(Graphics g, RectangleF b, Color c, Color bg)
        {
            var tl = L(b, 2.5f, 3);
            using (var path = Render.RoundRect(new RectangleF(tl.X, tl.Y, 15 * K(b), 14 * K(b)), 3.5f * K(b)))
            using (var br = new SolidBrush(c)) g.FillPath(br, path);
            Letters(g, b, "A", 10.5f, bg);
        }

        public static void Undo(Graphics g, RectangleF b, Color c, Color bg)
        {
            using (var pen = P(b, c, 1.5f))
            {
                var tl = L(b, 4.5f, 6);
                g.DrawArc(pen, tl.X, tl.Y, 11 * K(b), 10 * K(b), 180, 180);
                g.DrawLine(pen, L(b, 15.5f, 11), L(b, 15.5f, 15));
                g.DrawLines(pen, new[] { L(b, 2, 8.5f), L(b, 4.5f, 11.3f), L(b, 7.4f, 9.2f) });
            }
        }

        public static void Redo(Graphics g, RectangleF b, Color c, Color bg)
        {
            using (var pen = P(b, c, 1.5f))
            {
                var tl = L(b, 4.5f, 6);
                g.DrawArc(pen, tl.X, tl.Y, 11 * K(b), 10 * K(b), 180, 180);
                g.DrawLine(pen, L(b, 4.5f, 11), L(b, 4.5f, 15));
                g.DrawLines(pen, new[] { L(b, 18, 8.5f), L(b, 15.5f, 11.3f), L(b, 12.6f, 9.2f) });
            }
        }

        public static void Copy(Graphics g, RectangleF b, Color c, Color bg)
        {
            float k = K(b);
            var back = L(b, 7, 2.5f); var front = L(b, 3, 6);
            using (var pen = P(b, c, 1.4f))
            {
                using (var p1 = Render.RoundRect(new RectangleF(back.X, back.Y, 10 * k, 11.5f * k), 2 * k)) g.DrawPath(pen, p1);
                using (var p2 = Render.RoundRect(new RectangleF(front.X, front.Y, 10 * k, 11.5f * k), 2 * k))
                using (var br = new SolidBrush(bg)) { g.FillPath(br, p2); g.DrawPath(pen, p2); }
            }
        }

        /// Две буквы и стрелка между ними: перевод.
        public static void Translate(Graphics g, RectangleF b, Color c, Color bg)
        {
            float k = K(b);
            Letters(g, new RectangleF(b.X - 5 * k, b.Y - 3.5f * k, b.Width, b.Height), "A", 11, c);
            Letters(g, new RectangleF(b.X + 5 * k, b.Y + 3.5f * k, b.Width, b.Height), "Я", 11, c);
            using (var pen = P(b, c, 1.3f))
            {
                g.DrawLines(pen, new[] { L(b, 12, 3.5f), L(b, 16, 3.5f), L(b, 16, 7) });
                g.DrawLines(pen, new[] { L(b, 8, 16.5f), L(b, 4, 16.5f), L(b, 4, 13) });
            }
        }

        /// Квадрат со стрелкой наружу: откроется браузер.
        public static void External(Graphics g, RectangleF b, Color c, Color bg)
        {
            using (var pen = P(b, c, 1.5f))
            {
                g.DrawLines(pen, new[] { L(b, 8.5f, 4.5f), L(b, 3.5f, 4.5f), L(b, 3.5f, 16.5f), L(b, 15.5f, 16.5f), L(b, 15.5f, 11.5f) });
                g.DrawLine(pen, L(b, 9, 11), L(b, 16.5f, 3.5f));
                g.DrawLines(pen, new[] { L(b, 12, 3.5f), L(b, 16.5f, 3.5f), L(b, 16.5f, 8) });
            }
        }

        public static void Save(Graphics g, RectangleF b, Color c, Color bg)
        {
            using (var pen = P(b, c, 1.5f))
            {
                g.DrawLine(pen, L(b, 10, 3), L(b, 10, 12));
                g.DrawLines(pen, new[] { L(b, 6.5f, 8.5f), L(b, 10, 12), L(b, 13.5f, 8.5f) });
                g.DrawLines(pen, new[] { L(b, 3.5f, 12), L(b, 3.5f, 16.5f), L(b, 16.5f, 16.5f), L(b, 16.5f, 12) });
            }
        }

        public static Painter Dot(float d) => (g, b, c, bg) =>
        {
            float k = K(b);
            using (var br = new SolidBrush(c)) g.FillEllipse(br, b.X + (10 - d / 2) * k, b.Y + (10 - d / 2) * k, d * k, d * k);
        };
    }
}
