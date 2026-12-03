/**
 * Hosted sign-in, part two (0090): a sign-in ended everywhere stops working
 * at once, an invitation can be emailed only by someone allowed to see it,
 * and an invitation accepted with a real sign-in links that sign-in to the
 * new account (0088's app.link_auth_user, by the Supabase id).
 */
import { beforeAll, afterAll, describe, expect, it } from 'vitest';
import { asService, asUser, closeDb, db, expectRejected, rebuild, STUDIO_ID, USERS, FAMILY } from './helpers';

beforeAll(async () => { await rebuild(); }, 120_000);
afterAll(async () => { await closeDb(); });

const SESSION = '5e55e55e-0000-4000-8000-000000000001';
const GONE = '5e55e55e-0000-4000-8000-000000000002';
const EXPIRED = '5e55e55e-0000-4000-8000-000000000003';
const NEWCOMER = '0b0b0b0b-0000-4000-8000-00000000b001';

/** One transaction on the superuser connection, switching who is asking as it goes. */
async function scene<T>(fn: (as: (claims: Record<string, unknown> | 'service' | null) => Promise<void>,
                                 q: (sql: string, p?: unknown[]) => Promise<any[]>) => Promise<T>): Promise<T> {
  const c = await db();
  await c.query('begin');
  try {
    const as = async (claims: Record<string, unknown> | 'service' | null) => {
      await c.query('reset role');
      if (claims === 'service') { await c.query('set local role service_role'); return; }
      await c.query(`select set_config('request.jwt.claims', $1, true)`,
        [JSON.stringify(claims ? { role: 'authenticated', ...claims } : { role: 'anon' })]);
      await c.query('set local role authenticated');
    };
    let n = 0;
    const q = async (sql: string, p?: unknown[]) => {
      const sp = `s${++n}`;
      await c.query(`savepoint ${sp}`);
      try { const r = await c.query(sql, p); await c.query(`release savepoint ${sp}`); return r.rows; }
      catch (e) { await c.query(`rollback to savepoint ${sp}`); throw e; }
    };
    return await fn(as, q);
  } finally {
    await c.query('rollback');
  }
}

describe('app.auth_session_live', () => {
  it('only the server may ask', async () => {
    await asUser(USERS.owner, async q => {
      expect(await expectRejected(() => q(`select app.auth_session_live($1)`, [SESSION]))).toMatch(/permission denied/);
    });
  });

  it('with no auth.sessions table (the demo, tests) every sign-in is current', async () => {
    await asService(async q => {
      expect((await q(`select app.auth_session_live($1) as live`, [SESSION]))[0].live).toBe(true);
      expect((await q(`select app.auth_session_live(null) as live`))[0].live).toBe(true);
    });
  });

  it('a session ended (sign out everywhere) or run out is not current', async () => {
    await scene(async (as, q) => {
      await q(`create schema if not exists auth`);
      await q(`create table auth.sessions (id uuid primary key, user_id uuid, not_after timestamptz)`);
      await q(`insert into auth.sessions values ($1, gen_random_uuid(), null), ($2, gen_random_uuid(), now() - interval '1 minute')`, [SESSION, EXPIRED]);
      await as('service');
      const live = async (id: string) => (await q(`select app.auth_session_live($1) as live`, [id]))[0].live;
      expect(await live(SESSION)).toBe(true);
      expect(await live(GONE)).toBe(false);
      expect(await live(EXPIRED)).toBe(false);
    });
  });
});

