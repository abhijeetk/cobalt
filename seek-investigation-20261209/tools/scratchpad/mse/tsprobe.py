import sys,struct
d=open(sys.argv[1],'rb').read()
pmt=None;streams={};pes={}
def ts(b):
    return ((b[0]>>1)&7)<<30 | (b[1]<<22) | ((b[2]>>1)<<15) | (b[3]<<7) | (b[4]>>1)
out=[]
for i in range(0,len(d)-187,188):
    p=d[i:i+188]; assert p[0]==0x47
    pusi=p[1]&0x40; pid=((p[1]&0x1f)<<8)|p[2]; afc=(p[3]>>4)&3; o=4
    if afc&2: o+=1+p[4]
    if not afc&1: continue
    pl=p[o:]
    if pid==0 and pusi:
        pl=pl[1+pl[0]:]; pmt=((pl[10]&0x1f)<<8)|pl[11]
    elif pid==pmt and pusi:
        pl=pl[1+pl[0]:]; sl=((pl[1]&0xf)<<8)|pl[2]; pil=((pl[10]&0xf)<<8)|pl[11]; j=12+pil
        while j<3+sl-4:
            st=pl[j]; ep=((pl[j+1]&0x1f)<<8)|pl[j+2]; el=((pl[j+3]&0xf)<<8)|pl[j+4]; streams[ep]=st; j+=5+el
    elif pid in streams and pusi:
        fl=pl[7]; pts=ts(pl[9:14]) if fl&0x80 else None; dts=ts(pl[14:19]) if fl&0x40 else pts
        hl=pl[8]; first=pl[9+hl:9+hl+8]
        out.append((pid,streams[pid],pts,dts,first.hex()))
print(streams)
for x in out[:14]: print(x)
v=[x for x in out if x[1]==0x1b]; a=[x for x in out if x[1]==0x0f]
print('video pes',len(v),'audio pes',len(a),'bframes', sum(1 for x in v if x[2]!=x[3]))
print('v first pts/dts',v[0][2],v[0][3],'a first',a[0][2])
