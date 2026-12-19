using System.Globalization;

namespace RailLog.API.Services;

internal static partial class TicketLayout
{
    // 硬纸板票：57mm × 25mm，30px/mm。坐标一律按毫米写，
    // 版面数据来自《仿硬纸板车票内容与版式说明 v1.2.0》与车票样例.ai。
    // 站名/经由的补空格不交给字体，而是按「5 个全角字位」自己排，
    // 这样 PNG（GDI+）和 PDF（Skia）的字距才一致。
    private const float CardboardPixelsPerMillimeter = CardboardMillimetersToPixels;
    private static readonly TicketFont KingHwa65 = new(6.5f, TicketFontFamily.KingHwa);
    private static readonly TicketFont KingHwa525 = new(5.25f, TicketFontFamily.KingHwa);
    private static readonly TicketFont KingHwa105 = new(10.5f, TicketFontFamily.KingHwa);
    private static readonly TicketFont Gothic65 = new(6.5f, TicketFontFamily.Gothic);
    private static readonly TicketFont Gothic6 = new(6f, TicketFontFamily.Gothic);
    private static readonly TicketFont Shanggu75 = new(7.5f, TicketFontFamily.Shanggu);
    private static readonly TicketColor MarkingInk = TicketColor.Rgb(215, 0, 81);
    private static readonly TicketColor ShearInk = TicketColor.Rgb(35, 25, 22);

    private static void DrawCardboard(ITicketDrawingBackend canvas, TicketRenderData ticket)
    {
        var data = ticket.Cardboard
            ?? throw new InvalidOperationException("硬纸板样式缺少票面数据");

        // 标记线、空调线、剪切线先画，所有文字后画，保证文字永远在最上层。
        DrawCardboardMarkingLines(canvas, data);

        // 样张里发站/经由用京华老宋体小六号，只有到站换成尚古黑体六号。
        DrawStationSlots(canvas, ticket.FromStation, Mm(16), Mm(5.8f), KingHwa65,
            baselinePosition: true);
        DrawViaLine(canvas, data.ViaText, Mm(16), Mm(8.98f));
        DrawStationSlots(canvas, ticket.ToStation, Mm(16), Mm(12.5f), Shanggu75,
            baselinePosition: false);

        DrawCardboardText(canvas, "乘当日", Mm(5.67f), Mm(17.82f), KingHwa65, centered: false,
            baselineAnchor: true);
        DrawTrainNumber(canvas, data.TrainNumber, Mm(17f), Mm(17.82f));
        DrawCardboardText(canvas, "次车", Mm(21.72f), Mm(17.82f), KingHwa65, centered: false,
            baselineAnchor: true);

        DrawCardboardText(canvas,
            data.ValidityDays.ToString(CultureInfo.InvariantCulture), Mm(9f), Mm(21f),
            Gothic6, centered: true, baselineAnchor: true);
        DrawCardboardText(canvas, "日内到达有效", Mm(10.26f), Mm(21f), KingHwa65,
            centered: false, baselineAnchor: true);

        DrawSeatColumn(canvas, data.SeatClass, Mm(30f), Mm(12.5f), KingHwa65);
        DrawCardboardFullPrice(canvas, ticket.Price);
        DrawCardboardHalfPrice(canvas, data);

        DrawCardboardStub(canvas, ticket, data);
    }

    // 票面站名：最多 5 个全角字位；四字用半角空格，其余均匀补全角空格。
    private static void DrawStationSlots(ITicketDrawingBackend canvas, string value,
        float centerX, float y, TicketFont font, bool baselinePosition)
    {
        var characters = Station(value).Take(5).ToArray();
        if (characters.Length == 0) return;
        var (positions, width) = StationSlotPositions(characters.Length);
        var glyphSize = Em(font);
        var left = centerX - width * glyphSize / 2f;
        var drawY = baselinePosition
            ? BaselineTop(canvas, "中", font, y)
            : InkCenteredTop(canvas, new string(characters), font, y);
        for (var index = 0; index < characters.Length; index++)
        {
            canvas.DrawText(characters[index].ToString(),
                left + positions[index] * glyphSize, drawY, font, Black);
        }
    }

