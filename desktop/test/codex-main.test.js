// Codex profiles in the desktop app: what main/codex.js lets the window run and
// how it reads `cca codex list --json`. Run with: node --test 'desktop/test/*.test.js'
'use strict';
const test = require('node:test');
const assert = require('node:assert');
const childProcess = require('child_process');
const { EventEmitter } = require('events');
const fs = require('fs');
const os = require('os');
const path = require('path');

const desktop = path.join(__dirname, '..');
const repo = path.join(desktop, '..');
const codex = require(path.join(desktop, 'main', 'codex.js'));

const ROOT = '/Users/me/.claude-accounts/codex';
const listJson = (over = {}) => JSON.stringify({
  version: 1, root: ROOT, codexFound: true, default: 'work', wrapper: false,
  profiles: [
    { name: 'work', home: ROOT + '/homes/work', store: 'keyring', loggedIn: true, isDefault: true, folders: ['/Users/me/w'] },
    { name: 'personal', home: ROOT + '/homes/personal', store: 'file', loggedIn: false, isDefault: false, folders: [] },
  ],
  ...over,
});
const ok = (stdout) => ({ code: 0, stdout, stderr: '' });

// --- what codex:run accepts --------------------------------------------------

test('codex:run accepts exactly the six forms the window uses', () => {
  const cases = [
    [['add', 'work'], ['codex', 'add', 'work']],
    [['bind', 'work', '/Users/me/project'], ['codex', 'bind', 'work', '/Users/me/project']],
    [['unbind', '/Users/me/project'], ['codex', 'unbind', '/Users/me/project']],
    [['default', 'work'], ['codex', 'default', 'work']],
    [['default', '--clear'], ['codex', 'default', '--clear']],
    [['wrapper', 'on'], ['codex', 'wrapper', 'on']],
    [['wrapper', 'off'], ['codex', 'wrapper', 'off']],
    [['remove', 'client_2-x'], ['codex', 'remove', 'client_2-x']],
  ];
  for (const [args, argv] of cases) assert.deepStrictEqual(codex.runArgs(args), argv, JSON.stringify(args));
});

test('codex:run refuses everything else', () => {
  const bad = [
    [], 'add', null, [1], ['run', 'work'], ['logout', 'work'], ['login', 'work'], ['use', 'work'],
    ['status', 'work'], ['list', '--json'], ['wrapper', 'status'], ['add'], ['add', 'work', '--store', 'file'],
    ['add', 'Work'], ['add', '-x'], ['add', 'a'.repeat(33)], ['add', 'a/b'], ['add', 'a b'], ['remove', '../x'],
    ['bind', 'work'], ['bind', 'work', 'relative/dir'], ['bind', 'work', '/ok', 'extra'], ['bind', 'work', '/a\0b'],
    ['unbind'], ['unbind', 'relative'], ['unbind', '/a\nb'], ['default'], ['default', '--clear', 'x'],
    ['constructor', 'x'], ['__proto__', 'x'], ['toString'],
  ];
  for (const args of bad) assert.strictEqual(codex.runArgs(args), null, JSON.stringify(args));
  assert.ok(codex.runArgs(['add', 'a'.repeat(32)]), '32 characters is the CLI limit');
});

// --- reading the list ----------------------------------------------------------

test('a version 1 list is ok, and codexFound false is kept', () => {
  const r = codex.parseList(ok(listJson()));
  assert.strictEqual(r.state, 'ok');
  assert.strictEqual(r.data.profiles.length, 2);
  assert.strictEqual(codex.parseList(ok(listJson({ codexFound: false }))).data.codexFound, false);
});

test('a cca without `codex` (0.2.x zsh or PowerShell) is unsupported, not an error', () => {
  const zsh = { code: 1, stdout: '', stderr: "cca: unknown command 'codex'\nusage: ..." };
  const ps1 = { code: 1, stdout: '', stderr: "unknown command 'codex'" };
  assert.deepStrictEqual(codex.parseList(zsh), { state: 'unsupported' });
  assert.deepStrictEqual(codex.parseList(ps1), { state: 'unsupported' });
});

test('anything else is an error with a readable reason', () => {
  for (const r of [
    ok('{"version":2,"root":"/x","profiles":[]}'), ok('not json'), ok(''), ok('{"version":1,"root":"/x"}'),
    ok('{"version":1,"profiles":[]}'), { code: 2, stdout: '', stderr: 'something broke\nmore' },
  ]) {
    const p = codex.parseList(r);
    assert.strictEqual(p.state, 'error', JSON.stringify(r));
    assert.ok(typeof p.error === 'string' && p.error && !p.error.includes('\n'), p.error);
  }
  assert.strictEqual(codex.parseList({ code: 2, stdout: '', stderr: 'something broke\nmore' }).error, 'something broke');
});

// --- the home a profile terminal may use -----------------------------------------

