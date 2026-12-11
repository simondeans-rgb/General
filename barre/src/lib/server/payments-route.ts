/**
 * Card payments in hosted mode (Stripe Connect). Server only.
 *
 *   POST /api/stripe/connect/  { studio, action: 'start' | 'dashboard' | 'refresh' }   the owner
 *     start      the school's Stripe account (made once), then a one-use link to
 *                Stripe's onboarding → { url }
 *     dashboard  the school's own Stripe dashboard (payouts, refunds, disputes),
 *                signed in with the login it made during sign-up → { url }
 *     refresh    asks Stripe what the account may do now and keeps it
 *                (the webhook does the same; this is for coming back from
 *                onboarding before it arrives) → { charges, payouts, details, due }
 *   POST /api/pay/  { invoice, studio? }   a parent
 *     A hosted Checkout page for what is still owed on their own invoice, on
 *     the school's account → { url }. The amount and the account come from the
 *     database, asked AS THE PARENT (app.invoice_checkout, 0096), never from
 *     the browser.
 *
 * Who may is decided by the database as the signed-in person (asCaller), the
 * same rules as /api/db; Stripe is only called after it has said yes.
 */
import { bearer, type Verifier } from './auth';
import { asCaller, withService } from './caller';
import { publicError, rateLimited, type PoolLike } from './db-route';
import { accountDue, StripeError, type StripeApi } from './stripe-api';
import { checkoutSessionParams } from '../payments/stripe';

export type PaymentsDeps = {
  pool: PoolLike; verify: Verifier;
  /** null until STRIPE_SECRET_KEY is set: every request is refused. */
  stripe: StripeApi | null;
  /** Swayvo's share of each parent payment, in basis points (STRIPE_PLATFORM_FEE_BPS); 0 by default. */
  feeBps?: number;
  log?: (msg: string, err?: unknown) => void;
};
export type PaymentsRequest = { authorization: string | null; body: string; origin: string };
export type PaymentsResponse = { status: number; json: unknown };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const GENERIC = 'Something went wrong on the server. Try again in a moment.';
const fail = (status: number, error: string): PaymentsResponse => ({ status, json: { error } });

async function begin(req: PaymentsRequest, deps: PaymentsDeps) {
  if (!deps.stripe) return { error: fail(503, 'NOT_READY: card payments are not set up on this server yet.') };
  if (req.body.length > 2048) return { error: fail(413, 'TOO_LARGE: That is more than can be sent at once.') };
  let body: Record<string, unknown>;
  try { body = JSON.parse(req.body); } catch { return { error: fail(400, 'BAD_REQUEST: the request could not be read.') }; }
  if (!body || typeof body !== 'object' || Array.isArray(body)) return { error: fail(400, 'BAD_REQUEST: the request could not be read.') };
  const token = bearer(req.authorization);
  if (!token) return { error: fail(401, 'SIGNED_OUT: sign in first.') };
  const who = await deps.verify(token);
  if (!who) return { error: fail(401, 'SIGNED_OUT: your sign-in has expired. Sign in again.') };
  if (rateLimited(`pay:${who.authId}`, 20)) return { error: fail(429, 'SLOW_DOWN: too many requests at once. Wait a moment and try again.') };
  return { body, who, stripe: deps.stripe };
}

function failure(e: unknown, what: string, deps: PaymentsDeps): PaymentsResponse {
  if (e instanceof StripeError) {
    deps.log?.(`stripe ${what}: ${e.status} ${e.code ?? ''}`, e);
    return fail(502, 'STRIPE: Stripe could not do that just now. Try again in a moment.');
  }
  const pe = publicError(e);
  if (pe.status === 500) deps.log?.(`payments ${what} failed`, e);
  return fail(pe.status, pe.status === 500 ? GENERIC : pe.message);
}

