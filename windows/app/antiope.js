// Antiope (télétexte français des années 80) : lecture du fichier <capture>-antiope.json écrit par le décodeur
// (vendor/teletext/antiope.py). Portage de app/antiope.swift (version Mac).
'use strict';

/** Numéro donné aux pages dont l'en-tête n'a pas pu être lu. */
const UNKNOWN = 0xFFF;

function cells(rows) {
  if (!Array.isArray(rows) || rows.length !== 25) return null;
  const grid = [];
  for (const row of rows) {
    if (!Array.isArray(row) || row.length !== 4) return null;
    const ch = [...row[0]];
    if (ch.length !== 40 || row[1].length !== 40 || row[2].length !== 40 || row[3].length !== 80) return null;
    grid.push(ch.map((c, i) => {
      const f = parseInt(row[3].substr(2 * i, 2), 16), mosaic = !!(f & 1);
      return { ch: mosaic ? c.codePointAt(0) & 0x7F : c === ' ' ? 0x20 : 0x21, glyph: mosaic || c === ' ' ? null : c,
        fg: row[1][i] & 7, bg: row[2][i] & 7, mosaic, separated: !!(f & 2), flash: !!(f & 4), conceal: !!(f & 8),
        dh: !!(f & 0x10), dw: !!(f & 0x20), hidden: !!(f & 0x40), lined: !!(f & 0x80) };
    }));
  }
  return grid;
}
const visible = (grid) => grid.reduce((n, r) => n + r.filter((c) => !c.hidden && c.ch !== 0x20 && c.glyph !== '\uFFFD').length, 0);

/** Services [{ channel, name, label, readable, pages: Map(numéro → versions, la meilleure d'abord) }] ; [] si illisible. */
function parseAntiope(text) {
  let d;
  try { d = JSON.parse(text); } catch (_) { return []; }
  if (!d || d.format !== 'antiope' || !Array.isArray(d.services)) return [];
  const out = [];
  for (const s of d.services) {
    const pages = new Map(), all = [];
    for (const p of s.pages) {
      const grid = cells(p.rows);
      if (!grid) continue;
      const n = /^[0-9A-F]{3}$/i.test(p.page) ? parseInt(p.page, 16) : UNKNOWN;
      const v = { lost: p.lost, copies: p.copies, grid };
      if (!pages.has(n)) pages.set(n, []);
      pages.get(n).push(v); all.push(v);
    }
    if (!all.length) continue;
    // faux pour une voie mal lue : sans nom, et avec une seule page trouée ou rien que des pages presque vides
    const readable = !!s.name || all.some((v) => (v.lost <= 100 || all.length > 1) && visible(v.grid) >= 40);
    out.push({ channel: s.channel, name: s.name || '', label: s.name || s.channel, readable, pages, count: all.length });
  }
  return out.sort((a, b) => b.count - a.count || (a.channel < b.channel ? -1 : 1));
}
/** De vraies pages : au moins trois numéros différents avec du texte sur une même voie (ni mire, ni identification du réseau). */
const antiopeReal = (services) => services.some((s) => [...s.pages].filter(([n, v]) => n !== UNKNOWN && v.some((x) => visible(x.grid) >= 40)).length >= 3);
const pageList = (service) => [...service.pages.keys()].sort((a, b) => a - b).map((page) => ({ page, subs: service.pages.get(page).map((_, i) => i) }));

module.exports = { UNKNOWN, parseAntiope, antiopeReal, pageList };
