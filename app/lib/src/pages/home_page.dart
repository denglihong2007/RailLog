import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/widgets/app_dialog.dart';
import 'package:raillog/src/models/dashboard_achievement.dart';
import 'package:raillog/src/models/dashboard_trip_entry.dart';
import 'package:raillog/src/models/dashboard_unlock_entry.dart';
import 'package:raillog/src/models/partner_advertisement.dart';
import 'package:raillog/src/models/public_user_dashboard.dart';
import 'package:raillog/src/models/railway_bureau.dart';
import 'package:raillog/src/models/seat_statistics.dart';
import 'package:raillog/src/models/trip_dashboard_stats.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/pages/all_trips_page.dart';
import 'package:raillog/src/pages/achievements_page.dart';
import 'package:raillog/src/pages/achievement_requirements_page.dart';
import 'package:raillog/src/pages/achievement_unlock_trips_page.dart';
import 'package:raillog/src/pages/auth_page.dart';
import 'package:raillog/src/pages/dashboard_unlocks_page.dart';
import 'package:raillog/src/pages/seat_statistics_page.dart';
import 'package:raillog/src/pages/notifications_page.dart';
import 'package:raillog/src/pages/partner_applications_page.dart';
import 'package:raillog/src/pages/search_page.dart';
import 'package:raillog/src/pages/statistics_page.dart';
import 'package:raillog/src/pages/travel_guide_page.dart';
import 'package:raillog/src/pages/trip_record_details_page.dart';
import 'package:raillog/src/pages/trip_chart_page.dart';
import 'package:raillog/src/pages/trip_map_page.dart';
import 'package:raillog/src/services/cloud_sync_service.dart';
import 'package:raillog/src/services/db_helper.dart';
import 'package:raillog/src/services/achievement_service.dart';
import 'package:raillog/src/services/entity_review_navigation.dart';
import 'package:raillog/src/services/entity_review_service.dart';
import 'package:raillog/src/services/notification_service.dart';
import 'package:raillog/src/pages/entity_detail_page.dart';
import 'package:raillog/src/services/partner_application_service.dart';
import 'package:raillog/src/services/public_user_service.dart';
import 'package:raillog/src/services/route_service.dart';
import 'package:raillog/src/services/session_service.dart';
import 'package:raillog/src/services/train_service.dart';
import 'package:raillog/src/services/trip_map_service.dart';
import 'package:raillog/src/widgets/app_card.dart';
import 'package:raillog/src/widgets/app_status_view.dart';
import 'package:raillog/src/widgets/dashboard_achievement_card.dart';
import 'package:raillog/src/widgets/entity_review_card.dart';
import 'package:raillog/src/widgets/floating_top_bar.dart';
import 'package:raillog/src/widgets/map_sheet_layout.dart';
import 'package:raillog/src/widgets/motion/m3_motion.dart';
import 'package:raillog/src/widgets/public_owner_info.dart';
import 'package:raillog/src/widgets/trip_map_background.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

const _dashboardPreviewLimit = 6;

/// 手机地图面板与宽屏分栏的切换宽度，与「地图详情」各页保持一致。
const _homeCompactBreakpoint = AppLayout.compactBreakpoint;

/// 网格里一张卡的最小可读宽度。足迹卡取 150：360dp 的手机页宽 311，正好排
/// 两列；再往上一点点，最常见的手机就会掉回单列。成就卡还要放徽章、标题、
/// 说明和底栏，因此下限高得多。
const _achievementCardMinWidth = 265.0;
const _metricCardMinWidth = 150.0;
const _metricCardHeight = 60.0;
const _metricCardGap = 4.0;
const _dashboardGridSpacing = 12.0;

/// 概览卡片里的三项累计：一项里最长的是「419 时 29 分」这类数值，约 110 宽，
/// 留出余量取 146；两条竖分隔线各占 16。三项放得下就并排，放不下改三行表格。
const _overviewMetricMinWidth = 146.0;
const _overviewMetricDividerWidth = 16.0;

/// 概览卡片窄到这个宽度，标题行与分隔线的上下留白收紧一档。
const _overviewCardTightBreakpoint = 380.0;

/// 区块标题行放不下全部「图标 + 文字」入口时，收成只有图标的按钮。
const _sectionActionsCompactBreakpoint = AppLayout.twoColumnBreakpoint;

const _travelGuidePreviewLimit = 5;
const _dismissedBannerKey = 'home.dismissedBanner';

class HomePage extends StatefulWidget {
  const HomePage({super.key, this.refreshToken = 0, this.onAddTrip});

  final int refreshToken;

  /// 首次使用时的「添加第一段行程」入口，由主导航切到「添加行程」页。
  final VoidCallback? onAddTrip;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late Future<TripDashboardStats> _statsFuture;
  late Future<List<TripRecord>> _mapTripsFuture;
  late Future<PartnerAdvertisement?> _advertisementFuture;
  Future<List<DashboardAchievement>>? _achievementsFuture;
  TripDashboardStats? _lastStats;
  bool _isResetting = false;
  bool _wideMapCollapsed = false;
  int _unreadNotifications = 0;
  bool _advertisementVisible = false;

  /// 主页只展示出行指南的少量预览，完整列表在 [TravelGuidePage]。
  final List<EntityReview> _travelGuidePreview = [];
  bool _travelGuideLoading = false;
  Object? _travelGuideError;
  int _travelGuideRequestId = 0;

  @override
  void initState() {
    super.initState();
    _statsFuture = DbHelper.instance.getDashboardStats();
    _mapTripsFuture = DbHelper.instance.getAllTrips();
    _advertisementFuture = _loadAdvertisement();
    if (SessionService.instance.isSignedIn) {
      _achievementsFuture = AchievementService.fetchCurrent();
      _loadTravelGuidePreview();
      _loadUnreadNotifications();
    }
  }

  void _setAdvertisementVisible(bool visible) {
    if (_advertisementVisible == visible) return;
    setState(() => _advertisementVisible = visible);
  }

  Future<void> _loadUnreadNotifications() async {
    if (!SessionService.instance.isSignedIn) {
      if (mounted && _unreadNotifications != 0) {
        setState(() => _unreadNotifications = 0);
      }
      return;
    }
    try {
      final count = await NotificationService.fetchUnreadCount();
      if (mounted) setState(() => _unreadNotifications = count);
    } catch (_) {
      // 角标读取失败不影响主页其它内容。
    }
  }

  Future<void> _openNotifications() async {
    await Navigator.of(context)
        .push(m3PageRoute(builder: (_) => const NotificationsPage()));
    if (mounted) await _loadUnreadNotifications();
  }

