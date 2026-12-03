-- Swayvo database, part 4 of 6: 0052_money_fixes.sql – 0061_office_round4.sql
-- Run the parts in order. Each runs as one transaction: if anything fails, nothing in this part is kept.

begin;

-- ── 0052_money_fixes.sql ──────────────────────────────────────────────────
-- ============================================================================
-- 0052 · Money follow-ons from the panel review (UR-52, UR-56, UR-17)
-- ----------------------------------------------------------------------------
-- 1. Moving a child to another class has an effective date (UR-52). Today by
--    default; a future date plans the move; a past date (the office only,
--    back to the start of the current term) records one that already
--    happened. Registers before the date keep the child in the old class,
--    from the date in the new one. Billing runs bill each class up to or from
--    the date, and app.move_preview gives the office a pro-rata note.
-- 2. Credit for reported absences (UR-56). A school setting, off by default:
--    when a family reports an absence in advance, the child's enrolled class
--    is credited on account (its per-session value, or a fixed amount), once
--    per child per session, and taken back if the report is withdrawn before
--    the class. A school offers make-ups for absences or credit, not both.
-- 3. Split billing between guardians (UR-17). Per family, the office chooses:
--    the whole family as today; one guardian; a percentage split between two;
--    or each child to a guardian. Billing runs raise one invoice per paying
--    guardian. A guardian sees only invoices addressed to them (or to the
--    family); the office sees all. The run guard counts each guardian's share
--    separately, so a split is never mistaken for billing a family twice.
-- ============================================================================

-- ── 1. Moves with an effective date (UR-52) ────────────────────────────────
-- moved_from: on the new place, the place it came from. moved_to: on the old
-- place, where the child went. A planned move leaves the old place active
-- with ended_on set to the move date until the date arrives.
alter table enrolment add column moved_from uuid references enrolment(id) on delete set null;
alter table enrolment add column moved_to   uuid references enrolment(id) on delete set null;
create index enrolment_moving on enrolment (ended_on) where moved_to is not null and status = 'active';

-- Is this place in the class on this day? Places that never moved keep the
-- old meaning (active = in the class), so nothing else changes for them.
create or replace function app.enrolment_on(p_status enrolment_status, p_started date, p_ended date,
                                            p_from uuid, p_to uuid, p_day date) returns boolean
  language sql immutable as $$
  select case
    when p_status = 'active' then (p_from is null or p_started <= p_day)
                              and (p_to is null or p_ended is null or p_day < p_ended)
    when p_status = 'left' then p_to is not null and p_ended is not null and p_day < p_ended
                            and (p_from is null or p_started <= p_day)
    else false end
$$;
grant execute on function app.enrolment_on(enrolment_status, date, date, uuid, uuid, date) to authenticated, service_role;

-- Teachers keep seeing a child who moved out recently, so the old class's
-- registers before the move still show them.
create or replace function app.teacher_student_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select e.student_id from enrolment e
   where e.class_id in (select app.teacher_class_ids()) and e.deleted_at is null
     and (e.status = 'active' or (e.status = 'left' and e.moved_to is not null and e.ended_on > current_date - 60))
  union
  select t.student_id from trial t
   where t.class_id in (select app.teacher_class_ids()) and t.student_id is not null and t.deleted_at is null
     and t.status in ('booked', 'attended')
  union
  select d.student_id from drop_in_booking d join class_session cs on cs.id = d.session_id
   where cs.class_id in (select app.teacher_class_ids()) and d.status = 'booked'
     and cs.starts_at > now() - interval '30 days'
$$;

-- Planned moves whose day has come: the old place ends and its waiting list
-- is offered the place. Run by the scheduled tick, and before any new move.
create or replace function app.complete_class_moves(p_studio uuid default null) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r record; n int := 0;
begin
  for r in select e.id, e.studio_id, e.class_id, (select c.name from enrolment x join class c on c.id = x.class_id where x.id = e.moved_to) to_name
             from enrolment e
            where e.status = 'active' and e.deleted_at is null and e.moved_to is not null
              and e.ended_on <= current_date and (p_studio is null or e.studio_id = p_studio)
            for update of e
  loop
    update enrolment set status = 'left', note = 'Moved to ' || coalesce(r.to_name, 'another class'), updated_at = now()
     where id = r.id;
    insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
    values (r.studio_id, auth.uid(), 'move', 'enrolment', r.id, 'planned move to ' || coalesce(r.to_name, 'another class') || ' took effect');
    perform app.offer_next_place(r.class_id);
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function app.complete_class_moves(uuid) from public, authenticated, anon;
grant execute on function app.complete_class_moves(uuid) to service_role;

