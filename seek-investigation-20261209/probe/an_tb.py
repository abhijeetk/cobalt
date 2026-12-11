import re, sys
for path in sys.argv[1:]:
    seeks = []  # (mono, target, ticket)
    comps = []  # (mono, finished, start_ticket, cur_ticket)
    probes = []
    for line in open(path, errors='replace'):
        kv = dict(re.findall(r'(\w+)=(-?[\d.]+)', line))
        if 'seekTo (caller)' in line:
            seeks.append((int(kv['mono_us']), int(kv['target_us']) / 1e6, int(kv['ticket'])))
        elif 'seekToTime completion' in line:
            comps.append((int(kv['mono_us']), int(kv['finished']), int(kv['start_ticket']), int(kv['cur_ticket'])))
        elif 'PROBE getinfo' in line:
            probes.append({k: float(v) for k, v in kv.items()})
    mx = {k: max(p[k] for p in probes) for k in ('item_us', 'timebase_us', 'tbget_us', 'ct_us')}
    # Classify probe samples taken while a seek is in flight: after the last
    # seekTo and before the finished=1 completion of the latest ticket.
    stale_tb = stale_ct = at_target_tb = at_target_ct = inflight = 0
    neg = []
    for p in probes:
        m = p['mono_us']
        prior = [s for s in seeks if s[0] < m]
        if not prior:
            continue
        s = prior[-1]
        done = [c for c in comps if c[0] > s[0] and c[0] < m and c[1] == 1 and c[2] == s[2]]
        if done:
            # first samples after completion: tb below target?
            if m - done[0][0] < 300000 and p['tb_t'] < s[1] - 0.0005:
                neg.append(round((s[1] - p['tb_t']) * 1000, 1))
            continue
        inflight += 1
        if abs(p['tb_t'] - s[1]) < 0.01: at_target_tb += 1
        else: stale_tb += 1
        if abs(p['ct'] - s[1]) < 0.01: at_target_ct += 1
        else: stale_ct += 1
    print(path.split('/')[-1], 'samples', len(probes), 'max', mx)
    print('  in-flight samples', inflight, 'tb at target', at_target_tb, 'tb not target', stale_tb,
          '| ct at target', at_target_ct, 'ct not target', stale_ct)
    print('  tb below target right after completion (ms):', neg[:20], 'count', len(neg))
