// Where an element of the object-audio scene is, for the Quest spike
// (docs/plans/quest-av-fidelity.md §4.3). Ports of RAVEFilm's
// AtmosElementTrack.state(at:) and FilmPlayer.listenerPosition(ofRoomPoint:),
// checked against goldens written by those (native-tests/objectaudio).
// Listener space is Steam Audio's too: x right, y up, -z toward the screen.
#pragma once
#include <algorithm>
#include <cmath>
#include <vector>

namespace objaudio {

struct Vec3 { float x = 0, y = 0, z = 0; };
inline Vec3 operator+(Vec3 a, Vec3 b) { return {a.x + b.x, a.y + b.y, a.z + b.z}; }
inline Vec3 operator-(Vec3 a, Vec3 b) { return {a.x - b.x, a.y - b.y, a.z - b.z}; }
inline Vec3 operator*(Vec3 a, float s) { return {a.x * s, a.y * s, a.z * s}; }
inline float length(Vec3 v) { return std::sqrt(v.x * v.x + v.y * v.y + v.z * v.z); }

struct Quat { float x = 0, y = 0, z = 0, w = 1; };
inline Quat conjugate(Quat q) { return {-q.x, -q.y, -q.z, q.w}; }
inline Vec3 rotate(Quat q, Vec3 v) {
    // v + 2w(q × v) + 2 q × (q × v)
    Vec3 t{2 * (q.y * v.z - q.z * v.y), 2 * (q.z * v.x - q.x * v.z), 2 * (q.x * v.y - q.y * v.x)};
    return {v.x + q.w * t.x + q.y * t.z - q.z * t.y,
            v.y + q.w * t.y + q.z * t.x - q.x * t.z,
            v.z + q.w * t.z + q.x * t.y - q.y * t.x};
}
/** A turn about +y, radians (positive turns -z toward -x). */
inline Quat yawQuat(float radians) { return {0, std::sin(radians / 2), 0, std::cos(radians / 2)}; }
/** The heading of an orientation: its turn about +y, pitch and roll removed. */
inline float yawOf(Quat q) {
    Vec3 forward = rotate(q, {0, 0, -1});
    return std::atan2(-forward.x, -forward.z);
}

/** Meta Spatial SDK poses are left-handed (+z forward); mirror z. */
inline Vec3 fromSpatialSdk(Vec3 p) { return {p.x, p.y, -p.z}; }
inline Quat fromSpatialSdk(Quat q) { return {-q.x, -q.y, q.z, q.w}; }

struct Room { float halfWidth = 2.0f, halfDepth = 2.5f, height = 1.6f, minRadius = 0.6f; };

/** A DAMF room position (x right, y front, z up) in the listener's metres. */
inline Vec3 listenerPosition(Vec3 p, const Room &room = {}) {
    float z = std::max(0.0f, std::min(p.z, 1.0f));
    Vec3 local{p.x * room.halfWidth, z * room.height, -p.y * room.halfDepth};
    float len = length(local);
    if (len < room.minRadius)
        local = len > 0.001f ? local * (room.minRadius / len) : Vec3{0, room.minRadius, 0};
    return local;
}

struct Event { long long t = 0; long long ramp = 0; float gainDb = 0; bool hasPos = false; Vec3 pos; };
struct State { Vec3 pos; float gainDb; };

/** One element's position/gain timeline within a segment, sampled by scene frame. */
class ElementTrack {
public:
    ElementTrack() = default;
    explicit ElementTrack(std::vector<Event> events) {
        std::stable_sort(events.begin(), events.end(), [](const Event &a, const Event &b) { return a.t < b.t; });
        Vec3 last{0, 1, 0};
        keys_.reserve(events.size());
        for (const Event &e : events) {
            if (e.hasPos) last = e.pos;
            keys_.push_back({e.t, e.ramp, last, e.gainDb});
        }
    }
    State state(long long frame) const {
        if (keys_.empty()) return {{0, 1, 0}, 0};
        auto after = std::upper_bound(keys_.begin(), keys_.end(), frame,
                                      [](long long f, const Key &k) { return f < k.t; });
        if (after == keys_.begin()) return {keys_.front().pos, keys_.front().gainDb};
        const Key &key = *(after - 1);
        if (after - 1 == keys_.begin() || key.ramp <= 0 || frame >= key.t + key.ramp) return {key.pos, key.gainDb};
        const Key &prev = *(after - 2);
        float u = float(frame - key.t) / float(key.ramp);
        return {prev.pos + (key.pos - prev.pos) * u, prev.gainDb + (key.gainDb - prev.gainDb) * u};
    }
private:
    struct Key { long long t; long long ramp; Vec3 pos; float gainDb; };
    std::vector<Key> keys_;
};

/** Where the room sits in the world: the listener's ears and heading when it was placed. */
struct Anchor { Vec3 origin; float yaw = 0; };
struct Head { Vec3 position; Quat orientation; };

/** The unit direction from the head to a room-relative source, in head space. */
inline Vec3 headDirection(Vec3 roomLocal, const Anchor &anchor, const Head &head) {
    Vec3 world = anchor.origin + rotate(yawQuat(anchor.yaw), roomLocal);
    Vec3 rel = rotate(conjugate(head.orientation), world - head.position);
    float len = length(rel);
    return len > 1e-4f ? rel * (1.0f / len) : Vec3{0, 0, -1};
}

}  // namespace objaudio
