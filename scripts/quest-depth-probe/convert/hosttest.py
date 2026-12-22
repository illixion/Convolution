
"""Host check of the on-device conversion (Quest/depth's DepthModelBuilder.java): each skeleton plus the
official weights must give the exporter's file byte for byte, a model that agrees with PyTorch and
passes its self-test; damaged inputs must be refused; a miscomputed model must fail the self-test.
Usage: hosttest.py --java JAVA --weights HF_DIR --models OURS_DIR --out DIR"""
import argparse, os, subprocess, sys
here = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True
sys.path.insert(0, here)   # this folder only; -I leaves it out
from common import test_image, block_means
p = argparse.ArgumentParser()
for name in ('java', 'weights', 'models', 'out'): p.add_argument('--' + name, required=True)
a = p.parse_args()

import numpy as np
import torch
from ai_edge_litert.compiled_model import CompiledModel
from ai_edge_litert.options import Options
from ai_edge_litert.hardware_accelerator import HardwareAccelerator
from transformers import DepthAnythingForDepthEstimation
torch.set_num_threads(4)
reference = DepthAnythingForDepthEstimation.from_pretrained(a.weights).eval()
depth_module = os.path.join(here, '..', '..', '..', 'Quest', 'depth', 'src', 'main')
builder = os.path.join(depth_module, 'java', 'com', 'illixion', 'convolution', 'quest', 'depth', 'DepthModelBuilder.java')
skeletons = os.path.join(depth_module, 'assets', 'depth-skeletons')
weights = os.path.join(a.weights, 'model.safetensors')
os.makedirs(a.out, exist_ok=True)
mean, std = np.array([0.485, 0.456, 0.406], np.float32), np.array([0.229, 0.224, 0.225], np.float32)
failures = []

def check(ok, what):
    if not ok: failures.append(what); print('  FAILED:', what)

def golden_of(skeleton):
    return np.array(next(l for l in open(skeleton, 'rb') if l.startswith(b'golden ')).split()[1:], float)

def build(*args):
    return subprocess.run([a.java, builder, *args], capture_output=True, text=True)

def depth(model, x, accelerator):
    m = CompiledModel.from_file(model, options=Options(hardware_accelerators=accelerator))
    ins, outs = m.create_input_buffers(0), m.create_output_buffers(0)
    ins[0].write(x); m.run_by_index(0, ins, outs)
    return np.asarray(outs[0].read(x.shape[1] * x.shape[2], np.float32)).reshape(x.shape[1], x.shape[2])

both = (('cpu', HardwareAccelerator.CPU), ('gpu', HardwareAccelerator.GPU))
for file in sorted(os.listdir(skeletons)):
    name = file[:-5]
    width, height = map(int, name.split('_')[1].split('x'))
    skeleton = os.path.join(skeletons, file)
    built, image = os.path.join(a.out, name + '.tflite'), os.path.join(a.out, name + '.rgb')
    r = build(skeleton, weights, built, image)
    check(r.returncode == 0, f'{name}: build failed: {r.stderr.strip()[-200:]}')
    if r.returncode: continue
    print(r.stdout.strip())
    check(open(built, 'rb').read() == open(os.path.join(a.models, name + '.tflite'), 'rb').read(), name + ': differs from the exporter')
    pixels = np.frombuffer(open(image, 'rb').read(), np.uint8).reshape(height, width, 3)
    check(np.array_equal(pixels, test_image(width, height)), name + ': Java and Python test pictures differ')
    x = (pixels.astype(np.float32) / 255.0)[None]
    golden = golden_of(skeleton)
    with torch.no_grad():
        want = reference(pixel_values=torch.from_numpy((x[0] - mean) / std).permute(2, 0, 1)[None].contiguous()).predicted_depth[0].numpy()
    for label, accelerator in both:
        got = depth(built, x, accelerator)
        score = np.corrcoef(block_means(got, width, height), golden)[0, 1]
        full = np.corrcoef(got.ravel(), want.ravel())[0, 1]
        print(f'  {label}: self-test {score:.6f}, full map against PyTorch {full:.6f}')
        check(score >= 0.999 and full >= 0.999, f'{name} {label}: wrong depth')

print('damaged inputs')
skeleton = os.path.join(skeletons, 'dav2s_392x224.skel')
data = open(weights, 'rb').read()
flipped = bytearray(data); flipped[len(data) // 2] ^= 1
damaged = bytearray(open(skeleton, 'rb').read()); damaged[damaged.index(b'body ') + 200] ^= 1
for label, content, as_skeleton in (('a weights byte flipped', flipped, False), ('weights truncated', data[:-1000], False),
                                    ('a skeleton byte flipped', damaged, True)):
    path, out = os.path.join(a.out, 'damaged'), os.path.join(a.out, 'damaged.tflite')
    open(path, 'wb').write(content)
    r = build(path, weights, out) if as_skeleton else build(skeleton, path, out)
    refused = r.returncode != 0 and not os.path.exists(out) and not os.path.exists(out + '.part')
    print(f'  {label}: {"refused" if refused else "ACCEPTED"}')
    check(refused, label + ' was accepted')

unfolded = os.path.join(a.models, 'dav2s_392x224_unfolded.tflite')
print('a model the Mac GPU computes wrongly (LayerScale not folded)')
x = (test_image(392, 224).astype(np.float32) / 255.0)[None]
for label, accelerator in both:
    score = np.corrcoef(block_means(depth(unfolded, x, accelerator), 392, 224), golden_of(skeleton))[0, 1]
    print(f'  {label}: self-test {score:.6f}')
    if label == 'gpu': check(score < 0.99, 'the self-test did not catch the miscomputed model')
print('FAILED: ' + '; '.join(failures) if failures else 'conversion checks passed')
sys.exit(1 if failures else 0)
