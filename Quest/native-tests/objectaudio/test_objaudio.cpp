// Desktop tests of the spike's portable core.
//   objaudio_test placement.golden   placement against the Apple app's code,
//                                    head poses, clock, lock and loop
//   objaudio_test bench              mixer time per block (this machine's only)
#include "clock.h"
#include "codec.h"
#include "mixer.h"

#include <FLAC/stream_encoder.h>

#include <chrono>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <sstream>

using namespace objaudio;

static int failures = 0;
#define CHECK(condition, ...) \
    do { if (!(condition)) { if (failures++ < 20) { std::printf("FAIL line %d: ", __LINE__); std::printf(__VA_ARGS__); std::printf("\n"); } } } while (0)

static bool near(float a, float b) { return std::fabs(a - b) < 2e-5f; }
static bool near(Vec3 a, Vec3 b) { return near(a.x, b.x) && near(a.y, b.y) && near(a.z, b.z); }

static void goldens(const char *path) {
    std::ifstream file(path);
    std::vector<Event> events;
    ElementTrack track;
    bool built = false;
    int points = 0, states = 0;
    std::string line;
    while (std::getline(file, line)) {
        std::istringstream in(line);
        std::string kind;
        in >> kind;
        if (kind == "TRACK") { events.clear(); built = false; }
        else if (kind == "E") {
            Event e;
            int has = 0;
            in >> e.t >> e.ramp >> e.gainDb >> has >> e.pos.x >> e.pos.y >> e.pos.z;
            e.hasPos = has != 0;
            events.push_back(e);
        } else if (kind == "S") {
            if (!built) { track = ElementTrack(events); built = true; }
            long long frame;
            Vec3 pos, listener;
            float gain;
            in >> frame >> pos.x >> pos.y >> pos.z >> gain >> listener.x >> listener.y >> listener.z;
            const State s = track.state(frame);
            CHECK(near(s.pos, pos) && near(s.gainDb, gain), "state at %lld: %f %f %f %f", frame, s.pos.x, s.pos.y, s.pos.z, s.gainDb);
            CHECK(near(listenerPosition(s.pos), listener), "listener position at %lld", frame);
            states++;
        } else if (kind == "P") {
            Vec3 p, expected;
            in >> p.x >> p.y >> p.z >> expected.x >> expected.y >> expected.z;
            const Vec3 got = listenerPosition(p);
            CHECK(near(got, expected), "point %f %f %f gave %f %f %f", p.x, p.y, p.z, got.x, got.y, got.z);
            points++;
        }
    }
    CHECK(points > 50 && states > 500, "goldens not read: %d points, %d states", points, states);
    std::printf("placement: %d points and %d ramp states match the Apple app's\n", points, states);
}

static void poses() {
    const Vec3 ahead{0, 0, -2.5f};
    Head head{{1, 1.6f, -1}, {}};
    Anchor anchor{head.position, 0};
    CHECK(near(headDirection(ahead, anchor, head), {0, 0, -1}), "ahead");
    // Turning the head right puts the screen on the left; it does not move with the head.
    head.orientation = yawQuat(-3.14159265f / 2);
    CHECK(near(headDirection(ahead, anchor, head), {-1, 0, 0}), "head turned right");
    // A room placed facing the other way, after a recentre.
    head.orientation = {};
    anchor.yaw = 3.14159265f;
    CHECK(near(headDirection(ahead, anchor, head), {0, 0, 1}), "anchor turned");
    CHECK(near(yawOf(yawQuat(1.0f)), 1.0f), "yawOf");
    // Spatial SDK: +z is forward, and this turn takes it to +x, the right.
    const float s = std::sqrt(0.5f);
    const Quat right = fromSpatialSdk(Quat{0, s, 0, s});
    CHECK(near(rotate(right, {0, 0, -1}), fromSpatialSdk(Vec3{1, 0, 0})), "Spatial SDK turn");
    CHECK(near(rotate(fromSpatialSdk(Quat{}), {0, 0, -1}), fromSpatialSdk(Vec3{0, 0, 1})), "Spatial SDK forward");
    // Looking up (SDK: a negative turn about +x), the screen is below.
    head = {{}, fromSpatialSdk(Quat{-std::sin(0.3f), 0, 0, std::cos(0.3f)})};
    CHECK(headDirection(ahead, {{}, 0}, head).y < -0.5f, "looking up");
}

