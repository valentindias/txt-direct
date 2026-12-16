# Construit les séquences rejouables : probe (branchement + firmware), entrée composite, entrée S-Vidéo, démarrage du flux.
import struct, sys; sys.argv=['x']
from split_sessions import load
def write(name, cmds):
    out=bytearray(); prev=None; n=0
    for x in cmds:
        gap=0 if prev is None else x['t']-prev; prev=x['t']
        delay=int(min(gap,0.2)*1e6) if gap>0.002 else 0
        rt,rq=x['rt'],x['rq']
        if rt&0x60==0:
            if rt==1 and rq==0x0b: kind=2
            else: continue
        else: kind=1
        d=bytes.fromhex(x['out'])
        out+=struct.pack('<BBBHHHIH',kind,rt,rq,x['wv'],x['wi'],x['wl'],delay,len(d))+d; n+=1
    open(name,'wb').write(out); print(name, n, "commandes")
    return n
co=load('../init.pcap',3); t0=co[0]['t']
fb=next(i for i,x in enumerate(co) if 'bulk' in x)
ctrl=[x for x in co[:fb] if 'rt' in x]
probe=[x for x in ctrl if x['t']-t0<30]
comp=[x for x in ctrl if x['t']-t0>=30]
start=[x for x in co[fb:] if 'rt' in x and not (x['rt']==2 and x['rq']==1) and x['t']-co[fb]['t']<0.1]
sv=load('svideo.pcap',2); s0=sv[0]['t']
sfb=next(i for i,x in enumerate(sv) if 'bulk' in x)
svid=[x for x in sv[:sfb] if 'rt' in x and x['t']-s0>1]   # ignore les 3 lectures de tcpdump au départ
write('probe.seq',probe); write('input0.seq',comp); write('input1.seq',svid); write('start.seq',start)
def key(x): return (x['rq'],x['wv'],x['wi'],x['out'])
import difflib
a=[key(x) for x in comp if x['rt']==0x40]; b=[key(x) for x in svid if x['rt']==0x40]
for op in difflib.SequenceMatcher(None,a,b,autojunk=False).get_opcodes():
    if op[0]!='equal': print(op[0], [f"{w:04x}/{i:04x}={o}" for _,w,i,o in a[op[1]:op[2]]], '->', [f"{w:04x}/{i:04x}={o}" for _,w,i,o in b[op[3]:op[4]]])
