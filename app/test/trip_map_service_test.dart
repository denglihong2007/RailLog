import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/models/journey_stations.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/models/via_route_segment.dart';
import 'package:raillog/src/services/map_settings.dart';
import 'package:raillog/src/services/rail_track_service.dart';
import 'package:raillog/src/services/route_service.dart';
import 'package:raillog/src/services/trip_map_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  // 测试环境没有注册 path_provider 插件，用临时目录顶替应用支持目录，
  // 否则 RouteService 在展开经由站时会抛 MissingPluginException。
  final supportDirectory = Directory.systemTemp.createTempSync(
    'raillog-route-test-',
  );
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => switch (call.method) {
          'getApplicationSupportDirectory' ||
          'getTemporaryDirectory' => supportDirectory.path,
          _ => null,
        },
      );
  tearDownAll(() {
    if (supportDirectory.existsSync()) {
      supportDirectory.deleteSync(recursive: true);
    }
  });

  const csv = '''station_name,latitude,longitude
北京站,39.9022,116.4211
济南西站 (中国铁路),36.6700,116.8900
上海虹桥站,31.1960,121.3160
新立屯,42.017975,112.1711389
''';

  group('StationCoordinateIndex', () {
    test('matches station suffix and annotation variants', () {
      final index = StationCoordinateIndex.fromCsv(csv);

      expect(index.find('北京')?.longitude, 116.4211);
      expect(index.find('济南西站')?.latitude, 36.67);
      expect(index.find('上海虹桥站')?.longitude, 121.316);
    });
  });

  group('StationCoordinateIndex.fromSources', () {
    test('takes the pipeline coordinate over the CSV one', () {
      // coordinates.csv 里北京站是 39.9022/116.4211，管线给的这个更贴轨道，相差约 0.5km。
      final index = StationCoordinateIndex.fromSources({
        '北京站': [39.9049, 116.4274],
      }, csv);

      expect(index.find('北京站')?.latitude, 39.9049);
      expect(index.find('北京')?.longitude, 116.4274);
    });

    test('takes it even when it sits hundreds of kilometres away', () {
      // 关键回归：CSV 里的新立屯命中了内蒙古的同名村庄（42.018/112.171），真实的
      // 新立屯站在辽宁（42.019/122.175），两者相距 826km。管线按「车站必须紧邻本
      // 线路的 way」消歧后给出辽宁的坐标——这里不能再拿「离 CSV 太远」把它挡回去，
      // 否则正需要修的那一类错配会原样留下，地图仍会画到内蒙古。
      final index = StationCoordinateIndex.fromSources({
        '新立屯': [42.0194891, 122.1750221],
      }, csv);

      expect(index.find('新立屯')?.latitude, closeTo(42.0194891, 1e-9));
      expect(index.find('新立屯')?.longitude, closeTo(122.1750221, 1e-9));
    });

    test('fills the gaps the CSV does not cover', () {
      final index = StationCoordinateIndex.fromSources({
        '郑州东站': [34.7566, 113.7734],
      }, csv);

      // CSV 里没有郑州东，管线直接补上；同时 CSV 的站一个不少。
      expect(index.find('郑州东站')?.longitude, 113.7734);
      expect(index.find('上海虹桥站')?.longitude, 121.316);
    });

    test('normalizes OSM station names like CSV ones', () {
      final index = StationCoordinateIndex.fromSources({
        '济南西站 (中国铁路)': [36.75, 116.95],
      }, csv);

      expect(index.find('济南西')?.latitude, 36.75);
    });

    test('skips malformed coordinate rows', () {
      final index = StationCoordinateIndex.fromSources({
        '缺经度': [39.9],
        // 越界/非数坐标不该让 find 抛异常，也不该顶掉 CSV。
        '纬度越界': [139.9, 116.4],
        '非数': [double.nan, 116.4],
        '北京站': [double.infinity, 116.4211],
      }, csv);

      expect(index.find('缺经度'), isNull);
      expect(index.find('纬度越界'), isNull);
      expect(index.find('非数'), isNull);
      // 坏行只是「没被采信」，CSV 的值照旧兜底。
      expect(index.find('北京站')?.latitude, 39.9022);
    });

    test('with no OSM stations behaves like fromCsv', () {
      final index = StationCoordinateIndex.fromSources(const {}, csv);

      expect(index.find('北京站')?.longitude, 116.4211);
      expect(index.find('郑州东站'), isNull);
    });

    test('drops the CSV value for a station the pipeline marks unknown', () {
      // 关键回归：新立屯 的 CSV 值命中了内蒙古的同名村庄，管线按里程判定这个站
      // 没有可信坐标，于是在 stations 表里写成 NULL（空列表）。此时**不能**退回
      // CSV——退回去就是把刚舍掉的错坐标原样捡回来，地图照旧画到内蒙古。
      final index = StationCoordinateIndex.fromSources({
        '新立屯': <double>[],
      }, csv);

      expect(index.find('新立屯'), isNull);
      expect(index.find('新立屯站'), isNull);
      // 别的站不受影响。
      expect(index.find('北京站')?.longitude, 116.4211);
    });

    test('an unknown station wins over another spelling that has a value', () {
      // 「永乐」被判定未知，但同一站的另一种写法「永乐站」在别处带着坐标。
      // 两种写法归一化后共用「永乐」这个键，所以删除必须放在所有写入之后，
      // 否则后写入的那个会把错坐标顺着共用键带回来。
      final index = StationCoordinateIndex.fromSources({
        '永乐': <double>[],
        '永乐站': [39.6528815, 116.7884874],
      }, csv);

      expect(index.find('永乐'), isNull);
      expect(index.find('永乐站'), isNull);
    });

    test('keeps the CSV value when the pipeline simply lacks the station', () {
      // 与上一条配对：管线表里**没有**这一行时，CSV 才是兜底，必须留着。
      final index = StationCoordinateIndex.fromSources({
        '郑州东站': [34.7566, 113.7734],
      }, csv);

      expect(index.find('新立屯')?.latitude, 42.017975);
    });
  });

  group('RailStationIndex', () {
    test('reads name and coordinate rows', () {
      final index = RailStationIndex.fromBatches(const [
        {'station_name': '北京南站', 'latitude': 39.865, 'longitude': 116.378},
        {'station_name': '廊坊站', 'latitude': 39.52, 'longitude': 116.7},
      ]);

      expect(index.length, 2);
      expect(index.all['北京南站'], [39.865, 116.378]);
    });

    test('drops rows that cannot be plotted', () {
      final index = RailStationIndex.fromBatches(const [
        {'station_name': '', 'latitude': 39.9, 'longitude': 116.4},
        // 越界坐标多半是数据错位，画出来会把地图拉到地球另一边。
        {'station_name': '纬度越界', 'latitude': 139.9, 'longitude': 116.4},
        {'station_name': '经度越界', 'latitude': 39.9, 'longitude': 216.4},
        {'station_name': '正常站', 'latitude': 39.9, 'longitude': 116.4},
      ]);

      expect(index.all.keys, ['正常站']);
    });

    test('keeps a null-coordinate row as an explicit unknown', () {
      // NULL 不是「画不出来」而是「管线明确判定它没有可信坐标」。这两种行必须能
      // 区分开：前者不许退回 coordinates.csv，后者才可以。
      final index = RailStationIndex.fromBatches(const [
        {'station_name': '永乐', 'latitude': null, 'longitude': null},
        {'station_name': '正常站', 'latitude': 39.9, 'longitude': 116.4},
      ]);

      expect(index.all['永乐'], isEmpty);
      expect(index.all.keys, ['永乐', '正常站']);
    });

    test('empty index has nothing to offer', () {
      expect(const RailStationIndex.empty().isEmpty, isTrue);
      expect(const RailTrackData.empty().stations.isEmpty, isTrue);
    });
  });

  group('TripMapService.buildData', () {
    test('keeps only rail trips inside the inclusive date range', () {
      final index = StationCoordinateIndex.fromCsv(csv);
      final trips = [
        _trip(id: 1, date: DateTime(2026, 1, 1)),
        _trip(id: 2, date: DateTime(2026, 1, 2), isRailTrip: false),
        _trip(id: 3, date: DateTime(2026, 1, 3)),
      ];

      final data = TripMapService.buildData(
        trips,
        index,
        journeyStations: {
          trips.first.clientId: const JourneyStations.of([
            '北京站',
            '济南西站',
            '上海虹桥站',
          ]),
        },
        start: DateTime(2026, 1, 1),
        endExclusive: DateTime(2026, 1, 3),
      );

      expect(data.tripCount, 1);
      expect(data.mappedTripCount, 1);
      expect(data.routes, hasLength(1));
      expect(data.routes.single.points, hasLength(3));
    });

    test('keeps trip ids on the segment entries', () {
      final index = StationCoordinateIndex.fromCsv(csv);
      final local = _trip(id: 11, date: DateTime(2026, 1, 1));
      final synced = _trip(id: 12, date: DateTime(2026, 1, 2), ticketId: 77);

      final data = TripMapService.buildData(
        [local, synced],
        index,
        journeyStations: {
          local.clientId: const JourneyStations.of(['北京站', '济南西站']),
          synced.clientId: const JourneyStations.of(['北京站', '济南西站']),
        },
      );

      // 同一段路上的两趟车并成一条轨迹，弹窗里的每一行仍要带着自己的行程 id，
      // 否则点击后无法区分是哪一趟。
      final route = data.routes.single;
      expect(route.entries, hasLength(2));
      final byTrain = {
        for (final entry in route.entries) entry.trainNumber: entry,
      };
      expect(byTrain['G11']!.tripId, 11);
      expect(byTrain['G11']!.ticketId, isNull);
      expect(byTrain['G12']!.tripId, 12);
      expect(byTrain['G12']!.ticketId, 77);
    });

    test('counts how often each endpoint was departed from or arrived at', () {
      final index = StationCoordinateIndex.fromCsv(csv);
      final trips = [
        _trip(id: 1, date: DateTime(2026, 1, 1)),
        _trip(id: 2, date: DateTime(2026, 1, 2)),
        _trip(
          id: 3,
          date: DateTime(2026, 1, 3),
          fromStation: '上海虹桥站',
          toStation: '北京站',
        ),
      ];

      final data = TripMapService.buildData(trips, index);
      final visits = {
        for (final endpoint in data.endpoints)
          endpoint.station: endpoint.visits,
      };

      // 圆圈半径按这个次数缩放：三次经过同一站，圆就比只经过一次的大。
      expect(visits['北京站'], 3);
      expect(visits['上海虹桥站'], 3);
      // 点开车站要能列出这些行程，和点线路一样。
      final beijing = data.endpoints.firstWhere(
        (endpoint) => endpoint.station == '北京站',
      );
      expect(beijing.entries, hasLength(3));
      expect(beijing.entries.map((entry) => entry.trainNumber), containsAll([
        'G1',
        'G2',
        'G3',
      ]));
    });

    test('reports missing stations while retaining a drawable route', () {
      final index = StationCoordinateIndex.fromCsv(csv);
      final trip = _trip(
        id: 1,
        date: DateTime(2026, 1, 1),
        segments: const [
          ViaRouteSegment(
            routeName: '测试线',
            fromStation: '北京站',
            toStation: '未知站',
          ),
        ],
      );

      final data = TripMapService.buildData([trip], index);

      expect(data.routes, hasLength(1));
      expect(data.missingStations, contains('未知站'));
    });

    test('does not draw a trip without via route information', () {
      final index = StationCoordinateIndex.fromCsv(csv);
      final trip = _trip(id: 4, date: DateTime(2026, 1, 1), segments: const []);

      final data = TripMapService.buildData([trip], index);

      expect(data.tripCount, 1);
      expect(data.mappedTripCount, 0);
      expect(data.routes, isEmpty);
      expect(data.missingViaRouteCount, 1);
    });

    test('does not move a missing endpoint marker to a nearby station', () {
      final index = StationCoordinateIndex.fromCsv(csv);
      final trip = _trip(id: 2, date: DateTime(2026, 1, 1), fromStation: '未知站');

      final data = TripMapService.buildData(
        [trip],
        index,
        journeyStations: {
          trip.clientId: const JourneyStations.of(['未知站', '济南西站', '上海虹桥站']),
        },
      );

      expect(data.routes, hasLength(1));
      expect(data.routes.single.fromCoordinate, isNotNull);
      expect(data.routes.single.toCoordinate, isNotNull);
      expect(data.routes.single.points, hasLength(2));
    });

    test(
      'deduplicates forward and reverse trips into one bidirectional route',
      () {
        final index = StationCoordinateIndex.fromCsv(csv);
        final forward = _trip(id: 20, date: DateTime(2026, 1, 1));
        final reverse = _trip(
          id: 21,
          date: DateTime(2026, 1, 2),
          fromStation: '上海虹桥站',
          toStation: '北京站',
        );

        final data = TripMapService.buildData(
          [forward, reverse],
          index,
          journeyStations: {
            forward.clientId: const JourneyStations.of([
              '北京站',
              '济南西站',
              '上海虹桥站',
            ]),
            reverse.clientId: const JourneyStations.of([
              '上海虹桥站',
              '济南西站',
              '北京站',
            ]),
          },
        );

        expect(data.tripCount, 2);
        expect(data.mappedTripCount, 2);
        expect(data.routes, hasLength(1));
        expect(
          data.routes.every(
            (route) =>
                route.direction == TripMapDirection.bidirectional &&
                route.entries
                        .map((entry) => entry.trainNumber)
                        .toSet()
                        .length ==
                    2,
          ),
          isTrue,
        );
      },
    );
  });

  test('collects every train that shares part of a route', () {
    final index = StationCoordinateIndex.fromCsv(csv);
    final longTrip = _trip(id: 30, date: DateTime(2026, 1, 1));
    final shortTrip = _trip(
      id: 31,
      date: DateTime(2026, 1, 2),
      toStation: '济南西站',
    );

    final data = TripMapService.buildData(
      [longTrip, shortTrip],
      index,
      journeyStations: {
        longTrip.clientId: const JourneyStations.of(['北京站', '济南西站', '上海虹桥站']),
        shortTrip.clientId: const JourneyStations.of(['北京站', '济南西站']),
      },
    );

    expect(data.mappedTripCount, 2);
    expect(data.routes, hasLength(2));
    expect(
      data.routes.map(
        (route) => route.entries.map((entry) => entry.trainNumber).toSet(),
      ),
      containsAll([
        {'G30', 'G31'},
        {'G30'},
      ]),
    );
  });

  test('route database expands a trip into consecutive stations', () async {
    final trip = _trip(
      id: 10,
      date: DateTime(2026, 1, 1),
      fromStation: '北京南站',
      segments: const [
        ViaRouteSegment(
          routeName: '京沪高速铁路',
          fromStation: '北京南站',
          toStation: '上海虹桥站',
        ),
      ],
    );
    final reverseTrip = _trip(
      id: 11,
      date: DateTime(2026, 1, 2),
      fromStation: '上海虹桥站',
      toStation: '北京南站',
      segments: const [
        ViaRouteSegment(
          routeName: '京沪高速铁路',
          fromStation: '上海虹桥站',
          toStation: '北京南站',
        ),
      ],
    );

    final result = await RouteService.resolveTripStations([trip, reverseTrip]);
    final journey = result[trip.clientId]!;
    final reverseJourney = result[reverseTrip.clientId]!;
    final stations = journey.stations;

    expect(stations.first, '北京南站');
    expect(stations.last, '上海虹桥站');
    expect(stations.length, greaterThan(2));
    expect(reverseJourney.stations, stations.reversed);

    // 每一段都要标注出线路名，否则查不到轨道折线，地图会退回直线。
    expect(journey.legRouteNames, hasLength(stations.length - 1));
    expect(journey.legRouteNames, everyElement('京沪高速线'));
  });

  test('journey stations carry the route each leg belongs to', () async {
    // 两段经由两条不同线路：每段的线路名必须跟着段走，而不是整程一个名字。
    final trip = _trip(
      id: 30,
      date: DateTime(2026, 1, 1),
      fromStation: '北京南站',
      toStation: '上海虹桥站',
      segments: const [
        ViaRouteSegment(
          routeName: '京沪高速铁路',
          fromStation: '北京南站',
          toStation: '济南西站',
        ),
        ViaRouteSegment(
          routeName: '京沪高速铁路',
          fromStation: '济南西站',
          toStation: '上海虹桥站',
        ),
      ],
    );

    final journey = (await RouteService.resolveTripStations([
      trip,
    ]))[trip.clientId]!;

    expect(journey.legRouteNames, hasLength(journey.stations.length - 1));
    expect(journey.legRouteNames, everyElement('京沪高速线'));

    // 中途站名来自 routes.db（不带「站」后缀），首尾站名来自行程数据。
    final legIndex = journey.stations.indexOf('济南西');
    expect(legIndex, greaterThan(0));
    expect(journey.routeNameForLeg(legIndex - 1), '京沪高速线');
    expect(journey.routeNameForLeg(legIndex), '京沪高速线');
    expect(journey.routeNameForLeg(journey.legRouteNames.length), '');
  });

  group('track-key normalization', () {
    // 这些期望值取自 tools/osm_update/rail_track_geometry.py 的 track_key()，
    // 两边必须逐字一致，否则管线生成的折线一条都查不到。
    test('matches the Python side key format', () {
      expect(trackKeyOf('京沪高速线', '北京南', '廊坊'), '京沪高速|北京南|廊坊');
      expect(
        trackKeyOf('京沪高速铁路', '北京南站', '廊坊站'),
        trackKeyOf('京沪高速线', '北京南', '廊坊'),
      );
      // 站名去「站」后缀、去尾部括号注释、去空白、转小写；线路名只去「线/铁路」后缀。
      expect(trackKeyOf('宝成线', ' 宝鸡站 (中国铁路) ', '凤州站'), '宝成|宝鸡|凤州');
      expect(trackKeyOf('Z99次', 'A站', 'B站'), 'z99次|a|b');
    });
  });

  group('RailTrackIndex', () {
    test('finds a leg by route and station names, both directions', () {
      final tracks = _indexWith({
        '京沪高速线|北京南|廊坊': [
          [39.865, 116.378],
          [39.7, 116.5],
          [39.52, 116.7],
        ],
      });

      expect(tracks.findOriented('京沪高速线', '北京南', '廊坊'), hasLength(3));
      // 反向乘车用反向键命中同一条折线，渲染层负责倒序。
      expect(tracks.findOriented('京沪高速线', '廊坊', '北京南'), hasLength(3));
      expect(tracks.findOriented('宝成线', '北京南', '廊坊'), isNull);
      expect(tracks.findOriented('京沪高速线', '北京南', '天津南'), isNull);
    });

    test('empty index reports no tracks', () {
      final track = const RailTrackIndex.empty().findOriented(
        '京沪高速线',
        '北京南',
        '廊坊',
      );
      expect(track, isNull);
    });

    test('坏折线在查询时跳过，并继续尝试反向键', () {
      final tracks = RailTrackIndex.fromBatches([
        {
          'route_name': '京沪高速线',
          'from_station': '北京南',
          'to_station': '廊坊',
          'polyline': [1, 2, 3],
        },
        {
          'route_name': '京沪高速线',
          'from_station': '廊坊',
          'to_station': '北京南',
          'polyline': gzip.encode(
            utf8.encode(
              jsonEncode([
                [39.52, 116.7],
                [39.865, 116.378],
              ]),
            ),
          ),
        },
      ]);

      final points = tracks.findOriented('京沪高速线', '北京南', '廊坊');
      expect(points, hasLength(2));
      expect(points!.first, [39.865, 116.378]);
      expect(points.last, [39.52, 116.7]);
    });
  });

  group('TripMapService polyline injection', () {
    test('draws the railway polyline instead of a straight line', () {
      final index = StationCoordinateIndex.fromCsv(csv);
      final trip = _trip(id: 40, date: DateTime(2026, 1, 1));
      final tracks = _indexWith({
        '京沪高速线|北京|济南西': [
          [39.9022, 116.4211],
          [38.5, 116.6],
          [37.5, 116.75],
          [36.67, 116.89],
        ],
      });

      final data = TripMapService.buildData(
        [trip],
        index,
        journeyStations: {
          trip.clientId: const JourneyStations(
            stations: ['北京站', '济南西站'],
            legRouteNames: ['京沪高速铁路'],
          ),
        },
        tracks: tracks,
      );

      final points = data.routes.single.points;
      expect(points, hasLength(4));
      // 端点必须是精确站坐标，否则相邻区段拼不上、往返方向判定也会错。
      expect(points.first.latitude, 39.9022);
      expect(points.first.longitude, 116.4211);
      expect(points.last.latitude, 36.67);
      expect(points.last.longitude, 116.89);
      // 中间点来自折线，不再是站间直线。
      expect(points[1].latitude, 38.5);
    });

    test('bridges across a station the pipeline marked unknown', () {
      // 关键回归：永乐 的坐标命中了北京的永乐店（39.6529/116.7885），而它在南昆线上，
      // 夹在百色与下塘之间。管线按里程判定它没有可信坐标，写成 NULL 行。App 必须
      // ①不回退 CSV 的那个错坐标、②跳过该站，把百色→下塘合成一段——而管线恰好为
      // 这一段写了折线，所以点开地图看到的是真实走向，不是横穿半个中国的直线。
      const southKunmingCsv = '''station_name,latitude,longitude
百色站,23.8881,106.6607
永乐,39.6528815,116.7884874
下塘站,23.4000,106.9000
''';
      final index = StationCoordinateIndex.fromSources(const {
        '百色站': [23.8881, 106.6607],
        '下塘站': [23.4000, 106.9000],
        // 空列表 = 管线明确说这个站没有可信坐标。
        '永乐': <double>[],
      }, southKunmingCsv);
      final trip = _trip(
        id: 42,
        date: DateTime(2026, 1, 1),
        fromStation: '百色站',
        toStation: '下塘站',
        segments: const [
          ViaRouteSegment(
            routeName: '南昆线',
            fromStation: '百色站',
            toStation: '下塘站',
          ),
        ],
      );
      final tracks = _indexWith({
        '南昆线|百色|下塘': [
          [23.8881, 106.6607],
          [23.6500, 106.8000],
          [23.4000, 106.9000],
        ],
      });

      final data = TripMapService.buildData(
        [trip],
        index,
        journeyStations: {
          trip.clientId: const JourneyStations(
            stations: ['百色站', '永乐', '下塘站'],
            legRouteNames: ['南昆线', '南昆线', '南昆线'],
          ),
        },
        tracks: tracks,
      );

      final points = data.routes.single.points;
      // 中间点是折线，不是绕到北京去的两个直线段。
      expect(points, hasLength(3));
      expect(points[1].latitude, 23.65);
      // 被舍去的那个坐标不该出现在任何地方。
      expect(
        points.map((point) => point.longitude),
        isNot(contains(closeTo(116.7884874, 1e-6))),
      );
      // 站定位不了要如实报给用户，而不是悄悄跳过。
      expect(data.missingStations, contains('永乐'));
    });

    test('falls back to a straight line when no track is available', () {
      final index = StationCoordinateIndex.fromCsv(csv);
      final trip = _trip(id: 41, date: DateTime(2026, 1, 1));

      final data = TripMapService.buildData(
        [trip],
        index,
        journeyStations: {
          trip.clientId: const JourneyStations(
            stations: ['北京站', '济南西站'],
            legRouteNames: ['京沪高速铁路'],
          ),
        },
        tracks: const RailTrackIndex.empty(),
      );

      expect(data.routes.single.points, hasLength(2));
    });

    test('ignores tracks when a leg has no route name', () {
      final index = StationCoordinateIndex.fromCsv(csv);
      final trip = _trip(id: 42, date: DateTime(2026, 1, 1));
      final tracks = _indexWith({
        '京沪高速线|北京|济南西': [
          [39.9022, 116.4211],
          [39.0, 116.6],
          [36.67, 116.89],
        ],
      });

      final data = TripMapService.buildData(
        [trip],
        index,
        // 没有线路标注：查不到折线，只能画直线。
        journeyStations: {
          trip.clientId: const JourneyStations.of(['北京站', '济南西站']),
        },
        tracks: tracks,
      );

      expect(data.routes.single.points, hasLength(2));
    });

    test('injects a polyline per leg when a journey spans two lines', () {
      final index = StationCoordinateIndex.fromCsv(csv);
      final trip = _trip(id: 43, date: DateTime(2026, 1, 1));
      final tracks = _indexWith({
        '京沪高速线|北京|济南西': [
          [39.9022, 116.4211],
          [38.5, 116.6],
          [36.67, 116.89],
        ],
        '胶济客专线|济南西|上海虹桥': [
          [36.67, 116.89],
          [34.0, 118.5],
          [31.196, 121.316],
        ],
      });

      final data = TripMapService.buildData(
        [trip],
        index,
        journeyStations: {
          trip.clientId: const JourneyStations(
            stations: ['北京站', '济南西站', '上海虹桥站'],
            legRouteNames: ['京沪高速铁路', '胶济客专线'],
          ),
        },
        tracks: tracks,
      );

      // 两段首尾相接、同一趟车，会被合并成一条：3 + 3 点去掉重复的交点 = 5 点。
      expect(data.routes, hasLength(1));
      final points = data.routes.single.points;
      expect(points, hasLength(5));
      expect(points.first.latitude, 39.9022);
      expect(points.last.longitude, 121.316);
      // 两段各自的折线都要在：只有一段命中时这里会是直线上的点。
      expect(points.map((point) => point.latitude), contains(38.5));
      expect(points.map((point) => point.latitude), contains(34.0));
      // 交点只保留一次。
      expect(
        points.where(
          (point) => point.latitude == 36.67 && point.longitude == 116.89,
        ),
        hasLength(1),
      );
    });

    test('按线路拆开时不同线路各画一条折线', () {
      final index = StationCoordinateIndex.fromCsv(csv);
      final trip = _trip(id: 43, date: DateTime(2026, 1, 1));
      final tracks = _indexWith({
        '京沪高速线|北京|济南西': [
          [39.9022, 116.4211],
          [38.5, 116.6],
          [36.67, 116.89],
        ],
        '胶济客专线|济南西|上海虹桥': [
          [36.67, 116.89],
          [34.0, 118.5],
          [31.196, 121.316],
        ],
      });

      final data = TripMapService.buildData(
        [trip],
        index,
        journeyStations: {
          trip.clientId: const JourneyStations(
            stations: ['北京站', '济南西站', '上海虹桥站'],
            legRouteNames: ['京沪高速铁路', '胶济客专线'],
          ),
        },
        tracks: tracks,
        mergeAcrossLines: false,
      );

      // 跨线路合并会让两段变成同一条折线，地图上只能取一种颜色；详情页要按线路
      // 分色，所以必须拆开。
      expect(data.routes, hasLength(2));
      expect(data.routes.map((route) => route.lineName), ['京沪高速铁路', '胶济客专线']);
      expect(data.routes.map((route) => route.points.length), [3, 3]);
    });

    test(
      'resolves a leg from a later train when the first has no route name',
      () {
        final index = StationCoordinateIndex.fromCsv(csv);
        final unlabeled = _trip(id: 44, date: DateTime(2026, 1, 1));
        final labeled = _trip(id: 45, date: DateTime(2026, 1, 2));
        final tracks = _indexWith({
          '京沪高速线|北京|济南西': [
            [39.9022, 116.4211],
            [38.5, 116.6],
            [36.67, 116.89],
          ],
        });

        final data = TripMapService.buildData(
          [unlabeled, labeled],
          index,
          journeyStations: {
            // 先来的这趟没标线路名，建组时只能给它画直线。
            unlabeled.clientId: const JourneyStations.of(['北京站', '济南西站']),
            labeled.clientId: const JourneyStations(
              stations: ['北京站', '济南西站'],
              legRouteNames: ['京沪高速铁路'],
            ),
          },
          tracks: tracks,
        );

        // 后一趟的线路名必须能把整组救回折线，否则这段就白白画成直线了。
        expect(data.routes, hasLength(1));
        expect(data.routes.single.points, hasLength(3));
        expect(
          data.routes.single.points.map((point) => point.latitude),
          contains(38.5),
        );
        expect(
          data.routes.single.entries.map((entry) => entry.trainNumber),
          containsAll(['G44', 'G45']),
        );
      },
    );

    test('两条线路共用同一对坐标时各画各的折线', () {
      // 客专线与普速线在同一个城市各有一个坐标接近的车站，客里表把它们并到一处，
      // 两条线的行程于是落在同一对坐标上。按坐标建组的话，先来的那条线的折线会
      // 顶给整组——普速车被画到客专上，而客专的车点开看到的是普速车。
      final index = StationCoordinateIndex.fromCsv(csv);
      final highSpeed = _trip(id: 46, date: DateTime(2026, 1, 1));
      final conventional = _trip(
        id: 47,
        date: DateTime(2026, 1, 2),
        segments: const [
          ViaRouteSegment(
            routeName: '京沪线',
            fromStation: '北京站',
            toStation: '济南西站',
          ),
        ],
      );
      final tracks = _indexWith({
        '京沪高速线|北京|济南西': [
          [39.9022, 116.4211],
          [38.0, 116.7],
          [36.67, 116.89],
        ],
        '京沪线|北京|济南西': [
          [39.9022, 116.4211],
          [38.6, 116.4],
          [36.67, 116.89],
        ],
      });

      final data = TripMapService.buildData(
        [highSpeed, conventional],
        index,
        journeyStations: {
          highSpeed.clientId: const JourneyStations(
            stations: ['北京站', '济南西站'],
            legRouteNames: ['京沪高速铁路'],
          ),
          conventional.clientId: const JourneyStations(
            stations: ['北京站', '济南西站'],
            legRouteNames: ['京沪线'],
          ),
        },
        tracks: tracks,
      );

      expect(data.routes, hasLength(2));
      // 两条折线各自的那一站都要在，且不在一组里。
      final latitudes = [
        for (final route in data.routes)
          [for (final point in route.points) point.latitude],
      ];
      expect(latitudes.where((lats) => lats.contains(38.0)), hasLength(1));
      expect(latitudes.where((lats) => lats.contains(38.6)), hasLength(1));
      // 车次也各归各的：点开客专线只应看到动车，点开普速线只应看到普速车。
      final byHighSpeed = data.routes.firstWhere(
        (route) => route.points.any((point) => point.latitude == 38.0),
      );
      expect(byHighSpeed.entries.map((entry) => entry.trainNumber), ['G46']);
      final byConventional = data.routes.firstWhere(
        (route) => route.points.any((point) => point.latitude == 38.6),
      );
      expect(byConventional.entries.map((entry) => entry.trainNumber), ['G47']);
    });
  });

  group('TripMapService shadowed straight lines', () {
    // 多一个中间站，好让另一趟车展开成一条盖住直线的折线。
    const expandedCsv = '''station_name,latitude,longitude
北京站,39.9022,116.4211
德州东站,37.4300,116.3600
济南西站 (中国铁路),36.6700,116.8900
''';

    final tracks = {
      '京沪高速线|北京|德州东': [
        [39.9022, 116.4211],
        [38.5, 116.40],
        [37.43, 116.36],
      ],
      '京沪高速线|德州东|济南西': [
        [37.43, 116.36],
        [37.0, 116.60],
        [36.67, 116.89],
      ],
    };

    /// 一趟只记了两站的行程（画直线）+ 一趟展开到中间站的行程（画折线）。
    TripMapData buildShadowed({required List<String> expandedStations}) {
      final index = StationCoordinateIndex.fromCsv(expandedCsv);
      final direct = _trip(
        id: 70,
        date: DateTime(2026, 1, 2),
        toStation: '济南西站',
      );
      final expanded = _trip(id: 71, date: DateTime(2026, 1, 3));
      final labels = [
        for (var i = 0; i < expandedStations.length - 1; i++) '京沪高速铁路',
      ];

      return TripMapService.buildData(
        [direct, expanded],
        index,
        journeyStations: {
          direct.clientId: const JourneyStations.of(['北京站', '济南西站']),
          expanded.clientId: JourneyStations(
            stations: expandedStations,
            legRouteNames: labels,
          ),
        },
        tracks: _indexWith(tracks),
      );
    }

    test('absorbs a straight leg the expanded polyline already covers', () {
      final data = buildShadowed(
        expandedStations: const ['北京站', '德州东站', '济南西站'],
      );

      // 两条 route 的端点坐标不同（一条是直线两端、一条是展开后的合并），分组键对不上，
      // 谁也不合并——不吞掉直线就会并排画出「真实折线 + 直线」两条。
      expect(data.routes, hasLength(1));
      expect(data.routes.single.points.length, greaterThan(2));
      expect(
        data.routes.single.points.map((point) => point.latitude),
        contains(38.5),
      );
      // 车次不能跟着直线一起丢。
      expect(
        data.routes.single.entries.map((entry) => entry.trainNumber),
        containsAll(['G70', 'G71']),
      );
      // 同向并进去，走向不变。
      expect(data.routes.single.direction, TripMapDirection.direction1);
    });

    test(
      'flips an absorbed train when the covering polyline runs the other way',
      () {
        final data = buildShadowed(
          expandedStations: const ['济南西站', '德州东站', '北京站'],
        );

        final route = data.routes.single;
        expect(data.routes, hasLength(1));
        // 折线是 济南西→北京，直线的车次是 北京→济南西，并进去要翻成反向。
        expect(route.points.first.latitude, 36.67);
        final byTrain = {
          for (final entry in route.entries) entry.trainNumber: entry.direction,
        };
        expect(byTrain['G70'], TripMapDirection.direction2);
        expect(byTrain['G71'], TripMapDirection.direction1);
        expect(route.direction, TripMapDirection.bidirectional);
      },
    );
  });

  test('map HTML loads the AMap SDK directly with script-safe route data', () {
    final route = TripMapRoute(
      name: '</script>',
      entries: [
        TripMapRouteEntry(
          trainNumber: 'G1<script>',
          departureDate: DateTime(2026, 1, 1),
          direction: TripMapDirection.direction1,
        ),
      ],
      fromStation: '北京站',
      toStation: '上海虹桥站',
      fromCoordinate: StationCoordinate(latitude: 39.9, longitude: 116.4),
      toCoordinate: StationCoordinate(latitude: 31.2, longitude: 121.3),
      points: [
        StationCoordinate(latitude: 39.9, longitude: 116.4),
        StationCoordinate(latitude: 31.2, longitude: 121.3),
      ],
    );

    final html = buildAmapHtml(
      [route],
      darkMode: true,
      backgroundColor: '#111820',
      showStationMarkers: true,
    );

    expect(html, contains('https://webapi.amap.com/maps?v=2.0&key='));
    expect(html, contains('https://webapi.amap.com/loca?v=2.0.0&key='));
    expect(html, isNot(contains('_AMapSecurityConfig')));
    expect(html, isNot(contains('/api/amap/')));
    expect(html, contains("mapStyle: 'amap://styles/dark'"));
    // 频率样式：线宽与颜色都按每段轨迹的经过次数取值（Loca 的属性级样式）。
    expect(html, contains("'rgba(236,255,177,'"));
    expect(html, contains("'rgba(255,178,6,'"));
    expect(html, contains('lineWidth: lineWidthOf'));
    expect(html, contains('frequency: line.frequency'));
    expect(html, contains('map-legend-sample'));
    expect(html, isNot(contains('const routes = [{"name":"</script>')));
    expect(html, contains(r'\u003c/script>'));
    expect(html, contains(r'G1\u003cscript>'));
    expect(route.points.first.amapPosition[0], closeTo(116.4062, 0.001));
    // 车站圆点沿用动画地图的白底彩环样式，尺寸按到发次数对数增长；
    // 站名不常显，点击圆点才弹出来。
    expect(html, contains('new AMap.Marker'));
    expect(html, contains('stationSize(endpoint.visits)'));
    expect(html, contains('map-station-dot'));
    expect(html, contains("dot.style.setProperty('--dot', color)"));
    expect(html, contains("name.textContent = endpoint.station"));
    // 点击车站列出经过的行程，行与线路弹窗共用同一套点击跳转。
    expect(html, contains('appendEntryRow(list, entry, false)'));
    expect(html, contains("' 次经过'"));
    expect(html, contains('station-popup'));
    expect(html, isNot(contains('markers/n/mark_r.png')));
    expect(html, isNot(contains('label.textContent = endpoint.station')));
    expect(html, contains('pointer-events: none'));
    expect(html, contains('scrollWheel: true'));
    expect(html, contains('touchZoomCenter: 1'));
    expect(html, contains("hitLine.on('click'"));
    expect(html, contains('route-popup-row'));
    expect(html, contains('route-popup-summary'));
    expect(html, contains('entry.departureDate'));
    // 弹窗行把行程 id 送回宿主：移动端走 JavaScriptChannel，Windows 走
    // WebView2 的 chrome.webview。
    expect(html, contains("type: 'openTrip'"));
    expect(html, contains('window.TripMapBridge'));
    expect(html, contains('window.chrome.webview'));
    expect(
      html,
      contains('train.style.color = directionColor(entry.direction)'),
    );
    expect(
      html,
      contains('date.style.color = directionColor(entry.direction)'),
    );
    expect(html, contains('route.direction === \'bidirectional\''));
    expect(html, contains('const endpoints = []'));
    expect(html, contains('new AMap.InfoWindow'));
    expect(html, contains("strokeOpacity: 0"));
    // 线路弹窗兼顾线路名与车次；名称默认不可点，宿主接入回调后才挂实体跳转。
    expect(html, contains("const entityLinks = false;"));
    expect(html, contains('route-popup-line'));
    expect(html, contains("line.textContent = lineName"));
    expect(html, contains("bindEntityLink(line, 'route', lineName)"));
    expect(html, contains("bindEntityLink(name, 'station', endpoint.station)"));
    expect(html, contains("type: 'openEntity'"));

    final lightHtml = buildAmapHtml(
      [route],
      darkMode: false,
      backgroundColor: '#fafafa',
      showStationMarkers: false,
    );
    expect(lightHtml, contains("mapStyle: 'amap://styles/whitesmoke'"));
    expect(lightHtml, contains("'rgba(122,75,0,'"));
    expect(lightHtml, contains("'rgba(180,72,0,'"));
    expect(lightHtml, isNot(contains('new AMap.Marker')));
  });

  test('只更新地图状态时下发就地更新脚本', () {
    final route = TripMapRoute(
      name: '</script>',
      lineName: '京沪高速线',
      color: '#FF0000',
      entries: [
        TripMapRouteEntry(
          trainNumber: 'G1',
          departureDate: DateTime(2026, 1, 1),
          direction: TripMapDirection.direction1,
          tripId: 11,
          ticketId: 22,
        ),
      ],
      fromStation: '北京站',
      toStation: '上海虹桥站',
      fromCoordinate: StationCoordinate(latitude: 39.9, longitude: 116.4),
      toCoordinate: StationCoordinate(latitude: 31.2, longitude: 121.3),
      points: [
        StationCoordinate(latitude: 39.9, longitude: 116.4),
        StationCoordinate(latitude: 31.2, longitude: 121.3),
      ],
    );
    final script = buildAmapStateScript(
      routes: [route],
      endpoints: [
        TripMapEndpoint(
          station: '北京站',
          coordinate: StationCoordinate(latitude: 39.9, longitude: 116.4),
          entries: route.entries,
        ),
      ],
      darkMode: false,
      backgroundColor: '#FFFFFF',
      showStationMarkers: true,
      showLegend: true,
      colorByRoute: true,
      tripLinks: true,
      entityLinks: true,
      detailLevel: MapDetailLevel.normal,
      fitPadding: const [48, 150, 48, 48],
    );

    expect(
      script,
      startsWith('window.TripMapApplyState && window.TripMapApplyState('),
    );
    expect(script, contains(r'\u003c/script>'));
    expect(script, isNot(contains('</script>')));
    expect(script, contains('"options":{'));
    expect(script, contains('"darkMode":false'));
    expect(script, contains('"backgroundColor":"#FFFFFF"'));
    expect(script, contains('"showStationMarkers":true'));
    expect(script, contains('"showLegend":true'));
    expect(script, contains('"colorByRoute":true'));
    expect(script, contains('"tripLinks":true'));
    expect(script, contains('"entityLinks":true'));
    expect(script, contains('"features":["bg","point","road"]'));
    expect(script, contains('"showLabel":true'));
    expect(script, contains('"fitPadding":[48,150,48,48]'));
    expect(script, contains('"hasPlaybackBar":false'));
    expect(script, contains('"playbackBottomInset":0'));
    expect(script, contains('"color":"#FF0000"'));
    expect(script, contains('"station":"北京站"'));
    expect(script, contains('[["G1","2026-01-01",0,11,22]]'));
    expect(script, isNot(contains('"animation":')));

    // 页面里也要提供这个入口，按状态更新设置、摘掉旧覆盖物后再画新的一组。
    final html = buildAmapHtml(
      [route],
      darkMode: false,
      backgroundColor: '#FFFFFF',
      showStationMarkers: true,
    );
    expect(html, contains('window.TripMapApplyState = (payload)'));
    expect(html, contains('map.remove(routePolylines)'));
    expect(html, contains('map.remove(hitLines)'));
    expect(html, contains('map.remove(stationMarkers)'));
    expect(html, contains("postToHost({ type: 'ready' })"));
    // 状态里能运行时切换主题、底图档位、着色与图例，不需要重新加载页面。
    expect(html, contains('let activeColorByRoute = colorByRoute;'));
    expect(html, contains('let activeTripLinks = tripLinks;'));
    expect(html, contains('let activeEntityLinks = entityLinks;'));
    expect(html, contains('let activeDarkMode = false;'));
    expect(html, contains('let activeShowLegend = true;'));
    expect(html, contains('let activeShowStationMarkers = true;'));
    expect(html, contains('let activeFitPadding = [48, 48, 48, 48];'));
    expect(html, contains('let activePlaybackBottomInset = 0;'));
    // 跨页复用页面壳时（如详情进全屏），播放栏要跟着新的底部留白移动。
    expect(
      html,
      contains("pbElement.style.bottom = (12 + activePlaybackBottomInset) + 'px';"),
    );
    expect(html, contains('map.setStatus({ showLabel: activeShowLabel })'));
  });

  test('线路弹窗显示线路名称，名称可跳转实体详情页', () {
    final route = TripMapRoute(
      name: '北京站 - 上海虹桥站',
      lineName: '京沪高速线',
      entries: [
        TripMapRouteEntry(
          trainNumber: 'G1',
          departureDate: DateTime(2026, 1, 1),
          direction: TripMapDirection.direction1,
        ),
      ],
      fromStation: '北京站',
      toStation: '上海虹桥站',
      fromCoordinate: StationCoordinate(latitude: 39.9, longitude: 116.4),
      toCoordinate: StationCoordinate(latitude: 31.2, longitude: 121.3),
      points: [
        StationCoordinate(latitude: 39.9, longitude: 116.4),
        StationCoordinate(latitude: 31.2, longitude: 121.3),
      ],
    );
    final endpoint = TripMapEndpoint(
      station: '北京站',
      coordinate: StationCoordinate(latitude: 39.9, longitude: 116.4),
      entries: [
        TripMapRouteEntry(
          trainNumber: 'G1',
          departureDate: DateTime(2026, 1, 1),
          direction: TripMapDirection.direction1,
        ),
      ],
    );

    final html = buildAmapHtml(
      [route],
      darkMode: false,
      backgroundColor: '#FFFFFF',
      showStationMarkers: true,
      endpoints: [endpoint],
      entityLinks: true,
    );

    expect(html, contains('const entityLinks = true;'));
    expect(html, contains('"lineName":"京沪高速线"'));
    expect(html, contains("line.className = 'route-popup-line'"));
    expect(html, contains("bindEntityLink(line, 'route', lineName)"));
    expect(html, contains("bindEntityLink(name, 'station', endpoint.station)"));
  });

  test('按线路着色时用实线折线，不用脉冲图层', () {
    final route = TripMapRoute(
      name: '北京站 - 上海虹桥站',
      lineName: '京沪高速线',
      color: '#FF0000',
      entries: const [],
      fromStation: '北京站',
      toStation: '上海虹桥站',
      fromCoordinate: StationCoordinate(latitude: 39.9, longitude: 116.4),
      toCoordinate: StationCoordinate(latitude: 31.2, longitude: 121.3),
      points: [
        StationCoordinate(latitude: 39.9, longitude: 116.4),
        StationCoordinate(latitude: 31.2, longitude: 121.3),
      ],
    );

    final html = buildAmapHtml(
      [route],
      darkMode: false,
      backgroundColor: '#FFFFFF',
      showStationMarkers: false,
      colorByRoute: true,
    );

    expect(html, contains('const colorByRoute = true;'));
    expect(html, contains('"color":"#FF0000"'));
    expect(html, contains('strokeColor: route.color'));
    expect(html, contains("route.color || directionColor(route.direction)"));
    // 彩色线下面是浅色描边，并排的线路能分开。
    // 彩线复刻动画地图的描边：白色衬底 7px，彩色线芯 4px。
    expect(html, contains("strokeColor: '#FFFFFF'"));
    expect(html, contains('strokeWeight: 7'));
    // 按线路着色不用 Loca 脉冲图层，也不必下载 loca.js。
    expect(html, isNot(contains('webapi.amap.com/loca')));
  });

  test('车次按紧凑数组下发，坐标只保留 6 位小数', () {
    final route = TripMapRoute(
      name: '北京站 - 上海虹桥站',
      entries: [
        TripMapRouteEntry(
          trainNumber: 'G1',
          departureDate: DateTime(2026, 1, 1),
          direction: TripMapDirection.direction1,
          tripId: 11,
          ticketId: 22,
        ),
      ],
      fromStation: '北京站',
      toStation: '上海虹桥站',
      fromCoordinate: StationCoordinate(latitude: 39.9, longitude: 116.4),
      toCoordinate: StationCoordinate(latitude: 31.2, longitude: 121.3),
      points: [
        StationCoordinate(latitude: 39.9, longitude: 116.4),
        StationCoordinate(latitude: 31.2, longitude: 121.3),
      ],
    );
    final html = buildAmapHtml(
      [route],
      darkMode: false,
      backgroundColor: '#FFFFFF',
      showStationMarkers: true,
      endpoints: [
        TripMapEndpoint(
          station: '北京站',
          coordinate: StationCoordinate(latitude: 39.9, longitude: 116.4),
          entries: route.entries,
        ),
      ],
    );

    expect(html, contains('const hydrateEntries ='));
    expect(html, contains('route.entries = hydrateEntries(route.entries);'));
    expect(
      html,
      contains('endpoint.entries = hydrateEntries(endpoint.entries);'),
    );
    final match = RegExp(r'const routes = (.+);\n').firstMatch(html);
    expect(match, isNotNull);
    final routes = jsonDecode(match!.group(1)!) as List<dynamic>;
    final encoded = routes.single as Map<String, dynamic>;
    expect(encoded['entries'], [
      ['G1', '2026-01-01', 0, 11, 22],
    ]);
    for (final point in encoded['coordinates'] as List<dynamic>) {
      for (final value in point as List<dynamic>) {
        final text = (value as num).toString();
        final dot = text.indexOf('.');
        if (dot >= 0) {
          expect(text.length - dot - 1, lessThanOrEqualTo(6), reason: text);
        }
      }
    }
    // 脚本需要先并行加载再初始化，且并行下载保持执行顺序。
    expect(html, contains('Promise.all(mapScriptUrls.map(loadMapScript))'));
    expect(html, contains('element.async = false;'));
  });

  group('buildAmapHtml 生成的脚本', () {
    // 那段 JS 是手写着一行行拼进 Dart 字符串的，编译期没人管它。少一个括号时浏览器
    // 只抛 SyntaxError，**整段脚本都不执行**——`new AMap.Map` 没跑，地图区域就是一
    // 片白，而 Dart 这边一点异常都没有，测试也照样全绿（2026-09 就是这么白屏的）。
    // 所以这里把脚本块掏出来做一次括号配平，专拦这一类低级错。
    test('括号配平', () {
      final route = TripMapRoute(
        name: '北京站 - 上海虹桥站',
        entries: const [],
        direction: TripMapDirection.direction1,
        fromStation: '北京站',
        toStation: '上海虹桥站',
        fromCoordinate: StationCoordinate(latitude: 39.9, longitude: 116.4),
        toCoordinate: StationCoordinate(latitude: 31.2, longitude: 121.3),
        points: [
          StationCoordinate(latitude: 39.9, longitude: 116.4),
          StationCoordinate(latitude: 31.2, longitude: 121.3),
        ],
      );

      // 带车站标记的那份代码最全（多一段 endpoints/markers）。
      final html = buildAmapHtml(
        [route],
        darkMode: false,
        backgroundColor: '#FFFFFF',
        showStationMarkers: true,
        endpoints: [
          TripMapEndpoint(
            station: '北京站 (中国铁路)',
            coordinate: StationCoordinate(latitude: 39.9, longitude: 116.4),
          ),
        ],
      );

      final match = RegExp(r'<script>\n([\s\S]*?)\n\s*</script>')
          .firstMatch(html);
      expect(match, isNotNull, reason: '没找到内联的 <script> 块');
      expectBalancedBrackets(match!.group(1)!);
    });

    // 底图档位是 features 与 showLabel 两个旋钮拼出来的。JSON 是双引号，
    // 所以断言串里的引号跟着 jsonEncode 走。
    test('底图档位映射到 features 与 showLabel', () {
      String htmlFor(MapDetailLevel? level) => buildAmapHtml(
        const [],
        darkMode: false,
        backgroundColor: '#FFFFFF',
        showStationMarkers: false,
        detailLevel: level ?? MapDetailLevel.normal,
      );

      // 不传档位时的默认值必须是一般：升级后未改设置的用户走的就是这条路径。
      final defaultHtml = buildAmapHtml(
        const [],
        darkMode: false,
        backgroundColor: '#FFFFFF',
        showStationMarkers: false,
      );
      expect(defaultHtml, contains('features: ["bg","point","road"]'));
      expect(defaultHtml, contains('showLabel: true'));
      // 样式异步加载后补设一次，文字标注不会「时有时无」。
      expect(
        defaultHtml,
        contains('map.setStatus({ showLabel: activeShowLabel })'),
      );
      expect(defaultHtml, contains('let activeShowLabel = true;'));

      // 底图地名/POI 不该有悬停高亮——点了没有任何反应，看着能点是骗人的。
      expect(defaultHtml, contains('isHotspot: false'));

      expect(htmlFor(MapDetailLevel.detailed), contains('"point"'));
      expect(htmlFor(MapDetailLevel.detailed), contains('showLabel: true'));
      expect(htmlFor(MapDetailLevel.detailed), isNot(equals(defaultHtml)));

      expect(
        htmlFor(MapDetailLevel.simplified),
        contains('features: ["bg","road"]'),
      );
      expect(htmlFor(MapDetailLevel.simplified), contains('showLabel: false'));
      expect(
        htmlFor(MapDetailLevel.simplified),
        contains('map.setStatus({ showLabel: activeShowLabel })'),
      );
      expect(
        htmlFor(MapDetailLevel.simplified),
        contains('let activeShowLabel = false;'),
      );
      expect(htmlFor(MapDetailLevel.simplified), isNot(contains('"point"')));
    });
  });

  group('buildAmapHtml 播放动画', () {
    TripMapRoute route() => TripMapRoute(
      name: '北京站 - 上海虹桥站',
      entries: const [],
      direction: TripMapDirection.direction1,
      fromStation: '北京站',
      toStation: '上海虹桥站',
      fromCoordinate: StationCoordinate(latitude: 39.9, longitude: 116.4),
      toCoordinate: StationCoordinate(latitude: 31.2, longitude: 121.3),
      points: [
        StationCoordinate(latitude: 39.9, longitude: 116.4),
        StationCoordinate(latitude: 31.2, longitude: 121.3),
      ],
    );

    TripAnimationPlan plan() {
      final departure = DateTime(2026, 1, 1, 8);
      final middle = DateTime(2026, 1, 1, 10, 30);
      final arrival = DateTime(2026, 1, 1, 13);
      const beijing = StationCoordinate(latitude: 39.9022, longitude: 116.4211);
      const shanghai = StationCoordinate(latitude: 31.196, longitude: 121.316);
      return TripAnimationPlan(
        departure: departure,
        arrival: arrival,
        utcOffsetMinutes: 480,
        sourceLabel: '历史时刻表',
        stops: [
          TripAnimationStop(
            name: '北京站',
            coordinate: beijing,
            time: departure,
            departure: departure,
            lineName: '京沪高速线',
          ),
          TripAnimationStop(
            name: '济南西站',
            coordinate: const StationCoordinate(
              latitude: 36.67,
              longitude: 116.89,
            ),
            time: middle,
            arrival: middle,
            departure: middle,
            estimated: true,
            lineName: '京沪高速线',
          ),
          TripAnimationStop(
            name: '上海虹桥站',
            coordinate: shanghai,
            time: arrival,
            arrival: arrival,
            lineName: '京沪高速线',
          ),
        ],
        moves: [
          TripAnimationMove(
            fromIndex: 0,
            toIndex: 1,
            start: departure,
            end: middle,
            color: '#FF0000',
            lineName: '京沪高速线',
            points: const [
              beijing,
              StationCoordinate(latitude: 36.67, longitude: 116.89),
            ],
          ),
          TripAnimationMove(
            fromIndex: 1,
            toIndex: 2,
            start: middle,
            end: arrival,
            color: '#FF0000',
            lineName: '京沪高速线',
            points: const [
              StationCoordinate(latitude: 36.67, longitude: 116.89),
              shanghai,
            ],
          ),
        ],
      );
    }

    String animatedHtml({
      NonStopStationDisplay nonStopDisplay = NonStopStationDisplay.normal,
    }) => buildAmapHtml(
      [route()],
      darkMode: false,
      backgroundColor: '#FFFFFF',
      // 有动画时站点标记由动画脚本画，底图不再叠一套。
      showStationMarkers: false,
      colorByRoute: true,
      // 详情页的单趟行程地图：不再从线上点出车次。
      tripLinks: false,
      animation: plan(),
      nonStopDisplay: nonStopDisplay,
    );

    // 不传动画时整段播放代码都不该出现：全量地图用的是脉冲图层，多出播放条
    // 既没数据可放，还会改变已有的 HTML 行为。
    test('不传动画时不插入播放条', () {
      final html = buildAmapHtml(
        [route()],
        darkMode: false,
        backgroundColor: '#FFFFFF',
        showStationMarkers: true,
        colorByRoute: true,
      );
      expect(html, isNot(contains('const animation =')));
      expect(html, isNot(contains('id="pb"')));
      expect(html, contains('let activeFitPadding = [48, 48, 48, 48];'));
      expect(
        html,
        contains('map.setFitView(hitLines, false, activeFitPadding)'),
      );
    });

    // 静态地图沿用同一份动画数据，但不播放：不建播放条、不动摄像机，
    // 也就不能替一条不存在的播放条留出底部空白或抬高比例尺。
    test('静态地图不为播放条留白，也不生成摄像机', () {
      final html = buildAmapHtml(
        [route()],
        darkMode: false,
        backgroundColor: '#FFFFFF',
        showStationMarkers: false,
        colorByRoute: true,
        tripLinks: false,
        animation: plan(),
        playback: false,
      );
      expect(html, contains('const playbackEnabled = false;'));
      expect(html, contains('let activeFitPadding = [48, 48, 48, 48];'));
      expect(
        html,
        contains('map.setFitView(hitLines, false, activeFitPadding)'),
      );
      expect(html, contains('let scaleControl = new AMap.Scale();'));
      expect(
        html,
        contains("let toolbarControl = new AMap.ToolBar({ position: 'RB' });"),
      );
      expect(
        html,
        isNot(contains("let scaleControl = new AMap.Scale({ position: 'LB'")),
      );
      // 摄像机代码仍然生成，但整段包在 if (playbackEnabled) 里，静态地图不执行。
      expect(html, contains('if (playbackEnabled) {'));
      // 站点圆点仍由动画脚本画，静态地图也看得到整条线路的车站。
      expect(html, contains('pb-station-dot'));
    });

    test('状态脚本携带动画时间轴与运行时选项', () {
      final script = buildAmapStateScript(
        routes: [route()],
        darkMode: true,
        backgroundColor: '#0B1220',
        showStationMarkers: false,
        showLegend: false,
        colorByRoute: true,
        tripLinks: false,
        entityLinks: false,
        detailLevel: MapDetailLevel.simplified,
        fitPadding: const [48, 184, 48, 48],
        playbackBottomInset: 54,
        animation: plan(),
        playback: true,
        nonStopDisplay: NonStopStationDisplay.hidden,
        followMode: MapFollowMode.centered,
        autoZoom: true,
        initialZoom: 3,
        originZoom: 2.5,
        terminalZoom: 3.5,
        junctionZoom: 4,
        stopZoom: 2.2,
        zoomTransitionMs: 500,
        zoomCooldownMs: 900,
      );
      expect(
        script,
        startsWith('window.TripMapApplyState && window.TripMapApplyState('),
      );
      expect(script, contains('"darkMode":true'));
      expect(script, contains('"showStationMarkers":false'));
      expect(script, contains('"showLegend":false'));
      expect(script, contains('"features":["bg","road"]'));
      expect(script, contains('"showLabel":false'));
      expect(script, contains('"fitPadding":[48,184,48,48]'));
      expect(script, contains('"playbackBottomInset":54'));
      expect(script, contains('"hasPlaybackBar":true'));
      expect(script, contains('"animation":{"departure":'));
      expect(script, contains('"sourceLabel":"历史时刻表"'));
      expect(script, contains('"nonStopDisplay":"hidden"'));
      expect(script, contains('"follow":"centered"'));
      expect(script, contains('"autoZoom":true'));
      expect(script, contains('"initialZoom":3.0'));
      expect(script, contains('"terminalZoom":3.5'));
      expect(script, contains('"zoomDurationMs":500'));
      expect(script, contains('"cooldownMs":900'));
      expect(script, contains('"playback":true'));

      // 静态模式仍带同一条时间轴给站点圆点用，但不显示播放条、不留播放条白。
      final staticScript = buildAmapStateScript(
        routes: [route()],
        darkMode: false,
        backgroundColor: '#FFFFFF',
        showStationMarkers: false,
        showLegend: false,
        colorByRoute: true,
        tripLinks: false,
        entityLinks: false,
        detailLevel: MapDetailLevel.normal,
        animation: plan(),
        playback: false,
      );
      expect(staticScript, contains('"hasPlaybackBar":false'));
      expect(staticScript, contains('"fitPadding":[48,48,48,48]'));
      expect(staticScript, contains('"animation":{"departure":'));
      expect(staticScript, contains('"playback":false'));
    });

    test('传入动画后带上播放条、时间轴与折线色', () {
      final html = animatedHtml();
      expect(html, contains('<div class="pb" id="pb" hidden>'));
      expect(html, contains('id="pb-range"'));
      expect(html, contains('id="pb-toggle"'));
      expect(html, contains('const animation = {"departure":'));
      expect(html, contains('"sourceLabel":"历史时刻表"'));
      expect(html, contains('"utcOffsetMinutes":480'));
      // 时刻统一走「时间戳 + 时区偏移」再读 UTC 字段，才会和 App 里显示的一致。
      expect(html, contains('new Date(value + offsetMs)'));
      expect(html, contains("date.getUTCHours()"));
      // 默认倍速与可切换的档位：第一档是真实时间，默认档位从 1 分起步。
      expect(html, contains('const speeds = [1, 60, 300, 900, 1800];'));
      expect(html, contains("'1x（1秒=1秒）'"));
      expect(html, contains("'1秒=30分'"));
      // 动画地图才建播放器与摄像机，静态地图传 playback:false 整段跳过。
      expect(html, contains('const playbackEnabled = true;'));
      expect(html, contains('map.setZoomAndCenter'));
      // 按线路着色的折线要收进 routePolylines，动画才能把它们压暗。
      expect(html, contains('routePolylines.push(casing, line);'));
      expect(html, contains('strokeColor: route.color'));
      // 底部留出播放条的高度；比例尺和工具栏也要抬到播放条上面。
      expect(html, contains('let activeFitPadding = [48, 150, 48, 48];'));
      expect(
        html,
        contains('map.setFitView(hitLines, false, activeFitPadding)'),
      );
      expect(
        html,
        contains(
          "new AMap.Scale({ position: 'LB', offset: [15, 130 + activePlaybackBottomInset] })",
        ),
      );
      expect(
        html,
        contains(
          "new AMap.ToolBar({ position: 'RB', offset: [15, 130 + activePlaybackBottomInset] })",
        ),
      );
      expect(html, contains('window.TripMapApplyAnimation = (payload) =>'));
      expect(
        html,
        contains('window.TripMapBeforeMapRebuild = teardownAnimation;'),
      );
      expect(html, contains('window.TripMapApplyAnimation(payload);'));
      // 站点圆点按简图的样式画：办客站带中心点、通过站是小空心圈。
      expect(html, contains('pb-station-dot is-pass'));
      expect(html, contains('pb-station-dot-core'));
      expect(html, contains('stop.kind === \'pass\''));
      // 换线 / 通过 / 停靠三种站点都有类型提示：悬停出冒泡，点击弹窗也写一遍。
      expect(html, contains('pb-station-tip'));
      expect(html, contains("'通过站' : '停靠站'"));
      expect(html, contains("tags.push('换线')"));
      expect(html, contains('lineChangeAt(index)'));
      expect(html, contains('stationPopup(stop, index)'));
      // 换线写明上一条线与下一条线；气泡靠 marker 事件开关，不靠 DOM 悬停。
      expect(html, contains("' → '"));
      expect(html, contains('pb-station-tip-line'));
      expect(html, contains("marker.on('mouseover'"));
      expect(html, contains("marker.on('mouseout'"));
      // 播放时列车经过站点自动冒泡，按停靠 / 通过 / 到达区分。
      expect(html, contains('pb-announce'));
      expect(html, contains('announceStation(boundary)'));
      expect(html, contains("'停靠 ' + stop.name"));
      // 停靠气泡和播放条状态一样，到点后面接「-停N分」，没有时长就不拼。
      expect(html, contains("'-停' + dwell + '分'"));
      expect(html, contains("'通过 ' + stop.name"));
      expect(html, contains("'到达 ' + stop.name"));
      // 进度条轨道按线路分段着色，滑块圆点跟随当前线路颜色。
      expect(html, contains("'--track'"));
      expect(html, contains("'linear-gradient(to right, '"));
      expect(html, contains("'--thumb', color"));
      expect(html, contains('var(--track'));
      expect(html, contains('var(--thumb'));
      // 地图上站点只是参照，圆点要小一点，别把线路盖住。
      expect(html, contains('width: 10px; height: 10px; border: 1.5px solid'));
      expect(html, contains('width: 4.5px; height: 4.5px; margin: -2.25px'));
      expect(html, contains('width: 7px; height: 7px; border-width: 1.5px'));
      // 播放条的文本/滑杆按值去重：滑杆用 0–1000 的细档单独判，百分比文字只在
      // 整数变化时重排，动画不会因为每帧改 DOM 而卡顿。
      expect(html, contains('bottom: 12px; z-index: 300;'));
      expect(html, contains('const sliderPos = Math.max(0, Math.min(1000,'));
      expect(html, contains('if (sliderPos !== lastSliderPos)'));
      expect(html, contains('if (percent !== lastPercent)'));
      // 摄像机不再靠「过渡没做完就锁住」和冷却时间：每帧把级别和中心一次写入，
      // 级别指数逼近，跟随锚点用更短的时间常数。旧的 camBusy / 冷却 / 死区
      // 会把跟随切成 6Hz 且缩放期间不跟车，正是「一卡一卡」的来源。
      expect(html, contains('map.setZoomAndCenter(zoom, center, true)'));
      expect(html, isNot(contains('camBusy')));
      expect(html, isNot(contains('camCoolUntil')));
      // 级别稳定时纯跟随只平移，不走缩放通道。
      expect(html, contains('map.setCenter(center);'));
      expect(html, contains('Math.exp(-dt / Math.max(60, camDuration() / 3))'));
      expect(html, contains('Math.exp(-dt / 90)'));
      // 倍率如实换算成级别，不再额外乘增益：设置里写 2x 画面就是 2 倍。
      expect(html, isNot(contains('camZoomGain')));
      expect(
        html,
        contains(
          'const camZoomLevels = (mult) => Math.log(camScale(mult)) / Math.LN2;',
        ),
      );
      // 到站视角按站类型夹住可见高度：倍率相对「铺满整条行程」，1974km 的
      // 行程算出来约 166km，站和线都看不清；长短行程要落在同一尺度上。
      expect(html, contains('const CAM_STOP_SPAN_KM = 30;'));
      expect(html, contains('const CAM_TERMINAL_SPAN_KM = 18;'));
      expect(html, contains('const CAM_JUNCTION_SPAN_KM = 22;'));
      expect(html, contains('const CAM_MIN_SPAN_KM = 4;'));
      expect(html, contains('const camSpanLevel = (spanKm) =>'));
      expect(html, contains('const camSpanCapOf = (index) =>'));
      expect(
        html,
        contains(
          'target = Math.max(target, camSpanLevel(camSpanCapOf(focus)));',
        ),
      );
      expect(
        html,
        contains('target = Math.min(target, camSpanLevel(CAM_MIN_SPAN_KM));'),
      );
      // 放大区按实时秒数折算：固定里程时，长区间在高速档下几秒就冲过上限，
      // 整趟只在最开始缩放一次。按秒数折算后每个站都能在到站前放大。
      expect(html, contains('const CAM_ZONE_SECONDS = 4;'));
      expect(html, contains('const camKmPerSecond = (moveIndex) =>'));
      expect(
        html,
        contains('const byTime = camKmPerSecond(approach) * CAM_ZONE_SECONDS;'),
      );
      expect(
        html,
        contains(
          'const byGap = Number.isFinite(gap) && gap > 0 ? gap * share : Infinity;',
        ),
      );
      // 高速档下放大区域只停留一两秒就不放大，避免到站前后反复抽动；阈值跟着
      // 过渡时长走，用户把过渡调慢后不会刚放大就缩回。
      expect(
        html,
        contains('let realMsLeft = edge / simSpeed / speeds[speedIndex];'),
      );
      expect(
        html,
        contains('realMsLeft < Math.max(500, camDuration() * 0.8)) {'),
      );
      // 剩余时间要算到放大区另一端的边缘：按「离最近边界多远」会在站心取最大、
      // 两端归零，门槛只在贴着站的瞬间成立，镜头永远来不及动。
      expect(
        html,
        contains('camRadius(focus) + camStopDistance[focus] - distance'),
      );
      // 始发/终到只有一侧，放大区可以用满整段，否则可用时间只剩半段。
      expect(
        html,
        contains(
          'const share = index === 0 || index === stops.length - 1 ? 1 : 0.5;',
        ),
      );
      // 停站时里程不变、时间照走：把剩余停站时间算进来，列车停着镜头不会缩回去；
      // 终到之后保持终到视角，不再回到普通区间。
      expect(html, contains('state.stop === focus && state.phase !=='));
      expect(
        html,
        contains(
          'const dwellFrom = Math.max(currentMs, stopArrival(stops[focus]));',
        ),
      );
      expect(html, contains("if (state.phase !== 'end' &&"));
      // 连续停站/连续换线：两次放大之间至少要隔「冷却时间」，冷却期内被跳过
      // 的站之后不再补放大。
      expect(
        html,
        contains(
          'const CAM_COOLDOWN_MS = Math.max(0, Number(view.cooldownMs) || 0);',
        ),
      );
      expect(html, contains('let camLastZoomAt = -Infinity;'));
      expect(
        html,
        contains('if (Date.now() - camLastZoomAt < CAM_COOLDOWN_MS) {'),
      );
      expect(html, contains('"cooldownMs":1500'));
      // 两站放大区域重叠时离得近的优先，换线/起终到只在同样近时压过经停站，
      // 远方的换线站不会抢掉脚下经停站的放大。
      expect(
        html,
        contains(
          'if (gap < bestGap || (gap === bestGap && priority > bestPriority)) {',
        ),
      );
      // 基准缩放要等底图 fitView 生效后再读，否则自动缩放会拿初始的 4.5 级做
      // 基准，到站时反而越缩越远。
      expect(html, contains('let camBaseZoom = map.getZoom();'));
      expect(html, contains('const camCalibrate'));
      expect(html, contains('const CAM_MAX_ZOOM = 17.5;'));
      // 跟随模式只剩图标居中，智能跟随的分支已经删掉。
      expect(html, contains("const following = view.follow === 'centered';"));
      expect(html, isNot(contains('smart')));
      // 初始倍率要真正作用到基准级别上：整条行程铺满视野太小，普通区间
      // 的默认视角按用户设置的初始倍率放大。
      expect(html, contains('camZoomLevels(view.initialZoom)'));
      // 地图 API 返回 LngLat 对象、路径点是数组；插值前要统一成数组，
      // 否则按下标取到 undefined，锚点变 NaN，镜头只缩放不平移
      // （表现为「居中跟随没生效」）。
      expect(html, contains('const camToPoint = (value) =>'));
      expect(html, contains("if (typeof value.getLng === 'function')"));
      expect(html, contains('return camToPoint(map.containerToLngLat('));
      // 播放条压在底部：可见区域的高度按实测的播放条高度扣掉，不能用画布中心。
      expect(html, contains('let camPadBottom = 0;'));
      expect(html, contains('const camVisibleCenter = () =>'));
      // 播放条高度只有运行起来才量得到：先按实测值重新 fitView，再把整条线路
      // 的可见区域中心缩放后放回可见区域中心，初始视角不会被条子吃掉一截。
      expect(
        html,
        contains(
          'const camFitTargets = routePolylines.length ? routePolylines : null;',
        ),
      );
      expect(
        html,
        contains(
          'map.setFitView(camFitTargets, true, [camFitPadding[0], camPadBottom, camFitPadding[2], camFitPadding[3]])',
        ),
      );
      // 播放前是整条线路铺满可见区域，初始倍率不在这里生效；点播放后
      // 由 camUpdate 从 camFitZoom 平滑拉到 camBaseZoom。
      expect(html, contains('const camApplyInitial = () =>'));
      expect(
        html,
        contains('camApply(camFitZoom, camLift(anchor, camFitZoom), null)'),
      );
      expect(html, contains('let camFitZoom = camBaseZoom;'));
      // 镜头出错只停镜头，不能把播放循环一起带走。
      expect(html, contains('camFailed = true;'));
      expect(html, contains('if (!camFailed) {'));
      // 播放键按下即切换：内嵌 WebView 的第一次点击有时只用于聚焦。
      expect(
        html,
        contains("pbToggle.addEventListener('pointerdown', (event) => {"),
      );
      expect(html, contains('let skipNextClick = false;'));
      // 缩放与跟随时中心要抬到可见区域正中，所以 lift 要按缩放后的级别折算。
      expect(html, contains('const camLift = (point, nextZoom) =>'));
      expect(
        html,
        contains('camApply(camZoom, camLift(camAnchor, camZoom), camAnchor)'),
      );
      expect(html, contains('if (!camStarted) return;'));
      expect(html, contains('camStarted = true;'));
      expect(html, contains("window.addEventListener('resize'"));
      expect(html, contains('"initialZoom":'));
      // 列车图标：圆点按 border-box 算尺寸，圆心才落在锚点上；箭头停站时
      // 朝下一段而不是拨回正北，圆点和箭头不会看起来错开。
      expect(
        html,
        contains(
          'box-sizing: border-box; width: 12px; height: 12px; border: 2px solid',
        ),
      );
      expect(html, contains('angle: bearingAt(moves[0], 0)'));
      expect(html, contains('angle: index < moves.length - 1'));
    });

    test('隐藏不停靠站时始终保留接算站，不再有独立开关', () {
      final html = animatedHtml(nonStopDisplay: NonStopStationDisplay.hidden);
      expect(html, contains('"nonStopDisplay":"hidden"'));
      expect(html, isNot(contains('showJunction')));
      expect(html, contains("view.nonStopDisplay === 'hidden'"));
      expect(html, contains('!junction'));
    });

    // 浅色模式下播放条、冒泡和车站弹窗要整体翻成白底深字，深色模式保持原样。
    test('播放条跟随深浅色主题', () {
      final light = animatedHtml();
      expect(light, contains('.pb { background: rgba(255,255,255,.96)'));
      expect(
        light,
        contains('.pb-station-tip { border-color: rgba(22,24,28,.12)'),
      );
      expect(
        light,
        contains('.pb-announce { border-color: rgba(22,24,28,.12)'),
      );

      final dark = buildAmapHtml(
        [route()],
        darkMode: true,
        backgroundColor: '#0B1220',
        showStationMarkers: false,
        colorByRoute: true,
        tripLinks: false,
        animation: plan(),
      );
      expect(dark, isNot(contains('rgba(255,255,255,.96)')));
      expect(dark, contains('.pb { position: absolute'));
    });

    // 单趟行程的详情地图不需要从线上点出车次与日期：透明命中线只留给
    // fitView 用，点击一律不挂。
    test('tripLinks 为假时不挂线路点击弹窗', () {
      final html = animatedHtml();
      expect(html, contains('const tripLinks = false;'));
      expect(
        html,
        contains("if (activeTripLinks) hitLine.on('click', openRoutePopup);"),
      );
      expect(html, contains("cursor: activeTripLinks ? 'pointer' : 'default'"));
      // 宿主之后仍可运行时就地切换弹窗链接。
      expect(html, contains('let activeTripLinks = tripLinks;'));
    });

    // 往回拖进度条时，画到后面的「已走过」折线必须收回去；否则轨迹只增不减，
    // 往回拖剩下一条残线。高德 2.0 的 Polyline#setPath([]) 会走 error 分支、
    // 保留旧几何，清空只能把折线从地图上摘掉。
    test('未走过的区间把折线从地图上摘掉，而不是 setPath 空数组', () {
      final html = animatedHtml();
      expect(html, isNot(contains('setPath([])')));
      expect(html, isNot(contains('clearDrawn')));
      expect(html, contains('map.remove([entry.casing, entry.line]);'));
      expect(html, contains('map.add([entry.casing, entry.line]);'));
      // 一开始不入图：没走过的区间不该有折线对象占着渲染层。
      expect(html, contains('shown: false'));
    });

    // 停站跨过下一段发车时刻时，以前只按「下一段是否已发车」判断停站，列车
    // 位置留在上一站，轨迹却把下一段整段画满——每个停站后面都拖着一截残线。
    test('停站按本段到点判断，不依赖下一段的发车时刻', () {
      final html = animatedHtml();
      expect(
        html,
        contains("phase: index === moves.length - 1 ? 'end' : 'dwell',"),
      );
      expect(html, isNot(contains('timeMs < moves[index + 1].start')));
    });

    // 已经走完、当前时刻又不在它这段里的区间要整段画满；还没走到的区间里程为
    // 0，由 applyDrawn 摘掉折线。停在站上过一会儿才发车时也不会多出一截。
    test('走完的区间整段画满，没到的区间摘掉折线', () {
      final html = animatedHtml();
      expect(html, contains('distance = moves[index].length + 0.001;'));
      expect(html, contains("(index === state.move && state.phase !== 'run')"));
      expect(html, contains('if (distance <= 0) {'));
    });

    test('带动画的脚本括号同样配平', () {
      final match = RegExp(r'<script>\n([\s\S]*?)\n\s*</script>')
          .firstMatch(animatedHtml());
      expect(match, isNotNull, reason: '没找到内联的 <script> 块');
      expectBalancedBrackets(match!.group(1)!);
    });

    // 站名是用户录入的，可能带尖括号；动画 JSON 同样要按 \u003c 转义，否则
    // 站名里的 `</script>` 会提前截断脚本。
    test('动画 JSON 也做尖括号转义', () {
      final hostile = TripAnimationPlan(
        departure: plan().departure,
        arrival: plan().arrival,
        utcOffsetMinutes: 480,
        sourceLabel: '</script>',
        stops: plan().stops,
        moves: plan().moves,
      );
      final escaped = buildAmapHtml(
        [route()],
        darkMode: false,
        backgroundColor: '#FFFFFF',
        showStationMarkers: false,
        animation: hostile,
      );
      expect(escaped, contains(r'\u003c/script>'));
    });
  });

  group('反向查到的折线要掉头', () {
    // 管线每段只存一个走向，一趟车走过的方向不一定就是那一行。这时用反向键命中的折线
    // 必须倒过来再交给渲染层，否则它会被当成 from→to 的点列，首尾各被补上一个站坐标，
    // 画成「站间直线 + 倒着走的真轨 + 站间直线」的往返折返。
    final forward = {
      '京沪高速线|北京|济南西': [
        [39.9022, 116.4211],
        [38.5, 116.6],
        [37.5, 116.75],
        [36.67, 116.89],
      ],
    };

    test('findOriented 命中反向键时把点序倒过来', () {
      final tracks = _indexWith(forward);

      final direct = tracks.findOriented('京沪高速线', '北京', '济南西')!;
      expect(direct.first, [39.9022, 116.4211]);
      expect(direct.last, [36.67, 116.89]);

      final reversed = tracks.findOriented('京沪高速线', '济南西', '北京')!;
      expect(reversed.first, [36.67, 116.89]);
      expect(reversed.last, [39.9022, 116.4211]);
    });

    test('反向乘车的行程贴着轨道，不来回折返', () {
      final index = StationCoordinateIndex.fromCsv(csv);
      // 库里只有北京→济南西这一行，这趟车走的是反方向。
      final tracks = _indexWith(forward);

      ({List<StationCoordinate> points, double km}) routeOf(
        int id,
        String fromStation,
        String toStation,
      ) {
        final trip = _trip(
          id: id,
          date: DateTime(2026, 1, 1),
          fromStation: fromStation,
          toStation: toStation,
        );
        final data = TripMapService.buildData(
          [trip],
          index,
          journeyStations: {
            trip.clientId: JourneyStations(
              stations: [fromStation, toStation],
              legRouteNames: const ['京沪高速铁路'],
            ),
          },
          tracks: tracks,
        );
        final points = data.routes.single.points;
        var km = 0.0;
        for (var index = 0; index < points.length - 1; index++) {
          km += _distanceKm(points[index], points[index + 1]);
        }
        return (points: points, km: km);
      }

      final forwardRoute = routeOf(43, '北京站', '济南西站');
      final reverseRoute = routeOf(44, '济南西站', '北京站');

      expect(reverseRoute.points, hasLength(4));
      expect(reverseRoute.points.first.latitude, 36.67);
      expect(reverseRoute.points.last.latitude, 39.9022);
      // 折返会在首尾各拉一条 300km 的直线，路径长度直接多出一倍多；贴住轨道则长度不变。
      expect(reverseRoute.km, closeTo(forwardRoute.km, 0.01));
    });
  });
}

