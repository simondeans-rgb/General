import { beforeAll, afterAll, describe, expect, it } from 'vitest';
import { asUser, closeDb, expectRejected, rebuild, USERS, CLASS } from './helpers';

beforeAll(async () => { await rebuild(); }, 60_000);
afterAll(async () => { await closeDb(); });

type Q = (sql: string, params?: unknown[]) => Promise<any[]>;
/** Become someone else inside the same transaction. */
const become = (svc: Q, user: string) =>
  svc(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: user, role: 'authenticated' })]);

/** Next week's Junior Tap (Marcus's class), covered by Priya. */
async function covered(svc: Q) {
  const [s] = await svc(`select id from class_session where class_id = $1 and starts_at > now() + interval '1 day'
                          and status = 'scheduled' and teacher_id is null order by starts_at limit 1`, [CLASS.juniorTap]);
  const [priya] = await svc(`select id from staff_member where user_id = $1`, [USERS.teacherModern]);
  await svc(`update class_session set teacher_id = $2 where id = $1`, [s.id, priya.id]);
  return s.id as string;
}

describe('teaching handover for cover (SW-026)', () => {
  it('the usual teacher leaves a note, the cover teacher sees it and replies', async () => {
    await asUser(USERS.teacherTap, async (q, svc) => {
      const sid = await covered(svc);
      const [mine] = await q(`select * from app.cover_handovers($1)`, [sid]);
      expect(mine).toMatchObject({ part: 'regular', can_note: true, can_reply: false, note: null, cover_name: 'Priya Raman' });
      await q(`select app.set_handover_note($1, $2)`, [sid, '  Shuffle-ball-change drill, then the Jingle Bells routine. Music on the blue USB.  ']);
      expect((await q(`select * from app.cover_handovers()`)).find((r: any) => r.session_id === sid).note).toMatch(/^Shuffle.*USB\.$/);

      await become(svc, USERS.teacherModern);
      const [theirs] = await q(`select * from app.cover_handovers()`).then(r => r.filter((x: any) => x.session_id === sid));
      expect(theirs).toMatchObject({ part: 'cover', can_reply: true, can_note: false, regular_name: 'Marcus Bell' });
      expect(theirs.note).toMatch(/Jingle Bells/);
      const [n] = await svc(`select kind, href from notification where user_id = $1 and kind = 'handover_note'`, [USERS.teacherModern]);
      expect(n.href).toContain(sid);
      expect(await expectRejected(() => q(`select app.set_handover_note($1, 'mine now')`, [sid]))).toMatch(/FORBIDDEN/);
      await q(`select app.reply_handover($1, 'Went well. Ava needs more on her timing.')`, [sid]);

      await become(svc, USERS.teacherTap);
      expect((await q(`select * from app.cover_handovers($1)`, [sid]))[0].reply).toMatch(/Ava/);
      expect(await svc(`select 1 from notification where user_id = $1 and kind = 'handover_reply'`, [USERS.teacherTap])).toHaveLength(1);
      expect(await expectRejected(() => q(`select app.reply_handover($1, 'x')`, [sid]))).toMatch(/FORBIDDEN/);

      // The office reads it, and can write the note when the usual teacher cannot.
      await become(svc, USERS.admin);
      const [office] = await q(`select * from app.cover_handovers($1)`, [sid]);
      expect(office).toMatchObject({ part: 'office', can_note: true });
      expect(office.reply).toMatch(/Ava/);
      expect(await q(`select * from app.cover_handovers()`)).toEqual([]);   // not a list of everyone's
    });
  });

  it('nobody else can read or write it: other teachers, families, students, other schools', async () => {
    await asUser(USERS.teacherTap, async (q, svc) => {
      const sid = await covered(svc);
      await q(`select app.set_handover_note($1, 'Secret plan')`, [sid]);
      for (const who of [USERS.teacherStreet, USERS.guardianA, USERS.guardianB, '00000002-0000-4000-8000-000000000040',
                         '00000002-0000-4000-8000-000000000191', USERS.stranger]) {
        await become(svc, who);
        expect(await q(`select * from app.cover_handovers($1)`, [sid])).toEqual([]);
        expect(JSON.stringify(await q(`select * from app.cover_handovers()`))).not.toContain('Secret plan');
        expect(await q(`select * from cover_handover`).catch(() => [])).toEqual([]);
        expect(await expectRejected(() => q(`select app.set_handover_note($1, 'x')`, [sid]))).toMatch(/FORBIDDEN/);
        expect(await expectRejected(() => q(`select app.reply_handover($1, 'x')`, [sid]))).toMatch(/FORBIDDEN/);
      }
    });
  });

  it('a note left before cover is arranged waits; cover taken away ends the cover teacher’s view', async () => {
    await asUser(USERS.teacherTap, async (q, svc) => {
      const [plain] = await svc(`select id from class_session where class_id = $1 and starts_at > now() + interval '1 day'
                                  and teacher_id is null order by starts_at limit 1`, [CLASS.juniorTap]);
      await q(`select app.set_handover_note($1, 'Ahead of time')`, [plain.id]);
      expect((await q(`select * from app.cover_handovers($1)`, [plain.id]))[0]).toMatchObject({ part: 'regular', cover_name: null, note: 'Ahead of time' });
      expect((await q(`select * from app.cover_handovers()`)).some((r: any) => r.session_id === plain.id)).toBe(false);
      expect(await expectRejected(() => q(`select app.reply_handover($1, 'x')`, [plain.id]))).toMatch(/FORBIDDEN/);
      const sid = await covered(svc);
      await q(`select app.set_handover_note($1, 'Notes')`, [sid]);
      await svc(`update class_session set teacher_id = null where id = $1`, [sid]);
      await become(svc, USERS.teacherModern);
      expect(await q(`select * from app.cover_handovers($1)`, [sid])).toEqual([]);
    });
  });

  it('notes left the old ways (arranging or asking for cover) are kept private too', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      const [s] = await svc(`select id from class_session where class_id = $1 and starts_at > now() + interval '1 day'
                              and status = 'scheduled' and teacher_id is null order by starts_at limit 1`, [CLASS.juniorTap]);
      const [tom] = await svc(`select id from staff_member where user_id = $1`, [USERS.teacherStreet]);
      await q(`select app.cover_session($1, $2, null, false, 'Watch the new girl on the left', true)`, [s.id, tom.id]);
      expect((await svc(`select handover_note from class_session where id = $1`, [s.id]))[0].handover_note).toBeNull();
      expect((await q(`select note from app.cover_handovers($1)`, [s.id]))[0].note).toBe('Watch the new girl on the left');
      // A parent with a child in the class reads the session, but not the note.
      await become(svc, USERS.guardianA);
      const seen = await q(`select id, starts_at, status from class_session where id = $1`, [s.id]);
      expect(seen.length).toBe(1);
      expect(JSON.stringify(seen)).not.toContain('new girl');
      await become(svc, USERS.teacherTap);
      const [s2] = await svc(`select id from class_session where class_id = $1 and starts_at > now() + interval '1 day'
                               and status = 'scheduled' and teacher_id is null order by starts_at limit 1`, [CLASS.juniorTap]);
      await q(`select app.request_cover($1, 'Away', 'Music is on the class page')`, [s2.id]);
      expect((await q(`select note from app.cover_handovers($1)`, [s2.id]))[0].note).toBe('Music is on the class page');
    });
  });
});

