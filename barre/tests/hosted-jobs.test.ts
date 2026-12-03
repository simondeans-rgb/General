/**
 * Hosted server jobs: the every-minute worker route (lib/server/cron-route.ts),
 * delivery receipts (receipt-route.ts), Stripe's webhook (stripe-route.ts),
 * and the pg_cron/pg_net scheduling in migration 0091 — against the test
 * database, with providers, Storage, pg_cron, pg_net and Vault stubbed.
 */
import { createHmac } from 'node:crypto';
import { beforeAll, afterAll, describe, expect, it } from 'vitest';
import { asUser, closeDb, commitAs, commitService, expectRejected, rebuild, USERS, STUDIO_ID } from './helpers';
import { handleCron, secretMatches, type CronDeps } from '../src/lib/server/cron-route';
import { handleReceipt, type ReceiptDeps } from '../src/lib/server/receipt-route';
import { handleStripeWebhook, type StripeDeps } from '../src/lib/server/stripe-route';
import { serverPool } from '../src/lib/server/pool';
import type { StorageAdmin } from '../src/lib/server/storage-admin';
import type { Provider } from '../src/lib/delivery/providers';
import * as B from '../src/lib/repos/billing';

process.env.DATABASE_URL ??= 'postgresql://postgres@localhost:5433/barre_test';

const SECRET = 'a'.repeat(20) + '-cron-secret-for-tests-0123456789';
const auth = (s = SECRET) => `Bearer ${s}`;

/** A provider that records what it was asked to send. */
function recorder(name = 'test') {
  const sent: string[] = [];
  const p: Provider = { name, async send(m) { sent.push(m.id); await new Promise(r => setTimeout(r, 5)); return { ok: true, ref: `ref-${m.id}` }; } };
  return { p, sent };
}
function cronDeps(over: Partial<CronDeps> = {}, email = recorder()): CronDeps {
  return { pool: serverPool(), secret: SECRET, runTick: false, storage: null, providers: () => ({ email: email.p, sms: email.p, push: email.p }), ...over };
}
const queue = async (n: number, tag: string) => {
  for (let i = 0; i < n; i++) {
    await commitService(`insert into outbound_message (studio_id, channel, to_address, body) values ($1, 'email', $2, 'hello')`,
      [STUDIO_ID, `${tag}-${i}@example.com`]);
  }
};

beforeAll(async () => { await rebuild(); }, 120_000);
afterAll(async () => { await serverPool().end(); await closeDb(); });

describe('the worker route', () => {
  it('refuses without the secret, with a wrong one, or when none is configured', async () => {
    expect((await handleCron(null, cronDeps())).status).toBe(401);
    expect((await handleCron(auth('wrong-' + SECRET), cronDeps())).status).toBe(401);
    expect((await handleCron(`Basic ${SECRET}`, cronDeps())).status).toBe(401);
    expect((await handleCron(auth(), cronDeps({ secret: undefined }))).status).toBe(503);
    expect((await handleCron(auth('short'), cronDeps({ secret: 'short' }))).status).toBe(503);   // a weak secret is no secret
    expect(secretMatches(SECRET, SECRET)).toBe(true);
    expect(secretMatches(SECRET.slice(0, -1), SECRET)).toBe(false);
  });

  it('sends the queue; two runs at once send each message exactly once; a third finds nothing', async () => {
    await commitService(`delete from outbound_message`);
    await queue(60, 'batch');
    const a = recorder(), b = recorder();
    const [ra, rb] = await Promise.all([handleCron(auth(), cronDeps({}, a)), handleCron(auth(), cronDeps({}, b))]);
    expect(ra.status).toBe(200); expect(rb.status).toBe(200);
    const all = [...a.sent, ...b.sent];
    expect(all).toHaveLength(60);
    expect(new Set(all).size).toBe(60);
    const [{ n }] = await commitService(`select count(*)::int n from outbound_message where status = 'sent' and provider_ref like 'ref-%'`);
    expect(n).toBe(60);
    const c = recorder();
    const rc = await handleCron(auth(), cronDeps({}, c));
    expect((rc.json as any).delivery.claimed).toBe(0);
    expect(c.sent).toHaveLength(0);
  });

  it('runs app.tick() only when asked (CRON_RUN_TICK), as pg_cron does it otherwise', async () => {
    expect((await handleCron(auth(), cronDeps())).json).toMatchObject({ tick: null });
    const r = await handleCron(auth(), cronDeps({ runTick: true }));
    expect((r.json as any).tick).toHaveProperty('automations');
  });

  it('deletes media due to go from the bucket, and records it', async () => {
    const key = `${STUDIO_ID}/0b7c2c8e-0000-4000-8000-000000000001/0b7c2c8e-0000-4000-8000-000000000002.mp4`;
    await commitService(`insert into media_deletion (studio_id, object_key) values ($1, $2)`, [STUDIO_ID, key]);
    const removed: string[] = [];
    const storage = { remove: async (keys: string[]) => { removed.push(...keys); return keys; } } as unknown as StorageAdmin;
    const r = await handleCron(auth(), cronDeps({ storage }));
    expect(removed).toContain(key);
    expect((r.json as any).media.deleted).toBeGreaterThanOrEqual(1);
    expect(await commitService(`select 1 from media_deletion where object_key = $1 and done_at is not null`, [key])).toHaveLength(1);
  });
});

