import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/widgets/header_actions_layout.dart';

Widget _harness(double width) => MaterialApp(
  home: Scaffold(
    body: Center(
      child: SizedBox(
        width: width,
        child: HeaderActionsLayout(
          children: [
            const SizedBox(
              key: ValueKey('block'),
              width: 200,
              height: 20,
            ),
            const SizedBox(
              key: ValueKey('actions'),
              width: 150,
              height: 30,
            ),
          ],
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('放得下时按钮靠右、与左侧内容同行', (tester) async {
    await tester.pumpWidget(_harness(500));
    expect(tester.takeException(), isNull);
    final layout = tester.getRect(find.byType(HeaderActionsLayout));
    final block = tester.getRect(find.byKey(const ValueKey('block')));
    final actions = tester.getRect(find.byKey(const ValueKey('actions')));
    expect(block.left, layout.left);
    expect(block.top, layout.top);
    expect(actions.right, layout.right);
    expect(actions.top, layout.top);
  });

  testWidgets('放不下时按钮换行，但依然靠右', (tester) async {
    await tester.pumpWidget(_harness(300));
    expect(tester.takeException(), isNull);
    final layout = tester.getRect(find.byType(HeaderActionsLayout));
    final block = tester.getRect(find.byKey(const ValueKey('block')));
    final actions = tester.getRect(find.byKey(const ValueKey('actions')));
    expect(block.left, layout.left);
    expect(actions.right, layout.right);
    expect(actions.top, layout.top + 24);
  });
}
