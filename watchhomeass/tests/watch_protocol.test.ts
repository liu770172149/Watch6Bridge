import { maskServerUrl, normalizeServerUrl } from './protocol/ServerUrl';
import { formatUuidV4FromBytes, isUuidV4 } from './protocol/Uuid';
import {
  buildActionRequestBody,
  buildPairRequestBody,
  decodePendingOperation,
  decodeStoredCredential,
  parseActionResponse,
  parseDashboardResponse,
  parseErrorEnvelope,
  parseHealthResponse,
  parsePairResponse
} from './protocol/Parser';
import {
  GenerationGuard,
  decideCardTap,
  formatCardStateBadge,
  isDashboardStale,
  mapUserErrorMessage,
  pollOperationWithRecovery,
  shouldAutoRefreshOnError,
  shouldClearCredentialOnError
} from './protocol/StateMachine';
import { ActionResponseData, ApiErrorInfo, CardItem, StoredCredential } from './protocol/Models';

let passed: number = 0;

function equal(actual: unknown, expected: unknown, label: string = ''): void {
  if (actual !== expected) {
    throw new Error(`Assertion failed (${label}): expected=${JSON.stringify(expected)} actual=${JSON.stringify(actual)}`);
  }
  passed += 1;
}

function deepEqual(actual: unknown, expected: unknown, label: string = ''): void {
  const a = JSON.stringify(actual);
  const b = JSON.stringify(expected);
  if (a !== b) {
    throw new Error(`Deep assertion failed (${label}): expected=${b} actual=${a}`);
  }
  passed += 1;
}

function ok(cond: boolean, label: string = ''): void {
  if (!cond) {
    throw new Error(`Expected truthy (${label})`);
  }
  passed += 1;
}

function rejects(fn: () => unknown, label: string = ''): void {
  try {
    fn();
  } catch (_) {
    passed += 1;
    return;
  }
  throw new Error(`Expected throw (${label})`);
}

function testServerUrl(): void {
  equal(normalizeServerUrl('https://Watch.Example.COM'), 'https://watch.example.com', 'lowercase host');
  equal(normalizeServerUrl('  https://gateway.example.invalid:8443  '), 'https://gateway.example.invalid:8443', 'custom port');
  equal(normalizeServerUrl('https://[2001:DB8::1]:8443'), 'https://[2001:db8::1]:8443', 'ipv6 port');
  equal(normalizeServerUrl('https://[2001:db8::1]'), 'https://[2001:db8::1]', 'ipv6 no port');
  equal(maskServerUrl('https://gateway.example.invalid:8443'), 'gateway.example.invalid:8443', 'mask');

  equal(normalizeServerUrl('https://[::1]'), 'https://[::1]', 'loopback');
  const rejected: string[] = [
    'https://[1:2]', 'https://[1:2:3:4:5:6:7:8::]', 'https://[:1::2]', 'https://[1::2:]',
    '',
    'http://gateway.example.invalid:8765',
    'https://user:pass@gateway.example.invalid',
    'https://gateway.example.invalid/watch/v1',
    'https://gateway.example.invalid/',
    'https://gateway.example.invalid?a=1',
    'https://gateway.example.invalid#frag',
    'https://gateway.example.invalid:0',
    'https://gateway.example.invalid:65536',
    'https://gateway.example.invalid:08443',
    'https://bad host.example.invalid',
    'https://gateway.example.invalid\n',
    'https://[2001:db8:::1]:8443',
    'https://[2001:db8::1',
    'https://-bad.example.invalid',
    'https://a..b.example.invalid'
  ];
  for (const bad of rejected) {
    rejects(() => normalizeServerUrl(bad), bad);
  }
}

