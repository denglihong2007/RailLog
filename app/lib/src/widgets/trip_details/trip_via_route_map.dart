import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/models/journey_stations.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/models/trip_schedule_times.dart';
import 'package:raillog/src/services/map_settings.dart';
import 'package:raillog/src/services/rail_track_service.dart';
import 'package:raillog/src/services/route_service.dart';
import 'package:raillog/src/services/trip_animation_service.dart';
import 'package:raillog/src/services/trip_map_service.dart';
import 'package:raillog/src/widgets/trip_details/via_route_style.dart';
import 'package:raillog/src/widgets/trip_map_webview.dart';

/// 行程详情里的地图视图。
///
/// 只画当前这一趟行程：每一段折线使用 [lineStyles] 里同一条线路的颜色，
/// 与简图模式保持一致。
class TripViaRouteMap extends StatefulWidget {
  const TripViaRouteMap({
    super.key,
    required this.trip,
    required this.lineStyles,
    required this.overlay,
  });

  final TripRecord trip;
  final List<ViaRouteLineStyle> lineStyles;

  /// 简图模式已经匹配好的历史时刻表（含用户手动校准的到发时刻）。
  ///
  /// 地图模式拿它生成播放时间轴，两种模式因此共享同一套时刻。
  final TripScheduleOverlay overlay;

  @override
  State<TripViaRouteMap> createState() => _TripViaRouteMapState();
}

class _TripViaRouteMapState extends State<TripViaRouteMap> {
  late Future<_TripMapBuild> _dataFuture;

  @override
  void initState() {
    super.initState();
    _dataFuture = _load();
    // 显示模式、跟随、缩放都改在设置页里，回到这里要立刻生效，不用重新进页面。
    MapSettings.instance.addListener(_onSettingsChanged);
  }

  @override
  void dispose() {
    MapSettings.instance.removeListener(_onSettingsChanged);
    super.dispose();
  }

