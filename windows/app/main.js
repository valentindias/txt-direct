// TXT-DIRECT pour Windows — processus principal : fenêtre 4:3 et dialogues système.
// Toute la logique (capture, décodage, interface) est dans la page (renderer.js).
'use strict';
const { app, BrowserWindow, ipcMain, dialog, shell, Menu } = require('electron');
const path = require('path');

let win;
app.whenReady().then(() => {
  Menu.setApplicationMenu(null);
  win = new BrowserWindow({
    width: 1280, height: 960, minWidth: 1066, minHeight: 800,
    backgroundColor: '#000000', title: 'TXT-DIRECT', show: false,
    icon: path.join(__dirname, 'icon.png'),
    webPreferences: { nodeIntegration: true, contextIsolation: false, backgroundThrottling: false, spellcheck: false },
  });
  win.setAspectRatio(4 / 3);
  win.once('ready-to-show', () => win.show());
  win.loadFile('index.html');
});
app.on('window-all-closed', () => app.quit());

// Ressources : <app>/resources/res une fois empaqueté, ../res-dev en développement
ipcMain.handle('paths', () => ({
  res: app.isPackaged ? path.join(process.resourcesPath, 'res') : path.join(__dirname, '..', 'res-dev'),
  videos: app.getPath('videos'), temp: app.getPath('temp'), userData: app.getPath('userData'),
  version: app.getVersion(), platform: process.platform,
}));
ipcMain.handle('open-dialog', (_e, opts) => dialog.showOpenDialog(win, opts));
ipcMain.handle('save-dialog', (_e, opts) => dialog.showSaveDialog(win, opts));
ipcMain.handle('open-path', (_e, p) => shell.openPath(p));
ipcMain.handle('show-item', (_e, p) => shell.showItemInFolder(p));
ipcMain.handle('open-external', (_e, u) => shell.openExternal(u));
ipcMain.on('toggle-devtools', () => win && win.webContents.toggleDevTools());

// ---------- Onglet MDT : connexion, coffre, réseau (pour mdt-panel/mdt.js) ----------
const http = require('http');
const fs = require('fs');
const crypto = require('crypto');
const { safeStorage } = require('electron');

// Seuls ces serveurs peuvent être appelés par l'onglet MDT.
const MDT_HOSTS = ['securetoken.googleapis.com', 'vdias-machine-du-temps-default-rtdb.europe-west1.firebasedatabase.app', 'www.valentindias.fr'];

ipcMain.handle('mdt-http', async (_e, a) => {
  const u = new URL(a.url);
  if (u.protocol !== 'https:' || !MDT_HOSTS.includes(u.hostname)) throw new Error('host');
  const r = await fetch(u, { method: a.method || 'GET', headers: a.headers || {},
    body: a.body ? Buffer.from(a.body, 'base64') : undefined, signal: AbortSignal.timeout(120000) });
  return { status: r.status, body: Buffer.from(await r.arrayBuffer()).toString('base64') };
});

// Clé de session chiffrée par le système (DPAPI sous Windows, trousseau/libsecret sous Linux).
const mdtSecretFile = () => path.join(app.getPath('userData'), 'mdt-session.bin');
ipcMain.handle('mdt-secret', (_e, op, value) => {
  const f = mdtSecretFile();
  if (op === 'get') {
    try { return safeStorage.decryptString(fs.readFileSync(f)); } catch (_) { return null; }
  }
  if (op === 'set') {
    if (!safeStorage.isEncryptionAvailable()) throw new Error('coffre indisponible');
    fs.writeFileSync(f, safeStorage.encryptString(String(value)), { mode: 0o600 });
    return true;
  }
  try { fs.unlinkSync(f); } catch (_) {}
  return true;
});

// Connexion : petit serveur local le temps que l'utilisateur valide dans son navigateur (5 min max).
let mdtLoginServer = null;
ipcMain.handle('mdt-login', (_e, url) => new Promise((resolve, reject) => {
  if (!/^https:\/\/www\.valentindias\.fr\//.test(url)) { reject(new Error('url')); return; }
  if (mdtLoginServer) { try { mdtLoginServer.close(); } catch (_) {} }
  const state = crypto.randomBytes(24).toString('hex');
  const page = fs.readFileSync(path.join(__dirname, 'mdt-panel', 'callback.html'));
  let finished = false;
  const finish = (err, rt) => {
    if (finished) return; finished = true; clearTimeout(timer);
    setTimeout(() => { try { srv.close(); } catch (_) {} }, 1000);
    mdtLoginServer = null;
    if (err) reject(err); else { resolve(rt); if (win) { if (win.isMinimized()) win.restore(); win.focus(); } }
  };
  const srv = http.createServer((req, res) => {
    const u = new URL(req.url, 'http://127.0.0.1');
    if (req.method === 'GET' && u.pathname === '/callback') {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer' });
      res.end(page); return;
    }
    if (req.method === 'POST' && u.pathname === '/token') {
      let body = '';
      req.on('data', (c) => { body += c; if (body.length > 20000) req.destroy(); });
      req.on('end', () => {
        let j = {}; try { j = JSON.parse(body); } catch (_) {}
        const ok = typeof j.state === 'string' && j.state.length === state.length &&
          crypto.timingSafeEqual(Buffer.from(j.state), Buffer.from(state)) && typeof j.rt === 'string' && j.rt.length > 20;
        res.writeHead(ok ? 200 : 400, { 'Content-Type': 'text/plain' }); res.end(ok ? 'ok' : 'no');
        if (ok) finish(null, j.rt);
      });
      return;
    }
    res.writeHead(404); res.end();
  });
  const timer = setTimeout(() => finish(new Error('timeout')), 5 * 60 * 1000);
  srv.on('error', (e) => finish(e));
  srv.listen(0, '127.0.0.1', () => {
    mdtLoginServer = srv;
    shell.openExternal(`${url}?port=${srv.address().port}&state=${state}`);
  });
}));
