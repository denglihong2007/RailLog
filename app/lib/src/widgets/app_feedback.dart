import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/theme/app_theme.dart';

/// 按钮内的加载指示器，固定 18×18、线宽 2。
///
/// 颜色默认取按钮图标色（`IconTheme`），避免在 `FilledButton` 上继承主题的
/// `primary` 而与按钮底色相同、几乎不可见。
class AppButtonSpinner extends StatelessWidget {
  const AppButtonSpinner({super.key, this.size = 18, this.color});

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: CircularProgressIndicator(
        strokeWidth: 2,
        color: color ?? IconTheme.of(context).color,
      ),
    );
  }
}

/// 行尾/行内加载指示器，固定 20×20、线宽 2。
class AppInlineSpinner extends StatelessWidget {
  const AppInlineSpinner({super.key, this.size = 20, this.color});

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: CircularProgressIndicator(
        strokeWidth: 2,
        color: color ?? Theme.of(context).colorScheme.primary,
      ),
    );
  }
}

/// 表单主提交按钮：忙碌时禁用并换成 [AppButtonSpinner]。
class AppSubmitButton extends StatelessWidget {
  const AppSubmitButton({
    super.key,
    required this.isBusy,
    required this.onPressed,
    required this.label,
    this.icon = Icons.save_outlined,
    this.busyLabel,
  });

  final bool isBusy;
  final VoidCallback? onPressed;
  final String label;
  final IconData icon;
  final String? busyLabel;

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      onPressed: isBusy ? null : onPressed,
      icon: isBusy ? const AppButtonSpinner() : Icon(icon),
      label: Text(isBusy ? (busyLabel ?? label) : label),
    );
  }
}

enum AppBannerVariant { info, success, warning, error }

/// 统一的内联提示条（Material 容器 + 图标 + 文字）。
class AppBanner extends StatelessWidget {
  const AppBanner({
    super.key,
    required this.message,
    this.variant = AppBannerVariant.info,
    this.icon,
    this.action,
  });

  final String message;
  final AppBannerVariant variant;
  final IconData? icon;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (background, foreground, defaultIcon) = switch (variant) {
      AppBannerVariant.info => (
        colors.tertiaryContainer,
        colors.onTertiaryContainer,
        Icons.info_outline,
      ),
      AppBannerVariant.success => (
        colors.secondaryContainer,
        colors.onSecondaryContainer,
        Icons.check_circle_outline,
      ),
      AppBannerVariant.warning => (
        colors.secondaryContainer,
        colors.onSecondaryContainer,
        Icons.info_outline,
      ),
      AppBannerVariant.error => (
        colors.errorContainer,
        colors.onErrorContainer,
        Icons.error_outline,
      ),
    };
    return Material(
      color: background,
      borderRadius: BorderRadius.circular(AppRadius.small),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: 10,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(icon ?? defaultIcon, size: 20, color: foreground),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: theme.textTheme.bodyMedium?.copyWith(color: foreground),
              ),
            ),
            if (action != null) ...[
              const SizedBox(width: AppSpacing.sm),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

/// 统一的进度条：圆角、主色、轨道使用同色 14% 透明度。
class AppProgressBar extends StatelessWidget {
  const AppProgressBar({
    super.key,
    required this.value,
    this.color,
    this.minHeight = 8,
    this.semanticsLabel,
  });

  final double? value;
  final Color? color;
  final double minHeight;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final effectiveColor = color ?? Theme.of(context).colorScheme.primary;
    return LinearProgressIndicator(
      value: value,
      minHeight: minHeight,
      borderRadius: BorderRadius.circular(AppRadius.small),
      color: effectiveColor,
      backgroundColor: effectiveColor.withValues(alpha: 0.14),
      semanticsLabel: semanticsLabel,
    );
  }
}

/// 内容顶部的细加载条，与 [AppProgressBar] 的圆角进度条区分语义。
class AppLoadingBar extends StatelessWidget {
  const AppLoadingBar({super.key, this.minHeight = 4, this.value});

  final double minHeight;
  final double? value;

  @override
  Widget build(BuildContext context) => LinearProgressIndicator(
    value: value,
    minHeight: minHeight,
  );
}

/// 进度摘要块：图标 + 标题 / `n / m` 与百分比 / 进度条。
class AppProgressSummaryTile extends StatelessWidget {
  const AppProgressSummaryTile({
    super.key,
    required this.icon,
    required this.label,
    required this.unlocked,
    required this.total,
    required this.color,
    this.semanticsLabel,
  });

  final IconData icon;
  final String label;
  final int unlocked;
  final int total;
  final Color color;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final progress = total == 0 ? 0.0 : unlocked / total;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  '$unlocked / $total',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Text(
              '${(progress * 100).round()}%',
              style: theme.textTheme.labelMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        AppProgressBar(
          value: progress,
          minHeight: 6,
          color: color,
          semanticsLabel: semanticsLabel,
        ),
      ],
    );
  }
}
