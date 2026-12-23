// The media time being heard, from the output stream's timestamp.
#pragma once
#include <algorithm>

namespace objaudio {

/**
 * Media frame at time `nowNs`. The stream presented frame `presented` at
 * `presentedNs`; media frame `mediaStart` was written at stream frame
 * `streamStart`; `written` media frames beyond that are queued. Clamped to
 * what has been written.
 */
inline double mediaFrameAt(long long nowNs, long long presented, long long presentedNs, int rate,
                           long long streamStart, long long mediaStart, long long written) {
    double atNow = double(presented) + double(nowNs - presentedNs) * 1e-9 * rate;
    double since = std::max(0.0, std::min(atNow - double(streamStart), double(written)));
    return double(mediaStart) + since;
}

}  // namespace objaudio
