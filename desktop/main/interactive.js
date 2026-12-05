'use strict';
// Commands that prompt the user (cca add, cca login) run in a real terminal.
const { spawn } = require('child_process');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { ccaHome, listAccounts, localBin, shimPath } = require('./cca');
const codex = require('./codex');

const INTERACTIVE_VERBS = new Set(['add', 'login', 'mcp', 'codex']);
const NAME_RE = /^[a-z0-9][a-z0-9_-]*$/;
const POLL_MS = 2000;
const POLL_FOR_MS = 120000;
// Each Codex list read starts one codex per profile, so it is read less often.
const CODEX_POLL_MS = 5000;

function q(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'"; }

// Writes a self-deleting .command file and opens it in Terminal.
function openMacScript(lines) {
  return new Promise((resolve) => {
    const file = path.join(os.tmpdir(), `cca-${crypto.randomUUID()}.command`);
    const body = [
      '#!/bin/zsh -f', 'rm -f -- "$0"', 'unset CLAUDECODE',
      `export CCA_HOME=${q(ccaHome())}`,
      `export PATH=${q((process.env.PATH || '/usr/bin:/bin') + `:${localBin()}:/opt/homebrew/bin:/usr/local/bin`)}`,
      ...lines,
    ];
    try {
      fs.writeFileSync(file, body.join('\n') + '\n', { mode: 0o700 });
      fs.chmodSync(file, 0o700);
    } catch (err) {
      resolve({ ok: false, error: `could not write ${file}: ${err.message}` });
      return;
    }
    const p = spawn('open', ['-a', 'Terminal', file], { stdio: 'ignore' });
    p.on('error', (err) => { try { fs.unlinkSync(file); } catch (e) { /* gone */ } resolve({ ok: false, error: err.message }); });
    p.on('close', (code) => {
      if (code === 0) { resolve({ ok: true }); return; }
      try { fs.unlinkSync(file); } catch (e) { /* gone */ }
      resolve({ ok: false, error: `could not open Terminal (exit ${code})` });
    });
  });
}

// On Windows `detached` means DETACHED_PROCESS: PowerShell gets no console and exits
// at once without running the script, so only detach elsewhere. With watchExit, a
// child that exits within a second and a half counts as a failed start; the windows
// we open with -NoExit stay up, while `cmd /c start` exits at once by design.
function spawnDetached(file, argv, env, watchExit) {
  return new Promise((resolve) => {
    let p;
    let settled = false;
    const done = (r) => { if (!settled) { settled = true; resolve(r); } };
    try {
      // Start in the home folder, not the app's install folder, which Claude would ask to trust.
      p = spawn(file, argv, { detached: process.platform !== 'win32', stdio: 'ignore', windowsHide: false, env: env || process.env, cwd: os.homedir() });
    } catch (err) { done({ ok: false, error: err.message }); return; }
    p.on('error', (err) => done({ ok: false, error: err.message }));
    if (watchExit) {
      p.on('exit', (code) => done({ ok: false, error: `the terminal closed straight away (exit code ${code})` }));
    }
    p.on('spawn', () => {
      p.unref();
      if (watchExit) setTimeout(() => done({ ok: true }), 1500); else done({ ok: true });
    });
  });
}

// After a terminal is launched, watch the account list and call onChanged once it differs.
function watchForChange(onChanged, baseline) {
  let before = baseline && baseline.ok ? JSON.stringify(baseline.data) : null;
  const started = Date.now();
  const tick = async () => {
    const r = await listAccounts();
    if (r.ok) {
      const now = JSON.stringify(r.data);
      if (before === null) before = now;
      else if (now !== before) { onChanged(); before = now; }
    }
    if (Date.now() - started < POLL_FOR_MS) setTimeout(tick, POLL_MS);
  };
  tick();
}

// After `cca codex login`, watch the Codex list and call onChanged at its first change.
function watchCodex(onChanged) {
  let before = null;
  const started = Date.now();
  const tick = async () => {
    const r = await codex.listProfiles();
    if (r.state === 'ok') {
      const now = JSON.stringify(r.data);
      if (before === null) before = now;
      else if (now !== before) { onChanged(); return; }
    }
    if (Date.now() - started < POLL_FOR_MS) setTimeout(tick, CODEX_POLL_MS);
  };
  tick();
}

async function runInteractive(args, onChanged) {
  if (!Array.isArray(args) || !args.length || !args.every((a) => typeof a === 'string' && !a.includes('\0'))) {
    return { ok: false, error: 'invalid arguments' };
  }
  if (args[0] === 'shell') return args.length === 2 ? openShell(args[1]) : { ok: false, error: 'usage: shell <name>' };
  if (args[0] === 'codex-shell') return args.length === 2 ? openCodexShell(args[1]) : { ok: false, error: 'usage: codex-shell <name>' };
  if (!INTERACTIVE_VERBS.has(args[0])) return { ok: false, error: 'verb not allowed' };
  // The only Codex command that needs a terminal: Codex's own sign-in opens a browser.
  if (args[0] === 'codex') {
    if (args.length !== 3 || args[1] !== 'login' || !codex.validName(args[2])) return { ok: false, error: 'usage: codex login <name>' };
    const res = await openTerminal(args);
    if (res.ok && typeof onChanged === 'function') watchCodex(onChanged);
    return res;
  }
  // `mcp <name>` starts Claude on that account at its /mcp list. A sign-in made in a
  // terminal returns to localhost, not claude://, so it works while other copies are open.
  if (args[0] === 'mcp') {
    if (args.length !== 2 || !NAME_RE.test(args[1])) return { ok: false, error: 'usage: mcp <name>' };
    args = ['run', args[1], '/mcp'];
  }

  // Take the baseline list before the terminal can change anything.
  const baseline = await listAccounts();
  const res = await openTerminal(args);
  if (res.ok && typeof onChanged === 'function') {
    watchForChange(onChanged, baseline);
  }
  return res;
}

// Runs `cca <args>` in a new terminal window that stays open afterwards.
function openTerminal(args) {
  if (process.platform === 'darwin') {
    // A codex found through the login shell (main/codex.js) is not on this script's PATH.
    const bin = args[0] === 'codex' && process.env.CCA_CODEX_BIN ? [`export CCA_CODEX_BIN=${q(process.env.CCA_CODEX_BIN)}`] : [];
    return openMacScript([
      ...bin,
      'source "$CCA_HOME/cca.zsh"',
      'cca ' + args.map(q).join(' '),
      "read -k1 '?Press any key to close…'",
    ]);
  }
  if (process.platform === 'win32') {
    // Spawned directly, with no cmd.exe/start hop, so an account name is never re-parsed by a shell.
    return spawnDetached('powershell.exe', ['-NoExit', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', shimPath(), ...args],
      { ...process.env, CCA_HOME: ccaHome() }, true);
  }
  return Promise.resolve({ ok: false, error: `unsupported platform ${process.platform}` });
}

// The Windows shell's startup script. Only cca.ps1 reads CCA_ACCOUNT, and a profile
// loads it only after install.ps1, which the desktop app does not need. So load it
// here, unless the profile already did. Sent as -EncodedCommand: the base64 text has
// no space or quote that `cmd /c start` could re-parse. `name` matches NAME_RE.
function windowsShellScript(name) {
  return [
    "$f = Join-Path $env:CCA_HOME 'cca.ps1'",
    'if (-not (Get-Command cca -CommandType Function -ErrorAction SilentlyContinue)) {',
    '  if (Test-Path -LiteralPath $f) { . $f }',
    `  else { Write-Warning "cca.ps1 is missing from $env:CCA_HOME, so claude in this window uses the default account. Open CCA once to restore it." }`,
    '}',
    `if (Get-Command cca -CommandType Function -ErrorAction SilentlyContinue) { Write-Host 'This terminal now uses: ${name}  (cca use - to stop)' }`,
  ].join('\n');
}

// "New Terminal" for one account. Does not call cca; CCA_ACCOUNT picks the account.
async function openShell(name) {
  if (typeof name !== 'string' || !NAME_RE.test(name)) return { ok: false, error: 'invalid account name' };
  if (process.platform === 'darwin') {
    return openMacScript([
      `print -r -- ${q(`This terminal now uses: ${name}  (cca use - to stop)`)}`,
      `export CCA_ACCOUNT=${q(name)}; cd ~; exec /bin/zsh -il`,
    ]);
  }
  if (process.platform === 'win32') {
    const encoded = Buffer.from(windowsShellScript(name), 'utf16le').toString('base64');
    return spawnDetached('cmd', ['/c', 'start', 'powershell', '-NoExit', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', encoded],
      { ...process.env, CCA_HOME: ccaHome(), CCA_ACCOUNT: name });
  }
  return { ok: false, error: `unsupported platform ${process.platform}` };
}

// "Open Terminal" for one Codex profile: plain `codex` in it uses the profile, with
// the same environment `cca codex run` gives codex, so it works with the wrapper off.
// The home comes from a list read now, never from the window.
async function openCodexShell(name) {
  if (!codex.validName(name)) return { ok: false, error: 'invalid profile name' };
  const home = await codex.profileHome(name);
  if (!home) return { ok: false, error: `no Codex profile '${name}'` };
  const banner = `This terminal now uses Codex profile: ${name}`;
  if (process.platform === 'darwin') {
    return openMacScript([
      'unset ' + codex.SCRUB.join(' '),
      `export CODEX_HOME=${q(home)}`,
      `print -r -- ${q(banner)}`,
      'cd ~; exec /bin/zsh -il',
    ]);
  }
  if (process.platform === 'win32') {
    // The path travels in the environment only, so cmd /c start has nothing to re-parse.
    const encoded = Buffer.from(`Write-Host '${banner}'`, 'utf16le').toString('base64');
    return spawnDetached('cmd', ['/c', 'start', 'powershell', '-NoExit', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', encoded],
      codex.profileEnv({ ...process.env, CCA_HOME: ccaHome() }, home));
  }
  return { ok: false, error: `unsupported platform ${process.platform}` };
}

module.exports = { runInteractive, openShell };
