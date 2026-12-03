'use client';

import * as React from 'react';
import { useRouter } from 'next/navigation';
import { LogOut } from 'lucide-react';
import { Shell } from '@/components/app/shell';
import { PasswordForm } from '@/components/app/password-form';
import { useSession } from '@/lib/auth/session';
import { HOSTED } from '@/lib/db/mode';
import { spell } from '@/lib/auth/idle';
import { Button, SectionHead, StatusLine } from '@/components/ui';

const BASE = process.env.NEXT_PUBLIC_BASE_PATH ?? '';

/**
 * Sign-in and security, for everyone (owners, administrators, teachers,
 * parents, students and Swayvo staff): the email they sign in with, setting
 * or changing a password (for someone who has only used email links so far,
 * setting a first one), and signing out of this device or everywhere.
 * Reached from the person menu, and from each role's own settings.
 */
export default function SecurityPage() {
  const { session, hosted, signOut } = useSession();
  const router = useRouter();
  const [confirming, setConfirming] = React.useState(false);
  const [busy, setBusy] = React.useState(false);
  const [failed, setFailed] = React.useState(false);

  const everywhere = async () => {
    if (!hosted) return;
    setBusy(true);
    const ok = await hosted.signOutEverywhere();
    setBusy(false);
    if (ok) location.assign(`${BASE}/signin/?signed_out=everywhere`);
    else setFailed(true);
  };

  return (
    <Shell title="Sign-in and security" subtitle={session?.name} allow={['owner', 'admin', 'teacher', 'guardian', 'student', 'platform']}>
      <div className="mx-auto max-w-2xl space-y-12">
        {!HOSTED ? (
          <StatusLine tone="ink" title="No passwords in the demo"
            detail="Here you sign in by choosing a person. In the live service this page is where you set a password and sign out of other devices." />
        ) : (<>
          <section aria-labelledby="sec-email">
            <SectionHead id="sec-email" title="How you sign in" />
            <dl className="divide-y divide-line">
              <div className="py-3.5">
                <dt className="label">Email</dt>
                <dd className="mt-1 break-all font-semibold">{hosted?.email ?? '—'}</dd>
                <dd className="mt-1 text-[0.8438rem] text-ink-3">
                  Your school uses this address to reach you too. To change it, ask your school.
                </dd>
              </div>
              <div className="py-3.5">
                <dt className="label">Password</dt>
                <dd className="mt-1">{hosted?.passwordSet ? 'Set' : 'None set in Swayvo yet: you sign in with a link or code by email'}</dd>
              </div>
            </dl>
          </section>

          <section aria-labelledby="sec-password">
            <SectionHead id="sec-password" title={hosted?.passwordSet ? 'Change your password' : 'Set a password'} />
            <p className="mb-4 mt-3 text-[0.9062rem] text-ink-2">
              {hosted?.passwordSet
                ? 'Choose a new password. You won’t need the old one.'
                : 'Signing in with a password is quicker than waiting for an email. You can still ask for a link whenever you like.'}
            </p>
            <PasswordForm id="sp" submitLabel={hosted?.passwordSet ? 'Change password' : 'Set password'} othersDefault={false} />
          </section>

          <section aria-labelledby="sec-device">
            <SectionHead id="sec-device" title="This device" />
            <p className="mt-3 text-[0.9062rem] text-ink-2">
              {hosted?.shared
                ? `You said this is a shared device: you’ll be signed out when the browser closes${hosted.idleLimitMs ? `, or after ${spell(hosted.idleLimitMs)} without activity` : ''}.`
                : hosted?.idleLimitMs
                  ? `You stay signed in on this device until you’ve been away for ${spell(hosted.idleLimitMs)}.`
                  : 'You stay signed in on this device until you sign out.'}
            </p>
            <Button className="mt-4" onClick={() => { if (signOut()) router.replace('/signin/?signed_out=device'); }}>
              <LogOut className="size-4" aria-hidden /> Sign out of this device
            </Button>
          </section>

          <section aria-labelledby="sec-everywhere">
            <SectionHead id="sec-everywhere" title="Every device" />
            <p className="mt-3 text-[0.9062rem] text-ink-2">
              Lost a phone, or signed in on someone else’s computer? Sign out everywhere: every phone, tablet and computer signed in
              as you, this one too. Anything left open stops working within a minute.
            </p>
            {failed && <p role="alert" className="mt-3 text-[0.875rem] text-critical">
              Swayvo could not reach the other devices just now, so only this one is signed out. Sign in and try again.
            </p>}
            {confirming ? (
              <div className="mt-4 flex flex-wrap items-center gap-2" role="group" aria-label="Sign out everywhere?">
                <Button variant="danger" loading={busy} onClick={everywhere}>Yes, sign out everywhere</Button>
                <Button variant="ghost" disabled={busy} onClick={() => setConfirming(false)}>Cancel</Button>
              </div>
            ) : (
              <Button className="mt-4" variant="danger" onClick={() => setConfirming(true)}>Sign out everywhere</Button>
            )}
          </section>
        </>)}
      </div>
    </Shell>
  );
}
