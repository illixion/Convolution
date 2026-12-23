// The spike's audio engine: one AAudio callback mixes every element, and
// reports when each media frame is heard. JNI for spike/SpikeNative.kt.
#include "clock.h"
#include "mixer.h"

#include <aaudio/AAudio.h>
#include <android/log.h>
#include <jni.h>
#include <time.h>

#include <array>
#include <cstdio>
#include <mutex>

#define LOG(...) __android_log_print(ANDROID_LOG_INFO, "ConvolutionObjAudio", __VA_ARGS__)

using namespace objaudio;

namespace {

long long monotonicNs() {
    timespec t{};
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000000000LL + t.tv_nsec;
}

/** A value written by one thread and read whole by others. */
template <typename T> class Latest {
public:
    void write(const T &value) {
        unsigned s = sequence_.load(std::memory_order_relaxed);
        sequence_.store(s + 1, std::memory_order_relaxed);
        std::atomic_thread_fence(std::memory_order_release);
        value_ = value;
        sequence_.store(s + 2, std::memory_order_release);
    }
    T read() const {
        for (;;) {
            unsigned before = sequence_.load(std::memory_order_acquire);
            T value = value_;
            std::atomic_thread_fence(std::memory_order_acquire);
            if (!(before & 1) && before == sequence_.load(std::memory_order_relaxed)) return value;
        }
    }
private:
    std::atomic<unsigned> sequence_{0};
    T value_{};
};

struct Pose { Anchor anchor; Head head; };
// Only the latest command is seen, so a seek is counted rather than flagged.
struct Command { unsigned generation = 0; bool playing = false; unsigned seeks = 0; long long frame = 0; };
struct Span { long long streamStart = 0, mediaStart = 0, written = 0; bool playing = false; };

constexpr int kBins = 40000;  // 1 us each

struct Engine {
    std::unique_ptr<Store> store;
    std::unique_ptr<Mixer> mixer;
    AAudioStream *stream = nullptr;
    Latest<Pose> pose;
    Latest<Command> command;
    Latest<Span> span;
    Command last;  // writer side, under control
    std::mutex control;

    // Callback thread only.
    unsigned applied = 0, appliedSeeks = 0;
    bool playing = false;
    long long media = 0, streamFrame = 0;
    Span current;

