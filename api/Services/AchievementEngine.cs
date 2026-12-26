using System.Collections.Concurrent;
using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Globalization;
using Microsoft.Data.Sqlite;
using RailLog.API.Models;

namespace RailLog.API.Services;

public sealed record AchievementEvaluation(
    string Id,
    string Category,
    string Icon,
    string Title,
    string Description,
    long? TriggerTripId)
{
    /// <summary>详细分类标签（26w51 成就规格）；隐藏成就统一为「隐藏成就」。</summary>
    public string CategoryTag { get; init; } = "";
    public AchievementProgress? Progress { get; init; }
    public AchievementProgress? MaxProgress { get; init; }
    /// <summary>取得当前最高经验的行程；固定经验成就即解锁行程。</summary>
    public long? PeakTripId { get; init; }
    public int Experience { get; init; }
    public int BaseExperience { get; init; }
    /// <summary>已解锁且经验已达该成就的最高经验（用于无进度条成就的满分装饰）。</summary>
    public bool MaxExperienceReached { get; init; }
    public bool Hidden { get; init; }
    public string? Note { get; init; }
    public string? NarrativeNote { get; init; }
    public IReadOnlyList<AchievementRequirement>? Requirements { get; init; }
    public IReadOnlyList<AchievementTripHighlight>? Highlights { get; init; }
}

public sealed record AchievementProgress(double Current, double Target);
public sealed record AchievementRequirement(string Key, string Label, PublicTrip? Trip)
{
    public bool Completed => Trip is not null;
}

/// <summary>「符合要求的行程」：不是待补的清单项，而是当前进度由哪些行程构成。</summary>
public sealed record AchievementTripHighlight(string Label, PublicTrip Trip);
/// <summary>用户发表的一条评价。TripId 是该评价绑定的行程（换乘评价取第一程），
/// 评价类成就用它定位「达成要求的那条评价」对应的解锁行程。</summary>
public sealed record AchievementReview(
    long Id,
    string EntityType,
    string EntityKey,
    DateTime CreatedAt,
    long? TripId);

/// <summary>用户评价收到的一条回复。TripId 是所属评价绑定的行程，
/// 用于「交口称赞」「有口皆碑」定位跨过门槛的那条回复。</summary>
public sealed record AchievementReaction(long ReviewId, DateTime CreatedAt, long? TripId);
/// <summary>成就计算上下文。</summary>
public sealed record AchievementContext(
    int TotalExperience,
    int TotalReviewReactions);

public static partial class AchievementEngine
{
    /// <summary>历史时刻表快照目录（{yyyy.MM.dd}.db），由 Program 在启动时设置。</summary>
    public static string? TimetableDirectory { get; set; }

    private static readonly ChineseLunisolarCalendar ChineseCalendar = new();
    private const string Milestones = "milestones";
    private const string ExtremeChallenges = "extremeChallenges";
    private const string RailwayCatalog = "railwayCatalog";
    private const string Touring = "touring";
    private const string FunJourneys = "funJourneys";

    private static readonly HashSet<string> Regular25Models =
        ["25B", "25Z", "25G", "25K", "25T", "25DT"];
    // 梦之特快：全部动力分散式动卧车组。
    private static readonly HashSet<string> DistributedSleeperEmuModels =
        ["CRH1E", "CRH2E", "CRH5E", "CR400AF-AE", "CR400AF-XE"];
    private static readonly IReadOnlyList<RollingStockTarget> EarlyEmuModels =
    [
        new("X2000"), new("KDZ1A"), new("DJF1"), new("DJF2"), new("DJF3"),
        new("DJJ1"), new("DJJ2"), new("NZJ1"), new("NZJ2"), new("NDJ3"), new("NYJ1")
    ];
    private static readonly IReadOnlyList<RollingStockTarget> EarlyPassengerCoachModels =
    [
        new("21"), new("22"), new("22A"), new("22B"), new("22C"), new("23"),
        new("24"), new("25A"), new("25Z"), new("25C"), new("31"), new("19"),
        new("19A"), new("30"), new("M1"), new("10"), new("14"), new("82"), new("96")
    ];
    // 悠游自在：全部统型机辆客车的小类型号。
    private static readonly HashSet<string> UnifiedCoachModels =
    [
        "21", "22", "22A", "22B", "22C", "23", "24", "25",
        "25A", "25B", "25C", "25G", "25Z", "25K", "25T", "25DT",
        "18", "18A", "19", "19A", "30", "31", "M1"
    ];
    // 不霁何虹：七种初始经验值档位，每档至少取得一项成就。
    private static readonly int[] ExperienceTiers = [10, 15, 20, 25, 30, 40, 50];
    private static readonly IReadOnlyList<EmuModelFamily> EmuModelFamilies =
    [
        new("CRH1", ["CRH1A", "CRH1A-A", "CRH1B", "CRH1E"]),
        new("CRH2", ["CRH2A", "CRH2B", "CRH2C", "CRH2E", "CRH2G"]),
        new("CRH3", ["CRH3A", "CRH3A-A", "CRH3C"]),
        new("CRH5", ["CRH5A", "CRH5E", "CRH5G"]),
        new("CRH6", ["CRH6A", "CRH6A-A", "CRH6F", "CRH6F-A"]),
        new("CRH380A", ["CRH380A", "CRH380AL", "CRH380AN"]),
        new("CRH380B", ["CRH380B", "CRH380BG", "CRH380BL"]),
        new("CRH380CL", ["CRH380CL"]),
        new("CRH380D", ["CRH380D"]),
        new("CR400AF",
        [
            "CR400AF", "CR400AF-A", "CR400AF-AE", "CR400AF-AS", "CR400AF-AX",
            "CR400AF-AZ", "CR400AF-B", "CR400AF-BS", "CR400AF-BZ", "CR400AF-C",
            "CR400AF-EX",
            "CR400AF-G", "CR400AF-S", "CR400AF-X", "CR400AF-Z"
        ]),
        new("CR400BF",
        [
            "CR400BF", "CR400BF-A", "CR400BF-AS", "CR400BF-AX", "CR400BF-AZ",
            "CR400BF-B", "CR400BF-BS", "CR400BF-BZ", "CR400BF-C", "CR400BF-G",
            "CR400BF-GS", "CR400BF-GX", "CR400BF-GZ", "CR400BF-S", "CR400BF-X",
            "CR400BF-Z"
        ]),
        new("CR300AF", ["CR300AF"]),
        new("CR300BF", ["CR300BF"]),
        new("CR200J",
        [
            "CR200J-A", "CR200J-B", "CR200JS-G", "LCR200J"
        ]),
        new("CR200J-C", ["CR200J-C", "CR200J-D"])
    ];
    private static readonly IReadOnlySet<string> EmuSeriesNames =
        EmuModelFamilies.Select(family => family.Series).ToHashSet(StringComparer.Ordinal);
    private static readonly IReadOnlySet<string> EmuSubModelNames =
        EmuModelFamilies.SelectMany(family => family.Models).ToHashSet(StringComparer.Ordinal);
    // 忽略大小写：EmuSetNumbers 不做归一，而 covered / EmuSetCatalog 都是 OrdinalIgnoreCase。
    private static readonly IReadOnlyDictionary<string, EmuModelFamily> EmuFamilyByModel =
        EmuModelFamilies
            .SelectMany(family => family.Models.Select(model => (Model: model, Family: family)))
            .ToDictionary(entry => entry.Model, entry => entry.Family, StringComparer.OrdinalIgnoreCase);

    // 附表6：每个和谐号/复兴号子型号的全部载客车组。车组号一律按 4 位十进制归一后
    // 存成闭区间，因此 "0207" 与 "207" 等价；区间中跳过的号即已退役车组（见 RetiredEmus）。
    private static readonly IReadOnlyDictionary<string, IReadOnlyList<(int From, int To)>> EmuSetCatalog =
        new Dictionary<string, IReadOnlyList<(int From, int To)>>(StringComparer.OrdinalIgnoreCase)
        {
            ["CRH1A"] = [(1001, 1040), (1081, 1168)],
            ["CRH1A-A"] = [(1169, 1228), (1234, 1260)],
            ["CRH1B"] = [(1041, 1045), (1047, 1060), (1076, 1080)],
            ["CRH1E"] = [(1061, 1075), (1229, 1233)],
            ["CRH2A"] = [(2001, 2009), (2011, 2060), (2151, 2416), (2427, 2460), (2473, 2499), (2828, 2828), (4001, 4019),
                (4021, 4071), (4082, 4088), (4091, 4095), (4114, 4131)],
            ["CRH2B"] = [(2111, 2120), (2466, 2472), (4096, 4105)],
            ["CRH2C"] = [(2062, 2067), (2069, 2110), (2141, 2149)],
            ["CRH2E"] = [(2121, 2138), (2140, 2140), (2461, 2465)],
            ["CRH2G"] = [(2417, 2426), (4073, 4081), (4106, 4113), (4501, 4501)],
            ["CRH3A"] = [(302, 302), (502, 502), (3081, 3111), (5230, 5257)],
            ["CRH3A-A"] = [(511, 521), (526, 530)],
            ["CRH3C"] = [(3001, 3080)],
            ["CRH5A"] = [(5001, 5140)],
            ["CRH5E"] = [(5201, 5202)],
            ["CRH5G"] = [(5141, 5200), (5206, 5229)],
            ["CRH6A"] = [(216, 218), (401, 408), (414, 417), (420, 429), (436, 439), (478, 478), (601, 643),
                (649, 649), (4132, 4137)],
            ["CRH6A-A"] = [(212, 215), (219, 229), (233, 233), (234, 234), (451, 460), (480, 490), (644, 648),
                (653, 666), (901, 912)],
            ["CRH6F"] = [(1, 1), (230, 232), (409, 413), (418, 418), (419, 419), (430, 435), (474, 477),
                (479, 479), (650, 650), (651, 651)],
            ["CRH6F-A"] = [(211, 211), (440, 443), (445, 450), (461, 473), (491, 499), (667, 673)],
            ["CRH380A"] = [(251, 259), (2501, 2540), (2641, 2807), (2809, 2817), (2819, 2912), (2921, 2925),
                (2931, 2935)],
            ["CRH380AL"] = [(2541, 2640), (2913, 2920), (2926, 2930)],
            ["CRH380AN"] = [(206, 206)],
            ["CRH380B"] = [(3571, 3731), (3738, 3774), (5637, 5683), (5730, 5802), (5829, 5888)],
            ["CRH380BG"] = [(5546, 5600), (5626, 5636), (5684, 5729), (5762, 5786), (5803, 5822)],
            ["CRH380BL"] = [(3501, 3570), (3732, 3737), (3775, 3786), (5501, 5545), (5823, 5828), (5889, 5898)],
            ["CRH380CL"] = [(5601, 5625)],
            ["CRH380D"] = [(1501, 1585)],
            ["CR200J-A"] = [(1001, 1048), (2001, 2047), (3001, 3004), (4001, 4003), (5001, 5018), (6001, 6018)],
            ["CR200J-B"] = [(1049, 1086), (1093, 1110), (2048, 2084), (3005, 3007), (4004, 4008)],
            ["CR200JS-G"] = [(2901, 2903)],
            ["LCR200J"] = [(401, 405)],
            ["CR200J-C"] = [(1087, 1092), (1111, 1144), (2085, 2127), (5019, 5079), (6019, 6075), (7001, 7001),
                (7002, 7002), (8001, 8001), (8002, 8002)],
            ["CR200J-D"] = [(2801, 2838)],
            ["CR300AF"] = [(1, 1), (3, 3), (4, 4), (1001, 1013), (2001, 2047), (6001, 6004)],
            ["CR300BF"] = [(2, 2), (5, 5), (6, 6), (3001, 3026), (5001, 5041)],
            ["CR400AF"] = [(207, 207), (208, 208), (1006, 1040), (2001, 2017), (2022, 2028), (2030, 2064),
                (2085, 2094), (2124, 2165), (2170, 2187), (2213, 2213), (2222, 2248), (2254, 2256)],
            ["CR400AF-A"] = [(1001, 1005), (1028, 1038), (2065, 2084), (2095, 2115), (2190, 2205),
                (2211, 2212)],
            ["CR400AF-B"] = [(2116, 2123), (2206, 2210)],
            ["CR400AF-G"] = [(21, 21), (2215, 2217)],
            ["CR400AF-C"] = [(2214, 2214)],
            ["CR400AF-Z"] = [(211, 223), (1041, 1063), (2251, 2253), (2257, 2310), (2316, 2340)],
            ["CR400AF-AZ"] = [(2311, 2315)],
            ["CR400AF-BZ"] = [(2249, 2249), (2250, 2250)],
            ["CR400AF-AE"] = [(2398, 2402)],
            ["CR400AF-EX"] = [(2568, 2580)],
            ["CR400AF-S"] = [(224, 242), (1064, 1105), (1112, 1119), (2346, 2397), (2403, 2481), (2501, 2514),
                (2522, 2541)],
            ["CR400AF-AS"] = [(1106, 1111), (2482, 2500), (2515, 2521)],
            ["CR400AF-BS"] = [(2341, 2345)],
            ["CR400AF-X"] = [(2542, 2567)],
            ["CR400AF-AX"] = [(2581, 2586)],
            ["CR400BF"] = [(31, 31), (305, 305), (503, 503), (507, 507), (3001, 3023), (3034, 3049),
                (3059, 3091), (3106, 3106), (3107, 3107), (5001, 5047), (5068, 5081), (5106, 5112)],
            ["CR400BF-A"] = [(3024, 3033), (3050, 3058), (3092, 3105), (5048, 5067), (5082, 5096),
                (5156, 5161)],
            ["CR400BF-B"] = [(5097, 5105), (5151, 5155)],
            ["CR400BF-G"] = [(51, 51), (3108, 3116), (5113, 5142), (5146, 5150), (5163, 5202)],
            ["CR400BF-C"] = [(5144, 5144), (5145, 5145), (5162, 5162)],
            ["CR400BF-Z"] = [(311, 311), (312, 312), (511, 514), (521, 524), (3117, 3156), (5210, 5251),
                (5263, 5275)],
            ["CR400BF-AZ"] = [(515, 520), (5252, 5255)],
            ["CR400BF-BZ"] = [(5208, 5208), (5209, 5209)],
            ["CR400BF-GZ"] = [(5143, 5143), (5203, 5207), (5214, 5219), (5256, 5262)],
            ["CR400BF-S"] = [(3157, 3223), (3229, 3266), (3273, 3275), (3285, 3292), (5281, 5306), (5320, 5336),
                (5369, 5386)],
            ["CR400BF-AS"] = [(3224, 3228), (3267, 3272), (3276, 3284), (5364, 5368), (5417, 5423),
                (5441, 5441), (5442, 5442)],
            ["CR400BF-BS"] = [(5276, 5280), (5347, 5347), (5348, 5348)],
            ["CR400BF-GS"] = [(5307, 5319), (5337, 5346), (5349, 5363), (5387, 5416), (5425, 5440),
                (5443, 5447)],
            ["CR400BF-X"] = [(3293, 3312), (5458, 5463)],
            ["CR400BF-AX"] = [(3313, 3316), (5489, 5499)],
            ["CR400BF-GX"] = [(5464, 5488)],
        };
    private static readonly IReadOnlyList<RollingStockTarget> RetiredEmus =
    [
        new("CRH1B", "1046"),
        new("CRH2A", "4020"),
        new("CRH2E", "2139")
    ];
    /// <summary>「我全都要」的收集清单。无座不是席别而是入座方式，靠座位号判定（见 IsNoSeat），
    /// 所以在清单里它是特殊项：站票只点亮它，不再计入票面席别。</summary>
    private static readonly HashSet<string> RegularSeatTypes =
    [
        "无座", "硬座", "软座", "二等座", "一等座", "特等座", "优选一等座", "商务座",
        "硬卧", "软卧", "二等卧", "一等卧", "高级软卧", "动卧", "高级动卧"
    ];
    private static readonly HashSet<string> LuxurySeatTypes =
    [
        "商务座", "特等座", "高级软卧", "高级动卧"
    ];
    private static readonly HashSet<string> AirportStationsWithoutAirportSuffix = ["美兰", "龙洞堡", "上海虹桥","龙嘉"];
    // 「扶摇直上」的详细进度：25 座机场铁路站，站名按 NormalizedStation 去掉了末尾的「站」。
    private static readonly IReadOnlyList<string> AirportRailStations =
    [
        "大兴机场", "双流机场", "新郑机场", "天府机场", "白云机场北", "深圳机场", "天河机场",
        "凤凰机场", "珠海机场", "白云机场东", "中川机场", "江北机场", "正定机场", "中川机场东",
        "河东机场", "深圳机场北", "吴圩机场", "遥墙机场", "青岛机场", "观音机场", "白云机场南", "揭阳机场",
        "美兰", "龙洞堡", "上海虹桥", "龙嘉", "治江"
    ];
    // 「四重存在」的已知四同车组号。
    private static readonly IReadOnlyList<RollingStockTarget> FourOfAKindTargets =
    [
        new("CRH1A", "1111"), new("CR200J-C", "1111"), new("CR400AF-AS", "1111"),
        new("CRH2A", "2222"), new("CR400AF", "2222"), new("CRH380BL", "5555")
    ];
    private static readonly IReadOnlyList<RollingStockTarget> VariableGaugeModels =
    [
        new("CR400BF", "0031"),
        new("CR400BF-G", "0051"),
        new("CR400AF-G", "0021")
    ];
    // 「宫车之过」：加装 LKJ 装置的高速动车组。
    private static readonly IReadOnlyList<RollingStockTarget> LkjEquippedEmuModels =
    [
        new("CRH380A", "2796"),
        new("CR400AF", "2183"),
        new("CR400AF", "2184"),
        new("CR400AF", "2185"),
        new("CR400AF", "2186"),
        new("CR400AF", "2187")
    ];
    // 「名不副实」：CRH3A 的两组样车。
    private static readonly IReadOnlyList<RollingStockTarget> MisnomerModels =
    [
        new("CRH3A", "0302"), new("CRH3A", "0502")
    ];
    // 「师夷长技」：外国整车进口的和谐号动车组。
    private static readonly IReadOnlyList<RollingStockTarget> ImportedEmuModels =
    [
        new("CRH2A", "2001"), new("CRH2A", "2002"), new("CRH2A", "2003"),
        new("CRH3C", "3002"), new("CRH3C", "3004"),
        new("CRH5A", "5001"), new("CRH5A", "5002"), new("CRH5A", "5003")
    ];
    private static readonly IReadOnlyList<RollingStockTarget> PrototypeModels =
    [
        new("CR400BF", "0305"), new("CR400BF", "0503"), new("CR400BF", "0507"),
        new("CR400AF", "0207"), new("CR300AF", "0001"),
        new("CR300AF", "0003"), new("CR300AF", "0004"), new("CR300BF", "0002"),
        new("CR300BF", "0005"), new("CR300BF", "0006")
    ];
    private static readonly IReadOnlyList<RollingStockTarget> GreatWallExpressModels =
    [
        new("CR400AF-B"), new("CR400AF-BZ"), new("CR400AF-BS"),
        new("CR400BF-B"), new("CR400BF-BZ"), new("CR400BF-BS")
    ];
    private static readonly IReadOnlyList<RollingStockTarget> VibrantExpressModels =
        Enumerable.Range(251, 9)
            .SelectMany(number => new[]
            {
                new RollingStockTarget("CRH380A", $"0{number}"),
                new RollingStockTarget("MTR380A", $"0{number}")
            })
            .Append(new RollingStockTarget("MTR380A"))
            .ToArray();
    private static readonly IReadOnlyList<(string Key, string Label)> CommonTrainCategoryEntries =
    [
        ("G", "G 字头"), ("D", "D 字头"), ("C", "C 字头"), ("S", "S 字头"),
        ("Z", "Z 字头"), ("T", "T 字头"), ("K", "K 字头"), ("Y", "Y 字头"),
        ("numeric", "纯数字车次")
    ];
    private static readonly HashSet<string> CommonTrainCategories =
        [.. CommonTrainCategoryEntries.Select(entry => entry.Key)];
    private static readonly DateTime TrainLetterRecountCutover = new(2026, 12, 28);
    private static readonly IReadOnlyList<(string Key, string Label)> TrainLetterCategoryEntries =
    [
        ("G", "G 字头"), ("T", "T 字头"), ("K", "K 字头"), ("D", "D 字头"),
        ("C", "C 字头"), ("S", "S 字头"), ("Z", "Z 字头"), ("N", "N 字头"),
        ("V", "V 字头"), ("Y", "Y 字头")
    ];
    private static readonly HashSet<string> TrainLetterCategories =
        [.. TrainLetterCategoryEntries.Select(entry => entry.Key)];
    private static readonly IReadOnlyList<RollingStockTarget> HonorLocomotives =
    [
        new("HXD3CA", "8161"), new("HXD3D", "0035"), new("HXD3D", "0039"),
        new("HXD3D", "0631"), new("HXD3D", "1886"), new("HXD3D", "1893"),
        new("HXD3D", "1921"), new("HXD1", "1937"), new("HXD1C", "1927"),
        new("HXD1D", "1898"), new("HXD2B", "0001"), new("SS3B", "5151")
    ];
    // 「功成名就」的命名机车称号。键用 Targets 的显示名（机车为「型号 车号」）。
    private static readonly IReadOnlyDictionary<string, string> HonoraryLocomotiveTitles =
        new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            ["HXD3CA 8161"] = "黄继光号",
            ["HXD3D 0035"] = "雷锋号",
            ["HXD3D 0039"] = "共青团号",
            ["HXD3D 0631"] = "钢人铁马号",
            ["HXD3D 1886"] = "朱德号",
            ["HXD3D 1893"] = "毛泽东号",
            ["HXD3D 1921"] = "共产党员号",
            ["HXD1 1937"] = "延安号",
            ["HXD1C 1927"] = "八一号",
            ["HXD1D 1898"] = "周恩来号",
            ["HXD2B 0001"] = "新解放号",
            ["SS3B 5151"] = "共青团号"
        };
    private static readonly IReadOnlyList<RollingStockTarget> EarlyImportedLocomotives =
    [
        new("6Y2"), new("6G"), new("6K"), new("8G"), new("8K"), new("DJ1"),
        new("ND2"), new("ND4"), new("ND5"), new("NY5"), new("NY6"), new("NY7"), new("NJ2")
    ];
    // 「传统动力」：附表列出的国铁蒸汽机车，型号族按表里写的序号逐个展开。
    private static readonly IReadOnlyList<RollingStockTarget> SteamLocomotives =
    [
        new("JF"), ..NumberedLocomotives("JF", 1, 18, 21, 51),
        new("SL"), ..NumberedLocomotives("SL", 1, 16, 20),
        new("KD"), ..NumberedLocomotives("KD", 1, 7, 51, 55),
        new("FD"), new("KF1"), new("JS"), new("RM"), new("QJ")
    ];
    // 「四两千斤」：附表列出的国铁调车机车。
    private static readonly IReadOnlyList<RollingStockTarget> ShuntingLocomotives =
    [
        new("DF2"), new("DF4DD"), new("DF5"), new("DF7"), new("DF7B"),
        new("DF7C"), new("DF7G"), new("DF10DD"), new("DF12"), new("DFH2"),
        new("ND1"), new("ND3"), new("HXN3B"), new("HXN5B"), new("FXN3B"),
        new("FXD1H"), new("FXD3B")
    ];

    private static IEnumerable<RollingStockTarget> NumberedLocomotives(
        string model, int first, int last, params int[] extra) =>
        Enumerable.Range(first, last - first + 1)
            .Concat(extra)
            .Select(number => new RollingStockTarget($"{model}{number}"));
    // 「日薄西山」：2000 年以前停产的国内量产干线电力或内燃机车。
    private static readonly IReadOnlyList<RollingStockTarget> DiscontinuedLocomotives =
    [
        new("SS1"), new("SS6"), new("DF1"), new("DF3"), new("DF4"), new("DF4C"),
        new("DF7D"), new("DF8"), new("DF10F"), new("DFH1"), new("DFH3"), new("DFH21"),
        new("BJ")
    ];
    // 「御驾亲征」：专运型机车。
    private static readonly IReadOnlyList<RollingStockTarget> SpecialDutyLocomotives =
    [
        new("NY6"), new("DF10F"), new("DF11Z"), new("FXSY")
    ];
    private static readonly HashSet<string> ModernLocomotives =
    [
        "HXD1", "HXD1B", "HXD1C", "HXD1D", "HXD2", "HXD2B", "HXD2C",
        "HXD3", "HXD3B", "HXD3C", "HXD3CA", "HXD3D", "HXN3", "HXN5", "FXD1",
        "FXD1BA", "FXD2BA", "FXD3", "FXN3C", "FXN5C", "FXSY"
    ];
    private static readonly HashSet<string> DongfengShaoshanLocomotives =
    [
        "DF1", "DF3", "DF4", "DF4B", "DF4C", "DF4D", "DF7D", "DF8",
        "DF8B", "DF9", "DF10F", "DF11", "DF11Z", "DF11G", "DF21", "SS1", "SS3",
        "SS3B", "SS4", "SS6", "SS6B", "SS7", "SS7C", "SS7D", "SS7E",
        "SS8", "SS9"
    ];
    // 「力拔山河」：大功率货运型电力机车。
    private static readonly IReadOnlyList<RollingStockTarget> HighPowerFreightLocomotives =
    [
        new("SS3B"), new("SS4"), new("8G"), new("8K"), new("DJ1"),
        new("HXD1"), new("HXD1B"), new("HXD1C"), new("HXD2"), new("HXD2B"),
        new("HXD2C"), new("HXD3B"), new("HXD3CA"), new("FXD1BA"), new("FXD2BA")
    ];
    private static readonly IReadOnlyList<RollingStockTarget> QuasiHighSpeedLocomotives =
    [
        new("SS7D"), new("SS7E"), new("SS8"), new("SS9"),
        new("DF4D"), new("DF11"), new("DF11G")
    ];

    private static readonly IReadOnlyList<RollingStockTarget> RoyalJourneyTargets =
    [
        new("RW19T", "554154"), new("CRH1A", "1145")
    ];
    private static readonly IReadOnlyList<RollingStockTarget> FxdPrototypeLocomotives =
    [
        new("FXD1"), new("FXD3")
    ];

    // 附表5：1925 年及以前通车、今区间仍可乘坐的百年线路。
    private static readonly IReadOnlyList<HistoricalLine> HistoricalLines =
    [
        new("中东线", [("滨洲线", "哈尔滨", "满洲里"), ("滨绥线", "哈尔滨", "绥芬河")]),
        new("穆棱线", [("城鸡线", "下城子", "梨树镇")]),
        new("南满线", [("京哈线", "沈阳北", "哈尔滨"), ("沈大线", "沈阳北", "大连")]),
        new("郑通支线", [("大郑线", "通辽", "双辽")]),
        new("吉长线", [("长图线", "长春", "吉林")]),
        new("四洮线", [("平齐线", "四平", "洮南")]),
        new("安奉线", [("沈丹线", "沈阳", "丹东")]),
        new("京奉线", [("京沪线", "北京", "南仓"), ("津山线", "天津", "七道桥"), ("七滦线", "七道桥", "滦县"), ("京哈线", "滦县", "山海关"), ("沈山线", "沈阳", "山海关")]),
        new("营口支线", [("沟海线", "沟帮子", "海城")]),
        new("京绥线", [("柳村联络线", "柳村所", "广安门"), ("京包线", "昌平", "葫芦"), ("唐包线", "葫芦", "陶卜齐"), ("京包线", "陶卜齐", "台阁牧"), ("瓜房子联络线", "瓜房子", "台阁牧"), ("唐包线", "瓜房子", "包头")]),
        new("京通支线", [("京哈线", "北京", "中仓")]),
        new("津浦线", [("京沪线", "南仓", "桥南"), ("济南线", "桥南", "党家庄"), ("京沪线", "党家庄", "林场")]),
        new("临枣支线", [("枣临线", "枣庄西", "枣庄东")]),
        new("济宁支线", [("新石线", "济宁", "兖州")]),
        new("胶济线", [("胶济线", "济南", "青岛")]),
        new("博山支线", [("博山线", "淄博", "博山")]),
        new("沪宁线", [("京沪线", "南京", "上海")]),
        new("沪杭甬线", [("上海南线", "上海南", "春申"), ("沪昆线", "春申", "笕桥"), ("杭州线", "笕桥", "杭州"), ("杭甬线", "上虞", "宁波")]),
        new("京汉线", [("京广线", "北京丰台", "汉口")]),
        new("焦作支线", [("太新线", "新乡", "焦作")]),
        new("石太线", [("石太线", "石家庄", "鸣李"), ("郑太客专", "鸣李", "长风街所"), ("石太客专线", "太原", "长风街所")]),
        new("陇海线", [("陇海线", "徐州", "渑池")]),
        new("粤汉线", [("京广线", "武昌", "株洲"), ("京广线", "韶关东", "广州白云"), ("江荔联络线", "广州白云", "荔湾所")]),
        new("株萍支线", [("沪昆线", "萍乡", "株洲")]),
        new("广三线", [("广湛高铁", "荔湾所", "佛山"), ("广茂线", "狮山西所", "三水")]),
        new("广九线", [("广九线", "广州东", "深圳"), ("京九线", "常平", "深圳")]),
        new("南浔线", [("京九线", "九江", "南昌")]),
    ];

    // 附表8：车次字母与常见运用车底。Families 为细体（整个系列都匹配），
    // Models 为粗体（仅列出的子型号匹配），OptionalModels 为括号里的等效型号。
    private static readonly IReadOnlyDictionary<string, TrainLetterRule> BeforeCutoverLetterRules =
        new Dictionary<string, TrainLetterRule>(StringComparer.Ordinal)
        {
            ["G"] = new(Families: ["CR400AF", "CR400BF", "CRH380A", "CRH380B", "CRH380CL", "CRH380D"],
                Models: ["CRH2C", "CRH3C", "X2000"]),
            ["D"] = new(Families: ["CRH380A", "CRH380B", "CRH380CL", "CRH380D", "CRH1", "CRH2", "CRH5",
                    "CR300AF", "CR300BF", "CR200J", "CR200J-C"],
                Models: ["CRH3A", "CRH3C"]),
            ["C"] = new(AnyEmu: true),
            ["S"] = new(Families: ["CRH380A", "CRH2", "CRH3", "CRH6"], Models: ["CJ6", "NDJ3"]),
            ["Z"] = new(Families: ["25T", "25DT"], OptionalModels: ["19T"]),
            ["T"] = new(Families: ["25C", "25Z", "25K", "25DT"], OptionalModels: ["19K"], AnyEarlyEmu: true),
            ["N"] = new(Families: ["25A", "25B", "25G"], YearFrom: 2004, YearTo: 2009),
            ["K"] = new(Families: ["25A", "25B", "25G", "18", "18A", "19", "19A"]),
            ["V"] = new(Families: ["25A", "25B", "25G", "18", "18A", "19", "19A"]),
            ["Y"] = new(AnyCoach: true),
            ["L"] = new(AnyCoach: true,
                ExcludedCoaches: ["25C", "25Z", "25K", "25T", "19K", "19T", "25DT"]),
            ["A"] = new(AnyCoach: true,
                ExcludedCoaches: ["25C", "25Z", "25K", "25T", "19K", "19T", "25DT"]),
            ["numeric"] = new(AnyCoach: true,
                ExcludedCoaches: ["25C", "25Z", "25K", "25T", "19K", "19T", "25DT"])
        };

    private static readonly IReadOnlyDictionary<string, TrainLetterRule> FromCutoverLetterRules =
        new Dictionary<string, TrainLetterRule>(StringComparer.Ordinal)
        {
            ["X"] = new(Families: ["CR450AF", "CR450BF"]),
            ["G"] = new(Families: ["CR400AF", "CR400BF"]),
            ["T"] = new(Families: ["CR400AF", "CR400BF", "CRH380A", "CRH380B", "CRH380CL",
                "CRH380D", "CRH2C", "CRH3C"]),
            ["K"] = new(Families: ["CRH380A", "CRH380B", "CRH380CL", "CRH380D", "CRH1", "CRH2", "CRH5",
                "CR300AF", "CR300BF", "CRH3A", "CRH3C"]),
            ["D"] = new(Families: ["CR200J", "CR200J-C"]),
            ["C"] = new(Families: ["CRH1", "CRH2", "CRH3", "CRH5", "CRH6", "CJ6"]),
            ["S"] = new(Families: ["CRH6", "CRH3A-A", "CJ6", "NDJ3"]),
            ["Z"] = new(Families: ["25T", "25DT"], OptionalModels: ["19T"]),
            ["N"] = new(Families: ["25Z", "25K", "25DT"], OptionalModels: ["19K"]),
            ["V"] = new(Families: ["25A", "25B", "25G", "18", "18A", "19", "19A"]),
            ["Y"] = new(Families: ["25", "25B", "25G", "25Z", "25K", "25T",
                "19K", "19T", "18", "18A", "19", "19A"]),
            ["numeric"] = new(AnyCoach: true,
                ExcludedCoaches: ["25C", "25Z", "25K", "25T", "25DT"])
        };

    // 「熊熊烈火」：发生过起火事故的动车组车组。
    private static readonly IReadOnlyList<RollingStockTarget> FireIncidentEmus =
    [
        new("CRH380BL", "5522"),
        new("CR200J-A", "6001")
    ];
    // 「两面一体」：与国铁车站异名的城际车站，两站间换乘间隔不超过 1 小时。
    private static readonly IReadOnlyList<(string Rail, string Intercity)> TwinInterchangePairs =
    [
        ("广州南", "番禺"), ("广州新塘", "新塘南"), ("广州北", "花都"),
        ("肇庆东", "鼎湖东"), ("虎门", "虎门北"), ("惠州", "小金口"),
        ("清远", "洲心")
    ];
    // 「走投无路」：站场全部为永久尽头式且无延伸条件的车站。
    private static readonly IReadOnlyList<string> DeadEndStations =
    [
        "北京北", "延庆", "珲春", "青岛", "烟台", "荣成", "连云", "营口",
        "南京西", "浦口", "厦门", "韶山", "珠海", "香港西九龙", "重庆",
        "彭州", "离堆公园", "峨眉山", "拉萨"
    ];

    // 附表里列出的车站属性没有进 routes.db，只能按名单判定。
    // 「有容乃大」：客运站台面不少于 30 个的车站。
    private static readonly IReadOnlyList<string> LargePlatformStations =
    [
        "西安北", "北京丰台", "郑州东", "郑州航空港", "上海虹桥", "昆明南"
    ];
    // 「小巧玲珑」：全部站台长度均不超过 250 米的车站（不含城际线、市域线车站）。
    private static readonly IReadOnlyList<string> ShortPlatformStations =
    [
        "铜川东", "白河县", "高川"
    ];
    // 「见缝插针」：仅有一个岛式站台的高速铁路车站（不含城际线、市域线车站）。
    private static readonly IReadOnlyList<string> SingleIslandPlatformStations =
    [
        "青川", "富源北"
    ];
    // 「别有洞天」：站台不完全位于隧道中的车站。
    private static readonly IReadOnlyList<string> TunnelPlatformStations =
    [
        "关村坝", "白河东", "小湾东"
    ];

    // 「高屋建瓴」：附表7 的多层站场。每层记录该层实际办理客运的线路（用 routes.db 的线名）。
    private static readonly IReadOnlyList<MultiLevelStation> MultiLevelStations =
    [
        new("北京丰台",
            ["丰沙线", "京广线", "京沪线", "永丰线"],
            ["京广高铁"]),
        new("鄂州", ["武九线"], ["武石城际线"]),
        // 通甬高速线目前不在 routes.db 里，苏州南的上层只能等库补齐后才会判定。
        new("苏州南", ["沪苏湖高铁"], ["通甬高速线"]),
        new("嵊州新昌", ["甬金铁路"], ["杭台高铁绍台段"]),
        new("绍兴北", ["杭深线", "镜湖联络线"], ["杭台高铁绍台段"]),
        // 上饶：沪昆高速线在下层站场，合福高速线在上层站场。
        new("上饶", ["沪昆线", "上铅线", "沪昆高速线"], ["合福高速线"]),
        new("东莞西", ["穗深城际线"], ["广惠城际"]),
        new("峨眉", ["成昆线成攀段"], ["峨眉山线"]),
        new("新津南", ["成贵客专线"], ["天蒲线"])
    ];

    private static readonly int MultiLevelLevelCount = MultiLevelStations.Count * 2;

    // 「六龙回日」：最大坡度大于 30‰ 的线路区间。
    private static readonly IReadOnlyList<RailwaySection> SteepGradeSections =
    [
        new("南口—八达岭", "京包线", "南口", "八达岭"),
        new("宝鸡—秦岭", "宝成线", "宝鸡", "秦岭"),
        new("忠工屯—新绰源", "博林线", "忠工屯", "新绰源")
    ];

    // Non-air-conditioned coaches are the older 21/22/23/25B/30/31/M1 types plus
    // the 18/10/14/82/96 series used on international or special services. Their
    // hard-seat and hard-sleeper versions are all unairconditioned, while of the
    // soft sleepers only the 21/18/22A/22C/10/14/M1 types are.
    private static readonly HashSet<string> NonAirConditionedHardSeatAndSleeperModels =
        new(StringComparer.OrdinalIgnoreCase)
        {
            "21", "22", "22A", "22B", "22C", "23", "25B", "30", "31", "M1",
            "18", "10", "14", "82", "96"
        };

    private static readonly HashSet<string> NonAirConditionedSoftSleeperModels =
        new(StringComparer.OrdinalIgnoreCase) { "21", "18", "22A", "22C", "10", "14", "M1" };

    private static readonly Dictionary<string, HashSet<string>> NonAirConditionedCoaches =
        new(StringComparer.OrdinalIgnoreCase)
        {
            ["YZ"] = NonAirConditionedHardSeatAndSleeperModels,
            ["YW"] = NonAirConditionedHardSeatAndSleeperModels,
            ["RW"] = NonAirConditionedSoftSleeperModels,
        };

    private static readonly IReadOnlyDictionary<string, HashSet<string>> RailwayBureaus =
        new Dictionary<string, HashSet<string>>(StringComparer.Ordinal)
        {
            ["哈尔滨局"] = ["哈局哈尔滨段", "哈局牡丹江段", "哈局齐齐哈尔段"],
            ["呼和浩特局"] = ["呼和局包头段", "集通公司呼和段"],
            ["郑州局"] = ["郑州局郑州段"],
            ["南昌局"] = ["南昌局南昌段", "南昌局福州段", "南昌局福龙客车公司"],
            ["上海局"] = ["上局上海段", "上局南京段", "上局杭州段", "上局合肥段", "合九公司", "金温公司"],
            ["兰州局"] = ["兰州局兰州段", "兰州局银川段"],
            ["济南局"] = ["济南局济南段", "济南局青岛段", "济南局威海地铁"],
            ["昆明局"] = ["昆明局昆明段", "昆明局万象段", "老中铁路公司"],
            ["武汉局"] = ["武汉局武汉段", "武汉局襄阳段"],
            ["青藏公司"] = ["青藏公司西宁段"],
            ["北京局"] = ["京局北京客运段", "京局天津客运段", "京局石家庄客运段", "北京局承德车务段"],
            ["广铁集团"] = ["广铁广九段", "广铁广州段", "广铁长沙段", "广东城际公司", "广州局海口车务段", "广州局长沙车辆段"],
            ["乌鲁木齐局"] = ["乌局乌鲁木齐段", "乌局库尔勒段"],
            ["沈阳局"] = ["沈局长春段", "沈局大连段", "沈局吉林段", "沈局锦州段", "沈局沈阳段"],
            ["太原局"] = ["太原局太原客运段"],
            ["成都局"] = ["成都局成都客运段", "成都局贵阳客运段", "成都局重庆客运段"],
            ["香港铁路公司"] = ["港铁公司"],
            ["西安局"] = ["西安局西安段"],
            ["南宁局"] = ["南宁局南宁客运段", "广西沿海铁路公司"]
        };

    private static readonly HashSet<string> AllPassengerCompanies =
        RailwayBureaus.Values
            .SelectMany(companies => companies)
            .ToHashSet(StringComparer.Ordinal);

    // 附表1：各客运段品牌车次的数字部分（「薪火相传」）。车次字头不限，
    // 数字落在哪一段就算哪个客运段。客运段名称一律用软件内置的简称
    // （与 RailwayBureaus / App 的 railwayBureauSegments 保持一致）。
    private static readonly IReadOnlyList<(string Depot, int[] Numbers)> PassengerDepotBrands =
    [
        ("广铁长沙段", [1, 2]),
        ("京局北京客运段", [3, 4]),
        ("南宁局南宁客运段", [5, 6]),
        ("成都局成都客运段", [7, 8]),
        ("成都局重庆客运段", [9, 10]),
        ("沈局沈阳段", [11, 12]),
        ("上局上海段", [13, 14]),
        ("哈局哈尔滨段", [15, 16]),
        ("哈局齐齐哈尔段", [17, 18]),
        ("青藏公司西宁段", [21, 22]),
        ("济南局青岛段", [25, 26]),
        ("上局合肥段", [29, 30]),
        ("上局杭州段", [31, 32]),
        ("济南局济南段", [33, 34, 35, 36]),
        ("武汉局武汉段", [37, 38]),
        ("西安局西安段", [41, 42]),
        ("武汉局襄阳段", [43, 44, 45, 46]),
        ("哈局牡丹江段", [47, 48]),
        ("沈局长春段", [49, 50]),
        ("京局天津客运段", [51, 52, 53, 54]),
        ("广铁广州段", [55, 56, 57, 58]),
        ("南昌局福州段", [59, 60]),
        ("昆明局昆明段", [61, 62]),
        ("上局南京段", [65, 66]),
        ("南昌局南昌段", [67, 68]),
        ("乌局乌鲁木齐段", [69, 70]),
        ("京局石家庄客运段", [73, 74]),
        ("兰州局兰州段", [75, 76]),
        ("兰州局银川段", [77, 78]),
        ("郑州局郑州段", [79, 80]),
        ("集通公司呼和段", [81, 82, 83, 84]),
        ("乌局库尔勒段", [85, 86]),
        ("成都局贵阳客运段", [87, 88]),
        ("呼和局包头段", [89, 90]),
        ("太原局太原客运段", [91, 92]),
        ("沈局大连段", [93, 94, 95, 96]),
        ("广铁广九段", [97, 98])
    ];
    private static readonly IReadOnlyDictionary<int, string> PassengerDepotByBrandNumber =
        PassengerDepotBrands
            .SelectMany(entry => entry.Numbers.Select(number => (Number: number, entry.Depot)))
            .ToDictionary(entry => entry.Number, entry => entry.Depot);
    // 附表1「2026-11-25 以前的其他车次」：只对 11-25 前的行程生效；
    // 同号时与现用车次同时有效（两条规则都生效）。
    private static readonly IReadOnlyList<(string Depot, int[] Numbers)> LegacyPassengerDepotBrands =
    [
        ("京局北京客运段", [21, 22]),
        ("哈局哈尔滨段", [17, 18]),
        ("哈局齐齐哈尔段", [39, 40]),
        ("上局合肥段", [63, 64]),
        ("武汉局襄阳段", [49, 50]),
        ("沈局长春段", [59, 60]),
        ("京局天津客运段", [33, 34]),
        ("广铁广州段", [29, 30]),
        ("南昌局福州段", [45, 46]),
        ("沈局大连段", [81, 82, 83, 84])
    ];
    private static readonly IReadOnlyDictionary<int, string[]> LegacyPassengerDepotsByBrandNumber =
        LegacyPassengerDepotBrands
            .SelectMany(entry => entry.Numbers.Select(number => (Number: number, entry.Depot)))
            .GroupBy(entry => entry.Number)
            .ToDictionary(group => group.Key, group => group.Select(entry => entry.Depot).ToArray());
    // 品牌车次数字与这几个国际列车车次撞号，要单独排除。
    private static readonly HashSet<string> InternationalTrainNumbers =
        new(StringComparer.Ordinal)
        {
            "K3", "K4", "K19", "K20", "K23", "K24", "K27", "K28",
            "Z5", "Z6", "T8701", "T8702"
        };

    // 「百花齐放」：内地现存地方铁路公司独立担当的客运列车。公司名按软件内置简称的
    // 关键词匹配（历史数据里同一家公司有多种写法）。
    private static readonly IReadOnlyList<(string Key, string Label, string[] Keywords)> LocalRailwayCompanies =
    [
        ("金温公司", "金温公司", ["金温"]),
        ("福龙客车公司", "福龙客车公司", ["福龙"]),
        ("黑河公司", "黑河公司", ["黑河"]),
        ("集通公司", "集通公司", ["集通"]),
        ("广东城际公司", "广东城际公司", ["广东城际"]),
        ("威海地铁公司", "威海地铁公司", ["威海"]),
        ("广西沿海公司", "广西沿海公司", ["广西沿海"])
    ];

    // 「食为大事」：带餐车车厢的 CRH 系列，9 号车厢为餐车。
    private static readonly HashSet<string> EmuDiningCarSeries =
        new(StringComparer.OrdinalIgnoreCase)
        {
            "CRH1B", "CRH2B", "CRH380AL", "CRH380BL", "CRH380CL"
        };

    // 附表8-1：拼音名（不含声调）相同的车站组合；同组三座及以上时任意两座即可。
    private static readonly IReadOnlyList<IReadOnlyList<string>> HomophoneStationGroups =
    [
        ["白果", "柏果"],
        ["浦江", "蒲江"],
        ["百浪", "白狼"],
        ["平山", "屏山"],
        ["滨州", "彬州", "宾州"],
        ["萍乡", "凭祥"],
        ["长乐", "昌乐"],
        ["平阳", "平洋"],
        ["昌平", "常平"],
        ["乾安", "迁安"],
        ["长清", "长箐"],
        ["清城", "庆城"],
        ["大巴", "大坝"],
        ["启东", "祁东"],
        ["洞口", "东口"],
        ["黔江", "潜江"],
        ["大理", "大荔"],
        ["潜山", "前山"],
        ["大洋", "大阳", "打羊"],
        ["清远", "庆元", "清原"],
        ["东升", "东胜"],
        ["泉州南", "全州南"],
        ["丰城东", "凤城东"],
        ["石林", "石磷"],
        ["福海", "富海"],
        ["遂宁", "睢宁"],
        ["富宁", "阜宁", "抚宁"],
        ["苏州", "宿州", "肃州"],
        ["富顺", "抚顺"],
        ["泰安", "台安"],
        ["浮山", "福山"],
        ["泰山", "台山"],
        ["富裕", "扶余"],
        ["泰州", "台州"],
        ["富阳", "阜阳"],
        ["武昌", "五常"],
        ["阜阳西", "富阳西"],
        ["巫山", "武山"],
        ["福州", "抚州"],
        ["武威", "无为"],
        ["谷城", "古城"],
        ["无锡", "乌西"],
        ["高平", "高坪"],
        ["婺源", "五原"],
        ["菇园", "古源"],
        ["西丰", "息烽"],
        ["固镇", "古镇"],
        ["咸丰", "先锋"],
        ["淮安", "怀安"],
        ["香河", "襄河"],
        ["集安", "吉安"],
        ["息县", "隰县"],
        ["嘉善", "甲山"],
        ["襄阳", "向阳"],
        ["锦州", "金州", "晋州"],
        ["信宜", "新沂"],
        ["荆州", "靖州", "景州"],
        ["宜春", "伊春"],
        ["历城", "黎城"],
        ["运城", "郓城"],
        ["柳沟", "刘沟"],
        ["盐城", "晏城"],
        ["临海", "林海"],
        ["雅河", "亚河"],
        ["连江", "廉江"],
        ["榆林", "玉林"],
        ["兰岭", "兰棱"],
        ["炎陵", "鄢陵"],
        ["陇南", "龙南"],
        ["玉泉", "鱼泉"],
        ["庐山", "鲁山"],
        ["燕山", "岩山"],
        ["丽水", "溧水"],
        ["尤溪", "油溪"],
        ["林西", "临西"],
        ["益阳", "弋阳"],
        ["莱州", "来舟"],
        ["芷江", "治江"],
        ["南京", "南靖"],
        ["中山", "钟山"],
    ];
    // 附表8-2：专名不易区分且相距较远的车站组合；前后两侧各到访至少一座。
    private static readonly IReadOnlyList<(IReadOnlyList<string> First, IReadOnlyList<string> Second)> LookalikeStationGroups =
    [
        (["白河"], ["白河县", "白河东"]),
        (["保康"], ["保康县"]),
        (["白水县"], ["白水镇"]),
        (["北屯"], ["北屯市"]),
        (["广州白云"], ["白云北", "白云南", "白云西"]),
        (["长汀", "长汀南"], ["长汀镇"]),
        (["朝阳南"], ["朝阳镇", "朝阳村"]),
        (["东海"], ["东海县"]),
        (["东明县"], ["东明村"]),
        (["东兴"], ["东兴市"]),
        (["福山", "福山北"], ["福山镇"]),
        (["古城"], ["古城东"]),
        (["光明"], ["光明城"]),
        (["固镇"], ["新固镇"]),
        (["河口北"], ["河口南"]),
        (["金华"], ["金华镇"]),
        (["金山"], ["金山北", "金山卫"]),
        (["龙山镇"], ["龙山北"]),
        (["普安"], ["普安县"]),
        (["清河"], ["清河城"]),
        (["沙河"], ["沙河市"]),
        (["三江"], ["三江县", "三江南"]),
        (["沙湾", "沙湾南"], ["沙湾市"]),
        (["西平"], ["西平西"]),
        (["永安", "永安南"], ["永安乡", "永安镇"]),
    ];

    // 「周游胜境」：以 5A 级景区命名的国铁车站，不含与所在县级及以上行政区同名的景区，
    // 同一景区有多座同名车站时取距离最近的一座（26w53 规格的 38 座）。
    private static readonly IReadOnlyList<string> ScenicStations =
    [
        "八达岭长城", "野三坡", "白洋淀", "平遥古城", "五台山北", "雁门关", "阿尔山",
        "五女山", "长白山", "查干湖", "千岛湖", "雁荡山", "溪口", "横店", "天台山",
        "九华山", "天柱山", "太姥山", "庐山", "泰山", "蒙山", "红旗渠", "武当山西",
        "凤凰古城", "丹霞山", "罗浮山", "西湖东", "天涯海角", "南山北", "青城山",
        "离堆公园", "剑门关", "黄龙九寨", "普者黑", "华山", "六盘山", "沙坡头", "茶卡"
    ];

    private static readonly IReadOnlyList<RailwaySection> YangtzeBridges =
    [
        new("长江源特大桥", "青藏线", "沱沱河", "雁石坪"),
        new("虎跳峡金沙江大桥", "滇藏铁路", "拉市海", "小中甸"),
        new("三堆子金沙江大桥", "成昆线成攀段", "三堆子", "攀枝花"),
        new("成昆复线金沙江大桥", "峨广铁路", "盐边", "普达"),
        new("水富金沙江大桥", "内六线", "一步滩", "翠屏"),
        new("宜宾金沙江公铁大桥", "成贵客专线", "屏山", "宜宾西"),
        new("宜宾临港长江大桥", "渝昆高铁渝宜段", "宜宾东", "宜宾"),
        new("白沙沱长江大桥", "渝贵线", "重庆西", "珞璜南"),
        new("明月峡长江大桥", "重庆东环铁路", "皂角树所", "迎龙"),
        new("长寿长江大桥", "渝怀线", "长寿", "王家坝"),
        new("韩家沱长江大桥", "宁蓉线宁渝段", "丰都", "涪陵北"),
        new("万州长江大桥", "万凉线", "万州", "五桥"),
        new("宜昌长江大桥", "宁蓉线宁渝段", "宜昌东", "宜昌南"),
        new("枝城长江大桥", "焦柳线焦怀段", "枝江", "枝城"),
        new("武汉长江大桥", "京广线", "汉西", "武昌"),
        new("天兴洲长江大桥", "京广高铁", "横店东", "武汉"),
        new("天兴洲长江大桥", "滠武线", "滠口", "武汉"),
        new("黄冈长江大桥", "武冈城际线", "华容东", "黄冈西"),
        new("鳊鱼洲长江大桥", "京港高铁安九段", "黄梅南", "庐山"),
        new("九江长江大桥", "京九线", "小池口", "九江"),
        new("安庆长江大桥", "宁安城际线", "池州", "安庆"),
        new("铜陵长江大桥", "合福高速线", "无为", "铜陵北"),
        new("铜陵长江大桥", "庐铜线", "龙桥", "钟鸣所"),
        new("芜湖长江三桥", "合杭高铁", "芜湖北", "芜湖"),
        new("芜湖长江大桥", "淮南线", "裕溪口", "芜湖"),
        new("大胜关长江大桥", "京沪高速线", "滁州", "南京南"),
        new("大胜关长江大桥", "宁蓉线宁渝段", "南京南", "浦口"),
        new("南京长江大桥", "京沪线", "林场", "南京"),
        new("五峰山长江大桥", "连镇铁路", "扬州东", "大港南"),
        new("沪苏通长江大桥", "沪苏通线", "南通西", "张家港")
    ];

    // 附表2：35 座黄河大桥。
    private static readonly IReadOnlyList<RailwaySection> YellowRiverBridges =
    [
        new("河口黄河大桥", "兰新客专线", "兰州西", "陈家湾西"),
        new("八盘峡黄河大桥", "兰青线", "八盘峡", "张家祠"),
        new("兰新铁路黄河大桥", "兰新线", "河口南", "龙泉寺"),
        new("西固黄河大桥", "中川铁路", "西固", "树屏"),
        new("东岗黄河大桥", "包兰线", "水源", "兰州东"),
        new("靖远黄河大桥", "红会线", "吴家川", "靖远西"),
        new("靖远黄河特大桥", "银兰高铁", "平川西", "靖远北"),
        new("中卫黄河大桥", "宝中线", "宣和", "柳家庄"),
        new("中宁黄河特大桥", "太中线", "中宁东", "黄羊湾"),
        new("永宁黄河特大桥", "定银线", "灵武", "银川南"),
        new("银川机场黄河特大桥", "银兰高铁", "银川东", "河东机场"),
        new("乌海黄河大桥", "包银高铁", "乌海南", "惠农南"),
        new("三道坎黄河大桥", "包兰线", "乌海东", "乌海西"),
        new("磴口黄河特大桥", "包银高铁", "磴口", "碱柜"),
        new("三盛公黄河大桥", "包兰线", "巴彦高勒", "杭锦旗"),
        new("包西铁路黄河特大桥", "包西线", "包头", "达拉特西"),
        new("呼准鄂铁路黄河特大桥", "呼鄂线", "托克托东", "准格尔"),
        new("吴堡黄河特大桥", "太中线", "柳林南", "吴堡"),
        new("禹门口黄河大桥", "侯阎线", "禹门口", "韩城"),
        new("风陵渡黄河大桥", "南同蒲线", "风陵渡", "孟塬"),
        new("晋陕黄河特大桥", "大西高铁", "永济北", "大荔"),
        new("焦枝铁路黄河大桥", "焦柳线焦怀段", "留庄", "王庄"),
        new("郑焦城际铁路黄河大桥", "郑太客专", "黄河景区", "武陟"),
        new("郑焦城际铁路黄河大桥", "京广线", "焦作东", "南阳寨"),
        new("郑新黄河大桥", "京广高铁", "新乡东", "郑州东"),
        new("万滩黄河大桥", "济郑高铁", "新乡南", "杨庄所"),
        new("长东黄河大桥", "新石线", "文庄村", "东明县"),
        new("孙口黄河大桥", "京九线", "台前", "梁山"),
        new("台前黄河大桥", "京港高铁雄商段", "台前东", "梁山"),
        new("长清黄河大桥", "济郑高铁", "长清", "茌平南"),
        new("曹家圈黄河特大桥", "京沪线", "晏城", "桥南"),
        new("济南黄河大桥", "京沪高速线", "德州东", "济南西"),
        new("济南黄河大桥", "齐河联络线", "大漠刘所", "济南西"),
        new("泺口黄河大桥", "济南线", "桥南", "济南"),
        new("济南黄河公铁两用桥", "石济客专线", "大郑庄所", "济南东"),
        new("济阳黄河特大桥", "济滨高速线", "遥墙机场", "济阳"),
        new("龙居黄河大桥", "德大线", "利津南", "刘集")
    ];
    private static readonly IReadOnlyList<RailwaySection> SeaBayBridges =
    [
        new("普兰店海湾特大桥", "沈大高速线", "瓦房店西", "金普"),
        new("宁德特大桥", "杭深线", "宁德", "罗源"),
        new("平潭海峡公铁大桥", "福平铁路", "长乐南", "平潭"),
        new("湄洲湾跨海大桥", "甬广高铁福漳段", "莆田", "泉港"),
        new("泉州湾跨海大桥", "甬广高铁福漳段", "泉州东", "泉州南"),
        new("安海湾特大桥", "甬广高铁福漳段", "泉州南", "禾山所"),
        new("杏林大桥", "鹰厦线", "杏林", "厦门高崎")
    ];

    // 附表4：承担客运、长度超过 20 公里的特长隧道。
    private static readonly IReadOnlyList<RailwaySection> Tunnels =
    [
        new("松山湖隧道", "广惠城际", "道滘", "常平东"),
        new("深港隧道", "广深港高速线", "深圳北", "香港西九龙"),
        new("新关角隧道", "青藏线", "天峻", "察汗诺"),
        new("平安隧道", "川青铁路青黄段", "石大关", "叠溪"),
        new("西秦岭隧道", "兰渝线兰渭段", "陇南", "姚渡"),
        new("太行山隧道", "石太客专线", "获鹿所", "阳泉北"),
        new("德胜隧道", "川青铁路青黄段", "镇江关", "松潘"),
        new("秦岭马白山隧道", "武西高铁云十段", "商洛西", "蓝田"),
        new("中天山隧道", "南疆线", "鱼儿沟", "马兰"),
        new("青云山隧道", "永莆线", "永泰", "涵江北"),
        new("小相岭隧道", "峨广铁路", "越西", "喜德西"),
        new("吕梁山隧道", "太中线", "汾阳", "吕梁"),
        new("当金山隧道", "敦煌线", "肃北", "苏干湖"),
        new("乌鞘岭隧道", "兰新线", "打柴沟", "龙沟"),
        new("跃龙门隧道", "川青铁路青黄段", "高川", "茂县")
    ];

    // 「蜀道不难」要求的 7 个横穿秦岭的客运区间。
    private static readonly IReadOnlyList<RailwaySection> QinlingPassages =
    [
        new("兰渝线", "兰渝线兰渭段", "夏官营客所", "广元"),
        new("宝成线", "宝成线", "宝鸡", "阳平关"),
        new("西成客专线", "西成客专线", "鄠邑", "洋县西"),
        new("西康线", "西康线", "引镇", "大岭铺"),
        new("西渝高速线", "西渝高铁西康段", "西安东", "安康西"),
        new("宁西线", "宁西线西合段", "西峡", "渭南西"),
        new("武西高速线", "武西高铁云十段", "十堰东", "蓝田")
    ];

    // 「飞云之上」：海拔高于 3000 米的客运铁路区间，行经其中任意一段即可。
    // 站名按 routes.db 的写法：兰新客专线只有「大通西」；川藏铁路拉林段在库里
    // 只到协荣，拉萨—协荣那一段由拉日线覆盖。判定用交集，不必走完整段。
    private static readonly IReadOnlyList<RailwaySection> HighAltitudeSections =
    [
        new("青藏线德令哈—拉萨", "青藏线", "德令哈", "拉萨"),
        new("川藏线林芝—拉萨", "川藏铁路拉林段", "林芝", "协荣"),
        new("拉日线全线", "拉日线", "拉萨", "日喀则"),
        new("兰新客专线大通—民乐", "兰新客专线", "大通西", "民乐"),
        new("格库线全线", "格库线", "格尔木河所", "库尔勒"),
        new("滇藏线拉市海—香格里拉", "滇藏铁路", "拉市海", "香格里拉"),
        new("川青线黄胜关—镇江关", "川青铁路青黄段", "黄胜关", "镇江关"),
        new("敦煌线肃北—大柴旦东", "敦煌线", "肃北", "大柴旦东")
    ];

    // 「生不逢时」：降标修建且无法恢复的线路区间。线名一律按 routes.db 的写法
    // （京包客专张包段→京包客专线张包段、杭黄高速线→杭昌高铁、连镇客专线→连镇铁路、
    // 郑渝高速线→郑渝高铁、银兰高速线→银兰高铁、哈牡高速线→哈牡客专线、
    // 海南环岛高速线西段→海南环岛高铁西段、渝贵客专线→渝贵线、峨广线→峨广铁路）。
    private static readonly IReadOnlyList<RailwaySection> DowngradedSections =
    [
        new("京张高速线", "京张高速线", "北京北", "张家口"),
        new("京包客专线张包段", "京包客专线张包段", "张家口", "包头"),
        new("西成客专线西安北—江油", "西成客专线", "西安北", "江油"),
        new("成贵客专线乐山—贵阳东", "成贵客专线", "乐山", "贵阳东"),
        new("武石城际线", "武石城际线", "肖马杨所", "大冶北"),
        new("徐兰高速线宝鸡南—兰州西", "徐兰高速线", "宝鸡南", "兰州西"),
        new("石济客专线", "石济客专线", "石家庄", "济南东"),
        new("杭昌高铁", "杭昌高铁", "杭州南", "黄山北"),
        new("连镇铁路", "连镇铁路", "董集", "丹徒"),
        new("郑渝高铁", "郑渝高铁", "郑州东", "重庆北"),
        new("宁安城际线", "宁安城际线", "南京南", "安庆"),
        new("银兰高铁吴忠—中卫南", "银兰高铁", "吴忠", "中卫南"),
        new("哈牡客专线", "哈牡客专线", "哈尔滨", "牡丹江"),
        new("海南环岛高铁西段", "海南环岛高铁西段", "海口", "三亚"),
        new("渝贵线", "渝贵线", "童家溪所", "贵阳"),
        new("峨广铁路", "峨广铁路", "燕岗", "广通北")
    ];

    // 「云梯高架」：陇海线杨连弟大桥（下行线渑池—三门峡间）。
    private static readonly IReadOnlyList<RailwaySection> YangliandiBridge =
    [
        new("杨连弟大桥", "陇海线", "渑池", "三门峡")
    ];

    // 「神州铁脊」：附表8 的「八纵八横」通道。Excel 里的区间按 routes.db 的写法落地
    // （京包客专线张包段、张大客专、兰渝线拆段等），没写区间的取该线首末站；灰色标注的
    // 计划线路（津潍、通甬、合湛、济滨、潍宿、沪渝蓉南通西—扬州、雄忻、兰合、成万）
    // 尚未开通，不参与判定。通道内全部区段都完整行经才算完成一条通道。
    private static readonly IReadOnlyList<HighSpeedCorridor> HighSpeedCorridors =
    [
        new("沿海通道", true,
        [
            new("丹大城际线", "丹大线", "丹东", "大连北"),
            new("沈大高速线", "沈大高速线", "大连北", "下夹河所"),
            new("盘营高速线", "盘营高速线", "盘锦北", "营口东"),
            new("京哈线", "京哈线", "龙家营所", "盘锦北"),
            new("潍荣高速线", "潍荣高铁", "潍坊北", "昌邑"),
            new("潍烟高速线", "潍烟高铁", "昌邑", "芝罘"),
            new("青荣城际线", "青荣城际线", "烟台南", "荣成"),
            new("潍荣高速线", "潍荣高铁", "莱西", "荣成"),
            new("青荣城际线", "青荣城际线", "柘车河所", "莱西"),
            new("青盐线", "青盐线", "青岛北", "圩洋所"),
            new("徐盐客专线", "徐盐客专线", "圩洋所", "盐城"),
            new("盐通高速线", "盐通高铁", "盐城", "南通西"),
            new("甬广高速线", "甬广高铁福漳段", "福州南", "北溪头所"),
            new("甬广高速线", "甬广高铁汕广段", "汕头", "广州新塘"),
            new("广湛高速线", "广湛高铁", "广州", "湛江北"),
            new("深湛线", "深湛线江湛段", "江门", "湛江西"),
            new("邕北线", "邕北线", "钦州北", "合浦"),
            new("钦防线", "钦防线", "钦州北", "防城港北"),
            new("防东线", "防东铁路", "防城港北", "东兴市")
        ]),
        new("京沪通道", true,
        [
            new("京沪高速线", "京沪高速线", "北京南", "上海虹桥"),
            new("宁杭高速线", "宁杭高速线", "南京南", "杭州东"),
            new("合杭高速线", "合杭高铁", "肥东", "桐庐东"),
            new("京津城际线", "京津城际线", "北京南", "滨海"),
            new("京唐城际线", "京唐城际", "北京通州", "宝坻"),
            new("京滨城际线", "京滨城际", "宝坻", "北辰"),
            new("徐盐客专线", "徐盐客专线", "宿迁", "淮安东"),
            new("连镇线", "连镇铁路", "淮安东", "扬州东"),
            new("沪苏通线", "沪苏通线", "南通西", "黄渡")
        ]),
        new("京港（台）通道", true,
        [
            new("京雄城际线", "京雄城际", "北京西", "雄安"),
            new("京港高速线", "京港高铁雄商段", "雄安", "商丘"),
            new("京港高速线", "京港高铁商合段", "商丘", "合肥北城"),
            new("合福高速线", "合福高速线", "合肥北城", "福州"),
            new("福平线", "福平铁路", "福州", "平潭"),
            new("京港高速线", "京港高铁安九段", "双岭所", "庐山"),
            new("昌九城际线", "昌九城际线", "南昌西", "九江"),
            new("京港高速线", "京港高铁昌赣段", "南昌东", "赣州西"),
            new("京港高速线", "京港高铁赣深段", "赣州西", "光明城"),
            new("广深港高速线", "广深港高速线", "光明城", "香港西九龙")
        ]),
        new("京哈—京港澳通道", true,
        [
            new("京哈高速线", "京哈高铁京沈段", "北京朝阳", "沈阳"),
            new("京哈高速线", "京哈高速线沈哈段", "沈阳北", "哈尔滨"),
            new("京广高速线", "京广高铁", "北京丰台", "广州南"),
            new("广深港高速线", "广深港高速线", "广州南", "香港西九龙"),
            new("广珠城际线", "广珠城际线", "广州南", "珠海")
        ]),
        new("呼南通道", true,
        [
            new("京包客专线", "京包客专线张包段", "乌兰察布", "呼和浩特东"),
            new("乌大高速线", "乌大高铁", "乌兰察布", "大同南"),
            new("大西高速线", "大西高铁", "怀仁东", "太原南"),
            new("郑太客专线", "郑太客专", "南阳寨", "长风街所"),
            new("郑渝高速线", "郑渝高铁", "郑州东", "襄阳东"),
            new("襄荆高速线", "襄荆高铁", "襄阳东", "荆门西"),
            new("渝厦高速线", "渝厦高铁常长段", "常德", "黄金园所"),
            new("益永线", "益永线", "娄底", "邵阳"),
            new("衡柳线", "衡柳线", "永州", "柳州"),
            new("柳南城际线", "柳南客专线", "柳州", "南宁")
        ]),
        new("京昆通道", true,
        [
            new("京雄城际线", "京雄城际", "北京西", "雄安"),
            new("京张高速线", "京张高速线", "北京北", "张家口"),
            new("京包客专线", "京包客专线张包段", "张家口", "怀安"),
            new("张大客专", "张大客专", "怀安", "怀仁东"),
            new("大西高速线", "大西高铁", "怀仁东", "西安北"),
            new("西渝高速线", "西渝高铁西康段", "西安东", "安康西"),
            new("西成高速线", "西成客专线", "西安北", "成都东"),
            new("渝昆高速线", "渝昆高铁渝宜段", "重庆西", "宜宾"),
            new("成宜高速线", "成宜高铁", "成都东", "宜宾东")
        ]),
        new("包（银）海通道", true,
        [
            new("包西高速线", "包西高铁延西段", "延安", "西安东"),
            new("银西高速线", "银西高铁西吴段", "西安北", "吴忠"),
            new("西渝高速线", "西渝高铁西康段", "西安东", "安康西"),
            new("郑渝高速线", "郑渝高铁", "万州北", "重庆北"),
            new("渝贵线", "渝贵线", "童家溪所", "贵阳"),
            new("贵南高速线", "贵南高铁", "龙里北", "南宁东"),
            new("邕北线", "邕北线", "南宁东", "合浦"),
            new("海南环岛高铁线西段", "海南环岛高铁西段", "海口", "三亚"),
            new("海南环岛高铁线东段", "海南环岛高铁东段", "海口", "三亚")
        ]),
        new("兰（西）广通道", true,
        [
            new("川青线", "川青铁路青黄段", "青白江", "黄胜关"),
            new("兰渝线", "兰渝线兰渭段", "兰州东", "渭沱"),
            new("成贵客专线", "成贵客专线", "成都东", "贵阳东"),
            new("渝贵线", "渝贵线", "童家溪所", "贵阳"),
            new("贵广高速线", "贵广客专线", "贵阳东", "广州南")
        ]),
        new("绥满通道", false,
        [
            new("滨绥线", "滨绥线", "牡丹江", "绥芬河"),
            new("哈牡高速线", "哈牡客专线", "哈尔滨", "牡丹江"),
            new("哈齐客专线", "哈齐客专线", "哈尔滨", "齐齐哈尔")
        ]),
        new("京兰通道", false,
        [
            new("京张高速线", "京张高速线", "北京北", "张家口"),
            new("京包客专线", "京包客专线张包段", "张家口", "包头"),
            new("包银高速线", "包银高铁", "包头", "银川"),
            new("银兰高速线", "银兰高铁", "银川", "树屏")
        ]),
        new("青银通道", false,
        [
            new("济青高速线", "济青高速线", "济南东", "红岛"),
            new("石济客专线", "石济客专线", "石家庄", "济南东"),
            new("石太客专线", "石太客专线", "石家庄", "太原南"),
            new("太中线", "太中线", "太原南", "定边"),
            new("定银线", "定银线", "定边", "银川南")
        ]),
        new("陆桥通道", false,
        [
            new("徐连高速线", "徐连高铁", "徐州东", "连云港"),
            new("徐兰高速线", "徐兰高速线", "徐州东所", "兰州西"),
            new("兰新客专线", "兰新客专线", "兰州西", "乌鲁木齐")
        ]),
        new("沿江通道", false,
        [
            new("沪渝蓉高速线", "沪渝蓉高铁武宜段", "新沟北所", "金巴岭所"),
            new("沪苏湖高速线", "沪苏湖高铁", "上海虹桥", "湖州"),
            new("合杭高速线", "合杭高铁", "肥东", "湖州"),
            new("宜兴高速线", "宜兴高铁宜昌段", "宜昌北", "兴山"),
            new("郑渝高速线", "郑渝高铁", "襄阳东", "重庆北"),
            new("沪宁城际线", "沪宁高速线", "上海", "南京"),
            new("宁蓉线", "宁蓉线宁渝段", "南京南", "重庆北"),
            new("宁蓉线", "宁蓉线成渝段", "成都东", "重庆北"),
            new("武西高速线", "武西高铁云十段", "云梦东", "襄阳东"),
            new("成渝高速线", "成渝高速线成沙段", "成都东", "沙坪坝")
        ]),
        new("沪昆通道", false,
        [
            new("沪昆高速线", "沪昆高速线", "上海虹桥", "昆明南")
        ]),
        new("厦渝通道", false,
        [
            new("杭深线", "杭深线", "厦门北", "漳州"),
            new("龙漳线", "龙漳线", "龙岩", "漳州"),
            new("赣瑞龙线", "赣瑞龙线", "赣县", "龙岩"),
            new("渝厦高速线", "渝厦高铁渝常段", "重庆东", "兴发村所"),
            new("渝厦高速线", "渝厦高铁常长段", "常德", "黄金园所")
        ]),
        new("广昆通道", false,
        [
            new("南广线", "南广线", "南宁", "广州南"),
            new("南昆客专线", "南昆客专线", "南宁", "昆明南")
        ])
    ];

    private static readonly IReadOnlyList<RailwaySection> FlattenedCorridorSections =
        HighSpeedCorridors
            .SelectMany(corridor => corridor.Sections)
            .Distinct()
            .ToList();

    private static readonly Lazy<IReadOnlyDictionary<string, IReadOnlyDictionary<string, int>>> RouteStations = new(LoadRouteStations);
    private static readonly Lazy<IReadOnlySet<string>> KnownStations = new(() =>
        RouteStations.Value.Values
            .SelectMany(stations => stations.Keys)
            .ToHashSet(StringComparer.Ordinal));
    // 旧线路库用这些合成线路表示出入境；新库只把口岸线修到国境站，存量行程仍按它们认。
    private static readonly string[] BorderRouteMarkers = ["丹东国境线", "绥芬河交界", "满洲里交界", "二连交界", "阿拉山口交界", "凭祥交界"];
    // 新库里口岸线的终点站。磨憨（境）单独判——它的境外段也在库里。
    private static readonly string[] BorderStationNames = ["丹东", "绥芬河", "满洲里", "二连", "阿拉山口", "凭祥"];

    // 使者莅临的别国首都车站。同一座城市的多个车站算作一项（阿斯塔纳的 1 号站与光明之路站），
    // 站名按别名做包含匹配，因为行程里的站名是用户自由填写的（"河内嘉林"、"莫斯科雅罗斯拉夫尔"
    // 都应算作到访）。
    private static readonly IReadOnlyList<ForeignCapitalStation> ForeignCapitals =
    [
        new("莫斯科", "莫斯科（雅罗斯拉夫尔）", ["雅罗斯拉夫尔"]),
        new("乌兰巴托", "乌兰巴托", ["乌兰巴托"]),
        new("平壤", "平壤", ["平壤"]),
        new("河内", "河内（嘉林）", ["嘉林"]),
        new("万象", "万象", ["万象"]),
        new("阿斯塔纳", "阿斯塔纳（1号站、光明之路站）", ["阿斯塔纳", "光明之路"])
    ];

    // 附表5：内地省会、自治区首府、直辖市与香港的主城区车站，供「纵横九州」
    // （每座城市任意一站）与「功盖振声」（全部必选站）判定。站名已按 NormalizedStation
    // 去掉末尾的「站」；Required=false 即附表里带 * 的站。旧站名只收录无歧义的——
    // 中华门站的旧名「南京南」与现南京南站撞车、长宁站的旧名「上海西」与现上海西站撞车。
    private static readonly IReadOnlyList<CapitalStation> CapitalStations =
    [
        new("北京", "北京", true, []),
        new("乌鲁木齐", "乌鲁木齐", true, []),
        new("济南", "济南", true, []),
        new("武汉", "汉口", true, []),
        new("北京", "北京南", true, []),
        new("乌鲁木齐", "乌鲁木齐南", true, []),
        new("济南", "济南西", true, []),
        new("武汉", "武昌", true, []),
        new("北京", "北京西", true, []),
        new("银川", "银川", true, []),
        new("济南", "济南东", true, []),
        new("武汉", "武汉", true, []),
        new("北京", "北京北", true, []),
        new("银川", "河东机场", true, []),
        new("济南", "大明湖", true, []),
        new("武汉", "武汉东", true, []),
        new("北京", "北京东", true, []),
        new("西宁", "西宁", true, []),
        new("济南", "遥墙机场", false, []),
        new("武汉", "天河机场", true, []),
        new("北京", "北京丰台", true, ["丰台"]),
        new("西宁", "西宁西", false, []),
        new("合肥", "合肥", true, []),
        new("武汉", "南湖东", true, []),
        new("北京", "北京朝阳", true, []),
        new("兰州", "兰州", true, []),
        new("合肥", "合肥南", true, []),
        new("武汉", "汤逊湖", true, []),
        new("北京", "清河", true, []),
        new("兰州", "兰州西", true, []),
        new("合肥", "合肥西", true, []),
        new("武汉", "庙山", true, []),
        new("北京", "北京大兴", true, []),
        new("兰州", "兰州新区", true, []),
        new("合肥", "合肥北城", true, []),
        new("武汉", "普安", true, []),
        new("北京", "北京通州", true, []),
        new("兰州", "中川机场东", true, []),
        new("合肥", "肥西", true, []),
        new("武汉", "纸坊东", true, []),
        new("北京", "通州西", true, []),
        new("兰州", "福利区", true, []),
        new("南京", "南京", true, []),
        new("武汉", "后湖", false, []),
        new("北京", "中仓", true, []),
        new("兰州", "陈官营", true, []),
        new("南京", "南京南", true, []),
        new("武汉", "金银潭", false, []),
        new("北京", "乔庄东", true, []),
        new("兰州", "西固", true, []),
        new("南京", "南京北", false, []),
        new("长沙", "长沙", true, []),
        new("北京", "房山东", true, []),
        new("兰州", "秦王川", true, []),
        new("南京", "仙林", true, []),
        new("长沙", "长沙南", true, []),
        new("北京", "良乡", true, []),
        new("西安", "西安", true, []),
        new("南京", "江宁", true, []),
        new("长沙", "长沙西", false, []),
        new("北京", "昌平", true, []),
        new("西安", "西安北", true, []),
        new("南京", "南京西", false, []),
        new("长沙", "麓谷", false, []),
        new("北京", "昌平北", true, []),
        new("西安", "西安东", true, []),
        new("南京", "中华门", false, []),
        new("长沙", "尖山", false, []),
        new("北京", "三家店", true, []),
        new("西安", "西安西", true, ["阿房宫"]),
        new("南京", "浦口", false, ["南京北"]),
        new("长沙", "谷山", false, []),
        new("哈尔滨", "哈尔滨", true, []),
        new("西安", "引镇", true, ["西安南"]),
        new("南京", "古雄", false, []),
        new("长沙", "八方山", false, []),
        new("哈尔滨", "哈尔滨西", true, []),
        new("西安", "临潼", true, []),
        new("上海", "上海", true, []),
        new("长沙", "观沙岭", false, []),
        new("哈尔滨", "哈尔滨东", true, []),
        new("西安", "高陵", true, []),
        new("上海", "上海南", true, []),
        new("长沙", "开福寺", false, []),
        new("哈尔滨", "哈尔滨北", true, []),
        new("西安", "阿房宫南", true, []),
        new("上海", "上海西", true, ["真如"]),
        new("长沙", "树木岭", false, []),
        new("哈尔滨", "香坊", true, []),
        new("西安", "三民村", false, []),
        new("上海", "上海东", false, []),
        new("长沙", "香樟路", false, []),
        new("哈尔滨", "孙家", true, []),
        new("拉萨", "拉萨", true, []),
        new("上海", "上海虹桥", true, []),
        new("长沙", "湘府路", false, []),
        new("哈尔滨", "平房", true, []),
        new("成都", "成都", false, []),
        new("上海", "上海宝山", false, []),
        new("长沙", "洞井", false, []),
        new("哈尔滨", "王岗", true, []),
        new("成都", "成都东", true, []),
        new("上海", "上海松江", true, ["松江", "松江南"]),
        new("长沙", "先锋", false, []),
        new("长春", "长春", true, []),
        new("成都", "成都南", true, []),
        new("上海", "莘庄", true, []),
        new("南宁", "南宁", true, []),
        new("长春", "长春西", true, []),
        new("成都", "成都西", true, []),
        new("上海", "南翔北", true, []),
        new("南宁", "南宁东", true, []),
        new("沈阳", "沈阳", true, []),
        new("成都", "双流西", true, []),
        new("上海", "安亭北", true, []),
        new("南宁", "南宁西", true, []),
        new("沈阳", "沈阳北", true, []),
        new("成都", "双流机场", true, []),
        new("上海", "安亭西", true, []),
        new("南宁", "南宁北", true, []),
        new("沈阳", "沈阳南", true, []),
        new("成都", "成都龙泉驿", true, []),
        new("上海", "春申", true, []),
        new("海口", "海口", true, []),
        new("沈阳", "榆树台", false, []),
        new("成都", "天府", true, []),
        new("上海", "新桥", true, []),
        new("海口", "海口东", true, []),
        new("天津", "天津", true, []),
        new("成都", "安靖", true, []),
        new("上海", "车墩", true, []),
        new("海口", "美兰", true, []),
        new("天津", "天津西", true, []),
        new("成都", "犀浦", true, []),
        new("上海", "长宁", false, []),
        new("海口", "老城镇", true, []),
        new("天津", "天津南", true, []),
        new("成都", "红光镇", true, []),
        new("上海", "徐家汇", false, []),
        new("海口", "长流", true, []),
        new("天津", "北辰", true, []),
        new("成都", "郫县", true, []),
        new("上海", "南翔", false, []),
        new("海口", "秀英", true, []),
        new("天津", "塘沽", true, []),
        new("成都", "郫县西", true, []),
        new("上海", "封浜", false, []),
        new("海口", "城西", true, []),
        new("天津", "滨海", true, []),
        new("重庆", "重庆", false, []),
        new("南昌", "南昌", true, []),
        new("广州", "广州", true, []),
        new("天津", "滨海西", true, []),
        new("重庆", "重庆西", true, []),
        new("南昌", "南昌西", true, []),
        new("广州", "广州东", true, []),
        new("天津", "军粮城北", true, []),
        new("重庆", "重庆北", true, []),
        new("南昌", "南昌南", true, []),
        new("广州", "广州南", true, []),
        new("天津", "天津机场", false, []),
        new("重庆", "重庆东", true, []),
        new("南昌", "南昌东", true, []),
        new("广州", "广州北", true, []),
        new("呼和浩特", "呼和浩特", true, []),
        new("重庆", "沙坪坝", true, []),
        new("杭州", "杭州", true, []),
        new("广州", "广州白云", true, []),
        new("呼和浩特", "呼和浩特东", true, []),
        new("重庆", "江北机场", true, []),
        new("杭州", "杭州东", true, []),
        new("广州", "广州新塘", true, []),
        new("太原", "太原", true, []),
        new("重庆", "重庆南", false, []),
        new("杭州", "杭州南", true, []),
        new("广州", "广州西", false, []),
        new("太原", "太原南", true, []),
        new("重庆", "小南海", false, []),
        new("杭州", "杭州西", true, []),
        new("香港", "香港红磡", false, ["九龙"]),
        new("太原", "汾河", true, []),
        new("重庆", "茄子溪", false, []),
        new("杭州", "临平南", true, []),
        new("香港", "香港西九龙", true, []),
        new("石家庄", "石家庄", true, []),
        new("重庆", "义渡古镇", false, ["大渡口"]),
        new("杭州", "钱塘", false, []),
        new("石家庄", "石家庄北", true, []),
        new("重庆", "伏牛溪", false, []),
        new("杭州", "萧山机场", false, []),
        new("石家庄", "石家庄东", true, []),
        new("贵阳", "贵阳", true, []),
        new("杭州", "艮山门", false, []),
        new("石家庄", "柳辛庄", false, []),
        new("贵阳", "贵阳北", true, []),
        new("杭州", "临平", false, []),
        new("郑州", "郑州", true, []),
        new("贵阳", "贵阳东", true, []),
        new("杭州", "南星桥", false, []),
        new("郑州", "郑州东", true, []),
        new("贵阳", "龙洞堡", true, []),
        new("福州", "福州", true, []),
        new("郑州", "郑州西", true, []),
        new("贵阳", "白云北", true, []),
        new("福州", "福州南", true, []),
        new("郑州", "南阳寨", true, []),
        new("贵阳", "白云西", true, []),
        new("福州", "长乐", true, []),
        new("郑州", "郑州航空港", true, []),
        new("贵阳", "金阳", true, []),
        new("郑州", "新郑机场", true, []),
        new("贵阳", "金阳南", true, []),
        new("郑州", "黄河景区", true, []),
        new("昆明", "昆明", true, []),
        new("郑州", "贾鲁河", true, []),
        new("昆明", "昆明南", true, []),
        new("郑州", "绿博园", true, []),
        new("昆明", "昆明北", false, []),
        new("郑州", "南曹", true, []),
        new("郑州", "孟庄", true, []),
    ];
    private static readonly IReadOnlyList<string> CapitalCityNames =
        CapitalStations.Select(station => station.City).Distinct(StringComparer.Ordinal).ToList();
    private static readonly int RequiredCapitalStationCount =
        CapitalStations.Count(station => station.Required);

    private sealed record AchievementDefinition(
        string Id,
        string Category,
        string Icon,
        string Title,
        string Description,
        int Experience,
        int? MaxExperience = null,
        string? Note = null,
        string? NarrativeNote = null,
        bool Hidden = false,
        Func<List<PublicTrip>, List<AchievementReview>, DateTime, AchievementContext?,
            AchievementProgress?>? Progress = null,
        Func<List<PublicTrip>, double, AchievementProgress?>? MaxProgress = null,
        Func<List<PublicTrip>, IReadOnlyList<AchievementRequirement>?>? Requirements = null,
        Func<List<PublicTrip>, IReadOnlyList<AchievementTripHighlight>?>? Highlights = null,
        ExperienceTierSpec? Tier = null,
        ExperienceChangeNote? ChangeNote = null,
        Func<List<PublicTrip>, int>? Bonus = null,
        Func<AchievementTriggerInput, PublicTrip?>? Trigger = null,
        // 评价类成就的解锁行程可能不在铁路行程列表里（非铁路或被删除），
        // 因此单独允许直接返回行程 ID。
        Func<AchievementTriggerInput, long?>? TripIdTrigger = null,
        // 未取得时整张卡片都不下发（区别于普通隐藏成就的「？？？」）。
        bool HideWhenLocked = false,
        // 不参与「未知领域」的隐藏成就计数。
        bool ExcludeFromUnknownTerritory = false);

    private sealed record AchievementTriggerInput(
        List<PublicTrip> Trips,
        List<AchievementReview> Reviews,
        List<AchievementReaction> Reactions,
        AchievementContext? Context,
        PublicTrip? LatestTrip);

    /// <summary>「经验分阶」的一条：Measure 返回进度百分比 p（或附加进度数 d），
    /// Formula 是表格里给出的原始计算式。最终加成先向下取整到 5 的倍数，再与 0 取大，
    /// 与起码经验相加后由最高经验兜底。</summary>
    private sealed record ExperienceTierSpec(
        Func<List<PublicTrip>, double> Measure,
        Func<double, double> Formula,
        bool AdditionalCount = false);

    // 进度百分比的档位左端点：0-19、20-32、33-49、50-65、66-79、80-99、100-149、150-199、200+。
    private static readonly double[] PercentTierBoundaries = [0, 20, 33, 50, 66, 80, 100, 150, 200];

    private static readonly IReadOnlyList<string> FourFamousNorthStations =
        ["阳泉北", "盘锦北", "孝感北", "邵阳北"];
    // 「异域风情」的口岸目标。崇左站改判凭祥站；出入境判定另走 BorderRouteMarkers 的凭祥交界线。
    private static readonly IReadOnlyList<(string Key, string Label)> BorderPortTargets =
    [
        ("阿拉山口", "阿拉山口站"), ("二连", "二连站"), ("满洲里", "满洲里站"),
        ("绥芬河", "绥芬河站"), ("丹东", "丹东站"), ("集安", "集安站"),
        ("霍尔果斯", "霍尔果斯站"), ("磨憨", "磨憨站"), ("凭祥", "凭祥站")
    ];
    private static readonly IReadOnlyList<string> VerticalChinaStations = ["漠河", "三亚"];
    private static readonly IReadOnlyList<string> HorizontalChinaStations = ["阿克陶", "抚远"];
    private static readonly IReadOnlyList<string> SkyAndSeaStations = ["雁石坪", "香港西九龙"];
    private static readonly IReadOnlyList<string> FourExtremesStations =
        ["漠河", "三亚", "阿克陶", "抚远"];
    private static readonly IReadOnlyList<string> StarrySkyStations =
        ["东风南", "岢岚", "文昌", "冕宁"];
    private static readonly IReadOnlyList<string> EastRedSunRisesStations = ["东方红", "太阳升"];
    private static readonly IReadOnlyList<(string Key, string Label)> EightDirectionsTrainLetters =
    [
        ("G", "G 字头"), ("T", "T 字头"), ("K", "K 字头"), ("D", "D 字头"),
        ("C/S", "C/S 字头"), ("Z", "Z 字头"), ("N", "N 字头"), ("V", "V 字头")
    ];
    private static readonly HashSet<string> EightDirectionsTrainLetterSet =
        [.. EightDirectionsTrainLetters.Select(entry => entry.Key)];
    private static readonly IReadOnlyList<(string Key, string Label, char[] Initials)> RainbowStationGroups =
    [
        ("赤/红", "赤/红字头车站", ['赤', '红']), ("黄", "黄字头车站", ['黄']),
        ("绿", "绿字头车站", ['绿']), ("青", "青字头车站", ['青']),
        ("蓝", "蓝字头车站", ['蓝']), ("紫", "紫字头车站", ['紫'])
    ];
    private static readonly IReadOnlyList<(string Key, string Label, char[] Initials)> ChineseNumeralStationGroups =
        "零一二三四五六七八九十百千万"
            .Select(initial => (Key: initial.ToString(), Label: $"{initial}字头车站", Initials: new[] { initial }))
            .ToList();

    // 「高瞻远瞩」的第二个识别条件：昆明—丽江一线售卖一人软包的四个区间。
    // 区间按行程的起讫站判定，两个方向都算。
    private static readonly IReadOnlyList<(string First, string Second)> OnePersonCompartmentSections =
    [
        ("昆明", "丽江"),
        ("丽江", "大理"),
        ("大理", "鹤庆"),
        ("鹤庆", "丽江")
    ];

    /// <summary>「经验分阶」的说明尾巴：满分要求、满分经验与变化趋势。
    /// MaxExperience 只在表列上限实际达不到时才覆盖（目前只有「两面一体」）。</summary>
    private sealed record ExperienceChangeNote(
        string Requirement,
        string Trend,
        int? MaxExperience = null);

    private static string? NoteWithExperienceChange(AchievementDefinition definition)
    {
        if (definition.ChangeNote is not { } change) return definition.Note;
        var max = change.MaxExperience ?? definition.MaxExperience ?? definition.Experience;
        var suffix = $"满分要求：{change.Requirement}；满分经验：{max} 点；{change.Trend}";
        return string.IsNullOrEmpty(definition.Note) ? suffix : $"{definition.Note}；{suffix}";
    }

    /// <summary>「截至 …」类附注的日期前缀，按运行当天的年月生成。</summary>
    private static string AsOfNow => $"截至 {DateTime.Today.Year} 年 {DateTime.Today.Month} 月";

    private static readonly IReadOnlyList<AchievementDefinition> Definitions =
    [
        new("freeMeal", FunJourneys, "restaurant_outlined", "蹭吃蹭喝", "在用餐时段乘坐单程不超过 50 公里的商务座", 10,
            Note: "11:00—13:00、17:00—19:00",
            NarrativeNote: "下班车上正好把晚饭解决了",
            Trigger: i => First(i.Trips, UnlocksFreeMeal)),
        new("overnightSeat", ExtremeChallenges, "airline_seat_recline_extra_outlined", "坐待天明",
            "乘坐硬座或二等座，完整度过 00:00 至 06:00", 10,
            NarrativeNote: "相与枕藉乎座中，而知东方之既白",
            Trigger: i => First(i.Trips, UnlocksOvernightSeat)),
        new("tightTransfer", ExtremeChallenges, "transfer_within_a_station", "极限换乘", "完成同站换乘，换乘时间少于 10 分钟", 10,
            MaxExperience: 50,
            NarrativeNote: "哦，那是接近的",
            Tier: new(
                trips => Percent(10 - TightestTransferMinutes(trips), 10),
                p => Math.Exp(0.05 * p) + 3),
            ChangeNote: new("换乘时间不超过 2 分钟", "换乘时间越短，经验越高（指数递增）"),
            Trigger: i => FirstTightTransfer(i.Trips)),
        new("wellPreparedTransfer", ExtremeChallenges, "schedule_outlined", "充分打算", "完成同站换乘，等待至少 6 小时但不超过 12 小时", 10,
            NarrativeNote: "在候车厅打发时间的方式其实很多",
            Trigger: i => FirstWellPreparedTransfer(i.Trips)),
        new("twinInterchange", ExtremeChallenges, "compare_arrows", "两面一体",
            "在拥有同一站前广场的国铁车站与对应的异名城际车站之间完成间隔不超过 1 小时的换乘", 10,
            MaxExperience: 25,
            NarrativeNote: "其他地方也学着点，除了票价",
            Progress: (trips, reviews, today, context) => P(TwinInterchangeCount(trips), 1),
            MaxProgress: (trips, oneStoneConditions) => M(TwinInterchangeCount(trips), TwinInterchangePairs.Count),
            Requirements: trips => TwinInterchangeRequirements(trips),
            Tier: new(
                trips => Percent(TwinInterchangeCount(trips), TwinInterchangePairs.Count),
                p => 0.2 * p - 5),
            ChangeNote: new($"{TwinInterchangePairs.Count} 组站对全部完成换乘", "完成的站对数越多，经验越高（线性递增）"),
            Trigger: i => FirstTwinInterchange(i.Trips)),
        new("sevenDayStreak", Milestones, "local_fire_department", "马不停蹄", "连续 7 天乘坐列车", 15,
            NarrativeNote: "买了计次票的话就会很方便",
            Progress: (trips, reviews, today, context) => P(LongestStreak(trips), 7),
            Trigger: i => FirstStreakCompletion(i.Trips, 7)),
        new("thirtyDayStreak", Milestones, "calendar_month_outlined", "漂泊不定", "连续 30 天乘坐列车", 30,
            NarrativeNote: "不要停下来啊……",
            Progress: (trips, reviews, today, context) => P(LongestStreak(trips), 30),
            Trigger: i => FirstStreakCompletion(i.Trips, 30)),
        new("duration24Hours", ExtremeChallenges, "looks_one_outlined", "恍如昨日", "乘坐单程时长至少 24 小时的列车", 10,
            NarrativeNote: "下车后多活动活动吧",
            Progress: (trips, reviews, today, context) => P(MaxDurationHours(trips), 24),
            Trigger: i => First(i.Trips, trip => ValidDuration(trip) >= TimeSpan.FromHours(24))),
        new("duration48Hours", ExtremeChallenges, "looks_two_outlined", "旦复旦兮", "乘坐单程时长至少 48 小时的列车", 25,
            NarrativeNote: "跪求硬座过夜技巧",
            Progress: (trips, reviews, today, context) => P(MaxDurationHours(trips), 48),
            Trigger: i => First(i.Trips, trip => ValidDuration(trip) >= TimeSpan.FromHours(48))),
        new("duration72Hours", ExtremeChallenges, "looks_3_outlined", "舟车劳顿", "乘坐单程时长至少 72 小时的列车", 50,
            NarrativeNote: "也许只有临客了",
            Progress: (trips, reviews, today, context) => P(MaxDurationHours(trips), 72),
            Trigger: i => First(i.Trips, trip => ValidDuration(trip) >= TimeSpan.FromHours(72))),
        new("all25Series", RailwayCatalog, "palette_outlined", "五彩斑斓", "分别乘坐全部常规 25 系列客车型号", 30,
            Note: "19K 与 19T 分别判定为 25K 与 25T",
            NarrativeNote: "反对直特换桶.mp4",
            Progress: (trips, reviews, today, context) => P(
                CollectedCount(trips, trip => Regular25Matches(trip.RollingStock)), Regular25Models.Count),
            Requirements: trips => CollectionRequirements(
                trips,
                Regular25Models.OrderBy(model => model, StringComparer.Ordinal)
                    .Select(model => (Key: model, Label: model)),
                trip => Regular25Matches(trip.RollingStock)),
            Trigger: i => FirstCollectionCompletion(i.Trips, Regular25Models,
                trip => Regular25Matches(trip.RollingStock))),
        new("allEmuSeries", RailwayCatalog, "view_module_outlined", "琳琅满目", "分别乘坐全部常规和谐号、复兴号系列", 40,
            NarrativeNote: "从博采众长到自主创新的历程缩影",
            Progress: (trips, reviews, today, context) => P(
                CollectedCount(trips, trip => EmuMatches(trip.RollingStock)),
                EmuModelFamilies.Count),
            Requirements: trips => CollectionRequirements(
                trips,
                EmuModelFamilies.Select(family => (Key: family.Series, Label: family.Series)),
                trip => EmuMatches(trip.RollingStock)),
            Trigger: i => FirstCollectionCompletion(i.Trips, EmuSeriesNames, trip => EmuMatches(trip.RollingStock))),
        new("allSeatTypes", RailwayCatalog, "checklist_outlined", "我全都要", "分别乘坐全部常规席别", 40,
            NarrativeNote: "能看出你很热衷于尝试未体验过的事物",
            Progress: (trips, reviews, today, context) => P(CollectedCount(trips, SeatTypeMatches), RegularSeatTypes.Count),
            Requirements: trips => CollectionRequirements(
                trips,
                RegularSeatTypes.Select(seat => (Key: seat, Label: seat)),
                SeatTypeMatches),
            Trigger: i => FirstCollectionCompletion(i.Trips, RegularSeatTypes, SeatTypeMatches)),
        new("noSeat12Hours", ExtremeChallenges, "fitness_center_outlined", "体力非凡", "持硬座或二等座无座车票乘坐至少 12 小时", 25,
            NarrativeNote: "还好国铁没有放开自由席",
            Progress: (trips, reviews, today, context) => P(MaxDurationHours(trips.Where(IsNoSeat)), 12),
            Trigger: i => First(i.Trips, trip => IsNoSeat(trip) &&
                ValidDuration(trip) >= TimeSpan.FromHours(12))),
        new("sweatLikeRain", ExtremeChallenges, "mode_fan_off", "汗如雨下", "在 5 至 9 月乘坐单程至少 12 小时的非空调列车", 15,
            NarrativeNote: "即使风扇开到最大也是杯水车薪",
            Progress: (trips, reviews, today, context) => P(MaxDurationHours(trips.Where(trip => HasNonAirConditionedCoach(trip.RollingStock))), 12),
            Trigger: i => First(i.Trips, trip => Departure(trip).Month is >= 5 and <= 9 &&
                ValidDuration(trip) >= TimeSpan.FromHours(12) &&
                HasNonAirConditionedCoach(trip.RollingStock))),
        new("hundredTickets", Milestones, "collections_bookmark_outlined", "日积月累", "累计出发 100 次", 10,
            NarrativeNote: "总有一天会习惯乘火车出行的",
            Progress: (trips, reviews, today, context) => P(trips.Count, 100),
            Trigger: i => i.Trips.Count >= 100 ? i.Trips[99] : null),
        new("midnightBoarding", ExtremeChallenges, "nightlight_outlined", "夜半钟声",
            "在 00:00 至 05:00 乘车或下车", 10,
            MaxExperience: 25,
            Note: "乘降均在 00:00 至 05:00 时，同日乘降 20 点，跨日 25 点",
            NarrativeNote: "您旅途辛苦了",
            Bonus: MidnightBoardingBonus,
            ChangeNote: new("乘降均在 00:00 至 05:00 且跨日", "阶梯式：同日乘降 20 点，跨日 25 点"),
            Trigger: i => First(i.Trips, UnlocksMidnightBoarding)),
        new("wallFacingSeat", FunJourneys, "visibility_off_outlined", "一墙障目",
            "乘坐除 CRH2 或 CRH380A 系列外第 1 或 18 排的二等座 A 或 F 座位", 10,
            NarrativeNote: "别逗你E2叔叔笑了",
            Trigger: i => First(i.Trips, UnlocksWallFacingSeat)),
        new("cornerSeat", FunJourneys, "event_seat", "象塔一隅", "至少 10 次且 1/3 以上的二等座行程落座 F 座位", 25,
            NarrativeNote: "无丝竹之乱耳，无案牍之劳形",
            Progress: (trips, reviews, today, context) => SeatRowProgress(trips, 'F'),
            Trigger: i => FirstSeatRowCompletion(i.Trips, 'F')),
        new("overlookedSeat", FunJourneys, "chair", "左右为难", "至少 10 次且 1/3 以上的二等座行程落座 B 座位", 25,
            NarrativeNote: "全体都有，保持睡姿端正，向后卧倒，开睡！",
            Progress: (trips, reviews, today, context) => SeatRowProgress(trips, 'B'),
            Trigger: i => FirstSeatRowCompletion(i.Trips, 'B')),
        new("hundredStations", Milestones, "location_on_outlined", "百站印记", "累计到访过 100 座不同的客运车站", 15,
            NarrativeNote: "虽然不少车站千篇一律，但也有些独具特色",
            Progress: (trips, reviews, today, context) => P(trips.SelectMany(trip => new[] { trip.FromStation.Trim(), trip.ToStation.Trim() }).Where(value => value.Length > 0).Distinct(StringComparer.Ordinal).Count(), 100),
            Highlights: trips => HundredStationsHighlights(trips),
            Trigger: i => FirstStationCompletion(i.Trips, 100)),
        new("thousandKilometers", Milestones, "straighten_outlined", "千里足迹", "完成单程至少 1,000 公里的行程", 10,
            NarrativeNote: "适千里者，如今无需三月聚粮",
            Progress: (trips, reviews, today, context) => P(trips.Select(trip => trip.MileageKm).DefaultIfEmpty(0).Max(), 1000),
            Trigger: i => First(i.Trips, trip => trip.MileageKm >= 1000)),
        new("fourThousandKmJourney", Milestones, "nights_stay_outlined", "云月相照",
            "完成单程至少 4,000 公里的行程", 30,
            NarrativeNote: "还是得准备好两三天的干粮",
            Progress: (trips, reviews, today, context) => P(trips.Select(trip => trip.MileageKm).DefaultIfEmpty(0).Max(), 4000),
            Trigger: i => First(i.Trips, trip => trip.MileageKm >= 4000)),
        new("airRail", Touring, "connecting_airports_outlined", "扶摇直上", "累计到访至少 3 座不同的国内机场铁路站", 15,
            MaxExperience: 50,
            NarrativeNote: "一对恋人在虹桥机场分手的故事是虚构的，听听就行了",
            Progress: (trips, reviews, today, context) => P(AirportStationCount(trips), 3),
            MaxProgress: (trips, oneStoneConditions) => M(AirportStationCount(trips), AirportRailStations.Count),
            Requirements: trips => StationRequirements(trips, AirportRailStations),
            Tier: new(
                trips => Percent(AirportStationCount(trips), AirportRailStations.Count),
                p => 0.4 * p - 5),
            ChangeNote: new($"{AirportRailStations.Count} 座机场铁路站全部到访", "到访站数越多，经验越高（线性递增）"),
            Trigger: i => FirstAirportStationCompletion(i.Trips, 3)),
        new("acrossTheRealm", Touring, "travel_explore", "纵横九州",
            "到访内地全部省会、自治区首府、直辖市以及香港的任意一座主城区车站", 30,
            Note: "不含非国铁管理的城际车站与市域铁路车站",
            NarrativeNote: "就只差一个台湾了",
            Progress: (trips, reviews, today, context) => P(CapitalCityCount(trips), CapitalCityNames.Count),
            Requirements: trips => CollectionRequirements(
                trips,
                CapitalCityNames.Select(city => (Key: city, Label: city)),
                trip => CapitalCitiesFor(trip)),
            Trigger: i => FirstCapitalCityCompletion(i.Trips, CapitalCityNames.Count)),
        new("railFerry", Touring, "directions_boat_outlined", "长风破浪", "乘坐经由任意轮渡线的列车，或在大连与烟台之间完成 24 小时内的跨海接续", 15,
            NarrativeNote: "谁不喜欢看火车上船呢",
            Requirements: trips => RailFerryRequirements(trips),
            Trigger: i => FirstRailFerryCompletion(i.Trips)),
        new("railwayWorkerPassenger", RailwayCatalog, "engineering_outlined", "顺风班车", "乘坐一次路用列车", 25,
            Note: "车次 57XXX 或 40XXX",
            NarrativeNote: "目前为数不多能收到纸票的方式",
            Trigger: i => First(i.Trips, trip => Regex.IsMatch(trip.TrainNumber.Trim(), @"^(?:57|40)\d{3}$"))),
        new("verticalChina", Touring, "swap_vert", "通津南北", "分别到访漠河站和三亚站", 10,
            MaxExperience: 50,
            NarrativeNote: "一周之内，感受四季",
            Progress: (trips, reviews, today, context) => P(VisitedStationCount(trips, VerticalChinaStations), VerticalChinaStations.Count),
            Requirements: trips => StationRequirements(trips, VerticalChinaStations),
            Tier: new(
                trips => StationPairPerDayCount(trips, "漠河", "三亚", 30),
                d => DailyWindowBonus(d), AdditionalCount: true),
            ChangeNote: new("两次到访间隔不超过 4 天", "间隔越短，经验越高（线性递增）"),
            Trigger: i => FirstStationPairCompletion(i.Trips, "漠河", "三亚")),
        new("horizontalChina", Touring, "swap_horiz", "东奔西走", "分别到访阿克陶站和抚远站", 10,
            MaxExperience: 50,
            NarrativeNote: "乌苏里江畔旭日初升，帕米尔高原繁星满天",
            Progress: (trips, reviews, today, context) => P(VisitedStationCount(trips, HorizontalChinaStations), HorizontalChinaStations.Count),
            Requirements: trips => StationRequirements(trips, HorizontalChinaStations),
            Tier: new(
                trips => StationPairPerDayCount(trips, "阿克陶", "抚远", 30),
                d => DailyWindowBonus(d), AdditionalCount: true),
            ChangeNote: new("两次到访间隔不超过 4 天", "间隔越短，经验越高（线性递增）"),
            Trigger: i => FirstStationPairCompletion(i.Trips, "阿克陶", "抚远")),
        new("eastRedSunRises", Touring, "wb_sunny_outlined", "其道大光", "分别到访东方红站和太阳升站", 15,
            MaxExperience: 30,
            NarrativeNote: "我们的生活天天向上♪我们的前程万丈光芒♪",
            Progress: (trips, reviews, today, context) => P(VisitedStationCount(trips, EastRedSunRisesStations), EastRedSunRisesStations.Count),
            Requirements: trips => StationRequirements(trips, EastRedSunRisesStations),
            Tier: new(
                trips => StationPairPerDayCount(trips, "东方红", "太阳升", 30),
                d => 1.5 * (d + 2), AdditionalCount: true),
            ChangeNote: new("两次到访间隔不超过 4 天", "间隔越短，经验越高（线性递增）"),
            Trigger: i => FirstStationPairCompletion(i.Trips, "东方红", "太阳升")),
        new("highSpeedExperiment", ExtremeChallenges, "speed_outlined", "动若脱兔", "完成时长超过 1 小时且均速超过 300 公里/小时的行程", 15,
            NarrativeNote: "虽乘奔御风，不以疾也",
            Trigger: i => First(i.Trips, trip => ValidDuration(trip) > TimeSpan.FromHours(1) && AverageSpeed(trip) > 300)),
        new("slowCrawl", ExtremeChallenges, "slow_motion_video_outlined", "龟速爬行", "完成时长超过 1 小时且均速不超过 50 公里/小时的行程", 10,
            NarrativeNote: "这几十年前修的路压根就开不快",
            Trigger: i => First(i.Trips, trip => ValidDuration(trip) > TimeSpan.FromHours(1) && AverageSpeed(trip) is > 0 and <= 50)),
        new("slowerThanCycling", ExtremeChallenges, "directions_bike_outlined", "举步维艰",
            "完成时长超过 1 小时且均速不超过 30 公里/小时的行程", 30,
            NarrativeNote: "火车不比单车快，不只云南",
            Trigger: i => First(i.Trips, trip => ValidDuration(trip) > TimeSpan.FromHours(1) && AverageSpeed(trip) is > 0 and <= 30)),
        new("arduousJourney", ExtremeChallenges, "remove_road_outlined", "道阻且长",
            "完成时长超过 1 小时且均速不超过 120 公里/小时的 G 字头行程", 15,
            NarrativeNote: "等我上了客专之后你还笑得出来吗",
            Trigger: i => First(i.Trips, trip =>
                TrainNumberClassifier.Normalize(trip.TrainNumber).StartsWith("G", StringComparison.Ordinal) &&
                ValidDuration(trip) > TimeSpan.FromHours(1) && AverageSpeed(trip) is > 0 and <= 120)),
        new("fleetingMoment", FunJourneys, "flash_on_outlined", "转瞬即逝", "乘坐福田或深圳北与香港西九龙之间的一等座、特等座或商务座", 20,
            NarrativeNote: "指你的钱",
            Trigger: i => First(i.Trips, UnlocksFleetingMoment)),
        new("borderPorts", Touring, "language_outlined", "异域风情",
            "到访任意边境口岸客运车站", 20,
            MaxExperience: 50,
            NarrativeNote: "前面的区域，办了护照再来探索吧",
            Progress: (trips, reviews, today, context) => P(BorderPortCount(trips), 1),
            MaxProgress: (trips, oneStoneConditions) => M(BorderPortCount(trips), BorderPortTargets.Count),
            Requirements: trips => BorderPortRequirements(trips),
            Tier: new(
                trips => Percent(BorderPortCount(trips), BorderPortTargets.Count),
                p => 0.3 * p),
            ChangeNote: new($"{BorderPortTargets.Count} 处口岸全部到访", "到访处数越多，经验越高（线性递增）"),
            Trigger: i => First(i.Trips, trip => BorderPortTargets.Any(target => MatchesBorderPort(trip, target.Key)))),
        new("singleBikeBorder", Touring, "departure_board_outlined", "单车问边", "乘坐国际列车从任一口岸车站出入境", 30,
            NarrativeNote: "……我护照领到了",
            Trigger: i => First(i.Trips, UnlocksBorderCrossing)),
        new("travelerAbroad", Touring, "luggage_outlined", "他乡旅人", "从任一口岸车站入境后 14 天内由另一口岸车站出境", 50,
            NarrativeNote: "你挥了挥衣袖，没有带走一片云彩",
            Trigger: i => FirstDifferentBorderCompletion(i.Trips)),
        new("skyAndSea", Touring, "filter_hdr_outlined", "上天入海", "分别到访雁石坪站和香港西九龙站", 10,
            MaxExperience: 50,
            NarrativeNote: "可上九天揽月，可下五洋捉鳖，谈笑凯歌还",
            Progress: (trips, reviews, today, context) => P(VisitedStationCount(trips, SkyAndSeaStations), SkyAndSeaStations.Count),
            Requirements: trips => StationRequirements(trips, SkyAndSeaStations),
            Tier: new(
                trips => StationPairPerDayCount(trips, "雁石坪", "香港西九龙", 30),
                d => DailyWindowBonus(d), AdditionalCount: true),
            ChangeNote: new("两次到访间隔不超过 4 天", "间隔越短，经验越高（线性递增）"),
            Trigger: i => FirstStationPairCompletion(i.Trips, "雁石坪", "香港西九龙")),
        new("greatWallExpress", RailwayCatalog, "electric_bolt_outlined", "飞驰长城", "乘坐一种 17 编组的动力分散动车组", 10,
            NarrativeNote: "惊人的长度，极致的运量",
            Requirements: trips => RollingStockRequirements(trips, GreatWallExpressModels),
            Trigger: i => FirstRollingStockMatch(i.Trips, GreatWallExpressModels)),
        new("qinlingPassage", Touring, "landscape_outlined", "蜀道不难", "至少经由 3 条铁路线路完整横穿秦岭", 20,
            MaxExperience: 40,
            NarrativeNote: "西当太白有铁道，可以横插群山间",
            Progress: (trips, reviews, today, context) => P(
                UnionSectionCount(trips, AvailableSections(QinlingPassages)), 3),
            MaxProgress: (trips, oneStoneConditions) => M(
                UnionSectionCount(trips, AvailableSections(QinlingPassages)), QinlingPassages.Count),
            Requirements: trips => UnionSectionRequirements(
                trips, AvailableSections(QinlingPassages)),
            Tier: new(
                trips => Percent(UnionSectionCount(trips, AvailableSections(QinlingPassages)),
                    QinlingPassages.Count),
                p => 0.4 * p - 20),
            ChangeNote: new($"{QinlingPassages.Count} 条线路全部完整横穿秦岭", "线路数越多，经验越高（线性递增）"),
            Trigger: i => FirstUnionSectionThresholdCompletion(
                i.Trips, AvailableSections(QinlingPassages), 3)),
        new("tunnelCollection", Touring, "subway_outlined", "云霞明灭",
            "行经至少 5 座承担客运的 20 公里以上的特长隧道", 15,
            MaxExperience: 40,
            Note: $"{AsOfNow}共 {Tunnels.Count} 座",
            NarrativeNote: "这就是地铁吧",
            Progress: (trips, reviews, today, context) => SectionProgress(trips, Tunnels, 5),
            MaxProgress: (trips, oneStoneConditions) => M(
                SectionCoverageCount(trips, AvailableSections(Tunnels)), Tunnels.Count),
            Requirements: trips => SectionRequirements(trips, AvailableSections(Tunnels)),
            Tier: new(
                trips => Percent(SectionCoverageCount(trips, AvailableSections(Tunnels)), Tunnels.Count),
                p => 0.4 * p - 15),
            ChangeNote: new($"{Tunnels.Count} 座特长隧道全部行经", "行经的座数越多，经验越高（线性递增）"),
            Trigger: i => FirstSectionThresholdCompletion(i.Trips, AvailableSections(Tunnels), 5)),
        new("lonelyPlanet", Touring, "travel_explore_outlined", "孤独星球", "分别乘坐经由和若线与格库线的列车", 30,
            NarrativeNote: "21世纪工程奇迹之环塔克拉玛干沙漠铁路",
            Progress: (trips, reviews, today, context) => P(CollectedCount(trips, trip => MatchingRoutes(trip, ["若和铁路", "格库线"])), 2),
            Requirements: trips => RouteRequirements(trips, ["若和铁路", "格库线"]),
            Trigger: i => FirstRouteCollectionCompletion(i.Trips, ["若和铁路", "格库线"])),
        new("aboveTheClouds", Touring, "cloud_outlined", "飞云之上",
            "行经至少 3 条铁路线路的海拔高于 3,000 米的区间", 20,
            MaxExperience: 40,
            NarrativeNote: "不敢高声语，恐惊天上人",
            Progress: (trips, reviews, today, context) => P(HighAltitudeSectionCount(trips), 3),
            MaxProgress: (trips, oneStoneConditions) => M(HighAltitudeSectionCount(trips), HighAltitudeSections.Count),
            Requirements: trips => AboveTheCloudsRequirements(trips),
            Tier: new(
                trips => Percent(HighAltitudeSectionCount(trips), HighAltitudeSections.Count),
                p => 0.4 * p - 20),
            ChangeNote: new($"{HighAltitudeSections.Count} 段高海拔区间全部行经", "区间数越多，经验越高（线性递增）"),
            Trigger: i => FirstIntersectingSectionThresholdCompletion(
                i.Trips, AvailableSections(HighAltitudeSections), 3)),
        new("missedEra", Touring, "trending_down", "生不逢时", "行经至少 3 条降标修建且无法恢复的线路的区间", 10,
            MaxExperience: 50,
            NarrativeNote: "高阻牛叉♪降标满地开花♪",
            Progress: (trips, reviews, today, context) => P(DowngradedSectionCount(trips), 3),
            MaxProgress: (trips, oneStoneConditions) => M(DowngradedSectionCount(trips), DowngradedSections.Count),
            Requirements: trips => DowngradedRequirements(trips),
            Tier: new(
                trips => Percent(DowngradedSectionCount(trips), DowngradedSections.Count),
                p => 0.7 * p - 30),
            ChangeNote: new($"{DowngradedSections.Count} 条降标线路全部行经", "线路数越多，经验越高（线性递增）"),
            Trigger: i => FirstIntersectingSectionThresholdCompletion(
                i.Trips, AvailableSections(DowngradedSections), 3)),
        new("hundredThousandKilometers", Milestones, "route_outlined", "轻车熟路", "累计乘车里程至少 100,000 公里", 25,
            NarrativeNote: "你对哪里的印象最深刻呢",
            Progress: (trips, reviews, today, context) => P(trips.Where(trip => trip.MileageKm > 0).Sum(trip => trip.MileageKm), 100000),
            Trigger: i => FirstCumulativeMileageCompletion(i.Trips, 100000)),
        new("fTrain", RailwayCatalog, "u_turn_left_outlined", "中途遣返", "乘坐一次 F 字头列车", 40,
            NarrativeNote: "列车行驶未半而中道折返",
            Trigger: i => First(i.Trips, trip => trip.TrainNumber.Trim().StartsWith("F", StringComparison.OrdinalIgnoreCase))),
        new("axleOverheat", RailwayCatalog, "device_thermostat_outlined", "轴温过高", "乘坐一次 CR400BF-5033 号列车", 25,
            NarrativeNote: "西成机破京沪焚，掌声送给○○人",
            Trigger: i => FirstRollingStockMatch(i.Trips, [new("CR400BF", "5033")])),
        new("permanentMagnetPower", RailwayCatalog, "bolt_outlined", "永磁动力", "乘坐一次 CRH380AN 型列车", 25,
            NarrativeNote: "未来的应用前景一片光明",
            Trigger: i => FirstRollingStockMatch(i.Trips, [new("CRH380AN")])),
        new("daytimeComet", RailwayCatalog, "flare_outlined", "白昼彗星",
            "乘坐 FXD1 或 FXD3 原型机车牵引的列车", 20,
            NarrativeNote: "仿佛从天而降的奇迹一般",
            Requirements: trips => RollingStockRequirements(trips, FxdPrototypeLocomotives),
            Trigger: i => FirstRollingStockMatch(i.Trips, FxdPrototypeLocomotives)),
        new("advantageIsMine", Touring, "sports_score_outlined", "优势在我", "到访徐州站或徐州东站", 10,
            NarrativeNote: "站场规模，是15线对13线",
            Requirements: trips => StationRequirements(trips, ["徐州", "徐州东"]),
            Trigger: i => FirstStationVisit(i.Trips, ["徐州", "徐州东"])),
        new("thousandMilesToSea", Touring, "waves_outlined", "去海千里", "到访额敏站或铁厂沟站", 15,
            NarrativeNote: "欧亚大陆难抵极并没有想象的那样干燥",
            Requirements: trips => StationRequirements(trips, ["额敏", "铁厂沟"]),
            Trigger: i => FirstStationVisit(i.Trips, ["额敏", "铁厂沟"])),
        new("platformSubsidence", Touring, "vertical_align_bottom_outlined", "站台沉降", "到访杭州东站", 10,
            NarrativeNote: "事实上只有头尾几节车厢能明显感受到沉降",
            Trigger: i => FirstStationVisit(i.Trips, ["杭州东"])),
        new("happyPlanet", Touring, "mood", "快乐星球", "到访高兴站", 10,
            NarrativeNote: "233333333333333……",
            Trigger: i => FirstStationVisit(i.Trips, ["高兴"])),
        new("gobiThunder", Touring, "bolt", "戈壁惊雷", "到访低窝铺站", 20,
            MaxExperience: 50,
            NarrativeNote: "Not found.",
            Progress: (trips, reviews, today, context) => P(
                VisitedStationCount(trips, ["低窝铺"]), 1),
            MaxProgress: (trips, oneStoneConditions) => M(
                ArrivedByGobiTrain(trips) ? 1 : 0, 1),
            Requirements: trips => GobiThunderRequirements(trips),
            Bonus: trips => ArrivedByGobiTrain(trips) ? 30 : 0,
            ChangeNote: new("乘 8921/2/3/4 次（新车次 Z1121/2/3/4）到达", "阶梯式：普通到达 20 点，指定车次 50 点"),
            Trigger: i => FirstStationVisit(i.Trips, ["低窝铺"])),
        new("lanxiVisit", Touring, "brightness_7_outlined", "青空若现", "到访兰溪站", 15,
            NarrativeNote: "「年少的我们，以为只要说过了永远，就一定能够永远」",
            Trigger: i => FirstStationVisit(i.Trips, ["兰溪"])),
        new("archaeologyTeam", Milestones, "history_edu_outlined", "朝花夕拾", "录入 2010 年以前的行程", 25,
            MaxExperience: 50,
            NarrativeNote: "那时跟火车站售票员打好关系能赚大钱",
            // 朝花夕拾的解锁进度按当前年份折算：行程越老越接近 2010 年这条线。
            // 分母随年份增长，跨过 2009 年即 100%。
            Progress: (trips, reviews, today, context) => P(
                today.Year - EarliestDepartureYear(trips),
                Math.Max(1, today.Year - 2009)),
            MaxProgress: (trips, oneStoneConditions) => M(2009 - EarliestDepartureYear(trips), 9),
            Tier: new(
                trips => Math.Max(0, 2009 - EarliestDepartureYear(trips)),
                d => 5 * d - 20, AdditionalCount: true),
            ChangeNote: new("录入 2000 年及以前的行程", "年份越早，经验越高（指数递增）"),
            Trigger: i => First(i.Trips, trip => Departure(trip) < new DateTime(2010, 1, 1))),
        new("sevenExperienceTiers", Milestones, "filter_drama_outlined", "不霁何虹",
            "所有 7 种初始经验值的成就都至少取得一项", 30,
            Note: "10, 15, 20, 25, 30, 40, 50；包括 50 点经验的隐藏成就",
            NarrativeNote: "漂亮！"),
        new("strategist", Touring, "psychology_outlined", "文韬武略", "分别到访定西北站和镇江南站", 15,
            MaxExperience: 30,
            NarrativeNote: "以前有直达车的现在也查无此车了",
            Progress: (trips, reviews, today, context) => P(
                VisitedStationCount(trips, ["定西北", "镇江南"]), 2),
            MaxProgress: (trips, oneStoneConditions) => M(
                StationPairPerDayCount(trips, "定西北", "镇江南", 30), 9),
            Requirements: trips => StationRequirements(trips, ["定西北", "镇江南"]),
            Tier: new(
                trips => StationPairPerDayCount(trips, "定西北", "镇江南", 30),
                d => 1.5 * (d + 2), AdditionalCount: true),
            ChangeNote: new("两次到访间隔不超过 1 天", "间隔越短，经验越高（线性递增）"),
            Trigger: i => FirstStationPairCompletion(i.Trips, "定西北", "镇江南")),
        new("eveOfTheStorm", FunJourneys, "thunderstorm_outlined", "风雨前夜",
            "在 2019-12-01 至 2020-01-23 期间到访武汉站、汉口站或武昌站", 25,
            NarrativeNote: "起初，谁也不知这场风暴最后能席卷全球",
            Trigger: i => FirstStationVisitDuring(i.Trips, ["武汉", "汉口", "武昌"],
                new DateTime(2019, 12, 1), new DateTime(2020, 1, 24))),
        new("complexPath", FunJourneys, "fork_left_outlined", "复杂路径",
            "单程行经至少 4 个彼此相邻的换线站且分别跨线一次", 15,
            MaxExperience: 40,
            NarrativeNote: "打通票一打一个不吱声",
            Progress: (trips, reviews, today, context) => P(MaxComplexPathChangeCount(trips), 4),
            MaxProgress: (trips, oneStoneConditions) => M(MaxComplexPathChangeCount(trips), 7),
            Tier: new(
                trips => Math.Max(0, MaxComplexPathChangeCount(trips) - 4),
                d => Math.Exp(0.4 * (d + 4)) + 1, AdditionalCount: true),
            ChangeNote: new("单程连续 7 次换线", "换线次数越多，经验越高（指数递增）"),
            Trigger: i => First(i.Trips, UnlocksComplexPath)),
        new("repeatTrainTen", FunJourneys, "restart_alt_outlined", "驾轻就熟", "乘坐相同车次至少 10 次", 20,
            MaxExperience: 50,
            Note: "区间不限",
            NarrativeNote: "乘务员：How old are you?",
            Progress: (trips, reviews, today, context) => P(MaxRepeatedTrainCount(trips), 10),
            MaxProgress: (trips, oneStoneConditions) => M(MaxRepeatedTrainCount(trips), 30),
            Tier: new(
                trips => Percent(MaxRepeatedTrainCount(trips) - 10, 10),
                p => 0.2 * p - 10),
            ChangeNote: new("同一车次累计乘坐 30 次", "次数越多，经验越高（线性递增）"),
            Highlights: trips => RepeatedTrainHighlights(trips),
            Trigger: i => FirstRepeatedTrainCompletion(i.Trips, 10)),
        new("tenNumericTrains", RailwayCatalog, "hiking", "慢慢旅途", "累计乘坐至少 10 次普客或路用列车", 20,
            MaxExperience: 50,
            Note: "车次 V7001-V7998（原车次 6001-8998）、57XXX、40XXX",
            NarrativeNote: "时间充足的话，何必还要过分追求速度",
            Progress: (trips, reviews, today, context) => P(SlowPassengerCount(trips), 10),
            MaxProgress: (trips, oneStoneConditions) => M(SlowPassengerCount(trips), 30),
            Tier: new(
                trips => Percent(SlowPassengerCount(trips) - 10, 10),
                p => 0.15 * p),
            ChangeNote: new("累计乘坐 30 次普客或路用列车", "累计次数越多，经验越高（线性递增）"),
            Trigger: i => FirstCountCompletion(i.Trips, 10, IsSlowPassengerTrain)),
        new("overnightSleeper", FunJourneys, "bedtime_outlined", "夕发朝至",
            "乘坐 18:00 至 00:00 发车且 05:00 至 11:00 到达的卧铺列车", 10,
            NarrativeNote: "省了一夜酒店房钱",
            Trigger: i => First(i.Trips, UnlocksOvernightSleeper)),
        new("tripleTransfer", ExtremeChallenges, "multiple_stop_outlined", "辗转挪移", "单日内连续换乘至少 2 次，每次换乘间隔不超过 3 小时", 10,
            MaxExperience: 50,
            Note: "在满足「两面一体」成就的国铁车站与城际车站之间中转也算一次",
            NarrativeNote: "专业提示：有时中转反而比直达更实惠",
            Progress: (trips, reviews, today, context) => P(MaxTransferCount(trips), 2),
            MaxProgress: (trips, oneStoneConditions) => M(MaxTransferCount(trips), 7),
            Tier: new(
                trips => Math.Max(0, MaxTransferCount(trips) - 2),
                d => Math.Exp(0.5 * (d + 3)), AdditionalCount: true),
            ChangeNote: new("连续换乘 7 次", "换乘次数越多，经验越高（指数递增）"),
            Highlights: trips => TransferChainHighlights(trips),
            Trigger: i => FirstTransferChainCompletion(i.Trips, 2)),
        new("fourFamousNorths", Touring, "navigation_outlined", "四大名北", "到访阳泉北站、盘锦北站、孝感北站或邵阳北站", 15,
            MaxExperience: 30,
            NarrativeNote: "一个比一个名不符实",
            Progress: (trips, reviews, today, context) => P(
                VisitedStationCount(trips, FourFamousNorthStations),
                1),
            MaxProgress: (trips, oneStoneConditions) => M(
                VisitedStationCount(trips, FourFamousNorthStations), FourFamousNorthStations.Count),
            Requirements: trips => StationRequirements(trips, FourFamousNorthStations),
            Tier: new(
                trips => Percent(VisitedStationCount(trips, FourFamousNorthStations), FourFamousNorthStations.Count),
                p => 0.15 * p),
            ChangeNote: new($"{FourFamousNorthStations.Count} 座车站全部到访", "到访站数越多，经验越高（线性递增）"),
            Trigger: i => FirstStationVisit(i.Trips, ["阳泉北", "盘锦北", "孝感北", "邵阳北"])),
        new("scenicStations", Touring, "attractions", "周游胜境",
            "累计到访至少 5 座不同的以 5A 级景区命名的国铁车站", 15,
            MaxExperience: 50,
            Note: "不含与所在县级或以上行政区同名的景区；同一景区有多座以该景区命名的车站时，取距离最近的一座",
            NarrativeNote: "匿名用户 标记了一处地点",
            Progress: (trips, reviews, today, context) => P(
                VisitedStationCount(trips, ScenicStations), 5),
            MaxProgress: (trips, oneStoneConditions) => M(
                VisitedStationCount(trips, ScenicStations), ScenicStations.Count),
            Requirements: trips => StationRequirements(trips, ScenicStations),
            Tier: new(
                trips => Percent(VisitedStationCount(trips, ScenicStations), ScenicStations.Count),
                p => 0.4 * p - 5),
            ChangeNote: new($"{ScenicStations.Count} 座景区车站全部到访",
                "到访的景区车站越多，经验越高（线性递增）"),
            Trigger: i => FirstStationThresholdCompletion(i.Trips, ScenicStations, 5)),
        new("youthPriceless", ExtremeChallenges, "airline_seat_recline_normal", "欲试天高",
            "从北京、上海或广州出发，乘坐全程硬座列车到达拉萨站", 40,
            NarrativeNote: "The sky is the limit.",
            Trigger: i => First(i.Trips, trip => NormalizedStation(trip.ToStation) == "拉萨" &&
                NormalizedSeatType(trip.SeatType) == "硬座" &&
                (NormalizedStation(trip.FromStation) .Contains("北京") || NormalizedStation(trip.FromStation) .Contains("上海") || NormalizedStation(trip.FromStation) .Contains("广州")))),
        new("zeroDisplacement", FunJourneys, "loop", "周而复始", "乘坐始发站与终到站相同的环线列车全程", 20,
            NarrativeNote: "再来一圈？",
            Trigger: i => First(i.Trips, trip => NormalizedStation(trip.FromStation) == NormalizedStation(trip.ToStation))),
        new("dreamPath", RailwayCatalog, "auto_awesome_outlined", "逐梦之路",
            "乘坐一次编入普通列车的 25DT 型列车", 20,
            Note: "机车不能是早期动车组所使用的型号",
            NarrativeNote: "即便是退下来的也很珍贵",
            Trigger: i => First(i.Trips, UnlocksDreamPath)),
        new("commuterSpecial", FunJourneys, "work_outline", "牛马专列", "乘坐北京与上海之间经由京沪高铁的一等座、优选一等座、特等座或商务座", 20,
            NarrativeNote: "也许这些牛马当中也有轨记用户",
            Trigger: i => First(i.Trips, UnlocksCommuterSpecial)),
        new("grandSlam", RailwayCatalog, "hub_outlined", "十人十色", "分别乘坐全部铁路局担当的列车", 30,
            NarrativeNote: "哪个路局又是你的心头好",
            Progress: (trips, reviews, today, context) => P(RailwayBureauCount(trips), RailwayBureaus.Count),
            Requirements: trips => CollectionRequirements(
                trips,
                RailwayBureaus.Keys.Select(bureau => (Key: bureau, Label: bureau)),
                trip =>
                {
                    var company = trip.CompanyName?.Trim() ?? string.Empty;
                    var bureau = RailwayBureaus.FirstOrDefault(entry => entry.Value.Contains(company)).Key;
                    return bureau is null ? [] : [bureau];
                }),
            Trigger: i => FirstRailwayBureauCompletion(i.Trips)),
        new("storedUpReward", FunJourneys, "redeem_outlined", "厚积薄发", "使用积分兑换里程超过 50 公里的商务座或特等座车票", 20,
            MaxExperience: 50,
            NarrativeNote: "这要花不少积分，先生",
            Progress: (trips, reviews, today, context) => P(MaxStoredUpRewardMileage(trips), 50),
            MaxProgress: (trips, oneStoneConditions) => M(MaxStoredUpRewardMileage(trips), 300),
            Tier: new(
                trips => StoredUpRewardProgress(trips),
                d => 6 * d, AdditionalCount: true),
            ChangeNote: new("兑换里程达到 300 公里", "超出 50 公里的里程越多，经验越高（线性递增）"),
            Trigger: i => First(i.Trips, UnlocksStoredUpReward)),
        new("drippingStone", FunJourneys, "opacity_outlined", "滴水穿石",
            "在任意 30 天内使用积分兑换至少 10 次里程超过 50 公里的车票", 25,
            NarrativeNote: "像极了在B站一直白嫖攒硬币的人",
            Progress: (trips, reviews, today, context) => P(MaxThirtyDayRedemptionCount(trips), 10),
            Trigger: i => FirstThirtyDayRedemptionCompletion(i.Trips, 10)),
        new("soundSleep", FunJourneys, "hotel_outlined", "酣然入梦", "乘坐全程高级软卧或高级动卧列车的下铺", 25,
            NarrativeNote: "和酒店房间之间就差一间淋浴室",
            Trigger: i => First(i.Trips, UnlocksSoundSleep)),
        new("shortLuxurySleeper", FunJourneys, "single_bed_outlined", "昼寝乍兴",
            "乘坐单程不超过 400 公里的高级软卧或高级动卧", 30,
            MaxExperience: 50,
            NarrativeNote: "年轻真好，倒头就睡",
            Tier: new(
                trips => Percent(400 - MinTripMileage(trips, trip => trip.MileageKm is > 0 and <= 400 &&
                    NormalizedSeatType(trip.SeatType) is "高级软卧" or "高级动卧", 400), 400),
                p => 0.8 * Math.Exp(0.04 * p) + 1),
            ChangeNote: new("里程不超过 80 公里", "里程越短，经验越高（指数递增）"),
            Trigger: i => First(i.Trips, trip => trip.MileageKm is > 0 and <= 400 &&
                NormalizedSeatType(trip.SeatType) is "高级软卧" or "高级动卧")),
        new("soloCompartment", FunJourneys, "chair_alt_outlined", "目中无人",
            "乘坐一人软包的卧铺", 30,
            NarrativeNote: "真正的顶级享受",
            Trigger: i => First(i.Trips, trip => NormalizedSeatType(trip.SeatType) == "一人软包")),
        new("spontaneousTrip", RailwayCatalog, "tour_outlined", "说走就走", "乘坐一次 Y 字头旅游列车", 10,
            NarrativeNote: "内饰是不是和传统的列车很不一样呢",
            Trigger: i => First(i.Trips, trip => Regex.IsMatch(trip.TrainNumber.Trim(), @"^Y\s*\d", RegexOptions.IgnoreCase))),
        new("localRailways", RailwayCatalog, "spa_outlined", "百花齐放",
            "至少乘坐内地 3 家现存地方铁路公司独立担当的客运列车", 15,
            MaxExperience: 40,
            Note: string.Join("、", LocalRailwayCompanies.Select(company => company.Label)),
            NarrativeNote: "当然还有很多已经消失在历史的长河中了",
            Progress: (trips, reviews, today, context) => P(LocalRailwayCompanyCount(trips), 3),
            MaxProgress: (trips, oneStoneConditions) => M(LocalRailwayCompanyCount(trips), LocalRailwayCompanies.Count),
            Requirements: trips => CollectionRequirements(
                trips,
                LocalRailwayCompanies.Select(company => (Key: company.Key, Label: company.Label)),
                trip => LocalRailwayCompaniesForTrip(trip)),
            Tier: new(
                trips => Percent(LocalRailwayCompanyCount(trips), LocalRailwayCompanies.Count),
                p => 0.4 * p - 15),
            ChangeNote: new($"{LocalRailwayCompanies.Count} 家地方铁路公司全部乘坐", "乘坐的公司越多，经验越高（线性递增）"),
            Trigger: i => FirstLocalRailwayCompletion(i.Trips, 3)),
        new("redFootprints", Touring, "directions_walk_outlined", "红色足迹", "乘坐韶山南站至延安站或瑞金站至延安站的全程列车", 20,
            Note: "必须以延安为终点站",
            NarrativeNote: "重走一次先辈们的来时路吧",
            Requirements: trips => RedFootprintsRequirements(trips),
            Trigger: i => First(i.Trips, trip =>
                NormalizedStation(trip.ToStation) == "延安" &&
                NormalizedStation(trip.FromStation) is "韶山南" or "瑞金")),
        new("icyWorld", Touring, "ac_unit_outlined", "冰天雪地", "在 12 月、1 月或 2 月到访根河站", 30,
            NarrativeNote: "不做好保暖就只会被冻成英吉利牛肉了",
            Trigger: i => First(i.Trips, UnlocksIcyWorld)),
        new("unnecessaryExtra", FunJourneys, "call_split_outlined", "多此一举", "至少分 3 张车票接续乘坐同一列车", 25,
            MaxExperience: 50,
            NarrativeNote: "才不是因为没买到全程票呢",
            Progress: (trips, reviews, today, context) => P(MaxSameTrainTicketChain(trips), 3),
            MaxProgress: (trips, oneStoneConditions) => M(MaxSameTrainTicketChain(trips), 7),
            Tier: new(
                trips => Math.Max(0, MaxSameTrainTicketChain(trips) - 3),
                d => Math.Exp(0.4 * (d + 4)) + 1,
                AdditionalCount: true),
            ChangeNote: new("分 7 张车票接续乘坐同一列车", "票数越多，经验越高（指数递增）"),
            Trigger: i => FirstThreeTicketSameTrainCompletion(i.Trips)),
        new("blessChina", FunJourneys, "flag_outlined", "祝福祖国", "在 10 月 1 日乘坐列车", 10,
            NarrativeNote: "以前报销凭证上会写些特别的贺词",
            Trigger: i => First(i.Trips, trip => Departure(trip).Month == 10 && Departure(trip).Day == 1)),
        new("newYearsEve", FunJourneys, "celebration_outlined", "新年快乐", "在列车上跨年", 10,
            NarrativeNote: "这车去年就发车了，现在才到",
            Trigger: i => First(i.Trips, UnlocksNewYearsEve)),
        new("specialGift", FunJourneys, "card_giftcard_outlined", "特别贺礼",
            "在 1 月 1 日乘坐车次数字部分为该年年份的列车", 25,
            Note: "中途切换车次也可以",
            NarrativeNote: "即使不打报销凭证也很有纪念意义了",
            Trigger: i => First(i.Trips, UnlocksSpecialGift)),
        new("redSunRising", FunJourneys, "light_mode_outlined", "红日初升",
            "在 12 月 26 日乘坐车次数字部分为 1893 的列车", 15,
            Note: "中途切换车次也可以",
            NarrativeNote: "中国人特有的圣诞节",
            Trigger: i => First(i.Trips, UnlocksRedSunRising)),
        new("monotonousTrainNumber", FunJourneys, "repeat_outlined", "千篇一律", "乘坐车次数字部分为 3 或 4 个相同数字的列车", 25,
            Note: "中途切换车次也可以",
            NarrativeNote: "但是朗朗上口",
            Trigger: i => First(i.Trips, UnlocksMonotonousTrainNumber)),
        new("exactMileage", FunJourneys, "square_foot", "严丝合缝",
            "乘坐车次数字部分恰好等于所乘区间里程的列车", 15,
            MaxExperience: 30,
            Note: "中途切换车次也可以",
            NarrativeNote: "难道这也是刻意的设计吗",
            Progress: (trips, reviews, today, context) => P(HasExactMileageTrain(trips) ? 1 : 0, 1),
            MaxProgress: (trips, oneStoneConditions) => M(ExactMileageFullRouteBonus(trips) / 15, 1),
            Requirements: trips => ExactMileageRequirements(trips),
            Bonus: ExactMileageFullRouteBonus,
            ChangeNote: new("所乘区间恰为该车次的全程", "阶梯式：普通 15 点，全程 30 点"),
            Trigger: i => First(i.Trips, IsExactMileageTrain)),
        new("diningCarSubstitute", FunJourneys, "lunch_dining_outlined", "食为大事",
            "乘坐代座的餐车车厢", 20,
            Note: "车型含 CA，或为 CRH1B、CRH2B、CRH380AL、CRH380BL、CRH380CL 的 9 号车厢",
            NarrativeNote: "你走了我们吃什么",
            Trigger: i => First(i.Trips, IsDiningCarSeat)),
        new("snowWelcomesSpring", RailwayCatalog, "downhill_skiing_outlined", "瑞雪迎春",
            "乘坐一次北京冬奥会限定车型 CR400BF-C-5162", 25,
            NarrativeNote: "仅此一处的多功能座",
            Trigger: i => FirstRollingStockMatch(i.Trips, [new("CR400BF-C", "5162")])),
        new("moistensJiangnan", RailwayCatalog, "water_drop_outlined", "润泽江南", "乘坐一次杭州亚运会限定车型 CR400BF-Z-0524", 25,
            NarrativeNote: "天王老子来了这也是紫茄子",
            Trigger: i => FirstRollingStockMatch(i.Trips, [new("CR400BF-Z", "0524")])),
        new("lkjEquippedEmu", RailwayCatalog, "security_outlined", "宫车之过",
            "累计乘坐至少 3 列加装 LKJ 装置的高速动车组", 25,
            MaxExperience: 40,
            NarrativeNote: "开门，社区送温暖",
            Progress: (trips, reviews, today, context) => P(
                CollectedCount(trips, trip => RollingStockMatches(trip.RollingStock, LkjEquippedEmuModels)),
                3),
            MaxProgress: (trips, oneStoneConditions) => M(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, LkjEquippedEmuModels)), LkjEquippedEmuModels.Count),
            Requirements: trips => RollingStockRequirements(trips, LkjEquippedEmuModels),
            Tier: new(
                trips => Percent(CollectedCount(trips, trip =>
                    RollingStockMatches(trip.RollingStock, LkjEquippedEmuModels)),
                    LkjEquippedEmuModels.Count),
                p => 0.15 * p),
            ChangeNote: new($"{LkjEquippedEmuModels.Count} 组 LKJ 动车组全部乘坐", "乘坐的组数越多，经验越高（线性递增）"),
            Trigger: i => FirstPartialRollingStockCompletion(i.Trips, LkjEquippedEmuModels, 3)),
        new("facingTheWorld", RailwayCatalog, "public_outlined", "面向世界", "乘坐一种 CR400 系列可变轨距动车组", 20,
            MaxExperience: 30,
            NarrativeNote: "跨国高铁项目何时再次重启",
            Progress: (trips, reviews, today, context) => P(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, VariableGaugeModels)), 1),
            MaxProgress: (trips, oneStoneConditions) => M(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, VariableGaugeModels)), VariableGaugeModels.Count),
            Requirements: trips => RollingStockRequirements(trips, VariableGaugeModels),
            Tier: new(
                trips => Percent(CollectedCount(trips, trip =>
                    RollingStockMatches(trip.RollingStock, VariableGaugeModels)),
                    VariableGaugeModels.Count),
                p => 0.1 * p),
            ChangeNote: new($"{VariableGaugeModels.Count} 种可变轨距动车组全部乘坐", "乘坐的型号数越多，经验越高（线性递增）"),
            Trigger: i => FirstRollingStockMatch(i.Trips, VariableGaugeModels)),
        new("revivalPrototype", RailwayCatalog, "science_outlined", "复兴之路", "乘坐一种 CR400 或 CR300 原样车", 20,
            MaxExperience: 50,
            NarrativeNote: "动车组自主创新之路，就此迈出第一步",
            Progress: (trips, reviews, today, context) => P(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, PrototypeModels)), 1),
            MaxProgress: (trips, oneStoneConditions) => M(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, PrototypeModels)), PrototypeModels.Count),
            Requirements: trips => RollingStockRequirements(trips, PrototypeModels),
            Tier: new(
                trips => Percent(CollectedCount(trips, trip =>
                    RollingStockMatches(trip.RollingStock, PrototypeModels)),
                    PrototypeModels.Count),
                p => 0.3 * p),
            ChangeNote: new($"{PrototypeModels.Count} 组原样车全部乘坐", "乘坐的组数越多，经验越高（线性递增）"),
            Trigger: i => FirstRollingStockMatch(i.Trips, PrototypeModels)),
        new("vibrantJourney", RailwayCatalog, "train_outlined", "动感之旅", "乘坐一次港铁动感号列车", 20,
            NarrativeNote: "Caring for life's money",
            Trigger: i => FirstRollingStockMatch(i.Trips, VibrantExpressModels)),
        new("dreamExpress", RailwayCatalog, "night_shelter_outlined", "梦之特快",
            "分别乘坐全部种类的动力分散式动卧列车", 20,
            NarrativeNote: "现在已经很晚啦，做个好梦，晚安~",
            Progress: (trips, reviews, today, context) => P(
                CollectedCount(trips, trip => RollingStockMatches(trip.RollingStock, DistributedSleeperEmuModels)),
                DistributedSleeperEmuModels.Count),
            Requirements: trips => RollingStockRequirements(
                trips,
                DistributedSleeperEmuModels.OrderBy(model => model, StringComparer.Ordinal)
                    .Select(model => new RollingStockTarget(model))),
            Trigger: i => FirstCollectionCompletion(i.Trips, DistributedSleeperEmuModels,
                trip => RollingStockMatches(trip.RollingStock, DistributedSleeperEmuModels))),
        new("multipleChoices", FunJourneys, "list_alt_outlined", "多重选择", "在同一乘车区间累计乘坐 10 个不同车次", 20,
            MaxExperience: 40,
            NarrativeNote: "车次多就是可以为所欲为的",
            Progress: (trips, reviews, today, context) => P(MaxDistinctTrainCountForRoute(trips), 10),
            MaxProgress: (trips, oneStoneConditions) => M(MaxDistinctTrainCountForRoute(trips), 30),
            Tier: new(
                trips => Percent(MaxDistinctTrainCountForRoute(trips) - 10, 10),
                p => 0.15 * p - 10),
            ChangeNote: new("同一区间乘坐 30 个不同车次", "车次数越多，经验越高（线性递增）"),
            Trigger: i => FirstDistinctTrainCountForRoute(i.Trips, 10)),
        new("publicDisplayOfAffection", FunJourneys, "favorite_outline", "成双成对",
            "在 5 月 20 日、2 月 14 日或七夕乘坐重联动车组列车", 15,
            NarrativeNote: "你是不是也和你的那个TA一起出行呢",
            Trigger: i => First(i.Trips, trip => IsRomanticDate(Departure(trip)) &&
                HasCoupledEmu(trip.RollingStock))),
        new("farsighted", FunJourneys, "view_day_outlined", "高瞻远瞩",
            "乘坐双层列车的上层席位", 25,
            Note: "包含 SRW25 型双层列车一人软包席位",
            NarrativeNote: "再也不怕隔壁列车挡视线了",
            Trigger: i => First(i.Trips, UnlocksFarsighted)),
        new("extraCarriage", FunJourneys, "rv_hookup", "未雨绸缪", "乘坐一次加车车厢", 15,
            NarrativeNote: "看准站务指示，加车可以加在任何位置",
            Trigger: i => First(i.Trips, trip => HasExtraCarriage(trip.SeatNumber))),
        new("substituteSeats", FunJourneys, "event_seat_outlined", "物尽其用", "至少乘坐 3 次代用席位", 15,
            MaxExperience: 40,
            NarrativeNote: "你当然可以躺下……只要旁边人不介意",
            Progress: (trips, reviews, today, context) => P(trips.Count(trip => IsSubstituteSeat(trip.SeatType)), 3),
            MaxProgress: (trips, oneStoneConditions) => M(SubstituteSeatCount(trips), 9),
            Tier: new(
                trips => Percent(SubstituteSeatCount(trips) - 3, 3),
                p => 0.15 * p),
            ChangeNote: new("累计 9 次代用席位", "次数越多，经验越高（线性递增）"),
            Trigger: i => FirstCountCompletion(i.Trips, 3, trip => IsSubstituteSeat(trip.SeatType))),
        new("oneYuanJourney", FunJourneys, "currency_yen", "一元旅程", "单程票价为 1 元", 20,
            NarrativeNote: "1995年以后就几乎无法通过全价票取得这一成就了",
            Trigger: i => First(i.Trips, trip => trip.Price == 1)),
        new("cardinalStations", Touring, "assistant_navigation", "东西南北", "到访过一个城市的东西南北中 5 个车站", 25,
            NarrativeNote: "这样的城市一只手也能数得过来",
            Progress: (trips, reviews, today, context) => P(MaxCardinalStationCount(trips), 5),
            Trigger: i => FirstCardinalStationCompletion(i.Trips)),
        new("ancientLetters", RailwayCatalog, "abc_outlined", "远古字母",
            "在 2004 至 2009 年之间乘坐过以 A、N 或 L 开头的列车，或在 2000 年以前乘坐过 G 字头列车", 20,
            NarrativeNote: "坐过的人年纪都不小了",
            Requirements: trips => AncientLettersRequirements(trips),
            Trigger: i => First(i.Trips, trip =>
            {
                var year = Departure(trip).Year;
                var train = trip.TrainNumber.Trim();
                return (year is >= 2004 and <= 2009 &&
                        Regex.IsMatch(train, @"^[ANL]\s*\d", RegexOptions.IgnoreCase)) ||
                    (year < 2000 && Regex.IsMatch(train, @"^G", RegexOptions.IgnoreCase));
            })),
        new("passengerDepotBrands", RailwayCatalog, "local_offer", "薪火相传",
            "分别乘坐至少 10 个国铁客运段的任意品牌车次（不含国际列车）", 20,
            MaxExperience: 50,
            Note: "字头不限，数字部分应与担当客运段相对应",
            NarrativeNote: "旧时的红旗列车又回来了",
            Progress: (trips, reviews, today, context) => P(PassengerDepotCount(trips), 10),
            MaxProgress: (trips, oneStoneConditions) => M(
                PassengerDepotCount(trips), PassengerDepotBrands.Count),
            Requirements: trips => CollectionRequirements(
                trips,
                PassengerDepotBrands.Select(entry => (Key: entry.Depot, Label: entry.Depot)),
                trip => PassengerDepotsForTrip(trip)),
            Tier: new(
                trips => Percent(PassengerDepotCount(trips), PassengerDepotBrands.Count),
                p => 0.45 * p - 15),
            ChangeNote: new($"{PassengerDepotBrands.Count} 个客运段的品牌车次全部乘坐",
                "乘坐的客运段越多，经验越高（线性递增）"),
            Trigger: i => FirstPassengerDepotCompletion(i.Trips, 10)),
        new("miniTurnaround", ExtremeChallenges, "timer_outlined", "迷你运转", "单次旅程时间在 10 分钟以内", 10,
            MaxExperience: 50,
            NarrativeNote: "座位还没坐热就到了？！",
            Tier: new(
                trips => Percent(10 - ShortestTripMinutes(trips), 10),
                p => Math.Exp(0.05 * p) + 3),
            ChangeNote: new("单程时间不超过 2 分钟", "单程时间越短，经验越高（指数递增）"),
            Trigger: i => First(i.Trips, trip => trip.ArrivalTime is not null && trip.ArrivalTime >= Departure(trip) &&
                trip.ArrivalTime - Departure(trip) <= TimeSpan.FromMinutes(10))),
        new("verticalSleeper", RailwayCatalog, "king_bed_outlined", "私人小窝", "乘坐一次 CRH2E 纵向动卧列车", 20,
            NarrativeNote: "要是床帘遮光就更好了",
            Requirements: trips => RollingStockRequirements(trips,
                [new("CRH2E", "2463"), new("CRH2E", "2464"), new("CRH2E", "2465")]),
            Trigger: i => First(i.Trips, UnlocksVerticalSleeper)),
        new("allTrainCategories", RailwayCatalog, "sort_by_alpha_outlined", "车次大全",
            "分别乘坐全部常见车次字母的列车", 30,
            NarrativeNote: "实际上只有四个字母完全没有在车次里用过",
            Note: "G、T、K、D、C、S 字头仅统计 2026-12-28 起；在 2026-11-25 之前乘坐的 T、K 字头和四位数纯数字分别记为 N、V 字头；Z、Y 字头统计全部行程",
            Progress: (trips, reviews, today, context) => P(
                TrainLetterCategoryCount(trips), TrainLetterCategories.Count),
            MaxProgress: (trips, oneStoneConditions) => M(
                TrainLetterCategoryCount(trips), TrainLetterCategories.Count),
            Requirements: trips => CollectionRequirements(
                trips,
                TrainLetterCategoryEntries,
                trip => TrainLetterCategory(trip.TrainNumber, Departure(trip)) is { } category
                    ? [category]
                    : []),
            Trigger: i => FirstCollectionCompletion(
                i.Trips,
                TrainLetterCategories,
                trip =>
                {
                    var category = TrainLetterCategory(trip.TrainNumber, Departure(trip));
                    return category is null ? [] : [category];
                })),
        new("imposingPresence", RailwayCatalog, "filter_8_outlined", "八面威风",
            "分别乘坐同一车站出发或到达的 G、T、K、D、C、S、Z、N、V 字头列车", 25,
            Note: "G、T、K、D、C、S 字头仅统计 2026-12-28 起；N、V 字头仅统计 2026-11-25 起；Z 字头统计全部行程；C、S 字头满足其一即可",
            NarrativeNote: "车站显示屏看起来可要热闹极了",
            Progress: (trips, reviews, today, context) => P(MaxStationTrainLetterCount(trips), EightDirectionsTrainLetters.Count),
            Requirements: trips => EightDirectionsRequirements(trips),
            Trigger: i => FirstEightDirectionsCompletion(i.Trips)),
        // 旧日印象是「车次大全」改版前的纪念成就：
        // 只统计 2026-11-26 以前的行程，0 经验，未取得时整张卡片不下发。
        new("oldImpression", RailwayCatalog, "history", "旧日印象",
            "在 2026-11-26 以前取得过「车次大全」成就", 0,
            NarrativeNote: "以此为从前的车次字母留个纪念吧",
            Hidden: true,
            HideWhenLocked: true,
            ExcludeFromUnknownTerritory: true,
            Progress: (trips, reviews, today, context) => P(
                OldImpressionTrainLetterCount(trips), CommonTrainCategories.Count),
            MaxProgress: (trips, oneStoneConditions) => M(
                OldImpressionTrainLetterCount(trips), CommonTrainCategories.Count),
            Requirements: trips => CollectionRequirements(
                OldImpressionTrips(trips),
                CommonTrainCategoryEntries,
                trip => CommonTrainCategory(trip.TrainNumber) is { } category
                    ? [category]
                    : []),
            Trigger: i => FirstCollectionCompletion(
                OldImpressionTrips(i.Trips),
                CommonTrainCategories,
                trip =>
                {
                    var category = CommonTrainCategory(trip.TrainNumber);
                    return category is null ? [] : [category];
                })),
        new("unpredictableWorld", RailwayCatalog, "heart_broken_outlined", "世事难料", "乘坐过任意因意外事故提前退出客运的动车组", 25,
            NarrativeNote: "那日一别，即是永别QAQ",
            Progress: (trips, reviews, today, context) => P(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, RetiredEmus)), 1),
            Requirements: trips => RollingStockRequirements(trips, RetiredEmus),
            Trigger: i => FirstRollingStockMatch(i.Trips, RetiredEmus)),
        new("fireIncident", RailwayCatalog, "whatshot", "熊熊烈火", "乘坐过任意发生过起火事故的动车组", 25,
            NarrativeNote: "顷刻——炼化！",
            Requirements: trips => RollingStockRequirements(trips, FireIncidentEmus),
            Trigger: i => FirstRollingStockMatch(i.Trips, FireIncidentEmus)),
        new("railwayTrailblazer", RailwayCatalog, "emoji_objects_outlined", "开路先锋",
            "乘坐一种早期动车组列车（不含退役后编入普通列车的 25DT）", 25,
            MaxExperience: 50,
            NarrativeNote: "对前辈们艰辛的探索致以崇高的敬意",
            Progress: (trips, reviews, today, context) => P(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, EarlyEmuModels)), 1),
            MaxProgress: (trips, oneStoneConditions) => M(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, EarlyEmuModels)), EarlyEmuModels.Count),
            Requirements: trips => RollingStockRequirements(trips, EarlyEmuModels),
            Tier: new(
                trips => Percent(CollectedCount(trips, trip =>
                    RollingStockMatches(trip.RollingStock, EarlyEmuModels)),
                    EarlyEmuModels.Count),
                p => 0.4 * p),
            ChangeNote: new($"{EarlyEmuModels.Count} 种早期动车组全部乘坐", "乘坐的型号数越多，经验越高（线性递增）"),
            Trigger: i => FirstRollingStockMatch(i.Trips, EarlyEmuModels)),
        new("modestAppetite", ExtremeChallenges, "near_me_outlined", "腹犹果然", "完成单程不超过 20 公里的行程", 10,
            MaxExperience: 50,
            NarrativeNote: "适莽苍者，古时且能三餐而反，遑论今朝？",
            Tier: new(
                trips => Percent(20 - MinTripMileage(trips, trip => trip.MileageKm is > 0 and <= 20, 20), 20),
                p => Math.Exp(0.05 * p) + 3),
            ChangeNote: new("单程里程不超过 4 公里", "里程越短，经验越高（指数递增）"),
            Trigger: i => First(i.Trips, trip => trip.MileageKm is > 0 and <= 20)),
        new("whatAgeIsThis", RailwayCatalog, "history_outlined", "今乃何世", "乘坐一种 2000 年之前停产的客车", 20,
            MaxExperience: 50,
            NarrativeNote: "以后或许只能在博物馆里见到了",
            Progress: (trips, reviews, today, context) => P(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, EarlyPassengerCoachModels)), 1),
            MaxProgress: (trips, oneStoneConditions) => M(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, EarlyPassengerCoachModels)), EarlyPassengerCoachModels.Count),
            Requirements: trips => RollingStockRequirements(trips, EarlyPassengerCoachModels),
            Tier: new(
                trips => Percent(CollectedCount(trips, trip =>
                    RollingStockMatches(trip.RollingStock, EarlyPassengerCoachModels)),
                    EarlyPassengerCoachModels.Count),
                p => 0.5 * p),
            ChangeNote: new($"{EarlyPassengerCoachModels.Count} 种客车全部乘坐", "乘坐的型号数越多，经验越高（线性递增）"),
            Trigger: i => FirstRollingStockMatch(i.Trips, EarlyPassengerCoachModels)),
        new("centuryMeterGauge", Touring, "map_outlined", "碧色芳华", "乘坐经由昆河线的列车", 15,
            NarrativeNote: "全国最早的动车组也在这里",
            Trigger: i => First(i.Trips, trip => RouteNames(trip).Any(
                route => route.Contains("昆河线", StringComparison.Ordinal)))),
        new("dieselMetro", Touring, "directions_subway_outlined", "内燃地铁",
            "在 2022-11-01 之后乘坐经由西户线的列车", 15,
            NarrativeNote: "CR西安をご利用頂きましてありがとうございます",
            Trigger: i => First(i.Trips, trip =>
                Departure(trip) >= new DateTime(2022, 11, 1) &&
                RouteNames(trip).Any(route => route.Contains("西户线", StringComparison.Ordinal)))),
        new("vowAtQinling", FunJourneys, "favorite", "海誓山盟", "在 5 月 20 日、2 月 14 日或七夕到访海拔 1,314 米的秦岭站", 20,
            NarrativeNote: "山无陵，江水为竭，冬雷震震，夏雨雪，天地合，乃敢与君绝",
            Trigger: i => First(i.Trips, UnlocksVowAtQinling)),
        new("differentRoutesSameDestination", FunJourneys, "alt_route_outlined", "殊途同归",
            "在相同起终点（方向不限）之间，经由至少 3 种不同路线", 20,
            MaxExperience: 40,
            NarrativeNote: "铁路枢纽是方便走邪道的好地方",
            Progress: (trips, reviews, today, context) => P(MaxDifferentRoutesSameDestination(trips), 3),
            MaxProgress: (trips, oneStoneConditions) => M(MaxDifferentRoutesSameDestination(trips), 9),
            Tier: new(
                trips => Percent(MaxDifferentRoutesSameDestination(trips) - 3, 3),
                p => 0.15 * p - 10),
            ChangeNote: new("同起终点经由 9 条不同路线", "路线数越多，经验越高（线性递增）"),
            Highlights: trips => DifferentRoutesSameDestinationHighlights(trips),
            Trigger: i => FirstDifferentRoutesSameDestination(i.Trips)),
        new("fourOfAKind", FunJourneys, "numbers", "四重存在", "乘坐一次车组号为 4 位相同数字的动车组列车", 20,
            NarrativeNote: "如果在车上遇到了一只金发吸血鬼，请告诉我",
            Requirements: trips => RollingStockRequirements(trips, FourOfAKindTargets),
            Trigger: i => First(i.Trips, trip => HasQuadrupleSetNumber(trip.RollingStock))),
        new("allAlone", FunJourneys, "person_outline", "茕茕孑立", "乘坐一次 RZ25K 111111 车厢或 CR400AF-AS-1111 的 11 车厢", 30,
            MaxExperience: 50,
            Note: "以下附加条件每满足一项额外获得 10 点经验，总上限为 50 点：(1) 座位号为 11，不限后缀；(2) 乘车日期为 11 月 11 日",
            NarrativeNote: "你最好是刻意来完成这个成就的QAQ",
            Progress: (trips, reviews, today, context) => P(
                trips.Any(UnlocksAllAlone) ? 1 : 0, 1),
            MaxProgress: (trips, oneStoneConditions) => M(AllAloneBonus(trips), 20),
            Requirements: trips => AllAloneRequirements(trips),
            Bonus: AllAloneBonus,
            ChangeNote: new("解锁时座号为 11（不限后缀）且乘车日期为 11 月 11 日（两项各加 10 点）",
                "满足的附加条件越多，经验越高（线性递增，每项加 10 点）"),
            Trigger: i => First(i.Trips, UnlocksAllAlone)),
        new("dejaVu", FunJourneys, "replay_outlined", "似曾相识", "乘坐至少 2 次除日期和车号外均一致的行程", 30,
            Note: "不能是无座或不对号入座",
            NarrativeNote: "不知道有多少人忘了填座号",
            Trigger: i => FirstRepeatedTripCompletion(i.Trips, 2)),
        new("traverseOneRegion", Milestones, "linear_scale_outlined", "遍历一方", "经由区间去重后的累计里程达到 5,000 公里", 10,
            NarrativeNote: "继续下去，还有广大的区域等着你来探索",
            Progress: (trips, reviews, today, context) => P(UniqueRouteMileage(trips), 5000),
            Trigger: i => FirstUniqueRouteMileageCompletion(i.Trips, 5000)),
        new("halfTheRealm", Milestones, "pie_chart_outline", "半壁江山", "经由区间去重后的累计里程达到 80,000 公里", 30,
            NarrativeNote: "探索度50%是什么水平？只有自己才知道",
            Progress: (trips, reviews, today, context) => P(UniqueRouteMileage(trips), 80000),
            Trigger: i => FirstUniqueRouteMileageCompletion(i.Trips, 80000)),
        new("centuryDreamFulfilled", Milestones, "flag_circle_outlined", "世纪梦圆", "经由区间去重后的累计里程达到 160,000 公里", 50,
            NarrativeNote: "一百年前，孙中山曾梦想全国修建起16万千米的铁路网",
            Progress: (trips, reviews, today, context) => P(UniqueRouteMileage(trips), 160000),
            Trigger: i => FirstUniqueRouteMileageCompletion(i.Trips, 160000)),
        new("moonPhases", Milestones, "dark_mode_outlined", "晦朔弦望", "累计乘车时长超过 720 小时", 15,
            NarrativeNote: "时间真的过得好快",
            Progress: (trips, reviews, today, context) => P(TotalDurationHours(trips), 720),
            Trigger: i => FirstCumulativeDurationCompletion(i.Trips, 720)),
        new("seasonsChange", Milestones, "thermostat_outlined", "寒来暑往", "累计乘车时长超过 4,320 小时", 40,
            NarrativeNote: "还记得你第一次运转已经是多久之前的了吗",
            Progress: (trips, reviews, today, context) => P(TotalDurationHours(trips), 4320),
            Trigger: i => FirstCumulativeDurationCompletion(i.Trips, 4320)),
        new("spendsLikeWater", FunJourneys, "payments_outlined", "挥金如土", "单程票价超过 2,000 元", 40,
            NarrativeNote: "商务座，爽！高级软卧，爽！",
            Progress: (trips, reviews, today, context) => P(
                trips.Select(trip => trip.Price).DefaultIfEmpty(0).Max(), 2000),
            Trigger: i => First(i.Trips, trip => trip.Price > 2000)),
        new("preciousLand", FunJourneys, "paid_outlined", "寸土寸金",
            "完成每公里单价不少于 15 元的行程", 25,
            NarrativeNote: "Sorry，有钱真系大晒",
            Progress: (trips, reviews, today, context) => P(MaxUnitPrice(trips), 15),
            Trigger: i => First(i.Trips, trip => trip.MileageKm > 0 && trip.Price / trip.MileageKm >= 15)),
        new("wealthyTraveler", ExtremeChallenges, "savings_outlined", "腰缠万贯", "任意 30 天内的车票总支出超过 10,000 元", 40,
            NarrativeNote: "要是能报销倒还好说",
            Progress: (trips, reviews, today, context) => P(MaxThirtyDaySpending(trips), 10000),
            Trigger: i => FirstThirtyDaySpendingCompletion(i.Trips, 10000)),
        new("meritAndHonor", RailwayCatalog, "military_tech_outlined", "功成名就", "乘坐一种荣誉机车牵引的列车", 20,
            MaxExperience: 50,
            NarrativeNote: "真正坐一次挂牌车的体验是单纯拍车感受不到的",
            Progress: (trips, reviews, today, context) => P(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, HonorLocomotives)), 1),
            MaxProgress: (trips, oneStoneConditions) => M(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, HonorLocomotives)), HonorLocomotives.Count),
            Requirements: trips => RollingStockRequirements(trips, HonorLocomotives),
            Tier: new(
                trips => Percent(CollectedCount(trips, trip =>
                    RollingStockMatches(trip.RollingStock, HonorLocomotives)),
                    HonorLocomotives.Count),
                p => 0.3 * p),
            ChangeNote: new($"{HonorLocomotives.Count} 组荣誉机车全部乘坐", "乘坐的组数越多，经验越高（线性递增）"),
            Trigger: i => FirstRollingStockMatch(i.Trips, HonorLocomotives)),
        new("powerHouse", RailwayCatalog, "construction_outlined", "力拔山河", "乘坐一种大功率货运型电力机车牵引或担当补机的列车", 25,
            MaxExperience: 50,
            NarrativeNote: "这该死的推背感",
            Progress: (trips, reviews, today, context) => P(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, HighPowerFreightLocomotives)), 1),
            MaxProgress: (trips, oneStoneConditions) => M(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, HighPowerFreightLocomotives)), HighPowerFreightLocomotives.Count),
            Requirements: trips => RollingStockRequirements(trips, HighPowerFreightLocomotives),
            Tier: new(
                trips => Percent(CollectedCount(trips, trip =>
                    RollingStockMatches(trip.RollingStock, HighPowerFreightLocomotives)),
                    HighPowerFreightLocomotives.Count),
                p => 0.3 * p),
            ChangeNote: new($"{HighPowerFreightLocomotives.Count} 种大功率货运电力机车全部乘坐", "乘坐的型号数越多，经验越高（线性递增）"),
            Trigger: i => FirstRollingStockMatch(i.Trips, HighPowerFreightLocomotives)),
        new("firstTrip", Milestones, "trip_origin", "始于足下", "首次录入行程", 10,
            NarrativeNote: "就此开始你的第一次出行吧",
            Trigger: i => i.Trips.FirstOrDefault()),
        new("thousandTickets", Milestones, "confirmation_number_outlined", "千千晚星", "累计出发 1,000 次", 40,
            NarrativeNote: "来日纵使千千阙歌♪飘于远方我路上♪",
            Progress: (trips, reviews, today, context) => P(trips.Count, 1000),
            Trigger: i => i.Trips.Count >= 1000 ? i.Trips[999] : null),
        new("fiftyThousandSpending", Milestones, "account_balance_wallet_outlined", "千金散尽", "累计车票总支出超过 50,000 元", 30,
            NarrativeNote: "……还复来，但转化成积分了",
            Progress: (trips, reviews, today, context) => P(trips.Sum(trip => trip.Price), 50000),
            Trigger: i => FirstCumulativeSpendingCompletion(i.Trips, 50000)),
        new("reviewedTrainNumbers", Milestones, "rate_review_outlined", "激扬文字", "累计发布 50 次评论", 20,
            NarrativeNote: "你的点评就是为后人规划出行的参考",
            Progress: (trips, reviews, today, context) => P(reviews.Count, 50),
            TripIdTrigger: i => ReviewCompletionTripId(i.Reviews, 50)),
        new("reviewReplies500", Milestones, "forum_outlined", "交口称赞", "全部评论累计获得 500 次回复", 25,
            NarrativeNote: "先生所言极是",
            Progress: (trips, reviews, today, context) => P(context?.TotalReviewReactions ?? 0, 500),
            TripIdTrigger: i => ReactionCompletionTripId(i.Reactions, 500)),
        new("fourThousandKmInDay", ExtremeChallenges, "calendar_view_day_outlined", "日行万里",
            "24 小时内的总移动里程超过 4,000 公里", 30,
            NarrativeNote: "早上坐最快的高铁出发，晚上再坐动卧回来……",
            Progress: (trips, reviews, today, context) => P(MaxRolling24HourMileage(trips), 4000),
            Trigger: i => FirstRolling24HourMileageCompletion(i.Trips, 4000)),
        new("flashShift", ExtremeChallenges, "speed", "闪现腾挪",
            "任意 7 天内的总移动里程超过 20,000 公里", 40,
            NarrativeNote: "把你tp给我交了",
            Progress: (trips, reviews, today, context) => P(MaxRollingWindowMileage(trips, TimeSpan.FromDays(7)), 20000),
            Trigger: i => FirstRollingWindowMileageCompletion(i.Trips, 20000, TimeSpan.FromDays(7))),
        new("hundredDeparturesFromStation", Milestones, "pin_drop_outlined", "脚步不止", "从单一车站出发 100 次", 25,
            NarrativeNote: "又要开始下一次远行吗……",
            Progress: (trips, reviews, today, context) => P(MaxStationDepartureCount(trips), 100),
            Trigger: i => FirstStationDepartureCompletion(i.Trips, 100)),
        new("multipleLocomotives", FunJourneys, "precision_manufacturing_outlined", "其利断金",
            "乘坐同时由至少 2 台机车牵引或担当补机的列车", 20,
            MaxExperience: 50,
            Note: "中途换挂的也可以",
            NarrativeNote: "沿线车迷注意接车，今天×××次双机",
            Progress: (trips, reviews, today, context) => P(MaxLocomotiveCount(trips), 2),
            MaxProgress: (trips, oneStoneConditions) => M(MaxLocomotiveCount(trips), 5),
            Tier: new(
                trips => Math.Max(0, MaxLocomotiveCount(trips) - 2),
                d => Math.Exp(d + 1), AdditionalCount: true),
            ChangeNote: new("同时由 5 台机车牵引或担当补机", "机车台数越多，经验越高（指数递增）"),
            Trigger: i => First(i.Trips, trip => LocomotiveCount(trip.RollingStock) >= 2)),
        new("relayLocomotives", FunJourneys, "sync_alt_outlined", "前赴后继",
            "乘坐除上下车站外中途至少换挂 3 次的列车", 25,
            MaxExperience: 50,
            NarrativeNote: "当心你的泡面或便当",
            Progress: (trips, reviews, today, context) => P(MaxLocomotiveChangeCount(trips), 3),
            MaxProgress: (trips, oneStoneConditions) => M(MaxLocomotiveChangeCount(trips), 6),
            Tier: new(
                trips => Math.Max(0, MaxLocomotiveChangeCount(trips) - 3),
                d => 0.8 * Math.Exp(d + 1), AdditionalCount: true),
            ChangeNote: new("中途换挂 6 次", "换挂次数越多，经验越高（指数递增）"),
            Trigger: i => First(i.Trips, trip => LocomotiveChangeCount(trip.RollingStock) >= 3)),
        new("snowBlockingBlueGate", FunJourneys, "severe_cold_outlined", "雪拥蓝关",
            "在 2008-01-01 至 2008-02-10 期间行经京广线武昌至广州之间的任意区间", 50,
            NarrativeNote: "你知道吗？那年甚至调机也上了正线",
            Trigger: i => First(i.Trips, UnlocksSnowBlockingBlueGate)),
        new("steamPower", RailwayCatalog, "local_fire_department_outlined", "传统动力", "乘坐至少一种国铁蒸汽机车牵引或担当补机的列车", 50,
            MaxExperience: 80,
            Note: "共 53 种：JF、JF（1-18、21、51）、SL、SL（1-16、20）、KD（1-7、51、55）、FD、KF1、JS、RM、QJ",
            NarrativeNote: "这就是为什么火车叫做火车",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, SteamLocomotives)), 1),
            // 53 种蒸汽机车里坐满 5 种就到 80 点封顶。
            MaxProgress: (trips, oneStoneConditions) => M(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, SteamLocomotives)), 5),
            Requirements: trips => RollingStockRequirements(trips, SteamLocomotives),
            Tier: new(
                trips => Math.Max(0, CollectedCount(trips, trip =>
                    RollingStockMatches(trip.RollingStock, SteamLocomotives)) - 1),
                d => 8 * d,
                AdditionalCount: true),
            ChangeNote: new("乘坐 5 种蒸汽机车", "乘坐的型号数越多，经验越高（线性递增）"),
            Trigger: i => FirstRollingStockMatch(i.Trips, SteamLocomotives)),
        new("fourExtremes", Touring, "explore_outlined", "遍览四境", "分别到访漠河站、三亚站、阿克陶站、抚远站", 10,
            MaxExperience: 50,
            NarrativeNote: "四境之内，皆为汉土",
            Progress: (trips, reviews, today, context) => P(VisitedStationCount(trips, FourExtremesStations), FourExtremesStations.Count),
            Requirements: trips => StationRequirements(trips, ["漠河", "三亚", "阿克陶", "抚远"]),
            Tier: new(
                trips => FourExtremesPerDayCount(trips),
                d => DailyWindowBonus(d), AdditionalCount: true),
            ChangeNote: new("四站到访间隔不超过 8 天", "间隔越短，经验越高（线性递增）"),
            Trigger: i => FirstFourExtremesCompletion(i.Trips, TimeSpan.MaxValue)),
        new("starrySky", Touring, "stars_outlined", "星汉灿烂",
            "分别到访东风南站、岢岚站、文昌站、冕宁站", 20,
            MaxExperience: 40,
            NarrativeNote: "一定要赶上和超过世界先进水平",
            Progress: (trips, reviews, today, context) => P(VisitedStationCount(trips, StarrySkyStations), StarrySkyStations.Count),
            Requirements: trips => StationRequirements(trips, StarrySkyStations),
            Tier: new(
                trips => Percent(VisitedStationCount(trips, StarrySkyStations), StarrySkyStations.Count),
                p => 0.3 * p - 10),
            ChangeNote: new($"{StarrySkyStations.Count} 座车站全部到访", "到访站数越多，经验越高（线性递增）"),
            Trigger: i => FirstStationSetCompletion(i.Trips, StarrySkyStations, TimeSpan.MaxValue)),
        new("rainbowStations", Touring, "gradient", "气贯长虹",
            "分别到访首字为赤（或红）、黄、绿、青、蓝、紫的任意国铁车站", 25,
            NarrativeNote: "不要问橙在哪，问就是没找到",
            Progress: (trips, reviews, today, context) => P(
                StationInitialGroupCount(trips, RainbowStationGroups), RainbowStationGroups.Count),
            Requirements: trips => StationInitialGroupRequirements(trips, RainbowStationGroups),
            Trigger: i => FirstStationInitialGroupCompletion(i.Trips, RainbowStationGroups)),
        new("myriadChanges", Touring, "format_list_numbered_outlined", "千变万化",
            "分别到访首字为零、一、二、三、四、五、六、七、八、九、十、百、千、万的任意国铁车站", 40,
            NarrativeNote: "数学是我国人民擅长的学科——不是我讲的",
            Progress: (trips, reviews, today, context) => P(
                StationInitialGroupCount(trips, ChineseNumeralStationGroups), ChineseNumeralStationGroups.Count),
            Requirements: trips => StationInitialGroupRequirements(trips, ChineseNumeralStationGroups),
            Trigger: i => FirstStationInitialGroupCompletion(i.Trips, ChineseNumeralStationGroups)),
        new("remoteWilderness", Touring, "forest_outlined", "渺无人烟", "到访茫崖站", 20,
            NarrativeNote: "望不到周围有别的城市",
            Trigger: i => FirstStationVisit(i.Trips, ["茫崖"])),
        new("deadEnd", Touring, "wrong_location", "走投无路", "到访任意线路无法延伸的永久尽头式车站", 10,
            MaxExperience: 50,
            NarrativeNote: "给我达速跨一个试试？",
            Progress: (trips, reviews, today, context) => P(VisitedStationCount(trips, DeadEndStations), 1),
            MaxProgress: (trips, oneStoneConditions) => M(VisitedStationCount(trips, DeadEndStations), DeadEndStations.Count),
            Requirements: trips => StationRequirements(trips, DeadEndStations),
            Tier: new(
                trips => Percent(VisitedStationCount(trips, DeadEndStations), DeadEndStations.Count),
                p => 0.4 * p - 5),
            ChangeNote: new($"{DeadEndStations.Count} 座永久尽头式车站全部到访", "到访站数越多，经验越高（线性递增）"),
            Trigger: i => FirstStationVisit(i.Trips, DeadEndStations)),
        new("goddessYangtzeBridges", Touring, "architecture_outlined", "天堑通途", "行经至少 10 座承担客运的铁路长江大桥", 20,
            MaxExperience: 50,
            Note: $"{AsOfNow}共 {DistinctSectionNameCount(YangtzeBridges)} 座",
            NarrativeNote: "高峡出平湖的梦想我们也实现了",
            Progress: (trips, reviews, today, context) => SectionProgress(trips, YangtzeBridges, 10),
            MaxProgress: (trips, oneStoneConditions) => M(
                SectionCoverageCount(trips, AvailableSections(YangtzeBridges)), DistinctSectionNameCount(YangtzeBridges)),
            Requirements: trips => SectionRequirements(trips, AvailableSections(YangtzeBridges)),
            Tier: new(
                trips => Percent(SectionCoverageCount(trips, AvailableSections(YangtzeBridges)),
                    DistinctSectionNameCount(YangtzeBridges)),
                p => 0.45 * p - 15),
            ChangeNote: new($"{DistinctSectionNameCount(YangtzeBridges)} 座长江大桥全部行经", "行经的座数越多，经验越高（线性递增）"),
            Trigger: i => FirstSectionThresholdCompletion(i.Trips, AvailableSections(YangtzeBridges), 10)),
        new("muddyWavesSweepSky", Touring, "tsunami", "浊浪排空", "行经至少 10 座承担客运的铁路黄河大桥", 20,
            MaxExperience: 50,
            Note: $"{AsOfNow}共 {DistinctSectionNameCount(YellowRiverBridges)} 座",
            NarrativeNote: "一桥飞架，百尺之冰亦可渡",
            Progress: (trips, reviews, today, context) => SectionProgress(trips, YellowRiverBridges, 10),
            MaxProgress: (trips, oneStoneConditions) => M(
                SectionCoverageCount(trips, AvailableSections(YellowRiverBridges)), DistinctSectionNameCount(YellowRiverBridges)),
            Requirements: trips => SectionRequirements(trips, AvailableSections(YellowRiverBridges)),
            Tier: new(
                trips => Percent(SectionCoverageCount(trips, AvailableSections(YellowRiverBridges)),
                    DistinctSectionNameCount(YellowRiverBridges)),
                p => 0.45 * p - 15),
            ChangeNote: new($"{DistinctSectionNameCount(YellowRiverBridges)} 座黄河大桥全部行经", "行经的座数越多，经验越高（线性递增）"),
            Trigger: i => FirstSectionThresholdCompletion(i.Trips, AvailableSections(YellowRiverBridges), 10)),
        new("mistyVastWaters", Touring, "anchor", "烟波微茫", "行经至少 3 座承担客运的铁路跨海大桥或海湾大桥", 10,
            MaxExperience: 25,
            Note: $"{AsOfNow}共 {SeaBayBridges.Count} 座",
            NarrativeNote: "或许大多数人只能想起其中一两座",
            Progress: (trips, reviews, today, context) => SectionProgress(trips, SeaBayBridges, 3),
            MaxProgress: (trips, oneStoneConditions) => M(
                SectionCoverageCount(trips, AvailableSections(SeaBayBridges)), SeaBayBridges.Count),
            Requirements: trips => SectionRequirements(trips, AvailableSections(SeaBayBridges)),
            Tier: new(
                trips => Percent(SectionCoverageCount(trips, AvailableSections(SeaBayBridges)),
                    SeaBayBridges.Count),
                p => 0.3 * p - 15),
            ChangeNote: new($"{SeaBayBridges.Count} 座跨海、海湾大桥全部行经", "行经的座数越多，经验越高（线性递增）"),
            Trigger: i => FirstSectionThresholdCompletion(i.Trips, AvailableSections(SeaBayBridges), 3)),
        new("oneStoneThreeBirds", FunJourneys, "filter_3_outlined", "一石三鸟", "单次行程同时取得其他至少 3 项尚未取得的成就", 25,
            MaxExperience: 50,
            Note: "必须均为之前未取得过的成就",
            NarrativeNote: "要 素 过 多",
            MaxProgress: (trips, oneStoneConditions) => M(oneStoneConditions, 10),
            // 「一石三鸟」的进度依赖同一次行程触发的其他成就数，在 Evaluate 里单独代入。
            Tier: new(_ => 0, d => 4 * d - 2, AdditionalCount: true),
            ChangeNote: new("单次行程同时取得 10 项成就", "同时取得的项数越多，经验越高（线性递增）")
        ),
        new("unknownTerritory", Milestones, "visibility_outlined", "未知领域", "取得任意隐藏成就", 40,
            NarrativeNote: "并非做不到，只要有这个决心，没什么不可能"),
        new("careerRecord", Milestones, "emoji_events_outlined", "凤毛麟角", "取得其他所有常规成就", 50,
            NarrativeNote: "阁下真的是人类？"),
        new("ancientMemory", Milestones, "auto_stories_outlined", "远古回忆", "录入 1995 年以前的行程", 50,
            MaxExperience: 80,
            NarrativeNote: "那时甚至还没有软纸车票",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(1994 - EarliestDepartureYear(trips), 1),
            MaxProgress: (trips, oneStoneConditions) => M(1994 - EarliestDepartureYear(trips), 8),
            Tier: new(
                trips => Math.Max(0, 1994 - EarliestDepartureYear(trips)),
                d => 4 * d - 2, AdditionalCount: true),
            ChangeNote: new("录入 1986 年及以前的行程", "年份越早，经验越高（线性递增）"),
            Trigger: i => First(i.Trips, trip => Departure(trip) < new DateTime(1995, 1, 1))),
        new("thousandCities", Milestones, "location_city_outlined", "千城千面", "累计到访过 2,500 座不同的客运车站", 80,
            NarrativeNote: "进站，安检，检票，上车……这个流程想必已经形成肌肉记忆了吧",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(StationCount(trips), 2500),
            Trigger: i => FirstStationCompletion(i.Trips, 2500)),
        new("rottenAxe", Milestones, "hourglass_bottom_outlined", "烂柯之人", "连续 365 天乘坐列车", 80,
            NarrativeNote: "师傅你是做什么工作的",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(LongestStreak(trips), 365),
            Trigger: i => FirstStreakCompletion(i.Trips, 365)),
        new("roamFreely", Milestones, "signpost_outlined", "随心徜徉", "分别行经全部客运线路的任意区间", 80,
            NarrativeNote: "你一定把全国铁路网都背熟了吧",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(RouteCatalogCount(trips), Math.Max(1, RouteStations.Value.Count)),
            Requirements: trips => RouteCatalogRequirements(trips),
            Trigger: i => FirstRouteCatalogCompletion(i.Trips)),
        new("travelAllMountains", Milestones, "terrain_outlined", "踏遍山河", "累计乘车里程至少 500,000 公里", 80,
            NarrativeNote: "小汽车也很少开得到这个里程……大货车也许可以与之一试？",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(trips.Where(trip => trip.MileageKm > 0).Sum(trip => trip.MileageKm), 500000),
            Trigger: i => FirstCumulativeMileageCompletion(i.Trips, 500000)),
        new("reviewReplies10000", Milestones, "campaign_outlined", "有口皆碑", "全部评论累计获得 10,000 次回复", 50,
            NarrativeNote: "新时代的国铁嘴替就是你了",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(context?.TotalReviewReactions ?? 0, 10000),
            TripIdTrigger: i => ReactionCompletionTripId(i.Reactions, 10000)),
        new("nineHeavens", Milestones, "emoji_events", "九重天外", "除本项外的隐藏成就累计取得 9 项", 80,
            Note: "本项不参与计数",
            NarrativeNote: "这波你在大气层",
            Hidden: true),
        new("immovableMountain", ExtremeChallenges, "accessibility_new", "不动如山", "持硬座或二等座无座车票乘坐至少 24 小时", 50,
            NarrativeNote: "你的脚，还有你的精神状态，都还好吗",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(MaxDurationHours(trips.Where(IsNoSeat)), 24),
            Trigger: i => First(i.Trips, trip => IsNoSeat(trip) &&
                ValidDuration(trip) >= TimeSpan.FromHours(24))),
        new("pitchDark", ExtremeChallenges, "inventory_2_outlined", "暗无天日",
            "乘坐单程至少 30 分钟的棚车代客列车", 80,
            Note: "路用列车也可以",
            NarrativeNote: "我是在坐车吗……这分明是在坐牢！",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(MaxDurationHours(trips.Where(trip => IsBoxcarSeat(trip.SeatType))) * 60, 30),
            Trigger: i => First(i.Trips, trip => IsBoxcarSeat(trip.SeatType) &&
                ValidDuration(trip) >= TimeSpan.FromMinutes(30))),
        new("standingTall", ExtremeChallenges, "directions_railway_outlined", "顶天立地",
            "在 5 至 9 月持无座或硬座车票乘坐单程至少 24 小时的非空调列车", 80,
            NarrativeNote: "重要：不建议刻意挑战这个成就，如有不适请立即中断行程",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(
                MaxDurationHours(trips.Where(trip => (IsNoSeat(trip) || NormalizedSeatType(trip.SeatType) == "硬座") &&
                    HasNonAirConditionedCoach(trip.RollingStock))),
                24),
            Trigger: i => First(i.Trips, trip => Departure(trip).Month is >= 5 and <= 9 &&
                (IsNoSeat(trip) || NormalizedSeatType(trip.SeatType) == "硬座") &&
                ValidDuration(trip) >= TimeSpan.FromHours(24) &&
                HasNonAirConditionedCoach(trip.RollingStock))),
        new("threeMonthsApart", ExtremeChallenges, "date_range_outlined", "一别三月",
            "任意自然年内的乘车时长超过 2,160 小时", 80,
            NarrativeNote: "Shall we go, then?",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(MaxCalendarYearDurationHours(trips), 2160),
            Trigger: i => FirstCalendarYearDurationCompletion(i.Trips, 2160)),
        new("outOfReach", ExtremeChallenges, "directions_run_outlined", "望尘莫及",
            "任意 30 天内的总移动里程超过 100,000 公里", 80,
            NarrativeNote: "某位冥界的白发庭师表示甘拜下风",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(MaxRollingWindowMileage(trips, TimeSpan.FromDays(30)), 100000),
            Trigger: i => FirstRollingWindowMileageCompletion(i.Trips, 100000, TimeSpan.FromDays(30))),
        new("richerThanNation", ExtremeChallenges, "diamond_outlined", "富可敌国", "任意 30 天内的车票总支出超过 50,000 元", 80,
            NarrativeNote: "坐一次丝路梦享号的最豪华包间就够了",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(MaxThirtyDaySpending(trips), 50000),
            Trigger: i => FirstThirtyDaySpendingCompletion(i.Trips, 50000)),
        new("crowningGlory", Touring, "military_tech", "功盖振声",
            "到访内地全部省会、自治区首府、直辖市以及香港的全部主城区车站", 80,
            Note: "不含非国铁管理的城际车站与市域铁路车站",
            NarrativeNote: "火车在这些铁路枢纽当中到底有多少种走法",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(CapitalStationCount(trips), RequiredCapitalStationCount),
            Trigger: i => FirstCapitalStationCompletion(i.Trips, RequiredCapitalStationCount)),
        new("envoyArrival", Touring, "gps_fixed_outlined", "使者莅临",
            "乘坐国际列车出境直达到访至少 3 座别国首都车站", 50,
            MaxExperience: 80,
            Note: "莫斯科（雅罗斯拉夫尔）、乌兰巴托、平壤、河内（嘉林）、万象、阿斯塔纳（1 号站、光明之路站）",
            NarrativeNote: "未来还会有更多的跨国铁路，拭目以待吧",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(ForeignCapitalCount(trips), 3),
            MaxProgress: (trips, oneStoneConditions) => M(ForeignCapitalCount(trips), ForeignCapitals.Count),
            Tier: new(
                trips => Percent(ForeignCapitalCount(trips), ForeignCapitals.Count),
                p => 0.3 * p),
            ChangeNote: new($"{ForeignCapitals.Count} 座别国首都车站全部到访", "到访站数越多，经验越高（线性递增）"),
            Trigger: i => FirstForeignCapitalCompletion(i.Trips, 3)),
        new("flowersAmong", RailwayCatalog, "local_florist_outlined", "百花丛中", "分别乘坐全部常规和谐号、复兴号小类型号", 80,
            Note: $"{AsOfNow}共 {EmuSubModelNames.Count} 种",
            NarrativeNote: "各种技术参数你或许比车辆厂的职工还熟悉",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(
                CollectedCount(trips, trip => SmallEmuMatches(trip.RollingStock)),
                EmuModelFamilies.Sum(family => family.Models.Count)),
            Requirements: trips => CollectionRequirements(
                trips,
                EmuModelFamilies.SelectMany(family => family.Models)
                    .Select(model => (Key: model, Label: model)),
                trip => SmallEmuMatches(trip.RollingStock)),
            Trigger: i => FirstCollectionCompletion(i.Trips, EmuSubModelNames, trip => SmallEmuMatches(trip.RollingStock))),
        new("unifiedCoachFleet", RailwayCatalog, "tram_outlined", "悠游自在", "分别乘坐全部统型机辆客车", 80,
            Note: "21, 22, 22A, 22B, 22C, 23, 24, 25, 25A, 25B, 25C, 25G, 25Z, 25K, 25T, 25DT, 18, 18A, 19, 19A, 30, 31, M1；19K 与 19T 分别判定为 25K 与 25T",
            NarrativeNote: "普速自有普速的魅力……不是吗",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(
                CollectedCount(trips, trip => UnifiedCoachMatches(trip.RollingStock)),
                UnifiedCoachModels.Count),
            Trigger: i => FirstCollectionCompletion(i.Trips, UnifiedCoachModels, trip => UnifiedCoachMatches(trip.RollingStock))),
        new("refinedMechanic", RailwayCatalog, "handyman_outlined", "精益求精", "分别乘坐全部和谐型与复兴型量产机车牵引的列车（不含动集动力车、调机与非国铁机车）", 80,
            Note: "HXD1, HXD1B, HXD1C, HXD1D, HXD2, HXD2B, HXD2C, HXD3, HXD3B, HXD3C, HXD3CA, HXD3D, HXN3, HXN5, FXD1, FXD1BA, FXD2BA, FXD3, FXN3C, FXN5C, FXSY",
            NarrativeNote: "更大功率，更高运力",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(
                CollectedCount(trips, trip => RollingStockMatches(trip.RollingStock, ModernLocomotives)),
                ModernLocomotives.Count),
            Requirements: trips => CollectionRequirements(
                trips,
                ModernLocomotives.OrderBy(model => model, StringComparer.Ordinal)
                    .Select(model => (Key: model, Label: model)),
                trip => RollingStockMatches(trip.RollingStock, ModernLocomotives)),
            Trigger: i => FirstCollectionCompletion(i.Trips, ModernLocomotives, trip => RollingStockMatches(trip.RollingStock, ModernLocomotives))),
        new("dawnBreaks", RailwayCatalog, "wb_twilight_outlined", "曙光乍现", "分别乘坐全部东风型与韶山型量产机车牵引的列车（不含调机与非国铁机车）", 80,
            Note: "DF1, DF3, DF4, DF4B, DF4C, DF4D, DF7D, DF8, DF8B, DF9, DF10F, DF11, DF11Z, DF11G, DF21, SS1, SS3, SS3B, SS4, SS6, SS6B, SS7, SS7C, SS7D, SS7E, SS8, SS9",
            NarrativeNote: "听说这是HCM的最爱",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(
                CollectedCount(trips, trip => RollingStockMatches(trip.RollingStock, DongfengShaoshanLocomotives)),
                DongfengShaoshanLocomotives.Count),
            Requirements: trips => CollectionRequirements(
                trips,
                DongfengShaoshanLocomotives.OrderBy(model => model, StringComparer.Ordinal)
                    .Select(model => (Key: model, Label: model)),
                trip => RollingStockMatches(trip.RollingStock, DongfengShaoshanLocomotives)),
            Trigger: i => FirstCollectionCompletion(i.Trips, DongfengShaoshanLocomotives, trip => RollingStockMatches(trip.RollingStock, DongfengShaoshanLocomotives))),
        new("completeEmuFleet", RailwayCatalog, "menu_book_outlined", "百车全书", "分别乘坐任意和谐号或复兴号系列的全部载客车组", 80,
            MaxExperience: 300,
            NarrativeNote: "建议是没有必要继续贪这个成就的额外经验",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(CompleteEmuFamilyCount(trips), 1),
            // 15 个车系里做满 6 个就到 200 点封顶。
            MaxProgress: (trips, oneStoneConditions) => M(CompleteEmuFamilyCount(trips), 6),
            Tier: new(
                trips => Math.Max(0, CompleteEmuFamilyCount(trips) - 1),
                d => Math.Exp(0.5 * (d + 7)) + 1, AdditionalCount: true),
            ChangeNote: new("完成 6 个系列的全部车组", "完成的系列数越多，经验越高（增长逐渐放缓）"),
            Trigger: i => FirstCompleteEmuFamily(i.Trips)),
        new("hundredPeople", RailwayCatalog, "groups_outlined", "百人百相", "分别乘坐国铁全部承运单位担当的列车", 50,
            NarrativeNote: "所以你觉得哪个客运段的服务最好，哪个又最差？",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(PassengerCompanyCount(trips), AllPassengerCompanies.Count),
            Requirements: trips => CollectionRequirements(
                trips,
                AllPassengerCompanies.OrderBy(company => company, StringComparer.Ordinal)
                    .Select(company => (Key: company, Label: company)),
                trip =>
                {
                    var company = trip.CompanyName?.Trim() ?? string.Empty;
                    return AllPassengerCompanies.Where(candidate =>
                        company.Contains(candidate, StringComparison.Ordinal));
                }),
            Trigger: i => FirstCollectionCompletion(i.Trips, AllPassengerCompanies, trip =>
                AllPassengerCompanies.Where(company =>
                    (trip.CompanyName?.Contains(company, StringComparison.Ordinal) ?? false))
                    .ToHashSet(StringComparer.Ordinal))),
        new("thousandDeparturesFromStation", Milestones, "outbound_outlined", "百转千回", "从单一车站出发 1,000 次", 80,
            NarrativeNote: "车站的结构图已经早就被你刻在DNA里了吧！",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(MaxStationDepartureCount(trips), 1000),
            Trigger: i => FirstStationDepartureCompletion(i.Trips, 1000)),
        new("luxuryStreak2", FunJourneys, "airline_seat_flat_angled_outlined", "车驾肥轻",
            "连续 2 次乘坐商务座、特等座、高级软卧或高级动卧出行", 30,
            NarrativeNote: "不要告诉我是因为买不到别的席位的票",
            Progress: (trips, reviews, today, context) => P(LuxuryStreakCount(trips), 2),
            Trigger: i => FirstLuxuryStreakCompletion(i.Trips, 2)),
        new("luxuryStreak20", FunJourneys, "airline_seat_individual_suite_outlined", "君临天下",
            "连续 20 次乘坐商务座、特等座、高级软卧或高级动卧出行", 80,
            NarrativeNote: "我太想进步了",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(LuxuryStreakCount(trips), 20),
            Trigger: i => FirstLuxuryStreakCompletion(i.Trips, 20)),
        new("misfortuneTwice", FunJourneys, "car_repair_outlined", "厄运成双",
            "乘坐单程因故中途更换过 2 次编组的动车组列车", 80,
            NarrativeNote: "什么叫机破了之后换的热备车又机破了？你解释一下",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(MaxEmuFormationChangeCount(trips), 2),
            Trigger: i => First(i.Trips, trip => EmuFormationChangeCount(trip.RollingStock) >= 2)),
        new("nonOrdinary", Milestones, "workspace_premium_outlined", "非同凡人", "取得所有常规成就和隐藏成就", 0,
            NarrativeNote: "这个成就你居然达成了？已经没有人类了。必须给你专门颁个奖，毕竟再多的经验如今对你而言也没有什么意义orz",
            Hidden: true),
        new("friendshipForever", RailwayCatalog, "handshake_outlined", "友谊长存", "乘坐一种早期进口机车牵引的列车", 25,
            MaxExperience: 50,
            NarrativeNote: "For the sake of auld lang syne",
            Progress: (trips, reviews, today, context) => P(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, EarlyImportedLocomotives)), 1),
            MaxProgress: (trips, oneStoneConditions) => M(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, EarlyImportedLocomotives)), EarlyImportedLocomotives.Count),
            Requirements: trips => RollingStockRequirements(trips, EarlyImportedLocomotives),
            Tier: new(
                trips => Percent(CollectedCount(trips, trip =>
                    RollingStockMatches(trip.RollingStock, EarlyImportedLocomotives)),
                    EarlyImportedLocomotives.Count),
                p => 0.4 * p),
            ChangeNote: new($"{EarlyImportedLocomotives.Count} 种早期进口机车全部乘坐", "乘坐的型号数越多，经验越高（线性递增）"),
            Trigger: i => FirstRollingStockMatch(i.Trips, EarlyImportedLocomotives)),
        new("peakAttainment", Milestones, "leaderboard_outlined", "登峰造极", "至少将 3 个分阶成就的经验提升至最高", 25,
            Note: "包括隐藏成就",
            NarrativeNote: "完美主义者来了"),
        new("lightningSpeed", RailwayCatalog, "rocket_launch_outlined", "风驰电掣", "乘坐一次 CRH380AL-2541 号列车", 20,
            MaxExperience: 30,
            Note: "以下附加条件每满足一项额外获得 5 点经验，总上限为 30 点：(1) 均速不低于 250 公里/小时；(2) 行经京沪高速线枣庄—蚌埠南区间",
            NarrativeNote: "致敬所有研究高铁技术的前辈们",
            Progress: (trips, reviews, today, context) => P(RodeLightningSpeed(trips) ? 1 : 0, 1),
            MaxProgress: (trips, oneStoneConditions) => M(LightningSpeedBonus(trips) / 5, 2),
            Requirements: trips => LightningSpeedRequirements(trips),
            Bonus: LightningSpeedBonus,
            ChangeNote: new("两项附加条件全部满足", "阶梯式：基础 20 点，每满足一项附加 +5 点，最高 30 点"),
            Trigger: i => FirstRollingStockMatch(i.Trips, [new("CRH380AL", "2541")])),
        new("misnomer", RailwayCatalog, "label_off_outlined", "名不副实", "乘坐一次 CRH3A-0302 或 0502 号列车", 20,
            NarrativeNote: "好好好，CJ1 也是金凤凰是吧",
            Progress: (trips, reviews, today, context) => P(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, MisnomerModels)), 1),
            Requirements: trips => RollingStockRequirements(trips, MisnomerModels),
            Trigger: i => FirstRollingStockMatch(i.Trips, MisnomerModels)),
        new("learnFromForeigners", RailwayCatalog, "translate", "师夷长技", "乘坐一种由外国整车进口的和谐号动车组", 20,
            MaxExperience: 50,
            NarrativeNote: "来自斯坦福的权威认可，新世纪二桃杀三士",
            Progress: (trips, reviews, today, context) => P(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, ImportedEmuModels)), 1),
            MaxProgress: (trips, oneStoneConditions) => M(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, ImportedEmuModels)), ImportedEmuModels.Count),
            Requirements: trips => RollingStockRequirements(trips, ImportedEmuModels),
            Tier: new(
                trips => Percent(CollectedCount(trips, trip =>
                    RollingStockMatches(trip.RollingStock, ImportedEmuModels)),
                    ImportedEmuModels.Count),
                p => 0.3 * p),
            ChangeNote: new($"{ImportedEmuModels.Count} 组进口动车组全部乘坐", $"阶梯式：起码 20 点，收满 {ImportedEmuModels.Count} 组 50 点"),
            Trigger: i => FirstRollingStockMatch(i.Trips, ImportedEmuModels)),
        new("settingSun", RailwayCatalog, "brightness_3_outlined", "日薄西山",
            "乘坐一种 2000 年以前停产的国内量产干线电力或内燃机车牵引的列车", 25,
            MaxExperience: 50,
            NarrativeNote: "且看且珍惜",
            Progress: (trips, reviews, today, context) => P(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, DiscontinuedLocomotives)), 1),
            MaxProgress: (trips, oneStoneConditions) => M(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, DiscontinuedLocomotives)), DiscontinuedLocomotives.Count),
            Requirements: trips => RollingStockRequirements(trips, DiscontinuedLocomotives),
            Tier: new(
                trips => Percent(CollectedCount(trips, trip =>
                    RollingStockMatches(trip.RollingStock, DiscontinuedLocomotives)),
                    DiscontinuedLocomotives.Count),
                p => 0.4 * p),
            ChangeNote: new($"{DiscontinuedLocomotives.Count} 种停产机车全部乘坐", $"阶梯式：起码 25 点，收满 {DiscontinuedLocomotives.Count} 种 50 点"),
            Trigger: i => FirstRollingStockMatch(i.Trips, DiscontinuedLocomotives)),
        new("royalProgress", RailwayCatalog, "shield_outlined", "御驾亲征", "乘坐一种专运型机车牵引的列车", 25,
            MaxExperience: 40,
            NarrativeNote: "防弹车体！小子",
            Progress: (trips, reviews, today, context) => P(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, SpecialDutyLocomotives)), 1),
            MaxProgress: (trips, oneStoneConditions) => M(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, SpecialDutyLocomotives)), SpecialDutyLocomotives.Count),
            Requirements: trips => RollingStockRequirements(trips, SpecialDutyLocomotives),
            Tier: new(
                trips => Percent(CollectedCount(trips, trip =>
                    RollingStockMatches(trip.RollingStock, SpecialDutyLocomotives)),
                    SpecialDutyLocomotives.Count),
                p => 0.2 * p - 5),
            ChangeNote: new($"{SpecialDutyLocomotives.Count} 种专运型机车全部乘坐", $"阶梯式：起码 25 点，收满 {SpecialDutyLocomotives.Count} 种 40 点"),
            Trigger: i => FirstRollingStockMatch(i.Trips, SpecialDutyLocomotives)),
        new("shuntingPower", RailwayCatalog, "add_road_outlined", "四两千斤",
            "乘坐一种国铁调车机车牵引或担当补机的列车", 20,
            MaxExperience: 50,
            Note: "DF2, DF4DD, DF5, DF7, DF7B, DF7C, DF7G, DF10DD, DF12, DFH2, ND1, ND3, HXN3B, HXN5B, FXN3B, FXD1H, FXD3B",
            NarrativeNote: "别介意速度慢，能保证线路通车就不错了",
            Progress: (trips, reviews, today, context) => P(
                CollectedCount(trips, trip => RollingStockMatches(trip.RollingStock, ShuntingLocomotives)), 1),
            MaxProgress: (trips, oneStoneConditions) => M(
                CollectedCount(trips, trip => RollingStockMatches(trip.RollingStock, ShuntingLocomotives)),
                ShuntingLocomotives.Count),
            Requirements: trips => RollingStockRequirements(trips, ShuntingLocomotives),
            Tier: new(
                trips => Percent(CollectedCount(trips, trip =>
                    RollingStockMatches(trip.RollingStock, ShuntingLocomotives)),
                    ShuntingLocomotives.Count),
                p => 0.6 * p),
            ChangeNote: new($"{ShuntingLocomotives.Count} 种调车机车全部乘坐", "乘坐的型号数越多，经验越高（线性递增）"),
            Trigger: i => FirstRollingStockMatch(i.Trips, ShuntingLocomotives)),
        new("stackedStations", Touring, "stairs_outlined", "高屋建瓴",
            "到访任意多层站场的车站并在每一层的站场都至少乘降一次", 20,
            MaxExperience: 40,
            Note: "不含国铁站与异名城际站的组合车站，不计地铁、市域铁路等城市轨道交通的站场",
            NarrativeNote: "往外扩建不了了吗？欸，还可以往上啊!",
            Progress: (trips, reviews, today, context) => P(MaxLevelsAtOneStation(trips), 2),
            MaxProgress: (trips, oneStoneConditions) => M(MultiLevelVisitedLevelCount(trips), MultiLevelLevelCount),
            Requirements: trips => MultiLevelRequirements(trips),
            Tier: new(
                trips => Percent(MultiLevelVisitedLevelCount(trips), MultiLevelLevelCount),
                p => 0.3 * p - 10),
            ChangeNote: new($"{MultiLevelStations.Count} 座多层站场的所有层全部乘降", $"阶梯式：起码 20 点，{MultiLevelLevelCount} 层全部乘降 40 点"),
            Trigger: i => FirstMultiLevelStationCompletion(i.Trips)),
        new("ampleCapacity", Touring, "account_balance_outlined", "有容乃大",
            "到访至少 3 座不少于 30 个客运站台面的车站", 10,
            MaxExperience: 25,
            Note: "西安北、北京丰台、郑州东、郑州航空港、上海虹桥、昆明南",
            NarrativeNote: "顺便可以练习一下短跑",
            Progress: (trips, reviews, today, context) => P(VisitedStationCount(trips, LargePlatformStations), 3),
            MaxProgress: (trips, oneStoneConditions) => M(VisitedStationCount(trips, LargePlatformStations), LargePlatformStations.Count),
            Requirements: trips => StationRequirements(trips, LargePlatformStations),
            Tier: new(
                trips => Percent(VisitedStationCount(trips, LargePlatformStations), LargePlatformStations.Count),
                p => 0.3 * p - 15),
            ChangeNote: new($"{LargePlatformStations.Count} 座不少于 30 个客运站台面的车站全部到访", "到访的车站越多，经验越高（线性递增）"),
            Trigger: i => FirstStationListCompletion(i.Trips, LargePlatformStations, 3)),
        new("compactStation", Touring, "compress_outlined", "小巧玲珑",
            "到访任意一座全部站台长度均不超过 250 米的车站", 15,
            Note: "不含城际线、市域线车站：铜川东、白河县、高川",
            NarrativeNote: "欸这是到站了吗，我站台呢",
            Progress: (trips, reviews, today, context) => P(VisitedStationCount(trips, ShortPlatformStations), 1),
            MaxProgress: (trips, oneStoneConditions) => M(VisitedStationCount(trips, ShortPlatformStations), ShortPlatformStations.Count),
            Requirements: trips => StationRequirements(trips, ShortPlatformStations),
            Trigger: i => FirstStationVisit(i.Trips, ShortPlatformStations)),
        new("singleIslandPlatform", Touring, "pin_outlined", "见缝插针",
            "到访任意一座仅有一个岛式站台的高速铁路车站", 15,
            Note: "不含城际线、市域线车站：青川、富源北",
            NarrativeNote: "真·两面包夹芝士",
            Progress: (trips, reviews, today, context) => P(VisitedStationCount(trips, SingleIslandPlatformStations), 1),
            MaxProgress: (trips, oneStoneConditions) => M(VisitedStationCount(trips, SingleIslandPlatformStations), SingleIslandPlatformStations.Count),
            Requirements: trips => StationRequirements(trips, SingleIslandPlatformStations),
            Trigger: i => FirstStationVisit(i.Trips, SingleIslandPlatformStations)),
        new("tunnelPlatform", Touring, "landscape", "别有洞天",
            "到访任意一座站台不完全位于隧道中的车站", 15,
            Note: "关村坝、白河东、小湾东",
            NarrativeNote: "CRT：这我可太熟了",
            Progress: (trips, reviews, today, context) => P(VisitedStationCount(trips, TunnelPlatformStations), 1),
            MaxProgress: (trips, oneStoneConditions) => M(VisitedStationCount(trips, TunnelPlatformStations), TunnelPlatformStations.Count),
            Requirements: trips => StationRequirements(trips, TunnelPlatformStations),
            Trigger: i => FirstStationVisit(i.Trips, TunnelPlatformStations)),
        new("sixDragons", Touring, "trending_up_outlined", "六龙回日", "行经任意最大坡度大于 30‰ 的线路区间", 20,
            MaxExperience: 30,
            NarrativeNote: "火车火车行对佗位去♪爬去山顶拖甲在喘气♪",
            Progress: (trips, reviews, today, context) => P(SteepGradeSectionCount(trips), 1),
            MaxProgress: (trips, oneStoneConditions) => M(SteepGradeSectionCount(trips), SteepGradeSections.Count),
            Requirements: trips => SteepGradeRequirements(trips),
            Tier: new(
                trips => Percent(SteepGradeSectionCount(trips), SteepGradeSections.Count),
                p => 0.1 * p),
            ChangeNote: new($"{SteepGradeSections.Count} 个大坡度区间全部行经", $"阶梯式：起码 20 点，{SteepGradeSections.Count} 段全部行经 30 点"),
            Trigger: i => FirstIntersectingSectionThresholdCompletion(
                i.Trips, AvailableSections(SteepGradeSections), 1)),
        new("twinChaoyang", Touring, "north_east_outlined", "双朝驰迹", "乘坐北京朝阳站至辽宁朝阳站的列车", 20,
            Note: "方向不限",
            NarrativeNote: "京辽相望，双朝留迹",
            Trigger: i => FirstTwinChaoyang(i.Trips)),
        new("bowDownPunishment", FunJourneys, "power_off_outlined", "降弓用刑",
            "乘坐 V1806 次（原车次 K1806）行经沪昆线石湖荡—上海松江上行区间", 15,
            NarrativeNote: "你在期待什么",
            Trigger: i => First(i.Trips, UnlocksBowDownPunishment)),
        new("wildThursday", FunJourneys, "event_note_outlined", "狂乱木曜", "乘坐一次 V550 次列车", 15,
            MaxExperience: 25,
            Note: "区间不限；若乘车日或下车日为周四则为 25 点",
            NarrativeNote: "三道出站信号好去劲脆鸡腿堡方向",
            Progress: (trips, reviews, today, context) => P(RodeWildThursday(trips) ? 1 : 0, 1),
            MaxProgress: (trips, oneStoneConditions) => M(WildThursdayBonus(trips) / 10, 1),
            Requirements: trips => WildThursdayRequirements(trips),
            Bonus: WildThursdayBonus,
            ChangeNote: new("乘车日或下车日为周四", "阶梯式：普通 15 点，周四 25 点"),
            Trigger: i => First(i.Trips, trip =>
                TrainNumberClassifier.Normalize(trip.TrainNumber) == "V550")),
        new("neverForget", FunJourneys, "remember_me_outlined", "念念不忘",
            "在 2026-11-21 至 2026-11-26 乘坐 K 字头、T 字头或纯数字车次", 25,
            NarrativeNote: "再坐一次吧，以后它就不属于你了",
            Trigger: i => First(i.Trips, UnlocksNeverForget)),
        new("boatUrgesDeparture", FunJourneys, "sailing_outlined", "兰舟催发",
            "在 2026-11-23 或 2026-11-24 乘坐 T 字头或 K 字头列车，并在 2026-11-25 或 2026-11-26 下车", 50,
            Hidden: true,
            NarrativeNote: "见证历史！",
            Trigger: i => First(i.Trips, UnlocksBoatUrgesDeparture)),
        new("heterogeneousCoupling", FunJourneys, "link", "各如其面", "乘坐异形重联的动车组车次", 25,
            Note: "重联的两列动车组型号不同，或 CRH2A-2460 参与重联",
            NarrativeNote: "生异形吗你们哥俩",
            Trigger: i => First(i.Trips, trip => HasHeterogeneousCoupling(trip.RollingStock))),
        new("misattributedCar", FunJourneys, "tag", "张冠李戴",
            "乘坐代用载客的行李车或邮政车车厢", 25,
            NarrativeNote: "我应该在【车】里，不应该在「车」里",
            Trigger: i => First(i.Trips, trip => HasBaggageOrPostalCoach(trip.RollingStock))),
        new("escapedDisplay", FunJourneys, "code", "表里如一",
            "乘坐车次显示转义字符的国铁列车", 30,
            NarrativeNote: "家人们这是什么字母啊？拍个○音问一下",
            Trigger: i => First(i.Trips, DisplaysEscapedTrainNumber)),
        new("behindTheScenes", FunJourneys, "movie_outlined", "幕后推手",
            "乘坐机车推进运行的非 F 字头机辆列车", 80,
            Note: "所有机车均位于运行方向尾端",
            NarrativeNote: "这下可以拍真正的前方展望了",
            Hidden: true,
            Trigger: i => First(i.Trips, IsPushOperationTrain)),
        new("yesterdayOnceMore", FunJourneys, "update_outlined", "昨日重现",
            "至少连续 3 天乘坐除日期和车号外均一致的行程", 50,
            MaxExperience: 80,
            Note: "不能是无座或不对号入座",
            NarrativeNote: "wo ka le ma",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(MaxConsecutiveRepeatedTripDays(trips), 3),
            Tier: new(
                trips => Math.Max(0, MaxConsecutiveRepeatedTripDays(trips) - 3),
                d => Math.Exp(1.2 * d) + 2, AdditionalCount: true),
            ChangeNote: new("连续 6 天乘坐同一行程", "阶梯式：连续 3 天 50 点，连续 6 天 80 点"),
            Trigger: i => FirstConsecutiveRepeatedTripCompletion(i.Trips, 3)),
        new("exactRepeat", FunJourneys, "content_copy", "恰若彼时",
            "至少 2 次乘坐上下车站及时间、车次、经由、担当路局及客运段、车型及车号、席别、车厢号、座位号、票价均完全一致的对号入座行程", 50,
            MaxExperience: 80,
            Note: "仅限全部完整填写以上信息的行程，不能是无座或不对号入座",
            NarrativeNote: "dui, ni ka le",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(MaxExactRepeatCount(trips), 2),
            Tier: new(
                trips => Math.Max(0, MaxExactRepeatCount(trips) - 2),
                d => Math.Exp(1.2 * d) + 2, AdditionalCount: true),
            ChangeNote: new("同一完整行程乘坐 5 次", "重复次数越多，经验越高（指数递增）"),
            Trigger: i => FirstExactRepeatCompletion(i.Trips, 2)),
        new("ironWheel", Touring, "tram", "铁轮发轫", "乘坐经由七滦线的列车", 15,
            NarrativeNote: "淞沪线：是我……明明是我先来的……",
            Trigger: i => First(i.Trips, trip => RouteNames(trip).Any(
                route => route.Contains("七滦线", StringComparison.Ordinal)))),
        new("yangliandiBridge", Touring, "foundation", "云梯高架", "行经杨连弟大桥", 10,
            Note: "陇海线渑池—三门峡下行区间",
            NarrativeNote: "修复八号桥 畅通陇海路 解放大西北",
            Trigger: i => FirstYangliandiBridgeTrip(i.Trips)),
        new("highSpeedCorridors", Touring, "grid_on_outlined", "神州铁脊",
            "行经“八纵八横”高速铁路网至少 3 条纵线或 3 条横线的全部已开通区间", 25,
            MaxExperience: 50,
            Note: "包含该通道的全部并行线，不含枢纽内联络线；不要求一次性完整行经",
            NarrativeNote: "十几年前也很难想象，高铁出行能如此便利",
            Progress: (trips, reviews, today, context) => P(MaxCompletedCorridorCountInOneDirection(trips), 3),
            MaxProgress: (trips, oneStoneConditions) => M(MaxCompletedCorridorCountInOneDirection(trips), 8),
            Requirements: trips => CorridorRequirements(trips),
            Tier: new(
                trips => Percent(MaxCompletedCorridorCountInOneDirection(trips), 8),
                p => 0.25 * p),
            ChangeNote: new("同一方向上的 8 条通道全部行经", "完成的通道数越多，经验越高（线性递增）"),
            Trigger: i => FirstCorridorCompletion(i.Trips, 3)),
        new("quasiHighSpeedLoco", RailwayCatalog, "directions_railway", "尚能饭也",
            "乘坐至少三种东风或韶山系列准高速机车牵引的列车", 15,
            MaxExperience: 30,
            NarrativeNote: "兄弟们，我拍到韶八啦O(≧▽≦)o",
            Progress: (trips, reviews, today, context) => P(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, QuasiHighSpeedLocomotives)), 3),
            MaxProgress: (trips, oneStoneConditions) => M(CollectedCount(trips, trip =>
                RollingStockMatches(trip.RollingStock, QuasiHighSpeedLocomotives)),
                QuasiHighSpeedLocomotives.Count),
            Requirements: trips => RollingStockRequirements(trips, QuasiHighSpeedLocomotives),
            Tier: new(
                trips => Percent(CollectedCount(trips, trip =>
                    RollingStockMatches(trip.RollingStock, QuasiHighSpeedLocomotives)),
                    QuasiHighSpeedLocomotives.Count),
                p => 0.2 * p - 5),
            ChangeNote: new($"{QuasiHighSpeedLocomotives.Count} 种准高速机车全部乘坐", "乘坐的型号数越多，经验越高（线性递增）"),
            Trigger: i => FirstDistinctRollingStockCompletion(
                i.Trips, QuasiHighSpeedLocomotives, 3)),
        new("slowChain", ExtremeChallenges, "route", "过过停停",
            "只乘坐普客列车，直达或通过连续中转换乘移动至少 1,000 公里", 20,
            MaxExperience: 40,
            Note: "车次 V7001-V7998（原车次 6001-8998）；全程必须每一段均为普客列车，且每次中转间隔不超过 24 小时",
            NarrativeNote: "普客经由哈哈哈哈哈至王岗站（已绝版）",
            Progress: (trips, reviews, today, context) => P(MaxSlowChainMileage(trips), 1000),
            MaxProgress: (trips, oneStoneConditions) => M(MaxSlowChainMileage(trips), 2000),
            Tier: new(
                trips => Math.Max(0, MaxSlowChainMileage(trips) - 1000) / 10,
                p => 0.25 * p),
            ChangeNote: new("连续中转换乘移动 2,000 公里", "里程越长，经验越高（线性递增）"),
            Trigger: i => FirstSlowChainCompletion(i.Trips, 1000)),
        new("thousandRivers", ExtremeChallenges, "nights_stay", "遥望千河",
            "至少连续 3 天整夜乘坐硬座或二等座", 25,
            MaxExperience: 50,
            Note: "完整度过连续三天的 00:00 至 06:00，不要求均在同一段行程",
            NarrativeNote: "总之不管怎样都要好好睡觉",
            Progress: (trips, reviews, today, context) => P(MaxOvernightStreak(trips), 3),
            MaxProgress: (trips, oneStoneConditions) => M(MaxOvernightStreak(trips), 9),
            Tier: new(
                trips => Math.Max(0, MaxOvernightStreak(trips) - 3),
                d => Math.Exp(0.5 * (d + 2.5)), AdditionalCount: true),
            ChangeNote: new("连续 9 天整夜乘坐硬座或二等座", "连续天数越多，经验越高（指数递增）"),
            Trigger: i => FirstOvernightStreakCompletion(i.Trips, 3)),
        new("danmakuReady", FunJourneys, "videogame_asset", "弹幕就位",
            "在 6 月乘坐任意车组号为 2233 的动车组列车", 20,
            Note: "CRH2A-2233, CR400AF-2233",
            NarrativeNote: "哔哩哔哩 - ( ゜- ゜)つロ 乾杯~",
            Progress: (trips, reviews, today, context) => P(DanmakuVariantCount(trips), 2),
            Requirements: trips => DanmakuRequirements(trips),
            Trigger: i => First(i.Trips, UnlocksDanmakuReady)),
        new("royalJourney", FunJourneys, "casino", "王道征途",
            "乘坐一次 RW19T 554154 车厢或 CRH1A-1145 号列车", 20,
            MaxExperience: 40,
            Note: "乘车日为 1 月 14 日、5 月 14 日、8 月 10 日或 11 月 4 日则为 40 点",
            NarrativeNote: "这事什么意思啊，求雷厉风行的科普",
            Progress: (trips, reviews, today, context) => P(RodeRoyalJourney(trips) ? 1 : 0, 1),
            MaxProgress: (trips, oneStoneConditions) => M(RoyalJourneyBonus(trips) / 20, 1),
            Requirements: trips => RoyalJourneyRequirements(trips),
            Bonus: RoyalJourneyBonus,
            ChangeNote: new("乘车日为 1/14、5/14、8/10 或 11/4", "阶梯式：普通 20 点，指定日期 40 点"),
            Trigger: i => First(i.Trips, UnlocksRoyalJourney)),
        new("secondClassRows", FunJourneys, "chair_alt", "随遇而安",
            "分别乘坐第 1 至第 20 排的二等座", 25,
            Note: "车型、车厢号与座位后缀不限",
            NarrativeNote: "上车前留意屏显的座位排数方向——和谐号？当我没说",
            Progress: (trips, reviews, today, context) => P(SecondClassSeatRowCount(trips), 20),
            Requirements: trips => SecondClassRowRequirements(trips),
            Trigger: i => FirstSecondClassRowsCompletion(i.Trips, 20)),
        new("sameCarSeats", FunJourneys, "grid_view", "山穷水尽",
            "分别乘坐相同车厢号的 1A 至 20F 的全部二等座座位", 80,
            Note: "不要求每次车型都相同",
            NarrativeNote: "抽卡也不至于歪到连保底都抽不出来",
            Hidden: true,
            Progress: (trips, reviews, today, context) => P(MaxSameCarSeatCount(trips), 100),
            Trigger: i => FirstSameCarSeatsCompletion(i.Trips)),
        new("formationCurse", FunJourneys, "autorenew", "业障现前",
            "乘坐任意车组号为 5033 的动车组列车并中途更换编组", 50,
            Note: "CRH5A-5033, CR200J-C-5033, CR300BF-5033, CR400BF-5033，且 5033 必须为起始编组",
            NarrativeNote: "标  准  结  局",
            Hidden: true,
            Trigger: i => First(i.Trips, UnlocksFormationCurse)),
        new("hundredYears", Touring, "history_toggle_off", "百年长河",
            "完整行经至少 5 条不晚于 1925 年通车线路的全部区间", 15,
            MaxExperience: 50,
            Note: $"共 {HistoricalLines.Count} 条",
            NarrativeNote: "现在的铁路早已不是万国造了",
            Progress: (trips, reviews, today, context) => P(CompletedHistoricalLineCount(trips), 5),
            MaxProgress: (trips, oneStoneConditions) => M(
                CompletedHistoricalLineCount(trips), HistoricalLines.Count),
            Requirements: trips => HistoricalLineRequirements(trips),
            Tier: new(
                trips => Percent(CompletedHistoricalLineCount(trips), HistoricalLines.Count),
                p => 0.4 * p - 5),
            ChangeNote: new($"{HistoricalLines.Count} 条百年线路全部行经", "行经的线路数越多，经验越高（线性递增）"),
            Trigger: i => FirstHistoricalLineCompletion(i.Trips, 5)),
        new("mismatchedModel", FunJourneys, "sensor_occupied", "鸟栖泉中",
            "乘坐车型与车次字母明显不匹配的列车", 15,
            MaxExperience: 40,
            Note: "相同车次号只计一次",
            NarrativeNote: "哪个路局能想出用桶跑Z呢，好难猜啊",
            Progress: (trips, reviews, today, context) => P(MismatchedLetterCount(trips), 9),
            MaxProgress: (trips, oneStoneConditions) => M(MismatchedLetterCount(trips), 9),
            Tier: new(
                trips => MismatchedLetterCount(trips),
                d => 3 * d, AdditionalCount: true),
            ChangeNote: new("累计 9 个不匹配的车次", "车次数越多，经验越高（线性递增）"),
            Trigger: i => FirstMismatchedLetterCompletion(i.Trips)),
        new("sameCarNumber", FunJourneys, "flight_land", "燕归南浦",
            "至少 2 次乘坐车号相同的列车或车厢", 15,
            MaxExperience: 40,
            NarrativeNote: "我们好像在哪见过",
            Progress: (trips, reviews, today, context) => P(MaxSameRollingStockNumberCount(trips), 2),
            Tier: new(
                trips => Math.Max(0, MaxSameRollingStockNumberCount(trips) - 2),
                d => 3 * d, AdditionalCount: true),
            ChangeNote: new("同一车号乘坐 11 次", "重复次数越多，经验越高（线性递增）"),
            Trigger: i => FirstSameRollingStockNumberCompletion(i.Trips, 2)),
        new("homophoneStations", FunJourneys, "hearing", "晦涩莫测",
            "在 30 天内先后到访 2 座拼音名（不含声调）相同的车站", 15,
            MaxExperience: 40,
            Note: "若到访过多组，以间隔时间最短的一次计入；两站直达再 +5 点，总上限 40 点",
            NarrativeNote: "季姬寂，集鸡，鸡即棘鸡。棘鸡饥叽，季姬及箕稷济鸡……",
            Progress: (trips, reviews, today, context) => P(HomophoneStationD(trips), 9),
            MaxProgress: (trips, oneStoneConditions) => M(HomophoneStationD(trips), 9),
            Requirements: trips => StationPairRequirements(trips, MatchHomophoneStationPair),
            Tier: new(trips => HomophoneStationD(trips), d => 3 * d, AdditionalCount: true),
            Bonus: trips => StationPairDirectBonus(trips, MatchHomophoneStationPair),
            ChangeNote: new("两次到访间隔不超过 2 小时 40 分钟",
                "阶梯式：间隔越短经验越高，两站直达再 +5 点，最高 40 点"),
            Trigger: i => FirstStationPairCompletion(i.Trips, MatchHomophoneStationPair)),
        new("lookalikeStations", FunJourneys, "wrong_location_outlined", "谬以千里",
            "在 30 天内先后到访 2 座专名不易区分且相距较远的车站", 15,
            MaxExperience: 40,
            Note: "至少一座站名中没有对应行政区区划级别或所属地，两站所指地区专名相同但位于不同省；" +
                "若到访过多组，以间隔时间最短的一次计入；两站直达再 +5 点，总上限 40 点",
            NarrativeNote: "看清楚终到站再买票",
            Progress: (trips, reviews, today, context) => P(LookalikeStationD(trips), 9),
            MaxProgress: (trips, oneStoneConditions) => M(LookalikeStationD(trips), 9),
            Requirements: trips => StationPairRequirements(trips, MatchLookalikeStationPair),
            Tier: new(trips => LookalikeStationD(trips), d => 3 * d, AdditionalCount: true),
            Bonus: trips => StationPairDirectBonus(trips, MatchLookalikeStationPair),
            ChangeNote: new("两次到访间隔不超过 1 天 2 小时 40 分钟",
                "阶梯式：间隔越短经验越高，两站直达再 +5 点，最高 40 点"),
            Trigger: i => FirstStationPairCompletion(i.Trips, MatchLookalikeStationPair)),
    ];

    /// <summary>多行程型成就的证据提供者。单趟/阈值型成就直接复用触发行程，
    /// 候选集合型成就复用 Requirements 里已算出的行程，只有这里列出的才需要额外收集。</summary>
    private static readonly IReadOnlyDictionary<string,
        Func<List<PublicTrip>, IReadOnlyList<AchievementTripHighlight>>> HighlightProviders =
        new Dictionary<string, Func<List<PublicTrip>, IReadOnlyList<AchievementTripHighlight>>>(
            StringComparer.Ordinal)
        {
            ["sevenDayStreak"] = DayStreakHighlights,
            ["thirtyDayStreak"] = DayStreakHighlights,
            ["hundredTickets"] = trips => FirstNHighlights(trips, 100),
            ["thousandTickets"] = trips => FirstNHighlights(trips, 1000),
            ["cornerSeat"] = trips => SeatRowHighlights(trips, 'F'),
            ["overlookedSeat"] = trips => SeatRowHighlights(trips, 'B'),
            ["tenNumericTrains"] = SlowPassengerHighlights,
            ["multipleChoices"] = RouteTrainHighlights,
            ["substituteSeats"] = SubstituteSeatHighlights,
            ["cardinalStations"] = CardinalStationHighlights,
            ["wealthyTraveler"] = ThirtyDaySpendingHighlights,
            ["fourThousandKmInDay"] = Rolling24HourHighlights,
            ["hundredDeparturesFromStation"] = trips => StationDepartureHighlights(trips, 100),
            ["multipleLocomotives"] = MultipleLocomotiveHighlights,
            ["relayLocomotives"] = RelayLocomotiveHighlights,
            ["luxuryStreak2"] = LuxuryStreakHighlights,
            ["mismatchedModel"] = MismatchedModelHighlights,
            ["dejaVu"] = RepeatedTripHighlights,
            ["unnecessaryExtra"] = SameTrainChainHighlights,
            ["slowChain"] = SlowChainHighlights,
            ["thousandRivers"] = OvernightStreakHighlights,
            ["drippingStone"] = RedemptionHighlights,
            ["spendsLikeWater"] = SpendHighlights,
        };

    private static readonly ConditionalWeakTable<List<PublicTrip>,
        ConcurrentDictionary<string, IReadOnlyList<AchievementTripHighlight>>> HighlightCache = new();

    private static IReadOnlyList<AchievementTripHighlight>? CustomHighlights(
        AchievementDefinition definition,
        List<PublicTrip> trips)
    {
        var provider = definition.Highlights
            ?? (HighlightProviders.TryGetValue(definition.Id, out var mapped) ? mapped : null);
        if (provider is null) return null;
        var cache = HighlightCache.GetValue(trips, _ =>
            new ConcurrentDictionary<string, IReadOnlyList<AchievementTripHighlight>>(
                StringComparer.Ordinal));
        return cache.GetOrAdd(definition.Id, _ => provider(trips) ?? []);
    }



    // 26w51 成就规格的详细分类标签：成就页在各分类下按取得条件类型筛选。
    // 隐藏成就统一归「隐藏成就」，不在此表。
    private static readonly IReadOnlyDictionary<string, string> AchievementCategoryTags =
        new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["freeMeal"] = "车次席位",
            ["allTrainCategories"] = "车次席位",
            ["overnightSeat"] = "耐力挑战",
            ["tightTransfer"] = "中转换乘",
            ["wellPreparedTransfer"] = "中转换乘",
            ["twinInterchange"] = "中转换乘",
            ["sevenDayStreak"] = "行程记录",
            ["thirtyDayStreak"] = "行程记录",
            ["duration24Hours"] = "乘车时长",
            ["duration48Hours"] = "乘车时长",
            ["duration72Hours"] = "乘车时长",
            ["all25Series"] = "机辆型号",
            ["allEmuSeries"] = "动车型号",
            ["allSeatTypes"] = "车次席位",
            ["noSeat12Hours"] = "耐力挑战",
            ["sweatLikeRain"] = "耐力挑战",
            ["hundredTickets"] = "行程记录",
            ["midnightBoarding"] = "耐力挑战",
            ["wallFacingSeat"] = "车次席位",
            ["cornerSeat"] = "车次席位",
            ["overlookedSeat"] = "车次席位",
            ["hundredStations"] = "行程记录",
            ["thousandKilometers"] = "乘车里程",
            ["fourThousandKmJourney"] = "乘车里程",
            ["airRail"] = "车站乘降",
            ["acrossTheRealm"] = "车站乘降",
            ["railFerry"] = "区间经由",
            ["railwayWorkerPassenger"] = "车次席位",
            ["verticalChina"] = "车站乘降",
            ["horizontalChina"] = "车站乘降",
            ["eastRedSunRises"] = "车站乘降",
            ["highSpeedExperiment"] = "旅行速度",
            ["slowCrawl"] = "旅行速度",
            ["slowerThanCycling"] = "旅行速度",
            ["fleetingMoment"] = "车次席位",
            ["borderPorts"] = "车站乘降",
            ["singleBikeBorder"] = "区间经由",
            ["travelerAbroad"] = "区间经由",
            ["skyAndSea"] = "车站乘降",
            ["greatWallExpress"] = "动车型号",
            ["qinlingPassage"] = "区间经由",
            ["tunnelCollection"] = "区间经由",
            ["lonelyPlanet"] = "区间经由",
            ["aboveTheClouds"] = "区间经由",
            ["missedEra"] = "区间经由",
            ["hundredThousandKilometers"] = "乘车里程",
            ["fTrain"] = "车次席位",
            ["axleOverheat"] = "动车型号",
            ["permanentMagnetPower"] = "动车型号",
            ["advantageIsMine"] = "车站乘降",
            ["thousandMilesToSea"] = "车站乘降",
            ["platformSubsidence"] = "车站乘降",
            ["gobiThunder"] = "车站乘降",
            ["lanxiVisit"] = "车站乘降",
            ["archaeologyTeam"] = "行程记录",
            ["sevenExperienceTiers"] = "成就收集",
            ["strategist"] = "车站乘降",
            ["eveOfTheStorm"] = "乘车日期",
            ["complexPath"] = "区间经由",
            ["repeatTrainTen"] = "车次席位",
            ["tenNumericTrains"] = "车次席位",
            ["overnightSleeper"] = "车次席位",
            ["tripleTransfer"] = "中转换乘",
            ["fourFamousNorths"] = "车站乘降",
            ["youthPriceless"] = "耐力挑战",
            ["zeroDisplacement"] = "车次席位",
            ["dreamPath"] = "机辆型号",
            ["commuterSpecial"] = "车次席位",
            ["grandSlam"] = "车次席位",
            ["storedUpReward"] = "购票出票",
            ["drippingStone"] = "购票出票",
            ["soundSleep"] = "车次席位",
            ["shortLuxurySleeper"] = "车次席位",
            ["soloCompartment"] = "车次席位",
            ["spontaneousTrip"] = "车次席位",
            ["redFootprints"] = "区间经由",
            ["icyWorld"] = "车站乘降",
            ["unnecessaryExtra"] = "购票出票",
            ["blessChina"] = "乘车日期",
            ["newYearsEve"] = "乘车日期",
            ["specialGift"] = "乘车日期",
            ["monotonousTrainNumber"] = "车次席位",
            ["snowWelcomesSpring"] = "动车型号",
            ["moistensJiangnan"] = "动车型号",
            ["lkjEquippedEmu"] = "动车型号",
            ["facingTheWorld"] = "动车型号",
            ["revivalPrototype"] = "动车型号",
            ["vibrantJourney"] = "动车型号",
            ["dreamExpress"] = "动车型号",
            ["multipleChoices"] = "车次席位",
            ["publicDisplayOfAffection"] = "乘车日期",
            ["farsighted"] = "车次席位",
            ["extraCarriage"] = "车次席位",
            ["substituteSeats"] = "车次席位",
            ["oneYuanJourney"] = "购票出票",
            ["cardinalStations"] = "车站乘降",
            ["ancientLetters"] = "车次席位",
            ["miniTurnaround"] = "乘车时长",
            ["verticalSleeper"] = "动车型号",
            ["unpredictableWorld"] = "动车型号",
            ["fireIncident"] = "动车型号",
            ["railwayTrailblazer"] = "动车型号",
            ["modestAppetite"] = "乘车里程",
            ["whatAgeIsThis"] = "机辆型号",
            ["centuryMeterGauge"] = "区间经由",
            ["dieselMetro"] = "区间经由",
            ["vowAtQinling"] = "乘车日期",
            ["differentRoutesSameDestination"] = "区间经由",
            ["fourOfAKind"] = "偶然事件",
            ["allAlone"] = "偶然事件",
            ["dejaVu"] = "偶然事件",
            ["traverseOneRegion"] = "乘车里程",
            ["halfTheRealm"] = "乘车里程",
            ["centuryDreamFulfilled"] = "乘车里程",
            ["moonPhases"] = "乘车时长",
            ["seasonsChange"] = "乘车时长",
            ["spendsLikeWater"] = "购票出票",
            ["wealthyTraveler"] = "购票出票",
            ["meritAndHonor"] = "机辆型号",
            ["powerHouse"] = "机辆型号",
            ["firstTrip"] = "行程记录",
            ["thousandTickets"] = "行程记录",
            ["fiftyThousandSpending"] = "购票出票",
            ["reviewedTrainNumbers"] = "评论回复",
            ["reviewReplies500"] = "评论回复",
            ["fourThousandKmInDay"] = "乘车里程",
            ["hundredDeparturesFromStation"] = "行程记录",
            ["multipleLocomotives"] = "偶然事件",
            ["relayLocomotives"] = "偶然事件",
            ["snowBlockingBlueGate"] = "乘车日期",
            ["fourExtremes"] = "车站乘降",
            ["starrySky"] = "车站乘降",
            ["remoteWilderness"] = "车站乘降",
            ["deadEnd"] = "车站乘降",
            ["goddessYangtzeBridges"] = "区间经由",
            ["muddyWavesSweepSky"] = "区间经由",
            ["mistyVastWaters"] = "区间经由",
            ["oneStoneThreeBirds"] = "成就收集",
            ["unknownTerritory"] = "成就收集",
            ["careerRecord"] = "成就收集",
            ["luxuryStreak2"] = "车次席位",
            ["friendshipForever"] = "机辆型号",
            ["peakAttainment"] = "成就收集",
            ["lightningSpeed"] = "动车型号",
            ["misnomer"] = "动车型号",
            ["learnFromForeigners"] = "动车型号",
            ["settingSun"] = "机辆型号",
            ["royalProgress"] = "机辆型号",
            ["stackedStations"] = "车站乘降",
            ["sixDragons"] = "区间经由",
            ["twinChaoyang"] = "区间经由",
            ["bowDownPunishment"] = "区间经由",
            ["wildThursday"] = "车次席位",
            ["neverForget"] = "乘车日期",
            ["heterogeneousCoupling"] = "偶然事件",
            ["ironWheel"] = "区间经由",
            ["quasiHighSpeedLoco"] = "机辆型号",
            ["shuntingPower"] = "机辆型号",
            ["ampleCapacity"] = "车站乘降",
            ["compactStation"] = "车站乘降",
            ["singleIslandPlatform"] = "车站乘降",
            ["tunnelPlatform"] = "车站乘降",
            ["yangliandiBridge"] = "区间经由",
            ["highSpeedCorridors"] = "区间经由",
            ["slowChain"] = "乘车里程",
            ["thousandRivers"] = "耐力挑战",
            ["danmakuReady"] = "偶然事件",
            ["royalJourney"] = "偶然事件",
            ["secondClassRows"] = "车次席位",
            ["hundredYears"] = "区间经由",
            ["mismatchedModel"] = "偶然事件",
            ["passengerDepotBrands"] = "车次席位",
            ["localRailways"] = "车次席位",
            ["scenicStations"] = "车站乘降",
            ["happyPlanet"] = "车站乘降",
            ["sameCarNumber"] = "偶然事件",
            ["exactRepeat"] = "偶然事件",
            ["flashShift"] = "乘车里程",
            ["arduousJourney"] = "旅行速度",
            ["imposingPresence"] = "车次席位",
            ["daytimeComet"] = "机辆型号",
            ["rainbowStations"] = "车站乘降",
            ["myriadChanges"] = "车站乘降",
            ["preciousLand"] = "购票出票",
            ["misattributedCar"] = "车次席位",
            ["escapedDisplay"] = "偶然事件",
            ["exactMileage"] = "车次席位",
            ["diningCarSubstitute"] = "车次席位",
            ["redSunRising"] = "乘车日期",
            ["homophoneStations"] = "偶然事件",
            ["lookalikeStations"] = "偶然事件",
        };

    private const string HiddenCategoryTag = "隐藏成就";

    private static string CategoryTagFor(AchievementDefinition definition) =>
        definition.Hidden ? HiddenCategoryTag : AchievementCategoryTags[definition.Id];

    private static readonly IReadOnlyDictionary<string, AchievementDefinition> DefinitionById =
        BuildDefinitionIndex();

    public sealed record AchievementMetadata(
        string Id,
        string Icon,
        string Title,
        string Description,
        int Experience,
        bool Hidden);

    public static bool TryGetAchievementMetadata(string id, out AchievementMetadata metadata)
    {
        if (DefinitionById.TryGetValue(id, out var definition))
        {
            metadata = new AchievementMetadata(
                definition.Id,
                definition.Icon,
                definition.Title,
                definition.Description,
                definition.Experience,
                definition.Hidden);
            return true;
        }
        metadata = null!;
        return false;
    }

    private static IReadOnlyDictionary<string, AchievementDefinition> BuildDefinitionIndex()
    {
        var index = new Dictionary<string, AchievementDefinition>(StringComparer.Ordinal);
        foreach (var definition in Definitions)
        {
            if (!index.TryAdd(definition.Id, definition))
                throw new InvalidOperationException($"Achievement definition {definition.Id} is duplicated.");
        }
        if (Definitions.Select(definition => definition.Icon).Distinct(StringComparer.Ordinal).Count() != Definitions.Count)
            throw new InvalidOperationException("Achievement icon mapping contains duplicate icons.");
        return index;
    }

    private static readonly IReadOnlySet<string> RegularAchievementIdSet =
        Definitions.Where(definition => !definition.Hidden)
            .Select(definition => definition.Id)
            .ToHashSet(StringComparer.Ordinal);

    public static IReadOnlySet<string> RegularAchievementIds =>
        RegularAchievementIdSet;

    public static bool IsHiddenAchievement(string id) => IsHidden(id);

    /// <summary>未取得时整张卡片都不下发（普通隐藏成就仍会显示「？？？」）。</summary>
    public static bool IsHiddenWhenLocked(string id) =>
        DefinitionById.TryGetValue(id, out var definition) && definition.HideWhenLocked;

    /// <summary>该成就的经验是否随进度变化（分阶加成或附加条件加成）。
    /// 解锁行程页据此决定要不要按经验排行。</summary>
    public static bool HasExperienceVariation(string id) =>
        DefinitionById.TryGetValue(id, out var definition) &&
        (definition.Tier is not null || definition.Bonus is not null);

    /// <summary>第 target 条评价绑定的行程 ID：达成要求的那条评价；换乘评价取第一程。</summary>
    private static long? ReviewCompletionTripId(List<AchievementReview> reviews, int target) =>
        reviews.Count >= target ? reviews[target - 1].TripId : null;

    /// <summary>第 target 条回复所属评价绑定的行程 ID：跨过门槛的那条回复。</summary>
    private static long? ReactionCompletionTripId(
        List<AchievementReaction> reactions, int target) =>
        reactions.Count >= target ? reactions[target - 1].TripId : null;

    public static IReadOnlyList<AchievementEvaluation> Evaluate(
        IEnumerable<PublicTrip> sourceTrips,
        IEnumerable<AchievementReview>? sourceReviews = null,
        AchievementContext? context = null,
        DateTime? now = null,
        // 最高分行程要按前缀二分，个人成就页等高频调用默认不算；只有落库重算时开启。
        bool computePeakTrip = false,
        IEnumerable<AchievementReaction>? sourceReactions = null)
    {
        var trips = sourceTrips
            .Where(trip => trip.IsRailTrip)
            .OrderBy(trip => trip.DepartureTime ?? trip.CreatedAt)
            .ThenBy(trip => trip.TicketId)
            .ToList();
        // 评价类成就取「跨过门槛的那条评价/回复」绑定的行程，因此输入必须是时间序；
        // 调用方没排好时在这里兜底。
        var reviews = (sourceReviews ?? [])
            .OrderBy(review => review.CreatedAt)
            .ThenBy(review => review.Id)
            .ToList();
        var reactions = (sourceReactions ?? [])
            .OrderBy(reaction => reaction.CreatedAt)
            .ThenBy(reaction => reaction.ReviewId)
            .ToList();
        var latestTrip = trips.Count > 0 ? trips[^1] : null;
        var today = (now ?? DateTime.Now).Date;
        var input = new AchievementTriggerInput(trips, reviews, reactions, context, latestTrip);
        var values = Definitions
            .Select(definition => new AchievementEvaluation(
                definition.Id,
                definition.Category,
                definition.Icon,
                definition.Title,
                definition.Description,
                definition.Trigger?.Invoke(input)?.TicketId
                    ?? definition.TripIdTrigger?.Invoke(input))
            {
                CategoryTag = CategoryTagFor(definition)
            })
            .ToList();

        var aggregateIds = new HashSet<string>(
            [
                "oneStoneThreeBirds", "unknownTerritory", "careerRecord", "nonOrdinary",
                "reviewReplies500", "reviewReplies10000", "nineHeavens",
                "sevenExperienceTiers"
            ],
            StringComparer.Ordinal);
        // 不霁何虹：七种初始经验档位各至少有一项成就已取得。取各档最早触发
        // 行程中最晚的一条作为解锁行程；必须在 careerRecord 之前算好。
        var sevenExperienceTiersIndex = values.FindIndex(item => item.Id == "sevenExperienceTiers");
        var coveredTiers = 0;
        var tierTriggers = new List<long>();
        foreach (var tier in ExperienceTiers)
        {
            var tierTriggerIds = values
                .Where(item => item.TriggerTripId.HasValue && DefinitionFor(item.Id).Experience == tier)
                .Select(item => item.TriggerTripId!.Value)
                .ToList();
            if (tierTriggerIds.Count == 0) continue;
            if (EarliestTrigger(tierTriggerIds, trips) is not long earliestTierTrigger) continue;
            coveredTiers++;
            tierTriggers.Add(earliestTierTrigger);
        }
        if (coveredTiers == ExperienceTiers.Length)
        {
            values[sevenExperienceTiersIndex] = values[sevenExperienceTiersIndex] with
            {
                TriggerTripId = LatestTrigger(tierTriggers, trips)
            };
        }

        var oneStoneIndex = values.FindIndex(item => item.Id == "oneStoneThreeBirds");
        var oneStoneGroups = values
            .Where(item => !aggregateIds.Contains(item.Id) && item.TriggerTripId.HasValue)
            .GroupBy(item => item.TriggerTripId!.Value)
            .Where(group => group.Count() >= 3)
            .Select(group => (TripId: group.Key, Count: group.Count()))
            .OrderBy(group => trips.FindIndex(trip => trip.TicketId == group.TripId))
            .ToList();
        var oneStoneConditions = oneStoneGroups.Count == 0 ? 0 : oneStoneGroups[0].Count;
        if (oneStoneGroups.Count > 0)
            values[oneStoneIndex] = values[oneStoneIndex] with { TriggerTripId = oneStoneGroups[0].TripId };

        // 登峰造极：至少 3 个分阶成就的经验已经封顶，取第 3 个到顶的解锁行程。
        var peakIndex = values.FindIndex(item => item.Id == "peakAttainment");
        var maxedTierTriggers = values
            .Where(item => item.Id != "peakAttainment" && item.TriggerTripId.HasValue &&
                DefinitionFor(item.Id).Tier is not null &&
                DefinitionFor(item.Id).MaxExperience is int peakMaximum &&
                ExperienceFor(DefinitionFor(item.Id), true, trips) >= peakMaximum)
            .Select(item => item.TriggerTripId!.Value)
            .Distinct()
            .OrderBy(id => trips.FindIndex(trip => trip.TicketId == id))
            .ToList();
        var peakMaxedCount = maxedTierTriggers.Count;
        if (peakMaxedCount >= 3)
            values[peakIndex] = values[peakIndex] with { TriggerTripId = maxedTierTriggers[2] };

        var hiddenTriggers = values
            .Where(item => item.Id != "unknownTerritory" && IsHidden(item.Id) &&
                !DefinitionFor(item.Id).ExcludeFromUnknownTerritory && item.TriggerTripId.HasValue)
            .Select(item => item.TriggerTripId!.Value)
            .ToList();
        if (hiddenTriggers.Count > 0)
        {
            var unknownIndex = values.FindIndex(item => item.Id == "unknownTerritory");
            values[unknownIndex] = values[unknownIndex] with
            {
                TriggerTripId = EarliestTrigger(hiddenTriggers, trips)
            };
        }

        // 九重天外：除本项外的隐藏成就累计取得 9 项，取第 9 项解锁的那趟行程。
        var nineHeavensIndex = values.FindIndex(item => item.Id == "nineHeavens");
        var otherHiddenTriggers = values
            .Where(item => item.Id != "nineHeavens" && IsHidden(item.Id) && item.TriggerTripId.HasValue)
            .Select(item => item.TriggerTripId!.Value)
            .Distinct()
            .OrderBy(id => trips.FindIndex(trip => trip.TicketId == id))
            .ToList();
        if (otherHiddenTriggers.Count >= 9)
            values[nineHeavensIndex] = values[nineHeavensIndex] with
            {
                TriggerTripId = otherHiddenTriggers[8]
            };
        var hiddenAchievementCount = values.Count(item =>
            item.Id != "nineHeavens" && IsHidden(item.Id) && item.TriggerTripId.HasValue);

        var regularOthers = values
            .Where(item => item.Id != "careerRecord" && !IsHidden(item.Id))
            .ToList();
        if (regularOthers.All(item => item.TriggerTripId.HasValue))
        {
            var careerIndex = values.FindIndex(item => item.Id == "careerRecord");
            values[careerIndex] = values[careerIndex] with
            {
                TriggerTripId = LatestTrigger(
                    regularOthers.Select(item => item.TriggerTripId!.Value),
                    trips)
            };
        }

        var allOthers = values.Where(item => item.Id != "nonOrdinary").ToList();
        if (allOthers.All(item => item.TriggerTripId.HasValue))
        {
            var nonOrdinaryIndex = values.FindIndex(item => item.Id == "nonOrdinary");
            values[nonOrdinaryIndex] = values[nonOrdinaryIndex] with
            {
                TriggerTripId = LatestTrigger(
                    allOthers.Select(item => item.TriggerTripId!.Value),
                    trips)
            };
        }

        return values
            .Select(item =>
            {
                var definition = DefinitionFor(item.Id);
                var progress = item.Id switch
                {
                    "sevenExperienceTiers" => P(coveredTiers, ExperienceTiers.Length),
                    "nineHeavens" => P(hiddenAchievementCount, 9),
                    "oneStoneThreeBirds" => P(oneStoneConditions, 3),
                    "peakAttainment" => P(peakMaxedCount, 3),
                    _ => definition.Progress?.Invoke(trips, reviews, today, context)
                };
                var requirements = definition.Hidden
                    ? null
                    : definition.Requirements?.Invoke(trips);
                // 候选集合型成就有自己的 requirements 清单，不再重复一份行程清单。
                var highlights = definition.Hidden || requirements is not null
                    ? null
                    : CustomHighlights(definition, trips) is { Count: > 0 } customHighlights
                        ? customHighlights
                        : null;
                var maxProgress = definition.MaxProgress?.Invoke(
                    trips,
                    item.Id == "oneStoneThreeBirds" ? oneStoneConditions : 0);
                var experience = ExperienceFor(
                    definition,
                    item.TriggerTripId.HasValue,
                    trips,
                    item.Id == "oneStoneThreeBirds" ? Math.Max(0, oneStoneConditions - 3) : null);
                return item with
                {
                    Progress = progress,
                    MaxProgress = maxProgress,
                    Requirements = requirements,
                    Highlights = highlights,
                    Experience = experience,
                    BaseExperience = definition.Experience,
                    MaxExperienceReached = item.TriggerTripId.HasValue &&
                        definition.MaxExperience is int maximum &&
                        experience >= maximum,
                    PeakTripId = computePeakTrip
                        ? PeakTripIdFor(definition, trips, item.TriggerTripId)
                        : item.TriggerTripId,
                    Hidden = definition.Hidden,
                    Note = NoteWithExperienceChange(definition),
                    NarrativeNote = definition.NarrativeNote
                };
            })
            .OrderBy(item => DefinitionFor(item.Id).Hidden)
            .ThenByDescending(item => item.TriggerTripId.HasValue)
            .ToList();
    }

    /// <summary>取得当前最高经验的行程。经验对行程前缀单调不减，所以二分找第一个
    /// 达到最终经验的前缀；固定经验成就、以及「一石三鸟」这类依赖其他成就触发结果的
    /// 聚合成就直接返回解锁行程。</summary>
    private static long? PeakTripIdFor(
        AchievementDefinition definition,
        List<PublicTrip> trips,
        long? triggerTripId)
    {
        if (triggerTripId is null) return null;
        if (definition.Tier is null && definition.Bonus is null) return triggerTripId;
        if (definition.Id == "oneStoneThreeBirds") return triggerTripId;
        var unlockIndex = trips.FindIndex(trip => trip.TicketId == triggerTripId);
        if (unlockIndex < 0) return triggerTripId;
        var finalExperience = ExperienceFor(definition, true, trips);
        if (finalExperience <= definition.Experience) return triggerTripId;
        var low = unlockIndex;
        var high = trips.Count - 1;
        while (low < high)
        {
            var mid = (low + high) / 2;
            var prefix = trips.GetRange(0, mid + 1);
            var experience = ExperienceFor(definition, mid >= unlockIndex, prefix);
            if (experience >= finalExperience) high = mid;
            else low = mid + 1;
        }
        return trips[low].TicketId;
    }

    private static AchievementDefinition DefinitionFor(string id) => DefinitionById[id];

    private static bool IsHidden(string id) =>
        DefinitionById.TryGetValue(id, out var definition) && definition.Hidden;

    private static long? EarliestTrigger(IEnumerable<long> triggerIds, List<PublicTrip> trips)
    {
        var tripOrder = trips
            .Select((trip, index) => (trip.TicketId, index))
            .ToDictionary(item => item.TicketId, item => item.index);
        return triggerIds
            .OrderBy(id => tripOrder.GetValueOrDefault(id, int.MaxValue))
            .Cast<long?>()
            .FirstOrDefault();
    }

    private static long? LatestTrigger(IEnumerable<long> triggerIds, List<PublicTrip> trips)
    {
        var tripOrder = trips
            .Select((trip, index) => (trip.TicketId, index))
            .ToDictionary(item => item.TicketId, item => item.index);
        return triggerIds
            .OrderByDescending(id => tripOrder.GetValueOrDefault(id, -1))
            .Cast<long?>()
            .FirstOrDefault();
    }

    private static int ExperienceFor(
        AchievementDefinition definition,
        bool unlocked,
        List<PublicTrip> trips,
        double? tierOverride = null)
    {
        if (!unlocked) return definition.Experience;
        var experience = definition.Experience;
        var bonus = 0;
        if (definition.Tier is { } tier)
        {
            var raw = tierOverride ?? tier.Measure(trips);
            var point = tier.AdditionalCount
                ? Math.Clamp(Math.Floor(raw), 0, 9)
                : TierPercentBucket(Math.Floor(raw));
            var value = tier.Formula(point);
            bonus = double.IsFinite(value)
                ? (int)(Math.Max(0, Math.Floor(value / 5) * 5))
                : 0;
        }
        if (definition.Bonus is { } extra)
        {
            bonus += extra(trips);
        }
        experience += bonus;
        return definition.MaxExperience is int maximum
            ? Math.Min(experience, maximum)
            : experience;
    }

    /// <summary>进度百分比向下取整后所在的档位左端点。</summary>
    private static double TierPercentBucket(double percent)
    {
        var bucket = 0d;
        foreach (var boundary in PercentTierBoundaries)
            if (percent >= boundary) bucket = boundary;
        return bucket;
    }

    private static double Percent(double value, double total) =>
        total <= 0 ? 0 : Math.Max(0, value) * 100 / total;

    /// <summary>同名区段（同一座桥的不同线路）只算一座。</summary>
    private static int DistinctSectionNameCount(IReadOnlyList<RailwaySection> sections) =>
        sections.Select(section => section.Name).Distinct(StringComparer.Ordinal).Count();

    private static int TwinInterchangeCount(List<PublicTrip> trips)
    {
        var visits = StationVisits(trips);
        var count = 0;
        foreach (var pair in TwinInterchangePairs)
        {
            var targets = new HashSet<string>(
                [NormalizedStation(pair.Rail), NormalizedStation(pair.Intercity)],
                StringComparer.Ordinal);
            string Other(string target) => targets.First(station => station != target);
            var latest = new Dictionary<string, StationVisit>(StringComparer.Ordinal);
            foreach (var visit in visits)
            {
                if (!targets.Contains(visit.Station)) continue;
                latest[visit.Station] = visit;
                if (!latest.TryGetValue(Other(visit.Station), out var otherVisit)) continue;
                if (visit.Time - otherVisit.Time > TimeSpan.FromHours(1)) continue;
                count++;
                break;
            }
        }
        return count;
    }

    private static bool SameTrainNumber(PublicTrip first, PublicTrip second) =>
        string.Equals(
            first.TrainNumber.Trim(),
            second.TrainNumber.Trim(),
            StringComparison.OrdinalIgnoreCase);

    private static double TightestTransferMinutes(List<PublicTrip> trips)
    {
        var arrivals = ArrivalsByStation(trips);
        var tightest = 10d;
        for (var outgoingIndex = 0; outgoingIndex < trips.Count; outgoingIndex++)
        {
            var outgoing = trips[outgoingIndex];
            var station = NormalizedStation(outgoing.FromStation);
            if (station.Length == 0 || !arrivals.TryGetValue(station, out var list)) continue;
            var departure = Departure(outgoing);
            var index = LastArrivalAtOrBefore(list, departure);
            while (index >= 0 && list[index].Index >= outgoingIndex) index--;
            if (index < 0) continue;
            // 同车换座不是换乘：到达与出发必须是不同车次。
            if (SameTrainNumber(trips[list[index].Index], outgoing)) continue;
            var minutes = (departure - list[index].Arrival).TotalMinutes;
            if (minutes >= 0 && minutes < tightest) tightest = minutes;
        }
        return tightest;
    }

    /// <summary>按到达站归并到达时刻并排序：换乘类判定只关心同站「最晚一次不晚于发车的到达」。</summary>
    private static Dictionary<string, List<(DateTime Arrival, int Index)>> ArrivalsByStation(
        List<PublicTrip> trips, Func<string, string>? stationKey = null)
    {
        var arrivals = new Dictionary<string, List<(DateTime Arrival, int Index)>>(StringComparer.Ordinal);
        for (var index = 0; index < trips.Count; index++)
        {
            if (trips[index].ArrivalTime is not { } arrival) continue;
            var station = NormalizedStation(trips[index].ToStation);
            if (stationKey is not null) station = stationKey(station);
            if (station.Length == 0) continue;
            if (!arrivals.TryGetValue(station, out var list))
                arrivals[station] = list = [];
            list.Add((arrival, index));
        }
        foreach (var list in arrivals.Values)
            list.Sort((left, right) => left.Arrival.CompareTo(right.Arrival));
        return arrivals;
    }

    private static int LastArrivalAtOrBefore(
        List<(DateTime Arrival, int Index)> arrivals, DateTime time)
    {
        var low = 0;
        var high = arrivals.Count - 1;
        var result = -1;
        while (low <= high)
        {
            var middle = low + (high - low) / 2;
            if (arrivals[middle].Arrival <= time)
            {
                result = middle;
                low = middle + 1;
            }
            else
            {
                high = middle - 1;
            }
        }
        return result;
    }

    private static double ShortestTripMinutes(List<PublicTrip> trips) =>
        trips.Select(trip => ValidDuration(trip).TotalMinutes)
            .Where(minutes => minutes > 0)
            .DefaultIfEmpty(10)
            .Min();

    /// <summary>符合条件的最短里程；没有符合条件的行程时返回 <paramref name="fallback"/>。</summary>
    private static double MinTripMileage(
        List<PublicTrip> trips, Func<PublicTrip, bool> predicate, double fallback)
    {
        var values = trips.Where(predicate).Select(trip => trip.MileageKm).Where(km => km > 0).ToList();
        return values.Count == 0 ? fallback : values.Min();
    }

    private static int SubstituteSeatCount(List<PublicTrip> trips) =>
        trips.Count(trip => IsSubstituteSeat(trip.SeatType));

    /// <summary>「象塔一隅」「左右为难」的进度：两个限制（至少 10 次、占二等座行程 1/3 以上）
    /// 取更严的那个作为目标次数，当前值就是落座该排的次数。无座与不对号入座没有座位号，不计入分母。</summary>
    private static AchievementProgress SeatRowProgress(List<PublicTrip> trips, char row)
    {
        var secondClass = 0;
        var matching = 0;
        foreach (var trip in trips)
        {
            if (!CountsTowardSeatRow(trip)) continue;
            secondClass++;
            if (SeatRow(trip.SeatNumber) == row) matching++;
        }
        var target = Math.Max(10, (int)Math.Ceiling(secondClass / 3.0));
        return P(matching, target);
    }

    /// <summary>「厚积薄发」的附加进度数：兑换里程超出 50 公里的部分每 50 公里计 1，取单张票的最大值。</summary>
    private static double StoredUpRewardProgress(List<PublicTrip> trips)
    {
        var mileage = MaxStoredUpRewardMileage(trips);
        return mileage <= 50 ? 0 : Math.Floor((mileage - 50) / 50);
    }

    private static double MaxStoredUpRewardMileage(List<PublicTrip> trips) =>
        trips.Where(UnlocksStoredUpReward)
            .Select(trip => trip.MileageKm)
            .DefaultIfEmpty(0)
            .Max();

    private static int EarliestDepartureYear(List<PublicTrip> trips) =>
        trips.Select(trip => Departure(trip).Year).DefaultIfEmpty(DateTime.Now.Year).Min();

    /// <summary>同类车站/区间按「每日完成量」折算的附加进度数：floor(上限天数 / 实际天数)。</summary>
    private static double StationPairPerDayCount(
        List<PublicTrip> trips, string first, string second, double perDay)
    {
        var days = ShortestStationPairWindowDays(trips, first, second);
        return days <= 0 ? 9 : Math.Min(9, Math.Floor(perDay / days));
    }

    private static double DailyWindowBonus(double days) => 4 * (days + 1);

    private static double FourExtremesPerDayCount(List<PublicTrip> trips)
    {
        var days = ShortestFourExtremesWindowDays(trips);
        return days <= 0 ? 9 : Math.Floor(60 / days);
    }

    /// <summary>「飞云之上」：行经过的海拔 3000 米以上区间数（按区间名去重）。</summary>
    private static int HighAltitudeSectionCount(IEnumerable<PublicTrip> trips)
    {
        var covered = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in trips)
            foreach (var segment in RouteSegments(trip))
                foreach (var section in HighAltitudeSections)
                    if (IntersectsRouteSection(segment, section)) covered.Add(section.Name);
        return covered.Count;
    }

    /// <summary>「生不逢时」：行经过的降标线路数（按区间名去重，走法与区间有交集即可）。</summary>
    private static int DowngradedSectionCount(IEnumerable<PublicTrip> trips)
    {
        var available = AvailableSections(DowngradedSections);
        var covered = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in trips)
            foreach (var segment in RouteSegments(trip))
                foreach (var section in available)
                    if (IntersectsRouteSection(segment, section)) covered.Add(section.Name);
        return covered.Count;
    }

    /// <summary>「六龙回日」：行经过的大坡度区间数（按区间名去重，有交集即可）。</summary>
    private static int SteepGradeSectionCount(IEnumerable<PublicTrip> trips)
    {
        var available = AvailableSections(SteepGradeSections);
        var covered = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in trips)
            foreach (var segment in RouteSegments(trip))
                foreach (var section in available)
                    if (IntersectsRouteSection(segment, section)) covered.Add(section.Name);
        return covered.Count;
    }

    /// <summary>整段行经某个区间（用合并后的 RouteSpans 判定）。</summary>
    private static bool TripCoversSection(PublicTrip trip, RailwaySection section) =>
        RouteSpans(trip).Any(segment => CoversRouteSection(segment, section));

    /// <summary>「风驰电掣」的两项附加条件，每项 5 点，最多 10 点。</summary>
    private static int LightningSpeedBonus(List<PublicTrip> trips)
    {
        var target = new RollingStockTarget("CRH380AL", "2541");
        var section = new RailwaySection("京沪高速线枣庄—蚌埠南", "京沪高速线", "枣庄", "蚌埠南");
        var best = 0;
        foreach (var trip in trips)
        {
            if (!RollingStockMatches(trip.RollingStock, target)) continue;
            var extras = 0;
            if (AverageSpeed(trip) >= 250) extras++;
            if (TripCoversSection(trip, section)) extras++;
            best = Math.Max(best, extras);
        }
        return best * 5;
    }

    private static bool RodeLightningSpeed(List<PublicTrip> trips) =>
        FirstRollingStockMatch(trips, [new("CRH380AL", "2541")]) is not null;

    private static IReadOnlyList<AchievementRequirement> LightningSpeedRequirements(
        List<PublicTrip> trips)
    {
        var target = new RollingStockTarget("CRH380AL", "2541");
        var section = new RailwaySection(
            "京沪高速线枣庄—蚌埠南", "京沪高速线", "枣庄", "蚌埠南");
        return
        [
            new(
                "CRH380AL-2541",
                "CRH380AL-2541 号列车",
                FirstRollingStockMatch(trips, [target])),
            new(
                "lightning-speed-250",
                "均速不低于 250 公里/小时",
                First(trips, trip => RollingStockMatches(trip.RollingStock, target) &&
                    AverageSpeed(trip) >= 250)),
            new(
                "lightning-zaozhuang-bengbu",
                "行经京沪高速线枣庄—蚌埠南",
                First(trips, trip => RollingStockMatches(trip.RollingStock, target) &&
                    TripCoversSection(trip, section)))
        ];
    }

    private static bool RodeWildThursday(List<PublicTrip> trips) => trips.Any(trip =>
        TrainNumberClassifier.Normalize(trip.TrainNumber) == "V550");

    private static IReadOnlyList<AchievementRequirement> WildThursdayRequirements(
        List<PublicTrip> trips) =>
        [
            new(
                "V550",
                "V550 次列车",
                First(trips, trip =>
                    TrainNumberClassifier.Normalize(trip.TrainNumber) == "V550")),
            new(
                "wild-thursday",
                "乘车日或下车日为周四",
                First(trips, trip =>
                    TrainNumberClassifier.Normalize(trip.TrainNumber) == "V550" &&
                    (Departure(trip).DayOfWeek == DayOfWeek.Thursday ||
                     Arrival(trip).DayOfWeek == DayOfWeek.Thursday)))
        ];

    private static IReadOnlyList<AchievementRequirement> GobiThunderRequirements(
        List<PublicTrip> trips) =>
        [
            new(
                "lowpuzhen",
                "低窝铺站",
                FirstStationVisit(trips, ["低窝铺"])),
            new(
                "gobi-train",
                "乘 8921/2/3/4 次（新车次 Z1121/2/3/4）到达",
                First(trips, trip =>
                    NormalizedStation(trip.ToStation) == "低窝铺" &&
                    Regex.IsMatch(
                        trip.TrainNumber.Trim(),
                        @"^(?:892[1-4]|Z112[1-4])$",
                        RegexOptions.IgnoreCase)))
        ];

    /// <summary>「狂乱木曜」：乘车日或下车日为周四时再加 10 点。</summary>
    private static int WildThursdayBonus(List<PublicTrip> trips) => trips.Any(trip =>
        TrainNumberClassifier.Normalize(trip.TrainNumber) == "V550" &&
        (Departure(trip).DayOfWeek == DayOfWeek.Thursday ||
         Arrival(trip).DayOfWeek == DayOfWeek.Thursday)) ? 10 : 0;

    private static bool UnlocksNeverForget(PublicTrip trip)
    {
        var date = Departure(trip).Date;
        if (date < new DateTime(2026, 11, 21) || date > new DateTime(2026, 11, 26)) return false;
        var train = TrainNumberClassifier.Normalize(trip.TrainNumber);
        if (train.Length == 0) return false;
        return train.All(char.IsAsciiDigit) || train[0] is 'K' or 'T';
    }

    /// <summary>「兰舟催发」：2026-11-23 或 24 上车、2026-11-25 或 26 下车，且车次是 T/K 字头。</summary>
    private static bool UnlocksBoatUrgesDeparture(PublicTrip trip)
    {
        var train = TrainNumberClassifier.Normalize(trip.TrainNumber);
        if (train.Length == 0 || train[0] is not ('K' or 'T')) return false;
        var departure = Departure(trip).Date;
        if (departure != new DateTime(2026, 11, 23) && departure != new DateTime(2026, 11, 24)) return false;
        var arrival = Arrival(trip).Date;
        return arrival == new DateTime(2026, 11, 25) || arrival == new DateTime(2026, 11, 26);
    }

    private static bool UnlocksBowDownPunishment(PublicTrip trip)
    {
        var train = TrainNumberClassifier.Normalize(trip.TrainNumber);
        if (train is not ("K1806" or "V1806")) return false;
        // 石湖荡不在 routes.db 里，用两侧的 上海松江—枫泾 区间近似。
        // 上行指沿沪昆线站序减小（朝上海）的方向。
        var stations = RouteStations.Value.GetValueOrDefault("沪昆线");
        if (stations is null ||
            !TryRouteStation(stations, "上海松江", out var songjiang) ||
            !TryRouteStation(stations, "枫泾", out var fengjing)) return false;
        var low = Math.Min(songjiang, fengjing);
        var high = Math.Max(songjiang, fengjing);
        foreach (var segment in RouteSpans(trip))
        {
            if (!RouteNameMatches(segment.RouteName, "沪昆线")) continue;
            if (!TryRouteStation(stations, segment.FromStation, out var from) ||
                !TryRouteStation(stations, segment.ToStation, out var to)) continue;
            if (Math.Min(from, to) >= high || Math.Max(from, to) <= low) continue;
            if (from > to) return true;
        }
        return false;
    }

    /// <summary>「各如其面」：同一编组里出现不同型号的动车组，或 CRH2A-2460 参与重联。</summary>
    private static bool HasHeterogeneousCoupling(string? value)
    {
        foreach (var formation in TrainModelParser.ParseTrainFormations(value))
        {
            var emus = formation.Where(model => model.Category == TrainCategory.EMU).ToList();
            if (emus.Count >= 2) return true;
            foreach (var emu in emus)
                if ((emu.Numbers.Count > 1 || emu.SegmentCount > 1) &&
                    NormalizedModelCode(emu.ModelCode) == "CRH2A" &&
                    emu.Numbers.Contains("2460", StringComparer.OrdinalIgnoreCase))
                    return true;
        }
        return false;
    }

    private static PublicTrip? FirstTwinChaoyang(List<PublicTrip> trips) =>
        First(trips, trip =>
        {
            var from = NormalizedStation(trip.FromStation);
            var to = NormalizedStation(trip.ToStation);
            return (from == "北京朝阳" && to == "辽宁朝阳") ||
                (from == "辽宁朝阳" && to == "北京朝阳");
        });

    private static bool IsStationEndpoint(PublicTrip trip, string station)
    {
        var name = NormalizedStation(station);
        return NormalizedStation(trip.FromStation) == name ||
            NormalizedStation(trip.ToStation) == name;
    }

    private static bool TripUsesStationLevel(
        PublicTrip trip, string station, IReadOnlyList<string> routes)
    {
        var name = NormalizedStation(station);
        foreach (var segment in RouteSegments(trip))
        {
            if (NormalizedStation(segment.FromStation) != name &&
                NormalizedStation(segment.ToStation) != name) continue;
            if (routes.Any(route => RouteNameMatches(segment.RouteName, route))) return true;
        }
        return false;
    }

    private static int MaxLevelsAtOneStation(IEnumerable<PublicTrip> source)
    {
        var trips = source as List<PublicTrip> ?? source.ToList();
        var best = 0;
        foreach (var station in MultiLevelStations)
        {
            var levels = 0;
            if (trips.Any(trip => IsStationEndpoint(trip, station.Station) &&
                    TripUsesStationLevel(trip, station.Station, station.LowerRoutes))) levels++;
            if (trips.Any(trip => IsStationEndpoint(trip, station.Station) &&
                    TripUsesStationLevel(trip, station.Station, station.UpperRoutes))) levels++;
            best = Math.Max(best, levels);
        }
        return best;
    }

    private static int MultiLevelVisitedLevelCount(IEnumerable<PublicTrip> source)
    {
        var trips = source as List<PublicTrip> ?? source.ToList();
        var count = 0;
        foreach (var station in MultiLevelStations)
        {
            if (trips.Any(trip => IsStationEndpoint(trip, station.Station) &&
                    TripUsesStationLevel(trip, station.Station, station.LowerRoutes))) count++;
            if (trips.Any(trip => IsStationEndpoint(trip, station.Station) &&
                    TripUsesStationLevel(trip, station.Station, station.UpperRoutes))) count++;
        }
        return count;
    }

    private static PublicTrip? FirstMultiLevelStationCompletion(List<PublicTrip> trips)
    {
        var lower = new HashSet<string>(StringComparer.Ordinal);
        var upper = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            foreach (var station in MultiLevelStations)
            {
                if (!IsStationEndpoint(trip, station.Station)) continue;
                if (TripUsesStationLevel(trip, station.Station, station.LowerRoutes))
                    lower.Add(station.Station);
                if (TripUsesStationLevel(trip, station.Station, station.UpperRoutes))
                    upper.Add(station.Station);
                if (lower.Contains(station.Station) && upper.Contains(station.Station)) return trip;
            }
        }
        return null;
    }

    private static IReadOnlyList<AchievementRequirement> MultiLevelRequirements(List<PublicTrip> trips)
    {
        var items = new List<AchievementRequirement>();
        foreach (var station in MultiLevelStations)
        {
            items.Add(new AchievementRequirement(
                $"{station.Station}-lower",
                $"{station.Station} 下层",
                First(trips, trip => IsStationEndpoint(trip, station.Station) &&
                    TripUsesStationLevel(trip, station.Station, station.LowerRoutes))));
            items.Add(new AchievementRequirement(
                $"{station.Station}-upper",
                $"{station.Station} 上层",
                First(trips, trip => IsStationEndpoint(trip, station.Station) &&
                    TripUsesStationLevel(trip, station.Station, station.UpperRoutes))));
        }
        return items;
    }

    /// <summary>「慢慢旅途」：普客或路用列车。6001-8998 次在调图后改为 V7001-V7998，
    /// 57XXX 与 40XXX 始终算路用。</summary>
    private static bool IsSlowPassengerTrain(PublicTrip trip)
    {
        var train = TrainNumberClassifier.Normalize(trip.TrainNumber);
        if (train.Length == 0) return false;
        var beforeCutover = Departure(trip) < TrainNumberClassifier.ConventionalCutover;
        if (train.All(char.IsAsciiDigit))
        {
            if (train.Length == 5 && (train.StartsWith("57") || train.StartsWith("40"))) return true;
            return train.Length == 4 && int.TryParse(train, out var number) &&
                beforeCutover && number is >= 6001 and <= 8998;
        }
        return train[0] == 'V' && train.Length == 5 &&
            int.TryParse(train[1..], out var v) && !beforeCutover && v is >= 7001 and <= 7998;
    }

    private static int SlowPassengerCount(IEnumerable<PublicTrip> trips) =>
        trips.Count(IsSlowPassengerTrain);

    /// <summary>「昨日重现」：同一行程连续乘坐的天数（按日期去重）。</summary>
    private static int MaxConsecutiveRepeatedTripDays(List<PublicTrip> trips)
    {
        var best = 0;
        var streaks = new Dictionary<RepeatedTripKey, (DateTime Date, int Streak)>();
        foreach (var trip in trips.Where(CountsTowardRepeatedTrip))
        {
            var (date, streak) = RepeatedTripStreak(streaks, trip);
            best = Math.Max(best, streak);
        }
        return best;
    }

    private static PublicTrip? FirstConsecutiveRepeatedTripCompletion(
        List<PublicTrip> trips, int target)
    {
        var streaks = new Dictionary<RepeatedTripKey, (DateTime Date, int Streak)>();
        foreach (var trip in trips.Where(CountsTowardRepeatedTrip))
        {
            var (_, streak) = RepeatedTripStreak(streaks, trip);
            if (streak >= target) return trip;
        }
        return null;
    }

    private static (DateTime Date, int Streak) RepeatedTripStreak(
        Dictionary<RepeatedTripKey, (DateTime Date, int Streak)> streaks, PublicTrip trip)
    {
        var key = RepeatedTripKeyFor(trip);
        var date = Departure(trip).Date;
        var streak = 1;
        if (streaks.TryGetValue(key, out var previous))
        {
            var gap = (date - previous.Date).TotalDays;
            if (gap == 0) streak = previous.Streak;
            else if (gap == 1) streak = previous.Streak + 1;
        }
        streaks[key] = (date, streak);
        return (date, streak);
    }

    /// <summary>满分进度用的度量：当前值不夹紧，UI 才能算出「解锁之后又走了多少」。</summary>
    private static AchievementProgress M(double current, double target) =>
        new(Math.Clamp(current, 0, target), target);

    private static AchievementProgress P(double current, double target) =>
        new(Math.Clamp(current, 0, target), target);

    private static IReadOnlyList<AchievementRequirement> CollectionRequirements(
        List<PublicTrip> trips,
        IEnumerable<(string Key, string Label)> targets,
        Func<PublicTrip, IEnumerable<string>> keysForTrip)
    {
        var entries = targets
            .GroupBy(target => target.Key, StringComparer.Ordinal)
            .Select(group => group.First())
            .ToList();
        var targetKeys = entries
            .Select(target => target.Key)
            .ToHashSet(StringComparer.Ordinal);
        var completedTrips = new Dictionary<string, PublicTrip>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            foreach (var key in keysForTrip(trip))
            {
                if (targetKeys.Contains(key))
                    completedTrips.TryAdd(key, trip);
            }
        }

        return entries
            .Select(target => new AchievementRequirement(
                target.Key,
                target.Label,
                completedTrips.GetValueOrDefault(target.Key)))
            .ToList();
    }

    private static IReadOnlyList<AchievementRequirement> StationRequirements(
        List<PublicTrip> trips,
        IEnumerable<string> stations) =>
        CollectionRequirements(
            trips,
            stations.Select(station =>
            {
                var normalized = NormalizedStation(station);
                return (Key: normalized, Label: $"{normalized}站");
            }),
            trip => new[] { trip.FromStation, trip.ToStation }.Select(NormalizedStation));

    private static HashSet<string> StationInitialGroupMatches(
        PublicTrip trip,
        IReadOnlyList<(string Key, string Label, char[] Initials)> groups)
    {
        var stations = new[] { trip.FromStation, trip.ToStation }
            .Select(NormalizedStation)
            .Where(station => station.Length > 0)
            .ToList();
        return groups
            .Where(group => stations.Any(station => group.Initials.Contains(station[0])))
            .Select(group => group.Key)
            .ToHashSet(StringComparer.Ordinal);
    }

    private static int StationInitialGroupCount(
        List<PublicTrip> trips,
        IReadOnlyList<(string Key, string Label, char[] Initials)> groups) =>
        trips
            .SelectMany(trip => StationInitialGroupMatches(trip, groups))
            .Distinct(StringComparer.Ordinal)
            .Count();

    private static IReadOnlyList<AchievementRequirement> StationInitialGroupRequirements(
        List<PublicTrip> trips,
        IReadOnlyList<(string Key, string Label, char[] Initials)> groups) =>
        CollectionRequirements(
            trips,
            groups.Select(group => (group.Key, group.Label)),
            trip => StationInitialGroupMatches(trip, groups));

    private static PublicTrip? FirstStationInitialGroupCompletion(
        List<PublicTrip> trips,
        IReadOnlyList<(string Key, string Label, char[] Initials)> groups)
    {
        var required = groups.Select(group => group.Key).ToHashSet(StringComparer.Ordinal);
        var collected = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            collected.UnionWith(StationInitialGroupMatches(trip, groups));
            if (required.IsSubsetOf(collected)) return trip;
        }
        return null;
    }

    private sealed class StationLetterCoverage
    {
        public HashSet<string> Letters { get; } = new(StringComparer.Ordinal);
        public Dictionary<string, PublicTrip> FirstTrips { get; } = new(StringComparer.Ordinal);
    }

    private static string? EightDirectionsLetter(PublicTrip trip)
    {
        var train = TrainNumberClassifier.Normalize(trip.TrainNumber);
        if (train.Length == 0 || train.All(char.IsAsciiDigit)) return null;
        var letter = train[..1];
        var departure = Departure(trip);
        // 八面威风不做旧字头折算：Z 全量，N/V 仅 2026-11-25 起，G/T/K/D/C/S 仅 2026-12-28 起。
        return letter switch
        {
            "Z" => "Z",
            "N" or "V" when departure >= TrainNumberClassifier.ConventionalCutover => letter,
            "G" or "T" or "K" or "D" or "C" or "S" when departure >= TrainLetterRecountCutover =>
                letter is "C" or "S" ? "C/S" : letter,
            _ => null
        };
    }

    private static IEnumerable<string> NormalizedTripStations(PublicTrip trip) =>
        new[] { trip.FromStation, trip.ToStation }
            .Select(NormalizedStation)
            .Where(station => station.Length > 0)
            .Distinct(StringComparer.Ordinal);

    private static Dictionary<string, StationLetterCoverage> CollectStationTrainLetters(
        IEnumerable<PublicTrip> trips)
    {
        var map = new Dictionary<string, StationLetterCoverage>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            var letter = EightDirectionsLetter(trip);
            if (letter is null) continue;
            foreach (var station in NormalizedTripStations(trip))
            {
                if (!map.TryGetValue(station, out var coverage))
                    map[station] = coverage = new StationLetterCoverage();
                coverage.Letters.Add(letter);
                coverage.FirstTrips.TryAdd(letter, trip);
            }
        }
        return map;
    }

    private static int MaxStationTrainLetterCount(List<PublicTrip> trips) =>
        CollectStationTrainLetters(trips).Values
            .Select(coverage => coverage.Letters.Count)
            .DefaultIfEmpty(0)
            .Max();

    private static PublicTrip? FirstEightDirectionsCompletion(List<PublicTrip> trips)
    {
        var map = new Dictionary<string, HashSet<string>>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            var letter = EightDirectionsLetter(trip);
            if (letter is null) continue;
            foreach (var station in NormalizedTripStations(trip))
            {
                if (!map.TryGetValue(station, out var letters))
                    map[station] = letters = new HashSet<string>(StringComparer.Ordinal);
                letters.Add(letter);
                if (letters.Count == EightDirectionsTrainLetters.Count) return trip;
            }
        }
        return null;
    }

    private static IReadOnlyList<AchievementRequirement> EightDirectionsRequirements(List<PublicTrip> trips)
    {
        var map = CollectStationTrainLetters(trips);
        var best = map
            .OrderByDescending(entry => entry.Value.Letters.Count)
            .ThenBy(entry => entry.Key, StringComparer.Ordinal)
            .FirstOrDefault();
        return EightDirectionsTrainLetters
            .Select(entry => new AchievementRequirement(
                entry.Key,
                entry.Label,
                best.Value?.FirstTrips.GetValueOrDefault(entry.Key)))
            .ToList();
    }

    /// <summary>「异域风情」的一处口岸：按到站判定。</summary>
    private static bool MatchesBorderPort(PublicTrip trip, string key)
    {
        var station = NormalizedStation(key);
        return NormalizedStation(trip.FromStation) == station ||
            NormalizedStation(trip.ToStation) == station;
    }

    private static int BorderPortCount(IEnumerable<PublicTrip> source)
    {
        var trips = source as List<PublicTrip> ?? source.ToList();
        return BorderPortTargets.Count(target =>
            trips.Any(trip => MatchesBorderPort(trip, target.Key)));
    }

    private static IReadOnlyList<AchievementRequirement> BorderPortRequirements(List<PublicTrip> trips) =>
        CollectionRequirements(
            trips,
            BorderPortTargets,
            trip => BorderPortTargets
                .Where(target => MatchesBorderPort(trip, target.Key))
                .Select(target => target.Key));

    private static IReadOnlyList<AchievementRequirement> RouteRequirements(
        List<PublicTrip> trips,
        IEnumerable<string> routes) =>
        CollectionRequirements(
            trips,
            routes.Select(route => (Key: route, Label: route)),
            trip => MatchingRoutes(trip, routes));

    /// <summary>行程里哪些要求的线路被走到了。旧名与新名都认（若和铁路 / 若和线）。</summary>
    private static IEnumerable<string> MatchingRoutes(
        PublicTrip trip,
        IEnumerable<string> routes)
    {
        var routeNames = RouteNames(trip).ToList();
        return routes.Where(route => routeNames.Any(name =>
            name.Contains(route, StringComparison.Ordinal) || RouteNameMatches(name, route)));
    }

    /// <summary>「茕茕孑立」的两条解锁走法。</summary>
    private static IReadOnlyList<AchievementRequirement> AllAloneRequirements(
        List<PublicTrip> trips) =>
        [
            new AchievementRequirement(
                "RZ25K 111111",
                "RZ25K 111111 车厢",
                First(trips, trip => HasLonelyCarriage(trip.RollingStock))),
            new AchievementRequirement(
                "CR400AF-AS-1111",
                "CR400AF-AS-1111 的 11 车厢",
                First(trips, RidesEleventhCarriageOf1111))
        ];

    /// <summary>「长风破浪」的四条轮渡线与大连—烟台接续。</summary>
    private static IReadOnlyList<AchievementRequirement> RailFerryRequirements(
        List<PublicTrip> trips)
    {
        // 行程里的轮渡线名可能写成「粤海轮渡」而不是「粤海铁路轮渡」，按关键词匹配。
        var ferries = new (string Key, string Label, string Keyword)[]
        {
            ("粤海", "粤海铁路轮渡", "粤海"),
            ("南京长江", "南京长江铁路轮渡", "南京长江"),
            ("芜湖长江", "芜湖长江铁路轮渡", "芜湖长江"),
            ("新长", "新长铁路轮渡", "新长")
        };
        var items = ferries
            .Select(item => new AchievementRequirement(
                item.Key,
                item.Label,
                First(trips, trip => RouteNames(trip)
                    .Any(route => route.Contains(item.Keyword, StringComparison.Ordinal)))))
            .ToList();
        items.Add(new AchievementRequirement(
            "大连—烟台",
            "大连—烟台接续（24 小时内）",
            FirstDalianYantaiConnection(trips)));
        return items;
    }

    /// <summary>大连与烟台间 24 小时内的跨海接续。</summary>
    private static PublicTrip? FirstDalianYantaiConnection(List<PublicTrip> trips)
    {
        for (var currentIndex = 0; currentIndex < trips.Count; currentIndex++)
        {
            var current = trips[currentIndex];
            var departure = NormalizedStation(current.FromStation);
            if (!departure.Contains("大连", StringComparison.Ordinal) &&
                !departure.Contains("烟台", StringComparison.Ordinal)) continue;
            var requiredArrival = departure.Contains("大连", StringComparison.Ordinal) ? "烟台" : "大连";
            for (var previousIndex = 0; previousIndex < currentIndex; previousIndex++)
            {
                var previous = trips[previousIndex];
                if (previous.ArrivalTime is null ||
                    !NormalizedStation(previous.ToStation).Contains(requiredArrival, StringComparison.Ordinal)) continue;
                var connection = Departure(current) - previous.ArrivalTime.Value;
                if (connection >= TimeSpan.Zero && connection <= TimeSpan.FromHours(24)) return current;
            }
        }
        return null;
    }

    /// <summary>「红色足迹」的两条走法：韶山南→延安、瑞金→延安。</summary>
    private static IReadOnlyList<AchievementRequirement> RedFootprintsRequirements(
        List<PublicTrip> trips) =>
        new[]
        {
            (Key: "韶山南-延安", Label: "韶山南—延安", From: "韶山南"),
            (Key: "瑞金-延安", Label: "瑞金—延安", From: "瑞金")
        }.Select(item => new AchievementRequirement(
            item.Key,
            item.Label,
            First(trips, trip =>
                NormalizedStation(trip.ToStation) == "延安" &&
                NormalizedStation(trip.FromStation) == item.From)))
        .ToList();

    /// <summary>「远古字母」的条件：A/N/L 字头（2004–2009）与 G 字头（2000 以前），逐项列出。</summary>
    private static IReadOnlyList<AchievementRequirement> AncientLettersRequirements(
        List<PublicTrip> trips)
    {
        PublicTrip? FirstAncientLetter(string letter) => First(trips, trip =>
        {
            var year = Departure(trip).Year;
            return year is >= 2004 and <= 2009 &&
                Regex.IsMatch(
                    trip.TrainNumber.Trim(),
                    "^" + letter + @"\s*\d",
                    RegexOptions.IgnoreCase);
        });
        var g = First(trips, trip =>
            Departure(trip).Year < 2000 &&
            Regex.IsMatch(trip.TrainNumber.Trim(), @"^G", RegexOptions.IgnoreCase));
        return
        [
            new AchievementRequirement("A", "A 字头（2004–2009）", FirstAncientLetter("A")),
            new AchievementRequirement("N", "N 字头（2004–2009）", FirstAncientLetter("N")),
            new AchievementRequirement("L", "L 字头（2004–2009）", FirstAncientLetter("L")),
            new AchievementRequirement("G", "G 字头（2000 以前）", g)
        ];
    }

    /// <summary>「两面一体」的六组站对。</summary>
    private static IReadOnlyList<AchievementRequirement> TwinInterchangeRequirements(
        List<PublicTrip> trips) =>
        TwinInterchangePairs
            .Select(pair => new AchievementRequirement(
                $"{pair.Rail}-{pair.Intercity}",
                $"{pair.Rail}—{pair.Intercity}",
                FirstStationPairWithin(trips, pair.Rail, pair.Intercity, TimeSpan.FromHours(1))))
            .ToList();

    private static IReadOnlyList<AchievementRequirement> RollingStockRequirements(
        List<PublicTrip> trips,
        IEnumerable<RollingStockTarget> targets)
    {
        var values = targets.ToList();
        return CollectionRequirements(
            trips,
            values.Select(target => (
                Key: RollingStockTargetKey(target),
                Label: RollingStockTargetLabel(target))),
            trip => RollingStockMatches(trip.RollingStock, values)
                .Select(RollingStockTargetKey));
    }

    private static string RollingStockTargetKey(RollingStockTarget target) =>
        RollingStockTargetDisplay(target);

    private static string RollingStockTargetLabel(RollingStockTarget target)
    {
        var display = RollingStockTargetDisplay(target);
        return HonoraryLocomotiveTitles.TryGetValue(display, out var title)
            ? $"{display}：{title}"
            : display;
    }

    /// <summary>机车车号用空格（SS3B 5151），动车组车组号用连字符（CR400AF-AS-1111）。</summary>
    private static string RollingStockTargetDisplay(RollingStockTarget target)
    {
        if (target.Number is null) return target.Model;
        return IsEmuModel(target.Model)
            ? $"{target.Model}-{target.Number}"
            : $"{target.Model} {target.Number}";
    }

    private static bool IsEmuModel(string model) =>
        model.StartsWith("CR", StringComparison.OrdinalIgnoreCase) ||
        model.StartsWith("LCR", StringComparison.OrdinalIgnoreCase) ||
        model.StartsWith("MTR", StringComparison.OrdinalIgnoreCase);

    private static IReadOnlyList<AchievementRequirement> SectionRequirements(
        List<PublicTrip> trips,
        IReadOnlyList<RailwaySection> availableSections)
    {
        // 同名区段可能有多条走法（天兴洲：京广高铁 / 滠武线；大胜关：京沪高速线 / 宁蓉线……）。
        // 去重只用于展示，判定必须遍历全部走法，否则只认表里排在前面的那一条。
        var coverage = SectionCoverageOf(trips, availableSections);
        return availableSections
            .GroupBy(section => section.Name, StringComparer.Ordinal)
            .Select(group => new AchievementRequirement(
                group.Key,
                SectionLabel(group.ToList()),
                coverage.FirstTripByName.GetValueOrDefault(group.Key)))
            .ToList();
    }

    /// <summary>区段类详细进度的标签：线路（多条用顿号）＋「：」＋名称。</summary>
    private static string SectionLabel(IReadOnlyList<RailwaySection> sections)
    {
        var routes = string.Join("、", sections
            .Select(section => section.RouteName)
            .Distinct(StringComparer.Ordinal)
            .OrderBy(route => route, StringComparer.Ordinal));
        var name = sections[0].Name;
        return routes.Length == 0 ? name : $"{routes}：{name}";
    }

    /// <summary>区间类详细进度的标签：线路＋「：」＋起点—终点。</summary>
    private static string IntervalLabel(RailwaySection section) =>
        $"{section.RouteName}：{section.FromStation}—{section.ToStation}";

    /// <summary>按区间列详细进度；<paramref name="covered"/> 决定「完整走完」还是「有交集」。</summary>
    private static IReadOnlyList<AchievementRequirement> IntervalSectionRequirements(
        List<PublicTrip> trips,
        IReadOnlyList<RailwaySection> sections,
        Func<PublicTrip, RailwaySection, bool> covered)
    {
        var available = AvailableSections(sections);
        return CollectionRequirements(
            trips,
            available
                .GroupBy(section => section.Name, StringComparer.Ordinal)
                .Select(group => (Key: group.Key, Label: IntervalLabel(group.First()))),
            trip => available
                .Where(section => covered(trip, section))
                .Select(section => section.Name));
    }

    private static IReadOnlyList<AchievementRequirement> AboveTheCloudsRequirements(
        List<PublicTrip> trips)
    {
        // 与触发判定用同一套「正长度交集」语义：不必完整走完一段高海拔区间。
        return IntervalSectionRequirements(
            trips,
            HighAltitudeSections,
            (trip, section) => RouteSegments(trip)
                .Any(segment => IntersectsRouteSection(segment, section)));
    }

    /// <summary>「生不逢时」：与触发判定一致，走法与降标区间有交集即算。</summary>
    private static IReadOnlyList<AchievementRequirement> DowngradedRequirements(
        List<PublicTrip> trips) =>
        IntervalSectionRequirements(
            trips,
            DowngradedSections,
            (trip, section) => RouteSegments(trip)
                .Any(segment => IntersectsRouteSection(segment, section)));

    /// <summary>「六龙回日」：与触发判定一致，走法与坡度区间有交集即算。</summary>
    private static IReadOnlyList<AchievementRequirement> SteepGradeRequirements(
        List<PublicTrip> trips) =>
        IntervalSectionRequirements(
            trips,
            SteepGradeSections,
            (trip, section) => RouteSegments(trip)
                .Any(segment => IntersectsRouteSection(segment, section)));

    private static IReadOnlyList<AchievementRequirement> RouteCatalogRequirements(
        List<PublicTrip> trips)
    {
        return CollectionRequirements(
            trips,
            RouteStations.Value.Keys.Order(StringComparer.Ordinal)
                .Select(route => (Key: route, Label: route)),
            trip => RouteNames(trip).SelectMany(CatalogRoutesFor));
    }

    private static double MaxDurationHours(IEnumerable<PublicTrip> trips) => trips
        .Select(trip => ValidDuration(trip).TotalHours)
        .DefaultIfEmpty(0)
        .Max();

    private static double TotalDurationHours(IEnumerable<PublicTrip> trips) =>
        trips.Sum(trip => ValidDuration(trip).TotalHours);

    private static double MaxCalendarYearDurationHours(IEnumerable<PublicTrip> trips) => trips
        .GroupBy(trip => Departure(trip).Year)
        .Select(group => group.Sum(trip => ValidDuration(trip).TotalHours))
        .DefaultIfEmpty(0)
        .Max();

    private static int CollectedCount<T>(
        IEnumerable<PublicTrip> trips,
        Func<PublicTrip, IEnumerable<T>> valuesForTrip) =>
        trips.SelectMany(valuesForTrip).Distinct().Count();

    private static int VisitedStationCount(
        IEnumerable<PublicTrip> trips,
        IEnumerable<string> targets)
    {
        var stations = targets.Select(NormalizedStation).ToHashSet(StringComparer.Ordinal);
        return trips
            .SelectMany(trip => new[] { trip.FromStation, trip.ToStation })
            .Select(NormalizedStation)
            .Where(stations.Contains)
            .Distinct(StringComparer.Ordinal)
            .Count();
    }

    /// <summary>每趟行程覆盖的自然日（发车日至到达日，含首尾），同一天取最早的那趟。</summary>
    private static SortedDictionary<DateTime, PublicTrip> TripDays(IEnumerable<PublicTrip> trips)
    {
        var days = new SortedDictionary<DateTime, PublicTrip>();
        foreach (var trip in trips)
        {
            var departure = Departure(trip);
            var start = departure.Date;
            var end = trip.ArrivalTime is { } arrival && arrival > departure ? arrival.Date : start;
            for (var day = start; day <= end; day = day.AddDays(1))
                days.TryAdd(day, trip);
        }
        return days;
    }

    private static int LongestStreak(IEnumerable<PublicTrip> trips)
    {
        var longest = 0;
        var streak = 0;
        DateTime? previous = null;
        foreach (var day in TripDays(trips).Keys)
        {
            streak = previous is not null && (day - previous.Value).Days == 1 ? streak + 1 : 1;
            longest = Math.Max(longest, streak);
            previous = day;
        }
        return longest;
    }

    private static int StationCount(IEnumerable<PublicTrip> trips) => trips
        .SelectMany(trip => new[] { trip.FromStation, trip.ToStation })
        .Select(NormalizedStation)
        .Where(station => station.Length > 0)
        .Distinct(StringComparer.Ordinal)
        .Count();

    private static int AirportStationCount(IEnumerable<PublicTrip> trips) => trips
        .SelectMany(trip => new[] { trip.FromStation, trip.ToStation })
        .Select(NormalizedStation)
        .Where(station => station.Contains("机场", StringComparison.Ordinal) || AirportStationsWithoutAirportSuffix.Contains(station))
        .Distinct(StringComparer.Ordinal)
        .Count();

    private static int RailwayBureauCount(IEnumerable<PublicTrip> trips) => trips
        .Select(trip => RailwayBureaus.FirstOrDefault(entry => entry.Value.Contains(trip.CompanyName?.Trim() ?? string.Empty)).Key)
        .Where(value => value is not null)
        .Distinct(StringComparer.Ordinal)
        .Count();

    private static int PassengerCompanyCount(IEnumerable<PublicTrip> trips) => trips
        .Select(trip => trip.CompanyName?.Trim() ?? string.Empty)
        .Where(company => company.Length > 0)
        .SelectMany(company => AllPassengerCompanies.Where(candidate =>
            company.Contains(candidate, StringComparison.Ordinal)))
        .Distinct(StringComparer.Ordinal)
        .Count();

    private static int MaxDistinctTrainCountForRoute(IEnumerable<PublicTrip> trips) => trips
        .Where(trip => NormalizedStation(trip.FromStation).Length > 0 && NormalizedStation(trip.ToStation).Length > 0)
        .GroupBy(trip => (NormalizedStation(trip.FromStation), NormalizedStation(trip.ToStation)))
        .Select(group => group.Select(trip => WhitespaceRegex().Replace(trip.TrainNumber, string.Empty).ToUpperInvariant())
            .Where(train => train.Length > 0).Distinct(StringComparer.Ordinal).Count())
        .DefaultIfEmpty(0)
        .Max();

    private sealed record TransferChainSummary(int MaxCount, IReadOnlyList<PublicTrip> Chain);

    private static readonly ConditionalWeakTable<List<PublicTrip>, TransferChainSummary> TransferChainCache = new();

    private static TransferChainSummary MaxTransferChain(List<PublicTrip> trips) =>
        TransferChainCache.GetValue(trips, source =>
        {
            var result = TransferChain(source, int.MaxValue);
            return new TransferChainSummary(result.MaxCount, result.Chain);
        });

    private static int MaxTransferCount(List<PublicTrip> trips) =>
        MaxTransferChain(trips).MaxCount;

    /// <summary>「两面一体」的站对在「辗转挪移」里算同一座换乘站。</summary>
    private static string TransferStationKey(string station)
    {
        foreach (var pair in TwinInterchangePairs)
        {
            var rail = NormalizedStation(pair.Rail);
            var intercity = NormalizedStation(pair.Intercity);
            if (station == rail || station == intercity) return $"pair:{rail}|{intercity}";
        }
        return station;
    }

    private static int MaxSameTrainTicketChain(List<PublicTrip> trips)
    {
        // 原来对每趟行程回扫全部更早的行程（O(n²)）。接续只可能发生在「同一车次、
        // 上一程到达站等于本程出发站」的行程之间，因此按这两个字段归堆；
        // 堆里被「到达更晚且链不更长」支配的条目永远不会再用到，可以直接丢掉。
        var candidates = new Dictionary<(string Train, string Station), List<(DateTime Arrival, int Chain)>>();
        var maximum = 0;
        foreach (var current in trips)
        {
            var chain = 1;
            var train = current.TrainNumber.Trim().ToUpperInvariant();
            var from = NormalizedStation(current.FromStation);
            if (train.Length > 0 && from.Length > 0 &&
                candidates.TryGetValue((train, from), out var previous))
            {
                var departure = Departure(current);
                foreach (var (arrival, length) in previous)
                    if (arrival <= departure && length + 1 > chain) chain = length + 1;
            }
            if (chain > maximum) maximum = chain;
            if (train.Length == 0 || current.ArrivalTime is not { } arrivalOfCurrent) continue;
            var to = NormalizedStation(current.ToStation);
            if (to.Length == 0) continue;
            var key = (train, to);
            if (!candidates.TryGetValue(key, out var next)) candidates[key] = next = [];
            next.RemoveAll(entry => entry.Arrival >= arrivalOfCurrent && entry.Chain <= chain);
            next.Add((arrivalOfCurrent, chain));
        }
        return maximum;
    }

    /// <summary>驾轻就熟：同一车次（忽略空白与大小写）累计乘坐满十次时返回那趟行程。</summary>
    private static PublicTrip? FirstRepeatedTrainCompletion(IEnumerable<PublicTrip> trips, int target)
    {
        var counts = new Dictionary<string, int>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            var train = NormalizedTrainNumber(trip);
            if (train.Length == 0) continue;
            counts[train] = counts.GetValueOrDefault(train) + 1;
            if (counts[train] >= target) return trip;
        }
        return null;
    }

    private static int MaxRepeatedTrainCount(IEnumerable<PublicTrip> trips) => trips
        .Select(NormalizedTrainNumber)
        .Where(train => train.Length > 0)
        .GroupBy(train => train, StringComparer.Ordinal)
        .Select(group => group.Count())
        .DefaultIfEmpty(0)
        .Max();

    private static IReadOnlyList<AchievementTripHighlight> RepeatedTrainHighlights(
        List<PublicTrip> trips)
    {
        var groups = new Dictionary<string, (List<PublicTrip> Trips, int FirstIndex)>(
            StringComparer.Ordinal);
        for (var index = 0; index < trips.Count; index++)
        {
            var trip = trips[index];
            var train = NormalizedTrainNumber(trip);
            if (train.Length == 0) continue;
            if (!groups.TryGetValue(train, out var group))
                groups[train] = group = ([], index);
            group.Trips.Add(trip);
        }
        var best = groups
            .OrderByDescending(pair => pair.Value.Trips.Count)
            .ThenBy(pair => pair.Value.FirstIndex)
            .FirstOrDefault();
        if (best.Value.Trips is null || best.Value.Trips.Count == 0) return [];
        return best.Value.Trips
            .Select((trip, index) => new AchievementTripHighlight(
                $"{best.Key} · 第 {index + 1} 次", trip))
            .ToList();
    }

    private static string NormalizedTrainNumber(PublicTrip trip) =>
        WhitespaceRegex().Replace(trip.TrainNumber, string.Empty).ToUpperInvariant();

    private static int MaxCardinalStationCount(IEnumerable<PublicTrip> trips)
    {
        var visited = new Dictionary<string, HashSet<string>>(StringComparer.Ordinal);
        foreach (var station in trips.SelectMany(trip => new[] { trip.FromStation, trip.ToStation }))
        {
            var normalized = NormalizedStation(station);
            if (normalized.Length == 0) continue;
            var match = Regex.Match(normalized, @"^(.+)(东|西|南|北)$");
            var city = match.Success ? match.Groups[1].Value : normalized;
            var direction = match.Success ? match.Groups[2].Value : string.Empty;
            if (!visited.TryGetValue(city, out var directions))
            {
                directions = new HashSet<string>(StringComparer.Ordinal);
                visited[city] = directions;
            }
            directions.Add(direction);
        }
        return visited.Values.Select(directions => directions.Count).DefaultIfEmpty(0).Max();
    }

    private static DateTime Departure(PublicTrip trip) => trip.DepartureTime ?? trip.CreatedAt;

    private static DateTime Arrival(PublicTrip trip) => Departure(trip) + ValidDuration(trip);

    private static bool IsRomanticDate(DateTime value) =>
        value is { Month: 5, Day: 20 } or { Month: 2, Day: 14 } || IsQixi(value);

    private static bool IsQixi(DateTime value)
    {
        try
        {
            return ChineseCalendar.GetMonth(value) == 7 &&
                ChineseCalendar.GetDayOfMonth(value) == 7;
        }
        catch (ArgumentOutOfRangeException)
        {
            return false;
        }
    }

    private static readonly DateTime OldImpressionCutoff = new(2026, 11, 26);

    private static List<PublicTrip> OldImpressionTrips(IEnumerable<PublicTrip> trips) =>
        trips.Where(trip => Departure(trip) < OldImpressionCutoff).ToList();

    private static int OldImpressionTrainLetterCount(IEnumerable<PublicTrip> trips) =>
        OldImpressionTrips(trips)
            .Select(trip => CommonTrainCategory(trip.TrainNumber))
            .Where(category => category is not null)
            .Distinct(StringComparer.Ordinal)
            .Count();

    /// <summary>「车次大全」：全部行程里已乘坐过的常见车次字母数。</summary>
    private static int TrainLetterCategoryCount(IEnumerable<PublicTrip> trips) =>
        trips
            .Select(trip => TrainLetterCategory(trip.TrainNumber, Departure(trip)))
            .Where(category => category is not null)
            .Distinct(StringComparer.Ordinal)
            .Count();

    private static readonly IReadOnlyList<RollingStockTarget> DanmakuTargets =
    [
        new("CRH2A", "2233"), new("CR400AF", "2233")
    ];

    private static int DanmakuVariantCount(IEnumerable<PublicTrip> trips)
    {
        var covered = new HashSet<RollingStockTarget>();
        foreach (var trip in trips)
            if (Departure(trip).Month == 6)
                covered.UnionWith(RollingStockMatches(trip.RollingStock, DanmakuTargets));
        return covered.Count;
    }

    private static IReadOnlyList<AchievementRequirement> DanmakuRequirements(
        List<PublicTrip> trips) =>
        DanmakuTargets
            .Select(target => new AchievementRequirement(
                $"{target.Model}-{target.Number}",
                $"{target.Model}-{target.Number}",
                First(trips, trip => Departure(trip).Month == 6 &&
                    RollingStockMatches(trip.RollingStock, [target]).Count > 0)))
            .ToList();

    private static IReadOnlyList<AchievementRequirement> SecondClassRowRequirements(
        List<PublicTrip> trips) =>
        Enumerable.Range(1, 20)
            .Select(row => new AchievementRequirement(
                row.ToString(System.Globalization.CultureInfo.InvariantCulture),
                $"第 {row} 排",
                First(trips, trip => IsSecondClassSeat(trip) &&
                    TrySeatRowNumber(trip.SeatNumber, out var value) && value == row)))
            .ToList();

    private static bool UnlocksDanmakuReady(PublicTrip trip)
    {
        if (Departure(trip).Month != 6) return false;
        return TrainModelParser.ParseTrainString(trip.RollingStock).Any(model =>
            model.Category == TrainCategory.EMU &&
            (model.Model.Equals("CRH2A", StringComparison.OrdinalIgnoreCase) ||
             model.Model.Equals("CR400AF", StringComparison.OrdinalIgnoreCase)) &&
            model.Numbers.Contains("2233", StringComparer.Ordinal));
    }

    private static bool UnlocksRoyalJourney(PublicTrip trip) =>
        RollingStockMatches(trip.RollingStock, RoyalJourneyTargets).Count > 0;

    private static bool RodeRoyalJourney(IEnumerable<PublicTrip> trips) =>
        trips.Any(UnlocksRoyalJourney);

    private static int RoyalJourneyBonus(List<PublicTrip> trips)
    {
        foreach (var trip in trips)
        {
            if (!UnlocksRoyalJourney(trip)) continue;
            var date = Departure(trip);
            if ((date.Month, date.Day) is (1, 14) or (5, 14) or (8, 10) or (11, 4)) return 20;
        }
        return 0;
    }

    private static IReadOnlyList<AchievementRequirement> RoyalJourneyRequirements(
        List<PublicTrip> trips) =>
    [
        new("RW19T-554154", "RW19T 554154 车厢",
            FirstRollingStockMatch(trips, [new("RW19T", "554154")])),
        new("CRH1A-1145", "CRH1A-1145 号列车",
            FirstRollingStockMatch(trips, [new("CRH1A", "1145")]))
    ];

    private static bool IsSecondClassSeat(PublicTrip trip) =>
        NormalizedSeatType(trip.SeatType) == "二等座" && !IsNoSeat(trip) && !IsNonReservedSeat(trip);

    /// <summary>座号里的排号（「05车12F号」→ 12，「12F」→ 12）。</summary>
    private static bool TrySeatRowNumber(string? value, out int row)
    {
        row = 0;
        if (string.IsNullOrWhiteSpace(value)) return false;
        var compact = value.Replace(" ", string.Empty).ToUpperInvariant();
        var match = Regex.Match(compact, @"(?:车|^)(\d{1,2})[A-F]");
        return match.Success && int.TryParse(match.Groups[1].Value, out row);
    }

    private static int SecondClassSeatRowCount(IEnumerable<PublicTrip> trips)
    {
        var rows = new HashSet<int>();
        foreach (var trip in trips)
        {
            if (IsSecondClassSeat(trip) &&
                TrySeatRowNumber(trip.SeatNumber, out var row) && row is >= 1 and <= 20)
                rows.Add(row);
        }
        return rows.Count;
    }

    private static PublicTrip? FirstSecondClassRowsCompletion(List<PublicTrip> trips, int target)
    {
        var rows = new HashSet<int>();
        foreach (var trip in trips)
        {
            if (IsSecondClassSeat(trip) &&
                TrySeatRowNumber(trip.SeatNumber, out var row) && row is >= 1 and <= 20)
                rows.Add(row);
            if (rows.Count >= target) return trip;
        }
        return null;
    }

    /// <summary>「山穷水尽」：二等座座位在车厢内的位置。没有车厢号时无法按「相同车厢号」归组。</summary>
    private static (string Car, int Row, char Letter)? ParseSecondClassSeat(PublicTrip trip)
    {
        if (!IsSecondClassSeat(trip)) return null;
        var compact = (trip.SeatNumber ?? string.Empty).Replace(" ", string.Empty).ToUpperInvariant();
        var match = Regex.Match(compact, @"(?:(\d{1,2})车)?(\d{1,2})([A-F])");
        if (!match.Success || !match.Groups[1].Success) return null;
        var car = match.Groups[1].Value.TrimStart('0');
        if (car.Length == 0) return null;
        if (!int.TryParse(match.Groups[2].Value, out var row) || row is < 1 or > 20) return null;
        var letter = match.Groups[3].Value[0];
        if (letter is not ('A' or 'B' or 'C' or 'D' or 'F')) return null;
        return (car, row, letter);
    }

    private static int MaxSameCarSeatCount(IEnumerable<PublicTrip> trips)
    {
        var groups = new Dictionary<string, HashSet<(int Row, char Letter)>>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            var position = ParseSecondClassSeat(trip);
            if (position is null) continue;
            var (car, row, letter) = position.Value;
            if (!groups.TryGetValue(car, out var seats)) groups[car] = seats = [];
            seats.Add((row, letter));
        }
        return groups.Count == 0 ? 0 : groups.Values.Max(seats => seats.Count);
    }

    private static PublicTrip? FirstSameCarSeatsCompletion(List<PublicTrip> trips)
    {
        var groups = new Dictionary<string, HashSet<(int Row, char Letter)>>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            var position = ParseSecondClassSeat(trip);
            if (position is null) continue;
            var (car, row, letter) = position.Value;
            if (!groups.TryGetValue(car, out var seats)) groups[car] = seats = [];
            seats.Add((row, letter));
            if (seats.Count >= 100) return trip;
        }
        return null;
    }

    private static bool UnlocksFormationCurse(PublicTrip trip)
    {
        var formations = TrainModelParser.ParseTrainFormations(trip.RollingStock);
        if (formations.Count < 2) return false;
        if (!formations[0].Any(model => model.Category == TrainCategory.EMU &&
            model.Numbers.Contains("5033", StringComparer.Ordinal))) return false;
        return EmuFormationChangeCount(trip.RollingStock) >= 1;
    }

    /// <summary>「过过停停」：连续普客行程（同站中转、间隔不超过 48 小时）的最大累计里程。</summary>
    private static (double Mileage, PublicTrip? Completion, IReadOnlyList<PublicTrip> Chain)
        SlowChain(List<PublicTrip> trips, double target)
    {
        var legs = trips.Where(IsSlowPassengerTrain)
            .Select(trip => (Trip: trip, Departure: Departure(trip),
                Arrival: trip.ArrivalTime ?? Departure(trip)))
            .OrderBy(leg => leg.Departure)
            .ThenBy(leg => leg.Trip.TicketId)
            .ToList();
        var best = new double[legs.Count];
        var previous = Enumerable.Repeat(-1, legs.Count).ToArray();
        var maximum = 0d;
        var bestIndex = -1;
        PublicTrip? completion = null;
        for (var i = 0; i < legs.Count; i++)
        {
            best[i] = Math.Max(0, legs[i].Trip.MileageKm);
            for (var j = 0; j < i; j++)
            {
                if (NormalizedStation(legs[j].Trip.ToStation) !=
                    NormalizedStation(legs[i].Trip.FromStation)) continue;
                var gap = legs[i].Departure - legs[j].Arrival;
                if (gap < TimeSpan.Zero || gap > TimeSpan.FromHours(24)) continue;
                var candidate = best[j] + Math.Max(0, legs[i].Trip.MileageKm);
                if (candidate <= best[i]) continue;
                best[i] = candidate;
                previous[i] = j;
            }
            if (best[i] > maximum)
            {
                maximum = best[i];
                bestIndex = i;
            }
            if (completion is null && best[i] >= target) completion = legs[i].Trip;
        }
        var chain = new List<PublicTrip>();
        for (var cursor = bestIndex; cursor >= 0; cursor = previous[cursor])
            chain.Add(legs[cursor].Trip);
        chain.Reverse();
        return (maximum, completion, chain);
    }

    private sealed record SlowChainSummary(double Mileage, IReadOnlyList<PublicTrip> Chain);

    private static readonly ConditionalWeakTable<List<PublicTrip>, SlowChainSummary> SlowChainCache = new();

    private static SlowChainSummary MaxSlowChain(List<PublicTrip> trips) =>
        SlowChainCache.GetValue(trips, source =>
        {
            var result = SlowChain(source, double.MaxValue);
            return new SlowChainSummary(result.Mileage, result.Chain);
        });

    private static double MaxSlowChainMileage(IEnumerable<PublicTrip> trips) =>
        MaxSlowChain(trips as List<PublicTrip> ?? trips.ToList()).Mileage;

    private static PublicTrip? FirstSlowChainCompletion(List<PublicTrip> trips, double target) =>
        SlowChain(trips, target).Completion;

    private static IReadOnlyList<AchievementTripHighlight> SlowChainHighlights(
        List<PublicTrip> trips)
    {
        var chain = MaxSlowChain(trips).Chain;
        if (chain.Count < 2) return [];
        return chain
            .Select((trip, index) => new AchievementTripHighlight(
                $"第 {index + 1} 段", trip))
            .ToList();
    }

    private static bool IsHardOrSecondClass(PublicTrip trip) =>
        NormalizedSeatType(trip.SeatType) is "硬座" or "二等座";

    /// <summary>连续整夜（00:00-06:00 被硬座/二等座行程完整覆盖）的最长天数，
    /// 以及首次达到 <paramref name="target"/> 天时当晚到达最晚的那趟行程。</summary>
    private static (int Streak, PublicTrip? Completion, IReadOnlyList<PublicTrip> Chain)
        OvernightStreak(List<PublicTrip> trips, int target)
    {
        if (trips.Count == 0) return (0, null, []);
        // 原实现按「每个日期都把全部行程扫一遍」判定整夜覆盖，日期跨度大时是
        // O(天数 × 行程数)。先把行程按夜晚归堆，每晚只合并与之相交的几段。
        var legsByNight = new Dictionary<DateTime, List<(DateTime Start, DateTime End)>>();
        var tripsByNight = new Dictionary<DateTime, List<PublicTrip>>();
        var lastOfNight = new Dictionary<DateTime, (PublicTrip Trip, DateTime Arrival)>();
        var earliest = DateTime.MaxValue;
        var latest = DateTime.MinValue;
        foreach (var trip in trips)
        {
            var departure = Departure(trip);
            var arrival = trip.ArrivalTime ?? departure;
            var departureDate = departure.Date;
            var arrivalDate = arrival.Date;
            if (departureDate < earliest) earliest = departureDate;
            if (departureDate > latest) latest = departureDate;
            if (arrivalDate < earliest) earliest = arrivalDate;
            if (arrivalDate > latest) latest = arrivalDate;
            if (!IsHardOrSecondClass(trip)) continue;
            var lastDate = arrivalDate > departureDate ? arrivalDate : departureDate;
            for (var date = departureDate.AddDays(-1); date <= lastDate; date = date.AddDays(1))
            {
                var end = date.AddHours(6);
                if (arrival <= date || departure >= end) continue;
                if (!legsByNight.TryGetValue(date, out var legs))
                {
                    legsByNight[date] = legs = [];
                    tripsByNight[date] = [];
                }
                legs.Add((
                    departure < date ? date : departure,
                    arrival > end ? end : arrival));
                if (!tripsByNight[date].Contains(trip)) tripsByNight[date].Add(trip);
                if (!lastOfNight.TryGetValue(date, out var last) || arrival >= last.Arrival)
                    lastOfNight[date] = (trip, arrival);
            }
        }

        var streak = 0;
        var maximum = 0;
        var bestStart = DateTime.MinValue;
        PublicTrip? completion = null;
        for (var date = earliest; date <= latest; date = date.AddDays(1))
        {
            if (!legsByNight.TryGetValue(date, out var legs))
            {
                streak = 0;
                continue;
            }
            legs.Sort((left, right) => left.Start.CompareTo(right.Start));
            var end = date.AddHours(6);
            var cursor = date;
            foreach (var (legStart, legEnd) in legs)
            {
                if (legStart > cursor) break;
                if (legEnd > cursor) cursor = legEnd;
                if (cursor >= end) break;
            }
            if (cursor < end)
            {
                streak = 0;
                continue;
            }
            streak++;
            if (streak > maximum)
            {
                maximum = streak;
                bestStart = date.AddDays(-(streak - 1));
            }
            if (completion is null && streak >= target)
                completion = lastOfNight[date].Trip;
        }

        var chain = new List<PublicTrip>();
        for (var offset = 0; offset < maximum; offset++)
        {
            var date = bestStart.AddDays(offset);
            if (!tripsByNight.TryGetValue(date, out var nightTrips)) continue;
            foreach (var trip in nightTrips)
                if (!chain.Contains(trip)) chain.Add(trip);
        }
        return (maximum, completion, chain);
    }

    private sealed record OvernightStreakSummary(int Streak, IReadOnlyList<PublicTrip> Chain);

    private static readonly ConditionalWeakTable<List<PublicTrip>, OvernightStreakSummary> OvernightStreakCache = new();

    private static OvernightStreakSummary MaxOvernightStreakChain(List<PublicTrip> trips) =>
        OvernightStreakCache.GetValue(trips, source =>
        {
            var result = OvernightStreak(source, int.MaxValue);
            return new OvernightStreakSummary(result.Streak, result.Chain);
        });

    private static int MaxOvernightStreak(IEnumerable<PublicTrip> trips) =>
        MaxOvernightStreakChain(trips as List<PublicTrip> ?? trips.ToList()).Streak;

    private static PublicTrip? FirstOvernightStreakCompletion(List<PublicTrip> trips, int target) =>
        OvernightStreak(trips, target).Completion;

    private static IReadOnlyList<AchievementTripHighlight> OvernightStreakHighlights(
        List<PublicTrip> trips)
    {
        var chain = MaxOvernightStreakChain(trips).Chain;
        if (chain.Count == 0) return [];
        return chain
            .Select((trip, index) => new AchievementTripHighlight(
                $"第 {index + 1} 程", trip))
            .ToList();
    }

    private static RailwaySection HistoricalSection(HistoricalLine line,
        (string Route, string From, string To) segment) =>
        new(line.Name, segment.Route, segment.From, segment.To);

    // 一趟行程是否行经某条百年线路的区段，只由这趟行程本身决定。同一份行程会被 8 轮
    // 求值（经验回馈）以及进度/明细/分阶回调反复比对，因此按行程对象缓存成位图。
    private static readonly IReadOnlyList<RailwaySection> HistoricalLineSections =
        HistoricalLines
            .SelectMany(line => line.Segments.Select(segment => HistoricalSection(line, segment)))
            .ToList();

    private static readonly IReadOnlyDictionary<HistoricalLine, int[]> HistoricalLineSectionIndices =
        BuildHistoricalLineSectionIndices();

    private static readonly IReadOnlyDictionary<HistoricalLine, int> HistoricalLineOrder =
        HistoricalLines
            .Select((line, index) => (Line: line, Index: index))
            .ToDictionary(entry => entry.Line, entry => entry.Index);

    // 每条线路的完成下标只取决于这份行程列表；进度、满分、分阶与明细各问一次，再乘上
    // 8 轮经验回馈，按列表实例缓存后整轮只扫一遍。
    private static readonly ConditionalWeakTable<List<PublicTrip>, int[]> HistoricalCompletionCache = new();

    /// <summary>一条百年线路区段的几何信息：站序区间与所属线路。区段按站序单位记账，
    /// 多趟行程的片段拼起来覆盖 [Low, High] 才算整段走完。</summary>
    private sealed record HistoricalSegmentGeometry(
        IReadOnlyDictionary<string, int> Stations,
        int Low,
        int High,
        int LineIndex)
    {
        public int Length => High - Low;
    }

    // 依赖 routes.db，必须延后到运行时再解析。
    private static readonly Lazy<IReadOnlyList<HistoricalSegmentGeometry?>> HistoricalSegmentGeometries =
        new(BuildHistoricalSegmentGeometries);

    private static IReadOnlyList<HistoricalSegmentGeometry?> BuildHistoricalSegmentGeometries()
    {
        var geometries = new HistoricalSegmentGeometry?[HistoricalLineSections.Count];
        foreach (var line in HistoricalLines)
            foreach (var sectionIndex in HistoricalLineSectionIndices[line])
            {
                var section = HistoricalLineSections[sectionIndex];
                var stations = FamilyChain(section.RouteName) ??
                    RouteStations.Value.GetValueOrDefault(section.RouteName);
                if (stations is null) continue;
                if (!TryRouteStation(stations, section.FromStation, out var from) ||
                    !TryRouteStation(stations, section.ToStation, out var to)) continue;
                var low = Math.Min(from, to);
                var high = Math.Max(from, to);
                if (high <= low) continue;
                geometries[sectionIndex] = new HistoricalSegmentGeometry(
                    stations, low, high, HistoricalLineOrder[line]);
            }
        return geometries;
    }

    private static readonly ConcurrentDictionary<string, int[]> HistoricalSegmentMatchesCache =
        new(StringComparer.Ordinal);

    /// <summary>行程里的线路名能对上哪些历史区段。名字种类很少，按名缓存。</summary>
    private static int[] HistoricalSegmentMatches(string routeName) =>
        HistoricalSegmentMatchesCache.GetOrAdd(routeName, name =>
        {
            var matches = new List<int>();
            for (var index = 0; index < HistoricalLineSections.Count; index++)
                if (RouteNameMatches(name, HistoricalLineSections[index].RouteName))
                    matches.Add(index);
            return matches.ToArray();
        });

    private static IReadOnlyDictionary<HistoricalLine, int[]> BuildHistoricalLineSectionIndices()
    {
        var indices = new Dictionary<HistoricalLine, int[]>();
        var next = 0;
        foreach (var line in HistoricalLines)
        {
            var sections = new int[line.Segments.Count];
            for (var index = 0; index < sections.Length; index++) sections[index] = next++;
            indices[line] = sections;
        }
        return indices;
    }

    /// <summary>每条线路在前若干趟行程里被拼合覆盖完整的最早行程下标；永远覆盖不了为 -1。
    /// 区段按站序单位记账：片断可以来自多趟行程，合起来覆盖整段才算走完。</summary>
    private static int[] HistoricalLineCompletionIndices(List<PublicTrip> trips) =>
        HistoricalCompletionCache.GetValue(trips, source =>
        {
            var geometries = HistoricalSegmentGeometries.Value;
            var covered = new bool[geometries.Count][];
            var coveredCounts = new int[geometries.Count];
            for (var index = 0; index < geometries.Count; index++)
                if (geometries[index] is { } geometry)
                    covered[index] = new bool[geometry.Length];

            var completions = new int[HistoricalLines.Count];
            Array.Fill(completions, -1);
            var pending = HistoricalLines.Select(line => line.Segments.Count).ToArray();
            var remainingLines = pending.Length;
            for (var tripIndex = 0; tripIndex < source.Count && remainingLines > 0; tripIndex++)
            {
                foreach (var span in RouteSpans(source[tripIndex]))
                {
                    foreach (var sectionIndex in HistoricalSegmentMatches(span.RouteName))
                    {
                        if (geometries[sectionIndex] is not { } geometry) continue;
                        var count = coveredCounts[sectionIndex];
                        if (count >= geometry.Length) continue;
                        if (!TryRouteStation(geometry.Stations, span.FromStation, out var from) ||
                            !TryRouteStation(geometry.Stations, span.ToStation, out var to)) continue;
                        var low = Math.Max(Math.Min(from, to), geometry.Low);
                        var high = Math.Min(Math.Max(from, to), geometry.High);
                        if (low >= high) continue;

                        var units = covered[sectionIndex]!;
                        var newlyCovered = 0;
                        for (var unit = low - geometry.Low; unit < high - geometry.Low; unit++)
                        {
                            if (units[unit]) continue;
                            units[unit] = true;
                            newlyCovered++;
                        }
                        if (newlyCovered == 0) continue;
                        count += newlyCovered;
                        coveredCounts[sectionIndex] = count;
                        if (count < geometry.Length) continue;

                        var line = geometry.LineIndex;
                        if (--pending[line] > 0) continue;
                        completions[line] = tripIndex;
                        remainingLines--;
                    }
                    if (remainingLines == 0) break;
                }
            }
            return completions;
        });

    private static int HistoricalLineCompletionIndex(List<PublicTrip> trips, HistoricalLine line) =>
        HistoricalLineCompletionIndices(trips)[HistoricalLineOrder[line]];

    private static int CompletedHistoricalLineCount(IEnumerable<PublicTrip> trips)
    {
        var list = trips as List<PublicTrip> ?? trips.ToList();
        return HistoricalLineCompletionIndices(list).Count(index => index >= 0);
    }

    private static PublicTrip? FirstHistoricalLineCompletion(List<PublicTrip> trips, int target)
    {
        // 线路是否在前 N 趟里全部行经，只取决于各段最早被行经的那趟行程，因此不必
        // 按前缀逐趟重扫：第 target 早的完成点就是解锁行程。
        var completions = HistoricalLineCompletionIndices(trips)
            .Where(index => index >= 0)
            .OrderBy(index => index)
            .ToList();
        return completions.Count >= target ? trips[completions[target - 1]] : null;
    }

    private static PublicTrip? FirstHistoricalLineTrip(List<PublicTrip> trips, HistoricalLine line)
    {
        var index = HistoricalLineCompletionIndex(trips, line);
        return index >= 0 ? trips[index] : null;
    }

    /// <summary>百年长河的明细格式：广三线：广湛高速线（荔湾所—佛山）、广茂线（狮山西所—三水）。</summary>
    private static string HistoricalLineLabel(HistoricalLine line) =>
        $"{line.Name}：" + string.Join("、", line.Segments.Select(segment =>
            $"{segment.Route}（{segment.From}—{segment.To}）"));

    private static IReadOnlyList<AchievementRequirement> HistoricalLineRequirements(
        List<PublicTrip> trips) =>
        HistoricalLines
            .Select(line => new AchievementRequirement(
                line.Name,
                HistoricalLineLabel(line),
                FirstHistoricalLineTrip(trips, line)))
            .ToList();

    /// <summary>「鸟栖泉中」：车次字母（纯数字记为 numeric）。</summary>
    private static string? TrainLetterCategory(PublicTrip trip)
    {
        var train = TrainNumberClassifier.Normalize(trip.TrainNumber);
        if (train.Length == 0) return null;
        return train.All(char.IsAsciiDigit) ? "numeric" : train[..1];
    }

    private static bool ModelBelongsToFamily(TrainModelParseResult model, string family)
    {
        // CR200J1 / CR200J3 是动力车生产厂口径，附表 8 只按 CR200J、CR200J-C 分档，
        // 先折回技术改进型再比较；CR200J1-C 会折成 CR200J-C。
        var normalizedModel = NormalizedModelCode(model.Model);
        var normalizedCode = NormalizedModelCode(model.ModelCode);
        if (EmuFamilyByModel.TryGetValue(model.Model, out var emuFamily) &&
            string.Equals(emuFamily.Series, family, StringComparison.OrdinalIgnoreCase))
            return true;
        if (EmuFamilyByModel.TryGetValue(normalizedModel, out var normalizedFamily) &&
            string.Equals(normalizedFamily.Series, family, StringComparison.OrdinalIgnoreCase))
            return true;
        // 表里也会把具体子型号写在细体列（如 CRH2C、CRH3A-A），此时按型号精确匹配。
        return string.Equals(model.Model, family, StringComparison.OrdinalIgnoreCase) ||
            string.Equals(model.ModelCode, family, StringComparison.OrdinalIgnoreCase) ||
            string.Equals(normalizedModel, family, StringComparison.OrdinalIgnoreCase) ||
            string.Equals(normalizedCode, family, StringComparison.OrdinalIgnoreCase);
    }

    private static bool ModelMatchesLetterRule(TrainModelParseResult model, TrainLetterRule rule)
    {
        if (rule.AnyEmu && model.Category == TrainCategory.EMU) return true;
        if (rule.AnyEarlyEmu && EarlyEmuModels.Any(target =>
            RollingStockModelMatches(model, target.Model))) return true;
        if (rule.AnyCoach && model.Category == TrainCategory.Coach &&
            !(rule.ExcludedCoaches?.Contains(model.Model, StringComparer.OrdinalIgnoreCase) ?? false))
            return true;
        if (rule.Families is { } families && families.Any(family => ModelBelongsToFamily(model, family)))
            return true;
        if (rule.Models is { } models && MatchesAnyModel(model, models)) return true;
        if (rule.OptionalModels is { } optional && MatchesAnyModel(model, optional)) return true;
        return false;
    }

    /// <summary>棚车（P 字头）不参与鸟栖泉中判定。</summary>
    private static bool IsBoxcar(TrainModelParseResult model) =>
        model.Category == TrainCategory.Coach &&
        model.Model.StartsWith("P", StringComparison.OrdinalIgnoreCase);

    /// <summary>型号精确匹配时同样兼容 CR200J1 / CR200J3 的写法。</summary>
    private static bool MatchesAnyModel(
        TrainModelParseResult model, IReadOnlyList<string> models) =>
        models.Contains(model.ModelCode, StringComparer.OrdinalIgnoreCase) ||
        models.Contains(model.Model, StringComparer.OrdinalIgnoreCase) ||
        models.Contains(NormalizedModelCode(model.ModelCode), StringComparer.OrdinalIgnoreCase) ||
        models.Contains(NormalizedModelCode(model.Model), StringComparer.OrdinalIgnoreCase);

    private static bool IsLetterMismatch(PublicTrip trip)
    {
        var letter = TrainLetterCategory(trip);
        if (letter is null) return false;
        var beforeCutover = Departure(trip) < new DateTime(2026, 12, 28);
        var rules = beforeCutover ? BeforeCutoverLetterRules : FromCutoverLetterRules;
        if (!rules.TryGetValue(letter, out var rule)) return false;
        if (rule.YearFrom is int from && Departure(trip).Year < from) return false;
        if (rule.YearTo is int to && Departure(trip).Year > to) return false;
        // 机车与棚车不参与车次字母与车底的匹配：只看动车组与客车。
        var models = TrainModelParser.ParseTrainString(trip.RollingStock)
            .Where(model => model.Category != TrainCategory.Locomotive && !IsBoxcar(model))
            .ToList();
        return models.Count > 0 && !models.Any(model => ModelMatchesLetterRule(model, rule));
    }

    private static int MismatchedLetterCount(IEnumerable<PublicTrip> trips) =>
        trips.Where(IsLetterMismatch)
            .Select(trip => TrainNumberClassifier.Normalize(trip.TrainNumber))
            .Distinct(StringComparer.Ordinal)
            .Count();

    private static PublicTrip? FirstMismatchedLetterCompletion(List<PublicTrip> trips)
    {
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            if (!IsLetterMismatch(trip)) continue;
            var train = TrainNumberClassifier.Normalize(trip.TrainNumber);
            if (seen.Add(train)) return trip;
        }
        return null;
    }

    private static PublicTrip? First(IEnumerable<PublicTrip> trips, Func<PublicTrip, bool> predicate) =>
        trips.FirstOrDefault(predicate);

    /// <summary>「薪火相传」：车次数字部分落在附表1的品牌车次段内，且与行程填写的
    /// 担当客运段（软件内置简称）一致时返回所属客运段。
    /// 2026-11-25 前同时认「以前的其他车次」；国际列车与品牌车次撞号的要单独排除。</summary>
    private static IReadOnlyList<string> PassengerDepotsForTrip(PublicTrip trip)
    {
        var company = trip.CompanyName?.Trim() ?? string.Empty;
        if (company.Length == 0) return [];
        var train = TrainNumberClassifier.Normalize(trip.TrainNumber);
        if (InternationalTrainNumbers.Contains(train)) return [];
        var digits = new string(train.SkipWhile(character => !char.IsAsciiDigit(character))
            .TakeWhile(char.IsAsciiDigit)
            .ToArray());
        if (!int.TryParse(digits, out var number)) return [];
        var depots = new List<string>(2);
        if (PassengerDepotByBrandNumber.TryGetValue(number, out var current) &&
            string.Equals(current, company, StringComparison.Ordinal))
            depots.Add(current);
        if (Departure(trip) < TrainNumberClassifier.ConventionalCutover &&
            LegacyPassengerDepotsByBrandNumber.TryGetValue(number, out var legacy))
        {
            foreach (var depot in legacy)
            {
                if (string.Equals(depot, company, StringComparison.Ordinal) &&
                    !depots.Contains(depot, StringComparer.Ordinal))
                    depots.Add(depot);
            }
        }
        return depots;
    }

    private static int PassengerDepotCount(IEnumerable<PublicTrip> trips) =>
        trips.SelectMany(PassengerDepotsForTrip)
            .Distinct(StringComparer.Ordinal)
            .Count();

    private static PublicTrip? FirstPassengerDepotCompletion(List<PublicTrip> trips, int target)
    {
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            foreach (var depot in PassengerDepotsForTrip(trip)) seen.Add(depot);
            if (seen.Count >= target) return trip;
        }
        return null;
    }

    /// <summary>名单内任意 <paramref name="target"/> 座车站到访的那一趟。</summary>
    private static PublicTrip? FirstStationThresholdCompletion(
        List<PublicTrip> trips, IEnumerable<string> stations, int target)
    {
        var wanted = stations.Select(NormalizedStation).ToHashSet(StringComparer.Ordinal);
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            foreach (var station in new[] { trip.FromStation, trip.ToStation })
            {
                var normalized = NormalizedStation(station);
                if (wanted.Contains(normalized)) seen.Add(normalized);
            }
            if (seen.Count >= target) return trip;
        }
        return null;
    }

    /// <summary>「燕归南浦」：同一车号最多坐过几次；车号只认解析器识别的 Numbers。</summary>
    private static int MaxSameRollingStockNumberCount(IEnumerable<PublicTrip> trips)
    {
        var counts = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        foreach (var trip in trips)
        foreach (var number in SameCarNumberIdentities(trip.RollingStock))
            counts[number] = counts.GetValueOrDefault(number) + 1;
        return counts.Count == 0 ? 0 : counts.Values.Max();
    }

    /// <summary>「燕归南浦」的车号只认内置解析器识别出的 Numbers。
    /// 分隔符规则与车型解析保持一致，不额外猜测未识别的数字。</summary>
    private static HashSet<string> SameCarNumberIdentities(string? value)
    {
        var identities = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var model in TrainModelParser.ParseTrainString(value))
        foreach (var rawNumber in model.Numbers)
        {
            var number = rawNumber.Trim();
            if (number.Length == 0) continue;
            var normalized = number.TrimStart('0');
            identities.Add(normalized.Length > 0 ? normalized : "0");
        }
        return identities;
    }

    private static PublicTrip? FirstSameRollingStockNumberCompletion(
        List<PublicTrip> trips, int target)
    {
        var counts = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        foreach (var trip in trips)
        {
            var reached = false;
            foreach (var number in SameCarNumberIdentities(trip.RollingStock))
            {
                var count = counts.GetValueOrDefault(number) + 1;
                counts[number] = count;
                if (count >= target) reached = true;
            }
            if (reached) return trip;
        }
        return null;
    }

    /// <summary>「恰若彼时」：同一完整行程最多出现过几次。</summary>
    private static int MaxExactRepeatCount(IEnumerable<PublicTrip> trips)
    {
        var counts = new Dictionary<ExactRepeatedTripKey, int>();
        foreach (var trip in trips)
        {
            if (ExactRepeatedTripKeyFor(trip) is not { } key) continue;
            counts[key] = counts.GetValueOrDefault(key) + 1;
        }
        return counts.Count == 0 ? 0 : counts.Values.Max();
    }

    private static PublicTrip? FirstExactRepeatCompletion(List<PublicTrip> trips, int target)
    {
        var counts = new Dictionary<ExactRepeatedTripKey, int>();
        foreach (var trip in trips)
        {
            if (ExactRepeatedTripKeyFor(trip) is not { } key) continue;
            var count = counts.GetValueOrDefault(key) + 1;
            counts[key] = count;
            if (count >= target) return trip;
        }
        return null;
    }

    /// <summary>「恰若彼时」的完整行程指纹；字段没填全或不对号入座的行程没有指纹。</summary>
    private static ExactRepeatedTripKey? ExactRepeatedTripKeyFor(PublicTrip trip)
    {
        if (!CountsTowardRepeatedTrip(trip)) return null;
        if (trip.DepartureTime is not { } departure || trip.ArrivalTime is not { } arrival) return null;
        if (CarriageNumber(trip.SeatNumber) is null || SeatNumberInCarriage(trip.SeatNumber) is null)
            return null;
        var seatType = NormalizedSeatType(trip.SeatType);
        var company = trip.CompanyName?.Trim() ?? string.Empty;
        var via = trip.ViaRoutes?.Trim() ?? string.Empty;
        if (seatType.Length == 0 || company.Length == 0 || via.Length == 0 || trip.Price <= 0)
            return null;
        if (ExactRollingStockIdentity(trip.RollingStock) is not { } rollingStock) return null;
        return new ExactRepeatedTripKey(
            TrainNumberClassifier.Normalize(trip.TrainNumber),
            NormalizedStation(trip.FromStation),
            NormalizedStation(trip.ToStation),
            departure.TimeOfDay,
            arrival.TimeOfDay,
            (arrival.Date - departure.Date).Days,
            via,
            company,
            rollingStock,
            seatType,
            trip.SeatNumber!.Trim(),
            trip.Price);
    }

    /// <summary>车型与车号都要填全，且整段编组都写明了车号。</summary>
    private static string? ExactRollingStockIdentity(string? value)
    {
        var parsed = TrainModelParser.ParseTrainString(value);
        if (parsed.Count == 0 || parsed.Any(model => model.Numbers.Count == 0)) return null;
        return string.Join('+', parsed
            .SelectMany(RollingStockIdentities)
            .OrderBy(identity => identity, StringComparer.OrdinalIgnoreCase));
    }

    /// <summary>「逐梦之路」：25DT 编入普通列车（有非早期动车组的机车牵引）。</summary>
    private static bool UnlocksDreamPath(PublicTrip trip)
    {
        var earlyEmu = EarlyEmuModels
            .Select(target => target.Model)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        foreach (var formation in TrainModelParser.ParseTrainFormations(trip.RollingStock))
        {
            var has25Dt = formation.Any(model => model.Category == TrainCategory.Coach &&
                string.Equals(model.Model, "25DT", StringComparison.OrdinalIgnoreCase));
            if (!has25Dt) continue;
            if (formation.Any(model => model.Category == TrainCategory.Locomotive &&
                !earlyEmu.Contains(model.Model))) return true;
        }
        return false;
    }

    /// <summary>收集到 target 种不同车型的那趟行程。</summary>
    private static PublicTrip? FirstDistinctRollingStockCompletion(
        List<PublicTrip> trips, IReadOnlyList<RollingStockTarget> targets, int target)
    {
        var covered = new HashSet<RollingStockTarget>();
        foreach (var trip in trips)
        {
            covered.UnionWith(RollingStockMatches(trip.RollingStock, targets));
            if (covered.Count >= target) return trip;
        }
        return null;
    }

    private static PublicTrip? FirstCountCompletion(
        IEnumerable<PublicTrip> trips, int target, Func<PublicTrip, bool> predicate)
    {
        var count = 0;
        foreach (var trip in trips)
        {
            if (!predicate(trip)) continue;
            count++;
            if (count >= target) return trip;
        }
        return null;
    }

    private static PublicTrip? FirstStreakCompletion(List<PublicTrip> trips, int targetDays)
    {
        var firstTripByDay = TripDays(trips);
        var streak = 0;
        DateTime? previous = null;
        foreach (var (day, trip) in firstTripByDay)
        {
            streak = previous is not null && (day - previous.Value).Days == 1 ? streak + 1 : 1;
            if (streak >= targetDays) return trip;
            previous = day;
        }
        return null;
    }

    private static PublicTrip? FirstCollectionCompletion(
        IEnumerable<PublicTrip> trips,
        IReadOnlySet<string> required,
        Func<PublicTrip, HashSet<string>> valuesForTrip)
    {
        var collected = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            collected.UnionWith(valuesForTrip(trip));
            if (required.IsSubsetOf(collected)) return trip;
        }
        return null;
    }

    private static HashSet<string> RollingStockMatches(string? value, IEnumerable<string> models)
    {
        var expected = models.ToHashSet(StringComparer.Ordinal);
        return RollingStockModelCodes(value)
            .Where(expected.Contains)
            .ToHashSet(StringComparer.Ordinal);
    }

    private static bool RollingStockMatches(string? value, RollingStockTarget target) =>
        TrainModelParser.ParseTrainString(value).Any(parsed =>
            RollingStockModelMatches(parsed, target.Model) &&
            (target.Number is null ||
             parsed.Numbers.Contains(target.Number, StringComparer.OrdinalIgnoreCase)));

    private static HashSet<RollingStockTarget> RollingStockMatches(
        string? value,
        IEnumerable<RollingStockTarget> targets)
    {
        // 车组串只解析一次：原先逐个 target 调单条重载，同一串会被 ParseTrainString 重复解析。
        var parsed = TrainModelParser.ParseTrainString(value);
        return targets
            .Where(target => parsed.Any(model =>
                RollingStockModelMatches(model, target.Model) &&
                (target.Number is null ||
                 model.Numbers.Contains(target.Number, StringComparer.OrdinalIgnoreCase))))
            .ToHashSet();
    }

    private static bool RollingStockModelMatches(TrainModelParseResult parsed, string model) =>
        NormalizedModelCode(parsed.ModelCode).Equals(model, StringComparison.OrdinalIgnoreCase) ||
        NormalizedModelCode(parsed.Model).Equals(model, StringComparison.OrdinalIgnoreCase);

    /// <summary>动力集中动车组按动力车生产厂分 CR200J1 / CR200J3，技术改进型写作
    /// CR200J1-C、CR200J3-A 等；附表6 只按技术改进型分档，所以识别前把 J1/J3 折回 J。
    /// 只折紧跟 CR200J 之后的 1 或 3：CR200JS-G（双层）与 LCR200J（澜沧号）保持原样。</summary>
    private static string NormalizedModelCode(string model) =>
        model.Length >= 7 &&
        model.StartsWith("CR200J", StringComparison.OrdinalIgnoreCase) &&
        model[6] is '1' or '3' &&
        (model.Length == 7 || model[7] == '-')
            ? "CR200J" + model[7..]
            : model;

    private static IEnumerable<string> RollingStockModelCodes(string? value)
    {
        foreach (var parsed in TrainModelParser.ParseTrainString(value))
        {
            if (parsed.ModelCode.Length > 0)
                yield return NormalizedModelCode(parsed.ModelCode).ToUpperInvariant();
            if (parsed.Model.Length > 0 && !parsed.Model.Equals(parsed.ModelCode, StringComparison.Ordinal))
                yield return NormalizedModelCode(parsed.Model).ToUpperInvariant();
        }
    }

    private static PublicTrip? FirstRollingStockMatch(
        List<PublicTrip> trips,
        IEnumerable<RollingStockTarget> targets)
    {
        var values = targets.ToHashSet();
        return First(trips, trip => RollingStockMatches(trip.RollingStock, values).Count > 0);
    }

    /// <summary>至少收集到 <paramref name="required"/> 个不同车组时返回该次行程。</summary>
    private static PublicTrip? FirstPartialRollingStockCompletion(
        List<PublicTrip> trips,
        IReadOnlyList<RollingStockTarget> targets,
        int required)
    {
        var collected = new HashSet<RollingStockTarget>();
        foreach (var trip in trips)
        {
            collected.UnionWith(RollingStockMatches(trip.RollingStock, targets));
            if (collected.Count >= required) return trip;
        }
        return null;
    }

    private static bool ContainsRollingStock(PublicTrip trip, string value) =>
        RollingStockModelCodes(trip.RollingStock)
            .Any(code => code.Contains(value.ToUpperInvariant(), StringComparison.Ordinal));

    private static bool HasNonAirConditionedCoach(string? value) =>
        TrainModelParser.ParseTrainString(value)
            .Any(model => model.Category == TrainCategory.Coach &&
                NonAirConditionedCoaches.TryGetValue(model.Prefix, out var models) &&
                models.Contains(model.Model));

    private static bool HasBaggageOrPostalCoach(string? value) =>
        TrainModelParser.ParseTrainString(value)
            .Any(model => model.Category == TrainCategory.Coach &&
                (model.Prefix.Equals("XL", StringComparison.OrdinalIgnoreCase) ||
                 model.Prefix.Equals("UZ", StringComparison.OrdinalIgnoreCase)));

    /// <summary>「表里如一」：车次首位是对应日期附表8 里的转义字符，其余为数字。</summary>
    private static bool DisplaysEscapedTrainNumber(PublicTrip trip)
    {
        var train = TrainNumberClassifier.Normalize(trip.TrainNumber);
        if (train.Length < 2) return false;
        var first = train[0];
        if (first is '－' or '—') first = '-';
        if (!train.Skip(1).All(char.IsAsciiDigit)) return false;
        var escapeChars = Departure(trip) < TrainNumberClassifier.ConventionalCutover
            ? "-IPQWEHVBUX"
            : "-IPQWE";
        return escapeChars.Contains(first);
    }

    private static bool IsPushOperationTrain(PublicTrip trip)
    {
        var train = TrainNumberClassifier.Normalize(trip.TrainNumber);
        if (train.StartsWith("F", StringComparison.Ordinal)) return false;
        if (string.IsNullOrWhiteSpace(trip.RollingStock)) return false;
        return trip.RollingStock.Split('/').Any(IsPushFormation);
    }

    /// <summary>机车推进：编组内至少一台机车、至少一节客车，且所有机车都在客车之后。</summary>
    private static bool IsPushFormation(string formation)
    {
        var categories = new List<TrainCategory>();
        foreach (var raw in formation.Split('+'))
        {
            var segment = raw.Trim();
            if (segment.Length == 0) continue;
            foreach (var parsed in TrainModelParser.ParseTrainString(segment))
                categories.Add(parsed.Category);
        }
        if (categories.Count < 2 || categories.Contains(TrainCategory.EMU)) return false;
        var firstLocomotive = categories.IndexOf(TrainCategory.Locomotive);
        var lastCoach = categories.LastIndexOf(TrainCategory.Coach);
        return firstLocomotive >= 0 && lastCoach >= 0 && firstLocomotive > lastCoach;
    }

    /// <summary>重联须发生在同一编组内：跨编组的两个车组号只是中途换了编组，
    /// 不算重联。</summary>
    private static bool HasCoupledEmu(string? value) =>
        TrainModelParser.ParseTrainFormations(value)
            .Any(formation => formation.Any(model =>
                model.Category == TrainCategory.EMU &&
                (model.Numbers.Count > 1 || model.SegmentCount > 1)));

    /// <summary>“换挂”：相邻两个编组之间机车车组完全不同、客车完全相同，且都不含动车组。
    /// 换的是机车本身，所以同一型号换车号（SS8 0001 → SS8 0002）也算，只要没有一台车
    /// 两边都在。</summary>
    private static int LocomotiveChangeCount(string? value)
    {
        var formations = TrainModelParser.ParseTrainFormations(value);
        var count = 0;
        for (var index = 1; index < formations.Count; index++)
            if (IsLocomotiveChange(formations[index - 1], formations[index]))
                count++;
        return count;
    }

    private static bool IsLocomotiveChange(
        IEnumerable<TrainModelParseResult> before,
        IEnumerable<TrainModelParseResult> after)
    {
        if (before.Any(model => model.Category == TrainCategory.EMU) ||
            after.Any(model => model.Category == TrainCategory.EMU))
            return false;
        var beforeLocomotives = LocomotiveIdentities(before);
        var afterLocomotives = LocomotiveIdentities(after);
        if (beforeLocomotives.Count == 0 || afterLocomotives.Count == 0) return false;
        if (beforeLocomotives.Overlaps(afterLocomotives)) return false;
        var beforeCoaches = CoachIdentities(before);
        return beforeCoaches.Count > 0 && beforeCoaches.SetEquals(CoachIdentities(after));
    }

    private static int MaxLocomotiveChangeCount(IEnumerable<PublicTrip> trips) => trips
        .Select(trip => LocomotiveChangeCount(trip.RollingStock))
        .DefaultIfEmpty(0)
        .Max();

    /// <summary>“厄运成双”的换编组：相邻两个含动车组的编组车组号不同即算一次。与
    /// <see cref="HasCoupledEmu"/> 相反，跨编组的不同车组号正是这里要找的东西。</summary>
    private static int EmuFormationChangeCount(string? value)
    {
        var formations = TrainModelParser.ParseTrainFormations(value)
            .Select(EmuIdentities)
            .Where(identities => identities.Count > 0)
            .ToList();
        var count = 0;
        for (var index = 1; index < formations.Count; index++)
            if (!formations[index - 1].SetEquals(formations[index]))
                count++;
        return count;
    }

    private static int MaxEmuFormationChangeCount(IEnumerable<PublicTrip> trips) => trips
        .Select(trip => EmuFormationChangeCount(trip.RollingStock))
        .DefaultIfEmpty(0)
        .Max();

    private static HashSet<string> LocomotiveIdentities(IEnumerable<TrainModelParseResult> formation) =>
        formation
            .Where(model => model.Category == TrainCategory.Locomotive)
            .SelectMany(RollingStockIdentities)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);

    private static HashSet<string> CoachIdentities(IEnumerable<TrainModelParseResult> formation) =>
        formation
            .Where(model => model.Category == TrainCategory.Coach)
            .SelectMany(RollingStockIdentities)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);

    private static HashSet<string> EmuIdentities(IEnumerable<TrainModelParseResult> formation) =>
        formation
            .Where(model => model.Category == TrainCategory.EMU)
            .SelectMany(RollingStockIdentities)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);

    /// <summary>一个车型段的具体身份：有车号就是“型号 车号”，没车号就只是型号。</summary>
    private static IEnumerable<string> RollingStockIdentities(TrainModelParseResult model)
    {
        var code = NormalizedModelCode(model.ModelCode.Length > 0 ? model.ModelCode : model.Model);
        return model.Numbers.Count > 0
            ? model.Numbers.Select(number => $"{code} {number}")
            : [code];
    }

    /// <summary>代用席位：席别里带“代”即可（“硬卧代硬座”“硬座代卧铺”都算）。</summary>
    private static bool IsSubstituteSeat(string? value) => (value ?? string.Empty).Contains('代');

    /// <summary>棚车代客：席别里出现“棚车”即可。棚车不在席别下拉表里，只能靠导入或
    /// 手填进来，落库形态不确定（“棚车”“棚车代硬座”都可能），所以按包含判定。</summary>
    private static bool IsBoxcarSeat(string? value) => (value ?? string.Empty).Contains("棚车");

    /// <summary>加挂车厢：座位号的车厢段写成“加X车”。车厢未知时 App 读写都不保留这个
    /// 前缀，所以历史数据里残留的“加0车”不算加挂。</summary>
    private static bool HasExtraCarriage(string? value)
    {
        var match = Regex.Match(value ?? string.Empty, @"^\s*加(\d+)车");
        return match.Success && match.Groups[1].Value.TrimStart('0').Length > 0;
    }

    private static PublicTrip? FirstRepeatedTripCompletion(List<PublicTrip> trips, int target)
    {
        var counts = new Dictionary<RepeatedTripKey, int>();
        foreach (var trip in trips.Where(CountsTowardRepeatedTrip))
        {
            var key = RepeatedTripKeyFor(trip);
            var count = counts.GetValueOrDefault(key) + 1;
            counts[key] = count;
            if (count >= target) return trip;
        }
        return null;
    }

    /// <summary>「似曾相识」「昨日重现」「恰若彼时」只认真正的对号入座：
    /// 无座、不对号入座、没填具体座号，以及座位号/车厢号为 0（App 里的未知占位）都不计。</summary>
    private static bool CountsTowardRepeatedTrip(PublicTrip trip) =>
        !IsNoSeat(trip) && !IsNonReservedSeat(trip) &&
        SeatCarriageNumber(trip.SeatNumber) is > 0 &&
        SeatNumberInCarriage(trip.SeatNumber) is > 0;

    private static PublicTrip? FirstUniqueRouteMileageCompletion(
        List<PublicTrip> trips, double target)
    {
        var sections = new HashSet<RouteSectionKey>();
        var mileage = 0d;
        foreach (var trip in trips)
        {
            foreach (var segment in RouteSegments(trip))
            {
                if (segment.MileageKm <= 0 || !sections.Add(RouteSectionKeyFor(segment))) continue;
                mileage += segment.MileageKm;
            }
            if (mileage >= target) return trip;
        }
        return null;
    }

    private static double UniqueRouteMileage(List<PublicTrip> trips)
    {
        var sections = new HashSet<RouteSectionKey>();
        var mileage = 0d;
        foreach (var segment in trips.SelectMany(RouteSegments))
        {
            if (segment.MileageKm <= 0 || !sections.Add(RouteSectionKeyFor(segment))) continue;
            mileage += segment.MileageKm;
        }
        return mileage;
    }

    private static RouteSectionKey RouteSectionKeyFor(RouteSegment segment)
    {
        var first = NormalizedStation(segment.FromStation);
        var second = NormalizedStation(segment.ToStation);
        if (StringComparer.Ordinal.Compare(first, second) > 0) (first, second) = (second, first);
        return new RouteSectionKey(CanonicalRouteName(segment.RouteName), first, second);
    }

    private static RepeatedTripKey RepeatedTripKeyFor(PublicTrip trip)
    {
        var departure = trip.DepartureTime;
        var arrival = trip.ArrivalTime;
        return new RepeatedTripKey(
            trip.TrainNumber.Trim().ToUpperInvariant(),
            RollingStockModel(trip.RollingStock),
            trip.CompanyName?.Trim() ?? string.Empty,
            trip.FromStation.Trim(),
            trip.ToStation.Trim(),
            departure?.TimeOfDay,
            arrival?.TimeOfDay,
            departure is null || arrival is null ? null : (arrival.Value.Date - departure.Value.Date).Days,
            trip.MileageKm,
            trip.ViaRoutes.Trim(),
            trip.SeatType?.Trim() ?? string.Empty,
            trip.SeatNumber?.Trim() ?? string.Empty,
            trip.Price);
    }

    private static string RollingStockModel(string? value)
    {
        var models = TrainModelParser.ParseTrainString(value)
            .Select(model => NormalizedModelCode(model.ModelCode).ToUpperInvariant())
            .Where(model => model.Length > 0)
            .ToArray();
        return models.Length == 0 ? string.Empty : string.Join('+', models);
    }

    private static PublicTrip? FirstDistinctTrainCountForRoute(List<PublicTrip> trips, int target)
    {
        var trainsByRoute = new Dictionary<(string From, string To), HashSet<string>>();
        foreach (var trip in trips)
        {
            var from = NormalizedStation(trip.FromStation);
            var to = NormalizedStation(trip.ToStation);
            var train = WhitespaceRegex().Replace(trip.TrainNumber, string.Empty).ToUpperInvariant();
            if (from.Length == 0 || to.Length == 0 || train.Length == 0) continue;
            var key = (from, to);
            if (!trainsByRoute.TryGetValue(key, out var trains))
            {
                trains = new HashSet<string>(StringComparer.Ordinal);
                trainsByRoute[key] = trains;
            }
            trains.Add(train);
            if (trains.Count >= target) return trip;
        }
        return null;
    }

    private static HashSet<string> EmuMatches(string? value)
    {
        var models = RollingStockModelCodes(value).ToHashSet(StringComparer.OrdinalIgnoreCase);
        return EmuModelFamilies
            .Where(family => family.Models.Any(models.Contains))
            .Select(family => family.Series)
            .ToHashSet(StringComparer.Ordinal);
    }

    private static HashSet<string> SmallEmuMatches(string? value)
    {
        var models = RollingStockModelCodes(value).ToHashSet(StringComparer.OrdinalIgnoreCase);
        return EmuModelFamilies
            .SelectMany(family => family.Models)
            .Where(models.Contains)
            .ToHashSet(StringComparer.Ordinal);
    }

    private static HashSet<string> UnifiedCoachMatches(string? value) =>
        RollingStockModelCodes(value)
            .Select(Normalized25SeriesCode)
            .Where(UnifiedCoachModels.Contains)
            .ToHashSet(StringComparer.Ordinal);

    /// <summary>「五彩斑斓」「悠游自在」把 19K、19T 分别视作 25K、25T。</summary>
    private static string Normalized25SeriesCode(string code) => code.ToUpperInvariant() switch
    {
        "19K" => "25K",
        "19T" => "25T",
        _ => code
    };

    private static HashSet<string> Regular25Matches(string? value) =>
        RollingStockModelCodes(value)
            .Select(Normalized25SeriesCode)
            .Where(Regular25Models.Contains)
            .ToHashSet(StringComparer.Ordinal);

    /// <summary>行程里出现的 (子型号, 车组号) 对。车组号按十进制整数归一，故附表里的
    /// "0207" 与 "207" 视作同一车组；解析不出数字的条目直接丢弃。</summary>
    private static IEnumerable<(string Model, int Number)> EmuSetNumbers(string? value)
    {
        foreach (var parsed in TrainModelParser.ParseTrainString(value))
        {
            if (parsed.Category != TrainCategory.EMU) continue;
            var model = NormalizedModelCode(parsed.ModelCode.Length > 0 ? parsed.ModelCode : parsed.Model);
            if (model.Length == 0) continue;
            foreach (var number in parsed.Numbers)
                if (int.TryParse(number, out var setNumber))
                    yield return (model, setNumber);
        }
    }

    private static Dictionary<string, HashSet<int>> CoveredEmuSets(IEnumerable<PublicTrip> trips)
    {
        var covered = new Dictionary<string, HashSet<int>>(StringComparer.OrdinalIgnoreCase);
        foreach (var trip in trips)
            foreach (var (model, number) in EmuSetNumbers(trip.RollingStock))
            {
                if (!covered.TryGetValue(model, out var numbers))
                    covered[model] = numbers = [];
                numbers.Add(number);
            }
        return covered;
    }

    /// <summary>该子型号的全部载客车组是否都坐过（附表6 的区间须被完整覆盖）。</summary>
    private static bool IsFleetComplete(string model, IReadOnlySet<int> numbers) =>
        EmuSetCatalog.TryGetValue(model, out var spans) &&
        spans.Count > 0 &&
        spans.All(span => Enumerable
            .Range(span.From, span.To - span.From + 1)
            .All(numbers.Contains));

    /// <summary>该大类下全部子型号是否都已集齐。没在附表6 里登记的子型号不参与判定，
    /// 免得某个大类被一个无据可查的型号永久卡死。</summary>
    private static bool IsFamilyFleetComplete(
        EmuModelFamily family,
        IReadOnlyDictionary<string, HashSet<int>> covered)
    {
        var catalogued = family.Models.Where(EmuSetCatalog.ContainsKey).ToArray();
        return catalogued.Length > 0
            && catalogued.All(model =>
                covered.TryGetValue(model, out var numbers) && IsFleetComplete(model, numbers));
    }

    private static int CompleteEmuFamilyCount(IEnumerable<PublicTrip> trips)
    {
        var covered = CoveredEmuSets(trips);
        return EmuModelFamilies.Count(family => IsFamilyFleetComplete(family, covered));
    }

    private static PublicTrip? FirstCompleteEmuFamily(List<PublicTrip> trips)
    {
        var covered = new Dictionary<string, HashSet<int>>(StringComparer.OrdinalIgnoreCase);
        var complete = new HashSet<EmuModelFamily>();
        foreach (var trip in trips)
        {
            var touched = new HashSet<EmuModelFamily>();
            foreach (var (model, number) in EmuSetNumbers(trip.RollingStock))
            {
                if (!covered.TryGetValue(model, out var numbers))
                    covered[model] = numbers = [];
                if (numbers.Add(number) && EmuFamilyByModel.TryGetValue(model, out var family))
                    touched.Add(family);
            }
            foreach (var family in touched)
                if (!complete.Contains(family) && IsFamilyFleetComplete(family, covered))
                    complete.Add(family);
            if (complete.Count > 0) return trip;
        }
        return null;
    }

    /// <summary>“其利断金”要的是同时牵引，故按编组分别计数后取最大值：中途换挂
    /// 机车（各编组各一台）不算双机。机车上按台数计——同一型号写成两个车号
    /// （HXD1D 0001&amp;0002）就是两台重联机车。</summary>
    /// <summary>「其利断金」只算编组最前端连续相邻的机车——车前一台本务加尾部补机不算多机牵引。</summary>
    private static int LocomotiveCount(string? value) =>
        TrainModelParser.ParseTrainFormations(value)
            .Select(formation =>
            {
                var count = 0;
                foreach (var model in formation)
                {
                    if (model.Category != TrainCategory.Locomotive) break;
                    count += Math.Max(model.Numbers.Count, 1);
                }
                return count;
            })
            .DefaultIfEmpty(0)
            .Max();

    private static int MaxLocomotiveCount(IEnumerable<PublicTrip> trips) => trips
        .Select(trip => LocomotiveCount(trip.RollingStock))
        .DefaultIfEmpty(0)
        .Max();

    private static HashSet<string> SeatTypeMatches(PublicTrip trip)
    {
        // 无座是入座方式而不是席别，站票只点亮「无座」这一项，不再计入票面席别。
        if (IsNoSeat(trip)) return new HashSet<string>(StringComparer.Ordinal) { "无座" };
        var normalized = NormalizedSeatType(trip.SeatType);
        return RegularSeatTypes.Where(seat => seat == normalized).ToHashSet(StringComparer.Ordinal);
    }

    /// <summary>无座：座位号里带“无座”即算（“无座”“2车无座”“99车无座”），与席别无关。
    /// 旧数据里有把无座写进席别的（“无座”“二等座无座”），一并兼容。</summary>
    private static bool IsNoSeat(PublicTrip trip) =>
        (trip.SeatNumber ?? string.Empty).Contains("无座", StringComparison.Ordinal) ||
        (trip.SeatType ?? string.Empty).Contains("无座", StringComparison.Ordinal);

    /// <summary>不对号入座：座位号里带“不对号”即算（“加3车不对号入座”“99车不对号入座”）。</summary>
    private static bool IsNonReservedSeat(PublicTrip trip) =>
        (trip.SeatNumber ?? string.Empty).Contains("不对号", StringComparison.Ordinal) ||
        (trip.SeatType ?? string.Empty).Contains("不对号", StringComparison.Ordinal);

    /// <summary>「象塔一隅」「左右为难」的分母：只数确实有座位的二等座行程。
    /// 无座与不对号入座既不会落座某排，也不该抬高 1/3 的门槛。</summary>
    private static bool CountsTowardSeatRow(PublicTrip trip) =>
        NormalizedSeatType(trip.SeatType) == "二等座" && !IsNoSeat(trip) && !IsNonReservedSeat(trip);

    private static string NormalizedSeatType(string? value)
    {
        var normalized = Regex.Replace(value?.Trim() ?? string.Empty, "[上中下]铺$", string.Empty);
        // 「车体席别代席别」（如硬卧代硬座）表示实际按后一个席别乘车，成就照后者判定。
        // 中文席别名不含「代」，所以不必维护白名单，取最后一个「代」之后即可。
        var proxy = normalized.LastIndexOf('代');
        return proxy > 0 && proxy < normalized.Length - 1 ? normalized[(proxy + 1)..] : normalized;
    }

    /// <summary>「夜半钟声」：00:00 至 05:00（含 05:00）上车或下车即可。</summary>
    private static bool UnlocksMidnightBoarding(PublicTrip trip) =>
        InMidnightWindow(Departure(trip)) ||
        (trip.ArrivalTime is DateTime arrival && InMidnightWindow(arrival));

    private static bool InMidnightWindow(DateTime value) =>
        value.TimeOfDay <= TimeSpan.FromHours(5);

    /// <summary>乘降都在 00:00 至 05:00 的单程，用于附加经验。</summary>
    private static bool MidnightWindowBoth(PublicTrip trip) =>
        trip.ArrivalTime is DateTime arrival &&
        InMidnightWindow(Departure(trip)) && InMidnightWindow(arrival);

    /// <summary>「夜半钟声」的附加经验：乘降都在 00:00 至 05:00 时，同日 10 点，跨日 15 点。</summary>
    private static int MidnightBoardingBonus(List<PublicTrip> trips)
    {
        var best = 0;
        foreach (var trip in trips)
        {
            if (!MidnightWindowBoth(trip)) continue;
            var sameDay = Departure(trip).Date == trip.ArrivalTime!.Value.Date;
            best = Math.Max(best, sameDay ? 10 : 15);
        }
        return best;
    }

    private static bool UnlocksWallFacingSeat(PublicTrip trip)
    {
        if (NormalizedSeatType(trip.SeatType) != "二等座") return false;
        if (TrainModelParser.ParseTrainString(trip.RollingStock).Any(model =>
            model.Model.StartsWith("CRH2", StringComparison.OrdinalIgnoreCase) ||
            model.Model.StartsWith("CRH380A", StringComparison.OrdinalIgnoreCase)))
            return false;
        var seat = (trip.SeatNumber ?? string.Empty).Replace(" ", string.Empty).ToUpperInvariant();
        var match = Regex.Match(seat, @"车(\d{1,2})([A-F])");
        if (!match.Success) return false;
        var row = int.Parse(match.Groups[1].Value);
        return row is 1 or 18 && match.Groups[2].Value is "A" or "F";
    }

    private static PublicTrip? FirstStationCompletion(List<PublicTrip> trips, int target)
    {
        var stations = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            AddStation(stations, trip.FromStation);
            AddStation(stations, trip.ToStation);
            if (stations.Count >= target) return trip;
        }
        return null;
    }

    /// <summary>百站印记：按首次到访顺序列出前 100 座车站及对应的那趟行程。</summary>
    private static IReadOnlyList<AchievementTripHighlight> HundredStationsHighlights(
        List<PublicTrip> trips)
    {
        var stations = new HashSet<string>(StringComparer.Ordinal);
        var highlights = new List<AchievementTripHighlight>();
        foreach (var trip in trips)
        {
            foreach (var raw in new[] { trip.FromStation, trip.ToStation })
            {
                var station = raw.Trim();
                if (station.Length == 0 || !stations.Add(station)) continue;
                highlights.Add(new AchievementTripHighlight(
                    $"第 {highlights.Count + 1} 站 · {station}", trip));
                if (highlights.Count >= 100) return highlights;
            }
        }
        return highlights;
    }

    private static PublicTrip? FirstStationVisit(List<PublicTrip> trips, IEnumerable<string> targets)
    {
        var values = targets.ToHashSet(StringComparer.Ordinal);
        return First(trips, trip => values.Contains(NormalizedStation(trip.FromStation)) ||
            values.Contains(NormalizedStation(trip.ToStation)));
    }

    /// <summary>名单内至少有 <paramref name="target"/> 座车站到访的那一趟（「有容乃大」）。</summary>
    private static PublicTrip? FirstStationListCompletion(
        List<PublicTrip> trips,
        IReadOnlyList<string> stations,
        int target)
    {
        var targets = stations.Select(NormalizedStation).ToHashSet(StringComparer.Ordinal);
        var visited = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            foreach (var raw in new[] { trip.FromStation, trip.ToStation })
            {
                var station = NormalizedStation(raw);
                if (targets.Contains(station)) visited.Add(station);
            }
            if (visited.Count >= target) return trip;
        }
        return null;
    }

    /// <summary>这趟行程到访的别国首都车站（按 ForeignCapitals 的键去重，同一城市的
    /// 多个车站只算一项）。</summary>
    private static HashSet<string> ForeignCapitalMatches(PublicTrip trip)
    {
        var stations = new[] { NormalizedStation(trip.FromStation), NormalizedStation(trip.ToStation) };
        return ForeignCapitals
            .Where(capital => capital.Aliases.Any(alias =>
                stations.Any(station => station.Contains(alias, StringComparison.Ordinal))))
            .Select(capital => capital.Key)
            .ToHashSet(StringComparer.Ordinal);
    }

    private static int ForeignCapitalCount(IEnumerable<PublicTrip> trips) =>
        trips.SelectMany(ForeignCapitalMatches).ToHashSet(StringComparer.Ordinal).Count;

    private static PublicTrip? FirstForeignCapitalCompletion(List<PublicTrip> trips, int target)
    {
        var visited = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            visited.UnionWith(ForeignCapitalMatches(trip));
            if (visited.Count >= target) return trip;
        }
        return null;
    }

    // 附表 5 有二百多座车站，逐趟线性扫一遍太贵；按站名（含旧名别名）建索引直接查。
    private static readonly IReadOnlyDictionary<string, IReadOnlyList<CapitalStation>> CapitalStationsByName =
        BuildCapitalStationIndex();

    private static IReadOnlyDictionary<string, IReadOnlyList<CapitalStation>> BuildCapitalStationIndex()
    {
        var index = new Dictionary<string, List<CapitalStation>>(StringComparer.Ordinal);
        foreach (var capital in CapitalStations)
        {
            AddCapitalStation(index, capital.Station, capital);
            foreach (var alias in capital.Aliases) AddCapitalStation(index, alias, capital);
        }
        return index.ToDictionary(
            entry => entry.Key,
            entry => (IReadOnlyList<CapitalStation>)entry.Value,
            StringComparer.Ordinal);
    }

    private static void AddCapitalStation(
        Dictionary<string, List<CapitalStation>> index, string station, CapitalStation capital)
    {
        if (!index.TryGetValue(station, out var capitals)) index[station] = capitals = [];
        if (!capitals.Contains(capital)) capitals.Add(capital);
    }

    /// <summary>这趟行程到访的附表5 车站（站名与旧站名都按归一化后精确比对）。</summary>
    private static IEnumerable<CapitalStation> CapitalStationsVisitedBy(PublicTrip trip)
    {
        var visited = new List<CapitalStation>(2);
        foreach (var station in new[]
                 {
                     NormalizedStation(trip.FromStation),
                     NormalizedStation(trip.ToStation)
                 })
        {
            if (!CapitalStationsByName.TryGetValue(station, out var capitals)) continue;
            foreach (var capital in capitals)
                if (!visited.Contains(capital)) visited.Add(capital);
        }
        return visited;
    }

    private static HashSet<string> CapitalCitiesFor(PublicTrip trip) =>
        CapitalStationsVisitedBy(trip)
            .Select(capital => capital.City)
            .ToHashSet(StringComparer.Ordinal);

    private static HashSet<string> RequiredCapitalStationsFor(PublicTrip trip) =>
        CapitalStationsVisitedBy(trip)
            .Where(capital => capital.Required)
            .Select(capital => capital.Station)
            .ToHashSet(StringComparer.Ordinal);

    private static int CapitalCityCount(IEnumerable<PublicTrip> trips) =>
        trips.SelectMany(CapitalCitiesFor).ToHashSet(StringComparer.Ordinal).Count;

    private static int CapitalStationCount(IEnumerable<PublicTrip> trips) =>
        trips.SelectMany(RequiredCapitalStationsFor).ToHashSet(StringComparer.Ordinal).Count;

    private static PublicTrip? FirstCapitalCityCompletion(List<PublicTrip> trips, int target) =>
        FirstCollectedCompletion(trips, CapitalCitiesFor, target);

    private static PublicTrip? FirstCapitalStationCompletion(List<PublicTrip> trips, int target) =>
        FirstCollectedCompletion(trips, RequiredCapitalStationsFor, target);

    private static PublicTrip? FirstCollectedCompletion(
        List<PublicTrip> trips,
        Func<PublicTrip, HashSet<string>> collectedBy,
        int target)
    {
        var collected = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            collected.UnionWith(collectedBy(trip));
            if (collected.Count >= target) return trip;
        }
        return null;
    }

    /// <summary>「四重存在」：车组号为四位相同数字（1111、2222、5555…）。</summary>
    private static bool HasQuadrupleSetNumber(string? value) =>
        TrainModelParser.ParseTrainString(value).Any(parsed =>
            parsed.Category == TrainCategory.EMU &&
            parsed.Numbers.Any(number =>
                number.Length == 4 && number.All(digit => digit == number[0])));

    private static bool UnlocksAllAlone(PublicTrip trip) =>
        HasLonelyCarriage(trip.RollingStock) || RidesEleventhCarriageOf1111(trip);

    /// <summary>「茕茕孑立」的第一种解锁方式：坐过车号 111111 的 RZ25K 车厢。</summary>
    private static bool HasLonelyCarriage(string? value) =>
        RollingStockMatches(value, new RollingStockTarget("RZ25K", "111111"));

    /// <summary>第二种解锁方式：坐 CR400AF-AS-1111 的 11 车厢。车组号同样按
    /// RollingStockTarget 判，只有座位号里的车厢段是另一条线（车组号对了还得在 11 车）。</summary>
    private static bool RidesEleventhCarriageOf1111(PublicTrip trip) =>
        CarriageNumber(trip.SeatNumber) == 11 &&
        RollingStockMatches(trip.RollingStock, new RollingStockTarget("CR400AF-AS", "1111"));

    /// <summary>座位号里的车厢号（“11车11号”）。加挂车厢单独编号、不属于车组的第 11 车厢，
    /// 所以“加X车”一律不算。</summary>
    private static int? CarriageNumber(string? value)
    {
        var match = Regex.Match(value ?? string.Empty, @"^\s*(\d+)\s*车");
        return match.Success && int.TryParse(match.Groups[1].Value, out var carriage)
            ? carriage
            : null;
    }

    /// <summary>车厢号，包含“加X车”（重复行程只排除 0 号未知，加挂车厢照常参与）。</summary>
    private static int? SeatCarriageNumber(string? value) =>
        CarriageNumber(Regex.Replace(value ?? string.Empty, @"^\s*加", string.Empty));

    /// <summary>座位号里的座号（“11车11A”取 11，后缀不限）。</summary>
    private static int? SeatNumberInCarriage(string? value)
    {
        var seat = Regex.Replace(value ?? string.Empty, @"^\s*加?\d+\s*车", string.Empty);
        var match = Regex.Match(seat, @"^\s*(\d+)");
        return match.Success && int.TryParse(match.Groups[1].Value, out var number)
            ? number
            : null;
    }

    /// <summary>「茕茕孑立」的附加经验：解锁那趟行程的座号是 11，或乘车日期是 11 月 11 日，
    /// 每满足一项加 10 点（总上限由定义的 MaxExperience 兜底）。</summary>
    private static int AllAloneBonus(List<PublicTrip> trips)
    {
        if (First(trips, UnlocksAllAlone) is not { } trip) return 0;
        var bonus = 0;
        if (SeatNumberInCarriage(trip.SeatNumber) == 11) bonus += 10;
        var departure = Departure(trip);
        if (departure.Month == 11 && departure.Day == 11) bonus += 10;
        return bonus;
    }

    private static PublicTrip? FirstStationPairWithin(
        List<PublicTrip> trips, string first, string second, TimeSpan maxWindow)
    {
        var targets = new HashSet<string>([NormalizedStation(first), NormalizedStation(second)], StringComparer.Ordinal);
        var latest = new Dictionary<string, StationVisit>(StringComparer.Ordinal);
        foreach (var visit in StationVisits(trips))
        {
            if (!targets.Contains(visit.Station)) continue;
            latest[visit.Station] = visit;
            var other = targets.First(station => station != visit.Station);
            if (latest.TryGetValue(other, out var otherVisit) && visit.Time - otherVisit.Time <= maxWindow)
                return visit.Trip;
        }
        return null;
    }

    private static double ShortestStationPairWindowDays(
        List<PublicTrip> trips,
        string first,
        string second)
    {
        var targets = new HashSet<string>(
            [NormalizedStation(first), NormalizedStation(second)],
            StringComparer.Ordinal);
        var latest = new Dictionary<string, StationVisit>(StringComparer.Ordinal);
        var shortest = double.MaxValue;
        foreach (var visit in StationVisits(trips))
        {
            if (!targets.Contains(visit.Station)) continue;
            latest[visit.Station] = visit;
            var other = targets.First(station => station != visit.Station);
            if (!latest.TryGetValue(other, out var otherVisit)) continue;
            var firstVisit = visit.Time <= otherVisit.Time ? visit : otherVisit;
            var secondVisit = visit.Time <= otherVisit.Time ? otherVisit : visit;
            shortest = Math.Min(shortest, (secondVisit.Time - firstVisit.Time).TotalDays);
        }
        return shortest == double.MaxValue ? 0 : shortest;
    }

    private static double ShortestFourExtremesWindowDays(List<PublicTrip> trips) =>
        ShortestStationSetWindowDays(trips, FourExtremesStations);

    /// <summary>名单内每座站都到访过之后，「最晚减最早」的最小天数——不限制完成窗口。</summary>
    private static double ShortestStationSetWindowDays(
        List<PublicTrip> trips, IEnumerable<string> stations)
    {
        var targets = stations.Select(NormalizedStation).ToHashSet(StringComparer.Ordinal);
        var latest = new Dictionary<string, DateTime>(StringComparer.Ordinal);
        var shortest = double.MaxValue;
        foreach (var visit in StationVisits(trips))
        {
            if (!targets.Contains(visit.Station)) continue;
            latest[visit.Station] = visit.Time;
            if (latest.Count < targets.Count) continue;
            // 车站顺序随行程先后，窗口与录入顺序无关，取绝对天数。
            var span = Math.Abs((latest.Values.Max() - latest.Values.Min()).TotalDays);
            shortest = Math.Min(shortest, span);
        }
        return shortest == double.MaxValue ? 0 : shortest;
    }

    private static PublicTrip? FirstFourExtremesCompletion(
        List<PublicTrip> trips,
        TimeSpan maxWindow) =>
        FirstStationSetCompletion(trips, FourExtremesStations, maxWindow);

    /// <summary>名单内车站全部到访的那一趟；<paramref name="maxWindow"/> 之外到访的不算。</summary>
    private static PublicTrip? FirstStationSetCompletion(
        List<PublicTrip> trips,
        IEnumerable<string> stations,
        TimeSpan maxWindow)
    {
        var targets = stations.Select(NormalizedStation).ToHashSet(StringComparer.Ordinal);
        for (var end = 0; end < trips.Count; end++)
        {
            var endTime = Departure(trips[end]);
            var visited = new HashSet<string>(StringComparer.Ordinal);
            for (var start = end; start >= 0; start--)
            {
                if (endTime - Departure(trips[start]) > maxWindow) break;
                foreach (var station in new[]
                         {
                             NormalizedStation(trips[start].FromStation),
                             NormalizedStation(trips[start].ToStation)
                         })
                    if (targets.Contains(station)) visited.Add(station);
            }
            if (targets.IsSubsetOf(visited)) return trips[end];
        }
        return null;
    }

    private static PublicTrip? FirstStationPairCompletion(
        List<PublicTrip> trips, string first, string second)
    {
        var targets = new HashSet<string>([NormalizedStation(first), NormalizedStation(second)], StringComparer.Ordinal);
        var visited = new HashSet<string>(StringComparer.Ordinal);
        foreach (var visit in StationVisits(trips))
        {
            if (!targets.Contains(visit.Station)) continue;
            visited.Add(visit.Station);
            if (targets.IsSubsetOf(visited)) return visit.Trip;
        }
        return null;
    }


    private static string TrainDigits(string? trainNumber)
    {
        var train = TrainNumberClassifier.Normalize(trainNumber);
        return Regex.Replace(train, "[^0-9]", string.Empty);
    }

    /// <summary>「红日初升」：在 12 月 26 日乘坐车次数字部分为 1893 的列车。</summary>
    private static bool UnlocksRedSunRising(PublicTrip trip)
    {
        var departure = Departure(trip);
        return departure.Month == 12 && departure.Day == 26 && TrainDigits(trip.TrainNumber) == "1893";
    }

    /// <summary>「食为大事」：CA 餐车车厢（任一日期、车型），或 9 号车厢为餐车的 CRH 系列。</summary>
    private static bool IsDiningCarSeat(PublicTrip trip)
    {
        var models = TrainModelParser.ParseTrainString(trip.RollingStock);
        if (models.Any(model => model.Category == TrainCategory.Coach &&
                model.Prefix.Equals("CA", StringComparison.OrdinalIgnoreCase)))
            return true;
        return CarriageNumber(trip.SeatNumber) == 9 && models.Any(model =>
            model.Category == TrainCategory.EMU && EmuDiningCarSeries.Contains(model.Model));
    }

    /// <summary>「严丝合缝」：车次数字部分恰好等于所乘区间里程。</summary>
    private static bool IsExactMileageTrain(PublicTrip trip)
    {
        var mileage = trip.MileageKm;
        if (!(mileage > 0) || Math.Abs(mileage - Math.Round(mileage)) > 1e-6) return false;
        var digits = TrainDigits(trip.TrainNumber);
        return digits.Length > 0 && int.TryParse(digits, NumberStyles.None, CultureInfo.InvariantCulture, out var number) &&
            Math.Abs(mileage - number) < 1e-6;
    }

    private static readonly ConditionalWeakTable<List<PublicTrip>, ExactMileageSummary> ExactMileageCache = new();
    private sealed record ExactMileageSummary(bool HasExact, bool HasFullRoute);

    private static ExactMileageSummary ExactMileageFor(List<PublicTrip> trips) =>
        ExactMileageCache.GetValue(trips, source =>
        {
            var hasExact = false;
            var hasFull = false;
            foreach (var trip in source)
            {
                if (!IsExactMileageTrain(trip)) continue;
                hasExact = true;
                if (IsExactMileageFullRoute(trip))
                {
                    hasFull = true;
                    break;
                }
            }
            return new ExactMileageSummary(hasExact, hasFull);
        });

    private static bool HasExactMileageTrain(List<PublicTrip> trips) => ExactMileageFor(trips).HasExact;

    private static int ExactMileageFullRouteBonus(List<PublicTrip> trips) =>
        ExactMileageFor(trips).HasFullRoute ? 15 : 0;

    private static bool IsExactMileageFullRoute(PublicTrip trip)
    {
        var version = ResolveTimetableVersion(Departure(trip));
        if (version is null) return false;
        var train = TrainNumberClassifier.Normalize(trip.TrainNumber);
        if (train.Length == 0) return false;
        var from = NormalizedStation(trip.FromStation);
        var to = NormalizedStation(trip.ToStation);
        if (from.Length == 0 || to.Length == 0) return false;
        return TimetableTrainEndpoints(version, train).Any(endpoint =>
            NormalizedStation(endpoint.Origin) == from &&
            NormalizedStation(endpoint.Terminus) == to);
    }

    private static IReadOnlyList<AchievementRequirement> ExactMileageRequirements(List<PublicTrip> trips) =>
    [
        new("exact-mileage", "车次数字等于区间里程",
            First(trips, IsExactMileageTrain)),
        new("exact-mileage-full-route", "所乘区间恰为该车次的全程",
            First(trips, IsExactMileageFullRoute))
    ];

    private sealed record TimetableEndpoint(string Origin, string Terminus);

    private static readonly object TimetableGate = new();
    private static readonly ConcurrentDictionary<(string Version, string Train), IReadOnlyList<TimetableEndpoint>>
        TimetableEndpointCache = new();

    private static string? ResolveTimetableDirectory()
    {
        var configured = TimetableDirectory;
        if (!string.IsNullOrWhiteSpace(configured) && Directory.Exists(configured)) return configured;
        foreach (var start in new[] { AppContext.BaseDirectory, Directory.GetCurrentDirectory() })
        {
            for (var directory = new DirectoryInfo(start); directory is not null; directory = directory.Parent)
            {
                var candidate = Path.Combine(directory.FullName, "timetables");
                if (Directory.Exists(candidate)) return candidate;
            }
        }
        return null;
    }

    private static string? ResolveTimetableVersion(DateTime date)
    {
        var directory = ResolveTimetableDirectory();
        if (directory is null) return null;
        var versions = new List<(DateTime Day, string Version)>();
        foreach (var path in Directory.EnumerateFiles(directory, "*.db"))
        {
            var version = Path.GetFileNameWithoutExtension(path);
            if (DateTime.TryParseExact(version, "yyyy.MM.dd", CultureInfo.InvariantCulture,
                    DateTimeStyles.None, out var day))
                versions.Add((day.Date, version));
        }
        if (versions.Count == 0) return null;
        versions.Sort((first, second) =>
        {
            var byDate = first.Day.CompareTo(second.Day);
            return byDate != 0 ? byDate : string.CompareOrdinal(first.Version, second.Version);
        });

        var target = date.Date;
        foreach (var (day, version) in versions)
        {
            if (day < target) continue;
            if ((day - target).TotalDays <= 31) return version;
            break;
        }

        var best = versions[0];
        var bestDistance = Math.Abs((best.Day - target).TotalDays);
        foreach (var candidate in versions.Skip(1))
        {
            var distance = Math.Abs((candidate.Day - target).TotalDays);
            if (distance < bestDistance)
            {
                best = candidate;
                bestDistance = distance;
            }
        }
        return best.Version;
    }

    private static IReadOnlyList<TimetableEndpoint> TimetableTrainEndpoints(string version, string train)
    {
        return TimetableEndpointCache.GetOrAdd((version, train), key =>
        {
            var directory = ResolveTimetableDirectory();
            if (directory is null) return [];
            var path = Path.Combine(directory, key.Version + ".db");
            if (!File.Exists(path)) return [];
            try
            {
                using var connection = new SqliteConnection(
                    new SqliteConnectionStringBuilder
                    {
                        DataSource = path,
                        Mode = SqliteOpenMode.ReadOnly,
                        Pooling = false
                    }.ToString());
                connection.Open();
                using var command = connection.CreateCommand();
                command.CommandText = $"""
                    WITH {TrainTimetableService.PairsCteFromTrains}
                    SELECT trim(t.origin), trim(t.terminus)
                    FROM pairs p
                    JOIN trains t ON t.train_no = p.winner
                    WHERE p.code1 = $train OR p.code2 = $train;
                    """;
                command.Parameters.AddWithValue("$train", key.Train);
                var endpoints = new List<TimetableEndpoint>();
                using var reader = command.ExecuteReader();
                while (reader.Read())
                    endpoints.Add(new TimetableEndpoint(reader.GetString(0), reader.GetString(1)));
                return endpoints;
            }
            catch (SqliteException)
            {
                return [];
            }
        });
    }

    /// <summary>「百花齐放」：行程担当公司命中的地方铁路公司。</summary>
    private static HashSet<string> LocalRailwayCompaniesForTrip(PublicTrip trip)
    {
        var company = trip.CompanyName?.Trim() ?? string.Empty;
        if (company.Length == 0) return [];
        return LocalRailwayCompanies
            .Where(entry => entry.Keywords.Any(keyword =>
                company.Contains(keyword, StringComparison.Ordinal)))
            .Select(entry => entry.Key)
            .ToHashSet(StringComparer.Ordinal);
    }

    private static int LocalRailwayCompanyCount(List<PublicTrip> trips) =>
        trips.SelectMany(LocalRailwayCompaniesForTrip).Distinct(StringComparer.Ordinal).Count();

    private static PublicTrip? FirstLocalRailwayCompletion(List<PublicTrip> trips, int target)
    {
        var collected = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            collected.UnionWith(LocalRailwayCompaniesForTrip(trip));
            if (collected.Count >= target) return trip;
        }
        return null;
    }

    private enum StationPairKind
    {
        Homophone,
        Lookalike
    }

    private static readonly StationPairKind MatchHomophoneStationPair = StationPairKind.Homophone;
    private static readonly StationPairKind MatchLookalikeStationPair = StationPairKind.Lookalike;
    private static readonly TimeSpan StationPairWindow = TimeSpan.FromDays(30);

    private sealed record StationPairMatch(
        string First,
        string Second,
        StationVisit FirstVisit,
        StationVisit SecondVisit,
        int D,
        PublicTrip? DirectTrip)
    {
        public TimeSpan Gap => SecondVisit.Time - FirstVisit.Time;
    }

    private static int StationPairD(StationPairKind kind, TimeSpan gap)
    {
        if (gap <= TimeSpan.Zero) return 9;
        var value = kind == StationPairKind.Homophone
            ? 24 / gap.TotalHours
            : 10 / gap.TotalDays;
        return Math.Min(9, (int)Math.Floor(value));
    }

    private sealed record StationPairResult(
        StationPairMatch? Best,
        PublicTrip? FirstCompletionTrip,
        IReadOnlyList<PublicTrip?> GroupCompletions);

    private sealed record StationPairCatalog(
        Dictionary<string, List<(int Group, string Partner)>> Partners,
        IReadOnlyList<string> Labels);

    private static readonly ConditionalWeakTable<List<PublicTrip>, ConcurrentDictionary<StationPairKind, StationPairResult>>
        StationPairCache = new();

    private static readonly Lazy<StationPairCatalog> HomophoneStationCatalog =
        new(() => BuildHomophoneStationCatalog());

    private static readonly Lazy<StationPairCatalog> LookalikeStationCatalog =
        new(() => BuildLookalikeStationCatalog());

    private static StationPairCatalog CatalogFor(StationPairKind kind) =>
        kind == StationPairKind.Homophone ? HomophoneStationCatalog.Value : LookalikeStationCatalog.Value;

    private static void AddPartner(
        Dictionary<string, List<(int Group, string Partner)>> partners,
        string station,
        int group,
        string partner)
    {
        if (!partners.TryGetValue(station, out var entries))
            partners[station] = entries = [];
        entries.Add((group, partner));
    }

    private static StationPairCatalog BuildHomophoneStationCatalog()
    {
        var partners = new Dictionary<string, List<(int Group, string Partner)>>(StringComparer.Ordinal);
        var labels = new List<string>();
        for (var index = 0; index < HomophoneStationGroups.Count; index++)
        {
            var group = HomophoneStationGroups[index];
            labels.Add(string.Join("—", group));
            var stations = group.Select(NormalizedStation)
                .Where(station => station.Length > 0)
                .Distinct(StringComparer.Ordinal)
                .ToList();
            foreach (var first in stations)
            foreach (var second in stations)
                if (first != second) AddPartner(partners, first, index, second);
        }
        return new StationPairCatalog(partners, labels);
    }

    private static StationPairCatalog BuildLookalikeStationCatalog()
    {
        var partners = new Dictionary<string, List<(int Group, string Partner)>>(StringComparer.Ordinal);
        var labels = new List<string>();
        for (var index = 0; index < LookalikeStationGroups.Count; index++)
        {
            var group = LookalikeStationGroups[index];
            labels.Add($"{string.Join("/", group.First)}—{string.Join("/", group.Second)}");
            var firstSide = group.First.Select(NormalizedStation)
                .Where(station => station.Length > 0).Distinct(StringComparer.Ordinal).ToList();
            var secondSide = group.Second.Select(NormalizedStation)
                .Where(station => station.Length > 0).Distinct(StringComparer.Ordinal).ToList();
            foreach (var first in firstSide)
            foreach (var second in secondSide)
            {
                if (first == second) continue;
                AddPartner(partners, first, index, second);
                AddPartner(partners, second, index, first);
            }
        }
        return new StationPairCatalog(partners, labels);
    }

    private static StationPairResult StationPairFor(List<PublicTrip> trips, StationPairKind kind) =>
        StationPairCache.GetValue(trips, _ => new ConcurrentDictionary<StationPairKind, StationPairResult>())
            .GetOrAdd(kind, value => ComputeStationPairResult(trips, value));

    private static StationPairResult ComputeStationPairResult(List<PublicTrip> trips, StationPairKind kind)
    {
        var catalog = CatalogFor(kind);
        var latest = new Dictionary<string, StationVisit>(StringComparer.Ordinal);
        var groupCompletions = new PublicTrip?[catalog.Labels.Count];
        StationPairMatch? best = null;
        PublicTrip? firstCompletion = null;
        foreach (var visit in StationVisits(trips))
        {
            var station = visit.Station;
            if (station.Length > 0 && catalog.Partners.TryGetValue(station, out var partners))
            {
                foreach (var (group, partner) in partners)
                {
                    if (!latest.TryGetValue(partner, out var previous)) continue;
                    var gap = visit.Time - previous.Time;
                    if (gap < TimeSpan.Zero || gap > StationPairWindow) continue;
                    firstCompletion ??= visit.Trip;
                    groupCompletions[group] ??= visit.Trip;
                    if (best is null || gap < best.Gap)
                    {
                        var (firstVisit, secondVisit) = previous.Time <= visit.Time
                            ? (previous, visit)
                            : (visit, previous);
                        best = new StationPairMatch(
                            partner, station, firstVisit, secondVisit,
                            StationPairD(kind, gap), null);
                    }
                }
                latest[station] = visit;
            }
        }
        if (best is not null)
        {
            var first = best.First;
            var second = best.Second;
            var direct = First(trips, trip =>
            {
                var from = NormalizedStation(trip.FromStation);
                var to = NormalizedStation(trip.ToStation);
                return (from == first && to == second) || (from == second && to == first);
            });
            best = best with { DirectTrip = direct };
        }
        return new StationPairResult(best, firstCompletion, groupCompletions);
    }

    private static int HomophoneStationD(List<PublicTrip> trips) =>
        StationPairFor(trips, StationPairKind.Homophone).Best?.D ?? 0;

    private static int LookalikeStationD(List<PublicTrip> trips) =>
        StationPairFor(trips, StationPairKind.Lookalike).Best?.D ?? 0;

    private static int StationPairDirectBonus(List<PublicTrip> trips, StationPairKind kind)
    {
        var best = StationPairFor(trips, kind).Best;
        return best?.DirectTrip is null ? 0 : 5;
    }

    private static IReadOnlyList<AchievementRequirement> StationPairRequirements(
        List<PublicTrip> trips, StationPairKind kind)
    {
        var catalog = CatalogFor(kind);
        var result = StationPairFor(trips, kind);
        var prefix = kind.ToString().ToLowerInvariant();
        return catalog.Labels
            .Select((label, index) => new AchievementRequirement(
                $"{prefix}-{index}",
                label,
                result.GroupCompletions[index]))
            .ToList();
    }

    private static PublicTrip? FirstStationPairCompletion(List<PublicTrip> trips, StationPairKind kind) =>
        StationPairFor(trips, kind).FirstCompletionTrip;

    private static List<StationVisit> StationVisits(List<PublicTrip> trips)
    {
        var visits = new List<StationVisit>();
        foreach (var trip in trips)
        {
            visits.Add(new StationVisit(NormalizedStation(trip.FromStation), Departure(trip), trip));
            visits.Add(new StationVisit(NormalizedStation(trip.ToStation), trip.ArrivalTime ?? Departure(trip), trip));
        }
        return visits.OrderBy(visit => visit.Time).ThenBy(visit => visit.Trip.TicketId).ToList();
    }

    private static PublicTrip? FirstStationVisitDuring(
        List<PublicTrip> trips, IEnumerable<string> targets, DateTime start, DateTime end)
    {
        var values = targets.ToHashSet(StringComparer.Ordinal);
        return First(trips, trip =>
            (Departure(trip) >= start && Departure(trip) < end && values.Contains(NormalizedStation(trip.FromStation))) ||
            ((trip.ArrivalTime ?? Departure(trip)) >= start && (trip.ArrivalTime ?? Departure(trip)) < end &&
                values.Contains(NormalizedStation(trip.ToStation))));
    }

    private static PublicTrip? FirstCumulativeMileageCompletion(List<PublicTrip> trips, double target)
    {
        var mileage = 0d;
        foreach (var trip in trips)
        {
            if (trip.MileageKm > 0) mileage += trip.MileageKm;
            if (mileage >= target) return trip;
        }
        return null;
    }

    private static PublicTrip? FirstCumulativeSpendingCompletion(
        List<PublicTrip> trips,
        double target)
    {
        var spending = 0d;
        foreach (var trip in trips)
        {
            spending += Math.Max(0, trip.Price);
            if (spending > target) return trip;
        }
        return null;
    }

    private static PublicTrip? FirstCumulativeDurationCompletion(
        List<PublicTrip> trips,
        double targetHours)
    {
        var duration = 0d;
        foreach (var trip in trips)
        {
            duration += ValidDuration(trip).TotalHours;
            if (duration > targetHours) return trip;
        }
        return null;
    }

    private static PublicTrip? FirstCalendarYearDurationCompletion(
        List<PublicTrip> trips,
        double targetHours)
    {
        var durations = new Dictionary<int, double>();
        foreach (var trip in trips)
        {
            var year = Departure(trip).Year;
            var duration = durations.GetValueOrDefault(year) + ValidDuration(trip).TotalHours;
            durations[year] = duration;
            if (duration > targetHours) return trip;
        }
        return null;
    }

    private static PublicTrip? FirstRolling24HourMileageCompletion(
        List<PublicTrip> trips,
        double target)
    {
        var ordered = trips.OrderBy(Departure).ThenBy(trip => trip.TicketId).ToList();
        var window = TimeSpan.FromHours(24);
        for (var start = 0; start < ordered.Count; start++)
        {
            var startTime = Departure(ordered[start]);
            var mileage = 0d;
            for (var end = start; end < ordered.Count; end++)
            {
                if (Departure(ordered[end]) - startTime > window) break;
                if (Arrival(ordered[end]) - startTime > window) continue;
                mileage += Math.Max(0, ordered[end].MileageKm);
                if (mileage > target) return ordered[end];
            }
        }
        return null;
    }

    private static double MaxRolling24HourMileage(List<PublicTrip> trips)
    {
        var ordered = trips.OrderBy(Departure).ThenBy(trip => trip.TicketId).ToList();
        var window = TimeSpan.FromHours(24);
        var maximum = 0d;
        for (var start = 0; start < ordered.Count; start++)
        {
            var startTime = Departure(ordered[start]);
            var mileage = 0d;
            for (var end = start; end < ordered.Count; end++)
            {
                if (Departure(ordered[end]) - startTime > window) break;
                if (Arrival(ordered[end]) - startTime > window) continue;
                mileage += Math.Max(0, ordered[end].MileageKm);
                maximum = Math.Max(maximum, mileage);
            }
        }
        return maximum;
    }

    private static PublicTrip? FirstLuxuryStreakCompletion(
        List<PublicTrip> trips,
        int target)
    {
        var streak = 0;
        foreach (var trip in trips)
        {
            streak = LuxurySeatTypes.Contains(NormalizedSeatType(trip.SeatType))
                ? streak + 1
                : 0;
            if (streak >= target) return trip;
        }
        return null;
    }

    private static int LuxuryStreakCount(List<PublicTrip> trips)
    {
        var streak = 0;
        var maximum = 0;
        foreach (var trip in trips)
        {
            streak = LuxurySeatTypes.Contains(NormalizedSeatType(trip.SeatType))
                ? streak + 1
                : 0;
            maximum = Math.Max(maximum, streak);
        }
        return maximum;
    }

    private static PublicTrip? FirstStationDepartureCompletion(
        IEnumerable<PublicTrip> trips,
        int target)
    {
        var counts = new Dictionary<string, int>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            var station = NormalizedStation(trip.FromStation);
            if (station.Length == 0) continue;
            var count = counts.GetValueOrDefault(station) + 1;
            counts[station] = count;
            if (count >= target) return trip;
        }
        return null;
    }

    private static int MaxStationDepartureCount(IEnumerable<PublicTrip> trips) => trips
        .Select(trip => NormalizedStation(trip.FromStation))
        .Where(station => station.Length > 0)
        .GroupBy(station => station, StringComparer.Ordinal)
        .Select(group => group.Count())
        .DefaultIfEmpty(0)
        .Max();

    private static PublicTrip? FirstThirtyDaySpendingCompletion(List<PublicTrip> trips, double target)
    {
        var ordered = trips.OrderBy(Departure).ThenBy(trip => trip.TicketId).ToList();
        for (var end = 0; end < ordered.Count; end++)
        {
            var endTime = Departure(ordered[end]);
            var total = 0d;
            for (var start = end; start >= 0; start--)
            {
                if (endTime - Departure(ordered[start]) > TimeSpan.FromDays(30)) break;
                total += ordered[start].Price;
            }
            if (total > target) return ordered[end];
        }
        return null;
    }

    private static double MaxThirtyDaySpending(List<PublicTrip> trips)
    {
        var ordered = trips.OrderBy(Departure).ToList();
        var maximum = 0d;
        for (var end = 0; end < ordered.Count; end++)
        {
            var endTime = Departure(ordered[end]);
            var total = 0d;
            for (var start = end; start >= 0; start--)
            {
                if (endTime - Departure(ordered[start]) > TimeSpan.FromDays(30)) break;
                total += ordered[start].Price;
            }
            maximum = Math.Max(maximum, total);
        }
        return maximum;
    }

    private static PublicTrip? FirstRollingWindowMileageCompletion(
        List<PublicTrip> trips,
        double target,
        TimeSpan window)
    {
        var ordered = trips.OrderBy(Departure).ThenBy(trip => trip.TicketId).ToList();
        var start = 0;
        var total = 0d;
        for (var end = 0; end < ordered.Count; end++)
        {
            total += Math.Max(0, ordered[end].MileageKm);
            while (start <= end && Departure(ordered[end]) - Departure(ordered[start]) > window)
            {
                total -= Math.Max(0, ordered[start].MileageKm);
                start++;
            }
            if (total > target) return ordered[end];
        }
        return null;
    }

    private static double MaxRollingWindowMileage(List<PublicTrip> trips, TimeSpan window)
    {
        var ordered = trips.OrderBy(Departure).ThenBy(trip => trip.TicketId).ToList();
        var start = 0;
        var total = 0d;
        var maximum = 0d;
        for (var end = 0; end < ordered.Count; end++)
        {
            total += Math.Max(0, ordered[end].MileageKm);
            while (start <= end && Departure(ordered[end]) - Departure(ordered[start]) > window)
            {
                total -= Math.Max(0, ordered[start].MileageKm);
                start++;
            }
            maximum = Math.Max(maximum, total);
        }
        return maximum;
    }

    private static double MaxUnitPrice(IEnumerable<PublicTrip> trips) => trips
        .Where(trip => trip.MileageKm > 0)
        .Select(trip => trip.Price / trip.MileageKm)
        .DefaultIfEmpty(0)
        .Max();

    /// <summary>积分兑换没有单独字段，沿用「票价为 0 且里程超过 50 公里」的约定，
    /// 与「厚积薄发」对积分票的判定保持一致。</summary>
    private static bool IsRedeemedTicket(PublicTrip trip) =>
        trip.Price == 0 && trip.MileageKm > 50;

    private static PublicTrip? FirstThirtyDayRedemptionCompletion(List<PublicTrip> trips, int target)
    {
        var ordered = trips
            .Where(IsRedeemedTicket)
            .OrderBy(Departure)
            .ThenBy(trip => trip.TicketId)
            .ToList();
        for (var end = 0; end < ordered.Count; end++)
        {
            var endTime = Departure(ordered[end]);
            var count = 0;
            for (var start = end; start >= 0; start--)
            {
                if (endTime - Departure(ordered[start]) > TimeSpan.FromDays(30)) break;
                count++;
            }
            if (count >= target) return ordered[end];
        }
        return null;
    }

    private static int MaxThirtyDayRedemptionCount(List<PublicTrip> trips)
    {
        var ordered = trips
            .Where(IsRedeemedTicket)
            .OrderBy(Departure)
            .ToList();
        var maximum = 0;
        for (var end = 0; end < ordered.Count; end++)
        {
            var endTime = Departure(ordered[end]);
            var count = 0;
            for (var start = end; start >= 0; start--)
            {
                if (endTime - Departure(ordered[start]) > TimeSpan.FromDays(30)) break;
                count++;
            }
            maximum = Math.Max(maximum, count);
        }
        return maximum;
    }

    private static PublicTrip? FirstCardinalStationCompletion(List<PublicTrip> trips)
    {
        var directions = new HashSet<string>(["东", "西", "南", "北", ""], StringComparer.Ordinal);
        var visited = new Dictionary<string, HashSet<string>>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            foreach (var station in new[] { trip.FromStation, trip.ToStation })
            {
                var normalized = NormalizedStation(station);
                if (normalized.Length == 0) continue;
                var match = Regex.Match(normalized, @"^(.+)(东|西|南|北)$");
                var city = match.Success ? match.Groups[1].Value : normalized;
                var direction = match.Success ? match.Groups[2].Value : string.Empty;
                if (!visited.TryGetValue(city, out var cityDirections))
                {
                    cityDirections = new HashSet<string>(StringComparer.Ordinal);
                    visited[city] = cityDirections;
                }
                cityDirections.Add(direction);
                if (directions.IsSubsetOf(cityDirections)) return trip;
            }
        }
        return null;
    }

    private static bool UnlocksVerticalSleeper(PublicTrip trip)
    {
        var serialInStock = new[] { "2463", "2464", "2465" }
            .Any(number => RollingStockMatches(trip.RollingStock, new RollingStockTarget("CRH2E", number)));
        var train = WhitespaceRegex().Replace(trip.TrainNumber.Trim(), string.Empty);
        return serialInStock || train is "2463" or "2464" or "2465";
    }

    private static bool UnlocksSoundSleep(PublicTrip trip) =>
        NormalizedSeatType(trip.SeatType) is "高级软卧" or "高级动卧" &&
        (trip.SeatNumber?.Trim().Contains("下铺", StringComparison.Ordinal) ?? false);

    private static bool UnlocksFarsighted(PublicTrip trip) =>
        (trip.SeatNumber is not null && Regex.IsMatch(trip.SeatNumber, @"上(?!铺)")) ||
        RodeOnePersonCompartment(trip);

    private static bool RodeOnePersonCompartment(PublicTrip trip)
    {
        if (NormalizedSeatType(trip.SeatType) != "一人软包") return false;
        var from = NormalizedStation(trip.FromStation);
        var to = NormalizedStation(trip.ToStation);
        return OnePersonCompartmentSections.Any(section =>
            (from == section.First && to == section.Second) ||
            (from == section.Second && to == section.First));
    }

    private static string? CommonTrainCategory(string value)
    {
        var train = value.Trim().ToUpperInvariant();
        if (Regex.IsMatch(train, @"^\d+$")) return "numeric";
        var match = Regex.Match(train, @"^([GDCZTKYS])\s*\d");
        return match.Success ? match.Groups[1].Value : null;
    }

    /// <summary>
    /// 「车次大全」「八面威风」共用的车次字母分类：G、D、C、S、T、K 仅统计 2026-12-28 起的行程；
    /// Z、Y 统计全部行程；2026-11-25 前乘坐的 T 记作 N，K 与四位数纯数字记作 V。
    /// </summary>
    private static string? TrainLetterCategory(string value, DateTime departure)
    {
        var train = TrainNumberClassifier.Normalize(value);
        if (train.Length == 0) return null;
        var recounted = departure >= TrainLetterRecountCutover;
        var legacy = departure < TrainNumberClassifier.ConventionalCutover;
        if (train.All(char.IsAsciiDigit))
            return legacy && train.Length == 4 ? "V" : null;
        return train[0] switch
        {
            'Z' or 'Y' or 'N' or 'V' => train[..1],
            'T' => recounted ? "T" : legacy ? "N" : null,
            'K' => recounted ? "K" : legacy ? "V" : null,
            'G' or 'D' or 'C' or 'S' => recounted ? train[..1] : null,
            _ => null
        };
    }

    private static PublicTrip? FirstRouteCollectionCompletion(List<PublicTrip> trips, IEnumerable<string> routes)
    {
        var required = routes.ToHashSet(StringComparer.Ordinal);
        return FirstCollectionCompletion(trips, required, trip => required
            .Where(route => RouteNames(trip).Any(name =>
                name.Contains(route, StringComparison.Ordinal) || RouteNameMatches(name, route)))
            .ToHashSet(StringComparer.Ordinal));
    }

    private static int RouteCatalogCount(IEnumerable<PublicTrip> trips) => trips
        .SelectMany(RouteNames)
        .SelectMany(CatalogRoutesFor)
        .Distinct(StringComparer.Ordinal)
        .Count();

    private static PublicTrip? FirstRouteCatalogCompletion(IEnumerable<PublicTrip> trips)
    {
        var requiredCount = RouteStations.Value.Count;
        var covered = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            foreach (var name in RouteNames(trip))
                foreach (var match in CatalogRoutesFor(name))
                    covered.Add(match);
            if (covered.Count >= requiredCount) return trip;
        }
        return null;
    }

    private static PublicTrip? FirstDifferentRoutesSameDestination(List<PublicTrip> trips)
    {
        var groups = new Dictionary<(string From, string To), HashSet<string>>();
        foreach (var trip in trips)
        {
            var from = NormalizedStation(trip.FromStation);
            var to = NormalizedStation(trip.ToStation);
            // 新旧线路名指同一条走法时不能算两种路线，否则同一趟车重录一次就能刷成就。
            var route = CanonicalRouteSignature(trip);
            if (from.Length == 0 || to.Length == 0 || route.Length == 0) continue;
            var key = string.CompareOrdinal(from, to) <= 0 ? (from, to) : (to, from);
            if (!groups.TryGetValue(key, out var routes))
                groups[key] = routes = new(StringComparer.Ordinal);
            if (routes.Add(route) && routes.Count >= 3) return trip;
        }
        return null;
    }

    private static IReadOnlyList<AchievementTripHighlight> DifferentRoutesSameDestinationHighlights(
        List<PublicTrip> trips)
    {
        var groups = new Dictionary<(string From, string To),
            (HashSet<string> Routes, List<PublicTrip> Trips, int FirstIndex)>();
        for (var index = 0; index < trips.Count; index++)
        {
            var trip = trips[index];
            var from = NormalizedStation(trip.FromStation);
            var to = NormalizedStation(trip.ToStation);
            var route = CanonicalRouteSignature(trip);
            if (from.Length == 0 || to.Length == 0 || route.Length == 0) continue;
            var key = string.CompareOrdinal(from, to) <= 0 ? (from, to) : (to, from);
            if (!groups.TryGetValue(key, out var group))
                groups[key] = group = (new HashSet<string>(StringComparer.Ordinal), [], index);
            if (!group.Routes.Add(route)) continue;
            group.Trips.Add(trip);
        }
        var best = groups.Values
            .OrderByDescending(group => group.Routes.Count)
            .ThenBy(group => group.FirstIndex)
            .FirstOrDefault();
        if (best.Routes is null || best.Routes.Count == 0) return [];
        return best.Trips
            .Select((trip, index) =>
            {
                var routes = string.Join(
                    "、", RouteNames(trip).Distinct(StringComparer.Ordinal));
                var label = routes.Length == 0
                    ? $"路线 {index + 1}"
                    : $"路线 {index + 1} · {routes}";
                return new AchievementTripHighlight(label, trip);
            })
            .ToList();
    }

    private static int MaxDifferentRoutesSameDestination(List<PublicTrip> trips)
    {
        var groups = new Dictionary<(string From, string To), HashSet<string>>();
        foreach (var trip in trips)
        {
            var from = NormalizedStation(trip.FromStation);
            var to = NormalizedStation(trip.ToStation);
            var route = CanonicalRouteSignature(trip);
            if (from.Length == 0 || to.Length == 0 || route.Length == 0) continue;
            var key = string.CompareOrdinal(from, to) <= 0 ? (from, to) : (to, from);
            if (!groups.TryGetValue(key, out var routes))
                groups[key] = routes = new(StringComparer.Ordinal);
            routes.Add(route);
        }
        return groups.Values.Select(routes => routes.Count).DefaultIfEmpty(0).Max();
    }

    private static PublicTrip? FirstRailFerryCompletion(List<PublicTrip> trips)
    {
        for (var currentIndex = 0; currentIndex < trips.Count; currentIndex++)
        {
            var current = trips[currentIndex];
            if (RouteNames(current).Any(route => route.Contains("轮渡", StringComparison.Ordinal))) return current;
            var departure = NormalizedStation(current.FromStation);
            if (!departure.Contains("大连", StringComparison.Ordinal) && !departure.Contains("烟台", StringComparison.Ordinal)) continue;
            var requiredArrival = departure.Contains("大连", StringComparison.Ordinal) ? "烟台" : "大连";
            for (var previousIndex = 0; previousIndex < currentIndex; previousIndex++)
            {
                var previous = trips[previousIndex];
                if (previous.ArrivalTime is null ||
                    !NormalizedStation(previous.ToStation).Contains(requiredArrival, StringComparison.Ordinal)) continue;
                var connection = Departure(current) - previous.ArrivalTime.Value;
                if (connection >= TimeSpan.Zero && connection <= TimeSpan.FromHours(24)) return current;
            }
        }
        return null;
    }

    private static PublicTrip? FirstAirportStationCompletion(List<PublicTrip> trips, int target)
    {
        var stations = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            foreach (var station in new[] { trip.FromStation, trip.ToStation })
            {
                var normalized = Regex.Replace(station.Trim(), "站$", string.Empty);
                if (normalized.Contains("机场", StringComparison.Ordinal) || AirportStationsWithoutAirportSuffix.Contains(normalized))
                    stations.Add(normalized);
            }
            if (stations.Count >= target) return trip;
        }
        return null;
    }

    private static void AddStation(HashSet<string> stations, string value)
    {
        var station = value.Trim();
        if (station.Length > 0) stations.Add(station);
    }

    // 站名归一化在区段判定里是超热路径（每趟行程 × 每个区段一次），用 EndsWith
    // 代替 Regex：Trim 已去掉首尾空白，行尾换行不会让两者产生差异。
    private static string NormalizedStation(string value)
    {
        var trimmed = value.Trim();
        return trimmed.EndsWith('站') ? trimmed[..^1] : trimmed;
    }

    private static TimeSpan ValidDuration(PublicTrip trip) =>
        trip.ArrivalTime is not null && trip.ArrivalTime >= Departure(trip)
            ? trip.ArrivalTime.Value - Departure(trip)
            : TimeSpan.Zero;

    private static double? AverageSpeed(PublicTrip trip)
    {
        var duration = ValidDuration(trip);
        return duration > TimeSpan.Zero && trip.MileageKm > 0
            ? trip.MileageKm / duration.TotalHours
            : null;
    }

    private static bool UnlocksFreeMeal(PublicTrip trip)
    {
        if (NormalizedSeatType(trip.SeatType) != "商务座" || trip.MileageKm <= 0 || trip.MileageKm > 50) return false;
        var departure = Departure(trip);
        var minutes = departure.Hour * 60 + departure.Minute;
        return minutes is >= 660 and < 780 or >= 1020 and < 1140;
    }

    private static bool UnlocksOvernightSeat(PublicTrip trip)
    {
        var seat = NormalizedSeatType(trip.SeatType);
        if (seat is not ("硬座" or "二等座") || trip.ArrivalTime is null || trip.ArrivalTime < Departure(trip)) return false;
        for (var day = Departure(trip).Date; day <= trip.ArrivalTime.Value.Date; day = day.AddDays(1))
        {
            var windowEnd = day.AddHours(6);
            if (Departure(trip) <= day && trip.ArrivalTime >= windowEnd) return true;
        }
        return false;
    }

    private static bool UnlocksOvernightSleeper(PublicTrip trip)
    {
        if (trip.ArrivalTime is null || trip.ArrivalTime < Departure(trip) ||
            !NormalizedSeatType(trip.SeatType).Contains("卧", StringComparison.Ordinal)) return false;
        var departureMinutes = Departure(trip).Hour * 60 + Departure(trip).Minute;
        var arrivalMinutes = trip.ArrivalTime.Value.Hour * 60 + trip.ArrivalTime.Value.Minute;
        return departureMinutes >= 1080 && arrivalMinutes is >= 300 and <= 660;
    }

    private static bool UnlocksFleetingMoment(PublicTrip trip)
    {
        if (NormalizedSeatType(trip.SeatType) is not ("一等座" or "商务座" or "特等座")) return false;
        var from = NormalizedStation(trip.FromStation);
        var to = NormalizedStation(trip.ToStation);
        return ((from is "福田" or "深圳北") && to == "香港西九龙") ||
            (from == "香港西九龙" && to is "福田" or "深圳北");
    }

    private static bool UnlocksBorderCrossing(PublicTrip trip) => BorderCrossing(trip) is not null;

    private static PublicTrip? FirstDifferentBorderCompletion(List<PublicTrip> trips)
    {
        var visits = new List<(string Border, bool Entry, DateTime Time, PublicTrip Trip)>();
        foreach (var trip in trips)
        {
            if (BorderCrossing(trip) is not { } crossing) continue;
            visits.Add((
                crossing.Border,
                crossing.Entry,
                crossing.Entry ? Departure(trip) : (trip.ArrivalTime ?? Departure(trip)),
                trip));
        }
        visits.Sort((a, b) => a.Time != b.Time ? a.Time.CompareTo(b.Time) : a.Trip.TicketId.CompareTo(b.Trip.TicketId));
        foreach (var current in visits.Where(item => !item.Entry))
            if (visits.Any(previous => previous.Entry && previous.Border != current.Border && current.Time >= previous.Time && current.Time - previous.Time <= TimeSpan.FromDays(14)))
                return current.Trip;
        return null;
    }

    /// <summary>一次出入境：口岸站与方向（true 为入境）。</summary>
    private static (string Border, bool Entry)? BorderCrossing(PublicTrip trip)
    {
        var segments = RouteSegments(trip);
        if (segments.Count == 0) return null;

        // 中老铁路的磨万段连同万象这些境外站都在库里，「终点不在库」的端点规则对它不成立；
        // 跨过磨憨（境）本身就算出入境。只认昆磨段——磨万段是以磨憨（境）为起点的。
        foreach (var segment in segments)
        {
            if (segment.RouteName.Trim() is not ("中老昆万铁路昆磨段" or "昆万昆磨段")) continue;
            if (NormalizedStation(segment.ToStation) == "磨憨（境）") return ("磨憨（境）", false);
            if (NormalizedStation(segment.FromStation) == "磨憨（境）") return ("磨憨（境）", true);
        }

        // 存量行程里还留着旧库的合成边境线（丹东国境线等）；当前库也保留了这些线，按老办法认。
        foreach (var segment in segments)
        {
            if (!BorderRouteMarkers.Any(marker =>
                    segment.RouteName.Contains(marker, StringComparison.Ordinal))) continue;
            var border = BorderStationAt(segment.FromStation) ?? BorderStationAt(segment.ToStation);
            if (border is null) continue;
            var from = NormalizedStation(segment.FromStation);
            return (border, from.Contains("交接", StringComparison.Ordinal) ||
                from == "新义州" || from.Contains("（境）", StringComparison.Ordinal));
        }

        // 新库的口岸线只修到国境站：出境看最后一条在库线路是否止于口岸站、而行程终点不在库中，
        // 入境反过来看第一条在库线路。
        var last = segments.LastOrDefault(segment => ResolvesInCatalog(segment.RouteName));
        if (BorderStationAt(last?.ToStation) is { } exit && !IsKnownStation(trip.ToStation))
            return (exit, false);
        var first = segments.FirstOrDefault(segment => ResolvesInCatalog(segment.RouteName));
        if (BorderStationAt(first?.FromStation) is { } entry && !IsKnownStation(trip.FromStation))
            return (entry, true);
        return null;
    }

    private static bool ResolvesInCatalog(string routeName) => CatalogRoutesFor(routeName).Count > 0;

    private static string? BorderStationAt(string? station)
    {
        var normalized = NormalizedStation(station ?? string.Empty);
        if (normalized.Length == 0) return null;
        if (normalized is "磨憨" or "磨憨（境）") return "磨憨（境）";
        return BorderStationNames.FirstOrDefault(name =>
            string.Equals(name, normalized, StringComparison.Ordinal));
    }

    /// <summary>行程里的站名是否出现在线路库中——口岸线止于国境站，境外站都不在库。</summary>
    private static bool IsKnownStation(string station)
    {
        var normalized = NormalizedStation(station);
        if (normalized.Length == 0) return false;
        if (KnownStations.Value.Contains(normalized)) return true;
        return StationNameAliases.TryGetValue(normalized, out var aliases) &&
            aliases.Any(alias => KnownStations.Value.Contains(alias));
    }

    /// <summary>「雪拥蓝关」：2008 年雪灾期间经过京广线武昌—广州间的任意区间。</summary>
    private static readonly RailwaySection SnowBlockingBlueGateSection =
        new("京广线武昌—广州", "京广线", "武昌", "广州");

    private static bool UnlocksSnowBlockingBlueGate(PublicTrip trip)
    {
        var departure = Departure(trip);
        var arrival = trip.ArrivalTime ?? departure;
        var start = new DateTime(2008, 1, 1);
        var end = new DateTime(2008, 2, 10);
        if (arrival < start || departure >= end) return false;
        return RouteSpans(trip).Any(segment =>
            IntersectsRouteSection(segment, SnowBlockingBlueGateSection));
    }

    /// <summary>一组区段的覆盖结果：按区段名去重后的第一趟行程，以及「第 N 个区段首次
    /// 凑齐」对应的行程下标（升序）。</summary>
    private sealed record SectionCoverage(
        IReadOnlyDictionary<string, PublicTrip> FirstTripByName,
        IReadOnlyList<int> SelectionIndices);

    // 「行程 × 区段」是笛卡尔积，同一组输入会被进度、明细、满分、分阶与触发器反复求值，
    // 再乘上 8 轮经验回馈。结果只取决于这两个入参，按实例缓存。
    private static readonly ConditionalWeakTable<IReadOnlyList<PublicTrip>,
        ConcurrentDictionary<IReadOnlyList<RailwaySection>, SectionCoverage>> SectionCoverageCache = new();

    private static SectionCoverage SectionCoverageOf(
        IEnumerable<PublicTrip> trips,
        IReadOnlyList<RailwaySection> availableSections)
    {
        if (trips is not List<PublicTrip> list)
            return ComputeSectionCoverage(
                trips as IReadOnlyList<PublicTrip> ?? trips.ToList(), availableSections);
        var cache = SectionCoverageCache.GetValue(list, _ =>
            new ConcurrentDictionary<IReadOnlyList<RailwaySection>, SectionCoverage>(
                ReferenceEqualityComparer.Instance));
        return cache.GetOrAdd(availableSections, sections => ComputeSectionCoverage(list, sections));
    }

    private static SectionCoverage ComputeSectionCoverage(
        IReadOnlyList<PublicTrip> trips,
        IReadOnlyList<RailwaySection> availableSections)
    {
        var firstIndex = new int[availableSections.Count];
        Array.Fill(firstIndex, -1);
        var remaining = availableSections.Count;
        for (var index = 0; index < trips.Count && remaining > 0; index++)
        {
            var segments = RouteSpans(trips[index]);
            for (var section = 0; section < firstIndex.Length; section++)
            {
                if (firstIndex[section] >= 0) continue;
                if (!segments.Any(segment => CoversRouteSection(segment, availableSections[section]))) continue;
                firstIndex[section] = index;
                remaining--;
            }
        }
        // 同名区段可能有多条走法，去重后取最早行经的那一趟。
        var firstByName = new Dictionary<string, PublicTrip>(StringComparer.Ordinal);
        var indexByName = new Dictionary<string, int>(StringComparer.Ordinal);
        for (var section = 0; section < firstIndex.Length; section++)
        {
            if (firstIndex[section] < 0) continue;
            var name = availableSections[section].Name;
            if (indexByName.TryGetValue(name, out var known) && known <= firstIndex[section]) continue;
            indexByName[name] = firstIndex[section];
            firstByName[name] = trips[firstIndex[section]];
        }
        return new SectionCoverage(firstByName, indexByName.Values.OrderBy(index => index).ToArray());
    }

    // 「神州铁脊」的通道判定同样是「行程 × 区段」的笛卡尔积，但区段表是常量，
    // 只按行程列表缓存就够了。区段与「百年长河」一样允许分数次走完，一条通道里的
    // 全部已开通区间都被完整行经才算完成。
    private static readonly ConditionalWeakTable<IReadOnlyList<PublicTrip>, CorridorCoverage> CorridorCoverageCache = new();

    private static CorridorCoverage CorridorCoverageOf(IEnumerable<PublicTrip> trips)
    {
        var list = trips as IReadOnlyList<PublicTrip> ?? trips.ToList();
        return CorridorCoverageCache.GetValue(list, ComputeCorridorCoverage);
    }

    private static CorridorCoverage ComputeCorridorCoverage(IReadOnlyList<PublicTrip> trips)
    {
        var sections = FlattenedCorridorSections;
        var geometries = new SectionGeometry?[sections.Count];
        for (var index = 0; index < sections.Count; index++)
        {
            var section = sections[index];
            var stations = FamilyChain(section.RouteName) ??
                RouteStations.Value.GetValueOrDefault(section.RouteName);
            if (stations is null) continue;
            if (!TryRouteStation(stations, section.FromStation, out var from) ||
                !TryRouteStation(stations, section.ToStation, out var to)) continue;
            var low = Math.Min(from, to);
            var high = Math.Max(from, to);
            if (high <= low) continue;
            geometries[index] = new SectionGeometry(stations, low, high);
        }

        // 按区段下标累加站序单位，而不是像 UnionSectionCoverage 那样按区段名去重：
        // 同一条线路在通道里可能出现两段不相连的区间（潍荣高铁、青荣城际线）。
        var covered = new bool[sections.Count][];
        var coveredCounts = new int[sections.Count];
        for (var index = 0; index < geometries.Length; index++)
            if (geometries[index] is { } geometry)
                covered[index] = new bool[geometry.Length];

        var firstIndex = new int[sections.Count];
        Array.Fill(firstIndex, -1);
        var remaining = sections.Count;
        var matchesByRoute = new Dictionary<string, int[]>(StringComparer.Ordinal);

        int[] SectionMatches(string routeName)
        {
            if (matchesByRoute.TryGetValue(routeName, out var known)) return known;
            var matches = new List<int>();
            for (var index = 0; index < sections.Count; index++)
                if (RouteNameMatches(routeName, sections[index].RouteName))
                    matches.Add(index);
            matchesByRoute[routeName] = matches.ToArray();
            return matchesByRoute[routeName];
        }

        for (var tripIndex = 0; tripIndex < trips.Count && remaining > 0; tripIndex++)
        {
            foreach (var span in RouteSpans(trips[tripIndex]))
            {
                foreach (var section in SectionMatches(span.RouteName))
                {
                    if (firstIndex[section] >= 0) continue;
                    if (geometries[section] is not { } geometry) continue;
                    if (!TryRouteStation(geometry.Stations, span.FromStation, out var from) ||
                        !TryRouteStation(geometry.Stations, span.ToStation, out var to)) continue;
                    var low = Math.Max(Math.Min(from, to), geometry.Low);
                    var high = Math.Min(Math.Max(from, to), geometry.High);
                    if (low >= high) continue;

                    var units = covered[section]!;
                    var newlyCovered = 0;
                    for (var unit = low - geometry.Low; unit < high - geometry.Low; unit++)
                    {
                        if (units[unit]) continue;
                        units[unit] = true;
                        newlyCovered++;
                    }
                    if (newlyCovered == 0) continue;
                    var count = coveredCounts[section] + newlyCovered;
                    coveredCounts[section] = count;
                    if (count < geometry.Length) continue;

                    firstIndex[section] = tripIndex;
                    remaining--;
                }
                if (remaining <= 0) break;
            }
        }

        var sectionIndex = new Dictionary<RailwaySection, int>(sections.Count);
        for (var index = 0; index < sections.Count; index++)
            sectionIndex[sections[index]] = index;

        var completed = new List<(int Index, bool Vertical)>();
        var firstTripByName = new Dictionary<string, PublicTrip>(StringComparer.Ordinal);
        foreach (var corridor in HighSpeedCorridors)
        {
            var completedAt = -1;
            var pending = false;
            foreach (var section in corridor.Sections)
            {
                if (!sectionIndex.TryGetValue(section, out var position) || firstIndex[position] < 0)
                {
                    pending = true;
                    break;
                }
                completedAt = Math.Max(completedAt, firstIndex[position]);
            }
            if (pending) continue;
            completed.Add((completedAt, corridor.Vertical));
            firstTripByName[corridor.Name] = trips[completedAt];
        }

        // 触发判定要看「第几条通道是在哪一趟凑齐的」，按凑齐行程的先后排序。
        completed.Sort((first, second) => first.Index.CompareTo(second.Index));
        return new CorridorCoverage(
            firstTripByName,
            completed.Select(entry => (trips[entry.Index], entry.Vertical)).ToList());
    }

    /// <summary>「神州铁脊」：纵线与横线分别计数，取得条件要求其中一侧达到 3 条。</summary>
    private static (int Vertical, int Horizontal) CompletedCorridorCounts(List<PublicTrip> trips)
    {
        var vertical = 0;
        var horizontal = 0;
        foreach (var (_, isVertical) in CorridorCoverageOf(trips).Completions)
        {
            if (isVertical) vertical++;
            else horizontal++;
        }
        return (vertical, horizontal);
    }

    private static int MaxCompletedCorridorCountInOneDirection(List<PublicTrip> trips)
    {
        var (vertical, horizontal) = CompletedCorridorCounts(trips);
        return Math.Max(vertical, horizontal);
    }

    private static PublicTrip? FirstCorridorCompletion(List<PublicTrip> trips, int required)
    {
        var vertical = 0;
        var horizontal = 0;
        foreach (var (trip, isVertical) in CorridorCoverageOf(trips).Completions)
        {
            if (isVertical) vertical++;
            else horizontal++;
            if (vertical >= required || horizontal >= required) return trip;
        }
        return null;
    }

    /// <summary>「神州铁脊」的明细格式与「百年长河」一致：沿海通道（纵线）：丹大城际线、沈大高速线（下夹河所—大连北）……</summary>
    private static IReadOnlyList<AchievementRequirement> CorridorRequirements(List<PublicTrip> trips)
    {
        var coverage = CorridorCoverageOf(trips);
        return HighSpeedCorridors
            .Select(corridor => new AchievementRequirement(
                corridor.Name,
                $"{corridor.Name}（{(corridor.Vertical ? "纵线" : "横线")}）：" +
                    string.Join("、", corridor.Sections.Select(CorridorSectionLabel)),
                coverage.FirstTripByName.GetValueOrDefault(corridor.Name)))
            .ToList();
    }

    private static string CorridorSectionLabel(RailwaySection section) =>
        section.Name == section.RouteName
            ? section.Name
            : $"{section.Name}（{section.FromStation}—{section.ToStation}）";

    /// <summary>「云梯高架」：只认下行（站序递增）方向完整行经渑池—三门峡的行程。</summary>
    private static PublicTrip? FirstYangliandiBridgeTrip(List<PublicTrip> trips)
    {
        var section = YangliandiBridge[0];
        var stations = FamilyChain(section.RouteName) ??
            RouteStations.Value.GetValueOrDefault(section.RouteName);
        if (stations is null) return null;
        if (!TryRouteStation(stations, section.FromStation, out var from) ||
            !TryRouteStation(stations, section.ToStation, out var to)) return null;
        var low = Math.Min(from, to);
        var high = Math.Max(from, to);
        if (high <= low) return null;
        // 站序递增即下行：陇海线自连云港东排到兰州，渑池在序号上先于三门峡。
        var descending = from < to;
        return First(trips, trip => RouteSpans(trip).Any(span =>
            RouteNameMatches(span.RouteName, section.RouteName) &&
            TryRouteStation(stations, span.FromStation, out var spanFrom) &&
            TryRouteStation(stations, span.ToStation, out var spanTo) &&
            (spanTo > spanFrom) == descending &&
            Math.Min(spanFrom, spanTo) <= low &&
            Math.Max(spanFrom, spanTo) >= high));
    }

    /// <summary>多趟行程拼合覆盖一组区段：每个区段按站序单位累计，短行程可以拼成完整区间。</summary>
    private sealed record SectionGeometry(
        IReadOnlyDictionary<string, int> Stations,
        int Low,
        int High)
    {
        public int Length => High - Low;
    }

    // 与 SectionCoverageCache 一样，结果只取决于行程列表与区段列表，按实例缓存。
    private static readonly ConditionalWeakTable<IReadOnlyList<PublicTrip>,
        ConcurrentDictionary<IReadOnlyList<RailwaySection>, SectionCoverage>> UnionSectionCoverageCache = new();

    private static SectionCoverage UnionSectionCoverageOf(
        IEnumerable<PublicTrip> trips,
        IReadOnlyList<RailwaySection> availableSections)
    {
        if (trips is not List<PublicTrip> list)
            return ComputeUnionSectionCoverage(
                trips as IReadOnlyList<PublicTrip> ?? trips.ToList(), availableSections);
        var cache = UnionSectionCoverageCache.GetValue(list, _ =>
            new ConcurrentDictionary<IReadOnlyList<RailwaySection>, SectionCoverage>(
                ReferenceEqualityComparer.Instance));
        return cache.GetOrAdd(
            availableSections, sections => ComputeUnionSectionCoverage(list, sections));
    }

    private static SectionCoverage ComputeUnionSectionCoverage(
        IReadOnlyList<PublicTrip> trips,
        IReadOnlyList<RailwaySection> availableSections)
    {
        var geometries = new SectionGeometry?[availableSections.Count];
        for (var index = 0; index < availableSections.Count; index++)
        {
            var section = availableSections[index];
            var stations = FamilyChain(section.RouteName) ??
                RouteStations.Value.GetValueOrDefault(section.RouteName);
            if (stations is null) continue;
            if (!TryRouteStation(stations, section.FromStation, out var from) ||
                !TryRouteStation(stations, section.ToStation, out var to)) continue;
            var low = Math.Min(from, to);
            var high = Math.Max(from, to);
            if (high <= low) continue;
            geometries[index] = new SectionGeometry(stations, low, high);
        }

        var covered = new bool[availableSections.Count][];
        var coveredCounts = new int[availableSections.Count];
        for (var index = 0; index < geometries.Length; index++)
            if (geometries[index] is { } geometry)
                covered[index] = new bool[geometry.Length];

        var totalNames = DistinctSectionNameCount(availableSections);
        var completed = new Dictionary<string, int>(StringComparer.Ordinal);
        var selectionIndices = new List<int>();
        var matchesByRoute = new Dictionary<string, int[]>(StringComparer.Ordinal);

        int[] SectionMatches(string routeName)
        {
            if (matchesByRoute.TryGetValue(routeName, out var known)) return known;
            var matches = new List<int>();
            for (var index = 0; index < availableSections.Count; index++)
                if (RouteNameMatches(routeName, availableSections[index].RouteName))
                    matches.Add(index);
            matchesByRoute[routeName] = matches.ToArray();
            return matchesByRoute[routeName];
        }

        for (var tripIndex = 0; tripIndex < trips.Count && completed.Count < totalNames; tripIndex++)
        {
            foreach (var span in RouteSpans(trips[tripIndex]))
            {
                foreach (var sectionIndex in SectionMatches(span.RouteName))
                {
                    var name = availableSections[sectionIndex].Name;
                    if (completed.ContainsKey(name)) continue;
                    if (geometries[sectionIndex] is not { } geometry) continue;
                    var count = coveredCounts[sectionIndex];
                    if (count >= geometry.Length) continue;
                    if (!TryRouteStation(geometry.Stations, span.FromStation, out var from) ||
                        !TryRouteStation(geometry.Stations, span.ToStation, out var to)) continue;
                    var low = Math.Max(Math.Min(from, to), geometry.Low);
                    var high = Math.Min(Math.Max(from, to), geometry.High);
                    if (low >= high) continue;

                    var units = covered[sectionIndex]!;
                    var newlyCovered = 0;
                    for (var unit = low - geometry.Low; unit < high - geometry.Low; unit++)
                    {
                        if (units[unit]) continue;
                        units[unit] = true;
                        newlyCovered++;
                    }
                    if (newlyCovered == 0) continue;
                    count += newlyCovered;
                    coveredCounts[sectionIndex] = count;
                    if (count < geometry.Length) continue;

                    completed[name] = tripIndex;
                    selectionIndices.Add(tripIndex);
                }
                if (completed.Count >= totalNames) break;
            }
        }

        return new SectionCoverage(
            completed.ToDictionary(
                pair => pair.Key,
                pair => trips[pair.Value],
                StringComparer.Ordinal),
            selectionIndices);
    }

    private static int UnionSectionCount(
        IEnumerable<PublicTrip> trips,
        IReadOnlyList<RailwaySection> availableSections) =>
        UnionSectionCoverageOf(trips, availableSections).FirstTripByName.Count;

    /// <summary>至少由多趟行程拼合完整行经 <paramref name="required"/> 个不同区段时返回该次行程。</summary>
    private static PublicTrip? FirstUnionSectionThresholdCompletion(
        List<PublicTrip> trips,
        IReadOnlyList<RailwaySection> availableSections,
        int required)
    {
        if (required <= 0) return trips.Count > 0 ? trips[0] : null;
        var coverage = UnionSectionCoverageOf(trips, availableSections);
        return coverage.SelectionIndices.Count >= required
            ? trips[coverage.SelectionIndices[required - 1]]
            : null;
    }

    private static IReadOnlyList<AchievementRequirement> UnionSectionRequirements(
        List<PublicTrip> trips,
        IReadOnlyList<RailwaySection> availableSections)
    {
        var coverage = UnionSectionCoverageOf(trips, availableSections);
        return availableSections
            .GroupBy(section => section.Name, StringComparer.Ordinal)
            .Select(group => new AchievementRequirement(
                group.Key,
                IntervalLabel(group.First()),
                coverage.FirstTripByName.GetValueOrDefault(group.Key)))
            .ToList();
    }

    private static int SectionCoverageCount(
        IEnumerable<PublicTrip> trips,
        IReadOnlyList<RailwaySection> availableSections) =>
        SectionCoverageOf(trips, availableSections).FirstTripByName.Count;

    private static PublicTrip? FirstSectionCompletion(
        List<PublicTrip> trips,
        IReadOnlyList<RailwaySection> availableSections)
    {
        var required = availableSections
            .Select(section => section.Name)
            .ToHashSet(StringComparer.Ordinal);
        if (required.Count == 0) return null;
        return FirstSectionThresholdCompletion(trips, availableSections, required.Count);
    }

    /// <summary>至少完整行经 <paramref name="required"/> 个不同区段时返回该次行程。</summary>
    private static PublicTrip? FirstSectionThresholdCompletion(
        List<PublicTrip> trips,
        IReadOnlyList<RailwaySection> availableSections,
        int required)
    {
        // 第 k 个区段凑齐的那趟行程，就是按区段名去重后第 k 早的「首次行经」行程。
        if (required <= 0) return trips.Count > 0 ? trips[0] : null;
        var coverage = SectionCoverageOf(trips, availableSections);
        return coverage.SelectionIndices.Count >= required
            ? trips[coverage.SelectionIndices[required - 1]]
            : null;
    }

    /// <summary>至少行经 <paramref name="required"/> 个不同区段时返回该次行程。
    /// 与 <see cref="FirstSectionThresholdCompletion"/> 不同，走法与区段有交集即可，不必完整走完。</summary>
    private static PublicTrip? FirstIntersectingSectionThresholdCompletion(
        List<PublicTrip> trips,
        IReadOnlyList<RailwaySection> availableSections,
        int required)
    {
        var covered = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in trips)
        {
            foreach (var segment in RouteSegments(trip))
                foreach (var section in availableSections)
                    if (IntersectsRouteSection(segment, section))
                        covered.Add(section.Name);
            if (covered.Count >= required) return trip;
        }
        return null;
    }

    /// <summary>只保留线路与两端车站都能在路网库中解析的区段——附表里的线路名未必都能解析。</summary>
    private static IReadOnlyList<RailwaySection> AvailableSections(
        IReadOnlyList<RailwaySection> sections)
    {
        // 同一份静态附表会被进度、明细、满分与分阶反复取用，结果又是区段覆盖缓存的
        // 键之一；按源列表实例缓存，既省去重复过滤，也让缓存键保持稳定。
        return AvailableSectionCache.GetValue(sections, source => source
            .Where(section =>
                SectionStations(section) is { } stations &&
                TryRouteStation(stations, section.FromStation, out _) &&
                TryRouteStation(stations, section.ToStation, out _))
            .ToList());
    }

    private static readonly ConditionalWeakTable<IReadOnlyList<RailwaySection>, IReadOnlyList<RailwaySection>>
        AvailableSectionCache = new();

    private static IReadOnlyDictionary<string, int>? SectionStations(RailwaySection section) =>
        section.SpansLines
            ? FamilyChain(section.RouteName)
            : RouteStations.Value.GetValueOrDefault(section.RouteName);

    /// <summary>区段类成就的进度：按区段名去重计数，分母是实际可判定的区段数；
    /// 传 <paramref name="target"/> 时按该门槛计数（用于「至少 N 段」类成就）。</summary>
    private static AchievementProgress SectionProgress(
        IEnumerable<PublicTrip> trips,
        IReadOnlyList<RailwaySection> sections,
        int? target = null)
    {
        var available = AvailableSections(sections);
        var required = target ?? available
            .Select(section => section.Name)
            .Distinct(StringComparer.Ordinal)
            .Count();
        return P(SectionCoverageCount(trips, available), required);
    }

    // 2.6.1 的线路库删过速度等级词与分段名里的「线」（京港高铁安九段→京港安九段、
    // 宁西线西合段→宁西西合段）；当前线路库恢复成 2.6.0 以前的全名。历史行程里
    // 新旧两种写法都有，所以线路名比对按三档递进：同名 → 去掉末尾「线/铁路」 →
    // 抹平速度等级词与所有「线/铁路」。最后一档会把 京广线 与 京广高铁 归到同一个键，
    // 因此仅当涉及的名字不在线路库里时才启用——在册的两条不同线路绝不合并。
    private static readonly string[] RouteSuffixWords = ["铁路", "线"];
    private static readonly string[] RouteSpeedWords = ["客运专线", "高铁", "客专", "城际", "高速"];

    // 字面规则救不了的别名：跨段合并（宁蓉线、焦柳线）、2.6.1 拆分（广深港）、
    // 2.6.1 与当前库的换词（西渝高速线/西渝西康段 ↔ 西渝高铁西康段、
    // 武西高速线/武西高铁 ↔ 武西高铁云十段/走革段、连镇客专线 ↔ 连镇铁路）。
    // 同一族视为同一条线；中老铁路的磨万段是境外延伸，跨境判定一并认。
    private static readonly string[][] RouteNameFamilies =
    [
        ["广深港高速线", "广深港广深", "广深港福田", "广深港香港"],
        ["宁蓉线", "宁蓉线宁渝段", "宁蓉线成渝段"],
        ["焦柳线", "焦柳线焦怀段", "焦柳线怀柳段"],
        ["西渝高速线", "西渝西康段", "西渝高铁西康段"],
        ["武西高速线", "武西高铁", "武西高铁云十段", "武西高铁走革段", "武西走革段"],
        ["连镇铁路", "连镇客专线"],
        ["中老昆万铁路昆磨段", "昆万昆磨段", "中老昆万铁路磨万段", "昆万磨万段"]
    ];

    private static readonly Lazy<IReadOnlyDictionary<string, string[]>> RouteNameFamilyIndex = new(
        () =>
        {
            var index = new Dictionary<string, HashSet<string>>(StringComparer.Ordinal);
            foreach (var family in RouteNameFamilies)
            foreach (var name in family)
            {
                if (!index.TryGetValue(name, out var members))
                    index[name] = members = new HashSet<string>(StringComparer.Ordinal);
                members.UnionWith(family);
            }
            return index.ToDictionary(
                pair => pair.Key,
                pair => pair.Value.ToArray(),
                StringComparer.Ordinal);
        });

    /// <summary>同族各线首尾相接拼成一条虚拟线的站序，给 2.6.1 拆线后的跨段区段（深港隧道）判定用。</summary>
    private static readonly Lazy<IReadOnlyDictionary<string, IReadOnlyDictionary<string, int>>> RouteFamilyChains =
        new(BuildRouteFamilyChains);

    private static IReadOnlyDictionary<string, int>? FamilyChain(string routeName) =>
        RouteFamilyChains.Value.GetValueOrDefault(routeName.Trim());

    private static IReadOnlyDictionary<string, IReadOnlyDictionary<string, int>> BuildRouteFamilyChains()
    {
        var chains = new Dictionary<string, IReadOnlyDictionary<string, int>>(StringComparer.Ordinal);
        foreach (var family in RouteNameFamilies)
        {
            var lines = family
                .Select(name => RouteStations.Value.TryGetValue(name, out var stations) ? stations : null)
                .Where(stations => stations is not null)
                .Select(stations => stations!.OrderBy(pair => pair.Value).Select(pair => pair.Key).ToList())
                .ToList();
            if (lines.Count < 2) continue;
            var chain = new List<string>(lines[0]);
            var remaining = lines.Skip(1).ToList();
            var joined = true;
            while (remaining.Count > 0)
            {
                var next = remaining.FindIndex(line =>
                    line[0] == chain[^1] || line[^1] == chain[^1]);
                if (next < 0) { joined = false; break; }
                var following = remaining[next];
                remaining.RemoveAt(next);
                if (following[^1] == chain[^1]) following.Reverse();
                chain.AddRange(following.Skip(1));
            }
            // 接不起来的族不建虚拟线——宁可判不了，也不要给出错位的站序。
            if (!joined) continue;
            var index = new Dictionary<string, int>(StringComparer.Ordinal);
            for (var i = 0; i < chain.Count; i++) index.TryAdd(chain[i], i);
            foreach (var name in family) chains[name] = index;
        }
        return chains;
    }

    /// <summary>各版线路库改过个别站名（夏官营客车所→夏官营客所、浦口→浦口南），
    /// 行程里的名称按各自当时的库生成。</summary>
    private static readonly IReadOnlyDictionary<string, string[]> StationNameAliases =
        new Dictionary<string, string[]>(StringComparer.Ordinal)
        {
            ["夏官营客车所"] = ["夏官营客所"],
            ["夏官营客所"] = ["夏官营客车所"],
            ["浦口"] = ["浦口南"],
            ["浦口南"] = ["浦口"]
        };

    private static string TrimRouteSuffix(string value)
    {
        var result = value.Trim();
        foreach (var suffix in RouteSuffixWords)
            if (result.EndsWith(suffix, StringComparison.Ordinal))
                return result[..^suffix.Length];
        return result;
    }

    private static string LooseRouteName(string value)
    {
        var result = value.Trim();
        foreach (var word in RouteSpeedWords)
            result = result.Replace(word, string.Empty, StringComparison.Ordinal);
        foreach (var word in RouteSuffixWords)
            result = result.Replace(word, string.Empty, StringComparison.Ordinal);
        return result;
    }

    private static bool RouteNameMatches(string name, string target)
    {
        var left = name.Trim();
        var right = target.Trim();
        if (left.Length == 0 || right.Length == 0) return false;
        if (string.Equals(left, right, StringComparison.Ordinal)) return true;
        if (RouteNameFamilyIndex.Value.TryGetValue(left, out var family) &&
            family.Contains(right, StringComparer.Ordinal)) return true;
        if (string.Equals(TrimRouteSuffix(left), TrimRouteSuffix(right), StringComparison.Ordinal)) return true;
        if (RouteStations.Value.ContainsKey(left) && RouteStations.Value.ContainsKey(right)) return false;
        return string.Equals(LooseRouteName(left), LooseRouteName(right), StringComparison.Ordinal);
    }

    // 归一化要遍历 794 条云端线路，而行程里出现的线路名种类很少，按名缓存即可。
    private static readonly ConcurrentDictionary<string, IReadOnlyList<string>> CatalogRoutesCache =
        new(StringComparer.Ordinal);

    /// <summary>把行程里的线路名解析到云端线路库里的一到多条线路（同名优先，其次逐档归一）。</summary>
    private static IReadOnlyList<string> CatalogRoutesFor(string name)
    {
        var value = name.Trim();
        return value.Length == 0 ? [] : CatalogRoutesCache.GetOrAdd(value, ResolveCatalogRoutes);
    }

    private static IReadOnlyList<string> ResolveCatalogRoutes(string value)
    {
        var catalog = RouteStations.Value;
        if (catalog.ContainsKey(value)) return [value];
        if (RouteNameFamilyIndex.Value.TryGetValue(value, out var family))
        {
            var familyMatches = family
                .Where(catalog.ContainsKey)
                .Order(StringComparer.Ordinal)
                .ToList();
            if (familyMatches.Count > 0) return familyMatches;
        }
        var suffix = TrimRouteSuffix(value);
        var suffixMatches = catalog.Keys
            .Where(route => string.Equals(TrimRouteSuffix(route), suffix, StringComparison.Ordinal))
            .Order(StringComparer.Ordinal)
            .ToList();
        if (suffixMatches.Count > 0) return suffixMatches;
        var loose = LooseRouteName(value);
        return catalog.Keys
            .Where(route => string.Equals(LooseRouteName(route), loose, StringComparison.Ordinal))
            .Order(StringComparer.Ordinal)
            .ToList();
    }

    /// <summary>区段去重、路线去重用的线路身份：旧名与新名落到同一个键。</summary>
    private static string CanonicalRouteName(string name)
    {
        var value = name.Trim();
        if (value.Length == 0 || RouteStations.Value.ContainsKey(value)) return value;
        var candidates = CatalogRoutesFor(value);
        return candidates.Count > 0 ? candidates[0] : LooseRouteName(value);
    }

    // 同一起终点按站名大小定向后记录经由：往返时经由顺序会整体倒过来，
    // 倒序不归一的话原路往返会被当成两条不同路线。
    private static string CanonicalRouteSignature(PublicTrip trip)
    {
        var names = RouteNames(trip).Select(CanonicalRouteName).ToList();
        if (string.CompareOrdinal(
                NormalizedStation(trip.FromStation),
                NormalizedStation(trip.ToStation)) > 0)
            names.Reverse();
        // 同一线路在枢纽处可能被切成相邻多段（如 西安→窑村、窑村→郑州 都是陇海线），
        // 合并相邻同名段，否则同一走法会被算成不同路线。
        var merged = new List<string>(names.Count);
        foreach (var name in names)
            if (merged.Count == 0 || !string.Equals(merged[^1], name, StringComparison.Ordinal))
                merged.Add(name);
        return string.Join("|", merged);
    }

    private static bool TryRouteStation(
        IReadOnlyDictionary<string, int> stations, string station, out int index)
    {
        var normalized = NormalizedStation(station);
        if (stations.TryGetValue(normalized, out index)) return true;
        if (StationNameAliases.TryGetValue(normalized, out var aliases))
            foreach (var alias in aliases)
                if (stations.TryGetValue(alias, out index))
                    return true;
        index = 0;
        return false;
    }

    private static bool CoversRouteSection(RouteSegment segment, RailwaySection section) =>
        CoversRouteSection(
            segment,
            section.RouteName,
            section.FromStation,
            section.ToStation,
            section.SpansLines);

    private static bool CoversRouteSection(RouteSegment segment, string routeName, string first, string second) =>
        CoversRouteSection(segment, routeName, first, second, spansLines: false);

    private static bool CoversRouteSection(
        RouteSegment segment,
        string routeName,
        string first,
        string second,
        bool spansLines)
    {
        if (!RouteNameMatches(segment.RouteName, routeName)) return false;
        // RouteSpans 会把同族的相邻分段并成一段（宁蓉线宁渝段+成渝段 → 汉口→成都东），
        // 合并段的终点可能落在另一条族内线上，单线站序里查不到。族内各线能首尾相接时
        // 统一用整族站序，分段和区段才在同一套序号上比较。
        var stations = FamilyChain(routeName);
        if (stations is null && !spansLines)
            stations = RouteStationsByName(routeName);
        if (stations is null) return false;
        if (!TryRouteStation(stations, segment.FromStation, out var from) ||
            !TryRouteStation(stations, segment.ToStation, out var to)) return false;
        if (!TryRouteStation(stations, first, out var start) ||
            !TryRouteStation(stations, second, out var end)) return false;
        var low = Math.Min(start, end); var high = Math.Max(start, end);
        return Math.Min(from, to) <= low && Math.Max(from, to) >= high;
    }

    // 「行程 × 区段」的组合会把同一条线路名反复送进模糊回退，而回退要线性扫整个
    // 线路库（近 800 条）。线路库只读，按名缓存查表结果即可。
    private static readonly ConcurrentDictionary<string, Lazy<IReadOnlyDictionary<string, int>?>> RouteStationsByNameCache = new();

    private static IReadOnlyDictionary<string, int>? RouteStationsByName(string routeName) =>
        RouteStationsByNameCache.GetOrAdd(routeName, name =>
            new Lazy<IReadOnlyDictionary<string, int>?>(() =>
                RouteStations.Value.GetValueOrDefault(name) ??
                RouteStations.Value.FirstOrDefault(item =>
                    item.Key.Contains(name, StringComparison.Ordinal) ||
                    RouteNameMatches(name, item.Key)).Value)).Value;

    private static IReadOnlyDictionary<string, IReadOnlyDictionary<string, int>> LoadRouteStations()
    {
        var path = Path.Combine(AppContext.BaseDirectory, "Assets", "db", "routes.db");
        if (!File.Exists(path)) return new Dictionary<string, IReadOnlyDictionary<string, int>>(StringComparer.Ordinal);
        using var connection = new SqliteConnection($"Data Source={path};Mode=ReadOnly");
        connection.Open();
        using var command = connection.CreateCommand();
        command.CommandText = "SELECT l.line_name, ls.station, ls.seq FROM lines l JOIN line_stations ls USING(line_id) ORDER BY l.line_id, ls.seq";
        using var reader = command.ExecuteReader();
        var result = new Dictionary<string, Dictionary<string, int>>(StringComparer.Ordinal);
        while (reader.Read())
        {
            var route = reader.GetString(0); var station = NormalizedStation(reader.GetString(1));
            if (!result.TryGetValue(route, out var stations)) result[route] = stations = new(StringComparer.Ordinal);
            stations.TryAdd(station, reader.GetInt32(2));
        }
        return result.ToDictionary(item => item.Key, item => (IReadOnlyDictionary<string, int>)item.Value, StringComparer.Ordinal);
    }

    private static bool UnlocksCommuterSpecial(PublicTrip trip)
    {
        if (NormalizedSeatType(trip.SeatType) is not ("优选一等座" or "一等座" or "商务座" or "特等座")) return false;
        var from = NormalizedStation(trip.FromStation);
        var to = NormalizedStation(trip.ToStation);
        return ((from is "北京" or "北京南") && to is "上海虹桥" or "上海") ||
            ((from is "上海虹桥" or "上海") && to is "北京" or "北京南");
    }

    private static PublicTrip? FirstRailwayBureauCompletion(List<PublicTrip> trips) =>
        FirstCollectionCompletion(trips, RailwayBureaus.Keys.ToHashSet(StringComparer.Ordinal), trip =>
        {
            var company = trip.CompanyName?.Trim() ?? string.Empty;
            var bureau = RailwayBureaus.FirstOrDefault(entry => entry.Value.Contains(company)).Key;
            return bureau is null ? [] : [bureau];
        });

    private static bool UnlocksStoredUpReward(PublicTrip trip) =>
        trip.Price == 0 && trip.MileageKm > 50 && NormalizedSeatType(trip.SeatType) is "商务座" or "特等座";

    private static bool UnlocksIcyWorld(PublicTrip trip)
    {
        if (NormalizedStation(trip.FromStation) == "根河" && Departure(trip).Month is 12 or 1 or 2) return true;
        var arrival = trip.ArrivalTime ?? Departure(trip);
        return NormalizedStation(trip.ToStation) == "根河" && arrival.Month is 12 or 1 or 2;
    }

    private static bool UnlocksVowAtQinling(PublicTrip trip)
    {
        var departure = Departure(trip);
        if (NormalizedStation(trip.FromStation) == "秦岭" && IsRomanticDate(departure))
            return true;
        var arrival = trip.ArrivalTime ?? departure;
        return NormalizedStation(trip.ToStation) == "秦岭" && IsRomanticDate(arrival);
    }

    private static bool UnlocksNewYearsEve(PublicTrip trip)
    {
        if (trip.ArrivalTime is null || trip.ArrivalTime < Departure(trip)) return false;
        var departure = Departure(trip);
        var arrival = trip.ArrivalTime.Value;
        if (arrival.Year > departure.Year) return true;
        try
        {
            return ChineseCalendar.GetYear(arrival) > ChineseCalendar.GetYear(departure);
        }
        catch (ArgumentOutOfRangeException)
        {
            return false;
        }
    }

    private static bool UnlocksMonotonousTrainNumber(PublicTrip trip)
    {
        var digits = Regex.Replace(trip.TrainNumber ?? string.Empty, "[A-Za-z]", string.Empty)
            .Replace(" ", string.Empty);
        return Regex.IsMatch(digits, @"^(\d)\1{2,3}$");
    }

    /// <summary>特别贺礼：元旦当天乘坐以当年年份命名的列车。</summary>
    private static bool UnlocksSpecialGift(PublicTrip trip)
    {
        var departure = Departure(trip);
        if (departure.Month != 1 || departure.Day != 1) return false;
        var digits = Regex.Replace(trip.TrainNumber ?? string.Empty, "[A-Za-z]", string.Empty)
            .Replace(" ", string.Empty);
        return digits.Length > 0 && digits == departure.Year.ToString(CultureInfo.InvariantCulture);
    }

    private static PublicTrip? FirstThreeTicketSameTrainCompletion(List<PublicTrip> trips)
    {
        var chainLengths = Enumerable.Repeat(1, trips.Count).ToArray();
        for (var currentIndex = 0; currentIndex < trips.Count; currentIndex++)
        {
            var current = trips[currentIndex];
            var train = current.TrainNumber.Trim().ToUpperInvariant();
            var from = NormalizedStation(current.FromStation);
            if (train.Length == 0 || from.Length == 0) continue;
            for (var previousIndex = 0; previousIndex < currentIndex; previousIndex++)
            {
                var previous = trips[previousIndex];
                if (previous.ArrivalTime is null || previous.TrainNumber.Trim().ToUpperInvariant() != train ||
                    NormalizedStation(previous.ToStation) != from || Departure(current) < previous.ArrivalTime) continue;
                chainLengths[currentIndex] = Math.Max(chainLengths[currentIndex], chainLengths[previousIndex] + 1);
            }
            if (chainLengths[currentIndex] >= 3) return current;
        }
        return null;
    }

    private static PublicTrip? FirstTightTransfer(List<PublicTrip> trips)
    {
        var arrivals = ArrivalsByStation(trips);
        for (var outgoingIndex = 0; outgoingIndex < trips.Count; outgoingIndex++)
        {
            var outgoing = trips[outgoingIndex];
            var station = NormalizedStation(outgoing.FromStation);
            if (station.Length == 0 || !arrivals.TryGetValue(station, out var list)) continue;
            var departure = Departure(outgoing);
            var index = LastArrivalAtOrBefore(list, departure);
            while (index >= 0 && list[index].Index >= outgoingIndex) index--;
            if (index < 0) continue;
            // 同车换座不是换乘：到达与出发必须是不同车次。
            if (SameTrainNumber(trips[list[index].Index], outgoing)) continue;
            if (departure - list[index].Arrival < TimeSpan.FromMinutes(10)) return outgoing;
        }
        return null;
    }

    private static PublicTrip? FirstTwinInterchange(List<PublicTrip> trips)
    {
        var matches = TwinInterchangePairs
            .Select(pair => FirstStationPairWithin(
                trips, pair.Rail, pair.Intercity, TimeSpan.FromHours(1)))
            .Where(trip => trip is not null)
            .Select(trip => trip!)
            .ToList();
        return matches.Count == 0
            ? null
            : matches.OrderBy(trip => trips.IndexOf(trip)).First();
    }

    /// <summary>「象塔一隅」「左右为难」：有座位的二等座行程中落座指定排号至少 10 次且占三分之一以上，
    /// 无座与不对号入座不计入分母。</summary>
    private static PublicTrip? FirstSeatRowCompletion(List<PublicTrip> trips, char row)
    {
        var secondClass = 0;
        var matching = 0;
        foreach (var trip in trips)
        {
            if (!CountsTowardSeatRow(trip)) continue;
            secondClass++;
            if (SeatRow(trip.SeatNumber) != row) continue;
            matching++;
            if (matching >= 10 && matching * 3 >= secondClass) return trip;
        }
        return null;
    }

    /// <summary>座号里的排号字母（“05车12F号”取 F，“11车11A”取 A）。</summary>
    private static char? SeatRow(string? value)
    {
        if (string.IsNullOrWhiteSpace(value)) return null;
        var match = Regex.Match(value, @"([A-Za-z])\s*(?:号)?\s*$");
        return match.Success ? char.ToUpperInvariant(match.Groups[1].Value[0]) : null;
    }

    /// <summary>「戈壁惊雷」：乘 8921/2/3/4 次（现 Z1121/2/3/4）到达低窝铺站时直接给满 50 点。</summary>
    private static bool ArrivedByGobiTrain(List<PublicTrip> trips) =>
        trips.Any(trip => NormalizedStation(trip.ToStation) == "低窝铺" &&
            Regex.IsMatch(trip.TrainNumber.Trim(), @"^(?:892[1-4]|Z112[1-4])$", RegexOptions.IgnoreCase));

    private static PublicTrip? FirstWellPreparedTransfer(List<PublicTrip> trips)
    {
        for (var outgoingIndex = 0; outgoingIndex < trips.Count; outgoingIndex++)
        {
            var outgoing = trips[outgoingIndex];
            var station = NormalizedStation(outgoing.FromStation);
            var destination = NormalizedStation(outgoing.ToStation);
            if (station.Length == 0 || destination.Length == 0) continue;
            for (var incomingIndex = 0; incomingIndex < outgoingIndex; incomingIndex++)
            {
                var incoming = trips[incomingIndex];
                if (incoming.ArrivalTime is null || NormalizedStation(incoming.ToStation) != station ||
                    NormalizedStation(incoming.FromStation) == destination) continue;
                var transfer = Departure(outgoing) - incoming.ArrivalTime.Value;
                if (transfer >= TimeSpan.FromHours(6) && transfer <= TimeSpan.FromHours(12)) return outgoing;
            }
        }
        return null;
    }

    private static PublicTrip? FirstTransferChainCompletion(List<PublicTrip> trips, int targetTransfers) =>
        TransferChain(trips, targetTransfers).Trigger;

    /// <summary>「辗转挪移」的换乘链。每次换乘间隔 ≤3 小时，且首程发车到末程到达
    /// 必须落在同一个自然日内。同一座站（含「两面一体」站对）返回每换乘次数下
    /// 最晚的首程发车时间——越晚越容易满足单日窗口，且不影响次数。</summary>
    private static (int MaxCount, PublicTrip? Trigger, IReadOnlyList<PublicTrip> Chain) TransferChain(
        List<PublicTrip> trips, int targetTransfers)
    {
        var arrivals = ArrivalsByStation(trips, TransferStationKey);
        var starts = new Dictionary<int, DateTime>[trips.Count];
        var previous = new Dictionary<int, int>[trips.Count];
        for (var index = 0; index < trips.Count; index++)
        {
            starts[index] = [];
            previous[index] = [];
        }
        var maxCount = 0;
        var bestIndex = -1;
        PublicTrip? trigger = null;
        for (var outgoingIndex = 0; outgoingIndex < trips.Count; outgoingIndex++)
        {
            var outgoing = trips[outgoingIndex];
            var departure = Departure(outgoing);
            var arrival = Arrival(outgoing);
            starts[outgoingIndex][0] = departure;
            previous[outgoingIndex][0] = -1;
            var station = TransferStationKey(NormalizedStation(outgoing.FromStation));
            if (station.Length > 0 && arrivals.TryGetValue(station, out var list))
            {
                var earliest = departure - TimeSpan.FromHours(3);
                for (var index = LastArrivalAtOrBefore(list, departure);
                     index >= 0 && list[index].Arrival >= earliest;
                     index--)
                {
                    var incomingIndex = list[index].Index;
                    if (incomingIndex >= outgoingIndex) continue;
                    foreach (var (count, start) in starts[incomingIndex])
                    {
                        if (arrival.Date != start.Date) continue;
                        var next = count + 1;
                        if (!starts[outgoingIndex].TryGetValue(next, out var existing) ||
                            existing < start)
                        {
                            starts[outgoingIndex][next] = start;
                            previous[outgoingIndex][next] = incomingIndex;
                        }
                    }
                }
            }
            foreach (var (count, start) in starts[outgoingIndex])
            {
                if (arrival.Date != start.Date) continue;
                if (count >= maxCount)
                {
                    maxCount = count;
                    bestIndex = outgoingIndex;
                }
                if (trigger is null && count >= targetTransfers) trigger = outgoing;
            }
        }

        var chain = new List<PublicTrip>(maxCount + 1);
        var cursor = bestIndex;
        var remaining = maxCount;
        while (cursor >= 0)
        {
            chain.Add(trips[cursor]);
            if (remaining <= 0 || !previous[cursor].TryGetValue(remaining, out var prior))
                break;
            cursor = prior;
            remaining--;
        }
        chain.Reverse();
        return (maxCount, trigger, chain);
    }

    /// <summary>「辗转挪移」：按顺序列出最长换乘链上的行程。</summary>
    private static IReadOnlyList<AchievementTripHighlight> TransferChainHighlights(
        List<PublicTrip> trips)
    {
        var chain = MaxTransferChain(trips).Chain;
        if (chain.Count < 2) return [];
        return chain
            .Select((trip, index) => new AchievementTripHighlight($"第 {index + 1} 程", trip))
            .ToList();
    }

    private static IReadOnlyList<AchievementTripHighlight> FirstNHighlights(
        List<PublicTrip> trips,
        int count)
    {
        var highlights = new List<AchievementTripHighlight>();
        foreach (var trip in trips.Take(Math.Min(count, trips.Count)))
            highlights.Add(new AchievementTripHighlight(
                $"第 {highlights.Count + 1} 次", trip));
        return highlights;
    }

    private static IReadOnlyList<AchievementTripHighlight> DayStreakHighlights(
        List<PublicTrip> trips)
    {
        var firstByDay = TripDays(trips);
        var days = firstByDay.Keys.ToList();
        var bestStart = -1;
        var bestLength = 0;
        var currentLength = 0;
        DateTime? previous = null;
        for (var index = 0; index < days.Count; index++)
        {
            currentLength = previous is not null && (days[index] - previous.Value).Days == 1
                ? currentLength + 1
                : 1;
            if (currentLength > bestLength)
            {
                bestLength = currentLength;
                bestStart = index - currentLength + 1;
            }
            previous = days[index];
        }
        if (bestLength == 0) return [];
        return days
            .Skip(bestStart)
            .Take(bestLength)
            .Select((day, index) => new AchievementTripHighlight(
                $"第 {index + 1} 天", firstByDay[day]))
            .ToList();
    }

    private static IReadOnlyList<AchievementTripHighlight> SeatRowHighlights(
        List<PublicTrip> trips,
        char row)
    {
        var highlights = new List<AchievementTripHighlight>();
        foreach (var trip in trips)
        {
            if (!CountsTowardSeatRow(trip) || SeatRow(trip.SeatNumber) != row) continue;
            highlights.Add(new AchievementTripHighlight(
                $"{row} 座 · 第 {highlights.Count + 1} 次", trip));
        }
        return highlights;
    }

    private static IReadOnlyList<AchievementTripHighlight> SlowPassengerHighlights(
        List<PublicTrip> trips)
    {
        var highlights = new List<AchievementTripHighlight>();
        foreach (var trip in trips)
        {
            if (!IsSlowPassengerTrain(trip)) continue;
            highlights.Add(new AchievementTripHighlight(
                $"普客 · 第 {highlights.Count + 1} 次", trip));
        }
        return highlights;
    }

    private static IReadOnlyList<AchievementTripHighlight> SubstituteSeatHighlights(
        List<PublicTrip> trips)
    {
        var highlights = new List<AchievementTripHighlight>();
        foreach (var trip in trips)
        {
            if (!IsSubstituteSeat(trip.SeatType)) continue;
            highlights.Add(new AchievementTripHighlight(
                $"代用席位 · 第 {highlights.Count + 1} 次", trip));
        }
        return highlights;
    }

    private static IReadOnlyList<AchievementTripHighlight> RouteTrainHighlights(
        List<PublicTrip> trips)
    {
        var groups = new Dictionary<(string From, string To),
            (HashSet<string> Trains, List<PublicTrip> Trips, int FirstIndex)>();
        for (var index = 0; index < trips.Count; index++)
        {
            var trip = trips[index];
            var from = NormalizedStation(trip.FromStation);
            var to = NormalizedStation(trip.ToStation);
            var train = WhitespaceRegex().Replace(trip.TrainNumber, string.Empty).ToUpperInvariant();
            if (from.Length == 0 || to.Length == 0 || train.Length == 0) continue;
            var key = (from, to);
            if (!groups.TryGetValue(key, out var group))
                groups[key] = group = (new HashSet<string>(StringComparer.Ordinal), [], index);
            if (!group.Trains.Add(train)) continue;
            group.Trips.Add(trip);
        }
        var best = groups.Values
            .OrderByDescending(group => group.Trains.Count)
            .ThenBy(group => group.FirstIndex)
            .FirstOrDefault();
        if (best.Trains is null || best.Trains.Count == 0) return [];
        return best.Trips
            .Select((trip, index) => new AchievementTripHighlight(
                $"第 {index + 1} 个车次", trip))
            .ToList();
    }

    private static IReadOnlyList<AchievementTripHighlight> StationDepartureHighlights(
        List<PublicTrip> trips,
        int count)
    {
        var groups = new Dictionary<string, (List<PublicTrip> Trips, int FirstIndex)>(
            StringComparer.Ordinal);
        for (var index = 0; index < trips.Count; index++)
        {
            var station = NormalizedStation(trips[index].FromStation);
            if (station.Length == 0) continue;
            if (!groups.TryGetValue(station, out var group))
                groups[station] = group = ([], index);
            group.Trips.Add(trips[index]);
        }
        var best = groups
            .OrderByDescending(pair => pair.Value.Trips.Count)
            .ThenBy(pair => pair.Value.FirstIndex)
            .FirstOrDefault();
        if (best.Value.Trips is null || best.Value.Trips.Count == 0) return [];
        return best.Value.Trips
            .Take(count)
            .Select((trip, index) => new AchievementTripHighlight(
                $"第 {index + 1} 次从 {best.Key} 出发", trip))
            .ToList();
    }

    private static IReadOnlyList<AchievementTripHighlight> MultipleLocomotiveHighlights(
        List<PublicTrip> trips)
    {
        var highlights = new List<AchievementTripHighlight>();
        foreach (var trip in trips)
        {
            if (LocomotiveCount(trip.RollingStock) < 2) continue;
            highlights.Add(new AchievementTripHighlight(
                $"多机牵引 · 第 {highlights.Count + 1} 次", trip));
        }
        return highlights;
    }

    private static IReadOnlyList<AchievementTripHighlight> RelayLocomotiveHighlights(
        List<PublicTrip> trips)
    {
        var highlights = new List<AchievementTripHighlight>();
        foreach (var trip in trips)
        {
            if (LocomotiveChangeCount(trip.RollingStock) < 3) continue;
            highlights.Add(new AchievementTripHighlight(
                $"换挂 · 第 {highlights.Count + 1} 次", trip));
        }
        return highlights;
    }

    private static IReadOnlyList<AchievementTripHighlight> LuxuryStreakHighlights(
        List<PublicTrip> trips)
    {
        var bestStart = -1;
        var bestLength = 0;
        var currentStart = 0;
        var currentLength = 0;
        for (var index = 0; index < trips.Count; index++)
        {
            if (LuxurySeatTypes.Contains(NormalizedSeatType(trips[index].SeatType)))
            {
                if (currentLength == 0) currentStart = index;
                currentLength++;
                if (currentLength > bestLength)
                {
                    bestLength = currentLength;
                    bestStart = currentStart;
                }
            }
            else
            {
                currentLength = 0;
            }
        }
        if (bestLength == 0) return [];
        return trips
            .Skip(bestStart)
            .Take(bestLength)
            .Select((trip, index) => new AchievementTripHighlight(
                $"第 {index + 1} 程", trip))
            .ToList();
    }

    private static IReadOnlyList<AchievementTripHighlight> MismatchedModelHighlights(
        List<PublicTrip> trips)
    {
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var highlights = new List<AchievementTripHighlight>();
        foreach (var trip in trips)
        {
            if (!IsLetterMismatch(trip)) continue;
            var train = TrainNumberClassifier.Normalize(trip.TrainNumber);
            if (!seen.Add(train)) continue;
            highlights.Add(new AchievementTripHighlight(
                $"不匹配 · {train}", trip));
        }
        return highlights;
    }

    private static IReadOnlyList<AchievementTripHighlight> RepeatedTripHighlights(
        List<PublicTrip> trips)
    {
        var groups = new Dictionary<RepeatedTripKey, List<PublicTrip>>();
        var firstIndex = new Dictionary<RepeatedTripKey, int>();
        for (var index = 0; index < trips.Count; index++)
        {
            var trip = trips[index];
            if (!CountsTowardRepeatedTrip(trip)) continue;
            var key = RepeatedTripKeyFor(trip);
            if (!groups.TryGetValue(key, out var list))
            {
                groups[key] = list = [];
                firstIndex[key] = index;
            }
            list.Add(trip);
        }
        var best = groups
            .OrderByDescending(pair => pair.Value.Count)
            .ThenBy(pair => firstIndex[pair.Key])
            .FirstOrDefault();
        if (best.Value is null || best.Value.Count < 2) return [];
        return best.Value
            .Select((trip, index) => new AchievementTripHighlight(
                $"第 {index + 1} 次", trip))
            .ToList();
    }

    private static IReadOnlyList<AchievementTripHighlight> SameTrainChainHighlights(
        List<PublicTrip> trips)
    {
        var lengths = Enumerable.Repeat(1, trips.Count).ToArray();
        var previous = Enumerable.Repeat(-1, trips.Count).ToArray();
        var bestIndex = -1;
        for (var currentIndex = 0; currentIndex < trips.Count; currentIndex++)
        {
            var current = trips[currentIndex];
            var train = current.TrainNumber.Trim().ToUpperInvariant();
            var from = NormalizedStation(current.FromStation);
            if (train.Length > 0 && from.Length > 0)
            {
                for (var previousIndex = 0; previousIndex < currentIndex; previousIndex++)
                {
                    var earlier = trips[previousIndex];
                    if (earlier.ArrivalTime is null ||
                        earlier.TrainNumber.Trim().ToUpperInvariant() != train ||
                        NormalizedStation(earlier.ToStation) != from ||
                        Departure(current) < earlier.ArrivalTime) continue;
                    if (lengths[previousIndex] + 1 <= lengths[currentIndex]) continue;
                    lengths[currentIndex] = lengths[previousIndex] + 1;
                    previous[currentIndex] = previousIndex;
                }
            }
            if (bestIndex < 0 || lengths[currentIndex] > lengths[bestIndex])
                bestIndex = currentIndex;
        }
        if (bestIndex < 0 || lengths[bestIndex] < 3) return [];
        var chain = new List<PublicTrip>();
        for (var cursor = bestIndex; cursor >= 0; cursor = previous[cursor])
            chain.Add(trips[cursor]);
        chain.Reverse();
        return chain
            .Select((trip, index) => new AchievementTripHighlight(
                $"同一列车 · 第 {index + 1} 张", trip))
            .ToList();
    }

    private static IReadOnlyList<AchievementTripHighlight> CardinalStationHighlights(
        List<PublicTrip> trips)
    {
        var order = new[] { string.Empty, "东", "西", "南", "北" };
        var required = order.ToHashSet(StringComparer.Ordinal);
        var visited = new Dictionary<string, Dictionary<string, PublicTrip>>(
            StringComparer.Ordinal);
        var firstIndex = new Dictionary<string, int>(StringComparer.Ordinal);
        for (var index = 0; index < trips.Count; index++)
        {
            foreach (var raw in new[] { trips[index].FromStation, trips[index].ToStation })
            {
                var normalized = NormalizedStation(raw);
                if (normalized.Length == 0) continue;
                var match = Regex.Match(normalized, @"^(.+)(东|西|南|北)$");
                var city = match.Success ? match.Groups[1].Value : normalized;
                var direction = match.Success ? match.Groups[2].Value : string.Empty;
                if (!visited.TryGetValue(city, out var byDirection))
                {
                    visited[city] = byDirection = new Dictionary<string, PublicTrip>(
                        StringComparer.Ordinal);
                    firstIndex[city] = index;
                }
                byDirection.TryAdd(direction, trips[index]);
                if (!required.IsSubsetOf(byDirection.Keys)) continue;
                return CardinalHighlights(city, byDirection, order);
            }
        }
        var best = visited
            .OrderByDescending(pair => pair.Value.Count)
            .ThenBy(pair => firstIndex[pair.Key])
            .FirstOrDefault();
        return best.Value is null ? [] : CardinalHighlights(best.Key, best.Value, order);
    }

    private static IReadOnlyList<AchievementTripHighlight> CardinalHighlights(
        string city,
        IReadOnlyDictionary<string, PublicTrip> byDirection,
        IEnumerable<string> order) =>
        order
            .Where(byDirection.ContainsKey)
            .Select(direction => new AchievementTripHighlight(
                $"{city}{direction}站", byDirection[direction]))
            .ToList();

    private static IReadOnlyList<AchievementTripHighlight> Rolling24HourHighlights(
        List<PublicTrip> trips)
    {
        var ordered = trips.OrderBy(Departure).ThenBy(trip => trip.TicketId).ToList();
        var window = TimeSpan.FromHours(24);
        var bestMileage = 0d;
        var bestTrips = new List<PublicTrip>();
        for (var start = 0; start < ordered.Count; start++)
        {
            var startTime = Departure(ordered[start]);
            var windowTrips = new List<PublicTrip>();
            var mileage = 0d;
            for (var end = start; end < ordered.Count; end++)
            {
                if (Departure(ordered[end]) - startTime > window) break;
                if (Arrival(ordered[end]) - startTime > window) continue;
                mileage += Math.Max(0, ordered[end].MileageKm);
                windowTrips.Add(ordered[end]);
                if (mileage <= bestMileage) continue;
                bestMileage = mileage;
                bestTrips = [.. windowTrips];
            }
        }
        return bestTrips
            .Select((trip, index) => new AchievementTripHighlight(
                $"24 小时内 · 第 {index + 1} 程", trip))
            .ToList();
    }

    private static IReadOnlyList<AchievementTripHighlight> ThirtyDaySpendingHighlights(
        List<PublicTrip> trips)
    {
        var ordered = trips.OrderBy(Departure).ThenBy(trip => trip.TicketId).ToList();
        var bestTotal = 0d;
        var bestTrips = new List<PublicTrip>();
        for (var end = 0; end < ordered.Count; end++)
        {
            var endTime = Departure(ordered[end]);
            var windowTrips = new List<PublicTrip>();
            var total = 0d;
            for (var start = end; start >= 0; start--)
            {
                if (endTime - Departure(ordered[start]) > TimeSpan.FromDays(30)) break;
                total += ordered[start].Price;
                windowTrips.Add(ordered[start]);
                if (total <= bestTotal) continue;
                bestTotal = total;
                bestTrips = [.. windowTrips];
            }
        }
        bestTrips.Reverse();
        return bestTrips
            .Select((trip, index) => new AchievementTripHighlight(
                $"30 天内 · 第 {index + 1} 张", trip))
            .ToList();
    }

    private static IReadOnlyList<AchievementTripHighlight> RedemptionHighlights(
        List<PublicTrip> trips)
    {
        var ordered = trips
            .Where(IsRedeemedTicket)
            .OrderBy(Departure)
            .ThenBy(trip => trip.TicketId)
            .ToList();
        var bestCount = 0;
        var bestTrips = new List<PublicTrip>();
        for (var end = 0; end < ordered.Count; end++)
        {
            var endTime = Departure(ordered[end]);
            var windowTrips = new List<PublicTrip>();
            for (var start = end; start >= 0; start--)
            {
                if (endTime - Departure(ordered[start]) > TimeSpan.FromDays(30)) break;
                windowTrips.Add(ordered[start]);
            }
            if (windowTrips.Count <= bestCount) continue;
            bestCount = windowTrips.Count;
            bestTrips = [.. windowTrips];
        }
        bestTrips.Reverse();
        return bestTrips
            .Select((trip, index) => new AchievementTripHighlight(
                $"第 {index + 1} 次兑换", trip))
            .ToList();
    }

    private static IReadOnlyList<AchievementTripHighlight> SpendHighlights(
        List<PublicTrip> trips)
    {
        var highlights = new List<AchievementTripHighlight>();
        foreach (var trip in trips)
        {
            if (trip.Price <= 2000) continue;
            highlights.Add(new AchievementTripHighlight(
                $"高价票 · 第 {highlights.Count + 1} 张", trip));
        }
        return highlights;
    }

    private static readonly ConditionalWeakTable<PublicTrip, IReadOnlyList<string>> RouteNameCache = new();
    private static readonly ConditionalWeakTable<PublicTrip, IReadOnlyList<RouteSegment>> RouteSegmentCache = new();
    private static readonly ConditionalWeakTable<PublicTrip, IReadOnlyList<RouteSegment>> RouteSpanCache = new();

    // 同一趟行程的经由串在一次 Evaluate 里会被几十个成就反复解析，按行程对象缓存结果。
    // 键是弱引用，行程被回收后缓存条目随之消失。
    private static IEnumerable<string> RouteNames(PublicTrip trip) =>
        RouteNameCache.GetValue(trip, ParseRouteNames);

    private static IReadOnlyList<string> ParseRouteNames(PublicTrip trip)
    {
        try
        {
            using var document = JsonDocument.Parse(trip.ViaRoutes);
            if (document.RootElement.ValueKind != JsonValueKind.Array) return [];
            return document.RootElement.EnumerateArray()
                .Where(item => item.ValueKind == JsonValueKind.Object && item.TryGetProperty("routeName", out var name) &&
                    name.ValueKind == JsonValueKind.String)
                .Select(item => item.GetProperty("routeName").GetString()?.Trim() ?? string.Empty)
                .Where(name => name.Length > 0)
                .ToList();
        }
        catch (JsonException)
        {
            return [];
        }
    }

    private static IReadOnlyList<RouteSegment> RouteSegments(PublicTrip trip) =>
        RouteSegmentCache.GetValue(trip, ParseRouteSegments);

    private static IReadOnlyList<RouteSegment> ParseRouteSegments(PublicTrip trip)
    {
        try
        {
            using var document = JsonDocument.Parse(trip.ViaRoutes);
            if (document.RootElement.ValueKind != JsonValueKind.Array) return [];
            var segments = new List<RouteSegment>();
            foreach (var item in document.RootElement.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object ||
                    !item.TryGetProperty("routeName", out var routeValue) ||
                    !item.TryGetProperty("fromStation", out var fromValue) ||
                    !item.TryGetProperty("toStation", out var toValue) ||
                    !item.TryGetProperty("mileageKm", out var mileageValue) ||
                    routeValue.ValueKind != JsonValueKind.String ||
                    fromValue.ValueKind != JsonValueKind.String ||
                    toValue.ValueKind != JsonValueKind.String ||
                    mileageValue.ValueKind != JsonValueKind.Number ||
                    !mileageValue.TryGetDouble(out var mileage)) continue;
                var route = routeValue.GetString()?.Trim() ?? string.Empty;
                var from = fromValue.GetString()?.Trim() ?? string.Empty;
                var to = toValue.GetString()?.Trim() ?? string.Empty;
                if (route.Length == 0 || from.Length == 0 || to.Length == 0) continue;
                segments.Add(new RouteSegment(route, from, to, mileage));
            }
            return segments;
        }
        catch (JsonException)
        {
            return [];
        }
    }

    /// <summary>把同一线路族里相邻的几段并成一段：2.6.1 的库把 广深港高速线 拆成广深/福田/香港
    /// 三条，一段行程因此会在同一条物理线路上留下两三条相邻段，逐段判定会漏掉跨段的区段
    /// （深港隧道的 深圳北-香港西九龙）。只并显式登记过的族，不按归一化键并——那会把
    /// 京广线与京广高铁并为一条。</summary>
    private static IReadOnlyList<RouteSegment> RouteSpans(PublicTrip trip) =>
        RouteSpanCache.GetValue(trip, BuildRouteSpans);

    private static IReadOnlyList<RouteSegment> BuildRouteSpans(PublicTrip trip)
    {
        var spans = new List<RouteSegment>();
        foreach (var segment in RouteSegments(trip))
        {
            if (spans.Count > 0)
            {
                var previous = spans[^1];
                // 只有首尾相接的两段才合并：2.6.1 的库把广深港高速线拆成了广深/福田/香港三条，
                // 深圳北→福田、福田→香港西九龙 要拼回一段才覆盖得了深港隧道这一区间。
                if (NormalizedStation(previous.ToStation) == NormalizedStation(segment.FromStation) &&
                    RouteNameFamilyIndex.Value.TryGetValue(previous.RouteName, out var family) &&
                    family.Contains(segment.RouteName, StringComparer.Ordinal))
                {
                    spans[^1] = previous with
                    {
                        ToStation = segment.ToStation,
                        MileageKm = previous.MileageKm + segment.MileageKm
                    };
                    continue;
                }
            }
            spans.Add(segment);
        }
        return spans;
    }

    /// <summary>一趟行程里连续换线的最多次数：相邻两段首尾相接、线路不同，即在中间站换线一次；
    /// 同族线路（库把同一条物理线拆成的几条）不算换线。换线站还必须在线路表上彼此相邻：
    /// 连接两个换线站的那一段在线路表里必须是相邻站对，长区间换线会打断连续计数。
    /// 复杂路径要求单程连续换线至少四次。</summary>
    private static int MaxComplexPathChangeCount(IEnumerable<PublicTrip> trips) =>
        trips.Select(ComplexPathChangeCount).DefaultIfEmpty(0).Max();

    private static bool UnlocksComplexPath(PublicTrip trip) => ComplexPathChangeCount(trip) >= 4;

    private static int ComplexPathChangeCount(PublicTrip trip)
    {
        var segments = RouteSegments(trip);
        var longest = 0;
        var current = 0;
        for (var index = 1; index < segments.Count; index++)
        {
            var previous = segments[index - 1];
            var segment = segments[index];
            if (NormalizedStation(previous.ToStation) != NormalizedStation(segment.FromStation) ||
                SameRouteFamily(previous.RouteName, segment.RouteName) ||
                CanonicalRouteName(previous.RouteName) == CanonicalRouteName(segment.RouteName))
            {
                current = 0;
                continue;
            }
            // previous 的起终点就是上一处换线站与当前换线站；它们在线路表上相邻时，
            // 当前换线才能接着上一段连续计数，否则从这里重新起一段。
            current = current > 0 &&
                AreAdjacentStationsOnRoute(previous.RouteName, previous.FromStation, previous.ToStation)
                ? current + 1
                : 1;
            longest = Math.Max(longest, current);
        }
        return longest;
    }

    /// <summary>两个站名是否在线路 <paramref name="routeName"/> 的站序里紧挨着。
    /// 线路名按与区段判定相同的归一化解析，解析不出来或站不在表里都算不相邻。</summary>
    private static bool AreAdjacentStationsOnRoute(
        string routeName,
        string firstStation,
        string secondStation)
    {
        IReadOnlyList<string> candidates = RouteStations.Value.ContainsKey(routeName.Trim())
            ? [routeName.Trim()]
            : CatalogRoutesFor(routeName);
        foreach (var candidate in candidates)
        {
            if (!RouteStations.Value.TryGetValue(candidate, out var stations)) continue;
            if (!TryRouteStation(stations, firstStation, out var first) ||
                !TryRouteStation(stations, secondStation, out var second)) continue;
            if (Math.Abs(first - second) == 1) return true;
        }
        return false;
    }

    /// <summary>行程行经的某一段与高海拔区段有交集（共用不止一个端点站）。</summary>
    private static bool IntersectsRouteSection(RouteSegment segment, RailwaySection section)
    {
        if (!RouteNameMatches(segment.RouteName, section.RouteName)) return false;
        var stations = FamilyChain(section.RouteName) ??
            RouteStations.Value.GetValueOrDefault(section.RouteName);
        if (stations is null) return false;
        if (!TryRouteStation(stations, segment.FromStation, out var from) ||
            !TryRouteStation(stations, segment.ToStation, out var to) ||
            !TryRouteStation(stations, section.FromStation, out var start) ||
            !TryRouteStation(stations, section.ToStation, out var end)) return false;
        var segmentLow = Math.Min(from, to);
        var segmentHigh = Math.Max(from, to);
        var sectionLow = Math.Min(start, end);
        var sectionHigh = Math.Max(start, end);
        return segmentLow < sectionHigh && sectionLow < segmentHigh;
    }

    private static bool SameRouteFamily(string first, string second) =>
        RouteNameFamilyIndex.Value.TryGetValue(first.Trim(), out var family) &&
        family.Contains(second.Trim(), StringComparer.Ordinal);

    private sealed record RepeatedTripKey(
        string TrainNumber,
        string RollingStockModel,
        string CompanyName,
        string FromStation,
        string ToStation,
        TimeSpan? DepartureTime,
        TimeSpan? ArrivalTime,
        int? ArrivalDayOffset,
        double MileageKm,
        string ViaRoutes,
        string SeatType,
        string SeatNumber,
        double Price);

    /// <summary>「恰若彼时」用的完整行程指纹。比 <see cref="RepeatedTripKey"/> 多记车号，
    /// 且只接收字段填写完整的对号入座行程。</summary>
    private sealed record ExactRepeatedTripKey(
        string TrainNumber,
        string FromStation,
        string ToStation,
        TimeSpan DepartureTime,
        TimeSpan ArrivalTime,
        int ArrivalDayOffset,
        string ViaRoutes,
        string CompanyName,
        string RollingStockIdentity,
        string SeatType,
        string SeatNumber,
        double Price);

    private sealed record RollingStockTarget(
        string Model,
        string? Number = null);

    private sealed record HistoricalLine(
        string Name,
        IReadOnlyList<(string Route, string From, string To)> Segments);

    private sealed record TrainLetterRule(
        IReadOnlyList<string>? Families = null,
        IReadOnlyList<string>? Models = null,
        IReadOnlyList<string>? OptionalModels = null,
        bool AnyEmu = false,
        bool AnyCoach = false,
        bool AnyEarlyEmu = false,
        IReadOnlyList<string>? ExcludedCoaches = null,
        int? YearFrom = null,
        int? YearTo = null);

    private sealed record EmuModelFamily(
        string Series,
        IReadOnlyList<string> Models);

    private sealed record RouteSegment(
        string RouteName,
        string FromStation,
        string ToStation,
        double MileageKm);

    private sealed record RouteSectionKey(
        string RouteName,
        string FirstStation,
        string SecondStation);

    /// <summary>一条用于判定的铁路区段：在线路 <paramref name="RouteName"/> 上，行经
    /// FromStation→ToStation 即视为经过。附表 1–4 的桥梁、隧道共用。
    /// <paramref name="SpansLines"/> 表示这条物理线在 2.6.1 的库里被拆成了同族的几条线
    /// （广深港高速线 → 广深/福田/香港），判定时要先把同族各线接成一条虚拟线。</summary>
    private sealed record RailwaySection(
        string Name,
        string RouteName,
        string FromStation,
        string ToStation,
        bool SpansLines = false);

    /// <summary>附表7 的多层站场：<paramref name="LowerRoutes"/> 与
    /// <paramref name="UpperRoutes"/> 是该层办理客运的线路（routes.db 的写法）。</summary>
    private sealed record MultiLevelStation(
        string Station,
        IReadOnlyList<string> LowerRoutes,
        IReadOnlyList<string> UpperRoutes);

    /// <summary>「八纵八横」的一条通道。<paramref name="Vertical"/> 为真即纵线，
    /// <paramref name="Sections"/> 是这条通道的全部已开通区间。</summary>
    private sealed record HighSpeedCorridor(
        string Name,
        bool Vertical,
        IReadOnlyList<RailwaySection> Sections);

    /// <summary>通道判定结果：<paramref name="FirstTripByName"/> 是每条已完成通道凑齐的行程，
    /// <paramref name="Completions"/> 按凑齐的先后排列，供触发判定取最早凑齐三条的那一趟。</summary>
    private sealed record CorridorCoverage(
        IReadOnlyDictionary<string, PublicTrip> FirstTripByName,
        IReadOnlyList<(PublicTrip Trip, bool Vertical)> Completions)
    {
        public int CompletedCount => Completions.Count;
    }

    private sealed record StationVisit(string Station, DateTime Time, PublicTrip Trip);

    /// <summary>一座别国首都车站。<paramref name="Aliases"/> 中任意一段出现在站名里即算到访，
    /// 同一 <paramref name="Key"/> 下的多个车站（阿斯塔纳的 1 号站与光明之路站）合并为一项。</summary>
    private sealed record ForeignCapitalStation(
        string Key,
        string Label,
        IReadOnlyList<string> Aliases);

    /// <summary>附表5 里的一座省会/自治区首府/直辖市/香港车站。<paramref name="Required"/> 为 false
    /// 即附表里带 * 的站，只满足「纵横九州」、不计入「功盖振声」；<paramref name="Aliases"/> 是
    /// 附注里写到的旧站名（改名前的叫法）。</summary>
    private sealed record CapitalStation(
        string City,
        string Station,
        bool Required,
        IReadOnlyList<string> Aliases);

    [GeneratedRegex(@"\s+")]
    private static partial Regex WhitespaceRegex();
}
