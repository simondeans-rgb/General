/**
 * Reading the link a sign-in email opens (hosted): /auth/confirm.
 *
 * Swayvo's email templates (supabase/email-templates) link to
 *   <redirect>#token_hash=…&type=…      the token in the fragment, which
 *                                        browsers never send to a server
 * and the page verifies it with Supabase only when the person taps Continue
 * (a mail scanner that opens links cannot use it up). Supabase's default
 * templates still work: a PKCE `?code=` (exchanged by supabase-js itself) or,
 * for an admin invitation, tokens in the fragment. Errors come back as
 * error_code / error_description, in the query or the fragment.
 */
export type ConfirmType = 'email' | 'magiclink' | 'signup' | 'invite' | 'recovery' | 'email_change';
const TYPES: ConfirmType[] = ['email', 'magiclink', 'signup', 'invite', 'recovery', 'email_change'];

export type Confirm =
  | { kind: 'token'; tokenHash: string; type: ConfirmType; next: string }
  | { kind: 'session'; accessToken: string; refreshToken: string; type: string | null; next: string }
  | { kind: 'code'; next: string }
  | { kind: 'error'; code: string; description: string; next: string }
  | { kind: 'none'; next: string };

/** Only a path inside the app; anything else goes to the default. */
export function safeNext(raw: string | null | undefined, fallback = '/signin/'): string {
  if (!raw) return fallback;
  if (!raw.startsWith('/') || raw.startsWith('//') || raw.startsWith('/\\') || /[\u0000-\u001f]/.test(raw)) return fallback;
  try {
    const u = new URL(raw, 'https://swayvo.invalid');
    if (u.origin !== 'https://swayvo.invalid') return fallback;
    return u.pathname + u.search;
  } catch { return fallback; }
}

/** Where the person goes after the link has signed them in. */
export function afterConfirm(c: { type?: string | null; next: string }): string {
  return c.type === 'recovery' ? '/reset/' : c.next;
}

export function parseConfirm(href: string): Confirm {
  const u = new URL(href);
  const hash = new URLSearchParams(u.hash.replace(/^#/, ''));
  const get = (k: string) => hash.get(k) ?? u.searchParams.get(k);
  const type = get('type');
  const next = safeNext(u.searchParams.get('next') ?? hash.get('next'), type === 'recovery' ? '/reset/' : '/signin/');

  const code = get('error_code') ?? get('error');
  if (code) return { kind: 'error', code, description: get('error_description') ?? '', next };
  const tokenHash = get('token_hash');
  if (tokenHash && /^[A-Za-z0-9_-]{8,200}$/.test(tokenHash)) {
    const t = (TYPES as string[]).includes(type ?? '') ? type as ConfirmType : 'email';
    return { kind: 'token', tokenHash, type: t, next };
  }
  const access = hash.get('access_token'), refresh = hash.get('refresh_token');
  if (access && refresh) return { kind: 'session', accessToken: access, refreshToken: refresh, type, next };
  if (u.searchParams.get('code')) return { kind: 'code', next };
  return { kind: 'none', next };
}
