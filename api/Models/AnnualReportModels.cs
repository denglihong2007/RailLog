namespace RailLog.API.Models;

public sealed record AnnualReportResponse(
    int Year,
    string GeneratedAt,
    string DataThrough,
    AnnualReportFacts Facts,
    AnnualReportScript? Script,
    bool Stale,
    string UserId);

public sealed record AnnualReportFacts(
    AnnualCoverFacts? Cover,
    AnnualJourneyFacts? Journey,
    AnnualShapeFacts? Shape,
    AnnualPlacesFacts? Places,
    AnnualRecordsFacts? Records,
    AnnualSocietyFacts? Society,
    AnnualDayFacts? Day,
    AnnualAchievementsFacts? Achievements,
    AnnualPersonaFacts? Persona,
    AnnualHealthFacts? Health,
    AnnualTravelFacts? Travel);

public sealed record AnnualCoverFacts(
    int Trips,
    double Km,
    int Stations,
    int? Cities,
    int TripsRank,
    int TotalUsers,
    double? TripsPercentile);

public sealed record AnnualJourneyBaseline(int Trips, double Km, int NewStations);

public sealed record AnnualJourneyDelta(int Trips, double Km, int NewStations);

public sealed record AnnualJourneyFacts(
    AnnualJourneyBaseline? Prev,
    AnnualJourneyDelta? Delta,
    double LifetimeKm,
    double? LifetimeShare,
    int YearsRecorded);

public sealed record AnnualRepeatPair(string FromStation, string ToStation, int Count);

public sealed record AnnualTripRef(long TripId, string Date, string TrainNumber);

public sealed record AnnualShapeFacts(
    IReadOnlyList<int> ByMonth,
    int BusiestMonth,
    int QuietestMonth,
    int? LongestGapDays,
    string? GapFrom,
    string? GapTo,
    int FirstHalf,
    int SecondHalf,
    AnnualTripRef FirstTrip,
    AnnualTripRef LastTrip,
    AnnualRepeatPair? RepeatPair,
    double RepeatRatio);

public sealed record AnnualPlaceSample(string Name, long TripId);

public sealed record AnnualPlacesFacts(
    int NewStations,
    int? NewCities,
    int NewRoutes,
    IReadOnlyList<AnnualPlaceSample> Samples);

public sealed record AnnualLongestRecord(
    long TripId,
    double Km,
    string FromStation,
    string ToStation,
    string Date);

public sealed record AnnualClockRecord(
    long TripId,
    string Time,
    string FromStation,
    string Date);

public sealed record AnnualPriciestRecord(
    long TripId,
    double Price,
    string FromStation,
    string ToStation);

public sealed record AnnualRecordsFacts(
    AnnualLongestRecord? Longest,
    AnnualClockRecord? Earliest,
    AnnualClockRecord? Latest,
    AnnualPriciestRecord? Priciest);

public sealed record AnnualRareEntity(string Name, int SiteUsers);

public sealed record AnnualRareTrain(string TrainNumber, int SiteUsers);

public sealed record AnnualSocietyFacts(
    double? Percentile,
    IReadOnlyList<AnnualRareEntity> RareStations,
    IReadOnlyList<AnnualRareEntity> RareRoutes,
    IReadOnlyList<AnnualRareTrain> RareTrains);

public sealed record AnnualTimelineTrip(
    long TripId,
    string TrainNumber,
    string FromStation,
    string ToStation,
    string? Departure,
    string? Arrival,
    double Km);

public sealed record AnnualDayCandidate(
    string Date,
    string Reason,
    IReadOnlyList<AnnualTimelineTrip> Timeline);

public sealed record AnnualDayFacts(IReadOnlyList<AnnualDayCandidate> Candidates);

public sealed record AnnualAchievementSample(string Id, string Icon, string Title);

public sealed record AnnualAchievementsFacts(
    int Unlocked,
    int Experience,
    IReadOnlyList<AnnualAchievementSample> Samples);

public sealed record AnnualPersonaTrait(string Key, string Label, double Value);

public sealed record AnnualPersonaFacts(
    string Prototype,
    double SiteShare,
    IReadOnlyList<AnnualPersonaTrait> Traits);

public sealed record AnnualHealthFacts(int MissingMileage, int MissingArrival, int AbnormalPrice);

public sealed record AnnualCountedName(string Name, int Count);

public sealed record AnnualTravelFacts(
    double AvgKm,
    double LongDistanceShare,
    double WeekendShare,
    int ActiveMonths,
    int ActiveDays,
    double NightShare,
    int UniqueRoutes,
    IReadOnlyList<AnnualCountedName> TopCities,
    IReadOnlyList<AnnualRepeatPair> TopCorridors,
    IReadOnlyList<int> QuarterTrips,
    int WeekdayTrips,
    int WeekendTrips,
    IReadOnlyList<int> DaypartTrips,
    int TimedTrips,
    int LongestActiveStreak,
    string? StreakFrom,
    string? StreakTo);

public sealed record AnnualScriptInference(string Label, string Summary);

public sealed record AnnualScriptInferences(
    AnnualScriptInference Geography,
    AnnualScriptInference Purpose,
    AnnualScriptInference Rhythm,
    AnnualScriptInference Forms);

public sealed record AnnualReportScript(
    string Title,
    string Subtitle,
    string Keyword,
    string KeywordFact,
    string Opening,
    AnnualScriptPersona Persona,
    AnnualScriptSections Sections,
    IReadOnlyList<AnnualInsight> Insights,
    AnnualScriptDay? Day,
    AnnualScriptNextYear NextYear,
    string Closing,
    AnnualScriptInferences? Inferences = null);

public sealed record AnnualScriptPersona(
    string Prototype,
    string Name,
    string OneLiner,
    IReadOnlyList<string> Traits);

public sealed record AnnualScriptSections(
    string Comparison,
    string Shape,
    string NewPlaces,
    string Milestone,
    string Ranking,
    string Achievements);

public sealed record AnnualInsight(
    string Slot,
    string Title,
    string Body,
    AnnualInsightEvidence Evidence);

public sealed record AnnualInsightEvidence(
    IReadOnlyList<long>? TripIds,
    IReadOnlyList<string>? Keys);

public sealed record AnnualScriptDay(string Date, string Story);

public sealed record AnnualScriptNextYear(IReadOnlyList<string> Suggestions);

public sealed record AnnualReportAskRequest(string Question);

public sealed record AnnualReportAskResponse(string Answer, int Remaining);

public sealed record AnnualReportEventRequest(int Year, string Event, int? ValueMs = null);
