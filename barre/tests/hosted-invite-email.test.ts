/**
 * Emailing an invitation in hosted mode (lib/server/invite-email-route.ts):
 * only someone who may see the invitation can have it sent, the email's link
 * lands on /auth/confirm and then the invitation, a failed send does not
 * count, and Supabase's answers become sentences the office can act on.
 */
import { beforeAll, afterAll, beforeEach, describe, expect, it } from 'vitest';
import { closeDb, commitAs, commitService, rebuild, STUDIO_ID, USERS, FAMILY } from './helpers';
import { handleInviteEmail, supabaseInviteSender, type InviteDeps, type InviteSendResult } from '../src/lib/server/invite-email-route';
import { forgetAccounts, forgetSessions, resetRateLimits } from '../src/lib/server/db-route';
import { makeVerifier } from '../src/lib/server/auth';
import { serverPool } from '../src/lib/server/pool';
import { rsaKeys, signRs, TEST_SUPABASE_URL } from './hosted-tokens';

process.env.DATABASE_URL ??= 'postgresql://postgres@localhost:5433/barre_test';

const AUTH = { owner: '0e0e0e0e-0000-4000-8000-0000000000e1', parent: '0e0e0e0e-0000-4000-8000-0000000000e2' };
let keys: Awaited<ReturnType<typeof rsaKeys>>;
let sent: { email: string; redirectTo: string; about?: { studio_name: string; role: string } }[];
let answer: InviteSendResult;
let deps: InviteDeps;
const tok = (sub: string) => signRs(keys.privateKey, keys.kid, { sub });
const ORIGIN = 'https://staging.example.com';
const call = async (sub: string | null, token: unknown, d: Partial<InviteDeps> = {}) =>
  handleInviteEmail({ authorization: sub ? `Bearer ${await tok(sub)}` : null, body: JSON.stringify({ token }), origin: ORIGIN }, { ...deps, ...d });
const invite = async (email: string) =>
  (await commitAs(USERS.owner, `select app.create_invitation($1, $2, 'guardian', null, $3) as token`, [STUDIO_ID, email, FAMILY.b]))[0].token as string;
const timesEmailed = async (token: string) =>
  (await commitService(`select times_emailed from studio_invitation where token_hash = app.hash_token($1)`, [token]))[0].times_emailed;

beforeAll(async () => {
  await rebuild();
  keys = await rsaKeys();
  await commitService(`update user_account set auth_user_id = $1 where id = $2`, [AUTH.owner, USERS.owner]);
  await commitService(`update user_account set auth_user_id = $1 where id = $2`, [AUTH.parent, USERS.guardianA]);
}, 120_000);
afterAll(async () => { await serverPool().end(); await closeDb(); });
beforeEach(() => {
  resetRateLimits(); forgetAccounts(); forgetSessions();
  sent = []; answer = { ok: true, how: 'invite' };
  deps = {
    pool: serverPool(), verify: makeVerifier({ supabaseUrl: TEST_SUPABASE_URL, jwks: keys.jwks }),
    send: async (email, redirectTo, about) => { sent.push({ email, redirectTo, about }); return answer; },
  };
});

