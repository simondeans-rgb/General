import { beforeAll, afterAll, describe, expect, it } from 'vitest';
import { asReader, asUser, closeDb, commitService, db, expectRejected, rebuild, USERS, STUDIO_ID, FAMILY, CLASS, type Q } from './helpers';

/*
 * SW-001 / SW-002 — school isolation, checked exhaustively rather than by
 * example. A second school (B) is created with its own owner, administrator,
 * teacher, parent and student. Then:
 *
 *  1. For EVERY table in the public schema, each of B's people (and an
 *     anonymous caller) reads none of the rows that existed before B did —
 *     that is, nothing of school A or of any other school.
 *  2. Representative writes against A's rows are refused or reach nothing.
 *  3. EVERY security-definer function in schema app that takes a uuid and
 *     that signed-in users may call is called by B's owner and by an
 *     anonymous caller with school A's ids. Each must refuse, or return
 *     nothing and change nothing. The few that answer are listed below with
 *     the reason that is acceptable.
 */

const B = {
  studio: 'b0000000-0000-4000-8000-000000000001',
  owner: 'b0000000-0000-4000-8000-0000000000a1',
  admin: 'b0000000-0000-4000-8000-0000000000a2',
  teacher: 'b0000000-0000-4000-8000-0000000000a3',
  guardian: 'b0000000-0000-4000-8000-0000000000a4',
  student: 'b0000000-0000-4000-8000-0000000000a5',
  family: 'b0000000-0000-4000-8000-0000000000f1',
  kid: 'b0000000-0000-4000-8000-0000000000c1',
  staff: 'b0000000-0000-4000-8000-0000000000d1',
  term: 'b0000000-0000-4000-8000-0000000000e1',
  location: 'b0000000-0000-4000-8000-0000000000e2',
  class: 'b0000000-0000-4000-8000-0000000000e3',
  session: 'b0000000-0000-4000-8000-0000000000e4',
};
const ROLES: [string, string | null][] = [
  ['owner', B.owner], ['admin', B.admin], ['teacher', B.teacher], ['guardian', B.guardian], ['student', B.student], ['anonymous', null],
];

/** Rows that existed before school B: table -> set of primary keys. */
const before = new Map<string, Set<string>>();
const pkExpr = new Map<string, string>();

beforeAll(async () => {
  await rebuild();
  const c = await db();
  const tables = (await c.query(`
    select c.relname as t, string_agg(quote_ident(a.attname), ', ' order by array_position(i.indkey, a.attnum)) as pk
      from pg_class c join pg_namespace n on n.oid = c.relnamespace and n.nspname = 'public'
      join pg_index i on i.indrelid = c.oid and i.indisprimary
      join pg_attribute a on a.attrelid = c.oid and a.attnum = any(i.indkey)
     where c.relkind = 'r' group by c.relname order by c.relname`)).rows as { t: string; pk: string }[];
  for (const { t, pk } of tables) {
    const e = `md5(row(${pk})::text)`;
    pkExpr.set(t, e);
    before.set(t, new Set((await c.query(`select ${e} as k from public.${t}`)).rows.map(r => r.k)));
  }
  // School B, as a signup and the office would make it.
  await commitService(`
    insert into studio (id, name, slug) values ('${B.studio}', 'Second School', 'second-school');
    insert into user_account (id, email, full_name, phone) values
      ('${B.owner}', 'owner@second.example', 'B Owner', null), ('${B.admin}', 'admin@second.example', 'B Admin', null),
      ('${B.teacher}', 'teacher@second.example', 'B Teacher', null), ('${B.guardian}', 'parent@second.example', 'B Parent', '07700900999'),
      ('${B.student}', 'student@second.example', 'B Student', null);
    insert into membership (user_id, studio_id, role) values
      ('${B.owner}', '${B.studio}', 'owner'), ('${B.admin}', '${B.studio}', 'admin'), ('${B.teacher}', '${B.studio}', 'teacher'),
      ('${B.guardian}', '${B.studio}', 'guardian'), ('${B.student}', '${B.studio}', 'student');
    insert into staff_member (id, studio_id, user_id, display_name) values ('${B.staff}', '${B.studio}', '${B.teacher}', 'B Teacher');
    insert into term (id, studio_id, name, starts_on, ends_on) values ('${B.term}', '${B.studio}', 'Term', current_date - 30, current_date + 60);
    insert into location (id, studio_id, name) values ('${B.location}', '${B.studio}', 'Hall');
    insert into class (id, studio_id, term_id, location_id, name, day_of_week, start_time, duration_min, capacity, teacher_id)
      values ('${B.class}', '${B.studio}', '${B.term}', '${B.location}', 'B Ballet', 2, '17:00', 45, 12, '${B.staff}');
    insert into class_session (id, studio_id, class_id, starts_at, ends_at)
      values ('${B.session}', '${B.studio}', '${B.class}', now() + interval '2 days', now() + interval '2 days 45 minutes');
    insert into family (id, studio_id, name) values ('${B.family}', '${B.studio}', 'B family');
    insert into guardian (studio_id, family_id, user_id, full_name, email, is_primary) values
      ('${B.studio}', '${B.family}', '${B.guardian}', 'B Parent', 'parent@second.example', true);
    insert into student (id, studio_id, family_id, first_name, last_name, date_of_birth, user_id, login_enabled, login_approved_by)
      values ('${B.kid}', '${B.studio}', '${B.family}', 'Bea', 'Student', current_date - interval '15 years', '${B.student}', true, '${B.guardian}');
    insert into enrolment (studio_id, class_id, student_id, status) values ('${B.studio}', '${B.class}', '${B.kid}', 'active');
  `);
}, 120_000);
afterAll(async () => { await closeDb(); });

