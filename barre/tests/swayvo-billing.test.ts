/**
 * B7 (0097, billing-route.ts, stripe-route.ts): schools pay Swayvo by card.
 * The owner subscribes on Stripe Checkout; Stripe's subscription, read as it
 * is now, keeps the school's plan and status in step; 14 days unpaid makes
 * the school read-only until it pays; Swayvo staff decisions stand.
 */
import { createHmac } from 'node:crypto';
import { beforeAll, afterAll, beforeEach, describe, expect, it } from 'vitest';
import { closeDb, commitAs, commitService, expectRejected, rebuild, USERS, STUDIO_ID } from './helpers';
import { handleBilling, trialEnd } from '../src/lib/server/billing-route';
import { handleStripeWebhook, billingSubscriptionId } from '../src/lib/server/stripe-route';
import type { PaymentsDeps } from '../src/lib/server/payments-route';
import type { StripeApi, StripeSubscription } from '../src/lib/server/stripe-api';
import { resetRateLimits, forgetAccounts, forgetSessions } from '../src/lib/server/db-route';
import { makeVerifier } from '../src/lib/server/auth';
import { serverPool } from '../src/lib/server/pool';
import { rsaKeys, signRs, TEST_SUPABASE_URL } from './hosted-tokens';

process.env.DATABASE_URL ??= 'postgresql://postgres@localhost:5433/barre_test';

const AUTH = { owner: '0d0d0d0d-0000-4000-8000-0000000000f1', admin: '0d0d0d0d-0000-4000-8000-0000000000f5' };
let keys: Awaited<ReturnType<typeof rsaKeys>>;
const calls: { name: string; args: unknown[] }[] = [];
let customers = 0;
const fake: StripeApi = {
  createAccount: async () => { throw new Error('not used'); },
  accountLink: async () => { throw new Error('not used'); },
  getAccount: async () => { throw new Error('not used'); },
  createCheckoutSession: async (...args) => { calls.push({ name: 'checkout', args }); return { id: 'cs_b', url: 'https://checkout.stripe.com/c/b' }; },
  createCustomer: async (...args) => { calls.push({ name: 'customer', args }); customers++; return { id: 'cus_test1' }; },
  planPrice: async (...args) => { calls.push({ name: 'price', args }); return { id: 'price_test' }; },
  portalSession: async (...args) => { calls.push({ name: 'portal', args }); return { url: 'https://billing.stripe.com/p/x' }; },
  getSubscription: async () => { throw new Error('not used'); },
};
let deps: PaymentsDeps;
const req = async (who: keyof typeof AUTH, body: unknown) => ({
  authorization: `Bearer ${await signRs(keys.privateKey, keys.kid, { sub: AUTH[who], email: 'owner@example.test' })}`,
  body: JSON.stringify(body), origin: 'https://swayvo.test' });
const err = (r: { json: unknown }) => (r.json as { error: string }).error;
const school = async () => (await commitService(
  `select s.status, s.status_reason, s.trial_ends_on, p.code as plan, b.subscription_status, b.suspended_for_billing, b.past_due_since
     from studio s left join plan p on p.id = s.plan_id left join studio_billing b on b.studio_id = s.id where s.id = $1`, [STUDIO_ID]))[0];

// Stripe's subscription as it is now, for the webhook to read.
let current: StripeSubscription;
const sub = (status: string, extra: Partial<StripeSubscription> = {}): StripeSubscription => ({
  id: 'sub_test1', customer: 'cus_test1', status, metadata: { swayvo_studio_id: STUDIO_ID },
  current_period_end: 1_900_000_000, trial_end: null, cancel_at_period_end: false,
  items: { data: [{ price: { metadata: { plan_code: 'academy' } } }] }, ...extra });
const event = async (type: string, id = `evt_${Math.random().toString(36).slice(2)}`) => {
  const object = type.startsWith('invoice.') ? { id: 'in_1', object: 'invoice', subscription: 'sub_test1' }
    : { id: 'sub_test1', object: 'subscription', status: 'stale' };
  const body = JSON.stringify({ id, type, data: { object } });
  const t = Math.floor(Date.now() / 1000);
  const sig = `t=${t},v1=${createHmac('sha256', 'whsec_p').update(`${t}.${body}`).digest('hex')}`;
  return handleStripeWebhook(body, sig, { pool: serverPool(), secrets: ['whsec_p'], subscription: async () => current });
};

