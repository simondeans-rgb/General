import { NORTHSTAR_LOGO } from './logos';
/**
 * Demo data for Northstar Dance Academy.
 *
 * Two deliberate choices:
 *  - identifiers are deterministic, so tests can reference a known family and
 *    the browser demo reseeds to an identical state;
 *  - dates are generated relative to "today", so the studio is always
 *    mid-term. A demo seeded with fixed dates looks abandoned within a month.
 */

import { uid, NS, STUDIO_ID, OTHER_STUDIOS } from './ids';
export { uid, NS, STUDIO_ID, OTHER_STUDIOS };

const q = (v: unknown): string => {
  if (v === null || v === undefined) return 'null';
  if (typeof v === 'number') return String(v);
  if (typeof v === 'boolean') return v ? 'true' : 'false';
  return `'${String(v).replace(/'/g, "''")}'`;
};
const row = (vals: unknown[]) => `(${vals.map(q).join(',')})`;
const iso = (d: Date) => d.toISOString().slice(0, 10);
const addDays = (d: Date, n: number) => {
  const x = new Date(d); x.setUTCDate(x.getUTCDate() + n); return x;
};

export type SeedOptions = { today?: Date };

export function buildSeedSql({ today = new Date() }: SeedOptions = {}): string {
  const base = new Date(Date.UTC(today.getUTCFullYear(), today.getUTCMonth(), today.getUTCDate()));
  const termStart = addDays(base, -42);
  const termEnd = addDays(base, 56);
  const breakStart = addDays(base, 21);
  const out: string[] = [];
  const push = (s: string) => out.push(s);

  // ── Studio, locations, rooms ─────────────────────────────────────────────
  push(`insert into studio (id,name,slug,timezone,currency,brand_hue,contact_email,contact_phone,onboarding_step,onboarded_at) values
    ${row([STUDIO_ID, 'Northstar Dance Academy', 'northstar', 'Europe/London', 'GBP', 265,
           'hello@northstardance.example', '020 8555 0142', 10, new Date().toISOString()])};`);

  const LOC = { greenwich: uid(NS.location, 1), blackheath: uid(NS.location, 2) };
  push(`insert into location (id,studio_id,name,address_line1,city,postcode) values
    ${row([LOC.greenwich, STUDIO_ID, 'Greenwich Studio', '14 Creek Road', 'London', 'SE8 3BU'])},
    ${row([LOC.blackheath, STUDIO_ID, 'Blackheath Studio', '3 Tranquil Vale', 'London', 'SE3 0AX'])};`);

  const ROOM = { g1: uid(NS.room, 1), g2: uid(NS.room, 2), b1: uid(NS.room, 3) };
  push(`insert into room (id,studio_id,location_id,name,capacity) values
    ${row([ROOM.g1, STUDIO_ID, LOC.greenwich, 'Studio One', 24])},
    ${row([ROOM.g2, STUDIO_ID, LOC.greenwich, 'Studio Two', 16])},
    ${row([ROOM.b1, STUDIO_ID, LOC.blackheath, 'Main Hall', 20])};`);

  // ── People behind the accounts ───────────────────────────────────────────
  const users: [string, string, string][] = [
    [uid(NS.user, 1), 'freya.lindqvist@northstardance.example', 'Freya Lindqvist'],
    [uid(NS.user, 2), 'marcus.bell@northstardance.example', 'Marcus Bell'],
    [uid(NS.user, 3), 'priya.raman@northstardance.example', 'Priya Raman'],
    [uid(NS.user, 4), 'tomasz.wojcik@northstardance.example', 'Tomasz Wójcik'],
    [uid(NS.user, 5), 'nadia.okafor@northstardance.example', 'Nadia Okafor'],
  ];
  const guardianUsers: [string, string, string][] = [
    [uid(NS.user, 11), 'hannah.wright@example.com', 'Hannah Wright'],
    [uid(NS.user, 12), 'joseph.adeyemi@example.com', 'Joseph Adeyemi'],
    [uid(NS.user, 13), 'clare.doherty@example.com', 'Clare Doherty'],
  ];
  push(`insert into user_account (id,email,full_name) values
    ${[...users, ...guardianUsers].map(u => row(u)).join(',\n    ')};`);

  // Freya owns the studio; Nadia administers it; three teachers teach.
  push(`insert into membership (id,user_id,studio_id,role) values
    ${row([uid(NS.membership, 1), users[0]![0], STUDIO_ID, 'owner'])},
    ${row([uid(NS.membership, 2), users[4]![0], STUDIO_ID, 'admin'])},
    ${row([uid(NS.membership, 3), users[1]![0], STUDIO_ID, 'teacher'])},
    ${row([uid(NS.membership, 4), users[2]![0], STUDIO_ID, 'teacher'])},
    ${row([uid(NS.membership, 5), users[3]![0], STUDIO_ID, 'teacher'])},
    ${guardianUsers.map((g, i) =>
        row([uid(NS.membership, 10 + i), g[0], STUDIO_ID, 'guardian'])).join(',\n    ')};`);

  const STAFF = { freya: uid(NS.staff, 1), marcus: uid(NS.staff, 2),
                  priya: uid(NS.staff, 3), tomasz: uid(NS.staff, 4) };
  push(`insert into staff_member (id,studio_id,user_id,display_name,email,colour,status,bio) values
    ${row([STAFF.freya, STUDIO_ID, users[0]![0], 'Freya Lindqvist', users[0]![1], 'violet', 'active', 'Founder. RAD-trained, 18 years teaching ballet.'])},
    ${row([STAFF.marcus, STUDIO_ID, users[1]![0], 'Marcus Bell', users[1]![1], 'amber', 'active', 'Tap and musical theatre. West End credits.'])},
    ${row([STAFF.priya, STUDIO_ID, users[2]![0], 'Priya Raman', users[2]![1], 'teal', 'active', 'Contemporary and modern. MA Dance, Roehampton.'])},
    ${row([STAFF.tomasz, STUDIO_ID, users[3]![0], 'Tomasz Wójcik', users[3]![1], 'rose', 'active', 'Street and commercial. Choreographs the summer show.'])};`);

  // ── Curriculum ───────────────────────────────────────────────────────────
  const TERM = uid(NS.term, 1);
  push(`insert into term (id,studio_id,name,starts_on,ends_on,status) values
    ${row([TERM, STUDIO_ID, 'Current Term', iso(termStart), iso(termEnd), 'published'])};`);
  push(`insert into term_break (id,studio_id,term_id,name,starts_on,ends_on) values
    ${row([uid(NS.break, 1), STUDIO_ID, TERM, 'Half term', iso(breakStart), iso(addDays(breakStart, 6))])};`);

  const STYLE = { ballet: uid(NS.style, 1), tap: uid(NS.style, 2), modern: uid(NS.style, 3),
                  jazz: uid(NS.style, 4), contemporary: uid(NS.style, 5), street: uid(NS.style, 6) };
  push(`insert into dance_style (id,studio_id,name,colour,sort_order) values
    ${row([STYLE.ballet, STUDIO_ID, 'Ballet', 'violet', 1])},
    ${row([STYLE.tap, STUDIO_ID, 'Tap', 'amber', 2])},
    ${row([STYLE.modern, STUDIO_ID, 'Modern', 'teal', 3])},
    ${row([STYLE.jazz, STUDIO_ID, 'Jazz', 'rose', 4])},
    ${row([STYLE.contemporary, STUDIO_ID, 'Contemporary', 'indigo', 5])},
    ${row([STYLE.street, STUDIO_ID, 'Street', 'lime', 6])};`);

  const LEVEL = { preschool: uid(NS.level, 1), primary: uid(NS.level, 2), g1: uid(NS.level, 3),
                  g2: uid(NS.level, 4), g3: uid(NS.level, 5), inter: uid(NS.level, 6) };
  push(`insert into level (id,studio_id,name,sort_order) values
    ${row([LEVEL.preschool, STUDIO_ID, 'Pre-School', 1])},
    ${row([LEVEL.primary, STUDIO_ID, 'Primary', 2])},
    ${row([LEVEL.g1, STUDIO_ID, 'Grade 1', 3])},
    ${row([LEVEL.g2, STUDIO_ID, 'Grade 2', 4])},
    ${row([LEVEL.g3, STUDIO_ID, 'Grade 3', 5])},
    ${row([LEVEL.inter, STUDIO_ID, 'Intermediate', 6])};`);

  // Loading a studio's history is not news: hold notifications while seeding.
  return `select set_config('app.quiet', 'on', false);\n` + out.join('\n') + '\n' + buildClassesAndPeople({
    termId: TERM, base, LOC, ROOM, STAFF, STYLE, LEVEL, guardianUsers,
  }) + '\n' + buildPlatform()
    + `\nupdate studio_event r set parent_event_id = sh.id from studio_event sh
         where r.kind = 'rehearsal' and sh.kind = 'show' and sh.studio_id = r.studio_id
           and split_part(r.title, ' — ', 1) = split_part(sh.title, ' — ', 1);`
    + `\nupdate class_session cs set register_closed_at = cs.ends_at
         where cs.ends_at < now() - interval '2 hours' and cs.register_closed_at is null
           and exists (select 1 from attendance_record a where a.session_id = cs.id);`
    + `\nselect app.award_event_milestones(id) from studio;`
    + `\nselect set_config('app.quiet', 'off', false);\n`
    // Fresh tables have no planner statistics; without them some permission-
    // heavy reports pick very slow plans until autovacuum catches up.
    + `analyze;\n`;
}

