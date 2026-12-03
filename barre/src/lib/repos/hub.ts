import type { Stamp } from '@/lib/format';

/**
 * Student and Parent hubs.
 *
 * These queries carry no `where student_id = ?` clause. Row level security has
 * already narrowed the rows to the signed-in person, and repeating the filter
 * here would mask a policy mistake rather than defend against one.
 *
 * One exception is deliberate: feedback_note.private_note is never selected.
 * It is a staff-only field on a row a family is allowed to read, so the column
 * is withheld by every query that a family can reach. There is a test that
 * fails if it ever appears here.
 */

export type Resource = {
  id: string; kind: 'video' | 'audio' | 'document' | 'link';
  title: string; description: string | null; category: string | null;
  url: string | null; poster_url: string | null; duration_sec: number | null;
  storage_path: string | null; file_name: string | null;
  mime_type: string | null; size_bytes: number | null;
  scope_label: string | null;
  /** Media that shows children (0057). */
  shows_children?: boolean; for_all_staff?: boolean; no_identifiable_children?: boolean;
  /** Staff only (null for families): who is named and whether families can see it. */
  named?: number | null; without_consent?: number | null;
  family_visible?: boolean | null; needs_names?: boolean | null;
};

/** The children-in-it columns, for any query over `resource r`. The status
 *  function returns nothing for families, so those columns stay null. */
const MEDIA_COLUMNS = `r.shows_children, r.for_all_staff, r.no_identifiable_children,
       cs.named, cs.without_consent, cs.family_visible, cs.needs_names`;
const MEDIA_JOIN = `left join lateral app.resource_child_status(r.id) cs on r.shows_children`;

export const RESOURCES = `
select r.id, r.kind, r.title, r.description, r.category, r.url, r.poster_url, r.duration_sec,
       r.storage_path, f.file_name, f.mime_type, f.size_bytes, ${MEDIA_COLUMNS},
       (select string_agg(distinct coalesce(c.name, lv.name, 'Everyone'), ', ')
          from resource_assignment a
          left join class c on c.id = a.class_id
          left join level lv on lv.id = a.level_id
         where a.resource_id = r.id and a.deleted_at is null) as scope_label
  from resource r
  left join resource_file f on f.resource_id = r.id and f.deleted_at is null
  ${MEDIA_JOIN}
 where r.deleted_at is null
 order by r.kind, r.category nulls last, r.title`;

export type Feedback = {
  id: string; headline: string | null; going_well: string | null; work_on: string | null;
  created_at: Stamp; shared_at: Stamp | null;
  /** Set when a teacher changed it after sharing (UR-25). */
  edited_at?: Stamp | null; style?: string | null; class_id?: string | null;
  /** One comment for the whole class (SW-010, 0078). */
  class_comment?: string | null;
  /** "To work on" linked to class material (UR-43). */
  resource_title?: string | null; resource_url?: string | null;
  class_name: string | null; author: string | null;
  student_name: string; student_id: string;
};

/** Shared notes only — the policy enforces it, and the column list withholds
 *  the staff-only note regardless. */
export const STUDENT_FEEDBACK = `
select f.id, f.headline, f.going_well, f.work_on, f.created_at, f.shared_at, f.edited_at, f.class_comment,
       c.name as class_name, sm.display_name as author, ds.name as style, f.class_id,
       r.title as resource_title, r.url as resource_url,
       s.first_name || ' ' || s.last_name as student_name, s.id as student_id
  from feedback_note f
  join student s on s.id = f.student_id
  left join class c on c.id = f.class_id
  left join dance_style ds on ds.id = c.dance_style_id
  left join resource r on r.id = f.work_on_resource_id and r.deleted_at is null
  left join staff_member sm on sm.id = f.author_id
 where f.deleted_at is null and f.shared_at is not null
 order by f.shared_at desc`;

