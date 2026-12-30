// Fabrique des captures .t42 (dossier en argument) et vérifie le service reconnu par windows/app/teletext.js.
'use strict';
const fs = require('fs'), path = require('path');
const { TeletextStore, ham, PARITY } = require('../windows/app/teletext.js');
const H = [...Array(16).keys()].map((v) => [...Array(256).keys()].find((b) => ham(b) === v && [0, 1, 2, 3, 4, 5, 6, 7].every((k) => ham(b ^ (1 << k)) === v)));
const par = (c) => (PARITY[c] ? c : c | 0x80);
const text = (s, n) => [...s.padEnd(n).slice(0, n)].map((c) => par(c.charCodeAt(0)));
const packet = (mag, row, rest) => [H[(mag & 7) | ((row & 1) << 3)], H[row >> 1], ...rest];
const header = (page, s) => packet(page >> 8, 0, [H[page & 15], H[(page >> 4) & 15], H[0], H[0], H[0], H[0], H[0], H[0], ...text(s, 32)]);
const pages = (s, n) => Array.from({ length: n }, () => [header(0x100, s), packet(1, 1, text('Bonjour tout le monde, page 100', 40))]).flat();
const status = (s) => packet(8, 30, [H[0], ...Array(19).fill(par(0x20)), ...text(s, 20)]);
let seed = 1; const rnd = () => (seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648;
const noisy = (list, p) => list.map((b) => b.map((x, i) => { for (let k = 0; k < 8; k++) if (i > 9 && rnd() < p) x ^= 1 << k; return x; }));
const cases = {
  ceefax: [pages('CEEFAX 100  Tue 29 Dec 09:15/00', 5), 'CEEFAX'],
  oracle: [pages('ORACLE 100 Tue29 Dec ITV 0915:00', 5), 'ORACLE'],
  minuscules: [pages('\x02Ceefax\x07100 Tue 29 Dec\x0309:15/00', 5), 'CEEFAX'],
  rtp: [pages('RTPtexto 100  ter 29 dez 09:15:00', 5), 'RTP TEXTO'],
  inconnu: [pages('tt-TV1  100 di 17 jun 09:15:00', 5), null],
  une_seule_lecture: [[...pages('CEEFAX 100', 1), ...pages('inconnu 100', 4)], null],
  paquet_8_30: [[...pages('inconnu 100', 5), status('BBC1 CEEFAX'), status('BBC1 CEEFAX')], 'CEEFAX'],
  bruit: [noisy(pages('CEEFAX 100  Tue 29 Dec 09:15/00', 60), 0.02), 'CEEFAX'],
  hasard: [Array.from({ length: 20000 }, () => Array.from({ length: 42 }, () => Math.floor(rnd() * 256))), null],
};
const dir = process.argv[2], lines = []; let bad = 0;
for (const name of Object.keys(cases).sort()) {
  const [list, want] = cases[name], data = Uint8Array.from(list.flat());
  if (data.length !== list.length * 42) throw new Error(`${name} : paquet de mauvaise longueur`);
  fs.writeFileSync(path.join(dir, `${name}.t42`), data);
  const s = new TeletextStore(); s.feed(data);
  const got = s.broadcast().service; if (got !== want) bad++;
  console.log(got === want ? 'OK   ' : 'FAUX ', name, got);
  lines.push(`${name}.t42 ${s.pageList().length} ${got || '-'}`);
}
fs.writeFileSync(path.join(dir, 'js.txt'), lines.join('\n') + '\n');
process.exit(bad ? 1 : 0);
