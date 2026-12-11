/**
 * Delivery receipts from the email and text providers:
 * POST /api/delivery/receipt/<provider>/  (brevo | postmark | resend | twilio). Server only.
 *
 * Each provider proves the call is theirs in its own way; a receipt that does
 * not prove it is refused before anything is read. A provider with no secret
 * configured is refused too (503), so nothing is accepted until a provider is
 * really connected. A verified receipt goes to app.delivery_receipt (0077),
 * which is idempotent: the same receipt twice changes nothing.
 *
 *   brevo     Brevo does not sign its webhooks, so the URL carries a secret: HTTP
 *             Basic auth whose password is BREVO_WEBHOOK_SECRET
 *             (https://swayvo:<secret>@<app>/api/delivery/receipt/brevo/), or
 *             "Authorization: Bearer <secret>" set as the webhook's token, or
 *             ?key=<secret> on the address (…/api/delivery/receipt/brevo/?key=<secret>).
 *             Email: delivered → delivered; hard_bounce, invalid_email, blocked
 *             → bounced; spam/complaint → complained; error → failed. Text:
 *             delivered → delivered; hardBounce/rejected/blacklisted → bounced.
 *   postmark  HTTP Basic auth on the webhook URL; the password must equal
 *             POSTMARK_WEBHOOK_SECRET (set the webhook URL to
 *             https://swayvo:<secret>@<app>/api/delivery/receipt/postmark/).
 *             Delivery → delivered; a hard bounce → bounced; SpamComplaint → complained.
 *   resend    Svix signature headers (svix-id, svix-timestamp, svix-signature),
 *             HMAC-SHA256 with RESEND_WEBHOOK_SECRET (whsec_…), at most 5 minutes old.
 *             email.delivered / email.bounced / email.complained.
 *   twilio    X-Twilio-Signature: HMAC-SHA1 of the callback URL and the sorted
 *             form fields with TWILIO_TOKEN. The URL must be exactly the one
 *             Twilio calls (TWILIO_STATUS_CALLBACK_URL, else the request's).
 *             delivered → delivered; undelivered → bounced; failed → failed.
 *
 * Answers: 200 (recorded, ignored, or a message we never sent), 401 (not
 * proven), 400 (unreadable), 503 (provider not connected), 500 (try again).
 */
import { createHmac, timingSafeEqual } from 'node:crypto';
import { withService } from './caller';
import type { PoolLike } from './db-route';
import { recordReceipt } from '../delivery/providers';

export type ReceiptProvider = 'brevo' | 'postmark' | 'resend' | 'twilio';
export type ReceiptSecrets = { brevo?: string; postmark?: string; resend?: string; twilio?: string; twilioUrl?: string };
export type ReceiptDeps = { pool: PoolLike; secrets: ReceiptSecrets; log?: (msg: string, err?: unknown) => void; now?: () => number };
export type ReceiptRequest = { url: string; headers: Headers; body: string };
type Event = 'delivered' | 'bounced' | 'failed' | 'complained';
type Parsed = { ref: string; event: Event; reason?: string } | null;

const same = (a: string, b: string) => {
  const x = Buffer.from(a), y = Buffer.from(b);
  return x.length === y.length && timingSafeEqual(x, y);
};

/* ── Proof, per provider ─────────────────────────────────────────────────── */
export function postmarkAuthorised(headers: Headers, secret: string): boolean {
  const m = /^Basic\s+([A-Za-z0-9+/=]+)$/i.exec(headers.get('authorization') ?? '');
  if (!m) return false;
  const decoded = Buffer.from(m[1]!, 'base64').toString('utf8');
  const i = decoded.indexOf(':');
  return i >= 0 && same(decoded.slice(i + 1), secret);
}

/**
 * Brevo: the shared secret as a Basic-auth password, a Bearer token, or the
 * webhook address's ?key= (Brevo's webhook screen takes only an address).
 */
export function brevoAuthorised(headers: Headers, secret: string, url?: string): boolean {
  let key: string | null = null;
  try { key = url ? new URL(url).searchParams.get('key') : null; } catch { /* not a URL */ }
  if (key) return same(key, secret);
  const auth = headers.get('authorization') ?? '';
  const bearer = /^Bearer\s+(.+)$/i.exec(auth);
  if (bearer) return same(bearer[1]!.trim(), secret);
  return postmarkAuthorised(headers, secret);
}

export function svixVerified(headers: Headers, body: string, secret: string, now = Date.now()): boolean {
  const id = headers.get('svix-id'), ts = headers.get('svix-timestamp'), sigs = headers.get('svix-signature');
  if (!id || !ts || !sigs || !/^\d+$/.test(ts)) return false;
  if (Math.abs(now / 1000 - Number(ts)) > 300) return false;
  const key = Buffer.from(secret.replace(/^whsec_/, ''), 'base64');
  const expected = createHmac('sha256', key).update(`${id}.${ts}.${body}`).digest('base64');
  return sigs.split(' ').some(s => s.startsWith('v1,') && same(s.slice(3), expected));
}

