'use client';

import * as React from 'react';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { ArrowRight, Mail } from 'lucide-react';
import { useSession } from '@/lib/auth/session';
import { HOSTED } from '@/lib/db/mode';
import { ROLE_HOME } from '@/components/app/shell';
import { useSchoolTheme } from '@/components/app/brand';
import { AuthFrame, AuthHeading, Tick } from '@/components/app/auth-frame';
import { peekNext, rememberNext, takeNext } from '@/lib/auth/next';
import { safeNext } from '@/lib/auth/confirm-url';
import { SHARED_IDLE_MINUTES, spell } from '@/lib/auth/idle';
import { Button, Field, Input, StatusLine } from '@/components/ui';

/**
 * Sign in (hosted build): email and password, or a link or code by email,
 * and "Forgot your password?". Who the person is in Swayvo is decided by the
 * server from the verified sign-in; someone whose email no school has
 * invited is told so, kindly.
 *
 * Supabase limits how often sign-in can be tried and how many emails go out
 * (Authentication → Rate Limits); its "too many" answers are shown as plain
 * sentences (lib/auth/messages.ts), and sending again waits a minute.
 *
 * The demo build has no passwords: this page sends people to the person
 * picker instead.
 */
export default function SignInPage() {
  const { session, loaded, hosted, signOut } = useSession();
  const router = useRouter();
  const [why, setWhy] = React.useState<string | null>(null);
  useSchoolTheme(null);

  React.useEffect(() => {
    if (!HOSTED) return;
    const q = new URLSearchParams(location.search);
    // An invitation (or any page) that asked for a sign-in, from a link.
    const next = q.get('next');
    if (next) rememberNext(safeNext(next));
    const out = q.get('signed_out');
    if (out === 'idle') {
      const mins = Number(q.get('after'));
      setWhy(`You were signed out after ${Number.isFinite(mins) && mins > 0 ? spell(mins * 60_000) : 'a while'} without activity. Sign in again to carry on.`);
    } else if (out === 'everywhere') setWhy('You’re signed out on every device.');
    else if (out === 'device') setWhy('You’re signed out on this device.');
  }, []);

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
    <AuthFrame labelledBy="signin-h">
      {!HOSTED || !loaded || session ? (
        <AuthHeading id="signin-h">Sign in</AuthHeading>
      ) : hosted?.unlinked ? (
        <NotInvited email={hosted.email} onSignOut={() => { signOut(); }} />
      ) : (
        <SignInForm why={why} />
      )}
    </AuthFrame>
  );
}

type Mode = 'signin' | 'forgot' | 'link-sent' | 'reset-sent';
const WAIT_BEFORE_RESEND = 60;

