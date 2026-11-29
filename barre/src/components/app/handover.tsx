'use client';

import * as React from 'react';
import Link from 'next/link';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { ChevronRight } from 'lucide-react';
import { useRows } from '@/lib/query';
import { runAs } from '@/lib/db/client';
import { useSession } from '@/lib/auth/session';
import { Button, ErrorState, SectionHead, StatusLine } from '@/components/ui';
import { dayDateTime, relativeDay, time } from '@/lib/format';

export type Handover = { session_id: string; class_name: string; starts_at: string; part: 'regular' | 'cover' | 'office';
  regular_name: string | null; cover_name: string | null; note: string | null; note_at: string | null;
  reply: string | null; reply_at: string | null; can_note: boolean; can_reply: boolean };

export const SESSION_HANDOVER = `select * from app.cover_handovers($1)`;
const MY_HANDOVERS = `select * from app.cover_handovers()`;
const MEDICAL = 'Medical needs and allergies stay in each child’s safety brief on the register, not here.';

/** A note to write or answer, saved on its own. */
function NoteForm({ id, label, hint, initial, sql, sessionId, submit }: {
  id: string; label: string; hint: string; initial: string | null; sql: string; sessionId: string; submit: string;
}) {
  const { session } = useSession();
  const qc = useQueryClient();
  const [text, setText] = React.useState(initial ?? '');
  const [saved, setSaved] = React.useState(false);
  const save = useMutation({
    mutationFn: () => runAs(session, q => q(sql, [sessionId, text])),
    onSuccess: () => { setSaved(true); qc.invalidateQueries({ queryKey: ['db'] }); },
  });
  return (
    <form className="space-y-2" onSubmit={e => { e.preventDefault(); save.mutate(); }}>
      <label htmlFor={id} className="block text-[0.875rem] font-semibold">{label}</label>
      <p id={`${id}-hint`} className="text-[0.8125rem] text-ink-3">{hint}</p>
      <textarea id={id} aria-describedby={`${id}-hint`} rows={4} maxLength={2000} value={text}
        onChange={e => { setText(e.target.value); setSaved(false); }}
        className="w-full rounded-[var(--radius-md)] border border-line-strong bg-surface px-3 py-2 text-[0.9375rem] focus:border-ink" />
      <div className="flex flex-wrap items-center gap-3">
        <Button type="submit" size="sm" variant="primary" loading={save.isPending} disabled={text.trim() === (initial ?? '').trim()}>{submit}</Button>
        {saved && <StatusLine title="Saved" detail="The other teacher has been told." />}
      </div>
      {save.error != null && <ErrorState error={save.error} />}
    </form>
  );
}

/**
 * The handover on a register (SW-026): what the usual teacher left for the
 * cover teacher, and the cover teacher's note back. Only those two and the
 * office can read it.
 */
export function HandoverCard({ sessionId }: { sessionId: string }) {
  const q = useRows<Handover>(['handover', sessionId], SESSION_HANDOVER, [sessionId]);
  const h = q.data?.[0];
  if (!h || (!h.cover_name && !h.note)) return null;
  return (
    <section aria-labelledby="handover-h" className="space-y-4">
      <div className="border-b-2 border-ink pb-2">
        <h2 id="handover-h" className="section-title">Handover</h2>
        <p className="text-[0.8125rem] text-ink-3">
          {h.cover_name ? `${h.cover_name} is covering${h.regular_name ? ` for ${h.regular_name}` : ''}.` : 'For whoever covers this class.'} Only the two teachers and the office see this.
        </p>
      </div>
      {h.part === 'cover' || !h.can_note ? (
        <div>
          <p className="label">From {h.regular_name ?? 'the usual teacher'}{h.note_at ? ` · ${relativeDay(h.note_at)}` : ''}</p>
          <p className="mt-1 whitespace-pre-line text-[0.9375rem]">{h.note ?? 'No handover note was left.'}</p>
        </div>
      ) : (
        <NoteForm id={`ho-${sessionId}`} label="Your handover note" sql="select app.set_handover_note($1, $2)" sessionId={sessionId}
          initial={h.note} submit="Save note" hint={`What to work on, the music, who to keep an eye on. ${MEDICAL}`} />
      )}
      {h.can_reply ? (
        <NoteForm id={`hr-${sessionId}`} label={`Note back to ${h.regular_name ?? 'the usual teacher'}`} sql="select app.reply_handover($1, $2)"
          sessionId={sessionId} initial={h.reply} submit="Send note back" hint="How it went, what you covered, anything to follow up." />
      ) : h.reply ? (
        <div>
          <p className="label">Back from {h.cover_name ?? 'the cover teacher'}{h.reply_at ? ` · ${relativeDay(h.reply_at)}` : ''}</p>
          <p className="mt-1 whitespace-pre-line text-[0.9375rem]">{h.reply}</p>
        </div>
      ) : null}
    </section>
  );
}

