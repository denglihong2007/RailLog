using System.Security.Claims;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Cors;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.RateLimiting;
using RailLog.API.Models;
using RailLog.API.Services;

namespace RailLog.API.Controllers;

[ApiController]
[Route("api/entities")]
public sealed class EntityReviewsController(
    RailLogDatabase database,
    SensitiveWordService sensitiveWords) : ControllerBase
{
    private static readonly HashSet<string> AllowedReviewReactions =
        ["👍", "❤️", "😂", "😮", "😢", "🎉", "🥵", "🤔", "❔"];
    private const int MaxMentionedUsers = 10;

    [HttpGet("{type}/{key}/count")]
    [AllowAnonymous]
    [EnableCors("public-api")]
    // 计数要扫全站行程表（还要逐行解析车型），匿名接口必须限流。
    [EnableRateLimiting("public-entity")]
    public async Task<ActionResult<EntityCountResponse>> Count(string type, string key) => Ok(new EntityCountResponse(type, key, await database.GetEntityCountAsync(type, key)));

    [HttpGet("{type}/{key}/rating")]
    [AllowAnonymous]
    [EnableCors("public-api")]
    [EnableRateLimiting("public-entity")]
    public async Task<ActionResult<EntityRatingResponse>> Rating(string type, string key) =>
        Ok(await database.GetEntityRatingAsync(type, key));

    [HttpGet("{type}/{key}/reviews")]
    [AllowAnonymous]
    [EnableCors("public-api")]
    public async Task<ActionResult<IReadOnlyList<EntityReviewResponse>>> Get(string type, string key) =>
        Ok(await database.GetEntityReviewsAsync(
            type,
            key,
            User.FindFirstValue(ClaimTypes.NameIdentifier)));

    /// <summary>当前用户自己发表过的评价，最新在前，供「我的评价」分页加载。</summary>
    [HttpGet("reviews/mine")]
    [Authorize]
    public async Task<ActionResult<IReadOnlyList<EntityReviewResponse>>> GetMine(
        [FromQuery] int offset = 0,
        [FromQuery] int limit = 20) =>
        Ok(await database.GetUserEntityReviewsAsync(
            User.FindFirstValue(ClaimTypes.NameIdentifier)!,
            offset,
            limit));

    [HttpPost("{type}/{key}/reviews")]
    [Authorize]
    public async Task<ActionResult<EntityReviewResponse>> Post(string type, string key, CreateEntityReviewRequest request)
    {
        if (request.Rating is < 1 or > 5 || string.IsNullOrWhiteSpace(request.Comment)) return BadRequest(new { message = "评分和评论不能为空，评分范围为 1-5" });
        if (request.MentionUserIds is { Count: > MaxMentionedUsers })
            return BadRequest(new { message = $"最多提及 {MaxMentionedUsers} 位用户" });
        if (sensitiveWords.ContainsSensitiveWord(request.Comment))
            return BadRequest(new { message = "内容不合法" });
        if (!string.Equals(type, request.EntityType, StringComparison.OrdinalIgnoreCase) || !string.Equals(key, request.EntityKey, StringComparison.OrdinalIgnoreCase)) return BadRequest(new { message = "实体参数不匹配" });
        var userId = User.FindFirstValue(ClaimTypes.NameIdentifier)!;
        if (!await database.AreReviewTripsValidAsync(userId, request.TripId, request.SecondTripId))
            return BadRequest(new { message = "关联行程不存在或不属于当前用户" });
        var result = await database.AddEntityReviewAsync(userId, request);
        return Ok(result);
    }

    [HttpDelete("reviews/{id:long}")]
    [Authorize]
    public async Task<IActionResult> Delete(long id)
    {
        var ok = await database.DeleteEntityReviewAsync(id, User.FindFirstValue(ClaimTypes.NameIdentifier)!);
        return ok ? NoContent() : NotFound();
    }

    [HttpPatch("reviews/{id:long}")]
    [Authorize]
    public async Task<IActionResult> Put(long id, UpdateEntityReviewRequest request)
    {
        if (request.Rating is < 1 or > 5 || string.IsNullOrWhiteSpace(request.Comment)) return BadRequest(new { message = "评分和评论不能为空，评分范围为 1-5" });
        if (request.MentionUserIds is { Count: > MaxMentionedUsers })
            return BadRequest(new { message = $"最多提及 {MaxMentionedUsers} 位用户" });
        if (sensitiveWords.ContainsSensitiveWord(request.Comment))
            return BadRequest(new { message = "内容不合法" });
        var userId = User.FindFirstValue(ClaimTypes.NameIdentifier)!;
        if (!await database.AreReviewTripsValidAsync(userId, request.TripId, request.SecondTripId))
            return BadRequest(new { message = "关联行程不存在或不属于当前用户" });
        var ok = await database.UpdateEntityReviewAsync(id, userId, request);
        return ok ? NoContent() : NotFound();
    }

    [HttpPut("reviews/{id:long}/reaction")]
    [Authorize]
    public async Task<IActionResult> SetReaction(
        long id,
        SetEntityReviewReactionRequest request)
    {
        if (!AllowedReviewReactions.Contains(request.Emoji))
            return BadRequest(new { message = "请选择有效的表情" });
        var userId = User.FindFirstValue(ClaimTypes.NameIdentifier)!;
        var ok = await database.SetEntityReviewReactionAsync(
            id,
            userId,
            request.Emoji);
        return ok
            ? NoContent()
            : BadRequest(new { message = "不能回复自己的评价或评价不存在" });
    }

    [HttpDelete("reviews/{id:long}/reaction")]
    [Authorize]
    public async Task<IActionResult> RemoveReaction(long id)
    {
        var userId = User.FindFirstValue(ClaimTypes.NameIdentifier)!;
        var ok = await database.RemoveEntityReviewReactionAsync(id, userId);
        return ok ? NoContent() : NotFound();
    }
}
