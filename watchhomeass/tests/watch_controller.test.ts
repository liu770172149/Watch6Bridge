import { AppController } from './common/AppController';
import { hooks, prefs, resetMocks, http } from './common/PlatformMocks';
import { CardGroup, CardItem, PendingOperation, StoredCredential } from './protocol/Models';

const cred: StoredCredential = {
  serverUrl: 'https://gateway.example.invalid', gatewayId: 'gw-test-controller',
  deviceId: 'test-device', deviceToken: 'synthetic_token', expiresAt: 2000000000
};
const low: CardItem = {
  id: 'mock_switch', type: 'ha_switch', title: 'Mock switch', icon: 'switch',
  risk: 'low', available: true, state: 'off', subtitle: '', updatedAt: 'test'
};
const medium: CardItem = {
  id: 'mock_wol', type: 'wol', title: 'Mock WOL', icon: 'power',
  risk: 'medium', available: true, state: 'unknown', subtitle: '', updatedAt: 'test'
};
let revision = 1;
let posts: string[] = [];
let queries: string[] = [];
let pairCalls = 0;
let postReply: (id: string, action: string) => Promise<http.Response>;
let queryReply: (id: string) => Promise<http.Response>;
let passed = 0;
const base = { schemaVersion: 1, gatewayId: cred.gatewayId, serverTime: 'test' };
function json(responseCode: number, body: object): http.Response {
  return { responseCode, result: JSON.stringify(body) };
}
function op(id: string, action = low.id, status = 'succeeded', code = 'confirmed', httpStatus = 200): http.Response {
  return json(httpStatus, { ...base, code, operation: { requestId: id, actionId: action, status, code, message: '' } });
}
function expect(val: unknown, wanted: unknown, name: string): void {
  if (val !== wanted) throw Error(name + ': expected ' + wanted + ', got ' + val);
  passed++;
}
function pending(): PendingOperation | null {
  const raw = prefs.get('pending_operation');
  return typeof raw === 'string' ? JSON.parse(raw) as PendingOperation : null;
}
function deferred<T>() {
  let resolve!: (val: T) => void;
  const promise = new Promise<T>(r => { resolve = r; });
  return { promise, resolve };
}
async function until(check: () => boolean): Promise<void> {
  for (let i = 0; i < 500; i++) {
    if (check()) return;
    await new Promise<void>(r => setTimeout(r, 2));
  }
  throw Error('condition did not settle');
}
function groups(): CardGroup[] { return AppStorage.get<CardGroup[]>('groups') ?? []; }
async function setup(paired = true): Promise<AppController> {
  resetMocks();
  revision = 1; posts = []; queries = []; pairCalls = 0;
  hooks.credential = paired ? cred : null;
  postReply = async (id, action) => op(id, action);
  queryReply = async id => op(id, pending()?.actionId);
  hooks.http = async (url, opts) => {
    const path = new URL(url).pathname;
    if (path.endsWith('/dashboard')) return json(200, { ...base, revision, staleAfterSec: 30,
      groups: [{ id: 'mock_group', title: 'Test', items: [low, medium] }] });
    if (path.includes('/actions/')) {
      const id = opts.header['X-Request-Id'];
      posts.push(id);
      expect(pending()?.requestId, id, 'record exists before POST');
      return await postReply(id, path.split('/').pop()!);
    }
    if (path.includes('/operations/')) {
      const id = path.split('/').pop()!;
      queries.push(id);
      return await queryReply(id);
    }
    if (path.endsWith('/pair') && opts.method === http.RequestMethod.POST) {
      pairCalls++;
      return json(200, { ...base, deviceId: cred.deviceId, deviceToken: cred.deviceToken, expiresAt: cred.expiresAt, revision });
    }
    if (path.endsWith('/pair') && opts.method === http.RequestMethod.DELETE) return json(200, base);
    throw Error('unexpected route ' + path);
  };
  const app = new AppController();
  await app.bootstrap();
  return app;
}