    // 经由行固定是「经（五个字位）至」，两字时空格分到首、中、尾。
    private static void DrawViaLine(ITicketDrawingBackend canvas, string vias, float centerX,
        float baseline)
    {
        var characters = vias.Take(5).ToArray();
        var glyphSize = Em(KingHwa65);
        var positions = characters.Length switch
        {
            0 => Array.Empty<float>(),
            1 => [2f],
            2 => [1f, 3f],
            3 => [0f, 2f, 4f],
            4 => [0f, 1.5f, 3f, 4.5f],
            _ => [0f, 1f, 2f, 3f, 4f],
        };
        var contentWidth = characters.Length == 4 ? 5.5f : 5f;
        var total = 2f + contentWidth + 2f;
        var left = centerX - total * glyphSize / 2f;
        var top = BaselineTop(canvas, "中", KingHwa65, baseline);

        canvas.DrawText("经", left, top, KingHwa65, Black);
        canvas.DrawText("（", left + glyphSize, top, KingHwa65, Black);
        for (var index = 0; index < characters.Length; index++)
        {
            canvas.DrawText(characters[index].ToString(),
                left + (2f + positions[index]) * glyphSize, top, KingHwa65, Black);
        }
        canvas.DrawText("）", left + (2f + contentWidth) * glyphSize, top, KingHwa65, Black);
        canvas.DrawText("至", left + (3f + contentWidth) * glyphSize, top, KingHwa65, Black);
    }

    private static (float[] Positions, float Width) StationSlotPositions(int count) => count switch
    {
        1 => ([2f], 5f),
        2 => ([0f, 4f], 5f),
        3 => ([0f, 2f, 4f], 5f),
        4 => ([0f, 1.5f, 3f, 4.5f], 5.5f),
        _ => ([0f, 1f, 2f, 3f, 4f], 5f),
    };

    // 票面/票根的加快席别：不满四字按字位补齐，四字以上原样显示。
    private static void DrawSeatColumn(ITicketDrawingBackend canvas, string seatClass,
        float baselineX, float centerY, TicketFont font)
    {
        var slots = SeatSlots(seatClass);
        var glyphSize = Em(font);
        var total = Math.Max(4, seatClass.Length) * glyphSize;
        var cursor = centerY + total / 2f;
        var x = baselineX - ColumnCenterOffset(font);
        foreach (var (character, slot) in slots)
        {
            var text = character.ToString();
            var characterCenterY = cursor - (slot + 0.5f) * glyphSize;
            if (VerticalRotatedPunctuation.Contains(character))
                DrawRotatedInkCharacter(canvas, text, x, characterCenterY, -90, font);
            else
                canvas.DrawWatermark(text, x, characterCenterY, -90, font, Black);
        }
    }

    private static (char Character, float Slot)[] SeatSlots(string value)
    {
        var characters = value.Trim().ToCharArray();
        if (characters.Length >= 4)
            return characters.Select((character, index) => (character, (float)index)).ToArray();
        return characters.Length switch
        {
            0 => [],
            3 => [(characters[0], 0f), (characters[1], 1.5f), (characters[2], 3f)],
            2 => [(characters[0], 0f), (characters[1], 3f)],
            _ => [(characters[0], 1.5f)],
        };
    }

    private static void DrawCardboardFullPrice(ITicketDrawingBackend canvas, double price)
    {
        const float baselineX = 33.87f;
        DrawVerticalUp(canvas, "全价", Mm(baselineX), Mm(21.68f), KingHwa65);
        // 数字字框的水平中线在 11.5mm，按整串高度反推底边。
        var priceText = price.ToString("F2", CultureInfo.InvariantCulture);
        var total = priceText.Sum(character => Advance(character, Gothic65));
        DrawVerticalUp(canvas, priceText, Mm(baselineX), Mm(11.5f) + total / 2f, Gothic65);
        var x = Mm(baselineX) - ColumnCenterOffset(KingHwa65);
        canvas.DrawWatermark("元", x, Mm(4.47f), -90, KingHwa65, Black);
    }

    private static void DrawCardboardHalfPrice(ITicketDrawingBackend canvas,
        CardboardTicketData data)
    {
        if (!data.ShowHalfPrice) return;
        DrawCenteredInk(canvas, "半", Mm(39), Mm(17.74f), KingHwa105, scaleX: 0.9f);
        DrawCardboardText(canvas,
            data.HalfPrice.ToString("F2", CultureInfo.InvariantCulture),
            Mm(39), Mm(21), KingHwa525, centered: true, baselineAnchor: true);
    }

    private static void DrawCardboardStub(ITicketDrawingBackend canvas, TicketRenderData ticket,
        CardboardTicketData data)
    {
        DrawSeatColumnTopDown(canvas, data.SeatClass, Mm(46), Mm(12.5f), KingHwa65);
        DrawStubRoute(canvas, ticket.FromStation, ticket.ToStation, Mm(50.5f), Mm(12.5f));
    }

