import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/models/via_route_reversal.dart';
import 'package:raillog/src/models/via_route_segment.dart';

ViaRouteSegment _segment(
  String route,
  String from,
  String to, {
  double mileage = 10,
}) => ViaRouteSegment(
  routeName: route,
  fromStation: from,
  toStation: to,
  mileageKm: mileage,
);

void main() {
  group('同一条线按相邻站逐段记录不算折返', () {
    // #31329（57021 宜良→开远）就是这样存的：19 段昆河线，每段只跨相邻两站。
    test('查不到站序时，相邻两段不判折返', () {
      expect(
        isReversalDeparture(
          previous: _segment('昆河线', '宜良', '羊街子', mileage: 7),
          current: _segment('昆河线', '羊街子', '狗街子', mileage: 7),
        ),
        isFalse,
      );
    });

    test('站序只覆盖两站时，相邻两段也不判折返', () {
      expect(
        isReversalDeparture(
          previous: _segment('昆河线', '宜良', '羊街子', mileage: 7),
          current: _segment('昆河线', '羊街子', '狗街子', mileage: 7),
          previousStations: const ['宜良', '羊街子'],
          currentStations: const ['羊街子', '狗街子'],
        ),
        isFalse,
      );
    });
  });

  test('行程 #31329 的 19 段昆河线逐段相邻，没有一段算折返', () {
    // 57021 宜良→开远，178 km。线路库里没有这些米轨站，站序读不到，
    // 全都会落到「查不到站序」的那条判据上。
    const stations = [
      '宜良', '羊街子', '狗街子', '滴水', '徐家渡', '禄丰村', '糯租', '大沙田',
      '西洱', '小河口', '盘溪', '热水塘', '西扯邑', '拉里黑', '巡检司', '灯笼山',
      '小龙潭', '打兔寨', '十里村', '开远',
    ];
    for (var index = 1; index < stations.length - 1; index++) {
      expect(
        isReversalDeparture(
          previous: _segment('昆河线', stations[index - 1], stations[index]),
          current: _segment('昆河线', stations[index], stations[index + 1]),
        ),
        isFalse,
        reason: '${stations[index - 1]}→${stations[index]}→${stations[index + 1]}'
            ' 被误判成折返',
      );
    }
  });

  group('原路折返', () {
    test('查不到站序时，原路退回上一段起点算折返', () {
      expect(
        isReversalDeparture(
          previous: _segment('陇海线', '灞桥', '西安'),
          current: _segment('陇海线', '西安', '灞桥'),
        ),
        isTrue,
      );
    });

    test('T7 西安换向：站序读得到时按站序确认', () {
      // 陇海线 新丰镇→…→灞桥→西安，折返后 西安→灞桥→田王 上西康线。
      expect(
        isReversalDeparture(
          previous: _segment('陇海线', '新丰镇', '西安', mileage: 35),
          current: _segment('陇海线', '西安', '田王', mileage: 22),
          previousStations: const ['新丰镇', '窑村', '灞桥', '西安'],
          currentStations: const ['西安', '灞桥', '田王'],
        ),
        isTrue,
      );
    });

    test('T7 西安换向：查不到站序时不猜（不退回起点的折返认不出来）', () {
      expect(
        isReversalDeparture(
          previous: _segment('陇海线', '新丰镇', '西安', mileage: 35),
          current: _segment('陇海线', '西安', '田王', mileage: 22),
        ),
        isFalse,
      );
    });

    test('站序读得到时，换线折返同样算折返', () {
      expect(
        isReversalDeparture(
          previous: _segment('宁西线西合段', '新丰镇', '西安', mileage: 35),
          current: _segment('陇海线', '西安', '灞桥', mileage: 10),
          previousStations: const ['新丰镇', '窑村', '灞桥', '西安'],
          currentStations: const ['西安', '灞桥'],
        ),
        isTrue,
      );
    });
  });

  group('不首尾相接就不是折返', () {
    test('上一段的终点不是下一段的起点', () {
      expect(
        isReversalDeparture(
          previous: _segment('陇海线', '灞桥', '西安'),
          current: _segment('陇海线', '咸阳', '灞桥'),
        ),
        isFalse,
      );
    });

    test('线路名不同且查不到站序时不猜', () {
      expect(
        isReversalDeparture(
          previous: _segment('陇海线', '灞桥', '西安'),
          current: _segment('宁西线西合段', '西安', '灞桥'),
        ),
        isFalse,
      );
    });

    test('手写线路（线路名空）不算折返', () {
      expect(
        isReversalDeparture(
          previous: _segment('', '灞桥', '西安'),
          current: _segment('', '西安', '灞桥'),
        ),
        isFalse,
      );
    });
  });

  test('站名结尾的「站」字不影响判断', () {
    expect(
      isReversalDeparture(
        previous: _segment('陇海线', '灞桥站', '西安'),
        current: _segment('陇海线', '西安站', '灞桥'),
      ),
      isTrue,
    );
  });
}
