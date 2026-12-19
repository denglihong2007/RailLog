import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/models/train_schedule_stop.dart';
import 'package:raillog/src/models/train_search_result.dart';
import 'package:raillog/src/models/timetable_source.dart';
import 'package:raillog/src/widgets/app_card.dart';
import 'package:raillog/src/widgets/app_feedback.dart';
import 'package:raillog/src/widgets/app_picker.dart';
import 'package:raillog/src/widgets/motion/m3_motion.dart';

class QuickAddCard extends StatelessWidget {
  const QuickAddCard({
    super.key,
    required this.travelDate,
    required this.timetableSource,
    required this.historicalVersion,
    required this.trainNumberController,
    required this.onPickDate,
    required this.stationQueryMode,
    required this.onLookupModeChanged,
    required this.stationNames,
    required this.fromStation,
    required this.toStation,
    required this.onFromStationChanged,
    required this.onToStationChanged,
    required this.isSearchingBetween,
    required this.hasSearchedBetween,
    required this.stationSearchResults,
    required this.onSearchBetween,
    required this.isSearching,
    required this.searchResults,
    required this.onSearchChanged,
    required this.onSelectTrain,
    required this.selectedTrain,
    required this.isLoadingSchedule,
    required this.scheduleStops,
    required this.departureStopIndex,
    required this.arrivalStopIndex,
    required this.onSelectScheduleStop,
    required this.onContinue,
  });

  final DateTime travelDate;
  final TimetableSource timetableSource;

  /// 行程日期推导出的历史库版本（`yyyy.MM.dd`），没有可用版本时为 null。
  final String? historicalVersion;

