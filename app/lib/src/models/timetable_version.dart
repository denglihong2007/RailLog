/// 历史时刻表库的版本号（快照日期，形如 `2003.11.25`）与「行程日期 → 版本」的推导规则。
///
/// 数据源是一批按抓取日期命名的时刻表快照，快照之间间隔不均（实测最大 415 天，
/// 约 20% 的相邻快照间隔超过一个月），所以规则分两步：
///
/// 1. 行程日期**之后第一个**快照，且间隔不超过 [_forwardWindow] —— 用它；
/// 2. 否则取**绝对距离最近**的快照（并列时取较早的，保证结果确定）。
///
/// 第 2 步是回退：当行程落在两个快照之间且后面的那个离得太远时，最近的快照可能仍在
/// 行程之后，这是刻意如此——按需求「否则选最近的」执行。
library;

/// 「之后第一个快照」的容许间隔。超过它就认为那个快照离行程太远，转为按距离取最近。
const Duration _forwardWindow = Duration(days: 31);

/// 解析版本号为日期；格式不对返回 null。
DateTime? parseTimetableVersion(String version) {
  final match = RegExp(r'^(\d{4})\.(\d{2})\.(\d{2})$')
      .firstMatch(version.trim());
  if (match == null) return null;
  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final day = int.parse(match.group(3)!);
  final parsed = DateTime(year, month, day);
  // 排掉 2023.02.31 这类会被 DateTime 顺延的非法日期。
  if (parsed.year != year || parsed.month != month || parsed.day != day) {
    return null;
  }
  return parsed;
}

/// 把日期归一到「当天零点」，避免行程日期带的时间影响比较。
DateTime _dateOnly(DateTime value) =>
    DateTime(value.year, value.month, value.day);

/// 按上述规则挑出该行程日期对应的版本；没有可用版本时返回 null。
String? resolveTimetableVersion(DateTime date, List<String> versions) {
  final parsed = <(DateTime, String)>[];
  for (final version in versions) {
    final day = parseTimetableVersion(version);
    if (day != null) parsed.add((day, version));
  }
  if (parsed.isEmpty) return null;
  parsed.sort((first, second) => first.$1.compareTo(second.$1));

  final target = _dateOnly(date);

  for (final (day, version) in parsed) {
    if (!day.isBefore(target)) {
      // 第一个不早于行程日期的快照。
      if (day.difference(target) <= _forwardWindow) return version;
      break;
    }
  }

  // 回退：绝对距离最近，并列取较早的。
  var best = parsed.first;
  var bestDistance = (best.$1.difference(target).inDays).abs();
  for (final candidate in parsed.skip(1)) {
    final distance = (candidate.$1.difference(target).inDays).abs();
    if (distance < bestDistance) {
      best = candidate;
      bestDistance = distance;
    }
  }
  return best.$2;
}

/// 一个可供选择的时刻表数据版本。
///
/// 用户可能遇到「运行图在出发日期附近调整过」的情况：默认的版本规则未必选中用户
/// 想要的那一版，所以详情页把最接近出发日期的两个版本都列出来让用户自己切换。
class TimetableVersionOption {
  const TimetableVersionOption({
    required this.version,
    required this.date,
    this.recommended = false,
  });

  /// 版本号原始值，形如 `2003.11.25`；接口与缓存都用它。
  final String version;

  final DateTime date;

  /// 默认推荐给用户的那一版。日期上最该用的那一版查不到这趟车时，会改推荐另一版。
  final bool recommended;

  /// `2003-11-25`，比版本号里的点更贴近中文界面里的日期写法。
  String get dateLabel {
    final month = date.month < 10 ? '0${date.month}' : '${date.month}';
    final day = date.day < 10 ? '0${date.day}' : '${date.day}';
    return '${date.year}-$month-$day';
  }

  /// 版本号本身就是日期时只写一遍，避免出现「2025-01-05（2025.01.05）」。
  String get label {
    final compact = dateLabel.replaceAll('-', '.');
    return version == compact ? dateLabel : '$dateLabel（$version）';
  }
}

/// 出发日期前后的两个版本：当天生效的那一版，以及之后调整的第一版。
///
/// 运行图按日期生效，「出发日期当天生效」就是日期不晚于出发日期的最后一版，
/// 所以它排在前面并标为推荐；再补上出发日之后的第一个版本，方便用户对照调整后
/// 的时刻。某一侧没有版本时只返回存在的那一侧；日期解析失败的版本号跳过。
///
/// 这里只按日期定推荐。调用方若知道「这趟车在某版里查不查得到」，用
/// [withRecommendationForAvailable] 把推荐改到第一个查得到的版本上。
List<TimetableVersionOption> timetableVersionsAround(
  DateTime date,
  List<String> versions, {
  int limit = 2,
}) {
  final target = _dateOnly(date);
  final parsed = <(DateTime, String)>[];
  for (final version in versions) {
    final day = parseTimetableVersion(version);
    if (day != null) parsed.add((day, version));
  }
  if (parsed.isEmpty) return const [];
  parsed.sort((first, second) {
    final byDate = first.$1.compareTo(second.$1);
    return byDate != 0 ? byDate : first.$2.compareTo(second.$2);
  });
  final chosen = <(DateTime, String)>[];
  final before = parsed.lastIndexWhere((entry) => !entry.$1.isAfter(target));
  if (before >= 0) chosen.add(parsed[before]);
  final after = parsed.indexWhere((entry) => entry.$1.isAfter(target));
  if (after >= 0) chosen.add(parsed[after]);
  // 只剩一侧时 chosen 里只有一项，推荐那一项。
  final count = limit < 1 ? 1 : limit;
  return [
    for (var index = 0; index < chosen.length && index < count; index++)
      TimetableVersionOption(
        version: chosen[index].$2,
        date: chosen[index].$1,
        recommended: index == 0,
      ),
  ];
}

/// 按「有没有这趟车的时刻」重设推荐标记。
///
/// [options] 按日期顺序排列，[available] 按同样顺序记录各项是否可用（调用方
/// 一边探测一边追加，找到第一个可用项就停）。推荐给第一个可用项——日期上最该
/// 用的那版查不到时，推荐顺延到下一版；全不可用时保留 [options] 原有的推荐
/// （通常是日期上最该用的那版），保证下拉里始终有且只有一个「推荐」。
List<TimetableVersionOption> withRecommendationForAvailable(
  List<TimetableVersionOption> options,
  List<bool> available,
) {
  if (options.isEmpty) return options;
  var recommended = -1;
  for (var index = 0; index < options.length; index++) {
    if (index < available.length && available[index]) {
      recommended = index;
      break;
    }
  }
  if (recommended < 0) {
    recommended = options.indexWhere((option) => option.recommended);
  }
  if (recommended < 0) recommended = 0;
  return [
    for (var index = 0; index < options.length; index++)
      TimetableVersionOption(
        version: options[index].version,
        date: options[index].date,
        recommended: index == recommended,
      ),
  ];
}
