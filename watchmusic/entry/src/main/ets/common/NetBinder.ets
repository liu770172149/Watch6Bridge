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
  private static capabilityTimer: number = -1;
  private static failedWifi: number = -1;
  private static avoidUntil: number = 0;
  private static refreshQueued: boolean = false;
  private static generation: number = 0;
  private static stopped: boolean = false;
  private static pinningId: number = -1;
  private static defaultWatch: connection.NetConnection | null = null;
  private static directWatch: connection.NetConnection | null = null;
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
    NetBinder.stopped = false;
    NetBinder.watchMissing();
  }

  private static watchMissing(): void {
    if (NetBinder.defaultWatch === null || !NetBinder.activeWatcher(NetBinder.defaultWatch)) {
      try {
        NetBinder.defaultWatch = connection.createNetConnection();
        NetBinder.subscribe(NetBinder.defaultWatch);
      } catch (error) {
        hilog.warn(0x0001, TAG, 'default network watch failed code=%{public}d', (error as BusinessError).code ?? 0);
      }
    }
    if (NetBinder.directWatch === null || !NetBinder.activeWatcher(NetBinder.directWatch)) {
      // A default-only watcher can miss our explicitly pinned Wi-Fi when BT is the OS default.
      try {
        const direct: connection.NetSpecifier = {
          netCapabilities: {
            bearerTypes: [connection.NetBearType.BEARER_WIFI, connection.NetBearType.BEARER_CELLULAR]
          }
        };
        NetBinder.directWatch = connection.createNetConnection(direct);
        NetBinder.subscribe(NetBinder.directWatch);
      } catch (error) {
        hilog.warn(0x0001, TAG, 'direct network watch failed code=%{public}d', (error as BusinessError).code ?? 0);
      }
    }
  }

  private static activeWatcher(conn: connection.NetConnection): boolean {
    return NetBinder.watchers.indexOf(conn) >= 0;
  }

  private static signalAvailable(conn: connection.NetConnection): void {
    if (NetBinder.activeWatcher(conn) && NetBinder.boundId > 0 &&
      NetBinder.boundId !== NetBinder.lostId) { NetBinder.onAvailable(); }
  }

  private static active(gen: number): boolean {
    return gen === NetBinder.generation && !NetBinder.stopped;
  }

  private static cooling(id: number): boolean {
    return id === NetBinder.failedWifi && Date.now() < NetBinder.avoidUntil;
  }

  private static refresh(conn: connection.NetConnection): void {
    if (NetBinder.refreshQueued) { return; }
    NetBinder.refreshQueued = true;
    NetBinder.enqueue(async (): Promise<void> => {
      NetBinder.refreshQueued = false;
      await NetBinder.selectBest();
    }).then((): void => { NetBinder.signalAvailable(conn); }).catch((): void => {});
  }

  private static subscribe(conn: connection.NetConnection): void {
    conn.on('netAvailable', (net: connection.NetHandle): void => {
      if (!NetBinder.activeWatcher(conn)) { return; }
      if (NetBinder.lostId === net.netId) { NetBinder.lostId = -1; }
      NetBinder.refresh(conn);
    });
    conn.on('netCapabilitiesChange', (_info: connection.NetCapabilityInfo): void => {
      if (!NetBinder.activeWatcher(conn)) { return; }
      // 固定窗口合并能力变化，持续抖动也不会无限推迟恢复。
      if (NetBinder.capabilityTimer >= 0) { return; }
      NetBinder.capabilityTimer = setTimeout((): void => {
        NetBinder.capabilityTimer = -1;
        if (NetBinder.activeWatcher(conn)) { NetBinder.refresh(conn); }
      }, 250);
    });
    conn.on('netLost', (net: connection.NetHandle): void => {
      if (!NetBinder.activeWatcher(conn) || net.netId === NetBinder.lostId ||
        (net.netId !== NetBinder.boundId && net.netId !== NetBinder.pinningId)) { return; }
      NetBinder.lostId = net.netId;
      NetBinder.boundId = -1;
      NetBinder.onLost();
      NetBinder.enqueue(async (): Promise<void> => {
        if (!NetBinder.activeWatcher(conn) || NetBinder.boundId > 0) { return; }
        // Binding to a returned default handle is still a pin; explicitly release the old one first.
        await NetBinder.useSystemRoute();
        if (NetBinder.activeWatcher(conn) && NetBinder.boundId <= 0) { await NetBinder.selectBest(); }
      }).then((): void => { NetBinder.signalAvailable(conn); }).catch((): void => {});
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
    if (NetBinder.capabilityTimer >= 0) {
      clearTimeout(NetBinder.capabilityTimer);
      NetBinder.capabilityTimer = -1;
    }
    NetBinder.failedWifi = -1;
    NetBinder.stopped = true;
    NetBinder.generation++;
    NetBinder.refreshQueued = false;
    NetBinder.defaultWatch = null;
    NetBinder.directWatch = null;
    NetBinder.lastServer = '';
    NetBinder.lastCellular = null;
    NetBinder.lostId = -1;
    NetBinder.onLost = (): void => {};
    NetBinder.onAvailable = (): void => {};
    const watchers = NetBinder.watchers;
    NetBinder.watchers = [];
    for (const conn of watchers) {
      try { conn.unregister((_error: BusinessError): void => {}); } catch (error) {}
    }
    // 不跳过旧代际的清理，即使新窗口已经开始监听。
    NetBinder.binding = NetBinder.binding.then(async (): Promise<void> => {
      NetBinder.boundId = -1;
      NetBinder.bound = '未绑定';
      NetBinder.lastCellular = null;
      if (NetBinder.pinned) { await NetBinder.clearPin(); }
    }).catch((error: BusinessError): void => {
      hilog.warn(0x0001, TAG, 'network cleanup failed code=%{public}d', error?.code ?? 0);
    });
  }

  private static enqueue(work: () => Promise<void>): Promise<void> {
    const gen: number = NetBinder.generation;
    const result: Promise<void> = NetBinder.binding.then(async (): Promise<void> => {
      if (NetBinder.stopped || gen !== NetBinder.generation) { throw new Error('网络任务已结束'); }
      await work();
      if (!NetBinder.active(gen)) { throw new Error('网络任务已结束'); }
    });
    NetBinder.binding = result.catch((error: BusinessError): void => {
      if (gen !== NetBinder.generation || NetBinder.stopped) { return; }
      NetBinder.boundId = -1;
      NetBinder.bound = '无网络';
      hilog.warn(0x0001, TAG, 'route selection failed code=%{public}d', error.code ?? 0);
    });
    return result;
  }

  static bindBest(serverUrl?: string): Promise<void> {
    if (!NetBinder.stopped && NetBinder.watchers.length < 2) { NetBinder.watchMissing(); }
    return NetBinder.enqueue(async (): Promise<void> => {
      if (serverUrl !== undefined && serverUrl !== NetBinder.lastServer) {
        NetBinder.failedWifi = -1;
        NetBinder.lastServer = serverUrl;
      }
      await NetBinder.selectBest();
    });
  }

  private static async clearPin(): Promise<void> {
    NetBinder.pinned = true;
    // Use the SDK's NetHandle (it is not just a structural { netId } object).
    const handle: connection.NetHandle = await connection.getDefaultNet();
    handle.netId = 0;
    await connection.setAppNet(handle);
    NetBinder.pinned = false;
    hilog.info(0x0001, TAG, 'explicit network binding cleared');
  }

  private static async useSystemRoute(force: boolean = false): Promise<void> {
    const gen: number = NetBinder.generation;
    NetBinder.boundId = -1;
    NetBinder.bound = '无网络';
    if (force || NetBinder.pinned) {
      await NetBinder.clearPin();
    }
    if (!NetBinder.active(gen)) { return; }
    const route: connection.NetHandle = await connection.getDefaultNet();
    if (!NetBinder.active(gen) || (route !== undefined && NetBinder.cooling(route.netId))) { return; }
    if (route !== undefined && route.netId > 0 && route.netId !== NetBinder.lostId) {
      const caps = await connection.getNetCapabilities(route);
      if (!NetBinder.active(gen) || route.netId === NetBinder.lostId) { return; }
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
    const gen: number = NetBinder.generation;
    if (net.netId <= 0 || net.netId === NetBinder.lostId) {
      await NetBinder.useSystemRoute();
      return;
    }
    try {
      if (!NetBinder.pinned || NetBinder.boundId !== net.netId) {
        NetBinder.pinningId = net.netId;
        await connection.setAppNet(net);
      }
    } catch (error) {
      const code: number = (error as BusinessError).code ?? 0;
      hilog.warn(0x0001, TAG, 'direct binding failed code=%{public}d', code);
      if (NetBinder.active(gen)) { await NetBinder.useSystemRoute(true); }
      else { await NetBinder.clearPin(); }
      return;
    } finally {
      NetBinder.pinningId = -1;
    }
    NetBinder.pinned = true;
    if (!NetBinder.active(gen) || net.netId === NetBinder.lostId) {
      NetBinder.boundId = -1;
      await NetBinder.clearPin();
      return;
    }
    NetBinder.boundId = net.netId;
    NetBinder.bound = label;
    hilog.info(0x0001, TAG, 'bound to %{public}s', label);
  }

  private static async selectBest(): Promise<void> {
    const gen: number = NetBinder.generation;
    const lan: boolean = NetBinder.isLanHost(NetBinder.lastServer);
    let wifiOk: connection.NetHandle | null = null;
    let wifiOther: connection.NetHandle | null = null;
    let cellOk: connection.NetHandle | null = null;
    try {
      for (const net of await connection.getAllNets()) {
        if (!NetBinder.active(gen)) { return; }
        if (net.netId <= 0 || net.netId === NetBinder.lostId || (!lan && NetBinder.cooling(net.netId))) { continue; }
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
    if (!NetBinder.active(gen)) { return; }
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
      if (NetBinder.bound.startsWith('Wi-Fi') && NetBinder.boundId > 0) {
        NetBinder.failedWifi = NetBinder.boundId;
        NetBinder.avoidUntil = Date.now() + 30000;
      }
      if (NetBinder.bound.startsWith('Wi-Fi') && NetBinder.lastCellular !== null &&
        NetBinder.lastCellular.netId !== NetBinder.lostId) {
        await NetBinder.pin(NetBinder.lastCellular, '蜂窝');
      } else {
        await NetBinder.useSystemRoute(true);
      }
    });
  }
}
