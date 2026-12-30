import { NetworkMonitor } from './NetworkMonitor';
import { BusinessError } from '@kit.BasicServicesKit';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  ActionResponseData,
  ApiErrorInfo,
  CardItem,
  DashboardData,
  ErrorEnvelope,
  FlashCard,
  HealthData,
  PairData
} from '../protocol/Models';
import {
  buildActionRequestBody,
  buildPairRequestBody,
  parseActionResponse,
  parseDashboardResponse,
  parseErrorEnvelope,
  parseFlashResponse,
  parseHealthResponse,
  parseOperationEnvelope,
  parsePairResponse
} from '../protocol/Parser';
import { normalizeServerUrl } from '../protocol/ServerUrl';
import { isUuidV4 } from '../protocol/Uuid';

const TAG: string = 'WatchHomeAssHttp';
const CONNECT_TIMEOUT_MS: number = 5000;
const READ_TIMEOUT_MS: number = 5000;

export class GatewayApiError extends Error implements ApiErrorInfo {
  httpStatus: number;
  code: string;
  gatewayId: string;
  networkError: boolean;

  constructor(httpStatus: number, code: string, gatewayId: string, networkError: boolean, message: string) {
    super(message);
    this.httpStatus = httpStatus;
    this.code = code;
    this.gatewayId = gatewayId;
    this.networkError = networkError;
  }
}

interface DeleteReply {
  schemaVersion?: number;
  gatewayId?: string;
  ok?: boolean;
  code?: string;
}

interface RawHttpResult {
  status: number;
  body: string;
}

interface RetryWaiter {
  id: number;
  resolve: () => void;
}

export class GatewayClient {
  private active: http.HttpRequest[] = [];
  private activeGets: http.HttpRequest[] = [];
  private routeAborted: http.HttpRequest[] = [];
  private retryTimers: RetryWaiter[] = [];

  private generation: number = 0;
  private monitor: NetworkMonitor;

  constructor(monitor: NetworkMonitor) {
    this.monitor = monitor;
    this.monitor.setOnBoundLost((): void => {
      this.abortInFlightGets();
    });
  }

  cancelAll(): void {
    this.generation += 1;
    const snapshot: http.HttpRequest[] = this.active.slice();
    this.active = [];
    this.activeGets = [];
    this.routeAborted = [];
    for (let i: number = 0; i < snapshot.length; i++) {
      try {
        snapshot[i].destroy();
      } catch (_) {
        // Ignore already destroyed requests.
      }
    }
    const timers: RetryWaiter[] = this.retryTimers.slice();
    this.retryTimers = [];
    for (let i: number = 0; i < timers.length; i++) {
      clearTimeout(timers[i].id);
      timers[i].resolve();
    }
  }

  // 仅在绑定的旧网络已 netLost 时中止在途只读 GET；POST/DELETE 写操作严禁中止。
  private abortInFlightGets(): void {
    const snapshot: http.HttpRequest[] = this.activeGets.slice();
    this.activeGets = [];
    for (let i: number = 0; i < snapshot.length; i++) {
      const req: http.HttpRequest = snapshot[i];
      this.removeFrom(this.active, req);
      this.routeAborted.push(req);
      try {
        req.destroy();
      } catch (_) {
        // Ignore already destroyed requests.
      }
    }
  }

