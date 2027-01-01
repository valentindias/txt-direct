// TXT-DIRECT — onglet MDT : envoi direct d'une capture à la Machine du Temps.
//
// Même procédure que l'import du site (teletextes.html → ttSave) :
//   1. métadonnées dans Firebase (teletext/{id}) — les règles de MDT vérifient les droits ;
//   2. pages compressées vers le site (api/teletext.php, base MySQL OVH) ; en cas d'échec la fiche est retirée ;
//   3. une ligne dans le journal d'activité.
// Captures acceptées : .t42 (télétexte) et <capture>-antiope/<capture>-antiope.json (pages Antiope). Quand une bande
// porte les deux, elles forment une seule entrée, envoyée par défaut sur une seule fiche (norme « teletext+antiope », MDT 0.14).
// Les pages sont lues avec le lecteur de MDT lui-même (mdt-teletext.js) : résultat identique à un import manuel.
//
// Connexion : le logiciel ouvre connect-txt.html dans le navigateur ; après accord, il reçoit la clé de
// renouvellement de session Firebase, rangée dans le coffre du système (trousseau macOS / stockage chiffré
// Electron). Le jeton d'accès (1 h) est redemandé à Google quand il expire.
//
// Pont avec le logiciel : bridge(appel, arguments) → Promise.
//   env · login · secretGet/secretSet/secretDelete · http · listT42 · pickT42 · readFile · openURL
'use strict';

const CFG = {
  site: 'https://www.valentindias.fr/mdt',
  db: 'https://vdias-machine-du-temps-default-rtdb.europe-west1.firebasedatabase.app',
  key: 'AIzaSyCMeRpX34HTo_kcV3yxITonC3CSN6qFDcw',   // clé publique du projet Firebase (déjà servie par le site)
};

// ---------- Pont ----------
const bridge = (() => {
  const wk = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.txt;
  if (wk) {
    return (call, args) => wk.postMessage({ call, args: args || {} }).then((r) => {
      if (r && r.error) throw new Error(r.error);
      return r ? r.result : null;
    });
  }
  let n = 0;
  const wait = new Map();
  window.addEventListener('message', (e) => {
    const m = e.data || {};
    if (m.mdtReply && wait.has(m.id)) {
      const [ok, ko] = wait.get(m.id); wait.delete(m.id);
      if (m.error) ko(new Error(m.error)); else ok(m.result);
    } else if (m.mdtEvent === 'lang') setLang(m.lang);
    else if (m.mdtEvent === 'captures') loadCaptures();
  });
  return (call, args) => new Promise((ok, ko) => {
    const id = ++n; wait.set(id, [ok, ko]);
    parent.postMessage({ mdtCall: call, id, args: args || {} }, '*');
  });
})();

// ---------- Langue ----------
let lang = 0;
const tr = (fr, en, pt, es, de, it) => [fr, en, pt, es, de, it][lang];
const up = (s) => s.toUpperCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '');
function setLang(i) {
  lang = i | 0;
  document.querySelectorAll('[data-t]').forEach((el) => {
    const t = el.dataset.t.split('|')[lang] || el.dataset.t.split('|')[0];
    el.textContent = el.classList.contains('btn') || el.classList.contains('h') || el.tagName === 'LABEL' ? up(t) : t;   // Bedstead n'a pas de capitales accentuées
  });
  $('aSearch').placeholder = tr('Chercher une archive (numéro, chaîne, date…)', 'Search an archive (number, channel, date…)',
    'Procurar um arquivo (número, canal, data…)', 'Buscar un archivo (número, cadena, fecha…)', 'Archiv suchen (Nummer, Sender, Datum…)', 'Cerca un archivio (numero, canale, data…)');
  renderQuality(); renderWhat(); renderAccount(); renderCaptureList(); renderCapture(); renderArchives(); renderSend();
}
window.mdtSetLang = setLang;
window.mdtRefresh = () => loadCaptures();

const $ = (id) => document.getElementById(id);
const esc = (s) => String(s == null ? '' : s).replace(/[&<>"']/g, (c) => '&#' + c.charCodeAt(0) + ';');
const norm = (s) => String(s || '').toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '');

// ---------- Base64 ----------
function b64enc(u8) {
  let s = '';
  for (let i = 0; i < u8.length; i += 0x8000) s += String.fromCharCode.apply(null, u8.subarray(i, i + 0x8000));
  return btoa(s);
}
function b64dec(s) {
  const bin = atob(s || ''), u = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) u[i] = bin.charCodeAt(i);
  return u;
}
const utf8 = (s) => new TextEncoder().encode(s);

/** Requête HTTP faite par le logiciel (pas de CORS) → { status, text, bytes }. */
async function http(method, url, headers, body) {
  const r = await bridge('http', { method, url, headers: headers || {}, body: body == null ? null : b64enc(body instanceof Uint8Array ? body : utf8(body)) });
  const bytes = b64dec(r.body);
  return { status: r.status, bytes, get text() { return new TextDecoder().decode(bytes); },
    json() { try { return JSON.parse(new TextDecoder().decode(bytes)); } catch (e) { return null; } } };
}

