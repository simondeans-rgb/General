'use client';

import * as React from 'react';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { Lock } from 'lucide-react';
import { RecordSheet } from '@/components/app/record-sheet';
import { Button, ErrorState, Field, Input, Select } from '@/components/ui';
import { useRows } from '@/lib/query';
import { runAs } from '@/lib/db/client';
import { useSession } from '@/lib/auth/session';
import * as I from '@/lib/repos/inbox';
import { PushToggle } from '@/components/app/pwa';

const CATEGORIES: { key: string; label: string; body: string; locked?: boolean; roles?: string[] }[] = [
  { key: 'schedule', label: 'Class changes', body: 'Cancellations, moves and cover', locked: true },
  { key: 'safety', label: 'Safety', body: 'Medical and emergency-contact changes', locked: true, roles: ['owner', 'admin'] },
  { key: 'messages', label: 'Messages', body: 'Messages, replies and reminders' },
  { key: 'payments', label: 'Payments', body: 'Invoices and payment problems' },
  { key: 'progress', label: 'Progress', body: 'Feedback, milestones and reports' },
  { key: 'enrolment', label: 'Enrolment', body: 'Enquiries, trials, waiting lists' },
];

/** What a person wants to hear about (R-019). Class changes and safety stay on. */
export function NotificationSettings({ onClose }: { onClose: () => void }) {
  const { session } = useSession();
  const qc = useQueryClient();
  const prefs = useRows<I.Pref>(['my-prefs'], I.MY_PREFS);
  const quiet = useRows<{ quiet_from: string | null; quiet_to: string | null; email_digest: boolean; sms_urgent: boolean; weekly_summary: boolean; weekly_summary_dow: number }>(['my-quiet'], I.MY_QUIET);
  const sms = useMutation({
    mutationFn: (on: boolean) => runAs(session, q => q(I.SET_SMS_URGENT, [on])),
    onSuccess: () => qc.invalidateQueries({ queryKey: ['db'] }),
  });
  const weekly = useMutation({
    mutationFn: (v: { on: boolean; dow: number }) => runAs(session, q => q(I.SET_WEEKLY, [v.on, v.dow])),
    onSuccess: () => qc.invalidateQueries({ queryKey: ['db'] }),
  });
  const digest = useMutation({
    mutationFn: (on: boolean) => runAs(session, q => q(I.SET_DIGEST, [on])),
    onSuccess: () => qc.invalidateQueries({ queryKey: ['db'] }),
  });
  const [from, setFrom] = React.useState<string | null>(null);
  const [to, setTo] = React.useState<string | null>(null);
  const q0 = quiet.data?.[0];
  const qFrom = from ?? q0?.quiet_from ?? '';
  const qTo = to ?? q0?.quiet_to ?? '';
  const get = (k: string) => prefs.data?.find(p => p.category === k) ?? { category: k, in_app: true, email: true };
  const set = useMutation({
    mutationFn: (p: I.Pref) => runAs(session, q => q(I.SET_PREF, [p.category, p.in_app, p.email])),
    onSuccess: () => qc.invalidateQueries({ queryKey: ['db'] }),
  });
  const saveQuiet = useMutation({
    mutationFn: () => runAs(session, q => q(I.SET_QUIET, [qFrom || null, qTo || null])),
    onSuccess: () => { qc.invalidateQueries({ queryKey: ['db'] }); onClose(); },
  });
  const shown = CATEGORIES.filter(c => !c.roles || c.roles.includes(session?.role ?? ''));
  return (
    <RecordSheet title="Notification settings" onClose={onClose} onSave={() => saveQuiet.mutate()} saving={saveQuiet.isPending}
      error={saveQuiet.error} saveLabel="Done" canSave={!qFrom === !qTo}>
      {(set.error ?? sms.error) != null && <ErrorState error={set.error ?? sms.error} />}
      <table className="w-full text-sm">
        <thead className="border-b-2 border-ink"><tr className="text-left"><th scope="col" className="label pb-2 font-semibold">Tell me about</th>
          <th scope="col" className="label w-20 pb-2 text-center font-semibold">In app</th><th scope="col" className="label w-16 pb-2 text-center font-semibold">Email</th></tr></thead>
        <tbody className="divide-y divide-line">
          {shown.map(c => {
            const p = get(c.key);
            return (
              <tr key={c.key}>
                <td className="py-2.5 pr-2"><span className="block font-semibold">{c.label}
                  {c.locked && <span className="ml-1.5 inline-flex items-center gap-0.5 text-[0.7812rem] font-medium text-ink-3"><Lock className="size-3" aria-hidden />Always on</span>}</span>
                  <span className="block text-[0.8125rem] text-ink-3">{c.body}</span></td>
                {(['in_app', 'email'] as const).map(ch => (
                  <td key={ch} className="text-center">
                    <input type="checkbox" aria-label={`${c.label}: ${ch === 'in_app' ? 'in the app' : 'email'}`}
                      className="size-5 accent-[var(--color-accent)]" disabled={c.locked} checked={c.locked || p[ch]}
                      onChange={e => set.mutate({ ...p, [ch]: e.target.checked })} />
                  </td>
                ))}
              </tr>
            );
          })}
        </tbody>
      </table>
      <p className="text-[0.8125rem] text-ink-3">Class changes and safety notices always reach you. Urgent ones (a class cancelled or moved today or tomorrow, an emergency) come straight away, even in quiet hours. Things the school marks “for the summary” wait for the daily email. Email starts once the school connects an email service.</p>
      <p className="text-[0.8125rem] text-ink-3">Emails and alerts about health, safety, consent or money never include the detail: they say there is something new and link to it here.</p>
      <label className="flex items-start gap-2.5 text-sm">
        <input type="checkbox" className="mt-0.5 size-5 shrink-0 accent-[var(--color-accent)]" checked={!!q0?.email_digest}
          onChange={e => digest.mutate(e.target.checked)} />
        <span className="font-semibold">One email a day instead
          <span className="block text-[0.8125rem] font-normal text-ink-3">A summary at 5pm of anything you haven’t seen. Urgent notices — a class cancelled today, a safety alert — still come straight away.</span></span>
      </label>
      <label className="flex items-start gap-2.5 text-sm">
        <input type="checkbox" className="mt-0.5 size-5 shrink-0 accent-[var(--color-accent)]" checked={!!q0?.sms_urgent}
          onChange={e => sms.mutate(e.target.checked)} />
        <span className="font-semibold">Text me about urgent changes
          <span className="block text-[0.8125rem] font-normal text-ink-3">Only urgent notices, to the mobile number the school has for you. Texts start once the school connects a text service.</span></span>
      </label>
      {session?.role === 'guardian' && <WeeklySummary on={!!q0?.weekly_summary} dow={q0?.weekly_summary_dow ?? 0}
        onChange={(on, dow) => weekly.mutate({ on, dow })} error={weekly.error} />}
      <PushToggle />
      <div className="grid grid-cols-2 gap-3">
        <Field label="Quiet from" htmlFor="qh-f"><Input id="qh-f" type="time" value={qFrom} onChange={e => setFrom(e.target.value)} /></Field>
        <Field label="Until" htmlFor="qh-t"><Input id="qh-t" type="time" value={qTo} onChange={e => setTo(e.target.value)} /></Field>
      </div>
      <p className="text-[0.8125rem] text-ink-3">During quiet hours, emails and phone alerts wait until the morning. Leave both empty for none.</p>
    </RecordSheet>
  );
}

const DAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];

/**
 * The week ahead in one email (SW-021): classes, shows and rehearsals,
 * deadlines and money due, across every child, on the day the family picks.
 * The same lines can be seen here first.
 */
function WeeklySummary({ on, dow, onChange, error }: { on: boolean; dow: number; onChange: (on: boolean, dow: number) => void; error: unknown }) {
  const [peek, setPeek] = React.useState(false);
  const lines = useRows<I.WeekLine>(['my-week-summary'], I.MY_WEEK_SUMMARY, [], { enabled: peek });
  const sections = [...new Set((lines.data ?? []).map(l => l.section))];
  return (
    <div className="space-y-2">
      <label className="flex items-start gap-2.5 text-sm">
        <input type="checkbox" className="mt-0.5 size-5 shrink-0 accent-[var(--color-accent)]" checked={on}
          onChange={e => onChange(e.target.checked, dow)} />
        <span className="font-semibold">A summary of the week ahead
          <span className="block text-[0.8125rem] font-normal text-ink-3">One email at 5pm on the day you choose: each child’s classes, shows and rehearsals, what to reply to, and what is due to pay.</span></span>
      </label>
      {on && (
        <Field label="Send it on" htmlFor="ws-day">
          <Select id="ws-day" value={String(dow)} onChange={e => onChange(true, Number(e.target.value))} className="w-auto">
            {DAYS.map((d, i) => <option key={d} value={i}>{d}</option>)}
          </Select>
        </Field>
      )}
      {error != null && <ErrorState error={error} />}
      <Button size="sm" variant="ghost" className="-ml-2" onClick={() => setPeek(v => !v)}>{peek ? 'Hide this week’s summary' : 'See this week’s summary'}</Button>
      {peek && lines.data && (lines.data.length === 0
        ? <p className="text-[0.8125rem] text-ink-3">Nothing on in the next seven days.</p>
        : <div className="space-y-2 text-[0.8438rem]">{sections.map(sec => (
            <div key={sec}><p className="font-semibold">{sec}</p>
              <ul className="list-disc pl-5 text-ink-2">{lines.data!.filter(l => l.section === sec).map((l, i) => <li key={i}>{l.child ? `${l.child}: ` : ''}{l.line}</li>)}</ul></div>
          ))}</div>)}
    </div>
  );
}
