import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/pages/entity_detail_page.dart';
import 'package:raillog/src/pages/settings/display_settings_page.dart';
import 'package:raillog/src/services/db_helper.dart';
import 'package:raillog/src/services/engagement_prompt_service.dart';
import 'package:raillog/src/services/map_settings.dart';
import 'package:raillog/src/services/trip_map_service.dart';
import 'package:raillog/src/services/trip_map_source.dart';
import 'package:raillog/src/widgets/engagement_prompt.dart';
import 'package:raillog/src/widgets/motion/m3_motion.dart';
import 'package:raillog/src/widgets/trip_map_canvas.dart';

enum _DatePreset { all, thisYear, recentYear, custom }

/// 打开地图弹窗里的某趟行程。返回 `true` 表示行程被改动过（例如删除），
/// 地图需要重新读取数据。
typedef TripMapTripOpener = Future<bool?> Function(
  BuildContext context,
  TripMapTripRef trip,
);

class TripMapPage extends StatefulWidget {
  const TripMapPage({
    super.key,
    this.trips,
    this.openTrip,
    this.focusedTripIds,
    this.focusedLineName,
  });

  final List<TripRecord>? trips;

  /// 弹窗行点击后的跳转方式。自己的地图打开本地详情，他人主页的地图打开
  /// 只读的公开详情——要不要区分的决定权在调用方。为空时弹窗行不可点。
  final TripMapTripOpener? openTrip;

  /// 从某个统计页的全屏入口进来时，沿用该页当前的聚焦范围。
  final Set<int>? focusedTripIds;
  final String? focusedLineName;

  @override
  State<TripMapPage> createState() => _TripMapPageState();
}

class _TripMapPageState extends State<TripMapPage> {
  late Future<TripMapSourceData> _sourceFuture;
  TripMapSourceData? _lastSource;
  _DatePreset _preset = _DatePreset.all;
  DateTimeRange? _customRange;
  bool _colorByRoute = MapSettings.instance.colorByRoute;

  TripMapSourceData? _builtSource;
  String? _builtRangeKey;
  bool? _builtColorByRoute;
  TripMapData? _builtData;
  bool _mapViewedPromptScheduled = false;

