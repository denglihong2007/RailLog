import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:raillog/src/models/journey_stations.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/services/map_settings.dart';
import 'package:raillog/src/services/rail_track_service.dart';

class StationCoordinate {
  const StationCoordinate({required this.latitude, required this.longitude});

  final double latitude;
  final double longitude;

  List<double> get amapPosition => _wgs84ToGcj02(latitude, longitude);
}

enum TripMapDirection { direction1, direction2, bidirectional }

class TripMapRouteEntry {
  const TripMapRouteEntry({
    required this.trainNumber,
    required this.departureDate,
    required this.direction,
    this.tripId,
    this.ticketId,
  });

  final String trainNumber;
  final DateTime departureDate;
  final TripMapDirection direction;

  /// 行程在本地库里的 id；他人主页的公开行程是负数（`-ticketId`）。
  final int? tripId;

  /// 已同步到服务端的票据 id，本机尚未同步的行程为 null。
  final int? ticketId;
}

/// 地图弹窗里点中的那一趟行程。
///
/// 两个 id 至少有一个非空：自己主页的行程用 [tripId] 打开本地详情，他人主页的
/// 公开行程用 [ticketId] 打开只读详情。
class TripMapTripRef {
  const TripMapTripRef({this.tripId, this.ticketId});

  final int? tripId;
  final int? ticketId;
}

enum TripMapEntityType { station, route }

/// 地图弹窗里点中的实体名称（线路名或站名），用于打开对应实体详情页。
class TripMapEntityRef {
  const TripMapEntityRef({required this.type, required this.name});

  final TripMapEntityType type;
  final String name;
}

class TripMapEndpoint {
  const TripMapEndpoint({
    required this.station,
    required this.coordinate,
    this.visits = 1,
    this.entries = const [],
  });

  final String station;
  final StationCoordinate coordinate;

  /// 在这个站始发或终到的行程数，地图上的圆点按它放大。
  final int visits;

  /// 在这个站始发或终到的行程，点击圆点时按时间倒序列出。
  final List<TripMapRouteEntry> entries;
}

class TripMapRoute {
  const TripMapRoute({
    required this.name,
    this.lineName,
    this.color,
    this.entries = const [],
    this.direction = TripMapDirection.direction1,
    required this.fromStation,
    required this.toStation,
    required this.fromCoordinate,
    required this.toCoordinate,
    required this.points,
  });

  final String name;

  /// 这一段所走的线路名（可能来自线路库的规范名）；查不到时为 null。
  ///
  /// 上层用它给折线配简图里同一条线路的颜色。
  final String? lineName;

  /// 折线的 CSS 颜色。为空时按经过次数/上下行着色（多行程地图的默认样式）。
  final String? color;

  final List<TripMapRouteEntry> entries;
  final TripMapDirection direction;
  final String fromStation;
  final String toStation;
  final StationCoordinate? fromCoordinate;
  final StationCoordinate? toCoordinate;
  final List<StationCoordinate> points;

  TripMapRoute withColor(String? color) => TripMapRoute(
    name: name,
    lineName: lineName,
    color: color,
    entries: entries,
    direction: direction,
    fromStation: fromStation,
    toStation: toStation,
    fromCoordinate: fromCoordinate,
    toCoordinate: toCoordinate,
    points: points,
  );
}

class TripMapData {
  const TripMapData({
    required this.routes,
    required this.endpoints,
    required this.tripCount,
    required this.mappedTripCount,
    required this.missingViaRouteCount,
    required this.missingStations,
  });

  final List<TripMapRoute> routes;
  final List<TripMapEndpoint> endpoints;
  final int tripCount;
  final int mappedTripCount;
  final int missingViaRouteCount;
  final Set<String> missingStations;
}

/// 动画时间轴上一个停靠点的角色：办客停站，或只是通过。
enum TripAnimationStopKind { stop, pass }

/// 动画时间轴上的一个站点：坐标、到发时刻与所走线路。
class TripAnimationStop {
  const TripAnimationStop({
    required this.name,
    required this.coordinate,
    required this.time,
    this.arrival,
    this.departure,
    this.kind = TripAnimationStopKind.stop,
    this.estimated = false,
    this.lineName = '',
  });

  final String name;
  final StationCoordinate coordinate;

  /// 该站在时间轴上的定位时刻：始发站取发车、终到站取到达、通过站取通过时刻。
  final DateTime time;
  final DateTime? arrival;
  final DateTime? departure;
  final TripAnimationStopKind kind;

  /// 时刻是按里程插值或按最高速度估算出来的，不是时刻表/行程里直接记录的。
  final bool estimated;

  /// 从这一站出发所走的线路名；终到站沿用最后一段的线路名。
  final String lineName;
}

/// 动画时间轴上的一段站间运行：起止时刻、颜色和贴轨折线。
class TripAnimationMove {
  const TripAnimationMove({
    required this.fromIndex,
    required this.toIndex,
    required this.start,
    required this.end,
    required this.color,
    required this.lineName,
    required this.points,
  });

  final int fromIndex;
  final int toIndex;
  final DateTime start;
  final DateTime end;
  final String color;
  final String lineName;
  final List<StationCoordinate> points;
}

/// 一趟行程的动画时间轴，由 TripAnimationService.build 生成。
///
/// 只在这一趟行程的车站都能定位、且至少有两个不同坐标时才生成；否则地图照常
/// 显示折线，只是没有播放条。
class TripAnimationPlan {
  const TripAnimationPlan({
    required this.departure,
    required this.arrival,
    required this.utcOffsetMinutes,
    required this.sourceLabel,
    required this.stops,
    required this.moves,
  });

  final DateTime departure;
  final DateTime arrival;

  /// 行程时刻所在时区相对 UTC 的分钟数。
  ///
  /// JS 端用「毫秒时间戳 + 这个偏移」再按 UTC 字段读，得到与 App 里一致的墙上时间，
  /// 不受 WebView 所在设备时区影响。
  final int utcOffsetMinutes;

  /// 时刻来源说明：历史时刻表 / 行程时刻 / 按里程估算。
  final String sourceLabel;
  final List<TripAnimationStop> stops;
  final List<TripAnimationMove> moves;
}

class StationCoordinateIndex {
  StationCoordinateIndex._(this._coordinates);

  final Map<String, StationCoordinate> _coordinates;

  // coordinates.csv 与 rail_tracks.db 在 App 生命周期内都是只读的内置数据，
  // 主页、全量地图、行程详情每次打开都会构建同一份索引。缓存解析结果与最近一次
  // 合并结果，避免反复解析 7000 行 CSV、重复做归一化与删除。
  static String? _csvCacheCsv;
  static Map<String, StationCoordinate>? _csvCacheMap;
  static Map<String, List<double>>? _resultSource;
  static String? _resultCsv;
  static StationCoordinateIndex? _resultIndex;

  factory StationCoordinateIndex.fromCsv(String csv) =>
      StationCoordinateIndex._(_parseCsvCached(csv));

  /// 管线（rail_tracks.db 的 `stations` 表）为权威，coordinates.csv 只补它没有的站。
  ///
  /// 那张表是离线用**线路几何**消歧过的：同名车站节点在全国有几十个，管线按
  /// 「正确的新立屯必然紧邻名为新义线的轨道」这类约束挑出对的那个。所以它可以
  /// 无条件采信，包括与 CSV 相距上千公里的值——新立屯正是这种，CSV 命中了内蒙古
  /// 的同名村庄，只有这套消歧能把它挪回辽宁。
  ///
  /// 这里曾经有一条「OSM 值必须落在 CSV 的 30km 内才采信」的守卫，本意是防 OSM
  /// 的 first-wins 挑到外省同名节点。但那同时也把「CSV 错、OSM 对且相距很远」
  /// 一并挡掉了，正是最需要修的那一类。消歧搬到管线侧之后，这条守卫就成了纯粹的
  /// 阻碍：管线已经给出结论，App 不该再质疑一遍。管线侧仍保留同款守卫，用于那些
  /// **没有**线路上下文、无法消歧的站。
  ///
  /// [resolvedStations] 里值为**空列表**的键是第三种情况，也是唯一会删东西的一种：
  /// 「管线知道这个站，但判定它没有可信坐标」（与前后站的直线距离都对不上里程，
  /// 见管线侧的 discard_implausible_station_coordinates）。这类键必须把
  /// coordinates.csv 里的同名值一并删掉——那个值正是被舍掉的错坐标，留着就会从
  /// 兜底路径原样回来，地图照旧画到错误省份。被删的站在 [buildData] 里等同无坐标，
  /// 前后两站自动桥接成一段（管线也为这段写了折线，坐标对得上，能直接命中）。
  ///
  /// 删除统一放在所有写入之后：同一个站可能有两种写法（「永乐」与「永乐站」）分属
  /// 不同来源，先删后写会让 CSV 值顺着另一个键回来。
  factory StationCoordinateIndex.fromSources(
    Map<String, List<double>> resolvedStations,
    String csv,
  ) {
    final cached = _resultIndex;
    if (cached != null &&
        identical(resolvedStations, _resultSource) &&
        identical(csv, _resultCsv)) {
      return cached;
    }
    final coordinates = Map<String, StationCoordinate>.of(
      _parseCsvCached(csv),
    );
    final explicitlyUnknown = <String>{};
    for (final entry in resolvedStations.entries) {
      final values = entry.value;
      if (values.isEmpty) {
        // 归一化后为空的站名（全空白）没有键可删；它本来也查不到，跳过即可。
        final keys = _stationKeys(entry.key);
        if (keys.isNotEmpty) explicitlyUnknown.add(keys.last);
        continue;
      }
      if (values.length < 2) continue;
      final latitude = values[0];
      final longitude = values[1];
      if (!latitude.isFinite || !longitude.isFinite) continue;
      if (latitude < -90 || latitude > 90) continue;
      if (longitude < -180 || longitude > 180) continue;
      final coordinate = StationCoordinate(
        latitude: latitude,
        longitude: longitude,
      );
      for (final key in _stationKeys(entry.key)) {
        coordinates[key] = coordinate;
      }
    }
    // 删掉所有归一化后与它同属一个站的键，而不是只删同名的那个：同一个站可能以
    // 多种写法进了索引（CSV 一行「永乐」、OSM 节点叫「永乐站」），留着另一种写法
    // 就等于这个站没被舍去，错坐标照旧画到地图上。
    if (explicitlyUnknown.isNotEmpty) {
      coordinates.removeWhere(
        (key, _) => _stationKeys(key).any(explicitlyUnknown.contains),
      );
    }
    final result = StationCoordinateIndex._(coordinates);
    _resultSource = resolvedStations;
    _resultCsv = csv;
    _resultIndex = result;
    return result;
  }

  static Map<String, StationCoordinate> _parseCsvCached(String csv) {
    final cached = _csvCacheMap;
    if (cached != null && identical(csv, _csvCacheCsv)) return cached;
    final parsed = _parseCsv(csv);
    _csvCacheCsv = csv;
    _csvCacheMap = parsed;
    return parsed;
  }

  static final RegExp _annotationSuffix = RegExp(r'\s*\([^)]*\)\s*$');
  static final RegExp _stationSuffix = RegExp(r'(火车站|站)$');
  static final RegExp _whitespace = RegExp(r'\s+');

  static Map<String, StationCoordinate> _parseCsv(String csv) {
    final coordinates = <String, StationCoordinate>{};
    for (final line in const LineSplitter().convert(csv).skip(1)) {
      final lastComma = line.lastIndexOf(',');
      if (lastComma <= 0) continue;
      final secondLastComma = line.lastIndexOf(',', lastComma - 1);
      if (secondLastComma <= 0) continue;

      final name = line.substring(0, secondLastComma).trim();
      final latitude = double.tryParse(
        line.substring(secondLastComma + 1, lastComma).trim(),
      );
      final longitude = double.tryParse(line.substring(lastComma + 1).trim());
      if (name.isEmpty || latitude == null || longitude == null) continue;

      final coordinate = StationCoordinate(
        latitude: latitude,
        longitude: longitude,
      );
      for (final key in _stationKeys(name)) {
        coordinates.putIfAbsent(key, () => coordinate);
      }
    }
    return coordinates;
  }

  StationCoordinate? find(String station) {
    for (final key in _stationKeys(station)) {
      final coordinate = _coordinates[key];
      if (coordinate != null) return coordinate;
    }
    return null;
  }
}

class TripMapService {
  TripMapService._();

  static Future<String>? _csvRequest;

  /// 打包的 coordinates.csv 原文，只读一次。
  ///
  /// 调用方拿它和 rail_tracks.db 的车站坐标一起交给
  /// [StationCoordinateIndex.fromSources]：OSM 主源、CSV 兜底。
  static Future<String> loadCoordinatesCsv() =>
      _csvRequest ??= rootBundle.loadString('assets/db/coordinates.csv');

  static TripMapData buildData(
    Iterable<TripRecord> trips,
    StationCoordinateIndex coordinates, {
    Map<String, JourneyStations> journeyStations = const {},
    RailTrackIndex? tracks,
    DateTime? start,
    DateTime? endExclusive,
    bool mergeAcrossLines = true,
  }) {
    final routeGroups = <String, _TripMapRouteGroup>{};
    final endpoints = <String, TripMapEndpoint>{};
    final missingStations = <String>{};
    var tripCount = 0;
    var mappedTripCount = 0;
    var missingViaRouteCount = 0;

    for (final trip in trips) {
      if (!trip.isRailTrip ||
          (start != null && trip.departureTime.isBefore(start)) ||
          (endExclusive != null &&
              !trip.departureTime.isBefore(endExclusive))) {
        continue;
      }
      tripCount++;
      if (trip.viaRouteSegments.isEmpty ||
          trip.viaRouteSegments.every(
            (segment) => segment.routeName.trim().isEmpty,
          )) {
        missingViaRouteCount++;
        continue;
      }

      final journey = journeyStations[trip.clientId];
      final stationNames = journey?.stations ?? fallbackStationNames(trip);
      final stationRouteNames =
          journey?.legRouteNames ?? fallbackLegRouteNames(trip);
      final locatedStations =
          <({String name, StationCoordinate coordinate, String routeName})>[];
      for (var index = 0; index < stationNames.length; index++) {
        final station = stationNames[index];
        final coordinate = coordinates.find(station);
        if (coordinate == null) {
          final normalized = station.trim();
          if (normalized.isNotEmpty) missingStations.add(normalized);
          continue;
        }
        if (locatedStations.isNotEmpty &&
            locatedStations.last.coordinate.latitude == coordinate.latitude &&
            locatedStations.last.coordinate.longitude == coordinate.longitude) {
          continue;
        }
        locatedStations.add((
          name: station,
          coordinate: coordinate,
          // 站点被坐标去重折叠后，离开这一站的线路名取自被保留的那个站。
          routeName: index < stationRouteNames.length
              ? stationRouteNames[index]
              : '',
        ));
      }
      if (locatedStations.length < 2) continue;
      mappedTripCount++;
      _addEndpoint(
        endpoints,
        trip.fromStation,
        coordinates,
        entry: TripMapRouteEntry(
          trainNumber: trip.trainNumber.trim(),
          departureDate: trip.departureTime,
          direction: TripMapDirection.direction1,
          tripId: trip.id,
          ticketId: trip.ticketId,
        ),
      );
      _addEndpoint(
        endpoints,
        trip.toStation,
        coordinates,
        entry: TripMapRouteEntry(
          trainNumber: trip.trainNumber.trim(),
          departureDate: trip.departureTime,
          direction: TripMapDirection.direction2,
          tripId: trip.id,
          ticketId: trip.ticketId,
        ),
      );

      for (var index = 0; index < locatedStations.length - 1; index++) {
        final from = locatedStations[index];
        final to = locatedStations[index + 1];
        final forwardKey = _routeKey([from.coordinate, to.coordinate]);
        final reverseKey = _routeKey([to.coordinate, from.coordinate]);
        final pairKey = forwardKey.compareTo(reverseKey) <= 0
            ? forwardKey
            : reverseKey;
        // 一对坐标可能被两条线路共用：客专线与普速线在同一个城市各有一个坐标接近的
        // 车站，客里表把它们并到一处；只按坐标建组就会把两条线的车并到同一条折线上
        // （宝成线的车画到西成客专上，反之亦然）。线路名一起进键，各查各自的折线。
        // 没有线路名的段自成一组画直线，最后被 [_absorbShadowedStraightRoutes] 并进
        // 盖住它的那条真实折线，不会多画。
        final key = '$pairKey\u0001${_lineKey(from.routeName)}';
        final group = routeGroups.putIfAbsent(
          key,
          () => _TripMapRouteGroup(
            tracks: tracks,
            fromStation: from.name,
            toStation: to.name,
            fromCoordinate: from.coordinate,
            toCoordinate: to.coordinate,
          ),
        );
        group.addTrip(
          trip.trainNumber.trim(),
          trip.departureTime,
          from.routeName,
          from.coordinate,
          tripId: trip.id,
          ticketId: trip.ticketId,
        );
      }
    }

    final routes = _absorbShadowedStraightRoutes(
      _mergeAdjacentRoutes(
        routeGroups.values.map((group) => group.toRoute()).toList(),
        mergeAcrossLines: mergeAcrossLines,
      ),
    );

    return TripMapData(
      routes: routes,
      endpoints: endpoints.values.toList(),
      tripCount: tripCount,
      mappedTripCount: mappedTripCount,
      missingViaRouteCount: missingViaRouteCount,
      missingStations: missingStations,
    );
  }

