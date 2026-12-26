import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/models/via_route_segment.dart';
import 'package:raillog/src/theme/app_theme.dart';
import 'package:raillog/src/widgets/trip_details/form_section.dart';
import 'package:raillog/src/widgets/trip_details/route_segments_editor.dart';

const _startStation = '北京大兴机场';
const _stationPickerKey = ValueKey('station-京沪高铁-济南西');

Future<void> _pumpEditor(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.build(
        ColorScheme.fromSeed(seedColor: const Color(0xFF1565C0)),
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: EdgeInsets.symmetric(
            horizontal: AppLayout.horizontalFor(width),
          ),
          child: FormSection(
            icon: Icons.route_outlined,
            title: '运行信息',
            child: RouteSegmentsEditor(
              startStation: _startStation,
              endStation: '上海虹桥',
              routeNames: const ['京沪高铁'],
              segments: const [
                ViaRouteSegment(
                  routeName: '京沪高铁',
                  fromStation: _startStation,
                  toStation: '济南西',
                  mileageKm: 406,
                ),
                ViaRouteSegment(
                  routeName: '京沪高铁',
                  fromStation: '济南西',
                  toStation: '上海虹桥',
                  mileageKm: 912,
                ),
              ],
              isLoading: false,
              isRecognizing: false,
              revision: 0,
              onRecognizeShortestPath: () {},
              resolveDistance: (_, _, _) async => 100,
              resolveStations: (_) async =>
                  const [_startStation, '济南西', '上海虹桥'],
              onChanged: (_) {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  testWidgets('宽屏下保留原来的均分布局', (tester) async {
    await _pumpEditor(tester, 840);

    expect(tester.takeException(), isNull);
    final picker = find.byKey(_stationPickerKey);
    expect(picker, findsOneWidget);
    expect(tester.getSize(picker).width, greaterThan(280));

    final arrow = find.byIcon(Icons.arrow_forward).first;
    expect(tester.getRect(arrow).left, greaterThan(300));
  }, timeout: const Timeout(Duration(seconds: 30)));

  testWidgets('窄屏下起点站名按四字留宽并省略，换线站选择器获得空间', (tester) async {
    await _pumpEditor(tester, 390);

    expect(tester.takeException(), isNull);
    final picker = find.byKey(_stationPickerKey);
    expect(picker, findsOneWidget);
    expect(tester.getSize(picker).width, greaterThan(110));

    final startName = tester.widget<Text>(find.text(_startStation));
    expect(startName.overflow, TextOverflow.ellipsis);
    // 四个汉字宽约 56，六字站名被截断后不会撑宽起点栏。
    expect(tester.getSize(find.text(_startStation)).width, lessThan(65));
  }, timeout: const Timeout(Duration(seconds: 30)));
}