function testUuid(): void {
  const bytes = new Uint8Array([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]);
  const id = formatUuidV4FromBytes(bytes);
  equal(isUuidV4(id), true, 'valid v4');
  equal(id, '00010203-0405-4607-8809-0a0b0c0d0e0f', 'deterministic v4');
  equal(isUuidV4('00010203-0405-4607-8809-0A0B0C0D0E0F'), false, 'uppercase rejected');
  equal(isUuidV4('00010203-0405-1607-8809-0a0b0c0d0e0f'), false, 'v1 rejected');
  equal(isUuidV4('not-a-uuid'), false, 'bad format');
  rejects(() => formatUuidV4FromBytes(new Uint8Array(15)), 'short bytes');
}

function testParsersAndBuilders(): void {
  const health = parseHealthResponse(JSON.stringify({
    schemaVersion: 1,
    gatewayId: 'gw-test-0001',
    serverTime: '2026-12-23T02:00:00Z',
    ok: true,
    extraFieldIgnored: 42
  }));
  equal(health.gatewayId, 'gw-test-0001', 'health gw');
  equal(health.ok, true, 'health ok');
  rejects(() => parseHealthResponse(JSON.stringify({ schemaVersion: 2, gatewayId: 'gw', ok: true })), 'bad schema');

  const pair = parsePairResponse(JSON.stringify({
    schemaVersion: 1,
    gatewayId: 'gw-test-0001',
    serverTime: '2026-12-23T02:00:00Z',
    deviceId: 'dev-server-001',
    deviceToken: 'tok_ABC-123.xyz',
    expiresAt: 1800000000,
    revision: 3
  }));
  equal(pair.deviceId, 'dev-server-001', 'pair deviceId');
  equal(pair.revision, 3, 'pair rev');
  rejects(() => parsePairResponse(JSON.stringify({ ...pair, role: 'phone' })), 'wrong role');
  equal(parsePairResponse(JSON.stringify({ ...pair, role: 'watch' })).revision, 3, 'watch role');

  const pairBody = JSON.parse(buildPairRequestBody('123456', '00010203-0405-4607-8809-0a0b0c0d0e0f', 'WATCH 6')) as Record<string, string>;
  equal(pairBody['pairCode'], '123456', 'pairCode');
  equal(pairBody['deviceName'], 'WATCH 6', 'deviceName');
  rejects(() => buildPairRequestBody('12345', '00010203-0405-4607-8809-0a0b0c0d0e0f', 'WATCH 6'), 'short code');

  const dash = parseDashboardResponse(JSON.stringify({
    schemaVersion: 1,
    gatewayId: 'gw-test-0001',
    serverTime: '2026-12-23T02:00:00Z',
    revision: 7,
    staleAfterSec: 30,
    updatedAt: '2026-12-23T02:00:00Z',
    unknownTopField: 'ok',
    groups: [
      {
        id: 'home',
        title: '常用家居',
        items: [
          {
            id: 'study_light',
            type: 'ha_switch',
            title: '书房灯',
            icon: 'light',
            risk: 'low',
            available: true,
            state: 'off',
            subtitle: '',
            updatedAt: '2026-12-23T02:00:00Z',
            extraProp: true
          },
          {
            id: 'door_lock',
            type: 'ha_switch',
            title: '门锁',
            risk: 'high',
            available: true,
            state: 'off'
          },
          {
            id: 'docker_ctl',
            type: 'docker_restart',
            title: '非法类型',
            risk: 'medium',
            available: true,
            state: 'running'
          },
          {
            id: 'wol_bad_risk',
            type: 'wol',
            title: '低风险唤醒应被过滤',
            risk: 'low',
            available: true,
            state: 'unknown'
          },
          {
            id: 'wol_pc',
            type: 'wol',
            title: '唤醒电脑',
            icon: 'power',
            risk: 'medium',
            available: true,
            state: 'unknown'
          }
        ]
      },
      {
        id: 'filtered_out_group',
        title: '空分组',
        items: [
          { id: 'bad', type: 'unknown', title: '未知', risk: 'high', available: true, state: 'on' }
        ]
      }
    ]
  }));
  equal(dash.groups.length, 1, 'filtered groups');
  equal(dash.groups[0].items.length, 2, 'filtered items');
  equal(dash.groups[0].items[0].id, 'study_light', 'first item');
  equal(dash.groups[0].items[1].id, 'wol_pc', 'second item');
  equal((dash.flashCards ?? []).length, 0, 'legacy dashboard without flashCards defaults to empty');

  const dashWithFlash = parseDashboardResponse(JSON.stringify({
    schemaVersion: 1,
    gatewayId: 'gw-test-0001',
    serverTime: '2026-12-23T02:00:00Z',
    revision: 8,
    staleAfterSec: 30,
    groups: [],
    flashCards: [
      {
        id: '00010203-0405-4607-8809-0a0b0c0d0e0f',
        category: 'parcel',
        title: '菜鸟驿站',
        primaryCode: '12-3-4567',
        detail: '快递取件码',
        source: 'phone_auto',
        expiresAt: 1800000000,
        updatedAt: '2026-12-23T02:00:00Z'
      },
      {
        id: '00010203-0405-4607-8809-0a0b0c0d0e10',
        category: 'train',
        title: 'G1234 上海虹桥→杭州东',
        primaryCode: '05车08F',
        detail: '12-30 14:20开 · 检票口A3',
        source: 'mail_163',
        expiresAt: 1800003600
      },
      {
        id: 'bad-cat',
        category: 'bank_otp',
        title: '非法分类',
        primaryCode: '123456'
      },
      {
        id: 'missing-code',
        category: 'note',
        title: '缺少主码',
        primaryCode: ''
      }
    ]
  }));
  const parsedFlash = dashWithFlash.flashCards ?? [];
  equal(parsedFlash.length, 2, 'valid flashCards preserved and invalid filtered');
  equal(parsedFlash[0].category, 'parcel', 'flashCard parcel category');
  equal(parsedFlash[0].primaryCode, '12-3-4567', 'flashCard parcel primaryCode');
  equal(parsedFlash[1].category, 'train', 'flashCard train category');
  equal(parsedFlash[1].detail, '12-30 14:20开 · 检票口A3', 'flashCard train detail');

  const swBody = JSON.parse(buildActionRequestBody(dash.groups[0].items[0], 7)) as Record<string, unknown>;
  deepEqual(swBody, { revision: 7, expectedState: 'off', desiredState: 'on' }, 'switch body');

  const wolBody = JSON.parse(buildActionRequestBody(dash.groups[0].items[1], 7)) as Record<string, unknown>;
  deepEqual(wolBody, { revision: 7 }, 'wol body');
  equal('expectedState' in wolBody, false, 'wol no expectedState');
  equal('desiredState' in wolBody, false, 'wol no desiredState');

  const readonlyCard: CardItem = {
    id: 'cpu',
    type: 'metric_readonly',
    title: 'CPU',
    icon: 'cpu',
    risk: 'readonly',
    available: true,
    state: '12%',
    subtitle: '',
    updatedAt: ''
  };
  rejects(() => buildActionRequestBody(readonlyCard, 7), 'readonly rejected');

  const credRaw = JSON.stringify({
    serverUrl: 'https://gateway.example.invalid:8443',
    gatewayId: 'gw-test-0001',
    deviceId: 'dev-1',
    deviceToken: 'tok-valid-123',
    expiresAt: 1800000000
  });
  ok(decodeStoredCredential(credRaw, 'https://GATEWAY.EXAMPLE.INVALID:8443') !== null, 'cred match');
  equal(decodeStoredCredential(credRaw, 'https://other.example.invalid:8443'), null, 'cred isolate');

  const pendingRaw = JSON.stringify({
    requestId: '00010203-0405-4607-8809-0a0b0c0d0e0f',
    actionId: 'study_light',
    serverUrl: 'https://gateway.example.invalid:8443',
    gatewayId: 'gw-test-0001',
    createdAtMs: 1700000000000
  });
  ok(decodePendingOperation(pendingRaw) !== null, 'valid pending');
  equal(decodePendingOperation('{"requestId":"bad"}'), null, 'invalid pending');

  const env = parseErrorEnvelope(JSON.stringify({ code: 'state_mismatch', gatewayId: 'gw-test-0001', revision: 8 }));
  equal(env.code, 'state_mismatch', 'env code');
  equal(env.gatewayId, 'gw-test-0001', 'env gw');
  equal(env.revision, 8, 'env rev');
  equal(parseErrorEnvelope('<html>502 Bad Gateway</html>').code, '', 'non-json env');
}

