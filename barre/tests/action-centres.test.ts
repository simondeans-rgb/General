/* Round 6: the owner's and the family's action centres (SW-011, SW-012),
   retention signals (SW-015) and trial follow-up (SW-025), migration 0080. */
import { beforeAll, afterAll, describe, expect, it } from 'vitest';
import { asUser, asReader, closeDb, expectRejected, rebuild, uid, NS, USERS, STUDIO_ID, CLASS, FAMILY } from './helpers';
import * as Q from '../src/lib/repos/dashboard';
import * as F from '../src/lib/repos/family';
import * as R from '../src/lib/repos/reports';

type Run = (sql: string, params?: unknown[]) => Promise<any[]>;
const as = (svc: Run, user: string | null) => svc(`select set_config('request.jwt.claims', $1, true)`,
  [JSON.stringify(user ? { sub: user, role: 'authenticated' } : { role: 'anon' })]);

const LOC = { greenwich: uid(NS.location, 1), blackheath: uid(NS.location, 2) };
const SENIOR_TAP = uid(NS.class, 6);            // Blackheath
const KID = { amir: uid(NS.student, 1), clara: uid(NS.student, 2), nia: uid(NS.student, 3) };

beforeAll(rebuild, 60_000);
afterAll(closeDb);

async function limitAdmin(svc: Run, loc: string) {
  const [m] = await svc(`select id from membership where user_id = $1 and studio_id = $2 and role = 'admin'`, [USERS.admin, STUDIO_ID]);
  await svc(`insert into membership_location (membership_id, location_id, studio_id) values ($1, $2, $3)`, [m.id, loc, STUDIO_ID]);
}

// A past session of a class, its register still open and the office told (0070).
async function escalatedRegister(svc: Run, cls: string, daysAgo = 2) {
  const [{ id }] = await svc(`insert into class_session (studio_id, class_id, starts_at, ends_at, status)
      values ($1, $2, now() - make_interval(days => $3), now() - make_interval(days => $3) + interval '45 minutes', 'scheduled') returning id`,
    [STUDIO_ID, cls, daysAgo]);
  await svc(`insert into register_reminder (session_id, studio_id, teacher_reminded_at, escalated_at) values ($1, $2, now() - interval '1 day', now())`, [id, STUDIO_ID]);
  return id as string;
}

