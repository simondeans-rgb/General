'use client';

import * as React from 'react';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { RecordSheet } from '@/components/app/record-sheet';
import { Button, Field, Select, SectionHead, StatusLine } from '@/components/ui';
import { useRows } from '@/lib/query';
import { runAs, readAs } from '@/lib/db/client';
import { money } from '@/lib/format';
import { useSession } from '@/lib/auth/session';
import * as C from '@/lib/repos/classes';

function useCopy(onDone: (r: C.CopyResult) => void) {
  const { session } = useSession();
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (v: { ids: string[]; term: string; reenrol: boolean }) =>
      (await runAs(session, q => q<{ r: C.CopyResult }>(C.COPY_CLASSES, [v.ids, v.term, v.reenrol])))[0]!.r,
    onSuccess: r => { qc.invalidateQueries({ queryKey: ['db'] }); onDone(r); },
  });
}

function Result({ r }: { r: C.CopyResult }) {
  return (
    <div className="space-y-2 text-sm">
      <p><span className="font-semibold text-positive">Done.</span>{' '}
        {r.classes} class{r.classes === 1 ? '' : 'es'} set up, with {r.sessions} sessions.
        {r.enrolled > 0 && ` ${r.enrolled} students carried over.`}</p>
      {r.skipped > 0 && <p className="text-ink-2">{r.skipped} were already in that term and were left alone.</p>}
      {r.not_fitted.length > 0 && (
        <div className="border-l-2 border-caution py-1 pl-3">
          <p className="font-semibold"><span className="text-caution">No room</span> for {r.not_fitted.length}:</p>
          <ul className="mt-1 list-disc pl-5 text-[0.8438rem] text-ink-2">
            {r.not_fitted.map((n, i) => <li key={i}>{n.student} — {n.class}</li>)}
          </ul>
        </div>
      )}
    </div>
  );
}

const DAY = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];

