'use strict';
// Reads the tail of a session's transcript (~/.claude/projects/<folder>/<sessionId>.jsonl):
// the latest reply, and the question or tool call it is waiting on.
const fs = require('fs');
const path = require('path');
const os = require('os');

function defaultDir() { return path.join(os.homedir(), '.claude', 'projects'); }

/** "/Users/a/My Proj" -> "-Users-a-My-Proj": every character that isn't an ASCII letter or digit becomes "-". */
function folderName(cwd) {
  let out = '';
  for (const ch of String(cwd)) out += /^[A-Za-z0-9]$/.test(ch) ? ch : '-';
  return out;
}

function transcriptPath(sessionId, cwd, dir = defaultDir()) {
  if (!sessionId || /[\\/]/.test(sessionId)) return null;
  const file = `${sessionId}.jsonl`;
  const direct = path.join(dir, folderName(cwd), file);
  if (fs.existsSync(direct)) return direct;
  let dirs = [];
  try { dirs = fs.readdirSync(dir); } catch { return null; }
  for (const d of dirs) {            // long paths may be shortened: look for the file by id
    const p = path.join(dir, d, file);
    if (fs.existsSync(p)) return p;
  }
  return null;
}

function tail(file, bytes = 2_000_000) {
  let fd;
  try {
    fd = fs.openSync(file, 'r');
    const size = fs.fstatSync(fd).size;
    const start = Math.max(0, size - bytes);
    const buf = Buffer.alloc(size - start);
    fs.readSync(fd, buf, 0, buf.length, start);
    let text = buf.toString('utf8');
    if (start > 0) text = text.slice(text.indexOf('\n') + 1);   // drop the cut first line
    return text;
  } catch { return null; } finally { if (fd !== undefined) fs.closeSync(fd); }
}

function lines(text) {
  const out = [];
  for (const l of String(text).split('\n')) {
    if (!l.trim()) continue;
    try { out.push(JSON.parse(l)); } catch { /* skip */ }
  }
  return out;
}

function oneLine(s, max = 160) {
  const t = String(s).replace(/\n/g, ' ').trim();
  return [...t].length > max ? [...t].slice(0, max - 1).join('') + '…' : t;
}

function baseName(p) { return String(p).split(/[\\/]/).pop(); }

/** One readable line for what a tool call wants to do. */
function describe(tool, input = {}) {
  const s = (k) => (typeof input[k] === 'string' ? oneLine(input[k]) : null);
  switch (tool) {
    case 'AskUserQuestion': {
      const q = Array.isArray(input.questions) && input.questions[0] && input.questions[0].question;
      return q ? oneLine(q) : 'Has a question for you';
    }
    case 'Bash': return 'Run: ' + (s('description') || s('command') || 'a command');
    case 'Edit': case 'Write': case 'MultiEdit': case 'NotebookEdit':
      return 'Edit ' + baseName(s('file_path') || s('notebook_path') || 'a file');
    case 'ExitPlanMode': return 'Approve the plan';
    case 'WebFetch': return 'Open ' + (s('url') || 'a web page');
    default: {
      const k = Object.keys(input).sort().find((key) => typeof input[key] === 'string');
      return `Use ${tool}${k ? ': ' + oneLine(input[k]) : ''}`;
    }
  }
}

function textOf(blocks) {
  return (Array.isArray(blocks) ? blocks : []).filter((b) => b && b.type === 'text' && typeof b.text === 'string')
    .map((b) => b.text).join('\n').trim();
}

/** { latestReply: {text, at} | null, pendingAsk: {tool, summary} | null }. Subagent lines are ignored. */
function parse(text) {
  let latest = null;
  const asks = [];
  const answered = new Set();
  for (const o of lines(text)) {
    if (o.isSidechain === true) continue;
    if ((o.type !== 'assistant' && o.type !== 'user') || !o.message) continue;
    const blocks = Array.isArray(o.message.content) ? o.message.content : [];
    if (o.type === 'assistant') {
      const t = textOf(blocks);
      if (t) latest = { text: t, at: Date.parse(o.timestamp) || null };
      for (const b of blocks) {
        if (b && b.type === 'tool_use' && b.id && b.name) asks.push({ id: b.id, ask: { tool: b.name, summary: describe(b.name, b.input || {}) } });
      }
    } else {
      for (const b of blocks) if (b && b.type === 'tool_result' && b.tool_use_id) answered.add(b.tool_use_id);
    }
  }
  const pending = [...asks].reverse().find((a) => !answered.has(a.id));
  return { latestReply: latest, pendingAsk: pending ? pending.ask : null };
}

/** The answer to a message sent from the widget: newest assistant text after the user line carrying `sent`. */
function replyTo(sent, text, sentAt) {
  const needle = String(sent || '').trim();
  if (!needle) return null;
  let arrived = false, answer = null;
  for (const o of lines(text)) {
    if (o.isSidechain === true || !o.message) continue;
    if (o.type === 'user') {
      const c = o.message.content;
      const t = typeof c === 'string' ? c : (Array.isArray(c) ? c.filter((b) => typeof b.text === 'string').map((b) => b.text).join('\n') : '');
      const at = Date.parse(o.timestamp);
      if (t.includes(needle) && Number.isFinite(at) && at >= sentAt - 2000) { arrived = true; answer = null; }
    } else if (o.type === 'assistant' && arrived) {
      const t = textOf(o.message.content);
      if (t) answer = { text: t, at: Date.parse(o.timestamp) || null };
    }
  }
  return answer;
}

/** Re-reads a transcript only when its size or time changed. */
class Cache {
  constructor(dir = defaultDir()) { this.dir = dir; this.entries = new Map(); }
  read(sessionId, cwd) {
    const p = transcriptPath(sessionId, cwd, this.dir);
    if (!p) return null;
    let st;
    try { st = fs.statSync(p); } catch { return null; }
    const e = this.entries.get(sessionId);
    if (e && e.mtime === st.mtimeMs && e.size === st.size) return e.snap;
    const t = tail(p);
    if (t == null) return null;
    const snap = parse(t);
    this.entries.set(sessionId, { mtime: st.mtimeMs, size: st.size, snap });
    return snap;
  }
  replyTo(sent, sessionId, cwd, sentAt) {
    const p = transcriptPath(sessionId, cwd, this.dir);
    const t = p && tail(p);
    return t ? replyTo(sent, t, sentAt) : null;
  }
}

module.exports = { defaultDir, folderName, transcriptPath, tail, parse, replyTo, describe, oneLine, Cache };
