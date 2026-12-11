# Item 4b: per seek to 100 s, split the page freeze into phases using
# seek issue, completion, the long block and the first advancing GetMediaTime.
import re, sys
for path in sys.argv[1:]:
    ev = []
    for line in open(path, errors='replace'):
        kv = dict(re.findall(r'(\w+)=(-?[\d.]+)', line))
        if 'mono_us' not in kv: continue
        m = int(kv['mono_us'])
        if 'seekTo (caller) target_us=100000000' in line: ev.append((m, 'issue'))
        elif 'seekToTime completion' in line and kv.get('target_us') == '100000000': ev.append((m, 'completion'))
        elif 'SbPlayerGetInfo SLOW' in line and int(kv['total_us']) > 300000: ev.append((m - int(kv['total_us']), 'bstart')); ev.append((m, 'bend'))
        elif 'StarboardRenderer::GetMediaTime' in line: ev.append((m, 'gmt', float(kv['sb'])))
    ev.sort(key=lambda e: e[0])
    frozen = [int(x) for x in re.findall(r'frozenReadyMs=(\d+)', open(path, errors='replace').read())]
    print('==', path.split('/')[-1], 'frozenReadyMs', frozen)
    for i, e in enumerate(ev):
        if e[1] != 'issue': continue
        t0 = e[0]; comp = bs = be = adv = None
        for f in ev[i + 1:i + 400]:
            if f[1] == 'completion' and comp is None: comp = f[0]
            elif f[1] == 'bstart' and bs is None and comp: bs = f[0]
            elif f[1] == 'bend' and be is None and bs: be = f[0]
            elif f[1] == 'gmt' and 100.001 < f[2] < 110 and adv is None: adv = f; break
        r = lambda x: None if x is None else (x - t0) // 1000
        print('  issue->completion %s ms, block %s..%s ms, first GetMediaTime above 100 s at %s ms (sb=%s)' % (
              r(comp), r(bs), r(be), r(adv[0]) if adv else None, adv[2] if adv else None))
