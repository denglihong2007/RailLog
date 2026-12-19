import 'package:raillog/src/models/railgo_models.dart';
import 'package:raillog/src/models/station_line_direction.dart';
import 'package:raillog/src/models/train_letter_category.dart';
import 'package:raillog/src/models/train_model_parser.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/models/via_route_segment.dart';

enum DiscoverQueryMode { stationToStation, station }

enum DiscoverNoveltyType { train, model, company, route }

/// 发现页的一次查询结果。
class DiscoverSearchResult {
  const DiscoverSearchResult({
    required this.mode,
    required this.trains,
    this.station,
    this.stationLineDirections = const [],
    this.exploredLineDirections = const {},
    this.lineDirectionTrips = const {},
  });

  final DiscoverQueryMode mode;
  final List<DiscoverTrainEntry> trains;
  final RailGoStationInfo? station;
  final List<StationLineDirection> stationLineDirections;
  final Set<String> exploredLineDirections;

  /// 每条「线路 + 方向」对应的解锁行程（按出发时间升序）。
  final Map<String, List<TripRecord>> lineDirectionTrips;
}

/// 一趟车与用户历史行程比对后的展示模型。
class DiscoverTrainEntry {
  const DiscoverTrainEntry({
    required this.trainNumber,
    required this.trainType,
    required this.car,
    required this.runner,
    required this.bureauName,
    required this.fromStation,
    required this.toStation,
    required this.departTime,
    required this.arriveTime,
    required this.dayDiff,
    required this.durationText,
    required this.pathSegments,
    required this.novelRouteNames,
    required this.trainNovel,
    required this.modelNovel,
    required this.companyNovel,
    required this.departureSortMinutes,
    this.routeSequenceNovel = false,
    this.modelCount = 0,
    this.companyCount = 0,
    this.routeCount = 0,
    this.routeUnavailable = false,
    this.stationName,
    this.stationArrive,
    this.stationDepart,
  });

  final String trainNumber;
  final String trainType;
  final String car;
  final String runner;
  final String bureauName;

  /// 站站查询为查询的到发站；车站查询为车次的始发/终到站。
  final String fromStation;
  final String toStation;

  /// 站站查询为查询区间的发/到时刻；车站查询为全程始发/终到时刻。
  final String departTime;
  final String arriveTime;
  final int dayDiff;
  final String durationText;

  /// 站站查询推断出的经由；车站查询为空。
  final List<ViaRouteSegment> pathSegments;
  final Set<String> novelRouteNames;

  /// 完整线路段序列在历史行程中没有出现过。
  final bool routeSequenceNovel;

  final bool trainNovel;
  final bool modelNovel;
  final bool companyNovel;
  final int departureSortMinutes;

  /// 历史行程里已有该车型 / 承运单位 / 整条线路序列的行程次数。
  final int modelCount;
  final int companyCount;
  final int routeCount;

  /// 三项已有次数的综合分：按乘积比较，越低越稀有，排序时靠前。
  int get existingCountScore =>
      (modelCount + 1) * (companyCount + 1) * (routeCount + 1);

  /// 站站查询没能匹配出线路：无法确认该路径已体验，不归入已体验车次。
  final bool routeUnavailable;

  /// 车站查询时所查车站及该站的到发时刻。
  final String? stationName;
  final String? stationArrive;
  final String? stationDepart;

  bool get routeNovel => routeSequenceNovel || novelRouteNames.isNotEmpty;
  bool get hasRouteInfo => pathSegments.isNotEmpty;

  Set<DiscoverNoveltyType> get noveltyTypes => {
    if (trainNovel) DiscoverNoveltyType.train,
    if (modelNovel) DiscoverNoveltyType.model,
    if (companyNovel) DiscoverNoveltyType.company,
    if (routeNovel) DiscoverNoveltyType.route,
  };

  bool matchesNoveltyTypes(Set<DiscoverNoveltyType> selected) =>
      selected.isEmpty ||
      selected.every((type) => noveltyTypes.contains(type));

  int get noveltyScore =>
      (trainNovel ? 1 : 0) +
      (modelNovel ? 1 : 0) +
      (companyNovel ? 1 : 0) +
      (routeSequenceNovel ? 1 : 0) +
      novelRouteNames.length;

