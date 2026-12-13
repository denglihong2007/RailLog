import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/services/api_client.dart';
import 'package:raillog/src/services/db_helper.dart';
import 'package:raillog/src/services/session_service.dart';

class CloudSyncService extends ChangeNotifier {
  CloudSyncService._();

  static final CloudSyncService instance = CloudSyncService._();
  bool _isSyncing = false;
  bool _autoSyncEnabled = true;
  bool _syncRequested = false;
  Future<void>? _activeSync;
  DateTime? _lastSyncedAt;
  String? _lastError;
  VoidCallback? onDataChanged;

  bool get isSyncing => _isSyncing;
  bool get autoSyncEnabled => _autoSyncEnabled;
  DateTime? get lastSyncedAt => _lastSyncedAt;
  String? get lastError => _lastError;

  Future<void> waitForCurrentSync() async {
    if (!_isSyncing) return;
    final completer = Completer<void>();
    void handleChanged() {
      if (_isSyncing || completer.isCompleted) return;
      removeListener(handleChanged);
      completer.complete();
    }

    addListener(handleChanged);
    if (!_isSyncing) handleChanged();
    await completer.future;
  }

  Future<void> initialize() async {
    final userId = SessionService.instance.user?.id;
    final timeValue = userId == null
        ? null
        : await DbHelper.instance.getSetting(_syncTimeKey(userId));
    _lastSyncedAt = timeValue == null ? null : DateTime.tryParse(timeValue);
    final autoSyncValue = await DbHelper.instance.getSetting(
      'auto_sync_enabled',
    );
    _autoSyncEnabled = autoSyncValue == null || autoSyncValue == 'true';
  }

  Future<void> syncIfSignedIn() async {
    if (!_autoSyncEnabled || !SessionService.instance.isSignedIn) {
      return;
    }
    try {
      await sync();
    } on SessionException {
      // Automatic sync errors are exposed through lastError for manual retry.
    }
  }

  Future<void> setAutoSyncEnabled(bool value) async {
    if (_autoSyncEnabled == value) return;
    _autoSyncEnabled = value;
    await DbHelper.instance.setSetting('auto_sync_enabled', value.toString());
    notifyListeners();
    if (value) await syncIfSignedIn();
  }

  Future<void> sync() {
    final activeSync = _activeSync;
    if (activeSync != null) {
      _syncRequested = true;
      return activeSync;
    }

    late final Future<void> operation;
    operation = _runSyncLoop().whenComplete(() {
      if (!identical(_activeSync, operation)) return;
      _activeSync = null;
      if (_syncRequested && SessionService.instance.isSignedIn) {
        // 补同步这一路没人 await：它抛出的 SessionException 会被 Flutter
        // 当成未处理异常。这里自己吞掉（错误已经写进 _lastError）。
        unawaited(
          sync().then(
            (_) {},
            onError: (Object _, StackTrace _) {},
          ),
        );
      }
    });
    _activeSync = operation;
    return operation;
  }

  Future<void> _runSyncLoop() async {
    _isSyncing = true;
    _lastError = null;
    notifyListeners();
    try {
      do {
        _syncRequested = false;
        await _syncOnceWithRetry();
      } while (_syncRequested && SessionService.instance.isSignedIn);
    } on DioException catch (error) {
      _lastError = apiErrorMessage(error);
      if (error.response?.statusCode == 401) {
        await SessionService.instance.invalidate();
      }
      throw SessionException(_lastError!);
    } catch (error) {
      _lastError = error is SessionException ? error.message : '同步失败，请稍后重试';
      throw SessionException(_lastError!);
    } finally {
      _isSyncing = false;
      notifyListeners();
    }
  }

  Future<void> _syncOnceWithRetry() async {
    var delay = const Duration(seconds: 1);
    for (var attempt = 1; ; attempt++) {
      try {
        await _syncOnce();
        return;
      } on DioException catch (error) {
        if (error.response?.statusCode != 503 || attempt >= 3) rethrow;
        await Future<void>.delayed(delay);
        delay *= 2;
      }
    }
  }

