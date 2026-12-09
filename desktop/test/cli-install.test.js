// The macOS app's copy of cca.zsh, run with: node --test desktop/test
// main/cli-install.js decides whether the app may install or replace
// $CCA_HOME/cca.zsh with the copy it carries, and does the file work. Every test
// here uses a temporary folder: never the real ~/.claude-accounts.
'use strict';
const test = require('node:test');
const assert = require('node:assert');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');

const cli = require('../main/cli-install');

const desktop = path.join(__dirname, '..');
const repo = path.join(desktop, '..');
const sha = (buf) => crypto.createHash('sha256').update(buf).digest('hex');

// A cca.zsh body with a version line, the way sync-version.js writes it.
const zsh = (version, extra = '') => Buffer.from(
  `# cca test copy\n${version === null ? '' : `typeset -g CCA_VERSION=${version}\n`}cca() { :; }\n${extra}`);

const BUNDLED = zsh('0.5.0');
const OLD_RELEASE = zsh('0.2.1');
const OLD_UNVERSIONED = zsh(null, '# 0.1.x\n');
const RELEASES = {
  '0.1.3': sha(OLD_UNVERSIONED),
  '0.1.4': sha(OLD_UNVERSIONED),
  '0.2.1': sha(OLD_RELEASE),
  '0.5.0': sha(zsh('0.5.0', '# the real 0.5.0 release\n')),
};

const decide = (over) => cli.decide({
  bundled: BUNDLED, installed: null, isLink: false, marker: null, releases: RELEASES, ...over,
});

// ---- parseVersion / compareVersions ----

test('parseVersion reads the version line', () => {
  assert.strictEqual(cli.parseVersion(zsh('0.4.0')), '0.4.0');
  assert.strictEqual(cli.parseVersion(Buffer.from('a\r\ntypeset -g CCA_VERSION=1.2.3\r\nb\r\n')), '1.2.3');
});

test('parseVersion gives null without a version line, or with an indented one', () => {
  assert.strictEqual(cli.parseVersion(OLD_UNVERSIONED), null);
  assert.strictEqual(cli.parseVersion(Buffer.from('  typeset -g CCA_VERSION=0.4.0\n')), null);
  assert.strictEqual(cli.parseVersion(Buffer.from('typeset -g CCA_VERSION=0.4\n')), null);
});

test('compareVersions orders by number, and null is older than any version', () => {
  assert.strictEqual(cli.compareVersions('0.10.0', '0.9.9'), 1);
  assert.strictEqual(cli.compareVersions('0.4.0', '0.4.0'), 0);
  assert.strictEqual(cli.compareVersions('0.4.0', '1.0.0'), -1);
  assert.strictEqual(cli.compareVersions(null, '0.2.0'), -1);
  assert.strictEqual(cli.compareVersions('0.2.0', null), 1);
  assert.strictEqual(cli.compareVersions(null, null), 0);
});

// ---- decide: one test per row of the plan's table (4.2) ----

test('no installed file: install', () => {
  assert.deepStrictEqual(decide({}), { action: 'install', reason: 'missing', from: null, to: '0.5.0' });
});

test('installed file equals the bundled one: nothing', () => {
  assert.deepStrictEqual(decide({ installed: Buffer.from(BUNDLED) }),
    { action: 'none', reason: 'same', from: '0.5.0', to: '0.5.0' });
});

test('installed file is newer: nothing, even when the app wrote it', () => {
  const newer = zsh('0.6.0');
  assert.deepStrictEqual(decide({ installed: newer }),
    { action: 'none', reason: 'newer', from: '0.6.0', to: '0.5.0' });
  assert.strictEqual(decide({ installed: newer, marker: sha(newer) }).action, 'none');
});

test('an older copy the app wrote: replace without a backup', () => {
  const mine = zsh('0.4.9', '# written by an older app\n');
  assert.deepStrictEqual(decide({ installed: mine, marker: sha(mine) }),
    { action: 'replace', reason: 'app-written', from: '0.4.9', to: '0.5.0' });
});