  @override
  void didUpdateWidget(covariant HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.refreshToken != oldWidget.refreshToken) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _refresh();
      });
    }
  }

  Future<PartnerAdvertisement?> _loadAdvertisement() async {
    try {
      return await PartnerApplicationService.fetchAdvertisement();
    } catch (_) {
      return null;
    }
  }

  /// 取首页「出行指南」的混排预览（热门 + 相关），只留前几条。
  Future<void> _loadTravelGuidePreview() async {
    final requestId = ++_travelGuideRequestId;
    if (!SessionService.instance.isSignedIn) {
      setState(() {
        _travelGuidePreview.clear();
        _travelGuideLoading = false;
        _travelGuideError = null;
      });
      return;
    }
    setState(() {
      _travelGuideLoading = true;
      _travelGuideError = null;
    });
    try {
      final page = await EntityReviewService.fetchHomeTravelGuide();
      if (!mounted || requestId != _travelGuideRequestId) return;
      setState(() {
        _travelGuidePreview
          ..clear()
          ..addAll(page.take(_travelGuidePreviewLimit));
        _travelGuideLoading = false;
      });
    } catch (error) {
      if (!mounted || requestId != _travelGuideRequestId) return;
      setState(() {
        _travelGuideError = error;
        _travelGuideLoading = false;
      });
    }
  }

  /// 只替换被回应的那一条，不重拉列表。回应接口不返回新状态，本地按后端的
  /// 「每人每条评价至多一个表情」规则推算；列表长度不变，滚动位置也就不会跳。
  void _updateTravelGuideReactions(
    int reviewId,
    List<EntityReviewReaction> reactions,
  ) {
    final index = _travelGuidePreview.indexWhere(
      (review) => review.id == reviewId,
    );
    if (index < 0) return;
    setState(() {
      _travelGuidePreview[index] = _travelGuidePreview[index].withReactions(
        reactions,
      );
    });
  }

  /// 地图弹窗里点自己的行程：打开本地详情页，自己可以编辑/删除。
  Future<bool?> _openTripFromMap(BuildContext context, TripMapTripRef trip) {
    final tripId = trip.tripId;
    if (tripId == null) return Future.value(null);
    return Navigator.of(context).push<bool>(
      m3PageRoute(builder: (_) => TripRecordDetailsPage(tripId: tripId)),
    );
  }

  Future<void> _refresh() async {
    final statsFuture = DbHelper.instance.getDashboardStats();
    final mapTripsFuture = DbHelper.instance.getAllTrips();
    final advertisementFuture = _loadAdvertisement();
    final signedIn = SessionService.instance.isSignedIn;
    final achievementsFuture = signedIn
        ? AchievementService.fetchCurrent()
        : null;
    setState(() {
      _statsFuture = statsFuture;
      _mapTripsFuture = mapTripsFuture;
      _advertisementFuture = advertisementFuture;
      _achievementsFuture = achievementsFuture;
    });
    final travelGuideFuture = signedIn
        ? _loadTravelGuidePreview()
        : Future<void>.value();
    await statsFuture;
    try {
      await mapTripsFuture;
    } catch (_) {
      // 地图区域自己会显示读取失败，主页其它内容不受影响。
    }
    await advertisementFuture;
    if (achievementsFuture != null) {
      try {
        await achievementsFuture;
      } catch (_) {
        // The achievement section renders its own offline state.
      }
    }
    await travelGuideFuture;
    if (signedIn) await _loadUnreadNotifications();
  }

  Future<void> _confirmResetDatabase() async {
    final signedIn = SessionService.instance.isSignedIn;
    final confirmed = await showAppConfirmDialog(
      context,
      title: '重置本地数据库？',
      content: Text(
        signedIn
            ? '将删除并重建本机数据库，本机缓存的行程与设置都会被清空。'
                  '已同步到云端的行程会在重置后自动拉回；'
                  '标记为仅本地、或从未同步的行程会永久丢失，无法恢复。'
            : '将删除并重建本机数据库，本机上的全部行程与设置都会被清空，'
                  '此操作无法撤销。未同步到云端的行程会永久丢失。',
      ),
      confirmLabel: '重置',
      destructive: true,
    );
    if (confirmed != true || !mounted) return;
    await _resetLocalDatabase();
  }

  /// 读取失败时，「重置数据库」不再和「重试」并排出现，而是收进这个高级入口。
  Future<void> _showAdvancedRecoveryOptions() async {
    final colors = Theme.of(context).colorScheme;
    final shouldReset = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('高级选项'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('重试后仍无法读取数据时，可以重置本地数据库。'),
            const SizedBox(height: 8),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.settings_backup_restore, color: colors.error),
              title: Text('重置本地数据库', style: TextStyle(color: colors.error)),
              subtitle: const Text('清空本机缓存与设置'),
              onTap: () => Navigator.of(dialogContext).pop(true),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    if (shouldReset == true && mounted) await _confirmResetDatabase();
  }

  Future<void> _resetLocalDatabase() async {
    setState(() => _isResetting = true);
    try {
      await DbHelper.instance.resetDatabase();
      // The auth token lives in the same database, so re-seed it before syncing.
      // Without this the user is signed out, and the trips pulled back down carry
      // an owner_user_id that `getAllTrips` filters out while signed out.
      await SessionService.instance.persistCurrentSession();
      var restored = false;
      if (SessionService.instance.isSignedIn) {
        try {
          await CloudSyncService.instance.sync();
          restored = true;
        } on SessionException {
          // Offline or server-side failure: the trips come back on the next sync.
        }
      }
      if (!mounted) return;
      _lastStats = null;
      try {
        await _refresh();
      } catch (_) {
        // Keep the reset result; `_refresh` re-raises its own stats failure.
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(restored ? '本地数据库已重置，已从云端同步' : '本地数据库已重置')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('重置本地数据库失败：$error')));
    } finally {
      if (mounted) setState(() => _isResetting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<TripDashboardStats>(
      future: _statsFuture,
      initialData: _lastStats,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _HomeStatus(
            icon: Icons.error_outline,
            message: '读取本地行程失败',
            hint: '可能有其他程序正在占用数据库，请稍后重试。',
            actionLabel: '重试',
            onAction: _refresh,
            onAdvancedAction: _showAdvancedRecoveryOptions,
            isBusy: _isResetting,
          );
        }
        if (!snapshot.hasData) {
          return const _HomeStatus(isLoading: true, message: '正在汇总行程数据');
        }

        final stats = snapshot.data!;
        _lastStats = stats;
        final signedIn = SessionService.instance.isSignedIn;
        final isFirstRun = stats.tripCount == 0;
        return LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth >= _homeCompactBreakpoint) {
              return _buildWideSplit(
                context,
                constraints,
                stats,
                signedIn,
                isFirstRun,
              );
            }
            return _buildMapFirst(
              context,
              constraints,
              stats,
              signedIn,
              isFirstRun,
            );
          },
        );
      },
    );
  }

  void _toggleWideMap() {
    setState(() => _wideMapCollapsed = !_wideMapCollapsed);
  }

  /// 宽屏主页：看板占主要宽度，右侧整块地图；不设顶栏。
  Widget _buildWideSplit(
    BuildContext context,
    BoxConstraints constraints,
    TripDashboardStats stats,
    bool signedIn,
    bool isFirstRun,
  ) {
    final colors = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final infoWidth = constraints.maxWidth * 0.6;
    Widget buildContent({required double extraBottom}) => RefreshIndicator(
      onRefresh: _refresh,
      child: _HomeDashboard(
        stats: stats,
        signedIn: signedIn,
        isFirstRun: isFirstRun,
        achievementsFuture: _achievementsFuture,
        travelGuidePreview: _travelGuidePreview,
        travelGuideLoading: _travelGuideLoading,
        travelGuideError: _travelGuideError,
        advertisementFuture: _advertisementFuture,
        showAdvertisement: true,
        onRefresh: _refresh,
        onAddTrip: widget.onAddTrip,
        onRetryTravelGuide: _loadTravelGuidePreview,
        onOpenTravelGuide: _openTravelGuide,
        onReactionsChanged: _updateTravelGuideReactions,
        openMapTrip: _openTripFromMap,
        onOpenNotifications: signedIn ? _openNotifications : null,
        unreadNotifications: signedIn ? _unreadNotifications : 0,
        showMapAction: false,
        onOpenSearch: _openSearch,
        onOpenStatistics: _openStatistics,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          16,
          20,
          16,
          32 + bottomInset + extraBottom,
        ),
      ),
    );
    if (_wideMapCollapsed) {
      return Stack(
        fit: StackFit.expand,
        children: [
          buildContent(extraBottom: 56),
          Positioned(
            right: 16,
            bottom: 16 + bottomInset,
            child: FloatingPillButton(
              icon: Icons.keyboard_double_arrow_left,
              tooltip: '展开地图',
              onPressed: _toggleWideMap,
            ),
          ),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(width: infoWidth, child: buildContent(extraBottom: 0)),
        VerticalDivider(width: 1, thickness: 1, color: colors.outlineVariant),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              isFirstRun
                  ? _HomeMapEmpty(onAddTrip: widget.onAddTrip, bottomPadding: 0)
                  : TripMapBackground(
                      tripsFuture: _mapTripsFuture,
                      fitPadding: const [48, 48, 48, 48],
                      onOpenTrip: _openTripFromMap,
                      onChanged: _refresh,
                    ),
              Positioned(
                top: kFloatingTopBarTop,
                left: 12,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: kFloatingTopBarGap,
                  children: [
                    if (!isFirstRun && stats.allTrips.isNotEmpty)
                      FloatingPillButton(
                        icon: Icons.fullscreen,
                        tooltip: '全屏地图',
                        onPressed: _openFullMap,
                      ),
                    FloatingPillButton(
                      icon: Icons.keyboard_double_arrow_right,
                      tooltip: '收起地图',
                      onPressed: _toggleWideMap,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 手机上的主页：整屏地图，向上拖动底部面板才看到看板数据。
  Widget _buildMapFirst(
    BuildContext context,
    BoxConstraints constraints,
    TripDashboardStats stats,
    bool signedIn,
    bool isFirstRun,
  ) {
    final colors = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final headerExtent = _homeSheetHeaderExtent(context);
    final collapsedExtent = headerExtent + bottomInset + 40;
    final minSize = (collapsedExtent / constraints.maxHeight)
        .clamp(0.18, 0.5)
        .toDouble();
    final topClearance = _advertisementVisible
        ? kFloatingTopBarBannerClearance
        : floatingTopBarClearance(context);
    final maxSheetHeight = constraints.maxHeight > topClearance
        ? constraints.maxHeight - topClearance
        : 0.0;
    final maxSize = (maxSheetHeight / constraints.maxHeight)
        .clamp(minSize, kMapSheetMaxSize)
        .toDouble();

    return MapSheetLayout(
      map: isFirstRun
          ? _HomeMapEmpty(
              onAddTrip: widget.onAddTrip,
              bottomPadding: collapsedExtent,
            )
          : TripMapBackground(
              tripsFuture: _mapTripsFuture,
              fitPadding: [
                (floatingTopBarClearance(context) + 8).round(),
                collapsedExtent.round() + 8,
                48,
                48,
              ],
              onOpenTrip: _openTripFromMap,
              onChanged: _refresh,
            ),
      overlays: [
        Positioned(
          top: kFloatingTopBarTop,
          right: 12,
          child: _HomeMapActions(
            unreadNotifications: signedIn ? _unreadNotifications : 0,
            onNotifications: signedIn ? _openNotifications : null,
            canOpenTrips: stats.allTrips.isNotEmpty,
            onAllTrips: () => _openAllTrips(stats),
            onTrend: () => _openTrend(stats),
            onSearch: _openSearch,
            onStatistics: _openStatistics,
          ),
        ),
        if (!isFirstRun && stats.allTrips.isNotEmpty)
          Positioned(
            top: kFloatingTopBarTop,
            left: 12,
            child: FloatingPillButton(
              icon: Icons.fullscreen,
              tooltip: '全屏地图',
              onPressed: _openFullMap,
            ),
          ),
        if (!isFirstRun)
          Positioned(
            top:
                kFloatingTopBarTop +
                kFloatingTopBarHeight +
                kFloatingTopBarGap,
            left: 12,
            right: 12,
            child: _PartnerAdvertisementLoader(
              future: _advertisementFuture,
              padding: EdgeInsets.zero,
              floating: true,
              onVisibilityChanged: _setAdvertisementVisible,
            ),
          ),
      ],
      initialSize: minSize,
      minSize: minSize,
      maxSize: maxSize,
      snapSizes: [minSize, maxSize],
      builder: (context, controller) => _HomeDashboard(
        stats: stats,
        signedIn: signedIn,
        isFirstRun: isFirstRun,
        achievementsFuture: _achievementsFuture,
        travelGuidePreview: _travelGuidePreview,
        travelGuideLoading: _travelGuideLoading,
        travelGuideError: _travelGuideError,
        advertisementFuture: _advertisementFuture,
        showAdvertisement: false,
        onRefresh: _refresh,
        onAddTrip: widget.onAddTrip,
        onRetryTravelGuide: _loadTravelGuidePreview,
        onOpenTravelGuide: _openTravelGuide,
        onReactionsChanged: _updateTravelGuideReactions,
        openMapTrip: _openTripFromMap,
        onOpenNotifications: null,
        unreadNotifications: 0,
        showMapAction: false,
        showOverview: false,
        scrollController: controller,
        physics: const ClampingScrollPhysics(),
        padding: EdgeInsets.fromLTRB(16, 8, 16, 32 + bottomInset),
        leadingSlivers: [
          SliverPersistentHeader(
            pinned: true,
            delegate: MapSheetHandleDelegate(background: colors.surface),
          ),
          if (!isFirstRun)
            SliverPersistentHeader(
              pinned: false,
              delegate: _HomeSheetHeaderDelegate(
                tripCount: stats.tripCount,
                mileage: _km(stats.totalMileage),
                duration: _duration(stats.totalDuration),
                cost: _money(stats.totalCost),
                maxMileage: stats.tripCount == 0 ? null : _km(stats.maxMileage),
                maxDuration: stats.tripCount == 0
                    ? null
                    : _duration(stats.maxDuration),
                maxCost: stats.tripCount == 0 ? null : _money(stats.maxCost),
                dateRange: stats.firstRecordAt == null
                    ? '暂无记录'
                    : '从 ${_formatDate(stats.firstRecordAt!)} '
                          '至 ${_formatDate(stats.lastRecordAt!)}',
                background: colors.surface,
                extent: headerExtent - kMapSheetHandleExtent,
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _openAllTrips(TripDashboardStats stats) async {
    final changed = await Navigator.of(context).push<bool>(
      m3PageRoute(
        builder: (_) => AllTripsPage(
          trips: stats.allTrips,
          enableSelection: true,
          enableGrouping: true,
        ),
      ),
    );
    if (changed == true && mounted) await _refresh();
  }

  Future<void> _openTrend(TripDashboardStats stats) async {
    await Navigator.of(context).push<void>(
      m3PageRoute(builder: (_) => TripChartPage(trips: stats.allTrips)),
    );
  }

  Future<void> _openFullMap() async {
    await Navigator.of(context).push<void>(
      m3PageRoute(
        builder: (_) => TripMapPage(openTrip: _openTripFromMap),
      ),
    );
  }

  Future<void> _openSearch() async {
    await Navigator.of(context)
        .push<void>(m3PageRoute(builder: (_) => const SearchPage()));
  }

  Future<void> _openStatistics() async {
    await Navigator.of(context)
        .push<void>(m3PageRoute(builder: (_) => const StatisticsPage()));
  }

  Future<void> _openTravelGuide() async {
    await Navigator.of(context)
        .push<void>(m3PageRoute(builder: (_) => const TravelGuidePage()));
    if (!mounted) return;
    await _loadTravelGuidePreview();
  }
}

const _homeSheetHeaderBaseExtent = 148.0;

/// 折叠摘要的固定高度。系统字体放大时按比例加高，避免卡片内容被裁掉。
double _homeSheetHeaderExtent(BuildContext context) {
  final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.3);
  return _homeSheetHeaderBaseExtent + (scale - 1) * 50;
}

/// 地图右上角的动作栏。横排是为了少遮地图；全屏按钮单独放在左上角。
class _HomeMapActions extends StatelessWidget {
  const _HomeMapActions({
    required this.unreadNotifications,
    required this.onNotifications,
    required this.canOpenTrips,
    required this.onAllTrips,
    required this.onTrend,
    required this.onSearch,
    required this.onStatistics,
  });

  final int unreadNotifications;
  final VoidCallback? onNotifications;
  final bool canOpenTrips;
  final VoidCallback onAllTrips;
  final VoidCallback onTrend;
  final VoidCallback onSearch;
  final VoidCallback onStatistics;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: kFloatingTopBarGap,
      children: [
        FloatingPillButton(
          icon: Icons.search,
          tooltip: '搜索',
          onPressed: onSearch,
        ),
        FloatingPillButton(
          icon: Icons.leaderboard_outlined,
          tooltip: '排行统计',
          onPressed: onStatistics,
        ),
        if (canOpenTrips) ...[
          FloatingPillButton(
            icon: Icons.format_list_bulleted,
            tooltip: '全部行程',
            onPressed: onAllTrips,
          ),
          FloatingPillButton(
            icon: Icons.show_chart,
            tooltip: '里程趋势',
            onPressed: onTrend,
          ),
        ],
        if (onNotifications != null)
          FloatingPillButton(
            icon: Icons.notifications_outlined,
            tooltip: unreadNotifications > 0
                ? '通知（$unreadNotifications 条未读）'
                : '通知',
            badgeCount: unreadNotifications,
            onPressed: onNotifications,
          ),
      ],
    );
  }
}

/// 折叠摘要左侧的累计次数：主色大号数字，底部标注记录跨度。
class _HeaderCount extends StatelessWidget {
  const _HeaderCount({required this.count, required this.dateRange});

  final int count;
  final String dateRange;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final labelStyle = textTheme.labelMedium?.copyWith(
      color: colors.onPrimaryContainer.withValues(alpha: 0.75),
    );
    final dateStyle = textTheme.labelSmall?.copyWith(
      color: colors.onPrimaryContainer.withValues(alpha: 0.7),
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('累计出发', maxLines: 1, style: labelStyle),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: _group('$count'),
                  style: textTheme.displaySmall?.copyWith(
                    color: colors.onPrimaryContainer,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                TextSpan(text: ' 次', style: labelStyle),
              ],
            ),
            maxLines: 1,
          ),
        ),
        const SizedBox(height: 6),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(dateRange, maxLines: 1, style: dateStyle),
        ),
      ],
    );
  }
}

/// 折叠摘要右侧的一行：图标 + 指标名 + 累计值 + 单次之最。
///
/// 三行共用同一套列宽，累计值和单次值分别落在固定列上，竖向对齐。
class _HeaderRow extends StatelessWidget {
  const _HeaderRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.peak,
    required this.peakLabel,
    required this.showPeak,
  });

  final IconData icon;
  final String label;
  final String value;

  /// 没有铁路行程时为 null，此时整块单次不显示。
  final String? peak;
  final String peakLabel;

  /// 表格窄到单次只能缩得很小时，调用方会关掉整块单次。
  final bool showPeak;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final labelStyle = textTheme.labelMedium?.copyWith(
      color: colors.onPrimaryContainer.withValues(alpha: 0.75),
    );
    final valueStyle = textTheme.titleSmall?.copyWith(
      color: colors.onPrimaryContainer,
      fontWeight: FontWeight.w500,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final peakValueStyle = textTheme.labelMedium?.copyWith(
      color: colors.onPrimaryContainer.withValues(alpha: 0.7),
      fontWeight: FontWeight.w500,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final peakValue = peak;
    final showPeakBlock = showPeak && peakValue != null;
    return Semantics(
      label: showPeakBlock
          ? '$label，累计 $value，$peakLabel $peakValue'
          : '$label，累计 $value',
      excludeSemantics: true,
      child: Row(
        children: [
          Icon(
            icon,
            size: 18,
            color: colors.onPrimaryContainer.withValues(alpha: 0.75),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 28,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(label, maxLines: 1, style: labelStyle),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(value, maxLines: 1, style: valueStyle),
            ),
          ),
          if (showPeakBlock) ...[
            const SizedBox(width: 10),
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: peakLabel, style: labelStyle),
                      const TextSpan(text: ' '),
                      TextSpan(text: peakValue, style: peakValueStyle),
                    ],
                  ),
                  maxLines: 1,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 折叠态摘要：左侧强调累计出发次数，右侧三行「图标 + 指标 + 累计 + 单次」。
class _HomeSheetHeaderDelegate extends SliverPersistentHeaderDelegate {
  const _HomeSheetHeaderDelegate({
    required this.tripCount,
    required this.mileage,
    required this.duration,
    required this.cost,
    required this.maxMileage,
    required this.maxDuration,
    required this.maxCost,
    required this.dateRange,
    required this.background,
    required this.extent,
  });

  final int tripCount;
  final String mileage;
  final String duration;
  final String cost;

  /// 没有铁路行程时为 null，显示占位符而不是伪造的 0。
  final String? maxMileage;
  final String? maxDuration;
  final String? maxCost;

  /// 行程记录的时间跨度，没记录时是一句占位。
  final String dateRange;
  final Color background;

  /// 由调用方按系统字体缩放算好，收起态的高度要和它保持一致。
  final double extent;

  @override
  double get minExtent => extent;

  @override
  double get maxExtent => extent;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final colors = Theme.of(context).colorScheme;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Material(
        color: background,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: colors.primaryContainer,
                    borderRadius: BorderRadius.circular(AppRadius.card),
                  ),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      // 放得下单次时表格优先拿够两个数值列的宽度；放不下就
                      // 只留一个数值列，把省下的横向空间还给左侧。
                      const minLeftWidth = 140.0;
                      const dividerSpace = 25.0;
                      const rowFixedWidth = 18.0 + 8 + 28 + 6;
                      const valueGap = 10.0;
                      var widestPeak = 0.0;
                      for (final peak in [maxMileage, maxDuration, maxCost]) {
                        if (peak == null) continue;
                        final width = _peakNaturalWidth(context, peak);
                        if (width > widestPeak) widestPeak = width;
                      }
                      var widestValue = 0.0;
                      for (final value in [mileage, duration, cost]) {
                        final width = _valueNaturalWidth(context, value);
                        if (width > widestValue) widestValue = width;
                      }
                      final contentWidth = constraints.maxWidth - dividerSpace;
                      final tableMax = contentWidth - minLeftWidth;
                      final showTarget =
                          widestPeak * 0.85 * 2 + rowFixedWidth + valueGap;
                      final showPeak = widestPeak > 0 && tableMax >= showTarget;
                      final singleTarget = widestValue + rowFixedWidth;
                      final tableWidth = showPeak
                          ? showTarget
                          : (singleTarget > tableMax ? tableMax : singleTarget);
                      final countWidth = contentWidth - tableWidth;
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            width: countWidth,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: _HeaderCount(
                                count: tripCount,
                                dateRange: dateRange,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Container(
                            width: 1,
                            margin: const EdgeInsets.symmetric(vertical: 2),
                            color: colors.onPrimaryContainer.withValues(
                              alpha: 0.18,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                              children: [
                                _HeaderRow(
                                  icon: Icons.straighten_outlined,
                                  label: '里程',
                                  value: mileage,
                                  peakLabel: '单次',
                                  peak: maxMileage,
                                  showPeak: showPeak,
                                ),
                                _HeaderRow(
                                  icon: Icons.schedule_outlined,
                                  label: '时长',
                                  value: duration,
                                  peakLabel: '单次',
                                  peak: maxDuration,
                                  showPeak: showPeak,
                                ),
                                _HeaderRow(
                                  icon: Icons.account_balance_wallet_outlined,
                                  label: '花费',
                                  value: cost,
                                  peakLabel: '单次',
                                  peak: maxCost,
                                  showPeak: showPeak,
                                ),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 单次块在原字号下的自然宽度，用来判断窄屏上是否还值得显示。
  double _peakNaturalWidth(BuildContext context, String peak) {
    final textTheme = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final painter = TextPainter(
      text: TextSpan(
        children: [
          TextSpan(
            text: '单次',
            style: textTheme.labelMedium?.copyWith(
              color: colors.onPrimaryContainer.withValues(alpha: 0.75),
            ),
          ),
          const TextSpan(text: ' '),
          TextSpan(
            text: peak,
            style: textTheme.labelMedium?.copyWith(
              color: colors.onPrimaryContainer.withValues(alpha: 0.7),
              fontWeight: FontWeight.w500,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    return painter.width;
  }

  /// 累计值在原字号下的自然宽度，用来给表格留出不用缩字的宽度。
  double _valueNaturalWidth(BuildContext context, String value) {
    final textTheme = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final painter = TextPainter(
      text: TextSpan(
        text: value,
        style: textTheme.titleSmall?.copyWith(
          color: colors.onPrimaryContainer,
          fontWeight: FontWeight.w500,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    return painter.width;
  }

  @override
  bool shouldRebuild(covariant _HomeSheetHeaderDelegate oldDelegate) =>
      oldDelegate.tripCount != tripCount ||
      oldDelegate.mileage != mileage ||
      oldDelegate.duration != duration ||
      oldDelegate.cost != cost ||
      oldDelegate.maxMileage != maxMileage ||
      oldDelegate.maxDuration != maxDuration ||
      oldDelegate.maxCost != maxCost ||
      oldDelegate.dateRange != dateRange ||
      oldDelegate.background != background ||
      oldDelegate.extent != extent;
}

/// 主页看板内容。宽屏整页使用，手机端装进底部面板，两者共用同一套区块。
class _HomeDashboard extends StatelessWidget {
  const _HomeDashboard({
    required this.stats,
    required this.signedIn,
    required this.isFirstRun,
    required this.achievementsFuture,
    required this.travelGuidePreview,
    required this.travelGuideLoading,
    required this.travelGuideError,
    required this.advertisementFuture,
    required this.onRefresh,
    required this.onAddTrip,
    required this.onRetryTravelGuide,
    required this.onOpenTravelGuide,
    required this.onReactionsChanged,
    required this.openMapTrip,
    required this.onOpenNotifications,
    required this.unreadNotifications,
    required this.showMapAction,
    required this.padding,
    required this.physics,
    this.onOpenSearch,
    this.onOpenStatistics,
    this.showOverview = true,
    this.showAdvertisement = true,
    this.scrollController,
    this.leadingSlivers = const [],
  });

  final TripDashboardStats stats;
  final bool signedIn;
  final bool isFirstRun;
  final Future<List<DashboardAchievement>>? achievementsFuture;
  final List<EntityReview> travelGuidePreview;
  final bool travelGuideLoading;
  final Object? travelGuideError;
  final Future<PartnerAdvertisement?> advertisementFuture;
  final Future<void> Function() onRefresh;
  final VoidCallback? onAddTrip;
  final Future<void> Function() onRetryTravelGuide;
  final Future<void> Function() onOpenTravelGuide;
  final void Function(int, List<EntityReviewReaction>) onReactionsChanged;
  final TripMapTripOpener? openMapTrip;
  final VoidCallback? onOpenNotifications;
  final int unreadNotifications;
  final bool showMapAction;
  final EdgeInsetsGeometry padding;
  final ScrollPhysics? physics;
  final VoidCallback? onOpenSearch;
  final VoidCallback? onOpenStatistics;

  /// 手机端的折叠面板应在收起态直接露出数据，不再重复一张总览卡。
  final bool showOverview;

  /// 手机端横幅浮在地图上方，不在看板里重复显示。
  final bool showAdvertisement;
  final ScrollController? scrollController;
  final List<Widget> leadingSlivers;

  @override
  Widget build(BuildContext context) {
    return _DashboardScrollView(
      controller: scrollController,
      physics: physics,
      padding: padding,
      leadingSlivers: leadingSlivers,
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            children: [
              if (showAdvertisement && !isFirstRun)
                _PartnerAdvertisementLoader(future: advertisementFuture),
              M3AnimatedVisibility(
                visible: !signedIn,
                child: const Padding(
                  padding: EdgeInsets.only(bottom: 16),
                  child: M3Reveal(child: _SignInBanner()),
                ),
              ),
              if (isFirstRun)
                M3Reveal(child: _FirstRunCard(onAddTrip: onAddTrip))
              else ...[
                if (showOverview) ...[
                  M3Reveal(
                    child: _OverviewSection(
                      stats: stats,
                      onChanged: onRefresh,
                      openMapTrip: openMapTrip,
                      showMapAction: showMapAction,
                      onOpenNotifications: onOpenNotifications,
                      unreadNotifications: unreadNotifications,
                      onOpenSearch: onOpenSearch,
                      onOpenStatistics: onOpenStatistics,
                    ),
                  ),
                  const SizedBox(height: 24),
                ],
                _StatsGrid(stats: stats, onChanged: onRefresh),
                const SizedBox(height: 24),
                if (signedIn) ...[
                  _AchievementsLoader(
                    future: achievementsFuture,
                    signedIn: signedIn,
                    onRetry: onRefresh,
                    onChanged: onRefresh,
                  ),
                  const SizedBox(height: 24),
                  _HomeTravelGuideSection(
                    reviews: travelGuidePreview,
                    loading: travelGuideLoading,
                    error: travelGuideError,
                    onRetry: onRetryTravelGuide,
                    onReactionsChanged: onReactionsChanged,
                    onOpenAll: onOpenTravelGuide,
                  ),
                  const SizedBox(height: 24),
                ],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// 地图模式下还没有行程：把空白地图换成说明和录入入口。
class _HomeMapEmpty extends StatelessWidget {
  const _HomeMapEmpty({
    this.onAddTrip,
    required this.bottomPadding,
    this.title = '还没有铁路行程',
    this.subtitle = '添加第一段行程，地图会点亮你走过的线路。',
  });

  final VoidCallback? onAddTrip;

  /// 底部被收起的面板盖住的高度，居中内容要让出来。
  final double bottomPadding;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return ColoredBox(
      color: colors.surface,
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomPadding),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 76,
                  height: 76,
                  decoration: BoxDecoration(
                    color: colors.primaryContainer,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.route_outlined,
                    size: 36,
                    color: colors.onPrimaryContainer,
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                Text(
                  subtitle,
                  textAlign: TextAlign.center,
                  style: textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                    height: 1.5,
                  ),
                ),
                if (onAddTrip != null) ...[
                  const SizedBox(height: 24),
                  FilledButton.icon(
                    onPressed: onAddTrip,
                    icon: const Icon(Icons.add),
                    label: const Text('添加行程'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PartnerAdvertisementLoader extends StatefulWidget {
  const _PartnerAdvertisementLoader({
    required this.future,
    this.padding = const EdgeInsets.only(bottom: 16),
    this.floating = false,
    this.onVisibilityChanged,
  });

  final Future<PartnerAdvertisement?> future;
  final EdgeInsetsGeometry padding;

  /// 浮在地图等背景上方时加投影，与底部面板区分开。
  final bool floating;

  /// 横幅实际可见性变化时回调，供布局预留顶部空间。
  final ValueChanged<bool>? onVisibilityChanged;

  @override
  State<_PartnerAdvertisementLoader> createState() =>
      _PartnerAdvertisementLoaderState();
}

class _PartnerAdvertisementLoaderState
    extends State<_PartnerAdvertisementLoader> {
  /// 关闭过的那一条横幅的签名。同一广告/公告在下次启动时不再出现。
  String? _dismissedSignature;
  bool _preferencesLoaded = false;

  @override
  void initState() {
    super.initState();
    _loadDismissedSignature();
  }

  Future<void> _loadDismissedSignature() async {
    String? saved;
    try {
      final preferences = await SharedPreferences.getInstance();
      saved = preferences.getString(_dismissedBannerKey);
    } catch (_) {
      // 读取失败就当作没关闭过，不能因此挡住横幅。
    }
    if (!mounted) return;
    setState(() {
      _dismissedSignature = saved;
      _preferencesLoaded = true;
    });
  }

  String _signature(PartnerAdvertisement advertisement) =>
      '${advertisement.isAnnouncement ? 'announcement' : 'partner'}:'
      '${advertisement.partnerId}:${advertisement.text}';

  Future<void> _dismiss(PartnerAdvertisement advertisement) async {
    final signature = _signature(advertisement);
    setState(() => _dismissedSignature = signature);
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(_dismissedBannerKey, signature);
    } catch (_) {
      // 只影响下次启动是否重现，忽略即可。
    }
  }

  bool? _lastReportedVisible;

  void _reportVisibility(bool visible) {
    if (widget.onVisibilityChanged == null) return;
    if (_lastReportedVisible == visible) return;
    _lastReportedVisible = visible;
    // FutureBuilder 在 build 中得知结果，回调不能同步触发父组件 setState。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.onVisibilityChanged?.call(_lastReportedVisible ?? visible);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_preferencesLoaded) {
      _reportVisibility(false);
      return const SizedBox.shrink();
    }
    return FutureBuilder<PartnerAdvertisement?>(
      future: widget.future,
      builder: (context, snapshot) {
        final advertisement = snapshot.data;
        final visible =
            advertisement != null &&
            _signature(advertisement) != _dismissedSignature;
        _reportVisibility(visible);
        if (!visible) return const SizedBox.shrink();
        return Padding(
          padding: widget.padding,
          child: M3Reveal(
            child: _PartnerAdvertisementBanner(
              advertisement: advertisement,
              floating: widget.floating,
              onClose: () => _dismiss(advertisement),
            ),
          ),
        );
      },
    );
  }
}

Future<void> _openAnnouncementLink(BuildContext context, String url) async {
  final uri = Uri.tryParse(url);
  var opened = false;
  if (uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty) {
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
  }
  if (!opened && context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('无法打开公告链接')));
  }
}

class _PartnerAdvertisementBanner extends StatelessWidget {
  const _PartnerAdvertisementBanner({
    required this.advertisement,
    required this.onClose,
    this.floating = false,
  });

  final PartnerAdvertisement advertisement;
  final VoidCallback onClose;
  final bool floating;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isAnnouncement = advertisement.isAnnouncement;
    final link = advertisement.url?.trim() ?? '';
    final VoidCallback? onTap = isAnnouncement
        ? (link.isEmpty
            ? null
            : () => _openAnnouncementLink(context, link))
        : () => Navigator.of(context).push(
            m3PageRoute(builder: (_) => const PartnerApplicationsPage()),
          );
    if (floating) {
      final row = Row(
        children: [
          const SizedBox(width: 12),
          Icon(
            isAnnouncement ? Icons.campaign_outlined : Icons.apps_outlined,
            size: 18,
            color: colors.onSurface,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              advertisement.text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurface,
                letterSpacing: 0,
              ),
            ),
          ),
          if (onTap != null)
            Icon(Icons.chevron_right, size: 18, color: colors.onSurfaceVariant),
          const SizedBox(width: 4),
          IconButton(
            onPressed: onClose,
            tooltip: isAnnouncement ? '关闭公告' : '关闭广告',
            icon: const Icon(Icons.close),
            iconSize: 18,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(
              width: kFloatingTopBarHeight,
              height: kFloatingTopBarHeight,
            ),
            style: IconButton.styleFrom(
              foregroundColor: colors.onSurfaceVariant,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
        ],
      );
      return Material(
        color: theme.scaffoldBackgroundColor,
        elevation: 6,
        shadowColor: colors.shadow.withValues(alpha: 0.32),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(12)),
        ),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          height: kFloatingTopBarHeight,
          child: onTap == null ? row : InkWell(onTap: onTap, child: row),
        ),
      );
    }
    final content = Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: colors.secondaryContainer,
              borderRadius: BorderRadius.circular(AppRadius.small),
            ),
            child: Icon(
              isAnnouncement ? Icons.campaign_outlined : Icons.apps_outlined,
              size: 20,
              color: colors.onSecondaryContainer,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  isAnnouncement ? '系统公告' : '合作应用',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: colors.primary,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  advertisement.text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                    letterSpacing: 0,
                  ),
                ),
              ],
            ),
          ),
          if (onTap != null) ...[
            const SizedBox(width: 6),
            Icon(Icons.chevron_right, size: 18, color: colors.onSurfaceVariant),
          ],
        ],
      ),
    );
    return AppCard.filled(
      color: colors.surfaceContainer,
      padding: EdgeInsets.zero,
      child: Row(
        children: [
          Expanded(
            child: onTap == null
                ? content
                : InkWell(onTap: onTap, child: content),
          ),
          IconButton(
            onPressed: onClose,
            tooltip: isAnnouncement ? '关闭公告' : '关闭广告',
            icon: const Icon(Icons.close),
            iconSize: 18,
            style: IconButton.styleFrom(
              foregroundColor: colors.onSurfaceVariant,
              backgroundColor: colors.surfaceContainerHighest,
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }
}

/// 打开用户主页与评价/排行榜/行程详情里的作者入口共用，统一走 M3 页面过渡。
Future<void> openPublicUserPage(BuildContext context, String userId) =>
    Navigator.of(context).push<void>(
      m3PageRoute(builder: (_) => PublicUserPage(userId: userId)),
    );

class PublicUserPage extends StatefulWidget {
  const PublicUserPage({super.key, required this.userId});

  final String userId;

  @override
  State<PublicUserPage> createState() => _PublicUserPageState();
}

class _PublicUserPageState extends State<PublicUserPage> {
  late Future<PublicUserDashboard> _dashboardFuture;
  Future<List<TripRecord>>? _mapTripsFuture;
  bool _wideMapCollapsed = false;

  @override
  void initState() {
    super.initState();
    _dashboardFuture = _fetchDashboard();
  }

  Future<PublicUserDashboard> _fetchDashboard({
    bool forceRefresh = false,
  }) async {
    final dashboard = await PublicUserService.fetch(
      widget.userId,
      forceRefresh: forceRefresh,
    );
    _mapTripsFuture = Future.value(dashboard.trips);
    return dashboard;
  }

  Future<void> _refresh() async {
    final future = _fetchDashboard(forceRefresh: true);
    setState(() => _dashboardFuture = future);
    await future;
  }

  /// 地图弹窗里点 TA 的行程：只读的公开详情，不能编辑/删除。
  Future<bool?> _openTripFromMap(BuildContext context, TripMapTripRef trip) {
    final ticketId = trip.ticketId;
    if (ticketId == null) return Future.value(null);
    return Navigator.of(context).push<bool>(
      m3PageRoute(
        builder: (_) => TripRecordDetailsPage.public(ticketId: ticketId),
      ),
    );
  }

  Future<void> _openFullMap(PublicUserDashboard dashboard) async {
    await Navigator.of(context).push<void>(
      m3PageRoute(
        builder: (_) => TripMapPage(
          trips: dashboard.trips,
          openTrip: _openTripFromMap,
        ),
      ),
    );
  }

  void _toggleWideMap() {
    setState(() => _wideMapCollapsed = !_wideMapCollapsed);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<PublicUserDashboard>(
      future: _dashboardFuture,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Scaffold(
            appBar: AppBar(title: const Text('用户主页')),
            body: _HomeStatus(
              icon: Icons.error_outline,
              message: '读取用户主页失败',
              actionLabel: '重试',
              onAction: _refresh,
            ),
          );
        }
        if (!snapshot.hasData) {
          return Scaffold(
            appBar: AppBar(title: const Text('用户主页')),
            body: const _HomeStatus(isLoading: true, message: '正在加载用户主页'),
          );
        }

        final dashboard = snapshot.data!;
        Future<bool?> openTrip(
          BuildContext context,
          DashboardTripEntry entry,
        ) => _openTrip(context, dashboard, entry);
        return Scaffold(
          body: SafeArea(
            bottom: false,
            child: LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.maxWidth >= _homeCompactBreakpoint) {
                  return _buildWideLayout(
                    context,
                    constraints,
                    dashboard,
                    openTrip,
                  );
                }
                return _buildCompactLayout(
                  context,
                  constraints,
                  dashboard,
                  openTrip,
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _buildCompactLayout(
    BuildContext context,
    BoxConstraints constraints,
    PublicUserDashboard dashboard,
    TripEntryOpener openTrip,
  ) {
    final colors = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final stats = dashboard.stats;
    final isEmpty = stats.tripCount == 0;
    final headerExtent = _homeSheetHeaderExtent(context);
    final collapsedExtent = headerExtent + bottomInset + 40;
    final minSize = (collapsedExtent / constraints.maxHeight)
        .clamp(0.18, 0.5)
        .toDouble();
    final wrapsOwnerGroup =
        !isEmpty && constraints.maxWidth < kFloatingTopBarTwoRowBreakpoint;
    final topClearance = floatingTopBarClearance(
      context,
      rows: wrapsOwnerGroup ? 2 : 1,
    );
    final maxSheetHeight = constraints.maxHeight > topClearance
        ? constraints.maxHeight - topClearance
        : 0.0;
    final maxSize = (maxSheetHeight / constraints.maxHeight)
        .clamp(minSize, kMapSheetMaxSize)
        .toDouble();
    return MapSheetLayout(
      map: isEmpty
          ? _HomeMapEmpty(
              bottomPadding: collapsedExtent,
              title: 'TA 还没有铁路行程',
              subtitle: 'TA 公开的铁路行程会显示在这里。',
            )
          : TripMapBackground(
              tripsFuture: _mapTripsFuture!,
              fitPadding: [
                (topClearance + 8).round(),
                collapsedExtent.round() + 8,
                48,
                48,
              ],
              onOpenTrip: _openTripFromMap,
              onChanged: _refresh,
            ),
      overlays: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: _buildFloatingTopBar(
            context,
            dashboard,
            allowFullscreen: !isEmpty,
            showTripActions: !isEmpty,
            wrapsOwnerGroup: wrapsOwnerGroup,
          ),
        ),
      ],
      initialSize: minSize,
      minSize: minSize,
      maxSize: maxSize,
      snapSizes: [minSize, maxSize],
      builder: (context, controller) => _PublicDashboardBody(
        dashboard: dashboard,
        openTrip: openTrip,
        openMapTrip: _openTripFromMap,
        onRefresh: _refresh,
        includeOwner: false,
        showOverview: false,
        scrollController: controller,
        physics: const ClampingScrollPhysics(),
        padding: EdgeInsets.fromLTRB(16, 8, 16, 32 + bottomInset),
        leadingSlivers: [
          SliverPersistentHeader(
            pinned: true,
            delegate: MapSheetHandleDelegate(background: colors.surface),
          ),
          _buildSummaryHeader(
            context,
            stats,
            colors.surface,
            headerExtent - kMapSheetHandleExtent,
          ),
        ],
      ),
    );
  }

  Widget _buildWideLayout(
    BuildContext context,
    BoxConstraints constraints,
    PublicUserDashboard dashboard,
    TripEntryOpener openTrip,
  ) {
    final colors = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final stats = dashboard.stats;
    final infoWidth = constraints.maxWidth * 0.6;
    final mapCollapsed = _wideMapCollapsed;
    final isEmpty = stats.tripCount == 0;
    final content = SizedBox(
      width: mapCollapsed ? constraints.maxWidth : infoWidth,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppBar(
            primary: false,
            title: const Text('用户主页'),
            actions: [
              IconButton(
                tooltip: mapCollapsed ? '展开地图' : '收起地图',
                onPressed: _toggleWideMap,
                icon: Icon(
                  mapCollapsed
                      ? Icons.keyboard_double_arrow_left
                      : Icons.keyboard_double_arrow_right,
                ),
              ),
              const SizedBox(width: 4),
            ],
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _refresh,
              child: _PublicDashboardBody(
                dashboard: dashboard,
                openTrip: openTrip,
                openMapTrip: _openTripFromMap,
                onRefresh: _refresh,
                includeOwner: true,
                showOverview: true,
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(16, 20, 16, 32 + bottomInset),
              ),
            ),
          ),
        ],
      ),
    );
    if (mapCollapsed) return content;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        content,
        VerticalDivider(width: 1, thickness: 1, color: colors.outlineVariant),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              isEmpty
                  ? const _HomeMapEmpty(
                      bottomPadding: 0,
                      title: 'TA 还没有铁路行程',
                      subtitle: 'TA 公开的铁路行程会显示在这里。',
                    )
                  : TripMapBackground(
                      tripsFuture: _mapTripsFuture!,
                      fitPadding: const [48, 48, 48, 48],
                      onOpenTrip: _openTripFromMap,
                      onChanged: _refresh,
                    ),
              if (!isEmpty)
                Positioned(
                  top: kFloatingTopBarTop,
                  left: 12,
                  child: FloatingPillButton(
                    icon: Icons.fullscreen,
                    tooltip: '全屏地图',
                    onPressed: () => _openFullMap(dashboard),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _openAllTrips(PublicUserDashboard dashboard) async {
    await Navigator.of(context).push<void>(
      m3PageRoute(
        builder: (_) => AllTripsPage(
          trips: dashboard.stats.allTrips,
          openTrip: (context, entry) => _openTrip(context, dashboard, entry),
        ),
      ),
    );
  }

  Future<void> _openTrend(PublicUserDashboard dashboard) async {
    await Navigator.of(context).push<void>(
      m3PageRoute(
        builder: (_) => TripChartPage(
          trips: dashboard.stats.allTrips,
          openTrip: (context, entry) => _openTrip(context, dashboard, entry),
        ),
      ),
    );
  }

  Widget _buildFloatingTopBar(
    BuildContext context,
    PublicUserDashboard dashboard, {
    required bool allowFullscreen,
    required bool showTripActions,
    required bool wrapsOwnerGroup,
  }) {
    final user = dashboard.user;
    final leading = <Widget>[
      FloatingPillButton(
        icon: Icons.arrow_back,
        tooltip: '返回',
        onPressed: () => Navigator.of(context).maybePop(),
      ),
      const SizedBox(width: kFloatingTopBarGap),
      const FloatingTitlePill(title: '用户主页'),
      if (allowFullscreen) ...[
        const SizedBox(width: kFloatingTopBarGap),
        FloatingPillButton(
          icon: Icons.fullscreen,
          tooltip: '全屏地图',
          onPressed: () => _openFullMap(dashboard),
        ),
      ],
    ];
    final ownerGroup = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: kFloatingTopBarGap,
      children: [
        if (showTripActions) ...[
          FloatingPillButton(
            icon: Icons.format_list_bulleted,
            tooltip: '全部行程',
            onPressed: () => _openAllTrips(dashboard),
          ),
          FloatingPillButton(
            icon: Icons.show_chart,
            tooltip: '里程趋势',
            onPressed: () => _openTrend(dashboard),
          ),
        ],
        Flexible(
          child: FloatingOwnerChip(
            name: user.displayName,
            avatarUrl: user.avatarUrl,
            bio: user.bio,
            achievementExperience: user.achievementExperience,
          ),
        ),
      ],
    );
    final content = wrapsOwnerGroup
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: leading),
              const SizedBox(height: kFloatingTopBarGap),
              ownerGroup,
            ],
          )
        : Row(
            children: [
              ...leading,
              const SizedBox(width: kFloatingTopBarGap),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: ownerGroup,
                ),
              ),
            ],
          );
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        12,
        kFloatingTopBarTop,
        12,
        0,
      ),
      child: content,
    );
  }

  SliverPersistentHeader _buildSummaryHeader(
    BuildContext context,
    TripDashboardStats stats,
    Color background,
    double extent,
  ) {
    return SliverPersistentHeader(
      pinned: false,
      delegate: _HomeSheetHeaderDelegate(
        tripCount: stats.tripCount,
        mileage: _km(stats.totalMileage),
        duration: _duration(stats.totalDuration),
        cost: _money(stats.totalCost),
        maxMileage: stats.tripCount == 0 ? null : _km(stats.maxMileage),
        maxDuration: stats.tripCount == 0 ? null : _duration(stats.maxDuration),
        maxCost: stats.tripCount == 0 ? null : _money(stats.maxCost),
        dateRange: stats.firstRecordAt == null
            ? '暂无记录'
            : '从 ${_formatDate(stats.firstRecordAt!)} '
                  '至 ${_formatDate(stats.lastRecordAt!)}',
        background: background,
        extent: extent,
      ),
    );
  }

  Future<bool?> _openTrip(
    BuildContext context,
    PublicUserDashboard dashboard,
    DashboardTripEntry entry,
  ) {
    final ticketId = entry.ticketId;
    if (ticketId == null) return Future.value(false);
    return Navigator.of(context).push<bool>(
      m3PageRoute(
        builder: (_) => TripRecordDetailsPage.public(ticketId: ticketId),
      ),
    );
  }
}

class _PublicDashboardBody extends StatelessWidget {
  const _PublicDashboardBody({
    required this.dashboard,
    required this.openTrip,
    required this.openMapTrip,
    required this.onRefresh,
    required this.includeOwner,
    required this.showOverview,
    this.scrollController,
    this.physics,
    this.padding = EdgeInsets.zero,
    this.leadingSlivers = const [],
  });

  final PublicUserDashboard dashboard;
  final TripEntryOpener openTrip;
  final TripMapTripOpener openMapTrip;
  final Future<void> Function() onRefresh;
  final bool includeOwner;
  final bool showOverview;
  final ScrollController? scrollController;
  final ScrollPhysics? physics;
  final EdgeInsetsGeometry padding;
  final List<Widget> leadingSlivers;

  @override
  Widget build(BuildContext context) {
    final stats = dashboard.stats;
    final user = dashboard.user;
    return _DashboardScrollView(
      controller: scrollController,
      physics: physics,
      padding: padding,
      leadingSlivers: leadingSlivers,
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            children: [
              if (includeOwner) ...[
                PublicOwnerBanner(
                  name: user.displayName,
                  avatarUrl: user.avatarUrl,
                  bio: user.bio,
                  achievementExperience: user.achievementExperience,
                ),
                const SizedBox(height: 12),
              ],
              if (showOverview) ...[
                _OverviewSection(
                  stats: stats,
                  onChanged: onRefresh,
                  openTrip: openTrip,
                  openMapTrip: openMapTrip,
                  mapTrips: dashboard.trips,
                  subject: 'TA',
                  enableTripManagement: false,
                  showMapAction: false,
                  showCard: true,
                ),
                const SizedBox(height: 24),
              ],
              _StatsGrid(
                stats: stats,
                onChanged: onRefresh,
                openTrip: openTrip,
                mapTrips: dashboard.trips,
              ),
              const SizedBox(height: 24),
              _AchievementsSection(
                achievements: dashboard.achievements,
                onChanged: onRefresh,
                openTrip: openTrip,
              ),
              if (stats.tripCount == 0) ...[
                const SizedBox(height: 24),
                const _PublicEmptyStateCard(),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _DashboardScrollView extends StatelessWidget {
  const _DashboardScrollView({
    required this.slivers,
    required this.padding,
    this.physics,
    this.controller,
    this.leadingSlivers = const [],
  });

  final List<Widget> slivers;
  final EdgeInsetsGeometry padding;
  final ScrollPhysics? physics;
  final ScrollController? controller;
  final List<Widget> leadingSlivers;

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      controller: controller,
      physics: physics,
      slivers: [
        ...leadingSlivers,
        SliverPadding(
          padding: padding,
          sliver: SliverMainAxisGroup(slivers: slivers),
        ),
      ],
    );
  }
}

class _AchievementsLoader extends StatelessWidget {
  const _AchievementsLoader({
    required this.future,
    required this.signedIn,
    required this.onRetry,
    required this.onChanged,
  });

  final Future<List<DashboardAchievement>>? future;
  final bool signedIn;
  final Future<void> Function() onRetry;
  final Future<void> Function() onChanged;

  @override
  Widget build(BuildContext context) {
    final achievementsFuture = future;
    // 未登录时整段隐藏：登录提示只在页面顶部的横幅出现一次。
    if (!signedIn || achievementsFuture == null) {
      return const SizedBox.shrink();
    }
    return FutureBuilder<List<DashboardAchievement>>(
      future: achievementsFuture,
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          return _AchievementsSection(
            achievements: snapshot.data!,
            onChanged: onChanged,
          );
        }
        if (snapshot.hasError) {
          return _AchievementServerStatus(
            icon: Icons.cloud_off_outlined,
            message: '当前无法获取成就，请检查网络后重试。',
            onRetry: onRetry,
          );
        }
        return const Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _SectionHeading(title: '成就'),
            SizedBox(height: 12),
            LinearProgressIndicator(),
          ],
        );
      },
    );
  }
}

class _AchievementServerStatus extends StatelessWidget {
  const _AchievementServerStatus({
    required this.icon,
    required this.message,
    this.onRetry,
  });

  final IconData icon;
  final String message;
  final Future<void> Function()? onRetry;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SectionHeading(title: '成就'),
        const SizedBox(height: 12),
        AppCard.outlined(
          padding: EdgeInsets.zero,
          child: ListTile(
            leading: Icon(icon),
            title: Text(message),
            trailing: onRetry == null
                ? null
                : IconButton(
                    tooltip: '重试',
                    onPressed: onRetry,
                    icon: const Icon(Icons.refresh),
                  ),
          ),
        ),
      ],
    );
  }
}

class _AchievementsSection extends StatelessWidget {
  const _AchievementsSection({
    required this.achievements,
    required this.onChanged,
    this.openTrip,
  });

  final List<DashboardAchievement> achievements;
  final Future<void> Function() onChanged;
  final TripEntryOpener? openTrip;

  @override
  Widget build(BuildContext context) {
    // 预览只露前几张，所以按最近解锁排序：把「刚点亮的那几张」放在最前面。
    // 「查看全部」里仍是完整的分类视图，顺序不受影响。
    final ordered = sortAchievementsByLatestUnlock(achievements);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(child: _SectionHeading(title: '成就')),
            _SectionLink(
              label: '查看全部',
              onPressed: () => _openAllAchievements(context),
            ),
          ],
        ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            final columns = _dashboardGridColumns(
              constraints.maxWidth,
              minCardWidth: _achievementCardMinWidth,
            );
            return GridView.builder(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisSpacing: _dashboardGridSpacing,
                crossAxisSpacing: _dashboardGridSpacing,
                mainAxisExtent: 132,
              ),
              itemCount: ordered.length > _dashboardPreviewLimit
                  ? _dashboardPreviewLimit
                  : ordered.length,
              itemBuilder: (context, index) => M3Reveal(
                delay: m3RevealDelay(index),
                distance: 8,
                child: DashboardAchievementCard(
                  key: ValueKey(ordered[index].id),
                  achievement: ordered[index],
                  // 与成就页保持一致：有子项先看达成要求，其余已解锁的进解锁行程。
                  onTap: ordered[index].hasRequirements
                      ? () => _openRequirements(context, ordered[index])
                      : ordered[index].unlockedBy != null
                      ? () => _openAchievement(context, ordered[index])
                      : null,
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  Future<void> _openAllAchievements(BuildContext context) async {
    final changed = await Navigator.of(context).push<bool>(
      m3PageRoute(builder: (_) => AchievementsPage(achievements: achievements)),
    );
    if (changed == true) await onChanged();
  }

  Future<void> _openAchievement(
    BuildContext context,
    DashboardAchievement achievement,
  ) async {
    await Navigator.of(context).push(
      m3PageRoute(
        builder: (_) => AchievementUnlockTripsPage(achievement: achievement),
      ),
    );
  }

  Future<void> _openRequirements(
    BuildContext context,
    DashboardAchievement achievement,
  ) async {
    await Navigator.of(context).push(
      m3PageRoute(
        builder: (_) => AchievementRequirementsPage(achievement: achievement),
      ),
    );
  }
}

/// 主页上的出行指南只做少量预览，排序切换与翻页都在 [TravelGuidePage] 里。
class _HomeTravelGuideSection extends StatelessWidget {
  const _HomeTravelGuideSection({
    required this.reviews,
    required this.loading,
    required this.error,
    required this.onRetry,
    required this.onReactionsChanged,
    required this.onOpenAll,
  });

  final List<EntityReview> reviews;
  final bool loading;
  final Object? error;
  final Future<void> Function() onRetry;
  final void Function(int reviewId, List<EntityReviewReaction> reactions)
  onReactionsChanged;
  final VoidCallback onOpenAll;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(child: _SectionHeading(title: '出行指南')),
            _SectionLink(
              label: '查看全部',
              onPressed: reviews.isEmpty ? null : onOpenAll,
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (reviews.isEmpty)
          _buildStatus(context)
        else
          for (var index = 0; index < reviews.length; index++)
            _buildCard(context, reviews[index], index),
      ],
    );
  }

  Widget _buildCard(BuildContext context, EntityReview review, int index) {
    final isLast = index == reviews.length - 1;
    return EntityReviewCard(
      key: ValueKey(review.id),
      review: review,
      showTarget: true,
      showTripLinks: true,
      showDivider: !isLast,
      contentPadding: EdgeInsets.fromLTRB(
        0,
        index == 0 ? 0 : 12,
        0,
        isLast ? 0 : 14,
      ),
      onChanged: onRetry,
      onReactionChanged: (reactions) =>
          onReactionsChanged(review.id, reactions),
      onTargetTap: () => openEntityReviewTarget(context, review),
      onTripTap: (trip) => _openTrip(context, review, trip),
    );
  }

  Widget _buildStatus(BuildContext context) {
    // 已经有内容时不因为刷新而清空，重载进度由下拉刷新自己的指示器表达。
    if (loading) return const LinearProgressIndicator();
    if (error != null) {
      return _HomeTravelGuideStatus(
        icon: Icons.cloud_off_outlined,
        message: '当前无法获取出行指南',
        onRetry: onRetry,
      );
    }
    return const _HomeTravelGuideStatus(message: '暂无出行指南');
  }

  void _openTrip(BuildContext context, EntityReview review, TripRecord trip) {
    Navigator.of(context).push(
      m3PageRoute(
        builder: (_) => TripRecordDetailsPage.public(
          ticketId: trip.ticketId ?? trip.id,
          onOwnerTap: () => openPublicUserPage(context, review.userId),
        ),
      ),
    );
  }
}

/// 出行指南的「没有内容 / 出错」提示条。
class _HomeTravelGuideStatus extends StatelessWidget {
  const _HomeTravelGuideStatus({
    required this.message,
    this.icon = Icons.explore_outlined,
    this.onRetry,
  });

  final String message;
  final IconData icon;
  final Future<void> Function()? onRetry;

  @override
  Widget build(BuildContext context) {
    return AppCard.outlined(
      padding: EdgeInsets.zero,
      child: ListTile(
        leading: Icon(icon),
        title: Text(message),
        trailing: onRetry == null
            ? null
            : IconButton(
                tooltip: '重试',
                onPressed: onRetry,
                icon: const Icon(Icons.refresh),
              ),
      ),
    );
  }
}

class _SignInBanner extends StatelessWidget {
  const _SignInBanner();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AppCard.filled(
      color: colors.secondaryContainer,
      child: Row(
        children: [
          Icon(Icons.cloud_off_outlined, color: colors.onSecondaryContainer),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '尚未登录，行程仅保存在本机。登录后可同步并查看成就与出行指南。',
              style: TextStyle(color: colors.onSecondaryContainer),
            ),
          ),
          TextButton.icon(
            style: TextButton.styleFrom(
              foregroundColor: colors.onSecondaryContainer,
            ),
            onPressed: () =>
                Navigator.of(context)
                    .push(m3PageRoute(builder: (_) => const AuthPage())),
            icon: const Icon(Icons.login),
            label: const Text('登录'),
          ),
        ],
      ),
    );
  }
}

