import { beforeAll, afterAll, describe, expect, it } from 'vitest';
import { asUser, asReader, closeDb, expectRejected, rebuild, USERS, CLASS, STUDIO_ID, uid, NS } from './helpers';
import * as P from '../src/lib/repos/progress';
import * as H from '../src/lib/repos/hub';
import { OTHER_STUDIOS } from '../src/lib/db/seed/data';

beforeAll(async () => { await rebuild(); }, 60_000);
afterAll(async () => { await closeDb(); });

type Run = (sql: string, params?: unknown[]) => Promise<any[]>;
const AMIR = '00000002-0000-4000-8000-000000000040';
const KESTREL_OWNER = uid(NS.user, 191);
const as = (svc: Run, user: string | null) => svc(`select set_config('request.jwt.claims', $1, true)`,
  [JSON.stringify(user ? { sub: user, role: 'authenticated' } : { role: 'anon' })]);
const guardianOf = async (svc: Run, student: string) => (await svc(
  `select g.user_id from student s join guardian g on g.family_id = s.family_id and g.user_id is not null where s.id = $1 limit 1`, [student]))[0]?.user_id as string;
const otherGuardian = async (svc: Run, student: string) => (await svc(
  `select g.user_id from guardian g join student s on s.id = $1 where g.user_id is not null and g.family_id <> s.family_id
     and g.studio_id = s.studio_id limit 1`, [student]))[0].user_id as string;
const teacherOf = async (svc: Run, cls: string) => (await svc(
  `select sm.user_id from class c join staff_member sm on sm.id = c.teacher_id where c.id = $1`, [cls]))[0].user_id as string;

/** A finished session of a class yesterday, with the first n children present and one absent. */
async function finishedSession(svc: Run, cls: string, n = 3, daysAgo = 1) {
  const [{ id: sess }] = await svc(`insert into class_session (studio_id, class_id, starts_at, ends_at, status)
      select studio_id, id, now() - make_interval(days => $2), now() - make_interval(days => $2) + interval '45 minutes', 'scheduled'
        from class where id = $1 returning id`, [cls, daysAgo]);
  // Children whose family has an account first, so a family can be signed in as.
  const kids = (await svc(`select e.student_id from enrolment e join student s on s.id = e.student_id and s.deleted_at is null
     where e.class_id = $1 and e.status = 'active' and e.deleted_at is null
     order by exists (select 1 from guardian g where g.family_id = s.family_id and g.user_id is not null) desc, e.student_id limit $2`, [cls, n + 1]))
    .map((r: any) => r.student_id as string);
  for (const [i, k] of kids.entries()) {
    await svc(`insert into attendance_record (studio_id, session_id, student_id, status, marked_at)
        values ($1, $2, $3, $4, now()) on conflict (session_id, student_id) do update set status = excluded.status`,
      [STUDIO_ID, sess, k, i < n ? 'present' : 'absent']);
  }
  return { sess: sess as string, present: kids.slice(0, n), absent: kids[n]! };
}

async function classResource(svc: Run, cls: string, title = 'Shuffle practice video') {
  const [{ id }] = await svc(`insert into resource (studio_id, kind, title, url) values ($1, 'video', $2, 'https://example.com/v') returning id`,
    [STUDIO_ID, title]);
  await svc(`insert into resource_assignment (studio_id, resource_id, scope, class_id) values ($1, $2, 'class', $3)`, [STUDIO_ID, id, cls]);
  return id as string;
}

