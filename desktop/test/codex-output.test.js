// How a failed `cca codex` command is reported (renderer/output.js). The add sheet
// shows the CLI's message itself, so it asks for no banner; the failure still goes
// to Activity.
// Run with: node --test 'desktop/test/*.test.js'
'use strict';
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const path = require('path');

const src = fs.readFileSync(path.join(__dirname, '..', 'renderer', 'output.js'), 'utf8');
// A data: URL loads the renderer module as ES module without a package.json type.
const load = () => import('data:text/javascript,' + encodeURIComponent(src));

// Just enough DOM for output.js: elements by id, created log lines.
function fakeDom() {
  const els = new Map();
  const make = () => ({
    hidden: true, textContent: '', className: '', scrollTop: 0, scrollHeight: 0, children: [],
    appendChild(c) { this.children.push(c); },
  });
  const get = (id) => { if (!els.has(id)) els.set(id, make()); return els.get(id); };
  globalThis.document = { getElementById: get, createElement: make };
  return get;
}

function failingCodex() {
  globalThis.window = { cca: { codex: { run: async () => ({ code: 1, stdout: '', stderr: "cca: Codex profile 'work' already exists.\n" }) } } };
}

test('a failed codex command shows a banner by default', async () => {
  const get = fakeDom();
  failingCodex();
  const { runCodex } = await load();
  const r = await runCodex(['add', 'work']);
  assert.strictEqual(r.code, 1);
  assert.strictEqual(get('banner').hidden, false);
  assert.match(get('banner-text').textContent, /^cca codex add failed: cca: Codex profile 'work' already exists\.$/);
});

test('banner: false keeps the banner hidden and still logs the failure to Activity', async () => {
  const get = fakeDom();
  failingCodex();
  const { runCodex } = await load();
  const r = await runCodex(['add', 'work'], { banner: false });
  assert.strictEqual(r.code, 1);
  assert.strictEqual(get('banner').hidden, true);
  const log = get('output-log').children.map((c) => c.textContent).join('');
  assert.match(log, /\$ cca codex add work\n/);
  assert.match(log, /already exists\.\n/);
  assert.match(log, /\(exit 1\)\n/);
});