describe('app.invitation_to_email', () => {
  const invite = async (q: (sql: string, p?: unknown[]) => Promise<any[]>, email = 'new.parent@example.com') =>
    (await q(`select app.create_invitation($1, $2, 'guardian', 'New Parent', $3) as token`, [STUDIO_ID, email, FAMILY.a]))[0].token as string;

  it('the office gets who it goes to, once a minute and at most five times', async () => {
    await scene(async (as, q) => {
      await as({ sub: USERS.owner });
      const token = await invite(q);
      const [row] = await q(`select * from app.invitation_to_email($1)`, [token]);
      expect(row).toMatchObject({ email: 'new.parent@example.com', studio_name: 'Northstar Dance Academy', role: 'guardian' });
      expect(await expectRejected(() => q(`select * from app.invitation_to_email($1)`, [token]))).toMatch(/^SLOW_DOWN/);
      await as('service');
      await q(`update studio_invitation set emailed_at = now() - interval '2 minutes', times_emailed = 5 where token_hash = app.hash_token($1)`, [token]);
      await as({ sub: USERS.owner });
      expect(await expectRejected(() => q(`select * from app.invitation_to_email($1)`, [token]))).toMatch(/five times/);
    });
  });

  it('nobody else learns who an invitation is for', async () => {
    await scene(async (as, q) => {
      await as({ sub: USERS.owner });
      const token = await invite(q);
      for (const who of [USERS.guardianB, USERS.teacherTap, USERS.stranger]) {
        await as({ sub: who });
        expect(await expectRejected(() => q(`select * from app.invitation_to_email($1)`, [token]))).toMatch(/^INVALID/);
      }
      await as(null);
      expect(await expectRejected(() => q(`select * from app.invitation_to_email($1)`, [token]))).toMatch(/^FORBIDDEN/);
    });
  });

  it('a withdrawn or used invitation is not emailed', async () => {
    await scene(async (as, q) => {
      await as({ sub: USERS.owner });
      const first = await invite(q);
      await invite(q);   // a re-invite withdraws the first link
      expect(await expectRejected(() => q(`select * from app.invitation_to_email($1)`, [first]))).toMatch(/no longer be used/);
    });
  });
});

describe('an invitation accepted with a real sign-in', () => {
  it('makes the account under the Supabase id, which then links to that sign-in', async () => {
    await scene(async (as, q) => {
      await as({ sub: USERS.owner });
      const token = await invite_(q);
      // Signed in with Supabase as someone else's address: refused.
      await as({ sub: NEWCOMER, email: 'someone.else@example.com' });
      expect(await expectRejected(() => q(`select * from app.accept_invitation($1, 'Nia Newcomer')`, [token]))).toMatch(/^FORBIDDEN/);
      // With the invited address: joins the family.
      await as({ sub: NEWCOMER, email: 'nia@example.com' });
      const [acc] = await q(`select * from app.accept_invitation($1, 'Nia Newcomer')`, [token]);
      expect(acc).toMatchObject({ studio_id: STUDIO_ID, role: 'guardian' });
      // What /api/me does next: link by the Supabase id, then say who they are.
      await as('service');
      expect((await q(`select app.link_auth_user($1, null) as id`, [NEWCOMER]))[0].id).toBe(NEWCOMER);
      const [me] = await q(`select * from app.auth_session($1)`, [NEWCOMER]);
      expect(me).toMatchObject({ user_id: NEWCOMER, email: 'nia@example.com', full_name: 'Nia Newcomer' });
      expect(me.memberships).toEqual([expect.objectContaining({ role: 'guardian', studio_id: STUDIO_ID })]);
      expect((await q(`select count(*)::int n from guardian where user_id = $1 and family_id = $2`, [NEWCOMER, FAMILY.a]))[0].n).toBe(1);
    });
  });

  it('an existing Swayvo person invited again links by their confirmed email first', async () => {
    await scene(async (as, q) => {
      const email = (await q(`select email from user_account where id = $1`, [USERS.guardianB]))[0].email as string;
      await as('service');
      expect((await q(`select app.link_auth_user($1, $2) as id`, [NEWCOMER, email]))[0].id).toBe(USERS.guardianB);
    });
  });
});

async function invite_(q: (sql: string, p?: unknown[]) => Promise<any[]>) {
  return (await q(`select app.create_invitation($1, 'nia@example.com', 'guardian', 'Nia', $2) as token`, [STUDIO_ID, FAMILY.a]))[0].token as string;
}
