import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/models/train_search_result.dart';
import 'package:raillog/src/services/train_service.dart';

String _leftTicketRow({
  required String trainNo,
  required String trainNumber,
  required String fromCode,
  required String toCode,
  required String startTime,
  required String arriveTime,
  required String duration,
  String originCode = '',
  String terminalCode = '',
  String startDate = '20261216',
}) {
  final fields = List<String>.filled(59, '');
  fields[2] = trainNo;
  fields[3] = trainNumber;
  fields[4] = originCode;
  fields[5] = terminalCode;
  fields[6] = fromCode;
  fields[7] = toCode;
  fields[8] = startTime;
  fields[9] = arriveTime;
  fields[10] = duration;
  fields[13] = startDate;
  return fields.join('|');
}

void main() {
  group('TrainService.earliestOnlineQueryDate', () {
    test('takes two days before today in China time', () {
      // 北京时间 2026-08-01 12:00。
      final now = DateTime.utc(2026, 8, 1, 4);
      expect(
        TrainService.earliestOnlineQueryDate(now: now),
        DateTime(2026, 7, 30),
      );
    });

    test('crosses the day boundary in China time', () {
      // UTC 2026-07-31 20:00 已是北京时间 08-01 04:00。
      final now = DateTime.utc(2026, 7, 31, 20);
      expect(
        TrainService.earliestOnlineQueryDate(now: now),
        DateTime(2026, 7, 30),
      );
    });
  });

  group('TrainService.parseLeftTicketBetweenRows', () {
    final stationNames = {
      'VNP': '北京南',
      'AOH': '上海虹桥',
      'BJP': '北京',
      'SHH': '上海',
      'HGH': '杭州东',
    };

    List<TrainSearchResult> parse(List<String> rows) {
      return TrainService.parseLeftTicketBetweenRows(
        rows,
        fromCode: 'VNP',
        toCode: 'AOH',
        stationNames: stationNames,
        fromStation: '北京南',
        toStation: '上海虹桥',
      );
    }

    test('drops same-city station results', () {
      final results = parse([
        _leftTicketRow(
          trainNo: '240000G1010A',
          trainNumber: 'G1',
          fromCode: 'VNP',
          toCode: 'AOH',
          startTime: '06:30',
          arriveTime: '11:24',
          duration: '04:54',
        ),
        _leftTicketRow(
          trainNo: '240000G5010A',
          trainNumber: 'G5',
          fromCode: 'BJP',
          toCode: 'SHH',
          startTime: '07:40',
          arriveTime: '12:32',
          duration: '04:52',
        ),
      ]);

      expect(results, hasLength(1));
      expect(results.single.trainNumber, 'G1');
    });

    test('carries departure/arrival times and the depart day', () {
      final results = parse([
        _leftTicketRow(
          trainNo: '760000Z55800',
          trainNumber: 'Z558',
          fromCode: 'VNP',
          toCode: 'AOH',
          startTime: '10:14',
          arriveTime: '23:19',
          duration: '13:05',
          originCode: 'VNP',
          terminalCode: 'HGH',
          startDate: '20261216',
        ),
      ]);

      final result = results.single;
      expect(result.departTime, '10:14');
      expect(result.arriveTime, '23:19');
      expect(result.arriveDayDiff, 0);
      expect(result.departureStation, '北京南');
      expect(result.arrivalStation, '上海虹桥');
      expect(result.lookupDate, DateTime(2026, 12, 16));
      expect(result.scheduleSummary, '10:14 → 23:19');
      expect(result.originStation, '北京南');
      expect(result.terminalStation, '杭州东');
      expect(result.routeSummary, '北京南 → 杭州东');
    });

    test('derives overnight and multi-day arrivals from the duration', () {
      final results = parse([
        _leftTicketRow(
          trainNo: '760000V105800',
          trainNumber: 'V1058',
          fromCode: 'VNP',
          toCode: 'AOH',
          startTime: '17:12',
          arriveTime: '07:05',
          duration: '13:53',
        ),
        _leftTicketRow(
          trainNo: '760000Z210A',
          trainNumber: 'Z21',
          fromCode: 'VNP',
          toCode: 'AOH',
          startTime: '19:48',
          arriveTime: '11:46',
          duration: '39:58',
        ),
      ]);

      expect(results[0].arriveDayDiff, 1);
      expect(results[0].scheduleSummary, '17:12 → 第2日 07:05');
      expect(results[1].arriveDayDiff, 2);
      expect(results[1].scheduleSummary, '19:48 → 第3日 11:46');
    });

    test('skips rows with 24:00 placeholder times', () {
      final results = parse([
        _leftTicketRow(
          trainNo: '240000G5490A',
          trainNumber: 'G549',
          fromCode: 'VNP',
          toCode: 'AOH',
          startTime: '24:00',
          arriveTime: '24:00',
          duration: '99:59',
        ),
      ]);

      expect(results, isEmpty);
    });

    test('sorts by departure time', () {
      final results = parse([
        _leftTicketRow(
          trainNo: 'a',
          trainNumber: 'G11',
          fromCode: 'VNP',
          toCode: 'AOH',
          startTime: '10:03',
          arriveTime: '14:39',
          duration: '04:36',
        ),
        _leftTicketRow(
          trainNo: 'b',
          trainNumber: 'G1',
          fromCode: 'VNP',
          toCode: 'AOH',
          startTime: '06:30',
          arriveTime: '11:24',
          duration: '04:54',
        ),
      ]);

      expect(results.map((result) => result.trainNumber), ['G1', 'G11']);
    });
  });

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