/** Global reference rows that everyone may read, and why. */
const SHARED: Record<string, string> = {
  plan: 'the price list of Swayvo plans, the same for every school',
  framework_template: 'Swayvo’s starter skill lists per dance style, the same for every school (0078)',
};

describe('every table, every role of another school (SW-002)', () => {
  it('school B reads none of school A’s rows, in any table', async () => {
    const leaks: string[] = [];
    for (const [role, user] of ROLES) {
      await asReader(user, async q => {
        for (const [t, e] of pkExpr) {
          if (SHARED[t]) continue;
          let rows: { k: string }[];
          try { rows = await q(`select ${e} as k from public.${t}`); }
          catch (err) {
            if (/permission denied/.test(String(err))) continue;   // no access at all: nothing read
            throw err;
          }
          const seen = rows.filter(r => before.get(t)!.has(r.k)).length;
          if (seen) leaks.push(`${role} reads ${seen} row(s) of ${t}`);
        }
      });
    }
    expect(leaks).toEqual([]);
  }, 120_000);

  it('the check covers every table, and every table has row level security forced on', async () => {
    await asUser(null, async (_q, svc) => {
      const t = await svc(`select c.relname, c.relrowsecurity, c.relforcerowsecurity from pg_class c
                            join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relkind = 'r'`);
      expect(t.length).toBe(pkExpr.size);
      expect(t.filter((r: any) => !r.relrowsecurity).map((r: any) => r.relname)).toEqual([]);
      expect(t.filter((r: any) => !r.relforcerowsecurity).map((r: any) => r.relname)).toEqual([]);
    });
  });

  it('school B still sees its own rows (the check is not vacuous)', async () => {
    await asReader(B.owner, async q => {
      expect(await q(`select id from student`)).toEqual([{ id: B.kid }]);
      expect(await q(`select id from class`)).toEqual([{ id: B.class }]);
    });
    await asReader(B.guardian, async q => { expect(await q(`select id from student`)).toEqual([{ id: B.kid }]); });
    await asReader(B.teacher, async q => { expect((await q(`select id from class_session`)).map((r: any) => r.id)).toContain(B.session); });
  });
});

