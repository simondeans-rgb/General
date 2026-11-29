'use client';

import * as React from 'react';
import Link from 'next/link';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { RecordSheet } from '@/components/app/record-sheet';
import { Button, EmptyState, ErrorState, Field, Input, Skeleton, StatusLine, Word, SectionHead } from '@/components/ui';
import type { ChoiceOption } from '@/components/ui';
import { useRows } from '@/lib/query';
import { runAs } from '@/lib/db/client';
import { useSession } from '@/lib/auth/session';
import * as I from '@/lib/repos/inbox';
import { relativeDay, time } from '@/lib/format';

/* Priority and delivery (SW-004, SW-017). */

export const PRIORITY_OPTIONS: ChoiceOption<I.Priority>[] = [
  { value: 'urgent', label: 'Urgent', hint: 'Straight away, by every route' },
  { value: 'normal', label: 'Normal', hint: 'As each family chose' },
  { value: 'low', label: 'For the summary', hint: 'In the app and the daily email' },
];

export const PRIORITY_HELP: Record<I.Priority, string> = {
  urgent: 'Goes at once by email, phone alert and text (for those who asked for texts), even in quiet hours. Keep it for cancellations, closures and emergencies.',
  normal: 'Goes in the app, and by email or phone alert as each family chose. Quiet hours and the daily email are respected.',
  low: 'Shows in the app and in the family’s daily summary email. No email or alert of its own.',
};

const CHANNEL: Record<string, string> = { in_app: 'In the app', email: 'Email', sms: 'Text', push: 'Phone alert' };
const STATUS: Record<string, { word: string; tone: 'positive' | 'critical' | 'caution' | 'muted' | 'ink' }> = {
  read: { word: 'Read', tone: 'positive' },
  delivered: { word: 'Delivered', tone: 'positive' },
  sent: { word: 'Sent', tone: 'ink' },
  queued: { word: 'Waiting', tone: 'muted' },
  failed: { word: 'Failed', tone: 'critical' },
  bounced: { word: 'Bounced', tone: 'critical' },
  cancelled: { word: 'Not sent', tone: 'muted' },
};

/** Every copy of one message or notice, per person and route. */
export function MessageDelivery({ id }: { id: string }) {
  const rows = useRows<I.Delivery>(['delivery', id], I.MESSAGE_DELIVERY, [id]);
  if (rows.isLoading) return <Skeleton className="h-16" />;
  if (rows.error) return <ErrorState error={rows.error} />;
  const list = rows.data ?? [];
  const problems = list.filter(r => (r.status === 'failed' || r.status === 'bounced') && !r.resolved && r.channel !== 'push').length;
  return (
    <section>
      <SectionHead title="Delivery" meta={problems ? `${problems} not delivered` : list.length ? 'Everything that went out' : undefined} />
      {list.length === 0 && <p className="pt-2 text-[0.8125rem] text-ink-3">Nothing has gone out yet.</p>}
      <ul className="max-h-72 divide-y divide-line overflow-y-auto">
        {list.map(r => {
          const s = STATUS[r.status] ?? { word: r.status, tone: 'ink' as const };
          return (
            <li key={`${r.channel}-${r.id}`} className="py-2 text-[0.875rem]">
              <span className="flex flex-wrap items-baseline gap-x-2">
                <span className="min-w-0 flex-1 truncate">{r.family_name ?? r.recipient ?? 'Someone'}
                  <span className="text-ink-3"> · {CHANNEL[r.channel] ?? r.channel}</span></span>
                <Word tone={r.resolved ? 'muted' : s.tone}>{r.resolved ? 'Dealt with' : s.word}</Word>
              </span>
              {r.reason && !r.resolved && <span className="block text-[0.8125rem] text-ink-3">{r.reason}</span>}
            </li>
          );
        })}
      </ul>
      {problems > 0 && <p className="pt-2 text-[0.8125rem]"><Link className="font-semibold text-accent-text hover:underline" href="/inbox?tab=delivery">Fix in Delivery problems</Link></p>}
    </section>
  );
}

