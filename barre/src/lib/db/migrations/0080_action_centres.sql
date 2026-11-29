-- ============================================================================
-- 0080 · Action centres, retention signals and trial follow-up
--        (round 6 panel: SW-011, SW-012, SW-015, SW-025)
-- ----------------------------------------------------------------------------
-- SW-011 · Owner action centre. Today's "Needs attention" already lists the
--   exceptions; most of its queries read through row-level security, so a
--   location-limited administrator sees only their locations. Three read
--   through SECURITY DEFINER functions that answered only the whole-school
--   office (registers left incomplete, trials to decide): they now answer a
--   limited administrator too, for the classes at their locations. The
--   overdue accounts item is plain SQL in lib/repos/dashboard.ts.
--
-- SW-012 · Family action centre. app.my_actions(): one list of what a
--   guardian has to do, across all their children, each naming the child and
--   the activity, with where it is done. It clears itself: every row is
--   derived from the live records (an invoice paid, a consent answered, an
--   invitation replied to), nothing is stored. A guardian sees only invoices
--   addressed to them or to the whole family (split billing, 0052/0060), and
--   nothing in an area the office has closed to them (guardian_access).
--
-- SW-015 · Retention signals. Transparent rules, no predictions:
--     · attendance: came to at least 75% of a class earlier in its term and
--       missed 2 or more of the last 3; or missed the last 3 in a row (the
--       old Today "lapsed" rule, now with its reason in words);
--     · not re-enrolled: no answer near the re-enrolment reply date, said no,
--       or the place was released; or, with no round, nothing booked for a
--       term that starts within four weeks;
--     · the family has an invoice past its due date.
--   The office records a follow-up (called, emailed, not needed) with who and
--   when; a signal with a follow-up since it began is no longer open.
--
-- SW-025 · Trial follow-up. A trial attended and not converted reminds the
--   office after the school's chosen number of days (default 3), once, and
--   stays on Today until the child joins or the enquiry is closed.
-- ============================================================================

-- ── Who the office is, for one school ─────────────────────────────────────
-- null: the whole school (owner, all-location administrator). An array: the
-- classes a location-limited administrator covers. Empty: not the office.
create or replace function app.office_class_scope(p_studio uuid) returns uuid[]
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select case when app.is_admin(p_studio) then null
              when app.is_scoped_admin(p_studio) then
                coalesce(array(select c from app.admin_scope_class_ids() c), '{}'::uuid[])
              else '{}'::uuid[] end
$$;
revoke all on function app.office_class_scope(uuid) from public;
grant execute on function app.office_class_scope(uuid) to authenticated;

