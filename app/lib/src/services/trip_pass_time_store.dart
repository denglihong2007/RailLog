import 'dart:async';
import 'dart:convert';

import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/models/trip_schedule_times.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 用户为某条行程手动校准过的通过时刻与自补站时刻。
class TripPassTimeData {
  const TripPassTimeData({
    this.passOverrides = const {},
    this.customTimes = const {},
  });

  static const empty = TripPassTimeData();

  /// 键见 [stationOccurrenceKeys]，值是通过时刻。
  final Map<String, DateTime> passOverrides;

  /// 没有历史时刻的站，用户自己补的到发/通过时刻。
  final Map<String, StationScheduleTime> customTimes;

  bool get isEmpty => passOverrides.isEmpty && customTimes.isEmpty;
}

/// 把简图上手动编辑的通过时刻按行程存下来。
///
/// 时刻表矫正弹窗只改显示值、不写回历史库，但用户为通过站设的通过时间要参与动画
/// 时间轴，退出详情页再进来还得在，所以落在 shared_preferences 上，键是行程身份
/// （[TripRecord.clientId]，没有时退回车次 + 出发时刻 + 区间）。
class TripPassTimeStore {
  static const _prefix = 'trip_pass_times';

  static Future<TripPassTimeData> load(TripRecord trip) async {
    final preferences = await SharedPreferences.getInstance();
    final raw = preferences.getString(_keyFor(trip));
    if (raw == null || raw.isEmpty) return TripPassTimeData.empty;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return TripPassTimeData.empty;
      final pass = <String, DateTime>{};
      final custom = <String, StationScheduleTime>{};
      final passJson = decoded['pass'];
      if (passJson is Map) {
        passJson.forEach((key, value) {
          final parsed = value is String ? DateTime.tryParse(value) : null;
          if (parsed != null) pass[key.toString()] = parsed;
        });
      }
      final customJson = decoded['custom'];
      if (customJson is Map) {
        customJson.forEach((key, value) {
          if (value is! Map) return;
          DateTime? parse(Object? raw) =>
              raw is String ? DateTime.tryParse(raw) : null;
          final time = StationScheduleTime(
            arrival: parse(value['arrival']),
            departure: parse(value['departure']),
            passTime: parse(value['pass']),
            estimated: value['estimated'] == true,
          );
          if (time.arrival == null &&
              time.departure == null &&
              time.passTime == null) {
            return;
          }
          custom[key.toString()] = time;
        });
      }
      return TripPassTimeData(passOverrides: pass, customTimes: custom);
    } catch (_) {
      return TripPassTimeData.empty;
    }
  }

  static Future<void> save(TripRecord trip, TripScheduleOverlay overlay) async {
    final preferences = await SharedPreferences.getInstance();
    final pass = overlay.times?.passTimeOverrides ?? const <String, DateTime>{};
    final custom = overlay.customTimes;
    if (pass.isEmpty && custom.isEmpty) {
      unawaited(preferences.remove(_keyFor(trip)));
      return;
    }
    final payload = <String, Object?>{
      'pass': {
        for (final entry in pass.entries)
          entry.key: entry.value.toIso8601String(),
      },
      'custom': {
        for (final entry in custom.entries)
          entry.key: {
            'arrival': entry.value.arrival?.toIso8601String(),
            'departure': entry.value.departure?.toIso8601String(),
            'pass': entry.value.passTime?.toIso8601String(),
            'estimated': entry.value.estimated,
          },
      },
    };
    unawaited(preferences.setString(_keyFor(trip), jsonEncode(payload)));
  }

  static String _keyFor(TripRecord trip) {
    final clientId = trip.clientId;
    final identity = clientId.isNotEmpty
        ? clientId
        : [
            trip.trainNumber,
            trip.departureTime.toIso8601String(),
            trip.fromStation,
            trip.toStation,
          ].join('|');
    return '$_prefix|$identity';
  }
}
