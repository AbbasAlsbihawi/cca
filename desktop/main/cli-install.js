'use strict';
// macOS: the app carries cca.zsh (Contents/Resources/cli/cca.zsh) and keeps
// $CCA_HOME/cca.zsh current, because the app, the launchd jobs, the launcher apps
// and the user's shells all load that one file. It replaces only a copy it wrote
// or a byte-for-byte released copy (after a backup); never a newer copy, a link or
// a copy changed by hand. No Electron import, so plain node can test it.
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const FILE = 'cca.zsh';
const MARKER = 'cca.zsh.app-sha256';
const FILE_MODE = 0o644;
const VERSION_RE = /^typeset -g CCA_VERSION=(\d+\.\d+\.\d+)\r?$/m;

const sha256 = (buf) => crypto.createHash('sha256').update(buf).digest('hex');

// The version line of a cca.zsh, or null: copies before 0.2.0 have none.
function parseVersion(buf) {
  const m = VERSION_RE.exec(buf.toString('utf8'));
  return m ? m[1] : null;
}

// -1, 0 or 1. No version (null) is older than any version.
function compareVersions(a, b) {
  if (a === b) return 0;
  if (a === null) return -1;
  if (b === null) return 1;
  const x = a.split('.').map(Number);
  const y = b.split('.').map(Number);
  for (let i = 0; i < 3; i++) {
    if (x[i] !== y[i]) return x[i] < y[i] ? -1 : 1;
  }
  return 0;
}

// The last release that shipped exactly these bytes, or null.
function releaseOf(hash, releases) {
  let last = null;
  for (const [version, h] of Object.entries(releases)) {
    if (h === hash && compareVersions(version, last) > 0) last = version;
  }
  return last;
}

// Released versions of cca.zsh and their SHA-256, shipped with the app.
function loadReleases() {
  return JSON.parse(fs.readFileSync(path.join(__dirname, 'cli-releases.json'), 'utf8'));
}

// What to do with the installed copy (installed is null when there is none).
// Returns { action, reason, from, to }; action is install, replace,
// backup-and-replace or none. Rows in the order of the plan's table.
function decide({ bundled, installed, isLink, marker, releases }) {
  const hash = installed ? sha256(installed) : null;
  const released = hash ? releaseOf(hash, releases) : null;
  const from = installed ? parseVersion(installed) || released : null;
  const to = parseVersion(bundled);
  const result = (action, reason) => ({ action, reason, from, to });

  if (isLink) return result('none', 'link');
  if (!installed) return result('install', 'missing');
  if (hash === sha256(bundled)) return result('none', 'same');
  const order = compareVersions(from, to);
  if (order > 0) return result('none', 'newer');
  if (marker && hash === marker.trim()) return result('replace', 'app-written');
  if (released) return order < 0 ? result('backup-and-replace', 'released') : result('none', 'same-version');
  return result('none', 'not-a-release');
}

function readOrNull(file) {
  try {
    return fs.readFileSync(file);
  } catch (err) {
    if (err.code === 'ENOENT') return null;
    throw err;
  }
}

// Writes through a temporary file in the same folder and a rename, so a reader
// (a launchd job loads cca.zsh every minute) sees the old or the new file, never half.
function writeAtomic(file, buf) {
  const tmp = path.join(path.dirname(file),
    `.${path.basename(file)}.tmp-${process.pid}-${crypto.randomBytes(4).toString('hex')}`);
  try {
    fs.writeFileSync(tmp, buf, { flag: 'wx', mode: FILE_MODE });
    fs.chmodSync(tmp, FILE_MODE);
    fs.renameSync(tmp, file);
  } catch (err) {
    try { fs.unlinkSync(tmp); } catch (e) { /* never created */ }
    throw err;
  }
}

// Copies the installed file to cca.zsh.bak-<version>, or -2, -3 ... when that
// name already holds other bytes. Never overwrites a backup. Returns the name.
function backup(home, buf, version) {
  const base = `${FILE}.bak-${version || 'unknown'}`;
  for (let n = 1; n <= 99; n++) {
    const name = n === 1 ? base : `${base}-${n}`;
    const have = readOrNull(path.join(home, name));
    if (have && have.equals(buf)) return name;
    if (!have) {
      writeAtomic(path.join(home, name), buf);
      return name;
    }
  }
  throw new Error(`no free name for a backup of ${FILE} (${base})`);
}

// The folder modes install.sh sets, for folders this call creates.
function makePrivateDir(dir) {
  if (fs.mkdirSync(dir, { recursive: true, mode: 0o700 }) !== undefined) fs.chmodSync(dir, 0o700);
}

// Brings $CCA_HOME/cca.zsh in line with the bundled copy when decide() allows it.
// Returns decide()'s result, plus backup (the name used) and error (a message, when
// a read or write failed: the old file is then still in place). Throws only on a
// relative home, so a caller can never write into the working folder.
function installCli({ home, bundled, releases = loadReleases() }) {
  if (typeof home !== 'string' || !path.isAbsolute(home)) throw new Error('CCA_HOME must be an absolute path');
  const file = path.join(home, FILE);
  let result = { action: 'none', reason: 'error', from: null, to: parseVersion(bundled) };
  try {
    let isLink = false;
    try {
      isLink = fs.lstatSync(file).isSymbolicLink();
    } catch (err) {
      if (err.code !== 'ENOENT') throw err;
    }
    const installed = isLink ? null : readOrNull(file);
    const marker = readOrNull(path.join(home, MARKER));
    result = decide({ bundled, installed, isLink, marker: marker && marker.toString('utf8'), releases });
    if (result.action === 'none') return result;
    if (result.action === 'install') {
      makePrivateDir(home);
      makePrivateDir(path.join(home, 'profiles'));
    }
    if (result.action === 'backup-and-replace') result.backup = backup(home, installed, result.from);
    writeAtomic(file, bundled);
    writeAtomic(path.join(home, MARKER), Buffer.from(sha256(bundled)));
    return result;
  } catch (err) {
    return { ...result, error: String((err && err.message) || err) };
  }
}

// One line for the General page about installCli()'s result, or null when there is
// nothing to say. home is the folder as the user knows it (~/.claude-accounts).
function cliMessage(r, home) {
  if (!r) return null;
  if (r.error) {
    const step = { install: 'install', replace: 'update', 'backup-and-replace': 'update' }[r.action] || 'check';
    return `CCA could not ${step} ${FILE}: ${r.error}`;
  }
  switch (r.action) {
    case 'install':
      return `CCA installed cca ${r.to} in ${home}. For the cca command in Terminal, run install.sh once.`;
    case 'replace':
      return `CCA updated cca from ${r.from} to ${r.to}.`;
    case 'backup-and-replace':
      return `CCA updated cca from ${r.from} to ${r.to} (backup: ${r.backup}).`;
    default:
      if (r.reason === 'not-a-release' && compareVersions(r.from, r.to) < 0) {
        return `Your ${FILE}${r.from ? ` (${r.from})` : ''} is not a copy of a CCA release (changed by hand, or taken from the source), so CCA leaves it alone. Run install.sh to update it to ${r.to}.`;
      }
      return null;
  }
}

module.exports = { parseVersion, compareVersions, decide, installCli, cliMessage, loadReleases };
