import 'package:raillog/src/models/timetable_version.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/models/trip_schedule_times.dart';
import 'package:raillog/src/services/map_settings.dart';
import 'package:raillog/src/services/train_service.dart';

/// 一次时刻表读取的结果：拿到的时刻、实际使用的版本，以及读不到时的原因。
///
/// 详情页既要把时刻叠到简图上，也要在查不到时告诉用户「换个版本试试」，
/// 所以把原因一并带出来，而不是静默失败。
class TripScheduleTimesResult {
  const TripScheduleTimesResult({this.times, this.version, this.message});

  final TripScheduleTimes? times;

  /// 实际读取用的版本号；没取到版本时为空。
  final String? version;

  /// 没有匹配到时刻时的原因，用于提示用户。
  final String? message;

  bool get hasTimes => times != null;
}

/// 为行程详情读取历史时刻表，并校验它与用户录入的发/到时刻是否一致。
///
/// 读不到版本、查不到同号车次、时刻对不上都返回 null —— 简图本来就不依赖它，
/// 拿不到时刻时静默不显示即可。
class TripScheduleTimeService {
  /// 简图与地图来回切换会重建整个视图，查一次就缓存住，避免重复打两次接口。
  /// 只缓存成功的匹配：网络失败时下次进入还能再试。
  static final Map<String, TripScheduleTimes> _cache = {};

  /// 读取失败的结论也缓存一小会儿：切版本时会主动清空，平时不必反复打接口。
  static final Map<String, TripScheduleTimesResult> _failures = {};

  static List<String>? _versionsCache;

  /// 出发日期附近的候选版本，取不到时返回空列表。
  ///
  /// 「推荐」不只看日期：按日期最该用的那一版可能恰好查不到这趟车（或到发时刻
  /// 与录入对不上），另一版反而有。这时推荐有的那一版，用户一进详情页就不会先
  /// 看到「查不到」再去手动切换。两版都查不到时仍推荐日期上最该用的那一版。
  static Future<List<TimetableVersionOption>> suggestedVersions(
    TripRecord trip,
  ) async {
    final versions = await _versions();
    if (versions.isEmpty) return const [];
    final options = timetableVersionsAround(trip.departureTime, versions);
    if (options.length < 2) return options;
    final available = <bool>[];
    for (final option in options) {
      final result = await _loadForVersion(trip, option.version);
      available.add(result.hasTimes);
      // 找到第一个有数据的版本就够定推荐了；后面的等用户真的切过去再查。
      if (result.hasTimes) break;
    }
    return withRecommendationForAvailable(options, available);
  }

  /// 没有用户手选版本时的默认版本。
  ///
  /// 设置里打开「自动推荐」时取候选里第一个查得到这趟车的版本（日期顺序优先）；
  /// 关掉时退回原来的 [resolveTimetableVersion] 规则，老用户的既有表现不变。
  static Future<String?> defaultVersion(TripRecord trip) async {
    final versions = await _versions();
    if (versions.isEmpty) return null;
    if (MapSettings.instance.autoRecommendTimetableVersion) {
      final options = await suggestedVersions(trip);
      for (final option in options) {
        if (option.recommended) return option.version;
      }
    }
    return resolveTimetableVersion(trip.departureTime, versions);
  }

  /// 读一次时刻表；[version] 为空时按默认规则选版本。
  ///
  /// 缓存按版本隔离：同一趟车换版本后会重新查，不会把两个版本的时刻混在一起。
  static Future<TripScheduleTimes?> load(
    TripRecord trip, {
    String? version,
  }) async {
    final result = await loadWithStatus(trip, version: version);
    return result.times;
  }