// ---------- Session ----------
const S = {
  rt: null, idToken: null, exp: 0, user: null, role: null, contrib: null,
  captures: [], cap: null, parsed: null, files: [], etat: '', archive: '', q: '',
  archives: null, channels: [], sending: false, sent: null, followed: '', touched: false, what: 'both', whatPicked: false, kinds: null, load: 0, error: '', acctError: '', loginBusy: false,
};

function jwtPayload(t) {
  try { return JSON.parse(new TextDecoder().decode(b64dec(t.split('.')[1].replace(/-/g, '+').replace(/_/g, '/')))); }
  catch (e) { return {}; }
}

/** Jeton d'accès valide (renouvelé une minute avant expiration). */
async function idToken() {
  if (S.idToken && Date.now() < S.exp - 60000) return S.idToken;
  if (!S.rt) throw new Error('auth');
  const r = await http('POST', 'https://securetoken.googleapis.com/v1/token?key=' + CFG.key,
    { 'Content-Type': 'application/x-www-form-urlencoded', Referer: CFG.site + '/' },
    'grant_type=refresh_token&refresh_token=' + encodeURIComponent(S.rt));
  const j = r.json() || {};
  if (r.status !== 200 || !j.id_token) {
    if (r.status === 400) { await signOut(); throw new Error('expired'); }   // clé retirée ou compte supprimé
    throw new Error('net');
  }
  S.idToken = j.id_token; S.exp = Date.now() + (parseInt(j.expires_in, 10) || 3600) * 1000;
  if (j.refresh_token && j.refresh_token !== S.rt) { S.rt = j.refresh_token; bridge('secretSet', { value: S.rt }).catch(() => {}); }
  return S.idToken;
}

async function db(method, path, value) {
  const tok = await idToken();
  const r = await http(method, CFG.db + '/' + path + '.json?auth=' + encodeURIComponent(tok),
    { 'Content-Type': 'application/json' }, value === undefined ? null : JSON.stringify(value));
  if (r.status === 401 || r.status === 403) throw new Error('denied');
  if (r.status !== 200) throw new Error('db ' + r.status);
  return r.json();
}

async function startSession(rt) {
  S.rt = rt; S.idToken = null; S.acctError = '';
  try {
    await idToken();
    const p = jwtPayload(S.idToken);
    S.user = { uid: p.user_id || p.sub, name: p.name || p.email || '', email: p.email || '', picture: p.picture || '' };
    const [admin, contrib] = await Promise.all([db('GET', 'admins/' + S.user.uid), db('GET', 'contributors/' + S.user.uid)]);
    S.contrib = contrib || null;
    S.role = admin === true ? 'admin' : contrib ? 'contrib' : 'none';
    if (contrib && (contrib.pseudo || contrib.nom)) S.user.name = contrib.pseudo || contrib.nom;
    if (contrib && contrib.photoURL) S.user.picture = contrib.photoURL;
    renderAccount();
    if (S.role !== 'none') loadMDTData();
  } catch (e) {
    if (e.message !== 'expired') S.acctError = errText(e);
    renderAccount();
  }
  renderSend();
}

async function signIn() {
  S.loginBusy = true; S.acctError = ''; renderAccount();
  try {
    const rt = await bridge('login', { url: CFG.site + '/connect-txt.html' });
    if (!rt) throw new Error('cancel');
    await bridge('secretSet', { value: rt });
    await startSession(rt);
  } catch (e) {
    S.acctError = e.message === 'cancel' || e.message === 'timeout'
      ? tr('Connexion annulée ou expirée : réessaie.', 'Sign-in cancelled or timed out: try again.', 'Sessão cancelada ou expirada: tenta de novo.', 'Conexión cancelada o caducada: inténtalo de nuevo.', 'Anmeldung abgebrochen oder abgelaufen: Versuche es erneut.', 'Accesso annullato o scaduto: riprova.')
      : errText(e);
  }
  S.loginBusy = false; renderAccount(); renderSend();
}

async function signOut() {
  S.rt = S.idToken = S.user = S.role = S.contrib = null; S.archives = null; S.channels = [];
  await bridge('secretDelete').catch(() => {});
  renderAccount(); renderArchives(); renderSend();
}

