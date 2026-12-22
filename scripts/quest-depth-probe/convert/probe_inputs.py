
"""Writes each probe model's input tensor and PyTorch reference output as raw float32,
plus manifest.json. Usage: probe_inputs.py --weights HF_DIR --image IMG --out DIR NAME=MODEL:kind ..."""
import argparse, json, os, shutil
import numpy as np
from PIL import Image

MEAN = np.array([0.485, 0.456, 0.406], np.float32); STD = np.array([0.229, 0.224, 0.225], np.float32)
p = argparse.ArgumentParser()
p.add_argument('--weights', required=True); p.add_argument('--image', required=True); p.add_argument('--out', required=True)
p.add_argument('models', nargs='+')
a = p.parse_args()

import torch
from transformers import DepthAnythingForDepthEstimation
from ai_edge_litert import interpreter as itp
torch.set_num_threads(4)
ref_model = DepthAnythingForDepthEstimation.from_pretrained(a.weights).eval()
os.makedirs(a.out, exist_ok=True)
manifest = []
for spec in a.models:
    name, rest = spec.split('=', 1)
    path, _, kind = rest.partition(':')
    interp = itp.Interpreter(model_path=path)
    shape = [int(v) for v in interp.get_input_details()[0]['shape']]
    nchw = shape[1] == 3
    h, w = (shape[2], shape[3]) if nchw else (shape[1], shape[2])
    rgb = np.asarray(Image.open(a.image).convert('RGB').resize((w, h), Image.BICUBIC), np.float32) / 255.0
    x = (rgb - MEAN) / STD if 'imagenet' in kind else rgb
    if nchw: x = x.transpose(2, 0, 1)
    np.ascontiguousarray(x, np.float32).tofile(os.path.join(a.out, name + '.in.f32'))
    t = torch.from_numpy(((rgb - MEAN) / STD).transpose(2, 0, 1)[None].copy())
    with torch.no_grad():
        ref = ref_model(pixel_values=t).predicted_depth[0].numpy()
    ref.astype(np.float32).tofile(os.path.join(a.out, name + '.ref.f32'))
    shutil.copyfile(path, os.path.join(a.out, name + '.tflite'))
    manifest.append({'name': name, 'width': w, 'height': h, 'layout': kind})
    print(name, w, h, kind, flush=True)
json.dump(manifest, open(os.path.join(a.out, 'manifest.json'), 'w'), indent=1)
