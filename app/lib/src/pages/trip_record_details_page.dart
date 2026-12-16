import 'dart:io';

import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/models/public_user_dashboard.dart';
import 'package:raillog/src/models/route_station.dart';
import 'package:raillog/src/models/train_model_parser.dart';
import 'package:raillog/src/models/timetable_version.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/models/trip_schedule_times.dart';
import 'package:raillog/src/models/via_route_reversal.dart';
import 'package:raillog/src/pages/manual_trip_page.dart';
import 'package:raillog/src/pages/entity_detail_page.dart';
import 'package:raillog/src/pages/settings/ticket_generator_settings_page.dart';
import 'package:raillog/src/services/db_helper.dart';
import 'package:raillog/src/services/engagement_prompt_service.dart';
import 'package:raillog/src/services/entity_review_service.dart';
import 'package:raillog/src/services/entity_review_navigation.dart';
import 'package:raillog/src/services/map_settings.dart';
import 'package:raillog/src/services/public_trip_service.dart';
import 'package:raillog/src/services/route_service.dart';
import 'package:raillog/src/services/session_service.dart';
import 'package:raillog/src/services/ticket_generator_service.dart';
import 'package:raillog/src/services/ticket_generator_settings.dart';
import 'package:raillog/src/services/ticket_display_policy.dart';
import 'package:raillog/src/services/trip_pass_time_store.dart';
import 'package:raillog/src/services/trip_schedule_time_service.dart';
import 'package:raillog/src/widgets/app_card.dart';
import 'package:raillog/src/widgets/header_actions_layout.dart';
import 'package:raillog/src/widgets/engagement_prompt.dart';
import 'package:raillog/src/widgets/entity_review_card.dart';
import 'package:raillog/src/widgets/floating_top_bar.dart';
import 'package:raillog/src/widgets/login_required_view.dart';
import 'package:raillog/src/widgets/map_sheet_layout.dart';
import 'package:raillog/src/widgets/public_owner_info.dart';
import 'package:raillog/src/widgets/motion/m3_motion.dart';
import 'package:raillog/src/widgets/trip_details/timetable_correction_dialog.dart';
import 'package:raillog/src/widgets/trip_details/trip_via_route_map.dart';
import 'package:raillog/src/widgets/trip_details/via_route_style.dart';
import 'package:url_launcher/url_launcher.dart';

const _tripLoginRequiredMessage = '登录后查看';

class TripRecordDetailsPage extends StatefulWidget {
  const TripRecordDetailsPage({super.key, required this.tripId})
    : publicTicketId = null,
      lookupTicketId = null,
      onOwnerTap = null;

  /// 按服务端行程 ID 打开自己的行程。通知里记录的是 `ticketId`，
  /// 本地行主键与它并不相同，不能直接当成 [tripId] 用。
  const TripRecordDetailsPage.forTicket({super.key, required int ticketId})
    : tripId = null,
      publicTicketId = null,
      lookupTicketId = ticketId,
      onOwnerTap = null;

  const TripRecordDetailsPage.public({
    super.key,
    required int ticketId,
    this.onOwnerTap,
  }) : tripId = null,
       publicTicketId = ticketId,
       lookupTicketId = null;

  final int? tripId;
  final int? publicTicketId;
  final int? lookupTicketId;
  final VoidCallback? onOwnerTap;

  bool get isReadOnly => publicTicketId != null;

  @override
  State<TripRecordDetailsPage> createState() => _TripRecordDetailsPageState();
}

class _TripRecordDetailsPageState extends State<TripRecordDetailsPage> {
  late Future<_LoadedTrip?> _tripFuture;
  bool _isDeleting = false;

  @override
  void initState() {
    super.initState();
    _tripFuture = _loadTrip();
  }

  Future<_LoadedTrip?> _loadTrip() async {
    final publicTicketId = widget.publicTicketId;
    if (publicTicketId != null) {
      final details = await PublicTripService.fetch(publicTicketId);
      return _LoadedTrip.public(
        details,
        mapBuild: await _loadMapBuild(details.trip),
      );
    }
    final lookupTicketId = widget.lookupTicketId;
    if (lookupTicketId != null) {
      final trip = await DbHelper.instance.getTripByTicketId(lookupTicketId);
      if (trip == null) return null;
      return _LoadedTrip.local(trip, mapBuild: await _loadMapBuild(trip));
    }
    final trip = await DbHelper.instance.getTripById(widget.tripId!);
    if (trip == null) return null;
    return _LoadedTrip.local(trip, mapBuild: await _loadMapBuild(trip));
  }

  /// 在页面首次渲染前就确定能否画出经由地图；不可用时返回 null。
  Future<TripViaRouteMapBuild?> _loadMapBuild(TripRecord trip) async {
    if (!trip.isRailTrip || trip.viaRouteSegments.isEmpty) return null;
    try {
      final build = await loadTripViaRouteMap(trip);
      return build.data.routes.isEmpty ? null : build;
    } catch (_) {
      return null;
    }
  }

  Future<void> _editTrip(TripRecord trip) async {
    final updated = await Navigator.of(context).push<bool>(
      m3PageRoute(builder: (context) => ManualTripPage(initialTrip: trip)),
    );
    if (updated == true && mounted) {
      setState(() {
        _tripFuture = _loadTrip();
      });
    }
  }

  Future<void> _deleteTrip(TripRecord trip) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除行程？'),
        content: Text(
          '将永久删除 ${trip.ticketLabel} '
          '${trip.trainNumber.trim().isEmpty ? '这趟行程' : trip.trainNumber}，此操作无法撤销。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isDeleting = true);
    try {
      final deleted = await DbHelper.instance.deleteTrip(trip.id);
      if (!mounted) return;
      if (deleted == 0) throw StateError('行程不存在或已被删除');
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() => _isDeleting = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('删除失败：$error')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_LoadedTrip?>(
      future: _tripFuture,
      builder: (context, snapshot) {
        final trip = snapshot.data?.trip;
        final loaded = snapshot.data;
        final mapBuild = snapshot.connectionState == ConnectionState.done
            ? loaded?.mapBuild
            : null;
        if (loaded != null &&
            mapBuild != null &&
            mapBuild.data.routes.isNotEmpty) {
          // 地图布局自己摆放顶栏：桌面端顶栏只占信息区，移动端作浮动组件。
          return Scaffold(body: _buildContent(loaded));
        }
        return Scaffold(
          appBar: AppBar(
            title: const Text('行程详情'),
            actions: [
              if (trip != null && !widget.isReadOnly) ...[
                IconButton(
                  tooltip: '编辑行程',
                  onPressed: _isDeleting ? null : () => _editTrip(trip),
                  icon: const Icon(Icons.edit_outlined),
                ),
                IconButton(
                  tooltip: '删除行程',
                  color: Theme.of(context).colorScheme.error,
                  onPressed: _isDeleting ? null : () => _deleteTrip(trip),
                  icon: _isDeleting
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.delete_outline),
                ),
              ],
            ],
          ),
          body: _buildBody(snapshot),
        );
      },
    );
  }

  Widget _buildContent(_LoadedTrip loaded) {
    final trip = loaded.trip;
    return AnimatedBuilder(
      animation: SessionService.instance,
      builder: (context, _) => _TripDetailsContent(
        trip: trip,
        mapBuild: loaded.mapBuild,
        ownerName: loaded.ownerName,
        ownerAvatarUrl: loaded.ownerAvatarUrl,
        ownerBio: loaded.ownerBio,
        ownerAchievementExperience: loaded.ownerAchievementExperience,
        onOwnerTap: widget.onOwnerTap,
        isOwnerView: !widget.isReadOnly,
        onEdit: widget.isReadOnly ? null : () => _editTrip(trip),
        onDelete: widget.isReadOnly ? null : () => _deleteTrip(trip),
        isDeleting: _isDeleting,
      ),
    );
  }

  Widget _buildBody(AsyncSnapshot<_LoadedTrip?> snapshot) {
    if (snapshot.hasError) {
      return _MessageState(
        icon: Icons.error_outline,
        message: '读取行程失败：${snapshot.error}',
      );
    }
    if (snapshot.connectionState != ConnectionState.done) {
      return const Center(child: CircularProgressIndicator());
    }
    final loaded = snapshot.data;
    if (loaded == null) {
      return const _MessageState(
        icon: Icons.search_off_outlined,
        message: '未找到这条行程记录',
      );
    }
    return _buildContent(loaded);
  }
}

class _LoadedTrip {
  const _LoadedTrip.local(this.trip, {this.mapBuild})
    : ownerName = null,
      ownerAvatarUrl = null,
      ownerBio = null,
      ownerAchievementExperience = 0;

  _LoadedTrip.public(PublicTripDetails details, {this.mapBuild})
    : trip = details.trip,
      ownerName = details.user.displayName,
      ownerAvatarUrl = details.user.avatarUrl,
      ownerBio = details.user.bio,
      ownerAchievementExperience = details.user.achievementExperience;

  final TripRecord trip;
  final TripViaRouteMapBuild? mapBuild;
  final String? ownerName;
  final String? ownerAvatarUrl;
  final String? ownerBio;
  final int ownerAchievementExperience;
}

/// 地图和顶部悬浮栏共用的标题。
const _tripDetailsTitle = '行程详情';

/// 手机端底部面板收起时，顶端拖动条下方到车票的间距。
const _detailsSheetTopPadding = 8.0;
const _detailsSheetBottomGap = 12.0;

class _TripDetailsContent extends StatefulWidget {
  const _TripDetailsContent({
    required this.trip,
    this.mapBuild,
    this.ownerName,
    this.ownerAvatarUrl,
    this.ownerBio,
    this.ownerAchievementExperience = 0,
    this.onOwnerTap,
    required this.isOwnerView,
    this.onEdit,
    this.onDelete,
    this.isDeleting = false,
  });

  final TripRecord trip;
  final TripViaRouteMapBuild? mapBuild;
  final String? ownerName;
  final String? ownerAvatarUrl;
  final String? ownerBio;
  final int ownerAchievementExperience;
  final VoidCallback? onOwnerTap;
  final bool isOwnerView;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final bool isDeleting;

  @override
  State<_TripDetailsContent> createState() => _TripDetailsContentState();
}

class _TripDetailsContentState extends State<_TripDetailsContent> {
  TripScheduleOverlay _overlay = const TripScheduleOverlay();
  int _scheduleRequestId = 0;
  List<TimetableVersionOption> _versions = const [];
  String? _selectedVersion;
  String? _scheduleMessage;

  TripRecord get _trip => widget.trip;

  @override
  void initState() {
    super.initState();
    // 不停靠站显示模式改在设置页里，切回来要立刻按新设置重画。
    MapSettings.instance.addListener(_onSettingsChanged);
    _loadScheduleTimes();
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
  void didUpdateWidget(covariant _TripDetailsContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trip.clientId != widget.trip.clientId ||
        oldWidget.trip.updatedAt != widget.trip.updatedAt) {
      _selectedVersion = null;
      _overlay = const TripScheduleOverlay();
      _loadScheduleTimes();
    }
  }

  /// 读历史时刻表：用户手选了版本就用那一版，否则按设置里的推荐规则选。
  ///
  /// 读不到或时刻对不上时把原因留给界面提示，简图照常画。
  Future<void> _loadScheduleTimes() async {
    final requestId = ++_scheduleRequestId;
    final versions = await TripScheduleTimeService.suggestedVersions(_trip);
    final saved = await TripPassTimeStore.load(_trip);
    final result = await TripScheduleTimeService.loadWithStatus(
      _trip,
      version: _selectedVersion,
    );
    if (!mounted || requestId != _scheduleRequestId) return;
    setState(() {
      _versions = versions;
      _selectedVersion = result.version ?? _selectedVersion;
      _scheduleMessage = result.message;
      final times = result.times;
      // 手动校准过的通过时刻压在历史时刻之上：它要参与动画时间轴。
      _overlay = TripScheduleOverlay(
        times: times?.withPassTimeOverrides(saved.passOverrides),
        customTimes: saved.customTimes,
      );
    });
  }

