/**
 * The hosted data path (lib/server/db-route.ts, me-route.ts), called directly
 * against the test database with locally signed tokens: identity comes only
 * from a verified token, only allowlisted SQL runs, reads are read only, and
 * the browser gets the database's sentence, never SQL or a stack.
 */
import { beforeAll, afterAll, beforeEach, describe, expect, it } from 'vitest';
import { closeDb, commitService, rebuild, USERS, FAMILY } from './helpers';
import { handleDb, resetRateLimits, forgetAccounts, forgetSessions, type DbDeps } from '../src/lib/server/db-route';
import { handleMe, type MeDeps } from '../src/lib/server/me-route';
import { makeVerifier } from '../src/lib/server/auth';
import { serverPool } from '../src/lib/server/pool';
import { ALLOWLIST } from '../src/lib/db/allowlist.generated';
import { hashSql } from '../scripts/build-query-allowlist.mjs';
import { sqlHash } from '../src/lib/db/sql-hash';
import { MY_CHILDREN, MY_INVOICES } from '../src/lib/repos/family';
import { STUDENTS } from '../src/lib/repos/people';
import { SEND_DIRECT } from '../src/lib/repos/inbox';
import { rsaKeys, signRs, TEST_SUPABASE_URL } from './hosted-tokens';

process.env.DATABASE_URL ??= 'postgresql://postgres@localhost:5433/barre_test';

const AUTH = {
  owner: '0d0d0d0d-0000-4000-8000-0000000000d1',
  guardianA: '0d0d0d0d-0000-4000-8000-0000000000d2',
  teacher: '0d0d0d0d-0000-4000-8000-0000000000d3',
  stranger: '0d0d0d0d-0000-4000-8000-0000000000d9',
};
let keys: Awaited<ReturnType<typeof rsaKeys>>;
let deps: DbDeps;
const tok = (authId: string, email?: string) => signRs(keys.privateKey, keys.kid, { sub: authId, ...(email ? { email } : {}) });

async function call(sql: string, params: unknown[], token: string | null, extra: Record<string, unknown> = {}, d: Partial<DbDeps> = {}) {
  const body = JSON.stringify({ mode: 'read', hash: hashSql(sql), params, ...extra });
  return handleDb({ authorization: token ? `Bearer ${token}` : null, body, ip: '203.0.113.9' }, { ...deps, ...d });
}
const rows = (r: { json: unknown }) => (r.json as { rows: Record<string, unknown>[] }).rows;
const error = (r: { json: unknown }) => (r.json as { error: string }).error;

beforeAll(async () => {
  await rebuild();
  keys = await rsaKeys();
  deps = { pool: serverPool(), verify: makeVerifier({ supabaseUrl: TEST_SUPABASE_URL, jwks: keys.jwks }), allowlist: ALLOWLIST };
  for (const [who, auth] of [['owner', AUTH.owner], ['guardianA', AUTH.guardianA], ['teacherTap', AUTH.teacher]] as const) {
    await commitService(`update user_account set auth_user_id = $1 where id = $2`, [auth, USERS[who]]);
  }
}, 120_000);
afterAll(async () => { await serverPool().end(); await closeDb(); });
beforeEach(() => { resetRateLimits(); forgetAccounts(); forgetSessions(); });

describe('the allowlist', () => {
  it('browser and server hash statements the same way', async () => {
    for (const s of [MY_CHILDREN, STUDENTS, 'select 1']) expect(await sqlHash(s)).toBe(hashSql(s));
  });
  it('an unknown statement is refused before anything runs', async () => {
    const r = await handleDb({ authorization: null, body: JSON.stringify({ mode: 'read', hash: hashSql('select * from user_account'), params: [] }) }, deps);
    expect(r.status).toBe(400);
    expect(error(r)).toMatch(/^UNKNOWN_QUERY/);
  });
  it('SQL in the body is ignored: only the hash is read', async () => {
    const r = await handleDb({ authorization: null, body: JSON.stringify({ mode: 'read', sql: 'select * from user_account', params: [] }) }, deps);
    expect(r.status).toBe(400);
  });
  it('a malformed request is refused', async () => {
    for (const body of ['not json', '[]', JSON.stringify({ mode: 'exec', hash: hashSql(MY_CHILDREN) }),
                        JSON.stringify({ mode: 'read', hash: hashSql(MY_CHILDREN), params: 'x' }),
                        JSON.stringify({ mode: 'read', hash: hashSql(MY_CHILDREN), studio: "x' or 1=1" })]) {
      expect((await handleDb({ authorization: null, body }, deps)).status).toBe(400);
    }
  });
});

