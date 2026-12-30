"""Essai de bout en bout du décodeur Antiope sur un signal de synthèse. Voir tests/antiope.sh"""
import pathlib, subprocess, sys, threading, time
import numpy as np
from antiope_signal import *
from teletext import antiope


def pages():
    out = {}
    for n in range(1, 13):
        c = at(0) + txt(f'ANTIOPE  P{n:03d}   essai de synthèse')
        c += at(3, 3) + esc(0x4f, 0x41) + txt(f'PAGE {n}')
        c += at(6) + esc(0x54) + txt(' ') + esc(0x43) + txt('Météo : à Troyes, ça gèle dès ce soir ')
        c += at(8, 2) + [0x0e, 0x0e] + esc(0x42) + [0x20 + (n * 7 + i) % 32 for i in range(20)] + [0x5f, 0x12, 0x45] + [0x0f, 0x0f]
        for r in range(10, 20):
            c += at(r) + txt(''.join(chr(33 + (n * 31 + r * 17 + i * i) % 62) for i in range(36)))
        c += at(22) + esc(0x48) + txt('clignotant')
        out[f'{n:03d}'] = c
    return out


def language():
    """Règles de la spécification TDF, sans signal."""
    show = lambda codes, **h: antiope.Screen({'page': '001', 'Y21': 8, 'Y24': 7, **h}, codes)
    row = lambda s, r: s.text()[r]
    assert row(show(at(2) + [0x19, 0, 0x42, 0x65, 0x12, 0x43]), 2) == 'éééé', 'NUL dans une séquence, REP'
    assert row(show(at(2) + txt('A') + [0x12, 0x42, 0x12, 0x42] + txt('B')), 2) == 'AAAAAB', 'REP doublé'
    s = show(at(2) + txt('oui') + [0x1f, 0x7e, 0x7e] + txt('non') + at(3) + txt('ici'))
    assert (row(s, 2), row(s, 3)) == ('oui', 'ici') and 'non' not in ''.join(s.text()), 'sous-article inconnu'
    assert row(show(at(2) + [0x1b, 0x25, 0x30, 0x41, 0x1d, 0x41] + txt('x')), 2) == 'x', 'extensions ESC et SS3'
    s = show([0x1b, 0x23, 0x2f, 0x41] + at(2) + txt('r') + [0x1e] + at(3) + txt('b'))
    assert (s.cells[2][0].fg, s.cells[3][0].fg) == (1, 7), 'attribut au niveau article'
    s = show(at(5) + esc(0x4f) + txt('AB') + at(4, 2) + txt('x'))
    assert row(s, 4) == ' x' and row(s, 5) == '  B' and not s.cells[5][0].wide, 'conflit de tailles'
    s = show(at(4) + txt('A') + esc(0x52) + txt('b c'))
    assert [c.bg for c in s.cells[4][:4]] == [0, 0, 2, 2], 'délimiteur de fond'
    s = show(at(4) + txt('x'), Y23=4 | 8, Y22=2, Y24=8 | 3, Y21=8 | 4)
    c = s.cells[4][0]
    assert (c.fg, c.bg, c.flash, c.lined, c.conceal) == (4, 3, True, True, True), 'valeurs par défaut de l\'en-tête'
    assert len(antiope.G2) == 31 + 1 + 31 and antiope.G2[0x7a] == 'œ' and antiope.G2[0x3f] == '¿' and antiope.G2[0x7e] == 'ŋ', 'G2'
    assert antiope.sextant(0x7f) == '█' and antiope.sextant(0x21) == '\U0001fb00' and antiope.sextant(0x35) == '▌'
    # page en deux tronçons
    parts = article('456', at(2) + txt('haut'), link=0) + article('456', at(9) + txt('bas'), link=9)
    (_, n, _, _, h, b), = antiope.decode_packets(packets(parts * 3)).result()
    assert (row(antiope.Screen(h, b), 2), row(antiope.Screen(h, b), 9)) == ('haut', 'bas'), 'tronçons'
    # rupture d'indice autour d'un paquet vide : pas une perte
    pk = packets(article('001', at(2) + txt('A' * 60)))
    empty = pk[:1].copy(); empty[0, 3:5] = HAMMING[9], HAMMING[0]
    stream = antiope.channels(np.concatenate([pk[:1], empty, pk[1:]]))['07B']
    assert -1 not in stream, 'paquet vide'
    print('langage : conforme')


