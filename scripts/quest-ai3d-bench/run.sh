#!/usr/bin/env bash
# One command: build the AI 3D video-chain benchmark, run it on a connected Quest, print tables and
# remove it. It measures decode to texture, depth inference (LiteRT GPU, Depth Anything V2 Small) and
# the app's depth warp to two eyes, paced like a video player. See the header of report.py for the
# columns and docs/plans/quest-ai-3d.md for results.
#
#   scripts/quest-ai3d-bench/run.sh [--serial S] [--phases infer,decode,matrix,sustain] [--quick]
#       [--res 720p,1080p,1440p,2160p] [--fps 24,30,60] [--depth 280x154,392x224,518x294] [--every 1,2]
#       [--seconds N] [--lead MS] [--sustain RES:FPS:EVERY:DEPTH:MINUTES[:PRIORITY[:EYE[:LEAD_MS]]]]... [--keep]
#       [--force] [--dump]
#
# Nothing is installed unless a Quest is connected (with two, pass --serial). No system setting
# changes. Every run records whether the headset was mounted and awake. --quick is a five minute
# pass; the full run takes about an hour and a half. Refuses to start while a non-system app is in
# the foreground (someone is using the headset) unless --force.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
out="$repo/build/quest-ai3d-bench"
pkg=com.illixion.convolution.quest.ai3dbench
serial="${QUEST_SERIAL:-}"
phases=infer,decode,matrix,sustain
resolutions=720p,1080p,1440p,2160p; rates=24,30,60; depths=280x154,392x224,518x294; everies=1,2
seconds=12; lead=100; keep=0; force=0; quick=0; dump=0; sustains=()
while [ $# -gt 0 ]; do
  case "$1" in
    --serial) serial="$2"; shift 2 ;;
    --phases) phases="$2"; shift 2 ;;
    --res) resolutions="$2"; shift 2 ;;
    --fps) rates="$2"; shift 2 ;;
    --depth) depths="$2"; shift 2 ;;
    --every) everies="$2"; shift 2 ;;
    --seconds) seconds="$2"; shift 2 ;;
    --lead) lead="$2"; shift 2 ;;
    --sustain) sustains+=("$2"); shift 2 ;;
    --keep) keep=1; shift ;;
    --force) force=1; shift ;;
    --dump) dump=1; shift ;;
    --quick) quick=1; shift ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
