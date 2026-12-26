namespace RailLog.API.Models;

public sealed record RegisterRequest(
    string Email,
    string DisplayName,
    string Password,
    string VerificationCode);
public sealed record LoginRequest(string Email, string Password);
public sealed record SendVerificationCodeRequest(string Email, string Purpose);
public sealed record ResetPasswordRequest(string Email, string VerificationCode, string NewPassword);
public sealed record UpdateProfileRequest(
    string DisplayName,
    string? AvatarUrl,
    string? Bio,
    bool ShowEmailOnProfile);
public sealed record UserProfile(
    string Id,
    string Email,
    string DisplayName,
    string? AvatarUrl,
    string? Bio,
    bool ShowEmailOnProfile);
public sealed record AuthResponse(string Token, DateTime ExpiresAt, UserProfile User);
public sealed record MessageResponse(string Message);
public sealed record LatestReleaseResponse(
    string Version,
    string TagName,
    string Name,
    DateTime PublishedAt,
    string? ReleaseNotes,
    string ReleaseUrl,
    string? WindowsDownloadUrl,
    string? AndroidDownloadUrl,
    string DomesticDownloadName,
    string? WindowsDomesticDownloadUrl,
    string? AndroidDomesticDownloadUrl,
    string DownloadPageUrl);
public sealed record DownloadLinksResponse(
    string DomesticDownloadName,
    string? WindowsDomesticDownloadUrl,
    string? AndroidDomesticDownloadUrl);

public sealed record EntityReviewReactionSummary(string Emoji, int Count, bool ReactedByCurrentUser);
/// <summary>评价正文里被 @ 的用户。MentionedName 是发表时正文中写的名字，
/// 用于在正文中定位；DisplayName 是当前名字，前端按它渲染。</summary>
public sealed record EntityReviewMention(string UserId, string DisplayName, string MentionedName);
public sealed record EntityReviewResponse(long Id, string EntityType, string EntityKey, string ReviewType, string UserId, string DisplayName, string? AvatarUrl, int Rating, string Comment, long? TripId, long? SecondTripId, int? TransferMinutes, string? RouteFromStation, string? RouteToStation, string? Dish, decimal? Price, DateTime CreatedAt, PublicTrip? Trip, PublicTrip? SecondTrip, IReadOnlyList<EntityReviewReactionSummary> Reactions, int AchievementExperience = 0, IReadOnlyList<EntityReviewMention>? Mentions = null);
public sealed record CreateEntityReviewRequest(string EntityType, string EntityKey, string ReviewType, int Rating, string Comment, long? TripId, long? SecondTripId, int? TransferMinutes, string? RouteFromStation, string? RouteToStation, string? Dish, decimal? Price, IReadOnlyList<string>? MentionUserIds = null);
public sealed record UpdateEntityReviewRequest(int Rating, string Comment, long? TripId, long? SecondTripId, int? TransferMinutes, string? RouteFromStation, string? RouteToStation, string? Dish, decimal? Price, IReadOnlyList<string>? MentionUserIds = null);
public sealed record SetEntityReviewReactionRequest(string Emoji);
public sealed record TravelGuideQueryRequest(
    string? TrainNumber,
    string? RollingStock,
    string? CompanyName,
    string? FromStation,
    string? ToStation,
    IReadOnlyList<TravelGuideRouteSegment>? ViaRoutes);
public sealed record TravelGuideRouteSegment(
    string? RouteName,
    string? FromStation,
    string? ToStation);
public sealed record NotificationResponse(
    long Id,
    string Type,
    string ActorName,
    string Message,
    long? TripId,
    long? ReviewId,
    string? EntityType,
    string? EntityKey,
    DateTime CreatedAt,
    DateTime? ReadAt);
public sealed record NotificationPageResponse(
    IReadOnlyList<NotificationResponse> Items,
    int UnreadCount,
    long Total);
public sealed record NotificationUnreadCountResponse(int UnreadCount);
public sealed record MarkNotificationsReadRequest(IReadOnlyList<long>? Ids);
public sealed record EntityCountResponse(string EntityType, string EntityKey, long TotalCount);
/// <summary>实体综合星级。AverageRating 按评价新鲜度加权、同一用户只算一张
/// 选票；没有评价时为 null。</summary>
public sealed record EntityRatingResponse(
    string EntityType,
    string EntityKey,
    double? AverageRating,
    int ReviewCount,
    int RaterCount);
public sealed record EntitySearchResult(string EntityType, string EntityKey, long TripCount);
public sealed record UserSearchResult(
    string Id,
    string DisplayName,
    string? AvatarUrl,
    string? Bio,
    long TripCount);

