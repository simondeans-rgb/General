/**
 * B6 (0096, payments-route.ts, stripe-api.ts): a school connects its own
 * Stripe account, and parents pay their own invoices by card on it. Who may
 * and how much come from the database, as the signed-in person.
 */
import { beforeAll, afterAll, beforeEach, describe, expect, it } from 'vitest';
import { closeDb, commitAs, commitService, expectRejected, asUser, rebuild, USERS, FAMILY, STUDIO_ID } from './helpers';
import { handleConnect, handlePay, type PaymentsDeps } from '../src/lib/server/payments-route';
import { formEncode, makeStripeApi, type StripeApi, type StripeAccount } from '../src/lib/server/stripe-api';
import { resetRateLimits, forgetAccounts, forgetSessions } from '../src/lib/server/db-route';
import { makeVerifier } from '../src/lib/server/auth';
import { serverPool } from '../src/lib/server/pool';
import { handleStripeWebhook } from '../src/lib/server/stripe-route';
import { createHmac } from 'node:crypto';
import { rsaKeys, signRs, TEST_SUPABASE_URL } from './hosted-tokens';
import * as B from '../src/lib/repos/billing';

process.env.DATABASE_URL ??= 'postgresql://postgres@localhost:5433/barre_test';

const AUTH = { owner: '0d0d0d0d-0000-4000-8000-0000000000e1', admin: '0d0d0d0d-0000-4000-8000-0000000000e5',
               guardianA: '0d0d0d0d-0000-4000-8000-0000000000e2', guardianB: '0d0d0d0d-0000-4000-8000-0000000000e3' };
const items = JSON.stringify([{ kind: 'workshop', description: 'Winter workshop', unit_minor: 2500 }]);
let keys: Awaited<ReturnType<typeof rsaKeys>>;
let invoice = '';
const calls: { name: string; args: unknown[] }[] = [];
let account: StripeAccount = { id: 'acct_test1', charges_enabled: false, payouts_enabled: false, details_submitted: false,
  requirements: { currently_due: ['external_account'], past_due: ['external_account', 'tos_acceptance.date'] } };

const fake: StripeApi = {
  createAccount: async (...args) => { calls.push({ name: 'account', args }); return account; },
  accountLink: async (...args) => { calls.push({ name: 'link', args }); return { url: 'https://connect.stripe.com/setup/x' }; },
  getAccount: async (...args) => { calls.push({ name: 'get', args }); return account; },
  createCheckoutSession: async (...args) => { calls.push({ name: 'checkout', args }); return { id: 'cs_1', url: 'https://checkout.stripe.com/c/x' }; },
  createCustomer: async () => { throw new Error('not used'); },
  planPrice: async () => { throw new Error('not used'); },
  portalSession: async () => { throw new Error('not used'); },
  getSubscription: async () => { throw new Error('not used'); },
};
let deps: PaymentsDeps;
const tok = (authId: string) => signRs(keys.privateKey, keys.kid, { sub: authId, email: 'parent@example.test' });
const req = async (who: keyof typeof AUTH | null, body: unknown) => ({
  authorization: who ? `Bearer ${await tok(AUTH[who])}` : null, body: JSON.stringify(body), origin: 'https://swayvo.test' });
const err = (r: { json: unknown }) => (r.json as { error: string }).error;

beforeAll(async () => {
  await rebuild();
  keys = await rsaKeys();
  deps = { pool: serverPool(), verify: makeVerifier({ supabaseUrl: TEST_SUPABASE_URL, jwks: keys.jwks }), stripe: fake };
  for (const who of ['owner', 'admin', 'guardianA', 'guardianB'] as const) {
    await commitService(`update user_account set auth_user_id = $1 where id = $2`, [AUTH[who], USERS[who]]);
  }
  [{ id: invoice }] = await commitAs(USERS.admin, `select app.create_invoice($1, $2::jsonb) as id`, [FAMILY.a, items]);
}, 120_000);
afterAll(async () => { await serverPool().end(); await closeDb(); });
beforeEach(() => { resetRateLimits(); forgetAccounts(); forgetSessions(); calls.length = 0; });