/** What families read about each class on the public page (UR-20). */
const CLASS_INFO: [string, string, string, string][] = [
  ['Pre-School Ballet', 'Music, movement and imagination for little ones, with simple ballet steps and plenty of stories.', 'No experience needed', 'Leotard or comfortable clothes, ballet shoes or bare feet. A parent stays nearby.'],
  ['Primary Ballet', 'The first steps of classical ballet: posture, pointed feet and lots of jumps, ready for Grade 1.', 'No experience needed', 'Leotard and pink ballet shoes; hair tied back. Trainers are fine for a first visit.'],
  ['Grade 2 Ballet', 'Building strength and line through the Grade 2 syllabus, with the option to take the exam.', 'Some ballet: Grade 1 or a year of classes', 'Leotard, pink tights and ballet shoes; hair in a bun.'],
  ['Grade 3 Ballet', 'Grade 3 syllabus work, character dance and a free movement section, working towards the exam.', 'Grade 2 passed, or the teacher’s invitation', 'Leotard, pink tights, ballet shoes and character shoes; hair in a bun.'],
  ['Junior Tap', 'Rhythm, timing and lots of noise: shuffles, flaps and simple routines to music children know.', 'No experience needed', 'Comfortable clothes and tap shoes. Trainers are fine for a first visit.'],
  ['Senior Tap', 'Faster rhythms, time steps and longer routines for older dancers.', 'A year or more of tap', 'Comfortable clothes and tap shoes.'],
  ['Modern Juniors', 'Energetic modern dance: travelling steps, turns, jumps and short routines.', 'No experience needed', 'Shorts or leggings and a T-shirt; bare feet or jazz shoes.'],
  ['Contemporary Seniors', 'Floor work, release technique and improvisation, creating pieces together.', 'Some dance experience helps', 'Leggings or joggers and a fitted top; bare feet.'],
  ['Street Juniors', 'Hip hop grooves, freezes and fun routines to clean, current music.', 'No experience needed', 'Comfortable clothes and clean trainers. Bring a water bottle.'],
  ['Street Seniors', 'Choreography and freestyle across hip hop, house and commercial styles.', 'Some street dance helps, beginners welcome', 'Comfortable clothes and clean trainers. Bring a water bottle.'],
  ['Jazz Intermediate', 'Kicks, leaps, turns and sharp jazz routines for confident dancers.', 'A year or more of dance', 'Leggings or shorts, a fitted top and jazz shoes.'],
  ['Saturday Ballet Grade 1', 'The Grade 1 syllabus on a Saturday morning: posture, footwork and expressive dance.', 'Primary Ballet or a term of classes', 'Leotard, pink ballet shoes; hair tied back.'],
  ['Adult Contemporary (drop-in)', 'For adults, all levels. Come when you can: pay per class or buy a pack.', 'All levels, including complete beginners', 'Comfortable clothes you can move in; bare feet or socks. Bring water.'],
];
const infoFor = (name: string) => CLASS_INFO.find(r => r[0] === name);

type Ctx = {
  termId: string; base: Date;
  LOC: Record<string, string>; ROOM: Record<string, string>;
  STAFF: Record<string, string>; STYLE: Record<string, string>; LEVEL: Record<string, string>;
  guardianUsers: [string, string, string][];
};

/** Class definition: name, style, level, location, room, teacher, dow,
 *  start, minutes, capacity, ageMin, ageMax, price, target occupancy. */
const CLASS_PLAN = [
  ['Pre-School Ballet',       'ballet',       'preschool', 'greenwich', 'g2', 'freya',  1, '16:00', 45, 12, 3,  5,  4200, 0.83],
  ['Primary Ballet',          'ballet',       'primary',   'greenwich', 'g1', 'freya',  1, '17:00', 60, 18, 5,  7,  5400, 0.78],
  ['Grade 2 Ballet',          'ballet',       'g2',        'greenwich', 'g1', 'freya',  2, '17:30', 60, 16, 7,  9,  5400, 0.81],
  ['Grade 3 Ballet',          'ballet',       'g3',        'greenwich', 'g1', 'freya',  3, '17:30', 75, 14, 9,  12, 6300, 1.00],
  ['Junior Tap',              'tap',          'primary',   'greenwich', 'g2', 'marcus', 2, '16:30', 45, 16, 5,  8,  4600, 0.69],
  ['Senior Tap',              'tap',          'inter',     'blackheath','b1', 'marcus', 4, '18:30', 60, 18, 11, 16, 5600, 0.61],
  ['Modern Juniors',          'modern',       'g1',        'blackheath','b1', 'priya',  2, '16:00', 45, 16, 6,  9,  4600, 0.75],
  ['Contemporary Seniors',    'contemporary', 'inter',     'greenwich', 'g1', 'priya',  4, '19:00', 75, 14, 13, 18, 6300, 0.50],
  ['Street Juniors',          'street',       'primary',   'blackheath','b1', 'tomasz', 3, '16:30', 45, 20, 6,  9,  4600, 0.80],
  ['Street Seniors',          'street',       'inter',     'blackheath','b1', 'tomasz', 5, '17:30', 60, 20, 11, 17, 5600, 0.95],
  ['Jazz Intermediate',       'jazz',         'g3',        'greenwich', 'g1', 'tomasz', 6, '10:30', 60, 16, 9,  13, 5400, 0.75],
  ['Saturday Ballet Grade 1', 'ballet',       'g1',        'greenwich', 'g2', 'freya',  6, '09:15', 60, 14, 6,  8,  5400, 0.86],
] as const;

function buildClassesAndPeople(ctx: Ctx): string {
  const { termId, base, LOC, ROOM, STAFF, STYLE, LEVEL, guardianUsers } = ctx;
  const out: string[] = [];
  const push = (s: string) => out.push(s);
  const iso = (d: Date) => d.toISOString().slice(0, 10);
  const addDays = (d: Date, n: number) => { const x = new Date(d); x.setUTCDate(x.getUTCDate() + n); return x; };

  let s = 42;
  const rnd = () => (s = (s * 1664525 + 1013904223) % 4294967296) / 4294967296;
  const pick = <T,>(arr: readonly T[]): T => arr[Math.floor(rnd() * arr.length)]!;

  const classIds: string[] = [];
  const classRows = CLASS_PLAN.map((c, i) => {
    const id = uid(NS.class, i + 1); classIds.push(id);
    return row([id, STUDIO_ID, termId, STYLE[c[1]], LEVEL[c[2]], LOC[c[3]], ROOM[c[4]],
                STAFF[c[5]], c[0], c[6], c[7], c[8], c[9], c[10], c[11], c[12],
                'term', 0, true, true, 'public', infoFor(c[0])?.[1] ?? null, infoFor(c[0])?.[2] ?? null, infoFor(c[0])?.[3] ?? null]);
  });
  push(`insert into class (id,studio_id,term_id,dance_style_id,level_id,location_id,room_id,teacher_id,name,day_of_week,start_time,duration_min,capacity,age_min,age_max,price_minor,pricing,trial_price_minor,trials_enabled,waitlist_enabled,visibility,description,level_note,what_to_bring) values
    ${classRows.join(',\n    ')};`);
  classIds.forEach(id => push(`select app.generate_class_sessions('${id}');`));

  // ── Families and children ────────────────────────────────────────────────
  // Ages are dealt from a fixed histogram rather than drawn at random, so
  // every class has a plausible pool to fill from and the senior classes are
  // not accidentally empty.
  // Interleaved rather than sorted, so any prefix of the list still covers
  // every class's age band. A sorted pool starves the senior classes.
  const AGE_POOL = [
    5,9,7,11,6,10,8,12,4,9,7,11,5,10,6,12,8,9,3,10,
    7,11,13,9,5,12,6,10,14,11,4,9,8,12,7,10,15,11,6,9,
    5,13,16,12,8,10,7,11,17,9,4,12,6,10,14,13,5,9,7,11,
    3,8,15,12,6,10,16,9,7,11,5,12,9,10,8,13];
  const surnames = ['Wright','Adeyemi','Doherty','Kaminski','Osei','Bennett','Hussain','Ferreira',
                    'Novak','Whitfield','Mbeki','Grant','Sullivan','Ellery','Nakamura','Byrne',
                    'Ackah','Salvatore','Petrov','Lindgren','Haddad','Moreau','Quinn','Ibrahim',
                    'Fenwick','Oyelaran','Mackenzie','Rossi','Dlamini','Torres'];
  // No 'Freya': the studio owner is called Freya, and two of them in one
  // list makes the demo read like a bug.
  const girls = ['Ava','Isla','Maya','Nia','Sofia','Amara','Elsie','Lily','Zara','Rosa','Iris',
                 'Willow','Esme','Bea','Anaya','Clara','Nell','Sena','Ottilie','Marnie'];
  const boys  = ['Noah','Kai','Elias','Theo','Jonah','Amir','Luca','Reuben','Idris','Milo','Arlo','Rafe'];
  const parents = ['Hannah','Joseph','Clare','Marta','Abena','Rachel','Sana','Inês','Petra','Emma',
                   'Thandi','Alex','Grace','Duncan','Yuki','Aoife','Kwabena','Giulia','Nikolai',
                   'Elin','Rana','Camille','Sinead','Fatima','Robert','Bunmi','Iona','Chiara','Zanele','Paula'];

  const famRows: string[] = [], guardRows: string[] = [], studRows: string[] = [];
  const students: { id: string; famIdx: number; age: number; name: string }[] = [];
  let studentN = 0, ageCursor = 0, guardN = 0;

  surnames.forEach((surname, f) => {
    const famId = uid(NS.family, f + 1);
    famRows.push(row([famId, STUDIO_ID, `${surname} family`,
      `${4 + f * 3} ${pick(['Ashburnham Grove','Egerton Drive','Royal Hill','Tranquil Vale','Blackheath Road','Creek Road','Deptford High Street','Lewisham Way'])}`,
      'London', pick(['SE8 4AA','SE10 8QY','SE3 0BU','SE13 7LN','SE8 3BU'])]));

    const linkedUser = f < 3 ? guardianUsers[f]![0] : null;
    guardN += 1;
    guardRows.push(row([uid(NS.guardian, guardN), STUDIO_ID, famId, linkedUser,
      `${parents[f]} ${surname}`,
      linkedUser ? guardianUsers[f]![1] : `${parents[f]!.toLowerCase().normalize('NFD').replace(/[^a-z]/g,'')}.${surname.toLowerCase()}@example.com`,
      `07${700 + f}${String(100000 + f * 7919).slice(0, 6)}`,
      pick(['Mother','Father','Guardian']), true, true]));
    if (f % 2 === 0) {
      guardN += 1;
      guardRows.push(row([uid(NS.guardian, guardN), STUDIO_ID, famId, null,
        `${parents[(f + 7) % parents.length]} ${surname}`, `second.${surname.toLowerCase()}@example.com`,
        `07${800 + f}${String(200000 + f * 5417).slice(0, 6)}`, 'Parent', false, false]));
    }

    const childCount = f % 6 === 0 ? 3 : f % 2 === 0 ? 2 : 1;
    for (let c = 0; c < childCount; c++) {
      studentN += 1;
      const id = uid(NS.student, studentN);
      // Families 1-3 are the ones with guardian logins. Give each an older
      // child so a student account has a guardian who can actually approve it.
      const age = (f < 3 && c === 0) ? [15, 14, 16][f]! : AGE_POOL[ageCursor++ % AGE_POOL.length]!;
      const useGirl = rnd() > 0.26;
      // Siblings must not end up with the same first name.
      let first = useGirl ? girls[(studentN * 7 + c) % girls.length]!
                          : boys[(studentN * 5 + c) % boys.length]!;
      let bump = 0;
      while (students.some(st => st.famIdx === f && st.name.startsWith(first + ' ')) && bump < 20) {
        bump += 1;
        first = useGirl ? girls[(studentN * 7 + c + bump) % girls.length]!
                        : boys[(studentN * 5 + c + bump) % boys.length]!;
      }
      students.push({ id, famIdx: f, age, name: `${first} ${surname}` });
      studRows.push(row([id, STUDIO_ID, famId, first, surname, null,
        iso(addDays(base, -(age * 365 + Math.floor(rnd() * 320)))), null,
        iso(addDays(base, -Math.floor(rnd() * 900) - 30))]));
    }
  });

  push(`insert into family (id,studio_id,name,address_line1,city,postcode) values\n    ${famRows.join(',\n    ')};`);
  push(`insert into guardian (id,studio_id,family_id,user_id,full_name,email,phone,relationship,is_primary,receives_billing) values\n    ${guardRows.join(',\n    ')};`);
  push(`insert into student (id,studio_id,family_id,first_name,last_name,preferred_name,date_of_birth,pronouns,joined_on) values\n    ${studRows.join(',\n    ')};`);

  return out.join('\n') + '\n' + buildEnrolmentsAndActivity({ ...ctx, classIds, students, rnd, pick });
}

