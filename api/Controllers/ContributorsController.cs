using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Cors;
using Microsoft.AspNetCore.Mvc;
using RailLog.API.Models;
using RailLog.API.Services;

namespace RailLog.API.Controllers;

[ApiController]
[AllowAnonymous]
[EnableCors("public-api")]
[Route("api/contributors")]
public sealed class ContributorsController(RailLogDatabase database) : ControllerBase
{
    [HttpGet]
    public async Task<ActionResult<IReadOnlyList<PublicFinancialContributor>>> Get() =>
        Ok(await database.GetActiveContributorsAsync());
}
