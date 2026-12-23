import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  ActionResponseData,
  ApiErrorInfo,
  CardGroup,
  CardItem,
  DashboardData,
  ErrorScene,
  HealthData,
  PairData,
  PendingOperation,
  PollResult,
  StoredCredential
} from '../protocol/Models';
import { maskServerUrl, normalizeServerUrl } from '../protocol/ServerUrl';
import {
  GenerationGuard,
  MAX_OP_POLLS,
  OP_POLL_INTERVAL_MS,
  decideCardTap,
  isDashboardStale,
  mapUserErrorMessage,
  pollOperationWithRecovery,
  shouldAutoRefreshOnError,
  shouldClearCredentialOnError
} from '../protocol/StateMachine';
import { CtxHolder } from './CtxHolder';
import { generateUuidV4 } from './CryptoRandom';
import { CredentialStore } from './CredentialStore';
import { GatewayApiError, GatewayClient } from './GatewayClient';
import { Haptics } from './Haptics';
import { NetworkMonitor } from './NetworkMonitor';
import { PrefsStore } from './PrefsStore';

const TAG: string = 'WatchHomeAssCtrl';
const DEFAULT_DEVICE_NAME: string = 'WATCH 6';
const MAX_PENDING_RECOVERY_AGE_MS: number = 5 * 60 * 1000;

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

function formatLocalTime(ms: number): string {
  const d: Date = new Date(ms);
  return `${pad2(d.getHours())}:${pad2(d.getMinutes())}:${pad2(d.getSeconds())}`;
}

function toApiError(error: Object | null | undefined): ApiErrorInfo {
  if (error instanceof GatewayApiError) {
    return error;
  }
  if (error instanceof Error) {
    return {
      httpStatus: 0,
      code: 'client_error',
      gatewayId: '',
      networkError: false,
      message: error.message
    };
  }
  return {
    httpStatus: 0,
    code: 'unknown_error',
    gatewayId: '',
    networkError: true,
    message: '请求失败'
  };
}

export interface HealthCheckOutcome {
  ok: boolean;
  message: string;
  latencyMs: number;
}

export interface UnpairOutcome {
  ok: boolean;
  message: string;
  remoteUnreachable: boolean;
}

export class AppController {
  private client: GatewayClient = new GatewayClient();
  private netMonitor: NetworkMonitor = new NetworkMonitor();
  private guard: GenerationGuard = new GenerationGuard();
  private cred: StoredCredential | null = null;
  private fetchedAtMs: number = 0;
  private staleAfterSec: number = 30;
  private revision: number = 0;
  private staleTimer: number = -1;
  private bannerTimer: number = -1;
  private pollTimers: number[] = [];
  private initialized: boolean = false;
  private inForeground: boolean = true;

  private initAppStorageDefaults(): void {
    AppStorage.setOrCreate('stage', 'loading');
    AppStorage.setOrCreate('lastServerUrl', 'https://');
    AppStorage.setOrCreate('groups', [] as CardGroup[]);
    AppStorage.setOrCreate('revision', 0);
    AppStorage.setOrCreate('lastSyncText', '--:--:--');
    AppStorage.setOrCreate('lastLatencyMs', 0);
    AppStorage.setOrCreate('dashboardStale', true);
    AppStorage.setOrCreate('refreshing', false);
    AppStorage.setOrCreate('busyActionId', '');
    AppStorage.setOrCreate('busyStatusText', '');
    AppStorage.setOrCreate('bannerText', '');
    AppStorage.setOrCreate('bannerKind', 'info');
    AppStorage.setOrCreate('networkOnline', true);
    AppStorage.setOrCreate('maskedServer', '未配置');
    AppStorage.setOrCreate('gatewayShortId', '--');
    AppStorage.setOrCreate('cancelHoldTick', 0);
  }

