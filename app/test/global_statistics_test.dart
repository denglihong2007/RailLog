import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/models/global_statistics.dart';

void main() {
  test('ElementRankingEntry 解析平均评分', () {
    final entry = ElementRankingEntry.fromJson({
      'rank': 1,
      'name': '济南西',
      'value': 12,
      'averageRating': 4.5,
    });

    expect(entry.rank, 1);
    expect(entry.name, '济南西');
    expect(entry.value, 12);
    expect(entry.averageRating, 4.5);
  });

  test('ElementRankingEntry 在没有评价时 averageRating 为空', () {
    final entry = ElementRankingEntry.fromJson({
      'rank': 2,
      'name': '济南',
      'value': 5,
      'averageRating': null,
    });

    expect(entry.averageRating, isNull);
  });

  test('旧版接口缺少 averageRating 字段时按无评分处理', () {
    final entry = ElementRankingEntry.fromJson({
      'rank': 3,
      'name': '京沪高铁',
      'value': 8,
    });

    expect(entry.averageRating, isNull);
  });

  test('SiteStatistics 解析全站出行指标', () {
    final site = SiteStatistics.fromJson({
      'total': 3,
      'thisYear': 2,
      'thisMonth': 1,
      'thisWeek': 0,
      'metrics': {
        'tripCount': 3,
        'speedKmh': _distributionJson(
          average: 120.5,
          sampleCount: 2,
          binWidth: 25,
          bins: [
            {'lower': 0, 'upper': 25, 'count': 1},
            {'lower': 25, 'upper': 50, 'count': 2},
          ],
        ),
        'mileageKm': _distributionJson(
          average: 350,
          sampleCount: 3,
          binWidth: 100,
        ),
        'unitPriceYuanPerKm': _distributionJson(
          average: 0.45,
          sampleCount: 2,
          binWidth: 0.1,
        ),
        'ticketPrice': _distributionJson(
          average: 260,
          sampleCount: 3,
          binWidth: 100,
        ),
        'durationMinutes': _distributionJson(
          average: 95,
          sampleCount: 2,
          binWidth: 60,
        ),
      },
    });

    expect(site.metrics.tripCount, 3);
    expect(site.metrics.hasSamples, isTrue);
    expect(site.metrics.speedKmh.average, 120.5);
    expect(site.metrics.speedKmh.sampleCount, 2);
    expect(site.metrics.speedKmh.binWidth, 25);
    expect(
      site.metrics.speedKmh.bins.map((bin) => bin.count).toList(),
      [1, 2],
    );
    expect(site.metrics.speedKmh.bins.last.upper, 50);
    expect(site.metrics.ticketPrice.bins, isEmpty);
  });

  test('最高一格为开区间时 upper 为空', () {
    final bin = SiteMetricBin.fromJson({
      'lower': 800,
      'upper': null,
      'count': 12,
    });

    expect(bin.lower, 800);
    expect(bin.upper, isNull);
    expect(bin.count, 12);
  });

  test('旧版接口缺少 metrics 字段时全站出行指标为空', () {
    final site = SiteStatistics.fromJson({
      'total': 3,
      'thisYear': 2,
      'thisMonth': 1,
      'thisWeek': 0,
    });

    expect(site.metrics.tripCount, 0);
    expect(site.metrics.hasSamples, isFalse);
    expect(site.metrics.speedKmh.average, isNull);
    expect(site.metrics.speedKmh.bins, isEmpty);
    expect(site.total, 3);
  });
}

Map<String, dynamic> _distributionJson({
  required double? average,
  required int sampleCount,
  required double binWidth,
  List<Map<String, dynamic>> bins = const [],
}) => {
  'average': average,
  'sampleCount': sampleCount,
  'binWidth': binWidth,
  'bins': bins,
};