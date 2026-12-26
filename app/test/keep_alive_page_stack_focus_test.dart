import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/widgets/keep_alive_page_stack.dart';

void main() {
  testWidgets('切到其他 Tab 后隐藏页里的输入框会失去焦点', (tester) async {
    final index = ValueNotifier<int>(1);
    const hiddenFieldKey = ValueKey('discover-search');
    const homeFieldKey = ValueKey('home');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<int>(
            valueListenable: index,
            builder: (context, value, _) => KeepAlivePageStack(
              index: value,
              visited: const {0, 1},
              pages: [
                const Padding(
                  padding: EdgeInsets.all(8),
                  child: TextField(key: homeFieldKey),
                ),
                const Padding(
                  padding: EdgeInsets.all(8),
                  child: TextField(key: hiddenFieldKey),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(hiddenFieldKey));
    await tester.pump();
    expect(_editableHasFocus(tester, hiddenFieldKey), isTrue);

    index.value = 0;
    await tester.pump();

    expect(_editableHasFocus(tester, hiddenFieldKey), isFalse);
    await tester.tap(find.byKey(homeFieldKey));
    await tester.pump();
    expect(_editableHasFocus(tester, homeFieldKey), isTrue);
  });
}

bool _editableHasFocus(WidgetTester tester, Key key) {
  final editable = tester.widget<EditableText>(
    find.descendant(
      of: find.byKey(key),
      matching: find.byType(EditableText),
    ),
  );
  return editable.focusNode.hasFocus;
}
