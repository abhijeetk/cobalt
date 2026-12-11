"""For each finished=1 completion with target 100 s: AVPlayer seek ms and the
ms from completion until GetMediaTime first leaves 100 s."""
import re, sys
for p in sys.argv[1:]:
    out = []; pend = None
    for l in open(p, errors='replace'):
        m = re.search(r'seekToTime completion finished=1 target_us=100000000 .*since_issue_us=(\d+) mono_us=(\d+)', l)
        if m:
            pend = (int(m.group(1)) / 1000, int(m.group(2))); continue
        g = re.search(r'StarboardRenderer::GetMediaTime sb=(-?[\d.e+]+) s .*mono_us=(\d+)', l)
        if g and pend and int(g.group(2)) > pend[1] and abs(float(g.group(1)) - 100) > 0.001:
            out.append('%d/%d' % (pend[0], (int(g.group(2)) - pend[1]) / 1000)); pend = None
    res = re.findall(r'Run (\d): (PASS|FAIL)', open(p, errors='replace').read())
    print(p, 'seek_ms/start_lag_ms:', out, [r[1] for r in res])
