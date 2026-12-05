'use strict';
// Codex CLI profiles (`cca codex`). The window only ever sees CCA's own JSON and
// runs the few commands listed in RUN_FORMS. Nothing here opens Codex's login
// files, the Keychain, the Credential Manager or ~/.codex.
const { spawn } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { runCca } = require('./cca');

const NAME_RE = /^[a-z0-9][a-z0-9_-]*$/;
const MAX_NAME = 32;
const CONTROL = /[\u0000-\u001f\u007f]/;
const LOOKUP_MS = 5000;

// The variables cca removes for every codex it starts (_CCA_CODEX_SCRUB in
// cca.zsh, $script:CCA_CODEX_SCRUB in cca.ps1; a test keeps the three equal).
const SCRUB = Object.freeze(['CODEX_SQLITE_HOME', 'CODEX_API_KEY', 'CODEX_ACCESS_TOKEN',
  'OPENAI_FEDERATION_RULE_ID', 'OPENAI_IDENTITY_TOKEN_FILE', 'OPENAI_WORKLOAD_IDENTITY_CONTEXT']);

const validName = (n) => typeof n === 'string' && n.length <= MAX_NAME && NAME_RE.test(n);
const pathLib = (platform) => (platform === 'win32' ? path.win32 : path.posix);
const validFolder = (f) => typeof f === 'string' && f.length > 0 && !CONTROL.test(f)
  && pathLib(process.platform).isAbsolute(f);
const firstLine = (s) => String(s || '').split('\n').map((x) => x.trim()).find(Boolean) || '';

// What codex:run accepts: the sub-verb, then a check of the arguments after it.
// A folder is always passed: without one, cca uses its working folder (home here).
const RUN_FORMS = new Map([
  ['add', (a) => a.length === 1 && validName(a[0])],
  ['bind', (a) => a.length === 2 && validName(a[0]) && validFolder(a[1])],
  ['unbind', (a) => a.length === 1 && validFolder(a[0])],
  ['default', (a) => a.length === 1 && (a[0] === '--clear' || validName(a[0]))],
  ['wrapper', (a) => a.length === 1 && (a[0] === 'on' || a[0] === 'off')],
  ['remove', (a) => a.length === 1 && validName(a[0])],
]);

// The cca argv for an allowed codex:run request, or null.
function runArgs(args) {
  if (!Array.isArray(args) || !args.length || !args.every((x) => typeof x === 'string')) return null;
  const [verb, ...rest] = args;
  const check = RUN_FORMS.get(verb);
  return check && check(rest) ? ['codex', verb, ...rest] : null;
}

// One `cca codex list --json` result as { state: 'ok' | 'unsupported' | 'error' }.
function parseList(r) {
  const out = r || {};
  // cca before 0.3.0 (zsh and PowerShell) prints this and runs nothing.
  if (out.code !== 0 && /unknown command 'codex'/.test(out.stderr || '')) return { state: 'unsupported' };
  if (out.code !== 0) {
    return { state: 'error', error: firstLine(out.stderr) || firstLine(out.stdout) || `cca codex list exited with ${out.code}` };
  }
  let data;
  try { data = JSON.parse(out.stdout); } catch (e) { return { state: 'error', error: 'cca codex list printed no valid JSON' }; }
  if (!data || data.version !== 1 || typeof data.root !== 'string' || !Array.isArray(data.profiles)) {
    return { state: 'error', error: 'cca codex list printed a format this app does not know' };
  }
  return { state: 'ok', data };
}

// The profile's home, only when it is exactly <root>/homes/<name>.
function checkedHome(data, name, platform) {
  if (!data || typeof data.root !== 'string' || !Array.isArray(data.profiles) || !validName(name)) return null;
  const p = data.profiles.find((x) => x && x.name === name);
  if (!p || typeof p.home !== 'string' || CONTROL.test(p.home) || CONTROL.test(data.root)) return null;
  const lib = pathLib(platform);
  if (!lib.isAbsolute(p.home) || !lib.isAbsolute(data.root)) return null;
  return p.home === lib.join(data.root, 'homes', name) ? p.home : null;
}

