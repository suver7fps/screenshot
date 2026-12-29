// Скриншотер для Windows — окно редактора: панели с плоскими кнопками, холст, копирование и сохранение.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Media;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace Shot
{
    // MARK: Лёгкие «виджеты», которые рисует одна панель (без системных рамок и подложек)

    abstract class Widget
    {
        public Rectangle Bounds;
        public string Tip;
        public bool Hover;
        public Bar Host;
        public abstract void Paint(Graphics g, Theme t, float s);
        public virtual void Down(Point p) { }
        public virtual void Drag(Point p) { }
        public virtual void Up(Point p) { }
        public void Invalidate() => Host?.Invalidate(Rectangle.Inflate(Bounds, 4, 4));
    }

    /// Плоская кнопка: без рамки, при наведении — едва заметный фон, выбранная — мягкий акцентный фон.
    sealed class FlatButton : Widget
    {
        public Icons.Painter Icon;
        public string Label;
        public bool Chosen;
        public bool Primary;          // кнопка с подписью — цвет основного текста
        public Action OnClick;
        bool pressed;

        public override void Paint(Graphics g, Theme t, float s)
        {
            Color? fill = Chosen ? Color.FromArgb(40, t.Accent) : (Hover ? t.Hover : (Color?)null);
            if (pressed && !Chosen) fill = Color.FromArgb(t.Hover.A * 2, t.Hover);
            if (fill.HasValue)
                using (var p = Render.RoundRect(Bounds, 6 * s))
                using (var b = new SolidBrush(fill.Value)) g.FillPath(b, p);
            var fg = Chosen ? t.Accent : Primary ? t.Text : t.Secondary;
            float icon = 20 * s;
            if (string.IsNullOrEmpty(Label))
            {
                Icon?.Invoke(g, new RectangleF(Bounds.X + (Bounds.Width - icon) / 2, Bounds.Y + (Bounds.Height - icon) / 2, icon, icon), fg, t.Window);
                return;
            }
            using (var f = UiFont(s))
            {
                var ts = g.MeasureString(Label, f);
                float total = icon + 6 * s + ts.Width;
                float x = Bounds.X + (Bounds.Width - total) / 2;
                Icon?.Invoke(g, new RectangleF(x, Bounds.Y + (Bounds.Height - icon) / 2, icon, icon), fg, t.Window);
                using (var b = new SolidBrush(fg))
                    g.DrawString(Label, f, b, x + icon + 6 * s, Bounds.Y + (Bounds.Height - ts.Height) / 2);
            }
        }

        public static Font UiFont(float s) => new Font("Segoe UI", 13 * s, FontStyle.Regular, GraphicsUnit.Pixel);

        public override void Down(Point p) { pressed = true; Invalidate(); }
        public override void Up(Point p)
        {
            pressed = false; Invalidate();
            if (Bounds.Contains(p)) OnClick?.Invoke();
        }
    }

    sealed class Separator : Widget
    {
        public override void Paint(Graphics g, Theme t, float s)
        {
            using (var b = new SolidBrush(t.Separator))
                g.FillRectangle(b, Bounds.X + Bounds.Width / 2f - 0.5f * s, Bounds.Y + Bounds.Height / 2f - 10 * s, Math.Max(1, s), 20 * s);
        }
    }

    sealed class IconView : Widget
    {
        public Icons.Painter Icon;
        public override void Paint(Graphics g, Theme t, float s) => Icon(g, Bounds, t.Secondary, t.Window);
    }

    /// Ползунок размера.
    sealed class Slider : Widget
    {
        public float Min = Sizes.MinValue, Max = Sizes.MaxValue, Value = Sizes.Initial;
        public Action<float> OnChange;
        float S => Host?.Scale ?? 1;

        public override void Paint(Graphics g, Theme t, float s)
        {
            float inset = 8 * s, cy = Bounds.Y + Bounds.Height / 2f;
            float x0 = Bounds.X + inset, x1 = Bounds.Right - inset;
            float kx = x0 + (Value - Min) / (Max - Min) * (x1 - x0);
            using (var p = Render.RoundRect(new RectangleF(x0, cy - 2 * s, x1 - x0, 4 * s), 2 * s))
            using (var b = new SolidBrush(t.Separator)) g.FillPath(b, p);
            using (var p = Render.RoundRect(new RectangleF(x0, cy - 2 * s, kx - x0, 4 * s), 2 * s))
            using (var b = new SolidBrush(t.Accent)) g.FillPath(b, p);
            float r = 9 * s;
            using (var b = new SolidBrush(Color.FromArgb(40, 0, 0, 0))) g.FillEllipse(b, kx - r, cy - r + 1 * s, 2 * r, 2 * r);
            using (var b = new SolidBrush(t.Dark ? Color.FromArgb(69, 69, 69) : Color.White)) g.FillEllipse(b, kx - r, cy - r, 2 * r, 2 * r);
            using (var b = new SolidBrush(t.Accent)) g.FillEllipse(b, kx - r * 0.45f, cy - r * 0.45f, r * 0.9f, r * 0.9f);
        }

        void Set(Point p)
        {
            float inset = 8 * S;
            float v = Min + (p.X - Bounds.X - inset) / (Bounds.Width - 2 * inset) * (Max - Min);
            Value = Geo.Clamp(v, Min, Max);
            Invalidate();
            OnChange?.Invoke(Value);
        }
        public override void Down(Point p) => Set(p);
        public override void Drag(Point p) => Set(p);
    }

    /// Полоса-градиент с ручкой (оттенок или яркость).
    sealed class GradientStrip : Widget
    {
        public Func<float, Color> ColorAt;
        public float Value;
        public Action<float> OnChange;
        float S => Host?.Scale ?? 1;

        public override void Paint(Graphics g, Theme t, float s)
        {
            var track = new RectangleF(Bounds.X, Bounds.Y + (Bounds.Height - 10 * s) / 2, Bounds.Width, 10 * s);
            const int n = 24;
            using (var path = Render.RoundRect(track, 4 * s))
            using (var br = new LinearGradientBrush(new RectangleF(track.X - 1, track.Y, track.Width + 2, track.Height), Color.Black, Color.White, 0f))
            {
                var blend = new ColorBlend(n + 1);
                for (int i = 0; i <= n; i++) { blend.Colors[i] = ColorAt(i / (float)n); blend.Positions[i] = i / (float)n; }
                br.InterpolationColors = blend;
                g.FillPath(br, path);
                using (var pen = new Pen(Color.FromArgb(30, 0, 0, 0), Math.Max(1, 0.5f * s))) g.DrawPath(pen, path);
            }
            float inset = 6 * s, x = Bounds.X + inset + Value * (Bounds.Width - 2 * inset), cy = Bounds.Y + Bounds.Height / 2f;
            var knob = new RectangleF(x - 6 * s, cy - 7 * s, 12 * s, 14 * s);
            using (var shadow = Render.RoundRect(new RectangleF(knob.X, knob.Y + 1 * s, knob.Width, knob.Height), 4 * s))
            using (var b = new SolidBrush(Color.FromArgb(60, 0, 0, 0))) g.FillPath(b, shadow);
            using (var p = Render.RoundRect(knob, 4 * s))
            using (var b = new SolidBrush(ColorAt(Value)))
            using (var pen = new Pen(Color.White, 2 * s)) { g.FillPath(b, p); g.DrawPath(pen, p); }
        }

        void Set(Point p)
        {
            float inset = 6 * S;
            Value = Geo.Clamp((p.X - Bounds.X - inset) / (Bounds.Width - 2 * inset), 0, 1);
            Invalidate();
            OnChange?.Invoke(Value);
        }
        public override void Down(Point p) => Set(p);
        public override void Drag(Point p) => Set(p);
    }

    /// Пять гармоничных цветов; следующий для нового элемента отмечен рамкой. Клик — выбрать.
    sealed class HarmonySwatches : Widget
    {
        public List<Color> Colors = new List<Color>();
        public int NextIndex;
        public Action<int> OnPick;
        float S => Host?.Scale ?? 1;

        public override void Paint(Graphics g, Theme t, float s)
        {
            float cell = 20 * s, gap = 4 * s;
            for (int i = 0; i < Colors.Count; i++)
            {
                var r = new RectangleF(Bounds.X + 2 * s + i * (cell + gap), Bounds.Y + (Bounds.Height - cell) / 2, cell, cell);
                using (var p = Render.RoundRect(RectangleF.Inflate(r, -2 * s, -2 * s), 4 * s))
                using (var b = new SolidBrush(Colors[i]))
                using (var pen = new Pen(Color.FromArgb(40, 0, 0, 0), Math.Max(1, 0.5f * s))) { g.FillPath(b, p); g.DrawPath(pen, p); }
                if (i == NextIndex)
                    using (var p = Render.RoundRect(RectangleF.Inflate(r, -0.5f * s, -0.5f * s), 5.5f * s))
                    using (var pen = new Pen(t.Accent, 1.5f * s)) g.DrawPath(pen, p);
            }
        }

        public override void Down(Point p)
        {
            int i = (int)((p.X - Bounds.X - 2 * S) / (24 * S));
            if (i >= 0 && i < Colors.Count) OnPick?.Invoke(i);
        }
    }

    /// Панель, на которой лежат виджеты.
    sealed class Bar : Control
    {
        public readonly List<Widget> Items = new List<Widget>();
        public Theme Theme;
        public new float Scale = 1;
        readonly ToolTip tip = new ToolTip { InitialDelay = 600, ReshowDelay = 200 };
        Widget hover, pressed;

        public Bar()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        }

        public T Add<T>(T w) where T : Widget { w.Host = this; Items.Add(w); return w; }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.Clear(Theme.Window);
            Render.Setup(g);
            foreach (var w in Items)
                if (w.Bounds.IntersectsWith(e.ClipRectangle)) w.Paint(g, Theme, Scale);
        }

        Widget At(Point p) => Items.LastOrDefault(w => w.Bounds.Contains(p) && !(w is Separator) && !(w is IconView));

        protected override void OnMouseMove(MouseEventArgs e)
        {
            if (pressed != null) { pressed.Drag(e.Location); return; }
            var w = At(e.Location);
            if (w == hover) return;
            if (hover != null) { hover.Hover = false; hover.Invalidate(); }
            hover = w;
            if (w != null) { w.Hover = true; w.Invalidate(); }
            tip.SetToolTip(this, w?.Tip ?? "");
        }

        protected override void OnMouseLeave(EventArgs e)
        {
            if (hover != null) { hover.Hover = false; hover.Invalidate(); hover = null; }
            tip.SetToolTip(this, "");
        }

        protected override void OnMouseDown(MouseEventArgs e)
        {
            if (e.Button != MouseButtons.Left) return;
            pressed = At(e.Location);
            pressed?.Down(e.Location);
        }

        protected override void OnMouseUp(MouseEventArgs e)
        {
            var w = pressed; pressed = null;
            w?.Up(e.Location);
        }

        protected override void Dispose(bool disposing) { if (disposing) tip.Dispose(); base.Dispose(disposing); }
    }

    // MARK: Холст со снимком

    sealed class Canvas : Control
    {
        public readonly Editor Editor;
        public readonly Bitmap Image;
        public Theme Theme;
        public new float Scale = 1;              // масштаб интерфейса (DPI / 96)
        readonly GdiMeasurer measurer;
        Bitmap displayCache;
        readonly Timer caretTimer = new Timer { Interval = 530 };
        bool caretOn = true;

        public Canvas(Bitmap image, Editor editor, GdiMeasurer measurer)
        {
            Image = image; Editor = editor; this.measurer = measurer;
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint
                     | ControlStyles.ResizeRedraw | ControlStyles.Selectable, true);
            editor.Changed += () =>
            {
                if (editor.IsEditingText) { caretOn = true; caretTimer.Stop(); caretTimer.Start(); } else caretTimer.Stop();
                Invalidate();
            };
            caretTimer.Tick += (s, e) => { caretOn = !caretOn; Invalidate(); };
        }

        // Отображение: снимок вписан в холст, без увеличения сверх реального размера
        public float ViewScale
        {
            get
            {
                float m = 28 * Scale;
                float aw = Math.Max(Width - 2 * m, 10), ah = Math.Max(Height - 2 * m, 10);
                return Math.Min(1, Math.Min(aw / Image.Width, ah / Image.Height));
            }
        }

        public RectangleF ImageRect
        {
            get
            {
                float s = ViewScale, w = Image.Width * s, h = Image.Height * s;
                return new RectangleF((float)Math.Round((Width - w) / 2), (float)Math.Round((Height - h) / 2), w, h);
            }
        }

        public PointF ToImage(Point p)
        {
            var r = ImageRect; float s = ViewScale;
            return new PointF((p.X - r.X) / s, (p.Y - r.Y) / s);
        }

        PointF ToView(PointF p)
        {
            var r = ImageRect; float s = ViewScale;
            return new PointF(r.X + p.X * s, r.Y + p.Y * s);
        }

        RectangleF ToView(RectangleF b)
        {
            var o = ToView(b.Location); float s = ViewScale;
            return new RectangleF(o.X, o.Y, b.Width * s, b.Height * s);
        }

        /// Снимок, заранее уменьшенный до размера на экране (чтобы рисование было плавным).
        Bitmap Display(RectangleF r)
        {
            int w = Math.Max(1, (int)Math.Round(r.Width)), h = Math.Max(1, (int)Math.Round(r.Height));
            if (displayCache != null && displayCache.Width == w && displayCache.Height == h) return displayCache;
            displayCache?.Dispose();
            displayCache = new Bitmap(w, h, PixelFormat.Format32bppPArgb);
            using (var g = Graphics.FromImage(displayCache))
            using (var attr = new ImageAttributes())
            {
                attr.SetWrapMode(WrapMode.TileFlipXY);
                g.InterpolationMode = w == Image.Width ? InterpolationMode.NearestNeighbor : InterpolationMode.HighQualityBicubic;
                g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                g.DrawImage(Image, new Rectangle(0, 0, w, h), 0, 0, Image.Width, Image.Height, GraphicsUnit.Pixel, attr);
            }
            return displayCache;
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.Clear(Theme.Window);
            Render.Setup(g);
            using (var p = Render.RoundRect(new RectangleF(0, 0, Width - 1, Height - 1), 10 * Scale))
            using (var b = new SolidBrush(Theme.Panel)) g.FillPath(b, p);

            var r = ImageRect;
            // мягкая тень под снимком
            for (int i = 1; i <= 4; i++)
                using (var b = new SolidBrush(Color.FromArgb(14 - i * 3, 0, 0, 0)))
                    g.FillRectangle(b, r.X - i * Scale, r.Y - i * Scale + 2 * Scale, r.Width + 2 * i * Scale, r.Height + 2 * i * Scale);

            g.SmoothingMode = SmoothingMode.None;
            g.PixelOffsetMode = PixelOffsetMode.Half;
            var disp = Display(r);
            g.DrawImage(disp, new Rectangle((int)r.X, (int)r.Y, disp.Width, disp.Height), 0, 0, disp.Width, disp.Height, GraphicsUnit.Pixel);
            Render.Setup(g);

            var state = g.Save();
            g.SetClip(r);
            g.TranslateTransform(r.X, r.Y);
            g.ScaleTransform(ViewScale, ViewScale);
            foreach (var a in Editor.Visible()) Render.Draw(g, a);
            if (Editor.TextEdit != null) DrawTextEdit(g);
            g.Restore(state);

            DrawSelection(g);
        }

        /// Правимый текст: рисуется как готовый, плюс рамка, выделение и каретка.
        void DrawTextEdit(Graphics g)
        {
            var t = Editor.TextEdit;
            var a = t.ToAnnotation();
            var frame = a.TextFrame;
            float k = 1 / ViewScale;
            if (t.AllSelected)
                using (var b = new SolidBrush(Color.FromArgb(70, Theme.Accent))) g.FillRectangle(b, frame);
            Render.Draw(g, a);
            if (!a.Fill.HasValue)
                using (var pen = new Pen(Color.FromArgb(180, Theme.Accent), Scale * k) { DashPattern = new[] { 4f, 3f } })
                    g.DrawRectangle(pen, frame.X - 3 * Scale * k, frame.Y - 3 * Scale * k, frame.Width + 6 * Scale * k, frame.Height + 6 * Scale * k);
            if (caretOn && !t.AllSelected)
            {
                t.CaretPosition(out var line, out var prefix);
                float pad = a.Pad;
                float lh = measurer.LineHeight(t.FontSize);
                float x = t.Origin.X + pad + measurer.Width(prefix, t.FontSize);
                float y = t.Origin.Y + pad + line * lh;
                using (var pen = new Pen(t.Color, Math.Max(1.5f * Scale * k, t.FontSize / 18)))
                    g.DrawLine(pen, x, y + lh * 0.08f, x, y + lh * 0.92f);
            }
        }

        /// Рамка и ручки выделенного элемента (только на экране, в файл не попадают).
        void DrawSelection(Graphics g)
        {
            if (Editor.IsEditingText || !(Editor.Selected is int i) || i >= Editor.Annotations.Count) return;
            var a = Editor.Annotations[i];
            if (a.IsStroke)
                using (var pen = new Pen(Theme.Accent, Scale) { DashPattern = new[] { 5f, 3f } })
                {
                    var r = ToView(a.StrokeBox);
                    g.DrawRectangle(pen, r.X, r.Y, r.Width, r.Height);
                }
            else if (a.Kind == Kind.Text)
                using (var pen = new Pen(Theme.Accent, 1.5f * Scale) { DashPattern = new[] { 4f, 2.5f } })
                using (var p = Render.RoundRect(ToView(a.Bounds), 4 * Scale)) g.DrawPath(pen, p);
            float hr = 5 * Scale;
            foreach (var h in a.Handles)
            {
                var c = ToView(h);
                using (var b = new SolidBrush(Color.White)) g.FillEllipse(b, c.X - hr, c.Y - hr, 2 * hr, 2 * hr);
                using (var pen = new Pen(Theme.Accent, 1.5f * Scale)) g.DrawEllipse(pen, c.X - hr, c.Y - hr, 2 * hr, 2 * hr);
            }
        }

        /// Итоговое изображение в полном разрешении снимка. only — какие элементы рисовать (по умолчанию все).
        public Bitmap RenderImage(Func<Annotation, bool> only = null)
        {
            Editor.CommitText();
            var bmp = new Bitmap(Image.Width, Image.Height, PixelFormat.Format24bppRgb);
            using (var g = Graphics.FromImage(bmp))
            {
                g.CompositingMode = CompositingMode.SourceCopy;
                g.DrawImage(Image, new Rectangle(0, 0, Image.Width, Image.Height), 0, 0, Image.Width, Image.Height, GraphicsUnit.Pixel);
                g.CompositingMode = CompositingMode.SourceOver;
                Render.Setup(g);
                foreach (var a in Editor.Annotations) if (only == null || only(a)) Render.Draw(g, a);
            }
            return bmp;
        }

        // MARK: Мышь

        void SyncHitScale() => Editor.HitScale = Scale / ViewScale;

        protected override void OnMouseDown(MouseEventArgs e)
        {
            Focus();
            if (e.Button != MouseButtons.Left) return;
            SyncHitScale();
            Editor.MouseDown(ToImage(e.Location), e.Clicks);
            UpdateCursor(e.Location);
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            if (e.Button == MouseButtons.Left && Editor.IsDragging)
            {
                Editor.MouseDrag(ToImage(e.Location), (ModifierKeys & Keys.Shift) != 0);
                return;
            }
            UpdateCursor(e.Location);
        }

        protected override void OnMouseUp(MouseEventArgs e)
        {
            if (e.Button != MouseButtons.Left) return;
            Editor.MouseUp();
            UpdateCursor(e.Location);
        }

        void UpdateCursor(Point vp)
        {
            SyncHitScale();
            var p = ToImage(vp);
            if (Editor.HandleAt(p) is int h)
            {
                var a = Editor.Annotations[Editor.Selected.Value];
                Cursor = a.IsLineLike ? Cursors.Cross : (h == 0 || h == 2) ? Cursors.SizeNWSE : Cursors.SizeNESW;
            }
            else if (!Editor.IsEditingText && Editor.ElementAt(p) != null) Cursor = Cursors.SizeAll;
            else if (ImageRect.Contains(vp)) Cursor = Editor.Tool.IsText() ? Cursors.IBeam : Cursors.Cross;
            else Cursor = Cursors.Default;
        }

        // MARK: Клавиатура

        protected override bool IsInputKey(Keys keyData)
        {
            switch (keyData & Keys.KeyCode)
            {
                case Keys.Left: case Keys.Right: case Keys.Up: case Keys.Down:
                case Keys.Escape: case Keys.Enter: case Keys.Home: case Keys.End: case Keys.Tab:
                    return true;
            }
            return base.IsInputKey(keyData);
        }

        protected override void OnKeyDown(KeyEventArgs e)
        {
            EditorKey? k = null;
            switch (e.KeyCode)
            {
                case Keys.Escape: k = EditorKey.Escape; break;
                case Keys.Delete: k = EditorKey.Delete; break;
                case Keys.Back: k = EditorKey.Backspace; break;
                case Keys.Left: k = EditorKey.Left; break;
                case Keys.Right: k = EditorKey.Right; break;
                case Keys.Up: k = EditorKey.Up; break;
                case Keys.Down: k = EditorKey.Down; break;
                case Keys.Home: k = EditorKey.Home; break;
                case Keys.End: k = EditorKey.End; break;
                case Keys.Enter: k = EditorKey.Enter; break;
            }
            if (k.HasValue && Editor.KeyDown(k.Value, e.Shift, e.Control)) { e.Handled = true; e.SuppressKeyPress = true; }
        }

        protected override void OnKeyPress(KeyPressEventArgs e)
        {
            if (Editor.IsEditingText && !char.IsControl(e.KeyChar)) { Editor.TypeText(e.KeyChar.ToString()); e.Handled = true; }
        }

        protected override void OnResize(EventArgs e)
        {
            base.OnResize(e);
            Invalidate();
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing) { caretTimer.Dispose(); displayCache?.Dispose(); Image.Dispose(); }
            base.Dispose(disposing);
        }
    }

    // MARK: Окно редактора

    sealed class EditorForm : Form
    {
        readonly Canvas canvas;
        readonly Editor editor;
        readonly Bar top = new Bar(), bottom = new Bar();
        readonly Theme theme = Theme.Current();
        float s;
        readonly List<FlatButton> toolButtons = new List<FlatButton>();
        Slider slider;
        GradientStrip hueStrip, brightStrip;
        HarmonySwatches harmony;
        FlatButton undoB, redoB, translateB, googleB, copyB, saveB;
        readonly float imgScale;
        bool translating;
        IconView smallDot, bigDot;
        Separator sep1, sep2;

        public EditorForm(Bitmap shot, float imgScale, Screen screen, GdiMeasurer measurer, Icon icon)
        {
            this.imgScale = imgScale;
            editor = new Editor(new SizeF(shot.Width, shot.Height), imgScale);
            canvas = new Canvas(shot, editor, measurer) { Theme = theme };
            s = Native.ScaleAt(new Point(screen.Bounds.X + screen.Bounds.Width / 2, screen.Bounds.Y + screen.Bounds.Height / 2));

            Text = $"Скриншот — {shot.Width}×{shot.Height}";
            Icon = icon;
            AutoScaleMode = AutoScaleMode.None;
            BackColor = theme.Window;
            KeyPreview = false;
            StartPosition = FormStartPosition.Manual;
            // Окно всегда занимает половину площади экрана (стороны × 1/√2 ≈ 71%), по центру.
            var sb = screen.Bounds;
            float k = (float)(1 / Math.Sqrt(2));
            var size = new Size((int)Math.Round(sb.Width * k), (int)Math.Round(sb.Height * k));
            Bounds = new Rectangle(sb.X + (sb.Width - size.Width) / 2, sb.Y + (sb.Height - size.Height) / 2, size.Width, size.Height);
            MinimumSize = new Size((int)Math.Min(760 * s, sb.Width), (int)Math.Min(480 * s, sb.Height));

            top.Theme = bottom.Theme = theme;
            Controls.Add(top); Controls.Add(bottom); Controls.Add(canvas);
            BuildUI();
            LayoutUI();

            editor.CloseRequested += Close;
            editor.Beep += () => SystemSounds.Beep.Play();
            editor.SelectionSizeChanged += v => { slider.Value = Geo.Clamp(v, slider.Min, slider.Max); slider.Invalidate(); };
            editor.HarmonyChanged += () => { harmony.Colors = editor.Harmony; harmony.NextIndex = editor.HarmonyIndex; harmony.Invalidate(); };
            Shown += (o, e) => { Activate(); canvas.Focus(); };
            DpiChanged += (o, e) => { s = e.DeviceDpiNew / 96f; LayoutUI(); };
            Resize += (o, e) => LayoutUI();
        }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            Native.DarkTitleBar(Handle, theme.Dark);
        }

        void BuildUI()
        {
            foreach (var t in ToolInfo.All)
            {
                var b = top.Add(new FlatButton { Icon = Icons.For(t), Tip = t.Title(), Chosen = t == Tool.Pen });
                var tool = t;
                b.OnClick = () =>
                {
                    foreach (var x in toolButtons) { x.Chosen = x == b; x.Invalidate(); }
                    editor.Tool = tool;
                    canvas.Focus();
                };
                toolButtons.Add(b);
            }
            sep1 = top.Add(new Separator());
            smallDot = top.Add(new IconView { Icon = Icons.Dot(5) });
            slider = top.Add(new Slider { Tip = "Размер: толщина линий и размер текста" });
            slider.OnChange = v => editor.SizeValue = v;
            bigDot = top.Add(new IconView { Icon = Icons.Dot(13) });
            sep2 = top.Add(new Separator());

            // Цвет: полоса оттенка + полоса яркости, рядом гармоничная палитра
            float hue = 0, bright = 0.7f;
            hueStrip = top.Add(new GradientStrip { Value = hue, ColorAt = h => ColorModel.Hsv(h, 1, 1), Tip = "Оттенок" });
            brightStrip = top.Add(new GradientStrip { Value = bright, ColorAt = b => ColorModel.ColorAt(0, b), Tip = "Яркость: от чёрного до белого" });
            hueStrip.OnChange = v =>
            {
                hue = v;
                brightStrip.ColorAt = b => ColorModel.ColorAt(v, b);
                brightStrip.Invalidate();
                editor.Color = ColorModel.ColorAt(hue, bright);
            };
            brightStrip.OnChange = v => { bright = v; editor.Color = ColorModel.ColorAt(hue, bright); };
            harmony = top.Add(new HarmonySwatches
            {
                Colors = editor.Harmony,
                Tip = "Гармоничные цвета: каждый новый элемент получает следующий. Клик — выбрать цвет",
                OnPick = i => editor.PickHarmony(i),
            });

            undoB = bottom.Add(new FlatButton { Icon = Icons.Undo, Tip = "Отменить (Ctrl+Z)", OnClick = () => { editor.Undo(); canvas.Focus(); } });
            redoB = bottom.Add(new FlatButton { Icon = Icons.Redo, Tip = "Повторить (Ctrl+Y)", OnClick = () => { editor.Redo(); canvas.Focus(); } });
            translateB = bottom.Add(new FlatButton { Icon = Icons.Translate, Label = "Перевести", Primary = true,
                                                     Tip = "Перевести текст прямо на снимке (Ctrl+T). Распознанный текст отправляется в Google", OnClick = TranslateShot });
            googleB = bottom.Add(new FlatButton { Icon = Icons.External, Label = "Google", Primary = true,
                                                  Tip = "Открыть снимок в Google Переводчике (Ctrl+Shift+T): он уже в буфере, на странице нажмите Ctrl+V", OnClick = OpenGoogle });
            copyB = bottom.Add(new FlatButton { Icon = Icons.Copy, Label = "Копировать", Primary = true,
                                                Tip = "Скопировать в буфер обмена и закрыть (Ctrl+C)", OnClick = CopyAndClose });
            saveB = bottom.Add(new FlatButton { Icon = Icons.Save, Label = "Сохранить", Primary = true,
                                                Tip = "Сохранить PNG в Загрузки\\Screenshots и закрыть (Ctrl+S)", OnClick = SaveAndClose });
        }

        int I(float v) => (int)Math.Round(v);

        void LayoutUI()
        {
            if (slider == null) return;
            var cs = ClientSize;
            // Верхняя панель: если не помещается, слегка уменьшаем её масштаб
            const float logicalWidth = 11 * 36 + 10 * 2 + 16 + 1 + 16 + 20 + 8 + 120 + 8 + 20 + 16 + 1 + 16 + 150 + 10 + 124;
            float bs = Math.Min(s, (cs.Width - 24 * s) / logicalWidth);
            top.Scale = bs; bottom.Scale = s;
            float x = (cs.Width - logicalWidth * bs) / 2;
            int barH = I(44 * bs);
            int midY = barH / 2;
            Rectangle Box(float w, float h) { var r = new Rectangle(I(x), I(midY - h / 2), I(w), I(h)); x += w; return r; }
            foreach (var b in toolButtons) { b.Bounds = Box(36 * bs, 32 * bs); if (b != toolButtons[toolButtons.Count - 1]) x += 2 * bs; }
            x += 16 * bs; sep1.Bounds = Box(1 * bs, 32 * bs); x += 16 * bs;
            smallDot.Bounds = Box(20 * bs, 20 * bs); x += 8 * bs;
            slider.Bounds = Box(120 * bs, 24 * bs); x += 8 * bs;
            bigDot.Bounds = Box(20 * bs, 20 * bs);
            x += 16 * bs; sep2.Bounds = Box(1 * bs, 32 * bs); x += 16 * bs;
            float sx = x;
            hueStrip.Bounds = new Rectangle(I(sx), I(midY - 17 * bs), I(150 * bs), I(16 * bs));
            brightStrip.Bounds = new Rectangle(I(sx), I(midY + 1 * bs), I(150 * bs), I(16 * bs));
            x += 150 * bs + 10 * bs;
            harmony.Bounds = Box(124 * bs, 24 * bs);
            top.Bounds = new Rectangle(0, I(8 * s), cs.Width, barH);

            int bh = I(30 * s), bottomH = bh + I(24 * s);
            bottom.Bounds = new Rectangle(0, cs.Height - bottomH, cs.Width, bottomH);
            int by = I(12 * s);
            undoB.Bounds = new Rectangle(I(16 * s), by, I(34 * s), bh);
            redoB.Bounds = new Rectangle(I(16 * s + 34 * s + 6 * s), by, I(34 * s), bh);
            int bw = I(124 * s);
            saveB.Bounds = new Rectangle(cs.Width - I(16 * s) - bw, by, bw, bh);
            copyB.Bounds = new Rectangle(saveB.Bounds.X - I(6 * s) - bw, by, bw, bh);
            int gw = I(96 * s);
            googleB.Bounds = new Rectangle(copyB.Bounds.X - I(6 * s) - gw, by, gw, bh);
            translateB.Bounds = new Rectangle(googleB.Bounds.X - I(6 * s) - bw, by, bw, bh);

            canvas.Scale = s;
            int ct = top.Bottom + I(10 * s);
            canvas.Bounds = new Rectangle(I(20 * s), ct, cs.Width - I(40 * s), Math.Max(10, bottom.Top - ct));
            top.Invalidate(); bottom.Invalidate(); canvas.Invalidate();
        }

        protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
        {
            switch (keyData)
            {
                case Keys.Control | Keys.Z: editor.Undo(); return true;
                case Keys.Control | Keys.Y:
                case Keys.Control | Keys.Shift | Keys.Z: editor.Redo(); return true;
                case Keys.Control | Keys.C: CopyAndClose(); return true;
                case Keys.Control | Keys.S: SaveAndClose(); return true;
                case Keys.Control | Keys.T: TranslateShot(); return true;
                case Keys.Control | Keys.Shift | Keys.T: OpenGoogle(); return true;
                case Keys.Control | Keys.A: editor.SelectAllText(); return true;
                case Keys.Control | Keys.Enter: editor.KeyDown(EditorKey.Enter, false, true); return true;
                case Keys.Control | Keys.V:
                case Keys.Shift | Keys.Insert:
                    if (editor.IsEditingText && Clipboard.ContainsText()) editor.TypeText(Clipboard.GetText());
                    return true;
            }
            return base.ProcessCmdKey(ref msg, keyData);
        }

        // MARK: Действия

        static string HomeLanguage => ImageTranslator.GoogleCode(CultureInfo.CurrentUICulture.Name);

        void Warn(string text) => MessageBox.Show(this, text, "Скриншот", MessageBoxButtons.OK, MessageBoxIcon.Warning);

        /// Распознать текст (Windows), перевести (Google) и положить перевод поверх снимка обычными элементами.
        async void TranslateShot()
        {
            if (translating) return;
            translating = true;
            translateB.Label = "Перевожу…"; translateB.Invalidate();
            string error = null;
            List<Annotation> items = null;
            try
            {
                // Рисунки остаются на картинке: то, что пользователь закрасил, не распознается и в Google не уйдёт
                using (var shot = canvas.RenderImage(a => a.Kind != Kind.Text))
                {
                    var pixels = Ocr.Read(canvas.Image);
                    var home = HomeLanguage;
                    items = await Task.Run(() => ImageTranslator.Build(Ocr.Recognize(shot, imgScale), pixels, home, GoogleTranslate.Translate));
                }
            }
            catch (TranslateException ex) { error = ex.Message; }
            catch (Exception ex) { error = "Не удалось перевести: " + ex.Message; }
            if (IsDisposed) return;   // окно закрыли, не дождавшись
            translating = false;
            translateB.Label = "Перевести"; translateB.Invalidate();
            if (error != null) Warn(error); else editor.SetTranslations(items);
        }

        /// Снимок — в буфер, в браузере открывается перевод картинок. Окно остаётся открытым.
        void OpenGoogle()
        {
            try
            {
                using (var bmp = canvas.RenderImage(a => !a.Cover.HasValue)) PutOnClipboard(bmp);
                System.Diagnostics.Process.Start(GoogleTranslate.ImagesPage(HomeLanguage))?.Dispose();
            }
            catch (Exception ex) { Warn("Не удалось открыть Google Переводчик: " + ex.Message); }
        }

        static void PutOnClipboard(Bitmap bmp)
        {
            var data = new DataObject();
            data.SetData(DataFormats.Bitmap, true, bmp);
            var png = new MemoryStream();
            bmp.Save(png, ImageFormat.Png);
            data.SetData("PNG", false, png);
            Clipboard.SetDataObject(data, true, 5, 100);
        }

        void CopyAndClose()
        {
            try
            {
                using (var bmp = canvas.RenderImage()) PutOnClipboard(bmp);
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, "Не удалось скопировать: " + ex.Message, "Скриншот", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            Close();   // скопировали — окно больше не нужно
        }

        void SaveAndClose()
        {
            try
            {
                var dir = Path.Combine(Native.DownloadsFolder(), "Screenshots");
                Directory.CreateDirectory(dir);
                var name = "Скриншот " + DateTime.Now.ToString("yyyy-MM-dd 'в' HH.mm.ss");
                var path = Path.Combine(dir, name + ".png");
                for (int n = 2; File.Exists(path); n++) path = Path.Combine(dir, $"{name} ({n}).png");
                using (var bmp = canvas.RenderImage()) bmp.Save(path, ImageFormat.Png);
            }
            catch (Exception ex)
            {
                // при ошибке окно остаётся открытым, чтобы работа не пропала
                MessageBox.Show(this, "Не удалось сохранить: " + ex.Message, "Скриншот", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            Close();
        }
    }
}
