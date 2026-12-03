/* Round 6, migration 0081: the term transition preview (SW-016), event
   readiness (SW-023) and the weekly family summary (SW-021). */
import { beforeAll, afterAll, describe, expect, it } from 'vitest';
import { asUser, asReader, closeDb, expectRejected, rebuild, uid, NS, USERS, STUDIO_ID, CLASS, FAMILY } from './helpers';
import * as C from '../src/lib/repos/classes';
import * as E from '../src/lib/repos/events';
import * as I from '../src/lib/repos/inbox';

type Run = (sql: string, params?: unknown[]) => Promise<any[]>;
const as = (svc: Run, user: string | null) => svc(`select set_config('request.jwt.claims', $1, true)`,
  [JSON.stringify(user ? { sub: user, role: 'authenticated' } : { role: 'anon' })]);
const KID = { clara: uid(NS.student, 2), nia: uid(NS.student, 3) };

beforeAll(rebuild, 60_000);
afterAll(closeDb);

async function currentTerm(svc: Run) {
  const [t] = await svc(`select t.id from term t where exists (select 1 from class c where c.term_id = t.id and c.deleted_at is null)
                          order by (select count(*) from class c where c.term_id = t.id) desc limit 1`);
  const cls = (await svc(`select id from class where term_id = $1 and deleted_at is null and studio_id = $2`, [t.id, STUDIO_ID])).map((c: any) => c.id);
  return { term: t.id as string, classes: cls as string[] };
}
async function nextTerm(svc: Run) {
  return (await svc(`insert into term (studio_id, name, starts_on, ends_on, status) values ($1, 'Spring', current_date + 60, current_date + 130, 'published') returning id`, [STUDIO_ID]))[0].id as string;
}

