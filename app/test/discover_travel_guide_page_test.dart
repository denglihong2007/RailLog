import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/models/discover_search_models.dart';
import 'package:raillog/src/pages/discover_travel_guide_page.dart';
import 'package:raillog/src/theme/app_theme.dart';

DiscoverTrainEntry _entry() => const DiscoverTrainEntry(
  trainNumber: 'T2243',
  trainType: '特快',
  car: 'CR400BF-S',
  runner: '广州客运段',
  bureauName: '成局',
  fromStation: '广元',
  toStation: '绵阳',
  departTime: '07:48',
  arriveTime: '08:43',
  dayDiff: 0,
  durationText: '55分',
  pathSegments: [],
  novelRouteNames: {},
  trainNovel: true,
  modelNovel: true,
  companyNovel: true,
  departureSortMinutes: 468,
);

void main() {
  testWidgets('未登录时出行指南页提示登录', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(ColorScheme.fromSeed(seedColor: Colors.blue)),
        home: DiscoverTravelGuidePage(
          entry: _entry(),
          date: DateTime(2026, 12, 28),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('出行指南'), findsOneWidget);
    expect(find.text('登录后查看出行指南'), findsOneWidget);
    expect(find.text('登录'), findsOneWidget);
    expect(find.byTooltip('在 RailGo 查看该车次'), findsOneWidget);
    expect(find.text('RailGo'), findsNothing);
  });
}
