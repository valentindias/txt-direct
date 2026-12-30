# Rebuilds Antiope pages from many incomplete receptions, for TXT-DIRECT (GPL-3.0, like the rest of vhs-teletext).
#
# A worn tape may lose most of the data lines (4 out of 5 on the TF1 tape of January 1987 this was written for): no
# article is ever received whole. But the pages come round again, and the continuity index says how many packets are
# missing. So, as for a genome: each data channel is laid out on a line of byte addresses, every article start is a
# reference, all the passages that resemble it are aligned with it to the byte, and they vote on each byte.

import multiprocessing

import numpy as np

from .vbi.viterbi import NIBBLE

PACKET = 32
LENGTHS = (0, 1, 2, 3, 4, 8, 12, 16, 20, 24, 28, 32, 36, 40, 44, 48)
WINDOW = 80 * PACKET            # longest article
MATCH = 0.85                    # chance that two receptions of a byte agree
MISS = np.log((1 - MATCH) / 0.97)
THRESHOLD = 40.0                # log-likelihood from which a passage is taken for the same page
AGREES, CONTRADICTS = 0.6, 0.45  # share of equal bytes in a packet that confirms, or denies, that the page is the same
MARGIN = 14 * PACKET            # a passage is trusted this far around the packets that agree
MOST_STARTS = 800               # references tried in a channel
FIRST = 24 * PACKET             # and the reference itself this far from its start

BLOCK = 1 << 15                 # Fourier transforms used to compare a page with the whole channel
STEP = BLOCK - WINDOW
FREQUENT = 12                   # number of byte values compared that way
SECTION, OVERLAP = 40000, 10000  # packets of a channel, lost ones included, handled at once (8 minutes or so)

_stream = None                  # one per worker process


def unwrap(times, index):
    """Number of each packet in its channel, from its time (in frames) and its continuity index (modulo 16)."""
    dt, step = np.diff(times), np.diff(index) % 16
    near = dt < 8
    if not near.any():
        return np.zeros(len(times), int), 0.0
    rates = np.arange(0.2, 7, 0.01)
    pace = max((np.exp(2j * np.pi * (step - r * dt) / 16)[near].mean().real, r) for r in rates)[1]
    number = np.zeros(len(times), int)
    for j in range(1, len(times)):
        if j > 200:             # the pace changes slowly
            pace = (number[j - 1] - number[j - 151]) / max(times[j - 1] - times[j - 151], 1e-6)
        s = step[j - 1] + 16 * round((pace * dt[j - 1] - step[j - 1]) / 16)
        number[j] = number[j - 1] + max(s, 0)
    return number, pace


