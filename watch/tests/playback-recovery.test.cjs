// Node 24+: run actual .ets control flow with mocked HarmonyOS boundaries.
// Run: node watch/tests/playback-recovery.test.cjs
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { stripTypeScriptTypes } = require('node:module');

function load(name, exports, bindings = {}) {
  const code = readFileSync(join(__dirname, '../entry/src/main/ets/common', name + '.ets'), 'utf8')
    .replace(/^import .*;$/gm, '').replace(/^@Observed\s*$/gm, '').replace(/^export /gm, '');
  return new Function(...Object.keys(bindings), stripTypeScriptTypes(code) + '\nreturn {' + exports + '};')(...Object.values(bindings));
}
const { PlaybackIntent } = load('PlaybackIntent', 'PlaybackIntent');
const timeline = load('PlaybackTimeline', 'RetryBudget, mediaSeekPosition, preferredDuration');
const hilog = { warn() {}, info() {}, error() {} };
const drain = () => new Promise(resolve => setImmediate(resolve));
function setup() {
  const calls = [], timeouts = [], players = [];
  const AppStorage = { get: key => ({
    accessToken: 'fixture', serverUrl: 'https://music.example.test', audioCodec: 'mp3'
  })[key] };
  const { PlayerModel } = load('PlayerModel', 'PlayerModel', {
    PlaybackIntent, ...timeline, hilog, AppStorage, CtxHolder: { ctx: null },
    SessionService: { updateState: state => calls.push(['state', state]), stop: () => calls.push(['stop']) },
    NetBinder: { bindBest: async url => calls.push(['best', url]), bindFallback: async url => calls.push(['fallback', url]) },
    MusicClient: class { setToken() {} stream() { return { url: 'https://music.example.test/fixture', headers: {}, offsetMs: 0 }; } },
    activeSource: () => 'jellyfin',
    setTimeout: cb => { timeouts.push(cb); return timeouts.length; }, clearTimeout() {},
    setInterval: () => 1, clearInterval() {},
    media: {
      createMediaSourceWithUrl: () => ({}),
      createAVPlayer: async () => {
        const player = {
          handlers: {}, on(name, cb) { this.handlers[name] = cb; },
          async release() {}, async setMediaSource() {}, async pause() {}
        };
        players.push(player);
        return player;
      }
    }
  });
  return { model: new PlayerModel(), calls, timeouts, players };
}
const fixture = [{ id: 'fixture', name: 'Track', artist: '', url: '', durationMs: 20000 }];
async function playing() {
  const run = setup();
  run.model.requestPlay(fixture, 0);
  await run.model.chain;
  run.model.isPlaying = true;
  run.model.playerState = 'playing';
  run.calls.length = 0;
  return run;
}
(async () => {
  {
    const { model, players, calls } = await playing();
    let rejectPause;
    players[0].pause = () => new Promise((_, reject) => { rejectPause = reject; });
    model.pauseOnly();
    assert.equal(model.isPlaying, true);
    assert.deepEqual(calls, []);
    rejectPause(new Error('synthetic pause error'));
    await drain();
    assert.equal(model.isPlaying, true);
    assert.equal(model.intent.wantsPlayback(), true);
    assert.equal(model.errorMsg, '暂停失败，请重试');
    assert.deepEqual(calls, []);
    players[0].pause = async () => {};
    model.pauseOnly();
    await drain();
    assert.equal(model.isPlaying, false);
    assert.equal(model.errorMsg, '');
    assert.deepEqual(calls, [['state', false], ['stop']]);
    players[0].handlers.stateChange('paused');
    assert.equal(calls.length, 2);
  }
  {
    const { model, players, calls } = await playing();
    players[0].pause = async () => { players[0].handlers.stateChange('paused'); };
    model.pauseOnly();
    await drain();
    assert.deepEqual(calls, [['state', false], ['stop']]);
  }
  {
    const { model, players } = await playing();
    let rejectPause;
    players[0].pause = () => new Promise((_, reject) => { rejectPause = reject; });
    model.pauseOnly();
    await model.stop();
    rejectPause(new Error('late synthetic pause error'));
    await drain();
    assert.equal(model.isPlaying, false);
    assert.equal(model.errorMsg, '');
    assert.equal(model.intent.wantsPlayback(), false);
  }
  {
    const { model, players, calls, timeouts } = await playing();
    players[0].handlers.error({ code: 1, message: 'synthetic network failure' });
    assert.equal(timeouts.length, 1);
    timeouts[0]();
    await model.chain;
    assert.deepEqual(calls.filter(([name]) => name === 'fallback' || name === 'best'),
      [['fallback', 'https://music.example.test']]);
    assert.equal(players.length, 2);
  }
  {
    const events = [];
    const { NetBinder } = load('NetBinder', 'NetBinder', {
      hilog, connection: { setAppNet: async net => events.push(net.netId) }
    });
    NetBinder.bound = 'Wi-Fi(未验证)';
    NetBinder.lastCellular = { netId: 2 };
    NetBinder.bindBest = async url => events.push(url);
    await NetBinder.bindFallback('https://music.example.test');
    assert.deepEqual(events, [2]);
    await NetBinder.bindFallback('https://192.168.1.10:5001');
    assert.deepEqual(events, [2, 'https://192.168.1.10:5001']);
  }
  // Prepare rejection alone must expose a safe numeric code, not a URL or token.
  {
    const { model, players } = await playing();
    players[0].prepare = async () => { throw { code: 5411002, message: 'private endpoint' }; };
    players[0].handlers.stateChange('initialized');
    await drain();
    assert.equal(model.errorMsg, '准备播放失败（5411002）');
  }
  // A paired AVPlayer error and prepare rejection must not cancel a scheduled route retry.
  {
    const { model, players, timeouts } = await playing();
    players[0].prepare = async () => {
      players[0].handlers.error({ code: 5411002, message: 'synthetic timeout' });
      throw { code: 5411002 };
    };
    players[0].handlers.stateChange('initialized');
    await drain();
    assert.equal(timeouts.length, 1);
    assert.match(model.errorMsg, /重试中/);
    assert.equal(model.intent.wantsPlayback(), true);
  }
  const wifi = 101, bt = 102;
  const publicServer = 'https://music.example.test';
  const lanServer = 'https://192.168.1.20:5001';
  function routes() {
    const events = [], handlers = {}, systemHandlers = {};
    const cfg = { fallback: bt, nets: [wifi, bt], wifiValidated: true, refuseWifi: false };
    const connection = {
      NetBearType: { BEARER_WIFI: 1, BEARER_BLUETOOTH: 2, BEARER_CELLULAR: 0 },
      NetCap: { NET_CAPABILITY_VALIDATED: 16 },
      getAllNets: async () => cfg.nets.map(netId => ({ netId })),
      getDefaultNet: async () => ({ netId: cfg.fallback }),
      getNetCapabilities: async n => ({
        bearerTypes: [n.netId === wifi ? 1 : 2],
        networkCap: n.netId === wifi && !cfg.wifiValidated ? [] : [16]
      }),
      setAppNet: async n => {
        events.push(n.netId);
        if (n.netId === wifi && cfg.refuseWifi) { throw { code: 2100003 }; }
      },
      createNetConnection: spec => {
        if (spec) { assert.deepEqual(spec.netCapabilities.bearerTypes, [1, 0]); }
        const callbacks = spec ? handlers : systemHandlers;
        return { on: (name, f) => { callbacks[name] = f; }, register() {} };
      }
    };
    const { NetBinder } = load('NetBinder', 'NetBinder', { hilog, connection });
    NetBinder.watch();
    NetBinder.onLost = () => events.push('lost');
    NetBinder.onAvailable = () => events.push('available');
    return { NetBinder, events, cfg, handlers, systemHandlers };
  }
  // The network list may still advertise the just-lost Wi-Fi. Explicit unbind precedes resuming via BT.
  {
    const { NetBinder, events, handlers } = routes();
    await NetBinder.bindBest(publicServer);
    handlers.netLost({ netId: wifi });
    await drain();
    await NetBinder.bindBest(publicServer);
    assert.deepEqual(events, [wifi, 'lost', 0, 'available']);
    assert.equal(NetBinder.currentText(), '系统默认（蓝牙）');
  }
  // Connected-but-unvalidated Wi-Fi must not displace usable system Bluetooth for a public NAS.
  {
    const { NetBinder, events, cfg } = routes();
    cfg.wifiValidated = false;
    await NetBinder.bindBest(publicServer);
    assert.deepEqual(events, []);
    assert.equal(NetBinder.currentText(), '系统默认（蓝牙）');
    // LAN NAS can still need that Wi-Fi even though it has no public Internet.
    await NetBinder.bindBest(lanServer);
    assert.deepEqual(events, [wifi]);
  }
  // A zero default handle is not a recovered network; a later Bluetooth event can recover playback.
  {
    const { NetBinder, events, handlers, systemHandlers, cfg } = routes();
    await NetBinder.bindBest(publicServer);
    cfg.fallback = 0;
    handlers.netLost({ netId: wifi });
    await drain();
    assert.deepEqual(events, [wifi, 'lost', 0]);
    cfg.fallback = bt;
    systemHandlers.netAvailable({ netId: bt });
    await drain();
    assert.deepEqual(events, [wifi, 'lost', 0, 'available']);
  }
  // If an explicit pin fails, clear it before using the default route; never pin BT itself.
  {
    const { NetBinder, events, cfg } = routes();
    cfg.refuseWifi = true;
    await NetBinder.bindBest(publicServer);
    assert.deepEqual(events, [wifi, 0]);
    assert.equal(NetBinder.currentText(), '系统默认（蓝牙）');
  }
  console.log('Passed 11 playback and route recovery scenarios with mocked HarmonyOS APIs');
})().catch(error => { console.error(error); process.exitCode = 1; });