/* ═══════════════════════════ SW-016 · Term transition preview ═══════════════════════════ */
describe('term transition preview (SW-016)', () => {
  it('shows places, who would not fit, rooms and teachers booked twice, fee changes and unanswered re-enrolment', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const { term, classes } = await currentTerm(svc);
      const spring = await nextTerm(svc);
      // Junior Tap shrinks to fewer places than its students; a class already
      // in Spring takes Junior Tap's room and teacher at the same time.
      await svc(`update class set capacity = 5 where id = $1`, [CLASS.juniorTap]);
      const [jt] = await svc(`select * from class where id = $1`, [CLASS.juniorTap]);
      await svc(`insert into class (studio_id, term_id, location_id, room_id, teacher_id, name, day_of_week, start_time, duration_min, capacity, price_minor)
                 values ($1, $2, $3, $4, $5, 'Tap Taster', $6, $7, 45, 10, 0)`,
        [STUDIO_ID, spring, jt.location_id, jt.room_id, jt.teacher_id, jt.day_of_week, jt.start_time]);
      // A re-enrolment round into Spring with a reply still missing.
      const [{ id: round }] = await svc(`insert into reenrolment_round (studio_id, from_term_id, to_term_id, respond_by, status) values ($1, $2, $3, current_date + 10, 'open') returning id`, [STUDIO_ID, term, spring]);
      await svc(`insert into reenrolment_offer (studio_id, round_id, student_id, from_class_id, class_id) values ($1, $2, $3, $4, $4)`, [STUDIO_ID, round, KID.clara, CLASS.juniorTap]);

      const [{ p }] = await q(C.TERM_PREVIEW, [classes, spring, true]);
      const tap = p.classes.find((c: any) => c.id === CLASS.juniorTap);
      expect(tap.capacity).toBe(5);
      expect(tap.carried).toBe(5);
      expect(tap.not_fitted.length).toBe(jt.capacity > 0 ? (await svc(`select count(*)::int n from enrolment where class_id = $1 and status = 'active' and deleted_at is null`, [CLASS.juniorTap]))[0].n - 5 : 0);
      expect(p.room_clashes).toEqual(expect.arrayContaining([expect.objectContaining({ a: expect.any(String), b: expect.any(String) })]));
      expect(p.room_clashes.some((r: any) => [r.a, r.b].includes('Tap Taster') && [r.a, r.b].includes('Junior Tap'))).toBe(true);
      expect(p.teacher_clashes.some((r: any) => [r.a, r.b].includes('Tap Taster') && r.teacher === 'Marcus Bell')).toBe(true);
      // Children who do not fit lower their family's fees next term.
      expect(p.fees.length).toBeGreaterThan(0);
      expect(p.fees.every((f: any) => f.old_minor !== f.new_minor)).toBe(true);
      expect(p.unanswered).toEqual([expect.objectContaining({ child: 'Clara Wright', class: 'Junior Tap' })]);
      expect(p.kept.registers).toBeGreaterThan(0);
      expect(p.kept.enrolments).toBeGreaterThan(0);
    });
  });

  it('the preview changes nothing, and starting the term alters nothing that already happened', async () => {
    const snapshot = `select
        (select md5(string_agg(e.id::text || e.status || coalesce(e.ended_on::text, '') || e.class_id, ',' order by e.id)) from enrolment e join class c on c.id = e.class_id where c.term_id = $1) enrolments,
        (select md5(string_agg(a.id::text || a.status || a.session_id, ',' order by a.id)) from attendance_record a) registers,
        (select md5(string_agg(i.id::text || i.status || i.total_minor || i.paid_minor, ',' order by i.id)) from invoice i) invoices,
        (select md5(string_agg(c.id::text || c.name || c.term_id || c.capacity, ',' order by c.id)) from class c where c.term_id = $1) classes,
        (select md5(string_agg(s.id::text || s.starts_at || s.status, ',' order by s.id)) from class_session s join class c on c.id = s.class_id where c.term_id = $1) sessions,
        (select md5(string_agg(f.id::text || f.updated_at, ',' order by f.id)) from feedback_note f) feedback`;
    await asUser(USERS.owner, async (q, svc) => {
      const { term, classes } = await currentTerm(svc);
      const spring = await nextTerm(svc);
      const [before] = await svc(snapshot, [term]);
      await q(C.TERM_PREVIEW, [classes, spring, true]);
      expect((await svc(snapshot, [term]))[0]).toEqual(before);
      const [{ r }] = await q(C.COPY_CLASSES, [classes, spring, true]);
      expect(r.classes).toBeGreaterThan(0);
      expect((await svc(snapshot, [term]))[0]).toEqual(before);
    });
    // The preview also runs in a read-only transaction, like every read the app makes.
    await asReader(USERS.owner, async (q, svc) => {
      const { classes } = await currentTerm(svc);
      const [t] = await svc(`select id from term where studio_id = $1 order by starts_on desc limit 1`, [STUDIO_ID]);
      const [{ p }] = await q(C.TERM_PREVIEW, [classes, t.id, true]);
      expect(p.classes.length).toBe(classes.length);
    });
  });

  it('only the whole-school office can preview', async () => {
    for (const who of [USERS.teacherTap, USERS.guardianA, USERS.stranger]) {
      await asUser(who, async (q, svc) => {
        const { classes } = await currentTerm(svc);
        const spring = await nextTerm(svc);
        expect(await expectRejected(() => q(C.TERM_PREVIEW, [classes, spring, true]))).toMatch(/FORBIDDEN|office|administrator/i);
      });
    }
  });
});

