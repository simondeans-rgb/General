/* POST /api/stripe/connect — hosted mode only: a school owner sets up card payments. See lib/server/payments-route.ts. */
import { handleConnect } from '@/lib/server/payments-route';
import { paymentsDeps } from '@/lib/server/deps';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

export async function POST(req: Request) {
  const body = await req.text();
  const r = await handleConnect({ authorization: req.headers.get('authorization'), body, origin: new URL(req.url).origin }, paymentsDeps());
  return Response.json(r.json, { status: r.status, headers: { 'cache-control': 'no-store' } });
}
