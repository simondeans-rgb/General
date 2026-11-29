'use client';

import * as React from 'react';
import Link from 'next/link';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { Check, ChevronRight } from 'lucide-react';
import { Shell } from '@/components/app/shell';
import { useRows, useRow } from '@/lib/query';
import { runAs } from '@/lib/db/client';
import { useSession } from '@/lib/auth/session';
import { Beats, Button, Skeleton, ErrorState } from '@/components/ui';
import { SchoolProfileCard, useSimpleMode } from '@/components/app/school-profile';
import { relativeDay } from '@/lib/format';
import { cn } from '@/lib/cn';
import { FirstTimetable } from '@/components/app/first-timetable';
import { countSummary, setupCount, type Beat } from '@/lib/setup-count';

/**
 * Studio setup.
 *
 * Each step is a fact about the studio that can be checked in the database, so
 * progress is derived rather than stored as a number that can drift out of
 * step with reality. Leave halfway through, come back next week, and the wizard
 * knows exactly what is still missing.
 */
type Step = {
  key: string;
  title: string;
  blurb: string;
  count: string;          // returns { n } — non-zero means the step is done
  href: string;
  cta: string;
};

const STEPS: Step[] = [
  { key: 'studio', title: 'Studio details', blurb: 'Name, timezone and how families reach you.',
    count: `select count(*)::int n from studio where contact_email is not null and deleted_at is null`,
    href: '/studio', cta: 'Studio settings' },
  { key: 'brand', title: 'Your style and brand', blurb: 'Choose Classic or Urban, then add your logo and colours, so the app looks like yours to every family.',
    count: `select (brand_colour is not null or logo_url is not null)::int n from studio`,
    href: '/account#brand', cta: 'Choose a style' },
  { key: 'privacy', title: 'Privacy notice', blurb: 'A link to your privacy notice, shown wherever families give their details.',
    count: `select (privacy_notice_url is not null)::int n from studio`,
    href: '/studio', cta: 'Add the link' },
  { key: 'dsl', title: 'Safeguarding lead', blurb: 'Name your Designated Safeguarding Lead (and a deputy if you can), record the contact outside the school (your LADO), and record staff DBS checks. Until a lead is named, concerns come only to you.',
    count: `select (dsl_user_id is not null)::int n from studio`,
    href: '/safeguarding', cta: 'Name your lead' },
  { key: 'locations', title: 'Locations and rooms', blurb: 'Where classes happen, and which room each uses.',
    count: `select count(*)::int n from location where deleted_at is null`,
    href: '/studio#places', cta: 'Add a location' },
  { key: 'styles', title: 'Dance styles and levels', blurb: 'Ballet, tap, grades — how you group your teaching.',
    count: `select count(*)::int n from dance_style where deleted_at is null`,
    href: '/studio#teaching', cta: 'Add styles' },
  { key: 'frameworks', title: 'Skills and feedback phrases', blurb: 'The skills you track for each style, and the quick phrases teachers use after class.',
    count: `select count(*)::int n from framework_skill where deleted_at is null`,
    href: '/studio#teaching', cta: 'Review skills' },
  { key: 'terms', title: 'Terms', blurb: 'Term dates and half-term breaks, so sessions generate correctly.',
    count: `select count(*)::int n from term where deleted_at is null`,
    href: '/studio#terms', cta: 'Add a term' },
  { key: 'staff', title: 'Teachers', blurb: 'Who teaches what. They get their own simplified app.',
    count: `select count(*)::int n from staff_member where deleted_at is null`,
    href: '/people', cta: 'Add teachers' },
  { key: 'classes', title: 'Classes', blurb: 'Day, time, capacity and price. Sessions are generated for you.',
    count: `select count(*)::int n from class where deleted_at is null`,
    href: '/onboarding#ob-timetable', cta: 'Create classes' },
  { key: 'families', title: 'Families', blurb: 'Import a spreadsheet you already keep, or add families one by one. Then invite them to the app.',
    count: `select count(*)::int n from family where deleted_at is null`,
    href: '/people?import=1', cta: 'Import or add families' },
  { key: 'discounts', title: 'Prices and discounts', blurb: 'Sibling and multi-class discounts, bursaries, class packs for drop-ins, and whether families pay before they book.',
    count: `select count(*)::int n from discount_rule where enabled and deleted_at is null`,
    href: '/studio#money', cta: 'Set discounts' },
  { key: 'payments', title: 'Term billing', blurb: 'Raise every family’s invoice for the term (or month) in one run, check them, then send. Card payments start once Stripe is connected on a hosted deployment.',
    count: `select count(*)::int n from billing_run`,
    href: '/billing', cta: 'Run term billing' },
];

