// Add-Codex-profile sheet: `cca codex add` runs here, so a refusal shows in the
// sheet; Codex's own sign-in then continues in a terminal.
import { runCodex, openTerminal } from './output.js';
import { el } from './ui.js';

// Same rule as cca: lowercase letters, digits, - and _, starting with a letter or digit, at most 32.
const NAME_RE = /^[a-z0-9][a-z0-9_-]*$/;
const MAX = 32;
const valid = (v) => v.length <= MAX && NAME_RE.test(v);
const firstLine = (s) => String(s || '').split('\n').map((x) => x.trim()).find(Boolean) || '';

export function openCodexAddSheet(sheet, close) {
  sheet.replaceChildren();
  const name = el('input');
  name.type = 'text'; name.placeholder = 'work'; name.autocomplete = 'off'; name.spellcheck = false; name.maxLength = MAX;
  name.id = 'f-codex-name';
  const label = el('label', 'lbl', 'Name:');
  label.htmlFor = name.id;
  const hint = el('div', 'help', 'Lowercase letters, digits, - and _ only, at most 32.');
  const problem = el('div', 'help bad');
  problem.setAttribute('role', 'alert');
  problem.hidden = true;

  const cancel = el('button', '', 'Cancel'); cancel.type = 'button';
  const go = el('button', 'primary', 'Add and Sign In'); go.type = 'button';
  go.disabled = true;
  name.addEventListener('input', () => {
    const v = name.value.trim();
    go.disabled = !valid(v);
    hint.classList.toggle('bad', !!v && !valid(v));
    problem.hidden = true;
  });
  cancel.addEventListener('click', close);
  go.addEventListener('click', async () => {
    const v = name.value.trim();
    go.disabled = true;
    // The sheet shows the failure itself, so no banner behind it.
    const r = await runCodex(['add', v], { banner: false });
    if (r.code !== 0) {
      problem.textContent = firstLine(r.stderr) || firstLine(r.stdout) || 'Could not add the profile.';
      problem.hidden = false;
      go.disabled = false;
      return;
    }
    close();
    await openTerminal(['codex', 'login', v]);
  });

  const form = el('div', 'form');
  form.append(label, name, hint, problem);
  const actions = el('div', 'sheet-actions');
  actions.append(cancel, go);
  sheet.append(
    el('h2', null, 'Add Codex Profile'),
    el('p', 'sheet-note', 'Each profile keeps its own Codex sign-in. The sign-in continues in a terminal and a browser tab; '
      + 'the tab uses the ChatGPT account that browser is signed in to. For another account, sign that browser out first, '
      + 'or open the link Codex prints in a private window.'),
    form,
    actions,
  );
  name.focus();
}
