# Antiope / Didon (teletext system A of ITU-R BT.653) for TXT-DIRECT (GPL-3.0, like the rest of vhs-teletext).
#
# Reference: TDF, "Didon-Antiope, specifications techniques, norme L", document 1.82, version D2 A4-2, September 1981
# (chapters and sections quoted below). Scan: https://archives.doctsf.com/documents/feuilleter_document.php?num_doc=129627
# Its pages 18 and 19 (screen initialisation, cursor movements: ch. 3 sec. 5) are missing from the scan.
#
# Line   : 6.203125 Mbit/s (397 x line frequency), 320 bits = clock run-in 55 55, framing code E7, 37 bytes.
# Packet : channel address (3), continuity index (1), format (1), all Hamming 8/4, then up to 32 data bytes.
# Page   : an "article" SOH RS <Hamming header> <videotex codes> ETX EOT spread over the packets of a channel.
# Every byte of a page packet, Hamming included, has odd parity: the Viterbi search relies on it for the whole line.
#
#     python -m teletext.antiope capture.vbi output-folder
#
# Packets are kept in a .didon file: 37 bytes each, in the order received. The .npz file next to it holds the time and
# the residual of each one: without it, the pages of a badly damaged tape cannot be assembled.

import argparse
import html
import json
import multiprocessing
import os
import pathlib
import re
import shutil
import signal
import sys
import time
import unicodedata
from collections import Counter, defaultdict

import numpy as np

from .vbi.viterbi import (FROM_A, FROM_B, HAMMING, HAMMING_BITS, ISNEAR, MEM, NEAR, FAR, NIBBLE, NS, RESPONSE, WORD_BITS)

BITRATE = 6203125.0
SYNC = np.unpackbits(np.array([0x55, 0x55, 0xe7], np.uint8), bitorder='little')
SIZE = 37                       # bytes after the framing code
NBITS = 24 + 8 * SIZE
LENGTHS = (0, 1, 2, 3, 4, 8, 12, 16, 20, 24, 28, 32, 36, 40, 44, 48)     # data bytes for each format code

# capture formats: sample rate, samples per line, lines per frame, range where the line may start (samples)
CARDS = {
    'cx231xx': (27000000.0, 1440, 36, (-24, 64)),    # FR3 on a VGB100: the run-in begins before the first sample
    'bt8x8': (35468950.0, 2048, 32, (40, 200)),
}
SURE = 0.8                      # likeness that ordinary teletext does not reach (0.77 at most in 6000 lines)
LIKENESS = 0.75                 # likeness to run-in + framing code below which a line is not Didon
SHORTEST = 8                    # data bytes always checked, so that a few bits are never enough to accept a line
CLOCKS = 0.003, 0.006, 0.0015, 0.0045, 0.0075, -0.0015, -0.003     # speeds tried for each line, around the nominal one
CLEAN = 0.15                    # residual under which a line is not worth another try
REJECT = 0.36                   # residual above which a line is not Didon or not readable (ordinary teletext: 0.37 and more)

ODD = np.array([bin(i).count('1') & 1 for i in range(256)], bool)
# Hamming 8/4 with single-error correction, -1 when two bits are wrong
NIBBLE1 = NIBBLE.copy()
for _i, _c in enumerate(HAMMING):
    for _b in range(8):
        NIBBLE1[_c ^ (1 << _b)] = _i


# ------------------------------------------------------------------ signal -> packets

