using System.Text.RegularExpressions;

namespace RailLog.API.Services;

internal enum TicketFontFamily { Song, Hei, Arial, TrainCode, IdCode, NewWei, YouYuan, Times, LiSu, Shanggu, Gothic, KingHwa }

internal readonly record struct TicketFont(float Size, TicketFontFamily Family = TicketFontFamily.Song,
    bool Bold = false);
internal readonly record struct TicketTextMetrics(float Width, float Height, float InkBottom);
// 墨迹上下沿（相对绘制 y），只给 06 版做混排对齐用。
internal readonly record struct TicketTextInk(float Top, float Bottom, float Left, float Right);
internal readonly record struct TicketColor(byte A, byte R, byte G, byte B)
{
    public static TicketColor Rgb(byte r, byte g, byte b) => new(255, r, g, b);
}
internal readonly record struct TicketRect(float Left, float Top, float Width, float Height)
{
    public float Right => Left + Width;
    public float Bottom => Top + Height;
}
internal readonly record struct TicketTextRun(string Text, TicketFont Font, float Padding = 0,
    float ScaleX = 1, float OffsetY = 0);

internal interface ITicketDrawingBackend
{
    TicketTextMetrics Measure(string text, TicketFont font);
    TicketTextInk Ink(string text, TicketFont font);
    void DrawText(string text, float x, float y, TicketFont font, TicketColor color,
        float scaleX = 1, float scaleY = 1);
    void DrawLine(float x1, float y1, float x2, float y2, TicketColor color, float width);
    void DrawDashedRectangle(TicketRect bounds, TicketColor color, float width, float dash, float gap);
    void DrawCode(TicketRect bounds, TicketColor color);
    void DrawWatermark(string text, float centerX, float centerY, float angle, TicketFont font,
        TicketColor color);
}

internal static partial class TicketLayout
{
    public const int CanvasWidth = 1800;
    public const int CanvasHeight = 1120;
    public const float TextScale = 1.15f;

    // 硬纸板按真票尺寸出图：57mm × 25mm，30px/mm，正好 1710 × 750。
    public const int CardboardCanvasWidth = 1710;
    public const int CardboardCanvasHeight = 750;
    public const float CardboardTextScale = CardboardCanvasWidth / (57f * 72f / 25.4f);
    public const float CardboardMillimetersToPixels = 30f;
    private const float PointsToMillimeters = 25.4f / 72f;
    private static readonly TicketColor Black = TicketColor.Rgb(25, 25, 25);
    private static readonly TicketColor Red = TicketColor.Rgb(219, 49, 70);

    public static (int Width, int Height) CanvasSize(TicketStyle style) =>
        style == TicketStyle.Cardboard
            ? (CardboardCanvasWidth, CardboardCanvasHeight)
            : (CanvasWidth, CanvasHeight);

    public static float TextScaleFor(TicketStyle style) =>
        style == TicketStyle.Cardboard ? CardboardTextScale : TextScale;