  /// 换一个数据版本：缓存按版本隔离，先清一遍再读，避免新旧版本时刻混用。
  Future<void> _selectVersion(String version) async {
    if (version == _selectedVersion) return;
    TripScheduleTimeService.clearCache();
    setState(() {
      _selectedVersion = version;
      _scheduleMessage = null;
    });
    await _loadScheduleTimes();
  }

  Future<void> _openTimetableCorrection(
    List<String> stationNames,
    List<StationScheduleTime?> scheduleTimes,
  ) async {
    final corrected = await showTimetableCorrectionDialog(
      context,
      overlay: _overlay,
      stationNames: stationNames,
      scheduleTimes: scheduleTimes,
      baseDate: _trip.departureTime,
    );
    if (!mounted || corrected == null) return;
    setState(() => _overlay = corrected);
    // 自定义通过时刻要参与动画时间轴，按行程存下来，再进详情页还在。
    await TripPassTimeStore.save(_trip, corrected);
  }

  Future<void> _openFullscreenMap(
    TripViaRouteMapBuild mapBuild,
    List<ViaRouteLineStyle> lineStyles,
  ) {
    return Navigator.of(context).push<void>(
      m3PageRoute(
        builder: (_) => TripViaRouteMapPage(
          trip: _trip,
          mapBuild: mapBuild,
          lineStyles: lineStyles,
          overlay: _overlay,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mapBuild = widget.mapBuild;
    final lineStyles = buildViaRouteLineStyles(
      _trip.viaRouteSegments,
      Theme.of(context).colorScheme,
    );
    if (mapBuild == null || mapBuild.data.routes.isEmpty) {
      return _buildSingleColumn(context, lineStyles);
    }
    return SafeArea(
      bottom: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= kMapDetailCompactBreakpoint) {
            return _buildWideLayout(context, constraints, mapBuild, lineStyles);
          }
          return _buildCompactLayout(
            context,
            constraints,
            mapBuild,
            lineStyles,
          );
        },
      ),
    );
  }

  Widget _buildSingleColumn(
    BuildContext context,
    List<ViaRouteLineStyle> lineStyles,
  ) {
    return SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: AppLayout.detailMaxWidth),
          child: ListView(
            padding: AppSpacing.page,
            children: _buildInfoSections(context, lineStyles),
          ),
        ),
      ),
    );
  }

  Widget _buildWideLayout(
    BuildContext context,
    BoxConstraints constraints,
    TripViaRouteMapBuild mapBuild,
    List<ViaRouteLineStyle> lineStyles,
  ) {
    final colors = Theme.of(context).colorScheme;
    final infoWidth = (constraints.maxWidth * 0.42)
        .clamp(340.0, 460.0)
        .toDouble();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: infoWidth,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AppBar(
                primary: false,
                title: const Text(_tripDetailsTitle),
                actions: [
                  if (widget.onEdit != null)
                    IconButton(
                      tooltip: '编辑行程',
                      onPressed: widget.isDeleting ? null : widget.onEdit,
                      icon: const Icon(Icons.edit_outlined),
                    ),
                  if (widget.onDelete != null)
                    IconButton(
                      tooltip: '删除行程',
                      color: colors.error,
                      onPressed: widget.isDeleting ? null : widget.onDelete,
                      icon: widget.isDeleting
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.delete_outline),
                    ),
                  const SizedBox(width: 4),
                ],
              ),
              Expanded(
                child: ListView(
                  padding: AppSpacing.page,
                  children: _buildInfoSections(context, lineStyles),
                ),
              ),
            ],
          ),
        ),
        VerticalDivider(width: 1, thickness: 1, color: colors.outlineVariant),
        Expanded(
          child: TripViaRouteMap(
            trip: _trip,
            mapBuild: mapBuild,
            lineStyles: lineStyles,
            overlay: _overlay,
            onOpenFullscreen: () => _openFullscreenMap(mapBuild, lineStyles),
          ),
        ),
      ],
    );
  }

  Widget _buildCompactLayout(
    BuildContext context,
    BoxConstraints constraints,
    TripViaRouteMapBuild mapBuild,
    List<ViaRouteLineStyle> lineStyles,
  ) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return AnimatedBuilder(
      animation: TicketGeneratorSettings.instance,
      builder: (context, _) {
        final collapsedExtent = _collapsedSheetExtent(
          context,
          constraints.maxWidth,
          bottomInset,
        );
        final minSize = (collapsedExtent / constraints.maxHeight)
            .clamp(0.16, 0.62)
            .toDouble();
        final maxSheetHeight = math.max(
          0.0,
          constraints.maxHeight - kFloatingTopBarClearance,
        );
        final maxSize = (maxSheetHeight / constraints.maxHeight)
            .clamp(minSize, kMapSheetMaxSize)
            .toDouble();
        final midSize = mapSheetMidSize(minSize, maxSize: maxSize);
        // 地图铺满整屏，播放条和控件抬到收起面板上方才不会被挡住。
        final collapsedHeight = (minSize * constraints.maxHeight).round();
        final animated =
            MapSettings.instance.displayMode == MapDisplayMode.animated;
        final sections = _buildInfoSections(
          context,
          lineStyles,
          includeOwner: false,
          afterTicketGap: 16 + bottomInset,
        );
        return MapSheetLayout(
          sheetKey: ValueKey(collapsedExtent.round()),
          minSize: minSize,
          maxSize: maxSize,
          snapSizes: [minSize, midSize, maxSize],
          map: TripViaRouteMap(
            trip: _trip,
            mapBuild: mapBuild,
            lineStyles: lineStyles,
            overlay: _overlay,
            playbackBottomInset: collapsedHeight,
            fitPadding: [72, collapsedHeight + (animated ? 100 : 24), 48, 48],
          ),
          overlays: [
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: _TripDetailsFloatingBar(
                title: _tripDetailsTitle,
                ownerName: widget.ownerName,
                ownerAvatarUrl: widget.ownerAvatarUrl,
                ownerBio: widget.ownerBio,
                ownerAchievementExperience: widget.ownerAchievementExperience,
                onOwnerTap: widget.onOwnerTap,
                onOpenFullscreen: () =>
                    _openFullscreenMap(mapBuild, lineStyles),
                onEdit: widget.onEdit,
                onDelete: widget.onDelete,
                isDeleting: widget.isDeleting,
              ),
            ),
          ],
          builder: (context, controller) => CustomScrollView(
            controller: controller,
            physics: const ClampingScrollPhysics(),
            slivers: [
              SliverPersistentHeader(
                pinned: true,
                delegate: MapSheetHandleDelegate(
                  background: Theme.of(context).colorScheme.surface,
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  16,
                  _detailsSheetTopPadding,
                  16,
                  32 + bottomInset,
                ),
                sliver: SliverList(delegate: SliverChildListDelegate(sections)),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 收起态刚好露出车票。
  double _collapsedSheetExtent(
    BuildContext context,
    double width,
    double bottomInset,
  ) {
    final contentWidth = math.max(0.0, width - 32);
    return kMapSheetHandleExtent +
        _detailsSheetTopPadding +
        _ticketPanelHeight(context, contentWidth) +
        _detailsSheetBottomGap +
        bottomInset;
  }

  double _ticketPanelHeight(BuildContext context, double width) {
    final settings = TicketGeneratorSettings.instance;
    final style = ticketDisplayStyleForTrip(_trip, settings.displayStyle);
    final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.3);
    if (style == TicketDisplayStyle.md3) {
      // 卡片票：表头 + 站名行，文字随系统字号放大。
      return 140.0 + (scale - 1) * 80;
    }
    if (!SessionService.instance.isSignedIn) {
      // 未登录时车票位置换成登录提示。
      return 180.0 + (scale - 1) * 20;
    }
    final aspect = style == TicketDisplayStyle.cardboard
        ? 1710 / 750
        : 1800 / 1120;
    // 票面图片 + 4 间距 + 48 高的下载/打印/设置动作条。
    return width / aspect + AppSpacing.xs + 48;
  }

  List<Widget> _buildInfoSections(
    BuildContext context,
    List<ViaRouteLineStyle> lineStyles, {
    bool includeOwner = true,
    double afterTicketGap = 16,
  }) {
    final trip = _trip;
    final parsedRollingStock = TrainModelParser.parseFormations(
      trip.rollingStock,
    );
    return [
      if (includeOwner && widget.ownerName != null) ...[
        PublicOwnerBanner(
          name: widget.ownerName!,
          avatarUrl: widget.ownerAvatarUrl,
          bio: widget.ownerBio,
          achievementExperience: widget.ownerAchievementExperience,
          onTap: widget.onOwnerTap,
        ),
        const SizedBox(height: 12),
      ],
      AnimatedBuilder(
        animation: TicketGeneratorSettings.instance,
        builder: (context, _) {
          final settings = TicketGeneratorSettings.instance;
          final displayStyle = ticketDisplayStyleForTrip(
            trip,
            settings.displayStyle,
          );
          if (displayStyle == TicketDisplayStyle.md3) {
            return M3Reveal(child: DetailsTicketCard(trip: trip));
          }
          if (!SessionService.instance.isSignedIn) {
            return const M3Reveal(child: _TripLoginRequired());
          }
          return M3Reveal(
            child: _GeneratedTicketPanel(
              key: ValueKey('${trip.ticketId}|${settings.cacheKey}'),
              trip: trip,
            ),
          );
        },
      ),
      SizedBox(height: afterTicketGap),
      _DetailsSection(
        icon: Icons.info_outline,
        title: '基础信息',
        child: _InfoGrid(
          children: [
            _InfoItem(label: '行程类型', value: trip.isRailTrip ? '铁路行程' : '非铁路行程'),
            _InfoItem(
              label: '车次',
              value: _optionalText(trip.trainNumber),
              infoTap: trip.isRailTrip
                  ? () => openEntityPage(
                      context,
                      EntityType.train,
                      trip.trainNumber,
                    )
                  : null,
              infoTooltip: '查看车次详情',
            ),
            _InfoItem(
              label: '始发站',
              value: _optionalText(trip.fromStation),
              infoTap: trip.isRailTrip
                  ? () => openEntityPage(
                      context,
                      EntityType.station,
                      trip.fromStation,
                    )
                  : null,
              infoTooltip: '查看车站详情',
            ),
            _InfoItem(
              label: '终到站',
              value: _optionalText(trip.toStation),
              infoTap: trip.isRailTrip
                  ? () => openEntityPage(
                      context,
                      EntityType.station,
                      trip.toStation,
                    )
                  : null,
              infoTooltip: '查看车站详情',
            ),
            _InfoItem(label: '录入时间', value: _formatDateTime(trip.createdAt)),
            _InfoItem(
              label: '出发时间',
              value: _formatDateTime(trip.departureTime),
            ),
            _InfoItem(
              label: '到达时间',
              value: trip.arrivalTime == null
                  ? '未记录'
                  : _formatDateTime(trip.arrivalTime!),
            ),
          ],
        ),
      ),
      _DetailsSection(
        icon: Icons.route_outlined,
        title: '运行信息',
        child: _InfoGrid(
          children: [
            if (trip.isRailTrip)
              _RollingStockInfoItem(formations: parsedRollingStock)
            else
              _InfoItem(label: '车型', value: _optionalText(trip.rollingStock)),
            _InfoItem(
              label: '承运单位',
              value: _optionalText(trip.companyName),
              infoTap: trip.isRailTrip
                  ? () => openEntityPage(
                      context,
                      EntityType.company,
                      trip.companyName ?? '',
                    )
                  : null,
              infoTooltip: '查看承运单位详情',
            ),
            _InfoItem(
              label: '里程',
              value: trip.mileageKm > 0
                  ? '${_number(trip.mileageKm)} km'
                  : '未记录',
            ),
            _InfoItem(label: '乘坐时长', value: _tripDuration(trip)),
            _InfoItem(
              label: '均速',
              value: trip.averageSpeedKmh == null
                  ? '未记录'
                  : '${_number(trip.averageSpeedKmh!)} km/h',
            ),
          ],
        ),
      ),
      _DetailsSection(
        icon: Icons.event_seat_outlined,
        title: '票务信息',
        child: _InfoGrid(
          children: [
            _InfoItem(label: '席别', value: _optionalText(trip.seatType)),
            _InfoItem(label: '座位号', value: _optionalText(trip.seatNumber)),
            _InfoItem(label: '票价', value: '¥${trip.price.toStringAsFixed(2)}'),
            _InfoItem(
              label: '平均价格',
              value: trip.averagePricePerKm == null
                  ? '未记录'
                  : '${trip.averagePricePerKm!.toStringAsFixed(2)} 元/km',
            ),
          ],
        ),
      ),
      if (trip.isRailTrip)
        _DetailsSection(
          icon: Icons.alt_route,
          title: '经由线路 · ${trip.viaRouteSegments.length} 段',
          child: trip.viaRouteSegments.isEmpty
              ? const Text('未记录')
              : _ViaRouteSection(
                  trip: trip,
                  lineStyles: lineStyles,
                  overlay: _overlay,
                  versions: _versions,
                  selectedVersion: _selectedVersion,
                  scheduleMessage: _scheduleMessage,
                  onSelectVersion: _selectVersion,
                  onCorrectSchedule: _openTimetableCorrection,
                ),
        ),
      _DetailsSection(
        icon: Icons.notes_outlined,
        title: '备注',
        child: Text(_optionalText(trip.notes)),
      ),
      if (trip.isRailTrip && trip.ticketId != null && !trip.isLocalOnly) ...[
        _TripReviewsSection(
          ticketId: trip.ticketId!,
          title: '关联评价',
          icon: Icons.rate_review_outlined,
          loader: EntityReviewService.fetchForTrip,
          emptyText: '暂无关联评价',
          showTripLinks: false,
          signedIn: SessionService.instance.isSignedIn,
        ),
        if (widget.isOwnerView)
          _TripReviewsSection(
            ticketId: trip.ticketId!,
            title: '出行指南',
            icon: Icons.explore_outlined,
            loader: EntityReviewService.fetchTravelGuide,
            emptyText: '暂无出行指南',
            showTripLinks: true,
            signedIn: SessionService.instance.isSignedIn,
          ),
      ],
    ];
  }
}

/// 手机端悬浮在地图上的分组件顶栏。
class _TripDetailsFloatingBar extends StatelessWidget {
  const _TripDetailsFloatingBar({
    required this.title,
    this.ownerName,
    this.ownerAvatarUrl,
    this.ownerBio,
    this.ownerAchievementExperience = 0,
    this.onOwnerTap,
    this.onOpenFullscreen,
    this.onEdit,
    this.onDelete,
    this.isDeleting = false,
  });

  final String title;
  final String? ownerName;
  final String? ownerAvatarUrl;
  final String? ownerBio;
  final int ownerAchievementExperience;
  final VoidCallback? onOwnerTap;
  final VoidCallback? onOpenFullscreen;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final bool isDeleting;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final ownerName = this.ownerName;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, kFloatingTopBarTop, 12, 0),
      child: Row(
        children: [
          FloatingPillButton(
            icon: Icons.arrow_back,
            tooltip: '返回',
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          const SizedBox(width: 8),
          FloatingTitlePill(title: title),
          if (onOpenFullscreen != null) ...[
            const SizedBox(width: 8),
            FloatingPillButton(
              icon: Icons.fullscreen,
              tooltip: '全屏地图',
              onPressed: onOpenFullscreen,
            ),
          ],
          const SizedBox(width: 8),
          if (ownerName != null)
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: FloatingOwnerChip(
                  name: ownerName,
                  avatarUrl: ownerAvatarUrl,
                  bio: ownerBio,
                  achievementExperience: ownerAchievementExperience,
                  onTap: onOwnerTap,
                ),
              ),
            )
          else
            const Spacer(),
          if (onEdit != null) ...[
            FloatingPillButton(
              icon: Icons.edit_outlined,
              tooltip: '编辑行程',
              onPressed: isDeleting ? null : onEdit,
            ),
            const SizedBox(width: 8),
          ],
          if (onDelete != null)
            FloatingPillButton(
              icon: Icons.delete_outline,
              tooltip: '删除行程',
              foregroundColor: colors.error,
              busy: isDeleting,
              onPressed: isDeleting ? null : onDelete,
            ),
        ],
      ),
    );
  }
}

