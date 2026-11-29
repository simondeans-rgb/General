'use client';

import * as React from 'react';
import Link from 'next/link';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { Button, ErrorState, FilterTabs, Input, SectionHead, Skeleton, StatusLine, Word } from '@/components/ui';
import { useRows } from '@/lib/query';
import { runAs } from '@/lib/db/client';
import { useSession } from '@/lib/auth/session';
import { relativeDay } from '@/lib/format';
import * as R from '@/lib/repos/reports';
import type { RetentionSignal } from '@/lib/repos/dashboard';

type Show = 'open' | 'done' | 'all';
const OUTCOMES: ['called' | 'emailed' | 'not_needed', string][] = [['called', 'Called'], ['emailed', 'Emailed'], ['not_needed', 'Not needed']];

/**
 * Children who may be drifting away (SW-015), each with the plain reason:
 * attendance that fell, re-enrolment not answered, an overdue account. These
 * are signals to look at, not predictions. The office records what it did,
 * with who and when; that closes the signal until something new happens.
 */
export function RetentionSignals() {
  const rows = useRows<RetentionSignal>(['retention-signals'], R.RETENTION_SIGNALS);
  const [show, setShow] = React.useState<Show>('open');
  const list = (rows.data ?? []).filter(r => show === 'all' || (show === 'open' ? r.open : !r.open));
  const open = (rows.data ?? []).filter(r => r.open).length;
  return (
    <section aria-labelledby="r-signals" id="signals" className="scroll-mt-24">
      <SectionHead id="r-signals" title="Children to check on" meta="Signals, not predictions: each says why it is here" />
      <FilterTabs label="Show" value={show} onChange={setShow} className="mt-2"
        options={[['open', 'To follow up', open], ['done', 'Followed up', (rows.data?.length ?? 0) - open], ['all', 'All']]} />
      {rows.isLoading && <div className="space-y-3 pt-3">{[0, 1].map(i => <Skeleton key={i} className="h-12" />)}</div>}
      {rows.error != null && <ErrorState error={rows.error} onRetry={() => rows.refetch()} />}
      {rows.data && list.length === 0 && (
        <p className="py-4 text-[0.875rem] text-ink-3">{show === 'open' ? 'Nobody to follow up: attendance is steady, re-enrolment is answered and accounts are up to date.' : 'Nothing here yet.'}</p>
      )}
      <ul className="divide-y divide-line">
        {list.map(r => <SignalRow key={`${r.student_id}-${r.signal}-${r.class_id ?? ''}`} r={r} />)}
      </ul>
      <p className="mt-2 text-[0.8125rem] text-ink-3">
        Attendance: came to at least three-quarters of a class earlier in its term, then missed two of the last three, or missed three in a row.
        Re-enrolment: no reply within a week of the reply date, a no, or nothing booked for a term starting within four weeks.
      </p>
    </section>
  );
}

function SignalRow({ r }: { r: RetentionSignal }) {
  const { session } = useSession();
  const qc = useQueryClient();
  const [note, setNote] = React.useState('');
  const [noting, setNoting] = React.useState(false);
  const record = useMutation({
    mutationFn: (outcome: string) => runAs(session, q => q(R.RECORD_FOLLOW_UP, [r.student_id, r.signal, outcome, note || null])),
    onSuccess: async () => { setNote(''); setNoting(false); await qc.invalidateQueries({ queryKey: ['db'] }); },
  });
  return (
    <li className="py-3">
      <div className="flex flex-wrap items-baseline gap-x-3 gap-y-1">
        <Word tone={r.open ? 'caution' : 'muted'} className="w-[6.5rem] shrink-0">{R.SIGNAL_WORD[r.signal]}</Word>
        <Link href={`/people?tab=students&id=${r.student_id}`} className="min-w-0 font-semibold hover:underline">{r.student}</Link>
        <span className="text-[0.8125rem] text-ink-3">{r.family}</span>
      </div>
      <p className="mt-0.5 text-[0.875rem] text-ink-2">{r.reason}</p>
      {!r.open && r.follow_up && (
        <StatusLine className="mt-1.5" live={false}
          title={`${R.FOLLOW_UP_WORD[r.follow_up]}${r.follow_up_by ? ` by ${r.follow_up_by}` : ''}${r.follow_up_at ? `, ${relativeDay(r.follow_up_at)}` : ''}`}
          detail={r.follow_up_note ?? undefined} />
      )}
      {r.open && (
        <div className="mt-2 flex flex-wrap items-center gap-2">
          {OUTCOMES.map(([v, label]) => (
            <Button key={v} size="sm" variant={v === 'not_needed' ? 'ghost' : 'secondary'} loading={record.isPending && record.variables === v}
              onClick={() => record.mutate(v)}>{label}</Button>
          ))}
          {!noting && <Button size="sm" variant="ghost" onClick={() => setNoting(true)}>Add a note</Button>}
          {noting && (
            <Input aria-label={`Note about ${r.student}`} value={note} maxLength={300} onChange={e => setNote(e.target.value)}
              placeholder="What was said (optional)" className="min-w-0 flex-1 basis-56" />
          )}
        </div>
      )}
      {record.error != null && <ErrorState error={record.error} />}
    </li>
  );
}
