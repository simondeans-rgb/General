/**
 * Saves that hosted mode sends as one call (0089), because there each
 * statement is its own transaction: the class form, the first timetable, a
 * new child with their consent, and one message to many families. Each must
 * land whole or not at all, and still obey row level security.
 */
import { beforeAll, afterAll, describe, expect, it } from 'vitest';
import { asUser, closeDb, expectRejected, rebuild, USERS, FAMILY } from './helpers';
import * as C from '../src/lib/repos/classes';
import * as S from '../src/lib/repos/setup';
import * as P from '../src/lib/repos/people';
import { SEND_DIRECT_MANY } from '../src/lib/repos/inbox';

beforeAll(async () => { await rebuild(); }, 120_000);
afterAll(async () => { await closeDb(); });

const fields = (style: string, location: string, over: Record<number, unknown> = {}) => {
  const a: unknown[] = [style, null, location, null, null, 'Grade 4 Ballet', 2, '17:30', 60, 12, 9, 12,
    5400, true, true, 'public', 'term', null, null, '', 'A first look', false];
  for (const [i, v] of Object.entries(over)) a[Number(i)] = v;
  return JSON.stringify(a);
};
const refs = async (svc: any) => {
  const [term] = await svc(`select id from term where deleted_at is null and status <> 'archived'
                             and ends_on > current_date order by starts_on limit 1`);
  const [style] = await svc(`select id from dance_style where deleted_at is null limit 1`);
  const [loc] = await svc(`select id from location where deleted_at is null limit 1`);
  return { term: term.id as string, style: style.id as string, location: loc.id as string };
};

describe('app.save_class', () => {
  it('creates a class with its extras and sessions in one call', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const r = await refs(svc);
      const [row] = await q(C.SAVE_CLASS, [null, r.term, fields(r.style, r.location), 'Grade 3 first', 'Pink tights', false]);
      expect(row.id).toBeTruthy();
      expect(row.made).toBeGreaterThan(0);
      const [saved] = await q(`select name, description, level_note, what_to_bring, start_time::text, pricing::text
                                 from class where id = $1`, [row.id]);
      expect(saved).toEqual({ name: 'Grade 4 Ballet', description: 'A first look', level_note: 'Grade 3 first',
                              what_to_bring: 'Pink tights', start_time: '17:30:00', pricing: 'term' });
      const [n] = await q(`select count(*)::int n from class_session where class_id = $1`, [row.id]);
      expect(n.n).toBe(row.made);
    });
  });

  it('updates, and rebuilds the timetable only when asked', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const r = await refs(svc);
      const [made] = await q(C.SAVE_CLASS, [null, r.term, fields(r.style, r.location), '', '', false]);
      const [up] = await q(C.SAVE_CLASS, [made.id, r.term, fields(r.style, r.location, { 5: 'Grade 4 Ballet (B)' }), '', 'Shoes', false]);
      expect(up).toMatchObject({ id: made.id, made: null, net: null });
      const [moved] = await q(C.SAVE_CLASS, [made.id, r.term, fields(r.style, r.location, { 5: 'Grade 4 Ballet (B)', 7: '18:00' }), '', '', true]);
      expect(moved.net).not.toBeNull();
      const [c] = await q(`select name, what_to_bring, start_time::text from class where id = $1`, [made.id]);
      expect(c).toEqual({ name: 'Grade 4 Ballet (B)', what_to_bring: null, start_time: '18:00:00' });
    });
  });

  it('a teacher or a parent gets nothing back and nothing is made', async () => {
    for (const who of [USERS.teacherTap, USERS.guardianA]) {
      await asUser(who, async (q, svc) => {
        const r = await refs(svc);
        const before = (await svc(`select count(*)::int n from class`))[0].n;
        let rows: any[] = [];
        try { rows = await q(C.SAVE_CLASS, [null, r.term, fields(r.style, r.location), '', '', false]); }
        catch (e) { expect(String(e)).toMatch(/row-level security|permission|FORBIDDEN/); }
        expect(rows).toEqual([]);
        expect((await svc(`select count(*)::int n from class`))[0].n).toBe(before);
      });
    }
  });

  it('refuses a short list of fields', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const r = await refs(svc);
      const msg = await expectRejected(() => q(C.SAVE_CLASS, [null, r.term, '[1,2]', '', '', false]));
      expect(msg).toMatch(/^INVALID:/);
    });
  });
});

