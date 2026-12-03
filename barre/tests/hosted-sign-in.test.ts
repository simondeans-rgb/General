/**
 * Hosted sign-in in the database (0088): linking a Supabase Auth user to a
 * Swayvo account, which only the server may do, and only by a verified email
 * that exactly one unlinked account has.
 */
import { beforeAll, afterAll, describe, expect, it } from 'vitest';
import { asService, asUser, closeDb, db, expectRejected, rebuild, USERS } from './helpers';

beforeAll(async () => { await rebuild(); }, 120_000);
afterAll(async () => { await closeDb(); });

const AUTH = '0b0b0b0b-0000-4000-8000-00000000a001';
const AUTH2 = '0b0b0b0b-0000-4000-8000-00000000a002';
const email = async (id: string) => (await (await db()).query(`select email from user_account where id = $1`, [id])).rows[0].email as string;

describe('app.link_auth_user: who may call it', () => {
  for (const who of ['a signed-in person', 'a visitor'] as const) {
    it(`${who} cannot`, async () => {
      await asUser(who === 'a visitor' ? null : USERS.owner, async q => {
        const msg = await expectRejected(() => q(`select app.link_auth_user($1, $2)`, [AUTH, 'freya@northstar.example']));
        expect(msg).toMatch(/permission denied/);
        const msg2 = await expectRejected(() => q(`select * from app.auth_session($1)`, [AUTH]));
        expect(msg2).toMatch(/permission denied/);
      });
    });
  }

  it('nobody can point their own account at a Supabase user', async () => {
    await asUser(USERS.guardianA, async q => {
      const msg = await expectRejected(() => q(`update user_account set auth_user_id = $1 where id = auth.uid()`, [AUTH]));
      expect(msg).toMatch(/^FORBIDDEN/);
      // Their other details they can still change.
      const ok = await q(`update user_account set phone = '07700 900111' where id = auth.uid() returning id`);
      expect(ok).toHaveLength(1);
    });
  });
});

describe('app.link_auth_user: the rules', () => {
  it('links by email, exactly once, and then answers who they are', async () => {
    await asService(async q => {
      const owner = await email(USERS.owner);
      const [{ link_auth_user: id }] = await q(`select app.link_auth_user($1, $2)`, [AUTH, owner.toUpperCase()]);
      expect(id).toBe(USERS.owner);
      // The same Supabase user again: the same account.
      expect((await q(`select app.link_auth_user($1, null)`, [AUTH]))[0].link_auth_user).toBe(USERS.owner);
      // A different Supabase user with the same email: nothing, the account is taken.
      expect((await q(`select app.link_auth_user($1, $2)`, [AUTH2, owner]))[0].link_auth_user).toBeNull();

      const [s] = await q(`select * from app.auth_session($1)`, [AUTH]);
      expect(s).toMatchObject({ user_id: USERS.owner, platform: false });
      expect(s.memberships[0]).toMatchObject({ role: 'owner', studio_name: 'Northstar Dance Academy' });
      expect(await q(`select * from app.auth_session($1)`, [AUTH2])).toEqual([]);
    });
  });

  it('an email nobody has, or none, links nothing', async () => {
    await asService(async q => {
      expect((await q(`select app.link_auth_user($1, $2)`, [AUTH2, 'nobody@example.com']))[0].link_auth_user).toBeNull();
      expect((await q(`select app.link_auth_user($1, '')`, [AUTH2]))[0].link_auth_user).toBeNull();
      expect((await q(`select app.link_auth_user(null, 'x@example.com')`))[0].link_auth_user).toBeNull();
    });
  });

  it('an account removed from Swayvo is not linked', async () => {
    await asService(async q => {
      const e = await email(USERS.guardianC);
      await q(`update user_account set deleted_at = now() where id = $1`, [USERS.guardianC]);
      expect((await q(`select app.link_auth_user($1, $2)`, [AUTH2, e]))[0].link_auth_user).toBeNull();
    });
  });

  it('an account made by accepting an invitation under the Supabase id is linked to it', async () => {
    await asService(async q => {
      await q(`insert into user_account (id, email, full_name) values ($1, 'new.parent@example.com', 'New Parent')`, [AUTH2]);
      expect((await q(`select app.link_auth_user($1, null)`, [AUTH2]))[0].link_auth_user).toBe(AUTH2);
      expect((await q(`select auth_user_id from user_account where id = $1`, [AUTH2]))[0].auth_user_id).toBe(AUTH2);
    });
  });
});

describe('app.schema_migrations', () => {
  it('is not readable by signed-in sessions', async () => {
    await asUser(USERS.owner, async q => {
      expect(await expectRejected(() => q(`select * from app.schema_migrations`))).toMatch(/permission denied/);
    });
  });
});
