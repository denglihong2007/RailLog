import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:raillog/src/models/dashboard_trip_entry.dart';
import 'package:raillog/src/models/dashboard_unlock_entry.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/pages/dashboard_unlocks_page.dart';
import 'package:raillog/src/pages/entity_detail_page.dart';
import 'package:raillog/src/theme/app_theme.dart';
import 'package:raillog/src/widgets/floating_top_bar.dart';
import 'package:raillog/src/widgets/map_sheet_layout.dart';
import 'package:raillog/src/widgets/trip_map_background.dart';

DashboardUnlockEntry _entry(String name, {List<int> tripIds = const [1]}) =>
    DashboardUnlockEntry(
      name: name,
      trainNumber: 'G1',
      unlockTime: DateTime(2026, 1, 1),
      action: DashboardUnlockAction.ride,
      fromStation: '北京南',
      toStation: '上海虹桥',
      tripIds: tripIds,
    );

final _trip = DashboardTripEntry(
  id: 1,
  trainNumber: 'G1',
  fromStation: '北京南',
  toStation: '上海虹桥',
  departureTime: DateTime(2026, 1, 1),
  arrivalTime: DateTime(2026, 1, 1, 5),
  mileageKm: 1318,
  seatType: '二等座',
  seatNumber: '5车12A号',
  price: 600,
  isRailTrip: true,
);

