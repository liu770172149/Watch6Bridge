import { vibrator } from '@kit.SensorServiceKit';

export class Haptics {
  static tapConfirm(): void {
    try {
      const effect: vibrator.VibrateTime = { type: 'time', duration: 25 };
      const attr: vibrator.VibrateAttribute = { id: 0, usage: 'touch' };
      vibrator.startVibration(effect, attr).catch((): void => {
        // Silently degrade if device or permission disallows vibration.
      });
    } catch (_) {
      // Silent fallback on unsupported platforms.
    }
  }
}
