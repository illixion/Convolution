#!/usr/bin/env bash
# One command: build the depth probe, run it on a connected Quest, print results, remove it.
#   scripts/quest-depth-probe/run.sh [--serial S] [--quick] [--sustain-only] [--convert-only] [--minutes N] [--keep]
#       [--sustain MODEL:FPS:PRIORITY:LOAD[:MINUTES[:WARPHZ]]]...
# FPS 0 = flat out; LOAD true = draw the stereo warp at 72 Hz beside inference.
# The default phases answer: warp alone, depth paced at 30 fps beside it, flat out beside it,
# and pre-processing throughput with no warp. --convert-only (about a minute) builds the models on
# the headset from the official weights and runs their self-test; the full run does that too.
# Nothing is installed unless a Quest is connected. The headset should be awake (worn) for
# representative numbers; every result line records whether it was. No system setting changes.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
out="$repo/build/quest-ai3d"
pkg=com.illixion.convolution.quest.depthprobe
serial="${QUEST_SERIAL:-}"; minutes=5; quick=0; keep=0; only=0; convert_only=0; sustains=()
while [ $# -gt 0 ]; do
  case "$1" in
    --serial) serial="$2"; shift 2 ;;
    --quick) quick=1; shift ;;
    --minutes) minutes="$2"; shift 2 ;;
    --keep) keep=1; shift ;;
    --sustain-only) only=1; shift ;;
    --convert-only) convert_only=1; shift ;;
    --sustain) sustains+=("$2"); shift 2 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
done
[ ${#sustains[@]} -gt 0 ] || sustains=("ours_392x224:0.1:low:true:1.5" "ours_392x224:30:low:true" "ours_392x224:0:default:true:2" \
  "ours_392x224:24:low:true:3:24" "ours_518x294:12:low:true:3:24" "ours_518x294:0:low:false")

export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
adb="$ANDROID_HOME/platform-tools/adb"; [ -x "$adb" ] || adb=adb
if [ -z "$serial" ]; then
  for candidate in $("$adb" devices | awk 'NR>1 && $2=="device" && $1 !~ /^emulator-/ {print $1}'); do
    case "$("$adb" -s "$candidate" shell getprop ro.product.model)" in Quest*) serial="$candidate" ;; esac
  done
fi
[ -n "$serial" ] || { echo "no Quest connected (adb devices); nothing installed" >&2; exit 1; }
q() { "$adb" -s "$serial" "$@"; }
model="$(q shell getprop ro.product.model | tr -d '\r')"
case "$model" in Quest*) ;; *) echo "$serial is '$model', not a Quest" >&2; exit 1 ;; esac
state() { q shell 'dumpsys vrpowermanager | grep "^State:"; dumpsys power | grep "mWakefulness="' | tr -d '\r' | tr '\n' ' '; }
echo "headset: $model $serial  $(state)"

weights="$out/models/hf-dav2-small/model.safetensors"
unfolded="$out/models/ours/dav2s_392x224_unfolded.tflite"
[ -f "$out/probe-data/manifest.json" ] && [ -f "$weights" ] && [ -f "$unfolded" ] || "$here/convert/make.sh"

# Build (the warp shaders come from the app, so the load matches what it draws).
mkdir -p "$out/probe" "$out/results"
rsync -a --delete --exclude build --exclude .gradle "$here/android/" "$out/probe/"
mkdir -p "$out/probe/app/src/main/assets"
cp "$repo/Quest/app/src/main/assets/smooth-motion/depth_warp.vert" \
   "$repo/Quest/app/src/main/assets/smooth-motion/depth_warp.frag" "$out/probe/app/src/main/assets/"
mkdir -p "$out/probe/app/src/main/java/com/illixion/convolution/quest/depth" "$out/probe/app/src/main/assets/skeletons"
depth="$repo/Quest/depth/src/main"   # the app's converter and skeletons, so the probe checks what ships
cp "$depth/java/com/illixion/convolution/quest/depth/DepthModelBuilder.java" "$out/probe/app/src/main/java/com/illixion/convolution/quest/depth/"
cp "$depth/assets/depth-skeletons/"*.skel "$out/probe/app/src/main/assets/skeletons/"
if [ -z "${JAVA_HOME:-}" ]; then JAVA_HOME="$(/usr/libexec/java_home -v 21)"; export JAVA_HOME; fi
nice -n 10 "$repo/Quest/gradlew" -q -p "$out/probe" :app:assembleDebug
apk="$out/probe/app/build/outputs/apk/debug/app-debug.apk"

