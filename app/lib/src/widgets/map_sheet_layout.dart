import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/theme/app_theme.dart';

/// 窄屏判定：与主页、铁路足迹详情页共用同一套「手机地图 + 底部面板」布局。
const double kMapDetailCompactBreakpoint = AppLayout.compactBreakpoint;

/// 底部面板顶端拖动条的高度。
const double kMapSheetHandleExtent = 22.0;

/// 拖动条可抓取热区的宽度：只覆盖中间把手附近，避免整条顶边截走列表滑动。
const double kMapSheetHandleHitWidth = 64.0;

/// 面板最高不超过屏幕的 94%，顶上留一点地图。
const double kMapSheetMaxSize = 0.94;

/// 面板两档布局里的较低档：在原来的收起高度上多拉一点，夹在收起与最高之间。
double mapSheetMidSize(double minSize, {double? maxSize}) {
  final mid = (minSize + 0.28).clamp(minSize + 0.08, 0.62).toDouble();
  return maxSize == null ? mid : mid.clamp(minSize, maxSize).toDouble();
}

/// 地图页「整屏地图 + 可拖拽底部面板」的统一外壳。
///
/// 地图铺满剩余区域；[overlays] 叠在地图上（如悬浮顶栏），面板在最上层。
/// 面板统一使用 surface 底色、12 高度阴影与大圆角，滚动视图支持鼠标拖动，
/// 桌面窄窗口和手机上都能拉起。
class MapSheetLayout extends StatefulWidget {
  const MapSheetLayout({
    super.key,
    required this.map,
    this.overlays = const [],
    this.controller,
    this.sheetKey,
    this.initialSize,
    required this.minSize,
    required this.maxSize,
    required this.snapSizes,
    required this.builder,
  });

  final Widget map;
  final List<Widget> overlays;
  final DraggableScrollableController? controller;
  final Key? sheetKey;
  final double? initialSize;
  final double minSize;
  final double maxSize;
  final List<double> snapSizes;
  final Widget Function(BuildContext context, ScrollController controller)
  builder;

  @override
  State<MapSheetLayout> createState() => _MapSheetLayoutState();
}

class _MapSheetLayoutState extends State<MapSheetLayout> {
  late DraggableScrollableController _controller;
  late bool _ownsController;
  bool _sheetUpdateScheduled = false;

  @override
  void initState() {
    super.initState();
    _attachController();
  }

  void _attachController() {
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? DraggableScrollableController();
    _controller.addListener(_onSheetChanged);
  }

