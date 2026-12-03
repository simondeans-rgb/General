/**
 * Running statements as the signed-in person, or as the service. Server only.
 *
 * asCaller is /api/db's setup (db-route.ts) for routes that run their own,
 * fixed statements: one transaction, the Swayvo account looked up from the
 * verified token as service_role, claims set, then `set local role
 * authenticated` — so every rule in the database applies exactly as it does
 * to /api/db. Nothing the browser sends chooses who that is.
 *
 * serviceQuery is for server jobs and provider webhooks, which act for no
 * one in particular: each statement is its own transaction as service_role
 * (`set local`, so nothing carries over through a transaction pooler).
 */
import type { Identity } from './auth';
import { accountFor, type Conn, type PoolLike } from './db-route';

export type Q = (sql: string, params?: unknown[]) => Promise<Record<string, unknown>[]>;

export async function asCaller<T>(pool: PoolLike, who: Identity, studio: string | null, mode: 'read' | 'write',
                                  fn: (q: Q) => Promise<T>, statementTimeoutMs = 15_000): Promise<T> {
  const c = await pool.connect();
  let broken = false;
  try {
    await c.query(mode === 'read' ? 'begin transaction read only' : 'begin');
    await c.query(`select set_config('statement_timeout', $1, true)`, [String(statementTimeoutMs)]);
    await c.query('set local role service_role');
    const sub = await accountFor(c, who);
    const claims = sub
      ? { sub, role: 'authenticated', ...(studio ? { studio } : {}), ...(who.email ? { email: who.email } : {}) }
      : { role: 'anon' };
    await c.query(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify(claims)]);
    await c.query('set local role authenticated');
    const out = await fn(async (sql, params) => (await c.query(sql, params)).rows);
    await c.query(mode === 'read' ? 'rollback' : 'commit');
    return out;
  } catch (e) {
    try { await c.query('rollback'); } catch { broken = true; }
    throw e;
  } finally {
    c.release(broken);
  }
}

/** One connection for a job; each statement commits on its own, as service_role. */
export async function withService<T>(pool: PoolLike, fn: (q: Q) => Promise<T>): Promise<T> {
  const c: Conn = await pool.connect();
  let broken = false;
  try {
    return await fn(async (sql, params) => {
      await c.query('begin');
      try {
        await c.query('set local role service_role');
        const r = await c.query(sql, params);
        await c.query('commit');
        return r.rows;
      } catch (e) {
        try { await c.query('rollback'); } catch { broken = true; }
        throw e;
      }
    });
  } finally {
    c.release(broken);
  }
}