    public static void Draw(ITicketDrawingBackend canvas, TicketRenderData ticket, string ticketType)
    {
        if (ticket.Style == TicketStyle.Cardboard)
        {
            DrawCardboard(canvas, ticket);
            return;
        }

        if (ticket.Style == TicketStyle.Red06)
        {
            DrawRed06(canvas, ticket, ticketType);
            return;
        }

        if (ticket.Style == TicketStyle.Blue10)
        {
            DrawBlue10(canvas, ticket, ticketType);
            return;
        }

        var blue = ticket.Style == TicketStyle.Blue;
        var ticketNumberY = 35f;
        var stationY = 135f;
        var pinyinY = 250f;
        var trainY = 167f;
        var arrowY = 264f;
        var dateY = 322f;
        var priceY = 420f;
        var restrictionY = 525f;
        var memorialY = 623f;
        var identityY = 727f;
        var serialNumberY = blue ? 1023f : 1000f;

        canvas.DrawText(ticket.TicketNumber, 88, ticketNumberY,
            new TicketFont(76, TicketFontFamily.Arial), Red);
        var expand = Station(ticket.FromStation).Length >= 5 && Station(ticket.ToStation).Length >= 5;
        DrawStation(canvas, ticket.FromStation, 360, stationY, expand);
        DrawTracked(canvas, ticket.FromPinyin, 80, pinyinY, 560,
            new TicketFont(46, TicketFontFamily.Song, true), 3, scaleY: 1.2f);

        var trainFont = new TicketFont(84, TicketFontFamily.TrainCode);
        var trainMetrics = canvas.Measure(ticket.TrainNumber, trainFont);
        var trainBottom = trainY + trainMetrics.InkBottom;
        if (trainBottom > arrowY - 12) trainY -= trainBottom - (arrowY - 12);
        DrawTracked(canvas, ticket.TrainNumber, 650, trainY, 500, trainFont, 7);
        canvas.DrawLine(900 - 300 / 2, arrowY, 900 + 300 / 2, arrowY, Black, 3.5f);
        canvas.DrawLine(868 + 300 / 2, arrowY - 8, 900 + 300 / 2, arrowY, Black, 3.5f);

        var toLeft = DrawStation(canvas, ticket.ToStation, 1400, stationY, expand);
        DrawTracked(canvas, ticket.ToPinyin, 1120, pinyinY, 560,
            new TicketFont(43, TicketFontFamily.Song, true), 6, scaleY: 1.2f);
        DrawInline(canvas, 112, dateY,
            new(ticket.Departure.ToString("yyyy"), new(73, TicketFontFamily.IdCode)),
            SmallLabel("年", 5),
            new(ticket.Departure.ToString("MM"), new(73, TicketFontFamily.IdCode), 6),
            SmallLabel("月", 5),
            new(ticket.Departure.ToString("dd"), new(73, TicketFontFamily.IdCode), 6),
            SmallLabel("日", 5),
            new(ticket.Departure.ToString("HH:mm"), new(73, TicketFontFamily.IdCode), 22),
            SmallLabel("开", 5));
        DrawInline(canvas, toLeft, dateY, SeatRuns(ticket.CarriageSeat).ToArray());
        DrawInline(canvas, 112, priceY,
            new("￥", new(75)),
            new(ticket.Price.ToString("F1"), new(75, TicketFontFamily.IdCode)),
            SmallLabel("元", 9));
        canvas.DrawText(ticket.SeatClass, 1230, priceY, new TicketFont(63, Bold: true), Black);
        canvas.DrawText(ticket.RestrictionText, 112, restrictionY,
            new TicketFont(63, Bold: true), Black);
        canvas.DrawText(ticket.MemorialText, 112, memorialY,
            new TicketFont(63, Bold: true), Black);
        DrawIdAndName(canvas, ticket.MaskedId, ticket.Passenger, 112, identityY - 8);

        var notice = new TicketRect(200, 820, 1075, 146);
        canvas.DrawDashedRectangle(notice, Black, 3, 12, 5);
        DrawCenteredLines(canvas, [ticket.NoticeLine1, ticket.NoticeLine2], notice,
            new TicketFont(50, Bold: true), 2);
        canvas.DrawText(ticket.SerialNumber, 142, serialNumberY,
            new TicketFont(58, Bold: true), Black, scaleX: .95f);
        var qrBounds = blue
            ? new TicketRect(1443, identityY, 240, 240)
            : new TicketRect(1352, identityY, 346, 346);
        canvas.DrawCode(qrBounds, Black);
        if (ticketType != "pdf")
        {
            canvas.DrawWatermark("纪念票 · 非乘车凭证", 900, blue ? 535 : 560, -19,
                new TicketFont(118, Bold: true), blue
                    ? new TicketColor(34, 45, 100, 120)
                    : new TicketColor(54, 180, 20, 35));
        }
    }

    private static float DrawStation(ITicketDrawingBackend canvas, string value, float center,
        float y, bool expand)
    {
        var station = Station(value);
        if (station.Length == 2) station = $"{station[0]}　{station[1]}";
        var font = new TicketFont(expand ? 82f : 92f, TicketFontFamily.Hei, true);
        var suffixFont = new TicketFont(56, Bold: true);
        var hanWidth = canvas.Measure("中", font).Width;
        var widths = station.Select(c => c == '　' ? hanWidth : canvas.Measure(c.ToString(), font).Width).ToArray();
        var nameWidth = widths.Sum() + Math.Max(0, station.Length - 1) * 12;
        var suffix = canvas.Measure("站", suffixFont);
        var nameHeight = canvas.Measure(station, font).Height;
        var left = center - (nameWidth + 15 + suffix.Width) / 2;
        var x = left;
        for (var i = 0; i < station.Length; i++)
        {
            if (station[i] != '　') canvas.DrawText(station[i].ToString(), x, y, font, Black);
            x += widths[i] + 12;
        }
        canvas.DrawText("站", left + nameWidth + 15, y + (nameHeight - suffix.Height) / 2,
            suffixFont, Black);
        return left;
    }

