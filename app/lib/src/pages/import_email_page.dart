import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/widgets/app_feedback.dart';
import 'package:raillog/src/models/ticket_12306_order.dart';
import 'package:raillog/src/pages/settings/email_connection_settings_page.dart';
import 'package:raillog/src/services/mail_account_settings.dart';
import 'package:raillog/src/services/mail_import_service.dart';
import 'package:raillog/src/services/ticket_order_confirmation.dart';
import 'package:raillog/src/services/trip_import_dedup_service.dart';
import 'package:raillog/src/widgets/app_card.dart';
import 'package:raillog/src/widgets/motion/m3_motion.dart';
import 'package:raillog/src/widgets/ticket_order_selection.dart';

class ImportEmailPage extends StatefulWidget {
  const ImportEmailPage({super.key, this.service, this.existingOrderLookup});

  final MailImportService? service;

  /// 去重用的已有行程读取器；测试里注入假实现，避免碰本地数据库。
  final ExistingOrderLookup? existingOrderLookup;

  @override
  State<ImportEmailPage> createState() => _ImportEmailPageState();
}

class _ImportEmailPageState extends State<ImportEmailPage> {
  late final MailImportService _service =
      widget.service ?? const MailImportService();
  late final ExistingOrderLookup _existingOrderLookup =
      widget.existingOrderLookup ??
      TripImportDedupService.findExistingOrderKeys;
  MailAccountConfig? _config;
  List<Ticket12306Order> _orders = const [];
  final Set<String> _selectedKeys = {};
  final Set<String> _importedKeys = {};
  Set<String> _existingKeys = const {};
  bool _loadingConfig = true;
  bool _loadingTickets = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  String? _nextCursor;
  int _loadedMessageCount = 0;
  int _requestId = 0;
  bool _importing = false;
  int? _preparingPosition;
  String? _message;
  bool _messageIsError = false;

  bool get _isConfigured => _config?.isComplete ?? false;

  List<Ticket12306Order> get _selectableOrders => _orders
      .where(
        (order) => order.canImport && !_importedKeys.contains(order.dedupKey),
      )
      .toList(growable: false);

  /// 「全选」只勾这些；已有行程留给用户自己决定要不要再导入。
  List<Ticket12306Order> get _autoSelectableOrders => _selectableOrders
      .where((order) => !_existingKeys.contains(order.dedupKey))
      .toList(growable: false);

  int get _existingCount => _selectableOrders
      .where((order) => _existingKeys.contains(order.dedupKey))
      .length;

