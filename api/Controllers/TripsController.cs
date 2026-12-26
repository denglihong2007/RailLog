using System.Security.Claims;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Cors;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.Sqlite;
using RailLog.API.Models;
using RailLog.API.Services;

namespace RailLog.API.Controllers;

[ApiController]
[Authorize]
[Route("api/trips")]
public sealed class TripsController(
    RailLogDatabase database,
    SensitiveWordService sensitiveWords,
    ILogger<TripsController> logger) : ControllerBase
{
    [HttpGet("{ticketId:long}")]
    [AllowAnonymous]
    [EnableCors("public-api")]
    public async Task<ActionResult<PublicTripDetailsResponse>> Get(long ticketId)
    {
        var details = await database.GetPublicTripDetailsAsync(ticketId);
        return details is null ? NotFound() : Ok(details);
    }

    [HttpGet("{ticketId:long}/reviews")]
    [AllowAnonymous]
    [EnableCors("public-api")]
    public async Task<ActionResult<IReadOnlyList<EntityReviewResponse>>> GetReviews(long ticketId) =>
        Ok(await database.GetTripReviewsAsync(
            ticketId,
            User.FindFirstValue(ClaimTypes.NameIdentifier)));

    [HttpGet("{ticketId:long}/travel-guide")]
    public async Task<ActionResult<IReadOnlyList<EntityReviewResponse>>> GetTravelGuide(long ticketId)
    {
        var reviews = await database.GetTravelGuideReviewsAsync(ticketId, UserId);
        return reviews is null ? NotFound() : Ok(reviews);
    }

    /// <summary>
    /// 首页「出行指南」。不带 mode 时保持「热门 + 相关」混排（老客户端仍在用），
    /// 相关段已改用与 mode=related 相同的实体覆盖率排序；带 mode=hot|related|latest
    /// 时按分页返回单一排序方式，供无限滚动取下一页。
    /// </summary>
    [HttpGet("travel-guide")]
    public async Task<ActionResult<IReadOnlyList<EntityReviewResponse>>> GetHomeTravelGuide(
        [FromQuery] string? mode,
        [FromQuery] int offset = 0,
        [FromQuery] int limit = 20) =>
        string.IsNullOrWhiteSpace(mode)
            ? Ok(await database.GetHomeTravelGuideReviewsAsync(UserId))
            : Ok(await database.GetTravelGuideFeedAsync(UserId, mode, offset, limit));

    /// <summary>
    /// 按车次要素（尚未落库的行程）加载出行指南，匹配规则与行程详情一致。
    /// </summary>
    [HttpPost("travel-guide/query")]
    public async Task<ActionResult<IReadOnlyList<EntityReviewResponse>>> GetTravelGuideByElements(
        TravelGuideQueryRequest request) =>
        Ok(await database.GetTravelGuideReviewsForElementsAsync(request, UserId));

    [HttpPost("sync")]
    public async Task<ActionResult<SyncResponse>> Sync(SyncRequest request)
    {
        if (request.Trips.Count > 10_000)
            return BadRequest(new MessageResponse("单次同步的行程数量过多"));
        foreach (var trip in request.Trips)
        {
            var invalidField = sensitiveWords.ContainsSensitiveWord(trip.Notes)
                ? "备注"
                : sensitiveWords.ContainsSensitiveWord(trip.GroupName) ? "分组名" : null;
            if (invalidField is null) continue;
            var date = (trip.DepartureTime ?? trip.TravelDate).ToString("yyyy-MM-dd");
            return BadRequest(new MessageResponse(
                $"行程「{trip.TrainNumber} {trip.FromStation}→{trip.ToStation} {date}」的{invalidField}不合法"));
        }
        var serverTime = DateTime.UtcNow;
        try
        {
            var result = await database.SyncTripsAsync(
                UserId,
                request.Trips,
                request.Since,
                request.SinceVersion,
                serverTime);
            return Ok(new SyncResponse(result.Trips, serverTime, result.ServerVersion));
        }
        catch (SqliteException exception)
            when (exception.SqliteErrorCode is 5 or 6)
        {
            logger.LogWarning(exception, "Trip sync database remained busy for user {UserId}", UserId);
            return StatusCode(
                StatusCodes.Status503ServiceUnavailable,
                new MessageResponse("同步服务繁忙，请稍后重试"));
        }
    }

    private string UserId => User.FindFirstValue(ClaimTypes.NameIdentifier)!;
}
