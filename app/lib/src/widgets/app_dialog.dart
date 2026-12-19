import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:raillog/src/theme/app_theme.dart';

/// 统一的确认弹窗：取消在左（TextButton），确认在右（FilledButton）。
///
/// [destructive] 为 true 时确认按钮使用主题的 error / onError 配色。
Future<bool?> showAppConfirmDialog(
  BuildContext context, {
  required String title,
  required Widget content,
  required String confirmLabel,
  String cancelLabel = '取消',
  bool destructive = false,
  IconData? icon,
}) {
  return showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      final colors = Theme.of(dialogContext).colorScheme;
      return AlertDialog(
        icon: icon == null ? null : Icon(icon),
        title: Text(title),
        content: content,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(cancelLabel),
          ),
          FilledButton(
            style: destructive
                ? FilledButton.styleFrom(
                    backgroundColor: colors.error,
                    foregroundColor: colors.onError,
                  )
                : null,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      );
    },
  );
}

/// 统一的提示弹窗（只有关闭按钮）。
Future<void> showAppMessageDialog(
  BuildContext context, {
  required String title,
  required Widget content,
  String closeLabel = '知道了',
  IconData? icon,
  bool isError = false,
}) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      icon: icon == null
          ? null
          : Icon(
              icon,
              color: isError
                  ? Theme.of(dialogContext).colorScheme.error
                  : null,
            ),
      title: Text(title),
      content: content,
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: Text(closeLabel),
        ),
      ],
    ),
  );
}

/// 向淘宝商家发送下载 Key 的弹窗（行程列表与车票详情共用）。
/// 返回 true 表示用户选择前往淘宝。
Future<bool?> showOrderDownloadKeyDialog(
  BuildContext context, {
  required String key,
  required DateTime expiresAt,
  required String message,
  String cancelLabel = '关闭',
}) {
  return showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) {
      final theme = Theme.of(dialogContext);
      final colors = theme.colorScheme;
      final local = expiresAt.toLocal();
      String two(int value) => value.toString().padLeft(2, '0');
      final expiry =
          '${local.year.toString().padLeft(4, '0')}-${two(local.month)}-${two(local.day)} '
          '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
      return AlertDialog(
        icon: const Icon(Icons.key_outlined),
        title: const Text('向商家发送下载 Key'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(message),
            const SizedBox(height: AppSpacing.lg),
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.lg,
                vertical: AppSpacing.md,
              ),
              decoration: BoxDecoration(
                color: colors.surfaceContainer,
                borderRadius: BorderRadius.circular(AppRadius.small),
              ),
              child: SelectableText(
                key,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            Text('Key 有效期至 $expiry。', style: theme.textTheme.bodySmall),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: key));
              if (!dialogContext.mounted) return;
              ScaffoldMessenger.of(
                dialogContext,
              ).showSnackBar(const SnackBar(content: Text('Key 已复制')));
            },
            icon: const Icon(Icons.copy_outlined),
            label: const Text('复制 Key'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(cancelLabel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('前往淘宝'),
          ),
        ],
      );
    },
  );
}
