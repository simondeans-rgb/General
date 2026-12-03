/* POST /api/invite-email — hosted mode only. See lib/server/invite-email-route.ts. */
import { handleInviteEmail } from '@/lib/server/invite-email-route';
import { inviteDeps } from '@/lib/server/deps';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

export async function POST(req: Request) {
  // Where the emailed link should come back to: the page's own origin, as the browser sent it, when it
  // is this host (a preview deployment's address, say); otherwise the address this request came in on.
  const host = req.headers.get('x-forwarded-host') ?? req.headers.get('host');
  const sent = req.headers.get('origin');
  const own = sent && host && /^https?:\/\/[^/]+$/.test(sent) && new URL(sent).host === host ? sent : new URL(req.url).origin;
  const origin = `${own}${process.env.NEXT_PUBLIC_BASE_PATH ?? ''}`;
  const r = await handleInviteEmail({ authorization: req.headers.get('authorization'), body: await req.text(), origin }, inviteDeps());
  return Response.json(r.json, { status: r.status, headers: { 'cache-control': 'no-store' } });
}
