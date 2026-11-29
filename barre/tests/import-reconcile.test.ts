import { beforeAll, afterAll, describe, expect, it } from 'vitest';
import { asUser, closeDb, expectRejected, rebuild, USERS } from './helpers';

beforeAll(async () => { await rebuild(); }, 60_000);
afterAll(async () => { await closeDb(); });

const row = (o: Record<string, string>) => ({ parent_name: 'Ruth Okafor', parent_email: 'ruth@example.com', parent_phone: '07700 900400',
  child_first_name: 'Ada', child_last_name: 'Okafor', child_dob: '14/03/2018', ...o });

describe('import review and reconciliation (SW-014)', () => {
  it('previews every row: new, invalid with reasons, duplicates in the file, children and families already here', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      // A child already at the school, and a parent already here.
      const [kid] = await svc(`select s.first_name, s.last_name, to_char(s.date_of_birth, 'DD/MM/YYYY') dob, g.email, f.name family
                                 from student s join family f on f.id = s.family_id join guardian g on g.family_id = f.id and g.email is not null
                                where s.deleted_at is null order by s.first_name limit 1`);
      const rows = [
        row({}),                                                           // 1 new
        row({ child_first_name: '', child_dob: 'soon' }),                  // 2 invalid
        row({ child_first_name: 'ada' }),                                  // 3 same child as row 1
        row({ parent_name: 'Someone Else', parent_email: 'else@example.com', parent_phone: '07700 900999',
              child_first_name: kid.first_name, child_last_name: kid.last_name, child_dob: kid.dob }),   // 4 already here
        row({ parent_name: 'A Parent', parent_email: kid.email, child_first_name: 'Newsibling', child_dob: '01/01/2019' }), // 5 family here
      ];
      const [{ r }] = await q(`select app.import_families_review($1::jsonb) r`, [JSON.stringify(rows)]);
      const st = r.review.map((x: any) => x.status);
      expect(st).toEqual(['new', 'invalid', 'duplicate_in_file', 'child_exists', 'family_exists']);
      expect(r.review[1].reasons.join(' ')).toMatch(/No child first name.*date of birth/);
      expect(r.review[2].match).toBe('Same child as row 1');
      expect(r.review[3].match).toContain(kid.family);
      expect(r.review[4]).toMatchObject({ default: 'merge' });
      expect(r.counts).toEqual({ new: 1, invalid: 1, duplicates: 2, existing_families: 1 });
      expect(await q(`select 1 from guardian where email = 'ruth@example.com'`)).toHaveLength(0);   // nothing written

      // Invalid rows refuse the file unless the school chooses to leave them out.
      expect(await expectRejected(() => q(`select app.import_families_reconciled($1::jsonb, '{}', false)`, [JSON.stringify(rows)]))).toMatch(/need fixing/);
      const [{ r: done }] = await q(`select app.import_families_reconciled($1::jsonb, $2::jsonb, true) r`,
        [JSON.stringify(rows), JSON.stringify({ 4: 'merge', 5: 'skip' })]);
      expect(done).toMatchObject({ ok: true, rows: 5, children: 1, families: 1, merged: 1, children_merged: 1, skipped: 2, invalid: 1 });
      expect(done.outcomes.map((o: any) => o.outcome)).toEqual(['Imported', 'Left out', 'Skipped', 'Merged', 'Skipped']);
      // Merged means no second copy of the child.
      expect((await q(`select count(*)::int n from student where lower(first_name) = lower($1) and last_name = $2 and deleted_at is null`,
        [kid.first_name, kid.last_name]))[0].n).toBe(1);
      expect(await q(`select 1 from student where first_name = 'Newsibling'`)).toHaveLength(0);
      expect((await q(`select summary from audit_log where action = 'import' order by id desc limit 1`))[0].summary).toMatch(/Import report: 5 rows; 1 children added, 1 merged, 2 skipped, 1 left out/);
    });
  });

  it('merging a child already here adds their classes but overwrites nothing', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const [kid] = await svc(`select s.id, s.first_name, s.last_name, to_char(s.date_of_birth, 'DD/MM/YYYY') dob
                                 from student s where s.deleted_at is null
                                  and not exists (select 1 from enrolment e join class c on c.id = e.class_id where e.student_id = s.id and c.name = 'Junior Tap')
                                  and exists (select 1 from medical_record m where m.student_id = s.id) limit 1`);
      const [before] = await svc(`select allergies from medical_record where student_id = $1`, [kid.id]);
      const rows = [row({ parent_email: 'new@example.com', child_first_name: kid.first_name, child_last_name: kid.last_name, child_dob: kid.dob,
                          classes: 'Junior Tap', allergies: 'Changed' })];
      const [{ r }] = await q(`select app.import_families_reconciled($1::jsonb, '{"1":"merge"}'::jsonb) r`, [JSON.stringify(rows)]);
      expect(r).toMatchObject({ merged: 1, children: 0 });
      expect(await svc(`select 1 from enrolment e join class c on c.id = e.class_id where e.student_id = $1 and c.name = 'Junior Tap' union all
                        select 1 from waitlist_entry w join class c on c.id = w.class_id where w.student_id = $1 and c.name = 'Junior Tap'`, [kid.id])).toHaveLength(1);
      expect((await svc(`select allergies from medical_record where student_id = $1`, [kid.id]))[0].allergies).toBe(before.allergies);
    });
  });

  it('opening balances: the file total and the ledgers agree, with skipped families shown', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const fams = await svc(`select distinct on (f.id) f.id, g.email from family f join guardian g on g.family_id = f.id and g.email is not null
                               where f.deleted_at is null and not f.is_prospect and not exists (select 1 from opening_balance o where o.family_id = f.id)
                               order by f.id limit 3`);
      const rows = [
        { parent_email: fams[0].email, balance: '£45.50' },
        { parent_email: fams[1].email, balance: '-20', credit: '' },
        { parent_email: fams[2].email, balance: '12.00', credit: '3.00' },
      ];
      const [{ r: dry }] = await q(`select app.import_opening_balances_reconciled($1::jsonb, current_date, false) r`, [JSON.stringify(rows)]);
      expect(dry).toMatchObject({ ok: true, file_owed_minor: 5750, file_credit_minor: 2300, ledger_owed_minor: null, reconciled: null });
      const [{ r }] = await q(`select app.import_opening_balances_reconciled($1::jsonb, current_date, true) r`, [JSON.stringify(rows)]);
      expect(r).toMatchObject({ file_owed_minor: 5750, ledger_owed_minor: 5750, file_credit_minor: 2300, ledger_credit_minor: 2300,
                                skipped_owed_minor: 0, reconciled: true });
      // Again: every family is skipped, and the gap is explained by them.
      const [{ r: again }] = await q(`select app.import_opening_balances_reconciled($1::jsonb, current_date, true) r`, [JSON.stringify(rows)]);
      expect(again).toMatchObject({ skipped: 3, ledger_owed_minor: 0, skipped_owed_minor: 5750, skipped_credit_minor: 2300, reconciled: true });
      const [sum] = await q(`select * from app.opening_balance_summary()`);
      expect(sum).toMatchObject({ families: 3, owed_minor: '5750', invoiced_minor: '5750', credit_minor: '2300', credited_minor: '2300' });
    });
  });

  it('teachers and families cannot review, import or see the summary', async () => {
    for (const who of [USERS.teacherTap, USERS.guardianA, USERS.stranger]) {
      await asUser(who, async q => {
        expect(await expectRejected(() => q(`select app.import_families_review($1::jsonb)`, [JSON.stringify([row({})])]))).toMatch(/FORBIDDEN/);
        expect(await expectRejected(() => q(`select app.import_families_reconciled($1::jsonb)`, [JSON.stringify([row({})])]))).toMatch(/FORBIDDEN/);
        expect(await expectRejected(() => q(`select app.import_opening_balances_reconciled('[{"balance":"1"}]'::jsonb, current_date)`))).toMatch(/FORBIDDEN/);
        expect(await expectRejected(() => q(`select * from app.opening_balance_summary()`))).toMatch(/FORBIDDEN/);
      });
    }
  });
});
