'use client';

import * as React from 'react';
import { useRows } from '@/lib/query';
import { useSession } from '@/lib/auth/session';

export type SchoolSize = 'small' | 'growing' | 'large';
export type Offer = 'exams' | 'shows' | 'competitions';
export type Profile = { school_size: SchoolSize | null; school_offers: Offer[]; simple_mode: boolean };

/** What /start and Settings ask (SW-013). */
export const SIZES: { value: SchoolSize; label: string; hint: string }[] = [
  { value: 'small', label: 'Small', hint: 'One teacher or a few classes, in one place' },
  { value: 'growing', label: 'Growing', hint: 'A few teachers and a full timetable' },
  { value: 'large', label: 'Large or more than one site', hint: 'Several sites, an office team, term billing runs' },
];
export const OFFERS: { value: Offer; label: string }[] = [
  { value: 'exams', label: 'Exams' }, { value: 'shows', label: 'Shows' }, { value: 'competitions', label: 'Competitions' },
];

export const PROFILE = `select school_size, school_offers, simple_mode from studio where deleted_at is null order by created_at limit 1`;

/* "Show advanced settings" is remembered per browser: it is how one person
   prefers to work, not a school setting. Simpler mode itself is the school's. */
const KEY = 'swayvo.advanced.v1';
const EVENT = 'swayvo-advanced';
const readRevealed = () => { try { return localStorage.getItem(KEY) === '1'; } catch { return false; } };
const subscribe = (fn: () => void) => { window.addEventListener(EVENT, fn); window.addEventListener('storage', fn); return () => { window.removeEventListener(EVENT, fn); window.removeEventListener('storage', fn); }; };
export function setAdvancedShown(on: boolean) {
  try { if (on) localStorage.setItem(KEY, '1'); else localStorage.removeItem(KEY); } catch { /* storage unavailable */ }
  window.dispatchEvent(new Event(EVENT));
}

/**
 * The school's profile and whether advanced tools are tucked away (SW-028).
 * Only the office's screens change: teachers, families and students see
 * what they always did. `hide` is true when simpler mode is on and this
 * person has not asked to see advanced settings.
 */
export function useSimpleMode() {
  const { session } = useSession();
  const office = session?.role === 'owner' || session?.role === 'admin';
  const q = useRows<Profile>(['school-profile'], PROFILE, [], { enabled: office && !session?.platform, staleTime: 60_000 });
  const revealed = React.useSyncExternalStore(subscribe, readRevealed, () => false);
  const p = q.data?.[0];
  const simple = office && !!p?.simple_mode;
  const offers = p?.school_offers ?? [];
  return {
    loaded: q.isSuccess, profile: p, simple, revealed,
    /** False while an office person's profile is still loading, so advanced tools do not flash up first. */
    settled: !office || !!session?.platform || q.isSuccess || q.isError,
    hide: simple && !revealed,
    /** Exams, shows or competitions: when simpler mode is on and the school does none, Events can wait. */
    offers: (o: Offer) => !simple || revealed || offers.includes(o),
  };
}

