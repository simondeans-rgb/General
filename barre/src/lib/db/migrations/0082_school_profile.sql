-- ============================================================================
-- 0082 · School profile, simpler mode, the getting-started checklist and
--        adoption counts (SW-013, SW-028, SW-027)
-- ----------------------------------------------------------------------------
-- SW-013 / SW-028  A school says how big it is (small, growing, large or
--   multi-site) and whether it does exams, shows or competitions. Small and
--   growing schools start in simpler mode: the screens keep everything, but
--   advanced tools (other sites, billing runs and discount rules,
--   automations, the Xero file, legal holds and the like) wait behind
--   "Show advanced settings". Nothing is deleted or switched off; simpler
--   mode only changes what is shown first. Safeguarding basics are never
--   hidden.
--
--   The getting-started checklist is seven facts the database can check:
--   school profile chosen, classes added, families in, payment instructions
--   set, safeguarding lead named, first register taken, parents invited. It
--   is computed, never typed, so it cannot drift. The first time each fact
--   becomes true is kept in setup_milestone, so the platform team can see
--   how long schools take to get going (extends 0036's activation view).
--
-- SW-027  Product adoption: per school, per week, how much each part of the
--   product was used — registers taken, feedback published, invoices sent,
--   messages, families active, bookings. Counted from records the school
--   already has; no one is tracked, no names or ids leave, and nothing goes
--   to a third party. The platform sees every school; a school's office sees
--   only its own.
--
-- app.tick_setup(p_studio) records milestones for one school; the lead wires
-- it into app.tick.
-- ============================================================================

alter table studio add column school_size text check (school_size in ('small', 'growing', 'large'));
alter table studio add column school_offers text[] not null default '{}'
  check (school_offers <@ array['exams', 'shows', 'competitions']::text[]);
alter table studio add column simple_mode boolean not null default false;

-- ── Profile ────────────────────────────────────────────────────────────────
create or replace function app.set_school_profile(p_size text, p_offers text[], p_simple boolean default null)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; offers text[];
begin
  select id into sid from studio where deleted_at is null and app.is_admin(id) and app.in_scope(id) limit 1;
  if sid is null then
    raise exception 'FORBIDDEN: only the school office can change this' using errcode = 'insufficient_privilege';
  end if;
  if not app.studio_writable(sid) then
    raise exception 'FORBIDDEN: this school is read-only' using errcode = 'insufficient_privilege';
  end if;
  if p_size is null or p_size not in ('small', 'growing', 'large') then
    raise exception 'INVALID: choose small, growing or large' using errcode = 'check_violation';
  end if;
  select coalesce(array_agg(distinct o order by o), '{}') into offers
    from unnest(coalesce(p_offers, '{}')) o where o in ('exams', 'shows', 'competitions');
  update studio set school_size = p_size, school_offers = offers,
         simple_mode = coalesce(p_simple, p_size <> 'large'), updated_at = now()
   where id = sid;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'update', 'studio', sid,
          'School profile: ' || p_size || case when cardinality(offers) > 0 then ', with ' || array_to_string(offers, ', ') else '' end
          || case when coalesce(p_simple, p_size <> 'large') then '; simpler mode on' else '; all settings shown' end);
end $$;

-- Starting a school online, saying what kind it is at the same time.
create or replace function app.start_school_profile(p_name text, p_owner_name text, p_owner_email text,
                                                    p_size text default null, p_offers text[] default '{}')
  returns table (studio_id uuid, invitation_token text, trial_ends_on date)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare r record;
begin
  if p_size is not null and p_size not in ('small', 'growing', 'large') then
    raise exception 'INVALID: choose small, growing or large' using errcode = 'check_violation';
  end if;
  select * into r from app.start_school(p_name, p_owner_name, p_owner_email);
  if p_size is not null then
    update studio set school_size = p_size,
           school_offers = (select coalesce(array_agg(distinct o order by o), '{}') from unnest(coalesce(p_offers, '{}')) o
                             where o in ('exams', 'shows', 'competitions')),
           simple_mode = p_size <> 'large'
     where id = r.studio_id;
  end if;
  return query select r.studio_id, r.invitation_token, r.trial_ends_on;
