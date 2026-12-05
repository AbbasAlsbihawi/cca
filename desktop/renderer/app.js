// Entry point: state, polling, the sidebar and the current page, the update status.
import { initOutput, runLogged, runCodex, logError } from './output.js';
import { renderSidebar, wireSidebarKeys } from './sidebar.js';
import { renderDetail } from './detail.js';
import { renderCodexDetail } from './codexDetail.js';
import { renderGeneral } from './general.js';
import { openAddSheet } from './addSheet.js';
import { openCodexAddSheet } from './codexAddSheet.js';
import { openRestoreSheet } from './restoreSheet.js';
import { codexTimer } from './codexTimer.js';
import { confirmNative } from './ui.js';

const $ = (id) => document.getElementById(id);
// page is 'account' (the selected one), 'codex' (the selected Codex profile) or
// 'general'. shown is the data last drawn, so a poll that changes nothing does not
// rebuild the page under the user's focus. codex is the last good `cca codex list`
// result ({ state: 'ok', data } or { state: 'unsupported' }), null before the first.
const state = {
  data: null, shown: '', page: 'account', selected: null, info: null, update: null,
  codex: null, codexShown: '', codexSelected: null, codexError: '',
};
let timer = null;
let inflight = false;
let codexInflight = false;
// The masked account per Codex profile: { text, loggedIn, at }. Asked only while
// the profile's page is open, since each ask can take up to 10 seconds.
const codexAccounts = new Map();
const asking = new Set();
const ACCOUNT_FOR_MS = 5 * 60 * 1000;

// The platform decides the title bar: macOS draws none, so the page leaves room for the traffic lights.
const platform = (window.cca && window.cca.platform) || '';
document.documentElement.classList.add(platform === 'darwin' ? 'mac' : platform === 'win32' ? 'win' : 'other');

function closeSheet() { $('sheet-backdrop').hidden = true; $('sheet').replaceChildren(); }
function showSheet() { $('sheet-backdrop').hidden = false; }
const colors = () => (state.data && Array.isArray(state.data.colors) ? state.data.colors : []);
const accounts = () => (state.data && Array.isArray(state.data.accounts) ? state.data.accounts : []);
const current = () => accounts().find((a) => a.name === state.selected);
const codexOk = () => !!(state.codex && state.codex.state === 'ok');
const profiles = () => (codexOk() && Array.isArray(state.codex.data.profiles) ? state.codex.data.profiles : []);
const currentProfile = () => profiles().find((p) => p.name === state.codexSelected);

function go(page, name) {
  state.page = page;
  if (name && page === 'codex') state.codexSelected = name;
  else if (name) state.selected = name;
  render();
}

function render() {
  const list = accounts();
  if (!list.some((a) => a.name === state.selected)) {
    const d = list.find((a) => a.isDefault) || list[0];
    state.selected = d ? d.name : null;
  }
  // A Codex page whose profile is gone falls back to another profile, then to the accounts.
  if (state.page === 'codex' && !currentProfile()) {
    const p = profiles().find((x) => x.isDefault) || profiles()[0];
    if (p) state.codexSelected = p.name; else state.page = 'account';
  }
  const codexFound = codexOk() ? state.codex.data.codexFound : undefined;
  renderSidebar($('side-list'), list, { page: state.page, selected: state.selected, codexSelected: state.codexSelected }, {
    select: (n) => go('account', n),
    selectCodex: (n) => go('codex', n),
    general: () => go('general'),
  }, { show: codexOk(), beta: platform === 'win32', codexFound, profiles: profiles() });
  const a = current();
  const p = currentProfile();
  if (state.page === 'general') {
    $('page-title').textContent = 'General';
    renderGeneral($('detail'), {
      data: state.data, info: state.info, refresh, checkUpdates, platform, codex: state.codex,
      recheckCodex: () => refreshCodex({ recheck: true }),
    });
  } else if (state.page === 'codex' && p) {
    $('page-title').textContent = p.name;
    renderCodexDetail($('detail'), p, { platform, codexFound, account: codexAccount(p), removeProfile: removeCodexProfile });
  } else {
    $('page-title').textContent = a ? a.name : 'CCA';
    renderDetail($('detail'), a, {
      colors: colors(), snapshots: state.data && state.data.snapshots, chromeProfiles: state.data && state.data.chromeProfiles,
      refresh, openRestore, openAdd, removeAccount,
    });
  }
  $('btn-remove').disabled = !((state.page === 'account' && a) || (state.page === 'codex' && p));
  showUpdate(state.update);
}

// --- Codex profiles -------------------------------------------------------------

// The masked account for a signed-in profile: its text ('' when Codex could not
// tell), or null while it is being asked. Asks at most once per profile at a time.
function codexAccount(p) {
  if (p.loggedIn !== true) return '';
  const c = codexAccounts.get(p.name);
  if (c && c.loggedIn === p.loggedIn && Date.now() - c.at < ACCOUNT_FOR_MS) return c.text;
  if (!asking.has(p.name)) askAccount(p.name, p.loggedIn);
  return c && c.loggedIn === p.loggedIn ? c.text : null;
}

