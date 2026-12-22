#!/usr/bin/env bash
# Builds the probe's models and reference data under build/quest-ai3d (git-ignored).
# Downloads: Depth-Anything-V2-Small weights (Apache-2.0, Hugging Face, ~99 MB), the
# litert-community export of the same model (~99 MB), one COCO val2017 test image.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../../.." && pwd)"
out="$repo/build/quest-ai3d"
venv="$out/convert/venv"
models="$out/models"
mkdir -p "$out/convert" "$out/inputs" "$models" "$out/results"

[ -x "$venv/bin/python" ] || uv venv --python 3.12 "$venv"
uv pip install --python "$venv/bin/python" -q -r "$here/requirements.txt"
py() { nice -n 10 "$venv/bin/python" -I "$@"; }

check() { echo "$2  $1" | shasum -a 256 -c - >/dev/null || { echo "checksum mismatch: $1" >&2; exit 1; }; }
"$venv/bin/hf" download depth-anything/Depth-Anything-V2-Small-hf --revision 5426e4f0f36572d16453bbda7a8389317b1bef99 \
  config.json preprocessor_config.json model.safetensors --local-dir "$models/hf-dav2-small" >/dev/null
check "$models/hf-dav2-small/model.safetensors" 3152477ce0d8d6978d76b995120de97cb5b928701fd0f817769f59e249a16b70
"$venv/bin/hf" download litert-community/depth-anything-v2-small --revision 3bcf9458f0491af76e60346ab3cd2d2cd4bbc566 \
  tflite/depth_anything_v2_small.tflite --local-dir "$models/community-hf" >/dev/null
community="$models/community-hf/tflite/depth_anything_v2_small.tflite"
check "$community" 651415f1774e02d06de946eccf2e6dbbc5f499a9e932d9de7ada3d59637d2e8e
image="$out/inputs/coco_000000039769.jpg"
[ -f "$image" ] || curl -fsSL -o "$image" http://images.cocodataset.org/val2017/000000039769.jpg

py "$here/export.py" --weights "$models/hf-dav2-small" --out "$models/ours" 392x224 518x294 686x518 518x686
py "$here/export.py" --weights "$models/hf-dav2-small" --out "$models/ours" --keep-layerscale 392x224
ours="$models/ours"
# The on-device conversion (Quest/depth: DepthModelBuilder and its skeletons). After a change to
# export.py the skeletons are stale and this fails: remake them with make_skeletons.py on the four
# sizes above, --out Quest/depth/src/main/assets/depth-skeletons.
if [ -z "${JAVA_HOME:-}" ]; then JAVA_HOME="$(/usr/libexec/java_home -v 21)"; export JAVA_HOME; fi
py "$here/hosttest.py" --java "$JAVA_HOME/bin/java" --weights "$models/hf-dav2-small" --models "$ours" \
  --out "$models/built" 2>/dev/null | tee "$out/results/mac-convert.log"
# Mac check: LiteRT CPU and GPU (Metal) against PyTorch. A wrong GPU output shows here.
py "$here/evaluate.py" --weights "$models/hf-dav2-small" --inputs "$image" -- \
  "$ours/dav2s_392x224.tflite:nhwc-01" "$ours/dav2s_518x294.tflite:nhwc-01" \
  "$ours/dav2s_686x518.tflite:nhwc-01" "$ours/dav2s_518x686.tflite:nhwc-01" "$community:nchw-imagenet" \
  2>/dev/null | grep '^{' | tee "$out/results/mac-eval.jsonl"
rm -rf -- "$out/probe-data"
py "$here/probe_inputs.py" --weights "$models/hf-dav2-small" --image "$image" --out "$out/probe-data" \
  "ours_392x224=$ours/dav2s_392x224.tflite:nhwc-01" "ours_518x294=$ours/dav2s_518x294.tflite:nhwc-01" \
  "ours_686x518=$ours/dav2s_686x518.tflite:nhwc-01" "community_686x518=$community:nchw-imagenet"
echo "probe data: $out/probe-data"