// A copy of `base` in which codex uses the profile in `home`, as `cca codex run` does.
function profileEnv(base, home) {
  const env = {};
  for (const [k, v] of Object.entries(base || {})) {
    if (!SCRUB.includes(k.toUpperCase()) && k.toUpperCase() !== 'CODEX_HOME') env[k] = v;
  }
  env.CODEX_HOME = home;
  return env;
}

// The last line of `out` that is an absolute path to an executable file.
function pickBin(out) {
  const lines = String(out || '').split('\n').map((s) => s.trim()).filter(Boolean).reverse();
  for (const line of lines) {
    if (!line.startsWith('/') || CONTROL.test(line)) continue;
    try {
      if (!fs.statSync(line).isFile()) continue;
      fs.accessSync(line, fs.constants.X_OK);
      return line;
    } catch (e) { /* not this one */ }
  }
  return null;
}

// Asks the user's login shell where codex is: an app opened from Finder does not
// see nvm, volta or a custom npm prefix. `whence -p` skips the cca codex wrapper.
// The shell runs in a group of its own, so a timeout also stops what it started.
function lookupCodex(shell = '/bin/zsh', timeoutMs = LOOKUP_MS) {
  return new Promise((resolve) => {
    let out = '';
    let settled = false;
    let child;
    const done = (v) => { if (!settled) { settled = true; clearTimeout(timer); resolve(v); } };
    const timer = setTimeout(() => {
      try { process.kill(-child.pid, 'SIGKILL'); } catch (e) { /* gone */ }
      done(null);
    }, timeoutMs);
    try {
      child = spawn(shell, ['-l', '-i', '-c', 'whence -p codex'], { stdio: ['ignore', 'pipe', 'ignore'], detached: true, cwd: os.homedir() });
    } catch (e) { done(null); return; }
    child.stdout.on('data', (d) => { if (out.length < 65536) out += d.toString('utf8'); });
    child.on('error', () => done(null));
    child.on('close', () => done(pickBin(out)));
  });
}

// run, env, platform and lookup are injected so tests need no cca and no shell.
function createCodex({ run = runCca, env = process.env, platform, lookup = lookupCodex } = {}) {
  const plat = () => platform || process.platform;
  let lookedUp = false;
  let ours = null; // the CCA_CODEX_BIN this app set, as opposed to one the user set

  // True when it found codex and set CCA_CODEX_BIN, so the list is worth reading again.
  async function findCodex(recheck) {
    if (plat() !== 'darwin') return false;
    if (env.CCA_CODEX_BIN && env.CCA_CODEX_BIN !== ours) return false;
    if (lookedUp && !recheck) return false;
    lookedUp = true;
    const bin = await lookup();
    if (!bin) return false;
    env.CCA_CODEX_BIN = bin;
    ours = bin;
    return true;
  }

  async function listProfiles(opts) {
    const recheck = !!(opts && opts.recheck === true);
    let res = parseList(await run(['codex', 'list', '--json']));
    if (res.state === 'ok' && res.data.codexFound === false && await findCodex(recheck)) {
      res = parseList(await run(['codex', 'list', '--json']));
    }
    return res;
  }

  async function profileStatus(name) {
    if (!validName(name)) return { ok: false, error: 'invalid profile name' };
    const r = await run(['codex', 'status', name, '--json']);
    if (r.code !== 0) return { ok: false, error: firstLine(r.stderr) || firstLine(r.stdout) || `cca codex status exited with ${r.code}` };
    try {
      const d = JSON.parse(r.stdout);
      if (d && d.version === 1) {
        return { ok: true, data: { account: typeof d.account === 'string' ? d.account : '', loggedIn: d.loggedIn } };
      }
    } catch (e) { /* below */ }
    return { ok: false, error: 'cca codex status printed a format this app does not know' };
  }

  // Read now, not from an older list: the terminal must open on a profile that exists.
  async function profileHome(name) {
    if (!validName(name)) return null;
    const res = await listProfiles();
    return res.state === 'ok' ? checkedHome(res.data, name, plat()) : null;
  }

  return { listProfiles, profileStatus, profileHome };
}

module.exports = {
  ...createCodex(),
  createCodex, runArgs, parseList, checkedHome, profileEnv, pickBin, lookupCodex, validName, SCRUB,
};
