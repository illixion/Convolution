using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace Jellyfin.Plugin.AtmosObjects;

/// <summary>
/// Convolution's own Handoff, private to the server (see <see cref="HandoffService"/>):
///
///   PUT    /Handoff            {deviceId, deviceName, target:{kind,itemId,link,title}, positionSeconds}
///                              a device says what it is playing; send again every ~10 s while it does
///   DELETE /Handoff/{deviceId} playback stopped
///   GET    /Handoff?exceptDevice=ID   what the user's other devices are playing (≤ 90 s old)
///
/// Entries are per signed-in user, memory only. 400 for a target that isn't
/// a Jellyfin item id or a <c>hypnos://</c> link, 401 without a user.
/// </summary>
[ApiController]
[Route("Handoff")]
[Authorize]
public class HandoffController : ControllerBase
{
    private const string UserIdClaim = "Jellyfin-UserId";
    private readonly HandoffService _handoff;

    public HandoffController(HandoffService handoff)
    {
        _handoff = handoff;
    }

    public record PublishRequest(string DeviceId, string? DeviceName, HandoffTarget Target, double PositionSeconds);

    [HttpPut]
    public ActionResult Publish([FromBody] PublishRequest request)
    {
        if (CurrentUser() is not { } user)
        {
            return Unauthorized();
        }

        return _handoff.Publish(user, request.DeviceId, request.DeviceName ?? string.Empty, request.Target, request.PositionSeconds)
            ? NoContent()
            : BadRequest();
    }

    [HttpDelete("{deviceId}")]
    public ActionResult Clear([FromRoute] string deviceId)
    {
        if (CurrentUser() is not { } user)
        {
            return Unauthorized();
        }

        _handoff.Clear(user, deviceId);
        return NoContent();
    }

    [HttpGet]
    public ActionResult<IReadOnlyList<HandoffEntry>> Peers([FromQuery] string? exceptDevice)
    {
        if (CurrentUser() is not { } user)
        {
            return Unauthorized();
        }

        return Ok(_handoff.Peers(user, exceptDevice));
    }

    private Guid? CurrentUser() =>
        Guid.TryParse(User.FindFirst(UserIdClaim)?.Value, out var id) ? id : null;
}
