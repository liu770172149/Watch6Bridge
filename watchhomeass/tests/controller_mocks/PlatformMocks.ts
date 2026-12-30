// Host-only boundaries. The controller, protocol, HTTP client and Preferences adapter are the real sources.
import { StoredCredential } from '../protocol/Models';

const values = new Map<string, unknown>();
declare global {
  var AppStorage: {
    setOrCreate<T>(key: string, value: T): void;
    get<T>(key: string): T | undefined;
  };
}
globalThis.AppStorage = {
  setOrCreate<T>(key: string, value: T): void { values.set(key, value); },
  get<T>(key: string): T | undefined { return values.get(key) as T | undefined; }
};

type Value = string | boolean;
export namespace common { export type Context = object; }
export interface BusinessError { code?: number; message?: string; }
export class CtxHolder { static ctx: common.Context | null = {}; }
export const hilog = { warn: (..._args: unknown[]) => {}, info: (..._args: unknown[]) => {} };
export const Haptics = { tapConfirm: () => {} };
export class NetworkMonitor {
  setOnBoundLost(cb: () => void): void {
    hooks.onBoundLost = cb;
  }
  start(cb: (online: boolean) => void, onRouteReady?: () => void): void {
    hooks.netMonitorStarts += 1;
    hooks.onNetChange = cb;
    hooks.onRouteReady = onRouteReady ?? (() => {});
    cb(true);
  }
  async ensureRoute(): Promise<void> {
    hooks.routeEnsures += 1;
  }
  async runRequest<T>(work: () => Promise<T>): Promise<T> {
    if (hooks.beforeRequest) await hooks.beforeRequest();
    return work();
  }
  async onFailedRoute(): Promise<boolean> { return false; }
  avoidFailedRoute(): void {}
  refreshState(): void {}
  stop(): void {
    hooks.netMonitorStops += 1;
  }
}

export namespace http {
  export enum RequestMethod { GET='GET', POST='POST', DELETE='DELETE' }
  export enum HttpDataType { STRING }
  export interface Options {
    method: RequestMethod;
    header: Record<string, string>;
    extraData?: string;
    connectTimeout: number;
    readTimeout: number;
    maxRedirects: number;
    usingCache: boolean;
    expectDataType: HttpDataType;
  }
  export interface Response { responseCode: number; result: string; }
  export interface HttpRequest {
    request(url: string, opts: Options): Promise<Response>;
    destroy(): void;
  }
  export function createHttp(): HttpRequest {
    return {
      request: async (url, opts) => await hooks.http(url, opts),
      // Simulate a late completion even after destroy; the controller's guard must reject it.
      destroy: () => {}
    };
  }
}

export const prefs = new Map<string, Value>();
export namespace preferences {
  export class Preferences {
    async get(key: string, fallback: Value): Promise<Value> { return prefs.get(key) ?? fallback; }
    async put(key: string, val: Value): Promise<void> { prefs.set(key, val); }
    async delete(key: string): Promise<void> { prefs.delete(key); }
    async flush(): Promise<void> { await hooks.flush(); }
  }
  export async function getPreferences(_ctx: object, _name: string): Promise<Preferences> {
    if (hooks.prefsError) throw Error('mock preferences failure');
    return new Preferences();
  }
}

export const hooks = {
  http: async (_url: string, _opts: http.Options): Promise<http.Response> => { throw Error('unexpected HTTP'); },
  flush: async (): Promise<void> => {},
  prefsError: false,
  randomError: false,
  assetClearError: false,
  assetClear: async (): Promise<void> => {},
  assetSave: async (): Promise<void> => {},
  credential: null as StoredCredential | null,
  netMonitorStarts: 0,
  netMonitorStops: 0,
  beforeRequest: null as null | (() => Promise<void>),
  routeEnsures: 0,
  onNetChange: (_online: boolean): void => {},
  onRouteReady: (): void => {},
  onBoundLost: (): void => {}
};
let uuidN = 0;
export function generateUuidV4(): string {
  if (hooks.randomError) throw Error('mock RNG failure');
  return '00010203-0405-4607-8809-' + (++uuidN).toString(16).padStart(12, '0');
}
export class CredentialStore {
  static async load(_url?: string): Promise<StoredCredential | null> { return hooks.credential; }
  static async save(cred: StoredCredential): Promise<void> {
    await hooks.assetSave();
    hooks.credential = cred;
  }
  static async clear(): Promise<void> {
    await hooks.assetClear();
    if (hooks.assetClearError) throw Error('mock asset remove failure');
    hooks.credential = null;
  }
}
export function resetMocks(): void {
  hooks.beforeRequest = null;
  values.clear();
  prefs.clear();
  CtxHolder.ctx = {};
  hooks.flush = async () => {};
  hooks.prefsError = false;
  hooks.randomError = false;
  hooks.assetClearError = false;
  hooks.assetClear = async () => {};
  hooks.assetSave = async () => {};
  hooks.credential = null;
  hooks.netMonitorStarts = 0;
  hooks.netMonitorStops = 0;
  hooks.routeEnsures = 0;
  hooks.onNetChange = () => {};
  hooks.onRouteReady = () => {};
  hooks.onBoundLost = () => {};
}
