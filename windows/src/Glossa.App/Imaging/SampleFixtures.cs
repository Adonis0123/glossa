using System.Globalization;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Glossa.Core;

namespace Glossa.App.Imaging;

public sealed record ImageDocumentFixture(
    BitmapSource Bitmap,
    IReadOnlyList<OcrParagraph> Paragraphs,
    IReadOnlyDictionary<string, string> StubTranslations);

public static class SampleFixtures
{
    public const string PracticeBookingCode = "MAPLE42";

    public static ImageDocumentFixture CreatePracticeTicket(double dpi = 144.0)
    {
        const double dipWidth = 552;
        const double dipHeight = 304;
        var scale = dpi / 96.0;
        var pxWidth = (int)Math.Round(dipWidth * scale);
        var pxHeight = (int)Math.Round(dipHeight * scale);

        var visual = new DrawingVisual();
        var paragraphs = new List<OcrParagraph>();

        using (var dc = visual.RenderOpen())
        {
            var cardBrush = CreateFrozenBrush(0xFF, 0xFF, 0xFF);
            var borderPen = new Pen(CreateFrozenBrush(0xDF, 0xE1, 0xE8), 1.0);
            borderPen.Freeze();
            dc.DrawRoundedRectangle(cardBrush, borderPen, new Rect(0, 0, dipWidth, dipHeight), 10, 10);

            var skyGradient = new LinearGradientBrush(
                Color.FromRgb(0x1E, 0x2B, 0x4D),
                Color.FromRgb(0x4A, 0x6B, 0xA8),
                new Point(0, 0),
                new Point(0, 1));
            skyGradient.Freeze();
            dc.PushClip(new RectangleGeometry(new Rect(1, 1, dipWidth - 2, 114), 9, 9));
            dc.DrawRectangle(skyGradient, null, new Rect(0, 0, dipWidth, 116));

            DrawPolygon(dc, CreateFrozenBrush(0x6D, 0x89, 0xBD), [new(0, 116), new(95, 44), new(195, 96), new(310, 34), new(430, 92), new(515, 48), new(552, 84), new(552, 116)]);
            DrawPolygon(dc, CreateFrozenBrush(0xE8, 0xEE, 0xFA), [new(95, 44), new(122, 60), new(82, 58)]);
            DrawPolygon(dc, CreateFrozenBrush(0xF3, 0xF6, 0xFD), [new(310, 34), new(342, 56), new(296, 52)]);
            DrawPolygon(dc, CreateFrozenBrush(0x28, 0x39, 0x5E), [new(0, 116), new(140, 68), new(260, 110), new(395, 62), new(552, 116)]);
            dc.Pop();

            var serif = new Typeface(new FontFamily("Georgia, Segoe UI"), FontStyles.Normal, FontWeights.Bold, FontStretches.Normal);
            var sansSemi = new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            var sansReg = new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            var monoSemi = new Typeface(new FontFamily("Cascadia Mono, Consolas"), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);

            var fg = CreateFrozenBrush(0x1C, 0x22, 0x2B);
            var muted = CreateFrozenBrush(0x60, 0x64, 0x6C);
            var accent = CreateFrozenBrush(0x3A, 0x5B, 0xC7);
            var dividerPen = new Pen(CreateFrozenBrush(0xDF, 0xE1, 0xE8), 1.0);
            dividerPen.Freeze();

            paragraphs.Add(DrawTrackedParagraph(dc, "p1", "Vancouver to Jasper", serif, 24, fg, 26, 128, scale));
            paragraphs.Add(DrawTrackedParagraph(dc, "p2", "MOUNTAIN RAIL", sansSemi, 12, accent, 418, 137, scale));

            dc.DrawLine(dividerPen, new Point(0, 170), new Point(dipWidth, 170));

            paragraphs.Add(DrawTrackedParagraph(dc, "p3", "Departure time", sansSemi, 12, muted, 26, 184, scale));
            paragraphs.Add(DrawTrackedParagraph(dc, "p4", "09:24", monoSemi, 20, fg, 26, 205, scale));

            paragraphs.Add(DrawTrackedParagraph(dc, "p5", "Train platform", sansSemi, 12, muted, 166, 184, scale));
            paragraphs.Add(DrawTrackedParagraph(dc, "p6", "12", monoSemi, 20, fg, 166, 205, scale));

            paragraphs.Add(DrawTrackedParagraph(dc, "p7", "Seat", sansSemi, 12, muted, 300, 184, scale));
            paragraphs.Add(DrawTrackedParagraph(dc, "p8", "8A", monoSemi, 20, fg, 300, 205, scale));

            dc.DrawLine(dividerPen, new Point(382, 184), new Point(382, 234));

            paragraphs.Add(DrawTrackedParagraph(dc, "p9", "Booking code", sansSemi, 12, muted, 406, 184, scale));
            paragraphs.Add(DrawTrackedParagraph(dc, "p10", PracticeBookingCode, monoSemi, 20, accent, 406, 205, scale));

            dc.DrawLine(dividerPen, new Point(0, 248), new Point(dipWidth, 248));

            paragraphs.Add(DrawTrackedParagraph(dc, "p11", "Enjoy Rocky Mountain views along the way.", sansReg, 14, muted, 26, 263, scale));
        }

        var rtb = new RenderTargetBitmap(pxWidth, pxHeight, dpi, dpi, PixelFormats.Pbgra32);
        rtb.Render(visual);
        rtb.Freeze();

        var translations = new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["Vancouver to Jasper"] = "温哥华 至 贾斯珀",
            ["MOUNTAIN RAIL"] = "落基山铁路",
            ["Departure time"] = "发车时间",
            ["09:24"] = "09:24",
            ["Train platform"] = "站台",
            ["12"] = "12",
            ["Seat"] = "座位",
            ["8A"] = "8A",
            ["Booking code"] = "预订码",
            [PracticeBookingCode] = PracticeBookingCode,
            ["Enjoy Rocky Mountain views along the way."] = "沿途尽享落基山脉壮丽风光。"
        };

