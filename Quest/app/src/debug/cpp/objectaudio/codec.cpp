#include "codec.h"

#include <FLAC/stream_decoder.h>
#include <opus.h>

#include <algorithm>
#include <cstring>

namespace objaudio {
namespace {

struct FlacInput {
    const uint8_t *data;
    size_t size, at;
    Pcm16 *out;
    bool failed;
};

FLAC__StreamDecoderReadStatus readFlac(const FLAC__StreamDecoder *, FLAC__byte buffer[], size_t *bytes, void *client) {
    auto *in = static_cast<FlacInput *>(client);
    size_t n = std::min(*bytes, in->size - in->at);
    std::memcpy(buffer, in->data + in->at, n);
    in->at += n;
    *bytes = n;
    return n ? FLAC__STREAM_DECODER_READ_STATUS_CONTINUE : FLAC__STREAM_DECODER_READ_STATUS_END_OF_STREAM;
}

FLAC__StreamDecoderWriteStatus writeFlac(const FLAC__StreamDecoder *, const FLAC__Frame *frame,
                                         const FLAC__int32 *const buffer[], void *client) {
    auto *in = static_cast<FlacInput *>(client);
    if (frame->header.bits_per_sample != 16) { in->failed = true; return FLAC__STREAM_DECODER_WRITE_STATUS_ABORT; }
    Pcm16 &out = *in->out;
    out.channels = int(frame->header.channels);
    out.sampleRate = int(frame->header.sample_rate);
    size_t base = out.samples.size(), n = frame->header.blocksize;
    out.samples.resize(base + n * out.channels);
    for (int c = 0; c < out.channels; c++)
        for (size_t f = 0; f < n; f++) out.samples[base + f * out.channels + c] = int16_t(buffer[c][f]);
    return FLAC__STREAM_DECODER_WRITE_STATUS_CONTINUE;
}

void flacError(const FLAC__StreamDecoder *, FLAC__StreamDecoderErrorStatus, void *client) {
    static_cast<FlacInput *>(client)->failed = true;
}

uint32_t le32(const uint8_t *p) { return uint32_t(p[0]) | uint32_t(p[1]) << 8 | uint32_t(p[2]) << 16 | uint32_t(p[3]) << 24; }
uint16_t le16(const uint8_t *p) { return uint16_t(p[0] | p[1] << 8); }
float leFloat(const uint8_t *p) { uint32_t v = le32(p); float f; std::memcpy(&f, &v, 4); return f; }

}  // namespace

bool decodeFlac(const uint8_t *data, size_t size, Pcm16 &out, std::string &error) {
    out = {};
    FlacInput in{data, size, 0, &out, false};
    FLAC__StreamDecoder *decoder = FLAC__stream_decoder_new();
    if (!decoder) { error = "no FLAC decoder"; return false; }
    FLAC__stream_decoder_set_md5_checking(decoder, true);
    bool ok = FLAC__stream_decoder_init_stream(decoder, readFlac, nullptr, nullptr, nullptr, nullptr,
                                               writeFlac, nullptr, flacError, &in) == FLAC__STREAM_DECODER_INIT_STATUS_OK
        && FLAC__stream_decoder_process_until_end_of_stream(decoder);
    bool matches = FLAC__stream_decoder_finish(decoder);  // false: MD5 mismatch
    FLAC__stream_decoder_delete(decoder);
    if (!ok || in.failed || !matches || out.samples.empty()) { error = "bad FLAC stream"; return false; }
    return true;
}

bool parseBundle(const uint8_t *data, size_t size, Bundle &out, std::string &error) {
    out = {};
    if (size < 24 || std::memcmp(data, "AOB1", 4) != 0) { error = "not a bundle"; return false; }
    if (le16(data + 4) != 1) { error = "bundle version"; return false; }
    out.codec = le16(data + 6);
    out.sampleRate = int(le32(data + 8));
    out.frames = int(le32(data + 12));
    out.preroll = int(le32(data + 16));
    size_t count = le32(data + 20);
    if (count > (size - 24) / 12) { error = "truncated header"; return false; }
    size_t offset = 24 + 12 * count;
    out.channels.resize(count);
    for (size_t ch = 0; ch < count; ch++) {
        const uint8_t *entry = data + 24 + 12 * ch;
        size_t length = le32(entry);
        if (length > size - offset) { error = "truncated channel"; return false; }
        out.channels[ch] = {offset, length, leFloat(entry + 4), leFloat(entry + 8)};
        offset += length;
    }
    return true;
}

bool decodeOggOpusMono(const uint8_t *data, size_t size, int preroll, int frames, float *out, std::string &error) {
    std::fill(out, out + frames, 0.0f);
    int status = OPUS_OK;
    OpusDecoder *decoder = opus_decoder_create(48000, 1, &status);
    if (status != OPUS_OK) { error = "no Opus decoder"; return false; }
    std::vector<uint8_t> packet;
    std::vector<float> scratch(5760);  // 120 ms, the longest packet
    long long position = 0;            // decoded frames, pre-skip included
    long long preskip = -1;
    int packets = 0;
    size_t at = 0;
    bool ok = true;
    // Ogg pages: a 27-byte header, a segment table, then the segments. A packet
    // ends at the first segment shorter than 255.
    while (ok && at + 27 <= size) {
        if (std::memcmp(data + at, "OggS", 4) != 0) { ok = false; break; }
        int segments = data[at + 26];
        size_t body = at + 27 + size_t(segments);
        if (body > size) { ok = false; break; }
        for (int s = 0; s < segments && ok; s++) {
            size_t length = data[at + 27 + s];
            if (body + length > size) { ok = false; break; }
            packet.insert(packet.end(), data + body, data + body + length);
            body += length;
            if (length == 255) continue;
            if (packets == 0) {
                if (packet.size() < 19 || std::memcmp(packet.data(), "OpusHead", 8) != 0 || packet[9] != 1) ok = false;
                else {
                    preskip = le16(packet.data() + 10);
                    opus_decoder_ctl(decoder, OPUS_SET_GAIN(int16_t(le16(packet.data() + 16))));
                }
            } else if (packets > 1) {  // packet 1 is OpusTags
                int n = opus_decode_float(decoder, packet.data(), int(packet.size()), scratch.data(), int(scratch.size()), 0);
                if (n < 0) ok = false;
                for (int i = 0; i < n; i++, position++) {
                    long long to = position - preskip - preroll;
                    if (to >= 0 && to < frames) out[to] = scratch[i];
                }
            }
            packets++;
            packet.clear();
        }
        at = body;
    }
    opus_decoder_destroy(decoder);
    if (!ok || preskip < 0) { error = "bad Ogg Opus stream"; return false; }
    return true;
}

}  // namespace objaudio
