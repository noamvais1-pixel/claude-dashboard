'use strict';
const { STATUS, projectFolder, projectPath, isChat } = require('./sessions');

const QUICK_REPLIES = ['Continue', 'Yes, go ahead', 'Commit it', 'Merge it'];
const FINISHED_FOR_MS = 5 * 60 * 1000;

/** Notices sessions that just finished (working -> idle) and ones that just started waiting. */
class StatusChanges {
  constructor() { this.last = new Map(); this.primed = false; this.finishedAt = new Map(); }
  /** Returns the ids that just turned "needs you" (none on the first reading). */
  update(sessions, now = Date.now()) {
    const newly = new Set();
    for (const s of sessions) {
      const before = this.last.get(s.sessionId);
      if (this.primed && s.status === STATUS.needsYou && before !== STATUS.needsYou) newly.add(s.sessionId);
      if (this.primed && s.status === STATUS.idle && before === STATUS.working) this.finishedAt.set(s.sessionId, now);
      if (s.status !== STATUS.idle) this.finishedAt.delete(s.sessionId);
    }
    const ids = new Set(sessions.map((s) => s.sessionId));
    for (const [id, at] of this.finishedAt) if (!ids.has(id) || now - at >= FINISHED_FOR_MS) this.finishedAt.delete(id);
    this.last = new Map(sessions.map((s) => [s.sessionId, s.status]));
    this.primed = true;
    return newly;
  }
  justFinished(now = Date.now()) {
    return new Set([...this.finishedAt].filter(([, at]) => now - at < FINISHED_FOR_MS).map(([id]) => id));
  }
}

function fold(s) { return String(s).normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase(); }

/** Search box: every word must appear in the name or the project folder (case and accents ignored). */
function matches(s, query) {
  const words = fold(query).trim().split(/\s+/).filter(Boolean);
  const hay = [fold(s.name), fold(projectFolder(s.cwd))];
  return words.every((w) => hay.some((h) => h.includes(w)));
}

/** Pins remember the desktop session id, which stays the same when Claude restarts. */
function pinKey(s) { return s.hostSessionId || s.sessionId; }

/** Project folders of the current sessions, most recently active first (chats left out). */
function recentFolders(sessions) {
  const seen = new Set();
  return [...sessions].filter((s) => !isChat(s.cwd))
    .sort((a, b) => (b.statusSince ?? 0) - (a.statusSince ?? 0))
    .map((s) => projectPath(s.cwd))
    .filter((p) => !seen.has(p) && seen.add(p));
}

/** The link Claude desktop's own "New Claude Code Session Here" action opens. */
function newSessionURL(folder) {
  if (!/^(\/|[A-Za-z]:[\\/]|\\\\)/.test(String(folder || ''))) return null;
  return 'claude://code/new?folder=' + encodeURIComponent(folder).replace(/[!'()*]/g, (c) => '%' + c.charCodeAt(0).toString(16).toUpperCase());
}

module.exports = { QUICK_REPLIES, FINISHED_FOR_MS, StatusChanges, matches, pinKey, recentFolders, newSessionURL };