    private static void DrawTracked(ITicketDrawingBackend canvas, string text, float x, float y,
        float width, TicketFont font, float tracking, float scaleY = 1)
    {
        var measured = MeasureTracked(canvas, text, font, tracking);
        x += (width - measured) / 2;
        foreach (var character in text)
        {
            var value = character.ToString();
            canvas.DrawText(value, x, y, font, Black, scaleY: scaleY);
            x += canvas.Measure(value, font).Width + tracking;
        }
    }

    private static float MeasureTracked(ITicketDrawingBackend canvas, string text, TicketFont font,
        float tracking) => text.Sum(c => canvas.Measure(c.ToString(), font).Width) +
                           Math.Max(0, text.Length - 1) * tracking;

    private static void DrawInline(ITicketDrawingBackend canvas, float x, float y,
        params TicketTextRun[] runs)
    {
        var heights = runs.Select(run => canvas.Measure(run.Text, run.Font).Height).ToArray();
        var max = heights.DefaultIfEmpty().Max();
        for (var i = 0; i < runs.Length; i++)
        {
            var run = runs[i];
            x += run.Padding;
            canvas.DrawText(run.Text, x, y + (max - heights[i]) / 2 + run.OffsetY,
                run.Font, Black, run.ScaleX);
            x += canvas.Measure(run.Text, run.Font).Width * run.ScaleX;
        }
    }

    // 06 版专用：按墨迹底对齐。汉字字形比数字低一截，按方框或基线对齐都会显得「没对齐」。
    private static void DrawInlineInk(ITicketDrawingBackend canvas, float x, float y,
        params TicketTextRun[] runs)
    {
        var metrics = runs.Select(run => canvas.Measure(run.Text, run.Font)).ToArray();
        var inks = runs.Select(run => canvas.Ink(run.Text, run.Font)).ToArray();
        var bottom = inks.Select(ink => ink.Bottom).DefaultIfEmpty().Max();
        for (var i = 0; i < runs.Length; i++)
        {
            var run = runs[i];
            x += run.Padding;
            canvas.DrawText(run.Text, x, y + bottom - inks[i].Bottom + run.OffsetY,
                run.Font, Black, run.ScaleX);
            x += metrics[i].Width * run.ScaleX;
        }
    }

    private static void DrawIdAndName(ITicketDrawingBackend canvas, string id, string name,
        float x, float y)
    {
        var idFont = new TicketFont(69, TicketFontFamily.IdCode);
        var songFont = new TicketFont(69, TicketFontFamily.Song, Bold: true);
        foreach (var character in id)
        {
            var value = character.ToString();
            var currentFont = (character == '*') ? songFont : idFont;
            canvas.DrawText(value, x, y, currentFont, Black);
            x += canvas.Measure(value, currentFont).Width - 2.2f;
        }
        canvas.DrawText(name, x + 22, y + 3, new TicketFont(66, Bold: true), Black);
    }

    // 新版式用：Padding 当作「墨迹之间的空隙」，数字和汉字的间距才均匀。
    private static void DrawInlineGap(ITicketDrawingBackend canvas, float x, float y,
        params TicketTextRun[] runs)
    {
        var inks = runs.Select(run => canvas.Ink(run.Text, run.Font)).ToArray();
        var bottom = inks.Select(ink => ink.Bottom).DefaultIfEmpty().Max();
        var cursor = x;
        for (var i = 0; i < runs.Length; i++)
        {
            var run = runs[i];
            var ink = inks[i];
            var left = ink.Left * run.ScaleX;
            var right = ink.Right * run.ScaleX;
            cursor += run.Padding;
            canvas.DrawText(run.Text, cursor - left, y + bottom - ink.Bottom + run.OffsetY,
                run.Font, Black, run.ScaleX);
            cursor += right - left;
        }
    }

    private static float MeasureInlineGap(ITicketDrawingBackend canvas, IReadOnlyList<TicketTextRun> runs)
    {
        var total = 0f;
        foreach (var run in runs)
        {
            var ink = canvas.Ink(run.Text, run.Font);
            total += run.Padding + (ink.Right - ink.Left) * run.ScaleX;
        }

        return total;
    }

    private static void DrawCenteredLines(ITicketDrawingBackend canvas, IReadOnlyList<string> lines,
        TicketRect bounds, TicketFont font, float gap)
    {
        var metrics = lines.Select(line => canvas.Measure(line, font)).ToArray();
        var totalHeight = metrics.Sum(metric => metric.Height) + Math.Max(0, lines.Count - 1) * gap;
        var y = bounds.Top + (bounds.Height - totalHeight) / 2;
        for (var i = 0; i < lines.Count; i++)
        {
            canvas.DrawText(lines[i], bounds.Left + (bounds.Width - metrics[i].Width) / 2,
                y, font, Black);
            y += metrics[i].Height + gap;
        }
    }

