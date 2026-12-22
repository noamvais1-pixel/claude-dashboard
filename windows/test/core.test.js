'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const net = require('net');
const S = require('../src/core/sessions');
const P = require('../src/core/process');
const T = require('../src/core/transcript');
const U = require('../src/core/unshipped');
const X = require('../src/core/extras');
const M = require('../src/core/sender');

const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), 'cd-test-'));
const sessionJSON = (o = {}) => JSON.stringify({ pid: 4242, sessionId: 'abc', cwd: '/Users/x/Code/app', status: 'busy',
  procStart: 'Wed Dec 16 18:06:54 2026', updatedAt: 1797540000000, messagingSocketPath: '/tmp/cc-socks/4242.sock', ...o });
const alive = { isSameProcess: () => true, isAlive: () => true };
const dead = { isSameProcess: () => false, isAlive: () => false };

test('status names map to the three groups', () => {
  assert.equal(S.statusOf('waiting'), S.STATUS.needsYou);
  assert.equal(S.statusOf('busy'), S.STATUS.working);
  assert.equal(S.statusOf('idle'), S.STATUS.idle);
  assert.equal(S.statusOf('something new'), S.STATUS.idle);
});

test('parses a session file and ignores unknown fields', () => {
  const s = S.parse(sessionJSON({ name: '  Fix it ', extra: 1 }));
  assert.equal(s.name, 'Fix it');
  assert.equal(s.status, S.STATUS.working);
  assert.equal(S.parse('{"pid":"x"}'), null);
  assert.equal(S.parse('not json'), null);
});

test('reads only <pid>.json, drops dead processes, never reads key files', () => {
  const d = tmp();
  fs.writeFileSync(path.join(d, '4242.json'), sessionJSON());
  fs.writeFileSync(path.join(d, '4242.deadbeef.key'), '{"peerToken":"secret"}');
  fs.writeFileSync(path.join(d, '99.json'), 'broken');
  const r = S.read(d, alive);
  assert.deepEqual(r.sessions.map((s) => s.sessionId), ['abc']);
  assert.deepEqual(r.unreadable, ['99.json']);
  assert.equal(S.read(d, dead).sessions.length, 0);
  assert.equal(S.read(path.join(d, 'missing'), alive).folderError, "Can't read sessions");
});

test('project folder: worktrees, chats and Windows paths', () => {
  assert.equal(S.projectFolder('/Users/m/Code/app/.claude/worktrees/fix-1'), 'app');
  assert.equal(S.projectFolder('/Users/m/Code/app/.worktrees/x'), 'app');
  assert.equal(S.projectFolder('C:\\Users\\m\\Code\\app\\.claude\\worktrees\\fix'), 'app');
  assert.equal(S.projectFolder('C:\\Users\\m\\AppData\\Roaming\\Claude\\scratch-workspaces\\a\\b'), 'Chat');
  assert.equal(S.projectFolder('/Users/m/Library/Application Support/Claude/scratch-workspaces/a'), 'Chat');
});

test('sorting: needs you, working, idle; newest first', () => {
  const mk = (id, st, t) => ({ sessionId: id, status: st, statusSince: t });
  const out = S.sorted([mk('i', 2, 9), mk('w1', 1, 1), mk('n', 0, 1), mk('w2', 1, 5)]);
  assert.deepEqual(out.map((s) => s.sessionId), ['n', 'w2', 'w1', 'i']);
});

test('duration text', () => {
  assert.equal(S.durationText(42), '42s');
  assert.equal(S.durationText(300), '5m');
  assert.equal(S.durationText(7200), '2h');
  assert.equal(S.durationText(5400), '1h 30m');
  assert.equal(S.durationText(90000), '1d');
});

test('jump link only for safe ids', () => {
  assert.equal(S.jumpURL({ hostSessionId: 'local_12-ab' }), 'claude://code/continue?session=local_12-ab');
  assert.equal(S.jumpURL({ hostSessionId: 'a&b=c' }), null);
  assert.equal(S.jumpURL({}), null);
});

test('procStart is read as UTC; a mismatched start means a reused pid', () => {
  assert.equal(P.parseProcStart('Wed Dec 16 18:06:54 2026'), Date.UTC(2026, 11, 16, 18, 6, 54));
  assert.equal(P.parseProcStart('2026-12-16T18:06:54.000Z'), Date.UTC(2026, 11, 16, 18, 6, 54));
  const t = Date.UTC(2026, 11, 16, 18, 6, 54);
  assert.equal(P.isSameProcess(process.pid, 'Wed Dec 16 18:06:55 2026', () => t), true);
  assert.equal(P.isSameProcess(process.pid, 'Wed Dec 16 18:16:54 2026', () => t), false);
  assert.equal(P.isSameProcess(process.pid, 'some unknown format', () => t), true);   // can't compare: alive is enough to show
  assert.equal(P.isSameProcess(999999999, 'Wed Dec 16 18:06:54 2026', () => t), false);
});