beforeAll(async () => {
  await rebuild();
  keys = await rsaKeys();
  deps = { pool: serverPool(), verify: makeVerifier({ supabaseUrl: TEST_SUPABASE_URL, jwks: keys.jwks }), stripe: fake };
  for (const who of ['owner', 'admin'] as const) {
    await commitService(`update user_account set auth_user_id = $1 where id = $2`, [AUTH[who], USERS[who]]);
  }
}, 120_000);
afterAll(async () => { await serverPool().end(); await closeDb(); });
beforeEach(() => { resetRateLimits(); forgetAccounts(); forgetSessions(); calls.length = 0; });

describe('the free trial', () => {
  it('a trial ending more than two days away is kept; otherwise billing starts now', () => {
    const now = Date.parse('2026-12-01T10:00:00Z');
    expect(trialEnd('trialling', '2026-12-20', now)).toBe(Date.parse('2026-12-20T12:00:00Z') / 1000);
    expect(trialEnd('trialling', '2026-12-02', now)).toBeNull();
    expect(trialEnd('active', '2026-12-20', now)).toBeNull();
  });
});

describe('subscribing', () => {
  it('only the owner, only a paid plan on offer that fits the school', async () => {
    expect((await handleBilling(await req('admin', { studio: STUDIO_ID, action: 'subscribe', plan: 'academy' }), deps)).status).toBeGreaterThanOrEqual(400);
    expect(err(await handleBilling(await req('owner', { studio: STUDIO_ID, action: 'subscribe', plan: 'trial' }), deps))).toMatch(/^INVALID/);
    expect(err(await handleBilling(await req('owner', { studio: STUDIO_ID, action: 'subscribe', plan: 'starter' }), deps))).toMatch(/too small/);
    expect(calls).toHaveLength(0);
  });

  it('the owner gets Stripe Checkout for a monthly subscription, as a customer made once', async () => {
    const r = await handleBilling(await req('owner', { studio: STUDIO_ID, action: 'subscribe', plan: 'academy' }), deps);
    expect(r.status).toBe(200);
    expect(calls.map(c => c.name)).toEqual(['customer', 'price', 'checkout']);
    const [params, account] = calls[2]!.args as [Record<string, any>, string | null];
    expect(account).toBeNull();   // Swayvo's own account, not a school's
    expect(params).toMatchObject({ mode: 'subscription', customer: 'cus_test1', line_items: [{ price: 'price_test', quantity: 1 }],
      subscription_data: { metadata: { swayvo_studio_id: STUDIO_ID, plan_code: 'academy' } } });
    expect(params.subscription_data.trial_end).toBeUndefined();   // an active school starts paying now
    expect(params.success_url).toBe('https://swayvo.test/account/?billing=back#plan');
    expect((calls[1]!.args[0] as { price_minor: number }).price_minor).toBe(13900);

    calls.length = 0;
    await handleBilling(await req('owner', { studio: STUDIO_ID, action: 'subscribe', plan: 'academy' }), deps);
    expect(customers).toBe(1);
  });
});

