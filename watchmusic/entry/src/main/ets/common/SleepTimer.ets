// -1: finish playing a track; 0: off; otherwise minutes.
export const SLEEP_OPTIONS: number[] = [0, -1, 15, 30, 45, 60];

export function sleepOptionLabel(mode: number): string {
  if (mode === 0) { return '关闭'; }
  if (mode === -1) { return '播完本曲'; }
  return String(mode) + ' 分钟';
}

export class SleepTimer {
  mode: number = 0;
  deadline: number = 0;

  set(mode: number, now: number): void {
    this.mode = SLEEP_OPTIONS.includes(mode) ? mode : 0;
    this.deadline = this.mode > 0 ? now + this.mode * 60000 : 0;
  }

  due(now: number, completed: boolean): boolean {
    return (this.mode === -1 && completed) || (this.mode > 0 && now >= this.deadline);
  }

  label(now: number): string {
    if (this.mode === 0) { return ''; }
    if (this.mode === -1) { return '本曲后停'; }
    return String(Math.max(0, Math.ceil((this.deadline - now) / 60000))) + 'm';
  }
}
