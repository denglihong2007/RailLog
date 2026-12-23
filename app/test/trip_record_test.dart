import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/models/trip_record.dart';

void main() {
  group('TripRecord.fromMap', () {
    Map<String, dynamic> baseRow() => {
      'id': 1,
      'ticket_id': null,
      'client_id': 'c1',
      'owner_user_id': null,
      'train_number': 'G1',
      'created_at': DateTime(2026, 1, 1).toIso8601String(),
      'updated_at': DateTime(2026, 1, 1).toIso8601String(),
      'deleted_at': null,
      'rolling_stock': null,
      'company_name': null,
      'from_station': '北京南',
      'to_station': '上海虹桥',
      'departure_time': DateTime(2026, 1, 2).toIso8601String(),
      'arrival_time': null,
      'mileage_km': 1318.0,
      'via_route_segments': '',
      'seat_type': null,
      'seat_number': null,
      'price': 662.0,
      'is_rail_trip': 1,
      'is_local_only': 0,
      'notes': null,
      'group_name': null,
    };

    test('空串的经由线路按空列表处理', () {
      // 服务端在无有效经由时可能返回空串，不能让整批读取抛 FormatException。
      final trip = TripRecord.fromMap(baseRow());
      expect(trip.viaRouteSegments, isEmpty);
    });

    test('经由线路缺字段时不再抛异常', () {
      final row = baseRow()
        ..['via_route_segments'] =
            '[{"routeName":"京沪高速铁路","fromStation":"北京南",'
            '"toStation":"上海虹桥"}]';
      final trip = TripRecord.fromMap(row);
      expect(trip.viaRouteSegments, hasLength(1));
      expect(trip.viaRouteSegments.single.mileageKm, 0);
    });
  });
}