describe('writes into another school are refused (SW-001)', () => {
  it('updates and deletes on school A’s rows reach nothing; inserts naming school A are refused', async () => {
    for (const user of [B.owner, B.admin, B.teacher, B.guardian, B.student]) {
      await asUser(user, async (q, svc) => {
        for (const [t, where] of [['student', `family_id = '${FAMILY.a}'`], ['family', `id = '${FAMILY.a}'`], ['class', `id = '${CLASS.juniorTap}'`],
                                  ['invoice', `studio_id = '${STUDIO_ID}'`], ['medical_record', 'true'], ['communication', `studio_id = '${STUDIO_ID}'`],
                                  ['attendance_record', 'true'], ['membership', `studio_id = '${STUDIO_ID}'`], ['studio', `id = '${STUDIO_ID}'`]]) {
          const col = t === 'studio' ? 'name' : t === 'membership' ? 'updated_at' : 'updated_at';
          const val = t === 'studio' ? `'Taken'` : 'now()';
          const u = await q(`update ${t} set ${col} = ${val} where ${where} returning 1`).catch(e => String(e));
          expect(Array.isArray(u) ? u.length : 0, `${user} updated ${t}`).toBe(0);
          const d = await q(`delete from ${t} where ${where} returning 1`).catch(e => String(e));
          expect(Array.isArray(d) ? d.length : 0, `${user} deleted ${t}`).toBe(0);
        }
        await expectRejected(() => q(`insert into family (studio_id, name) values ($1, 'Planted')`, [STUDIO_ID]));
        await expectRejected(() => q(`insert into student (studio_id, family_id, first_name, last_name, date_of_birth) values ($1, $2, 'P', 'Q', '2015-01-01')`, [STUDIO_ID, FAMILY.a]));
        await expectRejected(() => q(`insert into membership (user_id, studio_id, role) values ($1, $2, 'owner')`, [user, STUDIO_ID]));
        await expectRejected(() => q(`insert into communication (studio_id, kind, family_id, body) values ($1, 'direct', $2, 'hi')`, [STUDIO_ID, FAMILY.a]));
        // A row claimed for B but pointing at A's family is refused or rehomed to A's school (and so not writable).
        await q(`insert into student (studio_id, family_id, first_name, last_name, date_of_birth) values ($1, $2, 'P', 'Q', '2015-01-01')`, [B.studio, FAMILY.a])
          .then(async () => { expect((await svc(`select studio_id from student where first_name = 'P' and last_name = 'Q'`))[0]?.studio_id).not.toBe(STUDIO_ID); })
          .catch(() => undefined);
      });
    }
  }, 60_000);

  it('the main office actions with school A’s ids are refused for school B’s owner', async () => {
    await asUser(B.owner, async (q, svc) => {
      const [s] = await svc(`select id from class_session where studio_id = $1 and starts_at > now() and status <> 'cancelled' limit 1`, [STUDIO_ID]);
      const [inv] = await svc(`select id from invoice where studio_id = $1 limit 1`, [STUDIO_ID]);
      const [pay] = await svc(`select id from payment where studio_id = $1 and succeeded_at is not null limit 1`, [STUDIO_ID]);
      const [kid] = await svc(`select id from student where family_id = $1 limit 1`, [FAMILY.a]);
      for (const [sql, params] of [
        [`select app.cancel_session($1, 'x')`, [s.id]],
        [`select app.move_session($1, now() + interval '3 days')`, [s.id]],
        [`select app.refund_payment($1, 100, 'x', 'cash')`, [pay.id]],
        [`select app.add_family_credit($1, 1000, 'x')`, [FAMILY.a]],
        [`select app.set_student_login($1, true)`, [kid.id]],
        [`select app.set_guardian_access((select id from guardian where family_id = $1 limit 1), '{}'::jsonb, 'x')`, [FAMILY.a]],
        [`select app.create_invitation($1, 'x@example.com', 'admin', 'X')`, [STUDIO_ID]],
        [`select app.remove_member((select id from membership where studio_id = $1 and role = 'admin' limit 1))`, [STUDIO_ID]],
        [`select app.remind_unread((select id from communication where studio_id = $1 limit 1))`, [STUDIO_ID]],
        [`select app.message_reach((select id from communication where studio_id = $1 limit 1))`, [STUDIO_ID]],
        [`select app.resend_delivery(gen_random_uuid())`, []],
        [`select app.soft_delete('family', $1)`, [FAMILY.a]],
        [`select app.soft_delete('student', $1)`, [kid.id]],
        [`select app.retire_setup('location', (select id from location where studio_id = $1 limit 1))`, [STUDIO_ID]],
        [`select app.log_practice($1, 20)`, [kid.id]],
        [`select app.generate_class_sessions($1)`, [CLASS.juniorTap]],
      ] as [string, unknown[]][]) {
        const w0 = (await q(WRITES))[0].n;
        const out = await q(sql, params).then(r => r, e => String(e));
        const w1 = (await q(WRITES))[0].n;
        if (typeof out === 'string') expect(out, sql).toMatch(/FORBIDDEN|NOT_FOUND|permission denied|insufficient|not found|does not exist|INVALID/i);
        else expect(Number(w1) - Number(w0), `${sql} wrote for school B`).toBe(0);
      }
    });
  });
});

