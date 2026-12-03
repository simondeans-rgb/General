'use client';

import * as React from 'react';
import type { AuthError, SupabaseClient } from '@supabase/supabase-js';
import { setHostedAuth } from '@/lib/db/client';
import { SessionContext, blockedByRegister, type Ctx, type HostedAuthCtx, type Role, type Session, type SupportView } from './session';
import { deviceStorage } from './device-storage';
import { ActivityClock, idleLimitMs, officeIdleMinutes } from './idle';
import { authMessage } from './messages';
import { safeNext } from './confirm-url';

/**
 * Sign-in for the hosted build: Supabase Auth (email and password, or a
 * link or code by email), then /api/me for who that is in Swayvo.
 *
 * The browser holds the Supabase access token and nothing else. It sends the
 * token with every request; the server verifies it and decides which Swayvo
 * account it is (lib/server). Nothing here can choose `sub`: the userId in
 * the session is only what the server said, for display and cache keys.
 *
 * Where the sign-in is kept: localStorage, or sessionStorage on a shared
 * device (device-storage.ts). Inactivity sign-out: idle.ts.
 *
 * Test hook: a build with NEXT_PUBLIC_AUTH_TEST_HOOK=1 also takes a token from
 * localStorage['swayvo.test-token'] (scripts/hosted-e2e.mts signs one with a
 * local key). It is still verified by the server like any other, so it can
 * only work where the server trusts the key that signed it.
 */
const BASE = process.env.NEXT_PUBLIC_BASE_PATH ?? '';
const TEST_HOOK = process.env.NEXT_PUBLIC_AUTH_TEST_HOOK === '1';
const TEST_KEY = 'swayvo.test-token';
const PICK_KEY = 'swayvo.hosted.pick.v1';
const OFFICE_MINUTES = officeIdleMinutes(process.env.NEXT_PUBLIC_OFFICE_IDLE_MINUTES);

type Membership = { studio_id: string; studio_name: string; role: Exclude<Role, 'platform'> };
type Me =
  | { linked: true; userId: string; name: string; email: string; platform: boolean; memberships: Membership[] }
  | { linked: false; email: string | null };
/** What this device remembers about the person's own choices (never identity). */
type Pick = { userId: string; studio?: string; role?: Role; support?: SupportView };

const local = () => (typeof window === 'undefined' ? null : window.localStorage);
const tab = () => (typeof window === 'undefined' ? null : window.sessionStorage);
/** Where Supabase keeps this device's sign-in. */
export const deviceStore = deviceStorage(local, tab);
/** When this device last saw activity: beside the sign-in, so a shared device forgets it on close. */
const clock = new ActivityClock(() => (deviceStore.shared() ? tab() : local()));

let client: Promise<SupabaseClient> | null = null;
/** The Supabase client (hosted only), for the sign-in pages. */
export function authClient(): Promise<SupabaseClient> {
  client ??= import('@supabase/supabase-js').then(({ createClient }) =>
    createClient(process.env.NEXT_PUBLIC_SUPABASE_URL ?? '', process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY ?? '', {
      auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true, flowType: 'pkce', storage: deviceStore },
    }));
  return client;
}
const authKeys = async () => {
  const sb = await authClient() as unknown as { auth: { storageKey?: string } };
  const k = sb.auth.storageKey ?? '';
  return k ? [k, `${k}-user`] : [];
};

/** Whether this sign-in was made with a password (the token's `amr`), so the person has one. */
function signedInWithPassword(token: string | undefined): boolean {
  try {
    const claims = JSON.parse(atob(token!.split('.')[1]!.replace(/-/g, '+').replace(/_/g, '/'))) as { amr?: { method?: string }[] };
    return !!claims.amr?.some(a => a.method === 'password');
  } catch { return false; }
}

function testToken(): string | null {
  if (!TEST_HOOK) return null;
  try { return localStorage.getItem(TEST_KEY); } catch { return null; }
}
async function currentToken(): Promise<string | null> {
  const t = testToken();
  if (t) return t;
  if (!process.env.NEXT_PUBLIC_SUPABASE_URL) return null;
  const { data } = await (await authClient()).auth.getSession();
  return data.session?.access_token ?? null;
}
/** A fresh sign-in (an emailed link, on /auth/confirm): the inactivity clock starts now.
 *  Not on supabase-js's SIGNED_IN event, which also fires when a page reloads a kept sign-in. */
export const noteSignIn = () => clock.touch(Date.now(), true);
/** The access token for a server route other than /api/db (e.g. emailing an invitation). */
export const hostedToken = currentToken;

function readPick(): Pick | null {
  try { return JSON.parse(localStorage.getItem(PICK_KEY) ?? 'null') as Pick | null; } catch { return null; }
}
function writePick(p: Pick | null) {
  try { p ? localStorage.setItem(PICK_KEY, JSON.stringify(p)) : localStorage.removeItem(PICK_KEY); } catch { /* not remembered */ }
}

