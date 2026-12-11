# Item 3: when does the item timebase report a new rate after AVPlayer.rate is
# set? Uses "PROBE ratelag after_set" (same thread, right after the setter)
# and "PROBE poll" (5 ms timebase-only poller, logs every rate change).
# Also: after each pause (rate 0) without a seek, the overshoot of the values
# GetInfo (PROBE getinfo ct / tb_t) and StarboardRenderer::GetMediaTime report
# over the final paused position.
import re, sys
for path in sys.argv[1:]:
    sets, after, polls, gi, gmt = [], [], [], [], []
    for line in open(path, errors='replace'):
        kv = dict(re.findall(r'(\w+)=(-?[\d.e]+)', line))
        if 'mono_us' not in kv: continue
        m = int(kv['mono_us'])
        if 'PROBE ratelag after_set' in line:
            after.append((m, float(kv['rate']), float(kv['tb_rate']), float(kv['tb_t']), int(kv['read_us'])))
        elif 'PROBE poll ' in line and 'prev_tb_rate' in kv:
            polls.append((m, float(kv['tb_rate']), float(kv['prev_tb_rate']), float(kv['tb_t'])))
        elif 'setPlaybackRate ' in line and 'avplayer_rate' in kv:
            new = float(line.split('setPlaybackRate ')[1].split()[0])
            if float(kv['avplayer_rate']) != new: sets.append((m, new))
        elif 'PROBE getinfo tb_t=' in line and 'ct' in kv:
            gi.append((m, float(kv['tb_t']), float(kv['ct'])))
        elif 'StarboardRenderer::GetMediaTime' in line and 'sb' in kv:
            gmt.append((m, float(kv['sb'])))
    seeks = []
    for line in open(path, errors='replace'):
        if 'seekTo (main queue)' in line:
            mm = re.search(r'mono_us=(\d+)', line); seeks.append(int(mm.group(1)))
    print('== %s rate changes=%d after_set=%d poll lines=%d' % (path.split('/')[-1], len(sets), len(after), len(polls)))
    for t, new in sets:
        a = [x for x in after if 0 <= x[0] - t < 50000 and x[1] == new]
        p = [x for x in polls if x[0] > t and x[1] == new and x[2] != new]
        a = a[0] if a else None; p = p[0] if p else None
        print('  set rate %g at %d: after_set tb_rate=%s (read %s us); poller sees tb_rate=%g after %s ms (tb_t=%s)' % (
            new, t, a[2] if a else None, a[4] if a else None, new, (p[0] - t) / 1000 if p else None, p[3] if p else None))
    # overshoot after a pause with no seek in the next 2 s
    for t, new in sets:
        if new != 0: continue
        nxt = [s for s in sets if s[0] > t]
        end = nxt[0][0] if nxt else t + 2000000
        if any(t - 20000 <= s <= end for s in seeks): continue
        g = [x for x in gi if t <= x[0] < end]
        h = [x for x in gmt if t <= x[0] < end]
        if not g: continue
        final = g[-1][2]
        print('  pause at %d (no seek): final ct=%.4f max GetInfo ct over final=%.1f ms, max tb_t over final=%.1f ms, max GetMediaTime over final=%s ms, first GetInfo at final ct after %.0f ms' % (
            t, final, (max(x[2] for x in g) - final) * 1000, (max(x[1] for x in g) - final) * 1000,
            '%.1f' % ((max(x[1] for x in h) - final) * 1000) if h else None,
            ([x[0] for x in g if abs(x[2] - final) < 1e-4][0] - t) / 1000))
