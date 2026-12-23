// The plugin's audio as it arrives: FLAC channel groups, or an AOB1 bundle of
// mono Ogg Opus streams (JellyfinPlugin CompressedSegments.cs).
#pragma once
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace objaudio {

struct Pcm16 {
    int channels = 0;
    int sampleRate = 0;
    std::vector<int16_t> samples;  // interleaved
    size_t frames() const { return channels ? samples.size() / channels : 0; }
};

/** Decodes a whole 16-bit FLAC file held in memory. */
bool decodeFlac(const uint8_t *data, size_t size, Pcm16 &out, std::string &error);

struct BundleChannel { size_t offset = 0, length = 0; float rmsDb = 0, peakDb = 0; };
struct Bundle {
    int codec = 0;  // 1 AAC, 2 Opus
    int sampleRate = 0, frames = 0, preroll = 0;
    std::vector<BundleChannel> channels;
};
bool parseBundle(const uint8_t *data, size_t size, Bundle &out, std::string &error);

/**
 * Decodes one mono Ogg Opus stream to 48 kHz float. The OpusHead pre-skip is
 * dropped, then the bundle's `preroll` frames, and `frames` frames are kept
 * (zero-filled if the stream is short).
 */
bool decodeOggOpusMono(const uint8_t *data, size_t size, int preroll, int frames, float *out, std::string &error);

}  // namespace objaudio