describe('delivery receipts', () => {
  const secrets = { postmark: 'pm-hook-secret', resend: 'whsec_' + Buffer.from('resend-signing-key-0123456789').toString('base64'), twilio: 'twilio-auth-token' };
  const deps = (over: Partial<ReceiptDeps> = {}): ReceiptDeps => ({ pool: serverPool(), secrets, ...over });
  const req = (body: string, headers: Record<string, string>, url = 'https://app.example/api/delivery/receipt/x/') =>
    ({ url, headers: new Headers(headers), body });
  let ref = '';
  beforeAll(async () => {
    await commitService(`delete from outbound_message`);
    const [m] = await commitService(`insert into outbound_message (studio_id, channel, to_address, body) values ($1, 'email', 'r@example.com', 'hi') returning id`, [STUDIO_ID]);
    ref = 'pm-' + m.id;
    await commitService(`select app.outbound_result($1, true, $2, null)`, [m.id, ref]);
  });
  const basic = (pw: string) => 'Basic ' + Buffer.from(`swayvo:${pw}`).toString('base64');

  it('Postmark: the webhook password must match; a delivery is recorded once', async () => {
    const body = JSON.stringify({ RecordType: 'Delivery', MessageID: ref });
    expect((await handleReceipt('postmark', req(body, { authorization: basic('nope') }), deps())).status).toBe(401);
    expect((await handleReceipt('postmark', req(body, {}), deps())).status).toBe(401);
    const ok = await handleReceipt('postmark', req(body, { authorization: basic(secrets.postmark) }), deps());
    expect(ok).toEqual({ status: 200, json: { ok: true, status: 'delivered' } });
    expect((await handleReceipt('postmark', req(body, { authorization: basic(secrets.postmark) }), deps())).json).toEqual({ ok: true, status: 'delivered' });
    expect(await commitService(`select 1 from delivery_receipt where provider_ref = $1`, [ref])).toHaveLength(1);
    // A hard bounce after delivery marks it bounced for the office; a soft one is ignored.
    const soft = JSON.stringify({ RecordType: 'Bounce', Type: 'SoftBounce', MessageID: ref });
    expect((await handleReceipt('postmark', req(soft, { authorization: basic(secrets.postmark) }), deps())).json).toEqual({ ok: true, ignored: true });
    const hard = JSON.stringify({ RecordType: 'Bounce', Type: 'HardBounce', Description: 'No such mailbox', MessageID: ref });
    expect((await handleReceipt('postmark', req(hard, { authorization: basic(secrets.postmark) }), deps())).json).toEqual({ ok: true, status: 'bounced' });
  });

  it('Resend: Svix signatures, fresh only', async () => {
    const body = JSON.stringify({ type: 'email.delivered', data: { email_id: 'no-such-message' } });
    const sign = (id: string, ts: number) => 'v1,' + createHmac('sha256', Buffer.from(secrets.resend.slice(6), 'base64')).update(`${id}.${ts}.${body}`).digest('base64');
    const now = Math.floor(Date.now() / 1000);
    const good = await handleReceipt('resend', req(body, { 'svix-id': 'msg_1', 'svix-timestamp': String(now), 'svix-signature': `v1,bogus ${sign('msg_1', now)}` }), deps());
    expect(good).toEqual({ status: 200, json: { ok: true, status: null } });   // a message we never sent: nothing changes
    expect((await handleReceipt('resend', req(body, { 'svix-id': 'msg_1', 'svix-timestamp': String(now - 600), 'svix-signature': sign('msg_1', now - 600) }), deps())).status).toBe(401);
    expect((await handleReceipt('resend', req(body + ' ', { 'svix-id': 'msg_1', 'svix-timestamp': String(now), 'svix-signature': sign('msg_1', now) }), deps())).status).toBe(401);
  });

  it('Twilio: the request signature over the URL and fields', async () => {
    const url = 'https://app.example/api/delivery/receipt/twilio/';
    const form = new URLSearchParams({ MessageSid: 'SM-none', MessageStatus: 'undelivered', ErrorCode: '30003' });
    const sig = createHmac('sha1', secrets.twilio).update(url + 'ErrorCode30003MessageSidSM-noneMessageStatusundelivered').digest('base64');
    expect((await handleReceipt('twilio', req(form.toString(), { 'x-twilio-signature': sig }, url), deps())).status).toBe(200);
    expect((await handleReceipt('twilio', req(form.toString(), { 'x-twilio-signature': sig }, url + '?x=1'), deps())).status).toBe(401);
    // Behind a proxy that changes the address, the configured callback URL is what is checked.
    expect((await handleReceipt('twilio', req(form.toString(), { 'x-twilio-signature': sig }, 'http://internal/x'), deps({ secrets: { ...secrets, twilioUrl: url } }))).status).toBe(200);
  });

  it('a provider that is not connected, or unknown, is refused', async () => {
    expect((await handleReceipt('postmark', req('{}', {}), deps({ secrets: {} }))).status).toBe(503);
    expect((await handleReceipt('sendgrid', req('{}', {}), deps())).status).toBe(404);
  });
});