/* ═══════════════════════════ SW-011 · Owner action centre ═══════════════════════════ */
describe('owner action centre (SW-011)', () => {
  it('overdue accounts: a count and a total, gone once paid', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const [before] = await q(Q.ATTENTION_OVERDUE);
      const [{ id: inv }] = await svc(`insert into invoice (studio_id, family_id, number, status, issued_on, due_on, subtotal_minor, total_minor, paid_minor)
          values ($1, $2, 'INV-T1', 'issued', current_date - 30, current_date - 3, 5000, 5000, 1000) returning id`, [STUDIO_ID, FAMILY.a]);
      const [after] = await q(Q.ATTENTION_OVERDUE);
      expect(after.invoices).toBe(before.invoices + 1);
      expect(Number(after.overdue_minor)).toBe(Number(before.overdue_minor) + 4000);
      expect(after.families).toBeGreaterThanOrEqual(1);
      await svc(`update invoice set status = 'paid', paid_minor = total_minor where id = $1`, [inv]);
      expect((await q(Q.ATTENTION_OVERDUE))[0]).toEqual(before);
    });
  });

  it('a location-limited administrator sees only their locations: registers, trials to decide, overdue accounts', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const here = await escalatedRegister(svc, CLASS.juniorTap);      // Greenwich
      const there = await escalatedRegister(svc, SENIOR_TAP);         // Blackheath
      const ids = (await q(Q.ATTENTION_REGISTERS)).map((r: any) => r.session_id);
      expect(ids).toEqual(expect.arrayContaining([here, there]));

      // Trial feedback waiting for a decision, at each location.
      const trial = async (cls: string) => (await svc(`insert into trial (studio_id, class_id, student_id, status) values ($1, $2, $3, 'attended') returning id`,
        [STUDIO_ID, cls, KID.nia]))[0].id;
      const tHere = await trial(CLASS.juniorTap), tThere = await trial(SENIOR_TAP);
      for (const t of [tHere, tThere]) await svc(`insert into trial_feedback (trial_id, studio_id, recommendation, comments, written_by_name) values ($1, $2, 'ready', 'Lovely', 'Marcus')`, [t, STUDIO_ID]);

      await limitAdmin(svc, LOC.greenwich);
      await as(svc, USERS.admin);
      const mine = (await q(Q.ATTENTION_REGISTERS)).map((r: any) => r.session_id);
      expect(mine).toContain(here);
      expect(mine).not.toContain(there);
      const decide = (await q(Q.ATTENTION_TRIAL_FEEDBACK)).map((r: any) => r.trial_id);
      expect(decide).toContain(tHere);
      expect(decide).not.toContain(tThere);
      // Overdue accounts read through row-level security: their families only.
      const [own] = await q(Q.ATTENTION_OVERDUE);
      await as(svc, USERS.owner);
      const [all] = await q(Q.ATTENTION_OVERDUE);
      expect(own.invoices).toBeLessThanOrEqual(all.invoices);
    });
  });

  it('teachers, families and strangers get nothing from the office’s Today functions', async () => {
    for (const who of [USERS.teacherTap, USERS.guardianA, USERS.stranger]) {
      await asReader(who, async q => {
        expect(await q(Q.ATTENTION_REGISTERS)).toHaveLength(0);
        expect(await q(Q.ATTENTION_TRIAL_FEEDBACK)).toHaveLength(0);
        expect(await q(Q.ATTENTION_TRIAL_FOLLOW_UP)).toHaveLength(0);
        expect(await q(Q.ATTENTION_RETENTION)).toHaveLength(0);
        expect(await q(`select * from app.retention_signals($1)`, [STUDIO_ID])).toHaveLength(0);
      });
    }
  });

  it('a register closed leaves Today', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const s = await escalatedRegister(svc, CLASS.juniorTap, 3);
      expect((await q(Q.ATTENTION_REGISTERS)).map((r: any) => r.session_id)).toContain(s);
      await svc(`update class_session set register_closed_at = now() where id = $1`, [s]);
      expect((await q(Q.ATTENTION_REGISTERS)).map((r: any) => r.session_id)).not.toContain(s);
    });
  });
});

