-- ============================================================================
-- 0081 · Term transition preview, event readiness, the weekly family summary
--        (round 6 panel: SW-016, SW-023, SW-021), and app.tick_actions
-- ----------------------------------------------------------------------------
-- SW-016 · Before "Start next term" (app.copy_classes, 0025) the office sees
--   what will happen: each class and its places next term, who would not
--   fit, rooms and teachers booked twice, each family's term fees before and
--   after, re-enrolment replies still missing (0066), and what stays exactly
--   as it is. The preview reads only; copying never touches the old term.
--
-- SW-023 · Event readiness. Per dancer on a show or event: consent given,
--   fee paid, costume size, rehearsals attended, a chaperone, and a licence
--   where one is needed. The office sees everyone; a family sees only their
--   own children.
--
-- SW-021 · Weekly family summary. As well as the daily digest (0041), a
--   family can choose one email a week, on the day they pick, at 5pm: the
--   coming week across their children (classes, shows and rehearsals,
--   deadlines, money due). app.my_week_summary() shows the same lines in the
--   app.
--
-- app.tick_actions(p_studio) runs the scheduled parts of this stream (trial
-- follow-up reminders, 0080; weekly summaries). It is not yet called by
-- app.tick: the lead wires it in at merge time.
-- ============================================================================

-- ════════════════════════════════════════════════════════════════════════════
-- SW-016 · Term transition preview
-- ════════════════════════════════════════════════════════════════════════════
-- A class's term fee: its price for a termly or one-off class, the monthly
-- price for each month the term touches.
create or replace function app.term_fee(p_price int, p_pricing pricing_model, p_term uuid) returns bigint
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select case p_pricing
           when 'monthly' then coalesce(p_price, 0)::bigint * (select (extract(year from age(date_trunc('month', t.ends_on), date_trunc('month', t.starts_on))) * 12
                                                                      + extract(month from age(date_trunc('month', t.ends_on), date_trunc('month', t.starts_on))) + 1)::int
                                                                 from term t where t.id = p_term)
           when 'drop_in' then 0
           else coalesce(p_price, 0)::bigint end
$$;
revoke all on function app.term_fee(int, pricing_model, uuid) from public, authenticated, anon;