    private static IEnumerable<TicketTextRun> SeatRuns(string value, bool normalLabels = false,
        TicketFontFamily? family = null, bool bold = true, bool condenseLetters = true,
        float partGap = 0f, float labelGap = 7f, float firstGap = 9f)
    {
        var body = family ?? TicketFontFamily.Song;
        var digits = family ?? TicketFontFamily.IdCode;
        var normalized = value.Trim();
        var match = StandardSeat(normalized);
        if (!match.Success) match = StandardSeat(normalized + "号");
        var runs = new List<TicketTextRun>();
        if (match.Success)
        {
            AddCarriage(runs, match.Groups["car"].Value, normalLabels, body, digits, bold,
                labelGap);
            var standardSeat = match.Groups["seat"].Value;
            if (!IsZero(standardSeat))
            {
                AddStandardSeat(runs, standardSeat, body, digits, bold, condenseLetters, partGap,
                    firstGap);
                runs.Add(Label("号", labelGap, normalLabels, body, bold));
            }
            return runs;
        }
        var fallback = Regex.Match(normalized, @"^(?<car>\d+)\s*车\s*(?<seat>.*)$");
        var seat = normalized;
        if (fallback.Success)
        {
            AddCarriage(runs, fallback.Groups["car"].Value, normalLabels, body, digits, bold,
                labelGap);
            seat = fallback.Groups["seat"].Value;
        }
        var first = true;
        foreach (Match part in Regex.Matches(seat, @"[A-Z]+|\d+|[\u3400-\u9FFF]+|.", RegexOptions.IgnoreCase))
        {
            var text = part.Value;
            var padding = first ? firstGap : partGap;
            if (text.All(c => c is >= 'A' and <= 'Z' or >= 'a' and <= 'z'))
                runs.Add(new(text, new(73, body, bold), padding, condenseLetters ? .85f : 1f));
            else if (text.All(char.IsDigit)) runs.Add(new(text, new(73, digits), padding));
            else if (text.All(c => c is >= '\u3400' and <= '\u9FFF'))
                runs.Add(new(text, new(63, body, bold), padding));
            else runs.Add(new(text, new(73, digits), padding));
            first = false;
        }
        return runs;
    }

    private static Match StandardSeat(string value) => Regex.Match(value,
        @"^(?<car>\d+)\s*车\s*(?<seat>[0-9A-Z]+)\s*号$", RegexOptions.IgnoreCase);

    private static void AddCarriage(ICollection<TicketTextRun> runs, string car, bool normalLabels,
        TicketFontFamily body, TicketFontFamily digits, bool bold, float labelGap)
    {
        if (int.TryParse(car, out var number) && number is 0 or 99) return;
        runs.Add(new(car, new(73, digits)));
        runs.Add(Label("车", labelGap, normalLabels, body, bold));
    }

    private static bool IsZero(string value) =>
        int.TryParse(value, out var number) && number == 0;

    private static void AddStandardSeat(ICollection<TicketTextRun> runs, string seat,
        TicketFontFamily body, TicketFontFamily digits, bool bold, bool condenseLetters,
        float partGap, float firstGap)
    {
        var first = true;
        foreach (Match part in Regex.Matches(seat, "[A-Z]+|[^A-Z]+", RegexOptions.IgnoreCase))
        {
            var letter = part.Value.All(char.IsLetter);
            runs.Add(new(part.Value, new(73, letter ? body : digits, letter && bold),
                first ? firstGap : partGap,
                letter && condenseLetters ? .85f : 1f));
            first = false;
        }
    }

    private static TicketTextRun SmallLabel(string text, float padding) =>
        new(text, new TicketFont(43, TicketFontFamily.IdCode, true), padding, OffsetY: 5);

    private static TicketTextRun Label(string text, float padding, bool normal,
        TicketFontFamily family = TicketFontFamily.Song, bool bold = true) =>
        normal ? NormalLabel(text, padding, family, bold) : SmallLabel(text, padding);

    // 06 版的单位字不缩小，跟「仅供收藏纪念使用」一个样式。
    private static TicketTextRun NormalLabel(string text, float padding,
        TicketFontFamily family = TicketFontFamily.Song, bool bold = true) =>
        new(text, new TicketFont(63, family, bold), padding);

    private static string Station(string value)
    {
        var station = value.Trim();
        return station.EndsWith('站') ? station[..^1] : station;
    }
}
