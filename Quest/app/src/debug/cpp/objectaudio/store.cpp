#include "store.h"
#include "codec.h"

#include <algorithm>
#include <chrono>
#include <cstring>

namespace objaudio {

int SceneInfo::channelCount() const {
    int top = 0;
    for (const auto &group : groups)
        for (int channel : group) top = std::max(top, channel + 1);
    return top;
}

int SceneInfo::segmentsInLoop() const {
    long long sceneFrames = std::max<long long>(0, loopFrames - startFrame);
    return int((sceneFrames + segmentFrames - 1) / segmentFrames);
}

Store::Store(SceneInfo info, std::vector<SegmentSource> segments, int binaural)
    : info_(std::move(info)), segments_(std::move(segments)), channels_(info_.channelCount()) {
    std::vector<int> objects;
    for (size_t e = 0; e < info_.elements.size(); e++)
        if (!info_.elements[e].bed) objects.push_back(int(e));
    int count = objects.empty() ? 0 : (binaural > 0 ? binaural : int(objects.size()));
    copies_ = objects.empty() ? 1 : std::max(1, int((count + objects.size() - 1) / objects.size()));
    for (int v = 0; v < count; v++) sources_.push_back({objects[v % objects.size()], v / int(objects.size()), false});
    for (size_t e = 0; e < info_.elements.size(); e++)
        if (info_.elements[e].bed) sources_.push_back({int(e), 0, true});
    for (Slot &slot : slots_) slot.samples.assign(size_t(channels_) * copies_ * info_.segmentFrames, 0);
}

Store::~Store() {
    stop_ = true;
    if (worker_.joinable()) worker_.join();
}

const ElementTrack *Store::track(int segment, int element) const {
    if (segment < 0 || segment >= int(segments_.size())) return nullptr;
    const auto &tracks = segments_[segment].tracks;
    return element < int(tracks.size()) ? &tracks[element] : nullptr;
}

void Store::decode(int segment, Slot &slot) {
    auto started = std::chrono::steady_clock::now();
    std::fill(slot.samples.begin(), slot.samples.end(), 0);
    const SegmentSource &source = segments_[segment];
    const size_t frames = size_t(info_.segmentFrames);
    std::string error;
    for (int copy = 0; copy < copies_ && !stop_; copy++) {
        int16_t *base = slot.samples.data() + size_t(copy) * channels_ * frames;
        if (!source.bundle.empty()) {
            Bundle bundle;
            if (!parseBundle(source.bundle.data(), source.bundle.size(), bundle, error) || bundle.codec != 2) {
                failures_++;
                break;
            }
            std::vector<float> mono(size_t(bundle.frames));
            for (size_t c = 0; c < bundle.channels.size() && int(c) < channels_; c++) {
                const BundleChannel &channel = bundle.channels[c];
                if (!channel.length) continue;
                if (!decodeOggOpusMono(source.bundle.data() + channel.offset, channel.length, bundle.preroll,
                                       bundle.frames, mono.data(), error)) {
                    failures_++;
                    continue;
                }
                size_t n = std::min(frames, mono.size());
                for (size_t f = 0; f < n; f++)
                    base[c * frames + f] = int16_t(std::max(-32768.0f, std::min(32767.0f, mono[f] * 32768.0f)));
            }
            continue;
        }
        for (size_t g = 0; g < source.groups.size() && g < info_.groups.size(); g++) {
            Pcm16 pcm;
            const auto &group = info_.groups[g];
            if (!decodeFlac(source.groups[g].data(), source.groups[g].size(), pcm, error)
                || pcm.channels != int(group.size())) {
                failures_++;
                continue;
            }
            size_t n = std::min(frames, pcm.frames());
            for (size_t c = 0; c < group.size(); c++) {
                int16_t *to = base + size_t(group[c]) * frames;
                for (size_t f = 0; f < n; f++) to[f] = pcm.samples[f * group.size() + c];
            }
        }
    }
    double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - started).count();
    lastDecodeMs_ = ms;
    if (ms > maxDecodeMs_) maxDecodeMs_ = ms;
}

bool Store::fill(long long sceneFrame) {
    const int count = std::min<int>(info_.segmentsInLoop(), int(segments_.size()));
    if (count <= 0) return false;
    const int now = int(std::max<long long>(0, sceneFrame) / info_.segmentFrames) % count;
    const int wanted[2] = {now, (now + 1) % count};
    for (int segment : wanted) {
        if (slots_[0].segment.load() == segment || slots_[1].segment.load() == segment) continue;
        Slot *slot = nullptr;
        for (Slot &candidate : slots_) {
            int held = candidate.segment.load();
            if (held != wanted[0] && held != wanted[1]) { slot = &candidate; break; }
        }
        if (!slot) return false;
        slot->segment.store(-1, std::memory_order_release);
        decode(segment, *slot);
        slot->segment.store(segment, std::memory_order_release);
        return true;  // look at the playhead again before the next one
    }
    return false;
}

void Store::prepare(long long sceneFrame) {
    while (fill(sceneFrame)) {}
}

void Store::start() {
    worker_ = std::thread([this] {
        while (!stop_) {
            if (!fill(playhead_.load(std::memory_order_relaxed)))
                std::this_thread::sleep_for(std::chrono::milliseconds(20));
        }
    });
}

bool Store::read(const Source &source, long long mediaFrame, int count, float *out) const {
    bool complete = true;
    const int channel = info_.elements[source.element].channel;
    const long long segmentFrames = info_.segmentFrames;
    for (int done = 0; done < count;) {
        long long inLoop = (mediaFrame + done) % info_.loopFrames;
        long long scene = inLoop - info_.startFrame;
        long long run = std::min<long long>(count - done, info_.loopFrames - inLoop);
        const int16_t *from = nullptr;
        if (scene < 0) {
            run = std::min(run, -scene);
        } else {
            int segment = int(scene / segmentFrames);
            long long offset = scene % segmentFrames;
            run = std::min(run, segmentFrames - offset);
            for (const Slot &slot : slots_) {
                if (slot.segment.load(std::memory_order_acquire) != segment) continue;
                from = slot.samples.data() + size_t(source.copy * channels_ + channel) * segmentFrames + offset;
                break;
            }
            if (!from) complete = false;
        }
        if (from)
            for (int i = 0; i < run; i++) out[done + i] = float(from[i]) * (1.0f / 32768.0f);
        else
            std::fill(out + done, out + done + run, 0.0f);
        done += int(run);
    }
    return complete;
}

}  // namespace objaudio