function errText(e) {
  const m = (e && e.message) || String(e);
  if (m === 'net' || m === 'store-unreachable' || /network|offline|timed out/i.test(m))
    return tr('Pas de connexion à Internet ou serveur injoignable.', 'No Internet connection or server unreachable.', 'Sem ligação à Internet ou servidor inacessível.', 'Sin conexión a Internet o servidor inaccesible.', 'Keine Internetverbindung oder Server nicht erreichbar.', 'Nessuna connessione a Internet o server irraggiungibile.');
  if (m === 'denied' || m === 'store-denied' || m === 'store-auth')
    return tr('Refusé : ce compte n\'a pas le droit d\'enregistrer dans la Machine du Temps.', 'Refused: this account may not save to the Machine du Temps.', 'Recusado: esta conta não pode gravar na Machine du Temps.', 'Rechazado: esta cuenta no puede guardar en la Machine du Temps.', 'Abgelehnt: Dieses Konto darf nicht in der Machine du Temps speichern.', 'Rifiutato: questo account non ha il diritto di salvare nella Machine du Temps.');
  if (m === 'antiope-format' || m === 'fichier' || e instanceof SyntaxError)
    return tr('Ce fichier .json n\'est pas un fichier Antiope de TXT-DIRECT.', 'This .json file is not an Antiope file from TXT-DIRECT.', 'Este ficheiro .json não é um ficheiro Antiope do TXT-DIRECT.', 'Este archivo .json no es un archivo Antiope de TXT-DIRECT.', 'Diese .json-Datei ist keine Antiope-Datei von TXT-DIRECT.', 'Questo file .json non è un file Antiope di TXT-DIRECT.');
  if (m === 'store-size') return tr('Capture trop grande pour le serveur.', 'Capture too large for the server.', 'Captura demasiado grande para o servidor.', 'Captura demasiado grande para el servidor.', 'Aufnahme zu groß für den Server.', 'Cattura troppo grande per il server.');
  return tr('Erreur : ', 'Error: ', 'Erro: ', 'Error: ', 'Fehler: ', 'Errore: ') + m;
}

function renderAccount() {
  const inn = !!S.user;
  $('acctOut').classList.toggle('hidden', inn);
  $('acctIn').classList.toggle('hidden', !inn);
  $('btnLogin').disabled = S.loginBusy;
  $('loginWait').textContent = S.loginBusy ? tr('Termine la connexion dans ton navigateur (Google, puis « Autoriser TXT-DIRECT »)…',
    'Finish signing in in your browser (Google, then “Allow TXT-DIRECT”)…', 'Termina a sessão no navegador (Google e depois «Autorizar o TXT-DIRECT»)…',
    'Termina la conexión en tu navegador (Google y luego «Autorizar TXT-DIRECT»)…', 'Schließe die Anmeldung im Browser ab (Google, dann „TXT-DIRECT erlauben“)…', 'Completa l\'accesso nel browser (Google, poi «Autoriser TXT-DIRECT»)…') : '';
  if (inn) {
    $('uName').textContent = S.user.name; $('uMail').textContent = S.user.email;
    $('uPic').src = S.user.picture || ''; $('uPic').classList.toggle('hidden', !S.user.picture);
    const r = $('uRole');
    if (S.role === 'admin') { r.textContent = up(tr('Administrateur', 'Administrator', 'Administrador', 'Administrador', 'Administrator', 'Amministratore')); r.style.background = 'var(--cyan)'; }
    else if (S.role === 'contrib') { r.textContent = up(tr('Contributeur', 'Contributor', 'Colaborador', 'Colaborador', 'Mitwirkender', 'Collaboratore')); r.style.background = 'var(--green)'; }
    else if (S.role === 'none') { r.textContent = up(tr('Compte non autorisé', 'Account not authorised', 'Conta não autorizada', 'Cuenta no autorizada', 'Konto nicht berechtigt', 'Account non autorizzato')); r.style.background = 'var(--red)'; r.style.color = '#fff'; }
    else { r.textContent = '…'; r.style.background = 'var(--panel)'; }
  }
  $('acctErr').textContent = S.acctError || (S.role === 'none'
    ? tr('Ce compte n\'est pas contributeur de la Machine du Temps : demande l\'accès à un administrateur.', 'This account is not a Machine du Temps contributor: ask an administrator for access.', 'Esta conta não é colaboradora da Machine du Temps: pede acesso a um administrador.', 'Esta cuenta no es colaboradora de la Machine du Temps: pide acceso a un administrador.', 'Dieses Konto ist kein Mitwirkender der Machine du Temps: Bitte einen Administrator um Zugang.', 'Questo account non è collaboratore della Machine du Temps: chiedi l\'accesso a un amministratore.')
    : '');
}

// ---------- Données MDT (chaînes, archives) ----------
async function loadMDTData() {
  try {
    const [ch, ar] = await Promise.all([db('GET', 'channels'), db('GET', 'archives')]);
    const names = new Set();
    Object.values(ch || {}).forEach((c) => { if (c && c.nom) names.add(c.nom); });
    S.archives = Object.values(ar || {}).filter((a) => a && a.id)
      .sort((a, b) => String(a.numero || '').localeCompare(String(b.numero || ''), undefined, { numeric: true }));
    S.archives.forEach((a) => (a.chaines || []).forEach((c) => names.add(c)));
    S.channels = [...names].sort((a, b) => a.localeCompare(b));
    $('chList').innerHTML = S.channels.map((n) => `<option value="${esc(n)}">`).join('');
    if (S.parsed && !$('fChaine').value) $('fChaine').value = guessChannel(S.parsed);
    renderArchives();
  } catch (e) { S.acctError = errText(e); renderAccount(); }
}

