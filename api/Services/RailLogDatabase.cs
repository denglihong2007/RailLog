using System.Collections.Concurrent;
using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.Data.Sqlite;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.Logging;
using RailLog.API.Models;

namespace RailLog.API.Services;

public sealed partial class RailLogDatabase
{
    private const int LeaderboardSize = 20;
    // 均速上限：超过它的行程说明里程或时长填错，不参与速度排行。
    private const double MaxAverageSpeedKmh = 360;
    private const int HomeTravelGuideLimit = 12;
    private const int HomeTravelGuideHotLimit = 4;
    private const int TravelGuideMaxPageSize = 50;
    private const int MaxReviewMentions = 10;
    // 「全站热门」= 逐条回应的时间衰减和 × 质量感知的作者/实体多样性。
    // 回应分：每条回应按自身时间做 14 天半衰后求和，再取对数归一——
    //   0 人得 0 分、约 10 个近期回应为 1 分；不封顶，更多人继续按对数增长。
    //   用逐条回应而不是「评价年龄」，是因为回应是陆续到达的：本地备份里首次回应
    //   中位 7 天、P90 31 天、最长 76 天；按评价年龄衰减会在回应到齐前就把评价压下去，
    //   出现「50 个回应的老评价排在 1 个回应的新评价后面」。
    // 篇幅分：正文字数线性到参考字数为止；零回应再打五折，避免新发的长文只凭篇幅占位。
    // 权重 8:2：回应是主导信号，篇幅只作为弱信号。
    // 作者降权：按单条质量调节——质量越高，作者重复降权越轻；第 4 条起再加软上限。
    //   高产作者真正优质的评价不会被作者身份压掉，只有低质量的重复才会被压。
    // 实体降权：同一实体的第 2 条起打对折，避免同一实体刷屏。
    // 评价星级不参与：星级是个人口味，不是热度。
    private const int HomeTravelGuideHotReactionHalfLifeDays = 14;
    private const int HomeTravelGuideHotContentHalfLifeDays = 14;
    private const int HomeTravelGuideHotReactionRef = 10;
    private const int HomeTravelGuideHotCharRef = 120;
    private const int HomeTravelGuideHotReactionWeight = 8;
    private const int HomeTravelGuideHotCharWeight = 2;
    private const double HomeTravelGuideHotColdStartFactor = 0.5;
    private const double HomeTravelGuideHotQualityRef = 0.6;
    private const double HomeTravelGuideHotAuthorPenalty = 0.35;
    private const int HomeTravelGuideHotAuthorSoftCap = 3;
    private const double HomeTravelGuideHotAuthorSoftCapPenalty = 0.7;
    private const double HomeTravelGuideHotEntityPenalty = 0.5;
    // 热门列表全站同序，缓存几十秒；反应标注是取回后按用户现查的，不受缓存影响。
    private const int HomeTravelGuideHotCacheSeconds = 60;
    private const string HomeTravelGuideHotOrderCacheKey = "travel-guide-hot:order";
    private readonly string _connectionString;
    private readonly IMemoryCache _cache;
    private readonly SemaphoreSlim _statisticsLock = new(1, 1);
    private readonly SemaphoreSlim _annualReportLock = new(1, 1);
    private readonly SemaphoreSlim _writeLock = new(1, 1);
    private readonly TimeSpan _statisticsCacheLifetime;
    private readonly TimeSpan _annualSnapshotCacheLifetime;

    // 可选注入：本机 .tmp harness 用 3 参构造本类型，因此新参数必须可选且位于末尾。
    private readonly ILogger<RailLogDatabase>? _logger;
    private readonly int _slowSyncMs;
    private readonly int _recomputeWaitMs;

    // 成就重算的按用户单飞状态。同一用户任何时刻最多只有一个重算循环在跑；
    // 循环期间到来的新变更只置 Dirty，由当前循环再跑一轮。
    private readonly ConcurrentDictionary<string, RecomputeState> _recomputeStates = new();

    // 每个用户最近一次成就求值结果。大账号单次求值可达十余秒，而他人主页每次请求
    // 都要读取进度与明细；短时缓存后重复打开不再重跑整个引擎。
    private static readonly TimeSpan AchievementEvaluationCacheLifetime =
        TimeSpan.FromMinutes(15);
    private readonly MemoryCache _achievementEvaluationCache = new(
        new MemoryCacheOptions { SizeLimit = 500_000 });

    // 重算是 CPU 密集的（8 轮引擎评估），必须限制同时在跑的用户数，
    // 否则一批用户同时同步会开无上限的读连接并把线程池打满。
    private readonly SemaphoreSlim _recomputeSlots =
        new(Math.Clamp(Environment.ProcessorCount, 1, 4));

    private sealed class RecomputeState
    {
        public readonly object Gate = new();
        public bool Running;
        public bool Dirty;
        public Task Cycle = Task.CompletedTask;
    }

    public RailLogDatabase(
        IConfiguration configuration,
        IWebHostEnvironment environment,
        IMemoryCache cache,
        ILogger<RailLogDatabase>? logger = null)
    {
        _cache = cache;
        _logger = logger;
        _slowSyncMs = Math.Max(0, configuration.GetValue<int?>("Telemetry:SyncSlowMs") ?? 300);
        _recomputeWaitMs = Math.Max(
            0,
            configuration.GetValue<int?>("Achievements:RecomputeWaitSeconds") ?? 5) * 1000;
        var cacheMinutes = Math.Max(1, configuration.GetValue<int?>("Statistics:CacheMinutes") ?? 5);
        _statisticsCacheLifetime = TimeSpan.FromMinutes(cacheMinutes);
        var annualSnapshotMinutes = Math.Clamp(
            configuration.GetValue<int?>("AnnualReport:SnapshotCacheMinutes") ?? 20,
            1,
            180);
        _annualSnapshotCacheLifetime = TimeSpan.FromMinutes(annualSnapshotMinutes);
        var configured = configuration.GetConnectionString("RailLog") ?? "Data Source=raillog.db";
        var builder = new SqliteConnectionStringBuilder(configured);
        if (!Path.IsPathRooted(builder.DataSource))
            builder.DataSource = Path.Combine(environment.ContentRootPath, builder.DataSource);
        builder.DefaultTimeout = 30;
        _connectionString = builder.ToString();
    }