describe('Stripe webhook', () => {
  const WHSEC = 'whsec_test_local_signing_secret';
  const sign = (body: string, t = Math.floor(Date.now() / 1000), secret = WHSEC) =>
    `t=${t},v1=${createHmac('sha256', secret).update(`${t}.${body}`).digest('hex')}`;
  const deps = (over: Partial<StripeDeps> = {}): StripeDeps => ({ pool: serverPool(), secrets: [undefined, WHSEC], ...over });

  it('records a verified payment once; a retry is a duplicate', async () => {
    const [fam] = await commitService(`insert into family (studio_id, name) values ($1, 'Webhook family') returning id`, [STUDIO_ID]);
    const [inv] = await commitAs(USERS.admin, B.CREATE_INVOICE, [fam.id,
      JSON.stringify([{ kind: 'tuition', description: 'Autumn', quantity: 1, unit_minor: 4200 }]), null, null, 0, true]);
    const body = JSON.stringify({ id: 'evt_hosted_1', type: 'checkout.session.completed', data: { object: {
      payment_intent: 'pi_hosted_1', amount_total: 4200, payment_status: 'paid', metadata: { invoice_id: inv.id, studio_id: STUDIO_ID } } } });
    const first = await handleStripeWebhook(body, sign(body), deps());
    expect(first).toEqual({ status: 200, json: { received: true, duplicate: false, outcome: 'applied' } });
    const again = await handleStripeWebhook(body, sign(body), deps());
    expect(again.json).toMatchObject({ duplicate: true, outcome: 'applied' });
    const [row] = await commitService(`select status, paid_minor::int paid from invoice where id = $1`, [inv.id]);
    expect(row).toEqual({ status: 'paid', paid: 4200 });
  });

  it('refuses a bad, stale or missing signature, and runs nothing without a secret', async () => {
    const body = JSON.stringify({ id: 'evt_x', type: 'payment_intent.succeeded', data: { object: {} } });
    expect((await handleStripeWebhook(body, sign(body, undefined, 'whsec_other'), deps())).status).toBe(400);
    expect((await handleStripeWebhook(body, sign(body, Math.floor(Date.now() / 1000) - 3600), deps())).status).toBe(400);
    expect((await handleStripeWebhook(body, null, deps())).status).toBe(400);
    expect((await handleStripeWebhook(body + ' ', sign(body), deps())).status).toBe(400);
    expect((await handleStripeWebhook(body, sign(body), deps({ secrets: [undefined, ''] }))).status).toBe(503);
    expect(await commitService(`select 1 from provider_event where event_id = 'evt_x'`)).toHaveLength(0);
  });
});

