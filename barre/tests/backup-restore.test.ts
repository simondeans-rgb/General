/* One school's backup, restore and integrity check (SW-005, migration 0075). */
import { beforeAll, afterAll, describe, expect, it } from 'vitest';
import { asUser, asService, asReader, closeDb, db, expectRejected, rebuild, USERS, STUDIO_ID, CLASS, FAMILY } from './helpers';
import { SCHOOL_EXPORT, INTEGRITY_CHECK } from '../src/lib/repos/account';
import { migrations } from '../src/lib/db/migrations/generated';
import { PLATFORM_ADMIN } from '../src/lib/db/seed/data';

beforeAll(rebuild);
afterAll(closeDb);

type Q = (sql: string, p?: unknown[]) => Promise<any[]>;

/** Rows per school table, straight from the catalogue's own list. */
async function rowCounts(q: Q, studio: string) {
  const tables = await q(`select * from app.school_tables()`);
  const out: Record<string, number> = {};
  for (const t of tables) {
    const [{ where }] = await q(`select app.school_filter($1, $2, $3) as where`, [t.filter_column, t.parent_table, t.parent_column]);
    const [{ n }] = await q(`select count(*)::int n from ${t.table_name} x where ${where}`, [studio]);
    out[t.table_name] = n;
  }
  return out;
}
/** rowCounts from inside asUser, looking at the tables as their owner. */
async function countsAsOwner(studio: string) {
  const c = await db();
  await c.query('reset role');
  try { return await rowCounts(async (sql, p) => (await c.query(sql, p)).rows, studio); }
  finally { await c.query('set local role authenticated'); }
}
const otherSchool = async (q: Q) => (await q(`select id from studio where id <> $1 order by name limit 1`, [STUDIO_ID]))[0].id as string;

describe('what a school export holds', () => {
  it('every table with a studio_id, the studio, and the tables that hang off them', async () => {
    await asService(async q => {
      const names = (await q(`select table_name from app.school_tables()`)).map((r: any) => r.table_name);
      for (const t of ['studio', 'family', 'student', 'invoice', 'payment', 'refund', 'credit_note', 'medical_record',
                       'safeguarding_concern', 'audit_log', 'unmatched_payment', 'provider_event']) expect(names).toContain(t);
      // Tables without a studio_id of their own, found through their foreign key.
      for (const t of ['communication_read', 'session_credit', 'routine_dancer', 'invoice_notice']) expect(names).toContain(t);
      // Never the platform's own tables or another school's: nothing global.
      for (const t of ['user_account', 'plan', 'platform_admin', 'scope_grant']) expect(names).not.toContain(t);
      // Every table in the schema with a studio_id is covered — so a table a
      // later migration adds cannot be left out of backups by accident.
      const [{ missing }] = await q(`select count(*)::int missing from information_schema.columns c
          join information_schema.tables t on t.table_schema = c.table_schema and t.table_name = c.table_name and t.table_type = 'BASE TABLE'
         where c.table_schema = 'public' and c.column_name = 'studio_id' and c.table_name <> 'scope_grant'
           and c.table_name not in (select table_name from app.school_tables())`);
      expect(missing).toBe(0);
    });
  });

  it('the owner can take it; no one else at the school, and no other school’s owner, can', async () => {
    await asReader(USERS.owner, async q => {
      const [{ data }] = await q(SCHOOL_EXPORT, [STUDIO_ID]);
      expect(data.format).toBe('swayvo-school-export');
      expect(data.studio_id).toBe(STUDIO_ID);
      expect(data.tables.family.length).toBeGreaterThan(0);
      expect(data.tables.family.every((f: any) => f.studio_id === STUDIO_ID)).toBe(true);
      expect(data.tables.medical_record.length).toBeGreaterThan(0);
      // Live secrets stay out of a file that can be emailed around.
      expect(data.tables.calendar_token).toBeUndefined();
      expect(Object.keys(data.omitted)).toContain('calendar_token');
      expect(data.globals.user_account.some((u: any) => u.id === USERS.guardianA)).toBe(true);
    });
    for (const who of [USERS.admin, USERS.teacherTap, USERS.guardianA]) {
      await asReader(who, async q => {
        expect(await expectRejected(() => q(SCHOOL_EXPORT, [STUDIO_ID]))).toMatch(/FORBIDDEN/);
      });
    }
    await asUser(null, async (q, svc) => {
      const other = await otherSchool(svc);
      const [{ user_id }] = await svc(`select user_id from membership where studio_id = $1 and role = 'owner' limit 1`, [other]);
      await svc(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: user_id, role: 'authenticated' })]);
      expect(await expectRejected(() => q(SCHOOL_EXPORT, [STUDIO_ID]))).toMatch(/FORBIDDEN/);
      // Their own export holds none of ours.
      const [{ data }] = await q(SCHOOL_EXPORT, [other]);
      expect(JSON.stringify(data.tables)).not.toContain(FAMILY.a);
    });
  });

  it('restore and wipe are for operators only', async () => {
    await asUser(USERS.owner, async q => {
      expect(await expectRejected(() => q(`select app.school_restore('{}'::jsonb)`))).toMatch(/permission denied|FORBIDDEN/);
      expect(await expectRejected(() => q(`select app.school_wipe($1, 'x')`, [STUDIO_ID]))).toMatch(/permission denied|FORBIDDEN/);
    });
  });
});

