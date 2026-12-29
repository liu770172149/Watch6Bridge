/**
 * Defensive JSON parsers and request builders for /watch/v1/* wire payloads.
 * Strictly ignores unknown optional fields and filters unknown types or high-risk cards.
 */

import {
  ActionResponseData,
  CardGroup,
  CardItem,
  DashboardData,
  ErrorEnvelope,
  FlashCard,
  FlashCardCategory,
  HealthData,
  ItemType,
  OperationData,
  OperationStatus,
  PairData,
  PendingOperation,
  RiskLevel,
  StoredCredential
} from './Models';
import { normalizeServerUrl } from './ServerUrl';
import { isUuidV4 } from './Uuid';

interface RawHealth {
  schemaVersion?: number;
  gatewayId?: string;
  serverTime?: string;
  ok?: boolean;
}

interface RawPair {
  role?: string;
  schemaVersion?: number;
  gatewayId?: string;
  serverTime?: string;
  deviceId?: string;
  deviceToken?: string;
  expiresAt?: number;
  revision?: number;
}

interface RawCard {
  id?: string;
  type?: string;
  title?: string;
  icon?: string;
  risk?: string;
  available?: boolean;
  state?: string;
  subtitle?: string;
  updatedAt?: string;
}

interface RawGroup {
  id?: string;
  title?: string;
  items?: RawCard[];
}

interface RawFlashCard {
  version?: string;
  id?: string;
  category?: string;
  title?: string;
  primaryCode?: string;
  detail?: string;
  source?: string;
  expiresAt?: number;
  updatedAt?: string;
}

interface RawDashboard {
  schemaVersion?: number;
  gatewayId?: string;
  serverTime?: string;
  revision?: number;
  staleAfterSec?: number;
  updatedAt?: string;
  groups?: RawGroup[];
  flashCards?: RawFlashCard[];
}

interface RawOperation {
  requestId?: string;
  actionId?: string;
  status?: string;
  code?: string;
  message?: string;
  createdAt?: number;
  updatedAt?: number;
}

interface RawActionEnvelope {
  schemaVersion?: number;
  gatewayId?: string;
  serverTime?: string;
  code?: string;
  operation?: RawOperation;
}

interface RawErrorEnvelope {
  code?: string;
  gatewayId?: string;
  revision?: number;
}

interface SwitchActionPayload {
  revision: number;
  expectedState: string;
  desiredState: string;
}

interface SimpleActionPayload {
  revision: number;
}

interface PairRequestPayload {
  pairCode: string;
  deviceId: string;
  deviceName: string;
}

const TOKEN_RE: RegExp = /^[A-Za-z0-9._~+%=\/-]+$/;

function parseAllowedType(value: string | undefined): ItemType | null {
  if (
    value === 'ha_switch' ||
    value === 'ha_scene' ||
    value === 'ha_state' ||
    value === 'metric_readonly' ||
    value === 'wol'
  ) {
    return value;
  }
  return null;
}

function parseAllowedRisk(value: string | undefined): RiskLevel | null {
  if (value === 'readonly' || value === 'low' || value === 'medium') {
    return value;
  }
  return null;
}

function parseOperationStatus(value: string | undefined): OperationStatus | null {
  if (value === 'pending' || value === 'succeeded' || value === 'failed' || value === 'unknown') {
    return value;
  }
  return null;
}

function isNonEmptyString(value: string | undefined): boolean {
  return typeof value === 'string' && value.length > 0;
}

export function parseHealthResponse(raw: string): HealthData {
  const obj: RawHealth = JSON.parse(raw) as RawHealth;
  if (obj === null || typeof obj !== 'object') {
    throw new Error('健康检查响应无效');
  }
  if (obj.schemaVersion !== 1 || !isNonEmptyString(obj.gatewayId) || obj.ok !== true) {
    throw new Error('网关协议版本或健康响应不匹配');
  }
  return {
    schemaVersion: 1,
    gatewayId: obj.gatewayId as string,
    serverTime: typeof obj.serverTime === 'string' ? obj.serverTime : '',
    ok: true
  };
}