end $$;

-- ── Getting-started checklist ──────────────────────────────────────────────
create table setup_milestone (
  studio_id uuid not null references studio(id) on delete cascade,
  key       text not null,
  done_at   timestamptz not null default now(),
  primary key (studio_id, key)
);
-- Read and written only through the functions below.
alter table setup_milestone enable row level security; alter table setup_milestone force row level security;
grant select, insert, update, delete on setup_milestone to service_role;

create or replace function app.setup_facts(p_studio uuid)
  returns table (key text, sort int, label text, hint text, href text, n int)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select * from (values
    ('profile', 1, 'Say what kind of school you are', 'Size, and whether you do exams, shows or competitions. It decides what Swayvo shows first.', '/studio',
       (select (school_size is not null)::int from studio where id = p_studio)),
    ('classes', 2, 'Add your classes', 'Day, time, places and price. Sessions are made for you.', '/onboarding#ob-timetable',
       (select count(*)::int from class where studio_id = p_studio and deleted_at is null)),
    ('families', 3, 'Bring your families in', 'Import the spreadsheet you keep, or add families one by one.', '/people?import=1',
       (select count(*)::int from family where studio_id = p_studio and deleted_at is null and not is_prospect)),
    ('payments', 4, 'Tell families how to pay', 'Your bank details, shown to families on every invoice.', '/studio#money',
       (select count(*)::int from studio_bank_details where studio_id = p_studio)),
    ('safeguarding', 5, 'Name your safeguarding lead', 'Until a lead is named, concerns come only to the owner.', '/safeguarding',
       (select (dsl_user_id is not null)::int from studio where id = p_studio)),
    ('register', 6, 'Take your first register', 'On the day, from Today or the teacher''s app.', '/today',
       (select count(*)::int from class_session where studio_id = p_studio and register_closed_at is not null)),
    ('parents', 7, 'Invite parents to the app', 'Invitation links for every parent with an email address.', '/people?import=1',
       (select count(*)::int from guardian where studio_id = p_studio and user_id is not null and deleted_at is null))
  ) v(key, sort, label, hint, href, n)
$$;
revoke all on function app.setup_facts(uuid) from public;

create or replace function app.setup_checklist()
  returns table (key text, label text, hint text, href text, done boolean, n int, done_at timestamptz)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select id into sid from studio where deleted_at is null and app.is_admin(id) and app.in_scope(id) limit 1;
  if sid is null then
    raise exception 'FORBIDDEN: only the school office can see setup' using errcode = 'insufficient_privilege';
  end if;
  return query
  select f.key, f.label, f.hint, f.href, f.n > 0, f.n, m.done_at
    from app.setup_facts(sid) f
    left join setup_milestone m on m.studio_id = sid and m.key = f.key
   order by f.sort;
end $$;

