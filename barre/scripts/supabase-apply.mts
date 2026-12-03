/**
 * Apply new migrations to a hosted (Supabase) database, one at a time, and
 * record each in app.schema_migrations (0088) so the next run applies only
 * what is newer.
 *
 *   DATABASE_URL=… npx tsx scripts/supabase-apply.mts              apply what is pending
 *   DATABASE_URL=… npx tsx scripts/supabase-apply.mts --dry-run    list it, change nothing
 *   DATABASE_URL=… npx tsx scripts/supabase-apply.mts --print      print it as SQL instead
 *   npx tsx scripts/supabase-apply.mts --print --after 0087        print without a database
 *   npx tsx scripts/supabase-apply.mts --print --baseline 0087     the same, recording 0001 … 0087 too
 *
 * A database loaded from supabase/sql (the SQL Editor route) before this
 * table existed has no record of what it holds. Say which migration it was
 * loaded up to, once:
 *
 *   DATABASE_URL=… npx tsx scripts/supabase-apply.mts --baseline 0087
 *
 * which records 0001 … 0087 as applied (without running them) and then
 * applies the rest. With --print, the baseline is part of the printed SQL.
 *
 * Each migration runs in its own transaction (one that adds an enum value must
 * commit before the next can use it). The printed SQL is the same: paste it
 * into the SQL Editor, or send it to the Management API's SQL endpoint.
 * DATABASE_URL must be the direct connection (port 5432) or the session
 * pooler, not the transaction pooler, and a role that owns the schema
 * (Supabase: postgres).
 */
import { readdirSync, readFileSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import pg from 'pg';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const dir = join(root, 'src/lib/db/migrations');
const args = process.argv.slice(2);
const opt = (name: string) => { const i = args.indexOf(name); return i >= 0 ? args[i + 1] : undefined; };
const PRINT = args.includes('--print');
const DRY = args.includes('--dry-run');
const baseline = opt('--baseline');
const after = opt('--after');

const files = readdirSync(dir).filter(f => /^\d{4}_.*\.sql$/.test(f)).sort();
const num = (f: string) => f.slice(0, 4);
const upTo = (n: string) => files.filter(f => num(f) <= n.padStart(4, '0').slice(0, 4));

const TABLE = `create schema if not exists app;
create table if not exists app.schema_migrations (
  name        text primary key,
  applied_at  timestamptz not null default now()
);
revoke all on app.schema_migrations from public, anon, authenticated;
grant select, insert on app.schema_migrations to service_role;`;
const record = (names: string[]) => names.length
  ? `insert into app.schema_migrations (name) values ${names.map(n => `('${n.replace(/'/g, "''")}')`).join(', ')} on conflict do nothing;`
  : '';
const wrap = (f: string) => `-- ── ${f}\nbegin;\n${readFileSync(join(dir, f), 'utf8')}\n${record([f])}\ncommit;\n`;

async function applied(c: pg.Client | null): Promise<Set<string>> {
  if (!c) {
    const from = after ?? baseline;
    if (!from) throw new Error('--print without DATABASE_URL needs --after (or --baseline) <migration number>');
    return new Set(upTo(from));
  }
  const { rows: [has] } = await c.query(`select to_regclass('app.schema_migrations') as t, to_regclass('public.user_account') as u`);
  const done = new Set<string>(has.t ? (await c.query(`select name from app.schema_migrations`)).rows.map(r => r.name) : []);
  if (baseline) for (const f of upTo(baseline)) done.add(f);
  if (!has.t && has.u && !baseline) {
    throw new Error('This database has Swayvo tables but no record of its migrations (it was loaded from supabase/sql). ' +
      'Run once with --baseline <the last migration it was loaded with>, e.g. --baseline 0087.');
  }
  return done;
}

const url = process.env.DATABASE_URL;
const c = url ? new pg.Client({ connectionString: url, ssl: /@(localhost|127\.0\.0\.1)[:/]/.test(url) ? undefined : { rejectUnauthorized: false } }) : null;
if (!c && !PRINT) { console.error('DATABASE_URL is not set'); process.exit(1); }
try {
  await c?.connect();
  const done = await applied(c);
  const pending = files.filter(f => !done.has(f));
  const base = baseline ? upTo(baseline) : [];

  if (PRINT) {
    process.stdout.write(`-- Swayvo migrations pending: ${pending.length ? `${pending[0]} … ${pending[pending.length - 1]}` : 'none'}\n` +
      `-- Each runs in its own transaction and is recorded in app.schema_migrations.\n\n` +
      `begin;\n${TABLE}\n${record(base)}\ncommit;\n\n` + pending.map(wrap).join('\n'));
  } else if (DRY) {
    console.log(pending.length ? `pending:\n  ${pending.join('\n  ')}` : 'nothing pending');
  } else {
    await c!.query(`begin; ${TABLE} ${record(base)} commit;`);
    for (const f of pending) {
      process.stdout.write(`applying ${f} … `);
      try { await c!.query(wrap(f)); }
      catch (e) { await c!.query('rollback').catch(() => undefined); console.log('failed'); throw new Error(`${f}: ${(e as Error).message}`); }
      console.log('done');
    }
    console.log(pending.length ? `applied ${pending.length} migration(s)` : 'nothing pending');
  }
} catch (e) {
  console.error((e as Error).message);
  process.exitCode = 1;
} finally {
  await c?.end();
}