  Future<void> _syncOnce() async {
    final token = SessionService.instance.token;
    final userId = SessionService.instance.user?.id;
    if (token == null || userId == null) throw const SessionException('请先登录');

    final versionValue = await DbHelper.instance.getSetting(
      _syncVersionKey(userId),
    );
    final lastSyncedVersion = int.tryParse(versionValue ?? '');
    final localTrips = await DbHelper.instance.getTripsForSync(userId);
    final response = await ApiClient.instance.dio.post<Map<String, dynamic>>(
      '/api/trips/sync',
      options: ApiClient.instance.authorized(token),
      data: {
        'trips': localTrips.map(_toCloudJson).toList(),
        'sinceVersion': ?lastSyncedVersion,
      },
    );
    final rows = response.data?['trips'] as List<dynamic>? ?? const [];
    final cloudTrips = rows
        .map((row) => _fromCloudJson(row as Map<String, dynamic>))
        .toList();
    await DbHelper.instance.mergeCloudTrips(userId, cloudTrips);
    await DbHelper.instance.markTripsSynced(userId, localTrips);
    if (cloudTrips.isNotEmpty) onDataChanged?.call();

    final serverTimeValue = response.data?['serverTime'] as String?;
    _lastSyncedAt =
        DateTime.tryParse(serverTimeValue ?? '')?.toUtc() ??
        DateTime.now().toUtc();
    final serverVersion = (response.data?['serverVersion'] as num?)?.toInt();
    if (serverVersion != null) {
      await DbHelper.instance.setSetting(
        _syncVersionKey(userId),
        serverVersion.toString(),
      );
    }
    await DbHelper.instance.setSetting(
      _syncTimeKey(userId),
      _lastSyncedAt!.toIso8601String(),
    );
  }

  String _syncVersionKey(String userId) => 'sync_version_$userId';

  String _syncTimeKey(String userId) => 'sync_time_$userId';

  Map<String, dynamic> _toCloudJson(TripRecord trip) => {
    'ticketId': trip.ticketId,
    'clientId': trip.clientId,
    'createdAt': trip.createdAt.toIso8601String(),
    'trainNumber': trip.trainNumber,
    'travelDate': trip.departureTime.toIso8601String(),
    'rollingStock': trip.rollingStock,
    'companyName': trip.companyName,
    'fromStation': trip.fromStation,
    'toStation': trip.toStation,
    'departureTime': trip.departureTime.toIso8601String(),
    'arrivalTime': trip.arrivalTime?.toIso8601String(),
    'mileageKm': trip.mileageKm,
    'viaRoutes': jsonEncode(
      trip.viaRouteSegments.map((segment) => segment.toJson()).toList(),
    ),
    'seatType': trip.seatType,
    'seatNumber': trip.seatNumber,
    'price': trip.price,
    'notes': trip.notes,
    'groupName': trip.groupName,
    'isRailTrip': trip.isRailTrip,
    'updatedAt': trip.updatedAt.toIso8601String(),
    'deletedAt': trip.deletedAt?.toIso8601String(),
  };

  TripRecord _fromCloudJson(Map<String, dynamic> row) {
    final departure = row['departureTime'] as String?;
    final viaRoutes = row['viaRoutes'];
    return TripRecord.fromMap({
      'id': 0,
      'ticket_id': row['ticketId'],
      'client_id': row['clientId'],
      'created_at': row['createdAt'],
      'updated_at': row['updatedAt'],
      'deleted_at': row['deletedAt'],
      'train_number': row['trainNumber'],
      'rolling_stock': row['rollingStock'],
      'company_name': row['companyName'],
      'from_station': row['fromStation'],
      'to_station': row['toStation'],
      'departure_time': departure ?? row['travelDate'],
      'arrival_time': row['arrivalTime'],
      'mileage_km': row['mileageKm'],
      // 服务端在无有效经由时可能返回空串，空串会让 jsonDecode 抛异常。
      'via_route_segments': viaRoutes is String && viaRoutes.trim().isNotEmpty
          ? viaRoutes
          : '[]',
      'seat_type': row['seatType'],
      'seat_number': row['seatNumber'],
      'price': row['price'],
      'is_rail_trip': row['isRailTrip'] == true ? 1 : 0,
      'notes': row['notes'],
      'group_name': row['groupName'],
    });
  }
}
