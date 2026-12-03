'use client';

import * as React from 'react';
import { useSession } from '@/lib/auth/session';
import { passwordProblem } from '@/lib/auth/messages';
import { Button, Field, Input, StatusLine } from '@/components/ui';
import { NewPasswordField, Tick } from './auth-frame';

/**
 * Set or change the password (hosted). Used by /reset and by "Sign-in and
 * security". If Supabase asks to check it is really them (secure password
 * change, for a sign-in more than a day old), it emails a code, and the form
 * asks for it before trying again.
 */
export function PasswordForm({ id, submitLabel, othersDefault, onDone }: {
  id: string; submitLabel: string; othersDefault: boolean; onDone?: () => void;
}) {
  const { hosted } = useSession();
  const [password, setPassword] = React.useState('');
  const [others, setOthers] = React.useState(othersDefault);
  const [code, setCode] = React.useState('');
  const [needsCode, setNeedsCode] = React.useState(false);
  const [busy, setBusy] = React.useState(false);
  const [error, setError] = React.useState<string | null>(null);
  const [done, setDone] = React.useState(false);

  const submit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!hosted) return;
    const p = passwordProblem(password);
    if (p) { setError(p); return; }
    if (needsCode && !/^\d{6,10}$/.test(code.trim())) { setError('Type the code from the email: numbers only.'); return; }
    setBusy(true); setError(null);
    const r = await hosted.updatePassword(password, { nonce: needsCode ? code.trim() : undefined, signOutOthers: others });
    setBusy(false);
    if (r.needsCode) { setNeedsCode(true); setError(null); return; }
    if (r.error) { setError(r.error); return; }
    setDone(true); setPassword(''); setCode(''); setNeedsCode(false);
    onDone?.();
  };

  if (done) {
    return (
      <StatusLine title="Your password is saved"
        detail={`Next time, sign in with ${hosted?.email ?? 'your email'} and this password. You can still ask for an email link instead.${others ? ' Your other devices are signed out.' : ''}`}
        action={<Button size="sm" variant="ghost" onClick={() => setDone(false)}>Change it again</Button>} />
    );
  }
  return (
    <form className="space-y-4" onSubmit={submit} noValidate aria-describedby={error ? `${id}-error` : undefined}>
      {/* For password managers: which account this password belongs to. */}
      <input type="email" name="username" autoComplete="username" value={hosted?.email ?? ''} readOnly hidden />
      <NewPasswordField id={`${id}-password`} value={password} onChange={setPassword} />
      {needsCode && (
        <Field label="Code from the email" htmlFor={`${id}-code`} required
               hint={`To check it’s you, we’ve emailed a code to ${hosted?.email ?? 'you'}.`}>
          <Input id={`${id}-code`} inputMode="numeric" autoComplete="one-time-code" value={code} maxLength={12}
                 onChange={e => setCode(e.target.value)} className="tnum tracking-[0.2em]" />
        </Field>
      )}
      <Tick checked={others} onChange={setOthers} id={`${id}-others`}
            hint="Any phone, tablet or computer signed in as you, apart from this one, will need to sign in again.">
        Sign me out on my other devices
      </Tick>
      {error && <p id={`${id}-error`} role="alert" className="text-[0.875rem] text-critical">{error}</p>}
      <div className="flex flex-wrap gap-2">
        <Button type="submit" variant="primary" loading={busy} disabled={!password}>{needsCode ? 'Save with the code' : submitLabel}</Button>
        {needsCode && (
          <Button type="button" variant="ghost" disabled={busy}
                  onClick={async () => { const err = await hosted?.sendReauthCode(); setError(err ?? null); }}>
            Send a new code
          </Button>
        )}
      </div>
    </form>
  );
}