type ActivityCtx = Ctx & {
  classIds: string[];
  students: { id: string; famIdx: number; age: number; name: string }[];
  rnd: () => number;
  pick: <T>(a: readonly T[]) => T;
};

function buildEnrolmentsAndActivity(ctx: ActivityCtx): string {
  const { base, classIds, students, rnd, STAFF } = ctx;
  const out: string[] = [];
  const push = (s: string) => out.push(s);
  const iso = (d: Date) => d.toISOString().slice(0, 10);
  const addDays = (d: Date, n: number) => { const x = new Date(d); x.setUTCDate(x.getUTCDate() + n); return x; };

  // Fill class by class to a target occupancy, rather than letting students
  // pick at random. Random picking leaves a twelve-class timetable looking
  // three-quarters empty, which is not what a working studio looks like.
  const enrolRows: string[] = [];
  const waitRows: string[] = [];
  let n = 0, w = 0;
  const placed = new Map<string, Set<string>>();   // classId -> studentIds

  CLASS_PLAN.forEach((plan, i) => {
    const classId = classIds[i]!;
    const capacity = plan[9] as number;
    const ageMin = plan[10] as number, ageMax = plan[11] as number;
    const target = Math.round(capacity * (plan[13] as number));

    const eligible = students
      .filter(st => st.age >= ageMin && st.age <= ageMax)
      .sort((a, b) => (a.id + classId < b.id + classId ? -1 : 1));   // stable, class-specific order

    const taken = new Set<string>();
    for (const st of eligible) {
      if (taken.size >= target) break;
      taken.add(st.id);
      n += 1;
      enrolRows.push(row([uid(NS.enrolment, n), STUDIO_ID, classId, st.id, 'active',
                          iso(addDays(base, -Math.floor(rnd() * 45) - 5))]));
    }
    placed.set(classId, taken);

    // Grade 3 Ballet is the class under pressure: full, with a real queue.
    if (i === 3) {
      eligible.filter(st => !taken.has(st.id)).slice(0, 8).forEach((st, k) => {
        w += 1;
        waitRows.push(row([uid(NS.waitlist, w), STUDIO_ID, classId, st.id, 'waiting', k + 1]));
      });
    }
  });

  push(`insert into enrolment (id,studio_id,class_id,student_id,status,started_on) values\n    ${enrolRows.join(',\n    ')};`);
  push(`insert into waitlist_entry (id,studio_id,class_id,student_id,status,position) values\n    ${waitRows.join(',\n    ')};`);

  // A few students who left mid-term, so retention reporting has something real.
  students.slice(-4).forEach((st, i) => {
    push(`update enrolment set status = 'left', ended_on = ${q(iso(addDays(base, -(i * 5 + 6))))}
            where student_id = ${q(st.id)} and status = 'active';`);
  });

  // ── Attendance for every session already past ────────────────────────────
  // 28 bits, not 32: bit(32)::int is signed, so half the hashes came out
  // negative and every negative value fell into the first bucket — which
  // marked two thirds of the studio absent.
  push(`
insert into attendance_record (studio_id, session_id, student_id, status, marked_by, marked_at)
select e.studio_id, cs.id, e.student_id,
       case (('x' || substr(md5(cs.id::text || e.student_id::text), 1, 7))::bit(28)::int % 100)
         when 0 then 'absent'::attendance_status
         else case
           when (('x' || substr(md5(cs.id::text || e.student_id::text), 1, 7))::bit(28)::int % 100) < 5  then 'absent'::attendance_status
           when (('x' || substr(md5(cs.id::text || e.student_id::text), 1, 7))::bit(28)::int % 100) < 9  then 'late'::attendance_status
           when (('x' || substr(md5(cs.id::text || e.student_id::text), 1, 7))::bit(28)::int % 100) < 12 then 'excused'::attendance_status
           else 'present'::attendance_status end
       end,
       null, cs.starts_at + interval '10 minutes'
  from class_session cs
  join enrolment e on e.class_id = cs.class_id and e.status = 'active' and e.deleted_at is null
 where cs.starts_at < now() and cs.status = 'scheduled'
on conflict do nothing;`);

  // Nine children who have quietly stopped attending one particular class —
  // the exact signal the owner dashboard exists to surface before a family
  // drifts away. Built precisely rather than by chance, so the number on the
  // dashboard is the number that was intended.
  push(`
with one_class_each as (
  select distinct on (e.student_id) e.student_id, e.class_id
    from enrolment e
   where e.status = 'active' and e.deleted_at is null
   order by e.student_id, e.class_id
),
picked as (
  select student_id, class_id, row_number() over (order by student_id) as rn
    from one_class_each
),
last_three as (
  select ar.id,
         row_number() over (partition by ar.student_id, cs.class_id
                                order by cs.starts_at desc) as k
    from attendance_record ar
    join class_session cs on cs.id = ar.session_id
    join picked p on p.student_id = ar.student_id and p.class_id = cs.class_id and p.rn <= 9
   where cs.starts_at < now()
)
update attendance_record set status = 'absent'
 where id in (select id from last_three where k <= 3);`);

  // ── Enquiry funnel ───────────────────────────────────────────────────────
  const prospects = [
    ['Rebecca Miles',   'rebecca.miles@example.com',   'Orla Miles',      6,  1],
    ['Daniel Osei',     'daniel.osei@example.com',     'Kofi Osei',       8,  8],
    ['Yasmin Patel',    'yasmin.patel@example.com',    'Anya Patel',      10, 3],
    ['Grace Sullivan',  'grace.sullivan@example.com',  'Erin Sullivan',   7,  4],
    ['Michael Chen',    'michael.chen@example.com',    'Lucy Chen',       11, 10],
    ['Aisha Rahman',    'aisha.rahman@example.com',    'Zainab Rahman',   5,  0],
    ['Tom Bradshaw',    'tom.bradshaw@example.com',    'Sam Bradshaw',    9,  3],
    ['Lena Fischer',    'lena.fischer@example.com',    'Mika Fischer',    12, 10],
    ['Owen Pritchard',  'owen.pritchard@example.com',  'Bryn Pritchard',  6,  8],
    ['Nadia Haddad',    'nadia.haddad@example.com',    'Layla Haddad',    9,  6],
    ['Sam Okonkwo',     'sam.okonkwo@example.com',     'Ada Okonkwo',     14, 9],
    ['Ruth Kelleher',   'ruth.kelleher@example.com',   'Fionn Kelleher',  7,  4],
    ['Priti Shah',      'priti.shah@example.com',      'Diya Shah',       10, 3],
    ['James Attwood',   'james.attwood@example.com',   'Ivy Attwood',     5,  0],
    ['Marie Lefevre',   'marie.lefevre@example.com',   'Colette Lefevre', 8,  6],
    ['Bola Adenuga',    'bola.adenuga@example.com',    'Tayo Adenuga',    11, 9],
    ['Heather Ross',    'heather.ross@example.com',    'Skye Ross',       6,  1],
    ['Vikram Nair',     'vikram.nair@example.com',     'Meera Nair',      13, 7],
  ] as const;
  // 18 enquiries → 14 trials booked → 11 attended → 7 converted.
  // 18 enquiries -> 14 booked a trial -> 11 attended -> 7 enrolled.
  const stages = ['enrolled','enrolled','enrolled','enrolled','enrolled','enrolled','enrolled',
                  'trial_attended','trial_attended','trial_attended','trial_attended',
                  'trial_booked','trial_booked',
                  'trial_missed',
                  'follow_up','enquiry','enquiry','enquiry'] as const;
  const tStatus = ['converted','converted','converted','converted','converted','converted','converted',
                   'attended','attended','attended','attended',
                   'booked','booked',
                   'missed',
                   null, null, null, null] as const;

  const enquiryRows: string[] = [], trialRows: string[] = [];
  prospects.forEach((p, i) => {
    const eqId = uid(NS.enquiry, i + 1);
    const cid = classIds[p[4]]!;
    enquiryRows.push(row([eqId, STUDIO_ID, stages[i], p[0], p[1],
      `079${String(10000000 + i * 131071).slice(0, 8)}`, p[2], iso(addDays(base, -p[3] * 365)),
      cid, ['Website','Instagram','Word of mouth','Walk-in'][i % 4], iso(addDays(base, (i % 9) + 1))]));
    if (tStatus[i]) {
      trialRows.push(row([uid(NS.trial, i + 1), STUDIO_ID, cid, null, null, eqId, tStatus[i], 0,
        (tStatus[i] === 'attended' || tStatus[i] === 'converted')
          ? addDays(base, -((i % 9) + 2)).toISOString() : null]));
    }
  });
  push(`insert into enquiry (id,studio_id,stage,contact_name,contact_email,contact_phone,child_name,child_dob,interest_class_id,source,next_action_on) values\n    ${enquiryRows.join(',\n    ')};`);
  push(`insert into trial (id,studio_id,class_id,session_id,student_id,enquiry_id,status,price_minor,attended_at) values\n    ${trialRows.join(',\n    ')};`);
  push(`
update trial t set session_id = (
  select cs.id from class_session cs
   where cs.class_id = t.class_id and cs.starts_at > now() and cs.status = 'scheduled'
   order by cs.starts_at limit 1)
 where t.session_id is null and t.status = 'booked';`);

  // ── Timetable texture: one cancellation, one covered class ───────────────
  push(`
update class_session set status = 'cancelled',
       cancel_reason = 'Teacher unwell — this week only'
 where id = (select id from class_session
              where starts_at between now() + interval '1 day' and now() + interval '6 days'
                -- Not Priya's or Marcus's: Priya covering Marcus's next class next to
                -- her own is the demo's clash, whatever day the demo is built.
                and class_id not in (select id from class where teacher_id in ('${STAFF.priya}', '${STAFF.marcus}'))
              order by starts_at limit 1);`);
  push(`
update class_session set teacher_id = '${STAFF.priya}'
 where id = (select cs.id from class_session cs join class c on c.id = cs.class_id
              where c.teacher_id = '${STAFF.marcus}' and c.name = 'Junior Tap' and cs.starts_at > now()
              -- Junior Tap (Tuesday 16:30), beside Priya's own Modern Juniors at 16:00: the demo's
              -- clash, on whatever day it is built. Marcus's "next class" was a Thursday on some days.
              order by cs.starts_at limit 1);`);

  return out.join('\n') + '\n' + buildMedicalBillingComms(ctx);
}

