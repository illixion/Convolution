using System.Diagnostics;
using System.Globalization;
using MediaBrowser.Common.Configuration;
using MediaBrowser.Controller.Library;
using MediaBrowser.Controller.MediaEncoding;
using MediaBrowser.Model.Entities;
using Microsoft.Extensions.Logging;

namespace Jellyfin.Plugin.AtmosObjects;

/// <summary>
/// An embedded subtitle stream, written as ffmpeg reads it, from any point
/// in the file: a text stream as WebVTT, a PGS stream as itself (a
/// <c>.sup</c> file, which is what Jellyfin's <c>Stream.pgssub</c> serves).
///
/// Jellyfin's own <c>Subtitles/{n}/Stream.vtt</c> extracts an embedded
/// stream by reading the whole file before the first byte goes out (every
/// subtitle stream at once), so a TV episode's subtitles waited 15–90 s on a
/// network share and a UHD remux's minutes. Here ffmpeg seeks to the
/// requested time with the container's index and streams the cues as it
/// reaches them: those at the playhead arrive at once, the rest at the speed
/// the file reads. A run from the start that reaches the end is kept, and
/// later requests are served from it whole.
///
/// Timestamps are the file's own (<c>-copyts -start_at_zero</c>), the same
/// timeline Jellyfin's extraction writes, so a client can mix the two.
/// </summary>
public sealed class SubtitleStreamService
{
    private readonly ILibraryManager _libraryManager;
    private readonly IMediaSourceManager _mediaSourceManager;
    private readonly IMediaEncoder _mediaEncoder;
    private readonly IApplicationPaths _paths;
    private readonly ILogger<SubtitleStreamService> _logger;

    public SubtitleStreamService(
        ILibraryManager libraryManager,
        IMediaSourceManager mediaSourceManager,
        IMediaEncoder mediaEncoder,
        IApplicationPaths paths,
        ILogger<SubtitleStreamService> logger)
    {
        _libraryManager = libraryManager;
        _mediaSourceManager = mediaSourceManager;
        _mediaEncoder = mediaEncoder;
        _paths = paths;
        _logger = logger;
    }

    /// <summary>
    /// The file and stream to read, and where a whole extraction is kept.
    /// <paramref name="SubtitleOrdinal"/> is the stream's place among the
    /// file's own subtitle streams (ffmpeg's <c>0:s:N</c>): Jellyfin lists
    /// external files first and numbers the embedded streams after them, so
    /// its <c>Index</c> isn't the container's once an item has a sidecar.
    /// </summary>
    public sealed record Source(string MediaPath, int StreamIndex, int SubtitleOrdinal, string CachePath, SubtitleFormat Format);

    /// <summary>What a stream is served as.</summary>
    public enum SubtitleFormat
    {
        /// <summary>A text stream converted to WebVTT.</summary>
        WebVtt,

        /// <summary>A PGS stream copied as a <c>.sup</c> file.</summary>
        Sup
    }

    /// <summary>The shortest and longest stretch one request may ask for.</summary>
    public const double MinWindowSeconds = 10;
    public const double MaxWindowSeconds = 600;

    /// <summary>How fast a bounded run reads, in film seconds per second, and how much it reads at once first.</summary>
    public const double PacedReadRate = 2;
    public const double PacedBurstSeconds = 45;

    private static PluginConfiguration Config =>Plugin.Instance?.Configuration ?? new PluginConfiguration();

    private static bool IsPgs(MediaStream stream) =>
        stream.Codec is { } codec
        && (codec.Equals("pgssub", StringComparison.OrdinalIgnoreCase)
            || codec.Equals("hdmv_pgs_subtitle", StringComparison.OrdinalIgnoreCase)
            || codec.Equals("pgs", StringComparison.OrdinalIgnoreCase));

