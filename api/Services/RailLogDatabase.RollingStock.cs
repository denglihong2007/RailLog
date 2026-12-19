using Microsoft.Data.Sqlite;
using RailLog.API.Models;

namespace RailLog.API.Services;

// 管理员对全站行程「车型/编组」原始串做批量查找替换。原始串存在
// TripRecords.RollingStock，是用户自己填写的自由文本；这里只做字面替换，
// 不解析车型。
//
// 替换写回时必须同时推进每个受影响用户的同步版本，否则客户端永远拉不到
// 修正后的记录——这正是普通 SQL 批量 UPDATE 不够用的地方。
public sealed partial class RailLogDatabase
{
    /// <summary>与后台单条行程编辑保持同一上限（见 ValidateAdminTrip）。</summary>
    private const int RollingStockMaxLength = 100;

    /// <summary>预览最多返回多少个不同的原始串；总数仍按全量统计。</summary>
    private const int RollingStockPreviewLimit = 200;

    /// <summary>浏览列表每页上限。</summary>
    private const int RollingStockPageMaxSize = 200;

    /// <summary>
    /// 车型查询专用的连接：注册匹配与替换函数，让大小写是否敏感成为参数，
    /// 而不是散落在每条 SQL 里。SQLite 自带的 replace() 只做大小写敏感替换，
    /// lower() 又只处理 ASCII，因此统一交给 CLR 的 StringComparison。
    /// </summary>
    private SqliteConnection OpenRollingStockConnection()
    {
        var connection = new SqliteConnection(_connectionString);
        connection.CreateFunction<string?, string?, long, long>(
            "rolling_stock_contains",
            RollingStockContains,
            isDeterministic: true);
        connection.CreateFunction<string?, string?, string?, long, string?>(
            "rolling_stock_replace",
            ReplaceRollingStockValue,
            isDeterministic: true);
        return connection;
    }

    private static long RollingStockContains(
        string? value, string? find, long caseSensitive)
    {
        if (value is null || string.IsNullOrEmpty(find)) return 0;
        return value.Contains(
            find,
            caseSensitive == 1
                ? StringComparison.Ordinal
                : StringComparison.OrdinalIgnoreCase)
            ? 1
            : 0;
    }