describe('Stripe tells Swayvo about the subscription', () => {
  it('picks out subscription events, and only those', () => {
    expect(billingSubscriptionId({ type: 'customer.subscription.updated', data: { object: { id: 'sub_1' } } })).toBe('sub_1');
    expect(billingSubscriptionId({ type: 'invoice.payment_failed', data: { object: { subscription: 'sub_2' } } })).toBe('sub_2');
    expect(billingSubscriptionId({ type: 'checkout.session.completed', data: { object: { mode: 'subscription', subscription: 'sub_3' } } })).toBe('sub_3');
    expect(billingSubscriptionId({ type: 'checkout.session.completed', data: { object: { mode: 'payment' } } })).toBeNull();
    expect(billingSubscriptionId({ type: 'payment_intent.succeeded', data: { object: {} } })).toBeNull();
  });

  it('paid: the plan follows the subscription, and the owner can no longer move plan by hand', async () => {
    current = sub('active');
    const r = await event('customer.subscription.created');
    expect(r.status).toBe(200);
    expect(await school()).toMatchObject({ status: 'active', plan: 'academy', subscription_status: 'active' });
    await expectRejected(() => commitAs(USERS.owner, `select app.change_plan('studio')`));
  });

  it('the portal opens for the owner once there is a customer; subscribing again is refused', async () => {
    const p = await handleBilling(await req('owner', { studio: STUDIO_ID, action: 'portal' }), deps);
    expect((p.json as { url: string }).url).toMatch(/billing\.stripe\.com/);
    expect(calls[0]!.args).toEqual(['cus_test1', 'https://swayvo.test/account/?billing=back#plan']);
    expect(err(await handleBilling(await req('owner', { studio: STUDIO_ID, action: 'subscribe', plan: 'academy' }), deps))).toMatch(/^ALREADY/);
  });

  it('a failed payment: past due but fully usable; 14 days on, read-only; paid, back to normal', async () => {
    current = sub('past_due');
    await event('invoice.payment_failed');
    let s = await school();
    expect(s).toMatchObject({ status: 'past_due', subscription_status: 'past_due' });
    expect(s.status_reason).toMatch(/did not go through/);
    expect((await commitService(`select app.studio_writable($1) as w`, [STUDIO_ID]))[0].w).toBe(true);

    expect((await commitService(`select app.billing_grace() as n`))[0].n).toBe(0);   // not yet
    await commitService(`update studio_billing set past_due_since = now() - interval '15 days' where studio_id = $1`, [STUDIO_ID]);
    expect((await commitService(`select app.billing_grace() as n`))[0].n).toBe(1);
    s = await school();
    expect(s).toMatchObject({ status: 'suspended', suspended_for_billing: true });
    expect((await commitService(`select app.studio_writable($1) as w`, [STUDIO_ID]))[0].w).toBe(false);

    current = sub('active');
    await event('invoice.paid');
    s = await school();
    expect(s).toMatchObject({ status: 'active', suspended_for_billing: false, past_due_since: null, status_reason: null });
  });

  it('a suspension by Swayvo staff is never undone by Stripe', async () => {
    await commitService(`update studio set status = 'suspended', status_reason = 'Paused by Swayvo support' where id = $1`, [STUDIO_ID]);
    current = sub('active');
    await event('customer.subscription.updated');
    expect(await school()).toMatchObject({ status: 'suspended', status_reason: 'Paused by Swayvo support' });
    await commitService(`update studio set status = 'active', status_reason = null where id = $1`, [STUDIO_ID]);
  });

  it('an ended subscription leaves the school past due, and an older one cannot replace a newer', async () => {
    current = sub('canceled', { id: 'sub_old' });
    expect((await event('customer.subscription.deleted')).json).toMatchObject({ billing: 'older subscription' });
    expect(await school()).toMatchObject({ status: 'active' });
    current = sub('canceled');
    await event('customer.subscription.deleted');
    const s = await school();
    expect(s.status).toBe('past_due');
    expect(s.status_reason).toMatch(/has ended/);
  });

  it('with no Stripe key the webhook asks Stripe to retry', async () => {
    const body = JSON.stringify({ id: 'evt_nokey', type: 'customer.subscription.updated', data: { object: { id: 'sub_test1' } } });
    const t = Math.floor(Date.now() / 1000);
    const sig = `t=${t},v1=${createHmac('sha256', 'whsec_p').update(`${t}.${body}`).digest('hex')}`;
    expect((await handleStripeWebhook(body, sig, { pool: serverPool(), secrets: ['whsec_p'] })).status).toBe(503);
  });

  it('only the service records subscription events and runs the grace period', async () => {
    await expectRejected(() => commitAs(USERS.owner,
      `select app.billing_subscription_event('x', $1, 'cus_test1', 'sub_test1', 'active', 'academy', null, false, null)`, [STUDIO_ID]));
    await expectRejected(() => commitAs(USERS.owner, `select app.billing_grace()`));
  });
});
