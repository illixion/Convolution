
"""Run a depth .tflite on LiteRT (CPU or the GPU accelerator) and compare with the
PyTorch reference (transformers Depth-Anything-V2-Small). Usage:
  evaluate.py --weights HF_DIR --inputs IMG... -- MODEL[:kind] ...
kind: nchw-imagenet (default for community), nhwc-01 (Qualcomm AI Hub), nhwc-imagenet.
"""
import argparse, json, sys, time
import numpy as np
from PIL import Image

MEAN = np.array([0.485, 0.456, 0.406], np.float32)
STD = np.array([0.229, 0.224, 0.225], np.float32)

p = argparse.ArgumentParser()
p.add_argument('--weights', required=True)
p.add_argument('--inputs', nargs='+', required=True)
p.add_argument('--accel', default='cpu,gpu')
p.add_argument('models', nargs='+')
args = p.parse_args()

from ai_edge_litert.compiled_model import CompiledModel
from ai_edge_litert.hardware_accelerator import HardwareAccelerator
from ai_edge_litert import interpreter as itp

refs = {}
def reference(h, w, path):
    key = (h, w, path)
    if key not in refs:
        import torch
        from transformers import DepthAnythingForDepthEstimation
        torch.set_num_threads(4)
        if 'model' not in refs:
            refs['model'] = DepthAnythingForDepthEstimation.from_pretrained(args.weights).eval()
        x = load(path, h, w)
        t = torch.from_numpy(((x - MEAN) / STD).transpose(2, 0, 1)[None].copy())
        with torch.no_grad():
            refs[key] = refs['model'](pixel_values=t).predicted_depth[0].numpy()
    return refs[key]

def load(path, h, w):
    img = Image.open(path).convert('RGB').resize((w, h), Image.BICUBIC)
    return np.asarray(img, np.float32) / 255.0

def metrics(a, ref):
    a = a.astype(np.float64).ravel(); r = ref.astype(np.float64).ravel()
    if not np.isfinite(a).all():
        return {'nonfinite': int((~np.isfinite(a)).sum())}
    corr = float(np.corrcoef(a, r)[0, 1]) if a.std() > 0 else 0.0
    A = np.stack([a, np.ones_like(a)], 1)
    s, t = np.linalg.lstsq(A, r, rcond=None)[0]
    err = np.abs(s * a + t - r) / (r.max() - r.min())
    return {'corr': round(corr, 6), 'aligned_mae_pct': round(float(err.mean()) * 100, 3),
            'aligned_p99_pct': round(float(np.percentile(err, 99)) * 100, 3)}

for spec in args.models:
    path, _, kind = spec.partition(':')
    interp = itp.Interpreter(model_path=path)
    shape = list(interp.get_input_details()[0]['shape'])
    nchw = shape[1] == 3
    h, w = (shape[2], shape[3]) if nchw else (shape[1], shape[2])
    kind = kind or ('nchw-imagenet' if nchw else 'nhwc-01')
    out_shape = list(interp.get_output_details()[0]['shape'])
    del interp
    for accel in args.accel.split(','):
        hw = HardwareAccelerator.CPU if accel == 'cpu' else HardwareAccelerator.GPU
        row = {'model': path.split('models/')[-1], 'accel': accel, 'input': f'{w}x{h}'}
        try:
            t0 = time.time()
            model = CompiledModel.from_file(path, hardware_accel=hw)
            row['load_s'] = round(time.time() - t0, 2)
            row['fully_accelerated'] = bool(model.is_fully_accelerated())
            inputs = model.create_input_buffers(0); outputs = model.create_output_buffers(0)
            results = []
            for img in args.inputs:
                x = load(img, h, w)
                if 'imagenet' in kind: x = (x - MEAN) / STD
                if nchw: x = x.transpose(2, 0, 1)
                inputs[0].write(np.ascontiguousarray(x[None], np.float32))
                times = []
                for _ in range(3):
                    t0 = time.time(); model.run_by_index(0, inputs, outputs); times.append(time.time() - t0)
                out = outputs[0].read(int(np.prod(out_shape)), np.float32).reshape(h, w)
                results.append(metrics(out, reference(h, w, img)))
                row.setdefault('ms', []).append(round(min(times) * 1000, 1))
            row['metrics'] = results
        except Exception as e:
            row['error'] = str(e).splitlines()[0][:400]
        print(json.dumps(row), flush=True)
