// The macOS app keeping $CCA_HOME/cca.zsh current at start (main/cca.js ensureCli)
// and telling the window what it did (app:info, the General page).
// Run with: node --test desktop/test. HOME and CCA_HOME point at temporary folders
// in every test, so a mistake can never reach the real ~/.claude-accounts.
'use strict';
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const Module = require('module');

const desktop = path.join(__dirname, '..');
const repo = path.join(desktop, '..');
const main = (f) => path.join(desktop, 'main', f);
const { cliMessage } = require(main('cli-install.js'));

const zsh = (version) => Buffer.from(`# cca test copy\ntypeset -g CCA_VERSION=${version}\ncca() { :; }\n`);

// A temporary root with a HOME inside it, removed afterwards.
function withRoot(fn) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'cca-wiring-test-'));
  try { return fn(root); } finally { fs.rmSync(root, { recursive: true, force: true }); }
}

// Loads main/cca.js fresh under a fake electron, platform, HOME and CCA_HOME, runs
// fn with it, and puts all of them back.
function withCca({ platform = 'darwin', isPackaged, resourcesPath, home, ccaHome }, fn) {
  const realLoad = Module._load;
  const realPlatform = Object.getOwnPropertyDescriptor(process, 'platform');
  const saved = { res: process.resourcesPath, HOME: process.env.HOME, CCA_HOME: process.env.CCA_HOME };
  const id = require.resolve(main('cca.js'));
  delete require.cache[id];
  Module._load = function load(request, ...rest) {
    return request === 'electron' ? { app: { isPackaged } } : realLoad.call(this, request, ...rest);
  };
  Object.defineProperty(process, 'platform', { value: platform });
  process.resourcesPath = resourcesPath;
  process.env.HOME = home;
  if (ccaHome === undefined) delete process.env.CCA_HOME; else process.env.CCA_HOME = ccaHome;
  try {
    return fn(require(id));
  } finally {
    Module._load = realLoad;
    Object.defineProperty(process, 'platform', realPlatform);
    process.resourcesPath = saved.res;
    process.env.HOME = saved.HOME;
    if (saved.CCA_HOME === undefined) delete process.env.CCA_HOME; else process.env.CCA_HOME = saved.CCA_HOME;
    delete require.cache[id];
  }
}

function resources(root, body) {
  const res = path.join(root, 'Resources');
  fs.mkdirSync(path.join(res, 'cli'), { recursive: true });
  if (body) fs.writeFileSync(path.join(res, 'cli', 'cca.zsh'), body);
  return res;
}

// ---- WP2: the bundle and ensureCli ----

test('the mac build carries cca.zsh as Resources/cli/cca.zsh', () => {
  const pkg = JSON.parse(fs.readFileSync(path.join(desktop, 'package.json'), 'utf8'));
  assert.deepStrictEqual(pkg.build.mac.extraResources, [{ from: '../cca.zsh', to: 'cli/cca.zsh' }]);
});

test('the packaged app installs its cca.zsh into ~/.claude-accounts when there is none', () => withRoot((root) => {
  const home = path.join(root, 'home');
  fs.mkdirSync(home);
  const res = resources(root, zsh('9.1.0'));
  withCca({ isPackaged: true, resourcesPath: res, home }, (cca) => {
    cca.ensureCli();
    const file = path.join(home, '.claude-accounts', 'cca.zsh');
    assert.ok(fs.readFileSync(file).equals(zsh('9.1.0')));
    assert.deepStrictEqual(cca.cliNote(), {
      reason: 'missing',
      message: 'CCA installed cca 9.1.0 in ~/.claude-accounts. For the cca command in Terminal, run install.sh once.',
    });
  });
}));

test('the packaged app uses CCA_HOME when it is set', () => withRoot((root) => {
  const home = path.join(root, 'home');
  const ccaHome = path.join(root, 'elsewhere');
  fs.mkdirSync(home);
  const res = resources(root, zsh('9.1.0'));
  withCca({ isPackaged: true, resourcesPath: res, home, ccaHome }, (cca) => {
    cca.ensureCli();
    assert.ok(fs.existsSync(path.join(ccaHome, 'cca.zsh')));
    assert.ok(!fs.existsSync(path.join(home, '.claude-accounts')));
  });
}));

test('a run from source changes nothing unless CCA_HOME is set', () => withRoot((root) => {
  const home = path.join(root, 'home');
  fs.mkdirSync(home);
  withCca({ isPackaged: false, resourcesPath: undefined, home }, (cca) => {
    cca.ensureCli();
    assert.ok(!fs.existsSync(path.join(home, '.claude-accounts')));
    assert.strictEqual(cca.cliNote(), null);
  });
}));

test('a run from source with CCA_HOME set installs the repo\'s cca.zsh', () => withRoot((root) => {
  const home = path.join(root, 'home');
  const ccaHome = path.join(root, 'test-home');
  fs.mkdirSync(home);
  withCca({ isPackaged: false, resourcesPath: undefined, home, ccaHome }, (cca) => {
    cca.ensureCli();
    assert.ok(fs.readFileSync(path.join(ccaHome, 'cca.zsh')).equals(fs.readFileSync(path.join(repo, 'cca.zsh'))));
  });
}));