public sealed record PartnerApplicationResponse(
    string Id,
    string Name,
    string Title,
    string Description,
    string WebsiteUrl,
    string PosterUrl,
    string IconUrl);

public sealed record PartnerAdvertisementResponse(
    string PartnerId,
    string Text,
    int Weight);

public sealed record SystemAnnouncementResponse(
    string Text,
    int Weight,
    string? Url = null);

public sealed record PartnerAdvertisementConfigResponse(
    int HiddenWeight,
    IReadOnlyList<PartnerAdvertisementResponse> Advertisements,
    IReadOnlyList<SystemAnnouncementResponse> Announcements);

public sealed record GenerateTicketRequest(
    long TripId,
    string Style,
    string Passenger,
    string MaskedId,
    string SerialPrefix,
    bool ShowHalfPrice = true,
    string ValidityBasis = "actual",
    string AirConditioning = "auto");

public sealed record CreateTicketPdfKeyRequest(
    IReadOnlyList<long> TripIds,
    string Style,
    string Passenger,
    string MaskedId,
    string SerialPrefix,
    bool ShowHalfPrice = true,
    string ValidityBasis = "actual",
    string AirConditioning = "auto");

public sealed record CreateTicketPdfKeyResponse(string Key, DateTime ExpiresAt);

/// <summary>App 启动时拉取的用户等级分界线（后台可覆盖）。</summary>
public sealed record UserLevelThresholdsResponse(
    IReadOnlyList<int> Thresholds,
    DateTime? UpdatedAt);
public sealed record DownloadTicketPdfRequest(
    string Key,
    string Password,
    string? RestrictionText = null,
    string? MemorialText = null,
    string? NoticeLine1 = null,
    string? NoticeLine2 = null);
public sealed record TicketDownloadLinkResponse(string DownloadUrl, DateTime ExpiresAt);

public sealed record SyncTrip(
    long? TicketId,
    string ClientId,
    DateTime CreatedAt,
    string TrainNumber,
    DateTime TravelDate,
    string? RollingStock,
    string? CompanyName,
    string FromStation,
    string ToStation,
    DateTime? DepartureTime,
    DateTime? ArrivalTime,
    double MileageKm,
    string ViaRoutes,
    string? SeatType,
    string? SeatNumber,
    double Price,
    string? Notes,
    bool IsRailTrip,
    DateTime UpdatedAt,
    DateTime? DeletedAt,
    string? GroupName = null);

public sealed record SyncRequest(
    IReadOnlyList<SyncTrip> Trips,
    DateTime? Since = null,
    long? SinceVersion = null);
public sealed record SyncResponse(
    IReadOnlyList<SyncTrip> Trips,
    DateTime ServerTime,
    long ServerVersion);

public sealed record IntersectionTrip(
    long TicketId,
    string UserId,
    string DisplayName,
    string? AvatarUrl,
    DateTime OccurredAt,
    bool IsStrict,
    string TrainNumber,
    string FromStation,
    string ToStation);

public sealed record IntersectionGroup(
    string Kind,
    string Location,
    int IntersectionCount,
    IReadOnlyList<IntersectionTrip> Trips);

public sealed record IntersectionsResponse(IReadOnlyList<IntersectionGroup> Intersections);

public sealed record PublicUser(
    string Id,
    string DisplayName,
    string? AvatarUrl,
    string? Bio,
    string? Email,
    int AchievementExperience = 0);

public sealed record PublicFinancialContributor(
    string Id,
    string Name,
    double Amount,
    string? Since,
    string? UserId,
    string? AvatarUrl);

public sealed record PublicTrip(
    long TicketId,
    DateTime CreatedAt,
    string TrainNumber,
    string? RollingStock,
    string? CompanyName,
    string FromStation,
    string ToStation,
    DateTime? DepartureTime,
    DateTime? ArrivalTime,
    double MileageKm,
    string ViaRoutes,
    string? SeatType,
    string? SeatNumber,
    double Price,
    string? Notes,
    bool IsRailTrip);

public sealed record PublicTripSummary(
    long TicketId,
    DateTime CreatedAt,
    string TrainNumber,
    string FromStation,
    string ToStation,
    DateTime? DepartureTime,
    DateTime? ArrivalTime,
    double MileageKm,
    string? SeatType,
    string? SeatNumber,
    double Price,
    bool IsRailTrip);

public sealed record PublicTripDetailsResponse(PublicUser User, PublicTrip Trip);

public sealed record PublicUserDashboardResponse(
    PublicUser User,
    IReadOnlyList<PublicTrip> Trips,
    AchievementsResponse Achievements);

