namespace RailLog.API.Services;

internal static class SeatTypeDisplay
{
    private const char SubstituteMarker = '代';

    /// <summary>
    /// 铁路席别里的「AA代BB」（如「硬座代硬卧」）表示用 AA 车厢代替 BB 席别，
    /// 票面按实际席别只显示「代」后面的 BB。
    /// </summary>
    public static string NormalizeSubstitute(string? value)
    {
        var text = value?.Trim() ?? string.Empty;
        if (text.Length == 0) return text;

        var index = text.LastIndexOf(SubstituteMarker);
        if (index < 0 || index == text.Length - 1) return text;

        var suffix = text[(index + 1)..].Trim();
        // 「硬座（代硬卧）」这类写法会留下一个多余的右括号；
        // 只有右括号且没有对应左括号时才去掉，避免误伤「硬卧（中）」。
        if (suffix.EndsWith('）') && !suffix.Contains('（')) suffix = suffix[..^1].Trim();
        else if (suffix.EndsWith(')') && !suffix.Contains('(')) suffix = suffix[..^1].Trim();
        if (suffix.Length == 0) return text;

        // 「AA代BB」的 BB 可能还带着空调前缀，交给调用方继续剥离。
        return suffix;
    }
}
