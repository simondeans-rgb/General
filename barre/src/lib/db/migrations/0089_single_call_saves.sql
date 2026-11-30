-- ============================================================================
-- 0089 · Saves that must land whole, as one call
-- ----------------------------------------------------------------------------
-- In the demo a save that takes several statements runs in one transaction in
-- the browser. In hosted mode each statement is its own request (the browser
-- may send only known statements, one at a time), so a save that stopped half
-- way would leave half a change. The saves where that would leave the data
-- wrong are one database call each here:
--
--   app.save_class                a class, its public extras, and its sessions
--   app.create_first_timetable    a first location, term, style and classes
--   app.create_student_with_consent  a child and the consent the family gave
--
-- (Messaging a list of families is one statement: inbox.ts, SEND_DIRECT_MANY.)
--
-- All are SECURITY INVOKER: they run as the caller, so every row level
-- security policy applies exactly as it did to the separate statements.
-- ============================================================================

-- ── A class: create or update, with its extras and sessions ────────────────
-- p_args is the class fields in the order the class form keeps them (the
-- same order as classes.ts CREATE_CLASS / UPDATE_CLASS, $2 … $23):
--   style, level, location, room, teacher, name, day, start, minutes,
--   capacity, age_min, age_max, price_minor, trials, waitlist, visibility,
--   pricing, trial_price_minor, assistant, prerequisites, description,
--   trial_needs_approval
-- Creating (p_class null) adds the term's sessions; updating rebuilds the
-- timetable only when p_reschedule says the time moved. No row back means
-- the caller may not do it (or the class/term is not theirs).
create or replace function app.save_class(p_class uuid, p_term uuid, p_args jsonb,
                                          p_level_note text, p_bring text, p_reschedule boolean default false)
  returns table (id uuid, made int, net int)
  language plpgsql security invoker set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare a jsonb := p_args; v uuid; n_made int; n_net int;
begin
  if jsonb_typeof(a) <> 'array' or jsonb_array_length(a) <> 22 then
    raise exception 'INVALID: a class needs all of its details' using errcode = 'check_violation';
  end if;
  if p_class is null then
    insert into class (studio_id, term_id, dance_style_id, level_id, location_id, room_id,
                       teacher_id, name, day_of_week, start_time, duration_min, capacity,
                       age_min, age_max, price_minor, pricing, trials_enabled, waitlist_enabled,
                       visibility, trial_price_minor, assistant_id, prerequisites,
                       description, trial_needs_approval)
    select t.studio_id, t.id, (a->>0)::uuid, (a->>1)::uuid, (a->>2)::uuid, (a->>3)::uuid, (a->>4)::uuid,
           a->>5, (a->>6)::smallint, (a->>7)::time, (a->>8)::smallint, (a->>9)::smallint,
           (a->>10)::smallint, (a->>11)::smallint, (a->>12)::integer, (a->>16)::pricing_model,
           (a->>13)::boolean, (a->>14)::boolean, (a->>15)::class_visibility,
           (a->>17)::integer, (a->>18)::uuid, nullif(btrim(coalesce(a->>19, '')), ''),
           nullif(btrim(coalesce(a->>20, '')), ''), (a->>21)::boolean
      from term t where t.id = p_term
    returning class.id into v;
    if v is null then return; end if;
  else
    update class set dance_style_id = (a->>0)::uuid, level_id = (a->>1)::uuid, location_id = (a->>2)::uuid,
                     room_id = (a->>3)::uuid, teacher_id = (a->>4)::uuid, name = a->>5,
                     day_of_week = (a->>6)::smallint, start_time = (a->>7)::time,
                     duration_min = (a->>8)::smallint, capacity = (a->>9)::smallint,
                     age_min = (a->>10)::smallint, age_max = (a->>11)::smallint,
                     price_minor = (a->>12)::integer, trials_enabled = (a->>13)::boolean,
                     waitlist_enabled = (a->>14)::boolean, visibility = (a->>15)::class_visibility,
                     pricing = (a->>16)::pricing_model, trial_price_minor = (a->>17)::integer,
                     assistant_id = (a->>18)::uuid, prerequisites = nullif(btrim(coalesce(a->>19, '')), ''),
                     description = nullif(btrim(coalesce(a->>20, '')), ''),
                     trial_needs_approval = (a->>21)::boolean, updated_at = now()
     where class.id = p_class
    returning class.id into v;
    if v is null then return; end if;
  end if;

  update class set level_note = nullif(btrim(coalesce(p_level_note, '')), ''),
                   what_to_bring = nullif(btrim(coalesce(p_bring, '')), ''), updated_at = now()
   where class.id = v;

  if p_class is null then
    n_made := app.generate_class_sessions(v);
  elsif p_reschedule then
    n_net := app.reschedule_class(v);
  end if;
  return query select v, n_made, n_net;
