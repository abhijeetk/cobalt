"""Issue 6 and post-seek dip, per config.

Usage: python3 -I analyze_issue6.py <config> <logdir>
For every seek with a non-zero target (`seekTo (caller)`), takes the
`StarboardRenderer::GetMediaTime sb=` samples between the seek and the
`seekToTime completion finished=1` of its ticket (in flight), and the samples
in the 1 s after that completion (dip). In flight: counts samples equal to the
target (within 10 ms) and the others; for the others reports how far they are
from the target and whether they are at or near the pre-seek position.
Dip: the largest amount a sample is below the target after the completion.
"""
import glob, os, re, sys
cfg, d = sys.argv[1], sys.argv[2]
paths = sorted(p for p in glob.glob(os.path.join(d, 'device-%s-*.log' % cfg))
               if re.search(r'-(single|double|triple)-\d\.log$', p))
kv_re = re.compile(r'(\w+)=(-?[\d.e+]+)')
tot_in = at_t = 0; off = []; pre = 0; dips = []; seeks_n = 0; superseded_in = 0
for p in paths:
    seeks, comps, gmt = [], [], []
    for l in open(p, errors='replace'):
        kv = dict(kv_re.findall(l))
        if 'seekTo (caller)' in l:
            seeks.append((int(kv['mono_us']), int(kv['target_us']) / 1e6, int(kv['ticket'])))
        elif 'seekToTime completion' in l:
            comps.append((int(kv['mono_us']), int(kv['finished']), int(kv['start_ticket'])))
        elif 'StarboardRenderer::GetMediaTime sb=' in l:
            gmt.append((int(kv['mono_us']), float(re.search(r'sb=(-?[\d.e+]+) s', l).group(1))))
    for i, (m, tgt, tk) in enumerate(seeks):
        if tgt == 0:
            continue
        seeks_n += 1
        before = [v for mm, v in gmt if mm < m]
        prev = before[-1] if before else None
        nxt_seek = seeks[i + 1][0] if i + 1 < len(seeks) else 1e30
        done = [c for c in comps if c[0] > m and c[1] == 1 and c[2] == tk]
        end = done[0][0] if done else nxt_seek
        for mm, v in gmt:
            if m < mm < min(end, nxt_seek):
                tot_in += 1
                if abs(v - tgt) < 0.01:
                    at_t += 1
                else:
                    off.append(round((v - tgt) * 1000, 1))
                    if prev is not None and abs(v - prev) < 1.0:
                        pre += 1
        if done:
            after = [v for mm, v in gmt if end < mm < min(end + 1e6, nxt_seek)]
            below = [tgt - v for v in after if v < tgt - 0.0005]
            if below:
                dips.append(round(max(below) * 1000, 1))
print('config', cfg, 'logs', len(paths), 'seeks(non-zero)', seeks_n)
print('  in-flight GetMediaTime samples', tot_in, 'at target', at_t, 'not at target', len(off),
      'of which near pre-seek position', pre)
print('  not-at-target offsets ms (first 15):', off[:15])
print('  post-completion dip below target ms: seeks with dip', len(dips), 'max', max(dips) if dips else 0,
      'values', sorted(dips)[-10:])
