/**
 * POST /api/invite-email: email an invitation through Supabase Auth. Server only.
 *
 * The office makes an invitation as before (app.create_invitation) and holds
 * its link. Asking for it to be emailed sends the link's token here, with the
 * person's own access token. In one transaction, as that person:
 *
 *   app.invitation_to_email(token)   who it goes to, only if they may see it,
 *                                    still usable, and not emailed too often
 *
 * then Supabase Auth sends its "invite" email (a new address) or, for someone
 * who already has a Swayvo sign-in, its sign-in link email. Either link lands
 * on /auth/confirm and then the invitation page, signed in with that address.
 * The send counts only if the email went (commit after, rollback on failure).
 *
 * Needs SUPABASE_SERVICE_ROLE_KEY (Supabase's secret key, server only): only
 * the admin API can send an invitation. Without it the route says so and the
 * office copies the link as before.
 */
import { bearer, type Verifier } from './auth';
import { accountFor, ENDED, publicError, rateLimited, sessionLive, type PoolLike } from './db-route';

/** `about` goes into the invitation email (Supabase's {{ .Data }}): the school's name and the role. */
export type InviteSend = (email: string, redirectTo: string, about?: { studio_name: string; role: string }) => Promise<InviteSendResult>;
export type InviteSendResult =
  | { ok: true; how: 'invite' | 'link' }
  | { ok: false; status: number; code?: string; message?: string };

export type InviteDeps = {
  pool: PoolLike;
  verify: Verifier;
  /** Null when the server has no Supabase secret key. */
  send: InviteSend | null;
  log?: (msg: string, err?: unknown) => void;
};

export type InviteRequest = { authorization: string | null; body: string; origin: string };
type Res = { status: number; json: unknown };

const TOKEN = /^[A-Za-z0-9_-]{16,128}$/;

/** What the office reads when Supabase would not send. */
export function sendRefusal(r: Extract<InviteSendResult, { ok: false }>): Res {
  const code = r.code ?? '';
  if (r.status === 429 || /rate_limit/.test(code)) {
    return { status: 429, json: { error: 'SLOW_DOWN: too many emails have gone out in the last hour. Copy the link and send it yourself, or try again later.' } };
  }
  if (code === 'email_address_not_authorized') {
    return { status: 422, json: { error: 'NOT_SET_UP: sign-in email is not switched on for addresses outside the team yet. Copy the link and send it yourself.' } };
  }
  if (code === 'email_address_invalid' || code === 'validation_failed') {
    return { status: 422, json: { error: 'INVALID: Supabase would not send to that address. Check it, and make a new invitation if it is wrong.' } };
  }
  return { status: 502, json: { error: 'NOT_SENT: the email could not be sent just now. Copy the link and send it yourself, or try again in a moment.' } };
}

