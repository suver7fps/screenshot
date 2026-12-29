// Перевод текста на снимке: абзацы, цвета, размещение и неофициальный адрес Google Переводчика.
// Как и Core.cs, не зависит от WinForms/GDI+ и собирается вместе с тестами. Распознавание — в Ocr.cs.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Net;
using System.Text;

namespace Shot
{
    public sealed class TranslateException : Exception
    {
        public TranslateException(string message) : base(message) { }
    }

    public struct OcrWord
    {
        public string Text;
        public RectangleF Rect;     // пиксели снимка, плотно по буквам
        public OcrWord(string text, RectangleF rect) { Text = text; Rect = rect; }
    }

    /// Строка или абзац распознанного текста.
    public sealed class TextBlock
    {
        public string Text;
        public RectangleF Rect;
        public float Baseline;      // базовая линия первой строки
        public float FontSize;
        public RectangleF Last;     // рамка последней строки
        public int Lines = 1;
    }

    public static class TextLayout
    {
        const string Descenders = "gjpqyQ,;()[]{}|/руфцщдД";
        const string XHeight = "acemnorsuvwxzgpqyавгежзиклмнопрстухцчшщъыьэюя.,;:-–—_…·";

        /// Слова одной строки → подписи. Большой просвет делит строку: это соседние пункты меню или колонки.
        public static List<TextBlock> SplitLine(IEnumerable<OcrWord> words)
        {
            var result = new List<TextBlock>();
            var run = new List<OcrWord>();
            foreach (var w in words.Where(w => !string.IsNullOrWhiteSpace(w.Text)).OrderBy(w => w.Rect.X))
            {
                if (run.Count > 0 && w.Rect.X - run.Max(q => q.Rect.Right) > 1.3f * Math.Max(run.Max(q => q.Rect.Height), w.Rect.Height))
                {
                    result.Add(MakeLine(run));
                    run.Clear();
                }
                run.Add(w);
            }
            if (run.Count > 0) result.Add(MakeLine(run));
            return result;
        }

        /// Windows даёт рамку плотно по буквам, поэтому высота зависит от того, какие буквы в строке.
        /// По ним восстанавливаем кегль и базовую линию.
        static TextBlock MakeLine(List<OcrWord> words)
        {
            var text = string.Join(" ", words.Select(w => w.Text));
            var r = words.Select(w => w.Rect).Aggregate(RectangleF.Union);
            bool tall = text.Any(c => !char.IsWhiteSpace(c) && XHeight.IndexOf(c) < 0);
            bool low = text.Any(c => Descenders.IndexOf(c) >= 0);
            float above = tall ? 0.72f : 0.51f, below = low ? 0.2f : 0;
            float font = r.Height / (above + below), baseline = r.Bottom - below * font;
            var rect = RectangleF.FromLTRB(r.Left, baseline - 0.8f * font, r.Right, baseline + 0.25f * font);
            return new TextBlock { Text = text, Rect = rect, Last = rect, Baseline = baseline, FontSize = font };
        }

        /// Соседние строки одного абзаца склеиваются: так перевод связнее. Пункты меню и подписи остаются отдельными.
        public static List<TextBlock> Paragraphs(IEnumerable<TextBlock> lines)
        {
            var result = new List<TextBlock>();
            foreach (var l in lines.OrderBy(l => l.Rect.Y))
            {
                var b = result.LastOrDefault(q =>
                {
                    float h = q.FontSize, gap = l.Rect.Top - q.Last.Bottom, k = l.FontSize / h;
                    return k > 0.75f && k < 1.33f && gap > -0.5f * h && gap < 0.7f * h
                        && Math.Abs(l.Rect.X - q.Rect.X) < h
                        && q.Last.Width > 0.75f * Math.Max(q.Rect.Width, l.Rect.Width)   // строка дошла до края — значит, перенос
                        && !(char.IsUpper(l.Text[0]) && WordCount(l.Text) <= 3 && WordCount(q.Text) <= 3);   // пункты списка похожей ширины
                });
                if (b == null) { result.Add(l); continue; }
                b.Text += " " + l.Text;
                b.Rect = RectangleF.Union(b.Rect, l.Rect);
                b.Last = l.Rect;
                b.Lines++;
            }
            return result;
        }

        static int WordCount(string s) => s.Split(' ').Length;

