import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/pages/discover_page.dart';
import 'package:raillog/src/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('发现页窄屏布局与模式切换', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(ColorScheme.fromSeed(seedColor: Colors.blue)),
        home: const Scaffold(
          body: SafeArea(bottom: false, child: DiscoverPage()),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull);
    expect(find.text('站站查询'), findsOneWidget);
    expect(find.text('车站查询'), findsOneWidget);

    await tester.tap(find.text('车站查询'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(find.text('查询车站'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('discover-search-button')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(find.text('请选择要查询的车站'), findsOneWidget);

    await tester.tap(find.text('站站查询'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('discover-from-station')), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-to-station')), findsOneWidget);
  });
}
