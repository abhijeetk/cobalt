"""Page and tracing metrics over <prefix>-{single,double,triple}-N.log.
Usage: python3 -I metrics.py <runs dir> <prefix> [<prefix> ...]"""
import glob, os, re, statistics, sys, collections
d = sys.argv[1]
for pre in sys.argv[2:]:
    print('=== %s' % pre)
    tot = collections.Counter()
    for case in ['single', 'double', 'triple']:
        paths = sorted(glob.glob(os.path.join(d, '%s-%s-[0-9].log' % (pre, case))))
        c = collections.Counter(); seek_ms = []; res = collections.Counter()
        wait = collections.Counter()
        for p in paths:
            w = None
            for line in open(p, errors='replace'):
                if 'FinishSeek -> queue seeked ready_state=2' in line: c['finish_rs2'] += 1
                if 'FinishSeek -> queue seeked' in line: c['finish_all'] += 1
                if 'WMPI::OnBufferingStateChange HANDLED state=0' in line: c['handled0'] += 1
                if 'WMPI::OnBufferingStateChange IGNORED (IsPendingSeek) state=0' in line: c['ignored0'] += 1
                if 'StarboardRenderer::OnBufferingStateChange (posted task runs) state=0' in line: c['posted0'] += 1
                if 'CONSOLE' in line:
                    m = re.search(r'TL \+-?\d+ms event (\w+) .*readyState=(\d)', line)
                    if m:
                        ev, rs = m.groups()
                        if ev == 'seeked':
                            c['page_seeked'] += 1; c['page_seeked_rs%s' % rs] += 1
                            if w is not None: wait['rs%s_waiting%d' % (rs, w)] += 1
                            w = None
                        elif ev == 'seeking': w = 0
                        elif ev == 'waiting' and w is not None: w += 1
                    m = re.search(r'Run \d+: (PASS|FAIL|INCONCLUSIVE)\S* ?\(?.*?seekMs=(-?\d+)', line)
                    if m:
                        res[m.group(1)] += 1; seek_ms.append(int(m.group(2)))
        tot.update(c)
        sm = ('n=%d min=%d med=%.0f max=%d' % (len(seek_ms), min(seek_ms), statistics.median(seek_ms), max(seek_ms))) if seek_ms else 'n=0'
        print(' %-6s logs=%d %s results=%s seekMs %s waiting=%s' % (case, len(paths), dict(c), dict(res), sm, dict(wait)))
    print(' TOTAL', dict(tot))
