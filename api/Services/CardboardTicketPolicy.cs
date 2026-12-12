using System.Globalization;
using System.Text.Json;
using RailLog.API.Models;

namespace RailLog.API.Services;

/// <summary>
/// 硬纸板票面的文案推导：席别、加快席别、经由换线站、有效期。
/// 规则来自《仿硬纸板车票内容与版式说明 v1.1.02》，与车票样例.ai 的样张对照实现。
/// 全价直接使用行程记录的票价；半价按说明的席别百分比表计算。
/// </summary>
internal static class CardboardTicketPolicy
{
    private static readonly HashSet<string> SleeperTypes = new(StringComparer.Ordinal)
    {
        "硬卧", "包厢硬卧", "混编硬卧", "软卧", "包厢软卧", "混编软卧", "动卧",
        "高级软卧", "高级动卧", "一人软包", "家庭软包", "二等卧", "一等卧",
    };

    public static CardboardTicketData Build(PublicTrip trip, DateTime travelDate,
        bool showHalfPrice, string validityBasis, string airConditioning)
    {
        var seatType = TicketAirConditioningClassifier.StripPrefix(
            NormalizeSeat(trip.SeatType));
        var berth = ParseBerth(trip.SeatNumber);
        var seatKind = TicketAirConditioningClassifier.SeatKind(seatType);
        var air = ResolveAirConditioning(trip.RollingStock, seatType, airConditioning);
        var trainNumber = RecognizeTrainNumber(trip.TrainNumber);
        var acceleration = ResolveAcceleration(trainNumber, travelDate);
        var seatClass = BuildSeatClass(seatType, berth, air.Field, acceleration.Field);
        var halfPrice = ResolveHalfPrice(trip.Price, seatType, berth, air, acceleration);
        var validity = ResolveValidityDays(trip, validityBasis, travelDate);

        return new CardboardTicketData(
            seatClass,
            BuildViaText(trip.ViaRoutes),
            FilterTrainNumber(trainNumber),
            halfPrice,
            validity,
            seatKind == TicketSeatKind.Soft ? CardboardTint.Blue
                : seatKind == TicketSeatKind.Hard ? CardboardTint.Red
                : CardboardTint.Yellow,
            air.HasLine,
            acceleration.Lines,
            showHalfPrice);
    }

    private readonly record struct AirConditioning(string Field, bool HasLine);

    private readonly record struct Acceleration(string Field, int Lines);

    private static string NormalizeSeat(string? value) =>
        string.IsNullOrWhiteSpace(value) ? string.Empty : value.Trim();

    private static AirConditioning ResolveAirConditioning(string? rollingStock, string seatType,
        string airConditioning)
    {
        var air = TicketAirConditioningClassifier.Resolve(
            airConditioning, rollingStock, seatType);
        return air switch
        {
            TicketAirConditioning.AirConditioned => new AirConditioning("空调", true),
            TicketAirConditioning.NewAirConditioned => new AirConditioning("新空", true),
            TicketAirConditioning.Emu => new AirConditioning("动车", true),
            _ => new AirConditioning(string.Empty, false),
        };
    }

