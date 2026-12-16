/** Convert between absolute track time and a server-offset media timeline. */
export function mediaSeekPosition(ms: number, offset: number, duration: number): number {
  if (!Number.isFinite(ms) || !Number.isFinite(offset) || ms < 0 || offset < 0 || ms < offset) { return -1; }
  const target: number = duration > 0 ? Math.min(ms, duration) : ms;
  return target >= offset ? Math.round(target - offset) : -1;
}
export function preferredDuration(reported: number, metadata: number, offset: number): number {
  if (Number.isFinite(metadata) && metadata > 0) { return metadata; }
  return Number.isFinite(reported) && reported > 0 ? reported + Math.max(0, offset) : 0;
}
export function retryAllowed(count: number, max: number): boolean {
  return count >= 0 && count < max;
}

/** Count every automatic retry, including the zero-progress case. */
export class RetryBudget {
  private count: number = 0;
  begin(automatic: boolean): void { if (!automatic) { this.count = 0; } }
  consume(max: number): boolean {
    if (!retryAllowed(this.count, max)) { return false; }
    this.count += 1;
    return true;
  }
  used(): number { return this.count; }
}
