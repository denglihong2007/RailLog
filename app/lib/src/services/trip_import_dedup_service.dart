import 'package:raillog/src/models/ticket_12306_order.dart';
import 'package:raillog/src/models/trip_duplicate.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/services/db_helper.dart';

/// 读取本地已有行程并返回与车票重复的键，导入页可注入假实现以便测试。
typedef ExistingOrderLookup = Future<Set<String>> Function(
  Iterable<Ticket12306Order> orders,
);

/// 三个导入入口共用的去重：把已获取的车票与本地已有行程比对。
///
/// 判据与「清理重复行程」一致——同一趟车、同一天、同一区间；票价、席位
/// 和里程都不参与。命中的车票仍然可以手动勾选导入，只是在列表里标记出来，
/// 并且默认不被「全选」选中。
abstract final class TripImportDedupService {
  /// 返回与本地已有行程重复的车票 [Ticket12306Order.dedupKey]。
  static Future<Set<String>> findExistingOrderKeys(
    Iterable<Ticket12306Order> orders,
  ) async {
    if (orders.isEmpty) return const {};
    final trips = await DbHelper.instance.getAllTrips();
    return matchExistingOrderKeys(orders, trips);
  }

  /// 纯比对逻辑，单独拆出来方便在测试里不碰数据库。
  static Set<String> matchExistingOrderKeys(
    Iterable<Ticket12306Order> orders,
    Iterable<TripRecord> trips,
  ) {
    final tripKeys = <String>{};
    for (final trip in trips) {
      if (!trip.isRailTrip) continue;
      final key = tripDuplicateKey(
        trainNumber: trip.trainNumber,
        fromStation: trip.fromStation,
        toStation: trip.toStation,
        departureTime: trip.departureTime,
      );
      if (key != null) tripKeys.add(key);
    }
    if (tripKeys.isEmpty) return const {};

    final existing = <String>{};
    for (final order in orders) {
      final key = tripDuplicateKey(
        trainNumber: order.trainCode,
        fromStation: order.fromStation,
        toStation: order.toStation,
        departureTime: order.startTime,
      );
      if (key != null && tripKeys.contains(key)) existing.add(order.dedupKey);
    }
    return existing;
  }
}
