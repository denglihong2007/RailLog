import 'dart:math' as math;

import 'package:raillog/src/models/discover_search_models.dart';
import 'package:raillog/src/models/railgo_models.dart';
import 'package:raillog/src/models/route_resolution.dart';
import 'package:raillog/src/models/station_line_direction.dart';
import 'package:raillog/src/models/station_pair_distance.dart';
import 'package:raillog/src/models/train_schedule_stop.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/models/via_route_segment.dart';
import 'package:raillog/src/services/db_helper.dart';
import 'package:raillog/src/services/railgo_service.dart';
import 'package:raillog/src/services/route_service.dart';
import 'package:raillog/src/services/train_service.dart';

class DiscoverService {
  DiscoverService._();

  static const int _trainInfoConcurrency = 3;

  /// 车站查询每次只补全这么多趟车的详情，其余等用户点「继续加载」。
  static const int _stationPageSize = 15;

  /// 经由推断缓存：同一对起终点、同一总里程只算一次。
  static final Map<String, RouteResolution> _routeCache = {};

  static String routeCacheKey({
    required String fromTelecode,
    required String toTelecode,
    double? totalMileage,
  }) {
    final mileageKey = totalMileage == null
        ? 'na'
        : totalMileage.toStringAsFixed(1);
    return '${fromTelecode.trim().toUpperCase()}-'
        '${toTelecode.trim().toUpperCase()}-$mileageKey';
  }

  static void clearCachesForTesting() {
    _routeCache.clear();
  }

