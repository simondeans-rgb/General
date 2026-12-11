/**
 * The few Stripe API calls Swayvo makes, over plain HTTPS (no SDK), with the
 * platform's secret key (STRIPE_SECRET_KEY). Server only.
 *
 *   createAccount          a school's own Stripe account (Connect, Accounts v2:
 *                          new platforms can no longer use POST /v1/accounts)
 *   accountLink            Stripe's onboarding pages for it, one use
 *   getAccount             what Stripe says the account may do
 *   createCheckoutSession  a hosted payment page ON the school's account
 *                          (Stripe-Account header: a direct charge)
 *
 * Every call that creates something takes an idempotency key, so a double
 * tap or a retry creates it once.
 */

export type StripeAccount = {
  id: string; charges_enabled: boolean; payouts_enabled: boolean; details_submitted: boolean;
  requirements?: { currently_due?: string[]; past_due?: string[] } | null;
};
export type StripeApi = {
  createAccount(a: { email?: string | null; name: string; studioId: string }, idem: string): Promise<{ id: string }>;
  accountLink(account: string, urls: { refresh: string; return: string }): Promise<{ url: string }>;
  getAccount(account: string): Promise<StripeAccount>;
  /** On a school's account (direct charge), or on Swayvo's own when account is null (subscriptions). */
  createCheckoutSession(params: Record<string, unknown>, account: string | null, idem: string): Promise<{ id: string; url: string }>;
  // Schools paying Swayvo (B7), on Swayvo's own account.
  createCustomer(c: { email?: string | null; name: string; studioId: string }, idem: string): Promise<{ id: string }>;
  /** The monthly GBP price for a plan, made once (product swayvo_plan_<code>, lookup key by code and amount). */
  planPrice(plan: { code: string; name: string; price_minor: number }): Promise<{ id: string }>;
  portalSession(customer: string, returnUrl: string): Promise<{ url: string }>;
  getSubscription(id: string): Promise<StripeSubscription>;
};
export type StripeSubscription = {
  id: string; status: string; customer: string; cancel_at_period_end?: boolean;
  current_period_end?: number | null; trial_end?: number | null; metadata?: Record<string, string>;
  items?: { data?: { price?: { metadata?: Record<string, string> } }[] };
};

/** Stripe's form encoding: nested objects as a[b][c]=…, arrays as a[0][b]=…. */
export function formEncode(obj: Record<string, unknown>, prefix = '', out = new URLSearchParams()): URLSearchParams {
  for (const [k, v] of Object.entries(obj)) {
    if (v === undefined || v === null) continue;
    const key = prefix ? `${prefix}[${k}]` : k;
    if (Array.isArray(v)) v.forEach((item, i) => {
      if (item !== null && typeof item === 'object') formEncode(item as Record<string, unknown>, `${key}[${i}]`, out);
      else out.append(`${key}[${i}]`, String(item));
    });
    else if (typeof v === 'object') formEncode(v as Record<string, unknown>, key, out);
    else out.append(key, String(v));
  }
  return out;
}

/** Accounts v2 (POST /v2/core/accounts) needs a v2 API version; everything else stays on v1. */
const STRIPE_V2 = '2026-11-18.endive';

export class StripeError extends Error {
  constructor(public status: number, public code: string | undefined, message: string) { super(message); }
}

export function makeStripeApi(secretKey: string, f: typeof fetch = fetch): StripeApi {
  async function call<T>(method: 'GET' | 'POST', path: string, body?: Record<string, unknown>,
                         opts: { idem?: string; account?: string } = {}): Promise<T> {
    const headers: Record<string, string> = { authorization: `Bearer ${secretKey}`, 'stripe-version': '2024-06-20' };
    if (body) headers['content-type'] = 'application/x-www-form-urlencoded';
    if (opts.idem) headers['idempotency-key'] = opts.idem;
    if (opts.account) headers['stripe-account'] = opts.account;
    const r = await f(`https://api.stripe.com/v1/${path}`, { method, headers, body: body ? formEncode(body).toString() : undefined });
    const j = await r.json().catch(() => ({})) as { error?: { code?: string; message?: string } } & T;
    if (!r.ok) throw new StripeError(r.status, j.error?.code, j.error?.message ?? `Stripe answered ${r.status}`);
    return j;
  }
  return {
    // The school's own account with the full Stripe dashboard: it is the seller,
    // Stripe takes its fee from the school and refunds and disputes are the
    // school's (fees and losses collected by Stripe). An Express dashboard would
    // make Swayvo pay the fees and carry every school's losses.
    createAccount: async ({ email, name, studioId }, idem) => {
      const headers: Record<string, string> = { authorization: `Bearer ${secretKey}`, 'stripe-version': STRIPE_V2,
        'content-type': 'application/json', 'idempotency-key': idem };
      const r = await f('https://api.stripe.com/v2/core/accounts', { method: 'POST', headers, body: JSON.stringify({
        display_name: name, ...(email ? { contact_email: email } : {}),
        dashboard: 'full', identity: { country: 'gb' },
        configuration: { merchant: { capabilities: { card_payments: { requested: true } } } },
        defaults: { currency: 'gbp', responsibilities: { fees_collector: 'stripe', losses_collector: 'stripe' } },
        metadata: { studio_id: studioId },
      }) });
      const j = await r.json().catch(() => ({})) as { id?: string; error?: { code?: string; message?: string } };
      if (!r.ok || !j.id) throw new StripeError(r.status, j.error?.code, j.error?.message ?? `Stripe answered ${r.status}`);
      return { id: j.id };
    },
    accountLink: (account, urls) => call('POST', 'account_links',
      { account, type: 'account_onboarding', refresh_url: urls.refresh, return_url: urls.return }),
    getAccount: account => call('GET', `accounts/${encodeURIComponent(account)}`),
    createCheckoutSession: (params, account, idem) => call('POST', 'checkout/sessions', params, { idem, ...(account ? { account } : {}) }),
    createCustomer: ({ email, name, studioId }, idem) => call('POST', 'customers', {
      name, ...(email ? { email } : {}), metadata: { swayvo_studio_id: studioId },
    }, { idem }),
    planPrice: async plan => {
      const lookup = `swayvo_${plan.code}_${plan.price_minor}_gbp_month`;
      const found = await call<{ data: { id: string }[] }>('GET', `prices?active=true&lookup_keys[]=${encodeURIComponent(lookup)}`);
      if (found.data[0]) return { id: found.data[0].id };
      const product = `swayvo_plan_${plan.code}`;
      try { await call('GET', `products/${product}`); }
      catch (e) {
        if (!(e instanceof StripeError) || e.status !== 404) throw e;
        await call('POST', 'products', { id: product, name: `Swayvo ${plan.name}`, metadata: { plan_code: plan.code } },
          { idem: `product:${product}` });
      }
      return call('POST', 'prices', {
        product, currency: 'gbp', unit_amount: plan.price_minor, recurring: { interval: 'month' },
        lookup_key: lookup, metadata: { plan_code: plan.code }, tax_behavior: 'inclusive',
      }, { idem: `price:${lookup}` });
    },
    getSubscription: id => call('GET', `subscriptions/${encodeURIComponent(id)}`),
    portalSession: (customer, returnUrl) => call('POST', 'billing_portal/sessions', { customer, return_url: returnUrl }),
  };
}

/** What is still due on the account, for the owner, or [] when it can take cards. */
export const accountDue = (a: StripeAccount) => [...new Set([...(a.requirements?.past_due ?? []), ...(a.requirements?.currently_due ?? [])])];
