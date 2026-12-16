import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:raillog/src/models/historical_schedule_lookup.dart';
import 'package:raillog/src/models/rolling_stock_lookup_result.dart';
import 'package:raillog/src/models/rolling_stock_record.dart';
import 'package:raillog/src/models/station_search.dart';
import 'package:raillog/src/models/ticket_seat_option.dart';
import 'package:raillog/src/models/train_distance_info.dart';
import 'package:raillog/src/models/train_model_parser.dart';
import 'package:raillog/src/models/timetable_source.dart';
import 'package:raillog/src/models/train_search_result.dart';
import 'package:raillog/src/models/train_schedule_stop.dart';
import 'package:raillog/src/services/api_client.dart';

class TrainService {
  static final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 5),
      receiveTimeout: const Duration(seconds: 5),
    ),
  );
  static final Dio _ticketDio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 8),
      followRedirects: true,
      headers: {
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
        'Referer': 'https://kyfw.12306.cn/otn/leftTicket/init',
        'Accept': '*/*',
      },
    ),
  );
  static Map<String, String> _stationCodes = const {};
  static Map<String, String> _stationCities = const {};
  static Map<String, StationPinyinAlias> _stationPinyinAliases = const {};
  static Map<String, String> get stationCities => _stationCities;

  static Future<List<String>> getCityNames() async {
    await initializeStationCodes();
    return _stationCities.values.toSet().toList()..sort();
  }

  /// 12306 车站字典里的全部站名（在线站站查询的候选站）。
  ///
  /// 与 [fetchHistoricalStations] 的区别：后者只列某个历史快照里出现的站，
  /// 这里是最新的线上字典，站名直接能换来电报码。
  static Future<List<String>> getStationNames() async {
    final codes = await initializeStationCodes();
    return codes.keys.toList()..sort();
  }

  /// 车站搜索是否命中：站名包含，或 station_name.js 里的全拼 / 首字母缩写从首字母开始匹配。
  static bool stationMatchesQuery(String station, String query) =>
      matchesStationQuery(station, query, _stationPinyinAliases);

  /// 12306 车站字典的内置副本（站名 → 电报码 / 站名 → 城市）。
  ///
  /// 启动和「到访城市」不再依赖 12306 是否可达；网络可用时仍会在后台拉一份
  /// 新字典覆盖，保持与线上一致。更新副本用 tools/fetch_station_names.py。
  static const String _bundledStationNamesAsset = 'assets/db/station_name.js';
  static const Duration _remoteRefreshCooldown = Duration(minutes: 15);

  /// 12306 余票查询地址。站站查询与余票/票价查询共用；12306 换版本字母时只改这里。
  static const String _leftTicketQueryUrl =
      'https://kyfw.12306.cn/otn/leftTicket/queryG';

  static Future<void>? _bundledLoadRequest;
  static Future<void>? _remoteRefreshRequest;
  static DateTime? _lastRemoteRefreshAt;
  static List<String>? _timetableVersions;
  static Future<List<String>>? _timetableVersionsRequest;
  static final Map<String, String> _ticketCookies = {};
  static Future<void>? _ticketSessionRequest;
  static bool _browserSessionInitialized = false;
  static final Map<String, DateTime> _trainLookupDateCache = {};

  TrainService._();

  static Future<Map<String, String>> initializeStationCodes() async {
    await _loadBundledStationCodes();
    if (_stationCodes.isNotEmpty) {
      // 内置字典已经能用，网络刷新放到后台，不再拖住启动。
      unawaited(_refreshStationCodes());
      return _stationCodes;
    }
    // 内置副本读不出来（缺资源、格式变了）时才退回阻塞式拉取。
    await _refreshStationCodes();
    return _stationCodes;
  }

  static Future<void> _loadBundledStationCodes() {
    if (_stationCodes.isNotEmpty) return Future.value();
    final existingRequest = _bundledLoadRequest;
    if (existingRequest != null) return existingRequest;

    final request = _readBundledStationCodes();
    _bundledLoadRequest = request;
    return request;
  }

  static Future<void> _readBundledStationCodes() async {
    try {
      _applyStationScript(
        await rootBundle.loadString(_bundledStationNamesAsset),
      );
    } catch (error) {
      debugPrint('内置车站字典读取失败：$error');
      _bundledLoadRequest = null;
    }
  }

  static Future<void> _refreshStationCodes() {
    final existingRequest = _remoteRefreshRequest;
    if (existingRequest != null) return existingRequest;
    final lastAttempt = _lastRemoteRefreshAt;
    if (lastAttempt != null &&
        DateTime.now().difference(lastAttempt) < _remoteRefreshCooldown) {
      return Future.value();
    }

    _lastRemoteRefreshAt = DateTime.now();
    final request = _refreshStationCodesFromRemote();
    _remoteRefreshRequest = request;
    return request;
  }

  static Future<void> _refreshStationCodesFromRemote() async {
    try {
      _applyStationScript(await _fetchStationScript());
      await _ensureTicketSession();
    } catch (error) {
      debugPrint('12306 车站字典刷新失败，继续使用内置副本：$error');
    } finally {
      _remoteRefreshRequest = null;
    }
  }

  /// 解析并替换两张表；空脚本或解析不出条目时保留现有字典。
  static void _applyStationScript(String script) {
    if (script.isEmpty) return;
    final codes = parseStationCodes(script);
    if (codes.isEmpty) return;
    _stationCodes = Map.unmodifiable(codes);
    _stationCities = Map.unmodifiable(parseStationCities(script));
    _stationPinyinAliases = Map.unmodifiable(parseStationPinyinAliases(script));
  }

  static Future<String> _fetchStationScript() async {
    try {
      final response = await _ticketDio.get<String>(
        'https://kyfw.12306.cn/otn/resources/js/framework/station_name.js',
        options: _ticketRequestOptions(),
      );
      if (response.statusCode != 200) return '';
      return response.data ?? '';
    } on DioException {
      return '';
    }
  }

  static Future<void> _ensureTicketSession({bool force = false}) async {
    if (!force &&
        (_ticketCookies.containsKey('JSESSIONID') ||
            (kIsWeb && _browserSessionInitialized))) {
      return;
    }
    final existingRequest = _ticketSessionRequest;
    if (existingRequest != null) return existingRequest;

    final request = _startTicketSession();
    _ticketSessionRequest = request;
    try {
      await request;
    } finally {
      _ticketSessionRequest = null;
    }
  }

  static Future<void> _startTicketSession() async {
    try {
      final response = await _ticketDio.get<String>(
        'https://kyfw.12306.cn/otn/leftTicket/init',
        options: _ticketRequestOptions(),
      );
      _captureTicketCookies(response.headers);
      _browserSessionInitialized = response.statusCode == 200;
    } on DioException {
      _browserSessionInitialized = false;
    }
  }

  static Options _ticketRequestOptions() {
    return Options(
      responseType: ResponseType.plain,
      headers: {
        if (!kIsWeb && _ticketCookies.isNotEmpty)
          'Cookie': _ticketCookies.entries
              .map((entry) => '${entry.key}=${entry.value}')
              .join('; '),
      },
    );
  }

  static void _captureTicketCookies(Headers headers) {
    if (kIsWeb) return;
    for (final header in headers['set-cookie'] ?? const <String>[]) {
      final pair = header.split(';').first;
      final separator = pair.indexOf('=');
      if (separator <= 0) continue;
      final name = pair.substring(0, separator).trim();
      final value = pair.substring(separator + 1).trim();
      if (name.isNotEmpty && value.isNotEmpty) _ticketCookies[name] = value;
    }
  }

  static Map<String, String> parseStationCodes(String script) {
    final result = <String, String>{};
    for (final entry in script.split('@').skip(1)) {
      final fields = entry.split('|');
      if (fields.length < 3) continue;
      final stationName = fields[1].trim();
      final telecode = fields[2].trim().toUpperCase();
      if (stationName.isNotEmpty && telecode.isNotEmpty) {
        result[stationName] = telecode;
      }
    }
    return result;
  }

  static Map<String, String> parseStationCities(String script) {
    final result = <String, String>{};
    for (final entry in script.split('@').skip(1)) {
      final fields = entry.split('|');
      if (fields.length < 8) continue;
      final station = fields[1].trim();
      final city = fields[7].trim();
      if (station.isNotEmpty && city.isNotEmpty) result[station] = city;
    }
    return result;
  }

  static Future<TicketSeatAvailability?> fetchTicketSeatAvailability({
    required String trainNumber,
    required String fromStation,
    required String toStation,
  }) async {
    final stationCodes = await initializeStationCodes();
    final fromCode = stationCodes[fromStation.trim()];
    final toCode = stationCodes[toStation.trim()];
    if (fromCode == null || toCode == null) return null;

    // 字典可能来自内置副本，12306 的会话（JSESSIONID）就在这里补。
    await _ensureTicketSession();

    final lookupDates = ticketPriceLookupDates(DateTime.now());
    for (final lookupDate in lookupDates) {
      final availability = await _fetchTicketSeatAvailabilityForDate(
        trainNumber: trainNumber,
        travelDate: lookupDate,
        fromCode: fromCode,
        toCode: toCode,
      );
      if (availability != null) return availability;
    }
    return null;
  }

  static List<DateTime> ticketPriceLookupDates(DateTime now) {
    // now 可能是设备本地时间，先换成绝对时刻再 +8，避免重复偏移。
    final chinaNow = now.toUtc().add(const Duration(hours: 8));
    final tomorrow = DateTime(chinaNow.year, chinaNow.month, chinaNow.day + 1);
    return List.unmodifiable([
      tomorrow,
      DateTime(tomorrow.year, tomorrow.month, tomorrow.day + 1),
    ]);
  }

  static Future<TicketSeatAvailability?> _fetchTicketSeatAvailabilityForDate({
    required String trainNumber,
    required DateTime travelDate,
    required String fromCode,
    required String toCode,
  }) async {
    final formattedDate =
        '${travelDate.year.toString().padLeft(4, '0')}-'
        '${travelDate.month.toString().padLeft(2, '0')}-'
        '${travelDate.day.toString().padLeft(2, '0')}';
    for (var attempt = 0; attempt < 2; attempt++) {
      if (attempt > 0) {
        _ticketCookies.clear();
        _browserSessionInitialized = false;
        await _ensureTicketSession(force: true);
      }
      try {
        final response = await _ticketDio.get<String>(
          _leftTicketQueryUrl,
          queryParameters: {
            'leftTicketDTO.train_date': formattedDate,
            'leftTicketDTO.from_station': fromCode,
            'leftTicketDTO.to_station': toCode,
            'purpose_codes': 'ADULT',
          },
          options: _ticketRequestOptions(),
        );
        _captureTicketCookies(response.headers);
        final payload = _decodeTicketPayload(response.data);
        if (response.statusCode != 200 || payload == null) continue;
        final data = payload['data'];
        final rows = data is Map<String, dynamic> ? data['result'] : null;
        if (rows is! List) return null;

        final normalizedTrainNumber = trainNumber.trim().toUpperCase();
        for (final row in rows.whereType<String>()) {
          final fields = row.split('|');
          if (fields.length <= 53 ||
              fields[3].trim().toUpperCase() != normalizedTrainNumber ||
              fields[6] != fromCode ||
              fields[7] != toCode) {
            continue;
          }
          final availability = parseTicketSeatPrices(fields[39], fields[53]);
          return availability.isEmpty ? null : availability;
        }
        return null;
      } on DioException {
        if (attempt == 1) return null;
      }
    }
    return null;
  }

  static Map<String, dynamic>? _decodeTicketPayload(String? rawPayload) {
    final payload = rawPayload?.trimLeft().replaceFirst('\uFEFF', '') ?? '';
    if (!payload.startsWith('{')) return null;
    try {
      final decoded = jsonDecode(payload);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  static TicketSeatAvailability parseTicketSeatPrices(
    String priceString,
    String berthString,
  ) {
    const seatNames = {
      'A': '高级动卧',
      'D': '优选一等座',
      'F': '动卧',
      'H': '一人软包',
      'I': '一等卧',
      'J': '二等卧',
      'M': '一等座',
      'O': '二等座',
      'P': '特等座',
      'Q': '多功能座',
      '1': '硬座',
      '2': '软座',
      '3': '硬卧',
      '4': '软卧',
      '6': '高级软卧',
      '7': '一等软座',
      '8': '二等软座',
      '9': '商务座',
    };
    const berthNames = {'1': '下铺', '2': '中铺', '3': '上铺'};
    final options = <TicketSeatOption>[];
    final seenSeatCodes = <String>{};
    final berthBaseNames = <String>{};
    TicketSeatOption? noSeatOption;

    for (var offset = 0; offset + 10 <= priceString.length; offset += 10) {
      final unit = priceString.substring(offset, offset + 10);
      final seatCode = unit[0].toUpperCase();
      final rawPrice = int.tryParse(unit.substring(1, 6));
      if (rawPrice == null) continue;
      final seatType = seatNames[seatCode] ?? '未知席别($seatCode)';
      final option = TicketSeatOption(
        seatType: seatType,
        price: rawPrice / 10,
        isNoSeat: seenSeatCodes.contains(seatCode),
      );
      if (option.isNoSeat) {
        noSeatOption ??= option;
      } else {
        seenSeatCodes.add(seatCode);
        options.add(option);
      }
    }

    if (noSeatOption == null && seenSeatCodes.contains('O')) {
      final secondClassSeat = options.firstWhere(
        (option) => option.seatType == seatNames['O'],
      );
      noSeatOption = TicketSeatOption(
        seatType: secondClassSeat.seatType,
        price: secondClassSeat.price,
        isNoSeat: true,
      );
    }

    for (var offset = 0; offset + 7 <= berthString.length; offset += 7) {
      final unit = berthString.substring(offset, offset + 7);
      final seatCode = unit[0].toUpperCase();
      final berthCode = unit[1];
      final rawPrice = int.tryParse(unit.substring(2, 7));
      if (rawPrice == null) continue;
      final baseName = seatNames[seatCode] ?? '未知卧铺($seatCode)';
      final berthName = berthNames[berthCode] ?? '未知铺位($berthCode)';
      berthBaseNames.add(baseName);
      options.add(
        TicketSeatOption(
          seatType: baseName,
          price: rawPrice / 10,
          berth: berthName,
        ),
      );
    }

    options.removeWhere(
      (option) =>
          option.berth == null && berthBaseNames.contains(option.seatType),
    );

    final uniqueOptions = <String, TicketSeatOption>{};
    for (final option in options) {
      final key = '${option.seatType}\u0000${option.berth ?? ''}';
      uniqueOptions.putIfAbsent(key, () => option);
    }
    return TicketSeatAvailability(
      seatOptions: List.unmodifiable(uniqueOptions.values),
      noSeatOption: noSeatOption,
    );
  }

  static Future<List<TrainSearchResult>> searchTrains(
    String trainNumber,
    DateTime travelDate,
  ) async {
    final normalizedTrainNumber = trainNumber.trim().toUpperCase();
    final queryDates = trainQueryDates(
      travelDate,
      trainNumber: normalizedTrainNumber,
      now: DateTime.now(),
    );
    List<TrainSearchResult>? suggestions;
    for (var offset = 0; offset < queryDates.length; offset += 4) {
      final end = (offset + 4).clamp(0, queryDates.length);
      final batchDates = queryDates.sublist(offset, end);
      final batchResults = await Future.wait(
        batchDates.map(
          (queryDate) => _searchTrainsOnDate(normalizedTrainNumber, queryDate),
        ),
      );
      for (var index = 0; index < batchResults.length; index++) {
        final results = batchResults[index];
        if (results.isEmpty) continue;
        final queryDate = batchDates[index];
        if (_isCompleteTrainNumber(normalizedTrainNumber)) {
          suggestions ??= results;
          final exactResults = results
              .where(
                (result) => _matchesTrainNumber(
                  result.trainNumber,
                  normalizedTrainNumber,
                ),
              )
              .toList(growable: false);
          if (exactResults.isEmpty) continue;
          _trainLookupDateCache[normalizedTrainNumber] = queryDate;
          return normalizeTrainSuggestions(normalizedTrainNumber, [
            ...suggestions,
            ...results,
          ]);
        }
        return normalizeTrainSuggestions(normalizedTrainNumber, results);
      }
    }
    return normalizeTrainSuggestions(
      normalizedTrainNumber,
      suggestions ?? const [],
    );
  }

  static Future<List<TrainSearchResult>> _searchTrainsOnDate(
    String trainNumber,
    DateTime queryDate,
  ) async {
    final String formattedDate =
        '${queryDate.year}'
        '${queryDate.month.toString().padLeft(2, '0')}'
        '${queryDate.day.toString().padLeft(2, '0')}';

    try {
      // 发起网络请求
      final response = await _dio.get<Map<String, dynamic>>(
        'https://search.12306.cn/search/v1/train/search',
        queryParameters: {'keyword': trainNumber, 'date': formattedDate},
      );

      if (response.statusCode == 200 && response.data != null) {
        final List<dynamic>? dataList = response.data!['data'];

        if (dataList != null) {
          return dataList
              .map(
                (item) => TrainSearchResult.fromJson(
                  item as Map<String, dynamic>,
                  lookupDate: queryDate,
                ),
              )
              .toList();
        }
      }

      return [];
    } on DioException catch (_) {
      return [];
    }
  }

  /// [historicalVersion] 非空时走本地历史库（版本形如 `2003.11.25`），否则走在线查询。
  static Future<List<TrainScheduleStop>> fetchTrainSchedule(
    String trainNo,
    DateTime queryDate, {
    String? historicalVersion,
  }) async {
    if (historicalVersion != null) {
      return _fetchHistoricalTrainSchedule(trainNo, historicalVersion);
    }
    final formattedDate =
        '${queryDate.year}-'
        '${queryDate.month.toString().padLeft(2, '0')}-'
        '${queryDate.day.toString().padLeft(2, '0')}';

    try {
      final response = await _dio.get<Map<String, dynamic>>(
        'https://kyfw.12306.cn/otn/queryTrainInfo/query',
        queryParameters: {
          'leftTicketDTO.train_no': trainNo,
          'leftTicketDTO.train_date': formattedDate,
          'rand_code': '',
        },
      );

      final payload = response.data;
      final schedule = payload?['data']?['data'];
      if (response.statusCode == 200 && schedule is List) {
        return schedule
            .whereType<Map<String, dynamic>>()
            .map(TrainScheduleStop.fromJson)
            .toList();
      }

      return [];
    } on DioException catch (_) {
      return [];
    }
  }

  static Future<List<TrainScheduleStop>> _fetchHistoricalTrainSchedule(
    String trainNumber,
    String version,
  ) async {
    try {
      final response = await ApiClient.instance.dio.get<Map<String, dynamic>>(
        '/api/train-timetables',
        queryParameters: {'trainNumber': trainNumber, 'version': version},
      );
      final stops = response.data?['stops'];
      if (response.statusCode != 200 || stops is! List) return const [];
      return stops
          .whereType<Map<String, dynamic>>()
          .map(TrainScheduleStop.fromJson)
          .toList(growable: false);
    } on DioException catch (_) {
      return const [];
    }
  }

  static Future<List<String>> fetchTimetableVersions() async {
    final cached = _timetableVersions;
    if (cached != null) return cached;
    final existing = _timetableVersionsRequest;
    if (existing != null) return existing;

    final request = _loadTimetableVersions();
    _timetableVersionsRequest = request;
    try {
      final versions = await request;
      // 拿不到就下次再试，别把空列表永久缓存下来。
      if (versions.isNotEmpty) _timetableVersions = versions;
      return versions;
    } finally {
      _timetableVersionsRequest = null;
    }
  }

  static Future<List<String>> _loadTimetableVersions() async {
    try {
      final response = await ApiClient.instance.dio.get<dynamic>(
        '/api/train-timetables/versions',
      );
      final versions = response.data;
      if (response.statusCode != 200 || versions is! List) return const [];
      return versions.whereType<String>().toList(growable: false);
    } on DioException {
      return const [];
    }
  }

  /// 历史库里的车次前缀检索。
  ///
  /// [limit] 同时是服务端截断数和客户端建议数；批量核对车次时需要看到号对车次，
  /// 默认的 20 条会被同前缀的单号车次挤满，调用方可以放宽。
  static Future<List<TrainSearchResult>> searchHistoricalTrains(
    String trainNumberPrefix,
    String version, {
    int limit = 20,
  }) async {
    try {
      final response = await ApiClient.instance.dio.get<Map<String, dynamic>>(
        '/api/train-timetables/search',
        queryParameters: {
          'trainNumber': trainNumberPrefix,
          'version': version,
          if (limit > 0) 'limit': limit,
        },
      );
      final trains = response.data?['trains'];
      if (response.statusCode != 200 || trains is! List) return const [];
      final results = trains
          .whereType<Map<String, dynamic>>()
          .map(TrainSearchResult.fromJson)
          .toList(growable: false);
      return normalizeTrainSuggestions(
        trainNumberPrefix,
        splitCombinedTrainSuggestions(trainNumberPrefix, results),
        limit: limit,
      );
    } on DioException catch (_) {
      return const [];
    }
  }

  /// 号对车次在检索结果里拆成单个号，一趟车按号各出一行。
  ///
  /// 合并运行的 G1885/G1888 在库里是一趟车，检索结果按命中的号排前面展示
  /// （`G1888/G1885`）。但用户手里只有票面上的一个号，选中后车次也该记成这个号，
  /// 所以按号拆开展示（[result.trainNumber] 用单个号，[TrainSearchResult.trainCodes]
  /// 仍是规范号对，查站序不会串车）。
  ///
  /// 同一个号若挂在两趟不同的车上（车次冲突），拆开就分不清是哪一趟，保留号对原样。
  /// 号对里只有一个号匹配前缀时只出那一行；前缀同时匹配两个号（`G18`）时两行都出。
  static List<TrainSearchResult> splitCombinedTrainSuggestions(
    String query,
    List<TrainSearchResult> results,
  ) {
    final normalizedQuery = _normalizeTrainNumber(query);
    if (normalizedQuery.isEmpty) return results;

    // 每个单号挂在哪几趟车上（按规范号对归一）；多于一趟就是车次冲突。
    final ownersByNumber = <String, Set<String>>{};
    for (final result in results) {
      final identity = _trainIdentity(result);
      for (final part in _trainNumberParts(result.trainNumber)) {
        ownersByNumber.putIfAbsent(part, () => <String>{}).add(identity);
      }
    }

    bool isConflicted(String part) => (ownersByNumber[part]?.length ?? 0) != 1;

    final expanded = <TrainSearchResult>[];
    for (final result in results) {
      final parts = _trainNumberParts(result.trainNumber);
      if (parts.length < 2) {
        expanded.add(result);
        continue;
      }
      final matching =
          parts.where((part) => part.startsWith(normalizedQuery)).toList()
            ..sort();
      if (matching.isEmpty) continue;
      for (final part in matching) {
        if (!isConflicted(part)) {
          expanded.add(result.withTrainNumber(part));
        }
      }
      // 有号拆不开（冲突）时保留整行号对，列表上才分得清是哪一趟。
      if (matching.any(isConflicted)) expanded.add(result);
    }
    return expanded;
  }

  /// 按乘车日期从历史时刻表取整趟站序。
  ///
  /// [version] 由调用方先用 [resolveTimetableVersion] 算好传进来：批量导入时版本
  /// 只需按各自的乘车日期算一次，降级分支也能复用同一个版本号。
  /// 检索不到车次或站序为空都返回 `null`，由调用方决定怎么降级。
  ///
  /// [fallbackToFirst] 只在「查不到同号车次」时起作用，见 [selectHistoricalTrain]。
  /// 检索接口是**前缀**匹配，查 `G1` 会连着返回 `G10`/`G100`，退而取其次等于把别的车
  /// 当成这趟车。导入路径有票面始发/终到站兜底、认错了会被站名匹配挡下来，所以保留
  /// 默认的宽松；拿历史时刻表当**参照**的路径（只借它的里程、站序另有来源）没有这层
  /// 保护，必须传 `false`。
  ///
  /// 号对车次（库里记成 `G1885/G1888`）即使只输入其中一个号也算同号，只要该号没有
  /// 同时挂在别的号对下；见 [selectHistoricalTrain]。
  static Future<HistoricalScheduleLookup?> lookupHistoricalSchedule({
    required String trainNumber,
    required DateTime boardingDate,
    required String version,
    bool fallbackToFirst = true,
  }) async {
    final candidates = await searchHistoricalTrains(trainNumber, version);
    final train = selectHistoricalTrain(
      trainNumber,
      candidates,
      fallbackToFirst: fallbackToFirst,
    );
    if (train == null) return null;
    final stops = await fetchTrainSchedule(
      train.trainNo,
      boardingDate,
      historicalVersion: version,
    );
    if (stops.isEmpty) return null;
    return HistoricalScheduleLookup(
      version: version,
      trainNumber: train.trainNumber,
      stops: stops,
    );
  }

  /// 从检索结果里挑出与 [query] 同号的车次；无精确命中时按 [fallbackToFirst] 取首个。
  ///
  /// 合并运行的车次在库里记成号对（`G1885/G1888`），检索结果按命中的单个号展示
  /// （`G1888/G1885`），所以「同号」也包括号对里的任一个号：输入 G1888 就能拿到
  /// 这趟车的停点。但同一个号可能挂在多个号对下（2017.04.20 的 D8269 与
  /// D8269/D8272 是两趟不同的车），这时算车次冲突，不猜是哪一个。
  static TrainSearchResult? selectHistoricalTrain(
    String query,
    List<TrainSearchResult> candidates, {
    bool fallbackToFirst = true,
  }) {
    for (final candidate in candidates) {
      if (_matchesTrainNumber(candidate.trainNumber, query)) return candidate;
    }
    final normalizedQuery = _normalizeTrainNumber(query);
    final aliasMatches = candidates
        .where(
          (candidate) => _trainNumberParts(
            candidate.trainNumber,
          ).contains(normalizedQuery),
        )
        .toList(growable: false);
    // 同一趟车的展示号可能排在不同位置（G1888/G1885 与 G1885/G1888），按号对
    // 归一后再数；只有唯一一趟车命中才采用。
    if (aliasMatches.isNotEmpty &&
        aliasMatches.map(_trainIdentity).toSet().length == 1) {
      return aliasMatches.first;
    }
    if (fallbackToFirst && candidates.isNotEmpty) return candidates.first;
    return null;
  }

  /// 车次号里以 "/" 分隔的单个号（`D111/D114` → `{D111, D114}`，单号原样）。
  static Set<String> _trainNumberParts(String value) => _normalizeTrainNumber(
    value,
  ).split('/').where((part) => part.isNotEmpty).toSet();

  /// 一趟车的身份：优先用库里的规范号对（[TrainSearchResult.trainCodes]），
  /// 号对顺序不敏感。同一个单号挂在两个号对下时身份不同，正是「车次冲突」。
  static String _trainIdentity(TrainSearchResult candidate) {
    final codes = _normalizeTrainNumber(candidate.trainCodes ?? '');
    final parts = _trainNumberParts(
      codes.isEmpty ? candidate.trainNumber : codes,
    ).toList()..sort();
    return parts.join('/');
  }

  static Future<List<String>> fetchHistoricalStations(String version) async {
    try {
      final response = await ApiClient.instance.dio.get<dynamic>(
        '/api/train-timetables/stations',
        queryParameters: {'version': version},
      );
      final stations = response.data;
      if (response.statusCode != 200 || stations is! List) return const [];
      return stations.whereType<String>().toList(growable: false);
    } on DioException catch (_) {
      return const [];
    }
  }

  static Future<List<TrainSearchResult>> searchHistoricalTrainsBetween({
    required String fromStation,
    required String toStation,
    required String version,
  }) async {
    try {
      final response = await ApiClient.instance.dio.get<Map<String, dynamic>>(
        '/api/train-timetables/between',
        queryParameters: {
          'fromStation': fromStation,
          'toStation': toStation,
          'version': version,
        },
      );
      final trains = response.data?['trains'];
      if (response.statusCode != 200 || trains is! List) return const [];
      return trains
          .whereType<Map<String, dynamic>>()
          .map(TrainSearchResult.fromJson)
          .toList(growable: false);
    } on DioException catch (_) {
      return const [];
    }
  }

  /// 在线站站查询：走 12306 余票接口，返回两站之间的车次与到发时刻。
  ///
  /// 与历史库的 [searchHistoricalTrainsBetween] 对应。站名先换成 [station_name.js]
  /// 里的电报码；查不到电报码、或日期不在 12306 可查范围内时返回空列表。
  /// 接口会把**同城车站**的车次一并返回，解析时按电报码精确过滤。
  static Future<List<TrainSearchResult>> searchOnlineTrainsBetween({
    required String fromStation,
    required String toStation,
    required DateTime travelDate,
  }) async {
    final from = normalizeStationName(fromStation);
    final to = normalizeStationName(toStation);
    if (from.isEmpty || to.isEmpty || from == to) return const [];

    final stationCodes = await initializeStationCodes();
    final fromCode = stationCodes[from];
    final toCode = stationCodes[to];
    if (fromCode == null || toCode == null) return const [];

    await _ensureTicketSession();
    final formattedDate =
        '${travelDate.year.toString().padLeft(4, '0')}-'
        '${travelDate.month.toString().padLeft(2, '0')}-'
        '${travelDate.day.toString().padLeft(2, '0')}';

    for (var attempt = 0; attempt < 2; attempt++) {
      // 会话过期或被风控时拿不到 JSON，换一份新会话再试一次。
      if (attempt > 0) {
        _ticketCookies.clear();
        _browserSessionInitialized = false;
        await _ensureTicketSession(force: true);
      }
      try {
        final response = await _ticketDio.get<String>(
          _leftTicketQueryUrl,
          queryParameters: {
            'leftTicketDTO.train_date': formattedDate,
            'leftTicketDTO.from_station': fromCode,
            'leftTicketDTO.to_station': toCode,
            'purpose_codes': 'ADULT',
          },
          options: _ticketRequestOptions(),
        );
        _captureTicketCookies(response.headers);
        final payload = _decodeTicketPayload(response.data);
        if (response.statusCode != 200 || payload == null) continue;
        final data = payload['data'];
        if (data is! Map<String, dynamic>) return const [];
        final rows = data['result'];
        if (rows is! List) return const [];

        // 结果里的 map 只覆盖部分电报码（始发/终到站常常不在其中），先铺一份
        // station_name.js 的全量反查表，再用接口给的规范站名覆盖。
        final stationNames = <String, String>{
          for (final entry in stationCodes.entries) entry.value: entry.key,
        };
        final names = data['map'];
        if (names is Map) {
          for (final entry in names.entries) {
            final name = entry.value?.toString().trim() ?? '';
            if (name.isNotEmpty) stationNames[entry.key.toString()] = name;
          }
        }
        return parseLeftTicketBetweenRows(
          rows.whereType<String>(),
          fromCode: fromCode,
          toCode: toCode,
          stationNames: stationNames,
          fromStation: from,
          toStation: to,
        );
      } on DioException {
        if (attempt == 1) return const [];
      }
    }
    return const [];
  }

  /// 解析 12306 余票查询（leftTicket）的结果行，只保留所选两站的车次。
  ///
  /// 12306 会连**同城车站**一起返回：查北京南（VNP）→上海虹桥（AOH）时，结果里
  /// 还夹着北京站（BJP）、上海站（SHH）的车次。这里按电报码逐行过滤，只留起讫站
  /// 与请求完全一致的行，否则同城车次会混进来。
  ///
  /// 结果行的字段顺序见 12306 余票接口：3 展示号、2 内部车次号、8/9 到发时刻、
  /// 10 历时、13 始发日期。24:00 / 99:59 这类占位值说明当天不开行，跳过。
  static List<TrainSearchResult> parseLeftTicketBetweenRows(
    Iterable<String> rows, {
    required String fromCode,
    required String toCode,
    required Map<String, String> stationNames,
    required String fromStation,
    required String toStation,
  }) {
    final results = <TrainSearchResult>[];
    final seen = <String>{};
    for (final row in rows) {
      final fields = row.split('|');
      if (fields.length < 18) continue;
      if (fields[6].trim() != fromCode || fields[7].trim() != toCode) continue;

      final trainNumber = fields[3].trim();
      final trainNo = fields[2].trim();
      final startTime = fields[8].trim();
      final arriveTime = fields[9].trim();
      if (trainNumber.isEmpty || trainNo.isEmpty) continue;
      if (!_isValidClock(startTime) || !_isValidClock(arriveTime)) continue;
      if (!seen.add('$trainNo|$startTime')) continue;

      results.add(
        TrainSearchResult(
          trainNumber: trainNumber,
          departureStation: stationNames[fromCode] ?? fromStation,
          arrivalStation: stationNames[toCode] ?? toStation,
          trainNo: trainNo,
          lookupDate: _parseCompactDate(fields[13].trim()),
          departTime: startTime,
          arriveTime: arriveTime,
          arriveDayDiff: _leftTicketArriveDayDiff(
            startTime,
            arriveTime,
            fields[10].trim(),
          ),
          // 始发/终到站：过路车与查询区间不同，界面上要能看出来这趟车从哪到哪。
          originStation: stationNames[fields[4].trim()],
          terminalStation: stationNames[fields[5].trim()],
        ),
      );
    }
    results.sort((first, second) {
      final byTime = (first.departTime ?? '').compareTo(
        second.departTime ?? '',
      );
      return byTime != 0
          ? byTime
          : first.trainNumber.compareTo(second.trainNumber);
    });
    return List.unmodifiable(results);
  }

  /// leftTicket 的 `HH:mm` 是否可用；24:00 是「当天不开行」的占位值。
  static bool _isValidClock(String value) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(value);
    if (match == null) return false;
    return int.parse(match.group(1)!) < 24 && int.parse(match.group(2)!) < 60;
  }

  /// leftTicket 的 `yyyyMMdd` 始发日期。
  static DateTime? _parseCompactDate(String value) {
    final match = RegExp(r'^(\d{4})(\d{2})(\d{2})$').firstMatch(value);
    if (match == null) return null;
    final year = int.parse(match.group(1)!);
    final month = int.parse(match.group(2)!);
    final day = int.parse(match.group(3)!);
    final parsed = DateTime(year, month, day);
    if (parsed.year != year || parsed.month != month || parsed.day != day) {
      return null;
    }
    return parsed;
  }

  /// 到达日相对出发日的天数。
  ///
  /// 余票结果没有单独的到达日期，用「发车时刻 + 历时」推：历时跨过几个零点就是
  /// 第几日。Z21 北京西 19:48 开、历时 39:58 → 第 3 日 11:46 到。历时缺失或对不上
  /// 到点时，退回「到点早于开点就算次日」的粗判。
  static int _leftTicketArriveDayDiff(
    String startTime,
    String arriveTime,
    String duration,
  ) {
    final startMinutes = _minutesSinceMidnight(startTime);
    final arriveMinutes = _minutesSinceMidnight(arriveTime);
    if (startMinutes == null || arriveMinutes == null) return 0;
    final durationMinutes = _minutesSinceMidnight(duration);
    if (durationMinutes != null) {
      final total = startMinutes + durationMinutes;
      if (total % 1440 == arriveMinutes) return total ~/ 1440;
    }
    return arriveMinutes < startMinutes ? 1 : 0;
  }

  static List<TrainSearchResult> normalizeTrainSuggestions(
    String query,
    Iterable<TrainSearchResult> results, {
    int limit = 20,
  }) {
    if (limit <= 0) return const [];
    final normalizedQuery = _normalizeTrainNumber(query);
    if (normalizedQuery.isEmpty) return const [];

    final unique = <String, TrainSearchResult>{};
    for (final result in results) {
      final normalizedResult = _normalizeTrainNumber(result.trainNumber);
      if (normalizedResult.isEmpty ||
          !normalizedResult.startsWith(normalizedQuery)) {
        continue;
      }
      final existing = unique[normalizedResult];
      if (existing == null ||
          (_matchesTrainNumber(normalizedResult, normalizedQuery) &&
              result.lookupDate != null)) {
        unique[normalizedResult] = result;
      }
    }

    final suggestions = unique.values.toList();
    suggestions.sort((first, second) {
      final firstExact = _matchesTrainNumber(
        first.trainNumber,
        normalizedQuery,
      );
      final secondExact = _matchesTrainNumber(
        second.trainNumber,
        normalizedQuery,
      );
      if (firstExact != secondExact) return firstExact ? -1 : 1;
      return _compareTrainNumbers(
        _normalizeTrainNumber(first.trainNumber),
        _normalizeTrainNumber(second.trainNumber),
      );
    });
    return List.unmodifiable(suggestions.take(limit));
  }

  /// 在线车次查询能覆盖的最早日期：今天往前 2 天（中国时区）。
  ///
  /// 12306 的余票/站站查询从今天算起，车次检索接口允许再往前两天；界面切到
  /// 在线数据库时把更早的出行日期抬到这里，免得在线结果被悄悄换成今天的车次。
  static DateTime earliestOnlineQueryDate({DateTime? now}) {
    return _chinaToday(
      now ?? DateTime.now(),
    ).subtract(const Duration(days: onlineQueryLookbackDays));
  }

  /// 12306 余票/站站查询能覆盖的最早日期：今天（中国时区）。
  ///
  /// 余票接口不接受更早的日期，会返回一个错误页而不是空列表。
  static DateTime earliestOnlineTicketQueryDate({DateTime? now}) {
    return _chinaToday(now ?? DateTime.now());
  }

  static DateTime _chinaToday(DateTime now) {
    final chinaNow = now.toUtc().add(const Duration(hours: 8));
    return DateTime(chinaNow.year, chinaNow.month, chinaNow.day);
  }

  static List<DateTime> trainQueryDates(
    DateTime selectedDate, {
    String? trainNumber,
    DateTime? now,
  }) {
    final referenceNow = now ?? DateTime.now();
    final today = _chinaToday(referenceNow);
    final selected = DateTime(
      selectedDate.year,
      selectedDate.month,
      selectedDate.day,
    );
    final earliest = earliestOnlineQueryDate(now: referenceNow);
    final latest = today.add(const Duration(days: 21));
    if (!selected.isBefore(earliest) && !selected.isAfter(latest)) {
      return List.unmodifiable([selected]);
    }

    final normalizedTrainNumber = trainNumber?.trim().toUpperCase() ?? '';
    if (!_isCompleteTrainNumber(normalizedTrainNumber)) {
      return List.unmodifiable([today]);
    }

    final dates = List.generate(
      latest.difference(earliest).inDays + 1,
      (index) => earliest.add(Duration(days: index)),
    );
    dates.sort((first, second) {
      final firstSameWeekday = first.weekday == selected.weekday;
      final secondSameWeekday = second.weekday == selected.weekday;
      if (firstSameWeekday != secondSameWeekday) {
        return firstSameWeekday ? -1 : 1;
      }
      final firstDistance = first.difference(today).inDays.abs();
      final secondDistance = second.difference(today).inDays.abs();
      return firstDistance.compareTo(secondDistance);
    });
    final cachedDate = _trainLookupDateCache[normalizedTrainNumber];
    if (cachedDate != null && dates.remove(cachedDate)) {
      dates.insert(0, cachedDate);
    }
    return List.unmodifiable(dates);
  }

  static bool _isCompleteTrainNumber(String value) =>
      RegExp(r'^[A-Z]{0,2}\d{1,5}$').hasMatch(value);

  static bool _matchesTrainNumber(String result, String query) {
    return _normalizeTrainNumber(result) == _normalizeTrainNumber(query);
  }

  static String _normalizeTrainNumber(String value) =>
      value.toUpperCase().replaceAll('次', '').replaceAll(' ', '').trim();

  static int _compareTrainNumbers(String first, String second) {
    final pattern = RegExp(r'([A-Z]+)|(\d+)|([^A-Z\d]+)');
    final firstParts = pattern
        .allMatches(first)
        .map((match) => match[0]!)
        .toList();
    final secondParts = pattern
        .allMatches(second)
        .map((match) => match[0]!)
        .toList();
    final commonLength = firstParts.length < secondParts.length
        ? firstParts.length
        : secondParts.length;
    for (var index = 0; index < commonLength; index++) {
      final firstPart = firstParts[index];
      final secondPart = secondParts[index];
      final firstNumber = int.tryParse(firstPart);
      final secondNumber = int.tryParse(secondPart);
      final comparison = firstNumber != null && secondNumber != null
          ? firstNumber.compareTo(secondNumber)
          : firstPart.compareTo(secondPart);
      if (comparison != 0) return comparison;
    }
    return firstParts.length.compareTo(secondParts.length);
  }

  static List<TrainScheduleStop> resolveScheduleDateTimes(
    List<TrainScheduleStop> stops,
    DateTime boardingDate,
    int boardingStopIndex,
  ) {
    if (stops.isEmpty ||
        boardingStopIndex < 0 ||
        boardingStopIndex >= stops.length) {
      return stops;
    }

    final normalizedBoardingDate = DateTime(
      boardingDate.year,
      boardingDate.month,
      boardingDate.day,
    );
    final boardingStop = stops[boardingStopIndex];
    final boardingDayDifference =
        boardingStop.arriveDayDifference +
        (_departsAfterMidnight(boardingStop) ? 1 : 0);
    final originDate = normalizedBoardingDate.subtract(
      Duration(days: boardingDayDifference),
    );

    return stops
        .map((stop) {
          final stopDate = originDate.add(
            Duration(days: stop.arriveDayDifference),
          );
          final departureDate = stopDate.add(
            Duration(days: _departsAfterMidnight(stop) ? 1 : 0),
          );
          return stop.copyWith(
            arrivalDateTime: _combineDateAndTime(stopDate, stop.arriveTime),
            departureDateTime: _combineDateAndTime(
              departureDate,
              stop.startTime,
            ),
          );
        })
        .toList(growable: false);
  }

  static Future<TrainDistanceInfo?> fetchDistanceInfo({
    required String trainNumber,
    required String startStation,
    required String endStation,
  }) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        'https://api.xfkenzify.com:3443/api/train/distance-info',
        data: {
          'trainNumber': trainNumber,
          'startStation': startStation,
          'endStation': endStation,
        },
      );
      final data = response.data;
      final distance = data?['distance'];
      if (response.statusCode == 200 && distance is num) {
        return TrainDistanceInfo.fromJson(data!);
      }
    } on DioException catch (_) {
      return null;
    }
    return null;
  }

  static Future<RollingStockLookupResult?> fetchRollingStock({
    required String trainNumber,
    required DateTime terminalDate,
  }) async {
    try {
      final response = await _dio.get<dynamic>(
        'https://emu.railgo.zenglingkun.cn/api/query',
        queryParameters: {'keyword': trainNumber.trim()},
      );
      final records = _rollingStockRecords(response.data);
      if (response.statusCode != 200 || records.isEmpty) return null;

      records.sort((a, b) => b.date.compareTo(a.date));
      final targetDate = DateTime(
        terminalDate.year,
        terminalDate.month,
        terminalDate.day,
      );
      final matchingRecords = records
          .where((record) => _isSameDate(record.date, targetDate))
          .toList();
      if (matchingRecords.isNotEmpty) {
        return RollingStockLookupResult(
          rollingStock: _formatRollingStocks(matchingRecords),
          usedLatestFallback: false,
          referenceTerminalDate: matchingRecords.first.date,
        );
      }

      final latestDateRecords = records
          .where((record) => _isSameDate(record.date, records.first.date))
          .toList();
      return RollingStockLookupResult(
        rollingStock: _rollingStockModels(latestDateRecords),
        usedLatestFallback: true,
        referenceTerminalDate: records.first.date,
      );
    } on DioException catch (_) {
      return null;
    }
  }

  /// 2026-11-25 0 时起车次字母体系调整：此前普速为 Z/T/K/Y/L/N/A 字头与纯数字，
  /// 此后为 Z/N/V/Y 字头与纯数字。
  static final DateTime conventionalTrainCutover = DateTime(2026, 11, 25);
  static const Set<String> _conventionalPrefixesBefore = {
    'Z', 'T', 'K', 'Y', 'L', 'N', 'A',
  };
  static const Set<String> _conventionalPrefixesAfter = {'Z', 'N', 'V', 'Y'};

  static bool isConventionalTrain(String trainNumber, DateTime departure) {
    final normalized = _normalizeTrainNumber(trainNumber.split('/').first);
    if (normalized.isEmpty) return false;
    if (RegExp(r'^\d+$').hasMatch(normalized)) return true;
    final prefixes = departure.isBefore(conventionalTrainCutover)
        ? _conventionalPrefixesBefore
        : _conventionalPrefixesAfter;
    return prefixes.contains(normalized[0]);
  }

  static bool shouldFetchRollingStock(String trainNumber, DateTime departure) {
    final normalized = _normalizeTrainNumber(trainNumber.split('/').first);
    if (!RegExp(r'^[A-Z]').hasMatch(normalized)) return false;
    return !isConventionalTrain(normalized, departure);
  }

  static DateTime? _combineDateAndTime(DateTime date, String value) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(value.trim());
    if (match == null) return null;
    return DateTime(
      date.year,
      date.month,
      date.day,
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
    );
  }

  static bool _departsAfterMidnight(TrainScheduleStop stop) {
    final arrivalMinutes = _minutesSinceMidnight(stop.arriveTime);
    final departureMinutes = _minutesSinceMidnight(stop.startTime);
    return arrivalMinutes != null &&
        departureMinutes != null &&
        departureMinutes < arrivalMinutes;
  }

  static int? _minutesSinceMidnight(String value) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(value.trim());
    if (match == null) return null;
    return int.parse(match.group(1)!) * 60 + int.parse(match.group(2)!);
  }

  static List<RollingStockRecord> _rollingStockRecords(dynamic payload) {
    dynamic decodedPayload = payload;
    if (payload is String) {
      try {
        decodedPayload = jsonDecode(payload);
      } on FormatException {
        try {
          decodedPayload = jsonDecode(
            '[${payload.replaceFirst(RegExp(r',\s*$'), '')}]',
          );
        } on FormatException {
          return const [];
        }
      }
    }

    final source = decodedPayload is List
        ? decodedPayload
        : decodedPayload is Map<String, dynamic> &&
              decodedPayload['data'] is List
        ? decodedPayload['data'] as List<dynamic>
        : decodedPayload is Map<String, dynamic> &&
              decodedPayload.containsKey('emu_no')
        ? <dynamic>[decodedPayload]
        : const <dynamic>[];
    return source
        .whereType<Map<String, dynamic>>()
        .expand((item) {
          final codes = item['trainCode'];
          if (codes is! List || codes.isEmpty) return [item];
          return codes.map(
            (code) => {
              ...item,
              'trainCode': [code],
            },
          );
        })
        .map(RollingStockRecord.tryFromJson)
        .whereType<RollingStockRecord>()
        .toList();
  }

  static bool _isSameDate(DateTime first, DateTime second) =>
      first.year == second.year &&
      first.month == second.month &&
      first.day == second.day;

  static String _formatRollingStock(String value) {
    final normalized = value.trim().toUpperCase();
    final parsed = TrainModelParser.parse(normalized);
    if (parsed.length != 1 || parsed.single.numbers.isEmpty) return normalized;

    return '${parsed.single.modelCode}-${parsed.single.numbers.join('&')}';
  }

  static String _formatRollingStocks(List<RollingStockRecord> records) {
    final emuNumbers = records
        .map((record) => record.emuNumber.trim().toUpperCase())
        .toSet()
        .toList();
    emuNumbers.sort();
    final parsed = emuNumbers.expand(TrainModelParser.parse).toList();
    final models = parsed.map((result) => result.modelCode).toSet();
    if (parsed.isNotEmpty &&
        models.length == 1 &&
        parsed.every((result) => result.numbers.isNotEmpty)) {
      final trainSetNumbers = parsed.expand((result) => result.numbers).toList()
        ..sort();
      final numbers = trainSetNumbers.join('&');
      return '${models.first}-$numbers';
    }
    return emuNumbers.map(_formatRollingStock).join('&');
  }

  static String _rollingStockModels(List<RollingStockRecord> records) {
    final models = <String>{};
    for (final record in records) {
      for (final parsed in TrainModelParser.parse(record.emuNumber)) {
        if (parsed.modelCode.isNotEmpty) models.add(parsed.modelCode);
      }
    }
    return models.join('&');
  }
}
