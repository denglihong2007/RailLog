import 'package:raillog/src/models/dashboard_trip_entry.dart';
import 'package:raillog/src/models/public_user_dashboard.dart';

class GlobalStatistics {
  const GlobalStatistics({
    required this.site,
    required this.users,
    required this.trips,
    required this.elements,
  });

  factory GlobalStatistics.fromJson(Map<String, dynamic> json) {
    return GlobalStatistics(
      site: SiteStatistics.fromJson(json['site'] as Map<String, dynamic>),
      users: UserLeaderboards.fromJson(json['users'] as Map<String, dynamic>),
      trips: TripLeaderboards.fromJson(json['trips'] as Map<String, dynamic>),
      elements: ElementLeaderboards.fromJson(
        json['elements'] as Map<String, dynamic>,
      ),
    );
  }

  final SiteStatistics site;
  final UserLeaderboards users;
  final TripLeaderboards trips;
  final ElementLeaderboards elements;
}

class SiteStatistics {
  const SiteStatistics({
    required this.total,
    required this.thisYear,
    required this.thisMonth,
    required this.thisWeek,
    required this.totalMetrics,
    required this.thisYearMetrics,
    required this.thisMonthMetrics,
    required this.thisWeekMetrics,
    required this.metrics,
  });

  factory SiteStatistics.fromJson(Map<String, dynamic> json) {
    SitePeriodStatistics period(String key, String countKey) {
      final value = json[key];
      if (value is Map<String, dynamic>) {
        return SitePeriodStatistics.fromJson(value);
      }
      return SitePeriodStatistics.onlyTrips((json[countKey] as num).toInt());
    }

    final metrics = json['metrics'];
    return SiteStatistics(
      total: (json['total'] as num).toInt(),
      thisYear: (json['thisYear'] as num).toInt(),
      thisMonth: (json['thisMonth'] as num).toInt(),
      thisWeek: (json['thisWeek'] as num).toInt(),
      totalMetrics: period('totalMetrics', 'total'),
      thisYearMetrics: period('thisYearMetrics', 'thisYear'),
      thisMonthMetrics: period('thisMonthMetrics', 'thisMonth'),
      thisWeekMetrics: period('thisWeekMetrics', 'thisWeek'),
      metrics: metrics is Map<String, dynamic>
          ? SiteTripMetrics.fromJson(metrics)
          : const SiteTripMetrics.empty(),
    );
  }

  final int total;
  final int thisYear;
  final int thisMonth;
  final int thisWeek;
  final SitePeriodStatistics totalMetrics;
  final SitePeriodStatistics thisYearMetrics;
  final SitePeriodStatistics thisMonthMetrics;
  final SitePeriodStatistics thisWeekMetrics;

  /// 全站出行指标（累计口径）。旧版接口没有这个字段时各分布为空。
  final SiteTripMetrics metrics;
}

class SitePeriodStatistics {
  const SitePeriodStatistics({
    required this.tripCount,
    required this.mileageKm,
    required this.durationSeconds,
    required this.spending,
  });

  const SitePeriodStatistics.onlyTrips(this.tripCount)
    : mileageKm = 0,
      durationSeconds = 0,
      spending = 0;

  factory SitePeriodStatistics.fromJson(Map<String, dynamic> json) =>
      SitePeriodStatistics(
        tripCount: (json['tripCount'] as num).toInt(),
        mileageKm: (json['mileageKm'] as num).toDouble(),
        durationSeconds: (json['durationSeconds'] as num).toDouble(),
        spending: (json['spending'] as num).toDouble(),
      );

  final int tripCount;
  final double mileageKm;
  final double durationSeconds;
  final double spending;
}

/// 直方图的一格，[lower, upper) 左闭右开；最后一格是开区间 [lower, +∞)，upper 为空。
class SiteMetricBin {
  const SiteMetricBin({
    required this.lower,
    required this.upper,
    required this.count,
  });

  factory SiteMetricBin.fromJson(Map<String, dynamic> json) => SiteMetricBin(
    lower: (json['lower'] as num).toDouble(),
    upper: (json['upper'] as num?)?.toDouble(),
    count: (json['count'] as num).toInt(),
  );

  final double lower;
  final double? upper;
  final int count;
}

/// 一项全站指标的平均值、样本数与按固定组距分箱后的分布。
class SiteMetricDistribution {
  const SiteMetricDistribution({
    required this.average,
    required this.sampleCount,
    required this.binWidth,
    required this.bins,
  });

  const SiteMetricDistribution.empty(this.binWidth)
    : average = null,
      sampleCount = 0,
      bins = const [];

