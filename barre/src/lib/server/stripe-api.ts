/**
 * The few Stripe API calls Swayvo makes, over plain HTTPS (no SDK), with the
 * platform's secret key (STRIPE_SECRET_KEY). Server only.
 *
 *   createExpressAccount   a school's own Stripe account (Connect, Express)
 *   accountLink            Stripe's onboarding pages for it, one use
 *   loginLink              the school's Express dashboard (payouts, refunds, disputes)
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
  createExpressAccount(a: { email?: string | null; name: string; studioId: string }, idem: string): Promise<StripeAccount>;
  accountLink(account: string, urls: { refresh: string; return: string }): Promise<{ url: string }>;
  loginLink(account: string): Promise<{ url: string }>;
  getAccount(account: string): Promise<StripeAccount>;
  createCheckoutSession(params: Record<string, unknown>, account: string, idem: string): Promise<{ id: string; url: string }>;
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
    createExpressAccount: ({ email, name, studioId }, idem) => call('POST', 'accounts', {
      type: 'express', country: 'GB', default_currency: 'gbp', ...(email ? { email } : {}),
      business_profile: { name, mcc: '7911' },   // 7911: dance halls, studios and schools
      capabilities: { card_payments: { requested: true }, transfers: { requested: true } },
      metadata: { studio_id: studioId },
    }, { idem }),
    accountLink: (account, urls) => call('POST', 'account_links',
      { account, type: 'account_onboarding', refresh_url: urls.refresh, return_url: urls.return }),
    loginLink: account => call('POST', `accounts/${encodeURIComponent(account)}/login_links`, {}),
    getAccount: account => call('GET', `accounts/${encodeURIComponent(account)}`),
    createCheckoutSession: (params, account, idem) => call('POST', 'checkout/sessions', params, { idem, account }),
  };
}

/** What is still due on the account, for the owner, or [] when it can take cards. */
export const accountDue = (a: StripeAccount) => [...new Set([...(a.requirements?.past_due ?? []), ...(a.requirements?.currently_due ?? [])])];
