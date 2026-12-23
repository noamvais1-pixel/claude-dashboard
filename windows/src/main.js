'use strict';
// Claude Dashboard (Windows / cross-platform edition): a small always-on-top pill that
// shows your Claude desktop sessions and lets you type to them.
const { app, BrowserWindow, ipcMain, screen, shell, dialog, Tray, Menu, nativeImage } = require('electron');
const fs = require('fs');
const path = require('path');
const S = require('./core/sessions');
const T = require('./core/transcript');
const U = require('./core/unshipped');
const X = require('./core/extras');
const M = require('./core/sender');
const demo = require('./demo');

const args = process.argv.slice(app.isPackaged ? 1 : 2);
const snapshotDir = args[0] === '--snapshot' ? path.resolve(args[1] || '.') : null;
if (!snapshotDir && !app.requestSingleInstanceLock()) app.quit();

// ---- settings (position, pins) -------------------------------------------------
const configFile = () => path.join(app.getPath('userData'), 'config.json');
let config = { x: null, y: null, pins: [] };
function loadConfig() { try { config = { ...config, ...JSON.parse(fs.readFileSync(configFile(), 'utf8')) }; } catch { /* first run */ } }
function saveConfig() { try { fs.mkdirSync(path.dirname(configFile()), { recursive: true }); fs.writeFileSync(configFile(), JSON.stringify(config, null, 2)); } catch { /* ignore */ } }

// ---- state ---------------------------------------------------------------------
let win = null, tray = null;
let sessions = [], folderError = null;
const snapshots = new Map();               // sessionId -> { latestReply, pendingAsk }
const chats = new Map();                   // sessionId -> { sending, note, noteIsError, sentAt, sentText, reply }
const changes = new X.StatusChanges();
const cache = new T.Cache();
let flashSeq = 0, justFinished = new Set();
let lastStateJSON = '';

function readAll() {
  const r = S.read();
  sessions = r.sessions; folderError = r.folderError;
  if (changes.update(sessions).size > 0) flashSeq++;
  justFinished = changes.justFinished();
  const pins = new Set(config.pins);
  for (const s of sessions) {
    if (s.status === S.STATUS.idle && !justFinished.has(s.sessionId) && !pins.has(X.pinKey(s)) && s.sessionId !== openCard) continue;
    const snap = cache.read(s.sessionId, s.cwd);
    if (snap) snapshots.set(s.sessionId, snap);
  }
  pollReplies();
  push();
}

let openCard = null;   // told by the renderer, so idle open cards get their transcript read

function isUnshipped(s) {
  if (s.status === S.STATUS.idle) return false;
  const snap = snapshots.get(s.sessionId);
  if (!snap) return false;
  if (snap.latestReply && U.says(snap.latestReply.text)) return true;
  return s.status === S.STATUS.needsYou && !!snap.pendingAsk && U.asks(snap.pendingAsk.summary);
}

function state() {
  const pins = new Set(config.pins);
  const list = sessions.map((s) => {
    const snap = snapshots.get(s.sessionId) || {};
    return {
      sessionId: s.sessionId, name: s.name, folder: S.projectFolder(s.cwd), status: s.status,
      statusSince: s.statusSince, pinned: pins.has(X.pinKey(s)), finished: justFinished.has(s.sessionId),
      unshipped: isUnshipped(s), reply: snap.latestReply ? snap.latestReply.text : null,
      ask: snap.pendingAsk ? snap.pendingAsk.summary : null, canJump: !!S.jumpURL(s),
    };
  });
  const red = list.filter((s) => s.unshipped).length;
  const c = S.counts(sessions);
  const ship = new Set(list.filter((s) => s.unshipped).map((s) => s.sessionId));
  const pill = {
    working: sessions.filter((s) => s.status === S.STATUS.working && !ship.has(s.sessionId)).length,
    needsYou: sessions.filter((s) => s.status === S.STATUS.needsYou && !ship.has(s.sessionId)).length,
    ship: red, idle: c.idle,
    finished: list.filter((s) => s.status === S.STATUS.idle && s.finished).length,
  };
  const ch = {};
  for (const [id, v] of chats) ch[id] = { sending: v.sending, note: v.note, noteIsError: v.noteIsError, reply: v.reply ? v.reply.text : null, awaiting: !!v.sentAt };
  const recent = X.recentFolders(sessions).slice(0, 8).map((p) => ({ path: p, name: S.projectFolder(p) }));
  return { sessions: list, pill, folderError, chats: ch, flashSeq, recentFolders: recent, quickReplies: X.QUICK_REPLIES };
}

function push() {
  if (!win || win.isDestroyed()) return;
  const st = state();
  const json = JSON.stringify(st);
  if (json === lastStateJSON) return;
  lastStateJSON = json;
  win.webContents.send('state', st);
}

