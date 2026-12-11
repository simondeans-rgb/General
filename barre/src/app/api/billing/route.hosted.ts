/* POST /api/billing — hosted mode only: the owner subscribes to a Swayvo plan by card, or opens Stripe's billing portal. See lib/server/billing-route.ts. */
import { handleBilling } from '@/lib/server/billing-route';
import { paymentsDeps } from '@/lib/server/deps';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

export async function POST(req: Request) {
  const body = await req.text();
  const r = await handleBilling({ authorization: req.headers.get('authorization'), body, origin: new URL(req.url).origin }, paymentsDeps());
  return Response.json(r.json, { status: r.status, headers: { 'cache-control': 'no-store' } });
}
