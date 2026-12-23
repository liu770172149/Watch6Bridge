/**
 * Portable client state machine rules:
 * - Stale detection (>= staleAfterSec * 1000)
 * - Generation guard for async cancellation
 * - Bounded GET /operations/{requestId} recovery (max 3 polls, 0 POST retries)
 * - Safe 401 credential clearing & 409 auto-refresh triggers
 */

import {
  ActionResponseData,
  ApiErrorInfo,
  CardActionDecision,
  CardItem,
  ErrorScene,
  PollResult,
  StoredCredential
} from './Models';

export const MAX_OP_POLLS: number = 3;
export const OP_POLL_INTERVAL_MS: number = 1500;
export const HOLD_DURATION_MS: number = 800;
export const HOLD_SLIDE_CANCEL_VP: number = 20;

export class GenerationGuard {
  private gen: number = 0;

  current(): number {
    return this.gen;
  }

  bump(): number {
    this.gen += 1;
    return this.gen;
  }

  isCurrent(token: number): boolean {
    return token === this.gen;
  }
}

export function isDashboardStale(fetchedAtMs: number, staleAfterSec: number, nowMs: number): boolean {
  if (fetchedAtMs <= 0) {
    return true;
  }
  const thresholdSec: number = staleAfterSec >= 10 && staleAfterSec <= 300 ? staleAfterSec : 30;
  return nowMs - fetchedAtMs >= thresholdSec * 1000;
}

export function decideCardTap(item: CardItem, isStale: boolean, isBusy: boolean): CardActionDecision {
  if (isBusy || item.risk === 'readonly' || item.type === 'ha_state' || item.type === 'metric_readonly') {
    return 'ignore';
  }
  if (!item.available) {
    return 'refresh_first';
  }
  if (item.risk === 'medium') {
    return 'require_hold';
  }
  if (isStale) {
    return 'refresh_first';
  }
  if (item.type === 'ha_switch' && item.state !== 'on' && item.state !== 'off') {
    return 'refresh_first';
  }
  return 'dispatch_low';
}

export function shouldClearCredentialOnError(err: ApiErrorInfo, cred: StoredCredential | null): boolean {
  if (cred === null || err.networkError) {
    return false;
  }
  if (err.httpStatus !== 401) {
    return false;
  }
  if (err.code !== 'unauthorized') {
    return false;
  }
  return err.gatewayId.length > 0 && err.gatewayId === cred.gatewayId;
}

export function shouldAutoRefreshOnError(err: ApiErrorInfo): boolean {
  if (err.networkError) {
    return false;
  }
  return err.httpStatus === 409 && (
    err.code === 'revision_mismatch' ||
    err.code === 'state_mismatch' ||
    err.code === 'target_busy'
  );
}

