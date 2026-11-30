/**
 * Staging only: let the owner sign in to staging as one of the demo people.
 *
 * The demo school's people have made-up email addresses, so nobody can
 * receive their sign-in links. This gives one of them a real address you
 * choose; then sign in at /signin with that address (magic link) and the
 * first sign-in links your Supabase login to that person (0088).
 *
 *   DATABASE_URL=… npx tsx scripts/link-staging-user.mts --staging owner you@example.com
 *   DATABASE_URL=… npx tsx scripts/link-staging-user.mts --staging <user_account id> you+parent@example.com
 *
 * People by name: owner (Freya), admin (Nadia), teacher (Marcus), parent
 * (Hannah), student (Amir), platform (Jordan). Any existing link to a
 * Supabase login is cleared, so the next sign-in with the new address links.
 * --auth-user <uuid> links straight to that Supabase user instead.
 *
 * It runs with the database connection string, so it can never be used from
 * a browser, and it refuses without --staging: it is not for real schools.
 */
import pg from 'pg';
import { uid, NS } from '../src/lib/db/seed/ids';

const PEOPLE: Record<string, string> = {
  owner: uid(NS.user, 1), admin: uid(NS.user, 5), teacher: uid(NS.user, 2),
  parent: uid(NS.user, 11), guardian: uid(NS.user, 11), student: uid(NS.user, 40), platform: uid(NS.user, 190),
};
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const args = process.argv.slice(2);
const authAt = args.indexOf('--auth-user');
const authUser = authAt >= 0 ? args[authAt + 1] : null;
const rest = args.filter((a, i) => !a.startsWith('--') && (authAt < 0 || i !== authAt + 1));
const [who, emailRaw] = rest;
const email = emailRaw?.trim().toLowerCase();

if (!args.includes('--staging')) { console.error('Refusing: add --staging to confirm this is a staging database with synthetic data only.'); process.exit(1); }
if (!process.env.DATABASE_URL) { console.error('DATABASE_URL is not set'); process.exit(1); }
const id = who && (PEOPLE[who] ?? (UUID.test(who) ? who : null));
if (!id || !email || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
  console.error('Usage: link-staging-user.mts --staging <owner|admin|teacher|parent|student|platform|user id> <email> [--auth-user <uuid>]');
  process.exit(1);
}
if (authUser && !UUID.test(authUser)) { console.error('--auth-user must be a Supabase user id (a uuid)'); process.exit(1); }

const url = process.env.DATABASE_URL;
const c = new pg.Client({ connectionString: url, ssl: /@(localhost|127\.0\.0\.1)[:/]/.test(url) ? undefined : { rejectUnauthorized: false } });
await c.connect();
try {
  await c.query('begin');
  const taken = await c.query(`select id, full_name from user_account where lower(email) = $1 and id <> $2`, [email, id]);
  if (taken.rows.length) throw new Error(`${email} already belongs to ${taken.rows[0].full_name} (${taken.rows[0].id})`);
  const r = await c.query(
    `update user_account set email = $2, auth_user_id = $3, updated_at = now() where id = $1 and deleted_at is null
     returning full_name, email`, [id, email, authUser]);
  if (!r.rows.length) throw new Error(`no account ${id}`);
  await c.query('commit');
  console.log(`${r.rows[0].full_name} now signs in as ${r.rows[0].email}` +
    (authUser ? ` (linked to Supabase user ${authUser})` : ': sign in at /signin with that address to link it'));
} catch (e) {
  await c.query('rollback');
  console.error((e as Error).message);
  process.exitCode = 1;
} finally {
  await c.end();
}
