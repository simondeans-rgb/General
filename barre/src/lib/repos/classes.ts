/** Classes, capacity and the enquiry funnel. */

export type ClassRow = {
  id: string; name: string; style: string | null; colour: string | null; level: string | null;
  teacher: string | null; location: string | null; room: string | null;
  day_of_week: number; start_time: string; duration_min: number;
  capacity: number; enrolled: number; waiting: number; pct: number | null;
  age_min: number | null; age_max: number | null; price_minor: number;
  trials_enabled: boolean; sessions_left: number; term_id: string; pricing: string;
};

export const CLASSES = `
select c.id, c.name, ds.name as style, ds.colour, lv.name as level,
       st.display_name as teacher, l.name as location, r.name as room,
       c.day_of_week, c.start_time, c.duration_min, c.capacity,
       app.class_enrolled_count(c.id) as enrolled,
       app.class_waitlist_count(c.id) as waiting,
       round(100.0 * app.class_enrolled_count(c.id) / nullif(c.capacity,0))::int as pct,
       c.age_min, c.age_max, c.price_minor, c.trials_enabled, c.term_id, c.pricing::text as pricing,
       (select count(*)::int from class_session cs
         where cs.class_id = c.id and cs.deleted_at is null
           and cs.starts_at > now() and cs.status = 'scheduled') as sessions_left
  from class c
  left join dance_style ds on ds.id = c.dance_style_id
  left join level lv on lv.id = c.level_id
  left join staff_member st on st.id = c.teacher_id
  left join location l on l.id = c.location_id
  left join room r on r.id = c.room_id
 where c.deleted_at is null
 order by c.day_of_week, c.start_time`;

export const CLASS_ROSTER = `
select s.id, e.id as enrolment_id, s.first_name, s.last_name, s.date_of_birth, e.started_on,
       -- A planned move (UR-52): leaving on ended_on, or joining on started_on.
       case when e.moved_to is not null then e.ended_on end as leaving_on,
       (select c2.name from enrolment e2 join class c2 on c2.id = e2.class_id where e2.id = e.moved_to) as leaving_to,
       case when e.moved_from is not null and e.started_on > current_date then e.started_on end as joining_on,
       f.name as family_name, f.id as family_id,
       coalesce((select m.requires_alert from medical_record m
                  where m.student_id = s.id and m.deleted_at is null), false) as has_alert,
       (select round(100.0 * count(*) filter (where ar.status in ('present','late'))
                     / nullif(count(*),0))::int
          from attendance_record ar
          join class_session cs on cs.id = ar.session_id and cs.class_id = e.class_id
         where ar.student_id = s.id and ar.deleted_at is null) as attendance_pct
  from enrolment e
  join student s on s.id = e.student_id
  join family f on f.id = s.family_id
 where e.class_id = $1 and e.status = 'active' and e.deleted_at is null
 order by s.last_name, s.first_name`;

export const CLASS_WAITLIST = `
select w.id, (row_number() over (order by w.position))::int as position, w.status, w.offer_expires_at,
       s.first_name, s.last_name, s.date_of_birth, f.name as family_name
  from waitlist_entry w
  join student s on s.id = w.student_id
  join family f on f.id = s.family_id
 where w.class_id = $1 and w.status in ('waiting','offered') and w.deleted_at is null
 order by w.position`;

/* ── Enquiry funnel ─────────────────────────────────────────────────────── */
export type FunnelRow = { stage: string; n: number };

export const FUNNEL = `
select
  count(*)::int as total,
  count(*) filter (where stage in ('trial_booked','trial_attended','trial_missed','enrolled'))::int as booked,
  count(*) filter (where stage in ('trial_attended','enrolled'))::int as attended,
  count(*) filter (where stage = 'enrolled')::int as converted,
  count(*) filter (where stage = 'closed_lost')::int as lost
from enquiry where deleted_at is null`;

export type EnquiryRow = { id: string; stage: string; contact_name: string; contact_email: string | null;
  contact_phone: string | null; child_name: string | null; child_dob: string | Date | null; source: string | null;
  next_action_on: string | null; created_at: string; class_name: string | null; colour: string | null;
  interest_class_id: string | null; student_id: string | null; closed_reason: string | null;
  live_trial: boolean; trial_starts_at: string | null };