  /// 只保留指定线路上的区段与相应端点。
  ///
  /// 铁路足迹聚焦某条线路时，行程可能跨越多条线路；这里把其他线路的区段裁掉，
  /// 地图只绘制该线路上的部分。调用方应使用不跨线路合并的 `buildData`，否则
  /// 一条合并折线会带着首段的线路名把后续线路也保留下来。
  static TripMapData retainLine(TripMapData data, String lineName) {
    final key = lineName.trim().toLowerCase();
    if (key.isEmpty) return data;
    final routes = data.routes
        .where((route) => (route.lineName ?? '').trim().toLowerCase() == key)
        .toList(growable: false);
    if (routes.isEmpty) {
      return TripMapData(
        routes: const [],
        endpoints: const [],
        tripCount: data.tripCount,
        mappedTripCount: data.mappedTripCount,
        missingViaRouteCount: data.missingViaRouteCount,
        missingStations: data.missingStations,
      );
    }
    final coordinates = <String>{};
    for (final route in routes) {
      final from = route.fromCoordinate;
      final to = route.toCoordinate;
      if (from != null) coordinates.add('${from.latitude},${from.longitude}');
      if (to != null) coordinates.add('${to.latitude},${to.longitude}');
    }
    final endpoints = data.endpoints
        .where((endpoint) {
          final coordinate = endpoint.coordinate;
          return coordinates.contains(
            '${coordinate.latitude},${coordinate.longitude}',
          );
        })
        .toList(growable: false);
    return TripMapData(
      routes: routes,
      endpoints: endpoints,
      tripCount: data.tripCount,
      mappedTripCount: data.mappedTripCount,
      missingViaRouteCount: data.missingViaRouteCount,
      missingStations: data.missingStations,
    );
  }

  /// 没有解析出经停站时的退化站序列：起始站 + 各段终到站 + 行程终到站。
  static List<String> fallbackStationNames(TripRecord trip) => [
    trip.fromStation,
    ...trip.viaRouteSegments.map((segment) => segment.toStation),
    trip.toStation,
  ];

  /// 与 [fallbackStationNames] 对齐的每段线路名。
  ///
  /// 段序列比站序列少一个，末段的终到站到行程终到站那一段同样归给最后一条线路，
  /// 这样它也有机会查到折线。
  static List<String> fallbackLegRouteNames(TripRecord trip) {
    final segments = trip.viaRouteSegments;
    if (segments.isEmpty) return const [];
    return [
      for (final segment in segments) segment.routeName,
      segments.last.routeName,
    ];
  }
}

/// 把一条折线拼成「起点站坐标 + 折线中间点 + 终点站坐标」。
///
/// 首尾强制用坐标表里的精确站坐标——折线端点本来也是它，但只有保证完全一致，
/// 相邻区段的合并与往返方向判定才不会失配。
List<StationCoordinate> buildTrackPoints(
  List<List<double>>? track,
  StationCoordinate from,
  StationCoordinate to,
) {
  final points = <StationCoordinate>[from];
  for (final point in track ?? const <List<double>>[]) {
    final coordinate = StationCoordinate(
      latitude: point[0],
      longitude: point[1],
    );
    if (!_sameCoordinate(coordinate, points.last)) points.add(coordinate);
  }
  if (!_sameCoordinate(to, points.last)) points.add(to);
  return points;
}

// Base64 编码的地图 SDK 访问串，直连高德加载脚本时使用。
const _mapSdkTag = 'MGQ5YTBiYzYxZGI4ZDFhNWZiZDQxYWMyYjMwYjVjYTg=';

List<double> _cachedAmapPosition(
  StationCoordinate coordinate,
  Map<StationCoordinate, List<double>> cache,
) {
  final cached = cache[coordinate];
  if (cached != null) return cached;
  final value = _roundedAmapPosition(coordinate);
  cache[coordinate] = value;
  return value;
}

String _encodeRoutesJson(
  List<TripMapRoute> routes,
  Map<StationCoordinate, List<double>> positionCache,
) => jsonEncode(
  routes
      .map(
        (route) => {
          'name': route.name,
          'lineName': route.lineName,
          'color': route.color,
          'direction': route.direction.name,
          'entries': route.entries.map(_entryPayload).toList(),
          'fromStation': route.fromStation,
          'toStation': route.toStation,
          'fromPosition': route.fromCoordinate == null
              ? null
              : _cachedAmapPosition(route.fromCoordinate!, positionCache),
          'toPosition': route.toCoordinate == null
              ? null
              : _cachedAmapPosition(route.toCoordinate!, positionCache),
          'coordinates': [
            for (final point in route.points)
              _cachedAmapPosition(point, positionCache),
          ],
        },
      )
      .toList(),
).replaceAll('<', r'\u003c');

String _encodeEndpointsJson(
  List<TripMapEndpoint> endpoints,
  Map<StationCoordinate, List<double>> positionCache,
) => jsonEncode(
  endpoints
      .map((endpoint) {
        final entries = [...endpoint.entries]
          ..sort((a, b) => b.departureDate.compareTo(a.departureDate));
        return {
          'station': endpoint.station,
          'position': _cachedAmapPosition(endpoint.coordinate, positionCache),
          'visits': endpoint.visits,
          'entries': [for (final entry in entries) _entryPayload(entry)],
        };
      })
      .toList(),
).replaceAll('<', r'\u003c');

List<int> _resolvedFitPadding({
  List<int>? fitPadding,
  required bool hasPlaybackBar,
}) =>
    fitPadding ??
    (hasPlaybackBar ? <int>[48, 150, 48, 48] : <int>[48, 48, 48, 48]);

String _encodeAnimationJson(
  TripAnimationPlan animation,
  Map<StationCoordinate, List<double>> positionCache, {
  required NonStopStationDisplay nonStopDisplay,
  required MapFollowMode followMode,
  required bool autoZoom,
  required double initialZoom,
  required double originZoom,
  required double terminalZoom,
  required double junctionZoom,
  required double stopZoom,
  required int zoomTransitionMs,
  required int zoomCooldownMs,
}) => jsonEncode({
  'departure': animation.departure.millisecondsSinceEpoch,
  'arrival': animation.arrival.millisecondsSinceEpoch,
  'utcOffsetMinutes': animation.utcOffsetMinutes,
  'sourceLabel': animation.sourceLabel,
  // 渲染偏好：车站显示模式、摄像机跟随与缩放倍率。倍率是相对「整条
  // 行程铺满视野」的基准缩放，1 表示不放大，脚本里按 log2 换算成级别。
  'view': {
    'nonStopDisplay': nonStopDisplay.name,
    'follow': followMode.name,
    'autoZoom': autoZoom,
    'initialZoom': initialZoom,
    'originZoom': originZoom,
    'terminalZoom': terminalZoom,
    'junctionZoom': junctionZoom,
    'stopZoom': stopZoom,
    'zoomDurationMs': zoomTransitionMs,
    'cooldownMs': zoomCooldownMs,
  },
  'stops': [
    for (final stop in animation.stops)
      {
        'name': stop.name,
        'position': _cachedAmapPosition(stop.coordinate, positionCache),
        'time': stop.time.millisecondsSinceEpoch,
        'arrival': stop.arrival?.millisecondsSinceEpoch,
        'departure': stop.departure?.millisecondsSinceEpoch,
        'kind': stop.kind.name,
        'estimated': stop.estimated,
        'line': stop.lineName,
      },
  ],
  'moves': [
    for (final move in animation.moves)
      {
        'from': move.fromIndex,
        'to': move.toIndex,
        'start': move.start.millisecondsSinceEpoch,
        'end': move.end.millisecondsSinceEpoch,
        'color': move.color,
        'line': move.lineName,
        'path': [
          for (final point in move.points)
            _cachedAmapPosition(point, positionCache),
        ],
      },
  ],
}).replaceAll('<', r'\u003c');

/// 已经加载好的地图页只更新状态时下发的脚本。
///
/// 与 [buildAmapHtml] 共用同一套数据编码；页面里的 `TripMapApplyState`
/// 会更新底图设置、摘掉旧覆盖物再画新的一组，底图和已加载的 SDK 都保留。
String buildAmapStateScript({
  required List<TripMapRoute> routes,
  List<TripMapEndpoint> endpoints = const [],
  required bool darkMode,
  required String backgroundColor,
  required bool showStationMarkers,
  required bool showLegend,
  required bool colorByRoute,
  required bool tripLinks,
  required bool entityLinks,
  required MapDetailLevel detailLevel,
  List<int>? fitPadding,
  int playbackBottomInset = 0,
  TripAnimationPlan? animation,
  bool playback = true,
  NonStopStationDisplay nonStopDisplay = NonStopStationDisplay.normal,
  MapFollowMode followMode = MapFollowMode.off,
  bool autoZoom = false,
  double initialZoom = 2,
  double originZoom = 4,
  double terminalZoom = 4,
  double junctionZoom = 4.5,
  double stopZoom = 2.5,
  int zoomTransitionMs = 700,
  int zoomCooldownMs = 1500,
}) {
  final positionCache = <StationCoordinate, List<double>>{};
  final routesJson = _encodeRoutesJson(routes, positionCache);
  final endpointsJson = _encodeEndpointsJson(endpoints, positionCache);
  final hasPlaybackBar = animation != null && playback;
  final padding = _resolvedFitPadding(
    fitPadding: fitPadding,
    hasPlaybackBar: hasPlaybackBar,
  );
  final options = jsonEncode({
    'darkMode': darkMode,
    'backgroundColor': backgroundColor,
    'showStationMarkers': showStationMarkers,
    'showLegend': showLegend,
    'colorByRoute': colorByRoute,
    'tripLinks': tripLinks,
    'entityLinks': entityLinks,
    'features': detailLevel.features,
    'showLabel': detailLevel.showLabel,
    'fitPadding': padding,
    'playbackBottomInset': playbackBottomInset,
    'hasPlaybackBar': hasPlaybackBar,
  }).replaceAll('<', r'\u003c');
  var payload =
      '{"options":$options,"routes":$routesJson,"endpoints":$endpointsJson';
  if (animation != null) {
    final animationJson = _encodeAnimationJson(
      animation,
      positionCache,
      nonStopDisplay: nonStopDisplay,
      followMode: followMode,
      autoZoom: autoZoom,
      initialZoom: initialZoom,
      originZoom: originZoom,
      terminalZoom: terminalZoom,
      junctionZoom: junctionZoom,
      stopZoom: stopZoom,
      zoomTransitionMs: zoomTransitionMs,
      zoomCooldownMs: zoomCooldownMs,
    );
    payload += ',"animation":$animationJson,"playback":$playback';
  }
  payload += '}';
  return 'window.TripMapApplyState && window.TripMapApplyState($payload);';
}