    private static void DrawSeatColumnTopDown(ITicketDrawingBackend canvas, string seatClass,
        float centerX, float centerY, TicketFont font)
    {
        var slots = SeatSlots(seatClass);
        var glyphSize = Em(font);
        var total = Math.Max(4, seatClass.Length) * glyphSize;
        var cursor = centerY - total / 2f;
        foreach (var (character, slot) in slots)
        {
            DrawUprightCharacter(canvas, character, centerX,
                cursor + (slot + 0.5f) * glyphSize, font);
        }
    }

    private static void DrawStubRoute(ITicketDrawingBackend canvas, string from, string to,
        float centerX, float centerY)
    {
        var fromCharacters = Station(from).ToCharArray();
        var toCharacters = Station(to).ToCharArray();
        var fromSlots = StubStationSlots(fromCharacters.Length);
        var toSlotsRelative = StubStationSlots(toCharacters.Length);
        var toStart = Math.Max(3, fromCharacters.Length) + 1f;
        var toSlots = toSlotsRelative.Select(slot => toStart + slot).ToArray();
        var totalSlots = Math.Max(3, fromCharacters.Length) + 1f +
            Math.Max(3, toCharacters.Length);
        var glyphSize = Em(KingHwa65);
        var cursor = centerY - totalSlots * glyphSize / 2f;

        for (var index = 0; index < fromCharacters.Length; index++)
        {
            DrawUprightCharacter(canvas, fromCharacters[index], centerX,
                cursor + (fromSlots[index] + 0.5f) * glyphSize, KingHwa65);
        }

        var separatorSlot = Math.Max(3, fromCharacters.Length);
        var separatorY = cursor + (separatorSlot + 0.5f) * glyphSize;
        // 竖写的「|」：保持竖向、与字列居中对齐，长度收进字位内，
        // 上下各留一点空隙，避免顶到「海」「北」等相邻字。
        canvas.DrawLine(centerX, separatorY - glyphSize * 0.36f,
            centerX, separatorY + glyphSize * 0.36f, Black, Pt(0.5f));

        for (var index = 0; index < toCharacters.Length; index++)
        {
            DrawUprightCharacter(canvas, toCharacters[index], centerX,
                cursor + (toSlots[index] + 0.5f) * glyphSize, KingHwa65);
        }
    }

    // 票根是「竖写」：字保持正立，自上而下堆叠；括号、破折号等标点按竖排惯例
    // 顺时针转 90°，例如「（」变成开口向下的弧。
    private static readonly HashSet<char> VerticalRotatedPunctuation =
        ['（', '）', '—', '–', '…', '《', '》', '〈', '〉', '「', '」', '『', '』',
         '【', '】', '〔', '〕', '［', '］'];

    private static void DrawUprightCharacter(ITicketDrawingBackend canvas, char character,
        float centerX, float centerY, TicketFont font)
    {
        var text = character.ToString();
        if (VerticalRotatedPunctuation.Contains(character))
        {
            DrawRotatedInkCharacter(canvas, text, centerX, centerY, 90, font);
            return;
        }
        var ink = canvas.Ink(text, font);
        var width = canvas.Measure(text, font).Width;
        canvas.DrawText(text, centerX - width / 2f,
            centerY - (ink.Top + ink.Bottom) / 2f, font, Black);
    }

    // 旋转标点时按墨迹中心对齐，否则「（」「）」这种偏在一侧的字形会明显错位。
    private static void DrawRotatedInkCharacter(ITicketDrawingBackend canvas, string text,
        float centerX, float centerY, float angle, TicketFont font)
    {
        var ink = canvas.Ink(text, font);
        var metrics = canvas.Measure(text, font);
        var dx = (ink.Left + ink.Right) / 2f - metrics.Width / 2f;
        var dy = (ink.Top + ink.Bottom) / 2f - metrics.Height / 2f;
        float rotatedX;
        float rotatedY;
        if (angle == 90f)
        {
            rotatedX = -dy;
            rotatedY = dx;
        }
        else if (angle == -90f)
        {
            rotatedX = dy;
            rotatedY = -dx;
        }
        else
        {
            var radians = angle * MathF.PI / 180f;
            rotatedX = dx * MathF.Cos(radians) - dy * MathF.Sin(radians);
            rotatedY = dx * MathF.Sin(radians) + dy * MathF.Cos(radians);
        }
        canvas.DrawWatermark(text, centerX - rotatedX, centerY - rotatedY, angle, font, Black);
    }

    private static float[] StubStationSlots(int count) => count switch
    {
        0 => [],
        1 => [1f],
        2 => [0f, 2f],
        _ => Enumerable.Range(0, count).Select(index => (float)index).ToArray(),
    };

