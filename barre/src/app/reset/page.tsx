'use client';

import * as React from 'react';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { ArrowRight } from 'lucide-react';
import { useSession } from '@/lib/auth/session';
import { HOSTED } from '@/lib/db/mode';
import { ROLE_HOME } from '@/components/app/shell';
import { useSchoolTheme } from '@/components/app/brand';
import { AuthFrame, AuthHeading } from '@/components/app/auth-frame';
import { PasswordForm } from '@/components/app/password-form';
import { Button } from '@/components/ui';

/**
 * Choosing a new password after "Forgot your password?" (hosted). The emailed
 * link (/auth/confirm) has already signed the person in for this; here they
 * choose the password. Other devices are signed out unless they say not to:
 * someone who forgot a password may also be someone whose password was
 * guessed. Without a sign-in from the link there is nothing to change, and
 * the page says how to get a new link.
 */
export default function ResetPage() {
  const { session, loaded, hosted } = useSession();
  const router = useRouter();
  const [saved, setSaved] = React.useState(false);
  useSchoolTheme(null);

  React.useEffect(() => { if (!HOSTED) router.replace('/'); }, [router]);
  const home = session ? (session.platform && !session.support ? '/platform' : ROLE_HOME[session.role]) : '/signin/';
  const signedIn = !!hosted?.email || !!session;

  return (
    <AuthFrame labelledBy="reset-h">
      {!HOSTED || !loaded ? (
        <AuthHeading id="reset-h">Choose a new password</AuthHeading>
      ) : !signedIn ? (
        <>
          <AuthHeading id="reset-h">This link has run out</AuthHeading>
          <p className="mt-2 text-[0.9375rem] text-ink-2">
            Password links work once, for a short while, and only in the browser that opened them. Ask for a new one and open it
            straight away.
          </p>
          <Link href="/signin/?forgot=1" className="mt-6 inline-flex min-h-[44px] items-center font-semibold text-accent-text underline-offset-4 hover:underline">
            Ask for a new password link
          </Link>
        </>
      ) : (
        <>
          <AuthHeading id="reset-h">Choose a new password</AuthHeading>
          <p className="mt-1 text-[0.9375rem] text-ink-2">
            For <span className="font-semibold text-ink">{hosted?.email}</span>. You’ll use it with this email to sign in.
          </p>
          <div className="mt-6 border-t-2 border-ink pt-5">
            <PasswordForm id="rs" submitLabel="Save new password" othersDefault onDone={() => setSaved(true)} />
          </div>
          {saved && (
            <Button variant="primary" size="lg" className="mt-6 w-full" onClick={() => router.replace(home)}>
              {session ? 'Carry on' : 'Continue'} <ArrowRight className="size-4" aria-hidden />
            </Button>
          )}
        </>
      )}
    </AuthFrame>
  );
}
