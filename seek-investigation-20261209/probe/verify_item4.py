# Item 4: for each long SbPlayerGetInfo block (>300 ms), show the gap in
# StarboardRenderer::GetMediaTime calls (each call feeds one OnTimeUpdate),
# the media time before and after, and when the media time starts to advance.
import re, sys
for path in sys.argv[1:]:
    gmt, slow, comp, rate, runs = [], [], [], [], []
    for line in open(path, errors='replace'):
        kv = dict(re.findall(r'(\w+)=(-?[\d.]+)', line))
        if 'StarboardRenderer::GetMediaTime' in line and 'mono_us' in kv:
            gmt.append((int(kv['mono_us']), float(kv['sb'])))
        elif 'SbPlayerGetInfo SLOW' in line:
            slow.append((int(kv['mono_us']), int(kv['total_us'])))
        elif 'seekToTime completion' in line and 'since_issue_us' in kv:
            comp.append((int(kv['mono_us']), int(kv['target_us']), int(kv['since_issue_us'])))
        elif 'setPlaybackRate 1 ' in line and 'mono_us' in kv:
            rate.append(int(kv['mono_us']))
        elif 'frozenReadyMs=' in line:
            m = re.search(r'Run (\d+): (\w+).*frozenReadyMs=(\d+)', line)
            if m: runs.append((m.group(1), m.group(2), int(m.group(3))))
    print('==', path.split('/')[-1], 'GetMediaTime lines', len(gmt), 'runs', runs)
    for end, tot in slow:
        if tot < 300000: continue
        start = end - tot
        c = [x for x in comp if x[0] <= end + 200]
        c = c[-1] if c else None
        before = [g for g in gmt if g[0] < start]
        after = [g for g in gmt if g[0] > end]
        b = before[-1] if before else None
        a = after[0] if after else None
        adv = None
        if a:
            for g in after:
                if g[1] > a[1] + 0.001:
                    adv = g; break
        kind = 'in-flight' if c and abs(c[0] - end) < 2000 else ('startup' if c and c[1] == 0 else 'after-restart')
        print('  block %4d ms %-13s last completion target=%s s ended %+.0f ms before block start;'
              ' GetMediaTime gap %s ms (sb %s -> %s); time advances %s ms after block end (sb=%s)' % (
              tot // 1000, kind, c[1] / 1e6 if c else None, (start - c[0]) / 1000 if c else 0,
              (a[0] - b[0]) // 1000 if a and b else None, b[1] if b else None, a[1] if a else None,
              (adv[0] - end) // 1000 if adv else None, adv[1] if adv else None))