async function askAccount(name, loggedIn) {
  asking.add(name);
  let text = '';
  try {
    const r = await window.cca.codex.status(name);
    if (r && r.ok && r.data && typeof r.data.account === 'string') text = r.data.account;
  } catch (e) { /* shown as "Signed in" */ }
  asking.delete(name);
  codexAccounts.set(name, { text, loggedIn, at: Date.now() });
  if (state.page === 'codex' && state.codexSelected === name) render();
}

// Reads `cca codex list`. An error keeps the last good list on screen, and the same
// error is reported once, not on every read.
async function refreshCodex(opts) {
  if (codexInflight) return;
  codexInflight = true;
  try {
    const r = await window.cca.codex.list(opts);
    if (r && (r.state === 'ok' || r.state === 'unsupported')) {
      state.codexError = '';
      const json = JSON.stringify(r);
      if (json !== state.codexShown) { state.codexShown = json; state.codex = r; render(); }
    } else {
      const msg = 'codex list failed: ' + ((r && r.error) || 'unknown error');
      if (msg !== state.codexError) { state.codexError = msg; logError(msg); }
    }
  } catch (e) {
    const msg = 'codex list failed: ' + ((e && e.message) || e);
    if (msg !== state.codexError) { state.codexError = msg; logError(msg); }
  } finally { codexInflight = false; }
}

const codexReads = codexTimer(() => { refreshCodex(); });

function openCodexAdd() { showSheet(); openCodexAddSheet($('sheet'), closeSheet); }

async function removeCodexProfile(p) {
  const ok = await confirmNative({
    message: `Remove the Codex profile “${p.name}”?`,
    detail: `This signs it out and moves its folder to the ${platform === 'win32' ? 'Recycle Bin' : 'Trash'}.`,
    confirm: 'Remove',
    destructive: true,
  });
  if (!ok) return;
  await runCodex(['remove', p.name]);
  codexAccounts.delete(p.name);
}

// "+": what to add, when Codex profiles are on offer; otherwise a Claude account as before.
function addSomething() {
  if (codexOk() && window.cca.addMenu) window.cca.addMenu();
  else openAdd();
}

// Shown before it is filled, so the sheet can put focus in its first field.
function openRestore(name) {
  showSheet();
  openRestoreSheet($('sheet'), name, state.data && state.data.snapshots, closeSheet, refresh);
}

function openAdd() { showSheet(); openAddSheet($('sheet'), closeSheet); }

async function removeAccount(a) {
  const ok = await confirmNative({
    message: `Remove the account “${a.name}”?`,
    detail: 'This deletes its login and its data.',
    confirm: 'Remove',
    destructive: true,
  });
  if (!ok) return;
  await runLogged(['remove', a.name]);
  await refresh();
}

// The first `cca list` can take several seconds; say so instead of showing an empty window.
function showPlaceholder(text, busy) {
  const box = document.createElement('div');
  box.className = 'placeholder' + (busy ? ' busy' : '');
  box.setAttribute('role', 'status');
  box.textContent = text;
  $('detail').replaceChildren(box);
}

async function refresh() {
  if (inflight) return;
  inflight = true;
  try {
    const r = await window.cca.list();
    if (r && r.ok && r.data) {
      const json = JSON.stringify(r.data);
      if (json !== state.shown) { state.shown = json; state.data = r.data; render(); }
    } else {
      logError('list failed: ' + ((r && r.error) || 'unknown error'));
      if (!state.data) showPlaceholder('Could not read the accounts.');
    }
  } catch (e) {
    logError('list failed: ' + ((e && e.message) || e));
    if (!state.data) showPlaceholder('Could not read the accounts.');
  } finally { inflight = false; }
}

function schedule() {
  clearTimeout(timer);
  timer = setTimeout(async () => { await refresh(); schedule(); }, document.hasFocus() ? 5000 : 30000);
}