class _OverviewSection extends StatelessWidget {
  const _OverviewSection({
    required this.stats,
    required this.onChanged,
    this.openTrip,
    this.openMapTrip,
    this.mapTrips,
    this.subject = '你',
    this.enableTripManagement = true,
    this.showMapAction = true,
    this.onOpenNotifications,
    this.unreadNotifications = 0,
    this.onOpenSearch,
    this.onOpenStatistics,
    this.showCard = true,
  });

  final TripDashboardStats stats;
  final Future<void> Function() onChanged;
  final TripEntryOpener? openTrip;
  final TripMapTripOpener? openMapTrip;
  final List<TripRecord>? mapTrips;
  final String subject;
  final bool enableTripManagement;
  final bool showMapAction;
  final VoidCallback? onOpenNotifications;
  final int unreadNotifications;
  final VoidCallback? onOpenSearch;
  final VoidCallback? onOpenStatistics;
  final bool showCard;

  @override
  Widget build(BuildContext context) {
    Future<void> openAllTrips() async {
      final changed = await Navigator.of(context).push<bool>(
        m3PageRoute(
          builder: (context) => AllTripsPage(
            trips: stats.allTrips,
            openTrip: openTrip,
            enableSelection: enableTripManagement,
            enableGrouping: enableTripManagement,
          ),
        ),
      );
      if (changed == true) await onChanged();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final compact =
                constraints.maxWidth < _sectionActionsCompactBreakpoint;
            return Row(
              children: [
                const Expanded(child: _SectionHeading(title: '铁路行程总览')),
                if (onOpenSearch != null)
                  _SectionAction(
                    compact: compact,
                    icon: Icons.search,
                    label: '搜索',
                    tooltip: '搜索',
                    onPressed: onOpenSearch,
                  ),
                if (onOpenStatistics != null)
                  _SectionAction(
                    compact: compact,
                    icon: Icons.leaderboard_outlined,
                    label: '排行',
                    tooltip: '排行统计',
                    onPressed: onOpenStatistics,
                  ),
                _SectionAction(
                  compact: compact,
                  icon: Icons.show_chart,
                  label: '趋势',
                  tooltip: '里程趋势',
                  onPressed: stats.allTrips.isEmpty
                      ? null
                      : () => Navigator.of(context).push(
                          m3PageRoute(
                            builder: (_) => TripChartPage(
                              trips: stats.allTrips,
                              openTrip: openTrip,
                            ),
                          ),
                        ),
                ),
                if (showMapAction && (enableTripManagement || mapTrips != null))
                  _SectionAction(
                    compact: compact,
                    icon: Icons.map_outlined,
                    label: '地图',
                    tooltip: '行程地图',
                    onPressed: stats.tripCount == 0
                        ? null
                        : () => Navigator.of(context).push<void>(
                            m3PageRoute(
                              builder: (_) => TripMapPage(
                                trips: mapTrips,
                                openTrip: openMapTrip,
                              ),
                            ),
                          ),
                  ),
                _SectionAction(
                  compact: compact,
                  icon: Icons.format_list_bulleted,
                  label: '全部',
                  tooltip: '全部行程',
                  onPressed: stats.allTrips.isEmpty ? null : openAllTrips,
                ),
                if (onOpenNotifications != null)
                  _SectionAction(
                    compact: compact,
                    icon: Icons.notifications_outlined,
                    label: '通知',
                    tooltip: unreadNotifications > 0
                        ? '通知（$unreadNotifications 条未读）'
                        : '通知',
                    badgeCount: unreadNotifications,
                    onPressed: onOpenNotifications,
                  ),
              ],
            );
          },
        ),
        if (showCard) ...[
          const SizedBox(height: 12),
          _OverviewCard(stats: stats, subject: subject),
        ],
      ],
    );
  }
}