        public static string Wrap(string s, float font, float width)
        {
            var lines = new List<string>();
            var cur = "";
            foreach (var w in s.Split((char[])null, StringSplitOptions.RemoveEmptyEntries))
            {
                var next = cur.Length == 0 ? w : cur + " " + w;
                if (cur.Length > 0 && TextMetrics.Measurer.Measure(next, font).Width > width) { lines.Add(cur); cur = w; }
                else cur = next;
            }
            lines.Add(cur);
            return string.Join("\n", lines);
        }

        /// Элемент с переводом: занимает место исходного абзаца, шрифт уменьшается, пока текст не поместится.
        /// room — сколько пустого фона справа: туда одиночная подпись может вырасти, не мельчая.
        public static Annotation Place(TextBlock b, string text, Color bg, Color fg, float room, float imageWidth)
        {
            float m = (float)Math.Ceiling(b.FontSize * 0.12f), minFont = b.FontSize * 0.6f, font = b.FontSize;
            var r = RectangleF.Inflate(b.Rect, m, m);
            float maxWidth = r.Width + (b.Lines == 1 ? Math.Min(room, r.Width * 0.8f) : 0);
            string wrapped;
            while (true)
            {
                float pad = Annotation.CoverPadding(font);
                // одиночную подпись не переносим; межстрочный интервал шрифта выше самих букв, поэтому её высоту не проверяем
                wrapped = b.Lines == 1 ? text : Wrap(text, font, r.Width - 2 * pad);
                var s = TextMetrics.Measurer.Measure(wrapped, font);
                bool fits = s.Width + 2 * pad <= maxWidth + 1 && (b.Lines == 1 || s.Height + 2 * pad <= r.Height + 0.35f * font);
                if (fits || font <= minFont) break;
                font = Math.Max(minFont, font * 0.95f);
            }
            // первая строка ложится на базовую линию исходной; подложка при этом закрывает исходный текст целиком
            float y = Math.Max(0, Math.Min(r.Top, b.Baseline - 1.08f * font - Annotation.CoverPadding(font)));
            var a = new Annotation
            {
                Kind = Kind.Text, Color = fg, Text = wrapped, FontSize = font, Cover = bg,
                CoverSize = new SizeF(r.Width, r.Bottom - y), Points = new List<PointF> { new PointF(r.X, y) },
            };
            float over = a.TextFrame.Right - imageWidth;
            if (over > 0)
            {
                // сдвигаем влево, но правый край исходного текста должен остаться закрытым
                float x = Math.Max(0, r.X - over);
                a.Points[0] = new PointF(x, y);
                a.CoverSize = new SizeF(Math.Min(r.Right, imageWidth) - x, a.CoverSize.Height);
            }
            return a;
        }
    }

    // MARK: Выбор между распознавателями

    /// В Windows отдельный распознаватель на каждый язык, и чужой алфавит он читает похожими буквами
    /// («Настройки» → «HacTpoYlKM»). Запускаем все и для каждой строки берём самый правдоподобный вариант.
    public static class OcrChoice
    {
        const string Vowels = "aeiouyаеёиоуыэюяіїєўäöüáéíóúàèìòùâêîôûãõåæøąęıőű";

        public static float Quality(string text)
        {
            float good = 0, all = 0;
            foreach (var w in text.Split((char[])null, StringSplitOptions.RemoveEmptyEntries))
            {
                int letters = w.Count(char.IsLetter);
                if (letters == 0) continue;
                all += letters;
                if (Plausible(w)) good += letters;
            }
            return all == 0 ? 0 : good / all;
        }

        static bool Plausible(string word)
        {
            foreach (var part in word.Split("-–—/.,:;!?()[]{}<>«»\"'’“”&+@#_…".ToCharArray(), StringSplitOptions.RemoveEmptyEntries))
            {
                var l = part.Where(char.IsLetter).ToList();
                if (l.Count == 0) continue;
                bool cyr = l.Any(c => c >= 0x400 && c <= 0x52F), lat = l.Any(c => c < 0x250);
                if (cyr && lat) return false;
                if (!cyr && !lat) continue;                                  // иероглифы и прочее не оцениваем
                for (int i = 1; i < part.Length; i++)                        // «npoeKTa», «ф0рма»
                {
                    if (char.IsLower(part[i - 1]) && char.IsUpper(part[i])) return false;
                    if (i + 1 < part.Length && char.IsDigit(part[i]) && char.IsLetter(part[i - 1]) && char.IsLetter(part[i + 1])) return false;
                }
                if (l.Count > 3 && !l.All(char.IsUpper) && !l.Any(c => Vowels.IndexOf(char.ToLowerInvariant(c)) >= 0)) return false;
            }
            return true;
        }