cleanup() {
  q shell rm -rf /data/local/tmp/ai3d-probe >/dev/null 2>&1 || true
  if [ "$keep" = 0 ]; then q uninstall "$pkg" >/dev/null 2>&1 && echo "removed $pkg" || true; fi
}
trap cleanup EXIT
q install -r "$apk" >/dev/null
q shell mkdir -p /data/local/tmp/ai3d-probe
[ "$convert_only" = 1 ] || q push "$out/probe-data/." /data/local/tmp/ai3d-probe/ >/dev/null
if [ "$only" = 0 ]; then q push "$weights" "$unfolded" /data/local/tmp/ai3d-probe/ >/dev/null; fi
q shell "run-as $pkg sh -c 'mkdir -p files/data && cp /data/local/tmp/ai3d-probe/* files/data/'"
q shell rm -rf /data/local/tmp/ai3d-probe

stamp="$(date +%Y%m%d-%H%M%S)"
results="$out/results/$stamp.jsonl"
log="$out/results/$stamp.log"
phase=0
run_phase() {  # run_phase TIMEOUT_SECONDS key value...
  local limit="$1"; shift
  phase=$((phase + 1))
  local id="$stamp-$phase" extras="" since
  while [ $# -gt 0 ]; do extras="$extras --es $1 $2"; shift 2; done
  echo "--- phase $phase:$extras   [$(state)]"
  echo "--- phase $phase:$extras [$(state)]" >>"$log"
  q shell am force-stop "$pkg"
  since="$(q shell date '+%m-%d\ %H:%M:%S.000' | tr -d '\r')"
  q shell "am start -W -n $pkg/.MainActivity --es run $id$extras" >/dev/null
  local waited=0 pid="" lines=""
  while :; do
    sleep 5; waited=$((waited + 5))
    lines="$(q shell "run-as $pkg cat files/results.jsonl 2>/dev/null" | tr -d '\r' | grep -F "\"run\":\"$id\"" || true)"
    case "$lines" in *'"done":'*) break ;; esac
    pid="$(q shell pidof "$pkg" | tr -d '\r' || true)"
    if [ -z "$pid" ]; then echo "probe process died" | tee -a "$log"; break; fi
    if [ "$waited" -ge "$limit" ]; then echo "phase timed out after $limit s" | tee -a "$log"; break; fi
  done
  printf '%s\n' "$lines" >>"$results"
  printf '%s\n' "$lines" >"$out/results/.phase"
  python3 -I "$here/summarize.py" "$out/results/.phase"
  { q logcat -d -T "$since" | grep -E "AI3DProbe|avc:.*depthprobe|litert|LiteRt|tflite|adsprpc|FATAL|AndroidRuntime" | grep -v "AI3DProbe" || true; } >>"$log"
}

if [ "$only" = 0 ]; then
  run_phase 300 plan convert
fi
if [ "$only" = 0 ] && [ "$convert_only" = 0 ]; then
  run_phase 60 plan npu
  run_phase 600 plan bench accel gpu runs 20
fi
if [ "$quick" = 0 ] && [ "$convert_only" = 0 ]; then
  if [ "$only" = 0 ]; then
    run_phase 600 plan bench accel gpu precision fp32 models ours_518x294
    run_phase 900 plan bench accel cpu runs 3 models ours_392x224,ours_518x294,ours_686x518
  fi
  for s in "${sustains[@]}"; do
    IFS=: read -r smodel sfps sprio sload smin shz <<<"$s"
    smin="${smin:-$minutes}"
    run_phase $(( ${smin%.*} * 60 + 180 )) plan sustain models "$smodel" fps "$sfps" priority "$sprio" load "$sload" minutes "$smin" warphz "${shz:-72}"
  done
fi
rm -f -- "$out/results/.phase"
echo "results: $results"
echo "log:     $log"