function testStateMachineSync(): void {
  equal(isDashboardStale(1000, 30, 30999), false, 'fresh');
  equal(isDashboardStale(1000, 30, 31000), true, 'stale exact');
  equal(isDashboardStale(0, 30, 1000), true, 'never fetched');

  const sw: CardItem = {
    id: 'sw1', type: 'ha_switch', title: '开关', icon: 'switch',
    risk: 'low', available: true, state: 'off', subtitle: '', updatedAt: ''
  };
  const med: CardItem = {
    id: 'wol1', type: 'wol', title: '电脑', icon: 'power',
    risk: 'medium', available: true, state: 'unknown', subtitle: '', updatedAt: ''
  };
  const ro: CardItem = {
    id: 'm1', type: 'metric_readonly', title: 'CPU', icon: 'cpu',
    risk: 'readonly', available: true, state: '15%', subtitle: '', updatedAt: ''
  };
  const unavail: CardItem = {
    id: 'sw2', type: 'ha_switch', title: '离线开关', icon: 'switch',
    risk: 'low', available: false, state: 'unavailable', subtitle: '', updatedAt: ''
  };

  equal(decideCardTap(sw, false, false), 'dispatch_low', 'low fresh');
  equal(decideCardTap(sw, true, false), 'refresh_first', 'low stale');
  equal(decideCardTap(sw, false, true), 'ignore', 'busy');
  equal(decideCardTap(med, false, false), 'require_hold', 'medium hold');
  equal(decideCardTap(med, true, false), 'refresh_first', 'medium stale');
  equal(isDashboardStale(1000, 30, 999), true, 'clock rollback stale');
  equal(decideCardTap(ro, false, false), 'ignore', 'readonly');
  equal(decideCardTap(unavail, false, false), 'refresh_first', 'unavailable');

  equal(formatCardStateBadge(sw), '已关', 'badge off');
  equal(formatCardStateBadge(med), '长按唤醒', 'badge wol');
  equal(formatCardStateBadge(unavail), '不可用', 'badge unavail');

  const guard = new GenerationGuard();
  const g1 = guard.bump();
  equal(guard.isCurrent(g1), true, 'gen current');
  const g2 = guard.bump();
  equal(guard.isCurrent(g1), false, 'gen invalidated');
  equal(guard.isCurrent(g2), true, 'gen next');

  const cred: StoredCredential = {
    serverUrl: 'https://gateway.example.invalid:8443',
    gatewayId: 'gw-real-1',
    deviceId: 'dev-1',
    deviceToken: 'tok-1',
    expiresAt: 1800000000
  };
  const exact401: ApiErrorInfo = { httpStatus: 401, code: 'unauthorized', gatewayId: 'gw-real-1', networkError: false, message: '' };
  const wrongGw401: ApiErrorInfo = { httpStatus: 401, code: 'unauthorized', gatewayId: 'gw-other', networkError: false, message: '' };
  const proxy502: ApiErrorInfo = { httpStatus: 502, code: 'upstream_auth_error', gatewayId: 'gw-real-1', networkError: false, message: '' };
  const netErr: ApiErrorInfo = { httpStatus: 0, code: 'network_error', gatewayId: '', networkError: true, message: '' };
  const conflict409: ApiErrorInfo = { httpStatus: 409, code: 'state_mismatch', gatewayId: 'gw-real-1', networkError: false, message: '' };

  equal(shouldClearCredentialOnError(exact401, cred), true, '401 match clears');
  equal(shouldClearCredentialOnError(wrongGw401, cred), false, '401 wrong gw keeps');
  equal(shouldClearCredentialOnError(proxy502, cred), false, '502 keeps');
  equal(shouldClearCredentialOnError(netErr, cred), false, 'net err keeps');
  equal(shouldAutoRefreshOnError(conflict409), true, '409 auto refreshes');
  equal(shouldAutoRefreshOnError(proxy502), false, '502 no auto refresh');

  ok(mapUserErrorMessage(netErr, 'pair').indexOf('HTTPS') >= 0, 'pair net err msg');
  ok(mapUserErrorMessage({ httpStatus: 403, code: 'pair_invalid_or_locked', gatewayId: 'gw-real-1', networkError: false, message: '' }, 'pair').indexOf('锁定') >= 0, 'pair lock msg');
}

