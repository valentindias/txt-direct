# Antiope pages shown while the tape is being recorded, for TXT-DIRECT (GPL-3.0, like the rest of vhs-teletext).
#
# One process reads the new frames of the growing .vbi file, another one rebuilds the pages in short rounds from what
# has been read so far. Both run at low priority: the capture must not lose a frame. When the recording stops, the
# packets are saved, and the full extraction (antiope.py --resume) only has to read the frames that are missing.

import multiprocessing
import os
import pathlib
import queue
import signal
import sys
import time

import numpy as np

from . import antiope, didon_assembly
from .vbi.viterbi import NIBBLE

CHUNK = 100             # frames, as in the full extraction: the packets are then exactly the same
BEFORE = 1500           # frames read before the moment when the signal was recognised
WINDOW = 5 * 60 * 25    # frames in which the passages of a page are looked for; older pages are kept as they are
ROUND = 15.0            # seconds spent on the assembly before the pages are shown again
ENOUGH = 100            # packets below which a channel is not shown: most of them are misread addresses


def low_priority():
    if hasattr(os, 'nice'):
        os.nice(10)
    else:               # Windows
        import ctypes
        kernel = ctypes.windll.kernel32
        kernel.GetCurrentProcess.restype = ctypes.c_void_p
        kernel.SetPriorityClass.argtypes = ctypes.c_void_p, ctypes.c_uint32
        kernel.SetPriorityClass(kernel.GetCurrentProcess(), 0x4000)     # BELOW_NORMAL_PRIORITY_CLASS


def input_closed():
    """Has the application closed our standard input? Never waits: on Windows, a thread blocked on it would also block
    the start of the other process."""
    if os.name != 'nt':
        import select
        return bool(select.select([0], [], [], 0)[0]) and not os.read(0, 4096)
    import ctypes
    import msvcrt
    peek = ctypes.windll.kernel32.PeekNamedPipe
    peek.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint32] + [ctypes.c_void_p] * 3
    return not peek(msvcrt.get_osfhandle(0), None, 0, None, None, None)