  @override
  void initState() {
    super.initState();
    _sourceFuture = _loadSource();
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

  Future<TripMapSourceData> _loadSource() async {
    final trips = widget.trips ?? await DbHelper.instance.getAllTrips();
    return loadTripMapSourceData(trips);
  }

  Future<void> _retry() async {
    final future = _loadSource();
    setState(() => _sourceFuture = future);
    await future;
  }

  Future<void> _openTrip(TripMapTripRef trip) async {
    final opener = widget.openTrip;
    if (opener == null || !mounted) return;
    final changed = await opener(context, trip);
    // 行程被删掉后地图还拿着旧数据，重新读一遍；只是看了一眼就不用刷新，
    // 免得每次返回都闪一次加载态。
    if (changed == true && mounted) await _retry();
  }

  Future<void> _openEntity(TripMapEntityRef entity) async {
    if (!mounted) return;
    final type = switch (entity.type) {
      TripMapEntityType.station => EntityType.station,
      TripMapEntityType.route => EntityType.route,
    };
    await openEntityPage(context, type, entity.name);
  }

  Future<void> _openDisplaySettings() async {
    await Navigator.of(context)
        .push<void>(m3PageRoute(builder: (_) => const DisplaySettingsPage()));
    // 底图层级、按线路着色和主题都可能在外观与显示里改过，回来后重建地图。
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('地图'),
      actions: [
        IconButton(
          tooltip: '外观与显示',
          icon: const Icon(Icons.settings_outlined),
          onPressed: _openDisplaySettings,
        ),
        const SizedBox(width: 4),
      ],
    ),
    body: FutureBuilder<TripMapSourceData>(
      future: _sourceFuture,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return TripMapStatus(
            icon: Icons.error_outline,
            message: '读取行程地图失败',
            onRetry: _retry,
          );
        }
        // 行程被删掉后重新读数据时先留着旧地图，等新数据回来直接换线，
        // 不要把整张地图卸掉重挂。
        final source = snapshot.data ?? _lastSource;
        if (source == null) {
          return const TripMapStatus(message: '正在生成铁路行程轨迹');
        }
        if (snapshot.hasData) _lastSource = source;

        final range = _selectedRange();
        final data = _resolveData(source, range);
        _scheduleMapViewedPrompt(data);
        return Column(
          children: [
            _FilterBar(
              preset: _preset,
              customRange: _customRange,
              data: data,
              onPresetChanged: (preset) => setState(() => _preset = preset),
              onCustomRange: () => _selectCustomRange(source.trips),
            ),
            Expanded(
              child: TripMapCanvas(
                data: data,
                onOpenTrip: _openTrip,
                onOpenEntity: _openEntity,
              ),
            ),
          ],
        );
      },
    ),
  );

  void _scheduleMapViewedPrompt(TripMapData data) {
    if (_mapViewedPromptScheduled ||
        widget.trips != null ||
        data.mappedTripCount == 0) {
      return;
    }
    _mapViewedPromptScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      maybeShowEngagementPrompt(context, EngagementPromptEvent.tripMapViewed);
    });
  }

  TripMapData _resolveData(TripMapSourceData source, DateTimeRange? range) {
    final rangeKey = range == null
        ? ''
        : '${range.start.microsecondsSinceEpoch}:${range.end.microsecondsSinceEpoch}:${widget.focusedTripIds?.length ?? -1}:${widget.focusedTripIds?.map((id) => id).join(',') ?? ''}:${widget.focusedLineName ?? ''}';
    final cached = _builtData;
    if (cached != null &&
        identical(source, _builtSource) &&
        rangeKey == _builtRangeKey &&
        _colorByRoute == _builtColorByRoute) {
      return cached;
    }
    final focusedTripIds = widget.focusedTripIds;
    final trips = focusedTripIds == null
        ? source.trips
        : source.trips
              .where((trip) => focusedTripIds.contains(trip.id))
              .toList(growable: false);
    var data = TripMapService.buildData(
      trips,
      source.coordinates,
      journeyStations: source.journeyStations,
      tracks: source.tracks,
      // 按线路着色时不能跨线合并，否则一条跨线行程会被涂成同一种颜色。
      mergeAcrossLines: !_colorByRoute,
      start: range?.start,
      endExclusive: range == null
          ? null
          : DateTime(range.end.year, range.end.month, range.end.day + 1),
    );
    final focusedLineName = widget.focusedLineName;
    if (focusedLineName != null) {
      data = TripMapService.retainLine(data, focusedLineName);
    }
    _builtSource = source;
    _builtRangeKey = rangeKey;
    _builtColorByRoute = _colorByRoute;
    _builtData = data;
    return data;
  }

  DateTimeRange? _selectedRange() {
    final now = DateTime.now();
    return switch (_preset) {
      _DatePreset.all => null,
      _DatePreset.thisYear => DateTimeRange(
        start: DateTime(now.year),
        end: DateTime(now.year, now.month, now.day),
      ),
      _DatePreset.recentYear => DateTimeRange(
        start: DateTime(now.year - 1, now.month, now.day),
        end: DateTime(now.year, now.month, now.day),
      ),
      _DatePreset.custom => _customRange,
    };
  }

  Future<void> _selectCustomRange(List<TripRecord> trips) async {
    final railDates = trips
        .where((trip) => trip.isRailTrip)
        .map((trip) => trip.departureTime)
        .toList();
    final now = DateTime.now();
    final earliest = railDates.isEmpty
        ? DateTime(now.year - 10)
        : railDates.reduce((a, b) => a.isBefore(b) ? a : b);
    final latest = railDates.isEmpty
        ? now
        : railDates.reduce((a, b) => a.isAfter(b) ? a : b);
    final firstDate = DateTime(earliest.year, earliest.month, earliest.day);
    final lastTripDate = DateTime(latest.year, latest.month, latest.day);
    final today = DateTime(now.year, now.month, now.day);
    final lastDate = lastTripDate.isAfter(today) ? lastTripDate : today;
    final selected = await showDateRangePicker(
      context: context,
      firstDate: firstDate,
      lastDate: lastDate,
      initialDateRange: _customRange,
      helpText: '筛选出发日期',
      saveText: '应用',
    );
    if (selected == null || !mounted) return;
    setState(() {
      _customRange = selected;
      _preset = _DatePreset.custom;
    });
  }
}

class _FilterBar extends StatelessWidget {
  const _FilterBar({
    required this.preset,
    required this.customRange,
    required this.data,
    required this.onPresetChanged,
    required this.onCustomRange,
  });

  final _DatePreset preset;
  final DateTimeRange? customRange;
  final TripMapData data;
  final ValueChanged<_DatePreset> onPresetChanged;
  final VoidCallback onCustomRange;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _choice('全部', _DatePreset.all),
                    const SizedBox(width: 8),
                    _choice('今年', _DatePreset.thisYear),
                    const SizedBox(width: 8),
                    _choice('近一年', _DatePreset.recentYear),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      avatar: const Icon(Icons.date_range_outlined, size: 18),
                      label: Text(
                        preset == _DatePreset.custom && customRange != null
                            ? '${_date(customRange!.start)} 至 ${_date(customRange!.end)}'
                            : '自定义',
                      ),
                      selected: preset == _DatePreset.custom,
                      onSelected: (_) => onCustomRange(),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
            Text(
              '${data.mappedTripCount}/${data.tripCount} 段轨迹',
              style: Theme.of(context).textTheme.labelMedium
                  ?.copyWith(color: colors.onSurfaceVariant),
            ),
            if (data.missingStations.isNotEmpty) ...[
              const SizedBox(width: 6),
              Tooltip(
                message: '无法定位：${data.missingStations.join('、')}',
                child: Icon(
                  Icons.location_off_outlined,
                  size: 18,
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _choice(String label, _DatePreset value) => ChoiceChip(
    label: Text(label),
    selected: preset == value,
    onSelected: (_) => onPresetChanged(value),
  );
}

String _date(DateTime date) =>
    '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
