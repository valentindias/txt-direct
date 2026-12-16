# Séquences du Hauppauge WinTV USB-Live 2 (2040:c200), dérivées de celles du VGB100 (même puce CX23102).
# D'après le pilote Linux (cx231xx-cards.c), la seule différence en S-Vidéo est la broche de chrominance :
# VIN_1_2 (USB-Live 2) au lieu de la valeur par défaut gardée sur le VGB100 → ADC_INPUT_CH2 (AFE 0x60,
# registre 0x48) bits [5:4] = 0. Écrite en lecture-modification-écriture (type 3 : masque, valeur).
# Le composite (VIN_2_1) est identique ; les autres séquences sont reprises telles quelles par vgbcapture.
import struct, os
os.chdir(os.path.dirname(os.path.abspath(__file__)))
HD = '<BBBHHHIH'
def read(fn):
    b = open(fn, 'rb').read(); i = 0; out = []
    while i < len(b):
        h = struct.unpack_from(HD, b, i); i += struct.calcsize(HD)
        out.append((h, b[i:i + h[7]])); i += h[7]
    return out
def write(fn, recs):
    open(fn, 'wb').write(b''.join(struct.pack(HD, *h) + d for h, d in recs))
recs = read('input1.seq')
# après l'écriture de ADC_INPUT_CH1 (AFE 0x60, registre 0x28)
k = max(i for i, (h, d) in enumerate(recs) if h[1] == 0x40 and h[3] >> 8 == 0x60 and h[4] == 0x28) + 1
recs.insert(k, ((3, 0x40, 0x00, 0x6029, 0x0048, 1, 0, 2), bytes([0x30, 0x00])))
os.makedirs('usblive2', exist_ok=True)
write('usblive2/input1.seq', recs)
print('usblive2/input1.seq :', len(recs), 'commandes (dont réglage chrominance en', k, ')')
