import { UIAbility } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0000;
const TAG: string = 'Watch6Bridge';

export default class EntryAbility extends UIAbility {
  onWindowStageCreate(stage: window.WindowStage): void {
    stage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed, code=%{public}d', err.code);
        return;
      }
      hilog.info(DOMAIN, TAG, 'home loaded');
    });
  }

  onForeground(): void {
    hilog.info(DOMAIN, TAG, 'foreground');
  }

  onBackground(): void {
    hilog.info(DOMAIN, TAG, 'background');
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, 'destroy');
  }
}