// ---- sending -------------------------------------------------------------------
function setChat(id, patch) { chats.set(id, { ...(chats.get(id) || {}), ...patch }); push(); }

async function send(sessionId, text) {
  const s = sessions.find((x) => x.sessionId === sessionId);
  const t = String(text || '').trim();
  if (!s || !t) return;
  if (s.status === S.STATUS.needsYou) return setChat(sessionId, { note: M.FAIL.needsYou, noteIsError: true });
  if ((chats.get(sessionId) || {}).sending) return;
  setChat(sessionId, { sending: true, note: 'Sending…', noteIsError: false });
  const sentAt = Date.now();
  const fail = await M.send(t, s);
  if (fail) setChat(sessionId, { sending: false, note: M.FAIL[fail] + ' Open it in Claude instead?', noteIsError: true });
  else setChat(sessionId, { sending: false, note: 'Sent · waiting for the reply…', noteIsError: false, sentAt, sentText: t, reply: null });
}

function pollReplies() {
  for (const [id, c] of chats) {
    if (!c.sentAt) continue;
    const s = sessions.find((x) => x.sessionId === id);
    if (!s) { chats.set(id, { ...c, sentAt: null, note: 'This session has ended.' }); continue; }
    const r = cache.replyTo(c.sentText, id, s.cwd, c.sentAt);
    const busy = s.status === S.STATUS.working;
    const next = { ...c };
    if (r) { next.reply = r; next.note = busy ? 'Replying…' : 'Reply'; }
    if ((r && !busy) || Date.now() - c.sentAt > 30 * 60 * 1000) next.sentAt = null;
    chats.set(id, next);
  }
}

function jump(sessionId) {
  const s = sessions.find((x) => x.sessionId === sessionId);
  const url = s && S.jumpURL(s);
  if (url) { shell.openExternal(url); setChat(sessionId, { note: 'Opened in Claude', noteIsError: false }); }
  else setChat(sessionId, { note: "This session has no link to open in Claude", noteIsError: true });
}

function newSession(folder) {
  const url = X.newSessionURL(folder);
  if (url) { shell.openExternal(url); win && win.webContents.send('collapse'); }
}

// ---- window: size, position, dragging -----------------------------------------
let pillWidth = 0, expanded = false, size = { width: 260, height: 60 };

function topLeft() {
  const area = screen.getPrimaryDisplay().workArea;
  if (config.x == null || config.y == null) return { x: area.x + area.width - 320, y: area.y + 12 };
  return { x: config.x, y: config.y };
}

function growLeft() {
  const p = topLeft();
  const d = screen.getDisplayNearestPoint({ x: p.x + 1, y: p.y + 1 }).workArea;
  return p.x + Math.max(pillWidth, 140) / 2 > d.x + d.width / 2;
}

function place() {
  if (!win) return;
  const p = topLeft();
  const left = expanded && growLeft() && pillWidth ? p.x + pillWidth - size.width : p.x;
  const d = screen.getDisplayNearestPoint({ x: p.x + 1, y: p.y + 1 }).workArea;
  const x = Math.round(Math.min(Math.max(left, d.x), d.x + d.width - size.width));
  const y = Math.round(Math.min(Math.max(p.y, d.y), d.y + d.height - Math.min(size.height, d.height)));
  win.setBounds({ x, y, width: Math.ceil(size.width), height: Math.ceil(size.height) });
  win.webContents.send('grow-left', growLeft());
}

let drag = null;
function dragStart() {
  if (!win) return;
  const c = screen.getCursorScreenPoint(), b = win.getBounds();
  drag = { cx: c.x, cy: c.y, bx: b.x, by: b.y, moved: 0, timer: setInterval(() => {
    const n = screen.getCursorScreenPoint();
    const dx = n.x - drag.cx, dy = n.y - drag.cy;
    drag.moved = Math.max(drag.moved, Math.hypot(dx, dy));
    if (drag.moved >= 4) win.setPosition(drag.bx + dx, drag.by + dy);
  }, 16) };
}
function dragEnd() {
  if (!drag) return 0;
  clearInterval(drag.timer);
  const moved = drag.moved;
  if (moved >= 4) {
    const b = win.getBounds();
    const anchoredRight = expanded && growLeft() && pillWidth;
    config.x = anchoredRight ? b.x + b.width - pillWidth : b.x; config.y = b.y;
    saveConfig(); place();
  }
  drag = null;
  return moved;
}

// ---- tray ----------------------------------------------------------------------
function trayMenu() {
  const login = app.getLoginItemSettings().openAtLogin;
  return Menu.buildFromTemplate([
    { label: 'Show the pill', click: () => { win.showInactive(); } },
    { label: 'Refresh', click: readAll },
    { type: 'separator' },
    { label: 'Start at login', type: 'checkbox', checked: login, click: (i) => app.setLoginItemSettings({ openAtLogin: i.checked }) },
    { type: 'separator' },
    { label: 'Quit Claude Dashboard', click: () => app.quit() },
  ]);
}