export function parsePairResponse(raw: string): PairData {
  const obj: RawPair = JSON.parse(raw) as RawPair;
  if (obj === null || typeof obj !== 'object') {
    throw new Error('配对响应无效');
  }
  if (
    obj.schemaVersion !== 1 ||
    !isNonEmptyString(obj.gatewayId) ||
    (obj.role !== undefined && obj.role !== 'watch') ||
    !isNonEmptyString(obj.deviceId) ||
    !isNonEmptyString(obj.deviceToken) ||
    !TOKEN_RE.test(obj.deviceToken as string) ||
    typeof obj.revision !== 'number' ||
    !Number.isInteger(obj.revision) ||
    obj.revision < 1
  ) {
    throw new Error('配对响应字段缺失或无效');
  }
  const expiresAt: number = typeof obj.expiresAt === 'number' && Number.isFinite(obj.expiresAt) ? obj.expiresAt : 0;
  return {
    schemaVersion: 1,
    gatewayId: obj.gatewayId as string,
    serverTime: typeof obj.serverTime === 'string' ? obj.serverTime : '',
    deviceId: obj.deviceId as string,
    deviceToken: obj.deviceToken as string,
    expiresAt: expiresAt,
    revision: obj.revision
  };
}

export function parseDashboardResponse(raw: string): DashboardData {
  const obj: RawDashboard = JSON.parse(raw) as RawDashboard;
  if (obj === null || typeof obj !== 'object') {
    throw new Error('仪表盘响应无效');
  }
  if (
    obj.schemaVersion !== 1 ||
    !isNonEmptyString(obj.gatewayId) ||
    typeof obj.revision !== 'number' ||
    !Number.isInteger(obj.revision) ||
    obj.revision < 1
  ) {
    throw new Error('仪表盘协议字段无效');
  }
  const staleRaw: number = typeof obj.staleAfterSec === 'number' && Number.isFinite(obj.staleAfterSec)
    ? Math.floor(obj.staleAfterSec)
    : 30;
  const staleAfterSec: number = staleRaw >= 10 && staleRaw <= 300 ? staleRaw : 30;

  const groups: CardGroup[] = [];
  const rawGroups: RawGroup[] = Array.isArray(obj.groups) ? obj.groups : [];
  for (let i: number = 0; i < rawGroups.length; i++) {
    const rg: RawGroup = rawGroups[i];
    if (rg === null || typeof rg !== 'object' || !isNonEmptyString(rg.id)) {
      continue;
    }
    const items: CardItem[] = [];
    const rawItems: RawCard[] = Array.isArray(rg.items) ? rg.items : [];
    for (let j: number = 0; j < rawItems.length; j++) {
      const ri: RawCard = rawItems[j];
      if (ri === null || typeof ri !== 'object' || !isNonEmptyString(ri.id)) {
        continue;
      }
      const itemType: ItemType | null = parseAllowedType(ri.type);
      const risk: RiskLevel | null = parseAllowedRisk(ri.risk);
      if (itemType === null || risk === null) {
        continue;
      }
      // Enforce V1 safety boundary: readonly types cannot become clickable; wol/scene require medium.
      if ((itemType === 'ha_state' || itemType === 'metric_readonly') && risk !== 'readonly') {
        continue;
      }
      if ((itemType === 'wol' || itemType === 'ha_scene') && risk !== 'medium') {
        continue;
      }
      items.push({
        id: ri.id as string,
        type: itemType,
        title: typeof ri.title === 'string' && ri.title.length > 0 ? ri.title : (ri.id as string),
        icon: typeof ri.icon === 'string' ? ri.icon : 'sensor',
        risk: risk,
        available: ri.available === true,
        state: typeof ri.state === 'string' ? ri.state : 'unavailable',
        subtitle: typeof ri.subtitle === 'string' ? ri.subtitle : '',
        updatedAt: typeof ri.updatedAt === 'string' ? ri.updatedAt : ''
      });
    }
    if (items.length > 0) {
      groups.push({
        id: rg.id as string,
        title: typeof rg.title === 'string' && rg.title.length > 0 ? rg.title : (rg.id as string),
        items: items
      });
    }
  }

  const flashCards: FlashCard[] = readFlashCards(obj);

  return {
    schemaVersion: 1,
    gatewayId: obj.gatewayId as string,
    serverTime: typeof obj.serverTime === 'string' ? obj.serverTime : '',
    revision: obj.revision,
    staleAfterSec: staleAfterSec,
    updatedAt: typeof obj.updatedAt === 'string' ? obj.updatedAt : '',
    groups: groups,
    flashCards: flashCards
  };
}