describe('Stripe form encoding', () => {
  it('makes the school\'s account with Accounts v2: full dashboard, the school pays fees and carries losses', async () => {
    let seen: { url: string; init: RequestInit } | null = null;
    const api = makeStripeApi('sk_test_x', (async (url: string, init: RequestInit) => {
      seen = { url, init }; return new Response(JSON.stringify({ id: 'acct_v2' }), { status: 200 });
    }) as unknown as typeof fetch);
    expect(await api.createAccount({ email: 'o@example.test', name: 'Northstar', studioId: 's1' }, 'k1')).toEqual({ id: 'acct_v2' });
    expect(seen!.url).toBe('https://api.stripe.com/v2/core/accounts');
    const body = JSON.parse(String(seen!.init.body));
    expect(body).toMatchObject({ dashboard: 'full', contact_email: 'o@example.test', display_name: 'Northstar',
      defaults: { currency: 'gbp', responsibilities: { fees_collector: 'stripe', losses_collector: 'stripe' } },
      configuration: { merchant: { capabilities: { card_payments: { requested: true } } } }, metadata: { studio_id: 's1' } });
    expect((seen!.init.headers as Record<string, string>)['idempotency-key']).toBe('k1');
  });

  it('nests objects and arrays the way Stripe reads them', () => {
    const s = formEncode({ a: 1, b: { c: 'x', d: null }, e: [{ f: 2 }, 'g'] }).toString();
    expect(decodeURIComponent(s)).toBe('a=1&b[c]=x&e[0][f]=2&e[1]=g');
  });
  it('sends the key, version, idempotency key and connected account', async () => {
    let seen: { url: string; init: RequestInit } | null = null;
    const api = makeStripeApi('sk_test_x', (async (url: string, init: RequestInit) => {
      seen = { url, init }; return new Response(JSON.stringify({ id: 'cs_1', url: 'u' }), { status: 200 });
    }) as unknown as typeof fetch);
    await api.createCheckoutSession({ mode: 'payment' }, 'acct_9', 'idem-1');
    const h = seen!.init.headers as Record<string, string>;
    expect(seen!.url).toBe('https://api.stripe.com/v1/checkout/sessions');
    expect(h).toMatchObject({ authorization: 'Bearer sk_test_x', 'stripe-account': 'acct_9', 'idempotency-key': 'idem-1' });
  });
});

describe('connecting the school', () => {
  it('only the owner can start, and the account is made once', async () => {
    expect((await handleConnect(await req('admin', { studio: STUDIO_ID, action: 'start' }), deps)).status).toBeGreaterThanOrEqual(400);
    expect((await handleConnect(await req('guardianA', { studio: STUDIO_ID, action: 'start' }), deps)).status).toBeGreaterThanOrEqual(400);
    expect(calls).toHaveLength(0);

    const r = await handleConnect(await req('owner', { studio: STUDIO_ID, action: 'start' }), deps);
    expect(r.status).toBe(200);
    expect((r.json as { url: string }).url).toMatch(/^https:\/\/connect\.stripe\.com/);
    expect(calls.map(c => c.name)).toEqual(['account', 'link']);
    expect((calls[1]!.args[1] as { return: string }).return).toBe('https://swayvo.test/studio/?stripe=back#money');

    calls.length = 0;
    await handleConnect(await req('owner', { studio: STUDIO_ID, action: 'start' }), deps);
    expect(calls.map(c => c.name)).toEqual(['link']);
    const [row] = await commitService(`select account_id, charges_enabled from studio_stripe where studio_id = $1`, [STUDIO_ID]);
    expect(row).toEqual({ account_id: 'acct_test1', charges_enabled: false });
  });

  it('the office reads the state, parents do not', async () => {
    await asUser(USERS.admin, async q => expect((await q(B.STRIPE_STATE, [STUDIO_ID]))[0].account_id).toBe('acct_test1'));
    await asUser(USERS.guardianA, async q => expect(await q(B.STRIPE_STATE, [STUDIO_ID])).toHaveLength(0));
  });

  it('parents cannot pay by card until Stripe says the account can take cards', async () => {
    const r = await handlePay(await req('guardianA', { invoice }), deps);
    expect(r.status).toBeGreaterThanOrEqual(400);
    expect(err(r)).toMatch(/^NOT_READY/);
    expect(calls).toHaveLength(0);
  });

  it('refresh keeps what Stripe says, with what is still due', async () => {
    account = { ...account, charges_enabled: true, payouts_enabled: true, details_submitted: true, requirements: { currently_due: [] } };
    const r = await handleConnect(await req('owner', { studio: STUDIO_ID, action: 'refresh' }), deps);
    expect(r.json).toEqual({ charges: true, payouts: true, details: true, due: [] });
    await asUser(USERS.guardianA, async q => expect((await q(B.MY_PAYMENT_INFO))[0].cards).toBe(true));
  });

  it('the dashboard is the school\'s own Stripe dashboard', async () => {
    const r = await handleConnect(await req('owner', { studio: STUDIO_ID, action: 'dashboard' }), deps);
    expect((r.json as { url: string }).url).toBe('https://dashboard.stripe.com/');
  });
});

