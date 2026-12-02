namespace RailLog.API.Services;

internal static partial class TicketLayout
{
    // 10 版蓝票（动车组）：骨架照抄 06 版，蓝底、二维码、原版下票号；
    // 站名与拼音回到红/蓝票的做法，金额和席别分两行，车次的「次」用粗体幼圆。
    private static void DrawBlue10(ITicketDrawingBackend canvas, TicketRenderData ticket,
        string ticketType)
    {
        const float ticketNumberY = 60f;
        const float dateY = 155f;
        const float seatClassY = 247f;
        const float stationY = 160f+175f;
        const float pinyinY = 280f+175f;
        const float trainY = 175f+145f;
        const float arrowY = 305f+145f;
        const float priceY = 550f;
        const float memorialY = 655f;
        const float validityY = 755f;

        // 文字区的右边缘（左右留白对称）。
        const float textRight = CanvasWidth - 112f;
        var qrBounds = new TicketRect(1370, 655, 310, 310);

        canvas.DrawText(ticket.TicketNumber, 88, ticketNumberY,
            new TicketFont(76, TicketFontFamily.Hei), Red);
        var expand = Station(ticket.FromStation).Length >= 5 && Station(ticket.ToStation).Length >= 5;
        DrawBlue10Station(canvas, ticket.FromStation, 360, stationY, expand);
        DrawTracked(canvas, ticket.FromPinyin, 80, pinyinY, 560,
            new TicketFont(46, TicketFontFamily.Song, true), 3, scaleY: 1.2f);

        DrawBlue10Train(canvas, ticket.TrainNumber, trainY, arrowY);

        var toLeft = DrawBlue10Station(canvas, ticket.ToStation, 1400, stationY, expand);
        DrawTracked(canvas, ticket.ToPinyin, 1120, pinyinY, 560,
            new TicketFont(43, TicketFontFamily.Song, true), 6, scaleY: 1.2f);
        DrawInlineGap(canvas, 112, dateY,
            new(ticket.Departure.ToString("yyyy"), new(73, TicketFontFamily.Hei)),
            NormalLabel("年", 20, TicketFontFamily.Hei, bold: false),
            new(ticket.Departure.ToString("MM"), new(73, TicketFontFamily.Hei), 28),
            NormalLabel("月", 20, TicketFontFamily.Hei, bold: false),
            new(ticket.Departure.ToString("dd"), new(73, TicketFontFamily.Hei), 28),
            NormalLabel("日", 28, TicketFontFamily.Hei, bold: false),
            new(ticket.Departure.ToString("HH:mm"), new(73, TicketFontFamily.Hei), 60),
            NormalLabel("开", 20, TicketFontFamily.Hei, bold: false));
        // 席位右对齐到文字区右边缘。
        var seatRuns = SeatRuns(ticket.CarriageSeat, normalLabels: true, TicketFontFamily.Hei,
            bold: false, condenseLetters: false, partGap: 12f, labelGap: 20f,
            firstGap: 24f)
            .ToArray();
        DrawInlineGap(canvas, textRight - MeasureInlineGap(canvas, seatRuns), dateY, seatRuns);
        DrawInlineGap(canvas, 112, priceY,
            new("￥", new(73)),
            new(ticket.Price.ToString("F2"), new(73, TicketFontFamily.Hei), 6),
            NormalLabel("元", 24, TicketFontFamily.Hei, bold: false));
        var seatClassFont = new TicketFont(63, Bold: true);
        canvas.DrawText(ticket.SeatClass,
            textRight - canvas.Measure(ticket.SeatClass, seatClassFont).Width, seatClassY,
            seatClassFont, Black);
        canvas.DrawText("限乘当日当次车  中途下车失效", 112, memorialY,
            new TicketFont(63, Bold: true), Black);
        canvas.DrawText(ticket.MemorialText, 112, validityY,
            new TicketFont(63, Bold: true), Black);

        canvas.DrawCode(qrBounds, Black);

        var serialFont = new TicketFont(58, Bold: true);
        var serial = ticket.SerialNumber
            .Replace("JM", string.Empty, StringComparison.Ordinal)
            .TrimEnd();
        var grouped = string.Join("-", Enumerable
            .Range(0, (serial.Length + 3) / 4)
            .Select(index => serial.Substring(index * 4, Math.Min(4, serial.Length - index * 4))));
        const float serialY = 1023f;
        canvas.DrawText(grouped, 142, serialY, serialFont, Black, scaleX: .95f);

        // 隶书「和谐号」放在二维码正下方，与底行下票号同高。
        var harmonyFont = new TicketFont(80, TicketFontFamily.LiSu);
        const string harmony = "和谐号";
        canvas.DrawText(harmony,
            qrBounds.Left + qrBounds.Width / 2 - canvas.Measure(harmony, harmonyFont).Width / 2,
            serialY + canvas.Ink(grouped, serialFont).Bottom
                - canvas.Ink(harmony, harmonyFont).Bottom,
            harmonyFont, Black);

        if (ticketType != "pdf")
        {
            canvas.DrawWatermark("纪念票 · 非乘车凭证", 900, 535, -19,
                new TicketFont(118, Bold: true), new TicketColor(34, 45, 100, 120));
        }
    }

