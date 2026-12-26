using System.Security.Claims;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Cors;
using Microsoft.AspNetCore.Mvc;
using RailLog.API.Models;
using RailLog.API.Services;

namespace RailLog.API.Controllers;

[ApiController]
[Route("api/annual-report")]
public sealed class AnnualReportController(
    RailLogDatabase database,
    AnnualReportNarrativeService narratives,
    SensitiveWordService sensitiveWords) : ControllerBase
{
    private static readonly HashSet<string> AllowedEvents =
        new(StringComparer.Ordinal) { "complete", "share_link", "share_image", "insight_dwell" };

    private string? CurrentUserId => User.FindFirstValue(ClaimTypes.NameIdentifier);

    [Authorize]
    [HttpGet("{year:int}")]
    public async Task<ActionResult<AnnualReportResponse>> Get(
        int year,
        CancellationToken cancellationToken)
    {
        if (!IsSupportedYear(year)) return BadRequest(new MessageResponse("不支持的年份"));
        var userId = CurrentUserId!;
        var bundle = await database.GetAnnualReportFactsAsync(userId, year, cancellationToken);
        if (bundle is null) return NotFound(new MessageResponse("这一年还没有铁路行程"));
        var (script, stale) = await narratives.ResolveScriptAsync(
            userId,
            year,
            bundle,
            cancellationToken);
        return Ok(new AnnualReportResponse(
            year,
            bundle.GeneratedAt,
            bundle.DataThrough,
            bundle.Facts,
            script,
            stale,
            userId));
    }

    [Authorize]
    [HttpPost("{year:int}/ask")]
    public async Task<ActionResult<AnnualReportAskResponse>> Ask(
        int year,
        AnnualReportAskRequest request,
        CancellationToken cancellationToken)
    {
        if (!IsSupportedYear(year)) return BadRequest(new MessageResponse("不支持的年份"));
        if (!narratives.IsEnabled)
            return StatusCode(
                StatusCodes.Status503ServiceUnavailable,
                new MessageResponse("年度报告追问暂不可用"));
        var question = request.Question?.Trim() ?? string.Empty;
        if (question.Length == 0)
            return BadRequest(new MessageResponse("请输入问题"));
        if (question.Length > 60)
            return BadRequest(new MessageResponse("问题不能超过 60 个字"));
        if (sensitiveWords.ContainsSensitiveWord(question))
            return BadRequest(new MessageResponse("问题包含不适当的内容"));

        var userId = CurrentUserId!;
        var bundle = await database.GetAnnualReportFactsAsync(userId, year, cancellationToken);
        if (bundle is null) return NotFound(new MessageResponse("这一年还没有铁路行程"));

        var remaining = await database.ConsumeAnnualReportAskAsync(
            userId,
            year,
            cancellationToken);
        if (remaining is null)
        {
            return StatusCode(
                StatusCodes.Status429TooManyRequests,
                new AnnualReportAskResponse("今天的 3 次追问已用完，明天再来。", 0));
        }
        try
        {
            var answer = await narratives.AskAsync(
                userId,
                year,
                bundle.NarrativeFacts,
                question,
                cancellationToken);
            if (answer is null)
            {
                await database.RefundAnnualReportAskAsync(userId, year);
                return StatusCode(
                    StatusCodes.Status503ServiceUnavailable,
                    new MessageResponse("追问暂不可用，请稍后再试"));
            }
            return Ok(new AnnualReportAskResponse(answer, remaining.Value));
        }
        catch
        {
            await database.RefundAnnualReportAskAsync(userId, year);
            throw;
        }
    }

    [AllowAnonymous]
    [EnableCors("public-api")]
    [HttpGet("shared/{year:int}/{userId}")]
    public async Task<ActionResult<AnnualReportResponse>> GetShared(
        int year,
        string userId,
        CancellationToken cancellationToken)
    {
        if (!IsSupportedYear(year)) return BadRequest(new MessageResponse("不支持的年份"));
        var bundle = await database.GetAnnualReportFactsAsync(userId, year, cancellationToken);
        if (bundle is null) return NotFound(new MessageResponse("这一年还没有铁路行程"));
        // 分享页匿名访问不触发 AI 生成，只复用已存在的台词本，避免被当作免费接口。
        var script = await narratives.GetStoredScriptAsync(
            userId,
            year,
            bundle,
            cancellationToken);
        return Ok(new AnnualReportResponse(
            year,
            bundle.GeneratedAt,
            bundle.DataThrough,
            bundle.NarrativeFacts,
            script,
            false,
            userId));
    }

    [AllowAnonymous]
    [HttpPost("events")]
    public async Task<IActionResult> RecordEvent(
        AnnualReportEventRequest request,
        CancellationToken cancellationToken)
    {
        var eventType = request?.Event?.Trim() ?? string.Empty;
        if (!AllowedEvents.Contains(eventType))
            return BadRequest(new MessageResponse("不支持的事件"));
        if (request!.Year < 1900 || request.Year > DateTime.Today.Year + 1)
            return BadRequest(new MessageResponse("不支持的年份"));
        int? valueMs = eventType == "insight_dwell"
            ? Math.Clamp(request.ValueMs ?? 0, 0, 3_600_000)
            : null;
        await database.RecordAnnualReportEventAsync(
            CurrentUserId,
            request.Year,
            eventType,
            valueMs,
            cancellationToken);
        return NoContent();
    }

    private static bool IsSupportedYear(int year) =>
        year >= 1900 && year <= DateTime.Today.Year;
}
