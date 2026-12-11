"""Issue 3 (relabelled Presenting) per set of logs.

Usage: python3 -I analyze_issue3.py <glob>...
Counts `seekToTime completion finished=0` lines, how many were followed by a
Presenting (`updatePlayerState state=2`) before the next completion or seek
(relabelled), Presenting reports per ticket (duplicates), and Presenting for a
ticket before that ticket's own finished=1 completion (early).
"""
import glob, re, sys
kv_re = re.compile(r'(\w+)=(-?\d+)')
tot = {'logs': 0, 'fin0': 0, 'relabelled': 0, 'dup_tickets': 0, 'early': 0, 'presenting': 0}
for g in sys.argv[1:]:
    for p in sorted(glob.glob(g)):
        tot['logs'] += 1
        ev = []
        for l in open(p, errors='replace'):
            if '[ABHIJEET][SEEK]' not in l:
                continue
            kv = dict(kv_re.findall(l))
            if 'seekToTime completion' in l:
                ev.append(('c', int(kv['finished']), int(kv['start_ticket'])))
            elif 'updatePlayerState state=' in l:
                ev.append(('u', int(kv['state']), int(kv['ticket'])))
            elif 'setCurrentMediaTime target_us' in l:
                ev.append(('s', 0, int(kv['ticket'])))
        pres = {}
        done = set()
        for i, e in enumerate(ev):
            if e[0] == 'c':
                if e[1] == 1:
                    done.add(e[2])
                if e[1] == 0:
                    tot['fin0'] += 1
                    for f in ev[i + 1:]:
                        if f[0] in 'cs':
                            break
                        if f[0] == 'u' and f[1] == 2:
                            tot['relabelled'] += 1
                            break
            elif e[0] == 'u' and e[1] == 2:
                tot['presenting'] += 1
                pres[e[2]] = pres.get(e[2], 0) + 1
                if e[2] not in done:
                    tot['early'] += 1
        tot['dup_tickets'] += sum(1 for v in pres.values() if v > 1)
print(tot)
