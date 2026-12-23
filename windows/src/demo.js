'use strict';
// Made-up sessions for the snapshot pictures. Never used by the live widget.
function state() {
  const now = Date.now();
  const s = (id, name, folder, status, ago, extra = {}) => ({ sessionId: id, name, folder, status, statusSince: now - ago * 1000,
    pinned: false, finished: false, unshipped: false, reply: null, ask: null, canJump: true, ...extra });
  return {
    sessions: [
      s('p1', 'Weekly report', 'reports', 2, 5400, { pinned: true, reply: "This week's report is ready in reports/week-51.pdf." }),
      s('n1', 'Fix the checkout page', 'bakery-shop', 0, 95, { ask: 'Run: npm install stripe' }),
      s('w3', 'Weather widget', 'weather', 1, 42),
      s('w2', 'Sort the photo archive', 'photos', 1, 300, { reply: 'Sorted 214 photos into 9 folders; 3 need a decision.' }),
      s('w1', 'Add dark mode', 'notes-app', 1, 1260, { unshipped: true, reply: 'Step 7 done and tested; committed on the branch, not merged yet.' }),
      s('f1', 'Write the release notes', 'weather', 2, 70, { finished: true, reply: 'Release notes written and saved as RELEASE.md.' }),
      s('i1', 'Plan a trip to Lisbon', 'Chat', 2, 7200),
      s('i2', 'Fix the login bug', 'todo-api', 2, 90000),
    ],
    pill: { working: 2, needsYou: 1, ship: 1, idle: 4, finished: 1 },
    folderError: null,
    chats: { w3: { sending: false, note: 'Sent · waiting for the reply…', noteIsError: false, reply: 'Done: the forecast now refreshes every 10 minutes.', awaiting: true } },
    flashSeq: 0,
    recentFolders: [{ path: '/Users/m/Code/weather', name: 'weather' }],
    quickReplies: ['Continue', 'Yes, go ahead', 'Commit it', 'Merge it'],
  };
}
module.exports = { state };