const ORDER: Role[] = ['owner', 'admin', 'teacher', 'guardian', 'student'];
const say = (e: AuthError | null, step?: Parameters<typeof authMessage>[1]) =>
  e ? authMessage({ code: e.code, status: e.status, message: e.message, name: e.name,
                    reasons: (e as { reasons?: string[] }).reasons }, step) : null;
/** Where an emailed link lands: /auth/confirm, then `next`. */
const confirmUrl = (next: string) => `${location.origin}${BASE}/auth/confirm/?next=${encodeURIComponent(safeNext(next))}`;

/** Leaving this device: Supabase ends this sign-in (or every one), and the device forgets it. */
async function endSession(scope: 'local' | 'global'): Promise<boolean> {
  try { localStorage.removeItem(TEST_KEY); } catch { /* nothing kept */ }
  clock.clear();
  if (!process.env.NEXT_PUBLIC_SUPABASE_URL) return true;
  const sb = await authClient();
  const { error } = await sb.auth.signOut({ scope });
  if (error && scope === 'global') {
    // Could not reach Supabase to end the others: at least leave this device.
    await sb.auth.signOut({ scope: 'local' });
    return false;
  }
  deviceStore.setShared(false);
  return true;
}

// Before anything renders: a screen's first reads run in effects that fire
// before this provider's own, and must already carry the token.
setHostedAuth({ token: currentToken });