/* ── Every security-definer function in app that takes a uuid ───────────── */

type Fn = { sig: string; name: string; args: string[]; names: string[]; returns: string; retset: boolean;
            authenticated: boolean; anon: boolean };

/** A school A id for an argument, from its name. */
async function idFor(svc: Q, name: string, cache: Map<string, string>): Promise<string> {
  const n = name.replace(/^p_/, '');
  const table: Record<string, string> = {
    studio: 'studio', school: 'studio', session: 'class_session', class: 'class', from_class: 'class', to_class: 'class',
    student: 'student', child: 'student', kid: 'student', family: 'family', guardian: 'guardian', invoice: 'invoice',
    payment: 'payment', comm: 'communication', communication: 'communication', message: 'communication', reply_to: 'communication',
    request: 'studio_request', enquiry: 'enquiry', trial: 'trial', event: 'studio_event', teacher: 'staff_member', staff: 'staff_member',
    member: 'membership', membership: 'membership', user: 'user_account', term: 'term', location: 'location', room: 'room',
    record: 'medical_record', contact: 'emergency_contact', template: 'communication_template', rule: 'automation_rule',
    offer: 'makeup_offer', report: 'absence_report', concern: 'safeguarding_concern', round: 'reenrolment_round',
    entry: 'event_entry', style: 'dance_style', skill: 'framework_skill', resource: 'resource', production: 'production',
    plan: 'billing_plan', discount: 'discount', item: 'invoice_item', exam: 'exam_session', note: 'notification',
    thread: 'communication', outbound: 'outbound_message', invitation: 'studio_invitation', grant: 'support_access_grant',
  };
  const key = Object.keys(table).find(k => n === k || n === `${k}_id` || n.startsWith(`${k}_`) || n.endsWith(`_${k}`));
  let t = key ? table[key]! : n;
  const exists = (await svc(`select 1 from pg_tables where schemaname = 'public' and tablename = $1`, [t])).length > 0;
  if (!exists) t = 'studio';
  if (cache.has(t)) return cache.get(t)!;
  const hasStudio = (await svc(`select 1 from information_schema.columns where table_schema = 'public' and table_name = $1 and column_name = 'studio_id'`, [t])).length > 0;
  const [r] = t === 'studio' ? [{ id: STUDIO_ID }]
    : t === 'user_account' ? [{ id: USERS.guardianA }]
    : await svc(`select id::text as id from public.${t} ${hasStudio ? `where studio_id = '${STUDIO_ID}'` : ''} order by 1 limit 1`);
  const id = r?.id ?? STUDIO_ID;
  cache.set(t, id);
  return id;
}

/** Text arguments that must be a real choice to get past validation to the access check. */
const TEXT_ARG: Record<string, string> = { p_table: 'family', 'retire_setup.p_table': 'location', p_status: 'attended', p_how: 'phoned', p_event: 'delivered' };

async function valueFor(svc: Q, type: string, name: string, cache: Map<string, string>, fn = ''): Promise<string> {
  const text = TEXT_ARG[`${fn}.${name}`] ?? TEXT_ARG[name];
  if (type === 'text' && text) return `'${text}'`;
  if (type === 'uuid') return `'${await idFor(svc, name, cache)}'::uuid`;
  if (type === 'uuid[]') return `array['${await idFor(svc, name.replace(/s$/, ''), cache)}'::uuid]`;
  const enumLabel = (await svc(`select e.enumlabel from pg_enum e join pg_type t on t.oid = e.enumtypid where t.typname = $1 order by e.enumsortorder limit 1`, [type.replace(/^public\./, '')]))[0]?.enumlabel;
  if (enumLabel) return `'${enumLabel}'::${type}`;
  const simple: Record<string, string> = {
    text: `'x'`, 'text[]': `array['x']`, integer: '1', smallint: '1', bigint: '100', numeric: '1', boolean: 'true',
    date: 'current_date + 1', 'timestamp with time zone': `now() + interval '1 day'`, 'time without time zone': `'10:00'::time`,
    jsonb: `'{}'::jsonb`, json: `'{}'::json`, interval: `interval '1 hour'`, 'date[]': 'array[current_date]', 'integer[]': 'array[1]',
    'jsonb[]': `array['{}'::jsonb]`, 'smallint[]': 'array[1::smallint]',
  };
  return simple[type] ?? 'null';
}

