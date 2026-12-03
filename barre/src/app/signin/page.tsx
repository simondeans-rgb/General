'use client';

import * as React from 'react';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { ArrowRight, Mail } from 'lucide-react';
import { useSession } from '@/lib/auth/session';
import { HOSTED } from '@/lib/db/mode';
import { ROLE_HOME } from '@/components/app/shell';
import { SignInBrand } from '@/components/app/sign-in-brand';
import { useSchoolTheme } from '@/components/app/brand';
import { takeNext } from '@/lib/auth/next';
import { Button, Field, Input } from '@/components/ui';

/**
 * Sign in (hosted build): email and password, or a link by email. Who the
 * person is in Swayvo is decided by the server from the verified sign-in;
 * someone whose email no school has invited is told so, kindly.
 *
 * The demo build has no passwords: this page sends people to the person
 * picker instead.
 */
export default function SignInPage() {
  const { session, loaded, hosted, signOut } = useSession();
  const router = useRouter();
  useSchoolTheme(null);

  React.useEffect(() => {
    if (!HOSTED) { router.replace('/'); return; }
    if (!loaded) return;
    // Back to an invitation that asked for a sign-in, whether or not an account is linked yet.
    if (session || hosted?.unlinked) {
      const next = takeNext();
      if (next) { router.replace(next); return; }
    }
    if (session) router.replace(session.platform && !session.support ? '/platform' : ROLE_HOME[session.role]);
  }, [loaded, session, hosted?.unlinked, router]);

  return (
    <main id="main" className="min-h-dvh bg-surface lg:grid lg:grid-cols-[minmax(0,5fr)_minmax(0,6fr)]">
      <SignInBrand />
      <section aria-labelledby="signin-h" className="-mt-4 rounded-t-[20px] bg-surface px-5 pb-12 pt-7 sm:px-10 lg:mt-0 lg:rounded-none lg:px-16 lg:pt-14">
        <div className="mx-auto max-w-md">
          {!HOSTED || !loaded || session ? (
            <h2 id="signin-h" className="font-display text-[1.625rem] font-[800] leading-tight [font-stretch:112%]">Sign in</h2>
          ) : hosted?.unlinked ? (
            <NotInvited email={hosted.email} onSignOut={() => { signOut(); }} />
          ) : (
            <SignInForm />
          )}
        </div>
      </section>
    </main>
  );
}

function SignInForm() {
  const { hosted } = useSession();
  const [email, setEmail] = React.useState('');
  const [password, setPassword] = React.useState('');
  const [busy, setBusy] = React.useState<'password' | 'link' | null>(null);
  const [error, setError] = React.useState<string | null>(null);
  const [sent, setSent] = React.useState<string | null>(null);
  const valid = /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email.trim());

  const withPassword = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!valid || !password || !hosted) return;
    setBusy('password'); setError(null);
    setError(await hosted.signInWithPassword(email.trim(), password));
    setBusy(null);
  };
  const withLink = async () => {
    if (!valid || !hosted) { setError('Type your email address first.'); return; }
    setBusy('link'); setError(null);
    const err = await hosted.sendMagicLink(email.trim());
    if (err) setError(err); else setSent(email.trim());
    setBusy(null);
  };

  if (sent) {
    return (
      <div role="status">
        <h2 id="signin-h" className="font-display text-[1.625rem] font-[800] leading-tight [font-stretch:112%]">Check your email</h2>
        <p className="mt-2 text-[0.9375rem] text-ink-2">
          We’ve sent a sign-in link to <span className="font-semibold text-ink">{sent}</span>. Open it on this device to sign in.
          It works once, and only for a short while.
        </p>
        <Button className="mt-6" variant="ghost" onClick={() => setSent(null)}>Use a different email</Button>
      </div>
    );
  }

  return (
    <>
      <h2 id="signin-h" className="font-display text-[1.625rem] font-[800] leading-tight [font-stretch:112%]">Sign in</h2>
      <p className="mt-1 text-[0.9375rem] text-ink-2">Use the email your dance school has for you.</p>
      <form className="mt-6 space-y-4 border-t-2 border-ink pt-5" onSubmit={withPassword} noValidate>
        <Field label="Email" htmlFor="si-email" required>
          <Input id="si-email" type="email" autoComplete="email" inputMode="email" value={email}
                 onChange={e => setEmail(e.target.value)} required aria-describedby={error ? 'si-error' : undefined} />
        </Field>
        <Field label="Password" htmlFor="si-password" hint="No password yet? Leave this empty and we’ll email you a link.">
          <Input id="si-password" type="password" autoComplete="current-password" value={password}
                 onChange={e => setPassword(e.target.value)} />
        </Field>
        {error && <p id="si-error" role="alert" className="text-[0.875rem] text-critical">{error}</p>}
        <Button type="submit" variant="primary" size="lg" className="w-full" loading={busy === 'password'}
                disabled={!valid || !password || busy !== null}>
          Sign in <ArrowRight className="size-4" aria-hidden />
        </Button>
        <Button type="button" size="lg" className="w-full" loading={busy === 'link'} disabled={busy !== null} onClick={withLink}>
          <Mail className="size-4" aria-hidden /> Email me a sign-in link
        </Button>
      </form>
      <p className="mt-8 text-[0.8125rem] leading-relaxed text-ink-3">
        New to Swayvo? Your school sends you an invitation by email. Open the link in it to join.
        Just looking? <Link href="/welcome" className="font-semibold text-accent-text underline-offset-4 hover:underline">See what Swayvo does</Link>.
      </p>
    </>
  );
}

function NotInvited({ email, onSignOut }: { email: string | null; onSignOut: () => void }) {
  return (
    <div>
      <h2 id="signin-h" className="font-display text-[1.625rem] font-[800] leading-tight [font-stretch:112%]">Ask your school to invite you</h2>
      <p className="mt-2 text-[0.9375rem] text-ink-2">
        You’re signed in{email ? <> as <span className="font-semibold text-ink">{email}</span></> : null}, but no school on Swayvo
        has this email address yet.
      </p>
      <p className="mt-3 text-[0.9375rem] text-ink-2">
        Ask your dance school to invite you with this address. When the invitation arrives, open the link in it and you’re in.
        If your school has a different email for you, sign out and use that one.
      </p>
      <Button className="mt-6" onClick={onSignOut}>Sign out</Button>
    </div>
  );
}