// ── Tracking intensity ─────────────────────────────────────────────────────
describe('tracking intensity: Light, Structured, Advanced (SW-009/SW-024)', () => {
  it('the school default applies to classes that have not chosen; a class’s own choice wins', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      await svc(`update class set tracking_depth = null where id in ($1, $2)`, [CLASS.juniorTap, CLASS.streetSeniors]);
      const before = (await q(P.CLASS_DEPTH, [CLASS.juniorTap]))[0];
      await q(P.SET_TRACKING_DEFAULT, [STUDIO_ID, 'notes']);
      expect((await q(P.CLASS_DEPTH, [CLASS.streetSeniors]))[0]).toMatchObject({ depth: 'notes', default_depth: 'notes' });
      await q(P.SET_CLASS_DEPTH, [CLASS.streetSeniors, 'full']);
      expect((await q(P.CLASS_DEPTH, [CLASS.streetSeniors]))[0].depth).toBe('full');
      expect((await q(P.CLASS_DEPTH, [CLASS.juniorTap]))[0].depth).toBe('notes');
      await q(P.SET_TRACKING_DEFAULT, [STUDIO_ID, null]);
      expect((await q(P.CLASS_DEPTH, [CLASS.juniorTap]))[0]).toMatchObject({ depth: before.depth, default_depth: before.default_depth });
      expect((await svc(`select count(*)::int n from audit_log where entity = 'studio' and summary like 'default tracking%'`))[0].n).toBe(2);
    });
  });

  it('only the office sets the school default', async () => {
    for (const who of [USERS.teacherTap, USERS.guardianA, KESTREL_OWNER, USERS.stranger]) {
      await asUser(who, async q => { await expectRejected(() => q(P.SET_TRACKING_DEFAULT, [STUDIO_ID, 'full'])); });
    }
  });

  it('Light shows no levels to the child; nothing is ranked against anyone else', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const [kid] = await svc(`select id from student where user_id = $1`, [AMIR]);
      const classes = (await svc(`select class_id from enrolment where student_id = $1 and status = 'active'`, [kid.id])).map((r: any) => r.class_id);
      const [{ id: skill }] = await svc(`select fs.id from framework_skill fs join skill_framework f on f.id = fs.framework_id
          join class c on c.dance_style_id = f.dance_style_id where c.id = $1 order by fs.position limit 1`, [classes[0]]);
      await svc(`update class set tracking_depth = 'full' where id = any($1::uuid[])`, [classes]);
      await q(P.ADD_GOAL, [kid.id, 'Cleaner turns', 'agreed', skill, null]).catch(async () => {
        await svc(`update student_goal set status = 'dropped' where student_id = $1`, [kid.id]);
        await q(P.ADD_GOAL, [kid.id, 'Cleaner turns', 'agreed', skill, null]);
      });
      await svc(`insert into skill_assessment (studio_id, student_id, skill_id, skill, level, assessed_on, published_at)
                 values ($1, $2, $3, 'x', 'secure', current_date, now())`, [STUDIO_ID, kid.id, skill]);
      await as(svc, AMIR);
      let w = (await q(P.NOW_WORKING_ON, [kid.id]))[0].w as P.NowWorkingOn;
      expect(w.depth).toBe('full');
      expect(w.goals.find(g => g.text === 'Cleaner turns')?.level).toBe('secure');
      await svc(`update class set tracking_depth = 'notes' where id = any($1::uuid[])`, [classes]);
      w = (await q(P.NOW_WORKING_ON, [kid.id]))[0].w;
      expect(w.depth).toBe('notes');
      expect(w.goals.find(g => g.text === 'Cleaner turns')?.level).toBeNull();
      expect(await q(P.STUDENT_SKILLS, [kid.id])).toHaveLength(0);
      // No rank, position or comparison field anywhere in what the child reads.
      expect(JSON.stringify(w)).not.toMatch(/rank|position|percentile|top_/i);
    });
  });
});

// ── SW-024 · Templates ─────────────────────────────────────────────────────
describe('SW-024 ready-made skill frameworks', () => {
  it('offers the six styles, each with its own skills', async () => {
    await asReader(USERS.teacherTap, async q => {
      const t = await q(P.TEMPLATES) as P.Template[];
      expect(t.map(x => x.style)).toEqual(['Ballet', 'Tap', 'Jazz', 'Contemporary', 'Street / Commercial', 'Musical theatre']);
      for (const x of t) expect(x.skills.length).toBeGreaterThanOrEqual(8);
    });
  });

  it('copying adds a style the school lacks; copying again changes nothing; the copy is editable', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      const [{ framework_id, added }] = await q(P.COPY_TEMPLATE, [STUDIO_ID, 'musical_theatre', null]);
      expect(added).toBeGreaterThanOrEqual(0);
      const skills = await svc(`select name, description from framework_skill where framework_id = $1 and deleted_at is null order by position`, [framework_id]);
      expect(skills.map((s: any) => s.name)).toContain('Acting through song');
      expect(skills.length).toBe(8);
      expect((await q(P.COPY_TEMPLATE, [STUDIO_ID, 'musical_theatre', null]))[0].added).toBe(0);
      expect((await svc(`select count(*)::int n from dance_style where studio_id = $1 and name = 'Musical theatre'`, [STUDIO_ID]))[0].n).toBe(1);
      // The school's own copy: rename one, and the template itself is untouched.
      const [{ id }] = await svc(`select id from framework_skill where framework_id = $1 and name = 'Singing in tune'`, [framework_id]);
      await q(P.RENAME_SKILL, [id, 'Singing']);
      expect((await q(P.TEMPLATES)).find((t: any) => t.key === 'musical_theatre').skills[0].name).toBe('Singing in tune');
    });
  });

  it('copying onto an existing style adds only the skills it lacks', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      const [{ id: tap }] = await svc(`select id from dance_style where studio_id = $1 and name = 'Tap'`, [STUDIO_ID]);
      const before = (await svc(`select count(*)::int n from framework_skill fs join skill_framework f on f.id = fs.framework_id
                                  where f.dance_style_id = $1 and fs.deleted_at is null`, [tap]))[0].n;
      const [{ added }] = await q(P.COPY_TEMPLATE, [STUDIO_ID, 'tap', tap]);
      const after = (await svc(`select count(*)::int n from framework_skill fs join skill_framework f on f.id = fs.framework_id
                                 where f.dance_style_id = $1 and fs.deleted_at is null`, [tap]))[0].n;
      expect(after).toBe(before + added);
      expect((await q(P.COPY_TEMPLATE, [STUDIO_ID, 'tap', tap]))[0].added).toBe(0);
    });
  });

  it('a new style starts from its template', async () => {
    await asUser(USERS.owner, async (_q, svc) => {
      const [{ id }] = await svc(`insert into dance_style (studio_id, name) values ($1, 'Musical Theatre Juniors') returning id`, [STUDIO_ID]);
      const names = (await svc(`select fs.name from framework_skill fs join skill_framework f on f.id = fs.framework_id where f.dance_style_id = $1`, [id]))
        .map((r: any) => r.name);
      expect(names).toContain('Stage presence');
    });
  });

  it('teachers, families and other schools cannot copy into this school', async () => {
    for (const who of [USERS.teacherTap, USERS.guardianA, KESTREL_OWNER, USERS.stranger]) {
      await asUser(who, async q => { await expectRejected(() => q(P.COPY_TEMPLATE, [STUDIO_ID, 'jazz', null])); });
    }
  });
});