  bool get isNovel =>
      trainNovel ||
      modelNovel ||
      companyNovel ||
      routeNovel ||
      routeUnavailable;
}

/// 用户历史行程里已经体验过的维度。
class DiscoverHistoryProfile {
  const DiscoverHistoryProfile({
    required this.modelKeys,
    required this.companyLocationKeys,
    required this.routeNames,
    required this.exploredLineDirections,
    required this.trainLetterCategories,
    this.modelCounts = const {},
    this.companyCounts = const {},
    this.routeSequenceCounts = const {},
    this.lineDirectionTrips = const {},
  });

  final Set<String> modelKeys;
  final Set<String> companyLocationKeys;
  final Set<String> routeNames;
  final Set<String> exploredLineDirections;
  final Set<String> trainLetterCategories;

  final Map<String, int> modelCounts;
  final Map<String, int> companyCounts;

  /// 历史行程中出现过的连续线路名称序列及出现次数。
  final Map<String, int> routeSequenceCounts;
  final Map<String, List<TripRecord>> lineDirectionTrips;

  bool hasRouteSequence(Iterable<String> routeNames) {
    final key = _routeSequenceKey(routeNames);
    return key.isNotEmpty && routeSequenceCounts.containsKey(key);
  }

  int routeSequenceCount(Iterable<String> routeNames) {
    final key = _routeSequenceKey(routeNames);
    return key.isEmpty ? 0 : routeSequenceCounts[key] ?? 0;
  }

  bool hasModel(String? value) {
    final key = normalizeDiscoverTrainModel(value);
    return key.isNotEmpty && modelKeys.contains(key);
  }

  int modelCount(String? value) {
    final key = normalizeDiscoverTrainModel(value);
    return key.isEmpty ? 0 : modelCounts[key] ?? 0;
  }

  bool hasCompany(String? runner) {
    final key = discoverCompanyLocationKey(runner);
    return key.isNotEmpty && companyLocationKeys.contains(key);
  }

  int companyCount(String? runner) {
    final key = discoverCompanyLocationKey(runner);
    return key.isEmpty ? 0 : companyCounts[key] ?? 0;
  }

  bool hasRoute(String? routeName) {
    final name = routeName?.trim() ?? '';
    return name.isNotEmpty && routeNames.contains(name);
  }

  bool hasTrainLetterCategory(String? trainNumber, DateTime departure) {
    final category = trainLetterCategory(trainNumber, departure);
    return category != null && trainLetterCategories.contains(category);
  }

  /// 车次字头属于常见类别、但历史行程里还没坐过该类别。
  bool isTrainNovel(String? trainNumber, DateTime departure) {
    final category = trainLetterCategory(trainNumber, departure);
    return category != null && !trainLetterCategories.contains(category);
  }

  factory DiscoverHistoryProfile.fromTrips(
    Iterable<TripRecord> trips, {
    Set<String> exploredLineDirections = const {},
    Map<String, List<TripRecord>> lineDirectionTrips = const {},
  }) {
    final models = <String>{};
    final companies = <String>{};
    final routes = <String>{};
    final modelCounts = <String, int>{};
    final companyCounts = <String, int>{};
    final routeSequenceCounts = <String, int>{};
    final categories = <String>{};
    for (final trip in trips) {
      if (!trip.isRailTrip) continue;
      final tripModels = <String>{};
      final parsed = TrainModelParser.parse(trip.rollingStock);
      if (parsed.isEmpty) {
        final key = normalizeDiscoverTrainModel(trip.rollingStock);
        if (key.isNotEmpty) tripModels.add(key);
      } else {
        for (final item in parsed) {
          final key = normalizeDiscoverTrainModel(item.statisticsCode);
          if (key.isNotEmpty) tripModels.add(key);
        }
      }
      for (final key in tripModels) {
        models.add(key);
        _incrementCount(modelCounts, key);
      }
      final companyKey = discoverCompanyLocationKey(trip.companyName);
      if (companyKey.isNotEmpty) {
        companies.add(companyKey);
        _incrementCount(companyCounts, companyKey);
      }
      final category = trainLetterCategory(
        trip.trainNumber,
        trip.departureTime,
      );
      if (category != null) categories.add(category);
      final sequence = <String>[];
      for (final segment in trip.viaRouteSegments) {
        final name = segment.routeName.trim();
        if (name.isEmpty) continue;
        routes.add(name);
        sequence.add(name);
      }
      final tripSequences = <String>{};
      for (var start = 0; start < sequence.length; start++) {
        for (var end = start; end < sequence.length; end++) {
          tripSequences.add(_routeSequenceKey(sequence.sublist(start, end + 1)));
        }
      }
      for (final key in tripSequences) {
        _incrementCount(routeSequenceCounts, key);
      }
    }
    return DiscoverHistoryProfile(
      modelKeys: models,
      companyLocationKeys: companies,
      routeNames: routes,
      exploredLineDirections: {...exploredLineDirections},
      trainLetterCategories: categories,
      modelCounts: modelCounts,
      companyCounts: companyCounts,
      routeSequenceCounts: routeSequenceCounts,
      lineDirectionTrips: lineDirectionTrips,
    );
  }
}

