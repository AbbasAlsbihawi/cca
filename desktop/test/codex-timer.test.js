// When the window reads the Codex list (renderer/codexTimer.js). Each read starts
// one codex per profile, so it never runs on the 5-second Claude timer.
// Run with: node --test 'desktop/test/*.test.js'
'use strict';
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const path = require('path');

const src = fs.readFileSync(path.join(__dirname, '..', 'renderer', 'codexTimer.js'), 'utf8');
// A data: URL loads the renderer module as ES module without a package.json type.
const load = () => import('data:text/javascript,' + encodeURIComponent(src));

function fakeTimers() {
  const pending = new Map();
  let id = 0;
  return {
    pending,
    setTimer: (fn, ms) => { id += 1; pending.set(id, { fn, ms }); return id; },
    clearTimer: (t) => { pending.delete(t); },
    fire() { const [[k, { fn }]] = [...pending]; pending.delete(k); fn(); },
  };
}

async function setup() {
  const { codexTimer, CODEX_EVERY_MS } = await load();
  const clock = fakeTimers();
  let reads = 0;
  const t = codexTimer(() => { reads += 1; }, { setTimer: clock.setTimer, clearTimer: clock.clearTimer });
  return { t, clock, reads: () => reads, every: CODEX_EVERY_MS };
}

test('the Codex list is read every 60 seconds, not every 5', async () => {
  const { every } = await setup();
  assert.strictEqual(every, 60000);
});

test('focus reads at once, then waits 60 s for the next read', async () => {
  const { t, clock, reads, every } = await setup();
  t.focus();
  assert.strictEqual(reads(), 1);
  assert.strictEqual(clock.pending.size, 1);
  assert.strictEqual([...clock.pending.values()][0].ms, every);
  clock.fire();
  assert.strictEqual(reads(), 2);
  assert.strictEqual(clock.pending.size, 1, 'one timer at a time');
});

test('nothing is read while the window is out of focus', async () => {
  const { t, clock, reads } = await setup();
  t.focus();
  t.blur();
  assert.strictEqual(clock.pending.size, 0);
  assert.strictEqual(reads(), 1);
  t.focus();
  assert.strictEqual(reads(), 2, 'coming back reads at once');
});

test('an action reads at once and restarts the 60 s wait', async () => {
  const { t, clock, reads } = await setup();
  t.focus();
  const first = [...clock.pending.keys()][0];
  t.poke();
  assert.strictEqual(reads(), 2);
  assert.strictEqual(clock.pending.size, 1);
  assert.ok(!clock.pending.has(first), 'the old wait was cancelled');
});

test('an action while out of focus reads once and schedules nothing', async () => {
  const { t, clock, reads } = await setup();
  t.poke();
  assert.strictEqual(reads(), 1);
  assert.strictEqual(clock.pending.size, 0);
});
