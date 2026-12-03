/**
 * Verifying the Supabase access token (lib/server/auth.ts). Only a token the
 * project signed, for a signed-in (not anonymous) user, unexpired and from
 * the project's own Auth server, says who someone is.
 */
import { describe, expect, it, beforeAll } from 'vitest';
import { SignJWT, base64url } from 'jose';
import { bearer, makeVerifier, type Verifier } from '../src/lib/server/auth';
import { rsaKeys, signRs, signHs, TEST_SUPABASE_URL, TEST_HS_SECRET } from './hosted-tokens';

const SUB = '0c0c0c0c-0000-4000-8000-0000000000c1';
let keys: Awaited<ReturnType<typeof rsaKeys>>;
let other: Awaited<ReturnType<typeof rsaKeys>>;
let verify: Verifier;
let verifyHs: Verifier;

beforeAll(async () => {
  keys = await rsaKeys('k1');
  other = await rsaKeys('k1');   // same key id, different key: a forgery
  verify = makeVerifier({ supabaseUrl: TEST_SUPABASE_URL, jwks: keys.jwks });
  verifyHs = makeVerifier({ supabaseUrl: TEST_SUPABASE_URL + '/', jwks: keys.jwks, hsSecret: TEST_HS_SECRET });
});

describe('asymmetric (JWKS) tokens', () => {
  it('a valid token gives the Supabase user and email', async () => {
    const t = await signRs(keys.privateKey, keys.kid, { sub: SUB, email: 'Hannah@Example.com' });
    expect(await verify(t)).toEqual({ authId: SUB, email: 'hannah@example.com', sessionId: null });
  });
  it('the sign-in session it belongs to comes too, when it has one', async () => {
    const sid = '5e55e55e-0000-4000-8000-0000000000aa';
    expect((await verify(await signRs(keys.privateKey, keys.kid, { sub: SUB, session_id: sid.toUpperCase() })))?.sessionId).toBe(sid);
    expect((await verify(await signRs(keys.privateKey, keys.kid, { sub: SUB, session_id: 'not-a-uuid' })))?.sessionId).toBeNull();
  });
  it('an expired token is nobody', async () => {
    const t = await signRs(keys.privateKey, keys.kid, { sub: SUB }, { expiresIn: Math.floor(Date.now() / 1000) - 60 });
    expect(await verify(t)).toBeNull();
  });
  it('a token from another issuer is nobody', async () => {
    expect(await verify(await signRs(keys.privateKey, keys.kid, { sub: SUB }, { issuer: 'https://evil.supabase.co/auth/v1' }))).toBeNull();
  });
  it('a token for another audience is nobody', async () => {
    expect(await verify(await signRs(keys.privateKey, keys.kid, { sub: SUB }, { audience: 'service' }))).toBeNull();
  });
  it('a token without an expiry is nobody', async () => {
    expect(await verify(await signRs(keys.privateKey, keys.kid, { sub: SUB }, { noExp: true }))).toBeNull();
  });
  it('a token signed by a different key is nobody', async () => {
    expect(await verify(await signRs(other.privateKey, other.kid, { sub: SUB }))).toBeNull();
  });
  it('a tampered token (sub changed after signing) is nobody', async () => {
    const t = await signRs(keys.privateKey, keys.kid, { sub: SUB });
    const [h, p, s] = t.split('.');
    const claims = JSON.parse(new TextDecoder().decode(base64url.decode(p!)));
    claims.sub = '0c0c0c0c-0000-4000-8000-0000000000c2';
    const forged = [h, base64url.encode(JSON.stringify(claims)), s].join('.');
    expect(await verify(forged)).toBeNull();
  });
  it('an unsigned token (alg none) is nobody', async () => {
    const enc = (o: unknown) => base64url.encode(JSON.stringify(o));
    const t = `${enc({ alg: 'none', typ: 'JWT' })}.${enc({ sub: SUB, role: 'authenticated', aud: 'authenticated',
      iss: `${TEST_SUPABASE_URL}/auth/v1`, exp: Math.floor(Date.now() / 1000) + 3600 })}.`;
    expect(await verify(t)).toBeNull();
  });
  it('the anon key, an anonymous user, or a sub that is not a user id is nobody', async () => {
    expect(await verify(await signRs(keys.privateKey, keys.kid, { sub: SUB, role: 'anon' }))).toBeNull();
    expect(await verify(await signRs(keys.privateKey, keys.kid, { sub: SUB, is_anonymous: true }))).toBeNull();
    expect(await verify(await signRs(keys.privateKey, keys.kid, { sub: 'not-a-uuid' }))).toBeNull();
    expect(await verify(await signRs(keys.privateKey, keys.kid, { sub: SUB, role: 'service_role' }))).toBeNull();
  });
  it('rubbish is nobody', async () => {
    expect(await verify('')).toBeNull();
    expect(await verify('a.b.c')).toBeNull();
    expect(await verify('x'.repeat(9000))).toBeNull();
  });
});

describe('legacy shared-secret (HS256) tokens', () => {
  it('a token signed with the project secret is accepted', async () => {
    expect(await verifyHs(await signHs({ sub: SUB, email: 'a@b.co' }))).toEqual({ authId: SUB, email: 'a@b.co', sessionId: null });
  });
  it('the wrong secret, or no secret configured, is nobody', async () => {
    expect(await verifyHs(await signHs({ sub: SUB }, { secret: 'another-secret-another-secret-another-secret' }))).toBeNull();
    expect(await verify(await signHs({ sub: SUB }))).toBeNull();
  });
  it('an expired HS256 token is nobody', async () => {
    expect(await verifyHs(await signHs({ sub: SUB }, { expiresIn: Math.floor(Date.now() / 1000) - 60 }))).toBeNull();
  });
  it('an HS256 token cannot be signed with the public key as the secret (algorithm confusion)', async () => {
    const pub = new TextEncoder().encode(JSON.stringify(keys.jwk));
    const t = await new SignJWT({ sub: SUB, role: 'authenticated' }).setProtectedHeader({ alg: 'HS256' })
      .setIssuer(`${TEST_SUPABASE_URL}/auth/v1`).setAudience('authenticated').setExpirationTime('1h').sign(pub);
    expect(await verify(t)).toBeNull();
    expect(await verifyHs(t)).toBeNull();
  });
});

describe('the Authorization header', () => {
  it('takes only a bearer token', () => {
    expect(bearer('Bearer abc.def.ghi')).toBe('abc.def.ghi');
    expect(bearer('bearer abc')).toBe('abc');
    expect(bearer('Basic abc')).toBeNull();
    expect(bearer(null)).toBeNull();
    expect(bearer('Bearer a b')).toBeNull();
  });
});