export const ENQUIRIES = `
select e.id, e.stage, e.contact_name, e.contact_email, e.contact_phone,
       e.child_name, e.child_dob, e.source, e.next_action_on, e.created_at,
       c.name as class_name, ds.colour, e.interest_class_id, e.student_id, e.closed_reason,
       exists (select 1 from trial t where t.enquiry_id = e.id and t.deleted_at is null
                 and t.status in ('requested','booked')) as live_trial,
       (select cs.starts_at from trial t join class_session cs on cs.id = t.session_id
         where t.enquiry_id = e.id and t.deleted_at is null and t.status in ('requested','booked')
         order by cs.starts_at limit 1) as trial_starts_at
  from enquiry e
  left join class c on c.id = e.interest_class_id
  left join dance_style ds on ds.id = c.dance_style_id
 where e.deleted_at is null
 order by
   array_position(array['trial_attended','follow_up','trial_booked','trial_requested',
                        'enquiry','trial_missed','enrolled','closed_lost']::text[], e.stage::text),
   e.next_action_on nulls last`;

export const TERMS = `
select t.id, t.name, t.starts_on, t.ends_on, t.status,
       (select count(*)::int from class c where c.term_id = t.id and c.deleted_at is null) as classes
  from term t where t.deleted_at is null order by t.starts_on desc`;

export const LOCATIONS = `
select l.id, l.name, l.address_line1, l.city, l.postcode,
       (select count(*)::int from room r where r.location_id = l.id and r.deleted_at is null) as rooms,
       (select count(*)::int from class c where c.location_id = l.id and c.deleted_at is null) as classes
  from location l where l.deleted_at is null order by l.name`;

/* ── Building the timetable ─────────────────────────────────────────────── */

/** Everything the class form needs to offer, in one round trip each. */
export const STYLES    = `select id, name, colour from dance_style where deleted_at is null order by name`;
export const LEVELS    = `select id, name from level where deleted_at is null order by sort_order, name`;
export const ROOMS     = `select r.id, r.name, r.location_id, r.capacity, l.name as location
                            from room r join location l on l.id = r.location_id
                           where r.deleted_at is null order by l.name, r.name`;
export const TEACHERS  = `select id, display_name from staff_member
                           where deleted_at is null and status = 'active' order by display_name`;
export const OPEN_TERMS = `select id, name, starts_on, ends_on from term
                            where deleted_at is null and status <> 'archived'
                            order by starts_on desc`;

export type ClassDraft = {
  id?: string;
  name: string; term_id: string; dance_style_id: string; level_id: string | null;
  location_id: string; room_id: string | null; teacher_id: string | null;
  day_of_week: number; start_time: string; duration_min: number;
  capacity: number; age_min: number | null; age_max: number | null;
  price_minor: number; trials_enabled: boolean; waitlist_enabled: boolean;
  visibility: 'public' | 'unlisted' | 'private';
  pricing: 'term' | 'monthly' | 'one_off' | 'drop_in'; trial_price_minor: number | null;
  assistant_id: string | null; prerequisites: string | null; description: string | null;
  trial_needs_approval: boolean;
};

export const CREATE_CLASS = `
insert into class (studio_id, term_id, dance_style_id, level_id, location_id, room_id,
                   teacher_id, name, day_of_week, start_time, duration_min, capacity,
                   age_min, age_max, price_minor, pricing, trials_enabled, waitlist_enabled,
                   visibility, trial_price_minor, assistant_id, prerequisites,
                   description, trial_needs_approval)
select t.studio_id, t.id, $2, $3, $4, $5, $6, $7, $8, $9::time, $10, $11,
       $12, $13, $14, $18::pricing_model, $15, $16, $17::class_visibility,
       $19, $20, nullif(btrim($21), ''), nullif(btrim($22), ''), $23
  from term t where t.id = $1
returning id`;

