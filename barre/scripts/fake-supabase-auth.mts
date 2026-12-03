/**
 * A stand-in for Supabase Auth, for scripts/hosted-e2e.mts only: just enough
 * of GoTrue's HTTP API for supabase-js and the hosted server to sign people
 * in for real (password, emailed link or code, password reset, invitation),
 * change a password and sign out on one device or everywhere.
 *
 * Tokens are signed with the local HS256 secret the e2e server trusts, carry
 * a session_id, and sessions live in the test database's auth.sessions, as
 * on Supabase, so the server's "is this sign-in still current?" check
 * (0090) is the real one. Emails are not sent: they wait in `outbox`, with
 * the link Swayvo's templates would build (supabase/email-templates).
 *
 * Supabase's own rules, as far as the checks need them: a password of at
 * least 10 characters (the setting HOSTING-SETUP recommends), one email per
 * address a minute (429 over_email_send_rate_limit), and only the service
 * key may invite.
 */
import { createServer, type IncomingMessage, type ServerResponse } from 'node:http';
import { randomUUID, randomBytes, createHash } from 'node:crypto';
import pg from 'pg';
import { SignJWT } from 'jose';

export type FakeUser = { id: string; email: string; password: string | null; confirmed: boolean; meta: Record<string, unknown> };
export type Mail = { type: 'magiclink' | 'signup' | 'recovery' | 'invite'; email: string; redirectTo: string; tokenHash: string; code: string; at: number; used?: boolean };

/**
 * `other` takes every request outside /auth/v1 (Supabase serves Auth, Storage
 * and the rest from one origin): it gets the request unread, and answers it.
 */
export type OtherHandler = (req: IncomingMessage, res: ServerResponse) => void | Promise<void>;

