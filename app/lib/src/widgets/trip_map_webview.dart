import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/services/map_payload_store.dart';
import 'package:raillog/src/services/trip_map_service.dart';
import 'package:webview_flutter/webview_flutter.dart' as mobile;
import 'package:webview_windows/webview_windows.dart' as windows;

/// 一次地图视图请求：页面壳与完整状态脚本。
///
/// 同一 `sessionKey` 的地图页共用一份已加载的 WebView。壳不同才重载 HTML，
/// 否则只在已有页面上执行 [stateScript] 更新底图设置与覆盖物。
class TripMapViewRequest {
  const TripMapViewRequest({
    required this.shellId,
    required this.stateScript,
    required this.htmlBuilder,
    required this.backgroundColor,
    required this.absorbGestures,
    this.onOpenTrip,
    this.onOpenEntity,
  });

  final String shellId;
  final String stateScript;
  final String Function() htmlBuilder;
  final Color backgroundColor;
  final bool absorbGestures;
  final ValueChanged<TripMapTripRef>? onOpenTrip;
  final ValueChanged<TripMapEntityRef>? onOpenEntity;
}

class TripMapWebView extends StatefulWidget {
  const TripMapWebView({
    super.key,
    required this.sessionKey,
    required this.shellId,
    required this.stateScript,
    required this.htmlBuilder,
    required this.backgroundColor,
    this.onOpenTrip,
    this.onOpenEntity,
    this.absorbGestures = false,
  });

  /// 共用同一条 WebView 会话的键；静态全量地图与行程详情地图各用一条。
  final String sessionKey;

  /// HTML 页面壳的标识；与已加载页面壳不同时才重载 HTML。
  final String shellId;

  /// 完整状态的 JS 表达式，幂等地更新底图设置与覆盖物。
  final String stateScript;

  /// 仅在需要装载页面壳时调用，避免每次进入地图页都生成数 MB 的 HTML。
  final String Function() htmlBuilder;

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
  State<TripMapWebView> createState() => _TripMapWebViewState();
}

class _TripMapWebViewState extends State<TripMapWebView> {
  late _TripMapSession _session;
  late _TripMapBinding _binding;

  @override
  void initState() {
    super.initState();
    _session = _TripMapSession.of(widget.sessionKey);
    _binding = _TripMapBinding(_request());
    _session.attach(_binding);
    _session.addListener(_onSessionChanged);
  }

  @override
  void didUpdateWidget(covariant TripMapWebView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sessionKey != widget.sessionKey) {
      _session.removeListener(_onSessionChanged);
      _session.detach(_binding);
      _session = _TripMapSession.of(widget.sessionKey);
      _binding = _TripMapBinding(_request());
      _session.attach(_binding);
      _session.addListener(_onSessionChanged);
      return;
    }
    _binding.request = _request();
    _session.update(_binding);
  }

  @override
  void dispose() {
    _session.removeListener(_onSessionChanged);
    _session.detach(_binding);
    super.dispose();
  }

  void _onSessionChanged() {
    if (mounted) setState(() {});
  }

  TripMapViewRequest _request() => TripMapViewRequest(
    shellId: widget.shellId,
    stateScript: widget.stateScript,
    htmlBuilder: widget.htmlBuilder,
    backgroundColor: widget.backgroundColor,
    absorbGestures: widget.absorbGestures,
    onOpenTrip: widget.onOpenTrip,
    onOpenEntity: widget.onOpenEntity,
  );

  @override
  Widget build(BuildContext context) {
    final supported =
        Platform.isWindows ||
        Platform.isAndroid ||
        Platform.isIOS ||
        Platform.isMacOS;
    if (!supported) {
      return const _WebViewError(message: '当前平台暂不支持地图视图');
    }
    final error = _session.error;
    final isActive = _session.isActive(_binding);
    Widget child;
    if (error != null && isActive) {
      child = _WebViewError(message: error.toString());
    } else if (_session.canShowView(_binding)) {
      child = _session.buildView(absorbGestures: widget.absorbGestures);
    } else if (isActive && !_session.engineReady) {
      child = const Center(child: CircularProgressIndicator());
    } else {
      child = ColoredBox(color: widget.backgroundColor);
    }
    if (!widget.absorbGestures) return ExcludeFocus(child: child);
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
        child: child,
      ),
    );
  }
}