-- The move itself. p_on: the first day in the new class (default today).
drop function if exists app.transfer_enrolment(uuid, uuid, text);
create function app.transfer_enrolment(p_enrolment uuid, p_to_class uuid, p_note text default null, p_on date default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare e enrolment; to_name text; from_name text; new_id uuid; d date := coalesce(p_on, current_date); t0 date;
begin
  select * into e from enrolment where id = p_enrolment and status = 'active' and deleted_at is null;
  if e.id is null then raise exception 'NOT_FOUND: an active place' using errcode = 'no_data_found'; end if;
  if not app.is_admin(e.studio_id) then raise exception 'FORBIDDEN: only the office can move a student' using errcode = 'insufficient_privilege'; end if;
  perform app.complete_class_moves(e.studio_id);
  select * into e from enrolment where id = p_enrolment for update;
  if e.status <> 'active' then raise exception 'NOT_FOUND: an active place' using errcode = 'no_data_found'; end if;
  if e.moved_to is not null then
    raise exception 'INVALID: a move is already planned for %. Cancel it first.', to_char(e.ended_on, 'FMDD Mon YYYY')
      using errcode = 'check_violation';
  end if;
  if p_to_class = e.class_id then raise exception 'INVALID: that is the same class' using errcode = 'check_violation'; end if;
  select name into to_name from class where id = p_to_class and studio_id = e.studio_id and deleted_at is null;
  if to_name is null then raise exception 'INVALID: choose a class at this school' using errcode = 'check_violation'; end if;
  select name into from_name from class where id = e.class_id;
  if d > current_date + 366 then
    raise exception 'INVALID: choose a date within the next year' using errcode = 'check_violation';
  end if;
  if d < current_date then
    t0 := app.current_term_start(e.studio_id);
    if t0 is null or d < t0 then
      raise exception 'INVALID: a move can be dated back only to the start of this term%',
        coalesce(' (' || to_char(t0, 'FMDD Mon') || ')', '') using errcode = 'check_violation';
    end if;
    if d < e.started_on then
      raise exception 'INVALID: they only joined % on %', from_name, to_char(e.started_on, 'FMDD Mon')
        using errcode = 'check_violation';
    end if;
  end if;

  -- Join first: if the new class is full, nothing changes.
  insert into enrolment (studio_id, class_id, student_id, status, started_on, created_by, note, price_minor, moved_from)
  values (e.studio_id, p_to_class, e.student_id, 'active', d, auth.uid(),
          coalesce(nullif(btrim(p_note), ''), 'Moved from ' || from_name), null, e.id)
  returning id into new_id;

  if d <= current_date then
    update enrolment set status = 'left', ended_on = d, moved_to = new_id, note = 'Moved to ' || to_name, updated_at = now()
     where id = e.id;
    insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
    values (e.studio_id, auth.uid(), 'move', 'enrolment', e.id,
            'moved to ' || to_name || case when d < current_date then ' from ' || to_char(d, 'FMDD Mon') || ' (back-dated)' else '' end);
    perform app.offer_next_place(e.class_id);
  else
    update enrolment set ended_on = d, moved_to = new_id, updated_at = now() where id = e.id;
    insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
    values (e.studio_id, auth.uid(), 'move', 'enrolment', e.id, 'move to ' || to_name || ' planned for ' || to_char(d, 'FMDD Mon YYYY'));
  end if;
  return new_id;
end $$;
revoke all on function app.transfer_enrolment(uuid, uuid, text, date) from public;
grant execute on function app.transfer_enrolment(uuid, uuid, text, date) to authenticated;

-- Calling off a planned move (either place may be named).
create or replace function app.cancel_class_move(p_enrolment uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare old_ enrolment;
begin
  select * into old_ from enrolment
   where (id = p_enrolment or moved_to = p_enrolment) and moved_to is not null and status = 'active' and deleted_at is null
   limit 1 for update;
  if old_.id is null then raise exception 'NOT_FOUND: a planned move' using errcode = 'no_data_found'; end if;
  if not app.is_admin(old_.studio_id) then raise exception 'FORBIDDEN: only the office can change a move' using errcode = 'insufficient_privilege'; end if;
  if old_.ended_on <= current_date then
    raise exception 'INVALID: that move has already happened' using errcode = 'check_violation';
  end if;
  update enrolment set status = 'cancelled', updated_at = now(), note = concat_ws(' · ', note, 'Planned move called off')
   where id = old_.moved_to;
  update enrolment set ended_on = null, moved_to = null, updated_at = now() where id = old_.id;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (old_.studio_id, auth.uid(), 'move', 'enrolment', old_.id, 'planned move called off');
  perform app.offer_next_place((select class_id from enrolment where id = old_.moved_to));
end $$;
revoke all on function app.cancel_class_move(uuid) from public;
grant execute on function app.cancel_class_move(uuid) to authenticated;

-- What a move on a given day means for the bill, before it is made: classes
-- left in each class's term after the date, what is already invoiced for the
-- old class, and what the next billing run would charge for the new one.
create or replace function app.move_preview(p_enrolment uuid, p_to_class uuid, p_on date default null)
  returns table (on_day date, earliest date, from_left int, from_total int, from_price_minor int,
                 from_invoiced_minor bigint, from_unused_minor bigint, to_left int, to_total int,
                 to_price_minor int, to_charge_minor bigint, from_pricing text, to_pricing text, note text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare e enrolment; fc class; tc class; d date := coalesce(p_on, current_date);
        fl int; ft int; fp int; finv bigint; fun bigint; tl int; tt int; tch bigint; t0 date; msg text;
begin
  select * into e from enrolment where id = p_enrolment and deleted_at is null;
  if e.id is null or not app.is_admin(e.studio_id) then
    raise exception 'FORBIDDEN: only the office can move a student' using errcode = 'insufficient_privilege';
  end if;
  select * into fc from class where id = e.class_id;
  select * into tc from class where id = p_to_class and studio_id = e.studio_id;
  t0 := greatest(coalesce(app.current_term_start(e.studio_id), current_date), e.started_on);
  fp := coalesce(e.price_minor, fc.price_minor, 0);
  select count(*) filter (where cs.starts_at::date >= d), count(*) into fl, ft
    from class_session cs where cs.class_id = fc.id and cs.deleted_at is null and cs.status <> 'cancelled';
  select coalesce(sum(ii.total_minor), 0) into finv
    from invoice_item ii join invoice i on i.id = ii.invoice_id
   where ii.student_id = e.student_id and ii.class_id = fc.id and ii.deleted_at is null
     and i.deleted_at is null and i.status not in ('void', 'draft') and i.term_id is not distinct from fc.term_id;
  fun := case when fc.pricing = 'term' and ft > 0 and finv > 0 then least(finv, round(fp::numeric * fl / ft)::bigint) else 0 end;
  if tc.id is not null then
    select count(*) filter (where cs.starts_at::date >= d), count(*) into tl, tt
      from class_session cs where cs.class_id = tc.id and cs.deleted_at is null and cs.status <> 'cancelled';
    tch := case when tc.pricing = 'term' and tt > 0 then round(coalesce(tc.price_minor, 0)::numeric * tl / tt)::bigint
                when tc.pricing in ('one_off', 'monthly') then coalesce(tc.price_minor, 0) else 0 end;
  end if;
  msg := case when d > current_date then 'Planned for ' || to_char(d, 'FMDy FMDD Mon') || '. Until then they stay in ' || fc.name || '. '
              when d < current_date then 'Back-dated to ' || to_char(d, 'FMDy FMDD Mon') || '. Marks already made in ' || fc.name || ' after that stay as they are. '
              else 'From today. ' end
      || case when fc.pricing = 'term' and ft > 0 then
           fl || ' of ' || ft || ' ' || fc.name || ' classes are on or after the date'
           || case when finv > 0 then '; ' || app.gbp(fun) || ' of the ' || app.gbp(finv) || ' invoiced covers them. Issue a credit note for it if the family should not pay twice. '
                   else '. Nothing is invoiced for it yet, so the next billing run charges only the classes before the date. ' end
         else '' end
      || case when tc.id is null then ''
              when tc.pricing = 'term' and tt > 0 then
                'The next billing run charges ' || tc.name || ' pro rata: ' || tl || ' of ' || tt || ' classes, ' || app.gbp(tch) || '.'
              when tc.pricing = 'monthly' then tc.name || ' is charged monthly from the month of the move.'
              else '' end;
  return query select d, t0, fl, ft, fp, finv, fun, coalesce(tl, 0), coalesce(tt, 0), tc.price_minor,
                      coalesce(tch, 0), fc.pricing::text, tc.pricing::text, btrim(msg);
end $$;
revoke all on function app.move_preview(uuid, uuid, date) from public;
grant execute on function app.move_preview(uuid, uuid, date) to authenticated;

-- The tick finishes planned moves whose day has come (as 0051, plus moves).
create or replace function app.tick() returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s record; auto int := 0; released int := 0; checks int := 0; holds int; digests int;
        due int := 0; offers int := 0; n int; moves int := 0;
begin
  holds := app.expire_held_drop_ins();
  for s in select id from studio where deleted_at is null and app.studio_writable(id) loop
    auto := auto + coalesce(app.run_automations(s.id), 0);
    released := released + app.release_scheduled(s.id);
    checks := checks + app.remind_staff_checks(s.id);
    perform app.award_event_milestones(s.id);
    -- Waiting-list offers past their expiry go to the next family (UR-19).
    begin
      n := app.expire_waitlist_offers(s.id);
      offers := offers + coalesce(n, 0);
    exception when others then null;   -- one school's data must not stop the rest
    end;
    -- Planned class moves whose day has come (UR-52).
    begin
      moves := moves + coalesce(app.complete_class_moves(s.id), 0);
    exception when others then null;
    end;
    due := due + coalesce(app.notify_invoices_due(s.id), 0);
  end loop;
  digests := app.send_digests();
  return jsonb_build_object('automations', auto, 'released', released, 'staff_checks', checks,
                            'holds_lapsed', holds, 'digests', digests, 'invoices_due', due,
                            'offers_expired', offers, 'moves', moves, 'at', now());
end $$;

-- ── 3. Split billing between guardians (UR-17) ─────────────────────────────
-- No row, or mode 'family': invoices go to the family, as today.
-- 'one': every invoice to guardian_a. 'percent': guardian_a pays percent_a,
-- guardian_b the rest. 'per_child': each child to the guardian named in
-- family_billing_child, anyone not named to guardian_a.
-- Both tables carry an id, as every table with a family_id must for merging
-- duplicate families (0044).
create table family_billing (
  id          uuid not null default gen_random_uuid() unique,
  family_id   uuid primary key references family(id) on delete cascade,
  studio_id   uuid not null references studio(id) on delete cascade,
  mode        text not null check (mode in ('family', 'one', 'percent', 'per_child')),
  guardian_a  uuid references guardian(id) on delete set null,
  guardian_b  uuid references guardian(id) on delete set null,
  percent_a   smallint check (percent_a between 1 and 99),
  updated_by  uuid references user_account(id) on delete set null,
  updated_at  timestamptz not null default now()
);
create table family_billing_child (
  id          uuid not null default gen_random_uuid() unique,
  student_id  uuid primary key references student(id) on delete cascade,
  family_id   uuid not null references family(id) on delete cascade,
  studio_id   uuid not null references studio(id) on delete cascade,
  guardian_id uuid not null references guardian(id) on delete cascade
);
-- Merging two families that both have a setting keeps the kept family's.
create or replace function app.family_billing_merge_guard() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.family_id is distinct from old.family_id
     and exists (select 1 from family_billing where family_id = new.family_id) then
    return null;
  end if;
  return new;
end $$;
create trigger family_billing_merge before update of family_id on family_billing
  for each row execute function app.family_billing_merge_guard();

alter table family_billing enable row level security; alter table family_billing force row level security;
alter table family_billing_child enable row level security; alter table family_billing_child force row level security;
create policy family_billing_read on family_billing for select
  using (studio_id in (select app.studio_ids()) and (app.is_admin(studio_id) or family_id in (select app.guardian_family_ids())));
create policy family_billing_child_read on family_billing_child for select
  using (studio_id in (select app.studio_ids()) and (app.is_admin(studio_id) or family_id in (select app.guardian_family_ids())));
grant select on family_billing, family_billing_child to authenticated;
grant all on family_billing, family_billing_child to service_role;

-- Who an invoice is addressed to: null is the whole family.
alter table invoice add column billed_guardian_id uuid references guardian(id) on delete set null;
create index invoice_billed_guardian on invoice (billed_guardian_id) where billed_guardian_id is not null;

-- Who pays a child's fees, and what share. ord 1 takes the rounded share,
-- ord 2 the remainder, so the shares always add up to the whole.
create or replace function app.billing_payers(p_family uuid, p_student uuid)
  returns table (guardian_id uuid, share_pct int, ord int)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with fb as (
    select b.mode, ga.id ga, gb.id gb, b.percent_a,
           (select gc.id from family_billing_child x join guardian gc on gc.id = x.guardian_id and gc.deleted_at is null
             where x.student_id = p_student and gc.family_id = p_family) gchild
      from family_billing b
      left join guardian ga on ga.id = b.guardian_a and ga.deleted_at is null and ga.family_id = b.family_id
      left join guardian gb on gb.id = b.guardian_b and gb.deleted_at is null and gb.family_id = b.family_id
     where b.family_id = p_family)
  select null::uuid, 100, 1
   where not exists (select 1 from fb where fb.mode <> 'family')
  union all select fb.ga, 100, 1 from fb where fb.mode = 'one'
  union all select fb.ga, fb.percent_a, 1 from fb where fb.mode = 'percent' and fb.gb is not null
  union all select fb.gb, 100 - fb.percent_a, 2 from fb where fb.mode = 'percent' and fb.gb is not null
  union all select fb.ga, 100, 1 from fb where fb.mode = 'percent' and fb.gb is null
  union all select coalesce(fb.gchild, fb.ga), 100, 1 from fb where fb.mode = 'per_child'
$$;
revoke all on function app.billing_payers(uuid, uuid) from public, authenticated, anon;

-- Has this payer's share of a child's class for the period been billed? A
-- live invoice to the whole family covers every share; one to a guardian
-- covers that guardian's share (and a family-wide bill when no split is set).
create or replace function app.billing_share_covered(p_student uuid, p_class uuid, p_term uuid, p_pstart date,
                                                     p_monthly boolean, p_payer uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (
    select 1 from invoice_item ii join invoice i on i.id = ii.invoice_id
     where ii.student_id = p_student and ii.class_id = p_class and ii.deleted_at is null
       and i.deleted_at is null and i.status not in ('void', 'refunded') and i.term_id = p_term
       and (not p_monthly or ii.period_start = p_pstart)
       and (i.billed_guardian_id is null or p_payer is null or i.billed_guardian_id = p_payer))
$$;
revoke all on function app.billing_share_covered(uuid, uuid, uuid, date, boolean, uuid) from public, authenticated, anon;

-- As 0045, with two changes: a place that moves during the period is billed
-- up to (or from) the move day; and each line is split between the family's
-- payers, one row per payer whose share is not yet billed.
drop function if exists app.billing_lines(uuid, date, uuid[]);
create function app.billing_lines(p_term uuid, p_month date default null, p_include uuid[] default null)
  returns table (family_id uuid, family_name text, student_id uuid, student_name text,
                 class_id uuid, class_name text, description text, quantity numeric,
                 unit_minor int, discount_minor int, discount_reason text, period_start date,
                 payer_guardian_id uuid, payer_name text, share_pct int)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare sid uuid; t term; m0 date; m1 date; pstart date; skip uuid[];
begin
  select * into t from term where id = p_term and deleted_at is null;
  sid := t.studio_id;
  perform app.require_admin(sid);
  if p_month is not null then
    m0 := greatest(date_trunc('month', p_month)::date, t.starts_on);
    m1 := least((date_trunc('month', p_month) + interval '1 month - 1 day')::date, t.ends_on);
    if m0 > m1 then raise exception 'INVALID: that month is outside the term' using errcode = 'check_violation'; end if;
    pstart := date_trunc('month', p_month)::date;
  else
    m0 := t.starts_on; m1 := t.ends_on; pstart := t.starts_on;
  end if;
  skip := array(select g.family_id from app.billing_period_invoices(p_term, p_month) g
                 where not (g.family_id = any(coalesce(p_include, '{}'::uuid[]))));
  return query
  with places as (
    select e.*, greatest(e.started_on, m0) from_day,
           case when e.moved_to is not null and e.ended_on is not null then least(m1, e.ended_on - 1) else m1 end to_day
      from enrolment e
     where e.deleted_at is null and e.started_on <= m1
       and (e.status = 'active' or (e.status = 'left' and e.moved_to is not null and e.ended_on > m0))
  ),
  base as (
    select f.id fam, f.name fname, s.id stu, s.first_name || ' ' || s.last_name sname,
           c.id cls, c.name cname, c.pricing,
           coalesce(e.price_minor, c.price_minor) price, e.from_day, e.to_day,
           (select count(*) from class_session cs where cs.class_id = c.id and cs.deleted_at is null and cs.status <> 'cancelled'
              and cs.starts_at::date between m0 and m1) total_sessions,
           (select count(*) from class_session cs where cs.class_id = c.id and cs.deleted_at is null and cs.status <> 'cancelled'
              and cs.starts_at::date between e.from_day and e.to_day) left_sessions
      from places e
      join class c on c.id = e.class_id and c.deleted_at is null and c.term_id = t.id
      join student s on s.id = e.student_id and s.deleted_at is null
      join family f on f.id = s.family_id and f.deleted_at is null and not f.is_prospect
     where e.from_day <= e.to_day
       and coalesce(e.price_minor, c.price_minor) > 0
       and (case when p_month is null then c.pricing in ('term', 'one_off') else c.pricing = 'monthly' end)
       -- Already billed for this period by an invoice that does not name the class.
       and not (f.id = any(skip))
       -- Every payer's share already billed (a live invoice line for this child and class).
       and exists (select 1 from app.billing_payers(f.id, s.id) py
                    where not app.billing_share_covered(s.id, c.id, t.id, pstart, p_month is not null, py.guardian_id))
  ),
  priced as (
    select b.*, 1::numeric qty,
      case when b.pricing in ('term', 'monthly') and (b.from_day > m0 or b.to_day < m1) and b.total_sessions > 0
           then round(b.price::numeric * b.left_sessions / b.total_sessions)::int else b.price end unit,
      case when b.pricing = 'one_off' then b.cname || ' — course fee'
           when (b.from_day > m0 or b.to_day < m1) and b.total_sessions > 0
             then format('%s — %s, %s of %s classes %s', b.cname,
                         case when p_month is null then t.name else to_char(pstart, 'FMMonth YYYY') end,
                         b.left_sessions, b.total_sessions,
                         concat_ws(' ', case when b.from_day > m0 then 'from ' || to_char(b.from_day, 'FMDD Mon') end,
                                        case when b.to_day < m1 then 'until ' || to_char(b.to_day, 'FMDD Mon') end))
           else b.cname || ' — ' || case when p_month is null then t.name else to_char(pstart, 'FMMonth YYYY') end end descr
      from base b
  ),
  ranked as (
    select p.*,
      dense_rank() over (partition by p.fam order by child_total desc, p.stu) child_rank,
      row_number() over (partition by p.stu order by p.unit * p.qty desc, p.cls) class_rank
      from (select p.*, sum(p.unit * p.qty) over (partition by p.stu) child_total from priced p) p
  ),
  rules as (
    select (select percent from discount_rule where studio_id = sid and kind = 'sibling' and enabled and deleted_at is null) sib_pct,
           (select from_nth from discount_rule where studio_id = sid and kind = 'sibling' and enabled and deleted_at is null) sib_n,
           (select percent from discount_rule where studio_id = sid and kind = 'multi_class' and enabled and deleted_at is null) mc_pct,
           (select from_nth from discount_rule where studio_id = sid and kind = 'multi_class' and enabled and deleted_at is null) mc_n
  ),
  disc as (
    select r.*,
      case when rules.sib_pct is not null and r.child_rank >= rules.sib_n then rules.sib_pct else 0 end sib,
      case when rules.mc_pct is not null and r.class_rank >= rules.mc_n then rules.mc_pct else 0 end mc,
      (select fd.pct from app.family_discounts_on(r.fam, m0, m1) fd) fam_pct
      from ranked r, rules
  ),
  whole as (
    select d.*,
           round(d.unit * d.qty * (1 - (1 - greatest(d.sib, d.mc) / 100.0) * (1 - d.fam_pct / 100.0)))::int disc_minor,
           nullif(concat_ws(' + ',
             case when greatest(d.sib, d.mc) = 0 then null
                  when d.sib >= d.mc then d.sib || '% sibling discount' else d.mc || '% multi-class discount' end,
             case when d.fam_pct > 0 then d.fam_pct || '% discount' end), '') disc_reason
      from disc d
  )
  select w.fam, w.fname, w.stu, w.sname, w.cls, w.cname,
         case when py.share_pct < 100 then w.descr || ' (' || py.share_pct || '% share)' else w.descr end,
         w.qty,
         case when py.ord = 1 then round(w.unit * py.share_pct / 100.0)::int
              else w.unit - round(w.unit * (100 - py.share_pct) / 100.0)::int end,
         case when py.ord = 1 then round(w.disc_minor * py.share_pct / 100.0)::int
              else w.disc_minor - round(w.disc_minor * (100 - py.share_pct) / 100.0)::int end,
         w.disc_reason, pstart,
         py.guardian_id, g.full_name, py.share_pct
    from whole w
    cross join lateral app.billing_payers(w.fam, w.stu) py
    left join guardian g on g.id = py.guardian_id
   where not app.billing_share_covered(w.stu, w.cls, t.id, pstart, p_month is not null, py.guardian_id)
   order by w.fname, g.full_name nulls first, w.sname, w.cname;
end $$;

-- One invoice per family and paying guardian. A fixed family discount is
-- shared between the payers in proportion to what each is billed.
drop function if exists app.create_billing_run(uuid, date, date, uuid[], text);
create function app.create_billing_run(p_term uuid, p_due date default null, p_month date default null,
                                       p_include uuid[] default null, p_reason text default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; run uuid; fam record; inv uuid; n int := 0; tot bigint := 0; fixed int; share int;
        pm date := date_trunc('month', p_month)::date; t term; inc uuid[]; o record;
begin
  select * into t from term where id = p_term and deleted_at is null;
  sid := t.studio_id;
  perform app.require_admin(sid);
  if not app.studio_writable(sid) then
    raise exception 'FORBIDDEN: this school is read-only' using errcode = 'insufficient_privilege';
  end if;
  if exists (select 1 from billing_run where term_id = p_term and status = 'draft' and period_month is not distinct from pm) then
    raise exception 'INVALID: there is already a draft run for this period — issue or discard it first' using errcode = 'check_violation';
  end if;
  -- Only families that really were skipped count as overrides.
  inc := array(select g.family_id from app.billing_period_invoices(p_term, pm) g
                where g.family_id = any(coalesce(p_include, '{}'::uuid[])));
  if cardinality(inc) > 0 and length(coalesce(btrim(p_reason), '')) < 3 then
    raise exception 'INVALID: say why these families should be billed again for this period' using errcode = 'check_violation';
  end if;

  insert into billing_run (studio_id, term_id, due_on, created_by, period_month)
  values (sid, p_term, coalesce(p_due, current_date + 14), auth.uid(), pm) returning id into run;

  for fam in
    select x.*, sum(x.sub) over (partition by x.family_id) fam_sub,
           sum(x.sub) over (partition by x.family_id order by x.payer_name nulls first, x.payer
                            rows unbounded preceding) cum_sub
      from (select l.family_id, l.payer_guardian_id payer, min(l.payer_name) payer_name,
                   jsonb_agg(jsonb_build_object(
                     'kind', 'tuition', 'description', l.description, 'quantity', l.quantity,
                     'unit_minor', l.unit_minor, 'discount_minor', l.discount_minor,
                     'student_id', l.student_id, 'class_id', l.class_id)) items,
                   min(l.period_start) ps,
                   sum(round(l.quantity * l.unit_minor) - l.discount_minor)::bigint sub
              from app.billing_lines(p_term, pm, inc) l group by l.family_id, l.payer_guardian_id) x
     order by x.family_id, x.payer_name nulls first
  loop
    select fd.fixed into fixed from app.family_discounts_on(fam.family_id, coalesce(pm, t.starts_on),
                                                         coalesce((pm + interval '1 month - 1 day')::date, t.ends_on)) fd;
    -- Telescoping shares, so the payers' parts add up to the whole discount.
    share := case when coalesce(fixed, 0) = 0 or fam.fam_sub <= 0 then 0
                  else (round(fixed::numeric * fam.cum_sub / fam.fam_sub) - round(fixed::numeric * (fam.cum_sub - fam.sub) / fam.fam_sub))::int end;
    inv := app.create_invoice(fam.family_id, fam.items, coalesce(p_due, current_date + 14),
                              case when fam.payer is not null then 'Billed to ' || fam.payer_name end,
                              least(share, greatest(fam.sub, 0))::int, false, p_term);
    update invoice set billing_run_id = run, billed_guardian_id = fam.payer where id = inv;
    update invoice_item set period_start = fam.ps where invoice_id = inv;
    n := n + 1;
    tot := tot + (select total_minor from invoice where id = inv);
  end loop;
  if n = 0 then
    delete from billing_run where id = run;
    raise exception 'INVALID: everyone has already been invoiced for this period' using errcode = 'check_violation';
  end if;
  update billing_run set invoice_count = n, total_minor = tot where id = run;
  for o in select g.family_id, g.numbers from app.billing_period_invoices(p_term, pm) g where g.family_id = any(inc) loop
    insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
    values (sid, auth.uid(), 'override', 'family', o.family_id,
            'Billed again for ' || coalesce(to_char(pm, 'FMMonth YYYY'), t.name) || ' despite ' || o.numbers || ': ' || btrim(p_reason));
  end loop;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'create', 'billing_run', run, n || ' draft invoices' || coalesce(' for ' || to_char(pm, 'FMMonth YYYY'), ''));
  return run;
end $$;

revoke all on function app.billing_lines(uuid, date, uuid[]), app.create_billing_run(uuid, date, date, uuid[], text) from public;
grant execute on function app.billing_lines(uuid, date, uuid[]), app.create_billing_run(uuid, date, date, uuid[], text) to authenticated;

-- The office sets how a family's invoices are shared. p_children maps
-- student id → guardian id for 'per_child'.
create or replace function app.set_family_billing(p_family uuid, p_mode text, p_guardian_a uuid default null,
                                                  p_guardian_b uuid default null, p_percent_a int default null,
                                                  p_children jsonb default null) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare f family; k text; v text; summary text;
begin
  select * into f from family where id = p_family and deleted_at is null;
  if f.id is null then raise exception 'NOT_FOUND: family' using errcode = 'no_data_found'; end if;
  perform app.require_admin(f.studio_id);
  if p_mode not in ('family', 'one', 'percent', 'per_child') then
    raise exception 'INVALID: unknown way of sharing invoices' using errcode = 'check_violation';
  end if;
  if exists (select 1 from invoice i join billing_run r on r.id = i.billing_run_id
              where i.family_id = f.id and r.status = 'draft' and i.deleted_at is null) then
    raise exception 'INVALID: a draft billing run includes this family — issue or discard it first' using errcode = 'check_violation';
  end if;
  if p_mode <> 'family' then
    if p_guardian_a is null or not exists (select 1 from guardian where id = p_guardian_a and family_id = f.id and deleted_at is null) then
      raise exception 'INVALID: choose a guardian in this family' using errcode = 'check_violation';
    end if;
  end if;
  if p_mode = 'percent' then
    if p_guardian_b is null or p_guardian_b = p_guardian_a
       or not exists (select 1 from guardian where id = p_guardian_b and family_id = f.id and deleted_at is null) then
      raise exception 'INVALID: choose two different guardians in this family' using errcode = 'check_violation';
    end if;
    if p_percent_a is null or p_percent_a not between 1 and 99 then
      raise exception 'INVALID: the first guardian’s share must be between 1%% and 99%%' using errcode = 'check_violation';
    end if;
  end if;

  delete from family_billing_child where family_id = f.id;
  if p_mode = 'family' then
    delete from family_billing where family_id = f.id;
    summary := 'invoices to the whole family';
  else
    insert into family_billing (family_id, studio_id, mode, guardian_a, guardian_b, percent_a, updated_by, updated_at)
    values (f.id, f.studio_id, p_mode, p_guardian_a,
            case when p_mode = 'percent' then p_guardian_b end,
            case when p_mode = 'percent' then p_percent_a end, auth.uid(), now())
    on conflict (family_id) do update
      set mode = excluded.mode, guardian_a = excluded.guardian_a, guardian_b = excluded.guardian_b,
          percent_a = excluded.percent_a, updated_by = excluded.updated_by, updated_at = now();
    if p_mode = 'per_child' and p_children is not null then
      for k, v in select * from jsonb_each_text(p_children) loop
        continue when v is null or v = '';
        if not exists (select 1 from student where id = k::uuid and family_id = f.id and deleted_at is null) then
          raise exception 'INVALID: that child is not in this family' using errcode = 'check_violation';
        end if;
        if not exists (select 1 from guardian where id = v::uuid and family_id = f.id and deleted_at is null) then
          raise exception 'INVALID: choose a guardian in this family' using errcode = 'check_violation';
        end if;
        insert into family_billing_child (student_id, family_id, studio_id, guardian_id) values (k::uuid, f.id, f.studio_id, v::uuid);
      end loop;
    end if;
    summary := case p_mode
      when 'one' then 'invoices to ' || (select full_name from guardian where id = p_guardian_a)
      when 'percent' then 'invoices split ' || p_percent_a || '% ' || (select full_name from guardian where id = p_guardian_a)
                          || ', ' || (100 - p_percent_a) || '% ' || (select full_name from guardian where id = p_guardian_b)
      else 'invoices per child' end;
  end if;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (f.studio_id, auth.uid(), 'update', 'family_billing', f.id, 'Billing: ' || summary);
end $$;
revoke all on function app.set_family_billing(uuid, text, uuid, uuid, int, jsonb) from public;
grant execute on function app.set_family_billing(uuid, text, uuid, uuid, int, jsonb) to authenticated;

-- Invoices addressed to another guardian are not this guardian's to see.
-- Restrictive, so it holds on every read path whatever else allows the row.
create or replace function app.payer_hidden_invoice_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select i.id from invoice i
   where i.billed_guardian_id is not null
     and i.family_id in (select app.guardian_family_ids())
     and not app.is_admin(i.studio_id)
     and not exists (select 1 from guardian g where g.id = i.billed_guardian_id and g.user_id = auth.uid())
$$;
grant execute on function app.payer_hidden_invoice_ids() to authenticated;

create policy invoice_payer_only on invoice as restrictive for select
  using (billed_guardian_id is null or id not in (select app.payer_hidden_invoice_ids()));
create policy invoice_item_payer_only on invoice_item as restrictive for select
  using (invoice_id not in (select app.payer_hidden_invoice_ids()));
create policy payment_payer_only on payment as restrictive for select
  using (invoice_id is null or invoice_id not in (select app.payer_hidden_invoice_ids()));
create policy credit_note_payer_only on credit_note as restrictive for select
  using (invoice_id not in (select app.payer_hidden_invoice_ids()));

-- Notices about an invoice go to whoever it is addressed to.
create or replace function app.notify_invoice_payer(p_invoice uuid, p_kind text, p_title text, p_body text, p_href text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare i invoice; g record;
begin
  select * into i from invoice where id = p_invoice;
  if i.id is null then return; end if;
  if i.billed_guardian_id is null then
    perform app.notify_family(i.family_id, p_kind, p_title, p_body, p_href);
    return;
  end if;
  for g in select gd.studio_id, gd.user_id from guardian gd left join guardian_access a on a.guardian_id = gd.id
            where gd.id = i.billed_guardian_id and gd.user_id is not null and gd.deleted_at is null
              and a.may_contact is not false loop
    perform app.notify_user(g.studio_id, g.user_id, p_kind, p_title, p_body, p_href);
  end loop;
end $$;
revoke all on function app.notify_invoice_payer(uuid, text, text, text, text) from public, authenticated, anon;

create or replace function app.on_invoice_issued_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare i invoice; what text;
begin
  select * into i from invoice where id = new.id;
  if i.id is null or i.deleted_at is not null or i.status not in ('issued', 'part_paid', 'paid') then return null; end if;
  if coalesce(i.issued_on, current_date) < current_date - 1 then return null; end if;
  insert into invoice_notice (invoice_id, kind) values (i.id, 'issued') on conflict do nothing;
  if not found then return null; end if;
  select string_agg(description, ', ' order by created_at) into what from invoice_item
   where invoice_id = i.id and deleted_at is null;
  perform app.notify_invoice_payer(i.id, 'invoice_issued',
    'New invoice ' || i.number || ' ' || app.gbp(i.total_minor)
      || case when i.status = 'paid' then ', paid from your credit' else ' due ' || to_char(i.due_on, 'FMDD Mon') end,
    left(what, 140), '/family/payments');
  return null;
end $$;

create or replace function app.on_payment_received_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare num text;
begin
  if new.succeeded_at is null or new.method not in ('card', 'direct_debit', 'bank_transfer', 'cash') then return null; end if;
  if tg_op = 'UPDATE' and old.succeeded_at is not null then return null; end if;
  select number into num from invoice where id = new.invoice_id;
  if num is not null then
    perform app.notify_invoice_payer(new.invoice_id, 'payment_received', 'Payment received: ' || app.gbp(new.amount_minor),
      'Paid towards ' || num || '. Thank you.', '/family/payments');
  else
    perform app.notify_family(new.family_id, 'payment_received', 'Payment received: ' || app.gbp(new.amount_minor),
      'Held on your account for your next invoice. Thank you.', '/family/payments');
  end if;
  return null;
end $$;

create or replace function app.notify_invoices_due(p_studio uuid default null) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r record; g record; n int := 0;
begin
  for r in select i.* from invoice i
            where i.deleted_at is null and i.status in ('issued', 'part_paid') and i.total_minor > i.paid_minor
              and i.due_on between current_date and current_date + 3
              and (p_studio is null or i.studio_id = p_studio)
              and (auth.uid() is null or app.is_admin(i.studio_id) or i.family_id in (select app.guardian_family_ids()))
              and i.id not in (select app.payer_hidden_invoice_ids())
              and not exists (select 1 from invoice_notice x where x.invoice_id = i.id and x.kind = 'due_soon')
  loop
    insert into invoice_notice (invoice_id, kind) values (r.id, 'due_soon');
    for g in select gu.studio_id, gu.user_id from guardian gu
              where gu.family_id = r.family_id and gu.user_id is not null and gu.deleted_at is null
                and (r.billed_guardian_id is null or gu.id = r.billed_guardian_id) loop
      continue when not app.wants(g.user_id, 'invoice_issued', 'in_app');
      insert into notification (studio_id, user_id, kind, title, body, href)
      values (g.studio_id, g.user_id, 'invoice_issued',
              r.number || ' is due ' || case when r.due_on = current_date then 'today' when r.due_on = current_date + 1 then 'tomorrow'
                                             else 'on ' || to_char(r.due_on, 'FMDay DD Mon') end,
              app.gbp(r.total_minor - r.paid_minor) || ' to pay. Bank details are in Payments.', '/family/payments');
    end loop;
    n := n + 1;
  end loop;
  return n;
end $$;

-- ── 2. Credit for reported absences (UR-56) ────────────────────────────────
-- off: nothing (default) · session: the class's per-session value ·
-- fixed: absence_credit_fixed_minor.
alter table studio add column absence_credit text not null default 'off'
  check (absence_credit in ('off', 'session', 'fixed'));
alter table studio add column absence_credit_fixed_minor integer not null default 0
  check (absence_credit_fixed_minor between 0 and 100000);

-- Make-ups for absences or credit, not both: whichever was just chosen wins.
create or replace function app.absence_remedy_one() returns trigger
  language plpgsql set search_path = public, app, pg_temp as $$
begin
  if new.absence_credit <> 'off' and new.makeup_policy = 'cancelled_and_absence' then
    if new.absence_credit is distinct from old.absence_credit then
      new.makeup_policy := 'cancelled';
    else
      new.absence_credit := 'off';
    end if;
  end if;
  return new;
end $$;
create trigger studio_absence_remedy before update of absence_credit, makeup_policy on studio
  for each row execute function app.absence_remedy_one();

create table absence_credit (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  report_id    uuid not null references absence_report(id) on delete cascade,
  student_id   uuid not null references student(id) on delete cascade,
  session_id   uuid not null references class_session(id) on delete cascade,
  family_id    uuid not null references family(id) on delete cascade,
  payment_id   uuid references payment(id) on delete set null,
  amount_minor integer not null check (amount_minor > 0),
  status       text not null default 'active' check (status in ('active', 'reversed')),
  created_at   timestamptz not null default now(),
  reversed_at  timestamptz
);
create unique index absence_credit_once on absence_credit (session_id, student_id) where status = 'active';
create index absence_credit_family on absence_credit (family_id, created_at desc);
alter table absence_credit enable row level security; alter table absence_credit force row level security;
create policy absence_credit_read on absence_credit for select using (
  studio_id in (select app.studio_ids()) and (
    app.is_admin(studio_id) or student_id in (select app.guardian_student_ids()) or student_id = app.student_self_id()));
grant select on absence_credit to authenticated;
grant all on absence_credit to service_role;

-- What a reported absence is worth: the child's place in that class on that
-- day, priced by the term or month. Trials, drop-ins and make-ups get
-- nothing (a drop-in is cancelled instead). Null when nothing is due.
create or replace function app.absence_credit_value(p_student uuid, p_session uuid) returns int
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare st studio; cs class_session; c class; price int; per int;
begin
  select * into cs from class_session where id = p_session and deleted_at is null;
  select * into st from studio where id = cs.studio_id;
  if cs.id is null or st.absence_credit = 'off' or st.makeup_policy = 'cancelled_and_absence' or cs.status <> 'scheduled' then
    return null;
  end if;
  select * into c from class where id = cs.class_id;
  if c.pricing not in ('term', 'monthly') then return null; end if;
  select coalesce(e.price_minor, c.price_minor) into price from enrolment e
   where e.class_id = c.id and e.student_id = p_student and e.deleted_at is null
     and app.enrolment_on(e.status, e.started_on, e.ended_on, e.moved_from, e.moved_to, cs.starts_at::date)
   limit 1;
  if coalesce(price, 0) <= 0 then return null; end if;
  if st.absence_credit = 'fixed' then
    per := least(st.absence_credit_fixed_minor, price);
  elsif c.pricing = 'term' then
    per := round(price::numeric / greatest(1, (select count(*) from class_session x where x.class_id = c.id
                                                   and x.deleted_at is null and x.status <> 'cancelled')))::int;
  else
    per := round(price::numeric * 12 / 52)::int;
  end if;
  return nullif(per, 0);
end $$;
grant execute on function app.absence_credit_value(uuid, uuid) to authenticated;

-- Take back credit that has already been spent on invoices: the newest
-- allocations are undone first, so those invoices are owed again.
create or replace function app.unwind_family_credit(p_family uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare need bigint; p record; take bigint;
begin
  need := -app.family_available_credit(p_family);
  if need <= 0 then return; end if;
  for p in select * from payment where family_id = p_family and method = 'account' and invoice_id is not null
                                  and deleted_at is null and succeeded_at is not null
            order by created_at desc, id desc loop
    exit when need <= 0;
    take := least(need, p.amount_minor - p.refunded_minor);
    continue when take <= 0;
    if take >= p.amount_minor then
      update payment set deleted_at = now(), note = concat_ws(' · ', note, 'Credit taken back') where id = p.id;
    else
      update payment set amount_minor = amount_minor - take, note = concat_ws(' · ', note, 'Credit taken back: ' || app.gbp(take)) where id = p.id;
    end if;
    need := need - take;
  end loop;
end $$;
revoke all on function app.unwind_family_credit(uuid) from public, authenticated, anon;

create or replace function app.on_absence_report_credit() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; amt int; pay uuid; lbl text; ac absence_credit;
begin
  if tg_op = 'INSERT' and new.status = 'active' then
    if exists (select 1 from absence_credit where session_id = new.session_id and student_id = new.student_id and status = 'active')
       or exists (select 1 from session_credit where session_id = new.session_id and student_id = new.student_id) then
      return null;
    end if;
    amt := app.absence_credit_value(new.student_id, new.session_id);
    if amt is null then return null; end if;
    select * into s from student where id = new.student_id;
    lbl := app.session_label(new.session_id);
    insert into payment (studio_id, family_id, amount_minor, method, provider, succeeded_at, note, recorded_by)
    values (new.studio_id, s.family_id, amt, 'credit', 'ledger', now(),
            'Absence credit: ' || s.first_name || ', ' || lbl, auth.uid())
    returning id into pay;
    insert into absence_credit (studio_id, report_id, student_id, session_id, family_id, payment_id, amount_minor)
    values (new.studio_id, new.id, s.id, new.session_id, s.family_id, pay, amt);
    perform app.allocate_account_credit_internal(s.family_id);
    perform app.recalc_family_balance(s.family_id);
    perform app.notify_family(s.family_id, 'payment_received', app.gbp(amt) || ' credit added',
      s.first_name || ' is reported absent from ' || lbl || '. The credit comes off your next invoice.', '/family/payments');
  elsif tg_op = 'UPDATE' and old.status = 'active' and new.status = 'withdrawn' then
    select * into ac from absence_credit where report_id = new.id and status = 'active';
    if ac.id is null then return null; end if;
    update absence_credit set status = 'reversed', reversed_at = now() where id = ac.id;
    update payment set deleted_at = now(), note = concat_ws(' · ', note, 'Taken back: absence withdrawn') where id = ac.payment_id;
    perform app.unwind_family_credit(ac.family_id);
    perform app.recalc_family_balance(ac.family_id);
    insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
    values (ac.studio_id, auth.uid(), 'credit', 'family', ac.family_id,
            app.gbp(ac.amount_minor) || ' absence credit taken back: report withdrawn');
  end if;
  return null;
end $$;
create trigger absence_report_credit after insert or update of status on absence_report
  for each row execute function app.on_absence_report_credit();

-- A cancellation does not credit a child already credited for reporting the
-- same session absent (as 0033 otherwise).
create or replace function app.on_session_cancelled_credit() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare c class; per int; e record; pay uuid;
begin
  if new.status <> 'cancelled' or old.status = 'cancelled' then return null; end if;
  if not (select credit_cancelled_classes from studio where id = new.studio_id) then return null; end if;
  select * into c from class where id = new.class_id;
  if c.pricing not in ('term', 'monthly') then return null; end if;
  per := case c.pricing
    when 'term' then round(c.price_minor::numeric / greatest(1, (select count(*) from class_session x where x.class_id = c.id and x.deleted_at is null)))::int
    else round(c.price_minor::numeric * 12 / 52)::int end;
  if per <= 0 then return null; end if;
  for e in select s.id, s.family_id, s.first_name, coalesce(en.price_minor, c.price_minor) price from enrolment en join student s on s.id = en.student_id
            where en.class_id = c.id and en.status = 'active' and en.deleted_at is null loop
    continue when exists (select 1 from session_credit where session_id = new.id and student_id = e.id);
    continue when exists (select 1 from absence_credit where session_id = new.id and student_id = e.id and status = 'active');
    insert into payment (studio_id, family_id, amount_minor, method, succeeded_at, note, recorded_by)
    values (new.studio_id, e.family_id, per, 'credit', now(),
            'Credit: ' || c.name || ' cancelled ' || to_char(new.starts_at, 'FMDD Mon') || ' (' || e.first_name || ')', auth.uid())
    returning id into pay;
    insert into session_credit (session_id, student_id, payment_id, amount_minor) values (new.id, e.id, pay, per);
    perform app.allocate_account_credit(e.family_id);
    perform app.recalc_family_balance(e.family_id);
  end loop;
  return null;
end $$;

-- As 0048, with the place's dates (UR-52) and any credit given (UR-56).
drop function if exists app.absence_options(uuid, int);
create function app.absence_options(p_student uuid, p_days int default 42)
  returns table (session_id uuid, class_name text, starts_at timestamptz, ends_at timestamptz,
                 report_id uuid, note text, withdrawable boolean, credit_minor int)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if app.may_report_absence(p_student) is null then
    raise exception 'FORBIDDEN: only a child''s own family can report an absence' using errcode = 'insufficient_privilege';
  end if;
  return query
  with mine as (
    select cs.id from class_session cs
      join enrolment e on e.class_id = cs.class_id and e.student_id = p_student and e.deleted_at is null
                      and app.enrolment_on(e.status, e.started_on, e.ended_on, e.moved_from, e.moved_to, cs.starts_at::date)
    union select t.session_id from trial t where t.student_id = p_student and t.status = 'booked' and t.deleted_at is null and t.session_id is not null
    union select d.session_id from drop_in_booking d where d.student_id = p_student and d.status = 'booked'
  )
  select cs.id, c.name, cs.starts_at, cs.ends_at, r.id, r.note, (r.id is not null and cs.starts_at > now()),
         (select ac.amount_minor from absence_credit ac where ac.session_id = cs.id and ac.student_id = p_student and ac.status = 'active')
    from mine join class_session cs on cs.id = mine.id
    join class c on c.id = cs.class_id
    left join absence_report r on r.session_id = cs.id and r.student_id = p_student and r.status = 'active'
   where cs.deleted_at is null and cs.status = 'scheduled'
     and cs.starts_at > now() and cs.starts_at < now() + make_interval(days => greatest(1, least(p_days, 180)))
   order by cs.starts_at;
end $$;
revoke all on function app.absence_options(uuid, int) from public;
grant execute on function app.absence_options(uuid, int) to authenticated;

-- ── 0053_accounts_fixes.sql ───────────────────────────────────────────────
-- ============================================================================
-- 0053 · Accounts: finishing round-1 items (UR-21, UR-08, UR-55, UR-17)
-- ----------------------------------------------------------------------------
--   UR-55  "no own login under 13" is a database rule, not a default: the
--          school's minimum age is held to 13–18, and no invitation, account
--          link or approval can give an under-13 their own login.
--   UR-17  a guardian the office has restricted from medical details sees
--          none, on every path: the family screens, the safety brief view,
--          the privacy download (which reads the same tables), and medical
--          update requests about the child.
--   UR-21  an existing parent can "Book for myself": their own adult
--          participant record is made (or reused) without touching their
--          children. A restriction on a family never hides an adult's own
--          record from that adult.
--   UR-08  schools rename consent kinds and edit their plain explanations
--          (labels only; the kinds stay photography / video / social media),
--          and a student of 13 or over sees their own consents, read-only.
-- ============================================================================

-- ── UR-55 · No own login under 13, whatever the setting ────────────────────
do $$ declare c text; begin
  for c in select conname from pg_constraint
            where conrelid = 'studio'::regclass and contype = 'c'
              and pg_get_constraintdef(oid) like '%student_login_min_age%' loop
    execute format('alter table studio drop constraint %I', c);
  end loop;
end $$;
update studio set student_login_min_age = 13 where student_login_min_age < 13;
alter table studio alter column student_login_min_age set default 13;
alter table studio add constraint studio_student_login_min_age_range
  check (student_login_min_age between 13 and 18);

-- The guard on the student row. As before (0010) a login needs an account,
-- an approving guardian and the school's minimum age; now the age floor is 13
-- regardless, and an under-13 cannot even be linked to an account.
create or replace function app.check_student_login() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare min_age smallint; age_years integer;
begin
  age_years := extract(year from age(current_date, new.date_of_birth));
  if new.user_id is not null and not coalesce(new.is_adult, false) and age_years < 13
     and (tg_op = 'INSERT' or old.user_id is distinct from new.user_id or new.login_enabled) then
    raise exception 'STUDENT_LOGIN_TOO_YOUNG: % is % — students have their own login from 13; until then a parent or carer manages everything',
      new.first_name, age_years using errcode = 'check_violation';
  end if;
  if not new.login_enabled then
    return new;
  end if;
  if new.user_id is null then
    raise exception 'STUDENT_LOGIN_NO_ACCOUNT: enable a login only once an account exists'
      using errcode = 'check_violation';
  end if;
  if new.login_approved_by is null then
    raise exception 'STUDENT_LOGIN_UNAPPROVED: a guardian must approve this login'
      using errcode = 'check_violation';
  end if;
  select greatest(coalesce(student_login_min_age, 13), 13) into min_age from studio where id = new.studio_id;
  if age_years < coalesce(min_age, 13) and not coalesce(new.is_adult, false) then
    raise exception 'STUDENT_LOGIN_TOO_YOUNG: % is % and the studio requires %',
      new.first_name, age_years, min_age using errcode = 'check_violation';
  end if;
  if new.login_approved_at is null then new.login_approved_at := now(); end if;
  return new;
end $$;

-- No invitation to a login for an under-13, from the office or a parent.
create or replace function app.check_student_invitation() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; min_age int;
begin
  if new.role <> 'student' or new.student_id is null then return new; end if;
  select * into s from student where id = new.student_id;
  if s.id is null or s.is_adult then return new; end if;
  select greatest(coalesce(student_login_min_age, 13), 13) into min_age from studio where id = s.studio_id;
  if extract(year from age(current_date, s.date_of_birth)) < min_age then
    raise exception 'INVALID: % is under %, so has no login of their own — a parent or carer manages things for them',
      s.first_name, min_age using errcode = 'check_violation';
  end if;
  return new;
end $$;
drop trigger if exists studio_invitation_student_age on studio_invitation;
create trigger studio_invitation_student_age before insert on studio_invitation
  for each row execute function app.check_student_invitation();

-- ── UR-17 / UR-21 · Restrictions never hide an adult's own record ──────────
create or replace function app.denied_student_ids(p_what text) returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.id from student s
   where s.family_id in (select app.denied_family_ids(p_what))
     and not exists (select 1 from guardian g where g.id = s.self_guardian_id and g.user_id = auth.uid())
$$;

-- ── UR-17 · Medical restriction on every path ──────────────────────────────
-- The medical record itself: reading and writing (a restricted guardian
-- cannot overwrite what they may not see). Replaces the read-only policy
-- from 0046 with one covering every command.
drop policy if exists medical_guardian_access on medical_record;
create policy medical_guardian_access on medical_record as restrictive for all
  using (student_id not in (select app.denied_student_ids('medical')))
  with check (student_id not in (select app.denied_student_ids('medical')));

-- Medical update requests about the child, other than the guardian's own.
drop policy if exists request_guardian_medical on studio_request;
create policy request_guardian_medical on studio_request as restrictive for select
  using (kind <> 'medical_update' or student_id is null or raised_by = auth.uid()
         or student_id not in (select app.denied_student_ids('medical')));

-- The safety brief view runs as its owner, so row level security on
-- medical_record does not reach it: the guardian path checks the restriction
-- itself. Columns unchanged from 0047.
create or replace view student_safety_brief
  with (security_invoker = false) as
select s.id as student_id,
       s.studio_id,
       s.first_name,
       s.last_name,
       m.allergies,
       m.action_plan,
       m.requires_alert,
       (select ec.full_name from emergency_contact ec
         where ec.student_id = s.id and ec.deleted_at is null
         order by ec.priority limit 1) as emergency_contact_name,
       (select ec.phone from emergency_contact ec
         where ec.student_id = s.id and ec.deleted_at is null
         order by ec.priority limit 1) as emergency_contact_phone,
       m.conditions,
       m.medications,
       coalesce(m.requires_alert, false)
         or coalesce(nullif(btrim(m.allergies), ''), nullif(btrim(m.conditions), ''),
                     nullif(btrim(m.medications), ''), nullif(btrim(m.action_plan), '')) is not null
         as has_medical_need,
       coalesce((select jsonb_agg(jsonb_build_object(
                   'name', ec.full_name, 'relationship', ec.relationship, 'phone', ec.phone)
                   order by ec.priority, ec.created_at)
                  from emergency_contact ec where ec.student_id = s.id and ec.deleted_at is null),
                '[]'::jsonb) as emergency_contacts,
       app.consent_now(s.id, 'photography') as photo_consent
  from student s
  left join medical_record m on m.student_id = s.id and m.deleted_at is null
 where s.deleted_at is null
   and not app.is_support_viewer(s.studio_id)
   and (app.is_admin(s.studio_id)
        or (app.has_role(s.studio_id, 'teacher')
            and (s.id in (select app.teacher_student_ids())
                 or s.id in (select app.teacher_event_student_ids())))
        or (s.id in (select app.guardian_student_ids())
            and s.id not in (select app.denied_student_ids('medical')))
        or s.id = app.student_self_id());
grant select on student_safety_brief to authenticated, service_role;

-- ── UR-21 · "Book for myself" for a parent already on the books ────────────
-- Makes (or finds) the signed-in guardian's own adult participant record in
-- their family, with someone to ring in an emergency (bookings need one).
-- Nothing about their children is read or changed.
create or replace function app.book_for_myself(p_dob date default null, p_adult_confirm boolean default false,
                                               p_emergency_name text default null, p_emergency_phone text default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g guardian; kid uuid;
begin
  select * into g from guardian
   where user_id = auth.uid() and deleted_at is null and app.in_scope(studio_id) and app.studio_writable(studio_id)
   order by created_at limit 1;
  if g.id is null then
    raise exception 'FORBIDDEN: only a parent or adult student on the school''s books can book for themselves'
      using errcode = 'insufficient_privilege';
  end if;
  select id into kid from student where self_guardian_id = g.id and deleted_at is null;
  if kid is null then
    if p_dob is not null and (p_dob > current_date or p_dob < current_date - interval '110 years') then
      raise exception 'INVALID: please check your date of birth' using errcode = 'check_violation';
    end if;
    if p_dob is not null and extract(year from age(current_date, p_dob)) < 18 then
      raise exception 'INVALID: booking for yourself is for adults (18 and over)' using errcode = 'check_violation';
    end if;
    if p_dob is null and not coalesce(p_adult_confirm, false) then
      raise exception 'INVALID: please confirm you are 18 or over, or give your date of birth' using errcode = 'check_violation';
    end if;
    kid := app.adult_participant_for(g.id, p_dob, p_emergency_name, p_emergency_phone);
    insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
    values (g.studio_id, auth.uid(), 'create', 'student', kid, g.full_name || ' added themselves as an adult student');
  elsif coalesce(btrim(p_emergency_phone), '') <> ''
        and not exists (select 1 from emergency_contact where student_id = kid and deleted_at is null) then
    insert into emergency_contact (studio_id, student_id, full_name, phone, priority)
    values (g.studio_id, kid, coalesce(nullif(btrim(p_emergency_name), ''), 'Emergency contact'), btrim(p_emergency_phone), 1);
  end if;
  return kid;
end $$;
revoke all on function app.book_for_myself(date, boolean, text, text) from public, anon;
grant execute on function app.book_for_myself(date, boolean, text, text) to authenticated;

-- ── UR-08 · Schools name their consents ────────────────────────────────────
create table if not exists consent_label (
  studio_id   uuid not null references studio(id) on delete cascade,
  kind        text not null check (kind in ('photography', 'video', 'social_media')),
  label       text not null check (length(btrim(label)) between 1 and 60),
  description text check (description is null or length(description) <= 400),
  updated_by  uuid references user_account(id) on delete set null,
  updated_at  timestamptz not null default now(),
  primary key (studio_id, kind)
);
alter table consent_label enable row level security;
alter table consent_label force row level security;
-- Read and written through the functions below.
grant select, insert, update, delete on consent_label to service_role;

create or replace function app.default_consent_label(p_kind text, out label text, out description text)
  language sql immutable as $$
  select case p_kind when 'photography' then 'Photos' when 'video' then 'Video' else 'Social media and public use' end,
         case p_kind
           when 'photography' then 'Photos taken in class or at shows, used by the school (noticeboards, records, programmes).'
           when 'video' then 'Video recorded in class or at shows, for teaching and for families of the class.'
           else 'Photos or video on the school’s website, social media, posters or in the press.' end
$$;

-- The school's words for each kind. Anyone in the school (staff, families,
-- students) may read them: they are the labels on screens, nothing more.
-- Which school: the student's, if given; else the one asked for; else the
-- caller's current school.
create or replace function app.consent_labels(p_studio uuid default null, p_student uuid default null)
  returns table (kind text, label text, description text, renamed boolean)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare sid uuid; k text;
begin
  if p_student is not null then
    if not app.can_see_consent(p_student) then return; end if;
    select s.studio_id into sid from student s where s.id = p_student;
  elsif p_studio is not null then
    if p_studio not in (select app.studio_ids())
       and not exists (select 1 from guardian g where g.user_id = auth.uid() and g.studio_id = p_studio and g.deleted_at is null)
       and not exists (select 1 from student s where s.id = app.student_self_id() and s.studio_id = p_studio) then
      return;
    end if;
    sid := p_studio;
  else
    sid := coalesce((select x from app.studio_ids() x limit 1),
                    (select g.studio_id from guardian g where g.user_id = auth.uid() and g.deleted_at is null
                        and app.in_scope(g.studio_id) order by g.created_at limit 1),
                    (select s.studio_id from student s where s.id = app.student_self_id()));
    if sid is null then return; end if;
  end if;
  foreach k in array app.consent_kinds() loop
    return query
    select k, coalesce(l.label, d.label), coalesce(nullif(btrim(l.description), ''), d.description), l.kind is not null
      from app.default_consent_label(k) d
      left join consent_label l on l.studio_id = sid and l.kind = k;
  end loop;
end $$;
grant execute on function app.consent_labels(uuid, uuid), app.default_consent_label(text) to authenticated;

-- The office renames a kind or rewrites its explanation. An empty label goes
-- back to the standard wording.
create or replace function app.set_consent_label(p_studio uuid, p_kind text, p_label text, p_description text default null)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_admin(p_studio) or app.is_support_viewer(p_studio) then
    raise exception 'FORBIDDEN: only the office can change consent wording' using errcode = 'insufficient_privilege';
  end if;
  if not (p_kind = any(app.consent_kinds())) then
    raise exception 'INVALID: unknown consent' using errcode = 'check_violation';
  end if;
  if coalesce(btrim(p_label), '') = '' then
    delete from consent_label where studio_id = p_studio and kind = p_kind;
  else
    if length(btrim(p_label)) > 60 then
      raise exception 'INVALID: keep the name to 60 characters' using errcode = 'check_violation';
    end if;
    if length(coalesce(p_description, '')) > 400 then
      raise exception 'INVALID: keep the explanation to 400 characters' using errcode = 'check_violation';
    end if;
    insert into consent_label (studio_id, kind, label, description, updated_by)
    values (p_studio, p_kind, btrim(p_label), nullif(btrim(p_description), ''), auth.uid())
    on conflict (studio_id, kind) do update
      set label = excluded.label, description = excluded.description, updated_by = auth.uid(), updated_at = now();
  end if;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p_studio, auth.uid(), 'update', 'studio', p_studio,
          'Consent wording for ' || p_kind || ': ' || coalesce(nullif(btrim(p_label), ''), 'standard'));
end $$;
grant execute on function app.set_consent_label(uuid, text, text, text) to authenticated;

-- set_consent as in 0047; the office alert now uses the school's own name
-- for the kind when it has one.
create or replace function app.set_consent(p_student uuid, p_kind text, p_granted boolean, p_note text default null, p_paper boolean default false)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare st record; src text; before_ record; after_ record; label text;
begin
  select s.id, s.studio_id, s.first_name, s.last_name into st from student s where s.id = p_student and s.deleted_at is null;
  if st.id is null then raise exception 'FORBIDDEN: not your child' using errcode = 'insufficient_privilege'; end if;
  if p_student in (select app.guardian_student_ids()) then src := 'family';
  elsif app.is_admin(st.studio_id) and not app.is_support_viewer(st.studio_id) then src := case when p_paper then 'paper' else 'office' end;
  else raise exception 'FORBIDDEN: only the child''s guardians or the office record consent' using errcode = 'insufficient_privilege';
  end if;
  if p_granted is null then raise exception 'INVALID: say whether consent is given' using errcode = 'check_violation'; end if;
  if not (p_kind = any(app.consent_kinds())) then raise exception 'INVALID: unknown consent' using errcode = 'check_violation'; end if;
  select * into before_ from app.consent_effective(p_student, p_kind);
  insert into consent_record (studio_id, student_id, kind, granted, granted_by, granted_at, note, source)
  values (st.studio_id, p_student, p_kind::consent_kind, p_granted, auth.uid(), clock_timestamp(), nullif(btrim(p_note), ''), src);
  select * into after_ from app.consent_effective(p_student, p_kind);
  label := coalesce((select l.label from consent_label l where l.studio_id = st.studio_id and l.kind = p_kind),
                    case p_kind when 'photography' then 'Photo' when 'video' then 'Video' else 'Social media' end);
  if after_.disputed and not coalesce(before_.disputed, false) then
    perform app.notify_admins(st.studio_id, 'consent', 'Guardians disagree: ' || lower(label) || ' consent for ' || st.first_name,
      'The most restrictive choice applies until you settle it with the family.', '/people?tab=students');
  elsif src = 'family' and after_.granted is distinct from before_.granted then
    perform app.notify_admins(st.studio_id, 'consent',
      label || ' consent ' || case when after_.granted then 'given' else 'withdrawn' end || ' for ' || st.first_name || ' ' || st.last_name,
      'Teachers see the change on their next load.', '/people?tab=students');
  end if;
end $$;

-- ── UR-08 · A student of 13+ sees their own consents, read-only ────────────
-- With who to ask to change them: their parents or carers, then the office.
create or replace function app.my_consents()
  returns table (kind text, label text, description text, granted boolean, disputed boolean,
                 changed_at timestamptz, ask text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare s student; who text;
begin
  select * into s from student st where st.id = app.student_self_id();
  if s.id is null or extract(year from age(current_date, s.date_of_birth)) < 13 then return; end if;
  select string_agg(g.full_name, ' or ' order by g.is_primary desc, g.full_name) into who
    from guardian g where g.family_id = s.family_id and g.deleted_at is null
     and g.id is distinct from s.self_guardian_id;
  return query
  select l.kind, l.label, l.description, e.granted, e.disputed, e.changed_at,
         case when s.is_adult then 'the school office'
              when who is null then 'your parent or carer, or the school office'
              else who || ', or the school office' end
    from app.consent_labels(null, s.id) l
    cross join lateral app.consent_effective(s.id, l.kind) e;
end $$;
grant execute on function app.my_consents() to authenticated;

-- ── 0054_scale_fixes.sql ──────────────────────────────────────────────────
-- ============================================================================
-- 0054 · Multi-site schools and switching schools (round 2: UR-32, UR-33)
-- ----------------------------------------------------------------------------
-- UR-33 · Location-scoped roles
--   An administrator or teacher membership may be limited to one or more
--   locations (membership_location). Owners are never limited. A school with
--   one location, or with no limits set, behaves exactly as before.
--
--   The design is deny-by-default:
--     · app.has_role no longer counts a *limited* administrator membership as
--       'admin'. So app.is_admin(...) is false for them, and every existing
--       policy, RPC and guard that asks "is this the office?" refuses them —
--       nothing that was written for the whole school leaks to them.
--     · app.is_staff still counts them, so they keep what every member of
--       staff has (the staff list, notices to the school, the timetable).
--     · They then get read access, through new permissive policies, to the
--       records that belong to their locations: classes and sessions there;
--       enrolments, trials, waiting lists and registers for those classes; the
--       children in those classes with their emergency contacts, medical and
--       consent records; and those children's families, guardians, invoices
--       and payments. Reports read through the same rules, so they show only
--       those locations.
--     · A restrictive policy on class hides classes at other locations from
--       anyone whose every staff role is limited (scoped teachers included),
--       except classes they teach, cover, or their own child is in.
--   What a limited administrator cannot do yet (refused, never half-done):
--   change records, take payments, run billing, enrol, message families,
--   import, invite. Those stay with the owner and all-location administrators.
--
-- UR-33 · Billing lists by location: SQL in lib/repos/billing.ts (no schema).
--
-- UR-32 · History imports, all-or-nothing like the other importers:
--   · app.import_invoice_history(rows, commit): past invoices, kept apart from
--     the ledger in imported_invoice — read-only, labelled "Imported", never in
--     balances, aged debt, billing runs or the run guard.
--   · app.import_attendance_history(rows, commit): counts per child per term.
--   · app.import_exam_results(rows, commit): past exam results, as sat entries
--     on exam sessions (so they appear wherever results already appear).
-- UR-32 · Bulk invitations without email:
--   · app.bulk_invitations(reissue): a normal 14-day invitation for every
--     parent and teacher with an email and no login, returned once so the
--     school can send the links from its own mail tool.
-- ============================================================================

-- ════════════════════════════════════════════════════════════════════════════
-- UR-33 · Location-scoped roles
-- ════════════════════════════════════════════════════════════════════════════

create table membership_location (
  membership_id uuid not null references membership(id) on delete cascade,
  -- restrict, not cascade: losing the last row would silently widen access.
  location_id   uuid not null references location(id) on delete restrict,
  studio_id     uuid not null references studio(id) on delete cascade,
  created_by    uuid references user_account(id) on delete set null,
  created_at    timestamptz not null default now(),
  primary key (membership_id, location_id)
);
create index membership_location_studio on membership_location (studio_id);

-- Only administrators and teachers can be limited, and only to their own
-- school's locations.
create or replace function app.membership_location_check() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare m membership;
begin
  select * into m from membership where id = new.membership_id;
  if m.id is null or m.role not in ('admin', 'teacher') then
    raise exception 'INVALID: only administrators and teachers can be limited to locations' using errcode = 'check_violation';
  end if;
  if new.studio_id <> m.studio_id
     or not exists (select 1 from location l where l.id = new.location_id and l.studio_id = m.studio_id) then
    raise exception 'INVALID: that location is not this school''s' using errcode = 'check_violation';
  end if;
  return new;
end $$;
create trigger membership_location_check before insert or update on membership_location
  for each row execute function app.membership_location_check();

-- A change of role, or removing someone, starts them afresh: an owner is
-- never limited, and a limit chosen for one role is not silently carried to
-- another.
create or replace function app.membership_scope_reset() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.role is distinct from old.role or (new.deleted_at is not null and old.deleted_at is null) then
    delete from membership_location where membership_id = new.id;
  end if;
  return new;
end $$;
create trigger membership_scope_reset after update on membership
  for each row execute function app.membership_scope_reset();

alter table membership_location enable row level security;
alter table membership_location force row level security;
create policy membership_location_read on membership_location for select
  using (app.is_admin(studio_id)
         or membership_id in (select id from membership where user_id = auth.uid() and deleted_at is null));
grant select on membership_location to authenticated;
grant all on membership_location to service_role;

-- The locations a limited administrator membership covers; null when the
-- caller's administrator role (if any) covers the whole school.
create or replace function app.admin_scope(p_studio uuid) returns uuid[]
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select array_agg(ml.location_id order by ml.location_id)
    from membership m join membership_location ml on ml.membership_id = m.id
   where m.user_id = auth.uid() and m.studio_id = p_studio and m.role = 'admin' and m.deleted_at is null
$$;

-- A limited administrator is not 'admin' to any existing rule.
create or replace function app.has_role(p_studio uuid, variadic p_roles app_role[])
  returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (select 1 from app.memberships() m
                  where m.studio_id = p_studio and m.role = any(p_roles)
                    and (m.role <> 'admin' or not exists (
                          select 1 from membership mm join membership_location ml on ml.membership_id = mm.id
                           where mm.user_id = auth.uid() and mm.studio_id = p_studio
                             and mm.role = 'admin' and mm.deleted_at is null)))
$$;

-- A limited administrator: holds an administrator membership that is limited.
create or replace function app.is_scoped_admin(p_studio uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (select 1 from app.memberships() m where m.studio_id = p_studio and m.role = 'admin')
     and app.admin_scope(p_studio) is not null
$$;

-- Still a member of staff.
create or replace function app.is_staff(p_studio uuid) returns boolean
  language sql stable as $$
  select app.has_role(p_studio, 'owner', 'admin', 'teacher') or app.is_scoped_admin(p_studio)
$$;

-- Schools where every staff role the caller holds is limited, with the
-- locations those roles cover between them. A school missing from this list
-- is not limited for the caller (owner, an unlimited role, or not staff).
create or replace function app.my_location_scope()
  returns table (studio_id uuid, location_id uuid)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with mine as (
    select m.id, m.studio_id, m.role,
           exists (select 1 from membership_location ml where ml.membership_id = m.id) as limited
      from membership m
     where m.user_id = auth.uid() and m.deleted_at is null and m.role in ('owner', 'admin', 'teacher')
       and app.studio_writable(m.studio_id) and app.in_scope(m.studio_id)),
  limited_schools as (
    select mine.studio_id from mine group by mine.studio_id having bool_and(mine.limited and mine.role <> 'owner'))
  select distinct ml.studio_id, ml.location_id
    from membership_location ml join mine on mine.id = ml.membership_id
   where mine.studio_id in (select ls.studio_id from limited_schools ls)
$$;

-- What a limited administrator may read: classes at their locations, the
-- children in them, and those children's families.
create or replace function app.admin_scope_class_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select c.id
    from membership m
    join membership_location ml on ml.membership_id = m.id
    join class c on c.studio_id = m.studio_id and c.location_id = ml.location_id and c.deleted_at is null
   where m.user_id = auth.uid() and m.role = 'admin' and m.deleted_at is null
     and app.studio_writable(m.studio_id) and app.in_scope(m.studio_id)
$$;

create or replace function app.admin_scope_session_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select cs.id from class_session cs where cs.class_id in (select app.admin_scope_class_ids()) and cs.deleted_at is null
$$;

create or replace function app.admin_scope_student_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select e.student_id from enrolment e
   where e.class_id in (select app.admin_scope_class_ids()) and e.status = 'active' and e.deleted_at is null
  union
  select t.student_id from trial t
   where t.class_id in (select app.admin_scope_class_ids()) and t.student_id is not null and t.deleted_at is null
     and t.status in ('requested', 'booked', 'attended')
  union
  select w.student_id from waitlist_entry w
   where w.class_id in (select app.admin_scope_class_ids()) and w.deleted_at is null
     and w.status in ('waiting', 'offered')
$$;

create or replace function app.admin_scope_family_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select distinct s.family_id from student s
   where s.id in (select app.admin_scope_student_ids()) and s.deleted_at is null
$$;

create or replace function app.admin_scope_invoice_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select i.id from invoice i where i.family_id in (select app.admin_scope_family_ids()) and i.deleted_at is null
$$;

grant execute on function app.admin_scope_session_ids(), app.admin_scope_invoice_ids() to authenticated;
grant execute on function app.admin_scope(uuid), app.is_scoped_admin(uuid), app.my_location_scope(),
  app.admin_scope_class_ids(), app.admin_scope_student_ids(), app.admin_scope_family_ids() to authenticated;

-- ── Classes at other locations are out of sight for limited staff ─────────
-- Classes a limited person still sees wherever they are: one they cover, or
-- one their own child is in. Read past RLS so the policy below never
-- consults another table's policies.
create or replace function app.scope_exempt_class_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select cs.class_id from class_session cs
   where cs.deleted_at is null and cs.teacher_id in (select app.my_staff_ids())
  union
  select e.class_id from enrolment e
   where e.deleted_at is null and e.student_id in (select app.guardian_student_ids())
$$;
grant execute on function app.scope_exempt_class_ids() to authenticated;

create policy class_location_scope on class as restrictive for select
  using (
    studio_id not in (select s.studio_id from app.my_location_scope() s)
    or location_id in (select s.location_id from app.my_location_scope() s)
    or id in (select app.teacher_class_ids())
    or id in (select app.scope_exempt_class_ids()));

-- ── What a limited administrator reads ─────────────────────────────────────
create policy session_scoped_admin_read on class_session for select
  using (deleted_at is null and class_id in (select app.admin_scope_class_ids()));
create policy enrolment_scoped_admin_read on enrolment for select
  using (deleted_at is null and class_id in (select app.admin_scope_class_ids()));
create policy trial_scoped_admin_read on trial for select
  using (deleted_at is null and class_id in (select app.admin_scope_class_ids()));
create policy waitlist_scoped_admin_read on waitlist_entry for select
  using (deleted_at is null and class_id in (select app.admin_scope_class_ids()));
create policy attendance_scoped_admin_read on attendance_record for select
  using (deleted_at is null and session_id in (select app.admin_scope_session_ids()));
create policy student_scoped_admin_read on student for select
  using (deleted_at is null and id in (select app.admin_scope_student_ids()));
create policy emergency_scoped_admin_read on emergency_contact for select
  using (deleted_at is null and student_id in (select app.admin_scope_student_ids()));
create policy medical_scoped_admin_read on medical_record for select
  using (deleted_at is null and student_id in (select app.admin_scope_student_ids()));
create policy consent_scoped_admin_read on consent_record for select
  using (deleted_at is null and student_id in (select app.admin_scope_student_ids()));
create policy family_scoped_admin_read on family for select
  using (deleted_at is null and id in (select app.admin_scope_family_ids()));
create policy guardian_scoped_admin_read on guardian for select
  using (deleted_at is null and family_id in (select app.admin_scope_family_ids()));
create policy invoice_scoped_admin_read on invoice for select
  using (deleted_at is null and family_id in (select app.admin_scope_family_ids()));
create policy invoice_item_scoped_admin_read on invoice_item for select
  using (deleted_at is null and invoice_id in (select app.admin_scope_invoice_ids()));
create policy payment_scoped_admin_read on payment for select
  using (deleted_at is null and family_id in (select app.admin_scope_family_ids()));

-- Opening a child's medical record is logged for a limited administrator too.
create or replace function app.log_medical_view(p_student uuid) returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select studio_id into sid from student where id = p_student and deleted_at is null;
  if sid is null or auth.uid() is null
     or not (app.is_admin(sid) or p_student in (select app.admin_scope_student_ids())) then
    return false;
  end if;
  if exists (select 1 from audit_log where actor_id = auth.uid() and entity = 'student' and entity_id = p_student
               and action = 'view_medical' and at > now() - interval '1 hour') then
    return false;
  end if;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'view_medical', 'student', p_student, 'opened the medical record');
  return true;
end $$;

-- ── The owner sets the limits ──────────────────────────────────────────────
-- An empty list (or null) means every location, including ones added later.
create or replace function app.set_member_locations(p_member uuid, p_locations uuid[]) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare m membership; names text; who text;
begin
  select * into m from membership where id = p_member and deleted_at is null;
  if m.id is null then raise exception 'NOT_FOUND: that person no longer has access' using errcode = 'no_data_found'; end if;
  if not app.has_role(m.studio_id, 'owner') then
    raise exception 'FORBIDDEN: only an owner can choose who sees which locations' using errcode = 'insufficient_privilege';
  end if;
  if not app.studio_writable(m.studio_id) or app.in_read_only_tx() then
    raise exception 'FORBIDDEN: this school''s account is read-only' using errcode = 'insufficient_privilege';
  end if;
  if m.role not in ('admin', 'teacher') then
    raise exception 'INVALID: owners always see every location' using errcode = 'check_violation';
  end if;
  if exists (select 1 from unnest(coalesce(p_locations, '{}')) x
              where not exists (select 1 from location l where l.id = x and l.studio_id = m.studio_id and l.deleted_at is null)) then
    raise exception 'INVALID: that location is not this school''s' using errcode = 'check_violation';
  end if;
  delete from membership_location where membership_id = m.id;
  insert into membership_location (membership_id, location_id, studio_id, created_by)
  select m.id, x, m.studio_id, auth.uid() from (select distinct unnest(coalesce(p_locations, '{}')) x) d;

  select string_agg(l.name, ', ' order by l.name) into names from location l where l.id = any(coalesce(p_locations, '{}'));
  select full_name into who from user_account where id = m.user_id;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (m.studio_id, auth.uid(), 'update', 'membership', m.id,
          coalesce(who, 'Someone') || ' (' || m.role || '): ' || coalesce('only ' || names, 'every location'));
end $$;
revoke all on function app.set_member_locations(uuid, uuid[]) from public;
grant execute on function app.set_member_locations(uuid, uuid[]) to authenticated;

-- ════════════════════════════════════════════════════════════════════════════
-- UR-32 · History imports
-- ════════════════════════════════════════════════════════════════════════════

-- Past invoices from the previous system: a record, not money. They are
-- never part of the ledger, balances, aged debt or billing runs — the money
-- still owed comes in once, as the opening balance.
create table imported_invoice (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  family_id    uuid not null references family(id) on delete cascade,
  number       text not null check (length(number) between 1 and 60),
  issued_on    date not null,
  due_on       date,
  description  text check (description is null or length(description) <= 500),
  total_minor  bigint not null check (total_minor >= 0),
  paid_minor   bigint not null default 0 check (paid_minor >= 0),
  imported_by  uuid references user_account(id) on delete set null,
  created_at   timestamptz not null default now(),
  unique (family_id, number)
);
create index imported_invoice_family on imported_invoice (family_id, issued_on desc);

-- Attendance kept by the previous system: one line per child, term and class.
create table attendance_history (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  student_id   uuid not null references student(id) on delete cascade,
  period       text not null check (length(period) between 1 and 80),
  class_name   text not null default '' check (length(class_name) <= 120),
  attended     integer not null check (attended >= 0),
  absent       integer not null default 0 check (absent >= 0),
  imported_by  uuid references user_account(id) on delete set null,
  created_at   timestamptz not null default now(),
  unique (student_id, period, class_name)
);
create index attendance_history_student on attendance_history (student_id);

alter table exam_session add column imported boolean not null default false;

alter table imported_invoice enable row level security;   alter table imported_invoice force row level security;
alter table attendance_history enable row level security; alter table attendance_history force row level security;
-- Read-only for everyone: written only by the importers below.
create policy imported_invoice_read on imported_invoice for select
  using (app.is_admin(studio_id)
         or family_id in (select app.guardian_family_ids())
         or family_id in (select app.admin_scope_family_ids()));
create policy attendance_history_read on attendance_history for select
  using (app.is_admin(studio_id)
         or student_id in (select app.guardian_student_ids())
         or student_id = app.student_self_id()
         or (app.has_role(studio_id, 'teacher') and student_id in (select app.teacher_student_ids()))
         or student_id in (select app.admin_scope_student_ids()));
grant select on imported_invoice, attendance_history to authenticated;
grant all on imported_invoice, attendance_history to service_role;

-- The family a history row belongs to: parent email, else family name.
create or replace function app.import_find_family(p_studio uuid, r jsonb) returns uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(
    (select g.family_id from guardian g join family f on f.id = g.family_id and f.deleted_at is null
      where g.studio_id = p_studio and g.deleted_at is null and nullif(btrim(r ->> 'parent_email'), '') is not null
        and lower(g.email) = lower(btrim(r ->> 'parent_email')) limit 1),
    (select f.id from family f where f.studio_id = p_studio and f.deleted_at is null and nullif(btrim(r ->> 'family'), '') is not null
        and (lower(f.name) = lower(btrim(r ->> 'family')) or lower(f.name) = lower(btrim(r ->> 'family')) || ' family')
      order by f.created_at limit 1))
$$;

-- The children a history row could mean: first name, and whichever of last
-- name, date of birth and parent email the file gives. The caller insists on
-- exactly one.
create or replace function app.import_find_students(p_studio uuid, r jsonb, p_dob date) returns uuid[]
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(array_agg(s.id), '{}') from student s
   where s.studio_id = p_studio and s.deleted_at is null
     and lower(s.first_name) = lower(btrim(coalesce(r ->> 'child_first_name', '')))
     and (nullif(btrim(r ->> 'child_last_name'), '') is null or lower(s.last_name) = lower(btrim(r ->> 'child_last_name')))
     and (p_dob is null or s.date_of_birth = p_dob)
     and (nullif(btrim(r ->> 'parent_email'), '') is null or exists (
           select 1 from guardian g where g.family_id = s.family_id and g.deleted_at is null
              and lower(g.email) = lower(btrim(r ->> 'parent_email'))))
$$;

-- One child for a row, or a message saying why not.
create or replace function app.import_student_or_error(p_studio uuid, r jsonb, out student_id uuid, out message text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare dob date; ids uuid[]; who text;
begin
  who := btrim(coalesce(r ->> 'child_first_name', '') || ' ' || coalesce(r ->> 'child_last_name', ''));
  if coalesce(btrim(r ->> 'child_first_name'), '') = '' then message := 'No child first name'; return; end if;
  begin
    dob := app.parse_date(r ->> 'child_dob');
  exception when others then
    message := 'Cannot read the date of birth "' || (r ->> 'child_dob') || '" — use DD/MM/YYYY'; return;
  end;
  ids := app.import_find_students(p_studio, r, dob);
  if cardinality(ids) = 0 then
    message := 'No child called ' || who || ' matches — import families first, or check the name and date of birth';
  elsif cardinality(ids) > 1 then
    message := 'More than one child called ' || who || ' — add their date of birth or a parent email';
  else
    student_id := ids[1];
  end if;
end $$;

-- An amount like "45", "£45.00" or "1,045.50", in pence. Null when blank.
create or replace function app.import_money(p text) returns bigint
  language plpgsql immutable as $$
declare t text := regexp_replace(coalesce(p, ''), '[£,\s]', '', 'g');
begin
  if t = '' then return null; end if;
  if t !~ '^-?\d+(\.\d{1,2})?$' then raise exception 'unreadable amount'; end if;
  return round(t::numeric * 100)::bigint;
end $$;

create or replace function app.import_count(p text) returns integer
  language plpgsql immutable as $$
declare t text := btrim(coalesce(p, ''));
begin
  if t = '' then return null; end if;
  if t !~ '^\d{1,4}$' then raise exception 'unreadable count'; end if;
  return t::int;
end $$;

-- The school an import is for: the one the caller runs as owner or
-- all-location administrator. Refused otherwise.
create or replace function app.import_school(p_commit boolean) returns uuid
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select id into sid from studio where deleted_at is null and app.is_admin(id) and app.in_scope(id) order by created_at limit 1;
  if sid is null then
    raise exception 'FORBIDDEN: only the school office can import' using errcode = 'insufficient_privilege';
  end if;
  if p_commit and not app.studio_writable(sid) then
    raise exception 'FORBIDDEN: this school is read-only' using errcode = 'insufficient_privilege';
  end if;
  return sid;
end $$;

create or replace function app.import_rows_ok(p_rows jsonb, p_max int) returns void
  language plpgsql immutable as $$
begin
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    raise exception 'INVALID: the file has no rows' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_rows) > p_max then
    raise exception 'INVALID: import at most % rows at a time', p_max using errcode = 'check_violation';
  end if;
end $$;

-- ── Past invoices ──────────────────────────────────────────────────────────
-- Keys (text): parent_email or family*, number*, issued_on*, due_on,
-- description, total*, paid.
create or replace function app.import_invoice_history(p_rows jsonb, p_commit boolean default false)
  returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  sid uuid := app.import_school(p_commit); r jsonb; i int := 0; errs jsonb := '[]'::jsonb; warns jsonb := '[]'::jsonb;
  fam uuid; issued date; due date; total bigint; paid bigint; seen text[] := '{}'; k text; num text;
  n_new int := 0; n_skip int := 0;
begin
  perform app.import_rows_ok(p_rows, 5000);
  for pass in 1..2 loop
    exit when pass = 2 and (not p_commit or jsonb_array_length(errs) > 0);
    i := 0; seen := '{}';
    for r in select * from jsonb_array_elements(p_rows) loop
      i := i + 1;
      fam := app.import_find_family(sid, r);
      num := btrim(coalesce(r ->> 'number', ''));
      begin
        issued := app.parse_date(r ->> 'issued_on');
        due := app.parse_date(r ->> 'due_on');
      exception when others then
        if pass = 1 then errs := errs || jsonb_build_object('row', i, 'message', 'Cannot read a date on this row — use DD/MM/YYYY'); end if;
        continue;
      end;
      begin
        total := app.import_money(r ->> 'total');
        paid := coalesce(app.import_money(r ->> 'paid'), 0);
      exception when others then
        if pass = 1 then errs := errs || jsonb_build_object('row', i, 'message', 'Total and paid must be amounts, like 45.00'); end if;
        continue;
      end;
      if pass = 1 then
        if fam is null then
          errs := errs || jsonb_build_object('row', i, 'message', 'No family with ' ||
            coalesce('the email "' || nullif(btrim(r ->> 'parent_email'), '') || '"', 'the name "' || coalesce(r ->> 'family', '') || '"') || ' — import families first');
        end if;
        if num = '' then errs := errs || jsonb_build_object('row', i, 'message', 'No invoice number'); end if;
        if issued is null then errs := errs || jsonb_build_object('row', i, 'message', 'No invoice date');
        elsif issued > current_date then errs := errs || jsonb_build_object('row', i, 'message', 'The invoice date is in the future'); end if;
        if total is null then errs := errs || jsonb_build_object('row', i, 'message', 'No total');
        elsif total < 0 then errs := errs || jsonb_build_object('row', i, 'message', 'The total cannot be negative'); end if;
        if paid < 0 then errs := errs || jsonb_build_object('row', i, 'message', 'Paid cannot be negative'); end if;
        k := coalesce(fam::text, '') || '|' || lower(num);
        if fam is not null and num <> '' then
          if k = any(seen) then errs := errs || jsonb_build_object('row', i, 'message', 'Invoice ' || num || ' is in the file twice for this family'); end if;
          seen := seen || k;
          if exists (select 1 from imported_invoice x where x.family_id = fam and lower(x.number) = lower(num)) then
            warns := warns || jsonb_build_object('message', 'Row ' || i || ': invoice ' || num || ' is already here and will be left alone');
          end if;
        end if;
        continue;
      end if;
      if exists (select 1 from imported_invoice x where x.family_id = fam and lower(x.number) = lower(num)) then
        n_skip := n_skip + 1; continue;
      end if;
      insert into imported_invoice (studio_id, family_id, number, issued_on, due_on, description, total_minor, paid_minor, imported_by)
      values (sid, fam, num, issued, due, nullif(btrim(coalesce(r ->> 'description', '')), ''), total, paid, auth.uid());
      n_new := n_new + 1;
    end loop;
  end loop;

  if not p_commit or jsonb_array_length(errs) > 0 then
    if p_commit then
      raise exception 'INVALID: % row(s) need fixing before anything is imported', jsonb_array_length(errs) using errcode = 'check_violation';
    end if;
    return jsonb_build_object('ok', jsonb_array_length(errs) = 0, 'rows', i, 'errors', errs, 'warnings', warns);
  end if;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'import', 'invoice', null, format('Imported %s past invoices as history; %s already here', n_new, n_skip));
  return jsonb_build_object('ok', true, 'rows', i, 'invoices', n_new, 'skipped', n_skip, 'errors', '[]'::jsonb, 'warnings', warns);
end $$;

-- ── Attendance summaries ───────────────────────────────────────────────────
-- Keys: child_first_name*, child_last_name, child_dob, parent_email,
-- period* (a term name), class, attended*, absent.
create or replace function app.import_attendance_history(p_rows jsonb, p_commit boolean default false)
  returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  sid uuid := app.import_school(p_commit); r jsonb; i int := 0; errs jsonb := '[]'::jsonb; warns jsonb := '[]'::jsonb;
  found record; att int; abs_ int; per text; cls text; seen text[] := '{}'; k text; n_new int := 0; n_skip int := 0;
begin
  perform app.import_rows_ok(p_rows, 5000);
  for pass in 1..2 loop
    exit when pass = 2 and (not p_commit or jsonb_array_length(errs) > 0);
    i := 0; seen := '{}';
    for r in select * from jsonb_array_elements(p_rows) loop
      i := i + 1;
      found := app.import_student_or_error(sid, r);
      per := btrim(coalesce(r ->> 'period', ''));
      cls := btrim(coalesce(r ->> 'class', ''));
      begin
        att := app.import_count(r ->> 'attended');
        abs_ := coalesce(app.import_count(r ->> 'absent'), 0);
      exception when others then
        if pass = 1 then errs := errs || jsonb_build_object('row', i, 'message', 'Attended and absent must be whole numbers'); end if;
        continue;
      end;
      if pass = 1 then
        if found.message is not null then errs := errs || jsonb_build_object('row', i, 'message', found.message); end if;
        if per = '' then errs := errs || jsonb_build_object('row', i, 'message', 'No term'); end if;
        if att is null then errs := errs || jsonb_build_object('row', i, 'message', 'No attended count'); end if;
        if found.student_id is not null and per <> '' then
          k := found.student_id::text || '|' || lower(per) || '|' || lower(cls);
          if k = any(seen) then errs := errs || jsonb_build_object('row', i, 'message', 'This child, term and class are in the file twice'); end if;
          seen := seen || k;
          if exists (select 1 from attendance_history h where h.student_id = found.student_id
                       and lower(h.period) = lower(per) and lower(h.class_name) = lower(cls)) then
            warns := warns || jsonb_build_object('message', 'Row ' || i || ': this term is already here for this child and will be left alone');
          end if;
        end if;
        continue;
      end if;
      if exists (select 1 from attendance_history h where h.student_id = found.student_id
                   and lower(h.period) = lower(per) and lower(h.class_name) = lower(cls)) then
        n_skip := n_skip + 1; continue;
      end if;
      insert into attendance_history (studio_id, student_id, period, class_name, attended, absent, imported_by)
      values (sid, found.student_id, per, cls, att, abs_, auth.uid());
      n_new := n_new + 1;
    end loop;
  end loop;

  if not p_commit or jsonb_array_length(errs) > 0 then
    if p_commit then
      raise exception 'INVALID: % row(s) need fixing before anything is imported', jsonb_array_length(errs) using errcode = 'check_violation';
    end if;
    return jsonb_build_object('ok', jsonb_array_length(errs) = 0, 'rows', i, 'errors', errs, 'warnings', warns);
  end if;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'import', 'student', null, format('Imported %s attendance summaries; %s already here', n_new, n_skip));
  return jsonb_build_object('ok', true, 'rows', i, 'records', n_new, 'skipped', n_skip, 'errors', '[]'::jsonb, 'warnings', warns);
end $$;

-- ── Exam results ───────────────────────────────────────────────────────────
-- Keys: child_first_name*, child_last_name, child_dob, parent_email, board*,
-- grade*, exam_date*, result, mark, title.
create or replace function app.import_result(p text) returns text
  language sql immutable as $$
  select case regexp_replace(lower(btrim(coalesce(p, ''))), '[^a-z]', '', 'g')
    when '' then null
    when 'distinction' then 'distinction' when 'merit' then 'merit' when 'pass' then 'pass'
    when 'commended' then 'commended' when 'highlycommended' then 'highly_commended'
    when 'notyet' then 'not_yet' when 'notyetachieved' then 'not_yet' when 'fail' then 'not_yet'
    else '?' end
$$;

create or replace function app.import_exam_results(p_rows jsonb, p_commit boolean default false)
  returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  sid uuid := app.import_school(p_commit); r jsonb; i int := 0; errs jsonb := '[]'::jsonb; warns jsonb := '[]'::jsonb;
  found record; on_ date; res text; mk int; brd text; grd text; sess uuid; seen text[] := '{}'; k text;
  n_new int := 0; n_skip int := 0; n_sess int := 0;
begin
  perform app.import_rows_ok(p_rows, 5000);
  for pass in 1..2 loop
    exit when pass = 2 and (not p_commit or jsonb_array_length(errs) > 0);
    i := 0; seen := '{}';
    for r in select * from jsonb_array_elements(p_rows) loop
      i := i + 1;
      found := app.import_student_or_error(sid, r);
      brd := btrim(coalesce(r ->> 'board', ''));
      grd := btrim(coalesce(r ->> 'grade', ''));
      res := app.import_result(r ->> 'result');
      begin
        on_ := app.parse_date(r ->> 'exam_date');
        mk := app.import_count(r ->> 'mark');
      exception when others then
        if pass = 1 then errs := errs || jsonb_build_object('row', i, 'message', 'Cannot read the exam date or mark on this row'); end if;
        continue;
      end;
      if pass = 1 then
        if found.message is not null then errs := errs || jsonb_build_object('row', i, 'message', found.message); end if;
        if brd = '' then errs := errs || jsonb_build_object('row', i, 'message', 'No exam board'); end if;
        if grd = '' then errs := errs || jsonb_build_object('row', i, 'message', 'No grade'); end if;
        if on_ is null then errs := errs || jsonb_build_object('row', i, 'message', 'No exam date');
        elsif on_ > current_date then errs := errs || jsonb_build_object('row', i, 'message', 'The exam date is in the future — results are for exams already taken'); end if;
        if res = '?' then errs := errs || jsonb_build_object('row', i, 'message',
          'Result "' || (r ->> 'result') || '" is not one of distinction, merit, pass, highly commended, commended or not yet'); end if;
        if mk is not null and mk > 100 then errs := errs || jsonb_build_object('row', i, 'message', 'A mark is out of 100'); end if;
        if found.student_id is not null and on_ is not null and grd <> '' then
          k := found.student_id::text || '|' || lower(brd) || '|' || on_::text || '|' || lower(grd);
          if k = any(seen) then errs := errs || jsonb_build_object('row', i, 'message', 'This child''s result is in the file twice'); end if;
          seen := seen || k;
        end if;
        continue;
      end if;

      select id into sess from exam_session where studio_id = sid and deleted_at is null and lower(board) = lower(brd) and exam_on = on_
        order by created_at limit 1;
      if sess is null then
        insert into exam_session (studio_id, board, title, exam_on, created_by, imported)
        values (sid, brd, coalesce(nullif(btrim(coalesce(r ->> 'title', '')), ''), brd || ' exams'), on_, auth.uid(), true)
        returning id into sess;
        n_sess := n_sess + 1;
      end if;
      if exists (select 1 from exam_entry e where e.session_id = sess and e.student_id = found.student_id and lower(e.grade) = lower(grd)) then
        n_skip := n_skip + 1; continue;
      end if;
      insert into exam_entry (studio_id, session_id, student_id, grade, status, result, mark, entered_by)
      values (sid, sess, found.student_id, grd, 'sat', res, mk, auth.uid());
      n_new := n_new + 1;
    end loop;
  end loop;

  if not p_commit or jsonb_array_length(errs) > 0 then
    if p_commit then
      raise exception 'INVALID: % row(s) need fixing before anything is imported', jsonb_array_length(errs) using errcode = 'check_violation';
    end if;
    return jsonb_build_object('ok', jsonb_array_length(errs) = 0, 'rows', i, 'errors', errs, 'warnings', warns);
  end if;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'import', 'student', null, format('Imported %s past exam results (%s exam sessions); %s already here', n_new, n_sess, n_skip));
  return jsonb_build_object('ok', true, 'rows', i, 'results', n_new, 'sessions', n_sess, 'skipped', n_skip, 'errors', '[]'::jsonb, 'warnings', warns);
end $$;

-- ════════════════════════════════════════════════════════════════════════════
-- UR-32 · Bulk invitation links
-- ════════════════════════════════════════════════════════════════════════════
-- Every parent and teacher with an email and no login gets a normal
-- invitation (14 days, one use). The links come back once — only their hash
-- is kept — for the school to send from its own mail tool. Someone with a
-- live invitation keeps it unless p_reissue, which replaces it (the old link
-- stops working). People without an email are listed, without a link.
create or replace function app.bulk_invitations(p_reissue boolean default false)
  returns table (role text, full_name text, email text, family_name text, token text, expires_at timestamptz, note text)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare sid uuid := app.import_school(true); p record; seen text[] := '{}'; tok text; n int := 0;
begin
  for p in
    select 'teacher'::text as r, s.display_name as nm, nullif(lower(btrim(s.email)), '') as em, null::uuid as fam, null::text as fam_name, 0 as ord
      from staff_member s
     where s.studio_id = sid and s.deleted_at is null and s.user_id is null and s.status = 'active'
    union all
    select 'guardian', g.full_name, nullif(lower(btrim(g.email)), ''), g.family_id, f.name, 1
      from guardian g join family f on f.id = g.family_id and f.deleted_at is null
     where g.studio_id = sid and g.deleted_at is null and g.user_id is null
    order by 6, 5, 2
  loop
    role := p.r; full_name := p.nm; email := p.em; family_name := p.fam_name; token := null; expires_at := null; note := null;
    if p.em is null or p.em !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
      note := 'No email address — add one, then make the links again';
    elsif (p.r || '|' || p.em) = any(seen) then
      note := 'Same email as another ' || case when p.r = 'teacher' then 'teacher' else 'parent' end || ' above';
    elsif not p_reissue and exists (select 1 from studio_invitation i where i.studio_id = sid and lower(i.email) = p.em
                                      and i.role = p.r::app_role and i.accepted_at is null and i.revoked_at is null and i.expires_at > now()) then
      note := 'Already invited — the earlier link still works';
    else
      tok := app.create_invitation(sid, p.em, p.r::app_role, p.nm, p.fam, null);
      token := tok;
      expires_at := (select i.expires_at from studio_invitation i where i.token_hash = app.hash_token(tok));
      n := n + 1;
    end if;
    if p.em is not null then seen := seen || (p.r || '|' || p.em); end if;
    return next;
  end loop;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'invite', 'studio_invitation', null, format('Made %s invitation links to send by the school''s own email', n));
end $$;

revoke all on function app.import_invoice_history(jsonb, boolean), app.import_attendance_history(jsonb, boolean),
  app.import_exam_results(jsonb, boolean), app.bulk_invitations(boolean), app.import_find_family(uuid, jsonb),
  app.import_find_students(uuid, jsonb, date), app.import_student_or_error(uuid, jsonb), app.import_school(boolean) from public;
grant execute on function app.import_invoice_history(jsonb, boolean), app.import_attendance_history(jsonb, boolean),
  app.import_exam_results(jsonb, boolean), app.bulk_invitations(boolean) to authenticated;
grant execute on function app.import_money(text), app.import_count(text), app.import_result(text), app.import_rows_ok(jsonb, int) to authenticated;

-- ── 0055_agenda.sql ───────────────────────────────────────────────────────
-- ============================================================================
-- 0055 · A teacher's own week across schools (UR-47)
-- ----------------------------------------------------------------------------
-- DESIGN NOTE
--
-- Problem. A teacher who works at two schools (Priya: Northstar and Kestrel)
-- has one login but sees one school at a time (0032: app.in_scope narrows
-- every helper to the chosen school). She cannot see her week, nor clashes
-- between schools, and the office arranging cover cannot see that she is
-- teaching elsewhere.
--
-- Principle kept from 0032. No school's records reach another school. The
-- only thing that crosses is the teacher's OWN timetable, to the teacher
-- herself, and at most a "busy" time to another school's office.
--
-- What crosses, and the one way it crosses:
--   app.agenda_rows(user, from, to)   internal, never granted. The teacher's
--       own sessions (teaches, assists, or covers) at every school where she
--       is an active staff member with a live staff membership. Columns:
--       session id, school, start, end, class name, site, room, status
--       (scheduled / moved / cancelled / covered), covering, handover-present
--       flag, and the school's sharing setting. Nothing about students,
--       medical needs, attendance, families, or other teachers (a class
--       covered by someone else says only "covered", never by whom).
--   app.my_agenda(from, to)           granted; the teacher's agenda for at
--       most 35 days, rows from agenda_rows(auth.uid()) filtered by each
--       school's sharing setting, with clashes worked out in the database.
--   app.cover_clashes / cover_session the office's cover check also sees the
--       teacher's sessions at other schools, as "busy" only: no class name,
--       place, school or session id.
--   app.calendar_feed                 a staff calendar link can include all
--       schools (calendar_token.all_schools), with the same filter.
--
-- Each school's choice: studio.staff_timetable_sharing, shown when the
-- teacher is NOT looking at that school (another school is selected in the
-- switcher, or it is a calendar link made from another school):
--   'details'  class name, site and room, cancellations and moves;
--   'times'    (default) only the time, as "Busy", with the school's name;
--   'none'     nothing: the school's sessions are left out of the teacher's
--              agenda elsewhere and of other schools' cover checks.
-- Whichever school the teacher is looking at shows in full, as it already
-- does on her Today screen. With no school chosen and only one school, that
-- school is "home"; with no school chosen and several, every school's
-- setting applies.
-- Other schools' cover checks only ever see "busy", and only when the
-- setting is 'details' or 'times'.
--
-- Travel: user_account.agenda_travel_min (the teacher's own setting, default
-- 30): two sessions at different schools clash when they are closer than
-- that. Within one school, different sites use the school's
-- cover_travel_min (0048) and the same site needs none.
--
-- Opening a row switches the app to that school first (the screen does it),
-- so every other path still goes through RLS and app.in_scope unchanged.
-- ============================================================================

-- ── Settings ───────────────────────────────────────────────────────────────
alter table studio add column staff_timetable_sharing text not null default 'times'
  check (staff_timetable_sharing in ('details', 'times', 'none'));
alter table user_account add column agenda_travel_min smallint not null default 30
  check (agenda_travel_min between 0 and 240);
alter table calendar_token add column all_schools boolean not null default false;

create or replace function app.my_agenda_travel() returns int
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select agenda_travel_min::int from user_account where id = auth.uid() and deleted_at is null
$$;

create or replace function app.set_agenda_travel(p_min int) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if auth.uid() is null then raise exception 'FORBIDDEN: sign in first' using errcode = 'insufficient_privilege'; end if;
  if p_min is null or p_min < 0 or p_min > 240 then
    raise exception 'INVALID: travel time is between 0 and 240 minutes' using errcode = 'check_violation';
  end if;
  update user_account set agenda_travel_min = p_min where id = auth.uid();
end $$;

-- The school's choice; owner only.
create or replace function app.set_timetable_sharing(p_studio uuid, p_sharing text) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.has_role(p_studio, 'owner') then
    raise exception 'FORBIDDEN: only the owner can change this' using errcode = 'insufficient_privilege';
  end if;
  if p_sharing is null or p_sharing not in ('details', 'times', 'none') then
    raise exception 'INVALID: choose details, times or none' using errcode = 'check_violation';
  end if;
  update studio set staff_timetable_sharing = p_sharing, updated_at = now() where id = p_studio;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p_studio, auth.uid(), 'update', 'studio', p_studio,
          'Staff timetables shown at their other schools: ' ||
          case p_sharing when 'details' then 'class details' when 'times' then 'busy times only' else 'nothing' end);
end $$;

-- ── The one cross-school read ─────────────────────────────────────────────
-- Trusts p_user, so it is never granted: my_agenda, cover_clashes and
-- calendar_feed are the only ways in.
create or replace function app.agenda_rows(p_user uuid, p_from timestamptz, p_to timestamptz)
  returns table (session_id uuid, studio_id uuid, school_name text, starts_at timestamptz, ends_at timestamptz,
                 class_name text, location text, room text, status text, covering boolean, has_handover boolean,
                 sharing text, location_id uuid, staff_id uuid)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with me as (
    select sm.id, sm.studio_id from staff_member sm
     where sm.user_id = p_user and sm.deleted_at is null and sm.status = 'active'
       and app.studio_writable(sm.studio_id)
       and exists (select 1 from membership m where m.user_id = p_user and m.studio_id = sm.studio_id
                     and m.deleted_at is null and m.role in ('owner', 'admin', 'teacher'))
  )
  select cs.id, cs.studio_id, st.name, cs.starts_at, cs.ends_at, c.name, l.name, coalesce(sr.name, r.name),
         case when cs.status = 'cancelled' then 'cancelled'
              when c.teacher_id = me.id and cs.teacher_id is not null and cs.teacher_id <> me.id then 'covered'
              when cs.status = 'rescheduled' or (cs.original_starts_at is not null and cs.original_starts_at <> cs.starts_at) then 'moved'
              else 'scheduled' end,
         (cs.teacher_id = me.id and c.teacher_id is distinct from me.id),
         nullif(btrim(coalesce(cs.handover_note, '')), '') is not null,
         st.staff_timetable_sharing, c.location_id, me.id
    from me
    join class c on c.studio_id = me.studio_id and c.deleted_at is null
    join class_session cs on cs.class_id = c.id and cs.deleted_at is null
    join studio st on st.id = cs.studio_id and st.deleted_at is null
    left join room r on r.id = c.room_id
    left join room sr on sr.id = cs.room_id
    left join location l on l.id = c.location_id
   where (c.teacher_id = me.id or c.assistant_id = me.id or cs.teacher_id = me.id)
     and cs.starts_at >= p_from and cs.starts_at < p_to
$$;
revoke all on function app.agenda_rows(uuid, timestamptz, timestamptz) from public, authenticated, anon;

-- The school whose screens the teacher is on: the one chosen, or her only one.
create or replace function app.agenda_home(p_user uuid) returns uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(app.selected_studio(),
    (select case when count(distinct sm.studio_id) = 1 then (array_agg(sm.studio_id))[1] end
       from staff_member sm where sm.user_id = p_user and sm.deleted_at is null and sm.status = 'active'))
$$;
revoke all on function app.agenda_home(uuid) from public, authenticated, anon;

-- The teacher's own agenda, across schools, filtered by each school's choice.
-- detail: 'full' or 'busy'. clash: overlaps another of her sessions, travel
-- included; clash_with: the other school(s) involved, null when the clash is
-- within the same school. Cancelled and covered rows never clash.
create or replace function app.my_agenda(p_from timestamptz, p_to timestamptz)
  returns table (session_id uuid, studio_id uuid, school_name text, starts_at timestamptz, ends_at timestamptz,
                 class_name text, location text, room text, status text, covering boolean, has_handover boolean,
                 detail text, clash boolean, clash_with text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare me uuid := auth.uid(); home uuid; travel interval;
begin
  if me is null then return; end if;
  if p_from is null or p_to is null or p_to <= p_from or p_to - p_from > interval '35 days' then
    raise exception 'INVALID: an agenda covers up to 35 days' using errcode = 'check_violation';
  end if;
  home := app.agenda_home(me);
  travel := make_interval(mins => coalesce((select agenda_travel_min from user_account where id = me), 30));
  return query
  with a as (
    select x.*, (x.studio_id = home or x.sharing = 'details') as full_view
      from app.agenda_rows(me, p_from, p_to) x
  ),
  v as (
    select a.* from a
     where a.full_view or (a.sharing = 'times' and a.status in ('scheduled', 'moved'))
  ),
  live as (select v.* from v where v.status in ('scheduled', 'moved'))
  select v.session_id, v.studio_id, v.school_name, v.starts_at, v.ends_at,
         case when v.full_view then v.class_name end,
         case when v.full_view then v.location end,
         case when v.full_view then v.room end,
         case when v.full_view then v.status else 'scheduled' end,
         v.full_view and v.covering,
         v.full_view and v.has_handover,
         case when v.full_view then 'full' else 'busy' end,
         k.n > 0,
         k.schools
    from v
    left join lateral (
      select count(*) as n,
             string_agg(distinct case when o.studio_id <> v.studio_id then o.school_name end, ', ') as schools
        from live o join studio ost on ost.id = o.studio_id
       where v.status in ('scheduled', 'moved') and o.session_id <> v.session_id
         and o.starts_at < v.ends_at + app.agenda_gap(v.studio_id, v.location_id, o.studio_id, o.location_id, ost.cover_travel_min, travel)
         and o.ends_at + app.agenda_gap(v.studio_id, v.location_id, o.studio_id, o.location_id, ost.cover_travel_min, travel) > v.starts_at
    ) k on true
   order by v.starts_at, v.school_name;
end $$;

-- Time needed between two sessions: none at one site, the school's travel
-- time between its sites, the teacher's own travel time between schools.
create or replace function app.agenda_gap(a_studio uuid, a_loc uuid, b_studio uuid, b_loc uuid, school_travel smallint, own_travel interval)
  returns interval language sql immutable as $$
  select case when a_studio <> b_studio then own_travel
              when a_loc is distinct from b_loc then make_interval(mins => school_travel)
              else interval '0' end
$$;

revoke all on function app.my_agenda(timestamptz, timestamptz), app.my_agenda_travel(), app.set_agenda_travel(int),
  app.set_timetable_sharing(uuid, text) from public;
grant execute on function app.my_agenda(timestamptz, timestamptz), app.my_agenda_travel(), app.set_agenda_travel(int),
  app.set_timetable_sharing(uuid, text), app.agenda_gap(uuid, uuid, uuid, uuid, smallint, interval) to authenticated;

-- ── Cover check sees "busy" at other schools (extends 0048) ───────────────
-- Same columns as before. A row from another school has no session id, is
-- called "Busy at another school", has no place, and always needs travel.
create or replace function app.cover_clashes(p_session uuid, p_teacher uuid)
  returns table (session_id uuid, class_name text, starts_at timestamptz, ends_at timestamptz,
                 location text, needs_travel boolean)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare sid uuid; u uuid; s0 timestamptz; e0 timestamptz; travel interval;
begin
  select cs.studio_id, cs.starts_at, cs.ends_at into sid, s0, e0 from class_session cs where cs.id = p_session;
  if sid is null or not app.is_admin(sid) then
    raise exception 'FORBIDDEN: only the office arranges cover' using errcode = 'insufficient_privilege';
  end if;
  return query
  select o.id, c2.name, o.starts_at, o.ends_at, l2.name, (c2.location_id is distinct from c.location_id)
    from class_session cs
    join class c on c.id = cs.class_id
    join studio st on st.id = cs.studio_id
    join class_session o on o.studio_id = cs.studio_id and o.id <> cs.id and o.deleted_at is null and o.status <> 'cancelled'
    join class c2 on c2.id = o.class_id and c2.deleted_at is null
    left join location l2 on l2.id = c2.location_id
   where cs.id = p_session
     and (coalesce(o.teacher_id, c2.teacher_id) = p_teacher or c2.assistant_id = p_teacher)
     and o.starts_at < cs.ends_at + case when c2.location_id is distinct from c.location_id
                                          then make_interval(mins => st.cover_travel_min) else interval '0' end
     and o.ends_at + case when c2.location_id is distinct from c.location_id
                          then make_interval(mins => st.cover_travel_min) else interval '0' end > cs.starts_at
   order by o.starts_at;

  -- The same person at other schools that share at least their busy times.
  select sm.user_id into u from staff_member sm where sm.id = p_teacher and sm.studio_id = sid and sm.deleted_at is null;
  if u is null then return; end if;
  travel := make_interval(mins => coalesce((select agenda_travel_min from user_account where id = u), 30));
  return query
  select null::uuid, 'Busy at another school'::text, x.starts_at, x.ends_at, null::text, true
    from app.agenda_rows(u, s0 - interval '1 day', e0 + interval '1 day') x
   where x.studio_id <> sid and x.sharing in ('details', 'times') and x.status in ('scheduled', 'moved')
     and x.starts_at < e0 + travel and x.ends_at + travel > s0
   order by x.starts_at;
end $$;
revoke all on function app.cover_clashes(uuid, uuid) from public;
grant execute on function app.cover_clashes(uuid, uuid) to authenticated, service_role;

-- cover_session as in 0048; the clash test no longer relies on a session id
-- (another school's busy time has none) and words that case as busy.
create or replace function app.cover_session(p_session uuid, p_teacher uuid, p_message text default null,
                                  p_notify_families boolean default false, p_handover text default null,
                                  p_override boolean default false)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; who text; lbl text; u uuid; clash record; tz text;
begin
  select s.*, c.teacher_id as class_teacher into cs from class_session s join class c on c.id = s.class_id
   where s.id = p_session and s.deleted_at is null;
  if cs.id is null then raise exception 'NOT_FOUND: session' using errcode = 'no_data_found'; end if;
  if not app.is_admin(cs.studio_id) then raise exception 'FORBIDDEN: only the office can arrange cover' using errcode = 'insufficient_privilege'; end if;
  if cs.status = 'cancelled' then raise exception 'INVALID: that class is cancelled' using errcode = 'check_violation'; end if;
  if p_teacher is not null then
    select display_name, user_id into who, u from staff_member
     where id = p_teacher and studio_id = cs.studio_id and status = 'active' and deleted_at is null;
    if who is null then raise exception 'INVALID: choose an active teacher at this school' using errcode = 'check_violation'; end if;
    if not p_override then
      select * into clash from app.cover_clashes(p_session, p_teacher) limit 1;
      if found then
        tz := (select timezone from studio where id = cs.studio_id);
        if clash.session_id is null then
          raise exception '%', 'CLASH: ' || who || ' is busy at another school from '
            || to_char(clash.starts_at at time zone tz, 'HH24:MI') || ' to ' || to_char(clash.ends_at at time zone tz, 'HH24:MI')
            || ', with time to travel'
            using errcode = 'check_violation';
        end if;
        raise exception '%', 'CLASH: ' || who || ' teaches ' || clash.class_name || ' from '
          || to_char(clash.starts_at at time zone tz, 'HH24:MI') || ' to ' || to_char(clash.ends_at at time zone tz, 'HH24:MI')
          || coalesce(' at ' || clash.location, '')
          || case when clash.needs_travel then ', a different site, so there is no time to travel' else '' end
          using errcode = 'check_violation';
      end if;
    end if;
    if p_teacher = cs.class_teacher then p_teacher := null; end if;   -- back to the usual teacher
  end if;
  lbl := app.session_label(p_session);
  update class_session set teacher_id = p_teacher,
         handover_note = coalesce(nullif(btrim(p_handover), ''), handover_note),
         changed_at = now(), changed_by = auth.uid(), updated_at = now()
   where id = p_session;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (cs.studio_id, auth.uid(), 'cover', 'class_session', p_session,
          lbl || coalesce(': covered by ' || who, ': back to the usual teacher')
             || case when p_override then ' (clash accepted)' else '' end);
  if p_teacher is not null then
    perform app.notify_user(cs.studio_id, u, 'cover_assigned', 'You are covering ' || lbl,
      coalesce(nullif(btrim(p_message), ''), 'The register, safety notes and handover are on your Today screen on the day.'), '/teach');
  end if;
  if p_notify_families and p_teacher is not null then
    perform app.announce_session(p_session, 'Cover: ' || lbl,
      coalesce(nullif(btrim(p_message), ''), who || ' will be teaching ' || lbl || '.'));
  end if;
  update studio_request set status = 'answered', answer = coalesce('Covered by ' || who, 'No cover needed'),
         answered_by = auth.uid(), answered_at = now()
   where session_id = p_session and status in ('open', 'in_progress');
end $$;
revoke all on function app.cover_session(uuid, uuid, text, boolean, text, boolean) from public;
grant execute on function app.cover_session(uuid, uuid, text, boolean, text, boolean) to authenticated, service_role;

-- ── Calendar link: optionally every school (extends 0041 / 0050) ──────────
-- A new link keeps the choice the old one had.
create or replace function app.issue_calendar_token(p_studio uuid) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare tok text; r text; every boolean;
begin
  r := case when app.is_staff(p_studio) then 'staff'
            when exists (select 1 from guardian g where g.user_id = auth.uid() and g.studio_id = p_studio and g.deleted_at is null) then 'guardian'
            when exists (select 1 from student s where s.user_id = auth.uid() and s.studio_id = p_studio and s.deleted_at is null) then 'student' end;
  if auth.uid() is null or r is null then raise exception 'FORBIDDEN: not a member of that school' using errcode = 'insufficient_privilege'; end if;
  select bool_or(all_schools) into every from calendar_token where user_id = auth.uid() and studio_id = p_studio and revoked_at is null;
  update calendar_token set revoked_at = now() where user_id = auth.uid() and studio_id = p_studio and revoked_at is null;
  tok := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  insert into calendar_token (token, user_id, studio_id, role, all_schools)
  values (tok, auth.uid(), p_studio, r, r = 'staff' and coalesce(every, false));
  return tok;
end $$;

create or replace function app.set_calendar_all_schools(p_studio uuid, p_on boolean) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if auth.uid() is null or not app.is_staff(p_studio) then
    raise exception 'FORBIDDEN: only staff calendars can include other schools' using errcode = 'insufficient_privilege';
  end if;
  update calendar_token set all_schools = coalesce(p_on, false)
   where user_id = auth.uid() and studio_id = p_studio and revoked_at is null and role = 'staff';
end $$;
revoke all on function app.set_calendar_all_schools(uuid, boolean) from public;
grant execute on function app.set_calendar_all_schools(uuid, boolean) to authenticated;

create or replace function app.calendar_feed(p_token text)
  returns table (uid text, title text, starts_at timestamptz, ends_at timestamptz, location text, status text, description text, calendar_name text)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare t calendar_token; sname text; cname text;
begin
  select * into t from calendar_token where token = p_token and revoked_at is null;
  if t.token is null then raise exception 'NOT_FOUND: that calendar link has been replaced or turned off' using errcode = 'no_data_found'; end if;
  update calendar_token set last_used_at = now() where token = p_token;
  select name into sname from studio where id = t.studio_id;
  if t.role = 'staff' then
    cname := case when t.all_schools then 'Teaching, all schools' else sname end;
    return query
    select cs.id::text || '@sanaa', c.name, cs.starts_at, cs.ends_at,
           nullif(concat_ws(', ', r.name, l.name, case when t.all_schools then sname end), ''),
           case when cs.status = 'cancelled' then 'CANCELLED' else 'CONFIRMED' end,
           case when cs.status = 'cancelled' then 'This class is cancelled.' else null end, cname
      from class_session cs join class c on c.id = cs.class_id
      join staff_member sm on sm.id = coalesce(cs.teacher_id, c.teacher_id)
      left join room r on r.id = coalesce(cs.room_id, c.room_id)
      left join location l on l.id = c.location_id
     where sm.user_id = t.user_id and c.studio_id = t.studio_id and cs.deleted_at is null
       and cs.starts_at between now() - interval '14 days' and now() + interval '120 days'
    union all
    -- Other schools, as each allows: details, or a busy block, or nothing.
    select x.session_id::text || '@sanaa',
           case when x.sharing = 'details' then x.class_name else 'Busy' end || ' — ' || x.school_name,
           x.starts_at, x.ends_at,
           case when x.sharing = 'details' then nullif(concat_ws(', ', x.room, x.location, x.school_name), '') else x.school_name end,
           case when x.status = 'cancelled' then 'CANCELLED' else 'CONFIRMED' end,
           case when x.status = 'cancelled' then 'This class is cancelled.' else null end, cname
      from app.agenda_rows(t.user_id, now() - interval '14 days', now() + interval '120 days') x
     where t.all_schools and x.studio_id <> t.studio_id and x.status <> 'covered'
       and (x.sharing = 'details' or (x.sharing = 'times' and x.status in ('scheduled', 'moved')))
     order by 3;
    return;
  end if;
  return query
  select d.uid || '@sanaa',
         case d.item_kind when 'class' then '' when 'rehearsal' then 'Rehearsal: ' when 'exam' then 'Exam: '
              when 'competition' then 'Competition: ' when 'show' then 'Show: ' when 'private_lesson' then ''
              else initcap(replace(d.item_kind, '_', ' ')) || ': ' end
           || d.title || coalesce(' — ' || string_agg(distinct d.child, ', '), ''),
         d.starts_at, d.ends_at, d.location,
         case when d.status = 'cancelled' then 'CANCELLED' else 'CONFIRMED' end,
         case when d.status = 'cancelled' then 'This is cancelled.' else max(d.detail) end, sname
    from app.diary_items(t.user_id, now() - interval '14 days', now() + interval '120 days') d
   where d.studio_id = t.studio_id
   group by d.uid, d.item_kind, d.title, d.starts_at, d.ends_at, d.location, d.status
   order by d.starts_at;
end $$;

-- ── 0056_parent_child_details.sql ─────────────────────────────────────────
-- ============================================================================
-- 0056 · Parents keep their child's everyday details current
-- ----------------------------------------------------------------------------
-- A parent can change the name their child likes to be called, their
-- pronouns and their school directly. These are everyday details the family
-- knows best, and nothing depends on them. The office is told, and the audit
-- trail (0044) records who changed what.
--
-- The legal name, date of birth and medical record stay with the office
-- (billing, exam entries, ages for classes and the safety brief all hang off
-- them). Parents ask for those through a request, which already exists.
-- Consent has its own controls (0047).
-- ============================================================================

create or replace function app.guardian_update_child(
  p_student uuid, p_preferred text, p_pronouns text, p_school text) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s record; changed text[] := '{}';
begin
  select id, studio_id, first_name, preferred_name, pronouns, school into s
    from student where id = p_student and deleted_at is null;
  if s.id is null or app.is_support_viewer(s.studio_id)
     or not (p_student in (select app.guardian_student_ids())) then
    raise exception 'FORBIDDEN: you can only update your own children' using errcode = 'insufficient_privilege';
  end if;
  if length(coalesce(p_preferred, '')) > 60 or length(coalesce(p_pronouns, '')) > 40 or length(coalesce(p_school, '')) > 120 then
    raise exception 'INVALID: that is longer than we can keep' using errcode = 'check_violation';
  end if;

  if s.preferred_name is distinct from nullif(btrim(p_preferred), '') then changed := array_append(changed, 'name they go by'); end if;
  if s.pronouns is distinct from nullif(btrim(p_pronouns), '') then changed := array_append(changed, 'pronouns'); end if;
  if s.school is distinct from nullif(btrim(p_school), '') then changed := array_append(changed, 'school'); end if;
  if cardinality(changed) = 0 then return; end if;

  update student set preferred_name = nullif(btrim(p_preferred), ''),
                     pronouns = nullif(btrim(p_pronouns), ''),
                     school = nullif(btrim(p_school), ''),
                     updated_at = now()
   where id = p_student;

  perform app.notify_admins(s.studio_id, 'contact_updated',
    'Details updated for ' || s.first_name,
    'A parent changed: ' || array_to_string(changed, ', ') || '.',
    '/people?tab=students&student=' || s.id);
end $$;

revoke all on function app.guardian_update_child(uuid, text, text, text) from public;
grant execute on function app.guardian_update_child(uuid, text, text, text) to authenticated;

-- ── 0057_video_access.sql ─────────────────────────────────────────────────
-- ============================================================================
-- 0057 · Who sees library material, and media that shows children
-- ----------------------------------------------------------------------------
-- 1. Teachers read library material for the classes they teach or cover (and
--    their own uploads), plus studio-wide material the office marks "for all
--    staff". Until now any teacher could read every resource in the school,
--    including videos of other teachers' pupils. Assignments follow the
--    resource; files already did (0012 file_read).
--
-- 2. Media that shows children. A resource can say it shows children and name
--    them (resource_child). Families and students see it only when EVERY named
--    child currently has the matching consent (video for video and audio,
--    photography for photos and documents). It is worked out at read time, so
--    a withdrawal hides it immediately and a later grant shows it again with
--    nothing to re-run. Marked as showing children with nobody named, it stays
--    staff-only until the office names them or confirms there are no
--    identifiable children. Media showing children also never reaches families
--    as "studio-wide": it has to be pinned to a class, level or child.
--
-- 3. Hosted storage: resource_file can point at an object in a private bucket
--    instead of holding the bytes, and app.can_read_media(object) is the one
--    check the bucket's policy calls (see docs/SECURITY.md, "Media of children").
-- ============================================================================

-- ── Columns ────────────────────────────────────────────────────────────────
alter table resource
  add column if not exists for_all_staff boolean not null default false,
  add column if not exists shows_children boolean not null default false,
  add column if not exists no_identifiable_children boolean not null default false,
  add column if not exists children_checked_by uuid references user_account(id) on delete set null,
  add column if not exists children_checked_at timestamptz;

-- What everyone in the school could read before stays readable by staff: the
-- studio-wide pages (uniform, exam day) are for all staff.
update resource r set for_all_staff = true
 where r.deleted_at is null
   and (not exists (select 1 from resource_assignment a where a.resource_id = r.id and a.deleted_at is null)
        or exists (select 1 from resource_assignment a where a.resource_id = r.id and a.deleted_at is null and a.scope = 'studio'));

create table if not exists resource_child (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  resource_id uuid not null references resource(id) on delete cascade,
  student_id  uuid not null references student(id) on delete cascade,
  added_by    uuid references user_account(id) on delete set null,
  created_at  timestamptz not null default now(),
  unique (resource_id, student_id)
);
create index if not exists resource_child_student on resource_child (student_id);

alter table resource_child enable row level security;
alter table resource_child force row level security;
grant select, insert, delete on resource_child to authenticated, service_role;

-- Hosted storage keeps the bytes in a private bucket; the row keeps the key.
alter table resource_file alter column bytes drop not null;
alter table resource_file add column if not exists object_key text;
alter table resource_file drop constraint if exists resource_file_has_bytes;
alter table resource_file add constraint resource_file_has_bytes check (bytes is not null or object_key is not null);
create unique index if not exists resource_file_object_key on resource_file (object_key) where object_key is not null;

-- ── Which consent a piece of media needs ───────────────────────────────────
create or replace function app.media_consent_kind(p_kind resource_kind) returns text
  language sql immutable as $$
  select case when p_kind in ('video', 'audio') then 'video' else 'photography' end
$$;

-- Internal: may families and students see this resource as far as the
-- children in it are concerned? (Assignment and the visible_to_* flags are
-- checked separately.) Definer so it can read consent the caller cannot.
create or replace function app.resource_family_visible(p_resource uuid) returns boolean
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare r record; named int;
begin
  select id, kind, shows_children, no_identifiable_children into r from resource where id = p_resource;
  if r.id is null then return false; end if;
  if not r.shows_children then return true; end if;
  select count(*) into named from resource_child rc where rc.resource_id = p_resource;
  if named = 0 then return r.no_identifiable_children; end if;
  return not exists (
    select 1 from resource_child rc
     where rc.resource_id = p_resource
       and coalesce((select e.granted from app.consent_effective(rc.student_id, app.media_consent_kind(r.kind)) e), false) is not true);
end $$;

-- For staff screens: how many named, how many without consent, and whether
-- families can currently see it. Nothing for anyone who is not staff.
create or replace function app.resource_child_status(p_resource uuid)
  returns table (named int, without_consent int, family_visible boolean, consent_kind text, needs_names boolean)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare r record;
begin
  select id, studio_id, kind, shows_children, no_identifiable_children into r
    from resource where id = p_resource and deleted_at is null;
  if r.id is null or not app.is_staff(r.studio_id) then return; end if;
  consent_kind := app.media_consent_kind(r.kind);
  select count(*)::int,
         count(*) filter (where coalesce((select e.granted from app.consent_effective(rc.student_id, consent_kind) e), false) is not true)::int
    into named, without_consent
    from resource_child rc where rc.resource_id = p_resource;
  family_visible := app.resource_family_visible(p_resource);
  needs_names := r.shows_children and named = 0 and not r.no_identifiable_children;
  return next;
end $$;

-- ── Resources reaching a student, now consent-aware ───────────────────────
-- As 0010, with two changes: media showing children is never "studio-wide"
-- for families, and it is dropped unless every named child has consent.
create or replace function app.resource_ids_for_student(p_student uuid) returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select x.id from (
    select r.id from resource r
     where r.deleted_at is null and not r.shows_children
       and not exists (select 1 from resource_assignment a
                        where a.resource_id = r.id and a.deleted_at is null)
    union
    select a.resource_id from resource_assignment a
     where a.deleted_at is null and (
       a.scope = 'studio'
       or (a.scope = 'student' and a.student_id = p_student)
       or (a.scope = 'class' and a.class_id in (
             select e.class_id from enrolment e
              where e.student_id = p_student and e.status = 'active' and e.deleted_at is null))
       or (a.scope = 'level' and a.level_id in (
             select c.level_id from enrolment e join class c on c.id = e.class_id
              where e.student_id = p_student and e.status = 'active' and e.deleted_at is null)))
  ) x
  join resource r on r.id = x.id and r.deleted_at is null
  where not r.shows_children
     or (app.resource_family_visible(r.id)
         and exists (select 1 from resource_assignment a
                      where a.resource_id = r.id and a.deleted_at is null and a.scope <> 'studio'
                        and (a.scope <> 'student' or a.student_id = p_student)
                        and (a.scope <> 'class' or a.class_id in (
                              select e.class_id from enrolment e
                               where e.student_id = p_student and e.status = 'active' and e.deleted_at is null))
                        and (a.scope <> 'level' or a.level_id in (
                              select c.level_id from enrolment e join class c on c.id = e.class_id
                               where e.student_id = p_student and e.status = 'active' and e.deleted_at is null))))
$$;

-- ── Teachers: their classes (taught or covered), their pupils, their own ──
-- Cover counts from the day before to a fortnight ahead, so a covering
-- teacher can watch the routine before the class, not only on the day.
create or replace function app.teacher_library_class_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select app.teacher_class_ids()
  union
  select cs.class_id from class_session cs
    join staff_member s on s.id = cs.teacher_id
   where s.user_id = auth.uid() and s.deleted_at is null and cs.deleted_at is null
     and cs.status <> 'cancelled'
     and cs.starts_at between now() - interval '1 day' and now() + interval '14 days'
     and app.in_scope(cs.studio_id)
$$;

create or replace function app.teacher_resource_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select a.resource_id from resource_assignment a
   where a.deleted_at is null and (
     (a.scope = 'class' and a.class_id in (select app.teacher_library_class_ids()))
     or (a.scope = 'level' and a.level_id in (select c.level_id from class c
                                               where c.id in (select app.teacher_library_class_ids())))
     or (a.scope = 'student' and a.student_id in (select app.teacher_student_ids())))
$$;

-- Was: any teacher reads everything (0010).
drop policy if exists resource_teacher_read on resource;
create policy resource_teacher_read on resource for select
  using (deleted_at is null and app.has_role(studio_id, 'teacher')
         and (created_by = auth.uid() or for_all_staff
              or id in (select app.teacher_resource_ids())));

-- Families and students: as 0010, plus the children-in-it check. The function
-- already applies it; repeating it here keeps the rule visible in the policy.
drop policy if exists resource_student_read on resource;
create policy resource_student_read on resource for select
  using (deleted_at is null and visible_to_students
         and (not shows_children or app.resource_family_visible(id))
         and id in (select app.resource_ids_for_student(app.student_self_id())));
drop policy if exists resource_guardian_read on resource;
create policy resource_guardian_read on resource for select
  using (deleted_at is null and visible_to_guardians
         and (not shows_children or app.resource_family_visible(id))
         and exists (select 1 from unnest(array(select app.guardian_student_ids())) as g(sid)
                      where id in (select app.resource_ids_for_student(g.sid))));

-- Assignments are visible exactly when their resource is (the EXISTS runs
-- under the caller's own policies on resource). A family never learns which
-- other child something was pinned to.
drop policy if exists assignment_read on resource_assignment;
create policy assignment_read on resource_assignment for select
  using (deleted_at is null and studio_id in (select app.studio_ids())
         and exists (select 1 from resource r where r.id = resource_assignment.resource_id)
         and (scope <> 'student' or app.is_staff(studio_id)
              or student_id = app.student_self_id()
              or student_id in (select app.guardian_student_ids())));

-- ── Naming the children in a piece of media ────────────────────────────────
create policy resource_child_admin on resource_child for all
  using (app.is_admin(studio_id)) with check (app.is_admin(studio_id));
create policy resource_child_teacher_read on resource_child for select
  using (app.has_role(studio_id, 'teacher')
         and exists (select 1 from resource r where r.id = resource_child.resource_id)
         and (student_id in (select app.teacher_student_ids())
              or exists (select 1 from resource r where r.id = resource_child.resource_id and r.created_by = auth.uid())));
create policy resource_child_teacher_write on resource_child for insert
  with check (app.has_role(studio_id, 'teacher')
              and student_id in (select app.teacher_student_ids())
              and exists (select 1 from resource r where r.id = resource_child.resource_id and r.created_by = auth.uid()));
create policy resource_child_teacher_delete on resource_child for delete
  using (app.has_role(studio_id, 'teacher')
         and exists (select 1 from resource r where r.id = resource_child.resource_id and r.created_by = auth.uid()));

create or replace function app.resource_child_guard() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not exists (select 1 from resource r where r.id = new.resource_id and r.studio_id = new.studio_id)
     or not exists (select 1 from student s where s.id = new.student_id and s.studio_id = new.studio_id) then
    raise exception 'INVALID: that child and that material are not in the same school' using errcode = 'check_violation';
  end if;
  new.added_by := coalesce(new.added_by, auth.uid());
  return new;
end $$;
drop trigger if exists resource_child_guard on resource_child;
create trigger resource_child_guard before insert on resource_child
  for each row execute function app.resource_child_guard();

-- Only the office marks something for all staff, confirms there are no
-- identifiable children, or takes back "shows children" once it is set.
-- Server jobs (no signed-in user) are trusted, as elsewhere.
create or replace function app.resource_media_guard() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare office boolean := auth.uid() is null or app.is_admin(new.studio_id);
begin
  if not office then
    if new.for_all_staff and (tg_op = 'INSERT' or not old.for_all_staff) then
      raise exception 'FORBIDDEN: only the office shares material with all staff' using errcode = 'insufficient_privilege';
    end if;
    if new.no_identifiable_children and (tg_op = 'INSERT' or not old.no_identifiable_children) then
      raise exception 'FORBIDDEN: only the office can confirm no children can be identified' using errcode = 'insufficient_privilege';
    end if;
    if tg_op = 'UPDATE' and old.shows_children and not new.shows_children then
      raise exception 'FORBIDDEN: only the office can say this no longer shows children' using errcode = 'insufficient_privilege';
    end if;
  end if;
  if tg_op = 'INSERT' or new.no_identifiable_children is distinct from old.no_identifiable_children then
    if new.no_identifiable_children then
      new.children_checked_by := auth.uid(); new.children_checked_at := now();
    elsif tg_op = 'UPDATE' then
      new.children_checked_by := null; new.children_checked_at := null;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists resource_media_guard on resource;
create trigger resource_media_guard before insert or update on resource
  for each row execute function app.resource_media_guard();

-- ── Hosted storage: the one check a private bucket's policy calls ─────────
-- SECURITY INVOKER on purpose: it reads resource_file under the caller's own
-- row level security, so "may this person fetch this object" is decided by
-- the same policies as everything above.
create or replace function app.can_read_media(p_object text) returns boolean
  language sql stable security invoker set search_path = public, app, pg_temp as $$
  select exists (select 1 from resource_file f
                  where f.object_key = p_object and f.deleted_at is null)
$$;

revoke all on function app.resource_family_visible(uuid) from public;
grant execute on function app.resource_family_visible(uuid) to authenticated, service_role;
revoke all on function app.resource_child_status(uuid), app.teacher_resource_ids(), app.teacher_library_class_ids() from public;
grant execute on function app.resource_child_status(uuid), app.teacher_resource_ids(), app.teacher_library_class_ids(),
  app.can_read_media(text), app.media_consent_kind(resource_kind) to authenticated, service_role;

-- ── 0058_retention_fixes.sql ──────────────────────────────────────────────
-- Retention fixes from the draft retention policy and DPIA (docs/compliance).
--
-- 1. A legal hold, an open concern or a kept concern protects ALL of a child's
--    data: the medical record, support note and attendance as well as the
--    details anonymised at the end. (Before, medical went before the check.)
-- 2. Soft-deleted children, and soft-deleted medical, emergency and consent
--    rows, are no longer skipped: once their period passes they are purged.
-- 3. A legal hold on a single concern, so concerns about adults and staff
--    (no child to hold) can be kept too. Lead and owner only, logged.
-- 4. Deleting a concern keeps its access-log rows, detached and marked, for
--    the audit-log period.
-- 5. Periods for messages, attendance, support notes, staff records and
--    checks after a member of staff leaves, audit and access logs, and the
--    lead's shared-care note. Defaults are deliberately long; the owner sets
--    them, with their data protection adviser.
-- 6. A monthly automatic preview from app.tick that tells the owner what is
--    due, and an opt-in setting to apply it 14 days later. Every automatic
--    run is in the audit log.
--
-- Media (resource, resource_file) is not touched here: it follows 0057.

-- ── Settings ────────────────────────────────────────────────────────────────
alter table retention_policy
  add column message_months    smallint not null default 36 check (message_months between 6 and 120),
  add column attendance_months smallint not null default 72 check (attendance_months between 12 and 240),
  add column support_months    smallint not null default 12 check (support_months between 1 and 120),
  add column staff_months      smallint not null default 72 check (staff_months between 12 and 240),
  add column staff_check_months smallint not null default 12 check (staff_check_months between 6 and 120),
  add column audit_months      smallint not null default 72 check (audit_months between 24 and 240),
  add column dsl_note_months   smallint not null default 72 check (dsl_note_months between 12 and 300),
  add column auto_apply        boolean not null default false,
  -- The latest automatic preview: when, how many, and exactly which items, so
  -- an automatic apply never does more than the owner was shown.
  add column auto_preview_at    timestamptz,
  add column auto_preview_count integer,
  add column auto_preview_items text[],
  add column auto_applied_at    timestamptz;

-- When a member of staff left: stamped when they are made inactive or
-- removed (updated_at moves with every edit, so it cannot start a clock).
alter table staff_member add column left_at timestamptz;
update staff_member set left_at = coalesce(deleted_at, updated_at) where status = 'inactive' or deleted_at is not null;
create or replace function app.staff_left_stamp() returns trigger
  language plpgsql as $$
begin
  if new.status = 'active' and new.deleted_at is null then
    new.left_at := null;                                   -- back on the staff
  elsif new.left_at is null or (old.status = 'active' and old.deleted_at is null and new.left_at is not distinct from old.left_at) then
    new.left_at := now();                                  -- leaving now, unless a date was given
  end if;
  return new;
end $$;
create trigger staff_left_stamp before update of status, deleted_at, left_at on staff_member
  for each row execute function app.staff_left_stamp();
create or replace function app.staff_left_insert() returns trigger
  language plpgsql as $$
begin
  if (new.status = 'inactive' or new.deleted_at is not null) and new.left_at is null then new.left_at := now(); end if;
  return new;
end $$;
create trigger staff_left_insert before insert on staff_member for each row execute function app.staff_left_insert();

-- ── 3. A hold on one concern ───────────────────────────────────────────────
create table safeguarding_concern_hold (
  concern_id  uuid primary key references safeguarding_concern(id) on delete cascade,
  studio_id   uuid not null references studio(id) on delete cascade,
  reason      text not null check (length(btrim(reason)) >= 3),
  set_by      uuid references user_account(id) on delete set null,
  set_at      timestamptz not null default now()
);
alter table safeguarding_concern_hold enable row level security; alter table safeguarding_concern_hold force row level security;
grant all on safeguarding_concern_hold to service_role;

create or replace function app.set_concern_hold(p_concern uuid, p_reason text) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select studio_id into sid from safeguarding_concern where id = p_concern;
  if sid is null or not app.can_read_concern(p_concern) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner set a hold' using errcode = 'insufficient_privilege';
  end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'INVALID: say why the concern is held' using errcode = 'check_violation';
  end if;
  insert into safeguarding_concern_hold (concern_id, studio_id, reason, set_by) values (p_concern, sid, btrim(p_reason), auth.uid())
  on conflict (concern_id) do update set reason = excluded.reason, set_by = excluded.set_by, set_at = now();
  insert into safeguarding_access (studio_id, user_id, concern_id, what) values (sid, auth.uid(), p_concern, 'placed a legal hold on the concern');
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'update', 'safeguarding_concern_hold', p_concern, 'Legal hold placed on a concern');
end $$;

create or replace function app.release_concern_hold(p_concern uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select studio_id into sid from safeguarding_concern_hold where concern_id = p_concern;
  if sid is null then return; end if;
  if not app.can_read_concern(p_concern) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner release a hold' using errcode = 'insufficient_privilege';
  end if;
  delete from safeguarding_concern_hold where concern_id = p_concern;
  insert into safeguarding_access (studio_id, user_id, concern_id, what) values (sid, auth.uid(), p_concern, 'released the legal hold on the concern');
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'update', 'safeguarding_concern_hold', p_concern, 'Legal hold on a concern released');
end $$;

-- Held concerns the caller may read (an allegation stays hidden from its subject).
create or replace function app.concern_holds(p_studio uuid)
  returns table (concern_id uuid, reason text, set_by text, set_at timestamptz)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_safeguarding_lead(p_studio) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner see holds' using errcode = 'insufficient_privilege';
  end if;
  return query select h.concern_id, h.reason, coalesce(u.full_name, 'Unknown'), h.set_at
    from safeguarding_concern_hold h left join user_account u on u.id = h.set_by
   where h.studio_id = p_studio and app.can_read_concern(h.concern_id) order by h.set_at desc;
end $$;

-- As 0047, plus a hold on any of the child's concerns.
create or replace function app.retention_hold_reason(p_student uuid, p_concern_months smallint) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select case
    when exists (select 1 from safeguarding_hold h where h.student_id = p_student) then 'Legal hold set by the safeguarding lead'
    when exists (select 1 from safeguarding_concern_hold h join safeguarding_concern c on c.id = h.concern_id
                  where c.student_id = p_student) then 'Legal hold on a safeguarding concern'
    when exists (select 1 from safeguarding_concern c where c.student_id = p_student and c.status <> 'closed') then 'Safeguarding concern still open'
    when exists (select 1 from safeguarding_concern c where c.student_id = p_student and c.status = 'closed'
                   and (p_concern_months is null or c.updated_at >= now() - make_interval(months => p_concern_months)))
      then 'Safeguarding record still kept'
  end;
$$;

-- ── 4. Access-log rows outlive the concern ─────────────────────────────────
alter table safeguarding_access
  add column deleted_concern_id uuid,
  add column detached_at        timestamptz,
  add column retention_note     text,
  -- The member of staff a deleted allegation was about: still never shown
  -- the rows, as while the concern existed.
  add column concern_subject_user uuid;
do $$ declare c text; begin
  for c in select conname from pg_constraint where conrelid = 'safeguarding_access'::regclass and contype = 'f'
              and pg_get_constraintdef(oid) like '%safeguarding_concern%' loop
    execute format('alter table safeguarding_access drop constraint %I', c);
  end loop;
end $$;
alter table safeguarding_access add constraint safeguarding_access_concern_id_fkey
  foreign key (concern_id) references safeguarding_concern(id) on delete set null;

-- As 0047, with detached rows shown with their marker and the deleted
-- concern's id.
create or replace function app.safeguarding_access_log(p_studio uuid)
  returns table (who text, what text, concern uuid, at timestamptz)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_safeguarding_lead(p_studio) then
    raise exception 'FORBIDDEN: only the owner and the safeguarding lead review who has read the log' using errcode = 'insufficient_privilege';
  end if;
  return query select coalesce(u.full_name, 'Unknown'),
                      a.what || coalesce(' (' || a.retention_note || ')', ''),
                      coalesce(a.concern_id, a.deleted_concern_id), a.at
    from safeguarding_access a left join user_account u on u.id = a.user_id
   where a.studio_id = p_studio
     and (a.concern_id is null or app.can_read_concern(a.concern_id))
     and (a.concern_subject_user is null or a.concern_subject_user is distinct from auth.uid())
   order by a.at desc, a.id desc limit 500;
end $$;

-- ── The run ────────────────────────────────────────────────────────────────
-- When a child's clock starts: the leaving date, or for a soft-deleted child
-- the later of that and the deletion.
create or replace function app.retention_left_on(p_student uuid) returns date
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select case when s.deleted_at is null then app.leaver_since(s.id)
              else greatest(app.leaver_since(s.id), s.deleted_at::date) end
    from student s where s.id = p_student;
$$;

create or replace function app.retention_key(p_step text, p_id uuid) returns text
  language sql immutable as $$ select p_step || ':' || coalesce(p_id::text, '-') $$;

-- Internal: the whole run, with no caller check. p_only limits it to items
-- from an earlier preview (keys from app.retention_key); p_as_of is when that
-- preview was made, for the log periods.
create or replace function app.retention_run(p_studio uuid, p_apply boolean, p_only text[] default null,
                                             p_as_of timestamptz default now())
  returns table (step text, student_id uuid, who text, left_on date, reason text, entity_id uuid)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare pol retention_policy; r record; held text; n int;
        d_med boolean; d_anon boolean; d_sup boolean; d_att boolean;
        med_cut date; pers_cut date; sup_cut date; att_cut date;
begin
  select * into pol from retention_policy rp where rp.studio_id = p_studio;
  if pol.studio_id is null then return; end if;
  med_cut  := current_date - make_interval(months => pol.medical_months);
  pers_cut := current_date - make_interval(months => pol.personal_months);
  sup_cut  := current_date - make_interval(months => pol.support_months);
  att_cut  := current_date - make_interval(months => pol.attendance_months);

  -- Children, including soft-deleted ones.
  for r in select s.id, s.first_name || ' ' || s.last_name as name, app.retention_left_on(s.id) as since,
                  exists (select 1 from medical_record m where m.student_id = s.id) as has_medical,
                  exists (select 1 from student_support_note sn where sn.student_id = s.id) as has_support,
                  (exists (select 1 from attendance_record a where a.student_id = s.id)
                   or exists (select 1 from absence_report a where a.student_id = s.id)
                   or exists (select 1 from attendance_history a where a.student_id = s.id)
                   or exists (select 1 from makeup_offer a where a.student_id = s.id)) as has_attendance,
                  (exists (select 1 from medical_record m where m.student_id = s.id and m.deleted_at < now() - make_interval(months => pol.medical_months))
                   or exists (select 1 from emergency_contact x where x.student_id = s.id and x.deleted_at < now() - make_interval(months => pol.personal_months))
                   or exists (select 1 from consent_record x where x.student_id = s.id and x.deleted_at < now() - make_interval(months => pol.personal_months)))
                    as old_deleted_rows,
                  s.first_name = 'Former' as anonymised
             from student s join family f on f.id = s.family_id
            where s.studio_id = p_studio and not f.is_prospect loop
    student_id := r.id; who := r.name; left_on := r.since; entity_id := r.id; reason := null;
    if r.since is null then
      -- Still coming: only rows the office soft-deleted long ago.
      continue when not r.old_deleted_rows;
      held := app.retention_hold_reason(r.id, pol.concern_months);
      if held is not null then step := 'held'; reason := held; return next; continue; end if;
      step := 'purge';
      continue when p_only is not null and not app.retention_key(step, r.id) = any(p_only);
      return next;
      if p_apply then
        delete from medical_record m where m.student_id = r.id and m.deleted_at < now() - make_interval(months => pol.medical_months);
        delete from emergency_contact x where x.student_id = r.id and x.deleted_at < now() - make_interval(months => pol.personal_months);
        delete from consent_record x where x.student_id = r.id and x.deleted_at < now() - make_interval(months => pol.personal_months);
        insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
        values (p_studio, auth.uid(), 'retention', 'student', r.id, 'Deleted records removed for good');
      end if;
      continue;
    end if;
    d_med  := r.has_medical and r.since < med_cut;
    d_anon := not r.anonymised and r.since < pers_cut;
    d_sup  := r.has_support and r.since < sup_cut;
    d_att  := r.has_attendance and r.since < att_cut;
    continue when not (d_med or d_anon or d_sup or d_att);
    -- A hold keeps everything about the child, the medical record included.
    held := app.retention_hold_reason(r.id, pol.concern_months);
    if held is not null then step := 'held'; reason := held; return next; continue; end if;

    if d_med and (p_only is null or app.retention_key('medical', r.id) = any(p_only)) then
      step := 'medical'; return next;
      if p_apply then
        delete from medical_record m where m.student_id = r.id;
        insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
        values (p_studio, auth.uid(), 'retention', 'medical_record', r.id, 'Medical record deleted: left ' || r.since);
      end if;
    end if;
    if d_anon and (p_only is null or app.retention_key('anonymise', r.id) = any(p_only)) then
      step := 'anonymise'; return next;
      if p_apply then
        delete from emergency_contact x where x.student_id = r.id;
        delete from consent_record x where x.student_id = r.id;
        delete from student_reflection x where x.student_id = r.id;
        delete from welfare_watch x where x.student_id = r.id;
        update feedback_note set private_note = null, going_well = null, work_on = null where feedback_note.student_id = r.id;
        update student set first_name = 'Former', last_name = 'student',
               date_of_birth = make_date(extract(year from date_of_birth)::int, 1, 1), user_id = null, login_enabled = false,
               updated_at = now() where id = r.id;
        insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
        values (p_studio, auth.uid(), 'retention', 'student', r.id, 'Details anonymised: left ' || r.since);
      end if;
    end if;
    if d_sup and (p_only is null or app.retention_key('support', r.id) = any(p_only)) then
      step := 'support'; return next;
      if p_apply then
        delete from student_support_note x where x.student_id = r.id;
        insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
        values (p_studio, auth.uid(), 'retention', 'student_support_note', r.id, 'Support note deleted: left ' || r.since);
      end if;
    end if;
    if d_att and (p_only is null or app.retention_key('attendance', r.id) = any(p_only)) then
      step := 'attendance'; return next;
      if p_apply then
        delete from attendance_record x where x.student_id = r.id;
        delete from absence_report x where x.student_id = r.id;
        delete from attendance_history x where x.student_id = r.id;
        delete from makeup_offer x where x.student_id = r.id;
        insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
        values (p_studio, auth.uid(), 'retention', 'attendance_record', r.id, 'Attendance deleted: left ' || r.since);
      end if;
    end if;
  end loop;
  student_id := null; reason := null;

  -- Enquiries and prospect families, as 0047.
  for r in select e.id, e.child_name, e.contact_name, greatest(e.updated_at, (select max(cs.starts_at) from trial t
                  join class_session cs on cs.id = t.session_id where t.enquiry_id = e.id))::date last_seen
             from enquiry e where e.studio_id = p_studio and e.deleted_at is null and e.stage <> 'enrolled' loop
    continue when r.last_seen >= current_date - pol.prospect_days;
    continue when p_only is not null and not app.retention_key('prospect', r.id) = any(p_only);
    step := 'prospect'; who := coalesce(r.child_name, r.contact_name); left_on := r.last_seen; entity_id := r.id; return next;
    if p_apply then
      delete from enquiry where id = r.id;
      insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
      values (p_studio, auth.uid(), 'retention', 'enquiry', r.id, 'Enquiry removed: no activity since ' || r.last_seen);
    end if;
  end loop;
  for r in select f.id, f.name, f.created_at::date made from family f
            where f.studio_id = p_studio and f.deleted_at is null and f.is_prospect
              and f.created_at < now() - make_interval(days => pol.prospect_days)
              and not exists (select 1 from student s join trial t on t.student_id = s.id join class_session cs on cs.id = t.session_id
                               where s.family_id = f.id and cs.starts_at > now() - make_interval(days => pol.prospect_days))
              and not exists (select 1 from invoice i where i.family_id = f.id and i.deleted_at is null)
              and not exists (select 1 from student s where s.family_id = f.id
                                and app.retention_hold_reason(s.id, pol.concern_months) is not null) loop
    continue when p_only is not null and not app.retention_key('prospect', r.id) = any(p_only);
    step := 'prospect'; who := r.name; left_on := r.made; entity_id := r.id; return next;
    if p_apply then
      delete from emergency_contact where emergency_contact.student_id in (select id from student where family_id = r.id);
      delete from medical_record where medical_record.student_id in (select id from student where family_id = r.id);
      update student set first_name = 'Former', last_name = 'prospect', date_of_birth = make_date(extract(year from date_of_birth)::int, 1, 1),
             deleted_at = now() where family_id = r.id;
      update guardian set full_name = 'Former prospect', email = null, phone = null, user_id = null, deleted_at = now() where family_id = r.id;
      update family set name = 'Former prospect', address_line1 = null, address_line2 = null, city = null, postcode = null,
             notes = null, deleted_at = now() where id = r.id;
      insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
      values (p_studio, auth.uid(), 'retention', 'family', r.id, 'Prospect record removed');
    end if;
  end loop;

  -- Families once every child, soft-deleted ones included, is anonymised.
  for r in select f.id, f.name, (select max(coalesce(i.issued_on, i.created_at::date)) from invoice i where i.family_id = f.id) last_inv
             from family f where f.studio_id = p_studio and f.deleted_at is null and not f.is_prospect and f.name <> 'Former family'
              and exists (select 1 from student s where s.family_id = f.id)
              and not exists (select 1 from student s where s.family_id = f.id and s.first_name <> 'Former') loop
    continue when r.last_inv is not null and r.last_inv >= current_date - make_interval(months => pol.financial_months);
    continue when p_only is not null and not app.retention_key('financial', r.id) = any(p_only);
    step := 'financial'; who := r.name; left_on := r.last_inv; entity_id := r.id; return next;
    if p_apply then
      update guardian set full_name = 'Former guardian', email = null, phone = null, user_id = null where family_id = r.id;
      update family set name = 'Former family', address_line1 = null, address_line2 = null, city = null, postcode = null, notes = null
       where id = r.id;
      insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
      values (p_studio, auth.uid(), 'retention', 'family', r.id, 'Family details anonymised; invoices kept');
    end if;
  end loop;

  -- The lead's shared-care note, once every child in the family has been gone
  -- for the period.
  for r in select ga.guardian_id, g.full_name, g.family_id,
                  (select max(app.retention_left_on(s.id)) from student s where s.family_id = g.family_id) last_left,
                  exists (select 1 from student s where s.family_id = g.family_id and app.retention_left_on(s.id) is null) still_here,
                  (select app.retention_hold_reason(s.id, pol.concern_months) from student s where s.family_id = g.family_id
                     and app.retention_hold_reason(s.id, pol.concern_months) is not null limit 1) hold
             from guardian_access ga join guardian g on g.id = ga.guardian_id
            where ga.studio_id = p_studio and ga.dsl_note is not null loop
    continue when r.still_here or r.last_left is null
               or r.last_left >= current_date - make_interval(months => pol.dsl_note_months);
    who := 'Shared-care note for ' || r.full_name; left_on := r.last_left; entity_id := r.guardian_id;
    if r.hold is not null then step := 'held'; reason := r.hold; return next; reason := null; continue; end if;
    continue when p_only is not null and not app.retention_key('dsl_note', r.guardian_id) = any(p_only);
    step := 'dsl_note'; return next;
    if p_apply then
      update guardian_access set dsl_note = null, updated_at = now() where guardian_id = r.guardian_id;
      insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
      values (p_studio, auth.uid(), 'retention', 'guardian_access', r.guardian_id, 'Shared-care note cleared: family left ' || r.last_left);
    end if;
  end loop;

  -- Messages older than the period, per family conversation (class notices
  -- and announcements together). A family with a held child keeps them.
  for r in select c.family_id, max(f.name) fname, count(*)::int n, max(c.sent_at)::date last_sent
             from communication c left join family f on f.id = c.family_id
            where c.studio_id = p_studio and c.sent_at < now() - make_interval(months => pol.message_months)
            group by c.family_id loop
    who := case when r.family_id is null then 'Class notices and announcements' else 'Messages with ' || coalesce(r.fname, 'a family') end
           || ' (' || r.n || ')';
    left_on := r.last_sent; entity_id := r.family_id;
    held := case when r.family_id is null then null else
              (select app.retention_hold_reason(s.id, pol.concern_months) from student s where s.family_id = r.family_id
                 and app.retention_hold_reason(s.id, pol.concern_months) is not null limit 1) end;
    if held is not null then step := 'held'; reason := held; return next; reason := null; continue; end if;
    continue when p_only is not null and not app.retention_key('messages', r.family_id) = any(p_only);
    step := 'messages'; return next;
    if p_apply then
      delete from communication c where c.studio_id = p_studio and c.family_id is not distinct from r.family_id
         and c.sent_at < now() - make_interval(months => pol.message_months);
      insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
      values (p_studio, auth.uid(), 'retention', 'communication', r.family_id, r.n || ' messages deleted: sent before ' || r.last_sent);
    end if;
  end loop;

  -- Staff who have left (inactive or removed, with no staff login left):
  -- certificate references and notes cleared first, the record anonymised
  -- and the checks deleted later. Anyone a concern is about is kept while
  -- that concern is.
  for r in select sm.id, sm.display_name, coalesce(sm.left_at, sm.deleted_at, sm.updated_at)::date gone,
                  exists (select 1 from staff_check k where k.staff_id = sm.id and (k.reference is not null or k.note is not null)) has_ref,
                  exists (select 1 from safeguarding_concern c where c.subject_staff_id = sm.id) has_concern
             from staff_member sm
            where sm.studio_id = p_studio and (sm.status = 'inactive' or sm.deleted_at is not null) and sm.display_name <> 'Former staff'
              and not exists (select 1 from membership m where m.studio_id = p_studio and m.user_id = sm.user_id
                                and m.deleted_at is null and m.role in ('owner', 'admin', 'teacher')) loop
    who := r.display_name; left_on := r.gone; entity_id := r.id;
    d_anon := r.gone < current_date - make_interval(months => pol.staff_months);
    d_sup  := r.has_ref and r.gone < current_date - make_interval(months => pol.staff_check_months);
    continue when not (d_anon or d_sup);
    if r.has_concern then
      step := 'held'; reason := 'Safeguarding record about this member of staff still kept'; return next; reason := null; continue;
    end if;
    if d_anon then
      continue when p_only is not null and not app.retention_key('staff', r.id) = any(p_only);
      step := 'staff'; return next;
      if p_apply then
        delete from staff_check where staff_id = r.id;
        update staff_member set display_name = 'Former staff', email = null, phone = null, bio = null, user_id = null,
               dbs_checked_on = null where id = r.id;
        insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
        values (p_studio, auth.uid(), 'retention', 'staff_member', r.id, 'Staff record anonymised: left ' || r.gone);
      end if;
    else
      continue when p_only is not null and not app.retention_key('staff_check', r.id) = any(p_only);
      step := 'staff_check'; return next;
      if p_apply then
        update staff_check set reference = null, note = null where staff_id = r.id;
        insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
        values (p_studio, auth.uid(), 'retention', 'staff_check', r.id, 'Check references cleared: left ' || r.gone);
      end if;
    end if;
  end loop;

  -- Closed concerns, if the school set a period. A hold on the child or on
  -- the concern keeps it. Its access-log rows stay, detached and marked.
  if pol.concern_months is not null then
    for r in select c.id, c.updated_at::date closed, sm.user_id subject_user from safeguarding_concern c
               left join staff_member sm on sm.id = c.subject_staff_id
              where c.studio_id = p_studio and c.status = 'closed'
                and c.updated_at < now() - make_interval(months => pol.concern_months)
                and not exists (select 1 from safeguarding_hold h where h.student_id = c.student_id)
                and not exists (select 1 from safeguarding_concern_hold h where h.concern_id = c.id) loop
      continue when p_only is not null and not app.retention_key('concern', r.id) = any(p_only);
      step := 'concern'; who := 'Closed concern'; left_on := r.closed; entity_id := r.id; return next;
      if p_apply then
        update safeguarding_access set deleted_concern_id = r.id, concern_id = null, detached_at = now(),
               concern_subject_user = r.subject_user,
               retention_note = 'concern deleted under retention on ' || to_char(current_date, 'FMDD FMMonth YYYY')
         where concern_id = r.id;
        delete from safeguarding_concern where id = r.id;
        insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
        values (p_studio, auth.uid(), 'retention', 'safeguarding_concern', r.id, 'Closed concern deleted: closed ' || r.closed);
      end if;
    end loop;
  end if;

  -- Logs older than the period. Rows about a held child, a concern that is
  -- still kept or a member of staff a concern is about stay.
  who := null; left_on := (p_as_of - make_interval(months => pol.audit_months))::date; entity_id := null;
  select count(*)::int into n from audit_log a
   where a.studio_id = p_studio and a.at < p_as_of - make_interval(months => pol.audit_months)
     and not exists (select 1 from student s where s.id = a.entity_id and app.retention_hold_reason(s.id, pol.concern_months) is not null)
     and not exists (select 1 from safeguarding_concern c where c.id = a.entity_id or c.subject_staff_id = a.entity_id);
  if n > 0 and (p_only is null or app.retention_key('audit', null) = any(p_only)) then
    step := 'audit'; who := n || ' audit log entr' || case when n = 1 then 'y' else 'ies' end; return next;
    if p_apply then
      delete from audit_log a
       where a.studio_id = p_studio and a.at < p_as_of - make_interval(months => pol.audit_months)
         and not exists (select 1 from student s where s.id = a.entity_id and app.retention_hold_reason(s.id, pol.concern_months) is not null)
         and not exists (select 1 from safeguarding_concern c where c.id = a.entity_id or c.subject_staff_id = a.entity_id);
      insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
      values (p_studio, auth.uid(), 'retention', 'audit_log', null, n || ' audit log entries deleted: older than ' || left_on);
    end if;
  end if;
  -- Access-log rows still attached to a concern stay with it; detached rows
  -- are counted from when their concern was deleted.
  select count(*)::int into n from safeguarding_access a
   where a.studio_id = p_studio and a.concern_id is null
     and coalesce(a.detached_at, a.at) < p_as_of - make_interval(months => pol.audit_months);
  if n > 0 and (p_only is null or app.retention_key('access_log', null) = any(p_only)) then
    step := 'access_log'; who := n || ' safeguarding access log entr' || case when n = 1 then 'y' else 'ies' end; return next;
    if p_apply then
      delete from safeguarding_access a
       where a.studio_id = p_studio and a.concern_id is null
         and coalesce(a.detached_at, a.at) < p_as_of - make_interval(months => pol.audit_months);
      insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
      values (p_studio, auth.uid(), 'retention', 'safeguarding_access', null, n || ' access log entries deleted: older than ' || left_on);
    end if;
  end if;

  if p_apply then update retention_policy set last_run_at = now() where retention_policy.studio_id = p_studio; end if;
end $$;

-- The owner's preview and run. entity_id is new; the rest is as 0047.
drop function if exists app.apply_retention(uuid, boolean);
create function app.apply_retention(p_studio uuid, p_apply boolean default false)
  returns table (step text, student_id uuid, who text, left_on date, reason text, entity_id uuid)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.has_role(p_studio, 'owner') then
    raise exception 'FORBIDDEN: only the owner runs data retention' using errcode = 'insufficient_privilege';
  end if;
  return query select * from app.retention_run(p_studio, p_apply);
end $$;

-- ── 6. Monthly preview, and an opt-in automatic apply ──────────────────────
-- Called by app.tick for each school. Once a month it previews and tells the
-- owner what is due. With auto_apply on, it applies exactly the previewed
-- items (those still due) 14 days later. Every run is in the audit log.
create or replace function app.retention_tick(p_studio uuid) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare pol retention_policy; n int; items text[]; u uuid; title text; body text;
begin
  select * into pol from retention_policy where studio_id = p_studio for update;
  if pol.studio_id is null then return null; end if;

  if pol.auto_apply and pol.auto_preview_at is not null and pol.auto_applied_at is null
     and pol.auto_preview_at <= now() - interval '14 days' then
    if coalesce(array_length(pol.auto_preview_items, 1), 0) > 0 then
      select count(*)::int into n from app.retention_run(p_studio, true, pol.auto_preview_items, pol.auto_preview_at) x where x.step <> 'held';
    else
      n := 0;
    end if;
    update retention_policy set auto_applied_at = now(), last_run_at = case when n > 0 then now() else last_run_at end
     where studio_id = p_studio;
    insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
    values (p_studio, null, 'retention', 'retention_policy', p_studio,
            'Automatic retention applied: ' || n || ' change' || case when n = 1 then '' else 's' end
            || ' from the preview of ' || to_char(pol.auto_preview_at, 'FMDD FMMonth YYYY'));
    if n > 0 then
      for u in select m.user_id from membership m where m.studio_id = p_studio and m.role = 'owner' and m.deleted_at is null loop
        perform app.notify_user(p_studio, u, 'retention_applied',
          n || case when n = 1 then ' record was' else ' records were' end || ' handled under your retention policy',
          'Applied automatically, 14 days after the preview. Each change is in the audit log.', '/account');
      end loop;
    end if;
    return 'applied';
  end if;

  if pol.auto_preview_at is null or pol.auto_preview_at <= now() - interval '1 month' then
    select coalesce(array_agg(app.retention_key(x.step, x.entity_id)), '{}'), count(*)::int into items, n
      from app.retention_run(p_studio, false) x where x.step <> 'held';
    update retention_policy set auto_preview_at = now(), auto_preview_count = n, auto_preview_items = items, auto_applied_at = null
     where studio_id = p_studio;
    insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
    values (p_studio, null, 'retention', 'retention_policy', p_studio,
            'Automatic retention preview: ' || n || ' record' || case when n = 1 then '' else 's' end || ' due');
    if n > 0 then
      title := n || case when n = 1 then ' record is' else ' records are' end || ' due under your retention policy — review and apply';
      body := case when pol.auto_apply
                   then 'They will be applied automatically on ' || to_char(now() + interval '14 days', 'FMDD FMMonth YYYY')
                        || ' unless you apply them first or turn that off.'
                   else 'Review them under Keeping data on your account page, then apply.' end;
      for u in select m.user_id from membership m where m.studio_id = p_studio and m.role = 'owner' and m.deleted_at is null loop
        perform app.notify_user(p_studio, u, 'retention_due', title, body, '/account');
      end loop;
    end if;
    return 'preview';
  end if;
  return null;
end $$;

-- As 0052, plus retention.
create or replace function app.tick() returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s record; auto int := 0; released int := 0; checks int := 0; holds int; digests int;
        due int := 0; offers int := 0; n int; moves int := 0; ret int := 0;
begin
  holds := app.expire_held_drop_ins();
  for s in select id from studio where deleted_at is null and app.studio_writable(id) loop
    auto := auto + coalesce(app.run_automations(s.id), 0);
    released := released + app.release_scheduled(s.id);
    checks := checks + app.remind_staff_checks(s.id);
    perform app.award_event_milestones(s.id);
    -- Waiting-list offers past their expiry go to the next family (UR-19).
    begin
      n := app.expire_waitlist_offers(s.id);
      offers := offers + coalesce(n, 0);
    exception when others then null;   -- one school's data must not stop the rest
    end;
    -- Planned class moves whose day has come (UR-52).
    begin
      moves := moves + coalesce(app.complete_class_moves(s.id), 0);
    exception when others then null;
    end;
    due := due + coalesce(app.notify_invoices_due(s.id), 0);
    -- Monthly retention preview, and the opt-in automatic apply.
    begin
      if app.retention_tick(s.id) is not null then ret := ret + 1; end if;
    exception when others then null;
    end;
  end loop;
  digests := app.send_digests();
  return jsonb_build_object('automations', auto, 'released', released, 'staff_checks', checks,
                            'holds_lapsed', holds, 'digests', digests, 'invoices_due', due,
                            'offers_expired', offers, 'moves', moves, 'retention', ret, 'at', now());
end $$;

revoke all on function app.retention_run(uuid, boolean, text[], timestamptz), app.retention_tick(uuid),
  app.retention_left_on(uuid), app.retention_key(text, uuid), app.retention_hold_reason(uuid, smallint),
  app.apply_retention(uuid, boolean), app.set_concern_hold(uuid, text), app.release_concern_hold(uuid),
  app.concern_holds(uuid) from public;
revoke all on function app.retention_run(uuid, boolean, text[], timestamptz), app.retention_tick(uuid) from authenticated, anon;
grant execute on function app.retention_run(uuid, boolean, text[], timestamptz), app.retention_tick(uuid) to service_role;
grant execute on function app.apply_retention(uuid, boolean), app.set_concern_hold(uuid, text), app.release_concern_hold(uuid),
  app.concern_holds(uuid), app.retention_key(text, uuid) to authenticated;

-- ── 0059_media_retention.sql ──────────────────────────────────────────────
-- ============================================================================
-- 0059 · Keeping data: videos and photos that show children
-- ----------------------------------------------------------------------------
-- Material marked as showing children (0057) is deleted a set time after the
-- LAST child it names has left the school, unless any of them is held
-- (legal hold, or a safeguarding concern still kept: 0047, 0058). A single
-- child cannot be cut out of a video, so it stays while any named child is
-- still dancing here, and goes when the last one's period ends.
--
-- Material marked as showing children but naming nobody is staff-only
-- (0057); it is deleted the same period after it was added, unless the
-- office confirmed no child can be identified in it.
--
-- In the hosted version the file itself lives in private storage (0057,
-- storage-hosted.ts). Deleting the row cannot reach the bucket, so the
-- object key is queued in media_deletion for the storage worker, which
-- deletes the object and stamps done_at.
--
-- How: the whole run (0058, app.retention_run) is kept as it is under a new
-- name, and a wrapper adds this step, so the owner's preview, the manual run
-- and the monthly automatic run all include it.
-- ============================================================================

alter table retention_policy
  add column if not exists media_months smallint not null default 12 check (media_months between 1 and 120);

create table if not exists media_deletion (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  object_key  text not null,
  queued_at   timestamptz not null default now(),
  done_at     timestamptz
);
alter table media_deletion enable row level security;
alter table media_deletion force row level security;
grant select, insert, update, delete on media_deletion to service_role;

alter function app.retention_run(uuid, boolean, text[], timestamptz) rename to retention_run_core;

create or replace function app.retention_run(p_studio uuid, p_apply boolean, p_only text[] default null,
                                             p_as_of timestamptz default now())
  returns table (step text, student_id uuid, who text, left_on date, reason text, entity_id uuid)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare pol retention_policy; r record; cut date; held text;
begin
  return query select * from app.retention_run_core(p_studio, p_apply, p_only, p_as_of);

  select * into pol from retention_policy rp where rp.studio_id = p_studio;
  if pol.studio_id is null then return; end if;
  cut := current_date - make_interval(months => pol.media_months);

  for r in
    select res.id, res.title,
           (select max(app.retention_left_on(rc.student_id)) from resource_child rc where rc.resource_id = res.id) as last_left,
           (select bool_or(app.retention_left_on(rc.student_id) is null) from resource_child rc where rc.resource_id = res.id) as someone_still_here,
           exists (select 1 from resource_child rc where rc.resource_id = res.id) as names_children,
           res.created_at::date as added
      from resource res
     where res.studio_id = p_studio and res.shows_children and not res.no_identifiable_children
  loop
    -- Named children: wait for the last one to leave, then the period.
    if r.names_children then
      continue when r.someone_still_here or r.last_left is null or r.last_left >= cut;
      select app.retention_hold_reason(rc.student_id, pol.concern_months) into held
        from resource_child rc where rc.resource_id = r.id
         and app.retention_hold_reason(rc.student_id, pol.concern_months) is not null limit 1;
      if held is not null then
        step := 'held'; student_id := null; who := 'Video or photo: ' || r.title; left_on := r.last_left;
        reason := held; entity_id := r.id; return next; reason := null; held := null;
        continue;
      end if;
      left_on := r.last_left;
    else
      -- Nobody named: staff-only material, kept the same period from when it was added.
      continue when r.added >= cut;
      left_on := r.added;
    end if;

    continue when p_only is not null and not (app.retention_key('media', r.id) = any(p_only));
    step := 'media'; student_id := null; who := 'Video or photo: ' || r.title; reason := null; entity_id := r.id;
    return next;
    if p_apply then
      insert into media_deletion (studio_id, object_key)
        select p_studio, f.object_key from resource_file f where f.resource_id = r.id and f.object_key is not null;
      delete from resource where id = r.id;   -- files, assignments and named children go with it
      insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
      values (p_studio, auth.uid(), 'retention', 'resource', r.id,
              'Video or photo of children deleted: ' || case when r.names_children then 'last child left ' else 'added ' end || left_on);
    end if;
  end loop;
end $$;

revoke all on function app.retention_run_core(uuid, boolean, text[], timestamptz) from public, authenticated, anon;
revoke all on function app.retention_run(uuid, boolean, text[], timestamptz) from public, authenticated, anon;
grant execute on function app.retention_run(uuid, boolean, text[], timestamptz) to service_role;

-- ── 0060_family_round4.sql ────────────────────────────────────────────────
-- 0060 · Family screens, round 4 (round-2 panel review: U7, U4, U8, U12, F5, F8)
--
-- 1. Message privacy holds for older and imported messages too: a guardian's
--    own message is private to them however it got into the table (insert,
--    a later update, an import, or before 0046 existed). Replies inherit.
-- 2. Invitations know when the family is one adult on their own (U12).
-- 3. Booking references, add-to-calendar and a manage-booking link for trials
--    and drop-ins (F5): public confirmation and the family's own screens.
-- 4. "Your share" for split-billed guardians, and Coming up that counts only
--    this guardian's share and never shows the other payer's invoice numbers.
-- 5. Home's "Coming up" strip per child (U7) and clashes in a child's diary (U8).

-- ════════════════════════════════════════════════════════════════════════════
-- 1 · Message privacy, applied consistently
-- ════════════════════════════════════════════════════════════════════════════
-- The insert trigger (0046) only sees a row as it is inserted. Rows whose
-- sender or direction is filled in afterwards (the demo seed, imports, an
-- office correction) or that predate 0046 stayed shared with co-parents. The
-- same rule now runs on update, and once over everything already stored.
-- It only ever narrows: a filled-in private_to is never cleared here.
create or replace function app.message_private_to(p_kind text, p_family uuid, p_inbound boolean, p_sent_by uuid,
                                                  p_reply_to uuid, p_request uuid)
  returns uuid
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare v uuid;
begin
  if p_kind <> 'direct' or p_family is null then return null; end if;
  if p_inbound and p_sent_by is not null and exists (select 1 from guardian g where g.family_id = p_family
                                                       and g.user_id = p_sent_by and g.deleted_at is null) then
    return p_sent_by;
  end if;
  if p_reply_to is not null then
    select private_to into v from communication where id = p_reply_to;
    if v is not null then return v; end if;
  end if;
  if p_request is not null then
    select r.raised_by into v from studio_request r where r.id = p_request;
    if v is not null and exists (select 1 from guardian g where g.family_id = p_family
                                   and g.user_id = v and g.deleted_at is null) then
      return v;
    end if;
  end if;
  return null;
end $$;
revoke all on function app.message_private_to(text, uuid, boolean, uuid, uuid, uuid) from public, authenticated, anon;

create or replace function app.communication_privacy_update() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.private_to is null then
    new.private_to := app.message_private_to(new.kind::text, new.family_id, new.inbound, new.sent_by, new.reply_to, new.request_id);
  end if;
  return new;
end $$;
drop trigger if exists communication_to_guardian_update on communication;
create trigger communication_to_guardian_update before update of inbound, sent_by, reply_to, request_id, family_id, kind
  on communication for each row execute function app.communication_privacy_update();

-- Stamps every stored message by the same rule, replies following their
-- thread. Runs below for what is already stored; the office (or a job) can
-- run it again after loading history from another system.
create or replace function app.restamp_message_privacy(p_studio uuid default null) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare n int := 0; k int;
begin
  if auth.uid() is not null and not (p_studio is not null and app.is_admin(p_studio)) then
    raise exception 'FORBIDDEN: only the office can do this' using errcode = 'insufficient_privilege';
  end if;
  update communication c
     set private_to = app.message_private_to(c.kind::text, c.family_id, c.inbound, c.sent_by, null, c.request_id)
   where c.private_to is null and c.kind = 'direct' and c.family_id is not null
     and (p_studio is null or c.studio_id = p_studio)
     and app.message_private_to(c.kind::text, c.family_id, c.inbound, c.sent_by, null, c.request_id) is not null;
  get diagnostics k = row_count; n := n + k;
  -- Replies, thread by thread (a chain is followed to any depth).
  loop
    update communication c set private_to = p.private_to
      from communication p
     where c.reply_to = p.id and c.private_to is null and p.private_to is not null
       and c.kind = 'direct' and c.family_id = p.family_id
       and (p_studio is null or c.studio_id = p_studio);
    get diagnostics k = row_count;
    exit when k = 0;
    n := n + k;
  end loop;
  return n;
end $$;
revoke all on function app.restamp_message_privacy(uuid) from public, anon;
grant execute on function app.restamp_message_privacy(uuid) to authenticated, service_role;

select app.restamp_message_privacy(null);

-- ════════════════════════════════════════════════════════════════════════════
-- 2 · Invitations for an adult on their own (U12)
-- ════════════════════════════════════════════════════════════════════════════
-- adult_only: the family's only dancers are adults, so the person is invited
-- to manage their own bookings, not "as a parent in the Hughes (adult)".
drop function if exists app.invitation_preview(text);
create function app.invitation_preview(p_token text)
  returns table (studio_name text, role app_role, email text, full_name text, family_name text,
                 student_name text, state text, adult_only boolean)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.name, i.role, i.email, i.full_name,
         nullif(regexp_replace(f.name, '\s*\(adult\)\s*$', ''), ''), st.first_name,
         case when i.accepted_at is not null then 'accepted'
              when i.revoked_at is not null then 'revoked'
              when i.expires_at <= now() then 'expired'
              when s.status in ('suspended', 'cancelled') then 'unavailable'
              else 'valid' end,
         f.id is not null
           and exists (select 1 from student x where x.family_id = f.id and x.deleted_at is null)
           and not exists (select 1 from student x where x.family_id = f.id and x.deleted_at is null and not x.is_adult)
    from studio_invitation i
    join studio s on s.id = i.studio_id
    left join family f on f.id = i.family_id
    left join student st on st.id = i.student_id
   where i.token_hash = app.hash_token(p_token)
$$;
grant execute on function app.invitation_preview(text) to anon, authenticated;

-- ════════════════════════════════════════════════════════════════════════════
-- 3 · Booking references and the manage-booking link (F5)
-- ════════════════════════════════════════════════════════════════════════════
-- A reference is derived from the booking, so it never changes and needs no
-- storage: T- for a trial, D- for a drop-in, then six characters.
create or replace function app.booking_reference(p_kind text, p_id uuid) returns text
  language sql immutable as $$
  select case p_kind when 'trial' then 'T-' else 'D-' end || upper(left(md5(p_id::text), 6))
$$;
grant execute on function app.booking_reference(text, uuid) to anon, authenticated;

-- The manage link carries a secret token; only its hash is kept. It works
-- until a day after the class, then stops.
create table booking_link (
  token_hash  text primary key,
  studio_id   uuid not null references studio(id) on delete cascade,
  trial_id    uuid references trial(id) on delete cascade,
  drop_in_id  uuid references drop_in_booking(id) on delete cascade,
  expires_at  timestamptz not null,
  created_at  timestamptz not null default now(),
  check ((trial_id is null) <> (drop_in_id is null))
);
alter table booking_link enable row level security; alter table booking_link force row level security;
grant all on booking_link to service_role;
-- No policies: read and written only through the functions below.

create or replace function app.issue_booking_link(p_trial uuid, p_drop_in uuid) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare tok text := app.new_token(); sid uuid; ends timestamptz;
begin
  if p_trial is not null then
    select t.studio_id, coalesce(cs.ends_at, cs.starts_at, now() + interval '30 days') into sid, ends
      from trial t left join class_session cs on cs.id = t.session_id where t.id = p_trial;
  else
    select d.studio_id, cs.ends_at into sid, ends
      from drop_in_booking d join class_session cs on cs.id = d.session_id where d.id = p_drop_in;
  end if;
  if sid is null then return null; end if;
  insert into booking_link (token_hash, studio_id, trial_id, drop_in_id, expires_at)
  values (app.hash_token(tok), sid, p_trial, p_drop_in, ends + interval '1 day');
  return tok;
end $$;
revoke all on function app.issue_booking_link(uuid, uuid) from public, authenticated, anon;

-- The public trial booking, with its reference and a manage link. The link is
-- issued only for a booking made in this very call (created_at = now() is the
-- transaction's time), never for one that already existed: knowing someone's
-- email and child's name must not hand over their booking.
create or replace function app.public_book_trial_ref(p_slug text, p_session uuid, p_form jsonb) returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r text; t trial;
begin
  r := app.public_book_trial(p_slug, p_session, p_form);
  select tr.* into t from trial tr join enquiry e on e.id = tr.enquiry_id
   where tr.session_id = p_session and tr.deleted_at is null
     and lower(e.contact_email) = lower(btrim(p_form ->> 'contact_email'))
     and lower(e.child_name) = lower(btrim(p_form ->> 'child_name'))
   order by tr.created_at desc limit 1;
  if t.id is null then return jsonb_build_object('result', r); end if;
  return jsonb_build_object('result', r, 'reference', app.booking_reference('trial', t.id),
    'token', case when t.created_at = now() then app.issue_booking_link(t.id, null) end);
end $$;
revoke all on function app.public_book_trial_ref(text, uuid, jsonb) from public;
grant execute on function app.public_book_trial_ref(text, uuid, jsonb) to anon, authenticated;

create or replace function app.public_adult_drop_in_ref(p_slug text, p_session uuid, p_form jsonb) returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r text; bid uuid;
begin
  r := app.public_adult_drop_in(p_slug, p_session, p_form);
  select d.id into bid from drop_in_booking d
   where d.session_id = p_session and d.created_at = now() and d.status in ('booked', 'held')
   order by d.created_at desc limit 1;
  if bid is null then return jsonb_build_object('result', r); end if;
  return jsonb_build_object('result', r, 'reference', app.booking_reference('drop_in', bid),
                            'token', app.issue_booking_link(null, bid));
end $$;
revoke all on function app.public_adult_drop_in_ref(text, uuid, jsonb) from public;
grant execute on function app.public_adult_drop_in_ref(text, uuid, jsonb) to anon, authenticated;

-- What the manage page shows. Nothing about anyone else, and nothing medical.
create or replace function app.public_booking(p_token text)
  returns table (reference text, kind text, status text, studio_name text, studio_slug text, class_name text,
                 starts_at timestamptz, ends_at timestamptz, location text, address text, dancer text,
                 price_minor int, can_cancel boolean, free_until timestamptz, contact_email text, contact_phone text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with l as (select * from booking_link where token_hash = app.hash_token(p_token) and expires_at > now())
  select app.booking_reference('trial', t.id), 'trial', t.status::text, st.name, st.slug, c.name,
         cs.starts_at, cs.ends_at, loc.name, nullif(concat_ws(', ', loc.address_line1, loc.postcode), ''),
         split_part(coalesce(e.child_name, s.first_name), ' ', 1), t.price_minor,
         t.status in ('booked', 'requested') and coalesce(cs.starts_at, now() + interval '1 day') > now(),
         cs.starts_at, st.contact_email, st.contact_phone
    from l join trial t on t.id = l.trial_id and t.deleted_at is null
    join studio st on st.id = t.studio_id
    join class c on c.id = t.class_id
    left join class_session cs on cs.id = t.session_id
    left join location loc on loc.id = c.location_id
    left join enquiry e on e.id = t.enquiry_id
    left join student s on s.id = t.student_id
  union all
  select app.booking_reference('drop_in', d.id), 'drop_in', d.status, st.name, st.slug, c.name,
         cs.starts_at, cs.ends_at, loc.name, nullif(concat_ws(', ', loc.address_line1, loc.postcode), ''),
         s.first_name, d.price_minor,
         d.status in ('booked', 'held') and cs.starts_at > now(),
         cs.starts_at - interval '24 hours', st.contact_email, st.contact_phone
    from l join drop_in_booking d on d.id = l.drop_in_id
    join studio st on st.id = d.studio_id
    join class_session cs on cs.id = d.session_id
    join class c on c.id = cs.class_id
    left join location loc on loc.id = c.location_id
    join student s on s.id = d.student_id
$$;
revoke all on function app.public_booking(text) from public;
grant execute on function app.public_booking(text) to anon, authenticated;

-- Cancelling within the school's policy. A trial can be cancelled until it
-- starts. A drop-in more than 24 hours ahead is not charged (the pack class
-- is given back, or the unpaid invoice is voided); later than that the place
-- is released and the charge stands, as in app.cancel_drop_in.
create or replace function app.cancel_drop_in_internal(p_booking uuid, p_by text) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare b drop_in_booking; starts timestamptz; refunded boolean := false;
begin
  select * into b from drop_in_booking where id = p_booking and status in ('booked', 'held') for update;
  if b.id is null then raise exception 'INVALID: that booking is not live' using errcode = 'check_violation'; end if;
  select starts_at into starts from class_session where id = b.session_id;
  if starts <= now() then raise exception 'INVALID: that class has already started' using errcode = 'check_violation'; end if;
  update drop_in_booking set status = 'cancelled', cancelled_at = now() where id = b.id;
  if starts > now() + interval '24 hours' or b.status = 'held' then
    if b.pack_purchase_id is not null then
      update pack_purchase set remaining = remaining + 1 where id = b.pack_purchase_id; refunded := true;
    elsif b.invoice_id is not null and (select paid_minor from invoice where id = b.invoice_id) = 0 then
      update invoice set status = 'void', voided_at = now(), void_reason = 'Drop-in cancelled in good time' where id = b.invoice_id;
      perform app.recalc_family_balance((select family_id from invoice where id = b.invoice_id));
      refunded := true;
    end if;
  end if;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (b.studio_id, auth.uid(), 'cancel', 'drop_in_booking', b.id, 'Drop-in cancelled ' || p_by);
  return case when refunded then 'refunded' else 'released' end;
end $$;
revoke all on function app.cancel_drop_in_internal(uuid, text) from public, authenticated, anon;

create or replace function app.cancel_trial_internal(p_trial uuid, p_by text) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare t trial; starts timestamptz; who text;
begin
  select * into t from trial where id = p_trial and deleted_at is null for update;
  if t.id is null or t.status not in ('booked', 'requested') then
    raise exception 'INVALID: that trial is not booked' using errcode = 'check_violation';
  end if;
  select starts_at into starts from class_session where id = t.session_id;
  if starts is not null and starts <= now() then
    raise exception 'INVALID: that class has already started' using errcode = 'check_violation';
  end if;
  update trial set status = 'cancelled', outcome_note = 'Cancelled ' || p_by, updated_at = now() where id = t.id;
  select coalesce(e.child_name, s.first_name) into who from trial x
    left join enquiry e on e.id = x.enquiry_id left join student s on s.id = x.student_id where x.id = t.id;
  perform app.notify_admins(t.studio_id, 'new_trial', 'Trial cancelled: ' || coalesce(who, 'a dancer'),
    (select c.name from class c where c.id = t.class_id) || coalesce(', ' || to_char(starts at time zone
      (select timezone from studio where id = t.studio_id), 'FMDy DD Mon HH24:MI'), '') || ' · ' || p_by,
    '/people');
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (t.studio_id, auth.uid(), 'cancel', 'trial', t.id, 'Trial cancelled ' || p_by);
  return 'cancelled';
end $$;
revoke all on function app.cancel_trial_internal(uuid, text) from public, authenticated, anon;

create or replace function app.public_cancel_booking(p_token text) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare l booking_link;
begin
  select * into l from booking_link where token_hash = app.hash_token(p_token) and expires_at > now();
  if l.token_hash is null then
    raise exception 'NOT_FOUND: this booking link has expired or is not valid' using errcode = 'no_data_found';
  end if;
  if l.trial_id is not null then return app.cancel_trial_internal(l.trial_id, 'from the booking link'); end if;
  return app.cancel_drop_in_internal(l.drop_in_id, 'from the booking link');
end $$;
revoke all on function app.public_cancel_booking(text) from public;
grant execute on function app.public_cancel_booking(text) to anon, authenticated;

-- A family's own trials and drop-ins ahead, with their references.
create or replace function app.my_bookings()
  returns table (kind text, id uuid, reference text, student_id uuid, first_name text, class_name text,
                 starts_at timestamptz, ends_at timestamptz, location text, status text, paid_with text,
                 free_until timestamptz)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select 'trial', t.id, app.booking_reference('trial', t.id), s.id, s.first_name, c.name, cs.starts_at, cs.ends_at,
         nullif(concat_ws(', ', coalesce(r.name, null), l.name), ''), t.status::text,
         case when coalesce(t.price_minor, 0) > 0 then 'trial_fee' else 'free' end, cs.starts_at
    from trial t join student s on s.id = t.student_id and s.deleted_at is null
    join class c on c.id = t.class_id
    join class_session cs on cs.id = t.session_id
    left join room r on r.id = c.room_id left join location l on l.id = c.location_id
   where t.deleted_at is null and t.status = 'booked' and cs.starts_at > now()
     and s.id in (select app.guardian_student_ids())
  union all
  select 'drop_in', d.id, app.booking_reference('drop_in', d.id), s.id, s.first_name, c.name, cs.starts_at, cs.ends_at,
         nullif(concat_ws(', ', coalesce(sr.name, r.name), l.name), ''), d.status,
         case when d.pack_purchase_id is not null then 'pack' when d.invoice_id is not null then 'invoice' else 'free' end,
         cs.starts_at - interval '24 hours'
    from drop_in_booking d join student s on s.id = d.student_id and s.deleted_at is null
    join class_session cs on cs.id = d.session_id join class c on c.id = cs.class_id
    left join room r on r.id = c.room_id left join room sr on sr.id = cs.room_id left join location l on l.id = c.location_id
   where d.status in ('booked', 'held') and cs.starts_at > now()
     and s.id in (select app.guardian_student_ids())
   order by 7
$$;
revoke all on function app.my_bookings() from public;
grant execute on function app.my_bookings() to authenticated;

create or replace function app.guardian_cancel_trial(p_trial uuid) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not exists (select 1 from trial t where t.id = p_trial and t.student_id in (select app.guardian_student_ids())) then
    raise exception 'FORBIDDEN: not your booking' using errcode = 'insufficient_privilege';
  end if;
  return app.cancel_trial_internal(p_trial, 'by the family');
end $$;
revoke all on function app.guardian_cancel_trial(uuid) from public;
grant execute on function app.guardian_cancel_trial(uuid) to authenticated;

-- ════════════════════════════════════════════════════════════════════════════
-- 4 · "Your share" for split billing
-- ════════════════════════════════════════════════════════════════════════════
-- What the signed-in guardian pays of their family's class fees, and what the
-- other guardian covers, in shares and children only: never the other
-- guardian's invoices or amounts. No row when the family pays together.
create or replace function app.my_billing_share()
  returns table (mode text, my_pct int, other_pct int, other_name text, my_children text[], other_children text[])
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare me guardian; b family_billing; other uuid; oname text; mine text[]; theirs text[];
begin
  select g.* into me from guardian g where g.user_id = auth.uid() and g.deleted_at is null
     and g.family_id in (select app.guardian_family_ids()) order by g.created_at limit 1;
  if me.id is null then return; end if;
  select * into b from family_billing where family_id = me.family_id;
  if b.family_id is null or b.mode = 'family' then return; end if;
  other := case when b.guardian_a = me.id then b.guardian_b else b.guardian_a end;
  select split_part(full_name, ' ', 1) into oname from guardian where id = other and deleted_at is null;
  if b.mode = 'per_child' then
    select array_agg(s.first_name order by s.date_of_birth) filter (where py.guardian_id = me.id),
           array_agg(s.first_name order by s.date_of_birth) filter (where py.guardian_id is distinct from me.id)
      into mine, theirs
      from student s cross join lateral app.billing_payers(s.family_id, s.id) py
     where s.family_id = me.family_id and s.deleted_at is null;
    if oname is null then
      select split_part(g.full_name, ' ', 1) into oname from guardian g join family_billing_child x on x.guardian_id = g.id
       where x.family_id = me.family_id and g.id <> me.id and g.deleted_at is null limit 1;
    end if;
    return query select 'per_child'::text, null::int, null::int, oname, coalesce(mine, '{}'), coalesce(theirs, '{}');
  elsif b.mode = 'one' then
    return query select 'one'::text, case when b.guardian_a = me.id then 100 else 0 end,
                        case when b.guardian_a = me.id then 0 else 100 end,
                        case when b.guardian_a = me.id then null else (select split_part(full_name, ' ', 1) from guardian where id = b.guardian_a) end,
                        '{}'::text[], '{}'::text[];
  else
    return query select 'percent'::text,
                        case when b.guardian_a = me.id then b.percent_a::int else 100 - b.percent_a end,
                        case when b.guardian_a = me.id then 100 - b.percent_a else b.percent_a::int end,
                        oname, '{}'::text[], '{}'::text[];
  end if;
end $$;
revoke all on function app.my_billing_share() from public;
grant execute on function app.my_billing_share() to authenticated;

-- Coming up, as 0045, with two changes for a guardian whose family splits the
-- fees: invoices addressed to the other payer are not read (so their numbers
-- and states never show), and class fees count only this guardian's share.
create or replace function app.upcoming_costs(p_family uuid default null)
  returns table (family_id uuid, student_id uuid, child text, kind text, title text, due_on date,
                 amount_minor bigint, state text, invoice_number text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare fams uuid[]; nm date := (date_trunc('month', current_date) + interval '1 month')::date;
        office boolean := false; hidden uuid[];
begin
  if p_family is not null then
    office := app.is_admin((select f.studio_id from family f where f.id = p_family));
    if not (p_family in (select app.guardian_family_ids()) or office) then
      raise exception 'FORBIDDEN: not your family' using errcode = 'insufficient_privilege';
    end if;
    fams := array[p_family];
  else
    fams := array(select app.guardian_family_ids());
  end if;
  hidden := case when office then '{}'::uuid[] else array(select app.payer_hidden_invoice_ids()) end;

  return query
  with kids as (
    select s.id, s.family_id, s.first_name, s.studio_id,
           -- This guardian's share of the child's class fees, in percent.
           case when office then 100 else coalesce((
             select max(py.share_pct) from app.billing_payers(s.family_id, s.id) py
              where py.guardian_id is null
                 or py.guardian_id in (select g.id from guardian g where g.user_id = auth.uid() and g.deleted_at is null)), 0) end as pct
      from student s
     where s.family_id = any(fams) and s.deleted_at is null
  ),
  inv_state as (
    select ii.student_id, ii.event_id, ii.class_id, ii.period_start, i.term_id, i.number, i.due_on, i.status
      from invoice_item ii join invoice i on i.id = ii.invoice_id
     where ii.deleted_at is null and i.deleted_at is null and i.status <> 'void'
       and i.family_id = any(fams) and not (i.id = any(hidden))
  ),
  nxt as (
    select t.* from term t where t.deleted_at is null and t.starts_on > current_date
       and t.studio_id in (select k.studio_id from kids k)
     order by t.starts_on limit 1
  ),
  items as (
    select k.family_id, k.id sid, k.first_name, 'term'::text kd,
           c.name || ' — ' || t.name title, t.starts_on d, coalesce(e.price_minor, c.price_minor)::bigint amt,
           x.status st, x.number num, k.pct
      from kids k join enrolment e on e.student_id = k.id and e.deleted_at is null and e.status = 'active'
      join class c on c.id = e.class_id and c.deleted_at is null and c.pricing in ('term', 'one_off')
      join nxt t on t.id = c.term_id
      left join lateral (select s.status, s.number from inv_state s where s.student_id = k.id and s.class_id = c.id
                          and s.term_id = t.id order by s.status = 'paid' desc limit 1) x on true
     where coalesce(e.price_minor, c.price_minor) > 0
    union all
    select k.family_id, k.id, k.first_name, 'term',
           coalesce((select t.name from nxt t), 'Next term') || ' fees (estimate)',
           (select t.starts_on from nxt t),
           sum(coalesce(e.price_minor, c.price_minor))::bigint, null, null, k.pct
      from kids k join enrolment e on e.student_id = k.id and e.deleted_at is null and e.status = 'active'
      join class c on c.id = e.class_id and c.deleted_at is null and c.pricing = 'term'
      join term t on t.id = c.term_id and current_date between t.starts_on and t.ends_on
     where not exists (select 1 from enrolment e2 join class c2 on c2.id = e2.class_id join nxt n on n.id = c2.term_id
                        where e2.student_id = k.id and e2.deleted_at is null)
     group by k.family_id, k.id, k.first_name, k.pct
    union all
    select k.family_id, k.id, k.first_name, 'month', c.name || ' — ' || to_char(nm, 'FMMonth'), nm,
           coalesce(e.price_minor, c.price_minor)::bigint, x.status, x.number, k.pct
      from kids k join enrolment e on e.student_id = k.id and e.deleted_at is null and e.status = 'active'
      join class c on c.id = e.class_id and c.deleted_at is null and c.pricing = 'monthly'
      join term t on t.id = c.term_id and nm between t.starts_on and t.ends_on
      left join lateral (select s.status, s.number from inv_state s where s.student_id = k.id and s.class_id = c.id
                          and s.period_start = nm limit 1) x on true
     where coalesce(e.price_minor, c.price_minor) > 0
    union all
    select k.family_id, k.id, k.first_name, ev.kind::text, ev.title, coalesce(x.due_on, ev.starts_at::date),
           ev.cost_minor::bigint, x.status, x.number, 100
      from kids k join event_participant p on p.student_id = k.id and p.status = 'confirmed' and p.deleted_at is null
      join studio_event ev on ev.id = p.event_id and ev.deleted_at is null and ev.status <> 'cancelled'
      left join lateral (select s.status, s.number, s.due_on from inv_state s where s.event_id = ev.id and s.student_id = k.id
                          order by s.status = 'paid' desc limit 1) x on true
     where coalesce(ev.cost_minor, 0) > 0 and ev.kind <> 'private_lesson'
       -- An exam's fee is its entry's (below), not the event's (0066).
       and not exists (select 1 from exam_session xs where xs.event_id = ev.id and xs.deleted_at is null)
       and (ev.starts_at >= current_date or (x.status is not null and x.status <> 'paid'))
    union all
    select k.family_id, k.id, k.first_name, 'private_lesson', 'Private lesson', coalesce(x.due_on, ev.starts_at::date),
           ev.cost_minor::bigint, x.status, x.number, 100
      from kids k join studio_event ev on ev.student_id = k.id and ev.kind = 'private_lesson'
                   and ev.deleted_at is null and ev.status = 'published'
      left join lateral (select s.status, s.number, s.due_on from inv_state s where s.event_id = ev.id
                          order by s.status = 'paid' desc limit 1) x on true
     where coalesce(ev.cost_minor, 0) > 0
       and (ev.starts_at >= current_date or (x.status is not null and x.status not in ('paid', 'draft')))
    union all
    select k.family_id, k.id, k.first_name, 'exam', x0.board || ' ' || en.grade || ' exam', coalesce(i.due_on, x0.exam_on),
           en.fee_minor::bigint, i.status, i.number, 100
      from kids k join exam_entry en on en.student_id = k.id and en.status = 'entered' and en.fee_minor > 0
      join exam_session x0 on x0.id = en.session_id and x0.deleted_at is null
      left join invoice i on i.id = en.invoice_id and i.deleted_at is null and i.status <> 'void' and not (i.id = any(hidden))
     where x0.exam_on >= current_date or (i.status is not null and i.status <> 'paid')
    union all
    -- Costumes charged to families; billed ones show as invoiced (0066).
    select k.family_id, k.id, k.first_name, 'costume', ci.name || ' — ' || ev.title, coalesce(i.due_on, ev.starts_at::date),
           ci.price_minor::bigint, i.status, i.number, 100
      from kids k join costume_order co on co.student_id = k.id and co.status <> 'returned'
      join costume_item ci on ci.id = co.item_id and ci.deleted_at is null and ci.price_minor > 0 and ci.charge_families
      join studio_event ev on ev.id = ci.event_id and ev.deleted_at is null
      left join invoice i on i.id = co.invoice_id and i.deleted_at is null and i.status <> 'void'
     where ev.starts_at >= current_date or (i.status is not null and i.status <> 'paid')
  )
  select r.family_id, r.sid, r.first_name, r.kd,
         r.title || case when r.kd in ('term', 'month') and r.pct between 1 and 99 then ' (your ' || r.pct || '%)' else '' end,
         r.d,
         case when r.kd in ('term', 'month') and r.st is null then round(r.amt * r.pct / 100.0)::bigint else r.amt end,
         case when r.st = 'paid' then 'paid' when r.st in ('issued', 'part_paid', 'refunded') then 'invoiced' else 'expected' end,
         case when r.st in ('issued', 'part_paid', 'refunded', 'paid') then r.num end
    from items r
   where not (r.kd in ('term', 'month') and r.pct = 0)
   order by r.first_name, r.d nulls last, r.title;
end $$;
revoke all on function app.upcoming_costs(uuid) from public;
grant execute on function app.upcoming_costs(uuid) to authenticated;

-- ════════════════════════════════════════════════════════════════════════════
-- 5 · Home: Coming up per child (U7), and clashes (U8)
-- ════════════════════════════════════════════════════════════════════════════
-- Per child, the next of each: show (or competition or workshop), exam,
-- costume still needed (by the first dress rehearsal, else the show), and fee.
create or replace function app.my_coming_up()
  returns table (student_id uuid, child text, kind text, title text, on_date date, detail text, state text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if auth.uid() is null then return; end if;
  return query
  with kids as (select s.id, s.first_name from student s
                 where s.deleted_at is null and s.id in (select app.guardian_student_ids())),
  ev as (
    select distinct on (k.id) k.id sid, k.first_name, 'show'::text kd, e.title, (e.starts_at at time zone st.timezone)::date d,
           e.venue det, e.kind::text stt
      from kids k join event_participant p on p.student_id = k.id and p.status = 'confirmed' and p.deleted_at is null
      join studio_event e on e.id = p.event_id and e.deleted_at is null and e.status = 'published'
           and e.parent_event_id is null and e.kind in ('show', 'competition', 'workshop') and e.starts_at >= now()
      join studio st on st.id = e.studio_id
     order by k.id, e.starts_at
  ),
  ex as (
    -- An exam entry, or an exam day the child has a confirmed place on.
    select distinct on (y.sid) y.* from (
      select k.id sid, k.first_name, 'exam'::text kd, x.board || ' ' || en.grade title, x.exam_on d,
             x.venue det, null::text stt
        from kids k join exam_entry en on en.student_id = k.id and en.status = 'entered'
        join exam_session x on x.id = en.session_id and x.deleted_at is null and x.exam_on >= current_date
      union all
      select k.id, k.first_name, 'exam', e.title, (e.starts_at at time zone st.timezone)::date, e.venue, null
        from kids k join event_participant p on p.student_id = k.id and p.status = 'confirmed' and p.deleted_at is null
        join studio_event e on e.id = p.event_id and e.deleted_at is null and e.status = 'published'
             and e.kind = 'exam' and e.starts_at >= now()
        join studio st on st.id = e.studio_id) y
     order by y.sid, y.d
  ),
  co as (
    select distinct on (k.id) k.id sid, k.first_name, 'costume'::text kd, ci.name || ' for ' || e.title,
           coalesce((select min(r.starts_at at time zone st.timezone)::date from studio_event r
                      where r.parent_event_id = e.id and r.deleted_at is null and r.status = 'published'
                        and r.starts_at >= now() and r.title ilike '%dress%'), (e.starts_at at time zone st.timezone)::date),
           case co.status when 'needed' then 'Still needed' when 'ordered' then 'Ordered' else 'Arrived' end, co.status
      from kids k join costume_order co on co.student_id = k.id and co.status in ('needed', 'ordered', 'arrived')
      join costume_item ci on ci.id = co.item_id and ci.deleted_at is null
      join studio_event e on e.id = ci.event_id and e.deleted_at is null and e.starts_at >= now()
      join studio st on st.id = e.studio_id
     order by k.id, e.starts_at
  ),
  fee as (
    select distinct on (u.student_id) u.student_id sid, u.child, 'fee'::text kd, u.title, u.due_on,
           app.gbp(u.amount_minor) || coalesce(' · ' || u.invoice_number, ''), u.state
      from app.upcoming_costs(null) u
     where u.state <> 'paid' and u.student_id in (select id from kids)
     order by u.student_id, (u.state = 'invoiced') desc, u.due_on nulls last
  )
  select * from ev union all select * from ex union all select * from co union all select * from fee
  order by 2, 5 nulls last;
end $$;
revoke all on function app.my_coming_up() from public;
grant execute on function app.my_coming_up() to authenticated;

-- Two things for the same child at overlapping times (a private lesson over
-- a class, two schools' classes), within the window. Exams are a whole day
-- and are not counted; nor is anything cancelled.
create or replace function app.my_family_clashes(p_from timestamptz, p_to timestamptz)
  returns table (student_id uuid, child text, a_title text, a_kind text, a_starts timestamptz,
                 b_title text, b_kind text, b_starts timestamptz)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with d as (
    select distinct on (x.uid, x.student_id) x.* from app.my_diary(p_from, p_to) x
     where x.status <> 'cancelled' and x.item_kind <> 'exam'
  )
  select a.student_id, a.child, a.title, a.item_kind, a.starts_at, b.title, b.item_kind, b.starts_at
    from d a join d b on b.student_id = a.student_id and (a.starts_at, a.uid) < (b.starts_at, b.uid)
     and a.starts_at < coalesce(b.ends_at, b.starts_at + interval '1 hour')
     and b.starts_at < coalesce(a.ends_at, a.starts_at + interval '1 hour')
     -- A show and its own rehearsal are one thing, not a clash.
     and not ((a.item_kind = 'rehearsal' and b.item_kind in ('show', 'competition'))
           or (b.item_kind = 'rehearsal' and a.item_kind in ('show', 'competition')))
   order by a.starts_at
$$;
revoke all on function app.my_family_clashes(timestamptz, timestamptz) from public;
grant execute on function app.my_family_clashes(timestamptz, timestamptz) to authenticated;

-- ── 0061_office_round4.sql ────────────────────────────────────────────────
-- ============================================================================
-- 0061 · Office fixes from the round-2 panel review
-- ----------------------------------------------------------------------------
--   F10  Enquiry notes (a call log) and follow-up dates the office can set,
--        which Today then reminds about.
--   F10  History the administrators can read: the school-wide history for
--        records they can access, with automatic rows marked so the screen
--        can hide them by default. Medical, safeguarding and access rows
--        stay with the owner.
-- ============================================================================

-- ── F10 · Enquiry notes ────────────────────────────────────────────────────
create table enquiry_note (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  enquiry_id  uuid not null references enquiry(id) on delete cascade,
  body        text not null check (length(btrim(body)) between 1 and 2000),
  created_by  uuid references user_account(id) on delete set null,
  created_at  timestamptz not null default now(),
  deleted_at  timestamptz
);
create index enquiry_note_enquiry_idx on enquiry_note (enquiry_id, created_at desc);

alter table enquiry_note enable row level security;
-- Notes are the office's: owners and administrators read them; writes go
-- through app.add_enquiry_note so each one is dated, signed and audited.
create policy enquiry_note_read on enquiry_note for select
  using (deleted_at is null and app.is_admin(studio_id));
grant select on enquiry_note to authenticated;

-- A note on an enquiry, optionally with the next follow-up date. The date is
-- what Today reminds about; passing null leaves it as it is.
create or replace function app.add_enquiry_note(p_enquiry uuid, p_body text, p_follow_up date default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; nid uuid; txt text := btrim(coalesce(p_body, ''));
begin
  select studio_id into sid from enquiry where id = p_enquiry and deleted_at is null;
  if sid is null or not app.is_admin(sid) then
    raise exception 'FORBIDDEN: only the office may add notes to an enquiry' using errcode = 'insufficient_privilege';
  end if;
  if txt = '' and p_follow_up is null then
    raise exception 'INVALID: write a note or choose a follow-up date' using errcode = 'check_violation';
  end if;
  if length(txt) > 2000 then
    raise exception 'INVALID: a note can be up to 2,000 characters' using errcode = 'check_violation';
  end if;
  if txt <> '' then
    -- clock_timestamp: two notes in one transaction still read in order.
    insert into enquiry_note (studio_id, enquiry_id, body, created_by, created_at)
    values (sid, p_enquiry, txt, auth.uid(), clock_timestamp()) returning id into nid;
  end if;
  if p_follow_up is not null then
    update enquiry set next_action_on = p_follow_up, updated_at = now() where id = p_enquiry;
  end if;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'update', 'enquiry', p_enquiry,
          concat_ws(', ', case when txt <> '' then 'added a note' end,
                          case when p_follow_up is not null then 'follow up on ' || to_char(p_follow_up, 'FMDD Mon YYYY') end));
  return nid;
end $$;

-- Setting or clearing the follow-up date on its own.
create or replace function app.set_enquiry_follow_up(p_enquiry uuid, p_on date)
  returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select studio_id into sid from enquiry where id = p_enquiry and deleted_at is null;
  if sid is null or not app.is_admin(sid) then
    raise exception 'FORBIDDEN: only the office may change an enquiry' using errcode = 'insufficient_privilege';
  end if;
  update enquiry set next_action_on = p_on, updated_at = now() where id = p_enquiry;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'update', 'enquiry', p_enquiry,
          case when p_on is null then 'cleared the follow-up date' else 'follow up on ' || to_char(p_on, 'FMDD Mon YYYY') end);
  return true;
end $$;

-- ── F10 · History for administrators ───────────────────────────────────────
-- What an administrator (not the owner) may read in the school's history:
-- the records they work with every day. Medical records, safeguarding,
-- staff checks, access and retention changes, and medical-record views
-- remain the owner's.
create or replace function app.office_history_entity(p_entity text) returns boolean
  language sql immutable as $$
  select p_entity = any(array[
    'family', 'guardian', 'student', 'emergency_contact', 'consent_record', 'enrolment',
    'invoice', 'payment', 'credit_note', 'family_billing', 'family_discount', 'billing_run',
    'class', 'class_session', 'term', 'enquiry', 'trial', 'waitlist_entry', 'drop_in_booking',
    'studio', 'staff_member', 'attendance_record'])
$$;

-- Whether the caller may read one history row. Owners read everything of
-- their school. Administrators read the office's records. An administrator
-- limited to some locations reads the families, children and invoices they
-- can open.
create or replace function app.can_read_history(p_studio uuid, p_entity text, p_id uuid, p_action text)
  returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select case
    when app.has_role(p_studio, 'owner') then true
    when p_action = 'view_medical' or not app.office_history_entity(p_entity) then false
    when app.is_admin(p_studio) then true
    when app.is_scoped_admin(p_studio) then
      (p_entity in ('family') and p_id in (select app.admin_scope_family_ids()))
      or (p_entity in ('student') and p_id in (select app.admin_scope_student_ids()))
      or (p_entity in ('invoice') and p_id in (select app.admin_scope_invoice_ids()))
      or (p_entity = 'guardian' and exists (select 1 from guardian g where g.id = p_id
            and g.family_id in (select app.admin_scope_family_ids())))
    else false end
$$;

-- The school's history as the owner or an administrator may read it. The
-- same filters as app.audit_history, plus p_people_only, which leaves out
-- rows written by Swayvo itself (the seed, imports, scheduled jobs).
-- `automatic` marks those rows so a screen can fold them away.
create or replace function app.office_history(p_actor uuid default null, p_entity text default null,
                                              p_text text default null, p_from date default null,
                                              p_to date default null, p_limit integer default 200,
                                              p_people_only boolean default false)
  returns table (id bigint, at timestamptz, actor_id uuid, actor text, action text, entity text,
                 entity_id uuid, record_label text, summary text, automatic boolean)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select * from (
    select a.id, a.at, a.actor_id,
           coalesce(u.full_name, case when a.actor_id is null then 'Swayvo (automatic)' else 'Former staff' end) as actor,
           a.action, a.entity, a.entity_id, app.audit_record_label(a.entity, a.entity_id) as record_label, a.summary,
           a.actor_id is null as automatic
      from audit_log a left join user_account u on u.id = a.actor_id
     where a.studio_id in (select m.studio_id from app.memberships() m where m.role in ('owner', 'admin'))
       and app.can_read_history(a.studio_id, a.entity, a.entity_id, a.action)
       and (p_actor is null or a.actor_id = p_actor)
       and (p_entity is null or a.entity = p_entity)
       and (p_from is null or a.at >= p_from)
       and (p_to is null or a.at < p_to + 1)
       and (not coalesce(p_people_only, false) or a.actor_id is not null)
     order by a.at desc, a.id desc
     limit 2000) h
   where p_text is null or btrim(p_text) = '' or lower(coalesce(h.record_label, '')) like '%' || lower(btrim(p_text)) || '%'
   limit greatest(1, least(coalesce(p_limit, 200), 1000))
$$;

-- People in the history the caller may read, for the filter.
create or replace function app.office_history_actors()
  returns table (id uuid, name text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select distinct u.id, u.full_name from audit_log a join user_account u on u.id = a.actor_id
   where a.studio_id in (select m.studio_id from app.memberships() m where m.role in ('owner', 'admin'))
     and app.can_read_history(a.studio_id, a.entity, a.entity_id, a.action)
   order by u.full_name
$$;

-- ── Grants ─────────────────────────────────────────────────────────────────
do $$
declare f text;
begin
  foreach f in array array[
    'add_enquiry_note(uuid, text, date)', 'set_enquiry_follow_up(uuid, date)',
    'can_read_history(uuid, text, uuid, text)',
    'office_history(uuid, text, text, date, date, integer, boolean)', 'office_history_actors()'] loop
    execute format('revoke all on function app.%s from public', f);
    execute format('grant execute on function app.%s to authenticated, service_role', f);
  end loop;
end $$;


commit;