test('a profile home is used only when it is <root>/homes/<name>', () => {
  const data = JSON.parse(listJson());
  assert.strictEqual(codex.checkedHome(data, 'work', 'darwin'), ROOT + '/homes/work');
  assert.strictEqual(codex.checkedHome(data, 'nobody', 'darwin'), null);
  for (const home of ['/tmp/elsewhere', ROOT + '/homes/other', 'relative/homes/work', ROOT + '/homes/work\n', ROOT + '/homes/../homes/work/x']) {
    const d = JSON.parse(listJson());
    d.profiles[0].home = home;
    assert.strictEqual(codex.checkedHome(d, 'work', 'darwin'), null, home);
  }
  const win = { root: 'C:\\Users\\me\\.claude-accounts\\codex', profiles: [{ name: 'work', home: 'C:\\Users\\me\\.claude-accounts\\codex\\homes\\work' }] };
  assert.strictEqual(codex.checkedHome(win, 'work', 'win32'), win.profiles[0].home);
  win.profiles[0].home = 'C:\\Temp\\work';
  assert.strictEqual(codex.checkedHome(win, 'work', 'win32'), null);
});

test('the profile environment sets CODEX_HOME and drops the scrubbed variables in any casing', () => {
  const env = codex.profileEnv({ PATH: '/bin', CODEX_API_KEY: 'k', Codex_Access_Token: 't', OPENAI_API_KEY: 'kept', CODEX_HOME: '/old' }, '/h/work');
  assert.strictEqual(env.CODEX_HOME, '/h/work');
  assert.strictEqual(env.PATH, '/bin');
  assert.strictEqual(env.OPENAI_API_KEY, 'kept', 'provider keys pass through, as in the CLI (Phase 1 D5)');
  for (const k of Object.keys(env)) assert.ok(!codex.SCRUB.includes(k.toUpperCase()), k);
});

test('the scrub list matches the one in cca.zsh and cca.ps1', () => {
  const zsh = fs.readFileSync(path.join(repo, 'cca.zsh'), 'utf8');
  const ps1 = fs.readFileSync(path.join(repo, 'cca.ps1'), 'utf8');
  const fromZsh = /_CCA_CODEX_SCRUB=\(([^)]*)\)/.exec(zsh)[1].trim().split(/\s+/);
  const fromPs1 = [.../\$script:CCA_CODEX_SCRUB\s*=\s*@\(([^)]*)\)/.exec(ps1)[1].matchAll(/'([^']+)'/g)].map((m) => m[1]);
  assert.deepStrictEqual([...codex.SCRUB].sort(), [...fromZsh].sort());
  assert.deepStrictEqual([...codex.SCRUB].sort(), [...fromPs1].sort());
});

// --- finding codex on macOS ----------------------------------------------------

function scratch() { return fs.mkdtempSync(path.join(os.tmpdir(), 'cca-codex-test-')); }
function script(dir, name, body) {
  const f = path.join(dir, name);
  fs.writeFileSync(f, '#!/bin/sh\n' + body + '\n', { mode: 0o755 });
  return f;
}

