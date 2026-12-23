// The spike's decoders on the desktop, for compare_decode.py.
//   objaudio_decode flac IN.flac OUT.s16le
//   objaudio_decode opus IN.aob OUTDIR      one f32le file per sent channel
#include "codec.h"

#include <cstdio>
#include <fstream>
#include <iterator>

using namespace objaudio;

int main(int argc, char **argv) {
    if (argc != 4) { std::fprintf(stderr, "usage: objaudio_decode flac|opus IN OUT\n"); return 2; }
    std::ifstream in(argv[2], std::ios::binary);
    const std::vector<uint8_t> data((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    std::string error;
    if (std::string(argv[1]) == "flac") {
        Pcm16 pcm;
        if (!decodeFlac(data.data(), data.size(), pcm, error)) { std::fprintf(stderr, "%s\n", error.c_str()); return 1; }
        std::ofstream(argv[3], std::ios::binary).write(reinterpret_cast<const char *>(pcm.samples.data()), pcm.samples.size() * 2);
        return 0;
    }
    Bundle bundle;
    if (!parseBundle(data.data(), data.size(), bundle, error)) { std::fprintf(stderr, "%s\n", error.c_str()); return 1; }
    std::printf("%d %d %d\n", bundle.frames, bundle.preroll, int(bundle.channels.size()));
    std::vector<float> mono(size_t(bundle.frames));
    for (size_t c = 0; c < bundle.channels.size(); c++) {
        const BundleChannel &channel = bundle.channels[c];
        if (!channel.length) continue;
        if (!decodeOggOpusMono(data.data() + channel.offset, channel.length, bundle.preroll, bundle.frames, mono.data(), error)) {
            std::fprintf(stderr, "channel %zu: %s\n", c, error.c_str());
            return 1;
        }
        std::ofstream(std::string(argv[3]) + "/" + std::to_string(c) + ".f32", std::ios::binary)
            .write(reinterpret_cast<const char *>(mono.data()), mono.size() * 4);
    }
    return 0;
}