export async function startFakeAuth(o: { port: number; url: string; secret: string; dbUrl: string; serviceKey: string; other?: OtherHandler }) {
  const users = new Map<string, FakeUser>();            // by email
  const refresh = new Map<string, { userId: string; sessionId: string }>();
  const outbox: Mail[] = [];
  const db = new pg.Client({ connectionString: o.dbUrl }); await db.connect();
  const byId = (id: string) => [...users.values()].find(u => u.id === id);

  const sign = (u: FakeUser, sessionId: string, method: string) => new SignJWT({
    role: 'authenticated', email: u.email, session_id: sessionId, user_metadata: u.meta, is_anonymous: false,
    amr: [{ method, timestamp: Math.floor(Date.now() / 1000) }],
  }).setProtectedHeader({ alg: 'HS256', typ: 'JWT' }).setIssuer(`${o.url}/auth/v1`).setAudience('authenticated')
    .setSubject(u.id).setIssuedAt().setExpirationTime('1h').sign(new TextEncoder().encode(o.secret));
  const userJson = (u: FakeUser) => ({ id: u.id, aud: 'authenticated', role: 'authenticated', email: u.email,
    email_confirmed_at: u.confirmed ? new Date().toISOString() : null, user_metadata: u.meta, app_metadata: { provider: 'email' },
    identities: [], created_at: new Date().toISOString(), updated_at: new Date().toISOString() });
  async function session(u: FakeUser, sessionId?: string, method = 'otp') {
    const sid = sessionId ?? randomUUID();
    if (!sessionId) await db.query(`insert into auth.sessions (id, user_id) values ($1, $2)`, [sid, u.id]);
    const rt = randomBytes(16).toString('hex');
    refresh.set(rt, { userId: u.id, sessionId: sid });
    return { access_token: await sign(u, sid, method), token_type: 'bearer', expires_in: 3600,
             expires_at: Math.floor(Date.now() / 1000) + 3600, refresh_token: rt, user: userJson(u) };
  }
  const live = async (sid: string) => (await db.query(`select 1 from auth.sessions where id = $1`, [sid])).rowCount === 1;
  function claims(req: IncomingMessage): { sub: string; session_id: string } | null {
    const t = /^Bearer (.+)$/.exec(req.headers.authorization ?? '')?.[1];
    if (!t) return null;
    try { return JSON.parse(Buffer.from(t.split('.')[1]!, 'base64url').toString()); } catch { return null; }
  }
  function mail(type: Mail['type'], email: string, redirectTo: string | null): Mail | 'busy' {
    const last = outbox.filter(m => m.email === email).at(-1);
    if (last && Date.now() - last.at < 60_000) return 'busy';
    const m: Mail = { type, email, redirectTo: redirectTo ?? `${o.url}/`, at: Date.now(),
                      tokenHash: createHash('sha256').update(randomBytes(16)).digest('hex'), code: String(10_000_000 + Math.floor(Math.random() * 89_999_999)) };
    outbox.push(m);
    return m;
  }
  const busy = (res: ServerResponse) => send(res, 429, { code: 'over_email_send_rate_limit', msg: 'For security purposes, you can only request this after 59 seconds.' });
  function send(res: ServerResponse, status: number, body?: unknown) {
    res.writeHead(status, { 'content-type': 'application/json', 'access-control-allow-origin': '*',
      'access-control-expose-headers': 'x-supabase-api-version', 'x-supabase-api-version': '2024-01-01' });
    res.end(body === undefined ? '' : JSON.stringify(body));
  }
  const weak = (pw: unknown) => typeof pw !== 'string' || pw.length < 10;

  const server = createServer(async (req, res) => {
    if (o.other && !/^\/auth\/v1(\/|$)/.test(new URL(req.url ?? '/', o.url).pathname)) return o.other(req, res);
    if (req.method === 'OPTIONS') {
      res.writeHead(204, { 'access-control-allow-origin': '*', 'access-control-allow-methods': 'GET,POST,PUT,DELETE,OPTIONS',
        'access-control-allow-headers': '*', 'access-control-max-age': '600' });
      return res.end();
    }
    const u = new URL(req.url ?? '/', o.url);
    let body: Record<string, any> = {};
    try { const raw = await new Promise<string>(r => { let s = ''; req.on('data', d => { s += d; }); req.on('end', () => r(s)); }); body = raw ? JSON.parse(raw) : {}; } catch { /* empty */ }
    const path = u.pathname.replace(/^\/auth\/v1/, '');
    const redirectTo = u.searchParams.get('redirect_to');
    try {
      if (path === '/token' && u.searchParams.get('grant_type') === 'password') {
        const user = users.get(String(body.email ?? '').toLowerCase());
        if (!user || !user.password || user.password !== body.password) return send(res, 400, { code: 'invalid_credentials', msg: 'Invalid login credentials' });
        return send(res, 200, await session(user, undefined, 'password'));
      }
      if (path === '/token' && u.searchParams.get('grant_type') === 'refresh_token') {
        const r = refresh.get(String(body.refresh_token));
        const user = r && byId(r.userId);
        if (!r || !user || !await live(r.sessionId)) return send(res, 400, { code: 'refresh_token_not_found', msg: 'Invalid Refresh Token' });
        refresh.delete(String(body.refresh_token));
        return send(res, 200, await session(user, r.sessionId));
      }
      if (path === '/user' && req.method === 'GET') {
        const c = claims(req); const user = c && byId(c.sub);
        if (!c || !user || !await live(c.session_id)) return send(res, 403, { code: 'session_not_found', msg: 'Session not found' });
        return send(res, 200, userJson(user));
      }
      if (path === '/user' && req.method === 'PUT') {
        const c = claims(req); const user = c && byId(c.sub);
        if (!c || !user || !await live(c.session_id)) return send(res, 403, { code: 'session_not_found', msg: 'Session not found' });
        if (body.password !== undefined) {
          if (weak(body.password)) return send(res, 422, { code: 'weak_password', msg: 'Password should be at least 10 characters.', weak_password: { reasons: ['length'] } });
          if (body.password === user.password) return send(res, 422, { code: 'same_password', msg: 'New password should be different from the old password.' });
          user.password = body.password;
        }
        if (body.data) user.meta = { ...user.meta, ...body.data };
        return send(res, 200, userJson(user));
      }
      if (path === '/logout') {
        const c = claims(req);
        if (!c) return send(res, 401, { code: 'no_authorization', msg: 'No token' });
        const scope = u.searchParams.get('scope') ?? 'global';
        if (scope === 'global') await db.query(`delete from auth.sessions where user_id = $1`, [c.sub]);
        else if (scope === 'others') await db.query(`delete from auth.sessions where user_id = $1 and id <> $2`, [c.sub, c.session_id]);
        else await db.query(`delete from auth.sessions where id = $1`, [c.session_id]);
        return send(res, 204);
      }
      if (path === '/otp') {
        const email = String(body.email ?? '').toLowerCase();
        let user = users.get(email);
        if (!user && body.create_user === false) return send(res, 422, { code: 'otp_disabled', msg: 'Signups not allowed for otp' });
        if (!user) { user = { id: randomUUID(), email, password: null, confirmed: false, meta: {} }; users.set(email, user); }
        const m = mail(user.confirmed ? 'magiclink' : 'signup', email, redirectTo);
        return m === 'busy' ? busy(res) : send(res, 200, {});
      }
      if (path === '/recover') {
        const email = String(body.email ?? '').toLowerCase();
        if (users.get(email)) { const m = mail('recovery', email, redirectTo); if (m === 'busy') return busy(res); }
        return send(res, 200, {});   // the same answer whether or not the address has a sign-in
      }
      if (path === '/invite') {
        if (req.headers.apikey !== o.serviceKey) return send(res, 401, { code: 'not_admin', msg: 'User not allowed' });
        const email = String(body.email ?? '').toLowerCase();
        if (users.get(email)?.confirmed) return send(res, 422, { code: 'email_exists', msg: 'A user with this email address has already been registered' });
        if (!users.get(email)) users.set(email, { id: randomUUID(), email, password: null, confirmed: false, meta: {} });
        const m = mail('invite', email, redirectTo);
        return m === 'busy' ? busy(res) : send(res, 200, userJson(users.get(email)!));
      }
      if (path === '/verify' && req.method === 'POST') {
        const m = body.token_hash
          ? outbox.find(x => x.tokenHash === body.token_hash && !x.used)
          : outbox.find(x => x.email === String(body.email ?? '').toLowerCase() && x.code === String(body.token) && !x.used);
        if (!m || Date.now() - m.at > 3_600_000) return send(res, 403, { code: 'otp_expired', msg: 'Token has expired or is invalid' });
        m.used = true;
        const user = users.get(m.email)!;
        user.confirmed = true;
        return send(res, 200, await session(user));
      }
      return send(res, 404, { code: 'not_found', msg: `fake auth: ${req.method} ${path}` });
    } catch (e) {
      return send(res, 500, { code: 'unexpected_failure', msg: (e as Error).message });
    }
  });
  await new Promise<void>(r => server.listen(o.port, '127.0.0.1', r));

  return {
    users, outbox,
    addUser: (u: Omit<FakeUser, 'meta'> & { meta?: Record<string, unknown> }) => { users.set(u.email, { meta: {}, ...u }); },
    /** The link Swayvo's email template builds for this message. */
    linkFor: (m: Mail) => `${m.redirectTo}#token_hash=${m.tokenHash}&type=${m.type === 'signup' ? 'email' : m.type}`,
    lastMail: (email: string, type?: Mail['type']) => outbox.filter(m => m.email === email && (!type || m.type === type)).at(-1),
    close: async () => { server.close(); await db.end(); },
  };
}