static void clockTest() {
    // Stream frame 1000 was heard 10 ms ago; media 0 went in at stream frame 400.
    CHECK(mediaFrameAt(20'000'000, 1000, 10'000'000, 48000, 400, 0, 100000) == 1080, "clock");
    CHECK(mediaFrameAt(20'000'000, 0, 10'000'000, 48000, 400, 96000, 100000) == 96000 + 80, "clock before start");
    CHECK(mediaFrameAt(20'000'000, 1000, 10'000'000, 48000, 400, 0, 500) == 500, "clock past the end");
}

static std::vector<uint8_t> encodeFlac(const std::vector<std::vector<int16_t>> &channels) {
    std::vector<uint8_t> out;
    FLAC__StreamEncoder *encoder = FLAC__stream_encoder_new();
    FLAC__stream_encoder_set_channels(encoder, uint32_t(channels.size()));
    FLAC__stream_encoder_set_bits_per_sample(encoder, 16);
    FLAC__stream_encoder_set_sample_rate(encoder, 48000);
    auto write = [](const FLAC__StreamEncoder *, const FLAC__byte buffer[], size_t bytes, uint32_t, uint32_t,
                    void *client) -> FLAC__StreamEncoderWriteStatus {
        auto *to = static_cast<std::vector<uint8_t> *>(client);
        to->insert(to->end(), buffer, buffer + bytes);
        return FLAC__STREAM_ENCODER_WRITE_STATUS_OK;
    };
    FLAC__stream_encoder_init_stream(encoder, write, nullptr, nullptr, nullptr, &out);
    std::vector<FLAC__int32> interleaved;
    for (size_t f = 0; f < channels[0].size(); f++)
        for (const auto &c : channels) interleaved.push_back(c[f]);
    FLAC__stream_encoder_process_interleaved(encoder, interleaved.data(), uint32_t(channels[0].size()));
    FLAC__stream_encoder_finish(encoder);
    FLAC__stream_encoder_delete(encoder);
    // The stream was not seekable, so the header holds no MD5 to check.
    return out;
}

constexpr long long kSegment = 4096;

static int16_t tone(long long frame, int channel) {
    return int16_t(6000 * std::sin(double(frame) * (0.05 + 0.011 * channel)) + (frame * 7919 % 401) - 200);
}

/** A scene of `gains.size()` objects, object i playing `gains[i]` times signal 0, all front left. */
static std::unique_ptr<Store> scene(const std::vector<int> &gains, int segments, long long startFrame = 0, int binaural = 0) {
    SceneInfo info;
    info.segmentFrames = kSegment;
    info.startFrame = startFrame;
    info.loopFrames = startFrame + segments * kSegment;
    info.groups.push_back({});
    for (size_t i = 0; i < gains.size(); i++) {
        info.elements.push_back({int(i) + 1, int(i), false});
        info.groups[0].push_back(int(i));
    }
    std::vector<SegmentSource> sources(static_cast<size_t>(segments));
    for (int s = 0; s < segments; s++) {
        std::vector<std::vector<int16_t>> pcm(gains.size());
        for (size_t i = 0; i < gains.size(); i++)
            for (long long f = 0; f < kSegment; f++) pcm[i].push_back(int16_t(gains[i] * tone(s * kSegment + f, 0)));
        sources[s].groups = {encodeFlac(pcm)};
        Event e;
        e.hasPos = true;
        e.pos = {-0.6f, 0.8f, 0.5f};
        sources[s].tracks.assign(gains.size(), ElementTrack({e}));
    }
    return std::make_unique<Store>(info, std::move(sources), binaural);
}

/** Renders `blocks` blocks with the head turning `turn` radians a block. */
static std::vector<float> render(Store &store, int blocks, float turn, int block = 512) {
    MixerConfig config;
    config.block = block;
    std::string error;
    auto mixer = Mixer::create(store, config, error);
    CHECK(mixer != nullptr, "%s", error.c_str());
    std::vector<float> out(size_t(blocks) * block * 2);
    if (!mixer) return out;
    for (int b = 0; b < blocks; b++) {
        const long long media = (long long)(b) * block;
        store.prepare(std::max(0LL, media % store.info().loopFrames - store.info().startFrame));
        const Head head{{}, yawQuat(turn * float(b))};
        CHECK(mixer->render(media, {}, head, &out[size_t(b) * block * 2]), "block %d not decoded", b);
    }
    return out;
}