/* ═══════════════════════════ SW-023 · Event readiness ═══════════════════════════ */
describe('event readiness (SW-023)', () => {
  async function show(svc: Run) {
    const [{ id: ev }] = await svc(`insert into studio_event (studio_id, kind, title, starts_at, cost_minor) values ($1, 'show', 'Summer Show', now() + interval '30 days', 1500) returning id`, [STUDIO_ID]);
    for (const k of [KID.clara, KID.nia]) await svc(`insert into event_participant (studio_id, event_id, student_id, status) values ($1, $2, $3, 'confirmed')`, [STUDIO_ID, ev, k]);
    const [{ id: item }] = await svc(`insert into costume_item (studio_id, event_id, name) values ($1, $2, 'Blue tutu') returning id`, [STUDIO_ID, ev]);
    for (const k of [KID.clara, KID.nia]) await svc(`insert into costume_order (item_id, student_id) values ($1, $2)`, [item, k]);
    const [{ id: reh }] = await svc(`insert into studio_event (studio_id, kind, title, starts_at, parent_event_id) values ($1, 'rehearsal', 'Dress rehearsal', now() - interval '2 days', $2) returning id`, [STUDIO_ID, ev]);
    return { ev: ev as string, item: item as string, reh: reh as string };
  }

  it('per dancer: consent, fee, costume, rehearsals and chaperone; ready once each is done', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const { ev, item, reh } = await show(svc);
      let rows = await q(E.EVENT_READINESS, [ev]);
      const clara = () => rows.find((r: any) => r.student_id === KID.clara);
      expect(clara()).toMatchObject({ ready: false, fee: 'unbilled', costume: 'missing', chaperone_ok: false, rehearsals_held: 1, rehearsals_attended: 0 });
      expect(clara().missing).toEqual(expect.arrayContaining(['fee', 'costume', 'chaperone']));

      for (const k of ['photography', 'video']) await q(`select app.set_consent($1, $2, true)`, [KID.clara, k]);
      await svc(`update costume_order set size = 'Age 7–8' where item_id = $1 and student_id = $2`, [item, KID.clara]);
      await svc(`insert into event_chaperone (studio_id, event_id, name, checked) values ($1, $2, 'Sarah Lee', true)`, [STUDIO_ID, ev]);
      await svc(`insert into rehearsal_attendance (rehearsal_id, student_id, status) values ($1, $2, 'present')`, [reh, KID.clara]);
      const [{ id: inv }] = await svc(`insert into invoice (studio_id, family_id, number, status, issued_on, due_on, subtotal_minor, total_minor, paid_minor)
          values ($1, $2, 'INV-SH1', 'paid', current_date, current_date, 1500, 1500, 1500) returning id`, [STUDIO_ID, FAMILY.a]);
      await svc(`insert into invoice_item (studio_id, invoice_id, student_id, event_id, kind, description, quantity, unit_minor) values ($1, $2, $3, $4, 'show_fee', 'Summer Show', 1, 1500)`,
        [STUDIO_ID, inv, KID.clara, ev]);
      await svc(`update invoice set status = 'paid', paid_minor = total_minor where id = $1`, [inv]);
      rows = await q(E.EVENT_READINESS, [ev]);
      expect(clara()).toMatchObject({ ready: true, fee: 'paid', costume: 'set', consent_ok: true, chaperone_ok: true, chaperone: 'Sarah Lee', rehearsals_attended: 1, missing: [] });
      // Nia still is not, and the filter shows only her.
      expect(rows.filter((r: any) => !r.ready).map((r: any) => r.student_id)).toEqual([KID.nia]);

      // A licence the school says is needed and not yet issued holds a dancer back.
      await svc(`insert into performer_licence (studio_id, event_id, student_id, needed) values ($1, $2, $3, 'needed')`, [STUDIO_ID, ev, KID.clara]);
      rows = await q(E.EVENT_READINESS, [ev]);
      expect(clara()).toMatchObject({ ready: false, licence: 'needed', missing: ['licence'] });
    });
  });

  it('a family sees only their own child’s checklist; other families and teachers see none', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const { ev: e2 } = await show(svc);
      const [other] = await svc(`select id from student where family_id = $1 limit 1`, [FAMILY.b]);
      await svc(`insert into event_participant (studio_id, event_id, student_id, status) values ($1, $2, $3, 'confirmed')`, [STUDIO_ID, e2, other.id]);
      expect((await q(E.EVENT_READINESS, [e2])).length).toBe(3);

      await as(svc, USERS.guardianA);
      await svc(`insert into event_chaperone (studio_id, event_id, name, checked) values ($1, $2, 'Sarah Lee', true)`, [STUDIO_ID, e2]);
      const mine = await q(E.EVENT_READINESS, [e2]);
      expect(mine.map((r: any) => r.student_id).sort()).toEqual([KID.clara, KID.nia].sort());
      // Whether a chaperone is arranged, never who.
      expect(mine.map((r: any) => r.chaperone)).toEqual(['Arranged', 'Arranged']);
      const all = await q(E.MY_EVENT_READINESS);
      expect(all.filter((r: any) => r.event_id === e2).map((r: any) => r.student_id).sort()).toEqual([KID.clara, KID.nia].sort());

      await as(svc, USERS.guardianB);
      const theirs = await q(E.EVENT_READINESS, [e2]);
      expect(theirs.map((r: any) => r.student_id)).toEqual([other.id]);
      expect((await q(E.MY_EVENT_READINESS)).map((r: any) => r.student_id)).not.toContain(KID.clara);

      for (const who of [USERS.teacherTap, USERS.stranger]) {
        await as(svc, who);
        expect(await q(E.EVENT_READINESS, [e2])).toHaveLength(0);
      }
    });
  });
});

