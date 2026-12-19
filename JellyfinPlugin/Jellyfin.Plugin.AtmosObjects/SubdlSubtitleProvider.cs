using System.IO.Compression;
using System.Net.Http.Headers;
using System.Text.Json;
using System.Text.RegularExpressions;
using MediaBrowser.Controller.Providers;
using MediaBrowser.Controller.Subtitles;
using MediaBrowser.Model.Providers;
using Microsoft.Extensions.Logging;

namespace Jellyfin.Plugin.AtmosObjects;

/// <summary>
/// Subtitles from SubDL, searched and downloaded by the server so the account's daily downloads (50 on a free
/// key) are spent once per title instead of once per device. Jellyfin's own subtitle routes use it
/// (<c>GET Items/{id}/RemoteSearch/Subtitles/{language}</c>, <c>POST Items/{id}/RemoteSearch/Subtitles/{subtitleId}</c>):
/// the chosen subtitle is saved as an ordinary external subtitle of the item (next to the file or in its metadata
/// folder, per the library's setting), so every client, and every device, sees it as a track from then on.
///
/// A downloaded archive is also kept in the plugin's cache by SubDL's id, so the same subtitle for another item
/// or another language request costs no download. Downloads are counted per UTC day and refused past the budget,
/// with a message the client shows.
/// </summary>
public sealed class SubdlSubtitleProvider : ISubtitleProvider
{
    private const string DefaultBase = "https://api.subdl.com/api/v2";

    private readonly IHttpClientFactory _http;
    private readonly ILogger<SubdlSubtitleProvider> _log;
    private readonly SemaphoreSlim _gate = new(1, 1);

    public SubdlSubtitleProvider(IHttpClientFactory http, ILogger<SubdlSubtitleProvider> log)
    {
        _http = http;
        _log = log;
    }

    public string Name => "SubDL (Convolution)";

    public IEnumerable<VideoContentType> SupportedMediaTypes => new[] { VideoContentType.Episode, VideoContentType.Movie };

    private static PluginConfiguration Config => Plugin.Instance?.Configuration ?? new PluginConfiguration();

    private static string BaseUrl => string.IsNullOrWhiteSpace(Config.SubdlBaseUrl) ? DefaultBase : Config.SubdlBaseUrl.TrimEnd('/');

    public async Task<IEnumerable<RemoteSubtitleInfo>> Search(SubtitleSearchRequest request, CancellationToken cancellationToken)
    {
        if (string.IsNullOrWhiteSpace(Config.SubdlApiKey))
        {
            return Array.Empty<RemoteSubtitleInfo>();
        }

        var two = (request.TwoLetterISOLanguageName ?? "").ToLowerInvariant();
        if (two.Length == 0)
        {
            two = TwoLetter(request.Language);
        }

        _log.LogInformation("SubDL search: language {Language} ({Two}), type {Type}, file {File}", request.Language, two, request.ContentType, Path.GetFileName(request.MediaPath ?? ""));
        if (two.Length == 0)
        {
            return Array.Empty<RemoteSubtitleInfo>();
        }

        var isEpisode = request.ContentType == VideoContentType.Episode;
        var fileName = string.IsNullOrEmpty(request.MediaPath) ? "" : Path.GetFileName(request.MediaPath);
        var title = isEpisode ? (request.SeriesName ?? request.Name) : request.Name;
        if (string.IsNullOrWhiteSpace(fileName))
        {
            fileName = isEpisode && request.ParentIndexNumber is int s && request.IndexNumber is int e
                ? $"{title} S{s:00}E{e:00}"
                : request.ProductionYear is int y ? $"{title} {y}" : title ?? "";
        }

        var found = await Query("/files/search", new Dictionary<string, string?>
        {
            ["filename"] = fileName,
            ["languages"] = two,
            ["subs_per_page"] = "30",
            ["type"] = isEpisode ? "tv" : null,
        }, request, two, cancellationToken).ConfigureAwait(false);
        if (found.Count == 0 && !string.IsNullOrWhiteSpace(title))
        {
            found = await Query("/subtitles/search", new Dictionary<string, string?>
            {
                ["film_name"] = title,
                ["languages"] = two,
                ["type"] = isEpisode ? "tv" : "movie",
                ["season"] = request.ParentIndexNumber?.ToString(),
                ["episode"] = request.IndexNumber?.ToString(),
            }, request, two, cancellationToken).ConfigureAwait(false);
        }

        return found;
    }