/** Chaîne devinée d'après le nom du service (même logique que l'import du site). */
function guessChannel(p) {
  const hay = norm((p.service + ' ' + p.header).replace(/[^\p{L}\d ]/gu, ' ')).replace(/\s+/g, '');
  let best = '', bestLen = 0;
  S.channels.forEach((n) => {
    const k = norm(n).replace(/[^\p{L}\d]/gu, '');
    if (k.length >= 2 && hay.indexOf(k) !== -1 && k.length > bestLen) { best = n; bestLen = k.length; }
  });
  if (best) return best;
  const cands = [];
  S.channels.forEach((n) => {
    const k = norm(n).replace(/[^\p{L}\d]/gu, ''), base = k.replace(/\d+$/, '');
    if (base.length >= 3 && base !== k && hay.indexOf(base) === 0) cands.push({ n, one: /1$/.test(k) });
  });
  cands.sort((x, y) => (y.one ? 1 : 0) - (x.one ? 1 : 0));
  return cands.length ? cands[0].n : '';
}

// ---------- Captures locales ----------
/** Nom commun au .t42 et au .json d'une même bande. */
const baseOf = (p) => p.replace(/(-antiope[\\/][^\\/]*-antiope\.json|\.t42)$/i, '');
/** Une entrée par bande : son .t42 et ses pages Antiope réunis ({ key, t42, json, squash, name, mtime, size, current }). */
function groupCaptures(list) {
  const by = new Map();
  for (const e of list) {
    const key = baseOf(e.path), g = by.get(key) || { key, t42: null, json: null, squash: null, name: '', mtime: 0, size: 0, current: false };
    if (e.antiope) g.json = e.path; else { g.t42 = e.path; g.squash = e.squash || null; }
    if (!g.name || !e.antiope) g.name = e.name;
    g.mtime = Math.max(g.mtime, e.mtime); g.size += e.size; g.current = g.current || !!e.current;
    by.set(key, g);
  }
  return [...by.values()].sort((a, b) => b.mtime - a.mtime);
}

/** Le panneau suit la capture ouverte dans l'app (`current`) : il change quand elle change, et seulement là, pour ne pas
    défaire un choix fait ici dans la liste. Un fichier réécrit entre-temps (nouvelle extraction) est relu, saisie gardée. */
async function loadCaptures() {
  const load = ++S.load;
  let list;
  try { list = groupCaptures(await bridge('listT42') || []); } catch (e) { list = []; }
  if (load !== S.load) return;          // une demande plus récente est en route
  S.captures = list;
  renderCaptureList();
  if (S.sending) return;                // suivi au prochain passage
  const now = list.find((c) => c.current);
  if (now && now.key !== S.followed) {
    S.followed = now.key;
    if (!(S.cap && S.cap.key === now.key)) return selectCapture(now);
  }
  const keep = S.cap && list.find((c) => c.key === S.cap.key);
  if (keep) {
    if (keep.mtime !== S.cap.mtime || keep.size !== S.cap.size || keep.squash !== S.cap.squash || keep.t42 !== S.cap.t42 || keep.json !== S.cap.json) return selectCapture(keep, S.touched);
    return;
  }
  if (S.cap && !list.length) return;
  if (list.length && !S.cap) selectCapture(now || list[0]);
}

function renderCaptureList() {
  const sel = $('capSel');
  const list = S.captures.slice();
  if (S.cap && !list.find((c) => c.key === S.cap.key)) list.unshift(S.cap);
  sel.innerHTML = list.length ? list.map((c, i) => {
    const d = new Date(c.mtime);
    return `<option value="${i}"${S.cap && c.key === S.cap.key ? ' selected' : ''}>${c.json ? (c.t42 ? '+ ANTIOPE · ' : 'ANTIOPE · ') : ''}${esc(c.name)} — ${d.toLocaleDateString()} ${d.toLocaleTimeString().slice(0, 5)}</option>`;
  }).join('') : `<option>${esc(tr('Aucune capture dans le dossier', 'No capture in the folder', 'Nenhuma captura na pasta', 'Ninguna captura en la carpeta', 'Keine Aufnahme im Ordner', 'Nessuna cattura nella cartella'))}</option>`;
  sel.disabled = !list.length;
  sel.onchange = () => selectCapture(list[+sel.value]);
}

/** keepForm : même capture relue, les informations déjà saisies restent. */
async function selectCapture(c, keepForm) {
  S.cap = c; S.parsed = null; S.raw = null; S.kinds = null; S.sent = null; S.error = '';
  if (!keepForm) {
    S.archive = ''; S.etat = ''; S.touched = false; S.whatPicked = false;
    ['fChaine', 'fDate', 'fTime', 'fService', 'fNotes'].forEach((id) => { $(id).value = ''; });
  }
  $('capErr').textContent = '';
  $('capInfo').textContent = tr('Lecture…', 'Reading…', 'A ler…', 'Leyendo…', 'Wird gelesen…', 'Lettura…');
  renderCaptureList(); renderSend();
  try {
    const files = [];
    for (const p of [c.t42, c.squash, c.json].filter(Boolean)) {
      const u = b64dec(await bridge('readFile', { path: p }));
      files.push({ name: p.split(/[\\/]/).pop(), buffer: u.buffer.slice(u.byteOffset, u.byteOffset + u.byteLength) });
    }
    if (S.cap !== c) return;      // une autre capture a été choisie pendant la lecture
    S.raw = files;
    if (c.json && !keepForm) $('fQual').value = '100';
    readKinds();
    if (!S.whatPicked) S.what = defaultWhat();
    const parsed = parseWhat();
    if (!parsed.nPages) throw new Error(tr('Aucune page de télétexte dans ce fichier.', 'No teletext page in this file.', 'Nenhuma página de teletexto neste ficheiro.', 'Ninguna página de teletexto en este archivo.', 'Keine Videotextseite in dieser Datei.', 'Nessuna pagina teletext in questo file.'));
    S.parsed = parsed;
    if (!keepForm) {
      $('fDate').value = parsed.date || ''; $('fTime').value = parsed.time || '';
      $('fService').value = parsed.service || parsed.header || '';
      $('fChaine').value = S.channels.length ? guessChannel(parsed) : '';
      S.archive = bestArchive();
    }
  } catch (e) {
    if (S.cap !== c) return;
    $('capInfo').textContent = '';
    $('capErr').textContent = /^(antiope-format|fichier)$/.test(e.message) || e instanceof SyntaxError ? errText(e) : e.message || String(e);
  }
  renderCapture(); renderArchives(); renderSend();
}

