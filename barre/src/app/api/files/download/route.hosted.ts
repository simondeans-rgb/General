/* POST /api/files/download — hosted mode only. See lib/server/files-route.ts. */
import { handleFiles } from '@/lib/server/files-route';
import { filesDeps } from '@/lib/server/deps';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

export async function POST(req: Request) {
  const body = await req.text();
  const ip = req.headers.get('x-forwarded-for')?.split(',')[0]?.trim() ?? req.headers.get('x-real-ip');
  const r = await handleFiles('download', { authorization: req.headers.get('authorization'), body, ip }, filesDeps());
  return Response.json(r.json, { status: r.status, headers: { 'cache-control': 'no-store' } });
}
