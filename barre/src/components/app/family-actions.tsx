'use client';

import * as React from 'react';
import Link from 'next/link';
import { ArrowRight } from 'lucide-react';
import { Notice, SectionHead, Skeleton, StatusLine, type NoticeWord } from '@/components/ui';
import { useRows } from '@/lib/query';
import { money } from '@/lib/format';
import * as F from '@/lib/repos/family';
import * as B from '@/lib/repos/billing';
import { cn } from '@/lib/cn';

const SHOWN = 4;
const day = (v: string) => new Intl.DateTimeFormat('en-GB', { day: 'numeric', month: 'short', timeZone: 'Europe/London' }).format(new Date(v));

function wordFor(a: F.FamilyAction): { word: NoticeWord; tone: 'critical' | 'caution' | 'ink' } {
  const today = new Date().toISOString().slice(0, 10);
  if (a.urgent && a.due_on && String(a.due_on).slice(0, 10) < today) return { word: 'Act now', tone: 'critical' };
  if (a.due_on) return { word: `Due ${day(a.due_on)}`, tone: a.urgent ? 'critical' : 'caution' };
  if (a.urgent) return { word: 'Act now', tone: 'critical' };
  if (a.kind === 'invitation') return { word: 'New', tone: 'ink' };
  return { word: 'Check', tone: 'ink' };
}

/**
 * The family's To do (SW-012): one list across every child — what to pay
 * and what for, consents to give, invitations to answer, sizes, forms and
 * re-enrolment — each naming the child, linking to where it is done, and
 * gone once it is. Built by app.my_actions, so a guardian sees only their
 * own share of split bills and nothing the office has closed to them.
 */
export function FamilyToDo({ nameOf, solo }: { nameOf: (id: string, first: string) => string; solo: boolean }) {
  const rows = useRows<F.FamilyAction>(['my-actions'], F.MY_ACTIONS);
  const [all, setAll] = React.useState(false);
  const list = rows.data ?? [];
  if (rows.isLoading) return <Skeleton className="h-24" />;
  if (rows.error) return null;          // the rest of home still works; each area has its own page
  const shown = all ? list : list.slice(0, SHOWN);
  return (
    <section aria-labelledby="todo-h">
      <SectionHead id="todo-h" title="To do" meta={list.length ? `${list.length} thing${list.length === 1 ? '' : 's'}` : undefined} />
      {list.length === 0 && <StatusLine className="py-3" live={false} title="Nothing to do" detail="Payments, consents and replies are all up to date." />}
      <ul className="divide-y divide-line">
        {shown.map(a => {
          const w = wordFor(a);
          const who = a.student_id && a.child && !solo ? nameOf(a.student_id, a.child) : a.child && !a.student_id && !solo ? a.child : null;
          return (
            <li key={a.key} className="py-3.5">
              <Link href={a.href} className="group flex items-start gap-3 rounded-[var(--radius-sm)] hover:bg-surface-2/60">
                <Notice className="min-w-0 flex-1" word={w.word} tone={w.tone}
                  title={who ? <><span className="text-ink-2">{who.charAt(0).toUpperCase() + who.slice(1)}: </span>{a.title}</> : a.title}
                  detail={a.detail ?? undefined} />
                <ArrowRight className="mt-7 size-4 shrink-0 text-ink-3 group-hover:text-ink" aria-hidden />
              </Link>
            </li>
          );
        })}
      </ul>
      {list.length > SHOWN && (
        <button type="button" onClick={() => setAll(v => !v)}
          className="mt-1 inline-flex min-h-[44px] items-center text-[0.8438rem] font-semibold text-accent-text hover:underline">
          {all ? 'Show fewer' : `${list.length - SHOWN} more`}
        </button>
      )}
    </section>
  );
}

/**
 * Upcoming costs on home (quick win): what the next weeks will cost, before
 * anything is invoiced, with the full list on Payments.
 */
export function UpcomingCostsLine() {
  const rows = useRows<B.UpcomingCost>(['upcoming-costs'], B.UPCOMING_COSTS, [null]);
  // Invoiced fees are on To do already; this is what is still to come.
  const ahead = (rows.data ?? []).filter(c => c.state === 'expected');
  if (!ahead.length) return null;
  const total = ahead.reduce((n, c) => n + Number(c.amount_minor ?? 0), 0);
  const next = [...ahead].filter(c => c.due_on).sort((a, b) => String(a.due_on).localeCompare(String(b.due_on)))[0];
  return (
    <Link href="/family/payments#up-h" className={cn('group mt-3 flex items-start gap-3 border-t border-line pt-3')}>
      <span className="min-w-0 flex-1">
        <span className="block text-[0.875rem] font-semibold">Coming up, not invoiced yet: {money(total)}</span>
        <span className="block text-[0.8125rem] text-ink-3">
          {ahead.length} expected fee{ahead.length === 1 ? '' : 's'}{next ? ` · next ${next.title}, ${day(next.due_on!)}` : ''}
        </span>
      </span>
      <ArrowRight className="mt-1 size-4 shrink-0 text-ink-3 group-hover:text-ink" aria-hidden />
    </Link>
  );
}
