// TXT-DIRECT pour Windows — interface et logique (équivalent de main.swift + ui.swift + live.swift sur Mac).
// Capture : module natif vgbcapture(.exe) (libusb ; sous Windows, pilote WinUSB requis), images VBI brutes
// sur sa sortie standard → fichier .vbi ; aperçu vidéo + son dans un fichier projeté en mémoire ;
// télétexte décodé en direct par vhs-teletext (Python embarqué), affiché par teletext.js.
'use strict';
const { ipcRenderer } = require('electron');
const fs = require('fs');
const path = require('path');
const os = require('os');
const { spawn } = require('child_process');
const { TeletextStore, layoutPage, drawTeletext, ttChar, CHARSET_NAMES, exportHTML } = require('./teletext.js');
const { UNKNOWN, parseAntiope, antiopeReal, pageList } = require('./antiope.js');

const isWin = process.platform === 'win32';
const isLinux = process.platform === 'linux';
const FRAME = 51840;                    // image VBI : 36 lignes × 1440 octets
let P = null;                           // chemins (ressources, dossiers système)

// ---------- Réglages mémorisés ----------
const prefs = JSON.parse(localStorage.getItem('prefs') || '{}');
const pref = (k, d) => (k in prefs ? prefs[k] : d);
const setPref = (k, v) => { prefs[k] = v; localStorage.setItem('prefs', JSON.stringify(prefs)); };

// ---------- Langues ----------
const LANGS = ['fr', 'en', 'pt', 'es', 'de', 'it'];
const sysLang = LANGS.indexOf((navigator.language || 'en').slice(0, 2));   // langue du système si disponible, sinon anglais
let lang = pref('lang', sysLang >= 0 ? sysLang : 1);
const tr = (fr, en, pt, es, de, it) => [fr, en, pt, es, de, it][lang];
const up = (s) => s.toUpperCase().normalize('NFD').replace(/[̀-ͯ]/g, '');   // Bedstead : capitales sans accents

// ---------- Boîtiers ----------
const DEVICES = [
  { key: 'vgb100', label: 'August VGB100', usb: '1f4d:0102', chip: 'Conexant CX23102', untested: false },
  { key: 'usblive2', label: 'Hauppauge WinTV USB-Live 2', usb: '2040:c200', chip: 'Conexant CX23102', untested: true },
];
const INPUTS = [{ v: 0, l: () => 'Composite' }, { v: 1, l: () => tr('S-Vidéo', 'S-Video', 'S-Vídeo', 'S-Vídeo', 'S-Video', 'S-Video') }];

// ---------- État ----------
const S = {
  tab: pref('tab', 'source'), device: pref('device', 'vgb100'), input: pref('input', 0), std: pref('std', 'auto'), color: pref('color', { sat: 100, bal: 0, hue: 0 }),
  outFolder: pref('outFolder', null), liveDecode: pref('liveDecode', true), preview: pref('preview', true),
  muted: pref('muted', false), precise: pref('precise', true), keepRaw: pref('keepRaw', true), makeSquash: pref('makeSquash', true),
  makeHTML: pref('makeHTML', true), charset: pref('charset', -1),
  plugged: new Map(),                   // clé → { status, speed }
  capturing: false, ready: false, captureStart: 0, captureFile: null, proc: null, stopping: false,
  frames: 0, usbErr: 0, vidErr: 0, bytes: 0, rate: 0, samples: [],
  file: null, html: null,               // fichier courant (.vbi ou .t42) et dossier HTML produit
  store: new TeletextStore(), page: 0x100, sub: 0, entry: '', reveal: false, userChose: false,
  pages: [], decoding: false, log: [],
  // Antiope : services lus, celui affiché, et si l'écran montre l'Antiope (anti) ou le télétexte
  services: [], svc: 0, anti: false, antiopeDetected: false, provisional: false, probing: false, lastProbe: 0, antiLive: null,
  antiWaiting: null, screenPicked: false,     // extraction Antiope à faire après le télétexte ; écran choisi à la main
};

// ---------- Journal ----------
function say(fr, en, pt, es, de, it, error = false) {
  const line = { d: new Date(), texts: [fr, en ?? fr, pt ?? fr, es ?? en ?? fr, de ?? en ?? fr, it ?? en ?? fr], error };
  S.log.push(line);
  if (S.log.length > 2000) S.log.shift();
  appendLog(line);
}
function appendLog(l) {
  const el = document.getElementById('log');
  const div = document.createElement('div');
  if (l.error) div.className = 'e';
  div.innerHTML = `<span class="t">${l.d.toLocaleTimeString()}</span>`;
  div.appendChild(document.createTextNode(l.texts[lang]));
  el.appendChild(div);
  if (S.tab === 'log') document.getElementById('tabbody').scrollTop = 1e9;
}
function renderLog() { document.getElementById('log').innerHTML = ''; S.log.forEach(appendLog); }
async function exportLog() {
  const r = await ipcRenderer.invoke('save-dialog', { defaultPath: `txt-direct-journal-${stamp()}.txt` });
  if (r.canceled || !r.filePath) return;
  const head = [`TXT-DIRECT ${P.version} — ${os.type()} ${os.release()} ${os.arch()} — ${new Date().toISOString()}`,
    `Boîtier choisi : ${S.device}, entrée ${S.input}, branchés : ${JSON.stringify([...S.plugged])}`, ''];
  fs.writeFileSync(r.filePath, head.concat(S.log.map((l) => `${l.d.toISOString()} ${l.error ? '!' : ' '} ${l.texts[0]}`)).join('\r\n'));
  say(`Journal exporté : ${r.filePath}`, `Log exported: ${r.filePath}`, `Registo exportado: ${r.filePath}`, `Registro exportado: ${r.filePath}`, `Protokoll exportiert: ${r.filePath}`, `Registro esportato: ${r.filePath}`);
}

// ---------- Utilitaires ----------
const $ = (id) => document.getElementById(id);
const stamp = () => { const d = new Date(), z = (n) => String(n).padStart(2, '0'); return `${d.getFullYear()}${z(d.getMonth() + 1)}${z(d.getDate())}-${z(d.getHours())}${z(d.getMinutes())}`; };
const fmtDur = (s) => { s = Math.round(s); return `${Math.floor(s / 3600)}:${String(Math.floor(s / 60) % 60).padStart(2, '0')}:${String(s % 60).padStart(2, '0')}`; };
const fmtBytes = (b) => (b < 1e6 ? `${(b / 1e3).toFixed(0)} ko` : b < 1e9 ? `${(b / 1e6).toFixed(1)} Mo` : `${(b / 1e9).toFixed(2)} Go`);
const hex3 = (p) => p.toString(16).toUpperCase().padStart(3, '0');
function lines(stream, cb) {
  let buf = '';
  stream.setEncoding('utf8');
  stream.on('data', (d) => { buf += d; let i; while ((i = buf.indexOf('\n')) >= 0) { cb(buf.slice(0, i).replace(/\r$/, '')); buf = buf.slice(i + 1); } });
}
const capBin = () => path.join(P.res, 'bin', isWin ? 'vgbcapture.exe' : 'vgbcapture');
const seqDir = () => path.join(P.res, 'vgb');

// Décodeur vhs-teletext (Python embarqué)
function decoder(args, opts = {}, script = 'run_teletext.py') {
  const d = path.join(P.res, 'decoder');
  const py = isWin ? path.join(d, 'python', 'python.exe') : path.join(d, 'python', 'bin', 'python3');
  const env = { ...process.env, PYTHONPATH: path.join(d, 'site-packages'), PYTHONDONTWRITEBYTECODE: '1', PYTHONIOENCODING: 'utf-8', OPENBLAS_NUM_THREADS: '1' };
  delete env.PYTHONHOME;
  return spawn(py, ['-s', path.join(d, script), ...args], { env, windowsHide: true, ...opts });
}

// ---------- Antiope (télétexte français des années 80) ----------
const antiopeDecoder = (args) => decoder(args, {}, 'run_antiope.py');
const antiopeDir = (vbi) => vbi.replace(/\.vbi$/i, '') + '-antiope';
const antiopeFile = (dir) => path.join(dir, path.basename(dir) + '.json');
const readAntiope = (file) => { try { return parseAntiope(fs.readFileSync(file, 'utf8')); } catch (_) { return []; } };
const pagesOnly = () => !!S.file && /\.json$/i.test(S.file);      // pages ouvertes sans leur capture
const service = () => S.services[S.svc] || S.services[0];

/** La capture porte-t-elle des pages Antiope ? `last` : seulement ses dernières images (enregistrement en cours). */
function probeAntiope(vbi, last) {
  return new Promise((resolve) => {
    let out = '';
    const p = antiopeDecoder(['--probe', last ? 'last' : 'all', vbi]);
    p.stdout.on('data', (d) => (out += d)); p.stderr.resume();
    p.on('error', () => resolve(false));
    p.on('close', (code) => resolve(code === 0 && out.includes('ANTIOPE 1')));
  });
}

/** Pendant l'enregistrement, toutes les dix secondes environ, jusqu'à ce que l'Antiope soit reconnue. */
async function probeLive() {
  const vbi = S.captureFile;
  if (!S.capturing || !S.ready || S.stopping || !S.liveDecode || S.probing || S.antiopeDetected || Date.now() - S.captureStart < 12000 || Date.now() - S.lastProbe < 8000) return;
  S.probing = true;
  const hit = await probeAntiope(vbi, true);
  S.probing = false; S.lastProbe = Date.now();
  if (!hit || !S.capturing || S.captureFile !== vbi || S.antiopeDetected) return;
  S.antiopeDetected = true;
  say('Signal Antiope reconnu, lu en même temps que le télétexte. S\'il porte des pages, elles arrivent dans la minute et se complètent peu à peu. Laisse tourner, chaque passage compte.', 'Antiope signal recognised, read alongside teletext. If it carries pages, they will come within a minute and fill in gradually. Keep recording, every repeat helps.', 'Sinal Antiope reconhecido, lido ao mesmo tempo que o teletexto. Se tiver páginas, chegam dentro de um minuto e completam-se aos poucos. Deixa gravar, cada passagem conta.', 'Señal Antiope reconocida, leída a la vez que el teletexto. Si lleva páginas, llegan en un minuto y se completan poco a poco. Sigue grabando, cada pasada cuenta.', 'Antiope-Signal erkannt, es wird neben dem Videotext gelesen. Falls es Seiten enthält, kommen sie innerhalb einer Minute und werden nach und nach vollständiger. Weiter aufnehmen, jede Wiederholung hilft.', 'Segnale Antiope riconosciuto, letto insieme al teletext. Se contiene pagine, arrivano entro un minuto e si completano poco a poco. Continua a registrare, ogni passaggio conta.');
  S.antiLive = startAntiopeLive(vbi);    // le télétexte continue : une bande peut porter les deux
  renderAll();
}

/** Lecture pendant l'enregistrement (basse priorité) : pages provisoires dans un dossier temporaire, et paquets
 *  déjà lus (live.npz) laissés à l'extraction finale. */
function startAntiopeLive(vbi) {
  const dir = fs.mkdtempSync(path.join(P.temp, 'txt-antiope-'));
  const file = path.join(dir, path.basename(vbi).replace(/\.vbi$/i, '') + '-antiope.json');
  const proc = antiopeDecoder(['--live', '--stdin', vbi, dir]);
  const closed = new Promise((resolve) => { proc.on('close', resolve); proc.on('error', resolve); });
  proc.stdin.on('error', () => {}); proc.stderr.resume();
  lines(proc.stdout, (l) => { if (l.startsWith('PAGES') && S.antiLive && S.antiLive.vbi === vbi && S.capturing) updateAntiope(readAntiope(file)); });
  return { vbi,
    /** Arrête la lecture (une à trois secondes) et donne le fichier des paquets lus. */
    async finish() {
      proc.stdin.end();
      const t = setTimeout(() => proc.kill(), 20000);
      await closed; clearTimeout(t);
      const f = path.join(dir, 'live.npz');
      return fs.existsSync(f) ? f : null;
    },
    clean() { try { fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }); } catch (_) { /* dossier temporaire */ } } };
}
async function dropAntiopeLive() { const l = S.antiLive; S.antiLive = null; if (l) { await l.finish(); l.clean(); } }