/* ═══════════════════════════ SW-012 · Family action centre ═══════════════════════════ */
describe('family To do (SW-012)', () => {
  const keys = async (q: Run) => (await q(F.MY_ACTIONS)).map((a: any) => a.key as string);

  it('a payment says what it is for and which child, and clears when paid', async () => {
    await asUser(USERS.guardianA, async (q, svc) => {
      const [{ id: inv }] = await svc(`insert into invoice (studio_id, family_id, number, status, issued_on, due_on, subtotal_minor, total_minor, paid_minor)
          values ($1, $2, 'INV-X1', 'issued', current_date, current_date + 10, 3500, 3500, 0) returning id`, [STUDIO_ID, FAMILY.a]);
      await svc(`insert into invoice_item (studio_id, invoice_id, student_id, kind, description, quantity, unit_minor) values ($1, $2, $3, 'exam_fee', 'RAD Grade 3 Ballet', 1, 3500)`,
        [STUDIO_ID, inv, KID.nia]);
      const a = (await q(F.MY_ACTIONS)).find((r: any) => r.key === `pay-${inv}`);
      expect(a).toMatchObject({ kind: 'exam_fee', student_id: KID.nia, child: 'Nia', href: '/family/payments', urgent: false });
      expect(a.title).toBe('Pay £35.00 for Exam fee: RAD Grade 3 Ballet');
      expect(a.detail).toMatch(/^INV-X1 · due /);
      await svc(`update invoice set status = 'paid', paid_minor = total_minor where id = $1`, [inv]);
      expect(await keys(q)).not.toContain(`pay-${inv}`);
    });
  });

  it('split billing: a guardian sees only invoices addressed to them or the whole family', async () => {
    await asUser(USERS.guardianA, async (q, svc) => {
      const [ines] = await svc(`select id from guardian where family_id = $1 and full_name = 'Inês Wright'`, [FAMILY.a]);
      const [hannah] = await svc(`select id from guardian where user_id = $1 and family_id = $2`, [USERS.guardianA, FAMILY.a]);
      const mk = async (n: string, to: string | null) => (await svc(`insert into invoice (studio_id, family_id, number, status, issued_on, due_on, subtotal_minor, total_minor, paid_minor, billed_guardian_id)
          values ($1, $2, $3, 'issued', current_date, current_date + 5, 2000, 2000, 0, $4) returning id`, [STUDIO_ID, FAMILY.a, n, to]))[0].id;
      const theirs = await mk('INV-S1', ines.id), mine = await mk('INV-S2', hannah.id), shared = await mk('INV-S3', null);
      const k = await keys(q);
      expect(k).toContain(`pay-${mine}`);
      expect(k).toContain(`pay-${shared}`);
      expect(k).not.toContain(`pay-${theirs}`);
      // A guardian the office has kept away from payments sees none.
      await svc(`insert into guardian_access (guardian_id, studio_id, see_payments) values ($1, $2, false)`, [hannah.id, STUDIO_ID]);
      expect((await keys(q)).filter(x => x.startsWith('pay-'))).toHaveLength(0);
    });
  });

  it('consent to give clears once answered; invitations clear once replied to', async () => {
    await asUser(USERS.guardianA, async (q, svc) => {
      expect(await keys(q)).toContain(`consent-${KID.clara}`);
      const c = (await q(F.MY_ACTIONS)).find((r: any) => r.key === `consent-${KID.clara}`);
      expect(c).toMatchObject({ child: 'Clara', href: `/family/children#child-${KID.clara}` });
      for (const k of ['video', 'social_media']) await q(`select app.set_consent($1, $2, true)`, [KID.clara, k]);
      expect(await keys(q)).not.toContain(`consent-${KID.clara}`);

      const [{ id: ev }] = await svc(`insert into studio_event (studio_id, kind, title, starts_at, entries_close_on) values ($1, 'competition', 'Spring Festival', now() + interval '20 days', current_date + 7) returning id`, [STUDIO_ID]);
      const [{ id: p }] = await svc(`insert into event_participant (studio_id, event_id, student_id, status) values ($1, $2, $3, 'invited') returning id`, [STUDIO_ID, ev, KID.nia]);
      const inv = (await q(F.MY_ACTIONS)).find((r: any) => r.key === `invite-${p}`);
      expect(inv).toMatchObject({ kind: 'invitation', child: 'Nia', activity: 'Spring Festival', href: '/family/events' });
      expect(inv.detail).toMatch(/reply by/);
      await q(`select app.answer_invitation($1, true)`, [p]);
      expect(await keys(q)).not.toContain(`invite-${p}`);
    });
  });

  it('costume sizes, re-enrolment, make-ups and missing emergency contacts, each with the child and where to do it', async () => {
    await asUser(USERS.guardianA, async (q, svc) => {
      const [{ id: ev }] = await svc(`insert into studio_event (studio_id, kind, title, starts_at) values ($1, 'show', 'Summer Show', now() + interval '30 days') returning id`, [STUDIO_ID]);
      const [{ id: item }] = await svc(`insert into costume_item (studio_id, event_id, name) values ($1, $2, 'Blue tutu') returning id`, [STUDIO_ID, ev]);
      await svc(`insert into costume_order (item_id, student_id) values ($1, $2)`, [item, KID.clara]);
      expect(await keys(q)).toContain(`costume-${item}-${KID.clara}`);
      await svc(`update costume_order set size = 'Age 7–8' where item_id = $1`, [item]);
      expect(await keys(q)).not.toContain(`costume-${item}-${KID.clara}`);

      const terms = await svc(`select id from term order by starts_on`);
      const [{ id: round }] = await svc(`insert into reenrolment_round (studio_id, from_term_id, to_term_id, respond_by, status, opened_at) values ($1, $2, $3, current_date + 5, 'open', now()) returning id`,
        [STUDIO_ID, terms[0].id, terms[1].id]);
      const [{ id: offer }] = await svc(`insert into reenrolment_offer (studio_id, round_id, student_id, from_class_id, class_id) values ($1, $2, $3, $4, $4) returning id`,
        [STUDIO_ID, round, KID.clara, CLASS.juniorTap]);
      const re = (await q(F.MY_ACTIONS)).find((r: any) => r.key === `reenrol-${offer}`);
      expect(re).toMatchObject({ kind: 'reenrolment', child: 'Clara', activity: 'Junior Tap', href: '/family#reenrol-h' });
      await q(`select app.answer_reenrolment($1, true)`, [offer]);
      expect(await keys(q)).not.toContain(`reenrol-${offer}`);

      const [{ id: sess }] = await svc(`select id from class_session where class_id = $1 order by starts_at limit 1`, [CLASS.juniorTap]);
      const [{ id: mo }] = await svc(`insert into makeup_offer (studio_id, student_id, from_session_id, reason, expires_on) values ($1, $2, $3, 'cancelled', current_date + 10) returning id`,
        [STUDIO_ID, KID.clara, sess]);
      expect((await q(F.MY_ACTIONS)).find((r: any) => r.key === `makeup-${mo}`)).toMatchObject({ kind: 'makeup', child: 'Clara', activity: 'Junior Tap' });
      await svc(`update makeup_offer set status = 'declined' where id = $1`, [mo]);
      expect(await keys(q)).not.toContain(`makeup-${mo}`);

      await svc(`update emergency_contact set deleted_at = now() where student_id = $1`, [KID.nia]);
      expect((await q(F.MY_ACTIONS)).find((r: any) => r.key === `contact-${KID.nia}`)).toMatchObject({ kind: 'form', urgent: true, child: 'Nia' });
    });
  });

  it('another family, staff and strangers see none of the Wrights’ actions', async () => {
    const wright = await asReader(USERS.guardianA, async q => (await q(F.MY_ACTIONS)).map((a: any) => a.student_id));
    expect(wright.length).toBeGreaterThan(0);
    for (const who of [USERS.guardianB, USERS.teacherTap, USERS.owner, USERS.stranger, null]) {
      await asReader(who, async q => {
        const rows = await q(F.MY_ACTIONS);
        for (const kid of Object.values(KID)) expect(rows.map((a: any) => a.student_id)).not.toContain(kid);
      });
    }
    // The per-user builder is not callable directly.
    await asReader(USERS.guardianB, async q => {
      expect(await expectRejected(() => q(`select * from app.family_actions_for($1)`, [USERS.guardianA]))).toMatch(/permission denied/);
    });
  });
});

