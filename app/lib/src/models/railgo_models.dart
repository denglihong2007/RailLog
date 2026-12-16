import 'package:raillog/src/models/train_schedule_stop.dart';

/// RailGo `/api/train/query` 与站到站接口共用的时刻表停靠站。
class RailGoTimetableStop {
  const RailGoTimetableStop({
    required this.station,
    required this.stationTelecode,
    required this.arrive,
    required this.depart,
    required this.day,
    required this.stopTime,
    required this.distance,
    required this.runTime,
  });

  final String station;
  final String stationTelecode;
  final String arrive;
  final String depart;
  final int day;
  final int stopTime;
  final double distance;
  final int runTime;

  factory RailGoTimetableStop.fromJson(Map<String, dynamic> json) {
    return RailGoTimetableStop(
      station: _text(json['station']),
      stationTelecode: _text(json['stationTelecode']).toUpperCase(),
      arrive: _text(json['arrive']),
      depart: _text(json['depart']),
      day: _integer(json['day']),
      stopTime: _integer(json['stopTime']),
      distance: _number(json['distance']),
      runTime: _integer(json['runTime']),
    );
  }

  /// 转成路线推断认识的站序：累计里程放在 [TrainScheduleStop.mileage]，
  /// 缺失里程（0）交由 `historicalSectionDistances` 统一判成 null。
  TrainScheduleStop toScheduleStop() {
    return TrainScheduleStop(
      stationName: station,
      stationNo: stationTelecode,
      arriveTime: arrive,
      startTime: depart,
      runningTime: '',
      arriveDay: day > 0 ? '第${day + 1}日' : '',
      arriveDayDifference: day,
      mileage: distance,
    );
  }
}

/// `/api/train/sts_query` 返回的一趟车。
class RailGoStsTrain {
  const RailGoStsTrain({
    required this.number,
    required this.numberKind,
    required this.type,
    required this.timetable,
    required this.bureauName,
    required this.runner,
    required this.carOwner,
    required this.car,
    required this.rundays,
    required this.numberFull,
    required this.fromStationTelecode,
    required this.toStationTelecode,
    required this.fromPos,
    required this.toPos,
    required this.fromDepart,
    required this.toArrive,
    required this.dayDiff,
    required this.passTime,
  });

  final String number;
  final String numberKind;
  final String type;
  final List<RailGoTimetableStop> timetable;
  final String bureauName;
  final String runner;
  final String carOwner;
  final String car;
  final List<String> rundays;
  final List<String> numberFull;
  final String fromStationTelecode;
  final String toStationTelecode;
  final int fromPos;
  final int toPos;
  final String fromDepart;
  final String toArrive;
  final int dayDiff;
  final String passTime;

  factory RailGoStsTrain.fromJson(Map<String, dynamic> json) {
    return RailGoStsTrain(
      number: _text(json['number']),
      numberKind: _text(json['numberKind']),
      type: _text(json['type']),
      timetable: _parseTimetable(json['timetable']),
      bureauName: _text(json['bureauName']),
      runner: _text(json['runner']),
      carOwner: _text(json['carOwner']),
      car: _text(json['car']),
      rundays: _stringList(json['rundays']),
      numberFull: _stringList(json['numberFull']),
      fromStationTelecode: _text(json['fromStationTelecode']).toUpperCase(),
      toStationTelecode: _text(json['toStationTelecode']).toUpperCase(),
      fromPos: _integer(json['fromPos']),
      toPos: _integer(json['toPos']),
      fromDepart: _text(json['fromDepart']),
      toArrive: _text(json['toArrive']),
      dayDiff: _integer(json['dayDiff']),
      passTime: _text(json['passTime']),
    );
  }
}

/// `/api/train/query` 返回的整趟车信息。
class RailGoTrainInfo {
  const RailGoTrainInfo({
    required this.number,
    required this.numberKind,
    required this.type,
    required this.timetable,
    required this.bureauName,
    required this.runner,
    required this.carOwner,
    required this.car,
    required this.rundays,
    required this.numberFull,
  });