export const MY_ASSESSMENTS = `
select a.id, a.skill, a.level, a.assessed_on, a.note,
       ds.name as style, s.first_name as student_name
  from skill_assessment a
  join student s on s.id = a.student_id
  left join dance_style ds on ds.id = a.dance_style_id
 where a.deleted_at is null
 order by s.first_name, a.skill`;

export type EventRow = {
  id: string; kind: string; title: string; description: string | null;
  starts_at: Stamp; ends_at: Stamp | null; venue: string | null;
  cost_minor: number | null; capacity: number | null; entries_close_on: string | null;
  requests_open: boolean; teacher: string | null; student_id: string | null;
  going: number; my_status: string | null; my_student: string | null;
  my_invite?: string | null; rehearsals?: { title: string; starts_at: string }[];
  mine?: { id: string; student_id: string; first_name: string; status: string }[];
  notices?: { subject: string | null; body: string; sent_at: string }[];
  routines?: { title: string; costume: string | null; position: number }[];
};
export const ANSWER_INVITE = `select app.answer_invitation($1, $2) as r`;

export const EVENTS = `
select ev.id, ev.kind, ev.title, ev.description, ev.starts_at, ev.ends_at, ev.venue,
       ev.cost_minor, ev.capacity, ev.entries_close_on, ev.requests_open,
       sm.display_name as teacher, ev.student_id,
       app.event_places(ev.id) as going,
       -- Each of my children on this event, with their own status (UR-50).
       -- RLS keeps event_participant to my own children.
       coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'student_id', s.id, 'first_name', s.first_name, 'status', p.status::text)
                                  order by s.date_of_birth)
                   from event_participant p join student s on s.id = p.student_id
                  where p.event_id = ev.id and p.deleted_at is null), '[]') as mine,
       (select p.status::text from event_participant p
         where p.event_id = ev.id and p.deleted_at is null
         order by array_position(array['confirmed','invited','requested','waitlisted','declined','withdrawn'], p.status::text) limit 1) as my_status,
       (select string_agg(s.first_name, ' & ' order by s.date_of_birth) from event_participant p join student s on s.id = p.student_id
         where p.event_id = ev.id and p.deleted_at is null and p.status not in ('declined', 'withdrawn')) as my_student,
       (select p.id from event_participant p where p.event_id = ev.id and p.deleted_at is null
           and p.status = 'invited' limit 1) as my_invite,
       coalesce((select jsonb_agg(jsonb_build_object('subject', cm.subject, 'body', cm.body, 'sent_at', cm.sent_at) order by cm.sent_at desc)
                   from communication cm where cm.event_id = ev.id and cm.deleted_at is null), '[]') as notices,
       coalesce((select jsonb_agg(jsonb_build_object('title', r.title, 'starts_at', r.starts_at) order by r.starts_at)
                   from studio_event r where r.parent_event_id = ev.id and r.deleted_at is null and r.status = 'published'), '[]') as rehearsals,
       coalesce((select jsonb_agg(jsonb_build_object('title', rt.title, 'costume', rt.costume, 'position', rt.position) order by rt.position)
                   from event_routine rt where rt.event_id = ev.id and rt.deleted_at is null
                    and (exists (select 1 from routine_dancer d where d.routine_id = rt.id)
                         or rt.class_id in (select e.class_id from enrolment e where e.status = 'active' and e.deleted_at is null))), '[]') as routines
  from studio_event ev
  left join staff_member sm on sm.id = ev.teacher_id
 where ev.deleted_at is null and ev.starts_at > now() - interval '1 day' and ev.parent_event_id is null
 order by ev.starts_at`;

export const REQUEST_PLACE = `
insert into event_participant (studio_id, event_id, student_id, status, requested_by, note)
select s.studio_id, $1, s.id, 'requested', auth.uid(), $3
  from student s where s.id = $2
returning id, status`;