typedef _ReviewListLoader = Future<List<EntityReview>> Function(int ticketId);

class _TripReviewsSection extends StatefulWidget {
  const _TripReviewsSection({
    required this.ticketId,
    required this.title,
    required this.icon,
    required this.loader,
    required this.emptyText,
    required this.showTripLinks,
    required this.signedIn,
  });

  final int ticketId;
  final String title;
  final IconData icon;
  final _ReviewListLoader loader;
  final String emptyText;
  final bool showTripLinks;
  final bool signedIn;

  @override
  State<_TripReviewsSection> createState() => _TripReviewsSectionState();
}

class _TripReviewsSectionState extends State<_TripReviewsSection>
    with AutomaticKeepAliveClientMixin {
  late Future<List<EntityReview>> _reviewsFuture;

  // 评价与指南都是联网取的，而外层 ListView 滑出视野后会回收子节点。
  // 不保活的话，滑回来时会重新 initState→重新请求，于是又闪一次加载动画。
  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _TripReviewsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ticketId != widget.ticketId ||
        oldWidget.loader != widget.loader ||
        oldWidget.signedIn != widget.signedIn) {
      _load();
    }
  }

  void _load() {
    _reviewsFuture = widget.signedIn
        ? widget.loader(widget.ticketId)
        : Future.value(const <EntityReview>[]);
  }

  void _retry() => setState(_load);

  void _refresh() {
    if (mounted) setState(_load);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return _DetailsSection(
      icon: widget.icon,
      title: widget.title,
      child: !widget.signedIn
          ? const _TripLoginRequired()
          : FutureBuilder<List<EntityReview>>(
              future: _reviewsFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const SizedBox(
                    height: 72,
                    child: Center(
                      child: SizedBox.square(
                        dimension: 24,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      ),
                    ),
                  );
                }
                if (snapshot.hasError) {
                  return Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${widget.title}读取失败：${snapshot.error}',
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                      TextButton(onPressed: _retry, child: const Text('重试')),
                    ],
                  );
                }
                final reviews = snapshot.data ?? const <EntityReview>[];
                if (reviews.isEmpty) return Text(widget.emptyText);
                return Column(
                  children: [
                    for (var index = 0; index < reviews.length; index++) ...[
                      EntityReviewCard(
                        review: reviews[index],
                        showTarget: true,
                        showTripLinks: widget.showTripLinks,
                        showDivider: index < reviews.length - 1,
                        contentPadding: EdgeInsets.fromLTRB(
                          0,
                          index == 0 ? 0 : 12,
                          0,
                          index < reviews.length - 1 ? 14 : 4,
                        ),
                        onChanged: _refresh,
                        onTargetTap: () =>
                            openEntityReviewTarget(context, reviews[index]),
                        onTripTap: widget.showTripLinks
                            ? (trip) => _openTrip(context, trip)
                            : null,
                      ),
                    ],
                  ],
                );
              },
            ),
    );
  }

  void _openTrip(BuildContext context, TripRecord trip) {
    Navigator.of(context).push(
      m3PageRoute(
        builder: (_) =>
            TripRecordDetailsPage.public(ticketId: trip.ticketId ?? trip.id),
      ),
    );
  }
}

class _TripLoginRequired extends StatelessWidget {
  const _TripLoginRequired();

  @override
  Widget build(BuildContext context) => const LoginRequiredView(
    icon: Icons.lock_outline,
    message: _tripLoginRequiredMessage,
  );
}

class _GeneratedTicketPanel extends StatefulWidget {
  const _GeneratedTicketPanel({super.key, required this.trip});

  final TripRecord trip;

  @override
  State<_GeneratedTicketPanel> createState() => _GeneratedTicketPanelState();
}

