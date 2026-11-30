'use client';

import * as React from 'react';
import type { SupabaseClient } from '@supabase/supabase-js';
import { setHostedAuth } from '@/lib/db/client';
import { SessionContext, blockedByRegister, type Ctx, type Role, type Session, type SupportView } from './session';

/**
 * Sign-in for the hosted build: Supabase Auth (email and password, or a
 * magic link), then /api/me for who that is in Swayvo.
 *
 * The browser holds the Supabase access token and nothing else. It sends the
 * token with every request; the server verifies it and decides which Swayvo
 * account it is (lib/server). Nothing here can choose `sub`: the userId in
 * the session is only what the server said, for display and cache keys.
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

type Membership = { studio_id: string; studio_name: string; role: Exclude<Role, 'platform'> };
type Me =
  | { linked: true; userId: string; name: string; email: string; platform: boolean; memberships: Membership[] }
  | { linked: false; email: string | null };
/** What this device remembers about the person's own choices (never identity). */
type Pick = { userId: string; studio?: string; role?: Role; support?: SupportView };

let client: Promise<SupabaseClient> | null = null;
function supabase(): Promise<SupabaseClient> {
  client ??= import('@supabase/supabase-js').then(({ createClient }) =>
    createClient(process.env.NEXT_PUBLIC_SUPABASE_URL ?? '', process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY ?? '', {
      auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true, flowType: 'pkce' },
    }));
  return client;
}

function testToken(): string | null {
  if (!TEST_HOOK) return null;
  try { return localStorage.getItem(TEST_KEY); } catch { return null; }
}
async function currentToken(): Promise<string | null> {
  const t = testToken();
  if (t) return t;
  if (!process.env.NEXT_PUBLIC_SUPABASE_URL) return null;
  const { data } = await (await supabase()).auth.getSession();
  return data.session?.access_token ?? null;
}

function readPick(): Pick | null {
  try { return JSON.parse(localStorage.getItem(PICK_KEY) ?? 'null') as Pick | null; } catch { return null; }
}
function writePick(p: Pick | null) {
  try { p ? localStorage.setItem(PICK_KEY, JSON.stringify(p)) : localStorage.removeItem(PICK_KEY); } catch { /* not remembered */ }
}

const ORDER: Role[] = ['owner', 'admin', 'teacher', 'guardian', 'student'];

// Before anything renders: a screen's first reads run in effects that fire
// before this provider's own, and must already carry the token.
setHostedAuth({ token: currentToken });

export function HostedSessionProvider({ children }: { children: React.ReactNode }) {
  const [me, setMe] = React.useState<Me | null>(null);
  const [loaded, setLoaded] = React.useState(false);
  const [pick, setPickState] = React.useState<Pick | null>(null);
  const setPick = (p: Pick | null) => { setPickState(p); writePick(p); };

  const load = React.useCallback(async () => {
    const token = await currentToken();
    if (!token) { setMe(null); setLoaded(true); return; }
    try {
      const res = await fetch(`${BASE}/api/me/`, { headers: { authorization: `Bearer ${token}` }, cache: 'no-store' });
      setMe(res.ok ? await res.json() as Me : null);
    } catch { setMe(null); }
    setLoaded(true);
  }, []);

  React.useEffect(() => {
    setPickState(readPick());
    setHostedAuth({ token: currentToken, signedOut: () => { void load(); } });
    void load();
    if (testToken() || !process.env.NEXT_PUBLIC_SUPABASE_URL) return;
    let off: (() => void) | undefined;
    void supabase().then(sb => {
      const { data } = sb.auth.onAuthStateChange(event => {
        if (event === 'SIGNED_IN' || event === 'SIGNED_OUT' || event === 'USER_UPDATED') void load();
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
    return {
      session,
      loaded,
      // Hosted sign-in happens on /signin; an invitation accepted signs the
      // person in by asking the server again who they are now.
      signIn: () => { void load(); },
      signOut: () => {
        if (blockedByRegister()) return false;
        try { localStorage.removeItem(TEST_KEY); } catch { /* nothing kept */ }
        setPick(null); setMe(null);
        if (process.env.NEXT_PUBLIC_SUPABASE_URL) void supabase().then(sb => sb.auth.signOut({ scope: 'global' }));
        return true;
      },
      enterSupport: v => save({ support: v }),
      exitSupport: () => save({ support: undefined }),
      chooseSchool: (studio, role) => save({ studio, role: role ?? session?.role }),
      hosted: {
        unlinked: !!me && !me.linked,
        email: me?.email ?? null,
        refresh: load,
        signInWithPassword: async (email, password) => {
          const { error } = await (await supabase()).auth.signInWithPassword({ email, password });
          if (error) return error.message === 'Invalid login credentials' ? 'That email and password do not match.' : error.message;
          await load();
          return null;
        },
        sendMagicLink: async email => {
          const { error } = await (await supabase()).auth.signInWithOtp({
            email, options: { shouldCreateUser: true, emailRedirectTo: `${location.origin}${BASE}/signin/` },
          });
          return error ? error.message : null;
        },
      },
    };
  }, [me, loaded, pick, load]);

  return <SessionContext.Provider value={value}>{children}</SessionContext.Provider>;
}
