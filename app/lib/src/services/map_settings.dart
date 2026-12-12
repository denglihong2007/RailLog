import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 底图显示层级。高德 JS API 没有现成的「详细/一般/简略」档位，只有两个旋钮：
/// `features`（底图要素）和 `showLabel`（文字标注）。档位在这里一次性定义好两者，
/// 免得 JS 那侧再拼一遍映射。
///
/// 三档依次少掉：3D 建筑 → POI 图标与文字标注。
///
/// 另有一个不属于档位的开关：`isHotspot`（在 buildAmapHtml 里写死关闭），它管的是
/// 底图地名/POI 会不会悬停高亮、显得可以点。
enum MapDetailLevel {
  detailed(
    label: '详细',
    features: ['bg', 'point', 'road', 'building'],
    showLabel: true,
  ),
  normal(label: '一般', features: ['bg', 'point', 'road'], showLabel: true),
  simplified(label: '简略', features: ['bg', 'road'], showLabel: false);

  const MapDetailLevel({
    required this.label,
    required this.features,
    required this.showLabel,
  });

  final String label;

  /// 高德支持的四种底图要素：bg 陆水背景、point 兴趣点、road 道路、building 建筑。
  final List<String> features;

  final bool showLabel;
}

/// 本次行程不停靠的通过站在简图与地图上的显示方式。
///
/// 两种模式都不改动行程数据、线路拓扑与动画时间轴，只是渲染层的取舍：
/// 隐藏后布局重新排布，站与站之间的连线仍然连续。
enum NonStopStationDisplay {
  normal(label: '正常显示', description: '不停靠的通过站按原有样式显示'),
  hidden(label: '隐藏不停靠站', description: '只显示实际停靠的车站与换线的接算站，线路图更紧凑');

  const NonStopStationDisplay({required this.label, required this.description});

  final String label;
  final String description;
}

/// 地图展示方式：动画地图带播放条与列车图标，静态地图只画整条行程。
enum MapDisplayMode {
  animated(label: '动画地图', description: '列车图标随时间运行，可播放、拖动进度'),
  static(label: '静态地图', description: '直接展示整条线路与车站，不运行动画');

  const MapDisplayMode({required this.label, required this.description});

  final String label;
  final String description;
}

/// 地图跟随列车的方式：不跟随，或让列车图标始终居中。
enum MapFollowMode {
  off(label: '不跟随', description: '地图保持在用户拖动到的位置'),
  centered(label: '图标居中', description: '列车图标始终位于地图中央');

  const MapFollowMode({required this.label, required this.description});

  final String label;
  final String description;
}

/// 动画中的摄像机与车站显示偏好，全部落在 shared_preferences 上。
///
/// 这些开关都由 [MapSettings] 统一持有：详情页简图、详情页地图和设置页读的是
/// 同一份状态，改一处即时生效，不需要重建行程。
class MapSettings extends ChangeNotifier {
  MapSettings._();

  static final MapSettings instance = MapSettings._();

  static const _detailLevelKey = 'map_detail_level';
  static const _nonStopKey = 'map_non_stop_display';
  static const _displayModeKey = 'map_display_mode';
  static const _followModeKey = 'map_follow_mode';
  static const _autoZoomKey = 'map_auto_zoom';
  static const _colorByRouteKey = 'map_color_by_route';
  static const _initialZoomKey = 'map_zoom_initial';
  static const _originZoomKey = 'map_zoom_origin';
  static const _terminalZoomKey = 'map_zoom_terminal';
  static const _junctionZoomKey = 'map_zoom_junction';
  static const _stopZoomKey = 'map_zoom_stop';
  static const _zoomDurationKey = 'map_zoom_duration_ms';
  static const _zoomCooldownKey = 'map_zoom_cooldown_ms';
  static const _autoRecommendVersionKey = 'timetable_auto_recommend';

  SharedPreferences? _preferences;