describe('a teacher’s notes on a class (0086)', () => {
  it('the class’s teacher and the office read them; families, students and other teachers cannot', async () => {
    const { asUser: as2, USERS: U, CLASS: C, expectRejected: rej } = await import('./helpers');
    const T = await import('../src/lib/repos/teaching');
    await as2(U.teacherTap, async (q, svc) => {
      const [{ id }] = await svc(`select id from class_session where class_id = $1 and deleted_at is null order by starts_at limit 1`, [C.juniorTap]);
      await q(T.SAVE_SESSION_NOTES, [id, 'Watch Ella’s left ankle; chase exam forms']);
      expect((await q(T.SESSION_NOTES, [id]))[0].notes).toMatch(/ankle/);
      const read = async (who: string) => {
        await svc(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: who, role: 'authenticated' })]);
        return (await q(T.SESSION_NOTES, [id]))[0]?.notes ?? null;
      };
      expect(await read(U.admin)).toMatch(/ankle/);
      expect(await read(U.teacherStreet)).toBeNull();
      expect(await read(U.guardianA)).toBeNull();
      expect(await rej(() => q(`select notes from class_session where id = $1`, [id]))).toMatch(/permission denied/);
      expect(await rej(() => q(`select * from class_session where id = $1`, [id]))).toMatch(/permission denied/);
    });
  });
});