export async function handleInviteEmail(req: InviteRequest, deps: InviteDeps): Promise<Res> {
  const fail = (status: number, error: string): Res => ({ status, json: { error } });
  const token = bearer(req.authorization);
  if (!token) return fail(401, 'SIGNED_OUT: sign in first.');
  const who = await deps.verify(token);
  if (!who) return fail(401, 'SIGNED_OUT: your sign-in has expired. Sign in again.');
  if (req.body.length > 2000) return fail(413, 'TOO_LARGE: That is more than can be sent at once.');
  let invite: unknown;
  try { invite = (JSON.parse(req.body) as { token?: unknown })?.token; } catch { return fail(400, 'BAD_REQUEST: the request could not be read.'); }
  if (typeof invite !== 'string' || !TOKEN.test(invite)) return fail(400, 'BAD_REQUEST: that is not an invitation link.');
  if (!deps.send) return fail(501, 'NOT_SET_UP: emailing invitations is not switched on here. Copy the link and send it yourself.');
  if (rateLimited(`invite:${who.authId}`, 20)) return fail(429, 'SLOW_DOWN: that is a lot of invitations at once. Wait a minute and try again.');

  const c = await deps.pool.connect();
  let broken = false;
  try {
    await c.query('begin');
    await c.query('set local role service_role');
    if (!await sessionLive(c, who)) { await c.query('rollback'); return fail(401, ENDED); }
    const sub = await accountFor(c, who);
    if (!sub) { await c.query('rollback'); return fail(403, 'FORBIDDEN: only the school office can send invitations.'); }
    await c.query(`select set_config('request.jwt.claims', $1, true)`,
      [JSON.stringify({ sub, role: 'authenticated', ...(who.email ? { email: who.email } : {}) })]);
    await c.query('set local role authenticated');
    const { rows } = await c.query(`select email, studio_name, role::text from app.invitation_to_email($1)`, [invite]);
    const email = String(rows[0]?.email ?? '');
    if (!email) { await c.query('rollback'); return fail(422, 'INVALID: this invitation link is not valid'); }

    const next = `/invite/?token=${invite}`;
    const redirectTo = `${req.origin.replace(/\/+$/, '')}/auth/confirm/?next=${encodeURIComponent(next)}`;
    const sent = await deps.send(email, redirectTo, { studio_name: String(rows[0]!.studio_name ?? ''), role: String(rows[0]!.role ?? '') });
    if (!sent.ok) {
      await c.query('rollback');
      deps.log?.(`invite email refused: ${sent.status} ${sent.code ?? ''} ${sent.message ?? ''}`);
      return sendRefusal(sent);
    }
    await c.query('commit');
    return { status: 200, json: { sent: sent.how, email } };
  } catch (e) {
    try { await c.query('rollback'); } catch { broken = true; }
    const pe = publicError(e);
    if (pe.status === 500) deps.log?.('invite email failed', e);
    return fail(pe.status, pe.message);
  } finally {
    c.release(broken);
  }
}

/**
 * Supabase Auth's admin "invite" (a new address), or its sign-in link for an
 * address that already has a sign-in. `secretKey` is the service role key or
 * a new-style secret key (sb_secret_…), which goes only in `apikey`.
 */
export function supabaseInviteSender(supabaseUrl: string, secretKey: string, anonKey: string,
                                     fetcher: typeof fetch = fetch): InviteSend {
  const base = `${supabaseUrl.replace(/\/+$/, '')}/auth/v1`;
  const admin: Record<string, string> = secretKey.startsWith('sb_secret_')
    ? { apikey: secretKey } : { apikey: secretKey, authorization: `Bearer ${secretKey}` };
  const read = async (r: Response) => {
    const j = await r.json().catch(() => ({})) as { error_code?: string; code?: string | number; msg?: string; message?: string };
    return { code: typeof j.error_code === 'string' ? j.error_code : typeof j.code === 'string' ? j.code : undefined, message: j.msg ?? j.message };
  };
  return async (email, redirectTo, about) => {
    const q = `?redirect_to=${encodeURIComponent(redirectTo)}`;
    try {
      const r = await fetcher(`${base}/invite${q}`, {
        method: 'POST', headers: { ...admin, 'content-type': 'application/json' },
        body: JSON.stringify({ email, ...(about ? { data: about } : {}) }), signal: AbortSignal.timeout(8000),
      });
      if (r.ok) return { ok: true, how: 'invite' };
      const e = await read(r);
      if (!(r.status === 422 && (e.code === 'email_exists' || e.code === 'user_already_exists' || /already been registered/i.test(e.message ?? '')))) {
        return { ok: false, status: r.status, ...e };
      }
      // Already has a sign-in: their usual sign-in link, landing on the invitation.
      const l = await fetcher(`${base}/otp${q}`, {
        method: 'POST', headers: { apikey: anonKey, 'content-type': 'application/json' },
        body: JSON.stringify({ email, create_user: false }), signal: AbortSignal.timeout(8000),
      });
      if (l.ok) return { ok: true, how: 'link' };
      return { ok: false, status: l.status, ...(await read(l)) };
    } catch (e) {
      return { ok: false, status: 0, message: (e as Error).message };
    }
  };
}
