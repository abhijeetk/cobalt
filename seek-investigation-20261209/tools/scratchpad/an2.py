import re, sys, os
# Steady state |tb - ct| and dip duration, using the same in-flight rule as
# probe/an_tb.py (after last "seekTo (caller)", before finished=1 completion
# of that ticket).
tot_rate1 = 0; tot_steady = 0; over2 = 0; over2_dip = 0; worst_steady = 0
dip_durs = []; dip_max = 0
stale_obs = 0; play_obs = 0
for path in sys.argv[1:]:
    seeks = []; comps = []; probes = []; obs = []
    for line in open(path, errors='replace'):
        kv = dict(re.findall(r'(\w+)=(-?[\d.e+]+)', line))
        if 'mono_us' not in kv: continue
        m = int(kv['mono_us'])
        if 'seekTo (caller)' in line:
            seeks.append((m, int(kv['target_us']) / 1e6, int(kv['ticket'])))
        elif 'seekToTime completion' in line:
            comps.append((m, int(kv['finished']), int(kv['start_ticket'])))
        elif 'PROBE getinfo ' in line:
            probes.append((m, float(kv['tb_t']), float(kv['tb_rate']), float(kv['ct'])))
        elif 'PROBE observer' in line:
            obs.append((m, float(kv['t'])))
    last_below = {}
    for (m, tb, rate, ct) in probes:
        prior = [s for s in seeks if s[0] < m]
        state = 'nopre'; s = None; done = None
        if prior:
            s = prior[-1]
            d = [c for c in comps if s[0] < c[0] < m and c[1] == 1 and c[2] == s[2]]
            if not d:
                continue  # in flight
            done = d[0]
        if rate != 1:
            continue
        tot_rate1 += 1
        diff = abs(tb - ct)
        if done and m - done[0] < 300000:
            if diff > 0.002: over2_dip += 1
            if s and tb < s[1] - 0.0005:
                key = (path, done[0])
                last_below[key] = m - done[0]
                dip_max = max(dip_max, (s[1] - tb) * 1000)
            continue
        tot_steady += 1
        worst_steady = max(worst_steady, diff)
        if diff > 0.002: over2 += 1; print("steady outlier", os.path.basename(path), m, tb, ct, s, done)
    dip_durs += list(last_below.values())
    # observer callbacks after a finished completion and before the next seek,
    # whose t is below the target by >10 ms (stale) .
    for (m, t) in obs:
        prior = [s for s in seeks if s[0] < m]
        if not prior: continue
        s = prior[-1]
        d = [c for c in comps if s[0] < c[0] < m and c[1] == 1 and c[2] == s[2]]
        if not d: continue
        if t < s[1] - 0.01: stale_obs += 1; print('stale obs', os.path.basename(path), m, t, s[1], 'since_comp_ms', (m - d[0][0]) / 1000)
print('rate=1 samples not in flight', tot_rate1)
print(' within 300 ms after completion: |tb-ct|>2ms', over2_dip)
print(' steady (rest):', tot_steady, '|tb-ct|>2ms:', over2, 'worst_ms', round(worst_steady * 1000, 3))
print('dip: last sample below target after completion (ms):', sorted(round(x / 1000) for x in dip_durs), 'max depth ms', round(dip_max, 1))
print('stale observer callbacks after completion:', stale_obs)