test('a copy the app wrote with the same version but other bytes: replace', () => {
  const mine = zsh('0.5.0', '# an earlier build of the same version\n');
  assert.strictEqual(decide({ installed: mine, marker: sha(mine) }).action, 'replace');
});

test('the marker may end with a newline; an empty marker matches nothing', () => {
  const mine = zsh('0.4.9', '# mine\n');
  assert.strictEqual(decide({ installed: mine, marker: `${sha(mine)}\n` }).action, 'replace');
  assert.strictEqual(decide({ installed: mine, marker: '' }).reason, 'not-a-release');
});

test('an older released copy: back it up, then replace', () => {
  assert.deepStrictEqual(decide({ installed: Buffer.from(OLD_RELEASE) }),
    { action: 'backup-and-replace', reason: 'released', from: '0.2.1', to: '0.5.0' });
});

test('a released copy without a version line is named after the last release that shipped it', () => {
  assert.deepStrictEqual(decide({ installed: Buffer.from(OLD_UNVERSIONED) }),
    { action: 'backup-and-replace', reason: 'released', from: '0.1.4', to: '0.5.0' });
});

test('a released copy of the same version as a different bundled file: nothing', () => {
  const release = zsh('0.5.0', '# the real 0.5.0 release\n');
  assert.deepStrictEqual(decide({ installed: release }),
    { action: 'none', reason: 'same-version', from: '0.5.0', to: '0.5.0' });
});

test('a copy changed by hand or taken from the source: nothing', () => {
  const edited = Buffer.concat([OLD_RELEASE, Buffer.from('# my change\n')]);
  assert.deepStrictEqual(decide({ installed: edited }),
    { action: 'none', reason: 'not-a-release', from: '0.2.1', to: '0.5.0' });
});

test('a link is left alone, even to a released copy', () => {
  assert.deepStrictEqual(decide({ installed: Buffer.from(OLD_RELEASE), isLink: true }),
    { action: 'none', reason: 'link', from: '0.2.1', to: '0.5.0' });
});

test('a broken link is left alone, not taken for a missing file', () => {
  assert.deepStrictEqual(decide({ installed: null, isLink: true }),
    { action: 'none', reason: 'link', from: null, to: '0.5.0' });
});

// ---- installCli: the file work, in a temporary CCA_HOME ----

function tmpHome() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'cca-cli-test-'));
  return { root, home: path.join(root, 'home') };
}
const leftovers = (home) => fs.readdirSync(home).filter((f) => f.includes('.tmp'));
const mode = (p) => fs.statSync(p).mode & 0o777;

test('installCli installs into a missing CCA_HOME with private folders and a marker', () => {
  const { root, home } = tmpHome();
  try {
    const r = cli.installCli({ home, bundled: BUNDLED, releases: RELEASES });
    assert.strictEqual(r.action, 'install');
    assert.strictEqual(r.error, undefined);
    assert.ok(fs.readFileSync(path.join(home, 'cca.zsh')).equals(BUNDLED));
    assert.strictEqual(fs.readFileSync(path.join(home, 'cca.zsh.app-sha256'), 'utf8'), sha(BUNDLED));
    assert.strictEqual(mode(home), 0o700);
    assert.strictEqual(mode(path.join(home, 'profiles')), 0o700);
    assert.strictEqual(mode(path.join(home, 'cca.zsh')), 0o644);
    assert.deepStrictEqual(leftovers(home), []);
  } finally { fs.rmSync(root, { recursive: true, force: true }); }
});

