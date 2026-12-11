/**
 * Schools paying Swayvo by card (B7, Stripe Billing on Swayvo's own account).
 * Server only.
 *
 *   POST /api/billing/  { studio, action: 'subscribe', plan }   the owner
 *     Stripe Checkout for a monthly subscription to that plan → { url }. A
 *     school still in its free trial adds its card now and is first charged
 *     when the trial ends. Refused while a subscription is already running.
 *   POST /api/billing/  { studio, action: 'portal' }   the owner
 *     Stripe's Customer Portal: card, invoices and receipts, change of plan,
 *     cancellation → { url }.
 *
 * The database decides who may and which plans (app.billing_state,
 * app.billing_plan_choice, 0097), as the signed-in person; Stripe is called
 * only after it has said yes. Stripe's subscription events then keep the
 * school's plan and status in step (stripe-route.ts → app.billing_subscription_event).
 */
import { bearer } from './auth';
import { asCaller, withService } from './caller';
import { publicError, rateLimited } from './db-route';
import { StripeError } from './stripe-api';
import type { PaymentsDeps, PaymentsRequest, PaymentsResponse } from './payments-route';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const GENERIC = 'Something went wrong on the server. Try again in a moment.';
const LIVE = new Set(['trialing', 'active', 'past_due', 'unpaid']);
const fail = (status: number, error: string): PaymentsResponse => ({ status, json: { error } });

/** Stripe needs the trial to end at least 48 hours from now; a shorter one starts billing today. */
export function trialEnd(status: string, trialEndsOn: string | Date | null, now = Date.now()): number | null {
  if (status !== 'trialling' || !trialEndsOn) return null;
  const day = typeof trialEndsOn === 'string' ? trialEndsOn.slice(0, 10) : trialEndsOn.toISOString().slice(0, 10);
  const end = Date.parse(`${day}T12:00:00Z`);
  return end - now > 48 * 3600 * 1000 ? Math.floor(end / 1000) : null;
}

export async function handleBilling(req: PaymentsRequest, deps: PaymentsDeps): Promise<PaymentsResponse> {
  if (!deps.stripe) return fail(503, 'NOT_READY: card payments are not set up on this server yet.');
  if (req.body.length > 2048) return fail(413, 'TOO_LARGE: That is more than can be sent at once.');
  let body: Record<string, unknown>;
  try { body = JSON.parse(req.body); } catch { return fail(400, 'BAD_REQUEST: the request could not be read.'); }
  if (!body || typeof body !== 'object' || Array.isArray(body)) return fail(400, 'BAD_REQUEST: the request could not be read.');
  const token = bearer(req.authorization);
  if (!token) return fail(401, 'SIGNED_OUT: sign in first.');
  const who = await deps.verify(token);
  if (!who) return fail(401, 'SIGNED_OUT: your sign-in has expired. Sign in again.');
  if (rateLimited(`billing:${who.authId}`, 20)) return fail(429, 'SLOW_DOWN: too many requests at once. Wait a moment and try again.');
  const stripe = deps.stripe;
  const studio = body.studio, action = body.action;
  if (typeof studio !== 'string' || !UUID.test(studio)) return fail(400, 'BAD_REQUEST: unknown school.');
  if (action !== 'subscribe' && action !== 'portal') return fail(400, 'BAD_REQUEST: unknown action.');
  const page = `${req.origin}${process.env.NEXT_PUBLIC_BASE_PATH ?? ''}/account/`;

  try {
    const [s] = await asCaller(deps.pool, who, studio, 'read', q => q(`select * from app.billing_state($1)`, [studio]));
    if (!s) return fail(404, 'NOT_FOUND: that school is not here.');

    if (action === 'portal') {
      if (!s.customer_id) return fail(409, 'NOT_STARTED: there is no card subscription for this school yet.');
      const p = await stripe.portalSession(s.customer_id as string, `${page}?billing=back#plan`);
      return { status: 200, json: { url: p.url } };
    }

    if (LIVE.has(String(s.subscription_status))) {
      return fail(409, 'ALREADY: the school already pays by card. Use Manage billing to change the plan or the card.');
    }
    if (s.status === 'cancelled') return fail(409, 'INVALID: this account is cancelled. Contact Swayvo to reopen it.');
    if (typeof body.plan !== 'string' || !/^[a-z][a-z0-9_]*$/.test(body.plan)) return fail(400, 'BAD_REQUEST: choose a plan.');
    const [plan] = await asCaller(deps.pool, who, studio, 'read',
      q => q(`select * from app.billing_plan_choice($1, $2)`, [studio, body.plan]));
    if (!plan) return fail(400, 'INVALID: choose one of the plans on offer.');

    let customer = s.customer_id as string | null;
    if (!customer) {
      const c = await stripe.createCustomer({ email: s.owner_email as string | null, name: s.studio_name as string, studioId: studio },
        `billing-customer:${studio}`);
      await withService(deps.pool, q => q(`select app.billing_customer_saved($1, $2)`, [studio, c.id]));
      const [kept] = await withService(deps.pool, q => q(`select customer_id from studio_billing where studio_id = $1`, [studio]));
      customer = (kept?.customer_id as string) ?? c.id;
    }
    const price = await stripe.planPrice({ code: plan.code as string, name: plan.name as string, price_minor: Number(plan.price_minor) });
    const trial = trialEnd(String(s.status), s.trial_ends_on as string | null);
    const session = await stripe.createCheckoutSession({
      mode: 'subscription',
      customer,
      line_items: [{ price: price.id, quantity: 1 }],
      payment_method_collection: 'always',
      subscription_data: { metadata: { swayvo_studio_id: studio, plan_code: plan.code }, ...(trial ? { trial_end: trial } : {}) },
      metadata: { swayvo_studio_id: studio },
      success_url: `${page}?billing=back#plan`,
      cancel_url: `${page}#plan`,
    }, null, `billing-checkout:${studio}:${plan.code}:${Math.floor(Date.now() / 60_000)}`);
    return { status: 200, json: { url: session.url } };
  } catch (e) {
    if (e instanceof StripeError) {
      deps.log?.(`stripe billing ${action}: ${e.status} ${e.code ?? ''}`, e);
      return fail(502, 'STRIPE: Stripe could not do that just now. Try again in a moment.');
    }
    const pe = publicError(e);
    if (pe.status === 500) deps.log?.(`billing ${action} failed`, e);
    return fail(pe.status, pe.status === 500 ? GENERIC : pe.message);
  }
}
