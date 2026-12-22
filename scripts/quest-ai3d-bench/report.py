"""Tables from the bench's JSON lines.

  report.py RESULTS NOTES        all tables, markdown
  report.py --line RESULTS RUN   one line about one run (run.sh's progress output)

Chain columns. "maps/s": depth maps made per second. "ready p99": from a decoded frame arriving in
its texture to its depth map being ready; a player needs that much lead for a frame to show its own
map. "current": share of frames that get depth which were drawn with their own map. "stale": frames
drawn with a map two or more frames old (or none), at the run's lead (the decoder handing a frame over
that long before its display time; Media3 gives 50 ms); "lead needed": the shortest of 50, 75, 100, 150 ms at which
the replayed delays leave 1 % stale or less. "draw p99": from issuing the warp (at the display time)
until the GPU has finished both eyes; a player issues that much early. "skip": frames never drawn.
A configuration holds ("yes") with stale <= 1 %, skipped <= 0.5 %, decoder-late <= 1 % and draw p99
within two 72 Hz refreshes (27.8 ms); "marginal" within 5 %, 2 %, 5 % and three refreshes.
"""
import json
import sys


REFRESH_MS = 1000 / 72


def rows_of(path):
    out = []
    for line in open(path):
        line = line.strip()
        if line.startswith('{'):
            try:
                out.append(json.loads(line))
            except ValueError:
                pass
    return out


def fmt(value, digits=1):
    if value is None:
        return '-'
    if isinstance(value, float):
        return f'{value:.{digits}f}'
    return str(value)


def verdict(row):
    if row.get('kind') == 'error':
        return 'error'
    if not row.get('finished', True):
        return 'no'
    stale, skip, behind = (row.get(k, 0) for k in ('stale_pct', 'skip_pct', 'decode_late_pct'))
    draw = row.get('done_ms_p99', 0)
    if stale <= 1 and skip <= 0.5 and behind <= 1 and draw <= 2 * REFRESH_MS:
        return 'yes'
    if stale <= 5 and skip <= 2 and behind <= 5 and draw <= 3 * REFRESH_MS:
        return 'marginal'
    return 'no'


def lead_needed(row):
    for lead in (50, 75, 100, 150):
        value = row.get(f'stale_pct_at_{lead}')
        if value is not None and value <= 1:
            return str(lead)
    return '>150'


def line(results, run):
    for row in rows_of(results):
        if row.get('run') != run:
            continue
        kind = row.get('kind')
        if kind == 'error':
            print('  ERROR', row.get('error'))
        elif kind == 'infer':
            print('  ', row['depth'], row['priority'], 'error ' + row['error'] if 'error' in row else
                  f"p50 {fmt(row.get('run_ms_p50'))} ms corr {fmt(row.get('corr'), 5)}")
        elif kind == 'decode':
            print(f"   decode {row['res']} {row['clip_fps']}: {fmt(row['max_fps'])} fps max, {row['decoder']}")
        elif kind == 'chain':
            print(f"   {verdict(row):8} maps/s {fmt(row.get('maps_per_s'))} ready p99 {fmt(row.get('ready_ms_p99'), 0)} ms "
                  f"current {fmt(row.get('current_pct'), 0)}% stale {fmt(row.get('stale_pct'))}% (lead needed {'-' if row.get('depth') == 'none' else lead_needed(row)}) draw p99 {fmt(row.get('done_ms_p99'), 0)} ms "
                  f"skip {fmt(row.get('skip_pct'))}% warp {fmt(row.get('warp_gpu_ms_p50'))} ms headroom {fmt(row.get('headroom'), 2)} "
                  f"window={row.get('window')} awake={row.get('interactive')}")


def table(header, body):
    print('| ' + ' | '.join(header) + ' |')
    print('|' + '|'.join('---' for _ in header) + '|')
    for row in body:
        print('| ' + ' | '.join(row) + ' |')
    print()


