// Codex terminals from the desktop app: `codex login <name>` and the profile
// terminal ("Open Terminal" on a Codex profile).
// Run with: node --test 'desktop/test/*.test.js'
'use strict';
const test = require('node:test');
const assert = require('node:assert');
const childProcess = require('child_process');
const { EventEmitter } = require('events');
const fs = require('fs');
const os = require('os');
const path = require('path');

const desktop = path.join(__dirname, '..');
const FAKE_HOME = path.join(os.tmpdir(), 'cca-codex-terminal-test-home');
const ROOT = "/Users/o'b me/.claude-accounts/codex";
const HOME_WORK = ROOT + '/homes/work';

let listOut = null;
let listCalls = 0;
const setList = (profiles, over = {}) => {
  listOut = JSON.stringify({ version: 1, root: ROOT, codexFound: true, default: '', wrapper: false, profiles, ...over });
};
const work = (over = {}) => ({ name: 'work', home: HOME_WORK, store: 'keyring', loggedIn: false, isDefault: false, folders: [], ...over });

// interactive.js and codex.js take spawn and cca when they load, so swap them in first.
const calls = [];
const realSpawn = childProcess.spawn;
childProcess.spawn = (file, argv, opts) => {
  calls.push({ file, argv, opts });
  const p = new EventEmitter();
  p.unref = () => {};
  setImmediate(() => { p.emit('spawn'); p.emit('close', 0); });
  return p;
};
const ccaPath = require.resolve(path.join(desktop, 'main', 'cca.js'));
require.cache[ccaPath] = {
  id: ccaPath, filename: ccaPath, loaded: true,
  exports: {
    ccaHome: () => FAKE_HOME, listAccounts: async () => ({ ok: false }), localBin: () => '/l/bin', shimPath: () => 'C:\\shim.ps1',
    runCca: async (args) => {
      if (args.join(' ') === 'codex list --json') { listCalls += 1; return { code: 0, stdout: listOut, stderr: '' }; }
      return { code: 1, stdout: '', stderr: 'unexpected ' + args.join(' ') };
    },
  },
};
const { runInteractive } = require(path.join(desktop, 'main', 'interactive.js'));
childProcess.spawn = realSpawn;

async function on(platform, fn) {
  const saved = Object.getOwnPropertyDescriptor(process, 'platform');
  Object.defineProperty(process, 'platform', { value: platform });
  calls.length = 0;
  try { return await fn(); } finally { Object.defineProperty(process, 'platform', saved); }
}

// The .command file a macOS call wrote; removed after reading, as Terminal would.
function macScript(call) {
  assert.strictEqual(call.file, 'open');
  assert.deepStrictEqual(call.argv.slice(0, 2), ['-a', 'Terminal']);
  const text = fs.readFileSync(call.argv[2], 'utf8');
  fs.rmSync(call.argv[2], { force: true });
  return text;
}

function decoded(argv) {
  const i = argv.indexOf('-EncodedCommand');
  assert.ok(i >= 0 && argv[i + 1], 'PowerShell gets its startup script as -EncodedCommand');
  return Buffer.from(argv[i + 1], 'base64').toString('utf16le');
}

const SCRUB = require(path.join(desktop, 'main', 'codex.js')).SCRUB;

