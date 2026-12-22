'use strict';
// Work still waiting to be merged, deployed, pushed or turned into / through a pull request.
const MESSAGE = [
  /(\bnot\b|n['’]t\b|\bnothing\b|\bnever\b|\bno\s+longer\b)(\W+\w+){0,4}?\W+(merged|deployed|pushed)\b/i,
  /\bun-?(merged|deployed|pushed)\b/i,
  /\b(waiting|wait|awaiting|pending|ready)\s+(to\s+be\s+|to\s+|for\s+(the\s+)?|on\s+(the\s+)?)?(merged|deployed|pushed|merge|deploy|deployment|push)\b/i,
  /\b(merge|deploy|deployment|push)\s+(is\s+)?(still\s+)?(pending|not\s+done|outstanding)\b/i,
  /\b(pull\s+request|PR)\b(\W+\w+){0,4}?\W+(is\s+|still\s+)*(open|opened|waiting|pending|ready|awaiting|in\s+review|needs?\s+(a\s+)?review|up\s+for\s+review)\b/i,
  /\b(open|create|raise|make)\s+(a\s+|the\s+)?(pull\s+request|PR)\b/i,
];
const ASK = /\b(git\s+push|push|merge|deploy\w*|pull\s+request|gh\s+pr)\b/i;

const says = (text) => MESSAGE.some((r) => r.test(String(text || '')));
const asks = (summary) => ASK.test(String(summary || ''));

module.exports = { says, asks };