String buildAmapHtml(
  List<TripMapRoute> routes, {
  required bool darkMode,
  required String backgroundColor,
  required bool showStationMarkers,
  bool showLegend = true,
  List<TripMapEndpoint> endpoints = const [],
  MapDetailLevel detailLevel = MapDetailLevel.normal,
  bool colorByRoute = false,
  bool tripLinks = true,
  bool entityLinks = false,
  TripAnimationPlan? animation,

  /// 即使初始为按线路着色也加载 Loca，便于之后在已加载页面里切换回脉冲图层。
  bool forcePulseLayer = false,

  /// 是否带播放器（播放条、列车图标、帧循环）。静态地图传 false。
  bool playback = true,

  /// `setFitView` 的 [上, 下, 左, 右] 留白。主页的折叠面板会盖住地图下沿，
  /// 需要把这段高度让出来；不传时按是否带播放条取默认值。
  List<int>? fitPadding,

  /// 播放条离地图底部的额外留白。手机端详情页的底部面板会盖住下沿，
  /// 要把播放条和地图控件一起抬到收起面板上方。
  int playbackBottomInset = 0,
  NonStopStationDisplay nonStopDisplay = NonStopStationDisplay.normal,

  MapFollowMode followMode = MapFollowMode.off,
  bool autoZoom = false,
  double initialZoom = 2,
  double originZoom = 4,
  double terminalZoom = 4,
  double junctionZoom = 4.5,
  double stopZoom = 2.5,
  int zoomTransitionMs = 700,
  int zoomCooldownMs = 1500,
}) {
  // 同一坐标会被多段线路、站点标记与动画时间轴反复引用（尤其是取自车站索引的
  // 那些实例），按对象身份缓存坐标转换；同时把精度收拢到 6 位小数（约 0.1 米），
  // 既够画铁轨，又能把整份 HTML 里的坐标文本缩掉近一半。
  final positionCache = <StationCoordinate, List<double>>{};

  // 要素名全是 ASCII，不必像 routeJson 那样做尖括号转义。
  final featuresJson = jsonEncode(detailLevel.features);
  final routeJson = _encodeRoutesJson(routes, positionCache);
  final endpointJson = _encodeEndpointsJson(endpoints, positionCache);
  // 动画数据只在详情页的地图上启用；不传时整段播放 UI 都不生成，
  // 全量地图的 HTML 与之前逐字节一致。
  final animationJson = animation == null
      ? ''
      : _encodeAnimationJson(
          animation,
          positionCache,
          nonStopDisplay: nonStopDisplay,
          followMode: followMode,
          autoZoom: autoZoom,
          initialZoom: initialZoom,
          originZoom: originZoom,
          terminalZoom: terminalZoom,
          junctionZoom: junctionZoom,
          stopZoom: stopZoom,
          zoomTransitionMs: zoomTransitionMs,
          zoomCooldownMs: zoomCooldownMs,
        );
  final animationCss = animation == null
      ? ''
      : '''
    /* 播放条按 M3 的暗色 surface：大圆角、填充式圆形图标按钮、chip 样式的
       来源与倍速，滑杆用自定义轨道而不是浏览器默认样式。 */
    .pb { position: absolute; left: 12px; right: 12px; bottom: ${12 + playbackBottomInset}px; z-index: 300; display: flex; align-items: center; gap: 12px; padding: 10px 16px 10px 10px; border-radius: 24px; background: rgba(16,21,26,.94); color: #FFF; font: 12px/1.4 sans-serif; box-shadow: 0 8px 28px rgba(0,0,0,.4); }
    .pb[hidden] { display: none; }
    .pb-toggle { flex: none; display: flex; align-items: center; justify-content: center; width: 48px; height: 48px; padding: 0; border: 0; border-radius: 50%; background: #7DD3FC; color: #08161F; cursor: pointer; transition: box-shadow .15s ease, background .15s ease; }
    .pb-toggle:hover { background: #9BE0FF; box-shadow: 0 0 0 6px rgba(125,211,252,.16); }
    .pb-toggle:active { box-shadow: 0 0 0 10px rgba(125,211,252,.22); }
    .pb-toggle svg { display: block; width: 22px; height: 22px; fill: currentColor; }
    .pb-main { flex: 1; min-width: 0; display: flex; flex-direction: column; gap: 4px; }
    .pb-head { display: flex; align-items: center; gap: 8px; min-width: 0; }
    .pb-clock { font-size: 18px; font-weight: 600; letter-spacing: .2px; font-variant-numeric: tabular-nums; }
    .pb-date { color: rgba(255,255,255,.62); font-size: 11px; font-variant-numeric: tabular-nums; }
    .pb-source { flex: none; padding: 2px 8px; border: 1px solid rgba(255,255,255,.14); border-radius: 8px; background: rgba(255,255,255,.06); color: rgba(255,255,255,.74); font-size: 11px; }
    .pb-speed { flex: none; margin-left: auto; padding: 2px 8px; border: 1px solid rgba(255,255,255,.14); border-radius: 8px; background: rgba(255,255,255,.06); color: rgba(255,255,255,.82); font-size: 11px; cursor: pointer; user-select: none; }
    .pb-speed:hover { background: rgba(255,255,255,.14); }
    .pb-status { overflow: hidden; color: rgba(255,255,255,.78); font-size: 12px; text-overflow: ellipsis; white-space: nowrap; }
    .pb-range { -webkit-appearance: none; appearance: none; width: 100%; height: 20px; margin: 0; background: transparent; cursor: pointer; }
    .pb-range:focus { outline: none; }
    /* 轨道按线路分段着色；滑块颜色由脚本跟着当前线路走。 */
    .pb-range::-webkit-slider-runnable-track { height: 6px; border-radius: 3px; background: var(--track, rgba(255,255,255,.22)); }
    .pb-range::-webkit-slider-thumb { -webkit-appearance: none; width: 14px; height: 14px; margin-top: -4px; border: 2px solid rgba(16,21,26,.92); border-radius: 50%; background: var(--thumb, #7DD3FC); box-shadow: none; }
    .pb-range:focus-visible::-webkit-slider-thumb { box-shadow: 0 0 0 4px rgba(125,211,252,.3); }
    .pb-foot { display: flex; align-items: center; justify-content: space-between; gap: 10px; color: rgba(255,255,255,.54); font-size: 11px; font-variant-numeric: tabular-nums; }
    .pb-end { flex: 1 1 0; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .pb-end-to { text-align: right; }
    .pb-percent { flex: none; color: rgba(255,255,255,.82); }
    /* 站点圆点与简图同款：办客站是白底彩环加中心点，通过站是更小的空心圈。
       外层是一圈透明命中区，小圆点也方便悬停出类型冒泡。 */
    .pb-station-hit { position: relative; display: flex; align-items: center; justify-content: center; width: 26px; height: 26px; }
    .pb-station-tip { position: absolute; left: 50%; bottom: calc(100% + 2px); transform: translateX(-50%); display: flex; flex-direction: column; align-items: center; gap: 2px; padding: 4px 9px; border: 1px solid rgba(255,255,255,.14); border-radius: 8px; background: rgba(16,21,26,.94); color: #FFF; font: 11px/1.3 sans-serif; white-space: nowrap; box-shadow: 0 2px 8px rgba(0,0,0,.32); opacity: 0; pointer-events: none; transition: opacity .12s ease; }
    .pb-station-tip-line { color: rgba(255,255,255,.66); font-size: 10px; }
    .pb-station-hit:hover .pb-station-tip, .pb-station-tip.is-visible { opacity: 1; }
    /* 播放时列车到站/过站/换线的自动冒泡。 */
    .pb-announce { position: absolute; z-index: 310; transform: translate(-50%, -100%); display: flex; flex-direction: column; align-items: center; gap: 2px; padding: 6px 10px; border: 1px solid rgba(255,255,255,.14); border-radius: 10px; background: rgba(16,21,26,.95); color: #FFF; font: 12px/1.35 sans-serif; white-space: nowrap; box-shadow: 0 4px 16px rgba(0,0,0,.36); opacity: 0; pointer-events: none; transition: opacity .18s ease; }
    .pb-announce.is-visible { opacity: 1; }
    .pb-announce-line { color: rgba(255,255,255,.66); font-size: 10px; }
    .pb-station-dot { position: relative; display: block; box-sizing: border-box; width: 10px; height: 10px; border: 1.5px solid var(--dot, #0E1A24); border-radius: 50%; background: #FFF; box-shadow: 0 1px 2px rgba(0,0,0,.3); }
    .pb-station-dot.is-pass { width: 7px; height: 7px; border-width: 1.5px; background: transparent; box-shadow: none; }
    .pb-station-dot-core { position: absolute; top: 50%; left: 50%; width: 4.5px; height: 4.5px; margin: -2.25px 0 0 -2.25px; border-radius: 50%; background: var(--dot, #0E1A24); }
    .pb-train { position: relative; width: 22px; height: 22px; }
    .pb-train-core { position: absolute; top: 5px; left: 5px; box-sizing: border-box; width: 12px; height: 12px; border: 2px solid #FFF; border-radius: 50%; background: #7DD3FC; box-shadow: 0 0 0 3px rgba(10,16,22,.3); }
    .pb-train-arrow { position: absolute; top: -1px; left: 6px; width: 0; height: 0; border-right: 5px solid transparent; border-bottom: 7px solid #FFF; border-left: 5px solid transparent; transform-origin: 5px 12px; }
    .pb-station-popup { display: flex; flex-direction: column; gap: 2px; min-width: 96px; padding: 8px 10px; border: 1px solid rgba(255,255,255,.18); border-radius: 12px; background: rgba(16,21,26,.96); color: #FFF; font: 12px/1.35 sans-serif; box-shadow: 0 4px 16px rgba(0,0,0,.36); }
    .pb-station-popup span { color: rgba(255,255,255,.78); font-size: 11px; }
    .pb-station-popup em { color: rgba(255,255,255,.52); font-size: 10px; font-style: normal; }
''';
  // 浅色模式下播放条要和白底地图一起翻过来，不然白字白底、圆点糊成一片。
  final playbackThemeCss = darkMode
      ? ''
      : '''
    /* 浅色模式：白底、深色文字，控件、冒泡和车站弹窗一起翻过来。 */
    .pb { background: rgba(255,255,255,.96); color: #16181C; box-shadow: 0 8px 28px rgba(15,23,42,.18); }
    .pb-date { color: rgba(22,24,28,.6); }
    .pb-source { border-color: rgba(22,24,28,.14); background: rgba(22,24,28,.05); color: rgba(22,24,28,.72); }
    .pb-speed { border-color: rgba(22,24,28,.14); background: rgba(22,24,28,.05); color: rgba(22,24,28,.78); }
    .pb-speed:hover { background: rgba(22,24,28,.1); }
    .pb-status { color: rgba(22,24,28,.76); }
    .pb-range::-webkit-slider-runnable-track { background: var(--track, rgba(22,24,28,.18)); }
    .pb-range::-webkit-slider-thumb { border-color: rgba(255,255,255,.96); }
    .pb-foot { color: rgba(22,24,28,.55); }
    .pb-percent { color: rgba(22,24,28,.8); }
    .pb-station-tip { border-color: rgba(22,24,28,.12); background: rgba(255,255,255,.97); color: #16181C; box-shadow: 0 2px 8px rgba(15,23,42,.18); }
    .pb-station-tip-line { color: rgba(22,24,28,.62); }
    .pb-announce { border-color: rgba(22,24,28,.12); background: rgba(255,255,255,.97); color: #16181C; box-shadow: 0 4px 16px rgba(15,23,42,.2); }
    .pb-announce-line { color: rgba(22,24,28,.62); }
    .pb-station-popup { border-color: rgba(22,24,28,.12); background: rgba(255,255,255,.98); color: #16181C; box-shadow: 0 4px 16px rgba(15,23,42,.2); }
    .pb-station-popup span { color: rgba(22,24,28,.74); }
    .pb-station-popup em { color: rgba(22,24,28,.5); }
    .pb-station-dot { background: #FFF; box-shadow: 0 1px 2px rgba(15,23,42,.28); }
    .pb-train-core { border-color: #0B1220; box-shadow: 0 0 0 3px rgba(255,255,255,.75); }
''';

  final animationMarkup = animation == null
      ? ''
      : '''
  <div class="pb" id="pb" hidden>
    <button class="pb-toggle" id="pb-toggle" type="button" aria-label="播放行程动画"></button>
    <div class="pb-main">
      <div class="pb-head">
        <span class="pb-clock" id="pb-clock">--:--</span>
        <span class="pb-date" id="pb-date"></span>
        <span class="pb-source" id="pb-source"></span>
        <span class="pb-speed" id="pb-speed" role="button" tabindex="0" title="播放速度"></span>
      </div>
      <div class="pb-status" id="pb-status"></div>
      <input class="pb-range" id="pb-range" type="range" min="0" max="1000" step="1" value="0" aria-label="行程时间轴">
      <div class="pb-foot">
        <span class="pb-end" id="pb-from"></span>
        <span class="pb-percent" id="pb-percent">0%</span>
        <span class="pb-end pb-end-to" id="pb-to"></span>
      </div>
    </div>
  </div>
''';
  // 播放条会盖住地图下沿，给 fitView 多留一点底部留白。注意高德的留白数组是
  // [上, 下, 左, 右]，不是 CSS 的「上右下左」——按 CSS 顺序写会把底部留白
  // 错放到右边，终点照样藏在播放条下面。
  // 只有带播放器的动画地图才有压在底部的播放条；静态地图沿用了同一份动画
  // 数据，但条子不显示，留白和控件就不能替一条不存在的条子让位。
  final hasPlaybackBar = animation != null && playback;
  final resolvedPadding = _resolvedFitPadding(
    fitPadding: fitPadding,
    hasPlaybackBar: hasPlaybackBar,
  );
  final resolvedFitPadding =
      '[${resolvedPadding.join(', ')}]';
  // 播放条同样压住左下角的比例尺和右下角的工具栏，把它们抬到条子上面。
  // 不留播放条时保持原来的控件参数，避免动到全量地图的观感。
  final playbackControlOffset = 130 + playbackBottomInset;
  final scaleControl = hasPlaybackBar
      ? "new AMap.Scale({ position: 'LB', offset: [15, $playbackControlOffset] })"
      : 'new AMap.Scale()';
  final toolbarControl = hasPlaybackBar
      ? "new AMap.ToolBar({ position: 'RB', offset: [15, $playbackControlOffset] })"
      : "new AMap.ToolBar({ position: 'RB' })";
  final playbackScript = animation == null
      ? ''
      : _buildAnimationScript(
          animationJson,
          playback,
          playbackBottomInset: playbackBottomInset,
          fitPaddingExpression: resolvedFitPadding,
        );
  // 脉冲图层只在非按线路着色且确有线路时才用，按线路着色（例如单趟行程详情）
  // 不必下载 loca.js；脚本并行下载、按顺序执行可以少等一个来回。
  final usesLoca = forcePulseLayer || (!colorByRoute && routes.isNotEmpty);
  final sdkTag = utf8.decode(base64.decode(_mapSdkTag));
  final locaScriptEntry = usesLoca
      ? ",\n      'https://webapi.amap.com/loca?v=2.0.0&key=$sdkTag'"
      : '';
  // 图例常驻在页面里，运行时按 showLegend / 着色模式显隐；主页等不想显示
  // 图例的页面由状态脚本隐藏它。
  const legendMarkup = '''<div class="map-legend" aria-hidden="true">
    <span class="map-legend-title">经过次数</span>
    <span class="map-legend-item"><i class="map-legend-sample sample-low"></i>少</span>
    <span class="map-legend-item"><i class="map-legend-sample sample-high"></i>多</span>
  </div>
  ''';

  return '''<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
  <style>
    html, body, #map { width: 100%; height: 100%; margin: 0; overflow: hidden; background: $backgroundColor; }
    .amap-logo, .amap-copyright { opacity: .62; }
    .amap-marker-label { pointer-events: none; padding: 3px 6px; border: 1px solid rgba(255,255,255,.28); border-radius: 3px; background: rgba(10,16,22,.9); color: #FFF; font: 12px/1.25 sans-serif; box-shadow: 0 1px 4px rgba(0,0,0,.45); white-space: nowrap; }
    .route-popup { width: 268px; max-width: calc(100vw - 32px); max-height: 240px; overflow-y: auto; padding: 4px; border: 1px solid rgba(255,255,255,.24); border-radius: 4px; background: rgba(10,16,22,.94); color: #FFF; font: 12px/1.35 sans-serif; box-shadow: 0 3px 12px rgba(0,0,0,.32); }
    .route-popup-summary { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 4px 8px; padding: 3px 5px 5px; margin-bottom: 2px; border-bottom: 1px solid rgba(255,255,255,.14); color: rgba(255,255,255,.62); font-size: 11px; }
    .route-popup-line { overflow: hidden; color: #FFF; font-size: 12px; font-weight: 600; text-overflow: ellipsis; }
    .route-popup-line.is-link, .station-popup-head strong.is-link { cursor: pointer; }
    .route-popup-line.is-link:hover, .route-popup-line.is-link:focus-visible,
    .station-popup-head strong.is-link:hover, .station-popup-head strong.is-link:focus-visible { color: #7DD3FC; text-decoration: underline; outline: none; }
    .route-popup-list { display: flex; flex-direction: column; gap: 1px; }
    .route-popup-row { display: grid; grid-template-columns: minmax(48px, 1fr) 86px 10px; align-items: center; gap: 5px; padding: 4px 5px; border-bottom: 1px solid rgba(255,255,255,.1); white-space: nowrap; }
    .route-popup-row:last-child { border-bottom: 0; }
    .route-popup-row.is-link { cursor: pointer; border-radius: 3px; }
    .route-popup-row.is-link:hover, .route-popup-row.is-link:focus-visible { background: rgba(255,255,255,.14); outline: none; }
    .route-popup-row strong { overflow: hidden; text-overflow: ellipsis; }
    .route-popup-row span { color: rgba(255,255,255,.76); }
    .route-popup-row .open-hint { color: rgba(255,255,255,.5); text-align: right; font-size: 14px; line-height: 1; }
    /* 车站圆点直接沿用动画地图的样式：白底彩环加中心点，点击弹出站名与行程。 */
    .station-popup-head { padding: 3px 5px 5px; margin-bottom: 2px; border-bottom: 1px solid rgba(255,255,255,.14); }
    .station-popup-head strong { font-size: 13px; }
    .station-popup-head span { margin-left: 6px; color: rgba(255,255,255,.62); font-size: 11px; }
    /* 车站圆点直接沿用动画地图的样式：白底彩环加中心点，点击弹出站名。 */
    .map-station-hit { display: flex; align-items: center; justify-content: center; width: 26px; height: 26px; cursor: pointer; }
    .map-station-dot { position: relative; display: block; box-sizing: border-box; border: 1.5px solid var(--dot, #0E1A24); border-radius: 50%; background: #FFF; box-shadow: 0 1px 2px rgba(0,0,0,.3); }
    .map-station-dot-core { position: absolute; top: 50%; left: 50%; width: 4.5px; height: 4.5px; margin: -2.25px 0 0 -2.25px; border-radius: 50%; background: var(--dot, #0E1A24); }
    .map-legend { position: absolute; top: 12px; left: 12px; z-index: 30; display: flex; align-items: center; gap: 10px; padding: 5px 9px; border-radius: 4px; box-shadow: 0 1px 6px rgba(0,0,0,.25); font: 11px/1.2 sans-serif; pointer-events: none; background: ${darkMode ? 'rgba(10,16,22,.74)' : 'rgba(255,255,255,.9)'}; color: ${darkMode ? '#FFF' : 'rgba(10,16,22,.78)'}; }
    .map-legend-title { opacity: .72; }
    .map-legend-item { display: inline-flex; align-items: center; gap: 4px; }
    .map-legend-sample { display: inline-block; border-radius: 999px; background: ${darkMode ? '#ECFFB1' : '#7A4B00'}; }
    .map-legend-sample.sample-low { width: 14px; height: 3px; opacity: .55; }
    .map-legend-sample.sample-high { width: 24px; height: 7px; }
$animationCss$playbackThemeCss  </style>
</head>
<body>
  <div id="map"></div>
$animationMarkup  $legendMarkup<script>
    // 两份 SDK 并行下载、按顺序执行：loca 依赖 maps 定义的全局 AMap。
    // 动态脚本设 async=false 时，下载可以并发，执行仍按插入顺序。
    const mapScriptUrls = [
      'https://webapi.amap.com/maps?v=2.0&key=$sdkTag&plugin=AMap.Scale,AMap.ToolBar'$locaScriptEntry
    ];
    const loadMapScript = (url) => new Promise((resolve, reject) => {
      const element = document.createElement('script');
      element.src = url;
      element.async = false;
      element.onload = () => resolve();
      element.onerror = () => reject(new Error('地图脚本加载失败'));
      document.head.appendChild(element);
    });
    Promise.all(mapScriptUrls.map(loadMapScript)).then(() => {
    const routes = $routeJson;
    // 车次数据按紧凑数组传输（全量地图里同一趟车会出现在沿途每一段与端点上，
    // 对象形式的重复键名占了大半体积），进页面后还原成具名字段。
    const hydrateEntry = (entry) => Array.isArray(entry)
      ? {
          trainNumber: entry[0],
          departureDate: entry[1],
          direction: entry[2] === 0 ? 'direction1' : 'direction2',
          tripId: entry[3],
          ticketId: entry[4]
        }
      : entry;
    const hydrateEntries = (entries) =>
      Array.isArray(entries) ? entries.map(hydrateEntry) : entries;
    const hydrateRoutes = (list) => {
      list.forEach((route) => {
        route.entries = hydrateEntries(route.entries);
      });
      return list;
    };
    const hydrateEndpoints = (list) => {
      list.forEach((endpoint) => {
        endpoint.entries = hydrateEntries(endpoint.entries);
      });
      return list;
    };
    const endpoints = ${showStationMarkers ? endpointJson : '[]'};
    hydrateRoutes(routes);
    hydrateEndpoints(endpoints);
    // 按线路着色的实线折线收在这里，动画开始后要把它们压暗，让「已走过」的高亮
    // 折线更醒目。
    const routePolylines = [];
    const colorByRoute = $colorByRoute;
    const tripLinks = $tripLinks;
    const entityLinks = $entityLinks;
    // 下面这些是运行时状态：跨页或设置变化时由 TripMapApplyState 改写，
    // 不重载页面，底图与已加载的 SDK 都沿用。
    let activeColorByRoute = colorByRoute;
    let activeTripLinks = tripLinks;
    let activeEntityLinks = entityLinks;
    let activeDarkMode = ${darkMode ? 'true' : 'false'};
    let activeBackgroundColor = ${jsonEncode(backgroundColor)};
    let activeFeatures = $featuresJson;
    let activeShowLabel = ${detailLevel.showLabel ? 'true' : 'false'};
    let activeShowLegend = ${showLegend ? 'true' : 'false'};
    let activeShowStationMarkers = ${showStationMarkers ? 'true' : 'false'};
    let activeFitPadding = [${resolvedPadding.join(', ')}];
    let activePlaybackBottomInset = $playbackBottomInset;
    let activeHasPlaybackBar = ${hasPlaybackBar ? 'true' : 'false'};
    const directionColor = (direction) =>
      direction === 'direction1' ? '#7DD3FC' : '#FDBA74';

    // 弹窗里的点击要送回宿主（Flutter）才能跳进行程详情。
    // iOS/Android 走 WebViewController 的 JavaScriptChannel，Windows 的
    // WebView2 走 chrome.webview。两边都收到同一段 JSON 文本。
    const postToHost = (message) => {
      const payload = JSON.stringify(message);
      if (window.TripMapBridge && typeof window.TripMapBridge.postMessage === 'function') {
        window.TripMapBridge.postMessage(payload);
      } else if (window.chrome && window.chrome.webview) {
        window.chrome.webview.postMessage(payload);
      }
    };

    // 线路名与站名点回实体详情页。宿主没接这个回调（例如详情页里的单趟地图）
    // 时只显示文字，不挂可点样式。
    const bindEntityLink = (element, entityType, name) => {
      const value = (name || '').trim();
      if (!activeEntityLinks || !value) return false;
      element.classList.add('is-link');
      element.tabIndex = 0;
      const open = () => postToHost({
        type: 'openEntity',
        entityType,
        name: value
      });
      element.addEventListener('click', (clickEvent) => {
        clickEvent.stopPropagation();
        open();
      });
      element.addEventListener('keydown', (keyEvent) => {
        if (keyEvent.key === 'Enter' || keyEvent.key === ' ') {
          keyEvent.preventDefault();
          open();
        }
      });
      return true;
    };

    let map = new AMap.Map('map', {
      zoom: 4.5,
      center: [104.2, 35.7],
      showLabel: ${detailLevel.showLabel},
      features: $featuresJson,
      // 底图的地名和 POI 默认在 PC 上会悬停高亮、看着像能点，但点了什么也不会发生
      // （我们的点击处理全在自绘的折线上）。关掉，免得空欢喜。
      isHotspot: false,
      // 二维模式省掉 3D 视角的倾斜渲染，WebView 里滚动、缩放更轻。
      viewMode: '2D',
      resizeEnable: true,
      zoomEnable: true,
      scrollWheel: true,
      touchZoomCenter: 1,
      mapStyle: 'amap://styles/${darkMode ? 'dark' : 'whitesmoke'}'
    });
    let scaleControl = $scaleControl;
    let toolbarControl = $toolbarControl;
    map.addControl(scaleControl);
    map.addControl(toolbarControl);

    // 底图样式是异步加载的，构造参数里的 showLabel 个别情况下会被样式覆盖，
    // 表现为「设置了显示文字标注却时有时无」。就绪后再补设一次，层级设置
    // 才稳定生效。setStatus 不认这个键时也只会被忽略。
    const applyLabelStatus = () => {
      try {
        if (typeof map.setStatus === 'function') {
          map.setStatus({ showLabel: activeShowLabel });
        }
      } catch (error) {
        console.error(error);
      }
    };
    map.on('complete', applyLabelStatus);
    setTimeout(applyLabelStatus, 600);

    // 一段路要画几条线、各自什么走向：单向一条，双向就把同一条中心线画正反两遍。
    // frequency 是该方向上的行程次数——双向段的两条线各算各的。
    const routeLines = (route) => {
      const forward = route.coordinates;
      const back = forward.slice().reverse();
      const forwardFrequency = route.entries.filter(
        (entry) => entry.direction === 'direction1').length;
      const backwardFrequency = route.entries.filter(
        (entry) => entry.direction === 'direction2').length;
      if (route.direction === 'direction2') {
        return [{ coordinates: back, frequency: backwardFrequency }];
      }
      if (route.direction === 'bidirectional') {
        return [
          { coordinates: forward, frequency: forwardFrequency },
          { coordinates: back, frequency: backwardFrequency }
        ];
      }
      return [{ coordinates: forward, frequency: forwardFrequency }];
    };

    // 旧覆盖物先摘掉再画新的一组：底图、缩放状态与已加载的 SDK 都留在原地。
    let hitLines = [];
    let stationMarkers = [];
    let loca = null;
    let pulseLines = null;
    let pulseSource = null;
    // 应用切到后台或页面不可见时停掉脉冲动画的帧循环，回来再续上，
    // 免得 WebView 在后台空转耗电。
    let locaPaused = false;
    document.addEventListener('visibilitychange', () => {
      if (!loca) return;
      const hidden = document.hidden;
      if (hidden === locaPaused) return;
      locaPaused = hidden;
      try {
        if (hidden) {
          if (typeof loca.animate.pause === 'function') loca.animate.pause();
          else loca.animate.stop();
        } else {
          if (typeof loca.animate.resume === 'function') loca.animate.resume();
          else loca.animate.start();
        }
      } catch (error) {
        console.error(error);
      }
    });
    const disposeLoca = () => {
      if (!loca) return;
      const oldLoca = loca;
      loca = null;
      pulseLines = null;
      pulseSource = null;
      try {
        if (typeof oldLoca.animate.stop === 'function') oldLoca.animate.stop();
      } catch (error) {
        console.error(error);
      }
      try {
        if (typeof oldLoca.destroy === 'function') oldLoca.destroy();
      } catch (error) {
        console.error(error);
      }
    };

    const drawOverlays = (routes, endpoints) => {
      if (routePolylines.length) {
        map.remove(routePolylines);
        routePolylines.length = 0;
      }
      if (hitLines.length) {
        map.remove(hitLines);
        hitLines = [];
      }
      if (stationMarkers.length) {
        map.remove(stationMarkers);
        stationMarkers = [];
      }
      const legend = document.querySelector('.map-legend');
      const features = routes.flatMap((route) => routeLines(route).map((line) => ({
        type: 'Feature',
        properties: {
          name: route.name,
          direction: route.direction,
          frequency: line.frequency
        },
        geometry: { type: 'LineString', coordinates: line.coordinates }
      })));
      const maxFrequency = features.reduce(
        (max, feature) => Math.max(max, feature.properties.frequency), 1);
      if (legend) {
        const show = activeShowLegend && !activeColorByRoute && maxFrequency > 1;
        legend.style.display = show ? 'flex' : 'none';
      }
      if (activeColorByRoute) {
        // 按线路着色的地图：每条线路一条实线，底下垫一圈浅色描边，并排的
        // 多条线也能分开。上下行共用同一条中心线，不再把同一条几何叠画两遍。
        if (pulseLines && typeof pulseLines.hide === 'function') pulseLines.hide();
        const polylines = [];
        routes.forEach((route) => {
          if (!route.coordinates.length) return;
          const casing = new AMap.Polyline({
            path: route.coordinates,
            strokeColor: '#FFFFFF',
            strokeOpacity: 0.38,
            strokeWeight: 7,
            lineJoin: 'round',
            lineCap: 'round',
            zIndex: 10,
            bubble: false
          });
          const line = new AMap.Polyline({
            path: route.coordinates,
            strokeColor: route.color || directionColor(route.direction),
            strokeOpacity: 1,
            strokeWeight: 4,
            lineJoin: 'round',
            lineCap: 'round',
            zIndex: 11,
            bubble: false
          });
          routePolylines.push(casing, line);
          polylines.push(casing, line);
        });
        if (polylines.length) map.add(polylines);
      } else if (typeof Loca !== 'undefined') {
        // 经过次数决定线宽与亮度：按对数拉开差距，常走的线又粗又亮，只走过一次的
        // 线仍看得见。Loca 的 style 支持按 feature 取值的函数（属性级样式）。
        const frequencyOf = (feature) => {
          const value = feature && feature.properties && feature.properties.frequency;
          return typeof value === 'number' && value > 0 ? value : 1;
        };
        const intensityOf = (feature) => maxFrequency <= 1
          ? 1
          : Math.log(frequencyOf(feature)) / Math.log(maxFrequency);
        const lineWidthOf = (source, feature) => maxFrequency <= 1
          ? 4
          : 3 + 8 * intensityOf(feature);
        const headColorOf = (source, feature) => (activeDarkMode
          ? 'rgba(236,255,177,' + (0.62 + 0.38 * intensityOf(feature)) + ')'
          : 'rgba(122,75,0,' + (0.55 + 0.45 * intensityOf(feature)) + ')');
        const trailColorOf = (source, feature) => (activeDarkMode
          ? 'rgba(255,178,6,' + (0.10 + 0.24 * intensityOf(feature)) + ')'
          : 'rgba(180,72,0,' + (0.36 + 0.42 * intensityOf(feature)) + ')');
        const geojson = { type: 'FeatureCollection', features };
        if (!loca) {
          loca = new Loca.Container({ map });
          pulseSource = new Loca.GeoJSONSource({ data: geojson });
          pulseLines = new Loca.PulseLineLayer({
            zIndex: 11,
            opacity: 1,
            visible: true,
            zooms: [2, 22]
          });
          pulseLines.setSource(pulseSource);
          loca.add(pulseLines);
          loca.animate.start();
        } else if (typeof pulseSource.setData === 'function') {
          pulseSource.setData(geojson);
        } else {
          pulseSource = new Loca.GeoJSONSource({ data: geojson });
          pulseLines.setSource(pulseSource);
        }
        pulseLines.setStyle({
          altitude: 0,
          lineWidth: lineWidthOf,
          headColor: headColorOf,
          trailColor: trailColorOf,
          interval: 0.45,
          duration: 3200
        });
        if (features.length) {
          if (typeof pulseLines.show === 'function') pulseLines.show();
        } else if (typeof pulseLines.hide === 'function') {
          pulseLines.hide();
        }
      }

      // 有 id 才能跳到行程详情：自己的行程用本地 id，他人主页的公开行程用
      // 票据 id，由 Flutter 那侧按来源决定打开哪一种详情页。线路与车站共用
      // 同一种行。
      const appendEntryRow = (list, entry, colored) => {
        const row = document.createElement('div');
        const canOpen = activeTripLinks &&
          (entry.tripId != null || entry.ticketId != null);
        row.className = canOpen ? 'route-popup-row is-link' : 'route-popup-row';
        const train = document.createElement('strong');
        train.textContent = entry.trainNumber || '未填写车次';
        const date = document.createElement('span');
        date.textContent = entry.departureDate;
        if (colored) {
          date.style.color = directionColor(entry.direction);
          train.style.color = directionColor(entry.direction);
        }
        row.append(train, date);
        if (canOpen) {
          row.tabIndex = 0;
          const hint = document.createElement('span');
          hint.className = 'open-hint';
          hint.textContent = '›';
          row.append(hint);
          const openTrip = () => postToHost({
            type: 'openTrip',
            tripId: entry.tripId,
            ticketId: entry.ticketId
          });
          row.addEventListener('click', (clickEvent) => {
            clickEvent.stopPropagation();
            openTrip();
          });
          row.addEventListener('keydown', (keyEvent) => {
            if (keyEvent.key === 'Enter' || keyEvent.key === ' ') {
              keyEvent.preventDefault();
              openTrip();
            }
          });
        }
        list.append(row);
      };

      // Loca renders the animated line but does not expose a consistent hit
      // target across WebView platforms. Add a transparent, wider AMap
      // polyline for reliable click handling.
      //
      // 单趟行程的详情地图不需要从线上点出车次（tripLinks 为假），只保留这些
      // 透明命中线给 fitView 用，不再挂弹窗。
      hitLines = routes.flatMap((route) => routeLines(route).map((line) => {
        const hitLine = new AMap.Polyline({
          path: line.coordinates,
          strokeColor: '#000000',
          // 完全透明时部分渲染器不会把它当作可点击图形；留一点点透明度，
          // 肉眼看不出，但点击一定能命中。
          strokeOpacity: 0.01,
          strokeWeight: 16,
          lineJoin: 'round',
          lineCap: 'round',
          zIndex: 12,
          bubble: false,
          cursor: activeTripLinks ? 'pointer' : 'default'
        });
        const openRoutePopup = (event) => {
          const content = document.createElement('div');
          content.className = 'route-popup';
          const lineName = (route.lineName || '').trim();
          if (lineName || route.entries.length) {
            const summary = document.createElement('div');
            summary.className = 'route-popup-summary';
            if (lineName) {
              const line = document.createElement('strong');
              line.className = 'route-popup-line';
              line.textContent = lineName;
              bindEntityLink(line, 'route', lineName);
              summary.append(line);
            }
            if (route.entries.length) {
              const count = document.createElement('span');
              count.textContent = route.entries.length + ' 次经过';
              summary.append(count);
            }
            content.append(summary);
          }
          const list = document.createElement('div');
          list.className = 'route-popup-list';
          route.entries.forEach((entry) => appendEntryRow(list, entry, true));
          list.addEventListener('wheel', (wheelEvent) => wheelEvent.stopPropagation(), { passive: true });
          if (!route.entries.length) list.textContent = '未填写车次';
          content.append(list);
          new AMap.InfoWindow({
            isCustom: true,
            autoMove: true,
            closeWhenClickMap: true,
            content,
            offset: new AMap.Pixel(0, -8)
          }).open(map, event.lnglat);
        };
        if (activeTripLinks) hitLine.on('click', openRoutePopup);
        return hitLine;
      }));
      if (hitLines.length) map.add(hitLines);

      ${showStationMarkers ? '''if (activeShowStationMarkers && endpoints.length) {
      const endpointMaxVisits = endpoints.reduce(
        (max, endpoint) => Math.max(max, Number(endpoint.visits) || 1), 1);
      // 车站圆点沿用动画地图的外观，直径随「始发/终到」次数按对数增长，
      // 并夹在固定上下限内。站名不常显，点击圆点才弹出来。
      const stationSize = (visits) => {
        const value = Math.max(1, Number(visits) || 1);
        const maxValue = Math.max(1, endpointMaxVisits);
        const minSize = 10;
        const maxSize = 14;
        if (maxValue <= 1) return minSize;
        const ratio = Math.log(value) / Math.log(maxValue);
        return Math.min(maxSize, Math.max(minSize, minSize + (maxSize - minSize) * ratio));
      };
      const positionsEqual = (a, b) => Array.isArray(a) && Array.isArray(b) &&
        Math.abs(a[0] - b[0]) < 0.000001 && Math.abs(a[1] - b[1]) < 0.000001;
      // 圆点颜色跟着经过这个站的线路走；按线路着色关闭时退回中性的强调色。
      const lineColorAt = (position) => {
        for (const route of routes) {
          if (!route.color) continue;
          if (positionsEqual(route.fromPosition, position) ||
              positionsEqual(route.toPosition, position)) {
            return route.color;
          }
        }
        return null;
      };
      stationMarkers = endpoints.map((endpoint) => {
        const color = lineColorAt(endpoint.position) ||
          (activeDarkMode ? '#ECFFB1' : '#7A4B00');
        const size = stationSize(endpoint.visits);
        const hit = document.createElement('span');
        hit.className = 'map-station-hit';
        const dot = document.createElement('span');
        dot.className = 'map-station-dot';
        dot.style.width = size + 'px';
        dot.style.height = size + 'px';
        dot.style.setProperty('--dot', color);
        const core = document.createElement('span');
        core.className = 'map-station-dot-core';
        dot.append(core);
        hit.append(dot);
        const marker = new AMap.Marker({
          position: new AMap.LngLat(endpoint.position[0], endpoint.position[1]),
          content: hit,
          anchor: 'center',
          zIndex: 20,
          bubble: false
        });
        marker.on('click', () => {
          const content = document.createElement('div');
          content.className = 'route-popup';
          const head = document.createElement('div');
          head.className = 'station-popup-head';
          const name = document.createElement('strong');
          name.className = 'station-popup-name';
          name.textContent = endpoint.station;
          bindEntityLink(name, 'station', endpoint.station);
          const count = document.createElement('span');
          count.textContent = (endpoint.entries ? endpoint.entries.length : 0) + ' 次经过';
          head.append(name, count);
          content.append(head);
          const list = document.createElement('div');
          list.className = 'route-popup-list';
          const entries = endpoint.entries || [];
          entries.forEach((entry) => appendEntryRow(list, entry, false));
          if (!entries.length) list.textContent = '未填写车次';
          list.addEventListener('wheel', (wheelEvent) => wheelEvent.stopPropagation(), { passive: true });
          content.append(list);
          new AMap.InfoWindow({
            isCustom: true,
            autoMove: true,
            closeWhenClickMap: true,
            content: content,
            offset: new AMap.Pixel(0, -8)
          }).open(map, endpoint.position);
        });
        return marker;
      });
      if (stationMarkers.length) map.add(stationMarkers);
      }''' : ''}
    };

    // 默认视角要装得下整条轨迹。内嵌 WebView 在脚本刚执行时容器可能还没
    // 拿到最终尺寸，setFitView 会按错误视口计算缩放，所以布局完成后再套一次；
    // 窗口宽度变化时也重新套。软键盘开合只改变高度，不能借此重新取景缩放。
    let fitWidth = 0;
    let fitSettled = false;
    const fitRoute = (force) => {
      if (!hitLines.length) return;
      const width = document.documentElement.clientWidth;
      if (!force && fitSettled && width === fitWidth) return;
      fitWidth = width;
      map.setFitView(hitLines, false, activeFitPadding);
    };
    const applyDocumentTheme = () => {
      document.documentElement.style.background = activeBackgroundColor;
      document.body.style.background = activeBackgroundColor;
      const mapElement = document.getElementById('map');
      if (mapElement) mapElement.style.background = activeBackgroundColor;
      const legendElement = document.querySelector('.map-legend');
      if (legendElement) {
        legendElement.style.background = activeDarkMode
          ? 'rgba(10,16,22,.74)'
          : 'rgba(255,255,255,.9)';
        legendElement.style.color = activeDarkMode
          ? '#FFF'
          : 'rgba(10,16,22,.78)';
        legendElement.querySelectorAll('.map-legend-sample').forEach((sample) => {
          sample.style.background = activeDarkMode ? '#ECFFB1' : '#7A4B00';
        });
      }
    };
    const configureControls = () => {
      if (!map) return;
      try {
        map.removeControl(scaleControl);
        map.removeControl(toolbarControl);
      } catch (error) {
        console.error(error);
      }
      scaleControl = activeHasPlaybackBar
        ? new AMap.Scale({ position: 'LB', offset: [15, 130 + activePlaybackBottomInset] })
        : new AMap.Scale();
      toolbarControl = activeHasPlaybackBar
        ? new AMap.ToolBar({ position: 'RB', offset: [15, 130 + activePlaybackBottomInset] })
        : new AMap.ToolBar({ position: 'RB' });
      map.addControl(scaleControl);
      map.addControl(toolbarControl);
    };
    const createMap = () => new AMap.Map('map', {
      zoom: 4.5,
      center: [104.2, 35.7],
      showLabel: activeShowLabel,
      features: activeFeatures,
      isHotspot: false,
      viewMode: '2D',
      resizeEnable: true,
      zoomEnable: true,
      scrollWheel: true,
      touchZoomCenter: 1,
      mapStyle: activeDarkMode
        ? 'amap://styles/dark'
        : 'amap://styles/whitesmoke'
    });
    const bindMapStatus = () => {
      map.on('complete', applyLabelStatus);
      setTimeout(applyLabelStatus, 600);
    };
    // 宿主只改地图状态时走这里：底图配置没变就不动地图实例，只更新设置
    // 并重画覆盖物；底图样式、要素或主题变了就只重建地图对象，不重载页面。
    window.TripMapApplyState = (payload) => {
      if (!payload || !Array.isArray(payload.routes)) return;
      const options = payload.options || {};
      const nextRoutes = hydrateRoutes(payload.routes);
      const nextEndpoints = hydrateEndpoints(
        Array.isArray(payload.endpoints) ? payload.endpoints : []);
      const nextDark = options.darkMode === undefined
        ? activeDarkMode
        : Boolean(options.darkMode);
      const nextFeatures = Array.isArray(options.features)
        ? options.features
        : activeFeatures;
      const nextShowLabel = options.showLabel === undefined
        ? activeShowLabel
        : Boolean(options.showLabel);
      const nextColorByRoute = options.colorByRoute === undefined
        ? activeColorByRoute
        : Boolean(options.colorByRoute);
      const nextTripLinks = options.tripLinks === undefined
        ? activeTripLinks
        : Boolean(options.tripLinks);
      const nextEntityLinks = options.entityLinks === undefined
        ? activeEntityLinks
        : Boolean(options.entityLinks);
      const nextShowLegend = options.showLegend === undefined
        ? activeShowLegend
        : Boolean(options.showLegend);
      const nextShowStationMarkers = options.showStationMarkers === undefined
        ? activeShowStationMarkers
        : Boolean(options.showStationMarkers);
      const nextPlaybackBottomInset = options.playbackBottomInset === undefined
        ? activePlaybackBottomInset
        : Number(options.playbackBottomInset) || 0;
      const nextHasPlaybackBar = options.hasPlaybackBar === undefined
        ? activeHasPlaybackBar
        : Boolean(options.hasPlaybackBar);
      const nextBackground = options.backgroundColor === undefined
        ? activeBackgroundColor
        : String(options.backgroundColor);
      const needsNewMap = nextDark !== activeDarkMode ||
        JSON.stringify(nextFeatures) !== JSON.stringify(activeFeatures) ||
        nextShowLabel !== activeShowLabel;
      activeColorByRoute = nextColorByRoute;
      activeTripLinks = nextTripLinks;
      activeEntityLinks = nextEntityLinks;
      activeShowLegend = nextShowLegend;
      activeShowStationMarkers = nextShowStationMarkers;
      activeBackgroundColor = nextBackground;
      if (Array.isArray(options.fitPadding)) activeFitPadding = options.fitPadding;
      const controlsChanged = nextHasPlaybackBar !== activeHasPlaybackBar ||
        nextPlaybackBottomInset !== activePlaybackBottomInset;
      activeHasPlaybackBar = nextHasPlaybackBar;
      activePlaybackBottomInset = nextPlaybackBottomInset;
      const pbElement = document.getElementById('pb');
      if (pbElement) {
        pbElement.style.bottom = (12 + activePlaybackBottomInset) + 'px';
      }
      applyDocumentTheme();
      if (needsNewMap) {
        if (typeof window.TripMapBeforeMapRebuild === 'function') {
          try {
            window.TripMapBeforeMapRebuild();
          } catch (error) {
            console.error(error);
          }
        }
        disposeLoca();
        routePolylines.length = 0;
        hitLines = [];
        stationMarkers = [];
        try {
          map.destroy();
        } catch (error) {
          console.error(error);
        }
        activeDarkMode = nextDark;
        activeFeatures = nextFeatures;
        activeShowLabel = nextShowLabel;
        map = createMap();
        configureControls();
        bindMapStatus();
      } else if (controlsChanged) {
        configureControls();
      }
      drawOverlays(nextRoutes, nextEndpoints);
      if (typeof window.TripMapApplyAnimation === 'function') {
        window.TripMapApplyAnimation(payload);
      }
      fitRoute(true);
    };
    applyDocumentTheme();
    drawOverlays(routes, endpoints);
    fitRoute();
    setTimeout(() => {
      fitRoute();
      fitSettled = true;
    }, 200);
    window.addEventListener('resize', () => fitRoute());
$playbackScript    postToHost({ type: 'ready' });
    }).catch((error) => {
      console.error(error);
    });
  </script>
</body>
</html>''';
}

