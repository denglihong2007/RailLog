import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/widgets/map_sheet_layout.dart';

void main() {
  testWidgets('内容滚动后仍可通过把柄拉起底部面板', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final sheetController = DraggableScrollableController();
    addTearDown(sheetController.dispose);
    late ScrollController scrollController;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MapSheetLayout(
            controller: sheetController,
            minSize: 0.4,
            maxSize: 0.9,
            snapSizes: const [0.4, 0.65, 0.9],
            map: const ColoredBox(color: Color(0xFF000000)),
            builder: (context, controller) {
              scrollController = controller;
              return CustomScrollView(
                controller: controller,
                slivers: [
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: MapSheetHandleDelegate(
                      background: Theme.of(context).colorScheme.surface,
                    ),
                  ),
                  SliverList(
                    delegate: SliverChildListDelegate(
                      List.generate(40, (index) => Text('行 $index')),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();
    expect(sheetController.size, closeTo(0.4, 0.001));

    scrollController.jumpTo(200);
    await tester.pump();
    expect(scrollController.offset, 200);

    // 面板高 320，顶端在 y=480；把柄在顶端 22 内。
    await tester.dragFrom(const Offset(200, 491), const Offset(0, -200));
    await tester.pumpAndSettle();

    expect(sheetController.size, greaterThan(0.5));
    expect(scrollController.offset, 200);
  });

  testWidgets('鼠标拖动把柄也能拉起底部面板', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final sheetController = DraggableScrollableController();
    addTearDown(sheetController.dispose);
    late ScrollController scrollController;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MapSheetLayout(
            controller: sheetController,
            minSize: 0.4,
            maxSize: 0.9,
            snapSizes: const [0.4, 0.65, 0.9],
            map: const ColoredBox(color: Color(0xFF000000)),
            builder: (context, controller) {
              scrollController = controller;
              return CustomScrollView(
                controller: controller,
                slivers: [
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: MapSheetHandleDelegate(
                      background: Theme.of(context).colorScheme.surface,
                    ),
                  ),
                  SliverList(
                    delegate: SliverChildListDelegate(
                      List.generate(40, (index) => Text('行 $index')),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();
    scrollController.jumpTo(200);
    await tester.pump();
    final gesture = await tester.startGesture(
      const Offset(200, 491),
      kind: PointerDeviceKind.mouse,
    );
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(0, -20));
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    expect(sheetController.size, greaterThan(0.5));
    expect(scrollController.offset, 200);
  });
}
