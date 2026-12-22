'use strict';
// Reads Claude's session files (~/.claude/sessions/<pid>.json) and keeps the live ones.
const fs = require('fs');
const path = require('path');
const os = require('os');
const proc = require('./process');

const STATUS = { needsYou: 0, working: 1, idle: 2 };
const LABEL = ['needs you', 'working', 'idle'];

function defaultDir() { return path.join(os.homedir(), '.claude', 'sessions'); }

function statusOf(raw) {
  if (raw === 'waiting') return STATUS.needsYou;
  if (raw === 'busy') return STATUS.working;
  return STATUS.idle;
}

/** Path with forward slashes, so the same rules work on Windows and Mac. */
function slashes(p) { return String(p || '').replace(/\\/g, '/'); }

function projectPath(cwd) {
  let p = String(cwd || '');
  for (const marker of ['/.claude/worktrees/', '/.worktrees/', '\\.claude\\worktrees\\', '\\.worktrees\\']) {
    const i = p.indexOf(marker);
    if (i >= 0) p = p.slice(0, i);
  }
  return p;
}

function isChat(cwd) { return slashes(cwd).includes('/Claude/scratch-workspaces/'); }

/** The folder name shown on a card: the project, not the worktree; "Chat" for Claude chats. */
function projectFolder(cwd) {
  if (isChat(cwd)) return 'Chat';
  const p = slashes(projectPath(cwd)).replace(/\/+$/, '');
  const last = p.split('/').pop();
  return last || p;
}

function durationText(seconds) {
  const s = Math.max(0, Math.floor(seconds));
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60);
  if (m < 60) return `${m}m`;
  const h = Math.floor(m / 60);
  if (h < 24) return m % 60 === 0 ? `${h}h` : `${h}h ${m % 60}m`;
  return `${Math.floor(h / 24)}d`;
}

function isSessionFileName(name) { return /^\d+\.json$/.test(name); }

/** One session file -> session, or null when required fields are missing. */
function parse(text) {
  let o;
  try { o = JSON.parse(text); } catch { return null; }
  if (!o || typeof o !== 'object') return null;
  if (typeof o.pid !== 'number' || typeof o.sessionId !== 'string' || !o.sessionId || typeof o.cwd !== 'string') return null;
  const sinceMs = typeof o.statusUpdatedAt === 'number' ? o.statusUpdatedAt : (typeof o.updatedAt === 'number' ? o.updatedAt : null);
  const name = typeof o.name === 'string' && o.name.trim() ? o.name.trim() : projectFolder(o.cwd);
  return {
    pid: o.pid, sessionId: o.sessionId,
    hostSessionId: typeof o.hostSessionId === 'string' ? o.hostSessionId : null,
    name, cwd: o.cwd, status: statusOf(o.status), rawStatus: o.status ?? null,
    statusSince: sinceMs, procStart: typeof o.procStart === 'string' ? o.procStart : null,
    socketPath: typeof o.messagingSocketPath === 'string' ? o.messagingSocketPath : null,
    pidDomain: typeof o.pidDomain === 'string' ? o.pidDomain : null,
  };
}

/** needs-you, working, idle; newest change first inside a group. */
function sorted(list) {
  return [...list].sort((a, b) =>
    a.status - b.status || (b.statusSince ?? 0) - (a.statusSince ?? 0) || (a.sessionId < b.sessionId ? -1 : 1));
}

/** Reads every session file; drops files whose process is gone or was reused. */
function read(dir = defaultDir(), checker = proc.defaultChecker) {
  let names;
  try { names = fs.readdirSync(dir); } catch { return { sessions: [], unreadable: [], dead: [], folderError: "Can't read sessions" }; }
  const sessions = [], unreadable = [], dead = [];
  for (const name of names.sort()) {
    if (!isSessionFileName(name)) continue;
    let s;
    try { s = parse(fs.readFileSync(path.join(dir, name), 'utf8')); } catch { s = null; }
    if (!s) { unreadable.push(name); continue; }
    if (!checker.isSameProcess(s.pid, s.procStart)) { dead.push(name); continue; }
    sessions.push(s);
  }
  return { sessions: sorted(sessions), unreadable, dead, folderError: null };
}

function counts(list) {
  const c = { needsYou: 0, working: 0, idle: 0 };
  for (const s of list) c[['needsYou', 'working', 'idle'][s.status]]++;
  return c;
}

/** Deep link that opens the session in Claude desktop. */
function jumpURL(s) {
  const h = s.hostSessionId;
  if (!h || !/^[A-Za-z0-9_-]+$/.test(h)) return null;
  return `claude://code/continue?session=${h}`;
}

module.exports = { STATUS, LABEL, defaultDir, statusOf, parse, read, sorted, counts, projectFolder, projectPath, isChat, durationText, isSessionFileName, jumpURL, slashes };