/** Pages provisoires : le service et la page regardés ne changent pas, ni l'ordre des services. */
function updateAntiope(found) {
  if (!found.length) return;
  const old = S.services.map((x) => x.channel), watched = service() && service().channel;
  const rank = (x) => { const i = old.indexOf(x.channel); return i < 0 ? old.length : i; };
  S.services = found.map((x, i) => [x, i]).sort((a, b) => rank(a[0]) - rank(b[0]) || a[1] - b[1]).map((x) => x[0]);
  S.svc = Math.max(0, S.services.findIndex((x) => x.channel === watched));
  S.provisional = true;
  chooseScreen();
  if (S.anti) antiopePages();
  renderAll();
}
/** Index du service affiché ; la page regardée est gardée si elle existe encore, sinon la plus proche. */
function antiopePages() {
  S.pages = service() ? pageList(service()) : [];
  const info = currentInfo();
  if (info) S.sub = Math.min(S.sub, info.subs.length - 1);
  if (!S.pages.length || (info && (S.page !== UNKNOWN || S.userChose))) return;
  const known = S.pages.map((p) => p.page).filter((p) => p !== UNKNOWN);
  if (!known.length) S.page = S.pages[0].page;
  else if (S.page === UNKNOWN) S.page = known[0];
  else S.page = known.reduce((a, b) => (Math.abs(b - S.page) < Math.abs(a - S.page) ? b : a));
  S.sub = 0;
}
/** Passe de l'Antiope au télétexte et inversement, ou change de service. */
function showScreen(anti, svc = S.svc) {
  S.anti = anti; S.svc = svc; S.sub = 0; S.entry = ''; S.userChose = false; S.lastVersion = -1;
  if (anti) { S.page = 1; S.pages = []; antiopePages(); $('bcast').textContent = ''; } else { S.page = pref('startPage', 0x100); S.pages = []; refreshTeletext(); }
  renderAll();
}
/** Choix fait à la main (boutons TELETEXTE et ANTIOPE) : l'app ne change plus d'elle-même. */
function pickScreen(anti, svc) { S.screenPicked = true; showScreen(anti, svc); }
/** Affiche l'Antiope d'office si elle a de vraies pages et que le télétexte n'est que du charabia, ou s'il n'y en a pas.
 *  Pendant l'enregistrement, ne quitte jamais l'Antiope. */
function chooseScreen() {
  if (S.screenPicked || (S.userChose && S.capturing)) return;
  const want = S.services.length > 0 && !S.store.real && (antiopeReal(S.services) || !S.store.packets);
  if (want !== S.anti && (want || !S.capturing)) showScreen(want);
}
function showAntiope(found) {
  const watched = S.provisional && service() ? service().channel : null, page = S.page;
  S.services = found; S.provisional = false; S.antiopeDetected = true;
  const i = found.findIndex((x) => x.channel === watched);
  S.svc = Math.max(0, i);
  const before = S.anti;
  chooseScreen();
  if (!S.anti) { renderAll(); return; }       // le télétexte reste affiché, l'Antiope est à un bouton
  if (before) showScreen(true);
  if (i >= 0 && found[i].pages.has(page)) go(page);
}

/** Extraction des pages Antiope, après l'enregistrement ou à la demande. */
async function extractAntiope(vbi) {
  if (S.decoding) return;
  const started = Date.now(), dir = antiopeDir(vbi);
  const running = S.antiLive && S.antiLive.vbi === vbi ? S.antiLive : null;
  if (!running) dropAntiopeLive();
  S.antiLive = null;
  const job = { progress: 0, antiope: true, finish() {} };
  S.dec = job; S.decoding = true; S.antiopeDetected = true;
  if (!running) { S.services = []; S.provisional = false; }
  if (!S.anti && !S.screenPicked && !S.store.real) showScreen(true); else renderAll();
  say(`Extraction des pages Antiope de ${vbi} : plusieurs minutes.`, `Extracting the Antiope pages from ${vbi}: several minutes.`, `A extrair as páginas Antiope de ${vbi}: vários minutos.`, `Extrayendo las páginas Antiope de ${vbi}: varios minutos.`, `Antiope-Seiten werden aus ${vbi} extrahiert: mehrere Minuten.`, `Estrazione delle pagine Antiope da ${vbi}: diversi minuti.`);
  const known = running ? await running.finish() : null;
  let err = '';
  const code = await new Promise((resolve) => {
    // deux cœurs laissés libres : l'ordinateur reste utilisable
    const p = antiopeDecoder(['--progress', '-j', String(Math.max(2, os.cpus().length - 2)), ...(known ? ['--resume', known] : []), vbi, dir]);
    S.antiProc = p;
    lines(p.stdout, (l) => { if (l.startsWith('PROGRESS ')) job.progress = parseFloat(l.slice(9)) || 0; });
    p.stderr.setEncoding('utf8');
    p.stderr.on('data', (d) => { err = (err + d).slice(-10000); });
    p.on('error', (e) => { err = e.message; resolve(-1); });
    p.on('close', resolve);
  });
  S.antiProc = null;
  if (running) running.clean();
  S.decoding = false; $('progText').textContent = '';
  if (code !== 0) {
    const why = err.split(/[\r\n]+/).filter(Boolean).slice(-1)[0] || `code ${code}`;
    S.provisional = false;
    say(`Échec de l'extraction Antiope : ${why}`, `Antiope extraction failed: ${why}`, `Falha na extração Antiope: ${why}`, `Error en la extracción Antiope: ${why}`, `Antiope-Extraktion fehlgeschlagen: ${why}`, `Estrazione Antiope non riuscita: ${why}`, true);
    renderAll(); return;
  }
  const found = readAntiope(antiopeFile(dir)), n = found.reduce((a, x) => a + x.count, 0), t = fmtDur((Date.now() - started) / 1000);
  if (S.file === vbi) showAntiope(found);
  mdtNotify({ mdtEvent: 'captures' });
  say(`Antiope extrait : ${n} pages (${t}).`, `Antiope extracted: ${n} pages (${t}).`, `Antiope extraído: ${n} páginas (${t}).`, `Antiope extraído: ${n} páginas (${t}).`, `Antiope extrahiert: ${n} Seiten (${t}).`, `Antiope estratto: ${n} pagine (${t}).`, n === 0);
  renderAll();
}

/** Boutons des services, au-dessus de l'index ; les voies mal lues vont dans une liste « Autres ». */
function renderServices() {
  const box = $('services'); box.innerHTML = '';
  box.style.display = S.services.length ? 'flex' : 'none';
  if (!S.services.length) return;
  const all = S.services.map((x, i) => [x, i]), others = all.filter(([x]) => !x.readable);
  for (const [x, i] of all.filter(([y]) => y.readable)) {
    const b = document.createElement('button');
    b.className = 'btn svc' + (S.anti && i === S.svc ? ' on' : ''); b.textContent = `${up(x.label)} ${x.pages.size}`;
    b.onclick = () => pickScreen(true, i);
    box.appendChild(b);
  }
  if (others.length) {
    const sel = document.createElement('select');
    sel.className = S.anti && !service().readable ? 'on' : '';
    sel.innerHTML = `<option value="">${up(tr('Autres', 'Others', 'Outros', 'Otros', 'Andere', 'Altri'))} ${others.length}</option>`;
    for (const [x, i] of others) { const o = document.createElement('option'); o.value = i; o.textContent = `${x.label} · ${x.pages.size} p.`; sel.appendChild(o); }
    sel.value = S.anti && !service().readable ? String(S.svc) : '';
    sel.onchange = () => { if (sel.value !== '') pickScreen(true, +sel.value); };
    box.appendChild(sel);
  }
  if (S.store.packets) {
    const b = document.createElement('button');
    b.className = 'btn tty' + (S.anti ? '' : ' on'); b.textContent = up(tr('Télétexte', 'Teletext', 'Teletexto', 'Teletexto', 'Videotext', 'Teletext'));
    b.onclick = () => pickScreen(false);
    box.appendChild(b);
  }
}
/** Au-dessus de l'écran : service, caractères manquants, direct, sous-page. */
function antiopeStatus() {
  const x = service(), v = x && x.pages.get(S.page), n = v && Math.min(S.sub, v.length - 1), lost = v ? v[n].lost : 0;
  return [x && x.label, lost && tr(`${lost} manquants`, `${lost} missing`, `${lost} em falta`, `${lost} perdidos`, `${lost} fehlen`, `${lost} mancanti`),
    S.capturing && x && tr('DIRECT', 'LIVE', 'DIRETO', 'DIRECTO', 'LIVE', 'DIRETTA'), v && v.length > 1 && `${n + 1}/${v.length}`].filter(Boolean).join(' · ');
}

// ---------- Détection des boîtiers ----------
let listing = false;
function scanDevices() {
  if (S.capturing || listing) return;
  listing = true;
  const p = spawn(capBin(), ['--list'], { windowsHide: true });
  let out = '';
  p.stdout.on('data', (d) => (out += d));
  p.on('error', (e) => { listing = false; say(`Module de capture introuvable : ${e.message}`, `Capture module not found: ${e.message}`, `Módulo de captura não encontrado: ${e.message}`, `Módulo de captura no encontrado: ${e.message}`, `Aufnahmemodul nicht gefunden: ${e.message}`, `Modulo di cattura non trovato: ${e.message}`, true); });
  p.on('close', () => {
    listing = false;
    const now = new Map();
    for (const l of out.split(/\r?\n/)) { const m = l.match(/^DEV (\S+) (\S+) (-?\d+)/); if (m) now.set(m[1], { status: m[2], speed: +m[3] }); }
    for (const [k, v] of now) {
      const before = S.plugged.get(k), d = DEVICES.find((x) => x.key === k);
      if (!before) {
        say(`Boîtier ${d.label} branché.`, `${d.label} connected.`, `${d.label} ligado.`, `${d.label} conectado.`, `${d.label} verbunden.`, `${d.label} collegato.`);
        if (v.status === 'noperm') say(`${d.label} : droits USB manquants — voir l'onglet Source.`, `${d.label}: USB permissions missing — see the Source tab.`, `${d.label}: permissões USB em falta — ver o separador Fonte.`, `${d.label}: faltan permisos USB — ver la pestaña Fuente.`, `${d.label}: USB-Berechtigungen fehlen — siehe Tab Quelle.`, `${d.label}: permessi USB mancanti — vedi la scheda Sorgente.`, true);
        if (v.status === 'nodriver') say(`${d.label} : pilote WinUSB absent — voir l'onglet Source.`, `${d.label}: WinUSB driver missing — see the Source tab.`, `${d.label}: controlador WinUSB em falta — ver o separador Fonte.`, `${d.label}: falta el controlador WinUSB — ver la pestaña Fuente.`, `${d.label}: WinUSB-Treiber fehlt — siehe Tab Quelle.`, `${d.label}: driver WinUSB mancante — vedi la scheda Sorgente.`, true);
        if (v.speed === 2) say('Boîtier connecté en USB 1.1 : utilise un port USB 2.0.', 'Device connected at USB 1.1: use a USB 2.0 port.', 'Dispositivo ligado em USB 1.1: usa uma porta USB 2.0.', 'Dispositivo conectado en USB 1.1: usa un puerto USB 2.0.', 'Gerät über USB 1.1 verbunden: Verwende einen USB-2.0-Anschluss.', 'Dispositivo collegato in USB 1.1: usa una porta USB 2.0.', true);
        if (!S.plugged.has(S.device) && k !== S.device) { S.device = k; setPref('device', k); say(`${d.label} sélectionné.`, `${d.label} selected.`, `${d.label} selecionado.`, `${d.label} seleccionado.`, `${d.label} ausgewählt.`, `${d.label} selezionato.`);
          if (d.untested) say('Ce boîtier n\'a pas encore été essayé avec TXT-DIRECT : signale tout problème (image, son, télétexte).', 'This device has not been tried with TXT-DIRECT yet: report any problem (picture, sound, teletext).', 'Este dispositivo ainda não foi testado com o TXT-DIRECT: comunica qualquer problema (imagem, som, teletexto).', 'Este dispositivo aún no se ha probado con TXT-DIRECT: informa de cualquier problema (imagen, sonido, teletexto).', 'Dieses Gerät wurde noch nicht mit TXT-DIRECT getestet: Melde jedes Problem (Bild, Ton, Videotext).', 'Questo dispositivo non è ancora stato provato con TXT-DIRECT: segnala qualsiasi problema (immagine, audio, teletext).', true); }
      } else if (before.status !== v.status && v.status === 'ok') say(`${d.label} : pilote prêt.`, `${d.label}: driver ready.`, `${d.label}: controlador pronto.`, `${d.label}: controlador listo.`, `${d.label}: Treiber bereit.`, `${d.label}: driver pronto.`);
    }
    for (const k of S.plugged.keys()) if (!now.has(k)) { const d = DEVICES.find((x) => x.key === k); say(`Boîtier ${d.label} débranché.`, `${d.label} disconnected.`, `${d.label} desligado.`, `${d.label} desconectado.`, `${d.label} getrennt.`, `${d.label} scollegato.`, true); }
    S.plugged = now;
    renderSource(); renderRec();
  });
}
const devState = () => S.plugged.get(S.device);

// ---------- Capture ----------
function uniquePath(dir, name, ext) {
  let p = path.join(dir, name + ext), n = 2;
  while (fs.existsSync(p)) p = path.join(dir, `${name}-${n++}${ext}`);
  return p;
}