  async bootstrap(): Promise<void> {
    if (this.initialized) {
      return;
    }
    this.initialized = true;
    this.initAppStorageDefaults();

    this.netMonitor.start((online: boolean): void => {
      AppStorage.setOrCreate('networkOnline', online);
    });

    const ctx = CtxHolder.ctx;
    let savedUrl: string = '';
    if (ctx !== null) {
      try {
        savedUrl = await PrefsStore.loadLastServerUrl(ctx);
      } catch (_) {
        savedUrl = '';
      }
    }
    AppStorage.setOrCreate('lastServerUrl', savedUrl.length > 0 ? savedUrl : 'https://');

    try {
      const loaded: StoredCredential | null = await CredentialStore.load(savedUrl.length > 0 ? savedUrl : undefined);
      if (loaded !== null) {
        this.applyCredential(loaded);
        AppStorage.setOrCreate('stage', 'dashboard');
        await this.recoverPendingIfAny();
        await this.refreshDashboard(false);
        return;
      }
    } catch (_) {
      hilog.warn(0x0001, TAG, 'credential load failed on startup');
    }

    AppStorage.setOrCreate('stage', 'pair');
  }

  private applyCredential(c: StoredCredential): void {
    this.cred = c;
    AppStorage.setOrCreate('lastServerUrl', c.serverUrl);
    AppStorage.setOrCreate('maskedServer', maskServerUrl(c.serverUrl));
    AppStorage.setOrCreate('gatewayShortId', c.gatewayId.length > 8 ? c.gatewayId.slice(0, 8) : c.gatewayId);
  }

  private clearLocalStateToPair(notice: string): void {
    this.guard.bump();
    this.cancelTimersAndHttp();
    this.cred = null;
    this.fetchedAtMs = 0;
    this.revision = 0;
    AppStorage.setOrCreate('groups', [] as CardGroup[]);
    AppStorage.setOrCreate('revision', 0);
    AppStorage.setOrCreate('lastSyncText', '--:--:--');
    AppStorage.setOrCreate('lastLatencyMs', 0);
    AppStorage.setOrCreate('dashboardStale', true);
    AppStorage.setOrCreate('refreshing', false);
    AppStorage.setOrCreate('busyActionId', '');
    AppStorage.setOrCreate('busyStatusText', '');
    AppStorage.setOrCreate('maskedServer', '未配置');
    AppStorage.setOrCreate('gatewayShortId', '--');
    AppStorage.setOrCreate('stage', 'pair');
    if (notice.length > 0) {
      this.showBanner(notice, 'warn', 6000);
    }
  }

  private cancelTimersAndHttp(): void {
    this.client.cancelAll();
    if (this.staleTimer >= 0) {
      clearTimeout(this.staleTimer);
      this.staleTimer = -1;
    }
    for (let i: number = 0; i < this.pollTimers.length; i++) {
      clearTimeout(this.pollTimers[i]);
    }
    this.pollTimers = [];
  }

  private scheduleStaleTimer(): void {
    if (this.staleTimer >= 0) {
      clearTimeout(this.staleTimer);
      this.staleTimer = -1;
    }
    if (!this.inForeground || this.fetchedAtMs <= 0) {
      return;
    }
    const delayMs: number = this.staleAfterSec * 1000;
    this.staleTimer = setTimeout((): void => {
      this.staleTimer = -1;
      if (isDashboardStale(this.fetchedAtMs, this.staleAfterSec, Date.now())) {
        AppStorage.setOrCreate('dashboardStale', true);
      }
    }, delayMs);
  }

  showBanner(text: string, kind: string = 'info', durationMs: number = 4000): void {
    if (this.bannerTimer >= 0) {
      clearTimeout(this.bannerTimer);
      this.bannerTimer = -1;
    }
    AppStorage.setOrCreate('bannerText', text);
    AppStorage.setOrCreate('bannerKind', kind);
    if (text.length > 0 && durationMs > 0) {
      this.bannerTimer = setTimeout((): void => {
        this.bannerTimer = -1;
        AppStorage.setOrCreate('bannerText', '');
      }, durationMs);
    }
  }