/** What Start next term will do, shown before it does it (SW-016). Reads only. */
function Preview({ p, reenrol }: { p: C.TermPreview; reenrol: boolean }) {
  const copied = p.classes.filter(c => !c.skipped);
  const full = copied.filter(c => c.not_fitted.length > 0);
  const places = copied.reduce((n, c) => n + c.capacity, 0);
  const carried = copied.reduce((n, c) => n + c.carried, 0);
  const conflicts = full.length + p.room_clashes.length + p.teacher_clashes.length;
  return (
    <div className="space-y-6 text-sm">
      <section aria-labelledby="pv-classes">
        <SectionHead as="h3" id="pv-classes" title={`${p.term.name}: ${copied.length} class${copied.length === 1 ? '' : 'es'}`}
          meta={reenrol ? `${carried} of ${places} places taken by students carried over` : `${places} places, nobody enrolled yet`} />
        <ul className="max-h-48 divide-y divide-line overflow-y-auto">
          {p.classes.map(c => (
            <li key={c.id} className="flex flex-wrap items-baseline gap-x-3 py-1.5">
              <span className="min-w-0 flex-1 truncate">{c.name}<span className="text-ink-3"> · {DAY[c.day_of_week]} {c.start_time}</span></span>
              <span className="tnum text-[0.8125rem] text-ink-2">{c.skipped ? 'Already there, left alone' : reenrol ? `${c.carried} of ${c.capacity}` : `${c.capacity} places`}</span>
            </li>
          ))}
        </ul>
      </section>

      <section aria-labelledby="pv-conflicts">
        <SectionHead as="h3" id="pv-conflicts" title="Conflicts" meta={conflicts ? `${conflicts} to look at` : undefined} />
        {conflicts === 0 && <StatusLine className="pt-2" live={false} title="No conflicts" detail="Every carried-over student fits, and no room or teacher is booked twice." />}
        <ul className="divide-y divide-line">
          {full.map(c => (
            <li key={c.id} className="py-2"><span className="font-semibold text-caution">More students than places</span> in {c.name}: {c.not_fitted.length} would not fit
              <span className="block text-[0.8125rem] text-ink-3">{c.not_fitted.join(', ')}</span></li>
          ))}
          {p.room_clashes.map((r, i) => (
            <li key={`r${i}`} className="py-2"><span className="font-semibold text-caution">Room booked twice</span>: {r.room}, {DAY[r.day_of_week]} {r.at}
              <span className="block text-[0.8125rem] text-ink-3">{r.a} and {r.b}</span></li>
          ))}
          {p.teacher_clashes.map((r, i) => (
            <li key={`t${i}`} className="py-2"><span className="font-semibold text-caution">Teacher in two places</span>: {r.teacher}, {DAY[r.day_of_week]} {r.at}
              <span className="block text-[0.8125rem] text-ink-3">{r.a} and {r.b}</span></li>
          ))}
        </ul>
      </section>

      {reenrol && (
        <section aria-labelledby="pv-fees">
          <SectionHead as="h3" id="pv-fees" title="Term fees by family" meta={`${p.fees.length} change · ${p.fees_unchanged} the same`} />
          {p.fees.length === 0 && <p className="pt-2 text-ink-2">No family’s term fees change.</p>}
          <ul className="max-h-40 divide-y divide-line overflow-y-auto">
            {p.fees.map(f => (
              <li key={f.family_id} className="flex flex-wrap items-baseline gap-x-3 py-1.5">
                <span className="min-w-0 flex-1 truncate">{f.family}</span>
                <span className="tnum text-[0.8125rem] text-ink-2">{money(f.old_minor)} → <span className="font-semibold text-ink">{money(f.new_minor)}</span></span>
              </li>
            ))}
          </ul>
          <p className="pt-1 text-[0.8125rem] text-ink-3">This term’s class fees against next term’s, before discounts. Nothing is billed until you run billing.</p>
        </section>
      )}

      <section aria-labelledby="pv-open">
        <SectionHead as="h3" id="pv-open" title="Not decided yet" meta={p.unanswered.length ? `${p.unanswered.length} re-enrolment repl${p.unanswered.length === 1 ? 'y' : 'ies'} missing` : undefined} />
        {p.unanswered.length === 0 ? <p className="pt-2 text-ink-2">No re-enrolment replies are waiting for {p.term.name}.</p> : (
          <ul className="max-h-32 divide-y divide-line overflow-y-auto">
            {p.unanswered.map((u, i) => <li key={i} className="py-1.5">{u.child}<span className="text-ink-3"> · {u.class ?? 'no class proposed'}</span></li>)}
          </ul>
        )}
      </section>

      <section aria-labelledby="pv-kept">
        <SectionHead as="h3" id="pv-kept" title="What will not change" />
        <p className="pt-2 text-ink-2">This term stays exactly as it is: its classes, {p.kept.enrolments} enrolments, {p.kept.registers} register marks, {p.kept.invoices} invoices and {p.kept.feedback} pieces of feedback. New classes are added to {p.term.name}; nothing is moved or deleted.</p>
      </section>
    </div>
  );
}

