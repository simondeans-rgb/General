/* POST /api/delivery/receipt/<provider> — hosted mode only: delivery receipts
   from Postmark, Resend or Twilio, each checked by the provider's own proof.
   See lib/server/receipt-route.ts. */
import { handleReceipt } from '@/lib/server/receipt-route';
import { receiptDeps } from '@/lib/server/deps';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

export async function POST(req: Request, ctx: { params: Promise<{ provider: string }> }) {
  const { provider } = await ctx.params;
  const body = await req.text();
  const r = await handleReceipt(provider, { url: req.url, headers: req.headers, body }, receiptDeps());
  return Response.json(r.json, { status: r.status, headers: { 'cache-control': 'no-store' } });
}
