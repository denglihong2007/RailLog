using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using Microsoft.Data.Sqlite;
using Microsoft.Extensions.Caching.Memory;
using RailLog.API.Models;

namespace RailLog.API.Services;

public sealed record AnnualReportFactsBundle(
    int Year,
    string UserId,
    string GeneratedAt,
    string DataThrough,
    AnnualReportFacts Facts,
    AnnualReportFacts NarrativeFacts,
    string FactsHash,
    string? TripTable,
    IReadOnlySet<long> TripIds);

public sealed record StoredAnnualNarrative(
    string FactsHash,
    string PayloadJson,
    string Model,
    DateTime UpdatedAt);

public sealed partial class RailLogDatabase
{
    public static readonly JsonSerializerOptions AnnualReportJsonOptions =
        new(JsonSerializerDefaults.Web)
        {
            Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
        };

    private const int AnnualReportMinimalMaxTrips = 4;
    private const int AnnualReportFullMinTrips = 20;
    private const double AnnualNightHourShare = 0.35;
    private const int AnnualRareEntityLimit = 5;
    private const int AnnualRareListLimit = 6;
    private const int AnnualNewStationSampleLimit = 5;
    private const int AnnualAchievementSampleLimit = 12;

    private enum AnnualReportTier
    {
        Minimal,
        Medium,
        Full,
    }

    private sealed record AnnualTripRow(
        long Id,
        string TrainNumber,
        DateTime TravelDate,
        DateTime? DepartureTime,
        DateTime? ArrivalTime,
        string FromStation,
        string ToStation,
        double MileageKm,
        IReadOnlyList<string> RouteNames,
        string? SeatType,
        string? RollingStock,
        double Price)
    {
        public DateTime LocalDay => (DepartureTime ?? TravelDate).Date;
    }

    private sealed record AnnualUserMetrics(
        int TripsCount,
        int StationsCount,
        int CitiesCount,
        double RepeatRatio,
        double ModeHourShare,
        double SeatConcentration,
        double NightShare,
        double TrainConcentration,
        double ModelConcentration,
        double Concentration,
        double WeekendShare,
        double AvgKm,
        double LongDistanceShare,
        int ActiveMonths,
        int ActiveDays);

    private sealed record AnnualUserAggregate(
        string UserId,
        IReadOnlyList<AnnualTripRow> Trips,
        double Km,
        IReadOnlyDictionary<string, string> Stations,
        IReadOnlyDictionary<string, string> Routes,
        IReadOnlyDictionary<string, string> Cities,
        IReadOnlyDictionary<string, string> Trains,
        AnnualUserMetrics Metrics,
        string? RepeatFrom,
        string? RepeatTo,
        int RepeatPairCount)
    {
        public string Prototype { get; init; } = "wanderer";
        public double RarityScore { get; init; }
    }

    private sealed record AnnualThresholds(
        double TripsP25,
        double TripsP75,
        double StationsP50,
        double StationsP75,
        double StationsP80,
        double ConcentrationP50,
        double ConcentrationP75,
        double ModelConcentrationP90,
        double TrainConcentrationP90,
        double TripsP50,
        double RepeatRatioP75,
        double WeekendP75,
        double AvgKmP75,
        double LongDistanceP75,
        double MonthsP75);

    private sealed record AnnualSiteSnapshot(
        int Year,
        IReadOnlyDictionary<string, AnnualUserAggregate> Users,
        int TotalUsers,
        double[] TripsSorted,
        double[] KmSorted,
        double[] StationsSorted,
        double[] RaritySorted,
        IReadOnlyDictionary<string, double> PrototypeShares,
        IReadOnlyDictionary<string, int> StationUsers,
        IReadOnlyDictionary<string, int> RouteUsers,
        IReadOnlyDictionary<string, int> TrainUsers);

    private readonly Lazy<IReadOnlyDictionary<string, string>> _stationCities = new(
        LoadStationCities,
        LazyThreadSafetyMode.ExecutionAndPublication);

    // ---- 公开查询 ----

    public async Task<AnnualReportFactsBundle?> GetAnnualReportFactsAsync(
        string userId,
        int year,
        CancellationToken cancellationToken = default)
    {
        var snapshot = await GetAnnualSnapshotAsync(year, cancellationToken);
        if (!snapshot.Users.TryGetValue(userId, out var aggregate)) return null;
        if (aggregate.Trips.Count == 0) return null;

        var yearTrips = aggregate.Trips;
        var tier = TierOf(yearTrips.Count);
        var cityAvailable = _stationCities.Value.Count > 0;

        await using var connection = OpenConnection();
        await connection.OpenAsync(cancellationToken);
        var lifetimeTrips = await LoadAnnualUserTripsAsync(connection, userId, cancellationToken);

        var profile = BuildAnnualLifetimeProfile(
            lifetimeTrips,
            yearTrips,
            year,
            cityAvailable);

        var cover = new AnnualCoverFacts(
            yearTrips.Count,
            Round(aggregate.Km, 1),
            aggregate.Stations.Count,
            cityAvailable ? aggregate.Cities.Count : null,
            snapshot.Users.Values.Count(item => item.Trips.Count > yearTrips.Count) + 1,
            snapshot.TotalUsers,
            PercentileRank(snapshot.TripsSorted, yearTrips.Count));

        AnnualJourneyBaseline? prev = null;
        AnnualJourneyDelta? delta = null;
        if (profile.PreviousTrips > 0)
        {
            prev = new AnnualJourneyBaseline(
                profile.PreviousTrips,
                Round(profile.PreviousKm, 1),
                profile.PreviousNewStations);
            delta = new AnnualJourneyDelta(
                yearTrips.Count - profile.PreviousTrips,
                Round(aggregate.Km - profile.PreviousKm, 1),
                profile.NewStations - profile.PreviousNewStations);
        }

        var journey = new AnnualJourneyFacts(
            prev,
            delta,
            Round(profile.LifetimeKm, 1),
            profile.LifetimeKm > 0 ? Round(aggregate.Km / profile.LifetimeKm, 3) : null,
            profile.YearsRecorded);

        var health = BuildAnnualHealthFacts(yearTrips);

        AnnualShapeFacts? shape = null;
        AnnualPlacesFacts? places = null;
        AnnualRecordsFacts? records = null;
        AnnualSocietyFacts? society = null;
        AnnualDayFacts? day = null;
        AnnualAchievementsFacts? achievements = null;
        AnnualPersonaFacts? persona = null;
        AnnualTravelFacts? travel = null;

        if (tier != AnnualReportTier.Minimal)
        {
            places = BuildAnnualPlacesFacts(profile);
            records = BuildAnnualRecordsFacts(yearTrips);
            society = BuildAnnualSocietyFacts(snapshot, aggregate);
            travel = BuildAnnualTravelFacts(aggregate);
            persona = new AnnualPersonaFacts(
                aggregate.Prototype,
                Round(snapshot.PrototypeShares.GetValueOrDefault(aggregate.Prototype), 3),
                [
                    new AnnualPersonaTrait("trips", "趟次", yearTrips.Count),
                    new AnnualPersonaTrait("stations", "到访车站", aggregate.Stations.Count),
                    new AnnualPersonaTrait(
                        "repeatRatio",
                        "重复区间占比",
                        Round(aggregate.Metrics.RepeatRatio, 3)),
                ]);
        }

        if (tier == AnnualReportTier.Full)
        {
            shape = BuildAnnualShapeFacts(yearTrips, aggregate);
            day = BuildAnnualDayFacts(yearTrips);
            achievements = await BuildAnnualAchievementsFactsAsync(
                connection,
                userId,
                year,
                cancellationToken);
        }

        var facts = new AnnualReportFacts(
            cover,
            journey,
            shape,
            places,
            records,
            society,
            day,
            achievements,
            persona,
            health,
            travel);
        var narrativeFacts = facts with
        {
            Records = facts.Records is null
                ? null
                : facts.Records with { Priciest = null },
        };
        var factsHash = ComputeAnnualFactsHash(year, narrativeFacts);
        var generatedAt = DateTimeOffset.Now.ToString(
            "yyyy-MM-ddTHH:mm:sszzz",
            CultureInfo.InvariantCulture);
        var dataThrough = BuildAnnualDataThrough(year);
        var tripTable = tier == AnnualReportTier.Minimal
            ? null
            : BuildAnnualTripTable(yearTrips);
        var tripIds = yearTrips.Select(trip => trip.Id).ToHashSet();

        return new AnnualReportFactsBundle(
            year,
            userId,
            generatedAt,
            dataThrough,
            facts,
            narrativeFacts,
            factsHash,
            tripTable,
            tripIds);
    }

