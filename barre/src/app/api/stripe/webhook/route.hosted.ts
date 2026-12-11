/* POST /api/stripe/webhook — hosted mode only: Stripe events, verified with
   STRIPE_WEBHOOK_SECRET / STRIPE_CONNECT_WEBHOOK_SECRET, recorded once each.
   See lib/server/stripe-route.ts. */
import { handleStripeWebhook } from '@/lib/server/stripe-route';
import { stripeDeps } from '@/lib/server/deps';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

export async function POST(req: Request) {
  const body = await req.text();
  const r = await handleStripeWebhook(body, req.headers.get('stripe-signature'), stripeDeps());
  return Response.json(r.json, { status: r.status, headers: { 'cache-control': 'no-store' } });
}
