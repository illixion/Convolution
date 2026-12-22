"""Prints the probe's JSON lines as short tables."""
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1]) if l.startswith('{')]
def f(v, d=1):
    return '-' if v is None else (f'{v:.{d}f}' if isinstance(v, float) else str(v))
for r in rows:
    if r.get('kind') == 'device':
        print(f"device {r['model']} {r['soc']} build {r['build']}")
    elif r.get('kind') in ('open', 'dlopen'):
        print(f"npu {r['kind']} {r.get('path') or r.get('lib')}: {'ok' if r['ok'] else r.get('errno') or r.get('error')}")
    elif r.get('kind') == 'bench':
        head = f"bench {r['model']:<18} {r['accel']:<3} precision={r['precision']:<7} priority={r['priority']:<7}"
        if 'error' in r:
            print(head, 'ERROR', r['error'])
        else:
            print(head, f"full={r.get('fully_accelerated')} create={f(r.get('create_ms'),0)} first={f(r.get('first_ms'),0)} "
                  f"p50={f(r.get('p50_ms'))} p90={f(r.get('p90_ms'))} ms corr={f(r.get('corr'),5)} mae={f(r.get('mae_pct'),2)}% "
                  f"p99={f(r.get('p99_pct'),2)}% thermal={r.get('thermal_status')} headroom={f(r.get('headroom'),2)} "
                  f"awake={r.get('interactive')}")
    elif r.get('kind') in ('build', 'negative'):
        print(' '.join(f"{k}={f(r[k],6 if k == 'self_test' else 0)}" for k in
              ('kind','skeleton','model','build_ms','bytes','load_ms','cached_load_ms','run_ms','self_test','thermal_status','battery_c','error') if k in r))
    elif r.get('kind', '').startswith('sustain'):
        keys = ['kind','model','t_s','maps','maps_per_s','p50_ms','p90_ms','max_ms','warp_frames','warp_p50_ms',
                'warp_p95_ms','warp_late','thermal_status','headroom','battery_c','interactive','fps','load','warphz','priority']
        print(' '.join(f"{k}={f(r[k],2)}" for k in keys if k in r))
    elif 'error' in r:
        print('ERROR', r['error'])
