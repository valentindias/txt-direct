# Découpe une trace usbmon en sessions de capture : commandes avant le flux, commandes de démarrage, commandes d'arrêt.
import struct, sys, json
def load(path, dev):
    f=open(path,'rb'); f.read(24); subs={}; seq=[]
    while True:
        h=f.read(16)
        if len(h)<16: break
        _,_,incl,_=struct.unpack('<IIII',h); d=f.read(incl)
        uid,typ,xt,ep,dv=struct.unpack('<QcBBB',d[:12]); s,us=struct.unpack('<qi',d[16:28]); st,=struct.unpack('<i',d[28:32])
        t=s+us/1e6; fs=d[14:15]; setup=d[40:48]; data=d[64:]
        if dv!=dev: continue
        if xt==2:
            if typ==b'S': subs[uid]=(t,setup,data)
            else:
                if uid not in subs: continue
                t0,su,od=subs.pop(uid); rt,rq,wv,wi,wl=struct.unpack('<BBHHH',su)
                seq.append(dict(t=t0,rt=rt,rq=rq,wv=wv,wi=wi,wl=wl,out=(od if not rt&0x80 else b'').hex(),inn=(data if rt&0x80 else b'').hex()))
        elif xt==3 and typ==b'S': seq.append(dict(t=t,bulk=1))
    return seq
def sessions(seq):
    res=[]; i=0; n=len(seq)
    while i<n:
        j=i
        while j<n and 'bulk' not in seq[j]: j+=1
        if j>=n: break
        pre=[x for x in seq[i:j] if 'rt' in x]
        k=j; last_bulk=j
        while k<n:
            x=seq[k]
            if 'bulk' in x: last_bulk=k
            elif x['rt']==1 and x['rq']==0x0b and x['wv']==0 and x['wi']==3: k+=1; break
            k+=1
        during=[x for x in seq[j:k] if 'rt' in x and not (x['rt']==2 and x['rq']==1)]
        start=[x for x in during if x['t']-seq[j]['t']<0.1]
        stop=[x for x in seq[k:] if 'rt' in x][:0]
        res.append(dict(pre=pre,start=start,tstart=seq[j]['t'],tend=seq[last_bulk]['t']))
        i=k
    return res
if __name__=='__main__':
    seq=load(sys.argv[1], int(sys.argv[2]))
    for s in sessions(seq):
        print(f"session: {len(s['pre'])} cmds avant, {len(s['start'])} au démarrage, durée {s['tend']-s['tstart']:.1f}s")
