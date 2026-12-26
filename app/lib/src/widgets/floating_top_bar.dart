import 'package:material_ui/material_ui.dart';

/// 悬浮顶栏组件离内容区顶部 12，单个组件视觉高 40，组件间距 8。
const double kFloatingTopBarTop = 12.0;
const double kFloatingTopBarHeight = 40.0;
const double kFloatingTopBarGap = 8.0;

/// 悬浮按钮带 Material 最小点击区，实际布局占位 48，比视觉高度多出的
/// 上下各 4 也要算进行高与行距，否则多行顶栏会互相贴住。
const double kFloatingTopBarRowExtent = 48.0;

/// 点击区比视觉高度多出的下沿：清除区按可见下沿算，再留 12，所以从
/// 布局占位下沿只再让出 8。
const double _kFloatingTopBarBottomGap = 8.0;

/// 单行悬浮顶栏下方需要让出的高度。
const double kFloatingTopBarClearance =
    kFloatingTopBarTop +
    kFloatingTopBarRowExtent +
    _kFloatingTopBarBottomGap;

/// 顶栏下再叠一行公告/广告横幅时需要让出的高度。
///
/// 横幅按视觉高度 [kFloatingTopBarHeight] 排在 40 高的行位下，而不是 48 的
/// 悬浮按钮行，多算 8 会和横幅之间拉开一段异常空隙。
const double kFloatingTopBarBannerClearance =
    kFloatingTopBarTop +
    kFloatingTopBarHeight +
    kFloatingTopBarGap +
    kFloatingTopBarHeight +
    12;

/// 悬浮顶栏的操作组放不下时整组换到第二行的宽度断点。
const double kFloatingTopBarTwoRowBreakpoint = 460.0;

/// 多行悬浮顶栏下方需要让出的高度。
double floatingTopBarClearance({int rows = 1}) => rows <= 1
    ? kFloatingTopBarClearance
    : kFloatingTopBarTop +
          rows * kFloatingTopBarRowExtent +
          (rows - 1) * kFloatingTopBarGap +
          _kFloatingTopBarBottomGap;

/// 单个悬浮圆形按钮：底色与应用常规背景一致，与地图上的全屏按钮同款。
class FloatingPillButton extends StatelessWidget {
  const FloatingPillButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.foregroundColor,
    this.busy = false,
    this.badgeCount = 0,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final Color? foregroundColor;
  final bool busy;
  final int badgeCount;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final enabled = onPressed != null && !busy;
    final iconWidget = badgeCount > 0
        ? Badge.count(count: badgeCount, child: Icon(icon, size: 20))
        : Icon(icon, size: 20);
    return FloatingActionButton.small(
      heroTag: null,
      tooltip: tooltip,
      onPressed: enabled ? onPressed : null,
      backgroundColor: theme.scaffoldBackgroundColor,
      foregroundColor: enabled
          ? (foregroundColor ?? colors.onSurface)
          : colors.onSurface.withValues(alpha: 0.38),
      child: busy
          ? SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: colors.onSurface,
              ),
            )
          : iconWidget,
    );
  }
}

/// 悬浮标题组件，与 [FloatingPillButton] 同高同圆角。
class FloatingTitlePill extends StatelessWidget {
  const FloatingTitlePill({
    super.key,
    required this.title,
    this.maxWidth = 112,
  });

  final String title;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Material(
        color: theme.scaffoldBackgroundColor,
        elevation: 6,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(12)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Container(
          height: kFloatingTopBarHeight,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Center(
            widthFactor: 1,
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: colors.onSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
