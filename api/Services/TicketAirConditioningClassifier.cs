namespace RailLog.API.Services;

internal enum TicketSeatKind
{
    Hard,
    Soft,
    Other,
}

internal enum TicketAirConditioning
{
    None,
    AirConditioned,
    NewAirConditioned,
    Emu,
}

/// <summary>
/// 由车型串自动判断车底空调等级。硬纸板票面与磁票/电子票的席别前缀共用这一份规则，
/// 不再由用户手工勾选「普速显示新空调」。
/// </summary>
internal static class TicketAirConditioningClassifier
{
    private static readonly HashSet<string> NewAirConditionedModels =
        new(StringComparer.OrdinalIgnoreCase)
        {
            "24", "25", "25A", "25C", "25Z", "25K", "25T", "25DT", "25G", "19T", "19K",
        };

    private static readonly HashSet<string> AirConditionedModels =
        new(StringComparer.OrdinalIgnoreCase) { "19", "19A" };

    // 这几款软卧车的车型代码带 RW 前缀，必须按完整车型代码匹配，
    // 否则会把 YZ22 之类的硬座车一起算成空调车。
    private static readonly HashSet<string> AirConditionedFullCodes =
        new(StringComparer.OrdinalIgnoreCase) { "RW22", "RW22B", "RW25B", "RW18", "RW18A" };

    private static readonly HashSet<string> NonAirConditionedModels =
        new(StringComparer.OrdinalIgnoreCase)
        {
            "21", "22A", "22C", "23", "30", "31", "M1", "10", "14", "82", "96",
            "22", "22B", "25B", "18", "18A",
        };

    private static readonly HashSet<string> SoftSeatTypes = new(StringComparer.Ordinal)
    {
        "软座", "软卧", "高级软卧", "包厢软卧", "混编软座", "混编软卧", "动卧", "高级动卧",
        "一人软包", "家庭软包", "二等座", "二等软座", "一等座", "一等软座", "优选一等座",
        "特等座", "特等软座", "商务座", "二等卧", "一等卧", "多功能座", "二等包座",
    };

    private static readonly HashSet<string> HardSeatTypes = new(StringComparer.Ordinal)
    {
        "硬座", "硬卧", "混编硬座", "混编硬卧", "包厢硬卧",
    };

    public static TicketSeatKind SeatKind(string seatType)
    {
        var normalized = StripPrefix(seatType);
        if (HardSeatTypes.Contains(normalized)) return TicketSeatKind.Hard;
        if (SoftSeatTypes.Contains(normalized)) return TicketSeatKind.Soft;
        return TicketSeatKind.Other;
    }

    public static string StripPrefix(string seatType)
    {
        var normalized = seatType.Trim();
        if (normalized.StartsWith("新空调", StringComparison.Ordinal)) return normalized[3..];
        if (normalized.StartsWith("空调", StringComparison.Ordinal)) return normalized[2..];
        return normalized;
    }

    /// <summary>
    /// 用户在生成器设置里可以强制指定空调类型；auto 时回退到按车型识别。
    /// 取值：auto / none / air / newAir。
    /// </summary>
    public static TicketAirConditioning Resolve(string? choice, string? rollingStock,
        string? seatType)
    {
        return (choice ?? string.Empty).Trim().ToLowerInvariant() switch
        {
            "none" => TicketAirConditioning.None,
            "air" => TicketAirConditioning.AirConditioned,
            "newair" => TicketAirConditioning.NewAirConditioned,
            _ => Classify(rollingStock, seatType),
        };
    }

    public static TicketAirConditioning Classify(string? rollingStock, string? seatType)
    {
        var seatKind = SeatKind(seatType ?? string.Empty);
        var models = TrainModelParser.ParseTrainString(rollingStock);
        if (models.Count == 0)
            return seatKind == TicketSeatKind.Soft
                ? TicketAirConditioning.AirConditioned
                : TicketAirConditioning.None;

        if (models.Any(model => model.Category == TrainCategory.EMU))
            return TicketAirConditioning.Emu;

        if (models.Any(model => AirConditionedFullCodes.Contains(model.ModelCode)))
            return TicketAirConditioning.AirConditioned;

        if (models.Any(model => AirConditionedModels.Contains(model.Model)))
            return TicketAirConditioning.AirConditioned;

        if (models.Any(model => NewAirConditionedModels.Contains(model.Model)))
            return TicketAirConditioning.NewAirConditioned;

        // 25G 等 25 型空调车在规格表里没有逐一列出，按「25 系」处理；
        // 25B 等明确列在非空调清单里的车型优先按非空调算。
        if (models.Any(IsAirConditionedTwentyFiveSeries))
            return TicketAirConditioning.NewAirConditioned;

        if (models.Any(model => NonAirConditionedModels.Contains(model.Model)))
            return TicketAirConditioning.None;

        return seatKind == TicketSeatKind.Soft
            ? TicketAirConditioning.AirConditioned
            : TicketAirConditioning.None;
    }

    private static bool IsAirConditionedTwentyFiveSeries(TrainModelParseResult model) =>
        model.Category == TrainCategory.Coach &&
        model.Model.StartsWith("25", StringComparison.OrdinalIgnoreCase) &&
        !NonAirConditionedModels.Contains(model.Model) &&
        !model.Model.Equals("25B", StringComparison.OrdinalIgnoreCase);
}