  final TextEditingController trainNumberController;
  final VoidCallback onPickDate;
  final bool stationQueryMode;
  final ValueChanged<bool> onLookupModeChanged;
  final List<String> stationNames;
  final String fromStation;
  final String toStation;
  final ValueChanged<String> onFromStationChanged;
  final ValueChanged<String> onToStationChanged;
  final bool isSearchingBetween;
  final bool hasSearchedBetween;
  final List<TrainSearchResult> stationSearchResults;
  final VoidCallback onSearchBetween;
  final bool isSearching;
  final List<TrainSearchResult> searchResults;
  final ValueChanged<String> onSearchChanged;
  final ValueChanged<TrainSearchResult> onSelectTrain;
  final TrainSearchResult? selectedTrain;
  final bool isLoadingSchedule;
  final List<TrainScheduleStop> scheduleStops;
  final int? departureStopIndex;
  final int? arrivalStopIndex;
  final ValueChanged<int> onSelectScheduleStop;
  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AppCard.filled(
      title: '快捷添加',
      icon: Icons.bolt_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('出行日期', style: Theme.of(context).textTheme.titleMedium),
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
              travelDate.toIso8601String().substring(0, 10),
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            // 数据库由出行日期和查询方式自动推导，这里只做提示，不能反选。
            subtitle: Text(
              timetableSource.isOnline
                  ? '数据库 · 在线'
                  : '数据库 · ${historicalVersion ?? '无可用版本'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: onPickDate,
          ),
          const SizedBox(height: AppSpacing.xxl),
          Text('车次信息', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpacing.sm),
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: false,
                icon: Icon(Icons.search_outlined),
                label: Text('车次查询'),
              ),
              ButtonSegment(
                value: true,
                icon: Icon(Icons.swap_horiz_outlined),
                label: Text('站站查询'),
              ),
            ],
            selected: {stationQueryMode},
            onSelectionChanged: (selection) =>
                onLookupModeChanged(selection.single),
          ),
          const SizedBox(height: AppSpacing.lg),
          if (stationQueryMode)
            _buildStationLookup(context)
          else ...[
            TextField(
              controller: trainNumberController,
              textCapitalization: TextCapitalization.characters,
              onChanged: onSearchChanged,
              decoration: const InputDecoration(
                labelText: '车次',
                hintText: '例如 G1234',
                prefixIcon: Icon(Icons.train_outlined),
              ),
            ),
            M3AnimatedSizeSwitcher(
              child: M3FadeThroughSwitcher(
                alignment: Alignment.topCenter,
                child: _buildSearchState(context),
              ),
            ),
          ],
          M3AnimatedSizeSwitcher(
            child: M3FadeThroughSwitcher(
              alignment: Alignment.topCenter,
              child: _buildTrainSelection(context, colors),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStationLookup(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: AppPickerField<String>(
                label: '始发站',
                icon: Icons.trip_origin_outlined,
                value: fromStation.isEmpty ? null : fromStation,
                enabled: stationNames.isNotEmpty,
                onTap: () => _showStationPicker(
                  context,
                  '选择始发站',
                  fromStation,
                  onFromStationChanged,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: AppPickerField<String>(
                label: '终到站',
                icon: Icons.location_on_outlined,
                value: toStation.isEmpty ? null : toStation,
                enabled: stationNames.isNotEmpty,
                onTap: () => _showStationPicker(
                  context,
                  '选择终到站',
                  toStation,
                  onToStationChanged,
                ),
              ),
            ),
          ],
        ),
        if (isSearchingBetween)
          const Padding(
            padding: EdgeInsets.only(top: AppSpacing.md),
            child: AppLoadingBar(),
          ),
        if (stationSearchResults.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          Text('选择车次', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: AppSpacing.xs),
          _TrainSearchResults(
            results: stationSearchResults,
            onSelectTrain: onSelectTrain,
          ),
        ],
      ],
    );
  }

  Future<void> _showStationPicker(
    BuildContext context,
    String title,
    String selectedValue,
    ValueChanged<String> onSelected,
  ) async {
    final result = await showAppPickerSheet<String>(
      context,
      title: title,
      options: [
        for (final station in stationNames)
          AppPickerOption(value: station, label: station),
      ],
      selectedValue: selectedValue,
      stationPinyin: true,
    );
    if (result != null) onSelected(result);
  }

  Widget _buildSearchState(BuildContext context) {
    if (isSearching) {
      return const Padding(
        key: ValueKey('search-loading'),
        padding: EdgeInsets.only(top: AppSpacing.md),
        child: Center(child: AppInlineSpinner()),
      );
    }
    if (searchResults.isEmpty) {
      return const SizedBox.shrink(key: ValueKey('search-empty'));
    }
    return Padding(
      key: ValueKey('search-results-${searchResults.length}'),
      padding: const EdgeInsets.only(top: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('选择车次', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: AppSpacing.xs),
          _TrainSearchResults(
            results: searchResults,
            onSelectTrain: onSelectTrain,
          ),
        ],
      ),
    );
  }

  Widget _buildTrainSelection(BuildContext context, ColorScheme colors) {
    final train = selectedTrain;
    if (train == null) {
      return const SizedBox.shrink(key: ValueKey('train-unselected'));
    }
    return Padding(
      key: ValueKey('train-${train.trainNo}'),
      padding: const EdgeInsets.only(top: AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (stationQueryMode)
            _buildStationTrainSelection(context, colors, train)
          else ...[
            Text('选择乘车区间', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '先点始发站，再点终到站',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: colors.onSurfaceVariant),
            ),
            const SizedBox(height: AppSpacing.sm),
            M3AnimatedSizeSwitcher(
              child: M3FadeThroughSwitcher(
                alignment: Alignment.topCenter,
                child: _buildScheduleState(),
              ),
            ),
            M3AnimatedSizeSwitcher(
              alignment: Alignment.centerRight,
              child: M3FadeThroughSwitcher(
                alignment: Alignment.centerRight,
                child: departureStopIndex != null && arrivalStopIndex != null
                    ? Padding(
                        key: const ValueKey('continue-visible'),
                        padding: const EdgeInsets.only(top: AppSpacing.md),
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: _buildContinueButton(),
                        ),
                      )
                    : const SizedBox.shrink(key: ValueKey('continue-hidden')),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStationTrainSelection(
    BuildContext context,
    ColorScheme colors,
    TrainSearchResult train,
  ) {
    final canContinue = departureStopIndex != null && arrivalStopIndex != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('已选择车次', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '${train.departureStation} → ${train.arrivalStation}',
          style: Theme.of(context).textTheme.bodyLarge
              ?.copyWith(color: colors.onSurfaceVariant),
        ),
        if (isLoadingSchedule) ...[
          const SizedBox(height: AppSpacing.md),
          const Center(child: AppInlineSpinner()),
        ] else if (scheduleStops.isEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          const Text('暂未获取到该车次的时刻表'),
        ],
        if (canContinue) ...[
          const SizedBox(height: AppSpacing.md),
          Align(
            alignment: Alignment.centerRight,
            child: _buildContinueButton(),
          ),
        ],
      ],
    );
  }

  Widget _buildContinueButton() => FilledButton.icon(
    onPressed: onContinue,
    icon: const Icon(Icons.arrow_forward),
    label: const Text('下一步'),
  );

  Widget _buildScheduleState() {
    if (isLoadingSchedule) {
      return const Center(
        key: ValueKey('schedule-loading'),
        child: AppInlineSpinner(),
      );
    }
    if (scheduleStops.isEmpty) {
      return const AppCard.outlined(
        key: ValueKey('schedule-empty'),
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Text('暂未获取到该车次的时刻表'),
        ),
      );
    }
    return _ScheduleSnakeSelector(
      key: ValueKey('schedule-${scheduleStops.length}'),
      stops: scheduleStops,
      departureStopIndex: departureStopIndex,
      arrivalStopIndex: arrivalStopIndex,
      onSelectStop: onSelectScheduleStop,
    );
  }
}

class _TrainSearchResults extends StatefulWidget {
  const _TrainSearchResults({
    required this.results,
    required this.onSelectTrain,
  });

  final List<TrainSearchResult> results;
  final ValueChanged<TrainSearchResult> onSelectTrain;

  @override
  State<_TrainSearchResults> createState() => _TrainSearchResultsState();
}

