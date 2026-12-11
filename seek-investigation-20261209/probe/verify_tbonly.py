# Item 1: cost of CMTimebaseGetTime alone (and CMTimebaseGetRate alone) per GetInfo
# call, next to the currentTime read in the same call.
import re, sys
g, r, c, tot = [], [], [], []
pend = None
for path in sys.argv[1:]:
    for line in open(path, errors='replace'):
        kv = dict(re.findall(r'(\w+)=(-?[\d.]+)', line))
        if 'PROBE tbonly ' in line and 'getrate_us' in kv:
            pend = (int(kv['gettime_us']), int(kv['getrate_us']))
        elif 'PROBE getinfo tb_t=' in line and 'ct_us' in kv and pend:
            g.append(pend[0]); r.append(pend[1]); c.append(int(kv['ct_us']))
            tot.append(int(kv['item_us']) + int(kv['timebase_us']) + pend[0]); pend = None
def d(name, v):
    v = sorted(v); q = lambda p: v[min(len(v) - 1, int(p * len(v)))]
    print('%-30s n=%d max=%d p50=%d p99=%d >100us=%d >1ms=%d' % (name, len(v), v[-1], q(.5), q(.99), sum(x > 100 for x in v), sum(x > 1000 for x in v)))
d('CMTimebaseGetTime', g); d('CMTimebaseGetRate', r); d('item+timebase+GetTime', tot); d('currentTime same call', c)
