/**
 * Where this device keeps the Supabase sign-in (hosted).
 *
 * Normally localStorage: the person stays signed in. On a shared device
 * (ticked on /signin) sessionStorage instead, so closing the browser signs
 * them out, together with a 30-minute inactivity limit (idle.ts).
 *
 * Supabase's PKCE code verifier always goes to localStorage: an emailed link
 * often opens in a new tab, which cannot see this tab's sessionStorage.
 * For the same reason "shared device" for an emailed link travels as a
 * short-lived note in localStorage, adopted by the tab the link opens in.
 * Pure (storages passed in), so it is unit tested.
 */
import type { KV } from './idle';

export const SHARED_FLAG = 'swayvo.shared-device';
export const SHARED_PENDING = 'swayvo.shared-pending';
const PENDING_FOR_MS = 2 * 60 * 60_000;

const verifier = (k: string) => k.includes('code-verifier');

export type DeviceStorage = {
  getItem(k: string): string | null;
  setItem(k: string, v: string): void;
  removeItem(k: string): void;
  shared(): boolean;
  /** Choose before signing in. Moves a sign-in already kept to the other place. */
  setShared(on: boolean, keys?: string[]): void;
  /** An emailed link is on its way: remember the choice for the tab it opens. */
  markPending(on: boolean, now: number): void;
  /** In the tab an emailed link opened: take up the choice if it is recent. */
  adoptPending(now: number): boolean;
};

export function deviceStorage(local: () => KV | null, session: () => KV | null): DeviceStorage {
  const safe = <T>(fn: () => T, fallback: T): T => { try { return fn(); } catch { return fallback; } };
  const shared = () => safe(() => session()?.getItem(SHARED_FLAG) === '1', false);
  const self: DeviceStorage = {
    getItem: k => safe(() => verifier(k) ? local()?.getItem(k) ?? null : session()?.getItem(k) ?? local()?.getItem(k) ?? null, null),
    setItem: (k, v) => safe(() => {
      if (verifier(k)) { local()?.setItem(k, v); return; }
      if (shared()) { session()?.setItem(k, v); local()?.removeItem(k); }
      else { local()?.setItem(k, v); session()?.removeItem(k); }
    }, undefined),
    removeItem: k => safe(() => { local()?.removeItem(k); session()?.removeItem(k); }, undefined),
    shared,
    setShared: (on, keys = []) => safe(() => {
      const values = keys.map(k => [k, self.getItem(k)] as const);
      if (on) session()?.setItem(SHARED_FLAG, '1'); else session()?.removeItem(SHARED_FLAG);
      for (const [k, v] of values) if (v != null) self.setItem(k, v);
    }, undefined),
    markPending: (on, now) => safe(() => { if (on) local()?.setItem(SHARED_PENDING, String(now)); else local()?.removeItem(SHARED_PENDING); }, undefined),
    adoptPending: now => safe(() => {
      const at = Number(local()?.getItem(SHARED_PENDING));
      local()?.removeItem(SHARED_PENDING);
      if (!Number.isFinite(at) || at <= 0 || now - at > PENDING_FOR_MS || at > now + 60_000) return false;
      session()?.setItem(SHARED_FLAG, '1');
      return true;
    }, false),
  };
  return self;
}

/** A single in-memory storage, for tests and for browsers that refuse storage. */
export function memoryKV(): KV & { dump(): Record<string, string> } {
  const m = new Map<string, string>();
  return {
    getItem: k => m.get(k) ?? null, setItem: (k, v) => { m.set(k, v); }, removeItem: k => { m.delete(k); },
    dump: () => Object.fromEntries(m),
  };
}