export function HostedSessionProvider({ children }: { children: React.ReactNode }) {
  const [me, setMe] = React.useState<Me | null>(null);
  const [loaded, setLoaded] = React.useState(false);
  const [pick, setPickState] = React.useState<Pick | null>(null);
  const [user, setUser] = React.useState<{ email: string | null; passwordSet: boolean } | null>(null);
  const [shared, setSharedState] = React.useState(false);
  const setPick = (p: Pick | null) => { setPickState(p); writePick(p); };

  const load = React.useCallback(async () => {
    const token = await currentToken();
    setSharedState(deviceStore.shared());
    if (!token) { setMe(null); setUser(null); setLoaded(true); return; }
    if (!testToken()) {
      const { data } = await (await authClient()).auth.getSession();
      const u = data.session?.user;
      setUser(u ? { email: u.email ?? null,
                    passwordSet: !!u.user_metadata?.password_set_at || signedInWithPassword(data.session?.access_token) } : null);
    }
    try {
      const res = await fetch(`${BASE}/api/me/`, { headers: { authorization: `Bearer ${token}` }, cache: 'no-store' });
      if (res.status === 401 && !testToken()) {
        // Signed out elsewhere ("sign out everywhere", or a password reset): forget it here too.
        await (await authClient()).auth.signOut({ scope: 'local' });
        setMe(null); setUser(null);
      } else {
        setMe(res.ok ? await res.json() as Me : null);
      }
    } catch { setMe(null); }
    setLoaded(true);
  }, []);

  React.useEffect(() => {
    // A sign-in email whose link fell back to the Site URL: on to the page that reads it.
    if (/(^#|&)token_hash=/.test(location.hash) && !location.pathname.startsWith(`${BASE}/auth/confirm`)) {
      location.replace(`${BASE}/auth/confirm/${location.search}${location.hash}`);
      return;
    }
    setPickState(readPick());
    setHostedAuth({ token: currentToken, signedOut: () => { void load(); } });
    void load();
    if (testToken() || !process.env.NEXT_PUBLIC_SUPABASE_URL) return;
    let off: (() => void) | undefined;
    void authClient().then(sb => {
      const { data } = sb.auth.onAuthStateChange(event => {
        if (event === 'SIGNED_IN' || event === 'SIGNED_OUT' || event === 'USER_UPDATED' || event === 'PASSWORD_RECOVERY') void load();
      });
      off = () => data.subscription.unsubscribe();
    });
    return () => off?.();
  }, [load]);

  const value = React.useMemo<Ctx>(() => {
    const linked = me && me.linked ? me : null;
    const mine = linked && pick?.userId === linked.userId ? pick : null;
    let session: Session = null;
    if (linked) {
      const ms = linked.memberships;
      const chosen = mine?.studio ? ms.filter(m => m.studio_id === mine.studio) : [];
      const wanted = mine?.role && (chosen.length ? chosen : ms).find(m => m.role === mine.role);
      const best = wanted ?? [...(chosen.length ? chosen : ms)].sort((a, b) => ORDER.indexOf(a.role) - ORDER.indexOf(b.role))[0];
      const platformOnly = linked.platform && !best;
      const support = platformOnly && mine?.support && new Date(mine.support.until) > new Date() ? mine.support : undefined;
      const role: Role = platformOnly ? (support ? 'admin' : 'platform') : best?.role ?? 'guardian';
      session = { userId: linked.userId, name: linked.name, platform: linked.platform, role, support,
                  studio: platformOnly ? undefined : (chosen.length ? mine!.studio : undefined) };
    }
    const save = (p: Partial<Pick>) => linked && setPick({ ...(mine ?? {}), ...p, userId: linked.userId });
    const choose = async (on: boolean) => { deviceStore.setShared(on, await authKeys()); setSharedState(on); };
    const hosted: HostedAuthCtx = {
      unlinked: !!me && !me.linked,
      email: user?.email ?? me?.email ?? null,
      passwordSet: !!user?.passwordSet,
      shared,
      idleLimitMs: session ? idleLimitMs({ shared, role: session.role, platform: session.platform, officeMinutes: OFFICE_MINUTES }) : null,
      refresh: load,
      signInWithPassword: async (email, password, opts) => {
        await choose(!!opts?.shared);
        const { error } = await (await authClient()).auth.signInWithPassword({ email, password });
        if (error) return say(error, 'password');
        clock.touch(Date.now(), true);
        await load();
        return null;
      },
      sendMagicLink: async (email, opts) => {
        deviceStore.markPending(!!opts?.shared, Date.now());
        const { error } = await (await authClient()).auth.signInWithOtp({
          email, options: { shouldCreateUser: true, emailRedirectTo: confirmUrl(opts?.next ?? '/signin/') },
        });
        return say(error, 'link');
      },
      verifyEmailCode: async (email, code, opts) => {
        await choose(!!opts?.shared);
        deviceStore.markPending(false, Date.now());
        const { error } = await (await authClient()).auth.verifyOtp({ email, token: code, type: 'email' });
        if (error) return say(error, 'code');
        clock.touch(Date.now(), true);
        await load();
        return null;
      },
      sendPasswordReset: async email => {
        const { error } = await (await authClient()).auth.resetPasswordForEmail(email, { redirectTo: confirmUrl('/reset/') });
        return say(error, 'reset');
      },
      updatePassword: async (password, opts) => {
        const sb = await authClient();
        const { error } = await sb.auth.updateUser({ password, nonce: opts?.nonce || undefined,
          data: { password_set_at: new Date().toISOString() } });
        if (error?.code === 'reauthentication_needed') {
          const r = await sb.auth.reauthenticate();
          return { error: say(r.error, 'new-password'), needsCode: !r.error };
        }
        if (error) return { error: say(error, opts?.nonce ? 'code' : 'new-password') };
        if (opts?.signOutOthers) await sb.auth.signOut({ scope: 'others' });
        await load();
        return { error: null };
      },
      sendReauthCode: async () => say((await (await authClient()).auth.reauthenticate()).error, 'link'),
      signOutEverywhere: async () => {
        if (blockedByRegister()) return false;
        const ok = await endSession('global');
        setPick(null); setMe(null); setUser(null);
        return ok;
      },
    };
    return {
      session,
      loaded,
      // Hosted sign-in happens on /signin; an invitation accepted signs the
      // person in by asking the server again who they are now.
      signIn: () => { void load(); },
      signOut: () => {
        if (blockedByRegister()) return false;
        setPick(null); setMe(null); setUser(null);
        void endSession('local');
        return true;
      },
      enterSupport: v => save({ support: v }),
      exitSupport: () => save({ support: undefined }),
      chooseSchool: (studio, role) => save({ studio, role: role ?? session?.role }),
      hosted,
    };
  }, [me, loaded, pick, load, user, shared]);

  return (
    <SessionContext.Provider value={value}>
      <IdleSignOut limitMs={value.hosted?.idleLimitMs ?? null} active={!!value.session} />
      {children}
    </SessionContext.Provider>
  );
}

const ACTIVITY = ['pointerdown', 'keydown', 'scroll', 'touchstart', 'wheel'] as const;

/**
 * Signs this device out after `limitMs` without activity (idle.ts), checking
 * on load, every 30 seconds, and when the page comes back into view. The
 * person lands on /signin, which says why.
 */
function IdleSignOut({ limitMs, active }: { limitMs: number | null; active: boolean }) {
  React.useEffect(() => {
    if (!active || limitMs == null) return;
    let leaving = false;
    const check = async () => {
      if (leaving || !clock.check(Date.now(), limitMs).expired) return;
      if (blockedByRegister()) return;   // register marks still to send: try again later
      leaving = true;
      await endSession('local').catch(() => undefined);
      location.assign(`${BASE}/signin/?signed_out=idle&after=${Math.round(limitMs / 60_000)}`);
    };
    const touch = () => { void check().then(() => { if (!leaving) clock.touch(Date.now()); }); };
    void check();
    for (const e of ACTIVITY) window.addEventListener(e, touch, { passive: true });
    const onVisible = () => { if (document.visibilityState === 'visible') void check(); };
    document.addEventListener('visibilitychange', onVisible);
    const timer = window.setInterval(() => { void check(); }, 30_000);
    return () => {
      for (const e of ACTIVITY) window.removeEventListener(e, touch);
      document.removeEventListener('visibilitychange', onVisible);
      window.clearInterval(timer);
    };
  }, [limitMs, active]);
  return null;
}