  static Future<DiscoverSearchResult> searchStationToStation({
    required String fromStation,
    required String toStation,
    required DateTime date,
  }) async {
    final fromName = fromStation.trim();
    final toName = toStation.trim();
    final codes = await TrainService.initializeStationCodes();
    final fromCode = codes[fromName];
    final toCode = codes[toName];
    if (fromCode == null || fromCode.isEmpty) {
      throw RailGoException('未找到$fromName的车站代码');
    }
    if (toCode == null || toCode.isEmpty) {
      throw RailGoException('未找到$toName的车站代码');
    }

    final trains = await RailGoService.searchStationToStation(
      fromTelecode: fromCode,
      toTelecode: toCode,
      date: date,
    );
    final history = await _loadHistoryProfile();
    if (trains.isEmpty) {
      return const DiscoverSearchResult(
        mode: DiscoverQueryMode.stationToStation,
        trains: [],
      );
    }

    final plans = <String, List<StationPairDistance>>{};
    final trainRouteKeys = <int, String>{};
    for (var index = 0; index < trains.length; index++) {
      final train = trains[index];
      final stops = [for (final stop in train.timetable) stop.toScheduleStop()];
      final trainFromCode = _effectiveStationTelecode(
        train.fromStationTelecode,
        fromCode,
      );
      final trainToCode = _effectiveStationTelecode(
        train.toStationTelecode,
        toCode,
      );
      final fromIndex = _resolveStopIndex(
        train.timetable,
        train.fromPos,
        trainFromCode,
      );
      final toIndex = _resolveStopIndex(
        train.timetable,
        train.toPos,
        trainToCode,
      );
      if (fromIndex == null ||
          toIndex == null ||
          fromIndex >= toIndex ||
          stops.isEmpty) {
        continue;
      }
      final sections = historicalSectionDistances(stops, fromIndex, toIndex);
      final mileage = _totalMileage(stops, fromIndex, toIndex);
      final key = routeCacheKey(
        fromTelecode: trainFromCode,
        toTelecode: trainToCode,
        totalMileage: mileage,
      );
      trainRouteKeys[index] = key;
      if (!_routeCache.containsKey(key) && !plans.containsKey(key)) {
        final hasMileage = sections.any(
          (section) => section.distanceKm != null,
        );
        if (hasMileage) {
          plans[key] = sections;
        } else {
          _routeCache[key] = const RouteResolution(
            segments: [],
            usedShortestPath: false,
            unresolvedSections: [],
          );
        }
      }
    }

    if (plans.isNotEmpty) {
      final keys = plans.keys.toList(growable: false);
      final resolutions = await RouteService.resolveJourneys([
        for (final key in keys) plans[key]!,
      ]);
      for (var index = 0; index < keys.length; index++) {
        _routeCache[keys[index]] = resolutions[index];
      }
    }

    final entries = <DiscoverTrainEntry>[];
    for (var index = 0; index < trains.length; index++) {
      final train = trains[index];
      final trainFromCode = _effectiveStationTelecode(
        train.fromStationTelecode,
        fromCode,
      );
      final trainToCode = _effectiveStationTelecode(
        train.toStationTelecode,
        toCode,
      );
      final fromIndex = _resolveStopIndex(
        train.timetable,
        train.fromPos,
        trainFromCode,
      );
      final toIndex = _resolveStopIndex(
        train.timetable,
        train.toPos,
        trainToCode,
      );
      final fromStop = fromIndex == null ? null : train.timetable[fromIndex];
      final toStop = toIndex == null ? null : train.timetable[toIndex];
      final fromDisplay =
          fromStop?.station ??
          (train.fromPos >= 0 && train.fromPos < train.timetable.length
              ? train.timetable[train.fromPos].station
              : fromName);
      final toDisplay =
          toStop?.station ??
          (train.toPos >= 0 && train.toPos < train.timetable.length
              ? train.timetable[train.toPos].station
              : toName);
      final routeKey = trainRouteKeys[index];
      final resolution = routeKey == null ? null : _routeCache[routeKey];
      final segments = resolution?.segments ?? const <ViaRouteSegment>[];
      final novelNames = {
        for (final segment in segments)
          if (!history.hasRoute(segment.routeName)) segment.routeName.trim(),
      }..remove('');
      final depart = train.fromDepart.isNotEmpty
          ? train.fromDepart
          : fromStop?.depart ?? '';
      final arrive = train.toArrive.isNotEmpty
          ? train.toArrive
          : toStop?.arrive ?? '';

      entries.add(
        DiscoverTrainEntry(
          trainNumber: train.number,
          trainType: train.type,
          car: cleanRailGoCarDisplay(train.car),
          runner: train.runner,
          bureauName: train.bureauName,
          fromStation: fromDisplay,
          toStation: toDisplay,
          departTime: depart,
          arriveTime: arrive,
          dayDiff: train.dayDiff,
          durationText: train.passTime.isNotEmpty
              ? train.passTime
              : _formatDurationBetween(fromStop, toStop),
          pathSegments: segments,
          novelRouteNames: novelNames,
          routeUnavailable: segments.isEmpty,
          trainNovel: _isTrainNovel(history, train.number, date),
          modelNovel: _isModelNovel(history, train.car),
          companyNovel: _isCompanyNovel(history, train.runner),
          departureSortMinutes: _parseClock(depart) ?? 0,
        ),
      );
    }

    return DiscoverSearchResult(
      mode: DiscoverQueryMode.stationToStation,
      trains: entries,
    );
  }

  static Future<DiscoverStationSearchSession> startStationSearch({
    required String stationName,
    required DateTime date,
  }) async {
    final name = stationName.trim();
    final codes = await TrainService.initializeStationCodes();
    final telecode = codes[name];
    if (telecode == null || telecode.isEmpty) {
      throw RailGoException('未找到$name的车站代码');
    }

    final query = await RailGoService.queryStation(telecode);
    var lineStationName = name;
    var directions = await RouteService.getStationLineDirections(lineStationName);
    if (directions.isEmpty &&
        query.station.name.isNotEmpty &&
        query.station.name != name) {
      lineStationName = query.station.name;
      directions = await RouteService.getStationLineDirections(
        lineStationName,
      );
    }
    final history = await _loadHistoryProfile(stationName: lineStationName);

    return DiscoverStationSearchSession._(
      query,
      history,
      date,
      telecode,
      query.station.name.isNotEmpty ? query.station.name : name,
      directions,
    );
  }