function buildMedicalBillingComms(ctx: ActivityCtx): string {
  const { base, students, classIds } = ctx;
  const out: string[] = [];
  const push = (s: string) => out.push(s);
  const iso = (d: Date) => d.toISOString().slice(0, 10);
  const addDays = (d: Date, n: number) => { const x = new Date(d); x.setUTCDate(x.getUTCDate() + n); return x; };

  // ── Medical, emergency contacts, consent ────────────────────────────────
  // Only a handful of children have anything recorded. That is realistic, and
  // it is what makes an alert mean something when a teacher does see one.
  const med = [
    [2,  'Peanuts, tree nuts', 'Asthma', 'Blue inhaler', 'EpiPen is in the red pouch in her bag. Use it, then call 999 and the studio phone.', true],
    [11, null, 'Type 1 diabetes', 'Insulin pump', 'Check the pump before class. Juice carton in her bag if she seems shaky or pale.', true],
    [19, 'Plasters (latex)', null, null, 'Non-latex plasters only.', false],
    [27, null, 'Mild eczema', 'Emollient cream', 'Apply cream if skin flares after class.', false],
    [34, 'Dairy', null, null, 'No milk-based snacks at the studio.', false],
  ] as const;
  const medRows = med
    .filter(([i]) => students[i as number])
    .map(([i, allergies, conditions, medications, plan, alert], k) =>
      row([uid(NS.medical, k + 1), STUDIO_ID, students[i as number]!.id,
           allergies, conditions, medications, plan, alert]));
  push(`insert into medical_record (id,studio_id,student_id,allergies,conditions,medications,action_plan,requires_alert) values\n    ${medRows.join(',\n    ')};`);

  const ecRows = students.slice(0, 40).map((st, i) =>
    row([uid(NS.emergency, i + 1), STUDIO_ID, st.id,
         ['Grandma Pat','Uncle Dave','Aunt Sarah','Neighbour Ruth','Grandad Bill'][i % 5],
         ['Grandmother','Uncle','Aunt','Family friend','Grandfather'][i % 5],
         `07${900 + (i % 90)}${String(300000 + i * 3571).slice(0, 6)}`, 1]));
  push(`insert into emergency_contact (id,studio_id,student_id,full_name,relationship,phone,priority) values\n    ${ecRows.join(',\n    ')};`);

  // Photo consent deliberately mixed — the studio must know who not to photograph.
  const consentRows = students.map((st, i) =>
    row([uid(NS.consent, i + 1), STUDIO_ID, st.id, 'photography', i % 6 !== 0]));
  push(`insert into consent_record (id,studio_id,student_id,kind,granted) values\n    ${consentRows.join(',\n    ')};`);

  // ── Invoices ─────────────────────────────────────────────────────────────
  // Billing is deferred this iteration, but the ledger is seeded so the money
  // figures on the dashboard are real sums over real rows, not decoration.
  const invRows: string[] = [], itemRows: string[] = [], payRows: string[] = [];
  const famCount = 30;
  for (let f = 0; f < famCount; f++) {
    const famId = uid(NS.family, f + 1);
    const invId = uid(NS.invoice, f + 1);
    const amount = 5400 + (f % 5) * 1800;
    const state = f < 22 ? 'paid' : f < 27 ? 'issued' : 'part_paid';
    const paid = state === 'paid' ? amount : state === 'part_paid' ? Math.round(amount / 2) : 0;
    invRows.push(row([invId, STUDIO_ID, famId, `INV-${String(1041 + f)}`, state,
      iso(addDays(base, -21)), iso(addDays(base, -7)), amount, 0, amount, paid]));
    itemRows.push(row([uid(NS.item, f + 1), STUDIO_ID, invId, 'tuition', 'Termly tuition', 1, amount, 0]));
    if (paid > 0) {
      payRows.push(row([uid(NS.payment, f + 1), STUDIO_ID, famId, invId, paid, 'card',
        'stripe', null, null, addDays(base, -20).toISOString()]));
    }
    // Three families whose card was declined — the "needs attention" case.
    if (f >= 27) {
      payRows.push(row([uid(NS.payment, 100 + f), STUDIO_ID, famId, invId, amount - paid, 'card',
        'stripe', null, 'card_declined', null]));
    }
  }
  push(`insert into invoice (id,studio_id,family_id,number,status,issued_on,due_on,subtotal_minor,discount_minor,total_minor,paid_minor) values\n    ${invRows.join(',\n    ')};`);
  push(`insert into invoice_item (id,studio_id,invoice_id,kind,description,quantity,unit_minor,discount_minor) values\n    ${itemRows.join(',\n    ')};`);
  push(`insert into payment (id,studio_id,family_id,invoice_id,amount_minor,method,provider,provider_ref,failure_code,succeeded_at) values\n    ${payRows.join(',\n    ')};`);
  push(`update family f set balance_minor = coalesce((
          select sum(i.total_minor - i.paid_minor) from invoice i
           where i.family_id = f.id and i.status in ('issued','part_paid')), 0);`);

  // ── Communications ──────────────────────────────────────────────────────
  push(`insert into communication (id,studio_id,kind,channel,family_id,class_id,subject,body,sent_at) values
    ${row([uid(NS.comm, 1), STUDIO_ID, 'studio_announcement', 'in_app', null, null,
      'Summer show — save the date',
      'Our summer show is on Saturday 11 July at the Greenwich Theatre. Tickets go on sale to families two weeks before general release. Costume measurements will be taken in class over the next fortnight.',
      addDays(base, -3).toISOString()])},
    ${row([uid(NS.comm, 2), STUDIO_ID, 'class_broadcast', 'in_app', null, classIds[3],
      'Grade 3 Ballet — exam preparation',
      'We are into the exam preparation weeks now. Please make sure hair is in a secure bun, and check that ballet shoes still fit — several have got tight since the start of term.',
      addDays(base, -2).toISOString()])},
    ${row([uid(NS.comm, 3), STUDIO_ID, 'direct', 'in_app', uid(NS.family, 1), null,
      'Absence on Monday',
      "Just to let you know Clara will miss Monday's class — she is on a school trip. Back the following week.",
      addDays(base, -1).toISOString()])},
    ${row([uid(NS.comm, 4), STUDIO_ID, 'direct', 'in_app', uid(NS.family, 3), null,
      'Re: moving up a grade',
      'Thank you for the chat after class. I agree she is ready for the next grade in January — I will hold a place.',
      addDays(base, -5).toISOString()])},
    ${row([uid(NS.comm, 5), STUDIO_ID, 'class_broadcast', 'in_app', null, classIds[9],
      'Street Seniors — new routine',
      'We start the new routine this week. Bring trainers with a clean sole, and a water bottle. It is a fast one.',
      addDays(base, -4).toISOString()])};`);

  // Conversations go both ways. Who sent each message, and which way it
  // travelled, is what the inbox threads on.
  // Relative to the real clock, so nothing is ever seeded in the future.
  const hoursAgo = (h: number) => new Date(Date.now() - h * 3600_000).toISOString();
  const OFFICE = uid(NS.user, 5), FREYA = uid(NS.user, 1);
  push(`update communication set inbound = true, sent_by = ${row([uid(NS.user, 11)])}
         where id = ${row([uid(NS.comm, 3)])};
        update communication set sent_by = ${row([FREYA])} where id = ${row([uid(NS.comm, 4)])};
        update communication set sent_by = ${row([FREYA])} where kind <> 'direct' and sent_by is null;`);
  push(`insert into communication (id,studio_id,kind,channel,family_id,subject,body,sent_by,inbound,sent_at) values
    ${row([uid(NS.comm, 30), STUDIO_ID, 'direct', 'in_app', uid(NS.family, 1), null,
      'Thanks for letting us know. Hope the trip is fun — we will save her spot at the barre.',
      OFFICE, false, hoursAgo(20)])},
    ${row([uid(NS.comm, 31), STUDIO_ID, 'direct', 'in_app', uid(NS.family, 2), 'Tap shoes',
      'Hi — Idris has outgrown his tap shoes again. Do you sell them at the studio, or is there a shop you would recommend?',
      uid(NS.user, 12), true, hoursAgo(3)])},
    ${row([uid(NS.comm, 32), STUDIO_ID, 'direct', 'in_app', uid(NS.family, 3), null,
      'That is wonderful, thank you. She is thrilled. Is there anything we should practise over the holidays?',
      uid(NS.user, 13), true, hoursAgo(26)])},
    ${row([uid(NS.comm, 33), STUDIO_ID, 'direct', 'in_app', uid(NS.family, 5), 'Show costume sizes',
      'We missed the measuring session last week. Could Sofia be measured before Grade 3 on Saturday?',
      null, true, hoursAgo(6)])},
    ${row([uid(NS.comm, 34), STUDIO_ID, 'direct', 'in_app', uid(NS.family, 8), 'Parking at Blackheath',
      'Is there anywhere to park near the Blackheath studio on a Saturday morning? We are new to the area.',
      null, true, hoursAgo(50)])},
    ${row([uid(NS.comm, 35), STUDIO_ID, 'direct', 'in_app', uid(NS.family, 8), null,
      'Welcome! The church car park on Lee Road is free before 1pm on Saturdays, and only a two-minute walk.',
      OFFICE, false, hoursAgo(47)])};`);
  // The office's answer is a reply in Hannah's thread, so it stays between
  // her and the office, like her message (0060).
  push(`update communication set reply_to = ${row([uid(NS.comm, 3)])} where id = ${row([uid(NS.comm, 30)])};`);
  // The office has already read what it answered.
  push(`insert into communication_read (communication_id, user_id)
        select c.id, u.id from communication c cross join (values (${row([OFFICE])}::uuid), (${row([FREYA])}::uuid)) u(id)
         where c.id in (${[3, 4, 30, 34, 35].map(n => row([uid(NS.comm, n)])).join(',')});`);

  push(`insert into communication_template (id,studio_id,name,subject,body) values
    ${row([uid(NS.comm, 20), STUDIO_ID, 'Trial confirmation', 'Your trial class is booked',
      'Hello {{guardian_name}},\n\nWe have booked {{child_name}} into {{class_name}} on {{session_date}} at {{session_time}}.\n\nPlease arrive five minutes early. Comfortable clothes and bare feet or socks are perfectly fine for a first class.\n\nSee you then,\nNorthstar Dance Academy'])},
    ${row([uid(NS.comm, 21), STUDIO_ID, 'Trial follow-up', 'How did {{child_name}} get on?',
      'Hello {{guardian_name}},\n\nWe loved having {{child_name}} in {{class_name}}. If they would like to carry on, we can hold their place for a week.\n\nJust reply here and we will sort it out.\n\nNorthstar Dance Academy'])},
    ${row([uid(NS.comm, 22), STUDIO_ID, 'Payment reminder', 'Invoice {{invoice_number}} is due',
      'Hello {{guardian_name}},\n\nInvoice {{invoice_number}} for {{amount}} was due on {{due_date}}. You can pay from the Payments tab.\n\nIf something has gone wrong with the payment, tell us and we will help.\n\nNorthstar Dance Academy'])},
    ${row([uid(NS.comm, 23), STUDIO_ID, 'Waiting list offer', 'A place has come up in {{class_name}}',
      'Hello {{guardian_name}},\n\nA place has become available in {{class_name}}. We can hold it for {{child_name}} until {{expires_at}}.\n\nLet us know either way and we will pass it on if it is not right for you.\n\nNorthstar Dance Academy'])},
    ${row([uid(NS.comm, 24), STUDIO_ID, 'Trial reminder', '{{child_name}}’s trial is on {{session_date}}',
      'Hello {{guardian_name}},\n\nA reminder that {{child_name}} is trying {{class_name}} on {{session_date}} at {{session_time}}. Comfortable clothes are perfect, and please arrive five minutes early.\n\nIf you can no longer make it, just reply and we will find another date.\n\nNorthstar Dance Academy'])},
    ${row([uid(NS.comm, 25), STUDIO_ID, 'Trial today', 'See you at {{session_time}}',
      'Hello {{guardian_name}},\n\nWe are looking forward to meeting {{child_name}} at {{class_name}} today at {{session_time}}.\n\nNorthstar Dance Academy'])},
    ${row([uid(NS.comm, 26), STUDIO_ID, 'Missed trial', 'We missed {{child_name}}',
      'Hello {{guardian_name}},\n\nWe were sorry not to see {{child_name}} at {{class_name}}. Would another date suit better? Reply here and we will hold a place.\n\nNorthstar Dance Academy'])};`);
  // Automations — each event points at the template it sends.
  push(`insert into automation_rule (studio_id, event, template_id, enabled) values
    ${row([STUDIO_ID, 'trial_booked', uid(NS.comm, 20), true])},
    ${row([STUDIO_ID, 'trial_reminder_48h', uid(NS.comm, 24), true])},
    ${row([STUDIO_ID, 'trial_reminder_same_day', uid(NS.comm, 25), true])},
    ${row([STUDIO_ID, 'trial_attended', uid(NS.comm, 21), true])},
    ${row([STUDIO_ID, 'trial_missed', uid(NS.comm, 26), false])},
    ${row([STUDIO_ID, 'waitlist_offer', uid(NS.comm, 23), true])};`);

  push(`insert into notification (id,studio_id,user_id,kind,title,body,href) values
    ${row([uid(NS.notification, 1), STUDIO_ID, uid(NS.user, 1), 'payment_failed',
      'Demo: 3 sample card declines', 'Sample data only. Card payments are not connected, so no card has really been declined.', '/billing'])},
    ${row([uid(NS.notification, 2), STUDIO_ID, uid(NS.user, 1), 'waitlist',
      'Grade 3 Ballet is full', '8 students are waiting for a place.', '/classes'])},
    ${row([uid(NS.notification, 3), STUDIO_ID, uid(NS.user, 1), 'medical_updated',
      'Medical details updated', 'A guardian updated an allergy record this week.', '/people'])};`);

  return out.join('\n') + '\n' + buildHubs(ctx);
}