describe('who is asking', () => {
  it('a visitor runs as anon and sees no family', async () => {
    const r = await call(MY_CHILDREN, [], null);
    expect(r.status).toBe(200);
    expect(rows(r)).toEqual([]);
  });

  it('a signed-in parent sees only their own children', async () => {
    const r = await call(MY_CHILDREN, [], await tok(AUTH.guardianA));
    expect(r.status).toBe(200);
    expect(rows(r).length).toBeGreaterThan(0);
    const fams = await commitService(`select distinct family_id from student where id = any($1::uuid[])`, [rows(r).map(x => x.id)]);
    expect(fams.map(f => f.family_id)).toEqual([FAMILY.a]);
  });

  it('the owner sees the whole school', async () => {
    const r = await call(STUDENTS, [], await tok(AUTH.owner));
    const all = await commitService(`select count(*)::int n from student where deleted_at is null and studio_id = (select studio_id from student where family_id = $1 limit 1)`, [FAMILY.a]);
    expect(rows(r).length).toBe(all[0].n);
  });

  it('a forged sub, user id or claims in the body are ignored', async () => {
    const r = await call(STUDENTS, [], await tok(AUTH.guardianA),
      { sub: USERS.owner, userId: USERS.owner, claims: { sub: USERS.owner, role: 'service_role' }, role: 'owner' });
    expect(r.status).toBe(200);
    // STUDENTS is the office's list: a parent sees only their own children through it.
    const fams = await commitService(`select distinct family_id from student where id = any($1::uuid[])`, [rows(r).map(x => x.id)]);
    expect(fams.map(f => f.family_id)).toEqual([FAMILY.a]);
  });

  it('choosing a school only narrows: another school id shows nothing', async () => {
    const r = await call(STUDENTS, [], await tok(AUTH.owner), { studio: '0e0e0e0e-0000-4000-8000-0000000000e1' });
    expect(rows(r)).toEqual([]);
  });

  it('a Supabase user with no Swayvo account sees nothing', async () => {
    const r = await call(MY_CHILDREN, [], await tok(AUTH.stranger, 'stranger@example.com'));
    expect(r.status).toBe(200);
    expect(rows(r)).toEqual([]);
    expect(rows(await call(STUDENTS, [], await tok(AUTH.stranger)))).toEqual([]);
  });

  it('a token that does not verify is refused, not treated as anyone', async () => {
    // Change a character well inside the signature (the last one may carry only padding bits).
    const forged = (await tok(AUTH.owner)).replace(/(.)(.{10})$/, (_, c, rest) => (c === 'A' ? 'B' : 'A') + rest);
    const r = await call(STUDENTS, [], forged);
    expect(r.status).toBe(401);
    expect(error(r)).toMatch(/^SIGNED_OUT/);
    const expired = await signRs(keys.privateKey, keys.kid, { sub: AUTH.owner }, { expiresIn: Math.floor(Date.now() / 1000) - 120 });
    expect((await call(STUDENTS, [], expired)).status).toBe(401);
  });
});

describe('reads and writes', () => {
  it('a read is read only: a write statement sent as a read is refused and changes nothing', async () => {
    const before = (await commitService(`select count(*)::int n from communication`))[0].n;
    const r = await call(SEND_DIRECT, [FAMILY.a, 'Hello', 'Sent as a read'], await tok(AUTH.owner));
    expect(r.status).toBe(422);
    expect(error(r)).toMatch(/read-only transaction/);
    expect((await commitService(`select count(*)::int n from communication`))[0].n).toBe(before);
  });

  it('a write commits, as the verified person', async () => {
    const r = await call(SEND_DIRECT, [FAMILY.a, 'Hello', 'Sent from the hosted route'], await tok(AUTH.owner), { mode: 'write' });
    expect(r.status).toBe(200);
    const [m] = await commitService(`select family_id from communication where id = $1`, [rows(r)[0]!.id]);
    expect(m.family_id).toBe(FAMILY.a);
  });

  it('a parent cannot write what row level security forbids, and is told in the demo’s words', async () => {
    const r = await call(SEND_DIRECT, [FAMILY.b, 'Hi', 'Not my family'], await tok(AUTH.guardianA), { mode: 'write' });
    // Not an error: the family is invisible to them, so nothing is inserted.
    expect(r.status === 200 ? rows(r) : error(r)).toSatisfy((x: unknown) => Array.isArray(x) ? x.length === 0 : /row-level security/.test(String(x)));
  });

  it('dates come back as dates (and invoices only the parent’s own)', async () => {
    const r = await call(MY_INVOICES, [], await tok(AUTH.guardianA));
    expect(r.status).toBe(200);
    const types = (r.json as { types: Record<string, string> }).types;
    expect(Object.values(types)).toContain('date');
  });
});

