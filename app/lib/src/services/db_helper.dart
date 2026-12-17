import 'dart:async';
import 'package:sqflite/sqflite.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/models/trip_dashboard_stats.dart';
import 'package:raillog/src/services/database_path_service.dart';

class DbHelper {
  DbHelper._privateConstructor();
  static final DbHelper instance = DbHelper._privateConstructor();
  static const _databaseFileName = 'raillog.db';
  static const _databaseVersion = 8;
  static Database? _database;
  static String? _databasePath;
  Future<void> Function()? onTripsChanged;
  String? Function()? activeUserId;
  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDatabase();
    return _database!;
  }

  Future<Database> _initDatabase() async {
    final path = await DatabasePathService.writablePath(
      _databaseFileName,
      migrateLegacyDesktopDatabase: true,
    );

    return _open(path);
  }

  Future<Database> _open(String path) async {
    final db = await openDatabase(
      path,
      version: _databaseVersion,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
    _databasePath = path;
    return db;
  }

  Future<void> useInMemoryDatabaseForTesting() async {
    await _database?.close();
    _database = await _open(inMemoryDatabasePath);
  }

  /// 删除本地数据库并重建一个空库。
  ///
  /// 这是给「本地库损坏、读取行程数据失败」兜底用的，会丢掉全部本地行程，
  /// 包括登录凭证（`auth_token` 也存在这个库里），所以调用方需要在此之后
  /// 用 `SessionService.persistCurrentSession` 把登录态写回并触发一次云同步。
  Future<void> resetDatabase() async {
    try {
      await _database?.close();
    } catch (_) {
      // 库损坏时 close 本身也可能抛，不能因此阻断删除。
    }
    _database = null;
    // _databasePath 为 null 说明上次 openDatabase 就失败了——这正是库损坏最典型
    // 的表现，同样要把路径推导出来删干净。这里不做遗留库迁移，反正马上要删。
    final path =
        _databasePath ??
        await DatabasePathService.writablePath(_databaseFileName);
    if (path != inMemoryDatabasePath) {
      await DatabasePathService.deleteDatabaseFiles(_databaseFileName);
    }
    _database = await _open(path);
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE trip_records (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        ticket_id INTEGER,
        client_id TEXT NOT NULL,
        owner_user_id TEXT,
        train_number TEXT NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        deleted_at TEXT,
        rolling_stock TEXT,
        company_name TEXT,
        from_station TEXT NOT NULL,
        to_station TEXT NOT NULL,
        departure_time TEXT,
        arrival_time TEXT,
        mileage_km REAL NOT NULL,
        via_route_segments TEXT NOT NULL, 
        seat_type TEXT,
        seat_number TEXT,
        price REAL NOT NULL,
        is_rail_trip INTEGER NOT NULL,
        is_local_only INTEGER NOT NULL DEFAULT 0,
        sync_dirty INTEGER NOT NULL DEFAULT 1,
        notes TEXT,
        group_name TEXT
      )
    ''');
    await db.execute(
      'CREATE UNIQUE INDEX ix_trip_records_client_id ON trip_records(client_id)',
    );
    await db.execute(
      'CREATE INDEX ix_trip_records_owner_user_id ON trip_records(owner_user_id)',
    );
    await db.execute(
      'CREATE INDEX ix_trip_records_sync_queue ON trip_records(owner_user_id, sync_dirty, updated_at)',
    );
    await _createSettingsTable(db);
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await db.execute('ALTER TABLE trip_records ADD COLUMN company_name TEXT');
    }
    if (oldVersion < 3) {
      await db.execute('ALTER TABLE trip_records ADD COLUMN client_id TEXT');
      await db.execute('ALTER TABLE trip_records ADD COLUMN updated_at TEXT');
      await db.execute('ALTER TABLE trip_records ADD COLUMN deleted_at TEXT');
      await db.execute(
        "UPDATE trip_records SET client_id = lower(hex(randomblob(16))) WHERE client_id IS NULL",
      );
      await db.execute(
        'UPDATE trip_records SET updated_at = created_at WHERE updated_at IS NULL',
      );
      await db.execute(
        'CREATE UNIQUE INDEX IF NOT EXISTS ix_trip_records_client_id ON trip_records(client_id)',
      );
      await _createSettingsTable(db);
    }
    if (oldVersion < 4) {
      await db.execute(
        'ALTER TABLE trip_records ADD COLUMN owner_user_id TEXT',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS ix_trip_records_owner_user_id ON trip_records(owner_user_id)',
      );
    }
    if (oldVersion < 5) {
      await db.execute('ALTER TABLE trip_records ADD COLUMN ticket_id INTEGER');
    }
    if (oldVersion < 6) {
      await db.execute(
        'ALTER TABLE trip_records ADD COLUMN is_local_only INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (oldVersion < 7) {
      await db.execute(
        'ALTER TABLE trip_records ADD COLUMN sync_dirty INTEGER NOT NULL DEFAULT 1',
      );
      await db.execute(
        'UPDATE trip_records SET sync_dirty = 0 WHERE is_local_only = 1',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS ix_trip_records_sync_queue ON trip_records(owner_user_id, sync_dirty, updated_at)',
      );
    }
    if (oldVersion < 8) {
      await db.execute('ALTER TABLE trip_records ADD COLUMN group_name TEXT');
    }
  }

  Future<void> _createSettingsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS app_settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
  }

  Future<int> insertTrip(TripRecord trip) async {
    final db = await database;
    final values = trip.toMap()..remove('id');
    if (trip.isLocalOnly) {
      values['ticket_id'] = null;
      values['owner_user_id'] = null;
      values['sync_dirty'] = 0;
    } else {
      values['owner_user_id'] ??= activeUserId?.call();
      values['sync_dirty'] = 1;
    }
    final result = await db.insert('trip_records', values);
    _notifyTripsChanged();
    return result;
  }

  Future<int> insertTrips(List<TripRecord> trips) async {
    if (trips.isEmpty) return 0;
    final db = await database;
    final userId = activeUserId?.call();
    await db.transaction((txn) async {
      for (final trip in trips) {
        final values = trip.toMap()..remove('id');
        if (trip.isLocalOnly) {
          values
            ..['ticket_id'] = null
            ..['owner_user_id'] = null
            ..['sync_dirty'] = 0;
        } else {
          values['owner_user_id'] ??= userId;
          values['sync_dirty'] = 1;
        }
        await txn.insert('trip_records', values);
      }
    });
    _notifyTripsChanged();
    return trips.length;
  }

  Future<int> updateTrip(TripRecord trip) async {
    final db = await database;
    final updatedAt = DateTime.now().toIso8601String();
    final values = trip.toMap()
      ..remove('id')
      ..['updated_at'] = updatedAt
      ..['sync_dirty'] = 1;
    final result = await db.transaction((txn) async {
      final rows = await txn.query(
        'trip_records',
        where: 'id = ?',
        whereArgs: [trip.id],
        limit: 1,
      );
      if (rows.isEmpty) return 0;

      final existing = rows.first;
      final wasLocalOnly = (existing['is_local_only'] as num?)?.toInt() == 1;
      final hadCloudIdentity =
          existing['ticket_id'] != null || existing['owner_user_id'] != null;
      if (!wasLocalOnly && trip.isLocalOnly && hadCloudIdentity) {
        values
          ..['client_id'] = TripRecord.createClientId()
          ..['ticket_id'] = null
          ..['owner_user_id'] = null
          ..['sync_dirty'] = 0;
        final updated = await txn.update(
          'trip_records',
          values,
          where: 'id = ?',
          whereArgs: [trip.id],
        );
        final tombstone = Map<String, Object?>.from(existing)
          ..remove('id')
          ..['updated_at'] = updatedAt
          ..['deleted_at'] = updatedAt
          ..['is_local_only'] = 0
          ..['sync_dirty'] = 1;
        await txn.insert('trip_records', tombstone);
        return updated;
      }

      if (trip.isLocalOnly) {
        values
          ..['ticket_id'] = null
          ..['owner_user_id'] = null
          ..['sync_dirty'] = 0;
      } else if (wasLocalOnly) {
        values['owner_user_id'] ??= activeUserId?.call();
      }
      return txn.update(
        'trip_records',
        values,
        where: 'id = ?',
        whereArgs: [trip.id],
      );
    });
    _notifyTripsChanged();
    return result;
  }

  /// 批量设置/取消分组。空白名称视为取消分组。
  ///
  /// 必须用 [Database.rawUpdate]：sqflite 的 update 会把值当参数绑定，
  /// `sync_dirty = CASE ...` 会被当成字符串写进去。
  Future<int> updateTripGroups(Iterable<int> ids, String? groupName) async {
    final uniqueIds = ids.toSet();
    if (uniqueIds.isEmpty) return 0;
    final normalized = groupName?.trim();
    final value = (normalized == null || normalized.isEmpty)
        ? null
        : normalized;
    final db = await database;
    final userId = activeUserId?.call();
    final now = DateTime.now().toIso8601String();
    final placeholders = List.filled(uniqueIds.length, '?').join(', ');
    final ownership = userId == null
        ? 'owner_user_id IS NULL'
        : '(owner_user_id IS NULL OR owner_user_id = ?)';
    final result = await db.rawUpdate(
      '''
      UPDATE trip_records
      SET group_name = ?, updated_at = ?,
          sync_dirty = CASE WHEN is_local_only = 1 THEN 0 ELSE 1 END
      WHERE id IN ($placeholders)
        AND deleted_at IS NULL
        AND $ownership
      ''',
      [value, now, ...uniqueIds, ?userId],
    );
    _notifyTripsChanged();
    return result;
  }

  Future<int> deleteTrip(int id) async {
    final db = await database;
    final userId = activeUserId?.call();
    final now = DateTime.now().toIso8601String();
    final where = userId == null
        ? 'id = ? AND deleted_at IS NULL AND owner_user_id IS NULL'
        : 'id = ? AND deleted_at IS NULL AND (owner_user_id IS NULL OR owner_user_id = ?)';
    final whereArgs = userId == null ? <Object?>[id] : <Object?>[id, userId];
    final result = await db.transaction((txn) async {
      final rows = await txn.query(
        'trip_records',
        columns: ['is_local_only'],
        where: where,
        whereArgs: whereArgs,
        limit: 1,
      );
      if (rows.isEmpty) return 0;
      if ((rows.first['is_local_only'] as num?)?.toInt() == 1) {
        return txn.delete('trip_records', where: where, whereArgs: whereArgs);
      }
      return txn.update(
        'trip_records',
        {'deleted_at': now, 'updated_at': now, 'sync_dirty': 1},
        where: where,
        whereArgs: whereArgs,
      );
    });
    _notifyTripsChanged();
    return result;
  }

  Future<List<TripRecord>> getAllTrips() async {
    final db = await database;
    final userId = activeUserId?.call();
    final List<Map<String, dynamic>> maps = await db.query(
      'trip_records',
      where: userId == null
          ? 'deleted_at IS NULL AND owner_user_id IS NULL'
          : 'deleted_at IS NULL AND (owner_user_id IS NULL OR owner_user_id = ?)',
      whereArgs: userId == null ? null : [userId],
      orderBy: 'created_at DESC',
    );

    return maps.map((map) => TripRecord.fromMap(map)).toList();
  }

  /// 按客户端 ID 查行程，包含已软删除的。
  ///
  /// 导入 Excel 时用它判断「是不是同一条行程」：软删除的行程也要认出来，
  /// 否则导入会撞上 client_id 的唯一索引。
  Future<TripRecord?> getTripByClientId(String clientId) async {
    final db = await database;
    final maps = await db.query(
      'trip_records',
      where: 'client_id = ?',
      whereArgs: [clientId],
      limit: 1,
    );
    return maps.isEmpty ? null : TripRecord.fromMap(maps.first);
  }

  Future<TripRecord?> getTripById(int id) async {
    final db = await database;
    final userId = activeUserId?.call();
    final maps = await db.query(
      'trip_records',
      where: userId == null
          ? 'id = ? AND deleted_at IS NULL AND owner_user_id IS NULL'
          : 'id = ? AND deleted_at IS NULL AND (owner_user_id IS NULL OR owner_user_id = ?)',
      whereArgs: userId == null ? [id] : [id, userId],
      limit: 1,
    );
    return maps.isEmpty ? null : TripRecord.fromMap(maps.first);
  }

  /// 服务端的行程 ID（`ticketId`）对应的本地行程。
  Future<TripRecord?> getTripByTicketId(int ticketId) async {
    final db = await database;
    final userId = activeUserId?.call();
    final maps = await db.query(
      'trip_records',
      where: userId == null
          ? 'ticket_id = ? AND deleted_at IS NULL AND owner_user_id IS NULL'
          : 'ticket_id = ? AND deleted_at IS NULL AND (owner_user_id IS NULL OR owner_user_id = ?)',
      whereArgs: userId == null ? [ticketId] : [ticketId, userId],
      limit: 1,
    );
    return maps.isEmpty ? null : TripRecord.fromMap(maps.first);
  }

  Future<TripDashboardStats> getDashboardStats() async {
    final trips = await getAllTrips();
    return TripDashboardStats.fromTrips(trips);
  }

  Future<List<TripRecord>> getTripsForSync(String userId) async {
    final db = await database;
    await db.update('trip_records', {
      'owner_user_id': userId,
      'sync_dirty': 1,
    }, where: 'owner_user_id IS NULL AND is_local_only = 0');
    final maps = await db.query(
      'trip_records',
      where: 'owner_user_id = ? AND is_local_only = 0 AND sync_dirty = 1',
      whereArgs: [userId],
      orderBy: 'updated_at',
    );
    return maps.map(TripRecord.fromMap).toList();
  }

  Future<void> markTripsSynced(
    String userId,
    Iterable<TripRecord> trips,
  ) async {
    final db = await database;
    await db.transaction((txn) async {
      for (final trip in trips) {
        await txn.update(
          'trip_records',
          {'sync_dirty': 0},
          where:
              'owner_user_id = ? AND client_id = ? '
              'AND julianday(updated_at) <= julianday(?)',
          whereArgs: [userId, trip.clientId, trip.updatedAt.toIso8601String()],
        );
      }
    });
  }

  Future<void> mergeCloudTrips(
    String userId,
    List<TripRecord> cloudTrips,
  ) async {
    final db = await database;
    await db.transaction((txn) async {
      for (final cloudTrip in cloudTrips) {
        final existing = await txn.query(
          'trip_records',
          columns: ['id', 'ticket_id', 'updated_at', 'is_local_only'],
          where: 'client_id = ?',
          whereArgs: [cloudTrip.clientId],
          limit: 1,
        );
        if (existing.isNotEmpty &&
            (existing.first['is_local_only'] as num?)?.toInt() == 1) {
          continue;
        }
        final values = cloudTrip.toMap()
          ..remove('id')
          ..['owner_user_id'] = userId
          ..['sync_dirty'] = 0;
        if (existing.isEmpty) {
          await txn.insert('trip_records', values);
          continue;
        }
        final localUpdatedAt = DateTime.parse(
          existing.first['updated_at'] as String,
        );
        if (cloudTrip.updatedAt.isAfter(localUpdatedAt)) {
          await txn.update(
            'trip_records',
            values,
            where: 'client_id = ?',
            whereArgs: [cloudTrip.clientId],
          );
        } else if (cloudTrip.ticketId != null &&
            existing.first['ticket_id'] != cloudTrip.ticketId) {
          await txn.update(
            'trip_records',
            {'ticket_id': cloudTrip.ticketId, 'owner_user_id': userId},
            where: 'client_id = ?',
            whereArgs: [cloudTrip.clientId],
          );
        }
      }
    });
  }

  Future<String?> getSetting(String key) async {
    final db = await database;
    final rows = await db.query(
      'app_settings',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  Future<void> setSetting(String key, String? value) async {
    final db = await database;
    if (value == null) {
      await db.delete('app_settings', where: 'key = ?', whereArgs: [key]);
    } else {
      await db.insert('app_settings', {
        'key': key,
        'value': value,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Future<void> releaseTripsForUser(String userId) async {
    final db = await database;
    await db.update(
      'trip_records',
      {'owner_user_id': null},
      where: 'owner_user_id = ?',
      whereArgs: [userId],
    );
  }

  void _notifyTripsChanged() {
    final callback = onTripsChanged;
    if (callback != null) unawaited(callback());
  }
}
