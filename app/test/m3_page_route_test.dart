import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/widgets/motion/m3_motion.dart';

Widget _gatedContent({bool reduceMotion = false}) {
  return MediaQuery(
    data: MediaQueryData(disableAnimations: reduceMotion),
    child: Scaffold(
      body: M3RouteEntranceGate(
        placeholder: const Text('加载中'),
        child: const Text('行程内容'),
      ),
    ),
  );
}

void main() {
  testWidgets('页面入场过渡结束后才显示内容', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => Navigator.of(context).push(
                m3PageRoute(builder: (_) => _gatedContent()),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    expect(find.text('加载中'), findsOneWidget);
    expect(find.text('行程内容'), findsNothing);

    await tester.pumpAndSettle();

    expect(find.text('加载中'), findsNothing);
    expect(find.text('行程内容'), findsOneWidget);
  });

  testWidgets('减弱动效时直接显示内容', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => Navigator.of(context).push(
                m3PageRoute(
                  builder: (_) => _gatedContent(reduceMotion: true),
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    expect(find.text('行程内容'), findsOneWidget);
    expect(find.text('加载中'), findsNothing);

    await tester.pumpAndSettle();
  });
}
