"""For PROBE getinfo samples during an in-flight seek (non-zero target), classify
raw tb_t and ct: at target (10 ms), near the pre-seek position (within 1 s of
the last sample before the seek), or other."""
import re, sys
for path in sys.argv[1:]:
    seeks, comps, pr = [], [], []
    for l in open(path, errors='replace'):
        kv = dict(re.findall(r'(\w+)=(-?[\d.e+]+)', l))
        if 'seekTo (caller)' in l: seeks.append((int(kv['mono_us']), int(kv['target_us'])/1e6, int(kv['ticket'])))
        elif 'seekToTime completion' in l: comps.append((int(kv['mono_us']), int(kv['finished']), int(kv['start_ticket'])))
        elif 'PROBE getinfo tb_t' in l: pr.append((int(kv['mono_us']), float(kv['tb_t']), float(kv['ct'])))
    c = {'tb': [0,0,0], 'ct': [0,0,0]}; span=[]
    for i,(m,t,tk) in enumerate(seeks):
        if t == 0: continue
        before=[p for p in pr if p[0]<m]
        if not before: continue
        pre_tb, pre_ct = before[-1][1], before[-1][2]
        nxt = seeks[i+1][0] if i+1<len(seeks) else 1e30
        done=[x[0] for x in comps if x[0]>m and x[1]==1 and x[2]==tk]
        end=min(done[0] if done else nxt, nxt)
        inf=[p for p in pr if m<p[0]<end]
        if inf: span.append(round((inf[-1][0]-m)/1000))
        for _,tb,ct in inf:
            for k,v,pre in (('tb',tb,pre_tb),('ct',ct,pre_ct)):
                c[k][0 if abs(v-t)<0.01 else 1 if abs(v-pre)<1.0 else 2]+=1
    print(path.split('/')[-1], 'tb [target, pre-seek, other]', c['tb'], 'ct', c['ct'], 'last in-flight sample ms after seek', span)
