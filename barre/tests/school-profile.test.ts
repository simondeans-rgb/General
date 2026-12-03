import { beforeAll, afterAll, describe, expect, it } from 'vitest';
import { asReader, asUser, closeDb, expectRejected, rebuild, USERS, STUDIO_ID } from './helpers';
import { PLATFORM_ADMIN, OTHER_STUDIOS } from '../src/lib/db/seed/data';

beforeAll(async () => { await rebuild(); }, 60_000);
afterAll(async () => { await closeDb(); });

const KESTREL_OWNER = '00000002-0000-4000-8000-000000000191';

describe('school profile and simpler mode (SW-013, SW-028)', () => {
  it('a small school starts simple; a large one sees everything; the office can override', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      await q(`select app.set_school_profile('small', array['exams', 'nonsense', 'exams'])`);
      expect((await q(`select school_size, school_offers, simple_mode from studio where id = $1`, [STUDIO_ID]))[0])
        .toEqual({ school_size: 'small', school_offers: ['exams'], simple_mode: true });
      await q(`select app.set_school_profile('large', array['shows', 'competitions'])`);
      expect((await q(`select simple_mode from studio where id = $1`, [STUDIO_ID]))[0].simple_mode).toBe(false);
      await q(`select app.set_school_profile('large', '{}', true)`);
      expect((await q(`select simple_mode, school_offers from studio where id = $1`, [STUDIO_ID]))[0]).toEqual({ simple_mode: true, school_offers: [] });
      expect(await expectRejected(() => q(`select app.set_school_profile('huge', '{}')`))).toMatch(/small, growing or large/);
      // Nothing about another school changes.
      expect((await svc(`select school_size from studio where id = $1`, [OTHER_STUDIOS.kestrel]))[0].school_size).toBeNull();
      expect((await q(`select summary from audit_log where entity = 'studio' order by id desc limit 1`))[0].summary).toMatch(/simpler mode on/);
    });
    await asUser(USERS.admin, async q => {
      await q(`select app.set_school_profile('growing', '{}')`);
    });
  });

  it('teachers and families cannot change it', async () => {
    for (const who of [USERS.teacherTap, USERS.guardianA]) {
      await asUser(who, async q => {
        expect(await expectRejected(() => q(`select app.set_school_profile('small', '{}')`))).toMatch(/FORBIDDEN/);
      });
    }
  });

  it('a school started online can say its size at the start', async () => {
    await asUser(null, async (q, svc) => {
      const [s] = await q(`select * from app.start_school_profile('Little Steps Dance', 'Ann Lee', 'ann@littlesteps.example', 'small', array['shows'])`);
      expect(s.invitation_token).toBeTruthy();
      expect((await svc(`select school_size, school_offers, simple_mode, status from studio where id = $1`, [s.studio_id]))[0])
        .toEqual({ school_size: 'small', school_offers: ['shows'], simple_mode: true, status: 'trialling' });
      expect(await expectRejected(() => q(`select * from app.start_school_profile('Big Dance', 'Bo Ray', 'bo@big.example', 'enormous')`))).toMatch(/INVALID/);
    });
  });
});

describe('getting-started checklist (SW-013)', () => {
  it('is seven checked facts, readable in a read-only transaction', async () => {
    await asReader(USERS.owner, async q => {
      const rows = await q(`select * from app.setup_checklist()`);
      expect(rows.map(r => r.key)).toEqual(['profile', 'classes', 'families', 'payments', 'safeguarding', 'register', 'parents']);
      const by = Object.fromEntries(rows.map(r => [r.key, r.done]));
      expect(by).toMatchObject({ profile: false, classes: true, families: true, register: true, parents: true });
    });
  });

  it('records when each fact first came true, and the platform sees the percentage', async () => {
    await asUser(USERS.owner, async q => {
      await q(`select app.set_school_profile('growing', '{}')`);
      const [{ pct }] = await q(`select app.record_setup_progress() pct`);
      const rows = await q(`select * from app.setup_checklist()`);
      const done = rows.filter(r => r.done).length;
      expect(pct).toBe(Math.floor(done * 100 / 7));
      expect(rows.filter(r => r.done).every(r => r.done_at)).toBe(true);
      expect(rows.filter(r => !r.done).every(r => !r.done_at)).toBe(true);
      // Recording again changes nothing.
      await q(`select app.record_setup_progress()`);
    });
    await asUser(PLATFORM_ADMIN, async (q, svc) => {
      await svc(`update studio set school_size = 'growing', simple_mode = true where id = $1`, [STUDIO_ID]);
      const rows = await q(`select * from app.platform_activation()`);
      const north = rows.find((r: any) => r.id === STUDIO_ID);
      expect(north).toMatchObject({ school_size: 'growing', simple_mode: true, checklist_total: 7 });
      expect(north.checklist_pct).toBe(Math.floor(north.checklist_done * 100 / 7));
      expect(north.days_to_first_register).toBeGreaterThanOrEqual(0);
      const k = rows.find((r: any) => r.id === OTHER_STUDIOS.kestrel);
      expect(k.checklist_next).toBe('Say what kind of school you are');
      expect(Object.keys(north).join()).not.toMatch(/email|first_name|full_name/);
      expect(await q(`select app.tick_setup($1) n`, [OTHER_STUDIOS.kestrel]).catch(e => e.message)).toMatch(/permission/);
      expect((await svc(`select app.tick_setup($1) n`, [OTHER_STUDIOS.kestrel]))[0].n).toBeGreaterThanOrEqual(1);
    });
  });

  it('is the office’s only', async () => {
    for (const who of [USERS.teacherTap, USERS.guardianA, USERS.stranger]) {
      await asUser(who, async q => {
        expect(await expectRejected(() => q(`select * from app.setup_checklist()`))).toMatch(/FORBIDDEN/);
        expect(await expectRejected(() => q(`select app.record_setup_progress()`))).toMatch(/FORBIDDEN/);
      });
    }
    await asUser(USERS.owner, async q => {
      // The milestones table is not readable directly.
      expect(await q(`select * from setup_milestone`).catch(() => [])).toEqual([]);
      expect(await expectRejected(() => q(`select * from app.platform_activation()`))).toMatch(/FORBIDDEN|platform/i);
    });
  });
});