double _distanceKm(StationCoordinate a, StationCoordinate b) {
  const radius = 6371.0088;
  final latitude1 = a.latitude * math.pi / 180;
  final latitude2 = b.latitude * math.pi / 180;
  final deltaLatitude = latitude2 - latitude1;
  final deltaLongitude = (b.longitude - a.longitude) * math.pi / 180;
  final h =
      math.pow(math.sin(deltaLatitude / 2), 2) +
      math.cos(latitude1) *
          math.cos(latitude2) *
          math.pow(math.sin(deltaLongitude / 2), 2);
  return 2 * radius * math.asin(math.sqrt(h));
}

/// 扫一遍 JS，跳过字符串字面量与 `//` 注释，检查 `()`、`[]`、`{}` 是否配平。
///
/// 只管括号对不对得上——漏个分号、写错个属性名它看不出来，那种错得靠浏览器。
void expectBalancedBrackets(String source) {
  const openers = '([{';
  const closers = ')]}';
  const matching = {'(': ')', '[': ']', '{': '}'};
  final stack = <(String, int)>[];
  var line = 1;
  for (var index = 0; index < source.length; index++) {
    final char = source[index];
    if (char == '\n') {
      line++;
      continue;
    }
    if (char == "'" || char == '"') {
      index++;
      while (index < source.length) {
        final inner = source[index];
        if (inner == r'\') {
          index += 2;
          continue;
        }
        if (inner == '\n') line++;
        if (inner == char) break;
        index++;
      }
      continue;
    }
    if (char == '/' && index + 1 < source.length && source[index + 1] == '/') {
      while (index < source.length && source[index] != '\n') {
        index++;
      }
      continue;
    }
    if (openers.contains(char)) {
      stack.add((char, line));
      continue;
    }
    if (closers.contains(char)) {
      expect(stack, isNotEmpty, reason: '第 $line 行多出一个 $char（前面没有对应的开括号）');
      final (opened, openedLine) = stack.removeLast();
      expect(
        matching[opened],
        char,
        reason: '第 $line 行的 $char 和第 $openedLine 行的 $opened 对不上',
      );
    }
  }
  expect(
    stack,
    isEmpty,
    reason:
        '这些括号没闭合：'
        '${stack.map((entry) => '第 ${entry.$2} 行的 ${entry.$1}').join('、')}',
  );
}

