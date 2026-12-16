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
  console.log('Passed 5 playback recovery scenarios with mocked HarmonyOS APIs');
})().catch(error => { console.error(error); process.exitCode = 1; });
