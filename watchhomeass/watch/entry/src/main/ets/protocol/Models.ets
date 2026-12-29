/**
 * Portable data models aligned with watchhomeass M1 gateway (/watch/v1/*).
 */

export type ItemType = 'ha_switch' | 'ha_scene' | 'ha_state' | 'metric_readonly' | 'wol';
export type RiskLevel = 'readonly' | 'low' | 'medium';
export type OperationStatus = 'pending' | 'succeeded' | 'failed' | 'unknown';
export type CardActionDecision = 'ignore' | 'refresh_first' | 'dispatch_low' | 'require_hold';
export type ErrorScene = 'health' | 'pair' | 'dashboard' | 'action' | 'unpair';
export type FlashCardCategory = 'parcel' | 'train' | 'movie' | 'hospital' | 'note';

export interface FlashCard {
  version?: string;
  id: string;
  category: FlashCardCategory;
  title: string;
  primaryCode: string;
  detail: string;
  source: string;
  expiresAt: number;
  updatedAt: string;
}

export interface StoredCredential {
  serverUrl: string;
  gatewayId: string;
  deviceId: string;
  deviceToken: string;
  expiresAt: number;
}

export interface PendingOperation {
  requestId: string;
  actionId: string;
  serverUrl: string;
  gatewayId: string;
  createdAtMs: number;
}

export interface HealthData {
  schemaVersion: number;
  gatewayId: string;
  serverTime: string;
  ok: boolean;
}

export interface PairData {
  schemaVersion: number;
  gatewayId: string;
  serverTime: string;
  deviceId: string;
  deviceToken: string;
  expiresAt: number;
  revision: number;
}

export interface CardItem {
  id: string;
  type: ItemType;
  title: string;
  icon: string;
  risk: RiskLevel;
  available: boolean;
  state: string;
  subtitle: string;
  updatedAt: string;
}

export interface CardGroup {
  id: string;
  title: string;
  items: CardItem[];
}

export interface DashboardData {
  schemaVersion: number;
  gatewayId: string;
  serverTime: string;
  revision: number;
  staleAfterSec: number;
  updatedAt: string;
  groups: CardGroup[];
  flashCards?: FlashCard[];
}

export interface OperationData {
  requestId: string;
  actionId: string;
  status: OperationStatus;
  code: string;
  message: string;
  createdAt: number;
  updatedAt: number;
}

export interface ActionResponseData {
  schemaVersion: number;
  gatewayId: string;
  serverTime: string;
  code: string;
  operation: OperationData;
}

export interface ErrorEnvelope {
  code: string;
  gatewayId: string;
  revision: number;
}

export interface ApiErrorInfo {
  httpStatus: number;
  code: string;
  gatewayId: string;
  networkError: boolean;
  message: string;
}

export interface PollResult {
  settled: boolean;
  cancelled: boolean;
  status: OperationStatus;
  code: string;
  message: string;
  attempts: number;
}
