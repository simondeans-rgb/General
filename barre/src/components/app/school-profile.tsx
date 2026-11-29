'use client';

import * as React from 'react';
import Link from 'next/link';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { ChevronDown, ChevronRight, SlidersHorizontal } from 'lucide-react';
import { useRows } from '@/lib/query';
import { runAs } from '@/lib/db/client';
import { useSession } from '@/lib/auth/session';
import { Button, Choice, ErrorState, Skeleton, StatusLine } from '@/components/ui';
import { SettingsSection as Card, SettingsHead as CardHeader } from '@/components/app/progress-settings';

import { OFFERS, PROFILE, SIZES, setAdvancedShown, useSimpleMode, type Offer, type Profile, type SchoolSize } from './simple-mode';
export { OFFERS, SIZES, setAdvancedShown, useSimpleMode };

/**
 * Advanced settings, behind one quiet link while simpler mode is on.
 * Nothing is deleted or switched off: the settings keep working.
 */
export function Advanced({ children, what }: { children: React.ReactNode; what: string }) {
  const { hide, simple, revealed, settled } = useSimpleMode();
  if (!settled) return null;
  if (!hide) return <>{children}{simple && revealed && <AdvancedFooter />}</>;
  return (
    <section aria-label="Advanced settings" className="border-t border-line pt-4">
      <p className="text-[0.875rem] text-ink-2">
        <SlidersHorizontal className="mr-1.5 inline size-4 align-[-0.15em] text-ink-3" aria-hidden />
        Simpler mode keeps some settings out of the way here: {what}. They still work, and nothing is lost.
      </p>
      <button type="button" onClick={() => setAdvancedShown(true)} aria-expanded={false}
        className="mt-1 inline-flex min-h-11 items-center gap-1 text-[0.875rem] font-semibold text-accent-text hover:underline">
        <ChevronRight className="size-4" aria-hidden /> Show advanced settings
      </button>
    </section>
  );
}

function AdvancedFooter() {
  return (
    <p className="border-t border-line pt-3">
      <button type="button" onClick={() => setAdvancedShown(false)} aria-expanded
        className="inline-flex min-h-11 items-center gap-1 text-[0.8125rem] font-semibold text-ink-2 hover:text-ink hover:underline">
        <ChevronDown className="size-4" aria-hidden /> Hide advanced settings
      </button>
    </p>
  );
}

/** What kind of school this is (SW-013): asked at setup, changeable here. */
export function SchoolProfileCard() {
  const { session } = useSession();
  const qc = useQueryClient();
  const q = useRows<Profile>(['school-profile'], PROFILE);
  const p = q.data?.[0];
  const [size, setSize] = React.useState<SchoolSize | null>(null);
  const [offers, setOffers] = React.useState<Offer[] | null>(null);
  const [simple, setSimple] = React.useState<boolean | null>(null);
  const [saved, setSaved] = React.useState(false);
  const curSize = size ?? p?.school_size ?? null;
  const curOffers = offers ?? p?.school_offers ?? [];
  const curSimple = simple ?? (p?.school_size ? p.simple_mode : curSize !== 'large');
  const save = useMutation({
    mutationFn: () => runAs(session, x => x(`select app.set_school_profile($1, $2::text[], $3)`, [curSize, curOffers, curSimple])),
    onSuccess: () => { setSaved(true); setSize(null); setOffers(null); setSimple(null); qc.invalidateQueries({ queryKey: ['db'] }); },
  });
  const dirty = size != null || offers != null || simple != null;
  return (
    <Card aria-labelledby="sp-h">
      <CardHeader title={<span id="sp-h">Your school</span>} subtitle="What kind of school you are decides what Swayvo shows first. Change it whenever you like." />
      {q.isPending && <div className="pt-3"><Skeleton className="h-24" /></div>}
      {q.isSuccess && (
        <div className="space-y-5 pt-4">
          <div>
            <p id="sp-size" className="mb-2 text-[0.875rem] font-semibold">Size</p>
            <Choice label="Size of your school" layout="stack" value={curSize}
              onChange={v => { setSize(v); if (simple == null) setSimple(v !== 'large'); setSaved(false); }}
              options={SIZES} />
          </div>
          <div>
            <p className="mb-2 text-[0.875rem] font-semibold">You also do <span className="font-normal text-ink-3">(optional)</span></p>
            <Choice label="You also do" multiple value={curOffers} onChange={v => { setOffers(v); setSaved(false); }} options={OFFERS} />
          </div>
          <label className="flex min-h-11 items-start gap-2.5 text-[0.9062rem]">
            <input type="checkbox" className="mt-0.5 size-5 shrink-0 accent-[var(--color-accent)]" checked={curSimple}
              onChange={e => { setSimple(e.target.checked); setSaved(false); }} />
            <span><span className="font-semibold">Simpler mode</span>
              <span className="block text-[0.8125rem] text-ink-3">
                Keeps advanced tools out of the way: other sites, billing runs and discount rules, automations, the Xero file,
                timetable sharing and legal holds. They still work and nothing is deleted; anyone in the office can show them
                with “Show advanced settings”. Safeguarding basics are always shown.
              </span></span>
          </label>
          <div className="flex flex-wrap items-center gap-3">
            <Button size="sm" variant="primary" disabled={!curSize || (!dirty && !!p?.school_size)} loading={save.isPending}
              onClick={() => save.mutate()}>Save</Button>
            {saved && !dirty && <StatusLine title="Saved" live />}
          </div>
          {save.error != null && <ErrorState error={save.error} />}
        </div>
      )}
    </Card>
  );
}

/** Settings, grouped, in plain words (SW-028). */
export const SETTINGS_MAP: { href: string; title: string; does: string; advanced?: boolean }[] = [
  { href: '/studio', title: 'Details', does: 'Your school’s name, contact details, waiting lists and consent wording.' },
  { href: '/studio#places', title: 'Places', does: 'Where classes happen, and the rooms in each place.' },
  { href: '/studio#terms', title: 'Terms', does: 'Term dates and breaks, so classes run on the right days.' },
  { href: '/studio#teaching', title: 'Teaching', does: 'Dance styles, levels, the skills you track and how registers work.' },
  { href: '/studio#money', title: 'Money', does: 'How families pay you, class packs and credit for missed classes.' },
  { href: '/safeguarding', title: 'Safeguarding', does: 'Your safeguarding lead, concerns and staff checks.' },
  { href: '/account', title: 'Brand', does: 'Your logo, colours and the look families see.' },
  { href: '/account#plan', title: 'Plan', does: 'Your Swayvo plan and what it includes.' },
  { href: '/account#people', title: 'People and access', does: 'Who can sign in, and what each person can do.' },
];

export function SettingsMap() {
  return (
    <Card aria-labelledby="sm-h">
      <CardHeader title={<span id="sm-h">All settings</span>} subtitle="Each section in one line" />
      <ul className="divide-y divide-line">
        {SETTINGS_MAP.map(s => (
          <li key={s.href}>
            <Link href={s.href} className="flex min-h-12 items-baseline gap-3 py-2.5 hover:bg-surface-2/60">
              <span className="w-32 shrink-0 font-semibold">{s.title}</span>
              <span className="min-w-0 flex-1 text-[0.875rem] text-ink-2">{s.does}</span>
              <ChevronRight className="size-4 shrink-0 self-center text-ink-3" aria-hidden />
            </Link>
          </li>
        ))}
      </ul>
    </Card>
  );
}
