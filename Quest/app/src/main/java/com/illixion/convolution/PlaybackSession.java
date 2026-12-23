package com.illixion.convolution;

import android.content.Context;
import android.os.*;
import android.graphics.*;
import android.text.Layout;
import android.text.StaticLayout;
import android.text.TextPaint;
import android.view.Surface;

import android.util.Log;
import androidx.media3.common.*;
import androidx.media3.exoplayer.*;
import androidx.media3.exoplayer.analytics.AnalyticsListener;
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory;
import androidx.media3.datasource.DefaultHttpDataSource;
import androidx.media3.datasource.DefaultDataSource;
import com.illixion.convolution.data.*;
import com.illixion.convolution.data.platform.AppGraph;
import org.json.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.Collections;
import java.util.EnumSet;
import java.util.concurrent.*;

/**
 * App-scoped media session. Presentations borrow surfaces and never own the clock.
 *
 * One session is one title being watched ("logicalID"). The server stream it
 * plays through can change under it (quality, audio track, burned subtitles,
 * a conversion after an error): each has its own play session id and transcode,
 * and position, pause intent and chosen tracks carry over.
 */
public final class PlaybackSession {
    public interface Host {
        void picture(float aspect, int layout, boolean ready, int width, int height);
        /** Playback stopped and {@link #error()} says why; the player stays open. */
        void failed();
    }
    private static PlaybackSession current;
    public static PlaybackSession current() { return current; }
    public static PlaybackSession open(Context context, JSONObject plan) {
        if (current != null && current.logicalID.equals(logicalID(plan))) return current;
        if (current != null) current.close();
        current = new PlaybackSession(context.getApplicationContext(), plan);
        // A conversion the planner chose is said, not slipped in.
        if ("Transcode".equals(plan.optString("playMethod"))) current.announce(R.string.player_playing_converted);
        return current;
    }
    private static String logicalID(JSONObject plan) {
        return plan.optString("logicalID", plan.optString("playSessionID"));
    }
    private static final String TAG = "ConvolutionMedia";
    /** What a new server stream replaces in the plan. */
    private static final String[] STREAM_KEYS = {"url", "playSessionID", "sourceID", "quality", "playMethod",
        "transcoding", "streaming", "levels", "audioIndex", "audioOrdinal", "width", "height", "codec", "bitrate",
        "videoBitrate", "audioFormats", "audioFormat", "stereo", "spatialVideo"};
    private static final String[] FORCE_FLAGS = {"forceRemux", "forceAudioConversion", "forceVideoConversion"};
    /** Ends server transcodes; outlives the session that started them. */
    private static final ExecutorService cleanup = Executors.newSingleThreadExecutor();
    private final Context context;
    private final String logicalID;
    private boolean changingStream = false;
    private PlaybackError error;
    private final EnumSet<Recovery> recoveries = EnumSet.noneOf(Recovery.class);
    private final ArrayList<QualityEvent> events = new ArrayList<>();
    private QualityEvent proposal;
    private final ArrayList<String> retired = new ArrayList<>();
    private int captionsIndex = -1;
    private double autoSkipped = -1;
    private long lastPublish = 0;
    private Host host;
    /** SDK reference-space poses: position xyz, quaternion xyzw; no UI coordinates. */
    public interface SpatialPoseSink { void update(long timestampNanos, float[] listener, float[] screen); }
    private volatile SpatialPoseSink spatialPoseSink;
    public void setSpatialPoseSink(SpatialPoseSink sink) { spatialPoseSink = sink; }
    public void spatialPose(long timestamp, float[] listener, float[] screen) {
        SpatialPoseSink sink = spatialPoseSink; if (sink != null) sink.update(timestamp,listener,screen);
    }
    private float aspect = 16f/9f;

    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private JSONObject plan;
    private ExoPlayer player;
    private Surface subtitles, videoSurface;
    private JSONArray cues = new JSONArray();
    private String captionText = "";
    private String topCaptionText = "";
    private boolean active = false, intendedPlay = true, stopped = false, firstFrame = false;
    /** The player has been ready to play this stream; until then it is starting, not stalling. */
    private boolean started = false;
    /** The link's measured throughput, bits a second; 0 until enough has been loaded to judge it. */
    private long linkBitrate = 0, linkBytes = 0;
    private static final long LINK_SAMPLE_BYTES = 1_000_000;
    private int layout;
    private long lastReport = 0, lastStallCheck = 0;
    /** Playback speed; kept by the session so a rebuilt decoder plays at it too. */
    private float speed = 1f;
    private volatile JSONObject skipSuggestion;
    private volatile boolean skipCheckPending = false;
    private long lastSkipCheck = 0;
    /** Smooth Motion for 3D titles: an analysis coordinator's fields, drawn by a GLES renderer between the decoder and the presentation's surface. */
    private AnalysisTrackStream analysis;
    /** AI HDR for a 2D title: the coordinator's gain grids (ai-hdr), shown only on a PQ-capable surface. */
    private AnalysisTrackStream gainGrids;
    private SmoothMotionRenderer smooth;
    private Surface smoothOutput;
    private boolean analysisRequested = false, smoothFailed = false;
    private PlaybackSession(Context context, JSONObject plan) {
        this.context = context; this.plan = plan;
        logicalID = logicalID(plan);
        layout = layoutOf(plan.optString("stereo"));
    }
    private static int layoutOf(String format) {
        return format.equals("HalfSideBySide") ? 1 : format.equals("FullSideBySide") ? 2
            : format.equals("HalfTopAndBottom") ? 3 : format.equals("FullTopAndBottom") ? 4 : 0;
    }
    public void attach(Host owner, Surface video, Surface captions) {
        onMainSync(() -> {
            if (host != null && host != owner) suspendVideo();
            host = owner; videoSurface = video; subtitles = captions;
            if (player != null) { applyVideoSurface(); updatePicture(player.getVideoSize()); }
        });
    }
    public void detach(Host owner) {
        onMainSync(() -> {
            if (host != owner) return;
            suspendVideo(); host = null; videoSurface = null; subtitles = null;
        });
    }
    public String title() { return plan.optString("name","Convolution"); }
    public int packing() { return layout; }
    public double position() { return player == null ? plan.optDouble("position") : player.getCurrentPosition()/1000.0; }
    public double duration() { return player == null || player.getDuration() == C.TIME_UNSET ? 0 : player.getDuration()/1000.0; }
    public boolean paused() { return !intendedPlay; }
    public String bottomCaption() { return captionText; }
    public String topCaption() { return topCaptionText; }
    public float aspect() { return aspect; }
    public int audioSessionID() { return player == null ? C.AUDIO_SESSION_ID_UNSET : player.getAudioSessionId(); }
    public int videoWidth() { return plan.optInt("width",1920); }
    public int videoHeight() { return plan.optInt("height",1080); }
    private void createDecoder() {
            if (player != null || videoSurface == null || stopped) return;
            drawCaptions("", "");
            started = false;
            DefaultHttpDataSource.Factory http = new DefaultHttpDataSource.Factory()
                .setDefaultRequestProperties(Collections.singletonMap("Authorization",plan.optString("authorization")))
                .setConnectTimeoutMs(20000).setReadTimeoutMs(20000);
            player = new ExoPlayer.Builder(context, new ConvolutionRenderersFactory(context)).setMediaSourceFactory(
                new DefaultMediaSourceFactory(new DefaultDataSource.Factory(context,http))).build();
            applyVideoSurface();
            player.setAudioAttributes(new AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build(),true);
            // Media3 keeps the pitch at any speed.
            player.setPlaybackSpeed(speed);
            // Captions are fetched/parsed by the Swift core and placed on their own XR layer.
            player.setTrackSelectionParameters(player.getTrackSelectionParameters().buildUpon().setTrackTypeDisabled(C.TRACK_TYPE_TEXT,true).build());
            player.addListener(new Player.Listener() {
                @Override public void onRenderedFirstFrame() {
                    firstFrame = true;
                    updatePicture(player.getVideoSize());
                    Log.i("ConvolutionMedia","first_frame mediaCodec_surface=true");
                }
                @Override public void onVideoSizeChanged(VideoSize size) { updatePicture(size); }
                @Override public void onPlayerError(PlaybackException failure) {
                    Log.e(TAG,"playback_error code=" + failure.errorCode);
                    boolean audio = false;
                    if (failure instanceof ExoPlaybackException) {
                        Format format = ((ExoPlaybackException) failure).rendererFormat;
                        audio = format != null && MimeTypes.isAudio(format.sampleMimeType);
                    }
                    recoverOrFail(PlaybackKt.playbackErrorKind(failure.errorCode, audio), failure.errorCode);
                }
                @Override public void onTracksChanged(Tracks tracks) { checkTracks(tracks); }
                @Override public void onPlaybackStateChanged(int state) {
                    Log.i(TAG,"playback_state=" + state);
                    if (state == Player.STATE_READY) started = true;
                    if (state == Player.STATE_ENDED) { intendedPlay = false; report("stopped"); }
                    publish();
                }
            });
            player.addAnalyticsListener(new AnalyticsListener() {
                // Only transfers that ended count, so the first guess Media3 makes is never used.
                @Override public void onBandwidthEstimate(EventTime time, int millis, long bytes, long estimate) {
                    linkBytes += bytes;
                    if (linkBytes >= LINK_SAMPLE_BYTES) linkBitrate = estimate;
                }
                @Override public void onVideoDecoderInitialized(EventTime time, String name, long timestamp, long duration) {
                    // Codec name is a system-defined capability; never log a URL/title/token.
                    Log.i("ConvolutionMedia","decoder=" + name + " init_ms=" + duration);
                }
                @Override public void onDroppedVideoFrames(EventTime time, int frames, long elapsed) {
                    Log.i("ConvolutionMedia","dropped_frames=" + frames + " interval_ms=" + elapsed);
                }
            });
            player.setMediaItem(MediaItem.fromUri(plan.optString("url")));
            player.seekTo((long)(plan.optDouble("position",0)*1000));
            player.prepare(); player.setPlayWhenReady(active && intendedPlay);
            report("started");
            loadSubtitles(); requestAnalysis(); main.post(tick);
    }
    private void updatePicture(VideoSize size) {
        // Half packing already declares the squeeze. Some encoders also mark
        // that squeeze as SAR (the fixture is 2:1); applying both doubles it.
        float pixelRatio = (layout == 1 || layout == 3) ? 1 : size.pixelWidthHeightRatio;
        aspect = size.height > 0 ? size.width * pixelRatio / size.height : (float)videoWidth()/videoHeight();
        notePictureSize(size.width, size.height);
        if (layout == 2) aspect /= 2; if (layout == 4) aspect *= 2;
        Log.i("ConvolutionMedia","picture_aspect="+aspect+" packing="+layout+" pixel_ratio="+size.pixelWidthHeightRatio);
        if (host != null) host.picture(aspect,layout,firstFrame,size.width,size.height);
    }
    /**
     * Puts the size that really arrived where the plan predicted it: a server
     * shrinks a picture it encodes below a bitrate of its own choosing.
     */
    private void notePictureSize(int width, int height) {
        JSONObject streaming = plan.optJSONObject("streaming");
        JSONObject video = streaming == null ? null : streaming.optJSONObject("video");
        if (video == null || !video.optBoolean("converted") || plan.optBoolean("spatialVideo") || width <= 0 || height <= 0) return;
        try {
            video.put("targetWidth", width).put("targetHeight", height);
            video.remove("fallbackWidth"); video.remove("fallbackHeight");
            JSONArray notes = streaming.optJSONArray("notes"), kept = new JSONArray();
            for (int i = 0; notes != null && i < notes.length(); i++) {
                String note = notes.getString(i);
                if (!note.equals("video_downscaled") && !note.equals("video_may_downscale")) kept.put(note);
            }
            // Both sides smaller by more than rounding: a scaled picture, not a cropped one.
            if (width < video.optInt("width") * 0.98 && height < video.optInt("height") * 0.98) kept.put("video_downscaled");
            streaming.put("notes", kept);
        } catch (JSONException ignored) { }
    }
    private JSONObject track(String list, int index) {
        JSONArray tracks = plan.optJSONArray(list);
        if (tracks != null) for (int i = 0; i < tracks.length(); i++) {
            JSONObject track = tracks.optJSONObject(i);
            if (track != null && track.optInt("index", -1) == index) return track;
        }
        return null;
    }
    /** The track to show when none was chosen: the preferred language, else a forced one. */
    private int preferredSubtitle() {
        JSONArray tracks = plan.optJSONArray("subtitles");
        if (tracks == null) return -1;
        String language = plan.optString("subtitleLanguage");
        for (int i = 0; i < tracks.length(); i++) {
            JSONObject track = tracks.optJSONObject(i);
            if (track == null || !track.optBoolean("playable")) continue;
            if (language.isEmpty() ? track.optBoolean("forced") : com.illixion.convolution.data.LanguagesKt.languageKey(track.optString("language"))
                    .equals(com.illixion.convolution.data.LanguagesKt.languageKey(language)))
                return track.optInt("index", -1);
        }
        return -1;
    }
    private void loadSubtitles() {
        if (plan.optBoolean("subtitlesOff") || plan.optInt("burnSubtitleIndex", -1) >= 0) return;
        int index = plan.optInt("subtitleIndex", -1);
        if (index < 0) index = preferredSubtitle();
        if (index < 0) return;
        final int chosen = captionsIndex = index;
        final JSONObject request;
        try {
            if (isOffline()) {
                JSONObject track = track("subtitles", chosen);
                String path = track == null ? "" : track.optString("filePath");
                if (path.isEmpty()) return;
                request = new JSONObject().put("operation", "parseSubtitles").put("path", path);
            } else request = command("subtitles").put("trackIndex", chosen);
        } catch (JSONException e) { return; }
        worker.execute(() -> {
            try {
                if (request.has("path")) {
                    request.put("text", new String(Files.readAllBytes(Paths.get(request.getString("path"))), StandardCharsets.UTF_8));
                    request.remove("path");
                }
                JSONArray loaded = CoreBridge.call(request).getJSONArray("cues");
                main.post(() -> {
                    if (captionsIndex != chosen) return;
                    cues = loaded; Log.i(TAG,"subtitle_cues="+loaded.length()); publish();
                });
            } catch (Exception e) { main.post(() -> announce(R.string.player_subtitles_unavailable)); }
        });
    }
    private JSONObject command(String operation) throws JSONException {
        return new JSONObject().put("operation",operation).put("server",plan.getString("server"))
            .put("authorization",plan.getString("authorization")).put("userID",plan.getString("userID"))
            .put("itemID",plan.getString("itemID")).put("sourceID",plan.getString("sourceID"))
            .put("playSessionID",plan.getString("playSessionID"))
            .put("sessionKey",logicalID).put("playMethod",plan.optString("playMethod","DirectPlay"));
    }
    private final Runnable tick = new Runnable() {
        @Override public void run() {
            if (player == null || stopped) return;
            double time = player.getCurrentPosition()/1000.0 - plan.optDouble("subtitleDelay",0);
            StringBuilder text = new StringBuilder();
            StringBuilder top = new StringBuilder();
            for (int i=0;i<cues.length();i++) {
                JSONObject cue = cues.optJSONObject(i);
                if (cue.optDouble("start") <= time && cue.optDouble("end") > time) {
                    StringBuilder group = cue.optBoolean("top") ? top : text;
                    if (group.length()>0) group.append('\n'); group.append(cue.optString("text"));
                }
            }
            if (!captionText.equals(text.toString()) || !topCaptionText.equals(top.toString())) {
                captionText = text.toString(); topCaptionText = top.toString(); if (active) drawCaptions(captionText,topCaptionText);
            }
            long now = SystemClock.elapsedRealtime();
            if (plan.optBoolean("autoQuality") && now-lastStallCheck > 1000 && !changingStream && error == null) {
                checkStall(); lastStallCheck = now;
            }
            if (now-lastReport>10000) {
                report("progress"); lastReport = now;
                Log.i(TAG,"position_ms="+player.getCurrentPosition()+" buffered_ms="+player.getTotalBufferedDuration()+" playing="+player.isPlaying());
            }
            if (now-lastPublish>500) { lastPublish = now; publish(); }
            autoSkip();
            if (now-lastSkipCheck>500 && !skipCheckPending && plan.optJSONArray("segments")!=null) {
                lastSkipCheck=now; skipCheckPending=true;
                try {
                    JSONObject request=command("skip").put("segments",plan.getJSONArray("segments"))
                        .put("currentTime",player.getCurrentPosition()/1000.0).put("duration",duration())
                        .put("controlsVisible",true);
                    worker.execute(() -> {
                        try { JSONObject result=CoreBridge.call(request).optJSONObject("segment"); skipSuggestion=result; }
                        catch(Exception ignored) { skipSuggestion=null; }
                        finally { skipCheckPending=false; }
                    });
                } catch(JSONException ignored) { skipCheckPending=false; }
            }
            main.postDelayed(this,50);
        }
    };
    private void autoSkip() {
        JSONObject suggestion = skipSuggestion;
        if (suggestion == null || AppGraph.settings(context).getCurrent().getSkipSegments() != SegmentSkipping.Automatic) return;
        double target = suggestion.optDouble("target", -1);
        if (target < 0 || target == autoSkipped) return;
        autoSkipped = target;
        skipSegment();
    }
    private void checkStall() {
        if (player == null || !active || !intendedPlay || isOffline() || plan.optBoolean("spatialVideo")) return;
        final StallPolicy policy = AppGraph.settings(context).getCurrent().getStallPolicy();
        if (policy == StallPolicy.Never) return;
        try {
            JSONObject streaming = plan.optJSONObject("streaming");
            JSONObject sound = streaming == null ? null : streaming.optJSONObject("audio");
            // A level is a video bitrate, so it falls from the video's; the link has to carry the sound too.
            JSONObject request = command("stall").put("waiting",player.getPlaybackState()==Player.STATE_BUFFERING)
                .put("hasFrame",firstFrame).put("started",started).put("paused",!intendedPlay)
                .put("quality",plan.optString("quality","auto"))
                .put("sourceBitrate",plan.optInt("videoBitrate",plan.optInt("bitrate"))).put("transcoding",plan.optBoolean("transcoding"));
            if (sound != null && sound.has("bitrate")) request.put("audioBitrate",sound.optInt("bitrate"));
            if (linkBitrate > 0) request.put("linkBitrate",(int)Math.min(linkBitrate,Integer.MAX_VALUE));
            worker.execute(() -> {
                try {
                    String next = CoreBridge.call(request).optString("next");
                    if (!next.isEmpty()) main.post(() -> stepDown(next, policy));
                } catch (Exception ignored) { }
            });
        } catch (JSONException ignored) { }
    }
    private void stepDown(String next, StallPolicy policy) {
        if (stopped || changingStream) return;
        QualityEvent event = event(next, QualityReason.Stalled, policy != StallPolicy.Ask);
        if (policy == StallPolicy.Ask) { proposal = event; publish(); return; }
        applyQuality(event);
    }
    private QualityEvent event(String next, QualityReason reason, boolean applied) {
        return new QualityEvent(StreamQuality.Companion.of(plan.optString("quality")), StreamQuality.Companion.of(next),
            reason, applied, SystemClock.elapsedRealtime(), PlaybackKt.predictedStream(plan.toString(), next));
    }
    private void applyQuality(QualityEvent event) {
        try {
            changeStream(new JSONObject().put("quality", event.getTo().getWire()), () -> {
                // With what the server gave, which may not be what was predicted.
                events.add(new QualityEvent(event.getFrom(), event.getTo(), event.getReason(), event.getApplied(),
                    event.getAtMillis(), PlaybackKt.currentStream(plan.toString())));
                proposal = null;
                Log.i(TAG,"quality_step="+event.getTo().getWire());
            });
        } catch (JSONException ignored) { }
    }
    /** The person's choice of quality; it is remembered. */
    public void selectQuality(String quality) { main.post(() -> {
        if (stopped || isOffline()) return;
        proposal = null;
        try { plan.put("autoQuality", "auto".equals(quality)); } catch (JSONException ignored) { }
        AppGraph.rememberQuality(context, quality);
        applyQuality(event(quality, QualityReason.Chosen, true));
    }); }
    /** Lowers the quality as proposed (StallPolicy.Ask). */
    public void acceptProposal() { main.post(() -> {
        QualityEvent waiting = proposal;
        if (waiting == null) return;
        proposal = null;
        applyQuality(event(waiting.getTo().getWire(), waiting.getReason(), true));
    }); }
    public void dismissProposal() { main.post(() -> { proposal = null; publish(); }); }

