import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/pages/add_trip_page.dart';
import 'package:raillog/src/pages/home_page.dart';
import 'package:raillog/src/pages/settings/settings_page.dart';
import 'package:raillog/src/pages/statistics_page.dart';
import 'package:raillog/src/services/cloud_sync_service.dart';
import 'package:raillog/src/services/engagement_prompt_service.dart';
import 'package:raillog/src/services/session_service.dart';
import 'package:raillog/src/services/update_service.dart';
import 'package:raillog/src/widgets/floating_capsule_navigation_bar.dart';
import 'package:raillog/src/widgets/motion/m3_motion.dart';
import 'package:raillog/src/widgets/engagement_prompt.dart';
import 'package:raillog/src/widgets/update_prompt.dart';

const _mainDestinations = [
  NavigationDestination(
    icon: Icon(Icons.home_outlined),
    selectedIcon: Icon(Icons.home),
    label: '主页',
  ),
  NavigationDestination(
    icon: Icon(Icons.add_circle_outline),
    selectedIcon: Icon(Icons.add_circle),
    label: '录入',
  ),
  NavigationDestination(
    icon: Icon(Icons.bar_chart_outlined),
    selectedIcon: Icon(Icons.bar_chart),
    label: '统计',
  ),
  NavigationDestination(
    icon: Icon(Icons.settings_outlined),
    selectedIcon: Icon(Icons.settings),
    label: '设置',
  ),
];

class MainNavigationPage extends StatefulWidget {
  const MainNavigationPage({super.key});

  @override
  State<MainNavigationPage> createState() => _MainNavigationPageState();
}

class _MainNavigationPageState extends State<MainNavigationPage> {
  int _currentIdx = 0;
  int _homeRefreshToken = 0;

  /// 页面第一次被选中后才真正构建；之后一直留在树上（主页地图尤其不能再重建）。
  final Set<int> _visitedPages = {0};
  late final List<Widget> _pages;

  @override
  void initState() {
    super.initState();
    _pages = [
      HomePage(onAddTrip: _openAddTrip),
      AddTripPage(key: UniqueKey(), onTripSaved: _showHomeAfterSave),
      const StatisticsPage(),
      const SettingsPage(),
    ];
    CloudSyncService.instance.onDataChanged = _refreshHome;
    SessionService.instance.addListener(_refreshHome);
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkForUpdate());
  }

  @override
  void dispose() {
    if (CloudSyncService.instance.onDataChanged == _refreshHome) {
      CloudSyncService.instance.onDataChanged = null;
    }
    SessionService.instance.removeListener(_refreshHome);
    super.dispose();
  }

  void _refreshHome() {
    if (!mounted) return;
    setState(() {
      // Keep HomePage's state (and its currently rendered data) while asking
      // it to refresh. Replacing it with a UniqueKey causes a second full
      // loading screen during the startup cloud sync.
      _pages[0] = HomePage(
        onAddTrip: _openAddTrip,
        refreshToken: ++_homeRefreshToken,
      );
      _pages[2] = StatisticsPage(key: UniqueKey());
    });
  }

  /// 主页首屏没有行程时，用「添加第一段行程」直接切到录入页。
  void _openAddTrip() {
    if (_currentIdx == 1) return;
    setState(() {
      _currentIdx = 1;
      _visitedPages.add(1);
    });
  }

  void _showHomeAfterSave() {
    setState(() {
      _pages[0] = HomePage(
        onAddTrip: _openAddTrip,
        refreshToken: ++_homeRefreshToken,
      );
      // 页面现在常驻挂载，不会再因为切走而销毁。保存后换一个新 key，录入页
      // 才会回到空白表单，而不是留着上一次填过的内容。
      _pages[1] = AddTripPage(
        key: UniqueKey(),
        onTripSaved: _showHomeAfterSave,
      );
      _currentIdx = 0;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _showEngagementPromptAfterSave();
    });
  }

  Future<void> _showEngagementPromptAfterSave() async {
    await maybeShowEngagementPrompt(context, EngagementPromptEvent.tripSaved);
  }

  Future<void> _checkForUpdate() async {
    if (!UpdateService.supportsAutomaticChecks) return;
    try {
      final result = await UpdateService.check();
      if (mounted && result.hasUpdate) await showUpdatePrompt(context, result);
    } on UpdateException {
      // Startup update checks stay silent when the network is unavailable.
    }
  }

  @override
  Widget build(BuildContext context) {
    return _AdaptiveNavigationScaffold(
      selectedIndex: _currentIdx,
      onSelectedIndexChange: (index) {
        setState(() {
          // 回到主页时自动刷新，不再提供手动刷新按钮。
          if (index == 0 && _currentIdx != 0) {
            _pages[0] = HomePage(
              onAddTrip: _openAddTrip,
              refreshToken: ++_homeRefreshToken,
            );
          }
          _currentIdx = index;
          _visitedPages.add(index);
        });
      },
      destinations: _mainDestinations,
      body: SafeArea(
        bottom: false,
        child: _KeepAlivePageStack(
          index: _currentIdx,
          pages: _pages,
          visited: _visitedPages,
        ),
      ),
    );
  }
}

