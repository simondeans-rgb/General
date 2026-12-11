/* POST /api/pay — hosted mode only: a Stripe Checkout page for a parent's own invoice. See lib/server/payments-route.ts. */
import { handlePay } from '@/lib/server/payments-route';
import { paymentsDeps } from '@/lib/server/deps';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

export async function POST(req: Request) {
  const body = await req.text();
  const r = await handlePay({ authorization: req.headers.get('authorization'), body, origin: new URL(req.url).origin }, paymentsDeps());
  return Response.json(r.json, { status: r.status, headers: { 'cache-control': 'no-store' } });
}
