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

/// 行程地图与播放时间轴共用的构建结果。
///
/// 线路几何和站序只读一次；overlay 变化时只重算动画，不重新读库。
class TripViaRouteMapBuild {
  const TripViaRouteMapBuild({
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

/// 读取一趟行程的地图数据：站序、线路折线与坐标。
Future<TripViaRouteMapBuild> loadTripViaRouteMap(TripRecord trip) async {
  final results = await Future.wait([
    RouteService.resolveTripStations([trip]),
    RailTrackService.loadData().catchError((_) => const RailTrackData.empty()),
    TripMapService.loadCoordinatesCsv(),
  ]);
  final railData = results[1] as RailTrackData;
  // 与全量地图一致：管线车站表优先，coordinates.csv 只补缺。
  final coordinates = StationCoordinateIndex.fromSources(
    railData.stations.all,
    results[2] as String,
  );
  final journeyStations = results[0] as Map<String, JourneyStations>;
  final journey = journeyStations[trip.clientId];
  final data = TripMapService.buildData(
    [trip],
    coordinates,
    journeyStations: journeyStations,
    tracks: railData.tracks,
    // 一趟车可能跨几条线；按线路拆开才画得出各自的颜色。
    mergeAcrossLines: false,
  );
  return TripViaRouteMapBuild(
    data: data,
    coordinates: coordinates,
    tracks: railData.tracks,
    stationNames:
        journey?.stations ?? TripMapService.fallbackStationNames(trip),
    legRouteNames:
        journey?.legRouteNames ?? TripMapService.fallbackLegRouteNames(trip),
  );
}

/// 行程详情里的经由线路地图。
///
/// 只画当前这一趟行程：每一段折线使用 [lineStyles] 里同一条线路的颜色，
/// 与简图里的轨道颜色一致。地图铺满父级给定的区域；传入
/// [onOpenFullscreen] 时在左上角叠放全屏按钮。
class TripViaRouteMap extends StatefulWidget {
  const TripViaRouteMap({
    super.key,
    required this.trip,
    required this.mapBuild,
    required this.lineStyles,
    required this.overlay,
    this.fitPadding,
    this.playbackBottomInset = 0,
    this.onOpenFullscreen,
  });

  final TripRecord trip;
  final TripViaRouteMapBuild mapBuild;
  final List<ViaRouteLineStyle> lineStyles;

  /// 简图一侧已经匹配好的历史时刻表（含用户手动校准的到发时刻）。
  ///
  /// 地图拿它生成播放时间轴，两种视图因此共享同一套时刻。
  final TripScheduleOverlay overlay;

  /// `setFitView` 的 [上, 下, 左, 右] 留白；手机端要把收起面板的高度让出来。
  final List<int>? fitPadding;

  /// 手机端底部面板收起后仍盖住地图下沿，播放条和地图控件一起抬高这么多像素。
  final int playbackBottomInset;

  final VoidCallback? onOpenFullscreen;

  @override
  State<TripViaRouteMap> createState() => _TripViaRouteMapState();
}

class _TripViaRouteMapState extends State<TripViaRouteMap> {
  String? _cachedKey;
  String? _cachedStateScript;
  List<TripMapRoute>? _cachedRoutes;
  TripAnimationPlan? _cachedAnimation;

  @override
  void initState() {
    super.initState();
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

  String _cacheKey(ThemeData theme) {
    final settings = MapSettings.instance;
    final styles = widget.lineStyles
        .map((style) => '${style.route}:${style.color.toARGB32()}')
        .join(',');
    final padding = (widget.fitPadding ?? const <int>[]).join(',');
    return [
      identityHashCode(widget.trip),
      identityHashCode(widget.mapBuild),
      identityHashCode(widget.overlay),
      theme.brightness.name,
      theme.colorScheme.surface.toARGB32(),
      theme.colorScheme.primary.toARGB32(),
      styles,
      settings.detailLevel.name,
      settings.displayMode.name,
      settings.nonStopDisplay.name,
      settings.followMode.name,
      settings.autoZoom,
      settings.initialZoom,
      settings.originZoom,
      settings.terminalZoom,
      settings.junctionZoom,
      settings.stopZoom,
      settings.zoomTransitionMs,
      settings.zoomCooldownMs,
      widget.playbackBottomInset,
      padding,
    ].join('|');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final build = widget.mapBuild;
    final data = build.data;
    if (data.routes.isEmpty) {
      return SizedBox.expand(
        child: _MapStatus(
          icon: Icons.location_off_outlined,
          message: data.missingViaRouteCount > 0
              ? '这条行程缺少经由线路，无法绘制'
              : '这条行程的车站暂时无法定位',
        ),
      );
    }
    final settings = MapSettings.instance;
    final cacheKey = _cacheKey(theme);
    final animated = settings.displayMode == MapDisplayMode.animated;
    final dark = theme.brightness == Brightness.dark;
    final surface = _cssColor(theme.colorScheme.surface);
    final List<TripMapRoute> routes;
    final TripAnimationPlan? animation;
    final String stateScript;
    // 详情页里时刻加载完成、车票设置变化等都会让整页重建，而地图输入往往没变。
    // 状态脚本按输入缓存；整份 HTML 只在会话首次装载页面壳时生成。
    if (_cachedStateScript != null && cacheKey == _cachedKey) {
      routes = _cachedRoutes!;
      animation = _cachedAnimation;
      stateScript = _cachedStateScript!;
    } else {
      // 线路名对不上（例如整条经由都没记线路名）时退回第一条线路的
      // 颜色：地图至少和简图的第一条线同色，不会另起一种配色。
      final fallbackColor = widget.lineStyles.isNotEmpty
          ? widget.lineStyles.first.color
          : theme.colorScheme.primary;
      routes = [
        for (final route in data.routes)
          route.withColor(
            _cssColor(
              findViaRouteColor(route.lineName, widget.lineStyles) ??
                  fallbackColor,
            ),
          ),
      ];
      final fallbackCss = _cssColor(fallbackColor);
      // 按当前 overlay 重算一次：改了时刻，播放条也能立刻跟着变，
      // 不需要重新读地图数据。
      animation = TripAnimationService.build(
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
      stateScript = buildAmapStateScript(
        routes: routes,
        endpoints: data.endpoints,
        darkMode: dark,
        backgroundColor: surface,
        // 站点圆点统一由动画脚本画（含起终点标签），再用底图图钉
        // 就会叠出两套标记。
        showStationMarkers: animation == null,
        showLegend: false,
        colorByRoute: true,
        // 已经在这趟行程的详情里，弹窗里的车次再点一次没有去处。
        tripLinks: false,
        entityLinks: false,
        detailLevel: settings.detailLevel,
        fitPadding: widget.fitPadding,
        playbackBottomInset: widget.playbackBottomInset,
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
      );
      _cachedKey = cacheKey;
      _cachedStateScript = stateScript;
      _cachedRoutes = routes;
      _cachedAnimation = animation;
    }
    final shellId = animation == null ? 'trip-static' : 'trip-animation';
    final map = TripMapWebView(
      sessionKey: 'trip-map',
      shellId: shellId,
      stateScript: stateScript,
      htmlBuilder: () => buildAmapHtml(
        routes,
        darkMode: dark,
        backgroundColor: surface,
        showStationMarkers: animation == null,
        showLegend: false,
        endpoints: data.endpoints,
        detailLevel: settings.detailLevel,
        colorByRoute: true,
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
        fitPadding: widget.fitPadding,
        playbackBottomInset: widget.playbackBottomInset,
      ),
      backgroundColor: theme.colorScheme.surface,
    );
    final onOpenFullscreen = widget.onOpenFullscreen;
    if (onOpenFullscreen == null) return SizedBox.expand(child: map);
    return Stack(
      fit: StackFit.expand,
      children: [
        map,
        Positioned(
          top: 12,
          left: 12,
          child: _MapFullscreenButton(onPressed: onOpenFullscreen),
        ),
      ],
    );
  }
}

/// 单趟行程地图的全屏页。
class TripViaRouteMapPage extends StatelessWidget {
  const TripViaRouteMapPage({
    super.key,
    required this.trip,
    required this.mapBuild,
    required this.lineStyles,
    required this.overlay,
  });

  final TripRecord trip;
  final TripViaRouteMapBuild mapBuild;
  final List<ViaRouteLineStyle> lineStyles;
  final TripScheduleOverlay overlay;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('行程地图')),
    body: TripViaRouteMap(
      trip: trip,
      mapBuild: mapBuild,
      lineStyles: lineStyles,
      overlay: overlay,
    ),
  );
}

/// 地图左上角的全屏按钮，底色与应用常规背景保持一致。
class _MapFullscreenButton extends StatelessWidget {
  const _MapFullscreenButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return FloatingActionButton.small(
      heroTag: null,
      tooltip: '全屏地图',
      onPressed: onPressed,
      backgroundColor: theme.scaffoldBackgroundColor,
      foregroundColor: theme.colorScheme.onSurface,
      child: const Icon(Icons.fullscreen, size: 20),
    );
  }
}

class _MapStatus extends StatelessWidget {
  const _MapStatus({required this.message, this.icon});

  final String message;
  final IconData? icon;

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
        ],
      ),
    ),
  );
}

String _cssColor(Color color) {
  final value = color.toARGB32().toRadixString(16).padLeft(8, '0');
  return '#${value.substring(2)}';
}