export async function handleConnect(req: PaymentsRequest, deps: PaymentsDeps): Promise<PaymentsResponse> {
  const b = await begin(req, deps);
  if ('error' in b) return b.error!;
  const { body, who, stripe } = b;
  const studio = body.studio, action = body.action;
  if (typeof studio !== 'string' || !UUID.test(studio)) return fail(400, 'BAD_REQUEST: unknown school.');
  if (action !== 'start' && action !== 'dashboard' && action !== 'refresh') return fail(400, 'BAD_REQUEST: unknown action.');
  try {
    // The owner, and only the owner (the database says so, as them).
    const [s] = await asCaller(deps.pool, who, studio, 'read', q => q(`select * from app.stripe_connect_state($1)`, [studio]));
    if (!s) return fail(404, 'NOT_FOUND: that school is not here.');
    let account = s.account_id as string | null;
    const back = (to: string) => `${req.origin}${process.env.NEXT_PUBLIC_BASE_PATH ?? ''}/studio/?stripe=${to}#money`;

    if (action === 'start') {
      if (!account) {
        const a = await stripe.createAccount({ email: s.owner_email as string | null, name: s.studio_name as string, studioId: studio },
          `connect-account-v2:${studio}`);
        await withService(deps.pool, q => q(`select app.stripe_connect_saved($1, $2)`, [studio, a.id]));
        const [kept] = await withService(deps.pool, q => q(`select account_id from studio_stripe where studio_id = $1`, [studio]));
        account = (kept?.account_id as string) ?? a.id;
      }
      const link = await stripe.accountLink(account, { refresh: back('again'), return: back('back') });
      return { status: 200, json: { url: link.url } };
    }
    if (!account) return fail(409, 'NOT_STARTED: card payments have not been set up for this school yet.');
    if (action === 'dashboard') {
      return { status: 200, json: { url: 'https://dashboard.stripe.com/' } };
    }
    const a = await stripe.getAccount(account);
    const due = accountDue(a);
    await withService(deps.pool, q => q(`select app.stripe_account_updated($1, $2, $3, $4, $5::text[])`,
      [a.id, a.charges_enabled, a.payouts_enabled, a.details_submitted, due]));
    return { status: 200, json: { charges: a.charges_enabled, payouts: a.payouts_enabled, details: a.details_submitted, due } };
  } catch (e) {
    return failure(e, `connect ${action}`, deps);
  }
}

export async function handlePay(req: PaymentsRequest, deps: PaymentsDeps): Promise<PaymentsResponse> {
  const b = await begin(req, deps);
  if ('error' in b) return b.error!;
  const { body, who, stripe } = b;
  const invoice = body.invoice;
  const studio = body.studio == null || body.studio === '' ? null : body.studio;
  if (typeof invoice !== 'string' || !UUID.test(invoice)) return fail(400, 'BAD_REQUEST: unknown invoice.');
  if (studio !== null && (typeof studio !== 'string' || !UUID.test(studio))) return fail(400, 'BAD_REQUEST: unknown school.');
  try {
    const [inv] = await asCaller(deps.pool, who, studio as string | null, 'read',
      q => q(`select * from app.invoice_checkout($1)`, [invoice]));
    if (!inv) return fail(404, 'NOT_FOUND: that invoice is not one of yours.');
    const owed = Number(inv.outstanding_minor);
    const page = `${req.origin}${process.env.NEXT_PUBLIC_BASE_PATH ?? ''}/family/payments/`;
    const params: Record<string, any> = checkoutSessionParams({
      id: inv.invoice_id as string, number: inv.number as string, outstanding_minor: owed,
      family_id: inv.family_id as string, studio_name: inv.studio_name as string, studio_id: inv.studio_id as string,
    }, { success: `${page}?paid=${encodeURIComponent(inv.number as string)}`, cancel: page });
    const fee = Math.floor((owed * (deps.feeBps ?? 0)) / 10_000);
    const session = await stripe.createCheckoutSession({
      ...params,
      payment_intent_data: { ...params.payment_intent_data, ...(fee > 0 ? { application_fee_amount: fee } : {}) },
      ...(who.email ? { customer_email: who.email } : {}),
    }, inv.account_id as string, `checkout:${inv.invoice_id}:${owed}:${who.authId}`);
    return { status: 200, json: { url: session.url } };
  } catch (e) {
    return failure(e, 'checkout', deps);
  }
}
