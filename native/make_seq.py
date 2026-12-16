# Convertit seq.json (capture usbmon) en séquence binaire rejouable : tout jusqu'au premier transfert bulk VBI.
import json, struct
seq=json.load(open('seq.json'))
first_bulk=next(i for i,x in enumerate(seq) if 'bulk' in x)
out=bytearray(); prev_t=None; n=0
for x in seq[:first_bulk]:
    if 'rt' not in x: continue
    gap = 0 if prev_t is None else x['t']-prev_t
    prev_t = x['t']
    delay = int(min(gap,0.2)*1e6) if gap>0.002 else 0
    rt,rq,wv,wi,wl=x['rt'],x['rq'],x['wv'],x['wi'],x['wl']
    if rt&0x60==0:
        if rt==0x01 and rq==0x0b: kind=2          # SET_INTERFACE → libusb_set_interface_alt_setting
        else: continue                            # descripteurs, SET_CONFIGURATION : gérés par macOS
    else: kind=1
    data=bytes.fromhex(x['out'])
    out+=struct.pack('<BBBHHHIH',kind,rt,rq,wv,wi,wl,delay,len(data))+data; n+=1
open('init.seq','wb').write(out); print(n,"commandes,",len(out),"octets")
