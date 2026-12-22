'use strict';
// Sends a message to a live session over its messaging socket (a Unix socket on
// Mac/Linux, a named pipe on Windows). Right before sending it re-reads the session
// file and checks the pid, its start and the session id, so a message can never
// reach a different session that reused the pid.
const fs = require('fs');
const path = require('path');
const net = require('net');
const os = require('os');
const sessions = require('./sessions');
const proc = require('./process');

const FAIL = {
  sessionGone: 'This session has ended.',
  sessionChanged: 'This session changed; not sent.',
  noSocket: "This session can't take messages from outside.",
  noKey: "Couldn't find this session's key; not sent.",
  connectFailed: "Couldn't reach the session; not sent.",
  writeFailed: 'Sending was cut off; it may not have arrived.',
  emptyMessage: 'Type a message first.',
  needsYou: 'This session is waiting for you in Claude; answer it there.',
};

/** Only Claude's own socket folder (or a named pipe), named after this pid. */
function isAllowedSocketPath(p, pid) {
  const s = String(p || '');
  if (/^\\\\[.?]\\pipe\\/i.test(s)) return new RegExp(`(^|[^0-9])${pid}([^0-9]|$)`).test(s.slice(9));
  const m = /^(\/private)?\/tmp\/cc-socks(-\d+)?\/(\d+)\.sock$/.exec(s);
  return !!m && Number(m[3]) === pid && Buffer.byteLength(s) < 104;
}

/** First line of every message, so the session knows the person typed it. */
function signature(name) {
  const first = String(name || '').trim().split(/\s+/)[0];
  return `From ${first || 'the user'}, typed in Claude Dashboard:`;
}
function signed(text, name = os.userInfo().username) { return `${signature(name)}\n${text}`; }

/** The two lines the session's inbox expects: an auth line, then a user message. */
function frames(token, text) {
  return JSON.stringify({ type: 'auth', token }) + '\n' +
    JSON.stringify({ type: 'user', message: { role: 'user', content: text } }) + '\n';
}

/** Reads only the peerToken, and only from a key file whose procStart matches this process. */
function keyToken(dir, pid, procStart) {
  let names = [];
  try { names = fs.readdirSync(dir); } catch { return null; }
  for (const n of names) {
    if (!n.startsWith(`${pid}.`) || !n.endsWith('.key')) continue;
    try {
      const o = JSON.parse(fs.readFileSync(path.join(dir, n), 'utf8'));
      if (typeof o.peerToken === 'string' && o.peerToken && o.procStart === procStart) return o.peerToken;
    } catch { /* skip */ }
  }
  return null;
}

/** The recheck before sending. Returns { target } or { fail }. No socket is touched. */
function verify(card, dir = sessions.defaultDir(), checker = proc.defaultChecker) {
  let now;
  try { now = sessions.parse(fs.readFileSync(path.join(dir, `${card.pid}.json`), 'utf8')); } catch { now = null; }
  if (!now) return { fail: 'sessionGone' };
  if (now.sessionId !== card.sessionId || now.pid !== card.pid || !now.procStart || now.procStart !== card.procStart) return { fail: 'sessionChanged' };
  if (now.status === sessions.STATUS.needsYou) return { fail: 'needsYou' };
  if (!checker.isAlive(card.pid)) return { fail: 'sessionGone' };
  if (!checker.isSameProcess(card.pid, now.procStart)) return { fail: 'sessionChanged' };
  if (!isAllowedSocketPath(now.socketPath, card.pid)) return { fail: 'noSocket' };
  const token = keyToken(dir, card.pid, now.procStart);
  if (!token) return { fail: 'noKey' };
  return { target: { socketPath: now.socketPath, token } };
}

function write(data, socketPath) {
  return new Promise((resolve) => {
    let done = false;
    const finish = (r) => { if (!done) { done = true; resolve(r); } };
    let connected = false;
    const sock = net.connect(socketPath);
    sock.setTimeout(3000, () => { sock.destroy(); finish(connected ? 'writeFailed' : 'connectFailed'); });
    sock.on('error', () => finish(connected ? 'writeFailed' : 'connectFailed'));
    sock.on('connect', () => { connected = true; sock.end(data, () => finish(null)); });
  });
}

/** Rechecks, then sends. Resolves null when sent, or a failure key. */
async function send(text, card, opts = {}) {
  const t = String(text || '').trim();
  if (!t) return 'emptyMessage';
  const v = verify(card, opts.dir, opts.checker);
  if (v.fail) return v.fail;
  return write(frames(v.target.token, signed(t, opts.name)), v.target.socketPath);
}

module.exports = { FAIL, isAllowedSocketPath, signature, signed, frames, keyToken, verify, send, write };
