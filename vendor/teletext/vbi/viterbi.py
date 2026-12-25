# Whole-line teletext decoding for TXT-DIRECT (GPL-3.0, like the rest of vhs-teletext).
#
# The original decoder compares each byte with patterns learned from another VCR and capture card.
# When the real signal chain reacts differently, similar bytes are confused, always in the same way
# (e -> j, s -> u). Here the line is modelled as the known bits filtered by the response of the
# signal chain, and the most likely bit sequence for the whole line is found with the Viterbi
# algorithm, using odd parity and Hamming codes as constraints. The response is refined while
# decoding, so it follows each VCR and tape. Only numpy is needed (no GPU).

import numpy as np

CRIFC = np.array([1, 0] * 8 + [1, 1, 1, 0, 0, 1, 0, 0], np.uint8)
NBITS = 360                 # clock run-in + framing code (24) + 42 bytes
FAR = (-6, 20)              # response span, in bits: sample k depends on bits k-20 .. k+6
NEAR = (-2, 4)              # part handled by the trellis; the rest is subtracted between passes
MEM = NEAR[1] - NEAR[0]     # the trellis state holds the last 6 bits
NS = 1 << MEM
ISNEAR = np.array([NEAR[0] <= m <= NEAR[1] for m in range(FAR[0], FAR[1] + 1)])

# Mean response measured on three tapes (August VGB100), last value = offset.
RESPONSE = np.array([
    -0.0064, -0.0066, 0.0111, -0.0357, -0.1224, 0.2144, 0.6084, 0.2516, 0.0152,
    0.0316, -0.0145, 0.0132, -0.0202, 0.0162, 0.0081, 0.0055, -0.0005, -0.0046,
    0.0055, -0.0034, -0.0074, 0.0028, 0.0068, 0.0016, -0.0021, -0.0044, 0.0003,
    0.0039,
], np.float32)

RETRY = 0.24                # residual above which a line is decoded again from other levels
LEARN = 0.26, 0.36          # lines below the first residual always teach the response, above the second never
REJECT = 0.45               # residual above which nothing readable is left in the line
RUNIN = 0.6                 # likeness to the clock run-in below which a line is not teletext (test lines)

HAMMING = np.array([0x15, 0x02, 0x49, 0x5e, 0x64, 0x73, 0x38, 0x2f, 0xd0, 0xc7, 0x8c, 0x9b, 0xa1, 0xb6, 0xfd, 0xea], np.uint8)
HAMMING_BITS = np.unpackbits(HAMMING[:, None], axis=1, bitorder='little')
NIBBLE = np.full(256, -1)
NIBBLE[HAMMING] = np.arange(16)

# Trellis, flattened as state * 2 + parity. New state s comes from s >> 1 or (s >> 1) | NS / 2.
_s = np.repeat(np.arange(NS), 2)
_p = np.tile([0, 1], NS)
FROM_A = (_s >> 1) * 2 + (_p ^ (_s & 1))
FROM_B = FROM_A + NS
WORD_BITS = ((np.arange(2 * NS)[:, None] >> np.arange(MEM + 1)) & 1) * 2.0 - 1
START = sum(int(CRIFC[23 - j]) << j for j in range(MEM))


def with_crifc(packets):
    return np.concatenate([np.tile(CRIFC, (len(packets), 1)), np.unpackbits(packets, axis=1, bitorder='little')], 1)


def design(bits):
    a, b = FAR
    p = np.pad(bits.astype(np.float32) * 2 - 1, ((0, 0), (b, -a)), constant_values=-1)
    return np.lib.stride_tricks.sliding_window_view(p, b - a + 1, axis=1)[:, :NBITS, ::-1]


