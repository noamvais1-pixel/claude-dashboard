'use strict';
// Draws the pill and the card list from the state the main process sends.
const bridge = window.api;
const root = document.getElementById('root');
const SNAPSHOT = new URLSearchParams(location.search).has('snapshot');
if (SNAPSHOT) document.body.classList.add('snapshot');

const COLORS = ['var(--orange)', 'var(--green)', 'var(--grey)'];
const LABELS = ['needs you', 'working', 'idle'];

let st = null;
const ui = { expanded: false, openCard: null, idleOpen: false, search: '', menu: false, growLeft: false, flashing: false };
const drafts = new Map();
let lastFlash = null;

// ---- tiny DOM helper (never uses innerHTML for data) ----
function h(tag, attrs = {}, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (v == null || v === false) continue;
    if (k === 'class') el.className = v;
    else if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else if (k === 'style') el.style.cssText = v;
    else el.setAttribute(k, v === true ? '' : v);
  }
  for (const c of kids.flat()) if (c != null && c !== false) el.append(c.nodeType ? c : document.createTextNode(String(c)));
  return el;
}
const ICONS = {
  chevDown: 'M2 4l4 4 4-4', chevUp: 'M2 8l4-4 4 4', chevLeft: 'M8 2L4 6l4 4', x: 'M3 3l6 6M9 3l-6 6', plus: 'M6 2v8M2 6h8',
  search: 'M5 9a4 4 0 110-8 4 4 0 010 8zM8 8l3 3', open: 'M5 3H3v6h6V7M7 2h3v3M10 2L5.5 6.5',
  check: 'M3 6.2l2 2 4-4.4', warn: 'M6 1.5l5 9H1zM6 5v2.2M6 8.6v.1', send: 'M1.5 6L10.5 1.8 8 10.5 5.6 6.6z',
  pin: 'M7.5 1.5l3 3-2 1-1.8 1.8.3 2.2-1 1-2.3-2.3L1.5 10.5M3.7 8.3L1.5 6l1-1 2.2.3L6.5 3.5l1-2',
};
function icon(name, size = 12, fill = false) {
  const s = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  s.setAttribute('viewBox', '0 0 12 12'); s.setAttribute('width', size); s.setAttribute('height', size);
  const p = document.createElementNS('http://www.w3.org/2000/svg', 'path');
  p.setAttribute('d', ICONS[name]); p.setAttribute('fill', fill ? 'currentColor' : 'none');
  p.setAttribute('stroke', 'currentColor'); p.setAttribute('stroke-width', '1.6'); p.setAttribute('stroke-linecap', 'round'); p.setAttribute('stroke-linejoin', 'round');
  s.append(p); return s;
}
const dot = (color) => h('span', { class: 'dot', style: `color:${color}` });

function duration(ms) {
  if (ms == null) return '';
  const s = Math.max(0, Math.floor((Date.now() - ms) / 1000));
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60); if (m < 60) return `${m}m`;
  const hr = Math.floor(m / 60); if (hr < 24) return m % 60 ? `${hr}h ${m % 60}m` : `${hr}h`;
  return `${Math.floor(hr / 24)}d`;
}
const fold = (s) => String(s).normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();
function matches(s, q) {
  const words = fold(q).trim().split(/\s+/).filter(Boolean);
  return words.every((w) => fold(s.name).includes(w) || fold(s.folder).includes(w));
}

// ---- pill ----
function pill() {
  const p = st.pill;
  const parts = [];
  if (st.folderError) parts.push(h('span', { class: 'seg' }, dot('var(--grey)'), "Can't read sessions"));
  else {
    const segs = [[p.working, 'var(--green)', `${p.working} working`], [p.needsYou, 'var(--orange)', `${p.needsYou} needs you`], [p.ship, 'var(--red)', `${p.ship} to ship`], [p.finished, 'var(--blue)', `${p.finished} just finished`]].filter((x) => x[0] > 0);
    if (!segs.length) parts.push(h('span', { class: 'seg', style: 'opacity:.75' }, dot('var(--grey)'), p.idle ? `${p.idle} idle` : 'No sessions'));
    segs.forEach(([, c, t], i) => { if (i) parts.push(h('span', { class: 'sep' }, '·')); parts.push(h('span', { class: 'seg' }, dot(c), t)); });
  }
  const border = p.ship ? 'var(--red)' : p.needsYou ? 'var(--orange)' : p.working ? 'rgba(51,214,107,.6)' : p.finished ? 'rgba(89,173,255,.7)' : 'var(--line)';
  const el = h('div', { class: 'pill' + (ui.flashing ? ' flash' : ''), style: `border-color:${border}`, title: 'Click to open. Drag to move. Right-click for options.',
    onpointerdown: (e) => { if (e.button !== 0) return; el.setPointerCapture(e.pointerId); bridge.dragStart(); },
    onpointerup: async (e) => { if (e.button !== 0) return; const moved = await bridge.dragEnd(); if (moved < 4) toggle(); },
    oncontextmenu: (e) => { e.preventDefault(); bridge.menu(); },
  }, ...parts, icon(ui.expanded ? 'chevUp' : 'chevDown', 10));
  return el;
}