/* ═══════════════════════════ SW-021 · Weekly family summary ═══════════════════════════ */
describe('weekly family summary (SW-021)', () => {
  it('a family chooses weekly; on their day at 5pm one email sums up the week across children', async () => {
    await asUser(USERS.guardianA, async (q, svc) => {
      await svc(`update user_account set email = 'hannah@example.test' where id = $1`, [USERS.guardianA]);
      // Thursday 3 December 2026, 17:30 in London: pick Thursday.
      const now = '2026-12-03T17:30:00Z';
      await q(I.SET_WEEKLY, [true, 4]);
      expect((await q(I.MY_QUIET))[0]).toMatchObject({ weekly_summary: true, weekly_summary_dow: 4 });
      expect(await expectRejected(() => q(I.SET_WEEKLY, [true, 9]))).toMatch(/choose a day/);

      expect((await svc(`select app.send_weekly_summaries($1, $2::timestamptz) n`, [STUDIO_ID, '2026-12-03T16:00:00Z']))[0].n).toBe(0); // before 5pm
      expect((await svc(`select app.send_weekly_summaries($1, $2::timestamptz) n`, [STUDIO_ID, '2026-12-02T17:30:00Z']))[0].n).toBe(0); // Wednesday
      expect((await svc(`select app.send_weekly_summaries($1, $2::timestamptz) n`, [STUDIO_ID, now]))[0].n).toBe(1);
      const [m] = await svc(`select subject, body, to_address from outbound_message where user_id = $1 order by created_at desc limit 1`, [USERS.guardianA]);
      expect(m.to_address).toBe('hannah@example.test');
      expect(m.subject).toMatch(/your week ahead$/);
      expect(m.body).toMatch(/Classes\n• Amir: /);
      expect(m.body).toMatch(/• Clara: /);
      expect(m.body).toMatch(/• Nia: /);
      expect(m.body).toMatch(/To do\n/);
      // Once a week only.
      expect((await svc(`select app.send_weekly_summaries($1, $2::timestamptz) n`, [STUDIO_ID, '2026-12-03T19:00:00Z']))[0].n).toBe(0);
      // Another family's children are not in it.
      const [other] = await svc(`select first_name from student where family_id = $1 limit 1`, [FAMILY.b]);
      expect(m.body).not.toMatch(new RegExp(`• ${other.first_name}: `));

      // The same lines in the app, for this family only.
      const lines = await q(I.MY_WEEK_SUMMARY);
      expect(lines.some((l: any) => l.section === 'Classes' && l.child === 'Clara')).toBe(true);
      await as(svc, USERS.guardianB);
      expect((await q(I.MY_WEEK_SUMMARY)).some((l: any) => ['Amir', 'Clara', 'Nia'].includes(l.child))).toBe(false);
      await as(svc, null);
      expect(await q(I.MY_WEEK_SUMMARY)).toHaveLength(0);
      expect(await expectRejected(() => q(`select app.send_weekly_summaries($1)`, [STUDIO_ID]))).toMatch(/permission denied/);
    });
  });

  it('tick_actions runs the weekly summary too, and is for the scheduler only', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      expect(typeof (await svc(`select app.tick_actions($1) n`, [STUDIO_ID]))[0].n).toBe('number');
      expect(await expectRejected(() => q(`select app.tick_actions($1)`, [STUDIO_ID]))).toMatch(/permission denied/);
    });
  });
});
