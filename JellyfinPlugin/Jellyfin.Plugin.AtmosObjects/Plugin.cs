using MediaBrowser.Common.Configuration;
using MediaBrowser.Common.Plugins;
using MediaBrowser.Controller;
using MediaBrowser.Controller.Plugins;
using MediaBrowser.Model.Serialization;
using Microsoft.Extensions.DependencyInjection;

namespace Jellyfin.Plugin.AtmosObjects;

/// <summary>
/// Serves the Atmos objects of TrueHD tracks as separate audio stems plus
/// position metadata, so a client can place its own spatial sources instead
/// of relying on a Dolby renderer. Decoding is done by truehdd, an external
/// open-source TrueHD decoder the server operator installs.
/// </summary>
public class Plugin : BasePlugin<PluginConfiguration>
{
    public Plugin(IApplicationPaths applicationPaths, IXmlSerializer xmlSerializer)
        : base(applicationPaths, xmlSerializer)
    {
        Instance = this;
    }

    public static Plugin? Instance { get; private set; }

    // Display name and description only: the dashboard shows these, so they
    // avoid the Dolby/Atmos trademarks. The plugin's identity (Id, assembly
    // name, config file name, AtmosObjects/ routes) is unchanged, so an
    // installed copy keeps its configuration and clients keep working.
    public override string Name => "Convolution Object Audio";

    public override Guid Id => Guid.Parse("030dca02-37ea-4c55-a4d7-726bb00db38a");

    public override string Description =>
        "Extracts the sound objects from a film's object-based soundtrack and serves them as FLAC stems with position metadata, for Convolution's spatial film player.";
}

public class PluginConfiguration : MediaBrowser.Model.Plugins.BasePluginConfiguration
{
    /// <summary>Path to the truehdd binary. Empty means "truehdd" next to the plugin's data folder.</summary>
    public string TruehddPath { get; set; } = string.Empty;

    /// <summary>
    /// Path to the harletty binary (DTS:X objects; built by <c>harletty/build.sh</c>). Empty means "harletty"
    /// next to the plugin's data folder. Without it DTS:X tracks are offered but fail to decode.
    /// </summary>
    public string HarlettyPath { get; set; } = string.Empty;

    /// <summary>Path to the Vergence CLI, which reads Blu-ray ISOs and folders. Empty means "vergence" (or, from before the rename, "mvc3d") next to truehdd's default. The key keeps its old name so saved configurations still apply.</summary>
    public string Mvc3dPath { get; set; } = string.Empty;

    /// <summary>
    /// ISO 639-2 code of the audio language to decode when an item has
    /// several object-audio tracks (a German disc lists German first).
    /// </summary>
    public string PreferredAudioLanguage { get; set; } = "eng";

    /// <summary>Where prepared scenes are stored. Empty means &lt;cache&gt;/atmos-objects.</summary>
    public string CacheDirectory { get; set; } = string.Empty;

    /// <summary>Segment length in seconds; every segment is one FLAC file per channel group.</summary>
    public int SegmentSeconds { get; set; } = 10;

    /// <summary>How many segment encoders run at once.</summary>
    public int EncoderParallelism { get; set; } = 4;

    /// <summary>Video segments kept per item before the least recently used are dropped. Every picture tier counts.</summary>
    public int VideoCacheMegabytes { get; set; } = 4096;

    /// <summary>Offer lower picture tiers (1440p, 1080p HEVC) of a larger film's video, transcoded on request.</summary>
    public bool PictureTiers { get; set; } = true;

    /// <summary>Length of a side-by-side stream segment made from spatial video (1-10 s).</summary>
    public double SpatialSegmentSeconds { get; set; } = 4;

    /// <summary>Squeeze each eye to half width, so the side-by-side picture is one eye's size.</summary>
    public bool SpatialHalfWidth { get; set; }

    /// <summary>Cap each eye's longer side in pixels (0 keeps the recording's: 2200 for a Vision Pro).</summary>
    public int SpatialMaxEye { get; set; }

    /// <summary>low, standard, high or max: the bits per pixel the side-by-side picture gets.</summary>
    public string SpatialQuality { get; set; } = "standard";

    /// <summary>Side-by-side segments kept for all items together before the least recently served are dropped.</summary>
    public int SpatialCacheMegabytes { get; set; } = 4096;

    /// <summary>How many spatial videos convert at once on the server.</summary>
    public int SpatialRuns { get; set; } = 2;

    /// <summary>Analyse 3D titles for Smooth Motion (a Mac server, vergence and the models needed).</summary>
    public bool SmoothMotion { get; set; } = true;

    /// <summary>Folder of the Smooth Motion Core ML models. Empty means smooth-motion-models beside vergence.</summary>
    public string SmoothMotionModelsPath { get; set; } = string.Empty;

    /// <summary>
    /// A Vergence analysis coordinator (http://host:8420). When set with a token, titles are analysed by its
    /// workers instead of on this server, and the SmoothMotion routes pass through to it.
    /// </summary>
    public string AnalysisCoordinatorUrl { get; set; } = string.Empty;

    /// <summary>The coordinator token (<c>vergenced token add jellyfin --grants play</c>).</summary>
    public string AnalysisCoordinatorToken { get; set; } = string.Empty;

    /// <summary>A SubDL API key (subdl.com, free). With one, the server offers SubDL as a subtitle source and downloads each subtitle once for every device.</summary>
    public string SubdlApiKey { get; set; } = string.Empty;

    /// <summary>SubDL's API base. Empty means https://api.subdl.com/api/v2; set it to point the provider at a stand-in for tests.</summary>
    public string SubdlBaseUrl { get; set; } = string.Empty;

    /// <summary>Downloads allowed per UTC day (a free SubDL key has 50). The rest are refused with a message, so a runaway library scan can't burn the account.</summary>
    public int SubdlDailyDownloads { get; set; } = 45;
}

public class PluginServiceRegistrator : IPluginServiceRegistrator
{
    public void RegisterServices(IServiceCollection serviceCollection, IServerApplicationHost applicationHost)
    {
        serviceCollection.AddSingleton<AtmosSceneService>();
        serviceCollection.AddSingleton<VideoSegmentService>();
        serviceCollection.AddSingleton<SpatialStreamService>();
        serviceCollection.AddSingleton<SubtitleStreamService>();
        serviceCollection.AddSingleton<SmoothMotionService>();
        serviceCollection.AddSingleton<SmoothMotionCoordinator>();
        serviceCollection.AddSingleton<MediaBrowser.Controller.Subtitles.ISubtitleProvider, SubdlSubtitleProvider>();
    }
}
