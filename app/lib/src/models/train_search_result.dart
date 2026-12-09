class TrainSearchResult {
  const TrainSearchResult({
    required this.trainNumber,
    required this.departureStation,
    required this.arrivalStation,
    required this.trainNo,
    this.trainCodes,
    this.lookupDate,
    this.departTime,
    this.arriveTime,
    this.arriveDayDiff,
    this.originStation,
    this.terminalStation,
  });

  final String trainNumber;
  final String departureStation;
  final String arrivalStation;
  final String trainNo;

  /// 库里的规范号对（如 `D111/D114`），单号车次为空。
  ///
  /// 检索结果按命中的单个号展示，同一个单号可能挂在两个号对下；按 [trainNumber]
  /// 去查站序会被服务端按固定优先级挑一个号对，未必是这一行对应的那趟车。
  /// 有它就用它。
  final String? trainCodes;

  final DateTime? lookupDate;

  /// 站站查询在起点站的计划出发时刻（`HH:mm`）；车次检索结果没有这一项。
  final String? departTime;

  /// 站站查询在终点站的计划到达时刻（`HH:mm`）；车次检索结果没有这一项。
  final String? arriveTime;

  /// 到达日相对出发日的自然日偏移（`0` 为当日）；车次检索结果没有这一项。
  final int? arriveDayDiff;

  /// 车次自身的始发站；车次检索结果没有这一项。
  final String? originStation;

  /// 车次自身的终到站；车次检索结果没有这一项。
  final String? terminalStation;

  /// 是否带着站站查询的到发时刻。
  bool get hasScheduleTimes =>
      (departTime?.isNotEmpty ?? false) || (arriveTime?.isNotEmpty ?? false);

  /// 查站序时用的车次标识。
  String get lookupTrainNumber {
    final codes = trainCodes?.trim() ?? '';
    return codes.isEmpty ? trainNo : codes;
  }

  String get summary => '$departureStation → $arrivalStation $trainNo';

  /// 列表上的一行摘要。
  ///
  /// 站站查询带着到发时刻时写成 `06:20 → 10:54`；跨天到达在到点前标出第几日
  /// （`19:48 → 第3日 11:46`），免得次日到达被当成同一天。查询的出发/终到站
  /// 用户刚选过，副标题里不再重复，窄屏上也不会把到点挤成省略号。
  /// 车次检索没有时刻，退回 [summary]。
  String get scheduleSummary {
    final depart = departTime ?? '';
    final arrive = arriveTime ?? '';
    if (depart.isEmpty && arrive.isEmpty) return summary;

    final dayDiff = arriveDayDiff ?? 0;
    final parts = <String>[
      if (depart.isNotEmpty) depart,
      if (arrive.isNotEmpty) dayDiff > 0 ? '第${dayDiff + 1}日 $arrive' : arrive,
    ];
    return parts.join(' → ');
  }

  /// 车次的始发 → 终到。
  ///
  /// 站站查询里它通常与查询区间不同（过路车），用来提示这趟车从哪开到哪；
  /// 缺始发/终到信息时退回查询区间的两站。
  String get routeSummary {
    final origin = originStation?.trim() ?? '';
    final terminal = terminalStation?.trim() ?? '';
    return '${origin.isEmpty ? departureStation : origin} → '
        '${terminal.isEmpty ? arrivalStation : terminal}';
  }

  /// 换一个展示号，其余（含查站序用的标识）不变。
  ///
  /// 号对车次拆成单个号展示时用：查站序仍按单个号走服务端解析，[trainCodes]
  /// 保留规范号对，导入/重建路径据此认车不会被拆行影响。
  TrainSearchResult withTrainNumber(String value) => TrainSearchResult(
    trainNumber: value,
    departureStation: departureStation,
    arrivalStation: arrivalStation,
    trainNo: value,
    trainCodes: trainCodes,
    lookupDate: lookupDate,
    departTime: departTime,
    arriveTime: arriveTime,
    arriveDayDiff: arriveDayDiff,
    originStation: originStation,
    terminalStation: terminalStation,
  );

  factory TrainSearchResult.fromJson(
    Map<String, dynamic> json, {
    DateTime? lookupDate,
  }) {
    return TrainSearchResult(
      trainNumber: json['station_train_code'] ?? '',
      departureStation: json['from_station'] ?? '',
      arrivalStation: json['to_station'] ?? '',
      trainNo: json['train_no'] ?? '',
      trainCodes: json['train_codes'] as String?,
      lookupDate: lookupDate,
      departTime: _nonEmptyText(json['depart_time']),
      arriveTime: _nonEmptyText(json['arrive_time']),
      arriveDayDiff: int.tryParse(json['arrive_day_diff']?.toString() ?? ''),
      originStation: _nonEmptyText(json['origin_station']),
      terminalStation: _nonEmptyText(json['terminal_station']),
    );
  }
}

/// 接口用空字符串表示「没有这一项」，解析成 null。
String? _nonEmptyText(Object? value) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? null : text;
}