  final String number;
  final String numberKind;
  final String type;
  final List<RailGoTimetableStop> timetable;
  final String bureauName;
  final String runner;
  final String carOwner;
  final String car;
  final List<String> rundays;
  final List<String> numberFull;

  factory RailGoTrainInfo.fromJson(Map<String, dynamic> json) {
    return RailGoTrainInfo(
      number: _text(json['number']),
      numberKind: _text(json['numberKind']),
      type: _text(json['type']),
      timetable: _parseTimetable(json['timetable']),
      bureauName: _text(json['bureauName']),
      runner: _text(json['runner']),
      carOwner: _text(json['carOwner']),
      car: _text(json['car']),
      rundays: _stringList(json['rundays']),
      numberFull: _stringList(json['numberFull']),
    );
  }
}

class RailGoStationInfo {
  const RailGoStationInfo({
    required this.name,
    required this.telecode,
    required this.bureau,
    required this.belong,
    required this.city,
    required this.province,
  });

  final String name;
  final String telecode;
  final String bureau;
  final String belong;
  final String city;
  final String province;

  factory RailGoStationInfo.fromJson(Map<String, dynamic> json) {
    return RailGoStationInfo(
      name: _text(json['name']),
      telecode: _text(json['telecode']).toUpperCase(),
      bureau: _text(json['bureau']),
      belong: _text(json['belong']),
      city: _text(json['city']),
      province: _text(json['province']),
    );
  }
}

/// `/api/station/query` 的 trains 数组里的一趟过站车。
class RailGoStationTrain {
  const RailGoStationTrain({
    required this.number,
    required this.numberKind,
    required this.type,
    required this.arrive,
    required this.depart,
    required this.stopTime,
    required this.indexStopThere,
    required this.fromStation,
    required this.fromStationTelecode,
    required this.toStation,
    required this.toStationTelecode,
  });

  final String number;
  final String numberKind;
  final String type;
  final String arrive;
  final String depart;
  final int stopTime;
  final int indexStopThere;
  final String fromStation;
  final String fromStationTelecode;
  final String toStation;
  final String toStationTelecode;

  factory RailGoStationTrain.fromJson(Map<String, dynamic> json) {
    final from = json['fromStation'];
    final to = json['toStation'];
    final fromMap = from is Map<String, dynamic>
        ? from
        : const <String, dynamic>{};
    final toMap = to is Map<String, dynamic> ? to : const <String, dynamic>{};
    return RailGoStationTrain(
      number: _text(json['number']),
      numberKind: _text(json['numberKind']),
      type: _text(json['type']),
      arrive: _text(json['arrive']),
      depart: _text(json['depart']),
      stopTime: _integer(json['stopTime']),
      indexStopThere: _integer(json['indexStopThere']),
      fromStation: _text(fromMap['station']),
      fromStationTelecode: _text(fromMap['stationTelecode']).toUpperCase(),
      toStation: _text(toMap['station']),
      toStationTelecode: _text(toMap['stationTelecode']).toUpperCase(),
    );
  }
}

class RailGoStationQuery {
  const RailGoStationQuery({required this.station, required this.trains});

  final RailGoStationInfo station;
  final List<RailGoStationTrain> trains;
}

List<RailGoTimetableStop> _parseTimetable(Object? value) {
  if (value is! List) return const [];
  return [
    for (final item in value)
      if (item is Map<String, dynamic>) RailGoTimetableStop.fromJson(item),
  ];
}

List<String> _stringList(Object? value) {
  if (value is! List) return const [];
  return [for (final item in value) item.toString()];
}

String _text(Object? value) => value?.toString().trim() ?? '';

int _integer(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}

double _number(Object? value) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '') ?? 0;
}
