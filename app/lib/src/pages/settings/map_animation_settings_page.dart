import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/services/map_settings.dart';
import 'package:raillog/src/widgets/app_card.dart';
import 'package:raillog/src/widgets/settings/settings_section.dart';
import 'package:raillog/src/widgets/settings/settings_sub_page.dart';

/// 线路图、地图与动画的全部显示偏好。
///
/// 简图、地图和这里读的是同一份 [MapSettings]，改完回到详情页立即生效；
/// 缩放倍率这类细参数折叠起来，常用开关仍然一眼能看到。
class MapAnimationSettingsPage extends StatelessWidget {
  const MapAnimationSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsSubPage(
      title: '地图与动画',
      children: const [
        _StationDisplayCard(),
        SizedBox(height: AppSpacing.md),
        _MapDisplayCard(),
        SizedBox(height: AppSpacing.md),
        _ZoomCard(),
        SizedBox(height: AppSpacing.md),
        _PlaybackCard(),
        SizedBox(height: AppSpacing.md),
        _TimetableCard(),
      ],
    );
  }
}

Widget _hint(BuildContext context, String text) {
  final theme = Theme.of(context);
  return Text(
    text,
    style: theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    ),
  );
}

/// 线路图与车站显示：不停靠站怎么画。接算站（换线站）始终显示。
class _StationDisplayCard extends StatelessWidget {
  const _StationDisplayCard();

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: MapSettings.instance,
    builder: (context, _) {
      final settings = MapSettings.instance;
      return SettingsCard(
        title: '不停靠站显示',
        icon: Icons.route_outlined,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<NonStopStationDisplay>(
              segments: [
                for (final mode in NonStopStationDisplay.values)
                  ButtonSegment(value: mode, label: Text(mode.label)),
              ],
              selected: {settings.nonStopDisplay},
              showSelectedIcon: false,
              onSelectionChanged: (selection) =>
                  settings.setNonStopDisplay(selection.single),
            ),
            const SizedBox(height: AppSpacing.xs),
            _hint(context, settings.nonStopDisplay.description),
            _hint(context, '换线的接算站始终显示，方便对照经由。'),
          ],
        ),
      );
    },
  );
}

/// 地图显示：动画/静态、跟随方式与自动缩放开关。
class _MapDisplayCard extends StatelessWidget {
  const _MapDisplayCard();

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: MapSettings.instance,
    builder: (context, _) {
      final settings = MapSettings.instance;
      final animated = settings.displayMode == MapDisplayMode.animated;
      return SettingsCard(
        title: '地图显示',
        icon: Icons.map_outlined,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<MapDisplayMode>(
              segments: [
                for (final mode in MapDisplayMode.values)
                  ButtonSegment(value: mode, label: Text(mode.label)),
              ],
              selected: {settings.displayMode},
              showSelectedIcon: false,
              onSelectionChanged: (selection) =>
                  settings.setDisplayMode(selection.single),
            ),
            const SizedBox(height: AppSpacing.xs),
            _hint(context, settings.displayMode.description),
            const SizedBox(height: AppSpacing.sm),
            SegmentedButton<MapFollowMode>(
              segments: [
                for (final mode in MapFollowMode.values)
                  ButtonSegment(value: mode, label: Text(mode.label)),
              ],
              selected: {settings.followMode},
              showSelectedIcon: false,
              onSelectionChanged: animated
                  ? (selection) => settings.setFollowMode(selection.single)
                  : null,
            ),
            const SizedBox(height: AppSpacing.xs),
            _hint(context, settings.followMode.description),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('智能缩放'),
              subtitle: const Text('接近始发、终到、换线和经停站时自动放大'),
              value: settings.autoZoom,
              onChanged: animated ? settings.setAutoZoom : null,
            ),
            if (!animated) _hint(context, '静态地图不播放动画，跟随与缩放暂不生效'),
          ],
        ),
      );
    },
  );
}

/// 动画缩放：各场景倍率与过渡速度，折叠收起。
class _ZoomCard extends StatelessWidget {
  const _ZoomCard();

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: MapSettings.instance,
    builder: (context, _) {
      final settings = MapSettings.instance;
      return SettingsCard(
        title: '动画缩放',
        icon: Icons.zoom_in_map_outlined,
        child: ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: AppSpacing.sm),
          shape: const Border(),
          collapsedShape: const Border(),
          title: const Text('放大倍率与过渡'),
          subtitle: _hint(
            context,
            '播放前地图显示整条线路；点播放后镜头拉到普通区间的视角，'
            '1x 表示整条行程铺满可见区域。到站倍率在这个视角上再放大，'
            '1x 即与普通区间相同。过渡速度决定放大缩回的时长。',
          ),
          children: [
            _zoomRow(
              context,
              label: '普通区间',
              value: settings.initialZoom,
              onChanged: settings.setInitialZoom,
            ),
            _zoomRow(
              context,
              label: '始发站',
              value: settings.originZoom,
              onChanged: settings.setOriginZoom,
            ),
            _zoomRow(
              context,
              label: '终到站',
              value: settings.terminalZoom,
              onChanged: settings.setTerminalZoom,
            ),
            _zoomRow(
              context,
              label: '换线站',
              value: settings.junctionZoom,
              onChanged: settings.setJunctionZoom,
            ),
            _zoomRow(
              context,
              label: '经停站',
              value: settings.stopZoom,
              onChanged: settings.setStopZoom,
            ),
            _durationRow(context, settings: settings),
            _cooldownRow(context, settings: settings),
            const SizedBox(height: AppSpacing.xs),
            _hint(
              context,
              '到站视角的可见范围另有上限：起终到 18 公里、换线站 22 公里、'
              '经停站 30 公里。长途行程的倍率再大也不会缩放到看不出车站，'
              '短途行程的倍率更近时仍按倍率来。',
            ),
            _hint(
              context,
              '连续停站或连续换线时，两次放大之间至少间隔「冷却时间」，'
              '镜头不会一停一站地来回抽动；设为 0 表示不冷却。',
            ),
          ],
        ),
      );
    },
  );
}