create or replace function app.term_transition_preview(p_classes uuid[], p_term uuid, p_reenrol boolean default true)
  returns jsonb
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare t term; from_term uuid; res jsonb;
begin
  select * into t from term where id = p_term and deleted_at is null;
  if t.id is null then raise exception 'INVALID: no such term' using errcode = 'check_violation'; end if;
  perform app.require_admin(t.studio_id);
  if exists (select 1 from class c where c.id = any(p_classes) and c.studio_id <> t.studio_id) then
    raise exception 'FORBIDDEN: that class belongs to another school' using errcode = 'insufficient_privilege';
  end if;
  select min(c.term_id::text)::uuid into from_term from class c where c.id = any(p_classes) and c.deleted_at is null;

  with src as (
    select c.*, (c.term_id <> p_term and exists (select 1 from class x where x.copied_from = c.id and x.term_id = p_term and x.deleted_at is null)) skipped
      from class c where c.id = any(p_classes) and c.deleted_at is null
  ),
  roll as (
    -- Who comes with each class, longest-standing first, as copy_classes takes them.
    select s.id cid, e.student_id, st.family_id, coalesce(e.price_minor, s.price_minor) price,
           coalesce(st.preferred_name, st.first_name) || ' ' || st.last_name nm,
           row_number() over (partition by s.id order by e.started_on, e.created_at) n
      from src s join enrolment e on e.class_id = s.id and e.status = 'active' and e.deleted_at is null
      join student st on st.id = e.student_id and st.deleted_at is null
     where p_reenrol and s.term_id <> p_term and not s.skipped
  ),
  incoming as (
    -- The classes next term will have: those already there, and those being copied in.
    select c.id, c.name, c.day_of_week, c.start_time, c.duration_min, c.room_id, c.teacher_id, c.assistant_id, false copied
      from class c where c.term_id = p_term and c.deleted_at is null
    union all
    select s.id, s.name, s.day_of_week, s.start_time, s.duration_min, s.room_id, s.teacher_id, s.assistant_id, true
      from src s where not s.skipped
  ),
  rooms as (
    select a.name a_name, b.name b_name, r.name || coalesce(' · ' || l.name, '') room, a.day_of_week dow,
           greatest(a.start_time, b.start_time) at_time
      from incoming a join incoming b on a.room_id = b.room_id and a.day_of_week = b.day_of_week and (a.copied or b.copied)
       and (a.id::text < b.id::text) and a.start_time < b.start_time + make_interval(mins => b.duration_min)
       and b.start_time < a.start_time + make_interval(mins => a.duration_min)
      join room r on r.id = a.room_id left join location l on l.id = r.location_id
  ),
  staff as (
    select x.a_name, x.b_name, sm.display_name teacher, x.dow, x.at_time from (
      select a.name a_name, b.name b_name, ta.tid, a.day_of_week dow, greatest(a.start_time, b.start_time) at_time
        from incoming a cross join lateral (values (a.teacher_id), (a.assistant_id)) ta(tid)
        join incoming b on a.day_of_week = b.day_of_week and (a.copied or b.copied) and a.id::text < b.id::text
         and ta.tid in (b.teacher_id, b.assistant_id)
         and a.start_time < b.start_time + make_interval(mins => b.duration_min)
         and b.start_time < a.start_time + make_interval(mins => a.duration_min)
       where ta.tid is not null) x
      join staff_member sm on sm.id = x.tid
  ),
  fam_old as (
    select st.family_id fid, sum(app.term_fee(coalesce(e.price_minor, c.price_minor), c.pricing, c.term_id)) amt
      from enrolment e join class c on c.id = e.class_id and c.deleted_at is null and c.term_id = from_term
      join student st on st.id = e.student_id and st.deleted_at is null
     where e.status = 'active' and e.deleted_at is null
     group by st.family_id
  ),
  fam_new as (
    select q.fid, sum(q.amt) amt from (
      select st.family_id fid, app.term_fee(coalesce(e.price_minor, c.price_minor), c.pricing, p_term) amt
        from enrolment e join class c on c.id = e.class_id and c.deleted_at is null and c.term_id = p_term
        join student st on st.id = e.student_id and st.deleted_at is null
       where e.status = 'active' and e.deleted_at is null
      union all
      select r.family_id, app.term_fee(r.price, s.pricing, p_term)
        from roll r join src s on s.id = r.cid where r.n <= s.capacity
         and not exists (select 1 from enrolment e join class c on c.id = e.class_id and c.copied_from = s.id and c.term_id = p_term
                          where e.student_id = r.student_id and e.status = 'active' and e.deleted_at is null)) q
     group by q.fid
  ),
  fees as (
    select f.id, f.name, coalesce(o.amt, 0) old_minor, coalesce(n.amt, 0) new_minor
      from family f left join fam_old o on o.fid = f.id left join fam_new n on n.fid = f.id
     where f.studio_id = t.studio_id and f.deleted_at is null and (o.fid is not null or n.fid is not null)
  ),
  waiting as (
    select coalesce(st.preferred_name, st.first_name) || ' ' || st.last_name child, coalesce(c.name, fc.name) class_name, r.respond_by, r.status round_status
      from reenrolment_round r join reenrolment_offer o on o.round_id = r.id and o.status = 'proposed'
      join student st on st.id = o.student_id and st.deleted_at is null
      left join class c on c.id = o.class_id left join class fc on fc.id = o.from_class_id
     where r.to_term_id = p_term and r.status in ('draft', 'open', 'closed')
  )
  select jsonb_build_object(
    'term', jsonb_build_object('id', t.id, 'name', t.name, 'starts_on', t.starts_on, 'ends_on', t.ends_on),
    'classes', coalesce((select jsonb_agg(jsonb_build_object(
        'id', s.id, 'name', s.name, 'day_of_week', s.day_of_week, 'start_time', to_char(s.start_time, 'HH24:MI'),
        'capacity', s.capacity, 'skipped', s.skipped,
        'carried', (select count(*) from roll r where r.cid = s.id and r.n <= s.capacity),
        'not_fitted', coalesce((select jsonb_agg(r.nm order by r.n) from roll r where r.cid = s.id and r.n > s.capacity), '[]'::jsonb),
        'price_minor', s.price_minor, 'pricing', s.pricing)
        order by s.day_of_week, s.start_time, s.name) from src s), '[]'::jsonb),
    'room_clashes', coalesce((select jsonb_agg(jsonb_build_object('a', r.a_name, 'b', r.b_name, 'room', r.room,
        'day_of_week', r.dow, 'at', to_char(r.at_time, 'HH24:MI'))) from rooms r), '[]'::jsonb),
    'teacher_clashes', coalesce((select jsonb_agg(jsonb_build_object('a', x.a_name, 'b', x.b_name, 'teacher', x.teacher,
        'day_of_week', x.dow, 'at', to_char(x.at_time, 'HH24:MI'))) from staff x), '[]'::jsonb),
    'fees', coalesce((select jsonb_agg(jsonb_build_object('family_id', f.id, 'family', f.name,
        'old_minor', f.old_minor, 'new_minor', f.new_minor) order by abs(f.new_minor - f.old_minor) desc, f.name)
        from fees f where f.old_minor <> f.new_minor), '[]'::jsonb),
    'fees_unchanged', (select count(*) from fees f where f.old_minor = f.new_minor),
    'unanswered', coalesce((select jsonb_agg(jsonb_build_object('child', w.child, 'class', w.class_name,
        'respond_by', w.respond_by, 'round_status', w.round_status) order by w.child) from waiting w), '[]'::jsonb),
    'kept', jsonb_build_object(
        'registers', (select count(*) from attendance_record ar join class_session cs on cs.id = ar.session_id
                       join class c on c.id = cs.class_id where c.term_id = from_term and ar.deleted_at is null),
        'enrolments', (select count(*) from enrolment e join class c on c.id = e.class_id where c.term_id = from_term and e.deleted_at is null),
        'invoices', (select count(*) from invoice i where i.term_id = from_term and i.deleted_at is null),
        'feedback', (select count(*) from feedback_note fn where fn.studio_id = t.studio_id and fn.deleted_at is null))
  ) into res;
  return res;