    std::array<std::atomic<unsigned>, kBins> histogram{};
    std::atomic<long long> callbacks{0}, underruns{0}, clipped{0};
    std::atomic<int> maxMicros{0};
    std::atomic<float> peak{0};
    std::atomic<bool> disconnected{false};
    double lastPosition = 0;  // clock reader, under control
};

aaudio_data_callback_result_t dataCallback(AAudioStream *, void *user, void *audio, int32_t frames) {
    Engine &e = *static_cast<Engine *>(user);
    float *out = static_cast<float *>(audio);
    const long long started = monotonicNs();
    const Command command = e.command.read();
    if (command.generation != e.applied) {
        e.applied = command.generation;
        if (command.seeks != e.appliedSeeks) {
            e.appliedSeeks = command.seeks;
            e.media = command.frame;
            e.mixer->reset();
            e.current = {e.streamFrame, e.media, 0, command.playing};
        } else if (command.playing && !e.playing) {
            e.current = {e.streamFrame, e.media, 0, true};
        }
        e.playing = command.playing;
        e.current.playing = e.playing;
    }
    if (e.playing && frames == e.mixer->block()) {
        const Pose pose = e.pose.read();
        e.store->setPlayhead((e.media % e.store->info().loopFrames) - e.store->info().startFrame);
        if (!e.mixer->render(e.media, pose.anchor, pose.head, out)) e.underruns++;
        e.media += frames;
        e.current.written += frames;
        float peak = e.peak.load(std::memory_order_relaxed);
        long long clipped = 0;
        for (int i = 0; i < 2 * frames; i++) {
            const float a = std::fabs(out[i]);
            peak = std::max(peak, a);
            if (a > 1) { clipped++; out[i] = std::max(-1.0f, std::min(1.0f, out[i])); }
        }
        e.peak.store(peak, std::memory_order_relaxed);
        e.clipped += clipped;
        const int micros = int((monotonicNs() - started) / 1000);
        e.histogram[std::min(micros, kBins - 1)]++;
        e.callbacks++;
        if (micros > e.maxMicros.load()) e.maxMicros = micros;
    } else {
        std::fill(out, out + 2 * frames, 0.0f);
    }
    e.streamFrame += frames;
    e.span.write(e.current);
    return AAUDIO_CALLBACK_RESULT_CONTINUE;
}

void errorCallback(AAudioStream *, void *user, aaudio_result_t result) {
    static_cast<Engine *>(user)->disconnected = true;
    LOG("stream_error %d", result);
}

bool openStream(Engine &e, int rate, int bufferBlocks, std::string &error) {
    AAudioStreamBuilder *builder = nullptr;
    if (AAudio_createStreamBuilder(&builder) != AAUDIO_OK) { error = "no AAudio builder"; return false; }
    AAudioStreamBuilder_setSampleRate(builder, rate);
    AAudioStreamBuilder_setChannelCount(builder, 2);
    AAudioStreamBuilder_setFormat(builder, AAUDIO_FORMAT_PCM_FLOAT);
    AAudioStreamBuilder_setPerformanceMode(builder, AAUDIO_PERFORMANCE_MODE_LOW_LATENCY);
    AAudioStreamBuilder_setUsage(builder, AAUDIO_USAGE_MEDIA);
    AAudioStreamBuilder_setContentType(builder, AAUDIO_CONTENT_TYPE_MOVIE);
    // Already binaural: ask the system not to spatialise it again.
    AAudioStreamBuilder_setIsContentSpatialized(builder, true);
    AAudioStreamBuilder_setSpatializationBehavior(builder, AAUDIO_SPATIALIZATION_BEHAVIOR_NEVER);
    AAudioStreamBuilder_setFramesPerDataCallback(builder, e.mixer->block());
    AAudioStreamBuilder_setBufferCapacityInFrames(builder, e.mixer->block() * (bufferBlocks + 2));
    AAudioStreamBuilder_setDataCallback(builder, dataCallback, &e);
    AAudioStreamBuilder_setErrorCallback(builder, errorCallback, &e);
    const aaudio_result_t result = AAudioStreamBuilder_openStream(builder, &e.stream);
    AAudioStreamBuilder_delete(builder);
    if (result != AAUDIO_OK) { error = AAudio_convertResultToText(result); return false; }
    if (AAudioStream_getSampleRate(e.stream) != rate) { error = "output is not 48 kHz"; return false; }
    AAudioStream_setBufferSizeInFrames(e.stream, e.mixer->block() * bufferBlocks);
    if (AAudioStream_requestStart(e.stream) != AAUDIO_OK) { error = "stream did not start"; return false; }
    return true;
}

double positionFrames(Engine &e, long long atNs) {
    const Span span = e.span.read();
    int64_t presented = 0, presentedNs = 0;
    if (!span.playing || AAudioStream_getTimestamp(e.stream, CLOCK_MONOTONIC, &presented, &presentedNs) != AAUDIO_OK)
        return double(span.mediaStart + (span.playing ? 0 : span.written));
    return mediaFrameAt(atNs, presented, presentedNs, e.store->info().sampleRate,
                        span.streamStart, span.mediaStart, span.written);
}

void send(Engine &e, bool playing, bool seek, long long frame) {
    e.last = {e.last.generation + 1, playing, e.last.seeks + (seek ? 1u : 0u), seek ? frame : e.last.frame};
    e.command.write(e.last);
}

std::vector<uint8_t> bytes(JNIEnv *env, jbyteArray array) {
    std::vector<uint8_t> out(size_t(env->GetArrayLength(array)));
    env->GetByteArrayRegion(array, 0, jsize(out.size()), reinterpret_cast<jbyte *>(out.data()));
    return out;
}

template <typename T, typename J, typename Get> std::vector<T> values(JNIEnv *env, J array, Get get) {
    std::vector<T> out(size_t(env->GetArrayLength(array)));
    (env->*get)(array, 0, jsize(out.size()), out.data());
    return out;
}

/** The clip being assembled before the engine exists. */
struct Loading {
    SceneInfo info;
    std::vector<SegmentSource> segments;
};

}  // namespace

#define JNI(type, name) extern "C" JNIEXPORT type JNICALL Java_com_illixion_convolution_spike_SpikeNative_##name

