import { connection } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'WatchHomeAssNet';

export class NetworkMonitor {
  private conn: connection.NetConnection | null = null;
  private listener: (online: boolean) => void = (): void => {};

  start(onChange: (online: boolean) => void): void {
    this.listener = onChange;
    this.refreshState();
    if (this.conn !== null) {
      return;
    }
    try {
      const netConn: connection.NetConnection = connection.createNetConnection();
      netConn.on('netAvailable', (): void => {
        this.listener(true);
      });
      netConn.on('netUnavailable', (): void => {
        this.listener(false);
      });
      netConn.on('netLost', (): void => {
        this.refreshState();
      });
      netConn.register((err: BusinessError): void => {
        if (err) {
          hilog.warn(0x0001, TAG, 'net register failed code=%{public}d', err.code);
        }
      });
      this.conn = netConn;
    } catch (error) {
      hilog.warn(0x0001, TAG, 'net monitor init failed code=%{public}d', (error as BusinessError).code ?? 0);
    }
  }

  refreshState(): void {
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
    if (this.conn === null) {
      return;
    }
    const old: connection.NetConnection = this.conn;
    this.conn = null;
    try {
      old.unregister((): void => {});
    } catch (_) {
      // Ignore cleanup errors.
    }
  }
}
