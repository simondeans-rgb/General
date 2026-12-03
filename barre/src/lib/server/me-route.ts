/**
 * GET /api/me: who the signed-in person is in Swayvo. Server only.
 *
 * From the verified access token to the session the app reads: the Swayvo
 * account, their name, whether they run Swayvo, and their schools with a
 * role in each. On a first sign-in the account is linked by email — only an
 * email Supabase has confirmed (asked of Supabase Auth, not read from the
 * token), and only when exactly one unlinked account has it (0088).
 */
import { bearer, type Verifier } from './auth';
import { ENDED, forgetAccounts, sessionLive, type PoolLike } from './db-route';

export type MeDeps = {
  pool: PoolLike;
  verify: Verifier;
  /** The address Supabase Auth confirms this token's user controls, or null. */
  confirmEmail: (token: string) => Promise<string | null>;
  log?: (msg: string, err?: unknown) => void;
};

export type Membership = { studio_id: string; studio_name: string; role: 'owner' | 'admin' | 'teacher' | 'guardian' | 'student' };
export type Me =
  | { linked: true; userId: string; name: string; email: string; platform: boolean; memberships: Membership[] }
  | { linked: false; email: string | null };

export async function handleMe(authorization: string | null, deps: MeDeps): Promise<{ status: number; json: unknown }> {
  const token = bearer(authorization);
  if (!token) return { status: 401, json: { error: 'SIGNED_OUT: sign in first.' } };
  const who = await deps.verify(token);
  if (!who) return { status: 401, json: { error: 'SIGNED_OUT: your sign-in has expired. Sign in again.' } };

  const c = await deps.pool.connect();
  const session = async () => {
    const { rows } = await c.query(`select user_id::text, full_name, email, platform, memberships from app.auth_session($1)`, [who.authId]);
    return rows[0];
  };
  try {
    await c.query('begin');
    await c.query('set local role service_role');
    if (!await sessionLive(c, who)) {
      await c.query('rollback');
      return { status: 401, json: { error: ENDED } };
    }
    let row = await session();
    if (!row) {
      const confirmed = await deps.confirmEmail(token);
      if (confirmed && (!who.email || confirmed === who.email)) {
        await c.query(`select app.link_auth_user($1, $2)`, [who.authId, confirmed]);
        forgetAccounts(who.authId);
        row = await session();
      } else {
        // An account an invitation made under this Supabase id links without an email.
        await c.query(`select app.link_auth_user($1, null)`, [who.authId]);
        row = await session();
      }
    }
    await c.query('commit');
    if (!row) return { status: 200, json: { linked: false, email: who.email } satisfies Me };
    return { status: 200, json: { linked: true, userId: String(row.user_id), name: String(row.full_name),
      email: String(row.email), platform: !!row.platform, memberships: row.memberships as Membership[] } satisfies Me };
  } catch (e) {
    try { await c.query('rollback'); } catch { /* the connection is dropped below */ }
    deps.log?.('me failed', e);
    return { status: 500, json: { error: 'Something went wrong on the server. Try again in a moment.' } };
  } finally {
    c.release();
  }
}
