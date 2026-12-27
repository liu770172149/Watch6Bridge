// Run with TypeScript 5.8.3 on NODE_PATH. No network or account required.
const assert = require('node:assert/strict');
const ts = require('typescript');
const path = require('node:path');
const source = require('node:fs').readFileSync(path.join(__dirname, '../entry/src/main/ets/common/AudioRangeLoader.ets'), 'utf8');
const js = ts.transpileModule(source, { compilerOptions: {
  module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020
} }).outputText;
const url = 'https://music.example.test/stream';
const mod = {};
const pending = [];
const kits = {
  media: { LoadingRequestError: { LOADING_ERROR_SUCCESS: 0, LOADING_ERROR_NO_RESOURCE: 2 } },
  hilog: { info() {}, warn() {} },
  http: { RequestMethod: { GET: 'GET' }, HttpDataType: { ARRAY_BUFFER: 1 },
    createHttp() {
      return { destroy() { this.closed = true; },
        request(target, opts) {
          assert.equal(target, url);
          assert.equal(opts.maxRedirects, 0);
          assert.equal(opts.header.Cookie, 'id=fixture');
          return new Promise(resolve => pending.push({ resolve, opts, job: this }));
        }
      };
    }
  }
};
new Function('exports', 'require', js)(mod, () => kits);
const tick = () => new Promise(resolve => setImmediate(resolve));
async function test() {
  const loader = new mod.AudioRangeLoader({ url, headers: { Cookie: 'id=fixture' } });
  const events = [];
  const id = loader.open({ url,
    respondHeader(i, h) { events.push(h['Content-Length']); },
    respondData(i, offset, data) { events.push(offset); return Math.min(131072, data.byteLength); },
    finishLoading(i, code) { events.push('end' + code); }
  });
  assert(id > 0);
  assert.equal(loader.open({ url: url + '/other' }), -1);
  const reply = async (job, start, len, status = 206) => {
    job.resolve({ responseCode: status, result: new ArrayBuffer(len),
      header: { 'content-range': 'bytes ' + start + '-' + (start + len - 1) + '/262150' } });
    await tick();
    assert(job.job.closed);
  };
  loader.read(id, 0, -1);
  assert.equal(pending[0].opts.header.Range, 'bytes=0-262143');
  await reply(pending.shift(), 0, 262144);
  assert.equal(pending[0].opts.header.Range, 'bytes=262144-262149');
  await reply(pending.shift(), 262144, 6);
  assert.deepEqual(events.splice(0), ['262150', 0, 131072, 262144, 'end0']);
  loader.read(id, 42, 8);
  const stale = pending.shift();
  loader.read(id, 55, 2);
  await reply(stale, 42, 8);
  await reply(pending.shift(), 55, 2);
  assert.deepEqual(events.splice(0), ['2', 55, 'end0']);
  loader.read(id, 10, 2);
  await reply(pending.shift(), 0, 2);
  assert.deepEqual(events.splice(0), ['end2']);
  loader.read(id, 0, 2);
  await reply(pending.shift(), 0, 2, 302);
  assert.deepEqual(events.splice(0), ['end2']);
  loader.read(id, 0, 2);
  loader.dispose();
  await reply(pending.shift(), 0, 2);
  assert.deepEqual(events, []);
  assert.equal(loader.open({ url }), -1);
  const back = new mod.AudioRangeLoader({ url, headers: { Cookie: 'id=fixture' } });
  const received = [];
  let full = true;
  let tail;
  let finish = false;
  const backId = back.open({ url,
    respondHeader() {},
    respondData(i, off, data) {
      if (off === 0) return 1;
      if (off === 1) {
        if (tail) assert.equal(data, tail);
        tail = data;
      }
      if (full) return -3;
      received.push(off);
      return data.byteLength;
    },
    finishLoading(i, code) { finish = code === 0; }
  });
  back.read(backId, 0, 2);
  await reply(pending.shift(), 0, 2);
  assert.equal(finish, false);
  assert.deepEqual(received, []);
  assert.equal(pending.length, 0);
  full = false;
  await new Promise(r => setTimeout(r, 250));
  assert.deepEqual(received, [1]);
  assert.equal(finish, true);
  full = true;
  back.read(backId, 2, 2);
  await reply(pending.shift(), 2, 2);
  back.dispose();
  full = false;
  await new Promise(r => setTimeout(r, 250));
  assert.deepEqual(received, [1]);
  let active = false, waits = 0, result = -1;
  const stalled = new mod.AudioRangeLoader({ url, headers: { Cookie: 'id=fixture' } }, () => active);
  const blocked = stalled.open({ url, respondHeader() {}, respondData() { return -3; },
    finishLoading(i, code) { result = code; } });
  // Simulate prolonged pause, then continuous backpressure while playback is wanted.
  stalled.handles.get(blocked).waitForSpace = async () => {
    if (++waits === 100) active = true;
    if (waits > 200) throw Error('no timeout');
  };
  stalled.read(blocked, 0, 2);
  await reply(pending.shift(), 0, 2);
  assert(waits >= 159 && waits < 200);
  assert.equal(result, 2);
  assert.match(stalled.failure, /持续满/);
  stalled.dispose();
  console.log('AudioRangeLoader mock regression tests passed, including buffer-full resume and cancellation');
}
test().catch(e => { console.error(e); process.exitCode = 1; });