void _incrementCount(Map<String, int> counts, String key) {
  counts[key] = (counts[key] ?? 0) + 1;
}

String _routeSequenceKey(Iterable<String> routeNames) => [
  for (final name in routeNames)
    if (name.trim().isNotEmpty) name.trim(),
].join('\u0001');

/// 车型比对口径：去掉括号里的供电/编组说明、汉字与空白，统一大写，
/// CR200J1 / CR200J3 归一到 CR200J；没有 -B/-C/-D 后缀的 CR200J 归到 CR200J-A。
String normalizeDiscoverTrainModel(String? value) {
  var normalized = value?.trim() ?? '';
  if (normalized.isEmpty) return '';
  normalized = normalized.replaceAll(RegExp(r'[（(].*?[)）]'), '');
  normalized = normalized.replaceAll(RegExp(r'[一-鿿]'), '');
  normalized = normalized.replaceAll(RegExp(r'\s+'), '');
  normalized = normalized.toUpperCase();
  final series = _normalizeCR200JSeries(normalized);
  return series == 'CR200J' ? 'CR200J-A' : series;
}

String _normalizeCR200JSeries(String value) => value.replaceAll(
  RegExp(r'CR200J[13](?!\d)', caseSensitive: false),
  'CR200J',
);

/// 客运段比对口径：只保留担当地点，抹平「上局上海段」「上海客运段」
/// 「中国铁路上海局集团有限公司上海客运段」这类写法差异。
String discoverCompanyLocationKey(String? value) {
  var normalized = value?.trim() ?? '';
  if (normalized.isEmpty || normalized == '暂无') return '';
  normalized = normalized
      .replaceAll(RegExp(r'[（(].*?[)）]'), '')
      .replaceAll(RegExp(r'\s+'), '');
  normalized = normalized
      .replaceAll('中国铁路', '')
      .replaceAll('集团有限公司', '')
      .replaceAll('集团公司', '')
      .replaceAll('有限公司', '');
  normalized = _stripCompanySuffixes(normalized);
  if (normalized.isEmpty) return '';

  final bureauCut = normalized.lastIndexOf('局');
  final companyCut = normalized.lastIndexOf('公司');
  final cut = bureauCut > companyCut ? bureauCut : companyCut;
  if (cut >= 0) {
    final tail = normalized.substring(cut + 1);
    return tail;
  }
  for (final prefix in const [
    '广铁',
    '广深',
    '广梅汕',
    '合九',
    '金温',
    '集通',
    '青藏',
    '广西沿海铁路',
    '老中铁路',
  ]) {
    if (normalized.startsWith(prefix)) {
      final tail = normalized.substring(prefix.length);
      if (tail.isNotEmpty) return tail;
    }
  }
  return normalized;
}

String _stripCompanySuffixes(String value) {
  var result = value;
  var changed = true;
  while (changed && result.isNotEmpty) {
    changed = false;
    for (final suffix in const ['客运段', '车务段', '车辆段', '段', '公司', '集团']) {
      if (result.endsWith(suffix)) {
        result = result.substring(0, result.length - suffix.length);
        changed = true;
        break;
      }
    }
  }
  return result;
}