test('the lookup takes the last absolute path that is an executable file', () => {
  const dir = scratch();
  try {
    const bin = script(dir, 'codex', 'exit 0');
    const plain = path.join(dir, 'plain');
    fs.writeFileSync(plain, 'x', { mode: 0o644 });
    assert.strictEqual(codex.pickBin(`welcome to my shell\n${bin}\n`), bin);
    assert.strictEqual(codex.pickBin(`${bin}\n${plain}\n`), bin, 'a file that cannot run is skipped');
    assert.strictEqual(codex.pickBin(`${bin}\n${dir}\n`), bin, 'a folder is skipped');
    assert.strictEqual(codex.pickBin('codex\n'), null, 'a function or alias name is not a path');
    assert.strictEqual(codex.pickBin(''), null);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test('the login shell lookup returns what the shell prints', { skip: process.platform === 'win32' }, async () => {
  const dir = scratch();
  try {
    const bin = script(dir, 'codex', 'exit 0');
    const shell = script(dir, 'fakezsh', `echo "$@" > "${dir}/args"\necho banner\necho "${bin}"`);
    assert.strictEqual(await codex.lookupCodex(shell, 5000), bin);
    assert.strictEqual(fs.readFileSync(path.join(dir, 'args'), 'utf8').trim(), '-l -i -c whence -p codex',
      'whence -p skips the cca codex wrapper function');
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test('a login shell that hangs is cut off, children included', { skip: process.platform === 'win32' }, async () => {
  const dir = scratch();
  try {
    const shell = script(dir, 'hangzsh', `sleep 30 &\necho $! > "${dir}/child"\nwait`);
    // 1.5 s gives the fake shell time to start its child on a busy machine.
    const t0 = Date.now();
    assert.strictEqual(await codex.lookupCodex(shell, 1500), null);
    assert.ok(Date.now() - t0 < 5000, 'returned soon after the timeout');
    assert.ok(fs.existsSync(path.join(dir, 'child')), 'the fake shell started its child before the timeout');
    const child = Number(fs.readFileSync(path.join(dir, 'child'), 'utf8'));
    await new Promise((r) => setTimeout(r, 200));
    assert.throws(() => process.kill(child, 0), /ESRCH/, 'the shell\'s child was killed too');
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

// --- listProfiles, profileStatus, profileHome with a fake cca ------------------

function fake(results) {
  const calls = [];
  const run = async (args) => { calls.push(args); return results.length > 1 ? results.shift() : results[0]; };
  return { run, calls };
}

test('on macOS a list without codex looks it up once and reads the list again', async () => {
  const env = {};
  let lookups = 0;
  const { run, calls } = fake([ok(listJson({ codexFound: false })), ok(listJson())]);
  const c = codex.createCodex({ run, env, platform: 'darwin', lookup: async () => { lookups += 1; return '/opt/x/bin/codex'; } });
  const r = await c.listProfiles();
  assert.strictEqual(r.state, 'ok');
  assert.strictEqual(r.data.codexFound, true);
  assert.strictEqual(env.CCA_CODEX_BIN, '/opt/x/bin/codex');
  assert.deepStrictEqual(calls, [['codex', 'list', '--json'], ['codex', 'list', '--json']]);
  await c.listProfiles();
  assert.strictEqual(lookups, 1, 'not looked up again while it is known');
});

test('a failed lookup is not repeated until Check Again', async () => {
  const env = {};
  let lookups = 0;
  const { run } = fake([ok(listJson({ codexFound: false }))]);
  const c = codex.createCodex({ run, env, platform: 'darwin', lookup: async () => { lookups += 1; return null; } });
  assert.strictEqual((await c.listProfiles()).data.codexFound, false);
  await c.listProfiles();
  assert.strictEqual(lookups, 1);
  await c.listProfiles({ recheck: true });
  assert.strictEqual(lookups, 2);
  assert.strictEqual(env.CCA_CODEX_BIN, undefined);
});

test('no lookup on Windows, or when the user set CCA_CODEX_BIN', async () => {
  for (const [platform, env] of [['win32', {}], ['darwin', { CCA_CODEX_BIN: '/mine/codex' }]]) {
    let lookups = 0;
    const { run } = fake([ok(listJson({ codexFound: false }))]);
    const c = codex.createCodex({ run, env, platform, lookup: async () => { lookups += 1; return '/x'; } });
    await c.listProfiles({ recheck: true });
    assert.strictEqual(lookups, 0, platform);
  }
});

test('Check Again replaces a path this app found, never one the user set', async () => {
  const env = {};
  const found = ['/old/codex', '/new/codex'];
  const { run } = fake([ok(listJson({ codexFound: false }))]);
  const c = codex.createCodex({ run, env, platform: 'darwin', lookup: async () => found.shift() });
  await c.listProfiles();
  assert.strictEqual(env.CCA_CODEX_BIN, '/old/codex');
  await c.listProfiles({ recheck: true });
  assert.strictEqual(env.CCA_CODEX_BIN, '/new/codex');
});

test('status passes on only the masked account and the sign-in state', async () => {
  const status = { version: 1, name: 'work', reason: 'named', home: '/h', store: 'keyring', loggedIn: true,
    account: 'a***@example.com (plus)', codexFound: true, sharedRoots: ['/x'], env: ['OPENAI_API_KEY'] };
  const { run, calls } = fake([ok(JSON.stringify(status))]);
  const c = codex.createCodex({ run, env: {}, platform: 'darwin' });
  assert.deepStrictEqual(await c.profileStatus('work'), { ok: true, data: { account: 'a***@example.com (plus)', loggedIn: true } });
  assert.deepStrictEqual(calls, [['codex', 'status', 'work', '--json']]);
  const r = await c.profileStatus('Bad Name');
  assert.strictEqual(r.ok, false);
  assert.strictEqual(calls.length, 1, 'a bad name runs nothing');
});

test('profileHome reads the list now and returns only a checked home', async () => {
  const { run, calls } = fake([ok(listJson())]);
  const c = codex.createCodex({ run, env: {}, platform: 'darwin' });
  assert.strictEqual(await c.profileHome('work'), ROOT + '/homes/work');
  assert.strictEqual(await c.profileHome('nobody'), null);
  assert.strictEqual(await c.profileHome('../x'), null);
  assert.strictEqual(calls.length, 2, 'one fresh read per valid name, none for a bad one');
});

// --- the CLI bridge gives cca no keyboard -----------------------------------------

test('runCca starts cca with no stdin, so a cca prompt can never wait for input', async () => {
  const seen = [];
  const realSpawn = childProcess.spawn;
  const ccaPath = require.resolve(path.join(desktop, 'main', 'cca.js'));
  const cached = require.cache[ccaPath];
  delete require.cache[ccaPath];
  childProcess.spawn = (file, argv, opts) => {
    seen.push(opts);
    const p = new EventEmitter();
    p.stdout = new EventEmitter();
    p.stderr = new EventEmitter();
    p.kill = () => {};
    setImmediate(() => p.emit('close', 0));
    return p;
  };
  try {
    const { runCca } = require(ccaPath);
    await runCca(['codex', 'list', '--json']);
  } finally {
    childProcess.spawn = realSpawn;
    delete require.cache[ccaPath];
    if (cached) require.cache[ccaPath] = cached;
  }
  assert.strictEqual(seen.length, 1);
  assert.strictEqual(seen[0].stdio[0], 'ignore');
});