/** Rows written, excluding logs of the attempt itself. */
const WRITES = `select coalesce(sum(n_tup_ins + n_tup_upd + n_tup_del), 0)::bigint n from pg_stat_xact_user_tables
                 where schemaname = 'public' and relname not in ('audit_log', 'access_log', 'sensitive_access_log')`;

/*
 * Functions that do answer school B's owner (or an anonymous caller) when
 * given school A's ids, and why that is acceptable. Each says only something
 * public, or something the caller already knows. Anything else must refuse
 * or return nothing.
 */
const ANSWERS: Record<string, string> = {
  'app.has_role(uuid,app_role[])': 'whether the caller holds a role there: false',
  'app.is_admin(uuid)': 'about the caller: false', 'app.is_staff(uuid)': 'about the caller: false',
  'app.studio_writable(uuid)': 'whether a school is open for changes: no personal data',
  'app.in_scope(uuid)': 'about the caller’s chosen school',
  'app.wants(uuid,text,text)': 'a yes/no notification preference, default yes; no detail',
  'app.kind_priority(text)': 'constant', 'app.class_band(uuid)': 'an age band label for a class',
  'app.drop_in_sessions(uuid,integer)': 'the public timetable of bookable drop-in classes (not private ones), the same as /join shows anyone',
  'app.default_class_depth(uuid)': 'a class’s tracking level (Light, Structured, Advanced) from its age band; no personal data',
  'app.student_depth(uuid)': 'the tracking level that applies to a child: one word, no personal data',
  'app.current_term_start(uuid)': 'a term start date, as on the public timetable',
  'app.class_enrolled_count(uuid)': 'a head count, shown on the public timetable as places left',
  'app.class_waitlist_count(uuid)': 'a head count, shown on the public timetable',
  'app.session_label(uuid)': 'a class name and time, as on the public timetable',
  'app.check_class_age(uuid,date,date,text,boolean)': 'the class age rule, as on the public timetable',
  'app.style_depth(uuid,uuid)': 'a school’s progress setting for a dance style: no personal data',
  'app.class_depth(uuid)': 'a school’s progress setting for a class: no personal data',
  'app.skills_tracked(uuid)': 'whether a class tracks skills: no personal data',
  'app.plan_student_count(uuid)': 'a count used for plan limits',
  'app.student_on_plan(uuid)': 'a yes/no used for plan limits',
  'app.admin_scope(uuid)': 'about the caller: none', 'app.is_scoped_admin(uuid)': 'about the caller: false',
  'app.is_student_staff(uuid)': 'about the caller',
  'app.class_free_places(uuid)': 'places left in a class, as on the public timetable',
  'app.class_open_to_family(uuid)': 'whether a class takes bookings, as on the public timetable',
  'app.session_taken(uuid)': 'places taken in a session, as on the public timetable',
  'app.register_window(uuid)': 'when a register opens and closes: school settings, no personal data',
  'app.session_access(uuid)': 'whether the caller may take a register: "not yours"',
  'app.resource_family_visible(uuid)': 'whether a resource may be shown to families: yes/no, no content',
  'app.split_feedback(uuid,text)': 'splits the caller’s own text against chip labels', 'app.tickets_left(uuid)': 'tickets left for a show, as on its public page',
};

describe('"only the sender or the office" holds for someone not signed in (SW-001)', () => {
  it('who has read a message, and reminders on it, are refused', async () => {
    await asUser(null, async (q, svc) => {
      const [c] = await svc(`select id from communication where studio_id = $1 and kind = 'direct' and not inbound and deleted_at is null limit 1`, [STUDIO_ID]);
      for (const sql of ['select * from app.message_reach($1)', 'select app.remind_unread($1)', 'select * from app.message_delivery($1)']) {
        expect(await expectRejected(() => q(sql, [c.id])), sql).toMatch(/FORBIDDEN/);
      }
    });
  });

  it('a family’s credit and balance are not readable by anyone outside it', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      await q(`select app.add_family_credit($1, 2500, 'Refund for a missed class')`, [FAMILY.a]);
      expect((await q(`select app.family_available_credit($1) as n`, [FAMILY.a]))[0].n).toBe('2500');   // the office sees it
      for (const user of [null, B.owner, B.guardian, USERS.guardianB]) {
        await svc(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify(user ? { sub: user, role: 'authenticated' } : { role: 'anon' })]);
        expect((await q(`select app.family_available_credit($1) as n`, [FAMILY.a]))[0].n, String(user)).toBe('0');
        expect(await expectRejected(() => q(`select app.family_owed($1)`, [FAMILY.a]))).toMatch(/permission denied/);
      }
      await svc(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: USERS.guardianA, role: 'authenticated' })]);
      expect((await q(`select app.family_available_credit($1) as n`, [FAMILY.a]))[0].n).toBe('2500');   // and the family itself
    });
  });
});

