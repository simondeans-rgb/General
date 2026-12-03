/**
 * Locally signed stand-ins for Supabase access tokens, for the hosted-mode
 * tests and the end-to-end check (scripts/hosted-e2e.mts). Same claims a
 * Supabase project issues: iss <url>/auth/v1, aud authenticated, role
 * authenticated, sub the auth user id, email.
 */
import { SignJWT, exportJWK, generateKeyPair, createLocalJWKSet, type JWK } from 'jose';

export const TEST_SUPABASE_URL = 'https://test-project.supabase.co';
export const TEST_HS_SECRET = 'a-local-test-secret-that-is-at-least-32-characters-long';

export type TokenClaims = { sub: string; email?: string; role?: string; is_anonymous?: boolean; [k: string]: unknown };

export async function rsaKeys(kid = 'test-key-1') {
  const { publicKey, privateKey } = await generateKeyPair('RS256', { extractable: true });
  const jwk: JWK = { ...(await exportJWK(publicKey)), kid, alg: 'RS256', use: 'sig' };
  return { privateKey, jwk, jwks: createLocalJWKSet({ keys: [jwk] }), kid };
}

export async function signRs(privateKey: CryptoKey, kid: string, claims: TokenClaims,
                             opt: { issuer?: string; audience?: string; expiresIn?: string | number; noExp?: boolean } = {}) {
  let j = new SignJWT({ role: 'authenticated', ...claims })
    .setProtectedHeader({ alg: 'RS256', kid, typ: 'JWT' })
    .setIssuer(opt.issuer ?? `${TEST_SUPABASE_URL}/auth/v1`)
    .setAudience(opt.audience ?? 'authenticated')
    .setIssuedAt();
  if (!opt.noExp) j = j.setExpirationTime(opt.expiresIn ?? '1h');
  return j.sign(privateKey);
}

export async function signHs(claims: TokenClaims, opt: { secret?: string; url?: string; expiresIn?: string | number } = {}) {
  return new SignJWT({ role: 'authenticated', ...claims })
    .setProtectedHeader({ alg: 'HS256', typ: 'JWT' })
    .setIssuer(`${opt.url ?? TEST_SUPABASE_URL}/auth/v1`)
    .setAudience('authenticated')
    .setIssuedAt()
    .setExpirationTime(opt.expiresIn ?? '1h')
    .sign(new TextEncoder().encode(opt.secret ?? TEST_HS_SECRET));
}