export type RequestRow = {
  id: string; kind: string; status: string; subject: string; body: string;
  answer: string | null; created_at: Stamp; answered_at: Stamp | null;
  student_name: string | null; family_name: string | null;
};

export const MY_REQUESTS = `
select r.id, r.kind, r.status, r.subject, r.body, r.answer, r.created_at, r.answered_at,
       s.first_name as student_name, f.name as family_name
  from studio_request r
  left join student s on s.id = r.student_id
  left join family f on f.id = r.family_id
 where r.deleted_at is null
 order by r.created_at desc`;

export const RAISE_REQUEST = `
insert into studio_request (studio_id, family_id, student_id, kind, subject, body, raised_by)
select s.studio_id, s.family_id, s.id, $2::request_kind, $3, $4, auth.uid()
  from student s where s.id = $1
returning id`;

/** The student's own timetable, including events they are confirmed for. */
export const MY_TIMETABLE = `
select cs.id, c.id as class_id, c.name, cs.starts_at, cs.ends_at, cs.status,
       ds.name as style, ds.colour, coalesce(sr.name, r.name) as room, l.name as location,
       coalesce(cover.display_name, st.display_name) as teacher,
       'class' as entry_kind
  from class_session cs
  join class c on c.id = cs.class_id
  join enrolment e on e.class_id = c.id and e.status = 'active' and e.deleted_at is null
  left join dance_style ds on ds.id = c.dance_style_id
  left join staff_member st on st.id = c.teacher_id
  left join staff_member cover on cover.id = cs.teacher_id
  left join room r on r.id = c.room_id
  left join room sr on sr.id = cs.room_id
  left join location l on l.id = c.location_id
 where cs.deleted_at is null and cs.starts_at >= $1::timestamptz and cs.starts_at < $2::timestamptz
union all
select ev.id, null::uuid, ev.title, ev.starts_at, ev.ends_at, 'scheduled',
       ev.kind::text, 'indigo', null, ev.venue, sm.display_name, 'event'
  from studio_event ev
  join event_participant p on p.event_id = ev.id and p.status = 'confirmed' and p.deleted_at is null
  left join staff_member sm on sm.id = ev.teacher_id
 where ev.deleted_at is null and ev.starts_at >= $1::timestamptz and ev.starts_at < $2::timestamptz
 order by starts_at`;

/* ── Staff side ─────────────────────────────────────────────────────────── */

export const WRITE_FEEDBACK = `
insert into feedback_note (studio_id, student_id, class_id, author_id, headline, going_well,
                           work_on, private_note, shared_at, share_with_student, share_with_guardian)
select s.studio_id, s.id, $2,
       (select id from staff_member where user_id = auth.uid() and deleted_at is null limit 1),
       $3, $4, $5, $6,
       case when $7::boolean then now() else null end, true, true
  from student s where s.id = $1
returning id`;

export type PendingRequest = {
  id: string; kind: string; status: string; subject: string; body: string; created_at: string;
  student_id: string | null; student_name: string | null; family_id: string | null; family_name: string | null;
  guardian_name: string | null; children: { id: string; name: string }[];
  session_id: string | null; action: 'join_class' | 'add_child' | 'trial' | null; class_name: string | null;
};

export const PENDING_REQUESTS = `
select r.id, r.kind, r.status, r.subject, r.body, r.created_at, r.session_id, r.action,
       (select name from class where id = r.class_id) as class_name,
       r.student_id, s.first_name || ' ' || s.last_name as student_name,
       r.family_id, f.name as family_name,
       coalesce(u.full_name, (select g.full_name from guardian g where g.family_id = r.family_id
                                and g.deleted_at is null order by g.is_primary desc limit 1)) as guardian_name,
       coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.first_name || ' ' || c.last_name)
                                  order by c.date_of_birth)
                   from student c where c.family_id = r.family_id and c.deleted_at is null), '[]'::jsonb) as children
  from studio_request r
  left join student s on s.id = r.student_id
  left join family f on f.id = r.family_id
  left join user_account u on u.id = r.raised_by
 where r.deleted_at is null and r.status in ('open','in_progress')
 order by (r.kind = 'medical_update') desc, r.created_at`;