    // v1.1.02：2026-11-25 之前出发用「原字头号段」，之后用「新字头号段」。
    // 原号段里 Z/T/K/Y 整段是特快；1-198 的号段限制只针对 N 字头（04～09 年常见的管内快速）。
    private static Acceleration ResolveAcceleration(string trainNumber, DateTime travelDate)
    {
        var letters = new string(trainNumber.TakeWhile(char.IsAsciiLetter).ToArray())
            .ToUpperInvariant();
        var digits = new string(trainNumber.Skip(letters.Length)
            .TakeWhile(char.IsAsciiDigit).ToArray());
        var hasNumber = int.TryParse(
            digits, NumberStyles.None, CultureInfo.InvariantCulture, out var number);
        var beforeCutover = travelDate.Date < TrainNumberClassifier.ConventionalCutover;

        if (beforeCutover)
        {
            if (letters.Length == 0)
            {
                if (hasNumber && number is (>= 1001 and <= 5998) or (>= 101 and <= 298))
                    return new Acceleration("普快", 1);
                return new Acceleration(string.Empty, 0);
            }
            // 1-198 的号段限制只针对 N 字头；Z/T/K/Y 按整段字头算特快。
            if (letters is "Z" or "T" or "K" or "Y")
                return new Acceleration("特快", 2);
            if (letters == "N")
                return hasNumber && number is >= 1 and <= 198
                    ? new Acceleration("特快", 2)
                    : new Acceleration(string.Empty, 0);
            if (letters is "G" or "D" or "C" or "S")
                return new Acceleration(string.Empty, 2);
            return new Acceleration(string.Empty, 0);
        }

        if (letters == "V" && hasNumber && number is >= 6001 and <= 6998)
            return new Acceleration("普快", 1);
        if (letters == "V" && hasNumber && number is >= 7001 and <= 7998)
            return new Acceleration(string.Empty, 0);
        if (letters is "Z" or "N" or "V" or "Y")
            return new Acceleration("特快", 2);
        if (letters is "X" or "G" or "T" or "K" or "D" or "C" or "S")
            return new Acceleration(string.Empty, 2);
        return new Acceleration(string.Empty, 0);
    }

    private static string BuildSeatClass(string seatType, string berth, string airField,
        string accelerationField)
    {
        if (seatType.Length == 0) return airField;
        var display = seatType switch
        {
            "混编硬座" => "硬座",
            "二等座" or "二等软座" or "多功能座" or "二等包座" => "软座二等",
            "一等座" or "一等软座" or "优选一等座" => "软座一等",
            "特等座" or "特等软座" => "软座特等",
            _ => seatType,
        };

        var sleeper = SleeperTypes.Contains(seatType);
        if (sleeper)
        {
            display = seatType switch
            {
                "硬卧" or "包厢硬卧" or "混编硬卧" => "硬座",
                "软卧" or "包厢软卧" or "混编软卧" or "动卧" => "软座",
                "高级软卧" or "高级动卧" or "一人软包" or "家庭软包" => "高软",
                "二等卧" => "软座二等",
                "一等卧" => "软座一等",
                _ => display,
            };
        }

        var builder = new System.Text.StringBuilder();
        builder.Append(airField);
        builder.Append(display);
        builder.Append(accelerationField);
        if (sleeper)
        {
            builder.Append("卧");
            if (berth.Length > 0) builder.Append('（').Append(berth).Append('）');
        }
        return builder.ToString();
    }

    private static string ParseBerth(string? seatNumber)
    {
        if (string.IsNullOrWhiteSpace(seatNumber)) return string.Empty;
        var value = seatNumber.Trim();
        if (value.Contains('上')) return "上";
        if (value.Contains('下')) return "下";
        if (value.Contains('中')) return "中";
        return string.Empty;
    }

    private static double ResolveHalfPrice(double price, string seatType, string berth,
        AirConditioning air, Acceleration acceleration)
    {
        var rate = seatType switch
        {
            "特等座" or "特等软座" or "优选一等座" or "商务座" => 0.80,
            "动卧" or "二等卧" or "一等卧" or "高级动卧" => 0.70,
            _ => SleeperRate(seatType, berth, air, acceleration),
        };
        return Math.Round(price * rate * 2, MidpointRounding.AwayFromZero) / 2;
    }

    private static double SleeperRate(string seatType, string berth, AirConditioning air,
        Acceleration acceleration)
    {
        var isHard = seatType is "硬卧" or "包厢硬卧" or "混编硬卧";
        var isSoft = seatType is "软卧" or "包厢软卧" or "混编软卧" or "高级软卧" or "一人软包"
            or "家庭软包";
        if (!isHard && !isSoft) return 0.50;

        var position = berth switch
        {
            "上" => "上",
            "下" => "下",
            _ => isHard ? "中" : "下",
        };
        var level = acceleration.Field switch
        {
            "特快" => "特快",
            "普快" => "普快",
            _ => "普客",
        };
        var table = isHard
            ? air.HasLine ? HardSleeperConditioned : HardSleeperNormal
            : air.HasLine ? SoftSleeperConditioned : SoftSleeperNormal;
        return table[(position, level)] / 100d;
    }

