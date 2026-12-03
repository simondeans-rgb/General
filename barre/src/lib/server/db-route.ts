/**
 * The hosted data path: POST /api/db. Server only.
 *
 * The browser sends { mode, hash, params, studio }. Never SQL, and never who
 * it is: identity comes only from the verified Supabase access token. For
 * each request, in one transaction:
 *
 *   begin [read only]                         mode 'read' is read only, as in the demo
 *   set local role service_role               to look up the Swayvo account
 *   select … from user_account where auth_user_id = <verified token sub>
 *   set_config('request.jwt.claims', { sub: <that account>, role, studio?, email? }, true)
 *   set local role authenticated              never the connection's own role
 *   <the allowlisted statement, parameters bound>
 *   commit (write) | rollback (read)
 *
 * Because only allowlisted statements run, nothing the browser sends can
 * `reset role` or set its own claims.
 */
import { bearer, type Verifier, type Identity } from './auth';

export type Conn = {
  query: (sql: string, params?: unknown[]) => Promise<{ rows: Record<string, unknown>[]; fields?: { name: string; dataTypeID: number }[] }>;
  release: (err?: boolean | Error) => void;
};
export type PoolLike = { connect: () => Promise<Conn> };

export type DbDeps = {
  pool: PoolLike;
  verify: Verifier;
  allowlist: ReadonlyMap<string, string>;
  limits?: Partial<Limits>;
  /** Where server-side failures are reported (never to the browser). */
  log?: (msg: string, err?: unknown) => void;
};

export type Limits = {
  /** Largest request body, bytes (an import sends a spreadsheet's rows). */
  bodyBytes: number;
  /** Most parameters in one statement. */
  params: number;
  /** Most rows one statement may return. */
  rows: number;
  /** Requests per minute per person (or per address when signed out). */
  perMinute: number;
  /** Longest a statement may run. */
  statementTimeoutMs: number;
};
export const DEFAULT_LIMITS: Limits = { bodyBytes: 2_000_000, params: 64, rows: 20_000, perMinute: 900, statementTimeoutMs: 15_000 };

export type DbRequest = {
  authorization: string | null;
  /** The raw body, as text (its size is checked before parsing). */
  body: string;
  /** For rate limiting signed-out callers. */
  ip?: string | null;
};
export type DbResponse = { status: number; json: unknown };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const HASH = /^[0-9a-f]{16}$/;

/* ── Rate limit: a fixed window per key, per server instance ─────────────── */
const windows = new Map<string, { start: number; n: number }>();
export function rateLimited(key: string, perMinute: number, now = Date.now()): boolean {
  const w = windows.get(key);
  if (!w || now - w.start >= 60_000) {
    if (windows.size > 50_000) windows.clear();
    windows.set(key, { start: now, n: 1 });
    return false;
  }
  w.n++;
  return w.n > perMinute;
}
export function resetRateLimits() { windows.clear(); }

/* ── Who the verified user is here, briefly cached ───────────────────────── */
type Mapped = { sub: string; at: number };
const accounts = new Map<string, Mapped>();
const ACCOUNT_TTL = 30_000;
export function forgetAccounts(authId?: string) { if (authId) accounts.delete(authId); else accounts.clear(); }

/** The user_account id to run as. A linked Supabase user is their account; an
 *  unlinked one runs under their own Supabase id, which owns nothing (they
 *  see nothing) until they accept an invitation or are linked (0088). */
export async function accountFor(c: Conn, who: Identity): Promise<string | null> {
  const hit = accounts.get(who.authId);
  if (hit && Date.now() - hit.at < ACCOUNT_TTL) return hit.sub;
  const { rows } = await c.query(
    `select id::text, auth_user_id::text from user_account where auth_user_id = $1 or id = $1`, [who.authId]);
  const linked = rows.find(r => r.auth_user_id === who.authId);
  const same = rows.find(r => r.id === who.authId);
  // An account with this id that belongs to a different sign-in: run as nobody.
  const sub = linked ? String(linked.id) : same && same.auth_user_id ? null : who.authId;
  if (sub) accounts.set(who.authId, { sub, at: Date.now() });
  return sub;
}

