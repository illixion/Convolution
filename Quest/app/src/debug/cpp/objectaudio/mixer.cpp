#include "mixer.h"

#include <algorithm>
#include <cmath>

namespace objaudio {
namespace {
constexpr float kPi = 3.14159265358979f;
/** Spreads the copies of an element around the listener, so each is its own direction. */
constexpr float kCopyTurn = 37.0f * kPi / 180.0f;
}  // namespace

std::unique_ptr<Mixer> Mixer::create(const Store &store, const MixerConfig &config, std::string &error) {
    std::unique_ptr<Mixer> mixer(new Mixer(store, config));
    IPLContextSettings context{};
    context.version = STEAMAUDIO_VERSION;
    if (iplContextCreate(&context, &mixer->context_) != IPL_STATUS_SUCCESS) { error = "Steam Audio context"; return nullptr; }
    IPLAudioSettings audio{store.info().sampleRate, config.block};
    IPLHRTFSettings hrtf{};
    hrtf.type = IPL_HRTFTYPE_DEFAULT;
    hrtf.volume = 1.0f;
    if (iplHRTFCreate(mixer->context_, &audio, &hrtf, &mixer->hrtf_) != IPL_STATUS_SUCCESS) { error = "Steam Audio HRTF"; return nullptr; }
    IPLBinauralEffectSettings settings{mixer->hrtf_};
    mixer->effects_.assign(store.sources().size(), nullptr);
    for (size_t i = 0; i < store.sources().size(); i++) {
        if (store.sources()[i].headLocked) continue;
        if (iplBinauralEffectCreate(mixer->context_, &audio, &settings, &mixer->effects_[i]) != IPL_STATUS_SUCCESS) {
            error = "Steam Audio effect";
            return nullptr;
        }
    }
    mixer->gains_.assign(store.sources().size(), -1.0f);
    mixer->mono_.assign(config.block, 0);
    mixer->left_.assign(config.block, 0);
    mixer->right_.assign(config.block, 0);
    return mixer;
}

Mixer::~Mixer() {
    for (auto &effect : effects_)
        if (effect) iplBinauralEffectRelease(&effect);
    if (hrtf_) iplHRTFRelease(&hrtf_);
    if (context_) iplContextRelease(&context_);
}

void Mixer::reset() {
    std::fill(gains_.begin(), gains_.end(), -1.0f);
    for (auto effect : effects_)
        if (effect) iplBinauralEffectReset(effect);
}

bool Mixer::render(long long mediaFrame, const Anchor &anchor, const Head &head, float *stereo) {
    const int n = config_.block;
    std::fill(stereo, stereo + 2 * n, 0.0f);
    const SceneInfo &info = store_.info();
    // Where the block ends, which is what positions and gains move toward.
    const long long end = std::max<long long>(0, (mediaFrame + n - 1) % info.loopFrames - info.startFrame);
    const int segment = int(end / info.segmentFrames);
    const float share = config_.masterGain / float(store_.copies());
    bool complete = true;
    for (size_t i = 0; i < store_.sources().size(); i++) {
        const Source &source = store_.sources()[i];
        complete &= store_.read(source, mediaFrame, n, mono_.data());

        const ElementTrack *track = store_.track(segment, source.element);
        State state = track ? track->state(end) : State{{0, 1, 0}, 0};
        const float target = state.gainDb <= -120 ? 0 : std::pow(10.0f, state.gainDb / 20)
            * (source.headLocked ? config_.masterGain : share);
        float from = gains_[i];
        if (from < 0) from = target;
        gains_[i] = target;
        const float step = (target - from) / float(n);
        for (int f = 0; f < n; f++) mono_[f] *= from + step * float(f + 1);

        if (source.headLocked) {
            for (int f = 0; f < n; f++) { stereo[2 * f] += mono_[f]; stereo[2 * f + 1] += mono_[f]; }
            continue;
        }
        Vec3 local = listenerPosition(state.pos);
        if (source.copy) local = rotate(yawQuat(kCopyTurn * float(source.copy)), local);
        const Vec3 direction = headDirection(local, anchor, head);

        float *in[1] = {mono_.data()};
        float *out[2] = {left_.data(), right_.data()};
        IPLAudioBuffer input{1, n, in};
        IPLAudioBuffer output{2, n, out};
        IPLBinauralEffectParams params{};
        params.direction = {direction.x, direction.y, direction.z};
        params.interpolation = config_.bilinear ? IPL_HRTFINTERPOLATION_BILINEAR : IPL_HRTFINTERPOLATION_NEAREST;
        params.spatialBlend = 1.0f;
        params.hrtf = hrtf_;
        iplBinauralEffectApply(effects_[i], &params, &input, &output);
        for (int f = 0; f < n; f++) { stereo[2 * f] += left_[f]; stereo[2 * f + 1] += right_[f]; }
    }
    return complete;
}

}  // namespace objaudio