/* ═══════════════════════════ SW-015 · Retention signals ═══════════════════════════ */
describe('retention signals (SW-015)', () => {
  // Marks for one child in one class: oldest first, true = came.
  async function marks(svc: Run, cls: string, kid: string, pattern: boolean[]) {
    const n = pattern.length;
    for (let i = 0; i < n; i++) {
      const at = `date_trunc('hour', now()) - make_interval(days => $3)`;
      await svc(`insert into class_session (studio_id, class_id, starts_at, ends_at, status)
          values ($1, $2, ${at}, ${at} + interval '45 minutes', 'scheduled') on conflict do nothing`, [STUDIO_ID, cls, (n - i) * 7 - 3]);
      const [{ id }] = await svc(`select id from class_session where class_id = $1 and starts_at = ${at.replace('$3', '$2')}`, [cls, (n - i) * 7 - 3]);
      await svc(`insert into attendance_record (studio_id, session_id, student_id, status) values ($1, $2, $3, $4)`,
        [STUDIO_ID, id, kid, pattern[i] ? 'present' : 'absent']);
    }
  }
  // A child in a class with no marks yet, so the pattern is exactly ours.
  async function freshChild(svc: Run, cls: string) {
    const [{ id }] = await svc(`insert into student (studio_id, family_id, first_name, last_name, date_of_birth) values ($1, $2, 'Test', 'Dancer', '2016-05-01') returning id`, [STUDIO_ID, FAMILY.b]);
    await svc(`insert into enrolment (studio_id, class_id, student_id, status) values ($1, $2, $3, 'active')`, [STUDIO_ID, cls, id]);
    return id as string;
  }

  it('attendance that fell is shown with its reason in words; steady attendance is not', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const fell = await freshChild(svc, CLASS.juniorTap);
      await marks(svc, CLASS.juniorTap, fell, [true, true, true, true, false, true, false, false]);
      const steady = await freshChild(svc, CLASS.juniorTap);
      await marks(svc, CLASS.juniorTap, steady, [true, true, false, true, true, true, false, true]);
      const rows = await q(`select * from app.retention_signals($1) where signal = 'attendance'`, [STUDIO_ID]);
      const f = rows.find((r: any) => r.student_id === fell);
      expect(f.reason).toBe('Missed 3 of the last 4 Junior Tap classes, after coming to 80% before');
      expect(f.open).toBe(true);
      expect(rows.find((r: any) => r.student_id === steady)).toBeUndefined();
      // Three in a row (the old Today rule) still counts, whatever came before.
      const gone = await freshChild(svc, CLASS.juniorTap);
      await marks(svc, CLASS.juniorTap, gone, [false, true, false, false, false]);
      const g = (await q(`select * from app.retention_signals($1) where signal = 'attendance'`, [STUDIO_ID])).find((r: any) => r.student_id === gone);
      expect(g.reason).toBe('Missed the last 3 Junior Tap classes in a row');
      // It is on Today until someone follows up.
      expect((await q(Q.ATTENTION_RETENTION)).map((r: any) => r.student_id)).toContain(fell);
    });
  });

  it('the office records a follow-up with who and when; the signal is no longer open', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const kid = await freshChild(svc, CLASS.juniorTap);
      await marks(svc, CLASS.juniorTap, kid, [true, true, true, false, false, false]);
      await as(svc, USERS.admin);
      await q(R.RECORD_FOLLOW_UP, [kid, 'attendance', 'called', 'Mum says a broken wrist, back after half term']);
      const [r] = await q(`select * from app.retention_signals($1) where student_id = $2 and signal = 'attendance'`, [STUDIO_ID, kid]);
      expect(r).toMatchObject({ open: false, follow_up: 'called', follow_up_by: 'Nadia Okafor', follow_up_note: 'Mum says a broken wrist, back after half term' });
      expect(r.follow_up_at).toBeTruthy();
      expect((await q(Q.ATTENTION_RETENTION)).map((x: any) => x.student_id)).not.toContain(kid);
      expect(await expectRejected(() => q(R.RECORD_FOLLOW_UP, [kid, 'attendance', 'shouted', null]))).toMatch(/say what was done/);
      // A teacher or a family cannot record one.
      for (const who of [USERS.teacherTap, USERS.guardianB]) {
        await as(svc, who);
        expect(await expectRejected(() => q(R.RECORD_FOLLOW_UP, [kid, 'attendance', 'called', null]))).toMatch(/FORBIDDEN/);
      }
    });
  });

  it('not re-enrolled and an overdue balance are signals too; a limited administrator sees only their locations', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const terms = await svc(`select id from term order by starts_on`);
      const [{ id: round }] = await svc(`insert into reenrolment_round (studio_id, from_term_id, to_term_id, respond_by, status, opened_at) values ($1, $2, $3, current_date + 2, 'open', now()) returning id`,
        [STUDIO_ID, terms[0].id, terms[1].id]);
      await svc(`insert into reenrolment_offer (studio_id, round_id, student_id, from_class_id, class_id) values ($1, $2, $3, $4, $4)`, [STUDIO_ID, round, KID.amir, SENIOR_TAP]);
      await svc(`insert into reenrolment_offer (studio_id, round_id, student_id, from_class_id, class_id, status) values ($1, $2, $3, $4, $4, 'declined')`, [STUDIO_ID, round, KID.clara, CLASS.juniorTap]);
      const rows = await q(`select * from app.retention_signals($1) where signal = 'not_reenrolled'`, [STUDIO_ID]);
      expect(rows.find((r: any) => r.student_id === KID.amir).reason).toMatch(/^Has not answered re-enrolment for .+ \(reply by /);
      expect(rows.find((r: any) => r.student_id === KID.clara).reason).toMatch(/^Said no to /);

      await svc(`insert into invoice (studio_id, family_id, number, status, issued_on, due_on, subtotal_minor, total_minor, paid_minor)
          values ($1, $2, 'INV-R1', 'issued', current_date - 30, current_date - 9, 6000, 6000, 0)`, [STUDIO_ID, FAMILY.a]);
      const owed = (await q(`select * from app.retention_signals($1) where signal = 'overdue' and family_id = $2`, [STUDIO_ID, FAMILY.a]));
      expect(owed.length).toBeGreaterThan(0);
      expect(owed[0].reason).toMatch(/^The family has £\d+\.\d\d overdue, since /);
      // One follow-up covers the family's overdue signal for every child.
      await q(R.RECORD_FOLLOW_UP, [KID.nia, 'overdue', 'emailed', null]);
      expect((await q(`select * from app.retention_signals($1) where signal = 'overdue' and family_id = $2 and open`, [STUDIO_ID, FAMILY.a]))).toHaveLength(0);

      // Limited to Greenwich: Amir (Senior Tap, Blackheath) is out of sight; a Greenwich child is not.
      await limitAdmin(svc, LOC.greenwich);
      await as(svc, USERS.admin);
      const seen = await q(`select * from app.retention_signals($1) where signal = 'not_reenrolled'`, [STUDIO_ID]);
      expect(seen.map((r: any) => r.student_id)).toContain(KID.clara);
      expect(seen.map((r: any) => r.student_id)).not.toContain(KID.amir);
      const bh = await svc(`select e.student_id from enrolment e join class c on c.id = e.class_id where c.location_id = $1 and e.status = 'active'
          and e.student_id not in (select e2.student_id from enrolment e2 join class c2 on c2.id = e2.class_id where c2.location_id = $2 and e2.status = 'active') limit 1`,
        [LOC.blackheath, LOC.greenwich]);
      expect(await expectRejected(() => q(R.RECORD_FOLLOW_UP, [bh[0].student_id, 'attendance', 'called', null]))).toMatch(/FORBIDDEN/);
    });
  });
});

