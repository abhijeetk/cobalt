# Item 0: distribution of the first-read getters in SbPlayerGetInfo.
import re, sys
F = ['status_us', 'item_status_us', 'duration_us', 'tcs_us', 'rate_us', 'volume_us', 'then_ct_us']
vals = {f: [] for f in F}; n = 0; over = []
for path in sys.argv[1:]:
    for line in open(path, errors='replace'):
        if 'PROBE first0 ' not in line: continue
        kv = dict(re.findall(r"(\w+)=(-?[\d.]+)", line))
        if not all(f in kv for f in F): continue
        n += 1
        for f in F: vals[f].append(int(kv[f]))
        if any(int(kv[f]) > 1000 for f in F[:-1]): over.append(line.strip()[-260:])
print('samples', n)
for f in F:
    v = sorted(vals[f])
    if not v: continue
    q = lambda p: v[min(len(v) - 1, int(p * len(v)))]
    print('%-15s max=%7d p50=%5d p99=%6d >100us=%4d >1ms=%4d' % (f, v[-1], q(.5), q(.99), sum(x > 100 for x in v), sum(x > 1000 for x in v)))
print('samples with a non-currentTime getter over 1 ms:', len(over))
for o in over[:10]: print('  ', o)
