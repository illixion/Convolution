using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace Jellyfin.Plugin.AtmosObjects;

/// <summary>
/// Whether the server can fetch subtitles from SubDL, and what is left of today's downloads. Jellyfin answers
/// 204 to a subtitle download that the provider refused, so a client reads this to say why nothing arrived.
///
///   GET /SubdlSubtitles/Status   { configured, downloadsToday, dailyBudget, remaining }
/// </summary>
[ApiController]
[Route("SubdlSubtitles")]
[Authorize]
public class SubdlStatusController : ControllerBase
{
    [HttpGet("Status")]
    public ActionResult<object> Status()
    {
        var config = Plugin.Instance?.Configuration ?? new PluginConfiguration();
        var budget = Math.Max(1, config.SubdlDailyDownloads);
        var used = SubdlSubtitleProvider.DownloadsToday();
        return new
        {
            configured = !string.IsNullOrWhiteSpace(config.SubdlApiKey),
            downloadsToday = used,
            dailyBudget = budget,
            remaining = Math.Max(0, budget - used),
        };
    }
}