end $$;
revoke all on function app.term_transition_preview(uuid[], uuid, boolean) from public;
grant execute on function app.term_transition_preview(uuid[], uuid, boolean) to authenticated;

-- ════════════════════════════════════════════════════════════════════════════
-- SW-023 · Event readiness
-- ════════════════════════════════════════════════════════════════════════════
create or replace function app.event_readiness(p_event uuid)
  returns table (student_id uuid, student text, class_name text,
                 consent_ok boolean, consent text, fee text, costume text, costume_detail text,
                 rehearsals_held int, rehearsals_attended int, chaperone_ok boolean, chaperone text,
                 licence text, ready boolean, missing text[])
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare ev studio_event; sc uuid[]; mine boolean := false;
begin
  select * into ev from studio_event where id = p_event and deleted_at is null;
  if ev.id is null then return; end if;
  sc := app.office_class_scope(ev.studio_id);
  if sc is not null and cardinality(sc) = 0 then
    mine := true;     -- a family: their own children only
  end if;
  return query
  with dancers as (
    select p.student_id sid, coalesce(s.preferred_name, s.first_name) || ' ' || s.last_name nm
      from event_participant p join student s on s.id = p.student_id and s.deleted_at is null
     where p.event_id = ev.id and p.status = 'confirmed' and p.deleted_at is null
       and (not mine or p.student_id in (select app.guardian_student_ids()))
       and (mine or sc is null or p.student_id in (select app.admin_scope_student_ids()))
  ),
  routines as (
    select d.sid, r.id rid from dancers d join routine_dancer rd on rd.student_id = d.sid
      join event_routine r on r.id = rd.routine_id and r.event_id = ev.id and r.deleted_at is null
  ),
  reh as (
    select r.id from studio_event r where r.parent_event_id = ev.id and r.deleted_at is null and r.status <> 'cancelled' and r.starts_at < now()
  ),
  x as (
    select d.sid, d.nm,
           (select string_agg(distinct c.name, ', ') from enrolment e join class c on c.id = e.class_id
             where e.student_id = d.sid and e.status = 'active' and e.deleted_at is null
               and c.id in (select r.class_id from event_routine r where r.event_id = ev.id and r.deleted_at is null)) cls,
           (select e.granted from app.consent_effective(d.sid, 'photography') e) photo,
           (select e.disputed from app.consent_effective(d.sid, 'photography') e) photo_d,
           (select e.granted from app.consent_effective(d.sid, 'video') e) video,
           (select e.disputed from app.consent_effective(d.sid, 'video') e) video_d,
           case
             when exists (select 1 from exam_session xs where xs.event_id = ev.id and xs.deleted_at is null) then
               coalesce((select app.exam_fee_state(en.fee_minor, i.status, i.id is not null)
                           from exam_session xs join exam_entry en on en.session_id = xs.id and en.student_id = d.sid and en.status <> 'withdrawn'
                           left join invoice i on i.id = en.invoice_id and i.deleted_at is null
                          where xs.event_id = ev.id limit 1), 'none')
             when coalesce(ev.cost_minor, 0) = 0 then 'none'
             else coalesce((select case i.status when 'paid' then 'paid' when 'part_paid' then 'part_paid' else 'unpaid' end
                              from invoice_item ii join invoice i on i.id = ii.invoice_id and i.deleted_at is null
                             where ii.event_id = ev.id and ii.student_id = d.sid and ii.deleted_at is null
                               and i.status not in ('void', 'refunded', 'draft')
                             order by i.status = 'paid' desc limit 1), 'unbilled') end fee,
           (select count(*)::int from costume_item ci where ci.event_id = ev.id and ci.deleted_at is null
              and (ci.routine_id is null or ci.routine_id in (select rid from routines r where r.sid = d.sid))) items,
           (select count(*)::int from costume_item ci join costume_order co on co.item_id = ci.id and co.student_id = d.sid
             where ci.event_id = ev.id and ci.deleted_at is null and co.size is not null
               and (ci.routine_id is null or ci.routine_id in (select rid from routines r where r.sid = d.sid))) sized,
           (select string_agg(ci.name || ': ' || coalesce(co.size, 'size not given'), ', ' order by ci.name)
              from costume_item ci left join costume_order co on co.item_id = ci.id and co.student_id = d.sid
             where ci.event_id = ev.id and ci.deleted_at is null
               and (ci.routine_id is null or ci.routine_id in (select rid from routines r where r.sid = d.sid))) cos_detail,
           (select count(*)::int from reh) held,
           (select count(*)::int from rehearsal_attendance ra where ra.student_id = d.sid and ra.rehearsal_id in (select id from reh)
              and ra.status in ('present', 'late')) came,
           (select bool_and(coalesce((select count(*) from event_helper_signup su where su.slot_id = sl.id), 0) >= sl.needed)
              from event_helper_slot sl where sl.event_id = ev.id and sl.deleted_at is null and sl.role ~* 'chaperon'
               and (sl.routine_id is null or sl.routine_id in (select rid from routines r where r.sid = d.sid))) slot_ok,
           (select string_agg(distinct su.name, ', ') from event_helper_slot sl join event_helper_signup su on su.slot_id = sl.id
             where sl.event_id = ev.id and sl.deleted_at is null and sl.role ~* 'chaperon'
               and (sl.routine_id is null or sl.routine_id in (select rid from routines r where r.sid = d.sid))) slot_names,
           (select string_agg(ch.name, ', ' order by ch.name) from event_chaperone ch where ch.event_id = ev.id and ch.deleted_at is null and ch.checked) checked_names,
           (select pl.needed || ':' || pl.status from performer_licence pl where pl.event_id = ev.id and pl.student_id = d.sid) lic,
           -- Shows and competitions need a chaperone; anything else only if the office has planned one.
           (ev.kind in ('show', 'competition')
             or exists (select 1 from event_helper_slot sl where sl.event_id = ev.id and sl.deleted_at is null and sl.role ~* 'chaperon')
             or exists (select 1 from event_chaperone ch where ch.event_id = ev.id and ch.deleted_at is null)) needs_ch
      from dancers d
  ),
  y as (
    select x.*,
           (x.photo is not null and x.video is not null and not coalesce(x.photo_d, false) and not coalesce(x.video_d, false)) c_ok,
           (not x.needs_ch or coalesce(x.slot_ok, x.checked_names is not null)) ch_ok,
           case when x.items = 0 then 'none' when x.sized >= x.items then 'set' else 'missing' end cos,
           case when x.lic is null or x.lic like 'not_needed:%' then 'not_needed'
                when x.lic like 'unknown:%' then 'unknown'
                when x.lic like '%:issued' then 'issued' else 'needed' end li
      from x
  )
  select y.sid, y.nm, y.cls, y.c_ok,
         'Photos ' || case when y.photo_d then 'disputed' when y.photo then 'yes' when y.photo is false then 'no' else 'not answered' end
           || ' · Video ' || case when y.video_d then 'disputed' when y.video then 'yes' when y.video is false then 'no' else 'not answered' end,
         y.fee, y.cos, y.cos_detail, y.held, y.came, y.ch_ok,
         case when not y.needs_ch then 'Not needed'
              -- A family is told whether one is arranged, not who.
              when mine then case when y.ch_ok then 'Arranged' else 'Not arranged yet' end
              when y.slot_names is not null then y.slot_names
              when y.slot_ok is not null then 'Chaperone place not filled'
              when y.checked_names is not null then y.checked_names
              else 'No checked chaperone yet' end,
         y.li,
         y.c_ok and y.fee in ('none', 'paid') and y.cos <> 'missing' and y.ch_ok and y.li <> 'needed',
         array_remove(array[
           case when not y.c_ok then 'consent' end,
           case when y.fee not in ('none', 'paid') then 'fee' end,
           case when y.cos = 'missing' then 'costume' end,
           case when not y.ch_ok then 'chaperone' end,
           case when y.li = 'needed' then 'licence' end], null)
    from y order by 14, 2;
