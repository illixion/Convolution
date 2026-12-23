#!/usr/bin/env python3
"""Runs the object-audio spike on a headset over adb and writes a report for
pass criteria 4-7 of docs/plans/quest-av-fidelity.md §4.3.

    scripts/dev-jellyfin.sh up
    Quest/objectaudio/measure.py -s <serial>              # the full matrix, about 45 min
    Quest/objectaudio/measure.py -s <serial> --minutes 2  # a smoke run

The headset must be worn (or --keep-awake, which turns its proximity sensor off
for the run). Build the APK first (Quest/build-core.sh, then gradlew
:app:assembleDebug). Only the disposable dev Jellyfin is used.
"""
import argparse
import json
import subprocess
import sys
import tempfile
import time
from datetime import datetime
from pathlib import Path

QUEST = Path(__file__).resolve().parent.parent
APK = QUEST / "app/build/outputs/apk/debug/app-debug.apk"
APP = "com.illixion.convolution.quest"
ACTIVITY = f"{APP}/com.illixion.convolution.spike.ObjectAudioSpikeActivity"
# The dev instance's throwaway sign-in, as scripts/dev-jellyfin.sh creates it.
FIXTURE = {"server": "http://127.0.0.1:8097", "username": "dev", "password": "dev12345",
           "title": "DolbyElement4K_VisionAtmos"}
FULL_MINUTES = 30


def evaluate(records, required_minutes=FULL_MINUTES):
    """Verdicts for one run's JSON lines: {criterion: (verdict, detail)}, verdict PASS, FAIL or NOT MEASURED."""
    by_type = {}
    for record in records:
        by_type.setdefault(record["type"], []).append(record)
    config = (by_type.get("config") or [{}])[0]
    last = (by_type.get("summary") or by_type.get("sample") or [None])[-1]
    if last is None:
        reason = by_type.get("error", [{}])[0].get("reason", "no samples")
        return {key: ("NOT MEASURED", reason) for key in ("4 real time", "5 sync", "7 thermals")}
    seconds = last.get("seconds", (last["uptimeMs"] - config.get("uptimeMs", last["uptimeMs"])) / 1000)
    complete = "summary" in by_type and seconds >= required_minutes * 60 - 10
    interrupted = len(by_type.get("paused", []))

    def verdict(passed, detail):
        if not passed:
            return "FAIL", detail
        if not complete or interrupted:
            why = f"interrupted {interrupted}x" if interrupted else f"only {seconds / 60:.1f} of {required_minutes} min"
            return "NOT MEASURED", f"{why}; so far within limits: {detail}"
        return "PASS", detail

    out = {}
    limit = last["periodUs"] / 2
    real_time = (last["cbP99Us"] < limit and last["xruns"] == 0 and last["underrunBlocks"] == 0
                 and last["decodeFailures"] == 0 and last.get("droppedFrames", -1) == 0 and not last["disconnected"])
    out["4 real time"] = verdict(real_time, (
        f"{last['sources']} sources, callback p50 {last['cbP50Us']} / p99 {last['cbP99Us']} / max {last['cbMaxUs']} us "
        f"(limit {limit:.0f}), xruns {last['xruns']}, decode underruns {last['underrunBlocks']}, decode failures "
        f"{last['decodeFailures']}, video {last.get('droppedFrames')} dropped of {last.get('videoFrames')}, "
        f"GPU pass {last.get('gpuPassMs', 0):.0f} ms at {last.get('gpuPassesPerSecond', 0):.1f}/s"))
    offset = last.get("avOffset", {})
    if offset.get("frames"):
        inside = offset["p1Ms"] >= -20 and offset["p99Ms"] <= 20
        out["5 sync"] = verdict(inside, (
            f"picture minus sound, {offset['frames']} frames: mean {offset['meanMs']:.1f} ms, p1 {offset['p1Ms']}, "
            f"p99 {offset['p99Ms']}, range {offset['minMs']}…{offset['maxMs']} (logged; camera check still needed)"))
    else:
        out["5 sync"] = ("NOT MEASURED", "no video frames reported")
    worst = max(r.get("thermalStatus", 0) for r in by_type.get("sample", []) + by_type.get("summary", []) + [last])
    worst = max([worst] + [r["status"] for r in by_type.get("thermal", [])])
    start = last.get("startBatteryPercent", config.get("batteryPercent"))
    plugged = any(r.get("plugged") for r in by_type.get("sample", []))
    out["7 thermals"] = verdict(worst == 0, (
        f"worst thermal status {worst}, battery {start}% to {last.get('batteryPercent')}% in {seconds / 60:.0f} min"
        f"{' (on a charger for some of it, so the drain means nothing)' if plugged else ''}"))
    return out


def markdown(device, runs):
    lines = ["# Object-audio spike: headset run", "", f"{device}", ""]
    for name, records in runs:
        lines += [f"## {name}", "", "| Criterion | Verdict | Figures |", "|---|---|---|"]
        lines += [f"| {key} | {v} | {detail} |" for key, (v, detail) in evaluate(records).items()]
        errors = [r["reason"] for r in records if r["type"] == "error"]
        if errors:
            lines += ["", "Errors: " + "; ".join(errors)]
        lines.append("")
    lines += ["## Needs a person", "",
              "- 5: a camera and microphone on the headset, against the logged offsets.",
              "- 6: turn the head and recentre; the sound stays with the screen, without zipper noise.",
              "- 8: front/back and height against the Vision Pro on the same clip.", ""]
    return "\n".join(lines)