        public static List<TextBlock> Merge(List<List<TextBlock>> variants)
        {
            float Total(List<TextBlock> v) => v.Sum(b => Quality(b.Text) * b.Text.Length);
            var order = variants.Where(v => v.Count > 0).OrderByDescending(Total).ToList();
            if (order.Count == 0) return new List<TextBlock>();
            var result = order[0].ToList();
            foreach (var other in order.Skip(1))
                foreach (var b in other)
                {
                    var same = result.Where(q => Overlap(q.Rect, b.Rect) > 0.3f).ToList();
                    float q0 = Quality(b.Text);
                    if (same.Count == 0) { if (q0 > 0.6f) result.Add(b); continue; }
                    if (q0 > same.Average(q => Quality(q.Text)) + 0.15f && b.Rect.Width > 0.7f * same.Sum(q => q.Rect.Width))
                    {
                        result.RemoveAll(same.Contains);
                        result.Add(b);
                    }
                }
            return result;
        }

        static float Overlap(RectangleF a, RectangleF b)
        {
            var i = RectangleF.Intersect(a, b);
            return i.Width * i.Height / Math.Max(1, Math.Min(a.Width * a.Height, b.Width * b.Height));
        }
    }

    // MARK: Цвета фона и текста

    /// Пиксели снимка (BGRA, строки подряд).
    public sealed class Pixels
    {
        public readonly int W, H;
        public readonly byte[] Data;
        public Pixels(int w, int h, byte[] bgra) { W = w; H = h; Data = bgra; }

        int[] At(int x, int y) { int i = (y * W + x) * 4; return new int[] { Data[i + 2], Data[i + 1], Data[i] }; }

        /// Ширина однотонной полосы цвета bg справа от рамки (до картинки, соседнего текста или края кнопки).
        public float FreeSpace(RectangleF rect, Color bg)
        {
            int start = (int)Math.Ceiling(rect.Right) + 3, y0 = Math.Max(0, (int)rect.Top), y1 = Math.Min(H - 1, (int)rect.Bottom), x = start;
            for (; x < W; x++)
                for (int y = y0; y <= y1; y++)
                {
                    int i = (y * W + x) * 4;
                    if (Math.Abs(Data[i + 2] - bg.R) > 16 || Math.Abs(Data[i + 1] - bg.G) > 16 || Math.Abs(Data[i] - bg.B) > 16) goto done;
                }
            done:
            return Math.Max(0, x - start - rect.Height * 0.4f);
        }

        /// Фон — медиана по краю рамки, текст — самые непохожие на фон пиксели внутри.
        public void Colors(RectangleF rect, out Color bg, out Color fg)
        {
            bg = Color.White; fg = Color.Black;
            int x0 = Math.Max(0, (int)rect.Left - 2), x1 = Math.Min(W - 1, (int)rect.Right + 2);
            int y0 = Math.Max(0, (int)rect.Top - 2), y1 = Math.Min(H - 1, (int)rect.Bottom + 2);
            if (x1 <= x0 || y1 <= y0) return;
            var edge = new List<int[]>();
            for (int x = x0; x <= x1; x++) { edge.Add(At(x, y0)); edge.Add(At(x, y1)); }
            for (int y = y0; y <= y1; y++) { edge.Add(At(x0, y)); edge.Add(At(x1, y)); }
            var b = Enumerable.Range(0, 3).Select(c => edge.Select(e => e[c]).OrderBy(v => v).ElementAt(edge.Count / 2)).ToArray();
            int step = Math.Max(1, (int)Math.Sqrt((x1 - x0) * (double)(y1 - y0) / 20000));
            var inner = new List<KeyValuePair<int, int[]>>();
            for (int y = y0; y <= y1; y += step)
                for (int x = x0; x <= x1; x += step)
                {
                    var c = At(x, y);
                    inner.Add(new KeyValuePair<int, int[]>(Math.Abs(c[0] - b[0]) + Math.Abs(c[1] - b[1]) + Math.Abs(c[2] - b[2]), c));
                }
            var top = inner.OrderByDescending(p => p.Key).Take(Math.Max(1, inner.Count / 25)).Select(p => p.Value).ToList();
            var f = Enumerable.Range(0, 3).Select(c => (int)top.Average(v => v[c])).ToArray();
            bg = Color.FromArgb(b[0], b[1], b[2]);
            int contrast = Enumerable.Range(0, 3).Sum(c => Math.Abs(f[c] - b[c]));
            fg = contrast >= 120 ? Color.FromArgb(f[0], f[1], f[2])
               : b[0] * 0.299 + b[1] * 0.587 + b[2] * 0.114 > 140 ? Color.Black : Color.White;
        }
    }