/// 地图播放条与列车动画的脚本。
///
/// 单独放在函数里，是为了在 [buildAmapHtml] 的 HTML 模板里只插一个变量；不传
/// 动画时整段不生成，全量地图的脚本保持原样。脚本里不使用模板字符串、正则
/// 字面量和 `$`，方便 Dart 插值，也兼容测试里的括号配平器。
String _buildAnimationScript(
  String animationJson,
  bool playback, {
  int playbackBottomInset = 0,
  String fitPaddingExpression = '[48, 48, 48, 48]',
}) => '''

    const animation = $animationJson;
    // 静态地图沿用同一份站点数据，但不要播放器：不建列车图标、不起帧循环。
    const playbackEnabled = $playback;
    const camFitPadding = $fitPaddingExpression;
    // 线路、时刻或设置变化时只重装这一层动画，地图对象与底图不重建。
    const installAnimation = (animation, playbackEnabled, camFitPadding, playbackBottomInset) => {
    const view = animation.view || {};
    const stops = animation.stops;
    const moves = animation.moves;
    const departureMs = animation.departure;
    const arrivalMs = animation.arrival;
    const offsetMs = animation.utcOffsetMinutes * 60000;
    // 直接用毫秒时间戳按浏览器时区格式化会差几个小时：行程里的 DateTime 可能带
    // 时区也可能不带。统一用「时间戳 + 行程时区偏移」再读 UTC 字段，得到 App 里
    // 显示的墙上时间。
    const pad2 = (value) => (value < 10 ? '0' : '') + value;
    const clockText = (value) => {
      const date = new Date(value + offsetMs);
      return pad2(date.getUTCHours()) + ':' + pad2(date.getUTCMinutes());
    };
    const dateText = (value) => {
      const date = new Date(value + offsetMs);
      return pad2(date.getUTCMonth() + 1) + '-' + pad2(date.getUTCDate());
    };
    const stopDeparture = (stop) => stop.departure != null ? stop.departure : stop.time;
    const stopArrival = (stop) => stop.arrival != null ? stop.arrival : stop.time;
    const ICON_PLAY = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M8 5.5v13l11-6.5z"/></svg>';
    const ICON_PAUSE = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 5h4v14H7zM13 5h4v14h-4z"/></svg>';
    const ICON_REPLAY = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 5a7 7 0 1 1-7 7h2a5 5 0 1 0 5-5v3L7 6l5-4z"/></svg>';

    if (stops.length > 1 && moves.length) {
      const cleanups = [];
      let disposed = false;
      let animationFrameId = 0;
      let playing = false;
      let announceElement = null;
      let announceStop = null;
      let announceTimer = 0;
      let traveled = [];
      let trainMarker = null;
      let trainArrow = null;
      let trainCore = null;
      const animationMarkers = [];
      const after = (callback, delay) => {
        const id = setTimeout(() => {
          if (disposed) return;
          callback();
        }, delay);
        cleanups.push(() => clearTimeout(id));
        return id;
      };
      const onWindow = (event, handler) => {
        window.addEventListener(event, handler);
        cleanups.push(() => window.removeEventListener(event, handler));
      };
      const onMap = (event, handler) => {
        map.on(event, handler);
        cleanups.push(() => {
          try {
            map.off(event, handler);
          } catch (error) {
            console.error(error);
          }
        });
      };
      const pb = document.getElementById('pb');
      const pbToggle = document.getElementById('pb-toggle');
      const pbClock = document.getElementById('pb-clock');
      const pbDate = document.getElementById('pb-date');
      const pbSource = document.getElementById('pb-source');
      const pbStatus = document.getElementById('pb-status');
      const pbRange = document.getElementById('pb-range');
      const pbPercent = document.getElementById('pb-percent');
      const pbFrom = document.getElementById('pb-from');
      const pbTo = document.getElementById('pb-to');
      const pbSpeed = document.getElementById('pb-speed');

      const toRadians = (value) => value * Math.PI / 180;
      const distanceKm = (from, to) => {
        const dLat = toRadians(to[1] - from[1]);
        const dLng = toRadians(to[0] - from[0]);
        const lat1 = toRadians(from[1]);
        const lat2 = toRadians(to[1]);
        const h = Math.sin(dLat / 2) * Math.sin(dLat / 2) +
          Math.cos(lat1) * Math.cos(lat2) * Math.sin(dLng / 2) * Math.sin(dLng / 2);
        return 2 * 6371.0088 * Math.asin(Math.min(1, Math.sqrt(h)));
      };
      // 折线按累计里程切片：进度用里程比例而不是点数比例，站间距离长短不一时
      // 列车才不会忽快忽慢。
      moves.forEach((move) => {
        move.cumulative = [0];
        move.length = 0;
        for (let index = 1; index < move.path.length; index++) {
          move.length += distanceKm(move.path[index - 1], move.path[index]);
          move.cumulative.push(move.length);
        }
        if (move.length <= 0) move.length = 0.001;
      });

      // 进度条轨道按线路分段：每段覆盖「本段的发车时刻～下一段的发车时刻」，
      // 站停时间归上一条线。分段用硬边界的渐变画，滑块本身不分段。
      const totalMs = Math.max(1, arrivalMs - departureMs);
      const trackStops = [];
      moves.forEach((move, index) => {
        const from = index === 0
          ? 0
          : Math.max(0, (move.start - departureMs) / totalMs);
        const to = index === moves.length - 1
          ? 1
          : Math.min(1, (moves[index + 1].start - departureMs) / totalMs);
        trackStops.push(
          move.color + ' ' + (from * 100).toFixed(2) + '%',
          move.color + ' ' + (to * 100).toFixed(2) + '%'
        );
      });
      pbRange.style.setProperty(
        '--track',
        'linear-gradient(to right, ' + trackStops.join(', ') + ')'
      );

      const slicePath = (move, distance) => {
        if (distance <= 0 || !move.path.length) return [];
        const last = move.path.length - 1;
        // 累计里程可能比被下限夹过的 move.length 略小（极短区间），走到头就
        // 直接返回整段，别让后面的插值外推出去。
        if (last === 0 || distance >= move.cumulative[last]) return move.path.slice();
        // 累计里程单调递增：二分定位所在段，长区间不再从起点逐点扫一遍。
        let low = 1;
        let high = last;
        while (low < high) {
          const mid = (low + high) >> 1;
          if (move.cumulative[mid] <= distance) low = mid + 1;
          else high = mid;
        }
        const index = low;
        const path = move.path.slice(0, index);
        const segment = move.cumulative[index] - move.cumulative[index - 1];
        const ratio = segment > 0 ? (distance - move.cumulative[index - 1]) / segment : 0;
        path.push([
          move.path[index - 1][0] + (move.path[index][0] - move.path[index - 1][0]) * ratio,
          move.path[index - 1][1] + (move.path[index][1] - move.path[index - 1][1]) * ratio
        ]);
        return path;
      };
      // 每帧跟随只需要当前位置这一个点：直接二分插值，不构造整段前缀数组。
      const pointAt = (move, distance) => {
        if (!move.path.length) return null;
        const last = move.path.length - 1;
        if (distance <= 0 || last === 0) return move.path[0];
        if (distance >= move.cumulative[last]) return move.path[last];
        let low = 1;
        let high = last;
        while (low < high) {
          const mid = (low + high) >> 1;
          if (move.cumulative[mid] <= distance) low = mid + 1;
          else high = mid;
        }
        const index = low;
        const segment = move.cumulative[index] - move.cumulative[index - 1];
        const ratio = segment > 0 ? (distance - move.cumulative[index - 1]) / segment : 0;
        return [
          move.path[index - 1][0] + (move.path[index][0] - move.path[index - 1][0]) * ratio,
          move.path[index - 1][1] + (move.path[index][1] - move.path[index - 1][1]) * ratio
        ];
      };
      const bearingAt = (move, distance) => {
        if (move.path.length < 2) return 0;
        let low = 1;
        let high = move.path.length - 1;
        while (low < high) {
          const mid = (low + high) >> 1;
          if (move.cumulative[mid] < distance && mid < move.path.length - 1) low = mid + 1;
          else high = mid;
        }
        const index = low;
        const from = move.path[index - 1];
        const to = move.path[index];
        const dLat = toRadians(to[1] - from[1]);
        const dLng = toRadians(to[0] - from[0]);
        const lat = toRadians((from[1] + to[1]) / 2);
        return Math.atan2(dLng * Math.cos(lat), dLat) * 180 / Math.PI;
      };

      const findState = (timeMs) => {
        const start = {
          move: -1,
          stop: 0,
          phase: 'start',
          position: stops[0].position,
          distance: 0,
          angle: bearingAt(moves[0], 0)
        };
        if (timeMs <= departureMs) return start;
        // 已经发车的那一段：取 start 不晚于当前时刻的最后一段。停站跨过下一段
        // 发车时刻时（Dart 侧把这段起点夹到了前一段的终点），当前时刻可能同时
        // 晚于两段的 end。
        let index = -1;
        for (let cursor = 0; cursor < moves.length; cursor++) {
          if (timeMs >= moves[cursor].start) index = cursor;
          else break;
        }
        if (index < 0) return start;
        while (index < moves.length - 1 && timeMs >= moves[index + 1].start) index++;
        const move = moves[index];
        // 这一段自己的到点：不依赖下一段起点，否则列车的「位置」会留在上一站，
        // 而轨迹按里程照样把这一段整段画满——停站后面就多出一截残留。
        if (timeMs >= move.end) {
          return {
            move: index,
            stop: move.to,
            phase: index === moves.length - 1 ? 'end' : 'dwell',
            position: stops[move.to].position,
            distance: move.length,
            // 停站时朝向下一段的走向（终到时保持最后一段的走向），
            // 别把箭头拨回正北——那会像箭头和圆点错开了。
            angle: index < moves.length - 1
              ? bearingAt(moves[index + 1], 0)
              : bearingAt(move, move.length)
          };
        }
        const ratio = Math.max(0, Math.min(1, (timeMs - move.start) / Math.max(1, move.end - move.start)));
        const distance = move.length * ratio;
        return {
          move: index,
          stop: move.to,
          phase: 'run',
          position: pointAt(move, distance),
          distance: distance,
          angle: bearingAt(move, distance)
        };
      };
      const colorOf = (state) => {
        if (state.move < 0) return moves[0].color;
        if (state.phase === 'dwell' && state.move + 1 < moves.length) {
          return moves[state.move + 1].color;
        }
        return moves[state.move].color;
      };

      // 静态地图只要站点：底图压暗、轨迹覆盖层和列车图标都归播放器管。
      if (playbackEnabled) {
      // 底图折线压暗，已走过的一段再用高饱和的同色实线盖上去。
      routePolylines.forEach((line) => line.setOptions({ strokeOpacity: 0.32 }));
      // 已走过的折线一开始不入图。高德 2.0 的 Polyline#setPath 只认合法的点列，
      // 传空数组会走 error 分支、保留旧几何——往回拖时那截线就一直留在图上。
      // 所以「没走过」只能靠把折线从地图上摘掉来表达，见 applyDrawn。
      traveled = moves.map((move) => {
        const casing = new AMap.Polyline({
          strokeColor: '#FFFFFF',
          strokeOpacity: 0.38,
          strokeWeight: 7,
          lineJoin: 'round',
          lineCap: 'round',
          zIndex: 14,
          bubble: false
        });
        const line = new AMap.Polyline({
          strokeColor: move.color,
          strokeOpacity: 1,
          strokeWeight: 4,
          lineJoin: 'round',
          lineCap: 'round',
          zIndex: 15,
          bubble: false
        });
        return {
          casing: casing,
          line: line,
          drawn: -1,
          drawnDistance: -1,
          shown: false
        };
      });

      const trainElement = document.createElement('div');
      trainElement.className = 'pb-train';
      trainArrow = document.createElement('span');
      trainArrow.className = 'pb-train-arrow';
      trainCore = document.createElement('span');
      trainCore.className = 'pb-train-core';
      trainElement.append(trainArrow, trainCore);
      trainMarker = new AMap.Marker({
        position: stops[0].position,
        content: trainElement,
        anchor: 'center',
        zIndex: 30,
        bubble: false
      });
      map.add(trainMarker);
      }

      const stationPopup = (stop, index) => {
        const content = document.createElement('div');
        content.className = 'pb-station-popup';
        const name = document.createElement('strong');
        name.textContent = stop.name;
        content.append(name);
        const detail = document.createElement('span');
        if (stop.kind === 'pass') {
          detail.textContent = '通过 ' + clockText(stop.time);
        } else {
          const parts = [];
          if (stop.arrival != null) parts.push(clockText(stop.arrival) + ' 到');
          if (stop.departure != null) parts.push(clockText(stop.departure) + ' 发');
          if (!parts.length) parts.push(clockText(stop.time));
          detail.textContent = parts.join(' · ');
        }
        if (stop.estimated) detail.textContent += '（估算）';
        content.append(detail);
        // 点击弹窗里也写一遍站点类型：触屏设备没有悬停，冒泡提示看不到。
        const kind = document.createElement('em');
        kind.textContent = stationType(stop, index);
        content.append(kind);
        const lineText = lineChangeText(index) || stop.line;
        if (lineText) {
          const line = document.createElement('em');
          line.textContent = lineText;
          content.append(line);
        }
        return content;
      };
      // 中途换了线路：进站走的是上一条线、出站走的是下一条。线路名缺失时
      // 不当作换线，免得把「没记线路」误报成换线。
      const lineChangeAt = (index) => {
        if (index <= 0 || index >= moves.length) return false;
        const before = moves[index - 1].line;
        const after = moves[index].line;
        return Boolean(before && after && before !== after);
      };
      // 换线站直接写明「上一条线 → 下一条线」，光说「换线」看不出换了哪条。
      const lineChangeText = (index) =>
        lineChangeAt(index)
          ? moves[index - 1].line + ' → ' + moves[index].line
          : '';
      // 悬停冒泡与点击弹窗共用一句话：通过站 / 停靠站，并标出换线。
      const stationType = (stop, index) => {
        const tags = [stop.kind === 'pass' ? '通过站' : '停靠站'];
        if (lineChangeAt(index)) tags.push('换线');
        return tags.join(' · ');
      };
      // 站点圆点与简图保持一致：办客站白底彩环加中心点，通过站更小的空心圈；
      // 起终点额外挂站名标签，中间站靠点击弹窗，免得地图上文字挤成一片。
      // 外层留一圈透明命中区，小圆点才好悬停出冒泡。
      const stationDot = (color, isPass, tipTitle, tipLine) => {
        const hit = document.createElement('span');
        hit.className = 'pb-station-hit';
        const dot = document.createElement('span');
        dot.className = isPass ? 'pb-station-dot is-pass' : 'pb-station-dot';
        if (color) dot.style.setProperty('--dot', color);
        if (!isPass) {
          const core = document.createElement('span');
          core.className = 'pb-station-dot-core';
          dot.append(core);
        }
        hit.append(dot);
        if (tipTitle) {
          const bubble = document.createElement('span');
          bubble.className = 'pb-station-tip';
          const title = document.createElement('span');
          title.textContent = tipTitle;
          bubble.append(title);
          if (tipLine) {
            const line = document.createElement('span');
            line.className = 'pb-station-tip-line';
            line.textContent = tipLine;
            bubble.append(line);
          }
          hit.append(bubble);
        }
        return hit;
      };
      const colorAtStop = (index) =>
        moves[Math.max(0, Math.min(index - 1, moves.length - 1))].color;
      const stopLabel = (name) => {
        const label = document.createElement('span');
        label.textContent = name;
        return label.outerHTML;
      };
      stops.forEach((stop, index) => {
        const endpoint = index === 0 || index === stops.length - 1;
        const isPass = stop.kind === 'pass';
        // 接算站（换线站）沿用现有的换线判定：只有进出站走了不同线路才算，
        // 不会把线路上任何一个交汇站都当成接算站。接算站始终保留。
        const junction = lineChangeAt(index);
        // 隐藏不停靠站：通过站的标记整颗摘掉，端点与接算站留着。
        // 只影响标记，轨道折线、时间轴与站点数据都不变。
        const hidden = !endpoint && isPass &&
          view.nonStopDisplay === 'hidden' &&
          !junction;
        if (hidden) return;
        const content = stationDot(
          colorAtStop(index),
          isPass,
          stationType(stop, index),
          lineChangeText(index)
        );
        const options = {
          position: stop.position,
          content: content,
          anchor: 'center',
          zIndex: 18,
          bubble: false
        };
        if (endpoint) {
          options.label = {
            content: stopLabel(stop.name),
            direction: 'right',
            offset: new AMap.Pixel(10, 0)
          };
        }
        const marker = new AMap.Marker(options);
        // 自定义内容上的 DOM 悬停会被高德吃掉，冒泡只能靠 marker 事件开关。
        const tip = content.querySelector('.pb-station-tip');
        if (tip) {
          marker.on('mouseover', () => tip.classList.add('is-visible'));
          marker.on('mouseout', () => tip.classList.remove('is-visible'));
        }
        marker.on('click', () => {
          new AMap.InfoWindow({
            isCustom: true,
            closeWhenClickMap: true,
            autoMove: true,
            offset: new AMap.Pixel(0, -10),
            content: stationPopup(stop, index)
          }).open(map, stop.position);
        });
        animationMarkers.push(marker);
      });
      if (animationMarkers.length) map.add(animationMarkers);

      if (playbackEnabled) {
      // ---- 摄像机：自动缩放 + 跟随列车 ----
      // 倍率就是画面上真正的放大倍数：地图级别 +1 即比例翻倍，换算成级别就是
      // log2(倍率)。初始倍率以「整条行程铺满可见区域」为 1x；到站倍率在初始
      // 视角上再乘一次。两级都按 log2 如实换算，不再额外乘增益——设置里写
      // 2x，画面就是 2 倍，不会出现「填 1.8 实际 3.6」这种对不上的比例。
      const camScale = (mult) => {
        const value = Number(mult);
        return Number.isFinite(value) && value > 0 ? value : 1;
      };
      // 地图 API 返回的坐标是 LngLat 对象，路径点却是 [lng, lat] 数组。插值时
      // 统一成数组，别依赖 LngLat 能不能按下标取值——取不到就是 NaN，镜头会
      // 停在原地不动（表现为「跟随没生效」）。
      const camToPoint = (value) => {
        if (!value) return null;
        if (typeof value.getLng === 'function') {
          return [value.getLng(), value.getLat()];
        }
        if (typeof value.lng === 'number' && typeof value.lat === 'number') {
          return [value.lng, value.lat];
        }
        return [value[0], value[1]];
      };
      const camZoomLevels = (mult) => Math.log(camScale(mult)) / Math.LN2;
      const CAM_MAX_ZOOM = 17.5;
      // 到站视角的可见高度上限（km）。倍率是相对「铺满整条行程」的：长行程
      // 算出来的到站视角会宽到一百多公里、看不出站（1974km 的行程大约是
      // 166km）；按站类型各夹一个上限，同一类站在长短行程里都是同一个尺度，
      // 短行程的倍率更近时仍以倍率优先。下限防止超短行程贴到街道级。
      const CAM_STOP_SPAN_KM = 30;
      const CAM_TERMINAL_SPAN_KM = 18;
      const CAM_JUNCTION_SPAN_KM = 22;
      const CAM_MIN_SPAN_KM = 4;
      // 连续停站 / 连续换线时，两次放大之间至少间隔这么久（真实毫秒）。
      const CAM_COOLDOWN_MS = Math.max(0, Number(view.cooldownMs) || 0);
      // 播放条压在画布底部：镜头要对准「去掉播放条之后」的可见区域，否则
      // 居中的列车图标正好被播放条盖住。播放条高度只有运行起来才量得准
      // （字号、平台换行都会影响），量完要按实测值重新套一次 fitView。
      let camPadBottom = 0;
      const camMeasurePad = () => {
        // 底部面板会盖住地图下沿，播放条本身也抬到了面板上方，两段都要扣掉。
        camPadBottom = playbackBottomInset +
          (pb.offsetHeight ? pb.offsetHeight + 16 : 0);
      };
      camMeasurePad();
      after(camMeasurePad, 400);
      onWindow('resize', camMeasurePad);
      const camSize = () => {
        const element = document.getElementById('map');
        return { width: element.clientWidth, height: element.clientHeight };
      };
      // 「可见高度为 spanKm 公里」对应的地图级别。按播放条以上的可见高度和
      // 当前纬度换算（Web 墨卡托：每像素 156543.03392 * cos(lat) / 2^级别 米）。
      const camSpanLevel = (spanKm) => {
        const size = camSize();
        const center = camToPoint(map.getCenter());
        const lat = center ? center[1] : 0;
        const visibleHeight = Math.max(120, size.height - camPadBottom);
        return Math.log2(
          156543.03392 * Math.cos(lat * Math.PI / 180) * visibleHeight / (spanKm * 1000)
        );
      };
      // 可见区域中心的地理点：地图底部被播放条盖住，真正的画面中心要往上抬。
      const camVisibleCenter = () => {
        const size = camSize();
        return camToPoint(map.containerToLngLat(
          new AMap.Pixel(size.width / 2, (size.height - camPadBottom) / 2)
        ));
      };
      // 把地理点放到可见区域正中间所需的镜头中心。缩放从当前级别变到 next
      // 时，目标点相对镜头中心的像素距离会乘上 2 的 (next-cur) 次方，所以先
      // 按当前投影量出偏移、再折算回缩放后的偏移，一次 setZoomAndCenter 就能
      // 同时完成跟随与缩放，不必中途 setCenter 打断正在跑的缩放。
      const camLift = (point, nextZoom) => {
        const anchor = camToPoint(point);
        if (!camPadBottom) return anchor;
        const current = map.getZoom();
        const scale = Math.pow(2, (nextZoom == null ? current : nextZoom) - current);
        const pixel = map.lngLatToContainer(anchor);
        // 返回 LngLat 对象给 setCenter/setZoomAndCenter 用（和改动前一致），
        // 只有参与插值的锚点才需要数组。
        return map.containerToLngLat(
          new AMap.Pixel(pixel.x, pixel.y + camPadBottom / 2 / scale)
        );
      };
      // 本段「每毫秒模拟时间走多少里程」，用来估算还能在放大区域里待多久。
      const camSimSpeed = (moveIndex) => {
        const index = Math.max(0, Math.min(moves.length - 1, moveIndex));
        const from = stopDeparture(stops[index]);
        const to = stopArrival(stops[index + 1]);
        const span = Math.max(1, to - from);
        return Math.max(0.000001, moves[index].length) / span;
      };
      const camDuration = () => {
        const value = Number(view.zoomDurationMs);
        return Number.isFinite(value) && value >= 100 ? value : 700;
      };
      // 基准缩放是「整条行程铺满可见区域」那一档。地图刚建出来时还是初始级别，
      // setFitView 的结果要等底图就绪才生效；就绪后按播放条的实测高度重新套一次
      // fitView，再读级别，才是真正铺满可见区域的基准。
      let camBaseZoom = map.getZoom();
      // 初始静止视角：整条线路正正好铺满可见区域（不含初始倍率）。
      let camFitZoom = camBaseZoom;
      let camReady = false;
      let camFailed = false;
      let camStarted = false;
      let camZoom = null;
      let camAnchor = null;
      let camFocus = -1;
      // 当前放大着的站、冷却期内被跳过的站、上一次放大开始的真实时刻。
      let camZoomFocus = -1;
      let camCoolFocus = -1;
      let camLastZoomAt = -Infinity;
      let camLastFrameMs = 0;
      let camUserUntil = 0;
      let camAppliedZoom = null;
      let camAppliedAnchor = null;
      // 动画地图的 fitView 目标：按线路着色的折线就是整条轨迹。没有收集到时
      // 只能沿用 Dart 侧按经验给的留白。
      const camFitTargets = routePolylines.length ? routePolylines : null;
      // 手动拖动、滚轮或触屏之后先让用户看几秒，再自动恢复跟随，免得镜头
      // 立刻把画面拽回去。
      const camTouch = () => { camUserUntil = Date.now() + 6000; };
      onMap('dragstart', camTouch);
      onMap('touchstart', camTouch);
      onMap('mousewheel', camTouch);
      const camApply = (zoom, center, anchor) => {
        camAppliedZoom = zoom;
        camAppliedAnchor = camToPoint(anchor);
        // 级别没变时只平移：纯跟随走 setCenter 最轻，也不会让渲染层以为
        // 缩放变了而去重新取瓦片。
        if (Math.abs(zoom - map.getZoom()) < 0.002) {
          map.setCenter(center);
        } else {
          map.setZoomAndCenter(zoom, center, true);
        }
      };
      // 初始静止视角：整条线路铺满可见区域。播放条压在底部，setFitView 的
      // 留白已经按实测高度扣掉了；这里再把可见区域中心的地理点固定住，
      // 缩放时线路不会被条子吃掉一截。初始倍率不在这里生效——点播放后
      // 才由 camUpdate 平滑拉到普通区间的跟随比例。
      const camApplyInitial = () => {
        const anchor = camVisibleCenter();
        camZoom = camFitZoom;
        camAnchor = null;
        camApply(camFitZoom, camLift(anchor, camFitZoom), null);
      };
      const camCalibrate = () => {
        if (camReady) return;
        try {
          camMeasurePad();
          if (camFitTargets) {
            // 立即套用，这样紧接着读到的就是铺满可见区域的级别。
            map.setFitView(camFitTargets, true, [camFitPadding[0], camPadBottom, camFitPadding[2], camFitPadding[3]]);
          }
          camFitZoom = map.getZoom();
          // 短途行程本来就贴得很近，别把基准顶到街道级别；也不让基准低于整条
          // 行程铺满时的级别，否则播放后反而会缩出去。
          camBaseZoom = Math.max(
            camFitZoom,
            Math.min(camFitZoom + camZoomLevels(view.initialZoom), CAM_MAX_ZOOM - 1)
          );
        } catch (error) {
          // 取景失败不能把跟随一起废掉：退回当前级别当基准。
          console.error(error);
          camFitZoom = map.getZoom();
          camBaseZoom = camFitZoom;
        }
        camReady = true;
        camLastFrameMs = 0;
        camAppliedZoom = null;
        if (!camStarted) {
          try {
            camApplyInitial();
          } catch (error) {
            console.error(error);
          }
        }
      };
      const camComplete = () => after(camCalibrate, 300);
      onMap('complete', camComplete);
      after(camCalibrate, 600);
      // 窗口尺寸变了会重新 setFitView，基准和初始视图都要按新视口重算一遍。
      const camResize = () => {
        if (disposed) return;
        camReady = false;
        after(camCalibrate, 320);
      };
      window.addEventListener('resize', camResize);
      cleanups.push(() => window.removeEventListener('resize', camResize));
      const camStopDistance = [];
      let camTotal = 0;
      moves.forEach((move, index) => {
        camStopDistance[index] = camTotal;
        camTotal += Math.max(0.001, move.length);
      });
      camStopDistance[stops.length - 1] = camTotal;
      // 列车已经走的里程：停站/到达时就是该站的里程，运行中按本段已走距离累加。
      const camTraveled = (state) => {
        if (state.phase === 'dwell' || state.phase === 'end') {
          return camStopDistance[Math.max(0, Math.min(stops.length - 1, state.stop))];
        }
        if (state.move < 0) return 0;
        return camStopDistance[state.move] + Math.max(0, state.distance);
      };
      // 放大区的长度按「实时秒数」折算，而不是固定里程。固定里程时，长区间
      // 在高速档下几秒就冲过上限，整趟只在最开始缩放一次；按秒数折算后，
      // 里程长短和播放倍速都不影响观感，每个站都能在到站前放大。
      const CAM_ZONE_SECONDS = 4;
      const camKmPerSecond = (moveIndex) => {
        const index = Math.max(0, Math.min(moves.length - 1, moveIndex));
        return camSimSpeed(index) * speeds[speedIndex] * 1000;
      };
      const camRadius = (index) => {
        const prev = index > 0 ? camStopDistance[index] - camStopDistance[index - 1] : Infinity;
        const next = index < stops.length - 1
          ? camStopDistance[index + 1] - camStopDistance[index]
          : Infinity;
        const gap = Math.min(prev, next);
        // 用进站那一段的速度折算：这一段走完要多久，放大区就该多长。
        const approach = index > 0 ? index - 1 : 0;
        const byTime = camKmPerSecond(approach) * CAM_ZONE_SECONDS;
        // 中间站最多占相邻区间的一半，密集站不会让镜头一直停在放大状态；
        // 始发/终到只有一侧，整段都可以当作放大区，否则列车从站心出发，
        // 可用的放大时间只剩半段，卡在门槛边上、一帧就没了。
        const share = index === 0 || index === stops.length - 1 ? 1 : 0.5;
        const byGap = Number.isFinite(gap) && gap > 0 ? gap * share : Infinity;
        return Math.max(0.5, Math.min(byTime, byGap));
      };
      const camZoomOf = (index) => {
        if (index === 0) return camScale(view.originZoom);
        if (index === stops.length - 1) return camScale(view.terminalZoom);
        // 换线站优先：既换线又停车的站按换线倍率放大，关系看得更清楚。
        if (lineChangeAt(index)) return camScale(view.junctionZoom);
        if (stops[index].kind === 'pass') return 1;
        return camScale(view.stopZoom);
      };
      // 与 camZoomOf 同序：到站视角最宽能有多远（km）。
      const camSpanCapOf = (index) => {
        if (index === 0 || index === stops.length - 1) return CAM_TERMINAL_SPAN_KM;
        if (lineChangeAt(index)) return CAM_JUNCTION_SPAN_KM;
        return CAM_STOP_SPAN_KM;
      };
      const camPriority = (index) => {
        if (lineChangeAt(index)) return 3;
        if (index === 0 || index === stops.length - 1) return 2;
        return stops[index].kind === 'pass' ? 0 : 1;
      };
      // 已经在放大某个站时，走出去 1.35 倍半径才松手：两站放大区域重叠处
      // 不会来回切换，也就不会出现一抽一抽的缩放。
      const camPickFocus = (distance) => {
        if (camFocus >= 0 &&
            Math.abs(distance - camStopDistance[camFocus]) <= camRadius(camFocus) * 1.35) {
          return camFocus;
        }
        let best = -1;
        let bestPriority = -1;
        let bestGap = Infinity;
        for (let index = 0; index < stops.length; index++) {
          if (!(camZoomOf(index) > 1)) continue;
          const gap = Math.abs(distance - camStopDistance[index]);
          if (gap > camRadius(index)) continue;
          const priority = camPriority(index);
          // 离得近的先赢，同样近才按换线 > 起终到 > 经停取舍：换线站离得远时
          // 不会抢掉脚下经停站的放大，比例才稳定。
          if (gap < bestGap || (gap === bestGap && priority > bestPriority)) {
            best = index;
            bestPriority = priority;
            bestGap = gap;
          }
        }
        return best;
      };
      const camPointAt = (distance) => {
        const target = Math.max(0, Math.min(camTotal, distance));
        let index = 0;
        while (index < moves.length - 1 && camStopDistance[index + 1] <= target) index++;
        return pointAt(moves[index], Math.max(0, target - camStopDistance[index]));
      };
      // 目标级别：在放大区域内就按该站的倍率，其余时间回到初始视角。
      const camTargetZoom = (state, distance) => {
        if (view.autoZoom !== true) return camBaseZoom;
        const focus = camPickFocus(distance);
        camFocus = focus;
        if (focus < 0) return camBaseZoom;
        // 高速档下相邻站可能只隔一两秒，刚放大就要缩回去，看着像在抽动：
        // 估算列车还能在放大区域里待多久，不够走完一次过渡就保持初始视角。
        //
        // 这里必须算「到放大区另一端边缘」的距离，而不是离最近边界的距离：
        // 后者在站心恰好取最大值、两端归零，门槛就只在贴着站的几十毫秒里
        // 成立——镜头永远来不及动，表现就是只有始发站放大过一次。
        const edge = Math.max(
          0,
          camRadius(focus) + camStopDistance[focus] - distance
        );
        const simSpeed = camSimSpeed(state.move >= 0 ? state.move : 0);
        let realMsLeft = edge / simSpeed / speeds[speedIndex];
        // 到站后会停站：停站时间也算进「还能放大多久」，否则半径略小于门槛的
        // 站在到站瞬间就会被判成要缩回去，列车一停镜头就退。run 阶段按整段
        // 停站算，停站中按剩余的停站时间算；终到（end）另走保留逻辑。
        if (state.stop === focus && state.phase !== 'end') {
          const dwellFrom = Math.max(currentMs, stopArrival(stops[focus]));
          realMsLeft += Math.max(0, stopDeparture(stops[focus]) - dwellFrom) /
            speeds[speedIndex];
        }
        // 门槛要低于放大区本身的长度，否则「够不够走完过渡」等于要求整段
        // 都能放大，短区间的站会被整个跳过。
        if (state.phase !== 'end' &&
            realMsLeft < Math.max(500, camDuration() * 0.8)) {
          return camBaseZoom;
        }
        // 连续停站/连续换线：两次放大之间至少隔这么久。冷却期内被跳过的站
        // 记下来，之后不再补放大，否则停站快结束时又会突然拉一下。
        if (focus !== camZoomFocus) {
          if (focus === camCoolFocus) return camBaseZoom;
          if (Date.now() - camLastZoomAt < CAM_COOLDOWN_MS) {
            camCoolFocus = focus;
            camZoomFocus = -1;
            return camBaseZoom;
          }
          camCoolFocus = -1;
          camZoomFocus = focus;
          camLastZoomAt = Date.now();
        }
        let target = camBaseZoom + camZoomLevels(camZoomOf(focus));
        // 长行程的倍率会宽到看不出站：按站类型把最宽可见范围夹住；短行程
        // 的倍率更近时不受影响。下限防止超短行程贴到街道级。
        target = Math.max(target, camSpanLevel(camSpanCapOf(focus)));
        target = Math.min(target, camSpanLevel(CAM_MIN_SPAN_KM));
        return Math.min(CAM_MAX_ZOOM, Math.max(camBaseZoom, target));
      };
      const camSettled = (zoom, anchor) => {
        if (camAppliedZoom == null) return false;
        if (Math.abs(zoom - camAppliedZoom) > 0.0015) return false;
        if (!anchor) return camAppliedAnchor == null;
        if (!camAppliedAnchor) return false;
        return Math.abs(anchor[0] - camAppliedAnchor[0]) < 0.000002 &&
          Math.abs(anchor[1] - camAppliedAnchor[1]) < 0.000002;
      };
      // 每帧推进一步：级别按指数逼近，跟随锚点用更短的时间常数贴住列车。
      // 目标中途变化也不会跳；缩放和平移始终是同一次写入，不会互相打断，
      // 跟随就不会再出现「停一下、跳一下」的卡顿。
      const camUpdate = (state, frameMs, animate) => {
        if (!camStarted) return;
        if (Date.now() < camUserUntil) {
          camLastFrameMs = frameMs;
          // 用户拖过地图：恢复跟随时从用户停留的位置平滑追过去，
          // 而不是直接跳回上一次的跟随锚点。
          camAnchor = null;
          return;
        }
        if (!camReady) return;
        const following = view.follow === 'centered';
        const zooming = view.autoZoom === true;
        if (!following && !zooming) return;
        if (camAppliedZoom == null) {
          // 用户操作结束、重新接管：从当前画面开始收敛，不直接跳回去。
          camZoom = map.getZoom();
          camAnchor = null;
        }
        const distance = camTraveled(state);
        const targetZoom = camTargetZoom(state, distance);
        let dt = camLastFrameMs ? frameMs - camLastFrameMs : 16;
        camLastFrameMs = frameMs;
        if (!Number.isFinite(dt) || dt <= 0) dt = 16;
        dt = Math.min(64, dt);
        if (camZoom == null) camZoom = map.getZoom();
        // 拖进度条时没有连续帧，直接对准目标；播放时按指数逼近，约一个过渡
        // 时长走完 95%。
        const zoomStep = animate ? 1 - Math.exp(-dt / Math.max(60, camDuration() / 3)) : 1;
        camZoom += (targetZoom - camZoom) * zoomStep;
        if (Math.abs(targetZoom - camZoom) < 0.004) camZoom = targetZoom;
        if (!following) {
          camAnchor = null;
          if (Math.abs(camZoom - map.getZoom()) < 0.002) return;
          camApply(camZoom, map.getCenter(), null);
          return;
        }
        const train = camPointAt(distance);
        if (camAnchor == null) camAnchor = camVisibleCenter();
        if (animate) {
          const anchorStep = 1 - Math.exp(-dt / 90);
          camAnchor = [
            camAnchor[0] + (train[0] - camAnchor[0]) * anchorStep,
            camAnchor[1] + (train[1] - camAnchor[1]) * anchorStep
          ];
        } else {
          camAnchor = [train[0], train[1]];
        }
        if (camSettled(camZoom, camAnchor)) return;
        camApply(camZoom, camLift(camAnchor, camZoom), camAnchor);
      };

      // 播放时列车经过站点的冒泡：停靠 / 通过 / 到达，换线站再补一行线路变化。
      announceElement = document.createElement('div');
      announceElement.className = 'pb-announce';
      document.body.append(announceElement);
      const placeAnnounce = () => {
        if (!announceStop) return;
        const point = map.lngLatToContainer(announceStop.position);
        announceElement.style.left = point.x + 'px';
        announceElement.style.top = (point.y - 14) + 'px';
      };
      const showAnnounce = (stop, title, lineChange) => {
        announceElement.textContent = '';
        const head = document.createElement('span');
        head.textContent = title;
        announceElement.append(head);
        if (lineChange) {
          const sub = document.createElement('span');
          sub.className = 'pb-announce-line';
          sub.textContent = lineChange;
          announceElement.append(sub);
        }
        announceStop = stop;
        placeAnnounce();
        announceElement.classList.add('is-visible');
        clearTimeout(announceTimer);
        announceTimer = setTimeout(
          () => announceElement.classList.remove('is-visible'), 2400);
      };
      const hideAnnounce = () => {
        clearTimeout(announceTimer);
        announceElement.classList.remove('is-visible');
      };
      const announceStation = (index) => {
        const stop = stops[index];
        const at = clockText(stop.arrival != null ? stop.arrival : stop.time);
        let title;
        if (index === stops.length - 1) {
          title = '到达 ' + stop.name + ' · ' + at;
        } else if (stop.kind === 'pass') {
          title = '通过 ' + stop.name + ' · ' + at;
        } else {
          // 停靠气泡与播放条状态文字保持一致：到点后面接「-停N分」，
          // 拿不到有效时长时只留到点，不编造分钟数。
          const dwell = Math.max(
            0, Math.round((stopDeparture(stop) - stopArrival(stop)) / 60000));
          title = '停靠 ' + stop.name + ' · ' + at +
            (dwell > 0 ? '-停' + dwell + '分' : '');
        }
        showAnnounce(stop, title, lineChangeText(index));
      };
      // 已经走过的最后一个站点下标：播放在两帧之间跨过站时，下标会一次跳好几格。
      const boundaryOf = (state) => {
        if (state.phase === 'dwell' || state.phase === 'end') return state.stop;
        return state.move >= 0 ? state.move : 0;
      };
      let lastBoundary = 0;

      // 第一档是真实时间：模拟时间推进 1 秒，现实也过 1 秒，再往后才是加速倍率。
      const speeds = [1, 60, 300, 900, 1800];
      const speedLabels = ['1x（1秒=1秒）', '1秒=1分', '1秒=5分', '1秒=15分', '1秒=30分'];
      let speedIndex = speeds.length - 1;
      // 默认选一个能在一分半钟左右播完的倍速，再快的用户可以自己点。
      // 1x 会让几个小时的行程按真实时间走，不参与默认档位。
      for (let index = 1; index < speeds.length; index++) {
        if ((arrivalMs - departureMs) / speeds[index] <= 90000) {
          speedIndex = index;
          break;
        }
      }
      let currentMs = departureMs;
      let lastFrameMs = 0;
      let lastPathMs = 0;

      const applyDrawn = (entry, move, distance) => {
        // 进度条四舍五入到千分之一，累计里程的取整值会来回跳一格；距离一起比，
        // 改时刻重画时表头那一点被吃掉的轨迹才不会留到下次播放。
        const rounded = Math.round(distance);
        if (entry.drawn === rounded && entry.drawnDistance === distance) return;
        entry.drawn = rounded;
        entry.drawnDistance = distance;
        if (distance <= 0) {
          if (entry.shown) {
            map.remove([entry.casing, entry.line]);
            entry.shown = false;
          }
          return;
        }
        if (!entry.shown) {
          map.add([entry.casing, entry.line]);
          entry.shown = true;
        }
        const path = distance >= move.length ? move.path : slicePath(move, distance);
        entry.casing.setPath(path);
        entry.line.setPath(path);
      };
      // 每帧都重写这些 DOM 会让播放条不停重排，动画看起来一顿一顿的；值没变就跳过。
      let lastClockText = null;
      let lastDateText = null;
      let lastPercent = -1;
      let lastSliderPos = -1;
      let lastStatusText = null;
      let lastColor = null;
      let lastTrainPosition = null;
      let lastTrainAngle = null;
      const setStatus = (text) => {
        if (text === lastStatusText) return;
        lastStatusText = text;
        pbStatus.textContent = text;
      };
      const renderStatus = (state) => {
        if (state.phase === 'end') {
          setStatus('到达 ' + stops[stops.length - 1].name + ' · ' + clockText(arrivalMs));
          return;
        }
        if (state.phase === 'start') {
          setStatus('始发 ' + stops[0].name + ' · ' + clockText(stopDeparture(stops[0])) + ' 发车');
          return;
        }
        if (state.phase === 'dwell') {
          const stop = stops[state.stop];
          const arrive = stopArrival(stop);
          const depart = stopDeparture(stop);
          const dwell = Math.max(0, Math.round((depart - arrive) / 60000));
          // 停靠统一成「停靠 站名 · 到点-停N分」：到点与停站时长一眼能读出来。
          // 没有有效的到点或时长时只保留拿得到的那部分，不编造分钟数。
          const at = stop.arrival != null ? clockText(arrive) : '';
          setStatus('停靠 ' + stop.name + (at ? ' · ' + at : '') +
            (dwell > 0 ? '-停' + dwell + '分' : ''));
          return;
        }
        const stop = stops[state.stop];
        const move = moves[state.move];
        setStatus((move.line ? move.line + ' · ' : '') + '开往 ' +
          stop.name + ' · ' + (stop.estimated ? '约 ' : '') + clockText(stopArrival(stop)) + ' 到');
      };
      const render = (timeMs, withPath) => {
        const state = findState(timeMs);
        if (withPath) {
          for (let index = 0; index < moves.length; index++) {
            let distance = 0;
            if (state.move >= 0) {
              // 已经走完、并且当前时刻没落在它这段里的区间：整段画满。越过
              // move.length 一点点，保证走「整段」分支而不经过 slicePath；
              // 还没走到的区间距离为 0，由 applyDrawn 把折线从图上摘掉。
              const passed = index < state.move ||
                (index === state.move && state.phase !== 'run');
              if (passed) {
                distance = moves[index].length + 0.001;
              } else if (index === state.move) {
                distance = state.distance;
              }
            }
            applyDrawn(traveled[index], moves[index], distance);
          }
        }
        const position = state.position;
        if (!lastTrainPosition ||
            position[0] !== lastTrainPosition[0] ||
            position[1] !== lastTrainPosition[1]) {
          lastTrainPosition = position;
          trainMarker.setPosition(position);
        }
        const color = colorOf(state);
        if (color !== lastColor) {
          lastColor = color;
          trainCore.style.background = color;
          trainArrow.style.borderBottomColor = color;
          // 滑块的圆点跟着当前线路的颜色走，和分段轨道对得上。
          pbRange.style.setProperty('--thumb', color);
        }
        if (state.angle !== lastTrainAngle) {
          lastTrainAngle = state.angle;
          trainArrow.style.transform = 'rotate(' + state.angle + 'deg)';
        }
        const clock = clockText(timeMs);
        if (clock !== lastClockText) {
          lastClockText = clock;
          pbClock.textContent = clock;
        }
        const day = dateText(timeMs);
        if (day !== lastDateText) {
          lastDateText = day;
          pbDate.textContent = day;
        }
        // 滑杆是 0–1000 的细档，文本只到整数百分比；分开判断，滑杆能连续走，
        // 百分比文字又不会每帧重排。
        const sliderPos = Math.max(0, Math.min(1000, Math.round((timeMs - departureMs) / Math.max(1, arrivalMs - departureMs) * 1000)));
        if (sliderPos !== lastSliderPos) {
          lastSliderPos = sliderPos;
          pbRange.value = String(sliderPos);
        }
        const percent = Math.round(sliderPos / 10);
        if (percent !== lastPercent) {
          lastPercent = percent;
          pbPercent.textContent = percent + '%';
        }
        renderStatus(state);
        if (!camFailed) {
          try {
            camUpdate(state, performance.now(), playing);
          } catch (error) {
            // 镜头出问题只停镜头，播放、进度条和列车图标继续走。
            camFailed = true;
            console.error(error);
          }
        }
        if (!playing) {
          pbToggle.innerHTML = timeMs >= arrivalMs ? ICON_REPLAY : ICON_PLAY;
        }
        return state;
      };

      const tick = (frameMs) => {
        if (!playing) return;
        if (!lastFrameMs) lastFrameMs = frameMs;
        // 切到后台再回来时 frameMs 会跨很大一段，限制单帧步进，避免列车瞬移。
        // 1x 走真实时间，正常帧间隔就该原样累加；上限放宽到一分钟，既保住
        // 低帧率下的时间准确度，也不会一觉醒来把几个小时的行程跳完。
        const elapsed = Math.max(0, frameMs - lastFrameMs);
        const delta = Math.min(speeds[speedIndex] <= 1 ? 60000 : 240, elapsed);
        lastFrameMs = frameMs;
        currentMs = Math.min(arrivalMs, currentMs + delta * speeds[speedIndex]);
        // 已走过折线的重绘会跨 WebView 桥替换整条几何，按 15fps 左右更新即可：
        // 列车图标仍逐帧移动，但长区间的整条 setPath 不必每帧重传。
        const drawPath = frameMs - lastPathMs >= 70;
        if (drawPath) lastPathMs = frameMs;
        const state = render(currentMs, drawPath);
        // 只有播放时才冒泡：拖进度条会一下子跨过很多站，逐站弹提示反而吵。
        const boundary = boundaryOf(state);
        if (boundary > lastBoundary) {
          announceStation(boundary);
          lastBoundary = boundary;
        }
        if (announceElement.classList.contains('is-visible')) placeAnnounce();
        if (currentMs >= arrivalMs) {
          playing = false;
          pbToggle.innerHTML = ICON_REPLAY;
          render(currentMs, true);
          return;
        }
        animationFrameId = window.requestAnimationFrame(tick);
      };
      const setPlaying = (value) => {
        if (value && currentMs >= arrivalMs) {
          currentMs = departureMs;
          lastPathMs = 0;
          camZoomFocus = -1;
          camCoolFocus = -1;
          camLastZoomAt = -Infinity;
          render(currentMs, true);
        }
        playing = value;
        lastFrameMs = 0;
        if (playing) {
          camStarted = true;
          camLastFrameMs = 0;
        }
        // 从半路开始播时，不该立刻把当前这一站再报一遍。
        lastBoundary = boundaryOf(findState(currentMs));
        if (playing) hideAnnounce();
        pbToggle.innerHTML = playing ? ICON_PAUSE : (currentMs >= arrivalMs ? ICON_REPLAY : ICON_PLAY);
        if (playing) animationFrameId = window.requestAnimationFrame(tick);
      };
      const seek = () => {
        const value = Number(pbRange.value);
        currentMs = departureMs + (arrivalMs - departureMs) * value / 1000;
        currentMs = Math.max(departureMs, Math.min(arrivalMs, currentMs));
        playing = false;
        lastFrameMs = 0;
        camStarted = true;
        camLastFrameMs = 0;
        camZoomFocus = -1;
        camCoolFocus = -1;
        camLastZoomAt = -Infinity;
        // render 会按新时刻重算每一段的里程，多出来的部分连同折线一起收回去。
        render(currentMs, true);
        lastBoundary = boundaryOf(findState(currentMs));
        hideAnnounce();
      };
      const cycleSpeed = () => {
        speedIndex = (speedIndex + 1) % speeds.length;
        pbSpeed.textContent = speedLabels[speedIndex];
      };

      // 按下就切换，不依赖完整的一次 click：内嵌 WebView 的第一次点击有时
      // 只用于聚焦、不会产生 click 事件，表现就是要按两次。同一按下的 click
      // 随后还会到达一次，跳过它；键盘（Enter/空格）没有前置 pointerdown，
      // 照常由 click 切换。
      let skipNextClick = false;
      pbToggle.addEventListener('pointerdown', (event) => {
        // 只有鼠标按下才提前切换：触屏上从按钮上开始拖动时不该误触播放。
        if (event.pointerType && event.pointerType !== 'mouse') return;
        skipNextClick = true;
        setPlaying(!playing);
      });
      pbToggle.addEventListener('click', () => {
        if (skipNextClick) {
          skipNextClick = false;
          return;
        }
        setPlaying(!playing);
      });
      pbRange.addEventListener('input', seek);
      pbSpeed.addEventListener('click', cycleSpeed);
      pbSpeed.addEventListener('keydown', (event) => {
        if (event.key === 'Enter' || event.key === ' ') {
          event.preventDefault();
          cycleSpeed();
        }
      });

      pb.hidden = false;
      camMeasurePad();
      pbSource.textContent = animation.sourceLabel;
      pbFrom.textContent = stops[0].name + ' ' + clockText(stopDeparture(stops[0]));
      pbTo.textContent = stops[stops.length - 1].name + ' ' + clockText(arrivalMs);
      pbSpeed.textContent = speedLabels[speedIndex];
      render(departureMs, true);
      }

      const cleanup = () => {
        if (disposed) return;
        disposed = true;
        playing = false;
        if (animationFrameId) cancelAnimationFrame(animationFrameId);
        clearTimeout(announceTimer);
        for (let index = cleanups.length - 1; index >= 0; index--) {
          try {
            cleanups[index]();
          } catch (error) {
            console.error(error);
          }
        }
        cleanups.length = 0;
        try {
          if (trainMarker) map.remove(trainMarker);
        } catch (error) {
          console.error(error);
        }
        traveled.forEach((entry) => {
          if (!entry.shown) return;
          try {
            map.remove([entry.casing, entry.line]);
          } catch (error) {
            console.error(error);
          }
        });
        try {
          if (animationMarkers.length) map.remove(animationMarkers);
        } catch (error) {
          console.error(error);
        }
        if (announceElement && announceElement.parentNode) {
          announceElement.parentNode.removeChild(announceElement);
        }
        if (pb) {
          pb.hidden = true;
          // 克隆替换会连同播放条上的事件监听一起摘掉，下次安装重新绑定。
          if (pb.parentNode) pb.parentNode.replaceChild(pb.cloneNode(true), pb);
        }
      };
      return cleanup;
    }
    return () => {};
    };
    let animationCleanup = null;
    const teardownAnimation = () => {
      if (!animationCleanup) return;
      const cleanup = animationCleanup;
      animationCleanup = null;
      try {
        cleanup();
      } catch (error) {
        console.error(error);
      }
    };
    window.TripMapBeforeMapRebuild = teardownAnimation;
    window.TripMapApplyAnimation = (payload) => {
      teardownAnimation();
      if (!payload || !payload.animation) return;
      const options = payload.options || {};
      const fitPadding = Array.isArray(options.fitPadding)
        ? options.fitPadding
        : camFitPadding;
      const bottomInset = typeof options.playbackBottomInset === 'number'
        ? options.playbackBottomInset
        : $playbackBottomInset;
      animationCleanup = installAnimation(
        payload.animation,
        payload.playback !== false,
        fitPadding,
        bottomInset
      );
    };
    animationCleanup = installAnimation(
      animation,
      playbackEnabled,
      camFitPadding,
      $playbackBottomInset
    );
''';