/* ── Is the sign-in still current? ────────────────────────────────────────── */
// A Supabase access token stays valid for its hour even after its session was
// ended ("sign out everywhere", or a password reset that ends other sessions).
// The server asks the database whether the token's session still exists
// (0090), so an ended sign-in stops working within LIVE_TTL, not an hour.
const live = new Map<string, number>();
const LIVE_TTL = 30_000;
export function forgetSessions() { live.clear(); }
/** Call as a role that may run app.auth_session_live (service_role). */
export async function sessionLive(c: Conn, who: Identity): Promise<boolean> {
  if (!who.sessionId) return true;
  const at = live.get(who.sessionId);
  if (at && Date.now() - at < LIVE_TTL) return true;
  const { rows } = await c.query(`select app.auth_session_live($1) as live`, [who.sessionId]);
  const ok = rows[0]?.live === true;
  if (ok) { if (live.size > 50_000) live.clear(); live.set(who.sessionId, Date.now()); }
  return ok;
}
export const ENDED = 'SIGNED_OUT: you were signed out. Sign in again.';

/* ── Values in and out ───────────────────────────────────────────────────── */
/** Bytes travel as { $bytes: base64 } (lib/db/client.ts encodes them). */
function decodeParam(v: unknown): unknown {
  if (v && typeof v === 'object' && !Array.isArray(v) && typeof (v as { $bytes?: unknown }).$bytes === 'string'
      && Object.keys(v).length === 1) return Buffer.from((v as { $bytes: string }).$bytes, 'base64');
  return v;
}

const DATE_TYPES = new Set([1082, 1114, 1184]);
const DATE_ARRAYS = new Set([1182, 1115, 1185]);
/** Columns the browser turns back into Dates (or bytes), so a row looks
 *  exactly as it does from the demo's database (PGlite gives Date objects). */
function revivers(fields: { name: string; dataTypeID: number }[] | undefined): Record<string, 'date' | 'date[]' | 'bytes'> {
  const out: Record<string, 'date' | 'date[]' | 'bytes'> = {};
  for (const f of fields ?? []) {
    if (DATE_TYPES.has(f.dataTypeID)) out[f.name] = 'date';
    else if (DATE_ARRAYS.has(f.dataTypeID)) out[f.name] = 'date[]';
    else if (f.dataTypeID === 17) out[f.name] = 'bytes';
  }
  return out;
}
function encodeRows(rows: Record<string, unknown>[], types: Record<string, string>) {
  const bytesCols = Object.entries(types).filter(([, t]) => t === 'bytes').map(([k]) => k);
  if (!bytesCols.length) return rows;
  return rows.map(r => {
    const o = { ...r };
    for (const k of bytesCols) if (Buffer.isBuffer(o[k])) o[k] = (o[k] as Buffer).toString('base64');
    return o;
  });
}

/* ── Errors: the sentence people read, never SQL or a stack ──────────────── */
const GENERIC = 'Something went wrong on the server. Try again in a moment.';
export function publicError(e: unknown): { status: number; message: string } {
  const err = e as { code?: string; message?: string };
  const msg = String(err?.message ?? '');
  const code = String(err?.code ?? '');
  const clip = (s: string) => s.slice(0, 500);
  // The database's own rules say "CODE: sentence", written for people.
  if (/^[A-Z_]{3,}:\s/.test(msg)) return { status: 422, message: clip(msg) };
  if (code === '57014') return { status: 503, message: 'TIMEOUT: That took too long. Try again in a moment.' };
  // Refusals (RLS, privileges, a read-only transaction), bad values and
  // broken constraints: the same words the demo shows.
  if (code === '42501' || code === '25006' || code.startsWith('22') || code.startsWith('23') || code === 'P0001' || code === 'P0002') {
    return { status: 422, message: clip(msg) };
  }
  return { status: 500, message: GENERIC };
}