// ── SW-010 · Rapid feedback ────────────────────────────────────────────────
describe('SW-010 one end-of-class feedback round', () => {
  it('the class comment reaches each present child’s family once shared, and nobody else', async () => {
    await asUser(USERS.teacherTap, async (q, svc) => {
      const { sess, present, absent } = await finishedSession(svc, CLASS.juniorTap, 2);
      await q(P.SET_SESSION_COMMENT, [sess, 'Lovely energy today. We started the new routine.']);
      expect((await q(P.SESSION_COMMENT, [sess]))[0].comment).toMatch(/new routine/);
      // A personal line for one child only.
      await q(P.SAVE_CLASS_FEEDBACK, [sess, JSON.stringify([{ student_id: present[0], going_well: ['Great focus'], work_on: [] }]), false]);

      // Draft: families see nothing yet, not even the comment.
      await as(svc, await guardianOf(svc, present[1]!));
      expect((await q(H.STUDENT_FEEDBACK)).filter((n: any) => n.class_comment)).toHaveLength(0);
      expect((await q(P.SESSION_COMMENT, [sess]))[0].comment).toBeNull();
      await expectRejected(() => q(`select * from session_feedback`));

      await as(svc, USERS.teacherTap);
      await q(P.SHARE_SESSION_FEEDBACK, [sess]);
      const notes = await svc(`select student_id, class_comment, going_well, shared_at from feedback_note where session_id = $1`, [sess]);
      expect(notes.map((n: any) => n.student_id).sort()).toEqual([...present].sort());
      expect(notes.every((n: any) => n.class_comment?.includes('new routine') && n.shared_at)).toBe(true);
      expect(notes.find((n: any) => n.student_id === present[0]).going_well).toBe('Great focus');

      // Each family sees their own child's note with the comment; the absent child's family sees none.
      await as(svc, await guardianOf(svc, present[1]!));
      const fam = (await q(H.STUDENT_FEEDBACK)).filter((n: any) => n.class_comment?.includes('new routine'));
      expect(fam.map((n: any) => n.student_id)).toEqual([present[1]]);
      const absentGuardian = await guardianOf(svc, absent) ?? USERS.stranger;
      const shared = new Set((await svc(`select family_id from student where id = any($1::uuid[])`, [present])).map((r: any) => r.family_id));
      const [{ family_id: absentFamily }] = await svc(`select family_id from student where id = $1`, [absent]);
      if (!shared.has(absentFamily)) {
        await as(svc, absentGuardian);
        expect((await q(H.STUDENT_FEEDBACK)).filter((n: any) => n.class_comment?.includes('new routine'))).toHaveLength(0);
      }
      // The notice says something real.
      const [told] = await svc(`select body from notification where kind = 'feedback_published' and href like $1 order by created_at desc limit 1`,
        [`%child=${present[1]}`]);
      expect(told.body).toMatch(/new routine/);
    });
  });

  it('other teachers, families and other schools cannot read or set the comment', async () => {
    let sess = '';
    await asUser(USERS.teacherTap, async (q, svc) => {
      sess = (await finishedSession(svc, CLASS.juniorTap, 2)).sess;
      await q(P.SET_SESSION_COMMENT, [sess, 'Staff draft']);
      for (const who of [USERS.teacherStreet, USERS.guardianA, KESTREL_OWNER, USERS.stranger]) {
        await as(svc, who);
        expect((await q(P.SESSION_COMMENT, [sess]))[0].comment).toBeNull();
        await expectRejected(() => q(P.SET_SESSION_COMMENT, [sess, 'Not mine']));
      }
    });
  });

  it('drafts are on the server, so another device picks up where the first left off', async () => {
    await asUser(USERS.teacherTap, async (q, svc) => {
      const { sess, present } = await finishedSession(svc, CLASS.juniorTap, 2);
      await q(P.SAVE_CLASS_FEEDBACK, [sess, JSON.stringify([{ student_id: present[0], going_well: ['Brilliant timing'], work_on: [],
        note: 'Half written', replace: true }]), false]);
      await q(P.SET_SESSION_COMMENT, [sess, 'Draft for everyone']);
      // "Another device": a fresh read of the same session.
      const row = (await q(P.SESSION_FEEDBACK, [sess])).find((r: any) => r.student_id === present[0]);
      expect(row).toMatchObject({ going_well_chips: ['Brilliant timing'], note: 'Half written', shared: false });
      expect((await q(P.SESSION_COMMENT, [sess]))[0].comment).toBe('Draft for everyone');
      // And it is on the teacher's list of feedback to finish.
      const todo = (await q(P.FEEDBACK_TO_FINISH)).find((r: any) => r.session_id === sess);
      expect(todo).toMatchObject({ reason: 'drafts', present: 2, written: 1, shared: 0 });
    });
  });

  it('each child’s current goal is on their line; goal met and a new goal from the same screen', async () => {
    await asUser(USERS.teacherTap, async (q, svc) => {
      const { sess, present, absent } = await finishedSession(svc, CLASS.juniorTap, 2);
      await svc(`update student_goal set status = 'dropped' where student_id = any($1::uuid[])`, [[...present, absent]]);
      const res = await classResource(svc, CLASS.juniorTap);
      const [{ id: g }] = await q(P.ADD_GOAL, [present[0], 'Clearer shuffles', 'agreed', null, res]);
      await q(P.ADD_GOAL, [absent, 'Not shown here', 'agreed', null, null]).catch(() => undefined);
      const goals = await q(P.SESSION_GOALS, [sess]);
      expect(goals.find((x: any) => x.id === g)).toMatchObject({ student_id: present[0], text: 'Clearer shuffles', resource_title: 'Shuffle practice video' });
      // Absent children are on the register too, so their goals come back; the screen lists only those present.
      await q(P.SET_GOAL, [g, 'achieved', null]);
      const [done] = await svc(`select status, achieved_at from student_goal where id = $1`, [g]);
      expect(done.status).toBe('achieved');
      expect(done.achieved_at).not.toBeNull();
      await q(P.ADD_GOAL, [present[0], 'Time step in tempo', 'agreed', null, null]);
      expect((await q(P.SESSION_GOALS, [sess])).filter((x: any) => x.student_id === present[0]).map((x: any) => x.text)).toEqual(['Time step in tempo']);
    });
  });

  it('only staff link material to a goal, and only their own school’s', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const [kid] = await svc(`select id from student where user_id = $1`, [AMIR]);
      await svc(`update student_goal set status = 'dropped' where student_id = $1`, [kid.id]);
      const res = await classResource(svc, CLASS.juniorTap);
      await as(svc, AMIR);
      const [{ id: g }] = await q(P.PROPOSE_GOAL, [kid.id, 'Higher kicks', 'proposed']);
      // A student cannot change a goal's links (no row is theirs to update) or add one with material.
      expect(await q(P.SET_GOAL_LINKS, [g, null, res])).toHaveLength(0);
      await expectRejected(() => q(P.ADD_GOAL, [kid.id, 'Sneaky link', 'proposed', null, res]));
      await as(svc, USERS.owner);
      const [{ id: other }] = await svc(`insert into resource (studio_id, kind, title) values ($1, 'video', 'Elsewhere') returning id`,
        [OTHER_STUDIOS.kestrel]);
      await expectRejected(() => q(P.SET_GOAL_LINKS, [g, null, other]));
      await q(P.SET_GOAL_LINKS, [g, null, res]);
      expect((await svc(`select resource_id from student_goal where id = $1`, [g]))[0].resource_id).toBe(res);
    });
  });

  it('a student’s reflection can name their own goal, never someone else’s', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const [kid] = await svc(`select id from student where user_id = $1`, [AMIR]);
      await svc(`update student_goal set status = 'dropped' where student_id = $1`, [kid.id]);
      const [{ id: mine }] = await q(P.ADD_GOAL, [kid.id, 'Land quietly', 'agreed', null, null]);
      const [{ id: theirs }] = await svc(`insert into student_goal (studio_id, student_id, text, status)
          select studio_id, id, 'Someone else', 'agreed' from student where id <> $1 and studio_id = $2 limit 1 returning id`, [kid.id, STUDIO_ID]);
      const [{ id: sess }] = await svc(`select a.session_id as id from attendance_record a where a.student_id = $1 and a.status in ('present','late')
          order by a.marked_at desc limit 1`, [kid.id]);
      await as(svc, AMIR);
      const [{ id: r }] = await q(P.ADD_REFLECTION, [sess, 4, 'Getting there', mine]);
      expect((await q(P.REFLECTIONS, [kid.id])).find((x: any) => x.id === r).goal).toBe('Land quietly');
      await expectRejected(() => q(P.ADD_REFLECTION, [sess, 4, 'Nope', theirs]));
    });
  });
});