// The system accent colour, so buttons and selection match the rest of the Mac.
async function loadInfo() {
  try {
    state.info = await window.cca.appInfo();
    const accent = state.info && state.info.accent;
    if (/^#[0-9a-f]{6}$/i.test(accent || '')) document.documentElement.style.setProperty('--accent', accent);
  } catch { /* cosmetic: the default accent stays */ }
}

// --- update status ------------------------------------------------------------

// `state` is an internal name ('none', 'ready', ...); the user gets a sentence or
// nothing at all. `message` is kept only where it says something they can act on:
// the reason on an error or an arch mismatch.
const mb = (n) => Math.round(n / 1e6); // as Finder counts them
function updateText(s) {
  if (!s || !s.state) return '';
  const v = s.version ? ' ' + s.version : '';
  switch (s.state) {
    case 'available': return s.message || 'Update' + v + ' available';
    case 'downloading': {
      const size = s.total > 0 && s.transferred >= 0 ? ` (${mb(s.transferred)} of ${mb(s.total)} MB)` : '';
      // The connection dropped; the updater carries on from where it stopped.
      if (s.retrying) return 'Connection dropped, reconnecting...' + (Number.isFinite(s.percent) ? ' ' + s.percent + '%' + size : '');
      if (!Number.isFinite(s.percent)) return 'Downloading update' + v + '...';
      return 'Downloading' + v + ': ' + s.percent + '%' + size;
    }
    case 'unpacking': return 'Unpacking update' + v + '...';
    case 'ready': return 'Update' + v + ' ready - restart to install';
    case 'error': return s.message || 'Could not check for updates';
    case 'checking': return 'Checking for updates...';
    default: return s.message || 'CCA is up to date.';
  }
}

// Fits the sidebar footer; the full sentence is its tooltip and on the General page.
function shortText(s) {
  if (!s || !s.state) return '';
  switch (s.state) {
    case 'available': return s.message ? '' : 'Update ' + (s.version || '');
    case 'downloading': return s.retrying ? 'Reconnecting' : Number.isFinite(s.percent) ? s.percent + '%' : 'Downloading';
    case 'unpacking': return 'Unpacking';
    case 'ready': return 'Restart to update';
    case 'error': return 'Update failed';
    default: return '';
  }
}

// A bar shows only while an update is on its way; unpacking has no percentage,
// so the bar runs without a value then.
function setBar(bar, s) {
  if (!bar) return;
  const st = s && s.state;
  bar.hidden = st !== 'downloading' && st !== 'unpacking';
  if (st === 'downloading' && Number.isFinite(s.percent)) bar.value = s.percent;
  else bar.removeAttribute('value');
}

function showUpdate(s) {
  state.update = s;
  const text = updateText(s);
  const short = shortText(s);
  $('side-update').hidden = !short;
  $('side-update-text').textContent = short;
  $('side-update').title = text;
  setBar($('side-update-bar'), s);
  const gen = $('gen-update-text');
  if (gen) gen.textContent = text || 'Checks for updates when the app opens, then every 4 hours.';
  setBar($('gen-update-bar'), s);
  const btn = $('gen-update-check');
  if (btn) btn.disabled = ['checking', 'available', 'downloading', 'unpacking'].includes(s && s.state) && !(s && s.message);
}

// Check Now: the result arrives through the usual update status.
async function checkUpdates() {
  showUpdate({ state: 'checking' });
  try {
    if (!(await window.cca.checkUpdates())) showUpdate({ state: 'error', message: 'This build does not update itself.' });
  } catch (e) { showUpdate({ state: 'error', message: 'Could not start the check.' }); }
}

// --- start --------------------------------------------------------------------

async function init() {
  initOutput();
  showPlaceholder('Loading accounts…', true);
  $('btn-remove').disabled = true;
  await loadInfo();

  $('btn-add').addEventListener('click', addSomething);
  $('btn-remove').addEventListener('click', () => {
    if (state.page === 'codex') { const p = currentProfile(); if (p) removeCodexProfile(p); return; }
    const a = current();
    if (a) removeAccount(a);
  });
  $('side-update').addEventListener('click', () => go('general'));
  wireSidebarKeys($('side-list'));

  $('sheet-backdrop').addEventListener('mousedown', (e) => { if (e.target === $('sheet-backdrop')) closeSheet(); });
  document.addEventListener('keydown', (e) => {
    if ($('sheet-backdrop').hidden) return;
    if (e.key === 'Escape') closeSheet();
    // Return presses the sheet's default button, as on macOS.
    if (e.key === 'Enter' && !/^(SELECT|TEXTAREA|BUTTON)$/.test(e.target.tagName)) {
      const def = $('sheet').querySelector('.sheet-actions .primary:not(:disabled)');
      if (def) { e.preventDefault(); def.click(); }
    }
  });

  // Application menu: Backup and Refresh are handled in main; import is not offered here, so it is ignored.
  if (window.cca.onMenuAction) {
    window.cca.onMenuAction((action) => {
      const a = current();
      if (action === 'add') openAdd();
      else if (action === 'add-codex') openCodexAdd();
      else if (action === 'general') go('general');
      else if (action === 'check-updates') { go('general'); checkUpdates(); }
      else if (action === 'restore' && a) openRestore(a.name);
      else if (action === 'open' && a && a.app) runLogged(['open', a.name]);
    });
  }
  // A change from anywhere (a command, a terminal, the menu) refreshes both lists.
  if (window.cca.onChanged) window.cca.onChanged(() => { refresh(); codexReads.poke(); });
  if (window.cca.onUpdateStatus) window.cca.onUpdateStatus(showUpdate);
  // On focus: fresh data, and the accent colour in case it changed in System Settings.
  window.addEventListener('focus', () => { loadInfo(); refresh(); schedule(); codexReads.focus(); });
  window.addEventListener('blur', () => { schedule(); codexReads.blur(); });

  await refresh();
  schedule();
  // The first Codex read, then every 60 s while focused (renderer/codexTimer.js).
  if (document.hasFocus()) codexReads.focus(); else codexReads.poke();
}
init();