/* ==========================================================================
   Student and Parent hubs: logins, resources, feedback, events, requests
   ========================================================================== */
function buildHubs(ctx: ActivityCtx): string {
  const { base, students, classIds, STAFF, STYLE, LEVEL } = ctx;
  const out: string[] = [];
  const push = (s: string) => out.push(s);
  const iso = (d: Date) => d.toISOString().slice(0, 10);
  const addDays = (d: Date, n: number) => { const x = new Date(d); x.setUTCDate(x.getUTCDate() + n); return x; };
  const at = (days: number, hhmm: string) => {
    const d = addDays(base, days);
    return `${iso(d)}T${hhmm}:00Z`;
  };

  // ── Student logins ───────────────────────────────────────────────────────
  // Only for the three families that have a guardian login, because a student
  // account is not allowed to exist without a named guardian approving it.
  // The database enforces both that and the age threshold, so if any of this
  // is wrong the seed fails loudly rather than quietly producing nothing.
  const loginFamilies = [1, 2, 3];
  loginFamilies.forEach((famNo, i) => {
    const userId = uid(NS.user, 40 + i);
    push(`
insert into user_account (id, email, full_name)
select ${q(userId)},
       lower(s.first_name) || '.' || lower(s.last_name) || '@example.com',
       s.first_name || ' ' || s.last_name
  from student s
 where s.family_id = ${q(uid(NS.family, famNo))}
   and extract(year from age(current_date, s.date_of_birth)) >= 14
 order by s.date_of_birth limit 1;`);
    push(`
insert into membership (id, user_id, studio_id, role)
select ${q(uid(NS.membership, 40 + i))}, ${q(userId)}, ${q(STUDIO_ID)}, 'student'
 where exists (select 1 from user_account where id = ${q(userId)});`);
    push(`
update student s
   set user_id = ${q(userId)},
       login_enabled = true,
       login_approved_by = (select g.user_id from guardian g
                             where g.family_id = s.family_id and g.user_id is not null
                             order by g.is_primary desc limit 1),
       login_approved_at = now()
 where s.id = (select s2.id from student s2
                where s2.family_id = ${q(uid(NS.family, famNo))}
                  and extract(year from age(current_date, s2.date_of_birth)) >= 14
                order by s2.date_of_birth limit 1)
   and exists (select 1 from user_account where id = ${q(userId)});`);
  });

  // Every student who can log in needs a timetable and some feedback, or the
  // hub is technically correct and completely empty — which demonstrates
  // nothing. Built explicitly rather than left to the enrolment lottery.
  push(`
insert into enrolment (studio_id, class_id, student_id, status, started_on)
select s.studio_id, c.id, s.id, 'active', current_date - 30
  from student s
  cross join lateral (
    select c2.id from class c2
     where c2.deleted_at is null
       and extract(year from age(current_date, s.date_of_birth)) between c2.age_min and c2.age_max
       and app.class_enrolled_count(c2.id) < c2.capacity
     order by c2.day_of_week limit 2) c
 where s.login_enabled
   and not exists (select 1 from enrolment e
                    where e.student_id = s.id and e.status = 'active' and e.deleted_at is null)
on conflict do nothing;`);

  push(`
insert into attendance_record (studio_id, session_id, student_id, status, marked_at)
select e.studio_id, cs.id, e.student_id,
       case when (('x' || substr(md5(cs.id::text || e.student_id::text), 1, 7))::bit(28)::int % 100) < 12
            then 'late'::attendance_status else 'present'::attendance_status end,
       cs.starts_at + interval '10 minutes'
  from class_session cs
  join enrolment e on e.class_id = cs.class_id and e.status = 'active'
  join student s on s.id = e.student_id and s.login_enabled
 where cs.starts_at < now() and cs.status = 'scheduled'
on conflict do nothing;`);

  const studentNotes = [
    ['Really strong week', 'Your timing in the fast section is spot on now, and you kept the shoulders down through the whole barre.', 'Spotting on the turns — pick one point on the back wall and stay with it.'],
    ['Good progress', 'You picked the new routine up quickly and helped two others with the counts.', 'Land more quietly. Think about rolling through the foot rather than dropping onto it.'],
  ] as const;
  studentNotes.forEach(([headline, well, work], k) => {
    push(`
insert into feedback_note (studio_id, student_id, class_id, author_id, headline, going_well, work_on,
                           shared_at, share_with_student, share_with_guardian, created_at)
select s.studio_id, s.id, e.class_id, c.teacher_id, ${q(headline)}, ${q(well)}, ${q(work)},
       now() - interval '${k * 7 + 2} days', true, true, now() - interval '${k * 7 + 2} days'
  from student s
  join enrolment e on e.student_id = s.id and e.status = 'active' and e.deleted_at is null
  join class c on c.id = e.class_id
 where s.login_enabled
   and e.id = (select e2.id from enrolment e2 where e2.student_id = s.id
                and e2.status = 'active' and e2.deleted_at is null order by e2.id limit 1);`);
  });

  const studentSkills: [string, string][] = [
    ['Plié — all positions', 'secure'], ['Port de bras', 'mastered'],
    ['Pirouette en dehors', 'developing'], ['Musicality and timing', 'secure'],
    ['Grand jeté', 'developing'], ['Reverence', 'not_started'],
  ];
  studentSkills.forEach(([skill, level]) => {
    push(`
insert into skill_assessment (studio_id, student_id, dance_style_id, skill, level, assessed_by, assessed_on)
select s.studio_id, s.id, ${q(STYLE.ballet)}, ${q(skill)}, ${q(level)}::assessment_level,
       (select id from staff_member where display_name = 'Freya Lindqvist' limit 1),
       current_date - 4
  from student s where s.login_enabled;`);
  });

  // ── Resources ────────────────────────────────────────────────────────────
  // The last column is the staff member who put it there: a teacher owns the
  // material for their own classes, and the office owns the studio-wide pages.
  const resources: [number, string, string, string, string, string | null, number | null, number][] = [
    [1,  'video', 'Grade 3 barre — full exercise', 'Technique', 'https://vimeo.com/76979871', null, 742, 1],
    [2,  'video', 'Port de bras, slowly', 'Technique', 'https://vimeo.com/76979871', null, 305, 1],
    [3,  'video', 'Summer show routine — Street Seniors', 'Choreography', 'https://vimeo.com/76979871', null, 218, 4],
    [4,  'video', 'Tap: shuffle drills at three speeds', 'Technique', 'https://vimeo.com/76979871', null, 411, 2],
    [5,  'audio', 'Grade 3 exam music — full', 'Exam music', 'https://example.com/tracks/grade3-full.mp3', null, 1680, 1],
    [6,  'audio', 'Grade 3 exam music — barre only', 'Exam music', 'https://example.com/tracks/grade3-barre.mp3', null, 620, 1],
    [7,  'audio', 'Street Seniors show track (clean edit)', 'Show music', 'https://example.com/tracks/street-show.mp3', null, 194, 4],
    [8,  'audio', 'Warm-up mix', 'Class music', 'https://example.com/tracks/warmup.mp3', null, 540, 5],
    [9,  'document', 'Uniform and shoes — what to buy', 'Uniform', 'https://example.com/docs/uniform.pdf', null, null, 5],
    [10, 'document', 'Exam day: what to expect', 'Exams', 'https://example.com/docs/exam-day.pdf', null, null, 5],
    [11, 'document', 'Competition packing list', 'Competitions', 'https://example.com/docs/packing.pdf', null, null, 5],
    [12, 'link', 'How to do a secure bun', 'Uniform', 'https://example.com/guides/bun', null, null, 5],
    [13, 'document', 'Stretching safely at home', 'Wellbeing', 'https://example.com/docs/stretching.pdf', null, null, 5],
  ];
  push(`insert into resource (id,studio_id,kind,title,category,url,poster_url,duration_sec,description,created_by) values
    ${resources.map(r => row([uid(NS.resource, r[0]), STUDIO_ID, r[1], r[2], r[3], r[4], r[5], r[6],
      r[1] === 'audio' ? 'Play or download for practice at home.'
      : r[1] === 'video' ? 'Watch as many times as you like — the counts are called out.'
      : 'Everything you need in one page.',
      uid(NS.user, r[7])])).join(',\n    ')};`);

  // Scope: some studio-wide, some per class, one to a single student.
  const assigns: [number, number, string, string | null][] = [
    [1, 1, 'class', classIds[3]!], [2, 2, 'class', classIds[3]!],
    [3, 3, 'class', classIds[9]!], [4, 4, 'class', classIds[4]!],
    [5, 5, 'class', classIds[3]!], [6, 6, 'class', classIds[3]!],
    [7, 7, 'class', classIds[9]!], [8, 8, 'studio', null],
    [9, 9, 'studio', null], [10, 10, 'studio', null],
    [11, 11, 'studio', null], [12, 12, 'studio', null], [13, 13, 'studio', null],
  ];
  push(`insert into resource_assignment (id,studio_id,resource_id,scope,class_id) values
    ${assigns.map(a => row([uid(NS.assignment, a[0]), STUDIO_ID, uid(NS.resource, a[1]), a[2], a[3]])).join(',\n    ')};`);
  // The studio-wide pages are for all staff (0057). The show routine films the
  // Street Seniors themselves: two are named, and until both have video consent
  // it stays with staff.
  push(`update resource set for_all_staff = true where id in (${assigns.filter(a => a[2] === 'studio').map(a => q(uid(NS.resource, a[1]))).join(',')});
update resource set shows_children = true where id = ${q(uid(NS.resource, 3))};
insert into resource_child (studio_id, resource_id, student_id)
select e.studio_id, ${q(uid(NS.resource, 3))}::uuid, e.student_id from enrolment e
 where e.class_id = ${q(classIds[9]!)} and e.status = 'active' and e.deleted_at is null
 order by e.student_id limit 2;`);

  // ── Two of them are real uploaded files ──────────────────────────────────
  // Everything above is a link, which would make the demo's "Play" button a
  // promise rather than a feature. These two carry actual bytes through the
  // same path a teacher's upload takes: resource_file holds them, and
  // resource.storage_path is the handle the storage adapter resolves.
  const files: [number, number, string, string, string, string, number, number | null, string][] = [
    [14, 5, 'audio', 'Junior Tap — count-in (8 bars)', 'Class music',
     'junior-tap-count-in.wav', 2, 12,
     'Clap along at home. Eight bars in, then the shuffle starts on one.'],
    [15, 5, 'document', 'Junior Tap — this term at a glance', 'Term plan',
     'junior-tap-term-plan.pdf', 2, null,
     'One page: what we cover each week, and what to practise.'],
  ];
  push(`insert into resource (id,studio_id,kind,title,category,storage_path,duration_sec,description,created_by) values
    ${files.map(f => row([uid(NS.resource, f[0]), STUDIO_ID, f[2], f[3], f[4],
      `local:${uid(NS.file, f[0])}`, f[7], f[8], uid(NS.user, f[6])])).join(',\n    ')};`);
  push(`insert into resource_file (id,studio_id,resource_id,file_name,mime_type,size_bytes,bytes,uploaded_by) values
    ${files.map(f => {
      const bytes = f[2] === 'audio' ? countInWav() : termPlanPdf();
      return `(${q(uid(NS.file, f[0]))},${q(STUDIO_ID)},${q(uid(NS.resource, f[0]))},${q(f[5])},`
           + `${q(f[2] === 'audio' ? 'audio/wav' : 'application/pdf')},${bytes.length},`
           + `'\\x${hex(bytes)}'::bytea,${q(uid(NS.user, f[6]))})`;
    }).join(',\n    ')};`);
  // Marcus's two tap classes get both.
  push(`insert into resource_assignment (id,studio_id,resource_id,scope,class_id) values
    ${row([uid(NS.assignment, 14), STUDIO_ID, uid(NS.resource, 14), 'class', classIds[4]!])},
    ${row([uid(NS.assignment, 15), STUDIO_ID, uid(NS.resource, 15), 'class', classIds[4]!])},
    ${row([uid(NS.assignment, 16), STUDIO_ID, uid(NS.resource, 14), 'class', classIds[5]!])};`);
  // And so does whatever class a student with their own login is actually in,
  // so signing in as one of them always shows a file that genuinely plays.
  push(`insert into resource_assignment (studio_id,resource_id,scope,class_id)
select distinct s.studio_id, ${q(uid(NS.resource, 14))}::uuid, 'class'::resource_scope, e.class_id
  from student s
  join enrolment e on e.student_id = s.id and e.status = 'active' and e.deleted_at is null
 where s.login_enabled
   and not exists (select 1 from resource_assignment a
                    where a.resource_id = ${q(uid(NS.resource, 14))} and a.class_id = e.class_id);`);

  // ── Feedback ─────────────────────────────────────────────────────────────
  // Written against real enrolments so every note belongs to a child who is
  // genuinely in that class. Some shared, some still a draft.
  const notes = [
    ['Lovely week', 'Really strong port de bras — the arms finally look unhurried and the shoulders stayed down all lesson.', 'Spotting on the turns. Pick one point on the back wall and stay with it.', 3, 0, true],
    ['Exam prep going well', 'Knows the whole barre without prompting now, and the timing is secure.', 'The reverence is rushed. Slow down and finish the arm before you step back.', 3, 2, true],
    ['Great energy', 'Picked up the new eight-count faster than anyone and helped two others with it.', 'Land more quietly — think about rolling through the foot.', 9, 6, true],
    ['Coming along', 'Much more confident in the centre than last term.', 'Practise the shuffle drill at the slower speed before trying it fast.', 4, 4, true],
    ['Careful this week', 'Working hard and clearly enjoying it.', 'Keep the knee tracking over the toe in plié — I will keep an eye on it.', 3, 4, false],
  ] as const;
  push(`
insert into feedback_note (id, studio_id, student_id, class_id, author_id, headline, going_well, work_on,
                           shared_at, share_with_student, share_with_guardian)
select ${q(uid(NS.feedback, 1))}, e.studio_id, e.student_id, e.class_id, c.teacher_id,
       'placeholder', 'placeholder', 'placeholder', null, true, true
  from enrolment e join class c on c.id = e.class_id
 where false;`);
  notes.forEach(([headline, well, work, classIdx, offset, shared], i) => {
    push(`
insert into feedback_note (id, studio_id, student_id, class_id, author_id, headline, going_well, work_on,
                           shared_at, share_with_student, share_with_guardian, created_at)
select ${q(uid(NS.feedback, i + 1))}, e.studio_id, e.student_id, e.class_id, c.teacher_id,
       ${q(headline)}, ${q(well)}, ${q(work)},
       ${shared ? q(addDays(base, -(i + 1)).toISOString()) : 'null'}, true, true,
       ${q(addDays(base, -(i + 1)).toISOString())}
  from enrolment e join class c on c.id = e.class_id
 where e.class_id = ${q(classIds[classIdx]!)} and e.status = 'active' and e.deleted_at is null
 order by e.student_id offset ${offset} limit 1;`);
  });

  // Progress against a small syllabus, for the students who have feedback.
  const skills: [string, string][] = [
    ['Plié — all positions', 'secure'], ['Port de bras', 'mastered'],
    ['Pirouette en dehors', 'developing'], ['Grand jeté', 'developing'],
    ['Musicality and timing', 'secure'], ['Reverence', 'not_started'],
  ];
  skills.forEach(([skill, level], i) => {
    push(`
insert into skill_assessment (id, studio_id, student_id, dance_style_id, skill, level, assessed_by, assessed_on)
select ${q(uid(NS.assessment, i + 1))}, f.studio_id, f.student_id, ${q(STYLE.ballet)}, ${q(skill)},
       ${q(level)}::assessment_level, f.author_id, ${q(iso(addDays(base, -4)))}
  from feedback_note f where f.id = ${q(uid(NS.feedback, 1))};`);
  });

  // Students who sign in see their skills in the styles they dance, so assess those
  // framework skills too (the free-text rows above predate frameworks and match none).
  out.push(`
select app.ensure_frameworks(id) from studio;
insert into skill_assessment (studio_id, student_id, dance_style_id, skill, skill_id, level, assessed_by, assessed_on)
select s.studio_id, s.id, f.dance_style_id, fs.name, fs.id,
       (array['mastered','secure','developing','secure','developing','not_started','not_started','not_started','not_started'])[fs.position]::assessment_level,
       (select id from staff_member where display_name = 'Freya Lindqvist' limit 1),
       current_date - 4
  from student s
  join skill_framework f on f.studio_id = s.studio_id and f.deleted_at is null
   and f.dance_style_id in (select c.dance_style_id from enrolment e join class c on c.id = e.class_id
                             where e.student_id = s.id and e.status = 'active' and e.deleted_at is null)
  join framework_skill fs on fs.framework_id = f.id and fs.deleted_at is null and fs.position <= 5
 where s.login_enabled;`);

  return out.join('\n') + '\n' + buildEventsAndRequests(ctx);
}