class _TripMapBinding {
  _TripMapBinding(this.request);

  TripMapViewRequest request;
}

/// 一条地图 WebView 会话：持有原生 WebView，并在多个地图页之间交接视图。
class _TripMapSession extends ChangeNotifier {
  _TripMapSession._(this.key);

  static final Map<String, _TripMapSession> _sessions = {};

  static _TripMapSession of(String key) =>
      _sessions.putIfAbsent(key, () => _TripMapSession._(key));

  /// 视图的 attach/update/detach 都发生在构建或销毁阶段，直接通知会让其他
  /// 地图页在构建期间 setState；构建期统一推迟到本帧结束后再通知。
  void _notify() {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!_disposed) notifyListeners();
      });
      return;
    }
    notifyListeners();
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  final String key;
  final List<_TripMapBinding> _bindings = [];
  _TripMapEngine? _engine;
  _TripMapBinding? _active;
  _TripMapBinding? _viewBinding;
  String? _loadedShellId;
  String? _appliedStateScript;
  bool _engineInitialized = false;
  bool _engineFailed = false;
  bool _pageReady = false;
  Object? _error;
  int _handoffToken = 0;
  int _loadToken = 0;

  bool get engineReady => _engineInitialized && !_engineFailed;
  Object? get error => _error;

  bool isActive(_TripMapBinding binding) => _active == binding;

  bool canShowView(_TripMapBinding binding) =>
      _viewBinding == binding && engineReady && _error == null;

  Widget buildView({required bool absorbGestures}) =>
      _engine!.buildView(absorbGestures: absorbGestures);

  void attach(_TripMapBinding binding) {
    if (_bindings.contains(binding)) return;
    _bindings.add(binding);
    _activateTop(handoff: true);
  }

  void update(_TripMapBinding binding) {
    if (!_bindings.contains(binding)) return;
    if (_active == binding) {
      final engine = _engine;
      if (engine != null && _engineInitialized) {
        unawaited(engine.setBackgroundColor(binding.request.backgroundColor));
      }
      unawaited(_syncPageForActive());
    }
  }

  void detach(_TripMapBinding binding) {
    if (!_bindings.remove(binding)) return;
    if (_active == binding) {
      _active = null;
      _handoffToken++;
      _activateTop(handoff: false);
    }
  }

  void _activateTop({required bool handoff}) {
    final top = _bindings.isEmpty ? null : _bindings.last;
    _active = top;
    if (top == null) {
      _viewBinding = null;
      _notify();
      return;
    }
    _ensureEngine(top);
    final engine = _engine;
    if (engine != null && _engineInitialized) {
      unawaited(engine.setBackgroundColor(top.request.backgroundColor));
    }
    if (handoff && _viewBinding != null && _viewBinding != top) {
      // 旧页面还挂在树上，先让它把平台视图卸下来，再把同一个原生 WebView
      // 交给新页面，避免两个平台视图同时引用一个原生控件。
      _viewBinding = null;
      _notify();
      final token = ++_handoffToken;
      unawaited(_handoffTo(top, token));
      return;
    }
    _viewBinding = top;
    _notify();
    unawaited(_syncPageForActive());
  }

  Future<void> _handoffTo(_TripMapBinding target, int token) async {
    await _waitFrames();
    if (token != _handoffToken || _active != target) return;
    _viewBinding = target;
    _notify();
    await _syncPageForActive();
  }

  Future<void> _waitFrames() async {
    // 等旧视图重建为占位并把平台视图 dispose 掉。
    await SchedulerBinding.instance.endOfFrame;
    await SchedulerBinding.instance.endOfFrame;
  }

  void _ensureEngine(_TripMapBinding binding) {
    if (_engine != null) return;
    final engine = _createEngine();
    _engine = engine;
    unawaited(
      engine
          .initialize(
            backgroundColor: binding.request.backgroundColor,
            onMessage: _onEngineMessage,
            onReady: _onPageReady,
          )
          .then((_) {
            if (!identical(_engine, engine)) return;
            _engineInitialized = true;
            _notify();
            unawaited(_syncPageForActive());
          })
          .catchError((Object error) {
            if (!identical(_engine, engine)) return;
            _engineFailed = true;
            _error = error;
            _notify();
          }),
    );
  }

  _TripMapEngine _createEngine() {
    if (Platform.isWindows) return _WindowsMapEngine();
    return _MobileMapEngine();
  }

  Future<void> _syncPageForActive() async {
    final binding = _active;
    final engine = _engine;
    if (binding == null ||
        engine == null ||
        !_engineInitialized ||
        _engineFailed) {
      return;
    }
    final request = binding.request;
    if (_loadedShellId != request.shellId) {
      final shellId = request.shellId;
      final token = ++_loadToken;
      _loadedShellId = shellId;
      _appliedStateScript = request.stateScript;
      _pageReady = false;
      _notify();
      try {
        final html = request.htmlBuilder();
        await engine.loadHtml(html);
      } catch (error) {
        if (token == _loadToken) {
          _error = error;
          _notify();
        }
      }
      return;
    }
    _applyStateIfNeeded();
  }

  void _onPageReady() {
    _pageReady = true;
    _applyStateIfNeeded();
    _notify();
  }

  void _applyStateIfNeeded() {
    final binding = _active;
    final engine = _engine;
    if (binding == null || engine == null || !_pageReady) return;
    final script = binding.request.stateScript;
    if (script == _appliedStateScript) return;
    _appliedStateScript = script;
    unawaited(
      engine.runScript(script).catchError((Object error) {
        // 页面切换或脚本失败不该让宿主崩掉，下一次状态变化再重试。
        if (_appliedStateScript == script) _appliedStateScript = null;
      }),
    );
  }

  void _onEngineMessage(dynamic message) {
    final decoded = _decodeMessage(message);
    if (decoded == null) return;
    if (decoded['type'] == 'ready') {
      _onPageReady();
      return;
    }
    final binding = _active;
    if (binding == null) return;
    final request = binding.request;
    _dispatchDecodedHostMessage(
      decoded,
      onOpenTrip: request.onOpenTrip,
      onOpenEntity: request.onOpenEntity,
    );
  }
}