    private async Task<List<RemoteSubtitleInfo>> Query(string path, Dictionary<string, string?> parameters,
        SubtitleSearchRequest request, string two, CancellationToken ct)
    {
        var query = string.Join("&", parameters.Where(p => !string.IsNullOrEmpty(p.Value))
            .Select(p => $"{Uri.EscapeDataString(p.Key)}={Uri.EscapeDataString(p.Value!)}"));
        using var message = Authorized(HttpMethod.Get, $"{BaseUrl}{path}?{query}");
        using var response = await _http.CreateClient().SendAsync(message, ct).ConfigureAwait(false);
        if (response.StatusCode == System.Net.HttpStatusCode.NotFound)
        {
            return new List<RemoteSubtitleInfo>();
        }

        if (!response.IsSuccessStatusCode)
        {
            _log.LogWarning("SubDL {Path} answered {Status}", path, (int)response.StatusCode);
            throw new HttpRequestException($"SubDL answered {(int)response.StatusCode}: {await Message(response).ConfigureAwait(false)}");
        }

        using var doc = JsonDocument.Parse(await response.Content.ReadAsStringAsync(ct).ConfigureAwait(false));
        var list = new List<(double Score, int Order, RemoteSubtitleInfo Info)>();
        if (doc.RootElement.TryGetProperty("subtitles", out var subs) && subs.ValueKind == JsonValueKind.Array)
        {
            var order = 0;
            foreach (var sub in subs.EnumerateArray())
            {
                var nId = Text(sub, "n_id");
                if (string.IsNullOrEmpty(nId))
                {
                    continue;
                }

                var score = sub.TryGetProperty("match_score", out var m) && m.ValueKind == JsonValueKind.Number ? m.GetDouble() : -1;
                var release = Text(sub, "release_name") ?? Text(sub, "name") ?? nId;
                var seasonValue = request.ParentIndexNumber;
                var episodeValue = request.IndexNumber;
                // The id carries what GetSubtitles needs: Jellyfin hands back nothing else.
                var id = string.Join("|", nId, request.Language, seasonValue?.ToString() ?? "", episodeValue?.ToString() ?? "");
                list.Add((score, order++, new RemoteSubtitleInfo
                {
                    Id = id,
                    ProviderName = Name,
                    Name = release,
                    Author = Text(sub, "author"),
                    Format = "srt",
                    ThreeLetterISOLanguageName = request.Language,
                    HearingImpaired = sub.TryGetProperty("hi", out var hi) && hi.ValueKind == JsonValueKind.True,
                    CommunityRating = score >= 0 ? (float)(score * 10) : null,
                    Comment = (sub.TryGetProperty("full_season", out var fs) && fs.ValueKind == JsonValueKind.True ? "Season pack" : null),
                }));
            }
        }

        return list.OrderByDescending(x => x.Score).ThenBy(x => x.Order).Select(x => x.Info).ToList();
    }

    public async Task<SubtitleResponse> GetSubtitles(string id, CancellationToken cancellationToken)
    {
        var parts = id.Split('|');
        var nId = parts[0];
        var language = parts.Length > 1 ? parts[1] : "";
        int? season = parts.Length > 2 && int.TryParse(parts[2], out var s) ? s : null;
        int? episode = parts.Length > 3 && int.TryParse(parts[3], out var e) ? e : null;

        var archive = await Archive(nId, cancellationToken).ConfigureAwait(false);
        var (name, bytes) = SubtitleArchive.Pick(archive, season, episode)
            ?? throw new InvalidDataException("The download held no SRT or WebVTT file.");
        var format = Path.GetExtension(name).TrimStart('.').ToLowerInvariant();
        return new SubtitleResponse
        {
            Language = language,
            Format = format == "vtt" ? "vtt" : "srt",
            IsForced = false,
            Stream = new MemoryStream(bytes),
        };
    }