  MapDetailLevel _detailLevel = MapDetailLevel.normal;
  NonStopStationDisplay _nonStopDisplay = NonStopStationDisplay.normal;
  MapDisplayMode _displayMode = MapDisplayMode.animated;
  MapFollowMode _followMode = MapFollowMode.centered;
  bool _autoZoom = true;
  bool _colorByRoute = false;
  // 播放前地图铺满整条线路；点播放后镜头拉到普通区间的视角。整条行程
  // 铺满时级别很低，列车周围只剩一条细线，所以默认再放大一倍。到站倍率
  // 是在这个视角上再乘的倍数，四倍左右才能把站场拉到看得清的尺度。
  double _initialZoom = 2;
  double _originZoom = 4;
  double _terminalZoom = 4;
  double _junctionZoom = 4.5;
  double _stopZoom = 2.5;
  int _zoomTransitionMs = 700;
  // 连续停站/连续换线时，两次放大之间至少间隔这么久（真实时间）。0 表示不冷却。
  int _zoomCooldownMs = 1500;
  bool _autoRecommendTimetableVersion = true;

  MapDetailLevel get detailLevel => _detailLevel;

  NonStopStationDisplay get nonStopDisplay => _nonStopDisplay;

  MapDisplayMode get displayMode => _displayMode;

  MapFollowMode get followMode => _followMode;

  bool get autoZoom => _autoZoom;

  /// 全量地图与主页地图是否按线路名分色。关闭时沿用按经过次数着色的脉冲线。
  bool get colorByRoute => _colorByRoute;

  /// 播放后普通区间的缩放倍率，相对「整条行程铺满可见区域」的基准，
  /// 1 表示整条行程正好铺满；播放前的静止视角始终是整条线路。
  double get initialZoom => _initialZoom;

  /// 到站倍率在普通区间的视角上再乘，1 表示与普通区间相同。
  double get originZoom => _originZoom;

  double get terminalZoom => _terminalZoom;

  double get junctionZoom => _junctionZoom;

  double get stopZoom => _stopZoom;

  int get zoomTransitionMs => _zoomTransitionMs;

  /// 两次放大之间的最小间隔（真实毫秒），0 表示不冷却。
  int get zoomCooldownMs => _zoomCooldownMs;

  bool get autoRecommendTimetableVersion => _autoRecommendTimetableVersion;

  Future<void> initialize() async {
    final preferences = await SharedPreferences.getInstance();
    _preferences = preferences;
    _detailLevel = MapDetailLevel.values.firstWhere(
      (value) => value.name == preferences.getString(_detailLevelKey),
      orElse: () => MapDetailLevel.normal,
    );
    _nonStopDisplay = NonStopStationDisplay.values.firstWhere(
      (value) => value.name == preferences.getString(_nonStopKey),
      orElse: () => NonStopStationDisplay.normal,
    );
    _displayMode = MapDisplayMode.values.firstWhere(
      (value) => value.name == preferences.getString(_displayModeKey),
      orElse: () => MapDisplayMode.animated,
    );
    _followMode = MapFollowMode.values.firstWhere(
      (value) => value.name == preferences.getString(_followModeKey),
      // 旧版本存的是已移除的「智能跟随」，同样落到图标居中。
      orElse: () => MapFollowMode.centered,
    );
    _autoZoom = preferences.getBool(_autoZoomKey) ?? true;
    _colorByRoute = preferences.getBool(_colorByRouteKey) ?? false;
    _initialZoom = _clampZoom(
      preferences.getDouble(_initialZoomKey) ?? _initialZoom,
    );
    _originZoom = _clampZoom(
      preferences.getDouble(_originZoomKey) ?? _originZoom,
    );
    _terminalZoom = _clampZoom(
      preferences.getDouble(_terminalZoomKey) ?? _terminalZoom,
    );
    _junctionZoom = _clampZoom(
      preferences.getDouble(_junctionZoomKey) ?? _junctionZoom,
    );
    _stopZoom = _clampZoom(preferences.getDouble(_stopZoomKey) ?? _stopZoom);
    _zoomTransitionMs = _clampDuration(
      preferences.getInt(_zoomDurationKey) ?? _zoomTransitionMs,
    );
    _zoomCooldownMs = _clampCooldown(
      preferences.getInt(_zoomCooldownKey) ?? _zoomCooldownMs,
    );
    _autoRecommendTimetableVersion =
        preferences.getBool(_autoRecommendVersionKey) ?? true;
  }