    /** The person's choice of sound format (AudioFormat.wire); it is remembered. */
    public void selectAudioFormat(String format) { main.post(() -> {
        if (stopped) return;
        AppGraph.rememberAudioFormat(context, format);
        if (isOffline()) { announce(R.string.player_stream_change_failed); return; }
        try { changeStream(new JSONObject().put("audioFormat", format), null); } catch (JSONException ignored) { }
    }); }

    /**
     * Asks the server for another stream of this title and moves the player onto
     * it at the position it has then reached. Pause intent and the chosen tracks
     * stay; the replaced transcode is ended.
     */
    private void changeStream(JSONObject changes, Runnable applied) {
        if (stopped || isOffline()) return;
        if (changingStream) { announce(R.string.player_stream_change_failed); return; }
        final JSONObject request;
        try {
            request = command("playback").put("position", position())
                .put("quality", changes.optString("quality", plan.optString("quality","auto")))
                .put("audioLanguage", plan.optString("audioLanguage"))
                .put("audioPreference", changes.optString("audioFormat", plan.optString("audioFormat", "automatic")))
                .put("capabilities", new JSONObject(AppGraph.capabilitiesJson(context)));
            // Where the link has been measured, the planner fits the sound to it.
            if (linkBitrate > 0) request.put("linkBitrate", (int) Math.min(linkBitrate, Integer.MAX_VALUE));
            // A picked track is kept. A preselected one is left to the planner, which
            // prefers an object-audio track over converting it lossy at a lower quality.
            int audio = changes.has("audioIndex") ? changes.optInt("audioIndex", -1)
                : plan.optBoolean("audioChosen") ? plan.optInt("audioIndex", -1) : -1;
            if (audio >= 0) request.put("audioIndex", audio);
            int burn = changes.optInt("burnSubtitleIndex", plan.optInt("burnSubtitleIndex", -1));
            if (burn >= 0) request.put("subtitleIndex", burn);
            for (String flag : FORCE_FLAGS) if (changes.optBoolean(flag) || plan.optBoolean(flag)) request.put(flag, true);
        } catch (JSONException e) { return; }
        changingStream = true;
        worker.execute(() -> {
            try {
                JSONObject next = CoreBridge.call(request);
                main.post(() -> applyStream(next, changes, applied));
            } catch (Exception e) {
                main.post(() -> {
                    changingStream = false;
                    if (stopped) return;
                    // A player that had already stopped has nothing left to play.
                    if (player != null && player.getPlaybackState() == Player.STATE_IDLE) fail(PlaybackErrorKind.Network, 0);
                    else announce(R.string.player_stream_change_failed);
                });
            }
        });
    }
    private void applyStream(JSONObject next, JSONObject changes, Runnable applied) {
        changingStream = false;
        if (stopped) { stopEncoding(next.optString("playSessionID")); return; }
        String previous = plan.optString("playSessionID");
        boolean transcoded = plan.optBoolean("transcoding");
        try {
            for (String key : STREAM_KEYS) {
                if (next.has(key)) plan.put(key, next.get(key)); else plan.remove(key);
            }
            for (String flag : FORCE_FLAGS) if (changes.optBoolean(flag)) plan.put(flag, true);
            if (changes.has("audioIndex")) plan.put("audioChosen", true);
            if (changes.has("burnSubtitleIndex")) {
                if (changes.getInt("burnSubtitleIndex") < 0) plan.remove("burnSubtitleIndex");
                else plan.put("burnSubtitleIndex", changes.getInt("burnSubtitleIndex"));
            }
            layout = layoutOf(plan.optString("stereo"));
            if (player != null) {
                long at = player.getCurrentPosition();
                plan.put("position", at/1000.0);
                firstFrame = false; started = false;
                player.setTrackSelectionParameters(player.getTrackSelectionParameters().buildUpon()
                    .clearOverridesOfType(C.TRACK_TYPE_AUDIO).build());
                player.setMediaItem(MediaItem.fromUri(plan.getString("url")), at);
                // A transcode's timestamps aren't the file's: Smooth Motion stops for it.
                applyVideoSurface();
                player.prepare(); player.setPlayWhenReady(active && intendedPlay);
                report("seekGrace"); report("progress");
            }
        } catch (JSONException e) { Log.e(TAG,"stream_change_failed"); return; }
        if (transcoded && !previous.equals(plan.optString("playSessionID"))) {
            // Once the player has let go of the old stream.
            retired.add(previous);
            main.postDelayed(this::endRetired, 2000);
        }
        // A text track takes over from a burned one once the new stream is here.
        if (changes.has("burnSubtitleIndex") && changes.optInt("burnSubtitleIndex") < 0) loadSubtitles();
        if (applied != null) applied.run();
        publish();
    }
    private void endRetired() {
        for (String session : retired) stopEncoding(session);
        retired.clear();
    }
    private void stopEncoding(String session) {
        if (session.isEmpty() || isOffline()) return;
        try {
            JSONObject request = command("stopEncoding").put("playSessionID", session);
            cleanup.execute(() -> {
                try { CoreBridge.call(request); } catch (Exception e) { Log.w(TAG,"stop_encoding_failed"); }
            });
        } catch (JSONException ignored) { }
    }

