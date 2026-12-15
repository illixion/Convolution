#!/usr/bin/env python3
"""Play a DTS 5.1 MKV from 0:00 on the tvOS simulator and report every stall the player logs.

The Apple TV paused for ~0.7 s at media position ~60 s in every episode (reported 2026-12-15):
an MKV with DTS audio, remuxed on the device (MatroskaRemux), its DTS decoded by the sideload
build's FFmpeg into ALAC, with Stable Audio or the EQ playing the sound through the app's own
renderer (EQStreamPlayback). This plays the dev Jellyfin's "DTS Cut (2013)" (155 s, HEVC + DTS 5.1
MKV) the same way, past `--until` seconds, once per audio setting, and prints every time-control
change the tvOS player logged (`[tvOS] Player state`) after playback started: a wait or pause the
harness didn't ask for is a stall.

Build the app for the simulator with FFmpeg (scripts/build-ffmpeg-decoders.sh first):
  xcodebuild -project Hypnos/Hypnos.xcodeproj -scheme Hypnos \\
      -destination 'platform=tvOS Simulator,id=<udid>' -derivedDataPath build/dd-tv \\
      ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES DEVELOPMENT_TEAM= \\
      CODE_SIGN_ENTITLEMENTS=$PWD/scripts/peer-harness-simulator.entitlements \\
      FFMPEG_CONDITION=HYPNOS_FFMPEG DOVI_CONDITION=HYPNOS_DOVI build

Usage:
  python3 -I scripts/tv-playback-hitch-harness.py --tv <udid> \\
      --app build/dd-tv/Build/Products/Debug-appletvsimulator/Hypnos.app [--modes plain,stable,eq] [--until 80]

The simulator is silent (HYPNOS_SILENT=1 mutes the player, and the EQ's renderer follows its mute).
Exit status 0 when no scenario stalled. Make the simulator with `agent-sim new`, remove it after.
"""

import argparse
import base64
import importlib.util
import json
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("peer", os.path.join(HERE, "peer-remote-harness.py"))
peer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(peer)

ITEMS = {
    # "DTS Cut (2013)": 155 s, HEVC 1080p + DTS 5.1 in MKV, with Cues (a VOD playlist).
    "cues": "9c5b801d39e6a51f3c91a0a5e0fe6960",
}
EQ_CURVE = {"enabled": True, "preampDB": -3, "autoPreamp": True,
            "bands": [{"id": "8C5D1B4E-0000-4000-8000-000000000001", "type": "parametric",
                       "frequency": 100, "gain": 4, "q": 1.0}]}
EQ_OFF = {"enabled": False, "preampDB": 0, "autoPreamp": True, "bands": []}


def data_default(key, value):
    return ["-UITestDefault", f"{key}=base64:" + base64.b64encode(json.dumps(value).encode()).decode()]


MODES = {
    # No EQ, no Stable Audio: the player plays the remux's ALAC itself.
    "plain": data_default("audioEQSettings", EQ_OFF) + ["-UITestDefault", "video.stableAudioOn=0"],
    # Stable Audio (no ML): the remux's "(Stable)" rendition plays first.
    "stable": data_default("audioEQSettings", EQ_OFF) + ["-UITestDefault", "video.stableAudioOn=1",
                                                          "-UITestDefault", "video.stableAudioUseML=0"],
    # Stable Audio with its ML speech separation (the default when Stable Audio is on).
    "stableml": data_default("audioEQSettings", EQ_OFF) + ["-UITestDefault", "video.stableAudioOn=1",
                                                            "-UITestDefault", "video.stableAudioUseML=1"],
    # The EQ: the app reads the audio itself and plays it through EQStreamPlayback, the player muted.
    "eq": data_default("audioEQSettings", EQ_CURVE) + ["-UITestDefault", "video.stableAudioOn=0"],
}


def run(tv, mode, until, item):
    peer.ITEM = item
    peer.reset_resume()
    tv.launch(autoplay=True, extra=MODES[mode] + ["-UITestDefault", "library.remuxOnDevice=1"])
    started = tv.wait("playback", peer.playing, timeout=90, interval=0.5)
    if not started:
        return peer.check(f"{mode}: plays", False, "never started")
    cursor = tv.get("_logs", {"afterSequence": 0, "limit": 1}).get("data", {}).get("lastSequence", 0)
    t0 = time.time()
    samples = []
    while time.time() - t0 < until + 40:
        cur = tv.state().get("current") or {}
        samples.append((time.time() - t0, cur.get("position", 0), cur.get("isPaused")))
        if cur.get("position", 0) >= until:
            break
        time.sleep(0.5)
    logs = tv.get("_logs", {"contains": "Player state", "limit": 500, "level": "debug"}).get("data", {})
    lines = [l for l in logs.get("entries", [])]
    stalls = []
    seen_playing = False
    for line in lines:
        if "Player state 2" in line:
            seen_playing = True
            continue
        if seen_playing and ("Player state 1" in line or "Player state 0" in line):
            stalls.append(line)
    for line in lines:
        print(f"  {mode} log: {line[:260]}")
    # The playhead against the wall clock: a stall shows as the playhead falling behind.
    if len(samples) > 4:
        (w0, p0, _), (w1, p1, _) = samples[2], samples[-1]
        drift = (w1 - w0) - (p1 - p0)
        print(f"  {mode}: playhead {p0:.1f} -> {p1:.1f} s over {w1 - w0:.1f} s of wall clock (behind by {drift:.2f} s)")
    remux = tv.get("_logs", {"contains": "remux", "limit": 30}).get("data", {}).get("entries", [])
    for line in remux[-12:]:
        print(f"  {mode} remux: {line[:220]}")
    eq = tv.get("_logs", {"contains": "equalis", "limit": 10}).get("data", {}).get("entries", [])
    for line in eq[-5:]:
        print(f"  {mode} eq: {line[:220]}")
    for line in tv.get("_logs", {"contains": "segments", "limit": 5}).get("data", {}).get("entries", [])[-2:]:
        print(f"  {mode} open: {line[:260]}")
    reached = samples and samples[-1][1] >= until
    peer.check(f"{mode}: reached {until} s", bool(reached), f"last position {samples[-1][1]:.1f}" if samples else "")
    return peer.check(f"{mode}: no stall while playing", not stalls, f"{len(stalls)} stall(s)")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--tv", required=True)
    ap.add_argument("--app", required=True)
    ap.add_argument("--modes", default="plain,stable,eq")
    ap.add_argument("--until", type=float, default=80)
    ap.add_argument("--item", default="cues",
                    help="a key of ITEMS, or a dev Jellyfin item id (e.g. a copy made with `mkvmerge --no-cues`)")
    o = ap.parse_args()
    tv = peer.App("tv", o.tv, o.app, 8480, "tvOS")
    try:
        for mode in o.modes.split(","):
            run(tv, mode, o.until, ITEMS.get(o.item, o.item))
    finally:
        import subprocess
        subprocess.run(["xcrun", "simctl", "terminate", o.tv, peer.BUNDLE], capture_output=True)
    failed = peer.results.count(False)
    print(f"{len(peer.results) - failed}/{len(peer.results)} passed")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
