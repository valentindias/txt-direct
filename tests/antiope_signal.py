"""Antiope de synthèse : pages -> paquets Didon -> lignes VBI du VGB100, avec les défauts d'une cassette.
Ne remplace pas un vrai signal : le codeur suit la norme et la documentation, pas un enregistrement."""
import numpy as np
from teletext.vbi.viterbi import HAMMING

ODD = lambda b: b | (0 if bin(b).count('1') & 1 else 0x80)
ACC = {'é': (0x42, 'e'), 'è': (0x41, 'e'), 'à': (0x41, 'a'), 'ê': (0x43, 'e'), 'ç': (0x4b, 'c'), 'ù': (0x41, 'u'), 'ï': (0x48, 'i')}


def at(r, c=1):
    return [0x1f, 0x40 + r, 0x40 + c] * 2


def esc(*codes):
    return [v for c in codes for v in (0x1b, c, 0x1b, c)]


def txt(s):
    out = []
    for ch in s:
        out += [0x19, ACC[ch][0], ord(ACC[ch][1])] if ch in ACC else [ord(ch)]
    return out


def article(page, codes, y21=0xc, y24=7, link=8):
    head = [int(c, 16) for c in page] + [link, 1, 0b1010, y21, 0, 0, y24]
    return [ODD(1), ODD(0x1e)] + [int(HAMMING[n]) for n in head] + [ODD(c) for c in codes] + [ODD(3), ODD(4)]


def packets(stream, channel='07B'):
    stream = stream + [ODD(0)] * (-len(stream) % 32)
    out = []
    for i in range(0, len(stream), 32):
        pre = [int(c, 16) for c in channel] + [i // 32 % 16, 0xb]
        out.append([int(HAMMING[n]) for n in pre] + stream[i:i + 32])
    return np.array(out, np.uint8)


def signal(pk, rng, cutoff=2.6e6, noise=6.0, jitter=0.15, secam=0.0, clock=0.0, rate=27e6, over=4, bitrate=6203125.0, sync=(0x55, 0x55, 0xe7)):
    """Lignes de 1440 points à partir de 9,78 µs ; données à 10,5 µs (UIT-R BT.653, système A)."""
    bits = np.unpackbits(np.c_[np.tile(np.array(sync, np.uint8), (len(pk), 1)), pk], axis=1, bitorder='little')
    n = 2048 * over
    t = np.arange(n) / (rate * over) - 5e-6 + 132 / 13.5e6
    start = 10.5e-6 + rng.normal(0, jitter, (len(pk), 1)) * 1e-6
    # vitesse de la bande : un écart propre à chaque ligne, plus une lente variation le long de la ligne
    speed = 1 + rng.normal(clock / 2, clock, (len(pk), 1)) if clock else 1.0
    sway = clock * 8e-6 * np.sin(2 * np.pi * (t[None] - start) / 60e-6 + rng.uniform(0, 6.3, (len(pk), 1))) if clock else 0.0
    k = np.floor(((t[None] - start) / speed + sway) * bitrate).astype(int)
    level = np.where((k >= 0) & (k < bits.shape[1]), np.take_along_axis(bits, k.clip(0, bits.shape[1] - 1), 1), 0) * 150.0
    f = np.fft.rfftfreq(n, 1 / (rate * over))
    y = np.fft.irfft(np.fft.rfft(level) * np.exp(-0.5 * (f / cutoff) ** 4) * np.exp(-1j * 0.25 * (f / cutoff) ** 3), n)
    first = int(round(5e-6 * rate)) * over
    y = y[:, first::over][:, :1440]
    y = y + rng.normal(0, noise, y.shape)
    y += secam * np.sin(2 * np.pi * 4.3e6 * np.arange(1440) / rate + rng.uniform(0, 6.3, (len(pk), 1)))
    return np.clip(16 + y, 1, 254).astype(np.uint8)