abstract class _TripMapEngine {
  Future<void> initialize({
    required Color backgroundColor,
    required void Function(dynamic message) onMessage,
    required VoidCallback onReady,
  });

  Future<void> loadHtml(String html);
  Future<void> runScript(String script);
  Future<void> setBackgroundColor(Color color);
  Widget buildView({required bool absorbGestures});
}

class _WindowsMapEngine implements _TripMapEngine {
  final windows.WebviewController _controller = windows.WebviewController();
  final MapPayloadStore _payloads = MapPayloadStore();

  @override
  Future<void> initialize({
    required Color backgroundColor,
    required void Function(dynamic message) onMessage,
    required VoidCallback onReady,
  }) async {
    final version = await windows.WebviewController.getWebViewVersion();
    if (version == null) {
      throw StateError('未安装 Microsoft Edge WebView2 Runtime');
    }
    await _controller.initialize();
    _controller.webMessage.listen(onMessage);
    await _controller.setBackgroundColor(backgroundColor);
    await _controller.setPopupWindowPolicy(
      windows.WebviewPopupWindowPolicy.deny,
    );
  }

  @override
  Future<void> loadHtml(String html) async {
    final file = await _payloads.write(html);
    if (file == null) return;
    await _controller.loadUrl(Uri.file(file.path).toString());
  }