    /// <summary>The archive for a SubDL id: from the plugin's cache, else downloaded (and counted).</summary>
    private async Task<byte[]> Archive(string nId, CancellationToken ct)
    {
        var safe = Regex.Replace(nId, "[^A-Za-z0-9_-]", "_");
        var folder = Path.Combine(CacheRoot(), "subdl");
        Directory.CreateDirectory(folder);
        var path = Path.Combine(folder, safe + ".zip");
        if (File.Exists(path))
        {
            return await File.ReadAllBytesAsync(path, ct).ConfigureAwait(false);
        }

        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            if (File.Exists(path))
            {
                return await File.ReadAllBytesAsync(path, ct).ConfigureAwait(false);
            }

            var budget = Math.Max(1, Config.SubdlDailyDownloads);
            var counter = Path.Combine(folder, "downloads.txt");
            var today = DateTime.UtcNow.ToString("yyyy-MM-dd");
            var used = DownloadsToday();

            if (used >= budget)
            {
                throw new InvalidOperationException($"SubDL's daily download budget ({budget}) is used up; it resets at 00:00 UTC.");
            }

            using var message = Authorized(HttpMethod.Get, $"{BaseUrl}/subtitles/{Uri.EscapeDataString(nId)}/download");
            using var response = await _http.CreateClient().SendAsync(message, ct).ConfigureAwait(false);
            if (!response.IsSuccessStatusCode)
            {
                throw new HttpRequestException($"SubDL answered {(int)response.StatusCode}: {await Message(response).ConfigureAwait(false)}");
            }

            var bytes = await response.Content.ReadAsByteArrayAsync(ct).ConfigureAwait(false);
            await File.WriteAllBytesAsync(path, bytes, ct).ConfigureAwait(false);
            await File.WriteAllLinesAsync(counter, new[] { today, (used + 1).ToString() }, ct).ConfigureAwait(false);
            _log.LogInformation("SubDL download {Count}/{Budget} today", used + 1, budget);
            return bytes;
        }
        finally
        {
            _gate.Release();
        }
    }

    /// <summary>
    /// The subtitle file for a provider id (<c>nId|language|season|episode</c>) from the archive already in the
    /// cache; null when it was never downloaded here. Never goes to SubDL, so it costs no download.
    /// </summary>
    public static (string Name, byte[] Bytes)? CachedFile(string id)
    {
        var parts = RawId(id).Split('|');
        var path = Path.Combine(CacheRoot(), "subdl", Regex.Replace(parts[0], "[^A-Za-z0-9_-]", "_") + ".zip");
        if (!File.Exists(path))
        {
            return null;
        }

        int? season = parts.Length > 2 && int.TryParse(parts[2], out var s) ? s : null;
        int? episode = parts.Length > 3 && int.TryParse(parts[3], out var e) ? e : null;
        return SubtitleArchive.Pick(File.ReadAllBytes(path), season, episode);
    }

    /// <summary>
    /// The provider's own id. Jellyfin lists a result as <c>&lt;md5 of the provider name&gt;_&lt;id&gt;</c> and strips that prefix
    /// again before calling <see cref="GetSubtitles"/>, so a client that holds the listed id (as the app does) passes
    /// it with the prefix; the cache is keyed by the bare id.
    /// </summary>
    public static string RawId(string id) =>
        Regex.Replace(id, "^[0-9a-fA-F]{32}_", string.Empty);

    /// <summary>Downloads made today (UTC) from SubDL by this server.</summary>
    public static int DownloadsToday()
    {
        var counter = Path.Combine(CacheRoot(), "subdl", "downloads.txt");
        if (!File.Exists(counter))
        {
            return 0;
        }

        var lines = File.ReadAllLines(counter);
        return lines.Length == 2 && lines[0] == DateTime.UtcNow.ToString("yyyy-MM-dd") && int.TryParse(lines[1], out var n) ? n : 0;
    }

    internal static string CacheRoot() =>
        string.IsNullOrWhiteSpace(Config.CacheDirectory)
            ? Path.Combine(Plugin.Instance!.DataFolderPath, "cache")
            : Config.CacheDirectory;

    private static HttpRequestMessage Authorized(HttpMethod method, string url)
    {
        var message = new HttpRequestMessage(method, url);
        message.Headers.Authorization = new AuthenticationHeaderValue("Bearer", Config.SubdlApiKey.Trim());
        message.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        message.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/zip"));
        return message;
    }

    private static async Task<string> Message(HttpResponseMessage response)
    {
        try
        {
            using var doc = JsonDocument.Parse(await response.Content.ReadAsStringAsync().ConfigureAwait(false));
            if (doc.RootElement.TryGetProperty("error", out var error) && error.TryGetProperty("message", out var message))
            {
                return message.GetString() ?? "";
            }
        }
        catch (JsonException)
        {
        }

        return response.ReasonPhrase ?? "";
    }

    /// <summary>"eng" or "en" to "en"; empty when unknown.</summary>
    private static string TwoLetter(string? language)
    {
        if (string.IsNullOrWhiteSpace(language))
        {
            return "";
        }

        language = language.Trim().ToLowerInvariant();
        if (language.Length == 2)
        {
            return language;
        }

        return System.Globalization.CultureInfo.GetCultures(System.Globalization.CultureTypes.NeutralCultures)
            .FirstOrDefault(c => c.ThreeLetterISOLanguageName.Equals(language, StringComparison.OrdinalIgnoreCase)
                || c.ThreeLetterWindowsLanguageName.Equals(language, StringComparison.OrdinalIgnoreCase))
            ?.TwoLetterISOLanguageName ?? "";
    }

    private static string? Text(JsonElement element, string name) =>
        element.TryGetProperty(name, out var value)
            ? value.ValueKind == JsonValueKind.String ? value.GetString()
            : value.ValueKind == JsonValueKind.Number ? value.ToString() : null
            : null;
}