  factory SiteMetricDistribution.fromJson(Map<String, dynamic> json) =>
      SiteMetricDistribution(
        average: (json['average'] as num?)?.toDouble(),
        sampleCount: (json['sampleCount'] as num).toInt(),
        binWidth: (json['binWidth'] as num).toDouble(),
        bins: (json['bins'] as List<dynamic>? ?? const [])
            .map((row) => SiteMetricBin.fromJson(row as Map<String, dynamic>))
            .toList(growable: false),
      );

  final double? average;
  final int sampleCount;
  final double binWidth;
  final List<SiteMetricBin> bins;

  bool get hasSamples => sampleCount > 0;
}

/// 全站范围内的出行指标，口径与行程趋势页的 TripMetricsStatistics 一致。
class SiteTripMetrics {
  const SiteTripMetrics({
    required this.tripCount,
    required this.speedKmh,
    required this.mileageKm,
    required this.unitPriceYuanPerKm,
    required this.ticketPrice,
    required this.durationMinutes,
  });

  const SiteTripMetrics.empty()
    : tripCount = 0,
      speedKmh = const SiteMetricDistribution.empty(5),
      mileageKm = const SiteMetricDistribution.empty(10),
      unitPriceYuanPerKm = const SiteMetricDistribution.empty(0.01),
      ticketPrice = const SiteMetricDistribution.empty(5),
      durationMinutes = const SiteMetricDistribution.empty(15);

  factory SiteTripMetrics.fromJson(Map<String, dynamic> json) =>
      SiteTripMetrics(
        tripCount: (json['tripCount'] as num).toInt(),
        speedKmh: SiteMetricDistribution.fromJson(
          json['speedKmh'] as Map<String, dynamic>,
        ),
        mileageKm: SiteMetricDistribution.fromJson(
          json['mileageKm'] as Map<String, dynamic>,
        ),
        unitPriceYuanPerKm: SiteMetricDistribution.fromJson(
          json['unitPriceYuanPerKm'] as Map<String, dynamic>,
        ),
        ticketPrice: SiteMetricDistribution.fromJson(
          json['ticketPrice'] as Map<String, dynamic>,
        ),
        durationMinutes: SiteMetricDistribution.fromJson(
          json['durationMinutes'] as Map<String, dynamic>,
        ),
      );

  final int tripCount;
  final SiteMetricDistribution speedKmh;
  final SiteMetricDistribution mileageKm;
  final SiteMetricDistribution unitPriceYuanPerKm;
  final SiteMetricDistribution ticketPrice;
  final SiteMetricDistribution durationMinutes;

  bool get hasSamples =>
      speedKmh.hasSamples ||
      mileageKm.hasSamples ||
      unitPriceYuanPerKm.hasSamples ||
      ticketPrice.hasSamples ||
      durationMinutes.hasSamples;
}

class UserRankingEntry {
  const UserRankingEntry({
    required this.rank,
    required this.user,
    required this.value,
  });

  factory UserRankingEntry.fromJson(Map<String, dynamic> json) =>
      UserRankingEntry(
        rank: (json['rank'] as num).toInt(),
        user: PublicUser.fromJson(json['user'] as Map<String, dynamic>),
        value: (json['value'] as num).toDouble(),
      );

  final int rank;
  final PublicUser user;
  final double value;
}

class UserLeaderboards {
  const UserLeaderboards({
    required this.totalSpending,
    required this.tripCount,
    required this.durationSeconds,
    required this.mileageKm,
    required this.achievementExperience,
  });

  factory UserLeaderboards.fromJson(Map<String, dynamic> json) =>
      UserLeaderboards(
        totalSpending: _users(json['totalSpending']),
        tripCount: _users(json['tripCount']),
        durationSeconds: _users(json['durationSeconds']),
        mileageKm: _users(json['mileageKm']),
        achievementExperience: _users(json['achievementExperience']),
      );

  final List<UserRankingEntry> totalSpending;
  final List<UserRankingEntry> tripCount;
  final List<UserRankingEntry> durationSeconds;
  final List<UserRankingEntry> mileageKm;
  final List<UserRankingEntry> achievementExperience;
}

class TripRankingEntry {
  const TripRankingEntry({
    required this.rank,
    required this.user,
    required this.trip,
    required this.value,
  });

  factory TripRankingEntry.fromJson(Map<String, dynamic> json) {
    return TripRankingEntry(
      rank: (json['rank'] as num).toInt(),
      user: PublicUser.fromJson(json['user'] as Map<String, dynamic>),
      trip: _tripSummary(json['trip'] as Map<String, dynamic>),
      value: (json['value'] as num).toDouble(),
    );
  }

