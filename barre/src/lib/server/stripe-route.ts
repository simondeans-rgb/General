/**
 * Stripe's webhook: POST /api/stripe/webhook/. Server only.
 *
 * The raw body is checked against the Stripe-Signature header with
 * STRIPE_WEBHOOK_SECRET (the platform's endpoint) or
 * STRIPE_CONNECT_WEBHOOK_SECRET (the Connect endpoint, events from schools'
 * accounts) — either may be set, and an event must verify with one of them,
 * signed in the last five minutes (lib/payments/stripe.ts). Only then is it
 * parsed, and recorded by app.record_provider_event (0074) as service_role:
 * once per event id, so Stripe's retries are harmless, and payments,
 * failures, refunds and disputes are applied or filed for the office.
 *
 * Answers: 200 once recorded (or a duplicate); 400 if the signature does not
 * verify or the body is not an event; 503 with no secret configured; 500 if
 * the database failed — Stripe then retries, which is what we want.
 */
import { withService } from './caller';
import type { PoolLike } from './db-route';
import type { StripeSubscription } from './stripe-api';
import { RECORD_EVENT_SQL, eventRecordParams, verifyStripeSignature } from '../payments/stripe';

export type StripeDeps = { pool: PoolLike; secrets: (string | undefined)[]; log?: (msg: string, err?: unknown) => void; now?: () => number;
  /** Reads a subscription's current state (Swayvo's own account), for schools paying Swayvo. */
  subscription?: (id: string) => Promise<StripeSubscription>;
};

/** The subscription a Swayvo billing event is about, or null when the event is not one. */
export function billingSubscriptionId(event: { type: string; data?: unknown }): string | null {
  const o = ((event.data as { object?: Record<string, any> })?.object ?? {}) as Record<string, any>;
  const id = (v: unknown) => (typeof v === 'string' ? v : (v as { id?: string } | null)?.id) ?? null;
  if (event.type.startsWith('customer.subscription.')) return id(o.id);
  if (event.type === 'invoice.paid' || event.type === 'invoice.payment_failed')
    return id(o.subscription ?? o.parent?.subscription_details?.subscription);
  if (event.type === 'checkout.session.completed' && o.mode === 'subscription') return id(o.subscription);
  return null;
}

/** Keeps the school's plan and status in step with its subscription as Stripe has it now. */
export async function syncSubscription(sub: StripeSubscription, eventType: string, pool: PoolLike): Promise<string> {
  const ts = (n?: number | null) => (n ? new Date(n * 1000).toISOString() : null);
  const studio = sub.metadata?.swayvo_studio_id;
  const plan = sub.items?.data?.[0]?.price?.metadata?.plan_code ?? sub.metadata?.plan_code ?? null;
  const [r] = await withService(pool, q => q(
    `select app.billing_subscription_event($1, $2, $3, $4, $5, $6, $7, $8, $9) as result`,
    [eventType, studio && /^[0-9a-f-]{36}$/i.test(studio) ? studio : null, sub.customer, sub.id, sub.status, plan,
     ts(sub.current_period_end), !!sub.cancel_at_period_end, ts(sub.trial_end)]));
  return String(r?.result ?? '');
}

export async function handleStripeWebhook(body: string, signature: string | null, deps: StripeDeps): Promise<{ status: number; json: unknown }> {
  const secrets = deps.secrets.filter((s): s is string => !!s);
  if (!secrets.length) return { status: 503, json: { error: 'NOT_READY: STRIPE_WEBHOOK_SECRET is not set on this server.' } };
  if (body.length > 512_000) return { status: 413, json: { error: 'too large' } };
  let ok = false;
  for (const s of secrets) {
    if (await verifyStripeSignature(body, signature, s, deps.now ? { now: deps.now() } : {})) { ok = true; break; }
  }
  if (!ok) return { status: 400, json: { error: 'signature does not verify' } };

  let event: { id?: unknown; type?: unknown; data?: unknown };
  try { event = JSON.parse(body); } catch { return { status: 400, json: { error: 'unreadable' } }; }
  if (typeof event?.id !== 'string' || typeof event.type !== 'string' || !event.data) return { status: 400, json: { error: 'not an event' } };

  try {
    // Schools paying Swayvo: read the subscription as it is now (events can arrive out of order).
    const subId = billingSubscriptionId(event as { type: string; data?: unknown });
    if (subId) {
      if (!deps.subscription) return { status: 503, json: { error: 'NOT_READY: STRIPE_SECRET_KEY is not set on this server.' } };
      const outcome = await syncSubscription(await deps.subscription(subId), event.type as string, deps.pool);
      return { status: 200, json: { received: true, billing: outcome } };
    }
    // A school's Stripe account changed (onboarding finished, or Stripe needs more from it): keep what it may do.
    if (event.type === 'account.updated') {
      const a = (event.data as { object?: Record<string, any> }).object ?? {};
      if (typeof a.id === 'string') {
        await withService(deps.pool, q => q(`select app.stripe_account_updated($1, $2, $3, $4, $5::text[])`,
          [a.id, !!a.charges_enabled, !!a.payouts_enabled, !!a.details_submitted,
           [...new Set([...(a.requirements?.past_due ?? []), ...(a.requirements?.currently_due ?? [])])]]));
      }
    }
    const [row] = await withService(deps.pool, q => q(RECORD_EVENT_SQL, eventRecordParams(event as { id: string; type: string })));
    const result = (row?.result ?? {}) as { duplicate?: boolean; outcome?: string };
    return { status: 200, json: { received: true, duplicate: !!result.duplicate, outcome: result.outcome ?? null } };
  } catch (e) {
    deps.log?.(`stripe event ${event.id} failed`, e);
    return { status: 500, json: { error: 'try again' } };
  }
}