Future<void> _pumpPage(
  WidgetTester tester, {
  Size size = const Size(360, 800),
  List<DashboardUnlockEntry>? entries,
  List<TripRecord>? trips,
  String? primaryViewLabel,
  List<DashboardUnlockView> otherViews = const [],
  Future<bool?> Function(BuildContext, DashboardTripEntry)? openTrip,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.build(
        ColorScheme.fromSeed(seedColor: const Color(0xFF1565C0)),
      ),
      home: DashboardUnlocksPage(
        title: '车型种类',
        icon: Icons.train_outlined,
        entries: entries ?? [_entry('CR400AF')],
        allTrips: [_trip],
        trips: trips,
        entityType: EntityType.rollingStock,
        primaryViewLabel: primaryViewLabel,
        otherViews: otherViews,
        openTrip: openTrip,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('有实体的解锁条目先进行程列表，实体入口留在右上角', (tester) async {
    await _pumpPage(tester);

    await tester.tap(find.text('CR400AF'));
    await tester.pumpAndSettle();

    // 标题与列表里都会出现条目名，实体详情页没有直接弹出。
    expect(find.text('G1'), findsOneWidget);
    expect(find.byTooltip('查看车型详情'), findsOneWidget);
    expect(find.byType(EntityDetailPage), findsNothing);

    await tester.tap(find.byTooltip('查看车型详情'));
    await tester.pumpAndSettle();
    expect(find.byType(EntityDetailPage), findsOneWidget);
  });

  testWidgets('切换到车号口径后条目改为打开行程', (tester) async {
    DashboardTripEntry? opened;
    await _pumpPage(
      tester,
      primaryViewLabel: '车型',
      otherViews: [
        DashboardUnlockView(label: '车号', entries: [_entry('CR400AF-2011')]),
      ],
      openTrip: (context, trip) async {
        opened = trip;
        return null;
      },
    );

    expect(find.text('CR400AF'), findsOneWidget);
    expect(find.text('CR400AF-2011'), findsNothing);

    await tester.tap(find.text('车号'));
    await tester.pumpAndSettle();
    expect(find.text('CR400AF-2011'), findsOneWidget);
    expect(find.text('CR400AF'), findsNothing);

    await tester.tap(find.text('CR400AF-2011'));
    await tester.pumpAndSettle();
    expect(opened?.id, 1);
  });

  testWidgets('切到路局口径后解锁进度按路局计算', (tester) async {
    await _pumpPage(
      tester,
      primaryViewLabel: '单位',
      otherViews: [
        DashboardUnlockView(
          label: '路局',
          entries: [_entry('上海局')],
          progressCatalog: Future.value(['上海局', '北京局']),
        ),
      ],
    );

    await tester.tap(find.text('路局'));
    await tester.pumpAndSettle();
    expect(find.text('1 / 2'), findsOneWidget);
  });

  testWidgets('窄屏下标题与口径切换不溢出', (tester) async {
    await _pumpPage(
      tester,
      size: const Size(320, 800),
      primaryViewLabel: '车型',
      otherViews: [
        DashboardUnlockView(label: '车号', entries: [_entry('CR400AF-2011')]),
      ],
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏两行浮动顶栏时最高档面板与第二行保留间距', (tester) async {
    await _pumpPage(
      tester,
      size: const Size(360, 800),
      primaryViewLabel: '车型',
      otherViews: [
        DashboardUnlockView(label: '车号', entries: [_entry('CR400AF-2011')]),
      ],
    );
    final layout = tester.widget<MapSheetLayout>(find.byType(MapSheetLayout));
    final secondRowBottom = tester.getRect(find.byTooltip('排序方式')).bottom;
    final rowExtent = floatingTopBarRowExtent(
      tester.element(find.byType(MapSheetLayout)),
    );
    final visualBottom =
        secondRowBottom - (rowExtent - kFloatingTopBarHeight) / 2;
    final sheetTop = (1 - layout.maxSize) * 800;
    expect(sheetTop - visualBottom, closeTo(12, 0.01));
  });

  testWidgets('桌面端窄屏两行顶栏按实际按钮高度为最高档让位', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await _pumpPage(
      tester,
      size: const Size(360, 800),
      primaryViewLabel: '车型',
      otherViews: [
        DashboardUnlockView(label: '车号', entries: [_entry('CR400AF-2011')]),
      ],
    );
    final layout = tester.widget<MapSheetLayout>(find.byType(MapSheetLayout));
    final secondRowBottom = tester.getRect(find.byTooltip('排序方式')).bottom;
    final rowExtent = floatingTopBarRowExtent(
      tester.element(find.byType(MapSheetLayout)),
    );
    expect(rowExtent, kFloatingTopBarHeight);
    final visualBottom =
        secondRowBottom - (rowExtent - kFloatingTopBarHeight) / 2;
    final sheetTop = (1 - layout.maxSize) * 800;
    expect(sheetTop - visualBottom, closeTo(12, 0.01));
  });

  testWidgets('汇总头与下方列表之间不留下大片空隙', (tester) async {
    await _pumpPage(tester);
    final header = tester.getRect(find.textContaining('项 · '));
    final firstTile = tester.getRect(find.byType(ListTile).first);
    expect(firstTile.top - header.bottom, lessThanOrEqualTo(16));
  });

  testWidgets('聚焦后自动收起面板到较低档', (tester) async {
    await _pumpPage(tester);
    final layout = tester.widget<MapSheetLayout>(find.byType(MapSheetLayout));
    final controller = layout.controller!;
    controller.animateTo(
      layout.maxSize,
      duration: const Duration(milliseconds: 1),
      curve: Curves.linear,
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('聚焦'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('取消聚焦'), findsOneWidget);
    expect(controller.size, closeTo(layout.minSize, 0.001));

    controller.animateTo(
      layout.maxSize,
      duration: const Duration(milliseconds: 1),
      curve: Curves.linear,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('取消聚焦'));
    await tester.pumpAndSettle();
    expect(controller.size, closeTo(layout.maxSize, 0.001));
  });

  testWidgets('宽屏下信息区与地图并排且不溢出', (tester) async {
    await _pumpPage(
      tester,
      size: const Size(1000, 800),
      primaryViewLabel: '车型',
      otherViews: [
        DashboardUnlockView(label: '车号', entries: [_entry('CR400AF-2011')]),
      ],
    );
    expect(tester.takeException(), isNull);
    expect(find.text('车型种类'), findsOneWidget);
    expect(find.text('车号'), findsOneWidget);
    expect(find.byIcon(Icons.sort), findsOneWidget);
  });

  testWidgets('传入外部行程后地图背景使用这些行程并沿用其聚焦 ID', (tester) async {
    final publicTrip = TripRecord(
      id: -7,
      ticketId: 7,
      trainNumber: 'G2',
      fromStation: '北京南',
      toStation: '上海虹桥',
      departureTime: DateTime(2026, 1, 2),
      viaRouteSegments: const [],
    );
    await _pumpPage(
      tester,
      entries: [_entry('CR400AF', tripIds: [-7])],
      trips: [publicTrip],
    );

    final background = tester.widget<TripMapBackground>(
      find.byType(TripMapBackground),
    );
    expect(background.tripsFuture, isNotNull);
    expect(await background.tripsFuture!, [publicTrip]);

    await tester.tap(find.byTooltip('聚焦'));
    await tester.pumpAndSettle();
    final focused = tester.widget<TripMapBackground>(
      find.byType(TripMapBackground),
    );
    expect(focused.focusedTripIds, {-7});
  });
}
