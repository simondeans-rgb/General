'use client';

import * as React from 'react';
import Link from 'next/link';
import { Check, X } from 'lucide-react';
import { ErrorState, FilterTabs, SectionHead, Skeleton, Word } from '@/components/ui';
import { useRows } from '@/lib/query';
import { dateLong } from '@/lib/format';
import { cn } from '@/lib/cn';
import * as E from '@/lib/repos/events';

const FEE_WORD: Record<E.Readiness['fee'], string> = { none: 'No fee', unbilled: 'Fee not billed yet', unpaid: 'Fee unpaid', part_paid: 'Fee part paid', paid: 'Fee paid' };
const LICENCE_WORD: Record<E.Readiness['licence'], string> = { not_needed: '', unknown: 'Licence: not decided', needed: 'Licence needed, not issued', issued: 'Licence issued' };

/** One line of a dancer's checklist: a tick or a cross, then the words (never colour alone). */
function Item({ ok, children, quiet }: { ok: boolean; children: React.ReactNode; quiet?: boolean }) {
  return (
    <li className={cn('flex items-start gap-1.5', quiet && 'text-ink-3')}>
      {ok ? <Check className="mt-[0.2em] size-[0.95em] shrink-0 text-positive" strokeWidth={2.4} aria-hidden />
          : <X className="mt-[0.2em] size-[0.95em] shrink-0 text-caution" strokeWidth={2.4} aria-hidden />}
      <span><span className="sr-only">{ok ? 'Done: ' : 'Not done: '}</span>{children}</span>
    </li>
  );
}

function Checklist({ r, family }: { r: E.Readiness; family?: boolean }) {
  return (
    <ul className="mt-1 grid gap-x-6 gap-y-0.5 text-[0.8438rem] text-ink-2 sm:grid-cols-2">
      <Item ok={r.consent_ok}>{r.consent}</Item>
      <Item ok={r.fee === 'none' || r.fee === 'paid'} quiet={r.fee === 'none'}>{FEE_WORD[r.fee]}</Item>
      {r.costume !== 'none' && <Item ok={r.costume === 'set'}>{r.costume_detail ?? 'Costume'}</Item>}
      {r.rehearsals_held > 0 && <Item ok={r.rehearsals_attended >= r.rehearsals_held}>Rehearsals: {r.rehearsals_attended} of {r.rehearsals_held} attended</Item>}
      {r.chaperone !== 'Not needed' && <Item ok={r.chaperone_ok}>{family ? (r.chaperone_ok ? 'Chaperone arranged' : 'Chaperone not arranged yet') : `Chaperone: ${r.chaperone}`}</Item>}
      {r.licence !== 'not_needed' && <Item ok={r.licence !== 'needed'}>{LICENCE_WORD[r.licence]}</Item>}
    </ul>
  );
}

/**
 * Who is ready for a show or event (SW-023): per dancer, consent, fee,
 * costume size, rehearsals, chaperone and licence, with a Not ready filter.
 */
export function EventReadiness({ eventId }: { eventId: string }) {
  const rows = useRows<E.Readiness>(['event-readiness', eventId], E.EVENT_READINESS, [eventId]);
  const [show, setShow] = React.useState<'not_ready' | 'all'>('not_ready');
  const all = rows.data ?? [];
  const notReady = all.filter(r => !r.ready);
  const list = show === 'all' ? all : notReady;
  return (
    <section aria-labelledby={`ready-${eventId}`}>
      <SectionHead as="h3" id={`ready-${eventId}`} title="Readiness"
        meta={rows.data ? `${all.length - notReady.length} of ${all.length} ready` : undefined} />
      <FilterTabs label="Show dancers" value={show} onChange={setShow} className="mt-1"
        options={[['not_ready', 'Not ready', notReady.length], ['all', 'Everyone', all.length]]} />
      {rows.isLoading && <Skeleton className="mt-3 h-24" />}
      {rows.error != null && <ErrorState error={rows.error} onRetry={() => rows.refetch()} />}
      {rows.data && list.length === 0 && (
        <p className="py-3 text-[0.875rem] text-ink-3">{all.length ? 'Everyone going is ready.' : 'Nobody is confirmed for this yet.'}</p>
      )}
      <ul className="divide-y divide-line">
        {list.map(r => (
          <li key={r.student_id} className="py-2.5">
            <div className="flex flex-wrap items-baseline gap-x-2">
              <span className="min-w-0 flex-1 font-semibold">{r.student}{r.class_name && <span className="font-normal text-ink-3"> · {r.class_name}</span>}</span>
              <Word tone={r.ready ? 'positive' : 'caution'}>{r.ready ? 'Ready' : 'Not ready'}</Word>
            </div>
            <Checklist r={r} />
          </li>
        ))}
      </ul>
    </section>
  );
}

/** A family's own children, for every show or event ahead (SW-023). */
export function MyEventReadiness({ nameOf }: { nameOf?: (id: string, first: string) => string }) {
  const rows = useRows<E.MyReadiness>(['my-event-readiness'], E.MY_EVENT_READINESS);
  if (!rows.data?.length) return null;
  const events = [...new Map(rows.data.map(r => [r.event_id, r])).values()];
  return (
    <section aria-labelledby="my-ready-h" className="space-y-4">
      <SectionHead id="my-ready-h" title="Getting ready" meta="What is still needed before each show or event" />
      {events.map(ev => (
        <div key={ev.event_id}>
          <p className="font-semibold">{ev.event_title}<span className="font-normal text-ink-3"> · {dateLong(ev.starts_at)}</span></p>
          <ul className="divide-y divide-line">
            {rows.data!.filter(r => r.event_id === ev.event_id).map(r => (
              <li key={r.student_id} className="py-2">
                <div className="flex flex-wrap items-baseline gap-x-2">
                  <span className="min-w-0 flex-1 text-[0.9375rem] font-semibold">{nameOf ? nameOf(r.student_id, r.student.split(' ')[0] ?? r.student) : r.student}</span>
                  <Word tone={r.ready ? 'positive' : 'caution'}>{r.ready ? 'Ready' : 'Not ready'}</Word>
                </div>
                <Checklist r={r} family />
                {!r.ready && r.missing.includes('fee') && r.fee !== 'unbilled' && (
                  <Link href="/family/payments" className="mt-1 inline-block text-[0.8125rem] font-semibold text-accent-text hover:underline">Pay the fee</Link>
                )}
              </li>
            ))}
          </ul>
        </div>
      ))}
    </section>
  );
}