type CheckItem = { key: string; label: string; hint: string; href: string; done: boolean; n: number; done_at: string | null };

/** Steps for tools that simpler mode keeps out of the way (SW-028). */
const ADVANCED_STEPS = new Set(['discounts', 'payments']);

export default function Onboarding() {
  const { session } = useSession();
  const rows = useRows<{ key: string; n: number }>(['onboarding'],
    STEPS.map(s => `select '${s.key}' as key, n from (${s.count}) x`).join('\nunion all\n'));
  // The getting-started checklist (SW-013): checked facts, kept by the
  // database so the platform can see how far each school has got.
  const checklist = useRows<CheckItem>(['setup-checklist'], `select * from app.setup_checklist()`);
  const { hide, profile, loaded } = useSimpleMode();
  const qc = useQueryClient();
  const record = useMutation({
    mutationFn: () => runAs(session, q => q(`select app.record_setup_progress()`)),
    onSuccess: () => qc.invalidateQueries({ queryKey: ['db', 'setup-checklist'] }),
  });
  const newlyDone = (checklist.data ?? []).filter(c => c.done && !c.done_at).length;
  React.useEffect(() => { if (newlyDone > 0 && !record.isPending && !record.isError) record.mutate(); }, [newlyDone]); // eslint-disable-line react-hooks/exhaustive-deps

  const doneKeys = new Set((rows.data ?? []).filter(r => r.n > 0).map(r => r.key));
  // Only a school that really holds the demo's sample records says so (UR-11).
  const sample = useRow<{ sample_data: boolean }>(['sample-data'], `select sample_data from studio where deleted_at is null limit 1`);
  const [moreClasses, setMoreClasses] = React.useState(false);
  const steps = hide ? STEPS.filter(s => !ADVANCED_STEPS.has(s.key)) : STEPS;
  const items = checklist.data ?? [];
  const ticked = items.filter(c => c.done).length;
  const pct = items.length ? Math.floor(ticked * 100 / items.length) : 0;
  const next = items.find(c => !c.done);

  return (
    <Shell title="Set up your school" subtitle="Pick up wherever you left off" allow={['owner', 'admin']}>
      <div className="mx-auto max-w-[1240px]"><div className="max-w-2xl space-y-10">
        <section aria-labelledby="ob-progress" className="flex flex-col gap-x-10 gap-y-4 sm:flex-row sm:items-end">
          <div>
            <p className="label">Getting started</p>
            <p id="ob-progress" className="mt-1 flex items-baseline gap-2">
              <span className="display-xl text-[length:min(4rem,22vw)]">{checklist.data ? `${pct}%` : '–'}</span>
              <span className="text-[0.9375rem] text-ink-2">{checklist.data ? `${ticked} of ${items.length} done` : ''}</span>
            </p>
            {checklist.data && <Beats value={ticked} max={items.length} label={`${ticked} of ${items.length} getting-started steps done`} className="mt-2" />}
          </div>
          <div className="min-w-0 flex-1 sm:pb-1">
            {next ? (
              <>
                <p className="label text-accent-text">Next</p>
                <p className="mt-1 font-display text-[1.375rem] font-[800] leading-tight [font-stretch:112%]">{next.label}</p>
                <p className="mt-1 text-[0.875rem] text-ink-3">{next.hint}</p>
                {next.key !== 'profile' && <Link href={next.href} className="mt-3 inline-block"><Button variant="primary" tabIndex={-1}>{next.label}</Button></Link>}
              </>
            ) : checklist.data ? (
              <p className="font-display text-[1.375rem] font-[800] leading-tight text-positive [font-stretch:112%]">You are up and running.</p>
            ) : null}
          </div>
        </section>
        {checklist.error && <ErrorState error={checklist.error} onRetry={() => checklist.refetch()} />}

        {/* Asked first, because the answer decides what the rest of setup shows. */}
        {loaded && !profile?.school_size && <SchoolProfileCard />}

        {checklist.data && (
          <section aria-labelledby="ob-check">
            <div className="flex items-baseline gap-3 border-b-2 border-ink pb-2">
              <h2 id="ob-check" className="section-title flex-1">Getting started</h2>
              <span className="text-[0.8125rem] text-ink-3">{pct}% done</span>
            </div>
            <ol className="divide-y divide-line">
              {items.map(c => (
                <li key={c.key} className="grid grid-cols-[1.75rem_minmax(0,1fr)] items-start gap-x-3 py-3 sm:grid-cols-[1.75rem_minmax(0,1fr)_auto]">
                  <span aria-hidden className="pt-0.5">{c.done ? <Check className="size-5 text-positive" strokeWidth={2.4} /> : <span className="block size-5 rounded-full border-2 border-line-strong" />}</span>
                  <span className="min-w-0">
                    <span className="block font-semibold">{c.label}<span className="sr-only">{c.done ? ' (done)' : ' (to do)'}</span></span>
                    <span className="mt-0.5 block text-[0.875rem] text-ink-3">{c.hint}</span>
                    {c.done && c.done_at && <span className="mt-0.5 block text-[0.8125rem] font-semibold text-positive">Done {relativeDay(c.done_at)}</span>}
                  </span>
                  {c.key !== 'profile' || c.done ? (
                    <Link href={c.href} className="col-start-2 inline-flex min-h-11 shrink-0 items-center gap-0.5 justify-self-start text-[0.8438rem] font-semibold text-accent-text hover:underline sm:col-start-auto sm:justify-self-auto">
                      {c.done ? 'Review' : 'Start'}<ChevronRight className="size-3.5" aria-hidden />
                    </Link>
                  ) : <span className="col-start-2 text-[0.8125rem] text-ink-3 sm:col-start-auto">Above</span>}
                </li>
              ))}
            </ol>
          </section>
        )}

        {rows.data && (!doneKeys.has('classes') || moreClasses) && (
          <section aria-labelledby="ob-timetable">
            <div className="flex items-baseline gap-3 border-b-2 border-ink pb-2">
              <h2 id="ob-timetable" className="section-title flex-1">Your first timetable</h2>
              <span className="text-[0.8125rem] text-ink-3">Sessions are made for you</span>
            </div>
            <p className="pb-4 pt-2 text-[0.875rem] text-ink-2">
              Type your weekly classes here, all on one page. Use Copy to for a class that runs on more than one day.
            </p>
            <FirstTimetable />
          </section>
        )}
        {rows.data && doneKeys.has('classes') && !moreClasses && (
          <p className="text-[0.875rem] text-ink-2">
            Classes are on your timetable.{' '}
            <button className="font-semibold text-accent-text hover:underline" onClick={() => setMoreClasses(true)}>Add several more here</button>
            {' '}or one at a time from <Link href="/classes" className="font-semibold text-accent-text hover:underline">Classes</Link>.
          </p>
        )}

        {rows.isLoading && <Skeleton className="h-40" />}
        {rows.error && <ErrorState error={rows.error} onRetry={() => rows.refetch()} />}

        {rows.data && (
          <section aria-labelledby="ob-steps">
            <div className="flex items-baseline gap-3 border-b-2 border-ink pb-2">
              <h2 id="ob-steps" className="section-title flex-1">Everything you can set up</h2>
              <span className="text-[0.8125rem] text-ink-3">{steps.filter(x => doneKeys.has(x.key)).length} of {steps.length} done</span>
            </div>
            <SetupCount beats={setupCount(doneKeys)} />
            {hide && <p className="pt-2 text-[0.8125rem] text-ink-3">Simpler mode is on: discount rules and term billing runs are left out. Show them from School settings.</p>}
            <ol className="divide-y divide-line">
              {steps.map((s, i) => {
                const complete = doneKeys.has(s.key);
                const count = rows.data!.find(r => r.key === s.key)?.n ?? 0;
                return (
                  <li key={s.key} className="grid grid-cols-[2.25rem_minmax(0,1fr)] items-start gap-x-3 py-3.5 sm:grid-cols-[2.25rem_minmax(0,1fr)_auto]">
                    <span aria-hidden className={cn('font-display text-[1.375rem] leading-none tnum', complete ? 'text-ink-3' : 'text-ink')}>
                      {complete ? <Check className="mt-0.5 size-5 text-positive" strokeWidth={2.4} /> : i + 1}
                    </span>
                    <span className="min-w-0">
                      <span className="block font-semibold">{s.title}
                        <span className="sr-only">{complete ? ' (done)' : ' (to do)'}</span></span>
                      <span className="mt-0.5 block text-[0.875rem] text-ink-3">{s.blurb}</span>
                      {(complete || s.key === 'payments') && (
                        <span className="mt-1 block text-[0.8125rem]">
                          {complete && <span className="font-semibold text-positive">Done{count > 1 ? ` · ${count} added` : ''}</span>}
                          {complete && s.key === 'payments' && <span className="text-ink-3"> · </span>}
                          {s.key === 'payments' && <span className="text-ink-3">Card payments need Stripe</span>}
                        </span>
                      )}
                    </span>
                    <Link href={s.href}
                      className="col-start-2 inline-flex min-h-10 shrink-0 items-center gap-0.5 justify-self-start sm:col-start-auto sm:justify-self-auto text-[0.8438rem] font-semibold text-accent-text hover:underline [@media(pointer:fine)]:min-h-0 [@media(pointer:fine)]:pt-0.5">
                      {complete ? 'Review' : s.cta}
                      <ChevronRight className="size-3.5" aria-hidden />
                    </Link>
                  </li>
                );
              })}
            </ol>
          </section>
        )}

        {sample.data?.sample_data && (
          <p className="text-[0.8125rem] text-ink-3">
            This school was created with sample data so you can see how everything fits together.
            Starting fresh, every step would be empty and this page would walk you through them in order.
          </p>
        )}
      </div></div>
    </Shell>
  );
}