describe('export, wipe, restore', () => {
  it('gives back the same rows, the same balances, and a clean integrity check', async () => {
    const c = await db();
    await c.query('begin');
    try {
      // q looks at the tables directly (as the database owner); op calls the
      // functions as an operator would, as service_role.
      const q: Q = async (sql, p) => (await c.query(sql, p)).rows;
      let sp = 0;
      const op: Q = async (sql, p) => {
        const name = `op_${++sp}`;
        await c.query(`savepoint ${name}`);
        await c.query('set local role service_role');
        try { const r = (await c.query(sql, p)).rows; await c.query(`release savepoint ${name}`); return r; }
        catch (e) { await c.query(`rollback to savepoint ${name}`); throw e; }
        finally { await c.query('reset role'); }
      };
      // Some money movement first, so balances are not all zero.
      await q(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: USERS.owner, role: 'authenticated' })]);
      const [{ id: inv }] = await op(`select app.create_invoice($1, $2::jsonb) as id`,
        [FAMILY.b, JSON.stringify([{ kind: 'other', description: 'Costume', unit_minor: 2750 }])]);
      await op(`select app.record_payment($1, 1000, 'cash', $2)`, [FAMILY.b, inv]);
      await q(`select set_config('request.jwt.claims', '', true)`);

      const before = await rowCounts(q, STUDIO_ID);
      const [{ sums }] = await op(`select app.school_checksums($1) as sums`, [STUDIO_ID]);
      const otherBefore = await rowCounts(q, await otherSchool(q));
      const [{ data }] = await op(`select app.school_export($1) as data`, [STUDIO_ID]);
      expect(data.complete).toBe(true);
      expect(data.tables.calendar_token).toBeDefined();
      // Round-trip through text, as a file would.
      const file = JSON.stringify(data);

      expect(await expectRejected(() => op(`select app.school_restore($1::jsonb)`, [file]))).toMatch(/already exists/);
      expect(await expectRejected(() => op(`select app.school_wipe($1, 'Wrong name')`, [STUDIO_ID]))).toMatch(/exactly/);
      await op(`select app.school_wipe($1, $2)`, [STUDIO_ID, data.school]);
      const wiped = await rowCounts(q, STUDIO_ID);
      expect(Object.values(wiped).every(n => n === 0)).toBe(true);
      // Nobody else's school was touched.
      expect(await rowCounts(q, await otherSchool(q))).toEqual(otherBefore);

      const [{ result }] = await op(`select app.school_restore($1::jsonb) as result`, [file]);
      expect(result.integrity_errors).toEqual([]);
      expect(result.checksums_restored).toEqual(sums);
      const after = await rowCounts(q, STUDIO_ID);
      // The restore itself is logged, so the audit trail has one more row.
      expect(after.audit_log).toBe(before.audit_log! + 1);
      expect({ ...after, audit_log: 0 }).toEqual({ ...before, audit_log: 0 });

      // The school works again: a new invoice gets the next number, and the
      // owner sees the family's balance as it was.
      await q(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: USERS.owner, role: 'authenticated' })]);
      await op(`select app.record_payment($1, 1750, 'cash', $2)`, [FAMILY.b, inv]);
      const [i] = await q(`select status from invoice where id = $1`, [inv]);
      expect(i.status).toBe('paid');
      await q(`insert into audit_log (studio_id, action, entity, summary) values ($1, 'test', 'test', 'after restore')`, [STUDIO_ID]);
    } finally {
      await c.query('rollback');
    }
  });
});