class _TripMapRouteGroup {
  _TripMapRouteGroup({
    required this.tracks,
    required this.fromStation,
    required this.toStation,
    required this.fromCoordinate,
    required this.toCoordinate,
  });

  /// 折线索引；为 null 时整组都画站间直线。
  final RailTrackIndex? tracks;

  /// 这一段的起终站名（原文，用来查折线，也用来显示）。
  final String fromStation;
  final String toStation;
  final StationCoordinate fromCoordinate;
  final StationCoordinate toCoordinate;

  /// 这一对坐标上各趟车给出的线路名（同一条线的大小写/空白差异会并到一组）。
  ///
  /// 建组时只拿得到第一趟车的线路名——它可能查不到折线（行程没标线路名、线路名没解析
  /// 出来），整组就会被判成直线。所以名字都收着，到出图时再挑第一个查得到折线的。
  final List<String> _routeNames = [];
  final List<TripMapRouteEntry> _direction1Entries = [];
  final List<TripMapRouteEntry> _direction2Entries = [];
  List<StationCoordinate>? _geometry;

  void addTrip(
    String trainNumber,
    DateTime departureDate,
    String routeName,
    StationCoordinate origin, {
    int? tripId,
    int? ticketId,
  }) {
    final trimmed = routeName.trim();
    if (trimmed.isNotEmpty && !_routeNames.contains(trimmed)) {
      _routeNames.add(trimmed);
      _geometry = null; // 多了个候选线路名，重新解析
    }
    final isDirection1 = _sameCoordinate(origin, fromCoordinate);
    final entries = isDirection1 ? _direction1Entries : _direction2Entries;
    entries.add(
      TripMapRouteEntry(
        trainNumber: trainNumber,
        departureDate: departureDate,
        direction: isDirection1
            ? TripMapDirection.direction1
            : TripMapDirection.direction2,
        tripId: tripId,
        ticketId: ticketId,
      ),
    );
  }