JNI(jlong, createClip)(JNIEnv *env, jclass, jint rate, jlong segmentFrames, jlong startFrame, jlong loopFrames,
                       jintArray ids, jintArray channels, jbooleanArray beds, jobjectArray groups, jint segments) {
    auto *clip = new Loading();
    clip->info.sampleRate = rate;
    clip->info.segmentFrames = segmentFrames;
    clip->info.startFrame = startFrame;
    clip->info.loopFrames = loopFrames;
    const auto id = values<jint>(env, ids, &JNIEnv::GetIntArrayRegion);
    const auto channel = values<jint>(env, channels, &JNIEnv::GetIntArrayRegion);
    const auto bed = values<jboolean>(env, beds, &JNIEnv::GetBooleanArrayRegion);
    for (size_t i = 0; i < id.size(); i++) clip->info.elements.push_back({id[i], channel[i], bed[i] != 0});
    for (jsize g = 0; g < env->GetArrayLength(groups); g++) {
        auto group = static_cast<jintArray>(env->GetObjectArrayElement(groups, g));
        const auto list = values<jint>(env, group, &JNIEnv::GetIntArrayRegion);
        clip->info.groups.emplace_back(list.begin(), list.end());
        env->DeleteLocalRef(group);
    }
    clip->segments.resize(size_t(segments));
    for (auto &segment : clip->segments) segment.tracks.resize(id.size());
    return reinterpret_cast<jlong>(clip);
}

JNI(void, setSegmentAudio)(JNIEnv *env, jclass, jlong handle, jint index, jobjectArray flac, jbyteArray bundle) {
    auto &segment = reinterpret_cast<Loading *>(handle)->segments.at(size_t(index));
    if (bundle) segment.bundle = bytes(env, bundle);
    if (!flac) return;
    for (jsize g = 0; g < env->GetArrayLength(flac); g++) {
        auto file = static_cast<jbyteArray>(env->GetObjectArrayElement(flac, g));
        segment.groups.push_back(bytes(env, file));
        env->DeleteLocalRef(file);
    }
}

/** One element's events in one segment; a NaN x keeps the last position. */
JNI(void, setSegmentTrack)(JNIEnv *env, jclass, jlong handle, jint index, jint element,
                           jlongArray t, jlongArray ramp, jfloatArray gain, jfloatArray pos) {
    auto &segment = reinterpret_cast<Loading *>(handle)->segments.at(size_t(index));
    const auto ts = values<jlong>(env, t, &JNIEnv::GetLongArrayRegion);
    const auto ramps = values<jlong>(env, ramp, &JNIEnv::GetLongArrayRegion);
    const auto gains = values<jfloat>(env, gain, &JNIEnv::GetFloatArrayRegion);
    const auto positions = values<jfloat>(env, pos, &JNIEnv::GetFloatArrayRegion);
    std::vector<Event> events(ts.size());
    for (size_t i = 0; i < ts.size(); i++) {
        events[i] = {ts[i], ramps[i], gains[i], !std::isnan(positions[3 * i]),
                     {positions[3 * i], positions[3 * i + 1], positions[3 * i + 2]}};
    }
    segment.tracks.at(size_t(element)) = ElementTrack(std::move(events));
}

/** Consumes the clip. Returns 0 and logs the reason on failure. */
JNI(jlong, start)(JNIEnv *, jclass, jlong handle, jint sources, jint block, jint bufferBlocks, jboolean bilinear) {
    std::unique_ptr<Loading> clip(reinterpret_cast<Loading *>(handle));
    auto engine = std::make_unique<Engine>();
    engine->store = std::make_unique<Store>(std::move(clip->info), std::move(clip->segments), sources);
    MixerConfig config;
    config.block = block;
    config.bilinear = bilinear;
    std::string error;
    engine->mixer = Mixer::create(*engine->store, config, error);
    if (!engine->mixer) { LOG("start_failed %s", error.c_str()); return 0; }
    engine->store->prepare(0);
    engine->store->start();
    if (!openStream(*engine, engine->store->info().sampleRate, bufferBlocks, error)) {
        LOG("start_failed %s", error.c_str());
        if (engine->stream) AAudioStream_close(engine->stream);
        return 0;
    }
    LOG("engine_started sources=%zu copies=%d block=%d burst=%d buffer=%d sharing=%d performance=%d",
        engine->store->sources().size(), engine->store->copies(), block,
        AAudioStream_getFramesPerBurst(engine->stream), AAudioStream_getBufferSizeInFrames(engine->stream),
        AAudioStream_getSharingMode(engine->stream), AAudioStream_getPerformanceMode(engine->stream));
    return reinterpret_cast<jlong>(engine.release());
}

