// The looped clip's compressed segments, held in memory, and a worker that
// keeps the segment being heard and the next one decoded. To load the headset
// with more elements than the clip has, a scene channel is decoded once per
// copy, so decode work grows with the element count too.
#pragma once
#include "placement.h"

#include <atomic>
#include <cstdint>
#include <string>
#include <thread>
#include <vector>

namespace objaudio {

struct SceneElement { int id = 0; int channel = 0; bool bed = false; };
struct SceneInfo {
    int sampleRate = 48000;
    long long segmentFrames = 0;
    /** Media frame (the clip's clock) of scene frame 0. */
    long long startFrame = 0;
    /** The loop's length in media frames. */
    long long loopFrames = 0;
    std::vector<SceneElement> elements;
    std::vector<std::vector<int>> groups;
    int channelCount() const;
    /** Segments the loop touches. */
    int segmentsInLoop() const;
};

struct SegmentSource {
    std::vector<std::vector<uint8_t>> groups;  // FLAC, one per scene group
    std::vector<uint8_t> bundle;               // or one AOB1 Opus bundle
    std::vector<ElementTrack> tracks;          // one per scene element
};

/** A rendered source: an element, or the k-th copy of one. */
struct Source {
    int element = 0;
    int copy = 0;
    bool headLocked = false;  // the low-frequency bed
};

class Store {
public:
    /**
     * `binaural` is how many spatialised sources to render; 0 means one per
     * object in the scene. Bed elements play once, head-locked.
     */
    Store(SceneInfo info, std::vector<SegmentSource> segments, int binaural);
    ~Store();
    Store(const Store &) = delete;

    const SceneInfo &info() const { return info_; }
    const std::vector<Source> &sources() const { return sources_; }
    int copies() const { return copies_; }
    const ElementTrack *track(int segment, int element) const;

    /** Starts the decode thread. Call once, before rendering. */
    void start();
    /** Decodes what `sceneFrame` needs on the caller's thread (tests, pre-roll). */
    void prepare(long long sceneFrame);
    /** Tells the worker where playback is (real-time safe). */
    void setPlayhead(long long sceneFrame) { playhead_.store(sceneFrame, std::memory_order_relaxed); }

    /**
     * Writes `count` samples of one source from media frame `mediaFrame`,
     * following the loop, silence before the scene starts. False if a segment
     * it needed was not decoded (real-time safe).
     */
    bool read(const Source &source, long long mediaFrame, int count, float *out) const;

    double lastDecodeMillis() const { return lastDecodeMs_.load(); }
    double maxDecodeMillis() const { return maxDecodeMs_.load(); }
    int decodeFailures() const { return failures_.load(); }

private:
    struct Slot {
        std::atomic<int> segment{-1};
        std::vector<int16_t> samples;  // planar: channel (copy * channels + c) * segmentFrames
    };
    void decode(int segment, Slot &slot);
    bool fill(long long sceneFrame);

    SceneInfo info_;
    std::vector<SegmentSource> segments_;
    std::vector<Source> sources_;
    int copies_ = 1;
    int channels_ = 0;
    Slot slots_[2];
    std::atomic<long long> playhead_{0};
    std::atomic<bool> stop_{false};
    std::thread worker_;
    std::atomic<double> lastDecodeMs_{0}, maxDecodeMs_{0};
    std::atomic<int> failures_{0};
};

}  // namespace objaudio
