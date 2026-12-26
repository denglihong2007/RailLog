using Microsoft.Extensions.Options;
using RailLog.API.Models;

namespace RailLog.API.Services;

public sealed class AnnualReportPrecomputeService(
    RailLogDatabase database,
    AnnualReportNarrativeService narratives,
    IOptions<AnnualReportOptions> options,
    ILogger<AnnualReportPrecomputeService> logger) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        var batch = options.Value.Batch;
        if (!batch.Enabled) return;

        if (!batch.RunOnStartup)
        {
            try
            {
                await Task.Delay(
                    DelayUntilNextRun(DateTime.Now, batch.Hour, batch.Minute),
                    stoppingToken);
            }
            catch (OperationCanceledException)
            {
                return;
            }
        }

        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                var now = DateTime.Now;
                if (!batch.OnlyInJanuary || now.Month == 1 || batch.ReportYear is not null)
                {
                    var year = ResolveReportYear(now, batch);
                    var count = await RunOnceAsync(year, stoppingToken);
                    logger.LogInformation(
                        "Annual report precompute finished for {Year}: {Count} users.",
                        year,
                        count);
                }
            }
            catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
            {
                break;
            }
            catch (Exception exception)
            {
                logger.LogError(exception, "Annual report precompute failed.");
            }

            try
            {
                await Task.Delay(
                    DelayUntilNextRun(DateTime.Now, batch.Hour, batch.Minute),
                    stoppingToken);
            }
            catch (OperationCanceledException)
            {
                break;
            }
        }
    }

    public async Task<int> RunOnceAsync(int year, CancellationToken cancellationToken = default)
    {
        var batch = options.Value.Batch;
        var userIds = await database.GetAnnualReportUserIdsAsync(year, cancellationToken);
        var concurrency = Math.Clamp(batch.Concurrency, 1, 8);
        using var gate = new SemaphoreSlim(concurrency, concurrency);
        var tasks = userIds.Select(async userId =>
        {
            await gate.WaitAsync(cancellationToken);
            try
            {
                var bundle = await database.GetAnnualReportFactsAsync(
                    userId,
                    year,
                    cancellationToken);
                if (bundle is null) return;
                await narratives.ResolveScriptAsync(userId, year, bundle, cancellationToken);
                if (batch.Notify)
                    await database.SendAnnualReportNotificationAsync(userId, year, cancellationToken);
            }
            catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
            {
                throw;
            }
            catch (Exception exception)
            {
                logger.LogWarning(
                    exception,
                    "Annual report precompute failed for user {UserId} in {Year}.",
                    userId,
                    year);
            }
            finally
            {
                gate.Release();
            }
        }).ToList();
        await Task.WhenAll(tasks);
        return userIds.Count;
    }

    private static int ResolveReportYear(DateTime now, AnnualReportBatchOptions batch) =>
        batch.ReportYear ?? (now.Month == 1 ? now.Year - 1 : now.Year);

    private static TimeSpan DelayUntilNextRun(DateTime now, int hour, int minute)
    {
        var safeHour = Math.Clamp(hour, 0, 23);
        var safeMinute = Math.Clamp(minute, 0, 59);
        var next = new DateTime(
            now.Year,
            now.Month,
            now.Day,
            safeHour,
            safeMinute,
            0,
            now.Kind);
        if (next <= now) next = next.AddDays(1);
        return next - now;
    }
}
