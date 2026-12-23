import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/widgets/motion/m3_motion.dart';

/// 保留已访问页面的状态，同时只让当前页跟随键盘改变高度。
///
/// 四个主页面都留在树上（主页地图是 WebView，不能重建），但非当前页不能跟
/// 着 [keyboardInset] 每帧重新布局：否则键盘展开/收起时，藏在后面的地图
/// WebView 会被逐帧 resize，整机掉帧。
class KeepAlivePageStack extends StatelessWidget {
  const KeepAlivePageStack({
    super.key,
    required this.index,
    required this.pages,
    required this.visited,
    this.keyboardInset = 0,
  });

  final int index;
  final List<Widget> pages;
  final Set<int> visited;

  /// 当前页底部要让给键盘的高度；非当前页始终按原尺寸布局。
  final double keyboardInset;

  @override
  Widget build(BuildContext context) {
    final reduceMotion =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    final duration = reduceMotion ? Duration.zero : m3MotionDuration;
    return Stack(
      fit: StackFit.expand,
      children: [
        for (var pageIndex = 0; pageIndex < pages.length; pageIndex++)
          _PageLayer(
            visible: pageIndex == index,
            duration: duration,
            keyboardInset: pageIndex == index ? keyboardInset : 0,
            child: visited.contains(pageIndex)
                ? pages[pageIndex]
                : const SizedBox.shrink(),
          ),
      ],
    );
  }
}

class _PageLayer extends StatelessWidget {
  const _PageLayer({
    required this.visible,
    required this.duration,
    required this.keyboardInset,
    required this.child,
  });

  final bool visible;
  final Duration duration;
  final double keyboardInset;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: duration,
        curve: Easing.emphasizedDecelerate,
        child: AnimatedScale(
          scale: visible ? 1 : 0.96,
          duration: duration,
          curve: Easing.emphasizedDecelerate,
          // TickerMode 只包页面内容：如果连淡出动画一起停掉，离场页会
          // 永远停在 opacity 1，盖住新页面。
          child: TickerMode(
            enabled: visible,
            // 非当前页不能持有焦点：否则隐藏页里的输入框在返回路由时会被
            // 重新聚焦，软件键盘随之弹出。
            child: ExcludeFocus(
              excluding: !visible,
              child: Padding(
                padding: EdgeInsets.only(bottom: keyboardInset),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
