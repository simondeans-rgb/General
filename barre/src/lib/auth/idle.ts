/**
 * Signing out after a time without activity (hosted sign-in).
 *
 *   shared device   30 minutes, and when the browser closes (the session is
 *                   kept in sessionStorage: device-storage.ts)
 *   office roles    owners, administrators and Swayvo staff: 8 hours by
 *                   default, NEXT_PUBLIC_OFFICE_IDLE_MINUTES to change it
 *   everyone else   no limit beyond Supabase's own
 *
 * The time of the last activity is kept beside the session (so another tab's
 * activity counts, and a browser reopened the next morning signs out at
 * once). Pure: the clock and storage are passed in, so it is unit tested.
 */
export type KV = { getItem(k: string): string | null; setItem(k: string, v: string): void; removeItem(k: string): void };

export const SHARED_IDLE_MINUTES = 30;
export const OFFICE_IDLE_MINUTES = 8 * 60;
const MIN = 60_000;
export const LAST_ACTIVE_KEY = 'swayvo.last-active';
/** Activity is written at most this often (a busy page fires many events). */
export const TOUCH_EVERY_MS = 15_000;

/** NEXT_PUBLIC_OFFICE_IDLE_MINUTES, kept between 5 minutes and 7 days; otherwise the default. */
export function officeIdleMinutes(raw: string | undefined | null): number {
  const n = Number(raw);
  if (!raw || !Number.isFinite(n) || n <= 0) return OFFICE_IDLE_MINUTES;
  return Math.min(7 * 24 * 60, Math.max(5, Math.round(n)));
}

export const OFFICE_ROLES = ['owner', 'admin', 'platform'] as const;

/** How long without activity before signing out, in ms, or null for no limit. */
export function idleLimitMs(o: { shared: boolean; role: string | null | undefined; platform?: boolean; officeMinutes?: number }): number | null {
  const office = !!o.platform || (OFFICE_ROLES as readonly string[]).includes(o.role ?? '');
  const limits = [o.shared ? SHARED_IDLE_MINUTES : null, office ? (o.officeMinutes ?? OFFICE_IDLE_MINUTES) : null]
    .filter((x): x is number => x != null);
  return limits.length ? Math.min(...limits) * MIN : null;
}

/** "30 minutes", "8 hours", "1 hour 30 minutes". */
export function spell(ms: number): string {
  const total = Math.round(ms / MIN);
  const h = Math.floor(total / 60), m = total % 60;
  const part = (n: number, w: string) => `${n} ${w}${n === 1 ? '' : 's'}`;
  return [h ? part(h, 'hour') : '', m || !h ? part(m, 'minute') : ''].filter(Boolean).join(' ');
}

export class ActivityClock {
  private written = 0;
  constructor(private store: () => KV | null, private key = LAST_ACTIVE_KEY) {}

  last(): number | null {
    try {
      const v = Number(this.store()?.getItem(this.key));
      return Number.isFinite(v) && v > 0 ? v : null;
    } catch { return null; }
  }
  /** Something happened. Written at most every TOUCH_EVERY_MS unless forced. */
  touch(now: number, force = false) {
    if (!force && now - this.written < TOUCH_EVERY_MS) return;
    this.written = now;
    try { this.store()?.setItem(this.key, String(now)); } catch { /* not kept: the limit then runs from this page's load */ }
  }
  clear() {
    this.written = 0;
    try { this.store()?.removeItem(this.key); } catch { /* nothing kept */ }
  }
  /** Whether the limit has passed, and how long is left. No record yet counts as active now. */
  check(now: number, limitMs: number | null): { expired: boolean; remainingMs: number | null } {
    if (limitMs == null) return { expired: false, remainingMs: null };
    const last = this.last();
    if (last == null) { this.touch(now, true); return { expired: false, remainingMs: limitMs }; }
    const remaining = last + limitMs - now;
    return { expired: remaining <= 0, remainingMs: Math.max(0, remaining) };
  }
}