/* ═══════════════════════════ SW-025 · Trial follow-up ═══════════════════════════ */
describe('trial follow-up (SW-025)', () => {
  async function attendedTrial(svc: Run, daysAgo: number) {
    const [{ id: eq }] = await svc(`insert into enquiry (studio_id, stage, contact_name, child_name) values ($1, 'trial_attended', 'Sam Parent', 'Robin') returning id`, [STUDIO_ID]);
    const [{ id }] = await svc(`insert into trial (studio_id, class_id, enquiry_id, status, attended_at) values ($1, $2, $3, 'attended', now() - make_interval(days => $4)) returning id`,
      [STUDIO_ID, CLASS.juniorTap, eq, daysAgo]);
    return { trial: id as string, enquiry: eq as string };
  }

  it('after the school’s number of days the office is reminded once, and it is on Today until decided', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const early = await attendedTrial(svc, 1);
      const due = await attendedTrial(svc, 4);
      const list = await q(Q.ATTENTION_TRIAL_FOLLOW_UP);
      expect(list.map((t: any) => t.trial_id)).toContain(due.trial);
      expect(list.map((t: any) => t.trial_id)).not.toContain(early.trial);
      expect(list.find((t: any) => t.trial_id === due.trial)).toMatchObject({ child: 'Robin', class_name: 'Junior Tap', days: 4, enquiry_id: due.enquiry });

      expect((await svc(`select app.tick_actions($1) n`, [STUDIO_ID]))[0].n).toBeGreaterThanOrEqual(1);
      const told = await svc(`select title, href from notification where kind = 'trial_follow_up' and title like '%Robin%'`);
      expect(told.length).toBeGreaterThan(0);
      expect(told[0].href).toBe(`/enrolment?enquiry=${due.enquiry}`);
      const n = told.length;
      await svc(`select app.tick_actions($1)`, [STUDIO_ID]);
      expect((await svc(`select count(*)::int n from notification where kind = 'trial_follow_up' and title like '%Robin%'`))[0].n).toBe(n);

      // A longer wait: the 4-day trial is not due yet.
      await q(`select app.set_trial_follow_up_days($1, 7)`, [STUDIO_ID]);
      expect((await q(Q.ATTENTION_TRIAL_FOLLOW_UP)).map((t: any) => t.trial_id)).not.toContain(due.trial);
      await q(`select app.set_trial_follow_up_days($1, 3)`, [STUDIO_ID]);
      // Closed, it leaves.
      await svc(`update enquiry set stage = 'closed_lost' where id = $1`, [due.enquiry]);
      expect((await q(Q.ATTENTION_TRIAL_FOLLOW_UP)).map((t: any) => t.trial_id)).not.toContain(due.trial);
      await as(svc, USERS.teacherTap);
      expect(await expectRejected(() => q(`select app.set_trial_follow_up_days($1, 5)`, [STUDIO_ID]))).toMatch(/FORBIDDEN|office/i);
    });
  });
});