done
if [ "$quick" = 1 ]; then
  resolutions=1080p; rates=24,60; depths=392x224; seconds=8
  [ ${#sustains[@]} -gt 0 ] || sustains=("1080p:30:2:392x224:2")
fi
[ ${#sustains[@]} -gt 0 ] || sustains=("1080p:30:2:392x224:30" "2160p:24:2:392x224:10" "1080p:24:1:280x154:10:low:source:50")
has() { case ",$phases," in *",$1,"*) return 0 ;; *) return 1 ;; esac; }

export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
adb="$ANDROID_HOME/platform-tools/adb"; [ -x "$adb" ] || adb=adb
quests=()
for candidate in $("$adb" devices | awk 'NR>1 && $2=="device" && $1 !~ /^emulator-/ {print $1}'); do
  case "$("$adb" -s "$candidate" shell getprop ro.product.model </dev/null)" in Quest*) quests+=("$candidate") ;; esac
done
if [ -z "$serial" ]; then
  [ ${#quests[@]} -le 1 ] || { echo "several Quests connected (${quests[*]}); pass --serial" >&2; exit 2; }
  serial="${quests[0]:-}"
fi
[ -n "$serial" ] || { echo "no Quest connected (adb devices); nothing installed" >&2; exit 1; }
q() { "$adb" -s "$serial" "$@"; }
model="$(q shell getprop ro.product.model </dev/null | tr -d '\r')"
case "$model" in Quest*) ;; *) echo "$serial is '$model', not a Quest" >&2; exit 1 ;; esac
mounted() { q shell 'dumpsys vrpowermanager | grep "^State:"' </dev/null | tr -d '\r' | awk '{print $2}'; }
foreground() { q shell 'dumpsys activity activities | grep topResumedActivity' </dev/null | tr -d '\r' \
  | grep -oE ' [a-zA-Z0-9_.]+/' | tr -d ' /' | grep -vE '^com\.(oculus|meta|facebook)\.|^android$|^com\.android\.' | grep -v "^$pkg$" || true; }
others="$(foreground | sort -u | tr '\n' ' ')"
if [ -n "$others" ] && [ "$force" = 0 ]; then
  echo "another app is in the foreground ($others): the headset may be in use. Pass --force to run anyway." >&2; exit 1
fi
echo "headset: $model $serial  state=$(mounted)"

"$here/make-inputs.sh"
# Build. DepthWarpPass.kt, its shaders and the copy shader come from the app, so the bench draws what ships.
project="$out/project"
mkdir -p "$out/results"
rsync -a --delete --exclude build --exclude .gradle "$here/android/" "$project/"
src="$repo/Quest/app/src/main"
mkdir -p "$project/app/src/main/java/com/illixion/convolution" "$project/app/src/main/assets/smooth-motion"
cp "$src/java/com/illixion/convolution/DepthWarpPass.kt" "$project/app/src/main/java/com/illixion/convolution/"
cp "$src/assets/smooth-motion/depth_warp.vert" "$src/assets/smooth-motion/depth_warp.frag" \
   "$src/assets/smooth-motion/copy_oes.frag" "$src/assets/smooth-motion/fullscreen.vert" "$project/app/src/main/assets/smooth-motion/"
if [ -z "${JAVA_HOME:-}" ]; then JAVA_HOME="$(/usr/libexec/java_home -v 21)"; export JAVA_HOME; fi
nice -n 10 "$repo/Quest/gradlew" -q -p "$project" :app:assembleDebug
apk="$project/app/build/outputs/apk/debug/app-debug.apk"

cleanup() {
  q shell rm -rf /data/local/tmp/ai3dbench </dev/null >/dev/null 2>&1 || true
  [ "$keep" = 1 ] || { q uninstall "$pkg" </dev/null >/dev/null 2>&1 && echo "removed $pkg"; } || true
}
trap cleanup EXIT
q install -r "$apk" </dev/null >/dev/null
q shell "run-as $pkg mkdir -p files/data files/clips files/results; mkdir -p /data/local/tmp/ai3dbench" </dev/null
push() { # local-file remote-path-in-files
  local size have
  size="$(stat -f %z "$1")"
  have="$(q shell "run-as $pkg stat -c %s files/$2 2>/dev/null" </dev/null | tr -d '\r' || true)"
  [ "$have" = "$size" ] && return
  q push "$1" /data/local/tmp/ai3dbench/push </dev/null >/dev/null
  q shell "run-as $pkg cp /data/local/tmp/ai3dbench/push files/$2; rm -f /data/local/tmp/ai3dbench/push" </dev/null
  have="$(q shell "run-as $pkg stat -c %s files/$2" </dev/null | tr -d '\r')"
  [ "$have" = "$size" ] || { echo "push of $2 failed ($have of $size bytes)" >&2; exit 1; }
}
IFS=, read -ra res_list <<<"$resolutions"; IFS=, read -ra fps_list <<<"$rates"
IFS=, read -ra depth_list <<<"$depths"; IFS=, read -ra every_list <<<"$everies"
need_sizes="${depth_list[*]}"; need_clips=""
for r in "${res_list[@]}"; do for f in "${fps_list[@]}"; do need_clips="$need_clips ${r}_$f"; done; done
if has infer; then need_sizes="$need_sizes 280x154 392x224 518x294 686x518"; fi
if has sustain; then
  for s in "${sustains[@]}"; do IFS=: read -r sres sfps severy sdepth _ <<<"$s"
    need_clips="$need_clips ${sres}_$sfps"; [ "$sdepth" = none ] || need_sizes="$need_sizes $sdepth"; done
fi
echo "copying inputs to the headset"
for s in $(printf '%s\n' $need_sizes | grep x | sort -u); do
  push "$out/data/dav2s_$s.tflite" "data/dav2s_$s.tflite"
  push "$out/data/$s.in.f32" "data/$s.in.f32"
  push "$out/data/$s.ref.f32" "data/$s.ref.f32"
done
for c in $(printf '%s\n' $need_clips | sort -u); do push "$out/clips/$c.mp4" "clips/$c.mp4"; done

stamp="$(date +%Y%m%d-%H%M%S)"
results="$out/results/$stamp.jsonl"; notes="$out/results/$stamp.notes.jsonl"; log="$out/results/$stamp.log"
: >"$results"; : >"$notes"
n=0
sample() { # one line of GPU clock, GPU load, SoC temperature and mount state
  q shell 'echo "$(cat /sys/class/kgsl/kgsl-3d0/gpuclk 2>/dev/null) $(cat /sys/class/kgsl/kgsl-3d0/gpu_busy_percentage 2>/dev/null | tr -d " %") $(dumpsys thermalservice 2>/dev/null | sed -n "/Current temperatures from HAL/,/cooling/p" | grep soc-usr | awk "NR==1" | sed "s/.*mValue=\\([0-9.]*\\).*/\\1/") $(dumpsys vrpowermanager 2>/dev/null | grep "^State:" | awk "NR==1" | sed "s/State: //")"' </dev/null | tr -d '\r'
}
run_one() { # tag limit-seconds key=value...
  local tag="$1" limit="$2"; shift 2
  n=$((n + 1))
  local id="$stamp-$n" extras="" pair since waited=0 rows="" pid line clock busy temp state
  for pair in "$@"; do extras="$extras --es ${pair%%=*} ${pair#*=}"; done
  [ "$dump" = 1 ] && case "$*" in *phase=chain*) extras="$extras --es dump true" ;; esac
  printf '{"run":"%s","tag":"%s","args":"%s"}\n' "$id" "$tag" "$*" >>"$notes"
  echo "[$n] $tag: $*"
  q shell am force-stop "$pkg" </dev/null
  since="$(q shell date '+%m-%d\ %H:%M:%S.000' </dev/null | tr -d '\r')"
  q shell "am start -W -n $pkg/.MainActivity --es run $id$extras" </dev/null >/dev/null
  local every=3
  [ "$limit" -le 180 ] || every=10
  while :; do
    sleep "$every"; waited=$((waited + every))
    line="$(sample || true)"
    read -r clock busy temp state <<<"$line" || true
    printf '{"run":"%s","gpu_mhz":%s,"gpu_busy":%s,"soc_c":%s,"mount":"%s"}\n' "$id" \
      "$(( ${clock:-0} / 1000000 ))" "${busy:-0}" "${temp:-0}" "${state:-?}" >>"$notes"
    rows="$(q shell "run-as $pkg cat files/results/$id.jsonl 2>/dev/null" </dev/null | tr -d '\r' || true)"
    case "$rows" in *'"done":'*) break ;; esac
    pid="$(q shell pidof "$pkg" </dev/null | tr -d '\r' || true)"
    if [ -z "$pid" ]; then echo "  the app process died" | tee -a "$log"; printf '{"run":"%s","kind":"error","error":"process died"}\n' "$id" >>"$results"; break; fi
    if [ "$waited" -ge "$limit" ]; then echo "  timed out after $limit s" | tee -a "$log"; printf '{"run":"%s","kind":"error","error":"timed out"}\n' "$id" >>"$results"; break; fi
  done
  if [ "$dump" = 1 ]; then
    local file
    for file in $(q shell "run-as $pkg ls files/dump 2>/dev/null" </dev/null | tr -d '\r'); do
      mkdir -p "$out/results/dump-$id"
      q exec-out "run-as $pkg cat files/dump/$file" </dev/null >"$out/results/dump-$id/$file"
    done
  fi
  [ -z "$rows" ] || printf '%s\n' "$rows" >>"$results"
  python3 -I "$here/report.py" --line "$results" "$id"
  { echo "--- $id $*"; q logcat -d -T "$since" </dev/null | grep -E "AI3DBench|avc:.*ai3dbench|litert|LiteRt|tflite|FATAL|AndroidRuntime|MediaCodec.*rror" | grep -v '"kind"' | tail -40 || true; } >>"$log"
}
chain() { # tag limit res fps every depth eye [priority lead seconds warmup]
  run_one "$1" "$2" phase=chain "res=$3" "fps=$4" "every=$5" "depth=$6" "eye=$7" "priority=${8:-low}" "lead=${9:-$lead}" "seconds=${10:-$seconds}" "warmup=${11:-3}"
}

