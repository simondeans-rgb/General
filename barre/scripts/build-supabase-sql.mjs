/* Builds Swayvo's database for a hosted Supabase project as a few SQL files that can be
   pasted, in order, into the project's SQL Editor (or run with psql).

   Same migrations as everywhere else, with one change: Supabase already owns the
   auth.jwt(), auth.uid() and auth.role() functions (they read the same
   request.jwt.claims setting Swayvo uses), so Swayvo's copies are created only
   where they are missing. Everything else runs unchanged.

   Usage:  node scripts/build-supabase-sql.mjs [--seed] [--out <dir>] [--until <NNNN>]
   Output: supabase/sql/NN-schema.sql … and, with --seed, 99-demo-school.sql
           (--out writes them elsewhere, e.g. for the hosted end-to-end check)

   A database loaded from these files already has every migration; record
   that with scripts/supabase-apply.mts --baseline, and from then on apply
   new migrations with scripts/supabase-apply.mts (or print them with --print). */
import { readdirSync, readFileSync, writeFileSync, mkdirSync, rmSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { execFileSync } from 'node:child_process';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const dir = join(root, 'src/lib/db/migrations');
const outAt = process.argv.indexOf('--out');
const out = outAt > 0 ? process.argv[outAt + 1] : join(root, 'supabase/sql');
const PART_LIMIT = 300_000; // characters per file, comfortable for the SQL Editor

const AUTH_FNS = /create or replace function auth\.(jwt|uid|role)\(\)[\s\S]*?\n\$\$;\n/g;
const AUTH_GUARD = `-- Supabase provides auth.jwt(), auth.uid() and auth.role(); create Swayvo's only where missing.
do $guard$ begin
  if to_regprocedure('auth.jwt()') is null then
    execute $f$create function auth.jwt() returns jsonb language sql stable as $b$
      select coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb, '{}'::jsonb) $b$$f$;
  end if;
  if to_regprocedure('auth.uid()') is null then
    execute $f$create function auth.uid() returns uuid language sql stable as $b$
      select nullif(auth.jwt() ->> 'sub', '')::uuid $b$$f$;
  end if;
  if to_regprocedure('auth.role()') is null then
    execute $f$create function auth.role() returns text language sql stable as $b$
      select coalesce(auth.jwt() ->> 'role', 'anon') $b$$f$;
  end if;
end $guard$;
`;

const untilAt = process.argv.indexOf('--until');   // only migrations up to this number (tests)
const until = untilAt > 0 ? process.argv[untilAt + 1].padStart(4, '0') : null;
const files = readdirSync(dir).filter(f => f.endsWith('.sql') && (!until || f.slice(0, 4) <= until)).sort();
const chunks = files.map(f => {
  let sql = readFileSync(join(dir, f), 'utf8');
  if (f.startsWith('0001_')) {
    let first = true;
    sql = sql.replace(AUTH_FNS, () => (first ? (first = false, AUTH_GUARD) : ''));
    if (first) throw new Error('0001: auth functions not found — update build-supabase-sql.mjs');
  }
  return { f, sql: `-- ── ${f} ${'─'.repeat(Math.max(0, 70 - f.length))}\n${sql}\n` };
});

rmSync(out, { recursive: true, force: true });
mkdirSync(out, { recursive: true });
const parts = [];
let cur = [];
let size = 0;
for (const c of chunks) {
  if (cur.length && size + c.sql.length > PART_LIMIT) { parts.push(cur); cur = []; size = 0; }
  cur.push(c); size += c.sql.length;
}
if (cur.length) parts.push(cur);

parts.forEach((p, i) => {
  const n = String(i + 1).padStart(2, '0');
  const head = `-- Swayvo database, part ${i + 1} of ${parts.length}: ${p[0].f} – ${p[p.length - 1].f}\n` +
    `-- Run the parts in order. Each runs as one transaction: if anything fails, nothing in this part is kept.\n\n`;
  writeFileSync(join(out, `${n}-schema.sql`), head + 'begin;\n\n' + p.map(c => c.sql).join('') + '\ncommit;\n');
});

if (process.argv.includes('--seed')) {
  // The demo school (Northstar Dance Academy), dated from today. Synthetic data only.
  const sql = execFileSync('npx', ['tsx', '-e',
    "import('./src/lib/db/seed/data.ts').then(m => process.stdout.write(m.buildSeedSql({})))"],
    { cwd: root, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  writeFileSync(join(out, '99-demo-school.sql'),
    `-- Swayvo demo school (synthetic data only). Optional: for staging and demos, never production.\n\nbegin;\n-- Seeding writes across every school table, as a trusted server job would.\nset local role service_role;\n${sql}\ncommit;\n`);
}
console.log(`${outAt > 0 ? out : 'supabase/sql'}: ${parts.length} schema part(s)${process.argv.includes('--seed') ? ' + demo school' : ''}`);
