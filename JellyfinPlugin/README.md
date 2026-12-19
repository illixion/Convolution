# Atmos Objects (Jellyfin plugin)

Serves the Atmos objects inside a film's audio track as separate audio stems
plus their position metadata, so Convolution can place its own spatial sources on
the Vision Pro instead of needing a Dolby renderer. No Dolby code is involved.
Three source formats are supported, picked per item (TrueHD preferred, since
it's the higher-quality format and lossless; then DTS:X, lossless too; EAC3
as a fallback):

- **TrueHD Atmos** — decoded by an external subprocess,
  [truehdd](https://github.com/truehdd/truehdd), an open-source TrueHD
  decoder, with a small patch of ours (below).
- **DTS:X** on DTS-HD MA (Jellyfin's profile "DTS-HD MA + DTS:X", 48 kHz) —
  decoded by an external subprocess,
  [harletty](https://github.com/harletty/harletty-bridge), a truehdd fork
  that also turns DTS:X into a DAMF master set, with two small patches of
  ours (`harletty/`, below). **Offered only to a client that asks for it**
  (`objectCodecs=…,dtsx`): Convolution's sideload build does, its App Store
  build never does (`HYPNOS_DTSX` in the app).
- **E-AC-3 with JOC objects** (Dolby Digital Plus Atmos) — decoded in-process
  by [Cavern](https://github.com/VoidXH/Cavern), an open-source spatial audio
  engine, via its `Cavern.Format` NuGet package. See "Dependencies" below for
  the licence terms this brings — Cavern must stay confined to this plugin.

Whatever the source, the plugin's own output — `scene.json`, segment Events (DAMF
room-space positions), FLAC channel groups — is identical, so Convolution clients
need no changes to play any of them. A DTS:X master set's bed is a whole 7.1
(TrueHD Atmos scenes carry only an LFE bed), and a client plays bed elements
unspatialised, so for DTS:X every bed channel but the LFE is served as an
object pinned at its speaker (`PinnedBedEvents` in `DamfScene.cs`); the
heights come from harletty's `--bed-conform` as static objects. See `Eac3AtmosDecoder.cs` for the
Cavern→DAMF coordinate mapping and why E-AC-3 needs no restart-point search
the way TrueHD does.

Decoding is live: a client can start or seek anywhere in a film and the
plugin decodes from that point on request. It serves the first segment about
a second later, and each segment it decodes is cached for next time.

## Blu-ray discs (ISO or BDMV folder)

ffmpeg reads a disc only through its `bluray:` input (libbluray), which reads
an ISO at a few MB/s and can't seek in usable time: on servo a cut an hour
into *Bumblebee 3D* took 75 s to start, and passing the raw `.iso` path the
way a file is passed fails outright. For a disc item (`VideoType` BluRay, or
an ISO whose `IsoType` is BluRay) the plugin instead feeds ffmpeg through its
stdin from `vergence stream DISC --seek S` (`DiscFeed.cs`). Vergence is an MIT
Swift Blu-ray reader (not yet published) that jumps to the clip entry point
before `S` straight from the disc's EP map. It writes the feature
playlist's own clips, so ffmpeg sees the streams in the order Jellyfin's
`bluray:` probe lists them, and with the clip's own timestamps, which `bluray:` passes
through as well. The stream indexes in MediaStreams, the origin probe and the
seek arithmetic are unchanged; Vergence seeks in playlist time, so the plugin
subtracts the origin. Measured on servo with the same pipeline: first decoded
audio 3.7 s after a seek to one hour, then about 6.5× realtime.

Blu-ray carries object audio only in TrueHD, so a disc has no E-AC-3 path.

## Transport streams (M2TS)

A Blu-ray's streams also come as one `.m2ts` (a disc's SSIF copied out, a
tsMuxeR remux), which ffmpeg reads like any file. Two things differ from
Matroska, because a transport stream's clock doesn't start at 0 (a Blu-ray or
tsMuxeR M2TS starts near 600 s):

- **Seeks are on the file's own clock.** The cut's `-ss` is the origin plus
  the segment's time, and ffmpeg adds the file's start time to `-ss` unless
  told not to, so on an M2TS the cut landed past the end (a seek to 644 s
  began at 706 s, the last second). Both cuts (`RunDamfSessionAsync`,
  `Eac3AtmosDecoder`) pass `-seek_timestamp 1`, which changes nothing for
  Matroska.
- **The length counts from the start time.** Jellyfin's run time is a length
  from the file's start time, so the scene's estimated frame count is run time
  − (origin − start time), the start time read by the same ffprobe as the
  origin (`ProbeOrigin`); run time − origin gave −48 segments. A layout cached
  with a frame count of 0 or less is estimated again.

Checked on the native dev Jellyfin's "Object Transport (2020)" (the Atmos demo
muxed by tsMuxeR): a scene from 44 s in cut at frame 2109960 (43.958 s), the
frame a replay of the solver over the same packets gives, and its segments
served. A plain TrueHD 7.1 track is listed like an Atmos one and answers 422
("no object presentation") once decoded; the app then plays the file's own
sound.

## Audio tracks

`GET /AtmosObjects/{id}/Tracks?languages=eng,deu` lists an item's object-audio
tracks (TrueHD first, then DTS:X, then E-AC-3; a disc has no E-AC-3) with index, codec
(`truehd`, `dtsx`, `eac3`), language and a display title, the default marked.
Every request takes `objectCodecs`, the formats the client may play
(`truehd,eac3` when absent): DTS:X tracks are listed, chosen as a default and
decoded only for a client that adds `dtsx`. Every audio request takes
`audioStream=<index>` to name a track; each track is its own scene, decoded and
cached separately (`AtmosTracks.cs`: the scene id is derived from the item id and
the stream index), so switching back and forth keeps both. Without
`audioStream`, the default is the first track in the first of `languages` (a
client sends its device languages), then `PreferredAudioLanguage` (default
`eng`), then the first track; codes are compared in ISO 639-2/T form (`ger` and
`de` count as `deu`). `bluray:` reports no languages, so a disc's come from
`vergence streams` (the playlist's STN table), matched to ffmpeg's index by PID;
*Bumblebee 3D* is a German release that lists German first. A cache from before
per-track scenes is adopted by its track's scene (`track.txt`, else the first
TrueHD track).
A track's `index` is Jellyfin's, which numbers a file's external subtitle files
first (with a sidecar `.srt`, a film's TrueHD is Jellyfin's 3 and ffmpeg's 1);
the decoders are fed the file's own index, its position among the embedded
streams. Before that was fixed every decode of such a film failed or read the
wrong stream, so verdicts are kept in `unsupported-truehd-eac3-dtsx.txt` now and
older `unsupported-truehd-eac3.txt` ones are asked again.
Known limits: both tools pick the feature as the longest title (Vergence the
longest 3D one), which agrees on ordinary discs; a feature made of several
clips restarts its timestamps at each clip, as it does through `bluray:`.

## Dependencies

| Library | Used for | Distribution | Licence |
|---|---|---|---|
| [truehdd](https://github.com/truehdd/truehdd) | TrueHD decode (external subprocess) | Source pinned + patched, built locally (`truehdd/build.sh`) | Apache-2.0 |
| [harletty](https://github.com/harletty/harletty-bridge) | DTS:X decode (external subprocess) | Source pinned + patched, built locally (`harletty/build.sh`) | Apache-2.0 sources; the binary links the LGPL-2.1+ `dca` crate, so it is conveyed under LGPL-3.0 |
| Vergence | Reading Blu-ray ISOs and folders (external subprocess, disc items only) | Built from source (`swift build -c release`) | MIT |
| [Cavern](https://github.com/VoidXH/Cavern) / `Cavern.Format` | E-AC-3 JOC decode (in-process) | Official NuGet packages, `Cavern`/`Cavern.Format` 2.1.0, referenced by the `.csproj` | Custom, free but requires crediting the creator — see below |

Full licence texts and the required Cavern credit are in
[`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md) at the repo root.
**Cavern's licence requires naming the creator with a link
(<http://en.sbence.hu>) wherever it's used publicly or commercially** — that
credit is in the notices file; don't drop it if this plugin is redistributed.

## Install

> **Keep Jellyfin and this plugin up to date, by hand.** Jellyfin has no
> auto-update for the server on macOS or Windows (the installers don't
> update themselves, and a Docker image only changes when it is pulled
> again), and a plugin installed by copying its files, like this one, never
> updates either. Each plugin build targets one Jellyfin version: this one
> is for **Jellyfin 12.2**, and it won't load on 10.x. After upgrading
> Jellyfin, rebuild and copy the plugin again (steps below), set
> `targetAbi` in the plugin folder's `meta.json` to the new version, and do a
> full restart. Newer plugin features need a matching build: the converted
> picture Convolution plays Dolby Vision profile 5 in 3D with (Picture tiers,
> below) is new in this one. Before a major Jellyfin upgrade, stop the server
> and back up its `config`, `data` and `plugins` folders: the database is
> migrated on the first start and can't be taken back to the old version.

1. Build the plugin: `dotnet build Jellyfin.Plugin.AtmosObjects -c Release`.
   This targets .NET 10 and Jellyfin 12.2 (12.x dropped the legacy
   `X-Emby-Token` header and `api_key` query: clients send
   `Authorization: MediaBrowser Token="…"` or `ApiKey=`, which 10.11 also
   accepts). `Cavern`/`Cavern.Format` restore
   from NuGet automatically; nothing extra to build for the EAC3 path.
2. Build truehdd (only needed for the TrueHD path — EAC3 items decode without
   it): `truehdd/build.sh`. It clones upstream at a pinned commit, applies
   `truehdd/*.patch` and runs `cargo build --release`. For DTS:X, build
   harletty the same way: `harletty/build.sh` (about a minute on an M-series
   Mac; it needs no Omniphony checkout, see the patches below).
3. Copy `bin/Release/net10.0/Jellyfin.Plugin.AtmosObjects.dll` into
   `<jellyfin data>/plugins/AtmosObjects_0.1.0.0/` (this now also carries the
   `Cavern.dll`/`Cavern.Format.dll` NuGet assemblies — `dotnet build` copies
   them into the same output folder, no separate step), and point the plugin
   at truehdd in
   `<jellyfin data>/plugins/configurations/Jellyfin.Plugin.AtmosObjects.xml`:

   ```xml
   <PluginConfiguration>
     <TruehddPath>/path/to/truehdd/checkout/target/release/truehdd</TruehddPath>
     <HarlettyPath />              <!-- empty: harletty next to the default truehdd; only DTS:X items need it -->
     <Mvc3dPath />                 <!-- empty: vergence (or mvc3d, from before the rename) next to the default truehdd; only Blu-ray items need it -->
     <PreferredAudioLanguage>eng</PreferredAudioLanguage>  <!-- ISO 639-2, among several object-audio tracks -->
     <CacheDirectory />            <!-- empty: <jellyfin cache>/atmos-objects -->
     <SegmentSeconds>10</SegmentSeconds>
     <EncoderParallelism>4</EncoderParallelism>
     <VideoCacheMegabytes>4096</VideoCacheMegabytes>
   </PluginConfiguration>
   ```
4. Restart Jellyfin.

### The truehdd patch

Upstream truehdd writes object audio only as a CAF file, and it seeks back
at the end to fill in the length, so the audio can't be read while the
decode is still running. `truehdd/audio-stdout.patch` adds
`decode --audio-stdout`, which streams the same samples to stdout as raw
24-bit little-endian PCM. The DAMF header and metadata still go to files;
upstream already flushes the metadata after every update. The patch is small
and self-contained, and could be offered upstream.

### The harletty patches

`harletty/cli-workspace.patch` trims the repository's Cargo workspace to the
CLI and its decoders: the runtime bridge plugins beside it need an Omniphony
checkout the CLI never links.

`harletty/audio-stdout.patch` adds `decode --audio-stdout` for DTS input, the
same contract as truehdd's: 24-bit little-endian PCM, the master set's
channels interleaved in its order, on stdout; the `.atmos` header (written at
the first spatial frame) and `.atmos.metadata` (flushed every frame) go to
`--output-path`. Right after a seek a DTS:X track's first frames can come out
of the core alone (5.1) until the extension substream's lossless data syncs,
and harletty then rewrites the file it began as the master set's head, which
a pipe can't be: those frames are held in memory until the first spatial
frame (or 4 s, after which the stream is taken for the plain bed it is). The
plugin runs it as `harletty --codec dts decode - --audio-stdout --bed-conform
--output-path …`.

Measured on a 2:06:48 MakeMKV remux's DTS:X 7.1 track ("DTS:X-7.1.4",
Height presentation: 7.1 bed plus 4 fixed heights) on servo: a minute cut
an hour in decoded in 0.41 s; stdout and the CAF hold the same samples;
segment 2 of a session started mid-file matched a straight decode of the
cut at lag 0 (within the 16-bit FLAC's dither). DTS frames are 512 samples, and
a file cut by ffmpeg without `-copyts` has timestamps up to a millisecond
off their frame (rounded twice), so the start solver allows 1.5 ms for DTS
where TrueHD's 40-sample units get the half-millisecond of one rounding.

## API

Every endpoint needs normal Jellyfin authentication (an API key or a user token).

| Request | Returns |
|---|---|
| `GET /AtmosObjects/{itemId}/Scene?startSeconds=T` | The layout. With nothing cached, it starts a decode at `T` and waits for it. 422 if the track has no objects |
| `GET /AtmosObjects/{itemId}/Segments/{n}/Events` | Position/gain events for segment `n` |
| `GET /AtmosObjects/{itemId}/Segments/{n}/{g}` | FLAC audio for segment `n`, channel group `g` |
| `GET /AtmosObjects/{itemId}/Segments/{n}/Bundle?codec=aac\|opus&bitrate=B&budget=T` | Every channel of segment `n` in one lossy bundle: `B` the average bits per second per audible channel, `T` an optional cap on the whole segment (see [Compressed bundles](#compressed-bundles)) |
| `GET /AtmosObjects/{itemId}` | `{state, progressSeconds, durationSeconds, error}`, where `state` is `none`, `partial`, `preparing`, `ready`, `unsupported` or `failed` |
| `POST /AtmosObjects/{itemId}/Prepare` | Decodes the whole film into the cache in the background |
| `GET /AtmosObjects/{itemId}/Video` | The video index: segment start times, range info and the picture tiers on offer (see [Video](#video)) |
| `GET /AtmosObjects/{itemId}/Video/Init?height=H` | The video's fragmented-MP4 init segment |
| `GET /AtmosObjects/{itemId}/Video/Segments/{n}?height=H` | Video segment `n`: one keyframe interval, in film time |

`height` is optional on both: absent, the film's own video, copied; `1440`
or `1080`, that [picture tier](#picture-tiers), transcoded on request. Any
other value is a 400, and a tier the index doesn't offer for the item a 404.

| `GET /Spatial/{itemId}` | Whether the item is spatial video, and its side-by-side stream: `{spatial, reason, width, height, eyeWidth, eyeHeight, video3DFormat, hdr, durationSeconds, segmentSeconds, segments, bitsPerSecond, playlist}` (see [Spatial video](#spatial-video)) |
| `GET /Spatial/{itemId}/main.m3u8` | HLS media playlist of the side-by-side stream |
| `GET /Spatial/{itemId}/init.mp4`, `/Segments/{n}.m4s` | Its init segment and segment `n`, converted on request |
| `GET /FilmSubtitles/{itemId}/{streamIndex}.vtt?startSeconds=T&durationSeconds=D` | An embedded text subtitle stream as WebVTT from `T` (default 0) on, to `T + D` when `durationSeconds` is given (else to the end), written as the file is read (see [Subtitles](#subtitles)). `X-Subtitles-Complete: 1` when it is the whole track, kept from an earlier run. 404 for external files and image subtitles |

A segment request waits until that segment has been decoded, up to 45 s. It
starts a decode at that segment unless one is already running just before
it.

The layout (`scene.json`, version 2) contains:

- `sampleRate`, `segmentFrames` and `segmentCount`.
- `frameCount`: estimated from the item's runtime until a decode reaches the
  end; `frameCountExact` says which.
- `groups`: the audio channels in each group's FLAC, in file order.
- `startSeconds`: the container time of frame 0, which is the audio
  track's first access unit (TrueHD) or the first sample of the EAC3 decode.
- `elements`: `{id, channel, kind: bed|object, bedChannel?}`.

Events are `{id, t, ramp, gain, pos?}`:
- `t` and `ramp` are scene frames and `gain` is in dB.
- `pos` is DAMF room space: x from −1 (left) to +1 (right), y from −1 (back)
  to +1 (front), z from 0 (ear level) to 1 (ceiling).
- A position is reached linearly over `ramp` frames.
- Each segment's list opens with a snapshot of every element as it stands at
  the segment's first frame, so a segment can be used on its own.

## Compressed bundles

For links that can't carry lossless object audio (cellular, a hotel's Wi-Fi), a
segment can be fetched as one bundle holding a mono AAC (M4A) or Opus (Ogg)
stream per channel. The scene's `bundleCodecs` lists what the plugin serves; a
client that doesn't see it stays on FLAC. Bundles are made from the cached FLAC
the first time they're asked for and kept next to it
(`seg/<n>.<codec>-<kbps>k[-t<kbps>k].b2.aob`).

- **`bitrate` is the average per audible channel, `budget` the cap on the
  whole segment.** `bitrate` is 16–256 kbps in steps of 8 (default 64): each
  distinct value is a file kept for every segment, so a request is rounded to
  it. `budget` is bits per second as sent, containers included, in steps of
  32 kbps from 64 kbps; with it a client says what its link carries however
  many channels the scene has (128 audible channels at 64 kbps would be
  8 Mbps).
- **The bits are not shared evenly** (`BundlePlanner`). Every channel is its
  own stream, so a flat rate spends as much on the low-frequency bed and on a
  whisper under the mix as on the dialogue. Instead:
  - The LFE gets a third of the average (16–32 kbps), and what it doesn't use
    goes to the others. It is not low-passed first: a 160 Hz biquad delays it
    1.5 ms against every other channel for a 1% saving, which the encoder's
    own bandwidth at that rate gives anyway.
  - Roles come from **where the element sits** in the segment's events, not
    from its bed name: a Dolby Atmos track's only bed is usually the LFE (the
    speaker channels arrive as objects; the demo's centre is an object at
    (0, 1, 0)). Front centre, where dialogue is, weighs 1.5; the rest of the
    front stage 1.25.
  - Coding noise is heard against the mix, so a channel far under the loudest
    needs fewer bits: weight 1 within 12 dB of it, falling to 0.45 at 48 dB
    under (about 1 kbps per dB at 64 kbps).
  - Nobody gets under half the average, or over twice it.
  - Levels include the element's metadata gain, which the client applies: a
    channel its gain mutes is silent whatever its PCM holds, and isn't sent.
  - Under a budget the floors fall to 16 kbps, and past that the quietest
    channels are **left out** rather than every channel coded badly. A left-out
    channel has no stream but an audible peak in the header.
- **One request per segment, whatever the channel count.** A scene with
  hundreds of objects would otherwise be hundreds of requests per segment.
- **One mono stream per channel.** Objects are rendered one by one, so joint
  stereo coding has nothing to exploit, and mono never meets an encoder's
  channel-layout limits (`libfdk_aac` and Apple's decoders top out at 8
  channels; Apple won't decode multichannel Ogg Opus at all).
- **Silent channels aren't sent.** Idle objects cost 12 header bytes. The
  FLAC is dithered, so "silent" means a peak under −80 dBFS.
- **Each stream starts with 100 ms of the previous segment** (pre-roll), which
  the client drops. Measured on a chirp: at a join, the error RMS was 0.0057
  for one continuous encode, 0.0069 with the pre-roll and 0.0086 without.
  The decoded audio lines up with the FLAC to the sample, on every channel
  (check lags, not just SNR: an aligned comparison hid a filter's delay once).
- **Per-channel RMS and peak in the header**, as heard (gain included), so a
  client that can't decode everything before the segment plays can keep the
  loudest channels.
- AAC is AAC-LC through `libfdk_aac`. jellyfin-ffmpeg's build has no HE-AAC
  ("Unable to set the AOT 5"). Its M4A container costs about 2.6 kbps a stream
  (a 16 kbps stream comes to 18.8): `budget` accounts for it.

Layout, little-endian, version 1:

| Offset | Field |
|---|---|
| 0 | `"AOB1"` |
| 4 | u16 version (1) |
| 6 | u16 codec: 1 AAC/M4A, 2 Opus/Ogg |
| 8 | u32 sample rate |
| 12 | u32 frames in the segment |
| 16 | u32 pre-roll frames |
| 20 | u32 channel count (the scene's channels, in channel order) |
| 24 | per channel, 12 bytes: u32 stream length (0 = not sent), f32 RMS dBFS, f32 peak dBFS (both as heard). Not sent with a peak under −80: silent. Not sent above it: left out for the budget |
| … | the streams, in channel order; each decodes to pre-roll + frames samples |

Measured on the Dolby demo (12 channels, 10 s segments; 8–10 audible), against
the same audio at a flat rate and the same bytes (waveform SNR of the sum of
all channels against the sum of their errors, as a stand-in for what is heard
against the mix):

| Segment, rate | Flat | Planned |
|---|---|---|
| 3 @ 64 kbps | 18.96 dB | 19.17 dB |
| 5 @ 64 kbps | 25.24 dB | 27.17 dB |
| 5 @ 32 kbps | 17.45 dB | 19.18 dB |
| 9 @ 32 kbps | 25.42 dB | 27.43 dB |
| 2 @ 32 kbps | 24.38 dB | 24.50 dB |

The gain is small where the channels are alike and up to 2 dB where the LFE or
a quiet channel was being overpaid; it was never negative. The centre gains
1.8 dB of its own SNR. The LFE at a third of the average still decodes at 29–40
dB SNR, with its noise 67–72 dB under full scale. The budget holds: 192 / 96 /
64 kbps requests came to 196 / 96 / 65 kbps on the wire.

Overall: FLAC 3.99 MB (3.2 Mbps) against 0.67–0.84 MB (AAC at 64 kbps); built
in about 0.4 s. Server cost: one encoder run of 64 mono 10 s channels takes
0.71 s (AAC) or 1.17 s (Opus) in the dev container, and runs go
`EncoderParallelism` at a time. Client cost (RAVEFilm, M-series Mac): 224 AAC
channels × 10 s decode in 0.31 s on 6 cores. `dotnet run` on
`JellyfinPlugin/BundlePlannerCheck` checks the planner's rules.

A client on Android or a Quest decodes the Opus streams with libopus or
MediaCodec (`audio/opus`, after reading the Ogg pages); the bundle needs
nothing else from the platform. Ogg's pages cost nothing worth counting and
the encoder runs variable-rate, so an Opus bundle comes in at or under what
was asked.

## Video

The plugin also serves the film's video track, copied untouched, so a
client can render it on the same clock as the object audio (Convolution feeds it
to `AVSampleBufferDisplayLayer`, which does the decoding and Dolby Vision
display management itself).

- **Segments are keyframe intervals** read from the Matroska Cues, the
  file's own seek index. Reading it takes a fraction of a second, where
  scanning packets would read the whole file. On a UHD remux the intervals
  run 1–10 s, 5 s on average. Only Matroska is supported for now.
- **Each segment is fragmented MP4 in film time:** its first frame presents
  at `segmentStarts[n]`, the same time base as the scene's `startSeconds`.
- **Dolby Vision profiles 5, 8 and 10 keep their configuration** (`dvh1`
  with `dvcC`/`dvvC`). Profile 7's enhancement layer can't be decoded on
  Apple hardware, so it is served as its HDR10 base layer (`hvc1`).

The index (`index.json`) contains `segmentStarts`, `durationSeconds`,
`codec`, `videoRange` (Jellyfin's range type), `dvProfile`,
`dolbyVision` and `pictureHeights`, the lower tiers on offer, largest first
(empty from a plugin older than tiers).

A request for a segment that isn't cached starts a run: jellyfin-ffmpeg seeks
and copies up to two minutes of video through its HLS muxer, split at every
keyframe, and each finished segment is moved into the cache. Two ffmpeg
quirks are corrected rather than trusted to flags:

- **The seek can land one keyframe interval early.** A second output
  (`mkvtimestamp_v2`) reports the first packet's original decode time,
  which identifies the keyframe the run really starts on.
- **The HLS muxer rebases timestamps to zero.** Each segment's `tfdt` is
  shifted back so its first frame presents at the keyframe's film time.

Segments are the film's own bitstream, so a full cache would duplicate the
file. Beyond `VideoCacheMegabytes` per item (default 4096) the least
recently used segments are dropped, the picture tiers' (below) counted with
the original's.

A run's last HLS segment is cut short by the run's end (half a second into
the interval after its last segment) and is dropped, unless it is the film's
own last. It used to be cached as that next segment, so a client playing on
got half a second of it and then a frozen picture until the segment after.

On The Wild Robot (UHD, Dolby Vision profile 8.1), from a Mac over the tailnet:
- The index is served in 0.26 s.
- A cold mid-film segment arrives in 1–2 s.
- Segments the same run has already copied arrive in about 0.1 s.
- Consecutive segments are continuous in decode time, and each first frame
  lands on its index time within the Cues' 1 ms rounding.

### Picture tiers

A UHD remux is 50–90 Mbps, and a client's AI 3D (depth from the picture)
can't keep up with 4K. So the index also offers lower tiers of the picture,
named by height, each fitting a 16:9 box: **1440** (2560×1440, 24 Mbps) and
**1080** (1920×1080, 14 Mbps). A scope film (3840×1600) at 1080 is
1920×800. A source gets the tiers whose box is smaller than it in either
dimension: 2160p gets both, 1440p gets 1080, 1080p none.

- **Same index, same film time.** A tier is cut on the original's keyframe
  index, so segment `n` of every tier covers the same film time and a client
  can change tier at any segment boundary, with that tier's init.
- **Made like a copy run, with the codec swapped.** The run decodes from the
  keyframe it lands on (`-noaccurate_seek`), scales, and encodes 10-bit HEVC
  (`hvc1`, Main 10) with a keyframe forced at every index segment start inside
  it (`-force_key_frames`, 8 ms ahead of the Cues' time, in film time since
  the run keeps the film's timestamps) and none of the encoder's own, so the
  HLS muxer's split at every keyframe still yields one index segment per
  output segment and the same matching and `tfdt` shift apply. The init loses
  the edit list's empty edit (the film time the run started at), so every run
  writes the same init.
- **Encoder:** `hevc_videotoolbox` when jellyfin-ffmpeg lists it (a Mac
  server), else `libx265` (`veryfast`); listed once per server start. No
  HEVC encoder, or `PictureTiers` off in the configuration, offers no tiers.
- **Colour:** HDR10 and HLG keep their transfer and BT.2020 tags (x265 writes
  the HDR10 SEI). Dolby Vision is not carried: profiles 7, 8 and 10 are
  served as their base layer (`hvc1`). Profile 5 has no base layer a decoder
  shows correctly without its RPU, so its tiers apply the RPU first and come
  out HDR10 (PQ, BT.2020): `tonemap_videotoolbox` on VideoToolbox-decoded
  frames when the server encodes with VideoToolbox, else `tonemapx` on the
  CPU, both with `apply_dovi=1:tonemap=none` (jellyfin-ffmpeg's own filters;
  stock ffmpeg has neither, and then profile 5 gets no tiers). On an M1 that
  is 3× realtime at 1080 (VideoToolbox) or 1.25× (`tonemapx`). This is how
  Convolution plays profile 5 in 3D: the app never applies an RPU itself
  (only the system's own renderer reads it), so its 3D picture comes from a
  converted tier. Jellyfin's own transcoder can't do this: it maps Dolby
  Vision to SDR only, and its VideoToolbox path skips profile 5. No audio.
- **Runs are per tier.** A seek cancels runs of the same tier only, so a
  client changing tier can still be fed from the other while it does. An
  `Init` request with no run of that tier makes segment 0 alone, rather than
  encoding the film's opening alongside the client's next run.

Checked on the dev instance (Linux, so `libx265`) with the UHD Dolby Vision
8.1 demo: 1080 and 1440 segments present at the original's segment times
(within the Cues' 1 ms), one keyframe each and the original's frame counts,
HEVC Main 10 PQ BT.2020 without the RPU; init plus consecutive segments
decode cleanly, and the original's segments 10–11 followed by the 1080 tier's
12–13 decode as one stream. The container's four Arm cores make 1080 at
about 0.3× realtime (a cold mid-film segment in 11–14 s), too slow to watch;
VideoToolbox on a Mac (the native dev instance, `scripts/dev-jellyfin.sh
native up`, then Homebrew ffmpeg 8.1, now jellyfin-ffmpeg, on an M-series Mac) serves ten cold 1 s 1080
segments of the 4K demo in 7 s, the first in 2.6 s and the rest in 0.2–1 s
each (software decode and scaling included). An M1 Mac mini running Jellyfin's
own ffmpeg does about the same: 16 cold 1080 segments of a 4K HDR10 film in
6 s, the first in 2.1 s, about 14 Mbps.
`dotnet run` on `JellyfinPlugin/TierPlanningCheck` checks the decisions
(tiers offered, forced keyframes, encoder arguments and choice, the init's
empty edit), which live in `VideoTierPlanning.cs`.

## How live decoding stays sample-exact

Segments from different decodes must line up to the sample, because a seek
can start a new decode while neighbouring segments came from an older one.

1. jellyfin-ffmpeg seeks and copies the TrueHD track out as Matroska
   (`-c copy -copyts`), so every packet keeps its container timestamp.
2. Packets are held back until there is a continuous run that starts at a
   major sync (a TrueHD restart point). Right after a seek, the Matroska
   demuxer delivers the restart-point packet and then jumps a whole restart
   interval ahead. Any timestamp gap drops the run.
3. Every access unit holds a fixed number of samples (40 at 48 kHz), and
   timestamps are rounded to 1 ms. Intersecting the windows allowed by a
   few hundred consecutive packets leaves exactly one possible start frame.
4. The run is fed to truehdd, which decodes it from its first access unit.
   The decoded PCM is placed on the global segment grid, and any partial
   segment at the start is dropped.

On an Endgame UHD remux:
- A decode cut at 20:34 and one cut at 1:30:00 each matched a continuous
  decode of the whole film to the sample.
- The same segment decoded from two different cut points gave bit-identical
  FLAC and identical events.

## EAC3: coordinate mapping and verification

`Eac3AtmosDecoder.cs` decodes E-AC-3+JOC with Cavern instead of solving for a
restart-point run: E-AC-3 frames are independently decodable, so the plugin
just has ffmpeg stream the track as a raw `.ec3` elementary stream on stdout,
from a little before the target segment. The raw stream carries no
timestamps, so a one-packet ffmpeg run with the same input arguments
(`-copyts`, `framecrc` output) reports the container time the cut lands on
first; ffprobe's `-read_intervals` seek read linearly through a 4K Matroska
file on a USB disk and took minutes. Cavern decodes the pipe as it arrives, a short warm-up prefix
(`Eac3PrerollSeconds`, 0.75 s) is discarded, and the rest feeds the same
`Grid` class the TrueHD path uses. The session stops, and kills its ffmpeg,
under the same rules as TrueHD: a newer seek, reaching already-cached
segments, or 10 minutes without a request. Cutting to a file first instead
would make ffmpeg demux to the end of the film before the first segment.

**Cavern → DAMF coordinate mapping**, worked out from
`ObjectInfoBlock.UpdateSource` in Cavern.Format
(`Decoders/EnhancedAC3/ObjectInfoBlock.cs`), whose final line returns
`Listener.EnvironmentSize * new Vector3(x*2-1, rawZ, y*-2+1)` for an OAMD
object's own room-relative coordinates `x`/`y`/`z` (left-right, front-back,
floor-ceiling, each roughly 0..1, raw `z` roughly -1..1):

| DAMF | Cavern world axis | Formula |
|---|---|---|
| `x` (−1 left … +1 right) | `Position.X` | `x / EnvironmentSize.X` |
| `y` (−1 back … +1 front) | `Position.Z` (**not** `.Y`) | `z_cavern / EnvironmentSize.Z` |
| `z` (0 ear … 1 ceiling) | `Position.Y` (Cavern's up axis) | `clamp(y_cavern / EnvironmentSize.Y, 0, 1)` |

X carries straight over; DAMF's front-back `y` is Cavern's *depth* axis
(named `Z` there); DAMF's floor-ceiling `z` is Cavern's *up* axis (named `Y`
there, and clamped to 0 since DAMF has no below-ear-level convention — nor
does truehdd's own TrueHD DAMF output ever emit a negative `z`).

**Verified against the public Dolby Atmos demo** (`DolbyElement4K_VisionAtmos.mkv`,
110 s, TrueHD + EAC3/JOC tracks over the same picture — see
`scripts/dev-jellyfin.sh`'s seeded items) two ways:
- A standalone decode of the EAC3 track (Cavern directly, before this
  mapping reached the plugin) found two objects pinned at the ceiling
  (Cavern's raw, un-mapped Y ≈ 1.0 for ~68% of the run) — through the
  mapping above they come out at `z` within 0.01 of 1.0, as expected.
- **Cross-checked against truehdd's own DAMF output for the same demo's
  TrueHD track**: its two elevated objects (IDs 16/17 in that decode) sit at
  `pos: [-1, 0, 1]` and `[1, 0, 1]` — **exactly** the positions the EAC3 path
  reports for its own two elevated objects (element ids 7/8) through the
  plugin's live `/Segments/{n}/Events` endpoint on the dev instance. The
  non-elevated objects' left/right/front/back spread matches too (front-left,
  front-center, left-side, right-side, back-left, back-right, plus one object
  panning left→right — the same quantized position set turns up in both
  decodes of the same content).

**Decode speed** (this Mac, EAC3 → Cavern, inside the dev Jellyfin
container): a cold decode of the full 109.8 s track — ffmpeg's stream-copy
cut plus Cavern's decode plus FLAC-encoding all 11 segments × 2 channel
groups — completed in 11.8 s wall clock, **≈9.3× real time**.

**A Cavern.Format 2.1.0 bug worth knowing about**: `EnhancedAC3Renderer.Dispose()`
unconditionally disposes its `JointObjectCodingApplier`, which is only ever
constructed on the object-based (JOC) rendering path — decoding a plain,
channel-based E-AC-3 track (no JOC objects at all) and then disposing the
renderer throws `NullReferenceException` inside Cavern's own `Dispose()`.
`DecodeEac3Async` works around this by checking `HasObjects` **before**
entering the `using (renderer)` block, so a no-objects renderer is never
disposed at all (safe here — nothing else holds an unmanaged handle through
it; the underlying reader is disposed separately). Confirmed against
`NoAtmosTest.mkv`, the dev instance's plain-EAC3 seeded item.

## Spatial video

A Vision Pro or iPhone recording is MV-HEVC: two views in one HEVC stream,
of which a Quest or an Android phone decodes only the first. The plugin
streams such an item side by side instead (full resolution per eye, BT.709,
the stereo AAC copied), converting while it plays with Vergence's
`vergence sbs --segments` (the same CLI the disc path uses). Nothing is
converted ahead of time, and the whole video is never stored:

- **`GET /Spatial/{itemId}`** asks `vergence sbs --info` once per item (only
  for HEVC in MOV/MP4; anything else is answered at once) and keeps the
  answer in `info.json`, until the file changes (not when vergence is missing
  or fails, so installing or updating it needs no restart). Convolution's Quest app asks
  for every HEVC MOV/MP4 it plays, and plays `playlist` instead of the file
  when `spatial` is true, as `video3DFormat` (`FullSideBySide`).
- **Segments are on a fixed grid** (`SpatialSegmentSeconds`, default 4 s, from
  the start), not the recording's own keyframes, so a segment's number says
  where it is. Each starts with a keyframe and carries the video's own times,
  so any one can be made alone and segments made by different runs play as
  one stream.
- **A request for a segment that isn't cached starts a run**: `vergence`
  converts two minutes from that segment, and each segment is served the
  moment it is written. A run stops before a segment that is already cached,
  so rewatching converts only what is missing. A request well past a run's
  progress (a seek) cancels it and starts another there; a run nobody has
  asked anything of for two minutes stops.
- **At most `SpatialRuns` (default 2) convert at once** on the server; beyond
  that, the run whose viewer asked least recently stops.
- **The cache is shared and capped**: `SpatialCacheMegabytes` (default 4096)
  for all items together, the least recently served segments dropped first.
  A Vision Pro recording at the default quality is about 35 Mbps, 16 MB a
  segment, so the default keeps about 15 minutes.
- **`SpatialHalfWidth`, `SpatialMaxEye` and `SpatialQuality`** (low, standard,
  high, max) set the picture. The segments of each setting are kept apart.

`dotnet run` on `JellyfinPlugin/SpatialStreamCheck` checks these rules (the
playlist, run ranges, what a seek or the run limit stops, cache trimming and
when `info.json` holds), which live in `SpatialStreamPlanning.cs`.

Decoding MV-HEVC needs Apple's frameworks: this works on a Jellyfin server
running on a Mac (`Mvc3dPath` names `vergence`), and elsewhere every item
answers `spatial: false` with the reason. Converting 4400×2200 runs at about
40 fps on an M5 MacBook Pro, so a 30 fps recording streams with a little to
spare; set `SpatialMaxEye` (1920 gives 3840×1920) on a slower Mac.

Tested on Jellyfin 10.11.11 on macOS with a Vision Pro recording: the stream
fetched in any order, or played straight through by ffmpeg and AVPlayer
(seeks included), holds every frame once at its own time (within 2 ticks of
1/96000 s) and every audio packet, joined across runs.

## SubDL subtitles (one download for every device)

With a SubDL API key in the plugin's settings (`SubdlApiKey`, free at subdl.com: 2,000 searches and 50 downloads a day), the server offers **SubDL (Convolution)** as a subtitle provider (`SubdlSubtitleProvider`, an `ISubtitleProvider`; on Jellyfin 12 it has to be registered with the plugin's service registrator, the host's own discovery of provider classes finds nothing). Jellyfin's own routes then use it, and so does any client: `GET Items/{id}/RemoteSearch/Subtitles/{lang}` lists releases (SubDL's `files/search` with the file's name, ranked by `match_score`, else its title search; the season and episode come from the item) and `POST Items/{id}/RemoteSearch/Subtitles/{id}` downloads one. Jellyfin saves it as an ordinary external subtitle of the item (next to the file or in its metadata folder, per the library's "save subtitles with media"), so every device sees it as a track from then on, and `Stream.vtt` serves it. The downloaded archive is also kept in the plugin's cache by SubDL's id, so the same subtitle asked for again, for a repeat or another item, costs no download. A season pack gives the item's episode, the plain file before the SDH one.

`SubdlDailyDownloads` (default 45) caps the downloads per UTC day so a library-wide fetch can't use the account's 50; past it the provider refuses. **Jellyfin answers 204 to a refused download**, so `GET SubdlSubtitles/Status` (`configured`, `downloadsToday`, `dailyBudget`, `remaining`) is how a client says why nothing arrived. `SubdlBaseUrl` points the provider at another server (tests use a stand-in). The user needs Jellyfin's subtitle-management permission. Checked 2026-12-17 on a throwaway Jellyfin 12.2 container against a stand-in SubDL server: search, ranking, download, the pack pick, the cached repeat, the budget; not against the real SubDL from the plugin. **The key is shared with the clients** (2026-12-19): `GET SubdlSubtitles/Key` returns `{key}` and `PUT SubdlSubtitles/Key` with `{"key":"…"}` sets it (empty removes it), for any signed-in user; Convolution's `SubdlKeySync` pulls it onto a device that has none and pushes a key typed on any device (or held by one while the server has none), so it is entered once.

Saved subtitles and timing (2026-12-18): `SubdlSavedController` keeps, per item, which SubDL subtitles the server holds and the timing correction viewers made (`subdl/saved.json` in the cache folder). `GET SubdlSubtitles/Items/{itemId}` lists them, `PUT …/Items/{itemId}?id=&language=&release=` records one after a RemoteSearch download (404 when the plugin never downloaded it, which is how a refused download shows), `GET …/File?id=` serves the SRT from the cached archive, `PUT …/Delay?id=&seconds=` stores the shared timing.

## Subtitles

Jellyfin's own `Videos/{id}/{source}/Subtitles/{n}/Stream.vtt` extracts an
embedded subtitle stream by reading the whole video file before it sends a
byte (all subtitle streams at once, then cached). An Archer episode on a
network share took 15–90 s to show its first subtitle in Hypnos, and
Jellyfin's web player waits the same; a UHD remux takes minutes.

`FilmSubtitles` (`SubtitleStreamService`) is for Hypnos: ffmpeg seeks to
`startSeconds` with the container's index and streams the stream as WebVTT
while it reads (`-ss T -copyts -start_at_zero … -map 0:s:N -c:s webvtt
-flush_packets 1`), so the cues at the playhead go out in milliseconds and
the rest follow at the speed the file reads. Timestamps are the file's own,
the same timeline as Jellyfin's extraction. The stream is chosen by its place
among the file's embedded subtitle streams (`0:s:N`), because Jellyfin numbers
external files first and its `Index` is off by their count. A run from 0 that
reaches the end is kept under the cache folder as
`v2/{item}/subtitles/{index}-{file mtime ticks}.vtt` and served whole to any
later request; a replaced file gets a new name, and older versions are
deleted when the new one is kept. The client starts a run 30 s before its
playhead (from 0 in the first 90 s), shows cues as they arrive, and asks for
the next window as the playhead nears the end of what it has
(`SubtitleController` in the app). Jellyfin's web player and other clients
keep Jellyfin's own route.

**A run is a window, not the rest of the file** (`durationSeconds=D`, the app
sends 150; 2026-11-23). A subtitle stream is interleaved with the picture, so
ffmpeg reading it from `T` to the end reads every byte of the video in
between. On a 25.7 GB UHD remux that held the pool's disk at 85 MB/s for over
ten minutes and starved the film's own picture segments, which stalled the
movie. With `durationSeconds` ffmpeg stops at `T + D` (`-to`, an output
option on the file's own timeline: an input `-t` is ignored with `-copyts`) and
reads at twice the film's speed after a 45 s burst (`-readrate 2
-readrate_initial_burst 45`), so the cues around the playhead still go out
at once but the disk is not saturated. Such a run is never kept, so a request
with the parameter is served whole only when an earlier unbounded run left the
track on disk; a client without the parameter gets the old unbounded run
(and the cache).

An embedded **PGS** stream (a UHD remux's usual subtitles) comes the same way
from `FilmSubtitles/{id}/{index}.sup`: ffmpeg copies the stream as a `.sup`
file (`-c:s copy -f sup`) instead of converting it, kept whole as
`{index}-{ticks}.sup`. Each route takes only its own kind (`.vtt` text, `.sup`
PGS) and answers 404 for the other, which is also what a plugin from before
`.sup` answers, so the app falls back to Jellyfin's `Stream.pgssub`. Parasite's
English PGS track took about four minutes to arrive that way (2026-11-04). On
the dev instance's `Caption Window (2026)` (synthetic PGS, a caption every 5 s,
`scripts/gen-pgs-sup.py`), a run from 300 s sends its first byte in 81 ms. The
app cuts what has arrived at whole display sets and holds back the last
caption until the set that ends it has come.

## Smooth Motion tracks (3D titles, Mac server)

Convolution doubles a 3D picture's frame rate (Smooth Motion) from one
motion field shared by both eyes, which needs flow and disparity fields
computed ahead by `vergence analyze` with two Core ML models
(`SmoothMotionService`; the design is Hypnos
`docs/plans/blu-ray-3d-smooth-motion.md`). The plugin analyses each 3D
title once and serves the result:

    GET  /SmoothMotion/{id}                ready (chunkSeconds, chunks, frameRate, bytes), running (progress 0-1),
                                           queued, failed or unsupported (reason), or none
    POST /SmoothMotion/{id}/Analyze        analyse now, after any title already running (202; 409 with the reason)
    GET  /SmoothMotion/{id}/Chunks/{n}     seconds [10n, 10n+10) as a track of its own (the header, then its records)
    GET  /SmoothMotion/{id}/Track          the whole track, ranges supported (for downloads)

- **What gets analysed:** a Blu-ray (ISO or folder; vergence reads the MVC
  itself, on the playlist's clock) and a file Jellyfin marks as 3D
  (`Video3DFormat`: half or full side-by-side or top-and-bottom, usually
  from `3D.HSBS` and the like in its name). A packed file is decoded by
  Jellyfin's ffmpeg, its eyes stacked left over right; an H.264 one is
  first copied without its SEI, whose frame-packing message makes ffmpeg 8
  and 9 fail every filter graph ("File exists", -17).
- **When:** the scheduled task "Prepare Smooth Motion for 3D titles"
  (category Convolution, nightly at 01:00) works through every 3D title
  without a track, one at a time; `POST …/Analyze` puts one in the queue
  now. A failed title is skipped by the task until its `failed.txt` is
  removed (a POST tries it again). Cancelling the task stops the title
  running, which starts over next time. Processes run below normal priority.
- **Cost:** on servo's M1, 16 frames a second (53 ms of model time a frame),
  so a two-hour film takes about 3.5 hours; an M2 Max does 28-39. The track
  is about 20-25 KB a frame, 4 GB a film, in
  `<cache>/smooth-motion/<item>/` with `chunks.json` (the byte range of each
  10 s, built once by reading the records' headers). A track made on another
  Mac can be copied there as `track.vgat`; its `chunks.json` is built on
  first use. A chunk is about 4.4 MB
  for a 1080p film, about 3.5 Mbit/s while playing.
- **Needs:** a Mac server (Core ML), the `vergence` binary, and the models
  in `smooth-motion-models` next to it (or `SmoothMotionModelsPath`):
  `RIFE425lite_480x288.mlpackage` and `NeuFlowV2_512x288_1way_i4_fp32.mlpackage`,
  converted by Hypnos `scripts/convert-interp-model.py`. `SmoothMotion=false`
  turns analysis off. Elsewhere every title reports `unsupported` with the
  reason.

- **With an analysis coordinator:** set `AnalysisCoordinatorUrl`
  (`http://host:8420`) and `AnalysisCoordinatorToken` (made with
  `vergenced token add jellyfin --grants play`) and this server no longer
  analyses titles itself. Vergence's coordinator (`vergenced`) hands each
  title to worker machines in 2 s pieces, nearest a player's playhead first
  (Hypnos `docs/plans/analysis-workers.md`). For any item without a finished
  track here, the routes above answer from the coordinator: its status, its
  whole chunks, and `Analyze` queues the item there. The nightly task
  queues every 3D title there instead of analysing. A track already
  finished here is still served from here. Checked on the dev instance:
  status and Analyze pass through, and a chunk read through Jellyfin is
  byte for byte the coordinator's.

The player (`SmoothMotionTracks` in the app, Vergence's
`StreamingAnalysisTrack`) keeps the chunk at the playhead, three after it
and one before, fetching the nearest missing two at a time; a seek passes
frames through un-interpolated until its chunk arrives. Checked on the dev
instance (`scripts/dev-jellyfin.sh native`, Twin Horizon): analyse, status,
chunks, the whole track and a range, and every pair read through the chunks
equal to the whole file's (Vergence's `aServersChunksGiveTheWholeTracksFields`,
`VERGENCE_TEST_CHUNKS`).

## Handoff (Convolution's own)

Apple's Handoff works only between iOS, macOS and visionOS devices, and never on Apple TV. The plugin gives every
Convolution device a private one over the server (`HandoffService`, `HandoffController`):

- `PUT /Handoff` `{deviceId, deviceName, target: {kind, itemId, link, title}, positionSeconds}`: a device says what it is
  playing. `kind` is `item` (a Jellyfin item id) or `link` (a `hypnos://` link: YouTube, a Stash scene, a direct stream).
  Sent every ~10 s while playing. 400 for anything else, so a peer is never handed an arbitrary URL.
- `DELETE /Handoff/{deviceId}`: playback stopped.
- `GET /Handoff?exceptDevice=ID`: what the signed-in user's *other* devices are playing, newest first.

Per user, **memory only** (a restart forgets it), entries expire 90 s after their last renewal, at most 16 devices per user.
Answers are PascalCase (Jellyfin's JSON options; verified on 12.2). A client that gets 404 (an older plugin) falls back to Jellyfin's own `/Sessions` for Library titles.
`dotnet run --project HandoffCheck` checks the store.

## Cache and sessions

```
<cache>/v2/<itemId>/scene.json
<cache>/v2/<itemId>/seg/<n>.events.json
<cache>/v2/<itemId>/seg/<n>-<g>.flac      16-bit FLAC with TPDF dither, ≤8 channels
<cache>/v2/<itemId>/video/index.json      keyframe index
<cache>/v2/<itemId>/video/init.mp4        video init segment
<cache>/v2/<itemId>/video/<n>.m4s         video segment n (LRU-trimmed)
<cache>/v2/<itemId>/video/<height>/init.mp4, <n>.m4s   a picture tier's (trimmed with the original's, one budget per item)
<cache>/spatial/<itemId>/<variant>/info.json   what vergence --info said
<cache>/spatial/<itemId>/<variant>/init.mp4    side-by-side init segment
<cache>/spatial/<itemId>/<variant>/<n>.m4s     side-by-side segment n (LRU-trimmed across items)
```

- A segment counts as cached once its last group's FLAC exists. Each file is
  written under a temporary name and then renamed into place.
- A decode keeps running ahead of the viewer. It stops at the end of the
  film, after running into two cached segments, or when nobody has asked for
  the item in 10 minutes.
- Reaching the end records the exact frame count. If every segment is then
  cached, the item is marked `ready`.
- The kept FLAC costs about 1 GB per hour of film.
- A track that decodes cleanly without an Atmos object presentation (TrueHD)
  or without any JOC dynamic objects (EAC3) is marked `unsupported` and isn't
  retried. An item with neither a TrueHD nor an EAC3 audio track at all is
  marked `unsupported` immediately, with no decode attempt.