function SignInForm({ why }: { why: string | null }) {
  const { hosted } = useSession();
  const [mode, setMode] = React.useState<Mode>('signin');
  const [email, setEmail] = React.useState('');
  const [password, setPassword] = React.useState('');
  const [shared, setShared] = React.useState(false);
  const [code, setCode] = React.useState('');
  const [busy, setBusy] = React.useState<'password' | 'link' | 'code' | 'reset' | null>(null);
  const [error, setError] = React.useState<string | null>(null);
  const [wait, setWait] = React.useState(0);
  const valid = /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email.trim());
  const errorId = error ? 'si-error' : undefined;

  React.useEffect(() => {
    const q = new URLSearchParams(location.search);
    if (q.get('forgot') === '1') setMode('forgot');
    // From an invitation: the address it was sent to.
    const e = q.get('email');
    if (e && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(e)) setEmail(e);
  }, []);
  React.useEffect(() => {
    if (wait <= 0) return;
    const t = window.setTimeout(() => setWait(w => w - 1), 1000);
    return () => window.clearTimeout(t);
  }, [wait]);

  const go = (m: Mode) => { setMode(m); setError(null); setCode(''); };
  const withPassword = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!valid || !password || !hosted) return;
    setBusy('password'); setError(null);
    setError(await hosted.signInWithPassword(email.trim(), password, { shared }));
    setBusy(null);
  };
  const withLink = async () => {
    if (!valid || !hosted) { setError('Type your email address first.'); return; }
    setBusy('link'); setError(null);
    const err = await hosted.sendMagicLink(email.trim(), { shared, next: peekNext() });
    setBusy(null);
    if (err) { setError(err); return; }
    setWait(WAIT_BEFORE_RESEND);
    go('link-sent');
  };
  const withCode = async (e: React.FormEvent) => {
    e.preventDefault();
    const c = code.replace(/\s/g, '');
    if (!hosted || !/^\d{6,10}$/.test(c)) { setError('Type the code from the email: numbers only.'); return; }
    setBusy('code'); setError(null);
    setError(await hosted.verifyEmailCode(email.trim(), c, { shared }));
    setBusy(null);
  };
  const reset = async () => {
    if (!valid || !hosted) { setError('Type your email address first.'); return; }
    setBusy('reset'); setError(null);
    const err = await hosted.sendPasswordReset(email.trim());
    setBusy(null);
    if (err) { setError(err); return; }
    setWait(WAIT_BEFORE_RESEND);
    go('reset-sent');
  };
  const problem = error && <p id="si-error" role="alert" className="text-[0.875rem] text-critical">{error}</p>;
  const emailField = (
    <Field label="Email" htmlFor="si-email" required>
      <Input id="si-email" type="email" autoComplete="email" inputMode="email" value={email}
             onChange={e => setEmail(e.target.value)} required aria-describedby={errorId} />
    </Field>
  );

  if (mode === 'link-sent' || mode === 'reset-sent') {
    const link = mode === 'link-sent';
    return (
      <div>
        <AuthHeading id="signin-h">Check your email</AuthHeading>
        <p role="status" className="mt-2 text-[0.9375rem] text-ink-2">
          {link
            ? <>We’ve sent a sign-in email to <span className="font-semibold text-ink">{email.trim()}</span>. Open the link in it, or type the code it gives below.</>
            : <>If <span className="font-semibold text-ink">{email.trim()}</span> has a Swayvo sign-in, we’ve sent it a link to choose a new password. Open it on this device.</>}
          {' '}It works once, and only for a short while. Not there? Check your spam folder.
        </p>
        {link && (
          <form className="mt-6 space-y-4 border-t-2 border-ink pt-5" onSubmit={withCode} noValidate>
            <Field label="Code from the email" htmlFor="si-code">
              <Input id="si-code" inputMode="numeric" autoComplete="one-time-code" value={code} maxLength={12}
                     onChange={e => setCode(e.target.value)} aria-describedby={errorId} className="tnum tracking-[0.2em]" />
            </Field>
            {problem}
            <Button type="submit" variant="primary" size="lg" className="w-full" loading={busy === 'code'} disabled={!code.trim() || busy !== null}>
              Sign in with the code <ArrowRight className="size-4" aria-hidden />
            </Button>
          </form>
        )}
        <div className="mt-6 flex flex-wrap gap-2">
          <Button variant="ghost" onClick={() => go(link ? 'signin' : 'forgot')}>Use a different email</Button>
          <Button variant="ghost" disabled={wait > 0 || busy !== null} loading={busy === 'link' || busy === 'reset'}
                  onClick={() => { void (link ? withLink() : reset()); }}>
            {wait > 0 ? `Send again in ${wait}s` : 'Send it again'}
          </Button>
        </div>
        {!link && problem}
      </div>
    );
  }

  if (mode === 'forgot') {
    return (
      <>
        <AuthHeading id="signin-h">Choose a new password</AuthHeading>
        <p className="mt-1 text-[0.9375rem] text-ink-2">Type the email you sign in with. We’ll send you a link to choose a new password.</p>
        <form className="mt-6 space-y-4 border-t-2 border-ink pt-5" onSubmit={e => { e.preventDefault(); void reset(); }} noValidate>
          {emailField}
          {problem}
          <Button type="submit" variant="primary" size="lg" className="w-full" loading={busy === 'reset'} disabled={!valid || busy !== null}>
            <Mail className="size-4" aria-hidden /> Email me a link
          </Button>
          <Button type="button" variant="ghost" className="w-full" onClick={() => go('signin')}>Back to sign in</Button>
        </form>
      </>
    );
  }

  return (
    <>
      <AuthHeading id="signin-h">Sign in</AuthHeading>
      <p className="mt-1 text-[0.9375rem] text-ink-2">Use the email your dance school has for you.</p>
      {why && <StatusLine className="mt-4" tone="ink" title={why} />}
      <form className="mt-6 space-y-4 border-t-2 border-ink pt-5" onSubmit={withPassword} noValidate>
        {emailField}
        <Field label="Password" htmlFor="si-password" hint="No password yet? Leave this empty and we’ll email you a link.">
          <Input id="si-password" type="password" autoComplete="current-password" value={password}
                 onChange={e => setPassword(e.target.value)} aria-describedby={errorId} />
        </Field>
        <div className="-mt-1 text-right">
          <button type="button" onClick={() => go('forgot')}
                  className="min-h-[44px] text-[0.875rem] font-semibold text-accent-text underline-offset-4 hover:underline">
            Forgot your password?
          </button>
        </div>
        <Tick checked={shared} onChange={setShared} id="si-shared"
              hint={`For a computer at the studio, or one other people use. You’ll be signed out when the browser closes, or after ${SHARED_IDLE_MINUTES} minutes without activity.`}>
          This is a shared device
        </Tick>
        {problem}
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
      <AuthHeading id="signin-h">Ask your school to invite you</AuthHeading>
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
