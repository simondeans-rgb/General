'use client';

import Link from 'next/link';
import { ArrowRight, CheckCircle2, Flag, PlayCircle } from 'lucide-react';
import { useRows } from '@/lib/query';
import { SectionHead, Skeleton } from '@/components/ui';
import * as P from '@/lib/repos/progress';
import { dateShort, relativeDay, time } from '@/lib/format';

const levelWord = (l: P.Level | null) => (l ? P.LEVELS.find(x => x.key === l)?.label : null);

/** A link to practise with: the item itself when it is a link, else the library. */
function Practise({ r, library }: { r: P.LinkedResource; library: string }) {
  const external = !!r.url && /^https:\/\//.test(r.url);
  return (
    <a href={external ? r.url! : library} target={external ? '_blank' : undefined} rel="noreferrer"
       className="inline-flex min-h-10 items-center gap-1.5 text-[0.875rem] font-semibold text-accent-text hover:underline">
      <PlayCircle className="size-4" aria-hidden /> {r.title}
    </a>
  );
}

/** When this is next looked at, in the class's own rhythm. */
function nextReview(w: P.NowWorkingOn): string | null {
  const cls = w.next_class ? `${w.next_class.name}, ${relativeDay(w.next_class.starts_at)} at ${time(w.next_class.starts_at)}` : null;
  const report = w.next_report ? `term report by ${dateShort(w.next_report.ends_on)}` : null;
  if (w.depth === 'full') return cls ? `Next look: ${cls}` : report ? `Next: ${report}` : null;
  if (w.depth === 'notes_skills') return [cls ? `Next class: ${cls}` : null, report].filter(Boolean).join(' · ') || null;
  return report ? `Next: ${report.charAt(0).toUpperCase()}${report.slice(1)}` : cls ? `Next class: ${cls}` : null;
}

/**
 * "Now working on" (SW-009): the current goals, the teacher's latest words,
 * something to practise with, recent practice and when it is next looked
 * at — one card, so nobody has to go looking. In a Light class it shows
 * goals and encouragement and no levels.
 */