public sealed record AchievementResponse(
    string Id,
    string Category,
    string CategoryTag,
    string Icon,
    string Title,
    string Description,
    string Status,
    long? TriggerTripId,
    int UnlockedUserCount,
    double? ProgressCurrent,
    double? ProgressTarget,
    double? MaxProgressCurrent,
    double? MaxProgressTarget,
    int Experience,
    int BaseExperience,
    bool MaxExperienceReached,
    bool Hidden,
    string? Note,
    string? NarrativeNote,
    IReadOnlyList<AchievementRequirementResponse>? Requirements = null,
    IReadOnlyList<AchievementTripHighlightResponse>? Highlights = null,
    string? TitlePinyin = null);

public sealed record AchievementRequirementResponse(
    string Key,
    string Label,
    bool Completed,
    PublicTripSummary? Trip);

public sealed record AchievementTripHighlightResponse(
    string Label,
    PublicTripSummary Trip);

public sealed record AchievementsResponse(
    int TotalUserCount,
    IReadOnlyList<AchievementResponse> Achievements);

public sealed record AchievementUnlockTrip(
    long TicketId,
    string UserId,
    string DisplayName,
    string? AvatarUrl,
    DateTime OccurredAt,
    string TrainNumber,
    string FromStation,
    string ToStation,
    bool IsCurrentUser,
    int Experience);

public sealed record AchievementUnlockTripsResponse(
    string AchievementId,
    bool HasExperienceVariation,
    IReadOnlyList<AchievementUnlockTrip> Trips);

public sealed record SiteStatistics(
    int Total,
    int ThisYear,
    int ThisMonth,
    int ThisWeek,
    SitePeriodStatistics TotalMetrics,
    SitePeriodStatistics ThisYearMetrics,
    SitePeriodStatistics ThisMonthMetrics,
    SitePeriodStatistics ThisWeekMetrics,
    // 全站出行指标：取值口径与 App「行程趋势」页一致；分箱用固定刻度、末格为开区间，
    // 只给分布不给行程明细。
    SiteTripMetrics Metrics);

public sealed record SitePeriodStatistics(
    int TripCount,
    double MileageKm,
    double DurationSeconds,
    double Spending);

/// 直方图的一格，[Lower, Upper) 左闭右开；最后一格是开区间 [Lower, +∞)，Upper 为 null。
public sealed record SiteMetricBin(
    double Lower,
    double? Upper,
    int Count);

public sealed record SiteMetricDistribution(
    double? Average,
    int SampleCount,
    double BinWidth,
    IReadOnlyList<SiteMetricBin> Bins);

public sealed record SiteTripMetrics(
    int TripCount,
    SiteMetricDistribution SpeedKmh,
    SiteMetricDistribution MileageKm,
    SiteMetricDistribution UnitPriceYuanPerKm,
    SiteMetricDistribution TicketPrice,
    SiteMetricDistribution DurationMinutes);

public sealed record UserRankingEntry(
    int Rank,
    PublicUser User,
    double Value);

public sealed record UserLeaderboards(
    IReadOnlyList<UserRankingEntry> TotalSpending,
    IReadOnlyList<UserRankingEntry> TripCount,
    IReadOnlyList<UserRankingEntry> DurationSeconds,
    IReadOnlyList<UserRankingEntry> MileageKm,
    IReadOnlyList<UserRankingEntry> AchievementExperience);

public sealed record TripRankingEntry(
    int Rank,
    PublicUser User,
    PublicTripSummary Trip,
    double Value);

public sealed record TripLeaderboards(
    IReadOnlyList<TripRankingEntry> SingleSpending,
    IReadOnlyList<TripRankingEntry> MileageKm,
    IReadOnlyList<TripRankingEntry> DurationSeconds,
    IReadOnlyList<TripRankingEntry> BestValueYuanPerKm,
    IReadOnlyList<TripRankingEntry> LuxuryYuanPerKm,
    IReadOnlyList<TripRankingEntry> SlowestAverageSpeedKmh,
    IReadOnlyList<TripRankingEntry> FastestAverageSpeedKmh);

public sealed record ElementRankingEntry(
    int Rank,
    string Name,
    int Value,
    // 该要素的全站平均评分（1–5），没有评价时为 null。
    double? AverageRating = null);

public sealed record ElementLeaderboards(
    IReadOnlyList<ElementRankingEntry> Stations,
    IReadOnlyList<ElementRankingEntry> Routes,
    IReadOnlyList<ElementRankingEntry> Trains,
    IReadOnlyList<ElementRankingEntry> RollingStocks,
    IReadOnlyList<ElementRankingEntry> Companies);

public sealed record StatisticsResponse(
    SiteStatistics Site,
    UserLeaderboards Users,
    TripLeaderboards Trips,
    ElementLeaderboards Elements);