  static DiscoverTrainEntry _buildStationEntry({
    required RailGoStationTrain train,
    required RailGoTrainInfo info,
    required DiscoverHistoryProfile history,
    required String telecode,
    required String stationDisplayName,
    required DateTime departureDate,
  }) {
    final timetable = info.timetable;
    final stopIndex = _findQueriedStopIndex(
      timetable,
      train.indexStopThere,
      telecode,
      stationDisplayName,
    );
    final stop = stopIndex == null ? null : timetable[stopIndex];
    final originStation = train.fromStation.isNotEmpty
        ? train.fromStation
        : (timetable.isNotEmpty ? timetable.first.station : '');
    final terminalStation = train.toStation.isNotEmpty
        ? train.toStation
        : (timetable.isNotEmpty ? timetable.last.station : '');
    final firstStop = timetable.isNotEmpty ? timetable.first : null;
    final lastStop = timetable.isNotEmpty ? timetable.last : null;
    final depart = firstStop == null
        ? ''
        : firstStop.depart.isNotEmpty
        ? firstStop.depart
        : firstStop.arrive;
    final arrive = lastStop == null
        ? ''
        : lastStop.arrive.isNotEmpty
        ? lastStop.arrive
        : lastStop.depart;
    final dayDiff = firstStop == null || lastStop == null
        ? 0
        : math.max(0, lastStop.day - firstStop.day);
    final stationDepart = train.depart.isNotEmpty
        ? train.depart
        : stop?.depart ?? train.arrive;
    final stationArrive = train.arrive.isNotEmpty
        ? train.arrive
        : stop?.arrive ?? train.depart;

    return DiscoverTrainEntry(
      trainNumber: train.number.isNotEmpty ? train.number : info.number,
      trainType: train.type.isNotEmpty ? train.type : info.type,
      car: cleanRailGoCarDisplay(info.car),
      runner: info.runner,
      bureauName: info.bureauName,
      fromStation: originStation,
      toStation: terminalStation,
      departTime: depart,
      arriveTime: arrive,
      dayDiff: dayDiff,
      durationText: _fullTrainDuration(timetable),
      pathSegments: const [],
      novelRouteNames: const {},
      trainNovel: _isTrainNovel(
        history,
        train.number.isNotEmpty ? train.number : info.number,
        departureDate,
      ),
      modelNovel: _isModelNovel(history, info.car),
      companyNovel: _isCompanyNovel(history, info.runner),
      departureSortMinutes:
          _parseClock(stationDepart) ?? _parseClock(stationArrive) ?? 0,
      stationName: stationDisplayName,
      stationArrive: stationArrive,
      stationDepart: stationDepart,
    );
  }

  static bool _isTrainNovel(
    DiscoverHistoryProfile history,
    String? trainNumber,
    DateTime departure,
  ) {
    return history.isTrainNovel(trainNumber, departure);
  }

  static bool _isModelNovel(DiscoverHistoryProfile history, String? car) {
    return normalizeDiscoverTrainModel(car).isNotEmpty &&
        !history.hasModel(car);
  }

  static bool _isCompanyNovel(DiscoverHistoryProfile history, String? runner) {
    return discoverCompanyLocationKey(runner).isNotEmpty &&
        !history.hasCompany(runner);
  }