  /// 贴轨的点：拿每个候选线路名去查，第一个命中的就用它；都没命中退回站间直线。
  List<StationCoordinate> get _resolvedGeometry {
    final cached = _geometry;
    if (cached != null) return cached;
    for (final routeName in _routeNames) {
      final track = tracks?.findOriented(routeName, fromStation, toStation);
      if (track == null || track.isEmpty) continue;
      return _geometry = buildTrackPoints(track, fromCoordinate, toCoordinate);
    }
    return _geometry = buildTrackPoints(null, fromCoordinate, toCoordinate);
  }

  TripMapRoute toRoute() {
    final entries = [..._direction1Entries, ..._direction2Entries]
      ..sort((a, b) => b.departureDate.compareTo(a.departureDate));
    return TripMapRoute(
      name: '$fromStation - $toStation',
      lineName: _routeNames.isEmpty ? null : _routeNames.first,
      entries: entries,
      direction: _directionOf(entries),
      fromStation: fromStation,
      toStation: toStation,
      fromCoordinate: fromCoordinate,
      toCoordinate: toCoordinate,
      points: _resolvedGeometry,
    );
  }
}

/// 一组车次整体的走向：只有上行、只有下行，还是两种都有。
TripMapDirection _directionOf(List<TripMapRouteEntry> entries) {
  final hasDirection1 = entries.any(
    (entry) => entry.direction == TripMapDirection.direction1,
  );
  final hasDirection2 = entries.any(
    (entry) => entry.direction == TripMapDirection.direction2,
  );
  if (hasDirection1 && hasDirection2) return TripMapDirection.bidirectional;
  if (hasDirection2) return TripMapDirection.direction2;
  return TripMapDirection.direction1;
}

