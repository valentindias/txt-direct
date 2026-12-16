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
