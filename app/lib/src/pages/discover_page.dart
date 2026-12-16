import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/models/dashboard_trip_entry.dart';
import 'package:raillog/src/models/discover_search_models.dart';
import 'package:raillog/src/models/station_line_direction.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/models/via_route_segment.dart';
import 'package:raillog/src/pages/all_trips_page.dart';
import 'package:raillog/src/services/discover_service.dart';
import 'package:raillog/src/services/railgo_links.dart';
import 'package:raillog/src/services/railgo_service.dart';
import 'package:raillog/src/services/train_service.dart';
import 'package:raillog/src/widgets/app_card.dart';
import 'package:raillog/src/widgets/motion/m3_motion.dart';

enum _DiscoverSortMode { departure, novelty }

class DiscoverPage extends StatefulWidget {
  const DiscoverPage({super.key});

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  DiscoverQueryMode _mode = DiscoverQueryMode.stationToStation;
  _DiscoverSortMode _sortMode = _DiscoverSortMode.departure;
  late DateTime _date;
  List<String> _stationNames = const [];
  bool _loadingStations = true;
  String _fromStation = '';
  String _toStation = '';
  String _station = '';
  bool _searching = false;
  bool _hasSearched = false;
  String? _error;
  DiscoverSearchResult? _result;
  DiscoverStationSearchSession? _stationSession;
  bool _loadingMore = false;
  int _loadMoreProgressDone = 0;
  int _loadMoreProgressTotal = 0;
  int _requestId = 0;
  int _trainProgressDone = 0;
  int _trainProgressTotal = 0;
  bool _showExperienced = false;
  Set<DiscoverNoveltyType> _noveltyFilters = {};

  @override
  void initState() {
    super.initState();
    _date = _chinaToday();
    _loadStationNames();
  }