List<TripMapRoute> _mergeAdjacentRoutes(
  List<TripMapRoute> routes, {
  required bool mergeAcrossLines,
}) {
  final merged = <TripMapRoute>[];
  for (final route in routes) {
    if (merged.isNotEmpty) {
      final previous = merged.last;
      final sameEntries = _sameRouteEntries(
        previous.entries,
        route.entries,
      );
      final connected = _sameCoordinate(
        previous.points.last,
        route.points.first,
      );
      final sameDirection = previous.direction == route.direction;
      // 单趟行程要按线路分色时，跨线路合并会把两条线画成一条同色折线。
      final sameLine =
          mergeAcrossLines ||
          _lineNameKey(previous.lineName) == _lineNameKey(route.lineName);
      if (sameEntries && connected && sameDirection && sameLine) {
        merged[merged.length - 1] = TripMapRoute(
          name: previous.name,
          lineName: previous.lineName ?? route.lineName,
          entries: previous.entries,
          direction: previous.direction,
          fromStation: previous.fromStation,
          toStation: route.toStation,
          fromCoordinate: previous.fromCoordinate,
          toCoordinate: route.toCoordinate,
          points: [...previous.points, ...route.points.skip(1)],
        );
        continue;
      }
    }
    merged.add(route);
  }
  return merged;
}

