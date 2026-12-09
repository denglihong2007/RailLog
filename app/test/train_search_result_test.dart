import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/models/train_search_result.dart';

void main() {
  test('站站查询结果解析到发时刻', () {
    final result = TrainSearchResult.fromJson({
      'station_train_code': 'G1',
      'from_station': '北京南',
      'to_station': '上海虹桥',
      'train_no': 'G1',
      'depart_time': '06:20',
      'arrive_time': '10:54',
      'arrive_day_diff': 0,
      'origin_station': '北京南',
      'terminal_station': '杭州东',
    });

    expect(result.departTime, '06:20');
    expect(result.arriveTime, '10:54');
    expect(result.arriveDayDiff, 0);
    expect(result.hasScheduleTimes, isTrue);
    expect(result.originStation, '北京南');
    expect(result.terminalStation, '杭州东');
    expect(result.scheduleSummary, '06:20 → 10:54');
    expect(result.routeSummary, '北京南 → 杭州东');
  });

  test('没有始发终到信息时退回查询区间', () {
    final result = TrainSearchResult.fromJson({
      'station_train_code': 'G1',
      'from_station': '北京南',
      'to_station': '上海虹桥',
      'train_no': 'G1',
      'depart_time': '06:20',
      'arrive_time': '10:54',
    });

    expect(result.routeSummary, '北京南 → 上海虹桥');
  });

  test('跨天到达标出第几日', () {
    final result = TrainSearchResult.fromJson({
      'station_train_code': 'Z21',
      'from_station': '北京西',
      'to_station': '拉萨',
      'train_no': 'Z21',
      'depart_time': '19:48',
      'arrive_time': '11:46',
      'arrive_day_diff': 2,
    });

    expect(result.scheduleSummary, '19:48 → 第3日 11:46');
  });

  test('车次检索没有时刻时退回原摘要', () {
    final result = TrainSearchResult.fromJson({
      'station_train_code': 'G1',
      'from_station': '北京南',
      'to_station': '上海虹桥',
      'train_no': 'G1',
    });

    expect(result.departTime, isNull);
    expect(result.arriveTime, isNull);
    expect(result.arriveDayDiff, isNull);
    expect(result.scheduleSummary, '北京南 → 上海虹桥 G1');
  });

  test('拆号展示保留到发时刻', () {
    final result = TrainSearchResult.fromJson({
      'station_train_code': 'D111/D114',
      'from_station': '北京南',
      'to_station': '上海虹桥',
      'train_no': 'D111/D114',
      'train_codes': 'D111/D114',
      'depart_time': '08:00',
      'arrive_time': '13:30',
      'arrive_day_diff': 0,
      'origin_station': '北京南',
      'terminal_station': '上海虹桥',
    });

    final single = result.withTrainNumber('D114');
    expect(single.trainNumber, 'D114');
    expect(single.trainCodes, 'D111/D114');
    expect(single.departTime, '08:00');
    expect(single.arriveTime, '13:30');
    expect(single.arriveDayDiff, 0);
    expect(single.originStation, '北京南');
    expect(single.terminalStation, '上海虹桥');
  });
}