class Stream(object):
    """Bytes (7 bits) of one channel by address, -1 where nothing was received, and how far each one can be trusted."""

    def __init__(self, packets, times, residual):
        prefix = NIBBLE[packets[:, :5]]
        self.number, _ = unwrap(times, prefix[:, 3].astype(int))
        size = np.array(LENGTHS)[prefix[:, 4]]
        n = (self.number[-1] + 100) * PACKET
        self.bytes, self.trust = np.full(n, -1, np.int16), np.zeros(n + WINDOW, np.float32)
        done = set()
        for i in np.argsort(residual):
            if self.number[i] in done:
                continue
            done.add(self.number[i])
            a, m = self.number[i] * PACKET, min(size[i], PACKET) or PACKET
            self.bytes[a:a + m] = packets[i, 5:5 + m] & 0x7f
            self.trust[a:a + m] = np.clip((0.46 - residual[i]) / 0.2, 0.1, 1) ** 2
        self.known = self.bytes >= 0
        share = np.maximum(np.bincount(self.bytes[self.known], minlength=128) / max(self.known.sum(), 1), 1e-3)
        self.gain = np.log(MATCH / share) - MISS        # a rare byte in common proves more than a space
        self.where = [np.where(self.bytes == x)[0] for x in range(128)]
        self.blocks = -(-(n + WINDOW) // STEP)
        counts = np.array([len(w) for w in self.where])
        self.frequent = [int(x) for x in np.argsort(-counts)[:FREQUENT] if counts[x]]
        self.spectra = [self.spectrum(self.bytes == x) for x in self.frequent] + [self.spectrum(self.known)]

    def spectrum(self, mask):
        padded = np.zeros(self.blocks * STEP + WINDOW, np.float32)
        padded[WINDOW:WINDOW + len(mask)] = mask
        parts = np.lib.stride_tricks.sliding_window_view(padded, BLOCK)[::STEP]
        return np.stack([np.fft.rfft(p).astype(np.complex64) for p in parts])

    @property
    def loss(self):
        return 1 - len(set(self.number.tolist())) / (self.number[-1] - self.number[0] + 1)

    def starts(self):
        b = self.bytes
        marks = sum((b[i:len(b) - 8 + i] == x).astype(int) for i, x in enumerate((0x03, 0x04, 0x01, 0x1e)))
        joined = np.where((marks >= 3) & (b[2:len(b) - 6] == 1) & (b[3:len(b) - 5] == 0x1e))[0] + 2
        alone = np.where((b[:-1] == 1) & (b[1:] == 0x1e))[0]
        return sorted(set(joined.tolist()) | {x for x in alone.tolist() if x % PACKET == 0 or b[x - 1] == -1})

    def piece(self, address):
        out = np.full(WINDOW, -1, np.int16)
        a, b = max(address, 0), min(address + WINDOW, len(self.bytes))
        out[a - address:b - address] = self.bytes[a:b]
        return out

    def scores(self, page):
        """Log-likelihood that the page starts at each address (shifted by WINDOW)."""
        # A sum over the pairs of equal bytes (gain), and over the pairs of known bytes (MISS). The few frequent values,
        # the space above all, make nearly all the pairs: Fourier transforms count them at once, block by block.
        n = len(self.bytes) + WINDOW
        total = 0
        for x, gain, spectrum in zip(self.frequent + [None], [self.gain[x] for x in self.frequent] + [MISS], self.spectra):
            mask = page >= 0 if x is None else page == x
            if mask.any():
                total = total + spectrum * (gain * np.conj(np.fft.rfft(mask.astype(np.float32), BLOCK))).astype(np.complex64)
        s = np.fft.irfft(total, BLOCK, axis=1)[:, :STEP].ravel()[:n].astype(np.float64)
        shifts, gains = [], []
        for x in set(page[page >= 0].tolist()) - set(self.frequent):
            p, q = np.where(page == x)[0], self.where[x]
            if len(q):
                shifts.append((q[None, :] - p[:, None] + WINDOW).ravel())
                gains.append(np.full(len(shifts[-1]), self.gain[x], np.float32))
        if shifts:
            s += np.bincount(np.concatenate(shifts), np.concatenate(gains), n)[:n]
        return s

    def extent(self, page, address):
        """Part of the page where the passage at this address is confirmed, or None."""
        q = self.piece(address)
        both = (page >= 0) & (q >= 0)
        e = np.where(both, np.where(page == q, self.gain[np.maximum(q, 0)] + MISS, MISS), 0)
        row = (np.arange(WINDOW) + address) // PACKET
        first = row[0]
        row = row - first
        value, count = np.bincount(row, e), np.bincount(row, both)
        share = np.bincount(row, both & (page == q)) / np.maximum(count, 1)
        seen = np.where(count >= 6)[0]
        # two pages with the same layout have many codes in common: most bytes must agree, not just the rare ones
        value = np.where(share < CONTRADICTS, -99, np.where(share < AGREES, 0, value))
        good = [j for j in seen if value[j] > 8]
        if not good:
            return None
        middle = max(good, key=lambda j: value[j])
        low = high = middle
        offset = first * PACKET - address
        a, b = 0, WINDOW
        for j in seen[seen > middle]:
            if value[j] < -6:
                b = j * PACKET + offset
                break
            if value[j] > 4:
                high = j
        for j in seen[seen < middle][::-1]:
            if value[j] < -6:
                a = (j + 1) * PACKET + offset
                break
            if value[j] > 4:
                low = j
        return max(a, low * PACKET + offset - MARGIN, 0), min(b, (high + 1) * PACKET + offset + MARGIN, WINDOW)

    def vote(self, passages, clean=False):
        votes = np.zeros((WINDOW, 128), np.float32)
        rows = []
        for address, (a, b) in passages:
            q = self.piece(address)
            j = np.arange(a, b)
            j = j[q[a:b] >= 0]
            rows.append((address, j, q[j]))
            votes[j, q[j]] += self.trust[address + j]
        if clean:                               # again without the packets that contradict the others
            second = np.zeros_like(votes)
            for address, j, v in rows:
                if not len(j):
                    continue
                own = self.trust[address + j]
                others = votes[j].copy()
                others[np.arange(len(j)), v] -= own
                seen = others.sum(1) > 0.05
                agree = seen & (others.argmax(1) == v)
                row = (address + j) // PACKET
                row = row - row[0]
                n, ok = np.bincount(row, seen), np.bincount(row, agree)
                keep = ~((n >= 8) & (ok < 0.45 * n))[row]
                weight = max(0.15, (ok.sum() + 2) / (n.sum() + 4)) ** 3
                second[j[keep], v[keep]] += own[keep] * weight
            votes = second
        return np.where(votes.max(1) > 0, votes.argmax(1), -1).astype(np.int16), votes

    def assemble(self, start):
        """(page bytes, passages, mean weight of the votes), the page being None without a visible end."""
        passages = [(start, (0, FIRST))]
        for _ in range(6):
            page = self.vote(passages)[0]
            s = self.scores(page)
            s[max(0, start + WINDOW - 64):start + WINDOW + 64] = -1e9
            reach = max((p[1][1] for p in passages[1:]), default=0)
            found = [(start, (0, max(FIRST, reach)))]
            for _ in range(40):
                j = int(s.argmax())
                if s[j] < THRESHOLD:
                    break
                s[max(0, j - 1600):j + 1600] = -1e9
                part = self.extent(page, j - WINDOW)
                if part:
                    found.append((j - WINDOW, part))
            if found == passages:
                break
            passages = found
        page, votes = self.vote(passages, clean=True)
        ends = np.where((page[41:-1] == 0x03) & (page[42:] == 0x04) & (votes[41:-1, 0x03] >= 0.02))[0]
        if not len(ends):
            return None, passages, 0.0
        end = int(ends[0]) + 41
        return page[:end], passages, float(votes[:end].sum(1).mean())


def _init(*args):
    global _stream
    _stream = Stream(*args)


def _assemble(start):
    return _stream.assemble(start)


def same(a, b):
    n = min(len(a), len(b))
    x, y = a[14:n], b[14:n]
    both = (x >= 0) & (y >= 0)
    return both.sum() > 0.3 * n and (x == y)[both].mean() > 0.72


def assemble(packets, times, residual, jobs=None, min_passages=3, max_lost=0.4, progress=None, readable=None):
    """Distinct articles of a channel, best first: lists [bytes from SOH, passages, share lost, all the copies].
    readable(page): can its header be read? Such articles are preferred to the others."""
    parts, found = list(sections(packets, times, residual)), []
    for i, (_, *part) in enumerate(parts):
        step = progress and (lambda x, i=i: progress((i + x) / len(parts)))
        found += assemble_section(*part, jobs, min_passages, max_lost, step)
    found.sort(key=lambda f: 3 * f[2] - min(f[3], 1.5))
    out = []
    for page, n, lost, _ in found:
        twin = next((o for o in out if same(o[0], page)), None)
        if twin:
            twin[3].append(page)
        else:
            out.append([page, n, lost, [page]])
    return distinct(out, parts, readable or (lambda page: True))


def assemble_section(packets, times, residual, jobs, min_passages, max_lost, progress):
    stream = Stream(packets, times, residual)
    starts = stream.starts()
    if not starts:
        return []
    starts = starts[::max(1, -(-len(starts) // MOST_STARTS))]
    jobs = max(1, min(jobs or multiprocessing.cpu_count(), len(starts)))
    # A page is received many times, and each time gives a reference. Two good results are enough: the receptions that
    # have already been used twice from their very start are skipped.
    order = [x for i in range(16) for x in starts[i::16]]
    total = max(1, len(order))
    used, found = np.zeros(len(stream.bytes) + 1, np.uint8), []
    with multiprocessing.get_context('spawn').Pool(jobs, _init, (packets, times, residual)) as pool:
        while order:
            batch = []
            while order and len(batch) < jobs * 2:
                x = order.pop(0)
                if used[max(x - 1, 0):x + 2].max() < 2:
                    batch.append(x)
            if progress:
                progress(1 - (len(order) + len(batch)) / total)
            for page, passages, weight in pool.imap_unordered(_assemble, batch):
                if page is None:
                    continue
                for address, (first, _) in passages:
                    if first == 0 and address >= 0:
                        used[address] = min(used[address] + 1, 9)
                lost = float((page < 0).mean())
                if len(passages) >= min_passages and lost <= max_lost:
                    found.append((page, len(passages), lost, weight))
        pool.close()        # leaving 'with' alone kills the workers, which can block for ever when one is just starting
        pool.join()
    return found


def explained(stream, page):
    """Packets that this page explains: (packet number, equal bytes, compared bytes)."""
    s, out = stream.scores(page), []
    while True:
        j = int(s.argmax())
        if s[j] < THRESHOLD:
            break
        s[max(0, j - 1600):j + 1600] = -1e9
        address = j - WINDOW
        part = stream.extent(page, address)
        if not part:
            continue
        q = stream.piece(address)
        at = np.arange(*part)
        at = at[(q[at] >= 0) & (page[at] >= 0)]
        row = (at + address) // PACKET
        if not len(row):
            continue
        first = row.min()
        n, ok = np.bincount(row - first), np.bincount(row - first, page[at] == q[at]).astype(int)
        for k in np.where(n >= 12)[0]:
            out.append((first + k, ok[k], n[k]))
    return np.array(out, int).reshape(-1, 3)


def distinct(articles, parts, readable, share=0.1, margin=3):
    """Every packet belongs to one page: an article is kept if enough of its packets (3, and this share of them) are its
    own, being explained clearly better by it than by the articles already kept. Copies, pieces of pages and mixtures of
    several pages explain nothing more than the real pages. An updated page does, unless only a few characters changed.
    parts: see sections()."""
    claims, size = [[] for _ in articles], 0
    for first, *part in parts:              # one stream at a time: they take much memory
        stream = Stream(*part)
        size = max(size, first + int(stream.number[-1]) + 200)
        for a, c in zip(articles, claims):
            page = np.full(WINDOW, -1, np.int16)
            page[:min(len(a[0]), WINDOW)] = a[0][:WINDOW]
            c.append(explained(stream, page) + (first, 0, 0))
    claims = [np.unique(np.concatenate(c), axis=0) for c in claims]         # the sections overlap
    for c in claims:
        c[:, 0] = np.clip(c[:, 0], 0, size - 1)
    numbered = [readable(a[0]) for a in articles]

    def own(i, others):
        c = claims[i]
        good = c[(c[:, 1] >= 0.85 * c[:, 2]) & (c[:, 1] >= others[c[:, 0]] + margin)]
        return len(np.unique(good[:, 0])) >= max(3, share * len(np.unique(c[:, 0])))

    def best(chosen):
        out = np.zeros(size, int)
        for i in chosen:
            np.maximum.at(out, claims[i][:, 0], claims[i][:, 1])
        return out

    order = sorted(range(len(articles)), key=lambda i: (not numbered[i], 3 * articles[i][2] - min(articles[i][1], 10) / 20))
    seen, kept = np.zeros(size, int), []
    for i in order:
        if own(i, seen):
            kept.append(i)
            np.maximum.at(seen, claims[i][:, 0], claims[i][:, 1])
    for i in kept[::-1]:                    # a mixture may have been taken first
        if not own(i, best(k for k in kept if k != i)):
            kept.remove(i)
    return [articles[i] for i in sorted(kept)]


def sections(packets, times, residual):
    """The channel in overlapping parts: [(first number, packets, times, residual)]."""
    number, _ = unwrap(times, NIBBLE[packets[:, 3]].astype(int))
    firsts = list(range(0, max(int(number[-1]) - OVERLAP, 1), SECTION - OVERLAP))
    for i, first in enumerate(firsts):
        part = (number >= first) & (number < first + SECTION if i < len(firsts) - 1 else True)
        if part.sum() > 1:
            yield int(number[part][0]), packets[part], times[part], residual[part]