export async function pollOperationWithRecovery(
  fetchOperation: () => Promise<ActionResponseData>,
  sleepFn: (ms: number) => Promise<void>,
  isCancelled: () => boolean,
  maxPolls: number = MAX_OP_POLLS,
  intervalMs: number = OP_POLL_INTERVAL_MS
): Promise<PollResult> {
  let attempts: number = 0;
  for (let i: number = 0; i < maxPolls; i++) {
    if (isCancelled()) {
      return {
        settled: false,
        cancelled: true,
        status: 'pending',
        code: 'cancelled',
        message: '',
        attempts: attempts
      };
    }
    if (i > 0) {
      await sleepFn(intervalMs);
      if (isCancelled()) {
        return {
          settled: false,
          cancelled: true,
          status: 'pending',
          code: 'cancelled',
          message: '',
          attempts: attempts
        };
      }
    }
    attempts += 1;
    try {
      const resp: ActionResponseData = await fetchOperation();
      if (isCancelled()) {
        return {
          settled: false,
          cancelled: true,
          status: 'pending',
          code: 'cancelled',
          message: '',
          attempts: attempts
        };
      }
      const st = resp.operation.status;
      if (st === 'succeeded' || st === 'failed' || st === 'unknown') {
        return {
          settled: true,
          cancelled: false,
          status: st,
          code: resp.operation.code,
          message: resp.operation.message,
          attempts: attempts
        };
      }
    } catch (error) {
      if (isCancelled()) {
        return {
          settled: false,
          cancelled: true,
          status: 'pending',
          code: 'cancelled',
          message: '',
          attempts: attempts
        };
      }
      const apiErr: ApiErrorInfo | null = error as ApiErrorInfo;
      if (apiErr !== null && typeof apiErr === 'object' && apiErr.httpStatus === 404) {
        return {
          settled: true,
          cancelled: false,
          status: 'unknown',
          code: 'not_found',
          message: '操作状态已过期，请刷新核对',
          attempts: attempts
        };
      }
      if (apiErr !== null && typeof apiErr === 'object' && apiErr.httpStatus === 401) {
        if (error instanceof Error) {
          throw error;
        }
        throw new Error('unauthorized');
      }
      // Transient network/5xx error: continue bounded polling, never re-POST.
    }
  }
  return {
    settled: true,
    cancelled: false,
    status: 'unknown',
    code: 'poll_timeout',
    message: '结果未确认，请刷新核对',
    attempts: attempts
  };
}

export function mapUserErrorMessage(err: ApiErrorInfo, scene: ErrorScene): string {
  if (err.networkError) {
    if (scene === 'health' || scene === 'pair') {
      return '连接失败，请检查 HTTPS 域名、端口、证书与网络';
    }
    if (scene === 'action') {
      return '网络中断，正在核对结果，请勿重复操作';
    }
    if (scene === 'unpair') {
      return '网关暂不可达，可仅清除本机凭据';
    }
    return '网络不可达，请检查连接后重试';
  }
  if (err.httpStatus === 401) {
    return '设备授权已失效，请重新配对';
  }
  if (err.httpStatus === 403) {
    if (err.code === 'pair_invalid_or_locked') {
      return '配对码错误、已过期或已锁定（5次失败锁定）';
    }
    if (err.code === 'proxy_required') {
      return '网关拒绝直连，请核对反代地址';
    }
    return '无操作权限，请在飞牛网关重新授权';
  }
  if (err.httpStatus === 409) {
    if (err.code === 'revision_mismatch') {
      return '网关配置已更新，已自动刷新';
    }
    if (err.code === 'state_mismatch') {
      return '设备状态已变化，已自动刷新';
    }
    if (err.code === 'target_busy') {
      return '该设备正在执行中，请稍候';
    }
    return '请求冲突，已自动刷新';
  }
  if (err.httpStatus === 429) {
    return '请求过于频繁，请稍后再试';
  }
  if (err.httpStatus === 502 || err.httpStatus === 503 || err.httpStatus === 504) {
    if (err.code === 'upstream_auth_error') {
      return '网关连接 HA 鉴权失败，请检查飞牛配置';
    }
    return '上游服务暂不可用，请稍后重试';
  }
  if (err.message.length > 0) {
    return err.message;
  }
  return `请求失败 (${err.httpStatus})`;
}

export function formatCardStateBadge(item: CardItem): string {
  if (!item.available) {
    return '不可用';
  }
  if (item.type === 'ha_switch') {
    if (item.state === 'on') {
      return '已开';
    }
    if (item.state === 'off') {
      return '已关';
    }
    return '未知';
  }
  if (item.type === 'ha_scene') {
    return '长按触发';
  }
  if (item.type === 'wol') {
    if (item.state === 'reachable') {
      return '在线';
    }
    return '长按唤醒';
  }
  if (item.state === 'on') {
    return '开启';
  }
  if (item.state === 'off') {
    return '关闭';
  }
  if (item.state === 'unavailable') {
    return '不可用';
  }
  if (item.state.length > 0) {
    return item.state;
  }
  return '正常';
}
