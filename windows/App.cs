// Скриншотер для Windows — выделение области, значок в трее, горячие клавиши, автозапуск.
// Горячие клавиши: Ctrl+Shift+4 и PrtScn (если Windows её не заняла). Права администратора не нужны.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace Shot
{
    // MARK: Выделение области поверх замороженного снимка всех мониторов

    sealed class OverlayForm : Form
    {
        readonly Bitmap shot, dimmed;
        readonly Rectangle virtualScreen;
        Point? start, end;
        public Action<Rectangle?> OnFinish;     // область в координатах снимка (null — отмена)
        bool finished;

        public OverlayForm(Bitmap shot, Rectangle virtualScreen)
        {
            this.shot = shot;
            this.virtualScreen = virtualScreen;
            dimmed = new Bitmap(shot.Width, shot.Height, PixelFormat.Format32bppPArgb);
            using (var g = Graphics.FromImage(dimmed))
            {
                g.DrawImage(shot, new Rectangle(0, 0, shot.Width, shot.Height), 0, 0, shot.Width, shot.Height, GraphicsUnit.Pixel);
                using (var b = new SolidBrush(Color.FromArgb(115, 0, 0, 0))) g.FillRectangle(b, 0, 0, shot.Width, shot.Height);
            }
            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            TopMost = true;
            StartPosition = FormStartPosition.Manual;
            AutoScaleMode = AutoScaleMode.None;
            Bounds = virtualScreen;
            Cursor = Cursors.Cross;
            KeyPreview = true;
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint, true);
        }

        protected override void WndProc(ref Message m)
        {
            // Окно растянуто на все мониторы: смена масштаба между ними не должна его сжимать
            if (m.Msg == Native.WM_DPICHANGED) return;
            base.WndProc(ref m);
        }

        protected override void OnShown(EventArgs e)
        {
            base.OnShown(e);
            Bounds = virtualScreen;
            Activate();
            Native.SetForegroundWindow(Handle);
        }

        Rectangle? Selection
        {
            get
            {
                if (!(start is Point a) || !(end is Point b)) return null;
                var r = Rectangle.FromLTRB(Math.Min(a.X, b.X), Math.Min(a.Y, b.Y), Math.Max(a.X, b.X), Math.Max(a.Y, b.Y));
                r.Intersect(new Rectangle(0, 0, shot.Width, shot.Height));
                return r;
            }
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.CompositingMode = CompositingMode.SourceCopy;
            g.InterpolationMode = InterpolationMode.NearestNeighbor;
            g.DrawImage(dimmed, new Rectangle(0, 0, dimmed.Width, dimmed.Height), 0, 0, dimmed.Width, dimmed.Height, GraphicsUnit.Pixel);
            var sel = Selection;
            if (sel is Rectangle r && r.Width > 0 && r.Height > 0)
            {
                g.DrawImage(shot, r, r, GraphicsUnit.Pixel);
                g.CompositingMode = CompositingMode.SourceOver;
                using (var pen = new Pen(Color.White, 1)) g.DrawRectangle(pen, r.X - 1, r.Y - 1, r.Width + 1, r.Height + 1);
                float s = Native.ScaleAt(new Point(r.X + virtualScreen.X, r.Y + virtualScreen.Y));
                var text = $"{r.Width} × {r.Height}";
                float y = r.Y > 30 * s ? r.Y - 26 * s : r.Bottom + 6 * s;
                Label(g, text, new PointF(r.X, y), false, s);
            }
            else
            {
                g.CompositingMode = CompositingMode.SourceOver;
                var cur = Cursor.Position;
                var scr = Screen.FromPoint(cur).Bounds;
                float s = Native.ScaleAt(cur);
                Label(g, "Выделите область  ·  Esc — отмена",
                      new PointF(scr.X - virtualScreen.X + scr.Width / 2f, scr.Y - virtualScreen.Y + scr.Height / 2f), true, s);
            }
        }

        static void Label(Graphics g, string text, PointF p, bool centered, float s)
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = TextRenderingHint.AntiAlias;
            using (var f = new Font("Segoe UI Semibold", 13 * s, GraphicsUnit.Pixel))
            {
                var size = g.MeasureString(text, f);
                var r = new RectangleF(p.X, p.Y, size.Width + 14 * s, size.Height + 6 * s);
                if (centered) r.Location = new PointF(p.X - r.Width / 2, p.Y - r.Height / 2);
                using (var path = Render.RoundRect(r, 5 * s))
                using (var b = new SolidBrush(Color.FromArgb(180, 0, 0, 0))) g.FillPath(b, path);
                g.DrawString(text, f, Brushes.White, r.X + 7 * s, r.Y + 3 * s);
            }
        }

        protected override void OnMouseDown(MouseEventArgs e)
        {
            if (e.Button == MouseButtons.Right) { Finish(null); return; }
            if (e.Button != MouseButtons.Left) return;
            start = end = e.Location;
            Invalidate();
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            if (start == null) return;
            end = e.Location;
            Invalidate();
        }

        protected override void OnMouseUp(MouseEventArgs e)
        {
            if (e.Button != MouseButtons.Left || start == null) return;
            end = e.Location;
            // Только область: клик без протягивания ничего не снимает
            if (Selection is Rectangle r && r.Width >= 4 && r.Height >= 4) Finish(r);
            else { start = end = null; Invalidate(); }
        }

        protected override void OnKeyDown(KeyEventArgs e)
        {
            if (e.KeyCode == Keys.Escape) Finish(null);
        }

        protected override void OnDeactivate(EventArgs e)
        {
            base.OnDeactivate(e);
            // переключились в другое окно (Alt+Tab) — отменяем выделение
            if (!finished) BeginInvoke(new Action(() => Finish(null)));
        }

        void Finish(Rectangle? r)
        {
            if (finished) return;
            finished = true;
            Hide();
            OnFinish?.Invoke(r);
            Close();
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing) { dimmed.Dispose(); shot.Dispose(); }
            base.Dispose(disposing);
        }
    }

    // MARK: Окно для горячих клавиш (невидимое)

    sealed class HotkeyWindow : NativeWindow, IDisposable
    {
        public event Action Pressed;
        public bool CtrlShift4, PrintScreen;

        public HotkeyWindow()
        {
            CreateHandle(new CreateParams { Parent = new IntPtr(-3) });   // HWND_MESSAGE
            CtrlShift4 = Native.RegisterHotKey(Handle, 1, Native.MOD_CONTROL | Native.MOD_SHIFT | Native.MOD_NOREPEAT, (uint)Keys.D4);
            TryPrintScreen();
        }

        /// PrtScn может быть занята «Ножницами» Windows; пробуем снова, когда пользователь её освободит.
        public void TryPrintScreen()
        {
            if (!PrintScreen) PrintScreen = Native.RegisterHotKey(Handle, 2, Native.MOD_NOREPEAT, Native.VK_SNAPSHOT);
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == Native.WM_HOTKEY) Pressed?.Invoke();
            base.WndProc(ref m);
        }

        public void Dispose()
        {
            Native.UnregisterHotKey(Handle, 1);
            Native.UnregisterHotKey(Handle, 2);
            DestroyHandle();
        }
    }

    // MARK: Приложение в трее

    sealed class TrayApp : ApplicationContext
    {
        const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
        const string RunName = "Screenshot";
        const string SettingsKey = @"Software\LocalScreenshot";

        readonly NotifyIcon tray;
        readonly HotkeyWindow hotkeys;
        readonly Control invoker;
        readonly GdiMeasurer measurer;
        readonly Icon appIcon;
        readonly List<EditorForm> editors = new List<EditorForm>();
        readonly ToolStripMenuItem autostartItem, printScreenItem, captureItem;
        OverlayForm overlay;

        /// Portable-режим: рядом с exe лежит portable.ini. Программа ничего не пишет в реестр
        /// (нет автозапуска и отметки первого запуска) — её можно носить на флешке и просто удалить папку.
        public static readonly bool Portable =
            File.Exists(Path.Combine(Path.GetDirectoryName(Application.ExecutablePath) ?? ".", "portable.ini"));

        public TrayApp(bool captureNow, EventWaitHandle captureSignal)
        {
            measurer = new GdiMeasurer();
            TextMetrics.Measurer = measurer;
            appIcon = LoadIcon(32);
            invoker = new Control();
            var _ = invoker.Handle;   // окно-посредник для вызовов из других потоков

            hotkeys = new HotkeyWindow();
            hotkeys.Pressed += Capture;

            var menu = new ContextMenuStrip { Font = SystemFonts.MenuFont };
            captureItem = new ToolStripMenuItem("Сделать скриншот", null, (s, e) => Capture());
            captureItem.Font = new Font(menu.Font, FontStyle.Bold);
            printScreenItem = new ToolStripMenuItem("Клавиша PrtScn занята Windows — как освободить…", null, (s, e) => ExplainPrintScreen());
            autostartItem = new ToolStripMenuItem("Запускать при входе в Windows", null, (s, e) => SetAutostart(!IsAutostart()));
            menu.Items.Add(captureItem);
            menu.Items.Add(printScreenItem);
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add(new ToolStripMenuItem("Открыть папку со скриншотами", null, (s, e) => OpenFolder()));
            if (!Portable) menu.Items.Add(autostartItem);
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add(new ToolStripMenuItem("Выход", null, (s, e) => ExitThread()));
            menu.Opening += (s, e) => UpdateMenu();

            tray = new NotifyIcon { Icon = LoadIcon(SystemInformation.SmallIconSize.Width), ContextMenuStrip = menu, Visible = true };
            tray.MouseClick += (s, e) => { if (e.Button == MouseButtons.Left) Capture(); };
            UpdateMenu();

            // Повторный запуск программы (например, ярлыком) — сразу снимок в уже работающей копии
            ThreadPool.RegisterWaitForSingleObject(captureSignal, (st, timedOut) =>
            {
                try { invoker.BeginInvoke(new Action(Capture)); } catch { }
            }, null, -1, false);

            if (Portable)
            {
                if (!captureNow)
                    tray.ShowBalloonTip(4000, "Скриншот (portable) работает в фоне",
                        $"Снимок области: {HotkeyText()} или щелчок по значку. Выход — правой кнопкой.", ToolTipIcon.Info);
            }
            else FirstRun();
            if (captureNow) invoker.BeginInvoke(new Action(Capture));
        }

        static Icon LoadIcon(int size)
        {
            using (var st = typeof(TrayApp).Assembly.GetManifestResourceStream("AppIcon.ico"))
                return st != null ? new Icon(st, size, size) : SystemIcons.Application;
        }

        string HotkeyText()
        {
            var keys = new List<string>();
            if (hotkeys.CtrlShift4) keys.Add("Ctrl+Shift+4");
            if (hotkeys.PrintScreen) keys.Add("PrtScn");
            return keys.Count > 0 ? string.Join(" или ", keys) : "горячие клавиши заняты другими программами";
        }

        void UpdateMenu()
        {
            hotkeys.TryPrintScreen();
            captureItem.ShortcutKeyDisplayString = hotkeys.CtrlShift4 ? "Ctrl+Shift+4" : "";
            printScreenItem.Visible = !hotkeys.PrintScreen;
            if (!Portable) autostartItem.Checked = IsAutostart();
            var t = "Скриншот — " + HotkeyText();
            tray.Text = t.Length > 63 ? t.Substring(0, 63) : t;
        }

        void FirstRun()
        {
            using (var k = Registry.CurrentUser.CreateSubKey(SettingsKey))
            {
                if (k.GetValue("Configured") != null) return;
                k.SetValue("Configured", 1);
            }
            SetAutostart(true);
            tray.ShowBalloonTip(6000, "Скриншот работает в фоне",
                $"Снимок области: {HotkeyText()} или щелчок по значку. Меню — правой кнопкой.", ToolTipIcon.Info);
        }

        static bool IsAutostart()
        {
            using (var k = Registry.CurrentUser.OpenSubKey(RunKey)) return k?.GetValue(RunName) != null;
        }

        void SetAutostart(bool on)
        {
            using (var k = Registry.CurrentUser.CreateSubKey(RunKey))
            {
                if (on) k.SetValue(RunName, $"\"{Application.ExecutablePath}\" --background");
                else k.DeleteValue(RunName, false);
            }
            autostartItem.Checked = on;
        }

        void ExplainPrintScreen()
        {
            var r = MessageBox.Show(
                "Сейчас клавишу PrtScn перехватывает приложение «Ножницы» Windows.\n\n" +
                "Чтобы PrtScn делала снимок этой программой, выключите в Параметрах:\n" +
                "Специальные возможности → Клавиатура → «Использовать клавишу PrtScn для открытия функции захвата экрана».\n" +
                "(После изменения может понадобиться выйти из системы и войти снова.)\n\n" +
                "Ctrl+Shift+4 работает в любом случае. Открыть Параметры?",
                "Скриншот", MessageBoxButtons.YesNo, MessageBoxIcon.Information);
            if (r == DialogResult.Yes)
                try { Process.Start(new ProcessStartInfo("ms-settings:easeofaccess-keyboard") { UseShellExecute = true }); } catch { }
        }

        static void OpenFolder()
        {
            var dir = Path.Combine(Native.DownloadsFolder(), "Screenshots");
            Directory.CreateDirectory(dir);
            Process.Start(new ProcessStartInfo("explorer.exe", $"\"{dir}\"") { UseShellExecute = true });
        }

        // MARK: Снимок

        void Capture()
        {
            if (overlay != null) return;
            var vs = SystemInformation.VirtualScreen;
            Bitmap shot;
            try
            {
                shot = new Bitmap(vs.Width, vs.Height, PixelFormat.Format32bppPArgb);
                using (var g = Graphics.FromImage(shot))
                    g.CopyFromScreen(vs.Left, vs.Top, 0, 0, vs.Size, CopyPixelOperation.SourceCopy | CopyPixelOperation.CaptureBlt);
            }
            catch (Exception ex)
            {
                tray.ShowBalloonTip(5000, "Скриншот", "Не удалось снять экран: " + ex.Message, ToolTipIcon.Warning);
                return;
            }
            overlay = new OverlayForm(shot, vs);
            overlay.OnFinish = r =>
            {
                if (r is Rectangle sel) OpenEditor(shot, sel, vs);
            };
            overlay.FormClosed += (s, e) => { overlay.Dispose(); overlay = null; };
            overlay.Show();
        }

        void OpenEditor(Bitmap shot, Rectangle sel, Rectangle vs)
        {
            var crop = new Bitmap(sel.Width, sel.Height, PixelFormat.Format32bppArgb);
            using (var g = Graphics.FromImage(crop))
            {
                g.CompositingMode = CompositingMode.SourceCopy;
                g.DrawImage(shot, new Rectangle(0, 0, sel.Width, sel.Height), sel, GraphicsUnit.Pixel);
            }
            var center = new Point(vs.X + sel.X + sel.Width / 2, vs.Y + sel.Y + sel.Height / 2);
            var screen = Screen.FromPoint(center);
            float scale = Native.ScaleAt(center);
            var ed = new EditorForm(crop, scale, screen, measurer, appIcon);
            editors.Add(ed);
            ed.FormClosed += (s, e) => { editors.Remove(ed); ed.Dispose(); };
            ed.Show();
            ed.Activate();
        }

        protected override void ExitThreadCore()
        {
            foreach (var ed in editors.ToList()) ed.Close();
            tray.Visible = false;
            tray.Dispose();
            hotkeys.Dispose();
            base.ExitThreadCore();
        }
    }

    static class Program
    {
        const string MutexName = @"Local\LocalScreenshotEditor";
        const string SignalName = @"Local\LocalScreenshotEditor.Capture";

        [STAThread]
        static void Main(string[] args)
        {
            Native.EnableDpiAwareness();
            bool background = args.Any(a => a == "--background");
            using (var mutex = new Mutex(true, MutexName, out bool first))
            {
                if (!first)
                {
                    // Программа уже работает: попросим её сделать снимок (если запуск не фоновый)
                    if (!background)
                        try
                        {
                            Native.AllowSetForegroundWindow(-1);   // разрешим работающей копии вывести выделение на передний план
                            using (var ev = EventWaitHandle.OpenExisting(SignalName)) ev.Set();
                        }
                        catch { }
                    return;
                }
                using (var signal = new EventWaitHandle(false, EventResetMode.AutoReset, SignalName))
                {
                    Application.EnableVisualStyles();
                    Application.SetCompatibleTextRenderingDefault(false);
                    Application.Run(new TrayApp(!background, signal));
                }
            }
        }
    }
}