test('this process has a readable start time (PowerShell on Windows, ps elsewhere)', async () => {
  const st = await P.startTimeAsync(process.pid);
  assert.ok(st, 'no start time');
  assert.ok(Math.abs(st - (Date.now() - process.uptime() * 1000)) < 5000, `start time off: ${st}`);
  assert.equal(P.startTime(process.pid), st);         // now cached
});

test('transcript folder names', () => {
  assert.equal(T.folderName('/Users/dana/Desktop/Claude Dashboard'), '-Users-dana-Desktop-Claude-Dashboard');
  assert.equal(T.folderName('/Users/dana/Desktop/פרויקט חדש AI'), '-Users-dana-Desktop------------AI');
  assert.equal(T.folderName('C:\\Users\\dana\\proj'), 'C--Users-dana-proj');
});

const line = (o) => JSON.stringify(o);
const assistant = (text, ts, extra = []) => line({ type: 'assistant', timestamp: ts, message: { content: [{ type: 'text', text }, ...extra] } });

test('latest reply and pending question; subagent lines ignored', () => {
  const t = [
    assistant('First', '2026-12-18T10:00:00Z'),
    assistant('Second', '2026-12-18T10:00:01Z', [{ type: 'tool_use', id: 't1', name: 'Bash', input: { command: 'git push', description: 'Push the branch' } }]),
    line({ type: 'assistant', isSidechain: true, message: { content: [{ type: 'text', text: 'subagent' }] } }),
  ].join('\n');
  const snap = T.parse(t);
  assert.equal(snap.latestReply.text, 'Second');
  assert.deepEqual(snap.pendingAsk, { tool: 'Bash', summary: 'Run: Push the branch' });
  const answered = t + '\n' + line({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 't1' }] } });
  assert.equal(T.parse(answered).pendingAsk, null);
});

test('reply to a sent message only, never an older one', () => {
  const sentAt = Date.parse('2026-12-18T10:00:30Z');
  const old = [line({ type: 'user', timestamp: '2026-12-18T09:00:00Z', message: { content: 'reply with PONG' } }), assistant('old PONG', '2026-12-18T09:00:01Z')];
  assert.equal(T.replyTo('reply with PONG', old.join('\n'), sentAt), null);
  const fresh = [...old, line({ type: 'user', timestamp: '2026-12-18T10:00:31Z', message: { content: 'Another Claude session sent a message:\nreply with PONG' } }), assistant('PONG', '2026-12-18T10:00:32Z')];
  assert.equal(T.replyTo('reply with PONG', fresh.join('\n'), sentAt).text, 'PONG');
});

test('red group: unshipped work', () => {
  for (const t of ['Changes haven\'t been merged into main.', 'Nothing is merged or deployed.', 'Committed locally, not pushed.', 'PR #12 is open and waiting for review.', 'Want me to open a pull request?', 'Ready to merge whenever you are.', 'Deploy is still pending.'])
    assert.ok(U.says(t), t);
  for (const t of ['Merged into main and deployed.', 'The PR was merged.', "I didn't change the pill.", 'Do not merge the old branch.', ''])
    assert.ok(!U.says(t), t);
  assert.ok(U.asks('Run: git push origin main'));
  assert.ok(U.asks('Run: gh pr create --fill'));
  assert.ok(!U.asks('Run: npm test'));
});

test('just finished lasts five minutes; flash only for newly waiting', () => {
  const c = new X.StatusChanges();
  const s = (id, st) => ({ sessionId: id, status: st });
  assert.equal(c.update([s('a', 1), s('b', 0)], 0).size, 0);           // first reading: no flash
  assert.deepEqual([...c.update([s('a', 2), s('b', 0), s('n', 0)], 1000)], ['n']);
  assert.deepEqual([...c.justFinished(60_000)], ['a']);
  assert.equal(c.justFinished(1000 + 5 * 60_000).size, 0);
  c.update([s('a', 1)], 2000);
  assert.equal(c.justFinished(3000).size, 0);                          // started again
});