// ---------- Télétexte, Antiope ou les deux ----------
const isJson = (f) => /\.json$/i.test(f.name);
/** Nombre de pages lues pour chaque norme, avec le choix de qualité actuel. */
function readKinds() {
  const n = (files) => (files.length ? MDT_TT.parseFiles(files, maxLost()).nPages : 0);
  S.kinds = { teletext: n(S.raw.filter((f) => !isJson(f))), antiope: n(S.raw.filter(isJson)) };
}
/** Les deux par défaut, sauf si l'Antiope n'est qu'une mire (moins de 3 pages) ou si l'une des deux est vide. */
function defaultWhat() {
  const k = S.kinds;
  return k.teletext && k.antiope >= 3 ? 'both' : k.teletext ? 'teletext' : 'antiope';
}
const whatFiles = () => S.raw.filter((f) => S.what === 'both' || isJson(f) === (S.what === 'antiope'));
function parseWhat() {
  const files = whatFiles();
  S.files = files.map((f) => f.name);
  return files.length ? MDT_TT.parseFiles(files, maxLost()) : { nPages: 0 };
}
function renderWhat() {
  const both = !!(S.cap && S.cap.t42 && S.cap.json && S.kinds);
  $('whatRow').classList.toggle('hidden', !both);
  if (!both) return;
  const t = tr('Télétexte', 'Teletext', 'Teletexto', 'Teletexto', 'Videotext', 'Televideo'), k = S.kinds;
  $('fWhat').innerHTML = [['both', `${t} + Antiope (${k.teletext} + ${k.antiope})`, k.teletext && k.antiope], ['teletext', `${t} (${k.teletext})`, k.teletext], ['antiope', `Antiope (${k.antiope})`, k.antiope]]
    .map(([v, l, ok]) => `<option value="${v}"${ok ? '' : ' disabled'}>${esc(l)}</option>`).join('');
  $('fWhat').value = S.what;
}
/** Autre choix : les pages changent ; service, date et heure ne sont remplacés que si rien n'a été saisi. */
function changeWhat() {
  if (!S.raw) return;
  S.what = $('fWhat').value; S.whatPicked = true;
  const p = parseWhat();
  S.parsed = p.nPages ? p : null; S.sent = null; S.error = '';
  $('capErr').textContent = p.nPages ? '' : noQualityText();
  if (p.nPages && !S.touched) {
    $('fDate').value = p.date || ''; $('fTime').value = p.time || ''; $('fService').value = p.service || p.header || '';
    $('fChaine').value = S.channels.length ? guessChannel(p) : '';
    S.archive = bestArchive();
  }
  renderCapture(); renderArchives(); renderSend();
}

// Antiope : octets manquants acceptés par page (mêmes choix que l'import du site)
const maxLost = () => Number($('fQual').value) || 100;
function renderQuality() {
  const v = $('fQual').value || '100';
  $('fQual').innerHTML = [['100', tr('Lisibles : 100 octets manquants au plus', 'Readable: at most 100 missing bytes', 'Legíveis: no máximo 100 bytes em falta', 'Legibles: 100 bytes perdidos como máximo', 'Lesbar: höchstens 100 fehlende Bytes', 'Leggibili: al massimo 100 byte mancanti')],
    ['20', tr('Très bonnes : 20 octets manquants au plus', 'Very good: at most 20 missing bytes', 'Muito boas: no máximo 20 bytes em falta', 'Muy buenas: 20 bytes perdidos como máximo', 'Sehr gut: höchstens 20 fehlende Bytes', 'Ottime: al massimo 20 byte mancanti')],
    ['100000', tr('Toutes, même très abîmées', 'All, even badly damaged', 'Todas, mesmo muito danificadas', 'Todas, incluso muy dañadas', 'Alle, auch stark beschädigte', 'Tutte, anche molto danneggiate')]]
    .map(([k, t]) => `<option value="${k}">${esc(t)}</option>`).join('');
  $('fQual').value = v;
}
const noQualityText = () => tr('Aucune page de cette qualité.', 'No page of this quality.', 'Nenhuma página desta qualidade.', 'Ninguna página de esta calidad.', 'Keine Seite in dieser Qualität.', 'Nessuna pagina di questa qualità.');
/** Autre choix de pages : seules les pages changent, la saisie est gardée. */
function changeQuality() {
  if (!S.raw || !S.cap || !S.cap.json) return;
  readKinds();
  if (!S.whatPicked) S.what = defaultWhat();
  const p = parseWhat();
  S.parsed = p.nPages ? p : null; S.sent = null;
  $('capErr').textContent = p.nPages ? '' : noQualityText();
  if (!p.nPages) $('capInfo').textContent = '';
  renderCapture(); renderSend();
}

