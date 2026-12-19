import 'dart:async';

import 'package:dio/dio.dart';
import 'package:raillog/src/models/railgo_models.dart';

class RailGoService {
  RailGoService._();

  static const String baseUrl = 'https://data.railgo.zenglingkun.cn';

  static final Dio _dio = Dio(
    BaseOptions(
      baseUrl: baseUrl,
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
      headers: {'Accept': 'application/json'},
    ),
  );

  static final Map<String, RailGoTrainInfo> _trainCache = {};
  static final Map<String, Future<RailGoTrainInfo>> _trainRequests = {};
  static const Duration _minRequestInterval = Duration(milliseconds: 125);
  static final Stopwatch _requestClock = Stopwatch()..start();
  static Duration? _nextRequestSlot;

  /// RailGo 接口限速 10 QPS；留出余量按 8 QPS（125ms 间隔）排队发出，避免刚好撞线。
  static Future<void> _waitForRequestSlot() async {
    final now = _requestClock.elapsed;
    final slot = _nextRequestSlot;
    if (slot == null || slot <= now) {
      _nextRequestSlot = now + _minRequestInterval;
      return;
    }
    _nextRequestSlot = slot + _minRequestInterval;
    await Future<void>.delayed(slot - now);
  }

  static String formatDate(DateTime date) {
    final year = date.year.toString().padLeft(4, '0');
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '$year$month$day';
  }

  static Future<List<RailGoStsTrain>> searchStationToStation({
    required String fromTelecode,
    required String toTelecode,
    required DateTime date,
  }) async {
    await _waitForRequestSlot();
    try {
      final response = await _dio.get<List<dynamic>>(
        '/api/train/sts_query',
        queryParameters: {
          'from': fromTelecode,
          'to': toTelecode,
          'date': formatDate(date),
        },
      );
      return [
        for (final item in response.data ?? const <dynamic>[])
          if (item is Map<String, dynamic>) RailGoStsTrain.fromJson(item),
      ];
    } on DioException catch (error) {
      throw RailGoException(_errorMessage(error));
    }
  }

  static Future<RailGoStationQuery> queryStation(String telecode) async {
    await _waitForRequestSlot();
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/station/query',
        queryParameters: {'telecode': telecode},
      );
      final payload = response.data;
      if (payload == null) {
        throw const RailGoException('车站信息为空');
      }
      final data = payload['data'];
      final stationMap = data is Map<String, dynamic>
          ? data
          : const <String, dynamic>{};
      final trains = payload['trains'];
      return RailGoStationQuery(
        station: RailGoStationInfo.fromJson(stationMap),
        trains: trains is List
            ? [
                for (final item in trains)
                  if (item is Map<String, dynamic>)
                    RailGoStationTrain.fromJson(item),
              ]
            : const [],
      );
    } on DioException catch (error) {
      throw RailGoException(_errorMessage(error));
    }
  }

  /// 按车次号查整趟车信息；同一个车次在本次运行期间只请求一次。
  static Future<RailGoTrainInfo> queryTrain(String number) {
    final key = number.trim().toUpperCase();
    final cached = _trainCache[key];
    if (cached != null) return Future.value(cached);
    final existing = _trainRequests[key];
    if (existing != null) return existing;

    final request = _fetchTrain(key);
    _trainRequests[key] = request;
    return request.whenComplete(() => _trainRequests.remove(key));
  }

  static Future<RailGoTrainInfo> _fetchTrain(String number) async {
    await _waitForRequestSlot();
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/train/query',
        queryParameters: {'train': number},
      );
      final payload = response.data;
      if (payload == null) {
        throw RailGoException('未查到车次 $number');
      }
      final info = RailGoTrainInfo.fromJson(payload);
      if (info.number.isEmpty && info.timetable.isEmpty) {
        throw RailGoException('未查到车次 $number');
      }
      _trainCache[number] = info;
      return info;
    } on DioException catch (error) {
      throw RailGoException(_errorMessage(error));
    }
  }

  static void clearCachesForTesting() {
    _trainCache.clear();
    _trainRequests.clear();
  }

  static String _errorMessage(DioException error) {
    final status = error.response?.statusCode;
    if (status != null) return 'RailGo 查询失败（HTTP $status）';
    if (error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.receiveTimeout ||
        error.type == DioExceptionType.sendTimeout) {
      return 'RailGo 查询超时，请稍后重试';
    }
    return '无法连接 RailGo，请检查网络';
  }
}

class RailGoException implements Exception {
  const RailGoException(this.message);

  final String message;

  @override
  String toString() => message;
}