  @override
  Future<void> runScript(String script) => _controller.executeScript(script);

  @override
  Future<void> setBackgroundColor(Color color) async {
    if (_controller.value.isInitialized) {
      await _controller.setBackgroundColor(color);
    }
  }

  @override
  Widget buildView({required bool absorbGestures}) => windows.Webview(
    _controller,
    permissionRequested: (_, _, _) async =>
        windows.WebviewPermissionDecision.deny,
  );
}

class _MobileMapEngine implements _TripMapEngine {
  late final mobile.WebViewController _controller;
  final MapPayloadStore _payloads = MapPayloadStore();
  bool _loaded = false;
  bool _inlineFallback = false;
  String _currentHtml = '';
  void Function(dynamic message)? _onMessage;

  @override
  Future<void> initialize({
    required Color backgroundColor,
    required void Function(dynamic message) onMessage,
    required VoidCallback onReady,
  }) async {
    _onMessage = onMessage;
    _controller = mobile.WebViewController()
      ..setJavaScriptMode(mobile.JavaScriptMode.unrestricted)
      ..setBackgroundColor(backgroundColor);
    if (Platform.isAndroid) {
      _controller.setNavigationDelegate(
        mobile.NavigationDelegate(
          onPageFinished: (_) => _loaded = true,
          onWebResourceError: _onWebResourceError,
        ),
      );
    }
    try {
      await _controller.addJavaScriptChannel(
        'TripMapBridge',
        onMessageReceived: (message) => _onMessage?.call(message.message),
      );
    } catch (_) {
      // 注册失败也照常显示地图，只是弹窗行点不动。
    }
  }

  @override
  Future<void> loadHtml(String html) async {
    _loaded = false;
    _inlineFallback = false;
    _currentHtml = html;
    // 安卓落盘后用 `file://` 加载：`loadHtmlString` 会退化成 data URL 走 Binder，
    // 上限约 1 MB（见 [MapPayloadStore]）。iOS/macOS 的 WKWebView 没有这个上限。
    if (!Platform.isAndroid) {
      await _controller.loadHtmlString(html);
      return;
    }
    final file = await _payloads.write(html);
    if (file == null) return;
    await _controller.loadFile(file.path);
  }

  /// 极少数设备可能不给 `file://` 权限，这时退回原来的字符串加载。
  void _onWebResourceError(mobile.WebResourceError error) {
    if (_loaded || _inlineFallback || error.isForMainFrame != true) return;
    _inlineFallback = true;
    _controller.loadHtmlString(_currentHtml);
  }

  @override
  Future<void> runScript(String script) => _controller.runJavaScript(script);

  @override
  Future<void> setBackgroundColor(Color color) =>
      _controller.setBackgroundColor(color);

  @override
  Widget buildView({required bool absorbGestures}) => mobile.WebViewWidget(
    controller: _controller,
    gestureRecognizers: absorbGestures
        ? {Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new)}
        : const {},
  );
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

/// WebView 两侧传来的都是同一段 JSON 文本：移动端走 JavaScriptChannel，
/// Windows 走 WebView2 的 web 消息（插件已解一层 JSON）。解析不了一律忽略，
/// 地图不该因为一条坏消息而崩。
void _dispatchDecodedHostMessage(
  Map decoded, {
  ValueChanged<TripMapTripRef>? onOpenTrip,
  ValueChanged<TripMapEntityRef>? onOpenEntity,
}) {
  final type = decoded['type'];
  if (type == 'openTrip') {
    final trip = _tripFromDecoded(decoded);
    if (trip != null) onOpenTrip?.call(trip);
  } else if (type == 'openEntity') {
    final entity = _entityFromDecoded(decoded);
    if (entity != null) onOpenEntity?.call(entity);
  }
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
