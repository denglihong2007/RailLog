import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/services/map_settings.dart';
import 'package:raillog/src/services/trip_map_service.dart';
import 'package:raillog/src/widgets/trip_details/via_route_style.dart';
import 'package:raillog/src/widgets/trip_map_webview.dart';

/// 把一份已经算好的 [TripMapData] 画成地图。底图层级设置变化时会立即生效。
///
/// 页面壳（AppBar、筛选栏）与日期范围不在这里：主页和全量地图页各自决定
/// 怎么过滤、怎么摆。
class TripMapCanvas extends StatefulWidget {
  const TripMapCanvas({
    super.key,
    required this.data,
    this.showStationMarkers = true,
    this.showLegend = true,
    this.onOpenTrip,
    this.onOpenEntity,
    this.fitPadding,
  });

  final TripMapData data;
  final bool showStationMarkers;
  final bool showLegend;
  final ValueChanged<TripMapTripRef>? onOpenTrip;

  /// 弹窗里点了线路名或站名时回调；为空时名称只是普通文字。
  final ValueChanged<TripMapEntityRef>? onOpenEntity;

  /// `setFitView` 的 [上, 下, 左, 右] 留白（不是 CSS 顺序）。主页要把底部
  /// 折叠面板的高度让出来，全量地图页用默认值。
  final List<int>? fitPadding;

  @override
  State<TripMapCanvas> createState() => _TripMapCanvasState();
}

class _TripMapCanvasState extends State<TripMapCanvas> {
  @override
  void initState() {
    super.initState();
    MapSettings.instance.addListener(_onMapSettingsChanged);
  }

  @override
  void dispose() {
    MapSettings.instance.removeListener(_onMapSettingsChanged);
    super.dispose();
  }

  void _onMapSettingsChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    if (data.tripCount == 0) {
      return const TripMapStatus(
        icon: Icons.route_outlined,
        message: '所选日期内没有铁路行程',
      );
    }
    if (data.routes.isEmpty) {
      return TripMapStatus(
        icon: Icons.location_off_outlined,
        message: data.missingViaRouteCount == data.tripCount
            ? '所选行程缺少经由线路，无法绘制'
            : '所选行程的车站暂时无法定位',
      );
    }

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final settings = MapSettings.instance;
    final colorByRoute = settings.colorByRoute;
    return TripMapWebView(
      backgroundColor: theme.colorScheme.surface,
      onOpenTrip: widget.onOpenTrip,
      onOpenEntity: widget.onOpenEntity,
      html: buildAmapHtml(
        colorByRoute
            ? _colorRoutesByLine(data.routes, theme.colorScheme)
            : data.routes,
        darkMode: isDark,
        backgroundColor: _cssColor(theme.colorScheme.surface),
        showStationMarkers: widget.showStationMarkers,
        showLegend: widget.showLegend,
        endpoints: data.endpoints,
        detailLevel: settings.detailLevel,
        colorByRoute: colorByRoute,
        entityLinks: widget.onOpenEntity != null,
        fitPadding: widget.fitPadding,
      ),
    );
  }
}

class TripMapStatus extends StatelessWidget {
  const TripMapStatus({
    super.key,
    required this.message,
    this.icon,
    this.onRetry,
  });

  final String message;
  final IconData? icon;
  final Future<void> Function()? onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon == null)
            const CircularProgressIndicator()
          else
            Icon(icon, size: 40, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center),
          if (onRetry != null) ...[
            const SizedBox(height: 16),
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

/// 按线路原名分配颜色；同一条线路的多个区段共用一个颜色。
///
/// 与简图的配色同一套种子色，主页/全量地图和行程详情看起来才是一回事。
/// 没有线路名的区段统一用一种中性灰，不会在每段之间反复换方向色。
List<TripMapRoute> _colorRoutesByLine(
  List<TripMapRoute> routes,
  ColorScheme colors,
) {
  final palette = viaRoutePalette(colors);
  final fallback = _cssColor(colors.outline);
  final assigned = <String, String>{};
  return [
    for (final route in routes)
      route.withColor(() {
        final line = route.lineName?.trim() ?? '';
        if (line.isEmpty) return fallback;
        return assigned.putIfAbsent(
          line,
          () => _cssColor(palette[assigned.length % palette.length]),
        );
      }()),
  ];
}
