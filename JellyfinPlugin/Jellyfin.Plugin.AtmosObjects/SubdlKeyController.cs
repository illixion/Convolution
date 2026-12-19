using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace Jellyfin.Plugin.AtmosObjects;

/// <summary>The body of <c>PUT /SubdlSubtitles/Key</c>.</summary>
public sealed class SubdlKeyBody
{
    /// <summary>The SubDL API key; empty removes it.</summary>
    public string Key { get; set; } = string.Empty;
}

/// <summary>
/// The SubDL API key as one setting for every device. A client that has no key asks for it here and keeps a copy;
/// a viewer who enters one on any device sends it here, so the next device needs no setup. A SubDL key is a free,
/// low-value credential (2,000 searches and 50 downloads a day), so any signed-in user of the server may read or
/// change it, like the rest of the SubdlSubtitles routes. The same key drives the server's own subtitle provider.
///
///   GET    /SubdlSubtitles/Key   { key }          (key is empty when none is set)
///   PUT    /SubdlSubtitles/Key   { key }          sets it; an empty key removes it
/// </summary>
[ApiController]
[Route("SubdlSubtitles")]
[Authorize]
public class SubdlKeyController : ControllerBase
{
    [HttpGet("Key")]
    public ActionResult<object> Get()
    {
        var config = Plugin.Instance?.Configuration ?? new PluginConfiguration();
        return new { key = config.SubdlApiKey?.Trim() ?? string.Empty };
    }

    [HttpPut("Key")]
    public ActionResult Set([FromBody] SubdlKeyBody body)
    {
        var plugin = Plugin.Instance;
        if (plugin == null)
        {
            return StatusCode(503);
        }

        var key = (body.Key ?? string.Empty).Trim();
        if (key.Length > 200 || key.Any(char.IsWhiteSpace))
        {
            return BadRequest("Not a SubDL API key.");
        }

        var config = plugin.Configuration;
        config.SubdlApiKey = key;
        plugin.UpdateConfiguration(config);
        return NoContent();
    }
}
