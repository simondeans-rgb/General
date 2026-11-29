-- ============================================================================
-- 0078 · The development loop (SW-009, SW-010, SW-022, SW-024)
-- ----------------------------------------------------------------------------
-- Builds on 0029 (goals, reflections, feedback), 0042 (practice), 0049
-- (tracking depth, feedback parts, "to work on" linked to material) and 0057
-- (who sees library material). Nothing here is a second version of those.
--
--   Tracking intensity   class.tracking_depth (0049) keeps its three values;
--                        the screens call them Light (notes), Structured
--                        (notes_skills) and Advanced (full). A school can now
--                        set its own default; without one the age band
--                        decides, as before.
--   Templates (SW-024)   ready-made skill lists per style that a school copies
--                        and then edits as its own; ensure_frameworks starts
--                        new styles from them, Musical theatre included.
--   Goals (SW-009)       a goal can name a skill and a piece of library
--                        material to practise with; achieved_at dates it for
--                        the term summary; reflections can say which goal
--                        they are about.
--   Class comment        one comment for the whole class (SW-010), copied
--                        onto each child's note so it travels under the same
--                        sharing rules as the note itself.
--   Feedback to finish   per teacher, the classes of the last week whose
--                        feedback is started or due, at a pace that follows
--                        the class's tracking intensity.
--   Now working on       one read for the student's and family's home.
--   Summary (SW-022)     a child's term in one printable read.
--
-- Reads that families use run as the caller (security invoker), so the row
-- rules already on feedback, goals, levels, material and practice decide what
-- each person sees; nothing here widens them.
-- ============================================================================

-- ── Tracking intensity: a school default ──────────────────────────────────
alter table studio add column if not exists tracking_default text
  check (tracking_default is null or tracking_default in ('notes', 'notes_skills', 'full'));

