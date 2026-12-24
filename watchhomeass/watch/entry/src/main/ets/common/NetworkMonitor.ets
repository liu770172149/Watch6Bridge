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
  private activeGen: number = 0;

  start(onChange: (online: boolean) => void): void {
    this.listener = onChange;
    this.activeGen += 1;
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

  private isWatcherActive(conn: connection.NetConnection): boolean {
    return this.watchers.indexOf(conn) >= 0;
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
      this.refreshState();
    });
    conn.on('netLost', (net: connection.NetHandle): void => {
      if (!this.isWatcherActive(conn)) {
        return;
      }
      if (net.netId > 0 && net.netId === this.boundId) {
        this.lostId = net.netId;
        this.boundId = -1;
        const gen: number = this.activeGen;
        this.enqueue(async (): Promise<void> => {
          if (gen !== this.activeGen) {
            return;
          }
          await this.useSystemRoute(true);
          if (gen === this.activeGen && this.boundId <= 0) {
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
    this.binding = this.binding.then(work).catch((error: BusinessError): void => {
      hilog.warn(0x0001, TAG, 'route selection failed code=%{public}d', error?.code ?? 0);
    });
    return this.binding;
  }

  ensureRoute(): Promise<void> {
    const gen: number = this.activeGen;
    return this.enqueue(async (): Promise<void> => {
      if (gen !== this.activeGen) {
        return;
      }
      await this.selectBest(gen);
    });
  }

  private async useSystemRoute(force: boolean = false): Promise<void> {
    this.boundId = -1;
    if (force || this.pinned) {
      try {
        const handle: connection.NetHandle = await connection.getDefaultNet();
        handle.netId = 0;
        await connection.setAppNet(handle);
        hilog.info(0x0001, TAG, 'explicit network binding cleared');
      } catch (error) {
        hilog.warn(0x0001, TAG, 'clear app net failed code=%{public}d', (error as BusinessError)?.code ?? 0);
      }
      this.pinned = false;
    }
    this.refreshState();
  }

  private async pin(net: connection.NetHandle, label: string): Promise<void> {
    if (net.netId <= 0 || net.netId === this.lostId) {
      await this.useSystemRoute();
      return;
    }
    try {
      if (!this.pinned || this.boundId !== net.netId) {
        await connection.setAppNet(net);
        hilog.info(0x0001, TAG, 'bound to %{public}s', label);
      }
      this.pinned = true;
      this.boundId = net.netId;
      this.listener(true);
    } catch (error) {
      hilog.warn(0x0001, TAG, 'direct binding failed code=%{public}d', (error as BusinessError)?.code ?? 0);
      await this.useSystemRoute(true);
    }
  }

  private async selectBest(gen: number): Promise<void> {
    let wifiOk: connection.NetHandle | null = null;
    let cellOk: connection.NetHandle | null = null;
    try {
      const nets: connection.NetHandle[] = await connection.getAllNets();
      for (let i: number = 0; i < nets.length; i++) {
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
    if (gen !== this.activeGen) {
      return;
    }
    if (wifiOk !== null) {
      await this.pin(wifiOk, 'Wi-Fi');
    } else if (cellOk !== null) {
      await this.pin(cellOk, '蜂窝');
    } else {
      await this.useSystemRoute();
    }
  }

  refreshState(): void {
    if (this.pinned && this.boundId > 0 && this.boundId !== this.lostId) {
      this.listener(true);
      return;
    }
    try {
      const online: boolean = connection.hasDefaultNetSync();
      this.listener(online);
    } catch (_) {
      connection.getDefaultNet().then((net: connection.NetHandle): void => {
        this.listener(net !== undefined && net.netId > 0);
      }).catch((): void => {
        this.listener(false);
      });
    }
  }

  stop(): void {
    this.activeGen += 1;
    const old: connection.NetConnection[] = this.watchers;
    this.watchers = [];
    for (let i: number = 0; i < old.length; i++) {
      try {
        old[i].unregister((): void => {});
      } catch (_) {
        // Ignore cleanup errors.
      }
    }
  }
}
