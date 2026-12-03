'use client';

import * as React from 'react';
import { Eye, EyeOff } from 'lucide-react';
import { SignInBrand } from '@/components/app/sign-in-brand';
import { Field, Input } from '@/components/ui';
import { MIN_PASSWORD } from '@/lib/auth/messages';

/** The sign-in screens' layout (/signin, /reset, /auth/confirm): brand panel, then the form. */
export function AuthFrame({ labelledBy, children }: { labelledBy: string; children: React.ReactNode }) {
  return (
    <main id="main" className="min-h-dvh bg-surface lg:grid lg:grid-cols-[minmax(0,5fr)_minmax(0,6fr)]">
      <SignInBrand />
      <section aria-labelledby={labelledBy} className="-mt-4 rounded-t-[20px] bg-surface px-5 pb-12 pt-7 sm:px-10 lg:mt-0 lg:rounded-none lg:px-16 lg:pt-14">
        <div className="mx-auto max-w-md">{children}</div>
      </section>
    </main>
  );
}

export function AuthHeading({ id, children }: { id: string; children: React.ReactNode }) {
  return <h2 id={id} className="font-display text-[1.625rem] font-[800] leading-tight [font-stretch:112%]">{children}</h2>;
}

/** A new password, with a button to show it (easier on a phone than typing it twice). */
export function NewPasswordField({ id, value, onChange, label = 'New password', error }: {
  id: string; value: string; onChange: (v: string) => void; label?: string; error?: string | null;
}) {
  const [show, setShow] = React.useState(false);
  return (
    <Field label={label} htmlFor={id} required error={error ?? undefined}
           hint={`At least ${MIN_PASSWORD} characters. A short phrase of a few words is easy to remember and hard to guess.`}>
      <div className="relative">
        <Input id={id} type={show ? 'text' : 'password'} autoComplete="new-password" value={value} className="pr-12"
               onChange={e => onChange(e.target.value)} aria-invalid={error ? true : undefined} />
        <button type="button" onClick={() => setShow(s => !s)} aria-pressed={show} aria-label={show ? 'Hide password' : 'Show password'}
                className="absolute inset-y-0 right-0 grid w-11 place-items-center text-ink-3 hover:text-ink">
          {show ? <EyeOff className="size-4" aria-hidden /> : <Eye className="size-4" aria-hidden />}
        </button>
      </div>
    </Field>
  );
}

/** A tick box with its words beside it, at least 44px tall. */
export function Tick({ checked, onChange, children, hint, id }: {
  checked: boolean; onChange: (v: boolean) => void; children: React.ReactNode; hint?: React.ReactNode; id?: string;
}) {
  return (
    <label className="flex min-h-[44px] items-start gap-3 py-2 text-[0.9062rem]" htmlFor={id}>
      <input id={id} type="checkbox" checked={checked} onChange={e => onChange(e.target.checked)}
             className="mt-0.5 size-[18px] shrink-0 accent-[var(--color-accent)]" />
      <span className="min-w-0">
        <span className="block font-medium">{children}</span>
        {hint && <span className="mt-0.5 block text-[0.8125rem] text-ink-3">{hint}</span>}
      </span>
    </label>
  );
}