  Future<Set<String>> _lookupExisting(List<Ticket12306Order> orders) async {
    try {
      return await _existingOrderLookup(orders);
    } catch (_) {
      // 本地库读取失败只影响标记，不该阻断导入。
      return const {};
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final config = await MailAccountSettings.load();
    if (!mounted) return;
    setState(() {
      _config = config;
      _loadingConfig = false;
    });
    if (_isConfigured) await _loadTickets();
  }

  /// 重新读取邮箱：清空已加载的车票并从第一页开始。
  Future<void> _loadTickets() async {
    final config = _config;
    if (!_isConfigured || config == null || _loadingTickets) return;
    final requestId = ++_requestId;
    setState(() {
      _loadingTickets = true;
      _loadingMore = false;
      _orders = const [];
      _loadedMessageCount = 0;
      _nextCursor = null;
      _hasMore = false;
      _selectedKeys.clear();
      _existingKeys = const {};
      _message = null;
      _messageIsError = false;
    });
    try {
      final page = await _service.listMessagePage(config);
      if (!mounted || requestId != _requestId) return;
      await _applyPage(config, page, requestId);
    } catch (error) {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _messageIsError = true;
        _message = '读取邮件失败：$error';
      });
    } finally {
      if (mounted && requestId == _requestId) {
        setState(() => _loadingTickets = false);
      }
    }
  }

  Future<void> _loadMoreTickets() async {
    final config = _config;
    if (!_isConfigured ||
        config == null ||
        _loadingTickets ||
        _loadingMore ||
        !_hasMore ||
        _importing) {
      return;
    }
    final requestId = _requestId;
    setState(() {
      _loadingMore = true;
      _messageIsError = false;
    });
    try {
      final page = await _service.listMessagePage(config, cursor: _nextCursor);
      if (!mounted || requestId != _requestId) return;
      await _applyPage(config, page, requestId);
    } catch (error) {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _messageIsError = true;
        _message = '加载更多邮件失败：$error';
      });
    } finally {
      if (mounted && requestId == _requestId) {
        setState(() => _loadingMore = false);
      }
    }
  }

  Future<void> _applyPage(
    MailAccountConfig config,
    MailMessagePage page,
    int requestId,
  ) async {
    var orders = _orders;
    var addedOrders = const <Ticket12306Order>[];
    if (page.messages.isNotEmpty) {
      setState(() => _message = '正在解析 ${page.messages.length} 封 12306 邮件...');
      final batches = await _service.fetchTickets(config, page.messages);
      if (!mounted || requestId != _requestId) return;
      final ordersByKey = <String, Ticket12306Order>{
        for (final order in _orders) order.dedupKey: order,
      };
      final added = <Ticket12306Order>[];
      for (final batch in batches) {
        for (final order in batch.orders) {
          // 同一张票可能同时出现在支付通知和退票/改签通知里；
          // 先加载的较新邮件优先，旧邮件不覆盖已有状态。
          if (ordersByKey.containsKey(order.dedupKey)) continue;
          ordersByKey[order.dedupKey] = order;
          added.add(order);
        }
      }
      orders = ordersByKey.values.toList()
        ..sort((a, b) => b.startTime.compareTo(a.startTime));
      addedOrders = added;
    }
    final existingKeys = await _lookupExisting(addedOrders);
    if (!mounted || requestId != _requestId) return;
    setState(() {
      _orders = orders;
      _existingKeys = {..._existingKeys, ...existingKeys};
      _loadedMessageCount += page.messages.length;
      _nextCursor = page.nextCursor;
      _hasMore = page.hasMore;
      _messageIsError = false;
      _message = _pageMessage(pageEmpty: page.messages.isEmpty);
    });
  }

  String _pageMessage({required bool pageEmpty}) {
    if (pageEmpty && _hasMore) {
      return _orders.isEmpty
          ? '当前这一批邮件中没有找到 12306 购票通知，可继续加载更早邮件'
          : '当前这一批邮件中没有新的 12306 购票通知，可继续加载更早邮件';
    }
    if (_orders.isEmpty) {
      return _loadedMessageCount == 0
          ? '近两年没有找到 12306 购票通知邮件'
          : '已读取 $_loadedMessageCount 封 12306 邮件，但没有解析出车票';
    }
    return '已读取 $_loadedMessageCount 封邮件，找到 ${_orders.length} 张车票';
  }

  Future<void> _openSettings() async {
    final previous = _config;
    await Navigator.of(context).push<void>(
      m3PageRoute(builder: (context) => const EmailConnectionSettingsPage()),
    );
    if (!mounted) return;
    final config = await MailAccountSettings.load();
    if (!mounted || _sameConfig(previous, config)) return;

    _requestId++;
    setState(() {
      _config = config;
      _loadingConfig = false;
      _loadingTickets = false;
      _loadingMore = false;
      _orders = const [];
      _loadedMessageCount = 0;
      _nextCursor = null;
      _hasMore = false;
      _selectedKeys.clear();
      _importedKeys.clear();
      _existingKeys = const {};
      _message = null;
      _messageIsError = false;
    });
    if (_isConfigured) await _loadTickets();
  }

  bool _sameConfig(MailAccountConfig? first, MailAccountConfig? second) {
    if (first == null || second == null) return first == second;
    return first.emailAddress == second.emailAddress &&
        first.password == second.password &&
        first.host == second.host &&
        first.port == second.port &&
        first.protocol == second.protocol &&
        first.useTls == second.useTls;
  }

  void _toggleOrder(Ticket12306Order order, bool? selected) {
    if (_loadingTickets ||
        _loadingMore ||
        !order.canImport ||
        _importedKeys.contains(order.dedupKey)) {
      return;
    }
    setState(() {
      if (selected == true) {
        _selectedKeys.add(order.dedupKey);
      } else {
        _selectedKeys.remove(order.dedupKey);
      }
    });
  }

  void _toggleAll(bool? selected) {
    if (_loadingTickets || _loadingMore) return;
    setState(() {
      if (selected == true) {
        // 已有行程不默认勾选，用户手动勾过的保留。
        _selectedKeys.addAll(
          _autoSelectableOrders.map((order) => order.dedupKey),
        );
      } else {
        _selectedKeys.clear();
      }
    });
  }

  Future<void> _importSelected() async {
    if (_importing || _loadingTickets || _loadingMore) return;
    final selected = _orders
        .where((order) => _selectedKeys.contains(order.dedupKey))
        .toList(growable: false);
    if (selected.isEmpty) return;

    setState(() {
      _importing = true;
      _message = null;
      _messageIsError = false;
    });

    try {
      final result = await runTicketImport(
        context: context,
        orders: selected,
        onPreparing: (position) {
          if (!mounted) return;
          setState(() => _preparingPosition = position);
        },
        onImported: (order) {
          if (!mounted) return;
          setState(() {
            _importedKeys.add(order.dedupKey);
            _selectedKeys.remove(order.dedupKey);
          });
        },
      );
      if (!mounted) return;

      if (result.completed) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ticketImportOutcomeMessage(result))),
        );
        Navigator.of(context).pop(true);
        return;
      }
      setState(() {
        _messageIsError = false;
        _message = ticketImportOutcomeMessage(result);
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _messageIsError = true;
        _message = '导入失败：$error';
      });
    } finally {
      if (mounted) {
        setState(() {
          _importing = false;
          _preparingPosition = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final horizontalPadding = AppLayout.horizontalFor(width);
    final selectable = _selectableOrders;
    final autoSelectable = _autoSelectableOrders;
    final allSelected =
        autoSelectable.isNotEmpty &&
        autoSelectable.every((order) => _selectedKeys.contains(order.dedupKey));

    return Scaffold(
      appBar: AppBar(title: const Text('从邮箱导入'), scrolledUnderElevation: 0),
      body: _loadingConfig
          ? const Center(child: AppInlineSpinner())
          : !_isConfigured
          ? TicketImportSetupPrompt(
              icon: Icons.alternate_email,
              title: '尚未配置邮箱连接',
              message: '配置邮箱服务器与授权码 / 应用密码后，即可读取 12306 购票通知',
              onOpenSettings: _openSettings,
            )
          : RefreshIndicator(
              onRefresh: _loadTickets,
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  horizontalPadding,
                  16,
                  horizontalPadding,
                  112,
                ),
                children: [
                  TicketImportAccountCard(
                    icon: Icons.mark_email_read_outlined,
                    title: _config!.emailAddress,
                    subtitle:
                        '${_config!.protocol.label} · ${_config!.host}:${_config!.port}',
                    onOpenSettings: _openSettings,
                  ),
                  const SizedBox(height: 20),
                  TicketImportStepHeader(
                    icon: Icons.train_outlined,
                    title: '选择待导入车票',
                    trailing: IconButton.filledTonal(
                      tooltip: '重新读取',
                      onPressed: _loadingTickets || _loadingMore || _importing
                          ? null
                          : _loadTickets,
                      icon: _loadingTickets
                          ? const AppButtonSpinner(size: 16)
                          : const Icon(Icons.refresh),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '读取近两年的 12306 通知邮件并自动解析车票，'
                    '每次加载 ${MailImportService.defaultPageSize} 封。'
                    '勾选后逐条确认导入，不会自动写入。'
                    '与已有行程重复的车票会被标记，全选时不会勾选。',
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: colors.onSurfaceVariant),
                  ),
                  const SizedBox(height: 12),
                  if (_message != null) ...[
                    TicketImportMessageBanner(
                      message: _message!,
                      isError: _messageIsError,
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (selectable.isNotEmpty) ...[
                    TicketOrderSelectionToolbar(
                      selectedCount: _selectedKeys.length,
                      selectableCount: selectable.length,
                      allSelected: allSelected,
                      existingCount: _existingCount,
                      enabled: !_importing && !_loadingTickets && !_loadingMore,
                      onToggleAll: _toggleAll,
                    ),
                  ],
                  for (final order in _orders) ...[
                    TicketOrderSelectionTile(
                      order: order,
                      selected: _selectedKeys.contains(order.dedupKey),
                      imported: _importedKeys.contains(order.dedupKey),
                      alreadyExists: _existingKeys.contains(order.dedupKey),
                      enabled: !_importing && !_loadingTickets && !_loadingMore,
                      hideSourceStatus: true,
                      onChanged: order.canImport
                          ? (value) => _toggleOrder(order, value)
                          : null,
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (_loadingTickets)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 24),
                      child: Center(child: AppInlineSpinner()),
                    ),
                  if (_loadingMore)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 16),
                      child: Center(child: AppInlineSpinner()),
                    )
                  else if (_hasMore && !_loadingTickets)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Center(
                        child: OutlinedButton.icon(
                          onPressed: _importing ? null : _loadMoreTickets,
                          icon: const Icon(Icons.expand_more),
                          label: const Text('加载更多邮件'),
                        ),
                      ),
                    ),
                  if (_orders.isEmpty && !_loadingTickets && !_hasMore)
                    TicketImportEmptyState(
                      title: '暂无可导入车票',
                      hint: '仅读取近两年内 12306 发件人或带转发标记的通知邮件',
                      actionLabel: '重新读取',
                      onAction: _loadTickets,
                    ),
                ],
              ),
            ),
      bottomNavigationBar: _selectedKeys.isEmpty
          ? null
          : TicketImportActionBar(
              selectedCount: _selectedKeys.length,
              preparingPosition: _preparingPosition,
              isImporting: _importing,
              onStart: _importSelected,
              horizontalPadding: horizontalPadding,
            ),
    );
  }
}