/** "Start next term": copy the current term's classes into another, with their students. Preview first (SW-016). */
export function TermRollover({ fromTerm, classes, onClose }: { fromTerm: C.TermRow; classes: C.ClassRow[]; onClose: () => void }) {
  const { session } = useSession();
  const terms = useRows<C.TermRow>(['term-tabs'], C.TERM_TABS);
  const targets = (terms.data ?? []).filter(t => t.id !== fromTerm.id && t.starts_on > fromTerm.starts_on);
  const [to, setTo] = React.useState('');
  const target = to || targets[0]?.id || '';
  const [picked, setPicked] = React.useState<Set<string>>(() => new Set(classes.map(c => c.id)));
  const [reenrol, setReenrol] = React.useState(true);
  const [result, setResult] = React.useState<C.CopyResult | null>(null);
  const copy = useCopy(setResult);
  const [preview, setPreview] = React.useState<C.TermPreview | null>(null);
  const look = useMutation({
    mutationFn: async () => (await readAs<{ p: C.TermPreview }>(session, C.TERM_PREVIEW, [[...picked], target, reenrol]))[0]!.p,
    onSuccess: setPreview,
  });
  if (result) return <RecordSheet title="Next term is ready" onClose={onClose} onSave={onClose} saveLabel="Done"><Result r={result} /></RecordSheet>;
  if (preview) return (
    <RecordSheet title="Check before you start" subtitle={`${fromTerm.name} into ${preview.term.name}`} onClose={onClose}
      saving={copy.isPending} error={copy.error}
      saveLabel={`Start ${preview.term.name}`}
      onSave={() => copy.mutate({ ids: [...picked], term: target, reenrol })}>
      <Preview p={preview} reenrol={reenrol} />
      <Button size="sm" variant="ghost" className="-ml-2" onClick={() => setPreview(null)}>Back to the choices</Button>
    </RecordSheet>
  );
  return (
    <RecordSheet title="Start next term" subtitle={`Copy classes from ${fromTerm.name}`} onClose={onClose}
      saving={look.isPending} error={look.error} canSave={!!target && picked.size > 0}
      saveLabel="Preview"
      onSave={() => look.mutate()}>
      {targets.length === 0 ? (
        <p className="text-sm text-ink-2">Add the next term first, in School settings → Terms, with its dates and breaks. Then come back here.</p>
      ) : (
        <>
          <Field label="Into" htmlFor="ro-term" hint="Sessions are laid down between its dates, skipping its breaks.">
            <Select id="ro-term" value={target} onChange={e => setTo(e.target.value)}>
              {targets.map(t => <option key={t.id} value={t.id}>{t.name}</option>)}
            </Select>
          </Field>
          <label className="flex items-start gap-2.5 text-sm">
            <input type="checkbox" className="mt-0.5 size-5 shrink-0 accent-[var(--color-accent)]" checked={reenrol} onChange={e => setReenrol(e.target.checked)} />
            <span className="font-semibold">Carry the students over too<span className="block text-[0.8125rem] font-normal text-ink-3">Longest-standing first, never beyond a class’s places. Anyone who does not fit is listed.</span></span>
          </label>
          <fieldset>
            <legend className="w-full border-b-2 border-ink pb-1.5 text-[0.875rem] font-semibold">Classes <span className="font-normal text-ink-3">{picked.size} of {classes.length} chosen</span></legend>
            <ul className="max-h-60 divide-y divide-line overflow-y-auto">
              {classes.map(c => (
                <li key={c.id}>
                  <label className="flex min-h-11 items-center gap-2.5 py-2 text-sm">
                    <input type="checkbox" className="size-5 shrink-0 accent-[var(--color-accent)]" checked={picked.has(c.id)}
                      onChange={e => setPicked(p => { const n = new Set(p); e.target.checked ? n.add(c.id) : n.delete(c.id); return n; })} />
                    <span className="min-w-0 flex-1 truncate">{c.name}</span>
                    <span className="tnum text-[0.8125rem] text-ink-3">{c.enrolled} students</span>
                  </label>
                </li>
              ))}
            </ul>
          </fieldset>
        </>
      )}
    </RecordSheet>
  );
}

/** Duplicate one class into the same term (or another), without its students. */
export function DuplicateClass({ c, onClose }: { c: C.ClassRow; onClose: () => void }) {
  const terms = useRows<C.TermRow>(['term-tabs'], C.TERM_TABS);
  const [to, setTo] = React.useState(c.term_id);
  const [result, setResult] = React.useState<C.CopyResult | null>(null);
  const copy = useCopy(setResult);
  if (result) return <RecordSheet title="Duplicated" onClose={onClose} onSave={onClose} saveLabel="Done">
    <Result r={result} /><p className="text-[0.8125rem] text-ink-2">Edit the copy to change its day, time or name.</p></RecordSheet>;
  return (
    <RecordSheet title="Duplicate class" subtitle={c.name} onClose={onClose} saving={copy.isPending} error={copy.error}
      saveLabel="Duplicate" onSave={() => copy.mutate({ ids: [c.id], term: to, reenrol: false })}>
      <Field label="Into" htmlFor="dup-term" hint="Same teacher, room, price and settings. Nobody is enrolled.">
        <Select id="dup-term" value={to} onChange={e => setTo(e.target.value)}>
          {terms.data?.map(t => <option key={t.id} value={t.id}>{t.name}{t.id === c.term_id ? ' (this term)' : ''}</option>)}
        </Select>
      </Field>
    </RecordSheet>
  );
}