/** On a teacher's Today: classes they are covering, and their own classes someone else covers. */
export function HandoverList() {
  const q = useRows<Handover>(['my-handovers'], MY_HANDOVERS);
  const rows = q.data ?? [];
  if (q.error) return <ErrorState error={q.error} />;
  if (!rows.length) return null;
  const covering = rows.filter(r => r.part === 'cover');
  const mine = rows.filter(r => r.part === 'regular');
  return (
    <section aria-labelledby="handover-list-h">
      <SectionHead id="handover-list-h" title="Cover handovers" meta={`${rows.length}`} />
      <ul className="divide-y divide-line">
        {covering.map(r => (
          <li key={r.session_id} className="py-3">
            <Link href={`/teach/register?session=${r.session_id}`} className="group flex min-h-11 items-start gap-3">
              <span className="min-w-0 flex-1">
                <span className="block font-semibold">You cover {r.class_name}</span>
                <span className="block text-[0.8125rem] text-ink-3">{dayDateTime(r.starts_at)} · for {r.regular_name ?? 'another teacher'}</span>
                <span className="mt-1 block line-clamp-2 text-[0.875rem] text-ink-2">{r.note ?? 'No handover note yet.'}</span>
                {r.reply && <span className="mt-0.5 block text-[0.8125rem] font-semibold text-positive">You left a note back</span>}
              </span>
              <ChevronRight className="mt-1 size-4 shrink-0 text-ink-3 group-hover:text-ink" aria-hidden />
            </Link>
          </li>
        ))}
        {mine.map(r => <MineRow key={r.session_id} r={r} />)}
      </ul>
    </section>
  );
}

function MineRow({ r }: { r: Handover }) {
  const [open, setOpen] = React.useState(false);
  return (
    <li className="py-3">
      <p className="font-semibold">{r.cover_name ?? 'Someone'} covers your {r.class_name}</p>
      <p className="text-[0.8125rem] text-ink-3">{relativeDay(r.starts_at)} · {time(r.starts_at)}</p>
      {r.note && !open && <p className="mt-1 line-clamp-2 text-[0.875rem] text-ink-2">Your note: {r.note}</p>}
      {r.reply && <p className="mt-1 whitespace-pre-line text-[0.875rem]"><span className="font-semibold">Back from {r.cover_name}:</span> {r.reply}</p>}
      {r.can_note && (open
        ? <div className="mt-3"><NoteForm id={`hm-${r.session_id}`} label="Your handover note" sql="select app.set_handover_note($1, $2)"
            sessionId={r.session_id} initial={r.note} submit="Save note" hint={`What to work on, the music, who to keep an eye on. ${MEDICAL}`} /></div>
        : <button type="button" onClick={() => setOpen(true)} aria-expanded={false}
            className="mt-1 inline-flex min-h-11 items-center text-[0.875rem] font-semibold text-accent-text hover:underline">
            {r.note ? 'Change the handover note' : 'Leave a handover note'}
          </button>)}
    </li>
  );
}
