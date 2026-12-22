#!/usr/bin/env bash
# Test clips, depth models and reference data for the bench, all under build/quest-ai3d-bench
# (git-ignored). Clips are synthetic (ffmpeg's testsrc2 with noise), HEVC 8-bit at streaming bitrates.
# The models are exported from Depth-Anything-V2-Small (Apache-2.0) by quest-depth-probe's export.py;
# its weights come from the Hugging Face cache when there, else are downloaded (~99 MB).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
probe="$repo/scripts/quest-depth-probe/convert"
out="$repo/build/quest-ai3d-bench"
sizes="${SIZES:-280x154 392x224 518x294 686x518}"
revision=5426e4f0f36572d16453bbda7a8389317b1bef99
sha=3152477ce0d8d6978d76b995120de97cb5b928701fd0f817769f59e249a16b70
mkdir -p "$out/clips" "$out/models/hf" "$out/data" "$out/inputs" "$out/convert"

venv="$out/convert/venv"
[ -x "$venv/bin/python" ] || uv venv --python 3.12 "$venv"
uv pip install --python "$venv/bin/python" -q -r "$probe/requirements.txt"
py() { nice -n 10 "$venv/bin/python" -I "$@"; }

weights="$out/models/hf/model.safetensors"
if [ ! -f "$weights" ]; then
  cached="$HOME/.cache/huggingface/hub/models--depth-anything--Depth-Anything-V2-Small-hf/snapshots/$revision"
  if [ -f "$cached/model.safetensors" ]; then
    cp -L "$cached/config.json" "$cached/model.safetensors" "$out/models/hf/"
  else
    "$venv/bin/hf" download depth-anything/Depth-Anything-V2-Small-hf --revision "$revision" \
      config.json model.safetensors --local-dir "$out/models/hf" >/dev/null
  fi
fi
echo "$sha  $weights" | shasum -a 256 -c - >/dev/null

missing=()
for size in $sizes; do [ -f "$out/models/dav2s_$size.tflite" ] || missing+=("$size"); done
[ ${#missing[@]} -eq 0 ] || py "$probe/export.py" --weights "$out/models/hf" --out "$out/models" "${missing[@]}"

for size in $sizes; do
  [ -f "$out/data/$size.ref.f32" ] && [ -f "$out/data/dav2s_$size.tflite" ] && continue
  image="$out/inputs/scene_$size.png"
  py -B -c 'import sys; sys.path.insert(0, sys.argv[1]); from common import test_image; from PIL import Image
w, h = map(int, sys.argv[2].split("x")); Image.fromarray(test_image(w, h)).save(sys.argv[3])' "$probe" "$size" "$image"
  py "$probe/probe_inputs.py" --weights "$out/models/hf" --image "$image" --out "$out/data" "$size=$out/models/dav2s_$size.tflite:nhwc-01" >/dev/null
  mv -f "$out/data/$size.tflite" "$out/data/dav2s_$size.tflite"
done

clip() { # name width height megabits fps
  local file="$out/clips/$1_$5.mp4"
  [ -f "$file" ] && return
  nice -n 10 ffmpeg -nostdin -hide_banner -loglevel error -y \
    -f lavfi -i "testsrc2=size=$2x$3:rate=$5" -t 10 -vf "noise=alls=12:allf=t+u,format=yuv420p" \
    -c:v hevc_videotoolbox -profile:v main -b:v "$4M" -g "$(($5 * 2))" -tag:v hvc1 -movflags +faststart "$file.part.mp4"
  mv -f "$file.part.mp4" "$file"
}
for fps in ${CLIP_FPS:-24 30 60}; do
  boost=1; [ "$fps" = 60 ] && boost=14
  rate() { if [ "$boost" = 1 ]; then echo "$1"; else echo $(($1 * 14 / 10)); fi; }
  clip 720p 1280 720 "$(rate 8)" "$fps"
  clip 1080p 1920 1080 "$(rate 12)" "$fps"
  clip 1440p 2560 1440 "$(rate 20)" "$fps"
  clip 2160p 3840 2160 "$(rate 40)" "$fps"
done
echo "inputs: $out/clips, $out/data"
