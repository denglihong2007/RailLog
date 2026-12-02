import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/models/ticket_12306_order.dart';

void main() {
  group('12306 车票是否可导入', () {
    test('「已改签」是被改签作废的原票，不可导入', () {
      expect(_order(statusText: '已改签').canImport, isFalse);
    });

    test('「改签票」是改签后的新车票，可以导入', () {
      expect(_order(statusText: '改签票').canImport, isTrue);
    });

    test('邮件主题里的「改签」也按新车票导入', () {
      expect(_order(statusText: '改签').canImport, isTrue);
    });

    test('退票、变更到站与红字发票不可导入', () {
      for (final status in ['退票', '变更到站', '红字发票']) {
        expect(_order(statusText: status).canImport, isFalse, reason: status);
      }
    });
  });
}

Ticket12306Order _order({required String statusText}) => Ticket12306Order(
  id: 'id',
  sequenceNo: 'E123456789',
  startTime: DateTime(2026, 9, 1, 8),
  arriveTime: DateTime(2026, 9, 1, 12, 30),
  trainCode: 'G1',
  fromStation: '北京南',
  toStation: '上海虹桥',
  distance: 1318,
  passengerName: '李四',
  seatType: '二等座',
  coachName: '05',
  seatName: '12A',
  price: 553,
  statusText: statusText,
);
