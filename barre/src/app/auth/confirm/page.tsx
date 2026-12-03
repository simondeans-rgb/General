'use client';

import * as React from 'react';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { ArrowRight } from 'lucide-react';
import { useSession } from '@/lib/auth/session';
import { HOSTED } from '@/lib/db/mode';
import { useSchoolTheme } from '@/components/app/brand';
import { AuthFrame, AuthHeading } from '@/components/app/auth-frame';
import { Button } from '@/components/ui';
import { afterConfirm, parseConfirm, type Confirm } from '@/lib/auth/confirm-url';
import { authMessage } from '@/lib/auth/messages';
import { authClient, deviceStore, noteSignIn } from '@/lib/auth/hosted-session';

const TITLE: Record<string, string> = {
  invite: 'Accept your invitation', recovery: 'Choose a new password', email_change: 'Confirm your new email',
};
const ACTION: Record<string, string> = {
  invite: 'Continue to your invitation', recovery: 'Continue', email_change: 'Confirm',
};

/**
 * Where every sign-in email's link lands (hosted): a sign-in link, the
 * confirmation for a new sign-in, an invitation, a password reset or an
 * email change. See lib/auth/confirm-url.ts for the forms the link takes.
 *
 * Swayvo's own emails put the token in the fragment and it is used only
 * when the person taps the button, so a mail scanner that opens every link
 * cannot spend it. Then on to where the link was for: the invitation, the
 * page that asked for a sign-in, or choosing a new password.
 */
export default function ConfirmPage() {
  const router = useRouter();
  const { hosted } = useSession();
  const [link, setLink] = React.useState<Confirm | null>(null);
  const [busy, setBusy] = React.useState(false);
  const [error, setError] = React.useState<string | null>(null);
  useSchoolTheme(null);

  const refresh = React.useRef(hosted?.refresh);
  refresh.current = hosted?.refresh;
  const finish = React.useCallback(async (type: string | null, next: string) => {
    history.replaceState(history.state, '', location.pathname + location.search);   // the token is spent: off the address bar
    noteSignIn();
    await refresh.current?.();
    router.replace(afterConfirm({ type, next }));
  }, [router]);

  const started = React.useRef(false);
  React.useEffect(() => {
    if (!HOSTED) { router.replace('/'); return; }
    if (started.current) return;
    started.current = true;
    const c = parseConfirm(location.href);
    // "This is a shared device" was ticked when the email was asked for (in another tab, perhaps).
    deviceStore.adoptPending(Date.now());
    setLink(c);
    if (c.kind === 'session') {
      // Supabase's default invitation email: the sign-in is already in the link.
      void authClient().then(async sb => {
        const { error: e } = await sb.auth.setSession({ access_token: c.accessToken, refresh_token: c.refreshToken });
        if (e) setError(authMessage({ code: e.code, status: e.status, message: e.message, name: e.name }, 'confirm'));
        else await finish(c.type, c.next);
      });
    } else if (c.kind === 'code' || c.kind === 'none') {
      // A PKCE link: supabase-js exchanges the code as it starts. Or nothing to do.
      void authClient().then(async sb => {
        const { data } = await sb.auth.getSession();
        if (data.session) await finish(null, c.next);
        else if (c.kind === 'code') setError(authMessage({ code: 'flow_state_not_found' }, 'confirm'));
        else router.replace(c.next);
      });
    } else if (c.kind === 'error') {
      setError(authMessage({ code: c.code }, 'confirm'));
    }
    // A token waits for the button.
  }, [router, finish]);

  const go = async () => {
    if (link?.kind !== 'token') return;
    setBusy(true); setError(null);
    const sb = await authClient();
    const { error: e } = await sb.auth.verifyOtp({ token_hash: link.tokenHash, type: link.type });
    if (e) { setError(authMessage({ code: e.code, status: e.status, message: e.message, name: e.name }, 'confirm')); setBusy(false); return; }
    await finish(link.type, link.next);
  };

  const type = link?.kind === 'token' ? link.type : null;
  const invite = link?.next.startsWith('/invite/') || link?.next.startsWith('/invite?');
  return (
    <AuthFrame labelledBy="confirm-h">
      <AuthHeading id="confirm-h">{error ? 'This link did not work' : TITLE[type ?? ''] ?? 'Sign in to Swayvo'}</AuthHeading>
      {error ? (
        <div className="mt-2 space-y-5">
          <p role="alert" className="text-[0.9375rem] text-ink-2">{error}</p>
          {invite ? (
            <>
              <p className="text-[0.9375rem] text-ink-2">Your invitation itself still works: open it and sign in with the email it was sent to.</p>
              <Button variant="primary" size="lg" className="w-full" onClick={() => router.replace(link!.next)}>
                Back to your invitation <ArrowRight className="size-4" aria-hidden />
              </Button>
            </>
          ) : (
            <Link href={type === 'recovery' || link?.next === '/reset/' ? '/signin/?forgot=1' : '/signin/'}
                  className="inline-flex min-h-[44px] items-center font-semibold text-accent-text underline-offset-4 hover:underline">
              {type === 'recovery' || link?.next === '/reset/' ? 'Ask for a new password link' : 'Ask for a new sign-in link'}
            </Link>
          )}
        </div>
      ) : link?.kind === 'token' ? (
        <div className="mt-2 space-y-6">
          <p className="text-[0.9375rem] text-ink-2">
            {type === 'recovery' ? 'Next, you’ll choose a new password.'
              : type === 'invite' ? 'Next, you’ll see your invitation and join your school.'
              : 'You’re one tap from signing in.'}
          </p>
          <Button variant="primary" size="lg" className="w-full" loading={busy} onClick={go}>
            {ACTION[type ?? ''] ?? 'Sign in'} <ArrowRight className="size-4" aria-hidden />
          </Button>
        </div>
      ) : (
        <p role="status" className="mt-2 text-[0.9375rem] text-ink-2">Signing you in…</p>
      )}
    </AuthFrame>
  );
}
