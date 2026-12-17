namespace Glossa.Core;

public readonly record struct ScreenPoint(double X, double Y)
{
    public static readonly ScreenPoint Zero = new(0, 0);
}

public readonly record struct ScreenSize(double Width, double Height)
{
    public static readonly ScreenSize Zero = new(0, 0);
}

public readonly record struct ScreenRect(double X, double Y, double Width, double Height)
{
    public static readonly ScreenRect Zero = new(0, 0, 0, 0);

    public double MinX => Width >= 0 ? X : X + Width;
    public double MaxX => Width >= 0 ? X + Width : X;
    public double MinY => Height >= 0 ? Y : Y + Height;
    public double MaxY => Height >= 0 ? Y + Height : Y;
    public double MidX => (MinX + MaxX) * 0.5;
    public double MidY => (MinY + MaxY) * 0.5;
    public ScreenPoint Origin => new(MinX, MinY);
    public ScreenSize Size => new(Math.Abs(Width), Math.Abs(Height));
    public bool IsEmpty => Size.Width <= 0 || Size.Height <= 0;

    public ScreenRect Standardized => new(MinX, MinY, Math.Abs(Width), Math.Abs(Height));

    public ScreenRect? Intersection(ScreenRect other)
    {
        var a = Standardized;
        var b = other.Standardized;
        var minX = Math.Max(a.X, b.X);
        var minY = Math.Max(a.Y, b.Y);
        var maxX = Math.Min(a.MaxX, b.MaxX);
        var maxY = Math.Min(a.MaxY, b.MaxY);
        return maxX >= minX && maxY >= minY
            ? new ScreenRect(minX, minY, maxX - minX, maxY - minY)
            : null;
    }

    public bool Intersects(ScreenRect other) =>
        Intersection(other) is { Width: > 0, Height: > 0 };

    public bool Contains(ScreenRect other)
    {
        var a = Standardized;
        var b = other.Standardized;
        return b.MinX >= a.MinX && b.MaxX <= a.MaxX && b.MinY >= a.MinY && b.MaxY <= a.MaxY;
    }

    public bool Contains(ScreenPoint point)
    {
        var a = Standardized;
        return point.X >= a.MinX && point.X <= a.MaxX && point.Y >= a.MinY && point.Y <= a.MaxY;
    }

    public ScreenRect Union(ScreenRect other)
    {
        if (IsEmpty) return other.Standardized;
        if (other.IsEmpty) return Standardized;
        var a = Standardized;
        var b = other.Standardized;
        var minX = Math.Min(a.MinX, b.MinX);
        var minY = Math.Min(a.MinY, b.MinY);
        var maxX = Math.Max(a.MaxX, b.MaxX);
        var maxY = Math.Max(a.MaxY, b.MaxY);
        return new ScreenRect(minX, minY, maxX - minX, maxY - minY);
    }

    public ScreenRect OffsetBy(double dx, double dy) => new(X + dx, Y + dy, Width, Height);
}

public static class RegionGeometry
{
    public const double MinimumSize = 4.0;

    public static ScreenRect Selection(ScreenPoint start, ScreenPoint end, ScreenRect display)
    {
        var a = Clamp(start, display);
        var b = Clamp(end, display);
        return new ScreenRect(
            Math.Min(a.X, b.X),
            Math.Min(a.Y, b.Y),
            Math.Abs(a.X - b.X),
            Math.Abs(a.Y - b.Y));
    }

    public static ScreenPoint Clamp(ScreenPoint point, ScreenRect display)
    {
        var d = display.Standardized;
        return new ScreenPoint(
            Math.Clamp(point.X, d.MinX, d.MaxX),
            Math.Clamp(point.Y, d.MinY, d.MaxY));
    }

    public static bool IsLargeEnough(ScreenRect selection)
    {
        var s = selection.Standardized;
        return s.Width >= MinimumSize && s.Height >= MinimumSize;
    }

    // WHY: Rounding outward must account for subpixel noise introduced by monitor scaling.
    public static ScreenRect? PixelRect(ScreenRect selection, ScreenRect display, ScreenSize pixelSize)
    {
        var d = display.Standardized;
        if (d.Width <= 0 || d.Height <= 0 || selection.Intersection(d) is not { } covered || covered.Width <= 0 || covered.Height <= 0)
        {
            return null;
        }

        var scaleX = pixelSize.Width / d.Width;
        var scaleY = pixelSize.Height / d.Height;
        var minX = Outward((covered.MinX - d.MinX) * scaleX, roundUp: false);
        var maxX = Outward((covered.MaxX - d.MinX) * scaleX, roundUp: true);
        var minY = Outward((covered.MinY - d.MinY) * scaleY, roundUp: false);
        var maxY = Outward((covered.MaxY - d.MinY) * scaleY, roundUp: true);

        var clampedX = Math.Max(minX, 0);
        var clampedY = Math.Max(minY, 0);
        var rect = new ScreenRect(
            clampedX,
            clampedY,
            Math.Min(maxX, pixelSize.Width) - clampedX,
            Math.Min(maxY, pixelSize.Height) - clampedY);

        return rect.Width >= 1 && rect.Height >= 1 ? rect : null;
    }