    // MARK: Google Переводчик (неофициальный адрес, без ключа)

    public struct Translated
    {
        public string Text, Language;
    }

    /// Этим адресом пользуются расширения браузеров. Google его не документирует: он может измениться или ограничить запросы.
    public static class GoogleTranslate
    {
        const string Url = "https://translate.googleapis.com/translate_a/t?client=gtx&sl=auto&format=text&tl=";

        /// Страница перевода картинок: туда снимок вставляется из буфера (Ctrl+V).
        public static string ImagesPage(string to) => "https://translate.google.com/?sl=auto&tl=" + Uri.EscapeDataString(to) + "&op=images";

        public static List<Translated> Translate(IList<string> texts, string to)
        {
            var result = new List<Translated>();
            var batch = new List<string>();
            int size = 0;
            void Flush()
            {
                if (batch.Count == 0) return;
                var part = Parse(Post(Url + Uri.EscapeDataString(to), string.Join("&", batch.Select(t => "q=" + Encode(t)))));
                if (part.Count != batch.Count) throw new TranslateException(Changed);
                result.AddRange(part);
                batch.Clear(); size = 0;
            }
            foreach (var t in texts)
            {
                if (batch.Count >= 100 || size + t.Length > 4000) Flush();
                batch.Add(t); size += t.Length;
            }
            Flush();
            return result;
        }

        const string Changed = "Google ответил не так, как ожидалось: возможно, адрес перевода изменился.";

        // Uri.EscapeDataString в .NET Framework не принимает очень длинные строки
        static string Encode(string s)
        {
            var sb = new StringBuilder();
            foreach (var b in Encoding.UTF8.GetBytes(s)) sb.Append('%').Append(b.ToString("X2"));
            return sb.ToString();
        }

        static string Post(string url, string body)
        {
            try
            {
#pragma warning disable SYSLIB0014
                var req = (HttpWebRequest)WebRequest.Create(url);
#pragma warning restore SYSLIB0014
                req.Method = "POST";
                req.ContentType = "application/x-www-form-urlencoded;charset=utf-8";
                req.UserAgent = "Mozilla/5.0";
                req.Timeout = req.ReadWriteTimeout = 15000;
                var data = Encoding.ASCII.GetBytes(body);
                using (var s = req.GetRequestStream()) s.Write(data, 0, data.Length);
                using (var resp = req.GetResponse())
                using (var r = new StreamReader(resp.GetResponseStream(), Encoding.UTF8)) return r.ReadToEnd();
            }
            catch (WebException e) when (e.Response is HttpWebResponse r)
            {
                int code = (int)r.StatusCode;
                r.Close();
                throw new TranslateException(code == 429 || code == 403
                    ? "Google временно ограничил запросы с этого компьютера. Попробуйте позже."
                    : "Google вернул ошибку " + code + ".");
            }
            catch (WebException)
            {
                throw new TranslateException("Нет связи с Google Переводчиком. Проверьте подключение к интернету.");
            }
        }

        /// Ответ: [["перевод","en"],…]
        public static List<Translated> Parse(string json)
        {
            int i = 0;
            object root;
            try { root = Value(json, ref i); }
            catch (Exception) { throw new TranslateException(Changed); }
            var list = new List<Translated>();
            foreach (var item in root as List<object> ?? throw new TranslateException(Changed))
            {
                if (!(item is List<object> p) || p.Count < 2 || !(p[0] is string t) || !(p[1] is string l)) throw new TranslateException(Changed);
                list.Add(new Translated { Text = t, Language = l });
            }
            return list;
        }