end $$;
revoke all on function app.event_readiness(uuid) from public;
grant execute on function app.event_readiness(uuid) to authenticated;

-- A family's own children, on every show or event ahead they are dancing in.
create or replace function app.my_event_readiness()
  returns table (event_id uuid, event_title text, starts_at timestamptz, student_id uuid, student text,
                 consent_ok boolean, consent text, fee text, costume text, costume_detail text,
                 rehearsals_held int, rehearsals_attended int, chaperone_ok boolean, chaperone text,
                 licence text, ready boolean, missing text[])
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select e.id, e.title, e.starts_at, r.student_id, r.student, r.consent_ok, r.consent, r.fee, r.costume, r.costume_detail,
         r.rehearsals_held, r.rehearsals_attended, r.chaperone_ok, r.chaperone, r.licence, r.ready, r.missing
    from studio_event e
    cross join lateral app.event_readiness(e.id) r
   where e.deleted_at is null and e.status = 'published' and e.parent_event_id is null and e.starts_at >= now()
     and e.kind in ('show', 'competition', 'workshop', 'exam')
     and e.id in (select p.event_id from event_participant p where p.student_id in (select app.guardian_student_ids())
                   and p.status = 'confirmed' and p.deleted_at is null)
     and r.student_id in (select app.guardian_student_ids())
   order by e.starts_at, r.student
