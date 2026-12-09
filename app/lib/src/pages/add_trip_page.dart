import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:raillog/src/models/train_schedule_stop.dart';
import 'package:raillog/src/models/train_search_result.dart';
import 'package:raillog/src/models/timetable_source.dart';
import 'package:raillog/src/models/timetable_version.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/pages/import_12306_page.dart';
import 'package:raillog/src/pages/import_email_page.dart';
import 'package:raillog/src/pages/import_invoice_page.dart';
import 'package:raillog/src/pages/manual_trip_page.dart';
import 'package:raillog/src/pages/train_trip_form_page.dart';
import 'package:raillog/src/services/train_service.dart';
import 'package:raillog/src/services/train_ticket_ocr_models.dart';
import 'package:raillog/src/services/train_ticket_ocr_service.dart';
import 'package:raillog/src/widgets/app_card.dart';
import 'package:raillog/src/widgets/add_trip/entry_method_card.dart';
import 'package:raillog/src/widgets/add_trip/quick_add_card.dart';
import 'package:raillog/src/widgets/excel_import_action.dart';
import 'package:raillog/src/widgets/motion/m3_motion.dart';

class AddTripPage extends StatefulWidget {
  const AddTripPage({super.key, required this.onTripSaved});

  final VoidCallback onTripSaved;

  @override
  State<AddTripPage> createState() => _AddTripPageState();
}

class _AddTripPageState extends State<AddTripPage> {
  final _trainNumberController = TextEditingController();
  DateTime _travelDate = DateTime.now();

  /// 当前数据源。始终由出行日期（以及站站查询的当天边界）推导，
  /// 见 [defaultTimetableSource]；不提供手动切换，避免反过来改日期。
  late TimetableSource _timetableSource = defaultTimetableSource(_travelDate);

  /// 服务端可用的历史时刻表版本（形如 `2003.11.25`），进入页面时拉取一次。
  List<String> _timetableVersions = const [];

  List<TrainSearchResult> _searchResults = const [];
  List<TrainSearchResult> _stationSearchResults = const [];
  List<String> _stationNames = const [];
  TrainSearchResult? _selectedTrain;
  List<TrainScheduleStop> _scheduleStops = const [];
  bool _isSearching = false;
  bool _isLoadingSchedule = false;
  int _searchRequestId = 0;
  int _scheduleRequestId = 0;
  Timer? _searchDebounce;
  int? _departureStopIndex;
  int? _arrivalStopIndex;
  bool _stationQueryMode = false;
  String _fromStation = '';
  String _toStation = '';
  bool _isSearchingBetween = false;
  bool _hasSearchedBetween = false;
  bool _isRecognizingTicket = false;
  bool _isImportingExcel = false;

  @override
  void initState() {
    super.initState();
    _loadTimetableVersions();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _trainNumberController.dispose();
    super.dispose();
  }

  Future<void> _loadTimetableVersions() async {
    final versions = await TrainService.fetchTimetableVersions();
    if (!mounted || versions.isEmpty) return;
    setState(() => _timetableVersions = versions);
  }

  /// 当前行程日期应使用的历史时刻表版本；没有可用版本时为 null。
  String? get _timetableVersion =>
      resolveTimetableVersion(_travelDate, _timetableVersions);

  /// 传给历史库接口的版本：在线模式下为 null。
  String? get _historicalVersion =>
      _timetableSource.isOnline ? null : _timetableVersion;

