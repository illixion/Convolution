"""Depth Anything V2 Small (Apache-2.0) -> LiteRT, one file per fixed input size.
Contract: input float32 NHWC [1,H,W,3] RGB in 0..1 (ImageNet normalisation is inside),
output float32 [1,H,W] relative inverse depth (larger = nearer).
Usage: export.py --weights HF_DIR --out DIR WxH [WxH ...]

Three changes to the stock model, each needed for the GPU accelerator and each exact
(evaluate.py checks them against PyTorch):
  - position embeddings are resized once per size (common.py, so the headset can do the
    same), and no attention mask is built (their run-time ops, GATHER_ND and BROADCAST_TO,
    are not supported there);
  - LayerScale is folded into the linear layer before it. As a separate MUL it is
    broadcast wrongly on some GPUs and the depth map is garbage, with no error
    (LiteRT 2.3.0 on Metal; Quest 3's Adreno with LiteRT 2.5.0 computes it correctly);
  - LayerNorm and attention keep 3-D and 4-D tensors. The stock lowering goes through
    1-D tensors and is 1.5x slower on the GPU.
"""
import argparse, os, sys, time
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))   # this folder only; -I leaves it out
from common import interpolate_positions
p = argparse.ArgumentParser()
p.add_argument('--weights', required=True); p.add_argument('--out', required=True)
p.add_argument('--keep-layerscale', action='store_true', help='the self-test\'s negative case: a model the GPU computes wrongly')
p.add_argument('sizes', nargs='+')
a = p.parse_args()

import torch
import litert_torch
from transformers import DepthAnythingForDepthEstimation
from transformers.models.dinov2 import modeling_dinov2
torch.set_num_threads(4)

class LayerNorm3D(torch.nn.Module):
    def __init__(self, norm):
        super().__init__(); self.weight, self.bias, self.eps = norm.weight, norm.bias, norm.eps
    def forward(self, x):
        d = x - x.mean(-1, keepdim=True)
        return d * torch.rsqrt((d * d).mean(-1, keepdim=True) + self.eps) * self.weight + self.bias

def attention_forward(self, hidden_states, attention_mask=None, **kwargs):
    n = hidden_states.shape[1]
    q = self.q_proj(hidden_states).reshape(1, n, self.num_attention_heads, self.head_dim).transpose(1, 2)
    k = self.k_proj(hidden_states).reshape(1, n, self.num_attention_heads, self.head_dim).transpose(1, 2)
    v = self.v_proj(hidden_states).reshape(1, n, self.num_attention_heads, self.head_dim).transpose(1, 2)
    weights = torch.softmax(torch.matmul(q * self.scaling, k.transpose(2, 3)), dim=-1)
    out = torch.matmul(weights, v).transpose(1, 2).reshape(1, n, self.num_attention_heads * self.head_dim)
    return self.o_proj(out), None

def replace_norms(module):
    for name, child in module.named_children():
        if isinstance(child, torch.nn.LayerNorm): setattr(module, name, LayerNorm3D(child))
        else: replace_norms(child)

modeling_dinov2.create_bidirectional_mask = lambda *args, **kwargs: None
modeling_dinov2.Dinov2Attention.forward = attention_forward
model = DepthAnythingForDepthEstimation.from_pretrained(a.weights, attn_implementation='eager').eval()
with torch.no_grad():
    for block in [] if a.keep_layerscale else model.backbone.encoder.layer:
        for scale, linear in ((block.layer_scale1, block.attention.o_proj), (block.layer_scale2, block.mlp.fc2)):
            lam = scale.lambda1.detach()
            linear.weight.mul_(lam[:, None]); linear.bias.mul_(lam)
        block.layer_scale1 = torch.nn.Identity(); block.layer_scale2 = torch.nn.Identity()
replace_norms(model.backbone)

class Wrapper(torch.nn.Module):
    def __init__(self, m):
        super().__init__(); self.m = m
        self.register_buffer('mean', torch.tensor([0.485, 0.456, 0.406]).view(1, 3, 1, 1))
        self.register_buffer('std', torch.tensor([0.229, 0.224, 0.225]).view(1, 3, 1, 1))
    def forward(self, x):
        x = (x.permute(0, 3, 1, 2) - self.mean) / self.std
        return self.m(pixel_values=x).predicted_depth

wrapper = Wrapper(model).eval()
os.makedirs(a.out, exist_ok=True)
for size in a.sizes:
    width, height = (int(v) for v in size.split('x'))
    assert width % 14 == 0 and height % 14 == 0, size
    started = time.time()
    emb = model.backbone.embeddings
    with torch.no_grad():
        rows, cols = height // 14, width // 14
        pos = torch.from_numpy(interpolate_positions(emb.position_embeddings[0].numpy(), rows, cols))[None]
        theirs = type(emb).interpolate_pos_encoding(emb, torch.zeros(1, rows * cols + 1, pos.shape[-1]), height, width)
        assert float((pos - theirs).abs().max()) < 1e-6, 'position table differs from transformers'
    def embeddings_forward(pixel_values, bool_masked_pos=None, emb=emb, pos=pos):
        return torch.cat((emb.cls_token, emb.patch_embeddings(pixel_values)), dim=1) + pos   # batch is always 1
    emb.forward = embeddings_forward
    path = os.path.join(a.out, f'dav2s_{width}x{height}{"_unfolded" if a.keep_layerscale else ""}.tflite')
    litert_torch.convert(wrapper, (torch.rand(1, height, width, 3),)).export(path)
    print(f'{path}: {os.path.getsize(path)/1e6:.1f} MB in {time.time()-started:.0f}s', flush=True)