class _GeneratedTicketPanelState extends State<_GeneratedTicketPanel>
    with AutomaticKeepAliveClientMixin<_GeneratedTicketPanel> {
  Uint8List? _imageBytes;
  String? _error;
  bool _loading = false;
  bool _savingImage = false;
  bool _buying = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final ticketId = widget.trip.ticketId;
    if (SessionService.instance.token == null) {
      setState(() => _error = '登录后才能生成纪念车票');
      return;
    }
    if (ticketId == null) {
      setState(() => _error = '请先同步这条行程，再生成纪念车票');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final bytes = await TicketGeneratorService.generateImage(
        tripId: ticketId,
      );
      if (!mounted) return;
      setState(() => _imageBytes = bytes);
    } on TicketGeneratorException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '车票生成失败：$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _saveImage() async {
    final ticketId = widget.trip.ticketId;
    final bytes = _imageBytes;
    if (ticketId == null || bytes == null || _savingImage) return;
    setState(() => _savingImage = true);
    var saved = false;
    try {
      final path = await TicketGeneratorService.saveImage(
        tripId: ticketId,
        bytes: bytes,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('车票图片已保存\n保存位置：$path')));
      saved = true;
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('保存失败：$error')));
    } finally {
      if (mounted) setState(() => _savingImage = false);
    }
    if (saved && mounted) {
      await maybeShowEngagementPrompt(
        context,
        EngagementPromptEvent.ticketImageSaved,
      );
    }
  }

  Future<void> _buy() async {
    final ticketId = widget.trip.ticketId;
    if (ticketId == null || _buying) return;
    setState(() => _buying = true);
    try {
      final download = await TicketGeneratorService.createPdfDownloadKey(
        tripIds: [ticketId],
      );
      if (!mounted) return;
      final openTaobao = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          icon: const Icon(Icons.key_outlined),
          title: const Text('向商家发送下载 Key'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('请将以下 Key 发送给淘宝商家客服，用于获取本次车票排版文件。'),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
                decoration: BoxDecoration(
                  color: Theme.of(dialogContext).colorScheme.surfaceContainer,
                  borderRadius: BorderRadius.circular(AppRadius.small),
                ),
                child: SelectableText(
                  download.key,
                  textAlign: TextAlign.center,
                  style: Theme.of(dialogContext).textTheme.titleLarge?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'Key 有效期至 ${_formatDateTime(download.expiresAt.toLocal())}。',
                style: Theme.of(dialogContext).textTheme.bodySmall,
              ),
            ],
          ),
          actions: [
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: download.key));
                if (!mounted) return;
                ScaffoldMessenger.of(context)
                    .showSnackBar(const SnackBar(content: Text('Key 已复制')));
              },
              icon: const Icon(Icons.copy_outlined),
              label: const Text('复制 Key'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('前往淘宝'),
            ),
          ],
        ),
      );
      if (!mounted || openTaobao != true) return;
      final webUri = Uri.parse('https://m.tb.cn/h.8XSxU6t54xTo7tM');
      final appUri = Uri.parse(
        'taobao://shop.m.taobao.com/shop/shop_index.htm?shop_id=587947567',
      );
      var opened = false;
      if (Platform.isAndroid || Platform.isIOS) {
        try {
          opened = await launchUrl(
            appUri,
            mode: LaunchMode.externalApplication,
          );
        } catch (_) {
          opened = false;
        }
      }
      if (!opened) {
        try {
          opened = await launchUrl(
            webUri,
            mode: LaunchMode.externalApplication,
          );
        } catch (_) {
          opened = false;
        }
      }
      if (!opened && mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('无法打开购买链接')));
      }
    } on TicketGeneratorException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error.message)));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('创建下载 Key 失败：$error')));
    } finally {
      if (mounted) setState(() => _buying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final colors = Theme.of(context).colorScheme;
    final bytes = _imageBytes;
    final imageState = _error != null
        ? 'error'
        : bytes == null
        ? 'loading'
        : 'ready';
    final placeholderAspect =
        TicketGeneratorSettings.instance.displayStyle ==
            TicketDisplayStyle.cardboard
        ? 1710 / 750
        : 1800 / 1120;
    final image = bytes == null
        ? AspectRatio(
            aspectRatio: placeholderAspect,
            child: _buildState(colors),
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Image.memory(
                bytes,
                width: double.infinity,
                fit: BoxFit.fitWidth,
                alignment: Alignment.topCenter,
                gaplessPlayback: true,
                filterQuality: FilterQuality.high,
              ),
              _buildActions(),
            ],
          );
    return Material(
      color: bytes == null ? colors.surfaceContainerLow : Colors.transparent,
      borderRadius: bytes == null
          ? BorderRadius.circular(AppRadius.card)
          : BorderRadius.zero,
      clipBehavior: Clip.antiAlias,
      child: M3AnimatedSizeSwitcher(
        child: M3FadeThroughSwitcher(
          alignment: Alignment.topCenter,
          child: KeyedSubtree(key: ValueKey(imageState), child: image),
        ),
      ),
    );
  }

  /// 车票图片下方的动作控制条：下载、打印、设置三等分。
  ///
  /// 贴住图片下沿、上方直角、只给底部圆角，读起来像车票自带的一条控制栏；
  /// 离图片留一点小间距，但不至于断开。
  Widget _buildActions() {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xs),
      child: Material(
        color: colors.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            bottom: Radius.circular(AppRadius.card),
          ),
        ),
        child: SizedBox(
          height: 48,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _TicketAction(
                  icon: Icons.download_outlined,
                  label: '下载',
                  busy: _savingImage,
                  onPressed: _saveImage,
                ),
              ),
              _actionDivider(colors),
              Expanded(
                child: _TicketAction(
                  icon: Icons.shopping_bag_outlined,
                  label: '打印',
                  busy: _buying,
                  onPressed: _buy,
                ),
              ),
              _actionDivider(colors),
              Expanded(
                child: _TicketAction(
                  icon: Icons.settings_outlined,
                  label: '设置',
                  onPressed: _openSettings,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _actionDivider(ColorScheme colors) => Container(
    width: 1,
    margin: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
    color: colors.outlineVariant,
  );

  /// 打开车票生成器设置。返回后不必手动刷新：设置一改，
  /// [TicketGeneratorSettings.cacheKey] 就会变，父级据此用新 key 重建
  /// 本组件，新实例在 initState 里按新设置重新请求车票图片。
  Future<void> _openSettings() async {
    await Navigator.of(context)
        .push(m3PageRoute(builder: (_) => const TicketGeneratorSettingsPage()));
  }

  Widget _buildState(ColorScheme colors) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.confirmation_number_outlined,
              color: colors.onSurfaceVariant,
            ),
            const SizedBox(height: 8),
            Text(_error ?? '暂时无法生成车票', textAlign: TextAlign.center),
            if (widget.trip.ticketId != null &&
                SessionService.instance.token != null) ...[
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh),
                label: const Text('重试'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 动作板块里的单个动作：图标在上、标签在下，等分占位。
class _TicketAction extends StatelessWidget {
  const _TicketAction({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.busy = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return TextButton(
      onPressed: busy ? null : onPressed,
      style: TextButton.styleFrom(
        padding: EdgeInsets.zero,
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: const RoundedRectangleBorder(),
        foregroundColor: colors.primary,
      ),
      child: Builder(
        builder: (context) {
          // 取按钮自己的 DefaultTextStyle：标签会连同图标一起变成禁用色。
          final labelStyle = DefaultTextStyle.of(context).style
              .copyWith(fontSize: 12);
          return Column(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              busy
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(icon, size: 20),
              const SizedBox(height: AppSpacing.xxs),
              Text(label, maxLines: 1, style: labelStyle),
            ],
          );
        },
      ),
    );
  }
}

/// 卡片式（MD3）票面，设置页的样式示例也复用它。
class DetailsTicketCard extends StatelessWidget {
  const DetailsTicketCard({super.key, required this.trip});

  final TripRecord trip;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final duration = _duration(trip);
    return AppCard.outlined(
      color: colors.surface,
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          Container(
            color: trip.isRailTrip
                ? colors.primaryContainer
                : colors.secondaryContainer,
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg,
              vertical: AppSpacing.md,
            ),
            child: Row(
              children: [
                Icon(
                  trip.isRailTrip
                      ? Icons.train_outlined
                      : Icons.commute_outlined,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _optionalText(trip.trainNumber),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(),
                  ),
                ),
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      trip.ticketLabel,
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                    Text(_formatDate(trip.departureTime)),
                  ],
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Expanded(
                  child: _TicketStation(
                    station: trip.fromStation,
                    dateTime: trip.departureTime,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Column(
                    children: [
                      const Icon(Icons.arrow_forward),
                      if (duration != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          _formatDuration(duration),
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                      ],
                    ],
                  ),
                ),
                Expanded(
                  child: _TicketStation(
                    station: trip.toStation,
                    dateTime: trip.arrivalTime,
                    alignEnd: true,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TicketStation extends StatelessWidget {
  const _TicketStation({
    required this.station,
    required this.dateTime,
    this.alignEnd = false,
  });

  final String station;
  final DateTime? dateTime;
  final bool alignEnd;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: alignEnd
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        Text(
          station,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: alignEnd ? TextAlign.end : TextAlign.start,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 4),
        Text(dateTime == null ? '--:--' : _formatMonthDayTime(dateTime!)),
      ],
    );
  }
}

class _DetailsSection extends StatelessWidget {
  const _DetailsSection({
    required this.icon,
    required this.title,
    required this.child,
  });

  final IconData icon;
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: M3Reveal(
        distance: 6,
        child: AppCard.filled(title: title, icon: icon, child: child),
      ),
    );
  }
}

class _InfoGrid extends StatelessWidget {
  const _InfoGrid({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = 16.0;
        final itemWidth = constraints.maxWidth >= 620
            ? (constraints.maxWidth - gap) / 2
            : constraints.maxWidth;
        return Wrap(
          spacing: gap,
          runSpacing: 16,
          children: [
            for (final child in children)
              SizedBox(width: itemWidth, child: child),
          ],
        );
      },
    );
  }
}

class _InfoItem extends StatelessWidget {
  const _InfoItem({
    required this.label,
    required this.value,
    this.infoTap,
    this.infoTooltip = '查看详情',
  });

  final String label;
  final String value;
  final VoidCallback? infoTap;
  final String infoTooltip;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.labelMedium
              ?.copyWith(color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: 3),
        Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Flexible(
              child: SelectableText(
                value,
                style: Theme.of(context).textTheme.bodyLarge,
              ),
            ),
            if (infoTap != null && value != '未记录') ...[
              IconButton(
                tooltip: infoTooltip,
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
                onPressed: infoTap,
                icon: Icon(
                  Icons.play_arrow_rounded,
                  size: 16,
                  color: colors.primary,
                ),
              ),
            ],
          ],
        ),
      ],
    );
    return content;
  }
}

class _RollingStockInfoItem extends StatelessWidget {
  const _RollingStockInfoItem({required this.formations});

  final List<TrainModelFormation> formations;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    // 展平成一行 chip；同时记下每个 chip 之前该放哪种分隔——编组内部是连接
    // 图标，编组之间是“/”。
    final entries = <({_RollingStockDisplayItem item, bool startsFormation})>[];
    for (var index = 0; index < formations.length; index++) {
      var isFormationStart = true;
      for (final model in formations[index].segments) {
        final numbers = model.numbers.isEmpty
            ? const <String?>[null]
            : model.numbers;
        for (final number in numbers) {
          entries.add((
            item: _RollingStockDisplayItem(model: model, number: number),
            startsFormation: isFormationStart && index > 0,
          ));
          isFormationStart = false;
        }
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '车型',
          style: Theme.of(context).textTheme.labelMedium
              ?.copyWith(color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: 3),
        if (entries.isEmpty)
          Text('未记录', style: Theme.of(context).textTheme.bodyLarge)
        else
          Wrap(
            spacing: 4,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (var index = 0; index < entries.length; index++) ...[
                if (index > 0)
                  if (entries[index].startsFormation)
                    _RollingStockFormationSeparator(
                      color: colors.onSurfaceVariant,
                    )
                  else
                    Icon(
                      Icons.link_rounded,
                      size: 14,
                      color: colors.onSurfaceVariant.withValues(alpha: 0.8),
                      semanticLabel: '连接',
                    ),
                _RollingStockEntityChip(item: entries[index].item),
              ],
            ],
          ),
      ],
    );
  }
}

/// 编组之间的“/”分隔符。
class _RollingStockFormationSeparator extends StatelessWidget {
  const _RollingStockFormationSeparator({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Text(
        '/',
        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color),
        semanticsLabel: '编组分隔',
      ),
    );
  }
}

class _RollingStockDisplayItem {
  const _RollingStockDisplayItem({required this.model, this.number});

  final TrainModelParseResult model;
  final String? number;

  String get label {
    if (model.modelCode.trim().isEmpty) return model.rawSegment;
    final number = this.number;
    if (number == null) return model.modelCode;
    return model.category == TrainCategory.emu
        ? '${model.modelCode}-$number'
        : '${model.modelCode} $number';
  }

  String get entityKey => model.statisticsCode.trim().isEmpty
      ? model.rawSegment
      : model.statisticsCode;

  String? get railGoCode =>
      model.category == TrainCategory.emu && number != null
      ? '${model.modelCode}-$number'
      : null;
}

class _RollingStockEntityChip extends StatelessWidget {
  const _RollingStockEntityChip({required this.item});