// ---- start ---------------------------------------------------------------------
function createWindow() {
  win = new BrowserWindow({
    width: size.width, height: size.height, frame: false, transparent: true, resizable: false,
    alwaysOnTop: true, skipTaskbar: true, hasShadow: false, show: false, fullscreenable: false,
    maximizable: false, minimizable: false, backgroundColor: '#00000000', title: 'Claude Dashboard',
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: true, sandbox: true },
  });
  win.setAlwaysOnTop(true, 'floating');
  win.setVisibleOnAllWorkspaces(true, { visibleOnFullScreen: true });
  if (process.env.CD_DEBUG) win.webContents.on('console-message', (e) => console.log('page:', e.message || e));
  win.loadFile(path.join(__dirname, 'renderer', 'index.html'));
  win.webContents.on('did-finish-load', () => { lastStateJSON = ''; push(); });   // send the current state to a fresh page
  win.once('ready-to-show', () => { place(); win.showInactive(); });
  // Keep it on screen after sleep, lock or a display change.
  setInterval(() => { if (win && !win.isDestroyed() && !win.isVisible()) win.showInactive(); }, 2000);
  screen.on('display-metrics-changed', place);
  screen.on('display-removed', place);
}

ipcMain.on('resize', (_e, r) => { size = { width: r.width, height: r.height }; expanded = !!r.expanded; if (!expanded) pillWidth = r.width; place(); });
ipcMain.on('drag-start', dragStart);
ipcMain.handle('drag-end', () => dragEnd());
ipcMain.on('send', (_e, id, text) => send(id, text));
ipcMain.on('jump', (_e, id) => jump(id));
ipcMain.on('open-card', (_e, id) => { openCard = id || null; if (id) readAll(); });
ipcMain.on('pin', (_e, id) => {
  const s = sessions.find((x) => x.sessionId === id); if (!s) return;
  const k = X.pinKey(s);
  config.pins = config.pins.includes(k) ? config.pins.filter((p) => p !== k) : [...config.pins, k];
  saveConfig(); readAll();
});
ipcMain.on('new-session', (_e, folder) => newSession(folder));
ipcMain.on('choose-folder', async () => {
  const r = await dialog.showOpenDialog(win, { title: 'Choose a project folder for the new Claude session', buttonLabel: 'Start session here', properties: ['openDirectory'] });
  if (!r.canceled && r.filePaths[0]) newSession(r.filePaths[0]);
});
ipcMain.on('menu', () => trayMenu().popup({ window: win }));
ipcMain.on('quit', () => app.quit());

app.whenReady().then(async () => {
  if (snapshotDir) return snapshot();
  loadConfig();
  if (process.platform === 'darwin' && app.dock) app.dock.hide();
  createWindow();
  const icon = nativeImage.createFromPath(path.join(__dirname, '..', 'build', 'tray.png'));
  tray = new Tray(icon.isEmpty() ? nativeImage.createEmpty() : icon);
  tray.setToolTip('Claude Dashboard');
  tray.setContextMenu(trayMenu());
  tray.on('click', () => win.showInactive());
  readAll();
  try { fs.watch(S.defaultDir(), () => setTimeout(readAll, 50)); } catch { /* folder may not exist yet */ }
  setInterval(readAll, 1000);
});
app.on('second-instance', () => win && win.showInactive());
app.on('window-all-closed', () => app.quit());

// ---- snapshot (renders sample data to PNG files; used for docs and checks) ------
async function snapshot() {
  fs.mkdirSync(snapshotDir, { recursive: true });
  const w = new BrowserWindow({ width: 700, height: 1100, show: false, frame: false, transparent: false, backgroundColor: '#1c1d22',
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: true, sandbox: true, offscreen: false } });
  w.webContents.on('console-message', (e) => console.log('page:', e.message || e));
  await w.loadFile(path.join(__dirname, 'renderer', 'index.html'), { query: { snapshot: '1' } });
  const d = demo.state();
  for (const [file, view] of [['pill.png', { expanded: false }], ['cards.png', { expanded: true }], ['cards-open.png', { expanded: true, openCard: 'w3' }]]) {
    w.webContents.send('state', d);
    w.webContents.send('view', view);
    await new Promise((r) => setTimeout(r, 400));
    const rect = await w.webContents.executeJavaScript('(() => { const r = document.getElementById("root").getBoundingClientRect(); return { x: 0, y: 0, width: Math.ceil(r.width), height: Math.ceil(r.height) }; })()');
    const img = await w.webContents.capturePage(rect);
    fs.writeFileSync(path.join(snapshotDir, file), img.toPNG());
    console.log('wrote', file, rect.width + 'x' + rect.height);
  }
  app.quit();
}
