
"""Cuts the weights out of each exported model, leaving a skeleton the headset refills from the
official model.safetensors (Quest/depth's DepthModelBuilder.java). Run it only when export.py changes.
Usage: make_skeletons.py --weights HF_DIR --out Quest/depth/src/main/assets/depth-skeletons MODEL.tflite..."""
import argparse, hashlib, json, os, struct, sys
import numpy as np
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))   # this folder only; -I leaves it out
from common import interpolate_positions, test_image, block_means, GOLDEN

p = argparse.ArgumentParser()
p.add_argument('--weights', required=True); p.add_argument('--out', required=True)
p.add_argument('models', nargs='+')
a = p.parse_args()

import torch
from ai_edge_litert import schema_py_generated as schema
from safetensors.numpy import load_file
from transformers import DepthAnythingForDepthEstimation
torch.set_num_threads(4)

source_path = os.path.join(a.weights, 'model.safetensors')
source = open(source_path, 'rb').read()
header_length = struct.unpack('<Q', source[:8])[0]
header = json.loads(source[8:8 + header_length])
offset = {n: 8 + header_length + v['data_offsets'][0] for n, v in header.items() if n != '__metadata__'}
weights = load_file(source_path)
reference = DepthAnythingForDepthEstimation.from_pretrained(a.weights).eval()

def bytes_of(v): return np.ascontiguousarray(v, np.float32).tobytes()

# Every way a weight appears in an exported model: its bytes -> the recipe line that makes them.
recipes = {}
for name, w in weights.items():
    recipes.setdefault(bytes_of(w), ('copy', offset[name]))
    if w.ndim == 4:
        recipes.setdefault(bytes_of(w.transpose(0, 2, 3, 1)), ('conv', offset[name], *w.shape))          # OIHW -> OHWI
        recipes.setdefault(bytes_of(w.transpose(1, 2, 3, 0)), ('tconv', offset[name], *w.shape))         # IOHW -> OHWI
    if name.endswith(('attention.query.weight', 'attention.query.bias')):                                  # 1/sqrt(64) folded in
        recipes.setdefault(bytes_of(w * np.float32(0.125)), ('scale', offset[name], 0.125))
    if name.endswith('lambda1'):                                                                          # LayerScale folded in
        block = name.rsplit('.', 2)[0]
        layer = block + ('.attention.output.dense' if 'layer_scale1' in name else '.mlp.fc2')
        for suffix in ('.weight', '.bias'):
            v = weights[layer + suffix]
            scaled = v * (w[:, None] if v.ndim == 2 else w)
            recipes.setdefault(bytes_of(scaled), ('rows', offset[layer + suffix], offset[name], v.shape[1] if v.ndim == 2 else 1))
table_name = 'backbone.embeddings.position_embeddings'
table = weights[table_name][0]

os.makedirs(a.out, exist_ok=True)
for path in a.models:
    model = open(path, 'rb').read()
    root = schema.Model.GetRootAsModel(model, 0)
    shape = [int(x) for x in schema.ModelT.InitFromObj(root).subgraphs[0].tensors[
        schema.ModelT.InitFromObj(root).subgraphs[0].inputs[0]].shape]
    height, width = shape[1], shape[2]
    rows, cols = height // 14, width // 14
    positions = {bytes_of(interpolate_positions(table, rows, cols)):
                 ('positions', offset[table_name], table.shape[0], table.shape[1], rows, cols)}
    ops = []
    for i in range(root.BuffersLength()):
        buffer = root.Buffers(i)
        assert not buffer.Offset() and not buffer.Size(), 'weights stored outside the flatbuffer'
        o = buffer._tab.Offset(4)
        if not o or buffer._tab.VectorLen(o) <= 64: continue
        start, length = buffer._tab.Vector(o), buffer._tab.VectorLen(o)
        data = model[start:start + length]
        recipe = recipes.get(data) or positions.get(data)
        if recipe is None:
            assert not any(data), f'{path}: buffer {i} ({length} bytes) is no known function of the weights'
            continue
        ops.append((start, length, recipe))
    ops.sort()
    body, at = bytearray(), 0
    for start, length, _ in ops:
        assert start >= at
        body += model[at:start]; at = start + length
    body += model[at:]
    assert len(body) < 2_000_000, f'{path}: {len(body)} bytes left in the skeleton'

    x = torch.from_numpy((test_image(width, height).astype(np.float32) / 255.0 - np.array([0.485, 0.456, 0.406], np.float32))
                         / np.array([0.229, 0.224, 0.225], np.float32)).permute(2, 0, 1)[None].contiguous()
    with torch.no_grad():
        golden = block_means(reference(pixel_values=x).predicted_depth[0].numpy(), width, height)

    name = os.path.splitext(os.path.basename(path))[0]
    lines = ['DEPTHSKEL 1', f'name {name}', f'input {width} {height}',
             f'weights {hashlib.sha256(source).hexdigest()} {len(source)}',
             f'model {hashlib.sha256(model).hexdigest()} {len(model)}',
             'golden ' + ' '.join(f'{v:.5f}' for v in golden)]
    lines += [f'{recipe[0]} {start} {length} ' + ' '.join(str(v) for v in recipe[1:]) for start, length, recipe in ops]
    lines.append(f'body {len(body)}')
    out = os.path.join(a.out, name + '.skel')
    open(out, 'wb').write(('\n'.join(lines) + '\n').encode() + bytes(body))
    print(f'{out}: {os.path.getsize(out)} bytes, {len(ops)} weight ranges, '
          f'{sum(l for _, l, _ in ops)} bytes come from the weights file', flush=True)