def viterbi(y, h, parity):
    """Most likely packets. y: lines x bits, h: near response + offset, parity: lines x bytes (odd parity known)."""
    n = len(y)
    pred = (WORD_BITS @ h[:-1] + h[-1]).astype(np.float32)[:, None]
    yt = y.T.astype(np.float32)
    cost = np.full((2 * NS, n), 1e9, np.float32)
    cost[START * 2] = 0
    last = NBITS - NEAR[0]
    choice = np.empty((last, 2 * NS, n), bool)
    ends = np.empty((43, NS, n), bool)
    for i in range(24, last):
        if i % 8 == 0 and 0 < (i - 24) // 8 <= 42:
            byte = (i - 24) // 8
            even = cost[0::2] + np.where(parity[:, byte - 1], np.float32(1e6), np.float32(0))
            odd = cost[1::2]
            ends[byte] = odd < even
            cost = np.full_like(cost, 1e9)
            cost[0::2] = np.minimum(even, odd)
        a, b = cost[FROM_A], cost[FROM_B]
        k = i + NEAR[0]
        if k < NBITS:
            e = yt[k] - pred
            e *= e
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
        if i % 8 == 0 and 0 < (i - 24) // 8 <= 42:
            p = ends[(i - 24) // 8, s, r].astype(int)
    return np.packbits(out[:, 24:NBITS], axis=1, bitorder='little')


def fix_hamming(y, packets, h, positions, which):
    """Replace Hamming 8/4 bytes by the best of the 16 valid ones, neighbours being kept."""
    ix = np.where(which)[0]
    if not len(ix):
        return
    lo, hi = NEAR
    width = 8 + hi - lo                         # samples influenced by the byte
    conv = np.zeros((width + hi - lo, width), np.float32)   # bits k+lo-hi .. -> samples k+lo ..
    for m in range(lo, hi + 1):
        i = np.arange(width)
        conv[i + hi - m, i] = h[m - lo]
    first = hi - lo                             # place of the byte in these bits
    words = (HAMMING_BITS * 2.0 - 1).astype(np.float32) @ conv[first:first + 8]
    bits = np.pad(with_crifc(packets[ix]).astype(np.float32) * 2 - 1, ((0, 0), (0, 8)), constant_values=-1)
    ys = np.pad(y[ix], ((0, 0), (0, 8))) - h[-1]
    for j in positions:
        k = 24 + 8 * j
        around = bits[:, k + lo - hi:k + lo - hi + len(conv)].copy()
        around[:, first:first + 8] = 0
        rest = ys[:, k + lo:k + lo + width] - around @ conv
        valid = slice(0, NBITS - k - lo)        # samples past the end of the line are ignored
        err = (words[:, valid] ** 2).sum(1) - 2 * rest[:, valid] @ words[:, valid].T
        best = err.argmin(1)
        packets[ix, j] = HAMMING[best]
        bits[:, k:k + 8] = HAMMING_BITS[best] * 2.0 - 1


def address(packets):
    v = NIBBLE[packets[:, 0]] | NIBBLE[packets[:, 1]] << 4
    return v & 7, v >> 3


def constrain(y, packets, h, eight_bit=False):
    """Apply the Hamming constraints and return, for each byte, whether odd parity is known."""
    n = len(packets)
    fix_hamming(y, packets, h, (0, 1), np.ones(n, bool))
    mag, row = address(packets)
    fix_hamming(y, packets, h, range(2, 10), row == 0)
    fix_hamming(y, packets, h, (2, ), row >= 26)
    dc = NIBBLE[packets[:, 2]]
    fix_hamming(y, packets, h, range(3, 40), (row == 27) & (dc < 4))
    bsdp = (row == 30) & (mag == 0)
    fix_hamming(y, packets, h, range(3, 9), bsdp)
    fix_hamming(y, packets, h, range(9, 22), bsdp & np.isin(dc, (2, 3)))
    parity = np.zeros((n, 42), bool)
    parity[row == 0, 10:] = True
    if not eight_bit:
        parity[(row >= 1) & (row <= 25), 2:] = True
    parity[bsdp, 22:] = True
    return parity


def has_runin(x):
    """Tell teletext lines from broadcast test lines: only teletext starts with the clock run-in."""
    part = slice(4, 21)
    ref = (design(np.concatenate([CRIFC, np.zeros(NBITS - 24, np.uint8)])[None])[0] @ RESPONSE[:-1])[part]
    ref = ref - ref.mean()
    v = x[:, part] - x[:, part].mean(1, keepdims=True)
    return v @ ref > RUNIN * np.sqrt((v ** 2).sum(1) * (ref ** 2).sum())


class ViterbiDecoder(object):

    def __init__(self, eight_bit=False):
        self.h = RESPONSE.copy()
        self.eight_bit = eight_bit
        size = len(RESPONSE)
        self.xx, self.xy, self.seen = np.zeros((size, size)), np.zeros(size), 0.0

    def _levels_from_line(self, x):
        lo, hi = np.percentile(x[:, 4:356], (4, 96), axis=1)
        return (hi + lo) / 2, np.maximum((hi - lo) / 2.5, 1)

    def _levels_from_crifc(self, x):
        bits = np.concatenate([CRIFC, np.zeros(NBITS - 24, np.uint8)])[None]
        p = (design(bits)[0] @ self.h[:-1] + self.h[-1])[5:22]
        level, gain = np.linalg.lstsq(np.stack([np.ones(17), p], 1), x[:, 5:22].T, rcond=None)[0]
        return level, np.maximum(gain, 1)

    def _run(self, x, levels, passes):
        level, gain = levels
        near = np.r_[self.h[:-1][ISNEAR], self.h[-1]]
        far = np.where(ISNEAR, 0, self.h[:-1]).astype(np.float32)
        ramp = np.linspace(-1, 1, NBITS, dtype=np.float32)
        y = (x - level[:, None]) / gain[:, None]
        parity = np.zeros((len(x), 42), bool)
        for _ in range(passes):
            packets = viterbi(y, near, parity)
            parity = constrain(y, packets, near, self.eight_bit)
            a = design(with_crifc(packets))
            p = a @ self.h[:-1]
            # level, slope and gain of each line, from the decoded bits
            m = np.stack([p, np.ones_like(p), np.broadcast_to(ramp, p.shape)], 2)[:, 8:352]
            mt = m.transpose(0, 2, 1)
            c = np.linalg.solve(mt @ m + np.eye(3) * 1e-2, mt @ x[:, 8:352, None])[:, :, 0]
            z = (x - c[:, 1:2] - c[:, 2:3] * ramp) / np.maximum(c[:, :1], 1)
            y = z - a @ far
        residual = (z - p - self.h[-1])[:, 24:350].std(1)
        return packets, residual, z

    def _learn(self, packets, residual, z):
        varied = (np.diff(np.sort(packets[:, 2:], axis=1), axis=1) != 0).sum(1) > 9
        # the best lines of the batch, even when the signal chain is far from the mean response
        limit = min(max(LEARN[0], np.quantile(residual, 0.4)), LEARN[1])
        good = (residual < limit) & varied
        if not good.any():
            return
        a = design(with_crifc(packets[good]))[:, 24:350]
        a = np.concatenate([a, np.ones(a.shape[:2] + (1, ), np.float32)], 2).reshape(-1, len(self.h))
        keep = 0.9                      # follows slow changes of the tape or VCR
        self.xx = self.xx * keep + a.T @ a
        self.xy = self.xy * keep + a.T @ z[good][:, 24:350].reshape(-1)
        self.seen = self.seen * keep + len(a)
        prior = 6000.0
        self.h = np.linalg.solve(self.xx + np.eye(len(self.h)) * prior, self.xy + RESPONSE * prior).astype(np.float32)

    def decode(self, x):
        """x: lines x 360 samples (mean of each bit). Returns packets (lines x 42) and residuals."""
        x = np.asarray(x, np.float32)
        packets, residual, z = self._run(x, self._levels_from_line(x), 3)
        ix = np.where(residual > RETRY)[0]
        if len(ix):
            p2, r2, z2 = self._run(x[ix], self._levels_from_crifc(x[ix]), 4)
            better = r2 < residual[ix]
            j = ix[better]
            packets[j], residual[j], z[j] = p2[better], r2[better], z2[better]
        self._learn(packets, residual, z)
        return packets, residual