// ── Proportionate reminders ────────────────────────────────────────────────
describe('feedback reminders follow the class’s tracking intensity', () => {
  it('Advanced: every class; shared feedback takes it off the list', async () => {
    await asUser(USERS.teacherTap, async (q, svc) => {
      await svc(`update class set tracking_depth = 'full' where id = $1`, [CLASS.juniorTap]);
      const { sess, present } = await finishedSession(svc, CLASS.juniorTap, 2);
      expect((await q(P.FEEDBACK_TO_FINISH)).find((r: any) => r.session_id === sess)).toMatchObject({ reason: 'due', depth: 'full', class_name: 'Junior Tap' });
      await q(P.SAVE_CLASS_FEEDBACK, [sess, JSON.stringify(present.map(id => ({ student_id: id, going_well: ['Great focus'], work_on: [] }))), false]);
      await q(P.SHARE_SESSION_FEEDBACK, [sess]);
      expect((await q(P.FEEDBACK_TO_FINISH)).find((r: any) => r.session_id === sess)).toBeUndefined();
      // Other teachers do not see it on their list.
      await as(svc, USERS.teacherStreet);
      expect((await q(P.FEEDBACK_TO_FINISH)).find((r: any) => r.class_id === CLASS.juniorTap)).toBeUndefined();
    });
  });

  it('Structured: only when nothing was shared for three weeks', async () => {
    await asUser(USERS.teacherTap, async (q, svc) => {
      await svc(`update class set tracking_depth = 'notes_skills' where id = $1`, [CLASS.juniorTap]);
      const { sess } = await finishedSession(svc, CLASS.juniorTap, 2);
      await svc(`update feedback_note set shared_at = now() - interval '30 days' where class_id = $1 and shared_at > now() - interval '21 days'`, [CLASS.juniorTap]);
      expect((await q(P.FEEDBACK_TO_FINISH)).find((r: any) => r.session_id === sess)?.reason).toBe('due');
      const [{ student_id }] = await svc(`select student_id from enrolment where class_id = $1 and status = 'active' limit 1`, [CLASS.juniorTap]);
      await svc(`insert into feedback_note (studio_id, student_id, class_id, going_well, shared_at) values ($1, $2, $3, 'Lovely', now() - interval '10 days')`,
        [STUDIO_ID, student_id, CLASS.juniorTap]);
      expect((await q(P.FEEDBACK_TO_FINISH)).find((r: any) => r.session_id === sess)).toBeUndefined();
    });
  });

  it('Light: once a term, near its end', async () => {
    await asUser(USERS.teacherTap, async (q, svc) => {
      await svc(`update class set tracking_depth = 'notes' where id = $1`, [CLASS.juniorTap]);
      await svc(`update feedback_note set shared_at = now() - interval '400 days' where class_id = $1`, [CLASS.juniorTap]);
      const { sess } = await finishedSession(svc, CLASS.juniorTap, 2);
      const [{ term_id }] = await svc(`select term_id from class where id = $1`, [CLASS.juniorTap]);
      await svc(`update term set ends_on = current_date + 60 where id = $1`, [term_id]);
      expect((await q(P.FEEDBACK_TO_FINISH)).find((r: any) => r.session_id === sess)).toBeUndefined();
      await svc(`update term set ends_on = current_date + 10 where id = $1`, [term_id]);
      expect((await q(P.FEEDBACK_TO_FINISH)).find((r: any) => r.session_id === sess)?.reason).toBe('due');
    });
  });

  it('the reminder goes once per pace, the morning after at the earliest, and not to "just registers" teachers', async () => {
    await asUser(USERS.owner, async (_q, svc) => {
      await svc(`update class set tracking_depth = 'full' where id = $1`, [CLASS.juniorTap]);
      const tap = await teacherOf(svc, CLASS.juniorTap);
      const { sess } = await finishedSession(svc, CLASS.juniorTap, 2, 1);
      // Only this session is in the week (one reminder per class per pace).
      await svc(`update class_session set status = 'cancelled' where class_id = $1 and id <> $2 and starts_at > now() - interval '8 days'`, [CLASS.juniorTap, sess]);
      const count = async () => (await svc(`select count(*)::int n from notification where kind = 'feedback_due' and user_id = $1 and href like $2`,
        [tap, `%${sess}`]))[0].n;
      // Too soon: the class finished an hour ago.
      await svc(`update class_session set starts_at = now() - interval '2 hours', ends_at = now() - interval '1 hour' where id = $1`, [sess]);
      await svc(`select app.tick_develop($1)`, [STUDIO_ID]);
      expect(await count()).toBe(0);
      await svc(`update class_session set starts_at = now() - interval '1 day', ends_at = now() - interval '1 day' + interval '45 minutes' where id = $1`, [sess]);
      await svc(`select app.tick_develop($1)`, [STUDIO_ID]);
      expect(await count()).toBe(1);
      const [n] = await svc(`select title, body from notification where kind = 'feedback_due' and user_id = $1 and href like $2`, [tap, `%${sess}`]);
      expect(n.title).toMatch(/^Feedback to finish: Junior Tap, \w{3}$/);
      await svc(`select app.tick_develop($1)`, [STUDIO_ID]);
      expect(await count()).toBe(1);                      // no nagging
      // Register-only teachers are left alone.
      await svc(`delete from feedback_reminder`);
      await svc(`update staff_member set register_only = true where user_id = $1`, [tap]);
      await svc(`delete from notification where kind = 'feedback_due'`);
      await svc(`select app.tick_develop($1)`, [STUDIO_ID]);
      expect(await count()).toBe(0);
    });
  });

  it('families and teachers cannot run the reminder pass', async () => {
    for (const who of [USERS.teacherTap, USERS.guardianA]) {
      await asUser(who, async q => { await expectRejected(() => q(`select app.tick_develop($1)`, [STUDIO_ID])); });
    }
  });
});

