'use client';

import * as React from 'react';
import { uid, NS } from '@/lib/db/seed/ids';
import { HOSTED } from '@/lib/db/mode';
import { HostedSessionProvider } from './hosted-session';

/**
 * Who is using the app.
 *
 * Demo build: the identity is chosen from a list of seeded people rather than
 * proven with a password — there is no server to prove it to. What is NOT
 * simulated is what that identity may see: every query still runs through row
 * level security as that user, so the parent genuinely cannot read another
 * family's records.
 *
 * Hosted build (NEXT_PUBLIC_DATA_MODE=hosted): people sign in with Supabase
 * Auth (hosted-session.tsx), and the server maps the verified sign-in to the
 * Swayvo account (/api/me). The session has the same shape either way; the
 * rest of the app only ever reads `session`.
 */
export type Role = 'owner' | 'admin' | 'teacher' | 'guardian' | 'student' | 'platform';

export type Persona = {
  userId: string;
  name: string;
  role: Role;
  title: string;
  blurb: string;
};

/** Grouped for the sign-in page and the switcher: the operator first. */
export const PERSONA_GROUPS = () => [
  { title: 'You, running Swayvo', blurb: 'The platform console: every school, its plan, status and owner.',
    people: PERSONAS.filter(p => p.role === 'platform') },
  { title: 'Northstar Dance Academy', blurb: 'A school using Swayvo, seen by each of its people.',
    people: PERSONAS.filter(p => p.role !== 'platform') },
];

export const PERSONAS: Persona[] = [
  { userId: uid(NS.user, 1), name: 'Freya Lindqvist', role: 'owner', title: 'Studio owner',
    blurb: 'Runs Northstar. Sees everything: people, money, the whole timetable.' },
  { userId: uid(NS.user, 5), name: 'Nadia Okafor', role: 'admin', title: 'Administrator',
    blurb: 'Day-to-day operations. Everything except studio-level settings.' },
  { userId: uid(NS.user, 2), name: 'Marcus Bell', role: 'teacher', title: 'Teacher',
    blurb: 'Teaches the two tap classes. Sees only his own students — and no billing.' },
  { userId: uid(NS.user, 11), name: 'Hannah Wright', role: 'guardian', title: 'Parent',
    blurb: 'Three children at the studio. Sees her family and nobody else’s.' },
  { userId: uid(NS.user, 40), name: 'Amir Wright', role: 'student', title: 'Student',
    blurb: 'Fifteen, and old enough for his own login — which his mum approved.' },
  { userId: uid(NS.user, 190), name: 'Jordan Ellis', role: 'platform', title: 'Swayvo platform admin',
    blurb: 'Runs Swayvo itself: every school’s account, plan and owner — but no child’s records.' },
];

/** Swayvo support looking at one school, read-only, under its owner's grant. */
export type SupportView = { studioId: string; studioName: string; until: string };

type Stored = { userId: string; role: Role; name: string; support?: SupportView; studio?: string };

/**
 * `session.role` is the role the app should behave as. For Swayvo staff
 * viewing a school that is 'admin' — so every office screen works as it
 * would for the school — while `platform` stays true and the database keeps
 * the view read-only (migration 0019).
 */
export type Session = { userId: string; role: Role; name: string; platform: boolean; support?: SupportView; studio?: string } | null;

/** Hosted mode only: real sign-in. Methods that can fail return the sentence to show, or null. */
export type HostedAuthCtx = {
  /** Signed in with Supabase, but no Swayvo account is linked to that email. */
  unlinked: boolean;
  /** The address this person signs in with. */
  email: string | null;
  /** Whether they have set a password here (otherwise they sign in by email link or code). */
  passwordSet: boolean;
  /** This device was marked shared at sign-in (signs out on close and after 30 minutes). */
  shared: boolean;
  /** How long without activity before this device signs out, or null for no limit. */
  idleLimitMs: number | null;
  signInWithPassword: (email: string, password: string, opts?: { shared?: boolean }) => Promise<string | null>;
  /** `next`: where the emailed link should end up (an invitation, say). */
  sendMagicLink: (email: string, opts?: { shared?: boolean; next?: string | null }) => Promise<string | null>;
  /** The code printed in the sign-in email, typed instead of opening the link. */
  verifyEmailCode: (email: string, code: string, opts?: { shared?: boolean }) => Promise<string | null>;
  sendPasswordReset: (email: string) => Promise<string | null>;
  /** Set or change the password. `needsCode`: Supabase emailed a code to type first (secure password change). */
  updatePassword: (password: string, opts?: { nonce?: string; signOutOthers?: boolean }) => Promise<{ error: string | null; needsCode?: boolean }>;
  sendReauthCode: () => Promise<string | null>;
  /** Ends every sign-in, on every device, this one too. False if the others could not be reached. */
  signOutEverywhere: () => Promise<boolean>;
  /** Ask the server again who this person is (after accepting an invitation). */
  refresh: () => Promise<void>;
};

