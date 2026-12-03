'use client';

import * as React from 'react';
import { Copy, Check, Mail } from 'lucide-react';
import { Button, Input, StatusLine } from '@/components/ui';
import { HOSTED } from '@/lib/db/mode';
import { hostedToken } from '@/lib/auth/hosted-session';

const BASE = process.env.NEXT_PUBLIC_BASE_PATH ?? '';

/** A freshly made invitation link. Shown once: the database keeps only its hash.
 *  Hosted: Swayvo can email it too (Supabase Auth sends it; /api/invite-email). */
export function InviteLink({ link }: { link: string }) {
  const [copied, setCopied] = React.useState(false);
  const [sending, setSending] = React.useState(false);
  const [sent, setSent] = React.useState<string | null>(null);
  const [error, setError] = React.useState<string | null>(null);

  const email = async () => {
    const token = new URL(link, 'https://swayvo.invalid').searchParams.get('token');
    if (!token) return;
    setSending(true); setError(null);
    try {
      const auth = await hostedToken();
      const res = await fetch(`${BASE}/api/invite-email/`, {
        method: 'POST', cache: 'no-store',
        headers: { 'content-type': 'application/json', ...(auth ? { authorization: `Bearer ${auth}` } : {}) },
        body: JSON.stringify({ token }),
      });
      const out = await res.json().catch(() => ({})) as { email?: string; error?: string };
      if (res.ok) setSent(out.email ?? 'them');
      else setError((out.error ?? 'The email could not be sent. Copy the link and send it yourself.').replace(/^[A-Z_]{3,}:\s*/, ''));
    } catch {
      setError('Swayvo could not be reached. Copy the link and send it yourself, or try again.');
    }
    setSending(false);
  };

  return (
    <div className="mt-3 border-l-2 border-ink pl-3">
      <p className="text-[0.875rem] font-semibold">Invitation link <span className="font-normal text-ink-3">· works once, for 14 days</span></p>
      <div className="mt-2 flex gap-2">
        <Input readOnly value={link} aria-label="Invitation link" onFocus={e => e.currentTarget.select()} className="text-[0.7812rem]" />
        <Button size="sm" onClick={async () => {
          try { await navigator.clipboard.writeText(link); setCopied(true); setTimeout(() => setCopied(false), 1800); } catch {}
        }}>{copied ? <Check className="size-4" aria-hidden /> : <Copy className="size-4" aria-hidden />}{copied ? 'Copied' : 'Copy'}</Button>
      </div>
      {HOSTED ? (
        <div className="mt-2 space-y-2">
          {sent
            ? <StatusLine title={`Invitation emailed to ${sent}`} detail="It comes from Swayvo. The link in it signs them in and opens the invitation." />
            : <Button size="sm" loading={sending} onClick={email}><Mail className="size-4" aria-hidden /> Email it to them</Button>}
          {error && <p role="alert" className="text-[0.8125rem] text-critical">{error}</p>}
          <p className="text-[0.8125rem] text-ink-3">Or copy the link and send it yourself. It’s shown only now.</p>
        </div>
      ) : (
        <p className="mt-2 text-[0.8125rem] text-ink-3">Email delivery isn’t connected yet, so send this link yourself. It’s shown only now.</p>
      )}
    </div>
  );
}
