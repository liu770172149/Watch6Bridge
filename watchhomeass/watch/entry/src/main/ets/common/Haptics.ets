import { vibrator } from '@kit.SensorServiceKit';

export class Haptics {
  static tapConfirm(): void {
    try {
      vibrator.startVibration(
        { type: 'time', duration: 25 },
        { id: 0, usage: 'touch' }
      ).catch((): void => {
        // Silently degrade if device or permission disallows vibration.
      });
    } catch (_) {
      // Silent fallback on unsupported platforms.
    }
  }
}
