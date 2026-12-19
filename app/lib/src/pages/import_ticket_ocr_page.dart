import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/widgets/app_dialog.dart';
import 'package:raillog/src/widgets/app_feedback.dart';
import 'package:raillog/src/models/ticket_12306_order.dart';
import 'package:raillog/src/pages/settings/ticket_ocr_settings_page.dart';
import 'package:raillog/src/services/ticket_ocr_import_service.dart';
import 'package:raillog/src/services/ticket_order_confirmation.dart';
import 'package:raillog/src/services/train_ticket_ocr_service.dart';
import 'package:raillog/src/services/trip_import_dedup_service.dart';
import 'package:raillog/src/widgets/app_card.dart';
import 'package:raillog/src/widgets/motion/m3_motion.dart';
import 'package:raillog/src/widgets/ticket_order_selection.dart';

class ImportTicketOcrPage extends StatefulWidget {
  const ImportTicketOcrPage({
    super.key,
    this.importer,
    this.pickImages,
    this.takePhoto,
    this.existingOrderLookup,
  });

  /// 测试里注入假实现，避免真实调用 OCR 服务商。
  final TicketOcrImportService? importer;

  /// 测试里注入假实现，避免真实打开系统图片选择器与相机。
  final Future<List<TicketImageFile>> Function()? pickImages;
  final Future<List<TicketImageFile>> Function()? takePhoto;

  /// 去重用的已有行程读取器；测试里注入假实现，避免碰本地数据库。
  final ExistingOrderLookup? existingOrderLookup;

  @override
  State<ImportTicketOcrPage> createState() => _ImportTicketOcrPageState();
}

class _ImportTicketOcrPageState extends State<ImportTicketOcrPage> {
  late final TicketOcrImportService _importer =
      widget.importer ?? TicketOcrImportService();
  late final ExistingOrderLookup _existingOrderLookup =
      widget.existingOrderLookup ??
      TripImportDedupService.findExistingOrderKeys;
  TrainTicketOcrConfig? _config;
  bool _loadingConfig = true;
  List<Ticket12306Order> _orders = const [];
  final Set<String> _selectedKeys = {};
  final Set<String> _importedKeys = {};
  Set<String> _existingKeys = const {};
  List<String> _failures = const [];
  bool _isRecognizing = false;
  bool _isImporting = false;
  int? _preparingPosition;
  String? _message;
  bool _messageIsError = false;

