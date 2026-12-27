const assert = require('node:assert/strict');
const fs = require('node:fs');
const events = [];
let registrations = 0, scans = 0, resolveDefault;
const connection = {
  NetBearType: { BEARER_WIFI: 1, BEARER_CELLULAR: 0 },
  NetCap: { NET_CAPABILITY_VALIDATED: 16 },
  createNetConnection() {
    return {
      on() {}, unregister() {},
      register(cb) { cb(++registrations === 2 ? { code: 1 } : null); }
    };
  },
  hasDefaultNetSync() { throw Error('async only'); },
  getDefaultNet: () => new Promise(resolve => { resolveDefault = resolve; }),
  getAllNets: async () => { scans++; return [{ netId: 11 }, { netId: 12 }]; },
  getNetCapabilities: async net => ({ networkCap: [16], bearerTypes: [net.netId === 11 ? 1 : 0] }),
  setAppNet: async net => events.push(net.netId)
};
const mod = {};
new Function('exports', 'connection', 'hilog', fs.readFileSync('monitor.js', 'utf8'))(
  mod, connection, { info() {}, warn() {} });
(async () => {
  const monitor = new mod.NetworkMonitor();
  const states = [];
  monitor.start(value => states.push(value));
  await monitor.ensureRoute();
  assert.equal(registrations, 3);
  assert.equal(scans, 1);
  resolveDefault({ netId: 0 });
  await Promise.resolve();
  assert.deepEqual(states, [true]);
  let finish;
  const http = monitor.runRequest(() => new Promise(resolve => { finish = resolve; }));
  await Promise.resolve();
  monitor.avoidFailedRoute();
  const change = monitor.ensureRoute();
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(events, [11]);
  finish();
  await Promise.all([http, change]);
  assert.deepEqual(events, [11, 12]);
  assert.equal(await monitor.onFailedRoute(), false);
  monitor.avoidFailedRoute();
  connection.getDefaultNet = async () => ({ netId: 11 });
  await monitor.ensureRoute();
  assert.equal(await monitor.onFailedRoute(), true);
  connection.getDefaultNet = async () => ({ netId: 12 });
  assert.equal(await monitor.onFailedRoute(), true);
  connection.getDefaultNet = async () => ({ netId: 8 });
  assert.equal(await monitor.onFailedRoute(), false);
  const queued = monitor.runRequest(async () => events.push('unexpected'));
  connection.getDefaultNet = async () => ({ netId: 8 });
  monitor.stop();
  await assert.rejects(queued);
  await monitor.binding;
  assert.deepEqual(events, [11, 12, 0]);
  console.log('NetworkMonitor queue, fallback, registration and lifecycle passed');
})().catch(error => { console.error(error); process.exitCode = 1; });
