// Codex profile page: a header, then grouped rows, like an account page. Every
// change goes through `cca codex`; a change that worked refreshes the window.
import { runCodex, openTerminal } from './output.js';
import { codexAvatar, codexState } from './sidebar.js';
import { el, button, row, group, toggle, value } from './ui.js';

const SIGN_IN_NOTE = 'Opens a terminal and a browser tab. The tab uses the ChatGPT account that browser is signed in to: '
  + 'for another account, sign that browser out first, or open the link Codex prints in a private window.';

function storeLabel(store, win) {
  switch (store) {
    case 'keyring': return win ? 'In the Credential Manager' : 'In the Keychain';
    case 'file': return 'In a file (auth.json)';
    case 'auto': return win ? 'Credential Manager if it works, else a file' : 'Keychain if it works, else a file';
    default: return 'Unknown';
  }
}

// A switch that runs `cca codex <args(on)>` and flips back if the command failed.
function codexSwitch(label, checked, args) {
  const sw = toggle(label, checked, async (on) => {
    const r = await runCodex(args(on));
    if (r.code !== 0) sw.checked = !on;
  });
  return sw;
}

// ctx: { platform, codexFound, account (masked text, '' unknown, null while checking), removeProfile(p) }
export function renderCodexDetail(root, p, ctx) {
  root.replaceChildren();
  const page = el('div', 'page');
  root.appendChild(page);
  const win = ctx.platform === 'win32';
  const found = ctx.codexFound !== false;
  const signedIn = p.loggedIn === true;
  const signIn = () => openTerminal(['codex', 'login', p.name]);
  const shell = () => openTerminal(['codex-shell', p.name]);

  // Header: which account this is, and the one thing most people come here to do.
  const head = el('div', 'page-head');
  const who = el('div', 'who');
  const state = signedIn ? (ctx.account === null ? 'Checking account…' : (ctx.account || 'Signed in')) : codexState(p, ctx.codexFound);
  who.append(el('h2', null, p.name), el('div', 'meta', [state, p.isDefault ? 'Default profile' : ''].filter(Boolean).join(' · ')));
  const main = signedIn ? button('Open Terminal', shell, 'primary') : button('Sign In…', signIn, 'primary');
  if (!signedIn) main.disabled = !found;
  head.append(codexAvatar(p, true), who, main);
  page.appendChild(head);

  const again = button(signedIn ? 'Sign In Again…' : 'Sign In…', signIn);
  again.disabled = !found;
  page.appendChild(group(null, [
    row('Sign-in', SIGN_IN_NOTE, value(codexState(p, ctx.codexFound)), again),
    row('Login kept', null, value(storeLabel(p.store, win))),
    row('Default', 'Used where no folder binding and no terminal choice applies.',
      codexSwitch('Use as the Codex default', p.isDefault === true, (on) => (on ? ['default', p.name] : ['default', '--clear']))),
    row('Terminal', 'A shell where codex uses this profile, even with the wrapper off.', button('Open Terminal', shell)),
  ]));

  // Folders: in each one, and its subfolders, codex uses this profile.
  const folders = Array.isArray(p.folders) ? p.folders : [];
  const folderRows = folders.map((f) => {
    const path = el('span', 'path');
    path.appendChild(el('bdi', null, String(f)));
    path.title = String(f);
    const unbind = button('−', () => runCodex(['unbind', String(f)]), 'square');
    unbind.title = 'Unbind this folder';
    unbind.setAttribute('aria-label', 'Unbind ' + String(f));
    const r = el('div', 'grow');
    r.append(path, unbind);
    return r;
  });
  if (!folders.length) {
    folderRows.push(row('No folders yet', 'In a bound folder and its subfolders, codex uses this profile (with the wrapper on, or through cca codex run).'));
  }
  const bind = button('Bind Folder…', async () => {
    const dir = await window.cca.pickFolder();
    if (dir) await runCodex(['bind', p.name, dir]);
  }, 'link');
  const bindRow = el('div', 'grow');
  bindRow.appendChild(bind);
  folderRows.push(bindRow);
  page.appendChild(group('Bound folders', folderRows));

  const remove = button('Remove…', () => ctx.removeProfile(p), 'destructive');
  remove.disabled = !found;
  if (!found) remove.title = 'Removing a profile signs it out with codex, so install the Codex CLI first.';
  page.appendChild(group(null, [
    row('Remove profile', `Signs it out and moves its folder to the ${win ? 'Recycle Bin' : 'Trash'}.`, remove),
  ]));
}
