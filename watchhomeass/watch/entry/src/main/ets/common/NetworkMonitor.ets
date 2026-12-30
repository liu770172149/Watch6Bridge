import { connection } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'WatchHomeAssNet';
const ROUTE_COOLDOWN_MS: number = 10000;
const CAP_DEBOUNCE_MS: number = 200;

/**
 * Monitors connectivity and prefers a validated direct Wi-Fi / Cellular route
 * over Bluetooth tethering (wearabledistributednet), falling back cleanly to
 * the OS default route when no validated direct route is available.
 */
export class NetworkMonitor {
  private watchers: connection.NetConnection[] = [];
  private defaultWatch: connection.NetConnection | null = null;
  private directWatch: connection.NetConnection | null = null;
  private pending: Promise<void> | null = null;
  private stateVersion: number = 0;
  private failedUntil: Map<number, number> = new Map<number, number>();
  private listener: (online: boolean) => void = (): void => {};
  private routeReadyListener: () => void = (): void => {};
  private boundLostListener: () => void = (): void => {};
  private binding: Promise<void> = Promise.resolve();
  private boundId: number = -1;
  private lostId: number = -1;
  private pinned: boolean = false;
  private pinningId: number = -1;
  private unbindHandle: connection.NetHandle | null = null;
  private capabilityTimer: number = -1;
  private active: boolean = false;
  private activeGen: number = 0;

  setOnBoundLost(cb: () => void): void {
    this.boundLostListener = cb;
  }

  start(onChange: (online: boolean) => void, onRouteReady?: () => void): void {
    this.listener = onChange;
    this.routeReadyListener = onRouteReady !== undefined ? onRouteReady : (): void => {};
    if (!this.active) {
      this.active = true;
      this.activeGen += 1;
      this.lostId = -1;
      this.failedUntil.clear();
    }
    this.refreshState();
    this.ensureRoute().catch((): void => {});
  }

  private watchMissing(): void {
    if (this.defaultWatch === null || this.watchers.indexOf(this.defaultWatch) < 0) {
      try {
        this.defaultWatch = connection.createNetConnection();
        this.subscribe(this.defaultWatch);
      } catch (error) {
        hilog.warn(0x0001, TAG, 'default net watch failed code=%{public}d', (error as BusinessError).code ?? 0);
      }
    }
    if (this.directWatch === null || this.watchers.indexOf(this.directWatch) < 0) {
      // A default-only watcher can miss Wi-Fi/Cellular when Bluetooth is the OS default.
      try {
        const direct: connection.NetSpecifier = {
          netCapabilities: {
            bearerTypes: [connection.NetBearType.BEARER_WIFI, connection.NetBearType.BEARER_CELLULAR]
          }
        };
        this.directWatch = connection.createNetConnection(direct);
        this.subscribe(this.directWatch);
      } catch (error) {
        hilog.warn(0x0001, TAG, 'direct net watch failed code=%{public}d', (error as BusinessError).code ?? 0);
      }
    }
  }

  private isActive(gen: number): boolean {
    return this.active && gen === this.activeGen;
  }

  private isWatcherActive(conn: connection.NetConnection): boolean {
    return this.active && this.watchers.indexOf(conn) >= 0;
  }

  private subscribe(conn: connection.NetConnection): void {
    conn.on('netAvailable', (net: connection.NetHandle): void => {
      if (!this.isWatcherActive(conn)) {
        return;
      }
      if (net.netId > 0) {
        if (this.lostId === net.netId) {
          this.lostId = -1;
        }
        this.failedUntil.delete(net.netId);
      }
      this.ensureRoute().catch((): void => {});
    });
    conn.on('netCapabilitiesChange', (info: connection.NetCapabilityInfo): void => {
      if (!this.isWatcherActive(conn)) {
        return;
      }
      if (info !== undefined && info.netHandle !== undefined && info.netHandle.netId > 0) {
        const caps: connection.NetCap[] = info.netCap?.networkCap ?? [];
        if (caps.indexOf(connection.NetCap.NET_CAPABILITY_VALIDATED) >= 0) {
          this.failedUntil.delete(info.netHandle.netId);
        }
      }
      if (this.boundId <= 0) {
        this.ensureRoute().catch((): void => {});
        return;
      }
      if (this.capabilityTimer >= 0) {
        return;
      }
      this.capabilityTimer = setTimeout((): void => {
        this.capabilityTimer = -1;
        if (this.isWatcherActive(conn)) {
          this.ensureRoute().catch((): void => {});
        }
      }, CAP_DEBOUNCE_MS);
    });
    conn.on('netUnavailable', (): void => {
      if (!this.isWatcherActive(conn)) {
        return;
      }
      this.ensureRoute().catch((): void => {});
    });
    conn.on('netLost', (net: connection.NetHandle): void => {
      if (!this.isWatcherActive(conn)) {
        return;
      }
      if (net.netId > 0) {
        this.failedUntil.delete(net.netId);
      }
      if (net.netId > 0 && (net.netId === this.boundId || net.netId === this.pinningId)) {
        this.lostId = net.netId;
        this.boundId = -1;
        this.refreshState();
        // 立刻通知中止旧线路在途只读 GET，避免串行队列干等 TCP 超时。
        this.boundLostListener();
        const gen: number = this.activeGen;
        this.enqueue(async (): Promise<void> => {
          if (!this.isActive(gen)) {
            return;
          }
          // 若前一个任务已成功切到其他网络，不再清除新绑定。
          if (this.boundId > 0 && this.boundId !== this.lostId) {
            return;
          }
          await this.useSystemRoute(gen);
          if (this.isActive(gen) && this.boundId <= 0) {
            await this.selectBest(gen);
          }
        }).catch((): void => {});
      } else {
        this.refreshState();
      }
    });
    this.watchers.push(conn);
    try {
      conn.register((err: BusinessError): void => {
        if (err) {
          this.watchers = this.watchers.filter((w: connection.NetConnection): boolean => w !== conn);
          hilog.warn(0x0001, TAG, 'net register failed code=%{public}d', err.code);
        }
      });
    } catch (error) {
      this.watchers = this.watchers.filter((w: connection.NetConnection): boolean => w !== conn);
      hilog.warn(0x0001, TAG, 'net register threw code=%{public}d', (error as BusinessError).code ?? 0);
    }
  }

