using System.Globalization;

namespace RailLog.API.Services;

internal static partial class TicketLayout
{
    // 06 版红票：站名 400 公里及以下用华文新魏，以上换黑体且不印「站」，票价与日期单位恢复常态大小，
    // 中间用通栏条码代替身份信息和备注框，最下面一行是压扁的票号串。
    private static void DrawRed06(ITicketDrawingBackend canvas, TicketRenderData ticket, string ticketType)
    {
        const float ticketNumberY = 60f;
        const float stationY = 160f;
        const float pinyinY = 280f;
        const float trainY = 175f;
        const float arrowY = 305f;
        const float dateY = 370f;
        const float priceY = 480f;
        const float memorialY = 600f;
        const float validityY = 700f;
        // 「在 X 日内到有效」里数字两侧用同样的固定间距，别靠空格字形撑。
        const float validityGap = 14f;
        // 条码高度 = 两行备注的行距；底行紧贴条码下沿，不留缝。
        var barcode = new TicketRect(150, 810, 1500, 175);

        canvas.DrawText(ticket.TicketNumber, 88, ticketNumberY,
            new TicketFont(76, TicketFontFamily.Arial), Red);
        var expand = Station(ticket.FromStation).Length >= 5 && Station(ticket.ToStation).Length >= 5;
        DrawRed06Station(canvas, ticket.FromStation, 360, stationY, expand, ticket.MileageKm);
        DrawTracked(canvas, ticket.FromPinyin, 80, pinyinY, 560,
            new TicketFont(46, TicketFontFamily.Song, true), 0, scaleY: 1.2f);

        DrawRed06Train(canvas, ticket.TrainNumber, trainY, arrowY);

        var toLeft = DrawRed06Station(canvas, ticket.ToStation, 1400, stationY, expand,
            ticket.MileageKm);
        DrawTracked(canvas, ticket.ToPinyin, 1120, pinyinY, 560,
            new TicketFont(43, TicketFontFamily.Song, true), 0, scaleY: 1.2f);
        DrawInlineInk(canvas, 112, dateY,
            new(ticket.Departure.ToString("yyyy"), new(73, TicketFontFamily.IdCode)),
            NormalLabel("年", 5),
            new(ticket.Departure.ToString("MM"), new(73, TicketFontFamily.IdCode), 6),
            NormalLabel("月", 5),
            new(ticket.Departure.ToString("dd"), new(73, TicketFontFamily.IdCode), 6),
            NormalLabel("日", 5),
            new(ticket.Departure.ToString("HH:mm"), new(73, TicketFontFamily.IdCode), 22),
            NormalLabel("开", 5));
        DrawInlineInk(canvas, toLeft, dateY,
            SeatRuns(ticket.CarriageSeat, normalLabels: true, condenseLetters: false)
                .ToArray());
        DrawInlineInk(canvas, 112, priceY,
            new("￥", new(85)),
            new(ticket.Price.ToString("F2"), new(85, TicketFontFamily.Song)),
            NormalLabel("元", 9));
        canvas.DrawText(ticket.SeatClass, 1200, priceY, new TicketFont(63, Bold: true), Black);
        canvas.DrawText(ticket.MemorialText, 112, memorialY,
            new TicketFont(63, Bold: true), Black);
        DrawInlineInk(canvas, 112, validityY,
            new("在", new TicketFont(63, Bold: true)),
            new(ticket.ValidityDays.ToString(CultureInfo.InvariantCulture),
                new(73, TicketFontFamily.IdCode), validityGap, OffsetY: -7),
            // 日字在宋体里本身就带字面留白，再加间距反而比左边宽。
            new("日内到有效", new TicketFont(63, Bold: true)));

        canvas.DrawCode(barcode, Black);
        DrawRed06Serial(canvas, ticket);

        if (ticketType != "pdf")
        {
            canvas.DrawWatermark("纪念票 · 非乘车凭证", 900, 560, -19,
                new TicketFont(118, Bold: true), new TicketColor(54, 180, 20, 35));
        }
    }