  private sleepCancellable(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void): void => {
      const id: number = setTimeout((): void => {
        const idx: number = this.pollTimers.indexOf(id);
        if (idx >= 0) {
          this.pollTimers.splice(idx, 1);
        }
        resolve();
      }, ms);
      this.pollTimers.push(id);
    });
  }

  onForeground(): void {
    this.inForeground = true;
    this.netMonitor.refreshState();
    const stage: string = AppStorage.get<string>('stage') ?? 'loading';
    if (stage === 'dashboard' && this.cred !== null) {
      this.recoverPendingIfAny().then((): void => {
        this.refreshDashboard(false);
      }).catch((): void => {});
    }
  }

  onBackground(): void {
    this.inForeground = false;
    this.guard.bump();
    this.cancelTimersAndHttp();
    AppStorage.setOrCreate('refreshing', false);
    AppStorage.setOrCreate('busyActionId', '');
    AppStorage.setOrCreate('busyStatusText', '');
    AppStorage.setOrCreate('cancelHoldTick', (AppStorage.get<number>('cancelHoldTick') ?? 0) + 1);
  }

  onDestroy(): void {
    this.onBackground();
    if (this.bannerTimer >= 0) {
      clearTimeout(this.bannerTimer);
      this.bannerTimer = -1;
    }
    this.netMonitor.stop();
  }

  openSettings(): void {
    this.guard.bump();
    this.cancelTimersAndHttp();
    AppStorage.setOrCreate('cancelHoldTick', (AppStorage.get<number>('cancelHoldTick') ?? 0) + 1);
    AppStorage.setOrCreate('stage', 'settings');
  }

  backToDashboard(): void {
    AppStorage.setOrCreate('stage', 'dashboard');
    if (this.cred !== null) {
      this.refreshDashboard(false);
    }
  }

  async testConnection(rawUrl: string): Promise<HealthCheckOutcome> {
    let normalized: string = '';
    try {
      normalized = normalizeServerUrl(rawUrl);
    } catch (error) {
      return { ok: false, message: error instanceof Error ? error.message : '地址格式无效', latencyMs: 0 };
    }
    const ctx = CtxHolder.ctx;
    if (ctx !== null) {
      PrefsStore.saveLastServerUrl(ctx, normalized).catch((): void => {});
    }
    AppStorage.setOrCreate('lastServerUrl', normalized);

    const token: number = this.guard.bump();
    const startMs: number = Date.now();
    try {
      const h: HealthData = await this.client.getHealth(normalized, (): boolean => this.guard.isCurrent(token));
      const latency: number = Date.now() - startMs;
      const shortGw: string = h.gatewayId.length > 8 ? h.gatewayId.slice(0, 8) : h.gatewayId;
      return { ok: true, message: `连接成功 (${latency}ms · #${shortGw})`, latencyMs: latency };
    } catch (error) {
      const apiErr: ApiErrorInfo = toApiError(error as Object);
      return { ok: false, message: mapUserErrorMessage(apiErr, 'health'), latencyMs: 0 };
    }
  }

  async pairWithGateway(rawUrl: string, pairCode: string): Promise<string> {
    let normalized: string = '';
    try {
      normalized = normalizeServerUrl(rawUrl);
    } catch (error) {
      return error instanceof Error ? error.message : '地址格式无效';
    }
    const cleanCode: string = pairCode.trim();
    if (!/^[0-9]{6}$/.test(cleanCode)) {
      return '请输入 6 位数字配对码';
    }

    const ctx = CtxHolder.ctx;
    let clientId: string = '';
    if (ctx !== null) {
      await PrefsStore.saveLastServerUrl(ctx, normalized);
      clientId = await PrefsStore.loadOrCreateClientDeviceId(ctx);
    } else {
      clientId = generateUuidV4();
    }
    AppStorage.setOrCreate('lastServerUrl', normalized);

    const token: number = this.guard.bump();
    try {
      const pairData: PairData = await this.client.pair(normalized, cleanCode, clientId, DEFAULT_DEVICE_NAME);
      if (!this.guard.isCurrent(token)) {
        return '';
      }
      const nextCred: StoredCredential = {
        serverUrl: normalized,
        gatewayId: pairData.gatewayId,
        deviceId: pairData.deviceId,
        deviceToken: pairData.deviceToken,
        expiresAt: pairData.expiresAt
      };
      await CredentialStore.save(nextCred);
      if (ctx !== null) {
        await PrefsStore.clearPendingOperation(ctx);
      }
      this.applyCredential(nextCred);
      this.revision = pairData.revision;
      AppStorage.setOrCreate('revision', pairData.revision);
      AppStorage.setOrCreate('stage', 'dashboard');
      this.showBanner('配对成功', 'success', 3000);
      Haptics.tapConfirm();
      await this.refreshDashboard(false);
      return '';
    } catch (error) {
      const apiErr: ApiErrorInfo = toApiError(error as Object);
      return mapUserErrorMessage(apiErr, 'pair');
    }
  }

  async refreshDashboard(showFeedback: boolean): Promise<boolean> {
    const c: StoredCredential | null = this.cred;
    if (c === null) {
      return false;
    }
    const token: number = this.guard.bump();
    AppStorage.setOrCreate('refreshing', true);
    const startMs: number = Date.now();
    try {
      const data: DashboardData = await this.client.getDashboard(
        c.serverUrl,
        c.deviceToken,
        (): boolean => this.guard.isCurrent(token)
      );
      if (!this.guard.isCurrent(token)) {
        return false;
      }
      const nowMs: number = Date.now();
      this.fetchedAtMs = nowMs;
      this.staleAfterSec = data.staleAfterSec;
      this.revision = data.revision;
      AppStorage.setOrCreate('groups', data.groups);
      AppStorage.setOrCreate('revision', data.revision);
      AppStorage.setOrCreate('lastSyncText', formatLocalTime(nowMs));
      AppStorage.setOrCreate('lastLatencyMs', nowMs - startMs);
      AppStorage.setOrCreate('dashboardStale', false);
      AppStorage.setOrCreate('refreshing', false);
      this.scheduleStaleTimer();
      if (showFeedback) {
        this.showBanner('状态已刷新', 'info', 2000);
      }
      return true;
    } catch (error) {
      if (!this.guard.isCurrent(token)) {
        return false;
      }
      AppStorage.setOrCreate('refreshing', false);
      const apiErr: ApiErrorInfo = toApiError(error as Object);
      await this.handleCommonError(apiErr, 'dashboard');
      return false;
    }
  }

  async handleCardTap(item: CardItem): Promise<void> {
    const busyId: string = AppStorage.get<string>('busyActionId') ?? '';
    const stale: boolean = isDashboardStale(this.fetchedAtMs, this.staleAfterSec, Date.now());
    AppStorage.setOrCreate('dashboardStale', stale);
    const decision = decideCardTap(item, stale, busyId.length > 0);
    if (decision === 'ignore') {
      return;
    }
    if (decision === 'require_hold') {
      this.showBanner('中风险操作，请长按卡片确认', 'info', 2500);
      return;
    }
    if (decision === 'refresh_first') {
      const ok: boolean = await this.refreshDashboard(false);
      if (ok) {
        this.showBanner('状态已刷新，请再次点击确认', 'info', 3000);
      }
      return;
    }
    Haptics.tapConfirm();
    await this.dispatchCardAction(item);
  }

  async dispatchCardAction(item: CardItem): Promise<void> {
    const c: StoredCredential | null = this.cred;
    if (c === null) {
      return;
    }
    const busyId: string = AppStorage.get<string>('busyActionId') ?? '';
    if (busyId.length > 0) {
      return;
    }
    if (this.revision < 1) {
      await this.refreshDashboard(false);
      return;
    }

    const requestId: string = generateUuidV4();
    const pending: PendingOperation = {
      requestId: requestId,
      actionId: item.id,
      serverUrl: c.serverUrl,
      gatewayId: c.gatewayId,
      createdAtMs: Date.now()
    };
    const ctx = CtxHolder.ctx;
    if (ctx !== null) {
      await PrefsStore.savePendingOperation(ctx, pending);
    }

    const token: number = this.guard.bump();
    AppStorage.setOrCreate('busyActionId', item.id);
    AppStorage.setOrCreate('busyStatusText', '执行中…');

    try {
      const resp: ActionResponseData = await this.client.executeAction(
        c.serverUrl,
        c.deviceToken,
        item,
        this.revision,
        requestId
      );
      if (!this.guard.isCurrent(token)) {
        return;
      }
      if (resp.operation.status === 'pending') {
        AppStorage.setOrCreate('busyStatusText', '确认中…');
        await this.runOperationPolling(c, pending, token);
        return;
      }
      await this.clearPendingInPrefs();
      AppStorage.setOrCreate('busyActionId', '');
      AppStorage.setOrCreate('busyStatusText', '');
      if (resp.operation.status === 'succeeded') {
        const msg: string = resp.operation.message.length > 0 && resp.operation.message !== 'state confirmed'
          ? resp.operation.message
          : '操作已确认';
        this.showBanner(msg, 'success', 3000);
      } else if (resp.operation.status === 'failed') {
        this.showBanner('执行失败，请检查设备状态', 'error', 4000);
      } else {
        this.showBanner('结果未知，请刷新核对', 'warn', 4000);
      }
      await this.refreshDashboard(false);
    } catch (error) {
      if (!this.guard.isCurrent(token)) {
        return;
      }
      const apiErr: ApiErrorInfo = toApiError(error as Object);
      if (apiErr.networkError) {
        this.showBanner(mapUserErrorMessage(apiErr, 'action'), 'warn', 4500);
        AppStorage.setOrCreate('busyStatusText', '核对中…');
        await this.runOperationPolling(c, pending, token);
        return;
      }
      await this.clearPendingInPrefs();
      AppStorage.setOrCreate('busyActionId', '');
      AppStorage.setOrCreate('busyStatusText', '');
      await this.handleCommonError(apiErr, 'action');
    }
  }

  private async recoverPendingIfAny(): Promise<void> {
    const c: StoredCredential | null = this.cred;
    const ctx = CtxHolder.ctx;
    if (c === null || ctx === null) {
      return;
    }
    let pending: PendingOperation | null = null;
    try {
      pending = await PrefsStore.loadPendingOperation(ctx);
    } catch (_) {
      pending = null;
    }
    if (pending === null) {
      return;
    }
    if (
      pending.serverUrl !== c.serverUrl ||
      pending.gatewayId !== c.gatewayId ||
      Date.now() - pending.createdAtMs > MAX_PENDING_RECOVERY_AGE_MS
    ) {
      await this.clearPendingInPrefs();
      return;
    }
    const token: number = this.guard.bump();
    AppStorage.setOrCreate('busyActionId', pending.actionId);
    AppStorage.setOrCreate('busyStatusText', '核对上次操作…');
    await this.runOperationPolling(c, pending, token);
  }

  private async runOperationPolling(c: StoredCredential, pending: PendingOperation, token: number): Promise<void> {
    try {
      const result: PollResult = await pollOperationWithRecovery(
        (): Promise<ActionResponseData> => this.client.getOperation(
          c.serverUrl,
          c.deviceToken,
          pending.requestId,
          (): boolean => this.guard.isCurrent(token)
        ),
        (ms: number): Promise<void> => this.sleepCancellable(ms),
        (): boolean => !this.guard.isCurrent(token),
        MAX_OP_POLLS,
        OP_POLL_INTERVAL_MS
      );
      if (result.cancelled || !this.guard.isCurrent(token)) {
        return;
      }
      await this.clearPendingInPrefs();
      AppStorage.setOrCreate('busyActionId', '');
      AppStorage.setOrCreate('busyStatusText', '');
      if (result.status === 'succeeded') {
        const msg: string = result.message.length > 0 && result.message !== 'state confirmed'
          ? result.message
          : '操作已确认';
        this.showBanner(msg, 'success', 3000);
      } else if (result.status === 'failed') {
        this.showBanner('操作失败，请检查设备状态', 'error', 4000);
      } else {
        this.showBanner(result.message.length > 0 ? result.message : '结果未知，请刷新核对', 'warn', 4000);
      }
      await this.refreshDashboard(false);
    } catch (error) {
      if (!this.guard.isCurrent(token)) {
        return;
      }
      await this.clearPendingInPrefs();
      AppStorage.setOrCreate('busyActionId', '');
      AppStorage.setOrCreate('busyStatusText', '');
      const apiErr: ApiErrorInfo = toApiError(error as Object);
      await this.handleCommonError(apiErr, 'action');
    }
  }

  private async clearPendingInPrefs(): Promise<void> {
    const ctx = CtxHolder.ctx;
    if (ctx !== null) {
      try {
        await PrefsStore.clearPendingOperation(ctx);
      } catch (_) {
        // Ignore cleanup failure.
      }
    }
  }

  private async handleCommonError(apiErr: ApiErrorInfo, scene: ErrorScene): Promise<void> {
    if (shouldClearCredentialOnError(apiErr, this.cred)) {
      try {
        await CredentialStore.clear();
      } catch (_) {
        // Proceed to pair view even if OS asset removal threw.
      }
      await this.clearPendingInPrefs();
      this.clearLocalStateToPair('设备授权已失效，请重新配对');
      return;
    }
    if (shouldAutoRefreshOnError(apiErr)) {
      AppStorage.setOrCreate('dashboardStale', true);
      this.showBanner(mapUserErrorMessage(apiErr, scene), 'warn', 4000);
      await this.refreshDashboard(false);
      return;
    }
    this.showBanner(mapUserErrorMessage(apiErr, scene), 'error', 4500);
  }

  async unpair(): Promise<UnpairOutcome> {
    const c: StoredCredential | null = this.cred;
    if (c === null) {
      this.clearLocalStateToPair('');
      return { ok: true, message: '已解除配对', remoteUnreachable: false };
    }
    this.guard.bump();
    this.cancelTimersAndHttp();
    try {
      await this.client.unpair(c.serverUrl, c.deviceToken);
      await CredentialStore.clear();
      await this.clearPendingInPrefs();
      this.clearLocalStateToPair('已解除配对');
      return { ok: true, message: '已解除配对', remoteUnreachable: false };
    } catch (error) {
      const apiErr: ApiErrorInfo = toApiError(error as Object);
      if (shouldClearCredentialOnError(apiErr, c)) {
        await CredentialStore.clear();
        await this.clearPendingInPrefs();
        this.clearLocalStateToPair('远端授权已吊销，已清除本机凭据');
        return { ok: true, message: '已解除配对', remoteUnreachable: false };
      }
      return {
        ok: false,
        message: mapUserErrorMessage(apiErr, 'unpair'),
        remoteUnreachable: true
      };
    }
  }

  async forceClearLocalCredential(): Promise<void> {
    try {
      await CredentialStore.clear();
    } catch (_) {
      // Ignore clear error.
    }
    await this.clearPendingInPrefs();
    this.clearLocalStateToPair('已仅清除本机凭据');
  }
}

export const appController: AppController = new AppController();