  private enqueue(work: () => Promise<void>): Promise<void> {
    const result: Promise<void> = this.binding.then(work);
    // 单次失败报告给当前调用者，但不阻断后续选路/解绑。
    this.binding = result.catch((error: BusinessError): void => {
      hilog.warn(0x0001, TAG, 'route selection failed code=%{public}d', error?.code ?? 0);
    });
    return result;
  }

  ensureRoute(): Promise<void> {
    if (!this.active) { return Promise.resolve(); }
    this.watchMissing();
    if (this.pending !== null) { return this.pending; }
    const gen: number = this.activeGen;
    const task: Promise<void> = this.enqueue(async (): Promise<void> => {
      if (!this.isActive(gen)) { return; }
      this.pending = null;
      await this.selectBest(gen);
    });
    this.pending = task;
    return task;
  }

  // 选路与 HTTP 共用队列，避免请求途中切换应用绑定。取消后的排队请求不得发出。
  runRequest<T>(work: () => Promise<T>): Promise<T> {
    const gen: number = this.activeGen;
    const result: Promise<T> = this.binding.then(async (): Promise<T> => {
      if (!this.isActive(gen)) { throw new Error('请求已取消'); }
      return await work();
    });
    this.binding = result.then((): void => {}, (): void => {});
    return result;
  }

  // 系统验证通过不代表该线路能访问网关。仅在读取传输失败后暂避当前直连。
  avoidFailedRoute(): void {
    if (this.pinned && this.boundId > 0) {
      const now: number = Date.now();
      this.failedUntil.forEach((until: number, id: number): void => {
        if (until <= now) { this.failedUntil.delete(id); }
      });
      this.failedUntil.set(this.boundId, now + ROUTE_COOLDOWN_MS);
    }
  }

  // 只限制自动重试。系统默认仍可能指向刚才失败的直连，手动刷新仍可发起首次请求。
  async onFailedRoute(): Promise<boolean> {
    if (this.failedUntil.size === 0) { return false; }
    let id: number = this.boundId;
    if (!this.pinned) {
      try {
        const net: connection.NetHandle = await connection.getDefaultNet();
        id = net.netId;
      } catch (_) {
        return false;
      }
    }
    return (this.failedUntil.get(id) ?? 0) > Date.now();
  }

  private async resolveUnbindHandle(): Promise<connection.NetHandle | null> {
    try {
      const def: connection.NetHandle = await connection.getDefaultNet();
      if (def !== undefined && def !== null) {
        return def;
      }
    } catch (_) {
      // Wi-Fi 切换瞬间系统可能暂时无默认网，回退枚举或使用缓存的 SDK NetHandle。
    }
    try {
      const nets: connection.NetHandle[] = await connection.getAllNets();
      if (nets.length > 0 && nets[0] !== undefined && nets[0] !== null) {
        return nets[0];
      }
    } catch (_) {
      // Ignore enumeration failure and try cached handle.
    }
    return this.unbindHandle;
  }

  private async useSystemRoute(gen: number, force: boolean = false): Promise<void> {
    this.boundId = -1;
    if (force || this.pinned) {
      // 未确认解绑前保留绑定标记；下一次选路/退出仍会重试。
      this.pinned = true;
      try {
        const handle: connection.NetHandle | null = await this.resolveUnbindHandle();
        if (handle === null) {
          throw new Error('no sdk handle');
        }
        handle.netId = 0;
        this.unbindHandle = handle;
        await connection.setAppNet(handle);
        this.pinned = false;
        hilog.info(0x0001, TAG, 'explicit network binding cleared');
      } catch (error) {
        hilog.warn(0x0001, TAG, 'clear app net failed code=%{public}d', (error as BusinessError)?.code ?? 0);
        if (this.isActive(gen)) {
          this.listener(false);
        }
        throw new Error('网络解绑失败，请刷新重试');
      }
    }
    if (this.isActive(gen)) {
      this.refreshState();
    }
  }