    public async Task InitializeAsync()
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await ExecuteAsync(connection, "PRAGMA foreign_keys = ON;");
        await ExecuteAsync(connection, "PRAGMA journal_mode = WAL;");
        await ExecuteAsync(connection, """
            CREATE TABLE IF NOT EXISTS AspNetUsers (
                Id TEXT NOT NULL PRIMARY KEY,
                DisplayName TEXT NOT NULL,
                AvatarUrl TEXT NULL,
                Email TEXT NOT NULL,
                PasswordHash TEXT NOT NULL,
                Bio TEXT NULL,
                ShowEmailOnProfile INTEGER NOT NULL DEFAULT 0,
                CreatedAt TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS AuthTokens (
                TokenHash TEXT NOT NULL PRIMARY KEY,
                UserId TEXT NOT NULL,
                ExpiresAt TEXT NOT NULL,
                FOREIGN KEY (UserId) REFERENCES AspNetUsers (Id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS UserSyncState (
                UserId TEXT NOT NULL PRIMARY KEY,
                Version INTEGER NOT NULL DEFAULT 0,
                FOREIGN KEY (UserId) REFERENCES AspNetUsers (Id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS EmailVerificationCodes (
                Id TEXT NOT NULL PRIMARY KEY,
                Email TEXT NOT NULL,
                Purpose TEXT NOT NULL,
                CodeHash TEXT NOT NULL,
                CreatedAt TEXT NOT NULL,
                ExpiresAt TEXT NOT NULL,
                AttemptCount INTEGER NOT NULL DEFAULT 0,
                ConsumedAt TEXT NULL
            );
            CREATE TABLE IF NOT EXISTS TripRecords (
                Id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
                UserId TEXT NOT NULL,
                ClientId TEXT NOT NULL,
                CreatedAt TEXT NOT NULL,
                TrainNumber TEXT NOT NULL,
                TravelDate TEXT NOT NULL,
                RollingStock TEXT NULL,
                CompanyName TEXT NULL,
                FromStation TEXT NOT NULL,
                ToStation TEXT NOT NULL,
                DepartureTime TEXT NULL,
                ArrivalTime TEXT NULL,
                MileageKm REAL NOT NULL,
                ViaRoutes TEXT NOT NULL,
                SeatType TEXT NULL,
                SeatNumber TEXT NULL,
                Price REAL NOT NULL,
                Notes TEXT NULL,
                GroupName TEXT NULL,
                IsRailTrip INTEGER NOT NULL DEFAULT 1,
                UpdatedAt TEXT NOT NULL,
                DeletedAt TEXT NULL,
                ServerUpdatedAt TEXT NULL,
                SyncVersion INTEGER NOT NULL DEFAULT 0,
                FOREIGN KEY (UserId) REFERENCES AspNetUsers (Id) ON DELETE CASCADE,
                UNIQUE (UserId, ClientId)
            );
            CREATE TABLE IF NOT EXISTS TicketPdfDownloads (
                KeyHash TEXT NOT NULL PRIMARY KEY,
                RequestJson TEXT NOT NULL,
                CreatedAt TEXT NOT NULL,
                ExpiresAt TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS UserAchievements (
                UserId TEXT NOT NULL,
                AchievementId TEXT NOT NULL,
                TriggerTripId INTEGER NOT NULL,
                PeakTripId INTEGER NULL,
                Experience INTEGER NOT NULL DEFAULT 0,
                EvaluatedAt TEXT NOT NULL,
                PRIMARY KEY (UserId, AchievementId),
                FOREIGN KEY (UserId) REFERENCES AspNetUsers (Id) ON DELETE CASCADE,
                FOREIGN KEY (TriggerTripId) REFERENCES TripRecords (Id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS EntityReviews (
                Id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
                EntityType TEXT NOT NULL,
                EntityKey TEXT NOT NULL,
                ReviewType TEXT NOT NULL,
                UserId TEXT NOT NULL,
                Rating INTEGER NOT NULL,
                Comment TEXT NOT NULL,
                TripId INTEGER NULL,
                SecondTripId INTEGER NULL,
                TransferMinutes INTEGER NULL,
                RouteFromStation TEXT NULL,
                RouteToStation TEXT NULL,
                Dish TEXT NULL,
                Price REAL NULL,
                CreatedAt TEXT NOT NULL,
                FOREIGN KEY (UserId) REFERENCES AspNetUsers (Id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS EntityReviewReactions (
                ReviewId INTEGER NOT NULL,
                UserId TEXT NOT NULL,
                Emoji TEXT NOT NULL,
                CreatedAt TEXT NOT NULL,
                PRIMARY KEY (ReviewId, UserId),
                FOREIGN KEY (ReviewId) REFERENCES EntityReviews (Id) ON DELETE CASCADE,
                FOREIGN KEY (UserId) REFERENCES AspNetUsers (Id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS EntityReviewMentions (
                ReviewId INTEGER NOT NULL,
                UserId TEXT NOT NULL,
                MentionedName TEXT NOT NULL,
                CreatedAt TEXT NOT NULL,
                PRIMARY KEY (ReviewId, UserId),
                FOREIGN KEY (ReviewId) REFERENCES EntityReviews (Id) ON DELETE CASCADE,
                FOREIGN KEY (UserId) REFERENCES AspNetUsers (Id) ON DELETE CASCADE
            );
            CREATE INDEX IF NOT EXISTS IX_EntityReviews_Entity ON EntityReviews(EntityType, EntityKey);
            CREATE INDEX IF NOT EXISTS IX_EntityReviews_UserId ON EntityReviews(UserId);
            CREATE INDEX IF NOT EXISTS IX_EntityReviews_TripId ON EntityReviews(TripId);
            CREATE INDEX IF NOT EXISTS IX_EntityReviews_SecondTripId ON EntityReviews(SecondTripId);
            CREATE INDEX IF NOT EXISTS IX_EntityReviewReactions_ReviewId ON EntityReviewReactions(ReviewId);
            CREATE INDEX IF NOT EXISTS IX_EntityReviewReactions_ReviewId_CreatedAt ON EntityReviewReactions(ReviewId, CreatedAt);
            CREATE INDEX IF NOT EXISTS IX_EntityReviewMentions_ReviewId ON EntityReviewMentions(ReviewId);
            CREATE INDEX IF NOT EXISTS IX_EntityReviewMentions_UserId ON EntityReviewMentions(UserId);
            CREATE TABLE IF NOT EXISTS Notifications (
                Id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
                UserId TEXT NOT NULL,
                Type TEXT NOT NULL,
                ActorUserId TEXT NULL,
                ActorName TEXT NOT NULL,
                Message TEXT NOT NULL,
                TripId INTEGER NULL,
                ReviewId INTEGER NULL,
                EntityType TEXT NULL,
                EntityKey TEXT NULL,
                CreatedAt TEXT NOT NULL,
                ReadAt TEXT NULL,
                FOREIGN KEY (UserId) REFERENCES AspNetUsers (Id) ON DELETE CASCADE
            );
            CREATE INDEX IF NOT EXISTS IX_Notifications_UserId_CreatedAt
                ON Notifications(UserId, CreatedAt DESC);
            CREATE INDEX IF NOT EXISTS IX_Notifications_UserId_ReadAt
                ON Notifications(UserId, ReadAt);
            CREATE TABLE IF NOT EXISTS Announcements (
                Id TEXT NOT NULL PRIMARY KEY,
                Text TEXT NOT NULL,
                Url TEXT NULL,
                Weight INTEGER NOT NULL DEFAULT 10,
                IsActive INTEGER NOT NULL DEFAULT 1,
                SortOrder INTEGER NOT NULL DEFAULT 0,
                CreatedAt TEXT NOT NULL,
                UpdatedAt TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS FinancialContributors (
                Id TEXT NOT NULL PRIMARY KEY,
                Name TEXT NOT NULL,
                Amount REAL NOT NULL,
                Since TEXT NULL,
                UserId TEXT NULL,
                IsActive INTEGER NOT NULL DEFAULT 1,
                CreatedAt TEXT NOT NULL,
                UpdatedAt TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS AppSettings (
                Key TEXT NOT NULL PRIMARY KEY,
                Value TEXT NOT NULL,
                UpdatedAt TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS AdminAuditLogs (
                Id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
                AdminUserId TEXT NOT NULL,
                AdminName TEXT NOT NULL,
                Action TEXT NOT NULL,
                Target TEXT NULL,
                Detail TEXT NULL,
                CreatedAt TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS AnnualReportNarratives (
                UserId TEXT NOT NULL,
                Year INTEGER NOT NULL,
                FactsHash TEXT NOT NULL,
                PayloadJson TEXT NOT NULL,
                Model TEXT NOT NULL,
                CreatedAt TEXT NOT NULL,
                UpdatedAt TEXT NOT NULL,
                PRIMARY KEY (UserId, Year),
                FOREIGN KEY (UserId) REFERENCES AspNetUsers (Id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS AnnualReportAskUsage (
                UserId TEXT NOT NULL,
                Year INTEGER NOT NULL,
                Day TEXT NOT NULL,
                Count INTEGER NOT NULL,
                PRIMARY KEY (UserId, Year, Day),
                FOREIGN KEY (UserId) REFERENCES AspNetUsers (Id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS AnnualReportEvents (
                Id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
                UserId TEXT NULL,
                Year INTEGER NOT NULL,
                Event TEXT NOT NULL,
                ValueMs INTEGER NULL,
                CreatedAt TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS IX_AnnualReportEvents_Year_Event
                ON AnnualReportEvents (Year, Event);
            CREATE TABLE IF NOT EXISTS OAuthClients (
                ClientId TEXT NOT NULL PRIMARY KEY,
                Name TEXT NOT NULL,
                LogoUrl TEXT NULL,
                ClientSecretHash TEXT NULL,
                RedirectUris TEXT NOT NULL,
                Scopes TEXT NOT NULL,
                CreatedAt TEXT NOT NULL,
                RevokedAt TEXT NULL
            );
            CREATE TABLE IF NOT EXISTS OAuthAuthorizationCodes (
                CodeHash TEXT NOT NULL PRIMARY KEY,
                ClientId TEXT NOT NULL,
                UserId TEXT NOT NULL,
                RedirectUri TEXT NOT NULL,
                Scope TEXT NOT NULL,
                CodeChallenge TEXT NOT NULL,
                CodeChallengeMethod TEXT NOT NULL,
                CreatedAt TEXT NOT NULL,
                ExpiresAt TEXT NOT NULL,
                ConsumedAt TEXT NULL,
                FOREIGN KEY (ClientId) REFERENCES OAuthClients (ClientId) ON DELETE CASCADE,
                FOREIGN KEY (UserId) REFERENCES AspNetUsers (Id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS OAuthAccessTokens (
                TokenHash TEXT NOT NULL PRIMARY KEY,
                ClientId TEXT NOT NULL,
                UserId TEXT NOT NULL,
                Scope TEXT NOT NULL,
                CreatedAt TEXT NOT NULL,
                ExpiresAt TEXT NOT NULL,
                RevokedAt TEXT NULL,
                FOREIGN KEY (ClientId) REFERENCES OAuthClients (ClientId) ON DELETE CASCADE,
                FOREIGN KEY (UserId) REFERENCES AspNetUsers (Id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS OAuthRefreshTokens (
                TokenHash TEXT NOT NULL PRIMARY KEY,
                ClientId TEXT NOT NULL,
                UserId TEXT NOT NULL,
                Scope TEXT NOT NULL,
                CreatedAt TEXT NOT NULL,
                ExpiresAt TEXT NOT NULL,
                RevokedAt TEXT NULL,
                RotatedAt TEXT NULL,
                FOREIGN KEY (ClientId) REFERENCES OAuthClients (ClientId) ON DELETE CASCADE,
                FOREIGN KEY (UserId) REFERENCES AspNetUsers (Id) ON DELETE CASCADE
            );
            CREATE TABLE IF NOT EXISTS OAuthConsents (
                UserId TEXT NOT NULL,
                ClientId TEXT NOT NULL,
                Scope TEXT NOT NULL,
                CreatedAt TEXT NOT NULL,
                RevokedAt TEXT NULL,
                PRIMARY KEY (UserId, ClientId),
                FOREIGN KEY (UserId) REFERENCES AspNetUsers (Id) ON DELETE CASCADE,
                FOREIGN KEY (ClientId) REFERENCES OAuthClients (ClientId) ON DELETE CASCADE
            );
            """);
        // Remove indexes left by older Identity-compatible schemas before
        // dropping the no-longer-used normalized email column.
        await ExecuteAsync(connection, """
            DROP INDEX IF EXISTS EmailIndex;
            DROP INDEX IF EXISTS IX_AspNetUsers_NormalizedEmail;
            """);
        await DropColumnIfExistsAsync(connection, "AspNetUsers", "NormalizedEmail");
        await EnsureColumnAsync(connection, "AspNetUsers", "CreatedAt", "TEXT NULL");
        await EnsureColumnAsync(connection, "TripRecords", "ClientId", "TEXT NULL");
        await EnsureColumnAsync(connection, "TripRecords", "CompanyName", "TEXT NULL");
        await EnsureColumnAsync(connection, "TripRecords", "UpdatedAt", "TEXT NULL");
        await EnsureColumnAsync(connection, "TripRecords", "DeletedAt", "TEXT NULL");
        await EnsureColumnAsync(connection, "TripRecords", "ServerUpdatedAt", "TEXT NULL");
        await EnsureColumnAsync(connection, "TripRecords", "SyncVersion", "INTEGER NOT NULL DEFAULT 0");
        await EnsureColumnAsync(connection, "TripRecords", "GroupName", "TEXT NULL");
        await EnsureColumnAsync(connection, "EntityReviews", "SecondTripId", "INTEGER NULL");
        await EnsureColumnAsync(connection, "EntityReviews", "RouteFromStation", "TEXT NULL");
        await EnsureColumnAsync(connection, "EntityReviews", "RouteToStation", "TEXT NULL");
        await EnsureColumnAsync(connection, "UserAchievements", "Experience", "INTEGER NOT NULL DEFAULT 0");
        await EnsureColumnAsync(connection, "UserAchievements", "PeakTripId", "INTEGER NULL");
        await EnsureColumnAsync(connection, "Announcements", "Url", "TEXT NULL");
        await ExecuteAsync(connection, $"""
            UPDATE AspNetUsers
            SET CreatedAt = '{ToDb(DateTime.Now)}'
            WHERE CreatedAt IS NULL OR CreatedAt = '';
            UPDATE TripRecords
            SET ClientId = lower(hex(randomblob(16)))
            WHERE ClientId IS NULL OR ClientId = '';
            UPDATE TripRecords
            SET UpdatedAt = CreatedAt
            WHERE UpdatedAt IS NULL OR UpdatedAt = '';
            UPDATE TripRecords
            SET ServerUpdatedAt = '{ToDbUtc(DateTime.UtcNow)}'
            WHERE ServerUpdatedAt IS NULL OR ServerUpdatedAt = '';
            INSERT OR IGNORE INTO UserSyncState (UserId, Version)
            SELECT Id, 0 FROM AspNetUsers;
            CREATE UNIQUE INDEX IF NOT EXISTS IX_AspNetUsers_Email
                ON AspNetUsers (Email COLLATE NOCASE);
            CREATE UNIQUE INDEX IF NOT EXISTS IX_AspNetUsers_DisplayName
                ON AspNetUsers (DisplayName COLLATE NOCASE);
            CREATE INDEX IF NOT EXISTS IX_AuthTokens_UserId ON AuthTokens (UserId);
            CREATE INDEX IF NOT EXISTS IX_EmailVerificationCodes_Lookup
                ON EmailVerificationCodes (Email, Purpose, CreatedAt DESC);
            CREATE INDEX IF NOT EXISTS IX_TripRecords_UserId ON TripRecords (UserId);
            CREATE UNIQUE INDEX IF NOT EXISTS IX_TripRecords_UserClient
                ON TripRecords (UserId, ClientId);
            CREATE INDEX IF NOT EXISTS IX_TripRecords_UserServerUpdatedAt
                ON TripRecords (UserId, ServerUpdatedAt);
            CREATE INDEX IF NOT EXISTS IX_TripRecords_UserSyncVersion
                ON TripRecords (UserId, SyncVersion);
            CREATE INDEX IF NOT EXISTS IX_TripRecords_UserPublicDashboard
                ON TripRecords (UserId, DeletedAt, DepartureTime DESC, Id DESC);
            CREATE INDEX IF NOT EXISTS IX_TicketPdfDownloads_ExpiresAt
                ON TicketPdfDownloads (ExpiresAt);
            CREATE INDEX IF NOT EXISTS IX_UserAchievements_AchievementId
                ON UserAchievements (AchievementId);
            CREATE INDEX IF NOT EXISTS IX_AdminAuditLogs_CreatedAt
                ON AdminAuditLogs (CreatedAt DESC);
            CREATE INDEX IF NOT EXISTS IX_FinancialContributors_ActiveAmount
                ON FinancialContributors (IsActive, Amount DESC);
            CREATE INDEX IF NOT EXISTS IX_OAuthAuthorizationCodes_ExpiresAt
                ON OAuthAuthorizationCodes (ExpiresAt);
            CREATE INDEX IF NOT EXISTS IX_OAuthAccessTokens_UserClient
                ON OAuthAccessTokens (UserId, ClientId);
            CREATE INDEX IF NOT EXISTS IX_OAuthRefreshTokens_UserClient
                ON OAuthRefreshTokens (UserId, ClientId);
            CREATE INDEX IF NOT EXISTS IX_OAuthConsents_UserId
                ON OAuthConsents (UserId);
            """);
        await SeedFinancialContributorsAsync(connection);
    }

    public async Task CreateTicketPdfDownloadAsync(
        string keyHash,
        string requestJson,
        DateTime expiresAt)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = """
            DELETE FROM TicketPdfDownloads WHERE ExpiresAt <= $now;
            INSERT INTO TicketPdfDownloads (KeyHash, RequestJson, CreatedAt, ExpiresAt)
            VALUES ($keyHash, $requestJson, $createdAt, $expiresAt);
            """;
        command.Parameters.AddWithValue("$now", ToDb(DateTime.Now));
        command.Parameters.AddWithValue("$keyHash", keyHash);
        command.Parameters.AddWithValue("$requestJson", requestJson);
        command.Parameters.AddWithValue("$createdAt", ToDb(DateTime.Now));
        command.Parameters.AddWithValue("$expiresAt", ToDb(expiresAt));
        await command.ExecuteNonQueryAsync();
    }

    public async Task<string?> GetTicketPdfDownloadAsync(string keyHash)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT RequestJson
            FROM TicketPdfDownloads
            WHERE KeyHash = $keyHash AND ExpiresAt > $now
            LIMIT 1;
            """;
        command.Parameters.AddWithValue("$keyHash", keyHash);
        command.Parameters.AddWithValue("$now", ToDb(DateTime.Now));
        return await command.ExecuteScalarAsync() as string;
    }

    public async Task<(AuthResponse? Response, string? Error)> RegisterAsync(RegisterRequest request)
    {
        var email = request.Email.Trim();
        var displayName = request.DisplayName.Trim();
        if (!IsValidEmail(email)) return (null, "请输入有效邮箱");
        if (displayName.Length is < 2 or > 40) return (null, "昵称长度应为 2 至 40 个字符");
        if (request.Password.Length < 8) return (null, "密码至少需要 8 个字符");

        await using var connection = OpenConnection();
        await connection.OpenAsync();
        var userId = Guid.NewGuid().ToString("N");
        await using var command = connection.CreateCommand();
        command.CommandText = """
            INSERT INTO AspNetUsers
                (Id, DisplayName, Email, PasswordHash, ShowEmailOnProfile, CreatedAt)
            VALUES ($id, $name, $email, $hash, 0, $createdAt);
            """;
        command.Parameters.AddWithValue("$id", userId);
        command.Parameters.AddWithValue("$name", displayName);
        command.Parameters.AddWithValue("$email", email);
        command.Parameters.AddWithValue("$hash", IdentityPasswordHasher.HashPassword(request.Password));
        command.Parameters.AddWithValue("$createdAt", ToDb(DateTime.Now));
        try
        {
            await command.ExecuteNonQueryAsync();
        }
        catch (SqliteException exception) when (exception.SqliteErrorCode == 19)
        {
            return (null, "邮箱或昵称已被使用");
        }
        return (await CreateSessionAsync(connection, new UserProfile(
            userId, email, displayName, null, null, false)), null);
    }

    public async Task<AuthResponse?> LoginAsync(LoginRequest request)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT Id, Email, DisplayName, AvatarUrl, Bio, ShowEmailOnProfile, PasswordHash
            FROM AspNetUsers WHERE Email = $email COLLATE NOCASE LIMIT 1;
            """;
        command.Parameters.AddWithValue("$email", request.Email.Trim());
        await using var reader = await command.ExecuteReaderAsync();
        if (!await reader.ReadAsync()) return null;
        var passwordHash = reader.IsDBNull(6) ? null : reader.GetString(6);
        if (!IdentityPasswordHasher.VerifyHashedPassword(passwordHash, request.Password)) return null;
        var profile = ReadProfile(reader);
        await reader.CloseAsync();
        return await CreateSessionAsync(connection, profile);
    }

    public async Task<bool> EmailExistsAsync(string email)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = "SELECT 1 FROM AspNetUsers WHERE Email = $email COLLATE NOCASE LIMIT 1;";
        command.Parameters.AddWithValue("$email", email);
        return await command.ExecuteScalarAsync() is not null;
    }

    public async Task<DateTime?> GetLatestVerificationCreatedAtAsync(string email, string purpose)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT CreatedAt FROM EmailVerificationCodes
            WHERE Email = $email COLLATE NOCASE AND Purpose = $purpose
            ORDER BY CreatedAt DESC LIMIT 1;
            """;
        command.Parameters.AddWithValue("$email", email);
        command.Parameters.AddWithValue("$purpose", purpose);
        var value = await command.ExecuteScalarAsync() as string;
        return value is null ? null : FromDb(value);
    }

    public async Task InsertVerificationCodeAsync(
        string id,
        string email,
        string purpose,
        string codeHash,
        DateTime expiresAt)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = """
            INSERT INTO EmailVerificationCodes
                (Id, Email, Purpose, CodeHash, CreatedAt, ExpiresAt, AttemptCount)
            VALUES ($id, $email, $purpose, $hash, $createdAt, $expiresAt, 0);
            DELETE FROM EmailVerificationCodes
            WHERE CreatedAt < $cleanupBefore;
            """;
        command.Parameters.AddWithValue("$id", id);
        command.Parameters.AddWithValue("$email", email);
        command.Parameters.AddWithValue("$purpose", purpose);
        command.Parameters.AddWithValue("$hash", codeHash);
        command.Parameters.AddWithValue("$createdAt", ToDb(DateTime.Now));
        command.Parameters.AddWithValue("$expiresAt", ToDb(expiresAt));
        command.Parameters.AddWithValue("$cleanupBefore", ToDb(DateTime.Now.AddDays(-1)));
        await command.ExecuteNonQueryAsync();
    }

    public async Task DeleteVerificationCodeAsync(string id)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = "DELETE FROM EmailVerificationCodes WHERE Id = $id;";
        command.Parameters.AddWithValue("$id", id);
        await command.ExecuteNonQueryAsync();
    }

    public async Task<StoredVerificationCode?> GetLatestVerificationCodeAsync(
        string email,
        string purpose)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT Id, CodeHash, ExpiresAt, AttemptCount
            FROM EmailVerificationCodes
            WHERE Email = $email COLLATE NOCASE AND Purpose = $purpose AND ConsumedAt IS NULL
            ORDER BY CreatedAt DESC LIMIT 1;
            """;
        command.Parameters.AddWithValue("$email", email);
        command.Parameters.AddWithValue("$purpose", purpose);
        await using var reader = await command.ExecuteReaderAsync();
        return await reader.ReadAsync()
            ? new StoredVerificationCode(
                reader.GetString(0),
                reader.GetString(1),
                FromDb(reader.GetString(2)),
                reader.GetInt32(3))
            : null;
    }

    public async Task IncrementVerificationAttemptsAsync(string id)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = """
            UPDATE EmailVerificationCodes
            SET AttemptCount = AttemptCount + 1
            WHERE Id = $id AND ConsumedAt IS NULL;
            """;
        command.Parameters.AddWithValue("$id", id);
        await command.ExecuteNonQueryAsync();
    }

    public async Task<bool> ConsumeVerificationCodeAsync(string id)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = """
            UPDATE EmailVerificationCodes
            SET ConsumedAt = $consumedAt
            WHERE Id = $id AND ConsumedAt IS NULL;
            """;
        command.Parameters.AddWithValue("$id", id);
        command.Parameters.AddWithValue("$consumedAt", ToDb(DateTime.Now));
        return await command.ExecuteNonQueryAsync() == 1;
    }

    public async Task<bool> ResetPasswordAsync(string email, string newPassword)
    {
        if (newPassword.Length < 8) return false;
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var transaction = connection.BeginTransaction();
        await using var command = connection.CreateCommand();
        command.Transaction = transaction;
        command.CommandText = """
            UPDATE AspNetUsers SET PasswordHash = $hash
            WHERE Email = $email COLLATE NOCASE;
            """;
        command.Parameters.AddWithValue("$hash", IdentityPasswordHasher.HashPassword(newPassword));
        command.Parameters.AddWithValue("$email", email.Trim());
        var changed = await command.ExecuteNonQueryAsync() == 1;
        if (changed)
        {
            await using var revoke = connection.CreateCommand();
            revoke.Transaction = transaction;
            revoke.CommandText = """
                DELETE FROM AuthTokens
                WHERE UserId = (SELECT Id FROM AspNetUsers WHERE Email = $email COLLATE NOCASE);
                """;
            revoke.Parameters.AddWithValue("$email", email.Trim());
            await revoke.ExecuteNonQueryAsync();
        }
        await transaction.CommitAsync();
        return changed;
    }

    public async Task<string?> ValidateTokenAsync(string token)
    {
        if (token.Length < 32) return null;
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = "SELECT UserId FROM AuthTokens WHERE TokenHash = $hash AND ExpiresAt > $now LIMIT 1;";
        command.Parameters.AddWithValue("$hash", HashToken(token));
        command.Parameters.AddWithValue("$now", ToDb(DateTime.Now));
        return await command.ExecuteScalarAsync() as string;
    }

    public async Task<UserProfile?> GetProfileAsync(string userId)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT Id, Email, DisplayName, AvatarUrl, Bio, ShowEmailOnProfile
            FROM AspNetUsers WHERE Id = $id LIMIT 1;
            """;
        command.Parameters.AddWithValue("$id", userId);
        await using var reader = await command.ExecuteReaderAsync();
        return await reader.ReadAsync() ? ReadProfile(reader) : null;
    }

    public async Task<(UserProfile? Profile, string? Error)> UpdateProfileAsync(
        string userId, UpdateProfileRequest request)
    {
        var name = request.DisplayName.Trim();
        if (name.Length is < 2 or > 40) return (null, "昵称长度应为 2 至 40 个字符");
        if (request.AvatarUrl?.Length > 1000 || request.Bio?.Length > 300)
            return (null, "头像地址或简介过长");
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = """
            UPDATE AspNetUsers SET DisplayName = $name, AvatarUrl = $avatar,
                Bio = $bio, ShowEmailOnProfile = $showEmail WHERE Id = $id;
            """;
        command.Parameters.AddWithValue("$name", name);
        command.Parameters.AddWithValue("$avatar", DbValue(request.AvatarUrl));
        command.Parameters.AddWithValue("$bio", DbValue(request.Bio));
        command.Parameters.AddWithValue("$showEmail", request.ShowEmailOnProfile ? 1 : 0);
        command.Parameters.AddWithValue("$id", userId);
        try
        {
            await command.ExecuteNonQueryAsync();
        }
        catch (SqliteException exception) when (exception.SqliteErrorCode == 19)
        {
            return (null, "该昵称已被使用");
        }
        return (await GetProfileAsync(userId), null);
    }

    public async Task RevokeTokenAsync(string token)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = "DELETE FROM AuthTokens WHERE TokenHash = $hash;";
        command.Parameters.AddWithValue("$hash", HashToken(token));
        await command.ExecuteNonQueryAsync();
    }

    public async Task DeleteAccountAsync(string userId)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await ExecuteAsync(connection, "PRAGMA foreign_keys = ON;");
        await using var command = connection.CreateCommand();
        command.CommandText = "DELETE FROM AspNetUsers WHERE Id = $id;";
        command.Parameters.AddWithValue("$id", userId);
        await command.ExecuteNonQueryAsync();
    }

    public async Task<(IReadOnlyList<SyncTrip> Trips, long ServerVersion)> SyncTripsAsync(
        string userId,
        IReadOnlyList<SyncTrip> incoming,
        DateTime? since,
        long? sinceVersion,
        DateTime serverTime)
    {
        var totalStart = Stopwatch.GetTimestamp();
        var lockStart = Stopwatch.GetTimestamp();
        await _writeLock.WaitAsync();
        var lockMs = ElapsedMs(lockStart);
        long serverVersion;
        bool hasChanges;
        SyncPhaseTimings timings;
        try
        {
            (serverVersion, hasChanges, timings) = await SyncTripsCoreAsync(
                userId,
                incoming,
                serverTime);
        }
        finally
        {
            _writeLock.Release();
        }

        // 响应回读刻意放在锁外：GetTripsAsync 的过滤条件是 "SyncVersion <= $serverVersion"，
        // 并发同步写入的更高版本会被排除，WAL 快照也不会产生撕裂读。
        var readStart = Stopwatch.GetTimestamp();
        await using var readConnection = OpenConnection();
        await readConnection.OpenAsync();
        await ExecuteAsync(readConnection, "PRAGMA busy_timeout = 30000;");
        var trips = await GetTripsAsync(
            readConnection,
            userId,
            since,
            sinceVersion,
            serverTime,
            serverVersion);
        var readMs = ElapsedMs(readStart);

        if (_logger is not null)
        {
            var totalMs = ElapsedMs(totalStart);
            const string line =
                "Trip sync user={UserId} trips={TripCount} changed={Changed} lockMs={LockMs:F1} "
                + "versionMs={VersionMs:F1} upsertMs={UpsertMs:F1} commitMs={CommitMs:F1} "
                + "readMs={ReadMs:F1} totalMs={TotalMs:F1}";
            if (totalMs >= _slowSyncMs)
            {
                _logger.LogInformation(line, userId, incoming.Count, hasChanges, lockMs,
                    timings.VersionMs, timings.UpsertMs, timings.CommitMs, readMs, totalMs);
            }
            else
            {
                _logger.LogDebug(line, userId, incoming.Count, hasChanges, lockMs,
                    timings.VersionMs, timings.UpsertMs, timings.CommitMs, readMs, totalMs);
            }
        }

        return (trips, serverVersion);
    }

    private readonly record struct SyncPhaseTimings(
        double VersionMs,
        double UpsertMs,
        double CommitMs);

    private static double ElapsedMs(long startTimestamp) =>
        Stopwatch.GetElapsedTime(startTimestamp).TotalMilliseconds;

    private async Task<(long ServerVersion, bool HasChanges, SyncPhaseTimings Timings)>
        SyncTripsCoreAsync(
            string userId,
            IReadOnlyList<SyncTrip> incoming,
            DateTime serverTime)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var transaction = await BeginTransactionWithRetryAsync(connection);
        // Deliberately an UPDATE followed by a guarded INSERT rather than a single
        // "INSERT ... ON CONFLICT(UserId, ClientId) DO UPDATE". TripRecords.Id is
        // AUTOINCREMENT, and SQLite allocates the rowid - advancing sqlite_sequence -
        // before it detects the uniqueness conflict, so an upsert burns an Id for
        // every trip the client re-uploads even when the row already exists and
        // nothing changes. "INSERT OR IGNORE" has the same problem; only keeping the
        // INSERT statement from running at all leaves the sequence alone.
        await using var merge = connection.CreateCommand();
        merge.Transaction = (SqliteTransaction)transaction;
        merge.CommandText = """
            UPDATE TripRecords SET
                CreatedAt=$createdAt, TrainNumber=$trainNumber,
                TravelDate=$travelDate, RollingStock=$rollingStock,
                CompanyName=$companyName, FromStation=$fromStation,
                ToStation=$toStation, DepartureTime=$departureTime,
                ArrivalTime=$arrivalTime, MileageKm=$mileage,
                ViaRoutes=$routes, SeatType=$seatType,
                SeatNumber=$seatNumber, Price=$price, Notes=$notes,
                GroupName=$groupName,
                IsRailTrip=$isRail, UpdatedAt=$updatedAt, DeletedAt=$deletedAt,
                ServerUpdatedAt=$serverUpdatedAt, SyncVersion=$syncVersion
            WHERE UserId=$userId AND ClientId=$clientId
              AND julianday($updatedAt) > julianday(UpdatedAt);

            INSERT INTO TripRecords
                (UserId, ClientId, CreatedAt, TrainNumber, TravelDate, RollingStock,
                 CompanyName, FromStation, ToStation, DepartureTime, ArrivalTime,
                 MileageKm, ViaRoutes, SeatType, SeatNumber, Price, Notes,
                 GroupName, IsRailTrip, UpdatedAt, DeletedAt, ServerUpdatedAt,
                 SyncVersion)
            SELECT
                 $userId, $clientId, $createdAt, $trainNumber, $travelDate,
                 $rollingStock, $companyName, $fromStation, $toStation,
                 $departureTime, $arrivalTime, $mileage, $routes, $seatType,
                 $seatNumber, $price, $notes, $groupName, $isRail, $updatedAt,
                 $deletedAt, $serverUpdatedAt, $syncVersion
            WHERE NOT EXISTS (
                SELECT 1 FROM TripRecords
                WHERE UserId=$userId AND ClientId=$clientId
            );
            """;
        AddTripParameters(merge);
        merge.Parameters.Add("$serverUpdatedAt", SqliteType.Text);
        merge.Parameters.Add("$syncVersion", SqliteType.Integer);

        await using var touch = connection.CreateCommand();
        touch.Transaction = (SqliteTransaction)transaction;
        touch.CommandText = """
            UPDATE TripRecords
            SET ServerUpdatedAt = $serverUpdatedAt, SyncVersion = $syncVersion
            WHERE UserId = $userId AND ClientId = $clientId
              AND julianday(UpdatedAt) > julianday($updatedAt);
            """;
        touch.Parameters.Add("$userId", SqliteType.Text);
        touch.Parameters.Add("$clientId", SqliteType.Text);
        touch.Parameters.Add("$serverUpdatedAt", SqliteType.Text);
        touch.Parameters.Add("$syncVersion", SqliteType.Integer);
        touch.Parameters.Add("$updatedAt", SqliteType.Text);

        var validIncoming = incoming
            .Where(trip =>
                !string.IsNullOrWhiteSpace(trip.ClientId) &&
                trip.ClientId.Length <= 100)
            .ToList();
        // 版本分配必须留在锁内，否则并发同步会分配到同一个版本号。
        var versionStart = Stopwatch.GetTimestamp();
        var serverVersion = validIncoming.Count == 0
            ? await GetSyncVersionAsync(connection, userId, (SqliteTransaction)transaction)
            : await AllocateSyncVersionAsync(connection, userId, (SqliteTransaction)transaction);
        var versionMs = ElapsedMs(versionStart);

        var upsertStart = Stopwatch.GetTimestamp();
        var hasChanges = false;
        foreach (var trip in validIncoming)
        {
            SetTripParameters(merge, userId, trip, serverTime, serverVersion);
            var changed = await merge.ExecuteNonQueryAsync() > 0;
            hasChanges |= changed;
            if (changed) continue;

            touch.Parameters["$userId"].Value = userId;
            touch.Parameters["$clientId"].Value = trip.ClientId;
            touch.Parameters["$serverUpdatedAt"].Value = ToDbUtc(serverTime);
            touch.Parameters["$syncVersion"].Value = serverVersion;
            touch.Parameters["$updatedAt"].Value = ToDb(trip.UpdatedAt);
            await touch.ExecuteNonQueryAsync();
        }
        var upsertMs = ElapsedMs(upsertStart);

        var commitStart = Stopwatch.GetTimestamp();
        await transaction.CommitAsync();
        var commitMs = ElapsedMs(commitStart);
        if (hasChanges)
        {
            // 刻意在释放 _writeLock 之前入队：客户端拿到同步响应后会立刻请求成就，
            // 那一刻待处理任务必须已经可见，否则会读到重算前的旧成就。
            EnqueueAchievementRecompute(userId);
        }
        return (serverVersion, hasChanges, new SyncPhaseTimings(versionMs, upsertMs, commitMs));
    }

    public async Task<IReadOnlyList<EntityReviewResponse>> GetEntityReviewsAsync(
        string type,
        string key,
        string? currentUserId = null)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT r.Id,r.EntityType,r.EntityKey,r.ReviewType,r.UserId,
                   u.DisplayName,u.AvatarUrl,r.Rating,r.Comment,r.TripId,
                   r.SecondTripId,r.TransferMinutes,r.RouteFromStation,
                   r.RouteToStation,r.Dish,r.Price,r.CreatedAt,
                   trip.Id,trip.CreatedAt,trip.TrainNumber,trip.RollingStock,
                   trip.CompanyName,trip.FromStation,trip.ToStation,
                   trip.DepartureTime,trip.ArrivalTime,trip.MileageKm,
                   trip.ViaRoutes,trip.SeatType,trip.SeatNumber,trip.Price,
                   trip.Notes,trip.IsRailTrip,
                   secondTrip.Id,secondTrip.CreatedAt,secondTrip.TrainNumber,
                   secondTrip.RollingStock,secondTrip.CompanyName,
                   secondTrip.FromStation,secondTrip.ToStation,
                   secondTrip.DepartureTime,secondTrip.ArrivalTime,
                   secondTrip.MileageKm,secondTrip.ViaRoutes,
                   secondTrip.SeatType,secondTrip.SeatNumber,secondTrip.Price,
                   secondTrip.Notes,secondTrip.IsRailTrip,
                   COALESCE((
                       SELECT SUM(achievement.Experience)
                       FROM UserAchievements achievement
                       WHERE achievement.UserId=r.UserId
                   ), 0),
                   COALESCE((
                       SELECT json_group_array(json_object(
                           'UserId', mention.UserId,
                           'DisplayName', mentionUser.DisplayName,
                           'MentionedName', mention.MentionedName))
                       FROM EntityReviewMentions mention
                       JOIN AspNetUsers mentionUser ON mentionUser.Id=mention.UserId
                       WHERE mention.ReviewId=r.Id
                   ), '[]')
            FROM EntityReviews r
            JOIN AspNetUsers u ON u.Id=r.UserId
            LEFT JOIN TripRecords trip ON trip.Id=r.TripId
                AND trip.UserId=r.UserId AND trip.DeletedAt IS NULL
            LEFT JOIN TripRecords secondTrip ON secondTrip.Id=r.SecondTripId
                AND secondTrip.UserId=r.UserId AND secondTrip.DeletedAt IS NULL
            WHERE r.EntityType=$type AND r.EntityKey=$key
            ORDER BY r.CreatedAt DESC;
            """;
        command.Parameters.AddWithValue("$type", type);
        command.Parameters.AddWithValue("$key", key);
        var result = new List<EntityReviewResponse>();
        await using (var reader = await command.ExecuteReaderAsync())
        {
            while (await reader.ReadAsync())
                result.Add(new EntityReviewResponse(
                    reader.GetInt64(0),
                    reader.GetString(1),
                    reader.GetString(2),
                    reader.GetString(3),
                    reader.GetString(4),
                    reader.GetString(5),
                    NullableString(reader, 6),
                    reader.GetInt32(7),
                    reader.GetString(8),
                    reader.IsDBNull(9) ? null : reader.GetInt64(9),
                    reader.IsDBNull(10) ? null : reader.GetInt64(10),
                    reader.IsDBNull(11) ? null : reader.GetInt32(11),
                    NullableString(reader, 12),
                    NullableString(reader, 13),
                    NullableString(reader, 14),
                    reader.IsDBNull(15) ? null : Convert.ToDecimal(reader.GetValue(15)),
                    DateTime.Parse(reader.GetString(16)),
                    ReadPublicTrip(reader, 17),
                    ReadPublicTrip(reader, 33),
                    [],
                    Convert.ToInt32(reader.GetInt64(49)),
                    ReadReviewMentions(reader)));
        }
        var reactions = await GetEntityReviewReactionSummariesAsync(
            connection,
            type,
            key,
            currentUserId);
        return result
            .Select(review => review with
            {
                Reactions = reactions.GetValueOrDefault(review.Id, []),
            })
            .ToList();
    }

    public async Task<IReadOnlyList<EntityReviewResponse>> GetTripReviewsAsync(
        long ticketId,
        string? currentUserId = null)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT r.Id,r.EntityType,r.EntityKey,r.ReviewType,r.UserId,
                   u.DisplayName,u.AvatarUrl,r.Rating,r.Comment,r.TripId,
                   r.SecondTripId,r.TransferMinutes,r.RouteFromStation,
                   r.RouteToStation,r.Dish,r.Price,r.CreatedAt,
                   trip.Id,trip.CreatedAt,trip.TrainNumber,trip.RollingStock,
                   trip.CompanyName,trip.FromStation,trip.ToStation,
                   trip.DepartureTime,trip.ArrivalTime,trip.MileageKm,
                   trip.ViaRoutes,trip.SeatType,trip.SeatNumber,trip.Price,
                   trip.Notes,trip.IsRailTrip,
                   secondTrip.Id,secondTrip.CreatedAt,secondTrip.TrainNumber,
                   secondTrip.RollingStock,secondTrip.CompanyName,
                   secondTrip.FromStation,secondTrip.ToStation,
                   secondTrip.DepartureTime,secondTrip.ArrivalTime,
                   secondTrip.MileageKm,secondTrip.ViaRoutes,
                   secondTrip.SeatType,secondTrip.SeatNumber,secondTrip.Price,
                   secondTrip.Notes,secondTrip.IsRailTrip,
                   COALESCE((
                       SELECT SUM(achievement.Experience)
                       FROM UserAchievements achievement
                       WHERE achievement.UserId=r.UserId
                   ), 0),
                   COALESCE((
                       SELECT json_group_array(json_object(
                           'UserId', mention.UserId,
                           'DisplayName', mentionUser.DisplayName,
                           'MentionedName', mention.MentionedName))
                       FROM EntityReviewMentions mention
                       JOIN AspNetUsers mentionUser ON mentionUser.Id=mention.UserId
                       WHERE mention.ReviewId=r.Id
                   ), '[]')
            FROM TripRecords reviewedTrip
            JOIN EntityReviews r
                ON r.UserId=reviewedTrip.UserId
               AND (r.TripId=reviewedTrip.Id OR r.SecondTripId=reviewedTrip.Id)
            JOIN AspNetUsers u ON u.Id=r.UserId
            LEFT JOIN TripRecords trip ON trip.Id=r.TripId
                AND trip.UserId=r.UserId AND trip.DeletedAt IS NULL
            LEFT JOIN TripRecords secondTrip ON secondTrip.Id=r.SecondTripId
                AND secondTrip.UserId=r.UserId AND secondTrip.DeletedAt IS NULL
            WHERE reviewedTrip.Id=$ticketId
              AND reviewedTrip.DeletedAt IS NULL
              AND reviewedTrip.IsRailTrip=1
            ORDER BY r.CreatedAt DESC;
            """;
        command.Parameters.AddWithValue("$ticketId", ticketId);
        var result = new List<EntityReviewResponse>();
        await using (var reader = await command.ExecuteReaderAsync())
        {
            while (await reader.ReadAsync())
                result.Add(new EntityReviewResponse(
                    reader.GetInt64(0),
                    reader.GetString(1),
                    reader.GetString(2),
                    reader.GetString(3),
                    reader.GetString(4),
                    reader.GetString(5),
                    NullableString(reader, 6),
                    reader.GetInt32(7),
                    reader.GetString(8),
                    reader.IsDBNull(9) ? null : reader.GetInt64(9),
                    reader.IsDBNull(10) ? null : reader.GetInt64(10),
                    reader.IsDBNull(11) ? null : reader.GetInt32(11),
                    NullableString(reader, 12),
                    NullableString(reader, 13),
                    NullableString(reader, 14),
                    reader.IsDBNull(15) ? null : Convert.ToDecimal(reader.GetValue(15)),
                    DateTime.Parse(reader.GetString(16)),
                    ReadPublicTrip(reader, 17),
                    ReadPublicTrip(reader, 33),
                    [],
                    Convert.ToInt32(reader.GetInt64(49)),
                    ReadReviewMentions(reader)));
        }
        var reactions = await GetTripReviewReactionSummariesAsync(
            connection,
            ticketId,
            currentUserId);
        return result
            .Select(review => review with
            {
                Reactions = reactions.GetValueOrDefault(review.Id, []),
            })
            .ToList();
    }

    public async Task<IReadOnlyList<EntityReviewResponse>?> GetTravelGuideReviewsAsync(
        long ticketId,
        string currentUserId)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();

        await using var tripCommand = connection.CreateCommand();
        tripCommand.CommandText = """
            SELECT TrainNumber, RollingStock, CompanyName, FromStation,
                   ToStation, ViaRoutes
            FROM TripRecords
            WHERE Id=$ticketId AND UserId=$userId
              AND DeletedAt IS NULL AND IsRailTrip=1;
            """;
        tripCommand.Parameters.AddWithValue("$ticketId", ticketId);
        tripCommand.Parameters.AddWithValue("$userId", currentUserId);
        string trainNumber;
        string rollingStock;
        string companyName;
        string fromStation;
        string toStation;
        IReadOnlyList<TripRouteSegment> targetRouteSegments;
        await using (var reader = await tripCommand.ExecuteReaderAsync())
        {
            if (!await reader.ReadAsync()) return null;
            trainNumber = reader.GetString(0).Trim();
            rollingStock = NullableString(reader, 1)?.Trim() ?? string.Empty;
            companyName = NullableString(reader, 2)?.Trim() ?? string.Empty;
            fromStation = reader.GetString(3).Trim();
            toStation = reader.GetString(4).Trim();
            targetRouteSegments = ParseRouteSegments(reader.GetString(5));
        }

        return await FindTravelGuideReviewsAsync(
            connection,
            currentUserId,
            trainNumber,
            rollingStock,
            companyName,
            fromStation,
            toStation,
            targetRouteSegments);
    }

    /// <summary>
    /// 按行程要素匹配出行指南。发现页的车次还没落库行程，用与
    /// <see cref="GetTravelGuideReviewsAsync"/> 相同的规则按要素查询。
    /// </summary>
    public async Task<IReadOnlyList<EntityReviewResponse>> GetTravelGuideReviewsForElementsAsync(
        TravelGuideQueryRequest request,
        string currentUserId)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        var targetRouteSegments = (request.ViaRoutes ?? [])
            .Select(segment => new TripRouteSegment(
                segment.RouteName?.Trim() ?? string.Empty,
                segment.FromStation?.Trim() ?? string.Empty,
                segment.ToStation?.Trim() ?? string.Empty))
            .Where(segment => segment.RouteName.Length > 0)
            .ToList();
        return await FindTravelGuideReviewsAsync(
            connection,
            currentUserId,
            request.TrainNumber?.Trim() ?? string.Empty,
            request.RollingStock?.Trim() ?? string.Empty,
            request.CompanyName?.Trim() ?? string.Empty,
            request.FromStation?.Trim() ?? string.Empty,
            request.ToStation?.Trim() ?? string.Empty,
            targetRouteSegments);
    }

    private async Task<IReadOnlyList<EntityReviewResponse>> FindTravelGuideReviewsAsync(
        SqliteConnection connection,
        string currentUserId,
        string trainNumber,
        string rollingStock,
        string companyName,
        string fromStation,
        string toStation,
        IReadOnlyList<TripRouteSegment> targetRouteSegments)
    {
        var criteria = new List<(string Type, IReadOnlyList<string> Keys)>();
        AddReviewCriteria(criteria, "station", [fromStation, toStation]);
        AddReviewCriteria(criteria, "company", [companyName]);
        AddReviewCriteria(criteria, "train", [trainNumber]);
        AddReviewCriteria(
            criteria,
            "rollingStock",
            TrainModelParser.ParseTrainString(rollingStock)
                .Select(model => model.StatisticsCode));
        AddReviewCriteria(
            criteria,
            "route",
            targetRouteSegments.Select(segment => segment.RouteName));
        if (criteria.Count == 0) return [];

        await using var command = connection.CreateCommand();
        var clauses = new List<string>();
        var parameters = new List<(string Name, string Value)>();
        for (var criteriaIndex = 0; criteriaIndex < criteria.Count; criteriaIndex++)
        {
            var (type, keys) = criteria[criteriaIndex];
            var typeParameter = $"$type{criteriaIndex}";
            var valueParameters = new List<string>();
            for (var keyIndex = 0; keyIndex < keys.Count; keyIndex++)
            {
                var parameter = $"$key{criteriaIndex}_{keyIndex}";
                valueParameters.Add(parameter);
                parameters.Add((parameter, keys[keyIndex]));
            }
            clauses.Add(
                $"(lower(r.EntityType)={typeParameter} AND " +
                $"r.EntityKey COLLATE NOCASE IN ({string.Join(",", valueParameters)}))");
            command.Parameters.AddWithValue(typeParameter, type.ToLowerInvariant());
        }
        foreach (var (name, value) in parameters)
            command.Parameters.AddWithValue(name, value);
        command.Parameters.AddWithValue("$currentUserId", currentUserId);
        command.CommandText = $"""
            SELECT r.Id,r.EntityType,r.EntityKey,r.ReviewType,r.UserId,
                   u.DisplayName,u.AvatarUrl,r.Rating,r.Comment,r.TripId,
                   r.SecondTripId,r.TransferMinutes,r.RouteFromStation,
                   r.RouteToStation,r.Dish,r.Price,r.CreatedAt,
                   trip.Id,trip.CreatedAt,trip.TrainNumber,trip.RollingStock,
                   trip.CompanyName,trip.FromStation,trip.ToStation,
                   trip.DepartureTime,trip.ArrivalTime,trip.MileageKm,
                   trip.ViaRoutes,trip.SeatType,trip.SeatNumber,trip.Price,
                   trip.Notes,trip.IsRailTrip,
                   secondTrip.Id,secondTrip.CreatedAt,secondTrip.TrainNumber,
                   secondTrip.RollingStock,secondTrip.CompanyName,
                   secondTrip.FromStation,secondTrip.ToStation,
                   secondTrip.DepartureTime,secondTrip.ArrivalTime,
                   secondTrip.MileageKm,secondTrip.ViaRoutes,
                   secondTrip.SeatType,secondTrip.SeatNumber,secondTrip.Price,
                   secondTrip.Notes,secondTrip.IsRailTrip,
                   COALESCE((
                       SELECT SUM(achievement.Experience)
                       FROM UserAchievements achievement
                       WHERE achievement.UserId=r.UserId
                   ), 0),
                   COALESCE((
                       SELECT json_group_array(json_object(
                           'UserId', mention.UserId,
                           'DisplayName', mentionUser.DisplayName,
                           'MentionedName', mention.MentionedName))
                       FROM EntityReviewMentions mention
                       JOIN AspNetUsers mentionUser ON mentionUser.Id=mention.UserId
                       WHERE mention.ReviewId=r.Id
                   ), '[]')
            FROM EntityReviews r
            JOIN AspNetUsers u ON u.Id=r.UserId
            LEFT JOIN TripRecords trip ON trip.Id=r.TripId
                AND trip.UserId=r.UserId AND trip.DeletedAt IS NULL
            LEFT JOIN TripRecords secondTrip ON secondTrip.Id=r.SecondTripId
                AND secondTrip.UserId=r.UserId AND secondTrip.DeletedAt IS NULL
            WHERE r.UserId <> $currentUserId
              AND ({string.Join(" OR ", clauses)})
            ORDER BY r.CreatedAt DESC, r.Id DESC;
            """;

        var candidates = new List<EntityReviewResponse>();
        await using (var reader = await command.ExecuteReaderAsync())
        {
            while (await reader.ReadAsync())
                candidates.Add(ReadEntityReview(reader));
        }

        var routeStations = GetRouteStationIndexes();
        var result = candidates
            .Where(review =>
                !review.EntityType.Equals("route", StringComparison.OrdinalIgnoreCase) ||
                IsRelevantRouteReview(review, targetRouteSegments, routeStations))
            .ToList();
        if (result.Count == 0) return result;

        var reactions = await GetReviewReactionSummariesAsync(
            connection,
            result.Select(review => review.Id).ToList(),
            currentUserId);
        return result
            .Select(review => review with
            {
                Reactions = reactions.GetValueOrDefault(review.Id, []),
            })
            .ToList();
    }

    /// <summary>
    /// 首页「出行指南」的无 mode 混排：前几条取全站热门，其余用「与我相关」
    /// 的排序补齐。两种排序都走 <see cref="GetTravelGuideFeedAsync"/>，与带
    /// mode 的分页接口共用同一套取数与排序。老客户端仍在调用。
    /// </summary>
    public async Task<IReadOnlyList<EntityReviewResponse>> GetHomeTravelGuideReviewsAsync(
        string currentUserId)
    {
        var result = (await GetTravelGuideFeedAsync(
            currentUserId,
            "hot",
            0,
            HomeTravelGuideHotLimit)).ToList();
        if (result.Count >= HomeTravelGuideLimit) return result;

        var includedIds = result.Select(review => review.Id).ToHashSet();
        var related = await GetTravelGuideFeedAsync(
            currentUserId,
            "related",
            0,
            HomeTravelGuideLimit);
        foreach (var review in related)
        {
            if (result.Count >= HomeTravelGuideLimit) break;
            if (includedIds.Add(review.Id)) result.Add(review);
        }
        return result;
    }

    /// <summary>
    /// 「出行指南」拆开排序方式后的分页取数：热门按反应数的时间衰减分排序；
    /// 最新按发表时间倒序；与我相关以「实体覆盖了我多大比例的行程」衡量特异性，
    /// 车站/车次/单位的类型权重略高，车型和线路较低；再按我最近乘坐时间、
    /// 评价新鲜度和多样性惩罚排序。
    /// 返回条数少于 <paramref name="limit"/> 就表示没有下一页。
    /// </summary>
    public async Task<IReadOnlyList<EntityReviewResponse>> GetTravelGuideFeedAsync(
        string currentUserId,
        string mode,
        int offset,
        int limit)
    {
        offset = Math.Max(0, offset);
        limit = Math.Clamp(limit, 1, TravelGuideMaxPageSize);

        await using var connection = OpenConnection();
        await connection.OpenAsync();

        if (string.Equals(mode, "latest", StringComparison.OrdinalIgnoreCase))
        {
            return await GetLatestEntityReviewsAsync(
                connection,
                currentUserId,
                limit,
                offset);
        }

        if (!string.Equals(mode, "related", StringComparison.OrdinalIgnoreCase))
        {
            return await GetPopularEntityReviewsAsync(
                connection,
                currentUserId,
                limit,
                offset);
        }

        // 相关段按「我的实体画像」整体打分：车站/车次/承运单位优先，车型最低，
        // 再按实体使用次数、我最近乘坐时间、评价新鲜度调整，并对同实体/同作者/
        // 同类型做多样性惩罚。只算到 offset+limit 条，前缀与完整排序一致。
        var candidates = await GetRelatedReviewCandidatesAsync(connection, currentUserId);
        if (candidates.Count == 0 || offset >= candidates.Count) return [];
        var take = (int)Math.Min((long)offset + limit, candidates.Count);
        var ranked = RankRelatedReviewCandidates(candidates, take);
        if (offset >= ranked.Count) return [];
        var page = ranked.Skip(offset).Take(limit).ToList();
        var reactions = await GetReviewReactionSummariesAsync(
            connection,
            page.Select(review => review.Id).ToList(),
            currentUserId);
        return page
            .Select(review => review with
            {
                Reactions = reactions.GetValueOrDefault(review.Id, []),
            })
            .ToList();
    }

    /// <summary>当前用户自己发表的评价，最新在前。「我的评价」页面的数据源。</summary>
    public async Task<IReadOnlyList<EntityReviewResponse>> GetUserEntityReviewsAsync(
        string currentUserId,
        int offset,
        int limit)
    {
        offset = Math.Max(0, offset);
        limit = Math.Clamp(limit, 1, TravelGuideMaxPageSize);

        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = $"""
            SELECT r.Id,r.EntityType,r.EntityKey,r.ReviewType,r.UserId,
                   u.DisplayName,u.AvatarUrl,r.Rating,r.Comment,r.TripId,
                   r.SecondTripId,r.TransferMinutes,r.RouteFromStation,
                   r.RouteToStation,r.Dish,r.Price,r.CreatedAt,
                   trip.Id,trip.CreatedAt,trip.TrainNumber,trip.RollingStock,
                   trip.CompanyName,trip.FromStation,trip.ToStation,
                   trip.DepartureTime,trip.ArrivalTime,trip.MileageKm,
                   trip.ViaRoutes,trip.SeatType,trip.SeatNumber,trip.Price,
                   trip.Notes,trip.IsRailTrip,
                   secondTrip.Id,secondTrip.CreatedAt,secondTrip.TrainNumber,
                   secondTrip.RollingStock,secondTrip.CompanyName,
                   secondTrip.FromStation,secondTrip.ToStation,
                   secondTrip.DepartureTime,secondTrip.ArrivalTime,
                   secondTrip.MileageKm,secondTrip.ViaRoutes,
                   secondTrip.SeatType,secondTrip.SeatNumber,secondTrip.Price,
                   secondTrip.Notes,secondTrip.IsRailTrip,
                   COALESCE((
                       SELECT SUM(achievement.Experience)
                       FROM UserAchievements achievement
                       WHERE achievement.UserId=r.UserId
                   ), 0),
                   COALESCE((
                       SELECT json_group_array(json_object(
                           'UserId', mention.UserId,
                           'DisplayName', mentionUser.DisplayName,
                           'MentionedName', mention.MentionedName))
                       FROM EntityReviewMentions mention
                       JOIN AspNetUsers mentionUser ON mentionUser.Id=mention.UserId
                       WHERE mention.ReviewId=r.Id
                   ), '[]')
            FROM EntityReviews r
            JOIN AspNetUsers u ON u.Id=r.UserId
            LEFT JOIN TripRecords trip ON trip.Id=r.TripId
                AND trip.UserId=r.UserId AND trip.DeletedAt IS NULL
            LEFT JOIN TripRecords secondTrip ON secondTrip.Id=r.SecondTripId
                AND secondTrip.UserId=r.UserId AND secondTrip.DeletedAt IS NULL
            WHERE r.UserId=$currentUserId
            ORDER BY r.CreatedAt DESC, r.Id DESC
            LIMIT $limit OFFSET $offset;
            """;
        command.Parameters.AddWithValue("$currentUserId", currentUserId);
        command.Parameters.AddWithValue("$limit", limit);
        command.Parameters.AddWithValue("$offset", offset);
        var result = new List<EntityReviewResponse>();
        await using (var reader = await command.ExecuteReaderAsync())
        {
            while (await reader.ReadAsync())
                result.Add(ReadEntityReview(reader));
        }
        var reactions = await GetReviewReactionSummariesAsync(
            connection,
            result.Select(review => review.Id).ToList(),
            currentUserId);
        return result
            .Select(review => review with
            {
                Reactions = reactions.GetValueOrDefault(review.Id, []),
            })
            .ToList();
    }

    /// <summary>「最新」排序的取数：按发表时间倒序分页，包含自己的评价。</summary>
    private static async Task<IReadOnlyList<EntityReviewResponse>> GetLatestEntityReviewsAsync(
        SqliteConnection connection,
        string currentUserId,
        int limit,
        int offset)
    {
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT Id
            FROM EntityReviews
            ORDER BY CreatedAt DESC, Id DESC
            LIMIT $limit OFFSET $offset;
            """;
        command.Parameters.AddWithValue("$limit", limit);
        command.Parameters.AddWithValue("$offset", offset);
        var pageIds = new List<long>();
        await using (var reader = await command.ExecuteReaderAsync())
        {
            while (await reader.ReadAsync())
                pageIds.Add(reader.GetInt64(0));
        }
        if (pageIds.Count == 0) return [];

        var fetched = await QueryEntityReviewsByIdsAsync(connection, pageIds);
        var byId = fetched.ToDictionary(review => review.Id);
        var result = pageIds
            .Where(byId.ContainsKey)
            .Select(id => byId[id])
            .ToList();
        var reactions = await GetReviewReactionSummariesAsync(
            connection,
            result.Select(review => review.Id).ToList(),
            currentUserId);
        return result
            .Select(review => review with
            {
                Reactions = reactions.GetValueOrDefault(review.Id, []),
            })
            .ToList();
    }

    /// <summary>
    /// 「全站热门」排序的取数。这里不排除当前用户自己的评价——首页也要能看到自己
    /// 被推到前面的条目；<paramref name="currentUserId"/> 只用于给反应数标注「我点过」。
    /// 排序结果与当前用户无关，因此缓存整份 ID 顺序；反应标注每次现查。
    /// </summary>
    private async Task<IReadOnlyList<EntityReviewResponse>> GetPopularEntityReviewsAsync(
        SqliteConnection connection,
        string currentUserId,
        int limit,
        int offset = 0)
    {
        var order = await GetPopularReviewOrderAsync(connection);
        if (offset >= order.Length) return [];

        var pageIds = order.Skip(offset).Take(limit).ToList();
        var fetched = await QueryEntityReviewsByIdsAsync(connection, pageIds);
        var byId = fetched.ToDictionary(review => review.Id);
        // 详情查询的结果集不保证顺序（且可能因并发删除少一两条），按缓存的 ID 顺序重排。
        var result = pageIds
            .Where(byId.ContainsKey)
            .Select(id => byId[id])
            .ToList();

        var reactions = await GetReviewReactionSummariesAsync(
            connection,
            result.Select(review => review.Id).ToList(),
            currentUserId);
        return result
            .Select(review => review with
            {
                Reactions = reactions.GetValueOrDefault(review.Id, []),
            })
            .ToList();
    }

    private async Task<long[]> GetPopularReviewOrderAsync(SqliteConnection connection)
    {
        if (_cache.TryGetValue(HomeTravelGuideHotOrderCacheKey, out long[]? cached) && cached is not null)
            return cached;

        var order = await QueryPopularReviewOrderAsync(connection);
        _cache.Set(
            HomeTravelGuideHotOrderCacheKey,
            order,
            TimeSpan.FromSeconds(HomeTravelGuideHotCacheSeconds));
        return order;
    }

    /// <summary>
    /// 计算全站热门的完整 ID 顺序。分数由三部分组成：
    /// 逐条回应的时间衰减和、零回应冷启动后的篇幅分，以及质量感知的作者/实体降权。
    /// 返回整份顺序而不是分页结果，保证同一缓存窗口内翻页不会因为时间推进而错位。
    /// </summary>
    private static async Task<long[]> QueryPopularReviewOrderAsync(SqliteConnection connection)
    {
        await using var command = connection.CreateCommand();
        command.CommandText = """
            WITH params AS (
                SELECT julianday($now) AS now
            ),
            reaction_agg AS (
                SELECT reaction.ReviewId,
                       COUNT(*) AS reaction_count,
                       SUM(POW(
                           0.5,
                           MAX(0.0, params.now - julianday(reaction.CreatedAt))
                               / $reactionHalfLifeDays
                       )) AS reaction_decay
                FROM EntityReviewReactions reaction
                CROSS JOIN params
                GROUP BY reaction.ReviewId
            ),
            scored AS (
                SELECT r.Id,
                       r.UserId,
                       r.EntityType,
                       r.EntityKey,
                       r.CreatedAt,
                       LENGTH(TRIM(r.Comment)) AS comment_length,
                       COALESCE(agg.reaction_count, 0) AS reaction_count,
                       COALESCE(agg.reaction_decay, 0.0) AS reaction_decay,
                       POW(
                           0.5,
                           MAX(0.0, params.now - julianday(r.CreatedAt))
                               / $contentHalfLifeDays
                       ) AS fresh_decay
                FROM EntityReviews r
                CROSS JOIN params
                LEFT JOIN reaction_agg agg ON agg.ReviewId = r.Id
            ),
            base AS (
                SELECT *,
                       (
                           $reactionWeight * LN(1.0 + reaction_decay)
                               / LN(1.0 + $reactionRef)
                           + $charWeight * MIN(1.0, comment_length * 1.0 / $charRef)
                               * (CASE WHEN reaction_count = 0
                                       THEN $coldStartFactor ELSE 1.0 END)
                               * fresh_decay
                       ) / ($reactionWeight + $charWeight) AS base_score
                FROM scored
            ),
            ranked AS (
                SELECT *,
                       ROW_NUMBER() OVER (
                           PARTITION BY UserId
                           ORDER BY base_score DESC, Id DESC
                       ) AS author_rank,
                       ROW_NUMBER() OVER (
                           PARTITION BY EntityType, EntityKey
                           ORDER BY base_score DESC, Id DESC
                       ) AS entity_rank
                FROM base
            )
            SELECT Id
            FROM ranked
            ORDER BY base_score * (
                    (CASE
                        WHEN base_score >= $qualityRef THEN 1.0
                        ELSE base_score / $qualityRef
                             + (1.0 - base_score / $qualityRef)
                                 * POW($authorPenalty, author_rank - 1)
                    END)
                    * POW(
                        $authorCapPenalty,
                        CASE WHEN author_rank > $authorCap
                             THEN author_rank - $authorCap ELSE 0 END
                    )
                    * POW($entityPenalty, entity_rank - 1)
                ) DESC,
                CreatedAt DESC,
                Id DESC;
            """;
        command.Parameters.AddWithValue("$now", DateTime.UtcNow.ToString("O"));
        command.Parameters.AddWithValue(
            "$reactionHalfLifeDays",
            (double)HomeTravelGuideHotReactionHalfLifeDays);
        command.Parameters.AddWithValue(
            "$contentHalfLifeDays",
            (double)HomeTravelGuideHotContentHalfLifeDays);
        command.Parameters.AddWithValue("$reactionRef", (double)HomeTravelGuideHotReactionRef);
        command.Parameters.AddWithValue("$charRef", (double)HomeTravelGuideHotCharRef);
        command.Parameters.AddWithValue(
            "$reactionWeight",
            (double)HomeTravelGuideHotReactionWeight);
        command.Parameters.AddWithValue("$charWeight", (double)HomeTravelGuideHotCharWeight);
        command.Parameters.AddWithValue(
            "$coldStartFactor",
            HomeTravelGuideHotColdStartFactor);
        command.Parameters.AddWithValue("$qualityRef", HomeTravelGuideHotQualityRef);
        command.Parameters.AddWithValue("$authorPenalty", HomeTravelGuideHotAuthorPenalty);
        command.Parameters.AddWithValue(
            "$authorCap",
            (double)HomeTravelGuideHotAuthorSoftCap);
        command.Parameters.AddWithValue(
            "$authorCapPenalty",
            HomeTravelGuideHotAuthorSoftCapPenalty);
        command.Parameters.AddWithValue("$entityPenalty", HomeTravelGuideHotEntityPenalty);

        var order = new List<long>();
        await using var reader = await command.ExecuteReaderAsync();
        while (await reader.ReadAsync())
            order.Add(reader.GetInt64(0));
        return order.ToArray();
    }

    private static async Task<List<EntityReviewResponse>> QueryEntityReviewsByIdsAsync(
        SqliteConnection connection,
        IReadOnlyList<long> reviewIds)
    {
        if (reviewIds.Count == 0) return [];

        await using var command = connection.CreateCommand();
        var parameters = reviewIds
            .Select((_, index) => $"$review{index}")
            .ToList();
        command.CommandText = $"""
            SELECT r.Id,r.EntityType,r.EntityKey,r.ReviewType,r.UserId,
                   u.DisplayName,u.AvatarUrl,r.Rating,r.Comment,r.TripId,
                   r.SecondTripId,r.TransferMinutes,r.RouteFromStation,
                   r.RouteToStation,r.Dish,r.Price,r.CreatedAt,
                   trip.Id,trip.CreatedAt,trip.TrainNumber,trip.RollingStock,
                   trip.CompanyName,trip.FromStation,trip.ToStation,
                   trip.DepartureTime,trip.ArrivalTime,trip.MileageKm,
                   trip.ViaRoutes,trip.SeatType,trip.SeatNumber,trip.Price,
                   trip.Notes,trip.IsRailTrip,
                   secondTrip.Id,secondTrip.CreatedAt,secondTrip.TrainNumber,
                   secondTrip.RollingStock,secondTrip.CompanyName,
                   secondTrip.FromStation,secondTrip.ToStation,
                   secondTrip.DepartureTime,secondTrip.ArrivalTime,
                   secondTrip.MileageKm,secondTrip.ViaRoutes,
                   secondTrip.SeatType,secondTrip.SeatNumber,secondTrip.Price,
                   secondTrip.Notes,secondTrip.IsRailTrip,
                   COALESCE((
                       SELECT SUM(achievement.Experience)
                       FROM UserAchievements achievement
                       WHERE achievement.UserId=r.UserId
                   ), 0),
                   COALESCE((
                       SELECT json_group_array(json_object(
                           'UserId', mention.UserId,
                           'DisplayName', mentionUser.DisplayName,
                           'MentionedName', mention.MentionedName))
                       FROM EntityReviewMentions mention
                       JOIN AspNetUsers mentionUser ON mentionUser.Id=mention.UserId
                       WHERE mention.ReviewId=r.Id
                   ), '[]')
            FROM EntityReviews r
            JOIN AspNetUsers u ON u.Id=r.UserId
            LEFT JOIN TripRecords trip ON trip.Id=r.TripId
                AND trip.UserId=r.UserId AND trip.DeletedAt IS NULL
            LEFT JOIN TripRecords secondTrip ON secondTrip.Id=r.SecondTripId
                AND secondTrip.UserId=r.UserId AND secondTrip.DeletedAt IS NULL
            WHERE r.Id IN ({string.Join(",", parameters)});
            """;
        for (var index = 0; index < reviewIds.Count; index++)
            command.Parameters.AddWithValue(parameters[index], reviewIds[index]);

        var result = new List<EntityReviewResponse>();
        await using (var reader = await command.ExecuteReaderAsync())
        {
            while (await reader.ReadAsync())
                result.Add(ReadEntityReview(reader));
        }
        return result;
    }

    private static EntityReviewResponse ReadEntityReview(SqliteDataReader reader) => new(
        reader.GetInt64(0),
        reader.GetString(1),
        reader.GetString(2),
        reader.GetString(3),
        reader.GetString(4),
        reader.GetString(5),
        NullableString(reader, 6),
        reader.GetInt32(7),
        reader.GetString(8),
        reader.IsDBNull(9) ? null : reader.GetInt64(9),
        reader.IsDBNull(10) ? null : reader.GetInt64(10),
        reader.IsDBNull(11) ? null : reader.GetInt32(11),
        NullableString(reader, 12),
        NullableString(reader, 13),
        NullableString(reader, 14),
        reader.IsDBNull(15) ? null : Convert.ToDecimal(reader.GetValue(15)),
        DateTime.Parse(reader.GetString(16)),
        ReadPublicTrip(reader, 17),
        ReadPublicTrip(reader, 33),
        [],
        Convert.ToInt32(reader.GetInt64(49)),
        ReadReviewMentions(reader));

    private static IReadOnlyList<EntityReviewMention> ReadReviewMentions(
        SqliteDataReader reader) =>
        reader.IsDBNull(50)
            ? []
            : JsonSerializer.Deserialize<List<EntityReviewMention>>(
                reader.GetString(50)) ?? [];

    private static void AddReviewCriteria(
        ICollection<(string Type, IReadOnlyList<string> Keys)> criteria,
        string type,
        IEnumerable<string> source)
    {
        var keys = source
            .Select(value => value.Trim())
            .Where(value => value.Length > 0)
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToList();
        if (keys.Count > 0) criteria.Add((type, keys));
    }

    private static async Task<Dictionary<long, IReadOnlyList<EntityReviewReactionSummary>>> GetReviewReactionSummariesAsync(
        SqliteConnection connection,
        IReadOnlyList<long> reviewIds,
        string currentUserId)
    {
        if (reviewIds.Count == 0)
            return new Dictionary<long, IReadOnlyList<EntityReviewReactionSummary>>();
        await using var command = connection.CreateCommand();
        var parameters = reviewIds
            .Select((_, index) => $"$review{index}")
            .ToList();
        command.CommandText = $"""
            SELECT reaction.ReviewId, reaction.Emoji, COUNT(*),
                   MAX(CASE WHEN reaction.UserId=$userId THEN 1 ELSE 0 END)
            FROM EntityReviewReactions reaction
            WHERE reaction.ReviewId IN ({string.Join(",", parameters)})
            GROUP BY reaction.ReviewId, reaction.Emoji
            ORDER BY reaction.ReviewId,
                     COUNT(*) DESC,
                     reaction.Emoji;
            """;
        for (var index = 0; index < reviewIds.Count; index++)
            command.Parameters.AddWithValue(parameters[index], reviewIds[index]);
        command.Parameters.AddWithValue("$userId", currentUserId);
        var grouped = new Dictionary<long, List<EntityReviewReactionSummary>>();
        await using var reader = await command.ExecuteReaderAsync();
        while (await reader.ReadAsync())
        {
            var reviewId = reader.GetInt64(0);
            if (!grouped.TryGetValue(reviewId, out var summaries))
            {
                summaries = [];
                grouped[reviewId] = summaries;
            }
            summaries.Add(new EntityReviewReactionSummary(
                reader.GetString(1),
                Convert.ToInt32(reader.GetInt64(2)),
                reader.GetInt64(3) == 1));
        }
        return grouped.ToDictionary(
            pair => pair.Key,
            pair => (IReadOnlyList<EntityReviewReactionSummary>)pair.Value);
    }

    private IReadOnlyDictionary<string, IReadOnlyDictionary<string, int>> GetRouteStationIndexes()
    {
        const string cacheKey = "route-station-indexes";
        if (_cache.TryGetValue(
            cacheKey,
            out IReadOnlyDictionary<string, IReadOnlyDictionary<string, int>>? cached))
            return cached!;

        var result = new Dictionary<string, Dictionary<string, int>>(StringComparer.Ordinal);
        var path = Path.Combine(AppContext.BaseDirectory, "Assets", "db", "routes.db");
        if (File.Exists(path))
        {
            using var connection = new SqliteConnection($"Data Source={path};Mode=ReadOnly");
            connection.Open();
            using var command = connection.CreateCommand();
            command.CommandText = """
                SELECT l.line_name, ls.station, ls.seq
                FROM lines l
                JOIN line_stations ls USING(line_id)
                ORDER BY l.line_id, ls.seq;
                """;
            using var reader = command.ExecuteReader();
            while (reader.Read())
            {
                var routeName = NormalizeRouteName(reader.GetString(0));
                var stationName = NormalizeStation(reader.GetString(1));
                if (routeName.Length == 0 || stationName.Length == 0) continue;
                if (!result.TryGetValue(routeName, out var stations))
                    result[routeName] = stations = new Dictionary<string, int>(StringComparer.Ordinal);
                stations.TryAdd(stationName, reader.GetInt32(2));
            }
        }

        IReadOnlyDictionary<string, IReadOnlyDictionary<string, int>> value =
            result.ToDictionary(
                pair => pair.Key,
                pair => (IReadOnlyDictionary<string, int>)pair.Value,
                StringComparer.Ordinal);
        _cache.Set(cacheKey, value, TimeSpan.FromHours(12));
        return value;
    }

    private static bool IsRelevantRouteReview(
        EntityReviewResponse review,
        IReadOnlyList<TripRouteSegment> targetSegments,
        IReadOnlyDictionary<string, IReadOnlyDictionary<string, int>> routeStations)
    {
        foreach (var reviewSegment in ReviewRouteSegments(review))
        {
            foreach (var targetSegment in targetSegments)
            {
                if (RouteSegmentsOverlap(
                    targetSegment,
                    reviewSegment,
                    routeStations))
                    return true;
            }
        }
        return false;
    }

    private static IEnumerable<TripRouteSegment> ReviewRouteSegments(
        EntityReviewResponse review)
    {
        var routeName = review.EntityKey.Trim();
        if (review.RouteFromStation?.Trim() is { Length: > 0 } fromStation &&
            review.RouteToStation?.Trim() is { Length: > 0 } toStation)
        {
            yield return new TripRouteSegment(routeName, fromStation, toStation);
            yield break;
        }

        foreach (var trip in new[] { review.Trip, review.SecondTrip })
        {
            if (trip is null) continue;
            foreach (var segment in ParseRouteSegments(trip.ViaRoutes))
            {
                if (NormalizeRouteName(segment.RouteName) == NormalizeRouteName(routeName))
                    yield return segment;
            }
        }
    }

    private static bool RouteSegmentsOverlap(
        TripRouteSegment first,
        TripRouteSegment second,
        IReadOnlyDictionary<string, IReadOnlyDictionary<string, int>> routeStations)
    {
        var routeName = NormalizeRouteName(first.RouteName);
        if (routeName.Length == 0 ||
            routeName != NormalizeRouteName(second.RouteName))
            return false;

        if (routeStations.TryGetValue(routeName, out var stations) &&
            stations.TryGetValue(NormalizeStation(first.FromStation), out var firstFrom) &&
            stations.TryGetValue(NormalizeStation(first.ToStation), out var firstTo) &&
            stations.TryGetValue(NormalizeStation(second.FromStation), out var secondFrom) &&
            stations.TryGetValue(NormalizeStation(second.ToStation), out var secondTo))
        {
            var firstLow = Math.Min(firstFrom, firstTo);
            var firstHigh = Math.Max(firstFrom, firstTo);
            var secondLow = Math.Min(secondFrom, secondTo);
            var secondHigh = Math.Max(secondFrom, secondTo);
            return Math.Max(firstLow, secondLow) <= Math.Min(firstHigh, secondHigh);
        }

        var firstStations = new HashSet<string>(
            [NormalizeStation(first.FromStation), NormalizeStation(first.ToStation)],
            StringComparer.Ordinal);
        return firstStations.Contains(NormalizeStation(second.FromStation)) ||
            firstStations.Contains(NormalizeStation(second.ToStation));
    }

    private static async Task<Dictionary<long, IReadOnlyList<EntityReviewReactionSummary>>> GetEntityReviewReactionSummariesAsync(
        SqliteConnection connection,
        string type,
        string key,
        string? currentUserId)
    {
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT reaction.ReviewId, reaction.Emoji, COUNT(*),
                   MAX(CASE WHEN reaction.UserId=$userId THEN 1 ELSE 0 END)
            FROM EntityReviewReactions reaction
            JOIN EntityReviews review ON review.Id=reaction.ReviewId
            WHERE review.EntityType=$type AND review.EntityKey=$key
            GROUP BY reaction.ReviewId, reaction.Emoji
            ORDER BY reaction.ReviewId,
                     COUNT(*) DESC,
                     reaction.Emoji;
            """;
        command.Parameters.AddWithValue("$type", type);
        command.Parameters.AddWithValue("$key", key);
        command.Parameters.AddWithValue(
            "$userId",
            (object?)currentUserId ?? DBNull.Value);
        var grouped = new Dictionary<long, List<EntityReviewReactionSummary>>();
        await using var reader = await command.ExecuteReaderAsync();
        while (await reader.ReadAsync())
        {
            var reviewId = reader.GetInt64(0);
            if (!grouped.TryGetValue(reviewId, out var summaries))
            {
                summaries = [];
                grouped[reviewId] = summaries;
            }
            summaries.Add(new EntityReviewReactionSummary(
                reader.GetString(1),
                Convert.ToInt32(reader.GetInt64(2)),
                reader.GetInt64(3) == 1));
        }
        return grouped.ToDictionary(
            pair => pair.Key,
            pair => (IReadOnlyList<EntityReviewReactionSummary>)pair.Value);
    }

    private static async Task<Dictionary<long, IReadOnlyList<EntityReviewReactionSummary>>> GetTripReviewReactionSummariesAsync(
        SqliteConnection connection,
        long ticketId,
        string? currentUserId)
    {
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT reaction.ReviewId, reaction.Emoji, COUNT(*),
                   MAX(CASE WHEN reaction.UserId=$userId THEN 1 ELSE 0 END)
            FROM TripRecords reviewedTrip
            JOIN EntityReviews review
                ON review.UserId=reviewedTrip.UserId
               AND (review.TripId=reviewedTrip.Id OR review.SecondTripId=reviewedTrip.Id)
            JOIN EntityReviewReactions reaction ON reaction.ReviewId=review.Id
            WHERE reviewedTrip.Id=$ticketId
              AND reviewedTrip.DeletedAt IS NULL
              AND reviewedTrip.IsRailTrip=1
            GROUP BY reaction.ReviewId, reaction.Emoji
            ORDER BY reaction.ReviewId,
                     COUNT(*) DESC,
                     reaction.Emoji;
            """;
        command.Parameters.AddWithValue("$ticketId", ticketId);
        command.Parameters.AddWithValue(
            "$userId",
            (object?)currentUserId ?? DBNull.Value);
        var grouped = new Dictionary<long, List<EntityReviewReactionSummary>>();
        await using var reader = await command.ExecuteReaderAsync();
        while (await reader.ReadAsync())
        {
            var reviewId = reader.GetInt64(0);
            if (!grouped.TryGetValue(reviewId, out var summaries))
            {
                summaries = [];
                grouped[reviewId] = summaries;
            }
            summaries.Add(new EntityReviewReactionSummary(
                reader.GetString(1),
                Convert.ToInt32(reader.GetInt64(2)),
                reader.GetInt64(3) == 1));
        }
        return grouped.ToDictionary(
            pair => pair.Key,
            pair => (IReadOnlyList<EntityReviewReactionSummary>)pair.Value);
    }

    public async Task<bool> AreReviewTripsValidAsync(
        string userId,
        long? tripId,
        long? secondTripId)
    {
        if (tripId is null) return secondTripId is null;
        if (tripId == secondTripId) return false;

        await using var connection = OpenConnection();
        await connection.OpenAsync();
        if (!await OwnedTripExistsAsync(connection, userId, tripId.Value))
            return false;
        return secondTripId is null ||
            await OwnedTripExistsAsync(connection, userId, secondTripId.Value);
    }

    private static async Task<bool> OwnedTripExistsAsync(
        SqliteConnection connection,
        string userId,
        long tripId)
    {
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT COUNT(*)
            FROM TripRecords
            WHERE Id=$tripId AND UserId=$userId AND DeletedAt IS NULL;
            """;
        command.Parameters.AddWithValue("$tripId", tripId);
        command.Parameters.AddWithValue("$userId", userId);
        return Convert.ToInt64(await command.ExecuteScalarAsync()) > 0;
    }

    public async Task<long> GetEntityCountAsync(string type, string key)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = "SELECT TrainNumber,RollingStock,CompanyName,FromStation,ToStation,ViaRoutes FROM TripRecords WHERE DeletedAt IS NULL AND IsRailTrip = 1";
        await using var reader = await command.ExecuteReaderAsync();
        var normalized = NormalizeEntity(key);
        long count = 0;
        while (await reader.ReadAsync())
        {
            var matches = type.ToLowerInvariant() switch
            {
                "train" => NormalizeEntity(reader.GetString(0)) == normalized,
                "rollingstock" => TrainModelParser
                    .ParseTrainString(reader.IsDBNull(1) ? "" : reader.GetString(1))
                    .Any(model => NormalizeEntity(model.StatisticsCode) == normalized),
                "company" => NormalizeEntity(reader.IsDBNull(2) ? "" : reader.GetString(2)) == normalized,
                "station" => NormalizeEntity(reader.GetString(3)) == normalized || NormalizeEntity(reader.GetString(4)) == normalized,
                "route" => reader.IsDBNull(5) ? false : reader.GetString(5).Contains(key, StringComparison.OrdinalIgnoreCase),
                _ => false,
            };
            if (matches) count++;
        }
        return count;
    }

    public async Task<IReadOnlyList<EntitySearchResult>> SearchEntitiesAsync(
        string type,
        string query,
        int limit,
        IReadOnlyCollection<string>? stationAliases = null)
    {
        var normalizedQuery = NormalizeEntity(query);
        if (normalizedQuery.Length == 0) return [];
        var normalizedStationAliases = stationAliases is { Count: > 0 }
            ? stationAliases
                .Select(alias => NormalizeEntity(StripStationSuffix(alias)))
                .ToHashSet(StringComparer.Ordinal)
            : null;

        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT TrainNumber, RollingStock, CompanyName, FromStation, ToStation,
                   ViaRoutes
            FROM TripRecords
            WHERE DeletedAt IS NULL AND IsRailTrip = 1;
            """;

        var counts = new Dictionary<string, (string Name, long Count)>();
        await using var reader = await command.ExecuteReaderAsync();
        while (await reader.ReadAsync())
        {
            IEnumerable<string> matches = type switch
            {
                "train" => [reader.GetString(0)],
                "rollingstock" => TrainModelParser.ParseTrainString(NullableString(reader, 1))
                    .Select(model => model.StatisticsCode),
                "company" => reader.IsDBNull(2) ? [] : [reader.GetString(2)],
                "station" => [reader.GetString(3), reader.GetString(4)],
                "route" => reader.IsDBNull(5) ? [] : ParseRouteNames(reader.GetString(5)),
                _ => [],
            };

            foreach (var match in matches.Distinct(StringComparer.OrdinalIgnoreCase))
            {
                var normalized = NormalizeEntity(match);
                var matchesQuery = normalized.Contains(normalizedQuery, StringComparison.Ordinal);
                if (!matchesQuery &&
                    type == "station" &&
                    normalizedStationAliases is not null &&
                    normalizedStationAliases.Contains(StripStationSuffix(normalized)))
                {
                    matchesQuery = true;
                }
                if (!matchesQuery) continue;
                if (counts.TryGetValue(normalized, out var current))
                    counts[normalized] = (current.Name, current.Count + 1);
                else
                    counts[normalized] = (match, 1);
            }
        }

        return counts.Values
            .OrderByDescending(item => NormalizeEntity(item.Name) == normalizedQuery)
            .ThenByDescending(item =>
                NormalizeEntity(item.Name).StartsWith(normalizedQuery, StringComparison.Ordinal))
            .ThenByDescending(item => item.Count)
            .ThenBy(item => item.Name, StringComparer.OrdinalIgnoreCase)
            .Take(limit)
            .Select(item => new EntitySearchResult(type, item.Name, item.Count))
            .ToList();
    }

    public async Task<IReadOnlyList<UserSearchResult>> SearchUsersAsync(
        string query,
        int limit)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT user.Id, user.DisplayName, user.AvatarUrl, user.Bio,
                   COUNT(trip.Id)
            FROM AspNetUsers user
            LEFT JOIN TripRecords trip
              ON trip.UserId = user.Id AND trip.DeletedAt IS NULL
            WHERE user.DisplayName COLLATE NOCASE LIKE $pattern ESCAPE '\'
               OR user.Id = $exactQuery
            GROUP BY user.Id, user.DisplayName, user.AvatarUrl, user.Bio
            ORDER BY CASE
                         WHEN user.Id = $exactQuery THEN 0
                         WHEN user.DisplayName = $exactQuery COLLATE NOCASE THEN 1
                         WHEN user.DisplayName COLLATE NOCASE LIKE $prefix ESCAPE '\' THEN 2
                         ELSE 3
                     END,
                     COUNT(trip.Id) DESC,
                     user.DisplayName COLLATE NOCASE
            LIMIT $limit;
            """;
        command.Parameters.AddWithValue("$pattern", LikePattern(query));
        command.Parameters.AddWithValue("$prefix", LikePrefix(query));
        command.Parameters.AddWithValue("$exactQuery", query);
        command.Parameters.AddWithValue("$limit", limit);

        var results = new List<UserSearchResult>();
        await using var reader = await command.ExecuteReaderAsync();
        while (await reader.ReadAsync())
            results.Add(new UserSearchResult(
                reader.GetString(0),
                reader.GetString(1),
                NullableString(reader, 2),
                NullableString(reader, 3),
                reader.GetInt64(4)));
        return results;
    }

    private static string NormalizeEntity(string value) => Regex.Replace(value.Trim().ToLowerInvariant(), "\\s+", "");

    private static string StripStationSuffix(string value) =>
        value.EndsWith('站') ? value[..^1] : value;

    private static string LikePattern(string value) => $"%{EscapeLike(value)}%";

    private static string LikePrefix(string value) => $"{EscapeLike(value)}%";

    private static string EscapeLike(string value) => value
        .Replace("\\", "\\\\", StringComparison.Ordinal)
        .Replace("%", "\\%", StringComparison.Ordinal)
        .Replace("_", "\\_", StringComparison.Ordinal);

    public async Task<EntityReviewResponse> AddEntityReviewAsync(string userId, CreateEntityReviewRequest request)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();
        await using var command = connection.CreateCommand();
        command.Transaction = (SqliteTransaction)transaction;
        command.CommandText = "INSERT INTO EntityReviews(EntityType,EntityKey,ReviewType,UserId,Rating,Comment,TripId,SecondTripId,TransferMinutes,RouteFromStation,RouteToStation,Dish,Price,CreatedAt) VALUES($type,$key,$review,$user,$rating,$comment,$trip,$second,$minutes,$routeFrom,$routeTo,$dish,$price,$created); SELECT last_insert_rowid();";
        command.Parameters.AddWithValue("$type", request.EntityType); command.Parameters.AddWithValue("$key", request.EntityKey); command.Parameters.AddWithValue("$review", request.ReviewType); command.Parameters.AddWithValue("$user", userId); command.Parameters.AddWithValue("$rating", request.Rating); command.Parameters.AddWithValue("$comment", request.Comment); command.Parameters.AddWithValue("$trip", (object?)request.TripId ?? DBNull.Value); command.Parameters.AddWithValue("$second", (object?)request.SecondTripId ?? DBNull.Value); command.Parameters.AddWithValue("$minutes", (object?)request.TransferMinutes ?? DBNull.Value); command.Parameters.AddWithValue("$routeFrom", DbValue(request.RouteFromStation)); command.Parameters.AddWithValue("$routeTo", DbValue(request.RouteToStation)); command.Parameters.AddWithValue("$dish", (object?)request.Dish ?? DBNull.Value); command.Parameters.AddWithValue("$price", (object?)request.Price ?? DBNull.Value); command.Parameters.AddWithValue("$created", DateTime.UtcNow.ToString("O"));
        var id = Convert.ToInt64(await command.ExecuteScalarAsync());
        var mentionedUserIds = await InsertEntityReviewMentionsAsync(
            connection,
            (SqliteTransaction)transaction,
            id,
            request.MentionUserIds);
        await NotifyReviewMentionsAsync(
            connection,
            (SqliteTransaction)transaction,
            id,
            userId,
            request.EntityType,
            request.EntityKey,
            mentionedUserIds);
        await transaction.CommitAsync();
        // 评价列表是成就的输入之一，发表后要让本人成就跟上（此前只在下次同步才会更新）。
        EnqueueAchievementRecompute(userId);
        // 评分会显示在要素排行榜上，不能让缓存继续发旧的平均分。
        InvalidateStatisticsCache(userId);
        InvalidateTravelGuideHotCache();
        return (await GetEntityReviewsAsync(request.EntityType, request.EntityKey)).First(r => r.Id == id);
    }

    /// <summary>
    /// 把正文里选中的被提及用户写进关联表。名字取当前 DisplayName；正文里的
    /// 名字由客户端插入，正常提交时两者一致。已不存在的用户直接跳过。
    /// </summary>
    private static async Task<IReadOnlyList<string>> InsertEntityReviewMentionsAsync(
        SqliteConnection connection,
        SqliteTransaction transaction,
        long reviewId,
        IReadOnlyList<string>? mentionUserIds)
    {
        var ids = (mentionUserIds ?? [])
            .Where(id => !string.IsNullOrWhiteSpace(id))
            .Select(id => id.Trim())
            .Distinct(StringComparer.Ordinal)
            .Take(MaxReviewMentions)
            .ToList();
        if (ids.Count == 0) return [];

        await using var lookup = connection.CreateCommand();
        lookup.Transaction = transaction;
        var idParameters = ids.Select((_, index) => $"$mention{index}").ToList();
        lookup.CommandText = $"""
            SELECT Id, DisplayName FROM AspNetUsers
            WHERE Id IN ({string.Join(",", idParameters)});
            """;
        for (var index = 0; index < ids.Count; index++)
            lookup.Parameters.AddWithValue(idParameters[index], ids[index]);
        var names = new Dictionary<string, string>(StringComparer.Ordinal);
        await using (var reader = await lookup.ExecuteReaderAsync())
        {
            while (await reader.ReadAsync())
                names[reader.GetString(0)] = reader.GetString(1);
        }
        if (names.Count == 0) return [];

        await using var insert = connection.CreateCommand();
        insert.Transaction = transaction;
        var values = new List<string>(names.Count);
        var created = DateTime.UtcNow.ToString("O");
        var valueIndex = 0;
        foreach (var (mentionedUserId, displayName) in names)
        {
            values.Add($"($review,$id{valueIndex},$name{valueIndex},$created)");
            insert.Parameters.AddWithValue($"$id{valueIndex}", mentionedUserId);
            insert.Parameters.AddWithValue($"$name{valueIndex}", displayName);
            valueIndex++;
        }
        insert.Parameters.AddWithValue("$review", reviewId);
        insert.Parameters.AddWithValue("$created", created);
        insert.CommandText = $"""
            INSERT INTO EntityReviewMentions (ReviewId, UserId, MentionedName, CreatedAt)
            VALUES {string.Join(",", values)};
            """;
        await insert.ExecuteNonQueryAsync();
        return names.Keys.ToList();
    }

    public async Task<bool> DeleteEntityReviewAsync(long id, string userId)
    {
        await using var connection = OpenConnection(); await connection.OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();
        await using var command = connection.CreateCommand();
        command.Transaction = (SqliteTransaction)transaction;
        command.CommandText = """
            DELETE FROM EntityReviewReactions
            WHERE ReviewId=$id
              AND EXISTS (
                  SELECT 1 FROM EntityReviews
                  WHERE Id=$id AND UserId=$user
              );
            DELETE FROM EntityReviewMentions
            WHERE ReviewId=$id
              AND EXISTS (
                  SELECT 1 FROM EntityReviews
                  WHERE Id=$id AND UserId=$user
              );
            DELETE FROM EntityReviews WHERE Id=$id AND UserId=$user;
            """;
        command.Parameters.AddWithValue("$id", id);
        command.Parameters.AddWithValue("$user", userId);
        var affected = await command.ExecuteNonQueryAsync();
        await transaction.CommitAsync();
        // 删评价会连带删掉它收到的 reaction，两者都是成就输入。
        if (affected > 0)
        {
            EnqueueAchievementRecompute(userId);
            InvalidateStatisticsCache(userId);
            InvalidateTravelGuideHotCache();
        }
        return affected > 0;
    }

    public async Task<bool> SetEntityReviewReactionAsync(
        long reviewId,
        string userId,
        string emoji)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();

        string? ownerId = null;
        string? entityType = null;
        string? entityKey = null;
        string? previousEmoji = null;
        await using (var ownerCommand = connection.CreateCommand())
        {
            ownerCommand.Transaction = (SqliteTransaction)transaction;
            ownerCommand.CommandText = """
                SELECT review.UserId, review.EntityType, review.EntityKey,
                       reaction.Emoji
                FROM EntityReviews review
                LEFT JOIN EntityReviewReactions reaction
                    ON reaction.ReviewId=review.Id AND reaction.UserId=$userId
                WHERE review.Id=$id;
                """;
            ownerCommand.Parameters.AddWithValue("$id", reviewId);
            ownerCommand.Parameters.AddWithValue("$userId", userId);
            await using var reader = await ownerCommand.ExecuteReaderAsync();
            if (await reader.ReadAsync())
            {
                ownerId = reader.GetString(0);
                entityType = reader.GetString(1);
                entityKey = reader.GetString(2);
                previousEmoji = reader.IsDBNull(3) ? null : reader.GetString(3);
            }
        }
        if (ownerId is null || ownerId == userId)
        {
            await transaction.RollbackAsync();
            return false;
        }

        await using var command = connection.CreateCommand();
        command.Transaction = (SqliteTransaction)transaction;
        // ownerId 是上一步查出来的；若评价在那两步之间被删，裸 INSERT 会撞上
        // ReviewId 的外键（Microsoft.Data.Sqlite 默认开启外键，实测 PRAGMA foreign_keys = 1）
        // 直接抛 SqliteException，用户看到 500。WHERE EXISTS 把这条竞态变成干净的「未写入」。
        // 换表情不刷新 CreatedAt：热门排序按每条回应的时间衰减，刷新时间会让同一条
        // 回应反复获得新鲜度。删除后重新添加仍会生成新时间，但那比一次点击代价高得多。
        command.CommandText = """
            INSERT INTO EntityReviewReactions (ReviewId, UserId, Emoji, CreatedAt)
            SELECT $reviewId, $userId, $emoji, $createdAt
            WHERE EXISTS (SELECT 1 FROM EntityReviews WHERE Id = $reviewId)
            ON CONFLICT (ReviewId, UserId) DO UPDATE SET
                Emoji=excluded.Emoji;
            """;
        command.Parameters.AddWithValue("$reviewId", reviewId);
        command.Parameters.AddWithValue("$userId", userId);
        command.Parameters.AddWithValue("$emoji", emoji);
        command.Parameters.AddWithValue("$createdAt", DateTime.UtcNow.ToString("O"));
        var affected = await command.ExecuteNonQueryAsync() > 0;

        // 只有第一次回应或更换表情时才提醒作者，重复点同一个表情不再打扰。
        if (affected && previousEmoji != emoji)
        {
            var actorName =
                await GetUserDisplayNameAsync(
                    connection,
                    (SqliteTransaction)transaction,
                    userId) ?? "某位用户";
            await AddNotificationAsync(
                connection,
                (SqliteTransaction)transaction,
                ownerId,
                "review_reaction",
                actorName,
                $"{actorName} 回应了你在「{entityKey}」下的评价：{emoji}",
                reviewId: reviewId,
                entityType: entityType,
                entityKey: entityKey,
                actorUserId: userId);
        }
        await transaction.CommitAsync();
        // 「收到的 reaction 数」算在评价作者头上，不是回应者头上。
        if (affected)
        {
            EnqueueAchievementRecompute(ownerId);
            // 重复点同一个表情不会改变热度；换表情或首次回应才需要重算。
            if (previousEmoji != emoji) InvalidateTravelGuideHotCache();
        }
        return affected;
    }

    public async Task<bool> RemoveEntityReviewReactionAsync(
        long reviewId,
        string userId)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var ownerCommand = connection.CreateCommand();
        ownerCommand.CommandText = "SELECT UserId FROM EntityReviews WHERE Id=$id;";
        ownerCommand.Parameters.AddWithValue("$id", reviewId);
        var ownerId = await ownerCommand.ExecuteScalarAsync() as string;

        await using var command = connection.CreateCommand();
        command.CommandText = """
            DELETE FROM EntityReviewReactions
            WHERE ReviewId=$reviewId AND UserId=$userId;
            """;
        command.Parameters.AddWithValue("$reviewId", reviewId);
        command.Parameters.AddWithValue("$userId", userId);
        var affected = await command.ExecuteNonQueryAsync() > 0;
        // 同 SetEntityReviewReactionAsync：受影响的是评价作者的成就。
        if (affected && ownerId is not null) EnqueueAchievementRecompute(ownerId);
        if (affected) InvalidateTravelGuideHotCache();
        return affected;
    }

    public async Task<bool> UpdateEntityReviewAsync(long id, string userId, UpdateEntityReviewRequest request)
    {
        await using var connection = OpenConnection(); await connection.OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();
        await using var command = connection.CreateCommand();
        command.Transaction = (SqliteTransaction)transaction;
        command.CommandText = "UPDATE EntityReviews SET Rating=$rating,Comment=$comment,TripId=$trip,SecondTripId=$second,TransferMinutes=$minutes,RouteFromStation=$routeFrom,RouteToStation=$routeTo,Dish=$dish,Price=$price WHERE Id=$id AND UserId=$user";
        command.Parameters.AddWithValue("$rating", request.Rating); command.Parameters.AddWithValue("$comment", request.Comment); command.Parameters.AddWithValue("$trip", (object?)request.TripId ?? DBNull.Value); command.Parameters.AddWithValue("$second", (object?)request.SecondTripId ?? DBNull.Value); command.Parameters.AddWithValue("$minutes", (object?)request.TransferMinutes ?? DBNull.Value); command.Parameters.AddWithValue("$routeFrom", DbValue(request.RouteFromStation)); command.Parameters.AddWithValue("$routeTo", DbValue(request.RouteToStation)); command.Parameters.AddWithValue("$dish", (object?)request.Dish ?? DBNull.Value); command.Parameters.AddWithValue("$price", (object?)request.Price ?? DBNull.Value); command.Parameters.AddWithValue("$id", id); command.Parameters.AddWithValue("$user", userId);
        var affected = await command.ExecuteNonQueryAsync() > 0;
        // 旧客户端不传 MentionUserIds，保留已有提及；新客户端用空数组表示清空。
        if (affected && request.MentionUserIds is not null)
        {
            var previousMentionIds = new HashSet<string>(StringComparer.Ordinal);
            await using (var previous = connection.CreateCommand())
            {
                previous.Transaction = (SqliteTransaction)transaction;
                previous.CommandText =
                    "SELECT UserId FROM EntityReviewMentions WHERE ReviewId=$reviewId;";
                previous.Parameters.AddWithValue("$reviewId", id);
                await using var reader = await previous.ExecuteReaderAsync();
                while (await reader.ReadAsync())
                    previousMentionIds.Add(reader.GetString(0));
            }

            await using (var deleteMentions = connection.CreateCommand())
            {
                deleteMentions.Transaction = (SqliteTransaction)transaction;
                deleteMentions.CommandText =
                    "DELETE FROM EntityReviewMentions WHERE ReviewId=$reviewId;";
                deleteMentions.Parameters.AddWithValue("$reviewId", id);
                await deleteMentions.ExecuteNonQueryAsync();
            }

            var mentionedUserIds = await InsertEntityReviewMentionsAsync(
                connection,
                (SqliteTransaction)transaction,
                id,
                request.MentionUserIds);
            var newlyMentioned = mentionedUserIds
                .Where(mentionedUserId => !previousMentionIds.Contains(mentionedUserId))
                .ToList();
            if (newlyMentioned.Count > 0)
            {
                string? entityType = null;
                string? entityKey = null;
                await using var info = connection.CreateCommand();
                info.Transaction = (SqliteTransaction)transaction;
                info.CommandText =
                    "SELECT EntityType, EntityKey FROM EntityReviews WHERE Id=$reviewId;";
                info.Parameters.AddWithValue("$reviewId", id);
                await using var reader = await info.ExecuteReaderAsync();
                if (await reader.ReadAsync())
                {
                    entityType = reader.GetString(0);
                    entityKey = reader.GetString(1);
                }
                if (entityType is not null && entityKey is not null)
                {
                    await NotifyReviewMentionsAsync(
                        connection,
                        (SqliteTransaction)transaction,
                        id,
                        userId,
                        entityType,
                        entityKey,
                        newlyMentioned);
                }
            }
        }
        await transaction.CommitAsync();
        // 与其它四条评价写路径保持一致：评价是成就输入之一。引擎目前只消费 Reviews.Count，
        // 而本方法改不动 EntityType/EntityKey，所以今天不会改变成就 —— 留着是为了日后
        // 成就要用到评分/内容时，这里不会成为静默的漏网之鱼。
        if (affected)
        {
            EnqueueAchievementRecompute(userId);
            // 评分是要素排行榜的展示字段，修改后要立即失效缓存。
            InvalidateStatisticsCache(userId);
            // 正文长度与回应都参与热门排序，改完立即失效。
            InvalidateTravelGuideHotCache();
        }
        return affected;
    }

    public async Task<AchievementsResponse> GetAchievementsAsync(
        string userId,
        CancellationToken cancellationToken = default)
    {
        // 客户端拿到同步响应后会立刻请求成就，此时重算通常刚入队或正在跑。
        // 在这里等它收尾（有上限），使「同步后立刻看成就」的可见行为与重算内联时一致。
        // 刻意放在这个公开包装而非私有重载里：后者被公开用户主页复用，
        // 别人的主页不该被这个用户的后台任务拖住。
        if (_recomputeWaitMs > 0)
        {
            try
            {
                await WaitForAchievementRecomputeAsync(
                    userId,
                    cancellationToken,
                    _recomputeWaitMs);
            }
            catch (TimeoutException)
            {
                // 超过上限就返回库中现值，不让请求被后台任务无限拖住。
            }
        }

        await using var connection = OpenConnection();
        await connection.OpenAsync(cancellationToken);
        return await GetAchievementsAsync(connection, userId);
    }

    public async Task<AchievementUnlockTripsResponse> GetAchievementUnlockTripsAsync(
        string achievementId,
        string currentUserId)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        var hasExperienceVariation =
            AchievementEngine.HasExperienceVariation(achievementId);
        if (AchievementEngine.IsHiddenAchievement(achievementId))
        {
            await using var unlockCommand = connection.CreateCommand();
            unlockCommand.CommandText = """
                SELECT 1
                FROM UserAchievements
                WHERE UserId = $userId AND AchievementId = $achievementId
                LIMIT 1;
                """;
            unlockCommand.Parameters.AddWithValue("$userId", currentUserId);
            unlockCommand.Parameters.AddWithValue("$achievementId", achievementId);
            if (await unlockCommand.ExecuteScalarAsync() is null)
                return new AchievementUnlockTripsResponse(
                    achievementId, hasExperienceVariation, []);
        }
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT trip.Id, user.Id, user.DisplayName, user.AvatarUrl,
                   COALESCE(trip.DepartureTime, trip.CreatedAt), trip.TrainNumber,
                   trip.FromStation, trip.ToStation,
                   CASE WHEN user.Id = $currentUserId THEN 1 ELSE 0 END,
                   achievement.Experience
            FROM UserAchievements achievement
            JOIN TripRecords trip ON trip.Id = COALESCE(
                (SELECT peak.Id FROM TripRecords peak
                 WHERE peak.Id = achievement.PeakTripId AND peak.DeletedAt IS NULL),
                achievement.TriggerTripId)
            JOIN AspNetUsers user ON user.Id = achievement.UserId
            WHERE achievement.AchievementId = $achievementId
              AND trip.DeletedAt IS NULL
            ORDER BY CASE WHEN user.Id = $currentUserId THEN 0 ELSE 1 END,
                     achievement.Experience DESC,
                     COALESCE(trip.DepartureTime, trip.CreatedAt) DESC,
                     trip.Id DESC;
            """;
        command.Parameters.AddWithValue("$achievementId", achievementId);
        command.Parameters.AddWithValue("$currentUserId", currentUserId);
        await using var reader = await command.ExecuteReaderAsync();
        var trips = new List<AchievementUnlockTrip>();
        while (await reader.ReadAsync())
            trips.Add(new AchievementUnlockTrip(
                reader.GetInt64(0), reader.GetString(1), reader.GetString(2),
                NullableString(reader, 3), FromDb(reader.GetString(4)), reader.GetString(5),
                reader.GetString(6), reader.GetString(7), reader.GetInt32(8) == 1,
                reader.GetInt32(9)));
        return new AchievementUnlockTripsResponse(
            achievementId, hasExperienceVariation, trips);
    }

    private async Task<IReadOnlyList<IntersectionGroup>> GetIntersectionsAsync(string userId)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = """
            WITH ActiveTrips AS (
                SELECT * FROM TripRecords
                WHERE IsRailTrip = 1 AND DeletedAt IS NULL
            ),
            VisitEvents AS (
                SELECT Id AS TripId, UserId, trim(FromStation) AS Location,
                       DepartureTime AS OccurredAt,
                       date(DepartureTime) AS EventDay
                FROM ActiveTrips
                WHERE DepartureTime IS NOT NULL AND trim(FromStation) <> ''
                UNION ALL
                SELECT Id, UserId, trim(ToStation), ArrivalTime,
                       date(ArrivalTime)
                FROM ActiveTrips
                WHERE ArrivalTime IS NOT NULL AND trim(ToStation) <> ''
            ),
            MineVisits AS (
                SELECT DISTINCT Location, EventDay
                FROM VisitEvents WHERE UserId = $userId
            ),
            MineLocations AS (
                SELECT DISTINCT Location FROM MineVisits
            ),
            MineTrains AS (
                SELECT DISTINCT upper(trim(TrainNumber)) AS TrainKey,
                       date(DepartureTime) AS EventDay
                FROM ActiveTrips
                WHERE UserId = $userId AND DepartureTime IS NOT NULL
                  AND trim(TrainNumber) <> ''
            ),
            MineTrainKeys AS (
                SELECT DISTINCT TrainKey FROM MineTrains
            )
            SELECT 'station' AS Kind, other.Location, trip.Id, trip.UserId,
                   user.DisplayName, user.AvatarUrl,
                   min(other.OccurredAt) AS OccurredAt,
                   max(CASE WHEN EXISTS (
                       SELECT 1 FROM MineVisits exact
                       WHERE exact.Location = other.Location
                         AND exact.EventDay = other.EventDay
                   ) THEN 1 ELSE 0 END) AS IsStrict,
                   trip.TrainNumber, trip.FromStation, trip.ToStation
            FROM MineLocations mine
            JOIN VisitEvents other
              ON other.Location = mine.Location AND other.UserId <> $userId
            JOIN ActiveTrips trip ON trip.Id = other.TripId
            JOIN AspNetUsers user ON user.Id = trip.UserId
            GROUP BY other.Location, trip.Id

            UNION ALL

            SELECT DISTINCT 'train', upper(trim(trip.TrainNumber)), trip.Id,
                   trip.UserId, user.DisplayName, user.AvatarUrl,
                   trip.DepartureTime,
                   CASE WHEN EXISTS (
                       SELECT 1 FROM MineTrains exact
                       WHERE exact.TrainKey = upper(trim(trip.TrainNumber))
                         AND exact.EventDay = date(trip.DepartureTime)
                   ) THEN 1 ELSE 0 END,
                   trip.TrainNumber, trip.FromStation, trip.ToStation
            FROM MineTrainKeys mine
            JOIN ActiveTrips trip
              ON upper(trim(trip.TrainNumber)) = mine.TrainKey
             AND trip.UserId <> $userId
            JOIN AspNetUsers user ON user.Id = trip.UserId
            WHERE trip.DepartureTime IS NOT NULL
            ORDER BY OccurredAt DESC;
            """;
        command.Parameters.AddWithValue("$userId", userId);

        await using var reader = await command.ExecuteReaderAsync();
        var grouped = new Dictionary<(string Kind, string Location), List<IntersectionTrip>>();
        while (await reader.ReadAsync())
        {
            var kind = reader.GetString(0);
            var location = reader.GetString(1);
            var trip = new IntersectionTrip(
                reader.GetInt64(2), reader.GetString(3), reader.GetString(4),
                NullableString(reader, 5), FromDb(reader.GetString(6)),
                reader.GetInt32(7) == 1, reader.GetString(8),
                reader.GetString(9), reader.GetString(10));
            var key = (kind, location);
            if (!grouped.TryGetValue(key, out var trips))
            {
                trips = [];
                grouped[key] = trips;
            }
            trips.Add(trip);
        }

        return grouped
            .Select(entry => new IntersectionGroup(
                entry.Key.Kind,
                entry.Key.Location,
                entry.Value.Count,
                entry.Value.OrderByDescending(trip => trip.OccurredAt).ToList()))
            .OrderByDescending(group => group.IntersectionCount)
            .ThenByDescending(group => group.Trips.Max(trip => trip.OccurredAt))
            .ToList();
    }

    public async Task<PublicTripDetailsResponse?> GetPublicTripDetailsAsync(long ticketId)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT user.Id, user.DisplayName, user.AvatarUrl, user.Bio,
                   CASE WHEN user.ShowEmailOnProfile = 1 THEN user.Email END,
                   COALESCE((
                       SELECT SUM(achievement.Experience)
                       FROM UserAchievements achievement
                       WHERE achievement.UserId=user.Id
                   ), 0),
                   trip.Id, trip.CreatedAt, trip.TrainNumber, trip.RollingStock,
                   trip.CompanyName, trip.FromStation, trip.ToStation,
                   trip.DepartureTime, trip.ArrivalTime, trip.MileageKm,
                   trip.ViaRoutes, trip.SeatType, trip.SeatNumber, trip.Price,
                   trip.Notes, trip.IsRailTrip
            FROM TripRecords trip
            JOIN AspNetUsers user ON user.Id = trip.UserId
            WHERE trip.Id = $ticketId AND trip.DeletedAt IS NULL
            LIMIT 1;
            """;
        command.Parameters.AddWithValue("$ticketId", ticketId);
        await using var reader = await command.ExecuteReaderAsync();
        if (!await reader.ReadAsync()) return null;

        var user = new PublicUser(
            reader.GetString(0), reader.GetString(1), NullableString(reader, 2),
            NullableString(reader, 3), NullableString(reader, 4),
            Convert.ToInt32(reader.GetInt64(5)));
        var trip = new PublicTrip(
            reader.GetInt64(6), FromDb(reader.GetString(7)), reader.GetString(8),
            NullableString(reader, 9), NullableString(reader, 10), reader.GetString(11),
            reader.GetString(12), NullableDate(reader, 13), NullableDate(reader, 14),
            reader.GetDouble(15), reader.GetString(16), NullableString(reader, 17),
            NullableString(reader, 18), reader.GetDouble(19), NullableString(reader, 20),
            reader.GetInt32(21) == 1);
        return new PublicTripDetailsResponse(user, trip);
    }

    public async Task<PublicUserDashboardResponse?> GetPublicUserDashboardAsync(string userId)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();

        await using var profileCommand = connection.CreateCommand();
        profileCommand.CommandText = """
            SELECT Id, DisplayName, AvatarUrl, Bio,
                   CASE WHEN ShowEmailOnProfile = 1 THEN Email END
            FROM AspNetUsers WHERE Id = $userId LIMIT 1;
            """;
        profileCommand.Parameters.AddWithValue("$userId", userId);
        await using var profileReader = await profileCommand.ExecuteReaderAsync();
        if (!await profileReader.ReadAsync()) return null;
        var user = new PublicUser(
            profileReader.GetString(0), profileReader.GetString(1),
            NullableString(profileReader, 2), NullableString(profileReader, 3),
            NullableString(profileReader, 4));
        await profileReader.CloseAsync();

        await using var tripsCommand = connection.CreateCommand();
        tripsCommand.CommandText = """
            SELECT Id, CreatedAt, TrainNumber, RollingStock, CompanyName,
                   FromStation, ToStation, DepartureTime, ArrivalTime, MileageKm,
                   ViaRoutes, SeatType, SeatNumber, Price, Notes, IsRailTrip
            FROM TripRecords
            WHERE UserId = $userId AND DeletedAt IS NULL
            ORDER BY DepartureTime DESC, Id DESC;
            """;
        tripsCommand.Parameters.AddWithValue("$userId", userId);
        await using var tripsReader = await tripsCommand.ExecuteReaderAsync();
        var trips = new List<PublicTrip>();
        while (await tripsReader.ReadAsync())
        {
            trips.Add(new PublicTrip(
                tripsReader.GetInt64(0), FromDb(tripsReader.GetString(1)),
                tripsReader.GetString(2), NullableString(tripsReader, 3),
                NullableString(tripsReader, 4), tripsReader.GetString(5),
                tripsReader.GetString(6), NullableDate(tripsReader, 7),
                NullableDate(tripsReader, 8), tripsReader.GetDouble(9),
                tripsReader.GetString(10), NullableString(tripsReader, 11),
                NullableString(tripsReader, 12), tripsReader.GetDouble(13),
                NullableString(tripsReader, 14), tripsReader.GetInt32(15) == 1));
        }
        await tripsReader.CloseAsync();
        var achievements = await GetAchievementsAsync(connection, userId, trips);
        user = user with
        {
            AchievementExperience = achievements.Achievements
                .Where(item => item.Status == "unlocked")
                .Sum(item => item.Experience),
        };
        var publicAchievements = new AchievementsResponse(
            achievements.TotalUserCount,
            achievements.Achievements
                .Where(item => !item.Hidden || item.Status != "unlocked")
                .ToList());
        return new PublicUserDashboardResponse(user, trips, publicAchievements);
    }

    public async Task<IReadOnlyList<IntersectionGroup>> GetEntityIntersectionsAsync(string userId, string type, string key)
    {
        var all = await GetIntersectionsAsync(userId);
        var normalized = NormalizeEntity(key);
        return all.Where(group =>
            (type.Equals("station", StringComparison.OrdinalIgnoreCase) && NormalizeEntity(group.Location) == normalized) ||
            (type.Equals("train", StringComparison.OrdinalIgnoreCase) && NormalizeEntity(group.Location) == normalized)
        ).ToList();
    }

    public async Task<StatisticsResponse> GetStatisticsAsync(string currentUserId)
    {
        var cacheKey = StatisticsCacheKey(currentUserId);
        if (_cache.TryGetValue(cacheKey, out StatisticsResponse? cached) && cached is not null)
            return cached;

        await _statisticsLock.WaitAsync();
        try
        {
            if (_cache.TryGetValue(cacheKey, out cached) && cached is not null)
                return cached;
            var result = await CalculateStatisticsAsync(currentUserId);
            _cache.Set(cacheKey, result, _statisticsCacheLifetime);
            return result;
        }
        finally
        {
            _statisticsLock.Release();
        }
    }

    private async Task<StatisticsResponse> CalculateStatisticsAsync(string currentUserId)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT trip.Id, trip.CreatedAt, trip.TrainNumber, trip.TravelDate,
                   trip.RollingStock, trip.CompanyName, trip.FromStation,
                   trip.ToStation, trip.DepartureTime, trip.ArrivalTime,
                   trip.MileageKm, trip.ViaRoutes, trip.SeatType,
                   trip.SeatNumber, trip.Price, trip.Notes, trip.IsRailTrip,
                   user.Id, user.DisplayName, user.AvatarUrl, user.Bio,
                   CASE WHEN user.ShowEmailOnProfile = 1 THEN user.Email END
            FROM TripRecords trip
            JOIN AspNetUsers user ON user.Id = trip.UserId
            WHERE trip.IsRailTrip = 1 AND trip.DeletedAt IS NULL;
            """;

        await using var reader = await command.ExecuteReaderAsync();
        var trips = new List<StatisticsTrip>();
        while (await reader.ReadAsync())
        {
            var publicTrip = new PublicTrip(
                reader.GetInt64(0), FromDb(reader.GetString(1)), reader.GetString(2),
                NullableString(reader, 4), NullableString(reader, 5), reader.GetString(6),
                reader.GetString(7), NullableDate(reader, 8), NullableDate(reader, 9),
                reader.GetDouble(10), reader.GetString(11), NullableString(reader, 12),
                NullableString(reader, 13), reader.GetDouble(14), NullableString(reader, 15),
                reader.GetInt32(16) == 1);
            var user = new PublicUser(
                reader.GetString(17), reader.GetString(18), NullableString(reader, 19),
                NullableString(reader, 20), NullableString(reader, 21));
            trips.Add(new StatisticsTrip(
                publicTrip, user, FromDb(reader.GetString(3)), ParseRouteNames(reader.GetString(11))));
        }

        // 服务器固定为北京时间，DateTime.Today 就是北京的日历日。
        var today = DateTime.Today;
        var weekStart = today.AddDays(-((7 + (int)today.DayOfWeek - (int)DayOfWeek.Monday) % 7));
        var yearTrips = trips
            .Where(trip => ChinaTravelDay(trip).Year == today.Year)
            .ToList();
        var monthTrips = trips
            .Where(trip =>
            {
                var day = ChinaTravelDay(trip);
                return day.Year == today.Year && day.Month == today.Month;
            })
            .ToList();
        var weekTrips = trips
            .Where(trip =>
            {
                var day = ChinaTravelDay(trip);
                return day >= weekStart && day < weekStart.AddDays(7);
            })
            .ToList();
        var site = new SiteStatistics(
            trips.Count,
            yearTrips.Count,
            monthTrips.Count,
            weekTrips.Count,
            Summarize(trips),
            Summarize(yearTrips),
            Summarize(monthTrips),
            Summarize(weekTrips),
            SummarizeMetrics(trips));

        var users = trips.GroupBy(trip => trip.User.Id).Select(group => new
        {
            User = group.First().User,
            Spending = group.Sum(trip => trip.Trip.Price),
            Count = (double)group.Count(),
            Duration = group.Sum(trip => ValidDurationSeconds(trip.Trip) ?? 0),
            Mileage = group.Sum(trip => trip.Trip.MileageKm),
        }).ToList();
        var userBoards = new UserLeaderboards(
            RankUsers(users.Select(item => (item.User, item.Spending)), currentUserId),
            RankUsers(users.Select(item => (item.User, item.Count)), currentUserId),
            RankUsers(users.Select(item => (item.User, item.Duration)), currentUserId),
            RankUsers(users.Select(item => (item.User, item.Mileage)), currentUserId),
            await GetAchievementExperienceRankingAsync(connection, currentUserId));

        var durationTrips = trips
            .Select(trip => (Trip: trip, Duration: ValidDurationSeconds(trip.Trip)))
            .Where(item => item.Duration is not null).ToList();
        var ratioTrips = trips.Where(trip => trip.Trip.MileageKm > 0).ToList();
        var pricedRatioTrips = ratioTrips.Where(trip => trip.Trip.Price > 0).ToList();
        var speedTrips = durationTrips
            .Where(item => item.Trip.Trip.MileageKm > 0)
            .Select(item => (
                item.Trip,
                Speed: item.Trip.Trip.MileageKm * 3600 / item.Duration!.Value))
            .Where(item => item.Speed <= MaxAverageSpeedKmh)
            .ToList();
        var tripBoards = new TripLeaderboards(
            RankTrips(trips.Select(item => (item, item.Trip.Price)), descending: true, currentUserId),
            RankTrips(trips.Select(item => (item, item.Trip.MileageKm)), descending: true, currentUserId),
            RankTrips(durationTrips.Select(item => (item.Trip, item.Duration!.Value)), descending: true, currentUserId),
            RankTrips(pricedRatioTrips.Select(item => (item, item.Trip.Price / item.Trip.MileageKm)), descending: false, currentUserId),
            RankTrips(ratioTrips.Select(item => (item, item.Trip.Price / item.Trip.MileageKm)), descending: true, currentUserId),
            RankTrips(speedTrips.Select(item => (item.Trip, item.Speed)), descending: false, currentUserId),
            RankTrips(speedTrips.Select(item => (item.Trip, item.Speed)), descending: true, currentUserId));

        var stationCounts = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        var routeCounts = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        var trainCounts = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        var rollingStockCounts = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        var companyCounts = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        foreach (var trip in trips)
        {
            if (trip.Trip.DepartureTime is not null)
                Increment(stationCounts, trip.Trip.FromStation.Trim());
            if (trip.Trip.ArrivalTime is not null)
                Increment(stationCounts, trip.Trip.ToStation.Trim());
            foreach (var route in trip.RouteNames.Distinct(StringComparer.OrdinalIgnoreCase))
                Increment(routeCounts, route);
            Increment(trainCounts, trip.Trip.TrainNumber.Trim().ToUpperInvariant());
            foreach (var model in TrainModelParser.ParseTrainString(trip.Trip.RollingStock)
                         .Select(model => model.StatisticsCode)
                         .Where(model => model.Length > 0)
                         .Distinct(StringComparer.OrdinalIgnoreCase))
                Increment(rollingStockCounts, model);
            Increment(companyCounts, trip.Trip.CompanyName?.Trim() ?? string.Empty);
        }
        var elementRatings = await GetEntityRatingAggregatesAsync(connection);
        var elementBoards = new ElementLeaderboards(
            RankElements(stationCounts, elementRatings, "station"),
            RankElements(routeCounts, elementRatings, "route"),
            RankElements(trainCounts, elementRatings, "train"),
            RankElements(rollingStockCounts, elementRatings, "rollingstock"),
            RankElements(companyCounts, elementRatings, "company"));
        return new StatisticsResponse(site, userBoards, tripBoards, elementBoards);
    }

    private static string StatisticsCacheKey(string userId) => $"statistics:{userId}";

    /// <summary>
    /// 排行榜缓存按「查询者」分键：普通 App 请求带自己的用户 ID，
    /// 管理后台用空字符串取全局榜。任何一次行程变动都会改变全局榜，
    /// 所以两个键要一起失效。
    /// </summary>
    private void InvalidateStatisticsCache(string? userId)
    {
        if (!string.IsNullOrEmpty(userId)) _cache.Remove(StatisticsCacheKey(userId));
        _cache.Remove(StatisticsCacheKey(string.Empty));
    }

    private void InvalidateTravelGuideHotCache() =>
        _cache.Remove(HomeTravelGuideHotOrderCacheKey);

    private async Task<IReadOnlyList<SyncTrip>> GetTripsAsync(
        SqliteConnection connection,
        string userId,
        DateTime? since,
        long? sinceVersion,
        DateTime serverTime,
        long serverVersion)
    {
        await using var command = connection.CreateCommand();
        var filter = sinceVersion is not null
            ? "AND SyncVersion > $sinceVersion AND SyncVersion <= $serverVersion"
            : since is not null
                ? "AND ServerUpdatedAt > $since AND ServerUpdatedAt <= $serverTime"
                : string.Empty;
        var orderBy = sinceVersion is not null
            ? "SyncVersion, Id"
            : since is not null
                ? "ServerUpdatedAt, Id"
                : "Id";
        command.CommandText = $"""
            SELECT Id, ClientId, CreatedAt, TrainNumber, TravelDate, RollingStock, CompanyName,
                   FromStation, ToStation, DepartureTime, ArrivalTime, MileageKm, ViaRoutes,
                   SeatType, SeatNumber, Price, Notes, IsRailTrip, UpdatedAt, DeletedAt,
                   GroupName
            FROM TripRecords
            WHERE UserId = $userId
              {filter}
            ORDER BY {orderBy};
            """;
        command.Parameters.AddWithValue("$userId", userId);
        command.Parameters.AddWithValue("$serverVersion", serverVersion);
        if (sinceVersion is not null)
        {
            command.Parameters.AddWithValue("$sinceVersion", sinceVersion.Value);
        }
        else if (since is not null)
        {
            command.Parameters.AddWithValue("$serverTime", ToDbUtc(serverTime));
            command.Parameters.AddWithValue("$since", ToDbUtc(since.Value));
        }
        await using var reader = await command.ExecuteReaderAsync();
        var trips = new List<SyncTrip>();
        while (await reader.ReadAsync())
        {
            trips.Add(new SyncTrip(
                reader.GetInt64(0), reader.GetString(1), FromDb(reader.GetString(2)), reader.GetString(3),
                FromDb(reader.GetString(4)), NullableString(reader, 5), NullableString(reader, 6),
                reader.GetString(7), reader.GetString(8), NullableDate(reader, 9), NullableDate(reader, 10),
                reader.GetDouble(11), reader.GetString(12), NullableString(reader, 13),
                NullableString(reader, 14), reader.GetDouble(15), NullableString(reader, 16),
                reader.GetInt32(17) == 1, FromDb(reader.GetString(18)), NullableDate(reader, 19),
                NullableString(reader, 20)));
        }
        return trips;
    }

    private static void AddTripParameters(SqliteCommand command)
    {
        foreach (var name in new[]
                 {
                     "$userId", "$clientId", "$createdAt", "$trainNumber",
                     "$travelDate", "$rollingStock", "$companyName",
                     "$fromStation", "$toStation", "$departureTime",
                     "$arrivalTime", "$mileage", "$routes", "$seatType",
                     "$seatNumber", "$price", "$notes", "$groupName", "$isRail",
                     "$updatedAt", "$deletedAt",
                 })
        {
            command.Parameters.Add(name, SqliteType.Text);
        }
    }

    private static void SetTripParameters(
        SqliteCommand command,
        string userId,
        SyncTrip trip,
        DateTime serverTime,
        long serverVersion)
    {
        command.Parameters["$userId"].Value = userId;
        command.Parameters["$clientId"].Value = trip.ClientId;
        command.Parameters["$createdAt"].Value = ToDb(trip.CreatedAt);
        command.Parameters["$trainNumber"].Value = trip.TrainNumber;
        command.Parameters["$travelDate"].Value = ToDb(trip.TravelDate);
        command.Parameters["$rollingStock"].Value = DbValue(trip.RollingStock);
        command.Parameters["$companyName"].Value = DbValue(trip.CompanyName);
        command.Parameters["$fromStation"].Value = trip.FromStation;
        command.Parameters["$toStation"].Value = trip.ToStation;
        command.Parameters["$departureTime"].Value = DbValue(trip.DepartureTime);
        command.Parameters["$arrivalTime"].Value = DbValue(trip.ArrivalTime);
        command.Parameters["$mileage"].Value = trip.MileageKm;
        command.Parameters["$routes"].Value = trip.ViaRoutes;
        command.Parameters["$seatType"].Value = DbValue(trip.SeatType);
        command.Parameters["$seatNumber"].Value = DbValue(trip.SeatNumber);
        command.Parameters["$price"].Value = trip.Price;
        command.Parameters["$notes"].Value = DbValue(trip.Notes);
        command.Parameters["$groupName"].Value = DbValue(trip.GroupName);
        command.Parameters["$isRail"].Value = trip.IsRailTrip ? 1 : 0;
        command.Parameters["$updatedAt"].Value = ToDb(trip.UpdatedAt);
        command.Parameters["$deletedAt"].Value = DbValue(trip.DeletedAt);
        command.Parameters["$serverUpdatedAt"].Value = ToDbUtc(serverTime);
        command.Parameters["$syncVersion"].Value = serverVersion;
    }

    private static async Task<long> GetSyncVersionAsync(
        SqliteConnection connection,
        string userId,
        SqliteTransaction transaction)
    {
        await using var command = connection.CreateCommand();
        command.Transaction = transaction;
        command.CommandText = """
            SELECT COALESCE((
                SELECT Version FROM UserSyncState WHERE UserId = $userId
            ), 0);
            """;
        command.Parameters.AddWithValue("$userId", userId);
        return Convert.ToInt64(await command.ExecuteScalarAsync());
    }

    private static async Task<long> AllocateSyncVersionAsync(
        SqliteConnection connection,
        string userId,
        SqliteTransaction transaction)
    {
        await using var command = connection.CreateCommand();
        command.Transaction = transaction;
        command.CommandText = """
            INSERT INTO UserSyncState (UserId, Version)
            VALUES ($userId, 1)
            ON CONFLICT(UserId) DO UPDATE SET Version = Version + 1
            RETURNING Version;
            """;
        command.Parameters.AddWithValue("$userId", userId);
        return Convert.ToInt64(await command.ExecuteScalarAsync());
    }

    private async Task<AuthResponse> CreateSessionAsync(SqliteConnection connection, UserProfile profile)
    {
        var token = Convert.ToBase64String(RandomNumberGenerator.GetBytes(48))
            .TrimEnd('=').Replace('+', '-').Replace('/', '_');
        var expiresAt = DateTime.Now.AddDays(30);
        await using var command = connection.CreateCommand();
        command.CommandText = """
            INSERT INTO AuthTokens (TokenHash, UserId, ExpiresAt) VALUES ($hash, $userId, $expiresAt);
            """;
        command.Parameters.AddWithValue("$hash", HashToken(token));
        command.Parameters.AddWithValue("$userId", profile.Id);
        command.Parameters.AddWithValue("$expiresAt", ToDb(expiresAt));
        await command.ExecuteNonQueryAsync();
        return new AuthResponse(token, expiresAt, profile);
    }

    private static async Task<SqliteTransaction> BeginTransactionWithRetryAsync(
        SqliteConnection connection)
    {
        const int maxAttempts = 5;
        var delay = TimeSpan.FromMilliseconds(50);
        for (var attempt = 1; ; attempt++)
        {
            try
            {
                return (SqliteTransaction)await connection.BeginTransactionAsync();
            }
            catch (SqliteException exception)
                when (attempt < maxAttempts &&
                      exception.SqliteErrorCode is 5 or 6)
            {
                await Task.Delay(delay);
                delay *= 2;
            }
        }
    }

    // 使用 SQLite 在线备份 API：WAL 模式下也能拿到一致快照，并且不阻塞正常读写。
    public async Task BackupToAsync(
        string destinationPath, CancellationToken cancellationToken = default)
    {
        await using var source = OpenConnection();
        await source.OpenAsync(cancellationToken);
        var destinationBuilder = new SqliteConnectionStringBuilder
        {
            DataSource = destinationPath,
            Mode = SqliteOpenMode.ReadWriteCreate,
            // 连接池会一直持有文件句柄，备份完成后文件还需要改名。
            Pooling = false,
        };
        await using var destination = new SqliteConnection(destinationBuilder.ToString());
        await destination.OpenAsync(cancellationToken);
        source.BackupDatabase(destination);
    }

    private SqliteConnection OpenConnection() => new(_connectionString);
    private static bool IsValidEmail(string value) =>
        value.Length <= 254 && value.Contains('@') && !value.StartsWith('@') && !value.EndsWith('@');
    internal static string HashToken(string token) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(token)));
    private static string ToDb(DateTime value) => value.ToString("O");
    private static string ToDbUtc(DateTime value) =>
        value.ToUniversalTime().ToString(
            "yyyy-MM-dd'T'HH:mm:ss.fffffff'Z'",
            System.Globalization.CultureInfo.InvariantCulture);
    private static DateTime FromDb(string value) => DateTime.Parse(value);
    private static object DbValue(string? value) => string.IsNullOrWhiteSpace(value) ? DBNull.Value : value.Trim();
    private static object DbValue(DateTime? value) => value is null ? DBNull.Value : ToDb(value.Value);
    private static string? NullableString(SqliteDataReader reader, int ordinal) =>
        reader.IsDBNull(ordinal) ? null : reader.GetString(ordinal);
    private static DateTime? NullableDate(SqliteDataReader reader, int ordinal) =>
        reader.IsDBNull(ordinal) ? null : FromDb(reader.GetString(ordinal));

    private static PublicTrip? ReadPublicTrip(SqliteDataReader reader, int offset)
    {
        if (reader.IsDBNull(offset)) return null;
        return new PublicTrip(
            reader.GetInt64(offset),
            FromDb(reader.GetString(offset + 1)),
            reader.GetString(offset + 2),
            NullableString(reader, offset + 3),
            NullableString(reader, offset + 4),
            reader.GetString(offset + 5),
            reader.GetString(offset + 6),
            NullableDate(reader, offset + 7),
            NullableDate(reader, offset + 8),
            reader.GetDouble(offset + 9),
            reader.GetString(offset + 10),
            NullableString(reader, offset + 11),
            NullableString(reader, offset + 12),
            reader.GetDouble(offset + 13),
            NullableString(reader, offset + 14),
            reader.GetInt32(offset + 15) == 1);
    }

    // 行程时间按北京时间墙钟存储（不带偏移）；2026-07 之前的旧数据虽然带 Z，
    // 存的仍是被误标成 UTC 的墙钟时间，App 也是直接解析后展示。这里按墙钟取
    // 日历日，不能先换算成本地时间，否则 16:00 以后发车的行程会落到第二天。
    private static DateTime ChinaTravelDay(StatisticsTrip trip) =>
        FromDbWallClock(trip.Trip.DepartureTime ?? trip.TravelDate).Date;

    private static DateTime FromDbWallClock(DateTime value) =>
        value.Kind == DateTimeKind.Local
            ? DateTime.SpecifyKind(
                value.Subtract(TimeZoneInfo.Local.GetUtcOffset(value)),
                DateTimeKind.Unspecified)
            : DateTime.SpecifyKind(value, DateTimeKind.Unspecified);

    private static double? ValidDurationSeconds(PublicTrip trip)
    {
        if (trip.DepartureTime is null || trip.ArrivalTime is null ||
            trip.ArrivalTime <= trip.DepartureTime) return null;
        return (trip.ArrivalTime.Value - trip.DepartureTime.Value).TotalSeconds;
    }

    private static SitePeriodStatistics Summarize(IEnumerable<StatisticsTrip> trips)
    {
        var values = trips.ToList();
        return new SitePeriodStatistics(
            values.Count,
            values.Sum(item => item.Trip.MileageKm),
            values.Sum(item => ValidDurationSeconds(item.Trip) ?? 0),
            values.Sum(item => item.Trip.Price));
    }

    /// <summary>
    /// 全站「出行指标」：按单段行程取值后分箱。最高一格是开区间（如 2000 km 以上），
    /// 刻度按现有库的高分位取整后写死：如果跟着最大值走，个别超长行程或异常单位票价
    /// 会把整张图拉到只剩一两根柱子。
    /// </summary>
    private static SiteTripMetrics SummarizeMetrics(IReadOnlyList<StatisticsTrip> trips)
    {
        var speeds = new List<double>();
        var mileages = new List<double>();
        var unitPrices = new List<double>();
        var ticketPrices = new List<double>();
        var durations = new List<double>();
        foreach (var item in trips)
        {
            ticketPrices.Add(item.Trip.Price);
            mileages.Add(item.Trip.MileageKm);
            var seconds = ValidDurationSeconds(item.Trip);
            if (seconds is > 0)
            {
                var hours = seconds.Value * 1000 / 3600000;
                var speed = item.Trip.MileageKm / hours;
                if (speed > 0 && speed <= MaxAverageSpeedKmh) speeds.Add(speed);
                // App 用 Duration.inSeconds 截断到整秒再换算分钟，这里保持同样的口径。
                durations.Add(Math.Truncate(seconds.Value) / 60);
            }
            if (item.Trip.MileageKm > 0)
                unitPrices.Add(item.Trip.Price / item.Trip.MileageKm);
        }
        return new SiteTripMetrics(
            trips.Count,
            BuildCappedDistribution(speeds, cap: 300, binWidth: 50),
            BuildCappedDistribution(mileages, cap: 2000, binWidth: 250),
            BuildCappedDistribution(unitPrices, cap: 1, binWidth: 0.1),
            BuildCappedDistribution(ticketPrices, cap: 800, binWidth: 100),
            BuildCappedDistribution(durations, cap: 1440, binWidth: 180));
    }

    /// <summary>0.6 / 0.1 在浮点里是 5.999…，直接取整会把 0.6 落进 [0.5, 0.6)。</summary>
    private static int MetricBinIndex(double value, double binWidth) =>
        (int)Math.Floor(value / binWidth + 1e-9);

    /// <summary>最高一格是开区间 [cap, +∞)，返回的 Upper 为 null。</summary>
    private static SiteMetricDistribution BuildCappedDistribution(
        IReadOnlyList<double> values, double cap, double binWidth)
    {
        if (values.Count == 0)
            return new SiteMetricDistribution(null, 0, binWidth, []);
        var closedBins = (int)Math.Round(cap / binWidth);
        var counts = new int[closedBins + 1];
        var sum = 0.0;
        foreach (var value in values)
        {
            sum += value;
            counts[Math.Clamp(MetricBinIndex(value, binWidth), 0, closedBins)]++;
        }
        var bins = new SiteMetricBin[closedBins + 1];
        for (var index = 0; index < closedBins; index++)
            bins[index] = new SiteMetricBin(index * binWidth, (index + 1) * binWidth, counts[index]);
        bins[closedBins] = new SiteMetricBin(cap, null, counts[closedBins]);
        return new SiteMetricDistribution(sum / values.Count, values.Count, binWidth, bins);
    }

    private static IReadOnlyList<UserRankingEntry> RankUsers(
        IEnumerable<(PublicUser User, double Value)> values, string currentUserId)
    {
        var ordered = values
            .OrderByDescending(item => item.Value)
            .ThenBy(item => item.User.DisplayName, StringComparer.Ordinal)
            .ThenBy(item => item.User.Id, StringComparer.Ordinal);
        var leaderboard = new List<UserRankingEntry>(LeaderboardSize + 1);
        UserRankingEntry? currentUser = null;
        var currentUserListed = false;
        var position = 0;
        var rank = 0;
        double? previousValue = null;
        foreach (var item in ordered)
        {
            position++;
            // 并列名次：数值相同共享名次，下一位按位次跳号（1、2、2、4）。
            if (previousValue is null || item.Value != previousValue.Value) rank = position;
            previousValue = item.Value;
            var entry = new UserRankingEntry(rank, item.User, item.Value);
            if (position <= LeaderboardSize) leaderboard.Add(entry);
            if (item.User.Id == currentUserId)
            {
                currentUser = entry;
                currentUserListed = position <= LeaderboardSize;
            }
            if (position >= LeaderboardSize && currentUser is not null) break;
        }
        // 自己不在前 LeaderboardSize 位时补在末尾；与榜尾并列而未进榜的也要能看到自己。
        if (currentUser is not null && !currentUserListed) leaderboard.Add(currentUser);
        return leaderboard;
    }

    private static async Task<IReadOnlyList<UserRankingEntry>> GetAchievementExperienceRankingAsync(
        SqliteConnection connection,
        string currentUserId)
    {
        var regularIds = AchievementEngine.RegularAchievementIds.ToList();
        await using var command = connection.CreateCommand();
        var placeholders = string.Join(", ", regularIds.Select((_, index) => $"$achievement{index}"));
        command.CommandText = $"""
            SELECT user.Id, user.DisplayName, user.AvatarUrl, user.Bio,
                   CASE WHEN user.ShowEmailOnProfile = 1 THEN user.Email END,
                   COALESCE(SUM(achievement.Experience), 0)
            FROM AspNetUsers user
            LEFT JOIN UserAchievements achievement
              ON achievement.UserId = user.Id
             AND achievement.AchievementId IN ({placeholders})
            GROUP BY user.Id;
            """;
        for (var index = 0; index < regularIds.Count; index++)
            command.Parameters.AddWithValue($"$achievement{index}", regularIds[index]);
        await using var reader = await command.ExecuteReaderAsync();
        var values = new List<(PublicUser User, double Value)>();
        while (await reader.ReadAsync())
        {
            var user = new PublicUser(
                reader.GetString(0), reader.GetString(1), NullableString(reader, 2),
                NullableString(reader, 3), NullableString(reader, 4));
            values.Add((user, reader.GetInt64(5)));
        }
        return RankUsers(values, currentUserId);
    }

    private static IReadOnlyList<TripRankingEntry> RankTrips(
        IEnumerable<(StatisticsTrip Trip, double Value)> values, bool descending,
        string currentUserId)
    {
        var ordered = descending
            ? values.OrderByDescending(item => item.Value)
            : values.OrderBy(item => item.Value);
        var leaderboard = new List<TripRankingEntry>(LeaderboardSize + 1);
        TripRankingEntry? currentTrip = null;
        var currentTripListed = false;
        var position = 0;
        var rank = 0;
        double? previousValue = null;
        foreach (var item in ordered.ThenBy(item => item.Trip.Trip.TicketId))
        {
            position++;
            // 并列名次：数值相同共享名次，下一位按位次跳号（1、2、2、4）。
            if (previousValue is null || item.Value != previousValue.Value) rank = position;
            previousValue = item.Value;
            if (position <= LeaderboardSize ||
                (currentTrip is null && item.Trip.User.Id == currentUserId))
            {
                var entry = new TripRankingEntry(
                    rank, item.Trip.User, ToSummary(item.Trip.Trip), item.Value);
                if (position <= LeaderboardSize) leaderboard.Add(entry);
                if (item.Trip.User.Id == currentUserId)
                {
                    currentTrip = entry;
                    currentTripListed = position <= LeaderboardSize;
                }
            }
            if (position >= LeaderboardSize && currentTrip is not null) break;
        }
        if (currentTrip is not null && !currentTripListed) leaderboard.Add(currentTrip);
        return leaderboard;
    }

    private static PublicTripSummary ToSummary(PublicTrip trip) => new(
        trip.TicketId,
        trip.CreatedAt,
        trip.TrainNumber,
        trip.FromStation,
        trip.ToStation,
        trip.DepartureTime,
        trip.ArrivalTime,
        trip.MileageKm,
        trip.SeatType,
        trip.SeatNumber,
        trip.Price,
        trip.IsRailTrip);

    private static async Task<IReadOnlyList<PublicTrip>> GetAchievementTripsAsync(
        SqliteConnection connection,
        string userId,
        SqliteTransaction? transaction = null)
    {
        await using var command = connection.CreateCommand();
        command.Transaction = transaction;
        command.CommandText = """
            SELECT Id, CreatedAt, TrainNumber, RollingStock, CompanyName,
                   FromStation, ToStation, DepartureTime, ArrivalTime, MileageKm,
                   ViaRoutes, SeatType, SeatNumber, Price, Notes, IsRailTrip
            FROM TripRecords
            WHERE UserId = $userId AND DeletedAt IS NULL AND IsRailTrip = 1
            ORDER BY DepartureTime, Id;
            """;
        command.Parameters.AddWithValue("$userId", userId);
        await using var reader = await command.ExecuteReaderAsync();
        var trips = new List<PublicTrip>();
        while (await reader.ReadAsync())
        {
            trips.Add(new PublicTrip(
                reader.GetInt64(0), FromDb(reader.GetString(1)), reader.GetString(2),
                NullableString(reader, 3), NullableString(reader, 4), reader.GetString(5),
                reader.GetString(6), NullableDate(reader, 7), NullableDate(reader, 8),
                reader.GetDouble(9), reader.GetString(10), NullableString(reader, 11),
                NullableString(reader, 12), reader.GetDouble(13), NullableString(reader, 14),
                reader.GetInt32(15) == 1));
        }
        return trips;
    }

    private static string AchievementEvaluationCacheKey(string userId) =>
        $"achievement-evaluations:{userId}";

    private void CacheAchievementEvaluations(
        string userId,
        IReadOnlyList<AchievementEvaluation> evaluations)
    {
        long size = 1;
        foreach (var item in evaluations)
            size += (item.Highlights?.Count ?? 0) + (item.Requirements?.Count ?? 0);
        _achievementEvaluationCache.Set(
            AchievementEvaluationCacheKey(userId),
            evaluations,
            new MemoryCacheEntryOptions
            {
                AbsoluteExpirationRelativeToNow = AchievementEvaluationCacheLifetime,
                Size = size,
            });
    }

    /// <summary>
    /// 标记某个用户的成就待重算。同一用户任何时刻只有一个重算循环在跑；
    /// 循环期间的重复标记只置 Dirty，由当前循环结束后再补跑一轮。
    /// </summary>
    /// <remarks>
    /// 只做合并是不够的，必须是严格的按用户单飞：否则「算 A 读到 v1 → 算 B 读到 v2 →
    /// 落库 B 写 v2 → 落库 A 写 v1」会让旧快照覆盖新快照。_writeLock 只序列化写入，
    /// 保护不了这个顺序。
    /// </remarks>
    private void EnqueueAchievementRecompute(string userId)
    {
        // 求值明细随行程/评价输入变化，先失效；新结果会在重算落库后回填。
        _achievementEvaluationCache.Remove(AchievementEvaluationCacheKey(userId));
        var state = _recomputeStates.GetOrAdd(userId, _ => new RecomputeState());
        lock (state.Gate)
        {
            state.Dirty = true;
            if (state.Running) return;
            state.Running = true;
            // 用 Task.Run 而不是直接调用：确保循环体不会在持有 Gate 时同步执行。
            try
            {
                state.Cycle = Task.Run(() => RunRecomputeLoopAsync(userId, state));
            }
            catch (Exception exception)
            {
                // 循环没起来时必须回滚 Running，否则它会永久停在 true：
                // 之后所有入队都只置 Dirty 而不重启循环，该用户的成就再也不会重算。
                // 也不向上抛 —— 调用点在事务提交之后，抛出去会让客户端误以为同步失败。
                state.Running = false;
                _logger?.LogError(
                    exception,
                    "Failed to schedule achievement recompute for user {UserId}",
                    userId);
            }
        }
    }

    private async Task RunRecomputeLoopAsync(string userId, RecomputeState state)
    {
        try
        {
            while (true)
            {
                lock (state.Gate)
                {
                    if (!state.Dirty)
                    {
                        state.Running = false;
                        return;
                    }
                    state.Dirty = false;
                }

                await _recomputeSlots.WaitAsync();
                try
                {
                    var computeStart = Stopwatch.GetTimestamp();
                    var result = await ComputeAchievementsAsync(userId);
                    var computeMs = ElapsedMs(computeStart);
                    await PersistAchievementsAsync(userId, result.Unlocked);
                    CacheAchievementEvaluations(userId, result.Evaluations);
                    if (_logger is not null && computeMs >= _slowSyncMs)
                    {
                        _logger.LogInformation(
                            "Achievement recompute user={UserId} unlocked={Unlocked} computeMs={ComputeMs:F1}",
                            userId,
                            result.Unlocked.Count,
                            computeMs);
                    }
                }
                finally
                {
                    _recomputeSlots.Release();
                }
            }
        }
        catch (Exception exception)
        {
            // Cycle 绝不能以失败告终：成就接口会 await 它，
            // 后台重算失败不该变成用户的请求 500。
            _logger?.LogError(
                exception,
                "Achievement recompute failed for user {UserId}",
                userId);
            lock (state.Gate)
            {
                state.Running = false;
            }
        }
    }

    private sealed record AchievementComputeResult(
        IReadOnlyList<AchievementEvaluation> Unlocked,
        IReadOnlyList<AchievementEvaluation> Evaluations);

    /// <summary>
    /// 只读计算，不持任何锁。三个输入查询共用同一个读事务，避免并发写落在两次查询
    /// 之间而产生混合快照。
    /// </summary>
    private async Task<AchievementComputeResult> ComputeAchievementsAsync(
        string userId)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await ExecuteAsync(connection, "PRAGMA busy_timeout = 30000;");
        await using var transaction = (SqliteTransaction)await connection.BeginTransactionAsync();
        var trips = await GetAchievementTripsAsync(connection, userId, transaction);
        var reviews = await GetAchievementReviewsAsync(connection, userId, transaction);
        var reactions = await GetAchievementReactionsAsync(connection, userId, transaction);
        var totalReviewReactions = await GetAchievementReviewReactionCountAsync(
            connection,
            userId,
            transaction);
        await transaction.CommitAsync();

        var unlocked = new List<AchievementEvaluation>();
        IReadOnlyList<AchievementEvaluation> evaluations = [];
        var totalExperience = 0;
        for (var pass = 0; pass < 8; pass++)
        {
            var context = new AchievementContext(totalExperience, totalReviewReactions);
            // 最高分行程要做前缀二分，代价比普通求值高，只在最后一轮算。
            var evaluated = AchievementEngine.Evaluate(
                trips, reviews, context,
                computePeakTrip: pass == 7,
                sourceReactions: reactions);
            if (pass == 7) evaluations = evaluated;
            unlocked = evaluated
                .Where(item => item.TriggerTripId.HasValue)
                .ToList();
            totalExperience = unlocked.Sum(item => item.Experience);
        }
        return new AchievementComputeResult(unlocked, evaluations);
    }

    /// <summary>
    /// 落库：短写事务，持 _writeLock 以与同步写入串行。
    /// </summary>
    private async Task PersistAchievementsAsync(
        string userId,
        IReadOnlyList<AchievementEvaluation> unlocked)
    {
        await _writeLock.WaitAsync();
        try
        {
            await using var connection = OpenConnection();
            await connection.OpenAsync();
            await ExecuteAsync(connection, "PRAGMA busy_timeout = 30000;");
            await using var transaction = await BeginTransactionWithRetryAsync(connection);
            // 用户可能在计算期间被删除。外键其实是开的，缺了这层判断 INSERT 会抛
            // SqliteException 把整轮 persist 打挂；显式判断存在性让这条竞态变成干净的跳过。
            await using (var delete = connection.CreateCommand())
            {
                delete.Transaction = (SqliteTransaction)transaction;
                delete.CommandText = """
                    DELETE FROM UserAchievements
                    WHERE UserId = $userId
                      AND EXISTS (SELECT 1 FROM AspNetUsers WHERE Id = $userId);
                    """;
                delete.Parameters.AddWithValue("$userId", userId);
                await delete.ExecuteNonQueryAsync();
            }

            foreach (var achievement in unlocked)
            {
                await using var insert = connection.CreateCommand();
                insert.Transaction = (SqliteTransaction)transaction;
                insert.CommandText = """
                    INSERT INTO UserAchievements
                        (UserId, AchievementId, TriggerTripId, PeakTripId, Experience, EvaluatedAt)
                    SELECT $userId, $achievementId, $triggerTripId, $peakTripId,
                           $experience, $evaluatedAt
                    WHERE EXISTS (SELECT 1 FROM AspNetUsers WHERE Id = $userId);
                    """;
                insert.Parameters.AddWithValue("$userId", userId);
                insert.Parameters.AddWithValue("$achievementId", achievement.Id);
                insert.Parameters.AddWithValue("$triggerTripId", achievement.TriggerTripId!.Value);
                insert.Parameters.AddWithValue(
                    "$peakTripId", achievement.PeakTripId ?? achievement.TriggerTripId!.Value);
                insert.Parameters.AddWithValue("$experience", achievement.Experience);
                insert.Parameters.AddWithValue("$evaluatedAt", ToDb(DateTime.Now));
                await insert.ExecuteNonQueryAsync();
            }
            await transaction.CommitAsync();
        }
        finally
        {
            _writeLock.Release();
        }

        // 同步者自己的排行榜没必要等满整个 TTL；全局榜也会因这次同步变化。
        InvalidateStatisticsCache(userId);
    }

    /// <summary>
    /// 等待该用户当前这一轮重算跑完（含循环期间合并进来的追加轮次）。
    /// </summary>
    private async Task WaitForAchievementRecomputeAsync(
        string userId,
        CancellationToken cancellationToken,
        int timeoutMs = Timeout.Infinite)
    {
        if (!_recomputeStates.TryGetValue(userId, out var state)) return;
        var deadline = timeoutMs == Timeout.Infinite
            ? long.MaxValue
            : Stopwatch.GetTimestamp() + (long)(timeoutMs * (Stopwatch.Frequency / 1000.0));
        while (true)
        {
            Task cycle;
            lock (state.Gate)
            {
                cycle = state.Cycle;
            }
            var remainingMs = deadline == long.MaxValue
                ? Timeout.Infinite
                : (int)Math.Max(0, (deadline - Stopwatch.GetTimestamp()) * 1000.0 / Stopwatch.Frequency);
            await cycle.WaitAsync(TimeSpan.FromMilliseconds(remainingMs), cancellationToken);
            lock (state.Gate)
            {
                // 旧循环刚退出、新任务刚接手时 Cycle 会被换掉。此时若直接返回，
                // 拿到的就是重算前的旧成就 —— 得接着等新一轮（总预算仍受 deadline 约束）。
                if (ReferenceEquals(state.Cycle, cycle)) return;
            }
        }
    }

    public async Task RecalculateAllAchievementsAsync(
        CancellationToken cancellationToken = default)
    {
        await using var connection = OpenConnection();
        await connection.OpenAsync(cancellationToken);
        await ExecuteAsync(connection, "PRAGMA busy_timeout = 30000;");
        await using var command = connection.CreateCommand();
        command.CommandText = "SELECT Id FROM AspNetUsers ORDER BY Id;";
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        var userIds = new List<string>();
        while (await reader.ReadAsync(cancellationToken)) userIds.Add(reader.GetString(0));
        await reader.CloseAsync();
        foreach (var userId in userIds)
        {
            cancellationToken.ThrowIfCancellationRequested();
            // 逐用户串行推进：复用单飞状态避免与实时重算双跑，也不会一次性
            // 把所有用户塞进队列击穿并发上限。
            EnqueueAchievementRecompute(userId);
            await WaitForAchievementRecomputeAsync(userId, cancellationToken);
        }
    }

    private async Task<AchievementsResponse> GetAchievementsAsync(
        SqliteConnection connection,
        string userId,
        IReadOnlyList<PublicTrip>? loadedTrips = null)
    {
        var triggers = new Dictionary<string, long>(StringComparer.Ordinal);
        await using (var command = connection.CreateCommand())
        {
            command.CommandText = """
                SELECT AchievementId, TriggerTripId
                FROM UserAchievements WHERE UserId = $userId;
                """;
            command.Parameters.AddWithValue("$userId", userId);
            await using var reader = await command.ExecuteReaderAsync();
            while (await reader.ReadAsync()) triggers[reader.GetString(0)] = reader.GetInt64(1);
        }

        var counts = new Dictionary<string, int>(StringComparer.Ordinal);
        await using (var command = connection.CreateCommand())
        {
            command.CommandText = """
                SELECT AchievementId, COUNT(*)
                FROM UserAchievements GROUP BY AchievementId;
                """;
            await using var reader = await command.ExecuteReaderAsync();
            while (await reader.ReadAsync()) counts[reader.GetString(0)] = reader.GetInt32(1);
        }

        int totalUsers;
        await using (var command = connection.CreateCommand())
        {
            command.CommandText = "SELECT COUNT(*) FROM AspNetUsers;";
            totalUsers = Convert.ToInt32(await command.ExecuteScalarAsync());
        }

        IReadOnlyList<AchievementEvaluation>? evaluations = null;
        if (!_achievementEvaluationCache.TryGetValue(
                AchievementEvaluationCacheKey(userId),
                out evaluations) ||
            evaluations is null)
        {
            var trips = loadedTrips is null
                ? await GetAchievementTripsAsync(connection, userId)
                : loadedTrips
                    .Where(trip => trip.IsRailTrip)
                    .OrderBy(trip => trip.DepartureTime)
                    .ThenBy(trip => trip.TicketId)
                    .ToList();
            var reviews = await GetAchievementReviewsAsync(connection, userId);
            var reactions = await GetAchievementReactionsAsync(connection, userId);
            var totalExperience = await GetAchievementExperienceAsync(connection, userId);
            var totalReviewReactions = await GetAchievementReviewReactionCountAsync(
                connection,
                userId);
            evaluations = AchievementEngine.Evaluate(
                trips,
                reviews,
                new AchievementContext(totalExperience, totalReviewReactions),
                sourceReactions: reactions);
            CacheAchievementEvaluations(userId, evaluations);
        }
        var definitions = evaluations
            .Where(item => !(AchievementEngine.IsHiddenWhenLocked(item.Id) &&
                triggers.GetValueOrDefault(item.Id) == 0))
            .ToList();
        var items = definitions
            .Select((definition, index) => new
            {
                Definition = definition,
                Index = index,
                Trigger = triggers.GetValueOrDefault(definition.Id)
            })
            .OrderByDescending(item => item.Trigger != 0)
            .ThenBy(item => item.Index)
            .Select(item =>
            {
                var unlocked = item.Trigger != 0;
                var hiddenLocked = item.Definition.Hidden && !unlocked;
                var title = hiddenLocked ? "？？？" : item.Definition.Title;
                return new AchievementResponse(
                    item.Definition.Id,
                    item.Definition.Category,
                    item.Definition.CategoryTag,
                    hiddenLocked ? "help_outline" : item.Definition.Icon,
                    title,
                    hiddenLocked ? "隐藏成就，取得后显示" : item.Definition.Description,
                    unlocked ? "unlocked" : "locked",
                    unlocked ? item.Trigger : null,
                    item.Definition.Hidden ? 0 : counts.GetValueOrDefault(item.Definition.Id),
                    hiddenLocked ? null : item.Definition.Progress?.Current,
                    hiddenLocked ? null : item.Definition.Progress?.Target,
                    hiddenLocked ? null : item.Definition.MaxProgress?.Current,
                    hiddenLocked ? null : item.Definition.MaxProgress?.Target,
                    hiddenLocked ? 0 : item.Definition.Experience,
                    hiddenLocked ? 0 : item.Definition.BaseExperience,
                    hiddenLocked ? false : item.Definition.MaxExperienceReached,
                    item.Definition.Hidden,
                    hiddenLocked ? null : item.Definition.Note,
                    hiddenLocked ? null : item.Definition.NarrativeNote,
                    item.Definition.Hidden || item.Definition.Requirements is null
                        ? null
                        : item.Definition.Requirements
                            .Select(requirement => new AchievementRequirementResponse(
                                requirement.Key,
                                requirement.Label,
                                requirement.Completed,
                                requirement.Trip is null
                                    ? null
                                    : ToSummary(requirement.Trip)))
                            .ToList(),
                    item.Definition.Highlights is null
                        ? null
                        : item.Definition.Highlights
                            .Select(highlight => new AchievementTripHighlightResponse(
                                highlight.Label,
                                ToSummary(highlight.Trip)))
                            .ToList(),
                    AchievementTitlePinyin(title));
            })
            .ToList();
        return new AchievementsResponse(totalUsers, items);
    }

    private static string? AchievementTitlePinyin(string title)
    {
        var pinyin = NPinyin.Pinyin.GetPinyin(title ?? string.Empty);
        if (string.IsNullOrWhiteSpace(pinyin)) return null;
        var compact = new string(pinyin.Where(c => !char.IsWhiteSpace(c)).ToArray());
        return compact.Length == 0 ? null : compact.ToLowerInvariant();
    }

    private static async Task<int> GetAchievementExperienceAsync(
        SqliteConnection connection,
        string userId,
        SqliteTransaction? transaction = null)
    {
        await using var command = connection.CreateCommand();
        command.Transaction = transaction;
        command.CommandText = """
            SELECT COALESCE(SUM(Experience), 0)
            FROM UserAchievements
            WHERE UserId = $userId;
            """;
        command.Parameters.AddWithValue("$userId", userId);
        return Convert.ToInt32(await command.ExecuteScalarAsync());
    }

    private static async Task<int> GetAchievementReviewReactionCountAsync(
        SqliteConnection connection,
        string userId,
        SqliteTransaction? transaction = null)
    {
        await using var command = connection.CreateCommand();
        command.Transaction = transaction;
        command.CommandText = """
            SELECT COUNT(*)
            FROM EntityReviewReactions reaction
            JOIN EntityReviews review ON review.Id = reaction.ReviewId
            WHERE review.UserId = $userId;
            """;
        command.Parameters.AddWithValue("$userId", userId);
        return Convert.ToInt32(await command.ExecuteScalarAsync());
    }

    private static async Task<IReadOnlyList<AchievementReview>> GetAchievementReviewsAsync(
        SqliteConnection connection,
        string userId,
        SqliteTransaction? transaction = null)
    {
        await using var command = connection.CreateCommand();
        command.Transaction = transaction;
        command.CommandText = """
            SELECT Id, EntityType, EntityKey, CreatedAt, COALESCE(TripId, SecondTripId)
            FROM EntityReviews
            WHERE UserId = $userId
            ORDER BY CreatedAt, Id;
            """;
        command.Parameters.AddWithValue("$userId", userId);
        var reviews = new List<AchievementReview>();
        await using var reader = await command.ExecuteReaderAsync();
        while (await reader.ReadAsync())
            reviews.Add(new AchievementReview(
                reader.GetInt64(0),
                reader.GetString(1),
                reader.GetString(2),
                FromDb(reader.GetString(3)),
                reader.IsDBNull(4) ? null : reader.GetInt64(4)));
        return reviews;
    }

    /// <summary>用户评价收到的全部回复，按时间排序；TripId 取所属评价的第一程。</summary>
    private static async Task<IReadOnlyList<AchievementReaction>> GetAchievementReactionsAsync(
        SqliteConnection connection,
        string userId,
        SqliteTransaction? transaction = null)
    {
        await using var command = connection.CreateCommand();
        command.Transaction = transaction;
        command.CommandText = """
            SELECT reaction.ReviewId, reaction.CreatedAt,
                   COALESCE(review.TripId, review.SecondTripId)
            FROM EntityReviewReactions reaction
            JOIN EntityReviews review ON review.Id = reaction.ReviewId
            WHERE review.UserId = $userId
            ORDER BY reaction.CreatedAt, reaction.ReviewId, reaction.UserId;
            """;
        command.Parameters.AddWithValue("$userId", userId);
        var reactions = new List<AchievementReaction>();
        await using var reader = await command.ExecuteReaderAsync();
        while (await reader.ReadAsync())
            reactions.Add(new AchievementReaction(
                reader.GetInt64(0),
                FromDb(reader.GetString(1)),
                reader.IsDBNull(2) ? null : reader.GetInt64(2)));
        return reactions;
    }

    /// <summary>
    /// 实体综合星级：同一用户的多条评价先合并成一张选票（取均值），再按
    /// 该用户最近一条评价的发布时间衰减加权。这样一个人反复评价不会把
    /// 星级刷高，老评价也会随时间淡出。
    /// </summary>
    private const double EntityRatingHalfLifeDays = 180.0;

    private sealed class EntityRatingAccumulator
    {
        public Dictionary<string, EntityRaterVotes> Users { get; } =
            new(StringComparer.Ordinal);
        public int ReviewCount { get; set; }
    }

    private sealed class EntityRaterVotes
    {
        public int Sum { get; set; }
        public int Count { get; set; }
        public DateTime LatestAt { get; set; }
    }

    /// <summary>某个要素的综合星级、评价条数与参与评价的人数。</summary>
    private readonly record struct EntityRatingAggregate(
        double Average,
        int ReviewCount,
        int RaterCount);

    private static EntityRatingAggregate FinalizeRating(
        EntityRatingAccumulator accumulator,
        DateTime now)
    {
        double weightedSum = 0;
        double weightSum = 0;
        foreach (var votes in accumulator.Users.Values)
        {
            var rating = (double)votes.Sum / votes.Count;
            var ageDays = Math.Max(0.0, (now - votes.LatestAt).TotalDays);
            var weight = Math.Pow(0.5, ageDays / EntityRatingHalfLifeDays);
            weightedSum += rating * weight;
            weightSum += weight;
        }
        var average = weightSum > 0 ? weightedSum / weightSum : 0.0;
        return new EntityRatingAggregate(
            average,
            accumulator.ReviewCount,
            accumulator.Users.Count);
    }

    /// <summary>
    /// 按「要素类别 + 归一化名称」汇总评价星级。EntityKey 是评价时页面传入的
    /// 原始名称，大小写与空白可能和排行榜里的写法不同，因此两侧都归一化后再匹配。
    /// </summary>
    private static async Task<Dictionary<string, EntityRatingAggregate>> GetEntityRatingAggregatesAsync(
        SqliteConnection connection)
    {
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT lower(EntityType), EntityKey, UserId, Rating, CreatedAt
            FROM EntityReviews;
            """;
        var accumulators = new Dictionary<string, EntityRatingAccumulator>(StringComparer.Ordinal);
        var now = DateTime.UtcNow;
        await using var reader = await command.ExecuteReaderAsync();
        while (await reader.ReadAsync())
        {
            var type = reader.GetString(0);
            if (!IsRatedElementType(type)) continue;
            var lookupKey = RatingLookupKey(type, reader.GetString(1));
            if (lookupKey is null) continue;
            if (!accumulators.TryGetValue(lookupKey, out var accumulator))
                accumulators[lookupKey] = accumulator = new EntityRatingAccumulator();
            AccumulateRating(
                accumulator,
                reader.GetString(2),
                reader.GetInt32(3),
                ParseDbTimestamp(reader.GetString(4)));
        }
        return accumulators.ToDictionary(
            item => item.Key,
            item => FinalizeRating(item.Value, now),
            StringComparer.Ordinal);
    }

    private static void AccumulateRating(
        EntityRatingAccumulator accumulator,
        string userId,
        int rating,
        DateTime createdAt)
    {
        accumulator.ReviewCount++;
        if (!accumulator.Users.TryGetValue(userId, out var votes))
            accumulator.Users[userId] = votes = new EntityRaterVotes();
        votes.Sum += rating;
        votes.Count++;
        if (createdAt > votes.LatestAt) votes.LatestAt = createdAt;
    }

    /// <summary>单个实体的综合星级；没有评价时平均星级为 null。</summary>
    public async Task<EntityRatingResponse> GetEntityRatingAsync(string type, string key)
    {
        var normalizedType = type.Trim().ToLowerInvariant();
        var lookupKey = IsRatedElementType(normalizedType)
            ? RatingLookupKey(normalizedType, key)
            : null;
        if (lookupKey is null)
            return new EntityRatingResponse(type, key, null, 0, 0);

        await using var connection = OpenConnection();
        await connection.OpenAsync();
        await using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT EntityKey, UserId, Rating, CreatedAt
            FROM EntityReviews
            WHERE lower(EntityType) = $type;
            """;
        command.Parameters.AddWithValue("$type", normalizedType);
        var accumulator = new EntityRatingAccumulator();
        await using var reader = await command.ExecuteReaderAsync();
        while (await reader.ReadAsync())
        {
            if (RatingLookupKey(normalizedType, reader.GetString(0)) != lookupKey)
                continue;
            AccumulateRating(
                accumulator,
                reader.GetString(1),
                reader.GetInt32(2),
                ParseDbTimestamp(reader.GetString(3)));
        }
        if (accumulator.ReviewCount == 0)
            return new EntityRatingResponse(type, key, null, 0, 0);
        var aggregate = FinalizeRating(accumulator, DateTime.UtcNow);
        return new EntityRatingResponse(
            type,
            key,
            aggregate.Average,
            aggregate.ReviewCount,
            aggregate.RaterCount);
    }

    private static bool IsRatedElementType(string type) =>
        type is "station" or "route" or "train" or "rollingstock" or "company";

    private static string? RatingLookupKey(string type, string name)
    {
        var normalized = NormalizeEntity(name);
        return normalized.Length == 0 ? null : $"{type}\u001f{normalized}";
    }

    private static IReadOnlyList<ElementRankingEntry> RankElements(
        IReadOnlyDictionary<string, int> counts,
        IReadOnlyDictionary<string, EntityRatingAggregate> ratings,
        string entityType)
    {
        var ordered = counts
            .OrderByDescending(item => item.Value)
            .ThenBy(item => item.Key, StringComparer.Ordinal)
            .Take(LeaderboardSize)
            .ToList();
        var entries = new List<ElementRankingEntry>(ordered.Count);
        var rank = 0;
        int? previousCount = null;
        for (var index = 0; index < ordered.Count; index++)
        {
            var item = ordered[index];
            // 并列名次：次数相同共享名次，下一位按位次跳号（1、2、2、4）。
            if (previousCount != item.Value) rank = index + 1;
            previousCount = item.Value;
            var lookupKey = RatingLookupKey(entityType, item.Key);
            var average = lookupKey is not null &&
                          ratings.TryGetValue(lookupKey, out var aggregate)
                ? aggregate.Average
                : (double?)null;
            entries.Add(new ElementRankingEntry(rank, item.Key, item.Value, average));
        }
        return entries;
    }

    private static void Increment(IDictionary<string, int> counts, string name)
    {
        if (name.Length == 0) return;
        counts[name] = counts.TryGetValue(name, out var count) ? count + 1 : 1;
    }

    private static IReadOnlyList<string> ParseRouteNames(string json)
    {
        return ParseRouteSegments(json)
            .Select(segment => segment.RouteName)
            .ToList();
    }

    private static IReadOnlyList<TripRouteSegment> ParseRouteSegments(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            if (document.RootElement.ValueKind != JsonValueKind.Array) return [];
            return document.RootElement.EnumerateArray()
                .Where(item => item.ValueKind == JsonValueKind.Object &&
                    item.TryGetProperty("routeName", out var name) &&
                    name.ValueKind == JsonValueKind.String)
                .Select(item =>
                {
                    var routeName = item.GetProperty("routeName").GetString()?.Trim() ?? string.Empty;
                    var fromStation = item.TryGetProperty("fromStation", out var from) &&
                        from.ValueKind == JsonValueKind.String
                        ? from.GetString()?.Trim() ?? string.Empty
                        : string.Empty;
                    var toStation = item.TryGetProperty("toStation", out var to) &&
                        to.ValueKind == JsonValueKind.String
                        ? to.GetString()?.Trim() ?? string.Empty
                        : string.Empty;
                    return new TripRouteSegment(routeName, fromStation, toStation);
                })
                .Where(segment => segment.RouteName.Length > 0)
                .ToList();
        }
        catch (JsonException)
        {
            return [];
        }
    }

    private static string NormalizeRouteName(string value) =>
        Regex.Replace(
            value.Trim().ToLowerInvariant(),
            "(?:铁路|线)$",
            string.Empty);

    private static string NormalizeStation(string value) =>
        Regex.Replace(value.Trim().ToLowerInvariant(), "\\s+|站$", string.Empty);

    private sealed record TripRouteSegment(
        string RouteName,
        string FromStation,
        string ToStation);

    private sealed record StatisticsTrip(
        PublicTrip Trip,
        PublicUser User,
        DateTime TravelDate,
        IReadOnlyList<string> RouteNames);

    private static UserProfile ReadProfile(SqliteDataReader reader) => new(
        reader.GetString(0),
        reader.IsDBNull(1) ? string.Empty : reader.GetString(1),
        reader.IsDBNull(2) ? "RailLog 用户" : reader.GetString(2),
        NullableString(reader, 3), NullableString(reader, 4), reader.GetInt32(5) == 1);

    private static async Task EnsureColumnAsync(
        SqliteConnection connection, string table, string column, string definition)
    {
        await using var check = connection.CreateCommand();
        check.CommandText = $"PRAGMA table_info(\"{table}\");";
        await using var reader = await check.ExecuteReaderAsync();
        while (await reader.ReadAsync())
        {
            if (string.Equals(reader.GetString(1), column, StringComparison.OrdinalIgnoreCase)) return;
        }
        await reader.CloseAsync();
        await ExecuteAsync(connection, $"ALTER TABLE \"{table}\" ADD COLUMN \"{column}\" {definition};");
    }

    private static async Task DropColumnIfExistsAsync(
        SqliteConnection connection, string table, string column)
    {
        await using var check = connection.CreateCommand();
        check.CommandText = $"PRAGMA table_info(\"{table}\");";
        await using var reader = await check.ExecuteReaderAsync();
        var exists = false;
        while (await reader.ReadAsync())
        {
            if (string.Equals(reader.GetString(1), column, StringComparison.OrdinalIgnoreCase))
            {
                exists = true;
                break;
            }
        }
        await reader.CloseAsync();
        if (exists)
            await ExecuteAsync(connection, $"ALTER TABLE \"{table}\" DROP COLUMN \"{column}\";");
    }

    private static async Task ExecuteAsync(SqliteConnection connection, string sql)
    {
        await using var command = connection.CreateCommand();
        command.CommandText = sql;
        await command.ExecuteNonQueryAsync();
    }
}

public sealed record StoredVerificationCode(
    string Id,
    string CodeHash,
    DateTime ExpiresAt,
    int AttemptCount);
