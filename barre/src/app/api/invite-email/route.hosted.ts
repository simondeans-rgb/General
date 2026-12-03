/* POST /api/invite-email — hosted mode only. See lib/server/invite-email-route.ts. */
import { handleInviteEmail } from '@/lib/server/invite-email-route';
import { inviteDeps } from '@/lib/server/deps';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

export async function POST(req: Request) {
  const origin = `${new URL(req.url).origin}${process.env.NEXT_PUBLIC_BASE_PATH ?? ''}`;
  const r = await handleInviteEmail({ authorization: req.headers.get('authorization'), body: await req.text(), origin }, inviteDeps());
  return Response.json(r.json, { status: r.status, headers: { 'cache-control': 'no-store' } });
}