  private async pin(net: connection.NetHandle, label: string, gen: number): Promise<void> {
    if (!this.isActive(gen)) {
      return;
    }
    if (net.netId <= 0 || net.netId === this.lostId) {
      await this.useSystemRoute(gen);
      return;
    }
    const prevPinned: boolean = this.pinned;
    const prevBoundId: number = this.boundId;
    try {
      if (!this.pinned || this.boundId !== net.netId) {
        this.pinningId = net.netId;
        await connection.setAppNet(net);
        if (this.unbindHandle === null) {
          this.unbindHandle = net;
        }
        hilog.info(0x0001, TAG, 'bound to %{public}s', label);
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'direct binding failed code=%{public}d', (error as BusinessError)?.code ?? 0);
      await this.useSystemRoute(gen, true);
      return;
    } finally {
      this.pinningId = -1;
    }
    // 记录实际绑定；若旧代际系统调用已开始，stop() 的串行清理会随后执行。
    this.pinned = true;
    if (!this.isActive(gen)) {
      this.boundId = -1;
      return;
    }
    if (net.netId === this.lostId) {
      await this.useSystemRoute(gen);
      return;
    }
    this.stateVersion += 1;
    this.boundId = net.netId;
    this.listener(true);
    if (!prevPinned || prevBoundId !== net.netId) {
      this.routeReadyListener();
    }
  }

  private async selectBest(gen: number): Promise<void> {
    let wifiOk: connection.NetHandle | null = null;
    let cellOk: connection.NetHandle | null = null;
    try {
      const nets: connection.NetHandle[] = await connection.getAllNets();
      for (let i: number = 0; i < nets.length; i++) {
        if (!this.isActive(gen)) {
          return;
        }
        const net: connection.NetHandle = nets[i];
        if (net.netId <= 0 || net.netId === this.lostId ||
          (this.failedUntil.get(net.netId) ?? 0) > Date.now()) {
          continue;
        }
        try {
          const caps = await connection.getNetCapabilities(net);
          const valid: boolean = (caps.networkCap ?? []).indexOf(connection.NetCap.NET_CAPABILITY_VALIDATED) >= 0;
          if (!valid) {
            continue;
          }
          if (caps.bearerTypes.indexOf(connection.NetBearType.BEARER_WIFI) >= 0 && wifiOk === null) {
            wifiOk = net;
            break;
          } else if (caps.bearerTypes.indexOf(connection.NetBearType.BEARER_CELLULAR) >= 0 && cellOk === null) {
            cellOk = net;
          }
        } catch (error) {
          hilog.warn(0x0001, TAG, 'net caps unavailable code=%{public}d', (error as BusinessError)?.code ?? 0);
        }
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'net enumeration failed code=%{public}d', (error as BusinessError)?.code ?? 0);
    }
    if (!this.isActive(gen)) {
      return;
    }
    if (wifiOk !== null) {
      await this.pin(wifiOk, 'Wi-Fi', gen);
    } else if (cellOk !== null) {
      await this.pin(cellOk, '蜂窝', gen);
    } else {
      await this.useSystemRoute(gen);
    }
  }

  refreshState(): void {
    if (!this.active) {
      return;
    }
    const gen: number = this.activeGen;
    const version: number = ++this.stateVersion;
    if (this.pinned) {
      this.listener(this.boundId > 0 && this.boundId !== this.lostId);
      return;
    }
    try {
      const online: boolean = connection.hasDefaultNetSync();
      this.listener(online);
    } catch (_) {
      connection.getDefaultNet().then((net: connection.NetHandle): void => {
        if (this.isActive(gen) && !this.pinned && this.stateVersion === version) {
          this.listener(net !== undefined && net.netId > 0);
        }
      }).catch((): void => {
        if (this.isActive(gen) && !this.pinned && this.stateVersion === version) {
          this.listener(false);
        }
      });
    }
  }

  stop(): void {
    if (this.capabilityTimer >= 0) {
      clearTimeout(this.capabilityTimer);
      this.capabilityTimer = -1;
    }
    this.pending = null;
    this.defaultWatch = null;
    this.directWatch = null;
    this.active = false;
    this.activeGen += 1;
    this.boundId = -1;
    this.failedUntil.clear();
    this.routeReadyListener = (): void => {};
    const old: connection.NetConnection[] = this.watchers;
    this.watchers = [];
    for (let i: number = 0; i < old.length; i++) {
      try {
        old[i].unregister((): void => {});
      } catch (_) {
        // Ignore cleanup errors.
      }
    }
    // 与所有选路串行：即使 setAppNet 在 stop 后才返回，也会随后解绑。
    const gen: number = this.activeGen;
    this.enqueue(async (): Promise<void> => {
      await this.useSystemRoute(gen);
    }).catch((): void => {});
  }
}
