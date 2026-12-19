import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/models/discover_search_models.dart';
import 'package:raillog/src/models/railgo_models.dart';
import 'package:raillog/src/models/train_letter_category.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/models/via_route_segment.dart';
import 'package:raillog/src/services/discover_service.dart';
import 'package:raillog/src/services/railgo_links.dart';

void main() {
  group('车型比对口径', () {
    test('去掉括号说明、汉字与空白并统一大写', () {
      expect(normalizeDiscoverTrainModel('CR400BF-B'), 'CR400BF-B');
      expect(normalizeDiscoverTrainModel('25G (DC600V 供电)'), '25G');
      expect(normalizeDiscoverTrainModel('CR200J（长编）'), 'CR200J-A');
      expect(normalizeDiscoverTrainModel('25T 型'), '25T');
      expect(normalizeDiscoverTrainModel(' cr400af-z '), 'CR400AF-Z');
      expect(normalizeDiscoverTrainModel('CR200J3'), 'CR200J-A');
      expect(normalizeDiscoverTrainModel('cr200j1（长编）'), 'CR200J-A');
      expect(normalizeDiscoverTrainModel('CR200J1-C'), 'CR200J-C');
      expect(normalizeDiscoverTrainModel('CR200J-B'), 'CR200J-B');
      expect(normalizeDiscoverTrainModel('CR200J-C'), 'CR200J-C');
      expect(normalizeDiscoverTrainModel('CR200J-D'), 'CR200J-D');
      expect(normalizeDiscoverTrainModel('CR200J'), 'CR200J-A');
      expect(normalizeDiscoverTrainModel('CR200J-A'), 'CR200J-A');
    });
  });

  group('车次大全字头分类', () {
    final before = DateTime(2026, 12, 27);
    final cutover = DateTime(2026, 12, 28);

    test('2026-12-28 前乘坐的 T 记 N、K 与四位纯数字记 V', () {
      expect(trainLetterCategory('T1', before), 'N');
      expect(trainLetterCategory('K1', before), 'V');
      expect(trainLetterCategory('1461', before), 'V');
      expect(trainLetterCategory('G1', before), isNull);
      expect(trainLetterCategory('D1', before), isNull);
      expect(trainLetterCategory('C1', before), isNull);
      expect(trainLetterCategory('S1', before), isNull);
      expect(trainLetterCategory('14611', before), isNull);
    });

    test('2026-12-28 起 G、D、C、S、T、K 各记各的字头', () {
      expect(trainLetterCategory('G1', cutover), 'G');
      expect(trainLetterCategory('D1', cutover), 'D');
      expect(trainLetterCategory('C1', cutover), 'C');
      expect(trainLetterCategory('S1', cutover), 'S');
      expect(trainLetterCategory('T1', cutover), 'T');
      expect(trainLetterCategory('K1', cutover), 'K');
      expect(trainLetterCategory('1461', cutover), isNull);
    });

    test('Z、Y、N、V 任何日期都保留，其它字头不计入', () {
      for (final date in [before, cutover]) {
        expect(trainLetterCategory('Z1', date), 'Z');
        expect(trainLetterCategory('Y1', date), 'Y');
        expect(trainLetterCategory('N1', date), 'N');
        expect(trainLetterCategory('V1', date), 'V');
        expect(trainLetterCategory('L1', date), isNull);
        expect(trainLetterCategory('', date), isNull);
        expect(trainLetterCategory(null, date), isNull);
      }
    });

    test('车次号先去掉次、空白与斜杠后的号对', () {
      expect(trainLetterCategory('G 5次', cutover), 'G');
      expect(trainLetterCategory('d1/D2', cutover), 'D');
      expect(trainLetterCategory('t1/T2', before), 'N');
      expect(trainLetterCategory('k1/K2', before), 'V');
    });
  });

  group('客运段比对口径', () {
    test('不同写法归到同一担当地点', () {
      expect(discoverCompanyLocationKey('上海客运段'), '上海');
      expect(discoverCompanyLocationKey('上局上海段'), '上海');
      expect(discoverCompanyLocationKey('京局北京客运段'), '北京');
      expect(discoverCompanyLocationKey('中国铁路北京局集团有限公司北京客运段'), '北京');
      expect(discoverCompanyLocationKey('广铁长沙段'), '长沙');
      expect(discoverCompanyLocationKey('广九客运段'), '广九');
      expect(discoverCompanyLocationKey('广铁广九段'), '广九');
      expect(discoverCompanyLocationKey('成都局重庆客运段'), '重庆');
      expect(discoverCompanyLocationKey('乌局库尔勒段'), '库尔勒');
    });

    test('只有路局、没有客运段时不当成任何客运段', () {
      expect(discoverCompanyLocationKey('中国铁路上海局集团有限公司'), '');
      expect(discoverCompanyLocationKey('暂无'), '');
    });
  });

  group('历史行程体验画像', () {
    final trips = [
      TripRecord(
        id: 1,
        trainNumber: 'G1',
        rollingStock: 'CR400BF-B-5601',
        companyName: '上局上海段',
        fromStation: '北京南',
        toStation: '上海虹桥',
        departureTime: DateTime(2026, 6, 1, 8),
        viaRouteSegments: const [
          ViaRouteSegment(
            routeName: '京沪高速线',
            fromStation: '北京南',
            toStation: '上海虹桥',
            mileageKm: 1318,
          ),
        ],
      ),
      TripRecord(
        id: 2,
        trainNumber: 'K1',
        rollingStock: 'YZ25T 345678',
        companyName: '京局北京客运段',
        fromStation: '北京',
        toStation: '上海',
        departureTime: DateTime(2026, 6, 2, 8),
        viaRouteSegments: const [
          ViaRouteSegment(
            routeName: '京沪线',
            fromStation: '北京',
            toStation: '上海',
            mileageKm: 1463,
          ),
        ],
      ),
      TripRecord(
        id: 3,
        trainNumber: '汽车',
        rollingStock: 'CR400AF',
        companyName: '上海客运段',
        fromStation: '北京',
        toStation: '上海',
        departureTime: DateTime(2026, 6, 3, 8),
        isRailTrip: false,
        viaRouteSegments: const [],
      ),
    ];
    final history = DiscoverHistoryProfile.fromTrips(trips);

    test('车型按解析后的统计代码比对', () {
      expect(history.hasModel('CR400BF-B'), isTrue);
      expect(history.hasModel('25T (DC600V 供电)'), isTrue);
      expect(history.hasModel('CR400AF'), isFalse);
      expect(history.hasModel(''), isFalse);
    });

    test('客运段忽略路局与段名写法差异', () {
      expect(history.hasCompany('上海客运段'), isTrue);
      expect(history.hasCompany('北京客运段'), isTrue);
      expect(history.hasCompany('南京客运段'), isFalse);
      expect(history.hasCompany(''), isFalse);
    });

    test('经由线路只认原名，非铁路行程不参与', () {
      expect(history.hasRoute('京沪高速线'), isTrue);
      expect(history.hasRoute('京沪高速铁路'), isFalse);
      expect(history.hasRoute(' 京沪线 '), isTrue);
    });

    test('车型、承运单位与整条路线按历史行程累计次数', () {
      expect(history.modelCount('CR400BF-B'), 1);
      expect(history.modelCount('25T'), 1);
      expect(history.modelCount('CR400AF'), 0, reason: '非铁路行程不计入');
      expect(history.companyCount('上海客运段'), 1);
      expect(history.companyCount('北京客运段'), 1);
      expect(history.companyCount('南京客运段'), 0);
      expect(history.routeSequenceCount(['京沪高速线']), 1);
      expect(history.routeSequenceCount(['京沪线']), 1);
      expect(history.routeSequenceCount(['京沪高速线', '京沪线']), 0);

      final repeated = DiscoverHistoryProfile.fromTrips([
        TripRecord(
          id: 11,
          trainNumber: 'G3',
          fromStation: '北京南',
          toStation: '上海虹桥',
          departureTime: DateTime(2026, 6, 5, 8),
          viaRouteSegments: const [
            ViaRouteSegment(
              routeName: '京沪高速线',
              fromStation: '北京南',
              toStation: '济南西',
            ),
            ViaRouteSegment(
              routeName: '胶济客专线',
              fromStation: '济南西',
              toStation: '青岛',
            ),
          ],
        ),
        TripRecord(
          id: 12,
          trainNumber: 'G4',
          fromStation: '北京南',
          toStation: '上海虹桥',
          departureTime: DateTime(2026, 6, 6, 8),
          viaRouteSegments: const [
            ViaRouteSegment(
              routeName: '京沪高速线',
              fromStation: '北京南',
              toStation: '济南西',
            ),
            ViaRouteSegment(
              routeName: '胶济客专线',
              fromStation: '济南西',
              toStation: '青岛',
            ),
          ],
        ),
      ]);
      expect(
        repeated.routeSequenceCount(['京沪高速线', '胶济客专线']),
        2,
      );
      expect(repeated.routeSequenceCount(['京沪高速线']), 2);
    });

    test('完整线路序列按历史连续段匹配', () {
      final routeHistory = DiscoverHistoryProfile.fromTrips([
        TripRecord(
          id: 10,
          trainNumber: 'G2',
          fromStation: '北京南',
          toStation: '上海虹桥',
          departureTime: DateTime(2026, 6, 4, 8),
          viaRouteSegments: const [
            ViaRouteSegment(
              routeName: '京沪高速线',
              fromStation: '北京南',
              toStation: '济南西',
            ),
            ViaRouteSegment(
              routeName: '胶济客专线',
              fromStation: '济南西',
              toStation: '青岛',
            ),
            ViaRouteSegment(
              routeName: '青盐线',
              fromStation: '青岛',
              toStation: '盐城',
            ),
          ],
        ),
      ]);

      expect(routeHistory.hasRouteSequence(['京沪高速线']), isTrue);
      expect(
        routeHistory.hasRouteSequence(['京沪高速线', '胶济客专线']),
        isTrue,
      );
      expect(
        routeHistory.hasRouteSequence(['胶济客专线', '青盐线']),
        isTrue,
      );
      expect(
        routeHistory.hasRouteSequence(['胶济客专线', '京沪高速线']),
        isFalse,
      );
      expect(
        routeHistory.hasRouteSequence(['京沪高速线', '青盐线']),
        isFalse,
      );
      expect(routeHistory.hasRouteSequence([]), isFalse);
    });

    test('历史行程按各自出发日期归入车次字头类别', () {
      expect(history.trainLetterCategories, {'V'});
      expect(
        history.hasTrainLetterCategory('K2', DateTime(2026, 12, 1)),
        isTrue,
      );
      expect(
        history.hasTrainLetterCategory('T1', DateTime(2026, 12, 1)),
        isFalse,
      );
      expect(history.isTrainNovel('K1', DateTime(2026, 12, 1)), isFalse);
      expect(history.isTrainNovel('T1', DateTime(2026, 12, 1)), isTrue);
      expect(
        history.isTrainNovel('G1', DateTime(2026, 12, 1)),
        isFalse,
        reason: '改革前的 G 字头不归入任何类别',
      );
      expect(history.isTrainNovel('G1', DateTime(2027, 1, 1)), isTrue);
      expect(history.isTrainNovel('L1', DateTime(2027, 1, 1)), isFalse);
    });
  });

  group('车次新颖与筛选', () {
    DiscoverTrainEntry entry({
      bool trainNovel = false,
      bool modelNovel = false,
      bool companyNovel = false,
      bool routeSequenceNovel = false,
      int modelCount = 0,
      int companyCount = 0,
      int routeCount = 0,
      Set<String> novelRouteNames = const {},
      List<ViaRouteSegment> pathSegments = const [],
    }) => DiscoverTrainEntry(
      trainNumber: 'G1',
      trainType: '高速',
      car: 'CR400BF-B',
      runner: '上海客运段',
      bureauName: '京局',
      fromStation: '北京南',
      toStation: '上海虹桥',
      departTime: '07:00',
      arriveTime: '11:30',
      dayDiff: 0,
      durationText: '4时30分',
      pathSegments: pathSegments,
      novelRouteNames: novelRouteNames,
      routeSequenceNovel: routeSequenceNovel,
      trainNovel: trainNovel,
      modelNovel: modelNovel,
      companyNovel: companyNovel,
      modelCount: modelCount,
      companyCount: companyCount,
      routeCount: routeCount,
      departureSortMinutes: 420,
    );

    test('新颖类型由各项新颖状态汇总', () {
      final value = entry(
        trainNovel: true,
        modelNovel: true,
        novelRouteNames: {'京沪高速线', '沪宁城际线'},
        pathSegments: const [
          ViaRouteSegment(
            routeName: '京沪高速线',
            fromStation: '北京南',
            toStation: '上海虹桥',
          ),
        ],
      );
      expect(value.noveltyTypes, {
        DiscoverNoveltyType.train,
        DiscoverNoveltyType.model,
        DiscoverNoveltyType.route,
      });
      expect(value.noveltyScore, 4);
      expect(value.isNovel, isTrue);
      expect(value.routeNovel, isTrue);
      expect(value.matchesNoveltyTypes({}), isTrue);
      expect(value.matchesNoveltyTypes({DiscoverNoveltyType.company}), isFalse);
      expect(
        value.matchesNoveltyTypes({
          DiscoverNoveltyType.company,
          DiscoverNoveltyType.route,
        }),
        isFalse,
      );
      expect(
        value.matchesNoveltyTypes({
          DiscoverNoveltyType.train,
          DiscoverNoveltyType.route,
        }),
        isTrue,
      );
    });

    test('都不新颖的车次不属于任何新颖类型', () {
      final value = entry();
      expect(value.noveltyTypes, isEmpty);
      expect(value.noveltyScore, 0);
      expect(value.isNovel, isFalse);
      expect(value.matchesNoveltyTypes({DiscoverNoveltyType.train}), isFalse);
    });

    test('完整路径序列新颖时路径新颖，新线路另加一分', () {
      final newPath = entry(routeSequenceNovel: true);
      expect(newPath.routeNovel, isTrue);
      expect(newPath.isNovel, isTrue);
      expect(newPath.noveltyScore, 1);

      final withNewLine = entry(
        routeSequenceNovel: true,
        novelRouteNames: {'京沪高速线'},
      );
      expect(withNewLine.noveltyScore, 2);
      expect(withNewLine.routeNovel, isTrue);
    });

    test('已有次数综合分按三项乘积而非简单相加', () {
      final balanced = entry(modelCount: 3, companyCount: 3, routeCount: 3);
      final skewed = entry(modelCount: 8, companyCount: 1, routeCount: 1);
      expect(balanced.modelCount + balanced.companyCount + balanced.routeCount, 9);
      expect(skewed.modelCount + skewed.companyCount + skewed.routeCount, 10);
      expect(balanced.existingCountScore, 64);
      expect(skewed.existingCountScore, 36);
      expect(balanced.existingCountScore, greaterThan(skewed.existingCountScore));
      expect(entry().existingCountScore, 1);
    });
  });

  group('RailGo 车次网页链接', () {
    test('带 keyword 与 yyyyMMdd 日期参数', () {
      expect(
        railGoTrainWebUri('V7001', DateTime(2026, 12, 17)).toString(),
        'https://railgo.dev/#/train/result?keyword=V7001&date=20261217',
      );
      expect(
        railGoTrainWebUri('G 5', DateTime(2026, 1, 2)).toString(),
        'https://railgo.dev/#/train/result?keyword=G+5&date=20260102',
      );
    });
  });

  group('经由缓存键', () {
    test('起终点与总里程共同决定键', () {
      final key = DiscoverService.routeCacheKey(
        fromTelecode: 'vnp',
        toTelecode: 'aoh',
        totalMileage: 1318.0,
      );
      expect(key, 'VNP-AOH-1318.0');
      expect(
        DiscoverService.routeCacheKey(
          fromTelecode: 'VNP',
          toTelecode: 'AOH',
          totalMileage: 1318,
        ),
        key,
      );
      expect(
        DiscoverService.routeCacheKey(
          fromTelecode: 'VNP',
          toTelecode: 'AOH',
          totalMileage: 1319,
        ),
        isNot(key),
      );
      expect(
        DiscoverService.routeCacheKey(
          fromTelecode: 'VNP',
          toTelecode: 'SHH',
          totalMileage: 1318,
        ),
        isNot(key),
      );
    });
  });

  group('RailGo 响应解析', () {
    test('站到站车次解析时刻表与到发信息', () {
      final train = RailGoStsTrain.fromJson({
        'number': 'G5',
        'numberKind': 'G',
        'type': '高速',
        'bureauName': '京局',
        'runner': '上海客运段',
        'carOwner': '上海动车段',
        'car': 'CR400BF-B',
        'rundays': ['20261220'],
        'numberFull': ['G5'],
        'fromStationTelecode': 'BJP',
        'toStationTelecode': 'SHH',
        'fromPos': 0,
        'toPos': 4,
        'fromDepart': '07:40',
        'toArrive': '12:32',
        'dayDiff': 0,
        'passTime': '4时52分',
        'timetable': [
          {
            'station': '北京',
            'stationTelecode': 'BJP',
            'arrive': '07:40',
            'depart': '07:40',
            'day': 0,
            'distance': 0,
            'stopTime': 0,
            'runTime': 0,
          },
          {
            'station': '上海',
            'stationTelecode': 'SHH',
            'arrive': '12:32',
            'depart': '12:32',
            'day': 0,
            'distance': 1334,
            'stopTime': 0,
            'runTime': 292,
          },
        ],
      });

      expect(train.number, 'G5');
      expect(train.car, 'CR400BF-B');
      expect(train.runner, '上海客运段');
      expect(train.fromPos, 0);
      expect(train.toPos, 4);
      expect(train.timetable, hasLength(2));
      expect(train.timetable.last.distance, 1334);
      expect(train.timetable.last.toScheduleStop().mileage, 1334);
    });

    test('车站查询解析站点与本趟过站车', () {
      final query = RailGoStationQuery(
        station: RailGoStationInfo.fromJson({
          'name': '新余北',
          'telecode': 'xbg',
          'bureau': '南昌局',
          'belong': '宜春车务段',
          'city': '新余市',
          'province': '江西省',
        }),
        trains: [
          RailGoStationTrain.fromJson({
            'number': 'G485',
            'numberKind': 'G',
            'type': '高速',
            'arrive': '15:48',
            'depart': '15:51',
            'stopTime': 3,
            'indexStopThere': 13,
            'fromStation': {'station': '北京', 'stationTelecode': 'BJP'},
            'toStation': {'station': '南昌西', 'stationTelecode': 'NXG'},
          }),
        ],
      );

      expect(query.station.name, '新余北');
      expect(query.station.telecode, 'XBG');
      expect(query.trains.single.number, 'G485');
      expect(query.trains.single.arrive, '15:48');
      expect(query.trains.single.depart, '15:51');
      expect(query.trains.single.fromStationTelecode, 'BJP');
      expect(query.trains.single.toStationTelecode, 'NXG');
    });
  });
}
