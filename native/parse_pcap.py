import struct, sys, collections, json
f=open(sys.argv[1],'rb'); gh=f.read(24)
magic,=struct.unpack('<I',gh[:4]); lt,=struct.unpack('<I',gh[20:24])
assert magic==0xa1b2c3d4, hex(magic)
ev=[]
while True:
    h=f.read(16)
    if len(h)<16: break
    ts,tu,incl,orig=struct.unpack('<IIII',h); d=f.read(incl)
    if lt==220: hdr,data=d[:64],d[64:]
    else: hdr,data=d[:48],d[48:]
    uid,typ,xt,ep,dev,bus,fs,fd,s,us,st,ln,lc=struct.unpack('<QcBBBHccqiiII',hdr[:40])
    setup=hdr[40:48]
    ev.append(dict(id=uid,t=s+us/1e6,typ=typ.decode(),xt=xt,ep=ep,dev=dev,st=st,ln=ln,setup=setup if fs==b'\0' else None,data=data))
print("linktype",lt,"events",len(ev))
c=collections.Counter((e['typ'],e['xt'],hex(e['ep']),e['dev']) for e in ev)
for k,v in sorted(c.items()): print(k,v)

# séquence des transferts de contrôle du périphérique 3
subs={}
seq=[]
for e in ev:
    if e['dev']!=3: continue
    if e['xt']==2:
        if e['typ']=='S': subs[e['id']]=e
        else:
            s=subs.pop(e['id'],None)
            if not s: continue
            rt,rq,wv,wi,wl=struct.unpack('<BBHHH',s['setup'])
            out = s['data'] if not rt&0x80 else b''
            inn = e['data'] if rt&0x80 else b''
            seq.append(dict(t=s['t'],rt=rt,rq=rq,wv=wv,wi=wi,wl=wl,out=out.hex(),inn=inn.hex(),st=e['st']))
    elif e['xt']==3 and e['typ']=='S':
        seq.append(dict(t=e['t'],bulk=hex(e['ep']),ln=e['ln']))
json.dump(seq,open('seq.json','w'))
t0=seq[0]['t']
c2=collections.Counter((hex(x['rt']),hex(x['rq'])) for x in seq if 'rt' in x)
print(c2)
prev=None
for x in seq:
    if 'rt' in x and x['rt']&0x60==0:  # standard requests
        print(f"{x['t']-t0:7.3f} STD rt={x['rt']:#x} rq={x['rq']:#x} wv={x['wv']:#x} wi={x['wi']:#x} st={x['st']}")
fb=[x for x in seq if 'bulk' in x]
print("premier bulk à", round(fb[0]['t']-t0,3), "taille", fb[0]['ln'], "nb", len(fb))
ctrl_after=[x for x in seq if 'rt' in x and x['t']>fb[0]['t']]
print("contrôles après début bulk:", len(ctrl_after))