  /// 取本次操作要用的历史版本，取不到时提示用户。
  String? _requireHistoricalVersion() {
    final version = _timetableVersion;
    if (version == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('没有可用的历史时刻表版本')),
      );
    }
    return version;
  }

  Future<void> _pickTravelDate() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _travelDate,
      firstDate: DateTime(2003, 11, 25),
      lastDate: DateTime.now().add(const Duration(days: 3650)),
    );
    if (date == null || !mounted) return;

    // 出行日期决定数据源：日期一改就跟着切，省得用户自己判断该用哪个库。
    final source = defaultTimetableSource(date);
    setState(() {
      _travelDate = date;
      _timetableSource = source;
      _stationQueryMode = false;
      _stationSearchResults = const [];
      _hasSearchedBetween = false;
      _stationNames = const [];
      _fromStation = '';
      _toStation = '';
      _clearSelectedTrain();
    });
    // 切到历史库时要先有版本列表，否则查车次会误报「没有可用的历史时刻表版本」。
    if (!source.isOnline) await _loadTimetableVersions();
    if (!mounted) return;
    _searchTrains(_trainNumberController.text);
  }

  Future<void> _searchTrains(String input) async {
    final query = input.trim().toUpperCase();
    final requestId = ++_searchRequestId;
    if (query.isEmpty) {
      setState(() {
        _isSearching = false;
        _searchResults = const [];
        _clearSelectedTrain();
      });
      return;
    }

    setState(() {
      _isSearching = true;
      _clearSelectedTrain();
    });
    String? version;
    if (!_timetableSource.isOnline) {
      version = _requireHistoricalVersion();
      if (version == null) {
        if (!mounted || requestId != _searchRequestId) return;
        setState(() {
          _isSearching = false;
          _searchResults = const [];
        });
        return;
      }
    }
    final results = version != null
        ? await _searchHistoricalTrain(query, version)
        : await TrainService.searchTrains(query, _travelDate);
    if (!mounted || requestId != _searchRequestId) return;
    setState(() {
      _isSearching = false;
      _searchResults = results;
    });
  }

  void _onSearchChanged(String input) {
    _searchDebounce?.cancel();
    _searchRequestId++;
    if (input.trim().isEmpty) {
      _searchTrains(input);
      return;
    }
    _searchDebounce = Timer(
      const Duration(milliseconds: 400),
      () => _searchTrains(input),
    );
  }

  Future<void> _selectTrain(TrainSearchResult result) async {
    final requestId = ++_scheduleRequestId;
    _trainNumberController.text = result.trainNumber.replaceFirst(' 次', '');
    setState(() {
      _selectedTrain = result;
      _searchResults = const [];
      _stationSearchResults = const [];
      _hasSearchedBetween = false;
      _scheduleStops = const [];
      _departureStopIndex = null;
      _arrivalStopIndex = null;
      _isLoadingSchedule = true;
    });

    final stops = await TrainService.fetchTrainSchedule(
      result.trainNo,
      result.lookupDate ?? _travelDate,
      historicalVersion: _historicalVersion,
    );
    if (!mounted || requestId != _scheduleRequestId) return;

    setState(() {
      _scheduleStops = stops;
      _isLoadingSchedule = false;
      if (_stationQueryMode) {
        _departureStopIndex = _findStopIndex(
          stops,
          _fromStation,
          fallback: result.departureStation,
        );
        _arrivalStopIndex = _findStopIndex(
          stops,
          _toStation,
          fallback: result.arrivalStation,
          startAfter: _departureStopIndex,
        );
      }
    });
    if (_stationQueryMode &&
        _departureStopIndex != null &&
        _arrivalStopIndex != null) {
      await _continueQuickAdd();
    }
    if (!mounted) return;
    if (stops.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('未获取到列车时刻表')));
    }
  }

  void _selectScheduleStop(int index) {
    setState(() {
      if (_departureStopIndex == null ||
          _arrivalStopIndex != null ||
          index <= _departureStopIndex!) {
        _departureStopIndex = index;
        _arrivalStopIndex = null;
        return;
      }
      _arrivalStopIndex = index;
    });
  }

  Future<void> _continueQuickAdd() async {
    final train = _selectedTrain;
    final departureIndex = _departureStopIndex;
    final arrivalIndex = _arrivalStopIndex;
    if (train == null || departureIndex == null || arrivalIndex == null) return;

    final resolvedStops = TrainService.resolveScheduleDateTimes(
      _scheduleStops,
      _travelDate,
      departureIndex,
    );
    final saved = await Navigator.of(context).push<bool>(
      m3PageRoute(
        builder: (context) => TrainTripFormPage(
          trainNumber: train.trainNumber.replaceFirst(' 次', ''),
          historicalVersion: _historicalVersion,
          scheduleStops: resolvedStops,
          departureStopIndex: departureIndex,
          arrivalStopIndex: arrivalIndex,
        ),
      ),
    );
    if (saved == true && mounted) widget.onTripSaved();
  }

  Future<void> _openManualEntry() async {
    final saved = await Navigator.of(
      context,
    ).push<bool>(m3PageRoute(builder: (context) => const ManualTripPage()));
    if (saved == true && mounted) widget.onTripSaved();
  }

  Future<void> _openTicketImport() async {
    if (_isRecognizingTicket) return;
    final config = await TicketOcrSettings.loadConfig();
    if (!mounted) return;
    if (!config.isComplete) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(config.missingCredentialsMessage)));
      return;
    }
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (context) => SafeArea(
        child: Wrap(
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('拍照识别'),
              onTap: () => Navigator.pop(context, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.file_upload_outlined),
              title: const Text('选择车票文件'),
              subtitle: const Text('支持图片文件'),
              onTap: () => Navigator.pop(context, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;
    XFile? image;
    TrainTicketOcrResult? recognized;
    try {
      image = await ImagePicker().pickImage(
        source: source,
        imageQuality: 88,
        maxWidth: 2400,
      );
    } on StateError {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('当前平台不支持直接调用相机，请改用选择车票文件')),
        );
      }
      return;
    } on PlatformException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('无法打开相机：${error.message ?? error.code}')),
        );
      }
      return;
    }
    if (image == null || !mounted) return;
    setState(() => _isRecognizingTicket = true);
    try {
      final bytes = await image.readAsBytes();
      final ticket = recognized = await TrainTicketOcrService().recognize(
        bytes,
        config,
      );
      // 车票识别一律按票面日期走历史时刻表：经由线路与里程都由它推得。
      // 这里的「在线/历史」开关只管快捷添加那条路，不影响车票识别。
      if (_timetableVersions.isEmpty) await _loadTimetableVersions();
      if (!mounted) return;
      final version = resolveTimetableVersion(
        ticket.departureTime,
        _timetableVersions,
      );
      if (version == null) {
        throw const TrainTicketOcrException('没有可用的历史时刻表版本');
      }
      final lookup = await TrainService.lookupHistoricalSchedule(
        trainNumber: ticket.trainNumber,
        boardingDate: ticket.departureTime,
        version: version,
      );
      if (lookup == null) {
        throw const TrainTicketOcrException('历史时刻表里没有识别到的车次');
      }
      final stops = lookup.stops;
      final departureIndex = _findStopIndex(stops, ticket.fromStation);
      final arrivalIndex = _findStopIndex(
        stops,
        ticket.toStation,
        startAfter: departureIndex,
      );
      if (departureIndex == null || arrivalIndex == null) {
        throw const TrainTicketOcrException('识别到的车站无法匹配车次时刻表');
      }
      final resolvedStops = TrainService.resolveScheduleDateTimes(
        stops,
        ticket.departureTime,
        departureIndex,
      );
      if (!mounted) return;
      final saved = await Navigator.of(context).push<bool>(
        m3PageRoute(
          builder: (context) => TrainTripFormPage(
            trainNumber: lookup.trainNumber.replaceFirst(' 次', ''),
            historicalVersion: version,
            forceHistoricalJourney: true,
            keepOnlineLookups: true,
            // 车票识别已经拿到票面席别与票价，不必再向 12306 查一遍。
            keepTicketSeatLookup: false,
            scheduleStops: resolvedStops,
            departureStopIndex: departureIndex,
            arrivalStopIndex: arrivalIndex,
            initialSeatType: ticket.seatType,
            initialSeatNumber: ticket.seatNumber,
            initialPrice: ticket.price,
            initialPrompt: '车票信息已由${config.provider.label}识别，请核对票面信息',
          ),
        ),
      );
      if (saved == true && mounted) widget.onTripSaved();
    } catch (error) {
      if (mounted) {
        final ticket = recognized;
        if (ticket != null) {
          final saved = await Navigator.of(context).push<bool>(
            m3PageRoute(
              builder: (context) => ManualTripPage(
                initialTrip: TripRecord(
                  id: 0,
                  trainNumber: ticket.trainNumber,
                  fromStation: ticket.fromStation,
                  toStation: ticket.toStation,
                  departureTime: ticket.departureTime,
                  viaRouteSegments: const [],
                  seatType: ticket.seatType,
                  seatNumber: ticket.seatNumber,
                  price: ticket.price ?? 0,
                ),
              ),
            ),
          );
          if (saved == true && mounted) widget.onTripSaved();
        } else {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('车票识别失败：$error')));
        }
      }
    } finally {
      if (mounted) setState(() => _isRecognizingTicket = false);
    }
  }

  Future<void> _open12306Import() async {
    final saved = await Navigator.of(
      context,
    ).push<bool>(m3PageRoute(builder: (context) => const Import12306Page()));
    if (saved == true && mounted) widget.onTripSaved();
  }

  Future<void> _openInvoiceImport() async {
    final saved = await Navigator.of(
      context,
    ).push<bool>(m3PageRoute(builder: (context) => const ImportInvoicePage()));
    if (saved == true && mounted) widget.onTripSaved();
  }

  Future<void> _openEmailImport() async {
    final saved = await Navigator.of(
      context,
    ).push<bool>(m3PageRoute(builder: (context) => const ImportEmailPage()));
    if (saved == true && mounted) widget.onTripSaved();
  }

  Future<void> _openExcelImport() async {
    if (_isImportingExcel) return;
    await showExcelImportGuide(context, onPick: _pickAndImportExcel);
  }

  Future<void> _pickAndImportExcel() async {
    if (!mounted) return;
    setState(() => _isImportingExcel = true);
    final result = await pickAndImportExcel(context);
    if (result != null && mounted) widget.onTripSaved();
    if (mounted) setState(() => _isImportingExcel = false);
  }

  void _clearSelectedTrain() {
    _selectedTrain = null;
    _scheduleStops = const [];
    _departureStopIndex = null;
    _arrivalStopIndex = null;
  }

  Future<List<TrainSearchResult>> _searchHistoricalTrain(
    String trainNumber,
    String version,
  ) async {
    return TrainService.searchHistoricalTrains(trainNumber, version);
  }

  Future<void> _setLookupMode(bool stationMode) async {
    // 日期是输入、数据库是结果：切查询方式时按新的边界重新推导数据源，不动日期。
    final source = defaultTimetableSource(
      _travelDate,
      stationQuery: stationMode,
    );
    if (!source.isOnline) await _loadTimetableVersions();
    if (!mounted) return;
    final version = source.isOnline ? null : _timetableVersion;
    if (!source.isOnline && version == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('没有可用的历史时刻表版本')),
      );
      return;
    }

    final switched = source != _timetableSource;
    setState(() {
      _timetableSource = source;
      _stationQueryMode = stationMode;
      if (switched) {
        _stationNames = const [];
        _fromStation = '';
        _toStation = '';
      }
      _searchResults = const [];
      _stationSearchResults = const [];
      _hasSearchedBetween = false;
      _clearSelectedTrain();
    });
    if (switched) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            source.isOnline ? '已按出行日期切换到在线数据库' : '已按出行日期切换到历史数据库',
          ),
        ),
      );
    }
    if (stationMode && _stationNames.isEmpty) {
      final names = source.isOnline
          ? await TrainService.getStationNames()
          : await TrainService.fetchHistoricalStations(version!);
      if (mounted && _stationQueryMode) setState(() => _stationNames = names);
    } else if (!stationMode) {
      // 回到车次查询时用（可能已经换过的）数据源重新查一遍，别留一张空列表。
      _searchTrains(_trainNumberController.text);
    }
  }

  void _setFromStation(String value) {
    setState(() {
      _fromStation = value;
      _stationSearchResults = const [];
      _hasSearchedBetween = false;
      _clearSelectedTrain();
    });
    if (_toStation.trim().isNotEmpty) _searchBetweenStations();
  }

  void _setToStation(String value) {
    setState(() {
      _toStation = value;
      _stationSearchResults = const [];
      _hasSearchedBetween = false;
      _clearSelectedTrain();
    });
    if (_fromStation.trim().isNotEmpty) _searchBetweenStations();
  }

  Future<void> _searchBetweenStations() async {
    if (_fromStation.trim().isEmpty || _toStation.trim().isEmpty) return;
    final version = _timetableSource.isOnline
        ? null
        : _requireHistoricalVersion();
    if (!_timetableSource.isOnline && version == null) return;
    setState(() {
      _isSearchingBetween = true;
      _hasSearchedBetween = true;
    });
    final results = _timetableSource.isOnline
        ? await TrainService.searchOnlineTrainsBetween(
            fromStation: _fromStation,
            toStation: _toStation,
            travelDate: _travelDate,
          )
        : await TrainService.searchHistoricalTrainsBetween(
            fromStation: _fromStation,
            toStation: _toStation,
            version: version!,
          );
    if (!mounted) return;
    setState(() {
      _isSearchingBetween = false;
      _stationSearchResults = results;
    });
    if (!mounted) return;
    if (results.isEmpty) {
      final travelDay = DateTime(
        _travelDate.year,
        _travelDate.month,
        _travelDate.day,
      );
      final message =
          _timetableSource.isOnline &&
              travelDay.isBefore(TrainService.earliestOnlineTicketQueryDate())
          ? '未找到符合条件的车次：在线站站查询只支持今天及以后'
          : '未找到符合条件的车次';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
      return;
    }
  }

  int? _findStopIndex(
    List<TrainScheduleStop> stops,
    String station, {
    String? fallback,
    int? startAfter,
  }) {
    final target = _stationKey(station.isEmpty ? fallback ?? '' : station);
    if (target.isEmpty) return null;
    for (var index = (startAfter ?? -1) + 1; index < stops.length; index++) {
      if (_stationKey(stops[index].stationName) == target) return index;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: AppSpacing.pageFor(context),
      children: [
        Text('添加行程', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 4),
        Text('选择适合你的录入方式', style: Theme.of(context).textTheme.bodyLarge),
        const SizedBox(height: 16),
        const _PublicTripNotice(),
        const SizedBox(height: 24),
        QuickAddCard(
          travelDate: _travelDate,
          timetableSource: _timetableSource,
          historicalVersion: _timetableVersion,
          trainNumberController: _trainNumberController,
          onPickDate: _pickTravelDate,
          stationQueryMode: _stationQueryMode,
          onLookupModeChanged: _setLookupMode,
          stationNames: _stationNames,
          fromStation: _fromStation,
          toStation: _toStation,
          onFromStationChanged: _setFromStation,
          onToStationChanged: _setToStation,
          isSearchingBetween: _isSearchingBetween,
          hasSearchedBetween: _hasSearchedBetween,
          stationSearchResults: _stationSearchResults,
          onSearchBetween: _searchBetweenStations,
          isSearching: _isSearching,
          searchResults: _searchResults,
          onSearchChanged: _onSearchChanged,
          onSelectTrain: _selectTrain,
          selectedTrain: _selectedTrain,
          isLoadingSchedule: _isLoadingSchedule,
          scheduleStops: _scheduleStops,
          departureStopIndex: _departureStopIndex,
          arrivalStopIndex: _arrivalStopIndex,
          onSelectScheduleStop: _selectScheduleStop,
          onContinue: _continueQuickAdd,
        ),
        const SizedBox(height: 16),
        EntryMethodCard(
          icon: Icons.edit_note_outlined,
          title: '手动录入',
          description: '逐项填写车次、站点、座位等信息',
          onTap: _openManualEntry,
        ),
        const SizedBox(height: 12),
        EntryMethodCard(
          icon: Icons.upload_file_outlined,
          title: '从 Excel 导入',
          description: _isImportingExcel
              ? '正在导入行程...'
              : '按照规范整理表格后批量导入，重复行程将自动跳过',
          onTap: _openExcelImport,
        ),
        const SizedBox(height: 12),
        EntryMethodCard(
          icon: Icons.download_for_offline_outlined,
          title: '从 12306 导入',
          description: '使用设置中保存的登录与核验凭证，导入近 180 天行程并逐条确认',
          onTap: _open12306Import,
        ),
        const SizedBox(height: 12),
        EntryMethodCard(
          icon: Icons.receipt_long_outlined,
          title: '从电子发票导入',
          description: '选择已下载的 PDF / OFD 电子发票文件或文件夹，逐条确认导入',
          onTap: _openInvoiceImport,
        ),
        const SizedBox(height: 12),
        EntryMethodCard(
          icon: Icons.alternate_email,
          title: '从邮箱导入',
          description: '读取 12306 购票通知邮件，解析后逐条确认',
          onTap: _openEmailImport,
        ),
        const SizedBox(height: 12),
        EntryMethodCard(
          icon: Icons.document_scanner_outlined,
          title: '车票识别',
          description: _isRecognizingTicket
              ? '正在识别车票...'
              // 车票识别不看上面的「在线/历史」开关，一律按票面日期查历史时刻表，
              // 所以这里点明数据来源，免得用户以为切到「在线」就会走上在线接口。
              : '拍摄纸质车票或选择车票图片，按历史时刻表补全信息',
          onTap: _openTicketImport,
        ),
      ],
    );
  }
}

String _stationKey(String value) => value
    .trim()
    .replaceAll(RegExp(r'\s+'), '')
    .replaceFirst(RegExp(r'(站|市)$'), '');

class _PublicTripNotice extends StatelessWidget {
  const _PublicTripNotice();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AppCard.filled(
      color: colors.secondaryContainer,
      padding: EdgeInsets.zero,
      child: ListTile(
        leading: Icon(Icons.public, color: colors.onSecondaryContainer),
        title: Text(
          '本地行程不会上传到云端并参加统计',
          style: TextStyle(color: colors.onSecondaryContainer),
        ),
      ),
    );
  }
}