    /// <summary>
    /// An embedded subtitle stream of the item in <paramref name="format"/>,
    /// or null (unknown item, external file, or a stream that isn't that
    /// format: WebVTT takes text streams, sup takes PGS).
    /// </summary>
    public Source? Resolve(Guid itemId, int streamIndex, SubtitleFormat format = SubtitleFormat.WebVtt)
    {
        var item = _libraryManager.GetItemById(itemId);
        if (item is null || string.IsNullOrEmpty(item.Path) || !File.Exists(item.Path))
        {
            return null;
        }

        var embedded = _mediaSourceManager.GetMediaStreams(itemId)
            .Where(s => s.Type == MediaStreamType.Subtitle && !s.IsExternal)
            .OrderBy(s => s.Index)
            .ToList();
        var ordinal = embedded.FindIndex(s => s.Index == streamIndex);
        if (ordinal < 0)
        {
            return null;
        }

        var stream = embedded[ordinal];
        var fits = format == SubtitleFormat.Sup ? IsPgs(stream) : stream.IsTextSubtitleStream;
        if (!fits)
        {
            return null;
        }

        var directory = Path.Combine(
            string.IsNullOrWhiteSpace(Config.CacheDirectory) ? Path.Combine(_paths.CachePath, "atmos-objects") : Config.CacheDirectory,
            "v2",
            itemId.ToString("N"),
            "subtitles");
        // Named for the file's version too, so a replaced file isn't served old cues.
        var version = File.GetLastWriteTimeUtc(item.Path).Ticks.ToString(CultureInfo.InvariantCulture);
        return new Source(item.Path, streamIndex, ordinal, Path.Combine(directory, $"{streamIndex}-{version}.{Extension(format)}"), format);
    }

    private static string Extension(SubtitleFormat format) => format == SubtitleFormat.Sup ? "sup" : "vtt";

