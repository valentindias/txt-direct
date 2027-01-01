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
  ['Anglais', 'English', 'Inglês', 'Inglés', 'Englisch', 'Inglese'], ['Allemand', 'German', 'Alemão', 'Alemán', 'Deutsch', 'Tedesco'], ['Suédois / Finnois', 'Swedish / Finnish', 'Sueco / Finlandês', 'Sueco / Finés', 'Schwedisch / Finnisch', 'Svedese / Finlandese'],
  ['Italien', 'Italian', 'Italiano', 'Italiano', 'Italienisch', 'Italiano'], ['Français', 'French', 'Francês', 'Francés', 'Französisch', 'Francese'], ['Espagnol / Portugais', 'Spanish / Portuguese', 'Espanhol / Português', 'Español / Portugués', 'Spanisch / Portugiesisch', 'Spagnolo / Portoghese'],
  ['Tchèque / Slovaque', 'Czech / Slovak', 'Checo / Eslovaco', 'Checo / Eslovaco', 'Tschechisch / Slowakisch', 'Ceco / Slovacco'],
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

/** Services de la norme B (WST) reconnus par leur nom dans l'en-tête des pages ou le paquet 8/30 : texte cherché
 *  (en capitales) → nom affiché. Même liste dans app/teletext.swift. */
const SERVICES = [
  ['CEEFAX', 'CEEFAX'], ['ORACLE', 'ORACLE'], ['4-TEL', '4-TEL'], ['AERTEL', 'AERTEL'],
  ['TELETEKST', 'TELETEKST'], ['VIDEOTEXT', 'VIDEOTEXT'], ['ARDTEXT', 'ARDTEXT'], ['ZDFTEXT', 'ZDFTEXT'],
  ['RTPTEXTO', 'RTP TEXTO'], ['TELEVIDEO', 'TELEVIDEO'],
];

/** Reçoit le flux t42 (42 octets par paquet) en continu et reconstitue les pages. */
/** Ligne faite seulement de lettres et d'espaces, comme dans une vraie page. */
function cleanText(p, a, b) {
  let letters = 0, blanks = 0; const seen = new Set();
  for (let i = a; i < b; i++) {
    const c = p[i] & 0x7F, l = c | 0x20;
    if (c <= 0x20) blanks++; else if (l >= 0x61 && l <= 0x7A) letters++;
    seen.add(c);
  }
  return letters >= 22 && letters + blanks >= 37 && seen.size > 10;
}

