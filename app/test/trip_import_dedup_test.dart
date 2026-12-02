import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/models/ticket_12306_order.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/services/trip_import_dedup_service.dart';

void main() {
  test('同车次、同日、同区间识别为已有行程', () {
    final order = _order(trainCode: 'G1', from: '北京南', to: '上海虹桥');
    final trips = [_trip(trainNumber: 'G1', from: '北京南站', to: '上海虹桥站')];

    expect(TripImportDedupService.matchExistingOrderKeys([order], trips), {
      order.dedupKey,
    });
  });

  test('日期或区间不同不算重复', () {
    final order = _order(trainCode: 'G1', from: '北京南', to: '上海虹桥');
    final trips = [
      _trip(
        trainNumber: 'G1',
        from: '北京南',
        to: '上海虹桥',
        departureTime: DateTime(2026, 9, 2, 8),
      ),
      _trip(trainNumber: 'G1', from: '北京南', to: '南京南'),
    ];

    expect(
      TripImportDedupService.matchExistingOrderKeys([order], trips),
      isEmpty,
    );
  });

  test('车次号对按归一化后的写法比对', () {
    final order = _order(trainCode: 'G1', from: '北京南', to: '上海虹桥');
    final trips = [_trip(trainNumber: ' g1次 ', from: '北京南', to: '上海虹桥')];

    expect(TripImportDedupService.matchExistingOrderKeys([order], trips), {
      order.dedupKey,
    });
  });

  test('非铁路行程不参与去重', () {
    final order = _order(trainCode: 'G1', from: '北京南', to: '上海虹桥');
    final trips = [
      _trip(trainNumber: 'G1', from: '北京南', to: '上海虹桥', isRailTrip: false),
    ];

    expect(
      TripImportDedupService.matchExistingOrderKeys([order], trips),
      isEmpty,
    );
  });
}

Ticket12306Order _order({
  required String trainCode,
  required String from,
  required String to,
}) => Ticket12306Order(
  id: trainCode,
  sequenceNo: 'E123456789',
  startTime: DateTime(2026, 9, 1, 8),
  arriveTime: DateTime(2026, 9, 1, 12, 30),
  trainCode: trainCode,
  fromStation: from,
  toStation: to,
  distance: 1318,
  passengerName: '李四',
  seatType: '二等座',
  coachName: '05',
  seatName: '12A',
  price: 553,
  statusText: '已支付',
);

TripRecord _trip({
  required String trainNumber,
  required String from,
  required String to,
  DateTime? departureTime,
  bool isRailTrip = true,
}) => TripRecord(
  id: 1,
  trainNumber: trainNumber,
  fromStation: from,
  toStation: to,
  departureTime: departureTime ?? DateTime(2026, 9, 1, 8),
  mileageKm: 1318,
  viaRouteSegments: const [],
  isRailTrip: isRailTrip,
);