function parseOperationObject(rawOp: RawOperation | undefined): OperationData {
  if (rawOp === null || rawOp === undefined || typeof rawOp !== 'object') {
    throw new Error('操作记录缺失');
  }
  const status: OperationStatus | null = parseOperationStatus(rawOp.status);
  if (status === null || !isNonEmptyString(rawOp.requestId) || !isNonEmptyString(rawOp.actionId)) {
    throw new Error('操作记录字段无效');
  }
  return {
    requestId: rawOp.requestId as string,
    actionId: rawOp.actionId as string,
    status: status,
    code: typeof rawOp.code === 'string' ? rawOp.code : '',
    message: typeof rawOp.message === 'string' ? rawOp.message : '',
    createdAt: typeof rawOp.createdAt === 'number' && Number.isFinite(rawOp.createdAt) ? rawOp.createdAt : 0,
    updatedAt: typeof rawOp.updatedAt === 'number' && Number.isFinite(rawOp.updatedAt) ? rawOp.updatedAt : 0
  };
}

export function parseActionResponse(raw: string): ActionResponseData {
  const obj: RawActionEnvelope = JSON.parse(raw) as RawActionEnvelope;
  if (obj === null || typeof obj !== 'object' || obj.schemaVersion !== 1 || !isNonEmptyString(obj.gatewayId)) {
    throw new Error('动作响应格式无效');
  }
  const op: OperationData = parseOperationObject(obj.operation);
  return {
    schemaVersion: 1,
    gatewayId: obj.gatewayId as string,
    serverTime: typeof obj.serverTime === 'string' ? obj.serverTime : '',
    code: typeof obj.code === 'string' ? obj.code : op.code,
    operation: op
  };
}

export function parseOperationEnvelope(raw: string): ActionResponseData {
  return parseActionResponse(raw);
}

export function parseErrorEnvelope(raw: string): ErrorEnvelope {
  try {
    const obj: RawErrorEnvelope = JSON.parse(raw) as RawErrorEnvelope;
    if (obj !== null && typeof obj === 'object') {
      return {
        code: typeof obj.code === 'string' ? obj.code : '',
        gatewayId: typeof obj.gatewayId === 'string' ? obj.gatewayId : '',
        revision: typeof obj.revision === 'number' && Number.isInteger(obj.revision) ? obj.revision : 0
      };
    }
  } catch (_) {
    // Non-JSON error body from proxy or network layer.
  }
  return { code: '', gatewayId: '', revision: 0 };
}

export function buildPairRequestBody(pairCode: string, deviceId: string, deviceName: string): string {
  const cleanCode: string = pairCode.trim();
  if (!/^[0-9]{6}$/.test(cleanCode)) {
    throw new Error('请输入 6 位数字配对码');
  }
  if (!isUuidV4(deviceId)) {
    throw new Error('设备标识无效');
  }
  const cleanName: string = deviceName.trim();
  if (cleanName.length === 0 || cleanName.length > 32) {
    throw new Error('设备名称无效');
  }
  const payload: PairRequestPayload = {
    pairCode: cleanCode,
    deviceId: deviceId,
    deviceName: cleanName
  };
  return JSON.stringify(payload);
}

export function buildActionRequestBody(item: CardItem, revision: number): string {
  if (!Number.isInteger(revision) || revision < 1) {
    throw new Error('配置版本无效，请先刷新');
  }
  if (item.risk === 'readonly' || item.type === 'ha_state' || item.type === 'metric_readonly') {
    throw new Error('只读项不支持执行动作');
  }
  if (item.type === 'ha_switch') {
    if (item.state !== 'on' && item.state !== 'off') {
      throw new Error('开关状态未知，请先刷新');
    }
    const desired: string = item.state === 'on' ? 'off' : 'on';
    const payload: SwitchActionPayload = {
      revision: revision,
      expectedState: item.state,
      desiredState: desired
    };
    return JSON.stringify(payload);
  }
  const payload: SimpleActionPayload = {
    revision: revision
  };
  return JSON.stringify(payload);
}

