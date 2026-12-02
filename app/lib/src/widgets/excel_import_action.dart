import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/services/trip_excel_import_prompt_service.dart';
import 'package:raillog/src/services/trip_excel_import_service.dart';
import 'package:raillog/src/theme/app_theme.dart';

Future<void> showExcelImportGuide(
  BuildContext context, {
  required VoidCallback onPick,
}) async {
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      icon: const Icon(Icons.upload_file_outlined),
      title: const Text('从 Excel 导入行程'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: AppLayout.compactMaxWidth),
        child: const SingleChildScrollView(child: ExcelImportGuide()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: () {
            Navigator.of(dialogContext).pop();
            onPick();
          },
          icon: const Icon(Icons.folder_open_outlined),
          label: const Text('选择 Excel 文件'),
        ),
      ],
    ),
  );
}

Future<TripExcelImportResult?> pickAndImportExcel(BuildContext context) async {
  const excelType = XTypeGroup(
    label: 'Excel 工作簿',
    extensions: ['xlsx'],
    mimeTypes: [
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    ],
  );
  final selection = await openFile(acceptedTypeGroups: const [excelType]);
  if (selection == null || !context.mounted) return null;
  try {
    final bytes = await selection.readAsBytes();
    final result = await TripExcelImportService.importBytes(bytes);
    if (!context.mounted) return null;
    final skipped = result.skipped == 0 ? '' : '，跳过 ${result.skipped} 条重复行程';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已导入 ${result.imported} 条行程$skipped')),
    );
    return result;
  } on TripExcelImportException catch (error) {
    if (!context.mounted) return null;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: Icon(
          Icons.error_outline,
          color: Theme.of(dialogContext).colorScheme.error,
        ),
        title: const Text('无法导入'),
        content: SelectableText(error.message),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
    return null;
  } catch (error) {
    if (!context.mounted) return null;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('导入失败：$error')));
    return null;
  }
}

class ExcelImportGuide extends StatelessWidget {
  const ExcelImportGuide({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '表格第一行是列名，从第二行起每行一条行程。最省事的做法是先导出一份 RailLog Excel，'
          '在「行程」工作表里接着往下填。',
          style: TextStyle(color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: AppSpacing.lg),
        const _AiPromptCard(),
        const SizedBox(height: AppSpacing.lg),
        const _ImportGuideItem(
          icon: Icons.view_column_outlined,
          title: '必填列',
          detail:
              '本地记录号、车次/班次、出发站、到达站、出发时间。列名需与这里完全一致，'
              '列的顺序随意；本地记录号可留空，表示新增行程。',
        ),
        const SizedBox(height: AppSpacing.md),
        const _ImportGuideItem(
          icon: Icons.calendar_month_outlined,
          title: '日期与数字',
          detail:
              '出发时间、到达时间使用 Excel 日期时间单元格，或 yyyy-MM-dd HH:mm:ss 文本；'
              '里程、票价只填写数字，不要带单位或千分位。',
        ),
        const SizedBox(height: AppSpacing.md),
        const _ImportGuideItem(
          icon: Icons.description_outlined,
          title: '工作表与文件',
          detail: '工作表命名为「行程」；保存为 .xlsx。不支持 .xls 和 .csv。',
        ),
        const SizedBox(height: AppSpacing.md),
        const _ImportGuideItem(
          icon: Icons.tune_outlined,
          title: '其他字段',
          detail:
              '车型、承运单位、席别、座位号、备注、行程类型可选；席别和承运单位请使用 RailLog '
              '下拉里的选项名称（「无座」写在座位号里）。行程类型留空按铁路行程处理；'
              '「分组」填相同名称的行程会合并成一张卡片；行程编号和乘坐时长会被忽略。',
        ),
        const SizedBox(height: AppSpacing.md),
        const _ImportGuideItem(
          icon: Icons.route_outlined,
          title: '经由线路',
          detail:
              '「经由线路(JSON)」建议保留导出文件中的原值：需为合法 JSON 数组，'
              '各段首尾相接并覆盖出发站到到达站，格式不对会整行报错。',
        ),
        const SizedBox(height: AppSpacing.lg),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: colors.secondaryContainer,
            borderRadius: BorderRadius.circular(AppRadius.small),
          ),
          child: Text(
            '导入规则：本地记录号匹配已有行程时更新该行程，为空或不存在时新增行程。'
            '文件里没有「分组」列时，更新会保留原有分组。',
            style: TextStyle(color: colors.onSecondaryContainer),
          ),
        ),
      ],
    );
  }
}

/// 让用户把整理表格的活儿交给 AI：复制提示词，连同自己的表格一起发过去。
class _AiPromptCard extends StatefulWidget {
  const _AiPromptCard();

  @override
  State<_AiPromptCard> createState() => _AiPromptCardState();
}

class _AiPromptCardState extends State<_AiPromptCard> {
  bool _copied = false;

  Future<void> _copyPrompt() async {
    await Clipboard.setData(
      ClipboardData(text: TripExcelImportPromptService.build()),
    );
    if (mounted) setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppRadius.small),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.auto_awesome_outlined,
                size: 20,
                color: colors.primary,
              ),
              const SizedBox(width: AppSpacing.sm),
              Text(
                '用 AI 整理现有表格',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '手上已有一份自己的表格？复制提示词，连同表格一起发给 AI 助手，'
            '让它按 RailLog 的导入规范重排成 .xlsx 后再导入。',
          ),
          const SizedBox(height: AppSpacing.sm),
          OutlinedButton.icon(
            onPressed: _copyPrompt,
            icon: Icon(
              _copied ? Icons.check : Icons.copy_all_outlined,
              size: 18,
            ),
            label: Text(_copied ? '已复制，粘贴给 AI 助手' : '复制 AI 提示词'),
          ),
        ],
      ),
    );
  }
}

class _ImportGuideItem extends StatelessWidget {
  const _ImportGuideItem({
    required this.icon,
    required this.title,
    required this.detail,
  });

  final IconData icon;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(icon, size: 20),
      const SizedBox(width: 12),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 3),
            Text(detail),
          ],
        ),
      ),
    ],
  );
}
