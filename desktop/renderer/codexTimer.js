// When the window reads the Codex list. Each read starts one codex per profile,
// so it runs at once on focus and after an action, then every 60 seconds while
// the window has focus, and never while it is hidden or out of focus.
export const CODEX_EVERY_MS = 60000;

export function codexTimer(read, { setTimer = setTimeout, clearTimer = clearTimeout, everyMs = CODEX_EVERY_MS } = {}) {
  let timer = null;
  let focused = false;
  const stop = () => { if (timer !== null) { clearTimer(timer); timer = null; } };
  const now = () => {
    read();
    stop();
    if (focused) timer = setTimer(() => { timer = null; now(); }, everyMs);
  };
  return {
    focus() { focused = true; now(); },
    blur() { focused = false; stop(); },
    // After an action, or a change from elsewhere (a terminal, the menu).
    poke() { now(); },
  };
}
