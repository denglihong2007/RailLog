import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/pages/entity_detail_page.dart';
import 'package:raillog/src/services/db_helper.dart';
import 'package:raillog/src/services/map_settings.dart';
import 'package:raillog/src/services/trip_map_service.dart';
import 'package:raillog/src/services/trip_map_source.dart';
import 'package:raillog/src/widgets/trip_map_canvas.dart';

/// 地图背景层：先装载车站坐标与轨道数据，再按当前聚焦的行程过滤后绘制。
///
/// 种子数据只装载一次，聚焦变化只重建几何，不会重新解析全部行程。
class TripMapBackground extends StatefulWidget {
  const TripMapBackground({
    super.key,
    required this.fitPadding,
    this.tripsFuture,
    this.focusedTripIds,
    this.focusedLineName,
    this.showLegend = false,
    this.onOpenTrip,
    this.onChanged,
    this.loadingMessage = '正在生成铁路行程轨迹',
    this.showLoadingIndicator = true,
  });

  /// 为空时从本地数据库读取全部行程。
  final Future<List<TripRecord>>? tripsFuture;

  /// 为空表示不聚焦、展示全部行程；否则只展示这些行程 ID。
  final Set<int>? focusedTripIds;

  /// 聚焦线路时只绘制这些行程在该线路上的区段；为空表示不裁剪线路。
  final String? focusedLineName;
  final List<int> fitPadding;
  final bool showLegend;

  /// 弹窗里点了某趟行程时回调。
  final Future<bool?> Function(BuildContext context, TripMapTripRef trip)?
  onOpenTrip;

  /// 行程被改动后回调，调用方据此重新提供 [tripsFuture]。
  final Future<void> Function()? onChanged;
  final String loadingMessage;
  final bool showLoadingIndicator;

  @override
  State<TripMapBackground> createState() => _TripMapBackgroundState();
}

class _TripMapBackgroundState extends State<TripMapBackground> {
  TripMapSourceData? _source;
  Object? _error;
  int? _tripSignature;
  int _requestId = 0;
  bool _colorByRoute = MapSettings.instance.colorByRoute;

  // 父级（主页、看板、拖拽面板）每帧重建时数据与设置通常都没变；把上一次的
  // 建图结果缓存下来，别每次都把全部行程重新展开、查折线、合并区段。
  TripMapSourceData? _builtSource;
  Set<int>? _builtFocusedTripIds;
  String? _builtFocusedLineName;
  bool? _builtColorByRoute;
  TripMapData? _builtData;

  @override
  void initState() {
    super.initState();
    _load();
    // 「按线路着色」要按线路拆开轨迹才能各段上色，切换时重算一次地图数据。
    MapSettings.instance.addListener(_onMapSettingsChanged);
  }

  @override
  void dispose() {
    MapSettings.instance.removeListener(_onMapSettingsChanged);
    super.dispose();
  }

  void _onMapSettingsChanged() {
    // 其余显示设置由地图画布自己响应，这里只关心会影响分段方式的着色开关。
    final colorByRoute = MapSettings.instance.colorByRoute;
    if (colorByRoute == _colorByRoute) return;
    _colorByRoute = colorByRoute;
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant TripMapBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.tripsFuture, widget.tripsFuture)) _load();
  }

  Future<void> _load() async {
    final requestId = ++_requestId;
    if (_source == null && _error != null) {
      setState(() => _error = null);
    }
    try {
      final trips =
          await (widget.tripsFuture ?? DbHelper.instance.getAllTrips());
      if (!mounted || requestId != _requestId) return;
      final signature = _tripSignatureOf(trips);
      if (_source != null && signature == _tripSignature) return;
      final source = await loadTripMapSourceData(trips);
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _source = source;
        _tripSignature = signature;
        _error = null;
      });
    } catch (error) {
      if (!mounted || requestId != _requestId) return;
      if (_source == null) setState(() => _error = error);
    }
  }

  Future<void> _openTrip(TripMapTripRef trip) async {
    final opener = widget.onOpenTrip;
    if (opener == null || !mounted) return;
    final changed = await opener(context, trip);
    if (changed == true && mounted) await widget.onChanged?.call();
  }

  Future<void> _openEntity(TripMapEntityRef entity) async {
    if (!mounted) return;
    final type = switch (entity.type) {
      TripMapEntityType.station => EntityType.station,
      TripMapEntityType.route => EntityType.route,
    };
    await openEntityPage(context, type, entity.name);
  }

  @override
  Widget build(BuildContext context) {
    final source = _source;
    if (source == null) {
      final background = Theme.of(context).colorScheme.surfaceContainerLow;
      if (_error != null) {
        return ColoredBox(
          color: background,
          child: TripMapStatus(
            icon: Icons.map_outlined,
            message: '读取行程地图失败',
            onRetry: _load,
          ),
        );
      }
      return ColoredBox(
        color: background,
        child: widget.showLoadingIndicator
            ? TripMapStatus(message: widget.loadingMessage)
            : TripMapStatus(
                icon: Icons.map_outlined,
                message: widget.loadingMessage,
              ),
      );
    }

    final data = _resolveData(source);
    return TripMapCanvas(
      data: data,
      showLegend: widget.showLegend,
      fitPadding: widget.fitPadding,
      onOpenTrip: _openTrip,
      onOpenEntity: _openEntity,
    );
  }

  TripMapData _resolveData(TripMapSourceData source) {
    final focusedLineName = widget.focusedLineName;
    final cached = _builtData;
    if (cached != null &&
        identical(source, _builtSource) &&
        _sameTripIdSet(widget.focusedTripIds, _builtFocusedTripIds) &&
        focusedLineName == _builtFocusedLineName &&
        _colorByRoute == _builtColorByRoute) {
      return cached;
    }
    final focused = widget.focusedTripIds;
    final trips = focused == null
        ? source.trips
        : source.trips.where((trip) => focused.contains(trip.id));
    var data = TripMapService.buildData(
      trips,
      source.coordinates,
      journeyStations: source.journeyStations,
      tracks: source.tracks,
      // 按线路着色或聚焦线路时不能跨线合并，否则一条跨线行程会被涂成同一种
      // 颜色，也会把其他线路的区段一起保留下来。
      mergeAcrossLines: !_colorByRoute && focusedLineName == null,
    );
    if (focusedLineName != null) {
      data = TripMapService.retainLine(data, focusedLineName);
    }
    _builtSource = source;
    _builtFocusedTripIds = focused;
    _builtFocusedLineName = focusedLineName;
    _builtColorByRoute = _colorByRoute;
    _builtData = data;
    return data;
  }
}

bool _sameTripIdSet(Set<int>? first, Set<int>? second) {
  if (identical(first, second)) return true;
  if (first == null || second == null) return false;
  if (first.length != second.length) return false;
  return first.every(second.contains);
}

int _tripSignatureOf(List<TripRecord> trips) {
  var signature = trips.length;
  for (final trip in trips) {
    signature = Object.hash(
      signature,
      trip.id,
      trip.updatedAt.millisecondsSinceEpoch,
      trip.departureTime.millisecondsSinceEpoch,
      trip.fromStation,
      trip.toStation,
      trip.isRailTrip,
    );
  }
  return signature;
}
