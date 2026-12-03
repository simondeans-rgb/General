/* POST /api/db — hosted mode only (the .hosted.ts extension is a page
   extension only in hosted builds: next.config.ts). See lib/server/db-route.ts. */
import { handleDb } from '@/lib/server/db-route';
import { dbDeps } from '@/lib/server/deps';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

export async function POST(req: Request) {
  const body = await req.text();
  const ip = req.headers.get('x-forwarded-for')?.split(',')[0]?.trim() ?? req.headers.get('x-real-ip');
  const r = await handleDb({ authorization: req.headers.get('authorization'), body, ip }, dbDeps());
  return Response.json(r.json, { status: r.status, headers: { 'cache-control': 'no-store' } });
}