describe('app.create_first_timetable', () => {
  it('adds the place, term, style and classes together', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const before = (await svc(`select (select count(*) from location)::int l, (select count(*) from term)::int t`))[0];
      const [r] = await q(S.CREATE_FIRST_TIMETABLE, [JSON.stringify({
        place: 'Church hall', term: { name: 'Spring 2027', from: '2027-01-04', to: '2027-03-26' }, style: 'Jazz',
        classes: [{ name: 'Jazz Juniors', day: 3, start: '16:30', minutes: 45, places: 14, price_minor: 6000 },
                  { name: 'Jazz Seniors', day: 3, start: '17:30', minutes: 60, places: 14, price_minor: 7000 }],
      })]);
      expect(r.classes).toBe(2);
      expect(r.sessions).toBeGreaterThan(10);
      const after = (await svc(`select (select count(*) from location)::int l, (select count(*) from term)::int t`))[0];
      expect(after).toEqual({ l: before.l + 1, t: before.t + 1 });
      const made = await q(`select c.name, ds.name as style, l.name as place from class c join dance_style ds on ds.id = c.dance_style_id
                              join location l on l.id = c.location_id where c.name in ('Jazz Juniors', 'Jazz Seniors') order by 1`);
      expect(made).toEqual([{ name: 'Jazz Juniors', style: 'Jazz', place: 'Church hall' },
                            { name: 'Jazz Seniors', style: 'Jazz', place: 'Church hall' }]);
    });
  });

  it('a class that cannot be made undoes the whole save', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const before = (await svc(`select count(*)::int n from location`))[0].n;
      const msg = await expectRejected(() => q(S.CREATE_FIRST_TIMETABLE, [JSON.stringify({
        place: 'Scout hut', term: { name: 'Summer 2027', from: '2027-04-19', to: '2027-07-16' }, style: 'Tap',
        classes: [{ name: 'Tap 1', day: 1, start: '16:00', minutes: 45, places: 10 },
                  { name: 'Tap 2', day: 1, start: '17:00', minutes: 5, places: 10 }],   // too short: refused
      })]));
      expect(msg).toMatch(/check constraint|violates/);
      expect((await svc(`select count(*)::int n from location`))[0].n).toBe(before);
      expect((await svc(`select count(*)::int n from class where name = 'Tap 1'`))[0].n).toBe(0);
    });
  });

  it('a parent cannot make a timetable', async () => {
    await asUser(USERS.guardianA, async q => {
      const msg = await expectRejected(() => q(S.CREATE_FIRST_TIMETABLE, [JSON.stringify({
        place: 'Garage', term: { name: 'Mine', from: '2027-01-04', to: '2027-03-26' }, classes: [] })]));
      expect(msg).toMatch(/row-level security|INVALID/);
    });
  });
});

describe('app.create_student_with_consent', () => {
  it('adds the child and the consent the family gave, together', async () => {
    await asUser(USERS.owner, async q => {
      const [r] = await q(P.CREATE_STUDENT_WITH_CONSENT, [FAMILY.a, 'Poppy', 'Wright', '', '2019-05-01', '', '', null, '',
        JSON.stringify({ photography: true, social_media: false })]);
      expect(r.id).toBeTruthy();
      const consent = await q(`select kind::text, granted, note from consent_record where student_id = $1 order by 1`, [r.id]);
      expect(consent).toEqual([
        { kind: 'photography', granted: true, note: 'Recorded when the child was added' },
        { kind: 'social_media', granted: false, note: 'Recorded when the child was added' },
      ]);
    });
  });

  it('a bad consent kind leaves no child behind', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      await expectRejected(() => q(P.CREATE_STUDENT_WITH_CONSENT, [FAMILY.a, 'Zebedee', 'Wright', '', '2019-05-01', '', '', null, '',
        JSON.stringify({ not_a_kind: true })]));
      expect((await svc(`select count(*)::int n from student where first_name = 'Zebedee'`))[0].n).toBe(0);
    });
  });

  it('another family’s parent gets nothing back', async () => {
    await asUser(USERS.guardianB, async q => {
      let rows: any[] = [];
      try { rows = await q(P.CREATE_STUDENT_WITH_CONSENT, [FAMILY.a, 'Intruder', 'X', '', '2019-05-01', '', '', null, '', '{}']); }
      catch (e) { expect(String(e)).toMatch(/row-level security|permission/); }
      expect(rows).toEqual([]);
    });
  });
});

describe('SEND_DIRECT_MANY', () => {
  it('sends each family its own message in one statement', async () => {
    await asUser(USERS.owner, async q => {
      const rows = await q(SEND_DIRECT_MANY, [JSON.stringify([
        { family_id: FAMILY.a, subject: 'Hello Wright family', body: ' Show tickets ' },
        { family_id: FAMILY.b, subject: '', body: 'Show tickets' },
      ])]);
      expect(rows).toHaveLength(2);
      const sent = await q(`select family_id, subject, body from communication where id = any($1::uuid[]) order by subject nulls last`, [rows.map((r: any) => r.id)]);
      expect(sent).toEqual([
        { family_id: FAMILY.a, subject: 'Hello Wright family', body: 'Show tickets' },
        { family_id: FAMILY.b, subject: null, body: 'Show tickets' },
      ]);
    });
  });

  it('a parent cannot message other families: nothing is sent', async () => {
    await asUser(USERS.guardianA, async (q, svc) => {
      let rows: any[] = [];
      try { rows = await q(SEND_DIRECT_MANY, [JSON.stringify([{ family_id: FAMILY.b, subject: 'x', body: 'Not yours' }])]); }
      catch (e) { expect(String(e)).toMatch(/row-level security/); }
      expect(rows).toEqual([]);
      expect((await svc(`select count(*)::int n from communication where body = 'Not yours'`))[0].n).toBe(0);
    });
  });
});