class _OverviewCard extends StatelessWidget {
  const _OverviewCard({required this.stats, required this.subject});

  final TripDashboardStats stats;
  final String subject;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dateRange = stats.firstRecordAt == null
        ? '添加行程后开始记录'
        : '${_formatDate(stats.firstRecordAt!)} 至 ${_formatDate(stats.lastRecordAt!)}';

    return AppCard.filled(
      color: colors.primaryContainer,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$subject已累计出发 ${_group('${stats.tripCount}')} 次',
            style: Theme.of(context).textTheme.headlineMedium
                ?.copyWith(color: colors.onPrimaryContainer),
          ),
          const SizedBox(height: 8),
          Text(
            '记录时间：$dateRange',
            style: TextStyle(color: colors.onPrimaryContainer),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final isCompact =
                  constraints.maxWidth < _overviewCardTightBreakpoint;
              return Column(
                children: [
                  SizedBox(height: isCompact ? 12 : 20),
                  Divider(
                    height: isCompact ? 1 : null,
                    color: colors.onPrimaryContainer.withValues(alpha: 0.24),
                  ),
                  SizedBox(height: isCompact ? 6 : 12),
                  _OverviewMetrics(stats: stats),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _OverviewMetrics extends StatelessWidget {
  const _OverviewMetrics({required this.stats});

  final TripDashboardStats stats;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onPrimaryContainer;
    final metrics = [
      _OverviewMetric(
        label: '累计里程',
        value: _km(stats.totalMileage),
        description: '单次最长 ${_km(stats.maxMileage)}',
        icon: Icons.straighten_outlined,
      ),
      _OverviewMetric(
        label: '累计时长',
        value: _duration(stats.totalDuration),
        description: '单次最长 ${_duration(stats.maxDuration)}',
        icon: Icons.schedule_outlined,
      ),
      _OverviewMetric(
        label: '累计花费',
        value: _money(stats.totalCost),
        description: '单次最高 ${_money(stats.maxCost)}',
        icon: Icons.account_balance_wallet_outlined,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth <
            _overviewMetricMinWidth * 3 + _overviewMetricDividerWidth * 2) {
          return _CompactOverviewMetrics(metrics: metrics);
        }
        return Row(
          children: [
            Expanded(child: metrics[0]),
            _OverviewMetricDivider(color: color),
            Expanded(child: metrics[1]),
            _OverviewMetricDivider(color: color),
            Expanded(child: metrics[2]),
          ],
        );
      },
    );
  }
}

class _CompactOverviewMetrics extends StatelessWidget {
  const _CompactOverviewMetrics({required this.metrics});

  final List<_OverviewMetric> metrics;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onPrimaryContainer;
    final theme = Theme.of(context).textTheme;

    return Table(
      columnWidths: const {
        0: FixedColumnWidth(74),
        1: FlexColumnWidth(4),
        2: FlexColumnWidth(5),
      },
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      children: metrics
          .map((metric) {
            return TableRow(
              children: [
                SizedBox(
                  height: 34,
                  child: Row(
                    children: [
                      Icon(metric.icon, size: 18, color: color),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          metric.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.labelMedium?.copyWith(color: color),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Text(
                    metric.value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: theme.titleSmall?.copyWith(
                      color: color,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text(
                    metric.description,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: theme.labelSmall?.copyWith(
                      color: color.withValues(alpha: 0.76),
                    ),
                  ),
                ),
              ],
            );
          })
          .toList(growable: false),
    );
  }
}

class _OverviewMetric extends StatelessWidget {
  const _OverviewMetric({
    required this.label,
    required this.value,
    required this.description,
    required this.icon,
  });

  final String label;
  final String value;
  final String description;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onPrimaryContainer;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelMedium
                    ?.copyWith(color: color),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleLarge?.copyWith(color: color),
        ),
        const SizedBox(height: 2),
        Text(
          description,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelSmall
              ?.copyWith(color: color.withValues(alpha: 0.8)),
        ),
      ],
    );
  }
}

class _OverviewMetricDivider extends StatelessWidget {
  const _OverviewMetricDivider({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 64,
      child: VerticalDivider(
        width: _overviewMetricDividerWidth,
        color: color.withValues(alpha: 0.24),
      ),
    );
  }
}

class _StatsGrid extends StatelessWidget {
  const _StatsGrid({
    required this.stats,
    required this.onChanged,
    this.openTrip,
    this.mapTrips,
  });
  final TripDashboardStats stats;
  final Future<void> Function() onChanged;
  final TripEntryOpener? openTrip;
  final List<TripRecord>? mapTrips;

