import re, sys, glob, os, statistics

D = sys.argv[1]
def kv(line):
    return dict(re.findall(r'(\w[\w+]*)=(-?[\d.]+)', line))

def files(pat):
    return sorted(glob.glob(os.path.join(D, pat)))

print("== A. PROBE getinfo (timebase probe) across getinfo-*.log")
n = 0; mx = {}; sums = 0; ct_over = 0; ct_max = (0, None)
per = {}
steady_n = 0; steady_over2 = 0; steady_max = 0
for f in files('getinfo-*.log'):
    c = 0
    for line in open(f, errors='replace'):
        if 'PROBE getinfo ' not in line: continue
        d = kv(line); c += 1; n += 1
        for k in ('item_us', 'timebase_us', 'tbget_us', 'ct_us'):
            v = int(d[k]); mx[k] = max(mx.get(k, 0), v)
        s = int(d['item_us']) + int(d['timebase_us']) + int(d['tbget_us'])
        sums = max(sums, s)
        ct = int(d['ct_us'])
        if ct > 1000: ct_over += 1
        if ct > ct_max[0]: ct_max = (ct, os.path.basename(f))
        if d.get('tb_rate') == '1':
            steady_n += 1
            diff = abs(float(d['tb_t']) - float(d['ct']))
            if diff > 0.002: steady_over2 += 1
    if c: per[os.path.basename(f)] = c
print("samples", n, "per-file", per)
print("max", mx, "max sum of 3", sums, "ct_us>1000:", ct_over, "ct max", ct_max)
print("tb_rate=1 samples", steady_n, "|tb_t-ct|>2ms:", steady_over2)

print("== B. seek completions finished=1 since_issue_us (getinfo-*.log)")
lat = []; fin0 = 0
for f in files('getinfo-*.log'):
    for line in open(f, errors='replace'):
        if 'seekToTime completion finished=' not in line: continue
        d = kv(line)
        if d['finished'] == '1' and d['target_us'] != '0':
            lat.append(int(d['since_issue_us']))
        elif d['finished'] == '0': fin0 += 1
lat.sort()
print("count(target!=0)", len(lat), "median_ms", statistics.median(lat)/1000 if lat else None, "max_ms", max(lat)/1000 if lat else None, "min_ms", min(lat)/1000 if lat else None, "finished=0:", fin0)
lat_all = []
for f in files('getinfo-*.log'):
    for line in open(f, errors='replace'):
        if 'seekToTime completion finished=1' in line:
            lat_all.append(int(kv(line)['since_issue_us']))
print("all finished=1 incl target 0:", len(lat_all), "median_ms", statistics.median(lat_all)/1000, "max_ms", max(lat_all)/1000)

print("== C. SLOW lines per getinfo log: count, max currentTime_us, max frames+date_us")
for f in files('getinfo-*.log'):
    c = 0; mct = 0; mdt = 0
    for line in open(f, errors='replace'):
        if 'SbPlayerGetInfo SLOW' not in line: continue
        d = kv(line); c += 1
        mct = max(mct, int(d['currentTime_us'])); mdt = max(mdt, int(d['frames+date_us']))
    print(os.path.basename(f), c, mct, mdt)

print("== D. getinfo-first")
for f in files('getinfo-*.log'):
    r = {}
    for line in open(f, errors='replace'):
        if 'PROBE getinfo-first' not in line: continue
        what = re.search(r'what=(\w+)', line).group(1); d = kv(line)
        a = r.setdefault(what, [0, 0, 0])
        a[0] += 1; a[1] = max(a[1], int(d['first_us'])); a[2] = max(a[2], int(d['then_ct_us']))
    if r: print(os.path.basename(f), r, "(count,max first_us,max then_ct_us)")

print("== E. main read")
for f in files('getinfo-*.log'):
    r = {}
    for line in open(f, errors='replace'):
        if 'PROBE main read' not in line: continue
        where = re.search(r'where=(\w+)', line).group(1); d = kv(line)
        a = r.setdefault(where, [0, 10**9, 0, 10**9, 0])
        a[0] += 1
        ct = int(d['ct_us']); dt = int(d['date_us'])
        a[1] = min(a[1], ct); a[2] = max(a[2], ct); a[3] = min(a[3], dt); a[4] = max(a[4], dt)
    if r: print(os.path.basename(f), r, "(count,min ct,max ct,min date,max date)")

print("== F. observer reads")
for f in files('getinfo-*.log'):
    c = 0; mct = 0; mdt = 0; msr = 0; mainc = 0
    for line in open(f, errors='replace'):
        if 'PROBE observer' not in line: continue
        d = kv(line); c += 1
        mct = max(mct, int(d['ct_us'])); mdt = max(mdt, int(d['date_us'])); msr = max(msr, int(d['status_rate_us']))
        if d.get('main') == '1': mainc += 1
    if c: print(os.path.basename(f), "n", c, "max ct_us", mct, "max date_us", mdt, "max status_rate_us", msr, "main=1:", mainc)

print("== G. extrainfo")
mb = 0; nb = 0
for f in files('getinfo-*.log'):
    for line in open(f, errors='replace'):
        if 'PROBE extrainfo' in line:
            nb += 1; mb = max(mb, int(kv(line)['bufferRange_us']))
print("extrainfo lines", nb, "max bufferRange_us", mb)

print("== H. actionAtItemEnd")
c = {}
for f in files('getinfo-*.log'):
    for line in open(f, errors='replace'):
        m = re.search(r'PROBE actionAtItemEnd=(\d)', line)
        if m: c.setdefault(os.path.basename(f), []).append(m.group(1))
print(len(c), "logs with the line;", c)
print("logs total", len(files('getinfo-*.log')))

print("== I. page results")
for f in files('getinfo-*.log'):
    fr = []; p = 0; fl = 0; cl = 0
    for line in open(f, errors='replace'):
        if '[SeekTicketTest] Run' in line:
            m = re.search(r'frozenReadyMs=(\d+)', line)
            if m: fr.append(int(m.group(1)))
            if ': PASS' in line: p += 1
            if ': FAIL' in line: fl += 1
        if 'CLAMPED' in line: cl += 1
    print(os.path.basename(f), "PASS", p, "FAIL", fl, "frozenReadyMs", fr, "CLAMPED", cl)