function renderCapture() {
  const p = S.parsed, n = $('capNorme');
  renderWhat();
  $('qualRow').classList.toggle('hidden', !(S.cap && S.cap.json && S.what !== 'teletext'));
  n.classList.toggle('hidden', !p);
  if (p) {   // mêmes couleurs que MDT : cyan = télétexte, magenta = Antiope
    const t = up(tr('Télétexte', 'Teletext', 'Teletexto', 'Teletexto', 'Videotext', 'Televideo'));
    n.textContent = p.norme === 'antiope' ? 'ANTIOPE' : p.norme === 'teletext' ? t : t + ' + ANTIOPE';
    n.style.background = p.norme === 'antiope' ? '#ff6ad5' : p.norme === 'teletext' ? '#22d3ee' : 'linear-gradient(90deg, #22d3ee 50%, #ff6ad5)';
  }
  $('capInfo').textContent = p ? tr(`${p.nPages} pages, ${p.nSubs} sous-pages`, `${p.nPages} pages, ${p.nSubs} subpages`, `${p.nPages} páginas, ${p.nSubs} subpáginas`, `${p.nPages} páginas, ${p.nSubs} subpáginas`, `${p.nPages} Seiten, ${p.nSubs} Unterseiten`, `${p.nPages} pagine, ${p.nSubs} sottopagine`)
    + (p.fromFull ? '' : ' — ' + tr('sans le fichier complet : pages peut-être incomplètes', 'without the full file: pages may be incomplete', 'sem o ficheiro completo: páginas talvez incompletas', 'sin el archivo completo: páginas quizá incompletas', 'ohne vollständige Datei: Seiten evtl. unvollständig', 'senza il file completo: pagine forse incomplete'))
    : (S.cap ? $('capInfo').textContent : '');
  const cv = $('prev'), ctx = cv.getContext('2d');
  ctx.fillStyle = '#000'; ctx.fillRect(0, 0, cv.width, cv.height);
  if (p) {
    const a = MDT_TT.apercuOf(p.pages);
    if (a) MDT_TT.drawTeletext(ctx, cv.width, cv.height, MDT_TT.gridOf(a, a.p), a.n, false, true);
  }
  document.querySelectorAll('#fEtat .btn').forEach((b) => b.classList.toggle('on', b.dataset.v === S.etat));
}

// ---------- Archives ----------
function ytId(url) {
  if (!url) return null;
  const m = url.match(/youtu\.be\/([A-Za-z0-9_-]{11})/) || url.match(/[?&]v=([A-Za-z0-9_-]{11})/) || url.match(/\/embed\/([A-Za-z0-9_-]{11})/);
  return m ? m[1] : null;
}
function thumb(a) {
  if (a.vignette) return a.vignette;
  const y = ytId(a.lien_yt_odysee) || ytId(a.lien_secondaire);
  return y ? 'https://img.youtube.com/vi/' + y + '/mqdefault.jpg' : null;
}
const dayOf = (d) => (d && /^\d{4}-\d{2}-\d{2}/.test(d) ? Date.UTC(+d.slice(0, 4), +d.slice(5, 7) - 1, +d.slice(8, 10)) / 864e5 : NaN);

function suggestions() {
  if (!S.archives) return [];
  const ch = norm($('fChaine').value.trim()), d0 = dayOf($('fDate').value);
  return S.archives.map((a) => {
    let s = 0;
    const same = !!ch && (a.chaines || []).some((c) => norm(c) === ch);
    if (same) s += 10;
    const dd = Math.abs(dayOf(a.date) - d0);
    if (!isNaN(dd)) s += dd === 0 ? 20 : dd <= 1 ? 12 : dd <= 7 ? 4 : 0;
    let tag = null;
    if (!isNaN(dd) && dd === 0) tag = { t: same ? tr('Même chaîne, même jour', 'Same channel, same day', 'Mesmo canal, mesmo dia', 'Misma cadena, mismo día', 'Gleicher Sender, gleicher Tag', 'Stesso canale, stesso giorno') : tr('Même jour', 'Same day', 'Mesmo dia', 'Mismo día', 'Gleicher Tag', 'Stesso giorno') };
    else if (!isNaN(dd) && dd <= 7 && same) tag = { t: tr(`Même chaîne, à ${dd} j`, `Same channel, ${dd} d away`, `Mesmo canal, a ${dd} d`, `Misma cadena, a ${dd} d`, `Gleicher Sender, ${dd} T entfernt`, `Stesso canale, a ${dd} g`), near: true };
    return { a, s, tag };
  }).filter((x) => x.s >= 12).sort((x, y) => y.s - x.s).slice(0, 12);
}
function bestArchive() {
  const s = suggestions();
  return s.length && s[0].s >= 30 ? s[0].a.id : '';   // même chaîne et même jour : présélectionnée
}