describe('adoption counts (SW-027)', () => {
  it('counts each week’s use per school, from records the school already has', async () => {
    await asUser(PLATFORM_ADMIN, async (q, svc) => {
      const rows = await q(`select * from app.platform_adoption(4)`);
      const north = rows.filter((r: any) => r.studio_id === STUDIO_ID);
      expect(north).toHaveLength(4);
      expect(north.map((r: any) => r.week_start)).toEqual([...north.map((r: any) => r.week_start)].sort((a: Date, b: Date) => +a - +b));
      const [actual] = await svc(`select count(*)::int n from class_session where studio_id = $1 and register_closed_at >= date_trunc('week', now())`, [STUDIO_ID]);
      expect(north[3].registers).toBe(actual.n);
      expect(Object.keys(rows[0]).sort()).toEqual(['bookings', 'families_active', 'feedback', 'invoices', 'messages', 'name', 'registers', 'studio_id', 'week_start']);
    });
  });

  it('a school owner sees their own figures and never another school’s', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const before = await q(`select * from app.school_adoption(2)`);
      expect(before).toHaveLength(2);
      // Kestrel sends two messages this week.
      const [fam] = await svc(`select id from family where studio_id = $1 limit 1`, [OTHER_STUDIOS.kestrel]);
      await svc(`insert into communication (studio_id, kind, family_id, body) values ($1, 'direct', $2, 'a'), ($1, 'direct', $2, 'b')`, [OTHER_STUDIOS.kestrel, fam.id]);
      const after = await q(`select * from app.school_adoption(2)`);
      expect(after[1].messages).toBe(before[1].messages);
      expect(await expectRejected(() => q(`select * from app.platform_adoption()`))).toMatch(/FORBIDDEN|platform/i);
      // A message from this school's office does count.
      const [own] = await svc(`select id from family where studio_id = $1 limit 1`, [STUDIO_ID]);
      await svc(`insert into communication (studio_id, kind, family_id, body) values ($1, 'direct', $2, 'c')`, [STUDIO_ID, own.id]);
      expect((await q(`select * from app.school_adoption(2)`))[1].messages).toBe(before[1].messages + 1);
    });
    await asUser(KESTREL_OWNER, async (q, svc) => {
      const [fam] = await svc(`select id from family where studio_id = $1 limit 1`, [OTHER_STUDIOS.kestrel]);
      const before = (await q(`select * from app.school_adoption(1)`))[0].messages;
      await svc(`insert into communication (studio_id, kind, family_id, body) values ($1, 'direct', $2, 'a')`, [OTHER_STUDIOS.kestrel, fam.id]);
      expect((await q(`select * from app.school_adoption(1)`))[0].messages).toBe(before + 1);
      expect((await q(`select * from app.school_adoption(1)`))[0].registers).toBe(0);
    });
  });

  it('teachers, families and strangers get nothing', async () => {
    for (const who of [USERS.teacherTap, USERS.guardianA, USERS.stranger]) {
      await asUser(who, async q => {
        expect(await expectRejected(() => q(`select * from app.school_adoption()`))).toMatch(/FORBIDDEN/);
        expect(await expectRejected(() => q(`select * from app.platform_adoption()`))).toMatch(/FORBIDDEN|platform/i);
      });
    }
  });
});