describe('paying an invoice by card', () => {
  it('the parent gets a checkout for what is owed, on the school\'s account', async () => {
    const r = await handlePay(await req('guardianA', { invoice }), deps);
    expect(r.status).toBe(200);
    const c = calls.find(x => x.name === 'checkout')!;
    const [params, acct, idem] = c.args as [Record<string, any>, string, string];
    expect(acct).toBe('acct_test1');
    expect(params.line_items[0].price_data.unit_amount).toBe(2500);
    expect(params.metadata.invoice_id).toBe(invoice);
    expect(params.payment_intent_data.application_fee_amount).toBeUndefined();
    expect(params.success_url).toMatch(/\/family\/payments\/\?paid=/);
    expect(idem).toContain(`checkout:${invoice}:2500:`);
  });

  it('Swayvo\'s fee, when set, is a share of the amount', async () => {
    await handlePay(await req('guardianA', { invoice }), { ...deps, feeBps: 100 });
    const [params] = calls.find(x => x.name === 'checkout')!.args as [Record<string, any>];
    expect(params.payment_intent_data.application_fee_amount).toBe(25);
  });

  it('another family\'s invoice, a bad id, or no sign-in is refused before Stripe', async () => {
    expect((await handlePay(await req('guardianB', { invoice }), deps)).status).toBeGreaterThanOrEqual(400);
    expect((await handlePay(await req('guardianA', { invoice: 'nope' }), deps)).status).toBe(400);
    expect((await handlePay(await req(null, { invoice }), deps)).status).toBe(401);
    expect(calls).toHaveLength(0);
  });

  it('nothing owed is refused', async () => {
    await commitAs(USERS.admin, `select app.record_payment($1, 2500, 'cash', $2, null, null)`, [FAMILY.a, invoice]);
    const r = await handlePay(await req('guardianA', { invoice }), deps);
    expect(err(r)).toMatch(/^NOTHING_OWED/);
    expect(calls).toHaveLength(0);
  });

  it('with no secret key the server says card payments are not set up', async () => {
    const r = await handlePay(await req('guardianA', { invoice }), { ...deps, stripe: null });
    expect(r.status).toBe(503);
  });
});

describe('Stripe telling us the account changed', () => {
  it('account.updated from the Connect endpoint turns cards off again', async () => {
    const body = JSON.stringify({ id: 'evt_acct_1', type: 'account.updated', account: 'acct_test1',
      data: { object: { id: 'acct_test1', charges_enabled: false, payouts_enabled: true, details_submitted: true,
                        requirements: { currently_due: ['individual.verification.document'] } } } });
    const t = Math.floor(Date.now() / 1000);
    const sig = `t=${t},v1=${createHmac('sha256', 'whsec_connect').update(`${t}.${body}`).digest('hex')}`;
    const r = await handleStripeWebhook(body, sig, { pool: serverPool(), secrets: ['whsec_platform', 'whsec_connect'] });
    expect(r.status).toBe(200);
    const [row] = await commitService(`select charges_enabled, requirements_due from studio_stripe where studio_id = $1`, [STUDIO_ID]);
    expect(row).toEqual({ charges_enabled: false, requirements_due: ['individual.verification.document'] });
    await asUser(USERS.guardianA, async q => expect((await q(B.MY_PAYMENT_INFO))[0].cards).toBe(false));
  });
});

describe('the database functions', () => {
  it('only the service can record what Stripe says', async () => {
    await expectRejected(() => commitAs(USERS.owner, `select app.stripe_account_updated('acct_test1', true, true, true, '{}')`));
    await expectRejected(() => commitAs(USERS.owner, `select app.stripe_connect_saved($1, 'acct_evil')`, [STUDIO_ID]));
  });
});