Widget _zoomRow(
  BuildContext context, {
  required String label,
  required double value,
  required ValueChanged<double> onChanged,
  double max = 6,
}) {
  final theme = Theme.of(context);
  final shown = value.clamp(1.0, max);
  return Row(
    children: [
      SizedBox(
        width: 84,
        child: Text(label, style: theme.textTheme.bodyMedium),
      ),
      Expanded(
        child: Slider(
          value: shown,
          min: 1,
          max: max,
          // 0.25 一档：到站倍率跨度大，档位太粗调不出中间值。
          divisions: ((max - 1) * 4).round(),
          label: '${shown.toStringAsFixed(1)}x',
          onChanged: onChanged,
        ),
      ),
      SizedBox(
        width: 44,
        child: Text(
          '${shown.toStringAsFixed(1)}x',
          textAlign: TextAlign.end,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    ],
  );
}

Widget _cooldownRow(BuildContext context, {required MapSettings settings}) {
  final theme = Theme.of(context);
  final value = settings.zoomCooldownMs.toDouble();
  final label = settings.zoomCooldownMs == 0
      ? '不冷却'
      : '${(settings.zoomCooldownMs / 1000).toStringAsFixed(1)}s';
  return Row(
    children: [
      SizedBox(
        width: 84,
        child: Text('冷却时间', style: theme.textTheme.bodyMedium),
      ),
      Expanded(
        child: Slider(
          value: value,
          min: 0,
          max: 3000,
          divisions: 12,
          label: label,
          onChanged: (next) => settings.setZoomCooldownMs(next.round()),
        ),
      ),
      SizedBox(
        width: 44,
        child: Text(
          label,
          textAlign: TextAlign.end,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    ],
  );
}

Widget _durationRow(BuildContext context, {required MapSettings settings}) {
  final theme = Theme.of(context);
  final value = settings.zoomTransitionMs.toDouble();
  return Row(
    children: [
      SizedBox(
        width: 84,
        child: Text('过渡速度', style: theme.textTheme.bodyMedium),
      ),
      Expanded(
        child: Slider(
          value: value,
          min: 200,
          max: 2000,
          divisions: 9,
          label: '${settings.zoomTransitionMs} 毫秒',
          onChanged: (next) => settings.setZoomTransitionMs(next.round()),
        ),
      ),
      SizedBox(
        width: 44,
        child: Text(
          '${settings.zoomTransitionMs}ms',
          textAlign: TextAlign.end,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    ],
  );
}

/// 动画播放：倍速说明，具体档位在详情页播放条上切。
class _PlaybackCard extends StatelessWidget {
  const _PlaybackCard();

  @override
  Widget build(BuildContext context) => SettingsCard(
    title: '动画播放',
    icon: Icons.play_circle_outline,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _hint(
          context,
          '播放条上的倍速：1x 真实时间（1 秒 = 1 秒）、1 秒 = 1 分、5 分、15 分、30 分。'
          '默认按行进方向播放，停站与通过时间都走同一条时间轴。',
        ),
        const SizedBox(height: AppSpacing.xs),
        _hint(
          context,
          '1x 下每 1 秒真实时间推进 1 秒模拟时间，适合按真实节奏回顾旅程；'
          '时间推进按帧间隔累计，界面刷新或设备卡顿都不会让时间轴漂移。',
        ),
      ],
    ),
  );
}

/// 时刻表数据：是否自动推荐版本；具体版本在行程详情页选。
class _TimetableCard extends StatelessWidget {
  const _TimetableCard();

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: MapSettings.instance,
    builder: (context, _) {
      final settings = MapSettings.instance;
      return SettingsCard(
        title: '时刻表数据',
        icon: Icons.event_note_outlined,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('自动推荐数据版本'),
              subtitle: const Text('按出发日期列出最近的两个历史时刻表版本，优先推荐能查到本趟车的一版'),
              value: settings.autoRecommendTimetableVersion,
              onChanged: settings.setAutoRecommendTimetableVersion,
            ),
            _hint(
              context,
              '当前使用的版本显示在行程详情页「时刻表版本」一栏，也可以在那里手动切换；'
              '不同行程、不同版本之间互不影响。',
            ),
          ],
        ),
      );
    },
  );
}
