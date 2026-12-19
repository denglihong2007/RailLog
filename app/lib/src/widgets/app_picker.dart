import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/services/train_service.dart';
import 'package:raillog/src/theme/app_theme.dart';
import 'package:raillog/src/widgets/app_search_field.dart';
import 'package:raillog/src/widgets/app_sheet.dart';

/// 点击选择字段的候选项。
class AppPickerOption<T> {
  const AppPickerOption({required this.value, required this.label});

  final T value;
  final String label;
}

/// 统一的点击选择字段：外观与主题输入框一致（填充、小圆角、浮动标签）。
class AppPickerField<T> extends StatelessWidget {
  const AppPickerField({
    super.key,
    required this.label,
    required this.value,
    required this.onTap,
    this.icon,
    this.enabled = true,
    this.isLoading = false,
    this.errorText,
    this.hintText = '请选择',
    this.valueBuilder,
    this.trailingIcon = Icons.expand_more,
    this.onClear,
    this.clearTooltip = '清除',
  });

  final String label;
  final T? value;
  final VoidCallback onTap;
  final IconData? icon;
  final bool enabled;
  final bool isLoading;
  final String? errorText;
  final String hintText;
  final String Function(T value)? valueBuilder;
  final IconData trailingIcon;
  final VoidCallback? onClear;
  final String clearTooltip;

  bool get _hasValue {
    final current = value;
    if (current == null) return false;
    if (current is String) return current.trim().isNotEmpty;
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final display = _hasValue
        ? (valueBuilder?.call(value as T) ?? value.toString())
        : hintText;
    final colors = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.extraSmall),
      onTap: enabled && !isLoading ? onTap : null,
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          prefixIcon: icon == null ? null : Icon(icon),
          errorText: errorText,
          enabled: enabled,
          suffixIcon: isLoading
              ? const Padding(
                  padding: EdgeInsets.all(AppSpacing.lg),
                  child: SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : onClear != null && _hasValue
              ? IconButton(
                  tooltip: clearTooltip,
                  onPressed: enabled ? onClear : null,
                  icon: Icon(Icons.clear, color: colors.onSurfaceVariant),
                )
              : Icon(trailingIcon, color: colors.onSurfaceVariant),
        ),
        child: Text(
          display,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: _hasValue
                ? colors.onSurface
                : colors.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// 统一的单选底部弹层：标题 + 可选搜索框 + 列表 + 空态。
class AppPickerSheet<T> extends StatefulWidget {
  const AppPickerSheet({
    super.key,
    required this.title,
    required this.options,
    this.selectedValue,
    this.searchable = true,
    this.stationPinyin = false,
    this.searchAutoFocus = true,
    this.emptyText = '没有匹配项',
    this.heightFactor = 0.78,
  });

  final String title;
  final List<AppPickerOption<T>> options;
  final T? selectedValue;
  final bool searchable;
  final bool stationPinyin;
  final bool searchAutoFocus;
  final String emptyText;
  final double heightFactor;

  @override
  State<AppPickerSheet<T>> createState() => _AppPickerSheetState<T>();
}

class _AppPickerSheetState<T> extends State<AppPickerSheet<T>> {
  final _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final normalizedQuery = _query.trim().toLowerCase();
    final filtered = normalizedQuery.isEmpty
        ? widget.options
        : widget.options.where((option) {
            if (widget.stationPinyin) {
              return TrainService.stationMatchesQuery(option.label, _query);
            }
            return option.label.toLowerCase().contains(normalizedQuery);
          }).toList(growable: false);
    return FractionallySizedBox(
      heightFactor: widget.heightFactor,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.md,
          AppSpacing.lg,
          AppSpacing.lg,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.title, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: AppSpacing.md),
            if (widget.searchable) ...[
              AppSearchField(
                controller: _searchController,
                autofocus: widget.searchAutoFocus,
                hintText: '搜索${widget.title}',
                onChanged: (value) => setState(() => _query = value),
              ),
              const SizedBox(height: AppSpacing.md),
            ],
            Expanded(
              child: filtered.isEmpty
                  ? Center(
                      child: Text(
                        widget.emptyText,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (context, index) {
                        final option = filtered[index];
                        final selected = option.value == widget.selectedValue;
                        return ListTile(
                          title: Text(option.label),
                          trailing: selected
                              ? const Icon(Icons.check)
                              : null,
                          onTap: () => Navigator.of(context).pop(option.value),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 弹出统一的单选底部弹层并返回选中值。
Future<T?> showAppPickerSheet<T>(
  BuildContext context, {
  required String title,
  required List<AppPickerOption<T>> options,
  T? selectedValue,
  bool searchable = true,
  bool stationPinyin = false,
  bool searchAutoFocus = true,
  String emptyText = '没有匹配项',
  double heightFactor = 0.78,
}) {
  return showAppBottomSheet<T>(
    context,
    builder: (context) => AppPickerSheet<T>(
      title: title,
      options: options,
      selectedValue: selectedValue,
      searchable: searchable,
      stationPinyin: stationPinyin,
      searchAutoFocus: searchAutoFocus,
      emptyText: emptyText,
      heightFactor: heightFactor,
    ),
  );
}
