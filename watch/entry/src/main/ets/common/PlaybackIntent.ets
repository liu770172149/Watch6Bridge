/** Pure playback intent gate: stale async callbacks cannot start a stopped track. */
export class PlaybackIntent {
  private epoch: number = 0;
  private wanted: boolean = false;
  private interrupted: boolean = false;

  begin(): number {
    this.epoch += 1;
    this.wanted = true;
    this.interrupted = false;
    return this.epoch;
  }
  current(epoch: number): boolean { return epoch === this.epoch; }
  mayPlay(epoch: number): boolean { return this.current(epoch) && this.wanted && !this.interrupted; }
  wantsPlayback(): boolean { return this.wanted; }
  pause(): void { this.wanted = false; this.interrupted = false; }
  resume(): void { this.wanted = true; this.interrupted = false; }
  lost(epoch: number): boolean {
    if (!this.mayPlay(epoch)) { return false; }
    this.interrupted = true;
    return true;
  }
  available(epoch: number): boolean {
    if (!this.current(epoch) || !this.wanted || !this.interrupted) { return false; }
    this.interrupted = false;
    return true;
  }
  stop(): void { this.epoch += 1; this.pause(); }
}
