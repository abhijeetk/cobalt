# Item 2: which events precede each currentTime block seen by the 10 ms
# background poller ("ctpoll"). Events: actual AVPlayer rate changes
# (setPlaybackRate X with avplayer_rate != X), seek issue on main
# (seekToTime issued / seekTo main queue), seek completion, page pause()/play().
import re, sys
for path in sys.argv[1:]:
    ev, blocks, polls = [], [], 0
    for line in open(path, errors='replace'):
        kv = dict(re.findall(r'(\w+)=(-?[\d.]+)', line))
        if 'PROBE poll ' in line and 'ct_us' in kv and 'start_us' in kv:
            polls += 1
            if int(kv['ct_us']) > 2000:
                blocks.append((int(kv['start_us']), int(kv['ct_us']), float(kv['ct'])))
            continue
        if 'mono_us' not in kv: continue
        m = int(kv['mono_us'])
        if 'setPlaybackRate ' in line:
            new = float(line.split('setPlaybackRate ')[1].split()[0])
            if 'avplayer_rate' in kv and float(kv['avplayer_rate']) != new:
                ev.append((m, 'rate%g' % new))
        elif 'seekTo (main queue)' in line:
            ev.append((m, 'seek(target %gs)' % (int(kv['target_us']) / 1e6)))
        elif 'seekToTime completion' in line:
            ev.append((m, 'completion'))
    ev.sort()
    print('== %s polls=%d blocks>2ms=%d' % (path.split('/')[-1], polls, len(blocks)))
    for s, d, ct in blocks:
        prior = [e for e in ev if e[0] <= s][-3:]
        print('  block %6.1f ms ct=%-9g after: %s' % (d / 1000, ct, ', '.join('%s %+.0f ms' % (e[1], (e[0] - s) / 1000) for e in prior)))
    # events with no block within 150 ms
    for e in ev:
        if e[1] == 'completion': continue
        nb = [b for b in blocks if 0 <= b[0] + b[1] - e[0] <= 250000]
        if not nb: print('  no block within 250 ms after', e[1], 'at', e[0])