test('installCli backs up an older released copy before it replaces it', () => {
  const { root, home } = tmpHome();
  try {
    fs.mkdirSync(home);
    fs.writeFileSync(path.join(home, 'cca.zsh'), OLD_RELEASE);
    const r = cli.installCli({ home, bundled: BUNDLED, releases: RELEASES });
    assert.strictEqual(r.action, 'backup-and-replace');
    assert.strictEqual(r.backup, 'cca.zsh.bak-0.2.1');
    assert.ok(fs.readFileSync(path.join(home, 'cca.zsh.bak-0.2.1')).equals(OLD_RELEASE));
    assert.ok(fs.readFileSync(path.join(home, 'cca.zsh')).equals(BUNDLED));
    assert.strictEqual(fs.readFileSync(path.join(home, 'cca.zsh.app-sha256'), 'utf8'), sha(BUNDLED));
    assert.deepStrictEqual(leftovers(home), []);
  } finally { fs.rmSync(root, { recursive: true, force: true }); }
});

test('installCli never overwrites an existing backup', () => {
  const { root, home } = tmpHome();
  try {
    fs.mkdirSync(home);
    fs.writeFileSync(path.join(home, 'cca.zsh'), OLD_RELEASE);
    fs.writeFileSync(path.join(home, 'cca.zsh.bak-0.2.1'), 'something else\n');
    const r = cli.installCli({ home, bundled: BUNDLED, releases: RELEASES });
    assert.strictEqual(r.backup, 'cca.zsh.bak-0.2.1-2');
    assert.strictEqual(fs.readFileSync(path.join(home, 'cca.zsh.bak-0.2.1'), 'utf8'), 'something else\n');
    assert.ok(fs.readFileSync(path.join(home, 'cca.zsh.bak-0.2.1-2')).equals(OLD_RELEASE));
  } finally { fs.rmSync(root, { recursive: true, force: true }); }
});

test('installCli reuses a backup that already holds the same bytes', () => {
  const { root, home } = tmpHome();
  try {
    fs.mkdirSync(home);
    fs.writeFileSync(path.join(home, 'cca.zsh'), OLD_RELEASE);
    fs.writeFileSync(path.join(home, 'cca.zsh.bak-0.2.1'), OLD_RELEASE);
    const r = cli.installCli({ home, bundled: BUNDLED, releases: RELEASES });
    assert.strictEqual(r.backup, 'cca.zsh.bak-0.2.1');
    assert.ok(!fs.existsSync(path.join(home, 'cca.zsh.bak-0.2.1-2')));
  } finally { fs.rmSync(root, { recursive: true, force: true }); }
});

test('installCli leaves a hand-edited copy and writes no marker', () => {
  const { root, home } = tmpHome();
  try {
    fs.mkdirSync(home);
    const file = path.join(home, 'cca.zsh');
    const edited = Buffer.concat([OLD_RELEASE, Buffer.from('# my change\n')]);
    fs.writeFileSync(file, edited);
    const before = fs.statSync(file).mtimeMs;
    const r = cli.installCli({ home, bundled: BUNDLED, releases: RELEASES });
    assert.strictEqual(r.action, 'none');
    assert.strictEqual(r.reason, 'not-a-release');
    assert.ok(fs.readFileSync(file).equals(edited));
    assert.strictEqual(fs.statSync(file).mtimeMs, before);
    assert.ok(!fs.existsSync(path.join(home, 'cca.zsh.app-sha256')));
  } finally { fs.rmSync(root, { recursive: true, force: true }); }
});

test('installCli keeps a link a link', () => {
  const { root, home } = tmpHome();
  try {
    fs.mkdirSync(home);
    const target = path.join(root, 'checkout-cca.zsh');
    fs.writeFileSync(target, OLD_RELEASE);
    fs.symlinkSync(target, path.join(home, 'cca.zsh'));
    const r = cli.installCli({ home, bundled: BUNDLED, releases: RELEASES });
    assert.strictEqual(r.reason, 'link');
    assert.ok(fs.lstatSync(path.join(home, 'cca.zsh')).isSymbolicLink());
    assert.ok(fs.readFileSync(target).equals(OLD_RELEASE));
  } finally { fs.rmSync(root, { recursive: true, force: true }); }
});