class TeletextStore {
  constructor(minSeen = 2) {
    this.minSeen = minSeen; this.subpages = new Map(); this.current = new Map(); this.pending = new Uint8Array(0);
    this.status = new Votes(); this.dayVotes = new Map(); this.minuteVotes = new Map(); this.version = 0; this.packets = 0; this.cleanRows = 0;
    this.serial = 0; this.openPages = new Set(); this.serviceVotes = new Map();
  }
  /** De vraies lignes de texte ont été lues : un signal Antiope décodé comme du télétexte n'en donne aucune. */
  get real() { return this.cleanRows >= 3; }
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
    if (row >= 1 && row <= 23 && this.cleanRows < 3 && cleanText(p, o + 2, o + 42)) this.cleanRows++;
    if (row === 0) {
      this.findService(p.subarray(o + 10, o + 42));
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
  /** Cherche un nom de service connu dans un texte reçu (parité fausse : caractère ignoré, donc nom non reconnu). */
  findService(bytes) {
    const s = Array.from(bytes, (b) => (PARITY[b] && (b & 0x7F) >= 0x20 ? String.fromCharCode(b & 0x7F) : ' ')).join('').toUpperCase();
    for (const [text, name] of SERVICES) if (s.includes(text)) this.serviceVotes.set(name, (this.serviceVotes.get(name) || 0) + 1);
  }
  /** Paquet 8/30 : texte d'état et, en format 1, date (jour julien modifié) et heure UTC. */
  parse830(p, o) {
    const dc = ham(p[o + 2]);
    if (dc < 0) return;
    this.status.add(p.slice(o + 22, o + 42));
    this.findService(p.subarray(o + 22, o + 42));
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
    const info = { service: null, status: null, date: null, hasTime: false };
    // le plus lu, à partir de 2 lectures ; à égalité, l'ordre de la liste
    let most = 1;
    for (const [, name] of SERVICES) { const v = this.serviceVotes.get(name); if (v > most) { most = v; info.service = name; } }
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

/**
 * Pages HTML à partir de l'assemblage de l'aperçu (rangées cumulées sur toutes les diffusions, jeu de
 * caractères de la chaîne ou choisi) — même format que « teletext html » pour le rendu teletext-web.
 * Renvoie le nombre de pages écrites. `charset` : -1 = celui annoncé par la chaîne.
 */
function exportHTML(store, dir, charset, fs, path) {
  const hex = (n, w) => n.toString(16).toUpperCase().padStart(w, '0');
  const list = store.pageList();
  const existing = new Set(list.map((p) => hex(p.page, 3)));
  const esc = (c) => (c === '&' ? '&amp;' : c === '<' ? '&lt;' : c === '>' ? '&gt;' : c);
  const links = (t) => t.replace(/(\d{3})(?!\d)|[&<>]|[^&<>\d]+|\d/g, (m, n, off) =>
    n && !/\d/.test(t[off - 1] || '') && existing.has(n) ? `<a href="${n}.html">${n}</a>` : [...m].map(esc).join(''));
  const ch = (c, national) => {
    if (c.hidden) return ' ';
    if (c.mosaic) return String.fromCharCode((c.separated ? 0xEDE0 : 0xEE00) + (c.ch & 0x7F));
    const b = c.ch & 0x7F;
    return b < 0x20 ? ' ' : ttChar(b, national);
  };
  const rowHTML = (row, national) => {
    let out = '<span class="row">';
    for (let i = 0; i < row.length;) {
      const a = row[i];
      let j = i, text = '';
      while (j < row.length && row[j].fg === a.fg && row[j].bg === a.bg && row[j].flash === a.flash &&
             row[j].conceal === a.conceal && row[j].dh === a.dh) text += ch(row[j++], national);
      const cls = `f${a.fg} b${a.bg}` + (a.dh ? ' dh' : '') + (a.flash ? ' fl' : '') + (a.conceal ? ' cn' : '');
      out += `<span class="${cls}">${links(text)}</span>`;
      i = j;
    }
    return out + '</span>';
  };
  let written = 0;
  for (const info of list) {
    const label = hex(info.page, 3);
    const subs = [];
    for (const sub of info.subs) {
      const d = store.render(info.page, sub);
      if (!d) continue;
      const national = charset >= 0 ? charset : d.national;
      const grid = layoutPage(d, `   P${label}`);
      subs.push(`<div class="subpage" id="${hex(sub, 4)}">${grid.map((r) => rowHTML(r, national)).join('')}</div>`);
    }
    if (!subs.length) continue;
    fs.writeFileSync(path.join(dir, `${label}.html`), `<html>
    <head>
        <meta http-equiv="Content-Type" content="text/html; charset=utf-8">
        <title>Page ${label}</title>
        <link rel="stylesheet" type="text/css" href="teletext.css" title="Default Style"/>
        <link rel="alternative stylesheet" type="text/css" href="teletext-noscanlines.css" title="No Scanlines"/>
        <script type="text/javascript" src="cssswitch.js"></script>
    </head>
    <body onload="set_style_from_cookie()">
    ${subs.join('\n    ')}
    </body>
</html>
`);
    written++;
  }
  return written;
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
    if (e.hidden || e.ch === 0x20) continue;
    if (e.flash && !flashOn) continue;
    if (e.conceal && !reveal) continue;
    const x = c * cw, y = r * ch, hh = e.dh ? ch * 2 : ch, ww = e.dw ? cw * 2 : cw;   // dw, glyph, lined : Antiope seulement
    ctx.fillStyle = TT_RGB[e.fg];
    if (e.mosaic) {
      for (let i = 0; i < 6; i++) if (e.ch & bits[i]) {
        let bx = x + (i % 2) * ww / 2, bw = ww / 2, by = y + ys[i >> 1] * hh, bh = (ys[(i >> 1) + 1] - ys[i >> 1]) * hh;
        if (e.separated) { bx += cw / 6; bw -= cw / 6; bh -= hh / 10; } else { bw += 0.4; bh += 0.4; }
        ctx.fillRect(bx, by, bw, bh);
      }
    } else if (e.ch === 0x7F && !e.glyph) {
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
      if (e.lined) ctx.fillRect(x, y + hh * 0.94, ww + 0.4, Math.max(1, hh * 0.05));
    }
  }
}

module.exports = { TeletextStore, layoutPage, drawTeletext, ttChar, CHARSET_NAMES, ham, PARITY, exportHTML };
