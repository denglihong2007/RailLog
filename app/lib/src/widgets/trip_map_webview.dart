import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/services/map_payload_store.dart';
import 'package:raillog/src/services/trip_map_service.dart';
import 'package:webview_flutter/webview_flutter.dart' as mobile;
import 'package:webview_windows/webview_windows.dart' as windows;

class TripMapWebView extends StatelessWidget {
  const TripMapWebView({
    super.key,
    required this.html,
    this.updateScript,
    required this.backgroundColor,
    this.onOpenTrip,
    this.onOpenEntity,
    this.absorbGestures = false,
  });

  final String html;

  /// 只更新覆盖物（线路、站点圆点）用的 JS 表达式。页面已经加载时执行它，
  /// 不再重载整份 [html]；与 [html] 同时变化时以重新加载页面为准。
  final String? updateScript;
  final Color backgroundColor;

  /// 弹窗里点了某趟行程时回调；为空时弹窗行不可点。
  final ValueChanged<TripMapTripRef>? onOpenTrip;

  /// 弹窗里点了线路名或站名时回调；为空时名称只是普通文字。
  final ValueChanged<TripMapEntityRef>? onOpenEntity;

  /// 是否让 WebView 独占地图区域内的手势。
  ///
  /// 内嵌在可滚动页面里时必须打开：否则纵向拖动会被外层滚动视图抢走，
  /// 地图上的点击/拖动也容易收不到。全屏地图页不需要。
  final bool absorbGestures;

  @override
  Widget build(BuildContext context) {
    Widget view;
    if (Platform.isWindows) {
      view = _WindowsWebView(
        html: html,
        updateScript: updateScript,
        backgroundColor: backgroundColor,
        onOpenTrip: onOpenTrip,
        onOpenEntity: onOpenEntity,
      );
    } else if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
      view = _MobileWebView(
        html: html,
        updateScript: updateScript,
        backgroundColor: backgroundColor,
        onOpenTrip: onOpenTrip,
        onOpenEntity: onOpenEntity,
        absorbGestures: absorbGestures,
      );
    } else {
      return const _WebViewError(message: '当前平台暂不支持地图视图');
    }
    if (!absorbGestures) return ExcludeFocus(child: view);
    // 鼠标滚轮在地图上滚动时，PointerSignal 会同时发给 WebView 和祖先滚动视图，
    // 结果是地图缩放、页面也跟着滚。这里先一步“认领”滚轮信号，让外层滚动视图
    // 收不到这次信号；WebView 自己的 Listener 仍然会收到并缩放地图。
    // 地图不含需要输入文本的控件，也不应进入 Flutter 焦点树：否则退出路由时
    // 焦点可能被恢复到 WebView，触发软键盘并把地图的视口高度一起改掉。
    return ExcludeFocus(
      child: Listener(
        onPointerSignal: (event) {
          if (event is PointerScrollEvent) {
            GestureBinding.instance.pointerSignalResolver.register(
              event,
              (_) {},
            );
          }
        },
        child: view,
      ),
    );
  }
}

class _WindowsWebView extends StatefulWidget {
  const _WindowsWebView({
    required this.html,
    this.updateScript,
    required this.backgroundColor,
    this.onOpenTrip,
    this.onOpenEntity,
  });

  final String html;
  final String? updateScript;
  final Color backgroundColor;
  final ValueChanged<TripMapTripRef>? onOpenTrip;
  final ValueChanged<TripMapEntityRef>? onOpenEntity;

  @override
  State<_WindowsWebView> createState() => _WindowsWebViewState();
}

