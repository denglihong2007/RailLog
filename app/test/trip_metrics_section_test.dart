import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/models/dashboard_trip_entry.dart';
import 'package:raillog/src/models/trip_metrics_statistics.dart';
import 'package:raillog/src/theme/app_theme.dart';
import 'package:raillog/src/widgets/trip_metrics_section.dart';

DashboardTripEntry _trip({
  required int id,
  required double mileageKm,
  required double price,
  required Duration? duration,
  bool isRailTrip = true,
}) {
  final departure = DateTime(2026, 1, id);
  return DashboardTripEntry(
    id: id,
    trainNumber: 'G$id',
    fromStation: '北京南',
    toStation: '上海虹桥',
    departureTime: departure,
    arrivalTime: duration == null ? null : departure.add(duration),
    mileageKm: mileageKm,
    seatType: '二等座',
    seatNumber: '5车12A号',
    price: price,
    isRailTrip: isRailTrip,
  );
}

void main() {
  final trips = [
    _trip(
      id: 1,
      mileageKm: 1000,
      price: 500,
      duration: const Duration(hours: 5),
    ),
    _trip(
      id: 2,
      mileageKm: 100,
      price: 50,
      duration: const Duration(minutes: 30),
    ),
  ];

  Future<void> pumpSection(
    WidgetTester tester, {
    required TripMetricsStatistics metrics,
    TripListOpener? onOpenTrips,
    bool showHeader = true,
    TripMetricPersonalAverages? personalAverages,
  }) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(
          ColorScheme.fromSeed(seedColor: const Color(0xFF1565C0)),
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: AppSpacing.page,
            child: TripMetricsSection(
              metrics: metrics,
              onOpenTrips: onOpenTrips,
              showHeader: showHeader,
              personalAverages: personalAverages,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
  }

  testWidgets('固定展示五项指标且无布局异常', (tester) async {
    await pumpSection(
      tester,
      metrics: TripMetricsStatistics.fromTrips(trips),
      onOpenTrips: (title, trips) async {},
    );

    for (final title in ['平均旅速', '平均里程', '平均单位票价', '平均单程票价', '平均时长']) {
      expect(find.text(title), findsOneWidget);
    }
    expect(find.text('200 km/h'), findsOneWidget);
    expect(find.text('组距 25 km/h · 竖线为平均值'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 30)));

  testWidgets('传入个人均值时多画一条「你的平均」竖线', (tester) async {
    await pumpSection(
      tester,
      metrics: TripMetricsStatistics.fromTrips(trips),
      personalAverages: const TripMetricPersonalAverages(speedKmh: 150),
    );

    expect(find.byTooltip('全站平均 200 km/h'), findsOneWidget);
    expect(find.byTooltip('你的平均 150 km/h'), findsOneWidget);
    expect(
      find.text('组距 25 km/h · 细线为全站平均，粗线为你的平均'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 30)));

  testWidgets('某项指标没有样本时仍保留卡片', (tester) async {
    await pumpSection(
      tester,
      metrics: TripMetricsStatistics.fromTrips([
        _trip(id: 1, mileageKm: 1000, price: 500, duration: null),
      ]),
      onOpenTrips: (title, trips) async {},
    );

    expect(find.text('平均旅速'), findsOneWidget);
    expect(find.text('平均时长'), findsOneWidget);
    expect(find.text('暂无数据'), findsNWidgets(2));
    expect(find.text('按单段行程平均。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 30)));

  testWidgets('关掉标题时只留卡片', (tester) async {
    await pumpSection(
      tester,
      metrics: TripMetricsStatistics.fromTrips(trips),
      showHeader: false,
    );

    expect(find.text('出行指标'), findsNothing);
    expect(find.text('2 段行程'), findsNothing);
    expect(
      find.text('按单段行程平均；旅速不含超过 360 km/h 的异常记录。'),
      findsNothing,
    );
    expect(find.text('平均旅速'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 30)));

  testWidgets('开区间的最高一格显示为 X+', (tester) async {
    const metrics = TripMetricsStatistics(
      tripCount: 3,
      speed: TripMetricDistribution(
        average: 90,
        sampleCount: 3,
        binWidth: 50,
        bins: [
          TripMetricBin(lower: 0, upper: 50, count: 2, trips: []),
          TripMetricBin(lower: 50, upper: 100, count: 0, trips: []),
          TripMetricBin(
            lower: 100,
            upper: 100,
            count: 1,
            trips: [],
            openEnded: true,
          ),
        ],
        trips: [],
      ),
      mileage: TripMetricDistribution.empty(250),
      unitPrice: TripMetricDistribution.empty(0.1),
      ticketPrice: TripMetricDistribution.empty(100),
      durationMinutes: TripMetricDistribution.empty(180),
    );

    await pumpSection(tester, metrics: metrics);

    expect(find.text('100+'), findsNWidgets(1));
    expect(find.text('0'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 30)));

  testWidgets('没有行程入口时不显示跳转箭头也不响应点击', (tester) async {
    await pumpSection(
      tester,
      metrics: TripMetricsStatistics.fromTrips(trips),
    );

    expect(find.byIcon(Icons.chevron_right), findsNothing);

    await tester.tap(find.text('200 km/h'));
    await tester.pump();
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 30)));

  testWidgets('点击平均值把对应行程交给详情入口', (tester) async {
    String? openedTitle;
    List<DashboardTripEntry>? openedTrips;
    await pumpSection(
      tester,
      metrics: TripMetricsStatistics.fromTrips(trips),
      onOpenTrips: (title, trips) async {
        openedTitle = title;
        openedTrips = trips;
      },
    );

    await tester.tap(find.text('200 km/h'));
    await tester.pump();

    expect(openedTitle, '平均旅速');
    expect(openedTrips?.map((trip) => trip.id).toSet(), {1, 2});
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 30)));
}