    /// <summary>
    /// Streams the cues from <paramref name="startSeconds"/> to the end into
    /// <paramref name="output"/>. <paramref name="begin"/> runs once, just
    /// before the first byte, so a caller can still answer with an error
    /// when ffmpeg fails without writing anything. Returns ffmpeg's error
    /// then, else null.
    /// </summary>
    public async Task<string?> StreamAsync(Source source, double startSeconds, double? windowSeconds, Stream output, Func<Task> begin, CancellationToken ct)
    {
        var args = new List<string> { "-hide_banner", "-loglevel", "error", "-nostdin" };
        if (startSeconds > 0)
        {
            args.AddRange(["-ss", startSeconds.ToString("0.###", CultureInfo.InvariantCulture)]);
        }

        // A bounded run: ffmpeg stops at the end of the window, and reads
        // the file at a pace instead of as fast as the disk allows. A
        // subtitle stream is interleaved with the picture, so extracting it
        // means reading every byte of the video in between: an unbounded run
        // over a UHD remux held its disk at 85 MB/s for ten minutes and
        // starved the film's own picture segments (the film stalled, device
        // 2026-11-23). The burst puts the cues around the playhead out at
        // once; after it the read runs at twice the film's speed, which stays
        // ahead of the playhead and costs about twice the picture's own
        // bitrate.
        var window = windowSeconds is { } w ? Math.Clamp(w, MinWindowSeconds, MaxWindowSeconds) : (double?)null;
        if (window is not null)
        {
            args.AddRange(["-readrate", PacedReadRate.ToString("0.###", CultureInfo.InvariantCulture),
                           "-readrate_initial_burst", PacedBurstSeconds.ToString("0.###", CultureInfo.InvariantCulture)]);
        }

        args.AddRange(["-copyts", "-start_at_zero", "-i", source.MediaPath, "-map", $"0:s:{source.SubtitleOrdinal}"]);
        // PGS is copied: its segments are the bitmaps, which only a player decodes.
        args.AddRange(source.Format == SubtitleFormat.Sup
            ? ["-c:s", "copy"]
            : ["-c:s", "webvtt"]);
        if (window is not null)
        {
            // An output limit, on the file's own timeline (with -copyts an
            // input -t is not honoured).
            args.AddRange(["-to", (startSeconds + window.Value).ToString("0.###", CultureInfo.InvariantCulture)]);
        }

        args.AddRange(source.Format == SubtitleFormat.Sup
            ? ["-flush_packets", "1", "-f", "sup", "pipe:1"]
            : ["-flush_packets", "1", "-f", "webvtt", "pipe:1"]);

        // Only an unbounded run over the whole file is worth keeping.
        var keep = startSeconds <= 0 && window is null;
        var temp = keep ? $"{source.CachePath}.{Guid.NewGuid():N}.part" : null;
        if (temp is not null)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(temp)!);
        }

        var started = Stopwatch.StartNew();
        using var process = StartProcess(_mediaEncoder.EncoderPath, args);
        var errors = process.StandardError.ReadToEndAsync(CancellationToken.None);
        var completed = false;
        var begun = false;
        long written = 0;
        try
        {
            await using var tee = temp is null ? null : new FileStream(temp, FileMode.CreateNew, FileAccess.Write);
            var buffer = new byte[16 * 1024];
            int read;
            while ((read = await process.StandardOutput.BaseStream.ReadAsync(buffer, ct).ConfigureAwait(false)) > 0)
            {
                if (!begun)
                {
                    begun = true;
                    await begin().ConfigureAwait(false);
                    _logger.LogInformation("Subtitle stream {Index} of {Path}: first cues after {Ms} ms from {Start:0.#} s",
                        source.StreamIndex, source.MediaPath, started.ElapsedMilliseconds, startSeconds);
                }

                await output.WriteAsync(buffer.AsMemory(0, read), ct).ConfigureAwait(false);
                await output.FlushAsync(ct).ConfigureAwait(false);
                if (tee is not null)
                {
                    await tee.WriteAsync(buffer.AsMemory(0, read), ct).ConfigureAwait(false);
                }

                written += read;
            }

            await process.WaitForExitAsync(ct).ConfigureAwait(false);
            completed = process.ExitCode == 0;
        }
        catch (OperationCanceledException)
        {
            // The client went away (seeked, or closed the player).
        }
        finally
        {
            if (!process.HasExited)
            {
                try
                {
                    process.Kill(entireProcessTree: true);
                }
                catch (InvalidOperationException)
                {
                }
            }
        }

        if (temp is not null)
        {
            if (completed && written > 0)
            {
                File.Move(temp, source.CachePath, overwrite: true);
                // Tracks kept for earlier versions of the file.
                foreach (var old in Directory.EnumerateFiles(Path.GetDirectoryName(source.CachePath)!, $"{source.StreamIndex}-*.{Extension(source.Format)}"))
                {
                    if (!string.Equals(old, source.CachePath, StringComparison.Ordinal))
                    {
                        File.Delete(old);
                    }
                }

                _logger.LogInformation("Subtitle stream {Index} of {Path}: whole track kept ({Bytes} bytes, {Seconds:0.#} s)",
                    source.StreamIndex, source.MediaPath, written, started.Elapsed.TotalSeconds);
            }
            else
            {
                File.Delete(temp);
            }
        }

        if (!completed && !begun && !ct.IsCancellationRequested)
        {
            var error = (await errors.ConfigureAwait(false)).Trim();
            _logger.LogWarning("Subtitle stream {Index} of {Path} failed: {Error}", source.StreamIndex, source.MediaPath, error);
            return string.IsNullOrEmpty(error) ? "ffmpeg wrote no subtitles" : error;
        }

        return null;
    }

    private static Process StartProcess(string fileName, IEnumerable<string> args)
    {
        var info = new ProcessStartInfo(fileName)
        {
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true
        };
        foreach (var arg in args)
        {
            info.ArgumentList.Add(arg);
        }

        return Process.Start(info) ?? throw new InvalidOperationException($"Could not start {fileName}");
    }
}
