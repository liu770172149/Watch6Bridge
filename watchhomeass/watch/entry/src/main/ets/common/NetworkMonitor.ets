import { connection } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'WatchHomeAssNet';

/**
 * Monitors connectivity and prefers a validated direct Wi-Fi / Cellular route
 * over Bluetooth tethering (wearabledistributednet), falling back cleanly to
 * the OS default route when no validated direct route is available.
 */
export class NetworkMonitor {
  private watchers: connection.NetConnection[] = [];
  private listener: (online: boolean) => void = (): void => {};
  private binding: Promise<void> = Promise.resolve();
  private boundId: number = -1;
  private lostId: number = -1;
  private pinned: boolean = false;
  private pinningId: number = -1;
  private active: boolean = false;
  private activeGen: number = 0;

  start(onChange: (online: boolean) => void): void {
    this.listener = onChange;
    if (!this.active) {
      this.active = true;
      this.activeGen += 1;
      this.lostId = -1;
    }
    this.refreshState();
    if (this.watchers.length === 0) {
      try {
        this.subscribe(connection.createNetConnection());
      } catch (error) {
        hilog.warn(0x0001, TAG, 'default net watch failed code=%{public}d', (error as BusinessError).code ?? 0);
      }
      // A default-only watcher can miss Wi-Fi/Cellular when Bluetooth is the OS default.
      try {
        const direct: connection.NetSpecifier = {
          netCapabilities: {
            bearerTypes: [connection.NetBearType.BEARER_WIFI, connection.NetBearType.BEARER_CELLULAR]
          }
        };
        this.subscribe(connection.createNetConnection(direct));
      } catch (error) {
        hilog.warn(0x0001, TAG, 'direct net watch failed code=%{public}d', (error as BusinessError).code ?? 0);
      }
    }
    this.ensureRoute().catch((): void => {});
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
      if (this.lostId === net.netId) {
        this.lostId = -1;
      }
      this.ensureRoute().catch((): void => {});
    });
    conn.on('netCapabilitiesChange', (_info: connection.NetCapabilityInfo): void => {
      if (!this.isWatcherActive(conn)) {
        return;
      }
      this.ensureRoute().catch((): void => {});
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
      if (net.netId > 0 && (net.netId === this.boundId || net.netId === this.pinningId)) {
        this.lostId = net.netId;
        this.boundId = -1;
        this.refreshState();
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
    const gen: number = this.activeGen;
    return this.enqueue(async (): Promise<void> => {
      if (!this.isActive(gen)) {
        return;
      }
      await this.selectBest(gen);
    });
  }

  private async useSystemRoute(gen: number, force: boolean = false): Promise<void> {
    this.boundId = -1;
    if (force || this.pinned) {
      // 未确认解绑前保留绑定标记；下一次选路/退出仍会重试。
      this.pinned = true;
      try {
        const handle: connection.NetHandle = await connection.getDefaultNet();
        handle.netId = 0;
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
    try {
      if (!this.pinned || this.boundId !== net.netId) {
        this.pinningId = net.netId;
        await connection.setAppNet(net);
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
    this.boundId = net.netId;
    this.listener(true);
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
        if (net.netId <= 0 || net.netId === this.lostId) {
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
    if (this.pinned) {
      this.listener(this.boundId > 0 && this.boundId !== this.lostId);
      return;
    }
    try {
      const online: boolean = connection.hasDefaultNetSync();
      this.listener(online);
    } catch (_) {
      connection.getDefaultNet().then((net: connection.NetHandle): void => {
        if (this.isActive(gen)) {
          this.listener(net !== undefined && net.netId > 0);
        }
      }).catch((): void => {
        if (this.isActive(gen)) {
          this.listener(false);
        }
      });
    }
  }

  stop(): void {
    this.active = false;
    this.activeGen += 1;
    this.boundId = -1;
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