/// 四个主页面全部保持挂载，只对当前页做淡入淡出。
///
/// 主页现在是常驻地图：如果沿用 [AnimatedSwitcher] 的做法，切到录入/统计再
/// 回来会销毁并重建 WebView，地图要重新装载一遍。这里改成「都活着、只切换
/// 可见性」，返回主页时地图与滚动位置都还在原处。
class _KeepAlivePageStack extends StatelessWidget {
  const _KeepAlivePageStack({
    required this.index,
    required this.pages,
    required this.visited,
  });

  final int index;
  final List<Widget> pages;
  final Set<int> visited;

  @override
  Widget build(BuildContext context) {
    final reduceMotion =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    final duration = reduceMotion ? Duration.zero : m3MotionDuration;
    return Stack(
      fit: StackFit.expand,
      children: [
        for (var pageIndex = 0; pageIndex < pages.length; pageIndex++)
          IgnorePointer(
            ignoring: pageIndex != index,
            child: AnimatedOpacity(
              opacity: pageIndex == index ? 1 : 0,
              duration: duration,
              curve: Easing.emphasizedDecelerate,
              child: AnimatedScale(
                scale: pageIndex == index ? 1 : 0.96,
                duration: duration,
                curve: Easing.emphasizedDecelerate,
                // TickerMode 只包页面内容：如果连淡出动画一起停掉，离场页会
                // 永远停在 opacity 1，盖住新页面。
                child: TickerMode(
                  enabled: pageIndex == index,
                  child: visited.contains(pageIndex)
                      ? pages[pageIndex]
                      : const SizedBox.shrink(),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _AdaptiveNavigationScaffold extends StatelessWidget {
  const _AdaptiveNavigationScaffold({
    required this.selectedIndex,
    required this.onSelectedIndexChange,
    required this.destinations,
    required this.body,
  });

  static const compactBreakpoint = 600.0;
  static const expandedBreakpoint = 840.0;

  final int selectedIndex;
  final ValueChanged<int> onSelectedIndexChange;
  final List<NavigationDestination> destinations;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < compactBreakpoint) {
          return Scaffold(
            // 让页面内容从胶囊后面滚过，胶囊的模糊底色才有内容可透。
            extendBody: true,
            body: body,
            bottomNavigationBar: FloatingCapsuleNavigationBar(
              selectedIndex: selectedIndex,
              onDestinationSelected: onSelectedIndexChange,
              destinations: destinations,
            ),
          );
        }

        final extended = constraints.maxWidth >= expandedBreakpoint;
        return Scaffold(
          body: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              NavigationRail(
                selectedIndex: selectedIndex,
                onDestinationSelected: onSelectedIndexChange,
                extended: extended,
                labelType: extended ? null : NavigationRailLabelType.all,
                groupAlignment: -1,
                destinations: [
                  for (final destination in destinations)
                    NavigationRailDestination(
                      icon: destination.icon,
                      selectedIcon: destination.selectedIcon,
                      label: Text(destination.label),
                    ),
                ],
              ),
              const VerticalDivider(width: 1),
              Expanded(child: body),
            ],
          ),
        );
      },
    );
  }
}
