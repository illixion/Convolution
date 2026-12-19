using System.Text.Json;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace Jellyfin.Plugin.AtmosObjects;

/// <summary>One SubDL subtitle the server holds for an item, with the timing the viewers settled on.</summary>
public sealed class SavedSubtitle
{
    /// <summary>The provider id (<c>nId|language|season|episode</c>): what Jellyfin's RemoteSearch lists and downloads by.</summary>
    public string Id { get; set; } = string.Empty;

    public string Language { get; set; } = string.Empty;

    public string Release { get; set; } = string.Empty;

    /// <summary>Seconds; positive shows each cue later. Shared by every device that plays this subtitle on this item.</summary>
    public double Delay { get; set; }

    public DateTime SavedAt { get; set; } = DateTime.UtcNow;
}

/// <summary>
/// What the server remembers about the SubDL subtitles it has fetched, per item: which ones, and the timing
/// correction a viewer made. A client that opens the item asks for the list, marks those releases as downloaded,
/// shows the one in the viewer's language at once and applies its timing, so a subtitle fixed on one device
/// is right on every other. The archive itself is the provider's cache (<see cref="SubdlSubtitleProvider.CachedFile"/>).
/// </summary>
public static class SavedSubtitles
{
    private static readonly object Gate = new();

    private static string FilePath => Path.Combine(SubdlSubtitleProvider.CacheRoot(), "subdl", "saved.json");

    public static List<SavedSubtitle> For(string itemId)
    {
        lock (Gate)
        {
            return Load().TryGetValue(itemId, out var list) ? list.ToList() : new List<SavedSubtitle>();
        }
    }

    /// <summary>Records a subtitle for the item; one already there keeps its timing.</summary>
    public static SavedSubtitle Save(string itemId, string id, string language, string release)
    {
        lock (Gate)
        {
            var all = Load();
            if (!all.TryGetValue(itemId, out var list))
            {
                list = all[itemId] = new List<SavedSubtitle>();
            }

            var found = list.FirstOrDefault(x => x.Id == id);
            if (found == null)
            {
                found = new SavedSubtitle { Id = id, Language = language, Release = release };
                list.Add(found);
                Store(all);
            }

            return found;
        }
    }

    public static bool SetDelay(string itemId, string id, double delay)
    {
        lock (Gate)
        {
            var all = Load();
            var found = all.TryGetValue(itemId, out var list) ? list.FirstOrDefault(x => x.Id == id) : null;
            if (found == null)
            {
                return false;
            }

            found.Delay = Math.Round(Math.Clamp(delay, -600, 600), 3);
            Store(all);
            return true;
        }
    }

    private static Dictionary<string, List<SavedSubtitle>> Load()
    {
        try
        {
            return File.Exists(FilePath)
                ? JsonSerializer.Deserialize<Dictionary<string, List<SavedSubtitle>>>(File.ReadAllText(FilePath)) ?? new()
                : new();
        }
        catch (JsonException)
        {
            return new();
        }
    }

    private static void Store(Dictionary<string, List<SavedSubtitle>> all)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
        var temp = FilePath + ".tmp";
        File.WriteAllText(temp, JsonSerializer.Serialize(all));
        File.Move(temp, FilePath, overwrite: true);
    }
}

/// <summary>
///   GET  /SubdlSubtitles/Items/{itemId}                      the item's saved subtitles, with their timing
///   PUT  /SubdlSubtitles/Items/{itemId}?id=&amp;language=&amp;release=   record one (after Jellyfin's RemoteSearch download)
///   GET  /SubdlSubtitles/Items/{itemId}/File?id=             its SRT or WebVTT, from the cache (404 if never downloaded)
///   PUT  /SubdlSubtitles/Items/{itemId}/Delay?id=&amp;seconds=  the shared timing correction
/// </summary>
[ApiController]
[Route("SubdlSubtitles/Items/{itemId}")]
[Authorize]
public class SubdlSavedController : ControllerBase
{
    [HttpGet]
    public ActionResult<IEnumerable<SavedSubtitle>> List(string itemId) =>
        SavedSubtitles.For(itemId).Where(s => SubdlSubtitleProvider.CachedFile(s.Id) != null).ToList();

    [HttpPut]
    public ActionResult<SavedSubtitle> Save(string itemId, [FromQuery] string id, [FromQuery] string language = "", [FromQuery] string release = "")
    {
        if (string.IsNullOrWhiteSpace(id) || SubdlSubtitleProvider.CachedFile(id) == null)
        {
            Console.Error.WriteLine($"SubDL: no downloaded archive for subtitle id \"{id}\" on item {itemId}.");
            return NotFound("That subtitle was never downloaded by this server.");
        }

        return SavedSubtitles.Save(itemId, id, language, release);
    }

    [HttpGet("File")]
    public IActionResult Content(string itemId, [FromQuery] string id)
    {
        if (!SavedSubtitles.For(itemId).Any(s => s.Id == id) || SubdlSubtitleProvider.CachedFile(id) is not { } file)
        {
            return NotFound();
        }

        return File(file.Bytes, file.Name.EndsWith(".vtt", StringComparison.OrdinalIgnoreCase) ? "text/vtt" : "application/x-subrip");
    }

    [HttpPut("Delay")]
    public IActionResult Delay(string itemId, [FromQuery] string id, [FromQuery] double seconds) =>
        SavedSubtitles.SetDelay(itemId, id, seconds) ? NoContent() : NotFound();
}
