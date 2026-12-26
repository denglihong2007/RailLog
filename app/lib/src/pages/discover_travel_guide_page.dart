import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/models/discover_search_models.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/pages/trip_record_details_page.dart';
import 'package:raillog/src/services/api_client.dart';
import 'package:raillog/src/services/entity_review_navigation.dart';
import 'package:raillog/src/services/entity_review_service.dart';
import 'package:raillog/src/services/railgo_links.dart';
import 'package:raillog/src/services/session_service.dart';
import 'package:raillog/src/theme/app_theme.dart';
import 'package:raillog/src/utils/date_time_format.dart';
import 'package:raillog/src/widgets/app_status_view.dart';
import 'package:raillog/src/widgets/entity_review_card.dart';
import 'package:raillog/src/widgets/login_required_view.dart';
import 'package:raillog/src/widgets/motion/m3_motion.dart';

/// 发现页车次的出行指南：按车次、车站、承运单位、车型与经由线路匹配评价，
/// 匹配规则与行程详情页的「出行指南」一致。
class DiscoverTravelGuidePage extends StatefulWidget {
  const DiscoverTravelGuidePage({
    super.key,
    required this.entry,
    required this.date,
  });

  final DiscoverTrainEntry entry;
  final DateTime date;

  @override
  State<DiscoverTravelGuidePage> createState() =>
      _DiscoverTravelGuidePageState();
}

class _DiscoverTravelGuidePageState extends State<DiscoverTravelGuidePage> {
  final List<EntityReview> _reviews = [];
  bool _loading = false;
  bool _loaded = false;
  Object? _error;
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    SessionService.instance.addListener(_handleSessionChanged);
    if (SessionService.instance.isSignedIn) _load();
  }

  @override
  void dispose() {
    SessionService.instance.removeListener(_handleSessionChanged);
    super.dispose();
  }

  void _handleSessionChanged() {
    if (!mounted) return;
    if (SessionService.instance.isSignedIn) {
      _loadIfNeeded();
    } else {
      _requestId++;
      setState(() {
        _reviews.clear();
        _loading = false;
        _loaded = false;
        _error = null;
      });
    }
  }

  void _loadIfNeeded() {
    if (!mounted || !SessionService.instance.isSignedIn) return;
    if (_loading || _loaded) return;
    _load();
  }

  Future<void> _load() async {
    if (!SessionService.instance.isSignedIn) return;
    final requestId = ++_requestId;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final reviews = await EntityReviewService.fetchTravelGuideForElements(
        trainNumber: widget.entry.trainNumber,
        rollingStock: _rollingStockModel(widget.entry.car),
        companyName: widget.entry.runner,
        fromStation: widget.entry.fromStation,
        toStation: widget.entry.toStation,
        viaRoutes: widget.entry.pathSegments,
      );
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _reviews
          ..clear()
          ..addAll(reviews);
        _loading = false;
        _loaded = true;
      });
    } catch (error) {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  void _updateReactions(int reviewId, List<EntityReviewReaction> reactions) {
    final index = _reviews.indexWhere((review) => review.id == reviewId);
    if (index < 0) return;
    setState(() {
      _reviews[index] = _reviews[index].withReactions(reactions);
    });
  }

  void _openTrip(BuildContext context, TripRecord trip) {
    Navigator.of(context).push(
      m3PageRoute(
        builder: (_) =>
            TripRecordDetailsPage.public(ticketId: trip.ticketId ?? trip.id),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final appBar = AppBar(
      title: const Text('出行指南'),
      scrolledUnderElevation: 0,
      actions: [
        IconButton(
          key: const ValueKey('discover-travel-guide-railgo'),
          tooltip: '在 RailGo 查看该车次',
          icon: const Icon(Icons.open_in_new),
          onPressed: () => openRailGoTrain(
            context,
            widget.entry.trainNumber,
            date: widget.date,
          ),
        ),
      ],
    );
    if (!SessionService.instance.isSignedIn) {
      return Scaffold(
        appBar: appBar,
        body: LoginRequiredView(
          message: '登录后查看出行指南',
          icon: Icons.explore_outlined,
          onSignedIn: _loadIfNeeded,
        ),
      );
    }
    return Scaffold(
      appBar: appBar,
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: AppSpacing.page,
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: AppLayout.contentMaxWidth,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildHeader(context),
                    const SizedBox(height: AppSpacing.lg),
                    ..._buildChildren(context),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    final entry = widget.entry;
    final trainNumber = entry.trainNumber.trim();
    final title = trainNumber.isEmpty
        ? '${entry.fromStation} → ${entry.toStation}'
        : '$trainNumber · ${entry.fromStation} → ${entry.toStation}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '${formatDate(widget.date)} · 根据车次、车站、承运单位、车型与经由线路匹配',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  List<Widget> _buildChildren(BuildContext context) {
    if (_loading && _reviews.isEmpty) {
      return const [
        Padding(
          padding: EdgeInsets.symmetric(vertical: AppSpacing.xxl),
          child: Center(child: CircularProgressIndicator()),
        ),
      ];
    }
    final error = _error;
    if (error != null && _reviews.isEmpty) {
      return [
        AppStatusView(
          icon: Icons.cloud_off_outlined,
          message: '当前无法获取出行指南',
          hint: apiErrorMessage(error),
          isError: true,
          actionLabel: '重试',
          onAction: _load,
          boxed: true,
        ),
      ];
    }
    if (_loaded && _reviews.isEmpty) {
      return const [
        AppStatusView(
          icon: Icons.explore_outlined,
          message: '暂无出行指南',
          boxed: true,
        ),
      ];
    }
    final children = <Widget>[];
    for (var index = 0; index < _reviews.length; index++) {
      final review = _reviews[index];
      children.add(
        EntityReviewCard(
          key: ValueKey(review.id),
          review: review,
          showTarget: true,
          showTripLinks: true,
          showDivider: index < _reviews.length - 1,
          contentPadding: EdgeInsets.fromLTRB(
            0,
            index == 0 ? 0 : 12,
            0,
            index < _reviews.length - 1 ? 14 : 4,
          ),
          onChanged: _load,
          onReactionChanged: (reactions) =>
              _updateReactions(review.id, reactions),
          onTargetTap: () => openEntityReviewTarget(context, review),
          onTripTap: (trip) => _openTrip(context, trip),
        ),
      );
    }
    return children;
  }
}

/// RailGo 的车型串常带括号说明（如 `CRH2A (统型)`），后端按行程里录的
/// 统计口径车型代码匹配，先去掉括号说明再送。
String _rollingStockModel(String value) =>
    value.replaceAll(RegExp(r'[（(][^）)]*[）)]'), '').trim();