describe('the scheduler in the database (0091)', () => {
  afterAll(async () => { await commitService(`drop schema if exists cron cascade; drop schema if exists net cascade; drop schema if exists vault cascade;`); });

  it('where pg_cron is absent it schedules nothing', async () => {
    expect((await commitService(`select app.schedule_jobs() as r`))[0].r).toMatch(/not enabled/);
    expect((await commitService(`select app.cron_deliver() as id`))[0].id).toBeNull();
  });

  it('with pg_cron it schedules three jobs, and running it again leaves three', async () => {
    // Stand-ins with pg_cron's own names and shapes.
    await commitService(`
      create schema cron;
      create table cron.job (jobid bigserial primary key, jobname text unique, schedule text, command text, active boolean default true);
      create function cron.schedule(n text, s text, c text) returns bigint language sql as
        $$ insert into cron.job (jobname, schedule, command) values (n, s, c)
           on conflict (jobname) do update set schedule = excluded.schedule, command = excluded.command returning jobid $$;
      create function cron.unschedule(id bigint) returns boolean language sql as $$ delete from cron.job where jobid = id returning true $$;`);
    expect((await commitService(`select app.schedule_jobs() as r`))[0].r).toMatch(/^scheduled/);
    await commitService(`select app.schedule_jobs()`);
    const jobs = await commitService(`select jobname, schedule, command from cron.job order by jobname`);
    expect(jobs).toEqual([
      { jobname: 'swayvo-cron-cleanup', schedule: '17 3 * * *', command: expect.stringContaining('cron.job_run_details') },
      { jobname: 'swayvo-deliver', schedule: '* * * * *', command: 'select app.cron_deliver()' },
      { jobname: 'swayvo-tick', schedule: '* * * * *', command: 'set role service_role; select app.tick(); reset role;' },
    ]);
    expect((await commitService(`select app.unschedule_jobs() as n`))[0].n).toBe(3);
  });

  it('the deliver job posts to the app with the secret from Vault, and does nothing until both are set', async () => {
    await commitService(`
      create schema net;
      create table net.calls (id bigserial, url text, body jsonb, headers jsonb, timeout int);
      create function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 5000)
        returns bigint language sql as $$ insert into net.calls (url, body, headers, timeout) values (url, body, headers, timeout_milliseconds) returning id $$;
      create schema vault;
      create table vault.decrypted_secrets (name text, decrypted_secret text, created_at timestamptz default now());`);
    expect((await commitService(`select app.cron_deliver() as id`))[0].id).toBeNull();
    await commitService(`insert into vault.decrypted_secrets (name, decrypted_secret) values ('swayvo_cron_secret', $1)`, [SECRET]);
    expect((await commitService(`select app.cron_deliver() as id`))[0].id).toBeNull();     // no address yet
    await commitService(`insert into vault.decrypted_secrets (name, decrypted_secret) values ('swayvo_deliver_url', 'https://app.example/api/cron/deliver/')`);
    expect((await commitService(`select app.cron_deliver() as id`))[0].id).not.toBeNull();
    const [c] = await commitService(`select url, headers, timeout from net.calls order by id desc limit 1`);
    expect(c).toEqual({ url: 'https://app.example/api/cron/deliver/', timeout: 55000,
                        headers: { 'content-type': 'application/json', authorization: `Bearer ${SECRET}` } });
    await commitService(`insert into vault.decrypted_secrets (name, decrypted_secret) values ('swayvo_vercel_bypass', 'bypass-1')`);
    await commitService(`select app.cron_deliver()`);
    expect((await commitService(`select headers from net.calls order by id desc limit 1`))[0].headers['x-vercel-protection-bypass']).toBe('bypass-1');
    await commitService(`insert into vault.decrypted_secrets (name, decrypted_secret) values ('swayvo_deliver_url', 'ftp://elsewhere/')`);
    expect(await expectRejected(() => commitService(`select app.cron_deliver()`))).toMatch(/^INVALID/);
  });

  it('nobody signed in can run the jobs or read the secrets', async () => {
    await asUser(USERS.owner, async q => {
      for (const sql of [`select app.cron_deliver()`, `select app.schedule_jobs()`, `select app.unschedule_jobs()`, `select app.vault_secret('swayvo_cron_secret')`]) {
        expect(await expectRejected(() => q(sql))).toMatch(/permission denied/);
      }
    });
  });
});