  @override
  Widget build(BuildContext context) {
    final seatClassCount = SeatStatistics.fromTrips(stats.allTrips)
        .seatClasses
        .length;
    final footprintCards = [
      _Metric(
        '乘坐线路',
        Icons.route_outlined,
        value: '${stats.routeCount}',
        onTap: () => _showUnlocks(
          context,
          title: '乘坐线路',
          icon: Icons.route_outlined,
          entries: stats.routeUnlocks,
          allTrips: stats.allTrips,
          progressCatalog: RouteService.getRouteNames(),
          entityType: EntityType.route,
        ),
      ),
      _Metric(
        '乘坐车次',
        Icons.confirmation_number_outlined,
        value: '${stats.trainCount}',
        onTap: () => _showUnlocks(
          context,
          title: '乘坐车次',
          icon: Icons.confirmation_number_outlined,
          entries: stats.trainUnlocks,
          allTrips: stats.allTrips,
          showTrainNumber: false,
          entityType: EntityType.train,
        ),
      ),
      _Metric(
        '车型种类',
        Icons.train_outlined,
        value: '${stats.rollingStockCount}',
        onTap: () => _showUnlocks(
          context,
          title: '车型种类',
          icon: Icons.train_outlined,
          entries: stats.rollingStockUnlocks,
          allTrips: stats.allTrips,
          entityType: EntityType.rollingStock,
          primaryViewLabel: '车型',
          otherViews: [
            DashboardUnlockView(
              label: '车号',
              entries: stats.rollingStockNumberUnlocks,
            ),
          ],
        ),
      ),
      _Metric(
        '承运单位',
        Icons.business_outlined,
        value: '${stats.companyCount}',
        onTap: () => _showUnlocks(
          context,
          title: '承运单位',
          icon: Icons.business_outlined,
          entries: stats.companyUnlocks,
          allTrips: stats.allTrips,
          progressCatalog: Future.value(
            railwayBureauSegments.values
                .expand((companies) => companies)
                .toList(growable: false),
          ),
          entityType: EntityType.company,
          primaryViewLabel: '单位',
          otherViews: [
            DashboardUnlockView(
              label: '路局',
              entries: stats.bureauUnlocks,
              progressCatalog: Future.value(
                railwayBureauSegments.keys.toList(growable: false),
              ),
            ),
          ],
        ),
      ),
      _Metric(
        '到访车站',
        Icons.location_on_outlined,
        value: '${stats.stationCount}',
        onTap: () => _showUnlocks(
          context,
          title: '到访车站',
          icon: Icons.location_on_outlined,
          entries: stats.stationUnlocks,
          allTrips: stats.allTrips,
          progressCatalog: RouteService.getStationNames(),
          entityType: EntityType.station,
        ),
      ),
      _Metric(
        '乘车区间',
        Icons.alt_route_outlined,
        value: '${stats.routePairCount}',
        onTap: () => _showUnlocks(
          context,
          title: '乘车区间',
          icon: Icons.alt_route_outlined,
          entries: stats.routePairUnlocks,
          allTrips: stats.allTrips,
        ),
      ),
      _Metric(
        '到访城市',
        Icons.location_city_outlined,
        value: '${stats.cityCount}',
        onTap: () => _showUnlocks(
          context,
          title: '到访城市',
          icon: Icons.location_city_outlined,
          entries: stats.cityUnlocks,
          allTrips: stats.allTrips,
          progressCatalog: TrainService.getCityNames(),
        ),
      ),
      _Metric(
        '坐席统计',
        Icons.event_seat_outlined,
        value: '$seatClassCount',
        onTap: stats.tripCount == 0
            ? null
            : () async {
                final changed = await Navigator.of(context).push<bool>(
                  m3PageRoute(
                    builder: (_) => SeatStatisticsPage(
                      trips: stats.allTrips,
                      openTrip: openTrip,
                    ),
                  ),
                );
                if (changed == true) await onChanged();
              },
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SectionHeading(title: '铁路足迹'),
        const SizedBox(height: 12),
        _MetricGrid(cards: footprintCards),
      ],
    );
  }