    /** Media3 skips a track it can't decode without saying so: catch a silent or black title. */
    private void checkTracks(Tracks tracks) {
        if (tracks.getGroups().isEmpty()) return;
        if (tracks.containsType(C.TRACK_TYPE_VIDEO) && !tracks.isTypeSelected(C.TRACK_TYPE_VIDEO))
            recoverOrFail(PlaybackErrorKind.VideoDecoder, PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED);
        else if (tracks.containsType(C.TRACK_TYPE_AUDIO) && !tracks.isTypeSelected(C.TRACK_TYPE_AUDIO))
            recoverOrFail(PlaybackErrorKind.AudioDecoder, PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED);
        else applyAudioOrdinal();
    }
    /** Selects the planned track in a file that has several. */
    private void applyAudioOrdinal() {
        int ordinal = plan.optInt("audioOrdinal", -1);
        if (player == null || ordinal < 0 || !"DirectPlay".equals(plan.optString("playMethod"))) return;
        int seen = 0;
        for (Tracks.Group group : player.getCurrentTracks().getGroups()) {
            if (group.getType() != C.TRACK_TYPE_AUDIO) continue;
            if (seen++ != ordinal) continue;
            if (!group.isSelected() && group.isSupported()) player.setTrackSelectionParameters(
                player.getTrackSelectionParameters().buildUpon()
                    .setOverrideForType(new TrackSelectionOverride(group.getMediaTrackGroup(), 0)).build());
            return;
        }
    }
    public void selectAudio(int index) { main.post(() -> {
        JSONObject track = track("audioTracks", index);
        if (stopped || track == null) return;
        try {
            // A chosen sound format may want this track converted, which only a new plan can say.
            if ("DirectPlay".equals(plan.optString("playMethod")) && "automatic".equals(plan.optString("audioFormat", "automatic"))
                    && track.optBoolean("supported", true) && track.has("ordinal")) {
                plan.put("audioIndex", index); plan.put("audioOrdinal", track.getInt("ordinal"));
                plan.put("audioChosen", true);
                applyAudioOrdinal(); report("progress"); publish();
            } else if (isOffline()) announce(R.string.player_stream_change_failed);
            else changeStream(new JSONObject().put("audioIndex", index), null);
        } catch (JSONException ignored) { }
    }); }
    /** The subtitle track on screen, or -1. */
    public int subtitleIndex() {
        int burned = plan.optInt("burnSubtitleIndex", -1);
        return burned >= 0 ? burned : plan.optBoolean("subtitlesOff") ? -1 : captionsIndex;
    }
    /** A text track is drawn here; a picture track is burned in by the server. -1 turns them off. */
    public void selectSubtitle(int index) { main.post(() -> {
        if (stopped) return;
        JSONObject track = track("subtitles", index);
        boolean burned = plan.optInt("burnSubtitleIndex", -1) >= 0;
        String language = index < 0 ? "off" : track == null ? "" : track.optString("language");
        if (!language.isEmpty()) AppGraph.rememberSubtitle(context, language);
        try {
            captionsIndex = -1; cues = new JSONArray();
            captionText = ""; topCaptionText = ""; drawCaptions("", "");
            plan.put("subtitlesOff", index < 0);
            if (track != null && track.optBoolean("burnIn")) {
                if (!isOffline()) changeStream(new JSONObject().put("burnSubtitleIndex", index), null);
            } else {
                plan.put("subtitleIndex", index);
                if (burned) changeStream(new JSONObject().put("burnSubtitleIndex", -1), null);
                else loadSubtitles();
            }
        } catch (JSONException ignored) { }
        publish();
    }); }

