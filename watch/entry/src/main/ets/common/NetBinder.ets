/** Prefer a suitable direct route; hand phone sharing back to HarmonyOS instead of pinning Bluetooth. */
import { connection } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'FinTune';

export class NetBinder {
  private static bound: string = '未绑定';
  private static watchers: connection.NetConnection[] = [];
  private static lastServer: string = '';
  private static lastCellular: connection.NetHandle | null = null;
  private static boundId: number = -1;
  private static pinned: boolean = false;
  private static lostId: number = -1;
  private static binding: Promise<void> = Promise.resolve();
  static onLost: () => void = () => {
  };
  static onAvailable: () => void = () => {
  };

  static currentText(): string {
    return NetBinder.bound;
  }

  static watch(): void {
    if (NetBinder.watchers.length > 0) { return; }
    try {
      NetBinder.subscribe(connection.createNetConnection());
    } catch (error) {
      hilog.warn(0x0001, TAG, 'default network watch failed code=%{public}d', (error as BusinessError).code ?? 0);
    }
    // A default-only watcher can miss our explicitly pinned Wi-Fi when BT is the OS default.
    try {
      const direct: connection.NetSpecifier = {
        netCapabilities: {
          bearerTypes: [connection.NetBearType.BEARER_WIFI, connection.NetBearType.BEARER_CELLULAR]
        }
      };
      NetBinder.subscribe(connection.createNetConnection(direct));
    } catch (error) {
      hilog.warn(0x0001, TAG, 'direct network watch failed code=%{public}d', (error as BusinessError).code ?? 0);
    }
  }

  private static activeWatcher(conn: connection.NetConnection): boolean {
    return NetBinder.watchers.indexOf(conn) >= 0;
  }

  private static signalAvailable(conn: connection.NetConnection): void {
    if (NetBinder.activeWatcher(conn) && NetBinder.boundId > 0 &&
      NetBinder.boundId !== NetBinder.lostId) { NetBinder.onAvailable(); }
  }

  private static subscribe(conn: connection.NetConnection): void {
    conn.on('netAvailable', (net: connection.NetHandle): void => {
      if (!NetBinder.activeWatcher(conn)) { return; }
      if (NetBinder.lostId === net.netId) { NetBinder.lostId = -1; }
      NetBinder.bindBest().then((): void => { NetBinder.signalAvailable(conn); });
    });
    conn.on('netCapabilitiesChange', (_info: connection.NetCapabilityInfo): void => {
      if (!NetBinder.activeWatcher(conn) || NetBinder.boundId > 0) { return; }
      NetBinder.bindBest().then((): void => { NetBinder.signalAvailable(conn); });
    });
    conn.on('netLost', (net: connection.NetHandle): void => {
      if (!NetBinder.activeWatcher(conn) || net.netId !== NetBinder.boundId) { return; }
      NetBinder.lostId = net.netId;
      NetBinder.boundId = -1;
      NetBinder.onLost();
      NetBinder.enqueue(async (): Promise<void> => {
        if (!NetBinder.activeWatcher(conn)) { return; }
        // Binding to a returned default handle is still a pin; explicitly release the old one first.
        await NetBinder.useSystemRoute(true);
        if (NetBinder.boundId <= 0) { await NetBinder.selectBest(); }
      }).then((): void => { NetBinder.signalAvailable(conn); });
    });
    NetBinder.watchers.push(conn);
    try {
      conn.register((error: BusinessError): void => {
        if (error) {
          NetBinder.watchers = NetBinder.watchers.filter((watcher: connection.NetConnection): boolean => watcher !== conn);
          hilog.warn(0x0001, TAG, 'network registration failed code=%{public}d', error.code);
        }
      });
    } catch (error) {
      NetBinder.watchers = NetBinder.watchers.filter((watcher: connection.NetConnection): boolean => watcher !== conn);
      hilog.warn(0x0001, TAG, 'network registration threw code=%{public}d', (error as BusinessError).code ?? 0);
    }
  }

  static unwatch(): void {
    const watchers = NetBinder.watchers;
    NetBinder.watchers = [];
    for (const conn of watchers) {
      try { conn.unregister((_error: BusinessError): void => {}); } catch (error) {}
    }
  }

  private static enqueue(work: () => Promise<void>): Promise<void> {
    NetBinder.binding = NetBinder.binding.then(work).catch((error: BusinessError): void => {
      NetBinder.boundId = -1;
      NetBinder.bound = '无网络';
      hilog.warn(0x0001, TAG, 'route selection failed code=%{public}d', error.code ?? 0);
    });
    return NetBinder.binding;
  }

  static bindBest(serverUrl?: string): Promise<void> {
    return NetBinder.enqueue(async (): Promise<void> => {
      if (serverUrl !== undefined) { NetBinder.lastServer = serverUrl; }
      await NetBinder.selectBest();
    });
  }