/** What did not arrive in the last week, with a way to fix each. */
export function DeliveryProblems() {
  const rows = useRows<I.DeliveryProblem>(['delivery-problems'], I.DELIVERY_PROBLEMS);
  const [open, setOpen] = React.useState<I.DeliveryProblem | null>(null);
  const [done, setDone] = React.useState<string | null>(null);
  return (
    <section>
      <SectionHead title="Delivery problems" meta="Last 7 days" />
      <p className="pt-2 text-[0.8125rem] text-ink-3">Emails and texts that did not arrive, with what to do about each.</p>
      {done && <StatusLine className="pt-3" title={done} />}
      {rows.isLoading && <div className="space-y-2 pt-3">{[0, 1].map(i => <Skeleton key={i} className="h-16" />)}</div>}
      {rows.error && <ErrorState error={rows.error} onRetry={() => rows.refetch()} />}
      {rows.data?.length === 0 && <EmptyState title="Everything arrived"
        body="When an email bounces or a text cannot be delivered, it is listed here with what to do." />}
      <ul className="divide-y divide-line">
        {rows.data?.map(p => (
          <li key={p.id}>
            <button className="block w-full px-1 py-3 text-left hover:bg-surface-2/60" onClick={() => { setDone(null); setOpen(p); }}>
              <span className="flex flex-wrap items-baseline gap-x-2">
                <span className="font-semibold">{p.family_name ?? p.to_name ?? p.to_address}</span>
                <Word tone="critical">{p.status === 'bounced' ? 'Bounced' : 'Failed'}</Word>
                <span className="ml-auto text-[0.7812rem] text-ink-3">{relativeDay(p.failed_at)} {time(p.failed_at)}</span>
              </span>
              <span className="mt-0.5 block text-[0.875rem] text-ink-2">{CHANNEL[p.channel]} to {p.to_address}{p.subject ? ` · ${p.subject}` : ''}</span>
              <span className="mt-0.5 block text-[0.8125rem] text-ink-3">{p.reason}</span>
            </button>
          </li>
        ))}
      </ul>
      {open && <FixSheet problem={open} onClose={() => setOpen(null)} onDone={m => { setOpen(null); setDone(m); }} />}
    </section>
  );
}

function FixSheet({ problem: p, onClose, onDone }: { problem: I.DeliveryProblem; onClose: () => void; onDone: (m: string) => void }) {
  const { session } = useSession();
  const qc = useQueryClient();
  const [address, setAddress] = React.useState(p.to_address);
  const changed = address.trim().toLowerCase() !== p.to_address.toLowerCase();
  const after = (m: string) => { qc.invalidateQueries({ queryKey: ['db'] }); onDone(m); };
  const resend = useMutation({
    mutationFn: () => runAs(session, q => q(I.RESEND_DELIVERY, [p.id, changed ? address.trim() : null])),
    onSuccess: () => after(changed ? `Corrected and sent again to ${address.trim()}.` : 'Sent again.'),
  });
  const phoned = useMutation({
    mutationFn: () => runAs(session, q => q(I.RESOLVE_DELIVERY, [p.id, 'phoned', null])),
    onSuccess: () => after('Marked as contacted by phone.'),
  });
  const email = p.channel === 'email';
  return (
    <RecordSheet title={p.family_name ?? p.to_name ?? 'Delivery problem'} subtitle={p.reason}
      onClose={onClose} onSave={() => resend.mutate()} saving={resend.isPending} error={resend.error ?? phoned.error}
      saveLabel={changed ? 'Correct and send again' : 'Send again'} canSave={address.trim().length > 3}>
      <p className="text-[0.875rem] text-ink-2">{CHANNEL[p.channel]}{p.subject ? `: ${p.subject}` : ''}</p>
      <Field label={email ? 'Email address' : 'Mobile number'} htmlFor="fix-addr"
        hint={`A corrected ${email ? 'address' : 'number'} is saved on ${p.family_name ? 'their family record' : 'their record'} for next time. Their sign-in does not change.`}>
        <Input id="fix-addr" type={email ? 'email' : 'tel'} value={address} onChange={e => setAddress(e.target.value)} />
      </Field>
      <div className="border-t border-line pt-3">
        <p className="text-[0.875rem]">Or ring them{p.phone ? <> on <a className="font-semibold text-accent-text hover:underline" href={`tel:${p.phone.replace(/\s/g, '')}`}>{p.phone}</a></> : ''}, then record it.</p>
        <Button size="sm" variant="ghost" className="-ml-2 mt-1" loading={phoned.isPending} onClick={() => phoned.mutate()}>Contacted by phone</Button>
        {p.family_id && <Link href={`/people?id=${p.family_id}`} className="ml-2 text-[0.8125rem] font-semibold text-accent-text hover:underline">Family record</Link>}
      </div>
    </RecordSheet>
  );
}