  private sleepRetry(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void): void => {
      const id: number = setTimeout((): void => {
        const idx: number = this.retryTimers.findIndex((w: RetryWaiter): boolean => w.id === id);
        if (idx >= 0) {
          this.retryTimers.splice(idx, 1);
        }
        resolve();
      }, ms);
      const waiter: RetryWaiter = { id: id, resolve: resolve };
      this.retryTimers.push(waiter);
    });
  }

  private removeFrom(list: http.HttpRequest[], req: http.HttpRequest): void {
    const idx: number = list.indexOf(req);
    if (idx >= 0) {
      list.splice(idx, 1);
    }
  }

  private async sendOnce(
    url: string,
    method: http.RequestMethod,
    headers: Record<string, string>,
    body?: string,
    beforeSend?: () => boolean,
    retry: boolean = false
  ): Promise<RawHttpResult> {
    const generation: number = this.generation;
    return this.monitor.runRequest<RawHttpResult>(async (): Promise<RawHttpResult> => {
      if (retry && await this.monitor.onFailedRoute()) {
        throw new GatewayApiError(0, 'network_error', '', true, '暂无其他可用线路');
      }
      if (generation !== this.generation) { throw new Error('请求已取消'); }
      return await this.transport(url, method, headers, body, beforeSend);
    });
  }

  private async transport(
    url: string, method: http.RequestMethod, headers: Record<string, string>, body?: string,
    beforeSend?: () => boolean
  ): Promise<RawHttpResult> {
    const req: http.HttpRequest = http.createHttp();
    this.active.push(req);
    if (method === http.RequestMethod.GET) {
      this.activeGets.push(req);
    }
    try {
      if (beforeSend !== undefined && !beforeSend()) { throw new Error('操作已过期'); }
      const resp = await req.request(url, {
        method: method,
        header: headers,
        extraData: body,
        connectTimeout: CONNECT_TIMEOUT_MS,
        readTimeout: READ_TIMEOUT_MS,
        maxRedirects: 0,
        usingCache: false,
        expectDataType: http.HttpDataType.STRING
      });
      const text: string = typeof resp.result === 'string' ? resp.result : '';
      return { status: resp.responseCode, body: text };
    } catch (error) {
      const errCode: number = (error as BusinessError)?.code ?? 0;
      hilog.warn(0x0001, TAG, 'http transport failed method=%{public}s code=%{public}d', `${method}`, errCode);
      const abortedOnLoss: boolean = this.routeAborted.indexOf(req) >= 0;
      if (!abortedOnLoss && method === http.RequestMethod.GET && this.active.indexOf(req) >= 0) {
        this.monitor.avoidFailedRoute();
      }
      throw new GatewayApiError(0, 'network_error', '', true, '网络或证书校验失败');
    } finally {
      this.removeFrom(this.active, req);
      this.removeFrom(this.activeGets, req);
      this.removeFrom(this.routeAborted, req);
      try {
        req.destroy();
      } catch (_) {
        // Ignore cleanup errors.
      }
    }
  }

  private async sendReadWithRetry(
    url: string,
    headers: Record<string, string>,
    isStillValid: () => boolean
  ): Promise<RawHttpResult> {
    try {
      return await this.sendOnce(url, http.RequestMethod.GET, headers);
    } catch (error) {
      if (!(error instanceof GatewayApiError)) {
        if (error instanceof Error) {
          throw error;
        }
        throw new GatewayApiError(0, 'network_error', '', true, '网络请求失败');
      }
      if (!error.networkError || !isStillValid()) {
        throw error;
      }
      await this.sleepRetry(400);
      if (isStillValid()) { await this.monitor.ensureRoute(); }
      if (!isStillValid()) {
        throw error;
      }
      return await this.sendOnce(url, http.RequestMethod.GET, headers, undefined, undefined, true);
    }
  }

  private toHttpError(res: RawHttpResult): GatewayApiError {
    const env: ErrorEnvelope = parseErrorEnvelope(res.body);
    return new GatewayApiError(res.status, env.code, env.gatewayId, false, `HTTP ${res.status}`);
  }

  async getHealth(serverUrl: string, isStillValid: () => boolean): Promise<HealthData> {
    const base: string = normalizeServerUrl(serverUrl);
    const headers: Record<string, string> = {
      'Accept': 'application/json'
    };
    const res: RawHttpResult = await this.sendReadWithRetry(`${base}/watch/v1/health`, headers, isStillValid);
    if (res.status !== 200) {
      throw this.toHttpError(res);
    }
    return parseHealthResponse(res.body);
  }

  async pair(serverUrl: string, pairCode: string, deviceId: string, deviceName: string): Promise<PairData> {
    const base: string = normalizeServerUrl(serverUrl);
    const payload: string = buildPairRequestBody(pairCode, deviceId, deviceName);
    const headers: Record<string, string> = {
      'X-Watch-Role': 'watch',
      'Content-Type': 'application/json',
      'Accept': 'application/json'
    };
    // Write endpoint: strictly 0 automatic retries.
    const res: RawHttpResult = await this.sendOnce(`${base}/watch/v1/pair`, http.RequestMethod.POST, headers, payload);
    if (res.status !== 200) {
      throw this.toHttpError(res);
    }
    return parsePairResponse(res.body);
  }

  async unpair(serverUrl: string, token: string): Promise<void> {
    const base: string = normalizeServerUrl(serverUrl);
    const headers: Record<string, string> = {
      'Authorization': `Bearer ${token}`,
      'Accept': 'application/json'
    };
    const res: RawHttpResult = await this.sendOnce(`${base}/watch/v1/pair`, http.RequestMethod.DELETE, headers);
    if (res.status !== 200) {
      throw this.toHttpError(res);
    }
  }

  async getDashboard(serverUrl: string, token: string, isStillValid: () => boolean): Promise<DashboardData> {
    const base: string = normalizeServerUrl(serverUrl);
    const headers: Record<string, string> = {
      'Authorization': `Bearer ${token}`,
      'Accept': 'application/json'
    };
    const res: RawHttpResult = await this.sendReadWithRetry(`${base}/watch/v1/dashboard`, headers, isStillValid);
    if (res.status !== 200) {
      throw this.toHttpError(res);
    }
    return parseDashboardResponse(res.body);
  }

  async getFlashCards(serverUrl: string, token: string, gatewayId: string, valid: () => boolean): Promise<FlashCard[]> {
    const base: string = normalizeServerUrl(serverUrl);
    const headers: Record<string, string> = {
      'Authorization': `Bearer ${token}`,
      'Accept': 'application/json'
    };
    const res: RawHttpResult = await this.sendReadWithRetry(`${base}/watch/v1/cards`, headers, valid);
    if (res.status !== 200) { throw this.toHttpError(res); }
    return parseFlashResponse(res.body, gatewayId);
  }

  async deleteFlashCard(serverUrl: string, token: string, cardId: string, gatewayId: string,
    version: string, valid: () => boolean): Promise<void> {
    if (!isUuidV4(cardId)) {
      throw new GatewayApiError(400, 'invalid_card_id', '', false, '闪卡标识无效');
    }
    const base: string = normalizeServerUrl(serverUrl);
    const headers: Record<string, string> = {
      'Authorization': `Bearer ${token}`,
      'Accept': 'application/json'
    };
    if (version.length === 0) { throw new Error('请先升级网关并刷新闪卡'); }
    headers['X-Flash-Version'] = version;
    const res: RawHttpResult = await this.sendOnce(
      `${base}/watch/v1/cards/${encodeURIComponent(cardId)}`,
      http.RequestMethod.DELETE, headers, undefined, valid
    );
    if (res.status !== 200 && res.status !== 404) { throw this.toHttpError(res); }
    const reply: DeleteReply = JSON.parse(res.body) as DeleteReply;
    if (reply === null || reply.schemaVersion !== 1 || reply.gatewayId !== gatewayId ||
      (res.status === 200 ? reply.ok !== true : reply.code !== 'not_found')) {
      throw new Error('闪卡删除结果未确认');
    }
  }

  async executeAction(
    serverUrl: string,
    token: string,
    item: CardItem,
    revision: number,
    requestId: string,
    beforeSend: () => boolean
  ): Promise<ActionResponseData> {
    if (!isUuidV4(requestId)) {
      throw new GatewayApiError(400, 'invalid_request_id', '', false, '请求标识无效');
    }
    const base: string = normalizeServerUrl(serverUrl);
    const payload: string = buildActionRequestBody(item, revision);
    const headers: Record<string, string> = {
      'Authorization': `Bearer ${token}`,
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      'X-Request-Id': requestId
    };
    // Write endpoint: strictly 0 automatic retries.
    const res: RawHttpResult = await this.sendOnce(
      `${base}/watch/v1/actions/${encodeURIComponent(item.id)}`,
      http.RequestMethod.POST,
      headers,
      payload,
      beforeSend
    );
    // 网关的持久化终态也可能使用 409/502/503；无完整记录的错误不能视为终态。
    // 代理 504 或其他非网关协议状态即使带 JSON 也必须重新核对。
    if (![200, 202, 409, 502, 503].includes(res.status)) {
      throw this.toHttpError(res);
    }
    try {
      return parseActionResponse(res.body);
    } catch (_) {
      throw this.toHttpError(res);
    }
  }

  async getOperation(
    serverUrl: string,
    token: string,
    requestId: string,
    isStillValid: () => boolean
  ): Promise<ActionResponseData> {
    if (!isUuidV4(requestId)) {
      throw new GatewayApiError(400, 'invalid_request_id', '', false, '请求标识无效');
    }
    const base: string = normalizeServerUrl(serverUrl);
    const headers: Record<string, string> = {
      'Authorization': `Bearer ${token}`,
      'Accept': 'application/json'
    };
    const res: RawHttpResult = await this.sendReadWithRetry(
      `${base}/watch/v1/operations/${requestId}`,
      headers,
      isStillValid
    );
    if (res.status !== 200) {
      throw this.toHttpError(res);
    }
    return parseOperationEnvelope(res.body);
  }
}