if has infer; then
  for priority in low default; do
    run_one infer 300 phase=infer depth=280x154,392x224,518x294,686x518 "priority=$priority"
  done
fi
if has decode; then
  for r in "${res_list[@]}"; do for f in "${fps_list[@]}"; do
    run_one decode 90 phase=decode "res=$r" "fps=$f" seconds=5 warmup=2
  done; done
fi
if has matrix; then
  limit=$((seconds + 75))
  for r in "${res_list[@]}"; do for f in "${fps_list[@]}"; do
    chain matrix "$limit" "$r" "$f" 1 none source
    for d in "${depth_list[@]}"; do for e in "${every_list[@]}"; do
      chain matrix "$limit" "$r" "$f" "$e" "$d" source
    done; done
  done; done
  for r in "${res_list[@]}"; do
    case "$r" in 1440p|2160p) ;; *) continue ;; esac
    for f in "${fps_list[@]}"; do for e in "${every_list[@]}"; do
      chain eyecap "$limit" "$r" "$f" "$e" 392x224 1080
    done; done
  done
fi
if has sustain; then
  for s in "${sustains[@]}"; do
    IFS=: read -r sres sfps severy sdepth smin sprio seye slead <<<"$s"
    secs=$(python3 -c "print(int(float('$smin') * 60))")
    chain sustain $((secs + 90)) "$sres" "$sfps" "$severy" "$sdepth" "${seye:-source}" "${sprio:-low}" "${slead:-$lead}" "$secs" 3
  done
fi
echo
python3 -I "$here/report.py" "$results" "$notes"
echo
echo "results: $results"
echo "notes:   $notes"
echo "log:     $log"