test('installCli leaves a broken link in place', () => {
  const { root, home } = tmpHome();
  try {
    fs.mkdirSync(home);
    fs.symlinkSync(path.join(root, 'moved-away', 'cca.zsh'), path.join(home, 'cca.zsh'));
    const r = cli.installCli({ home, bundled: BUNDLED, releases: RELEASES });
    assert.strictEqual(r.reason, 'link');
    assert.ok(fs.lstatSync(path.join(home, 'cca.zsh')).isSymbolicLink());
  } finally { fs.rmSync(root, { recursive: true, force: true }); }
});

test('installCli replaces an older copy it wrote, without a backup', () => {
  const { root, home } = tmpHome();
  try {
    fs.mkdirSync(home);
    const mine = zsh('0.4.9', '# mine\n');
    fs.writeFileSync(path.join(home, 'cca.zsh'), mine);
    fs.writeFileSync(path.join(home, 'cca.zsh.app-sha256'), sha(mine));
    const r = cli.installCli({ home, bundled: BUNDLED, releases: RELEASES });
    assert.strictEqual(r.action, 'replace');
    assert.strictEqual(r.backup, undefined);
    assert.ok(fs.readFileSync(path.join(home, 'cca.zsh')).equals(BUNDLED));
    assert.deepStrictEqual(fs.readdirSync(home).filter((f) => f.startsWith('cca.zsh.bak')), []);
  } finally { fs.rmSync(root, { recursive: true, force: true }); }
});

test('installCli reports a failed write and keeps the old file', { skip: process.getuid && process.getuid() === 0 }, () => {
  const { root, home } = tmpHome();
  try {
    fs.mkdirSync(home);
    fs.writeFileSync(path.join(home, 'cca.zsh'), OLD_RELEASE);
    fs.chmodSync(home, 0o500);
    const r = cli.installCli({ home, bundled: BUNDLED, releases: RELEASES });
    fs.chmodSync(home, 0o700);
    assert.strictEqual(r.action, 'backup-and-replace');
    assert.ok(r.error && r.error.length > 0, 'an error message');
    assert.ok(fs.readFileSync(path.join(home, 'cca.zsh')).equals(OLD_RELEASE));
    assert.deepStrictEqual(leftovers(home), []);
  } finally {
    try { fs.chmodSync(home, 0o700); } catch (e) { /* already */ }
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('installCli wants an absolute CCA_HOME', () => {
  assert.throws(() => cli.installCli({ home: 'relative/home', bundled: BUNDLED, releases: RELEASES }), /absolute/);
});

// ---- the release list shipped with the app ----

test('the release list holds a SHA-256 for every entry', () => {
  const list = cli.loadReleases();
  assert.ok(Object.keys(list).length > 0);
  for (const [v, h] of Object.entries(list)) {
    assert.match(v, /^\d+\.\d+\.\d+$/, `version key ${v}`);
    assert.match(h, /^[0-9a-f]{64}$/, `hash of ${v}`);
  }
});

test('every released version from 0.2.0 on is in the release list, except the one this app ships', () => {
  const pkg = JSON.parse(fs.readFileSync(path.join(desktop, 'package.json'), 'utf8'));
  const changelog = fs.readFileSync(path.join(repo, 'CHANGELOG.md'), 'utf8');
  const released = [...changelog.matchAll(/^## \[(\d+\.\d+\.\d+)\]/gm)].map((m) => m[1]);
  assert.ok(released.length > 0, 'CHANGELOG has version headings');
  const list = cli.loadReleases();
  const missing = released.filter((v) => cli.compareVersions(v, '0.2.0') >= 0 && v !== pkg.version && !list[v]);
  assert.deepStrictEqual(missing, [], 'add the released cca.zsh hash to desktop/main/cli-releases.json');
});

test('the cca.zsh in the repo has a version line equal to package.json', () => {
  const pkg = JSON.parse(fs.readFileSync(path.join(desktop, 'package.json'), 'utf8'));
  assert.strictEqual(cli.parseVersion(fs.readFileSync(path.join(repo, 'cca.zsh'))), pkg.version);
});