        return new ImageDocumentFixture(rtb, paragraphs, translations);
    }

    public static ImageDocumentFixture CreateWorkspaceSample(double dpi = 144.0)
    {
        const double dipWidth = 580;
        const double dipHeight = 330;
        var scale = dpi / 96.0;
        var pxWidth = (int)Math.Round(dipWidth * scale);
        var pxHeight = (int)Math.Round(dipHeight * scale);

        var visual = new DrawingVisual();
        var paragraphs = new List<OcrParagraph>();

        using (var dc = visual.RenderOpen())
        {
            dc.DrawRoundedRectangle(CreateFrozenBrush(0xFA, 0xFB, 0xFE), null, new Rect(0, 0, dipWidth, dipHeight), 8, 8);

            dc.DrawRoundedRectangle(CreateFrozenBrush(0xE7, 0xEC, 0xFB), null, new Rect(22, 20, dipWidth - 44, 54), 8, 8);

            var cardBorder = new Pen(CreateFrozenBrush(0xDF, 0xE1, 0xE8), 1.0);
            cardBorder.Freeze();
            dc.DrawRoundedRectangle(CreateFrozenBrush(0xFF, 0xFF, 0xFF), cardBorder, new Rect(22, 88, dipWidth - 44, 102), 8, 8);
            dc.DrawRoundedRectangle(CreateFrozenBrush(0xFF, 0xFF, 0xFF), cardBorder, new Rect(22, 204, dipWidth - 44, 102), 8, 8);

            var titleFace = new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.Bold, FontStretches.Normal);
            var subFace = new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            var bodyFace = new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);

            var fg = CreateFrozenBrush(0x1C, 0x22, 0x2B);
            var accent = CreateFrozenBrush(0x3A, 0x5B, 0xC7);
            var body = CreateFrozenBrush(0x33, 0x39, 0x45);

            paragraphs.Add(DrawTrackedParagraph(dc, "w1", "Welcome to Glossa", titleFace, 21, accent, 38, 33, scale));

            paragraphs.Add(DrawTrackedParagraph(dc, "w2", "Hover & Selection Lookup", subFace, 14.5, fg, 38, 102, scale));
            paragraphs.Add(DrawMultilineTrackedParagraph(
                dc,
                "w3",
                "Point at any sentence on screen and press F5.\nGlossa translates it right next to your pointer.",
                bodyFace,
                13.5,
                body,
                38,
                128,
                scale));

            paragraphs.Add(DrawTrackedParagraph(dc, "w4", "Screen Region & Image Text", subFace, 14.5, fg, 38, 218, scale));
            paragraphs.Add(DrawMultilineTrackedParagraph(
                dc,
                "w5",
                "Press F6 and drag to translate an image region,\nor press Shift+F6 to copy recognized words locally.",
                bodyFace,
                13.5,
                body,
                38,
                244,
                scale));
        }

        var rtb = new RenderTargetBitmap(pxWidth, pxHeight, dpi, dpi, PixelFormats.Pbgra32);
        rtb.Render(visual);
        rtb.Freeze();

        var translations = new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["Welcome to Glossa"] = "欢迎使用 Glossa",
            ["Hover & Selection Lookup"] = "指向与划词翻译",
            ["Point at any sentence on screen and press F5.\nGlossa translates it right next to your pointer."] =
                "指向屏幕上任意句子并按 F5，译文就会直接显示在光标旁。",
            ["Screen Region & Image Text"] = "区域截图与图片选词",
            ["Press F6 and drag to translate an image region,\nor press Shift+F6 to copy recognized words locally."] =
                "按 F6 框选屏幕区域即可翻译图片，或按 Shift+F6 仅在本机识别并复制文字。"
        };

        return new ImageDocumentFixture(rtb, paragraphs, translations);
    }

    private static OcrParagraph DrawTrackedParagraph(
        DrawingContext dc,
        string id,
        string text,
        Typeface typeface,
        double fontSizeDip,
        Brush brush,
        double xDip,
        double yDip,
        double scale)
    {
        var ft = new FormattedText(
            text,
            CultureInfo.InvariantCulture,
            FlowDirection.LeftToRight,
            typeface,
            fontSizeDip,
            brush,
            scale);
        dc.DrawText(ft, new Point(xDip, yDip));

        var words = BuildWordBoxes(text, typeface, fontSizeDip, brush, xDip, yDip, scale);
        return new OcrParagraph(
            id,
            text,
            xDip * scale,
            yDip * scale,
            Math.Ceiling(ft.Width * scale),
            Math.Ceiling(ft.Height * scale),
            words);
    }

    private static OcrParagraph DrawMultilineTrackedParagraph(
        DrawingContext dc,
        string id,
        string text,
        Typeface typeface,
        double fontSizeDip,
        Brush brush,
        double xDip,
        double yDip,
        double scale)
    {
        var lines = text.Split('\n');
        var allWords = new List<OcrWordBox>();
        var maxWidthPx = 0.0;
        var curYDip = yDip;

        foreach (var line in lines)
        {
            var ft = new FormattedText(
                line,
                CultureInfo.InvariantCulture,
                FlowDirection.LeftToRight,
                typeface,
                fontSizeDip,
                brush,
                scale);
            dc.DrawText(ft, new Point(xDip, curYDip));
            allWords.AddRange(BuildWordBoxes(line, typeface, fontSizeDip, brush, xDip, curYDip, scale));
            maxWidthPx = Math.Max(maxWidthPx, ft.Width * scale);
            curYDip += ft.Height + 3;
        }

        var totalHeightPx = Math.Ceiling((curYDip - yDip - 3) * scale);
        return new OcrParagraph(id, text, xDip * scale, yDip * scale, Math.Ceiling(maxWidthPx), totalHeightPx, allWords);
    }

    private static IReadOnlyList<OcrWordBox> BuildWordBoxes(
        string line,
        Typeface typeface,
        double fontSizeDip,
        Brush brush,
        double lineXDip,
        double lineYDip,
        double scale)
    {
        var boxes = new List<OcrWordBox>();
        var tokens = line.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        var searchFrom = 0;

        foreach (var token in tokens)
        {
            var idx = line.IndexOf(token, searchFrom, StringComparison.Ordinal);
            if (idx < 0)
            {
                continue;
            }

            var prefix = line[..idx];
            var prefixFt = new FormattedText(prefix, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, typeface, fontSizeDip, brush, scale);
            var tokenFt = new FormattedText(token, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, typeface, fontSizeDip, brush, scale);

            var xPx = (lineXDip + prefixFt.WidthIncludingTrailingWhitespace) * scale;
            var yPx = lineYDip * scale;
            boxes.Add(new OcrWordBox(
                token,
                Math.Round(xPx, 1),
                Math.Round(yPx, 1),
                Math.Max(6, Math.Round(tokenFt.Width * scale, 1)),
                Math.Max(10, Math.Round(tokenFt.Height * scale, 1))));

            searchFrom = idx + token.Length;
        }

        return boxes;
    }

    private static void DrawPolygon(DrawingContext dc, Brush fill, ReadOnlySpan<Point> points)
    {
        var geom = new StreamGeometry();
        using (var ctx = geom.Open())
        {
            ctx.BeginFigure(points[0], isFilled: true, isClosed: true);
            for (var i = 1; i < points.Length; i++)
            {
                ctx.LineTo(points[i], isStroked: false, isSmoothJoin: false);
            }
        }

        geom.Freeze();
        dc.DrawGeometry(fill, null, geom);
    }

    private static SolidColorBrush CreateFrozenBrush(byte r, byte g, byte b)
    {
        var brush = new SolidColorBrush(Color.FromRgb(r, g, b));
        brush.Freeze();
        return brush;
    }
}