function toggle() { ui.expanded = !ui.expanded; ui.menu = false; if (!ui.expanded) setOpen(null); render(); }
function setOpen(id) { ui.openCard = id; bridge.openCard(id); }

// ---- list ----
function sections() {
  const out = { pinned: [], active: [], finished: [], idle: [] };
  for (const s of st.sessions.filter((x) => matches(x, ui.search))) {
    if (s.pinned) out.pinned.push(s);
    else if (s.status !== 2) out.active.push(s);
    else if (s.finished) out.finished.push(s);
    else out.idle.push(s);
  }
  return out;
}

function topBar(open) {
  if (open) return h('div', { class: 'top' },
    h('button', { class: 'back', onclick: () => { setOpen(null); render(); } }, icon('chevLeft', 11), 'All sessions'),
    h('span', { style: 'flex:1' }), closeBtn());
  return h('div', { class: 'top' },
    h('label', { class: 'search' }, icon('search', 12),
      h('input', { 'data-focus': 'search', placeholder: 'Search sessions', value: ui.search, oninput: (e) => { ui.search = e.target.value; render(); } }),
      ui.search ? h('button', { title: 'Clear the search', onclick: () => { ui.search = ''; render(); } }, icon('x', 10)) : null),
    h('button', { class: 'round', title: 'Start a new session', onclick: () => { ui.menu = !ui.menu; render(); } }, icon('plus', 12)),
    closeBtn());
}
const closeBtn = () => h('button', { class: 'round', title: 'Close (Esc)', onclick: () => { ui.expanded = false; setOpen(null); render(); } }, icon('x', 11));

function newMenu() {
  return h('div', { class: 'menu', style: 'position:static;margin:6px 12px 0' },
    h('div', { class: 'mh' }, 'New session in'),
    ...st.recentFolders.map((f) => h('button', { title: f.path, onclick: () => { bridge.newSession(f.path); ui.menu = false; ui.expanded = false; render(); } }, f.name)),
    h('hr'),
    h('button', { onclick: () => { bridge.chooseFolder(); ui.menu = false; render(); } }, 'Choose a folder…'));
}

function pinBtn(s, size = 11) {
  return h('button', { class: 'pin' + (s.pinned ? ' on' : ''), title: s.pinned ? 'Unpin' : 'Pin to the top', onclick: (e) => { e.stopPropagation(); bridge.pin(s.sessionId); } }, icon('pin', size, s.pinned));
}

function card(s, open) {
  const color = s.unshipped ? 'var(--red)' : COLORS[s.status];
  const chat = st.chats[s.sessionId] || {};
  const cls = ['card', 's' + s.status, s.unshipped && 'ship', s.status === 2 && s.finished && 'finished', open && 'open'].filter(Boolean).join(' ');
  const el = h('div', { class: cls, onclick: () => { if (open) return; if (s.status === 0) bridge.jump(s.sessionId); else { setOpen(s.sessionId); render(); } } },
    h('div', { class: 'head' }, dot(color),
      h('div', { class: 'titles' }, h('div', { class: 'name' }, s.name),
        h('div', { class: 'sub' }, s.folder, ' · ', h('b', { style: `color:${color}` }, LABELS[s.status]))),
      h('div', { class: 'side' }, duration(s.statusSince), pinBtn(s, open ? 13 : 11))));
  if (s.status === 2 && s.finished) el.append(h('div', { class: 'badge' }, icon('check', 12), 'Just finished'));
  if (s.unshipped && s.status !== 0) el.append(h('div', { class: 'warn' }, icon('warn', 13), 'Needs a merge, deploy, push or pull request'));
  if (s.status === 0) {
    el.append(h('div', { class: 'ask' }, s.ask || 'Waiting for you in Claude'),
      h('button', { class: 'answer', style: `background:${color}`, onclick: (e) => { e.stopPropagation(); bridge.jump(s.sessionId); } }, icon('open', 12), 'Answer in Claude'));
  } else if (!open && s.reply) el.append(h('div', { class: 'reply' }, s.reply));
  if (open && s.status !== 0) el.append(...chatBox(s, chat));
  if (chat.note && (!open || s.status === 0)) el.append(h('div', { class: 'note' + (chat.noteIsError ? ' err' : '') }, chat.note));
  return el;
}

function chatBox(s, chat) {
  const out = [];
  const shown = chat.awaiting ? chat.reply : (chat.reply || s.reply);
  if (shown) out.push(h('div', { class: 'answerbox' }, shown));
  out.push(h('div', { class: 'quick' }, ...st.quickReplies.map((q) =>
    h('button', { disabled: !!chat.sending, title: `Send “${q}” to this session`, onclick: () => bridge.send(s.sessionId, q) }, q))));
  const sendNow = () => { const t = drafts.get(s.sessionId) || ''; if (t.trim()) { bridge.send(s.sessionId, t); drafts.set(s.sessionId, ''); render(); } };
  out.push(h('div', { class: 'compose' },
    h('textarea', { 'data-focus': 'draft-' + s.sessionId, rows: 1, placeholder: `Message ${s.name}…`,
      oninput: (e) => drafts.set(s.sessionId, e.target.value),
      onkeydown: (e) => { if (e.key === 'Enter' && (e.ctrlKey || e.metaKey || !e.shiftKey)) { e.preventDefault(); sendNow(); } } }),
    h('button', { class: 'sendbtn', disabled: !!chat.sending, title: 'Send (Enter)', onclick: sendNow }, icon('send', 16, true))));
  if (chat.note) out.push(h('div', { class: 'note' + (chat.noteIsError ? ' err' : '') }, chat.note));
  out.push(h('button', { class: 'openbtn', onclick: () => bridge.jump(s.sessionId) }, icon('open', 15), 'Open in Claude'));
  return out;
}