def report(results_path, notes_path):
    rows = rows_of(results_path)
    notes = rows_of(notes_path)
    tags, load = {}, {}
    for note in notes:
        if 'tag' in note:
            tags[note['run']] = note
        else:
            load.setdefault(note['run'], []).append(note)

    def gpu(run):
        samples = [s for s in load.get(run, []) if s.get('gpu_mhz')]
        if not samples:
            return '-', '-', '-'
        # the first sample is before the measured window
        samples = samples[1:] or samples
        mhz = sum(s['gpu_mhz'] for s in samples) / len(samples)
        busy = sum(s['gpu_busy'] for s in samples) / len(samples)
        mounts = sorted({s['mount'].replace('HEADSET_', '').lower() for s in samples})
        return f'{mhz:.0f}', f'{busy:.0f}', '+'.join(mounts)

    device = next((r for r in rows if r.get('kind') == 'device'), None)
    if device:
        print(f"{device['model']} ({device['soc']}, build {device['build']})\n")

    infer = [r for r in rows if r.get('kind') == 'infer']
    if infer:
        print('### Inference alone (GPU, upload and read-back included)\n')
        table(['input', 'priority', 'load ms', 'p50 ms', 'p95 ms', 'corr. with PyTorch'],
              [[r['depth'], r['priority'], fmt(r.get('create_ms'), 0), fmt(r.get('run_ms_p50')),
                fmt(r.get('run_ms_p95')), r.get('error') or fmt(r.get('corr'), 5)] for r in infer])
    decode = [r for r in rows if r.get('kind') == 'decode']
    if decode:
        print('### Decode to texture, unpaced (HEVC 8-bit, with an RGBA copy)\n')
        table(['clip', 'max fps', 'copy GPU ms p50', 'decoder'],
              [[f"{r['res']}{r['clip_fps']}", fmt(r['max_fps'], 0), fmt(r.get('copy_gpu_ms_p50'), 2), r['decoder']] for r in decode])

    chains = [r for r in rows if r.get('kind') == 'chain']
    errors = [r for r in rows if r.get('kind') == 'error']

    def chain_table(title, wanted):
        found = [r for r in chains if tags.get(r['run'], {}).get('tag') == wanted]
        if not found:
            return
        print(f'### {title}\n')
        body = []
        for r in found:
            mhz, busy, mount = gpu(r['run'])
            body.append([r['res'], str(r['fps']), 'none' if r['depth'] == 'none' else ('every' if r['every'] == 1 else 'every other'),
                         r['depth'], r['eye'], verdict(r), fmt(r.get('maps_per_s')), fmt(r.get('infer_ms_p50'), 0),
                         fmt(r.get('ready_ms_p99'), 0), '-' if r['depth'] == 'none' else fmt(r.get('current_pct'), 0),
                         '-' if r['depth'] == 'none' else fmt(r.get('stale_pct')),
                         '-' if r['depth'] == 'none' else lead_needed(r), fmt(r.get('done_ms_p99'), 0), fmt(r.get('skip_pct')),
                         mhz, busy, fmt(r.get('headroom'), 2), mount])
        table(['source', 'fps', 'depth for', 'input', 'eye', 'holds', 'maps/s', 'infer p50', 'ready p99', 'current %',
               'stale %', 'lead needed', 'draw p99', 'skip %', 'GPU MHz', 'GPU %', 'headroom', 'headset'], body)

    chain_table('Paced chain: each eye at the source size', 'matrix')
    chain_table('Paced chain: each eye capped at 1080 lines', 'eyecap')
    chain_table('Sustained runs (whole run)', 'sustain')

    windows = []
    per_run = {}
    for r in rows:
        if r.get('kind') == 'chain_window' and tags.get(r['run'], {}).get('tag') == 'sustain':
            per_run.setdefault(r['run'], []).append(r)
    for found in per_run.values():
        # about twelve rows a run, the last one always
        step = max(1, len(found) // 12)
        windows += found[::step] + ([found[-1]] if (len(found) - 1) % step else [])
    if windows:
        print('### Sustained runs over time (10 s windows)\n')
        table(['run', 't s', 'maps/s', 'infer p50', 'stale %', 'draw p99', 'skip %', 'thermal', 'headroom', 'battery C'],
              [[f"{r['res']}{r['fps']} {'every' if r['every'] == 1 else 'every other'} {r['depth']}", str(r['t_s']),
                fmt(r.get('maps_per_s')), fmt(r.get('infer_ms_p50'), 0), fmt(r.get('stale_pct')), fmt(r.get('done_ms_p99'), 0),
                fmt(r.get('skip_pct')), str(r.get('thermal_status')), fmt(r.get('headroom'), 2), fmt(r.get('battery_c'))]
               for r in windows])
    if errors:
        print('### Errors\n')
        for r in errors:
            print(f"- {tags.get(r.get('run'), {}).get('args', r.get('run'))}: {r.get('error')}")


if sys.argv[1] == '--line':
    line(sys.argv[2], sys.argv[3])
else:
    report(sys.argv[1], sys.argv[2])
