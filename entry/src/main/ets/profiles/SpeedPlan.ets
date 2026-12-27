export interface SpeedPlan {
  direction: string;
  size: number;
  mask?: string;
  fastest?: number[];
}

export interface SpeedSelection {
  plan: SpeedPlan;
  count: number;
  total: number;
}

// v6.2.1 measures the fastest responding members by ping. Zero limits
// and limits covering the entire list test every eligible entry.
export function planSpeed(index: number, count: number, candidates: number[], delays: number[],
  direction: string, size: number, limit: number): SpeedSelection {
  const plan: SpeedPlan = { direction: direction, size: size };
  let n = 1;
  if (index < 0) {
    if (limit > 0 && limit < candidates.length) {
      plan.fastest = candidates.filter((i: number): boolean => delays[i] > 0 && delays[i] < 65000)
        .sort((a: number, b: number): number => delays[a] - delays[b] || a - b).slice(0, limit);
      n = plan.fastest.length;
    } else {
      const mask: string[] = new Array<string>(count).fill('0');
      candidates.forEach((i: number): void => { mask[i] = '1'; });
      plan.mask = mask.join('');
      n = candidates.length;
    }
  }
  return { plan: plan, count: n, total: n * size * (direction === 'both' ? 2 : 1) };
}

export function speedText(n: number): string {
  return n < 1024 ? n + ' MB' : (n / 1024).toFixed(1) + ' GB';
}

export function isUnreadable(kind: string, invalid: number[], i: number): boolean {
  return /^invalid(?:$|[:\s])/i.test(kind) || invalid.includes(i);
}

export function signalBars(delay: number): number {
  return delay <= 0 ? 0 : delay < 300 ? 3 : delay < 800 ? 2 : 1;
}

export function compareSpeeds(a: number, b: number, values: number[], fresh?: number[]): number {
  const x = values[a] || 0;
  const y = values[b] || 0;
  const tx = x <= 0 ? 2 : ((fresh?.[a] ?? 0) > 0 ? 0 : 1);
  const ty = y <= 0 ? 2 : ((fresh?.[b] ?? 0) > 0 ? 0 : 1);
  return tx - ty || (tx === 2 ? 0 : y - x);
}