    private static void DrawVerticalUp(ITicketDrawingBackend canvas, string text, float baselineX,
        float bottomY, TicketFont font)
    {
        var cursor = bottomY;
        var x = baselineX - ColumnCenterOffset(font);
        foreach (var character in text)
        {
            var advance = Advance(character, font);
            canvas.DrawWatermark(character.ToString(), x, cursor - advance / 2f, -90, font,
                Black);
            cursor -= advance;
        }
    }

    private static void DrawCardboardText(ITicketDrawingBackend canvas, string text, float x,
        float y, TicketFont font, bool centered, bool baselineAnchor = false)
    {
        if (text.Length == 0) return;
        var width = canvas.Measure(text, font).Width;
        var drawX = centered ? x - width / 2f : x;
        var drawY = baselineAnchor ? BaselineTop(canvas, "中", font, y) : y;
        canvas.DrawText(text, drawX, drawY, font, Black);
    }

    private static void DrawCenteredInk(ITicketDrawingBackend canvas, string text, float centerX,
        float centerY, TicketFont font, float scaleX = 1f)
    {
        var ink = canvas.Ink(text, font);
        var width = canvas.Measure(text, font).Width * scaleX;
        var x = centerX - width / 2f;
        var y = centerY - (ink.Top + ink.Bottom) / 2f;
        canvas.DrawText(text, x, y, font, Black, scaleX);
    }

    private static float BaselineTop(ITicketDrawingBackend canvas, string sample, TicketFont font,
        float baseline) => baseline - canvas.Ink(sample, font).Bottom;

    private static float InkCenteredTop(ITicketDrawingBackend canvas, string text,
        TicketFont font, float centerY)
    {
        var ink = canvas.Ink(text, font);
        return centerY - (ink.Top + ink.Bottom) / 2f;
    }

    private static void DrawTrainNumber(ITicketDrawingBackend canvas, string trainNumber,
        float centerX, float baseline)
    {
        if (trainNumber.Length == 0) return;
        var total = trainNumber.Sum(character => Advance(character, Gothic65));
        var x = centerX - total / 2f;
        var y = BaselineTop(canvas, "中", Gothic65, baseline);
        foreach (var character in trainNumber)
        {
            canvas.DrawText(character.ToString(), x, y, Gothic65, Black);
            x += Advance(character, Gothic65);
        }
    }

    // GDI+ 的 DrawString 会把字距拉宽约 15%，竖排和车次直接用字库的设计步进，
    // 才能和 PDF / 样张保持一致。
    private static float Advance(char character, TicketFont font)
    {
        var em = Em(font);
        if (font.Family != TicketFontFamily.Gothic) return em;
        if (character == '.') return em * 0.315f;
        return em * 0.759f;
    }

    private static float Em(TicketFont font) => font.Size * CardboardTextScale;

    // 竖排时字框中心相对基线的横向偏移，6.5pt 京华宋体实测约 0.37em。
    private static float ColumnCenterOffset(TicketFont font) =>
        Em(font) * (font.Family == TicketFontFamily.Gothic ? 0.42f : 0.37f);

    private static void DrawCardboardMarkingLines(ITicketDrawingBackend canvas,
        CardboardTicketData data)
    {
        if (data.AccelerationLines >= 1)
        {
            canvas.DrawLine(Mm(30), Mm(10.5f), Mm(50.5f), Mm(10.5f), MarkingInk, Pt(2));
        }
        if (data.AccelerationLines >= 2)
        {
            canvas.DrawLine(Mm(30), Mm(9), Mm(50.5f), Mm(9), MarkingInk, Pt(2));
        }
        if (data.HasAirConditioningLine)
        {
            DrawAirConditioningWave(canvas);
        }

        canvas.DrawLine(Mm(37), Mm(6), Mm(42), Mm(19), ShearInk, Pt(0.5f));
    }

    private static void DrawAirConditioningWave(ITicketDrawingBackend canvas)
    {
        const float left = 5.5f;
        const float right = 50.5f;
        const float centerY = 21f;
        const float amplitude = 0.5f;
        const int cycles = 10;
        const int segmentsPerCycle = 36;
        var steps = cycles * segmentsPerCycle;
        var previousX = Mm(left);
        var previousY = Mm(centerY);
        for (var index = 1; index <= steps; index++)
        {
            var t = (float)index / steps;
            var x = Mm(left + (right - left) * t);
            var y = Mm(centerY + amplitude * MathF.Sin(2f * MathF.PI * cycles * t));
            canvas.DrawLine(previousX, previousY, x, y, MarkingInk, Pt(1));
            previousX = x;
            previousY = y;
        }
    }

    private static float Mm(float millimeters) => millimeters * CardboardPixelsPerMillimeter;
    private static float Pt(float points) => Mm(points * PointsToMillimeters);
}
