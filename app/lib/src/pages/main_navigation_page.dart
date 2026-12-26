import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/pages/add_trip_page.dart';
import 'package:raillog/src/pages/discover_page.dart';
import 'package:raillog/src/pages/home_page.dart';
import 'package:raillog/src/pages/settings/settings_page.dart';
import 'package:raillog/src/services/cloud_sync_service.dart';
import 'package:raillog/src/services/engagement_prompt_service.dart';
import 'package:raillog/src/services/session_service.dart';
import 'package:raillog/src/services/update_service.dart';
import 'package:raillog/src/theme/app_theme.dart';
import 'package:raillog/src/widgets/floating_capsule_navigation_bar.dart';
import 'package:raillog/src/widgets/keep_alive_page_stack.dart';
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
    icon: Icon(Icons.explore_outlined),
    selectedIcon: Icon(Icons.explore),
    label: '发现',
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
      const DiscoverPage(),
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
    final route = ModalRoute.of(context);
    // 键盘只在本来就在最上层的 Tab 页面里生效。被别的路由盖住时，外壳
    // 不做任何键盘避让，免得把后面的地图 WebView 逐帧 resize。
    // 主页没有文本输入，也不跟随键盘 inset：键盘的收放动画会让地图 WebView
    // 改变高度，触发地图重新取景缩放。
    final keyboardInset = (route == null || route.isCurrent) && _currentIdx != 0
        ? MediaQuery.viewInsetsOf(context).bottom
        : 0.0;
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
        child: KeepAlivePageStack(
          index: _currentIdx,
          pages: _pages,
          visited: _visitedPages,
          keyboardInset: keyboardInset,
        ),
      ),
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

  final int selectedIndex;
  final ValueChanged<int> onSelectedIndexChange;
  final List<NavigationDestination> destinations;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < AppLayout.compactBreakpoint) {
          return Scaffold(
            // 键盘避让交给当前页面自己（KeepAlivePageStack 只收缩当前页），
            // 不让外壳整体重排，否则常驻的地图 WebView 会跟着逐帧 resize。
            resizeToAvoidBottomInset: false,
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

        final extended = constraints.maxWidth >= AppLayout.expandedBreakpoint;
        return Scaffold(
          resizeToAvoidBottomInset: false,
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
