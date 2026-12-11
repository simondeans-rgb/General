import { renderEmail } from './email-html';

/**
 * Email and text delivery (R-003). One small interface, three providers and a
 * log-only stand-in. Which one runs is configuration:
 *
 *   DELIVERY_EMAIL = brevo | postmark | resend | log   (BREVO_API_KEY / POSTMARK_TOKEN / RESEND_API_KEY)
 *   DELIVERY_SMS   = brevo | twilio | log              (BREVO_API_KEY + BREVO_SMS_SENDER, or TWILIO_SID, TWILIO_TOKEN, TWILIO_FROM)
 *   DELIVERY_FROM  = "Northstar Dance <hello@northstar.example>"
 *
 * Keys live in the server's environment only — never in the browser build.
 */
export type Outbound = { id: string; channel: 'email' | 'sms' | 'push'; to_name: string | null; to_address: string;
  subject: string | null; body: string; studio_id?: string | null; studio_name?: string | null; brand_colour?: string | null };
export type Sent = { ok: true; ref: string } | { ok: false; error: string; permanent?: boolean };
export type Provider = { name: string; send(m: Outbound): Promise<Sent> };
type Fetch = typeof fetch;

const SUBJECT = 'A message from your dance school';
/** The branded HTML version sent beside the text (email-html.ts). */
export const htmlFor = (m: Outbound) => renderEmail({ subject: m.subject ?? SUBJECT, body: m.body, school: m.studio_name,
  colour: m.brand_colour, ...(process.env.EMAIL_LOGO_URL ? { logoUrl: process.env.EMAIL_LOGO_URL } : {}) });

const fail = async (r: Response): Promise<Sent> => ({ ok: false, error: `${r.status} ${(await r.text()).slice(0, 200)}`,
  permanent: r.status >= 400 && r.status < 500 && r.status !== 429 });

export function postmark(token: string, from: string, f: Fetch = fetch): Provider {
  return { name: 'postmark', async send(m) {
    const r = await f('https://api.postmarkapp.com/email', { method: 'POST',
      headers: { 'Accept': 'application/json', 'Content-Type': 'application/json', 'X-Postmark-Server-Token': token },
      body: JSON.stringify({ From: from, To: m.to_name ? `${m.to_name} <${m.to_address}>` : m.to_address,
        Subject: m.subject ?? SUBJECT, TextBody: m.body, HtmlBody: htmlFor(m), MessageStream: 'outbound' }) });
    if (!r.ok) return fail(r);
    return { ok: true, ref: (await r.json()).MessageID };
  } };
}