async function main(): Promise<void> {
  // Concurrent taps during storage flush, then refresh cannot evict the owner.
  let app = await setup();
  const save = deferred<void>();
  hooks.flush = () => save.promise;
  const first = app.dispatchCardAction(low);
  await until(() => pending() !== null);
  expect(AppStorage.get('busyActionId'), low.id, 'lock before flush');
  await app.dispatchCardAction(low);
  expect(await app.refreshDashboard(true), false, 'manual refresh blocked during action');
  expect(posts.length, 0, 'no POST until flush');
  save.resolve();
  await first;
  expect(posts.length, 1, 'only one POST');
  expect(pending(), null, 'terminal record cleared');
  expect(AppStorage.get('busyActionId'), '', 'busy released');
  app.onDestroy();

  for (const background of [false, true]) {
    app = await setup();
    const gate = deferred<void>();
    let queued = false;
    hooks.beforeRequest = () => { queued = true; return gate.promise; };
    const action = app.dispatchCardAction(medium, app.beginCardHold(medium));
    await until(() => queued);
    const clock = Date.now;
    if (background) app.onBackground();
    else Date.now = () => clock() + 60000;
    try {
      gate.resolve();
      await action;
    } finally { Date.now = clock; }
    expect(posts.length, 0, 'expired or cancelled queued POST never sent');
    expect(pending(), null, 'unsent POST leaves no recovery record');
    expect(queries.length, 0, 'unsent POST never polled');
    app.onDestroy();
  }

  // Background during save must not send. Returning before the flush completes must recover.
  app = await setup();
  const delayed = deferred<void>(); hooks.flush = () => delayed.promise;
  const second = app.dispatchCardAction(low);
  await until(() => pending() !== null);
  app.onBackground(); app.onForeground();
  delayed.resolve(); await second;
  await until(() => groups().length > 0 && AppStorage.get('dashboardStale') === false && notBusy());
  expect(posts.length, 0, 'no background POST');
  expect(pending(), null, 'unsent record cleaned');
  app.onDestroy();

  // Pending POST: cancel a real polling sleep by switching to settings, then recover same ID.
  app = await setup();
  postReply = async (id, action) => op(id, action, 'pending', 'pending', 202);
  queryReply = async id => op(id, low.id, 'pending', 'pending');
  const third = app.dispatchCardAction(low);
  await until(() => queries.length === 1);
  await new Promise<void>(r => setTimeout(r, 10));
  const original = posts[0];
  app.openSettings();
  queryReply = async id => op(id);
  app.backToDashboard();
  await third;
  await until(() => pending() === null && notBusy());
  expect(posts.length, 1, 'recovery never reposts');
  expect(queries.every(id => id === original), true, 'same requestId');
  app.onDestroy();

  // Medium requires a fresh current epoch. Neither direct dispatch nor old hold can run.
  app = await setup();
  const hold = app.beginCardHold(medium);
  expect(hold >= 0, true, 'fresh hold allowed');
  revision = 2; await app.refreshDashboard(true);
  await app.dispatchCardAction(medium, hold);
  await app.dispatchCardAction(medium);
  expect(posts.length, 0, 'stale and unconfirmed hold rejected');
  await app.dispatchCardAction(medium, app.beginCardHold(medium));
  expect(posts.length, 1, 'new hold can run');
  app.onDestroy();

  // Proxy 504 / result persistence 503 / mismatched operation / 404 retain original record.
  for (const response of [
    { responseCode: 504, result: '<html>timeout</html>' },
    json(503, { ...base, code: 'result_persistence_unknown' }),
    op('00010203-0405-4607-8809-ffffffffffff'),
  ]) {
    app = await setup();
    postReply = async () => response;
    queryReply = async () => json(404, { ...base, code: 'not_found' });
    await app.dispatchCardAction(low);
    expect(posts.length, 1, 'ambiguous write not retried');
    expect(pending()?.requestId, posts[0], 'retained unresolved ID');
    expect(AppStorage.get('pendingUnresolved'), true, 'unresolved visible');
    expect(notBusy(), true, 'timeout releases executing UI');
    await app.dispatchCardAction(low);
    expect(posts.length, 1, 'new action blocked while unresolved');
    queryReply = async id => op(id);
    await app.refreshDashboard(true);
    expect(pending(), null, 'matching terminal read clears record');
    expect(queries.every(id => id === posts[0]), true, 'only original ID queried');
    app.onDestroy();
  }

  // A proxy 504 with a seemingly valid body is not a gateway terminal receipt.
  app = await setup();
  postReply = async (id, action) => op(id, action, 'succeeded', 'confirmed', 504);
  queryReply = async id => op(id);
  await app.dispatchCardAction(low);
  expect(queries.length, 1, '504 body independently rechecked');
  expect(posts.length, 1, '504 body never reposted');
  app.onDestroy();

  // Real persisted error envelope is terminal even if response has a business HTTP error.
  app = await setup();
  postReply = async (id, action) => op(id, action, 'failed', 'upstream_rejected', 502);
  await app.dispatchCardAction(low);
  expect(pending(), null, 'verified terminal failure cleared');
  expect(queries.length, 0, 'no poll for verified terminal');
  app.onDestroy();

  // Preferences / RNG exceptions must not leak lock or issue POST.
  app = await setup();
  hooks.randomError = true;
  await app.dispatchCardAction(low);
  expect(posts.length, 0, 'RNG failure no POST');
  expect(notBusy(), true, 'RNG failure releases lock');
  hooks.randomError = false;
  await app.refreshDashboard(true);
  hooks.prefsError = true;
  await app.dispatchCardAction(low);
  expect(posts.length, 0, 'preferences failure no POST');
  expect(notBusy(), true, 'preferences failure releases lock');
  app.onDestroy();

  // Pair errors are returned; interrupted asset save cannot revive credentials.
  app = await setup(false);
  hooks.prefsError = true;
  expect((await app.pairWithGateway(cred.serverUrl, '123456')).length > 0, true, 'pair prefs error returned');
  hooks.prefsError = false; hooks.randomError = true;
  expect((await app.pairWithGateway(cred.serverUrl, '123456')).length > 0, true, 'pair RNG error returned');
  expect(pairCalls, 0, 'no pair POST before local setup');
  hooks.randomError = false;
  const assetSave = deferred<void>(); hooks.assetSave = () => assetSave.promise;
  const pair = app.pairWithGateway(cred.serverUrl, '123456');
  await until(() => pairCalls === 1);
  await new Promise<void>(r => setTimeout(r, 10));
  app.onBackground(); assetSave.resolve();
  expect((await pair).length > 0, true, 'cancelled pair reports error');
  expect(hooks.credential, null, 'cancelled pair asset removed');
  app.onDestroy();

  // A verified 401 on dashboard auto-clears. Local cleanup cannot overlap that async removal.
  app = await setup();
  const clear = deferred<void>();
  hooks.assetClear = () => clear.promise;
  hooks.http = async () => json(401, { ...base, code: 'unauthorized' });
  const expired = app.refreshDashboard(false);
  await until(() => prefs.get('credential_clear_pending') === true);
  expect(await app.forceClearLocalCredential(), false, 'auto-clear owns credential removal');
  expect((await app.unpair()).ok, false, 'manual unpair blocked during auto-clear');
  clear.resolve();
  await expired;
  expect(AppStorage.get('stage'), 'pair', 'auto-clear completes');
  app.onDestroy();

  // Failed secure delete must not say success, and persisted tombstone blocks restart.
  app = await setup();
  app.openSettings();
  hooks.assetClearError = true;
  expect(await app.forceClearLocalCredential(), false, 'failed clear reported');
  expect(AppStorage.get('stage'), 'settings', 'failed clear remains settings');
  expect(AppStorage.get('credentialBlocked'), true, 'credentialBlocked exposed to SettingsView');
  expect(prefs.get('credential_clear_pending'), true, 'delete intent persisted');
  app.backToDashboard();
  expect(AppStorage.get('stage'), 'settings', 'no dashboard revival');
  app.onDestroy();
  const recreated = new AppController();
  await recreated.bootstrap();
  expect(AppStorage.get('stage'), 'settings', 'restart blocks old credential');
  expect(AppStorage.get('credentialBlocked'), true, 'restart exposes credentialBlocked');
  hooks.assetClearError = false;
  expect(await recreated.forceClearLocalCredential(), true, 'retry succeeds');
  expect(hooks.credential, null, 'asset absent');
  expect(AppStorage.get('credentialBlocked'), false, 'credentialBlocked cleared after removal');
  expect(AppStorage.get('stage'), 'pair', 'only confirmed removal returns pair');
  recreated.onDestroy();

  // P1-1: Permanent 404 / corrupted pending_operation can be manually acknowledged without re-POST.
  app = await setup();
  postReply = async () => ({ responseCode: 504, result: '<html>timeout</html>' });
  queryReply = async () => json(404, { ...base, code: 'not_found' });
  await app.dispatchCardAction(low);
  expect(posts.length, 1, 'initial ambiguous POST sent once');
  expect(AppStorage.get('pendingUnresolved'), true, '404 retains unresolved lock');
  hooks.prefsError = true;
  expect(await app.acknowledgeUnresolvedOperation(), false, 'ack failure keeps lock');
  expect(AppStorage.get('pendingUnresolved'), true, 'lock retained on prefs failure');
  hooks.prefsError = false;
  expect(await app.acknowledgeUnresolvedOperation(), true, 'manual ack clears permanent 404 lock');
  expect(pending(), null, 'pending_operation removed after manual ack');
  expect(AppStorage.get('pendingUnresolved'), false, 'unresolved flag cleared');
  expect(posts.length, 1, 'manual ack never reposts action');
  postReply = async (id, action) => op(id, action);
  await app.dispatchCardAction(low);
  expect(posts.length, 2, 'new action succeeds after manual ack');
  app.onDestroy();

  // P1-1 corrupted prefs record can also be cleared via acknowledgeUnresolvedOperation.
  app = await setup();
  prefs.set('pending_operation', '{corrupted-json');
  await app.refreshDashboard(true);
  expect(AppStorage.get('pendingUnresolved'), true, 'corrupted record locks dashboard');
  expect(await app.acknowledgeUnresolvedOperation(), true, 'corrupted record cleared via manual ack');
  expect(pending(), null, 'corrupted pending_operation deleted');
  expect(AppStorage.get('pendingUnresolved'), false, 'unlocked after corrupted record cleared');
  app.onDestroy();

  // P2-1: Persisted gateway failure codes surface actionable user banners.
  for (const tc of [
    { code: 'state_mismatch', status: 409, snippet: '设备状态已变化', kind: 'warn' },
    { code: 'upstream_auth_error', status: 502, snippet: 'HA 鉴权失败', kind: 'error' },
    { code: 'provider_unavailable', status: 503, snippet: '上游服务暂不可用', kind: 'error' },
  ]) {
    app = await setup();
    postReply = async (id, action) => op(id, action, 'failed', tc.code, tc.status);
    await app.dispatchCardAction(low);
    const banner = String(AppStorage.get('bannerText') ?? '');
    expect(banner.includes(tc.snippet), true, 'banner preserves ' + tc.code + ' message');
    expect(AppStorage.get('bannerKind'), tc.kind, 'banner kind for ' + tc.code);
    app.onDestroy();
  }

  // P2-3: NetworkMonitor stops on background and restarts on foreground.
  app = await setup();
  const startsBefore = hooks.netMonitorStarts;
  const stopsBefore = hooks.netMonitorStops;
  app.onBackground();
  expect(hooks.netMonitorStops, stopsBefore + 1, 'network monitor stops on background');
  app.onForeground();
  expect(hooks.netMonitorStarts, startsBefore + 1, 'network monitor restarts on foreground');
  app.onDestroy();

  // P2-4: GatewayClient retry sleep timer is cancelled immediately on background without second GET.
  app = await setup();
  let dashCalls = 0;
  const origHttp = hooks.http;
  hooks.http = async (url, opts) => {
    if (new URL(url).pathname.endsWith('/dashboard')) {
      dashCalls++;
      throw Error('transient net fail');
    }
    return await origHttp(url, opts);
  };
  const t0 = Date.now();
  const refreshPromise = app.refreshDashboard(false);
  await until(() => dashCalls === 1);
  await new Promise<void>(r => setTimeout(r, 20));
  app.onBackground();
  await refreshPromise;
  expect(Date.now() - t0 < 250, true, 'retry sleep cancelled immediately without waiting 400ms');
  expect(dashCalls, 1, 'cancelled read retry does not fire second GET');
  app.onDestroy();

  // Direct route selection runs before dashboard sync, and initial network failure keeps hasSyncedOnce=false.
  resetMocks();
  hooks.credential = cred;
  hooks.http = async () => { throw Error('offline'); };
  app = new AppController();
  await app.bootstrap();
  expect(hooks.routeEnsures >= 1, true, 'ensureRoute called before initial dashboard sync');
  expect(AppStorage.get('hasSyncedOnce'), false, 'failed initial sync keeps hasSyncedOnce false');
  hooks.http = async (url) => {
    if (new URL(url).pathname.endsWith('/dashboard')) {
      return json(200, { ...base, revision: 1, staleAfterSec: 30, groups: [] });
    }
    throw Error('unexpected route');
  };
  expect(await app.refreshDashboard(true), true, 'manual refresh succeeds when route recovers');
  expect(AppStorage.get('hasSyncedOnce'), true, 'successful sync sets hasSyncedOnce true even with empty groups');
  app.onDestroy();

  // Temporary flash cards: dashboard populates flashCards and deleteFlashCard issues DELETE /cards/<id> and removes card locally.
  app = await setup();
  const flashId = '00010203-0405-4607-8809-0a0b0c0d0e0f';
  let expiry = Math.floor(Date.now() / 1000) + 3600;
  const deletedCardPaths: string[] = [];
  const deleteGate = deferred<void>();
  let deletion = 0;
  let flashReads = 0;
  hooks.http = async (url, opts) => {
    const path = new URL(url).pathname;
    if (path === '/watch/v1/cards') {
      flashReads++;
      return json(200, { ...base, gatewayId: flashReads === 1 ? cred.gatewayId : 'wrong', flashCards: [{
        id: flashId, version: 'v1', category: 'parcel', title: 'fixture', primaryCode: 'sample', expiresAt: expiry
      }] });
    }
    if (path.endsWith('/dashboard')) {
      return json(200, {
        ...base,
        revision: 2,
        staleAfterSec: 30,
        groups: [{ id: 'mock_group', title: 'Test', items: [low] }],
        flashCards: [{
          id: flashId, version: "v1",
          category: 'parcel',
          title: '菜鸟驿站',
          primaryCode: '12-3-4567',
          detail: '快递取件码',
          source: 'phone_auto',
          expiresAt: expiry
        }]
      });
    }
    if (path === '/watch/v1/cards/' + flashId && opts.method === http.RequestMethod.DELETE) {
      expect(opts.header['X-Flash-Version'], 'v1', 'delete carries displayed version');
      deletedCardPaths.push(path);
      deletion++;
      if (deletion === 1) return { responseCode: 404, result: '<html>not found</html>' };
      if (deletion === 2) return json(200, { ...base, gatewayId: 'wrong', ok: true });
      if (deletion === 3) await deleteGate.promise;
      if (deletion === 4) return json(404, { ...base, code: 'not_found' });
      return json(200, { ...base, ok: true });
    }
    throw Error('unexpected route ' + path);
  };
  expect(await app.refreshFlashCards(), true, 'standalone flash read');
  expect(await app.refreshFlashCards(), false, 'foreign flash reply rejected');
  expect((AppStorage.get<unknown[]>('flashCards') ?? []).length, 1, 'failed read preserves cards');
  expect(await app.deleteFlashCard(flashId, 'old'), false, 'obsolete dialog rejected');
  expect(await app.refreshDashboard(true), true, 'flash dashboard sync');
  expect((AppStorage.get<unknown[]>('flashCards') ?? []).length, 1, 'flash card stored in AppStorage');
  expect(await app.deleteFlashCard(flashId, 'v1'), false, 'proxy 404 rejected');
  expect(await app.deleteFlashCard(flashId, 'v1'), false, 'wrong gateway rejected');
  expect((AppStorage.get<unknown[]>('flashCards') ?? []).length, 1, 'ambiguous delete retains flash');
  const deleting = app.deleteFlashCard(flashId, 'v1');
  await until(() => deletion === 3);
  expect(await app.refreshDashboard(true), false, 'delete excludes refresh');
  deleteGate.resolve();
  expect(await deleting, true, 'deleteFlashCard succeeds');
  expect(deletedCardPaths.length, 3, 'no automatic DELETE retry');
  await app.refreshDashboard(false);
  expect(await app.deleteFlashCard(flashId, 'v1'), true, 'verified not_found accepted');
  expect((AppStorage.get<unknown[]>('flashCards') ?? []).length, 0, 'flash card removed from AppStorage');
  expect(AppStorage.get('bannerKind'), 'success', 'deleteFlashCard shows success banner');
  expiry = Math.floor(Date.now() / 1000) - 1;
  await app.refreshDashboard(false);
  expect((AppStorage.get<unknown[]>('flashCards') ?? []).length, 0, 'expired flash hidden');
  expiry = (Date.now() + 100) / 1000;
  await app.refreshDashboard(false);
  await until(() => (AppStorage.get<unknown[]>('flashCards') ?? []).length === 0);
  expect(deletedCardPaths.length, 4, 'expiry never issues DELETE');
  app.onDestroy();

  // Wi-Fi switch recovery: stale/failed foreground dashboard auto-refreshes when new route binds; fresh dashboard skips redundant fetch.
  resetMocks();
  hooks.credential = cred;
  let recoveryGets = 0;
  hooks.http = async () => { throw Error('wifi switching'); };
  app = new AppController();
  await app.bootstrap();
  expect(AppStorage.get('dashboardStale'), true, 'initial wifi switch leaves dashboard stale');
  expect(AppStorage.get('hasSyncedOnce'), false, 'initial wifi switch not yet synced');
  hooks.http = async (url) => {
    if (new URL(url).pathname.endsWith('/dashboard')) {
      recoveryGets++;
      return json(200, { ...base, revision: 3, staleAfterSec: 30, groups: [{ id: 'mock_group', title: 'Test', items: [low] }] });
    }
    throw Error('unexpected route');
  };
  hooks.onRouteReady();
  await until(() => AppStorage.get('hasSyncedOnce') === true && AppStorage.get('dashboardStale') === false);
  expect(recoveryGets, 1, 'route ready auto-refreshes stale dashboard once');
  hooks.onNetChange(false);
  hooks.onNetChange(true);
  await new Promise<void>(r => setTimeout(r, 360));
  expect(recoveryGets, 1, 'fresh dashboard skips redundant recovery refresh');
  app.onDestroy();

  console.log('Controller regression assertions passed: ' + passed);
}
function notBusy(): boolean { return AppStorage.get('busyActionId') === ''; }
main().catch(err => { console.error(err); throw err; });