    private static readonly Dictionary<(string Position, string Level), double> HardSleeperNormal =
        new()
        {
            [("上", "普客")] = 76.19, [("上", "普快")] = 73.91, [("上", "特快")] = 72.00,
            [("中", "普客")] = 77.27, [("中", "普快")] = 75.00, [("中", "特快")] = 73.07,
            [("下", "普客")] = 78.26, [("下", "普快")] = 76.00, [("下", "特快")] = 74.07,
        };

    private static readonly Dictionary<(string Position, string Level), double> HardSleeperConditioned =
        new()
        {
            [("上", "普客")] = 73.40, [("上", "普快")] = 71.56, [("上", "特快")] = 70.00,
            [("中", "普客")] = 74.48, [("中", "普快")] = 72.64, [("中", "特快")] = 71.05,
            [("下", "普客")] = 75.49, [("下", "普快")] = 73.63, [("下", "特快")] = 72.03,
        };

    private static readonly Dictionary<(string Position, string Level), double> SoftSleeperNormal =
        new()
        {
            [("上", "普客")] = 73.33, [("上", "普快")] = 72.15, [("上", "特快")] = 71.08,
            [("下", "普客")] = 74.68, [("下", "普快")] = 73.49, [("下", "特快")] = 72.41,
        };

    private static readonly Dictionary<(string Position, string Level), double> SoftSleeperConditioned =
        new()
        {
            [("上", "普客")] = 71.87, [("上", "普快")] = 70.83, [("上", "特快")] = 69.88,
            [("下", "普客")] = 73.21, [("下", "普快")] = 72.15, [("下", "特快")] = 71.19,
        };

    // 有效期依据由用户在生成器设置里选：默认「实际」按发到日期算，
    // 「里程」沿用说明里的 2 日 + 每 500km 加 1 日（上限 9 日）。
    private static int ResolveValidityDays(PublicTrip trip, string validityBasis,
        DateTime travelDate)
    {
        if (string.Equals(validityBasis, "mileage", StringComparison.OrdinalIgnoreCase))
        {
            if (trip.MileageKm <= 0) return 2;
            var mileageDays = 2 +
                (int)Math.Ceiling(Math.Max(0, trip.MileageKm - 1000) / 500d);
            return Math.Clamp(mileageDays, 2, 9);
        }

        var arrival = trip.ArrivalTime ?? travelDate;
        return Math.Clamp((arrival.Date - travelDate.Date).Days + 1, 1, 9);
    }

    // 车次识别：遇到第一个斜杠（全角或半角）即截断，再过滤非西文字符。
    // 例：V1296/7/6 → V1296；丰40022/3 → 40022。
    private static string RecognizeTrainNumber(string trainNumber)
    {
        var separator = trainNumber.IndexOfAny(['/', '／']);
        var value = separator >= 0 ? trainNumber[..separator] : trainNumber;
        return new string(value.Where(char.IsAsciiLetterOrDigit).ToArray());
    }

    private static string FilterTrainNumber(string trainNumber)
    {
        var filtered = RecognizeTrainNumber(trainNumber);
        return filtered.Length <= 5 ? filtered : filtered[^5..];
    }

    private static string BuildViaText(string viaRoutesJson)
    {
        var junctions = new List<string>();
        try
        {
            using var document = JsonDocument.Parse(viaRoutesJson);
            if (document.RootElement.ValueKind != JsonValueKind.Array) return string.Empty;
            var stations = new List<string>();
            foreach (var item in document.RootElement.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object) continue;
                var to = item.TryGetProperty("toStation", out var toElement) &&
                    toElement.ValueKind == JsonValueKind.String
                        ? toElement.GetString()?.Trim() ?? string.Empty
                        : string.Empty;
                stations.Add(to);
            }
            // 相邻两段经由的接算站才是「换线站」；最后一段的到站不算。
            for (var index = 0; index < stations.Count - 1; index++)
            {
                var station = stations[index];
                if (station.EndsWith('站')) station = station[..^1];
                if (station.Length == 0) continue;
                junctions.Add(station[..1]);
                if (junctions.Count == 5) break;
            }
        }
        catch (JsonException)
        {
            return string.Empty;
        }
        return string.Concat(junctions);
    }
}