function card(a, on, tag) {
  if (!a) return `<div class="card${on ? ' on' : ''}" data-id=""><div class="th">—</div><div><div class="t1">${esc(tr('Aucune (capture seule)', 'None (standalone capture)', 'Nenhum (captura isolada)', 'Ninguno (captura suelta)', 'Keins (einzelne Aufnahme)', 'Nessuno (solo cattura)'))}</div></div></div>`;
  const th = thumb(a);
  return `<div class="card${on ? ' on' : ''}" data-id="${esc(a.id)}"><div class="th"${th ? ` style="background-image:url('${esc(th)}')"` : ''}>${th ? '' : 'VHS'}</div>` +
    `<div style="min-width:0"><div class="t1">${esc(a.numero || a.id)} <span class="c-dim">${esc((a.chaines || []).join(' / '))} · ${esc(a.date_display || a.date || '?')}</span>${tag ? `<span class="tag${tag.near ? ' near' : ''}">${esc(tag.t)}</span>` : ''}</div>` +
    `<div class="t2">${esc(a.description || a.notes || '')}</div></div></div>`;
}

function renderArchives() {
  const box = $('aList');
  if (!S.user || S.role === 'none') { box.innerHTML = `<div class="hint">${esc(tr('Connecte-toi pour voir les archives.', 'Sign in to see the archives.', 'Inicia sessão para ver os arquivos.', 'Inicia sesión para ver los archivos.', 'Melde dich an, um die Archive zu sehen.', 'Accedi per vedere gli archivi.'))}</div>`; return; }
  if (!S.archives) { box.innerHTML = `<div class="hint">…</div>`; return; }
  let html = card(null, !S.archive);
  const q = norm(S.q.trim());
  if (q) {
    const words = q.split(/\s+/);
    const hits = S.archives.filter((a) => {
      const hay = norm([a.numero, (a.chaines || []).join(' '), a.date, a.date_display, a.description, a.notes].join(' '));
      return words.every((w) => hay.includes(w));
    }).slice(0, 40);
    html += hits.map((a) => card(a, a.id === S.archive)).join('') || `<div class="hint">${esc(tr('Aucune archive trouvée.', 'No archive found.', 'Nenhum arquivo encontrado.', 'Ningún archivo encontrado.', 'Kein Archiv gefunden.', 'Nessun archivio trovato.'))}</div>`;
  } else {
    const sug = suggestions();
    const cur = S.archive && S.archives.find((a) => a.id === S.archive);
    if (cur && !sug.some((x) => x.a.id === S.archive)) html += card(cur, true);
    html += sug.length ? `<div class="group">${esc(up(tr('Suggestions : même chaîne, date proche', 'Suggestions: same channel, close date', 'Sugestões: mesmo canal, data próxima', 'Sugerencias: misma cadena, fecha cercana', 'Vorschläge: gleicher Sender, nahes Datum', 'Suggerimenti: stesso canale, data vicina')))}</div>` + sug.map((x) => card(x.a, x.a.id === S.archive, x.tag)).join('')
      : `<div class="hint">${esc(tr('Pas de suggestion : indique la chaîne et la date, ou cherche l\'archive.', 'No suggestion: fill in the channel and date, or search for the archive.', 'Sem sugestões: indica o canal e a data, ou procura o arquivo.', 'Sin sugerencias: indica la cadena y la fecha, o busca el archivo.', 'Keine Vorschläge: Sender und Datum angeben oder das Archiv suchen.', 'Nessun suggerimento: indica il canale e la data, oppure cerca l\'archivio.'))}</div>`;
  }
  box.innerHTML = html;
}

// ---------- Envoi ----------
function pushId() {
  const C = '-0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ_abcdefghijklmnopqrstuvwxyz';
  let now = Date.now(), id = '';
  for (let i = 0; i < 8; i++) { id = C.charAt(now % 64) + id; now = Math.floor(now / 64); }
  const r = crypto.getRandomValues(new Uint8Array(12));
  for (let i = 0; i < 12; i++) id += C.charAt(r[i] % 64);
  return id;
}