export function twilioVerified(headers: Headers, url: string, form: URLSearchParams, token: string): boolean {
  const sig = headers.get('x-twilio-signature');
  if (!sig) return false;
  const keys = [...new Set(form.keys())].sort();
  const data = url + keys.map(k => k + form.getAll(k).join('')).join('');
  return same(createHmac('sha1', token).update(data, 'utf8').digest('base64'), sig);
}

/* ── What happened, per provider ─────────────────────────────────────────── */
const HARD_BOUNCES = new Set(['HardBounce', 'BadEmailAddress', 'ManuallyDeactivated', 'Unsubscribe', 'Blocked', 'SpamNotification']);
export function parsePostmark(j: Record<string, any>): Parsed {
  const ref = typeof j.MessageID === 'string' ? j.MessageID : null;
  if (!ref) return null;
  if (j.RecordType === 'Delivery') return { ref, event: 'delivered' };
  if (j.RecordType === 'SpamComplaint') return { ref, event: 'complained', reason: 'Marked as spam' };
  if (j.RecordType === 'Bounce' && (j.Inactive === true || HARD_BOUNCES.has(j.Type))) {
    return { ref, event: 'bounced', reason: String(j.Description ?? j.Type ?? 'bounced') };
  }
  return null;
}
const BREVO_BOUNCED = new Set(['hard_bounce', 'hardbounce', 'hardBounce', 'invalid_email', 'blocked', 'rejected', 'blacklisted', 'unsubscribed']);
/** Email events carry "message-id"; text events carry "messageId" (or "message_id"). Soft bounces are retried by Brevo. */
export function parseBrevo(j: Record<string, any>): Parsed {
  const raw = j['message-id'] ?? j.messageId ?? j.message_id ?? j.reference;
  const ref = raw != null ? String(raw) : null;
  if (!ref) return null;
  const ev = String(j.event ?? j.msg_status ?? j.status ?? '');
  const reason = String(j.reason ?? j.description ?? j.error ?? ev);
  if (ev === 'delivered') return { ref, event: 'delivered' };
  if (BREVO_BOUNCED.has(ev)) return { ref, event: 'bounced', reason };
  if (ev === 'spam' || ev === 'complaint') return { ref, event: 'complained', reason: 'Marked as spam' };
  if (ev === 'error') return { ref, event: 'failed', reason };
  return null;
}
export function parseResend(j: Record<string, any>): Parsed {
  const ref = typeof j.data?.email_id === 'string' ? j.data.email_id : null;
  if (!ref) return null;
  if (j.type === 'email.delivered') return { ref, event: 'delivered' };
  if (j.type === 'email.bounced') return { ref, event: 'bounced', reason: String(j.data?.bounce?.message ?? 'bounced') };
  if (j.type === 'email.complained') return { ref, event: 'complained', reason: 'Marked as spam' };
  return null;
}
export function parseTwilio(form: URLSearchParams): Parsed {
  const ref = form.get('MessageSid');
  if (!ref) return null;
  const st = form.get('MessageStatus');
  const code = form.get('ErrorCode');
  if (st === 'delivered') return { ref, event: 'delivered' };
  if (st === 'undelivered') return { ref, event: 'bounced', reason: code ? `Twilio error ${code}` : 'undelivered' };
  if (st === 'failed') return { ref, event: 'failed', reason: code ? `Twilio error ${code}` : 'failed' };
  return null;
}

export async function handleReceipt(provider: string, req: ReceiptRequest, deps: ReceiptDeps): Promise<{ status: number; json: unknown }> {
  if (provider !== 'brevo' && provider !== 'postmark' && provider !== 'resend' && provider !== 'twilio') return { status: 404, json: { error: 'unknown provider' } };
  const secret = deps.secrets[provider];
  if (!secret) return { status: 503, json: { error: `NOT_READY: ${provider} receipts are not connected on this server.` } };
  if (req.body.length > 256_000) return { status: 413, json: { error: 'too large' } };

  let parsed: Parsed;
  if (provider === 'twilio') {
    const form = new URLSearchParams(req.body);
    if (!twilioVerified(req.headers, deps.secrets.twilioUrl || req.url, form, secret)) return { status: 401, json: { error: 'FORBIDDEN' } };
    parsed = parseTwilio(form);
  } else {
    const ok = provider === 'brevo' ? brevoAuthorised(req.headers, secret, req.url)
      : provider === 'postmark' ? postmarkAuthorised(req.headers, secret) : svixVerified(req.headers, req.body, secret, deps.now?.());
    if (!ok) return { status: 401, json: { error: 'FORBIDDEN' } };
    let j: Record<string, any>;
    try { j = JSON.parse(req.body); } catch { return { status: 400, json: { error: 'unreadable' } }; }
    parsed = provider === 'brevo' ? parseBrevo(j) : provider === 'postmark' ? parsePostmark(j) : parseResend(j);
  }
  if (!parsed) return { status: 200, json: { ok: true, ignored: true } };

  try {
    const status = await withService(deps.pool, q => recordReceipt(q, parsed!.ref, parsed!.event, parsed!.reason));
    return { status: 200, json: { ok: true, status } };
  } catch (e) {
    deps.log?.(`receipt from ${provider} failed`, e);
    return { status: 500, json: { error: 'try again' } };
  }
}