// ── SW-009 · Now working on ────────────────────────────────────────────────
describe('SW-009 now working on', () => {
  async function setUp(svc: Run, q: Run) {
    const [kid] = await svc(`select id, studio_id from student where user_id = $1`, [AMIR]);
    // Marcus's class (Senior Tap), so Tomasz can be "a teacher who does not teach them" once Street ends.
    const [{ class_id: cls }] = await svc(`select e.class_id from enrolment e join class c on c.id = e.class_id
        join staff_member sm on sm.id = c.teacher_id
        where e.student_id = $1 and e.status = 'active' order by (sm.user_id = $2) desc, e.class_id limit 1`, [kid.id, USERS.teacherTap]);
    const teacher = await teacherOf(svc, cls);
    await svc(`update student_goal set status = 'dropped' where student_id = $1`, [kid.id]);
    const res = await classResource(svc, cls, 'Turns at home');
    await as(svc, teacher);
    const [{ id: goal }] = await q(P.ADD_GOAL, [kid.id, 'Spot every turn', 'agreed', null, res]);
    const [{ id: sess }] = await svc(`insert into class_session (studio_id, class_id, starts_at, ends_at, status)
        values ($1, $2, now() - interval '3 hours', now() - interval '2 hours', 'scheduled') returning id`, [kid.studio_id, cls]);
    await svc(`insert into attendance_record (studio_id, session_id, student_id, status, marked_at) values ($1, $2, $3, 'present', now())`,
      [kid.studio_id, sess, kid.id]);
    await q(P.SAVE_CLASS_FEEDBACK, [sess, JSON.stringify([{ student_id: kid.id, going_well: ['Great focus'], work_on: ['Spotting in turns'],
      work_on_resource_id: res }]), true]);
    await q(P.SHARE_SESSION_FEEDBACK, [sess]);
    await as(svc, AMIR);
    await q(`select app.log_practice($1, 20, 'turns', current_date)`, [kid.id]);
    return { kid: kid.id as string, cls: cls as string, goal: goal as string, res, teacher };
  }

  it('the student sees their goal, the latest feedback, material, practice and the next review', async () => {
    await asUser(AMIR, async (q, svc) => {
      const { kid, goal, res } = await setUp(svc, q);
      const w = (await q(P.NOW_WORKING_ON, [kid]))[0].w as P.NowWorkingOn;
      expect(w.goals.map(g => g.id)).toEqual([goal]);
      expect(w.goals[0]!.resource).toMatchObject({ id: res, title: 'Turns at home' });
      expect(w.feedback).toMatchObject({ going_well: 'Great focus', work_on: 'Spotting in turns' });
      expect(w.feedback!.resource?.id).toBe(res);
      expect(w.practice.week_minutes).toBeGreaterThanOrEqual(20);
      expect(w.practice.streak).toBeGreaterThanOrEqual(1);
      expect(w.practice.recent[0]).toMatchObject({ minutes: 20, what: 'turns' });
      expect(w).toHaveProperty('next_class');
      expect(w).toHaveProperty('next_report');
    });
  });

  it('a guardian sees the same for their child; drafts and proposals stay out of it', async () => {
    await asUser(AMIR, async (q, svc) => {
      const { kid, goal } = await setUp(svc, q);
      // A draft written afterwards is not "the latest feedback" for the family.
      await svc(`insert into feedback_note (studio_id, student_id, going_well) select studio_id, id, 'DRAFT ONLY' from student where id = $1`, [kid]);
      await as(svc, await guardianOf(svc, kid));
      const w = (await q(P.NOW_WORKING_ON, [kid]))[0].w as P.NowWorkingOn;
      expect(w.goals.map(g => g.id)).toEqual([goal]);
      expect(w.feedback?.going_well).toBe('Great focus');
      expect(JSON.stringify(w)).not.toMatch(/DRAFT ONLY|private_note/);
    });
  });

  it('other families, other teachers, other schools and strangers see nothing', async () => {
    await asUser(AMIR, async (q, svc) => {
      const { kid, cls } = await setUp(svc, q);
      await svc(`update enrolment set status = 'left', ended_on = current_date where student_id = $1 and class_id <> $2
                   and class_id in (select c.id from class c join staff_member sm on sm.id = c.teacher_id where sm.user_id = $3)`,
        [kid, cls, USERS.teacherStreet]);
      for (const who of [await otherGuardian(svc, kid), USERS.teacherStreet, KESTREL_OWNER, USERS.stranger]) {
        await as(svc, who);
        expect((await q(P.NOW_WORKING_ON, [kid]))[0].w).toBeNull();
        expect((await q(P.DEV_SUMMARY, [kid, null]))[0].s).toBeNull();
        expect(await q(`select * from app.student_next($1)`, [kid])).toHaveLength(0);
      }
    });
  });

  it('history stays when the child moves class', async () => {
    await asUser(AMIR, async (q, svc) => {
      const { kid, cls, goal } = await setUp(svc, q);
      const [{ id: other }] = await svc(`select c.id from class c where c.studio_id = (select studio_id from student where id = $1)
          and c.deleted_at is null and c.id not in (select class_id from enrolment where student_id = $1) and c.teacher_id is not null limit 1`, [kid]);
      await svc(`update enrolment set status = 'left', ended_on = current_date where student_id = $1 and class_id = $2`, [kid, cls]);
      await svc(`insert into enrolment (studio_id, class_id, student_id, status, started_on) select studio_id, $2, id, 'active', current_date from student where id = $1`,
        [kid, other]);
      for (const who of [AMIR, await guardianOf(svc, kid), await teacherOf(svc, other)]) {
        await as(svc, who);
        const w = (await q(P.NOW_WORKING_ON, [kid]))[0].w as P.NowWorkingOn;
        expect(w.goals.map(g => g.id)).toContain(goal);
        expect(w.feedback?.going_well).toBe('Great focus');
      }
      await as(svc, AMIR);
      expect((await q(H.STUDENT_FEEDBACK)).some((n: any) => n.going_well === 'Great focus')).toBe(true);
    });
  });
});

