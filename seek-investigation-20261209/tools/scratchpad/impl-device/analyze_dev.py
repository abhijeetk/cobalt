"""Summarizes impl-<config>-*.log seek page runs.

Usage: python3 -I analyze.py <config> [<logdir>]
Counts, per configuration (all logs of that config together):
- SbPlayerGetInfo SLOW lines (the tracing logs a call over 3 ms): count, max
  total, and per field the count of lines where that field is over 1 ms and
  its max. currentTime_us times -currentMediaTime, whatever it reads.
- startup delay: first `updatePlayerState state=2 ticket=3` to the next
  `StarboardRenderer::OnBufferingStateChange (posted task runs) state=1`.
- after-seek delay: every later `updatePlayerState state=2` to the next
  posted state=1 task, if it comes before the next state=2.
- frozenReadyMs and PASS/FAIL from the page's `Run N:` lines.
- CLAMPED lines: count and max (last - actual) in ms.
- seek latency: since_issue_us of `seekToTime completion finished=1` with a
  non-zero target.
"""
import glob, os, re, statistics, sys

cfg = sys.argv[1]
d = sys.argv[2] if len(sys.argv) > 2 else os.path.dirname(os.path.abspath(__file__))
paths = sorted(p for p in glob.glob(os.path.join(d, 'device-%s-*.log' % cfg))
               if re.search(r'-(single|double|triple)-\d\.log$', p))
kv_re = re.compile(r'(\w[\w+]*)=(-?[\d.e+]+)')

def stats(v):
    if not v:
        return 'n=0'
    return 'n=%d min=%.1f med=%.1f max=%.1f' % (len(v), min(v), statistics.median(v), max(v))

fields = ['currentTime_us', 'duration+size_us', 'paused+rate+volume_us', 'frames+date_us']
per_case = {}
for p in paths:
    case = re.search(r'-(single|double|triple)-\d\.log$', p).group(1)
    pc = per_case.setdefault(case, dict(slow=0, slow_max=0, f={f: [] for f in fields},
                                        startup=[], after=[], frozen=[], res=[],
                                        clamped=[], seek=[], logs=0))
    pc['logs'] += 1
    events = []
    for line in open(p, errors='replace'):
        kv = dict(kv_re.findall(line))
        if 'SbPlayerGetInfo SLOW' in line:
            pc['slow'] += 1
            pc['slow_max'] = max(pc['slow_max'], int(kv['total_us']))
            for f in fields:
                if int(kv[f]) > 1000:
                    pc['f'][f].append(int(kv[f]) / 1000.0)
        elif 'updatePlayerState state=2 ' in line:
            events.append((int(kv['mono_us']), 'present', int(kv['ticket'])))
        elif 'StarboardRenderer::OnBufferingStateChange (posted task runs) state=1' in line:
            events.append((int(kv['mono_us']), 'enough', 0))
        elif 'CLAMPED' in line:
            m = re.search(r'actual=(-?[\d.]+) s last=(-?[\d.]+) s', line)
            pc['clamped'].append((float(m.group(2)) - float(m.group(1))) * 1000)
        elif 'seekToTime completion finished=1' in line and int(kv['target_us']) != 0:
            pc['seek'].append(int(kv['since_issue_us']) / 1000.0)
        m = re.search(r'Run \d+: (PASS|FAIL|INCONCLUSIVE).*?frozenReadyMs=(\d+)', line)
        if m and 'CONSOLE' in line:
            pc['res'].append(m.group(1))
            pc['frozen'].append(int(m.group(2)))
    events.sort()
    first = True
    for i, (m, kind, t) in enumerate(events):
        if kind != 'present':
            continue
        nxt = None
        for m2, k2, _ in events[i + 1:]:
            if k2 == 'present':
                break
            if k2 == 'enough':
                nxt = m2
                break
        if first and t == 3:
            first = False
            if nxt is not None:
                pc['startup'].append((nxt - m) / 1000.0)
            else:
                pc['startup'].append(float('nan'))
        elif nxt is not None:
            pc['after'].append((nxt - m) / 1000.0)

print('config', cfg, 'logs', len(paths))
for case in ['single', 'double', 'triple']:
    pc = per_case.get(case)
    if not pc:
        continue
    print('== %s (%d logs)' % (case, pc['logs']))
    print('  SLOW lines: %d, max total %.1f ms' % (pc['slow'], pc['slow_max'] / 1000.0))
    for f in fields:
        if pc['f'][f]:
            print('    %s >1ms: %d, max %.1f ms' % (f, len(pc['f'][f]), max(pc['f'][f])))
    print('  startup delay ms:', ['%.1f' % x for x in pc['startup']])
    print('  after-seek delay ms:', stats(pc['after']))
    print('  page:', {r: pc['res'].count(r) for r in set(pc['res'])}, 'frozenReadyMs', stats(pc['frozen']))
    print('  CLAMPED: %d, max %.1f ms' % (len(pc['clamped']), max(pc['clamped']) if pc['clamped'] else 0))
    print('  seek latency ms:', stats(pc['seek']))
