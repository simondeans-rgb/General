/* GET or POST /api/cron/deliver — hosted mode only: the every-minute worker,
   called by pg_cron + pg_net (migration 0091) or Vercel Cron, with
   Authorization: Bearer <CRON_SECRET>. See lib/server/cron-route.ts. */
import { handleCron } from '@/lib/server/cron-route';
import { cronDeps } from '@/lib/server/deps';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';
export const maxDuration = 60;

async function run(req: Request) {
  const r = await handleCron(req.headers.get('authorization'), cronDeps());
  return Response.json(r.json, { status: r.status, headers: { 'cache-control': 'no-store' } });
}
export const GET = run;
export const POST = run;