JNI(void, stop)(JNIEnv *, jclass, jlong handle) {
    auto *engine = reinterpret_cast<Engine *>(handle);
    if (!engine) return;
    AAudioStream_requestStop(engine->stream);
    AAudioStream_close(engine->stream);  // joins the callback
    delete engine;
}

JNI(void, setPlaying)(JNIEnv *, jclass, jlong handle, jboolean playing) {
    auto &e = *reinterpret_cast<Engine *>(handle);
    std::lock_guard<std::mutex> lock(e.control);
    send(e, playing, false, 0);
}

JNI(void, seek)(JNIEnv *, jclass, jlong handle, jlong mediaUs) {
    auto &e = *reinterpret_cast<Engine *>(handle);
    std::lock_guard<std::mutex> lock(e.control);
    send(e, e.last.playing, true, mediaUs * e.store->info().sampleRate / 1000000);
    e.lastPosition = 0;
}

/** The media time heard at `atNs` (System.nanoTime), in microseconds. */
JNI(jlong, mediaUsAt)(JNIEnv *, jclass, jlong handle, jlong atNs) {
    auto &e = *reinterpret_cast<Engine *>(handle);
    return jlong(positionFrames(e, atNs) * 1e6 / e.store->info().sampleRate);
}

/** Poses in Spatial SDK space: position xyz, then orientation xyzw. */
JNI(void, setPose)(JNIEnv *env, jclass, jlong handle, jfloatArray head, jfloatArray anchor) {
    auto &e = *reinterpret_cast<Engine *>(handle);
    const auto h = values<jfloat>(env, head, &JNIEnv::GetFloatArrayRegion);
    const auto a = values<jfloat>(env, anchor, &JNIEnv::GetFloatArrayRegion);
    Pose pose;
    pose.head = {fromSpatialSdk(Vec3{h[0], h[1], h[2]}), fromSpatialSdk(Quat{h[3], h[4], h[5], h[6]})};
    pose.anchor = {fromSpatialSdk(Vec3{a[0], a[1], a[2]}), yawOf(fromSpatialSdk(Quat{a[3], a[4], a[5], a[6]}))};
    std::lock_guard<std::mutex> lock(e.control);
    e.pose.write(pose);
}

/** Cumulative figures as a JSON object. */
JNI(jstring, stats)(JNIEnv *env, jclass, jlong handle) {
    auto &e = *reinterpret_cast<Engine *>(handle);
    const long long total = e.callbacks.load();
    int p50 = 0, p99 = 0;
    long long seen = 0;
    for (int i = 0; i < kBins && total; i++) {
        seen += e.histogram[i].load();
        if (!p50 && seen * 2 >= total) p50 = i;
        if (seen * 100 >= total * 99) { p99 = i; break; }
    }
    const int block = e.mixer->block(), rate = e.store->info().sampleRate;
    char text[640];
    std::snprintf(text, sizeof text,
        "{\"callbacks\":%lld,\"periodUs\":%.1f,\"cbP50Us\":%d,\"cbP99Us\":%d,\"cbMaxUs\":%d,\"xruns\":%d,"
        "\"underrunBlocks\":%lld,\"clippedSamples\":%lld,\"peak\":%.3f,\"decodeMsLast\":%.1f,\"decodeMsMax\":%.1f,"
        "\"decodeFailures\":%d,\"sources\":%zu,\"copies\":%d,\"block\":%d,\"bufferFrames\":%d,\"disconnected\":%s}",
        total, block * 1e6 / rate, p50, p99, e.maxMicros.load(), AAudioStream_getXRunCount(e.stream),
        e.underruns.load(), e.clipped.load(), double(e.peak.load()), e.store->lastDecodeMillis(),
        e.store->maxDecodeMillis(), e.store->decodeFailures(), e.store->sources().size(), e.store->copies(), block,
        AAudioStream_getBufferSizeInFrames(e.stream), e.disconnected.load() ? "true" : "false");
    return env->NewStringUTF(text);
}