test('the macOS profile terminal sets CODEX_HOME, clears the scrubbed variables and starts a login shell', async () => {
  setList([work()]);
  const res = await on('darwin', () => runInteractive(['codex-shell', 'work']));
  assert.deepStrictEqual(res, { ok: true });
  const text = macScript(calls[0]);
  for (const v of SCRUB) assert.match(text, new RegExp(`^unset .*\\b${v}\\b`, 'm'), v);
  assert.match(text, /^export CODEX_HOME='\/Users\/o'\\''b me\/\.claude-accounts\/codex\/homes\/work'$/m);
  assert.match(text, /This terminal now uses Codex profile: work/);
  assert.match(text, /exec \/bin\/zsh -il$/m);
  assert.doesNotMatch(text, /CCA_ACCOUNT/);
});

test('the quoted CODEX_HOME line gives zsh the exact path', { skip: fs.existsSync('/bin/zsh') ? false : 'no zsh' }, async () => {
  setList([work()]);
  await on('darwin', () => runInteractive(['codex-shell', 'work']));
  const line = macScript(calls[0]).split('\n').find((l) => l.startsWith('export CODEX_HOME='));
  const out = childProcess.execFileSync('/bin/zsh', ['-f', '-c', line + '; print -rn -- "$CODEX_HOME"'], { encoding: 'utf8' });
  assert.strictEqual(out, HOME_WORK);
});

test('the Windows profile terminal passes the path only in the environment', async () => {
  setList([work({ home: 'C:\\Users\\me\\.claude-accounts\\codex\\homes\\work' })], { root: 'C:\\Users\\me\\.claude-accounts\\codex' });
  const saved = process.env.CODEX_API_KEY;
  process.env.CODEX_API_KEY = 'should-not-reach-codex';
  let res;
  try { res = await on('win32', () => runInteractive(['codex-shell', 'work'])); } finally {
    if (saved === undefined) delete process.env.CODEX_API_KEY; else process.env.CODEX_API_KEY = saved;
  }
  assert.deepStrictEqual(res, { ok: true });
  const call = calls[0];
  assert.strictEqual(call.file, 'cmd');
  assert.deepStrictEqual(call.argv.slice(0, 7), ['/c', 'start', 'powershell', '-NoExit', '-ExecutionPolicy', 'Bypass', '-EncodedCommand']);
  assert.strictEqual(call.opts.env.CODEX_HOME, 'C:\\Users\\me\\.claude-accounts\\codex\\homes\\work');
  assert.strictEqual(call.opts.env.CCA_HOME, FAKE_HOME);
  for (const k of Object.keys(call.opts.env)) assert.ok(!SCRUB.includes(k.toUpperCase()), k);
  for (const a of call.argv) assert.ok(!a.includes('homes'), 'no path in argv');
  for (const a of call.argv) assert.doesNotMatch(a, /[\s"'&|<>^%!()]/, `argument ${a.slice(0, 40)} is safe for cmd /c start`);
  assert.match(decoded(call.argv), /This terminal now uses Codex profile: work/);
});

test('a profile terminal for a missing or invalid profile opens nothing', async () => {
  setList([work()]);
  for (const args of [['codex-shell', 'nobody'], ['codex-shell', 'Work'], ['codex-shell'], ['codex-shell', 'work', HOME_WORK]]) {
    const res = await on('darwin', () => runInteractive(args));
    assert.strictEqual(res.ok, false, JSON.stringify(args));
    assert.strictEqual(calls.length, 0, JSON.stringify(args));
  }
  setList([work({ home: '/tmp/elsewhere' })]);
  const res = await on('darwin', () => runInteractive(['codex-shell', 'work']));
  assert.strictEqual(res.ok, false, 'a home outside <root>/homes is refused');
  assert.strictEqual(calls.length, 0);
});

test('codex login runs in Terminal and carries the codex this app found', async () => {
  setList([work()]);
  const saved = process.env.CCA_CODEX_BIN;
  try {
    process.env.CCA_CODEX_BIN = '/Users/me/.nvm/versions/node/v24/bin/codex';
    await on('darwin', () => runInteractive(['codex', 'login', 'work']));
    let text = macScript(calls[0]);
    assert.match(text, /^cca 'codex' 'login' 'work'$/m);
    assert.match(text, /^export CCA_CODEX_BIN='\/Users\/me\/\.nvm\/versions\/node\/v24\/bin\/codex'$/m);
    delete process.env.CCA_CODEX_BIN;
    await on('darwin', () => runInteractive(['codex', 'login', 'work']));
    text = macScript(calls[0]);
    assert.doesNotMatch(text, /CCA_CODEX_BIN/);
  } finally {
    if (saved === undefined) delete process.env.CCA_CODEX_BIN; else process.env.CCA_CODEX_BIN = saved;
  }
});

test('codex login on Windows goes through the shim like the Claude commands', async () => {
  setList([work()]);
  const res = await on('win32', () => runInteractive(['codex', 'login', 'work']));
  assert.deepStrictEqual(res, { ok: true });
  assert.strictEqual(calls[0].file, 'powershell.exe');
  assert.deepStrictEqual(calls[0].argv.slice(-4), ['C:\\shim.ps1', 'codex', 'login', 'work']);
});

test('only codex login <name> is allowed in a terminal', async () => {
  for (const args of [['codex'], ['codex', 'login'], ['codex', 'logout', 'work'], ['codex', 'login', 'work', '--device-auth'],
    ['codex', 'login', 'Bad'], ['codex', 'run', 'work'], ['codex', 'remove', 'work']]) {
    const res = await on('darwin', () => runInteractive(args));
    assert.strictEqual(res.ok, false, JSON.stringify(args));
    assert.strictEqual(calls.length, 0, JSON.stringify(args));
  }
});

test('the Claude terminal commands are unchanged', async () => {
  await on('darwin', () => runInteractive(['login', 'acme']));
  const text = macScript(calls[0]);
  assert.match(text, /^cca 'login' 'acme'$/m);
  assert.doesNotMatch(text, /CODEX/);
});

const flush = async () => { for (let i = 0; i < 5; i++) await new Promise((r) => setImmediate(r)); };

test('after codex login the list is read every 5 s and the watch stops at the first change', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout', 'Date'] });
  setList([work()]);
  listCalls = 0;
  let changes = 0;
  await on('darwin', () => runInteractive(['codex', 'login', 'work'], () => { changes += 1; }));
  fs.rmSync(calls[0].argv[2], { force: true });
  await flush();
  assert.strictEqual(listCalls, 1, 'one read at once for the baseline');
  t.mock.timers.tick(5000); await flush();
  assert.strictEqual(listCalls, 2);
  assert.strictEqual(changes, 0);
  setList([work({ loggedIn: true })]);
  t.mock.timers.tick(5000); await flush();
  assert.strictEqual(changes, 1);
  for (let i = 0; i < 5; i++) { t.mock.timers.tick(5000); await flush(); }
  assert.strictEqual(listCalls, 3, 'no reads after the change');
});

test('with no change the watch gives up after 2 minutes', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout', 'Date'] });
  setList([work()]);
  listCalls = 0;
  await on('darwin', () => runInteractive(['codex', 'login', 'work'], () => {}));
  fs.rmSync(calls[0].argv[2], { force: true });
  await flush();
  for (let i = 0; i < 40; i++) { t.mock.timers.tick(5000); await flush(); }
  assert.ok(listCalls <= 25, `at most 25 reads in 2 minutes, got ${listCalls}`);
  const after = listCalls;
  t.mock.timers.tick(60000); await flush();
  assert.strictEqual(listCalls, after);
});