test('a missing bundled file is reported, not thrown, and nothing is written', () => withRoot((root) => {
  const home = path.join(root, 'home');
  fs.mkdirSync(home);
  const res = resources(root, null);
  const realError = console.error;
  const logged = [];
  console.error = (...a) => logged.push(a.join(' '));
  try {
    withCca({ isPackaged: true, resourcesPath: res, home }, (cca) => {
      assert.doesNotThrow(() => cca.ensureCli());
      const note = cca.cliNote();
      assert.strictEqual(note.reason, 'error');
      assert.match(note.message, /^CCA could not check cca\.zsh: /);
      assert.ok(!fs.existsSync(path.join(home, '.claude-accounts')));
    });
  } finally { console.error = realError; }
  assert.strictEqual(logged.length, 1);
}));

// ---- WP3: what the window is told ----

const R = (over) => ({ action: 'none', reason: 'same', from: '0.5.0', to: '0.5.0', ...over });
const HOME = '~/.claude-accounts';

test('cliMessage says what the app installed or updated', () => {
  assert.strictEqual(cliMessage(R({ action: 'install', reason: 'missing', from: null }), HOME),
    'CCA installed cca 0.5.0 in ~/.claude-accounts. For the cca command in Terminal, run install.sh once.');
  assert.strictEqual(cliMessage(R({ action: 'replace', reason: 'app-written', from: '0.4.9' }), HOME),
    'CCA updated cca from 0.4.9 to 0.5.0.');
  assert.strictEqual(cliMessage(R({ action: 'backup-and-replace', reason: 'released', from: '0.2.1', backup: 'cca.zsh.bak-0.2.1' }), HOME),
    'CCA updated cca from 0.2.1 to 0.5.0 (backup: cca.zsh.bak-0.2.1).');
});

test('cliMessage explains an old copy it left alone, and is quiet about a current one', () => {
  assert.strictEqual(cliMessage(R({ reason: 'not-a-release', from: '0.2.1' }), HOME),
    'Your cca.zsh (0.2.1) is not a copy of a CCA release (changed by hand, or taken from the source), so CCA leaves it alone. Run install.sh to update it to 0.5.0.');
  assert.strictEqual(cliMessage(R({ reason: 'not-a-release', from: null }), HOME),
    'Your cca.zsh is not a copy of a CCA release (changed by hand, or taken from the source), so CCA leaves it alone. Run install.sh to update it to 0.5.0.');
  assert.strictEqual(cliMessage(R({ reason: 'not-a-release', from: '0.5.0' }), HOME), null);
});

test('cliMessage says nothing when there is nothing to say', () => {
  for (const reason of ['same', 'newer', 'same-version', 'link']) {
    assert.strictEqual(cliMessage(R({ reason }), HOME), null, reason);
  }
  assert.strictEqual(cliMessage(null, HOME), null);
});

test('cliMessage reports a failed write with the step that failed', () => {
  assert.strictEqual(cliMessage(R({ action: 'install', reason: 'missing', from: null, error: 'EACCES' }), HOME),
    'CCA could not install cca.zsh: EACCES');
  assert.strictEqual(cliMessage(R({ action: 'backup-and-replace', reason: 'released', from: '0.2.1', error: 'ENOSPC' }), HOME),
    'CCA could not update cca.zsh: ENOSPC');
  assert.strictEqual(cliMessage(R({ reason: 'error', from: null, to: null, error: 'ENOENT' }), HOME),
    'CCA could not check cca.zsh: ENOENT');
});

test('app:info carries the note for the General page', async () => {
  const handlers = {};
  const realLoad = Module._load;
  const stubbed = [];
  const stub = (file, exports) => {
    const id = require.resolve(file);
    stubbed.push([id, require.cache[id]]);
    require.cache[id] = { id, filename: id, loaded: true, exports };
  };
  Module._load = function load(request, ...rest) {
    if (request !== 'electron') return realLoad.call(this, request, ...rest);
    return {
      app: { getVersion: () => '9.1.0' }, dialog: {}, systemPreferences: {}, Menu: {},
      ipcMain: { handle: (ch, fn) => { handlers[ch] = fn; } },
    };
  };
  const note = { reason: 'released', message: 'CCA updated cca from 0.2.1 to 9.1.0 (backup: cca.zsh.bak-0.2.1).' };
  try {
    const { EventEmitter } = require('events');
    stub(main('cca.js'), { bus: new EventEmitter(), listAccounts: async () => ({}), runCca: async () => ({}), cliNote: () => note });
    stub(main('interactive.js'), { runInteractive: async () => ({}) });
    stub(main('updater'), { checkNow: () => true, updatesEnabled: () => false });
    const ipc = require.resolve(main('ipc.js'));
    delete require.cache[ipc];
    require(ipc).registerIpc({ isDestroyed: () => false, webContents: { send: () => {} } });
    const info = await handlers['app:info']();
    assert.deepStrictEqual(info.cli, note);
  } finally {
    Module._load = realLoad;
    for (const [id, old] of stubbed) { if (old) require.cache[id] = old; else delete require.cache[id]; }
  }
});

test('the General page shows the note in the CCA group', () => {
  const general = fs.readFileSync(path.join(desktop, 'renderer', 'general.js'), 'utf8');
  assert.match(general, /row\('Command-line tool', ctx\.info\.cli\.message\)/);
});
