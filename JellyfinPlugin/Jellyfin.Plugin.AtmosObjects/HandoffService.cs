using System.Collections.Concurrent;

namespace Jellyfin.Plugin.AtmosObjects;

/// <summary>
/// What each of a user's devices is playing right now, so another device can
/// offer to carry on (Convolution's own Handoff; Apple's works only between
/// iOS, macOS and visionOS). Held in memory only: a restart forgets it, an
/// entry that isn't renewed expires after <see cref="Lifetime"/>, and nothing
/// is ever written to disk. It carries no secrets: a Jellyfin item id, or a
/// <c>hypnos://</c> link the client built from a public address or an id.
/// </summary>
public class HandoffService
{
    /// <summary>A playing device renews its entry every ~10 s; this is well over that.</summary>
    public static readonly TimeSpan Lifetime = TimeSpan.FromSeconds(90);

    private const int MaxEntriesPerUser = 16;
    private const int MaxFieldLength = 2048;

    private readonly ConcurrentDictionary<(Guid User, string Device), HandoffEntry> _entries = new();
    private readonly Func<DateTimeOffset> _now;

    public HandoffService() : this(() => DateTimeOffset.UtcNow)
    {
    }

    public HandoffService(Func<DateTimeOffset> now)
    {
        _now = now;
    }

    /// <summary>Records (or renews) a device's entry. Returns false for one that can't be accepted.</summary>
    public bool Publish(Guid user, string deviceId, string deviceName, HandoffTarget target, double positionSeconds)
    {
        if (string.IsNullOrWhiteSpace(deviceId) || deviceId.Length > 128 || !Valid(target))
        {
            return false;
        }

        Sweep();
        var key = (user, deviceId);
        if (!_entries.ContainsKey(key) && _entries.Keys.Count(k => k.User == user) >= MaxEntriesPerUser)
        {
            return false;
        }

        _entries[key] = new HandoffEntry(
            deviceId,
            Clip(deviceName, 128),
            target with { Title = Clip(target.Title, 256) },
            double.IsFinite(positionSeconds) ? Math.Max(0, positionSeconds) : 0,
            _now());
        return true;
    }

    /// <summary>Removes a device's entry (playback stopped).</summary>
    public void Clear(Guid user, string deviceId) => _entries.TryRemove((user, deviceId), out _);

    /// <summary>The user's live entries from every device but <paramref name="exceptDevice"/>, newest first.</summary>
    public IReadOnlyList<HandoffEntry> Peers(Guid user, string? exceptDevice)
    {
        Sweep();
        return _entries
            .Where(e => e.Key.User == user && e.Key.Device != exceptDevice)
            .Select(e => e.Value)
            .OrderByDescending(e => e.UpdatedAt)
            .ToList();
    }

    private void Sweep()
    {
        var cutoff = _now() - Lifetime;
        foreach (var pair in _entries)
        {
            if (pair.Value.UpdatedAt < cutoff)
            {
                _entries.TryRemove(pair.Key, out _);
            }
        }
    }

    private static bool Valid(HandoffTarget target)
    {
        switch (target.Kind)
        {
            case "item":
                return Guid.TryParse(target.ItemId, out _);
            case "link":
                // Only Convolution's own scheme: a peer can never be handed an arbitrary URL to open.
                return target.Link is { Length: > 0 and <= MaxFieldLength }
                    && Uri.TryCreate(target.Link, UriKind.Absolute, out var uri)
                    && uri.Scheme == "hypnos";
            default:
                return false;
        }
    }

    private static string Clip(string? value, int max) =>
        string.IsNullOrEmpty(value) ? string.Empty : value.Length <= max ? value : value[..max];
}

/// <summary>What is playing: a Jellyfin item (<c>Kind = "item"</c>, <c>ItemId</c>) or a <c>hypnos://</c> link (<c>Kind = "link"</c>).</summary>
public record HandoffTarget(string Kind, string? ItemId, string? Link, string? Title);

public record HandoffEntry(string DeviceId, string DeviceName, HandoffTarget Target, double PositionSeconds, DateTimeOffset UpdatedAt);