describe('every security-definer function that takes a uuid (SW-001)', () => {
  let fns: Fn[] = [];
  beforeAll(async () => {
    const c = await db();
    fns = (await c.query(`
      select p.oid::regprocedure::text as sig, p.proname as name, p.proretset as retset,
             coalesce((select array_agg(format_type(t, null) order by o) from unnest(p.proargtypes) with ordinality u(t, o)), '{}') as args,
             coalesce(p.proargnames, '{}') as names, format_type(p.prorettype, null) as returns,
             has_function_privilege('authenticated', p.oid, 'execute') as authenticated,
             has_function_privilege('anon', p.oid, 'execute') as anon
        from pg_proc p join pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'app' and p.prosecdef and 'uuid'::regtype = any(p.proargtypes::regtype[])
         and format_type(p.prorettype, null) <> 'trigger'
       order by 1`)).rows;
  });

  for (const [who, user] of [['school B’s owner', B.owner], ['school B’s teacher', B.teacher], ['school B’s parent', B.guardian],
                             ['school B’s student', B.student], ['an anonymous caller', null]] as const) {
    it(`each refuses ${who}, or answers nothing and changes nothing, given school A’s ids`, async () => {
      const problems: string[] = [];
      const answered: string[] = [];
      for (const f of fns) {
        // The app runs a signed-out visitor as `authenticated` with no user
        // (src/lib/db/client.ts), so every function signed-in users may call
        // is tried for them too.
        if (!f.authenticated) continue;
        await asUser(user, async (q, svc) => {
          const cache = new Map<string, string>();
          const vals: string[] = [];
          for (let i = 0; i < f.args.length; i++) vals.push(await valueFor(svc, f.args[i]!, f.names[i] ?? '', cache, f.name));
          const call = f.retset || f.returns === 'record' ? `select count(*)::int as n from app.${f.name}(${vals.join(', ')}) x`
            : `select app.${f.name}(${vals.join(', ')}) as v`;
          const w0 = (await q(WRITES))[0].n;
          let out: any[] | null = null; let err = '';
          try { out = await q(call); } catch (e) { err = String(e); }
          const w1 = (await q(WRITES))[0].n;
          if (err && !/FORBIDDEN|NOT_FOUND|INVALID|insufficient_privilege|permission denied|not allowed|sign in|not found|no_data|does not exist|violates|null value|invalid input|cannot|must|only|not a member|not yours/i.test(err)) {
            problems.push(`${f.sig}: unexpected error ${err.slice(0, 120)}`);
          }
          if (!err && Number(w1) > Number(w0)) problems.push(`${f.sig}: wrote ${Number(w1) - Number(w0)} row(s) for ${who}`);
          if (!err && out) {
            const r = out[0];
            const empty = f.retset || f.returns === 'record' ? r.n === 0
              : r.v === null || r.v === false || r.v === 0 || r.v === '' || f.returns === 'void'
                || (Array.isArray(r.v) && r.v.length === 0) || (typeof r.v === 'object' && r.v && Object.keys(r.v).length === 0);
            if (!empty) answered.push(f.sig);
          }
        });
      }
      const unexplained = answered.filter(s => !ANSWERS[s]);
      expect(problems).toEqual([]);
      expect(unexplained).toEqual([]);
    }, 300_000);
  }

  it('functions that only triggers and the scheduler use are not callable by signed-in users', async () => {
    const internal = /^(notify_user|notify_admins|notify_family|notify_user_full|notify_family_full|announce_session|ensure_young_chips|delivery_receipt|outbound_result|claim_outbound|after_quiet|delivery_email|delivery_phone|delivery_text|broadcast_user_ids|push_keys)$/;
    expect(fns.filter(f => internal.test(f.name) && (f.authenticated || f.anon)).map(f => f.sig)).toEqual([]);
  });
});
