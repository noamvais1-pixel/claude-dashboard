'use strict';
// Is a pid still the process that wrote the session file? (pids get reused.)
const { execFileSync } = require('child_process');

const MONTHS = { Jan: 0, Feb: 1, Mar: 2, Apr: 3, May: 4, Jun: 5, Jul: 6, Aug: 7, Sep: 8, Oct: 9, Nov: 10, Dec: 11 };

/** "Wed Dec 16 18:06:54 2026" -> ms. `utc` true for Claude's procStart, false for `ps` output. */
function parseCDate(text, utc) {
  const m = /^\w{3}\s+(\w{3})\s+(\d{1,2})\s+(\d{2}):(\d{2}):(\d{2})\s+(\d{4})$/.exec(String(text || '').trim());
  if (!m || !(m[1] in MONTHS)) return null;
  const args = [Number(m[6]), MONTHS[m[1]], Number(m[2]), Number(m[3]), Number(m[4]), Number(m[5])];
  return utc ? Date.UTC(...args) : new Date(...args).getTime();
}

/** procStart in a form we can read: the C date above, or an ISO date. */
function parseProcStart(text) {
  const c = parseCDate(text, true);
  if (c != null) return c;
  const iso = Date.parse(String(text || ''));
  return Number.isFinite(iso) ? iso : null;
}

function isAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try { process.kill(pid, 0); return true; } catch (e) { return e.code === 'EPERM'; }
}

/** Start times in ms, by pid. A start time never changes, so it is looked up once. */
const cache = new Map();
const pending = new Map();
const { execFile } = require('child_process');

const PS_FORMAT = "yyyy-MM-ddTHH:mm:ss.fffZ";
function psArgs(pid) {
  return ['-NoProfile', '-NonInteractive', '-Command',
    `(Get-Process -Id ${Number(pid)}).StartTime.ToUniversalTime().ToString('${PS_FORMAT}')`];
}

/** Looks the start time up (PowerShell on Windows, ps elsewhere) without blocking. */
function startTimeAsync(pid) {
  if (cache.has(pid)) return Promise.resolve(cache.get(pid));
  if (pending.has(pid)) return pending.get(pid);
  const p = new Promise((resolve) => {
    const win = process.platform === 'win32';
    const cmd = win ? 'powershell.exe' : 'ps';
    const args = win ? psArgs(pid) : ['-o', 'lstart=', '-p', String(Number(pid))];
    execFile(cmd, args, { encoding: 'utf8', windowsHide: true, timeout: 20000 }, (err, out) => {
      pending.delete(pid);
      let t = null;
      if (!err) {
        const text = String(out).trim();
        t = win ? Date.parse(text) : parseCDate(text.replace(/\s+/g, ' '), false);
        if (!Number.isFinite(t)) t = null;
      }
      if (t != null) cache.set(pid, t);
      resolve(t);
    });
  });
  pending.set(pid, p);
  return p;
}

/**
 * Start time of a live process in ms, or null while unknown. On Mac and Linux it is
 * read right away; on Windows (PowerShell is slow to start) it is looked up in the
 * background and is known from the next reading on.
 */
function startTime(pid) {
  if (cache.has(pid)) return cache.get(pid);
  if (process.platform === 'win32') { startTimeAsync(pid); return null; }
  try {
    const out = execFileSync('ps', ['-o', 'lstart=', '-p', String(Number(pid))], { encoding: 'utf8', timeout: 2000 });
    const t = parseCDate(out.trim().replace(/\s+/g, ' '), false);
    if (t != null) cache.set(pid, t);
    return t;
  } catch { return null; }
}

/**
 * True when `pid` is alive and, where both times can be read, started when the
 * session file says (2 s slack). If a time can't be read (an unfamiliar format on
 * Windows), a live pid is accepted for showing; sending makes its own checks.
 */
function isSameProcess(pid, procStart, st = startTime) {
  if (!isAlive(pid)) return false;
  const recorded = parseProcStart(procStart);
  const actual = st(pid);
  if (recorded == null || actual == null) return true;
  if (Math.abs(recorded - actual) <= 2000) { cache.set(pid, actual); return true; }
  cache.delete(pid);           // maybe the pid was reused: look again next time
  return false;
}

const defaultChecker = { isSameProcess: (pid, ps) => isSameProcess(pid, ps), isAlive };

module.exports = { parseCDate, parseProcStart, isAlive, startTime, startTimeAsync, isSameProcess, defaultChecker };
