'use client';

import { CheckCircle2, Flag } from 'lucide-react';
import { useRows } from '@/lib/query';
import { Skeleton } from '@/components/ui';
import * as P from '@/lib/repos/progress';
import { dateLong, dateShort } from '@/lib/format';

const word = (l: P.Level | null) => (l ? P.LEVELS.find(x => x.key === l)?.label ?? l : '');

/**
 * One child's term on one page (SW-022), for families and students to keep
 * and for staff to print: goals met, skills that moved, teachers' best lines,
 * practice and milestones. It is what the family would see — shared notes and
 * published levels only — and a Light class shows no levels. It celebrates
 * what was done; nothing is compared with anyone else.
 */
export function DevelopmentSummary({ studentId, termId }: { studentId: string; termId?: string | null }) {
  const row = useRows<{ s: P.DevSummary | null }>(['dev-summary', studentId, termId ?? ''], P.DEV_SUMMARY, [studentId, termId || null]);
  const s = row.data?.[0]?.s;
  if (row.isLoading) return <Skeleton className="h-72" />;
  if (!s) return <p className="py-4 text-[0.9375rem] text-ink-2">Nothing to show for this term.</p>;
  const name = s.student.first_name;
  const pct = s.attendance.of ? Math.round((100 * s.attendance.present) / s.attendance.of) : null;
  return (
    <article aria-labelledby={`sum-${s.student.id}`} className="space-y-6 print:break-after-page">
      <header className="border-b-2 border-ink pb-3">
        <p className="label">{s.term.name} · {dateShort(s.term.starts_on)} to {dateShort(s.term.ends_on)}</p>
        <h2 id={`sum-${s.student.id}`} className="font-display text-[1.75rem] leading-tight">{name} {s.student.last_name}</h2>
      </header>

      <dl className="grid grid-cols-2 gap-4 sm:grid-cols-4">
        {([
          ['Classes', s.attendance.of ? `${s.attendance.present} of ${s.attendance.of}` : '–'],
          ['Goals met', String(s.goals_met.length)],
          ['Practice', s.practice.minutes ? `${s.practice.minutes} min` : '–'],
          ['Practice streak', s.practice.streak ? `${s.practice.streak} week${s.practice.streak === 1 ? '' : 's'}` : '–'],
        ] as const).map(([k, v]) => (
          <div key={k} className="min-w-0">
            <dt className="text-[0.8125rem] text-ink-3">{k}</dt>
            <dd className="stat-number text-[1.5rem] leading-tight tnum">{v}</dd>
          </div>
        ))}
      </dl>
      {pct != null && pct >= 90 && <p className="text-[0.9375rem]">Came to nearly every class this term.</p>}

      <section aria-label="Goals">
        <h3 className="section-title border-b border-line pb-1">Goals</h3>
        {s.goals_met.length === 0 && s.goals_next.length === 0 && <p className="pt-2 text-[0.9375rem] text-ink-2">No goals set this term.</p>}
        <ul className="space-y-1.5 pt-2">
          {s.goals_met.map((g, i) => (
            <li key={`m${i}`} className="flex items-start gap-2"><CheckCircle2 className="mt-0.5 size-4 shrink-0 text-positive" aria-hidden />
              <span><span className="font-semibold">Met:</span> {g.text}{g.at ? <span className="text-ink-3"> · {dateShort(g.at)}</span> : null}</span></li>
          ))}
          {s.goals_next.map((g, i) => (
            <li key={`n${i}`} className="flex items-start gap-2"><Flag className="mt-0.5 size-4 shrink-0 text-accent-text" aria-hidden />
              <span><span className="font-semibold">Working on:</span> {g}</span></li>
          ))}
        </ul>
      </section>

      {s.skills.length > 0 && (
        <section aria-label="Skills">
          <h3 className="section-title border-b border-line pb-1">Skills this term</h3>
          <ul className="grid gap-x-6 pt-2 sm:grid-cols-2">
            {s.skills.map((k, i) => (
              <li key={i} className="flex items-baseline justify-between gap-3 border-b border-line py-1.5 text-[0.9375rem]">
                <span className="min-w-0">{k.skill}{k.style ? <span className="text-[0.8125rem] text-ink-3"> · {k.style}</span> : null}</span>
                <span className="shrink-0 text-[0.875rem]">{k.from && k.from !== k.level ? `${word(k.from)} → ` : ''}<b>{word(k.level)}</b></span>
              </li>
            ))}
          </ul>
        </section>
      )}

      {(s.highlights.length > 0 || s.report_comments.length > 0) && (
        <section aria-label="From the teachers">
          <h3 className="section-title border-b border-line pb-1">From {name}’s teachers</h3>
          <div className="space-y-3 pt-2">
            {s.report_comments.map((r, i) => (
              <blockquote key={`r${i}`} className="whitespace-pre-wrap text-[0.9375rem] leading-snug">{r.comment}
                {r.class_name && <footer className="mt-0.5 text-[0.8125rem] text-ink-3">Term report · {r.class_name}</footer>}</blockquote>
            ))}
            {s.highlights.map((h, i) => (
              <blockquote key={`h${i}`} className="text-[0.9375rem] leading-snug">“{h.text}”
                <footer className="mt-0.5 text-[0.8125rem] text-ink-3">{[h.author, h.class_name, dateShort(h.at)].filter(Boolean).join(' · ')}</footer></blockquote>
            ))}
          </div>
        </section>
      )}

      {s.milestones.length > 0 && (
        <section aria-label="Milestones">
          <h3 className="section-title border-b border-line pb-1">Milestones</h3>
          <ul className="pt-2 text-[0.9375rem]">{s.milestones.map((m, i) => <li key={i}>{m.title} <span className="text-ink-3">· {dateShort(m.on)}</span></li>)}</ul>
        </section>
      )}
      <p className="text-[0.75rem] text-ink-3">Made {dateLong(new Date())}.</p>
    </article>
  );
}