  final int rank;
  final PublicUser user;
  final DashboardTripEntry trip;
  final double value;
}

class TripLeaderboards {
  const TripLeaderboards({
    required this.singleSpending,
    required this.mileageKm,
    required this.durationSeconds,
    required this.bestValueYuanPerKm,
    required this.luxuryYuanPerKm,
    required this.slowestAverageSpeedKmh,
    required this.fastestAverageSpeedKmh,
  });

  factory TripLeaderboards.fromJson(Map<String, dynamic> json) =>
      TripLeaderboards(
        singleSpending: _trips(json['singleSpending']),
        mileageKm: _trips(json['mileageKm']),
        durationSeconds: _trips(json['durationSeconds']),
        bestValueYuanPerKm: _trips(json['bestValueYuanPerKm']),
        luxuryYuanPerKm: _trips(json['luxuryYuanPerKm']),
        slowestAverageSpeedKmh: _trips(json['slowestAverageSpeedKmh']),
        fastestAverageSpeedKmh: _trips(json['fastestAverageSpeedKmh']),
      );

  final List<TripRankingEntry> singleSpending;
  final List<TripRankingEntry> mileageKm;
  final List<TripRankingEntry> durationSeconds;
  final List<TripRankingEntry> bestValueYuanPerKm;
  final List<TripRankingEntry> luxuryYuanPerKm;
  final List<TripRankingEntry> slowestAverageSpeedKmh;
  final List<TripRankingEntry> fastestAverageSpeedKmh;
}

class ElementRankingEntry {
  const ElementRankingEntry({
    required this.rank,
    required this.name,
    required this.value,
    this.averageRating,
  });

  factory ElementRankingEntry.fromJson(Map<String, dynamic> json) =>
      ElementRankingEntry(
        rank: (json['rank'] as num).toInt(),
        name: json['name'] as String,
        value: (json['value'] as num).toInt(),
        averageRating: (json['averageRating'] as num?)?.toDouble(),
      );

  final int rank;
  final String name;
  final int value;

  /// 该要素在全站评价里的平均星级；没有评价时为空。
  final double? averageRating;
}

class ElementLeaderboards {
  const ElementLeaderboards({
    required this.stations,
    required this.routes,
    required this.trains,
    required this.rollingStocks,
    required this.companies,
  });

  factory ElementLeaderboards.fromJson(Map<String, dynamic> json) =>
      ElementLeaderboards(
        stations: _elements(json['stations']),
        routes: _elements(json['routes']),
        trains: _elements(json['trains']),
        rollingStocks: _elements(json['rollingStocks']),
        companies: _elements(json['companies']),
      );

  final List<ElementRankingEntry> stations;
  final List<ElementRankingEntry> routes;
  final List<ElementRankingEntry> trains;
  final List<ElementRankingEntry> rollingStocks;
  final List<ElementRankingEntry> companies;
}

List<UserRankingEntry> _users(Object? value) =>
    (value as List<dynamic>? ?? const [])
        .map((row) => UserRankingEntry.fromJson(row as Map<String, dynamic>))
        .toList(growable: false);

List<TripRankingEntry> _trips(Object? value) =>
    (value as List<dynamic>? ?? const [])
        .map((row) => TripRankingEntry.fromJson(row as Map<String, dynamic>))
        .toList(growable: false);

List<ElementRankingEntry> _elements(Object? value) =>
    (value as List<dynamic>? ?? const [])
        .map((row) => ElementRankingEntry.fromJson(row as Map<String, dynamic>))
        .toList(growable: false);

DashboardTripEntry _tripSummary(Map<String, dynamic> json) {
  final ticketId = (json['ticketId'] as num).toInt();
  final createdAt = DateTime.parse(json['createdAt'] as String).toLocal();
  return DashboardTripEntry(
    id: -ticketId,
    ticketId: ticketId,
    trainNumber: json['trainNumber'] as String,
    fromStation: json['fromStation'] as String,
    toStation: json['toStation'] as String,
    departureTime: json['departureTime'] is String
        ? DateTime.parse(json['departureTime'] as String).toLocal()
        : createdAt,
    arrivalTime: json['arrivalTime'] is String
        ? DateTime.parse(json['arrivalTime'] as String).toLocal()
        : null,
    mileageKm: (json['mileageKm'] as num).toDouble(),
    seatType: json['seatType'] as String?,
    seatNumber: json['seatNumber'] as String?,
    price: (json['price'] as num).toDouble(),
    isRailTrip: json['isRailTrip'] as bool? ?? true,
  );
}