def lowpass(lines, rate, cutoff=4.0e6, taps=31):
    """Removes the noise and the SECAM subcarriers above the data band."""
    n = np.arange(taps) - taps // 2
    k = np.sinc(2 * cutoff / rate * n) * np.hamming(taps)
    k /= k.sum()
    size = lines.shape[1] + 2 * taps
    padded = np.pad(lines, ((0, 0), (taps, taps)), 'edge')
    out = np.fft.irfft(np.fft.rfft(padded, size * 2) * np.fft.rfft(k, size * 2), size * 2)
    return out[:, taps + taps // 2:][:, :lines.shape[1]].astype(np.float32)


def sample_bits(cumulated, starts, width, count):
    """Mean of each bit, for lines starting at the given (fractional) samples."""
    edges = starts[:, None] + np.arange(count + 1) * width
    edges = np.clip(edges, 0, cumulated.shape[1] - 1.001)
    i = edges.astype(int)
    r = np.arange(len(cumulated))[:, None]
    f = edges - i
    v = cumulated[r, i] * (1 - f) + cumulated[r, i + 1] * f
    return (np.diff(v, axis=1) / width).astype(np.float32)


KNOTS = np.maximum(0, 1 - np.abs(np.arange(NBITS + 1)[:, None] - np.linspace(0, NBITS, 9)) / (NBITS / 8))
KNOTS[NBITS] = KNOTS[NBITS - 1]


def sample_edges(cumulated, edges):
    """Mean of each bit, given the samples where each one starts and ends."""
    e = np.clip(edges, 0, cumulated.shape[1] - 1.001)
    i = e.astype(int)
    r = np.arange(len(cumulated))[:, None]
    f = e - i
    v = cumulated[r, i] * (1 - f) + cumulated[r, i + 1] * f
    return (np.diff(v, axis=1) / np.maximum(np.diff(edges, axis=1), 1e-3)).astype(np.float32)


def design(bits):
    a, b = FAR
    p = np.pad(bits.astype(np.float32) * 2 - 1, ((0, 0), (b, -a)), constant_values=-1)
    return np.lib.stride_tricks.sliding_window_view(p, b - a + 1, axis=1)[:, :bits.shape[1], ::-1]


def line_bits(packets):
    return np.concatenate([np.tile(SYNC, (len(packets), 1)), np.unpackbits(packets, axis=1, bitorder='little')], 1)


START = sum(int(SYNC[23 - j]) << j for j in range(MEM))


def viterbi(y, h):
    """Most likely packets given the near response h, every byte having odd parity."""
    n = len(y)
    pred = (WORD_BITS @ h[:-1] + h[-1]).astype(np.float32)[:, None]
    yt = y.T
    cost = np.full((2 * NS, n), 1e9, np.float32)
    cost[START * 2] = 0
    last = NBITS - NEAR[0]
    choice = np.empty((last, 2 * NS, n), bool)
    for i in range(24, last):
        if i > 24 and i % 8 == 0 and i <= NBITS:        # end of a byte: only odd parity survives
            odd = cost[1::2].copy()
            cost[:] = 1e9
            cost[0::2] = odd
        a, b = cost[FROM_A], cost[FROM_B]
        k = i + NEAR[0]
        if k < NBITS:
            e = (yt[k] - pred) ** 2
            a += np.repeat(e[:NS], 2, axis=0)
            b += np.repeat(e[NS:], 2, axis=0)
        choice[i] = b < a
        cost = np.minimum(a, b)
    state = cost.argmin(0)
    s, p = state >> 1, state & 1
    out = np.zeros((n, last), np.uint8)
    r = np.arange(n)
    for i in range(last - 1, 23, -1):
        bit = s & 1
        out[:, i] = bit
        old = choice[i, s * 2 + p, r]
        s, p = (s >> 1) | (old * (NS >> 1)), p ^ bit
        if i > 24 and i % 8 == 0 and i <= NBITS:
            p = np.ones(n, int)
    return np.packbits(out[:, 24:NBITS], axis=1, bitorder='little')


def fix_prefix(y, packets, h):
    """Each of the 5 prefix bytes: the best of the 16 Hamming words, its neighbours being kept."""
    lo, hi = NEAR
    for j in range(5):
        k = 24 + 8 * j
        errors = []
        for word in HAMMING:
            trial = packets.copy()
            trial[:, j] = word
            bits = line_bits(trial[:, :8]).astype(np.float32) * 2 - 1
            win = np.arange(k + lo, k + 8 + hi)
            pred = sum(bits[:, win - m] * h[m - lo] for m in range(lo, hi + 1)) + h[-1]
            errors.append(((y[:, win] - pred) ** 2).sum(1))
        packets[:, j] = HAMMING[np.argmin(errors, axis=0)]


def data_end(packets):
    """Last bit of the data: after a short packet the line goes back to black."""
    size = np.array(LENGTHS)[NIBBLE[packets[:, 4]]]
    return np.where(size > 32, NBITS - 4, np.minimum(24 + 8 * (5 + np.maximum(size, SHORTEST)), NBITS - 4))


def useful_residual(error, packets):
    keep = (np.arange(NBITS) >= 24) & (np.arange(NBITS) < data_end(packets)[:, None])
    count = keep.sum(1)
    mean = (error * keep).sum(1) / count
    return np.sqrt((((error - mean[:, None]) ** 2) * keep).sum(1) / count)


class Demodulator(object):
    """Finds the Didon lines of a block of raw lines and reads them; follows the response of the tape."""

    def __init__(self, rate, start_range):
        self.rate, self.start_range = rate, start_range
        self.width = rate / BITRATE
        self.h = RESPONSE.copy()
        size = len(self.h)
        self.xx, self.xy = np.zeros((size, size)), np.zeros(size)

    def align(self, cumulated):
        bits = np.concatenate([SYNC, np.zeros(16, np.uint8)])[None]
        part = slice(2, 23)
        ref = (design(bits)[0] @ RESPONSE[:-1])[part]
        ref = ref - ref.mean()
        ref /= np.sqrt((ref ** 2).sum())
        starts = np.arange(self.start_range[0], self.start_range[1], self.width / 8)
        scores = []
        for s in starts:
            v = sample_bits(cumulated, np.full(len(cumulated), s), self.width, 23)[:, part]
            v = v - v.mean(1, keepdims=True)
            scores.append(v @ ref / np.sqrt((v ** 2).sum(1) + 50.0))
        scores = np.array(scores)
        best = scores.argmax(0).clip(1, len(starts) - 2)
        r = np.arange(scores.shape[1])
        a, b, c = scores[best - 1, r], scores[best, r], scores[best + 1, r]
        shift = np.clip((a - c) / (2 * np.minimum(a - 2 * b + c, -1e-9)), -1, 1)
        return starts[best] + shift * self.width / 8, b

    def decode(self, raw):
        """raw: lines x samples. Returns the indices of the lines read and their packets."""
        x = lowpass(raw.astype(np.float32), self.rate)
        cumulated = np.pad(np.cumsum(x.astype(np.float64), axis=1), ((0, 0), (1, 0)))
        starts, likeness = self.align(cumulated)
        found = np.where(likeness > LIKENESS)[0]
        if not len(found):
            return found, np.zeros((0, SIZE), np.uint8)
        cumulated, starts = cumulated[found], starts[found]
        sure = likeness[found] > SURE           # the response is only learnt from these
        edges = starts[:, None] + np.arange(NBITS + 1) * self.width
        x = sample_edges(cumulated, edges)
        packets, residual, z = self._run(x)
        self._try_clocks(cumulated, starts, sure, edges, packets, residual, z)
        x = sample_edges(cumulated, edges)
        for _ in range(2):
            self._learn(packets, residual, z, sure)
            packets, residual, z = self._run(x)
        self._try_clocks(cumulated, starts, sure, edges, packets, residual, z)
        for _ in range(4):
            if not self._follow(cumulated, sure, edges, packets, residual, z):
                break
        good = residual < np.where(sure, REJECT, REJECT - 0.06)
        self.residual = residual[good]
        return found[good], packets[good]

    def _improve(self, lines, cumulated, trial, edges, packets, residual, z):
        """Keeps the trial positions of the bits where the line reads better."""
        p, r, y = self._run(sample_edges(cumulated[lines], trial))
        better = r < residual[lines] - 1e-3
        k = lines[better]
        edges[k], packets[k], residual[k], z[k] = trial[better], p[better], r[better], y[better]
        return len(k)

    def _try_clocks(self, cumulated, starts, sure, edges, packets, residual, z):
        """A video recorder does not play every line at the same speed: one bit is lost along the line from 0.3 %.
        Only for the lines that are surely Didon: with more freedom, ordinary teletext would end up fitting."""
        for change in CLOCKS:
            lines = np.where(sure & (residual > CLEAN))[0]
            if len(lines):
                trial = starts[lines, None] + np.arange(NBITS + 1) * self.width * (1 + change)
                self._improve(lines, cumulated, trial, edges, packets, residual, z)

    def _follow(self, cumulated, sure, edges, packets, residual, z):
        """Follows the speed inside the lines: the bits read so far tell how early or late each part was sampled."""
        lines = np.where(sure & (residual > CLEAN) & (residual < 0.55))[0]
        if not len(lines):
            return 0
        expected = design(line_bits(packets[lines])) @ self.h[:-1] + self.h[-1]
        bit = np.arange(NBITS)
        used = (bit >= 6) & (bit < data_end(packets[lines])[:, None])
        slope = np.gradient(expected, axis=1)[:, :, None] * KNOTS[None, :-1] * used[:, :, None]
        m = slope.transpose(0, 2, 1) @ slope + np.eye(KNOTS.shape[1]) * 0.8
        late = np.linalg.solve(m, (slope * (z[lines] - expected)[:, :, None]).sum(1)[:, :, None])[:, :, 0]
        trial = edges[lines] - np.clip(late, -0.5, 0.5) @ KNOTS.T * self.width
        return self._improve(lines, cumulated, trial, edges, packets, residual, z)

    def _run(self, x):
        lo, hi = np.percentile(x[:, 4:-4], (4, 96), axis=1)
        y = (x - ((hi + lo) / 2)[:, None]) / np.maximum((hi - lo) / 2.5, 1)[:, None]
        near = np.r_[self.h[:-1][ISNEAR], self.h[-1]]
        far = np.where(ISNEAR, 0, self.h[:-1]).astype(np.float32)
        ramp = np.linspace(-1, 1, NBITS, dtype=np.float32)
        for _ in range(3):
            packets = viterbi(y.astype(np.float32), near)
            fix_prefix(y, packets, near)
            a = design(line_bits(packets))
            p = a @ self.h[:-1]
            m = np.stack([p, np.ones_like(p), np.broadcast_to(ramp, p.shape)], 2)[:, 8:-4]
            mt = m.transpose(0, 2, 1)
            c = np.linalg.solve(mt @ m + np.eye(3) * 1e-2, mt @ x[:, 8:-4, None])[:, :, 0]
            z = (x - c[:, 1:2] - c[:, 2:3] * ramp) / np.maximum(c[:, :1], 1)
            y = z - a @ far
        return packets, useful_residual(z - p - self.h[-1], packets), z

    def _learn(self, packets, residual, z, sure):
        good = residual <= max(0.2, np.quantile(residual, 0.4))
        good &= (residual < 0.36) & sure
        if not good.any():
            return
        a = design(line_bits(packets[good]))[:, 24:-4]
        a = np.concatenate([a, np.ones(a.shape[:2] + (1, ), np.float32)], 2).reshape(-1, len(self.h))
        self.xx = self.xx * 0.9 + a.T @ a
        self.xy = self.xy * 0.9 + a.T @ z[good][:, 24:-4].reshape(-1)
        prior = 6000.0
        self.h = np.linalg.solve(self.xx + np.eye(len(self.h)) * prior, self.xy + RESPONSE * prior).astype(np.float32)


def _chunk(args):
    path, card, first, count = args
    rate, length, lines, start_range = CARDS[card]
    raw = np.memmap(path, np.uint8, 'r', offset=first * lines * length, shape=(count * lines, length))
    d = Demodulator(rate, start_range)
    index, packets = d.decode(raw)
    residual = d.residual if len(index) else np.zeros(0)
    return Counter((index % lines).tolist()), packets, first + index / lines, residual


def read_vbi(path, *args, **kwargs):
    return read_vbi_timed(path, *args, **kwargs)[:2]


def read_vbi_timed(path, card='cx231xx', jobs=None, frames_per_chunk=100, progress=None, resume=None):
    """Lines used, packets, time of each one (in frames), and its residual. 'resume': file left by didon_live.py."""
    _, length, lines, _ = CARDS[card]
    frames = pathlib.Path(path).stat().st_size // (length * lines)
    tasks = [(str(path), card, f, min(frames_per_chunk, frames - f)) for f in range(0, frames, frames_per_chunk)]
    used, packets, times, residuals = Counter(), [], [], []
    known = None
    if resume and pathlib.Path(resume).exists():
        with np.load(resume) as z:
            known = {k: z[k] for k in z.files}
        first, last = int(known['first']), int(known['last'])
        if first % frames_per_chunk or last % frames_per_chunk or not first < last <= frames:
            known = None
        else:
            tasks = [t for t in tasks if not first <= t[2] < last]
            before = sum(t[2] < first for t in tasks)
    with multiprocessing.get_context('spawn').Pool(jobs) as pool:
        for i, (rows, p, t, r) in enumerate(pool.imap(_chunk, tasks)):
            if known and i == before:
                packets.append(known['packets']); times.append(known['times']); residuals.append(known['residual'])
            used += rows
            packets.append(p)
            times.append(t)
            residuals.append(r)
            if progress:
                progress(i + 1, len(tasks))
        pool.close()
        pool.join()
    if known and before == len(tasks):
        packets.append(known['packets']); times.append(known['times']); residuals.append(known['residual'])
    if not packets:
        return used, np.zeros((0, SIZE), np.uint8), np.zeros(0), np.zeros(0)
    return used, np.concatenate(packets), np.concatenate(times), np.concatenate(residuals)


# ------------------------------------------------------------------ packets -> articles

SOH, ETX, EOT, RS, US, ESC, SS2, REP = 0x01, 0x03, 0x04, 0x1e, 0x1f, 0x1b, 0x19, 0x12
LOST = -1


def channels(packets):
    """Byte stream of each data channel, LOST standing for the bytes of missing packets."""
    streams, last, empty = defaultdict(list), {}, {}
    for p in packets:
        n = NIBBLE[p[:5]]
        if (n < 0).any():
            continue
        address, ci, size = '%X%X%X' % tuple(n[:3]), int(n[3]), LENGTHS[n[4]]
        if size > 32:
            continue
        missing = (ci - last[address] - 1) % 16 if address in last else 0
        if size == 0 or empty.get(address):     # a break next to an empty packet is not a loss (ch. 1 sec. 5.3)
            missing = 0
        streams[address] += [LOST] * (32 * missing) + p[5:5 + size].tolist()
        last[address], empty[address] = ci, size == 0
    return streams


def articles(stream):
    """(header nibbles, content) of each article; the content may hold LOST bytes."""
    s = np.array(stream, int)
    v = np.where(s >= 0, s & 0x7f, LOST)
    starts = np.where((v[:-1] == SOH) & (v[1:] == RS))[0]
    ends = np.where((v[:-1] == ETX) & (v[1:] == EOT))[0]
    for i, a in enumerate(starts):
        k = np.searchsorted(ends, a)
        if k == len(ends) or (i + 1 < len(starts) and starts[i + 1] < ends[k]):
            continue
        body = s[a + 2:ends[k]]
        header = read_header(body)
        if header:
            yield header[0], body[header[1]:]


def read_header(body):
    """C1 C2 C3 (page), link, then Y bytes; each designation byte tells which ones follow."""
    pos = 0

    def nibble():
        nonlocal pos
        if pos >= len(body) or body[pos] < 0 or NIBBLE1[body[pos]] < 0:
            raise ValueError
        pos += 1
        return int(NIBBLE1[body[pos - 1]])

    try:
        h = {'page': '%X%X%X' % (nibble(), nibble(), nibble()), 'link': nibble()}
        for level in (1, 2):
            y0 = nibble()
            for pair in range(3):
                if y0 >> (pair + 1) & 1:
                    h['Y%d%d' % (level, 2 * pair + 1)] = nibble()
                    h['Y%d%d' % (level, 2 * pair + 2)] = nibble()
            if not y0 & 1:
                break
        return h, pos
    except ValueError:
        return None


HAMMING7 = np.array([int(c) & 0x7f for c in HAMMING])
NEAREST = np.array([min(range(16), key=lambda n: bin((v ^ HAMMING7[n])).count('1')) for v in range(128)])


def repair_header(page):
    """(header, start of the content, corrected bytes) of an assembled article, SOH RS included. Its bytes have lost
    their parity bit, but the seven others still are a Hamming code: one wrong bit in each byte can be corrected."""
    codes = page[2:18]
    known = codes >= 0
    fixed = np.where(known, HAMMING7[NEAREST[np.maximum(codes, 0)]], LOST)
    found = read_header(np.where(known & ~ODD[np.maximum(fixed, 0)], fixed | 0x80, fixed))
    if not found:
        return None
    wrong = int((fixed != codes)[:found[1]].sum())
    if wrong > found[1] // 3 or wrong and not found[0]['page'].isdigit():          # not a header, or a wrong number
        return None
    return (*found, wrong)


class Pages(object):
    """Copies of each page, grouped by text and voted byte by byte."""

    def __init__(self):
        self.versions = defaultdict(list)       # (channel, page, part) -> [[header, copies, headers]]

    def add(self, channel, header, body):
        versions = self.versions[channel, header['page'], header['link'] & 7]
        for version in versions:
            ref = version[1][0]
            if len(ref) == len(body):
                both = (ref >= 0) & (body >= 0)
                if both.sum() > 0.3 * len(body) and (ref == body)[both].mean() > 0.8:
                    version[1].append(body)
                    version[2].append(header)
                    return
        versions.append([header, [body], [header]])

    def result(self, min_copies=2):
        """(channel, page, version, copies, header, content), the parts of a split page being joined (ch. 4 sec. 2.2.3)."""
        for channel, number, part in sorted(self.versions):
            if part:
                continue
            versions = sorted(self.versions[channel, number, 0], key=lambda v: -len(v[1]))
            for i, (_, copies, headers) in enumerate([v for v in versions if len(v[1]) >= min_copies] or versions[:1]):
                header = dict(Counter(tuple(h.items()) for h in headers).most_common(1)[0][0])
                body, link = vote(copies), header['link']
                while not link & 8 and self.versions.get((channel, number, (link & 7) + 1)):
                    _, more, heads = max(self.versions[channel, number, (link & 7) + 1], key=lambda v: len(v[1]))
                    body, link = np.concatenate([body, vote(more)]), heads[0]['link']
                yield channel, number, i + 1, len(copies), header, body


def vote(copies):
    c = np.stack(copies)
    out = np.full(c.shape[1], LOST)
    for j in range(c.shape[1]):
        values = c[:, j][c[:, j] >= 0]
        if len(values):
            weight = np.bincount(values, np.where(ODD[values], 1.0, 0.2), 256)
            out[j] = weight.argmax()
    return out


# ------------------------------------------------------------------ article -> screen

ACCENTS = {0x41: '\u0300', 0x42: '\u0301', 0x43: '\u0302', 0x44: '\u0303', 0x45: '\u0304', 0x46: '\u0306', 0x47: '\u0307',
           0x48: '\u0308', 0x4a: '\u030a', 0x4b: '\u0327', 0x4d: '\u030b', 0x4e: '\u0328', 0x4f: '\u030c'}
G2 = dict(zip(range(0x21, 0x40), '¡¢£$¥#§¤‘“«←↑→↓°±²³×µπ·÷’”»¼½¾¿'))
G2[0x50] = '―'
G2.update(zip(range(0x60, 0x7f), 'ΩÆÐªĦ\ufffdĲĿŁØŒºÞŦŊŉĸæđðħıĳŀłøœßþŧŋ'))
G0 = {0x60: '―', 0x7b: '▏', 0x7c: '│', 0x7d: '▕', 0x7e: '‾'}
ROWS, COLUMNS = 25, 40


class Cell(object):
    __slots__ = ('char', 'mosaic', 'fg', 'bg', 'flash', 'conceal', 'lined', 'wide', 'tall', 'origin')

    def __init__(self, fg=7, bg=0):
        self.char, self.mosaic, self.fg, self.bg, self.origin = ' ', 0, fg, bg, None
        self.flash = self.conceal = self.lined = self.wide = self.tall = False

    @property
    def covered(self):          # by the double-size character whose lower left cell is 'origin'
        return self.origin is not None


class Screen(object):
    """Draws the videotex codes of an article on 25 rows (row 0 = service row) of 40 characters."""

    def __init__(self, header, body):
        # defaults given by the article header (ch. 4 annex 2 sec. 2)
        y21, y22, y23, y24 = header.get('Y21', 0), header.get('Y22', 0), header.get('Y23', 0), header.get('Y24', 7)
        self.defaults = {'fg': y24 & 7, 'bg': y21 & 7 if y21 & 8 else 0, 'inverse': bool(y24 & 8), 'conceal': bool(y22 & 2),
                         'wide': bool(y23 & 1), 'tall': bool(y23 & 2), 'lined': bool(y23 & 4), 'flash': bool(y23 & 8)}
        self.article = {}
        self.clear()
        self.run([b if b < 0 else b & 0x7f for b in body])

    def clear(self):
        d = self.defaults
        self.cells = [[Cell(d['fg'], d['bg'] if r else 0) for _ in range(COLUMNS)] for r in range(ROWS)]
        self.row, self.column, self.last = 1, 0, None
        self.reset()

    def reset(self):
        """US, FF: back to the article level; to be called after moving (ch. 3 sec. 4.1)."""
        self.now = {**self.defaults, **self.article}
        if not self.row and 'bg' not in self.article:
            self.now['bg'] = 0
        # attributes kept in "delimiters": they start at the next space or mosaic (ch. 3 annex 1)
        self.serial = {k: self.now[k] for k in ('bg', 'lined', 'conceal')}
        self.mosaic = False

    def free(self, r, k):
        """Before writing on a cell: a double-size character standing there becomes spaces (ch. 2 sec. 10)."""
        c = self.cells[r][k]
        r0, k0 = c.origin or (r, k)
        o = self.cells[r0][k0]
        if o.wide or o.tall:
            for i in range(r0 - o.tall, r0 + 1):
                for j in range(k0, k0 + 1 + o.wide):
                    self.cells[i][j] = Cell(o.fg, o.bg)

    def put(self, char, mosaic=0):
        if self.column >= COLUMNS:
            self.column = 0
            self.row += 1
        if self.row >= ROWS:
            return
        now = self.now
        if mosaic or char == ' ':
            self.serial = {k: now[k] for k in self.serial}
        c = Cell(now['fg'], self.serial['bg'])
        c.char, c.mosaic, c.flash, c.conceal, c.lined = char, mosaic, now['flash'], self.serial['conceal'], self.serial['lined']
        if not mosaic:                          # sizes and negative do not act on mosaics (ch. 2 sec. 5.2)
            if now['inverse']:
                c.fg, c.bg = c.bg, c.fg
            c.wide = now['wide'] and self.column < COLUMNS - 1
            c.tall = now['tall'] and self.row > 1
        for r in range(self.row - c.tall, self.row + 1):
            for k in range(self.column, self.column + 1 + c.wide):
                self.free(r, k)
                cover = Cell(c.fg, c.bg)
                cover.origin = self.row, self.column
                self.cells[r][k] = cover
        self.cells[self.row][self.column] = c
        self.column += 1 + c.wide
        self.last = char, mosaic

    @staticmethod
    def attribute(x):
        """Table C1 (ch. 3 sec. 4.2)."""
        if 0x40 <= x <= 0x47:
            return {'fg': x & 7}
        if 0x50 <= x <= 0x57:
            return {'bg': x & 7}
        if 0x4c <= x <= 0x4f:
            return {'tall': bool(x & 1), 'wide': bool(x & 2)}
        # 4/A, 4/B (latent state) only matter over a TV picture; a transparent background is shown black
        return {0x48: {'flash': True}, 0x49: {'flash': False}, 0x58: {'conceal': True}, 0x5f: {'conceal': False},
                0x59: {'lined': False}, 0x5a: {'lined': True}, 0x5c: {'inverse': False}, 0x5d: {'inverse': True},
                0x5e: {'bg': 0}}.get(x, {})

    def run(self, codes):
        codes = [c for c in codes if c] + [LOST] * 3        # NUL: no effect, even inside a sequence (ch. 3 sec. 7.2)
        i, end = 0, len(codes) - 3
        skip = False
        while i < end:
            b = codes[i]
            i += 1
            if b == US:
                r, c = codes[i] - 0x40, codes[i + 1] - 0x40
                skip = not (0 <= r < ROWS and 1 <= c <= COLUMNS)       # unknown sub-article: ignored (ch. 3 sec. 9.2)
                if not skip:
                    self.row, self.column = r, c - 1
                    self.reset()
                    i += 2
            elif b == RS:
                skip, self.article = False, {}
                self.row, self.column = 1, 0
                self.reset()
            elif skip:
                continue
            elif b < 0:
                self.put('\ufffd')          # lost byte
            elif b == ESC:
                x = codes[i]
                i += 1
                if x == 0x23 and codes[i] == 0x2f:          # article level
                    change = self.attribute(codes[i + 1])
                    i += 2
                    self.article.update(change)
                    self.now.update(change)
                elif 0x20 <= x < 0x40 or x == 0x5b:         # extensions: up to a code of columns 4 to 7
                    while i < end and 0 <= codes[i] < 0x40:
                        i += 1
                    i += 1
                else:
                    self.now.update(self.attribute(x))
            elif b in (0x0e, 0x0f):
                self.mosaic = b == 0x0e
            elif b == SS2:
                x = codes[i]
                i += 1
                if x in ACCENTS:
                    letter = codes[i]
                    i += 1
                    self.put(unicodedata.normalize('NFC', chr(letter) + ACCENTS[x]) if letter > 0x20 else '\ufffd')
                else:
                    self.put(G2.get(x, '\ufffd'))
            elif b == 0x1d:                                 # SS3 and its code
                i += 1
            elif b == REP:
                if self.last:
                    for _ in range(max(0, codes[i] - 0x40)):
                        self.put(*self.last)
                i += 1
            elif b == 0x08:
                self.column = max(0, self.column - 1)
            elif b == 0x09:
                self.column += 1
            elif b in (0x0a, 0x0b):
                self.row = min(ROWS - 1, max(0, self.row + (1 if b == 0x0a else -1)))
            elif b == 0x0c:
                self.clear()
            elif b == 0x0d:
                self.column = 0
            elif b == 0x18:                                 # CAN: spaces up to the end of the row, same position after
                column, last, size = self.column, self.last, (self.now['wide'], self.now['tall'])
                self.now.update(wide=False, tall=False)
                for _ in range(COLUMNS - column):
                    self.put(' ')
                self.now.update(wide=size[0], tall=size[1])
                self.column, self.last = column, last
            elif b >= 0x20 and b != 0x7f:
                if self.mosaic and (b < 0x40 or b >= 0x60 or b == 0x5f):
                    self.put(' ', 0x7f if b == 0x5f else b)
                else:
                    self.put(G0.get(b, chr(b)))

    def text(self):
        def char(c):
            return ' ' if c.covered or c.mosaic == 0x20 else sextant(c.mosaic) if c.mosaic else c.char
        return [''.join(char(c) for c in row).rstrip() for row in self.cells]

    def html(self):
        out = []
        for row in self.cells:
            line = []
            for c in row:
                if c.covered:
                    line.append(f'<i class="b{c.bg}"></i>')
                    continue
                size = (' w' if c.wide else '') + (' t' if c.tall else '')
                flags = (' f' if c.flash else '') + (' c' if c.conceal else '')
                flags += (' s' if c.mosaic else ' u') if c.lined else ''
                char = sextant(c.mosaic) if c.mosaic else html.escape(c.char)
                line.append(f'<i class="b{c.bg}"><b class="k{c.fg}{size}{flags}">{char}</b></i>')
            out.append('<div>' + ''.join(line) + '</div>')
        return '<pre>' + ''.join(out) + '</pre>'


def sextant(code):
    v = (code & 0x1f) | (code & 0x40) >> 1
    if v in (0, 21, 42, 63):
        return {0: ' ', 21: '▌', 42: '▐', 63: '█'}[v]
    return chr(0x1fb00 + v - 1 - (v > 21) - (v > 42))


STYLE = '''body{background:#222;color:#eee;font:16px sans-serif}main{display:flex;flex-wrap:wrap;gap:24px}
@font-face{font-family:Bedstead;src:url(bedstead.otf)}
pre{font:20px/20px Bedstead,monospace;margin:4px 0;width:480px;height:500px;position:relative}
pre div{height:20px;display:flex}i{font-style:normal;width:12px;height:20px;display:block;position:relative}
b{font-weight:400;position:absolute;left:0;bottom:0;width:12px;height:20px;z-index:1;transform-origin:0 100%}
.w{transform:scaleX(2)}.t{transform:scaleY(2)}.w.t{transform:scale(2)}.u{text-decoration:underline}.c{visibility:hidden}
.f{animation:f 1s steps(2,jump-none) infinite}@keyframes f{to{opacity:0}}''' + ''.join(
    f'.k{i}{{color:{c}}}.b{i}{{background:{c}}}' for i, c in enumerate(('#000', '#f00', '#0f0', '#ff0', '#00f', '#f0f', '#0ff', '#fff')))


def decode_packets(packets):
    pages = Pages()
    for channel, stream in channels(packets).items():
        for header, body in articles(stream):
            pages.add(channel, header, body)
    return pages


class Assembled(object):
    """Pages of a damaged tape, rebuilt from several incomplete receptions (see didon_assembly.py)."""

    def __init__(self, pages, articles):
        self.pages, self.articles = pages, articles

    def result(self):
        yield from self.pages.result()
        for channel, found in self.articles.items():
            versions = Counter()
            for page, passages, _, copies in found:
                bodies = [np.array([b if b < 0 or ODD[b] else b | 0x80 for b in c[2:].tolist()]) for c in copies]
                headers = [h for h in map(repair_header, copies) if h]
                own = repair_header(copies[0])
                # number most often read among the copies; 'XXX' if none is readable
                number = Counter(h['page'] for h, *_ in headers).most_common(1)[0][0] if headers else 'XXX'
                header, start, _ = own or (headers[0] if headers else ({'link': 8}, 10, 0))
                versions[number] += 1
                yield channel, number, versions[number], passages, {**header, 'page': number}, bodies[0][start:]


def decode_timed(packets, times, residual, jobs=None, max_loss=0.15, progress=None):
    """Like decode_packets, but the channels that lost more than max_loss of their packets are assembled."""
    from . import didon_assembly
    prefix = NIBBLE[packets[:, :4]]
    address = np.where((prefix >= 0).all(1), prefix[:, 0] * 256 + prefix[:, 1] * 16 + prefix[:, 2], -1)
    damaged, articles_found, done = np.zeros(len(packets), bool), {}, 0
    total = max(1, int((address >= 0).sum()))
    for channel in np.unique(address[address >= 0]):
        k = np.where((address == channel) & (NIBBLE[packets[:, 4]] >= 0))[0]
        first, done = done, done + int((address == channel).sum())
        if len(k) < 200:
            continue
        step = (lambda x: progress((first + x * (done - first)) / total)) if progress else None
        part = packets[k], times[k], residual[k]
        # messages of one or two packets, repeated all the time, are received whole even with heavy losses
        streams = channels(packets[k])
        bodies = [body for stream in streams.values() for _, body in articles(stream)]
        if bodies and np.mean([(body >= 0).all() for body in bodies]) > 0.5 and len(bodies) > len(k) / 20:
            continue
        if didon_assembly.Stream(*part).loss > max_loss:
            found = didon_assembly.assemble(*part, jobs=jobs, progress=step, readable=lambda page: repair_header(page) is not None)
            if found:
                damaged[address == channel] = True
                articles_found['%03X' % channel] = found
    return Assembled(decode_packets(packets[~damaged]), articles_found)


PROBE_FRAMES, PROBE_PACKETS = 100, 8        # a worn tape may give only 10 full packets in 100 frames; ordinary teletext, 1 or 2 by chance


def full_packets(packets):
    """Full packets of the busiest channel. Network labels (short packets) and ordinary teletext do not count."""
    prefix = NIBBLE[packets[:, :5]]
    prefix = prefix[(prefix >= 0).all(1)]
    full = Counter('%X%X%X' % tuple(n[:3]) for n in prefix if LENGTHS[n[4]] == 32)
    return max(full.values(), default=0)


def _probe(args):
    return full_packets(_chunk(args)[1])


def probe(path, card='cx231xx', jobs=None, last=False):
    """Does this capture carry Antiope pages? Reads its last frames, or samples spread over the whole file."""
    _, length, lines, _ = CARDS[card]
    frames = pathlib.Path(path).stat().st_size // (length * lines)
    count = min(PROBE_FRAMES, frames)
    if not count:
        return False
    if last:
        return _probe((str(path), card, frames - count, count)) >= PROBE_PACKETS
    spots = np.unique(np.linspace(0, frames - count, int(np.clip(frames / 1500, 8, 80))).astype(int))
    jobs = min(jobs or 4, len(spots))
    tasks, found = [(str(path), card, int(f), count) for f in spots], False
    with multiprocessing.get_context('spawn').Pool(jobs) as pool:
        for i in range(jobs):           # spots far from each other first
            if not found:
                found = any(n >= PROBE_PACKETS for n in pool.map(_probe, tasks[i::jobs]))
        pool.close()
        pool.join()
    return found


def cells_json(screen):
    """Rows as [characters, foregrounds, backgrounds, flags], a double-size character being on its upper left cell.
    Flags, in hexadecimal: 1 mosaic, 2 separated, 4 flash, 8 conceal, 10 tall, 20 wide, 40 covered, 80 underlined."""
    grid = [[[' ', c.fg, c.bg, 0x40 if c.covered else 0] for c in row] for row in screen.cells]
    for r, row in enumerate(screen.cells):
        for k, c in enumerate(row):
            if c.covered:
                continue
            flags = 4 * c.flash | 8 * c.conceal | 0x10 * c.tall | 0x20 * c.wide
            flags |= 1 if c.mosaic else 0
            flags |= (2 if c.mosaic else 0x80) if c.lined else 0
            if c.tall:
                grid[r][k][3] = 0x40
            grid[r - c.tall][k] = [chr(c.mosaic) if c.mosaic else c.char, c.fg, c.bg, flags]
    return [[''.join(c[0] for c in row), ''.join(str(c[1]) for c in row), ''.join(str(c[2]) for c in row),
             ''.join('%02x' % c[3] for c in row)] for row in grid]


def replace(new, old):
    """In one go. Windows refuses while another program is reading the old file: a few more tries."""
    for _ in range(50):
        try:
            return new.replace(old)
        except PermissionError:
            time.sleep(0.1)
    new.replace(old)


def export(pages, folder, name='capture', live=False):
    """Writes the pages; 'live' (recording in progress): only the .json file, replaced in one go."""
    folder = pathlib.Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    parts, services, names = [], {}, defaultdict(Counter)
    for channel, number, version, copies, header, body in pages.result():
        screen = Screen(header, body)
        lost = int((body < 0).sum())
        file = f'{channel}-{number}-{version}'
        text = screen.text()
        if not live:
            (folder / f'{file}.txt').write_text('\n'.join(text) + '\n', encoding='utf-8')
        parts.append(live or f'<section>Canal {channel}, page {number}, version {version} — {copies} réceptions, '
                     f'{lost} octets perdus{screen.html()}</section>')
        label = text[0].strip(' @\ufffd')
        if re.fullmatch(r"[A-Z0-9][A-Z0-9 .'-]{3,24}", label):       # service row, without reading errors as far as can be told
            names[channel][re.sub(' +', ' ', label)] += 2 if number in ('000', '200') else 1
        services.setdefault(channel, []).append(dict(page=number, version=version, copies=copies, lost=lost, rows=cells_json(screen)))
    data = json.dumps({'format': 'antiope', 'services': [
        dict(channel=c, name=next((n for n, k in names[c].most_common(1) if k > (2 if live else 1)), ''), pages=p) for c, p in services.items()]},
        ensure_ascii=False, separators=(',', ':'))
    if live:
        (folder / 'part.json').write_text(data, encoding='utf-8')
        replace(folder / 'part.json', folder / f'{name}-antiope.json')
        return len(parts)
    for font in (pathlib.Path(__file__).parents[2] / 'teletext-web', pathlib.Path(__file__).parents[2],
                 pathlib.Path(__file__).parents[3] / 'teletext-web'):
        if (font / 'bedstead.otf').exists():
            shutil.copy(font / 'bedstead.otf', folder)
            break
    (folder / 'index.html').write_text(f'<!DOCTYPE html><html lang="fr"><meta charset="utf-8"><title>Antiope</title><style>{STYLE}</style>'
                                       f'<main>{"".join(parts)}</main></html>', encoding='utf-8')
    (folder / f'{name}-antiope.json').write_text(data, encoding='utf-8')
    return len(parts)


def stop(*_):
    """Cancelled by the application: the worker processes are stopped too."""
    for p in multiprocessing.active_children():
        p.kill()
    os._exit(143)


def main():
    ap = argparse.ArgumentParser(description='Antiope (Didon) decoder for raw VBI captures')
    ap.add_argument('input', help='.vbi capture, or .didon packets')
    ap.add_argument('output', nargs='?', help='output folder')
    ap.add_argument('--probe', choices=('all', 'last'), help='only tell whether the capture carries Antiope pages')
    ap.add_argument('--live', action='store_true', help='follow a capture being recorded until SIGTERM')
    ap.add_argument('--stdin', action='store_true', help='with --live: also stop at the end of the standard input')
    ap.add_argument('--resume', help='live.npz file left by --live: only the other frames are read')
    ap.add_argument('--progress', action='store_true', help='print "PROGRESS fraction" lines')
    ap.add_argument('-c', '--card', choices=CARDS, default='cx231xx')
    ap.add_argument('-j', '--jobs', type=int)
    a = ap.parse_args()
    signal.signal(signal.SIGTERM, stop)
    if a.probe:
        print('ANTIOPE', int(probe(a.input, a.card, a.jobs, a.probe == 'last')))
        return
    if not a.output:
        ap.error('output folder missing')
    if a.live:
        from . import didon_live
        didon_live.follow(a.input, a.output, a.card, stdin=a.stdin)
        return
    def step(x):
        if a.progress:
            print('PROGRESS %.3f' % x, flush=True)
    out = pathlib.Path(a.output)
    out.mkdir(parents=True, exist_ok=True)
    if a.input.endswith('.didon'):
        packets = np.fromfile(a.input, np.uint8).reshape(-1, SIZE)
        extra = pathlib.Path(a.input).with_suffix('.npz')
        timed = np.load(extra) if extra.exists() else None
    else:
        used, packets, times, residual = read_vbi_timed(a.input, a.card, a.jobs, resume=a.resume, progress=lambda i, n: step(i / n * 0.35) if a.progress else print(f'\r{i}/{n}', end='', file=sys.stderr))
        packets.tofile(out / (pathlib.Path(a.input).stem + '.didon'))
        timed = dict(times=times, residual=residual)
        np.savez_compressed(out / (pathlib.Path(a.input).stem + '.npz'), **timed)
        print('\nlignes :', dict(sorted(used.items())))
    seen = Counter('%X%X%X' % tuple(n) for n in NIBBLE[packets[:, :3]])
    print(len(packets), 'paquets Didon ; canaux :', dict(seen.most_common(6)))
    if timed is None:
        pages = decode_packets(packets)
    else:
        pages = decode_timed(packets, timed['times'], timed['residual'], a.jobs, progress=lambda x: step(0.35 + 0.63 * x))
    print(export(pages, out, pathlib.Path(a.input).stem), 'pages')


if __name__ == '__main__':
    main()