    private static float DrawRed06Station(ITicketDrawingBackend canvas, string value, float center,
        float y, bool expand, double mileageKm)
    {
        var station = Station(value);
        if (station.Length == 2) station = $"{station[0]}　{station[1]}";
        var hei = mileageKm > 400;
        var font = new TicketFont(expand ? 82f : 92f,
            hei ? TicketFontFamily.Hei : TicketFontFamily.NewWei, hei);
        var hanWidth = canvas.Measure("中", font).Width;
        var widths = station
            .Select(c => c == '　' ? hanWidth : canvas.Measure(c.ToString(), font).Width)
            .ToArray();
        const float gap = 12f;
        var nameWidth = widths.Sum() + Math.Max(0, widths.Length - 1) * gap;
        var left = center - nameWidth / 2;
        var x = left;
        for (var i = 0; i < station.Length; i++)
        {
            if (station[i] != '　') canvas.DrawText(station[i].ToString(), x, y, font, Black);
            x += widths[i] + gap;
        }
        return left;
    }

    private static void DrawRed06Train(ITicketDrawingBackend canvas, string trainNumber, float y,
        float arrowY)
    {
        var trainFont = new TicketFont(84, TicketFontFamily.TrainCode);
        const float tracking = 7f;
        var trainWidth = MeasureTracked(canvas, trainNumber, trainFont, tracking);
        var suffixFont = new TicketFont(63, Bold: true);
        const string suffix = "次";
        var suffixWidth = canvas.Measure(suffix, suffixFont).Width;
        const float gap = 16f;
        var left = 900 - (trainWidth + gap + suffixWidth) / 2;

        var metrics = canvas.Measure(trainNumber, trainFont);
        var trainBottom = y + metrics.InkBottom;
        if (trainBottom > arrowY - 12) y -= trainBottom - (arrowY - 12);

        var x = left;
        foreach (var character in trainNumber)
        {
            var value = character.ToString();
            canvas.DrawText(value, x, y, trainFont, Black);
            x += canvas.Measure(value, trainFont).Width + tracking;
        }

        // 「次」跟限乘文字同款，按墨迹底对齐后再抬一点，别贴着车次底边。
        var trainInk = canvas.Ink(trainNumber, trainFont);
        var suffixInk = canvas.Ink(suffix, suffixFont);
        canvas.DrawText(suffix, x - tracking + gap, y + trainInk.Bottom - suffixInk.Bottom - 2f,
            suffixFont, Black);

        // 箭头比现行版短、粗，尖拉得更长。
        canvas.DrawLine(775, arrowY, 1030, arrowY, Black, 8f);
        canvas.DrawLine(940, arrowY - 22, 1030, arrowY, Black, 8f);
    }

    private static void DrawRed06Serial(ITicketDrawingBackend canvas, TicketRenderData ticket)
    {
        // 纵向与红票的下票号一致（1000），横向按画布宽度的 80% 居中。
        const float width = CanvasWidth * 0.75f;
        const float left = (CanvasWidth - width) / 2f;
        const float top = 1000f;
        var upper = ticket.TicketNumber;
        var lower = ticket.SerialNumber
            .Replace(upper, string.Empty, StringComparison.Ordinal)
            .Replace("JM", string.Empty, StringComparison.Ordinal)
            .TrimEnd();
        var ascii = string.Concat(ShortUrl(ticket.QrContent)
            .Select(c => ((int)c).ToString(CultureInfo.InvariantCulture)));
        var line = $"{lower} {upper} {ascii}";
        var font = new TicketFont(58, Bold: true);
        var measured = canvas.Measure(line, font).Width;
        var scaleX = measured > 0 ? width / measured : 1f;
        canvas.DrawText(line, left, top, font, Black, scaleX: scaleX);
    }

    // 底行的十进制编码只取 trip=1&id=xxx 这一段，主机名和协议都不要。
    private static string ShortUrl(string url)
    {
        const string marker = "trip=";
        var start = url.IndexOf(marker, StringComparison.Ordinal);
        return start >= 0 ? url[start..] : url;
    }
}