  Future<void> _loadStationNames() async {
    try {
      final names = await TrainService.getStationNames();
      if (!mounted) return;
      setState(() {
        _stationNames = names;
        _loadingStations = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingStations = false);
    }
  }

  DateTime _chinaToday() {
    final now = DateTime.now().toUtc().add(const Duration(hours: 8));
    return DateTime(now.year, now.month, now.day);
  }

  void _clearResults() {
    _requestId++;
    _result = null;
    _stationSession = null;
    _hasSearched = false;
    _error = null;
    _searching = false;
    _loadingMore = false;
    _showExperienced = false;
    _noveltyFilters = {};
    _trainProgressDone = 0;
    _trainProgressTotal = 0;
    _loadMoreProgressDone = 0;
    _loadMoreProgressTotal = 0;
  }

  void _setMode(DiscoverQueryMode mode) {
    if (mode == _mode) return;
    setState(() {
      _mode = mode;
      _clearResults();
    });
  }

  void _setStationValue(VoidCallback update) {
    setState(() {
      update();
      _clearResults();
    });
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2020, 1, 1),
      lastDate: DateTime.now().add(const Duration(days: 3650)),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _date = picked;
      _clearResults();
    });
  }

  Future<void> _pickStation(
    String title,
    String selectedValue,
    ValueChanged<String> onPicked,
  ) async {
    if (_stationNames.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('车站列表尚未加载完成')));
      return;
    }
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _DiscoverStationPickerSheet(
        title: title,
        stations: _stationNames,
        selectedValue: selectedValue,
      ),
    );
    if (result == null || !mounted) return;
    _setStationValue(() => onPicked(result));
  }

  Future<void> _search() async {
    FocusScope.of(context).unfocus();
    if (_mode == DiscoverQueryMode.stationToStation) {
      if (_fromStation.isEmpty || _toStation.isEmpty) {
        _showMessage('请选择始发站和终到站');
        return;
      }
      if (_fromStation == _toStation) {
        _showMessage('始发站和终到站不能相同');
        return;
      }
    } else if (_station.isEmpty) {
      _showMessage('请选择要查询的车站');
      return;
    }

    final requestId = ++_requestId;
    setState(() {
      _searching = true;
      _hasSearched = true;
      _error = null;
      _result = null;
      _stationSession = null;
      _loadingMore = false;
      _showExperienced = false;
      _noveltyFilters = {};
      _trainProgressDone = 0;
      _trainProgressTotal = 0;
      _loadMoreProgressDone = 0;
      _loadMoreProgressTotal = 0;
    });

    try {
      final DiscoverSearchResult result;
      DiscoverStationSearchSession? stationSession;
      if (_mode == DiscoverQueryMode.stationToStation) {
        result = await DiscoverService.searchStationToStation(
          fromStation: _fromStation,
          toStation: _toStation,
          date: _date,
        );
      } else {
        final session = await DiscoverService.startStationSearch(
          stationName: _station,
          date: _date,
        );
        if (!mounted || requestId != _requestId) return;
        stationSession = session;
        result = await session.loadMore(
          onTrainProgress: (completed, total) {
            if (!mounted || requestId != _requestId) return;
            setState(() {
              _trainProgressDone = completed;
              _trainProgressTotal = total;
            });
          },
        );
      }
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _searching = false;
        _result = result;
        _stationSession = stationSession;
      });
    } catch (error) {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _searching = false;
        _error = error is RailGoException ? error.message : '查询失败，请稍后重试';
      });
    }
  }

  Future<void> _loadMoreStation() async {
    final session = _stationSession;
    if (session == null || _loadingMore || !session.hasMore) return;
    final requestId = _requestId;
    setState(() {
      _loadingMore = true;
      _loadMoreProgressDone = 0;
      _loadMoreProgressTotal = 0;
    });
    try {
      final result = await session.loadMore(
        onTrainProgress: (completed, total) {
          if (!mounted || requestId != _requestId) return;
          setState(() {
            _loadMoreProgressDone = completed;
            _loadMoreProgressTotal = total;
          });
        },
      );
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _loadingMore = false;
        _result = result;
      });
    } catch (error) {
      if (!mounted || requestId != _requestId) return;
      setState(() => _loadingMore = false);
      _showMessage(error is RailGoException ? error.message : '加载失败，请稍后重试');
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  int _compareEntries(DiscoverTrainEntry a, DiscoverTrainEntry b) {
    if (_sortMode == _DiscoverSortMode.novelty) {
      final score = b.noveltyScore.compareTo(a.noveltyScore);
      if (score != 0) return score;
    }
    final time = a.departureSortMinutes.compareTo(b.departureSortMinutes);
    if (time != 0) return time;
    return a.trainNumber.compareTo(b.trainNumber);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final items = <Widget>[
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('发现', style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '查一查车次，看看哪些车型、承运单位和线路还没体验过',
            style: Theme.of(context).textTheme.bodyLarge
                ?.copyWith(color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: AppSpacing.xxl),
          _buildQueryCard(context),
          const SizedBox(height: AppSpacing.lg),
        ],
      ),
      ..._buildResultItems(context),
    ];
    return ColoredBox(
      color: colors.surfaceContainerLowest,
      child: ListView.builder(
        padding: AppSpacing.pageFor(context),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        itemCount: items.length,
        itemBuilder: (context, index) => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: AppLayout.contentMaxWidth,
            ),
            child: items[index],
          ),
        ),
      ),
    );
  }

  Widget _buildQueryCard(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final searching = _searching;
    return AppCard.filled(
      title: '车次查询',
      icon: Icons.explore_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('查询日期', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpacing.sm),
          ListTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg,
              vertical: 2,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.small),
            ),
            tileColor: colors.surfaceContainerHighest,
            leading: const Icon(Icons.calendar_today_outlined),
            title: Text(
              _formatDate(_date),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            subtitle: const Text('查询车次运行日期'),
            onTap: _pickDate,
          ),
          const SizedBox(height: AppSpacing.xl),
          SegmentedButton<DiscoverQueryMode>(
            segments: const [
              ButtonSegment(
                value: DiscoverQueryMode.stationToStation,
                icon: Icon(Icons.swap_horiz_outlined),
                label: Text('站站查询'),
              ),
              ButtonSegment(
                value: DiscoverQueryMode.station,
                icon: Icon(Icons.location_on_outlined),
                label: Text('车站查询'),
              ),
            ],
            selected: {_mode},
            onSelectionChanged: (selection) => _setMode(selection.single),
          ),
          const SizedBox(height: AppSpacing.lg),
          if (_mode == DiscoverQueryMode.stationToStation) ...[
            Row(
              children: [
                Expanded(
                  child: _StationFieldTile(
                    key: const ValueKey('discover-from-station'),
                    label: '始发站',
                    icon: Icons.trip_origin_outlined,
                    value: _fromStation,
                    enabled: _stationNames.isNotEmpty && !searching,
                    onTap: () => _pickStation(
                      '选择始发站',
                      _fromStation,
                      (value) => _fromStation = value,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: _StationFieldTile(
                    key: const ValueKey('discover-to-station'),
                    label: '终到站',
                    icon: Icons.location_on_outlined,
                    value: _toStation,
                    enabled: _stationNames.isNotEmpty && !searching,
                    onTap: () => _pickStation(
                      '选择终到站',
                      _toStation,
                      (value) => _toStation = value,
                    ),
                  ),
                ),
              ],
            ),
          ] else
            _StationFieldTile(
              key: const ValueKey('discover-station'),
              label: '查询车站',
              icon: Icons.location_on_outlined,
              value: _station,
              enabled: _stationNames.isNotEmpty && !searching,
              onTap: () =>
                  _pickStation('选择查询车站', _station, (value) => _station = value),
            ),
          if (_loadingStations) ...[
            const SizedBox(height: AppSpacing.sm),
            const LinearProgressIndicator(minHeight: 2),
          ] else if (_stationNames.isEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              '车站列表暂不可用',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: colors.error),
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.icon(
              key: const ValueKey('discover-search-button'),
              onPressed: searching ? null : _search,
              icon: searching
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.search),
              label: Text(searching ? '查询中' : '查询'),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildResultItems(BuildContext context) {
    if (_searching) {
      final colors = Theme.of(context).colorScheme;
      final progressText =
          _mode == DiscoverQueryMode.station && _trainProgressTotal > 0
          ? '正在查询车次信息 $_trainProgressDone / $_trainProgressTotal'
          : _mode == DiscoverQueryMode.station
          ? '正在查询车站与车次信息...'
          : '正在查询车次并匹配历史行程...';
      return [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
          child: Column(
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: AppSpacing.md),
              Text(
                progressText,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ];
    }
    if (_error case final error?) {
      final colors = Theme.of(context).colorScheme;
      return [
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.md),
          child: AppCard.filled(
            color: colors.errorContainer,
            child: Row(
              children: [
                Icon(Icons.error_outline, color: colors.onErrorContainer),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Text(
                    error,
                    style: TextStyle(color: colors.onErrorContainer),
                  ),
                ),
              ],
            ),
          ),
        ),
      ];
    }
    final result = _result;
    if (!_hasSearched || result == null) return const [];

    final allNovel = result.trains.where((entry) => entry.isNovel).toList()
      ..sort(_compareEntries);
    final allExperienced =
        result.trains.where((entry) => !entry.isNovel).toList()
          ..sort(_compareEntries);
    final filtering = _noveltyFilters.isNotEmpty;
    final novel = filtering
        ? allNovel
              .where((entry) => entry.matchesNoveltyTypes(_noveltyFilters))
              .toList()
        : allNovel;
    final experienced = filtering
        ? const <DiscoverTrainEntry>[]
        : allExperienced;

    final items = <Widget>[];
    if (result.mode == DiscoverQueryMode.station) {
      items.add(
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.lg),
          child: _StationLineExplorationCard(
            stationName: _resultStationName(result),
            directions: result.stationLineDirections,
            exploredKeys: result.exploredLineDirections,
            lineDirectionTrips: result.lineDirectionTrips,
          ),
        ),
      );
    }
    items.add(
      Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.md),
        child: _buildResultHeader(
          context,
          result,
          allNovel.length,
          allExperienced.length,
        ),
      ),
    );
    if (result.trains.isNotEmpty) {
      items.add(
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.lg),
          child: _buildNoveltyFilterRow(
            context,
            result.mode,
            allNovel,
            result.trains.length,
          ),
        ),
      );
    }
    if (result.trains.isEmpty && !result.hasMore) {
      items.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
          child: Column(
            children: [
              Icon(
                Icons.search_off_outlined,
                size: 36,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                result.mode == DiscoverQueryMode.station
                    ? '所选日期没有经过该站的车次'
                    : '未找到符合条件的车次',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    } else if (result.trains.isEmpty && result.hasMore) {
      items.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
          child: Text(
            '当前已加载的车次均未在所选日期运行，可继续加载更多车次',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    } else if (filtering && novel.isEmpty) {
      items.add(
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.md),
          child: _buildFilterEmptyState(context),
        ),
      );
    } else {
      for (final entry in novel) {
        items.add(
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.md),
            child: _DiscoverTrainCard(
              key: ValueKey(
                'discover-train-${result.mode.name}-${entry.trainNumber}-'
                '${entry.fromStation}-${entry.toStation}-${entry.departTime}',
              ),
              entry: entry,
              mode: result.mode,
              date: _date,
            ),
          ),
        );
      }
      if (experienced.isNotEmpty) {
        items.add(
          Padding(
            padding: EdgeInsets.only(
              top: novel.isEmpty ? 0 : AppSpacing.xs,
              bottom: AppSpacing.md,
            ),
            child: _buildExperiencedHeader(
              context,
              experienced.length,
              result.mode,
            ),
          ),
        );
        if (_showExperienced) {
          for (final entry in experienced) {
            items.add(
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.md),
                child: _DiscoverTrainCard(
                  key: ValueKey(
                    'discover-train-${result.mode.name}-${entry.trainNumber}-'
                    '${entry.fromStation}-${entry.toStation}-${entry.departTime}',
                  ),
                  entry: entry,
                  mode: result.mode,
                  date: _date,
                ),
              ),
            );
          }
        }
      }
    }
    if (result.hasMore) {
      items.add(
        Padding(
          padding: const EdgeInsets.only(
            top: AppSpacing.sm,
            bottom: AppSpacing.md,
          ),
          child: _buildLoadMoreButton(context, result),
        ),
      );
    }
    return items;
  }

  Widget _buildNoveltyFilterRow(
    BuildContext context,
    DiscoverQueryMode mode,
    List<DiscoverTrainEntry> allNovel,
    int totalTrainCount,
  ) {
    final types = DiscoverNoveltyType.values
        .where(
          (type) =>
              mode == DiscoverQueryMode.stationToStation ||
              type != DiscoverNoveltyType.route,
        )
        .toList(growable: false);
    final options = <(DiscoverNoveltyType?, String, int)>[
      (null, '全部', totalTrainCount),
      for (final type in types)
        (
          type,
          _noveltyTypeLabel(type),
          allNovel.where((entry) => entry.noveltyTypes.contains(type)).length,
        ),
    ];
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        key: const ValueKey('discover-filter-row'),
        alignment: WrapAlignment.start,
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (type, label, count) in options)
            if (type == null)
              ChoiceChip(
                key: const ValueKey('discover-filter-all'),
                label: Text('$label $count'),
                selected: _noveltyFilters.isEmpty,
                onSelected: (_) => setState(() => _noveltyFilters = {}),
              )
            else
              FilterChip(
                key: ValueKey('discover-filter-${type.name}'),
                label: Text('$label $count'),
                selected: _noveltyFilters.contains(type),
                onSelected: (selected) => setState(() {
                  final next = {..._noveltyFilters};
                  if (selected) {
                    next.add(type);
                  } else {
                    next.remove(type);
                  }
                  _noveltyFilters = next;
                }),
              ),
        ],
      ),
    );
  }

  Widget _buildFilterEmptyState(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
      child: Column(
        children: [
          Icon(
            Icons.filter_alt_off_outlined,
            size: 36,
            color: colors.onSurfaceVariant,
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '没有符合所选新颖类型的车次',
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: AppSpacing.sm),
          TextButton(
            onPressed: () => setState(() => _noveltyFilters = {}),
            child: const Text('清除筛选'),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadMoreButton(
    BuildContext context,
    DiscoverSearchResult result,
  ) {
    final loading = _loadingMore;
    final progressText = _loadMoreProgressTotal > 0
        ? '加载中 $_loadMoreProgressDone / $_loadMoreProgressTotal'
        : '加载中';
    return Center(
      child: FilledButton.tonalIcon(
        key: const ValueKey('discover-load-more-button'),
        onPressed: loading ? null : _loadMoreStation,
        icon: loading
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.expand_more),
        label: Text(
          loading ? progressText : '继续加载（还有 ${result.remainingTrainCount} 趟）',
        ),
      ),
    );
  }

  String _resultStationName(DiscoverSearchResult result) {
    final name = result.station?.name ?? '';
    return name.isNotEmpty ? name : _station;
  }

  Widget _buildResultHeader(
    BuildContext context,
    DiscoverSearchResult result,
    int novelCount,
    int experiencedCount,
  ) {
    final String summary;
    if (result.mode == DiscoverQueryMode.stationToStation) {
      summary =
          '$_fromStation → $_toStation · ${_formatDate(_date)} · '
          '共 ${result.trains.length} 趟，新颖 $novelCount 趟';
    } else {
      final prefix = result.hasMore ? '已加载' : '共';
      summary =
          '$_station站 · ${_formatDate(_date)} · '
          '$prefix ${result.trains.length} 趟，新颖 $novelCount 趟';
    }
    return SizedBox(
      width: double.infinity,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            summary,
            textAlign: TextAlign.start,
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.sm),
          SegmentedButton<_DiscoverSortMode>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: _DiscoverSortMode.departure,
                icon: Icon(Icons.schedule_outlined, size: 18),
                label: Text('出发时间'),
              ),
              ButtonSegment(
                value: _DiscoverSortMode.novelty,
                icon: Icon(Icons.auto_awesome_outlined, size: 18),
                label: Text('新颖度'),
              ),
            ],
            selected: {_sortMode},
            onSelectionChanged: (selection) {
              setState(() => _sortMode = selection.single);
            },
          ),
          if (experiencedCount > 0 && novelCount == 0 && !result.hasMore) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              '全部车次均已体验，可在下方展开查看',
              textAlign: TextAlign.start,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildExperiencedHeader(
    BuildContext context,
    int count,
    DiscoverQueryMode mode,
  ) {
    final colors = Theme.of(context).colorScheme;
    return AppCard.filled(
      padding: EdgeInsets.zero,
      child: ListTile(
        leading: Icon(
          _showExperienced ? Icons.expand_less : Icons.expand_more,
          color: colors.onSurfaceVariant,
        ),
        title: Text(
          '已体验车次 · $count',
          style: Theme.of(context).textTheme.titleMedium
              ?.copyWith(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          mode == DiscoverQueryMode.station
              ? '这些车次的车次、车型与承运单位都已体验过'
              : '这些车次的车次、车型、承运单位与运行路径都已体验过',
        ),
        onTap: () => setState(() => _showExperienced = !_showExperienced),
      ),
    );
  }
}

String _noveltyTypeLabel(DiscoverNoveltyType type) => switch (type) {
  DiscoverNoveltyType.train => '车次',
  DiscoverNoveltyType.model => '车型',
  DiscoverNoveltyType.company => '承运单位',
  DiscoverNoveltyType.route => '运行路径',
};

class _StationFieldTile extends StatelessWidget {
  const _StationFieldTile({
    super.key,
    required this.label,
    required this.icon,
    required this.value,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final String value;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final hasValue = value.isNotEmpty;
    return Material(
      color: colors.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(AppRadius.small),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.small),
        onTap: enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          child: Row(
            children: [
              Icon(icon, size: 20, color: colors.onSurfaceVariant),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      style: Theme.of(context).textTheme.labelSmall
                          ?.copyWith(color: colors.onSurfaceVariant),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hasValue ? value : '请选择',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        color: hasValue
                            ? colors.onSurface
                            : colors.onSurfaceVariant,
                        fontWeight: hasValue ? FontWeight.w600 : null,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.expand_more, size: 20, color: colors.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}

class _DiscoverStationPickerSheet extends StatefulWidget {
  const _DiscoverStationPickerSheet({
    required this.title,
    required this.stations,
    required this.selectedValue,
  });

  final String title;
  final List<String> stations;
  final String selectedValue;

  @override
  State<_DiscoverStationPickerSheet> createState() =>
      _DiscoverStationPickerSheetState();
}

class _DiscoverStationPickerSheetState
    extends State<_DiscoverStationPickerSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final filtered = _query.trim().isEmpty
        ? widget.stations
        : widget.stations
              .where(
                (station) => TrainService.stationMatchesQuery(station, _query),
              )
              .toList(growable: false);
    return FractionallySizedBox(
      heightFactor: 0.78,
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
            SearchBar(
              autoFocus: true,
              leading: const Icon(Icons.search),
              hintText: '搜索${widget.title}',
              onChanged: (value) => setState(() => _query = value),
            ),
            const SizedBox(height: AppSpacing.md),
            Expanded(
              child: filtered.isEmpty
                  ? const Center(child: Text('没有匹配项'))
                  : ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (context, index) {
                        final station = filtered[index];
                        return ListTile(
                          title: Text(station),
                          trailing: station == widget.selectedValue
                              ? const Icon(Icons.check)
                              : null,
                          onTap: () => Navigator.pop(context, station),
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

class _StationLineExplorationCard extends StatefulWidget {
  const _StationLineExplorationCard({
    required this.stationName,
    required this.directions,
    required this.exploredKeys,
    required this.lineDirectionTrips,
  });

  final String stationName;
  final List<StationLineDirection> directions;
  final Set<String> exploredKeys;
  final Map<String, List<TripRecord>> lineDirectionTrips;

  @override
  State<_StationLineExplorationCard> createState() =>
      _StationLineExplorationCardState();
}

class _StationLineExplorationCardState
    extends State<_StationLineExplorationCard> {
  static const int _collapsedDirectionLimit = 3;

  bool _showAllDirections = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final directions = widget.directions;
    final exploredCount = directions
        .where((direction) => widget.exploredKeys.contains(direction.key))
        .length;
    final total = directions.length;
    final ratio = total == 0 ? 0.0 : exploredCount / total;
    final visibleDirections = _showAllDirections
        ? directions
        : directions.take(_collapsedDirectionLimit).toList(growable: false);
    return AppCard.filled(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: exploredCount > 0
                      ? colors.tertiaryContainer
                      : colors.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(AppRadius.small),
                ),
                child: Icon(
                  Icons.alt_route,
                  color: exploredCount > 0
                      ? colors.onTertiaryContainer
                      : colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  '线路探索',
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(
                child: Text(
                  '已探索 $exploredCount / $total',
                  style: Theme.of(context).textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              Text(
                '${(ratio * 100).round()}%',
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          LinearProgressIndicator(
            value: ratio.clamp(0, 1),
            minHeight: 8,
            borderRadius: BorderRadius.circular(AppRadius.small),
            color: colors.primary,
            backgroundColor: colors.primary.withValues(alpha: 0.14),
            semanticsLabel: '${widget.stationName} 线路探索进度',
          ),
          const SizedBox(height: AppSpacing.md),
          if (directions.isEmpty)
            Text(
              '本地线路数据库中没有该车站的线路记录',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: colors.onSurfaceVariant),
            )
          else ...[
            for (var index = 0; index < visibleDirections.length; index++) ...[
              if (index > 0) const SizedBox(height: AppSpacing.sm),
              _LineDirectionCard(
                key: ValueKey(
                  'discover-line-direction-${visibleDirections[index].key}',
                ),
                direction: visibleDirections[index],
                explored: widget.exploredKeys.contains(
                  visibleDirections[index].key,
                ),
                trips:
                    widget.lineDirectionTrips[visibleDirections[index].key] ??
                    const [],
              ),
            ],
            if (directions.length > _collapsedDirectionLimit) ...[
              const SizedBox(height: AppSpacing.xs),
              Align(
                alignment: Alignment.center,
                child: TextButton.icon(
                  key: const ValueKey('discover-line-expand-button'),
                  onPressed: () =>
                      setState(() => _showAllDirections = !_showAllDirections),
                  icon: Icon(
                    _showAllDirections ? Icons.expand_less : Icons.expand_more,
                    size: 20,
                  ),
                  label: Text(
                    _showAllDirections
                        ? '收起'
                        : '展开其余 ${directions.length - _collapsedDirectionLimit} 项',
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _LineDirectionCard extends StatelessWidget {
  const _LineDirectionCard({
    super.key,
    required this.direction,
    required this.explored,
    required this.trips,
  });

  final StationLineDirection direction;
  final bool explored;
  final List<TripRecord> trips;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final canOpen = explored && trips.isNotEmpty;
    final firstTrip = trips.isEmpty ? null : trips.first;
    final subtitle = !explored
        ? '尚未探索'
        : firstTrip == null
        ? '已完成'
        : _unlockTripSummary(firstTrip);
    return AppCard.outlined(
      color: explored
          ? colors.primaryContainer.withValues(alpha: 0.42)
          : colors.surface,
      borderColor: explored
          ? colors.primary.withValues(alpha: 0.34)
          : colors.outlineVariant,
      padding: EdgeInsets.zero,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xs,
        ),
        leading: Icon(
          explored ? Icons.check_circle : Icons.radio_button_unchecked,
          color: explored ? colors.primary : colors.onSurfaceVariant,
        ),
        title: Text(
          direction.label,
          style: Theme.of(context).textTheme.titleSmall
              ?.copyWith(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: canOpen
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${trips.length} 次',
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: colors.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right, color: colors.onSurfaceVariant),
                ],
              )
            : null,
        onTap: canOpen
            ? () => _openUnlockedTripsPage(context, direction, trips)
            : null,
      ),
    );
  }
}

void _openUnlockedTripsPage(
  BuildContext context,
  StationLineDirection direction,
  List<TripRecord> trips,
) {
  Navigator.of(context).push<void>(
    m3PageRoute(
      builder: (_) => AllTripsPage(
        title: direction.label,
        trips: trips.map(DashboardTripEntry.fromTrip).toList(growable: false),
        showTripKindFilter: false,
      ),
    ),
  );
}

String _unlockTripSummary(TripRecord trip) =>
    '${_formatDate(trip.departureTime)} · ${_trainLabel(trip.trainNumber)}'
    ' · ${trip.fromStation} → ${trip.toStation}';

String _trainLabel(String value) {
  final trainNumber = value.trim();
  return trainNumber.isEmpty ? '未填写车次' : trainNumber;
}

class _DiscoverTrainCard extends StatelessWidget {
  const _DiscoverTrainCard({
    super.key,
    required this.entry,
    required this.mode,
    required this.date,
  });

  final DiscoverTrainEntry entry;
  final DiscoverQueryMode mode;
  final DateTime date;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final novel = entry.isNovel;
    return AppCard.outlined(
      color: colors.surface,
      borderColor: novel
          ? colors.primary.withValues(alpha: 0.34)
          : colors.outlineVariant,
      padding: const EdgeInsets.all(AppSpacing.lg),
      onTap: () => openRailGoTrain(context, entry.trainNumber, date: date),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(context),
          const SizedBox(height: AppSpacing.md),
          _buildTimes(context),
          if (entry.stationName case final stationName?) ...[
            const SizedBox(height: AppSpacing.sm),
            _buildStationStrip(context, stationName),
          ],
          const SizedBox(height: AppSpacing.md),
          Divider(
            height: 1,
            color: colors.outlineVariant.withValues(alpha: 0.55),
          ),
          const SizedBox(height: AppSpacing.md),
          _buildInfoSection(context),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final number = entry.trainNumber.trim().isEmpty
        ? '--'
        : entry.trainNumber.trim();
    final highlightFirst =
        entry.trainNovel && _isAsciiLetter(number.codeUnitAt(0));
    final numberStyle = theme.textTheme.titleLarge?.copyWith(
      color: colors.onSurface,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.3,
    );
    return Row(
      children: [
        Expanded(
          child: Row(
            children: [
              Flexible(
                child: Text.rich(
                  TextSpan(
                    style: numberStyle,
                    children: [
                      TextSpan(
                        text: number.substring(0, 1),
                        style: highlightFirst
                            ? TextStyle(
                                color: colors.primary,
                                fontWeight: FontWeight.w900,
                              )
                            : null,
                      ),
                      if (number.length > 1)
                        TextSpan(text: number.substring(1)),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (entry.trainType.isNotEmpty) ...[
                const SizedBox(width: AppSpacing.sm),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: colors.secondaryContainer.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  child: Text(
                    entry.trainType,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSecondaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (entry.noveltyScore > 0) ...[
          const SizedBox(width: AppSpacing.sm),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: 3,
            ),
            decoration: BoxDecoration(
              color: colors.primaryContainer,
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.auto_awesome,
                  size: 12,
                  color: colors.onPrimaryContainer,
                ),
                const SizedBox(width: 3),
                Text(
                  '新颖 ${entry.noveltyScore}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onPrimaryContainer,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildTimes(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final duration = entry.durationText.isEmpty ? '--' : entry.durationText;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: _buildTimeColumn(
            context,
            clock: _clockWithDay(entry.departTime, 0),
            station: entry.fromStation,
            alignEnd: false,
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.schedule_outlined,
                    size: 12,
                    color: colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    duration,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              Icon(
                Icons.arrow_forward,
                size: 18,
                color: colors.onSurfaceVariant,
              ),
            ],
          ),
        ),
        Expanded(
          child: _buildTimeColumn(
            context,
            clock: _clockWithDay(entry.arriveTime, entry.dayDiff),
            station: entry.toStation,
            alignEnd: true,
          ),
        ),
      ],
    );
  }

  Widget _buildTimeColumn(
    BuildContext context, {
    required String clock,
    required String station,
    required bool alignEnd,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final alignment = alignEnd
        ? CrossAxisAlignment.end
        : CrossAxisAlignment.start;
    final textAlign = alignEnd ? TextAlign.end : TextAlign.start;
    return Column(
      crossAxisAlignment: alignment,
      children: [
        Text(
          clock,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: textAlign,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
            height: 1.1,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          station,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: textAlign,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _buildStationStrip(BuildContext context, String stationName) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(AppRadius.small),
      ),
      child: Wrap(
        spacing: AppSpacing.md,
        runSpacing: AppSpacing.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.place_outlined,
                size: 15,
                color: colors.onSurfaceVariant,
              ),
              const SizedBox(width: 4),
              Text(
                '$stationName 站',
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          Text(
            '到达 ${entry.stationArrive ?? '--'}',
            style: theme.textTheme.bodySmall,
          ),
          Text(
            '出发 ${entry.stationDepart ?? '--'}',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  Widget _buildInfoSection(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _DiscoverFieldValue(
                icon: Icons.train_outlined,
                label: '车型',
                value: entry.car.isEmpty ? '--' : entry.car,
                highlighted: entry.modelNovel,
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: _DiscoverFieldValue(
                icon: Icons.business_outlined,
                label: '承运单位',
                value: entry.runner.isEmpty ? '--' : entry.runner,
                highlighted: entry.companyNovel,
              ),
            ),
          ],
        ),
        if (mode == DiscoverQueryMode.stationToStation) ...[
          const SizedBox(height: AppSpacing.sm),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _DiscoverFieldIcon(
                icon: Icons.route_outlined,
                label: '运行路径',
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(child: _buildRoutePath(context)),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildRoutePath(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final segments = entry.pathSegments;
    if (segments.isEmpty) {
      return Text(
        '未匹配到线路',
        style: Theme.of(context).textTheme.bodyMedium
            ?.copyWith(color: colors.onSurfaceVariant),
      );
    }
    final highlighted = entry.routeNovel;
    final foreground = highlighted
        ? colors.onPrimaryContainer
        : colors.onSurface;
    final path = Wrap(
      spacing: AppSpacing.xs,
      runSpacing: AppSpacing.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (var index = 0; index < segments.length; index++) ...[
          if (index > 0) Text('→', style: TextStyle(color: foreground)),
          _RoutePathSegmentText(
            segment: segments[index],
            starred: entry.novelRouteNames.contains(
              segments[index].routeName.trim(),
            ),
            color: foreground,
            emphasized: highlighted,
          ),
        ],
      ],
    );
    if (!highlighted) return path;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 5,
      ),
      decoration: BoxDecoration(
        color: colors.primaryContainer.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(AppRadius.small),
      ),
      child: path,
    );
  }
}

bool _isAsciiLetter(int codeUnit) =>
    (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
    (codeUnit >= 0x61 && codeUnit <= 0x7A);

class _RoutePathSegmentText extends StatelessWidget {
  const _RoutePathSegmentText({
    required this.segment,
    required this.starred,
    required this.color,
    required this.emphasized,
  });

  final ViaRouteSegment segment;
  final bool starred;
  final Color color;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    return Text(
      '${segment.routeName}${starred ? '*' : ''}',
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: color,
        fontWeight: emphasized ? FontWeight.w700 : FontWeight.w500,
      ),
    );
  }
}

class _DiscoverFieldValue extends StatelessWidget {
  const _DiscoverFieldValue({
    required this.icon,
    required this.label,
    required this.value,
    required this.highlighted,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final style = theme.textTheme.bodyMedium?.copyWith(
      color: highlighted ? colors.onPrimaryContainer : colors.onSurface,
      fontWeight: highlighted ? FontWeight.w700 : FontWeight.w500,
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _DiscoverFieldIcon(icon: icon, label: label),
        const SizedBox(width: AppSpacing.xs),
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: highlighted
                ? Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xs,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: colors.primaryContainer,
                      borderRadius: BorderRadius.circular(AppRadius.extraSmall),
                    ),
                    child: Text(value, style: style),
                  )
                : Padding(
                    padding: const EdgeInsets.symmetric(vertical: 1),
                    child: Text(value, style: style),
                  ),
          ),
        ),
      ],
    );
  }
}

class _DiscoverFieldIcon extends StatelessWidget {
  const _DiscoverFieldIcon({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Tooltip(
        message: label,
        child: Semantics(
          label: label,
          child: Icon(
            icon,
            size: 17,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

String _formatDate(DateTime date) {
  final year = date.year.toString().padLeft(4, '0');
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '$year-$month-$day';
}

String _clockWithDay(String clock, int dayDiff) {
  if (clock.isEmpty) return '--:--';
  if (dayDiff <= 0) return clock;
  return '第${dayDiff + 1}日 $clock';
}