export const UPDATE_CLASS = `
update class set dance_style_id = $2, level_id = $3, location_id = $4, room_id = $5,
                 teacher_id = $6, name = $7, day_of_week = $8, start_time = $9::time,
                 duration_min = $10, capacity = $11, age_min = $12, age_max = $13,
                 price_minor = $14, trials_enabled = $15, waitlist_enabled = $16,
                 visibility = $17::class_visibility, pricing = $18::pricing_model,
                 trial_price_minor = $19, assistant_id = $20, prerequisites = nullif(btrim($21), ''),
                 description = nullif(btrim($22), ''), trial_needs_approval = $23, updated_at = now()
 where id = $1
returning id`;

/** Lay the term's sessions down for a brand new class. */
export const GENERATE_SESSIONS = `select app.generate_class_sessions($1) as made`;
/** Create or update a class with its public extras and sessions, as one call
 *  (0089): $1 the class (null to create), $2 the term, $3 the 22 fields of
 *  CREATE_CLASS $2…$23 as a JSON array, $4 level note, $5 what to bring,
 *  $6 whether the time moved (rebuild the timetable). */
export const SAVE_CLASS = `select * from app.save_class($1::uuid, $2::uuid, $3::jsonb, $4, $5, coalesce($6::boolean, false))`;

/** Rebuild the untouched future sessions after a class moves day or time.
 *  Sessions with a register already taken are left where they are. */
export const RESCHEDULE_CLASS = `select app.reschedule_class($1) as net`;

/** The saved shape of one class, for the edit form. */
export const CLASS_FOR_EDIT = `
select c.id, c.name, c.term_id, c.dance_style_id, c.level_id, c.location_id, c.room_id,
       c.teacher_id, c.day_of_week, c.start_time, c.duration_min, c.capacity,
       c.age_min, c.age_max, c.price_minor, c.trials_enabled, c.waitlist_enabled,
       c.visibility::text as visibility, c.pricing::text as pricing, c.trial_price_minor,
       c.assistant_id, c.prerequisites, c.description, c.trial_needs_approval,
       (select count(*)::int from class_session cs
         where cs.class_id = c.id and cs.deleted_at is null and cs.starts_at > now()) as future_sessions
  from class c where c.id = $1 and c.deleted_at is null`;

/* ── Moving people through the pipeline ─────────────────────────────────── */

/** A plain insert: app.enforce_capacity refuses a thirteenth child in a class
 *  of twelve, and enrolment_one_active_place refuses the same child twice. */
export const ENROL = `
insert into enrolment (studio_id, class_id, student_id, status, started_on, note, created_by)
select c.studio_id, c.id, $2, 'active', coalesce($3::date, current_date),
       nullif(btrim($4),''), auth.uid()
  from class c where c.id = $1
returning id`;

/** Withdrawing offers the freed place to whoever has waited longest, and
 *  returns that waiting-list entry so the UI can say who was offered it. */
export const WITHDRAW = `select app.withdraw_enrolment($1, $2) as offered`;

export const MOVE_CLASS = `
update enrolment set class_id = $2, updated_at = now(),
       note = coalesce(nullif(btrim($3),''), note)
 where id = $1 and status = 'active'
returning id`;

export const JOIN_WAITLIST = `
insert into waitlist_entry (studio_id, class_id, student_id, status, position, note)
select c.studio_id, c.id, $2, 'waiting', 0, nullif(btrim($3),'')
  from class c where c.id = $1
returning id, position`;

export const OFFER_PLACE   = `select app.offer_waitlist_place($1, $2) as ok`;
export const ACCEPT_PLACE  = `select app.accept_waitlist_place($1) as enrolment_id`;
export const DECLINE_PLACE = `select app.decline_waitlist_place($1, $2) as ok`;

/** Every trial has a child record with an emergency contact (0023), so the
 *  child is on the register. Either an existing child, or a new one. */
export const BOOK_TRIAL = `select app.book_trial($1, $2, $3::jsonb) as id`;
/** p_on: the first day in the new class; today when null. A future day plans
 *  the move; a past one (office only, this term) records it (UR-52). */
export const TRANSFER = `select app.transfer_enrolment($1, $2, $3, $4::date) as id`;
export const CANCEL_MOVE = `select app.cancel_class_move($1)`;
export type MovePreview = { on_day: string; earliest: string; from_left: number; from_total: number;
  from_invoiced_minor: string; from_unused_minor: string; to_left: number; to_total: number;
  to_charge_minor: string; note: string };