  void setDetailLevel(MapDetailLevel value) {
    if (_detailLevel == value) return;
    _detailLevel = value;
    notifyListeners();
    unawaited(_preferences?.setString(_detailLevelKey, value.name));
  }

  void setNonStopDisplay(NonStopStationDisplay value) {
    if (_nonStopDisplay == value) return;
    _nonStopDisplay = value;
    notifyListeners();
    unawaited(_preferences?.setString(_nonStopKey, value.name));
  }

  void setDisplayMode(MapDisplayMode value) {
    if (_displayMode == value) return;
    _displayMode = value;
    notifyListeners();
    unawaited(_preferences?.setString(_displayModeKey, value.name));
  }

  void setFollowMode(MapFollowMode value) {
    if (_followMode == value) return;
    _followMode = value;
    notifyListeners();
    unawaited(_preferences?.setString(_followModeKey, value.name));
  }

  void setAutoZoom(bool value) {
    if (_autoZoom == value) return;
    _autoZoom = value;
    notifyListeners();
    unawaited(_preferences?.setBool(_autoZoomKey, value));
  }

  void setColorByRoute(bool value) {
    if (_colorByRoute == value) return;
    _colorByRoute = value;
    notifyListeners();
    unawaited(_preferences?.setBool(_colorByRouteKey, value));
  }

  void setInitialZoom(double value) => _setZoom(
    _initialZoomKey,
    _clampZoom(value),
    (next) => _initialZoom = next,
  );

  void setOriginZoom(double value) =>
      _setZoom(_originZoomKey, _clampZoom(value), (next) => _originZoom = next);

  void setTerminalZoom(double value) => _setZoom(
    _terminalZoomKey,
    _clampZoom(value),
    (next) => _terminalZoom = next,
  );

  void setJunctionZoom(double value) => _setZoom(
    _junctionZoomKey,
    _clampZoom(value),
    (next) => _junctionZoom = next,
  );

  void setStopZoom(double value) =>
      _setZoom(_stopZoomKey, _clampZoom(value), (next) => _stopZoom = next);

  void setZoomTransitionMs(int value) {
    final next = _clampDuration(value);
    if (_zoomTransitionMs == next) return;
    _zoomTransitionMs = next;
    notifyListeners();
    unawaited(_preferences?.setInt(_zoomDurationKey, next));
  }

  void setZoomCooldownMs(int value) {
    final next = _clampCooldown(value);
    if (_zoomCooldownMs == next) return;
    _zoomCooldownMs = next;
    notifyListeners();
    unawaited(_preferences?.setInt(_zoomCooldownKey, next));
  }

  void setAutoRecommendTimetableVersion(bool value) {
    if (_autoRecommendTimetableVersion == value) return;
    _autoRecommendTimetableVersion = value;
    notifyListeners();
    unawaited(_preferences?.setBool(_autoRecommendVersionKey, value));
  }

  void _setZoom(String key, double value, void Function(double) assign) {
    assign(value);
    notifyListeners();
    unawaited(_preferences?.setDouble(key, value));
  }

  static double _clampZoom(double value) => value.clamp(1.0, 6.0);

  static int _clampDuration(int value) => value.clamp(200, 2000);

  static int _clampCooldown(int value) => value.clamp(0, 3000);
}
