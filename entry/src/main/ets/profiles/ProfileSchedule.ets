import { VpnProfile } from './ProfileStore';

const HOUR = 60 * 60 * 1000;
export const CHECK_MS = HOUR / 4;
export const MAX_INTERVAL_HOURS = 365 * 24;

// The Android 6.2.1 scheduler uses the provider's interval only when no
// override is set. Missing/invalid headers and legacy imports stay manual.
export function intervalFor(profile: VpnProfile): number {
  if (!profile.remote) {
    return 0;
  }
  const hours = profile.intervalHours === 0 ? (profile.serverHours ?? 0) : (profile.intervalHours ?? -1);
  return Number.isInteger(hours) && hours > 0 ? Math.min(hours, MAX_INTERVAL_HOURS) : 0;
}

export function isStale(profile: VpnProfile, now: number): boolean {
  const failedSince = profile.failedSince ?? 0;
  return profile.remote && failedSince > 0 && now - failedSince >= 72 * HOUR;
}

export function isDue(profile: VpnProfile, now: number): boolean {
  const hours = intervalFor(profile);
  return hours > 0 && !isStale(profile, now) && now >= profile.updatedAt + hours * HOUR &&
    now - (profile.lastAttempt ?? 0) >= CHECK_MS;
}

// Match v6's three-day window. An overdue subscription that was offline for
// weeks stops retrying on the first failed run. A manual refresh is always OK.
export function failureStart(profile: VpnProfile): number {
  return profile.updatedAt + intervalFor(profile) * HOUR;
}
