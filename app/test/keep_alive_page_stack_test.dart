import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/widgets/keep_alive_page_stack.dart';

void main() {
  testWidgets('键盘展开时只收缩当前页，常驻页保持原尺寸', (tester) async {
    final sizes = <String, Size>{};

    Widget probe(String name) => LayoutBuilder(
      builder: (context, constraints) {
        sizes[name] = constraints.biggest;
        return const SizedBox.expand();
      },
    );

    Future<void> pump({required int index, required double keyboardInset}) {
      return tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: KeepAlivePageStack(
              index: index,
              visited: const {0, 1},
              keyboardInset: keyboardInset,
              pages: [probe('home'), probe('add')],
            ),
          ),
        ),
      );
    }

    await pump(index: 1, keyboardInset: 0);
    expect(sizes['home'], const Size(800, 600));
    expect(sizes['add'], const Size(800, 600));

    await pump(index: 1, keyboardInset: 300);
    // 藏在后面的主页不能跟着键盘重排，否则它的地图 WebView 会逐帧 resize。
    expect(sizes['home'], const Size(800, 600));
    expect(sizes['add'], const Size(800, 300));
  });
}