  static Future<DiscoverHistoryProfile> _loadHistoryProfile({
    String? stationName,
  }) async {
    final trips = await DbHelper.instance.getAllTrips();
    final segments = <ViaRouteSegment>[];
    final segmentTrips = <TripRecord>[];
    for (final trip in trips) {
      if (!trip.isRailTrip) continue;
      for (final segment in trip.viaRouteSegments) {
        segments.add(segment);
        segmentTrips.add(trip);
      }
    }
    final station = stationName?.trim() ?? '';
    final stationKeys = station.isNotEmpty
        ? await RouteService.findStationLineDirectionKeys(station, segments)
        : null;
    final keys = stationKeys == null
        ? await RouteService.findLineDirectionKeys(segments)
        : null;
    final tripsByDirection = <String, List<TripRecord>>{};
    final seen = <String>{};
    for (var index = 0; index < segments.length; index++) {
      final List<String> keysForSegment;
      if (stationKeys != null) {
        keysForSegment = stationKeys[index];
      } else {
        final key = keys![index];
        keysForSegment = key == null ? const [] : [key];
      }
      if (keysForSegment.isEmpty) continue;
      final trip = segmentTrips[index];
      for (final key in keysForSegment) {
        if (!seen.add('$key|${trip.id}')) continue;
        tripsByDirection.putIfAbsent(key, () => []).add(trip);
      }
    }
    for (final list in tripsByDirection.values) {
      list.sort((first, second) {
        final time = first.departureTime.compareTo(second.departureTime);
        return time != 0 ? time : first.id.compareTo(second.id);
      });
    }
    return DiscoverHistoryProfile.fromTrips(
      trips,
      exploredLineDirections: tripsByDirection.keys.toSet(),
      lineDirectionTrips: tripsByDirection,
    );
  }

  static Future<Map<String, RailGoTrainInfo>> _loadTrainInfos(
    List<String> numbers, {
    void Function(int completed, int total)? onProgress,
  }) async {
    final unique = <String>[];
    final seen = <String>{};
    for (final number in numbers) {
      final key = number.trim().toUpperCase();
      if (key.isEmpty || !seen.add(key)) continue;
      unique.add(key);
    }
    final result = <String, RailGoTrainInfo>{};
    if (unique.isEmpty) return result;

    var nextIndex = 0;
    var completed = 0;
    final workerCount = math.min(_trainInfoConcurrency, unique.length);
    Future<void> worker() async {
      while (true) {
        if (nextIndex >= unique.length) return;
        final number = unique[nextIndex++];
        try {
          result[number] = await RailGoService.queryTrain(number);
        } catch (_) {
          // 单个车次查不到时跳过该车次，其余结果照常展示。
        }
        completed++;
        onProgress?.call(completed, unique.length);
      }
    }

    await Future.wait([
      for (var index = 0; index < workerCount; index++) worker(),
    ]);
    return result;
  }

  static String _effectiveStationTelecode(String trainCode, String fallback) {
    final normalized = trainCode.trim().toUpperCase();
    return normalized.isEmpty ? fallback : normalized;
  }

  static int? _resolveStopIndex(
    List<RailGoTimetableStop> timetable,
    int position,
    String telecode,
  ) {
    final normalizedCode = telecode.trim().toUpperCase();
    if (position >= 0 && position < timetable.length) {
      if (normalizedCode.isEmpty ||
          timetable[position].stationTelecode == normalizedCode) {
        return position;
      }
    }
    if (normalizedCode.isEmpty) return null;
    final match = timetable.indexWhere(
      (stop) => stop.stationTelecode == normalizedCode,
    );
    return match < 0 ? null : match;
  }

  static int? _findQueriedStopIndex(
    List<RailGoTimetableStop> timetable,
    int indexStopThere,
    String telecode,
    String stationName,
  ) {
    final normalizedCode = telecode.trim().toUpperCase();
    final normalizedName = normalizeStationName(stationName);
    bool matches(RailGoTimetableStop stop) {
      if (normalizedCode.isNotEmpty && stop.stationTelecode == normalizedCode) {
        return true;
      }
      return normalizedName.isNotEmpty &&
          normalizeStationName(stop.station) == normalizedName;
    }

    if (indexStopThere >= 0 && indexStopThere < timetable.length) {
      if (matches(timetable[indexStopThere])) return indexStopThere;
    }
    final byCode = timetable.indexWhere(matches);
    return byCode < 0 ? null : byCode;
  }

  static double? _totalMileage(
    List<TrainScheduleStop> stops,
    int fromIndex,
    int toIndex,
  ) {
    final from = _validMileageAt(stops, fromIndex);
    final to = _validMileageAt(stops, toIndex);
    if (from == null || to == null) return null;
    final distance = (to - from).abs();
    return distance > 0 ? distance : null;
  }