  Future<void> _showUnlocks(
    BuildContext context, {
    required String title,
    required IconData icon,
    required List<DashboardUnlockEntry> entries,
    required List<DashboardTripEntry> allTrips,
    Future<List<String>>? progressCatalog,
    bool showTrainNumber = true,
    EntityType? entityType,
    String? primaryViewLabel,
    List<DashboardUnlockView> otherViews = const [],
  }) async {
    final changed = await _openUnlocks(
      context,
      title: title,
      icon: icon,
      entries: entries,
      allTrips: allTrips,
      progressCatalog: progressCatalog,
      showTrainNumber: showTrainNumber,
      openTrip: openTrip,
      trips: mapTrips,
      entityType: entityType,
      primaryViewLabel: primaryViewLabel,
      otherViews: otherViews,
    );
    if (changed == true) await onChanged();
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      header: true,
      child: Text(title, style: Theme.of(context).textTheme.titleMedium),
    );
  }
}

/// 区块标题行右侧的单个入口：文字在前、箭头在后，成就与出行指南
/// 共用同一种写法，视觉上保持一致。
class _SectionLink extends StatelessWidget {
  const _SectionLink({required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: onPressed,
      icon: const Icon(Icons.arrow_forward, size: 18),
      iconAlignment: IconAlignment.end,
      label: Text(label),
    );
  }
}