  private static async useSystemRoute(force: boolean = false): Promise<void> {
    NetBinder.boundId = -1;
    NetBinder.bound = '无网络';
    if (force || NetBinder.pinned) {
      // Use the SDK's NetHandle (it is not just a structural { netId } object).
      const handle: connection.NetHandle = await connection.getDefaultNet();
      handle.netId = 0;
      await connection.setAppNet(handle);
      NetBinder.pinned = false;
      hilog.info(0x0001, TAG, 'explicit network binding cleared');
    }
    const route: connection.NetHandle = await connection.getDefaultNet();
    if (route !== undefined && route.netId > 0 && route.netId !== NetBinder.lostId) {
      const caps = await connection.getNetCapabilities(route);
      const bluetooth = caps.bearerTypes.indexOf(connection.NetBearType.BEARER_BLUETOOTH) >= 0;
      const wifi = caps.bearerTypes.indexOf(connection.NetBearType.BEARER_WIFI) >= 0;
      const valid = (caps.networkCap ?? []).indexOf(connection.NetCap.NET_CAPABILITY_VALIDATED) >= 0;
      // An unvalidated default Wi-Fi is not proof of recovery for Internet sources.
      if (wifi && !bluetooth && !valid && !NetBinder.isLanHost(NetBinder.lastServer)) { return; }
      NetBinder.boundId = route.netId;
      NetBinder.bound = bluetooth ? '系统默认（蓝牙）' : '系统默认';
      hilog.info(0x0001, TAG, 'system route bearers=%{public}s', caps.bearerTypes.join(','));
    }
  }

  private static async pin(net: connection.NetHandle, label: string): Promise<void> {
    if (net.netId <= 0 || net.netId === NetBinder.lostId) {
      await NetBinder.useSystemRoute();
      return;
    }
    try {
      if (!NetBinder.pinned || NetBinder.boundId !== net.netId) { await connection.setAppNet(net); }
    } catch (error) {
      const code: number = (error as BusinessError).code ?? 0;
      hilog.warn(0x0001, TAG, 'direct binding failed code=%{public}d', code);
      await NetBinder.useSystemRoute(true);
      return;
    }
    NetBinder.pinned = true;
    NetBinder.boundId = net.netId;
    NetBinder.bound = label;
    hilog.info(0x0001, TAG, 'bound to %{public}s', label);
  }

  private static async selectBest(): Promise<void> {
    const lan: boolean = NetBinder.isLanHost(NetBinder.lastServer);
    let wifiOk: connection.NetHandle | null = null;
    let wifiOther: connection.NetHandle | null = null;
    let cellOk: connection.NetHandle | null = null;
    try {
      for (const net of await connection.getAllNets()) {
        if (net.netId <= 0 || net.netId === NetBinder.lostId) { continue; }
        try {
          const caps = await connection.getNetCapabilities(net);
          const valid = (caps.networkCap ?? []).indexOf(connection.NetCap.NET_CAPABILITY_VALIDATED) >= 0;
          if (caps.bearerTypes.indexOf(connection.NetBearType.BEARER_WIFI) >= 0) {
            if (valid && wifiOk === null) { wifiOk = net; }
            if (!valid && wifiOther === null) { wifiOther = net; }
          }
          if (caps.bearerTypes.indexOf(connection.NetBearType.BEARER_CELLULAR) >= 0) {
            if (valid && cellOk === null) { cellOk = net; }
          }
        } catch (error) {
          hilog.warn(0x0001, TAG, 'network capabilities unavailable code=%{public}d', (error as BusinessError).code ?? 0);
        }
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'network enumeration failed code=%{public}d', (error as BusinessError).code ?? 0);
    }
    NetBinder.lastCellular = cellOk;
    const wifi: connection.NetHandle | null = wifiOk ?? (lan ? wifiOther : null);
    if (wifi !== null) { await NetBinder.pin(wifi, 'Wi-Fi'); }
    else if (!lan && cellOk !== null) { await NetBinder.pin(cellOk, '蜂窝'); }
    else { await NetBinder.useSystemRoute(); }
  }

/** 判断服务器地址是否为局域网主机（内网 IPv4 / localhost / *.local / IPv6 回环）。域名一律视为公网 */
  private static isLanHost(url: string): boolean {
    const m: RegExpMatchArray | null = url.match(/^https?:\/\/(?:\[([^\]]+)\]|([^/:]+))(?::\d+)?(?:\/|$)/i);
    if (m === null) {
      return false;
    }
    const host: string = (m[1] || m[2]).toLowerCase();
    if (host === 'localhost' || host === '::1' || host.endsWith('.local') || host.startsWith('fc') && host.includes(':') || host.startsWith('fd') && host.includes(':') || /^fe[89ab]/.test(host) && host.includes(':')) {
      return true;
    }
    const parts: string[] = host.split('.');
    if (parts.length !== 4) {
      return false;
    }
    const seg: number[] = [0, 0, 0, 0];
    for (let i: number = 0; i < 4; i++) {
      if (!/^\d+$/.test(parts[i])) {
        return false;
      }
      seg[i] = Number(parts[i]);
      if (seg[i] > 255) { return false; }
    }
    if (seg[0] === 10 || seg[0] === 127) {
      return true;
    }
    if (seg[0] === 172 && seg[1] >= 16 && seg[1] <= 31) {
      return true;
    }
    if (seg[0] === 192 && seg[1] === 168) {
      return true;
    }
    if (seg[0] === 169 && seg[1] === 254) {
      return true;
    }
    return false;
  }

  /** For an Internet source, release failed Wi-Fi to the system unless verified cellular is available. */
  static bindFallback(serverUrl: string): Promise<void> {
    if (NetBinder.isLanHost(serverUrl)) { return NetBinder.bindBest(serverUrl); }
    return NetBinder.enqueue(async (): Promise<void> => {
      NetBinder.lastServer = serverUrl;
      if (NetBinder.bound.startsWith('Wi-Fi') && NetBinder.lastCellular !== null &&
        NetBinder.lastCellular.netId !== NetBinder.lostId) {
        await NetBinder.pin(NetBinder.lastCellular, '蜂窝');
      } else {
        await NetBinder.useSystemRoute(true);
      }
    });
  }
}