  static double? _validMileageAt(List<TrainScheduleStop> stops, int index) {
    final mileage = stops[index].mileage;
    if (mileage == null) return null;
    if (index > 0 && mileage <= 0) return null;
    return mileage;
  }

  static int? _parseClock(String? value) {
    final text = value?.trim() ?? '';
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(text);
    if (match == null) return null;
    final hour = int.tryParse(match.group(1)!);
    final minute = int.tryParse(match.group(2)!);
    if (hour == null || minute == null) return null;
    return hour * 60 + minute;
  }

  static String _formatDurationBetween(
    RailGoTimetableStop? from,
    RailGoTimetableStop? to,
  ) {
    if (from == null || to == null) return '';
    final start = _parseClock(
      from.depart.isNotEmpty ? from.depart : from.arrive,
    );
    final end = _parseClock(to.arrive.isNotEmpty ? to.arrive : to.depart);
    if (start == null || end == null) return '';
    final minutes = to.day * 1440 + end - (from.day * 1440 + start);
    return minutes > 0 ? _formatMinutes(minutes) : '';
  }

  static String _fullTrainDuration(List<RailGoTimetableStop> timetable) {
    if (timetable.isEmpty) return '';
    return _formatDurationBetween(timetable.first, timetable.last);
  }

  static String _formatMinutes(int minutes) {
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    if (hours == 0) return '$rest分';
    return rest == 0 ? '$hours时' : '$hours时$rest分';
  }
}

/// 车站查询的分页会话：每次 [loadMore] 只补全 15 趟车的详情，
/// 已加载结果在会话内累积，用户点击继续才发下一批请求。
class DiscoverStationSearchSession {
  DiscoverStationSearchSession._(
    this._query,
    this._history,
    this._date,
    this._telecode,
    this._stationDisplayName,
    this._lineDirections,
  );

  final RailGoStationQuery _query;
  final DiscoverHistoryProfile _history;
  final DateTime _date;
  final String _telecode;
  final String _stationDisplayName;
  final List<StationLineDirection> _lineDirections;
  final List<DiscoverTrainEntry> _entries = [];
  int _nextIndex = 0;

  String get _dateKey => RailGoService.formatDate(_date);

  bool get hasMore => _nextIndex < _query.trains.length;
  int get totalTrainCount => _query.trains.length;

  Future<DiscoverSearchResult> loadMore({
    void Function(int completed, int total)? onTrainProgress,
  }) async {
    if (!hasMore) return _snapshot();
    final end = math.min(
      _nextIndex + DiscoverService._stationPageSize,
      _query.trains.length,
    );
    final batch = _query.trains.sublist(_nextIndex, end);
    final infos = await DiscoverService._loadTrainInfos([
      for (final train in batch) train.number,
    ], onProgress: onTrainProgress);
    if (batch.isNotEmpty && infos.isEmpty) {
      throw const RailGoException('车次信息查询失败，请稍后重试');
    }

    final newEntries = <DiscoverTrainEntry>[];
    for (final train in batch) {
      final info = infos[train.number.trim().toUpperCase()];
      if (info == null) continue;
      if (info.rundays.isNotEmpty && !info.rundays.contains(_dateKey)) {
        continue;
      }
      newEntries.add(
        DiscoverService._buildStationEntry(
          train: train,
          info: info,
          history: _history,
          telecode: _telecode,
          stationDisplayName: _stationDisplayName,
          departureDate: _date,
        ),
      );
    }
    _entries.addAll(newEntries);
    _nextIndex = end;
    return _snapshot();
  }

  DiscoverSearchResult _snapshot() {
    return DiscoverSearchResult(
      mode: DiscoverQueryMode.station,
      station: _query.station,
      stationLineDirections: _lineDirections,
      exploredLineDirections: _history.exploredLineDirections,
      lineDirectionTrips: _history.lineDirectionTrips,
      trains: List.unmodifiable(_entries),
      hasMore: hasMore,
      remainingTrainCount: math.max(0, _query.trains.length - _nextIndex),
    );
  }
}