describe('POST /api/invite-email', () => {
  it('the office has it sent, to the invited address, landing on the invitation', async () => {
    const token = await invite('one@example.com');
    const r = await call(AUTH.owner, token);
    expect(r).toMatchObject({ status: 200, json: { sent: 'invite', email: 'one@example.com' } });
    expect(sent).toHaveLength(1);
    const url = new URL(sent[0]!.redirectTo);
    expect(url.origin + url.pathname).toBe(`${ORIGIN}/auth/confirm/`);
    expect(url.searchParams.get('next')).toBe(`/invite/?token=${token}`);
    expect(sent[0]!.about).toEqual({ studio_name: 'Northstar Dance Academy', role: 'guardian' });
    expect(await timesEmailed(token)).toBe(1);
  });

  it('a parent of another family, a visitor, or a bad link gets nothing sent', async () => {
    const token = await invite('two@example.com');
    expect((await call(AUTH.parent, token)).json).toMatchObject({ error: expect.stringMatching(/^INVALID/) });
    expect((await call(null, token)).status).toBe(401);
    expect((await call(AUTH.owner, 'x')).status).toBe(400);
    expect((await call(AUTH.owner, 'a'.repeat(64))).json).toMatchObject({ error: expect.stringMatching(/^INVALID/) });
    expect(sent).toEqual([]);
  });

  it('a send Supabase refused does not count, and says what to do', async () => {
    const token = await invite('three@example.com');
    answer = { ok: false, status: 400, code: 'email_address_not_authorized' };
    const r = await call(AUTH.owner, token);
    expect(r.status).toBe(422);
    expect((r.json as { error: string }).error).toMatch(/^NOT_SET_UP: .*Copy the link/);
    expect(await timesEmailed(token)).toBe(0);
    answer = { ok: false, status: 429, code: 'over_email_send_rate_limit' };
    expect((await call(AUTH.owner, token)).json).toMatchObject({ error: expect.stringMatching(/^SLOW_DOWN/) });
  });

  it('twice in a minute is refused by the database', async () => {
    const token = await invite('four@example.com');
    expect((await call(AUTH.owner, token)).status).toBe(200);
    expect((await call(AUTH.owner, token)).json).toMatchObject({ error: expect.stringMatching(/^SLOW_DOWN/) });
  });

  it('without the secret key, the office is told to copy the link', async () => {
    const r = await call(AUTH.owner, await invite('five@example.com'), { send: null });
    expect(r.status).toBe(501);
  });
});

describe('the Supabase sender', () => {
  const calls: { url: string; init: RequestInit }[] = [];
  const fake = (...answers: [number, unknown][]) => (async (url: string, init: RequestInit) => {
    calls.push({ url, init });
    const [status, body] = answers.shift()!;
    return new Response(JSON.stringify(body), { status });
  }) as unknown as typeof fetch;
  beforeEach(() => { calls.length = 0; });

  it('invites a new address with the admin API', async () => {
    const send = supabaseInviteSender('https://p.supabase.co/', 'service-jwt', 'anon', fake([200, {}]));
    expect(await send('a@example.com', 'https://x/auth/confirm/?next=%2Finvite', { studio_name: 'Northstar', role: 'teacher' })).toEqual({ ok: true, how: 'invite' });
    expect(JSON.parse(String(calls[0]!.init.body))).toEqual({ email: 'a@example.com', data: { studio_name: 'Northstar', role: 'teacher' } });
    expect(calls[0]!.url).toBe('https://p.supabase.co/auth/v1/invite?redirect_to=https%3A%2F%2Fx%2Fauth%2Fconfirm%2F%3Fnext%3D%252Finvite');
    expect((calls[0]!.init.headers as Record<string, string>).authorization).toBe('Bearer service-jwt');
  });

  it('a new-style secret key goes only in apikey', async () => {
    const send = supabaseInviteSender('https://p.supabase.co', 'sb_secret_abc', 'anon', fake([200, {}]));
    await send('a@example.com', 'https://x/');
    expect(calls[0]!.init.headers).not.toHaveProperty('authorization');
  });

  it('someone who already has a sign-in gets their sign-in link instead', async () => {
    const send = supabaseInviteSender('https://p.supabase.co', 'k', 'anon', fake([422, { error_code: 'email_exists' }], [200, {}]));
    expect(await send('a@example.com', 'https://x/')).toEqual({ ok: true, how: 'link' });
    expect(calls[1]!.url).toMatch(/\/auth\/v1\/otp\?redirect_to=/);
    expect(JSON.parse(String(calls[1]!.init.body))).toEqual({ email: 'a@example.com', create_user: false });
  });

  it('other refusals come back with Supabase’s code', async () => {
    const send = supabaseInviteSender('https://p.supabase.co', 'k', 'anon', fake([429, { error_code: 'over_email_send_rate_limit' }]));
    expect(await send('a@example.com', 'https://x/')).toMatchObject({ ok: false, status: 429, code: 'over_email_send_rate_limit' });
  });
});