function idleSection(idle) {
  const searching = !!ui.search.trim();
  const out = [h('button', { class: 'idlehead', onclick: () => { ui.idleOpen = !ui.idleOpen; render(); } },
    dot('var(--grey)'), h('span', { class: 'grow' }, `Idle (${idle.length})`), icon(ui.idleOpen ? 'chevUp' : 'chevDown', 10))];
  if (ui.idleOpen || searching) for (const s of idle) out.push(h('div', { class: 'row', title: 'Press to type to this session', onclick: () => { setOpen(s.sessionId); render(); } },
    dot('var(--grey)'), h('span', { class: 'rn' }, s.name), h('span', { class: 'rf' }, s.folder), h('span', { class: 'grow' }), h('span', { class: 'rt' }, duration(s.statusSince)), pinBtn(s, 10)));
  return out;
}

function list() {
  const openS = ui.openCard && st.sessions.find((s) => s.sessionId === ui.openCard);
  const body = h('div', { class: 'scroll' });
  if (openS) body.append(card(openS, true));
  else {
    const sec = sections();
    const searching = !!ui.search.trim();
    if (st.folderError) body.append(h('div', { class: 'empty', style: 'color:var(--orange)' }, st.folderError));
    const none = !sec.pinned.length && !sec.active.length && !sec.finished.length;
    if (searching && none && !sec.idle.length) body.append(h('div', { class: 'empty' }, `No session matches “${ui.search}”.`));
    else if (!searching && none) body.append(h('div', { class: 'empty' }, 'Nothing working right now.'));
    if (sec.pinned.length) body.append(h('div', { class: 'section' }, icon('pin', 10, true), 'Pinned'), ...sec.pinned.map((s) => card(s, false)));
    body.append(...sec.active.map((s) => card(s, false)), ...sec.finished.map((s) => card(s, false)));
    if (sec.idle.length) body.append(...idleSection(sec.idle));
  }
  return h('div', { class: 'list' }, topBar(!!openS), ui.menu && !openS ? newMenu() : null, body);
}

// ---- render, keeping focus and caret ----
function render() {
  if (!st) return;
  const a = document.activeElement;
  const key = a && a.getAttribute && a.getAttribute('data-focus');
  const sel = key ? [a.selectionStart, a.selectionEnd] : null;
  const scroll = root.querySelector('.scroll');
  const scrollTop = scroll ? scroll.scrollTop : 0;
  root.className = ui.growLeft ? 'left' : '';
  root.replaceChildren(pill(), ...(ui.expanded ? [list()] : []));
  for (const t of root.querySelectorAll('textarea[data-focus]')) t.value = drafts.get(t.getAttribute('data-focus').slice(6)) || '';
  const s2 = root.querySelector('.scroll'); if (s2) s2.scrollTop = scrollTop;
  if (key) { const el = root.querySelector(`[data-focus="${CSS.escape(key)}"]`); if (el) { el.focus(); try { el.setSelectionRange(...sel); } catch { /* ignore */ } } }
  report();
}
function report() {
  requestAnimationFrame(() => { const r = root.getBoundingClientRect(); if (!SNAPSHOT) bridge.resize(Math.ceil(r.width), Math.ceil(r.height), ui.expanded); });
}

bridge.onState((s) => {
  const first = st == null;
  st = s;
  if (!first && s.flashSeq !== lastFlash) { ui.flashing = true; setTimeout(() => { ui.flashing = false; render(); }, 2600); }
  lastFlash = s.flashSeq;
  if (ui.openCard && !s.sessions.some((x) => x.sessionId === ui.openCard)) setOpen(null);
  render();
});
bridge.onView((v) => { Object.assign(ui, { openCard: null }, v); render(); });
bridge.onCollapse(() => { ui.expanded = false; setOpen(null); render(); });
bridge.onGrowLeft((v) => { if (ui.growLeft !== v) { ui.growLeft = v; render(); } });
window.addEventListener('keydown', (e) => {
  if (e.key !== 'Escape') return;
  if (ui.menu) ui.menu = false; else if (ui.openCard) setOpen(null); else ui.expanded = false;
  render();
});
window.addEventListener('blur', () => { if (ui.expanded && !SNAPSHOT) { ui.expanded = false; ui.menu = false; setOpen(null); render(); } });
setInterval(() => { if (ui.expanded && document.activeElement?.tagName !== 'TEXTAREA' && document.activeElement?.tagName !== 'INPUT') render(); }, 1000);