        // Разбор JSON: здесь нужны только массивы и строки
        static object Value(string s, ref int i)
        {
            Skip(s, ref i);
            if (s[i] == '[')
            {
                var list = new List<object>();
                i++; Skip(s, ref i);
                if (s[i] == ']') { i++; return list; }
                while (true)
                {
                    list.Add(Value(s, ref i));
                    Skip(s, ref i);
                    if (s[i] == ',') { i++; continue; }
                    if (s[i] == ']') { i++; return list; }
                    throw new FormatException();
                }
            }
            if (s[i] != '"') throw new FormatException();
            var sb = new StringBuilder();
            for (i++; s[i] != '"'; i++)
            {
                if (s[i] != '\\') { sb.Append(s[i]); continue; }
                switch (s[++i])
                {
                    case 'n': sb.Append('\n'); break;
                    case 't': sb.Append('\t'); break;
                    case 'r': case 'b': case 'f': break;
                    case 'u': sb.Append((char)Convert.ToInt32(s.Substring(i + 1, 4), 16)); i += 4; break;
                    default: sb.Append(s[i]); break;
                }
            }
            i++;
            return sb.ToString();
        }

        static void Skip(string s, ref int i) { while (char.IsWhiteSpace(s[i])) i++; }
    }

    // MARK: Весь перевод: блоки → готовые элементы

    public static class ImageTranslator
    {
        /// Код языка Windows в обозначениях Google.
        public static string GoogleCode(string culture)
        {
            var two = culture.Split('-')[0].ToLowerInvariant();
            if (two == "zh") return culture.IndexOf("Hant", StringComparison.OrdinalIgnoreCase) >= 0 || culture.EndsWith("TW") || culture.EndsWith("HK")
                                    ? "zh-TW" : "zh-CN";
            return two == "he" ? "iw" : two == "nb" || two == "nn" ? "no" : two;
        }

        /// Чужой текст переводится на язык системы; если снимок уже на нём — на английский.
        public static List<Annotation> Build(List<TextBlock> blocks, Pixels px, string home, Func<IList<string>, string, List<Translated>> translate)
        {
            // без букв (числа, значки) переводить нечего; одиночные буквы обычно неверно прочитанные иконки
            var worded = blocks.Where(b => b.Text.Count(char.IsLetter) >= 2).ToList();
            if (worded.Count == 0) throw new TranslateException("На снимке не нашлось текста.");
            var tr = translate(worded.Select(b => b.Text).ToList(), home);
            bool cyrHome = home == "ru" || home == "uk" || home == "bg" || home == "be";
            bool IsHome(int i)
            {
                // язык коротких подписей Google путает — кириллицу и латиницу различаем по алфавиту
                if (cyrHome && worded[i].Text.Count(c => c >= 0x400 && c <= 0x52F) * 2 <= worded[i].Text.Count(char.IsLetter)) return false;
                return tr[i].Language.Split('-')[0] == home.Split('-')[0] || (cyrHome && worded[i].Text.Length < 20);
            }
            var foreign = Enumerable.Range(0, worded.Count).Where(i => !IsHome(i)).ToList();
            var pairs = new List<KeyValuePair<TextBlock, string>>();
            if (foreign.Sum(i => worded[i].Text.Length) * 5 >= worded.Sum(b => b.Text.Length))
                foreach (var i in foreign) pairs.Add(new KeyValuePair<TextBlock, string>(worded[i], tr[i].Text));
            else
            {
                var own = Enumerable.Range(0, worded.Count).Where(IsHome).Select(i => worded[i]).ToList();
                var back = translate(own.Select(b => b.Text).ToList(), home == "en" ? "ru" : "en");
                for (int i = 0; i < own.Count; i++) pairs.Add(new KeyValuePair<TextBlock, string>(own[i], back[i].Text));
            }
            var result = new List<Annotation>();
            foreach (var p in pairs)
            {
                if (string.IsNullOrWhiteSpace(p.Value) || p.Value.Trim() == p.Key.Text.Trim()) continue;   // имена, марки
                px.Colors(p.Key.Rect, out var bg, out var fg);
                result.Add(TextLayout.Place(p.Key, p.Value.Trim(), bg, fg, px.FreeSpace(p.Key.Rect, bg), px.W));
            }
            if (result.Count == 0) throw new TranslateException("Переводить нечего: перевод совпал с исходным текстом.");
            return result;
        }
    }
}