async function send() {
  if (!canSend()) return;
  S.sending = true; S.error = ''; S.sent = null; renderSend();
  const p = S.parsed, id = pushId();
  const meta = {
    id,
    chaine: $('fChaine').value.trim(), date: $('fDate').value || '', heure: $('fTime').value || '',
    service: $('fService').value.trim(), archive_id: S.archive || '', etat: S.etat || '', notes: $('fNotes').value.trim(),
    source: S.files.join(' + '), via: 'TXT-DIRECT', norme: p.norme, nb_pages: p.nPages, nb_subpages: p.nSubs, apercu: MDT_TT.apercuOf(p.pages),
    uid: S.user.uid, created_at: Date.now(),
  };
  if (p.antiope) meta.services = p.services;
  try {
    await db('PUT', 'teletext/' + id, meta);
    try {
      const gz = await MDT_TT.gzipJSON(p.pages);
      const tok = await idToken();
      let r;
      try {
        r = await http('POST', CFG.site + '/api/teletext.php?id=' + encodeURIComponent(id),
          { Authorization: 'Bearer ' + tok, 'Content-Type': 'application/octet-stream' }, gz);
      } catch (e) { throw new Error('store-unreachable'); }
      const out = r.json() || {};
      if (r.status !== 200 || !out.ok) throw new Error('store-' + (out.error || r.status));
    } catch (e) {
      await db('DELETE', 'teletext/' + id).catch(() => {});
      throw e;
    }
    const c = S.contrib;
    await db('POST', 'activity_log', {
      entityType: 'teletext', entityId: id,
      entityNom: (meta.chaine || meta.service || 'Télétexte') + (meta.date ? ' ' + meta.date : ''),
      action: 'create', uid: S.user.uid,
      name: c ? (c.pseudo || c.nom || S.user.email) : (S.user.name || S.user.email),
      photoURL: c ? (c.photoURL || '') : (S.user.picture || ''),
      timestamp: Date.now(), via: 'TXT-DIRECT',
    }).catch(() => {});
    S.sent = { id, url: CFG.site + '/teletexte.html?id=' + encodeURIComponent(id) };
  } catch (e) {
    S.error = errText(e);
  }
  S.sending = false; renderSend();
}

function canSend() { return !!(S.user && S.role !== 'none' && S.role && S.parsed && !S.sending); }

function renderSend() {
  $('btnSend').disabled = !canSend() || !!S.sent;
  const m = $('sendMsg');
  if (S.sending) m.innerHTML = `<span class="c-yellow">${esc(tr('Envoi en cours…', 'Uploading…', 'A enviar…', 'Enviando…', 'Wird hochgeladen…', 'Invio in corso…'))}</span>`;
  else if (S.sent) m.innerHTML = `<span class="ok">${esc(tr('Capture envoyée à la Machine du Temps.', 'Capture uploaded to the Machine du Temps.', 'Captura enviada para a Machine du Temps.', 'Captura enviada a la Machine du Temps.', 'Aufnahme an die Machine du Temps gesendet.', 'Cattura inviata alla Machine du Temps.'))}</span> <a id="openSent">${esc(tr('Ouvrir la page', 'Open the page', 'Abrir a página', 'Abrir la página', 'Seite öffnen', 'Apri la pagina'))}</a>`;
  else if (S.error) m.innerHTML = `<span class="err">${esc(S.error)}</span>`;
  else if (!S.user) m.innerHTML = `<span class="hint">${esc(tr('Connecte d\'abord ton compte.', 'Connect your account first.', 'Liga primeiro a tua conta.', 'Conecta primero tu cuenta.', 'Verbinde zuerst dein Konto.', 'Collega prima il tuo account.'))}</span>`;
  else if (!S.parsed) m.innerHTML = `<span class="hint">${esc(tr('Choisis une capture.', 'Pick a capture.', 'Escolhe uma captura.', 'Elige una captura.', 'Wähle eine Aufnahme.', 'Scegli una cattura.'))}</span>`;
  else m.innerHTML = '';
  const o = $('openSent'); if (o) o.onclick = () => bridge('openURL', { url: S.sent.url });
}

// ---------- Démarrage ----------
$('btnLogin').onclick = signIn;
$('btnLogout').onclick = signOut;
$('btnRescan').onclick = loadCaptures;
$('btnPick').onclick = async () => {
  const c = await bridge('pickT42').catch(() => null);
  if (!c) return;
  const g = groupCaptures([c])[0];      // dans la liste, la bande peut avoir aussi l'autre norme
  selectCapture(S.captures.find((x) => x.key === g.key) || g);
};
$('fQual').onchange = changeQuality;
$('fWhat').onchange = changeWhat;
$('btnSend').onclick = send;
$('aSearch').oninput = (e) => { S.q = e.target.value; renderArchives(); };
$('aList').onclick = (e) => { const c = e.target.closest('.card'); if (!c) return; S.archive = c.dataset.id; S.touched = true; renderArchives(); };
document.querySelectorAll('#fEtat .btn').forEach((b) => { b.onclick = () => { S.etat = S.etat === b.dataset.v ? '' : b.dataset.v; S.touched = true; renderCapture(); }; });
['fChaine', 'fDate'].forEach((id) => $(id).addEventListener('change', () => { if (!S.q) renderArchives(); }));
['fChaine', 'fDate', 'fTime', 'fService', 'fNotes'].forEach((id) => $(id).addEventListener('input', () => { S.touched = true; if (S.sent) { S.sent = null; renderSend(); } }));

(async () => {
  try { const e = await bridge('env'); setLang(e.lang || 0); } catch (e) { setLang(0); }
  try { await document.fonts.load('20px Bedstead'); } catch (e) { /* police facultative */ }
  renderCapture();
  loadCaptures();
  const rt = await bridge('secretGet').catch(() => null);
  if (rt) startSession(rt); else { renderAccount(); renderArchives(); renderSend(); }
})();