/** One step: tell the parent, and optionally put it on the record (migration 0021). */
export const ACK_MEDICAL = `select app.acknowledge_medical_update($1, $2::jsonb, $3, $4)`;

export const PENDING_ENTRIES = `
select p.id, p.status, ev.title as event_title, ev.starts_at,
       s.first_name || ' ' || s.last_name as student_name
  from event_participant p
  join studio_event ev on ev.id = p.event_id
  join student s on s.id = p.student_id
 where p.deleted_at is null and p.status = 'requested'
 order by ev.starts_at`;

export const DECIDE_ENTRY = `
update event_participant
   set status = $2::participant_status, decided_by = auth.uid(), decided_at = now()
 where id = $1
returning id, status`;

export const ANSWER_REQUEST = `
update studio_request
   set status = 'answered', answer = $2, answered_by = auth.uid(), answered_at = now()
 where id = $1
returning id`;

/* ── One class, and the material attached to it ─────────────────────────── */

export type ClassDetail = {
  id: string; name: string; description: string | null;
  style: string | null; colour: string | null; level: string | null;
  teacher: string | null; assistant: string | null;
  room: string | null; location: string | null;
  day_of_week: number; start_time: string; duration_min: number;
  capacity: number; enrolled: number; term_name: string | null;
  i_teach: boolean;
};

export const CLASS_DETAIL = `
select c.id, c.name, c.description,
       ds.name as style, ds.colour, lv.name as level,
       st.display_name as teacher, asst.display_name as assistant,
       r.name as room, l.name as location,
       c.day_of_week, c.start_time, c.duration_min, c.capacity,
       app.class_enrolled_count(c.id) as enrolled,
       t.name as term_name,
       (c.id in (select app.teacher_class_ids())) as i_teach
  from class c
  left join dance_style ds on ds.id = c.dance_style_id
  left join level lv on lv.id = c.level_id
  left join staff_member st on st.id = c.teacher_id
  left join staff_member asst on asst.id = c.assistant_id
  left join room r on r.id = c.room_id
  left join location l on l.id = c.location_id
  left join term t on t.id = c.term_id
 where c.id = $1 and c.deleted_at is null`;

export type ClassResource = Resource & {
  added_by: string | null; created_at: Stamp; mine: boolean;
};

/**
 * Material for one class: everything pinned to this class, plus anything the
 * studio shares with everyone. RLS has already decided which of those rows
 * this person may see, so there is no visibility filter here.
 */
export const CLASS_RESOURCES = `
select r.id, r.kind, r.title, r.description, r.category, r.url, r.poster_url,
       r.duration_sec, r.storage_path, r.created_at,
       f.file_name, f.mime_type, f.size_bytes, ${MEDIA_COLUMNS},
       u.full_name as added_by,
       (r.created_by = auth.uid()) as mine,
       case when a.class_id is null then 'Everyone' else null end as scope_label
  from resource r
  left join resource_assignment a
         on a.resource_id = r.id and a.deleted_at is null and a.class_id = $1
  left join resource_file f on f.resource_id = r.id and f.deleted_at is null
  left join user_account u on u.id = r.created_by
  ${MEDIA_JOIN}
 where r.deleted_at is null
   and (a.id is not null
        or not exists (select 1 from resource_assignment a2
                        where a2.resource_id = r.id and a2.deleted_at is null))
 order by (a.id is null), r.kind, r.created_at desc`;

