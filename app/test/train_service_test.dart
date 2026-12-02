import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/models/train_search_result.dart';
import 'package:raillog/src/services/train_service.dart';

void main() {
  group('TrainService.trainQueryDates', () {
    final now = DateTime.utc(2026, 7, 31, 4);

    test('keeps a selected date inside the online window', () {
      final selected = DateTime(2026, 8, 5);

      expect(
        TrainService.trainQueryDates(selected, trainNumber: 'G1234', now: now),
        [selected],
      );
    });

    test('probes the full window for an old complete train number', () {
      final selected = DateTime(2025, 3, 3);
      final dates = TrainService.trainQueryDates(
        selected,
        trainNumber: 'G1234',
        now: now,
      );

      expect(dates, hasLength(24));
      expect(dates.first.weekday, selected.weekday);
      expect(dates.toSet(), hasLength(24));
      expect(dates, contains(DateTime(2026, 7, 29)));
      expect(dates, contains(DateTime(2026, 8, 21)));
    });

    test('uses one representative day for an incomplete train number', () {
      expect(
        TrainService.trainQueryDates(
          DateTime(2020),
          trainNumber: 'G',
          now: now,
        ),
        [DateTime(2026, 7, 31)],
      );
    });
  });

  group('TrainService 北京时间换算', () {
    // 2026-07-31T12:00Z 是北京时间当天 20:00。换算必须基于绝对时刻：
    // 如果直接给设备本地时间加 8 小时，日期会被推到 8 月 1 日。
    final beijingEvening = DateTime.utc(2026, 7, 31, 12);

    test('票价查询日期按绝对时刻换算', () {
      expect(
        TrainService.ticketPriceLookupDates(beijingEvening),
        [DateTime(2026, 8, 1), DateTime(2026, 8, 2)],
      );
    });

    test('票价查询日期不随 DateTime 的时区表示变化', () {
      expect(
        TrainService.ticketPriceLookupDates(beijingEvening.toLocal()),
        TrainService.ticketPriceLookupDates(beijingEvening),
      );
    });

    test('车次查询日期不随 DateTime 的时区表示变化', () {
      final selected = DateTime(2025, 3, 3);
      expect(
        TrainService.trainQueryDates(
          selected,
          trainNumber: 'G1234',
          now: beijingEvening.toLocal(),
        ),
        TrainService.trainQueryDates(
          selected,
          trainNumber: 'G1234',
          now: beijingEvening,
        ),
      );
    });
  });

  group('TrainService.parseTicketSeatPrices', () {
    test('treats a single second-class seat price as the no-seat price', () {
      final availability = TrainService.parseTicketSeatPrices('O000300000', '');

      expect(availability.seatOptions, hasLength(1));
      expect(availability.seatOptions.single.seatType, '二等座');
      expect(availability.seatOptions.single.price, 3);
      expect(availability.noSeatOption?.seatType, '二等座');
      expect(availability.noSeatOption?.price, 3);
      expect(availability.noSeatOption?.isNoSeat, isTrue);
    });

    test('uses a repeated second-class entry as the no-seat price', () {
      final availability = TrainService.parseTicketSeatPrices(
        'O003000000O002000000',
        '',
      );

      expect(availability.seatOptions.single.price, 30);
      expect(availability.noSeatOption?.price, 20);
    });

    test('prefers any repeated seat code over a single second-class code', () {
      final availability = TrainService.parseTicketSeatPrices(
        'O003000000M005000000M004000000',
        '',
      );

      expect(availability.seatOptions, hasLength(2));
      expect(availability.noSeatOption?.seatType, '一等座');
      expect(availability.noSeatOption?.price, 40);
    });
  });

  group('TrainService.normalizeTrainSuggestions', () {
    TrainSearchResult train(String number, {DateTime? lookupDate}) =>
        TrainSearchResult(
          trainNumber: number,
          departureStation: '始发站',
          arrivalStation: '终到站',
          trainNo: number,
          lookupDate: lookupDate,
        );

    test('keeps prefix matches and places the exact train first', () {
      final suggestions = TrainService.normalizeTrainSuggestions(' s55 ', [
        train('S551'),
        train('S55 次'),
        train('S550'),
        train('S54'),
      ]);

      expect(suggestions.map((result) => result.trainNumber), [
        'S55 次',
        'S550',
        'S551',
      ]);
    });

    test('deduplicates results, sorts naturally, and limits the list', () {
      final suggestions = TrainService.normalizeTrainSuggestions('S', [
        train('S500'),
        train('S50'),
        train('S5'),
        train('S50'),
      ], limit: 2);

      expect(suggestions.map((result) => result.trainNumber), ['S5', 'S50']);
    });

    test('does not treat slash-separated train numbers as aliases', () {
      final suggestions = TrainService.normalizeTrainSuggestions('G2', [
        train('G1/G2'),
        train('G20'),
        train('G3'),
      ]);

      expect(suggestions.map((result) => result.trainNumber), ['G20']);
    });
  });

  group('TrainService.splitCombinedTrainSuggestions', () {
    TrainSearchResult train(String number, {String? trainCodes}) =>
        TrainSearchResult(
          trainNumber: number,
          departureStation: '始发站',
          arrivalStation: '终到站',
          trainNo: number,
          trainCodes: trainCodes,
        );

    test('splits a combined train into every number matching the prefix', () {
      final split = TrainService.splitCombinedTrainSuggestions('G18', [
        train('G1885/G1888', trainCodes: 'G1885/G1888'),
      ]);

      expect(split.map((result) => result.trainNumber), ['G1885', 'G1888']);
      // 拆行只改展示号，规范号对留着，查站序仍能定位到这一趟车。
      expect(split.map((result) => result.trainCodes), [
        'G1885/G1888',
        'G1885/G1888',
      ]);
    });

    test('shows only the number that matches a complete query', () {
      final split = TrainService.splitCombinedTrainSuggestions('G1888', [
        train('G1888/G1885', trainCodes: 'G1885/G1888'),
      ]);

      expect(split.map((result) => result.trainNumber), ['G1888']);
    });

    test('keeps the pair when the number belongs to two different trains', () {
      final split = TrainService.splitCombinedTrainSuggestions('D8269', [
        train('D8269/D8272', trainCodes: 'D8269/D8272'),
        train('D8269/D8300', trainCodes: 'D8269/D8300'),
      ]);

      expect(split.map((result) => result.trainNumber), [
        'D8269/D8272',
        'D8269/D8300',
      ]);
    });

    test('leaves single-number trains untouched', () {
      final split = TrainService.splitCombinedTrainSuggestions('G2', [
        train('G2'),
        train('G20'),
      ]);

      expect(split.map((result) => result.trainNumber), ['G2', 'G20']);
    });
  });

  group('TrainService.selectHistoricalTrain', () {
    TrainSearchResult train(String number, {String? trainCodes}) =>
        TrainSearchResult(
          trainNumber: number,
          departureStation: '始发站',
          arrivalStation: '终到站',
          trainNo: number,
          trainCodes: trainCodes,
        );

    test('prefers the exact train number over a prefix match', () {
      final selected = TrainService.selectHistoricalTrain('G2', [
        train('G20'),
        train('G2'),
        train('G21'),
      ]);

      expect(selected?.trainNumber, 'G2');
    });

    test('normalizes spaces and the 次 suffix before matching', () {
      for (final query in [' d114 ', 'D114次', 'd114']) {
        expect(
          TrainService.selectHistoricalTrain(query, [
            train('D111'),
            train('D114'),
          ])?.trainNumber,
          'D114',
          reason: query,
        );
      }
    });

    test('returns null when nothing matches and fallback is off', () {
      expect(
        TrainService.selectHistoricalTrain(
          'G2',
          [train('D20')],
          fallbackToFirst: false,
        ),
        isNull,
      );
    });

    test('falls back to the first candidate when nothing matches', () {
      expect(
        TrainService.selectHistoricalTrain('G2', [
          train('D20'),
          train('D21'),
        ])?.trainNumber,
        'D20',
      );
    });

    test('returns null for an empty candidate list', () {
      expect(TrainService.selectHistoricalTrain('G2', const []), isNull);
    });

    test('matches a combined train by either number in the pair', () {
      // 检索接口把命中的号排在展示号前面：输入 G1888 时返回 G1888/G1885。
      expect(
        TrainService.selectHistoricalTrain('G1888', [
          train('G1888/G1885', trainCodes: 'G1885/G1888'),
        ], fallbackToFirst: false)?.trainNumber,
        'G1888/G1885',
      );
      expect(
        TrainService.selectHistoricalTrain('G1885', [
          train('G1885/G1888', trainCodes: 'G1885/G1888'),
        ], fallbackToFirst: false)?.trainNumber,
        'G1885/G1888',
      );
    });

    test('still prefers the exact single number over a combined pair', () {
      expect(
        TrainService.selectHistoricalTrain('D8269', [
          train('D8269/D8272', trainCodes: 'D8269/D8272'),
          train('D8269'),
        ], fallbackToFirst: false)?.trainNumber,
        'D8269',
      );
    });

    test('refuses a number shared by two different trains', () {
      expect(
        TrainService.selectHistoricalTrain('D8269', [
          train('D8269/D8272', trainCodes: 'D8269/D8272'),
          train('D8269/D8300', trainCodes: 'D8269/D8300'),
        ], fallbackToFirst: false),
        isNull,
      );
    });

    test('accepts the same combined train shown in either order', () {
      expect(
        TrainService.selectHistoricalTrain('G1888', [
          train('G1888/G1885', trainCodes: 'G1885/G1888'),
          train('G1885/G1888', trainCodes: 'G1885/G1888'),
        ], fallbackToFirst: false)?.trainNumber,
        'G1888/G1885',
      );
    });
  });

  group('TrainService.isConventionalTrain', () {
    final before = DateTime(2026, 11, 24, 23, 59);
    final after = DateTime(2026, 11, 25);

    test('recognizes Z/T/K/Y/L/N/A and pure digits before the cutover', () {
      for (final number in ['Z1', 'T1', 'K1', 'Y1', 'L1', 'N1', 'A1', '1461']) {
        expect(
          TrainService.isConventionalTrain(number, before),
          isTrue,
          reason: number,
        );
      }
      for (final number in ['G1', 'D1', 'C1', 'S1', 'V1']) {
        expect(
          TrainService.isConventionalTrain(number, before),
          isFalse,
          reason: number,
        );
      }
    });

    test('switches to Z/N/V/Y and drops T/K/L/A at the cutover', () {
      for (final number in ['Z1', 'N1', 'V1', 'Y1', '1461']) {
        expect(
          TrainService.isConventionalTrain(number, after),
          isTrue,
          reason: number,
        );
      }
      for (final number in ['T1', 'K1', 'L1', 'A1', 'G1', 'D1', 'C1', 'S1']) {
        expect(
          TrainService.isConventionalTrain(number, after),
          isFalse,
          reason: number,
        );
      }
    });

    test('normalizes spaces, the 次 suffix and train number pairs', () {
      expect(TrainService.isConventionalTrain(' k 123次', before), isTrue);
      expect(TrainService.isConventionalTrain('K123/T456', before), isTrue);
      expect(TrainService.isConventionalTrain('G1/D2', before), isFalse);
      expect(TrainService.isConventionalTrain('', before), isFalse);
    });
  });

  group('TrainService.shouldFetchRollingStock', () {
    final before = DateTime(2026, 1, 1);

    test('only fetches EMU data for non-conventional trains', () {
      expect(TrainService.shouldFetchRollingStock('G1', before), isTrue);
      expect(TrainService.shouldFetchRollingStock('D111/D114', before), isTrue);
      expect(TrainService.shouldFetchRollingStock('K123', before), isFalse);
      expect(TrainService.shouldFetchRollingStock('1461', before), isFalse);
      expect(TrainService.shouldFetchRollingStock('', before), isFalse);
    });
  });
}
