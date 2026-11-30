/**
 * End-to-end check of hosted mode, against a local database prepared the way
 * a Supabase project is (and the way the owner's staging project was loaded):
 *
 *   · roles authenticated / anon / service_role, and an `auth` schema owned by
 *     another role with Supabase's own auth.uid() (it reads request.jwt.claims)
 *   · supabase/sql parts up to 0087 and the demo school, run as a NON-superuser
 *     with BYPASSRLS (Supabase's `postgres`), then 0088+ applied incrementally
 *     with scripts/supabase-apply.mts --baseline 0087
 *   · a locally made HS256 secret stands in for Supabase Auth's signing key
 *
 * Then `next start` on port 3701 and a real browser, signed in through the
 * session layer's test hook (a token signed here, verified by the server):
 * the owner's Today loads, a parent sees only their family, a teacher's
 * register loads and marking attendance saves, a stranger sees nothing, and
 * no request from the browser carries SQL.
 *
 *   NEXT_PUBLIC_DATA_MODE=hosted NEXT_PUBLIC_SUPABASE_URL=http://127.0.0.1:3702 \
 *     NEXT_PUBLIC_SUPABASE_ANON_KEY=local NEXT_PUBLIC_AUTH_TEST_HOOK=1 npm run build
 *   NODE_PATH=/opt/node-tools/node_modules npx tsx scripts/hosted-e2e.mts
 *
 * PGHOST/PGPORT pick the server (default localhost:5433); it needs the
 * superuser `postgres` to create the database and roles.
 */