class _TrainSearchResultsState extends State<_TrainSearchResults> {
  final _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppCard.outlined(
      padding: EdgeInsets.zero,
      child: SizedBox(
        height: widget.results.length < 4 ? widget.results.length * 72.0 : 288,
        child: Scrollbar(
          controller: _scrollController,
          thumbVisibility: true,
          child: ListView.separated(
            padding: EdgeInsets.zero,
            controller: _scrollController,
            primary: false,
            itemCount: widget.results.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final result = widget.results[index];
              final hasTimes = result.hasScheduleTimes;
              return ListTile(
                leading: const Icon(Icons.train_outlined),
                title: hasTimes
                    ? Row(
                        children: [
                          Text(result.trainNumber),
                          const SizedBox(width: 12),
                          // 站站查询的到发时刻靠右显示（`06:20 → 10:54`）；
                          // 车次检索没有时刻，只显示车次号。
                          Expanded(
                            child: Text(
                              result.scheduleSummary,
                              textAlign: TextAlign.end,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      )
                    : Text(result.trainNumber),
                // 站站查询显示车次自身的始发 → 终到（过路车与查询区间不同）；
                // 车次检索没有这两项，沿用原来的车站摘要。
                subtitle: Text(
                  hasTimes ? result.routeSummary : result.summary,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => widget.onSelectTrain(result),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _ScheduleSnakeSelector extends StatelessWidget {
  const _ScheduleSnakeSelector({
    super.key,
    required this.stops,
    required this.departureStopIndex,
    required this.arrivalStopIndex,
    required this.onSelectStop,
  });

  final List<TrainScheduleStop> stops;
  final int? departureStopIndex;
  final int? arrivalStopIndex;
  final ValueChanged<int> onSelectStop;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const preferredTileWidth = 132.0;
        final calculatedColumns = (constraints.maxWidth / preferredTileWidth)
            .floor();
        final columns = calculatedColumns.clamp(1, stops.length).toInt();
        final tileWidth = constraints.maxWidth / columns;
        final rows = <Widget>[];

        for (var start = 0; start < stops.length; start += columns) {
          final end = start + columns < stops.length
              ? start + columns
              : stops.length;
          final indexes = List<int>.generate(
            end - start,
            (offset) => start + offset,
          );
          final isOddRow = rows.length.isEven;
          final rowIndexes = isOddRow ? indexes : indexes.reversed;

          rows.add(
            Row(
              mainAxisAlignment: isOddRow
                  ? MainAxisAlignment.start
                  : MainAxisAlignment.end,
              children: [
                for (final index in rowIndexes)
                  SizedBox(
                    width: tileWidth,
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: _ScheduleStopTile(
                        stop: stops[index],
                        index: index,
                        isFirstStop: index == 0,
                        isLastStop: index == stops.length - 1,
                        isDeparture: index == departureStopIndex,
                        isArrival: index == arrivalStopIndex,
                        isBetween:
                            departureStopIndex != null &&
                            arrivalStopIndex != null &&
                            index > departureStopIndex! &&
                            index < arrivalStopIndex!,
                        onTap: () => onSelectStop(index),
                      ),
                    ),
                  ),
              ],
            ),
          );
        }

        return Column(children: rows);
      },
    );
  }
}

class _ScheduleStopTile extends StatelessWidget {
  const _ScheduleStopTile({
    required this.stop,
    required this.index,
    required this.isFirstStop,
    required this.isLastStop,
    required this.isDeparture,
    required this.isArrival,
    required this.isBetween,
    required this.onTap,
  });

  final TrainScheduleStop stop;
  final int index;
  final bool isFirstStop;
  final bool isLastStop;
  final bool isDeparture;
  final bool isArrival;
  final bool isBetween;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final selected = isDeparture || isArrival;
    final backgroundColor = selected
        ? colors.primaryContainer
        : isBetween
        ? colors.secondaryContainer
        : colors.surfaceContainerHighest;
    final foregroundColor = selected
        ? colors.onPrimaryContainer
        : isBetween
        ? colors.onSecondaryContainer
        : colors.onSurfaceVariant;

    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: backgroundColor),
      duration: m3MotionDurationShort,
      curve: Easing.standardDecelerate,
      builder: (context, animatedColor, child) {
        return InkWell(
          borderRadius: BorderRadius.circular(AppRadius.small),
          onTap: onTap,
          child: Ink(
            height: 86,
            decoration: BoxDecoration(
              color: animatedColor ?? backgroundColor,
              borderRadius: BorderRadius.circular(AppRadius.small),
              border: Border.all(
                color: selected ? colors.primary : colors.outlineVariant,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          stop.stationName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall
                              ?.copyWith(
                                color: foregroundColor,
                                fontWeight: FontWeight.w700,
                              ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '${index + 1}',
                        style: TextStyle(color: foregroundColor),
                      ),
                    ],
                  ),
                  const Spacer(),
                  if (!isFirstStop)
                    Text(
                      '到 ${stop.arriveTime}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: foregroundColor),
                    ),
                  if (!isLastStop)
                    Text(
                      '发 ${stop.startTime}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: foregroundColor),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