export const MOVE_PREVIEW = `select * from app.move_preview($1, $2, $3::date)`;
export const CLASS_OPTIONS = `
select c.id, c.name, app.class_enrolled_count(c.id) as enrolled, c.capacity
  from class c where c.deleted_at is null order by c.day_of_week, c.start_time`;

/** Classes a student could move to (UR-52): ages, price and free places. */
export type MoveOption = { id: string; name: string; day_of_week: number; start_time: string;
  age_min: number | null; age_max: number | null; price_minor: number; pricing: string;
  capacity: number; free: number };
export const MOVE_OPTIONS = `
select c.id, c.name, c.day_of_week, c.start_time, c.age_min, c.age_max, c.price_minor, c.pricing::text as pricing,
       c.capacity, app.class_free_places(c.id) as free
  from class c
 where c.deleted_at is null and c.id <> $1
   and c.term_id in (select t.id from term t where t.deleted_at is null and t.status <> 'archived')
 order by c.day_of_week, c.start_time`;

/** A student's places, for moving one from their record. */
export const STUDENT_PLACES = `
select e.id as enrolment_id, c.id as class_id, c.name, c.day_of_week, c.start_time, c.price_minor, c.pricing::text as pricing,
       case when e.moved_to is not null then e.ended_on end as leaving_on,
       case when e.moved_from is not null and e.started_on > current_date then e.started_on end as joining_on
  from enrolment e join class c on c.id = e.class_id
 where e.student_id = $1 and e.status = 'active' and e.deleted_at is null
 order by c.day_of_week, c.start_time`;

export const TRIAL_OUTCOME = `select app.record_trial_outcome($1, $2, $3) as ok`;
export const CONVERT_TRIAL = `select app.convert_trial($1, $2) as enrolment_id`;

export type TrialRow = {
  id: string; status: string; starts_at: string; class_name: string;
  student_name: string | null; student_id: string | null;
  contact_name: string | null; enquiry_id: string | null;
};

export const TRIALS = `
select t.id, t.status::text as status, cs.starts_at, c.name as class_name,
       case when s.id is null then null
            else s.first_name || ' ' || s.last_name end as student_name,
       s.id as student_id, e.contact_name, t.enquiry_id
  from trial t
  join class c on c.id = t.class_id
  left join class_session cs on cs.id = t.session_id
  left join student s on s.id = t.student_id
  left join enquiry e on e.id = t.enquiry_id
 where t.deleted_at is null
 order by (t.status in ('requested','booked')) desc, cs.starts_at nulls last`;

/** Upcoming sessions of one class, for booking a trial into a real date. */
export const CLASS_SESSIONS_AHEAD = `
select cs.id, cs.starts_at
  from class_session cs
 where cs.class_id = $1 and cs.deleted_at is null
   and cs.starts_at > now() and cs.status = 'scheduled'
 order by cs.starts_at limit 8`;

/** Children not already in a given class — the candidates to enrol. */
export const ENROLLABLE_STUDENTS = `
select s.id, s.first_name, s.last_name, s.date_of_birth, f.name as family_name
  from student s
  join family f on f.id = s.family_id
 where s.deleted_at is null and s.left_on is null
   and not exists (select 1 from enrolment e
                    where e.student_id = s.id and e.class_id = $1
                      and e.status = 'active' and e.deleted_at is null)
 order by s.last_name, s.first_name`;

/** Who can be enrolled or wait for a class: not in it, not already waiting,
 *  with their age and whether the class's age range suits them (UR-19). */
export type Candidate = { id: string; first_name: string; last_name: string; date_of_birth: string | Date;
  family_name: string; age: number; in_range: boolean; enrolled: boolean; waiting: boolean };
export const CLASS_CANDIDATES = `select * from app.class_candidates($1) where not enrolled and not waiting`;

/** Free places: capacity less active places and offers still waiting for an answer. */
export const CLASS_FREE = `
select app.class_free_places($1) as free, app.class_live_offers($1) as offers,
       (select waitlist_offer_days from studio s join class c on c.studio_id = s.id where c.id = $1) as offer_days`;