  void _onSettingsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant TripViaRouteMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trip.clientId != widget.trip.clientId ||
        oldWidget.trip.updatedAt != widget.trip.updatedAt) {
      _dataFuture = _load();
    }
  }

  Future<_TripMapBuild> _load() async {
    final results = await Future.wait([
      RouteService.resolveTripStations([widget.trip]),
      RailTrackService.loadData().catchError(
        (_) => const RailTrackData.empty(),
      ),
      TripMapService.loadCoordinatesCsv(),
    ]);
    final railData = results[1] as RailTrackData;
    // 与全量地图一致：管线车站表优先，coordinates.csv 只补缺。
    final coordinates = StationCoordinateIndex.fromSources(
      railData.stations.all,
      results[2] as String,
    );
    final journeyStations = results[0] as Map<String, JourneyStations>;
    final journey = journeyStations[widget.trip.clientId];
    final data = TripMapService.buildData(
      [widget.trip],
      coordinates,
      journeyStations: journeyStations,
      tracks: railData.tracks,
      // 一趟车可能跨几条线；按线路拆开才画得出各自的颜色。
      mergeAcrossLines: false,
    );
    return _TripMapBuild(
      data: data,
      coordinates: coordinates,
      tracks: railData.tracks,
      stationNames:
          journey?.stations ?? TripMapService.fallbackStationNames(widget.trip),
      legRouteNames:
          journey?.legRouteNames ??
          TripMapService.fallbackLegRouteNames(widget.trip),
    );
  }

  Future<void> _retry() async {
    final future = _load();
    setState(() => _dataFuture = future);
    await future;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = MediaQuery.sizeOf(context);
        final width = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : viewport.width;
        final height = math.min(
          math.min(640.0, viewport.height * 0.7),
          math.max(420.0, width * 0.9),
        );
        return SizedBox(
          height: height,
          child: FutureBuilder<_TripMapBuild>(
            future: _dataFuture,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return _MapStatus(
                  icon: Icons.error_outline,
                  message: '读取行程地图失败',
                  onRetry: _retry,
                );
              }
              if (!snapshot.hasData) {
                return const _MapStatus(message: '正在生成铁路行程轨迹');
              }
              final build = snapshot.data!;
              final data = build.data;
              if (data.routes.isEmpty) {
                return _MapStatus(
                  icon: Icons.location_off_outlined,
                  message: data.missingViaRouteCount > 0
                      ? '这条行程缺少经由线路，无法绘制'
                      : '这条行程的车站暂时无法定位',
                );
              }
              // 线路名对不上（例如整条经由都没记线路名）时退回第一条线路的
              // 颜色：地图至少和简图的第一条线同色，不会另起一种配色。
              final fallbackColor = widget.lineStyles.isNotEmpty
                  ? widget.lineStyles.first.color
                  : theme.colorScheme.primary;
              final routes = [
                for (final route in data.routes)
                  route.withColor(
                    _cssColor(
                      findViaRouteColor(route.lineName, widget.lineStyles) ??
                          fallbackColor,
                    ),
                  ),
              ];
              final fallbackCss = _cssColor(fallbackColor);
              // 每次 build 都按当前 overlay 重算一次：用户在地图上还没切回简图
              // 时改了时刻，播放条也能立刻跟着变，不需要重新读地图数据。
              final animation = TripAnimationService.build(
                trip: widget.trip,
                stationNames: build.stationNames,
                legRouteNames: build.legRouteNames,
                coordinates: build.coordinates,
                tracks: build.tracks,
                overlay: widget.overlay,
                lineColors: {
                  for (final style in widget.lineStyles)
                    style.route: _cssColor(style.color),
                  '手动线路': fallbackCss,
                },
                fallbackColor: fallbackCss,
              );
              final settings = MapSettings.instance;
              // 静态地图只画站点与线路，不带播放器和列车图标；站点数据仍然用
              // 同一份时间轴，所以切换模式不会丢行程、也不会重新读库。
              final animated = settings.displayMode == MapDisplayMode.animated;
              return TripMapWebView(
                backgroundColor: theme.colorScheme.surface,
                // 地图嵌在可滚动的详情页里，交给 WebView 自己处理拖动与点击。
                absorbGestures: true,
                html: buildAmapHtml(
                  routes,
                  darkMode: theme.brightness == Brightness.dark,
                  backgroundColor: _cssColor(theme.colorScheme.surface),
                  // 站点圆点统一由动画脚本画（含起终点标签），再用底图图钉
                  // 就会叠出两套标记。
                  showStationMarkers: animation == null,
                  endpoints: data.endpoints,
                  detailLevel: settings.detailLevel,
                  colorByRoute: true,
                  // 已经在这趟行程的详情里，弹窗里的车次再点一次没有去处。
                  tripLinks: false,
                  animation: animation,
                  playback: animated,
                  nonStopDisplay: settings.nonStopDisplay,
                  followMode: settings.followMode,
                  autoZoom: settings.autoZoom,
                  initialZoom: settings.initialZoom,
                  originZoom: settings.originZoom,
                  terminalZoom: settings.terminalZoom,
                  junctionZoom: settings.junctionZoom,
                  stopZoom: settings.stopZoom,
                  zoomTransitionMs: settings.zoomTransitionMs,
                  zoomCooldownMs: settings.zoomCooldownMs,
                ),
              );
            },
          ),
        );
      },
    );
  }
}

/// 地图数据与播放时间轴共用的构建结果。
///
/// 线路几何和站序只读一次；overlay 变化时只重算动画，不重新读库。
class _TripMapBuild {
  const _TripMapBuild({
    required this.data,
    required this.coordinates,
    required this.tracks,
    required this.stationNames,
    required this.legRouteNames,
  });

  final TripMapData data;
  final StationCoordinateIndex coordinates;
  final RailTrackIndex? tracks;
  final List<String> stationNames;
  final List<String> legRouteNames;
}

class _MapStatus extends StatelessWidget {
  const _MapStatus({required this.message, this.icon, this.onRetry});

  final String message;
  final IconData? icon;
  final Future<void> Function()? onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon == null)
            const SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(strokeWidth: 3),
            )
          else
            Icon(icon, size: 36, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center),
          if (onRetry != null) ...[
            const SizedBox(height: 12),
            FilledButton.tonal(onPressed: onRetry, child: const Text('重试')),
          ],
        ],
      ),
    ),
  );
}

String _cssColor(Color color) {
  final value = color.toARGB32().toRadixString(16).padLeft(8, '0');
  return '#${value.substring(2)}';
}
