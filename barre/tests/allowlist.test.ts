/**
 * The persisted-query allowlist (scripts/build-query-allowlist.mts): hosted
 * mode runs only these statements, so it must hold every one the app sends,
 * and the committed copy must match the source.
 */
import { describe, expect, it, beforeAll } from 'vitest';
import { readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { buildAllowlist, render, isSqlStatement, hashSql, type Built } from '../scripts/build-query-allowlist.mjs';
import { ALLOWLIST } from '../src/lib/db/allowlist.generated';

let built: Built;
beforeAll(async () => { built = await buildAllowlist(); }, 60_000);

describe('the allowlist', () => {
  it('has no statement whose text cannot be known before it runs', () => {
    expect(built.problems).toEqual([]);
  });

  it('the committed allowlist.generated.ts is up to date', () => {
    const have = readFileSync(join(__dirname, '../src/lib/db/allowlist.generated.ts'), 'utf8');
    expect(have === render(built.entries), 'run: npx tsx scripts/build-query-allowlist.mts').toBe(true);
  });

  it('holds every SQL statement every repository module exports', async () => {
    const dir = join(__dirname, '../src/lib/repos');
    const missing: string[] = [];
    let n = 0;
    for (const f of readdirSync(dir).filter(f => f.endsWith('.ts'))) {
      const mod = await import(join(dir, f)) as Record<string, unknown>;
      for (const [k, v] of Object.entries(mod)) {
        const all = typeof v === 'string' ? [v] : v && typeof v === 'object' ? Object.values(v).filter(x => typeof x === 'string') as string[] : [];
        for (const s of all) if (isSqlStatement(s)) { n++; if (!ALLOWLIST.has(hashSql(s))) missing.push(`${f} ${k}`); }
      }
    }
    expect(n).toBeGreaterThan(500);
    expect(missing).toEqual([]);
  });

  it('maps each hash to exactly its own text', () => {
    for (const [h, s] of ALLOWLIST) expect(hashSql(s)).toBe(h);
  });

  it('tells SQL from interface copy', () => {
    expect(isSqlStatement('select * from app.thing($1)')).toBe(true);
    expect(isSqlStatement('\n  -- a comment\n  with x as (select 1) select * from x')).toBe(true);
    expect(isSqlStatement('select 1')).toBe(true);
    expect(isSqlStatement('Select a class')).toBe(false);
    expect(isSqlStatement('select a class to see its register')).toBe(false);
    expect(isSqlStatement('array(select 1)')).toBe(false);
  });
});