function buildEventsAndRequests(ctx: ActivityCtx): string {
  const { base, classIds, STAFF, LOC } = ctx as ActivityCtx & { LOC: Record<string, string> };
  const out: string[] = [];
  const push = (s: string) => out.push(s);
  const iso = (d: Date) => d.toISOString().slice(0, 10);
  const addDays = (d: Date, n: number) => { const x = new Date(d); x.setUTCDate(x.getUTCDate() + n); return x; };
  const at = (days: number, hhmm: string) => `${iso(addDays(base, days))}T${hhmm}:00Z`;

  // ── Events ───────────────────────────────────────────────────────────────
  const events: [number, string, string, string, number, string, string, string | null, number | null, number | null][] = [
    [1, 'competition', 'Thames Valley Dance Festival', 'Two days of solos, duets and troupes. Entries close three weeks before — let us know early if you would like to compete.', 26, '09:00', 'Watford Colosseum', null, 3500, 40],
    [2, 'show',        'Summer Show — Greenwich Theatre', 'Our whole-school show. Every class performs. Two rehearsals in the fortnight beforehand.', 48, '18:30', 'Greenwich Theatre', null, 1800, null],
    [3, 'exam',        'RAD Grade 3 Ballet examinations', 'Examiner visiting the Greenwich studio. Candidates should arrive 30 minutes early, hair in a bun.', 19, '10:00', 'Greenwich Studio', null, 6200, 14],
    [4, 'workshop',    'Commercial workshop with a guest choreographer', 'Open to Street Seniors and Contemporary Seniors. Two hours, finishing with a filmed routine.', 12, '14:00', 'Blackheath Studio', null, 2500, 24],
    [5, 'rehearsal',   'Summer Show — full dress rehearsal', 'Everyone in costume. Please arrive with hair and make-up done.', 45, '17:00', 'Greenwich Theatre', null, null, null],
  ];
  push(`insert into studio_event (id,studio_id,kind,status,title,description,starts_at,ends_at,venue,cost_minor,capacity,entries_close_on,requests_open,teacher_id) values
    ${events.map(e => row([uid(NS.event, e[0]), STUDIO_ID, e[1], 'published', e[2], e[3],
      at(e[4], e[5]), at(e[4], e[1] === 'competition' ? '17:00' : '20:30'), e[6], e[8], e[9],
      iso(addDays(base, Math.max(1, e[4] - 21))), true,
      e[1] === 'exam' ? STAFF.freya : e[1] === 'workshop' ? STAFF.tomasz : null])).join(',\n    ')};`);

  // Private lessons belong to one child, and only that family can see them.
  for (let i = 0; i < 4; i++) {
    push(`
insert into studio_event (id, studio_id, kind, status, title, description, starts_at, ends_at,
                          venue, teacher_id, student_id, cost_minor, requests_open)
select ${q(uid(NS.event, 20 + i))}, e.studio_id, 'private_lesson', 'published',
       'Private lesson — ' || s.first_name,
       'One-to-one, focusing on exam variations.',
       ${q(at(3 + i * 2, ['16:00','17:00','15:30','18:00'][i]!))},
       ${q(at(3 + i * 2, ['16:45','17:45','16:15','18:45'][i]!))},
       'Greenwich Studio', c.teacher_id, s.id, 3000, false
  from enrolment e join class c on c.id = e.class_id join student s on s.id = e.student_id
 where e.class_id = ${q(classIds[3]!)} and e.status = 'active' and e.deleted_at is null
 order by s.id offset ${i} limit 1;`);
  }

  // ── Who is going ─────────────────────────────────────────────────────────
  // A mix of confirmed places and requests still waiting on the studio, so the
  // owner's queue has something real in it.
  const cohorts: [number, string, string, number, number][] = [
    [1, uid(NS.event, 1), 'confirmed', 3, 0],   // competition, from Grade 3
    [2, uid(NS.event, 1), 'requested', 3, 6],
    [3, uid(NS.event, 3), 'confirmed', 3, 0],   // exam cohort
    [4, uid(NS.event, 4), 'requested', 9, 0],   // workshop, Street Seniors
    [5, uid(NS.event, 4), 'confirmed', 9, 4],
  ];
  cohorts.forEach(([n, eventId, status, classIdx, offset], i) => {
    const take = status === 'confirmed' ? 6 : 3;
    push(`
insert into event_participant (id, studio_id, event_id, student_id, status, decided_by, decided_at)
select gen_random_uuid(), e.studio_id, ${q(eventId)}, e.student_id, ${q(status)}::participant_status,
       ${status === 'confirmed' ? q(uid(NS.user, 1)) : 'null'},
       ${status === 'confirmed' ? q(addDays(base, -5).toISOString()) : 'null'}
  from enrolment e
 where e.class_id = ${q(classIds[classIdx]!)} and e.status = 'active' and e.deleted_at is null
 order by e.student_id offset ${offset} limit ${take}
on conflict (event_id, student_id) do nothing;`);
  });

  // Every private lesson has its own child confirmed on it.
  push(`
insert into event_participant (studio_id, event_id, student_id, status, decided_by, decided_at)
select ev.studio_id, ev.id, ev.student_id, 'confirmed', ${q(uid(NS.user, 1))}, now()
  from studio_event ev
 where ev.kind = 'private_lesson' and ev.student_id is not null
on conflict (event_id, student_id) do nothing;`);

  // ── A winter showcase with its production pack (round 2 F7) ─────────────
  // Three classes dance; Grade 3 has two items in a row (a quick change).
  push(`
insert into studio_event (id, studio_id, kind, status, title, description, starts_at, ends_at, venue, cost_minor, requests_open)
values (${q(uid(NS.event, 6))}, ${q(STUDIO_ID)}, 'show', 'published', 'Winter Showcase — Blackheath',
        'An evening showcase for Junior Tap, Grade 3 Ballet and Street Juniors.', ${q(at(33, '18:00'))}, ${q(at(33, '20:00'))},
        'Blackheath Community Hall', 1200, false);
insert into event_participant (studio_id, event_id, student_id, status, invited_class_id, decided_by, decided_at)
select distinct on (e.student_id) e.studio_id, ${q(uid(NS.event, 6))}, e.student_id, 'confirmed', e.class_id, ${q(uid(NS.user, 1))}, now()
  from enrolment e where e.class_id in (${[3, 4, 8].map(i => q(classIds[i]!)).join(',')}) and e.status = 'active' and e.deleted_at is null
 order by e.student_id, e.class_id
on conflict (event_id, student_id) do nothing;
insert into event_routine (studio_id, event_id, class_id, title, position, music, duration_sec) values
  (${q(STUDIO_ID)}, ${q(uid(NS.event, 6))}, ${q(classIds[4]!)}, 'Tap Happy', 1, 'Sing, Sing, Sing (edit)', 190),
  (${q(STUDIO_ID)}, ${q(uid(NS.event, 6))}, ${q(classIds[3]!)}, 'Waltz of the Flowers', 2, 'Tchaikovsky, Waltz of the Flowers', 240),
  (${q(STUDIO_ID)}, ${q(uid(NS.event, 6))}, ${q(classIds[3]!)}, 'Mazurka', 3, 'Character mazurka', 150),
  (${q(STUDIO_ID)}, ${q(uid(NS.event, 6))}, ${q(classIds[8]!)}, 'Level Up', 4, 'Clean radio edit', 200);
insert into costume_item (studio_id, event_id, routine_id, name, price_minor, charge_families)
select ${q(STUDIO_ID)}, r.event_id, r.id, v.name, v.price, v.charge
  from event_routine r join (values ('Tap Happy', 'Red waistcoat', 1500, true), ('Waltz of the Flowers', 'Flower dress', 2400, true),
                                    ('Mazurka', 'Character skirt', 0, false)) v(routine, name, price, charge) on v.routine = r.title
 where r.event_id = ${q(uid(NS.event, 6))};
update studio_event set costume_budget_minor = 120000 where id = ${q(uid(NS.event, 6))};
insert into event_helper_slot (studio_id, event_id, role, needed, routine_id)
select ${q(STUDIO_ID)}, r.event_id, 'Chaperone, dressing room 2', 2, r.id from event_routine r
 where r.event_id = ${q(uid(NS.event, 6))} and r.title = 'Waltz of the Flowers';`);

  // ── Uniform per class ────────────────────────────────────────────────────
  push(`
update class set uniform = array['Pink leotard', 'Pink ballet socks', 'Pink ballet shoes', 'Hair tied back'] where id = ${q(classIds[1]!)};
update class set uniform = array['Lilac leotard', 'Pink tights', 'Pink ballet shoes', 'Hair in a bun'], uniform_url = 'https://example.com/shop/ballet' where id = ${q(classIds[2]!)};
update class set uniform = array['Navy leotard', 'Pink tights', 'Pink ballet shoes', 'Black character shoes and skirt', 'Hair in a bun'], uniform_url = 'https://example.com/shop/ballet' where id = ${q(classIds[3]!)};
update class set uniform = array['School T-shirt', 'Black shorts or leggings', 'Black tap shoes'] where id = ${q(classIds[4]!)};`);

  // ── Requests waiting on the studio ───────────────────────────────────────
  const requests: [number, string, string, string, string, number][] = [
    [1, 'private_lesson', 'open',
     'Could we book a private before the exam?',
     'She is nervous about the reverence and I think half an hour one-to-one would settle her. Any evening except Thursday works for us.', 2],
    [2, 'question', 'answered',
     'Which shoes for Grade 3?',
     'Are the canvas ones fine or does she need leather for the exam?', 6],
    [3, 'medical_update', 'open',
     'New inhaler — please update her record',
     'The dose has changed and she now carries a blue inhaler in the front pocket of her bag rather than in the side.', 1],
    [4, 'event_interest', 'in_progress',
     'Interested in the festival',
     'We would love him to enter a solo if there is still space. Happy to pay the entry fee this week.', 3],
  ];
  requests.forEach(([n, kind, status, subject, body, daysAgo]) => {
    push(`
insert into studio_request (id, studio_id, family_id, student_id, kind, status, subject, body,
                            raised_by, answered_by, answered_at, answer, created_at)
select ${q(uid(NS.request, n))}, s.studio_id, s.family_id, s.id, ${q(kind)}::request_kind,
       ${q(status)}::request_status, ${q(subject)}, ${q(body)},
       (select g.user_id from guardian g where g.family_id = s.family_id and g.user_id is not null limit 1),
       ${status === 'answered' ? q(uid(NS.user, 5)) : 'null'},
       ${status === 'answered' ? q(addDays(base, -(daysAgo - 1)).toISOString()) : 'null'},
       ${status === 'answered'
          ? q('Canvas is absolutely fine for the exam — most of the class wear them. Leather lasts longer if you are buying new anyway.')
          : 'null'},
       ${q(addDays(base, -daysAgo).toISOString())}
  from student s
 where s.family_id in (${[1,2,3].map(x => q(uid(NS.family, x))).join(',')})
 order by s.id offset ${n - 1} limit 1;`);
  });

  return out.join('\n');
}

