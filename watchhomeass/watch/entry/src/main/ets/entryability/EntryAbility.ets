import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CtxHolder } from '../common/CtxHolder';
import { appController } from '../common/AppController';

const DOMAIN: number = 0x0001;
const TAG: string = 'WatchHomeAss';

export default class EntryAbility extends UIAbility {
  onCreate(_want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    CtxHolder.ctx = this.context;
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    } catch (_) {
      // Ignore if color mode override is unavailable.
    }
    hilog.info(DOMAIN, TAG, 'EntryAbility onCreate');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (err: BusinessError): void => {
      if (err && err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed code=%{public}d', err.code);
        return;
      }
      appController.bootstrap().catch((): void => {
        AppStorage.setOrCreate('stage', 'pair');
      });
    });
  }

  onForeground(): void {
    appController.onForeground();
  }

  onBackground(): void {
    appController.onBackground();
  }

  onDestroy(): void {
    appController.onDestroy();
    CtxHolder.ctx = null;
  }
}
