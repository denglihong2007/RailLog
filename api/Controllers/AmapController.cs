using Microsoft.AspNetCore.Cors;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.RateLimiting;
using RailLog.API.Services;

namespace RailLog.API.Controllers;

[ApiController]
[Route("api/amap")]
[EnableCors("amap-proxy")]
[EnableRateLimiting("amap-proxy")]
public sealed class AmapController(
    AmapProxyService proxy,
    ILogger<AmapController> logger) : ControllerBase
{
    [HttpGet("sdk/maps.js")]
    public Task MapsSdk(CancellationToken cancellationToken) =>
        CopyResponseAsync(proxy.GetMapsSdkAsync, cancellationToken);

    [HttpGet("sdk/loca.js")]
    public Task LocaSdk(CancellationToken cancellationToken) =>
        CopyResponseAsync(proxy.GetLocaSdkAsync, cancellationToken);

    private async Task CopyResponseAsync(
        Func<CancellationToken, Task<HttpResponseMessage>> request,
        CancellationToken cancellationToken)
    {
        try
        {
            using var upstream = await request(cancellationToken);
            Response.StatusCode = (int)upstream.StatusCode;
            Response.ContentType = upstream.Content.Headers.ContentType?.ToString()
                ?? "application/javascript; charset=utf-8";
            // 高德 SDK 的响应头通常不带缓存指令，WebView 每次新建都会重新拉一遍。
            // 这里代理由我方域名提供、版本号固定在 URL 里，给一个明确的强缓存，
            // 后续打开地图直接命中 WebView 磁盘缓存。
            Response.Headers.CacheControl =
                upstream.Headers.CacheControl?.ToString()
                ?? "public, max-age=86400";
            await upstream.Content.CopyToAsync(Response.Body, cancellationToken);
        }
        catch (InvalidOperationException exception)
        {
            logger.LogError(exception, "AMap proxy configuration is missing");
            Response.StatusCode = StatusCodes.Status503ServiceUnavailable;
        }
        catch (HttpRequestException exception)
        {
            logger.LogWarning(exception, "AMap upstream request failed");
            Response.StatusCode = StatusCodes.Status502BadGateway;
        }
    }
}
