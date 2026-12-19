import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/widgets/app_card.dart';

/// 异步区块统一的加载 / 空数据 / 错误状态视图。
///
/// 图标固定 36，错误态可用 [isError] 切换为错误色；主操作统一使用
/// `FilledButton.tonal`，次操作使用 `TextButton`。
class AppStatusView extends StatelessWidget {
  const AppStatusView({
    super.key,
    required this.message,
    this.title,
    this.icon = Icons.info_outline,
    this.isLoading = false,
    this.isError = false,
    this.actionLabel,
    this.onAction,
    this.secondaryActionLabel,
    this.onSecondaryAction,
    this.actionBusy = false,
    this.hint,
    this.boxed = false,
    this.iconSize = 36,
    this.padding = const EdgeInsets.all(AppSpacing.xxl),
  });

  final String message;
  final String? title;
  final IconData? icon;
  final bool isLoading;
  final bool isError;
  final String? actionLabel;
  final VoidCallback? onAction;
  final String? secondaryActionLabel;
  final VoidCallback? onSecondaryAction;
  final bool actionBusy;
  final String? hint;
  final bool boxed;
  final double iconSize;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final titleText = title;
    final hintText = hint;
    final body = Padding(
      padding: padding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isLoading)
            const CircularProgressIndicator()
          else if (icon != null)
            Icon(
              icon,
              size: iconSize,
              color: isError ? colors.error : colors.onSurfaceVariant,
            ),
          if (isLoading || icon != null)
            const SizedBox(height: AppSpacing.md),
          if (titleText != null) ...[
            Text(
              titleText,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: AppSpacing.xs),
          ],
          if (message.isNotEmpty)
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          if (hintText != null) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              hintText,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: AppSpacing.lg),
            FilledButton.tonal(
              onPressed: actionBusy ? null : onAction,
              child: Text(actionLabel!),
            ),
          ],
          if (secondaryActionLabel != null && onSecondaryAction != null) ...[
            const SizedBox(height: AppSpacing.sm),
            TextButton(
              onPressed: actionBusy ? null : onSecondaryAction,
              child: Text(secondaryActionLabel!),
            ),
          ],
        ],
      ),
    );
    if (!boxed) return Center(child: body);
    return AppCard.filled(
      color: colors.surfaceContainerLow,
      child: Center(child: body),
    );
  }
}