export function resend(key: string, from: string, f: Fetch = fetch): Provider {
  return { name: 'resend', async send(m) {
    const r = await f('https://api.resend.com/emails', { method: 'POST',
      headers: { 'Authorization': `Bearer ${key}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ from, to: [m.to_address], subject: m.subject ?? SUBJECT, text: m.body, html: htmlFor(m) }) });
    if (!r.ok) return fail(r);
    return { ok: true, ref: (await r.json()).id };
  } };
}

/**
 * A phone number as text providers want it: the country code and digits, no
 * spaces or leading zero ("07700 900111" → "447700900111"). Numbers schools
 * hold are mostly UK ones written the UK way, so a leading 0 means +44.
 * Null when it cannot be a phone number.
 */
export function internationalPhone(raw: string, country = '44'): string | null {
  const t = raw.trim();
  let d = t.replace(/[\s().-]/g, '');
  if (d.startsWith('+')) d = d.slice(1);
  else if (d.startsWith('00')) d = d.slice(2);
  else if (d.startsWith('0')) d = country + d.slice(1);
  return /^[1-9]\d{9,14}$/.test(d) ? d : null;
}

/** "Northstar Dance <hello@northstar.example>" → its name and address. */
export function parseFrom(from: string): { name?: string; email: string } {
  const m = /^\s*"?([^"<]*?)"?\s*<([^>]+)>\s*$/.exec(from);
  return m ? { ...(m[1]!.trim() ? { name: m[1]!.trim() } : {}), email: m[2]!.trim() } : { email: from.trim() };
}

/** Brevo (EU) transactional email: POST /v3/smtp/email with the api-key header. */
export function brevoEmail(key: string, from: string, f: Fetch = fetch): Provider {
  return { name: 'brevo', async send(m) {
    const r = await f('https://api.brevo.com/v3/smtp/email', { method: 'POST',
      headers: { 'accept': 'application/json', 'content-type': 'application/json', 'api-key': key },
      body: JSON.stringify({ sender: parseFrom(from), to: [{ email: m.to_address, ...(m.to_name ? { name: m.to_name } : {}) }],
        subject: m.subject ?? SUBJECT, textContent: m.body, htmlContent: htmlFor(m),
        headers: { 'X-Swayvo-Message': m.id } }) });
    if (!r.ok) return fail(r);
    return { ok: true, ref: String((await r.json()).messageId) };
  } };
}

/** Brevo transactional text: POST /v3/transactionalSMS/sms. The sender is up to
 *  11 letters and numbers ("Northstar") or a number; the recipient has its
 *  country code and no "+". */
export function brevoSms(key: string, sender: string, f: Fetch = fetch): Provider {
  return { name: 'brevo', async send(m) {
    const to = internationalPhone(m.to_address);
    if (!to) return { ok: false, error: 'Not a mobile number we can text', permanent: true };
    const r = await f('https://api.brevo.com/v3/transactionalSMS/sms', { method: 'POST',
      headers: { 'accept': 'application/json', 'content-type': 'application/json', 'api-key': key },
      body: JSON.stringify({ sender: sender.slice(0, 15), recipient: to, type: 'transactional',
        content: (m.subject ? `${m.subject}: ` : '') + m.body, tag: 'swayvo' }) });
    if (!r.ok) return fail(r);
    const j = await r.json();
    return { ok: true, ref: String(j.messageId ?? j.reference) };
  } };
}

export function twilio(sid: string, token: string, from: string, f: Fetch = fetch): Provider {
  return { name: 'twilio', async send(m) {
    const to = internationalPhone(m.to_address);
    if (!to) return { ok: false, error: 'Not a mobile number we can text', permanent: true };
    const body = new URLSearchParams({ To: '+' + to, From: from, Body: (m.subject ? `${m.subject}: ` : '') + m.body });
    const r = await f(`https://api.twilio.com/2010-04-01/Accounts/${sid}/Messages.json`, { method: 'POST',
      headers: { 'Authorization': 'Basic ' + Buffer.from(`${sid}:${token}`).toString('base64'), 'Content-Type': 'application/x-www-form-urlencoded' },
      body });
    if (!r.ok) return fail(r);
    return { ok: true, ref: (await r.json()).sid };
  } };
}

export function logOnly(print: (s: string) => void = console.log): Provider {
  return { name: 'log', async send(m) { print(`[${m.channel}] to ${m.to_address}: ${m.subject ?? ''} — ${m.body.slice(0, 80)}`); return { ok: true, ref: `log-${m.id}` }; } };
}

/** Web push (R-017). `send` is web-push's sendNotification, injected so tests need no network. */
export type PushSend = (sub: { endpoint: string; keys: { p256dh: string; auth: string } }, payload: string) => Promise<{ statusCode: number }>;
export function webPush(send: PushSend, keys: (endpoint: string) => Promise<{ p256dh: string; auth: string } | null>): Provider {
  return { name: 'webpush', async send(m) {
    const k = await keys(m.to_address);
    if (!k) return { ok: false, error: 'subscription gone', permanent: true };
    try {
      const r = await send({ endpoint: m.to_address, keys: k }, m.body);
      return { ok: true, ref: String(r.statusCode) };
    } catch (e: any) {
      const code = e?.statusCode as number | undefined;
      return { ok: false, error: `${code ?? ''} ${String(e?.body ?? e).slice(0, 160)}`, permanent: code === 404 || code === 410 };
    }
  } };
}

export function fromEnv(env: Record<string, string | undefined>, f: Fetch = fetch): { email: Provider; sms: Provider; push?: Provider; only?: string[]; blockTestDomains?: boolean } {
  const from = env.DELIVERY_FROM ?? 'Swayvo <no-reply@swayvo.example>';
  const email = env.DELIVERY_EMAIL === 'brevo' && env.BREVO_API_KEY ? brevoEmail(env.BREVO_API_KEY, from, f)
    : env.DELIVERY_EMAIL === 'postmark' && env.POSTMARK_TOKEN ? postmark(env.POSTMARK_TOKEN, from, f)
    : env.DELIVERY_EMAIL === 'resend' && env.RESEND_API_KEY ? resend(env.RESEND_API_KEY, from, f) : logOnly();
  const sms = env.DELIVERY_SMS === 'brevo' && env.BREVO_API_KEY && env.BREVO_SMS_SENDER
    ? brevoSms(env.BREVO_API_KEY, env.BREVO_SMS_SENDER, f)
    : env.DELIVERY_SMS === 'twilio' && env.TWILIO_SID && env.TWILIO_TOKEN && env.TWILIO_FROM
    ? twilio(env.TWILIO_SID, env.TWILIO_TOKEN, env.TWILIO_FROM, f) : logOnly();
  // Real servers never mail reserved test domains (the demo school's); tests pass providers directly.
  return { email, sms, only: onlyFromEnv(env), blockTestDomains: env.DELIVERY_ALLOW_TEST_DOMAINS !== '1' };
}

/**
 * What a provider's delivery webhook does once it has checked the provider's
 * signature: record that a message arrived or bounced. Idempotent — the
 * same receipt twice changes nothing. Returns the message's status, or null
 * for a reference we never sent.
 */
export async function recordReceipt(q: (sql: string, p?: unknown[]) => Promise<any[]>,
  providerRef: string, event: 'delivered' | 'bounced' | 'failed' | 'complained', reason?: string): Promise<string | null> {
  const [r] = await q(`select app.delivery_receipt($1, $2, $3) as status`, [providerRef, event, reason ?? null]);
  return r?.status ?? null;
}

/** Domains reserved for examples and tests (RFC 2606/6761): mail to them can never be wanted. */
const RESERVED = /(^|\.)(example\.(com|net|org)|example|test|invalid|localhost)$/i;

/**
 * Why a message must not be sent, or null to send it.
 *  - Never to a reserved test domain (the demo school's addresses are all such).
 *  - When `only` is set (DELIVERY_ONLY_TO on a staging server: addresses, "@domain"s and
 *    phone numbers, comma-separated), only to those. Push goes to the phone that asked
 *    for it, so it is not filtered.
 */
export function blockedReason(m: Pick<Outbound, 'channel' | 'to_address'>, only?: string[], testDomains = true): string | null {
  if (m.channel === 'push') return null;
  const to = m.to_address.trim().toLowerCase();
  if (testDomains && m.channel === 'email') {
    const domain = to.split('@')[1] ?? '';
    if (RESERVED.test(domain)) return 'Not sent: a test address';
  }
  if (only && only.length) {
    const phone = m.channel === 'sms' ? internationalPhone(to) : null;
    const ok = only.some(o => {
      const x = o.trim().toLowerCase();
      if (!x) return false;
      if (m.channel === 'sms') return !!phone && internationalPhone(x) === phone;
      return x.startsWith('@') ? to.endsWith(x) : to === x;
    });
    if (!ok) return 'Not sent: this server only sends to its test list (DELIVERY_ONLY_TO)';
  }
  return null;
}

/** DELIVERY_ONLY_TO as a list, or undefined when unset. */
export function onlyFromEnv(env: Record<string, string | undefined>): string[] | undefined {
  const v = env.DELIVERY_ONLY_TO?.split(',').map(x => x.trim()).filter(Boolean);
  return v && v.length ? v : undefined;
}

/** One pass of the worker: claim, send, record. Pure apart from `q` and the providers. */
export async function deliverBatch(q: (sql: string, p?: unknown[]) => Promise<any[]>, p: { email: Provider; sms: Provider; push?: Provider; only?: string[]; blockTestDomains?: boolean }, limit = 50) {
  const batch = await q(`select * from app.claim_outbound($1)`, [limit]);
  // Emails lead with their school's name and colour (email-html.ts).
  const studios = [...new Set((batch as Outbound[]).filter(m => m.channel === 'email' && m.studio_id).map(m => m.studio_id!))];
  if (studios.length) {
    const brand = new Map((await q(`select * from app.outbound_branding($1::uuid[])`, [studios])).map((b: any) => [b.studio_id, b]));
    for (const m of batch as Outbound[]) {
      const b = m.studio_id ? brand.get(m.studio_id) : undefined;
      if (b) { m.studio_name = b.name; m.brand_colour = b.brand_colour; }
    }
  }
  let sent = 0, failed = 0;
  for (const m of batch as Outbound[]) {
    let res: Sent;
    const via = m.channel === 'sms' ? p.sms : m.channel === 'push' ? (p.push ?? logOnly()) : p.email;
    const blocked = blockedReason(m, p.only, p.blockTestDomains === true);
    if (blocked) res = { ok: false, error: blocked, permanent: true };
    else {
      try { res = await via.send(m); }
      catch (e) { res = { ok: false, error: String(e).slice(0, 200) }; }
    }
    if (res.ok) { sent++; await q(`select app.outbound_result($1, true, $2, null)`, [m.id, res.ref]); }
    else {
      failed++;
      // A phone that has unsubscribed is forgotten, so it is not tried again.
      if (res.permanent && m.channel === 'push') await q(`delete from push_subscription where endpoint = $1`, [m.to_address]);
      // A permanent refusal (bad address) is a bounce: not retried, and listed
      // for the office under Delivery problems.
      await q(`select app.outbound_result($1, false, null, $2, $3)`, [m.id, res.error, !!res.permanent]);
    }
  }
  return { claimed: batch.length, sent, failed };
}