  void _onSheetChanged() {
    if (!mounted) return;
    // 面板在 build 阶段替换 extent 时会同步通知控制器，不能当场 setState。
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_sheetUpdateScheduled) return;
      _sheetUpdateScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _sheetUpdateScheduled = false;
        if (mounted) setState(() {});
      });
      return;
    }
    setState(() {});
  }

  @override
  void didUpdateWidget(covariant MapSheetLayout oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换 sheetKey 会重建内部 DraggableScrollableSheet：旧表要到帧末才 dispose，
    // 若沿用同一个控制器，新表 initState 时旧表还挂在上面（已挂载断言 / 释放错乱）。
    final controllerChanged = widget.controller != oldWidget.controller;
    final sheetReplaced =
        widget.sheetKey != oldWidget.sheetKey && widget.controller == null;
    if (controllerChanged || sheetReplaced) {
      _controller.removeListener(_onSheetChanged);
      if (_ownsController) _disposeControllerAfterFrame(_controller);
      _ownsController = widget.controller == null;
      _controller = widget.controller ?? DraggableScrollableController();
      _controller.addListener(_onSheetChanged);
    }
    // 公告横幅消失等场景会让最高档变高；面板原本停在旧最高档时应跟到新最高档。
    final maxGrew = widget.maxSize > oldWidget.maxSize + 0.0001;
    final wasAtMax =
        _controller.isAttached &&
        (_controller.size - oldWidget.maxSize).abs() < 0.001;
    if (maxGrew && wasAtMax) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_controller.isAttached) return;
        if ((_controller.size - widget.maxSize).abs() < 0.001) return;
        _controller.animateTo(
          widget.maxSize,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        );
      });
    }
  }

  void _disposeControllerAfterFrame(DraggableScrollableController controller) {
    WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
  }

  @override
  void dispose() {
    _controller.removeListener(_onSheetChanged);
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  void _onHandleDragUpdate(DragUpdateDetails details, double height) {
    if (!_controller.isAttached || height <= 0) return;
    final delta = details.primaryDelta ?? 0;
    final next = (_controller.size - delta / height)
        .clamp(widget.minSize, widget.maxSize)
        .toDouble();
    _controller.jumpTo(next);
  }

  void _onHandleDragEnd(double? velocity) {
    if (!_controller.isAttached) return;
    final current = _controller.size;
    final sorted = [...widget.snapSizes]..sort();
    var target = sorted.first;
    var best = (target - current).abs();
    for (final snap in sorted.skip(1)) {
      final diff = (snap - current).abs();
      if (diff < best) {
        best = diff;
        target = snap;
      }
    }
    if (velocity != null && velocity.abs() > 250) {
      if (velocity < 0) {
        target = sorted.firstWhere(
          (snap) => snap > current + 0.01,
          orElse: () => sorted.last,
        );
      } else {
        target = sorted.lastWhere(
          (snap) => snap < current - 0.01,
          orElse: () => sorted.first,
        );
      }
    }
    if ((target - current).abs() < 0.001) return;
    _controller.animateTo(
      target,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final sheetHeight = constraints.maxHeight;
        final initialSize = widget.initialSize ?? widget.minSize;
        final size = _controller.isAttached ? _controller.size : initialSize;
        final handleTop = (sheetHeight * (1 - size)).clamp(
          0.0,
          sheetHeight - kMapSheetHandleExtent,
        );
        return Stack(
          children: [
            Positioned.fill(child: widget.map),
            ...widget.overlays,
            Positioned.fill(
              child: DraggableScrollableSheet(
                key: widget.sheetKey,
                controller: _controller,
                initialChildSize: initialSize,
                minChildSize: widget.minSize,
                maxChildSize: widget.maxSize,
                snap: true,
                snapSizes: widget.snapSizes,
                builder: (context, scrollController) => ScrollConfiguration(
                  // 桌面默认不允许鼠标拖动滚动视图，面板就「拉不起来」。把鼠标和
                  // 触控板也加进来，和触屏一样用拖动展开。
                  behavior: const _MapSheetScrollBehavior(),
                  child: Material(
                    color: colors.surface,
                    elevation: 12,
                    shadowColor: colors.shadow.withValues(alpha: 0.32),
                    shape: const RoundedRectangleBorder(
                      borderRadius: BorderRadius.vertical(
                        top: Radius.circular(AppRadius.extraLarge),
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Builder(
                      builder: (context) =>
                          widget.builder(context, scrollController),
                    ),
                  ),
                ),
              ),
            ),
            // 把柄独立叠在面板之上：拖动它只调整面板高度，不会被内容滚动抢走。
            // 热区收窄到把手附近，顶边其余位置留给列表正常接收滑动。
            Positioned(
              top: handleTop,
              left: 0,
              right: 0,
              height: kMapSheetHandleExtent,
              child: Align(
                alignment: Alignment.topCenter,
                child: SizedBox(
                  width: kMapSheetHandleHitWidth,
                  height: kMapSheetHandleExtent,
                  child: MouseRegion(
                    cursor: SystemMouseCursors.resizeUpDown,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onVerticalDragUpdate: (details) =>
                          _onHandleDragUpdate(details, sheetHeight),
                      onVerticalDragEnd: (details) =>
                          _onHandleDragEnd(details.primaryVelocity),
                      onVerticalDragCancel: () => _onHandleDragEnd(null),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 底部面板顶端的拖动条，固定在面板上，内容滑动时它仍在。
class MapSheetHandleDelegate extends SliverPersistentHeaderDelegate {
  const MapSheetHandleDelegate({required this.background});

  final Color background;

  @override
  double get minExtent => kMapSheetHandleExtent;

  @override
  double get maxExtent => kMapSheetHandleExtent;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: background,
      child: SizedBox(
        height: kMapSheetHandleExtent,
        child: Center(
          child: Container(
            width: 32,
            height: 4,
            decoration: BoxDecoration(
              color: colors.onSurfaceVariant.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(covariant MapSheetHandleDelegate oldDelegate) =>
      oldDelegate.background != background;
}

class _MapSheetScrollBehavior extends MaterialScrollBehavior {
  const _MapSheetScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.stylus,
    PointerDeviceKind.trackpad,
  };
}