String _lineNameKey(String? value) => (value ?? '').trim().toLowerCase();

/// 消掉「被真实折线盖住的站间直线」。
///
/// 同一段路可能被两种粒度各建了一条 route：一条是逐站展开、贴着真实轨道的折线，另一
/// 条因为线路名没解析出来（查不到折线）而退回站间直线。两者分组键里的线路名不一样
/// （一个是空的），对不上就合并不到一起，于是地图上并排出现「真实折线 + 一条直线」。
///
/// 这里把直线上的车次并进盖住它的那条折线 route，再丢掉直线——既不再画那条多余的直线，
/// 也不丢车次。折线 route 的走向可能与直线相反，并进去时把车次的上下行一起翻过来。
List<TripMapRoute> _absorbShadowedStraightRoutes(List<TripMapRoute> routes) {
  final realIndexes = [
    for (var index = 0; index < routes.length; index++)
      if (routes[index].points.length > 2) index,
  ];
  if (realIndexes.isEmpty) return routes;

  final absorbed = <int, List<TripMapRouteEntry>>{};
  final dropped = <int>{};
  for (var index = 0; index < routes.length; index++) {
    final straight = routes[index];
    if (straight.points.length > 2) continue;
    final target = _coveringRouteIndex(straight, routes, realIndexes);
    if (target == null) continue;
    dropped.add(index);
    final flipped = !_sameCoordinate(
      straight.points.first,
      routes[target].points.first,
    );
    absorbed.putIfAbsent(target, () => []).addAll([
      for (final entry in straight.entries) _flipEntry(entry, flipped),
    ]);
  }
  if (dropped.isEmpty) return routes;

  return [
    for (var index = 0; index < routes.length; index++)
      if (!dropped.contains(index))
        absorbed.containsKey(index)
            ? _withEntries(routes[index], [
                ...routes[index].entries,
                ...absorbed[index]!,
              ])
            : routes[index],
  ];
}

/// 点最多的那条、且两端都落在这条直线端点上的 route 下标；没有则为 null。
int? _coveringRouteIndex(
  TripMapRoute straight,
  List<TripMapRoute> routes,
  List<int> candidates,
) {
  int? best;
  for (final index in candidates) {
    final points = routes[index].points;
    if (!points.any((point) => _sameCoordinate(point, straight.points.first))) {
      continue;
    }
    if (!points.any((point) => _sameCoordinate(point, straight.points.last))) {
      continue;
    }
    if (best == null || points.length > routes[best].points.length) {
      best = index;
    }
  }
  return best;
}

TripMapRouteEntry _flipEntry(TripMapRouteEntry entry, bool flipped) {
  if (!flipped) return entry;
  return TripMapRouteEntry(
    trainNumber: entry.trainNumber,
    departureDate: entry.departureDate,
    direction: entry.direction == TripMapDirection.direction1
        ? TripMapDirection.direction2
        : TripMapDirection.direction1,
    tripId: entry.tripId,
    ticketId: entry.ticketId,
  );
}

/// 换一组车次，走向按车次重新推导——并进别的 route 后可能两个方向都有了。
TripMapRoute _withEntries(TripMapRoute route, List<TripMapRouteEntry> entries) {
  final sorted = [...entries]
    ..sort((a, b) => b.departureDate.compareTo(a.departureDate));
  return TripMapRoute(
    name: route.name,
    lineName: route.lineName,
    color: route.color,
    entries: sorted,
    direction: _directionOf(sorted),
    fromStation: route.fromStation,
    toStation: route.toStation,
    fromCoordinate: route.fromCoordinate,
    toCoordinate: route.toCoordinate,
    points: route.points,
  );
}

bool _sameRouteEntries(
  List<TripMapRouteEntry> first,
  List<TripMapRouteEntry> second,
) {
  if (identical(first, second)) return true;
  if (first.length != second.length) return false;
  for (var index = 0; index < first.length; index++) {
    final a = first[index];
    final b = second[index];
    if (a.trainNumber != b.trainNumber ||
        a.departureDate != b.departureDate ||
        a.direction != b.direction) {
      return false;
    }
  }
  return true;
}

bool _sameCoordinate(StationCoordinate a, StationCoordinate b) =>
    a.latitude == b.latitude && a.longitude == b.longitude;

void _addEndpoint(
  Map<String, TripMapEndpoint> endpoints,
  String station,
  StationCoordinateIndex coordinates, {
  required TripMapRouteEntry entry,
}) {
  final coordinate = coordinates.find(station);
  if (coordinate == null) return;
  final key =
      '${station.trim()}|${coordinate.latitude}|${coordinate.longitude}';
  final existing = endpoints[key];
  endpoints[key] = existing == null
      ? TripMapEndpoint(
          station: station,
          coordinate: coordinate,
          entries: [entry],
        )
      : TripMapEndpoint(
          station: existing.station,
          coordinate: existing.coordinate,
          visits: existing.visits + 1,
          entries: [...existing.entries, entry],
        );
}

String _dateOnly(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

/// 地图脚本里使用的紧凑车次数组：`[车次, 日期, 方向(0/1), tripId, ticketId]`。
///
/// 全量地图里同一趟车会出现在沿途每一段与端点上，对象形式的重复键名占了大半体积；
/// 进页面后由 JS 的 hydrateEntries 还原成具名字段。
List<Object?> _entryPayload(TripMapRouteEntry entry) => [
  entry.trainNumber,
  _dateOnly(entry.departureDate),
  entry.direction == TripMapDirection.direction1 ? 0 : 1,
  entry.tripId,
  entry.ticketId,
];

List<double> _roundedAmapPosition(StationCoordinate point) {
  final position = point.amapPosition;
  return [_roundCoordinate(position[0]), _roundCoordinate(position[1])];
}

double _roundCoordinate(double value) =>
    (value * 1000000).roundToDouble() / 1000000;

/// 建组用的线路名：去首尾空白、大小写不敏感（客里表里同一条线的写法并不统一）。
String _lineKey(String routeName) => routeName.trim().toLowerCase();

String _routeKey(Iterable<StationCoordinate> points) => points
    .map(
      (point) =>
          '${point.latitude.toStringAsFixed(6)},${point.longitude.toStringAsFixed(6)}',
    )
    .join(';');

Iterable<String> _stationKeys(String value) sync* {
  final trimmed = value.trim().replaceAll('（', '(').replaceAll('）', ')');
  if (trimmed.isEmpty) return;
  yield trimmed.toLowerCase();

  var normalized = trimmed.replaceFirst(
    StationCoordinateIndex._annotationSuffix,
    '',
  );
  normalized = normalized.replaceFirst(
    StationCoordinateIndex._stationSuffix,
    '',
  );
  normalized = normalized
      .replaceAll(StationCoordinateIndex._whitespace, '')
      .toLowerCase();
  if (normalized.isNotEmpty) {
    yield normalized;
    // 与管线侧 _station_keys 一致：线路所 → 所（曹坊线路所 ↔ 曹坊所）。
    if (normalized.endsWith('线路所')) {
      yield '${normalized.substring(0, normalized.length - 3)}所';
    }
  }
}

List<double> _wgs84ToGcj02(double latitude, double longitude) {
  if (longitude < 72.004 ||
      longitude > 137.8347 ||
      latitude < 0.8293 ||
      latitude > 55.8271) {
    return [longitude, latitude];
  }

  const axis = 6378245.0;
  const eccentricitySquared = 0.006693421622965943;
  var latitudeOffset = _latitudeOffset(longitude - 105, latitude - 35);
  var longitudeOffset = _longitudeOffset(longitude - 105, latitude - 35);
  final radians = latitude / 180 * math.pi;
  var magic = math.sin(radians);
  magic = 1 - eccentricitySquared * magic * magic;
  final squareRoot = math.sqrt(magic);
  latitudeOffset =
      (latitudeOffset * 180) /
      ((axis * (1 - eccentricitySquared)) / (magic * squareRoot) * math.pi);
  longitudeOffset =
      (longitudeOffset * 180) /
      (axis / squareRoot * math.cos(radians) * math.pi);
  return [longitude + longitudeOffset, latitude + latitudeOffset];
}

double _latitudeOffset(double x, double y) =>
    -100 +
    2 * x +
    3 * y +
    0.2 * y * y +
    0.1 * x * y +
    0.2 * math.sqrt(x.abs()) +
    (20 * math.sin(6 * x * math.pi) + 20 * math.sin(2 * x * math.pi)) * 2 / 3 +
    (20 * math.sin(y * math.pi) + 40 * math.sin(y / 3 * math.pi)) * 2 / 3 +
    (160 * math.sin(y / 12 * math.pi) + 320 * math.sin(y * math.pi / 30)) *
        2 /
        3;

double _longitudeOffset(double x, double y) =>
    300 +
    x +
    2 * y +
    0.1 * x * x +
    0.1 * x * y +
    0.1 * math.sqrt(x.abs()) +
    (20 * math.sin(6 * x * math.pi) + 20 * math.sin(2 * x * math.pi)) * 2 / 3 +
    (20 * math.sin(x * math.pi) + 40 * math.sin(x / 3 * math.pi)) * 2 / 3 +
    (150 * math.sin(x / 12 * math.pi) + 300 * math.sin(x / 30 * math.pi)) *
        2 /
        3;