async function testOperationPolling(): Promise<void> {
  const mkOp = (status: 'pending' | 'succeeded' | 'failed' | 'unknown'): ActionResponseData => parseActionResponse(JSON.stringify({
    schemaVersion: 1,
    gatewayId: 'gw-real-1',
    serverTime: '2026-12-23T02:00:00Z',
    code: status === 'succeeded' ? 'confirmed' : status,
    operation: {
      requestId: '00010203-0405-4607-8809-0a0b0c0d0e0f',
      actionId: 'study_light',
      status: status,
      code: status === 'succeeded' ? 'confirmed' : status,
      message: status === 'succeeded' ? 'state confirmed' : '',
      createdAt: 1700000000,
      updatedAt: 1700000001
    }
  }));

  let calls1 = 0;
  const sleeps1: number[] = [];
  const res1 = await pollOperationWithRecovery(
    async () => {
      calls1 += 1;
      return calls1 < 2 ? mkOp('pending') : mkOp('succeeded');
    },
    async (ms: number) => { sleeps1.push(ms); },
    () => false,
    3,
    1500
  );
  equal(res1.settled, true, 'poll1 settled');
  equal(res1.status, 'succeeded', 'poll1 succeeded');
  equal(res1.attempts, 2, 'poll1 attempts');
  deepEqual(sleeps1, [1500], 'poll1 sleeps');

  let calls2 = 0;
  const res2 = await pollOperationWithRecovery(
    async () => {
      calls2 += 1;
      if (calls2 === 1) {
        throw { httpStatus: 0, code: 'network_error', gatewayId: '', networkError: true, message: 'timeout' };
      }
      return mkOp('pending');
    },
    async () => {},
    () => false,
    3,
    1500
  );
  equal(res2.settled, false, 'poll2 unresolved');
  equal(res2.status, 'unknown', 'poll2 unknown');
  equal(res2.attempts, 3, 'poll2 bounded 3');

  let calls3 = 0;
  let cancelled = false;
  const res3 = await pollOperationWithRecovery(
    async () => {
      calls3 += 1;
      cancelled = true;
      return mkOp('pending');
    },
    async () => {},
    () => cancelled,
    3,
    1500
  );
  equal(res3.cancelled, true, 'poll3 cancelled');
  equal(calls3, 1, 'poll3 stopped');

  let calls4 = 0;
  const res4 = await pollOperationWithRecovery(
    async () => {
      calls4 += 1;
      throw { httpStatus: 404, code: 'not_found', gatewayId: 'gw-real-1', networkError: false, message: '' };
    },
    async () => {},
    () => false,
    3,
    1500
  );
  equal(res4.status, 'unknown', 'poll4 404 unknown');
  equal(res4.settled, false, 'poll4 404 not terminal');
  equal(calls4, 3, 'poll4 bounded 3 attempts');
}

async function main(): Promise<void> {
  testServerUrl();
  testUuid();
  testParsersAndBuilders();
  testStateMachineSync();
  await testOperationPolling();
  if (passed < 50) {
    throw new Error(`Unexpected low assertion count: ${passed}`);
  }
}

main();