/* ---------------------------------------------------------------------------
   Small binary files, generated rather than checked in.
   Real bytes matter here: the demo's audio player and download link have to
   work, and a placeholder would be exactly the dead UI this build avoids.
   --------------------------------------------------------------------------- */
const hex = (b: Uint8Array) => Array.from(b, x => x.toString(16).padStart(2, '0')).join('');

/** 8 kHz, 8-bit mono WAV: eight wood-block-ish clicks, one per beat. */
function countInWav(): Uint8Array {
  const rate = 8000, beats = 8, beat = Math.round(rate * 0.5), n = beats * beat;
  const pcm = new Uint8Array(n);
  for (let i = 0; i < n; i++) {
    const into = i % beat;
    // A short decaying 1 kHz burst on the beat, silence in between.
    const env = into < rate * 0.05 ? 1 - into / (rate * 0.05) : 0;
    pcm[i] = 128 + Math.round(60 * env * Math.sin((2 * Math.PI * 1000 * i) / rate));
  }
  const out = new Uint8Array(44 + n);
  const view = new DataView(out.buffer);
  const ascii = (at: number, t: string) => { for (let i = 0; i < t.length; i++) out[at + i] = t.charCodeAt(i); };
  ascii(0, 'RIFF'); view.setUint32(4, 36 + n, true); ascii(8, 'WAVEfmt ');
  view.setUint32(16, 16, true); view.setUint16(20, 1, true); view.setUint16(22, 1, true);
  view.setUint32(24, rate, true); view.setUint32(28, rate, true);
  view.setUint16(32, 1, true); view.setUint16(34, 8, true);
  ascii(36, 'data'); view.setUint32(40, n, true);
  out.set(pcm, 44);
  return out;
}

