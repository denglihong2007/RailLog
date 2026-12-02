import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/pages/trip_record_details_page.dart';
import 'package:raillog/src/services/ticket_generator_settings.dart';
import 'package:raillog/src/widgets/app_card.dart';
import 'package:raillog/src/widgets/help_dialog.dart';
import 'package:raillog/src/widgets/settings/settings_section.dart';
import 'package:raillog/src/widgets/settings/settings_sub_page.dart';

class TicketGeneratorSettingsPage extends StatefulWidget {
  const TicketGeneratorSettingsPage({super.key});

  @override
  State<TicketGeneratorSettingsPage> createState() =>
      _TicketGeneratorSettingsPageState();
}

class _TicketGeneratorSettingsPageState
    extends State<TicketGeneratorSettingsPage> {
  /// 输入过程中不逐字落盘：停顿这么久、或输入框失焦时才写入。
  static const _saveDebounceDuration = Duration(milliseconds: 500);

  late final TextEditingController _passengerController;
  late final TextEditingController _maskedIdController;
  late final TextEditingController _serialPrefixController;
  late final List<FocusNode> _focusNodes;
  Timer? _saveDebounce;

  @override
  void initState() {
    super.initState();
    final settings = TicketGeneratorSettings.instance;
    _passengerController = TextEditingController(text: settings.passenger);
    _maskedIdController = TextEditingController(text: settings.maskedId);
    _serialPrefixController = TextEditingController(
      text: settings.serialPrefix,
    );
    _focusNodes = [
      for (var index = 0; index < 3; index++)
        FocusNode()..addListener(_flushWhenUnfocused),
    ];
  }

  @override
  void dispose() {
    // 防抖窗口内直接返回时补写一次，避免丢掉最后一次输入；推迟到本帧结束，
    // 免得在销毁过程中触发监听者重建。
    if (_saveDebounce?.isActive ?? false) {
      final passenger = _passengerController.text;
      final maskedId = _maskedIdController.text;
      final serialPrefix = _serialPrefixController.text;
      scheduleMicrotask(() {
        final settings = TicketGeneratorSettings.instance;
        unawaited(settings.setPassenger(passenger));
        unawaited(settings.setMaskedId(maskedId));
        unawaited(settings.setSerialPrefix(serialPrefix));
      });
    }
    _saveDebounce?.cancel();
    for (final node in _focusNodes) {
      node.dispose();
    }
    _passengerController.dispose();
    _maskedIdController.dispose();
    _serialPrefixController.dispose();
    super.dispose();
  }

  void _flushWhenUnfocused() {
    if (_focusNodes.any((node) => node.hasFocus)) return;
    _flush();
  }

  void _scheduleSave() {
    _saveDebounce?.cancel();
    _saveDebounce = Timer(_saveDebounceDuration, _flush);
  }

  void _flush() {
    _saveDebounce?.cancel();
    _saveDebounce = null;
    // 下面三个 setter 各自在值没变或格式不合法时提前返回，所以整组一起写是安全的。
    final settings = TicketGeneratorSettings.instance;
    unawaited(settings.setPassenger(_passengerController.text));
    unawaited(settings.setMaskedId(_maskedIdController.text));
    unawaited(settings.setSerialPrefix(_serialPrefixController.text));
  }

  Future<void> _showSerialNumberHelp(BuildContext context) => showHelpDialog(
    context,
    title: '铁路磁票票号说明',
    message:
        '铁路磁票（报销凭证）的21位票号由以下五部分顺序构成：\n\n'
        '• 前5位：数字格式的车站TMIS码（可前往 rail.re 查询具体车站）；\n'
        '• 第6至7位：出票机器类型（00-09为人工售票窗口，20-29为车票代售点，30-39为自动售票机）；\n'
        '• 第8至10位：3位数字的出票机器编号；\n'
        '• 第11至14位：MMDD格式的4位结算日期（一般为打印日期的下一天，'
        '即行程录入时间的次日，由软件自动生成而无需设置）；\n'
        '• 最后7位：票纸编号（通常由1位字母和6位数字组合而成，由软件自动生成而无需设置）。',
  );

  @override
  Widget build(BuildContext context) {
    return SettingsSubPage(
      title: '火车票生成器',
      children: [
        AnimatedBuilder(
          animation: TicketGeneratorSettings.instance,
          builder: (context, _) {
            final settings = TicketGeneratorSettings.instance;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SettingsCard(
                  title: '展示样式',
                  icon: Icons.confirmation_number_outlined,
                  child: _StyleGallery(
                    selected: settings.displayStyle,
                    onSelected: settings.setDisplayStyle,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                SettingsCard(
                  title: '票面规则',
                  icon: Icons.tune,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          '空调类型',
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      SegmentedButton<TicketAirConditioningChoice>(
                        segments: const [
                          ButtonSegment(
                            value: TicketAirConditioningChoice.auto,
                            label: Text('自动识别'),
                          ),
                          ButtonSegment(
                            value: TicketAirConditioningChoice.none,
                            label: Text('无'),
                          ),
                          ButtonSegment(
                            value: TicketAirConditioningChoice.air,
                            label: Text('空调'),
                          ),
                          ButtonSegment(
                            value: TicketAirConditioningChoice.newAir,
                            label: Text('新空调'),
                          ),
                        ],
                        selected: {settings.airConditioning},
                        showSelectedIcon: false,
                        onSelectionChanged: (selection) =>
                            settings.setAirConditioning(selection.single),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        '自动识别按车型判断；也可以强制指定票面空调前缀',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        secondary: const Icon(Icons.percent),
                        title: const Text('显示半价'),
                        subtitle: const Text('硬纸板票面加印「半」与半价数字'),
                        value: settings.showHalfPrice,
                        onChanged: settings.setShowHalfPrice,
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          '有效期依据',
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      SegmentedButton<TicketValidityBasis>(
                        segments: const [
                          ButtonSegment(
                            value: TicketValidityBasis.actual,
                            label: Text('实际'),
                          ),
                          ButtonSegment(
                            value: TicketValidityBasis.mileage,
                            label: Text('按里程'),
                          ),
                        ],
                        selected: {settings.validityBasis},
                        showSelectedIcon: false,
                        onSelectionChanged: (selection) =>
                            settings.setValidityBasis(selection.single),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        '「X日内到达有效」按实际发到日期或按里程计算',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                SettingsCard(
                  title: '默认票面信息',
                  icon: Icons.badge_outlined,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextFormField(
                        controller: _passengerController,
                        focusNode: _focusNodes[0],
                        decoration: const InputDecoration(
                          labelText: '默认乘车人',
                          prefixIcon: Icon(Icons.person_outline),
                          border: OutlineInputBorder(),
                        ),
                        maxLength: 30,
                        textInputAction: TextInputAction.next,
                        onChanged: (_) => _scheduleSave(),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      TextFormField(
                        controller: _maskedIdController,
                        focusNode: _focusNodes[1],
                        decoration: const InputDecoration(
                          labelText: '脱敏身份证号码',
                          prefixIcon: Icon(Icons.badge_outlined),
                          border: OutlineInputBorder(),
                        ),
                        maxLength: 30,
                        textInputAction: TextInputAction.next,
                        onChanged: (_) => _scheduleSave(),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      TextFormField(
                        controller: _serialPrefixController,
                        focusNode: _focusNodes[2],
                        decoration: InputDecoration(
                          labelText: '票号前缀',
                          helperText: '21 位票号的前 10 位',
                          prefixIcon: const Icon(Icons.numbers_outlined),
                          suffixIcon: IconButton(
                            tooltip: '票号构成说明',
                            onPressed: () => _showSerialNumberHelp(context),
                            icon: const Icon(Icons.help_outline),
                          ),
                          border: const OutlineInputBorder(),
                        ),
                        maxLength: 10,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                        ],
                        onChanged: (_) => _scheduleSave(),
                        validator: (value) =>
                            RegExp(r'^\d{10}$').hasMatch(value ?? '')
                            ? null
                            : '请输入 10 位数字',
                        autovalidateMode: AutovalidateMode.onUserInteraction,
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

/// 示例票面用的假行程，只用于设置页预览，不会写进数据库。
final TripRecord _sampleTrip = TripRecord(
  id: 1,
  ticketId: 1234567,
  trainNumber: 'G1',
  fromStation: '北京南',
  toStation: '上海虹桥',
  departureTime: DateTime(2026, 10, 21, 9),
  arrivalTime: DateTime(2026, 10, 21, 13, 28),
  mileageKm: 1318,
  viaRouteSegments: const [],
  seatType: '二等座',
  seatNumber: '05车12A号',
  price: 553,
);

const List<(TicketDisplayStyle, String, String, IconData)> _styleOptions = [
  (TicketDisplayStyle.red, '红票', '红底 · 二维码', Icons.qr_code_2),
  (TicketDisplayStyle.blue, '蓝票', '蓝底 · 二维码', Icons.qr_code_2),
  (TicketDisplayStyle.red06, '红票（06版）', '红底 · CODE128', Icons.view_week_outlined),
  (TicketDisplayStyle.blue10, '蓝票（10动车组）', '蓝底 · 和谐号', Icons.qr_code_2),
  (TicketDisplayStyle.cardboard, '硬纸板', '57×25mm · 无码 · 三色底纹', Icons.style_outlined),
  (TicketDisplayStyle.md3, 'MD3', '本地渲染 · 卡片式', Icons.widgets_outlined),
];

/// 展示样式：照 CT Photos 的缩略图墙来做，一张票一张卡片，点卡片选中。
class _StyleGallery extends StatelessWidget {
  const _StyleGallery({required this.selected, required this.onSelected});

  final TicketDisplayStyle selected;
  final ValueChanged<TicketDisplayStyle> onSelected;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const spacing = 12.0;
        final columns = ((constraints.maxWidth + spacing) / (220 + spacing))
            .floor()
            .clamp(1, 3);
        final tileWidth =
            (constraints.maxWidth - spacing * (columns - 1)) / columns;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: spacing,
              runSpacing: spacing,
              children: [
                for (final (style, label, description, icon) in _styleOptions)
                  SizedBox(
                    width: tileWidth,
                    child: _StyleOptionCard(
                      style: style,
                      label: label,
                      description: description,
                      icon: icon,
                      selected: style == selected,
                      onTap: () => onSelected(style),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '示例票面，内容均为演示数据',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        );
      },
    );
  }
}

class _StyleOptionCard extends StatelessWidget {
  const _StyleOptionCard({
    required this.style,
    required this.label,
    required this.description,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final TicketDisplayStyle style;
  final String label;
  final String description;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: AppCard.outlined(
        margin: EdgeInsets.zero,
        padding: EdgeInsets.zero,
        onTap: onTap,
        borderColor: selected ? colors.primary : null,
        borderWidth: selected ? 2 : 1,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 1800 / 1120,
              child: _StylePreview(style: style),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.sm,
                AppSpacing.md,
                AppSpacing.md,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelLarge,
                        ),
                      ),
                      if (selected) ...[
                        const SizedBox(width: AppSpacing.xs),
                        Icon(
                          Icons.check_circle,
                          size: 16,
                          color: colors.primary,
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Icon(icon, size: 14, color: colors.onSurfaceVariant),
                      const SizedBox(width: AppSpacing.xs),
                      Expanded(
                        child: Text(
                          description,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 票纸样式读内置图片；MD3 直接把票面组件缩小塞进同一个框里。
class _StylePreview extends StatelessWidget {
  const _StylePreview({required this.style});

  final TicketDisplayStyle style;

  @override
  Widget build(BuildContext context) {
    if (style == TicketDisplayStyle.md3) {
      return FittedBox(
        fit: BoxFit.contain,
        child: SizedBox(
          width: 420,
          child: DetailsTicketCard(trip: _sampleTrip),
        ),
      );
    }

    return Image.asset(
      'assets/images/ticket_samples/${style.name}.webp',
      fit: BoxFit.contain,
      errorBuilder: (context, error, stackTrace) =>
          const _StyleSampleFallback(),
    );
  }
}

class _StyleSampleFallback extends StatelessWidget {
  const _StyleSampleFallback();

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    child: Center(
      child: Icon(
        Icons.image_not_supported_outlined,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}