class Adb:
    def __init__(self, serial):
        self.base = [str(Path.home() / "Library/Android/sdk/platform-tools/adb"), "-s", serial]

    def __call__(self, *args, check=True):
        run = subprocess.run(self.base + list(args), capture_output=True, text=True, timeout=600)
        if check and run.returncode:
            sys.exit(f"adb {' '.join(args[:3])} failed: {run.stderr.strip() or run.stdout.strip()}")
        return run.stdout

    def records(self, run):
        text = self("exec-out", "run-as", APP, "cat", f"files/objaudio/{run}.jsonl", check=False)
        out = []
        for line in text.splitlines():
            try:
                out.append(json.loads(line))
            except ValueError:
                pass
        return out


def one_run(adb, name, minutes, extras, unplugged):
    adb("reverse", "tcp:8097", "tcp:8097")
    with tempfile.TemporaryDirectory() as temp:
        fixture = Path(temp) / "objaudio-launch.json"
        fixture.write_text(json.dumps(FIXTURE))
        adb("push", str(fixture), "/data/local/tmp/objaudio-launch.json")
    adb("shell", "run-as", APP, "mkdir", "-p", "files/objaudio")
    adb("shell", "run-as", APP, "cp", "/data/local/tmp/objaudio-launch.json", "files/objaudio-launch.json")
    adb("shell", "rm", "-f", "/data/local/tmp/objaudio-launch.json")
    adb("shell", "run-as", APP, "rm", "-f", f"files/objaudio/{name}.jsonl")
    command = ["shell", "am", "start", "-W", "-n", ACTIVITY, "--es", "run", name, "--ef", "minutes", str(minutes)]
    for key, value in extras.items():
        command += ["--es" if isinstance(value, str) else "--ei", key, str(value)]
    adb(*command)
    print(f"{name}: started, {minutes} min")
    # Loading downloads about 1 GB of video the first time.
    deadline = time.time() + minutes * 60 + 900
    told = False
    records = []
    while time.time() < deadline:
        time.sleep(20)
        latest = adb.records(name)
        records = latest or records
        types = {r["type"] for r in records}
        if unplugged and "loaded" in types and not told:
            print(f"{name}: playing. Unplug USB now; plug it back in after {minutes:.0f} minutes.")
            told = True
        if types & {"summary", "error"}:
            return records
        if not latest and records:
            continue  # unplugged
        samples = [r for r in records if r["type"] == "sample"]
        if samples:
            s = samples[-1]
            print(f"{name}: p99 {s['cbP99Us']} us, xruns {s['xruns']}, dropped {s.get('droppedFrames')}, "
                  f"A/V {s['avOffset'].get('meanMs', 0):.0f} ms, thermal {s['thermalStatus']}")
    print(f"{name}: timed out")
    return records


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("-s", "--serial", required=True)
    parser.add_argument("--minutes", type=float, default=FULL_MINUTES, help="length of the main run (PASS needs 30)")
    parser.add_argument("--sources", type=int, help="main run's binaural sources (default: 64 Quest 3, 32 Quest 2)")
    parser.add_argument("--gpu-ms", type=int, default=25, help="GPU time per pass, 24 passes a second (0: none)")
    parser.add_argument("--only-main", action="store_true", help="skip the 128-source and Opus runs")
    parser.add_argument("--unplugged", action="store_true", help="pull USB during the main run, for battery drain")
    parser.add_argument("--keep-awake", action="store_true", help="turn the proximity sensor off for the run")
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()

    adb = Adb(args.serial)
    model = adb("shell", "getprop", "ro.product.model").strip()
    fingerprint = adb("shell", "getprop", "ro.build.fingerprint").strip()
    if not APK.exists():
        sys.exit(f"no APK at {APK}: build :app:assembleDebug first")
    if subprocess.run(["curl", "-fsS", "-m", "5", "-o", "/dev/null", "http://127.0.0.1:8097/health"]).returncode:
        sys.exit("the dev Jellyfin is not up: scripts/dev-jellyfin.sh up")
    sources = args.sources or (32 if model == "Quest 2" else 64)
    out = args.out or QUEST / "build/objaudio-reports" / f"{datetime.now():%Y%m%d-%H%M%S}-{model.replace(' ', '')}"
    out.mkdir(parents=True, exist_ok=True)
    adb("install", "-r", str(APK))

    plan = [(f"main-{sources}-flac", args.minutes, {"sources": sources, "codec": "flac", "gpuMs": args.gpu_ms})]
    if not args.only_main:
        short = min(5, args.minutes)
        plan += [("recorded-128-flac", short, {"sources": 128, "codec": "flac", "gpuMs": args.gpu_ms}),
                 (f"recorded-{sources}-opus", short, {"sources": sources, "codec": "opus", "gpuMs": args.gpu_ms})]
    runs = []
    device = f"{model}, {fingerprint}, {datetime.now():%Y-%m-%d %H:%M}"
    try:
        if args.keep_awake:
            adb("shell", "am", "broadcast", "-a", "com.oculus.vrpowermanager.prox_close")
        for index, (name, minutes, extras) in enumerate(plan):
            records = one_run(adb, name, minutes, extras, args.unplugged and index == 0)
            runs.append((name, records))
            (out / f"{name}.jsonl").write_text("".join(json.dumps(r) + "\n" for r in records))
            (out / "report.md").write_text(markdown(device, runs))
            time.sleep(30 if index + 1 < len(plan) else 0)
    finally:
        if args.keep_awake:
            adb("shell", "am", "broadcast", "-a", "com.oculus.vrpowermanager.automation_disable", check=False)
    print((out / "report.md").read_text())
    print(f"report: {out / 'report.md'}")


if __name__ == "__main__":
    main()