  bool get _isBusy => _isRecognizing || _isImporting;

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
    _loadConfig();
  }

  Future<void> _loadConfig() async {
    final config = await TicketOcrSettings.loadConfig();
    if (!mounted) return;
    setState(() {
      _config = config;
      _loadingConfig = false;
    });
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push<void>(
      m3PageRoute(builder: (context) => const TicketOcrSettingsPage()),
    );
    if (!mounted) return;
    await _loadConfig();
  }

  Future<void> _pickImages() async {
    if (_isBusy) return;
    await _selectAndRecognize(camera: false);
  }

  Future<void> _takePhoto() async {
    if (_isBusy) return;
    await _selectAndRecognize(camera: true);
  }

  Future<void> _selectAndRecognize({required bool camera}) async {
    final picker = camera
        ? (widget.takePhoto ?? _takeCameraPhoto)
        : (widget.pickImages ?? _pickGalleryImages);
    final List<TicketImageFile> images;
    try {
      images = await picker();
    } on StateError {
      _showError(camera ? '当前平台不支持直接调用相机，请改用选择图片' : '当前平台不支持选择图片');
      return;
    } on PlatformException catch (error) {
      _showError(
        '${camera ? '无法打开相机' : '无法打开图片选择器'}：'
        '${error.message ?? error.code}',
      );
      return;
    } catch (error) {
      _showError('${camera ? '拍照' : '选择图片'}失败：$error');
      return;
    }
    if (images.isEmpty || !mounted) return;
    await _recognizeImages(images);
  }

  Future<List<TicketImageFile>> _pickGalleryImages() async {
    final files = await ImagePicker().pickMultiImage(
      imageQuality: 88,
      maxWidth: 2400,
    );
    return _readImages(files);
  }

  Future<List<TicketImageFile>> _takeCameraPhoto() async {
    final file = await ImagePicker().pickImage(
      source: ImageSource.camera,
      imageQuality: 88,
      maxWidth: 2400,
    );
    return file == null ? const [] : _readImages([file]);
  }

  Future<List<TicketImageFile>> _readImages(List<XFile> files) async {
    final images = <TicketImageFile>[];
    for (final file in files) {
      images.add(
        TicketImageFile(name: file.name, bytes: await file.readAsBytes()),
      );
    }
    return images;
  }

  void _showError(String message) {
    if (!mounted) return;
    setState(() {
      _message = message;
      _messageIsError = true;
    });
  }

  Future<void> _recognizeImages(List<TicketImageFile> images) async {
    final config = _config;
    if (config == null || !config.isComplete) return;
    setState(() {
      _isRecognizing = true;
      _message = '正在识别 ${images.length} 张图片...';
      _messageIsError = false;
      _failures = const [];
      _selectedKeys.clear();
      _importedKeys.clear();
    });
    List<Ticket12306Order>? autoStart;
    try {
      final batch = await _importer.importImages(
        images,
        config,
        onProgress: (current, total) {
          if (!mounted) return;
          setState(() => _message = '正在识别第 $current/$total 张图片...');
        },
      );
      if (!mounted) return;
      final existingKeys = await _lookupExisting(batch.orders);
      if (!mounted) return;
      setState(() {
        _orders = batch.orders;
        _existingKeys = existingKeys;
        _failures = batch.failures;
        _messageIsError = batch.orders.isEmpty;
        _message = _describeBatch(batch);
        final importable = batch.orders
            .where((order) => order.canImport)
            .toList(growable: false);
        if (importable.length == 1 &&
            !existingKeys.contains(importable.single.dedupKey)) {
          // 只有一条可导入行程、且本地还没有它时，跳过列表直接进入逐条确认。
          _selectedKeys.add(importable.single.dedupKey);
          autoStart = importable;
        }
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _messageIsError = true;
          _message = '识别失败：$error';
        });
      }
    } finally {
      if (mounted) setState(() => _isRecognizing = false);
    }
    final ordersToStart = autoStart;
    if (ordersToStart != null && mounted) await _startImport(ordersToStart);
  }

  String _describeBatch(TicketOcrImportBatch batch) {
    if (batch.orders.isEmpty) {
      return batch.failures.isEmpty ? '没有识别到可导入车票' : '没有从所选图片中识别出可导入行程';
    }
    final importableCount = batch.orders
        .where((order) => order.canImport)
        .length;
    final parts = ['已识别 ${batch.imageCount} 张图片，可导入 $importableCount 条行程'];
    if (batch.failures.isNotEmpty) {
      parts.add('${batch.failures.length} 张图片无法识别');
    }
    return parts.join('；');
  }

  Future<void> _startImport(List<Ticket12306Order> orders) async {
    if (orders.isEmpty || _isImporting) return;

    setState(() {
      _isImporting = true;
      _message = null;
      _messageIsError = false;
    });
    try {
      final result = await runTicketImport(
        context: context,
        orders: orders,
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
        // 取消或部分导入后把未导入的重新勾上，方便直接重试。
        _selectedKeys.addAll(
          orders
              .where((order) => !_importedKeys.contains(order.dedupKey))
              .map((order) => order.dedupKey),
        );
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
          _isImporting = false;
          _preparingPosition = null;
        });
      }
    }
  }

  void _toggleAll(bool? selected) {
    if (_isBusy) return;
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

  void _toggleOrder(Ticket12306Order order, bool? selected) {
    if (_isBusy || !order.canImport || _importedKeys.contains(order.dedupKey)) {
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

  Future<void> _showFailures() async {
    await showAppMessageDialog(
      context,
      title: '无法识别的图片',
      icon: Icons.error_outline,
      isError: true,
      content: SizedBox(
        width: AppLayout.compactMaxWidth,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final failure in _failures)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: SelectableText(failure),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final horizontalPadding = AppLayout.horizontalFor(width);
    final colors = Theme.of(context).colorScheme;
    final config = _config;
    final configured = config != null && config.isComplete;
    final selectable = _selectableOrders;
    final autoSelectable = _autoSelectableOrders;
    final allSelected =
        autoSelectable.isNotEmpty &&
        autoSelectable.every((order) => _selectedKeys.contains(order.dedupKey));
    final selectedOrders = _orders
        .where((order) => _selectedKeys.contains(order.dedupKey))
        .toList(growable: false);

    return Scaffold(
      appBar: AppBar(title: const Text('车票识别'), scrolledUnderElevation: 0),
      body: _loadingConfig
          ? const Center(child: AppInlineSpinner())
          : config == null || !config.isComplete
          ? TicketImportSetupPrompt(
              icon: Icons.document_scanner_outlined,
              title: '尚未配置车票识别服务',
              message: '在设置中选择百度智能云或阿里云并填写密钥后，即可识别车票图片',
              onOpenSettings: _openSettings,
            )
          : ListView(
              padding: EdgeInsets.fromLTRB(
                horizontalPadding,
                16,
                horizontalPadding,
                112,
              ),
              children: [
                _SourceCard(
                  config: config,
                  isBusy: _isBusy,
                  onPickImages: _pickImages,
                  onTakePhoto: _takePhoto,
                  onOpenSettings: _openSettings,
                ),
                const SizedBox(height: 20),
                TicketImportStepHeader(
                  icon: Icons.train_outlined,
                  title: '选择待导入车票',
                  trailing: IconButton.filledTonal(
                    tooltip: '重新选择图片',
                    onPressed: _isBusy ? null : _pickImages,
                    icon: _isRecognizing
                        ? const AppButtonSpinner(size: 16)
                        : const Icon(Icons.refresh),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '识别所选车票图片后勾选车票，逐条确认导入，不会自动写入。'
                  '与已有行程重复的车票会被标记，全选时不会勾选。',
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: colors.onSurfaceVariant),
                ),
                const SizedBox(height: 12),
                if (_isRecognizing) ...[
                  const AppLoadingBar(),
                  const SizedBox(height: 12),
                ],
                if (_message != null) ...[
                  TicketImportMessageBanner(
                    message: _message!,
                    isError: _messageIsError,
                  ),
                  const SizedBox(height: 12),
                ],
                if (_failures.isNotEmpty) ...[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _showFailures,
                      icon: const Icon(Icons.error_outline, size: 18),
                      label: Text('查看 ${_failures.length} 张无法识别的图片'),
                    ),
                  ),
                  const SizedBox(height: 4),
                ],
                if (selectable.isNotEmpty)
                  TicketOrderSelectionToolbar(
                    selectedCount: _selectedKeys.length,
                    selectableCount: selectable.length,
                    allSelected: allSelected,
                    existingCount: _existingCount,
                    enabled: !_isBusy,
                    onToggleAll: _toggleAll,
                  ),
                for (final order in _orders) ...[
                  TicketOrderSelectionTile(
                    order: order,
                    selected: _selectedKeys.contains(order.dedupKey),
                    imported: _importedKeys.contains(order.dedupKey),
                    alreadyExists: _existingKeys.contains(order.dedupKey),
                    enabled: !_isBusy,
                    hideSourceStatus: true,
                    onChanged: order.canImport
                        ? (value) => _toggleOrder(order, value)
                        : null,
                  ),
                  const SizedBox(height: 8),
                ],
                if (_orders.isEmpty && !_isRecognizing)
                  TicketImportEmptyState(
                    title: '暂无可导入车票',
                    hint: '拍摄纸质车票或选择车票图片，车次、站点、席别和票价会自动填入',
                  ),
              ],
            ),
      bottomNavigationBar: !configured || selectedOrders.isEmpty
          ? null
          : TicketImportActionBar(
              selectedCount: selectedOrders.length,
              preparingPosition: _preparingPosition,
              isImporting: _isImporting,
              onStart: () => _startImport(selectedOrders),
              horizontalPadding: horizontalPadding,
            ),
    );
  }
}

class _SourceCard extends StatelessWidget {
  const _SourceCard({
    required this.config,
    required this.isBusy,
    required this.onPickImages,
    required this.onTakePhoto,
    required this.onOpenSettings,
  });

  final TrainTicketOcrConfig config;
  final bool isBusy;
  final VoidCallback onPickImages;
  final VoidCallback onTakePhoto;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AppCard.filled(
      color: colors.surfaceContainerLow,
      padding: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.document_scanner_outlined,
                  size: 32,
                  color: colors.primary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    '选择车票图片',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                TextButton.icon(
                  onPressed: isBusy ? null : onOpenSettings,
                  icon: const Icon(Icons.settings_outlined),
                  label: const Text('设置'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              '支持一次选择多张纸质车票图片，逐张识别后勾选导入；也可以直接拍照。'
              '图片会发送给${config.provider.label}完成识别，密钥只保存在本机。',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: colors.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: isBusy ? null : onPickImages,
                  icon: const Icon(Icons.photo_library_outlined),
                  label: const Text('选择图片'),
                ),
                OutlinedButton.icon(
                  onPressed: isBusy ? null : onTakePhoto,
                  icon: const Icon(Icons.photo_camera_outlined),
                  label: const Text('拍照'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
