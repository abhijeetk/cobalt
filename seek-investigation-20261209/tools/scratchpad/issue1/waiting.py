"""Per page seek (TL event lines): number of `waiting` events between `seeking`
and `seeked`, split by readyState at `seeked`."""
import re, sys, glob, collections
c = collections.Counter()
for pat in sys.argv[1:]:
    for p in sorted(glob.glob(pat)):
        w = None
        for line in open(p, errors='replace'):
            if 'CONSOLE' not in line or ' event ' not in line: continue
            m = re.search(r'event (\w+) .*readyState=(\d)', line)
            if not m: continue
            ev, rs = m.group(1), m.group(2)
            if ev == 'seeking': w = 0
            elif ev == 'waiting' and w is not None: w += 1
            elif ev == 'seeked' and w is not None:
                c[(pat.split('-')[1], 'seeked_rs=' + rs, 'waiting=%d' % w)] += 1
                w = None
for k in sorted(c): print(k, c[k])