end $$;

-- ── A school's first timetable (onboarding) ───────────────────────────────
-- What the first-timetable card saves: optionally a first location, term and
-- dance style, then each class with its sessions. Either all of it or none,
-- so a second try never adds a second "first" location.
--   p jsonb: { place?: text, term?: {name, from, to}, term_id?: uuid,
--              style?: text, location_id?: uuid,
--              classes: [ {name, day, start, minutes, places, price_minor, style?} ] }
create or replace function app.create_first_timetable(p jsonb)
  returns table (classes int, sessions int)
  language plpgsql security invoker set search_path = public, app, pg_temp as $$
declare loc uuid := (p->>'location_id')::uuid; trm uuid := (p->>'term_id')::uuid; sty uuid;
        c jsonb; r record; n int := 0; s int := 0;
begin
  if nullif(btrim(coalesce(p->>'place', '')), '') is not null then
    insert into location (studio_id, name)
    select id, btrim(p->>'place') from studio where deleted_at is null limit 1
    returning id into loc;
  end if;
  if p ? 'term' and jsonb_typeof(p->'term') = 'object' then
    insert into term (studio_id, name, starts_on, ends_on, status)
    select id, btrim(p->'term'->>'name'), (p->'term'->>'from')::date, (p->'term'->>'to')::date, 'published'
      from studio where deleted_at is null limit 1
    returning id into trm;
  end if;
  if nullif(btrim(coalesce(p->>'style', '')), '') is not null then
    insert into dance_style (studio_id, name, colour, sort_order)
    select id, btrim(p->>'style'), 'violet',
           coalesce((select max(sort_order) + 1 from dance_style where deleted_at is null), 0)
      from studio where deleted_at is null limit 1
    returning id into sty;
  end if;
  if loc is null or trm is null then
    raise exception 'INVALID: add a location and a term first' using errcode = 'check_violation';
  end if;

  for c in select * from jsonb_array_elements(coalesce(p->'classes', '[]'::jsonb)) loop
    select * into r from app.save_class(null, trm, jsonb_build_array(
      coalesce(sty, (c->>'style')::uuid), null, loc, null, null, btrim(c->>'name'), (c->>'day')::int,
      c->>'start', (c->>'minutes')::int, (c->>'places')::int, null, null, coalesce((c->>'price_minor')::int, 0),
      true, true, 'public', 'term', null, null, '', '', false), '', '');
    if r.id is null then
      raise exception 'INVALID: A class could not be added to that term.' using errcode = 'check_violation';
    end if;
    n := n + 1; s := s + coalesce(r.made, 0);
  end loop;
  return query select n, s;
end $$;

-- ── A child, with the consent the family gave on joining (UR-08) ──────────
-- The same fields as people.ts CREATE_STUDENT ($1 … $9), and p_consent as
-- { kind: true | false }. Returns the new student's id; no row back means
-- the caller may not add a child to that family.
create or replace function app.create_student_with_consent(
    p_family uuid, p_first text, p_last text, p_preferred text, p_dob date, p_pronouns text,
    p_school text, p_joined date, p_notes text, p_consent jsonb default '{}'::jsonb)
  returns table (id uuid)
  language plpgsql security invoker set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare v uuid; k text; g text;
begin
  insert into student (studio_id, family_id, first_name, last_name, preferred_name,
                       date_of_birth, pronouns, school, joined_on, notes, created_by)
  select f.studio_id, f.id, p_first, p_last, nullif(btrim(p_preferred), ''), p_dob, nullif(btrim(p_pronouns), ''),
         nullif(btrim(p_school), ''), coalesce(p_joined, current_date), nullif(btrim(p_notes), ''), auth.uid()
    from family f where f.id = p_family
  returning student.id into v;
  if v is null then return; end if;
  for k, g in select key, value from jsonb_each_text(coalesce(p_consent, '{}'::jsonb)) loop
    perform app.set_consent(v, k, g::boolean, 'Recorded when the child was added', false);
  end loop;
  return query select v;
end $$;