    /** Why playback stopped, or null. */
    public PlaybackError error() { return error; }
    private void recoverOrFail(PlaybackErrorKind kind, int code) {
        if (stopped || error != null || changingStream) return;
        Recovery recovery = PlaybackKt.automaticRecovery(kind, recoveries, isOffline() || plan.optBoolean("spatialVideo"));
        if (recovery == Recovery.None) { fail(kind, code); return; }
        // Repackaging loses nothing, and converting sound that can't be decoded is better than silence; both are said.
        recoveries.add(recovery);
        try {
            changeStream(new JSONObject().put(recovery == Recovery.Remux ? "forceRemux" : "forceAudioConversion", true),
                () -> announce(R.string.player_playing_converted));
        } catch (JSONException ignored) { fail(kind, code); }
    }
    private void fail(PlaybackErrorKind kind, int code) {
        error = new PlaybackError(kind, code,
            !isOffline() && !plan.optBoolean("spatialVideo") && !plan.optBoolean("forceVideoConversion"));
        if (player != null) player.stop();
        publish();
        if (host != null) host.failed();
    }
    public void retry() { main.post(() -> {
        if (error == null || player == null) return;
        error = null; recoveries.clear();
        started = false;
        player.prepare(); player.setPlayWhenReady(active && intendedPlay);
        report("seekGrace");
        publish();
    }); }
    /** Has the server convert picture and sound. Only ever on request. */
    public void convertOnServer() { main.post(() -> {
        if (error == null || !error.getCanConvert()) return;
        error = null;
        try {
            changeStream(new JSONObject().put("forceVideoConversion", true).put("forceAudioConversion", true),
                () -> announce(R.string.player_playing_converted));
        } catch (JSONException ignored) { }
        publish();
    }); }
    /** Shown as a banner in the player (never a Toast, see PlayerMessages). */
    private void announce(int message) {
        if (!stopped) PlayerMessages.post(message);
    }
    private void publish() {
        if (stopped || current != this) return;
        JSONObject suggestion = skipSuggestion;
        NowPlaying.publish(plan.toString(), position(), duration(), !intendedPlay || !active,
            player != null && player.getPlaybackState() == Player.STATE_BUFFERING, speed, subtitleIndex(),
            suggestion == null ? null : suggestion.optString("title"), events, proposal, error);
    }
    private void drawCaptions(String bottom, String top) {
        if (subtitles == null || !subtitles.isValid()) return;
        Canvas canvas = null;
        try {
            canvas = subtitles.lockCanvas(null); canvas.drawColor(Color.TRANSPARENT,PorterDuff.Mode.CLEAR);
            SubtitleSize size = AppGraph.settings(context).getCurrent().getSubtitleSize();
            TextPaint paint = new TextPaint(Paint.ANTI_ALIAS_FLAG); paint.setColor(Color.WHITE);
            paint.setTextSize(size == SubtitleSize.Small ? 26 : size == SubtitleSize.Large ? 42 : 32);
            paint.setTypeface(Typeface.create(Typeface.SANS_SERIF,Typeface.BOLD)); paint.setShadowLayer(4,0,2,Color.BLACK);
            drawTextGroup(canvas,paint,bottom,false);
            drawTextGroup(canvas,paint,top,true);
        } catch (RuntimeException e) { Log.e("ConvolutionMedia","subtitle_surface_failed"); }
        finally { if (canvas != null) subtitles.unlockCanvasAndPost(canvas); }
    }
    private void drawTextGroup(Canvas canvas, TextPaint paint, String text, boolean top) {
        if (text.isEmpty()) return;
        StaticLayout lines = StaticLayout.Builder.obtain(text,0,text.length(),paint,1152)
            .setAlignment(Layout.Alignment.ALIGN_CENTER).setIncludePad(false).build();
        canvas.save(); canvas.translate(64,top ? 40 : Math.max(40,680-lines.getHeight()));
        lines.draw(canvas); canvas.restore();
    }
    public boolean isOffline() { return plan.optBoolean("offline"); }
    private void report(String operation) { report(operation, "stopped".equals(operation)); }
    /** The server's watch state, or the download's. [leaving] has the library re-read the title. */
    private void report(String operation, boolean leaving) {
        if (player == null) return;
        double at = player.getCurrentPosition()/1000.0;
        if (isOffline()) {
            if ("started".equals(operation) || "seekGrace".equals(operation)) return;
            String scope = plan.optString("offlineScope");
            if (!scope.isEmpty()) AppGraph.library(context).offlineProgress(scope, plan.optString("itemID"), at,
                duration() > 0 ? duration() : plan.optDouble("runtimeSeconds", 0),
                player.getPlaybackState() == Player.STATE_ENDED);
            return;
        }
        try {
            JSONObject request = command(operation).put("position",at).put("paused",!player.isPlaying());
            final String item = plan.optString("itemID"), user = plan.optString("userID");
            worker.execute(() -> {
                try { CoreBridge.call(request); } catch (Exception e) { Log.w(TAG,"watch_report_failed"); }
                if (leaving) main.post(() -> AppGraph.library(context).stopped(item, user));
            });
        } catch (JSONException ignored) { }
    }
    public void setPlaying(boolean playing) { main.post(() -> {
        if (player != null && playing == !intendedPlay) toggleNow();
    }); }
    public void toggleVideo() { main.post(() -> { if (player != null) toggleNow(); }); }
    private void toggleNow() {
        if (player.getPlaybackState()==Player.STATE_ENDED) { player.seekTo(0); intendedPlay = true; }
        else intendedPlay = !intendedPlay;
        player.setPlayWhenReady(active && intendedPlay);
        report("seekGrace"); report("progress"); publish();
    }
    // Published at once: a detached session has no ticking clock to show the new position.
    public void seekVideo(int seconds) { main.post(() -> { if (player != null) { player.seekTo(Math.max(0,player.getCurrentPosition()+seconds*1000L)); report("seekGrace"); report("progress"); publish(); } }); }
    public void seekTo(double seconds) { main.post(() -> { if (player != null) { player.seekTo(Math.max(0,(long)(seconds*1000))); report("seekGrace"); report("progress"); publish(); } }); }
    public float speed() { return speed; }
    public void setSpeed(float value) { main.post(() -> {
        speed = value;
        if (player != null) { player.setPlaybackSpeed(value); report("seekGrace"); }
    }); }
    public JSONObject skipSuggestion() { return skipSuggestion; }
    public void skipSegment() {
        JSONObject suggestion=skipSuggestion;
        if(suggestion==null) return;
        seekTo(suggestion.optDouble("target",position()));
        skipSuggestion=null;
    }
    public void suspendVideo() { onMainSync(() -> {
        active = false;
        main.removeCallbacks(tick);
        if (player != null) { player.pause(); releaseSmooth(); player.clearVideoSurface(); report("progress", true); }
        publish();
    }); }
    public void resumeVideo() { main.post(() -> {
        active = true;
        boolean returning = player != null;
        createDecoder();
        if (player != null) { applyVideoSurface(); player.setPlayWhenReady(intendedPlay); drawCaptions(captionText,topCaptionText); }
        // The time away is neither a stall nor a slow start.
        if (returning) report("seekGrace");
        main.removeCallbacks(tick); main.post(tick);
    }); }
    public void close() {
        onMainSync(this::releaseVideo); worker.shutdown();
        if (current == this) { current = null; NowPlaying.clear(); PlayerMessages.clear(); }
    }
    private void onMainSync(Runnable action) {
        if (Looper.myLooper() == Looper.getMainLooper()) { action.run(); return; }
        CountDownLatch done = new CountDownLatch(1);
        main.post(() -> { try { action.run(); } finally { done.countDown(); } });
        try { done.await(3,TimeUnit.SECONDS); } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
    }
    /**
     * Asks the analysis coordinator, once per session, for what this title can
     * use, as the Vision Pro does: Smooth Motion fields for a packed 3D title
     * (smooth-motion-3d) or a 2D one (smooth-motion-2d), and AI HDR gain grids
     * (ai-hdr) for a 2D title when the display is HDR. Not for a spatial video
     * the plugin converts as it plays. There is no AI 3D presentation on Quest
     * yet, so ai-3d-depth isn't asked for.
     */
    /**
     * The file's description for a coordinator that holds no media key
     * (`MediaInfo` in vergence's coordinator): from the playback plan's
     * "runtimeSeconds", "frameRate" and "etag", which the plan's source (the
     * Jellyfin library core) has to supply; null while it doesn't, and then
     * only a coordinator with its own key can take the title.
     */
    private JSONObject analysisMedia() {
        double runtime = plan.optDouble("runtimeSeconds", 0), rate = plan.optDouble("frameRate", 0);
        String etag = plan.optString("etag", "");
        if (runtime <= 0 || rate <= 0 || etag.isEmpty()) return null;
        String[] names = {"mono", "halfSideBySide", "fullSideBySide", "halfTopAndBottom", "fullTopAndBottom"};
        int num = (int) Math.round(rate * 1000), den = 1000;
        for (int[] known : new int[][]{{24000, 1001}, {30000, 1001}, {60000, 1001}, {48000, 1001}, {120000, 1001}})
            if (Math.abs(rate - (double) known[0] / known[1]) < 0.005) { num = known[0]; den = known[1]; }
        try {
            return new JSONObject().put("durationSeconds", runtime)
                .put("frameRate", new JSONObject().put("num", num).put("den", den))
                .put("stereo", names[layout]).put("identity", etag)
                .put("width", videoWidth()).put("height", videoHeight()).put("mediaSourceId", plan.optString("sourceID"));
        } catch (JSONException e) { return null; }
    }