class _WindowsWebViewState extends State<_WindowsWebView> {
  final windows.WebviewController _controller = windows.WebviewController();
  final MapPayloadStore _payloads = MapPayloadStore();
  StreamSubscription<dynamic>? _messageSubscription;
  Object? _error;
  bool _ready = false;
  String? _appliedUpdateScript;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    try {
      final version = await windows.WebviewController.getWebViewVersion();
      if (version == null) {
        throw StateError('未安装 Microsoft Edge WebView2 Runtime');
      }
      await _controller.initialize();
      _messageSubscription = _controller.webMessage.listen(_onWebMessage);
      await _controller.setBackgroundColor(widget.backgroundColor);
      await _controller.setPopupWindowPolicy(
        windows.WebviewPopupWindowPolicy.deny,
      );
      // 先把 Webview 挂上去再装载内容：装载出问题时能看到底色或错误，而不是一直转圈
      if (mounted) setState(() {});
      await _reload();
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  void _onWebMessage(dynamic message) {
    _dispatchHostMessage(
      message,
      onOpenTrip: widget.onOpenTrip,
      onOpenEntity: widget.onOpenEntity,
      onReady: _onReady,
    );
  }

  void _onReady() {
    _ready = true;
    _flushUpdate();
  }

  Future<void> _flushUpdate() async {
    final script = widget.updateScript;
    if (!_ready || script == null || script == _appliedUpdateScript) return;
    _appliedUpdateScript = script;
    try {
      await _controller.executeScript(script);
    } catch (_) {
      if (_appliedUpdateScript == script) _appliedUpdateScript = null;
    }
  }

  Future<void> _reload() async {
    try {
      await _load();
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  /// 见 [MapPayloadStore]：WebView2 的 `NavigateToString` 吃不下大段 HTML，
  /// 这里落盘后用 `file://` 加载。
  Future<void> _load() async {
    _ready = false;
    _appliedUpdateScript = null;
    final file = await _payloads.write(widget.html);
    if (file == null || !mounted) return; // 有更新的内容在排队，或页面已销毁
    await _controller.loadUrl(Uri.file(file.path).toString());
  }

  @override
  void didUpdateWidget(covariant _WindowsWebView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.backgroundColor != widget.backgroundColor &&
        _controller.value.isInitialized) {
      _controller.setBackgroundColor(widget.backgroundColor);
    }
    if (oldWidget.html != widget.html &&
        _controller.value.isInitialized) {
      _reload();
    } else if (oldWidget.updateScript != widget.updateScript) {
      _flushUpdate();
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    if (error != null) return _WebViewError(message: error.toString());
    if (!_controller.value.isInitialized) {
      return const Center(child: CircularProgressIndicator());
    }
    return windows.Webview(
      _controller,
      permissionRequested: (_, _, _) async =>
          windows.WebviewPermissionDecision.deny,
    );
  }

  @override
  void dispose() {
    _messageSubscription?.cancel();
    _controller.dispose();
    _payloads.dispose();
    super.dispose();
  }
}

class _MobileWebView extends StatefulWidget {
  const _MobileWebView({
    required this.html,
    this.updateScript,
    required this.backgroundColor,
    this.onOpenTrip,
    this.onOpenEntity,
    required this.absorbGestures,
  });

  final String html;
  final String? updateScript;
  final Color backgroundColor;
  final ValueChanged<TripMapTripRef>? onOpenTrip;
  final ValueChanged<TripMapEntityRef>? onOpenEntity;
  final bool absorbGestures;

  @override
  State<_MobileWebView> createState() => _MobileWebViewState();
}

class _MobileWebViewState extends State<_MobileWebView> {
  late final mobile.WebViewController _controller;
  final MapPayloadStore _payloads = MapPayloadStore();
  bool _loaded = false;
  bool _inlineFallback = false;
  bool _ready = false;
  String? _appliedUpdateScript;

  @override
  void initState() {
    super.initState();
    _controller = mobile.WebViewController()
      ..setJavaScriptMode(mobile.JavaScriptMode.unrestricted)
      ..setBackgroundColor(widget.backgroundColor);
    if (Platform.isAndroid) {
      _controller.setNavigationDelegate(
        mobile.NavigationDelegate(
          onPageFinished: (_) => _loaded = true,
          onWebResourceError: _onWebResourceError,
        ),
      );
    }
    _initialize();
  }

  /// 频道要在装载页面前注册，否则脚本里 `window.TripMapBridge` 不存在。
  Future<void> _initialize() async {
    try {
      await _controller.addJavaScriptChannel(
        'TripMapBridge',
        onMessageReceived: (message) {
          _dispatchHostMessage(
            message.message,
            onOpenTrip: widget.onOpenTrip,
            onOpenEntity: widget.onOpenEntity,
            onReady: _onReady,
          );
        },
      );
    } catch (_) {
      // 注册失败也照常显示地图，只是弹窗行点不动。
    }
    await _load();
  }

  /// 安卓落盘后用 `file://` 加载：`loadHtmlString` 会退化成 data URL 走 Binder，
  /// 上限约 1 MB（见 [MapPayloadStore]）。iOS/macOS 的 WKWebView 没有这个上限，
  /// 保持原来的字符串加载不动。
  Future<void> _load() async {
    _loaded = false;
    _inlineFallback = false;
    _ready = false;
    _appliedUpdateScript = null;
    if (!Platform.isAndroid) {
      await _controller.loadHtmlString(widget.html);
      return;
    }
    final file = await _payloads.write(widget.html);
    if (file == null || !mounted) return; // 有更新的内容在排队，或页面已销毁
    await _controller.loadFile(file.path);
  }

  void _onReady() {
    _ready = true;
    _flushUpdate();
  }

  Future<void> _flushUpdate() async {
    final script = widget.updateScript;
    if (!_ready || script == null || script == _appliedUpdateScript) return;
    _appliedUpdateScript = script;
    try {
      await _controller.runJavaScript(script);
    } catch (_) {
      if (_appliedUpdateScript == script) _appliedUpdateScript = null;
    }
  }

  /// 极少数设备可能不给 `file://` 权限，这时退回原来的字符串加载：
  /// 小地图照旧能显示，大地图至少不会比改动前更差（只退一次，不来回切）。
  void _onWebResourceError(mobile.WebResourceError error) {
    if (_loaded || _inlineFallback || error.isForMainFrame != true) return;
    _inlineFallback = true;
    _ready = false;
    _appliedUpdateScript = null;
    _controller.loadHtmlString(widget.html);
  }

  @override
  void didUpdateWidget(covariant _MobileWebView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.backgroundColor != widget.backgroundColor) {
      _controller.setBackgroundColor(widget.backgroundColor);
    }
    if (oldWidget.html != widget.html) {
      _load();
    } else if (oldWidget.updateScript != widget.updateScript) {
      _flushUpdate();
    }
  }

  @override
  void dispose() {
    _payloads.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => mobile.WebViewWidget(
    controller: _controller,
    gestureRecognizers: widget.absorbGestures
        ? {Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new)}
        : const {},
  );
}

/// WebView 两侧传来的都是同一段 JSON 文本：移动端走 JavaScriptChannel，
/// Windows 走 WebView2 的 web 消息（插件已解一层 JSON）。解析不了一律忽略，
/// 地图不该因为一条坏消息而崩。
void _dispatchHostMessage(
  Object? message, {
  ValueChanged<TripMapTripRef>? onOpenTrip,
  ValueChanged<TripMapEntityRef>? onOpenEntity,
  VoidCallback? onReady,
}) {
  final decoded = _decodeMessage(message);
  if (decoded == null) return;
  final type = decoded['type'];
  if (type == 'ready') {
    onReady?.call();
  } else if (type == 'openTrip') {
    final trip = _tripFromDecoded(decoded);
    if (trip != null) onOpenTrip?.call(trip);
  } else if (type == 'openEntity') {
    final entity = _entityFromDecoded(decoded);
    if (entity != null) onOpenEntity?.call(entity);
  }
}

Map? _decodeMessage(Object? message) {
  Object? decoded = message;
  if (decoded is String) {
    try {
      decoded = jsonDecode(decoded);
    } catch (_) {
      return null;
    }
  }
  return decoded is Map ? decoded : null;
}

TripMapTripRef? _tripFromDecoded(Map decoded) {
  final tripId = (decoded['tripId'] as num?)?.toInt();
  final ticketId = (decoded['ticketId'] as num?)?.toInt();
  if (tripId == null && ticketId == null) return null;
  return TripMapTripRef(tripId: tripId, ticketId: ticketId);
}

TripMapEntityRef? _entityFromDecoded(Map decoded) {
  final name = (decoded['name'] as String?)?.trim() ?? '';
  if (name.isEmpty) return null;
  final type = switch (decoded['entityType']) {
    'station' => TripMapEntityType.station,
    'route' => TripMapEntityType.route,
    _ => null,
  };
  if (type == null) return null;
  return TripMapEntityRef(type: type, name: name);
}

class _WebViewError extends StatelessWidget {
  const _WebViewError({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.map_outlined,
            size: 40,
            color: Theme.of(context).colorScheme.error,
          ),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center),
        ],
      ),
    ),
  );
}
