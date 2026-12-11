"""For each early seeked (FinishSeek ready_state=2), print ms from WMPI::Seek to
it and ms from WMPI::Seek to the next 'completion finished=1' (AVPlayer done)."""
import re, sys, glob
mono = re.compile(r'mono_us=(\d+)')
for pat in sys.argv[1:]:
    rows = []
    for p in sorted(glob.glob(pat)):
        ev = []
        for line in open(p, errors='replace'):
            m = mono.search(line)
            if not m: continue
            t = int(m.group(1))
            if 'WMPI::Seek ' in line: ev.append((t, 'seek'))
            elif 'FinishSeek' in line: ev.append((t, 'fs2' if 'ready_state=2' in line else 'fs3'))
            elif 'completion finished=1' in line: ev.append((t, 'done'))
        ev.sort()
        last_seek = None
        for i, (t, k) in enumerate(ev):
            if k == 'seek': last_seek = t
            if k == 'fs2' and last_seek:
                done = next((t2 for t2, k2 in ev[i:] if k2 == 'done'), None)
                rows.append(((t - last_seek) / 1000.0, (done - last_seek) / 1000.0 if done else None, p.split('/')[-1]))
    print(pat, 'n=%d' % len(rows))
    for r in rows: print('  early_seeked_ms=%.1f avplayer_done_ms=%s %s' % (r[0], '%.1f' % r[1] if r[1] else 'NA', r[2]))