    private static string? ReplaceRollingStockValue(
        string? value, string? find, string? replacement, long caseSensitive)
    {
        if (value is null || string.IsNullOrEmpty(find)) return value;
        return value.Replace(
            find,
            replacement ?? string.Empty,
            caseSensitive == 1
                ? StringComparison.Ordinal
                : StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>
    /// 浏览全站车型/编组原始串。query 为空时返回使用最多的值；查询本身
    /// 不区分大小写，方便管理员按习惯输入。已软删除的行程也计入。
    /// </summary>
    public async Task<AdminRollingStockPage> GetAdminRollingStocksAsync(
        string? query, int offset, int limit)
    {
        var search = query ?? string.Empty;
        offset = Math.Max(0, offset);
        limit = Math.Clamp(limit, 1, RollingStockPageMaxSize);

        await using var connection = OpenRollingStockConnection();
        await connection.OpenAsync();

        long totalValues;
        long totalTrips;
        long totalUsers;
        await using (var totals = connection.CreateCommand())
        {
            totals.CommandText = """
                SELECT COUNT(DISTINCT RollingStock), COUNT(*), COUNT(DISTINCT UserId)
                FROM TripRecords
                WHERE RollingStock IS NOT NULL
                  AND ($query = '' OR rolling_stock_contains(RollingStock, $query, 0) = 1);
                """;
            totals.Parameters.AddWithValue("$query", search);
            await using var reader = await totals.ExecuteReaderAsync();
            await reader.ReadAsync();
            totalValues = reader.GetInt64(0);
            totalTrips = reader.GetInt64(1);
            totalUsers = reader.GetInt64(2);
        }

        var items = new List<AdminRollingStockItem>();
        if (totalValues > 0)
        {
            await using var command = connection.CreateCommand();
            command.CommandText = """
                SELECT RollingStock, COUNT(*) AS TripCount,
                       COUNT(DISTINCT UserId) AS UserCount,
                       SUM(CASE WHEN DeletedAt IS NOT NULL THEN 1 ELSE 0 END)
                FROM TripRecords
                WHERE RollingStock IS NOT NULL
                  AND ($query = '' OR rolling_stock_contains(RollingStock, $query, 0) = 1)
                GROUP BY RollingStock
                ORDER BY TripCount DESC, RollingStock ASC
                LIMIT $limit OFFSET $offset;
                """;
            command.Parameters.AddWithValue("$query", search);
            command.Parameters.AddWithValue("$limit", limit);
            command.Parameters.AddWithValue("$offset", offset);
            await using var reader = await command.ExecuteReaderAsync();
            while (await reader.ReadAsync())
            {
                items.Add(new AdminRollingStockItem(
                    reader.GetString(0),
                    reader.GetInt64(1),
                    reader.GetInt64(2),
                    reader.GetInt64(3)));
            }
        }

        return new AdminRollingStockPage(totalValues, totalTrips, totalUsers, items);
    }

    /// <summary>
    /// 在全站车型原始串里查找替换。DryRun 只统计与预览，不写库；
    /// 正式执行时按用户逐个推进同步版本，并把改动汇总成一条通知。
    /// </summary>
    public async Task<(AdminRollingStockReplaceResult? Result, string? Error)>
        ReplaceAdminRollingStocksAsync(AdminRollingStockReplaceRequest request)
    {
        // find/replace 刻意不 Trim：删除多余空格本身就是常见用法。
        var find = request.Find ?? string.Empty;
        var replacement = request.Replace ?? string.Empty;
        if (find.Length is < 1 or > RollingStockMaxLength)
            return (null, "查找内容应为 1 至 100 个字符");
        if (replacement.Length > RollingStockMaxLength)
            return (null, "替换内容最多 100 个字符");
        if (string.Equals(find, replacement, StringComparison.Ordinal))
            return (null, "查找内容与替换内容相同");
        var caseSensitive = request.CaseSensitive ? 1L : 0L;

        var affectedUserIds = new List<string>();
        var notifiedUsers = 0L;
        long changedTripRows = 0;
        AdminRollingStockReplaceResult result;
        await _writeLock.WaitAsync();
        try
        {
            await using var connection = OpenRollingStockConnection();
            await connection.OpenAsync();
            await using var transaction = await BeginTransactionWithRetryAsync(connection);

            long totalValues;
            long totalTrips;
            long totalUsers;
            long deletedTrips;
            await using (var totals = connection.CreateCommand())
            {
                totals.Transaction = transaction;
                totals.CommandText = """
                    SELECT COUNT(DISTINCT RollingStock), COUNT(*), COUNT(DISTINCT UserId),
                           COALESCE(SUM(CASE WHEN DeletedAt IS NOT NULL THEN 1 ELSE 0 END), 0)
                    FROM TripRecords
                    WHERE RollingStock IS NOT NULL
                      AND rolling_stock_contains(RollingStock, $find, $case) = 1;
                    """;
                totals.Parameters.AddWithValue("$find", find);
                totals.Parameters.AddWithValue("$case", caseSensitive);
                await using var reader = await totals.ExecuteReaderAsync();
                await reader.ReadAsync();
                totalValues = reader.GetInt64(0);
                totalTrips = reader.GetInt64(1);
                totalUsers = reader.GetInt64(2);
                deletedTrips = reader.GetInt64(3);
            }

            // 预览列表在正式执行时同样返回，作为「这次改了哪些串」的记录。
            var items = new List<AdminRollingStockReplaceValue>();
            if (totalValues > 0)
            {
                await using var preview = connection.CreateCommand();
                preview.Transaction = transaction;
                preview.CommandText = """
                    SELECT RollingStock, COUNT(*) AS TripCount,
                           COUNT(DISTINCT UserId) AS UserCount,
                           SUM(CASE WHEN DeletedAt IS NOT NULL THEN 1 ELSE 0 END) AS DeletedCount,
                           CASE WHEN trim(rolling_stock_replace(
                                         RollingStock, $find, $replace, $case)) = ''
                                THEN NULL
                                ELSE rolling_stock_replace(
                                         RollingStock, $find, $replace, $case)
                           END AS ResultValue
                    FROM TripRecords
                    WHERE RollingStock IS NOT NULL
                      AND rolling_stock_contains(RollingStock, $find, $case) = 1
                    GROUP BY RollingStock
                    ORDER BY TripCount DESC, RollingStock ASC
                    LIMIT $limit;
                    """;
                preview.Parameters.AddWithValue("$find", find);
                preview.Parameters.AddWithValue("$replace", replacement);
                preview.Parameters.AddWithValue("$case", caseSensitive);
                preview.Parameters.AddWithValue("$limit", RollingStockPreviewLimit);
                await using var reader = await preview.ExecuteReaderAsync();
                while (await reader.ReadAsync())
                {
                    items.Add(new AdminRollingStockReplaceValue(
                        reader.GetString(0),
                        NullableString(reader, 4),
                        reader.GetInt64(1),
                        reader.GetInt64(2),
                        reader.GetInt64(3)));
                }
            }

            if (totalTrips > 0)
            {
                // 替换后不能超过单条行程编辑的长度上限。
                string? tooLongValue = null;
                await using (var tooLong = connection.CreateCommand())
                {
                    tooLong.Transaction = transaction;
                    tooLong.CommandText = """
                        SELECT RollingStock FROM TripRecords
                        WHERE RollingStock IS NOT NULL
                          AND rolling_stock_contains(RollingStock, $find, $case) = 1
                          AND length(rolling_stock_replace(
                                      RollingStock, $find, $replace, $case))
                              > $maxLength
                        LIMIT 1;
                        """;
                    tooLong.Parameters.AddWithValue("$find", find);
                    tooLong.Parameters.AddWithValue("$replace", replacement);
                    tooLong.Parameters.AddWithValue("$case", caseSensitive);
                    tooLong.Parameters.AddWithValue("$maxLength", RollingStockMaxLength);
                    tooLongValue = await tooLong.ExecuteScalarAsync() as string;
                }
                if (tooLongValue is not null)
                {
                    await transaction.RollbackAsync();
                    var tooLongResult = ReplaceRollingStockValue(
                        tooLongValue, find, replacement, caseSensitive);
                    return (null,
                        $"替换后「{Truncate(tooLongResult, 40)}」会超过 " +
                        $"{RollingStockMaxLength} 个字符，请缩短替换内容");
                }
            }

            if (request.DryRun || totalTrips == 0)
            {
                await transaction.RollbackAsync();
            }
            else
            {
                var users = new List<(string UserId, long ActiveCount)>();
                await using (var userQuery = connection.CreateCommand())
                {
                    userQuery.Transaction = transaction;
                    userQuery.CommandText = """
                        SELECT UserId,
                               SUM(CASE WHEN DeletedAt IS NULL THEN 1 ELSE 0 END)
                        FROM TripRecords
                        WHERE RollingStock IS NOT NULL
                          AND rolling_stock_contains(RollingStock, $find, $case) = 1
                          AND rolling_stock_replace(RollingStock, $find, $replace, $case) <> RollingStock
                        GROUP BY UserId
                        ORDER BY UserId ASC;
                        """;
                    userQuery.Parameters.AddWithValue("$find", find);
                    userQuery.Parameters.AddWithValue("$replace", replacement);
                    userQuery.Parameters.AddWithValue("$case", caseSensitive);
                    await using var reader = await userQuery.ExecuteReaderAsync();
                    while (await reader.ReadAsync())
                        users.Add((reader.GetString(0), reader.GetInt64(1)));
                }

                var now = DateTime.Now;
                var updatedAt = ToDb(now);
                var serverUpdatedAt = ToDbUtc(DateTime.UtcNow);
                foreach (var (userId, activeCount) in users)
                {
                    var version = await AllocateSyncVersionAsync(
                        connection, userId, transaction);
                    await using var update = connection.CreateCommand();
                    update.Transaction = transaction;
                    update.CommandText = """
                        UPDATE TripRecords SET
                            RollingStock = CASE
                                WHEN trim(rolling_stock_replace(
                                              RollingStock, $find, $replace, $case)) = ''
                                THEN NULL
                                ELSE rolling_stock_replace(
                                         RollingStock, $find, $replace, $case)
                            END,
                            UpdatedAt = $updatedAt,
                            ServerUpdatedAt = $serverUpdatedAt,
                            SyncVersion = $syncVersion
                        WHERE UserId = $userId
                          AND RollingStock IS NOT NULL
                          AND rolling_stock_contains(RollingStock, $find, $case) = 1
                          AND rolling_stock_replace(RollingStock, $find, $replace, $case) <> RollingStock;
                        """;
                    update.Parameters.AddWithValue("$find", find);
                    update.Parameters.AddWithValue("$replace", replacement);
                    update.Parameters.AddWithValue("$case", caseSensitive);
                    update.Parameters.AddWithValue("$updatedAt", updatedAt);
                    update.Parameters.AddWithValue("$serverUpdatedAt", serverUpdatedAt);
                    update.Parameters.AddWithValue("$syncVersion", version);
                    update.Parameters.AddWithValue("$userId", userId);
                    var changedRows = await update.ExecuteNonQueryAsync();
                    changedTripRows += changedRows;
                    if (changedRows > 0)
                        affectedUserIds.Add(userId);

                    // 只改到已删除行程的用户不通知：他们在 App 里看不到这些记录。
                    if (request.NotifyUsers && activeCount > 0)
                    {
                        var message = replacement.Length == 0
                            ? $"系统修正了你的 {activeCount} 条行程的车型/编组记录：" +
                              $"已删除「{Truncate(find, 40)}」。"
                            : $"系统修正了你的 {activeCount} 条行程的车型/编组记录：" +
                              $"「{Truncate(find, 40)}」已统一为「{Truncate(replacement, 40)}」。";
                        await AddNotificationAsync(
                            connection,
                            transaction,
                            userId,
                            "trip_updated",
                            "系统",
                            message);
                        notifiedUsers++;
                    }
                }

                await transaction.CommitAsync();
            }

            result = new AdminRollingStockReplaceResult(
                // 只有真的改动了行程才算「已应用」：替换串与原串相同时不应报成功、
                // 也不该给用户推送「已修正」的通知。
                Applied: !request.DryRun && changedTripRows > 0,
                TotalValues: totalValues,
                TotalTrips: totalTrips,
                TotalUsers: totalUsers,
                DeletedTrips: deletedTrips,
                NotifiedUsers: notifiedUsers,
                Truncated: totalValues > items.Count,
                Items: items);
        }
        finally
        {
            _writeLock.Release();
        }

        // 车型参与成就与排行榜统计，改完要在持锁之外补算。
        foreach (var userId in affectedUserIds)
        {
            EnqueueAchievementRecompute(userId);
            InvalidateStatisticsCache(userId);
        }

        return (result, null);
    }
}