/** An enquiry's notes, newest first: the reception call log (F10). */
export type EnquiryNote = { id: string; body: string; created_at: string; author: string | null };
export const ENQUIRY_NOTES = `
select n.id, n.body, n.created_at, u.full_name as author
  from enquiry_note n left join user_account u on u.id = n.created_by
 where n.enquiry_id = $1 and n.deleted_at is null
 order by n.created_at desc, n.id`;
/** A note, and optionally the next follow-up date (null leaves the date as it is). */
export const ADD_ENQUIRY_NOTE = `select app.add_enquiry_note($1, $2, $3::date) as id`;
/** Set, or clear with null, when to follow up. Today reminds on the day. */
export const SET_ENQUIRY_FOLLOW_UP = `select app.set_enquiry_follow_up($1, $2::date) as ok`;

/** Closing an enquiry as lost, with the reason (UR-18). */
export const CLOSE_ENQUIRY = `select app.close_enquiry($1, $2) as ok`;

export const SET_ENQUIRY_STAGE = `
update enquiry set stage = $2::enquiry_stage, updated_at = now(),
       next_action_on = $3::date
 where id = $1
returning id`;

/** Terms, newest first, with which one is running today. */
export const TERM_TABS = `
select t.id, t.name, t.starts_on, t.ends_on, current_date between t.starts_on and t.ends_on as current,
       (select count(*)::int from class c where c.term_id = t.id and c.deleted_at is null) as classes
  from term t where t.deleted_at is null and t.status <> 'archived' order by t.starts_on desc`;
export type TermRow = { id: string; name: string; starts_on: string; ends_on: string; current: boolean; classes: number };

/** Duplicate classes, or carry them into another term (migration 0025). */
export const COPY_CLASSES = `select app.copy_classes($1::uuid[], $2, $3) as r`;
export type CopyResult = { classes: number; sessions: number; enrolled: number; skipped: number;
                           not_fitted: { student: string; class: string }[] };

/** A phone call or walk-in, written down (R-014). Notifies the office as usual. */
export const CREATE_ENQUIRY = `
insert into enquiry (studio_id, contact_name, contact_phone, contact_email, child_name, child_dob,
                     interest_class_id, source, next_action_on, created_by)
select s.id, btrim($1), nullif(btrim($2), ''), nullif(lower(btrim($3)), ''), nullif(btrim($4), ''), $5::date,
       $6::uuid, $7, coalesce($8::date, current_date + 2), auth.uid()
  from studio s where s.deleted_at is null and app.is_admin(s.id) limit 1
returning id`;

/* ── What the public page says about a class (UR-20) ───────────────────── */
// Kept apart from CREATE/UPDATE_CLASS so those statements stay as they are.
export type ClassPublicExtra = { level_note: string | null; what_to_bring: string | null };
export const CLASS_PUBLIC_EXTRA = `select level_note, what_to_bring from class where id = $1`;
export const SET_CLASS_PUBLIC_EXTRA = `
update class set level_note = nullif(btrim($2), ''), what_to_bring = nullif(btrim($3), ''), updated_at = now()
 where id = $1 returning id`;

/* ── Round 6: what "Start next term" will do, before it does it (SW-016, 0081) ── */
export const TERM_PREVIEW = `select app.term_transition_preview($1::uuid[], $2, $3) as p`;
export type TermPreview = {
  term: { id: string; name: string; starts_on: string; ends_on: string };
  classes: { id: string; name: string; day_of_week: number; start_time: string; capacity: number; skipped: boolean;
             carried: number; not_fitted: string[]; price_minor: number; pricing: string }[];
  room_clashes: { a: string; b: string; room: string; day_of_week: number; at: string }[];
  teacher_clashes: { a: string; b: string; teacher: string; day_of_week: number; at: string }[];
  fees: { family_id: string; family: string; old_minor: number; new_minor: number }[];
  fees_unchanged: number;
  unanswered: { child: string; class: string | null; respond_by: string; round_status: string }[];
  kept: { registers: number; enrolments: number; invoices: number; feedback: number };
};
