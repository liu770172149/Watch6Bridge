'use strict';
// Execute the actual browser script with a small DOM/HTTP boundary, no real HA or secrets.
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const path = require('node:path');
const nodes = new Map();
const document = {
  getElementById(id) {
    if (!nodes.has(id)) nodes.set(id, { value: '', checked: false, textContent: '' });
    return nodes.get(id);
  },
  querySelectorAll() { return []; },
  querySelector() { return { dataset: { tab: 'items' } }; }
};
const context = vm.createContext({ document, location: { protocol: 'https:' }, window: { addEventListener() {} }, console });
const source = fs.readFileSync(path.join(__dirname, '../cmd/watch-gateway/web/ui.js'), 'utf8');
const startup = 'action(()=>load(true));';
assert.ok(source.trimEnd().endsWith(startup));
vm.runInContext(source.trimEnd().slice(0, -startup.length), context);
const run = text => vm.runInContext(text, context);
context.responses = [];
context.calls = 0;
run(`
  renderGroups = () => {};
  renderHAStatus = () => {};
  api = path => { if (path !== 'ha-entities') throw Error('unexpected route'); calls++; return responses.shift().promise; };
  current = { hash: 'a', config: { HA: { BaseURL: 'https://a.example.invalid' }, Groups: [] } };
  draft = clone(current.config); draftHash=current.hash;
`);
function deferred() {
  let resolve, reject;
  const promise = new Promise((r, j) => { resolve = r; reject = j; });
  return { promise, resolve, reject };
}
function entities(id) { return { configured: true, entities: [{ entityId: id }] }; }
(async () => {
  const old = deferred(), next = deferred();
  context.responses.push(old, next);
  const first = run('loadHAEntities(false)');
  assert.equal(run('haState.loading'), true);
  run(`invalidateHAEntities(); current.hash='b'; current.config.HA.BaseURL='https://b.example.invalid'; draft=clone(current.config); draftHash=current.hash;`);
  const second = run('loadHAEntities(false)');
  assert.equal(context.calls, 2, 'old request must not block new generation');
  next.resolve(entities('switch.mock_b'));
  await second;
  old.resolve(entities('switch.mock_a'));
  await first;
  assert.equal(run('haState.entities[0].entityId'), 'switch.mock_b', 'late A cannot replace B');

  // A late rejection cannot erase the current successful list or surface stale error.
  const a = deferred(), b = deferred(); context.responses.push(a,b);
  const older = run('loadHAEntities(false)');
  run("invalidateHAEntities(); current.hash='c'; draft=clone(current.config); draftHash=current.hash;");
  const newer = run('loadHAEntities(false)');
  b.resolve(entities('switch.mock_c')); await newer;
  a.reject(Error('old host offline')); await older;
  assert.equal(run('haState.entities[0].entityId'), 'switch.mock_c');
  assert.equal(run('haState.error'), '');

  // Draft address/token changes immediately hide old entities; only saved config can populate.
  run("draft.HA.BaseURL='https://unsaved.example.invalid'; invalidateHAEntities();");
  await run('loadHAEntities(false)');
  assert.equal(run('haState.entities.length'), 0);
  assert.equal(context.calls, 4);
  run("draft=clone(current.config); draftHash=current.hash; $('token').value='synthetic'; invalidateHAEntities();");
  await run('loadHAEntities(false)');
  assert.equal(context.calls, 4);
  console.log('HA entity-generation regression passed: old success, old failure, unsaved URL and Token');
})().catch(err => { console.error(err); process.exitCode=1; });