    private static float DrawBlue10Station(ITicketDrawingBackend canvas, string value, float center,
        float y, bool expand)
    {
        var station = Station(value);
        if (station.Length == 2) station = $"{station[0]}　{station[1]}";
        var font = new TicketFont(expand ? 82f : 92f, TicketFontFamily.Hei, true);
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


    private static void DrawBlue10Train(ITicketDrawingBackend canvas, string trainNumber, float y,
        float arrowY)
    {
        var trainFont = new TicketFont(84, TicketFontFamily.Hei);
        // 首字母按真实磁票的做法：单独放大、加粗、拉宽，字体换成 Times New Roman。
        var letterFont = new TicketFont(104, TicketFontFamily.Times, Bold: true);
        var suffixFont = new TicketFont(63, TicketFontFamily.YouYuan, Bold: true);
        const float tracking = 7f;
        const float letterScale = 1.27f;
        const float gap = 10f;
        const string suffix = "次";

        var hasLetter = trainNumber.Length > 0 && char.IsAsciiLetter(trainNumber[0]);
        var digits = hasLetter ? trainNumber[1..] : trainNumber;
        var pieces = new List<TicketTextRun>();
        if (hasLetter) pieces.Add(new(trainNumber[..1], letterFont, 0, letterScale));
        foreach (var character in digits) pieces.Add(new(character.ToString(), trainFont));

        var trainWidth = pieces.Sum(piece =>
            canvas.Measure(piece.Text, piece.Font).Width * piece.ScaleX) +
            Math.Max(0, pieces.Count - 1) * tracking;
        var suffixWidth = canvas.Measure(suffix, suffixFont).Width;
        var left = 900 - (trainWidth + gap + suffixWidth) / 2;

        // 统一以数字的墨迹底为基准，首字母和「次」都对上去。
        var baseText = digits.Length > 0 ? digits : trainNumber;
        var baseFont = digits.Length > 0 ? trainFont : letterFont;
        var baseMetrics = canvas.Measure(baseText, baseFont);
        var baseInk = canvas.Ink(baseText, baseFont);
        var trainBottom = y + baseMetrics.InkBottom;
        if (trainBottom > arrowY - 12) y -= trainBottom - (arrowY - 12);

        var x = left;
        foreach (var piece in pieces)
        {
            var ink = canvas.Ink(piece.Text, piece.Font);
            canvas.DrawText(piece.Text, x, y + baseInk.Bottom - ink.Bottom, piece.Font, Black,
                scaleX: piece.ScaleX);
            x += canvas.Measure(piece.Text, piece.Font).Width * piece.ScaleX + tracking;
        }

        var suffixInk = canvas.Ink(suffix, suffixFont);
        canvas.DrawText(suffix, x - tracking + gap,
            y + baseInk.Bottom - suffixInk.Bottom - 2f, suffixFont, Black);

        canvas.DrawLine(775, arrowY, 1030, arrowY, Black, 11f);
        canvas.DrawLine(940, arrowY - 22, 1030, arrowY, Black, 11f);
    }
}
