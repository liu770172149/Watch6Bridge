// Node 24+: run actual .ets control flow with mocked HarmonyOS boundaries.
// Run: node watchmusic/tests/playback-recovery.test.cjs
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { stripTypeScriptTypes } = require('node:module');

function load(name, exports, bindings = {}) {
  const code = readFileSync(join(__dirname, '../entry/src/main/ets/common', name + '.ets'), 'utf8')
    .replace(/^import .*;$/gm, '').replace(/^@Observed\s*$/gm, '').replace(/^export /gm, '');
  return new Function(...Object.keys(bindings), stripTypeScriptTypes(code) + '\nreturn {' + exports + '};')(...Object.values(bindings));
}
const { SleepTimer } = load('SleepTimer', 'SleepTimer');
const { PlaybackIntent } = load('PlaybackIntent', 'PlaybackIntent');
const timeline = load('PlaybackTimeline', 'RetryBudget, mediaSeekPosition, preferredDuration');
const hilog = { warn() {}, info() {}, error() {} };
const drain = () => new Promise(resolve => setImmediate(resolve));
function setup(opts = {}) {
  const calls = [], timeouts = [], players = [], streams = [], intervals = new Map();
  let nextInterval = 0, now = 0;
  const AppStorage = { get: key => ({
    accessToken: opts.token ?? 'fixture', serverUrl: 'https://music.example.test', audioCodec: 'mp3'
  })[key] };
  const NetBinder = { bindBest: async url => calls.push(['best', url]), bindFallback: async url => calls.push(['fallback', url]) };
  const { PlayerModel } = load('PlayerModel', 'PlayerModel', {
    PlaybackIntent, SleepTimer, ...timeline, boundedPosition: (v, d) => Math.min(v, d),
    isNextQueuePage: (from, to) => Number(to.split(':')[2]) > Number(from.split(':')[2]), hilog, AppStorage, CtxHolder: { ctx: opts.ctx ?? null }, AppConfig: opts.appConfig,
    SessionService: { updateState: state => calls.push(['state', state]), stop: () => calls.push(['stop']), suspend: () => calls.push(['suspend']) },
    NetBinder, Date: { now: () => now },
    MusicClient: class { setToken() {} getItems(...args) { return opts.getItems(...args); } stream(options) { streams.push(options.trackId); return { url: 'https://music.example.test/fixture', headers: {}, offsetMs: 0 }; } },
    activeSource: () => opts.source ?? 'jellyfin',
    setTimeout: cb => { timeouts.push(cb); return timeouts.length; }, clearTimeout() {},
    setInterval: cb => { intervals.set(++nextInterval, cb); return nextInterval; },
    clearInterval: id => { intervals.delete(id); },
    media: {
      createMediaSourceWithUrl: () => ({}),
      createAVPlayer: async () => {
        const player = {
          handlers: {}, on(name, cb) { this.handlers[name] = cb; },
          async release() {}, async setMediaSource() { if (opts.init) await opts.init(NetBinder); }, async pause() {}, async play() { calls.push(['play']); }
        };
        players.push(player);
        return player;
      }
    }
  });
  const tick = () => { now += 2000; for (const cb of [...intervals.values()]) cb(); };
  return { model: new PlayerModel(), calls, timeouts, players, streams, intervals, tick, NetBinder, advanceClock: n => { now += n; } };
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
    assert.deepEqual(calls, [['suspend']]);
    players[0].handlers.stateChange('paused');
    assert.equal(calls.length, 1);
  }
  {
    const { model, players, calls } = await playing();
    players[0].pause = async () => { players[0].handlers.stateChange('paused'); };
    model.pauseOnly();
    await drain();
    assert.deepEqual(calls, [['suspend']]);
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
  for (const pause of [false, true]) {
    let first = true;
    const { model, NetBinder, streams } = setup({ init(net) {
      if (!first) return;
      first = false;
      net.onLost();
      throw Error('offline during init');
    } });
    model.requestPlay(fixture, 0, 4200);
    await model.chain;
    assert.equal(model.intent.wantsPlayback(), true);
    assert.match(model.errorMsg, /网络断开/);
    if (pause) model.pauseOnly();
    NetBinder.onAvailable();
    await model.chain;
    assert.equal(streams.length, pause ? 1 : 2);
    if (!pause) assert.equal(model.positionMs, 4200);
  }
  function routes(failRegistrations = 0) {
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
        if (n.netId === wifi && cfg.duringPin) cfg.duringPin();
        if (n.netId === wifi && cfg.refuseWifi) { throw { code: 2100003 }; }
      },
      createNetConnection: spec => {
        if (spec) { assert.deepEqual(spec.netCapabilities.bearerTypes, [1, 0]); }
        const callbacks = spec ? handlers : systemHandlers;
        return { on: (name, f) => { callbacks[name] = f; }, register(cb) { if (failRegistrations-- > 0) cb({ code: 1 }); } };
      }
    };
    const { NetBinder } = load('NetBinder', 'NetBinder', { hilog, connection });
    NetBinder.watch();
    NetBinder.onLost = () => events.push('lost');
    NetBinder.onAvailable = () => events.push('available');
    return { NetBinder, events, cfg, handlers, systemHandlers };
  }
  {
    const { NetBinder, events, cfg } = routes();
    cfg.duringPin = () => NetBinder.unwatch();
    await assert.rejects(NetBinder.bindBest(publicServer), /网络任务已结束/);
    await NetBinder.binding;
    assert.deepEqual(events, [wifi, 0]);
    assert.equal(NetBinder.currentText(), '未绑定');
  }
  {
    const { NetBinder, events, cfg, handlers } = routes();
    cfg.duringPin = () => handlers.netLost({ netId: wifi });
    await NetBinder.bindBest(publicServer);
    await drain();
    assert.deepEqual(events, [wifi, 'lost', 0, 'available']);
  }
  {
    const { NetBinder, events, cfg, handlers } = routes();
    cfg.wifiValidated = false;
    await NetBinder.bindBest(publicServer);
    cfg.wifiValidated = true;
    handlers.netCapabilitiesChange({});
    handlers.netCapabilitiesChange({});
    await new Promise(resolve => setTimeout(resolve, 300));
    assert.deepEqual(events, [wifi, 'available']);
  }
  {
    const { NetBinder } = routes(2);
    assert.equal(NetBinder.watchers.length, 0);
    await NetBinder.bindBest(publicServer);
    assert.equal(NetBinder.watchers.length, 2);
  }
  {
    const { NetBinder, handlers, events } = routes();
    await NetBinder.bindBest(publicServer);
    await NetBinder.bindFallback(publicServer);
    handlers.netCapabilitiesChange({});
    await new Promise(resolve => setTimeout(resolve, 300));
    await NetBinder.bindBest(publicServer);
    assert.equal(NetBinder.currentText(), '系统默认（蓝牙）');
    assert.deepEqual(events, [wifi, 0, 'available']);
    NetBinder.avoidUntil = Date.now() - 1;
    await NetBinder.bindBest(publicServer);
    assert.equal(NetBinder.currentText(), 'Wi-Fi');
  }
  {
    const { NetBinder, events, cfg } = routes();
    cfg.duringPin = () => { NetBinder.unwatch(); NetBinder.watch(); };
    await assert.rejects(NetBinder.bindBest(publicServer), /网络任务已结束/);
    await NetBinder.binding;
    assert.deepEqual(events, [wifi, 0]);
    assert.equal(NetBinder.currentText(), '未绑定');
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
  {
    const { model, players, calls } = await playing();
    let finish;
    players[0].currentTime = 3400;
    players[0].pause = () => new Promise(resolve => { finish = resolve; });
    model.pauseOnly();
    model.resume();
    finish();
    await drain();
    assert.equal(model.positionMs, 3400);
    assert.deepEqual(calls, [['suspend'], ['play']]);
  }
  {
    const { model, players } = setup();
    model.restore(fixture, 0, 1234);
    assert.equal(model.positionMs, 1234);
    assert.equal(players.length, 0);
    model.resume();
    await model.chain;
    assert.equal(players.length, 1);
    assert.equal(model.positionMs, 1234);
  }
  const cursor = { id: 'as:page:100:as%3Asongs', sortKey: 'SortName', ascending: true };
  const second = { id: 'song-101', type: 'Audio', name: '101', artistNames: '', runTimeTicks: 10000 };
  {
    const requests = [];
    const { model } = setup({ source: 'audio_station', getItems: (...args) => {
      requests.push(args);
      return Promise.resolve([{ ...second, id: 'fixture' }, second]);
    } });
    model.playCatalog(fixture, 0, cursor);
    await model.chain;
    model.next(); model.next();
    await drain(); await model.chain;
    assert.equal(requests.length, 1);
    assert.equal(requests[0][1], cursor.id);
    assert.equal(model.currentId, second.id);
    assert.equal(model.queue.length, 2);
  }
  {
    let resolve;
    const { model } = setup({ source: 'audio_station', getItems: () => new Promise(r => { resolve = r; }) });
    model.playCatalog(fixture, 0, cursor);
    await model.chain;
    model.next();
    await model.stop();
    resolve([second]);
    await drain();
    assert.equal(model.currentId, '');
  }
  // Progress callbacks update the UI; the watchdog samples the clock without publishing progress.
  {
    const { model, players, intervals, tick } = await playing();
    const p = players[0];
    assert.equal(intervals.size, 1);
    p.currentTime = 6200;
    p.handlers.timeUpdate(6000);
    tick();
    assert.equal(model.positionMs, 6000);
    assert.equal(model.lastGoodPos, 6200);
    model.pauseOnly();
    await drain();
    assert.equal(model.positionMs, 6200);
    assert.equal(intervals.size, 0);
    p.handlers.timeUpdate(7000);
    assert.equal(model.positionMs, 6200);
    model.resume();
    assert.equal(intervals.size, 1);
    p.handlers.stateChange('playing');
    assert.equal(intervals.size, 1);
    p.handlers.stateChange('completed');
    assert.equal(intervals.size, 0);
  }
  // When offline no interval wakes the watch; recovery must create exactly one fresh watchdog.
  {
    const { model, players, intervals, NetBinder } = await playing();
    NetBinder.onLost();
    assert.equal(intervals.size, 0);
    players[0].handlers.timeUpdate(10000);
    assert.equal(model.positionMs, 0);
    NetBinder.onAvailable();
    await model.chain;
    assert.equal(players.length, 2);
    assert.equal(intervals.size, 1);
    players[1].handlers.error({ code: 5411002, message: 'synthetic timeout' });
    assert.equal(intervals.size, 0);
    await model.stop();
    assert.equal(intervals.size, 0);
  }
  // A resume whose play promise never produces playing must fail cleanly after the deadline.
  {
    const { model, players, intervals, tick } = await playing();
    model.pauseOnly();
    await drain();
    players[0].play = () => new Promise(() => {});
    model.resume();
    for (let i = 0; i < 23; i++) tick();
    assert.match(model.errorMsg, /超时/);
    assert.equal(intervals.size, 0);
  }
  // A long but still recoverable stall must not rewrite the same periodic bookmark.
  {
    const { model, players, tick } = await playing();
    let checkpoints = 0;
    const persist = model.persistNow.bind(model);
    model.persistNow = () => { checkpoints++; persist(); };
    players[0].currentTime = 6000;
    for (let i = 0; i < 9; i++) tick();
    assert.equal(checkpoints, 0);
    players[0].currentTime = 6600;
    players[0].handlers.timeUpdate(6600);
    tick();
    assert.equal(checkpoints, 1);
  }
  // Track completion must not advance, and termination must wait for the strict bookmark write.
  {
    const events = [];
    let flush;
    const { model, players } = setup({
      ctx: { terminateSelf: async () => events.push('exit') },
      appConfig: {
        loadPlayState: async () => '',
        savePlayState: async (_, json, strict) => {
          if (strict) {
            events.push(['save', JSON.parse(json).positionMs]);
            await new Promise(r => { flush = r; });
          }
        }
      }
    });
    model.requestPlay([...fixture, { ...fixture[0], id: 'second' }], 0);
    await model.chain;
    players[0].release = async () => { events.push('release'); };
    model.setSleepTimer(-1);
    players[0].handlers.stateChange('completed');
    await drain();
    assert.equal(players.length, 1);
    assert.deepEqual(events, [['save', 0], 'release']);
    flush();
    await drain();
    assert.equal(events.at(-1), 'exit');
  }
  // A cancelled timer callback is inert; minutes save the live position, not stale UI progress.
  {
    const events = [];
    const { model, players, timeouts, advanceClock } = setup({
      ctx: { terminateSelf: async () => events.push('exit') },
      appConfig: {
        loadPlayState: async () => '',
        savePlayState: async (_, json, strict) => { if (strict) events.push(JSON.parse(json).positionMs); }
      }
    });
    model.requestPlay(fixture, 0);
    await model.chain;
    model.playerState = 'playing';
    players[0].currentTime = 12345;
    model.setSleepTimer(15);
    model.setSleepTimer(30);
    advanceClock(15 * 60000);
    timeouts[0]();
    await drain();
    assert.deepEqual(events, []);
    advanceClock(15 * 60000);
    timeouts[1]();
    await drain();
    assert.deepEqual(events, [12345, 'exit']);
  }
  // A failed persistent write stops playback but doesn't exit and hide the failure.
  {
    let terminated = false;
    const { model, players } = setup({
      ctx: { terminateSelf: async () => { terminated = true; } },
      appConfig: {
        loadPlayState: async () => '',
        savePlayState: async (_, __, strict) => { if (strict) throw Error('write failed'); }
      }
    });
    model.requestPlay(fixture, 0);
    await model.chain;
    model.setSleepTimer(-1);
    players[0].handlers.stateChange('completed');
    await drain();
    assert.equal(terminated, false);
    assert.match(model.errorMsg, /保存进度失败/);
    assert.equal(model.isPlaying, false);
  }
  // Verify the actual BrowsePage handler selects the tapped occurrence, not the last matching song ID.
  {
    const src = readFileSync(join(__dirname, '../entry/src/main/ets/pages/BrowsePage.ets'), 'utf8');
    const start = src.indexOf('  private openEntry(');
    const end = src.indexOf('  @Builder', start);
    assert.ok(start >= 0 && end > start);
    const method = stripTypeScriptTypes('function ' + src.slice(start, end).trim().replace('private ', ''));
    const captures = [];
    const browse = new Function('AppStorage', 'activeSource', 'playerModel', method + '; return openEntry;')(
      { get: () => 'fixture' }, () => 'audio_station', { playCatalog: (...args) => captures.push(args) });
    const entries = [
      { id: 'A', occurrence: 'as:occ:0:mix' },
      { id: 'B', occurrence: 'as:occ:1:mix' },
      { id: 'A', occurrence: 'as:occ:2:mix' }
    ].map(row => ({ ...row, type: 'Audio', name: row.id, artistNames: '', runTimeTicks: 0 }));
    for (const index of [0, 2]) {
      browse.call({ visible: true, accessToken: 'fixture', entries, savePlayState() {} }, entries[index]);
      const [queue, selected] = captures.at(-1);
      assert.deepEqual(queue.map(t => t.id), ['A', 'B', 'A']);
      assert.equal(selected, index);
      assert.equal(queue[selected].occurrence, entries[index].occurrence);
    }
  }
  // The 101st playlist item may have the same media ID as the 100th; it still plays next.
  {
    const tail = { ...fixture[0], id: 'A', occurrence: 'as:occ:99:mix' };
    const row = { id: 'A', type: 'Audio', name: 'A', artistNames: '', runTimeTicks: 0,
      occurrence: 'as:occ:100:mix' };
    const { model, streams, players } = setup({ source: 'audio_station', getItems: async () => [row,
      { ...row, id: 'B', occurrence: 'as:occ:101:mix' }] });
    model.playCatalog([tail], 0, { id: 'as:page:100:as%3Aplaylist%3Amix', sortKey: 'SortName', ascending: true });
    await model.chain;
    players[0].handlers.stateChange('completed');
    await drain(); await model.chain;
    assert.deepEqual(streams, ['A', 'A']);
    assert.equal(model.currentOccurrence, row.occurrence);
    assert.equal(model.queue[0].occurrence, tail.occurrence);
    assert.equal(model.queue[2].id, 'B');
  }
  // Cold restore retains the selected copy, while requesting playback by original song ID.
  {
    const queue = [0, 1, 2].map(i => ({ ...fixture[0], id: i === 1 ? 'B' : 'A', occurrence: 'as:occ:' + i + ':mix' }));
    const { model, streams } = setup({ source: 'audio_station' });
    model.restore(queue, 2, 1234);
    assert.equal(model.currentOccurrence, 'as:occ:2:mix');
    assert.equal(model.positionMs, 1234);
    model.resume();
    await model.chain;
    assert.deepEqual(streams, ['A']);
    assert.equal(model.currentOccurrence, 'as:occ:2:mix');
    assert.equal(model.positionMs, 1234);
  }
  console.log('Passed 33 playback, pagination, sleep and route scenarios with mocked HarmonyOS APIs');
})().catch(error => { console.error(error); process.exitCode = 1; });