    public static (int Width, int Height) PixelSize(ScreenRect selection, ScreenRect display, ScreenSize pixelSize) =>
        PixelRect(selection, display, pixelSize) is { } rect
            ? ((int)rect.Width, (int)rect.Height)
            : (0, 0);

    private static double Outward(double value, bool roundUp)
    {
        var nearest = Math.Round(value, MidpointRounding.AwayFromZero);
        if (Math.Abs(value - nearest) < 0.001)
        {
            return nearest;
        }

        return roundUp ? Math.Ceiling(value) : Math.Floor(value);
    }
}

public sealed class RegionDrag
{
    private readonly ScreenRect _display;
    private ScreenPoint _anchor;
    private ScreenPoint _pointer;
    private (double Dx, double Dy) _adjustment;

    public ScreenPoint Corner { get; private set; }
    public ScreenRect Rect => RegionGeometry.Selection(_anchor, Corner, _display);

    public RegionDrag(ScreenPoint start, ScreenRect display)
    {
        _display = display.Standardized;
        _anchor = RegionGeometry.Clamp(start, _display);
        Corner = _anchor;
        _pointer = start;
    }

    public void Update(ScreenPoint point, bool moving)
    {
        if (moving)
        {
            Move(point.X - _pointer.X, point.Y - _pointer.Y);
            _adjustment = (Corner.X - point.X, Corner.Y - point.Y);
        }
        else
        {
            Corner = RegionGeometry.Clamp(new ScreenPoint(point.X + _adjustment.Dx, point.Y + _adjustment.Dy), _display);
        }

        _pointer = point;
    }

    public void Nudge(double dx, double dy, bool moving)
    {
        if (moving)
        {
            Move(dx, dy);
        }
        else
        {
            Corner = RegionGeometry.Clamp(new ScreenPoint(Corner.X + dx, Corner.Y + dy), _display);
        }

        _adjustment = (Corner.X - _pointer.X, Corner.Y - _pointer.Y);
    }

    private void Move(double dx, double dy)
    {
        var bounds = Rect;
        var x = Math.Clamp(dx, _display.MinX - bounds.MinX, _display.MaxX - bounds.MaxX);
        var y = Math.Clamp(dy, _display.MinY - bounds.MinY, _display.MaxY - bounds.MaxY);
        _anchor = new ScreenPoint(_anchor.X + x, _anchor.Y + y);
        Corner = new ScreenPoint(Corner.X + x, Corner.Y + y);
    }
}

public sealed record RecognizedSegment(int Start, int Length, ScreenRect Box)
{
    public int End => Start + Length;
}

public sealed record RecognizedLine(
    string Text,
    ScreenRect Box,
    IReadOnlyList<RecognizedSegment>? Segments = null)
{
    public IReadOnlyList<RecognizedSegment> EffectiveSegments => Segments ?? [];
}