describe('the integrity check', () => {
  it('is clean on the seeded school, and is for the office only', async () => {
    await asReader(USERS.owner, async q => {
      const problems = await q(INTEGRITY_CHECK, [STUDIO_ID]);
      expect(problems.filter((p: any) => p.severity === 'error')).toEqual([]);
    });
    for (const who of [USERS.teacherTap, USERS.guardianA]) {
      await asReader(who, async q => {
        expect(await expectRejected(() => q(INTEGRITY_CHECK, [STUDIO_ID]))).toMatch(/FORBIDDEN/);
      });
    }
  });

  it('reports a balance that disagrees with the ledger, a wrong invoice total, a cross-school link and a class over capacity', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const [i] = await svc(`select id from invoice where family_id = $1 and deleted_at is null and status <> 'void' limit 1`, [FAMILY.c]);
      // Corrupt the derived figures behind the triggers' backs, as a bad
      // manual fix in the database would.
      await svc(`reset role; set local session_replication_role = replica;
        update family set balance_minor = balance_minor + 1234 where id = '${FAMILY.a}';
        update invoice set total_minor = total_minor + 500 where id = '${i.id}';
        set local session_replication_role = origin`);
      // A note about a child, filed under another school.
      const other = await otherSchool(svc);
      const [s] = await svc(`select id from student where family_id = $1 limit 1`, [FAMILY.a]);
      const [{ id: wrong }] = await svc(`select id from student where studio_id = $1 limit 1`, [other]);
      await svc(`update enrolment set student_id = $2 where id = (select id from enrolment where student_id = $1 limit 1)`, [s.id, wrong]);
      await svc(`update class set capacity = 1 where id = $1`, [CLASS.juniorTap]);

      const problems = await q(INTEGRITY_CHECK, [STUDIO_ID]);
      const by = (name: string) => problems.filter((p: any) => p.check_name === name);
      expect(by('family_balance').map((p: any) => p.entity_id)).toContain(FAMILY.a);
      expect(by('invoice_total').map((p: any) => p.entity_id)).toContain(i.id);
      expect(by('other_school').some((p: any) => p.entity === 'enrolment')).toBe(true);
      expect(by('over_capacity').map((p: any) => p.entity_id)).toContain(CLASS.juniorTap);
      expect(by('over_capacity')[0].severity).toBe('warning');
    });
  });
});

describe('erasing a cancelled school (0019)', () => {
  it('takes everything, even a school with refunds and credit notes, and leaves other schools alone', async () => {
    await asUser(PLATFORM_ADMIN, async (q, svc) => {
      const other = await otherSchool(svc);
      const otherBefore = await countsAsOwner(other);
      // Money with every kind of row that holds on to another.
      await svc(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: USERS.owner, role: 'authenticated' })]);
      const [{ id: inv }] = await svc(`select app.create_invoice($1, $2::jsonb) as id`,
        [FAMILY.b, JSON.stringify([{ kind: 'other', description: 'Costume', unit_minor: 3000 }])]);
      const [{ id: pay }] = await svc(`select app.record_payment($1, 3000, 'cash', $2) as id`, [FAMILY.b, inv]);
      await svc(`select app.refund_payment($1, 1000, 'Costume not needed')`, [pay]);
      await svc(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: PLATFORM_ADMIN, role: 'authenticated' })]);
      const [s] = await svc(`select name from studio where id = $1`, [STUDIO_ID]);
      await svc(`update studio set status = 'cancelled', data_deletion_due_on = current_date - 1 where id = $1`, [STUDIO_ID]);
      await q(`select app.platform_purge_studio($1, $2)`, [STUDIO_ID, s.name]);
      const left = await countsAsOwner(STUDIO_ID);
      expect(Object.entries(left).filter(([, n]) => n > 0)).toEqual([]);
      expect(await countsAsOwner(other)).toEqual(otherBefore);
    });
  });
});

// Last, because it replaces the whole database.
describe('restoring into an empty database', () => {
  it('a fresh install with no schools at all gets the school back, its people able to sign in and see it', async () => {
    const data = await asService(async q => (await q(`select app.school_export($1) as data`, [STUDIO_ID]))[0].data);
    const c = await db();
    await c.query(`drop schema if exists public cascade; drop schema if exists app cascade; drop schema if exists auth cascade;
                   create schema public; grant all on schema public to public;`);
    for (const m of migrations) await c.query(m.sql);
    expect((await c.query(`select count(*)::int n from studio`)).rows[0].n).toBe(0);

    await c.query('set role service_role');
    const { rows: [{ result }] } = await c.query(`select app.school_restore($1::jsonb) as result`, [JSON.stringify(data)]);
    await c.query('reset role');
    expect(result.integrity_errors).toEqual([]);
    expect(result.checksums_restored).toEqual(data.checksums);
    for (const [t, n] of Object.entries(data.counts as Record<string, number>)) {
      if (t === 'audit_log') continue;
      expect([t, Number((await c.query(`select count(*) n from ${t}`)).rows[0].n)]).toEqual([t, n]);
    }

    await asReader(USERS.guardianA, async q => {
      const fams = await q(`select id, balance_minor from family`);
      expect(fams.map((f: any) => f.id)).toEqual([FAMILY.a]);
      expect(Number(fams[0].balance_minor)).toBe(Number(data.tables.family.find((f: any) => f.id === FAMILY.a).balance_minor));
    });
    await asReader(USERS.owner, async q => {
      expect((await q(INTEGRITY_CHECK, [STUDIO_ID])).filter((p: any) => p.severity === 'error')).toEqual([]);
    });
  });
});