import { spawn, execFileSync } from 'node:child_process';
import { mkdtempSync, readdirSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import pg from 'pg';
import { signHs } from '../tests/hosted-tokens';
import { uid, NS } from '../src/lib/db/seed/ids';
import { sqlHash } from '../src/lib/db/sql-hash';
import { STUDENTS } from '../src/lib/repos/people';

const require = createRequire(import.meta.url);
const { chromium } = require('playwright');
const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const HOST = process.env.PGHOST ?? 'localhost';
const PORT = process.env.PGPORT ?? '5433';
const DB = process.env.E2E_DB ?? 'barre_hosted_e2e';
const OWNER = 'supa_postgres';           // stands in for Supabase's `postgres`: not a superuser, BYPASSRLS
const SUPA_URL = 'http://127.0.0.1:3702'; // what the build was made with (the issuer)
const SECRET = 'local-e2e-hs256-secret-local-e2e-hs256-secret';
const APP = 'http://127.0.0.1:3701';

const superUrl = (db = 'postgres') => `postgresql://postgres@${HOST}:${PORT}/${db}`;
const ownerUrl = `postgresql://${OWNER}@${HOST}:${PORT}/${DB}`;
async function withClient<T>(url: string, fn: (c: pg.Client) => Promise<T>): Promise<T> {
  const c = new pg.Client({ connectionString: url }); await c.connect();
  try { return await fn(c); } finally { await c.end(); }
}

let failures = 0;
const check = (ok: boolean, what: string) => { console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}`); if (!ok) failures++; };

// ── 1. A database prepared like Supabase ────────────────────────────────────
console.log('preparing', DB);
await withClient(superUrl(), async c => {
  await c.query(`do $$ begin
    if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
    if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if;
    if not exists (select 1 from pg_roles where rolname = 'service_role') then create role service_role nologin bypassrls; end if;
    if not exists (select 1 from pg_roles where rolname = 'supabase_admin') then create role supabase_admin nologin; end if;
    if not exists (select 1 from pg_roles where rolname = '${OWNER}') then create role ${OWNER} login bypassrls; end if;
  end $$`);
  await c.query(`grant authenticated, anon, service_role to ${OWNER}`);
  await c.query(`drop database if exists ${DB} with (force)`);
  await c.query(`create database ${DB} owner ${OWNER}`);
});
await withClient(superUrl(DB), async c => {
  await c.query(`
    create schema auth authorization supabase_admin;
    create function auth.jwt() returns jsonb language sql stable as $$
      select coalesce(nullif(current_setting('request.jwt.claim', true), ''), nullif(current_setting('request.jwt.claims', true), ''))::jsonb $$;
    create function auth.uid() returns uuid language sql stable as $$
      select coalesce(nullif(current_setting('request.jwt.claim.sub', true), ''), (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub'))::uuid $$;
    create function auth.role() returns text language sql stable as $$
      select coalesce(nullif(current_setting('request.jwt.claim.role', true), ''), (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role'))::text $$;
    alter function auth.jwt() owner to supabase_admin;
    alter function auth.uid() owner to supabase_admin;
    alter function auth.role() owner to supabase_admin;
    grant usage on schema auth to ${OWNER}, authenticated, anon, service_role;`);
});

// The SQL Editor files, up to 0087 (what staging was loaded with), as the owner role.
const out = mkdtempSync(join(tmpdir(), 'swayvo-e2e-sql-'));
execFileSync('node', ['scripts/build-supabase-sql.mjs', '--seed', '--out', out, '--until', '0087'], { cwd: root, stdio: 'inherit' });
await withClient(ownerUrl, async c => {
  for (const f of readdirSync(out).sort()) {
    process.stdout.write(`  ${f} … `);
    await c.query(readFileSync(join(out, f), 'utf8'));
    console.log('loaded');
  }
});
// Then the new migrations, the way staging gets them.
execFileSync('npx', ['tsx', 'scripts/supabase-apply.mts', '--baseline', '0087'], { cwd: root, stdio: 'inherit', env: { ...process.env, DATABASE_URL: ownerUrl } });
const again = execFileSync('npx', ['tsx', 'scripts/supabase-apply.mts', '--dry-run'], { cwd: root, encoding: 'utf8', env: { ...process.env, DATABASE_URL: ownerUrl } });
check(/nothing pending/.test(again), 'a second run of supabase-apply has nothing pending');

// Supabase users for four people: three linked to demo accounts, one stranger.
const AUTH = { owner: 'e2e00000-0000-4000-8000-000000000001', parent: 'e2e00000-0000-4000-8000-000000000011',
               teacher: 'e2e00000-0000-4000-8000-000000000002', stranger: 'e2e00000-0000-4000-8000-000000000099' };
const ACCOUNT = { owner: uid(NS.user, 1), parent: uid(NS.user, 11), teacher: uid(NS.user, 2) };
for (const k of ['owner', 'parent', 'teacher'] as const) {
  execFileSync('npx', ['tsx', 'scripts/link-staging-user.mts', '--staging', ACCOUNT[k], `${k}.e2e@example.com`, '--auth-user', AUTH[k]],
    { cwd: root, stdio: 'inherit', env: { ...process.env, DATABASE_URL: ownerUrl } });
}

// A class of the teacher's on now, so there is an open register whatever the time of day.
await withClient(ownerUrl, async c => {
  await c.query(`
    update class_session set starts_at = date_trunc('minute', now()) - interval '5 minutes',
                             ends_at = date_trunc('minute', now()) + interval '40 minutes'
     where id = (select cs.id from class_session cs join class cl on cl.id = cs.class_id
                   join staff_member sm on sm.id = coalesce(cs.teacher_id, cl.teacher_id)
                  where sm.user_id = $1 and cs.deleted_at is null and cs.status = 'scheduled' and cs.starts_at > now()
                    and cs.register_closed_at is null
                  order by cs.starts_at limit 1)`, [ACCOUNT.teacher]);
});

// What the checks expect, read straight from the database.
const facts = await withClient(ownerUrl, async c => {
  const fam = (await c.query(`select family_id from guardian where user_id = $1 and deleted_at is null limit 1`, [ACCOUNT.parent])).rows[0].family_id;
  const mine = (await c.query(`select first_name from student where family_id = $1 and deleted_at is null`, [fam])).rows.map(r => r.first_name as string);
  const others = (await c.query(`select distinct first_name from student where family_id <> $1 and deleted_at is null
                                  and studio_id = (select studio_id from family where id = $1)`, [fam])).rows.map(r => r.first_name as string)
    .filter(n => !mine.includes(n));
  const [sess] = (await c.query(`
    select cs.id from class_session cs join class cl on cl.id = cs.class_id
      join staff_member sm on sm.id = coalesce(cs.teacher_id, cl.teacher_id)
     where sm.user_id = $1 and cs.deleted_at is null and cs.status = 'scheduled' and cs.register_closed_at is null
       and exists (select 1 from enrolment e where e.class_id = cl.id and e.status = 'active' and e.deleted_at is null)
       and (select w.state from app.register_window(cs.id) w) = 'open'
     order by cs.starts_at desc limit 1`, [ACCOUNT.teacher])).rows;
  return { mine, others, session: sess?.id as string | undefined };
});
console.log(`parent's children: ${facts.mine.join(', ')}; register session: ${facts.session ?? 'none open'}`);

// ── 2. The app ──────────────────────────────────────────────────────────────
const server = spawn('npx', ['next', 'start', '-p', '3701', '-H', '127.0.0.1'], {
  cwd: root, stdio: ['ignore', 'pipe', 'pipe'], detached: true,   // its own process group, stopped as one below
  env: { ...process.env, NEXT_PUBLIC_DATA_MODE: 'hosted', DATABASE_URL: ownerUrl, SUPABASE_JWT_SECRET: SECRET, NODE_ENV: 'production' },
});
let serverLog = '';
server.stdout.on('data', d => { serverLog += d; });
server.stderr.on('data', d => { serverLog += d; });
for (let i = 0; i < 60; i++) {
  try { if ((await fetch(`${APP}/signin/`)).ok) break; } catch { /* not up yet */ }
  await new Promise(r => setTimeout(r, 1000));
}

const token = (sub: string, email: string) => signHs({ sub, email }, { secret: SECRET, url: SUPA_URL });
const browser = await chromium.launch();
try {
  const sqlSent: string[] = [];
  const refused: string[] = [];
  async function as(sub: string | null, email: string) {
    const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    const page = await ctx.newPage();
    page.on('request', (r: any) => {
      if (r.url().includes('/api/db') && /\b(select|insert|update|delete)\b/i.test(r.postData() ?? '')) sqlSent.push(r.postData());
    });
    page.on('response', async (r: any) => {
      if (r.url().includes('/api/db') && r.status() >= 400) refused.push(`${email} ${page.url().replace(APP, '')} ${r.status()} ${(await r.json().catch(() => ({}))).error ?? ''} [${JSON.parse(r.request().postData() ?? '{}').hash}]`);
    });
    await page.goto(`${APP}/signin/`);
    if (sub) await page.evaluate(([k, v]: string[]) => localStorage.setItem(k, v), ['swayvo.test-token', await token(sub, email)]);
    return { ctx, page };
  }
  const settle = async (page: any) => { await page.waitForLoadState('networkidle'); await page.waitForTimeout(800); };
  /** The role's main screens (as scripts/a11y.mts), every tab on each: any refused request is caught below. */
  const tour = async (page: any, paths: string[]) => {
    for (const path of paths) {
      await page.goto(`${APP}${path}`); await settle(page);
      for (const t of (await page.locator('[role=tab]').all()).slice(0, 10)) { await t.click({ timeout: 2000 }).catch(() => undefined); await page.waitForTimeout(300); }
    }
    await settle(page);
  };
  const text = (page: any) => page.evaluate(() => document.body.innerText) as Promise<string>;

  // Owner: Today loads with the school's numbers, nothing refused.
  {
    const { ctx, page } = await as(AUTH.owner, 'owner.e2e@example.com');
    await page.goto(`${APP}/today/`); await settle(page);
    const t = await text(page);
    check(/Freya|Northstar/.test(t) && !/Something went wrong/.test(t), 'owner: Today loads');
    const alerts: string[] = await page.locator('[role=alert]').allInnerTexts();
    const errs = alerts.filter(a => /Something went wrong|permission|UNKNOWN_QUERY|SIGNED_OUT/.test(a));
    check(errs.length === 0, `owner: no errors on Today${errs.length ? ` (${errs.join(' | ').slice(0, 300)})` : ''}`);
    await tour(page, ['/schedule/', '/classes/', '/events/', '/people/', '/enrolment/', '/inbox/', '/requests/', '/billing/',
                      '/reports/', '/studio/', '/safeguarding/', '/account/', '/onboarding/']);
    await ctx.close();
  }

  // Parent: their own children, and nobody else's.
  {
    const { ctx, page } = await as(AUTH.parent, 'parent.e2e@example.com');
    await page.goto(`${APP}/family/children/`); await settle(page);
    const t = await text(page);
    check(facts.mine.every(n => t.includes(n)), `parent: sees their children (${facts.mine.join(', ')})`);
    await tour(page, ['/family/', '/family/schedule/', '/family/messages/', '/family/payments/', '/family/events/']);
    await page.goto(`${APP}/family/children/`); await settle(page);
    const leaked = facts.others.filter(n => new RegExp(`\\b${n}\\b`).test(t));
    check(leaked.length === 0, `parent: sees no other family's children${leaked.length ? ` (saw ${leaked.join(', ')})` : ''}`);
    // And the office's list of every student, asked for directly, gives only theirs.
    const res = await page.evaluate(async ([hash, tok]: string[]) => (await fetch('/api/db/', { method: 'POST',
      headers: { 'content-type': 'application/json', authorization: `Bearer ${tok}` },
      body: JSON.stringify({ mode: 'read', hash, params: [], sub: 'forged' }) })).json(), [await sqlHash(STUDENTS), await token(AUTH.parent, 'parent.e2e@example.com')]);
    check(Array.isArray(res.rows) && res.rows.every((r: any) => facts.mine.includes(r.first_name)), 'parent: the all-students query returns only their children');
    await ctx.close();
  }

  // Teacher: the register loads and a mark saves.
  {
    const { ctx, page } = await as(AUTH.teacher, 'teacher.e2e@example.com');
    await page.goto(`${APP}/teach/`); await settle(page);
    check(/Marcus|Today|class/i.test(await text(page)), 'teacher: Teach home loads');
    await tour(page, ['/teach/students/', '/teach/messages/', '/teach/material/', '/teach/reports/']);
    if (facts.session) {
      await page.goto(`${APP}/teach/register/?session=${facts.session}`); await settle(page);
      const here = page.locator('button[aria-pressed="false"]', { hasText: 'Here' }).first();
      check(await here.count() > 0, 'teacher: the register loads with children to mark');
      if (await here.count()) {
        const label = (await here.getAttribute('aria-label')) ?? '';
        await here.click();
        let saved = 0;
        for (let i = 0; i < 20 && !saved; i++) {
          await page.waitForTimeout(500);
          saved = await withClient(ownerUrl, async c => (await c.query(
            `select count(*)::int n from attendance_record where session_id = $1 and status = 'present' and marked_by = $2`,
            [facts.session, ACCOUNT.teacher])).rows[0].n);
        }
        check(saved > 0, `teacher: marking ${label.replace(/^Here — /, '')} present is saved, as the teacher`);
      }
    } else check(false, 'teacher: an open register to mark');
    await ctx.close();
  }

  // Stranger: signed in with Supabase, but no school has them.
  {
    const { ctx, page } = await as(AUTH.stranger, 'stranger@example.com');
    await page.goto(`${APP}/signin/`); await settle(page);
    check(/Ask your school to invite you/.test(await text(page)), 'stranger: told to ask their school for an invitation');
    await page.goto(`${APP}/today/`); await settle(page);
    check(!/Freya|Wright/.test(await text(page)), 'stranger: Today shows nothing of the school');
    const res = await page.evaluate(async ([hash, tok]: string[]) => (await fetch('/api/db/', { method: 'POST',
      headers: { 'content-type': 'application/json', authorization: `Bearer ${tok}` },
      body: JSON.stringify({ mode: 'read', hash, params: [] }) })).json(), [await sqlHash(STUDENTS), await token(AUTH.stranger, 'stranger@example.com')]);
    check(Array.isArray(res.rows) && res.rows.length === 0, 'stranger: the all-students query returns nothing');
    await ctx.close();
  }

  // A forged token (signed with another secret) is refused outright.
  {
    const bad = await signHs({ sub: AUTH.owner }, { secret: 'not-the-project-secret-not-the-project-secret', url: SUPA_URL });
    const r = await fetch(`${APP}/api/db/`, { method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${bad}` },
      body: JSON.stringify({ mode: 'read', hash: await sqlHash(STUDENTS), params: [] }) });
    check(r.status === 401, 'a token not signed by the project is refused');
  }
  check(sqlSent.length === 0, 'the browser never sent SQL');
  check(refused.length === 0, `no request from the app was refused${refused.length ? `: ${[...new Set(refused)].join('; ').slice(0, 400)}` : ''}`);
} finally {
  await browser.close();
  try { process.kill(-server.pid!, 'SIGTERM'); } catch { server.kill('SIGTERM'); }
}
if (failures) console.log(`\nserver log (tail):\n${serverLog.split('\n').slice(-30).join('\n')}`);
console.log(failures ? `\n${failures} check(s) failed` : '\nAll hosted checks passed');
process.exit(failures ? 1 : 0);
