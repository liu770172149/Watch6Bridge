import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { CtxHolder } from '../common/CtxHolder';
import { NetBinder } from '../common/NetBinder';
import { AppConfig } from '../common/AppConfig';
import { playerModel } from '../common/PlayerModel';
import { MusicClient } from '../common/MusicClient';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    CtxHolder.ctx = this.context;
    try { this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET); } catch (error) {}
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');
    NetBinder.watch();
    NetBinder.bindBest().catch((): void => {});
    AppConfig.loadDeviceId(this.context).then((id: string): void => {
      AppStorage.setOrCreate('deviceId', id);
    }).catch((): void => {});
  }

  onDestroy(): void {
    NetBinder.unwatch();
    playerModel.stop().catch((): void => {});
    const server: string = AppStorage.get<string>('serverUrl') ?? '';
    const token: string = AppStorage.get<string>('accessToken') ?? '';
    if (AppStorage.get<boolean>('savedLogin') !== true && server.length > 0 && token.length > 0) {
      try { const client = new MusicClient(server); client.setToken(token); client.logout().catch((): void => {}); } catch (error) {}
    }
    AppStorage.setOrCreate('savedLogin', false);
    AppStorage.setOrCreate('accessToken', '');
    AppStorage.setOrCreate('userId', '');
    CtxHolder.ctx = null;
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // Main window is created, set main page for this ability
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', 'redacted');
        return;
      }
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
    });
  }

  onWindowStageDestroy(): void {
    // Main window is destroyed, release UI related resources
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    // 回前台时重新选网：后台期间 Wi-Fi/蓝牙连接状态可能已变化，避免继续走蓝牙代理
    NetBinder.bindBest().catch((): void => {});
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'onForeground');
  }

  onBackground(): void {
    playerModel.checkpoint();
    // Ability has back to background
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
  }
}