export type Ctx = {
  session: Session;
  signIn: (p: { userId: string; role: Role; name: string }) => void;
  /** False when it was refused (register marks still waiting to send). */
  signOut: () => boolean;
  enterSupport: (v: SupportView) => void;
  exitSupport: () => void;
  /** People in several schools choose which one they are looking at (R-031). */
  chooseSchool: (studioId: string, role?: Role) => void;
  loaded: boolean;
  hosted?: HostedAuthCtx;
};

export const SessionContext = React.createContext<Ctx | null>(null);

/** Register marks still on this device (lib/offline, UR-04). Signing out or
 *  switching person would strand them, so both wait until they are sent. */
function registerWritesWaiting(): boolean {
  try {
    const raw = JSON.parse(localStorage.getItem('barre.pending-marks.v1') ?? 'null');
    if (Array.isArray(raw)) return raw.length > 0;
    return !!raw && ['marks', 'reasons', 'closes'].some(k => Array.isArray(raw[k]) && raw[k].length > 0);
  } catch { return false; }
}
export function blockedByRegister(): boolean {
  if (!registerWritesWaiting()) return false;
  window.dispatchEvent(new Event('barre:signout-blocked'));
  return true;
}
const KEY = `barre.session.v1${process.env.NEXT_PUBLIC_SITE_KEY ? '.' + process.env.NEXT_PUBLIC_SITE_KEY : ''}`;

export function SessionProvider({ children }: { children: React.ReactNode }) {
  return HOSTED ? <HostedSessionProvider>{children}</HostedSessionProvider> : <DemoSessionProvider>{children}</DemoSessionProvider>;
}

function DemoSessionProvider({ children }: { children: React.ReactNode }) {
  const [stored, setStored] = React.useState<Stored | null>(null);
  const [loaded, setLoaded] = React.useState(false);

  React.useEffect(() => {
    try {
      const raw = localStorage.getItem(KEY);
      if (raw) setStored(JSON.parse(raw) as Stored);
    } catch { /* private mode — the app still works, it just will not remember */ }
    setLoaded(true);
  }, []);

  const save = (next: Stored | null) => {
    setStored(next);
    try { next ? localStorage.setItem(KEY, JSON.stringify(next)) : localStorage.removeItem(KEY); } catch {}
  };

  const value = React.useMemo<Ctx>(() => {
    const live = stored?.support && new Date(stored.support.until) > new Date() ? stored.support : undefined;
    const session: Session = stored ? {
      userId: stored.userId, name: stored.name,
      platform: stored.role === 'platform',
      role: stored.role === 'platform' && live ? 'admin' : stored.role,
      support: stored.role === 'platform' ? live : undefined,
      studio: stored.role === 'platform' ? undefined : stored.studio,
    } : null;
    return {
      session,
      loaded,
      signIn: p => { if (stored && stored.userId !== p.userId && blockedByRegister()) return; save({ userId: p.userId, role: p.role, name: p.name }); },
      signOut: () => { if (blockedByRegister()) return false; save(null); return true; },
      enterSupport: v => stored && save({ ...stored, support: v }),
      exitSupport: () => stored && save({ ...stored, support: undefined }),
      chooseSchool: (studio, role) => stored && save({ ...stored, studio, role: role ?? stored.role }),
    };
  }, [stored, loaded]);

  return <SessionContext.Provider value={value}>{children}</SessionContext.Provider>;
}

export function useSession(): Ctx {
  const ctx = React.useContext(SessionContext);
  if (!ctx) throw new Error('useSession must be used inside SessionProvider');
  return ctx;
}

/** Roles that may reach each area. Navigation and route guards share this. */
export const CAN: Record<string, Role[]> = {
  dashboard:  ['owner', 'admin'],
  schedule:   ['owner', 'admin'],
  people:     ['owner', 'admin'],
  classes:    ['owner', 'admin'],
  enrolment:  ['owner', 'admin'],
  settings:   ['owner'],
  teach:      ['owner', 'admin', 'teacher'],
  family:     ['guardian'],
  learn:      ['student'],
};

export const allows = (area: keyof typeof CAN, role: Role | undefined) =>
  !!role && (CAN[area] ?? []).includes(role);