export function decodeStoredCredential(raw: string, expectedServerUrl?: string): StoredCredential | null {
  try {
    const val: StoredCredential = JSON.parse(raw) as StoredCredential;
    if (val === null || typeof val !== 'object') {
      return null;
    }
    if (
      typeof val.serverUrl !== 'string' ||
      typeof val.gatewayId !== 'string' ||
      typeof val.deviceId !== 'string' ||
      typeof val.deviceToken !== 'string'
    ) {
      return null;
    }
    const normalized: string = normalizeServerUrl(val.serverUrl);
    if (expectedServerUrl !== undefined && expectedServerUrl.length > 0) {
      if (normalized !== normalizeServerUrl(expectedServerUrl)) {
        return null;
      }
    }
    if (
      val.gatewayId.length === 0 ||
      val.deviceId.length === 0 ||
      val.deviceToken.length === 0 ||
      !TOKEN_RE.test(val.deviceToken)
    ) {
      return null;
    }
    const expiresAt: number = typeof val.expiresAt === 'number' && Number.isFinite(val.expiresAt) ? val.expiresAt : 0;
    return {
      serverUrl: normalized,
      gatewayId: val.gatewayId,
      deviceId: val.deviceId,
      deviceToken: val.deviceToken,
      expiresAt: expiresAt
    };
  } catch (_) {
    return null;
  }
}

export function decodePendingOperation(raw: string): PendingOperation | null {
  try {
    const val: PendingOperation = JSON.parse(raw) as PendingOperation;
    if (val === null || typeof val !== 'object') {
      return null;
    }
    if (
      typeof val.requestId !== 'string' ||
      !isUuidV4(val.requestId) ||
      typeof val.actionId !== 'string' ||
      val.actionId.length === 0 ||
      typeof val.serverUrl !== 'string' ||
      typeof val.gatewayId !== 'string' ||
      val.gatewayId.length === 0 ||
      typeof val.createdAtMs !== 'number' ||
      !Number.isFinite(val.createdAtMs)
    ) {
      return null;
    }
    const normalized: string = normalizeServerUrl(val.serverUrl);
    return {
      requestId: val.requestId,
      actionId: val.actionId,
      serverUrl: normalized,
      gatewayId: val.gatewayId,
      createdAtMs: val.createdAtMs
    };
  } catch (_) {
    return null;
  }
}

export function parseFlashResponse(raw: string, gatewayId: string): FlashCard[] {
  const obj: RawDashboard = JSON.parse(raw) as RawDashboard;
  if (obj === null || obj.schemaVersion !== 1 || obj.gatewayId !== gatewayId || !Array.isArray(obj.flashCards)) {
    throw new Error('闪卡响应无效');
  }
  const cards: FlashCard[] = readFlashCards(obj);
  if (cards.length !== obj.flashCards.length) { throw new Error('闪卡数据不完整'); }
  return cards;
}

function readFlashCards(obj: RawDashboard): FlashCard[] {
  const flashCards: FlashCard[] = [];
  const rawFlash: RawFlashCard[] = Array.isArray(obj.flashCards) ? obj.flashCards : [];
  for (let k: number = 0; k < rawFlash.length; k++) {
    const rf: RawFlashCard = rawFlash[k];
    if (rf === null || typeof rf !== 'object' || !isNonEmptyString(rf.id) || !isNonEmptyString(rf.title) || !isNonEmptyString(rf.primaryCode)) {
      continue;
    }
    const cat: FlashCardCategory | null =
      rf.category === 'parcel' ||
      rf.category === 'train' ||
      rf.category === 'movie' ||
      rf.category === 'hospital' ||
      rf.category === 'note'
        ? rf.category
        : null;
    if (cat === null) {
      continue;
    }
    flashCards.push({
      version: typeof rf.version === 'string' ? rf.version : '',
      id: rf.id as string,
      category: cat,
      title: rf.title as string,
      primaryCode: rf.primaryCode as string,
      detail: typeof rf.detail === 'string' ? rf.detail : '',
      source: typeof rf.source === 'string' ? rf.source : '',
      expiresAt: typeof rf.expiresAt === 'number' && Number.isFinite(rf.expiresAt) ? rf.expiresAt : 0,
      updatedAt: typeof rf.updatedAt === 'string' ? rf.updatedAt : ''
    });
  }
  return flashCards;
}
