#!/usr/bin/env python3
"""Pass criterion 1: the spike's FLAC decode is bit identical to ffmpeg's of
the same file, and its Opus decode matches ffmpeg's after trimming the
pre-roll (RMS difference reported).

    compare_decode.py FIXTURES objaudio_decode
"""
import array
import json
import math
import struct
import subprocess
import sys
import tempfile
from pathlib import Path


def ffmpeg(path, fmt, codec=None):
    command = ["ffmpeg", "-v", "error"] + (["-c:a", codec] if codec else []) + ["-i", str(path), "-f", fmt, "-"]
    return subprocess.run(command, check=True, capture_output=True).stdout


def db(x):
    return 20 * math.log10(x) if x > 0 else -math.inf


def rms(values):
    return math.sqrt(sum(v * v for v in values) / len(values)) if values else 0.0


def main(fixtures, tool):
    fixtures = Path(fixtures)
    scene = json.loads((fixtures / "scene.json").read_text())
    files = sorted(fixtures.glob("*.flac"))
    if not files:
        sys.exit("no fixtures: run fetch_fixtures.py")
    samples = 0
    with tempfile.TemporaryDirectory() as temp:
        temp = Path(temp)
        for flac in files:
            subprocess.run([tool, "flac", flac, temp / "a.raw"], check=True)
            ours, theirs = (temp / "a.raw").read_bytes(), ffmpeg(flac, "s16le")
            if ours != theirs:
                sys.exit(f"FAIL {flac.name}: {len(ours)} bytes against ffmpeg's {len(theirs)}, or they differ")
            samples += len(ours) // 2
        print(f"flac: {len(files)} files, {samples} samples bit identical to ffmpeg")

        for bundle in sorted(fixtures.glob("*.aob")):
            segment = int(bundle.stem)
            out = temp / bundle.stem
            out.mkdir()
            run = subprocess.run([tool, "opus", bundle, out], check=True, capture_output=True, text=True)
            frames, preroll, count = map(int, run.stdout.split())
            data = bundle.read_bytes()
            offset = 24 + 12 * count
            worst, worst_source, channels = -math.inf, [], 0
            for c in range(count):
                length = struct.unpack_from("<I", data, 24 + 12 * c)[0]
                stream, offset = data[offset:offset + length], offset + length
                if not length:
                    continue
                (temp / "s.ogg").write_bytes(stream)
                theirs = array.array("f", ffmpeg(temp / "s.ogg", "f32le", "libopus"))[preroll:preroll + frames]
                ours = array.array("f", (out / f"{c}.f32").read_bytes())
                if len(theirs) != frames or len(ours) != frames:
                    sys.exit(f"FAIL {bundle.name} channel {c}: {len(ours)} and {len(theirs)} frames, expected {frames}")
                difference = db(rms([a - b for a, b in zip(ours, theirs)]))
                worst = max(worst, difference)
                channels += 1
                # For information: how far the lossy stream is from the lossless one.
                for g, group in enumerate(scene["groups"]):
                    if c in group:
                        pcm = array.array("h", ffmpeg(fixtures / f"{segment}-{g}.flac", "s16le"))
                        original = [v / 32768 for v in pcm[group.index(c)::len(group)]][:frames]
                        level = rms(original)
                        if level > 1e-3:
                            worst_source.append(db(rms([a - b for a, b in zip(ours, original)]) / level))
            verdict = "ok" if worst < -60 else "FAIL"
            note = f", {max(worst_source):.1f} dB below the lossless signal at worst" if worst_source else ""
            print(f"opus {bundle.name}: {channels} streams, worst RMS difference from ffmpeg libopus {worst:.1f} dBFS "
                  f"({verdict}){note.replace('below', 'relative to')}")
            if verdict != "ok":
                sys.exit(1)


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