function startCapture() {
  if (S.capturing) return;
  const st = devState();
  if (!st) return say('Boîtier non branché.', 'Device not connected.', 'Dispositivo não ligado.', 'Dispositivo no conectado.', 'Gerät nicht verbunden.', 'Dispositivo non collegato.', true);
  if (st.status === 'noperm') return say('Installe d\'abord la règle USB (onglet Source).', 'Install the USB rule first (Source tab).', 'Instala primeiro a regra USB (separador Fonte).', 'Instala primero la regla USB (pestaña Fuente).', 'Installiere zuerst die USB-Regel (Tab Quelle).', 'Installa prima la regola USB (scheda Sorgente).', true);
  if (st.status === 'nodriver') return say('Installe d\'abord le pilote WinUSB (onglet Source).', 'Install the WinUSB driver first (Source tab).', 'Instala primeiro o controlador WinUSB (separador Fonte).', 'Instala primero el controlador WinUSB (pestaña Fuente).', 'Installiere zuerst den WinUSB-Treiber (Tab Quelle).', 'Installa prima il driver WinUSB (scheda Sorgente).', true);
  let name = ($('capName').value || '').trim() || `cassette-${stamp()}`;
  name = name.replace(/[\\/:*?"<>|]/g, '-');
  fs.mkdirSync(S.outFolder, { recursive: true });
  const vbiPath = uniquePath(S.outFolder, name, '.vbi');
  const out = fs.createWriteStream(vbiPath);
  const shmPath = S.preview ? path.join(P.temp, `txt-direct-apercu-${process.pid}.shm`) : '';
  const proc = spawn(capBin(), [seqDir(), String(S.input), '0', shmPath, S.device], { windowsHide: true, stdio: ['pipe', 'pipe', 'pipe'], env: { ...process.env, VGB_STD: S.std, VGB_COLOR: colorArg() } });
  Object.assign(S, { capturing: true, ready: false, stopping: false, proc, captureFile: vbiPath, captureStart: Date.now(), sourceStd: S.std === 'secam' ? 'SECAM' : 'PAL', frames: 0, usbErr: 0, vidErr: 0, bytes: 0, rate: 0, samples: [], shmPath });
  S.lastFrame = null;
  resetTeletext(new TeletextStore());
  S.file = vbiPath; S.html = null; S.lastProbe = 0;
  say(`Capture démarrée : ${vbiPath}`, `Capture started: ${vbiPath}`, `Captura iniciada: ${vbiPath}`, `Captura iniciada: ${vbiPath}`, `Aufnahme gestartet: ${vbiPath}`, `Cattura avviata: ${vbiPath}`);
  proc.on('error', (e) => say(`Module de capture : ${e.message}`, `Capture module: ${e.message}`, `Módulo de captura: ${e.message}`, `Módulo de captura: ${e.message}`, `Aufnahmemodul: ${e.message}`, `Modulo di cattura: ${e.message}`, true));
  // images VBI → fichier, avec contre-pression
  let tail = Buffer.alloc(0);
  proc.stdout.on('data', (d) => {
    S.bytes += d.length;
    tail = Buffer.concat([tail, d]);
    if (tail.length >= FRAME) { const n = Math.floor(tail.length / FRAME); S.lastFrame = tail.subarray((n - 1) * FRAME, n * FRAME); tail = tail.subarray(n * FRAME); }
    if (!out.write(d)) { proc.stdout.pause(); out.once('drain', () => proc.stdout.resume()); }
  });
  lines(proc.stderr, helperSaid);
  proc.on('close', (code) => { out.end(() => captureEnded(code)); });
  if (S.liveDecode) startDecoder(vbiPath, true);
  renderAll();
}

function stopCapture() {
  if (!S.capturing || !S.proc || S.stopping) return;
  S.stopping = true;
  try { S.proc.stdin.write('q\n'); } catch (_) { /* déjà fermé */ }
  if (!isWin) S.proc.kill('SIGINT');
  setTimeout(() => { if (S.capturing && S.proc) S.proc.kill(); }, 8000);   // filet de sécurité
  renderRec();
}

function helperSaid(line) {
  const p = line.split(' ');
  switch (p[0]) {
    case 'READY':
      S.ready = true;
      say('Flux VBI démarré.', 'VBI stream started.', 'Fluxo VBI iniciado.', 'Flujo VBI iniciado.', 'VBI-Datenstrom gestartet.', 'Flusso VBI avviato.');
      if (S.shmPath) startLive(S.shmPath);
      break;
    case 'STAT':
      S.frames = +p[1] || 0;
      if (p.length >= 5) S.usbErr = (+p[3] || 0) + (+p[4] || 0);
      if (p.length >= 7) S.vidErr = +p[6] || 0;
      break;
    case 'ERR': {
      const what = p.slice(1).join(' ');
      const msg = {
        busy: ['Boîtier occupé par un autre programme (ou bloqué) : ferme-le, ou débranche puis rebranche le boîtier.', 'Device in use by another program (or locked): close it, or unplug and replug the device.', 'Dispositivo ocupado por outro programa (ou bloqueado): fecha-o, ou desliga e volta a ligar o dispositivo.', 'Dispositivo ocupado por otro programa (o bloqueado): ciérralo, o desconecta y vuelve a conectar el dispositivo.', 'Gerät von einem anderen Programm belegt (oder gesperrt): Schließe es oder ziehe das Gerät ab und stecke es wieder ein.', 'Dispositivo usato da un altro programma (o bloccato): chiudilo, oppure scollega e ricollega il dispositivo.'],
        noperm: ['Accès USB refusé : installe la règle USB (onglet Source), puis débranche et rebranche le boîtier.', 'USB access denied: install the USB rule (Source tab), then unplug and replug the device.', 'Acesso USB recusado: instala a regra USB (separador Fonte), depois desliga e volta a ligar o dispositivo.', 'Acceso USB denegado: instala la regla USB (pestaña Fuente) y luego desconecta y vuelve a conectar el dispositivo.', 'USB-Zugriff verweigert: Installiere die USB-Regel (Tab Quelle), dann Gerät abziehen und wieder anschließen.', 'Accesso USB negato: installa la regola USB (scheda Sorgente), poi scollega e ricollega il dispositivo.'],
        nodriver: ['Pilote WinUSB absent : installe-le avec Zadig (onglet Source), puis débranche et rebranche le boîtier.', 'WinUSB driver missing: install it with Zadig (Source tab), then unplug and replug the device.', 'Controlador WinUSB em falta: instala-o com o Zadig (separador Fonte), depois desliga e volta a ligar o dispositivo.', 'Falta el controlador WinUSB: instálalo con Zadig (pestaña Fuente) y luego desconecta y vuelve a conectar el dispositivo.', 'WinUSB-Treiber fehlt: Installiere ihn mit Zadig (Tab Quelle), dann Gerät abziehen und wieder anschließen.', 'Driver WinUSB mancante: installalo con Zadig (scheda Sorgente), poi scollega e ricollega il dispositivo.'],
        nodevice: ['Boîtier introuvable.', 'Device not found.', 'Dispositivo não encontrado.', 'Dispositivo no encontrado.', 'Gerät nicht gefunden.', 'Dispositivo non trovato.'],
        unplugged: ['Capture interrompue : le boîtier a été débranché.', 'Capture interrupted: the device was unplugged.', 'Captura interrompida: o dispositivo foi desligado.', 'Captura interrumpida: el dispositivo se ha desconectado.', 'Aufnahme unterbrochen: Das Gerät wurde getrennt.', 'Cattura interrotta: il dispositivo è stato scollegato.'],
        init: ['Échec de l\'initialisation du boîtier.', 'Device initialisation failed.', 'Falha na inicialização do dispositivo.', 'Error al inicializar el dispositivo.', 'Initialisierung des Geräts fehlgeschlagen.', 'Inizializzazione del dispositivo non riuscita.'],
      }[p[1]];
      if (p[1] === 'nodriver' && devState()) { devState().status = 'nodriver'; setTab('source'); }
      if (msg) say(...msg, true); else say(`Erreur du module de capture : ${what}`, `Capture module error: ${what}`, `Erro do módulo de captura: ${what}`, `Error del módulo de captura: ${what}`, `Fehler des Aufnahmemoduls: ${what}`, `Errore del modulo di cattura: ${what}`, true);
      break;
    }
    case 'WARN': say(line.slice(5), null, null, null, null, null, true); break;
    case 'INFO': say(line.slice(5)); break;
    case 'STD':
      if (p[1] === 'secam') say('Norme SECAM choisie : image décodée en SECAM, filtre du télétexte actif.', 'SECAM standard selected: picture decoded as SECAM, teletext filter on.', 'Norma SECAM escolhida: imagem descodificada em SECAM, filtro do teletexto ativo.', 'Norma SECAM elegida: imagen decodificada en SECAM, filtro del teletexto activo.', 'SECAM-Norm gewählt: Bild in SECAM dekodiert, Videotextfilter aktiv.', 'Standard SECAM scelto: immagine decodificata in SECAM, filtro del teletext attivo.');
      else say('Norme PAL choisie : filtre SECAM du télétexte désactivé.', 'PAL standard selected: SECAM teletext filter disabled.', 'Norma PAL escolhida: filtro SECAM do teletexto desativado.', 'Norma PAL elegida: filtro SECAM del teletexto desactivado.', 'PAL-Norm gewählt: SECAM-Videotextfilter deaktiviert.', 'Standard PAL scelto: filtro SECAM del teletext disattivato.');
      break;
    case 'VSTD':
      S.sourceStd = p[1] === 'secam' ? 'SECAM' : 'PAL';
      if (p[1] === 'secam') say('Image passée en décodage SECAM.', 'Picture switched to SECAM decoding.', 'Imagem passada para descodificação SECAM.', 'Imagen pasada a decodificación SECAM.', 'Bild auf SECAM-Dekodierung umgestellt.', 'Immagine passata alla decodifica SECAM.');
      else say('Image repassée en décodage PAL.', 'Picture switched back to PAL decoding.', 'Imagem de volta à descodificação PAL.', 'Imagen de vuelta a la decodificación PAL.', 'Bild zurück auf PAL-Dekodierung.', 'Immagine tornata alla decodifica PAL.');
      renderAll();
      break;
    case 'SECAM':
      if (S.std === 'auto') { S.sourceStd = p[1] === 'on' ? 'SECAM' : 'PAL'; renderAll(); }
      if (p[1] === 'on') say('Source SECAM détectée : filtre anti-sous-porteuse activé sur le télétexte.', 'SECAM source detected: subcarrier filter enabled on teletext.', 'Fonte SECAM detetada: filtro da subportadora ativado no teletexto.', 'Fuente SECAM detectada: filtro de subportadora activado en el teletexto.', 'SECAM-Quelle erkannt: Hilfsträgerfilter für den Videotext aktiviert.', 'Sorgente SECAM rilevata: filtro della sottoportante attivato sul teletext.');
      else say('Plus de sous-porteuse SECAM : filtre du télétexte désactivé.', 'SECAM subcarrier gone: teletext filter disabled.', 'Subportadora SECAM ausente: filtro do teletexto desativado.', 'Ya no hay subportadora SECAM: filtro del teletexto desactivado.', 'Kein SECAM-Hilfsträger mehr: Videotextfilter deaktiviert.', 'Sottoportante SECAM assente: filtro del teletext disattivato.');
      break;
    case 'END': break;
    default: if (line.trim()) say(line);
  }
}

function captureEnded(code) {
  if (!S.capturing) return;
  stopLive();
  const secs = (Date.now() - S.captureStart) / 1000;
  S.capturing = false; S.ready = false; S.stopping = false; S.proc = null;
  say(`Capture terminée (${fmtDur(secs)}, ${S.frames} images VBI, code ${code}).`, `Capture finished (${fmtDur(secs)}, ${S.frames} VBI frames, code ${code}).`, `Captura terminada (${fmtDur(secs)}, ${S.frames} imagens VBI, código ${code}).`, `Captura terminada (${fmtDur(secs)}, ${S.frames} imágenes VBI, código ${code}).`, `Aufnahme beendet (${fmtDur(secs)}, ${S.frames} VBI-Bilder, Code ${code}).`, `Cattura terminata (${fmtDur(secs)}, ${S.frames} fotogrammi VBI, codice ${code}).`, code !== 0 && code !== null);
  const anti = S.antiopeDetected && S.liveDecode;
  if (S.dec && S.decoding) {
    if (anti) S.antiWaiting = S.captureFile;
    S.dec.finish();                     // le décodeur termine le fichier, puis version corrigée + HTML, puis l'Antiope
  } else if (anti) extractAntiope(S.captureFile);
  $('capName').value = `cassette-${stamp()}`;
  renderAll();
  setTimeout(scanDevices, 1500);
}

// ---------- Décodage ----------
// Suit le fichier .vbi (qui grossit pendant la capture) et l'envoie au décodeur par paquets d'images,
// en respectant la contre-pression ; décodage précis (ligne entière), sinon ancien décodeur :
// carte graphique, puis processeur si OpenCL échoue au démarrage.
function startDecoder(vbiPath, live) {
  const base = vbiPath.replace(/\.vbi$/i, '');
  const t42Path = base + '.t42';
  let mode = S.precise ? 'precise' : 'gpu', pos = 0, done = false, total = 0, packetsOut = 0, proc, timer, out;
  const job = { finish() { done = true; }, t42Path, base, live, vbiPath };
  S.dec = job; S.decoding = true;
  const launch = () => {
    pos = 0; packetsOut = 0;
    out = fs.createWriteStream(t42Path);
    proc = decoder(['deconvolve', '-c', 'cx231xx', ...{ precise: ['-M', 'viterbi'], gpu: ['-O'], cpu: ['-C'] }[mode], '-t', '8', '--no-progress', '-']);
    let err = '';
    proc.stderr.setEncoding('utf8');
    proc.stderr.on('data', (d) => { err += d; if (err.length > 20000) err = err.slice(-10000); });
    proc.stdout.on('data', (d) => { out.write(d); packetsOut += d.length / 42; S.store.feed(d); });
    proc.stdin.on('error', () => {});
    proc.on('error', (e) => say(`Décodeur introuvable : ${e.message}`, `Decoder not found: ${e.message}`, `Descodificador não encontrado: ${e.message}`, `Decodificador no encontrado: ${e.message}`, `Decoder nicht gefunden: ${e.message}`, `Decodificatore non trovato: ${e.message}`, true));
    proc.on('close', (code) => {
      clearInterval(timer);
      out.end();
      if (code !== 0 && mode === 'precise' && packetsOut === 0) {
        const why = err.split('\n').filter(Boolean).slice(-1)[0] || `code ${code}`;
        say(`Décodage précis indisponible (${why}) — ancien décodeur utilisé.`, `Precise decoding unavailable (${why}) — using the previous decoder.`, `Descodificação precisa indisponível (${why}) — a usar o descodificador anterior.`, `Decodificación precisa no disponible (${why}) — se usa el decodificador anterior.`, `Präzise Dekodierung nicht verfügbar (${why}) — bisheriger Decoder wird verwendet.`, `Decodifica precisa non disponibile (${why}) — si usa il decodificatore precedente.`, true);
        mode = 'gpu'; launch(); return;
      }
      if (code !== 0 && mode === 'gpu' && packetsOut === 0) {
        const first = (err.match(/(\w*Error[^\n]*)/) || [, 'OpenCL'])[1];
        say(`Carte graphique indisponible (${first}) — décodage sur le processeur, plus lent.`, `GPU unavailable (${first}) — decoding on the CPU, slower.`, `GPU indisponível (${first}) — descodificação no processador, mais lenta.`, `Tarjeta gráfica no disponible (${first}) — decodificación en el procesador, más lenta.`, `Grafikkarte nicht verfügbar (${first}) — Dekodierung auf dem Prozessor, langsamer.`, `Scheda grafica non disponibile (${first}) — decodifica sul processore, più lenta.`, true);
        mode = 'cpu'; launch(); return;
      }
      if (code !== 0) say(`Décodeur arrêté (code ${code}) : ${err.split('\n').filter(Boolean).slice(-1)[0] || ''}`, null, null, null, null, null, true);
      finishExtraction(job, code === 0);
    });
    let busy = false;
    timer = setInterval(() => {
      if (busy) return;
      let size = 0;
      try { size = fs.statSync(vbiPath).size; } catch (_) { return; }
      total = size;
      const avail = Math.floor((size - pos) / FRAME) * FRAME;
      if (avail <= 0) { if (done || !live) { clearInterval(timer); proc.stdin.end(); } return; }
      const n = Math.min(avail, FRAME * 100);
      const buf = Buffer.alloc(n);
      const fd = fs.openSync(vbiPath, 'r');
      fs.readSync(fd, buf, 0, n, pos); fs.closeSync(fd);
      pos += n;
      job.progress = total ? pos / total : 0;
      if (!proc.stdin.write(buf)) { busy = true; proc.stdin.once('drain', () => (busy = false)); }
    }, live ? 250 : 20);
  };
  if (!live) done = true;
  launch();
  return job;
}

async function finishExtraction(job, ok) {
  // Antiope : déjà reconnue, ou arrivée trop tard (capture trop courte) pour l'être en direct
  let paired = S.antiWaiting === job.vbiPath;
  if (!paired && ok && job.live) paired = await probeAntiope(job.vbiPath, false);
  S.antiWaiting = null;
  if (paired) S.antiopeDetected = true; else S.decoding = false;
  // l'extraction Antiope suit, même si celle du télétexte a échoué ; rien d'autre ne démarre entre les deux
  const then = () => { if (!paired) return; S.decoding = false; extractAntiope(job.vbiPath); };
  if (!ok) { renderAll(); then(); return; }
  if (paired && !S.store.real) {
    // rien que de l'Antiope : ses paquets lus comme du télétexte ne donnent que du charabia, inutile à archiver
    fs.rmSync(job.t42Path, { force: true });
    S.store = new TeletextStore(); S.lastVersion = -1; if (!S.anti) S.pages = [];
    say('Pas de télétexte lisible à côté de l\'Antiope.', 'No readable teletext alongside Antiope.', 'Sem teletexto legível ao lado do Antiope.', 'No hay teletexto legible junto al Antiope.', 'Kein lesbarer Videotext neben Antiope.', 'Nessun teletext leggibile accanto ad Antiope.');
    then(); return;
  }
  const sq = job.base + '-squash.t42', htmlDir = job.base + '-html';
  const steps = [];
  if (S.makeSquash) steps.push(() => runStep(['squash', job.t42Path], sq, tr('Version corrigée…', 'Corrected version…', 'Versão corrigida…', 'Versión corregida…', 'Korrigierte Fassung…', 'Versione corretta…')));
  // pages HTML écrites depuis l'assemblage de l'aperçu (rangées cumulées, accents de la chaîne)
  if (S.makeHTML) steps.push(() => { $('progText').textContent = tr('Pages HTML…', 'HTML pages…', 'Páginas HTML…', 'Páginas HTML…', 'HTML-Seiten…', 'Pagine HTML…');
    fs.rmSync(htmlDir, { recursive: true, force: true }); fs.mkdirSync(htmlDir, { recursive: true });
    exportHTML(S.store, htmlDir, S.charset, fs, path); installWeb(htmlDir); S.html = htmlDir; });
  let chain = Promise.resolve();
  for (const s of steps) chain = chain.then(s);
  chain.then(() => {
    if (!S.keepRaw && fs.existsSync(sq)) fs.rmSync(job.t42Path, { force: true });
    say(`Télétexte extrait : ${S.store.pageList().length} pages.`, `Teletext extracted: ${S.store.pageList().length} pages.`, `Teletexto extraído: ${S.store.pageList().length} páginas.`, `Teletexto extraído: ${S.store.pageList().length} páginas.`, `Videotext extrahiert: ${S.store.pageList().length} Seiten.`, `Teletext estratto: ${S.store.pageList().length} pagine.`);
    mdtNotify({ mdtEvent: 'captures' });
    $('progText').textContent = '';
    renderAll();
    then();
  }).catch((e) => { say(`Échec de l'extraction : ${e}`, `Extraction failed: ${e}`, `Falha na extração: ${e}`, `Error en la extracción: ${e}`, `Extraktion fehlgeschlagen: ${e}`, `Estrazione non riuscita: ${e}`, true); $('progText').textContent = ''; renderAll(); then(); });
}

function runStep(args, outFile, label) {
  $('progText').textContent = label;
  return new Promise((resolve, reject) => {
    const p = decoder(args);
    const out = outFile ? fs.createWriteStream(outFile) : null;
    if (out) p.stdout.pipe(out); else p.stdout.resume();
    let err = '';
    p.stderr.on('data', (d) => { err += d; if (err.length > 20000) err = err.slice(-10000); });
    p.on('error', reject);
    p.on('close', (code) => (code === 0 ? (out ? out.on('close', resolve) : resolve()) : reject(`${args[0]} : code ${code} ${err.split('\n').filter(Boolean).slice(-1)[0] || ''}`)));
  });
}

/** Rendu « téléviseur » des pages HTML (équivalent de teletext-web/install.sh). */
function installWeb(dir) {
  const src = path.join(P.res, 'teletext-web');
  for (const f of ['teletext-base.css', 'teletext.css', 'teletext-noscanlines.css', 'cssswitch.js', 'bedstead.otf']) fs.copyFileSync(path.join(src, f), path.join(dir, f));
  const pages = fs.readdirSync(dir).filter((f) => f.endsWith('.html') && f !== 'index.html').map((f) => f.slice(0, -5)).sort();
  fs.writeFileSync(path.join(dir, 'pages.js'), `window.TT_PAGES = [${pages.map((p) => `"${p}"`).join(',')}];`);
  fs.writeFileSync(path.join(dir, 'index.html'), ['<!doctype html><html lang="fr"><head><meta charset="utf-8"><title>Télétexte — sommaire</title>',
    '<link rel="stylesheet" href="teletext-base.css"><style>',
    'body{justify-content:flex-start;padding:6vh 16px;overflow:auto;font:15px/1.5 "Segoe UI",Arial,sans-serif;color:#c8c8d0}',
    'h1{font:400 28px "Bedstead",monospace;color:#ffff00;margin:0 0 .3em}p{margin:0 0 1.4em;color:#8a8a92}',
    'ul{list-style:none;padding:0;margin:0;display:grid;grid-template-columns:repeat(auto-fill,minmax(88px,1fr));gap:10px;width:min(720px,100%)}',
    'a{display:block;padding:12px 0;text-align:center;background:#000;border:1px solid #26262c;border-radius:6px;color:#00ffff;font:22px "Bedstead",monospace;text-decoration:none}',
    'a:hover,a:focus{border-color:#00ffff;outline:none}</style></head><body>',
    `<h1>Télétexte</h1><p>${pages.length} pages décodées — ${path.basename(dir)}</p><ul>`,
    ...pages.map((p) => `<li><a href="${p}.html">${p}</a></li>`), '</ul></body></html>'].join('\n'));
}

/** Pages HTML de ce qui est affiché : celles du télétexte, ou celles écrites par le décodeur Antiope. */
function htmlDir() {
  if (!S.anti) return S.html;
  if (!S.file) return null;
  const dir = pagesOnly() ? path.dirname(S.file) : antiopeDir(S.file);
  if (pagesOnly() && path.basename(dir) !== path.basename(S.file).slice(0, -5)) return null;   // .json déplacé
  return fs.existsSync(path.join(dir, 'index.html')) ? dir : null;
}

// Ouvrir un fichier existant
async function openFile() {
  const r = await ipcRenderer.invoke('open-dialog', { properties: ['openFile'], defaultPath: S.outFolder, filters: [{ name: 'VBI / T42 / Antiope', extensions: ['vbi', 't42', 'json'] }] });
  if (r.canceled || !r.filePaths[0]) return;
  loadFile(r.filePaths[0]);
}
function loadFile(f) {
  if (/\.json$/i.test(f)) {
    // <capture>-antiope/<capture>-antiope.json avec sa capture encore à côté : on ouvre la capture
    const dir = path.dirname(f), name = path.basename(f).slice(0, -5);
    const vbi = path.join(path.dirname(dir), name.replace(/-antiope$/, '') + '.vbi');
    if (/-antiope$/.test(name) && path.basename(dir) === name && fs.existsSync(vbi)) return loadFile(vbi);
    const found = readAntiope(f);
    if (!found.length) {                  // l'affichage en cours est gardé
      say(`${f} n'est pas un fichier de pages Antiope de TXT-DIRECT.`, `${f} is not an Antiope page file from TXT-DIRECT.`, `${f} não é um ficheiro de páginas Antiope do TXT-DIRECT.`, `${f} no es un archivo de páginas Antiope de TXT-DIRECT.`, `${f} ist keine Antiope-Seitendatei von TXT-DIRECT.`, `${f} non è un file di pagine Antiope di TXT-DIRECT.`, true);
      setTab('log'); return;
    }
    S.file = f; S.html = null;
    resetTeletext(new TeletextStore());
    showAntiope(found);
    say(`Pages Antiope ouvertes : ${f}`, `Antiope pages opened: ${f}`, `Páginas Antiope abertas: ${f}`, `Páginas Antiope abiertas: ${f}`, `Antiope-Seiten geöffnet: ${f}`, `Pagine Antiope aperte: ${f}`);
    return;
  }
  S.file = f;
  const base = f.replace(/(-squash)?\.(vbi|t42)$/i, '');
  S.html = fs.existsSync(path.join(base + '-html', 'index.html')) ? base + '-html' : null;
  const sq = base + '-squash.t42', raw = base + '.t42';
  const t42 = f.endsWith('.t42') ? f : fs.existsSync(raw) ? raw : fs.existsSync(sq) ? sq : null;
  const store = new TeletextStore(t42 && t42.endsWith('-squash.t42') ? 1 : 2);
  if (t42) store.feed(fs.readFileSync(t42));
  resetTeletext(store);
  const found = /\.vbi$/i.test(f) ? readAntiope(antiopeFile(antiopeDir(f))) : [];
  if (found.length) showAntiope(found);
  say(`Fichier ouvert : ${f}${t42 ? '' : tr(' (pas encore extrait)', ' (not extracted yet)', ' (ainda não extraído)', ' (aún no extraído)', ' (noch nicht extrahiert)', ' (non ancora estratto)')}`, `File opened: ${f}`, `Ficheiro aberto: ${f}`, `Archivo abierto: ${f}${t42 ? '' : ' (aún no extraído)'}`, `Datei geöffnet: ${f}${t42 ? '' : ' (noch nicht extrahiert)'}`, `File aperto: ${f}${t42 ? '' : ' (non ancora estratto)'}`);
  renderAll();
}
async function extract() {
  if (!S.file || !S.file.endsWith('.vbi') || S.decoding || S.capturing) return;
  const vbi = S.file;
  resetTeletext(new TeletextStore());
  // Antiope ou télétexte ? Quelques instants pris un peu partout dans le fichier suffisent à le savoir.
  S.decoding = true; S.dec = null;
  $('progText').textContent = tr('Recherche du type de signal…', 'Identifying the signal…', 'A identificar o sinal…', 'Identificando la señal…', 'Signal wird erkannt…', 'Identificazione del segnale…');
  renderAll();
  const hit = await probeAntiope(vbi, false);
  S.decoding = false; $('progText').textContent = '';
  if (S.file !== vbi || S.capturing) { renderAll(); return; }
  if (hit) { S.antiopeDetected = true; S.antiWaiting = vbi; }     // le télétexte d'abord, bien plus rapide ; l'Antiope suit
  say(`Extraction : ${S.file}`, `Extracting: ${S.file}`, `Extração: ${S.file}`, `Extracción: ${S.file}`, `Extraktion: ${S.file}`, `Estrazione: ${S.file}`);
  startDecoder(S.file, false);
  renderAll();
}

// ---------- Aperçu vidéo + son (fichier projeté en mémoire écrit par le module) ----------
// En-tête : magic@0 version@4 vw@8 vh@12 nslots@16 slot_bytes@20 vseq(u64)@24 arate@32 achannels@36 acap@40 aoffset@44 awrite(u64)@48
const MAGIC = 0x31445854;
let live = null;
function startLive(p) {
  stopLive();
  let fd;
  try { fd = fs.openSync(p, 'r'); } catch (e) { say(`Aperçu indisponible : ${e.message}`, `Preview unavailable: ${e.message}`, `Pré-visualização indisponível: ${e.message}`, `Vista previa no disponible: ${e.message}`, `Vorschau nicht verfügbar: ${e.message}`, `Anteprima non disponibile: ${e.message}`, true); return; }
  const hdr = Buffer.alloc(64);
  fs.readSync(fd, hdr, 0, 64, 0);
  if (hdr.readUInt32LE(0) !== MAGIC) { fs.closeSync(fd); setTimeout(() => S.capturing && startLive(p), 300); return; }
  const L = { fd, hdr, vw: hdr.readUInt32LE(8), vh: hdr.readUInt32LE(12), nslots: hdr.readUInt32LE(16), slotBytes: hdr.readUInt32LE(20),
    acap: hdr.readUInt32LE(40), aoffset: hdr.readUInt32LE(44), shown: 0n, aread: -1n, running: true };
  L.frame = Buffer.alloc(L.vw * L.vh * 4);
  const cv = $('video'); cv.width = L.vw; cv.height = L.vh;
  const ctx = cv.getContext('2d');
  L.img = ctx.createImageData(L.vw, L.vh);
  live = L;
  startAudio(L);
  const tick = () => {
    if (!L.running) return;
    try {
      fs.readSync(fd, hdr, 0, 64, 0);
      if (hdr.readUInt32LE(0) === MAGIC) {
        const seq = hdr.readBigUInt64LE(24);
        if (seq !== L.shown && seq > 0n) {
          L.shown = seq;
          fs.readSync(fd, L.frame, 0, L.frame.length, 4096 + Number(seq % BigInt(L.nslots)) * L.slotBytes);
          const s = L.frame, d = L.img.data;
          for (let i = 0; i < s.length; i += 4) { d[i] = s[i + 2]; d[i + 1] = s[i + 1]; d[i + 2] = s[i]; d[i + 3] = 255; }   // BGRA → RGBA
          ctx.putImageData(L.img, 0, 0);
          $('vidph').style.display = 'none';
        }
        pumpAudio(L);
      }
    } catch (_) { /* fichier en cours de suppression */ }
    requestAnimationFrame(tick);
  };
  requestAnimationFrame(tick);
}
function stopLive() {
  if (!live) return;
  live.running = false;
  try { fs.closeSync(live.fd); } catch (_) {}
  stopAudio();
  live = null;
  const ctx = $('video').getContext('2d'); ctx.fillStyle = '#000'; ctx.fillRect(0, 0, $('video').width, $('video').height);
}

// Son : AudioWorklet alimenté par l'anneau (S16LE 48 kHz stéréo), ≈ 120 ms de marge, recalage au-delà de 400 ms
let audio = null;
const WORKLET = `
class Ring extends AudioWorkletProcessor {
  constructor() { super(); this.q = []; this.off = 0; this.queued = 0;
    this.port.onmessage = (e) => { if (e.data === 'flush') { this.q = []; this.queued = 0; this.off = 0; return; }
      this.q.push(e.data); this.queued += e.data.length / 2;
      while (this.queued > 48000 * 0.4) { const b = this.q.shift(); this.queued -= (b.length - this.off) / 2; this.off = 0; } }; }
  process(_i, outputs) {
    const L = outputs[0][0], R = outputs[0][1] || outputs[0][0];
    for (let i = 0; i < L.length; i++) {
      if (!this.q.length) { L[i] = 0; R[i] = 0; continue; }
      const b = this.q[0]; L[i] = b[this.off]; R[i] = b[this.off + 1]; this.off += 2; this.queued--;
      if (this.off >= b.length) { this.q.shift(); this.off = 0; }
    }
    return true;
  }
}
registerProcessor('ring', Ring);`;
async function startAudio(L) {
  try {
    const ac = new AudioContext({ sampleRate: 48000, latencyHint: 'interactive' });
    await ac.audioWorklet.addModule(URL.createObjectURL(new Blob([WORKLET], { type: 'application/javascript' })));
    const node = new AudioWorkletNode(ac, 'ring', { outputChannelCount: [2] });
    const gain = ac.createGain(); gain.gain.value = S.muted ? 0 : 1;
    node.connect(gain).connect(ac.destination);
    audio = { ac, node, gain, buf: Buffer.alloc(48000 * 4) };
  } catch (e) { say(`Son de l'aperçu indisponible : ${e.message}`, `Preview sound unavailable: ${e.message}`, `Som da pré-visualização indisponível: ${e.message}`, `Sonido de la vista previa no disponible: ${e.message}`, `Vorschauton nicht verfügbar: ${e.message}`, `Audio dell'anteprima non disponibile: ${e.message}`, true); }
}
function pumpAudio(L) {
  if (!audio) return;
  const w = L.hdr.readBigUInt64LE(48), cap = BigInt(L.acap);
  if (L.aread < 0n || w < L.aread || w - L.aread > cap / 2n) { L.aread = w > 23040n ? (w - 23040n) & ~3n : 0n; audio.node.port.postMessage('flush'); }  // 120 ms de marge
  let n = Number(w - L.aread) & ~3;
  if (n < 4) return;
  n = Math.min(n, audio.buf.length);
  const off = Number(L.aread % cap), first = Math.min(n, L.acap - off);
  fs.readSync(L.fd, audio.buf, 0, first, L.aoffset + off);
  if (first < n) fs.readSync(L.fd, audio.buf, first, n - first, L.aoffset);
  const f = new Float32Array(n / 2);
  for (let i = 0; i < f.length; i++) f[i] = audio.buf.readInt16LE(i * 2) / 32768;
  audio.node.port.postMessage(f, [f.buffer]);
  L.aread += BigInt(n);
}
function stopAudio() { if (audio) { audio.ac.close(); audio = null; } }

// ---------- Télétexte ----------
function resetTeletext(store) {
  dropAntiopeLive();
  Object.assign(S, { services: [], svc: 0, anti: false, antiopeDetected: false, provisional: false, antiWaiting: null, screenPicked: false });
  S.store = store; S.pages = []; S.lastVersion = -1; S.sub = 0; S.entry = ''; S.userChose = false;
  S.page = pref('startPage', 0x100);
}
/** Norme reçue, puis service s'il est reconnu : « TELETEXTE · CEEFAX ». Rien tant qu'aucune page n'est reçue. */
function renderNorm() {
  if (S.anti) { const x = service(); $('hNorm').textContent = x && x.name ? `ANTIOPE · ${x.name}` : 'ANTIOPE'; return; }
  const norm = up(tr('Télétexte', 'Teletext', 'Teletexto', 'Teletexto', 'Videotext', 'Teletext'));
  const s = S.store.broadcast().service;
  $('hNorm').textContent = !S.pages.length ? '' : s && s !== norm ? `${norm} · ${s}` : norm;
}
function currentInfo() { return S.pages.find((p) => p.page === S.page); }
function refreshTeletext() {
  if (S.anti || S.store.version === S.lastVersion) return;
  S.lastVersion = S.store.version;
  S.pages = S.store.pageList();
  if (!S.userChose && S.pages.length && !currentInfo()) { S.page = (S.pages.find((p) => p.page === 0x100) || S.pages[0]).page; S.sub = 0; }
  renderPages(); drawTT();
  const b = S.store.broadcast();
  $('bcast').textContent = [b.status, b.date && (b.hasTime ? b.date.toLocaleString() : b.date.toLocaleDateString())].filter(Boolean).join(' · ');
}
function ttGrid() {
  const info = currentInfo();
  if (!info || !info.subs.length) return null;
  if (S.anti) return { grid: service().pages.get(S.page)[Math.min(S.sub, info.subs.length - 1)].grid, national: 0 };
  const sub = info.subs[Math.min(S.sub, info.subs.length - 1)];
  const d = S.store.render(S.page, sub);
  if (!d) return null;
  const shown = S.entry ? S.entry.padEnd(3, '-') : hex3(S.page);
  return { grid: layoutPage(d, ` P${shown}  `), national: S.charset >= 0 ? S.charset : d.national };
}
function drawTT() {
  const cv = $('tt'), ctx = cv.getContext('2d');
  const r = ttGrid();
  const flashOn = Math.floor(Date.now() / 500) % 2 === 0;
  drawTeletext(ctx, cv.width, cv.height, r && r.grid, r ? r.national : 0, S.reveal, flashOn);
  if (S.anti) $('bcast').textContent = antiopeStatus();
  const ph = $('ttph');
  ph.style.display = r ? 'none' : 'flex';
  if (!r) ph.querySelector('.s').textContent = S.pages.length
    ? tr(`Page ${hex3(S.page)} non reçue.`, `Page ${hex3(S.page)} not received.`, `Página ${hex3(S.page)} não recebida.`, `Página ${hex3(S.page)} no recibida.`, `Seite ${hex3(S.page)} nicht empfangen.`, `Pagina ${hex3(S.page)} non ricevuta.`)
    : S.anti ? (S.capturing ? tr('Signal Antiope reçu.\n\nPremières pages\ndans la minute…', 'Antiope signal received.\n\nFirst pages\nwithin a minute…', 'Sinal Antiope recebido.\n\nPrimeiras páginas\ndentro de um minuto…', 'Señal Antiope recibida.\n\nPrimeras páginas\nen un minuto…', 'Antiope-Signal empfangen.\n\nErste Seiten\ninnerhalb einer Minute…', 'Segnale Antiope ricevuto.\n\nPrime pagine\nentro un minuto…')
      : S.decoding ? tr('Reconstitution des pages Antiope…', 'Rebuilding the Antiope pages…', 'A reconstituir as páginas Antiope…', 'Reconstruyendo las páginas Antiope…', 'Antiope-Seiten werden rekonstruiert…', 'Ricostruzione delle pagine Antiope…')
      : tr('Aucune page Antiope extraite.', 'No Antiope page extracted.', 'Nenhuma página Antiope extraída.', 'Ninguna página Antiope extraída.', 'Keine Antiope-Seite extrahiert.', 'Nessuna pagina Antiope estratta.'))
    : tr('Pas de signal télétexte.\n\nEnregistre une source,\nou ouvre un fichier .vbi.', 'No teletext signal.\n\nRecord a source,\nor open a .vbi file.', 'Sem sinal de teletexto.\n\nGrava uma fonte,\nou abre um ficheiro .vbi.', 'Sin señal de teletexto.\n\nGraba una fuente\no abre un archivo .vbi.', 'Kein Videotextsignal.\n\nNimm eine Quelle auf\noder öffne eine .vbi-Datei.', 'Nessun segnale teletext.\n\nRegistra una sorgente\no apri un file .vbi.');
  $('hReq').textContent = 'P' + (S.entry ? S.entry.padEnd(3, '-') : hex3(S.page));
  $('hReq').className = S.entry ? 'c-yellow' : '';
  $('hPage').textContent = hex3(S.page);
}
function go(page) { S.page = page; S.sub = 0; S.entry = ''; S.userChose = true; renderPages(); drawTT(); }
function stepPage(d) {
  if (!S.pages.length) return;
  let i = S.pages.findIndex((p) => p.page === S.page);
  i = i < 0 ? (d > 0 ? 0 : S.pages.length - 1) : (i + d + S.pages.length) % S.pages.length;
  go(S.pages[i].page);
}
function stepSub(d) { const info = currentInfo(); if (!info || info.subs.length < 2) return; S.sub = (S.sub + d + info.subs.length) % info.subs.length; drawTT(); }
document.addEventListener('keydown', (e) => {
  if (e.target.tagName === 'INPUT' || e.target.tagName === 'SELECT') return;
  if (e.ctrlKey || e.metaKey) { const n = +e.key; if (n >= 1 && n <= 5) { setTab(TABS[n - 1].id); e.preventDefault(); } return; }
  if (/^[0-9]$/.test(e.key)) {
    if (!S.entry && (e.key === '0' || e.key === '9') && !S.anti) return;
    S.entry += e.key;
    if (S.entry.length === 3) { const p = parseInt(S.entry, 16); S.entry = ''; go(p); } else drawTT();
  } else if (e.key === 'ArrowRight' || e.key === 'ArrowUp') stepPage(1);
  else if (e.key === 'ArrowLeft' || e.key === 'ArrowDown') stepPage(-1);
  else if (e.key === 'r' || e.key === 'R' || e.key === '?') { S.reveal = !S.reveal; drawTT(); }
  else if (e.key === 'Escape') { S.entry = ''; drawTT(); }
});

// ---------- Interface ----------
const TABS = [
  { id: 'source', c: 'var(--cyan)', t: () => tr('Source', 'Source', 'Fonte', 'Fuente', 'Quelle', 'Sorgente') },
  { id: 'capture', c: 'var(--green)', t: () => tr('Capture', 'Capture', 'Captura', 'Captura', 'Aufnahme', 'Cattura') },
  { id: 'teletext', c: 'var(--yellow)', t: () => tr('Télétexte', 'Teletext', 'Teletexto', 'Teletexto', 'Videotext', 'Teletext') },
  { id: 'log', c: 'var(--magenta)', t: () => tr('Journal', 'Log', 'Registo', 'Registro', 'Protokoll', 'Registro') },
  { id: 'settings', c: 'var(--red)', t: () => tr('Paramètres', 'Settings', 'Definições', 'Ajustes', 'Einstellungen', 'Impostazioni') },
  { id: 'mdt', c: '#ff9a1a', t: () => 'MDT' },
];
function setTab(id) { S.tab = id; setPref('tab', id); renderTabs(); if (id === 'log') $('tabbody').scrollTop = 1e9; if (id === 'mdt') mdtNotify({ mdtEvent: 'captures' }); }
function renderTabs() {
  $('tabs').innerHTML = '';
  TABS.forEach((t, i) => {
    const on = t.id === S.tab;
    const el = document.createElement('div');
    el.className = 'tab' + (on ? ' on' : '');
    el.innerHTML = `<span class="n" style="background:${t.c}">${i + 1}</span><span class="l" style="${on ? `background:${t.c}` : `color:${t.c}`}">${t.id === 'teletext' && S.anti ? 'ANTIOPE' : up(t.t())}</span>`;
    el.onclick = () => setTab(t.id);
    $('tabs').appendChild(el);
  });
  document.querySelectorAll('.pane').forEach((p) => p.classList.toggle('on', p.id === 'pane-' + S.tab));
  document.body.classList.toggle('mdt-full', S.tab === 'mdt');
}
function setCheck(id, on) { $(id).classList.toggle('on', on); $(id).querySelector('.box').classList.toggle('on', on); }
function bindCheck(id, key) { $(id).onclick = () => { S[key] = !S[key]; setPref(key, S[key]); renderAll(); }; }

function renderSource() {
  const box = $('devs'); box.innerHTML = '';
  for (const d of DEVICES) {
    const st = S.plugged.get(d.key), sel = d.key === S.device;
    const [txt, bg, fg] = !st ? [tr('Absent', 'Missing', 'Ausente', 'Ausente', 'Fehlt', 'Assente'), 'var(--red)', '#fff']
      : st.status === 'noperm' ? [tr('Droits', 'Access', 'Acesso', 'Permisos', 'Rechte', 'Permessi'), 'var(--red)', '#fff']
      : st.status === 'nodriver' ? [tr('Pilote', 'Driver', 'Controlador', 'Controlador', 'Treiber', 'Driver'), 'var(--red)', '#fff']
      : st.status === 'busy' ? [tr('Occupé', 'Busy', 'Ocupado', 'Ocupado', 'Belegt', 'Occupato'), 'var(--red)', '#fff']
      : st.speed === 2 ? ['USB 1.1', 'var(--yellow)', '#000'] : [tr('Prêt', 'Ready', 'Pronto', 'Listo', 'Bereit', 'Pronto'), 'var(--green)', '#000'];
    const el = document.createElement('div');
    el.className = 'dev' + (sel ? ' sel' : '');
    el.innerHTML = `<span class="box c-cyan ${sel ? 'on' : ''}"></span><div style="display:flex;flex-direction:column;gap:3px">
      <div style="display:flex;gap:10px;align-items:center"><span style="font-size:16px">${d.label}</span><span class="chip" style="background:${bg};color:${fg}">${up(txt)}</span>
      ${d.untested ? `<span class="chip" style="background:var(--yellow);color:#000">${up(tr('Non testé', 'Untested', 'Não testado', 'No probado', 'Ungetestet', 'Non provato'))}</span>` : ''}</div>
      <span class="c-dim" style="font-size:12px">${d.chip} · USB ${d.usb}</span></div>`;
    el.onclick = () => { if (S.capturing) return; S.device = d.key; setPref('device', d.key); renderAll(); };
    box.appendChild(el);
  }
  const st = devState(), h = $('drvhelp');
  if (st && st.status === 'noperm') {
    h.innerHTML = `<div class="alert"><div class="c-red h">${up(tr('Règle USB à installer (une seule fois)', 'USB rule to install (once)', 'Regra USB a instalar (uma vez)', 'Regla USB por instalar (una sola vez)', 'USB-Regel installieren (einmalig)', 'Regola USB da installare (una sola volta)'))}</div><ol class="steps">${[
      tr('Ouvre un terminal dans le dossier de TXT-DIRECT.', 'Open a terminal in the TXT-DIRECT folder.', 'Abre um terminal na pasta do TXT-DIRECT.', 'Abre un terminal en la carpeta de TXT-DIRECT.', 'Öffne ein Terminal im TXT-DIRECT-Ordner.', 'Apri un terminale nella cartella di TXT-DIRECT.'),
      tr('Lance : <b>sudo ./installer-udev.sh</b> (mot de passe administrateur).', 'Run: <b>sudo ./installer-udev.sh</b> (administrator password).', 'Executa: <b>sudo ./installer-udev.sh</b> (palavra-passe de administrador).', 'Ejecuta: <b>sudo ./installer-udev.sh</b> (contraseña de administrador).', 'Führe aus: <b>sudo ./installer-udev.sh</b> (Administratorpasswort).', 'Esegui: <b>sudo ./installer-udev.sh</b> (password di amministratore).'),
      tr('Débranche et rebranche le boîtier.', 'Unplug and replug the device.', 'Desliga e volta a ligar o dispositivo.', 'Desconecta y vuelve a conectar el dispositivo.', 'Gerät abziehen und wieder anschließen.', 'Scollega e ricollega il dispositivo.'),
    ].map((s) => `<li>${s}</li>`).join('')}</ol><div class="hint">${tr('La règle autorise ton compte à utiliser le boîtier sans être administrateur.', 'The rule lets your account use the device without being administrator.', 'A regra permite à tua conta usar o dispositivo sem ser administrador.', 'La regla permite a tu cuenta usar el dispositivo sin ser administrador.', 'Die Regel erlaubt deinem Konto, das Gerät ohne Administratorrechte zu nutzen.', 'La regola autorizza il tuo account a usare il dispositivo senza essere amministratore.')}</div>
      <div><button class="btn panel" id="udevShow">${up(tr('Ouvrir le dossier', 'Open the folder', 'Abrir a pasta', 'Abrir la carpeta', 'Ordner öffnen', 'Apri la cartella'))}</button></div></div>`;
    $('udevShow').onclick = () => ipcRenderer.invoke('open-path', path.dirname(process.execPath));
  } else if (st && st.status === 'nodriver') {
    const d = DEVICES.find((x) => x.key === S.device);
    h.innerHTML = `<div class="alert"><div class="c-red h">${up(tr('Pilote WinUSB à installer (une seule fois)', 'WinUSB driver to install (once)', 'Controlador WinUSB a instalar (uma vez)', 'Controlador WinUSB por instalar (una sola vez)', 'WinUSB-Treiber installieren (einmalig)', 'Driver WinUSB da installare (una sola volta)'))}</div><ol class="steps">${[
      tr('Télécharge et lance Zadig (bouton ci-dessous).', 'Download and run Zadig (button below).', 'Descarrega e abre o Zadig (botão abaixo).', 'Descarga y ejecuta Zadig (botón de abajo).', 'Lade Zadig herunter und starte es (Schaltfläche unten).', 'Scarica ed esegui Zadig (pulsante qui sotto).'),
      tr('Menu Options : coche « List All Devices » et décoche « Ignore Hubs or Composite Parents ».', 'Options menu: tick “List All Devices” and untick “Ignore Hubs or Composite Parents”.', 'Menu Options: marca « List All Devices » e desmarca « Ignore Hubs or Composite Parents ».', 'Menú Options: marca «List All Devices» y desmarca «Ignore Hubs or Composite Parents».', 'Menü Options: „List All Devices“ ankreuzen und „Ignore Hubs or Composite Parents“ abwählen.', 'Menu Options: spunta «List All Devices» e togli la spunta a «Ignore Hubs or Composite Parents».'),
      tr(`Choisis « ${d.label.split(' ').pop()} (Composite Parent) » — USB ID ${d.usb.toUpperCase().replace(':', ' ')}.`, `Pick “${d.label.split(' ').pop()} (Composite Parent)” — USB ID ${d.usb.toUpperCase().replace(':', ' ')}.`, `Escolhe « ${d.label.split(' ').pop()} (Composite Parent) » — USB ID ${d.usb.toUpperCase().replace(':', ' ')}.`, `Elige «${d.label.split(' ').pop()} (Composite Parent)» — USB ID ${d.usb.toUpperCase().replace(':', ' ')}.`, `Wähle „${d.label.split(' ').pop()} (Composite Parent)“ — USB-ID ${d.usb.toUpperCase().replace(':', ' ')}.`, `Scegli «${d.label.split(' ').pop()} (Composite Parent)» — USB ID ${d.usb.toUpperCase().replace(':', ' ')}.`),
      tr('Pilote cible : WinUSB, puis « Replace Driver ». Débranche et rebranche le boîtier.', 'Target driver: WinUSB, then “Replace Driver”. Unplug and replug the device.', 'Controlador: WinUSB, depois « Replace Driver ». Desliga e volta a ligar o dispositivo.', 'Controlador de destino: WinUSB, y luego «Replace Driver». Desconecta y vuelve a conectar el dispositivo.', 'Zieltreiber: WinUSB, dann „Replace Driver“. Gerät abziehen und wieder anschließen.', 'Driver di destinazione: WinUSB, poi «Replace Driver». Scollega e ricollega il dispositivo.'),
    ].map((s) => `<li>${s}</li>`).join('')}</ol><div class="hint">${tr('Le logiciel du fabricant ne verra plus le boîtier ; pour revenir en arrière : Gestionnaire de périphériques → désinstaller le périphérique (avec son pilote).', 'The manufacturer software will no longer see the device; to undo: Device Manager → uninstall the device (with its driver).', 'O software do fabricante deixará de ver o dispositivo; para reverter: Gestor de dispositivos → desinstalar o dispositivo (com o controlador).', 'El software del fabricante ya no verá el dispositivo; para deshacerlo: Administrador de dispositivos → desinstalar el dispositivo (con su controlador).', 'Die Herstellersoftware sieht das Gerät dann nicht mehr; rückgängig machen: Geräte-Manager → Gerät deinstallieren (mit Treiber).', 'Il software del produttore non vedrà più il dispositivo; per tornare indietro: Gestione dispositivi → disinstalla il dispositivo (con il suo driver).')}</div>
      <div><button class="btn red" id="zadig2">Zadig</button></div></div>`;
    $('zadig2').onclick = () => ipcRenderer.invoke('open-external', 'https://zadig.akeo.ie/');
  } else if (!st) h.innerHTML = `<div class="hint c-yellow">${tr('Branche le boîtier sur un port USB du PC : il sera détecté automatiquement.', 'Plug the device into a USB port on the PC: it will be detected automatically.', 'Liga o dispositivo a uma porta USB do PC: será detetado automaticamente.', 'Conecta el dispositivo a un puerto USB del PC: se detectará automáticamente.', 'Schließe das Gerät an einen USB-Anschluss des PCs an: Es wird automatisch erkannt.', 'Collega il dispositivo a una porta USB del PC: sarà rilevato automaticamente.')}</div>`;
  else if (st.status === 'busy') h.innerHTML = `<div class="hint c-red">${tr('Boîtier utilisé par un autre programme : ferme-le, ou débranche puis rebranche le boîtier.', 'Device used by another program: close it, or unplug and replug the device.', 'Dispositivo usado por outro programa: fecha-o, ou desliga e volta a ligar o dispositivo.', 'Dispositivo usado por otro programa: ciérralo, o desconecta y vuelve a conectar el dispositivo.', 'Gerät wird von einem anderen Programm verwendet: Schließe es oder ziehe das Gerät ab und stecke es wieder ein.', 'Dispositivo usato da un altro programma: chiudilo, oppure scollega e ricollega il dispositivo.')}</div>`;
  else h.innerHTML = '';
  const ib = $('inputs'); ib.innerHTML = '';
  for (const i of INPUTS) {
    const b = document.createElement('button');
    b.className = 'btn' + (S.input === i.v ? ' on' : ''); b.textContent = up(i.l()); b.disabled = S.capturing;
    b.onclick = () => { S.input = i.v; setPref('input', i.v); renderAll(); };
    ib.appendChild(b);
  }
  const sb = $('stds'); sb.innerHTML = '';
  for (const v of ['auto', 'pal', 'secam']) {
    const b = document.createElement('button');
    b.className = 'btn' + (S.std === v ? ' on' : ''); b.textContent = v.toUpperCase(); b.disabled = S.capturing;
    b.onclick = () => { S.std = v; setPref('std', v); renderAll(); };
    sb.appendChild(b);
  }
  const c = S.color;
  $('colSat').textContent = c.sat + ' %';
  $('colBal').textContent = c.bal === 0 ? '0' : c.bal > 0 ? up(tr('Bleu', 'Blue', 'Azul', 'Azul', 'Blau', 'Blu')) + ' +' + c.bal : up(tr('Rouge', 'Red', 'Vermelho', 'Rojo', 'Rot', 'Rosso')) + ' +' + -c.bal;
  $('colHue').textContent = c.hue > 0 ? '+' + c.hue : String(c.hue);
}
function colorArg() { return `${S.color.sat} ${S.color.bal} ${S.color.hue}`; }
function setColor(k, d, lo, hi) {
  if (k === 'reset') S.color = { sat: 100, bal: 0, hue: 0 };
  else S.color = { ...S.color, [k]: Math.max(lo, Math.min(hi, S.color[k] + d)) };
  setPref('color', S.color);
  if (S.proc) { try { S.proc.stdin.write(`C ${colorArg()}\n`); } catch (_) { /* module arrêté */ } }
  renderAll();
}
function renderRec() {
  const b = $('rec');
  b.textContent = S.capturing ? up(tr('■ Arrêter', '■ Stop', '■ Parar', '■ Detener', '■ Stopp', '■ Arresta')) : up(tr('● Enregistrer', '● Record', '● Gravar', '● Grabar', '● Aufnehmen', '● Registra'));
  b.className = 'btn ' + (S.capturing ? 'red' : 'green');
  const st = devState();
  b.disabled = S.stopping || (!S.capturing && (!st || st.status !== 'ok' || S.decoding));
  $('recstate').innerHTML = S.capturing ? `<span class="c-red">● REC</span> <span class="c-yellow">${fmtDur((Date.now() - S.captureStart) / 1000)}</span>`
    : !st ? `<span class="c-dim">${tr('Branche d\'abord le boîtier.', 'Plug in the device first.', 'Liga primeiro o dispositivo.', 'Conecta primero el dispositivo.', 'Schließe zuerst das Gerät an.', 'Collega prima il dispositivo.')}</span>`
    : st.status !== 'ok' ? `<span class="c-red">${tr('Boîtier non utilisable : voir l\'onglet Source.', 'Device not usable: see the Source tab.', 'Dispositivo não utilizável: ver o separador Fonte.', 'Dispositivo no utilizable: ver la pestaña Fuente.', 'Gerät nicht nutzbar: siehe Tab Quelle.', 'Dispositivo non utilizzabile: vedi la scheda Sorgente.')}</span>`
    : S.decoding ? `<span class="c-dim">${tr('Extraction en cours…', 'Extraction in progress…', 'Extração em curso…', 'Extracción en curso…', 'Extraktion läuft…', 'Estrazione in corso…')}</span>` : '';
  $('hRec').textContent = S.capturing ? '  ● REC' : '';
  $('hStd').textContent = S.capturing ? '  ' + S.sourceStd : '';
  $('hStd').className = S.sourceStd === 'SECAM' ? 'c-magenta' : 'c-green';
  $('mute').textContent = up(S.muted ? tr('Son coupé', 'Muted', 'Som cortado', 'Sonido silenciado', 'Ton aus', 'Audio disattivato') : tr('Son', 'Sound', 'Som', 'Sonido', 'Ton', 'Audio'));
  $('mute').className = 'btn ' + (S.muted ? 'red' : 'green');
  const vp = $('vidph');
  if (!live) {
    vp.style.display = 'flex';
    const st2 = devState();
    const [t, s, c] = !S.capturing ? (st2 ? [tr('Prêt', 'Ready', 'Pronto', 'Listo', 'Bereit', 'Pronto'), tr('L\'image de la source s\'affichera ici\npendant l\'enregistrement.', 'The source picture will appear here\nwhile recording.', 'A imagem da fonte aparecerá aqui\ndurante a gravação.', 'La imagen de la fuente aparecerá aquí\ndurante la grabación.', 'Das Bild der Quelle erscheint hier\nwährend der Aufnahme.', 'L\'immagine della sorgente apparirà qui\ndurante la registrazione.'), 'var(--green)'] : [tr('Pas de source', 'No source', 'Sem fonte', 'Sin fuente', 'Keine Quelle', 'Nessuna sorgente'), tr('Branche un boîtier de capture.', 'Plug in a capture device.', 'Liga um dispositivo de captura.', 'Conecta un dispositivo de captura.', 'Schließe ein Aufnahmegerät an.', 'Collega un dispositivo di cattura.'), 'var(--yellow)'])
      : !S.preview ? [tr('Aperçu coupé', 'Preview off', 'Pré-visualização desligada', 'Vista previa desactivada', 'Vorschau aus', 'Anteprima disattivata'), tr('Active-le dans l\'onglet Capture.', 'Turn it on in the Capture tab.', 'Ativa-a no separador Captura.', 'Actívala en la pestaña Captura.', 'Aktiviere sie im Tab Aufnahme.', 'Attivala nella scheda Cattura.'), 'var(--yellow)']
      : [tr('Pas de signal', 'No signal', 'Sem sinal', 'Sin señal', 'Kein Signal', 'Nessun segnale'), S.ready ? tr('En attente de l\'image…', 'Waiting for the picture…', 'À espera da imagem…', 'Esperando la imagen…', 'Warte auf das Bild…', 'In attesa dell\'immagine…') : tr('Initialisation du boîtier…', 'Initialising the device…', 'A inicializar o dispositivo…', 'Inicializando el dispositivo…', 'Gerät wird initialisiert…', 'Inizializzazione del dispositivo…'), 'var(--yellow)'];
    vp.querySelector('.t').textContent = up(t); vp.querySelector('.t').style.color = c; vp.querySelector('.s').textContent = s;
  }
}
function renderPages() {
  const box = $('pages'); box.innerHTML = '';
  $('pageCount').textContent = (S.pages.length ? `(${S.pages.length})` : '') + (S.anti && S.provisional ? ' ' + tr('provisoires, elles se complètent encore', 'provisional, still filling in', 'provisórias, ainda a completar-se', 'provisionales, aún se completan', 'vorläufig, werden noch ergänzt', 'provvisorie, si completano ancora') : '');
  for (const p of S.pages) {
    const b = document.createElement('button');
    b.className = 'btn' + (p.page === S.page ? ' on' : '');
    b.textContent = (S.anti && p.page === UNKNOWN ? '???' : hex3(p.page)) + (p.subs.length > 1 ? `·${p.subs.length}` : '');
    b.onclick = () => go(p.page);
    box.appendChild(b);
  }
}
function renderFoot() {
  const has = S.capturing;
  const it = (l, v, c = 'var(--yellow)') => `<span>${up(l)}<b style="color:${c}">${v}</b></span>`;
  $('foot').innerHTML = [
    it(tr('Entrée', 'Input', 'Entrada', 'Entrada', 'Eingang', 'Ingresso'), up(INPUTS[S.input].l())),
    it(tr('Durée', 'Duration', 'Duração', 'Duración', 'Dauer', 'Durata'), has ? fmtDur((Date.now() - S.captureStart) / 1000) : '—'),
    it(tr('Images VBI', 'VBI frames', 'Imagens VBI', 'Imágenes VBI', 'VBI-Bilder', 'Fotogr. VBI'), has ? S.frames : '—'),
    it(tr('Débit', 'Rate', 'Débito', 'Caudal', 'Rate', 'Flusso'), has ? `${S.rate.toFixed(1)} i/s` : '—', has && S.ready && S.rate < 20 ? 'var(--red)' : 'var(--yellow)'),
    it(tr('Taille', 'Size', 'Tamanho', 'Tamaño', 'Größe', 'Dimensione'), has ? fmtBytes(S.bytes) : '—'),
    it(tr('Err. USB', 'USB err.', 'Erros USB', 'Err. USB', 'USB-Fehler', 'Err. USB'), has ? S.usbErr : '—', S.usbErr ? 'var(--red)' : 'var(--white)'),
    it(tr('Err. vidéo', 'Video err.', 'Erros vídeo', 'Err. vídeo', 'Videofehler', 'Err. video'), has && S.preview ? S.vidErr : '—', S.vidErr ? 'var(--yellow)' : 'var(--white)'),
  ].join('');
}
function renderStatic() {
  document.querySelectorAll('[data-t]').forEach((el) => {
    const t = el.dataset.t.split('|')[lang];
    el.textContent = el.classList.contains('h') || el.classList.contains('lbl') || el.classList.contains('btn') ? up(t) : t;
  });
  const cs = $('charset');
  cs.innerHTML = `<option value="-1">${tr('ACCENTS', 'CHARSET', 'ACENTOS', 'ACENTOS', 'ZEICHEN', 'CARATTERI')} : AUTO</option>` + CHARSET_NAMES.map((n, i) => `<option value="${i}">${up(n[lang])}</option>`).join('');
  cs.value = String(S.charset);
  cs.title = tr('Jeu de caractères national', 'National character set', 'Conjunto de carateres nacional', 'Juego de caracteres nacional', 'Nationaler Zeichensatz', 'Set di caratteri nazionale');
  const lb = $('langs'); lb.innerHTML = '';
  ['Français', 'English', 'Português', 'Español', 'Deutsch', 'Italiano'].forEach((n, i) => {
    const b = document.createElement('button'); b.className = 'btn' + (lang === i ? ' on' : ''); b.textContent = up(n);
    b.onclick = () => { lang = i; setPref('lang', i); renderStatic(); renderAll(); renderLog(); mdtNotify({ mdtEvent: 'lang', lang }); };
    lb.appendChild(b);
  });
  $('about').textContent = `TXT-DIRECT ${P ? P.version : ''} · Windows · ${tr('Décodeur', 'Decoder', 'Descodificador', 'Decodificador', 'Decoder', 'Decodificatore')} vhs-teletext · Python 3.12`;
}
function renderAll() {
  renderTabs(); renderSource(); renderRec(); renderFoot(); renderServices(); renderPages(); drawTT();
  // les deux signaux sur la même bande : un bouton chacun
  const both = S.services.length > 0 && S.store.packets > 0, tt = up(tr('Télétexte', 'Teletext', 'Teletexto', 'Teletexto', 'Videotext', 'Teletext'));
  $('ttLbl').style.display = both ? 'none' : ''; $('ttPick').style.display = both ? 'flex' : 'none';
  $('ttLbl').textContent = S.anti ? 'ANTIOPE' : tt;
  $('pickTT').textContent = tt; $('pickTT').classList.toggle('on', !S.anti); $('pickAnti').classList.toggle('on', S.anti);
  $('outFolder').textContent = S.outFolder || '';
  setCheck('ckLive', S.liveDecode); setCheck('ckPreview', S.preview); setCheck('ckRaw', S.keepRaw);
  setCheck('ckSquash', S.makeSquash); setCheck('ckHTML', S.makeHTML); setCheck('ckPrecise', S.precise);
  $('curFile').textContent = S.file || tr('Aucun fichier.', 'No file.', 'Nenhum ficheiro.', 'Ningún archivo.', 'Keine Datei.', 'Nessun file.');
  $('extract').disabled = !S.file || !S.file.endsWith('.vbi') || S.decoding || S.capturing;
  $('openHTML').disabled = !htmlDir();
  $('decodeState').textContent = S.decoding ? tr(`Décodage en cours : ${S.store.packets} paquets.`, `Decoding: ${S.store.packets} packets.`, `A descodificar: ${S.store.packets} pacotes.`, `Decodificando: ${S.store.packets} paquetes.`, `Dekodierung: ${S.store.packets} Pakete.`, `Decodifica in corso: ${S.store.packets} pacchetti.`) : '';
}

// Bande VBI : dernière image capturée, en niveaux de gris
function drawVBI() {
  const cv = $('vbi'), ctx = cv.getContext('2d');
  if (!S.capturing || !S.lastFrame) { ctx.fillStyle = '#111'; ctx.fillRect(0, 0, cv.width, cv.height); return; }
  const img = ctx.createImageData(1440, 36), f = S.lastFrame;
  for (let i = 0; i < 1440 * 36; i++) { const v = f[i]; img.data[i * 4] = img.data[i * 4 + 1] = img.data[i * 4 + 2] = v; img.data[i * 4 + 3] = 255; }
  ctx.putImageData(img, 0, 0);
}

// ---------- Onglet MDT (mdt-panel/mdt.html dans un cadre) ----------
// Le panneau n'a pas accès à Node : il demande ici la connexion, le coffre, les fichiers .t42 et le réseau.
function mdtNotify(m) { const f = $('mdtFrame'); if (f && f.contentWindow) f.contentWindow.postMessage(m, '*'); }
function t42Entry(p) {
  const st = fs.statSync(p), sq = p.replace(/\.t42$/i, '-squash.t42');
  return { path: p, name: path.basename(p), size: st.size, mtime: st.mtimeMs, antiope: /\.json$/i.test(p), squash: /\.t42$/i.test(p) && fs.existsSync(sq) ? sq : null };
}
/** Télétexte et pages Antiope de la capture ouverte (suivie par le panneau, qui en fait une seule entrée). */
function mdtCurrent() {
  if (!S.file) return [];
  if (/\.json$/i.test(S.file)) return [S.file];
  const t42 = S.file.replace(/\.vbi$/i, '') + '.t42', json = antiopeFile(antiopeDir(S.file));
  return [t42, json].filter((f) => fs.existsSync(f) && fs.statSync(f).size > 0);
}
const MDT_CALLS = {
  env: () => ({ lang, version: P && P.version }),
  login: (a) => ipcRenderer.invoke('mdt-login', a.url),
  secretGet: () => ipcRenderer.invoke('mdt-secret', 'get'),
  secretSet: (a) => ipcRenderer.invoke('mdt-secret', 'set', a.value),
  secretDelete: () => ipcRenderer.invoke('mdt-secret', 'delete'),
  http: (a) => ipcRenderer.invoke('mdt-http', a),
  listT42: () => {
    if (!S.outFolder || !fs.existsSync(S.outFolder)) return [];
    const names = fs.readdirSync(S.outFolder);
    const antiope = names.filter((n) => /-antiope$/.test(n)).map((n) => path.join(n, n + '.json')).filter((n) => fs.existsSync(path.join(S.outFolder, n)));
    const cur = mdtCurrent(), all = names.filter((n) => /\.t42$/i.test(n) && !/-squash\.t42$/i.test(n)).concat(antiope).map((n) => path.join(S.outFolder, n));
    cur.forEach((c) => { if (!all.includes(c)) all.push(c); });
    return all.map((p) => ({ ...t42Entry(p), current: cur.includes(p) })).sort((a, b) => b.mtime - a.mtime);
  },
  pickT42: async () => {
    const r = await ipcRenderer.invoke('open-dialog', { properties: ['openFile'], defaultPath: S.outFolder, filters: [{ name: 'Télétexte', extensions: ['t42', 'json'] }] });
    if (r.canceled || !r.filePaths[0]) return null;
    const p = r.filePaths[0].replace(/-squash\.t42$/i, '.t42');
    return fs.existsSync(p) ? t42Entry(p) : t42Entry(r.filePaths[0]);
  },
  readFile: (a) => { if (!/(\.t42|-antiope\.json)$/i.test(a.path)) throw new Error('fichier'); return fs.readFileSync(a.path).toString('base64'); },
  openURL: (a) => { if (/^https:\/\/www\.valentindias\.fr\//.test(a.url)) ipcRenderer.invoke('open-external', a.url); return true; },
};
window.addEventListener('message', async (e) => {
  const f = $('mdtFrame'), m = e.data || {};
  if (!f || e.source !== f.contentWindow || !m.mdtCall || !MDT_CALLS[m.mdtCall]) return;
  try { e.source.postMessage({ mdtReply: true, id: m.id, result: await MDT_CALLS[m.mdtCall](m.args || {}) }, '*'); }
  catch (err) { e.source.postMessage({ mdtReply: true, id: m.id, error: ((err && err.message) || String(err)).replace(/^.*Error: /, '') }, '*'); }   // « Error invoking remote method … Error: x » → « x »
});

// ---------- Démarrage ----------
(async () => {
  P = await ipcRenderer.invoke('paths');
  if (!S.outFolder) { S.outFolder = path.join(P.videos, 'Teletexte'); setPref('outFolder', S.outFolder); }
  $('capName').value = `cassette-${stamp()}`;
  $('rec').onclick = () => (S.capturing ? stopCapture() : startCapture());
  $('mute').onclick = () => { S.muted = !S.muted; setPref('muted', S.muted); if (audio) audio.gain.gain.value = S.muted ? 0 : 1; renderRec(); };
  $('pickTT').onclick = () => pickScreen(false); $('pickAnti').onclick = () => pickScreen(true);
  $('pPrev').onclick = () => stepPage(-1); $('pNext').onclick = () => stepPage(1);
  $('sPrev').onclick = () => stepSub(-1); $('sNext').onclick = () => stepSub(1);
  $('reveal').onclick = () => { S.reveal = !S.reveal; drawTT(); };
  $('charset').onchange = (e) => { S.charset = +e.target.value; setPref('charset', S.charset); drawTT(); };
  $('chooseFolder').onclick = async () => {
    const r = await ipcRenderer.invoke('open-dialog', { properties: ['openDirectory', 'createDirectory'], defaultPath: S.outFolder });
    if (!r.canceled && r.filePaths[0]) { S.outFolder = r.filePaths[0]; setPref('outFolder', S.outFolder); renderAll(); }
  };
  bindCheck('ckLive', 'liveDecode'); bindCheck('ckPreview', 'preview'); bindCheck('ckRaw', 'keepRaw');
  bindCheck('ckSquash', 'makeSquash'); bindCheck('ckHTML', 'makeHTML'); bindCheck('ckPrecise', 'precise');
  $('openFile').onclick = openFile; $('extract').onclick = extract;
  $('openHTML').onclick = () => htmlDir() && ipcRenderer.invoke('open-path', path.join(htmlDir(), 'index.html'));
  $('showFolder').onclick = () => (S.file ? ipcRenderer.invoke('show-item', S.file) : ipcRenderer.invoke('open-path', S.outFolder));
  $('exportLog').onclick = exportLog; $('exportLog2').onclick = exportLog;
  $('clearLog').onclick = () => { S.log = []; renderLog(); };
  $('zadigLink').onclick = () => ipcRenderer.invoke('open-external', 'https://zadig.akeo.ie/');
  if (!isWin) $('zadigLink').style.display = 'none';
  $('devtools').onclick = () => ipcRenderer.send('toggle-devtools');
  window.addEventListener('beforeunload', () => { if (S.proc) { try { S.proc.stdin.write('q\n'); } catch (_) {} } if (S.antiProc) S.antiProc.kill(); });
  try { await document.fonts.load('20px Bedstead'); } catch (_) {}
  renderStatic(); renderAll();
  say(`TXT-DIRECT ${P.version} démarré (${os.type()} ${os.release()}).`, `TXT-DIRECT ${P.version} started (${os.type()} ${os.release()}).`, `TXT-DIRECT ${P.version} iniciado (${os.type()} ${os.release()}).`, `TXT-DIRECT ${P.version} iniciado (${os.type()} ${os.release()}).`, `TXT-DIRECT ${P.version} gestartet (${os.type()} ${os.release()}).`, `TXT-DIRECT ${P.version} avviato (${os.type()} ${os.release()}).`);
  // tests : TXD_OPEN=fichier (et TXD_EXTRACT=1), TXD_TAB=onglet
  if (process.env.TXD_OPEN) { loadFile(process.env.TXD_OPEN); if (process.env.TXD_EXTRACT) extract(); }
  if (process.env.TXD_TAB) setTab(process.env.TXD_TAB);
  scanDevices();
  setInterval(scanDevices, 2000);
  setInterval(refreshTeletext, 500);
  setInterval(() => drawTT(), 500);                     // clignotement
  setInterval(drawVBI, 200);
  setInterval(() => {                                   // horloge, mesures
    const d = new Date();
    renderNorm();
    $('hDate').textContent = up(d.toLocaleDateString(['fr-FR', 'en-GB', 'pt-PT', 'es-ES', 'de-DE', 'it-IT'][lang], { weekday: 'short', day: '2-digit', month: 'short' }).replace(/\./g, ''));
    $('hTime').textContent = d.toLocaleTimeString('fr-FR');
    probeLive();
    if (S.capturing) {
      S.samples.push([Date.now(), S.frames]);
      while (S.samples.length > 5) S.samples.shift();
      const a = S.samples[0], b = S.samples[S.samples.length - 1];
      S.rate = b[0] > a[0] ? ((b[1] - a[1]) * 1000) / (b[0] - a[0]) : 0;
      renderRec();
    }
    if (S.dec && S.decoding && !S.capturing) {
      $('progBar').style.display = 'block'; $('progBar').firstChild.style.width = `${Math.round((S.dec.progress || 0) * 100)}%`;
      const step = !S.dec.antiope ? null : S.dec.progress < 0.35 ? ['Antiope : lecture du signal', 'Antiope: reading the signal', 'Antiope: leitura do sinal', 'Antiope: lectura de la señal', 'Antiope: Signal wird gelesen', 'Antiope: lettura del segnale']
        : ['Antiope : assemblage des pages', 'Antiope: assembling the pages', 'Antiope: montagem das páginas', 'Antiope: ensamblaje de las páginas', 'Antiope: Seiten werden zusammengesetzt', 'Antiope: assemblaggio delle pagine'];
      $('progText').textContent = step ? `${step[lang]}… ${Math.round(S.dec.progress * 100)} %` : tr(`Décodage : ${Math.round((S.dec.progress || 0) * 100)} %`, `Decoding: ${Math.round((S.dec.progress || 0) * 100)} %`, `Descodificação: ${Math.round((S.dec.progress || 0) * 100)} %`, `Decodificación: ${Math.round((S.dec.progress || 0) * 100)} %`, `Dekodierung: ${Math.round((S.dec.progress || 0) * 100)} %`, `Decodifica: ${Math.round((S.dec.progress || 0) * 100)} %`);
    } else $('progBar').style.display = 'none';
    renderFoot();
    if (S.tab === 'capture') $('decodeState').textContent = S.decoding ? tr(`Décodage en cours : ${S.store.packets} paquets.`, `Decoding: ${S.store.packets} packets.`, `A descodificar: ${S.store.packets} pacotes.`, `Decodificando: ${S.store.packets} paquetes.`, `Dekodierung: ${S.store.packets} Pakete.`, `Decodifica in corso: ${S.store.packets} pacchetti.`) : '';
  }, 1000);
})();

for (const [id, k, d, lo, hi] of [['colSatM', 'sat', -10, 0, 200], ['colSatP', 'sat', 10, 0, 200], ['colBalM', 'bal', -5, -50, 50], ['colBalP', 'bal', 5, -50, 50], ['colHueM', 'hue', -4, -128, 127], ['colHueP', 'hue', 4, -128, 127]])
  document.getElementById(id).onclick = () => setColor(k, d, lo, hi);
document.getElementById('colReset').onclick = () => setColor('reset');