    /**
     * This Quest's Jellyfin sign-in for the coordinator, handed over as a stream starts (sent
     * only over the paired channel, see CoordinatorClient.playing): the plan's server and the
     * token in its MediaBrowser authorization. Null when the plan has neither.
     */
    private JSONObject analysisCredentials() {
        String server = plan.optString("server", ""), authorization = plan.optString("authorization", "");
        java.util.regex.Matcher token = java.util.regex.Pattern.compile("Token=\"([^\"]+)\"").matcher(authorization);
        if (server.isEmpty() || !token.find()) return null;
        try {
            return new JSONObject().put("jellyfin", new JSONObject().put("url", server).put("key", token.group(1)));
        } catch (JSONException e) { return null; }
    }

    private void requestAnalysis() {
        if (analysisRequested || plan.optBoolean("spatialVideo")) return;
        analysisRequested = true;
        final String item = plan.optString("itemID");
        final double start = plan.optDouble("position", 0);
        final boolean fields = AnalysisSettings.INSTANCE.smoothMotion(context);
        final boolean hdr = layout == 0 && AnalysisSettings.INSTANCE.aiHdr(context) && AnalysisSettings.INSTANCE.displayIsHdr(context);
        if (item.isEmpty() || (!fields && !hdr)) return;
        final String workload = layout != 0 ? CoordinatorClient.SMOOTH_MOTION_3D : CoordinatorClient.SMOOTH_MOTION_2D;
        final JSONObject media = analysisMedia();
        final JSONObject credentials = analysisCredentials();
        Thread thread = new Thread(() -> {
            AnalysisTrackStream stream = fields ? AnalysisTrackStream.Companion.open(context, item, start, workload, media, credentials) : null;
            AnalysisTrackStream grids = hdr ? AnalysisTrackStream.Companion.open(context, item, start, CoordinatorClient.AI_HDR, media, credentials) : null;
            main.post(() -> {
                if (stopped) { if (stream != null) stream.close(); if (grids != null) grids.close(); return; }
                analysis = stream;
                gainGrids = grids;
                if (stream != null || grids != null) applyVideoSurface();
            });
        }, "analysis-open");
        thread.setDaemon(true);
        thread.start();
    }
    /** The coordinator's times are the file's: a direct stream or a download, never a Jellyfin transcode (HLS). */
    private boolean smoothEligible() {
        return (analysis != null || gainGrids != null) && !smoothFailed && !plan.optString("url").contains(".m3u8");
    }
    /** Gives the decoder the presentation's surface, or the renderer's input drawing into it. */
    private void applyVideoSurface() {
        if (player == null) return;
        boolean wanted = videoSurface != null && smoothEligible();
        if (smooth != null && (!wanted || smoothOutput != videoSurface)) releaseSmooth();
        if (wanted && smooth == null) {
            smooth = SmoothMotionRenderer.Companion.create(context, videoSurface, layout, gainGrids != null);
            if (smooth == null) smoothFailed = true;
            else if (analysis == null && !smooth.getHdrOutput()) {
                // Gain grids alone, and the surface can't show HDR: nothing for the renderer to do.
                releaseSmooth();
                gainGrids.close(); gainGrids = null;
            } else {
                smoothOutput = videoSurface;
                smooth.setTrack(analysis);
                smooth.setGain(smooth.getHdrOutput() ? gainGrids : null);
                player.setVideoFrameMetadataListener(smooth);
            }
        }
        player.setVideoSurface(smooth != null ? smooth.getInput() : videoSurface);
    }
    /** The renderer lets go of the presentation's surface before its owner destroys it. */
    private void releaseSmooth() {
        if (smooth == null) return;
        if (player != null) { player.clearVideoFrameMetadataListener(smooth); player.clearVideoSurface(smooth.getInput()); }
        smooth.release(); smooth = null; smoothOutput = null;
    }
    private void releaseVideo() {
        if (stopped) return;
        stopped = true; main.removeCallbacks(tick);
        if (player != null) {
            report("stopped");
            if (plan.optBoolean("transcoding")) stopEncoding(plan.optString("playSessionID"));
            releaseSmooth(); player.clearVideoSurface(); player.release(); player = null;
        }
        endRetired();
        releaseSmooth();
        if (analysis != null) { analysis.close(); analysis = null; }
        if (gainGrids != null) { gainGrids.close(); gainGrids = null; }
        subtitles = null; videoSurface = null; host = null;
    }
}