  static Future<TripScheduleTimesResult> loadWithStatus(
    TripRecord trip, {
    String? version,
  }) async {
    final versions = await _versions();
    if (versions.isEmpty) {
      return const TripScheduleTimesResult(message: '没有取到可用的时刻表数据版本');
    }
    var resolvedVersion = version;
    if (resolvedVersion == null) {
      if (MapSettings.instance.autoRecommendTimetableVersion) {
        // 按日期顺序取第一个「真有时刻」的版本，不能直接拿日期上最接近的：
        // 那一版可能查不到这趟车，而另一版查得到。
        for (final option in await suggestedVersions(trip)) {
          if (option.recommended) {
            resolvedVersion = option.version;
            break;
          }
        }
      }
      // 自动推荐取不到（版本号都不是日期）时退回原来的规则。
      resolvedVersion ??= resolveTimetableVersion(trip.departureTime, versions);
    }
    if (resolvedVersion == null) {
      return const TripScheduleTimesResult(message: '没有与出发日期匹配的时刻表版本');
    }
    return _loadForVersion(trip, resolvedVersion);
  }

  /// 读某一版并写进缓存。候选版本的可用性探测与正式读取共用它，避免重复打接口。
  static Future<TripScheduleTimesResult> _loadForVersion(
    TripRecord trip,
    String version,
  ) async {
    final key = _cacheKey(trip, version);
    final cached = _cache[key];
    if (cached != null) {
      return TripScheduleTimesResult(times: cached, version: version);
    }
    final cachedFailure = _failures[key];
    if (cachedFailure != null) return cachedFailure;

    final result = await _fetch(trip, version);
    if (result.hasTimes) {
      _cache[key] = result.times!;
    } else {
      _failures[key] = result;
    }
    return result;
  }

  static Future<TripScheduleTimesResult> _fetch(
    TripRecord trip,
    String version,
  ) async {
    try {
      // 只认同号车次：检索是前缀匹配，退而取其次会把别的车的时刻叠到这条行程上。
      final lookup = await TrainService.lookupHistoricalSchedule(
        trainNumber: trip.trainNumber,
        boardingDate: trip.departureTime,
        version: version,
        fallbackToFirst: false,
      );
      if (lookup == null) {
        return TripScheduleTimesResult(
          version: version,
          message: '版本 $version 里查不到车次 ${trip.trainNumber}',
        );
      }

      final indexes = findJourneyStopIndexes(
        lookup.stops,
        trip.fromStation,
        trip.toStation,
      );
      if (indexes == null) {
        return TripScheduleTimesResult(
          version: version,
          message: '版本 $version 的车次不含${trip.fromStation}→${trip.toStation}区间',
        );
      }
      final (boardingIndex, alightingIndex) = indexes;

      final resolved = TrainService.resolveScheduleDateTimes(
        lookup.stops,
        trip.departureTime,
        boardingIndex,
      );
      final times = TripScheduleTimes.match(
        resolvedStops: resolved,
        boardingIndex: boardingIndex,
        alightingIndex: alightingIndex,
        departureTime: trip.departureTime,
        arrivalTime: trip.arrivalTime,
      );
      if (times == null) {
        return TripScheduleTimesResult(
          version: version,
          message: '版本 $version 的到发时刻与本条行程录入的时间不一致',
        );
      }
      return TripScheduleTimesResult(times: times, version: version);
    } catch (_) {
      return TripScheduleTimesResult(
        version: version,
        message: '读取版本 $version 的时刻表失败',
      );
    }
  }

  /// 切换版本后清空缓存，避免新旧版本的数据混用。
  static void clearCache() {
    _cache.clear();
    _failures.clear();
  }

  static Future<List<String>> _versions() async {
    final cached = _versionsCache;
    if (cached != null) return cached;
    final fetched = await TrainService.fetchTimetableVersions();
    // 接口偶尔会重复下发同一个版本，去重后下拉里不会出现两条一样的。
    final versions = <String>[];
    for (final version in fetched) {
      if (version.trim().isEmpty || versions.contains(version)) continue;
      versions.add(version);
    }
    if (versions.isNotEmpty) _versionsCache = versions;
    return versions;
  }

  static String _cacheKey(TripRecord trip, String version) => [
    version,
    trip.trainNumber,
    trip.departureTime.toIso8601String(),
    trip.arrivalTime?.toIso8601String() ?? '',
    trip.fromStation,
    trip.toStation,
  ].join('\u0000');
}