def noise(rng, frames):
    return np.clip(16 + rng.normal(0, 4, (frames * 36, 1440)), 1, 254).astype(np.uint8)


def magazine(rng):
    """Pages d'un même service : logo et mise en page communs, textes différents."""
    words = 'le la de du un une et à sur pour dans avec film journal météo sport soir matin neige vent route série débat'.split()
    out = {}
    for n in range(1, 13):
        c = at(0) + txt('ANTIOPE  1      12/01') + at(1) + [0x0e, 0x0e] + esc(0x46) + [0x20 + i * 5 % 32 for i in range(38)] + [0x0f, 0x0f]
        c += at(2, 36) + esc(0x56) + txt(f' {n:02d} ')
        for row in range(5, 21, 2):
            line = ' '.join(rng.choice(words, 5))[:32]
            c += at(row) + esc(0x43, 0x4d) + txt(f'{rng.integers(8, 24)}H{rng.integers(0, 60):02d}') + at(row, 8) + esc(0x46) + txt(line)
        c += at(24, 8) + esc(0x40, 0x53) + txt(' SUITE PROGRAMME ')
        out[f'{n:03d}'] = c
    return out


def damaged(folder, used, opts):
    """Cassette abîmée : 3 lignes sur 4 perdues, vitesse variable. Aucune page n'est reçue entière."""
    rng = np.random.default_rng(3)
    sent = magazine(rng)
    truth = {p: antiope.Screen({'page': p, 'Y21': 12, 'Y24': 7}, c).text() for p, c in sent.items()}
    loop = [b for p, c in sent.items() for b in article(p, c, 12)]
    pk = packets(loop * 32)
    frames = -(-len(pk) // len(used))
    vbi = noise(rng, frames)
    where = (np.arange(frames)[:, None] * 36 + used).ravel()[:len(pk)]
    keep = rng.random(len(pk)) >= 0.75
    vbi[where[keep]] = signal(pk[keep], rng, **opts)
    vbi.tofile(folder / 'abimee.vbi')
    _, got, times, residual = antiope.read_vbi_timed(folder / 'abimee.vbi')
    before = sum(antiope.Screen(h, b).text() == truth.get(n) for _, n, v, _, h, b in antiope.decode_packets(got).result())
    found = {}
    for _, n, _, _, h, b in antiope.decode_timed(got, times, residual).result():
        found.setdefault(n, []).append(antiope.Screen(h, b).text())
    good = sum(t in found.get(p, []) for p, t in truth.items())
    print(f'abîmée     {len(pk)} paquets émis, {len(got)} lus ; pages exactes {good}/{len(truth)} (sans assemblage : {before}), '
          f'{sum(map(len, found.values()))} pages proposées')
    return good < 11


def live(folder):
    """La même cassette pendant son enregistrement, puis l'extraction qui reprend ce qui a été lu."""
    data, vbi, out = (folder / 'abimee.vbi').read_bytes(), folder / 'direct.vbi', folder / 'direct'
    size = 36 * 1440
    cut = len(data) // size * 6 // 10 * size
    vbi.write_bytes(data[:cut])
    p = subprocess.Popen([sys.executable, '-m', 'teletext.antiope', '--live', '--stdin', str(vbi), str(out)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    lines = []
    reader = threading.Thread(target=lambda: lines.extend(p.stdout), daemon=True)
    reader.start()
    with open(vbi, 'ab') as f:
        for a in range(cut, len(data), 700000):         # sans égard pour les limites d'images
            f.write(data[a:a + 700000]); f.flush(); time.sleep(0.02)
    end = time.time() + 60
    last = f'LIVE {len(data) // size // 100 * 100} '
    while time.time() < end and not (any(l.startswith(last) for l in lines) and lines[-1].startswith('PAGES')):
        time.sleep(0.2)
    p.stdin.close()
    code = p.wait(20)
    shown = [int(l.split()[1]) for l in lines if l.startswith('PAGES')]
    full, resumed = antiope.read_vbi_timed(vbi), antiope.read_vbi_timed(vbi, resume=out / 'live.npz')
    alike = all(np.array_equal(a, b) for a, b in zip(full[1:], resumed[1:]))
    known = len(np.load(out / 'live.npz')['packets']) if (out / 'live.npz').exists() else 0
    print(f'en direct  {shown[-1] if shown else 0} pages montrées ; reprise de {known} paquets sur {len(full[1])}, résultat identique : {"oui" if alike else "NON"}')
    return code != 0 or not shown or shown[-1] < 10 or not alike or not known


def main(folder):
    language()
    sent = pages()
    truth = {p: antiope.Screen({'page': p, 'Y21': 12, 'Y24': 7}, c).text() for p, c in sent.items()}
    assert truth['001'][6].strip() == 'Météo : à Troyes, ça gèle dès ce soir', truth['001'][6]
    loop = [b for p, c in sent.items() for b in article(p, c, 12)]
    folder = pathlib.Path(folder)
    failed = False
    used = [13, 14, 15, 31, 32, 33]         # rangs des lignes TV 19-21 et 331-333
    vhs = dict(cutoff=2.6e6, noise=6)
    for name, copies, lost, wanted, opts in (
            ('propre', 2, 0, 12, dict(cutoff=5e6, noise=1)), ('vhs', 6, 0, 12, vhs), ('vhs-secam', 6, 0, 12, dict(vhs, secam=25)),
            ('pertes 5%', 12, 0.05, 12, vhs), ('mauvais', 12, 0, 12, dict(cutoff=2.1e6, noise=9)),
            ('horloge', 6, 0, 12, dict(vhs, clock=0.003)), ('limite 1', 12, 0, 0, dict(cutoff=1.8e6, noise=9)), ('limite 2', 12, 0, 0, dict(cutoff=1.6e6, noise=12))):
        rng = np.random.default_rng(1)
        pk = packets(loop * copies)
        frames = -(-len(pk) // len(used))
        vbi = noise(rng, frames)
        where = (np.arange(frames)[:, None] * 36 + used).ravel()[:len(pk)]
        keep = rng.random(len(pk)) >= lost
        vbi[where[keep]] = signal(pk, rng, **opts)[keep]
        f = folder / f'{name}.vbi'
        vbi.tofile(f)
        lines, got = antiope.read_vbi(f)
        same = {p.tobytes() for p in pk}
        exact = sum(p.tobytes() in same for p in got)
        found = {n: antiope.Screen(h, b).text() for _, n, v, _, h, b in antiope.decode_packets(got).result() if v == 1}
        good = sum(found.get(p) == t for p, t in truth.items())
        print(f'{name:10} {keep.sum()} paquets émis, {len(got)} lus, {exact} exacts ; pages exactes {good}/{len(truth)}')
        got.tofile(folder / f'{name}.didon')
        failed |= good < wanted
        if name == 'vhs':
            antiope.export(antiope.decode_packets(got), folder / 'html')
    failed |= damaged(folder, used, dict(vhs, clock=0.003))
    failed |= live(folder)
    # télétexte ordinaire (6,9375 Mbit/s, code 27) et bruit seul : rien ne doit être pris pour de l'Antiope
    rng = np.random.default_rng(2)
    vbi = noise(rng, 100)
    wst = rng.integers(0, 256, (1200, 42), np.uint8)
    vbi[(np.arange(100)[:, None] * 36 + np.arange(6, 18)).ravel()] = signal(wst, rng, bitrate=6937500.0, sync=(0x55, 0x55, 0x27), **vhs)
    vbi.tofile(folder / 'ceefax.vbi')
    _, got = antiope.read_vbi(folder / 'ceefax.vbi')
    print(f'ceefax     1200 lignes de télétexte ordinaire et 2400 de bruit : {len(got)} prises pour de l\'Antiope')
    return failed or len(got) > 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1]))
