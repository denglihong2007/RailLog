import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/models/timetable_source.dart';

void main() {
  group('defaultTimetableSource', () {
    // 北京时间 2026-12-09 20:00。
    final now = DateTime.utc(2026, 12, 9, 12);

    test('在线查询窗口内（今天往前两天）用在线数据库', () {
      // 今天 12-09，在线窗口从 12-07 起。
      expect(
        defaultTimetableSource(DateTime(2026, 12, 9), now: now),
        TimetableSource.online,
      );
      expect(
        defaultTimetableSource(DateTime(2026, 12, 8), now: now),
        TimetableSource.online,
      );
      expect(
        defaultTimetableSource(DateTime(2026, 12, 7), now: now),
        TimetableSource.online,
      );
      expect(
        defaultTimetableSource(DateTime(2026, 12, 10), now: now),
        TimetableSource.online,
      );
    });

    test('窗口之前的日期用历史数据库', () {
      expect(
        defaultTimetableSource(DateTime(2026, 12, 6), now: now),
        TimetableSource.historical,
      );
      expect(
        defaultTimetableSource(DateTime(2019, 5, 1), now: now),
        TimetableSource.historical,
      );
    });

    test('站站查询的在线边界是今天', () {
      expect(
        defaultTimetableSource(
          DateTime(2026, 12, 9),
          now: now,
          stationQuery: true,
        ),
        TimetableSource.online,
      );
      for (final day in [8, 7, 6]) {
        expect(
          defaultTimetableSource(
            DateTime(2026, 12, day),
            now: now,
            stationQuery: true,
          ),
          TimetableSource.historical,
          reason: '12-$day',
        );
      }
    });

    test('按中国时区判断「今天」', () {
      // UTC 2026-12-08 17:00 已经是北京时间 12-09 01:00。
      final chinaMidnight = DateTime.utc(2026, 12, 8, 17);
      expect(
        defaultTimetableSource(DateTime(2026, 12, 7), now: chinaMidnight),
        TimetableSource.online,
      );
      expect(
        defaultTimetableSource(DateTime(2026, 12, 6), now: chinaMidnight),
        TimetableSource.historical,
      );
      expect(
        defaultTimetableSource(
          DateTime(2026, 12, 9),
          now: chinaMidnight,
          stationQuery: true,
        ),
        TimetableSource.online,
      );
      expect(
        defaultTimetableSource(
          DateTime(2026, 12, 8),
          now: chinaMidnight,
          stationQuery: true,
        ),
        TimetableSource.historical,
      );
    });

    test('忽略出行日期带的时间部分', () {
      expect(
        defaultTimetableSource(DateTime(2026, 12, 9, 23, 59), now: now),
        TimetableSource.online,
      );
    });
  });
}
