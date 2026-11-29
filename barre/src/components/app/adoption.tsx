'use client';

import * as React from 'react';
import { useRows } from '@/lib/query';
import { ErrorState, Skeleton } from '@/components/ui';
import { dateShort } from '@/lib/format';
import { cn } from '@/lib/cn';

type Week = { studio_id?: string; name?: string; week_start: string; registers: number; feedback: number; invoices: number;
  messages: number; families_active: number; bookings: number };
type Activation = { id: string; name: string; status: string; checklist_done: number; checklist_total: number; checklist_pct: number;
  checklist_next: string | null; school_size: string | null; simple_mode: boolean; days_to_first_register: number | null; score: number };

const MEASURES: [keyof Week, string][] = [
  ['registers', 'Registers'], ['feedback', 'Feedback'], ['invoices', 'Invoices'],
  ['messages', 'Messages'], ['families_active', 'Families active'], ['bookings', 'Bookings'],
];
const SIZE: Record<string, string> = { small: 'Small', growing: 'Growing', large: 'Large' };

/**
 * How each school is getting on, and how much of Swayvo it uses (SW-013,
 * SW-027). Counts only, made from each school's own records: no one is
 * tracked, no names are shown and nothing goes to an analytics service.
 */
export function PlatformAdoption() {
  const act = useRows<Activation>(['activation'], `select * from app.platform_activation()`);
  const use = useRows<Week>(['platform-adoption'], `select * from app.platform_adoption(4)`);
  const schools = (act.data ?? []).filter(a => a.status !== 'cancelled');
  const byId = React.useMemo(() => {
    const m = new Map<string, Week[]>();
    for (const w of use.data ?? []) m.set(w.studio_id!, [...(m.get(w.studio_id!) ?? []), w]);
    return m;
  }, [use.data]);
  const avg = schools.length ? Math.round(schools.reduce((n, a) => n + a.checklist_pct, 0) / schools.length) : 0;
  const full = schools.filter(a => a.checklist_done === a.checklist_total).length;
  const thisWeek = (id: string) => byId.get(id)?.at(-1);
  const registering = schools.filter(a => (thisWeek(a.id)?.registers ?? 0) > 0).length;
  const reg = schools.map(a => a.days_to_first_register).filter((d): d is number => d != null).sort((a, b) => a - b);
  const median = reg.length ? reg[Math.floor(reg.length / 2)] : null;

  return (
    <section aria-labelledby="ad-h" className="min-w-0">
      <div className="flex flex-wrap items-baseline gap-x-4 border-b-2 border-ink pb-2">
        <h2 id="ad-h" className="section-title flex-1">Activation and use</h2>
        <span className="text-[0.8125rem] text-ink-3">Counts from each school’s own records. No one is tracked.</span>
      </div>
      {(act.isLoading || use.isLoading) && <Skeleton className="mt-3 h-32" />}
      {act.error != null && <div className="pt-3"><ErrorState error={act.error} /></div>}
      {use.error != null && <div className="pt-3"><ErrorState error={use.error} /></div>}
      {act.data && use.data && (
        <>
          <dl className="grid grid-cols-2 gap-x-6 gap-y-5 border-b border-line py-5 lg:grid-cols-4">
            <Fig label="Setup, on average" value={`${avg}%`} note="Getting-started checklist" />
            <Fig label="Fully set up" value={String(full)} note={`of ${schools.length} schools`} />
            <Fig label="Took registers this week" value={String(registering)} note={`of ${schools.length} schools`} />
            <Fig label="Days to first register" value={median == null ? '—' : String(median)} note="Median, from joining" />
          </dl>
          {/* Phones: one school per block. Wider: one row per school. */}
          <div>
            <table className="block w-full border-collapse text-[0.875rem] md:table">
              <caption className="sr-only">This week’s use per school, with the four-week total in brackets</caption>
              <thead className="hidden md:table-header-group">
                <tr className="border-b border-line text-left">
                  <th scope="col" className="label py-2 pr-3 font-normal">School</th>
                  <th scope="col" className="label py-2 pr-3 font-normal">Setup</th>
                  {MEASURES.map(([k, l]) => <th key={k} scope="col" className="label py-2 pr-3 text-right font-normal">{l}</th>)}
                </tr>
              </thead>
              <tbody className="block divide-y divide-line md:table-row-group">
                {schools.map(a => {
                  const weeks = byId.get(a.id) ?? [];
                  const now = weeks.at(-1);
                  return (
                    <tr key={a.id} className="grid grid-cols-3 gap-x-3 gap-y-1 py-3 md:table-row md:py-0">
                      <th scope="row" className="col-span-3 text-left font-semibold md:py-2.5 md:pr-3">
                        {a.name}
                        <span className="block text-[0.8125rem] font-normal text-ink-3">
                          {a.school_size ? SIZE[a.school_size] : 'Size not given'}{a.simple_mode ? ' · simpler mode' : ''}
                        </span>
                      </th>
                      <td className="col-span-3 md:py-2.5 md:pr-3">
                        <span className={cn('tnum font-semibold', a.checklist_pct === 100 ? 'text-positive' : a.checklist_pct < 50 ? 'text-caution' : 'text-ink')}>{a.checklist_pct}%</span>
                        {a.checklist_next && <span className="block text-[0.8125rem] text-ink-3">Next: {a.checklist_next.toLowerCase()}</span>}
                      </td>
                      {MEASURES.map(([k, l]) => (
                        <td key={k} className="tnum md:py-2.5 md:pr-3 md:text-right">
                          <span className="block text-[0.75rem] text-ink-3 md:hidden">{l}</span>
                          {Number(now?.[k] ?? 0)}
                          <span className="text-ink-3"> ({weeks.reduce((n, w) => n + Number(w[k]), 0)})</span>
                        </td>
                      ))}
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
          <p className="pt-2 text-[0.8125rem] text-ink-3">
            This week{use.data[0] ? `, from ${dateShort(use.data.at(-1)!.week_start)}` : ''}; the last four weeks in brackets.
            Families active means families who read a notice, sent a message or booked that week.
          </p>
        </>
      )}
    </section>
  );
}

/** One school, week by week, for the school panel. */
export function SchoolUsage({ id }: { id: string }) {
  const use = useRows<Week>(['platform-adoption-8'], `select * from app.platform_adoption(8)`);
  const weeks = (use.data ?? []).filter(w => w.studio_id === id);
  if (use.isLoading) return <Skeleton className="h-24" />;
  if (use.error) return <ErrorState error={use.error} />;
  return (
    <div className="overflow-x-auto">
      <table className="w-full border-collapse text-[0.75rem]">
        <caption className="sr-only">Use per week, last eight weeks</caption>
        <thead>
          <tr className="border-b border-line text-left">
            <th scope="col" className="py-1.5 pr-2 font-normal text-ink-3">Week of</th>
            {MEASURES.map(([k, l]) => <th key={k} scope="col" className="py-1.5 pr-2 text-right font-normal text-ink-3">{l}</th>)}
          </tr>
        </thead>
        <tbody className="divide-y divide-line">
          {weeks.map(w => (
            <tr key={w.week_start}>
              <th scope="row" className="whitespace-nowrap py-1.5 pr-2 text-left font-medium">{dateShort(w.week_start)}</th>
              {MEASURES.map(([k]) => <td key={k} className="tnum py-1.5 pr-2 text-right">{Number(w[k])}</td>)}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function Fig({ label, value, note }: { label: string; value: string; note: string }) {
  return (
    <div className="min-w-0">
      <dt className="label">{label}</dt>
      <dd className="stat-number mt-1.5 text-[1.5rem] leading-none">{value}</dd>
      <dd className="mt-1 text-[0.8125rem] text-ink-3">{note}</dd>
    </div>
  );
}
