/**
 * The server's database connection. Server only.
 *
 * DATABASE_URL is the project's pooled connection string (Supabase: the
 * transaction pooler, port 6543). Kept small: serverless functions each hold
 * their own pool, and the pooler multiplexes them onto real connections.
 * Every statement runs inside a transaction that sets its own claims and
 * role (db-route.ts), so nothing carries from one request to the next even
 * through a transaction pooler.
 *
 * Values come back as the demo's database gives them, so the same screens
 * work unchanged: bigint as a number when it fits, dates as Date objects.
 */
import { Pool, types } from 'pg';

const asNumber = (v: string) => { const n = Number(v); return Number.isSafeInteger(n) ? n : v; };
const PARSERS: Record<number, (v: string) => unknown> = {
  20: asNumber,                                    // int8 (count(*), sums)
  1016: v => (types.getTypeParser(1016 as never) as (s: string) => (string | null)[])(v).map(x => x == null ? x : asNumber(x)),
  1082: v => new Date(v),                          // date: midnight UTC, as PGlite
};

let pool: Pool | null = null;

export function serverPool(): Pool {
  if (pool) return pool;
  const url = process.env.DATABASE_URL;
  if (!url) throw new Error('DATABASE_URL is not set');
  const local = /@(localhost|127\.0\.0\.1)[:/]/.test(url);
  pool = new Pool({
    connectionString: url,
    max: Number(process.env.DATABASE_POOL_MAX ?? 3),
    idleTimeoutMillis: 10_000,
    connectionTimeoutMillis: 5_000,
    // Supabase's certificates are signed by its own authority: give it as
    // DATABASE_CA_CERT (Project Settings → Database → SSL) to verify the
    // server as well as encrypt. Without it the link is encrypted only.
    ssl: local ? undefined : process.env.DATABASE_CA_CERT
      ? { ca: process.env.DATABASE_CA_CERT.replace(/\\n/g, '\n'), rejectUnauthorized: true }
      : { rejectUnauthorized: false },
    types: {
      getTypeParser: ((oid: number, format?: 'text' | 'binary') =>
        PARSERS[oid] ?? types.getTypeParser(oid, format as 'text')) as typeof types.getTypeParser,
    },
  });
  pool.on('error', () => { /* a dropped idle connection: the pool replaces it */ });
  return pool;
}
