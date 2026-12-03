'use client';

import * as React from 'react';
import { Suspense } from 'react';
import Link from 'next/link';
import { useSearchParams } from 'next/navigation';
import { Printer } from 'lucide-react';
import { useRows } from '@/lib/query';
import { useSession } from '@/lib/auth/session';
import { Button, EmptyState, Select, Skeleton } from '@/components/ui';
import { DevelopmentSummary } from '@/components/app/development-summary';
import * as P from '@/lib/repos/progress';

export default function SummaryPage() {
  return <Suspense fallback={<div className="min-h-dvh" />}><Summary /></Suspense>;
}

/**
 * A printable development summary (SW-022): one child (?student=, or ?me=1
 * for a student's own), or every child in a class for staff (?class=), for a
 * chosen term. Plain page without app chrome so it prints cleanly. Who can
 * see whom is decided by the database, as everywhere else.
 */
function Summary() {
  const params = useSearchParams();
  const { session } = useSession();
  const me = params.get('me') === '1';
  const classId = params.get('class');
  const [term, setTerm] = React.useState<string>(params.get('term') ?? '');
  const self = useRows<{ id: string | null }>(['student-self'], `select app.student_self_id() as id`, [], { enabled: me });
  const studentId = me ? self.data?.[0]?.id ?? null : params.get('student');
  const terms = useRows<{ id: string; name: string }>(['summary-terms'], P.TERMS);
  const kids = useRows<{ id: string }>(['summary-class', classId ?? ''],
    `select s.id from enrolment e join student s on s.id = e.student_id and s.deleted_at is null
      where e.class_id = $1 and e.status = 'active' and e.deleted_at is null order by s.last_name, s.first_name`,
    [classId], { enabled: !!classId });
  const back = !session ? '/' : session.role === 'student' ? '/learn' : session.role === 'guardian'
    ? `/family/feedback${studentId ? `?child=${studentId}` : ''}` : classId ? '/teach/reports' : '/teach/students';
  const ids = classId ? (kids.data ?? []).map(k => k.id) : studentId ? [studentId] : [];
  return (
    <main id="main" className="min-h-dvh bg-surface px-4 pb-12 pt-6 print:p-0">
      <div className="mx-auto max-w-2xl">
        <div className="mb-6 flex flex-wrap items-center gap-3 print:hidden">
          <Link href={back} className="text-[0.875rem] font-semibold text-accent-text hover:underline">Back</Link>
          <span className="min-w-0 flex-1" />
          {!!terms.data?.length && (
            <Select aria-label="Term" value={term} onChange={e => setTerm(e.target.value)} className="h-10 w-auto text-[0.875rem]">
              <option value="">This term</option>
              {terms.data.map(t => <option key={t.id} value={t.id}>{t.name}</option>)}
            </Select>
          )}
          {ids.length > 0 && <Button size="sm" onClick={() => window.print()}><Printer className="size-4" aria-hidden /> Print or save as PDF</Button>}
        </div>
        {!session && <EmptyState title="Sign in to see this summary" body="Summaries are for the student, their family and their teachers." />}
        {session && (self.isLoading || kids.isLoading) && <Skeleton className="h-72" />}
        {session && !ids.length && !self.isLoading && !kids.isLoading && (
          <EmptyState title="No one to show" body="Open a summary from a child’s progress page, or from a class." />
        )}
        <div className="space-y-12">
          {ids.map(id => <DevelopmentSummary key={id} studentId={id} termId={term || null} />)}
        </div>
      </div>
    </main>
  );
}