/** A one-page PDF, written out by hand — no library, no binary blob in git. */
function termPlanPdf(): Uint8Array {
  const lines = [
    ['Junior Tap - this term', 20, 760],
    ['Northstar Dance Academy', 11, 738],
    ['Weeks 1-3   Shuffle, ball change, and keeping the knees soft.', 11, 700],
    ['Weeks 4-6   Time steps at two speeds. Counts called out loud.', 11, 682],
    ['Weeks 7-9   The routine, section by section.', 11, 664],
    ['Weeks 10-12 Whole routine, then the end-of-term showing.', 11, 646],
    ['At home     Five minutes of shuffles. Little and often beats an hour', 11, 610],
    ['            the night before.', 11, 594],
  ] as const;
  const content =
    'BT\n' + lines.map(([t, size, y]) =>
      `/F1 ${size} Tf 1 0 0 1 62 ${y} Tm (${t.replace(/([()\\])/g, '\\$1')}) Tj`).join('\n') + '\nET\n';

  const objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] '
      + '/Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>',
    `<< /Length ${content.length} >>\nstream\n${content}endstream`,
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
  ];

  let pdf = '%PDF-1.4\n';
  const offsets: number[] = [];
  objects.forEach((body, i) => { offsets.push(pdf.length); pdf += `${i + 1} 0 obj\n${body}\nendobj\n`; });
  const xref = pdf.length;
  pdf += `xref\n0 ${objects.length + 1}\n0000000000 65535 f \n`
       + offsets.map(o => `${String(o).padStart(10, '0')} 00000 n \n`).join('')
       + `trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;

  const out = new Uint8Array(pdf.length);
  for (let i = 0; i < pdf.length; i++) out[i] = pdf.charCodeAt(i) & 0xff;
  return out;
}

/* ==========================================================================
   The platform: Swayvo's own staff, and other schools on the service
   ========================================================================== */
export const PLATFORM_ADMIN = uid(NS.user, 190);

function buildPlatform(): string {
  const q = (v: unknown) => (v === null ? 'null' : `'${String(v).replace(/'/g, "''")}'`);
  const S = OTHER_STUDIOS;
  return `
-- Northstar is a paying customer on the Studio plan.
update studio set plan_id = (select id from plan where code = 'studio'), status = 'active',
                  brand_colour = '#1e3a8a', logo_url = ${q(NORTHSTAR_LOGO)},
                  created_at = now() - interval '2 years 3 months'
 where id = ${q(STUDIO_ID)};
-- Only Northstar holds sample records; onboarding says so only there (UR-11).
update studio set sample_data = true where id = ${q(STUDIO_ID)};

insert into user_account (id, email, full_name) values
  (${q(PLATFORM_ADMIN)}, 'jordan@swayvo.example', 'Jordan Ellis'),
  (${q(uid(NS.user, 191))}, 'elena@kestrelballet.example', 'Elena Marsh'),
  (${q(uid(NS.user, 192))}, 'tom@pointeandflex.example', 'Tom Hadley');
insert into platform_admin (user_id, role) values (${q(PLATFORM_ADMIN)}, 'super_admin');

insert into studio (id, name, slug, contact_email, plan_id, status, trial_ends_on, status_reason, suspended_at, created_at) values
  (${q(S.riverside)}, 'Riverside School of Dance', 'riverside-school-of-dance', 'hello@riversidedance.example',
     (select id from plan where code = 'trial'), 'trialling', current_date + 9, null, null, now() - interval '21 days'),
  (${q(S.kestrel)}, 'Kestrel Ballet School', 'kestrel-ballet-school', 'elena@kestrelballet.example',
     (select id from plan where code = 'starter'), 'active', null, null, null, now() - interval '8 months'),
  (${q(S.pointe)}, 'Pointe & Flex Dance Co', 'pointe-and-flex', 'tom@pointeandflex.example',
     (select id from plan where code = 'starter'), 'suspended', null,
     'Subscription unpaid since September — two reminders sent', now() - interval '6 days', now() - interval '14 months');

update studio set theme = 'urban', brand_colour = '#c6f432', brand_secondary = '#8b5cf6' where id = ${q(S.kestrel)};
-- Kestrel lets its teachers see their Kestrel classes in full from other schools (UR-47, 0055);
-- Northstar keeps the default, busy times only.
update studio set staff_timetable_sharing = 'details' where id = ${q(S.kestrel)};
insert into membership (user_id, studio_id, role) values
  (${q(uid(NS.user, 191))}, ${q(S.kestrel)}, 'owner'),
  (${q(uid(NS.user, 192))}, ${q(S.pointe)}, 'owner');

-- Riverside's owner has been invited but has not accepted yet.
insert into studio_invitation (studio_id, email, full_name, role, token_hash, invited_by, created_at, expires_at) values
  (${q(S.riverside)}, 'amy@riversidedance.example', 'Amy Chen', 'owner',
   app.hash_token(gen_random_uuid()::text), ${q(PLATFORM_ADMIN)}, now() - interval '3 days', now() + interval '11 days');

-- A little of Kestrel's own school, so the console's counts are not all zero.
insert into location (id, studio_id, name, city) values (${q(uid(NS.location, 190))}, ${q(S.kestrel)}, 'Kestrel Hall', 'Lewes');
insert into family (id, studio_id, name) values
  (${q(uid(NS.family, 190))}, ${q(S.kestrel)}, 'Abbott family'),
  (${q(uid(NS.family, 191))}, ${q(S.kestrel)}, 'Brennan family');
insert into student (studio_id, family_id, first_name, last_name, date_of_birth) values
  (${q(S.kestrel)}, ${q(uid(NS.family, 190))}, 'Martha', 'Abbott', current_date - interval '9 years'),
  (${q(S.kestrel)}, ${q(uid(NS.family, 190))}, 'Jude', 'Abbott', current_date - interval '6 years'),
  (${q(S.kestrel)}, ${q(uid(NS.family, 191))}, 'Orla', 'Brennan', current_date - interval '11 years');
insert into location (studio_id, name, city) values (${q(S.pointe)}, 'The Mill', 'Brighton');

-- Adults drop in on Thursday evenings, by the class or with a pack (R-034).
insert into class (id, studio_id, term_id, dance_style_id, location_id, teacher_id, name, day_of_week, start_time, duration_min,
                   capacity, age_min, price_minor, pricing, trials_enabled, description, level_note, what_to_bring)
select ${q(uid(NS.class, 191))}, ${q(STUDIO_ID)}, (select id from term where studio_id = ${q(STUDIO_ID)} order by starts_on desc limit 1),
       (select id from dance_style where studio_id = ${q(STUDIO_ID)} and name = 'Contemporary'),
       (select id from location where studio_id = ${q(STUDIO_ID)} order by name limit 1),
       (select id from staff_member where user_id = ${q(uid(NS.user, 3))} and studio_id = ${q(STUDIO_ID)}),
       'Adult Contemporary (drop-in)', 4, '20:00', 60, 16, 18, 1200, 'drop_in', false,
       'For adults, all levels. Come when you can: pay per class or buy a pack.',
       'All levels, including complete beginners', 'Comfortable clothes you can move in; bare feet or socks. Bring water.';
select app.generate_class_sessions(${q(uid(NS.class, 191))});
insert into class_pack (studio_id, name, classes, price_minor, valid_days) values
  (${q(STUDIO_ID)}, '5-class pack', 5, 5000, 90), (${q(STUDIO_ID)}, '10-class pack', 10, 9000, 180);

-- Priya also teaches one class at Kestrel: one login, two schools (R-031).
insert into membership (user_id, studio_id, role, created_at) values (${q(uid(NS.user, 3))}, ${q(S.kestrel)}, 'teacher', now() + interval '1 minute');
insert into staff_member (id, studio_id, user_id, display_name) values (${q(uid(NS.staff, 190))}, ${q(S.kestrel)}, ${q(uid(NS.user, 3))}, 'Priya Raman');
insert into dance_style (id, studio_id, name, colour) values (${q(uid(NS.style, 190))}, ${q(S.kestrel)}, 'Contemporary', 'teal');
insert into term (id, studio_id, name, starts_on, ends_on, status) values
  (${q(uid(NS.term, 190))}, ${q(S.kestrel)}, 'Autumn', current_date - 40, current_date + 50, 'published');
insert into class (id, studio_id, term_id, dance_style_id, location_id, teacher_id, name, day_of_week, start_time, duration_min, capacity, price_minor)
  values (${q(uid(NS.class, 190))}, ${q(S.kestrel)}, ${q(uid(NS.term, 190))}, ${q(uid(NS.style, 190))}, ${q(uid(NS.location, 190))},
          ${q(uid(NS.staff, 190))}, 'Kestrel Contemporary', 3, '18:00', 60, 12, 6000);
select app.generate_class_sessions(${q(uid(NS.class, 190))});
insert into enrolment (studio_id, class_id, student_id, status, started_on)
  select ${q(S.kestrel)}, ${q(uid(NS.class, 190))}, id, 'active', current_date - 30 from student where studio_id = ${q(S.kestrel)} and first_name = 'Martha';

-- Every trial gets a child record and emergency contact (migration 0023).
do $$ declare t record; begin
  for t in select id from trial where student_id is null and deleted_at is null loop
    perform app.ensure_trial_student(t.id);
  end loop;
end $$;

-- Freya has let Swayvo support look at Northstar while they help with invoices.
insert into support_access_grant (studio_id, granted_by, reason, expires_at, created_at) values
  (${q(STUDIO_ID)}, ${q(uid(NS.user, 1))}, 'Help setting up this term''s invoices', now() + interval '2 days', now() - interval '2 hours');
insert into audit_log (studio_id, actor_id, action, entity, summary, at) values
  (${q(STUDIO_ID)}, ${q(uid(NS.user, 1))}, 'grant', 'support_access_grant',
   'Swayvo support may view the account, read-only, for 48 hours: Help setting up this term''s invoices', now() - interval '2 hours');
`;
}
