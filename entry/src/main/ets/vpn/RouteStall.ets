// Counter categories from native/go/stats.go. A DNS failure can also
// overwrite lastError, so only consider it when new proxy dials failed.
const TIMEOUT = 1;
const NO_ROUTE = 6;
const MAX_SAMPLE_GAP_MS = 6000;
const FAILURE_WINDOW_MS = 12000;
const RECHECK_INTERVAL_MS = 30000;

// Request a check of the existing path. This is not proof of a failed node.
export class RouteStall {
  private lastSample: number = -1;
  private answered: number = 0;
  private failures: number = 0;
  private hintAt: number = -1;
  private hintCode: number = 0;
  private nextCheck: number = 0;

  reset(): void {
    this.lastSample = -1;
    this.hintAt = -1;
    this.nextCheck = 0;
  }

  sample(now: number, answered: number, failures: number, lastError: number): boolean {
    if (!Number.isFinite(now) || now < 0 || !Number.isSafeInteger(answered) || answered < 0 ||
      !Number.isSafeInteger(failures) || failures < 0) {
      this.lastSample = -1;
      return false;
    }
    if (now < this.lastSample) {
      this.reset();
    }
    // A counter reset, a reply (even alongside failures), or a long gap
    // while suspended invalidates evidence from the previous interval.
    const continuous = this.lastSample >= 0 && now > this.lastSample && now - this.lastSample <= MAX_SAMPLE_GAP_MS &&
      answered === this.answered && failures >= this.failures;
    const failed = failures > this.failures;
    this.lastSample = now;
    this.answered = answered;
    this.failures = failures;
    if (!continuous || now < this.nextCheck) {
      this.hintAt = -1;
      return false;
    }
    if (!failed || (lastError !== NO_ROUTE && lastError !== TIMEOUT)) {
      return false;
    }
    // Count distinct sampling intervals, never the size of a burst. Allow
    // a timeout on either side of an unreachable route, but not two timeouts.
    if (this.hintAt >= 0 && now - this.hintAt <= FAILURE_WINDOW_MS &&
      (lastError === NO_ROUTE || this.hintCode === NO_ROUTE)) {
      this.hintAt = -1;
      this.nextCheck = now + RECHECK_INTERVAL_MS;
      return true;
    }
    this.hintAt = now;
    this.hintCode = lastError;
    return false;
  }
}
