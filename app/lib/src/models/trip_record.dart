import 'dart:convert';
import 'dart:math';
import 'via_route_segment.dart';

class TripRecord {
  final int id;
  final int? ticketId;
  final String clientId;
  final String? ownerUserId;
  final String trainNumber;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;
  final String? rollingStock;
  final String? companyName;
  final String fromStation;
  final String toStation;
  final DateTime departureTime;
  final DateTime? arrivalTime;
  final double mileageKm;
  final List<ViaRouteSegment> viaRouteSegments;
  final String? seatType;
  final String? seatNumber;
  final double price;
  final bool isRailTrip;
  final bool isLocalOnly;
  final String? notes;
  final String? groupName;

  String get ticketLabel => ticketId == null ? '本地 #$id' : '#$ticketId';

  double? get averageSpeedKmh {
    final arrival = arrivalTime;
    if (arrival == null || mileageKm <= 0) return null;
    final duration = arrival.difference(departureTime);
    if (duration <= Duration.zero) return null;
    return mileageKm / (duration.inMilliseconds / 3600000);
  }

  double? get averagePricePerKm {
    if (mileageKm <= 0) return null;
    return price / mileageKm;
  }

  TripRecord({
    required this.id,
    this.ticketId,
    String? clientId,
    this.ownerUserId,
    required this.trainNumber,
    DateTime? createdAt,
    DateTime? updatedAt,
    this.deletedAt,
    this.rollingStock,
    this.companyName,
    required this.fromStation,
    required this.toStation,
    required this.departureTime,
    this.arrivalTime,
    this.mileageKm = 0.0,
    required this.viaRouteSegments,
    this.seatType,
    this.seatNumber,
    this.price = 0.0,
    this.isRailTrip = true,
    this.isLocalOnly = false,
    this.notes,
    this.groupName,
  }) : clientId = clientId ?? _newClientId(),
       createdAt = createdAt ?? DateTime.now(),
       updatedAt = updatedAt ?? DateTime.now();

  /// 批量维护只改其中一两个字段，其余原样带过来。
  ///
  /// 只覆盖重建会用到的字段，传 `null` 表示保留原值——到点目前不需要清空。
  TripRecord copyWith({
    DateTime? arrivalTime,
    double? mileageKm,
    List<ViaRouteSegment>? viaRouteSegments,
  }) {
    return TripRecord(
      id: id,
      ticketId: ticketId,
      clientId: clientId,
      ownerUserId: ownerUserId,
      trainNumber: trainNumber,
      createdAt: createdAt,
      updatedAt: updatedAt,
      deletedAt: deletedAt,
      rollingStock: rollingStock,
      companyName: companyName,
      fromStation: fromStation,
      toStation: toStation,
      departureTime: departureTime,
      arrivalTime: arrivalTime ?? this.arrivalTime,
      mileageKm: mileageKm ?? this.mileageKm,
      viaRouteSegments: viaRouteSegments ?? this.viaRouteSegments,
      seatType: seatType,
      seatNumber: seatNumber,
      price: price,
      isRailTrip: isRailTrip,
      isLocalOnly: isLocalOnly,
      notes: notes,
      groupName: groupName,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'ticket_id': ticketId,
      'client_id': clientId,
      'owner_user_id': ownerUserId,
      'train_number': trainNumber,
      'created_at': createdAt.toIso8601String(),
      'updated_at': updatedAt.toIso8601String(),
      'deleted_at': deletedAt?.toIso8601String(),
      'rolling_stock': rollingStock,
      'company_name': companyName,
      'from_station': fromStation,
      'to_station': toStation,
      'departure_time': departureTime.toIso8601String(),
      'arrival_time': arrivalTime?.toIso8601String(),
      'mileage_km': mileageKm,
      'via_route_segments': jsonEncode(
        viaRouteSegments.map((e) => e.toJson()).toList(),
      ),
      'seat_type': seatType,
      'seat_number': seatNumber,
      'price': price,
      'is_rail_trip': isRailTrip ? 1 : 0,
      'is_local_only': isLocalOnly ? 1 : 0,
      'notes': notes,
      'group_name': groupName,
    };
  }

  factory TripRecord.fromMap(Map<String, dynamic> map) {
    // 经由线路可能缺失或是空串（服务端在无有效数据时返回空串），
    // 直接 jsonDecode('') 会抛 FormatException，把整批读取打断。
    final rawSegments = map['via_route_segments'] as String?;
    final List<dynamic> segmentsJson = (rawSegments == null ||
            rawSegments.trim().isEmpty)
        ? const <dynamic>[]
        : jsonDecode(rawSegments) as List<dynamic>;
    final segments = segmentsJson
        .whereType<Map<String, dynamic>>()
        .map(ViaRouteSegment.fromJson)
        .toList();

    return TripRecord(
      id: map['id'] as int,
      ticketId: (map['ticket_id'] as num?)?.toInt(),
      clientId: map['client_id'] as String?,
      ownerUserId: map['owner_user_id'] as String?,
      trainNumber: map['train_number'] as String,
      createdAt: DateTime.parse(map['created_at'] as String),
      updatedAt: map['updated_at'] == null
          ? DateTime.parse(map['created_at'] as String)
          : DateTime.parse(map['updated_at'] as String),
      deletedAt: map['deleted_at'] == null
          ? null
          : DateTime.parse(map['deleted_at'] as String),
      rollingStock: map['rolling_stock'] as String?,
      companyName: map['company_name'] as String?,
      fromStation: map['from_station'] as String,
      toStation: map['to_station'] as String,
      departureTime: DateTime.parse(map['departure_time'] as String),
      arrivalTime: map['arrival_time'] != null
          ? DateTime.parse(map['arrival_time'] as String)
          : null,
      mileageKm: (map['mileage_km'] as num).toDouble(),
      viaRouteSegments: segments,
      seatType: map['seat_type'] as String?,
      seatNumber: map['seat_number'] as String?,
      price: (map['price'] as num).toDouble(),
      isRailTrip: (map['is_rail_trip'] as int) == 1,
      isLocalOnly: (map['is_local_only'] as num?)?.toInt() == 1,
      notes: map['notes'] as String?,
      groupName: map['group_name'] as String?,
    );
  }

  static String createClientId() => _newClientId();
}

String _newClientId() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  return bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
}
