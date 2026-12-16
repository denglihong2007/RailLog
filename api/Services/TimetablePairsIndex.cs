using System.Globalization;
using Microsoft.Data.Sqlite;

namespace RailLog.API.Services;

/// <summary>
/// 历史时刻表库的派生索引：每个快照旁边生成一个只含 <c>pairs</c> 表的小库，
/// 避免每次查询都对 <c>stops</c> 全表重做号对归一化。
/// <para>
/// 放在 <c>timetables/.index/{version}.pairs.db</c>，首次查询时按需生成，
/// 之后直接复用；原发布库文件保持原样不动。索引里记录了源库大小，
/// 发布库被重新同步覆盖后会因大小不符自动重建。
/// </para>
/// </summary>
internal static class TimetablePairsIndex
{
    public const int SchemaVersion = 1;

    private const string DirectoryName = ".index";
    private const string Extension = ".pairs.db";
    private const string SchemaVersionKey = "schema_version";
    private const string SourceSizeKey = "source_size";

    public static string ResolveDirectory(IWebHostEnvironment environment) =>
        Path.Combine(TimetableDatabasePath.ResolveDirectory(environment), DirectoryName);

    public static string ResolvePath(IWebHostEnvironment environment, string version) =>
        Path.Combine(ResolveDirectory(environment), version + Extension);

    public static async Task<bool> IsCurrentAsync(
        string indexPath,
        long sourceSize,
        CancellationToken cancellationToken)
    {
        if (!File.Exists(indexPath)) return false;
        try
        {
            await using var connection = new SqliteConnection(new SqliteConnectionStringBuilder
            {
                DataSource = indexPath,
                Mode = SqliteOpenMode.ReadOnly,
                Pooling = false,
            }.ToString());
            await connection.OpenAsync(cancellationToken);

            await using var command = connection.CreateCommand();
            command.CommandText =
                "SELECT key, value FROM meta WHERE key IN ('schema_version', 'source_size')";
            string? schemaVersion = null;
            string? storedSourceSize = null;
            await using var reader = await command.ExecuteReaderAsync(cancellationToken);
            while (await reader.ReadAsync(cancellationToken))
            {
                var key = reader.GetString(0);
                var value = reader.GetString(1);
                if (key == SchemaVersionKey) schemaVersion = value;
                else if (key == SourceSizeKey) storedSourceSize = value;
            }

            return schemaVersion == SchemaVersion.ToString(CultureInfo.InvariantCulture)
                   && storedSourceSize == sourceSize.ToString(CultureInfo.InvariantCulture);
        }
        catch (Exception exception) when (
            exception is SqliteException or IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    public static async Task BuildAsync(
        string sourcePath,
        string destinationPath,
        string version,
        long sourceSize,
        CancellationToken cancellationToken)
    {
        var directory = Path.GetDirectoryName(destinationPath)
                        ?? throw new InvalidOperationException("Index path has no directory.");
        Directory.CreateDirectory(directory);
        var tempPath = Path.Combine(directory, $".{version}.{Guid.NewGuid():N}.tmp");

        try
        {
            await using (var source = new SqliteConnection(new SqliteConnectionStringBuilder
            {
                DataSource = sourcePath,
                Mode = SqliteOpenMode.ReadOnly,
                Pooling = false,
            }.ToString()))
            {
                await source.OpenAsync(cancellationToken);

                await using var target = new SqliteConnection(new SqliteConnectionStringBuilder
                {
                    DataSource = tempPath,
                    Mode = SqliteOpenMode.ReadWriteCreate,
                    Pooling = false,
                }.ToString());
                await target.OpenAsync(cancellationToken);

                await using (var pragma = target.CreateCommand())
                {
                    pragma.CommandText = "PRAGMA journal_mode = OFF; PRAGMA synchronous = OFF;";
                    await pragma.ExecuteNonQueryAsync(cancellationToken);
                }

                await using (var schema = target.CreateCommand())
                {
                    schema.CommandText = """
                        CREATE TABLE pairs (
                            code1 TEXT NOT NULL,
                            code2 TEXT NOT NULL,
                            winner TEXT NOT NULL,
                            PRIMARY KEY (code1, code2)
                        );
                        CREATE TABLE meta (
                            key TEXT PRIMARY KEY,
                            value TEXT NOT NULL
                        );
                        """;
                    await schema.ExecuteNonQueryAsync(cancellationToken);
                }

                await using (var transaction = target.BeginTransaction())
                await using (var insert = target.CreateCommand())
                {
                    insert.Transaction = transaction;
                    insert.CommandText =
                        "INSERT INTO pairs (code1, code2, winner) VALUES (@code1, @code2, @winner);";
                    var code1Parameter = insert.Parameters.Add("@code1", SqliteType.Text);
                    var code2Parameter = insert.Parameters.Add("@code2", SqliteType.Text);
                    var winnerParameter = insert.Parameters.Add("@winner", SqliteType.Text);

                    await using var read = source.CreateCommand();
                    read.CommandText = $"""
                        WITH {TrainTimetableService.PairsCteFromTrains}
                        SELECT code1, code2, winner FROM pairs;
                        """;
                    await using var reader = await read.ExecuteReaderAsync(cancellationToken);
                    while (await reader.ReadAsync(cancellationToken))
                    {
                        code1Parameter.Value = reader.GetString(0);
                        code2Parameter.Value = reader.GetString(1);
                        winnerParameter.Value = reader.GetString(2);
                        await insert.ExecuteNonQueryAsync(cancellationToken);
                    }

                    await transaction.CommitAsync(cancellationToken);
                }

                await using (var indexes = target.CreateCommand())
                {
                    indexes.CommandText = """
                        CREATE INDEX idx_pairs_winner ON pairs (winner);
                        CREATE INDEX idx_pairs_code2 ON pairs (code2);
                        """;
                    await indexes.ExecuteNonQueryAsync(cancellationToken);
                }

                await using (var meta = target.CreateCommand())
                {
                    meta.CommandText =
                        "INSERT INTO meta (key, value) VALUES " +
                        "('schema_version', @schema), ('source_size', @size);";
                    meta.Parameters.AddWithValue(
                        "@schema",
                        SchemaVersion.ToString(CultureInfo.InvariantCulture));
                    meta.Parameters.AddWithValue(
                        "@size",
                        sourceSize.ToString(CultureInfo.InvariantCulture));
                    await meta.ExecuteNonQueryAsync(cancellationToken);
                }
            }

            File.Move(tempPath, destinationPath, overwrite: true);
        }
        finally
        {
            TryDelete(tempPath);
            TryDelete(tempPath + "-journal");
        }
    }

    public static void Delete(IWebHostEnvironment environment, string version) =>
        TryDelete(ResolvePath(environment, version));

    private static void TryDelete(string path)
    {
        try
        {
            if (File.Exists(path)) File.Delete(path);
        }
        catch (Exception exception) when (
            exception is IOException or UnauthorizedAccessException)
        {
            // 索引只是缓存；删不掉时下次会按源库大小校验并重建。
        }
    }
}