/// 区块标题行右侧的入口。放得下时是「图标 + 文字」，放不下时只留图标，
/// 含义交给 tooltip —— 三个带文字的按钮在 360 宽的屏上会把标题行挤爆。
class _SectionAction extends StatelessWidget {
  const _SectionAction({
    required this.compact,
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.onPressed,
    this.badgeCount = 0,
  });

  final bool compact;
  final IconData icon;
  final String label;
  final String tooltip;
  final VoidCallback? onPressed;
  final int badgeCount;

  @override
  Widget build(BuildContext context) {
    final iconWidget = badgeCount > 0
        ? Badge.count(count: badgeCount, child: Icon(icon, size: 18))
        : Icon(icon, size: 18);
    if (compact) {
      return IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: iconWidget,
      );
    }
    return TextButton.icon(
      onPressed: onPressed,
      icon: iconWidget,
      label: Text(label),
    );
  }
}

class _MetricGrid extends StatelessWidget {
  const _MetricGrid({required this.cards});

  final List<_Metric> cards;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = _dashboardGridColumns(
          constraints.maxWidth,
          minCardWidth: _metricCardMinWidth,
        );
        final rowCount = (cards.length / columns).ceil();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var row = 0; row < rowCount; row++) ...[
              if (row > 0) const SizedBox(height: _metricCardGap),
              Row(
                children: [
                  for (var column = 0; column < columns; column++) ...[
                    if (column > 0) const SizedBox(width: _metricCardGap),
                    Expanded(
                      child: SizedBox(
                        height: _metricCardHeight,
                        child: _buildCell(
                          row: row,
                          column: column,
                          columns: columns,
                          rowCount: rowCount,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildCell({
    required int row,
    required int column,
    required int columns,
    required int rowCount,
  }) {
    final index = row * columns + column;
    final metric = index < cards.length ? cards[index] : null;
    const outer = Radius.circular(AppRadius.card);
    const inner = Radius.circular(AppRadius.extraSmall);
    final borderRadius = BorderRadius.only(
      topLeft: row == 0 && column == 0 ? outer : inner,
      topRight: row == 0 && column == columns - 1 ? outer : inner,
      bottomLeft: row == rowCount - 1 && column == 0 ? outer : inner,
      bottomRight: row == rowCount - 1 && column == columns - 1 ? outer : inner,
    );
    if (metric == null) {
      return _MetricCard(metric: null, borderRadius: borderRadius);
    }
    return M3Reveal(
      delay: m3RevealDelay(index),
      distance: 8,
      child: _MetricCard(metric: metric, borderRadius: borderRadius),
    );
  }
}

/// 主页两张网格共用的列数规则：一张卡至少要 [minCardWidth] 宽才排得下，
/// 宽度每多放得下一张卡就加一列。阈值不在两处各写一套死数字，而是由卡片的
/// 最小可读宽度推出来，信息更密的成就卡自然比足迹卡更早止步于少列。
int _dashboardGridColumns(double width, {required double minCardWidth}) {
  final columns =
      ((width + _dashboardGridSpacing) / (minCardWidth + _dashboardGridSpacing))
          .floor();
  return columns.clamp(1, 4);
}

/// 铁路足迹的卡片：左侧圆形色调图标、右侧上方标签、标签正下方数值。
/// 卡片间留细缝，整块外围四角用标准圆角，其余角收成小圆角；[metric] 为空
/// 时作为末行补齐的占位格，保持同样的底色与圆角。
class _MetricCard extends StatelessWidget {
  const _MetricCard({required this.metric, required this.borderRadius});

  final _Metric? metric;
  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final item = metric;
    if (item == null) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaceContainerLow,
          borderRadius: borderRadius,
        ),
      );
    }
    final value = item.value;
    final enabled = item.onTap != null;
    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: borderRadius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: item.onTap,
        child: Padding(
          padding: const EdgeInsets.only(left: 12, right: 8),
          child: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: colors.secondaryContainer,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  item.icon,
                  size: 18,
                  color: colors.onSecondaryContainer,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                        height: 1.2,
                      ),
                    ),
                    if (value.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          value,
                          maxLines: 1,
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                            height: 1.15,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right,
                size: 20,
                color: enabled
                    ? colors.onSurfaceVariant
                    : colors.onSurfaceVariant.withValues(alpha: 0.38),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 没有任何铁路行程时的首屏。只保留一件事：去添加第一段行程。
class _FirstRunCard extends StatelessWidget {
  const _FirstRunCard({this.onAddTrip});

  final VoidCallback? onAddTrip;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AppCard.filled(
      color: colors.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: colors.primaryContainer,
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.train_outlined,
                size: 32,
                color: colors.onPrimaryContainer,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text('还没有铁路行程记录', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(
            '添加第一段行程后，里程、车站、车次和成就会自动汇总在这里。',
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(color: colors.onSurfaceVariant),
          ),
          if (onAddTrip != null) ...[
            const SizedBox(height: 20),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: onAddTrip,
                icon: const Icon(Icons.add),
                label: const Text('添加第一段行程'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 别人主页上「没有行程」的提示，不给出添加入口。
class _PublicEmptyStateCard extends StatelessWidget {
  const _PublicEmptyStateCard();

  @override
  Widget build(BuildContext context) {
    return AppCard.outlined(
      child: Row(
        children: [
          Icon(
            Icons.info_outlined,
            color: Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(width: 8),
          const Expanded(child: Text('TA 还没有铁路行程记录。')),
        ],
      ),
    );
  }
}

class _HomeStatus extends StatelessWidget {
  const _HomeStatus({
    required this.message,
    this.icon,
    this.isLoading = false,
    this.actionLabel,
    this.onAction,
    this.hint,
    this.onAdvancedAction,
    this.isBusy = false,
  });

  final String message;
  final IconData? icon;
  final bool isLoading;
  final String? actionLabel;
  final Future<void> Function()? onAction;
  final String? hint;

  /// 破坏性/低频的恢复手段收在这一层后面，不和「重试」并列。
  final VoidCallback? onAdvancedAction;

  /// Disables both actions while a recovery operation is running.
  final bool isBusy;

  @override
  Widget build(BuildContext context) {
    final action = onAction;
    return AppStatusView(
      message: message,
      icon: isLoading ? null : icon,
      isLoading: isLoading,
      isError: !isLoading && icon != null,
      hint: hint,
      actionLabel: actionLabel,
      onAction: action == null ? null : () => action(),
      actionBusy: isBusy,
      secondaryActionLabel: onAdvancedAction == null ? null : '高级选项',
      onSecondaryAction: onAdvancedAction,
    );
  }
}

class _Metric {
  const _Metric(this.label, this.icon, {this.value = '', this.onTap});
  final String label;
  final String value;
  final IconData icon;
  final VoidCallback? onTap;
}

Future<bool?> _openUnlocks(
  BuildContext context, {
  required String title,
  required IconData icon,
  required List<DashboardUnlockEntry> entries,
  required List<DashboardTripEntry> allTrips,
  Future<List<String>>? progressCatalog,
  bool showTrainNumber = true,
  TripEntryOpener? openTrip,
  List<TripRecord>? trips,
  EntityType? entityType,
  String? primaryViewLabel,
  List<DashboardUnlockView> otherViews = const [],
}) {
  return Navigator.of(context).push<bool>(
    m3PageRoute(
      builder: (context) => DashboardUnlocksPage(
        title: title,
        icon: icon,
        entries: entries,
        allTrips: allTrips,
        progressCatalog: progressCatalog,
        showTrainNumber: showTrainNumber,
        openTrip: openTrip,
        trips: trips,
        entityType: entityType,
        primaryViewLabel: primaryViewLabel,
        otherViews: otherViews,
      ),
    ),
  );
}

String _formatDate(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

String _km(double value) => '${_group(value.round().toString())} km';
String _money(double value) => '¥${_number(value)}';

String _duration(Duration value) {
  final hours = value.inHours;
  final minutes = value.inMinutes.remainder(60);
  if (hours == 0) return '$minutes 分';
  return minutes == 0 ? '$hours 时' : '$hours 时 $minutes 分';
}

String _number(double value) {
  final parts = value.toStringAsFixed(2).split('.');
  return '${_group(parts.first)}.${parts.last}';
}

/// 千分位。数字一长，「48039」和「15140.50」都要眯眼数位数。
String _group(String digits) {
  final buffer = StringBuffer();
  for (var index = 0; index < digits.length; index++) {
    if (index > 0 && (digits.length - index) % 3 == 0) buffer.write(',');
    buffer.write(digits[index]);
  }
  return buffer.toString();
}
