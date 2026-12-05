// The Codex channels between the window and the main process (main/ipc.js).
// Run with: node --test 'desktop/test/*.test.js'
'use strict';
const test = require('node:test');
const assert = require('node:assert');
const { EventEmitter } = require('events');
const path = require('path');

const desktop = path.join(__dirname, '..');
const main = (f) => path.join(desktop, 'main', f);

const handlers = {};
const popped = [];
const sent = [];
const ccaCalls = [];
let nextResult = { code: 0, stdout: '', stderr: '' };
const bus = new EventEmitter();
let changedCount = 0;
bus.on('changed', () => { changedCount += 1; });

function stub(file, exports) {
  const id = require.resolve(file);
  require.cache[id] = { id, filename: id, loaded: true, exports };
}
// ipc.js loads electron, which need not be installed for this test.
const Module = require('module');
const realLoad = Module._load;
const electron = {
  app: { getVersion: () => '0.0.0' },
  dialog: {},
  systemPreferences: {},
  ipcMain: { handle: (ch, fn) => { handlers[ch] = fn; } },
  Menu: { buildFromTemplate: (template) => ({ popup: (opts) => popped.push({ template, opts }) }) },
};
Module._load = function load(request, ...rest) { return request === 'electron' ? electron : realLoad.call(this, request, ...rest); };
stub(main('cca.js'), {
  bus,
  listAccounts: async () => ({ ok: true, data: {} }),
  runCca: async (args) => { ccaCalls.push(args); return nextResult; },
  ccaHome: () => '/tmp/x', localBin: () => '', shimPath: () => '',
});
stub(main('interactive.js'), { runInteractive: async () => ({ ok: true }) });
stub(main('updater'), { checkNow: () => true, updatesEnabled: () => false });

const win = { isDestroyed: () => false, webContents: { send: (ch, v) => sent.push([ch, v]) } };
require(main('ipc.js')).registerIpc(win);
Module._load = realLoad;
const skip = false;

test('codex:run refuses a form that is not allowed and runs nothing', { skip }, async () => {
  ccaCalls.length = 0;
  for (const args of [['logout', 'work'], ['run', 'work'], ['bind', 'work', 'rel'], 'remove work']) {
    const r = await handlers['codex:run']({}, args);
    assert.deepStrictEqual(r, { code: -1, stdout: '', stderr: 'verb not allowed' });
  }
  assert.strictEqual(ccaCalls.length, 0);
});

test('codex:run runs the allowed command and reports a change only when it worked', { skip }, async () => {
  ccaCalls.length = 0;
  changedCount = 0;
  nextResult = { code: 0, stdout: 'ok', stderr: '' };
  assert.strictEqual((await handlers['codex:run']({}, ['bind', 'work', '/Users/me/p'])).code, 0);
  assert.deepStrictEqual(ccaCalls[0], ['codex', 'bind', 'work', '/Users/me/p']);
  assert.strictEqual(changedCount, 1);
  nextResult = { code: 1, stdout: '', stderr: 'Codex is running' };
  assert.strictEqual((await handlers['codex:run']({}, ['remove', 'work'])).stderr, 'Codex is running');
  assert.strictEqual(changedCount, 1);
});

test('codex:list and codex:status return what main/codex.js makes of cca\'s JSON', { skip }, async () => {
  nextResult = { code: 0, stdout: JSON.stringify({ version: 1, root: '/r', codexFound: true, default: '', wrapper: true, profiles: [] }), stderr: '' };
  const list = await handlers['codex:list']({});
  assert.strictEqual(list.state, 'ok');
  assert.strictEqual(list.data.wrapper, true);
  nextResult = { code: 0, stdout: JSON.stringify({ version: 1, account: 'a***@x.com (plus)', loggedIn: true, env: ['SECRET_NAME'] }), stderr: '' };
  ccaCalls.length = 0;
  assert.deepStrictEqual(await handlers['codex:status']({}, 'work'), { ok: true, data: { account: 'a***@x.com (plus)', loggedIn: true } });
  assert.deepStrictEqual(ccaCalls[0], ['codex', 'status', 'work', '--json']);
});

test('app:addMenu offers a Claude account and a Codex profile, and tells the window which', { skip }, async () => {
  popped.length = 0;
  sent.length = 0;
  await handlers['app:addMenu']({});
  assert.strictEqual(popped.length, 1);
  const items = popped[0].template;
  assert.deepStrictEqual(items.map((i) => i.label), ['Claude Account…', 'Codex Profile…']);
  items[0].click();
  items[1].click();
  assert.deepStrictEqual(sent, [['menu:action', 'add'], ['menu:action', 'add-codex']]);
});