public sealed record ScreenText(
    IReadOnlyList<RecognizedLine> Lines,
    IReadOnlyList<ScreenRect>? Unreadable = null)
{
    public IReadOnlyList<ScreenRect> UnreadableRegions => Unreadable ?? [];

    public IReadOnlyList<RecognizedLine>? LinesIn(ScreenRect region)
    {
        var reg = region.Standardized;
        if (UnreadableRegions.Any(u => reg.Intersects(u)))
        {
            return null;
        }

        var result = new List<RecognizedLine>();
        foreach (var line in Lines)
        {
            if (line.Box.Intersection(reg) is not { } seen ||
                seen.Height < line.Box.Height * 0.5 ||
                seen.Width <= 0)
            {
                continue;
            }

            var startsInside = line.Box.MinX >= reg.MinX - 2;
            var endsInside = line.Box.MaxX <= reg.MaxX + 2;
            if (startsInside && endsInside)
            {
                result.Add(MoveInto(line, reg));
                continue;
            }

            if (!EveryWordHasABox(line))
            {
                return null;
            }

            var words = SeparateWords(line);
            var first = -1;
            var last = -1;
            for (var i = 0; i < words.Count; i++)
            {
                var midX = words[i].Box.MidX;
                if (midX >= reg.MinX && midX <= reg.MaxX)
                {
                    if (first < 0) first = i;
                    last = i;
                }
            }

            if (first < 0 || last < 0)
            {
                continue;
            }

            for (var i = first; i <= last; i++)
            {
                var midX = words[i].Box.MidX;
                if (midX < reg.MinX || midX > reg.MaxX)
                {
                    return null;
                }
            }

            var part = Cut(line, words, first, last, startsInside, endsInside);
            result.Add(MoveInto(part, reg));
        }

        return result.Count == 0 ? null : result;
    }

    private static bool EveryWordHasABox(RecognizedLine line)
    {
        var segments = line.EffectiveSegments;
        if (segments.Count == 0)
        {
            return false;
        }

        var covered = new bool[line.Text.Length];
        foreach (var seg in segments)
        {
            if (seg.Box.IsEmpty) continue;
            var end = Math.Min(line.Text.Length, seg.End);
            for (var i = Math.Max(0, seg.Start); i < end; i++)
            {
                covered[i] = true;
            }
        }

        for (var i = 0; i < line.Text.Length; i++)
        {
            if (!covered[i] && char.IsLetterOrDigit(line.Text[i]))
            {
                return false;
            }
        }

        return true;
    }

    private static List<RecognizedSegment> SeparateWords(RecognizedLine line)
    {
        var nonEmpty = line.EffectiveSegments.Where(s => !s.Box.IsEmpty).ToList();
        var result = new List<RecognizedSegment>(nonEmpty.Count);
        var index = 0;

        while (index < nonEmpty.Count)
        {
            var box = nonEmpty[index].Box;
            var end = index + 1;
            while (end < nonEmpty.Count)
            {
                var inter = nonEmpty[end].Box.Intersection(box);
                var interWidth = inter?.Width ?? 0;
                if (interWidth <= Math.Min(nonEmpty[end].Box.Width, box.Width) * 0.5)
                {
                    break;
                }
                end++;
            }

            var startChar = nonEmpty[index].Start;
            var totalChars = nonEmpty[end - 1].End - startChar;
            for (var k = index; k < end; k++)
            {
                var word = nonEmpty[k];
                if (end <= index + 1 || totalChars <= 0)
                {
                    result.Add(word);
                    continue;
                }

                var step = box.Width / totalChars;
                var slicedBox = new ScreenRect(
                    box.MinX + (word.Start - startChar) * step,
                    box.MinY,
                    word.Length * step,
                    box.Height);
                result.Add(new RecognizedSegment(word.Start, word.Length, slicedBox));
            }

            index = end;
        }

        return result;
    }

    private static RecognizedLine Cut(
        RecognizedLine line,
        List<RecognizedSegment> words,
        int first,
        int last,
        bool startsInside,
        bool endsInside)
    {
        var text = line.Text;
        var start = startsInside && first == 0 ? 0 : words[first].Start;
        var end = words[last].End;
        var next = last == words.Count - 1 ? text.Length : words[last + 1].Start;

        if (endsInside && last == words.Count - 1)
        {
            end = text.Length;
        }
        else if (end < next)
        {
            var gapLen = 0;
            while (end + gapLen < next && !char.IsWhiteSpace(text[end + gapLen]))
            {
                gapLen++;
            }

            if (end + gapLen < next || next == text.Length)
            {
                end += gapLen;
            }
        }

        var span = ScreenRect.Zero;
        var keptSegments = new List<RecognizedSegment>(last - first + 1);
        for (var i = first; i <= last; i++)
        {
            var w = words[i];
            span = i == first ? w.Box : span.Union(w.Box);
            keptSegments.Add(new RecognizedSegment(w.Start - start, w.Length, w.Box));
        }

        return new RecognizedLine(
            text[start..end],
            new ScreenRect(span.MinX, line.Box.MinY, span.Width, line.Box.Height),
            keptSegments);
    }

    private static RecognizedLine MoveInto(RecognizedLine line, ScreenRect region)
    {
        static ScreenRect Local(ScreenRect box, ScreenRect reg)
        {
            var seen = box.Intersection(reg) ?? box;
            return seen.OffsetBy(-reg.MinX, -reg.MinY);
        }

        var movedSegments = line.EffectiveSegments
            .Select(s => new RecognizedSegment(s.Start, s.Length, Local(s.Box, region)))
            .ToList();

        return new RecognizedLine(line.Text, Local(line.Box, region), movedSegments);
    }
}