static float peak(const std::vector<float> &v) {
    float p = 0;
    for (float x : v) p = std::max(p, std::fabs(x));
    return p;
}

static void lockAndLoop() {
    // 3 segments and 40 blocks: segment changes and two loop wraps.
    const int blocks = 56;
    auto one = scene({1}, 3), twice = scene({1, 1}, 3), against = scene({1, -1}, 3);
    const auto a = render(*one, blocks, 0.11f);
    const auto b = render(*twice, blocks, 0.11f);
    const auto c = render(*against, blocks, 0.11f);
    float worst = 0;
    for (size_t i = 0; i < a.size(); i++) worst = std::max(worst, std::fabs(b[i] - 2 * a[i]));
    CHECK(peak(a) > 0.02f, "silent: %f", peak(a));
    CHECK(worst < 1e-5f, "two equal elements are not twice one: %g", worst);
    CHECK(peak(c) < 1e-5f, "opposite elements do not null: %g", peak(c));
    std::printf("lock: peak %.3f, sum error %.2g, null residue %.2g\n", peak(a), worst, peak(c));

    // The store's samples across a late start and the loop's end.
    auto late = scene({1}, 2, 100);
    std::vector<float> got(400);
    late->prepare(0);
    CHECK(late->read(late->sources()[0], 0, 400, got.data()), "not decoded");
    for (int f = 0; f < 400; f++)
        CHECK(got[f] == (f < 100 ? 0.0f : float(tone(f - 100, 0)) / 32768), "frame %d", f);
    const long long loop = late->info().loopFrames;
    late->prepare(2 * kSegment - 1);
    CHECK(late->read(late->sources()[0], loop - 50, 200, got.data()), "wrap not decoded");
    for (int f = 0; f < 200; f++) {
        const float expected = f < 50 ? float(tone(2 * kSegment - 50 + f, 0)) / 32768
            : f < 150 ? 0.0f : float(tone(f - 150, 0)) / 32768;
        CHECK(got[f] == expected, "wrapped frame %d: %f, %f", f, got[f], expected);
    }

    // Copies: 5 sources from 2 objects, a bed-free scene.
    auto many = scene({1, 1}, 1, 0, 5);
    CHECK(many->sources().size() == 5 && many->copies() == 3, "copies %zu %d", many->sources().size(), many->copies());
}

static void bench() {
    std::printf("mixer time per block on this machine (not the headset):\n");
    for (int n : {32, 64, 128}) {
        for (int block : {256, 512}) {
            auto store = scene(std::vector<int>(11, 1), 1, 0, n);
            MixerConfig config;
            config.block = block;
            std::string error;
            auto mixer = Mixer::create(*store, config, error);
            store->prepare(0);
            std::vector<float> out(size_t(block) * 2);
            const int blocks = 200;
            const auto started = std::chrono::steady_clock::now();
            for (int b = 0; b < blocks; b++)
                mixer->render((long long)(b % 8) * block, {}, {{}, yawQuat(0.02f * float(b))}, out.data());
            const double us = std::chrono::duration<double, std::micro>(std::chrono::steady_clock::now() - started).count() / blocks;
            std::printf("  %3d sources, block %d: %6.0f us of %.0f (decode of one segment's copies %.1f ms)\n",
                        n, block, us, block * 1e6 / 48000, store->lastDecodeMillis());
        }
    }
}

int main(int argc, char **argv) {
    if (argc > 1 && std::strcmp(argv[1], "bench") == 0) { bench(); return 0; }
    if (argc < 2) { std::printf("usage: objaudio_test placement.golden|bench\n"); return 2; }
    goldens(argv[1]);
    poses();
    clockTest();
    lockAndLoop();
    if (failures) { std::printf("%d failures\n", failures); return 1; }
    std::printf("objaudio tests passed\n");
    return 0;
}