-- The class's own choice, else the school's, else the age band (0049).
create or replace function app.default_class_depth(p_class uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(st.tracking_default, app.age_band_depth(c.age_max))
    from class c join studio st on st.id = c.studio_id where c.id = p_class
$$;

create or replace function app.class_depth(p_class uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(c.tracking_depth, st.tracking_default, app.age_band_depth(c.age_max))
    from class c join studio st on st.id = c.studio_id where c.id = p_class
$$;

create or replace function app.set_tracking_default(p_studio uuid, p_depth text) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_admin(p_studio) then
    raise exception 'FORBIDDEN: a school setting' using errcode = 'insufficient_privilege';
  end if;
  if p_depth is not null and p_depth not in ('notes', 'notes_skills', 'full') then
    raise exception 'INVALID: tracking is notes, notes_skills or full' using errcode = 'check_violation';
  end if;
  update studio set tracking_default = p_depth, updated_at = now() where id = p_studio;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p_studio, auth.uid(), 'update', 'studio', p_studio,
          'default tracking set to ' || coalesce(p_depth, 'by age band'));
  return p_depth;
end $$;

-- How deeply a child is tracked overall: the deepest of their classes now,
-- else by age (as app.style_depth does for a style they no longer take).
create or replace function app.student_depth(p_student uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(
    (select x.d from (select app.class_depth(e.class_id) d from enrolment e
                       where e.student_id = p_student and e.status = 'active' and e.deleted_at is null) x
      order by app.depth_rank(x.d) desc limit 1),
    (select case when a < 8 then 'notes' when a < 13 then 'notes_skills' else 'full' end
       from (select extract(year from age(current_date, s.date_of_birth))::int a from student s where s.id = p_student) y))
$$;

-- ── SW-024 · Skill framework templates ─────────────────────────────────────
-- Reference lists, the same for every school. A school copies one and the
-- copy is its own to rename, add to and remove from (FrameworkSettings).
create table if not exists framework_template (
  key      text primary key,
  style    text not null,
  name     text not null,
  summary  text not null,
  match    text not null,       -- which style names it suits (case-insensitive pattern)
  position smallint not null default 0,
  skills   jsonb not null       -- [{name, description}]
);
alter table framework_template enable row level security;
alter table framework_template force row level security;
drop policy if exists framework_template_read on framework_template;
create policy framework_template_read on framework_template for select using (true);
grant select on framework_template to authenticated;
grant all on framework_template to service_role;

insert into framework_template (key, style, name, summary, match, position, skills) values
('ballet', 'Ballet', 'Ballet skills', 'Classical technique from first steps to pre-vocational.', 'ballet', 1, '[
  {"name": "Posture and placement", "description": "Standing tall, shoulders down, hips square."},
  {"name": "Turnout", "description": "Rotating from the hips, not forcing the feet."},
  {"name": "Pointed feet", "description": "Stretching through the whole foot."},
  {"name": "Pliés and tendus", "description": "Clean, controlled barre work."},
  {"name": "Port de bras", "description": "Soft, rounded arms that move with the music."},
  {"name": "Adage and balance", "description": "Slow control and holding a position."},
  {"name": "Pirouettes", "description": "Spotting, a strong retiré and a clean finish."},
  {"name": "Allegro", "description": "Jumps with a quiet landing through the foot."},
  {"name": "Musicality", "description": "Dancing with the music, not just to the counts."},
  {"name": "Performance", "description": "Using the face and eyes, and sharing the dance."}]'),
('tap', 'Tap', 'Tap skills', 'Rhythm, clarity of sound and the classic steps.', '\mtap', 2, '[
  {"name": "Shuffles", "description": "Two clear sounds from a loose ankle."},
  {"name": "Flaps", "description": "Brush and step, travelling forwards."},
  {"name": "Paradiddles", "description": "Even four-sound patterns."},
  {"name": "Time steps", "description": "Single, double and triple, in time."},
  {"name": "Pick-ups", "description": "Lifting off the floor with a clear sound."},
  {"name": "Rhythm and timing", "description": "Keeping the beat and the shape of a phrase."},
  {"name": "Clarity of sounds", "description": "Every tap heard, none swallowed."},
  {"name": "Improvisation", "description": "Making up short rhythms of your own."},
  {"name": "Performance", "description": "Style, energy and enjoying the sound."}]'),
('jazz', 'Jazz', 'Jazz skills', 'Isolations, kicks, turns and leaps with style.', 'jazz', 3, '[
  {"name": "Isolations", "description": "Moving one part of the body at a time."},
  {"name": "Kicks", "description": "Straight legs, height with control."},
  {"name": "Turns", "description": "Spotting and finishing on balance."},
  {"name": "Leaps", "description": "Split leaps and travelling jumps."},
  {"name": "Flexibility", "description": "Safe stretching, worked on steadily."},
  {"name": "Strength and control", "description": "Core strength for kicks and balances."},
  {"name": "Style and attack", "description": "Sharp, clear movement with intention."},
  {"name": "Remembering choreography", "description": "Holding a routine from week to week."},
  {"name": "Performance", "description": "Projection and confidence."}]'),
('contemporary', 'Contemporary', 'Contemporary skills', 'Floorwork, weight and expressive movement. Suits Modern and Lyrical too.', 'contemporary|modern|lyrical', 4, '[
  {"name": "Floorwork", "description": "Getting to and from the floor safely and smoothly."},
  {"name": "Contraction and release", "description": "Moving from the centre of the body."},
  {"name": "Spirals", "description": "Twisting through the spine."},
  {"name": "Balance and off-balance", "description": "Finding and playing with balance."},
  {"name": "Travelling", "description": "Covering the space with control."},
  {"name": "Weight and momentum", "description": "Using gravity and swing."},
  {"name": "Improvisation", "description": "Responding to a task or the music."},
  {"name": "Musicality", "description": "Phrasing and dynamics."},
  {"name": "Performance", "description": "Intention and expression."}]'),
('street', 'Street / Commercial', 'Street and commercial skills', 'Grooves, footwork and performing a routine. Suits hip hop and commercial classes.', 'street|hip|commercial|urban', 5, '[
  {"name": "Grooves", "description": "Bounce and rock, in time with the beat."},
  {"name": "Isolations", "description": "Head, chest and hips moving on their own."},
  {"name": "Footwork", "description": "Clean steps and changes of direction."},
  {"name": "Freestyle", "description": "Confident moves of your own."},
  {"name": "Formations and spacing", "description": "Knowing your spot and moving between them."},
  {"name": "Remembering choreography", "description": "Holding a routine from week to week."},
  {"name": "Musicality", "description": "Hitting accents and changes in the track."},
  {"name": "Performance and attitude", "description": "Energy and character."}]'),
('musical_theatre', 'Musical theatre', 'Musical theatre skills', 'Singing, acting and dancing together.', 'musical|theatre|theater', 6, '[
  {"name": "Singing in tune", "description": "Pitch and listening to the accompaniment."},
  {"name": "Breath and voice", "description": "Support, projection and diction."},
  {"name": "Acting through song", "description": "Telling the story of the song."},
  {"name": "Characterisation", "description": "Becoming someone else on stage."},
  {"name": "Dance technique", "description": "Clean musical theatre style steps."},
  {"name": "Remembering choreography", "description": "Holding staging and routines."},
  {"name": "Ensemble awareness", "description": "Working with and listening to others."},
  {"name": "Stage presence", "description": "Confidence and focus in front of an audience."}]')
on conflict (key) do update set style = excluded.style, name = excluded.name, summary = excluded.summary,
  match = excluded.match, position = excluded.position, skills = excluded.skills;

-- New styles start from the template that suits them (was a fixed list in
-- 0029, without Musical theatre).
create or replace function app.ensure_frameworks(p_studio uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare ds record; fw uuid; n int := 0; t framework_template; sk jsonb; i int;
begin
  for ds in select * from dance_style d where d.studio_id = p_studio and d.deleted_at is null
             and not exists (select 1 from skill_framework f where f.dance_style_id = d.id and f.deleted_at is null) loop
    select * into t from framework_template ft where ds.name ~* ft.match order by ft.position limit 1;
    insert into skill_framework (studio_id, dance_style_id, name) values (p_studio, ds.id, ds.name || ' skills') returning id into fw;
    i := 0;
    for sk in select * from jsonb_array_elements(coalesce(t.skills,
        '[{"name": "Technique"}, {"name": "Musicality"}, {"name": "Remembering choreography"}, {"name": "Performance"}]'::jsonb)) loop
      i := i + 1;
      insert into framework_skill (studio_id, framework_id, name, description, position)
      values (p_studio, fw, sk ->> 'name', sk ->> 'description', i);
    end loop;
    n := n + 1;
  end loop;
  return n;
end $$;

-- Copy a template into a school. With a style: onto that style's list (only
-- the skills it lacks, so copying twice changes nothing). Without one: into
-- the style of the template's name, adding the style if the school has none.
create or replace function app.copy_framework_template(p_studio uuid, p_template text, p_style uuid default null)
  returns table (framework_id uuid, added int)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare t framework_template; st uuid; fw uuid; sk jsonb; pos int; n int := 0;
begin
  if not app.is_admin(p_studio) then
    raise exception 'FORBIDDEN: frameworks are set by the office' using errcode = 'insufficient_privilege';
  end if;
  select * into t from framework_template where key = p_template;
  if t.key is null then raise exception 'NOT_FOUND: that template' using errcode = 'no_data_found'; end if;
  if p_style is not null then
    select id into st from dance_style where id = p_style and studio_id = p_studio and deleted_at is null;
    if st is null then raise exception 'NOT_FOUND: that style' using errcode = 'no_data_found'; end if;
  else
    select id into st from dance_style where studio_id = p_studio and deleted_at is null and lower(name) = lower(t.style) limit 1;
    if st is null then
      insert into dance_style (studio_id, name) values (p_studio, t.style) returning id into st;
    end if;
  end if;
  select id into fw from skill_framework where dance_style_id = st and deleted_at is null order by created_at limit 1;
  if fw is null then
    insert into skill_framework (studio_id, dance_style_id, name) values (p_studio, st, t.name) returning id into fw;
  end if;
  select coalesce(max(position), 0) into pos from framework_skill where framework_id = fw and deleted_at is null;
  for sk in select * from jsonb_array_elements(t.skills) loop
    continue when exists (select 1 from framework_skill where framework_id = fw and deleted_at is null
                           and lower(name) = lower(sk ->> 'name'));
    pos := pos + 1; n := n + 1;
    insert into framework_skill (studio_id, framework_id, name, description, position)
    values (p_studio, fw, sk ->> 'name', sk ->> 'description', pos);
  end loop;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p_studio, auth.uid(), 'update', 'skill_framework', fw, format('copied %s template (%s skills added)', t.style, n));
  framework_id := fw; added := n;
  return next;
end $$;

-- ── SW-009 · Goals that point at a skill and something to practise ─────────
alter table student_goal
  add column if not exists skill_id    uuid references framework_skill(id) on delete set null,
  add column if not exists resource_id uuid references resource(id) on delete set null,
  add column if not exists achieved_at timestamptz;
update student_goal set achieved_at = updated_at where status = 'achieved' and achieved_at is null;

-- As 0029, plus: the date a goal was met; only staff link material; a skill
-- or material from another school is refused.
create or replace function app.goal_stamp() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if tg_op = 'INSERT' then
    select studio_id into new.studio_id from student where id = new.student_id;
    new.proposed_by := coalesce(auth.uid(), new.proposed_by);
    new.term_id := coalesce(new.term_id, (select t.id from term t where t.studio_id = new.studio_id
                                            and current_date between t.starts_on and t.ends_on and t.deleted_at is null limit 1));
    if (select count(*) from student_goal g where g.student_id = new.student_id and g.term_id is not distinct from new.term_id
          and g.status in ('proposed', 'agreed') and g.deleted_at is null) >= 2 then
      raise exception 'INVALID: two goals a term is plenty — finish or drop one first' using errcode = 'check_violation';
    end if;
  end if;
  if new.status = 'agreed' and (tg_op = 'INSERT' or old.status <> 'agreed') then new.agreed_by := auth.uid(); end if;
  if new.status = 'achieved' and (tg_op = 'INSERT' or old.status <> 'achieved') then new.achieved_at := now();
  elsif new.status <> 'achieved' then new.achieved_at := null;
  end if;
  if new.resource_id is not null and (tg_op = 'INSERT' or new.resource_id is distinct from old.resource_id) then
    if auth.uid() is not null and not app.is_student_staff(new.student_id) then
      raise exception 'FORBIDDEN: teachers link material to a goal' using errcode = 'insufficient_privilege';
    end if;
    if not exists (select 1 from resource r where r.id = new.resource_id and r.studio_id = new.studio_id and r.deleted_at is null) then
      raise exception 'NOT_FOUND: that material' using errcode = 'no_data_found';
    end if;
  end if;
  if new.skill_id is not null and (tg_op = 'INSERT' or new.skill_id is distinct from old.skill_id)
     and not exists (select 1 from framework_skill k where k.id = new.skill_id and k.studio_id = new.studio_id and k.deleted_at is null) then
    raise exception 'NOT_FOUND: that skill' using errcode = 'no_data_found';
  end if;
  return new;
end $$;

-- Reflections can say which goal they are about (the student's own).
alter table student_reflection add column if not exists goal_id uuid references student_goal(id) on delete set null;
drop function if exists app.add_reflection(uuid, int, text);
create or replace function app.add_reflection(p_session uuid, p_mood int, p_text text default null, p_goal uuid default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; rid uuid;
begin
  select * into s from student where id = app.student_self_id();
  if s.id is null then raise exception 'FORBIDDEN: reflections are for students' using errcode = 'insufficient_privilege'; end if;
  if extract(year from age(current_date, s.date_of_birth)) < 13 then
    raise exception 'INVALID: reflections are for students aged 13 and over' using errcode = 'check_violation';
  end if;
  if p_session is not null and not exists (select 1 from attendance_record a where a.session_id = p_session and a.student_id = s.id
                                             and a.status in ('present', 'late') and a.deleted_at is null) then
    raise exception 'INVALID: reflect on a class you were at' using errcode = 'check_violation';
  end if;
  if p_goal is not null and not exists (select 1 from student_goal g where g.id = p_goal and g.student_id = s.id and g.deleted_at is null) then
    raise exception 'INVALID: reflect on one of your own goals' using errcode = 'check_violation';
  end if;
  insert into student_reflection (studio_id, student_id, session_id, mood, text, goal_id)
  values (s.studio_id, s.id, p_session, p_mood, nullif(btrim(p_text), ''), p_goal) returning id into rid;
  return rid;
end $$;

-- ── SW-010 · One comment for the whole class ───────────────────────────────
-- Held per session for staff, and copied onto each child's note, so a family
-- reads it with their own child's feedback and only once that is shared.
create table if not exists session_feedback (
  session_id    uuid primary key references class_session(id) on delete cascade,
  studio_id     uuid not null references studio(id) on delete cascade,
  class_comment text check (class_comment is null or length(class_comment) <= 600),
  updated_by    uuid references user_account(id) on delete set null,
  updated_at    timestamptz not null default now()
);
alter table session_feedback enable row level security;
alter table session_feedback force row level security;
-- No policies for signed-in users: read and written through the two
-- functions below, which check the class once.
grant all on session_feedback to service_role;

alter table feedback_note add column if not exists class_comment text;

create or replace function app.feedback_class_comment() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.class_comment is null and new.session_id is not null then
    new.class_comment := (select sf.class_comment from session_feedback sf where sf.session_id = new.session_id);
  end if;
  return new;
end $$;
drop trigger if exists feedback_class_comment on feedback_note;
create trigger feedback_class_comment before insert on feedback_note
  for each row execute function app.feedback_class_comment();

create or replace function app.session_class_comment(p_session uuid) returns text
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare cs record;
begin
  select x.id, x.class_id, c.studio_id into cs from class_session x join class c on c.id = x.class_id where x.id = p_session;
  if cs.id is null or not (app.is_admin(cs.studio_id) or cs.class_id in (select app.teacher_class_ids())) then return null; end if;
  return (select class_comment from session_feedback where session_id = p_session);
end $$;

create or replace function app.set_session_comment(p_session uuid, p_text text) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; t text := nullif(btrim(p_text), '');
begin
  select x.id, x.class_id, c.studio_id into cs from class_session x join class c on c.id = x.class_id where x.id = p_session;
  if cs.id is null or not (app.is_admin(cs.studio_id) or cs.class_id in (select app.teacher_class_ids())) then
    raise exception 'FORBIDDEN: not your class' using errcode = 'insufficient_privilege';
  end if;
  if length(t) > 600 then raise exception 'INVALID: keep the class comment to 600 characters' using errcode = 'check_violation'; end if;
  insert into session_feedback (session_id, studio_id, class_comment, updated_by)
  values (cs.id, cs.studio_id, t, auth.uid())
  on conflict (session_id) do update set class_comment = excluded.class_comment, updated_by = excluded.updated_by, updated_at = now();
  -- Families already shown the note see it marked as edited, as for any edit.
  update feedback_note set class_comment = t,
         edited_at = case when shared_at is not null then now() else edited_at end, updated_at = now()
   where session_id = cs.id and deleted_at is null and class_comment is distinct from t;
  return t;
end $$;

-- As 0049, plus: with a class comment, every child marked present gets it,
-- even those with nothing personal written (absent children get nothing).
create or replace function app.share_session_feedback(p_session uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; n int; cmt text; staff uuid;
begin
  select x.id, x.class_id, c.studio_id, c.name into cs from class_session x join class c on c.id = x.class_id where x.id = p_session;
  if cs.id is null or not (app.is_admin(cs.studio_id) or cs.class_id in (select app.teacher_class_ids())) then
    raise exception 'FORBIDDEN: not your class' using errcode = 'insufficient_privilege';
  end if;
  select class_comment into cmt from session_feedback where session_id = cs.id;
  if cmt is not null then
    select id into staff from staff_member where user_id = auth.uid() and studio_id = cs.studio_id and deleted_at is null limit 1;
    insert into feedback_note (studio_id, student_id, class_id, session_id, author_id, headline, class_comment)
    select cs.studio_id, a.student_id, cs.class_id, cs.id, staff, cs.name, cmt
      from attendance_record a
     where a.session_id = cs.id and a.deleted_at is null and a.status in ('present', 'late')
       and app.session_has_student(cs.id, a.student_id)
       and not exists (select 1 from feedback_note f where f.session_id = cs.id and f.student_id = a.student_id and f.deleted_at is null);
  end if;
  update feedback_note set shared_at = now() where session_id = p_session and shared_at is null and deleted_at is null;
  get diagnostics n = row_count;
  update skill_assessment set published_at = now()
   where published_at is null and deleted_at is null
     and feedback_id in (select id from feedback_note where session_id = p_session and deleted_at is null);
  return n;
end $$;

-- As 0049; a note with only the class comment says that, not "From class".
create or replace function app.on_feedback_shared() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; body text;
begin
  if new.shared_at is not null and (tg_op = 'INSERT' or old.shared_at is null) then
    select * into s from student where id = new.student_id;
    body := coalesce(left(new.going_well, 120), left(new.class_comment, 120), 'From ' || coalesce(new.headline, 'class'));
    if new.share_with_guardian then
      perform app.notify_family(s.family_id, 'feedback_published', 'Feedback for ' || s.first_name, body,
                                '/family/feedback?child=' || s.id);
    end if;
    if new.share_with_student and s.user_id is not null and s.login_enabled then
      perform app.notify_user(s.studio_id, s.user_id, 'feedback_published', 'New feedback from your teacher', body, '/learn/feedback');
    end if;
  end if;
  return null;
end $$;

-- ── Feedback to finish, at the class's pace ────────────────────────────────
-- Advanced: every class. Structured: when none has been shared for three
-- weeks. Light: once a term, in its last three weeks. Feedback started and
-- not yet shared is always listed. Only the last seven days are looked at.
create or replace function app.feedback_cadence_days(p_depth text) returns int
  language sql immutable as $$
  select case p_depth when 'full' then 7 when 'notes_skills' then 21 else null end
$$;

create or replace function app.feedback_due_rows(p_studio uuid, p_now timestamptz default now())
  returns table (session_id uuid, class_id uuid, class_name text, starts_at timestamptz, teacher_user_id uuid,
                 depth text, present int, written int, shared int, reason text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with s as materialized (
    select cs.id, cs.class_id, c.name, cs.starts_at, sm.user_id, app.class_depth(c.id) d, t.starts_on ts, t.ends_on te
      from class_session cs
      join class c on c.id = cs.class_id and c.deleted_at is null
      join staff_member sm on sm.id = coalesce(cs.teacher_id, c.teacher_id) and sm.deleted_at is null and sm.user_id is not null
      left join term t on t.id = c.term_id
     where cs.studio_id = p_studio and cs.deleted_at is null and cs.status <> 'cancelled'
       and cs.ends_at <= p_now and cs.starts_at > p_now - interval '7 days'
  ),
  n as (
    select s.*,
           (select count(*) from attendance_record a where a.session_id = s.id and a.deleted_at is null
              and a.status in ('present', 'late'))::int pr,
           (select count(*) from feedback_note f where f.session_id = s.id and f.deleted_at is null)::int wr,
           (select count(*) from feedback_note f where f.session_id = s.id and f.deleted_at is null and f.shared_at is not null)::int sh,
           (select max(f.shared_at) from feedback_note f where f.class_id = s.class_id and f.deleted_at is null
              and f.shared_at is not null) last_shared
      from s
  ),
  flagged as (
    select n.*, case
      when n.wr > n.sh then 'drafts'
      when n.sh > 0 then null
      when n.d = 'full' then 'due'
      when n.d = 'notes_skills' and (n.last_shared is null or n.last_shared < p_now - interval '21 days') then 'due'
      when n.d = 'notes' and n.te is not null and p_now::date >= n.te - 21
           and (n.last_shared is null or n.last_shared::date < n.ts) then 'due'
    end why
      from n where n.pr > 0
  )
  -- Advanced lists each class; the others only their latest.
  select f.id, f.class_id, f.name, f.starts_at, f.user_id, f.d, f.pr, f.wr, f.sh, f.why
    from flagged f
   where f.why is not null
     and (f.d = 'full' or f.why = 'drafts'
          or not exists (select 1 from flagged g where g.class_id = f.class_id and g.why is not null and g.starts_at > f.starts_at))
   order by f.starts_at desc
$$;

-- The caller's own list, across the schools they teach at.
create or replace function app.my_feedback_to_finish()
  returns table (session_id uuid, class_id uuid, class_name text, starts_at timestamptz, depth text,
                 present int, written int, shared int, reason text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select r.session_id, r.class_id, r.class_name, r.starts_at, r.depth, r.present, r.written, r.shared, r.reason
    from (select id from studio where id in (select app.studio_ids())) st
    cross join lateral app.feedback_due_rows(st.id) r
   where r.teacher_user_id = auth.uid()
   order by r.starts_at desc
$$;

-- Reminders, once per class per pace: weekly, every three weeks, once a term.
-- The morning after at the earliest, and never to a "just registers" teacher.
create table if not exists feedback_reminder (
  class_id   uuid not null references class(id) on delete cascade,
  user_id    uuid not null references user_account(id) on delete cascade,
  studio_id  uuid not null references studio(id) on delete cascade,
  sent_at    timestamptz not null,
  primary key (class_id, user_id)
);
alter table feedback_reminder enable row level security;
alter table feedback_reminder force row level security;
grant all on feedback_reminder to service_role;

create or replace function app.tick_develop(p_studio uuid, p_now timestamptz default now()) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare st studio; r record; n int := 0; last timestamptz; gap int; term_start date; day text;
begin
  select * into st from studio where id = p_studio and deleted_at is null;
  if st.id is null then return 0; end if;
  for r in select * from app.feedback_due_rows(p_studio, p_now) d
            where d.reason = 'due' and d.starts_at < p_now - interval '12 hours'
              and not exists (select 1 from staff_member sm where sm.user_id = d.teacher_user_id
                                and sm.studio_id = p_studio and sm.register_only) loop
    select fr.sent_at into last from feedback_reminder fr where fr.class_id = r.class_id and fr.user_id = r.teacher_user_id;
    gap := app.feedback_cadence_days(r.depth);
    if gap is null then
      select t.starts_on into term_start from class c join term t on t.id = c.term_id where c.id = r.class_id;
      continue when last is not null and last::date >= coalesce(term_start, p_now::date - 90);
    else
      continue when last is not null and last > p_now - make_interval(days => gap);
    end if;
    day := to_char(r.starts_at at time zone st.timezone, 'FMDy');
    perform app.notify_user(p_studio, r.teacher_user_id, 'feedback_due',
      'Feedback to finish: ' || r.class_name || ', ' || day,
      case r.depth when 'full' then 'A few words for each child while it is fresh.'
                   when 'notes_skills' then 'Nothing shared with families for three weeks. One round takes a couple of minutes.'
                   else 'One round of encouragement before the end of term is plenty.' end,
      '/teach/feedback/?session=' || r.session_id);
    insert into feedback_reminder (class_id, user_id, studio_id, sent_at) values (r.class_id, r.teacher_user_id, p_studio, p_now)
    on conflict (class_id, user_id) do update set sent_at = excluded.sent_at;
    n := n + 1;
  end loop;
  return n;
end $$;

-- ── SW-009 · Now working on ────────────────────────────────────────────────
-- Next class and the end of term, for anyone who may see the child.
create or replace function app.student_next(p_student uuid)
  returns table (class_name text, starts_at timestamptz, term_name text, term_ends date)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if not app.can_see_student(p_student) then return; end if;
  return query
  select (select c.name from enrolment e join class c on c.id = e.class_id join class_session cs on cs.class_id = c.id
           where e.student_id = p_student and e.status = 'active' and e.deleted_at is null and cs.deleted_at is null
             and cs.status <> 'cancelled' and cs.starts_at > now() order by cs.starts_at limit 1),
         (select cs.starts_at from enrolment e join class_session cs on cs.class_id = e.class_id
           where e.student_id = p_student and e.status = 'active' and e.deleted_at is null and cs.deleted_at is null
             and cs.status <> 'cancelled' and cs.starts_at > now() order by cs.starts_at limit 1),
         t.name, t.ends_on
    from (select 1) one
    left join lateral (select t2.name, t2.ends_on from enrolment e join class c on c.id = e.class_id join term t2 on t2.id = c.term_id
                        where e.student_id = p_student and e.status = 'active' and e.deleted_at is null
                          and t2.deleted_at is null and t2.ends_on >= current_date order by t2.ends_on limit 1) t on true;
end $$;

-- Weeks in a row with practice, up to p_until (this week, or last week if
-- nothing is logged yet this week). Counts what was done, never what wasn't.
create or replace function app.practice_streak(p_student uuid, p_until date default current_date) returns int
  language plpgsql stable security invoker set search_path = public, app, pg_temp as $$
declare wk date := date_trunc('week', p_until)::date; n int := 0;
begin
  if not exists (select 1 from practice_log p where p.student_id = p_student
                   and p.practised_on >= wk and p.practised_on <= p_until) then
    wk := wk - 7;
  end if;
  while exists (select 1 from practice_log p where p.student_id = p_student
                  and p.practised_on >= wk and p.practised_on < wk + 7 and p.practised_on <= p_until) loop
    n := n + 1; wk := wk - 7;
    exit when n >= 260;
  end loop;
  return n;
end $$;

-- As the caller: the row rules decide which goals, notes, levels, material
-- and practice come back, exactly as on the screens that show them singly.
create or replace function app.now_working_on(p_student uuid) returns jsonb
  language plpgsql stable security invoker set search_path = public, app, pg_temp as $$
declare d text; r jsonb; nx record;
begin
  if not app.can_see_student(p_student) then return null; end if;
  d := app.student_depth(p_student);
  select * into nx from app.student_next(p_student);
  select jsonb_build_object(
    'depth', d,
    'goals', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', g.id, 'text', g.text, 'status', g.status, 'since', g.created_at,
               'skill', k.name,
               'level', case when d <> 'notes' then (select a.level from skill_assessment a
                          where a.student_id = p_student and a.skill_id = g.skill_id and a.deleted_at is null and a.published_at is not null
                          order by a.assessed_on desc, a.created_at desc limit 1) end,
               'demo_url', k.demo_url,
               'resource', case when res.id is not null then jsonb_build_object('id', res.id, 'title', res.title, 'kind', res.kind, 'url', res.url) end)
             order by g.created_at)
        from student_goal g
        left join framework_skill k on k.id = g.skill_id and k.deleted_at is null
        left join resource res on res.id = g.resource_id and res.deleted_at is null
       where g.student_id = p_student and g.deleted_at is null and g.status in ('proposed', 'agreed')), '[]'::jsonb),
    'achieved', (select jsonb_build_object('text', g.text, 'at', g.achieved_at) from student_goal g
                  where g.student_id = p_student and g.deleted_at is null and g.status = 'achieved'
                    and g.achieved_at > now() - interval '30 days' order by g.achieved_at desc limit 1),
    'feedback', (select jsonb_build_object('id', f.id, 'class_name', c.name, 'shared_at', f.shared_at, 'going_well', f.going_well,
                          'work_on', f.work_on, 'class_comment', f.class_comment, 'author', sm.display_name,
                          'resource', case when res.id is not null then jsonb_build_object('id', res.id, 'title', res.title, 'kind', res.kind, 'url', res.url) end)
                   from feedback_note f
                   left join class c on c.id = f.class_id
                   left join staff_member sm on sm.id = f.author_id
                   left join resource res on res.id = f.work_on_resource_id and res.deleted_at is null
                  where f.student_id = p_student and f.deleted_at is null and f.shared_at is not null
                  order by f.shared_at desc limit 1),
    'practice', jsonb_build_object(
      'week_minutes', (select coalesce(sum(p.minutes), 0)::int from practice_log p where p.student_id = p_student
                         and p.practised_on >= date_trunc('week', current_date)::date),
      'streak', app.practice_streak(p_student),
      'recent', coalesce((select jsonb_agg(jsonb_build_object('on', x.practised_on, 'minutes', x.minutes, 'what', x.what) order by x.practised_on desc)
                            from (select p.practised_on, p.minutes, p.what from practice_log p where p.student_id = p_student
                                   order by p.practised_on desc, p.created_at desc limit 3) x), '[]'::jsonb)),
    'next_class', case when nx.starts_at is not null then jsonb_build_object('name', nx.class_name, 'starts_at', nx.starts_at) end,
    'next_report', case when nx.term_ends is not null then jsonb_build_object('term', nx.term_name, 'ends_on', nx.term_ends) end
  ) into r;
  return r;
end $$;

-- ── SW-022 · A child's term, in one page ───────────────────────────────────
-- What the family would see: shared notes, published levels where the class
-- tracks them, goals agreed and met. Staff get the same page, so what they
-- print is what the family gets. Run as the caller.
create or replace function app.development_summary(p_student uuid, p_term uuid default null) returns jsonb
  language plpgsql stable security invoker set search_path = public, app, pg_temp as $$
declare s record; t record; r jsonb; d text;
begin
  if not app.can_see_student(p_student) then return null; end if;
  select st.id, st.studio_id, coalesce(st.preferred_name, st.first_name) as first_name, st.last_name, st.skill_tracking_opt_out
    into s from student st where st.id = p_student;
  if s.id is null then return null; end if;
  select tm.id, tm.name, tm.starts_on, tm.ends_on into t from term tm
   where tm.studio_id = s.studio_id and tm.deleted_at is null and (tm.id = p_term or (p_term is null and tm.starts_on <= current_date))
   order by (current_date between tm.starts_on and tm.ends_on) desc, tm.starts_on desc limit 1;
  if t.id is null then return null; end if;
  d := app.student_depth(p_student);
  select jsonb_build_object(
    'student', jsonb_build_object('id', s.id, 'first_name', s.first_name, 'last_name', s.last_name),
    'term', jsonb_build_object('id', t.id, 'name', t.name, 'starts_on', t.starts_on, 'ends_on', t.ends_on),
    'depth', d,
    'goals_met', coalesce((select jsonb_agg(jsonb_build_object('text', g.text, 'at', g.achieved_at) order by g.achieved_at)
                             from student_goal g where g.student_id = p_student and g.deleted_at is null and g.status = 'achieved'
                              and (g.term_id = t.id or g.achieved_at::date between t.starts_on and t.ends_on)), '[]'::jsonb),
    'goals_next', coalesce((select jsonb_agg(g.text order by g.created_at) from student_goal g
                             where g.student_id = p_student and g.deleted_at is null and g.status = 'agreed'), '[]'::jsonb),
    'skills', case when s.skill_tracking_opt_out then '[]'::jsonb else coalesce((
      select jsonb_agg(jsonb_build_object('skill', x.skill, 'style', x.style, 'level', x.lvl, 'from', x.before) order by x.style, x.pos)
        from (select k.name skill, ds.name style, k.position pos,
                     (select a.level from skill_assessment a where a.student_id = p_student and a.skill_id = k.id and a.deleted_at is null
                         and a.published_at is not null and a.assessed_on <= t.ends_on order by a.assessed_on desc, a.created_at desc limit 1) lvl,
                     (select a.level from skill_assessment a where a.student_id = p_student and a.skill_id = k.id and a.deleted_at is null
                         and a.published_at is not null and a.assessed_on < t.starts_on order by a.assessed_on desc, a.created_at desc limit 1) before
                from framework_skill k
                join skill_framework fw on fw.id = k.framework_id and fw.deleted_at is null
                left join dance_style ds on ds.id = fw.dance_style_id
               where k.deleted_at is null and fw.studio_id = s.studio_id
                 and app.depth_rank(app.style_depth(p_student, fw.dance_style_id)) >= 2
                 and exists (select 1 from skill_assessment a where a.student_id = p_student and a.skill_id = k.id and a.deleted_at is null
                               and a.published_at is not null and a.assessed_on between t.starts_on and t.ends_on)) x
       where x.lvl is not null), '[]'::jsonb) end,
    'highlights', coalesce((select jsonb_agg(jsonb_build_object('text', h.going_well, 'class_name', h.cname, 'at', h.shared_at, 'author', h.author)
                                               order by h.shared_at desc)
                              from (select f.going_well, c.name cname, f.shared_at, sm.display_name author from feedback_note f
                                      left join class c on c.id = f.class_id left join staff_member sm on sm.id = f.author_id
                                     where f.student_id = p_student and f.deleted_at is null and f.shared_at is not null
                                       and f.going_well is not null and f.shared_at::date between t.starts_on and t.ends_on + 14
                                     order by f.shared_at desc limit 4) h), '[]'::jsonb),
    'report_comments', coalesce((select jsonb_agg(jsonb_build_object('class_name', c.name, 'comment', pr.comment))
                                   from progress_report pr left join class c on c.id = pr.class_id
                                  where pr.student_id = p_student and pr.term_id = t.id and pr.deleted_at is null
                                    and pr.status = 'shared' and pr.comment is not null), '[]'::jsonb),
    'attendance', (select jsonb_build_object('present', count(*) filter (where a.status in ('present', 'late')), 'of', count(*))
                     from attendance_record a join class_session cs on cs.id = a.session_id
                    where a.student_id = p_student and a.deleted_at is null
                      and cs.starts_at::date between t.starts_on and t.ends_on),
    'practice', jsonb_build_object(
      'minutes', (select coalesce(sum(p.minutes), 0)::int from practice_log p where p.student_id = p_student
                    and p.practised_on between t.starts_on and t.ends_on),
      'weeks', (select count(distinct date_trunc('week', p.practised_on))::int from practice_log p where p.student_id = p_student
                  and p.practised_on between t.starts_on and t.ends_on),
      'streak', app.practice_streak(p_student, least(t.ends_on, current_date))),
    'milestones', coalesce((select jsonb_agg(jsonb_build_object('title', m.title, 'on', m.reached_on) order by m.reached_on)
                              from milestone m where m.student_id = p_student and m.reached_on between t.starts_on and t.ends_on), '[]'::jsonb)
  ) into r;
  return r;
end $$;

-- ── Grants ─────────────────────────────────────────────────────────────────
revoke all on function app.feedback_due_rows(uuid, timestamptz), app.tick_develop(uuid, timestamptz) from public, authenticated, anon;
grant execute on function app.feedback_due_rows(uuid, timestamptz), app.tick_develop(uuid, timestamptz) to service_role;
revoke all on function app.default_class_depth(uuid), app.set_tracking_default(uuid, text), app.student_depth(uuid),
  app.copy_framework_template(uuid, text, uuid), app.add_reflection(uuid, int, text, uuid),
  app.session_class_comment(uuid), app.set_session_comment(uuid, text), app.my_feedback_to_finish(),
  app.student_next(uuid), app.practice_streak(uuid, date), app.now_working_on(uuid), app.development_summary(uuid, uuid) from public;
grant execute on function app.default_class_depth(uuid), app.set_tracking_default(uuid, text), app.student_depth(uuid),
  app.copy_framework_template(uuid, text, uuid), app.add_reflection(uuid, int, text, uuid),
  app.session_class_comment(uuid), app.set_session_comment(uuid, text), app.my_feedback_to_finish(),
  app.student_next(uuid), app.practice_streak(uuid, date), app.now_working_on(uuid), app.development_summary(uuid, uuid),
  app.feedback_cadence_days(text) to authenticated;

select app.speed_up_policies();