    private static string BuildAnnualDataThrough(int year)
    {
        var today = DateTime.Today;
        if (year >= today.Year)
            return today.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
        return $"{year:0000}-12-31";
    }

    private static AnnualReportTier TierOf(int trips) =>
        trips <= AnnualReportMinimalMaxTrips
            ? AnnualReportTier.Minimal
            : trips < AnnualReportFullMinTrips
                ? AnnualReportTier.Medium
                : AnnualReportTier.Full;

    private static string ComputeAnnualFactsHash(int year, AnnualReportFacts facts)
    {
        var json = JsonSerializer.Serialize(facts, AnnualReportJsonOptions);
        var hash = SHA256.HashData(Encoding.UTF8.GetBytes($"{year}\n{json}"));
        return Convert.ToHexString(hash).ToLowerInvariant();
    }

    private static string BuildAnnualTripTable(IReadOnlyList<AnnualTripRow> trips) =>
        string.Join(
            "\n",
            trips
                .OrderBy(trip => trip.LocalDay)
                .ThenBy(trip => trip.DepartureTime ?? DateTime.MaxValue)
                .ThenBy(trip => trip.Id)
                .Select(trip => string.Join(
                    '|',
                    trip.LocalDay.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture),
                    trip.TrainNumber.Trim(),
                    trip.FromStation.Trim(),
                    trip.ToStation.Trim(),
                    Math.Round(trip.MileageKm, 1).ToString("0.#", CultureInfo.InvariantCulture),
                    string.IsNullOrWhiteSpace(trip.SeatType) ? "-" : trip.SeatType.Trim(),
                    trip.DepartureTime is { } departure
                        ? departure.ToString("HH:mm", CultureInfo.InvariantCulture)
                        : "-")));

    // ---- 全站快照 ----

    private async Task<AnnualSiteSnapshot> GetAnnualSnapshotAsync(
        int year,
        CancellationToken cancellationToken)
    {
        var cacheKey = $"annual-report:snapshot:{year}";
        if (_cache.TryGetValue(cacheKey, out AnnualSiteSnapshot? cached) && cached is not null)
            return cached;

        await _annualReportLock.WaitAsync(cancellationToken);
        try
        {
            if (_cache.TryGetValue(cacheKey, out cached) && cached is not null)
                return cached;
            var snapshot = await BuildAnnualSnapshotAsync(year, cancellationToken);
            _cache.Set(cacheKey, snapshot, _annualSnapshotCacheLifetime);
            return snapshot;
        }
        finally
        {
            _annualReportLock.Release();
        }
    }

    private async Task<AnnualSiteSnapshot> BuildAnnualSnapshotAsync(
        int year,
        CancellationToken cancellationToken)
    {
        var stationCities = _stationCities.Value;
        await using var connection = OpenConnection();
        await connection.OpenAsync(cancellationToken);
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT trip.Id, trip.UserId, trip.TrainNumber, trip.TravelDate,
                   trip.DepartureTime, trip.ArrivalTime, trip.FromStation,
                   trip.ToStation, trip.MileageKm, trip.ViaRoutes, trip.SeatType,
                   trip.RollingStock, trip.Price
            FROM TripRecords trip
            WHERE trip.IsRailTrip = 1 AND trip.DeletedAt IS NULL
              AND substr(trim(COALESCE(NULLIF(trip.DepartureTime, ''), trip.TravelDate)), 1, 4) = $year;
            """;
        command.Parameters.AddWithValue("$year", year.ToString("0000", CultureInfo.InvariantCulture));

        var userTrips = new Dictionary<string, List<AnnualTripRow>>(StringComparer.Ordinal);
        await using (var reader = await command.ExecuteReaderAsync(cancellationToken))
        {
            while (await reader.ReadAsync(cancellationToken))
            {
                var userId = reader.GetString(1);
                var row = new AnnualTripRow(
                    reader.GetInt64(0),
                    reader.GetString(2),
                    ParseAnnualWallClock(reader.GetString(3)),
                    NullableAnnualDate(reader, 4),
                    NullableAnnualDate(reader, 5),
                    reader.GetString(6),
                    reader.GetString(7),
                    reader.GetDouble(8),
                    reader.IsDBNull(9)
                        ? []
                        : ParseRouteNames(reader.GetString(9)),
                    NullableString(reader, 10),
                    NullableString(reader, 11),
                    reader.GetDouble(12));
                if (!userTrips.TryGetValue(userId, out var list))
                {
                    list = [];
                    userTrips[userId] = list;
                }
                list.Add(row);
            }
        }

        var aggregates = new List<AnnualUserAggregate>(userTrips.Count);
        foreach (var (userId, trips) in userTrips)
            aggregates.Add(BuildAnnualUserAggregate(userId, trips, stationCities));

        var tripsSorted = SortedValues(aggregates.Select(item => (double)item.Trips.Count));
        var stationsSorted = SortedValues(aggregates.Select(item => (double)item.Stations.Count));
        var concentrationSorted = SortedValues(aggregates.Select(item => item.Metrics.Concentration));
        var modelConcentrationSorted =
            SortedValues(aggregates.Select(item => item.Metrics.ModelConcentration));
        var trainConcentrationSorted =
            SortedValues(aggregates.Select(item => item.Metrics.TrainConcentration));
        var repeatRatioSorted =
            SortedValues(aggregates.Select(item => item.Metrics.RepeatRatio));
        var weekendSorted =
            SortedValues(aggregates.Select(item => item.Metrics.WeekendShare));
        var avgKmSorted =
            SortedValues(aggregates.Select(item => item.Metrics.AvgKm));
        var longDistanceSorted =
            SortedValues(aggregates.Select(item => item.Metrics.LongDistanceShare));
        var monthsSorted =
            SortedValues(aggregates.Select(item => (double)item.Metrics.ActiveMonths));
        var thresholds = new AnnualThresholds(
            PercentileValue(tripsSorted, 25),
            PercentileValue(tripsSorted, 75),
            PercentileValue(stationsSorted, 50),
            PercentileValue(stationsSorted, 75),
            PercentileValue(stationsSorted, 80),
            PercentileValue(concentrationSorted, 50),
            PercentileValue(concentrationSorted, 75),
            PercentileValue(modelConcentrationSorted, 90),
            PercentileValue(trainConcentrationSorted, 90),
            PercentileValue(tripsSorted, 50),
            PercentileValue(repeatRatioSorted, 75),
            PercentileValue(weekendSorted, 75),
            PercentileValue(avgKmSorted, 75),
            PercentileValue(longDistanceSorted, 75),
            PercentileValue(monthsSorted, 75));

        var stationUsers = new Dictionary<string, int>(StringComparer.Ordinal);
        var routeUsers = new Dictionary<string, int>(StringComparer.Ordinal);
        var trainUsers = new Dictionary<string, int>(StringComparer.Ordinal);
        foreach (var aggregate in aggregates)
        {
            foreach (var key in aggregate.Stations.Keys) Increment(stationUsers, key);
            foreach (var key in aggregate.Routes.Keys) Increment(routeUsers, key);
            foreach (var key in aggregate.Trains.Keys) Increment(trainUsers, key);
        }

        var withPrototypes = aggregates
            .Select(aggregate => aggregate with
            {
                Prototype = DetermineAnnualPrototype(aggregate.Metrics, thresholds),
            })
            .Select(aggregate => aggregate with
            {
                RarityScore = ComputeAnnualRarityScore(
                    aggregate,
                    stationUsers,
                    routeUsers,
                    trainUsers),
            })
            .ToList();
        var users = withPrototypes.ToDictionary(item => item.UserId, StringComparer.Ordinal);
        var totalUsers = users.Count;
        var prototypeShares = totalUsers == 0
            ? new Dictionary<string, double>(StringComparer.Ordinal)
            : withPrototypes
                .GroupBy(item => item.Prototype, StringComparer.Ordinal)
                .ToDictionary(
                    group => group.Key,
                    group => (double)group.Count() / totalUsers,
                    StringComparer.Ordinal);

        return new AnnualSiteSnapshot(
            year,
            users,
            totalUsers,
            tripsSorted,
            SortedValues(aggregates.Select(item => item.Km)),
            stationsSorted,
            SortedValues(withPrototypes.Select(item => item.RarityScore)),
            prototypeShares,
            stationUsers,
            routeUsers,
            trainUsers);
    }

    private static AnnualUserAggregate BuildAnnualUserAggregate(
        string userId,
        IReadOnlyList<AnnualTripRow> rawTrips,
        IReadOnlyDictionary<string, string> stationCities)
    {
        var trips = rawTrips
            .OrderBy(trip => trip.LocalDay)
            .ThenBy(trip => trip.DepartureTime ?? DateTime.MaxValue)
            .ThenBy(trip => trip.Id)
            .ToList();
        var stations = new Dictionary<string, string>(StringComparer.Ordinal);
        var routes = new Dictionary<string, string>(StringComparer.Ordinal);
        var cities = new Dictionary<string, string>(StringComparer.Ordinal);
        var trains = new Dictionary<string, string>(StringComparer.Ordinal);
        var pairCounts = new Dictionary<string, int>(StringComparer.Ordinal);
        var pairDisplays = new Dictionary<string, (string From, string To)>(StringComparer.Ordinal);
        var hourCounts = new Dictionary<int, int>();
        var seatCounts = new Dictionary<string, int>(StringComparer.Ordinal);
        var trainCounts = new Dictionary<string, int>(StringComparer.Ordinal);
        var modelCounts = new Dictionary<string, int>(StringComparer.Ordinal);
        var nightTrips = 0;
        var knownHourTrips = 0;
        var mileageKm = 0.0;
        var mileageTripCount = 0;
        var longMileageKm = 0.0;
        var weekendTrips = 0;
        var activeMonths = new HashSet<int>();
        var activeDays = new HashSet<DateTime>();

        foreach (var trip in trips)
        {
            if (trip.MileageKm > 0)
            {
                mileageKm += trip.MileageKm;
                mileageTripCount++;
                if (trip.MileageKm >= 500) longMileageKm += trip.MileageKm;
            }
            if (trip.LocalDay.DayOfWeek is DayOfWeek.Saturday or DayOfWeek.Sunday)
                weekendTrips++;
            activeMonths.Add(trip.LocalDay.Year * 100 + trip.LocalDay.Month);
            activeDays.Add(trip.LocalDay.Date);
            var from = RegisterAnnualStation(trip.FromStation, stations);
            var to = RegisterAnnualStation(trip.ToStation, stations);
            foreach (var route in trip.RouteNames)
            {
                var routeName = route.Trim();
                if (routeName.Length == 0) continue;
                routes.TryAdd(routeName.ToLowerInvariant(), routeName);
            }
            foreach (var station in new[] { trip.FromStation.Trim(), trip.ToStation.Trim() })
            {
                if (station.Length == 0) continue;
                if (TryLookupAnnualCity(stationCities, station, out var city))
                    cities.TryAdd(city.ToLowerInvariant(), city);
            }
            var train = trip.TrainNumber.Trim();
            if (train.Length > 0)
            {
                var trainKey = train.ToUpperInvariant();
                trains.TryAdd(trainKey, train);
                Increment(trainCounts, trainKey);
            }
            if (from.Length > 0 && to.Length > 0)
            {
                var pairKey = string.CompareOrdinal(from, to) <= 0
                    ? $"{from}\u001f{to}"
                    : $"{to}\u001f{from}";
                pairCounts[pairKey] = pairCounts.GetValueOrDefault(pairKey) + 1;
                pairDisplays.TryAdd(
                    pairKey,
                    (trip.FromStation.Trim(), trip.ToStation.Trim()));
            }
            if (trip.DepartureTime is { } departure)
            {
                knownHourTrips++;
                hourCounts[departure.Hour] = hourCounts.GetValueOrDefault(departure.Hour) + 1;
                if (departure.Hour >= 22 || departure.Hour < 5) nightTrips++;
            }
            var seat = trip.SeatType?.Trim();
            if (!string.IsNullOrEmpty(seat))
                seatCounts[seat] = seatCounts.GetValueOrDefault(seat) + 1;
            foreach (var model in TrainModelParser.ParseTrainString(trip.RollingStock)
                         .Select(item => item.StatisticsCode)
                         .Where(code => code.Length > 0)
                         .Distinct(StringComparer.OrdinalIgnoreCase))
            {
                var code = model.ToUpperInvariant();
                modelCounts[code] = modelCounts.GetValueOrDefault(code) + 1;
            }
        }

        var repeatKey = string.Empty;
        var repeatCount = 0;
        foreach (var (key, count) in pairCounts)
        {
            if (count > repeatCount)
            {
                repeatKey = key;
                repeatCount = count;
            }
        }
        string? repeatFrom = null;
        string? repeatTo = null;
        if (repeatKey.Length > 0 && pairDisplays.TryGetValue(repeatKey, out var pair))
        {
            repeatFrom = pair.From;
            repeatTo = pair.To;
        }
        var tripCount = trips.Count;
        var repeatRatio = tripCount > 0 ? (double)repeatCount / tripCount : 0;
        var modeHourShare = knownHourTrips > 0
            ? (double)hourCounts.Values.DefaultIfEmpty(0).Max() / knownHourTrips
            : 0;
        var seatConcentration = ComputeSeatConcentration(seatCounts);
        var nightShare = knownHourTrips > 0 ? (double)nightTrips / knownHourTrips : 0;
        var trainConcentration = tripCount > 0
            ? (double)trainCounts.Values.DefaultIfEmpty(0).Max() / tripCount
            : 0;
        var modelConcentration = tripCount > 0
            ? (double)modelCounts.Values.DefaultIfEmpty(0).Max() / tripCount
            : 0;
        var concentration = Math.Max(
            repeatRatio,
            Math.Max(modeHourShare, seatConcentration));
        var weekendShare = tripCount > 0 ? (double)weekendTrips / tripCount : 0;
        var avgKm = mileageTripCount > 0 ? mileageKm / mileageTripCount : 0;
        var longDistanceShare = mileageKm > 0 ? longMileageKm / mileageKm : 0;
        var metrics = new AnnualUserMetrics(
            tripCount,
            stations.Count,
            cities.Count,
            repeatRatio,
            modeHourShare,
            seatConcentration,
            nightShare,
            trainConcentration,
            modelConcentration,
            concentration,
            weekendShare,
            avgKm,
            longDistanceShare,
            activeMonths.Count,
            activeDays.Count);
        return new AnnualUserAggregate(
            userId,
            trips,
            mileageKm,
            stations,
            routes,
            cities,
            trains,
            metrics,
            repeatFrom,
            repeatTo,
            repeatCount);
    }

    private static string RegisterAnnualStation(
        string station,
        IDictionary<string, string> stations)
    {
        var display = station.Trim();
        if (display.Length == 0) return string.Empty;
        var key = NormalizeStation(display);
        if (key.Length == 0) return string.Empty;
        stations.TryAdd(key, display);
        return key;
    }

    private static double ComputeSeatConcentration(IReadOnlyDictionary<string, int> seatCounts)
    {
        var distinct = seatCounts.Count;
        if (distinct == 0) return 0;
        if (distinct == 1) return 1;
        var total = seatCounts.Values.Sum();
        if (total <= 0) return 0;
        var entropy = 0.0;
        foreach (var count in seatCounts.Values)
        {
            var probability = (double)count / total;
            if (probability > 0) entropy -= probability * Math.Log(probability);
        }
        var normalized = entropy / Math.Log(distinct);
        return Math.Clamp(1 - normalized, 0, 1);
    }

    private static string DetermineAnnualPrototype(
        AnnualUserMetrics metrics,
        AnnualThresholds thresholds)
    {
        if (metrics.NightShare >= AnnualNightHourShare)
            return "nightowl";
        var concentratedTraffic =
            metrics.ModelConcentration >= thresholds.ModelConcentrationP90 ||
            metrics.TrainConcentration >= thresholds.TrainConcentrationP90;
        if (metrics.TripsCount >= 3 &&
            concentratedTraffic &&
            metrics.Concentration >= thresholds.ConcentrationP50)
            return "chaser";
        if (metrics.TripsCount >= thresholds.TripsP50 &&
            metrics.StationsCount <= thresholds.StationsP50 &&
            metrics.Concentration >= thresholds.ConcentrationP50)
            return "commuter";
        if (metrics.TripsCount >= thresholds.TripsP25 &&
            metrics.TripsCount < thresholds.TripsP75 &&
            metrics.StationsCount >= thresholds.StationsP80)
            return "collector";
        if (metrics.TripsCount >= thresholds.TripsP75 &&
            metrics.StationsCount >= thresholds.StationsP75)
            return "hunter";
        if (metrics.TripsCount <= thresholds.TripsP25)
            return "first";
        if (metrics.WeekendShare >= thresholds.WeekendP75 &&
            metrics.WeekendShare >= 0.5)
            return "weekender";
        if (metrics.LongDistanceShare >= thresholds.LongDistanceP75 ||
            metrics.AvgKm >= thresholds.AvgKmP75)
            return "longhauler";
        if (metrics.RepeatRatio >= thresholds.RepeatRatioP75)
            return "shuttle";
        if (metrics.ActiveMonths >= thresholds.MonthsP75)
            return "steady";
        return "wanderer";
    }

    private AnnualTravelFacts? BuildAnnualTravelFacts(AnnualUserAggregate aggregate)
    {
        var trips = aggregate.Trips;
        if (trips.Count == 0) return null;
        var stationCities = _stationCities.Value;
        var cityCounts = new Dictionary<string, int>(StringComparer.Ordinal);
        var cityDisplays = new Dictionary<string, string>(StringComparer.Ordinal);
        var pairCounts = new Dictionary<string, int>(StringComparer.Ordinal);
        var pairDisplays = new Dictionary<string, (string From, string To)>(StringComparer.Ordinal);
        var quarterTrips = new int[4];
        var daypartTrips = new int[4];
        var weekdayTrips = 0;
        var weekendTrips = 0;
        var timedTrips = 0;
        foreach (var trip in trips)
        {
            quarterTrips[(trip.LocalDay.Month - 1) / 3]++;
            if (trip.LocalDay.DayOfWeek is DayOfWeek.Saturday or DayOfWeek.Sunday) weekendTrips++;
            else weekdayTrips++;
            if (trip.DepartureTime is { } departure)
            {
                timedTrips++;
                var hour = departure.Hour;
                var daypart = hour < 6 || hour >= 22 ? 3 : hour < 12 ? 0 : hour < 18 ? 1 : 2;
                daypartTrips[daypart]++;
            }
            var tripCities = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var raw in new[] { trip.FromStation, trip.ToStation })
            {
                var station = raw.Trim();
                if (station.Length == 0) continue;
                if (!TryLookupAnnualCity(stationCities, station, out var city)) continue;
                var key = city.ToLowerInvariant();
                if (!tripCities.Add(key)) continue;
                cityCounts[key] = cityCounts.GetValueOrDefault(key) + 1;
                cityDisplays.TryAdd(key, city);
            }
            var from = NormalizeStation(trip.FromStation);
            var to = NormalizeStation(trip.ToStation);
            if (from.Length == 0 || to.Length == 0) continue;
            var pairKey = string.CompareOrdinal(from, to) <= 0
                ? $"{from}\u001f{to}"
                : $"{to}\u001f{from}";
            pairCounts[pairKey] = pairCounts.GetValueOrDefault(pairKey) + 1;
            pairDisplays.TryAdd(pairKey, (trip.FromStation.Trim(), trip.ToStation.Trim()));
        }
        var topCities = cityCounts
            .OrderByDescending(item => item.Value)
            .ThenBy(item => cityDisplays[item.Key], StringComparer.Ordinal)
            .Take(5)
            .Select(item => new AnnualCountedName(cityDisplays[item.Key], item.Value))
            .ToList();
        var topCorridors = pairCounts
            .Where(item => item.Value >= 2)
            .OrderByDescending(item => item.Value)
            .ThenBy(item => pairDisplays[item.Key].From, StringComparer.Ordinal)
            .ThenBy(item => pairDisplays[item.Key].To, StringComparer.Ordinal)
            .Take(3)
            .Select(item => new AnnualRepeatPair(
                pairDisplays[item.Key].From,
                pairDisplays[item.Key].To,
                item.Value))
            .ToList();
        var activeDates = trips.Select(trip => trip.LocalDay.Date).Distinct().OrderBy(date => date).ToList();
        var longestStreak = 0;
        var bestStart = DateTime.MinValue;
        var bestEnd = DateTime.MinValue;
        for (var index = 0; index < activeDates.Count;)
        {
            var start = index;
            while (index + 1 < activeDates.Count && (activeDates[index + 1] - activeDates[index]).Days == 1)
                index++;
            var length = index - start + 1;
            if (length > longestStreak)
            {
                longestStreak = length;
                bestStart = activeDates[start];
                bestEnd = activeDates[index];
            }
            index++;
        }
        return new AnnualTravelFacts(
            Round(aggregate.Metrics.AvgKm, 1),
            Round(aggregate.Metrics.LongDistanceShare, 3),
            Round(aggregate.Metrics.WeekendShare, 3),
            aggregate.Metrics.ActiveMonths,
            aggregate.Metrics.ActiveDays,
            Round(aggregate.Metrics.NightShare, 3),
            aggregate.Routes.Count,
            topCities,
            topCorridors,
            quarterTrips,
            weekdayTrips,
            weekendTrips,
            daypartTrips,
            timedTrips,
            longestStreak,
            longestStreak > 0 ? FormatAnnualDate(bestStart) : null,
            longestStreak > 0 ? FormatAnnualDate(bestEnd) : null);
    }

    private static double ComputeAnnualRarityScore(
        AnnualUserAggregate aggregate,
        IReadOnlyDictionary<string, int> stationUsers,
        IReadOnlyDictionary<string, int> routeUsers,
        IReadOnlyDictionary<string, int> trainUsers)
    {
        var score = 0.0;
        foreach (var key in aggregate.Stations.Keys)
            score += 1.0 / Math.Max(1, stationUsers.GetValueOrDefault(key));
        foreach (var key in aggregate.Routes.Keys)
            score += 1.0 / Math.Max(1, routeUsers.GetValueOrDefault(key));
        foreach (var key in aggregate.Trains.Keys)
            score += 1.0 / Math.Max(1, trainUsers.GetValueOrDefault(key));
        return score;
    }

    // ---- 单人事实 ----

    private async Task<List<AnnualTripRow>> LoadAnnualUserTripsAsync(
        SqliteConnection connection,
        string userId,
        CancellationToken cancellationToken)
    {
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT Id, TrainNumber, TravelDate, DepartureTime, ArrivalTime,
                   FromStation, ToStation, MileageKm, ViaRoutes, SeatType,
                   RollingStock, Price
            FROM TripRecords
            WHERE UserId = $userId AND IsRailTrip = 1 AND DeletedAt IS NULL;
            """;
        command.Parameters.AddWithValue("$userId", userId);
        var trips = new List<AnnualTripRow>();
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        while (await reader.ReadAsync(cancellationToken))
        {
            trips.Add(new AnnualTripRow(
                reader.GetInt64(0),
                reader.GetString(1),
                ParseAnnualWallClock(reader.GetString(2)),
                NullableAnnualDate(reader, 3),
                NullableAnnualDate(reader, 4),
                reader.GetString(5),
                reader.GetString(6),
                reader.GetDouble(7),
                reader.IsDBNull(8) ? [] : ParseRouteNames(reader.GetString(8)),
                NullableString(reader, 9),
                NullableString(reader, 10),
                reader.GetDouble(11)));
        }
        return trips;
    }

    private sealed record AnnualLifetimeProfile(
        double LifetimeKm,
        int YearsRecorded,
        int PreviousTrips,
        double PreviousKm,
        int PreviousNewStations,
        int NewStations,
        int? NewCities,
        int NewRoutes,
        IReadOnlyList<AnnualPlaceSample> NewStationSamples);

    private AnnualLifetimeProfile BuildAnnualLifetimeProfile(
        IReadOnlyList<AnnualTripRow> lifetimeTrips,
        IReadOnlyList<AnnualTripRow> yearTrips,
        int year,
        bool cityAvailable)
    {
        var stationCities = _stationCities.Value;
        var stationFirst = new Dictionary<string, (string Display, int Year, long TripId, DateTime Day)>(
            StringComparer.Ordinal);
        var routeFirstYear = new Dictionary<string, int>(StringComparer.Ordinal);
        var cityFirstYear = new Dictionary<string, int>(StringComparer.Ordinal);
        var lifetimeKm = 0.0;
        var years = new HashSet<int>();

        var ordered = lifetimeTrips
            .OrderBy(trip => trip.LocalDay)
            .ThenBy(trip => trip.DepartureTime ?? DateTime.MinValue)
            .ThenBy(trip => trip.Id)
            .ToList();
        foreach (var trip in ordered)
        {
            var tripYear = trip.LocalDay.Year;
            years.Add(tripYear);
            if (trip.MileageKm > 0) lifetimeKm += trip.MileageKm;
            foreach (var rawStation in new[] { trip.FromStation, trip.ToStation })
            {
                var display = rawStation.Trim();
                if (display.Length == 0) continue;
                var key = NormalizeStation(display);
                if (key.Length == 0) continue;
                if (!stationFirst.ContainsKey(key))
                    stationFirst[key] = (display, tripYear, trip.Id, trip.LocalDay);
                if (cityAvailable &&
                    TryLookupAnnualCity(stationCities, display, out var city))
                {
                    var cityKey = city.ToLowerInvariant();
                    if (!cityFirstYear.ContainsKey(cityKey))
                        cityFirstYear[cityKey] = tripYear;
                }
            }
            foreach (var route in trip.RouteNames)
            {
                var routeName = route.Trim();
                if (routeName.Length == 0) continue;
                var key = routeName.ToLowerInvariant();
                if (!routeFirstYear.ContainsKey(key))
                    routeFirstYear[key] = tripYear;
            }
        }

        var newStationKeys = new HashSet<string>(StringComparer.Ordinal);
        var newRouteKeys = new HashSet<string>(StringComparer.Ordinal);
        var newCityKeys = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in yearTrips)
        {
            foreach (var rawStation in new[] { trip.FromStation, trip.ToStation })
            {
                var key = NormalizeStation(rawStation.Trim());
                if (key.Length == 0) continue;
                if (stationFirst.TryGetValue(key, out var meta) && meta.Year == year)
                    newStationKeys.Add(key);
                if (cityAvailable &&
                    TryLookupAnnualCity(stationCities, rawStation.Trim(), out var city))
                {
                    var cityKey = city.ToLowerInvariant();
                    if (cityFirstYear.GetValueOrDefault(cityKey) == year)
                        newCityKeys.Add(cityKey);
                }
            }
            foreach (var route in trip.RouteNames)
            {
                var routeName = route.Trim();
                if (routeName.Length == 0) continue;
                var key = routeName.ToLowerInvariant();
                if (routeFirstYear.GetValueOrDefault(key) == year)
                    newRouteKeys.Add(key);
            }
        }

        var previousYear = year - 1;
        var previousTrips = 0;
        var previousKm = 0.0;
        var previousStationKeys = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trip in ordered)
        {
            if (trip.LocalDay.Year != previousYear) continue;
            previousTrips++;
            if (trip.MileageKm > 0) previousKm += trip.MileageKm;
            foreach (var rawStation in new[] { trip.FromStation, trip.ToStation })
            {
                var key = NormalizeStation(rawStation.Trim());
                if (key.Length > 0 &&
                    stationFirst.TryGetValue(key, out var meta) &&
                    meta.Year == previousYear)
                {
                    previousStationKeys.Add(key);
                }
            }
        }

        var samples = newStationKeys
            .Where(stationFirst.ContainsKey)
            .Select(key => stationFirst[key])
            .OrderBy(item => item.Day)
            .ThenBy(item => item.TripId)
            .Take(AnnualNewStationSampleLimit)
            .Select(item => new AnnualPlaceSample(item.Display, item.TripId))
            .ToList();

        return new AnnualLifetimeProfile(
            lifetimeKm,
            years.Count,
            previousTrips,
            previousKm,
            previousStationKeys.Count,
            newStationKeys.Count,
            cityAvailable ? newCityKeys.Count : null,
            newRouteKeys.Count,
            samples);
    }

    private static AnnualPlacesFacts BuildAnnualPlacesFacts(AnnualLifetimeProfile profile) =>
        new(
            profile.NewStations,
            profile.NewCities,
            profile.NewRoutes,
            profile.NewStationSamples);

    private static AnnualHealthFacts BuildAnnualHealthFacts(IReadOnlyList<AnnualTripRow> trips)
    {
        var missingMileage = trips.Count(trip => trip.MileageKm <= 0);
        var missingArrival = trips.Count(trip => trip.ArrivalTime is null);
        var unitPrices = trips
            .Where(trip => trip.Price > 0 && trip.MileageKm > 0)
            .Select(trip => trip.Price / trip.MileageKm)
            .OrderBy(value => value)
            .ToList();
        var abnormalPrice = 0;
        if (unitPrices.Count > 0)
        {
            var median = unitPrices.Count % 2 == 1
                ? unitPrices[unitPrices.Count / 2]
                : (unitPrices[unitPrices.Count / 2 - 1] + unitPrices[unitPrices.Count / 2]) / 2;
            abnormalPrice = unitPrices.Count(value => value > median * 3);
        }
        return new AnnualHealthFacts(missingMileage, missingArrival, abnormalPrice);
    }

    private static AnnualShapeFacts BuildAnnualShapeFacts(
        IReadOnlyList<AnnualTripRow> trips,
        AnnualUserAggregate aggregate)
    {
        var byMonth = new int[12];
        foreach (var trip in trips)
        {
            var month = trip.LocalDay.Month;
            if (month is >= 1 and <= 12) byMonth[month - 1]++;
        }
        var busiest = 1;
        var quietest = 1;
        for (var month = 2; month <= 12; month++)
        {
            if (byMonth[month - 1] > byMonth[busiest - 1]) busiest = month;
            if (byMonth[month - 1] < byMonth[quietest - 1]) quietest = month;
        }
        var days = trips.Select(trip => trip.LocalDay).Distinct().OrderBy(day => day).ToList();
        int? longestGap = null;
        string? gapFrom = null;
        string? gapTo = null;
        for (var index = 1; index < days.Count; index++)
        {
            var gap = (days[index] - days[index - 1]).Days;
            if (longestGap is null || gap > longestGap)
            {
                longestGap = gap;
                gapFrom = FormatAnnualDate(days[index - 1]);
                gapTo = FormatAnnualDate(days[index]);
            }
        }
        var ordered = trips
            .OrderBy(trip => trip.LocalDay)
            .ThenBy(trip => trip.DepartureTime ?? DateTime.MaxValue)
            .ThenBy(trip => trip.Id)
            .ToList();
        var first = ordered[0];
        var last = ordered[^1];
        var repeatPair = aggregate.RepeatFrom is not null && aggregate.RepeatTo is not null
            ? new AnnualRepeatPair(
                aggregate.RepeatFrom,
                aggregate.RepeatTo,
                aggregate.RepeatPairCount)
            : null;
        return new AnnualShapeFacts(
            byMonth,
            busiest,
            quietest,
            longestGap,
            gapFrom,
            gapTo,
            byMonth.Take(6).Sum(),
            byMonth.Skip(6).Sum(),
            new AnnualTripRef(first.Id, FormatAnnualDate(first.LocalDay), first.TrainNumber.Trim()),
            new AnnualTripRef(last.Id, FormatAnnualDate(last.LocalDay), last.TrainNumber.Trim()),
            repeatPair,
            Round(aggregate.Metrics.RepeatRatio, 3));
    }

    private static AnnualRecordsFacts? BuildAnnualRecordsFacts(IReadOnlyList<AnnualTripRow> trips)
    {
        var longestTrip = trips
            .Where(trip => trip.MileageKm > 0)
            .OrderByDescending(trip => trip.MileageKm)
            .ThenBy(trip => trip.LocalDay)
            .ThenBy(trip => trip.Id)
            .FirstOrDefault();
        var longest = longestTrip is null
            ? null
            : new AnnualLongestRecord(
                longestTrip.Id,
                Round(longestTrip.MileageKm, 1),
                longestTrip.FromStation.Trim(),
                longestTrip.ToStation.Trim(),
                FormatAnnualDate(longestTrip.LocalDay));
        var timedTrips = trips
            .Where(trip => trip.DepartureTime is not null)
            .ToList();
        var earliestTrip = timedTrips
            .OrderBy(trip => trip.DepartureTime!.Value.TimeOfDay)
            .ThenBy(trip => trip.LocalDay)
            .ThenBy(trip => trip.Id)
            .FirstOrDefault();
        var earliest = earliestTrip is null
            ? null
            : new AnnualClockRecord(
                earliestTrip.Id,
                earliestTrip.DepartureTime!.Value.ToString("HH:mm", CultureInfo.InvariantCulture),
                earliestTrip.FromStation.Trim(),
                FormatAnnualDate(earliestTrip.LocalDay));
        var latestTrip = timedTrips
            .OrderByDescending(trip => trip.DepartureTime!.Value.TimeOfDay)
            .ThenByDescending(trip => trip.LocalDay)
            .ThenByDescending(trip => trip.Id)
            .FirstOrDefault();
        var latest = latestTrip is null
            ? null
            : new AnnualClockRecord(
                latestTrip.Id,
                latestTrip.DepartureTime!.Value.ToString("HH:mm", CultureInfo.InvariantCulture),
                latestTrip.FromStation.Trim(),
                FormatAnnualDate(latestTrip.LocalDay));
        var priciestTrip = trips
            .Where(trip => trip.Price > 0)
            .OrderByDescending(trip => trip.Price)
            .ThenBy(trip => trip.LocalDay)
            .ThenBy(trip => trip.Id)
            .FirstOrDefault();
        var priciest = priciestTrip is null
            ? null
            : new AnnualPriciestRecord(
                priciestTrip.Id,
                Round(priciestTrip.Price, 2),
                priciestTrip.FromStation.Trim(),
                priciestTrip.ToStation.Trim());
        if (longest is null && earliest is null && latest is null && priciest is null)
            return null;
        return new AnnualRecordsFacts(longest, earliest, latest, priciest);
    }

    private static AnnualSocietyFacts BuildAnnualSocietyFacts(
        AnnualSiteSnapshot snapshot,
        AnnualUserAggregate aggregate)
    {
        var stations = aggregate.Stations
            .Select(entry => new AnnualRareEntity(
                entry.Value,
                snapshot.StationUsers.GetValueOrDefault(entry.Key)))
            .ToList();
        var rareStations = SelectAnnualRareEntities(stations, item => item.SiteUsers);
        var routes = aggregate.Routes
            .Select(entry => new AnnualRareEntity(
                entry.Value,
                snapshot.RouteUsers.GetValueOrDefault(entry.Key)))
            .ToList();
        var rareRoutes = SelectAnnualRareEntities(routes, item => item.SiteUsers);
        var trains = aggregate.Trains
            .Select(entry => new AnnualRareTrain(
                entry.Value,
                snapshot.TrainUsers.GetValueOrDefault(entry.Key)))
            .ToList();
        var rareTrains = SelectAnnualRareTrains(trains);
        return new AnnualSocietyFacts(
            Round(PercentileRank(snapshot.RaritySorted, aggregate.RarityScore), 1),
            rareStations,
            rareRoutes,
            rareTrains);
    }

    private static IReadOnlyList<AnnualRareEntity> SelectAnnualRareEntities(
        IReadOnlyList<AnnualRareEntity> entries,
        Func<AnnualRareEntity, int> users)
    {
        var rare = entries
            .Where(item => item.SiteUsers > 0 && item.SiteUsers <= AnnualRareEntityLimit)
            .OrderBy(users)
            .ThenBy(item => item.Name, StringComparer.Ordinal)
            .Take(AnnualRareListLimit)
            .ToList();
        if (rare.Count > 0) return rare;
        return entries
            .OrderBy(users)
            .ThenBy(item => item.Name, StringComparer.Ordinal)
            .Take(3)
            .ToList();
    }

    private static IReadOnlyList<AnnualRareTrain> SelectAnnualRareTrains(
        IReadOnlyList<AnnualRareTrain> entries)
    {
        var rare = entries
            .Where(item => item.SiteUsers > 0 && item.SiteUsers <= AnnualRareEntityLimit)
            .OrderBy(item => item.SiteUsers)
            .ThenBy(item => item.TrainNumber, StringComparer.Ordinal)
            .Take(AnnualRareListLimit)
            .ToList();
        if (rare.Count > 0) return rare;
        return entries
            .OrderBy(item => item.SiteUsers)
            .ThenBy(item => item.TrainNumber, StringComparer.Ordinal)
            .Take(3)
            .ToList();
    }

    private static AnnualDayFacts? BuildAnnualDayFacts(IReadOnlyList<AnnualTripRow> trips)
    {
        var days = trips
            .GroupBy(trip => trip.LocalDay)
            .Select(group =>
            {
                var ordered = group
                    .OrderBy(trip => trip.DepartureTime ?? DateTime.MaxValue)
                    .ThenBy(trip => trip.Id)
                    .ToList();
                return new
                {
                    Date = group.Key,
                    Trips = ordered,
                    TotalKm = group.Where(trip => trip.MileageKm > 0).Sum(trip => trip.MileageKm),
                    EarliestClock = ordered
                        .Where(trip => trip.DepartureTime is not null)
                        .Select(trip => trip.DepartureTime!.Value.TimeOfDay)
                        .DefaultIfEmpty(TimeSpan.MaxValue)
                        .Min(),
                };
            })
            .ToList();
        if (days.Count == 0) return null;

        var candidates = new List<AnnualDayCandidate>();
        void AddCandidate(DateTime day, string reason)
        {
            var date = FormatAnnualDate(day);
            if (candidates.Any(item => item.Date == date)) return;
            var source = days.First(item => item.Date == day);
            var timeline = source.Trips
                .Select(trip => new AnnualTimelineTrip(
                    trip.Id,
                    trip.TrainNumber.Trim(),
                    trip.FromStation.Trim(),
                    trip.ToStation.Trim(),
                    trip.DepartureTime?.ToString("HH:mm", CultureInfo.InvariantCulture),
                    trip.ArrivalTime?.ToString("HH:mm", CultureInfo.InvariantCulture),
                    Round(trip.MileageKm, 1)))
                .ToList();
            candidates.Add(new AnnualDayCandidate(date, reason, timeline));
        }

        var busyDay = days
            .OrderByDescending(item => item.Trips.Count)
            .ThenByDescending(item => item.TotalKm)
            .ThenBy(item => item.Date)
            .First();
        AddCandidate(busyDay.Date, "most_trips");
        var distanceDay = days
            .OrderByDescending(item => item.TotalKm)
            .ThenByDescending(item => item.Trips.Count)
            .ThenBy(item => item.Date)
            .First();
        AddCandidate(distanceDay.Date, "most_distance");
        var earlyDay = days
            .Where(item => item.EarliestClock != TimeSpan.MaxValue)
            .OrderBy(item => item.EarliestClock)
            .ThenBy(item => item.Date)
            .FirstOrDefault();
        if (earlyDay is not null) AddCandidate(earlyDay.Date, "earliest_start");

        return new AnnualDayFacts(candidates.Take(3).ToList());
    }

    private static async Task<AnnualAchievementsFacts?> BuildAnnualAchievementsFactsAsync(
        SqliteConnection connection,
        string userId,
        int year,
        CancellationToken cancellationToken)
    {
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT achievement.AchievementId, achievement.Experience
            FROM UserAchievements achievement
            JOIN TripRecords trip ON trip.Id = achievement.TriggerTripId
            WHERE achievement.UserId = $userId
              AND substr(trim(COALESCE(NULLIF(trip.DepartureTime, ''), trip.TravelDate)), 1, 4) = $year;
            """;
        command.Parameters.AddWithValue("$userId", userId);
        command.Parameters.AddWithValue("$year", year.ToString("0000", CultureInfo.InvariantCulture));
        var unlocked = new List<(AchievementEngine.AchievementMetadata Meta, int Experience)>();
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        while (await reader.ReadAsync(cancellationToken))
        {
            var id = reader.GetString(0);
            var experience = reader.IsDBNull(1) ? 0 : reader.GetInt32(1);
            if (AchievementEngine.TryGetAchievementMetadata(id, out var metadata))
                unlocked.Add((metadata, experience));
        }
        if (unlocked.Count == 0) return null;
        var samples = unlocked
            .OrderByDescending(item => item.Experience)
            .ThenBy(item => item.Meta.Title, StringComparer.Ordinal)
            .Take(AnnualAchievementSampleLimit)
            .Select(item => new AnnualAchievementSample(
                item.Meta.Id,
                item.Meta.Icon,
                item.Meta.Title))
            .ToList();
        return new AnnualAchievementsFacts(
            unlocked.Count,
            unlocked.Sum(item => item.Experience),
            samples);
    }

    // ---- 追问限流、埋点与台词本存储 ----

    public async Task<int?> ConsumeAnnualReportAskAsync(
        string userId,
        int year,
        CancellationToken cancellationToken = default)
    {
        var day = DateTime.Today.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
        await _writeLock.WaitAsync(cancellationToken);
        try
        {
            await using var connection = OpenConnection();
            await connection.OpenAsync(cancellationToken);
            await using var transaction = await BeginTransactionWithRetryAsync(connection);
            var count = 0;
            await using (var query = connection.CreateCommand())
            {
                query.Transaction = transaction;
                query.CommandText = """
                    SELECT Count FROM AnnualReportAskUsage
                    WHERE UserId = $userId AND Year = $year AND Day = $day;
                    """;
                query.Parameters.AddWithValue("$userId", userId);
                query.Parameters.AddWithValue("$year", year);
                query.Parameters.AddWithValue("$day", day);
                var value = await query.ExecuteScalarAsync(cancellationToken);
                if (value is not null and not DBNull) count = Convert.ToInt32(value);
            }
            if (count >= 3)
            {
                await transaction.CommitAsync(cancellationToken);
                return null;
            }
            await using (var upsert = connection.CreateCommand())
            {
                upsert.Transaction = transaction;
                upsert.CommandText = """
                    INSERT INTO AnnualReportAskUsage (UserId, Year, Day, Count)
                    VALUES ($userId, $year, $day, $count)
                    ON CONFLICT(UserId, Year, Day) DO UPDATE SET Count = excluded.Count;
                    """;
                upsert.Parameters.AddWithValue("$userId", userId);
                upsert.Parameters.AddWithValue("$year", year);
                upsert.Parameters.AddWithValue("$day", day);
                upsert.Parameters.AddWithValue("$count", count + 1);
                await upsert.ExecuteNonQueryAsync(cancellationToken);
            }
            await transaction.CommitAsync(cancellationToken);
            return 3 - (count + 1);
        }
        finally
        {
            _writeLock.Release();
        }
    }

    public async Task RefundAnnualReportAskAsync(string userId, int year)
    {
        var day = DateTime.Today.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
        await _writeLock.WaitAsync();
        try
        {
            await using var connection = OpenConnection();
            await connection.OpenAsync();
            await using var command = connection.CreateCommand();
            command.CommandText = """
                UPDATE AnnualReportAskUsage SET Count = Count - 1
                WHERE UserId = $userId AND Year = $year AND Day = $day AND Count > 0;
                """;
            command.Parameters.AddWithValue("$userId", userId);
            command.Parameters.AddWithValue("$year", year);
            command.Parameters.AddWithValue("$day", day);
            await command.ExecuteNonQueryAsync();
        }
        finally
        {
            _writeLock.Release();
        }
    }

    public async Task RecordAnnualReportEventAsync(
        string? userId,
        int year,
        string eventType,
        int? valueMs,
        CancellationToken cancellationToken = default)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync(cancellationToken);
        await using var command = connection.CreateCommand();
        command.CommandText = """
            INSERT INTO AnnualReportEvents (UserId, Year, Event, ValueMs, CreatedAt)
            VALUES ($userId, $year, $event, $valueMs, $createdAt);
            """;
        command.Parameters.AddWithValue("$userId", (object?)userId ?? DBNull.Value);
        command.Parameters.AddWithValue("$year", year);
        command.Parameters.AddWithValue("$event", eventType);
        command.Parameters.AddWithValue("$valueMs", (object?)valueMs ?? DBNull.Value);
        command.Parameters.AddWithValue("$createdAt", ToDbUtc(DateTime.UtcNow));
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    public async Task<StoredAnnualNarrative?> GetAnnualNarrativeAsync(
        string userId,
        int year,
        CancellationToken cancellationToken = default)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync(cancellationToken);
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT FactsHash, PayloadJson, Model, UpdatedAt
            FROM AnnualReportNarratives
            WHERE UserId = $userId AND Year = $year;
            """;
        command.Parameters.AddWithValue("$userId", userId);
        command.Parameters.AddWithValue("$year", year);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken)) return null;
        return new StoredAnnualNarrative(
            reader.GetString(0),
            reader.GetString(1),
            reader.GetString(2),
            FromDb(reader.GetString(3)));
    }

    public async Task SaveAnnualNarrativeAsync(
        string userId,
        int year,
        string factsHash,
        string payloadJson,
        string model,
        CancellationToken cancellationToken = default)
    {
        var now = ToDbUtc(DateTime.UtcNow);
        await _writeLock.WaitAsync(cancellationToken);
        try
        {
            await using var connection = OpenConnection();
            await connection.OpenAsync(cancellationToken);
            await using var command = connection.CreateCommand();
            command.CommandText = """
                INSERT INTO AnnualReportNarratives
                    (UserId, Year, FactsHash, PayloadJson, Model, CreatedAt, UpdatedAt)
                VALUES ($userId, $year, $factsHash, $payloadJson, $model, $now, $now)
                ON CONFLICT(UserId, Year) DO UPDATE SET
                    FactsHash = excluded.FactsHash,
                    PayloadJson = excluded.PayloadJson,
                    Model = excluded.Model,
                    UpdatedAt = excluded.UpdatedAt;
                """;
            command.Parameters.AddWithValue("$userId", userId);
            command.Parameters.AddWithValue("$year", year);
            command.Parameters.AddWithValue("$factsHash", factsHash);
            command.Parameters.AddWithValue("$payloadJson", payloadJson);
            command.Parameters.AddWithValue("$model", model);
            command.Parameters.AddWithValue("$now", now);
            await command.ExecuteNonQueryAsync(cancellationToken);
        }
        finally
        {
            _writeLock.Release();
        }
    }

    public async Task<IReadOnlyList<string>> GetAnnualReportUserIdsAsync(
        int year,
        CancellationToken cancellationToken = default)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync(cancellationToken);
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT DISTINCT UserId FROM TripRecords
            WHERE IsRailTrip = 1 AND DeletedAt IS NULL
              AND substr(trim(COALESCE(NULLIF(DepartureTime, ''), TravelDate)), 1, 4) = $year
            ORDER BY UserId;
            """;
        command.Parameters.AddWithValue("$year", year.ToString("0000", CultureInfo.InvariantCulture));
        var ids = new List<string>();
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        while (await reader.ReadAsync(cancellationToken)) ids.Add(reader.GetString(0));
        return ids;
    }

    public async Task<bool> SendAnnualReportNotificationAsync(
        string userId,
        int year,
        CancellationToken cancellationToken = default)
    {
        var message = $"你的 {year} 年度出行报告已上线，打开官网查看这一年。";
        await using var connection = OpenConnection();
        await connection.OpenAsync(cancellationToken);
        await using (var check = connection.CreateCommand())
        {
            check.CommandText = """
                SELECT 1 FROM Notifications
                WHERE UserId = $userId AND Type = 'annual_report' AND Message = $message
                LIMIT 1;
                """;
            check.Parameters.AddWithValue("$userId", userId);
            check.Parameters.AddWithValue("$message", message);
            if (await check.ExecuteScalarAsync(cancellationToken) is not null) return false;
        }
        await AddNotificationAsync(
            connection,
            null,
            userId,
            "annual_report",
            "RailLog 轨记",
            message);
        return true;
    }

    // ---- 工具 ----

    private static DateTime ParseAnnualWallClock(string value)
    {
        var trimmed = value.Trim();
        if (trimmed.Length == 0) return DateTime.MinValue;
        if (DateTimeOffset.TryParse(
                trimmed,
                CultureInfo.InvariantCulture,
                DateTimeStyles.None,
                out var parsed))
        {
            return DateTime.SpecifyKind(parsed.DateTime, DateTimeKind.Unspecified);
        }
        return DateTime.TryParse(
            trimmed,
            CultureInfo.InvariantCulture,
            DateTimeStyles.None,
            out var fallback)
            ? DateTime.SpecifyKind(fallback, DateTimeKind.Unspecified)
            : DateTime.MinValue;
    }

    private static DateTime? NullableAnnualDate(SqliteDataReader reader, int ordinal) =>
        reader.IsDBNull(ordinal)
            ? null
            : ParseAnnualWallClock(reader.GetString(ordinal));

    private static string FormatAnnualDate(DateTime value) =>
        value.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

    private static double Round(double value, int digits) =>
        Math.Round(value, digits, MidpointRounding.AwayFromZero);

    private static double[] SortedValues(IEnumerable<double> values) =>
        values.OrderBy(value => value).ToArray();

    private static double PercentileValue(double[] sorted, double percentile)
    {
        if (sorted.Length == 0) return 0;
        var index = (int)Math.Ceiling(percentile / 100.0 * sorted.Length) - 1;
        return sorted[Math.Clamp(index, 0, sorted.Length - 1)];
    }

    private static double PercentileRank(double[] sorted, double value)
    {
        if (sorted.Length == 0) return 0;
        if (sorted.Length == 1) return 100;
        var below = 0;
        var equal = 0;
        foreach (var item in sorted)
        {
            if (item < value) below++;
            else if (item == value) equal++;
        }
        return Math.Round(
            (below + equal * 0.5) / sorted.Length * 100,
            1,
            MidpointRounding.AwayFromZero);
    }

    private static bool TryLookupAnnualCity(
        IReadOnlyDictionary<string, string> stationCities,
        string station,
        out string city)
    {
        city = string.Empty;
        var trimmed = station.Trim();
        if (trimmed.Length == 0) return false;
        if (stationCities.TryGetValue(trimmed, out var found) && found.Length > 0)
        {
            city = found;
            return true;
        }
        var normalized = NormalizeStation(trimmed);
        if (normalized.Length > 0 &&
            stationCities.TryGetValue(normalized, out found) &&
            found.Length > 0)
        {
            city = found;
            return true;
        }
        return false;
    }

    private static IReadOnlyDictionary<string, string> LoadStationCities()
    {
        var candidates = new[]
        {
            Path.Combine(AppContext.BaseDirectory, "Assets", "db", "station_name.js"),
            Path.Combine(Directory.GetCurrentDirectory(), "Assets", "db", "station_name.js"),
        };
        foreach (var path in candidates)
        {
            if (!File.Exists(path)) continue;
            try
            {
                var source = File.ReadAllText(path, Encoding.UTF8);
                var firstQuote = source.IndexOf('\'');
                var lastQuote = source.LastIndexOf('\'');
                if (firstQuote < 0 || lastQuote <= firstQuote) return EmptyStationCities;
                var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                foreach (var record in source[(firstQuote + 1)..lastQuote].Split('@'))
                {
                    if (record.Length == 0) continue;
                    var fields = record.Split('|');
                    if (fields.Length < 8) continue;
                    var station = fields[1].Trim();
                    var city = fields[7].Trim();
                    if (station.Length == 0 || city.Length == 0) continue;
                    map[station] = city;
                    var normalized = NormalizeStation(station);
                    if (normalized.Length > 0) map.TryAdd(normalized, city);
                }
                return map.Count > 0 ? map : EmptyStationCities;
            }
            catch (Exception exception) when (
                exception is IOException or UnauthorizedAccessException or
                ArgumentException or NotSupportedException)
            {
                // 城市维度是可选增强，字典读取失败时按 null 降级。
            }
        }
        return EmptyStationCities;
    }

    private static readonly IReadOnlyDictionary<string, string> EmptyStationCities =
        new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
}