/** Create the resource row first; the file upload then fills in storage_path. */
export const CREATE_RESOURCE = `
insert into resource (studio_id, kind, title, description, category, url,
                      duration_sec, visible_to_students, visible_to_guardians, created_by,
                      shows_children, for_all_staff)
select c.studio_id, $2::resource_kind, $3, $4, $5, $6, $7, $8, $9, auth.uid(),
       coalesce($10::boolean, false), coalesce($11::boolean, false)
  from class c where c.id = $1
returning id, studio_id`;

/* ── Media that shows children (0057) ───────────────────────────────────── */
export type ChildConsent = {
  id: string; name: string; in_class: boolean; named: boolean;
  /** Current consent: true given, false withdrawn, null not recorded. */
  video: boolean | null; photo: boolean | null;
};

/** The children a teacher can name for one class's material: the class, plus
 *  anyone already named on this resource ($2, may be null). */
export const CLASS_CHILDREN_CONSENT = `
with kids as (
  select e.student_id as id, true as in_class from enrolment e
   where e.class_id = $1 and e.status = 'active' and e.deleted_at is null
  union
  select rc.student_id, false from resource_child rc where rc.resource_id = $2::uuid
)
select s.id, s.first_name || ' ' || s.last_name as name,
       bool_or(k.in_class) as in_class,
       exists (select 1 from resource_child rc where rc.resource_id = $2::uuid and rc.student_id = s.id) as named,
       app.consent_now(s.id, 'video') as video, app.consent_now(s.id, 'photography') as photo
  from kids k join student s on s.id = k.id and s.deleted_at is null
 group by s.id, s.first_name, s.last_name
 order by s.first_name, s.last_name`;

/** Set the named children to exactly $2 (uuid[]). */
export const CLEAR_RESOURCE_CHILDREN = `
delete from resource_child where resource_id = $1 and not (student_id = any($2::uuid[]))`;
export const ADD_RESOURCE_CHILDREN = `
insert into resource_child (studio_id, resource_id, student_id)
select r.studio_id, r.id, x from resource r, unnest($2::uuid[]) x where r.id = $1
on conflict (resource_id, student_id) do nothing`;

/** Office-only fields are refused by the database for teachers. */
export const UPDATE_RESOURCE_MEDIA = `
update resource set shows_children = $2, no_identifiable_children = $3 and $2,
                    for_all_staff = $4, updated_at = now()
 where id = $1 returning id`;

export const ASSIGN_RESOURCE_TO_CLASS = `
insert into resource_assignment (studio_id, resource_id, scope, class_id)
select c.studio_id, $2, 'class', c.id from class c where c.id = $1
returning id`;

/** Clears the assignments and the stored bytes along with it. */
export const DELETE_RESOURCE = `
select app.retire_resource($1) as ok`;

/** The classes a teacher can attach material to. */
export const MY_TEACHING_CLASSES = `
select c.id, c.name, ds.name as style, ds.colour,
       (select count(*)::int from resource_assignment a
         where a.class_id = c.id and a.deleted_at is null) as resources
  from class c
  left join dance_style ds on ds.id = c.dance_style_id
 where c.deleted_at is null and c.id in (select app.teacher_class_ids())
 order by c.day_of_week, c.start_time`;

/* ── Approving what families asked for (migration 0026) ─────────────────── */
export const APPROVE_PLACE = `select app.approve_class_request($1, $2) as outcome`;
export const APPROVE_CHILD = `select app.approve_new_child($1) as id`;
export const APPROVE_TRIAL = `select app.approve_trial_request($1) as id`;

/** U14: after saving material, what families can see, in numbers (0057). */
export type ChildStatus = { named: number; without_consent: number; family_visible: boolean; consent_kind: string; needs_names: boolean };
export const RESOURCE_CHILD_STATUS = `select * from app.resource_child_status($1)`;
/** U14: ask the families of named children for consent, in the app (0063). */
export type ConsentAsk = { asked: number; families: number; already_asked: number; declined: number; unreachable: number };
export const REQUEST_MEDIA_CONSENT = `select * from app.request_media_consent($1)`;
