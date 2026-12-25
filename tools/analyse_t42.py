#!/usr/bin/env python3
"""Qualité d'une capture : python tools/analyse_t42.py capture.t42 [autre.t42…]   (numpy requis, ex. tt-venv/bin/python)

Repères : 16 à 26 paquets par image sur une bonne cassette ; rangées 1 à 24 remplies à peu près également.
Beaucoup de paquets en rangées 2, 3 et 29 seulement = lignes de mire prises pour du télétexte."""
import re
import sys

import numpy as np

HAM = {v: i for i, v in enumerate([0x15, 2, 0x49, 0x5e, 0x64, 0x73, 0x38, 0x2f, 0xd0, 0xc7, 0x8c, 0x9b, 0xa1, 0xb6, 0xfd, 0xea])}


def texte(octets):
    return ''.join(chr(c) if 32 <= c < 127 else ' ' for c in octets)


for f in sys.argv[1:]:
    a = np.fromfile(f, np.uint8)
    a = a[:len(a) // 42 * 42].reshape(-1, 42)
    t = a[:, 2:] & 127
    rangee = np.array([(HAM.get(x, 0) | HAM.get(y, 0) << 4) >> 3 for x, y in a[:, :2]], int)
    parasites = sum(x.tobytes().hex() in ('fdfd', '2f02') for x in a[:, :2])
    entetes = [texte(x[8:]) for x, r in zip(t, rangee) if r == 0]
    print(f'## {f}\n   paquets {len(a)} | parasites fréquents {parasites} | en-têtes {len(entetes)}'
          f' (heure lisible : {sum(bool(re.search(r"[0-9]{2}:[0-9]{2}:[0-9]{2}", h)) for h in entetes)})')
    print('   par rangée 0-31 :', [int((rangee == k).sum()) for k in range(32)])
    for h in entetes[::max(1, len(entetes) // 5)][:5]:
        print('   en-tête |' + h)
    propres = [texte(x) for x in t if sum(chr(c).isalpha() or c == 32 for c in x) >= 37 and len(set(x)) > 11]
    print('   lignes de texte propre :', len(propres))
    for x in propres[::max(1, len(propres) // 8)][:8]:
        print('     ', x)
