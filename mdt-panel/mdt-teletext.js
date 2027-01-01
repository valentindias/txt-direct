// Copie de data/teletext.js de la Machine du Temps (MDT) — même lecture des .t42 et de l'Antiope que l'import du site.
// À resynchroniser quand le lecteur de MDT change. Servent ici : parseFiles, apercuOf, gzipJSON, gridOf, drawTeletext.
// MDT — Télétexte : lecture des fichiers .t42 (paquets de 42 octets, format vhs-teletext / TXT-DIRECT),
// stockage compact des pages et rendu sur <canvas> avec la police Bedstead (assets/fonts/bedstead.otf).
// Décodeur et rendu repris de TXT-DIRECT (windows/app/teletext.js).
(function () {
// Télétexte : décodage des paquets t42 (Hamming 8/4, parité impaire), reconstitution des pages par vote
// entre leurs répétitions, mise en page (attributs de la norme ETS 300 706) et rendu sur un <canvas>.
// Portage direct de app/teletext.swift (version Mac).
'use strict';

const HAM_CODES = [0x15, 0x02, 0x49, 0x5E, 0x64, 0x73, 0x38, 0x2F, 0xD0, 0xC7, 0x8C, 0x9B, 0xA1, 0xB6, 0xFD, 0xEA];
const popcount = (x) => { let n = 0; while (x) { n += x & 1; x >>= 1; } return n; };
const HAM = new Int8Array(256).map((_, b) => {
  let best = -1, bestD = 9;
  HAM_CODES.forEach((c, v) => { const d = popcount(b ^ c); if (d < bestD) { bestD = d; best = v; } });
  return bestD <= 1 ? best : -1;
});
const PARITY = new Uint8Array(256).map((_, b) => popcount(b) & 1);
const ham = (b) => HAM[b];

// Jeux de caractères nationaux (tableau 36)
const NAT_POS = [0x23, 0x24, 0x40, 0x5B, 0x5C, 0x5D, 0x5E, 0x5F, 0x60, 0x7B, 0x7C, 0x7D, 0x7E];
const NAT_TABLES = [
  ['£', '$', '@', '←', '½', '→', '↑', '#', '―', '¼', '‖', '¾', '÷'],   // anglais
  ['#', '$', '§', 'Ä', 'Ö', 'Ü', '^', '_', '°', 'ä', 'ö', 'ü', 'ß'],   // allemand
  ['#', '¤', 'É', 'Ä', 'Ö', 'Å', 'Ü', '_', 'é', 'ä', 'ö', 'å', 'ü'],   // suédois / finnois
  ['£', '$', 'é', '°', 'ç', '→', '↑', '#', 'ù', 'à', 'ò', 'è', 'ì'],   // italien
  ['é', 'ï', 'à', 'ë', 'ê', 'ù', 'î', '#', 'è', 'â', 'ô', 'û', 'ç'],   // français
  ['ç', '$', '¡', 'á', 'é', 'í', 'ó', 'ú', '¿', 'ü', 'ñ', 'è', 'à'],   // espagnol / portugais
  ['#', 'ů', 'č', 'ť', 'ž', 'ý', 'í', 'ř', 'é', 'á', 'ě', 'ú', 'š'],   // tchèque / slovaque
];
const CHARSET_NAMES = [
  ['Anglais', 'English', 'Inglês'], ['Allemand', 'German', 'Alemão'], ['Suédois / Finnois', 'Swedish / Finnish', 'Sueco / Finlandês'],
  ['Italien', 'Italian', 'Italiano'], ['Français', 'French', 'Francês'], ['Espagnol / Portugais', 'Spanish / Portuguese', 'Espanhol / Português'],
  ['Tchèque / Slovaque', 'Czech / Slovak', 'Checo / Eslovaco'],
];
function ttChar(b, national) {
  const i = NAT_POS.indexOf(b);
  if (i >= 0) return NAT_TABLES[national >= 0 && national < NAT_TABLES.length ? national : 0][i];
  return String.fromCharCode(b);
}

/** Dernières copies d'une rangée ; résultat = octet le plus fréquent par colonne parmi ceux de parité correcte. */
class Votes {
  constructor() { this.copies = []; this.next = 0; this.cached = null; }
  get count() { return this.copies.length; }
  add(bytes) {
    if (this.copies.length < 24) this.copies.push(bytes); else { this.copies[this.next] = bytes; this.next = (this.next + 1) % 24; }
    this.cached = null;
  }
  result() {
    if (this.cached) return this.cached;
    const n = this.copies.length ? this.copies[0].length : 0;
    const out = new Uint8Array(n).fill(0x20), counts = new Int32Array(128);
    for (let i = 0; i < n; i++) {
      let best = -1, bestCount = 0;
      for (const c of this.copies) {
        const b = c[i];
        if (!PARITY[b]) continue;
        const v = b & 0x7F;
        if (++counts[v] > bestCount) { bestCount = counts[v]; best = v; }
      }
      for (const c of this.copies) counts[c[i] & 0x7F] = 0;
      if (best >= 0) out[i] = best;
    }
    return (this.cached = out);
  }
}

/** Vote sur les copies d'une rangée. On garde les 48 copies les plus fiables (et non les dernières reçues),
 *  puis chaque copie vote avec un poids qui baisse avec ses désaccords : une copie propre l'emporte sur deux
 *  copies abîmées de la même façon. */
class RowVotes {
  constructor() { this.data = new Uint8Array(40 * 4); this.n = 0; this.dis = []; this.ref = null; this.refAge = 0; this.cached = null; }
  disagreeAt(j, r) { let d = 0; const o = j * 40; for (let i = 0; i < 40; i++) { const b = this.data[o + i]; if (!PARITY[b] || (b & 0x7F) !== r[i]) d++; } return d; }
  vote(w) {
    const out = new Uint8Array(40).fill(0x20), score = new Float64Array(128);
    for (let i = 0; i < 40; i++) {
      let best = -1, bestScore = 0;
      for (let j = 0; j < this.n; j++) {
        const b = this.data[j * 40 + i];
        if (!PARITY[b]) continue;
        const v = b & 0x7F;
        score[v] += w ? w[j] : 1;
        if (score[v] > bestScore) { bestScore = score[v]; best = v; }
      }
      for (let j = 0; j < this.n; j++) score[this.data[j * 40 + i] & 0x7F] = 0;
      if (best >= 0) out[i] = best;
    }
    return out;
  }
  /** Consensus simple, recalculé de temps en temps : sert à juger les nouvelles copies. */
  reference() {
    if (!this.ref || this.refAge >= 8) {
      this.ref = this.vote(null);
      for (let j = 0; j < this.n; j++) this.dis[j] = this.disagreeAt(j, this.ref);
      this.refAge = 0;
    }
    return this.ref;
  }
  add(bytes) {
    if (bytes.length < 40) return;
    this.cached = null; this.refAge++;
    if (this.n < RowVotes.capacity) {
      if ((this.n + 1) * 40 > this.data.length) { const d = new Uint8Array(Math.min(RowVotes.capacity, this.n * 2) * 40); d.set(this.data); this.data = d; }
      this.data.set(bytes.subarray(0, 40), this.n * 40); this.dis.push(0); this.n++; this.ref = null;
      return;
    }
    const r = this.reference();
    let d = 0;
    for (let i = 0; i < 40; i++) { const b = bytes[i]; if (!PARITY[b] || (b & 0x7F) !== r[i]) d++; }
    let worst = 0;
    for (let j = 1; j < this.n; j++) if (this.dis[j] > this.dis[worst]) worst = j;
    if (d >= this.dis[worst]) return;
    this.data.set(bytes.subarray(0, 40), worst * 40); this.dis[worst] = d;
  }
  result() {
    if (this.cached) return this.cached;
    const r0 = this.vote(null), w = new Float64Array(this.n);
    for (let j = 0; j < this.n; j++) { const d = this.disagreeAt(j, r0); w[j] = 1 / ((1 + d) * (1 + d)); }
    return (this.cached = this.vote(w));
  }
}
RowVotes.capacity = 48;

/** Une version du contenu d'une sous-page. Une page mise à jour pendant l'enregistrement (actualités, météo…)
 *  en a plusieurs : on n'en affiche qu'une, au lieu de mélanger l'ancienne et la nouvelle. */
class TTVersion {
  constructor() { this.rows = new Array(25).fill(null); this.copies = 0; this.last = 0; }
  get rowCount() { let c = 0; for (const r of this.rows) if (r) c++; return c; }
}

class SubPage {
  constructor() { this.seen = 0; this.transmissions = 0; this.real = false; this.nationalVotes = new Int32Array(8); this.header = new Votes(); this.versions = []; this.tx = new Map(); }
  get national() { let m = 0; for (let i = 1; i < 8; i++) if (this.nationalVotes[i] > this.nationalVotes[m]) m = i; return m; }
  get hasRows() { return this.tx.size > 0 || this.versions.some((v) => v.rowCount > 0); }
  /** Range la diffusion reçue dans la version qui lui ressemble, ou en ouvre une nouvelle si son texte diffère
   *  de toutes sur plus de la moitié des caractères lisibles (vrai changement de contenu, pas du bruit). */
  closeTransmission(serial) {
    if (!this.tx.size) return;
    let bestV = null, bestRatio = 2, overlap = false;
    for (const v of this.versions) {
      let diff = 0, cmp = 0;
      for (const [r, bytes] of this.tx) {
        const rv = v.rows[r];
        if (!rv) continue;
        const cons = rv.reference();
        for (let i = 0; i < 40; i++) { if (!PARITY[bytes[i]]) continue; cmp++; if (cons[i] !== (bytes[i] & 0x7F)) diff++; }
      }
      if (cmp < 20) continue;
      overlap = true;
      const ratio = diff / cmp;
      if (ratio < bestRatio) { bestRatio = ratio; bestV = v; }
    }
    let target;
    if (bestV && bestRatio <= 0.5) target = bestV;
    else if (!overlap && this.versions.length) target = this.versions.reduce((a, b) => (b.copies > a.copies ? b : a));   // diffusion partielle
    else {
      if (this.versions.length >= 8) {
        let i = 0;
        this.versions.forEach((v, k) => { const w = this.versions[i]; if (v.copies < w.copies || (v.copies === w.copies && v.last < w.last)) i = k; });
        this.versions.splice(i, 1);
      }
      target = new TTVersion();
      this.versions.push(target);
    }
    for (const [r, bytes] of this.tx) { if (!target.rows[r]) target.rows[r] = new RowVotes(); target.rows[r].add(bytes); }
    target.copies++; target.last = serial;
    this.tx = new Map();
  }
  /** Version affichée : la plus reçue, puis la plus complète, puis la plus récente. */
  get bestVersion() {
    let best = null;
    for (const v of this.versions) {
      if (!best || v.copies > best.copies || (v.copies === best.copies && (v.rowCount > best.rowCount || (v.rowCount === best.rowCount && v.last > best.last)))) best = v;
    }
    return best;
  }
}

/** Reçoit le flux t42 (42 octets par paquet) en continu et reconstitue les pages. */
class TeletextStore {
  constructor(minSeen = 2) {
    this.minSeen = minSeen; this.subpages = new Map(); this.current = new Map(); this.pending = new Uint8Array(0);
    this.status = new Votes(); this.dayVotes = new Map(); this.minuteVotes = new Map(); this.version = 0; this.packets = 0;
    this.serial = 0; this.openPages = new Set();
  }
  closeSub(sp) { if (!sp.tx.size) return; sp.transmissions++; sp.closeTransmission(++this.serial); this.openPages.delete(sp); }
  /** Range les diffusions encore ouvertes, pour que l'affichage les prenne en compte. */
  flushOpen() { for (const sp of [...this.openPages]) this.closeSub(sp); }
  feed(buf) {
    let p = buf;
    if (this.pending.length) { p = new Uint8Array(this.pending.length + buf.length); p.set(this.pending); p.set(buf, this.pending.length); }
    let off = 0;
    for (; p.length - off >= 42; off += 42) this.process(p, off);
    this.pending = p.slice(off);
    this.version++;
  }
  process(p, o) {
    const a = ham(p[o]), b = ham(p[o + 1]);
    if (a < 0 || b < 0) return;
    this.packets++;
    const mag = (a & 7) === 0 ? 8 : (a & 7);
    const row = (a >> 3) | (b << 1);
    if (row === 0) {
      const h = [];
      for (let i = 2; i <= 9; i++) h.push(ham(p[o + i]));
      const prev = this.current.get(mag);
      if (prev) this.closeSub(prev);
      if (h.includes(-1)) { this.current.delete(mag); return; }
      const units = h[0], tens = h[1];
      let page = (mag << 8) | (tens << 4) | units, fallback = false;
      let sub = h[2] | ((h[3] & 7) << 4) | (h[4] << 8) | ((h[5] & 3) << 12);
      if (units === 0xF && tens === 0xF) {
        // en-tête « FF » : numéro repris du texte de l'en-tête s'il commence par le chiffre du magazine
        const fromText = this.pageFromHeaderText(p, o, mag);
        if (fromText == null) { this.current.delete(mag); return; }
        page = fromText; sub = 0; fallback = true;
      }
      let byPage = this.subpages.get(page);
      if (!byPage) { byPage = new Map(); this.subpages.set(page, byPage); }
      let sp = byPage.get(sub);
      if (!sp) { sp = new SubPage(); byPage.set(sub, sp); }
      this.closeSub(sp);
      sp.seen++;
      if (!fallback) sp.real = true;
      const c = h[7];
      sp.nationalVotes[(((c >> 1) & 1) << 2) | (((c >> 2) & 1) << 1) | ((c >> 3) & 1)]++;
      sp.header.add(p.slice(o + 10, o + 42));
      this.current.set(mag, sp);
    } else if (row >= 1 && row <= 24) {
      const sp = this.current.get(mag);
      if (!sp) return;
      sp.tx.set(row, p.slice(o + 2, o + 42));
      this.openPages.add(sp);
    } else if (row === 30 && mag === 8) {
      this.parse830(p, o);
    }
  }
  pageFromHeaderText(p, o, mag) {
    let digits = [];
    for (let i = 10; i < 42; i++) {
      const b = p[o + i], c = b & 0x7F;
      const isDigit = PARITY[b] && c >= 0x30 && c <= 0x39;
      if (isDigit) digits.push(c - 0x30);
      if (!isDigit || i === 41) {
        if (digits.length === 3 && digits[0] === mag % 10 && mag !== 0) return (mag << 8) | (digits[1] << 4) | digits[2];
        if (!isDigit) digits = [];
      }
    }
    return null;
  }
  /** Paquet 8/30 : texte d'état et, en format 1, date (jour julien modifié) et heure UTC. */
  parse830(p, o) {
    const dc = ham(p[o + 2]);
    if (dc < 0) return;
    this.status.add(p.slice(o + 22, o + 42));
    if (dc >> 1 !== 0) return;
    const b = [12, 13, 14, 15, 16, 17].map((i) => p[o + i]);
    const nib = [b[0] & 15, b[1] >> 4, b[1] & 15, b[2] >> 4, b[2] & 15, b[3] >> 4, b[3] & 15, b[4] >> 4, b[4] & 15];
    const d = nib.map((n) => (n - 1) & 0xF);
    if (d.some((x) => x > 9)) return;
    const mjd = d.slice(0, 5).reduce((a2, x) => a2 * 10 + x, 0);
    const hh = d[5] * 10 + d[6], mm = d[7] * 10 + d[8];
    if (hh >= 24 || mm >= 60 || mjd <= 44239 || mjd >= 62502) return;
    this.dayVotes.set(mjd, (this.dayVotes.get(mjd) || 0) + 1);
    const k = (mjd - 40587) * 86400 + hh * 3600 + mm * 60;
    this.minuteVotes.set(k, (this.minuteVotes.get(k) || 0) + 1);
  }
  pageList() {
    this.flushOpen();
    const out = [];
    for (const [page, subs] of this.subpages) {
      if (((page >> 4) & 0xF) > 9 || (page & 0xF) > 9) continue;     // pages hexadécimales : pas pour l'affichage
      let good = [...subs].filter(([, s]) => s.transmissions >= this.minSeen && s.hasRows);
      // en-têtes de remplissage rangés ici d'après leur texte (ex. « RTPtexto 100 ») : écartés dès que la page
      // a été reçue avec son vrai numéro
      if (good.some(([, s]) => s.real)) good = good.filter(([, s]) => s.real);
      if (!good.length) continue;
      const top = Math.max(...good.map(([, s]) => s.transmissions));
      out.push({ page, subs: good.filter(([, s]) => s.transmissions * 8 >= top).map(([k]) => k).sort((x, y) => x - y) });
    }
    return out.sort((x, y) => x.page - y.page);
  }
  render(page, sub) {
    this.flushOpen();
    const sp = this.subpages.get(page)?.get(sub);
    if (!sp) return null;
    const rows = Array.from({ length: 25 }, () => new Uint8Array(40).fill(0x20));
    const h = sp.header.result();
    for (let i = 0; i < Math.min(32, h.length); i++) rows[0][8 + i] = h[i];
    const ver = sp.bestVersion;
    if (ver) for (let r = 1; r <= 24; r++) if (ver.rows[r]) rows[r] = ver.rows[r].result();
    return { rows, national: sp.national };
  }
  broadcast() {
    const info = { status: null, date: null, hasTime: false };
    if (this.status.count >= 3) {
      const s = Array.from(this.status.result(), (c) => (c < 0x20 ? ' ' : ttChar(c, 0))).join('').trim();
      if (s.length >= 2) info.status = s;
    }
    let day = null, n = 0;
    for (const [k, v] of this.dayVotes) if (v > n) { n = v; day = k; }
    if (day != null && n >= 3) {
      const start = (day - 40587) * 86400;
      let first = null;
      for (const [k, v] of this.minuteVotes) if (k >= start && k < start + 86400 && v >= 2 && (first == null || k < first)) first = k;
      info.date = new Date((first ?? start) * 1000);
      info.hasTime = first != null;
    }
    return info;
  }
}

/** Applique les attributs d'espacement d'une page. `prefix` remplit les colonnes 0–7 de la rangée 0. */
function layoutPage(d, prefix) {
  const cell = () => ({ ch: 0x20, fg: 7, bg: 0, mosaic: false, separated: false, flash: false, conceal: false, dh: false, hidden: false });
  const grid = Array.from({ length: 25 }, () => Array.from({ length: 40 }, cell));
  let r = 0;
  while (r < 25) {
    const row = Uint8Array.from(d.rows[r]);
    if (r === 0) for (let i = 0; i < 8; i++) row[i] = i < prefix.length ? prefix.charCodeAt(i) : 0x20;
    let fg = 7, bg = 0, mosaic = false, sep = false, flash = false, conceal = false, dh = false, hold = false;
    let held = 0x20, heldSep = false, rowHasDH = false;
    for (let c = 0; c < 40; c++) {
      const b = row[c] & 0x7F;
      switch (b) {                       // « Set-At »
        case 0x09: flash = false; break;
        case 0x0C: if (dh) held = 0x20; dh = false; break;
        case 0x18: conceal = true; break;
        case 0x19: sep = false; break;
        case 0x1A: sep = true; break;
        case 0x1C: bg = 0; break;
        case 0x1D: bg = fg; break;
        case 0x1E: hold = true; break;
      }
      const ce = { ch: 0x20, fg, bg, mosaic: false, separated: false, flash, conceal, dh, hidden: false };
      if (b < 0x20) {
        if (hold && mosaic && held !== 0x20) { ce.ch = held; ce.mosaic = true; ce.separated = heldSep; }
      } else if (mosaic && (b & 0x20)) {
        ce.ch = b; ce.mosaic = true; ce.separated = sep; held = b; heldSep = sep;
      } else ce.ch = b;
      grid[r][c] = ce;
      if (b <= 0x07) { fg = b; if (mosaic) held = 0x20; mosaic = false; conceal = false; }         // « Set-After »
      else if (b === 0x08) flash = true;
      else if (b === 0x0D) { if (r > 0 && r < 23) { if (!dh) held = 0x20; dh = true; rowHasDH = true; } }
      else if (b >= 0x10 && b <= 0x17) { fg = b - 0x10; mosaic = true; conceal = false; }
      else if (b === 0x1F) hold = false;
    }
    if (rowHasDH) {
      for (let c = 0; c < 40; c++) grid[r + 1][c] = { ...cell(), bg: grid[r][c].bg, hidden: true };
      r += 2;
    } else r++;
  }
  return grid;
}

let metrics = null;
function fontMetrics(ctx) {
  if (metrics) return metrics;
  ctx.save();
  ctx.font = '100px Bedstead, monospace';
  const t = ctx.measureText('M');
  ctx.restore();
  const m = { adv: t.width || 60, asc: t.fontBoundingBoxAscent || 80, desc: t.fontBoundingBoxDescent || 20 };
  if (document.fonts && document.fonts.check('100px Bedstead')) metrics = m;   // ne garder qu'une fois la police chargée
  return m;
}

const TT_RGB = ['#000', '#f00', '#0f0', '#ff0', '#00f', '#f0f', '#0ff', '#fff'];

/** Dessine une grille 40 × 25 sur un contexte 2D (police Bedstead chargée par la page). */
function drawTeletext(ctx, w, h, grid, national, reveal, flashOn, transparent = false) {
  const cw = w / 40, ch = h / 25;
  ctx.clearRect(0, 0, w, h);
  if (!transparent) { ctx.fillStyle = '#000'; ctx.fillRect(0, 0, w, h); }
  if (!grid) return;
  for (let r = 0; r < 25; r++) for (let c = 0; c < 40; c++) {
    const bg = grid[r][c].bg;
    if (!bg) continue;
    ctx.fillStyle = TT_RGB[bg];
    ctx.fillRect(Math.floor(c * cw), Math.floor(r * ch), Math.ceil(cw) + 1, Math.ceil(ch) + 1);
  }
  const bits = [0x01, 0x02, 0x04, 0x08, 0x10, 0x40], ys = [0, 0.3, 0.7, 1.0];
  ctx.textBaseline = 'alphabetic';
  for (let r = 0; r < 25; r++) for (let c = 0; c < 40; c++) {
    const e = grid[r][c];
    if (e.hidden || (e.ch === 0x20 && !e.ul)) continue;
    if (e.flash && !flashOn) continue;
    if (e.conceal && !reveal) continue;
    const x = c * cw, y = r * ch, hh = e.dh ? ch * 2 : ch, ww = e.dw ? cw * 2 : cw;     // dw, ul, glyph : Antiope seulement
    ctx.fillStyle = TT_RGB[e.fg];
    if (e.ul) { ctx.fillRect(x, y + hh * 0.92, ww + 0.4, hh * 0.08); if (e.ch === 0x20) continue; }
    if (e.mosaic) {
      for (let i = 0; i < 6; i++) if (e.ch & bits[i]) {
        let bx = x + (i % 2) * cw / 2, bw = cw / 2, by = y + ys[i >> 1] * hh, bh = (ys[(i >> 1) + 1] - ys[i >> 1]) * hh;
        if (e.separated) { bx += cw / 6; bw -= cw / 6; bh -= hh / 10; } else { bw += 0.4; bh += 0.4; }
        ctx.fillRect(bx, by, bw, bh);
      }
    } else if (e.ch === 0x7F) {
      ctx.fillRect(x, y, cw + 0.4, hh + 0.4);
    } else {
      // comme sur Mac : la case = chasse × (hampe + jambage) de la police, étirée pour remplir la cellule
      const m = fontMetrics(ctx);
      ctx.save();
      ctx.translate(x, y);
      ctx.scale(ww / m.adv, hh / (m.asc + m.desc));
      ctx.font = '100px Bedstead, monospace';
      ctx.fillText(e.glyph || ttChar(e.ch, national), 0, m.asc);
      ctx.restore();
    }
  }
}


// ── Spécifique MDT ──────────────────────────────────────────────────────────

const hex = (n, w) => n.toString(16).toUpperCase().padStart(w, '0');

function b64(bytes) { let s = ''; for (let i = 0; i < bytes.length; i++) s += String.fromCharCode(bytes[i]); return btoa(s); }
function unb64(s) { const b = atob(s), out = new Uint8Array(b.length); for (let i = 0; i < b.length; i++) out[i] = b.charCodeAt(i); return out; }

/** Texte lisible d'une rangée (codes de contrôle → espaces). */
function rowText(row, national) {
  let s = '';
  for (let i = 0; i < row.length; i++) { const c = row[i] & 0x7F; s += c < 0x20 ? ' ' : ttChar(c, national); }
  return s;
}

/**
 * Lit un fichier .t42 et renvoie les pages prêtes à être enregistrées :
 *   pages : { "100": { "0000": { n: <jeu national>, d: <base64 de 25 × 40 octets> } } }
 *   service : nom diffusé (paquet 8/30) ou, à défaut, texte d'en-tête le plus fréquent
 *   date / time : date et heure de diffusion (UTC, paquet 8/30) si présentes
 */
// Nom plausible (lettres, chiffres, ponctuation simple) : écarte le bruit d'un paquet 8/30 mal reçu.
const plausible = (s) => !!s && /^[\p{L}\d .'&+!-]+$/u.test(s) && (s.match(/\p{L}/gu) || []).length >= 3;

/**
 * files : [{ name, buffer }] — un .t42 complet et/ou sa version corrigée « -squash.t42 » (TXT-DIRECT).
 * Pages tirées de la version corrigée si elle est fournie (chaque page y figure une fois, déjà
 * corrigée), sinon du fichier complet avec un vote sur au moins 2 réceptions ; date et heure de
 * diffusion tirées du fichier complet (la version corrigée n'a plus les paquets 8/30).
 */
function parseT42(files) {
  const squash = files.filter((f) => /squash/i.test(f.name));
  const full = files.filter((f) => !/squash/i.test(f.name));
  // Pages assemblées comme dans l'aperçu de TXT-DIRECT : à partir du fichier complet, toutes les diffusions d'une
  // page sont cumulées rangée par rangée (certaines chaînes, comme RTP, n'en envoient qu'une partie à chaque fois).
  // La version corrigée (-squash) garde chaque diffusion à part : elle ne sert que si le fichier complet manque.
  const store = new TeletextStore(full.length ? 2 : 1);
  (full.length ? full : squash).forEach((f) => store.feed(new Uint8Array(f.buffer)));
  const info = store;
  const pages = {}, headers = new Map();
  let nPages = 0, nSubs = 0;
  for (const { page, subs } of store.pageList()) {
    const key = hex(page, 3);
    for (const sub of subs) {
      const d = store.render(page, sub);
      if (!d) continue;
      const flat = new Uint8Array(1000);
      d.rows.forEach((r, i) => flat.set(r.subarray(0, 40), i * 40));
      for (let i = 0; i < 8; i++) flat[i] = 0x20;
      (pages[key] = pages[key] || {})[hex(sub, 4)] = { n: d.national, d: b64(flat) };
      nSubs++;
      // en-tête sans numéro de page ni heure : nom du service
      // (mots avant le premier mot contenant un chiffre : « CEEFAX 100 Mon 12 Jan » → « CEEFAX »)
      const words = rowText(d.rows[0].subarray(8, 40), d.national).trim().split(/\s+/);
      const cut = words.findIndex((w) => /\d/.test(w));
      const h = (cut < 0 ? words : words.slice(0, cut)).join(' ').trim();
      if (h.length >= 3) headers.set(h, (headers.get(h) || 0) + 1);
    }
    if (pages[key]) nPages++;
  }
  const bc = info.broadcast();
  let header = '', best = 0;
  for (const [k, v] of headers) if (v > best) { best = v; header = k; }
  const iso = bc.date ? bc.date.toISOString() : '';
  return {
    pages, nPages, nSubs, packets: store.packets,
    service: plausible(bc.status) ? bc.status : '', header: plausible(header) ? header : '',
    fromFull: full.length > 0, fromSquash: !full.length && squash.length > 0, hasDate: !!bc.date,
    date: iso ? iso.slice(0, 10) : '', time: iso && bc.hasTime ? iso.slice(11, 16) : '',
  };
}

/** Liste triée des pages d'un objet pages (clés « 100 », « 1A0 »…), décimales d'abord.
 *  Les clés viennent des contributeurs et sont insérées dans le HTML : toute autre forme est ignorée. */
function pageKeys(pages) {
  const ok = Object.keys(pages || {}).filter((k) => /^([1-8][0-9A-F]{2}|[0-9A-F]{3}-([0-9A-F]{3}|XXX))$/.test(k));
  const rank = (k) => (k.length === 3 ? parseInt(k, 16) : (parseInt(k.slice(0, 3), 16) + 1) * 0x2000 + (k.endsWith('XXX') ? 0x1FFF : parseInt(k.slice(4), 16)));
  return ok.sort((a, b) => rank(a) - rank(b));
}

// ── Antiope ─────────────────────────────────────────────────────────────────────
// Télétexte français des années 80. TXT-DIRECT écrit « <capture>-antiope.json » :
//   { format: 'antiope', services: [{ channel, name, pages: [{ page, version, copies, lost, rows }] }] }
// Une rangée = [caractères, couleurs, fonds, attributs en hexadécimal]. Dans MDT, la clé d'une page est
// « voie-numéro » (« 007-002 », « 007-XXX » si le numéro est illisible), ses versions tiennent lieu de sous-pages.
const isAntiope = (key) => /^[0-9A-F]{3}-/.test(key || '');

function antiopeGrid(entry) {
  const blank = () => ({ ch: 0x20, fg: 7, bg: 0, mosaic: false, separated: false, flash: false, conceal: false, dh: false, hidden: false });
  const rows = Array.isArray(entry.a) ? entry.a : [];
  return Array.from({ length: 25 }, (_, r) => {
    const row = Array.isArray(rows[r]) ? rows[r].map(String) : [];
    const chars = Array.from(row[0] || '');
    return Array.from({ length: 40 }, (_, c) => {
      const e = blank(), g = chars[c];
      if (g === undefined) return e;
      const f = parseInt((row[3] || '').substr(c * 2, 2), 16) || 0;
      e.fg = (+(row[1] || '')[c] || 0) & 7; e.bg = (+(row[2] || '')[c] || 0) & 7;
      e.mosaic = !!(f & 1); e.separated = !!(f & 2); e.flash = !!(f & 4); e.conceal = !!(f & 8);
      e.dh = !!(f & 0x10) && r < 24; e.dw = !!(f & 0x20); e.hidden = !!(f & 0x40); e.ul = !!(f & 0x80);
      if (e.mosaic) e.ch = g.charCodeAt(0) & 0x7F;
      else if (g !== ' ') { e.ch = 0x21; e.glyph = g; }
      return e;
    });
  });
}

const ANTIOPE_MONTHS = ['JANVIER', 'FEVRIER', 'MARS', 'AVRIL', 'MAI', 'JUIN', 'JUILLET', 'AOUT', 'SEPTEMBRE', 'OCTOBRE', 'NOVEMBRE', 'DECEMBRE'];
/** Date la plus citée dans les pages, si elles donnent l'année (« JEUDI 12 JUILLET 84 », « 12/07/84 », « 12-7-84 »). */
function antiopeDate(texts) {
  const votes = new Map();
  const add = (d, m, y) => {
    y = +y < 100 ? 1900 + +y : +y; d = +d; m = +m;
    if (y < 1976 || y > 1996 || m < 1 || m > 12 || d < 1 || d > 31) return;
    const k = y + '-' + String(m).padStart(2, '0') + '-' + String(d).padStart(2, '0');
    votes.set(k, (votes.get(k) || 0) + 1);
  };
  for (const raw of texts) {
    const s = raw.toUpperCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '');
    for (const m of s.matchAll(/(?<![\d.\/-])(\d{1,2})([-.\/])(\d{1,2})\2(\d{4}|\d{2})(?!\d)/g)) add(m[1], m[3], m[4]);
    for (const m of s.matchAll(new RegExp('(?<!\\d)(\\d{1,2}) +(' + ANTIOPE_MONTHS.join('|') + ') +(\\d{4}|\\d{2})(?!\\d)', 'g'))) add(m[1], ANTIOPE_MONTHS.indexOf(m[2]) + 1, m[3]);
  }
  const best = [...votes].sort((a, b) => b[1] - a[1])[0];
  return best && best[1] >= 2 ? best[0] : '';
}

/** Lit le fichier de TXT-DIRECT. maxLost : octets manquants acceptés ; la meilleure version d'une page est gardée
 *  si elle passe ce seuil. Même forme de résultat que parseT42, plus services { voie: nom }. */
function parseAntiope(json, maxLost = Infinity) {
  if (!json || json.format !== 'antiope' || !Array.isArray(json.services)) throw new Error('antiope-format');
  const pages = {}, services = {}, texts = [];
  let nPages = 0, nSubs = 0, skipped = 0;
  for (const s of json.services) {
    const ch = String(s.channel || '');
    if (!/^[0-9A-F]{3}$/.test(ch) || !Array.isArray(s.pages)) continue;
    for (const p of s.pages) {
      const key = ch + '-' + (/^[0-9A-F]{3}$/.test(p.page) ? p.page : 'XXX');
      if (!Array.isArray(p.rows) || p.rows.length !== 25) continue;
      const lost = Math.max(0, Number(p.lost) || 0);
      if (lost > maxLost) { skipped++; continue; }
      const subs = pages[key] = pages[key] || {};
      if (!Object.keys(subs).length) nPages++;
      const entry = { a: p.rows.map((row) => row.slice(0, 4).map(String)), l: lost, c: Number(p.copies) || 0 };
      subs[String(Object.keys(subs).length + 1).padStart(4, '0')] = entry;
      nSubs++;
      texts.push(textOf(entry));
      services[ch] = String(s.name || '').slice(0, 40);
    }
  }
  const names = Object.values(services).filter(Boolean);
  return { antiope: true, pages, nPages, nSubs, skipped, services, service: names.join(' · '), header: names.join(' '),
    fromFull: true, date: antiopeDate(texts), time: '' };
}

/** Norme d'un ensemble de pages, d'après leurs clés : 'teletext', 'antiope' ou 'teletext+antiope' (les deux à la fois). */
function normeOf(pages) {
  const keys = pageKeys(pages), a = keys.some(isAntiope), t = keys.some((k) => !isAntiope(k));
  return a && t ? 'teletext+antiope' : a ? 'antiope' : 'teletext';
}

/** Fichiers choisis par l'utilisateur ([{ name, buffer }]) : .t42 (télétexte), .json (Antiope) ou les deux, réunis dans
 *  la même capture (les numéros « 100 » et « 007-002 » ne se mélangent pas). `norme` dit ce qui a vraiment donné des pages. */
function parseFiles(files, maxLost) {
  const json = files.find((f) => /\.json$/i.test(f.name)), t42 = files.filter((f) => /\.t42$/i.test(f.name));
  const a = json ? parseAntiope(JSON.parse(new TextDecoder().decode(json.buffer)), maxLost) : null;
  const t = t42.length || !json ? parseT42(t42.length ? t42 : files) : null;
  const one = !t || (a && a.nPages && !t.nPages) ? a : !a || !a.nPages ? t : null;
  if (one) return { ...one, norme: one === a ? 'antiope' : 'teletext', skipped: a ? a.skipped : 0 };
  // date, heure et nom du service : ceux du télétexte d'abord, plus fiables ; l'Antiope complète
  return { ...t, antiope: true, norme: 'teletext+antiope', pages: { ...t.pages, ...a.pages }, nPages: t.nPages + a.nPages, nSubs: t.nSubs + a.nSubs,
    skipped: a.skipped, services: a.services, service: [t.service || t.header, a.service].filter(Boolean).join(' · '),
    date: t.date || a.date, parts: { teletext: t.nPages, antiope: a.nPages } };
}

/** Grille affichable d'une sous-page enregistrée (avec « P100 » dans les 8 premières colonnes). */
function gridOf(entry, pageKey) {
  if (entry.a) return antiopeGrid(entry);
  const flat = unb64(entry.d);
  const rows = Array.from({ length: 25 }, (_, r) => flat.subarray(r * 40, r * 40 + 40));
  return layoutPage({ rows }, ('P' + pageKey).padEnd(8, ' '));
}

/** Texte brut d'une sous-page (recherche). */
function textOf(entry) {
  const g = gridOf(entry, '');
  return g.map((row) => row.map((e) => (e.mosaic || e.hidden || e.ch <= 0x20 ? ' ' : e.glyph || ttChar(e.ch, entry.n))).join('').replace(/\s+$/, '')).join('\n');
}

/** Aperçu enregistré avec les métadonnées (≈ 1,4 Ko) : page 100 si présente, sinon la première. */
function apercuOf(pages) {
  const keys = pageKeys(pages);
  if (!keys.length) return null;
  if (isAntiope(keys[0])) {     // pas de page 100 : la plus remplie, parmi les mieux reçues
    let best = null, score = -Infinity;
    for (const p of keys) {
      const e = pages[p][Object.keys(pages[p]).sort()[0]];
      const s = antiopeGrid(e).flat().filter((x) => x.bg || x.mosaic).length - 25 * (e.l || 0);
      if (s > score) { score = s; best = { p, a: e.a, l: e.l }; }
    }
    return best;
  }
  const k = keys.indexOf('100') !== -1 ? '100' : keys[0];
  const e = pages[k][Object.keys(pages[k]).sort()[0]];
  return { p: k, n: e.n, d: e.d };
}

// ── Stockage des pages hors de Firebase ─────────────────────────────────────────
// Les pages d'une capture (JSON compressé) sont dans la base MySQL du site, via api/teletext.php.
// Firebase ne garde que les métadonnées, dont « fichier » {v, taille} quand les pages y sont.
// Les anciennes captures (sans « fichier ») ont encore leurs pages dans teletext_pages/{id}.
// window.MDT_TT_STORE : adresse du site qui héberge api/ ('' = ce site).
function storeBase() {
  const b = window.MDT_TT_STORE || '';
  return b && !b.endsWith('/') ? b + '/' : b;
}

async function gzipJSON(obj) {
  const stream = new Blob([JSON.stringify(obj)]).stream().pipeThrough(new CompressionStream('gzip'));
  return new Uint8Array(await new Response(stream).arrayBuffer());
}

async function gunzipJSON(buf) {
  const u = new Uint8Array(buf);
  // Si le serveur a déjà décompressé (Content-Encoding), le contenu est du JSON direct.
  if (u[0] !== 0x1f || u[1] !== 0x8b) return JSON.parse(new TextDecoder().decode(u));
  const stream = new Blob([u]).stream().pipeThrough(new DecompressionStream('gzip'));
  return JSON.parse(await new Response(stream).text());
}

async function storeCall(method, id, body, raw) {
  const user = firebase.auth().currentUser;
  if (!user) throw new Error('auth');
  const token = await user.getIdToken();
  let res;
  try {
    res = await fetch(storeBase() + 'api/teletext.php?id=' + encodeURIComponent(id), {
      method, body, headers: { Authorization: 'Bearer ' + token, 'Content-Type': 'application/octet-stream' },
    });
  } catch (e) { throw new Error('store-unreachable'); }
  if (raw && res.ok) return res.arrayBuffer();
  let out = {};
  try { out = await res.json(); } catch (e) { /* réponse non JSON (PHP absent…) */ }
  if (!res.ok || !out.ok) throw new Error('store-' + (out.error || res.status));
  return out;
}

/** Enregistre (ou remplace) les pages d'une capture dont les métadonnées existent déjà. */
async function savePages(id, pages) {
  const gz = await gzipJSON(pages);
  const out = await storeCall('POST', id, gz);
  return { v: out.v, taille: out.taille };
}

/** Pages d'une capture : base MySQL du site si « fichier », sinon l'ancien emplacement Firebase. */
async function loadPages(id, cap) {
  if (cap && cap.fichier && cap.fichier.v) {
    return gunzipJSON(await storeCall('GET', id, undefined, true));
  }
  const snap = await firebase.database().ref('teletext_pages/' + id).once('value');
  return snap.val() || {};
}

/** Supprime les pages de la base du site (sans erreur si elles n'y sont pas). */
async function deletePages(id) {
  return storeCall('DELETE', id);
}

window.MDT_TT = { parseT42, parseAntiope, parseFiles, normeOf, isAntiope, pageKeys, gridOf, textOf, drawTeletext, CHARSET_NAMES, hex,
  apercuOf, savePages, loadPages, deletePages, gzipJSON, gunzipJSON };
})();
