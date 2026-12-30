import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  ActionResponseData,
  ApiErrorInfo,
  CardGroup,
  CardItem,
  DashboardData,
  ErrorScene,
  FlashCard,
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
interface PollWaiter {
  id: number;
  resolve: () => void;
}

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
  private netMonitor: NetworkMonitor = new NetworkMonitor();
  private client: GatewayClient = new GatewayClient(this.netMonitor);
  private guard: GenerationGuard = new GenerationGuard();
  private cred: StoredCredential | null = null;
  private fetchedAtMs: number = 0;
  private staleAfterSec: number = 30;
  private revision: number = 0;
  private staleTimer: number = -1;
  private bannerTimer: number = -1;
  private pollTimers: PollWaiter[] = [];
  private actionGuard: GenerationGuard = new GenerationGuard();
  private actionWorking: boolean = false;
  private credentialWorking: boolean = false;
  private credentialClearing: boolean = false;
  private credentialBlocked: boolean = false;
  private resumeRequested: boolean = false;
  private dashboardEpoch: number = 0;
  private cards: CardGroup[] = [];
  private flashCards: FlashCard[] = [];
  private flashDeleting: boolean = false;
  private flashEpoch: number = 0;
  private flashTimer: number = -1;
  private recoveryTimer: number = -1;
  private lastNetworkOnline: boolean = true;
  private initialized: boolean = false;
  private inForeground: boolean = true;

  private initAppStorageDefaults(): void {
    AppStorage.setOrCreate('stage', 'loading');
    AppStorage.setOrCreate('lastServerUrl', 'https://');
    AppStorage.setOrCreate('groups', [] as CardGroup[]);
    AppStorage.setOrCreate('flashCards', [] as FlashCard[]);
    AppStorage.setOrCreate('revision', 0);
    AppStorage.setOrCreate('lastSyncText', '--:--:--');
    AppStorage.setOrCreate('lastLatencyMs', 0);
    AppStorage.setOrCreate('dashboardStale', true);
    AppStorage.setOrCreate('hasSyncedOnce', false);
    AppStorage.setOrCreate('refreshing', false);
    AppStorage.setOrCreate('busyActionId', '');
    AppStorage.setOrCreate('busyStatusText', '');
    AppStorage.setOrCreate('bannerText', '');
    AppStorage.setOrCreate('bannerKind', 'info');
    AppStorage.setOrCreate('networkOnline', true);
    AppStorage.setOrCreate('maskedServer', '未配置');
    AppStorage.setOrCreate('gatewayShortId', '--');
    AppStorage.setOrCreate('cancelHoldTick', 0);
    AppStorage.setOrCreate('pendingUnresolved', false);
    AppStorage.setOrCreate('credentialBlocked', false);
  }

  private setCredentialBlocked(blocked: boolean): void {
    this.credentialBlocked = blocked;
    AppStorage.setOrCreate('credentialBlocked', blocked);
  }

  private shouldAutoRecoverDashboard(): boolean {
    return this.isDashboardActive() &&
      !this.actionWorking &&
      !this.flashDeleting &&
      !this.credentialWorking &&
      AppStorage.get<boolean>('refreshing') !== true &&
      AppStorage.get<boolean>('pendingUnresolved') !== true &&
      (AppStorage.get<boolean>('dashboardStale') === true || AppStorage.get<boolean>('hasSyncedOnce') !== true);
  }

  private scheduleNetworkRecoveryRefresh(): void {
    if (!this.shouldAutoRecoverDashboard()) {
      return;
    }
    if (this.recoveryTimer >= 0) {
      return;
    }
    this.recoveryTimer = setTimeout((): void => {
      this.recoveryTimer = -1;
      if (this.shouldAutoRecoverDashboard()) {
        this.refreshDashboard(false).catch((): void => {});
      }
    }, 300);
  }

  private startNetMonitor(): void {
    this.netMonitor.start(
      (online: boolean): void => {
        const wasOffline: boolean = !this.lastNetworkOnline;
        this.lastNetworkOnline = online;
        AppStorage.setOrCreate('networkOnline', online);
        if (online && wasOffline) {
          this.scheduleNetworkRecoveryRefresh();
        }
      },
      (): void => {
        this.scheduleNetworkRecoveryRefresh();
      }
    );
  }

  async bootstrap(): Promise<void> {
    if (this.initialized) {
      return;
    }
    this.initialized = true;
    this.initAppStorageDefaults();
    if (this.inForeground) { this.startNetMonitor(); }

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
      if (ctx === null) {
        throw new Error('应用存储未初始化');
      }
      if (await PrefsStore.loadCredentialClearPending(ctx)) {
        this.setCredentialBlocked(true);
        await this.forceClearLocalCredential();
        return;
      }
      const loaded: StoredCredential | null = await CredentialStore.load(savedUrl.length > 0 ? savedUrl : undefined);
      if (loaded !== null) {
        this.applyCredential(loaded);
        AppStorage.setOrCreate('stage', 'dashboard');
        await this.resumeDashboard();
        return;
      }
    } catch (_) {
      hilog.warn(0x0001, TAG, 'credential load failed on startup');
      this.setCredentialBlocked(true);
      AppStorage.setOrCreate('stage', 'settings');
      this.showBanner('读取本机安全存储失败，请重试清理或重启应用', 'error', 0);
      return;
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
    this.actionGuard.bump();
    this.cancelTimersAndHttp();
    this.cred = null;
    this.cards = [];
    this.flashCards = [];
    this.flashDeleting = false;
    this.setCredentialBlocked(false);
    AppStorage.setOrCreate('pendingUnresolved', false);
    this.fetchedAtMs = 0;
    this.revision = 0;
    AppStorage.setOrCreate('groups', [] as CardGroup[]);
    AppStorage.setOrCreate('flashCards', [] as FlashCard[]);
    AppStorage.setOrCreate('revision', 0);
    AppStorage.setOrCreate('lastSyncText', '--:--:--');
    AppStorage.setOrCreate('lastLatencyMs', 0);
    AppStorage.setOrCreate('dashboardStale', true);
    AppStorage.setOrCreate('hasSyncedOnce', false);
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
    this.flashEpoch += 1;
    this.stopFlashTimer();
    this.client.cancelAll();
    if (this.recoveryTimer >= 0) {
      clearTimeout(this.recoveryTimer);
      this.recoveryTimer = -1;
    }
    if (this.staleTimer >= 0) {
      clearTimeout(this.staleTimer);
      this.staleTimer = -1;
    }
    for (let i: number = 0; i < this.pollTimers.length; i++) {
      clearTimeout(this.pollTimers[i].id);
      this.pollTimers[i].resolve();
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
        const idx: number = this.pollTimers.findIndex((w: PollWaiter): boolean => w.id === id);
        if (idx >= 0) {
          this.pollTimers.splice(idx, 1);
        }
        resolve();
      }, ms);
      const waiter: PollWaiter = { id: id, resolve: resolve };
      this.pollTimers.push(waiter);
    });
  }

  private isDashboardActive(): boolean {
    return this.inForeground && AppStorage.get<string>('stage') === 'dashboard' &&
      this.cred !== null && !this.credentialBlocked;
  }

  private invalidateHold(): void {
    this.dashboardEpoch += 1;
    AppStorage.setOrCreate('cancelHoldTick', (AppStorage.get<number>('cancelHoldTick') ?? 0) + 1);
  }

  private suspendRequests(): void {
    this.guard.bump();
    this.actionGuard.bump();
    this.cancelTimersAndHttp();
    this.invalidateHold();
    this.fetchedAtMs = 0;
    AppStorage.setOrCreate('dashboardStale', true);
    AppStorage.setOrCreate('refreshing', false);
  }

  private async resumeDashboard(): Promise<void> {
    if (!this.isDashboardActive()) {
      return;
    }
    if (this.flashDeleting || this.actionWorking || this.credentialWorking) {
      this.resumeRequested = true;
      return;
    }
    this.resumeRequested = false;
    await this.recoverPendingIfAny();
    if (this.isDashboardActive() && !this.flashDeleting && !this.actionWorking) {
      await this.refreshDashboard(false);
    }
  }

  onForeground(): void {
    this.inForeground = true;
    this.pruneFlashCards();
    if (this.initialized) {
      this.startNetMonitor();
    }
    this.resumeDashboard().catch((): void => {});
  }

  onBackground(): void {
    this.inForeground = false;
    this.netMonitor.stop();
    this.suspendRequests();
  }

  onDestroy(): void {
    this.onBackground();
    if (this.bannerTimer >= 0) {
      clearTimeout(this.bannerTimer);
      this.bannerTimer = -1;
    }
  }

  openSettings(): void {
    if (this.credentialWorking) {
      return;
    }
    this.suspendRequests();
    AppStorage.setOrCreate('stage', 'settings');
  }

  backToDashboard(): void {
    if (this.credentialWorking || this.credentialClearing || this.credentialBlocked || this.cred === null) {
      this.showBanner('请先完成本机凭据清理', 'warn', 6000);
      return;
    }
    AppStorage.setOrCreate('stage', 'dashboard');
    this.pruneFlashCards();
    this.resumeDashboard().catch((): void => {});
  }

  async testConnection(rawUrl: string): Promise<HealthCheckOutcome> {
    let normalized: string = '';
    try {
      normalized = normalizeServerUrl(rawUrl);
    } catch (error) {
      return { ok: false, message: error instanceof Error ? error.message : '地址格式无效', latencyMs: 0 };
    }
    if (this.credentialWorking || this.credentialBlocked || !this.inForeground) {
      return { ok: false, message: '当前无法测试连接', latencyMs: 0 };
    }
    this.credentialWorking = true;
    AppStorage.setOrCreate('lastServerUrl', normalized);
    const token: number = this.guard.bump();
    const startMs: number = Date.now();
    try {
      const ctx = CtxHolder.ctx;
      if (ctx !== null) {
        await PrefsStore.saveLastServerUrl(ctx, normalized);
      }
      await this.netMonitor.ensureRoute();
      if (!this.guard.isCurrent(token) || !this.inForeground) {
        return { ok: false, message: '连接测试已取消', latencyMs: 0 };
      }
      const h: HealthData = await this.client.getHealth(normalized, (): boolean => this.guard.isCurrent(token));
      if (!this.guard.isCurrent(token) || !this.inForeground) {
        return { ok: false, message: '连接测试已取消', latencyMs: 0 };
      }
      const latency: number = Date.now() - startMs;
      const shortGw: string = h.gatewayId.length > 8 ? h.gatewayId.slice(0, 8) : h.gatewayId;
      return { ok: true, message: `连接成功 (${latency}ms · #${shortGw})`, latencyMs: latency };
    } catch (error) {
      const apiErr: ApiErrorInfo = toApiError(error as Object);
      return { ok: false, message: mapUserErrorMessage(apiErr, 'health'), latencyMs: 0 };
    } finally {
      this.credentialWorking = false;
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

    if (this.credentialWorking || this.credentialBlocked || this.actionWorking || !this.inForeground) {
      return '当前无法配对，请稍后重试';
    }
    const ctx = CtxHolder.ctx;
    if (ctx === null) {
      return '应用存储未初始化，请重新打开应用';
    }
    this.credentialWorking = true;
    const token: number = this.guard.bump();
    let saving: boolean = false;
    try {
      await PrefsStore.saveLastServerUrl(ctx, normalized);
      const clientId: string = await PrefsStore.loadOrCreateClientDeviceId(ctx);
      await this.netMonitor.ensureRoute();
      if (!this.guard.isCurrent(token) || !this.inForeground) {
        return '配对已取消，请重新开始';
      }
      AppStorage.setOrCreate('lastServerUrl', normalized);
      const pairData: PairData = await this.client.pair(normalized, cleanCode, clientId, DEFAULT_DEVICE_NAME);
      if (!this.guard.isCurrent(token) || !this.inForeground) {
        return '配对已中断，请在网关生成新配对码';
      }
      const nextCred: StoredCredential = {
        serverUrl: normalized,
        gatewayId: pairData.gatewayId,
        deviceId: pairData.deviceId,
        deviceToken: pairData.deviceToken,
        expiresAt: pairData.expiresAt
      };
      // 清理旧会话未决记录后才持久化新凭据。
      await PrefsStore.clearPendingOperation(ctx);
      if (!this.guard.isCurrent(token) || !this.inForeground) {
        return '配对已中断，请在网关生成新配对码';
      }
      saving = true;
      await PrefsStore.saveCredentialClearPending(ctx, true);
      if (!this.guard.isCurrent(token) || !this.inForeground) {
        await this.deleteLocalCredential('配对已中断，请重新配对');
        return '配对已中断，请在网关生成新配对码';
      }
      await CredentialStore.save(nextCred);
      if (!this.guard.isCurrent(token) || !this.inForeground) {
        await this.deleteLocalCredential('配对已中断，请重新配对');
        return '配对已中断，请在网关生成新配对码';
      }
      await PrefsStore.saveCredentialClearPending(ctx, false);
      if (!this.guard.isCurrent(token) || !this.inForeground) {
        await this.deleteLocalCredential('配对已中断，请重新配对');
        return '配对已中断，请在网关生成新配对码';
      }
      this.applyCredential(nextCred);
      this.revision = pairData.revision;
      AppStorage.setOrCreate('revision', pairData.revision);
      AppStorage.setOrCreate('stage', 'dashboard');
      this.showBanner('配对成功', 'success', 3000);
      Haptics.tapConfirm();
      return '';
    } catch (error) {
      if (saving) {
        await this.deleteLocalCredential('配对未完成，请重新配对');
      }
      return mapUserErrorMessage(toApiError(error as Object), 'pair');
    } finally {
      this.credentialWorking = false;
      if (this.isDashboardActive()) {
        this.resumeDashboard().catch((): void => {});
      }
    }
  }

  async refreshDashboard(showFeedback: boolean): Promise<boolean> {
    const c: StoredCredential | null = this.cred;
    if (c === null || !this.isDashboardActive() || this.flashDeleting || this.actionWorking || this.credentialWorking ||
      AppStorage.get<boolean>('refreshing') === true) {
      return false;
    }
    const hadPending: boolean = AppStorage.get<boolean>('pendingUnresolved') === true;
    if (showFeedback) {
      await this.recoverPendingIfAny();
      if (!this.isDashboardActive() || this.flashDeleting || this.actionWorking || AppStorage.get<boolean>('refreshing') === true) {
        return false;
      }
    }
    this.invalidateHold();
    const token: number = this.guard.bump();
    AppStorage.setOrCreate('refreshing', true);
    const startMs: number = Date.now();
    try {
      await this.netMonitor.ensureRoute();
      if (!this.guard.isCurrent(token)) {
        return false;
      }
      const data: DashboardData = await this.client.getDashboard(
        c.serverUrl,
        c.deviceToken,
        (): boolean => this.guard.isCurrent(token)
      );
      if (!this.guard.isCurrent(token)) {
        return false;
      }
      if (data.gatewayId !== c.gatewayId) {
        throw new Error('网关标识不匹配，请检查地址');
      }
      const nowMs: number = Date.now();
      this.fetchedAtMs = nowMs;
      this.staleAfterSec = data.staleAfterSec;
      this.revision = data.revision;
      this.cards = data.groups;
      this.flashCards = data.flashCards !== undefined ? data.flashCards : [];
      AppStorage.setOrCreate('groups', data.groups);
      this.pruneFlashCards();
      AppStorage.setOrCreate('revision', data.revision);
      AppStorage.setOrCreate('lastSyncText', formatLocalTime(nowMs));
      AppStorage.setOrCreate('lastLatencyMs', nowMs - startMs);
      AppStorage.setOrCreate('dashboardStale', false);
      AppStorage.setOrCreate('hasSyncedOnce', true);
      AppStorage.setOrCreate('refreshing', false);
      this.scheduleStaleTimer();
      if (showFeedback && !hadPending && AppStorage.get<boolean>('pendingUnresolved') !== true) {
        this.showBanner('状态已刷新', 'info', 2000);
      }
      return true;
    } catch (error) {
      if (!this.guard.isCurrent(token)) {
        return false;
      }
      AppStorage.setOrCreate('refreshing', false);
      this.fetchedAtMs = 0;
      AppStorage.setOrCreate('dashboardStale', true);
      const apiErr: ApiErrorInfo = toApiError(error as Object);
      await this.handleCommonError(apiErr, 'dashboard');
      return false;
    }
  }

  private stopFlashTimer(): void {
    if (this.flashTimer >= 0) {
      clearTimeout(this.flashTimer);
      this.flashTimer = -1;
    }
  }

  private pruneFlashCards(): void {
    this.stopFlashTimer();
    const now: number = Date.now();
    let next: number = Number.MAX_SAFE_INTEGER;
    this.flashCards = this.flashCards.filter((card: FlashCard): boolean => {
      const expiry: number = card.expiresAt * 1000;
      if (expiry <= now) { return false; }
      next = Math.min(next, expiry);
      return true;
    });
    AppStorage.setOrCreate('flashCards', this.flashCards);
    if (this.inForeground && this.flashCards.length > 0) {
      this.flashTimer = setTimeout((): void => {
        this.flashTimer = -1;
        this.pruneFlashCards();
      }, Math.min(next - now, 2147483647));
    }
  }

  // Explicit foreground read. Never refresh the HA freshness timestamp here.
  async refreshFlashCards(): Promise<boolean> {
    const c: StoredCredential | null = this.cred;
    if (c === null || !this.isDashboardActive() || this.flashDeleting || this.actionWorking ||
      this.credentialWorking || AppStorage.get<boolean>('refreshing') === true) { return false; }
    this.invalidateHold();
    const epoch: number = ++this.flashEpoch;
    const current = (): boolean => this.flashEpoch === epoch && this.isDashboardActive() && this.cred === c;
    AppStorage.setOrCreate('refreshing', true);
    try {
      await this.netMonitor.ensureRoute();
      if (!current()) { return false; }
      const cards: FlashCard[] = await this.client.getFlashCards(c.serverUrl, c.deviceToken, c.gatewayId, current);
      if (!current()) { return false; }
      this.flashCards = cards;
      this.pruneFlashCards();
      this.showBanner('闪卡已刷新', 'info', 1800);
      return true;
    } catch (error) {
      if (!current()) { return false; }
      const apiErr: ApiErrorInfo = toApiError(error as Object);
      if (shouldClearCredentialOnError(apiErr, c)) {
        await this.handleCommonError(apiErr, 'dashboard');
      } else {
        this.showBanner('闪卡刷新失败，已保留本地数据', 'warn', 3000);
      }
      return false;
    } finally {
      if (current()) { AppStorage.setOrCreate('refreshing', false); }
    }
  }

  async deleteFlashCard(cardId: string, expectedVersion: string = ''): Promise<boolean> {
    const c: StoredCredential | null = this.cred;
    if (c === null || this.flashDeleting || this.actionWorking || this.credentialWorking ||
      !this.isDashboardActive() || AppStorage.get<boolean>('refreshing') === true) { return false; }
    const card = this.flashCards.find((item: FlashCard): boolean => item.id === cardId);
    if (card === undefined || (card.version ?? '') !== expectedVersion || card.expiresAt * 1000 <= Date.now()) {
      this.showBanner('闪卡已变化，请刷新后重新确认', 'warn', 3000);
      return false;
    }
    this.flashDeleting = true;
    const epoch: number = ++this.flashEpoch;
    const current = (): boolean => this.flashEpoch === epoch && this.isDashboardActive() && this.cred === c;
    try {
      await this.netMonitor.ensureRoute();
      if (!current()) { return false; }
      await this.client.deleteFlashCard(c.serverUrl, c.deviceToken, cardId, c.gatewayId, expectedVersion,
        (): boolean => current() && card.expiresAt * 1000 > Date.now());
      if (!current()) { return false; }
      this.flashCards = this.flashCards.filter((item: FlashCard): boolean => item.id !== cardId);
      this.pruneFlashCards();
      Haptics.tapConfirm();
      this.showBanner('闪卡已完成并销毁', 'success', 2200);
      return true;
    } catch (error) {
      if (!current()) { return false; }
      const apiErr: ApiErrorInfo = toApiError(error as Object);
      if (shouldClearCredentialOnError(apiErr, c)) {
        await this.handleCommonError(apiErr, 'action');
      } else if (apiErr.httpStatus === 409 && apiErr.gatewayId === c.gatewayId) {
        this.showBanner('闪卡已更新，请重新核对', 'warn', 4000);
        this.resumeRequested = true;
      } else {
        this.showBanner('销毁未确认，请刷新核对', 'warn', 4000);
      }
      return false;
    } finally {
      this.flashDeleting = false;
      if (this.resumeRequested && this.isDashboardActive()) {
        this.resumeDashboard().catch((): void => {});
      }
    }
  }

  private currentCard(item: CardItem): CardItem | null {
    for (let i: number = 0; i < this.cards.length; i++) {
      const items: CardItem[] = this.cards[i].items;
      for (let j: number = 0; j < items.length; j++) {
        const current: CardItem = items[j];
        if (current.id === item.id && current.type === item.type && current.risk === item.risk &&
          current.title === item.title && current.icon === item.icon && current.available === item.available &&
          current.state === item.state && current.subtitle === item.subtitle && current.updatedAt === item.updatedAt) {
          return current;
        }
      }
    }
    return null;
  }

  private canAct(): boolean {
    return this.isDashboardActive() && !this.flashDeleting && !this.actionWorking && !this.credentialWorking &&
      AppStorage.get<boolean>('refreshing') !== true &&
      AppStorage.get<boolean>('pendingUnresolved') !== true;
  }

  private freshCard(item: CardItem): boolean {
    return this.revision > 0 && this.currentCard(item) !== null &&
      !isDashboardStale(this.fetchedAtMs, this.staleAfterSec, Date.now());
  }

  private async refreshForConfirmation(): Promise<void> {
    const ok: boolean = await this.refreshDashboard(false);
    if (ok) {
      this.showBanner('状态已刷新，请重新点击或长按确认', 'info', 3000);
    }
  }

  async handleCardTap(item: CardItem): Promise<void> {
    if (!this.canAct()) {
      return;
    }
    const stale: boolean = !this.freshCard(item);
    AppStorage.setOrCreate('dashboardStale', stale);
    const decision = decideCardTap(item, stale, false);
    if (decision === 'refresh_first') {
      await this.refreshForConfirmation();
    } else if (decision === 'require_hold') {
      this.showBanner('中风险操作，请长按卡片确认', 'info', 2500);
    } else if (decision === 'dispatch_low') {
      await this.dispatchCardAction(item);
    }
  }

  // 返回仪表盘快照编号；刷新、离开页面和后台均使旧长按失效。
  beginCardHold(item: CardItem): number {
    if (!this.canAct() || item.risk !== 'medium') {
      return -1;
    }
    if (!item.available || !this.freshCard(item)) {
      this.refreshForConfirmation().catch((): void => {});
      return -1;
    }
    return this.dashboardEpoch;
  }

  private actionValid(c: StoredCredential, token: number): boolean {
    return this.actionGuard.isCurrent(token) && this.cred === c && this.isDashboardActive();
  }

  private setBusy(id: string, text: string): void {
    AppStorage.setOrCreate('busyActionId', id);
    AppStorage.setOrCreate('busyStatusText', text);
  }

  private finishAction(): void {
    this.actionWorking = false;
    this.setBusy('', '');
    if (this.resumeRequested && this.isDashboardActive()) {
      this.resumeDashboard().catch((): void => {});
    }
  }

  private setUnresolved(text: string): void {
    AppStorage.setOrCreate('pendingUnresolved', true);
    this.showBanner(text, 'warn', 0);
  }

  private async clearPendingInPrefs(): Promise<void> {
    const ctx = CtxHolder.ctx;
    if (ctx === null) {
      throw new Error('应用存储未初始化');
    }
    await PrefsStore.clearPendingOperation(ctx);
    AppStorage.setOrCreate('pendingUnresolved', false);
  }

  private verifyOperation(resp: ActionResponseData, pending: PendingOperation): ActionResponseData {
    if (resp.gatewayId !== pending.gatewayId || resp.operation.requestId !== pending.requestId ||
      resp.operation.actionId !== pending.actionId) {
      throw new Error('操作结果标识不匹配');
    }
    return resp;
  }

  private isDefiniteRejection(err: ApiErrorInfo, c: StoredCredential): boolean {
    if (err.gatewayId !== c.gatewayId || err.networkError) {
      return false;
    }
    return (err.httpStatus === 400 && ['invalid_action', 'invalid_switch_state', 'unexpected_state'].includes(err.code)) ||
      (err.httpStatus === 403 && err.code === 'forbidden') ||
      (err.httpStatus === 409 && ['revision_mismatch', 'target_busy'].includes(err.code)) ||
      (err.httpStatus === 429 && err.code === 'rate_limited');
  }

  async dispatchCardAction(item: CardItem, holdEpoch: number = -1): Promise<void> {
    const c: StoredCredential | null = this.cred;
    if (c === null || !this.canAct()) {
      return;
    }
    // 中风险只能由当前快照的长按进入，普通点击不能绕过。
    if (item.risk === 'medium' && holdEpoch !== this.dashboardEpoch) {
      return;
    }
    if (!this.freshCard(item) || !item.available) {
      await this.refreshForConfirmation();
      return;
    }
    if (item.risk !== 'medium' && decideCardTap(item, false, false) !== 'dispatch_low') {
      return;
    }
    const selected: CardItem | null = this.currentCard(item);
    if (selected === null) {
      return;
    }
    // 首个 await 前占有唯一动作槽；读请求代际不参与动作取消。
    this.actionWorking = true;
    const token: number = this.actionGuard.bump();
    const revision: number = this.revision;
    const epoch: number = this.dashboardEpoch;
    this.setBusy(item.id, '准备执行…');
    let pending: PendingOperation | null = null;
    let sent: boolean = false;
    let expired: boolean = false;
    let checkedEmpty: boolean = false;
    try {
      const ctx = CtxHolder.ctx;
      if (ctx === null) {
        throw new Error('应用存储未初始化');
      }
      const existing: PendingOperation | null = await PrefsStore.loadPendingOperation(ctx);
      if (existing !== null) {
        this.setUnresolved('上次操作未确认，请先刷新核对');
        return;
      }
      checkedEmpty = true;
      if (!this.actionValid(c, token)) {
        return;
      }
      pending = {
        requestId: generateUuidV4(),
        actionId: selected.id,
        serverUrl: c.serverUrl,
        gatewayId: c.gatewayId,
        createdAtMs: Date.now()
      };
      await PrefsStore.savePendingOperation(ctx, pending);
      AppStorage.setOrCreate('pendingUnresolved', true);
      try {
        await this.netMonitor.ensureRoute();
      } catch (_) {
        // 尚未发送 POST；选路失败不能生成远端未决操作。
        await this.clearPendingInPrefs();
        if (this.actionValid(c, token)) {
          this.showBanner('网络选路失败，未发送操作，请刷新后重试', 'warn', 4000);
        }
        return;
      }
      if (!this.actionValid(c, token) || revision !== this.revision || epoch !== this.dashboardEpoch ||
        !this.freshCard(selected)) {
        await this.clearPendingInPrefs(); // 明确尚未 POST，才允许删除。
        if (this.actionValid(c, token)) {
          this.showBanner('状态已变化，请刷新后重新确认', 'warn', 4000);
        }
        return;
      }
      const resp: ActionResponseData = this.verifyOperation(await this.client.executeAction(
        c.serverUrl, c.deviceToken, selected, revision, pending.requestId, (): boolean => {
          // 排队期间可能切网或跨过卡片有效期。以下检查到发起 POST 之间不能 await。
          if (!this.actionValid(c, token) || revision !== this.revision || epoch !== this.dashboardEpoch ||
            !selected.available || !this.freshCard(selected)) {
            expired = true;
            return false;
          }
          this.setBusy(item.id, '执行中…');
          Haptics.tapConfirm();
          sent = true;
          return true;
        }
      ), pending);
      if (!this.actionValid(c, token)) {
        return;
      }
      if (resp.operation.status === 'pending') {
        await this.runOperationPolling(c, pending, token);
      } else {
        await this.clearPendingInPrefs();
        if (this.actionValid(c, token)) {
          this.showOperationResult(resp.operation.status, resp.operation.code, resp.operation.message);
        }
      }
    } catch (error) {
      if (!this.actionValid(c, token)) {
        if (!sent && pending !== null) {
          try {
            await this.clearPendingInPrefs();
          } catch (_) {
            this.setUnresolved('本机记录清理失败，请刷新核对');
          }
        }
        return;
      }
      const apiErr: ApiErrorInfo = toApiError(error as Object);
      if (!sent || pending === null) {
        // 明确没有发送才允许清除本次可能部分写入的记录。
        if (checkedEmpty) {
          try {
            if (pending !== null) {
              await this.clearPendingInPrefs();
            }
            this.showBanner(expired ? '状态已变化，未发送操作，请刷新后重新确认' : '操作准备失败，未发送操作，请重试', 'error', 5000);
          } catch (_) {
            this.setUnresolved('本机记录清理失败，未发送操作，请刷新核对');
          }
        } else {
          this.setUnresolved('本机未决记录读取失败，未发送操作，请刷新核对');
        }
      } else if (shouldClearCredentialOnError(apiErr, c)) {
        await this.handleCommonError(apiErr, 'action');
      } else if (this.isDefiniteRejection(apiErr, c)) {
        try {
          await this.clearPendingInPrefs();
          this.showBanner(mapUserErrorMessage(apiErr, 'action'), 'warn', 4000);
        } catch (_) {
          this.setUnresolved('本机记录清理失败，请刷新核对');
        }
      } else {
        await this.runOperationPolling(c, pending, token);
      }
    } finally {
      const refresh: boolean = this.actionValid(c, token);
      this.finishAction();
      if (refresh && this.isDashboardActive()) {
        await this.refreshDashboard(false);
      }
    }
  }

  private async recoverPendingIfAny(): Promise<void> {
    const c: StoredCredential | null = this.cred;
    const ctx = CtxHolder.ctx;
    if (c === null || !this.isDashboardActive() || this.flashDeleting || this.actionWorking || this.credentialWorking) {
      return;
    }
    this.actionWorking = true;
    const token: number = this.actionGuard.bump();
    this.setBusy('', '核对上次操作…');
    try {
      if (ctx === null) {
        throw new Error('应用存储未初始化');
      }
      const pending: PendingOperation | null = await PrefsStore.loadPendingOperation(ctx);
      if (!this.actionValid(c, token)) {
        return;
      }
      if (pending === null) {
        if (AppStorage.get<boolean>('pendingUnresolved') === true) {
          this.showBanner('本机无未决操作记录', 'info', 3000);
        }
        AppStorage.setOrCreate('pendingUnresolved', false);
        return;
      }
      AppStorage.setOrCreate('pendingUnresolved', true);
      if (pending.serverUrl !== c.serverUrl || pending.gatewayId !== c.gatewayId) {
        this.setUnresolved('未决记录与当前网关不匹配，请检查配对');
        return;
      }
      this.setBusy(pending.actionId, '核对上次操作…');
      try {
        await this.netMonitor.ensureRoute();
      } catch (_) {
        if (this.actionValid(c, token)) {
          this.setUnresolved('网络选路失败，已保留原请求，请刷新核对');
        }
        return;
      }
      if (!this.actionValid(c, token)) {
        return;
      }
      await this.runOperationPolling(c, pending, token);
    } catch (_) {
      if (this.actionValid(c, token)) {
        this.setUnresolved('本机未决记录读取失败，请刷新核对');
      }
    } finally {
      this.finishAction();
    }
  }

  async acknowledgeUnresolvedOperation(): Promise<boolean> {
    const c: StoredCredential | null = this.cred;
    if (c === null || !this.isDashboardActive() || this.flashDeleting || this.actionWorking || this.credentialWorking ||
      this.credentialClearing || AppStorage.get<boolean>('refreshing') === true ||
      AppStorage.get<boolean>('pendingUnresolved') !== true) {
      return false;
    }
    this.actionWorking = true;
    const token: number = this.actionGuard.bump();
    this.setBusy('', '解除未决锁定…');
    let cleared: boolean = false;
    try {
      await this.clearPendingInPrefs();
      cleared = true;
      if (this.actionValid(c, token)) {
        this.showBanner('已清除本机未决记录，请确认实际设备状态', 'info', 4000);
      }
      return true;
    } catch (_) {
      if (this.actionValid(c, token)) {
        this.setUnresolved('清除本机未决记录失败，请重试');
      }
      return false;
    } finally {
      const shouldRefresh: boolean = cleared && this.actionValid(c, token);
      this.finishAction();
      if (shouldRefresh && this.isDashboardActive()) {
        await this.refreshDashboard(false);
      }
    }
  }

  private showOperationResult(status: string, code: string, message: string): void {
    if (status === 'succeeded') {
      const msg: string = message.length > 0 && message !== 'state confirmed' ? message : '操作已确认';
      this.showBanner(msg, 'success', 3000);
    } else if (status === 'failed') {
      if (code === 'state_mismatch') {
        this.showBanner('设备状态已变化，已自动刷新', 'warn', 4000);
      } else if (code === 'upstream_auth_error') {
        this.showBanner('网关连接 HA 鉴权失败，请检查飞牛配置', 'error', 4500);
      } else if (code === 'provider_unavailable') {
        this.showBanner('上游服务暂不可用，请稍后重试', 'error', 4500);
      } else if (code === 'upstream_rejected') {
        this.showBanner('上游拒绝执行，请检查设备与权限', 'error', 4500);
      } else if (code === 'upstream_read_error') {
        this.showBanner('读取设备状态失败，未执行操作', 'error', 4500);
      } else {
        this.showBanner('操作失败，请检查设备状态', 'error', 4000);
      }
    } else {
      this.showBanner('网关已结束核对，但结果未知，请检查实际设备状态', 'warn', 6000);
    }
  }

  private async runOperationPolling(c: StoredCredential, pending: PendingOperation, token: number): Promise<void> {
    if (!this.actionValid(c, token)) {
      return;
    }
    this.setBusy(pending.actionId, '核对中…');
    try {
      const result: PollResult = await pollOperationWithRecovery(
        async (): Promise<ActionResponseData> => this.verifyOperation(await this.client.getOperation(
          c.serverUrl, c.deviceToken, pending.requestId, (): boolean => this.actionValid(c, token)
        ), pending),
        (ms: number): Promise<void> => this.sleepCancellable(ms),
        (): boolean => !this.actionValid(c, token),
        MAX_OP_POLLS,
        OP_POLL_INTERVAL_MS
      );
      if (result.cancelled || !this.actionValid(c, token)) {
        return;
      }
      if (!result.settled) {
        this.setUnresolved('结果未确认，已保留原请求；请刷新核对，不要重复操作');
        return;
      }
      await this.clearPendingInPrefs();
      if (this.actionValid(c, token)) {
        this.showOperationResult(result.status, result.code, result.message);
      }
    } catch (error) {
      if (!this.actionValid(c, token)) {
        return;
      }
      const apiErr: ApiErrorInfo = toApiError(error as Object);
      if (shouldClearCredentialOnError(apiErr, c)) {
        await this.handleCommonError(apiErr, 'action');
      } else {
        this.setUnresolved('结果或本机记录清理未确认，请刷新核对');
      }
    }
  }

  private async handleCommonError(apiErr: ApiErrorInfo, scene: ErrorScene): Promise<void> {
    if (shouldClearCredentialOnError(apiErr, this.cred)) {
      await this.deleteLocalCredential('设备授权已失效，请重新配对');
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

  // 删除前持久化清理标志；若删除失败，下次启动必须重新清理而非恢复旧会话。
  private async deleteLocalCredential(notice: string): Promise<boolean> {
    if (this.credentialClearing) {
      return false;
    }
    this.credentialClearing = true;
    this.setCredentialBlocked(true);
    this.suspendRequests();
    AppStorage.setOrCreate('stage', 'settings');
    const ctx = CtxHolder.ctx;
    try {
      if (ctx === null) {
        throw new Error('应用存储未初始化');
      }
      await PrefsStore.saveCredentialClearPending(ctx, true);
      await CredentialStore.clear();
      await this.clearPendingInPrefs();
      await PrefsStore.saveCredentialClearPending(ctx, false);
      this.clearLocalStateToPair(notice);
      return true;
    } catch (_) {
      this.showBanner('本机凭据或记录清理失败，请在设置中重试', 'error', 0);
      return false;
    } finally {
      this.credentialClearing = false;
    }
  }

  async unpair(): Promise<UnpairOutcome> {
    if (this.flashDeleting || this.actionWorking || this.credentialWorking || this.credentialClearing) {
      return { ok: false, message: '正在结束前一次请求，请稍后重试', remoteUnreachable: false };
    }
    this.credentialWorking = true;
    this.suspendRequests();
    const token: number = this.guard.current();
    const c: StoredCredential | null = this.cred;
    try {
      if (c !== null && !this.credentialBlocked) {
        try {
          await this.netMonitor.ensureRoute();
          if (!this.inForeground || !this.guard.isCurrent(token) || this.cred !== c) {
            return { ok: false, message: '已取消解除配对，请回到前台重试', remoteUnreachable: false };
          }
          await this.client.unpair(c.serverUrl, c.deviceToken);
        } catch (error) {
          const apiErr: ApiErrorInfo = toApiError(error as Object);
          if (!shouldClearCredentialOnError(apiErr, c)) {
            return { ok: false, message: mapUserErrorMessage(apiErr, 'unpair'), remoteUnreachable: true };
          }
        }
      }
      const cleared: boolean = await this.deleteLocalCredential('已解除配对');
      return { ok: cleared, message: cleared ? '已解除配对' : '本机凭据清理失败，请重试', remoteUnreachable: !cleared };
    } finally {
      this.credentialWorking = false;
    }
  }

  async forceClearLocalCredential(): Promise<boolean> {
    if (this.flashDeleting || this.actionWorking || this.credentialWorking || this.credentialClearing) {
      return false;
    }
    this.credentialWorking = true;
    try {
      return await this.deleteLocalCredential('已仅清除本机凭据');
    } finally {
      this.credentialWorking = false;
    }
  }
}

export const appController: AppController = new AppController();