/// 用 `线路名|起点站|终点站` 造一份轨道索引。
///
/// 键里的名字按 rail_tracks.db 里的原样写（线路名带「线」、站名不带「站」后缀），
/// 由 RailTrackIndex 自己归一化；polyline 走真实的 gzip(JSON) 编码，与管线一致。
RailTrackIndex _indexWith(Map<String, List<List<double>>> tracks) {
  final rows = <Map<String, Object?>>[];
  for (final entry in tracks.entries) {
    final parts = entry.key.split('|');
    rows.add({
      'route_name': parts[0],
      'from_station': parts[1],
      'to_station': parts[2],
      'polyline': gzip.encode(utf8.encode(jsonEncode(entry.value))),
    });
  }
  return RailTrackIndex.fromBatches(rows);
}

TripRecord _trip({
  required int id,
  required DateTime date,
  bool isRailTrip = true,
  String fromStation = '北京站',
  String toStation = '上海虹桥站',
  List<ViaRouteSegment>? segments,
  int? ticketId,
}) => TripRecord(
  id: id,
  ticketId: ticketId,
  trainNumber: 'G$id',
  fromStation: fromStation,
  toStation: toStation,
  departureTime: date,
  viaRouteSegments:
      segments ??
      const [
        ViaRouteSegment(
          routeName: '京沪高速铁路',
          fromStation: '北京站',
          toStation: '济南西站',
        ),
      ],
  isRailTrip: isRailTrip,
);