/* ── The handler ─────────────────────────────────────────────────────────── */
export async function handleDb(req: DbRequest, deps: DbDeps): Promise<DbResponse> {
  const L = { ...DEFAULT_LIMITS, ...deps.limits };
  const fail = (status: number, error: string): DbResponse => ({ status, json: { error } });

  if (req.body.length > L.bodyBytes) return fail(413, 'TOO_LARGE: That is more than can be sent at once.');
  let body: { mode?: unknown; hash?: unknown; params?: unknown; studio?: unknown };
  try { body = JSON.parse(req.body); } catch { return fail(400, 'BAD_REQUEST: the request could not be read.'); }
  if (!body || typeof body !== 'object') return fail(400, 'BAD_REQUEST: the request could not be read.');
  const mode = body.mode;
  if (mode !== 'read' && mode !== 'write') return fail(400, 'BAD_REQUEST: unknown mode.');
  if (typeof body.hash !== 'string' || !HASH.test(body.hash)) return fail(400, 'BAD_REQUEST: unknown query.');
  const params = body.params ?? [];
  if (!Array.isArray(params) || params.length > L.params) return fail(400, 'BAD_REQUEST: wrong parameters.');
  const studio = body.studio == null || body.studio === '' ? null : body.studio;
  if (studio !== null && (typeof studio !== 'string' || !UUID.test(studio))) return fail(400, 'BAD_REQUEST: unknown school.');

  const sql = deps.allowlist.get(body.hash);
  if (sql === undefined) return fail(400, 'UNKNOWN_QUERY: this version of the app is out of date. Reload the page.');

  // Identity: the verified token, or nobody. A token that does not verify is
  // refused rather than quietly treated as signed out, so the app can say so.
  const token = bearer(req.authorization);
  let who: Identity | null = null;
  if (token) {
    who = await deps.verify(token);
    if (!who) return fail(401, 'SIGNED_OUT: your sign-in has expired. Sign in again.');
  }
  if (rateLimited(who ? `u:${who.authId}` : `ip:${req.ip ?? 'unknown'}`, L.perMinute)) {
    return fail(429, 'SLOW_DOWN: too many requests at once. Wait a moment and try again.');
  }

  let c: Conn;
  try { c = await deps.pool.connect(); }
  catch (e) { deps.log?.('db connect failed', e); return fail(503, GENERIC); }
  let broken = false;
  try {
    await c.query(mode === 'read' ? 'begin transaction read only' : 'begin');
    await c.query(`select set_config('statement_timeout', $1, true)`, [String(L.statementTimeoutMs)]);
    let claims: Record<string, unknown> = { role: 'anon' };
    if (who) {
      await c.query('set local role service_role');
      if (!await sessionLive(c, who)) {
        await c.query('rollback');
        return fail(401, ENDED);
      }
      const sub = await accountFor(c, who);
      if (sub) claims = { sub, role: 'authenticated', ...(studio ? { studio } : {}), ...(who.email ? { email: who.email } : {}) };
    }
    await c.query(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify(claims)]);
    await c.query('set local role authenticated');
    const r = await c.query(sql, params.map(decodeParam));
    if (r.rows.length > L.rows) {
      await c.query('rollback');
      return fail(413, 'TOO_LARGE: that is more rows than can be shown at once.');
    }
    await c.query(mode === 'read' ? 'rollback' : 'commit');
    const types = revivers(r.fields);
    return { status: 200, json: { rows: encodeRows(r.rows, types), types } };
  } catch (e) {
    try { await c.query('rollback'); } catch { broken = true; }
    const pe = publicError(e);
    if (pe.status === 500) deps.log?.(`db statement ${body.hash} failed`, e);
    return fail(pe.status, pe.message);
  } finally {
    c.release(broken);
  }
}