  final _RollingStockDisplayItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accentColor = switch (item.model.category) {
      TrainCategory.emu => colors.primary,
      TrainCategory.locomotive => colors.error,
      TrainCategory.coach => colors.tertiary,
    };
    final isEmu = item.model.category == TrainCategory.emu;
    final valueStyle = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurface,
      fontWeight: FontWeight.w500,
      fontFamily: isEmu ? 'HVCB' : null,
    );
    final railGoCode = item.railGoCode;

    return Material(
      color: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.small),
        side: BorderSide(color: accentColor.withValues(alpha: 0.5)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: () => openEntityPage(
              context,
              EntityType.rollingStock,
              item.entityKey,
            ),
            child: Padding(
              padding: EdgeInsets.fromLTRB(6, 4, railGoCode == null ? 6 : 3, 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(item.label, style: valueStyle),
                  const SizedBox(width: 2),
                  Icon(Icons.play_arrow_rounded, size: 13, color: accentColor),
                ],
              ),
            ),
          ),
          if (railGoCode != null) ...[
            Container(
              width: 1,
              height: 14,
              color: accentColor.withValues(alpha: 0.38),
            ),
            Tooltip(
              message: '在 RailGo 中查询该车组',
              child: InkWell(
                onTap: () => _openRailGoEmu(context, railGoCode),
                child: SizedBox(
                  width: 26,
                  height: 24,
                  child: Icon(
                    Icons.open_in_new,
                    size: 14,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 经由线路区：简图与底部图例。地图已拆到右侧/背景独立区域，共用同一份
/// [ViaRouteLineStyle] 配色与时刻表 overlay。
class _ViaRouteSection extends StatelessWidget {
  const _ViaRouteSection({
    required this.trip,
    required this.lineStyles,
    required this.overlay,
    required this.versions,
    required this.selectedVersion,
    required this.scheduleMessage,
    required this.onSelectVersion,
    required this.onCorrectSchedule,
  });

  final TripRecord trip;
  final List<ViaRouteLineStyle> lineStyles;
  final TripScheduleOverlay overlay;
  final List<TimetableVersionOption> versions;
  final String? selectedVersion;
  final String? scheduleMessage;
  final ValueChanged<String> onSelectVersion;
  final Future<void> Function(
    List<String> stationNames,
    List<StationScheduleTime?> scheduleTimes,
  )
  onCorrectSchedule;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ViaRouteDiagram(
          trip: trip,
          lineStyles: lineStyles,
          overlay: overlay,
          nonStopDisplay: MapSettings.instance.nonStopDisplay,
          onCorrectSchedule: onCorrectSchedule,
          header: versions.isEmpty ? null : _buildVersionBar(context),
          hintMessage: scheduleMessage,
        ),
        _ViaRouteLegend(lines: lineStyles),
      ],
    );
  }

  /// 时刻表版本切换：列出出发日期当天生效的版本与之后的第一版，默认选前者。
  Widget _buildVersionBar(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final selected = versions.any((option) => option.version == selectedVersion)
        ? selectedVersion
        : versions.first.version;
    final labels = {
      for (final option in versions)
        option.version: option.recommended
            ? '${option.label} · 推荐'
            : option.label,
    };
    final style = textTheme.labelMedium?.copyWith(color: colors.onSurface);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.event_note_outlined,
          size: 16,
          color: colors.onSurfaceVariant,
        ),
        const SizedBox(width: 6),
        Text('时刻表版本', maxLines: 1, style: textTheme.labelMedium),
        const SizedBox(width: 8),
        // 下拉框只占最长选项的宽度，不撑满整行；空间不够时再收窄并省略。
        Flexible(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final widest = _versionLabelWidth(context, labels.values, style);
              final available = constraints.hasBoundedWidth
                  ? math.max(48.0, constraints.maxWidth - 24)
                  : widest;
              final itemWidth = math.min(widest + 2, available);
              return DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: selected,
                  isDense: true,
                  borderRadius: BorderRadius.circular(8),
                  style: style,
                  items: [
                    for (final option in versions)
                      DropdownMenuItem<String>(
                        value: option.version,
                        child: SizedBox(
                          width: itemWidth,
                          child: Text(
                            labels[option.version]!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) onSelectVersion(value);
                  },
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  /// 版本选项在当前字号下的最大文字宽度，用来给下拉框定宽。
  double _versionLabelWidth(
    BuildContext context,
    Iterable<String> labels,
    TextStyle? style,
  ) {
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    var widest = 0.0;
    for (final label in labels) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: style),
        maxLines: 1,
        textDirection: textDirection,
        textScaler: textScaler,
      )..layout();
      widest = math.max(widest, painter.width);
      painter.dispose();
    }
    return widest;
  }
}

/// 简图与地图共用的线路图例：颜色、线路名、本次行程的线路总里程。
class _ViaRouteLegend extends StatelessWidget {
  const _ViaRouteLegend({required this.lines});

  final List<ViaRouteLineStyle> lines;

  @override
  Widget build(BuildContext context) {
    if (lines.isEmpty) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Divider(height: 1, color: colors.outlineVariant),
          const SizedBox(height: 8),
          // 一行尽量多放几组「颜色 + 线路 + 里程」，放不下再自动换行。
          Wrap(
            spacing: 16,
            runSpacing: 8,
            children: [
              for (final line in lines)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 18,
                      height: 4,
                      decoration: BoxDecoration(
                        color: line.color,
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                    const SizedBox(width: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 180),
                      child: Text(
                        line.route,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.labelMedium,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      line.mileageKm > 0
                          ? '${_number(line.mileageKm)} km'
                          : '里程未记录',
                      style: textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ViaRouteDiagram extends StatefulWidget {
  const _ViaRouteDiagram({
    required this.trip,
    required this.lineStyles,
    required this.overlay,
    this.nonStopDisplay = NonStopStationDisplay.normal,
    this.onCorrectSchedule,
    this.header,
    this.hintMessage,
  });

  final TripRecord trip;
  final List<ViaRouteLineStyle> lineStyles;
  final TripScheduleOverlay overlay;

  /// 不停靠站的显示方式：正常显示，或整站隐藏。
  final NonStopStationDisplay nonStopDisplay;

  /// 放在「点击名称查看详情」上方的附加控件（时刻表版本切换）。
  final Widget? header;

  /// 有时刻表信息（版本不匹配、读库失败等）时代替「点击名称查看详情」。
  final String? hintMessage;
  final Future<void> Function(
    List<String> stationNames,
    List<StationScheduleTime?> scheduleTimes,
  )?
  onCorrectSchedule;

  @override
  State<_ViaRouteDiagram> createState() => _ViaRouteDiagramState();
}

class _ViaRouteDiagramState extends State<_ViaRouteDiagram>
    with AutomaticKeepAliveClientMixin<_ViaRouteDiagram> {
  Map<int, List<RouteStation>> _routeStations = const {};
  final Set<int> _expandedRouteSections = {};
  final Set<int> _loadingRouteSections = {};
  final Set<int> _nonExpandableRouteSections = {};
  int _stationRequestId = 0;
  bool _pendingOpenCorrection = false;
  // 「隐藏不停靠站」时简图默认全部展开：隐藏后只剩停靠站，展开也不会太挤，
  // 反而更想一眼看全整条经由。只自动做一次，用户收起后不再强行展开。
  bool _autoExpandedHidden = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _scheduleHiddenExpand();
  }

  void _scheduleHiddenExpand() {
    if (_autoExpandedHidden) return;
    _autoExpandedHidden = true;
    if (widget.nonStopDisplay != NonStopStationDisplay.hidden) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _allSectionsExpanded) return;
      _toggleAllSections();
    });
  }

  @override
  void didUpdateWidget(covariant _ViaRouteDiagram oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trip.clientId != widget.trip.clientId ||
        oldWidget.trip.updatedAt != widget.trip.updatedAt) {
      // 换了一趟行程：之前读到的中间站和展开状态都不再适用，回到全部收起。
      _stationRequestId++;
      _routeStations = const {};
      _expandedRouteSections.clear();
      _loadingRouteSections.clear();
      _nonExpandableRouteSections.clear();
      _pendingOpenCorrection = false;
      _autoExpandedHidden = false;
      _scheduleHiddenExpand();
    }
    if (oldWidget.nonStopDisplay != widget.nonStopDisplay) {
      _autoExpandedHidden = false;
      _scheduleHiddenExpand();
    }
  }

  /// 编辑时刻需要中间站。线路还没展开时先展开读完站序，再由 build 触发编辑。
  Future<void> _handleEditSchedule(
    List<String> stationNames,
    List<StationScheduleTime?> scheduleTimes,
  ) async {
    if (stationNames.length >= 3) {
      await widget.onCorrectSchedule?.call(stationNames, scheduleTimes);
      return;
    }
    _pendingOpenCorrection = true;
    await _toggleAllSections();
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !_pendingOpenCorrection) return;
    _pendingOpenCorrection = false;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('本段没有可编辑的中间站')));
  }

  /// 与 build 中的区间分组保持一致，把每个线路区间映射到它覆盖的段序号。
  Map<int, List<int>> _routeSectionSegments() {
    final segments = widget.trip.viaRouteSegments;
    final sections = <int, List<int>>{};
    var routeSectionId = 0;
    String? previousRoute;
    for (var index = 0; index < segments.length; index++) {
      final route = viaRouteLabel(segments[index].routeName);
      if (index == 0 || route != previousRoute) {
        routeSectionId = index;
      }
      previousRoute = route;
      sections.putIfAbsent(routeSectionId, () => []).add(index);
    }
    return sections;
  }

  Set<int> _routeSectionIds() => _routeSectionSegments().keys.toSet();

  /// 线路名是空的区间（手写的自由线路）没有站序可读，不给展开箭头。
  bool _isRouteSectionExpandable(int sectionId) {
    if (_nonExpandableRouteSections.contains(sectionId)) return false;
    final segmentIndexes = _routeSectionSegments()[sectionId];
    if (segmentIndexes == null || segmentIndexes.isEmpty) return false;
    final routeName =
        widget.trip.viaRouteSegments[segmentIndexes.first].routeName;
    return viaRouteLabel(routeName).trim().isNotEmpty;
  }

  bool get _allSectionsExpanded => _routeSectionIds().every(
    (sectionId) =>
        !_isRouteSectionExpandable(sectionId) ||
        _expandedRouteSections.contains(sectionId),
  );

  /// 展开/收起单个线路区间。展开前先读这条线路的完整站序，读到才真正展开；
  /// 线路上没有中间站（或读库失败）时收起箭头并保持收起。
  Future<void> _toggleRouteSection(int sectionId) async {
    if (_expandedRouteSections.contains(sectionId)) {
      setState(() => _expandedRouteSections.remove(sectionId));
      return;
    }
    final segmentIndexes = _routeSectionSegments()[sectionId] ?? const <int>[];
    final missing = [
      for (final index in segmentIndexes)
        if (!_routeStations.containsKey(index)) index,
    ];
    if (missing.isEmpty) {
      setState(() => _expandedRouteSections.add(sectionId));
      return;
    }
    final requestId = _stationRequestId;
    setState(() => _loadingRouteSections.add(sectionId));
    final loaded = <int, List<RouteStation>>{};
    await Future.wait([
      for (final index in missing) _loadRouteSection(index, loaded),
    ]);
    if (!mounted || requestId != _stationRequestId) return;
    setState(() {
      _routeStations = {..._routeStations, ...loaded};
      _loadingRouteSections.remove(sectionId);
      if (_sectionHasIntermediateStations(segmentIndexes)) {
        _expandedRouteSections.add(sectionId);
      } else {
        _nonExpandableRouteSections.add(sectionId);
      }
    });
  }

  /// 全部展开/收起。展开时只读还没读过的段，读完再一次性展开有中间站的区间。
  Future<void> _toggleAllSections() async {
    if (_loadingRouteSections.isNotEmpty) return;
    if (_allSectionsExpanded) {
      setState(_expandedRouteSections.clear);
      return;
    }
    final sections = _routeSectionSegments();
    final sectionIds = sections.keys.toSet();
    final missing = [
      for (final indexes in sections.values)
        for (final index in indexes)
          if (!_routeStations.containsKey(index)) index,
    ];
    final requestId = _stationRequestId;
    if (missing.isNotEmpty) {
      setState(() => _loadingRouteSections.addAll(sectionIds));
      final loaded = <int, List<RouteStation>>{};
      await Future.wait([
        for (final index in missing) _loadRouteSection(index, loaded),
      ]);
      if (!mounted || requestId != _stationRequestId) return;
      setState(() {
        _routeStations = {..._routeStations, ...loaded};
        _loadingRouteSections.removeAll(sectionIds);
      });
    }
    if (!mounted) return;
    setState(() {
      for (final entry in sections.entries) {
        if (_sectionHasIntermediateStations(entry.value)) {
          _expandedRouteSections.add(entry.key);
        } else {
          _nonExpandableRouteSections.add(entry.key);
        }
      }
    });
  }

  bool _sectionHasIntermediateStations(List<int> segmentIndexes) =>
      segmentIndexes.any((index) => (_routeStations[index]?.length ?? 0) > 2);

  Future<void> _loadRouteSection(
    int index,
    Map<int, List<RouteStation>> results,
  ) async {
    final segment = widget.trip.viaRouteSegments[index];
    // 读不到站序也记一条空结果：这样「没有中间站」不会被当成「还没读过」，
    // 每次点开都重新读一遍库。
    if (segment.routeName.trim().isEmpty) {
      results[index] = const [];
      return;
    }
    try {
      final stations = await RouteService.getStationsBetweenRoute(
        segment.routeName,
        segment.fromStation,
        segment.toStation,
      );
      results[index] = stations.length >= 2 ? stations : const [];
    } catch (_) {
      // 手动线路或数据库读取失败时保留区间端点。
      results[index] = const [];
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final colors = Theme.of(context).colorScheme;
    final segments = widget.trip.viaRouteSegments;
    final segmentColors = <Color>[];
    final routeNames = <String>[];
    final routeSectionIds = <int>[];
    final stations = <String>[widget.trip.fromStation];
    final stationReversals = <bool>[false];
    final cumulativeMileage = <double>[0];
    String? previousRoute;
    var routeSectionId = 0;
    var collapsedMileage = 0.0;
    for (var index = 0; index < segments.length; index++) {
      final segment = segments[index];
      final route = viaRouteLabel(segment.routeName);
      final departsReversal = _isReversalDeparture(index);
      if (departsReversal &&
          stationReversals.isNotEmpty &&
          _sameStation(stations.last, segment.fromStation)) {
        stationReversals[stationReversals.length - 1] = true;
      }
      if (index == 0 || route != previousRoute) {
        routeSectionId = index;
        collapsedMileage = 0;
      }
      previousRoute = route;
      final color =
          findViaRouteColor(route, widget.lineStyles) ?? colors.primary;
      final routeStations = _routeStations[index];
      if (!_expandedRouteSections.contains(routeSectionId)) {
        collapsedMileage += segment.mileageKm;
        final nextRoute = index + 1 < segments.length
            ? viaRouteLabel(segments[index + 1].routeName)
            : null;
        // 折返站即使在收起状态也要露出来，否则圆圈和折返图标会一起消失。
        final endsAtReversal =
            index + 1 < segments.length && _isReversalDeparture(index + 1);
        if (nextRoute == route && !endsAtReversal) continue;
        _appendStation(
          stations,
          stationReversals,
          cumulativeMileage,
          segment.toStation,
          collapsedMileage,
          segmentColors,
          routeNames,
          routeSectionIds,
          color,
          route,
          routeSectionId,
        );
        if (endsAtReversal) collapsedMileage = 0;
        continue;
      }
      if (routeStations == null || routeStations.length < 2) {
        _appendStation(
          stations,
          stationReversals,
          cumulativeMileage,
          segment.toStation,
          segment.mileageKm,
          segmentColors,
          routeNames,
          routeSectionIds,
          color,
          route,
          routeSectionId,
        );
        continue;
      }
      var expandedMileage = 0.0;
      for (
        var stationIndex = 1;
        stationIndex < routeStations.length;
        stationIndex++
      ) {
        expandedMileage +=
            (routeStations[stationIndex].mileage -
                    routeStations[stationIndex - 1].mileage)
                .abs();
      }
      final mileageScale = segment.mileageKm > 0 && expandedMileage > 0
          ? segment.mileageKm / expandedMileage
          : 1.0;
      var previousMileage = routeStations.first.mileage;
      for (final station in routeStations.skip(1)) {
        final stationMileage = station.mileage;
        _appendStation(
          stations,
          stationReversals,
          cumulativeMileage,
          station.name,
          (stationMileage - previousMileage).abs() * mileageScale,
          segmentColors,
          routeNames,
          routeSectionIds,
          color,
          route,
          routeSectionId,
        );
        previousMileage = stationMileage;
      }
    }

    final annotations = widget.overlay.annotate(
      stationNames: stations,
      mileage: cumulativeMileage,
    );

    // 简图上少画哪些站：隐藏不停靠站时只留停靠站与接算站，其余站照常。
    // 线路里程、区间和动画数据都不受影响，这里只筛显示用的下标。
    final hideNonStop = widget.nonStopDisplay == NonStopStationDisplay.hidden;
    final shownIndexes = <int>[];
    for (var index = 0; index < stations.length; index++) {
      if (!hideNonStop) {
        shownIndexes.add(index);
        continue;
      }
      final schedule = annotations[index];
      // 首末站、折返站和没有时刻数据的站必须留着，否则线路会断成两截。
      final keep =
          index == 0 ||
          index == stations.length - 1 ||
          stationReversals[index] ||
          (schedule != null && schedule.isStop) ||
          _isJunctionStation(index, routeNames);
      if (keep) shownIndexes.add(index);
    }
    final shownStations = _pickIndexed(stations, shownIndexes);
    final shownMileage = _pickIndexed(cumulativeMileage, shownIndexes);
    final shownAnnotations = _pickIndexed(annotations, shownIndexes);
    final shownReversals = _pickIndexed(stationReversals, shownIndexes);
    final shownColors = _pickIndexed(segmentColors, shownIndexes);
    final shownRouteNames = _pickIndexed(routeNames, shownIndexes);
    final shownSectionIds = _pickIndexed(routeSectionIds, shownIndexes);

    final canEditSchedule =
        widget.onCorrectSchedule != null &&
        (widget.overlay.hasData ||
            _routeSectionIds().any(_isRouteSectionExpandable));

    // 点编辑时线路还在收起状态：等站序读完、build 拿到中间站后再弹窗。
    if (_pendingOpenCorrection && stations.length >= 3) {
      _pendingOpenCorrection = false;
      final names = List<String>.of(shownStations);
      final values = List<StationScheduleTime?>.of(shownAnnotations);
      final clientId = widget.trip.clientId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || widget.trip.clientId != clientId) return;
        widget.onCorrectSchedule?.call(names, values);
      });
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = shownStations.length == 1
            ? 1
            : math.max(2, math.min(7, (constraints.maxWidth / 80).floor()));
        final trackLayout = _ViaTrackLayout.build(
          stationCount: shownStations.length,
          routeSectionIds: shownSectionIds,
          columns: columns,
        );
        final rowCount = (trackLayout.slotCount + columns - 1) ~/ columns;
        final rowLayout = _ViaRowLayout.build(
          rowCount: rowCount,
          labelRows: _routeLabelRows(
            trackLayout: trackLayout,
            routeSectionIds: shownSectionIds,
            columns: columns,
          ),
          labelRowHeight: widget.overlay.hasData ? 116.0 : 96.0,
          compactRowHeight: widget.overlay.hasData ? 96.0 : 76.0,
        );
        final height = rowLayout.totalHeight;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 版本切换和提示文字作为一块：宽度够时与右侧按钮同行，不够时
            // 整块独占一行，按钮换到下一行并且仍然靠右。
            HeaderActionsLayout(
              spacing: 12,
              runSpacing: 4,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.header != null) widget.header!,
                    Text(
                      (widget.hintMessage?.isNotEmpty ?? false)
                          ? widget.hintMessage!
                          : '点击名称查看详情',
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(color: colors.onSurfaceVariant),
                    ),
                  ],
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (canEditSchedule)
                      TextButton.icon(
                        onPressed: _loadingRouteSections.isEmpty
                            ? () => _handleEditSchedule(
                                shownStations,
                                shownAnnotations,
                              )
                            : null,
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        icon: const Icon(
                          Icons.edit_calendar_outlined,
                          size: 18,
                        ),
                        label: Text(
                          widget.overlay.times == null ? '添加时刻' : '编辑时刻',
                        ),
                      ),
                    TextButton.icon(
                      onPressed: _loadingRouteSections.isEmpty
                          ? _toggleAllSections
                          : null,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: Icon(
                        _allSectionsExpanded
                            ? Icons.unfold_less
                            : Icons.unfold_more,
                        size: 18,
                      ),
                      label: Text(_allSectionsExpanded ? '全部收起' : '全部展开'),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 4),
            SizedBox(
              height: height,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _ViaRoutePainter(
                        segmentColors: shownColors,
                        routeSectionIds: shownSectionIds,
                        rowLayout: rowLayout,
                        stationCount: shownStations.length,
                        columns: columns,
                        trackUnderlayColor: colors.surfaceContainerHighest,
                        trackLayout: trackLayout,
                      ),
                    ),
                  ),
                  for (var index = 0; index < shownStations.length; index++)
                    _buildStation(
                      context,
                      index: index,
                      station: shownStations[index],
                      mileage: shownMileage[index],
                      scheduleTime: shownAnnotations[index],
                      isReversal: shownReversals[index],
                      leftColor: _stationSideColor(
                        index,
                        left: true,
                        segmentColors: shownColors,
                        fallback: colors.primary,
                        columns: columns,
                        slot: trackLayout.stationSlots[index],
                      ),
                      rightColor: _stationSideColor(
                        index,
                        left: false,
                        segmentColors: shownColors,
                        fallback: colors.primary,
                        columns: columns,
                        slot: trackLayout.stationSlots[index],
                      ),
                      width: constraints.maxWidth,
                      columns: columns,
                      slot: trackLayout.stationSlots[index],
                      rowLayout: rowLayout,
                    ),
                  ..._buildRouteLabels(
                    context,
                    routeNames: shownRouteNames,
                    routeSectionIds: shownSectionIds,
                    segmentColors: shownColors,
                    width: constraints.maxWidth,
                    columns: columns,
                    trackLayout: trackLayout,
                    rowLayout: rowLayout,
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// 哪些行放了线路标签。标签所在行要保留标签上方的空间，其余行可以压扁。
  Set<int> _routeLabelRows({
    required _ViaTrackLayout trackLayout,
    required List<int> routeSectionIds,
    required int columns,
  }) {
    final rows = <int>{};
    var firstSegment = 0;
    while (firstSegment < routeSectionIds.length) {
      var lastSegment = firstSegment;
      while (lastSegment + 1 < routeSectionIds.length &&
          routeSectionIds[lastSegment + 1] == routeSectionIds[firstSegment]) {
        lastSegment++;
      }
      if (trackLayout.hasVirtualAfter(firstSegment) &&
          lastSegment == firstSegment) {
        rows.add(trackLayout.stationSlots[firstSegment + 1] ~/ columns);
      } else {
        final firstSlot = trackLayout.stationSlots[firstSegment];
        final firstRowSlot = firstSlot % columns == columns - 1
            ? firstSlot + 1
            : firstSlot;
        rows.add(firstRowSlot ~/ columns);
      }
      firstSegment = lastSegment + 1;
    }
    return rows;
  }

  List<Widget> _buildRouteLabels(
    BuildContext context, {
    required List<String> routeNames,
    required List<int> routeSectionIds,
    required List<Color> segmentColors,
    required double width,
    required int columns,
    required _ViaTrackLayout trackLayout,
    required _ViaRowLayout rowLayout,
  }) {
    final labels = <Widget>[];
    var firstSegment = 0;
    while (firstSegment < routeSectionIds.length) {
      final sectionId = routeSectionIds[firstSegment];
      var lastSegment = firstSegment;
      while (lastSegment + 1 < routeSectionIds.length &&
          routeSectionIds[lastSegment + 1] == sectionId) {
        lastSegment++;
      }
      final center = _routeLabelCenter(
        firstSegment,
        lastSegment,
        width,
        columns,
        trackLayout,
        rowLayout,
      );
      final routeName = routeNames[firstSegment];
      // 中间站要读库才知道有没有，所以线路名存在就先给出展开箭头；
      // 点开发现没有中间站（或读库失败）后再收掉。
      final canExpand = _isRouteSectionExpandable(sectionId);
      final labelWidth = math.min(112.0, width);
      labels.add(
        Positioned(
          left: math.max(
            0,
            math.min(width - labelWidth, center.dx - labelWidth / 2),
          ),
          // 原标签上移，给轨道留出更明显的间距。
          top: math.max(0, center.dy - 37),
          width: labelWidth,
          height: 25,
          child: Center(
            child: _ViaRouteLabel(
              key: ValueKey(sectionId),
              route: routeName,
              color: segmentColors[firstSegment],
              expanded: canExpand && _expandedRouteSections.contains(sectionId),
              loading: _loadingRouteSections.contains(sectionId),
              onTap: () => openEntityPage(context, EntityType.route, routeName),
              onToggle: canExpand ? () => _toggleRouteSection(sectionId) : null,
            ),
          ),
        ),
      );
      firstSegment = lastSegment + 1;
    }
    return labels;
  }

  Offset _routeLabelCenter(
    int firstSegment,
    int lastSegment,
    double width,
    int columns,
    _ViaTrackLayout trackLayout,
    _ViaRowLayout rowLayout,
  ) {
    final firstSlot = trackLayout.stationSlots[firstSegment];
    if (trackLayout.hasVirtualAfter(firstSegment) &&
        lastSegment == firstSegment) {
      final virtual = _viaSlotOffset(
        trackLayout.virtualSlotAfter(firstSegment),
        width,
        columns,
        rowLayout,
      );
      final nextStation = _viaSlotOffset(
        trackLayout.stationSlots[firstSegment + 1],
        width,
        columns,
        rowLayout,
      );
      return Offset((virtual.dx + nextStation.dx) / 2, nextStation.dy);
    }

    final startsAtTurn = firstSlot % columns == columns - 1;
    final firstRowSlot = startsAtTurn ? firstSlot + 1 : firstSlot;
    final firstRow = firstRowSlot ~/ columns;
    final endSlot = trackLayout.stationSlots[lastSegment + 1];
    final rowStart = _viaSlotOffset(firstRowSlot, width, columns, rowLayout);
    var endX = rowStart.dx;
    for (var slot = firstRowSlot; slot < endSlot; slot++) {
      if (slot ~/ columns != firstRow) break;
      final end = _viaSlotOffset(slot + 1, width, columns, rowLayout);
      if (slot ~/ columns == (slot + 1) ~/ columns) {
        endX = end.dx;
      } else {
        endX = _viaSlotOffset(slot, width, columns, rowLayout).dx;
        break;
      }
    }
    return Offset((rowStart.dx + endX) / 2, rowStart.dy);
  }

  Color _stationSideColor(
    int index, {
    required bool left,
    required List<Color> segmentColors,
    required Color fallback,
    required int columns,
    required int slot,
  }) {
    if (segmentColors.isEmpty) return fallback;
    final incoming = index > 0 ? segmentColors[index - 1] : segmentColors.first;
    final outgoing = index < segmentColors.length
        ? segmentColors[index]
        : segmentColors.last;
    final incomingIsLeft = (slot ~/ columns).isEven;
    return left == incomingIsLeft ? incoming : outgoing;
  }

  void _appendStation(
    List<String> stations,
    List<bool> stationReversals,
    List<double> cumulativeMileage,
    String station,
    double mileage,
    List<Color> segmentColors,
    List<String> routeNames,
    List<int> routeSectionIds,
    Color color,
    String route,
    int routeSectionId,
  ) {
    final normalized = station.trim();
    if (normalized.isEmpty || _sameStation(stations.last, normalized)) return;
    stations.add(normalized);
    stationReversals.add(false);
    cumulativeMileage.add(cumulativeMileage.last + (mileage > 0 ? mileage : 0));
    segmentColors.add(color);
    routeNames.add(route);
    routeSectionIds.add(routeSectionId);
  }

  /// 第 [index] 段是否从上一段的终点原路折返（换向）。判定见
  /// [isReversalDeparture]：站序读得到时按站序确认，读不到时只认原路退回。
  bool _isReversalDeparture(int index) {
    final segments = widget.trip.viaRouteSegments;
    if (index <= 0 || index >= segments.length) return false;
    List<String>? stationNames(int segmentIndex) => _routeStations[segmentIndex]
        ?.map((station) => station.name)
        .toList(growable: false);
    return isReversalDeparture(
      previous: segments[index - 1],
      current: segments[index],
      previousStations: stationNames(index - 1),
      currentStations: stationNames(index),
    );
  }

  bool _sameStation(String first, String second) {
    final normalizedFirst = first.trim();
    final normalizedSecond = second.trim();
    if (normalizedFirst == normalizedSecond) return true;
    return normalizedFirst.replaceFirst(RegExp(r'站$'), '') ==
        normalizedSecond.replaceFirst(RegExp(r'站$'), '');
  }

  /// 按下标挑一组值，越界的直接丢掉，避免几组数据长度不一致时崩掉。
  List<T> _pickIndexed<T>(List<T> source, List<int> indexes) => [
    for (final index in indexes)
      if (index < source.length) source[index],
  ];

  /// 接算站：这一站的进站线路和出站线路不是同一条，说明列车在这里换线。
  ///
  /// 单纯多条线路交汇、车次直接开过去的不算，免得整条干线上的大站全被当成换线站。
  /// [routeNames] 与 [stations] 错开一位：routeNames[i] 是「开往 stations[i + 1]
  /// 那一段」的线路名，所以第 index 站的进站线路是 routeNames[index - 1]、
  /// 出站线路是 routeNames[index]。接算站一直显示，不随展开/收起变化。
  bool _isJunctionStation(int index, List<String> routeNames) {
    if (index <= 0 || index >= routeNames.length) return false;
    return routeNames[index - 1] != routeNames[index];
  }

  Widget _buildStation(
    BuildContext context, {
    required int index,
    required String station,
    required double mileage,
    required StationScheduleTime? scheduleTime,
    required bool isReversal,
    required Color leftColor,
    required Color rightColor,
    required double width,
    required int columns,
    required int slot,
    required _ViaRowLayout rowLayout,
  }) {
    final row = slot ~/ columns;
    final x = _viaSlotX(slot, width, columns);
    final labelWidth = math.min(104.0, width / columns);
    final dotTop = rowLayout.trackY(row) - _ViaStationDot.size / 2;
    return Positioned(
      top: dotTop,
      left: 0,
      width: width,
      height: rowLayout.top(row + 1) - dotTop,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: x - _ViaStationDot.size / 2,
            child: _ViaStationDot(
              leftColor: leftColor,
              rightColor: rightColor,
              isReversal: isReversal,
              isStop: scheduleTime?.isStop ?? false,
              isPass: scheduleTime != null && !scheduleTime.isStop,
            ),
          ),
          Positioned(
            top: _ViaStationDot.size + 2,
            left: math.max(0, math.min(width - labelWidth, x - labelWidth / 2)),
            width: labelWidth,
            child: _ViaStationLabel(
              station: station,
              mileage: mileage,
              scheduleTime: scheduleTime,
              alignEnd: false,
              onTap: () => openEntityPage(context, EntityType.station, station),
            ),
          ),
        ],
      ),
    );
  }
}

