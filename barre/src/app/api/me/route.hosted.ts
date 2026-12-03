/* GET /api/me — hosted mode only. See lib/server/me-route.ts. */
import { handleMe } from '@/lib/server/me-route';
import { meDeps } from '@/lib/server/deps';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

export async function GET(req: Request) {
  const r = await handleMe(req.headers.get('authorization'), meDeps());
  return Response.json(r.json, { status: r.status, headers: { 'cache-control': 'no-store' } });
}
