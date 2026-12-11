import re, sys
# For each observer callback, find the latest seekTo before it and whether the
# finished=1 completion for that ticket already ran. Report callbacks after
# completion whose t is far from the target and before playback moved on.
for path in sys.argv[1:]:
    ev = []
    for line in open(path, errors='replace'):
        kv = dict(re.findall(r'(\w+)=(-?[\d.e+]+)', line))
        if 'mono_us' not in kv: continue
        m = int(kv['mono_us'])
        if 'seekTo (caller)' in line: ev.append((m, 'seek', int(kv['target_us'])/1e6, int(kv['ticket'])))
        elif 'seekToTime completion' in line: ev.append((m, 'comp', int(kv['finished']), int(kv['start_ticket'])))
        elif 'PROBE observer' in line: ev.append((m, 'obs', float(kv['t']), int(kv['tcs']), float(kv['rate'])))
    ev.sort()
    cur = None; done = False; first_after = []; stale_after = 0; during = []
    for e in ev:
        if e[1] == 'seek': cur = e; done = False; continue
        if e[1] == 'comp' and cur and e[2] == 1 and e[3] == cur[3]: done = True; tdone = e[0]; continue
        if e[1] == 'obs' and cur:
            off = e[2] - cur[2]
            if not done:
                during.append('%.3f/tcs%d' % (off, e[3]))
            else:
                if off < -0.01 or off > 5: stale_after += 1
                if len(first_after) < 50 and e[0] - tdone < 300000:
                    first_after.append('%+.3fs tcs=%d dt=%dms' % (off, e[3], (e[0]-tdone)/1000))
    print(path.split('/')[-1])
    print('  callbacks during seek (t - target / tcs):', during[:24])
    print('  first callbacks after finished completion:', first_after[:12])
    print('  callbacks after completion that are off target (<-10ms or >5s):', stale_after)