/* The mark's rhythm: the downbeat tall, beat five lifted, the rest short. */
const HEIGHTS = [100, 44, 44, 44, 75, 44, 44, 44];

/**
 * The setup count (F16): eight beats, each filling as its steps are done.
 * A beat that fills while you watch (a class added below, say) rises on the
 * count; with reduced motion it simply appears full.
 */
function SetupCount({ beats }: { beats: Beat[] }) {
  // Start empty on first paint, then rise, so the fill is seen.
  const [shown, setShown] = React.useState(false);
  React.useEffect(() => { const t = requestAnimationFrame(() => setShown(true)); return () => cancelAnimationFrame(t); }, []);
  const summary = countSummary(beats);
  return (
    <div className="mt-4">
      <ol aria-label={`Setup count: ${summary}`} className="flex h-16 items-end gap-1.5">
        {beats.map((b, i) => (
          <li key={b.beat} className="flex h-full flex-col justify-end" style={{ marginLeft: i === 4 ? 10 : 0 }}>
            <span className="sr-only">{`Count ${b.beat}, ${b.label}: ${b.complete ? 'done' : `${b.done} of ${b.total} done`}.`}</span>
            <span aria-hidden title={`${b.label} · ${b.done} of ${b.total}`}
              className="relative block w-3 overflow-hidden rounded-[2px] bg-surface-3" style={{ height: `${HEIGHTS[i]}%` }}>
              <span className="absolute inset-x-0 bottom-0 block bg-accent transition-[height] ease-[var(--ease-out)]"
                style={{ height: shown ? `${b.fill * 100}%` : 0, transitionDuration: 'calc(var(--beat) * 2)', transitionDelay: `${i * 60}ms`,
                         background: i === 0 && b.complete ? 'var(--color-secondary, var(--color-accent))' : undefined }} />
            </span>
          </li>
        ))}
      </ol>
      <p aria-hidden className="mt-2 text-[0.8125rem] text-ink-3">{summary}</p>
    </div>
  );
}