/// <summary>Picks the subtitle file out of a SubDL archive: the one episode of a season pack, plain before SDH.</summary>
public static class SubtitleArchive
{
    public static (string Name, byte[] Bytes)? Pick(byte[] archive, int? season, int? episode)
    {
        using var zip = new ZipArchive(new MemoryStream(archive), ZipArchiveMode.Read);
        var all = zip.Entries
            .Where(e => e.Length > 0 && !e.FullName.Contains("__MACOSX", StringComparison.OrdinalIgnoreCase)
                && (e.Name.EndsWith(".srt", StringComparison.OrdinalIgnoreCase) || e.Name.EndsWith(".vtt", StringComparison.OrdinalIgnoreCase)))
            .ToList();
        ZipArchiveEntry? chosen = null;
        if (episode is int ep)
        {
            var sn = season ?? 0;
            var patterns = new[]
            {
                $@"s0*{sn}[ ._-]?e0*{ep}(?![0-9])",
                $@"(?<![0-9]){sn}[x ]0*{ep}(?![0-9])",
                $@"(?<![a-z0-9])e(p(isode)?)?[ ._-]?0*{ep}(?![0-9])",
                $@"^0*{ep}(?![0-9])",
            };
            foreach (var pattern in patterns)
            {
                var matches = all.Where(e => Regex.IsMatch(e.Name, pattern, RegexOptions.IgnoreCase)).ToList();
                chosen = matches.FirstOrDefault(e => !IsHearingImpaired(e.Name)) ?? matches.FirstOrDefault();
                if (chosen != null)
                {
                    break;
                }
            }

            chosen ??= all.Count == 1 ? all[0] : null;
        }
        else
        {
            chosen = all.FirstOrDefault(e => !IsHearingImpaired(e.Name)) ?? all.FirstOrDefault();
        }

        if (chosen == null)
        {
            return null;
        }

        using var stream = chosen.Open();
        using var buffer = new MemoryStream();
        stream.CopyTo(buffer);
        return (chosen.Name, buffer.ToArray());
    }

    private static bool IsHearingImpaired(string name) =>
        Regex.IsMatch(name, @"(^|[ ._-])(sdh|hi|cc)([ ._-]|$)", RegexOptions.IgnoreCase);
}