class Channel(object):
    def __init__(self):
        self.packets, self.times, self.residual = [], [], []
        self.pages, self.tried = [], {}         # [bytes, passages, share lost, copies, weight]; start -> packets known then

    def add(self, packets, times, residual):
        self.packets.append(packets)
        self.times.append(times)
        self.residual.append(residual)

    @property
    def size(self):
        return sum(map(len, self.packets))

    def keep(self, page, passages, lost, weight):
        rank = lambda p: 3 * p[2] - min(p[4], 1.5)
        new = [page, passages, lost, [page], weight]
        for i, old in enumerate(self.pages):
            if didon_assembly.same(old[0], page):
                best = new if rank(new) <= rank(old) else old
                best[3] = [best[0]] + [c for c in old[3] + [page] if c is not best[0]][-7:]
                self.pages[i] = best
                return
        self.pages.append(new)

    def work(self, seconds):
        """Looks for new pages, and for better versions of the known ones, during this time."""
        end = time.monotonic() + seconds
        packets, times, residual = map(np.concatenate, (self.packets, self.times, self.residual))
        recent = times >= times[-1] - WINDOW
        packets, times, residual = packets[recent], times[recent], residual[recent]
        if len(packets) < 20:
            return
        stream = didon_assembly.Stream(packets, times, residual)
        number = stream.number
        todo = []
        for x in stream.starts():
            k = min(np.searchsorted(number, x // didon_assembly.PACKET), len(times) - 1)
            key = float(times[k]), x % didon_assembly.PACKET
            before = self.tried.get(key, 0)
            if self.size >= 1.4 * before:       # worth another try once there is much more to compare it with
                todo.append((before, -x, key))
        used = set()
        for _, x, key in sorted(todo):          # never tried first, then the latest ones
            if time.monotonic() > end:
                break
            if -x in used:
                continue
            self.tried[key] = self.size
            page, passages, weight = stream.assemble(-x)
            if page is None or not len(page):
                continue
            used.update(a for a, (first, _) in passages if first == 0)
            lost = float((page < 0).mean())
            if len(passages) >= 2 and lost <= 0.4:
                self.keep(page, len(passages), lost, weight)


def results(channels):
    """Pages known so far, in the form that antiope.export expects."""
    whole, rebuilt = [], {}
    for name, c in sorted(channels.items()):
        if c.size < ENOUGH:
            continue
        # pages read directly are shown, holes included, until enough have been rebuilt to take their place
        direct = sum(1 for _ in antiope.decode_packets(np.concatenate(c.packets)).result())
        if len(c.pages) >= max(1, direct / 2):
            pages = sorted(c.pages, key=lambda p: 3 * p[2] - min(p[4], 1.5))
            rebuilt[name] = [p[:4] for p in pages]
        else:
            whole += c.packets
    packets = np.concatenate(whole) if whole else np.zeros((0, antiope.SIZE), np.uint8)
    return antiope.Assembled(antiope.decode_packets(packets), rebuilt)


def assembler(inbox, folder, name):
    low_priority()
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    channels, parent = {}, multiprocessing.parent_process()
    while parent.is_alive():
        try:
            news = [inbox.get(timeout=2)]
        except queue.Empty:
            continue
        while True:
            try:
                news.append(inbox.get_nowait())
            except queue.Empty:
                break
        for packets, times, residual in news:
            prefix = NIBBLE[packets[:, :5]]
            good = (prefix >= 0).all(1)
            address = prefix[:, 0].astype(int) * 256 + prefix[:, 1] * 16 + prefix[:, 2]
            for a in np.unique(address[good]):
                k = good & (address == a)
                channels.setdefault('%03X' % a, Channel()).add(packets[k], times[k], residual[k])
        busy = [c for c in channels.values() if c.size >= ENOUGH]
        for c in busy:
            c.work(ROUND / len(busy))
        if busy:
            pages = antiope.export(results(channels), folder, name, live=True)
            print('PAGES', pages, flush=True)


def follow(path, folder, card='cx231xx', start=None, stdin=False):
    """Reads the capture while it grows, until SIGTERM, or the end of the standard input (stdin=True: Windows has no
    SIGTERM). The packets are left in <folder>/live.npz."""
    path, folder = pathlib.Path(path), pathlib.Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    stopping = []
    signal.signal(signal.SIGTERM, lambda *_: stopping.append(1))
    context, parent = multiprocessing.get_context('spawn'), os.getppid()
    inbox = context.Queue()
    worker = context.Process(target=assembler, args=(inbox, str(folder), path.stem), daemon=True)
    worker.start()
    low_priority()
    _, length, lines, _ = antiope.CARDS[card]
    size = lambda: path.stat().st_size // (length * lines)
    first = max(0, size() - BEFORE if start is None else start) // CHUNK * CHUNK
    frame, found = first, []
    try:
        while not stopping and os.getppid() == parent and not (stdin and input_closed()):
            if size() < frame + CHUNK:
                time.sleep(0.3)
                continue
            _, packets, times, residual = antiope._chunk((str(path), card, frame, CHUNK))
            frame += CHUNK
            found.append((packets, times, residual))
            if len(packets):
                inbox.put(found[-1])
            print('LIVE', frame, antiope.full_packets(packets), flush=True)
    finally:
        worker.kill()
    packets, times, residual = map(np.concatenate, zip(*found)) if found else (np.zeros((0, antiope.SIZE), np.uint8), np.zeros(0), np.zeros(0))
    part = folder / 'part.npz'
    np.savez(part, first=first, last=frame, packets=packets, times=times, residual=residual)
    antiope.replace(part, folder / 'live.npz')
    sys.stdout.flush()
    os._exit(0)         # without waiting for the queue of a worker that is gone
