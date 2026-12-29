// Распознавание текста средствами Windows 10/11 (Windows.Media.Ocr). Работает на самом компьютере, без интернета.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Linq;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Threading;
using Windows.Foundation;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using Windows.Storage.Streams;

namespace Shot
{
    static class Ocr
    {
        const string AddEnglish = "Добавьте английский: Параметры → Время и язык → Язык и регион → Добавить язык → English (United States). "
                                + "Или нажмите «Google» — там текст распознаёт сам Google.";

        static Ocr()
        {
            // Exe собран с версией сборки из NuGet, а в Windows встроена 4.0.0.0 — при несовпадении берём встроенную
            AppDomain.CurrentDomain.AssemblyResolve += (s, e) =>
                e.Name.StartsWith("System.Runtime.WindowsRuntime,") && !e.Name.Contains("Version=4.0.0.0")
                    ? Assembly.Load("System.Runtime.WindowsRuntime, Version=4.0.0.0, Culture=neutral, PublicKeyToken=b77a5c561934e089")
                    : null;
        }

        /// Пиксели картинки в BGRA.
        public static Pixels Read(Bitmap bmp)
        {
            var d = bmp.LockBits(new Rectangle(0, 0, bmp.Width, bmp.Height), ImageLockMode.ReadOnly, PixelFormat.Format32bppRgb);
            try
            {
                var data = new byte[bmp.Width * bmp.Height * 4];
                for (int y = 0; y < bmp.Height; y++) Marshal.Copy(IntPtr.Add(d.Scan0, y * d.Stride), data, y * bmp.Width * 4, bmp.Width * 4);
                for (int i = 3; i < data.Length; i += 4) data[i] = 255;
                return new Pixels(bmp.Width, bmp.Height, data);
            }
            finally { bmp.UnlockBits(d); }
        }

        /// Вызывать из фонового потока. shot после вызова не нужен — его освобождает вызывающий.
        public static List<TextBlock> Recognize(Bitmap shot, float imgScale) => Run(shot, imgScale);

        // Отдельный метод: типы Windows подгружаются только при его запуске, уже после подписки в статическом конструкторе
        [MethodImpl(MethodImplOptions.NoInlining)]
        static List<TextBlock> Run(Bitmap shot, float imgScale)
        {
            var languages = OcrEngine.AvailableRecognizerLanguages.ToList();
            if (languages.Count == 0) throw new TranslateException("В Windows не установлено распознавание текста. " + AddEnglish);

            // Мелкий экранный текст распознаётся лучше, если снимок увеличить; слишком большой Windows не принимает
            float max = OcrEngine.MaxImageDimension;
            float k = Math.Min(Math.Max(1, 2 / Math.Max(imgScale, 0.5f)), max / Math.Max(shot.Width, shot.Height));
            var variants = new List<List<TextBlock>>();
            using (var sb = ToSoftwareBitmap(shot, k))
                foreach (var l in languages.Take(6))
                {
                    var engine = OcrEngine.TryCreateFromLanguage(l);
                    if (engine == null) continue;
                    variants.Add(Wait(engine.RecognizeAsync(sb)).Lines.SelectMany(line => TextLayout.SplitLine(line.Words.Select(w =>
                    {
                        var r = w.BoundingRect;
                        return new OcrWord(w.Text, new RectangleF((float)r.X / k, (float)r.Y / k, (float)r.Width / k, (float)r.Height / k));
                    }))).ToList());
                }
            var lines = OcrChoice.Merge(variants);

            var nonLatin = new[] { "ru", "uk", "bg", "be", "sr", "el", "zh", "ja", "ko", "ar", "he", "th", "hi" };
            bool latin = languages.Any(l => l.LanguageTag.StartsWith("sr-Latn") || !nonLatin.Contains(l.LanguageTag.Split('-')[0]));
            float quality = lines.Count == 0 ? 0 : lines.Average(l => OcrChoice.Quality(l.Text));
            if (!latin && quality < 0.6f)
                throw new TranslateException("Не удалось прочитать текст: в Windows нет распознавания латиницы. " + AddEnglish);
            return TextLayout.Paragraphs(lines);
        }

        static SoftwareBitmap ToSoftwareBitmap(Bitmap src, float k)
        {
            int w = Math.Max(40, (int)(src.Width * k)), h = Math.Max(40, (int)(src.Height * k));   // меньше 40 Windows не распознаёт
            using (var bmp = new Bitmap(w, h, PixelFormat.Format32bppRgb))
            {
                using (var g = Graphics.FromImage(bmp))
                {
                    g.Clear(Color.White);
                    g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                    g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                    g.DrawImage(src, new RectangleF(0, 0, src.Width * k, src.Height * k), new RectangleF(0, 0, src.Width, src.Height), GraphicsUnit.Pixel);
                }
                using (var writer = new DataWriter())
                {
                    writer.WriteBytes(Read(bmp).Data);
                    return SoftwareBitmap.CreateCopyFromBuffer(writer.DetachBuffer(), BitmapPixelFormat.Bgra8, w, h, BitmapAlphaMode.Premultiplied);
                }
            }
        }

        static T Wait<T>(IAsyncOperation<T> op)
        {
            while (op.Status == AsyncStatus.Started) Thread.Sleep(5);
            return op.GetResults();   // при ошибке бросит исключение
        }
    }
}
