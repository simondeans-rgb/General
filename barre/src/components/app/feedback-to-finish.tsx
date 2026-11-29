'use client';

import Link from 'next/link';
import { ChevronRight } from 'lucide-react';
import { useRows } from '@/lib/query';
import { SectionHead, Word } from '@/components/ui';
import * as P from '@/lib/repos/progress';
import { relativeDay } from '@/lib/format';

/**
 * The teacher's completion queue (SW-010): classes of the last week whose
 * feedback was started and not shared, or is due at the class's pace —
 * every class when tracking is Advanced, every few weeks when Structured,
 * once a term when Light. Nothing shows when nothing is owed.
 */
export function FeedbackToFinish({ limit = 5 }: { limit?: number }) {
  const rows = useRows<P.ToFinish>(['feedback-to-finish'], P.FEEDBACK_TO_FINISH);
  const list = rows.data ?? [];
  if (!list.length) return null;
  return (
    <section aria-labelledby="ftf-h">
      <SectionHead id="ftf-h" title="Feedback to finish" meta={list.length > 1 ? `${list.length} classes this week` : 'This week'} />
      <ul className="divide-y divide-line">
        {list.slice(0, limit).map(r => (
          <li key={r.session_id}>
            <Link href={`/teach/feedback/?session=${r.session_id}`} className="group flex min-h-14 items-center gap-3 py-3">
              <span className="min-w-0 flex-1">
                <span className="block truncate font-semibold">{r.class_name}, {relativeDay(r.starts_at)}</span>
                <span className="block text-[0.8125rem] text-ink-3">
                  {r.reason === 'drafts'
                    ? `${r.written} of ${r.present} written · not shared yet`
                    : `${r.present} were there · ${P.DEPTHS.find(d => d.key === r.depth)?.pace.toLowerCase() ?? ''}`}
                </span>
              </span>
              <Word tone={r.reason === 'drafts' ? 'caution' : 'muted'}>{r.reason === 'drafts' ? 'Draft' : P.depthLabel(r.depth)}</Word>
              <ChevronRight className="size-4 shrink-0 text-ink-3 group-hover:text-ink" aria-hidden />
            </Link>
          </li>
        ))}
      </ul>
    </section>
  );
}