-- ════════════════════════════════════════════════════════════════════════════
-- SW-011 · Today for a location-limited administrator
-- ════════════════════════════════════════════════════════════════════════════
create or replace function app.overdue_registers(p_studio uuid)
  returns table (session_id uuid, class_name text, starts_at timestamptz, teacher_name text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with sc as (select app.office_class_scope(p_studio) s)
  select i.session_id, i.class_name, i.starts_at, i.teacher_name
    from app.incomplete_registers(p_studio) i
    join class_session cs on cs.id = i.session_id
    cross join sc
   where i.escalated_at is not null and (sc.s is null or cs.class_id = any(sc.s))
   order by i.starts_at;
$$;

create or replace function app.trials_to_decide(p_studio uuid)
  returns table (trial_id uuid, child text, class_name text, recommendation text, written_by_name text, updated_at timestamptz)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with sc as (select app.office_class_scope(p_studio) s)
  select tr.id, coalesce(s.preferred_name, s.first_name) || ' ' || s.last_name, c.name, f.recommendation, f.written_by_name, f.updated_at
    from trial_feedback f
    join trial tr on tr.id = f.trial_id and tr.deleted_at is null and tr.status in ('booked', 'attended')
    join class c on c.id = tr.class_id
    left join student s on s.id = tr.student_id
    cross join sc
   where f.studio_id = p_studio and (sc.s is null or tr.class_id = any(sc.s))
   order by f.updated_at desc;
$$;

-- ════════════════════════════════════════════════════════════════════════════
-- SW-025 · Trial follow-up
-- ════════════════════════════════════════════════════════════════════════════
alter table studio add column if not exists trial_follow_up_days smallint not null default 3
  check (trial_follow_up_days between 1 and 30);
alter table trial add column if not exists follow_up_reminded_at timestamptz;

-- Trials attended, not converted, whose follow-up day has come. Looks back
-- 60 days so turning this on does not bring up last year.
create or replace function app.trials_due_follow_up(p_studio uuid, p_now timestamptz default now())
  returns table (trial_id uuid, enquiry_id uuid, child text, class_name text, attended_on date, days int,
                 recommendation text, reminded_at timestamptz, class_id uuid)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select tr.id, tr.enquiry_id,
         coalesce(coalesce(s.preferred_name, s.first_name) || ' ' || s.last_name, eq.child_name, eq.contact_name),
         c.name, (coalesce(tr.attended_at, cs.starts_at, tr.updated_at) at time zone st.timezone)::date,
         ((p_now at time zone st.timezone)::date - (coalesce(tr.attended_at, cs.starts_at, tr.updated_at) at time zone st.timezone)::date)::int,
         f.recommendation, tr.follow_up_reminded_at, tr.class_id
    from trial tr
    join studio st on st.id = tr.studio_id
    join class c on c.id = tr.class_id
    left join class_session cs on cs.id = tr.session_id
    left join student s on s.id = tr.student_id
    left join enquiry eq on eq.id = tr.enquiry_id
    left join trial_feedback f on f.trial_id = tr.id
   where tr.studio_id = p_studio and tr.deleted_at is null and tr.status = 'attended'
     and coalesce(tr.attended_at, cs.starts_at, tr.updated_at) <= p_now - make_interval(days => st.trial_follow_up_days)
     and coalesce(tr.attended_at, cs.starts_at, tr.updated_at) > p_now - interval '60 days'
     and (eq.id is null or (eq.deleted_at is null and eq.stage not in ('enrolled', 'closed_lost')))
     and not exists (select 1 from enrolment e where e.student_id = tr.student_id and e.class_id = tr.class_id
                      and e.status = 'active' and e.deleted_at is null)
   order by 5;
$$;
revoke all on function app.trials_due_follow_up(uuid, timestamptz) from public, authenticated, anon;

-- What Today shows: for the office, at their locations.
create or replace function app.trials_to_follow_up(p_studio uuid)
  returns table (trial_id uuid, enquiry_id uuid, child text, class_name text, attended_on date, days int,
                 recommendation text, reminded_at timestamptz)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with sc as (select app.office_class_scope(p_studio) s)
  select t.trial_id, t.enquiry_id, t.child, t.class_name, t.attended_on, t.days, t.recommendation, t.reminded_at
    from app.trials_due_follow_up(p_studio) t cross join sc
   where sc.s is null or t.class_id = any(sc.s);
$$;
revoke all on function app.trials_to_follow_up(uuid) from public;
grant execute on function app.trials_to_follow_up(uuid) to authenticated;

-- Once per trial: tell the office it is time to follow up.
create or replace function app.trial_follow_up_reminders(p_studio uuid, p_now timestamptz default now()) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r record; n int := 0;
begin
  for r in select * from app.trials_due_follow_up(p_studio, p_now) where reminded_at is null loop
    perform app.notify_admins(p_studio, 'trial_follow_up',
      'Follow up: ' || r.child || ', ' || r.class_name,
      'Came to a trial ' || r.days || ' day' || case when r.days = 1 then '' else 's' end || ' ago and has not joined yet.'
        || case r.recommendation when 'ready' then ' The teacher says ready to join.'
                                 when 'other_class' then ' The teacher suggests another class.'
                                 when 'not_ready' then ' The teacher says not ready yet.' else '' end,
      '/enrolment' || coalesce('?enquiry=' || r.enquiry_id, ''));
    update trial set follow_up_reminded_at = p_now where id = r.trial_id;
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function app.trial_follow_up_reminders(uuid, timestamptz) from public, authenticated, anon;
grant execute on function app.trial_follow_up_reminders(uuid, timestamptz) to service_role;

create or replace function app.set_trial_follow_up_days(p_studio uuid, p_days int) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  perform app.require_admin(p_studio);
  if p_days is null or p_days not between 1 and 30 then
    raise exception 'INVALID: choose between 1 and 30 days' using errcode = 'check_violation';
  end if;
  update studio set trial_follow_up_days = p_days where id = p_studio;
end $$;
revoke all on function app.set_trial_follow_up_days(uuid, int) from public;
grant execute on function app.set_trial_follow_up_days(uuid, int) to authenticated;

-- ════════════════════════════════════════════════════════════════════════════
-- SW-015 · Retention signals and follow-ups
-- ════════════════════════════════════════════════════════════════════════════
create table if not exists retention_follow_up (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  student_id   uuid not null references student(id) on delete cascade,
  family_id    uuid not null references family(id) on delete cascade,
  signal       text not null check (signal in ('attendance', 'not_reenrolled', 'overdue')),
  outcome      text not null check (outcome in ('called', 'emailed', 'not_needed')),
  note         text check (note is null or length(note) <= 300),
  recorded_by  uuid references user_account(id) on delete set null,
  recorded_by_name text,
  recorded_at  timestamptz not null default now()
);
create index if not exists retention_follow_up_student on retention_follow_up (student_id, signal, recorded_at desc);
create index if not exists retention_follow_up_family on retention_follow_up (family_id, signal, recorded_at desc);
-- Read and written only through the functions below.
alter table retention_follow_up enable row level security;
alter table retention_follow_up force row level security;
grant all on retention_follow_up to service_role;

create or replace function app.retention_signals(p_studio uuid)
  returns table (student_id uuid, student text, family_id uuid, family text, class_id uuid, class_name text,
                 signal text, reason text, since date, open boolean,
                 follow_up text, follow_up_note text, follow_up_by text, follow_up_at timestamptz)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare sc uuid[] := app.office_class_scope(p_studio); tz text;
begin
  if sc is not null and cardinality(sc) = 0 then return; end if;
  select timezone into tz from studio where id = p_studio;
  return query
  with active as (
    -- Children in a class now, at the caller's locations.
    select distinct e.student_id sid from enrolment e join class c on c.id = e.class_id and c.deleted_at is null
     where e.studio_id = p_studio and e.status = 'active' and e.deleted_at is null
       and (sc is null or e.class_id = any(sc))
  ),
  marks as (
    select ar.student_id sid, cs.class_id cid, cs.starts_at, ar.status,
           ar.status in ('present', 'late') came,
           row_number() over (partition by ar.student_id, cs.class_id order by cs.starts_at desc) rn
      from attendance_record ar
      join class_session cs on cs.id = ar.session_id and cs.deleted_at is null and cs.status <> 'cancelled'
      join enrolment e on e.class_id = cs.class_id and e.student_id = ar.student_id and e.status = 'active' and e.deleted_at is null
     where ar.studio_id = p_studio and ar.deleted_at is null and ar.status <> 'trial'
       and cs.starts_at < now() and cs.starts_at > now() - interval '6 months'
       and (sc is null or cs.class_id = any(sc))
  ),
  agg as (
    select m.sid, m.cid,
           count(*) filter (where m.rn <= 3)::int n3,
           count(*) filter (where m.rn <= 3 and not m.came)::int miss3,
           count(*) filter (where m.rn <= 4)::int n4,
           count(*) filter (where m.rn <= 4 and not m.came)::int miss4,
           count(*) filter (where m.rn <= 4 and m.status = 'excused')::int excused4,
           count(*) filter (where m.rn > 3)::int n_before,
           count(*) filter (where m.rn > 3 and m.came)::int came_before,
           (min(m.starts_at) filter (where m.rn <= 3 and not m.came) at time zone tz)::date first_miss
      from marks m group by m.sid, m.cid
  ),
  att as (
    select a.sid, a.cid, c.name cname,
           case when a.miss3 = 3 and a.n4 = 4 and a.miss4 = 4 then 'Missed the last 4 ' || c.name || ' classes in a row'
                when a.miss3 = 3 then 'Missed the last 3 ' || c.name || ' classes in a row'
                when a.n4 = 4 and a.miss4 > a.miss3 then 'Missed ' || a.miss4 || ' of the last 4 ' || c.name || ' classes'
                else 'Missed ' || a.miss3 || ' of the last 3 ' || c.name || ' classes' end
           || case when a.n_before >= 2 and a.miss3 < 3 then ', after coming to ' || round(100.0 * a.came_before / a.n_before) || '% before' else '' end
           || case when a.excused4 > 0 then ' (' || a.excused4 || ' reported in advance)' else '' end reason,
           a.first_miss
      from agg a join class c on c.id = a.cid
     where a.n3 = 3 and (a.miss3 = 3 or (a.miss3 >= 2 and a.n_before >= 2 and a.came_before * 4 >= a.n_before * 3))
  ),
  reen as (
    select distinct on (o.student_id) o.student_id sid, o.from_class_id cid, fc.name cname,
           case o.status
             when 'proposed' then 'Has not answered re-enrolment for ' || t.name || ' (reply by ' || to_char(r.respond_by, 'FMDD FMMon') || ')'
             when 'declined' then 'Said no to ' || t.name || ' in re-enrolment'
             else 'Did not reply to re-enrolment for ' || t.name || ', so the place was released' end reason,
           coalesce(r.opened_at, r.created_at)::date since_d
      from reenrolment_offer o
      join reenrolment_round r on r.id = o.round_id and r.status in ('open', 'closed') and r.studio_id = p_studio
      join term t on t.id = r.to_term_id
      left join class fc on fc.id = o.from_class_id
     where o.status in ('proposed', 'declined', 'released')
       and (o.status <> 'proposed' or current_date >= r.respond_by - 7)
       and o.student_id in (select active.sid from active)
       and (sc is null or o.from_class_id = any(sc))
     order by o.student_id, r.created_at desc
  ),
  nxt as (
    select t.* from term t where t.studio_id = p_studio and t.deleted_at is null
       and t.starts_on > current_date and t.starts_on <= current_date + 28
       and exists (select 1 from class c where c.term_id = t.id and c.deleted_at is null)
       and not exists (select 1 from reenrolment_round r where r.to_term_id = t.id and r.status in ('draft', 'open', 'closed', 'published'))
     order by t.starts_on limit 1
  ),
  unbooked as (
    select a.sid, null::uuid cid, null::text cname,
           'Not booked into any class for ' || n.name || ' yet (starts ' || to_char(n.starts_on, 'FMDD FMMon') || ')' reason,
           (n.starts_on - 28) since_d
      from active a cross join nxt n
     where not exists (select 1 from enrolment e join class c on c.id = e.class_id and c.term_id = n.id
                        where e.student_id = a.sid and e.status = 'active' and e.deleted_at is null)
       and a.sid not in (select reen.sid from reen)
  ),
  owed as (
    select i.family_id fid, sum(i.total_minor - i.paid_minor)::bigint amt, min(i.due_on) first_due
      from invoice i
     where i.studio_id = p_studio and i.deleted_at is null and i.status in ('issued', 'part_paid')
       and i.due_on < current_date and i.total_minor > i.paid_minor
     group by i.family_id
  ),
  sig as (
    select att.sid, att.cid, att.cname, 'attendance'::text sg, att.reason, att.first_miss since_d from att
    union all select reen.sid, reen.cid, reen.cname, 'not_reenrolled', reen.reason, reen.since_d from reen
    union all select unbooked.sid, unbooked.cid, unbooked.cname, 'not_reenrolled', unbooked.reason, unbooked.since_d from unbooked
    union all
    select s.id, null, null, 'overdue', 'The family has ' || app.gbp(o.amt) || ' overdue, since ' || to_char(o.first_due, 'FMDD FMMon'), o.first_due
      from owed o join student s on s.family_id = o.fid and s.deleted_at is null
     where s.id in (select active.sid from active)
  )
  select s.id, coalesce(s.preferred_name, s.first_name) || ' ' || s.last_name, f.id, f.name, sig.cid, sig.cname,
         sig.sg, sig.reason, sig.since_d, fu.id is null,
         fu.outcome, fu.note, fu.recorded_by_name, fu.recorded_at
    from sig
    join student s on s.id = sig.sid and s.deleted_at is null
    join family f on f.id = s.family_id
    left join lateral (
      select x.* from retention_follow_up x
       where x.signal = sig.sg and x.recorded_at >= sig.since_d
         and (case when sig.sg = 'overdue' then x.family_id = f.id else x.student_id = s.id end)
       order by x.recorded_at desc limit 1) fu on true
   order by fu.id is not null, sig.since_d desc nulls last, 2;
end $$;
revoke all on function app.retention_signals(uuid) from public;
grant execute on function app.retention_signals(uuid) to authenticated;

create or replace function app.record_retention_follow_up(p_student uuid, p_signal text, p_outcome text, p_note text default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; sc uuid[]; id_ uuid; who text;
begin
  select * into s from student where id = p_student and deleted_at is null;
  if s.id is null then raise exception 'FORBIDDEN: not the office for this child' using errcode = 'insufficient_privilege'; end if;
  sc := app.office_class_scope(s.studio_id);
  if not app.studio_writable(s.studio_id) or app.is_support_viewer(s.studio_id)
     or (sc is not null and not exists (select 1 from enrolment e where e.student_id = s.id and e.class_id = any(sc)
                                          and e.status = 'active' and e.deleted_at is null)) then
    raise exception 'FORBIDDEN: not the office for this child' using errcode = 'insufficient_privilege';
  end if;
  if p_signal is null or p_signal not in ('attendance', 'not_reenrolled', 'overdue') then
    raise exception 'INVALID: unknown signal' using errcode = 'check_violation';
  end if;
  if p_outcome is null or p_outcome not in ('called', 'emailed', 'not_needed') then
    raise exception 'INVALID: say what was done' using errcode = 'check_violation';
  end if;
  select full_name into who from user_account where id = auth.uid();
  insert into retention_follow_up (studio_id, student_id, family_id, signal, outcome, note, recorded_by, recorded_by_name)
  values (s.studio_id, s.id, s.family_id, p_signal, p_outcome, nullif(btrim(p_note), ''), auth.uid(), who)
  returning id into id_;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (s.studio_id, auth.uid(), 'create', 'student', s.id,
          format('Retention follow-up for %s %s: %s (%s)', s.first_name, s.last_name, replace(p_outcome, '_', ' '), replace(p_signal, '_', ' ')));
  return id_;
end $$;
revoke all on function app.record_retention_follow_up(uuid, text, text, text) from public;
grant execute on function app.record_retention_follow_up(uuid, text, text, text) to authenticated;

-- ════════════════════════════════════════════════════════════════════════════
-- SW-012 · The family's To do
-- ════════════════════════════════════════════════════════════════════════════
-- For one user (the weekly summary uses it without a session); app.my_actions
-- is the caller's.
create or replace function app.family_actions_for(p_user uuid)
  returns table (key text, kind text, student_id uuid, child text, activity text, title text, detail text,
                 due_on date, amount_minor bigint, href text, urgent boolean)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with g as (
    -- This user's guardian records, and what the office lets each one see.
    select gd.id gid, gd.family_id fid, gd.studio_id sid, coalesce(a.see_payments, true) pay,
           coalesce(a.see_schedule, true) sched, coalesce(a.see_medical, true) med
      from guardian gd left join guardian_access a on a.guardian_id = gd.id
     where gd.user_id = p_user and gd.deleted_at is null and app.studio_writable(gd.studio_id)
       and (p_user is distinct from auth.uid() or app.in_scope(gd.studio_id))
  ),
  kids as (
    select s.id, s.family_id, coalesce(s.preferred_name, s.first_name) nm, s.studio_id, s.is_adult, g.sched, g.med
      from student s join g on g.fid = s.family_id where s.deleted_at is null
  ),
  inv as (
    -- Invoices to the whole family or to this guardian (split billing).
    select i.*, g.gid from invoice i join g on g.fid = i.family_id and g.pay
     where i.deleted_at is null and i.status in ('issued', 'part_paid') and i.total_minor > i.paid_minor
       and (i.billed_guardian_id is null or i.billed_guardian_id = g.gid)
  ),
  inv_lines as (
    select i.id, i.number, i.due_on, (i.total_minor - i.paid_minor)::bigint owed,
           (select string_agg(distinct k.nm, ' and ') from invoice_item ii join kids k on k.id = ii.student_id
             where ii.invoice_id = i.id and ii.deleted_at is null) children,
           (select min(ii.student_id::text)::uuid from invoice_item ii where ii.invoice_id = i.id and ii.deleted_at is null
             having count(distinct ii.student_id) = 1) one_child,
           (select string_agg(x.what, '; ' order by x.what) from (
              select distinct case when ii.kind = 'exam_fee' and ii.description !~* 'exam' then 'Exam fee: '
                                   when ii.kind = 'costume' and ii.description !~* 'costume' then 'Costume: '
                                   when ii.kind = 'show_fee' and ii.description !~* 'show' then 'Show fee: '
                                   else '' end || ii.description what
                from invoice_item ii where ii.invoice_id = i.id and ii.deleted_at is null) x) what,
           (select bool_and(ii.kind = 'exam_fee') from invoice_item ii where ii.invoice_id = i.id and ii.deleted_at is null) exam
      from inv i
  )
  select 'pay-' || l.id, case when l.exam then 'exam_fee' else 'payment' end, l.one_child, l.children,
         coalesce(l.what, 'Invoice ' || l.number),
         'Pay ' || app.gbp(l.owed) || coalesce(' for ' || l.what, ''),
         l.number || case when l.due_on < current_date then ' · overdue since ' || to_char(l.due_on, 'FMDD FMMon')
                          when l.due_on is not null then ' · due ' || to_char(l.due_on, 'FMDD FMMon') else '' end,
         l.due_on, l.owed, '/family/payments', coalesce(l.due_on < current_date, false)
    from inv_lines l
  union all
  -- Consent nobody in the family has answered yet.
  select 'consent-' || k.id, 'consent', k.id, k.nm, string_agg(lower(coalesce(cl.label, (app.default_consent_label(x.kind)).label)), ', ' order by x.ord),
         'Answer ' || string_agg(lower(coalesce(cl.label, (app.default_consent_label(x.kind)).label)), ', ' order by x.ord)
           || ' consent',
         'Say yes or no, so teachers know before photos or filming', null, null,
         '/family/children#child-' || k.id, false
    from kids k
    cross join lateral unnest(app.consent_kinds()) with ordinality x(kind, ord)
    left join consent_label cl on cl.studio_id = k.studio_id and cl.kind = x.kind
   where not k.is_adult and (select e.granted from app.consent_effective(k.id, x.kind) e) is null
   group by k.id, k.nm
  union all
  -- Event and exam invitations to answer.
  select 'invite-' || p.id, 'invitation', k.id, k.nm, e.title,
         'Reply to the invitation: ' || e.title,
         to_char(e.starts_at at time zone st.timezone, 'FMDy FMDD FMMon')
           || coalesce(' · reply by ' || to_char(e.entries_close_on, 'FMDD FMMon'), ''),
         coalesce(e.entries_close_on, (e.starts_at at time zone st.timezone)::date), null,
         '/family/events', coalesce(e.entries_close_on <= current_date + 2, false)
    from kids k join event_participant p on p.student_id = k.id and p.status = 'invited' and p.deleted_at is null
    join studio_event e on e.id = p.event_id and e.deleted_at is null and e.status = 'published' and e.starts_at >= now()
    join studio st on st.id = e.studio_id
   where k.sched
  union all
  -- Costume sizes still to give.
  select 'costume-' || ci.id || '-' || k.id, 'costume', k.id, k.nm, e.title,
         'Choose a costume size: ' || ci.name,
         e.title || ' · ' || to_char(e.starts_at at time zone st.timezone, 'FMDy FMDD FMMon'),
         (e.starts_at at time zone st.timezone)::date, null, '/family/events', false
    from kids k join costume_order co on co.student_id = k.id and co.size is null and co.status = 'needed'
    join costume_item ci on ci.id = co.item_id and ci.deleted_at is null
    join studio_event e on e.id = ci.event_id and e.deleted_at is null and e.starts_at >= now()
    join studio st on st.id = e.studio_id
   where k.sched
  union all
  -- Next term's class to confirm (re-enrolment, 0066).
  select 'reenrol-' || o.id, 'reenrolment', k.id, k.nm, coalesce(c.name, fc.name),
         'Confirm ' || t.name || ': ' || coalesce(c.name, 'choose a class'),
         'Reply by ' || to_char(r.respond_by, 'FMDy FMDD FMMon'), r.respond_by, null,
         '/family#reenrol-h', r.respond_by <= current_date + 2
    from kids k join reenrolment_offer o on o.student_id = k.id and o.status = 'proposed'
    join reenrolment_round r on r.id = o.round_id and r.status = 'open'
    join term t on t.id = r.to_term_id
    left join class c on c.id = o.class_id
    left join class fc on fc.id = o.from_class_id
   where k.sched
  union all
  -- Make-up classes to book (0048).
  select 'makeup-' || mo.id, 'makeup', k.id, k.nm, c.name,
         'Book a make-up class for ' || c.name,
         'For ' || to_char(cs.starts_at at time zone st.timezone, 'FMDy FMDD FMMon')
           || case when mo.reason = 'cancelled' then ' (cancelled)' else ' (absence)' end
           || ' · book by ' || to_char(mo.expires_on, 'FMDD FMMon'),
         mo.expires_on, null, '/family#makeup-h', mo.expires_on <= current_date + 2
    from kids k join makeup_offer mo on mo.student_id = k.id and mo.status = 'open' and mo.expires_on >= current_date
    join class_session cs on cs.id = mo.from_session_id
    join class c on c.id = cs.class_id
    join studio st on st.id = c.studio_id
   where k.sched
  union all
  -- Emergency contact missing.
  select 'contact-' || k.id, 'form', k.id, k.nm, 'Emergency contact',
         'Add an emergency contact',
         'The studio needs someone to call if you cannot be reached', null, null,
         '/family/children#child-' || k.id, true
    from kids k
   where k.med and not exists (select 1 from emergency_contact ec where ec.student_id = k.id and ec.deleted_at is null)
     and exists (select 1 from enrolment e where e.student_id = k.id and e.status = 'active' and e.deleted_at is null)
  union all
  -- Medical details not checked for a year.
  select 'medical-' || k.id, 'form', k.id, k.nm, 'Medical details',
         'Check medical details',
         'Last checked ' || to_char(m.updated_at, 'FMDD FMMon YYYY') || '. Allergies, conditions and medication still right?',
         null, null, '/family/children#child-' || k.id, false
    from kids k join medical_record m on m.student_id = k.id and m.deleted_at is null
   where k.med and m.updated_at < now() - interval '12 months'
     and exists (select 1 from enrolment e where e.student_id = k.id and e.status = 'active' and e.deleted_at is null)
$$;
revoke all on function app.family_actions_for(uuid) from public, authenticated, anon;

create or replace function app.my_actions()
  returns table (key text, kind text, student_id uuid, child text, activity text, title text, detail text,
                 due_on date, amount_minor bigint, href text, urgent boolean)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select a.* from app.family_actions_for(auth.uid()) a where auth.uid() is not null
   order by a.urgent desc, a.due_on nulls last, a.child, a.title
$$;
revoke all on function app.my_actions() from public;
grant execute on function app.my_actions() to authenticated;
