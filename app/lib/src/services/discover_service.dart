import 'dart:math' as math;

import 'package:raillog/src/models/discover_search_models.dart';
import 'package:raillog/src/models/railgo_models.dart';
import 'package:raillog/src/models/route_resolution.dart';
import 'package:raillog/src/models/station_pair_distance.dart';
import 'package:raillog/src/models/timetable_version.dart';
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
  static const int _historicalLookupConcurrency = 3;

  /// 经由推断缓存：同一对起终点、同一 RailGo 总里程只算一次；
  /// 历史时刻表版本不同时分开缓存。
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

    // 先按 RailGo 的里程分组，同一对起终点、同一总里程只识别一次经由。
    // 每组的区间里程不再用 RailGo 的 distance，而是按车次 + 日期取历史时刻表，
    // 与正常录入同源对齐（RailGo 的 distance 与历史库里程桩不是一套刻度）。
    final routeGroups = <String, List<_DiscoverRouteCandidate>>{};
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
      final mileage = _totalMileage(stops, fromIndex, toIndex);
      final key = routeCacheKey(
        fromTelecode: trainFromCode,
        toTelecode: trainToCode,
        totalMileage: mileage,
      );
      trainRouteKeys[index] = key;
      routeGroups
          .putIfAbsent(key, () => <_DiscoverRouteCandidate>[])
          .add(
            _DiscoverRouteCandidate(
              trainNumber: train.number,
              stops: stops,
              fromIndex: fromIndex,
              toIndex: toIndex,
            ),
          );
    }

    String? timetableVersion;
    String cacheKeyOf(String routeKey) => '$routeKey@${timetableVersion ?? ''}';

    if (routeGroups.isNotEmpty) {
      final versions = await TrainService.fetchTimetableVersions();
      timetableVersion = resolveTimetableVersion(date, versions);
      final pendingKeys = [
        for (final key in routeGroups.keys)
          if (!_routeCache.containsKey(cacheKeyOf(key))) key,
      ];
      if (pendingKeys.isNotEmpty) {
        final sections = await _resolveHistoricalSections(
          routeGroups,
          pendingKeys,
          date,
          timetableVersion,
        );
        final resolvableKeys = <String>[];
        final plans = <List<StationPairDistance>>[];
        for (var index = 0; index < pendingKeys.length; index++) {
          final key = pendingKeys[index];
          final groupSections = sections[index];
          if (groupSections == null) {
            // 没有版本（多半是接口暂时不可用）时不写入缓存，下次还能重试。
            if (timetableVersion != null) {
              _routeCache[cacheKeyOf(key)] = const RouteResolution(
                segments: [],
                usedShortestPath: false,
                unresolvedSections: [],
              );
            }
            continue;
          }
          resolvableKeys.add(key);
          plans.add(groupSections);
        }
        if (plans.isNotEmpty) {
          final resolutions = await RouteService.resolveJourneys(plans);
          for (var index = 0; index < resolvableKeys.length; index++) {
            _routeCache[cacheKeyOf(resolvableKeys[index])] = resolutions[index];
          }
        }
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
      final resolution = routeKey == null
          ? null
          : _routeCache[cacheKeyOf(routeKey)];
      final segments = resolution?.segments ?? const <ViaRouteSegment>[];
      final routeSequence = [
        for (final segment in segments)
          if (segment.routeName.trim().isNotEmpty) segment.routeName.trim(),
      ];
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
          car: train.car,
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
          routeSequenceNovel:
              routeSequence.isNotEmpty &&
              !history.hasRouteSequence(routeSequence),
          modelCount: history.modelCount(train.car),
          companyCount: history.companyCount(train.runner),
          routeCount: routeSequence.isEmpty
              ? 0
              : history.routeSequenceCount(routeSequence),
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

  static Future<DiscoverSearchResult> searchStation({
    required String stationName,
    required DateTime date,
    void Function(int completed, int total)? onTrainProgress,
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
    final stationDisplayName = query.station.name.isNotEmpty
        ? query.station.name
        : name;
    final history = await _loadHistoryProfile(stationName: lineStationName);
    final trains = query.trains;
    final infos = await _loadTrainInfos(
      [for (final train in trains) train.number],
      onProgress: onTrainProgress,
    );
    if (trains.isNotEmpty && infos.isEmpty) {
      throw const RailGoException('车次信息查询失败，请稍后重试');
    }

    final dateKey = RailGoService.formatDate(date);
    final entries = <DiscoverTrainEntry>[];
    for (final train in trains) {
      final info = infos[train.number.trim().toUpperCase()];
      if (info == null) continue;
      if (info.rundays.isNotEmpty && !info.rundays.contains(dateKey)) {
        continue;
      }
      entries.add(
        _buildStationEntry(
          train: train,
          info: info,
          history: history,
          telecode: telecode,
          stationDisplayName: stationDisplayName,
          departureDate: date,
        ),
      );
    }

    return DiscoverSearchResult(
      mode: DiscoverQueryMode.station,
      station: query.station,
      stationLineDirections: directions,
      exploredLineDirections: history.exploredLineDirections,
      lineDirectionTrips: history.lineDirectionTrips,
      trains: entries,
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
      car: info.car,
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
      modelCount: history.modelCount(info.car),
      companyCount: history.companyCount(info.runner),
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

  static Future<List<List<StationPairDistance>?>> _resolveHistoricalSections(
    Map<String, List<_DiscoverRouteCandidate>> groups,
    List<String> keys,
    DateTime date,
    String? version,
  ) async {
    final results = List<List<StationPairDistance>?>.filled(keys.length, null);
    if (version == null) return results;
    var nextIndex = 0;
    final workerCount = math.min(_historicalLookupConcurrency, keys.length);
    Future<void> worker() async {
      while (true) {
        if (nextIndex >= keys.length) return;
        final index = nextIndex++;
        results[index] = await _historicalSectionsForGroup(
          groups[keys[index]]!,
          date,
          version,
        );
      }
    }

    await Future.wait([
      for (var index = 0; index < workerCount; index++) worker(),
    ]);
    return results;
  }

  static Future<List<StationPairDistance>?> _historicalSectionsForGroup(
    List<_DiscoverRouteCandidate> candidates,
    DateTime date,
    String version,
  ) async {
    for (final candidate in candidates) {
      final lookup = await TrainService.lookupHistoricalSchedule(
        trainNumber: candidate.trainNumber,
        boardingDate: date,
        version: version,
        fallbackToFirst: false,
      );
      if (lookup == null) continue;
      final sections = historicalSectionDistancesFromReference(
        candidate.stops,
        lookup.stops,
        candidate.fromIndex,
        candidate.toIndex,
      );
      if (sections.any((section) => section.distanceKm != null)) {
        return sections;
      }
    }
    return null;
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

class _DiscoverRouteCandidate {
  const _DiscoverRouteCandidate({
    required this.trainNumber,
    required this.stops,
    required this.fromIndex,
    required this.toIndex,
  });

  final String trainNumber;
  final List<TrainScheduleStop> stops;
  final int fromIndex;
  final int toIndex;
}
