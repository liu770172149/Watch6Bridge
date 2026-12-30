const assert = require('node:assert/strict');
const fs = require('node:fs');
const events = [];
let registrations = 0, scans = 0, resolveDefault;
const watcherHandlers = [];
const connection = {
  NetBearType: { BEARER_WIFI: 1, BEARER_CELLULAR: 0 },
  NetCap: { NET_CAPABILITY_VALIDATED: 16 },
  createNetConnection() {
    const handlers = {};
    watcherHandlers.push(handlers);
    return {
      on(name, cb) { handlers[name] = cb; },
      unregister() {},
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
  let routeReadyCalls = 0;
  let boundLostCalls = 0;
  monitor.setOnBoundLost(() => { boundLostCalls += 1; });
  monitor.start(value => states.push(value), () => { routeReadyCalls += 1; });
  await monitor.ensureRoute();
  assert.equal(registrations, 3);
  assert.equal(scans, 1);
  assert.equal(routeReadyCalls, 1);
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
  assert.equal(routeReadyCalls, 2);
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

  // Restart after Wi-Fi switch: cooldown cleared on start, netLost unbinds even when getDefaultNet throws,
  // onBoundLost fires immediately, and netAvailable clears cooldown for reconnected Wi-Fi.
  events.length = 0;
  let activeNets = [{ netId: 21 }];
  connection.getAllNets = async () => activeNets.map(n => ({ netId: n.netId }));
  connection.getNetCapabilities = async net => ({ networkCap: [16], bearerTypes: [1] });
  connection.getDefaultNet = async () => { throw Error('no default during wifi switch'); };
  monitor.start(value => states.push(value), () => { routeReadyCalls += 1; });
  await monitor.ensureRoute();
  assert.deepEqual(events, [21]);
  const readyBeforeSwitch = routeReadyCalls;
  const activeWatcher = watcherHandlers[watcherHandlers.length - 1];
  // Wi-Fi 21 drops with zero default net and empty net list temporarily: must still unbind via cached handle.
  activeNets = [];
  activeWatcher.netLost({ netId: 21 });
  assert.equal(boundLostCalls, 1);
  await monitor.binding;
  assert.deepEqual(events, [21, 0]);
  // New Wi-Fi 22 appears and validates: must bind immediately and fire routeReady.
  activeNets = [{ netId: 22 }];
  activeWatcher.netAvailable({ netId: 22 });
  await monitor.binding;
  assert.deepEqual(events, [21, 0, 22]);
  assert.equal(routeReadyCalls, readyBeforeSwitch + 1);
  // Simulate transient failure on 22, then netAvailable for 22 clears cooldown immediately.
  monitor.avoidFailedRoute();
  assert.equal(await monitor.onFailedRoute(), true);
  activeWatcher.netAvailable({ netId: 22 });
  await monitor.binding;
  assert.equal(await monitor.onFailedRoute(), false);
  monitor.stop();
  await monitor.binding;
  console.log('NetworkMonitor queue, fallback, registration and lifecycle passed');
})().catch(error => { console.error(error); process.exitCode = 1; });