$$;
revoke all on function app.my_event_readiness() from public;
grant execute on function app.my_event_readiness() to authenticated;

-- ════════════════════════════════════════════════════════════════════════════
-- SW-021 · Weekly family summary
-- ════════════════════════════════════════════════════════════════════════════
alter table user_account add column if not exists weekly_summary boolean not null default false;
alter table user_account add column if not exists weekly_summary_dow smallint not null default 0
  check (weekly_summary_dow between 0 and 6);                                       -- 0 = Sunday
alter table user_account add column if not exists last_weekly_at timestamptz;

create or replace function app.set_weekly_summary(p_on boolean, p_dow int default 0) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if auth.uid() is null then raise exception 'FORBIDDEN: sign in first' using errcode = 'insufficient_privilege'; end if;
  if p_dow is null or p_dow not between 0 and 6 then raise exception 'INVALID: choose a day' using errcode = 'check_violation'; end if;
  update user_account set weekly_summary = coalesce(p_on, false), weekly_summary_dow = p_dow where id = auth.uid();
end $$;
revoke all on function app.set_weekly_summary(boolean, int) from public;
grant execute on function app.set_weekly_summary(boolean, int) to authenticated;

-- The week from p_from for one person's children: one line each, in sections.
create or replace function app.family_week_summary(p_user uuid, p_from date)
  returns table (section text, ord int, child text, line text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with g as (
    select gd.id gid, gd.family_id fid, gd.studio_id sid, coalesce(a.see_schedule, true) sched, coalesce(a.see_payments, true) pay
      from guardian gd left join guardian_access a on a.guardian_id = gd.id
     where gd.user_id = p_user and gd.deleted_at is null and app.studio_writable(gd.studio_id)
  ),
  kids as (
    select s.id, coalesce(s.preferred_name, s.first_name) nm from student s join g on g.fid = s.family_id and g.sched
     where s.deleted_at is null
  ),
  win as (select p_from d0, p_from + 7 d1)
  select 'Classes', 1, k.nm,
         string_agg(c.name || ' ' || to_char(cs.starts_at at time zone st.timezone, 'FMDy HH24:MI')
                    || case when cs.status = 'cancelled' then ' (cancelled)' else '' end, ', ' order by cs.starts_at)
    from kids k join enrolment e on e.student_id = k.id and e.status = 'active' and e.deleted_at is null
    join class c on c.id = e.class_id and c.deleted_at is null
    join class_session cs on cs.class_id = c.id and cs.deleted_at is null
    join studio st on st.id = c.studio_id, win
   where (cs.starts_at at time zone st.timezone)::date >= win.d0 and (cs.starts_at at time zone st.timezone)::date < win.d1
   group by k.nm
  union all
  select 'Shows and events', 2, k.nm,
         ev.title || ', ' || to_char(ev.starts_at at time zone st.timezone, 'FMDy FMDD FMMon HH24:MI') || coalesce(' at ' || ev.venue, '')
    from kids k join event_participant p on p.student_id = k.id and p.status = 'confirmed' and p.deleted_at is null
    join studio_event top on top.id = p.event_id and top.deleted_at is null
    join studio_event ev on (ev.id = top.id or ev.parent_event_id = top.id) and ev.deleted_at is null and ev.status = 'published'
    join studio st on st.id = ev.studio_id, win
   where (ev.starts_at at time zone st.timezone)::date >= win.d0 and (ev.starts_at at time zone st.timezone)::date < win.d1
  union all
  select 'To do', 3, a.child, a.title || coalesce(' (' || case when a.due_on < p_from then 'overdue' else 'by ' || to_char(a.due_on, 'FMDy FMDD FMMon') end || ')', '')
    from app.family_actions_for(p_user) a, win
   where a.kind not in ('payment', 'exam_fee') and (a.due_on is null or a.due_on < win.d1)
  union all
  select 'Money', 4, a.child, a.title || ' · ' || a.detail
    from app.family_actions_for(p_user) a, win
   where a.kind in ('payment', 'exam_fee') and (a.due_on is null or a.due_on < win.d1)
  order by 2, 3, 4
$$;
revoke all on function app.family_week_summary(uuid, date) from public, authenticated, anon;

-- In the app: the week ahead, as the email would put it.
create or replace function app.my_week_summary()
  returns table (section text, ord int, child text, line text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select * from app.family_week_summary(auth.uid(), current_date) where auth.uid() is not null
$$;
revoke all on function app.my_week_summary() from public;
grant execute on function app.my_week_summary() to authenticated;

-- One email per person per school on their chosen day, from 5pm school time.
create or replace function app.send_weekly_summaries(p_studio uuid, p_now timestamptz default now()) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare st studio; u record; body text; local_now timestamp; n int := 0;
begin
  select * into st from studio where id = p_studio and deleted_at is null;
  if st.id is null then return 0; end if;
  local_now := p_now at time zone st.timezone;
  if local_now::time < time '17:00' then return 0; end if;
  for u in select distinct ua.id, ua.full_name, ua.email
             from user_account ua join guardian g on g.user_id = ua.id and g.studio_id = p_studio and g.deleted_at is null
            where ua.weekly_summary and ua.deleted_at is null and coalesce(ua.email, '') ~ '@'
              and ua.weekly_summary_dow = extract(dow from local_now)::int
              and coalesce((ua.last_weekly_at at time zone st.timezone)::date, date '2000-01-01') < local_now::date loop
    select string_agg(x.block, E'\n\n' order by x.ord) into body from (
      select s.ord, s.section || E'\n' || string_agg('• ' || coalesce(s.child || ': ', '') || s.line, E'\n' order by s.child, s.line) block
        from app.family_week_summary(u.id, local_now::date + 1) s group by s.ord, s.section) x;
    update user_account set last_weekly_at = p_now where id = u.id;
    continue when body is null;
    insert into outbound_message (studio_id, channel, to_name, to_address, subject, body, user_id, not_before)
    values (p_studio, 'email', u.full_name, u.email, st.name || ': your week ahead',
            'Here is the week ahead, from ' || to_char(local_now::date + 1, 'FMDay FMDD FMMonth') || E':\n\n' || body
              || E'\n\nOpen Swayvo to see more. You chose a weekly summary; change this in your notification settings.',
            u.id, app.after_quiet(u.id, p_studio, p_now));
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function app.send_weekly_summaries(uuid, timestamptz) from public, authenticated, anon;
grant execute on function app.send_weekly_summaries(uuid, timestamptz) to service_role;

-- ════════════════════════════════════════════════════════════════════════════
-- The scheduled parts of this stream, for one school
-- ════════════════════════════════════════════════════════════════════════════
create or replace function app.tick_actions(p_studio uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare n int := 0;
begin
  begin
    n := n + coalesce(app.trial_follow_up_reminders(p_studio), 0);
  exception when others then null;   -- one job's failure must not stop the other
  end;
  begin
    n := n + coalesce(app.send_weekly_summaries(p_studio), 0);
  exception when others then null;
  end;
  return n;
end $$;
revoke all on function app.tick_actions(uuid) from public, authenticated, anon;
grant execute on function app.tick_actions(uuid) to service_role;
