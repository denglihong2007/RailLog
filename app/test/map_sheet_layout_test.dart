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

  testWidgets('sheetKey 变化后仍只有一个面板且可拖动', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final hostKey = GlobalKey<_SheetKeyHostState>();
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: _SheetKeyHost(key: hostKey))),
    );
    await tester.pump();

    for (final bottom in const [10.0, 20.0, 30.0, 40.0]) {
      hostKey.currentState!.bottom = bottom;
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: _SheetKeyHost(key: hostKey))),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(DraggableScrollableSheet), findsOneWidget);
    }

    final topBefore = tester.getTopLeft(find.byType(CustomScrollView)).dy;
    await tester.dragFrom(
      Offset(200, topBefore + kMapSheetHandleExtent / 2),
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(DraggableScrollableSheet), findsOneWidget);
    expect(tester.getTopLeft(find.byType(CustomScrollView)).dy, lessThan(topBefore));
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

  testWidgets('最高档时列表顶边把柄外侧的拖动仍会滚动列表', (tester) async {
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
            snapSizes: const [0.4, 0.9],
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
    sheetController.animateTo(
      0.9,
      duration: const Duration(milliseconds: 1),
      curve: Curves.linear,
    );
    await tester.pumpAndSettle();

    // 面板顶端在 y=80；x=30 不在居中的把柄热区内，应交给列表滚动。
    await tester.dragFrom(const Offset(30, 90), const Offset(0, -80));
    await tester.pumpAndSettle();

    expect(sheetController.size, closeTo(0.9, 0.001));
    expect(scrollController.offset, greaterThan(0));
  });

  testWidgets('最高档范围变大时停在旧最高档的面板自动升到新最高档', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final sheetController = DraggableScrollableController();
    addTearDown(sheetController.dispose);
    final hostKey = GlobalKey<_MaxSizeHostState>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: _MaxSizeHost(key: hostKey, controller: sheetController),
        ),
      ),
    );
    await tester.pump();

    sheetController.animateTo(
      0.7,
      duration: const Duration(milliseconds: 1),
      curve: Curves.linear,
    );
    await tester.pumpAndSettle();
    expect(sheetController.size, closeTo(0.7, 0.001));

    hostKey.currentState!.maxSize = 0.9;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: _MaxSizeHost(key: hostKey, controller: sheetController),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(sheetController.size, closeTo(0.9, 0.001));
  });

  testWidgets('不在最高档时最高档范围变大不改变当前位置', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final sheetController = DraggableScrollableController();
    addTearDown(sheetController.dispose);
    final hostKey = GlobalKey<_MaxSizeHostState>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: _MaxSizeHost(key: hostKey, controller: sheetController),
        ),
      ),
    );
    await tester.pump();

    hostKey.currentState!.maxSize = 0.9;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: _MaxSizeHost(key: hostKey, controller: sheetController),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(sheetController.size, closeTo(0.3, 0.001));
  });
}

class _MaxSizeHost extends StatefulWidget {
  const _MaxSizeHost({super.key, required this.controller});

  final DraggableScrollableController controller;

  @override
  State<_MaxSizeHost> createState() => _MaxSizeHostState();
}

class _MaxSizeHostState extends State<_MaxSizeHost> {
  double maxSize = 0.7;

  @override
  Widget build(BuildContext context) {
    return MapSheetLayout(
      controller: widget.controller,
      minSize: 0.3,
      maxSize: maxSize,
      snapSizes: [0.3, maxSize],
      map: const ColoredBox(color: Color(0xFF000000)),
      builder: (context, controller) => CustomScrollView(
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
              List.generate(20, (index) => Text('行 $index')),
            ),
          ),
        ],
      ),
    );
  }
}

class _SheetKeyHost extends StatefulWidget {
  const _SheetKeyHost({super.key});

  @override
  State<_SheetKeyHost> createState() => _SheetKeyHostState();
}

class _SheetKeyHostState extends State<_SheetKeyHost> {
  double bottom = 0;

  @override
  Widget build(BuildContext context) {
    final minSize = (120 + bottom) / 800;
    return MapSheetLayout(
      sheetKey: ValueKey((120 + bottom).round()),
      minSize: minSize,
      maxSize: 0.9,
      snapSizes: [minSize, 0.5, 0.9],
      map: const ColoredBox(color: Color(0xFF000000)),
      builder: (context, controller) => CustomScrollView(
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
              List.generate(20, (index) => Text('行 $index')),
            ),
          ),
        ],
      ),
    );
  }
}
