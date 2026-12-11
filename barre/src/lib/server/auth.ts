/**
 * Who is asking: the Supabase access token, verified. Server only.
 *
 * A Supabase project signs access tokens with an asymmetric key published at
 * <project>/auth/v1/.well-known/jwks.json (RS256 or ES256); older projects
 * use one shared secret (HS256, SUPABASE_JWT_SECRET). Either way the token
 * must be signed by the project, issued by its Auth server, meant for signed
 * in users, unexpired, and about a real (non-anonymous) user. Anything else
 * is treated as nobody signed in — never as a guess at who it might be.
 */
import { createRemoteJWKSet, jwtVerify, decodeProtectedHeader, type JWTVerifyGetKey, type JWTPayload } from 'jose';

export type Identity = {
  /** The Supabase Auth user id (auth.users.id) — not yet a Swayvo account. */
  authId: string;
  email: string | null;
  /** The Supabase sign-in session this token belongs to (its `session_id`
   *  claim). Ended by signing out (everywhere), checked by the server. */
  sessionId: string | null;
};

export type VerifierConfig = {
  /** The project URL, e.g. https://abcd.supabase.co (NEXT_PUBLIC_SUPABASE_URL). */
  supabaseUrl: string;
  /** Asymmetric keys. Defaults to the project's published JWKS. */
  jwks?: JWTVerifyGetKey;
  /** Legacy shared secret (SUPABASE_JWT_SECRET), for HS256 tokens. */
  hsSecret?: string;
  /** Allowed clock difference, seconds. */
  clockTolerance?: number;
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export type Verifier = (token: string) => Promise<Identity | null>;

export function makeVerifier(cfg: VerifierConfig): Verifier {
  const base = cfg.supabaseUrl.replace(/\/+$/, '');
  const issuer = `${base}/auth/v1`;
  const jwks = cfg.jwks ?? createRemoteJWKSet(new URL(`${issuer}/.well-known/jwks.json`), { cooldownDuration: 30_000 });
  const secret = cfg.hsSecret ? new TextEncoder().encode(cfg.hsSecret) : null;
  const common = { issuer, audience: 'authenticated', requiredClaims: ['exp', 'sub'], clockTolerance: cfg.clockTolerance ?? 5 };

  return async (token: string) => {
    if (!token || token.length > 8192) return null;
    let payload: JWTPayload;
    try {
      const { alg } = decodeProtectedHeader(token);
      if (alg === 'HS256') {
        if (!secret) return null;
        ({ payload } = await jwtVerify(token, secret, { ...common, algorithms: ['HS256'] }));
      } else {
        ({ payload } = await jwtVerify(token, jwks, { ...common, algorithms: ['RS256', 'ES256'] }));
      }
    } catch {
      return null;
    }
    if (payload.role !== 'authenticated' || payload.is_anonymous === true) return null;
    if (typeof payload.sub !== 'string' || !UUID.test(payload.sub)) return null;
    const email = typeof payload.email === 'string' && payload.email ? payload.email.toLowerCase() : null;
    const sessionId = typeof payload.session_id === 'string' && UUID.test(payload.session_id) ? payload.session_id.toLowerCase() : null;
    return { authId: payload.sub.toLowerCase(), email, sessionId };
  };
}

/** The bearer token from an Authorization header, or null. */
export function bearer(header: string | null | undefined): string | null {
  const m = /^Bearer\s+([A-Za-z0-9._~+/=-]+)$/i.exec(header?.trim() ?? '');
  return m ? m[1]! : null;
}

/**
 * Whether Supabase has confirmed that this person controls their email —
 * asked of Supabase Auth itself with their own token, because the email in a
 * token says what the address is, not that it was proven. Used only before
 * linking an account by email. Returns the confirmed address, or null.
 */
export async function confirmedEmail(supabaseUrl: string, anonKey: string, token: string): Promise<string | null> {
  try {
    const res = await fetch(`${supabaseUrl.replace(/\/+$/, '')}/auth/v1/user`, {
      headers: { apikey: anonKey, authorization: `Bearer ${token}` },
      signal: AbortSignal.timeout(5000),
    });
    if (!res.ok) return null;
    const u = await res.json() as { email?: string; email_confirmed_at?: string | null };
    return u.email && u.email_confirmed_at ? u.email.toLowerCase() : null;
  } catch {
    return null;
  }
}