// ── SW-022 · Development summary ───────────────────────────────────────────
describe('SW-022 a personalised term summary', () => {
  it('goals met, published levels, shared highlights and practice, for the term', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const [kid] = await svc(`select id, studio_id from student where user_id = $1`, [AMIR]);
      const classes = (await svc(`select class_id from enrolment where student_id = $1 and status = 'active'`, [kid.id])).map((r: any) => r.class_id);
      await svc(`update class set tracking_depth = 'full' where id = any($1::uuid[])`, [classes]);
      await svc(`update student_goal set status = 'dropped' where student_id = $1`, [kid.id]);
      const [{ id: g }] = await q(P.ADD_GOAL, [kid.id, 'Remember the routine', 'agreed', null, null]);
      await q(P.SET_GOAL, [g, 'achieved', null]);
      const [{ id: skill }] = await svc(`select fs.id from framework_skill fs join skill_framework f on f.id = fs.framework_id
          join class c on c.dance_style_id = f.dance_style_id where c.id = $1 order by fs.position limit 1`, [classes[0]]);
      await svc(`insert into skill_assessment (studio_id, student_id, skill_id, skill, level, assessed_on, published_at) values
                 ($1, $2, $3, 'x', 'developing', current_date - 200, now()), ($1, $2, $3, 'x', 'mastered', current_date, now())`, [kid.studio_id, kid.id, skill]);
      await svc(`insert into skill_assessment (studio_id, student_id, skill_id, skill, level, assessed_on, published_at) values
                 ($1, $2, $3, 'x', 'not_started', current_date, null)`, [kid.studio_id, kid.id,
        (await svc(`select fs.id from framework_skill fs join skill_framework f on f.id = fs.framework_id
            join class c on c.dance_style_id = f.dance_style_id where c.id = $1 order by fs.position offset 1 limit 1`, [classes[0]]))[0].id]);
      await svc(`insert into feedback_note (studio_id, student_id, class_id, going_well, shared_at) values ($1, $2, $3, 'A real highlight', now()),
                 ($1, $2, $3, 'Unshared draft', null)`, [kid.studio_id, kid.id, classes[0]]);

      for (const who of [AMIR, await guardianOf(svc, kid.id), USERS.owner]) {
        await as(svc, who);
        const s = (await q(P.DEV_SUMMARY, [kid.id, null]))[0].s as P.DevSummary;
        expect(s.student.id).toBe(kid.id);
        expect(s.goals_met.map(x => x.text)).toContain('Remember the routine');
        expect(s.highlights.map(h => h.text)).toContain('A real highlight');
        expect(JSON.stringify(s)).not.toMatch(/Unshared draft/);
        const k = s.skills.find(x => x.level === 'mastered');
        expect(k).toBeTruthy();
        expect(s.skills.some(x => x.level === 'not_started')).toBe(false);   // a draft level stays out
        expect(s.attendance.of).toBeGreaterThan(0);
        expect(s.practice).toHaveProperty('streak');
      }
      // Light: no levels on the page.
      await svc(`update class set tracking_depth = 'notes' where id = any($1::uuid[])`, [classes]);
      await as(svc, await guardianOf(svc, kid.id));
      expect(((await q(P.DEV_SUMMARY, [kid.id, null]))[0].s as P.DevSummary).skills).toHaveLength(0);
    });
  });

  it('a teacher generates it for their own pupils, for a chosen term', async () => {
    await asUser(USERS.teacherTap, async (q, svc) => {
      const [{ student_id }] = await svc(`select student_id from enrolment where class_id = $1 and status = 'active' limit 1`, [CLASS.juniorTap]);
      const terms = await q(P.TERMS);
      expect(terms.length).toBeGreaterThan(0);
      const s = (await q(P.DEV_SUMMARY, [student_id, terms[0].id]))[0].s as P.DevSummary;
      expect(s.term.id).toBe(terms[0].id);
    });
  });
});

describe('a teacher’s private note (0084)', () => {
  it('nobody signed in can read it back — not the family, the student or staff — while shared feedback still reads', async () => {
    const { asUser: as2, USERS: U, expectRejected: rej } = await import('./helpers');
    await as2(U.guardianA, async (q, svc) => {
      const [n] = await svc(`select f.id from feedback_note f join student s on s.id = f.student_id
          where s.family_id = (select family_id from guardian where user_id = $1 limit 1) and f.shared_at is not null
            and f.deleted_at is null limit 1`, [U.guardianA]);
      await svc(`update feedback_note set private_note = 'Staff only: talk to mum about fees' where id = $1`, [n.id]);
      expect(await q(`select headline from feedback_note where id = $1`, [n.id])).toHaveLength(1);
      expect(await rej(() => q(`select private_note from feedback_note where id = $1`, [n.id]))).toMatch(/permission denied/);
      expect(await rej(() => q(`select * from feedback_note where id = $1`, [n.id]))).toMatch(/permission denied/);
    });
    await as2(U.teacherTap, async q => {
      expect(await rej(() => q(`select private_note from feedback_note limit 1`))).toMatch(/permission denied/);
    });
  });
});
