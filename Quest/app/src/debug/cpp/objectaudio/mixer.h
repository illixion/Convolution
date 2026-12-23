// Every element in one block, binaural through Steam Audio, so they stay
// sample locked. No distance rolloff and no directivity, as the Apple app.
#pragma once
#include "store.h"

#include <phonon.h>

#include <memory>
#include <string>
#include <vector>

namespace objaudio {

struct MixerConfig {
    int block = 512;
    bool bilinear = true;
    float masterGain = 0.7f;  // headroom for the binaural sum
};

class Mixer {
public:
    /** Null with `error` set if Steam Audio can't be set up. */
    static std::unique_ptr<Mixer> create(const Store &store, const MixerConfig &config, std::string &error);
    ~Mixer();

    int block() const { return config_.block; }

    /**
     * Renders one block of interleaved stereo from media frame `mediaFrame`
     * (real-time safe). False if some audio was not decoded in time.
     */
    bool render(long long mediaFrame, const Anchor &anchor, const Head &head, float *stereo);
    /** Gain ramps start over (after a seek). */
    void reset();

private:
    Mixer(const Store &store, const MixerConfig &config) : store_(store), config_(config) {}
    const Store &store_;
    MixerConfig config_;
    IPLContext context_ = nullptr;
    IPLHRTF hrtf_ = nullptr;
    std::vector<IPLBinauralEffect> effects_;
    std::vector<float> gains_;  // the last block's end gain per source; negative: none yet
    std::vector<float> mono_, left_, right_;
};

}  // namespace objaudio
