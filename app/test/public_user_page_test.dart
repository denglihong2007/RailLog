import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/pages/all_trips_page.dart';
import 'package:raillog/src/pages/home_page.dart';
import 'package:raillog/src/pages/trip_chart_page.dart';
import 'package:raillog/src/services/api_client.dart';
import 'package:raillog/src/theme/app_theme.dart';
import 'package:raillog/src/widgets/floating_top_bar.dart';
import 'package:raillog/src/widgets/map_sheet_layout.dart';
import 'package:raillog/src/widgets/public_owner_info.dart';

class _DashboardAdapter implements HttpClientAdapter {
  _DashboardAdapter(this.body);

  final String body;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    body,
    200,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );

  @override
  void close({bool force = false}) {}
}

final _dashboardJson = jsonEncode({
  'user': {
    'id': 'public-user-layout-test',
    'displayName': '测试用户',
    'avatarUrl': null,
    'bio': '公开主页测试',
    'achievementExperience': 120,
  },
  'trips': [
    {
      'ticketId': 1001,
      'trainNumber': 'G1',
      'rollingStock': 'CR400AF',
      'companyName': '北京局',
      'fromStation': '北京南',
      'toStation': '上海虹桥',
      'departureTime': '2026-01-01T08:00:00',
      'arrivalTime': '2026-01-01T12:30:00',
      'createdAt': '2026-01-01T13:00:00',
      'mileageKm': 1318,
      'price': 600,
      'isRailTrip': true,
    },
  ],
  'achievements': {'totalUserCount': 10, 'achievements': []},
});

Future<void> _pumpPublicUser(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.build(
        ColorScheme.fromSeed(seedColor: const Color(0xFF1565C0)),
      ),
      home: const PublicUserPage(userId: 'public-user-layout-test'),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 800));
}

void main() {
  setUp(() {
    ApiClient.instance.dio.httpClientAdapter = _DashboardAdapter(_dashboardJson);
  });

  testWidgets('窄屏空间不足时按钮与主人卡片整组提行', (tester) async {
    await _pumpPublicUser(tester, const Size(360, 800));

    expect(find.byTooltip('全部行程'), findsOneWidget);
    expect(find.byTooltip('里程趋势'), findsOneWidget);
    expect(find.text('铁路行程总览'), findsNothing);
    expect(find.text('趋势'), findsNothing);
    expect(find.text('全部'), findsNothing);

    final backCenter = tester.getCenter(find.byTooltip('返回'));
    final groupCenter = tester.getCenter(find.byTooltip('全部行程')).dy;
    expect(groupCenter, greaterThan(backCenter.dy));
    expect(
      tester.getCenter(find.byTooltip('里程趋势')).dy,
      closeTo(groupCenter, 0.01),
    );
    expect(
      tester.getCenter(find.byType(FloatingOwnerChip)).dy,
      closeTo(groupCenter, 0.01),
    );

    final layout = tester.widget<MapSheetLayout>(find.byType(MapSheetLayout));
    final rowBottom = tester.getRect(find.byTooltip('里程趋势')).bottom;
    final rowExtent = floatingTopBarRowExtent(
      tester.element(find.byType(MapSheetLayout)),
    );
    final visualBottom = rowBottom - (rowExtent - kFloatingTopBarHeight) / 2;
    final sheetTop = (1 - layout.maxSize) * 800;
    expect(sheetTop - visualBottom, closeTo(12, 0.01));

    await tester.tap(find.byTooltip('全部行程'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.byType(AllTripsPage), findsOneWidget);
    expect(find.text('G1'), findsOneWidget);

    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.byTooltip('里程趋势'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.byType(TripChartPage), findsOneWidget);
  });

  testWidgets('窄屏空间足够时两个按钮与主人卡片同排', (tester) async {
    await _pumpPublicUser(tester, const Size(460, 800));

    final backY = tester.getCenter(find.byTooltip('返回')).dy;
    final allY = tester.getCenter(find.byTooltip('全部行程')).dy;
    final trendY = tester.getCenter(find.byTooltip('里程趋势')).dy;
    final ownerY = tester.getCenter(find.byType(FloatingOwnerChip)).dy;
    expect(allY, closeTo(backY, 0.01));
    expect(trendY, closeTo(backY, 0.01));
    expect(ownerY, closeTo(backY, 0.01));

    final layout = tester.widget<MapSheetLayout>(find.byType(MapSheetLayout));
    final rowBottom = tester.getRect(find.byTooltip('里程趋势')).bottom;
    final rowExtent = floatingTopBarRowExtent(
      tester.element(find.byType(MapSheetLayout)),
    );
    final visualBottom = rowBottom - (rowExtent - kFloatingTopBarHeight) / 2;
    final sheetTop = (1 - layout.maxSize) * 800;
    expect(sheetTop - visualBottom, closeTo(12, 0.01));
  });

  testWidgets('桌面端窄屏空间不足时按实际按钮高度为最高档让位', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await _pumpPublicUser(tester, const Size(360, 800));

    final layout = tester.widget<MapSheetLayout>(find.byType(MapSheetLayout));
    final rowBottom = tester.getRect(find.byTooltip('里程趋势')).bottom;
    final rowExtent = floatingTopBarRowExtent(
      tester.element(find.byType(MapSheetLayout)),
    );
    expect(rowExtent, kFloatingTopBarHeight);
    final visualBottom = rowBottom - (rowExtent - kFloatingTopBarHeight) / 2;
    final sheetTop = (1 - layout.maxSize) * 800;
    expect(sheetTop - visualBottom, closeTo(12, 0.01));
  });

  testWidgets('宽屏仍在总览行显示趋势与全部入口', (tester) async {
    await _pumpPublicUser(tester, const Size(1200, 800));

    expect(find.text('铁路行程总览'), findsOneWidget);
    expect(find.text('趋势'), findsOneWidget);
    expect(find.text('全部'), findsOneWidget);
    expect(find.byTooltip('里程趋势'), findsNothing);
  });
}