test('search, pins, folders and new-session links', () => {
  const a = { name: 'Fix the Login bug', cwd: '/Users/x/Code/todo-api', sessionId: 'a', hostSessionId: 'local_1' };
  assert.ok(X.matches(a, 'login') && X.matches(a, 'todo login') && X.matches(a, '  '));
  assert.ok(!X.matches(a, 'weather'));
  assert.ok(X.matches({ name: 'Café menu', cwd: '/x' }, 'cafe'));
  assert.equal(X.pinKey(a), 'local_1');
  assert.equal(X.pinKey({ sessionId: 'z' }), 'z');
  const list = [
    { cwd: '/Users/x/Code/app/.claude/worktrees/f', statusSince: 1 },
    { cwd: '/Users/x/Code/web', statusSince: 9 },
    { cwd: '/Users/x/Code/app', statusSince: 5 },
    { cwd: '/Users/x/Library/Application Support/Claude/scratch-workspaces/a', statusSince: 99 },
  ];
  assert.deepEqual(X.recentFolders(list), ['/Users/x/Code/web', '/Users/x/Code/app']);
  assert.equal(X.newSessionURL('/Users/x/My Proj'), 'claude://code/new?folder=%2FUsers%2Fx%2FMy%20Proj');
  assert.equal(X.newSessionURL('C:\\Code\\app'), 'claude://code/new?folder=C%3A%5CCode%5Capp');
  assert.equal(X.newSessionURL('relative'), null);
  assert.deepEqual(X.QUICK_REPLIES, ['Continue', 'Yes, go ahead', 'Commit it', 'Merge it']);
});

test('socket paths: only Claude\'s own, named after the pid', () => {
  assert.ok(M.isAllowedSocketPath('/tmp/cc-socks/4242.sock', 4242));
  assert.ok(M.isAllowedSocketPath('/private/tmp/cc-socks-501/4242.sock', 4242));
  assert.ok(!M.isAllowedSocketPath('/tmp/cc-socks/4243.sock', 4242));
  assert.ok(!M.isAllowedSocketPath('/tmp/evil/4242.sock', 4242));
  assert.ok(M.isAllowedSocketPath('\\\\.\\pipe\\cc-socks-4242', 4242));
  assert.ok(!M.isAllowedSocketPath('\\\\.\\pipe\\cc-socks-14242', 4242));
});

test('messages are signed and framed as two lines', () => {
  assert.equal(M.signed('hi', 'Dana Levi'), 'From Dana, typed in Claude Dashboard:\nhi');
  assert.equal(M.signed('hi', ''), 'From the user, typed in Claude Dashboard:\nhi');
  const [a, b] = M.frames('tok', 'hello').trim().split('\n').map((l) => JSON.parse(l));
  assert.deepEqual(a, { type: 'auth', token: 'tok' });
  assert.deepEqual(b, { type: 'user', message: { role: 'user', content: 'hello' } });
});

test('verify refuses changed, waiting or keyless sessions', () => {
  const d = tmp();
  const card = S.parse(sessionJSON());
  fs.writeFileSync(path.join(d, '4242.json'), sessionJSON());
  assert.deepEqual(M.verify(card, d, alive), { fail: 'noKey' });
  fs.writeFileSync(path.join(d, '4242.aa.key'), JSON.stringify({ peerToken: 'tok', procStart: 'other start' }));
  assert.deepEqual(M.verify(card, d, alive), { fail: 'noKey' });              // key of another process
  fs.writeFileSync(path.join(d, '4242.bb.key'), JSON.stringify({ peerToken: 'tok', procStart: card.procStart }));
  assert.equal(M.verify(card, d, alive).target.token, 'tok');
  fs.writeFileSync(path.join(d, '4242.json'), sessionJSON({ sessionId: 'other' }));
  assert.deepEqual(M.verify(card, d, alive), { fail: 'sessionChanged' });
  fs.writeFileSync(path.join(d, '4242.json'), sessionJSON({ status: 'waiting' }));
  assert.deepEqual(M.verify(card, d, alive), { fail: 'needsYou' });
  fs.writeFileSync(path.join(d, '4242.json'), sessionJSON());
  assert.deepEqual(M.verify(card, d, dead), { fail: 'sessionGone' });
});

test('write delivers both lines over a local socket', { skip: process.platform === 'win32' }, async () => {
  const sock = path.join(tmp(), 's.sock');
  let got = '';
  const server = net.createServer((c) => c.on('data', (d) => { got += d; }));
  await new Promise((r) => server.listen(sock, r));
  assert.equal(await M.write(M.frames('tok', 'hello'), sock), null);
  await new Promise((r) => setTimeout(r, 50));
  server.close();
  assert.equal(got.trim().split('\n').length, 2);
  assert.equal(await M.write('x', sock + '-missing'), 'connectFailed');
});