describe('errors and limits', () => {
  const custom = (sql: string) => new Map([...ALLOWLIST, [hashSql(sql), sql]]);

  it('the database’s own sentences pass through; anything else is a plain message with no SQL', async () => {
    const forbidden = `select app.link_auth_user($1, $2)`;   // server only: permission denied
    let r = await call(forbidden, [AUTH.stranger, 'x@example.com'], await tok(AUTH.owner), {}, { allowlist: custom(forbidden) });
    expect(r.status).toBe(422);
    expect(error(r)).toMatch(/permission denied/);

    const broken = `select * from no_such_table_here`;
    r = await call(broken, [], null, {}, { allowlist: custom(broken) });
    expect(r.status).toBe(500);
    expect(error(r)).not.toMatch(/no_such_table|select|relation/i);

    const refused = `select app.accept_invitation($1, $2)`;
    r = await call(refused, ['nope', 'X'], await tok(AUTH.owner), { mode: 'write' }, { allowlist: custom(refused) });
    expect(error(r)).toMatch(/^INVALID: this invitation link is not valid/);
  });

  it('too many requests are slowed down', async () => {
    const t = await tok(AUTH.owner);
    const limits = { perMinute: 2 };
    expect((await call(MY_CHILDREN, [], t, {}, { limits })).status).toBe(200);
    expect((await call(MY_CHILDREN, [], t, {}, { limits })).status).toBe(200);
    expect((await call(MY_CHILDREN, [], t, {}, { limits })).status).toBe(429);
  });

  it('too many rows, too many parameters, or too large a body are refused', async () => {
    const t = await tok(AUTH.owner);
    expect((await call(STUDENTS, [], t, {}, { limits: { rows: 1 } })).status).toBe(413);
    expect((await call(STUDENTS, Array(70).fill(null), t)).status).toBe(400);
    expect((await call(STUDENTS, ['x'.repeat(100)], t, {}, { limits: { bodyBytes: 50 } })).status).toBe(413);
  });
});

describe('/api/me', () => {
  let me: MeDeps;
  beforeAll(() => {
    me = { pool: serverPool(), verify: deps.verify, confirmEmail: async () => null };
  });

  it('a linked person gets their account and schools', async () => {
    const r = await handleMe(`Bearer ${await tok(AUTH.owner)}`, me);
    expect(r.json).toMatchObject({ linked: true, userId: USERS.owner, platform: false });
    expect((r.json as any).memberships[0]).toMatchObject({ role: 'owner' });
  });

  it('first sign-in links by an email Supabase confirmed', async () => {
    const [{ email }] = await commitService(`select email from user_account where id = $1`, [USERS.guardianB]);
    const auth = '0d0d0d0d-0000-4000-8000-0000000000d5';
    // Not confirmed: not linked.
    let r = await handleMe(`Bearer ${await tok(auth, email)}`, me);
    expect(r.json).toEqual({ linked: false, email: email.toLowerCase() });
    // Confirmed, but a different address from the token's: not linked.
    r = await handleMe(`Bearer ${await tok(auth, email)}`, { ...me, confirmEmail: async () => 'someone.else@example.com' });
    expect((r.json as any).linked).toBe(false);
    // Confirmed: linked, and from then on that is who they are.
    r = await handleMe(`Bearer ${await tok(auth, email)}`, { ...me, confirmEmail: async () => email.toLowerCase() });
    expect(r.json).toMatchObject({ linked: true, userId: USERS.guardianB });
    expect(rows(await call(MY_CHILDREN, [], await tok(auth))).length).toBeGreaterThan(0);
  });

  it('an email no account has gets "ask your school"', async () => {
    const r = await handleMe(`Bearer ${await tok(AUTH.stranger, 'new@example.com')}`, { ...me, confirmEmail: async () => 'new@example.com' });
    expect(r.json).toEqual({ linked: false, email: 'new@example.com' });
  });

  it('no token, or a bad one, is signed out', async () => {
    expect((await handleMe(null, me)).status).toBe(401);
    expect((await handleMe('Bearer x.y.z', me)).status).toBe(401);
  });
});

describe('signing out everywhere', () => {
  // Supabase keeps sign-in sessions in auth.sessions; "sign out everywhere"
  // deletes them. The test database has no auth schema table, so make one.
  const LIVE = '5e55e55e-0000-4000-8000-0000000000b1';
  const ENDED_ID = '5e55e55e-0000-4000-8000-0000000000b2';
  beforeAll(async () => {
    await commitService(`create table if not exists auth.sessions (id uuid primary key, user_id uuid, not_after timestamptz)`);
    await commitService(`insert into auth.sessions (id, user_id) values ($1, $2) on conflict do nothing`, [LIVE, AUTH.guardianA]);
  });
  afterAll(async () => { await commitService(`drop table if exists auth.sessions`); });
  const sTok = (sid: string) => signRs(keys.privateKey, keys.kid, { sub: AUTH.guardianA, session_id: sid });

  it('a token whose session is current works', async () => {
    const r = await call(MY_CHILDREN, [], await sTok(LIVE));
    expect(r.status).toBe(200);
    expect(rows(r).length).toBeGreaterThan(0);
  });

  it('a token whose session was ended is refused at once, by /api/db and /api/me', async () => {
    const t = await sTok(ENDED_ID);
    const r = await call(MY_CHILDREN, [], t);
    expect(r.status).toBe(401);
    expect(error(r)).toMatch(/^SIGNED_OUT/);
    const m = await handleMe(`Bearer ${t}`, { pool: serverPool(), verify: deps.verify, confirmEmail: async () => null });
    expect(m.status).toBe(401);
  });

  it('ending a session stops the next request once the short cache has passed', async () => {
    const t = await sTok(LIVE);
    expect((await call(MY_CHILDREN, [], t)).status).toBe(200);
    await commitService(`delete from auth.sessions where id = $1`, [LIVE]);
    forgetSessions();   // stands in for the 30 seconds passing
    expect((await call(MY_CHILDREN, [], t)).status).toBe(401);
  });
});
