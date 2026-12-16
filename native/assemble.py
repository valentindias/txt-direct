# Reconstitue les images VBI (36 lignes × 1440 octets = 51840) à partir du flux bulk brut du CX23102.
import sys, re
W=1440; L=18
def frames(d):
    f1=[None]*L; f2=[None]*L; n1=n2=0; prev=None
    for m in re.finditer(rb'\xff\x00\x00([\x20\x60])', d):
        fld = 1 if m.group(1)==b'\x20' else 2
        if prev==2 and fld==1:
            yield f1, f2
            f1=[None]*L; f2=[None]*L; n1=n2=0
        prev=fld
        start=m.end(); line=d[start:start+W]
        # ligne interrompue par un autre code SAV/EAV → on garde la partie reçue
        cut=line.find(b'\xff\x00\x00')
        if cut>=0: line=line[:cut]
        line=line.ljust(W,b'\x80')  # complète une ligne partielle par du « noir »
        if fld==1 and n1<L: f1[n1]=line; n1+=1
        elif fld==2 and n2<L: f2[n2]=line; n2+=1
    yield f1, f2
if __name__=='__main__':
    d=open(sys.argv[1],'rb').read()
    out=open(sys.argv[2],'wb'); n=0; full=0
    for f1,f2 in frames(d):
        lines=[x or b'\x80'*W for x in f1+f2]
        if all(f1) and all(f2): full+=1
        out.write(b''.join(lines)); n+=1
    print(n,"images,",full,"complètes")