export function NowWorkingOn({ studentId, name, student, compact }: {
  studentId: string; name?: string; student?: boolean; compact?: boolean;
}) {
  const row = useRows<{ w: P.NowWorkingOn | null }>(['now-working-on', studentId], P.NOW_WORKING_ON, [studentId]);
  const w = row.data?.[0]?.w;
  const library = student ? '/learn/library' : `/family/feedback?child=${studentId}`;
  const you = student || !name;
  if (row.isLoading) return <Skeleton className={compact ? 'h-16' : 'h-40'} />;
  if (!w) return null;
  const goals = w.goals;
  const fb = w.feedback;
  const linked = [...goals.map(g => g.resource), fb?.resource].filter((r): r is P.LinkedResource => !!r)
    .filter((r, i, a) => a.findIndex(x => x.id === r.id) === i);
  const review = nextReview(w);

  if (compact) {
    if (!goals.length && !fb) return null;
    return (
      <div className="border-l-2 border-accent py-1 pl-3 text-[0.875rem]" aria-label={`${name ?? 'Now'}: working on`}>
        <p className="font-semibold text-ink">
          <span className="text-ink-3">Working on: </span>{goals.length ? goals.map(g => g.text).join(' · ') : fb?.work_on ?? 'Keep it up'}
        </p>
        {goals.length > 0 && fb?.work_on && <p className="text-ink-2">From class: {fb.work_on}</p>}
        <p className="text-[0.8125rem] text-ink-3">
          {[w.practice.week_minutes ? `${w.practice.week_minutes} min practice this week` : null,
            w.practice.streak > 1 ? `${w.practice.streak} weeks in a row` : null, review].filter(Boolean).join(' · ')}
        </p>
        {linked[0] && <Practise r={linked[0]} library={library} />}
      </div>
    );
  }

  return (
    <section aria-labelledby={`nwo-${studentId}`}>
      <SectionHead id={`nwo-${studentId}`} title="Now working on" meta={review ?? undefined} />
      <div className="space-y-5 pt-3">
        {w.achieved && (
          <p className="flex items-start gap-2 text-[0.9375rem]">
            <CheckCircle2 className="mt-0.5 size-4 shrink-0 text-positive" aria-hidden />
            <span><span className="font-semibold">Goal met:</span> {w.achieved.text}</span>
          </p>
        )}
        {goals.length ? (
          <ul className="space-y-3">
            {goals.map(g => (
              <li key={g.id} className="flex items-start gap-2.5">
                <Flag className="mt-1 size-4 shrink-0 text-accent-text" aria-hidden />
                <div className="min-w-0 flex-1">
                  <p className="font-display text-[1.25rem] leading-tight">{g.text}</p>
                  <p className="text-[0.8125rem] text-ink-3">
                    {[g.status === 'proposed' ? (you ? 'Waiting for your teacher to agree' : 'Waiting for the teacher to agree') : (you ? 'Agreed with your teacher' : 'Agreed with the teacher'),
                      g.skill ? `${g.skill}${levelWord(g.level) ? ` · ${levelWord(g.level)}` : ''}` : null].filter(Boolean).join(' · ')}
                  </p>
                  <div className="flex flex-wrap gap-x-4">
                    {g.resource && <Practise r={g.resource} library={library} />}
                    {g.demo_url && <a href={g.demo_url} target="_blank" rel="noreferrer"
                      className="inline-flex min-h-10 items-center gap-1.5 text-[0.875rem] font-semibold text-accent-text hover:underline">
                      <PlayCircle className="size-4" aria-hidden /> Watch how it’s done</a>}
                  </div>
                </div>
              </li>
            ))}
          </ul>
        ) : (
          <p className="text-[0.9375rem] text-ink-2">
            {you ? 'No goal yet. Pick one thing to get better at, and your teacher will agree it with you.'
                 : `No goal yet. ${name}’s teacher sets one with them in class.`}
          </p>
        )}

        {fb && (
          <figure className="border-t border-line pt-3">
            <p className="label">Latest from {fb.author ?? (you ? 'your teacher' : 'the teacher')}</p>
            {fb.class_comment && <p className="mt-1 text-[0.875rem] text-ink-2">{fb.class_comment}</p>}
            {fb.going_well && <blockquote className="mt-1 text-[1rem] leading-snug">“{fb.going_well}”</blockquote>}
            {fb.work_on && <p className="mt-1.5 border-l-2 border-accent pl-3 text-[0.875rem] text-ink-2"><span className="font-semibold text-ink">To work on: </span>{fb.work_on}</p>}
            {fb.resource && !goals.some(g => g.resource?.id === fb.resource!.id) && <Practise r={fb.resource} library={library} />}
            <figcaption className="mt-1 text-[0.8125rem] text-ink-3">{[fb.class_name, relativeDay(fb.shared_at)].filter(Boolean).join(' · ')}</figcaption>
          </figure>
        )}

        <div className="border-t border-line pt-3">
          <p className="flex flex-wrap items-baseline gap-x-2">
            <span className="stat-number text-[1.5rem] leading-none tnum">{w.practice.week_minutes}</span>
            <span className="text-[0.875rem] text-ink-2">min practice this week{w.practice.streak > 1 ? ` · ${w.practice.streak} weeks in a row` : ''}</span>
          </p>
          {w.practice.recent.length > 0 && (
            <ul className="mt-1 text-[0.8125rem] text-ink-3">
              {w.practice.recent.map((p, i) => <li key={i}>{dateShort(p.on)} · {p.minutes} min{p.what ? ` · ${p.what}` : ''}</li>)}
            </ul>
          )}
        </div>

        <Link href={student ? '/summary/?me=1' : `/summary/?student=${studentId}`}
          className="inline-flex min-h-10 items-center gap-1.5 text-[0.875rem] font-semibold text-accent-text hover:underline">
          {you ? 'Your term so far' : `${name}’s term so far`} <ArrowRight className="size-4" aria-hidden />
        </Link>
      </div>
    </section>
  );
}