-- Keep the first time each fact came true. Returns how many were new.
create or replace function app.record_setup_milestones_for(p_studio uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare k int;
begin
  insert into setup_milestone (studio_id, key)
  select p_studio, f.key from app.setup_facts(p_studio) f where f.n > 0
  on conflict do nothing;
  get diagnostics k = row_count;
  return k;
end $$;
revoke all on function app.record_setup_milestones_for(uuid) from public;

create or replace function app.record_setup_progress() returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select id into sid from studio where deleted_at is null and app.is_admin(id) and app.in_scope(id) limit 1;
  if sid is null then
    raise exception 'FORBIDDEN: only the school office can see setup' using errcode = 'insufficient_privilege';
  end if;
  if not app.studio_writable(sid) then return 0; end if;
  perform app.record_setup_milestones_for(sid);
  return (select (count(*) filter (where n > 0) * 100 / count(*))::int from app.setup_facts(sid));
end $$;

-- For app.tick: the lead wires this in.
create or replace function app.tick_setup(p_studio uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if p_studio is null or not exists (select 1 from studio where id = p_studio and deleted_at is null) then return 0; end if;
  return app.record_setup_milestones_for(p_studio);
end $$;
revoke all on function app.tick_setup(uuid) from public;
grant execute on function app.tick_setup(uuid) to service_role;

-- ── Activation, extended (0036) ────────────────────────────────────────────
-- Adds what the school said it is, the checklist and how many days it took
-- to take a first register. Counts only, never names.
drop function app.platform_activation();
create function app.platform_activation()
  returns table (id uuid, name text, status text, pilot_cohort text, pilot_started_on date, days_in int,
                 classes int, families int, parents_signed_in_pct int, registers_7d int, registers_28d int,
                 invoices_sent int, messages_28d int, feedback_shared_28d int,
                 setup_done boolean, families_in boolean, registers_weekly boolean, parents_on boolean,
                 billing_on boolean, talking boolean, score int, stuck_on text,
                 school_size text, school_offers text[], simple_mode boolean,
                 checklist_done int, checklist_total int, checklist_pct int, checklist_next text,
                 days_to_first_register int)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  perform app.require_platform_admin();
  return query
  with base as (
    select s.id, s.name, s.status, s.pilot_cohort, s.pilot_started_on, s.created_at, s.school_size, s.school_offers, s.simple_mode,
           (current_date - coalesce(s.pilot_started_on, s.created_at::date))::int days_in,
           (select count(*)::int from class c where c.studio_id = s.id and c.deleted_at is null) classes,
           (select count(*)::int from family f where f.studio_id = s.id and f.deleted_at is null and not f.is_prospect) families,
           (select round(100.0 * count(*) filter (where exists (select 1 from guardian g where g.family_id = f.id and g.user_id is not null and g.deleted_at is null))
                    / nullif(count(*), 0))::int
              from family f where f.studio_id = s.id and f.deleted_at is null and not f.is_prospect) parents_pct,
           (select count(*)::int from class_session cs where cs.studio_id = s.id and cs.register_closed_at > now() - interval '7 days') reg7,
           (select count(*)::int from class_session cs where cs.studio_id = s.id and cs.register_closed_at > now() - interval '28 days') reg28,
           (select count(*)::int from invoice i where i.studio_id = s.id and i.deleted_at is null and i.status <> 'draft') invoices,
           (select count(*)::int from communication c where c.studio_id = s.id and c.deleted_at is null and c.sent_at > now() - interval '28 days') msgs,
           (select count(*)::int from feedback_note f where f.studio_id = s.id and f.shared_at > now() - interval '28 days') fb,
           (select min(cs.register_closed_at) from class_session cs where cs.studio_id = s.id and cs.register_closed_at is not null) first_reg
      from studio s where s.deleted_at is null
  ), flags as (
    select b.*, b.classes >= 3 setup, b.families >= 10 fam, b.reg7 >= 1 and b.reg28 >= 4 reg,
           coalesce(b.parents_pct, 0) >= 50 parents, b.invoices >= 1 billing, b.msgs >= 4 talk
      from base b
  ), check_ as (
    select f.id, count(*) filter (where x.n > 0)::int done_n, count(*)::int total_n,
           (array_agg(x.label order by x.sort) filter (where x.n = 0))[1] next_label
      from flags f cross join lateral app.setup_facts(f.id) x group by f.id
  )
  select f.id, f.name, f.status, f.pilot_cohort, f.pilot_started_on, f.days_in, f.classes, f.families, f.parents_pct,
         f.reg7, f.reg28, f.invoices, f.msgs, f.fb, f.setup, f.fam, f.reg, f.parents, f.billing, f.talk,
         (f.setup::int + f.fam::int + f.reg::int + f.parents::int + f.billing::int + f.talk::int) * 100 / 6,
         case when not f.setup then 'Setting up classes' when not f.fam then 'Bringing families in'
              when not f.reg then 'Taking registers each week' when not f.parents then 'Getting parents signed in'
              when not f.billing then 'Sending invoices' when not f.talk then 'Messaging families' end,
         f.school_size, f.school_offers, f.simple_mode,
         c.done_n, c.total_n, c.done_n * 100 / greatest(c.total_n, 1), c.next_label,
         case when f.first_reg is not null then greatest((f.first_reg::date - f.created_at::date), 0)::int end
    from flags f join check_ c on c.id = f.id
   order by f.pilot_cohort nulls last, f.name;
end $$;

-- ── Adoption counts (SW-027) ───────────────────────────────────────────────
-- One row per week, oldest first. Counts only.
create or replace function app.adoption_weeks(p_studio uuid, p_weeks int)
  returns table (week_start date, registers int, feedback int, invoices int, messages int, families_active int, bookings int)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with w as (
    select d::date ws, (d + interval '7 days') we
      from generate_series(date_trunc('week', now()) - make_interval(weeks => greatest(least(coalesce(p_weeks, 8), 26), 1) - 1),
                           date_trunc('week', now()), interval '7 days') d
  ), fam_users as (
    select g.user_id, g.family_id from guardian g
     where g.studio_id = p_studio and g.user_id is not null and g.deleted_at is null
  )
  select w.ws,
    (select count(*)::int from class_session cs where cs.studio_id = p_studio and cs.register_closed_at >= w.ws and cs.register_closed_at < w.we),
    (select count(*)::int from feedback_note f where f.studio_id = p_studio and f.deleted_at is null and f.shared_at >= w.ws and f.shared_at < w.we),
    (select count(*)::int from invoice i where i.studio_id = p_studio and i.deleted_at is null and i.status <> 'draft'
        and i.issued_on >= w.ws and i.issued_on < w.we::date),
    (select count(*)::int from communication c where c.studio_id = p_studio and c.deleted_at is null and c.sent_at >= w.ws and c.sent_at < w.we),
    (select count(distinct fu.family_id)::int from fam_users fu
      where exists (select 1 from notification n where n.studio_id = p_studio and n.user_id = fu.user_id and n.read_at >= w.ws and n.read_at < w.we)
         or exists (select 1 from communication c where c.studio_id = p_studio and c.sent_by = fu.user_id and c.sent_at >= w.ws and c.sent_at < w.we)
         or exists (select 1 from drop_in_booking b where b.studio_id = p_studio and b.booked_by = fu.user_id and b.created_at >= w.ws and b.created_at < w.we)),
    (select count(*)::int from drop_in_booking b where b.studio_id = p_studio and b.status = 'booked' and b.created_at >= w.ws and b.created_at < w.we)
      + (select count(*)::int from trial t where t.studio_id = p_studio and t.created_at >= w.ws and t.created_at < w.we)
    from w order by w.ws
$$;
revoke all on function app.adoption_weeks(uuid, int) from public;

-- Every school, for the platform team.
create or replace function app.platform_adoption(p_weeks int default 8)
  returns table (studio_id uuid, name text, week_start date, registers int, feedback int, invoices int,
                 messages int, families_active int, bookings int)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  perform app.require_platform_admin();
  return query
  select s.id, s.name, a.* from studio s cross join lateral app.adoption_weeks(s.id, p_weeks) a
   where s.deleted_at is null order by s.name, a.week_start;
end $$;

-- One school's own figures, for its office. Never another school's.
create or replace function app.school_adoption(p_weeks int default 8)
  returns table (week_start date, registers int, feedback int, invoices int, messages int, families_active int, bookings int)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select id into sid from studio where deleted_at is null and app.is_admin(id) and app.in_scope(id) limit 1;
  if sid is null then
    raise exception 'FORBIDDEN: only the school office can see this' using errcode = 'insufficient_privilege';
  end if;
  return query select * from app.adoption_weeks(sid, p_weeks);
end $$;

revoke all on function app.set_school_profile(text, text[], boolean), app.start_school_profile(text, text, text, text, text[]),
  app.setup_checklist(), app.record_setup_progress(), app.platform_activation(), app.platform_adoption(int), app.school_adoption(int) from public;
grant execute on function app.set_school_profile(text, text[], boolean), app.setup_checklist(), app.record_setup_progress(),
  app.platform_activation(), app.platform_adoption(int), app.school_adoption(int) to authenticated;
grant execute on function app.start_school_profile(text, text, text, text, text[]) to anon, authenticated;
