import 'package:raillog/src/models/journey_stations.dart';
import 'package:raillog/src/models/trip_record.dart';
import 'package:raillog/src/services/rail_track_service.dart';
import 'package:raillog/src/services/route_service.dart';
import 'package:raillog/src/services/trip_map_service.dart';

/// 地图渲染所需的本地数据。车站坐标、轨道折线和经由站解析互相独立，
/// 全量地图与主页地图共用这一份装载流程。
class TripMapSourceData {
  const TripMapSourceData({
    required this.trips,
    required this.coordinates,
    required this.journeyStations,
    required this.tracks,
  });

  final List<TripRecord> trips;
  final StationCoordinateIndex coordinates;
  final Map<String, JourneyStations> journeyStations;
  final RailTrackIndex tracks;
}

Future<TripMapSourceData> loadTripMapSourceData(List<TripRecord> trips) async {
  final results = await Future.wait([
    RouteService.resolveTripStations(trips),
    // 轨道折线是可选增强：读不到也不影响地图，站间退回直线。
    RailTrackService.loadData().catchError(
      (_) => const RailTrackData.empty(),
    ),
    TripMapService.loadCoordinatesCsv(),
  ]);
  final railData = results[1] as RailTrackData;
  return TripMapSourceData(
    trips: trips,
    // rail_tracks.db 的 stations 表是权威：它已按线路几何消歧过同名车站，无条件
    // 采信（见 StationCoordinateIndex.fromSources）。coordinates.csv 只补它没有的
    // 站；没有管线数据时 stations 为空，等价于只用 CSV。
    coordinates: StationCoordinateIndex.fromSources(
      railData.stations.all,
      results[2] as String,
    ),
    journeyStations: results[0] as Map<String, JourneyStations>,
    tracks: railData.tracks,
  );
}