class _ViaRouteLabel extends StatelessWidget {
  const _ViaRouteLabel({
    super.key,
    required this.route,
    required this.color,
    required this.expanded,
    this.loading = false,
    this.onTap,
    this.onToggle,
  });

  final String route;
  final Color color;
  final bool expanded;
  final bool loading;
  final VoidCallback? onTap;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: color.withValues(alpha: 0.45)),
        borderRadius: BorderRadius.circular(AppRadius.small),
      ),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        height: 24,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Tooltip(
                message: '查看$route详情',
                child: InkWell(
                  onTap: onTap,
                  splashFactory: NoSplash.splashFactory,
                  highlightColor: Colors.transparent,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Text(
                      route,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ),
            ),
            if (onToggle != null) ...[
              Container(
                width: 1,
                height: 14,
                color: color.withValues(alpha: 0.32),
              ),
              Tooltip(
                message: loading
                    ? '正在读取$route'
                    : expanded
                    ? '收起$route'
                    : '展开$route',
                child: InkWell(
                  onTap: loading ? null : onToggle,
                  splashFactory: NoSplash.splashFactory,
                  highlightColor: Colors.transparent,
                  child: SizedBox(
                    width: 22,
                    height: 24,
                    child: loading
                        ? Center(
                            child: SizedBox.square(
                              dimension: 12,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: color,
                              ),
                            ),
                          )
                        : Icon(
                            expanded ? Icons.expand_less : Icons.expand_more,
                            size: 14,
                            color: colors.onSurfaceVariant,
                          ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ViaRoutePainter extends CustomPainter {
  const _ViaRoutePainter({
    required this.segmentColors,
    required this.routeSectionIds,
    required this.rowLayout,
    required this.stationCount,
    required this.columns,
    required this.trackUnderlayColor,
    required this.trackLayout,
  });

  final List<Color> segmentColors;
  final List<int> routeSectionIds;
  final _ViaRowLayout rowLayout;
  final int stationCount;
  final int columns;
  final Color trackUnderlayColor;
  final _ViaTrackLayout trackLayout;

  @override
  void paint(Canvas canvas, Size size) {
    final underlayPaint = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = trackUnderlayColor;
    final routePaint = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    var firstSegment = 0;
    while (firstSegment < stationCount - 1) {
      var lastSegment = firstSegment;
      while (lastSegment + 1 < stationCount - 1 &&
          routeSectionIds[lastSegment + 1] == routeSectionIds[firstSegment]) {
        lastSegment++;
      }
      final points = <Offset>[];
      for (var station = firstSegment; station <= lastSegment + 1; station++) {
        points.add(
          _viaSlotOffset(
            trackLayout.stationSlots[station],
            size.width,
            columns,
            rowLayout,
          ),
        );
        if (trackLayout.hasVirtualAfter(station)) {
          points.add(
            _viaSlotOffset(
              trackLayout.virtualSlotAfter(station),
              size.width,
              columns,
              rowLayout,
            ),
          );
        }
      }
      final path = _roundedRoutePath(_addTurnaroundPoints(points, size.width));
      canvas.drawPath(path, underlayPaint);
      routePaint.color = segmentColors[firstSegment];
      canvas.drawPath(path, routePaint);
      firstSegment = lastSegment + 1;
    }
  }

  List<Offset> _addTurnaroundPoints(List<Offset> stations, double width) {
    const turnPadding = 12.0;
    final points = <Offset>[stations.first];
    for (var index = 1; index < stations.length; index++) {
      final start = stations[index - 1];
      final end = stations[index];
      if ((start.dy - end.dy).abs() >= 1) {
        final turnX = start.dx < width / 2 ? turnPadding : width - turnPadding;
        points
          ..add(Offset(turnX, start.dy))
          ..add(Offset(turnX, end.dy));
      }
      points.add(end);
    }
    return points;
  }

  Path _roundedRoutePath(List<Offset> points) {
    const radius = 14.0;
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (var index = 1; index < points.length - 1; index++) {
      final previous = points[index - 1];
      final current = points[index];
      final next = points[index + 1];
      final incoming = current - previous;
      final outgoing = next - current;
      final incomingLength = incoming.distance;
      final outgoingLength = outgoing.distance;
      if (incomingLength == 0 || outgoingLength == 0) continue;
      final cornerRadius = math.min(
        radius,
        math.min(incomingLength, outgoingLength) / 2,
      );
      final before = current - incoming / incomingLength * cornerRadius;
      final after = current + outgoing / outgoingLength * cornerRadius;
      path
        ..lineTo(before.dx, before.dy)
        ..quadraticBezierTo(current.dx, current.dy, after.dx, after.dy);
    }
    path.lineTo(points.last.dx, points.last.dy);
    return path;
  }

  @override
  bool shouldRepaint(covariant _ViaRoutePainter oldDelegate) =>
      oldDelegate.rowLayout != rowLayout ||
      oldDelegate.stationCount != stationCount ||
      oldDelegate.columns != columns ||
      oldDelegate.trackUnderlayColor != trackUnderlayColor ||
      !_sameInts(
        oldDelegate.trackLayout.stationSlots,
        trackLayout.stationSlots,
      ) ||
      !_sameInts(oldDelegate.routeSectionIds, routeSectionIds) ||
      !_sameColors(oldDelegate.segmentColors, segmentColors);

  bool _sameInts(List<int> first, List<int> second) {
    if (first.length != second.length) return false;
    for (var index = 0; index < first.length; index++) {
      if (first[index] != second[index]) return false;
    }
    return true;
  }

  bool _sameColors(List<Color> first, List<Color> second) {
    if (first.length != second.length) return false;
    for (var index = 0; index < first.length; index++) {
      if (first[index] != second[index]) return false;
    }
    return true;
  }
}

/// 行尾线路卡需要额外空间时插入虚拟站距，并推动后续线路整体后移。
class _ViaTrackLayout {
  const _ViaTrackLayout({
    required this.stationSlots,
    required this.virtualSlotsAfter,
  });

  factory _ViaTrackLayout.build({
    required int stationCount,
    required List<int> routeSectionIds,
    required int columns,
  }) {
    final virtualSlotsAfter = <int>{};
    var priorVirtualSlots = 0;
    var firstSegment = 0;
    while (firstSegment < routeSectionIds.length) {
      var lastSegment = firstSegment;
      while (lastSegment + 1 < routeSectionIds.length &&
          routeSectionIds[lastSegment + 1] == routeSectionIds[firstSegment]) {
        lastSegment++;
      }
      final mappedFirstSlot = firstSegment + priorVirtualSlots;
      if (lastSegment == firstSegment &&
          firstSegment + 1 < stationCount &&
          mappedFirstSlot % columns == columns - 1) {
        virtualSlotsAfter.add(firstSegment);
        priorVirtualSlots++;
      }
      firstSegment = lastSegment + 1;
    }

    final stationSlots = List<int>.filled(stationCount, 0);
    var offset = 0;
    for (var station = 0; station < stationCount; station++) {
      stationSlots[station] = station + offset;
      if (virtualSlotsAfter.contains(station)) offset++;
    }
    return _ViaTrackLayout(
      stationSlots: List.unmodifiable(stationSlots),
      virtualSlotsAfter: Set.unmodifiable(virtualSlotsAfter),
    );
  }

  final List<int> stationSlots;
  final Set<int> virtualSlotsAfter;

  int get slotCount => stationSlots.length + virtualSlotsAfter.length;

  bool hasVirtualAfter(int stationIndex) =>
      virtualSlotsAfter.contains(stationIndex);

  int virtualSlotAfter(int stationIndex) => stationSlots[stationIndex] + 1;
}

/// 每行的纵向布局：有线路标签的行保留标签上方的空间，没有标签的行可以压扁。
class _ViaRowLayout {
  const _ViaRowLayout({
    required this.inset,
    required this.heights,
    required this.trackOffsets,
  });

  factory _ViaRowLayout.build({
    required int rowCount,
    required Set<int> labelRows,
    required double labelRowHeight,
    required double compactRowHeight,
  }) {
    final heights = List<double>.filled(rowCount, compactRowHeight);
    final trackOffsets = List<double>.filled(rowCount, 14.0);
    for (final row in labelRows) {
      if (row < 0 || row >= rowCount) continue;
      heights[row] = labelRowHeight;
      trackOffsets[row] = 34.0;
    }
    return _ViaRowLayout(
      inset: _diagramTopInset,
      heights: List.unmodifiable(heights),
      trackOffsets: List.unmodifiable(trackOffsets),
    );
  }

  final double inset;
  final List<double> heights;
  final List<double> trackOffsets;

  double top(int row) {
    var y = inset;
    final end = row < heights.length ? row : heights.length;
    for (var index = 0; index < end; index++) {
      y += heights[index];
    }
    return y;
  }

  double trackY(int row) => top(row) + trackOffsets[row];

  double get totalHeight => top(heights.length);

  @override
  bool operator ==(Object other) =>
      other is _ViaRowLayout &&
      other.inset == inset &&
      _sameDoubles(other.heights, heights) &&
      _sameDoubles(other.trackOffsets, trackOffsets);

  @override
  int get hashCode =>
      Object.hash(inset, Object.hashAll(heights), Object.hashAll(trackOffsets));

  static bool _sameDoubles(List<double> first, List<double> second) {
    if (first.length != second.length) return false;
    for (var index = 0; index < first.length; index++) {
      if (first[index] != second[index]) return false;
    }
    return true;
  }
}

Offset _viaSlotOffset(
  int slot,
  double width,
  int columns,
  _ViaRowLayout rowLayout,
) {
  return Offset(
    _viaSlotX(slot, width, columns),
    rowLayout.trackY(slot ~/ columns),
  );
}

/// 给第一排线路标签留出上移的空间；否则它会一直被钳在画布顶端。
const _diagramTopInset = 8.0;

double _viaSlotX(int slot, double width, int columns) {
  // 左右留白至少半个站名标签宽，边缘站的标签才不用被钳到画布边上，
  // 可以真正居中在圆圈下方。宽屏下原来的 44px 会让标签整体偏 8px 左右。
  final labelWidth = math.min(104.0, width / columns);
  final horizontalPadding = math.min(math.max(44.0, labelWidth / 2), width / 4);
  final step = columns == 1
      ? 0.0
      : (width - horizontalPadding * 2) / (columns - 1);
  final slotInRow = slot % columns;
  final row = slot ~/ columns;
  final actualSlot = row.isEven ? slotInRow : columns - 1 - slotInRow;
  return horizontalPadding + actualSlot * step;
}

class _ViaStationLabel extends StatelessWidget {
  const _ViaStationLabel({
    required this.station,
    required this.mileage,
    required this.alignEnd,
    this.scheduleTime,
    this.onTap,
  });

  final String station;
  final double mileage;
  final bool alignEnd;
  final StationScheduleTime? scheduleTime;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final scheduleTime = this.scheduleTime;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: alignEnd
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.center,
      children: [
        Tooltip(
          message: '查看$station详情',
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(AppRadius.extraSmall),
            child: Text(
              station,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: alignEnd ? TextAlign.end : TextAlign.center,
              style: Theme.of(context).textTheme.titleSmall
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
        ),
        if (scheduleTime != null) ...[
          const SizedBox(height: 2),
          Tooltip(
            message: stationScheduleTimeTooltip(scheduleTime),
            child: Text(
              stationScheduleTimeLabel(scheduleTime),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: alignEnd ? TextAlign.end : TextAlign.center,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: scheduleTime.isStop
                    ? colors.primary
                    : colors.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
        const SizedBox(height: 3),
        Text(
          '${_number(mileage)} km',
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: colors.onSurfaceVariant,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
    return content;
  }
}

class _ViaStationDot extends StatelessWidget {
  const _ViaStationDot({
    required this.leftColor,
    required this.rightColor,
    this.isReversal = false,
    this.isStop = false,
    this.isPass = false,
  });

  static const size = 18.0;

  final Color leftColor;
  final Color rightColor;
  final bool isReversal;
  final bool isStop;
  final bool isPass;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    // 优先级：折返 > 停车 > 通过。折返用实心圆承载图标；停车画外圈加中心点；
    // 通过画明显更小的空心圆，避免整块实心大圆显得笨重。
    final solidReversal = isReversal && leftColor == rightColor;
    final stopMarker = isStop && !isReversal;
    final passing = isPass && !isReversal && !isStop;
    final dot = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: solidReversal ? leftColor : colors.surfaceContainerLowest,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: colors.shadow.withValues(alpha: 0.16),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _ViaStationDotPainter(
                leftColor: leftColor,
                rightColor: rightColor,
                stopMarker: stopMarker,
                passing: passing,
              ),
            ),
          ),
          if (isReversal)
            Icon(
              Icons.u_turn_left_rounded,
              size: 12,
              color: solidReversal
                  ? colors.surfaceContainerLowest
                  : colors.onSurfaceVariant,
            ),
        ],
      ),
    );
    if (isReversal) {
      return Tooltip(message: '折返（换向）站', child: dot);
    }
    if (isStop) {
      return Tooltip(message: '本次行程停靠站', child: dot);
    }
    if (isPass) {
      return Tooltip(message: '本次行程通过站', child: dot);
    }
    return dot;
  }
}

class _ViaStationDotPainter extends CustomPainter {
  const _ViaStationDotPainter({
    required this.leftColor,
    required this.rightColor,
    this.stopMarker = false,
    this.passing = false,
  });

  final Color leftColor;
  final Color rightColor;
  final bool stopMarker;
  final bool passing;

  @override
  void paint(Canvas canvas, Size size) {
    if (stopMarker) {
      _paintStopMarker(canvas, size);
      return;
    }
    if (passing) {
      _paintRing(canvas, size, inset: 4.0, strokeWidth: 2.2);
      return;
    }
    _paintRing(canvas, size, inset: 2.0, strokeWidth: 4.0);
  }

  /// 停站：一圈比原来细的外环，中间加一个小实心点，比整块实心圆轻得多。
  void _paintStopMarker(Canvas canvas, Size size) {
    _paintRing(canvas, size, inset: 1.5, strokeWidth: 2.2);
    final center = Offset(size.width / 2, size.height / 2);
    const radius = 4.0;
    final paint = Paint()..isAntiAlias = true;
    if (leftColor == rightColor) {
      canvas.drawCircle(center, radius, paint..color = leftColor);
      return;
    }
    final rect =
        Offset(center.dx - radius, center.dy - radius) &
        Size(radius * 2, radius * 2);
    canvas.drawArc(rect, math.pi / 2, math.pi, true, paint..color = leftColor);
    canvas.drawArc(
      rect,
      -math.pi / 2,
      math.pi,
      true,
      paint..color = rightColor,
    );
  }

  void _paintRing(
    Canvas canvas,
    Size size, {
    required double inset,
    required double strokeWidth,
  }) {
    final rect =
        Offset(inset, inset) &
        Size(size.width - inset * 2, size.height - inset * 2);
    final paint = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.butt;
    if (leftColor == rightColor) {
      canvas.drawOval(rect, paint..color = leftColor);
      return;
    }
    canvas.drawArc(rect, math.pi / 2, math.pi, false, paint..color = leftColor);
    canvas.drawArc(
      rect,
      -math.pi / 2,
      math.pi,
      false,
      paint..color = rightColor,
    );
  }

  @override
  bool shouldRepaint(covariant _ViaStationDotPainter oldDelegate) =>
      oldDelegate.leftColor != leftColor ||
      oldDelegate.rightColor != rightColor ||
      oldDelegate.stopMarker != stopMarker ||
      oldDelegate.passing != passing;
}

class _MessageState extends StatelessWidget {
  const _MessageState({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 40,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}

String _optionalText(String? value) {
  final text = value?.trim() ?? '';
  return text.isEmpty ? '未记录' : text;
}

/// 简图站名下的时刻行。停站显示到点与停车时间，通过站显示通过时刻，
/// 始发/终到站只显示本次行程用到的发点/到点。
String stationScheduleTimeLabel(StationScheduleTime time) {
  final passTime = time.passTime;
  if (passTime != null) {
    return '${_clock(passTime)} 通过';
  }
  final arrival = time.arrival;
  final departure = time.departure;
  if (arrival != null && departure != null) {
    return '${_clock(arrival)} 停${time.dwellMinutes ?? 0}分';
  }
  if (departure != null) return '发 ${_clock(departure)}';
  if (arrival != null) return '到 ${_clock(arrival)}';
  return '';
}

String stationScheduleTimeTooltip(StationScheduleTime time) {
  final passTime = time.passTime;
  if (passTime != null) {
    return time.estimated
        ? '通过 ${_clock(passTime)}（按匀速模型估算）'
        : '通过 ${_clock(passTime)}';
  }
  final arrival = time.arrival;
  final departure = time.departure;
  if (arrival != null && departure != null) {
    final dwell = time.dwellMinutes ?? 0;
    return '到 ${_clock(arrival)} · 发 ${_clock(departure)}（停车 $dwell 分）';
  }
  if (departure != null) return '发 ${_clock(departure)}';
  if (arrival != null) return '到 ${_clock(arrival)}';
  return '';
}

String _clock(DateTime value) =>
    '${value.hour.toString().padLeft(2, '0')}:'
    '${value.minute.toString().padLeft(2, '0')}';

Future<void> _openRailGoEmu(BuildContext context, String code) async {
  final encoded = Uri.encodeQueryComponent(code);
  final appUri = Uri.parse('railgo://pages/emu/info?emu=$encoded');
  final webUri = Uri.parse('https://railgo.dev/emu/info?emu=$encoded');
  var opened = false;
  if (Platform.isAndroid || Platform.isIOS) {
    try {
      opened = await launchUrl(appUri, mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
  }
  if (!opened) {
    try {
      opened = await launchUrl(webUri, mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
  }
  if (!opened && context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('无法打开 RailGo 链接')));
  }
}

Duration? _duration(TripRecord trip) {
  final arrivalTime = trip.arrivalTime;
  if (arrivalTime == null || arrivalTime.isBefore(trip.departureTime)) {
    return null;
  }
  return arrivalTime.difference(trip.departureTime);
}

String _tripDuration(TripRecord trip) {
  final duration = _duration(trip);
  return duration == null ? '未记录' : _formatDuration(duration);
}

String _formatDate(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-'
    '${value.month.toString().padLeft(2, '0')}-'
    '${value.day.toString().padLeft(2, '0')}';

String _formatDateTime(DateTime value) =>
    '${_formatDate(value)} '
    '${value.hour.toString().padLeft(2, '0')}:'
    '${value.minute.toString().padLeft(2, '0')}:'
    '${value.second.toString().padLeft(2, '0')}';

String _formatMonthDayTime(DateTime value) =>
    '${value.month.toString().padLeft(2, '0')}-'
    '${value.day.toString().padLeft(2, '0')} '
    '${value.hour.toString().padLeft(2, '0')}:'
    '${value.minute.toString().padLeft(2, '0')}';

String _formatDuration(Duration value) {
  final hours = value.inHours;
  final minutes = value.inMinutes.remainder(60);
  if (hours == 0) return '$minutes分';
  return minutes == 0 ? '$hours时' : '$hours时$minutes分';
}

String _number(double value) {
  return value == value.roundToDouble()
      ? value.toInt().toString()
      : value.toStringAsFixed(1);
}
