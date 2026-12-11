-- Swayvo database, part 5 of 7: 0062_owner_round4.sql – 0074_payment_exceptions.sql
-- Run the parts in order. Each runs as one transaction: if anything fails, nothing in this part is kept.

begin;

-- ── 0062_owner_round4.sql ─────────────────────────────────────────────────
-- ============================================================================
-- 0062 · Owners and multi-site schools (round 4: F12, F11, U8, retention)
-- ----------------------------------------------------------------------------
-- F12 · Location-limited administrators who can act
--   0054 made a limited administrator read-only. They now make the changes
--   the office makes every day, but only where every row the change touches
--   belongs to their locations:
--     · people: a family whose children are all in classes at their
--       locations (or in none), and those children — details, parents,
--       emergency contacts, medical records; a new child in such a family;
--     · enrolment: places in classes at their locations, for a child with
--       nothing at another location; withdrawals, class moves (both classes
--       theirs), waiting-list offers;
--     · registers: marking, closing and amending registers of sessions at
--       their locations, inside the same register window as everyone;
--     · messages: to a family with a child at their locations, or a notice
--       to one of their classes;
--     · invoices and payments: for a family wholly at their locations —
--       create, issue, void, credit, record a payment, payment reminders.
--   Everything else stays with the owner and all-location administrators:
--   billing runs, imports, invitations, settings, school-wide notices, a
--   family that is also at another location.
--
--   How: the direct writes get permissive policies limited to those rows.
--   The office's functions keep their own checks and are wrapped: the
--   wrapper checks that every row the call touches is in the caller's
--   locations and only then lets the function run with the office's rights,
--   for that one call (a row in scope_grant that no client can write, which
--   never outlives the call and is never committed). A wrapper that cannot
--   prove the call is in scope passes it through unchanged, so the function
--   refuses it exactly as before.
--
-- F11 · Plans
--   · Leavers no longer count towards the plan's student limit
--     (app.student_on_plan, app.plan_student_count). A leaver who comes back
--     counts again, so re-enrolling one checks the limit.
--   · Owners change plan themselves (app.change_plan); payment for plans is
--     not connected, so Swayvo invoices the school, as before.
--   · A public "Start your school" signup (app.start_school): a school on
--     the trial plan and an owner invitation, the same shape the platform
--     console makes. The platform can close signups (app.platform_set_signups).
--
-- U8 · Money per location: location_money (security invoker, so it shows
--   only what the reader may see). Invoices are split across locations by
--   their class lines; an invoice with none follows the family's classes.
--
-- Retention from imported history: app.period_rank orders the free-text
--   term names of imported attendance (reports.ts uses it).
-- ============================================================================

-- ════════════════════════════════════════════════════════════════════════════
-- F12 · Location-limited administrators who can act
-- ════════════════════════════════════════════════════════════════════════════

-- The studios where the caller holds a limited administrator membership.
create or replace function app.scoped_admin_studio_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select distinct m.studio_id
    from membership m join membership_location ml on ml.membership_id = m.id
   where m.user_id = auth.uid() and m.role = 'admin' and m.deleted_at is null
     and app.studio_writable(m.studio_id) and app.in_scope(m.studio_id)
$$;

-- Children a limited administrator sees: those in a class, trial or waiting
-- list at their locations (as 0054), plus a brother or sister in the same
-- family who is in nothing anywhere — nothing ties them to another location,
-- and this is the office that would enrol them.
create or replace function app.admin_scope_student_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with placed as (
    select e.student_id from enrolment e
     where e.class_id in (select app.admin_scope_class_ids()) and e.status = 'active' and e.deleted_at is null
    union
    select t.student_id from trial t
     where t.class_id in (select app.admin_scope_class_ids()) and t.student_id is not null and t.deleted_at is null
       and t.status in ('requested', 'booked', 'attended')
    union
    select w.student_id from waitlist_entry w
     where w.class_id in (select app.admin_scope_class_ids()) and w.deleted_at is null
       and w.status in ('waiting', 'offered'))
  select student_id from placed
  union
  select s.id from student s
   where s.deleted_at is null
     and s.family_id in (select s2.family_id from student s2 where s2.id in (select student_id from placed))
     and not exists (select 1 from enrolment e where e.student_id = s.id and e.status = 'active' and e.deleted_at is null)
     and not exists (select 1 from trial t where t.student_id = s.id and t.deleted_at is null and t.status in ('requested', 'booked'))
     and not exists (select 1 from waitlist_entry w where w.student_id = s.id and w.deleted_at is null and w.status in ('waiting', 'offered'))
$$;

-- Children who are also somewhere else: a live place, trial or waiting-list
-- entry at a location the caller does not cover.
create or replace function app.admin_outside_student_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select e.student_id from enrolment e
   where e.studio_id in (select app.scoped_admin_studio_ids()) and e.status = 'active' and e.deleted_at is null
     and e.class_id not in (select app.admin_scope_class_ids())
  union
  select t.student_id from trial t
   where t.studio_id in (select app.scoped_admin_studio_ids()) and t.student_id is not null and t.deleted_at is null
     and t.status in ('requested', 'booked') and t.class_id not in (select app.admin_scope_class_ids())
  union
  select w.student_id from waitlist_entry w
   where w.studio_id in (select app.scoped_admin_studio_ids()) and w.deleted_at is null
     and w.status in ('waiting', 'offered') and w.class_id not in (select app.admin_scope_class_ids())
$$;

-- What a limited administrator may change: a child wholly at their
-- locations, and a family all of whose children are.
create or replace function app.admin_write_student_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select x from app.admin_scope_student_ids() x
  except
  select y from app.admin_outside_student_ids() y
$$;

create or replace function app.admin_write_family_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select f from app.admin_scope_family_ids() f
   where f not in (select s.family_id from student s where s.id in (select app.admin_outside_student_ids()))
$$;

grant execute on function app.scoped_admin_studio_ids(), app.admin_outside_student_ids(),
  app.admin_write_student_ids(), app.admin_write_family_ids() to authenticated;

-- ── One call with the office's rights ──────────────────────────────────────
-- Rows exist only inside the call that made them (deleted before it returns,
-- discarded with it if it fails). No grant to any client role, so nothing
-- outside these functions can read or write it.
create table scope_grant (
  studio_id uuid not null references studio(id) on delete cascade,
  user_id   uuid not null,
  primary key (studio_id, user_id)
);
alter table scope_grant enable row level security;
alter table scope_grant force row level security;
revoke all on scope_grant from public;
grant all on scope_grant to service_role;

-- A limited administrator counts as the office while a wrapper below has
-- proved the call is within their locations. Otherwise as 0054.
create or replace function app.has_role(p_studio uuid, variadic p_roles app_role[])
  returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (select 1 from app.memberships() m
                  where m.studio_id = p_studio and m.role = any(p_roles)
                    and (m.role <> 'admin'
                         or not exists (
                           select 1 from membership mm join membership_location ml on ml.membership_id = mm.id
                            where mm.user_id = auth.uid() and mm.studio_id = p_studio
                              and mm.role = 'admin' and mm.deleted_at is null)
                         or exists (select 1 from scope_grant g where g.studio_id = p_studio and g.user_id = auth.uid())))
$$;

-- Opens the office's rights for this call when the caller is a limited
-- administrator and the call is in scope. Returns the studio when it did.
create or replace function app.scope_open(p_studio uuid, p_in_scope boolean) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if p_studio is null or not coalesce(p_in_scope, false) or auth.uid() is null then return null; end if;
  if app.in_read_only_tx() or not app.studio_writable(p_studio) then return null; end if;
  -- An owner or all-location administrator needs nothing; inside an open
  -- call this is already true, so nested calls leave the grant alone.
  if app.is_admin(p_studio) or not app.is_scoped_admin(p_studio) then return null; end if;
  insert into scope_grant (studio_id, user_id) values (p_studio, auth.uid()) on conflict do nothing;
  return p_studio;
end $$;

create or replace function app.scope_close(p_studio uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if p_studio is not null then
    delete from scope_grant where studio_id = p_studio and user_id = auth.uid();
  end if;
end $$;

-- In scope, by the row a call is about.
create or replace function app.scope_open_class(p_class uuid) returns uuid
  language sql security definer set search_path = public, app, pg_temp as $$
  select app.scope_open((select studio_id from class where id = p_class),
                        p_class in (select app.admin_scope_class_ids()))
$$;
create or replace function app.scope_open_session(p_session uuid) returns uuid
  language sql security definer set search_path = public, app, pg_temp as $$
  select app.scope_open((select studio_id from class_session where id = p_session),
                        p_session in (select app.admin_scope_session_ids()))
$$;
create or replace function app.scope_open_family(p_family uuid) returns uuid
  language sql security definer set search_path = public, app, pg_temp as $$
  select app.scope_open((select studio_id from family where id = p_family),
                        p_family in (select app.admin_write_family_ids()))
$$;
create or replace function app.scope_open_invoice(p_invoice uuid) returns uuid
  language sql security definer set search_path = public, app, pg_temp as $$
  select app.scope_open_family((select family_id from invoice where id = p_invoice))
$$;

revoke all on function app.scope_open(uuid, boolean), app.scope_close(uuid), app.scope_open_class(uuid),
  app.scope_open_session(uuid), app.scope_open_family(uuid), app.scope_open_invoice(uuid) from public;

-- ── Direct writes ──────────────────────────────────────────────────────────
-- A family wholly at their locations: every child in it (a child just added
-- included, so the insert can return it).
create policy student_scoped_family_read on student for select
  using (deleted_at is null and family_id in (select app.admin_write_family_ids()));
create policy student_scoped_admin_insert on student for insert
  with check (family_id in (select app.admin_write_family_ids()));
create policy student_scoped_admin_update on student for update
  using (deleted_at is null and id in (select app.admin_write_student_ids()))
  with check (id in (select app.admin_write_student_ids()) and family_id in (select app.admin_scope_family_ids()));

create policy family_scoped_admin_update on family for update
  using (deleted_at is null and id in (select app.admin_write_family_ids()))
  with check (id in (select app.admin_write_family_ids()));

create policy guardian_scoped_admin_insert on guardian for insert
  with check (family_id in (select app.admin_write_family_ids()));
create policy guardian_scoped_admin_update on guardian for update
  using (deleted_at is null and family_id in (select app.admin_write_family_ids()))
  with check (family_id in (select app.admin_write_family_ids()));

create policy emergency_scoped_admin_write on emergency_contact for all
  using (deleted_at is null and student_id in (select app.admin_write_student_ids()))
  with check (student_id in (select app.admin_write_student_ids()));
create policy medical_scoped_admin_write on medical_record for all
  using (deleted_at is null and student_id in (select app.admin_write_student_ids()))
  with check (student_id in (select app.admin_write_student_ids()));

-- A place in one of their classes, for a child with nothing elsewhere.
create policy enrolment_scoped_admin_insert on enrolment for insert
  with check (class_id in (select app.admin_scope_class_ids()) and student_id in (select app.admin_write_student_ids()));
create policy enrolment_scoped_admin_update on enrolment for update
  using (deleted_at is null and class_id in (select app.admin_scope_class_ids()))
  with check (class_id in (select app.admin_scope_class_ids()));

create policy attendance_scoped_admin_write on attendance_record for all
  using (deleted_at is null and session_id in (select app.admin_scope_session_ids()))
  with check (session_id in (select app.admin_scope_session_ids()));

-- Messages: the conversation with a family at their locations, and notices
-- to their classes. Not school-wide announcements.
create policy comm_scoped_admin_read on communication for select
  using (deleted_at is null and (family_id in (select app.admin_scope_family_ids())
         or (kind = 'class_broadcast' and class_id in (select app.admin_scope_class_ids()))));
create policy comm_scoped_admin_insert on communication for insert
  with check ((kind = 'direct' and family_id in (select app.admin_scope_family_ids()))
           or (kind = 'class_broadcast' and class_id in (select app.admin_scope_class_ids())));

-- The register window applies to a limited administrator as to the office
-- (0048 let anyone the policies refused through untouched; they are no
-- longer refused). Otherwise unchanged.
create or replace function app.guard_register_window() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare w record;
begin
  if auth.uid() is null or current_setting('role', true) = 'service_role' then return new; end if;
  -- Anyone else who may not write this register is refused by the policies.
  if not (app.is_admin(new.studio_id)
          or new.session_id in (select app.admin_scope_session_ids())
          or exists (select 1 from class_session cs where cs.id = new.session_id
            and cs.class_id in (select app.teacher_class_ids()))) and new.mark_kind <> 'reported' then
    return new;
  end if;
  select * into w from app.register_window(new.session_id);
  if w.state is null or w.state = 'open' then return new; end if;
  if new.mark_kind = 'reported' and w.state = 'early' then return new; end if;
  if app.is_admin(new.studio_id) and coalesce(current_setting('app.amend_reason', true), '') <> '' then return new; end if;
  if w.state = 'early' then
    raise exception 'REGISTER_LOCKED: this register opens at % — % minutes before the class',
      to_char(w.opens_at at time zone (select timezone from studio where id = new.studio_id), 'HH24:MI "on" FMDay FMDD FMMonth'),
      (select register_opens_before_min from studio where id = new.studio_id)
      using errcode = 'check_violation';
  end if;
  raise exception 'REGISTER_LOCKED: this register can no longer be changed — ask the office to amend it'
    using errcode = 'check_violation';
end $$;

-- A limited administrator places children in their own classes with the
-- office's judgement on age (0046), not the families' rule. Otherwise unchanged.
create or replace function app.enforce_class_age() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; on_day date; cls uuid; dob date; nm text;
begin
  if coalesce(current_setting('role', true), 'none') not in ('authenticated', 'anon') then return new; end if;
  if tg_table_name <> 'drop_in_booking' then cls := new.class_id; end if;
  if tg_table_name = 'enrolment' then
    if new.status <> 'active' then return new; end if;
    if tg_op = 'UPDATE' and new.class_id = old.class_id and new.student_id = old.student_id and old.status = 'active' then
      return new;
    end if;
    on_day := greatest(coalesce(new.started_on, current_date), current_date);
  elsif tg_table_name = 'waitlist_entry' then
    if new.status not in ('waiting', 'offered') then return new; end if;
    if tg_op = 'UPDATE' and new.class_id = old.class_id and new.student_id = old.student_id then return new; end if;
    on_day := current_date;
  elsif tg_table_name = 'trial' then
    if new.status not in ('requested', 'booked') then return new; end if;
    if tg_op = 'UPDATE' and new.class_id = old.class_id and new.student_id is not distinct from old.student_id
       and new.session_id is not distinct from old.session_id then return new; end if;
    select starts_at::date into on_day from class_session where id = new.session_id;
  else -- drop_in_booking
    if new.status not in ('booked', 'held') then return new; end if;
    select cs.class_id, cs.starts_at::date into cls, on_day from class_session cs where cs.id = new.session_id;
  end if;
  if tg_table_name = 'trial' and new.student_id is null then
    select e.child_dob, e.child_name into dob, nm from enquiry e where e.id = new.enquiry_id;
  else
    select * into s from student where id = new.student_id;
    dob := s.date_of_birth; nm := s.first_name;
  end if;
  perform app.check_class_age(cls, dob, on_day, nm, app.is_admin((select studio_id from class where id = cls))
                                                     or cls in (select app.admin_scope_class_ids()));
  return new;
end $$;

-- ── The office's functions, for rows in scope ──────────────────────────────
-- Each original keeps its body and checks under a new name, callable only
-- from here. Functions defined later with the same name replace a wrapper,
-- which only takes the extra reach away again (fails safe).

alter function app.withdraw_enrolment(uuid, text) rename to withdraw_enrolment_office;
create function app.withdraw_enrolment(p_id uuid, p_reason text default null) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g uuid; r uuid;
begin
  g := app.scope_open_class((select class_id from enrolment where id = p_id));
  r := app.withdraw_enrolment_office(p_id, p_reason);
  perform app.scope_close(g);
  return r;
end $$;

alter function app.transfer_enrolment(uuid, uuid, text, date) rename to transfer_enrolment_office;
create function app.transfer_enrolment(p_enrolment uuid, p_to_class uuid, p_note text default null, p_on date default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g uuid; r uuid;
begin
  -- Both classes must be theirs.
  if p_to_class in (select app.admin_scope_class_ids()) then
    g := app.scope_open_class((select class_id from enrolment where id = p_enrolment));
  end if;
  r := app.transfer_enrolment_office(p_enrolment, p_to_class, p_note, p_on);
  perform app.scope_close(g);
  return r;
end $$;

alter function app.cancel_class_move(uuid) rename to cancel_class_move_office;
create function app.cancel_class_move(p_enrolment uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g uuid;
begin
  g := app.scope_open((select studio_id from enrolment where id = p_enrolment),
         (select bool_and(x.class_id in (select app.admin_scope_class_ids())) from enrolment x
           where x.id = p_enrolment or x.moved_to = p_enrolment
              or x.id = (select moved_to from enrolment where id = p_enrolment)));
  perform app.cancel_class_move_office(p_enrolment);
  perform app.scope_close(g);
end $$;

alter function app.offer_waitlist_place(uuid, integer) rename to offer_waitlist_place_office;
create function app.offer_waitlist_place(p_id uuid, p_days integer default null) returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g uuid; r boolean;
begin
  g := app.scope_open_class((select class_id from waitlist_entry where id = p_id));
  r := app.offer_waitlist_place_office(p_id, p_days);
  perform app.scope_close(g);
  return r;
end $$;

alter function app.close_register(uuid) rename to close_register_office;
create function app.close_register(p_session uuid) returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g uuid; r boolean;
begin
  g := app.scope_open_session(p_session);
  r := app.close_register_office(p_session);
  perform app.scope_close(g);
  return r;
end $$;

alter function app.amend_attendance(uuid, uuid, attendance_status, text) rename to amend_attendance_office;
create function app.amend_attendance(p_session uuid, p_student uuid, p_status attendance_status, p_reason text) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g uuid;
begin
  g := app.scope_open_session(p_session);
  perform app.amend_attendance_office(p_session, p_student, p_status, p_reason);
  perform app.scope_close(g);
end $$;

alter function app.create_invoice(uuid, jsonb, date, text, bigint, boolean, uuid) rename to create_invoice_office;
create function app.create_invoice(
  p_family uuid, p_items jsonb, p_due date default null, p_note text default null,
  p_discount_minor bigint default 0, p_issue boolean default true, p_term uuid default null) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g uuid; r uuid;
begin
  g := app.scope_open_family(p_family);
  r := app.create_invoice_office(p_family, p_items, p_due, p_note, p_discount_minor, p_issue, p_term);
  perform app.scope_close(g);
  return r;
end $$;

alter function app.issue_invoice(uuid) rename to issue_invoice_office;
create function app.issue_invoice(p_invoice uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g uuid;
begin
  g := app.scope_open_invoice(p_invoice);
  perform app.issue_invoice_office(p_invoice);
  perform app.scope_close(g);
end $$;

alter function app.void_invoice(uuid, text) rename to void_invoice_office;
create function app.void_invoice(p_invoice uuid, p_reason text) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g uuid;
begin
  g := app.scope_open_invoice(p_invoice);
  perform app.void_invoice_office(p_invoice, p_reason);
  perform app.scope_close(g);
end $$;

alter function app.issue_credit_note(uuid, bigint, text, text) rename to issue_credit_note_office;
create function app.issue_credit_note(p_invoice uuid, p_amount bigint, p_reason text, p_settle text default 'account') returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g uuid; r uuid;
begin
  g := app.scope_open_invoice(p_invoice);
  r := app.issue_credit_note_office(p_invoice, p_amount, p_reason, p_settle);
  perform app.scope_close(g);
  return r;
end $$;

alter function app.record_payment(uuid, bigint, text, uuid, text) rename to record_payment_office;
create function app.record_payment(
  p_family uuid, p_amount_minor bigint, p_method text, p_invoice uuid default null, p_note text default null) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g uuid; r uuid;
begin
  if p_invoice is null or (select family_id from invoice where id = p_invoice) = p_family then
    g := app.scope_open_family(p_family);
  end if;
  r := app.record_payment_office(p_family, p_amount_minor, p_method, p_invoice, p_note);
  perform app.scope_close(g);
  return r;
end $$;

alter function app.send_payment_reminders(uuid[], text, text) rename to send_payment_reminders_office;
create function app.send_payment_reminders(p_families uuid[], p_subject text, p_body text) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g uuid; r int; sid uuid;
begin
  select min(f.studio_id::text)::uuid into sid from family f where f.id = any(coalesce(p_families, '{}'));
  g := app.scope_open(sid, cardinality(coalesce(p_families, '{}')) > 0
         and not exists (select 1 from unnest(p_families) x where x not in (select app.admin_write_family_ids())));
  r := app.send_payment_reminders_office(p_families, p_subject, p_body);
  perform app.scope_close(g);
  return r;
end $$;

-- Removing a parent, an emergency contact, a medical record, a place, or a
-- message — each judged by the row it removes.
alter function app.soft_delete(text, uuid) rename to soft_delete_office;
create function app.soft_delete(p_table text, p_id uuid) returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g uuid; r boolean; sid uuid; ok boolean := false;
begin
  if p_table = 'guardian' then
    select studio_id, family_id in (select app.admin_write_family_ids()) into sid, ok from guardian where id = p_id;
  elsif p_table = 'emergency_contact' then
    select studio_id, student_id in (select app.admin_write_student_ids()) into sid, ok from emergency_contact where id = p_id;
  elsif p_table = 'medical_record' then
    select studio_id, student_id in (select app.admin_write_student_ids()) into sid, ok from medical_record where id = p_id;
  elsif p_table = 'enrolment' then
    select studio_id, class_id in (select app.admin_scope_class_ids()) into sid, ok from enrolment where id = p_id;
  elsif p_table = 'communication' then
    select studio_id, (family_id in (select app.admin_scope_family_ids())
                       or (kind = 'class_broadcast' and class_id in (select app.admin_scope_class_ids())))
      into sid, ok from communication where id = p_id;
  end if;
  g := app.scope_open(sid, ok);
  r := app.soft_delete_office(p_table, p_id);
  perform app.scope_close(g);
  return r;
end $$;

revoke all on function app.withdraw_enrolment_office(uuid, text), app.transfer_enrolment_office(uuid, uuid, text, date),
  app.cancel_class_move_office(uuid), app.offer_waitlist_place_office(uuid, integer), app.close_register_office(uuid),
  app.amend_attendance_office(uuid, uuid, attendance_status, text),
  app.create_invoice_office(uuid, jsonb, date, text, bigint, boolean, uuid), app.issue_invoice_office(uuid),
  app.void_invoice_office(uuid, text), app.issue_credit_note_office(uuid, bigint, text, text),
  app.record_payment_office(uuid, bigint, text, uuid, text), app.send_payment_reminders_office(uuid[], text, text),
  app.soft_delete_office(text, uuid) from public, authenticated, anon;

revoke all on function app.withdraw_enrolment(uuid, text), app.transfer_enrolment(uuid, uuid, text, date),
  app.cancel_class_move(uuid), app.offer_waitlist_place(uuid, integer), app.close_register(uuid),
  app.amend_attendance(uuid, uuid, attendance_status, text),
  app.create_invoice(uuid, jsonb, date, text, bigint, boolean, uuid), app.issue_invoice(uuid),
  app.void_invoice(uuid, text), app.issue_credit_note(uuid, bigint, text, text),
  app.record_payment(uuid, bigint, text, uuid, text), app.send_payment_reminders(uuid[], text, text),
  app.soft_delete(text, uuid) from public;
grant execute on function app.withdraw_enrolment(uuid, text), app.transfer_enrolment(uuid, uuid, text, date),
  app.cancel_class_move(uuid), app.offer_waitlist_place(uuid, integer), app.close_register(uuid),
  app.amend_attendance(uuid, uuid, attendance_status, text),
  app.create_invoice(uuid, jsonb, date, text, bigint, boolean, uuid), app.issue_invoice(uuid),
  app.void_invoice(uuid, text), app.issue_credit_note(uuid, bigint, text, text),
  app.record_payment(uuid, bigint, text, uuid, text), app.send_payment_reminders(uuid[], text, text),
  app.soft_delete(text, uuid) to authenticated, service_role;

-- ════════════════════════════════════════════════════════════════════════════
-- F11 · Plans
-- ════════════════════════════════════════════════════════════════════════════

-- On the plan: a child in a class, trial or waiting list now, or a record
-- just added and not placed yet. Not on it: a leaver — someone who was
-- placed before and is in nothing now, or whose leaving date has passed.
create or replace function app.student_on_plan(p_student uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.deleted_at is null and (
           exists (select 1 from enrolment e where e.student_id = s.id and e.status = 'active' and e.deleted_at is null)
        or exists (select 1 from trial t where t.student_id = s.id and t.status in ('requested', 'booked') and t.deleted_at is null)
        or exists (select 1 from waitlist_entry w where w.student_id = s.id and w.status in ('waiting', 'offered') and w.deleted_at is null)
        or ((s.left_on is null or s.left_on > current_date)
            and not exists (select 1 from enrolment e where e.student_id = s.id and e.deleted_at is null and e.status <> 'cancelled')
            and not exists (select 1 from trial t where t.student_id = s.id and t.deleted_at is null)
            and not exists (select 1 from waitlist_entry w where w.student_id = s.id and w.deleted_at is null)))
    from student s where s.id = p_student
$$;

create or replace function app.plan_student_count(p_studio uuid) returns integer
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select count(*)::int from student s where s.studio_id = p_studio and s.deleted_at is null and app.student_on_plan(s.id)
$$;
grant execute on function app.student_on_plan(uuid), app.plan_student_count(uuid) to authenticated;

create or replace function app.enforce_plan_limit() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p plan; used integer; cap integer; what text;
begin
  if new.deleted_at is not null then return new; end if;
  select pl.* into p from studio s join plan pl on pl.id = s.plan_id where s.id = new.studio_id;
  if p.id is null then return new; end if;
  case tg_table_name
    when 'student' then
      cap := p.max_students; what := 'students';
      used := app.plan_student_count(new.studio_id);
    when 'location' then
      cap := p.max_locations; what := 'locations';
      select count(*) into used from location where studio_id = new.studio_id and deleted_at is null;
    when 'staff_member' then
      cap := p.max_staff; what := 'staff';
      select count(*) into used from staff_member where studio_id = new.studio_id and deleted_at is null;
  end case;
  if cap is not null and used >= cap then
    raise exception 'PLAN_LIMIT: The % plan includes up to % %. Ask Swayvo to move you to a larger plan.',
      p.name, cap, what using errcode = 'check_violation';
  end if;
  return new;
end $$;

-- A leaver coming back counts again, so their return is checked too.
create or replace function app.enforce_plan_on_return() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p plan;
begin
  if new.student_id is null or new.deleted_at is not null then return new; end if;
  -- Statuses as text: one function serves two tables with different enums.
  if new.status::text not in ('active', 'waiting', 'offered') then return new; end if;
  if tg_op = 'UPDATE' and old.student_id is not distinct from new.student_id and old.deleted_at is null
     and old.status::text in ('active', 'waiting', 'offered') then
    return new;
  end if;
  if app.student_on_plan(new.student_id) then return new; end if;
  select pl.* into p from studio s join plan pl on pl.id = s.plan_id where s.id = new.studio_id;
  if p.id is not null and p.max_students is not null and app.plan_student_count(new.studio_id) >= p.max_students then
    raise exception 'PLAN_LIMIT: The % plan includes up to % students, and % has left, so coming back would go over it. Ask Swayvo to move you to a larger plan.',
      p.name, p.max_students, (select first_name from student where id = new.student_id) using errcode = 'check_violation';
  end if;
  return new;
end $$;
create trigger enrolment_plan_return before insert or update of status, student_id, deleted_at on enrolment
  for each row execute function app.enforce_plan_on_return();
create trigger waitlist_plan_return before insert or update of status, student_id, deleted_at on waitlist_entry
  for each row execute function app.enforce_plan_on_return();

-- ── Plans anyone may see (the signup page), without the internals ─────────
create or replace function app.public_plans()
  returns table (code text, name text, price_minor integer, max_students integer, max_locations integer,
                 max_staff integer, is_trial boolean)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select p.code, p.name, p.price_minor, p.max_students, p.max_locations, p.max_staff, p.is_trial
    from plan p where p.active order by p.sort, p.price_minor
$$;
grant execute on function app.public_plans() to anon, authenticated;

-- ── An owner changes plan ─────────────────────────────────────────────────
-- Payments for plans are not connected: the change takes effect now, and
-- Swayvo invoices the school as before. Moving to a plan smaller than what
-- the school already uses is refused rather than leaving it over the limit.
create or replace function app.change_plan(p_plan_code text) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; st studio; np plan; op plan; n_students int; n_loc int; n_staff int; too text[] := '{}';
begin
  select m.studio_id into sid from app.memberships() m where m.role = 'owner' limit 1;
  if sid is null then
    raise exception 'FORBIDDEN: only an owner can change the plan' using errcode = 'insufficient_privilege';
  end if;
  if app.in_read_only_tx() then
    raise exception 'FORBIDDEN: read-only' using errcode = 'insufficient_privilege';
  end if;
  select * into st from studio where id = sid;
  if st.status not in ('trialling', 'active') then
    raise exception 'INVALID: this account is %; Swayvo changes its plan', replace(st.status, '_', ' ') using errcode = 'check_violation';
  end if;
  select * into np from plan where code = p_plan_code and active;
  if np.id is null or np.is_trial then
    raise exception 'INVALID: choose one of the plans on offer' using errcode = 'check_violation';
  end if;
  select * into op from plan where id = st.plan_id;
  if op.id = np.id then return np.name; end if;
  n_students := app.plan_student_count(sid);
  select count(*) into n_loc from location where studio_id = sid and deleted_at is null;
  select count(*) into n_staff from staff_member where studio_id = sid and deleted_at is null;
  if np.max_students is not null and n_students > np.max_students then too := too || format('%s students', n_students); end if;
  if np.max_locations is not null and n_loc > np.max_locations then too := too || format('%s locations', n_loc); end if;
  if np.max_staff is not null and n_staff > np.max_staff then too := too || format('%s staff', n_staff); end if;
  if cardinality(too) > 0 then
    raise exception 'INVALID: % is too small: the school has % now', np.name, array_to_string(too, ', ') using errcode = 'check_violation';
  end if;
  update studio set plan_id = np.id, updated_at = now() where id = sid;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'plan', 'studio', sid,
          format('Plan changed by the owner from %s to %s (%s a month). Swayvo invoices the school; card payment for plans is not connected',
                 coalesce(op.name, 'none'), np.name, '£' || to_char(np.price_minor / 100.0, 'FM999,990.00')));
  return np.name;
end $$;
revoke all on function app.change_plan(text) from public;
grant execute on function app.change_plan(text) to authenticated;

-- ── Start your school ──────────────────────────────────────────────────────
create table platform_signup (
  id         boolean primary key default true check (id),
  open       boolean not null default true,
  updated_at timestamptz not null default now()
);
insert into platform_signup (id, open) values (true, true);
alter table platform_signup enable row level security;
alter table platform_signup force row level security;
create policy platform_signup_read on platform_signup for select using (app.is_platform_admin());
grant select on platform_signup to authenticated;
grant all on platform_signup to service_role;

create or replace function app.signups_open() returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce((select open from platform_signup), false)
$$;
grant execute on function app.signups_open() to anon, authenticated;

create or replace function app.platform_set_signups(p_open boolean) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_platform_super() then
    raise exception 'FORBIDDEN: only a Swayvo super admin can open or close signups' using errcode = 'insufficient_privilege';
  end if;
  update platform_signup set open = coalesce(p_open, false), updated_at = now();
end $$;
revoke all on function app.platform_set_signups(boolean) from public;
grant execute on function app.platform_set_signups(boolean) to authenticated;

-- A new school on the trial plan, and its owner's invitation, as the
-- platform console makes them. The token is returned once. Anyone may call
-- it, so it is limited: one start per email a day, and a ceiling per hour.
create or replace function app.start_school(p_name text, p_owner_name text, p_owner_email text)
  returns table (studio_id uuid, invitation_token text, trial_ends_on date)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare sid uuid; pid uuid; slug_ text; n int := 1; tok text; em text := lower(btrim(coalesce(p_owner_email, ''))); ends date;
begin
  if not app.signups_open() then
    raise exception 'UNAVAILABLE: new schools are not being taken online at the moment. Contact Swayvo to start one' using errcode = 'insufficient_privilege';
  end if;
  if length(btrim(coalesce(p_name, ''))) not between 2 and 120 then
    raise exception 'INVALID: the school needs a name' using errcode = 'check_violation';
  end if;
  if length(btrim(coalesce(p_owner_name, ''))) not between 2 and 120 then
    raise exception 'INVALID: say who you are' using errcode = 'check_violation';
  end if;
  if em !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(em) > 254 then
    raise exception 'INVALID: that email address does not look right' using errcode = 'check_violation';
  end if;
  if exists (select 1 from studio_invitation i join audit_log a on a.entity_id = i.studio_id and a.action = 'signup'
              where i.email = em and i.role = 'owner' and i.created_at > now() - interval '1 day') then
    raise exception 'INVALID: a school was started with this email today. Use the link you were given, or contact Swayvo' using errcode = 'check_violation';
  end if;
  if (select count(*) from audit_log where action = 'signup' and at > now() - interval '1 hour') >= 20 then
    raise exception 'UNAVAILABLE: a lot of schools are starting right now. Try again in an hour' using errcode = 'check_violation';
  end if;
  select id into pid from plan where is_trial and active order by sort limit 1;
  if pid is null then
    raise exception 'UNAVAILABLE: there is no trial plan to start on. Contact Swayvo' using errcode = 'check_violation';
  end if;

  slug_ := trim(both '-' from regexp_replace(lower(btrim(p_name)), '[^a-z0-9]+', '-', 'g'));
  if slug_ = '' then slug_ := 'school'; end if;
  while exists (select 1 from studio where slug = case when n = 1 then slug_ else slug_ || '-' || n end) loop
    n := n + 1;
  end loop;
  if n > 1 then slug_ := slug_ || '-' || n; end if;

  ends := current_date + 30;
  insert into studio (name, slug, plan_id, status, trial_ends_on, contact_email)
  values (btrim(p_name), slug_, pid, 'trialling', ends, em)
  returning id into sid;

  tok := app.new_token();
  insert into studio_invitation (studio_id, email, full_name, role, token_hash)
  values (sid, em, btrim(p_owner_name), 'owner', app.hash_token(tok));

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, null, 'signup', 'studio', sid, 'School started online by its owner; owner invited: ' || em);
  return query select sid, tok, ends;
end $$;
revoke all on function app.start_school(text, text, text) from public;
grant execute on function app.start_school(text, text, text) to anon, authenticated;

-- ════════════════════════════════════════════════════════════════════════════
-- U8 · Money per location
-- ════════════════════════════════════════════════════════════════════════════
-- Each issued invoice is shared between locations by the value of its class
-- lines; lines with no class (a registration fee, a discount) follow the
-- same shares. An invoice with no class lines at all follows the family's
-- current classes. Payments follow their invoice, or the family's classes
-- when they are not against one. Anything that cannot be placed is shown
-- with no location. security_invoker: the reader's own access rules apply.
create view location_money with (security_invoker = true) as
with fam as (
  select s.family_id, c.location_id, count(*)::numeric as w
    from enrolment e join student s on s.id = e.student_id join class c on c.id = e.class_id
   where e.status = 'active' and e.deleted_at is null and c.deleted_at is null
   group by s.family_id, c.location_id
),
fam_share as (
  select family_id, location_id, w / sum(w) over (partition by family_id) as share from fam
),
inv as (
  select i.* from invoice i where i.deleted_at is null and i.status not in ('draft', 'void')
),
lines as (
  select ii.invoice_id, c.location_id, sum(greatest(ii.total_minor, 0))::numeric as w
    from invoice_item ii join class c on c.id = ii.class_id
   where ii.deleted_at is null
   group by ii.invoice_id, c.location_id
),
inv_share as (
  select l.invoice_id, l.location_id, l.w / nullif(sum(l.w) over (partition by l.invoice_id), 0) as share
    from lines l where l.w > 0
  union all
  select inv.id, fs.location_id, fs.share from inv join fam_share fs on fs.family_id = inv.family_id
   where not exists (select 1 from lines l where l.invoice_id = inv.id and l.w > 0)
),
inv_placed as (
  select inv.studio_id, inv.id, s.location_id, coalesce(s.share, 1) as share, inv.total_minor, inv.paid_minor,
         inv.status, inv.issued_on, inv.due_on
    from inv left join inv_share s on s.invoice_id = inv.id
),
pay as (
  select p.studio_id, coalesce(isr.location_id, fs.location_id) as location_id,
         coalesce(isr.share, fs.share, 1) * (p.amount_minor - p.refunded_minor) as amount
    from payment p
    left join inv_share isr on isr.invoice_id = p.invoice_id
    left join fam_share fs on p.invoice_id is null and fs.family_id = p.family_id
   where p.deleted_at is null and p.succeeded_at >= now() - interval '30 days' and p.method not in ('account', 'credit')
),
figures as (
  select studio_id, location_id,
         share * total_minor * (issued_on > current_date - 30)::int as billed_30d,
         share * (total_minor - paid_minor) * (status in ('issued', 'part_paid'))::int as outstanding,
         share * (total_minor - paid_minor) * (status in ('issued', 'part_paid') and due_on < current_date)::int as overdue,
         0::numeric as collected_30d
    from inv_placed
  union all
  select studio_id, location_id, 0, 0, 0, amount from pay
)
select m.studio_id, m.location_id, l.name as location,
       round(sum(m.billed_30d))::bigint as billed_30d_minor,
       round(sum(m.outstanding))::bigint as outstanding_minor,
       round(sum(m.overdue))::bigint as overdue_minor,
       round(sum(m.collected_30d))::bigint as collected_30d_minor
  from figures m left join location l on l.id = m.location_id
 group by m.studio_id, m.location_id, l.name;
grant select on location_money to authenticated;

-- ════════════════════════════════════════════════════════════════════════════
-- Retention from imported history
-- ════════════════════════════════════════════════════════════════════════════
-- Imported terms are free text ("Summer 2025", "Autumn term 2024"). Ranked by
-- the year in the name, then the season, so the most recent can be found.
create or replace function app.period_rank(p_period text) returns integer
  language sql immutable as $$
  select coalesce((select max(m[1]::int) from regexp_matches(coalesce(p_period, ''), '((?:19|20)\d\d)', 'g') m), 0) * 10
       + case when p_period ~* '(autumn|fall|michaelmas|sep|oct|nov|dec)' then 3
              when p_period ~* '(summer|trinity|may|jun|jul|aug)' then 2
              when p_period ~* '(spring|easter|lent|feb|mar|apr)' then 1
              else 0 end
$$;
grant execute on function app.period_rank(text) to authenticated;

-- ── 0063_teach_round4.sql ─────────────────────────────────────────────────
-- ============================================================================
-- 0063 · Teaching, round 4 (round-2 panel: U6, U10, U11, U14, F9, F14)
-- ----------------------------------------------------------------------------
-- U6   app.my_clashes: which of a teacher's sessions overlap which other one
--      (travel time included, the same rule as app.my_agenda), so Today's list
--      can say "Clash · overlaps Junior Tap 16:30" and not only the grid.
-- U11  app.support_needs gains this term's attendance, so children with low
--      attendance are on "May need support" with the reason in words.
-- U14  app.request_media_consent: from the material sheet, ask the families of
--      named children with no consent recorded, in the app. Neutral wording;
--      never asks a family who has said no; at most once a fortnight.
-- F9   app.class_progress: a class's children × skills, read only, for staff
--      who teach it. Nothing for a notes-only class; draft levels flagged.
-- F14  staff_member.register_only: a teacher's own "just registers" setting.
-- ============================================================================

-- ── U6 · Clash partners ────────────────────────────────────────────────────
-- For each of the caller's live sessions starting in [p_from, p_to): the other
-- sessions of hers it overlaps, or comes too close to for travel. A session at
-- a school that shares busy times only is named "Busy".
create or replace function app.my_clashes(p_from timestamptz, p_to timestamptz)
  returns table (session_id uuid, other_session_id uuid, other_name text, other_starts_at timestamptz,
                 other_ends_at timestamptz, other_school text, other_location text, same_school boolean)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare me uuid := auth.uid(); home uuid; travel interval;
begin
  if me is null then return; end if;
  if p_from is null or p_to is null or p_to <= p_from or p_to - p_from > interval '35 days' then
    raise exception 'INVALID: clashes are checked over up to 35 days' using errcode = 'check_violation';
  end if;
  home := app.agenda_home(me);
  travel := make_interval(mins => coalesce((select agenda_travel_min from user_account where id = me), 30));
  return query
  with a as (
    select x.*, (x.studio_id = home or x.sharing = 'details') as full_view
      from app.agenda_rows(me, p_from - interval '1 day', p_to + interval '1 day') x
  ),
  live as (select a.* from a where a.status in ('scheduled', 'moved') and (a.full_view or a.sharing = 'times'))
  select v.session_id, o.session_id,
         case when o.full_view then o.class_name else 'Busy' end,
         o.starts_at, o.ends_at, o.school_name,
         case when o.full_view then o.location end,
         o.studio_id = v.studio_id
    from live v
    join live o on o.session_id <> v.session_id
    join studio ost on ost.id = o.studio_id
   where v.starts_at >= p_from and v.starts_at < p_to
     and o.starts_at < v.ends_at + app.agenda_gap(v.studio_id, v.location_id, o.studio_id, o.location_id, ost.cover_travel_min, travel)
     and o.ends_at + app.agenda_gap(v.studio_id, v.location_id, o.studio_id, o.location_id, ost.cover_travel_min, travel) > v.starts_at
   order by v.starts_at, o.starts_at;
end $$;

-- ── U11 · Support needs, with attendance ───────────────────────────────────
-- As 0049, plus attendance this term (present or late, of the registers taken
-- since the term began) in the caller's own classes, the same figure as the
-- teacher's student list shows. The list is staff only, as before.
drop function if exists app.support_needs();
-- Written as set-wide steps rather than a subquery per child: the same
-- answers as 0049, read once for the whole list.
create function app.support_needs()
  returns table (student_id uuid, absence_streak int, last_here date, not_yet int, support_note text, attendance_pct int)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with mine as materialized (
    select s.id, s.studio_id, app.is_admin(s.studio_id) adm from student s
     where s.deleted_at is null and app.in_scope(s.studio_id)
       and (app.is_admin(s.studio_id) or (app.has_role(s.studio_id, 'teacher') and s.id in (select app.teacher_student_ids())))
  ),
  tc as materialized (select x as id from app.teacher_class_ids() x),
  recs as materialized (
    select a.student_id, a.status, cs.starts_at, cs.class_id, cs.studio_id
      from attendance_record a join class_session cs on cs.id = a.session_id
     where a.deleted_at is null and cs.starts_at <= now() and a.student_id in (select m.id from mine m)
  ),
  -- Registers in the caller's own classes (all of them, for the office).
  own as (select r.* from recs r join mine m on m.id = r.student_id where m.adm or r.class_id in (select t.id from tc t)),
  streak as (
    select x.student_id, count(*) filter (where x.seen = 0 and x.status in ('absent', 'excused'))::int n
      from (select o.student_id, o.status,
                   count(*) filter (where o.status in ('present', 'late'))
                     over (partition by o.student_id order by o.starts_at desc rows unbounded preceding) seen
              from own o) x
     group by x.student_id
  ),
  here as (select r.student_id, max(r.starts_at)::date d from recs r where r.status in ('present', 'late') group by r.student_id),
  terms as materialized (select st.id, app.current_term_start(st.id) ts from studio st where st.id in (select m.studio_id from mine m)),
  att as (
    select o.student_id, round(100.0 * count(*) filter (where o.status in ('present', 'late')) / nullif(count(*), 0))::int pct
      from own o join terms t on t.id = o.studio_id
     where o.starts_at >= t.ts
     group by o.student_id
  ),
  nys as (
    select l.student_id, count(*)::int n from (
      select distinct on (a.student_id, a.skill_id) a.student_id, a.level from skill_assessment a
       where a.student_id in (select m.id from mine m) and a.deleted_at is null and a.skill_id is not null
       order by a.student_id, a.skill_id, a.assessed_on desc, a.created_at desc) l
     where l.level = 'not_started' group by l.student_id
  )
  select m.id, coalesce(streak.n, 0), here.d, coalesce(nys.n, 0), n.note, att.pct
    from mine m
    left join streak on streak.student_id = m.id
    left join here on here.student_id = m.id
    left join nys on nys.student_id = m.id
    left join att on att.student_id = m.id
    left join student_support_note n on n.student_id = m.id
$$;
revoke all on function app.support_needs() from public;
grant execute on function app.support_needs() to authenticated;

-- ── U14 · Ask families for media consent ───────────────────────────────────
create table if not exists media_consent_request (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  resource_id  uuid not null references resource(id) on delete cascade,
  student_id   uuid not null references student(id) on delete cascade,
  kind         text not null,
  requested_by uuid references user_account(id) on delete set null,
  requested_at timestamptz not null default now()
);
create index if not exists media_consent_request_student on media_consent_request (student_id, kind, requested_at desc);
alter table media_consent_request enable row level security;
alter table media_consent_request force row level security;
drop policy if exists media_consent_request_staff on media_consent_request;
create policy media_consent_request_staff on media_consent_request for select using (app.is_staff(studio_id));
grant select on media_consent_request to authenticated;
grant all on media_consent_request to service_role;

-- Each named child with no consent recorded: tell their family's signed-up
-- guardians in the app. A child whose family said no is never asked again
-- from here (that is the family's answer), and nobody is asked twice about
-- the same kind of consent within 14 days.
create or replace function app.request_media_consent(p_resource uuid)
  returns table (asked int, families int, already_asked int, declined int, unreachable int)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r record; k text; ch record; eff boolean; n_g int; fams uuid[] := '{}';
begin
  asked := 0; already_asked := 0; declined := 0; unreachable := 0;
  select res.id, res.studio_id, res.kind, res.created_by, res.shows_children into r
    from resource res where res.id = p_resource and res.deleted_at is null;
  if r.id is null or not app.is_staff(r.studio_id) or not (
       app.is_admin(r.studio_id) or r.created_by = auth.uid()
       or exists (select 1 from resource_assignment a where a.resource_id = r.id and a.deleted_at is null
                    and a.scope = 'class' and a.class_id in (select app.teacher_class_ids()))) then
    raise exception 'FORBIDDEN: only staff who teach with this material can ask' using errcode = 'insufficient_privilege';
  end if;
  k := app.media_consent_kind(r.kind);
  for ch in select s.id, s.family_id, coalesce(s.preferred_name, s.first_name) as name
              from resource_child rc join student s on s.id = rc.student_id and s.deleted_at is null
             where rc.resource_id = r.id loop
    select e.granted into eff from app.consent_effective(ch.id, k) e;
    if eff is true then continue; end if;
    if eff is false then declined := declined + 1; continue; end if;
    if exists (select 1 from media_consent_request m where m.student_id = ch.id and m.kind = k
                 and m.requested_at > now() - interval '14 days') then
      already_asked := already_asked + 1; continue;
    end if;
    select count(*) into n_g from guardian g where g.family_id = ch.family_id and g.user_id is not null and g.deleted_at is null;
    if n_g = 0 then unreachable := unreachable + 1; continue; end if;
    perform app.notify_user(r.studio_id, g.user_id, 'consent_request',
              format('%s consent for %s', case k when 'video' then 'Video' else 'Photo' end, ch.name),
              format('%s''s class has material that shows %s. It stays with staff unless you give %s consent. You can answer on the Family page; either answer is fine.',
                     ch.name, ch.name, case k when 'video' then 'video' else 'photo' end),
              '/family/children/')
       from guardian g where g.family_id = ch.family_id and g.user_id is not null and g.deleted_at is null;
    insert into media_consent_request (studio_id, resource_id, student_id, kind, requested_by)
    values (r.studio_id, r.id, ch.id, k, auth.uid());
    asked := asked + 1;
    if not ch.family_id = any(fams) then fams := fams || ch.family_id; end if;
  end loop;
  families := coalesce(array_length(fams, 1), 0);
  if asked > 0 then
    insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
    values (r.studio_id, auth.uid(), 'create', 'media_consent_request', r.id,
            format('Asked %s %s for %s consent', families, case when families = 1 then 'family' else 'families' end, k));
  end if;
  return next;
end $$;
revoke all on function app.request_media_consent(uuid) from public;
grant execute on function app.request_media_consent(uuid) to authenticated;

-- ── F9 · Class progress matrix ─────────────────────────────────────────────
-- Every active child in the class × every skill of the class's style, with
-- the latest level (drafts included, flagged), and the level before it when
-- the class tracks in full. Empty for a notes-only class, for children whose
-- family opted out of skill tracking, and for anyone who doesn't teach it.
create or replace function app.class_progress(p_class uuid)
  returns table (student_id uuid, student_name text, framework_id uuid, framework text, skill_id uuid, skill text,
                 ord smallint, level assessment_level, assessed_on date, published boolean, previous assessment_level, depth text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare c record; d text;
begin
  select cl.id, cl.studio_id, cl.dance_style_id into c from class cl where cl.id = p_class and cl.deleted_at is null;
  if c.id is null or not app.in_scope(c.studio_id) then return; end if;
  if not (app.is_admin(c.studio_id) or (app.has_role(c.studio_id, 'teacher') and p_class in (select app.teacher_class_ids()))) then
    return;
  end if;
  d := app.class_depth(p_class);
  if app.depth_rank(d) < 2 then return; end if;
  return query
  with kids as (
    select distinct s.id, coalesce(s.preferred_name, s.first_name) || ' ' || s.last_name as nm, s.last_name ln, s.first_name fn
      from enrolment e join student s on s.id = e.student_id and s.deleted_at is null
     where e.class_id = p_class and e.status = 'active' and e.deleted_at is null and not s.skill_tracking_opt_out
  ),
  sk as (
    select f.id fid, f.name fname, fs.id sid, fs.name sname, fs.position pos
      from skill_framework f join framework_skill fs on fs.framework_id = f.id and fs.deleted_at is null
     where f.deleted_at is null and f.studio_id = c.studio_id and f.dance_style_id = c.dance_style_id
  )
  select k.id, k.nm, sk.fid, sk.fname, sk.sid, sk.sname, sk.pos, l.level, l.assessed_on, l.published_at is not null,
         case when d = 'full' then pv.level end, d
    from kids k cross join sk
    left join lateral (select a.level, a.assessed_on, a.published_at from skill_assessment a
                        where a.student_id = k.id and a.skill_id = sk.sid and a.deleted_at is null
                        order by a.assessed_on desc, a.created_at desc limit 1) l on true
    left join lateral (select a.level from skill_assessment a
                        where a.student_id = k.id and a.skill_id = sk.sid and a.deleted_at is null
                        order by a.assessed_on desc, a.created_at desc offset 1 limit 1) pv on true
   order by k.ln, k.fn, k.id, sk.fname, sk.pos;
end $$;
revoke all on function app.class_progress(uuid) from public;
grant execute on function app.class_progress(uuid) to authenticated;

-- ── F14 · Register-only mode, per teacher ──────────────────────────────────
alter table staff_member add column if not exists register_only boolean not null default false;

create or replace function app.my_register_only() returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(bool_or(sm.register_only), false) from staff_member sm
   where sm.user_id = auth.uid() and sm.deleted_at is null and sm.studio_id in (select app.studio_ids())
$$;

-- A personal preference: it follows the teacher to every school she works at.
create or replace function app.set_register_only(p_on boolean) returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare n int;
begin
  if auth.uid() is null or p_on is null then
    raise exception 'INVALID: sign in and choose on or off' using errcode = 'check_violation';
  end if;
  update staff_member set register_only = p_on, updated_at = now() where user_id = auth.uid() and deleted_at is null;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'FORBIDDEN: only staff have this setting' using errcode = 'insufficient_privilege'; end if;
  return p_on;
end $$;
revoke all on function app.my_register_only(), app.set_register_only(boolean), app.my_clashes(timestamptz, timestamptz) from public;
grant execute on function app.my_register_only(), app.set_register_only(boolean), app.my_clashes(timestamptz, timestamptz) to authenticated;

-- ── 0065_safeguarding_round4.sql ──────────────────────────────────────────
-- ============================================================================
-- 0065 · Safeguarding, round 4 (docs/review/round2/REPORT.md F1, F13, N-01 to
--        N-06, and the consent snapshot for shows)
-- ----------------------------------------------------------------------------
-- 1. A deputy safeguarding lead, and the school's route outside the app (the
--    local authority designated officer, LADO). The deputy reads and acts on
--    concerns exactly as the lead does.
-- 2. Concerns are routed from who is actually there. Each concern records who
--    was told; the raiser's receipt says exactly that. With no lead named it
--    goes to the owner, and the outside route is shown. An allegation about
--    the owner with no lead (or about the only reader) is still recorded,
--    nobody in the school is told, the raiser is shown the outside route, and
--    a lead named later is told it is waiting.
-- 3. Every member of staff can be the subject of an allegation: owners and
--    office staff with no timetable record too (subject_user_id). Staff checks
--    can be recorded for anyone on the staff, not only teachers.
-- 4. Concerns about adults and staff can name the children involved. The
--    child's record shows the link to the lead and the owner only, and
--    retention holds those children while the concern is kept.
-- 5. Referral fields on actions, and a printable chronology for a concern,
--    logged when opened, printed or exported.
-- 6. A school setting, on by default: material marked as showing children
--    cannot be an outside link. Existing ones are hidden from families while
--    it is on and listed for the office.
-- 7. Holds have a review date, so a hold is looked at again rather than kept
--    for ever by default.
-- 8. A consent snapshot for an event: who may be photographed or filmed, as
--    at a chosen time.
-- ============================================================================

-- ── 1. Lead, deputy, outside route ─────────────────────────────────────────
alter table studio add column if not exists dsl_deputy_user_id uuid references user_account(id) on delete set null;
alter table studio add column if not exists safeguarding_outside_route text
  check (safeguarding_outside_route is null or length(safeguarding_outside_route) <= 600);
alter table studio add column if not exists block_child_media_links boolean not null default true;

-- Internal: is this user a live member of staff here?
create or replace function app.staff_user_live(p_user uuid, p_studio uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select p_user is not null and exists (select 1 from membership m where m.user_id = p_user and m.studio_id = p_studio
                   and m.deleted_at is null and m.role in ('owner', 'admin', 'teacher'));
$$;

-- As 0030, plus the deputy.
create or replace function app.is_safeguarding_lead(p_studio uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select auth.uid() is not null and (app.has_role(p_studio, 'owner')
    or exists (select 1 from studio s where s.id = p_studio
                  and (s.dsl_user_id = auth.uid() or s.dsl_deputy_user_id = auth.uid()) and app.is_staff(p_studio)));
$$;

-- ── 2./3. Concerns: subject user, who was told, children involved ─────────
alter table safeguarding_concern add column if not exists subject_user_id uuid references user_account(id) on delete set null;
alter table safeguarding_concern add column if not exists told_user_ids uuid[] not null default '{}';
alter table safeguarding_concern add column if not exists routing_note text;
update safeguarding_concern c set subject_user_id = sm.user_id
  from staff_member sm where sm.id = c.subject_staff_id and c.subject_user_id is null and sm.user_id is not null;

create table if not exists safeguarding_concern_child (
  concern_id  uuid not null references safeguarding_concern(id) on delete cascade,
  student_id  uuid not null references student(id) on delete cascade,
  studio_id   uuid not null references studio(id) on delete cascade,
  added_by    uuid references user_account(id) on delete set null,
  added_at    timestamptz not null default now(),
  primary key (concern_id, student_id)
);
create index if not exists safeguarding_concern_child_student on safeguarding_concern_child (student_id);
alter table safeguarding_concern_child enable row level security;
alter table safeguarding_concern_child force row level security;
grant all on safeguarding_concern_child to service_role;

-- The subject of an allegation never reads it: by their staff record or,
-- for office staff and owners with none, by their login.
create or replace function app.can_read_concern(p_concern uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (select 1 from safeguarding_concern c
                  where c.id = p_concern and app.is_safeguarding_lead(c.studio_id)
                    and c.subject_user_id is distinct from auth.uid()
                    and not exists (select 1 from staff_member sm where sm.id = c.subject_staff_id and sm.user_id = auth.uid()));
$$;

-- Who reads concerns here, for the raise form and the receipt. Any member of
-- staff may ask: it names the lead, the deputy and the owners, and the route
-- outside the app.
create or replace function app.concern_routing(p_studio uuid) returns jsonb
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare s record;
begin
  if not app.is_staff(p_studio) then return null; end if;
  select st.dsl_user_id, st.dsl_deputy_user_id, st.safeguarding_outside_route into s from studio st where st.id = p_studio;
  return jsonb_build_object(
    'lead', (select jsonb_build_object('user_id', u.id, 'name', u.full_name) from user_account u
              where u.id = s.dsl_user_id and app.staff_user_live(u.id, p_studio)),
    'deputy', (select jsonb_build_object('user_id', u.id, 'name', u.full_name) from user_account u
              where u.id = s.dsl_deputy_user_id and app.staff_user_live(u.id, p_studio)),
    'owners', coalesce((select jsonb_agg(jsonb_build_object('user_id', u.id, 'name', u.full_name) order by u.full_name)
              from membership m join user_account u on u.id = m.user_id
             where m.studio_id = p_studio and m.role = 'owner' and m.deleted_at is null), '[]'::jsonb),
    'outside_route', nullif(btrim(coalesce(s.safeguarding_outside_route, '')), ''));
end $$;

-- Everyone on the staff, for the allegation picker and staff checks: each
-- login with a staff role (owner, office, teacher), plus timetable-only
-- teachers with no login. One row per person.
create or replace function app.safeguarding_staff(p_studio uuid)
  returns table (staff_id uuid, user_id uuid, name text, role text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_staff(p_studio) then return; end if;
  return query
  with logins as (
    select distinct on (m.user_id) m.user_id, u.full_name, m.role::text as role
      from membership m join user_account u on u.id = m.user_id
     where m.studio_id = p_studio and m.deleted_at is null and m.role in ('owner', 'admin', 'teacher')
     order by m.user_id, case m.role when 'owner' then 1 when 'admin' then 2 else 3 end)
  select (select sm.id from staff_member sm where sm.studio_id = p_studio and sm.user_id = l.user_id
             and sm.deleted_at is null order by (sm.status = 'active') desc, sm.created_at limit 1),
         l.user_id, coalesce((select sm.display_name from staff_member sm where sm.studio_id = p_studio and sm.user_id = l.user_id
             and sm.deleted_at is null and sm.status = 'active' limit 1), l.full_name), l.role
    from logins l
  union all
  select sm.id, null::uuid, sm.display_name, 'teacher'
    from staff_member sm
   where sm.studio_id = p_studio and sm.deleted_at is null and sm.status = 'active' and sm.user_id is null
   order by 3;
end $$;

-- Raise a concern. Returns the receipt: who was told, who was not and why,
-- and the route outside the app. p_subject_user names a member of staff by
-- login (office staff and owners have no timetable record).
create or replace function app.record_concern(
  p_studio uuid, p_subject_kind text, p_student uuid, p_staff uuid, p_subject_user uuid, p_subject_text text,
  p_category text, p_summary text, p_immediate boolean default false, p_children uuid[] default null) returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; cid uuid; subject_user uuid; subject_staff uuid; is_alleg boolean := false; t text;
        st record; told uuid[] := '{}'; not_told jsonb := '[]'::jsonb; u record; kid uuid; note text;
        lead_ok boolean; deputy_ok boolean; route text;
begin
  if p_subject_kind = 'child' then
    select studio_id into sid from student where id = p_student and deleted_at is null;
  elsif p_subject_kind = 'staff' then
    is_alleg := true;
    if p_staff is not null then
      select studio_id, user_id, id into sid, subject_user, subject_staff from staff_member where id = p_staff and deleted_at is null;
    elsif p_subject_user is not null and app.staff_user_live(p_subject_user, p_studio) then
      sid := p_studio; subject_user := p_subject_user;
      select id into subject_staff from staff_member where studio_id = p_studio and user_id = p_subject_user and deleted_at is null
       order by (status = 'active') desc limit 1;
    end if;
  elsif p_subject_kind = 'adult' then
    sid := p_studio;
    if length(btrim(coalesce(p_subject_text, ''))) < 2 then
      raise exception 'INVALID: say who the concern is about' using errcode = 'check_violation';
    end if;
  else
    raise exception 'INVALID: unknown subject' using errcode = 'check_violation';
  end if;
  if sid is null or not app.is_staff(sid) then
    raise exception 'FORBIDDEN: staff raise concerns at their own school' using errcode = 'insufficient_privilege';
  end if;
  if coalesce(length(btrim(p_summary)), 0) < 10 then
    raise exception 'INVALID: say what happened' using errcode = 'check_violation';
  end if;

  select s.dsl_user_id, s.dsl_deputy_user_id, nullif(btrim(coalesce(s.safeguarding_outside_route, '')), '') as route
    into st from studio s where s.id = sid;
  route := st.route;
  lead_ok := app.staff_user_live(st.dsl_user_id, sid);
  deputy_ok := app.staff_user_live(st.dsl_deputy_user_id, sid);

  insert into safeguarding_concern (studio_id, student_id, raised_by, category, summary, immediate_risk,
                                    subject_kind, subject_staff_id, subject_user_id, subject_text, allegation)
  values (sid, case when p_subject_kind = 'child' then p_student end, auth.uid(),
          case when is_alleg and coalesce(p_category, 'other') in ('other', 'wellbeing') then 'allegation' else coalesce(p_category, 'other') end,
          btrim(p_summary), coalesce(p_immediate, false),
          p_subject_kind, subject_staff, subject_user, nullif(btrim(p_subject_text), ''), is_alleg)
  returning id into cid;

  -- The children involved in a concern about an adult or a member of staff.
  if p_subject_kind <> 'child' and p_children is not null then
    foreach kid in array p_children loop
      if not exists (select 1 from student s where s.id = kid and s.studio_id = sid and s.deleted_at is null) then
        raise exception 'INVALID: that child is not at this school' using errcode = 'check_violation';
      end if;
      insert into safeguarding_concern_child (concern_id, student_id, studio_id, added_by) values (cid, kid, sid, auth.uid())
      on conflict do nothing;
    end loop;
  end if;

  t := case when is_alleg then 'Allegation about a member of staff: follow the LADO process'
            when p_immediate then 'URGENT safeguarding concern raised' else 'Safeguarding concern raised' end;
  if is_alleg and p_immediate then t := 'URGENT allegation about a member of staff: follow the LADO process'; end if;

  -- Readers: the lead, the deputy and the owners, never the subject. The
  -- notification names nobody.
  for u in
    select x.user_id, x.part, ua.full_name from (
      select st.dsl_user_id as user_id, 'lead'::text as part, 1 as o where lead_ok
      union all select st.dsl_deputy_user_id, 'deputy', 2 where deputy_ok
      union all select m.user_id, 'owner', 3 from membership m where m.studio_id = sid and m.role = 'owner' and m.deleted_at is null) x
    join user_account ua on ua.id = x.user_id
    order by x.o
  loop
    if u.user_id = any(told) then continue; end if;
    if u.user_id is not distinct from subject_user then
      not_told := not_told || jsonb_build_object('name', u.full_name, 'part', u.part, 'why', 'subject');
      continue;
    end if;
    told := told || u.user_id;
    perform app.notify_user(sid, u.user_id, 'safeguarding', t, 'Open the safeguarding log to read it.', '/safeguarding');
  end loop;

  note := case
    when cardinality(told) = 0 then 'Nobody in the school was told: there is no other safeguarding lead, deputy or owner who may read it. The person who raised it was shown the route outside the app.'
    when not lead_ok and not deputy_ok then 'No safeguarding lead named: sent to the owner.'
    else null end;
  if jsonb_array_length(not_told) > 0 then
    note := coalesce(note || ' ', '') || 'Not told, because it is about them: '
            || (select string_agg(e ->> 'name', ', ') from jsonb_array_elements(not_told) e) || '.';
  end if;
  update safeguarding_concern set told_user_ids = told, routing_note = note where id = cid;
  insert into safeguarding_access (studio_id, user_id, concern_id, what)
  values (sid, auth.uid(), cid, case when cardinality(told) = 0 then 'raised a concern that nobody in the school could be told about'
                                     else 'raised a concern' end);

  return jsonb_build_object(
    'id', cid,
    'told', coalesce((select jsonb_agg(jsonb_build_object('name', ua.full_name,
                 'part', case when ua.id = st.dsl_user_id and lead_ok then 'lead' when ua.id = st.dsl_deputy_user_id and deputy_ok then 'deputy' else 'owner' end)
                 order by array_position(told, ua.id))
               from user_account ua where ua.id = any(told)), '[]'::jsonb),
    'not_told', not_told,
    'no_lead', not lead_ok and not deputy_ok,
    'nobody', cardinality(told) = 0,
    'outside_route', route);
end $$;

-- As 0047, now through record_concern.
create or replace function app.raise_concern_about(
  p_studio uuid, p_subject_kind text, p_student uuid, p_staff uuid, p_subject_text text,
  p_category text, p_summary text, p_immediate boolean default false) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  return (app.record_concern(p_studio, p_subject_kind, p_student, p_staff, null, p_subject_text,
                             p_category, p_summary, p_immediate, null) ->> 'id')::uuid;
end $$;

-- The lead adds or removes a child involved, later.
create or replace function app.link_concern_child(p_concern uuid, p_student uuid, p_linked boolean default true) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select studio_id into sid from safeguarding_concern where id = p_concern;
  if sid is null or not app.can_read_concern(p_concern) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner change a concern' using errcode = 'insufficient_privilege';
  end if;
  if p_linked then
    if not exists (select 1 from student s where s.id = p_student and s.studio_id = sid and s.deleted_at is null) then
      raise exception 'INVALID: that child is not at this school' using errcode = 'check_violation';
    end if;
    insert into safeguarding_concern_child (concern_id, student_id, studio_id, added_by) values (p_concern, p_student, sid, auth.uid())
    on conflict do nothing;
    insert into safeguarding_access (studio_id, user_id, concern_id, what) values (sid, auth.uid(), p_concern, 'linked a child to the concern');
  else
    delete from safeguarding_concern_child where concern_id = p_concern and student_id = p_student;
    insert into safeguarding_access (studio_id, user_id, concern_id, what) values (sid, auth.uid(), p_concern, 'unlinked a child from the concern');
  end if;
end $$;

-- A child's concerns, for the child's record: their own and those they are
-- named in. Lead and owner only (nothing for anyone else), and logged.
create or replace function app.child_concerns(p_student uuid)
  returns table (concern_id uuid, created_at timestamptz, subject_kind text, subject_name text, category text,
                 status text, allegation boolean, linked boolean)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select s.studio_id into sid from student s where s.id = p_student;
  if sid is null or not app.is_safeguarding_lead(sid) then return; end if;
  insert into safeguarding_access (studio_id, user_id, what) values (sid, auth.uid(), 'viewed a child’s concerns');
  return query
  select c.id, c.created_at, c.subject_kind,
         case c.subject_kind when 'child' then s.first_name || ' ' || s.last_name
              when 'staff' then coalesce(sm.display_name, su.full_name, 'Member of staff')
              else coalesce(c.subject_text, 'An adult') end,
         c.category, c.status, c.allegation, c.student_id is distinct from p_student
    from safeguarding_concern c
    left join student s on s.id = c.student_id
    left join staff_member sm on sm.id = c.subject_staff_id
    left join user_account su on su.id = c.subject_user_id
   where c.studio_id = sid
     and (c.student_id = p_student or exists (select 1 from safeguarding_concern_child cc where cc.concern_id = c.id and cc.student_id = p_student))
     and app.can_read_concern(c.id)
   order by c.created_at desc;
end $$;

-- The log, as 0047, plus the children involved and how it was routed.
drop function if exists app.safeguarding_log(uuid, uuid);
create function app.safeguarding_log(p_studio uuid, p_opening uuid default null)
  returns table (id uuid, student_name text, category text, summary text, immediate_risk boolean, status text,
                 raised_by text, created_at timestamptz, actions int, subject_kind text, subject_name text,
                 allegation boolean, student_id uuid, children text, routing_note text)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_safeguarding_lead(p_studio) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner can read concerns' using errcode = 'insufficient_privilege';
  end if;
  if p_opening is null or not exists (select 1 from safeguarding_access a where a.user_id = auth.uid() and a.opening = p_opening
                                                                          and a.what = 'viewed the log') then
    insert into safeguarding_access (studio_id, user_id, what, opening) values (p_studio, auth.uid(), 'viewed the log', p_opening);
  end if;
  return query
  select c.id, s.first_name || ' ' || s.last_name, c.category, c.summary, c.immediate_risk, c.status,
         coalesce(u.full_name, 'Unknown'), c.created_at, (select count(*)::int from safeguarding_action a where a.concern_id = c.id),
         c.subject_kind,
         case c.subject_kind when 'child' then s.first_name || ' ' || s.last_name
                             when 'staff' then coalesce(sm.display_name, su.full_name, c.subject_text, 'Member of staff')
                             else coalesce(c.subject_text, 'An adult') end,
         c.allegation, c.student_id,
         (select string_agg(k.first_name || ' ' || k.last_name, ', ' order by k.first_name, k.last_name)
            from safeguarding_concern_child cc join student k on k.id = cc.student_id where cc.concern_id = c.id),
         c.routing_note
    from safeguarding_concern c left join student s on s.id = c.student_id left join user_account u on u.id = c.raised_by
    left join staff_member sm on sm.id = c.subject_staff_id
    left join user_account su on su.id = c.subject_user_id
   where c.studio_id = p_studio
     and c.subject_user_id is distinct from auth.uid()
     and (sm.user_id is null or sm.user_id <> auth.uid())
   order by (c.status = 'closed'), c.immediate_risk desc, c.created_at desc;
end $$;

-- A lead named after a concern nobody could be told about is told it waits.
create or replace function app.tell_new_lead(p_studio uuid, p_user uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare n int;
begin
  if p_user is null then return; end if;
  select count(*)::int into n from safeguarding_concern c
   where c.studio_id = p_studio and c.status <> 'closed' and cardinality(c.told_user_ids) = 0
     and c.subject_user_id is distinct from p_user
     and not exists (select 1 from staff_member sm where sm.id = c.subject_staff_id and sm.user_id = p_user);
  if n > 0 then
    perform app.notify_user(p_studio, p_user, 'safeguarding',
      n || case when n = 1 then ' concern was' else ' concerns were' end || ' recorded when nobody could be told',
      'Open the safeguarding log to read and act on it.', '/safeguarding');
    update safeguarding_concern c set told_user_ids = c.told_user_ids || p_user
     where c.studio_id = p_studio and c.status <> 'closed' and cardinality(c.told_user_ids) = 0
       and c.subject_user_id is distinct from p_user
       and not exists (select 1 from staff_member sm where sm.id = c.subject_staff_id and sm.user_id = p_user);
  end if;
end $$;

-- As 0030, plus telling the new lead what is waiting.
create or replace function app.set_safeguarding_lead(p_user uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select m.studio_id into sid from membership m where m.user_id = auth.uid() and m.role = 'owner' and m.deleted_at is null limit 1;
  if sid is null then raise exception 'FORBIDDEN: only the owner names the safeguarding lead' using errcode = 'insufficient_privilege'; end if;
  if p_user is not null and not app.staff_user_live(p_user, sid) then
    raise exception 'INVALID: the lead must be a member of staff' using errcode = 'check_violation';
  end if;
  update studio set dsl_user_id = p_user,
         dsl_deputy_user_id = case when dsl_deputy_user_id = p_user then null else dsl_deputy_user_id end,
         updated_at = now() where id = sid;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'update', 'studio', sid, 'Safeguarding lead changed');
  perform app.tell_new_lead(sid, p_user);
end $$;

create or replace function app.set_safeguarding_deputy(p_user uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select m.studio_id into sid from membership m where m.user_id = auth.uid() and m.role = 'owner' and m.deleted_at is null limit 1;
  if sid is null then raise exception 'FORBIDDEN: only the owner names the deputy safeguarding lead' using errcode = 'insufficient_privilege'; end if;
  if p_user is not null and not app.staff_user_live(p_user, sid) then
    raise exception 'INVALID: the deputy must be a member of staff' using errcode = 'check_violation';
  end if;
  if p_user is not null and exists (select 1 from studio where id = sid and dsl_user_id = p_user) then
    raise exception 'INVALID: the deputy must be someone other than the lead' using errcode = 'check_violation';
  end if;
  update studio set dsl_deputy_user_id = p_user, updated_at = now() where id = sid;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'update', 'studio', sid, 'Deputy safeguarding lead changed');
  perform app.tell_new_lead(sid, p_user);
end $$;

-- The owner or the lead records how to reach the LADO / local authority.
create or replace function app.set_safeguarding_outside_route(p_studio uuid, p_route text) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_safeguarding_lead(p_studio) then
    raise exception 'FORBIDDEN: only the owner and the safeguarding lead change this' using errcode = 'insufficient_privilege';
  end if;
  update studio set safeguarding_outside_route = nullif(btrim(coalesce(p_route, '')), ''), updated_at = now() where id = p_studio;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p_studio, auth.uid(), 'update', 'studio', p_studio, 'Safeguarding contact outside the school changed');
end $$;

-- ── Staff checks for everyone on the staff ─────────────────────────────────
alter table staff_check alter column staff_id drop not null;
alter table staff_check add column if not exists user_id uuid references user_account(id) on delete cascade;
alter table staff_check drop constraint if exists staff_check_person;
alter table staff_check add constraint staff_check_person check (staff_id is not null or user_id is not null);
create index if not exists staff_check_user on staff_check (user_id) where user_id is not null;

-- As 0030: the school comes from the staff record or, for someone with only a
-- login, from the studio_id given, which must be a school they are staff at.
create or replace function app.staff_check_stamp() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.staff_id is not null then
    select studio_id into new.studio_id from staff_member where id = new.staff_id;
  elsif (tg_op = 'INSERT' or new.user_id is distinct from old.user_id or new.studio_id is distinct from old.studio_id)
        and (new.studio_id is null or not app.staff_user_live(new.user_id, new.studio_id)) then
    raise exception 'INVALID: record checks for a member of staff at this school' using errcode = 'check_violation';
  end if;
  if tg_op = 'UPDATE' and new.expires_on is distinct from old.expires_on then new.reminded_at := null; end if;
  return new;
end $$;

-- As 0047, for every person from app.safeguarding_staff; user_id is new.
drop function if exists app.staff_check_summary(uuid);
create function app.staff_check_summary(p_studio uuid)
  returns table (staff_id uuid, name text, dbs_expires date, issue text, due date, user_id uuid)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if not (app.is_admin(p_studio) or app.is_safeguarding_lead(p_studio)) then return; end if;
  return query
  with people as (select * from app.safeguarding_staff(p_studio)),
  latest as (
    select distinct on (p.name, p.staff_id, p.user_id, k.kind) p.staff_id as sid, p.user_id as uid, k.kind, k.checked_on, k.expires_on
      from people p join staff_check k on k.studio_id = p_studio and k.deleted_at is null
                                      and (k.staff_id = p.staff_id or (p.user_id is not null and k.user_id = p.user_id))
     order by p.name, p.staff_id, p.user_id, k.kind, k.checked_on desc, k.created_at desc)
  select p.staff_id, p.name, d.expires_on,
         case when d.kind is null then 'No DBS on file'
              when d.expires_on is not null and d.expires_on < current_date then 'DBS expired'
              when soon.kind is not null then
                case when soon.expires_on < current_date then 'Expired: ' else 'Expires soon: ' end ||
                case soon.kind when 'dbs' then 'DBS' when 'safeguarding_training' then 'safeguarding training'
                               when 'first_aid' then 'first aid' else 'a check' end
         end,
         coalesce(case when d.expires_on < current_date then d.expires_on end, soon.expires_on),
         p.user_id
    from people p
    left join latest d on d.sid is not distinct from p.staff_id and d.uid is not distinct from p.user_id and d.kind = 'dbs'
    left join lateral (select l.kind, l.expires_on from latest l
                        where l.sid is not distinct from p.staff_id and l.uid is not distinct from p.user_id
                          and l.expires_on is not null and l.expires_on <= current_date + 30
                        order by l.expires_on limit 1) soon on true
   order by (d.kind is null) desc, coalesce(soon.expires_on, d.expires_on) nulls last, p.name;
end $$;

-- As 0047, for checks recorded against a login too, and telling the deputy.
create or replace function app.remind_staff_checks(p_studio uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare c record; n int := 0; u uuid;
begin
  if auth.uid() is not null and not app.is_staff(p_studio) then return 0; end if;
  for c in select k.*, coalesce(sm.display_name, ua.full_name, 'A member of staff') as display_name
             from staff_check k
             left join staff_member sm on sm.id = k.staff_id
             left join user_account ua on ua.id = k.user_id
            where k.studio_id = p_studio and k.deleted_at is null and k.reminded_at is null
              and k.expires_on is not null and k.expires_on <= current_date + 30
              and (case when k.staff_id is not null then sm.deleted_at is null and sm.status = 'active'
                        else app.staff_user_live(k.user_id, p_studio) end)
              and not exists (select 1 from staff_check newer
                               where newer.kind = k.kind and newer.deleted_at is null and newer.checked_on > k.checked_on
                                 and (newer.staff_id = k.staff_id or newer.user_id = k.user_id)) loop
    for u in select distinct x from (select m.user_id x from membership m where m.studio_id = p_studio and m.role = 'owner' and m.deleted_at is null
                                     union select s.dsl_user_id from studio s where s.id = p_studio
                                     union select s.dsl_deputy_user_id from studio s where s.id = p_studio) y where x is not null loop
      perform app.notify_user(p_studio, u, 'staff_check_due',
        case when c.expires_on < current_date then 'Expired: ' else 'Due soon: ' end || c.display_name || '’s ' ||
        replace(case c.kind when 'dbs' then 'DBS check' else c.kind end, '_', ' '),
        'Expires ' || to_char(c.expires_on, 'FMDD Month YYYY'), '/people?tab=staff');
    end loop;
    update staff_check set reminded_at = now() where id = c.id;
    n := n + 1;
  end loop;
  return n;
end $$;

-- ── 5. Referrals and the chronology (F13) ──────────────────────────────────
alter table safeguarding_action add column if not exists referred_to text;
alter table safeguarding_action add column if not exists referred_on date;
alter table safeguarding_action add column if not exists referral_ref text;
alter table safeguarding_action add column if not exists outcome text;

create or replace function app.record_concern_action(p_concern uuid, p_note text, p_status text default null,
  p_referred_to text default null, p_referred_on date default null, p_referral_ref text default null, p_outcome text default null)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select studio_id into sid from safeguarding_concern where id = p_concern;
  if sid is null or not app.can_read_concern(p_concern) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner act on concerns' using errcode = 'insufficient_privilege';
  end if;
  if coalesce(btrim(p_note), '') = '' then raise exception 'INVALID: record what was done' using errcode = 'check_violation'; end if;
  if p_status is not null and p_status not in ('open', 'monitoring', 'referred', 'closed') then
    raise exception 'INVALID: unknown status' using errcode = 'check_violation';
  end if;
  if p_status = 'referred' and coalesce(btrim(p_referred_to), '') = '' then
    raise exception 'INVALID: say who it was referred to' using errcode = 'check_violation';
  end if;
  if p_referred_on is not null and p_referred_on > current_date then
    raise exception 'INVALID: the referral date cannot be in the future' using errcode = 'check_violation';
  end if;
  -- clock_timestamp: two actions in one transaction still keep their order.
  insert into safeguarding_action (concern_id, by_user, note, status_to, referred_to, referred_on, referral_ref, outcome, at)
  values (p_concern, auth.uid(), btrim(p_note), p_status, nullif(btrim(p_referred_to), ''),
          case when nullif(btrim(p_referred_to), '') is not null then coalesce(p_referred_on, current_date) end,
          nullif(btrim(p_referral_ref), ''), nullif(btrim(p_outcome), ''), clock_timestamp());
  if p_status is not null then update safeguarding_concern set status = p_status, updated_at = now() where id = p_concern; end if;
  insert into safeguarding_access (studio_id, user_id, concern_id, what) values (sid, auth.uid(), p_concern, 'recorded an action');
end $$;

create or replace function app.safeguarding_act(p_concern uuid, p_note text, p_status text default null) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  perform app.record_concern_action(p_concern, p_note, p_status, case when p_status = 'referred' then 'Not recorded' end);
end $$;

-- As 0047, plus the referral fields.
drop function if exists app.safeguarding_actions(uuid, uuid);
create function app.safeguarding_actions(p_concern uuid, p_opening uuid default null)
  returns table (note text, status_to text, by_name text, at timestamptz,
                 referred_to text, referred_on date, referral_ref text, outcome text)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select c.studio_id into sid from safeguarding_concern c where c.id = p_concern;
  if sid is null or not app.can_read_concern(p_concern) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner can read concerns' using errcode = 'insufficient_privilege';
  end if;
  if p_opening is null or not exists (select 1 from safeguarding_access a where a.user_id = auth.uid() and a.opening = p_opening
                                                                          and a.concern_id = p_concern) then
    insert into safeguarding_access (studio_id, user_id, concern_id, what, opening) values (sid, auth.uid(), p_concern, 'opened a concern', p_opening);
  end if;
  return query select a.note, a.status_to, coalesce(u.full_name, 'Unknown'), a.at, a.referred_to, a.referred_on, a.referral_ref, a.outcome
    from safeguarding_action a left join user_account u on u.id = a.by_user where a.concern_id = p_concern order by a.at;
end $$;

-- One concern, in order, for printing or export. p_purpose: 'view' (the
-- print page opened), 'print' or 'export'. Each is logged.
create or replace function app.concern_chronology(p_concern uuid, p_purpose text default 'view') returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; out jsonb;
begin
  select c.studio_id into sid from safeguarding_concern c where c.id = p_concern;
  if sid is null or not app.can_read_concern(p_concern) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner can read concerns' using errcode = 'insufficient_privilege';
  end if;
  if p_purpose not in ('view', 'print', 'export') then
    raise exception 'INVALID: unknown purpose' using errcode = 'check_violation';
  end if;
  insert into safeguarding_access (studio_id, user_id, concern_id, what)
  values (sid, auth.uid(), p_concern, case p_purpose when 'print' then 'printed the chronology'
                                                    when 'export' then 'exported the chronology'
                                                    else 'opened the chronology to print' end);
  select jsonb_build_object(
    'id', c.id, 'reference', upper(left(c.id::text, 8)),
    'school', st.name,
    'prepared_at', now(), 'prepared_by', (select full_name from user_account where id = auth.uid()),
    'created_at', c.created_at, 'status', c.status, 'category', c.category, 'immediate_risk', c.immediate_risk,
    'allegation', c.allegation, 'subject_kind', c.subject_kind,
    'subject', case c.subject_kind when 'child' then s.first_name || ' ' || s.last_name
                    when 'staff' then coalesce(sm.display_name, su.full_name, c.subject_text, 'Member of staff')
                    else coalesce(c.subject_text, 'An adult') end,
    'children', coalesce((select jsonb_agg(k.first_name || ' ' || k.last_name order by k.first_name, k.last_name)
                   from safeguarding_concern_child cc join student k on k.id = cc.student_id where cc.concern_id = c.id), '[]'::jsonb),
    'raised_by', ru.full_name, 'summary', c.summary, 'routing_note', c.routing_note,
    'hold', (select jsonb_build_object('reason', h.reason, 'set_at', h.set_at, 'review_on', h.review_on)
               from safeguarding_concern_hold h where h.concern_id = c.id),
    'actions', coalesce((select jsonb_agg(jsonb_build_object('at', a.at, 'by', au.full_name, 'note', a.note, 'status_to', a.status_to,
                   'referred_to', a.referred_to, 'referred_on', a.referred_on, 'referral_ref', a.referral_ref, 'outcome', a.outcome) order by a.at)
                 from safeguarding_action a left join user_account au on au.id = a.by_user where a.concern_id = c.id), '[]'::jsonb))
    into out
    from safeguarding_concern c join studio st on st.id = c.studio_id
    left join student s on s.id = c.student_id
    left join staff_member sm on sm.id = c.subject_staff_id
    left join user_account su on su.id = c.subject_user_id
    left join user_account ru on ru.id = c.raised_by
   where c.id = p_concern;
  return out;
end $$;

-- ── 7. Hold review dates ───────────────────────────────────────────────────
alter table safeguarding_hold add column if not exists review_on date not null default (current_date + 365);
alter table safeguarding_concern_hold add column if not exists review_on date not null default (current_date + 365);

-- Every hold the caller may see, with its review date. Lead and owner.
create or replace function app.hold_reviews(p_studio uuid)
  returns table (hold_kind text, id uuid, name text, reason text, set_at timestamptz, review_on date, due boolean)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_safeguarding_lead(p_studio) then return; end if;
  return query
  select 'child'::text, h.student_id, s.first_name || ' ' || s.last_name, h.reason, h.set_at, h.review_on, h.review_on <= current_date
    from safeguarding_hold h join student s on s.id = h.student_id where h.studio_id = p_studio
  union all
  select 'concern', h.concern_id, 'Concern ' || upper(left(h.concern_id::text, 8)), h.reason, h.set_at, h.review_on, h.review_on <= current_date
    from safeguarding_concern_hold h where h.studio_id = p_studio and app.can_read_concern(h.concern_id)
  order by 6, 5;
end $$;

-- The lead reviews a hold: keep it, with the next review date. Logged.
create or replace function app.review_hold(p_kind text, p_id uuid, p_next date) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  if p_next is null or p_next <= current_date or p_next > current_date + 365 * 5 then
    raise exception 'INVALID: choose the next review date, within five years' using errcode = 'check_violation';
  end if;
  if p_kind = 'child' then
    select studio_id into sid from safeguarding_hold where student_id = p_id;
    if sid is null or not app.is_safeguarding_lead(sid) then
      raise exception 'FORBIDDEN: only the safeguarding lead and the owner review holds' using errcode = 'insufficient_privilege';
    end if;
    update safeguarding_hold set review_on = p_next where student_id = p_id;
    insert into safeguarding_access (studio_id, user_id, what) values (sid, auth.uid(), 'reviewed a legal hold and kept it');
  elsif p_kind = 'concern' then
    select studio_id into sid from safeguarding_concern_hold where concern_id = p_id;
    if sid is null or not app.can_read_concern(p_id) then
      raise exception 'FORBIDDEN: only the safeguarding lead and the owner review holds' using errcode = 'insufficient_privilege';
    end if;
    update safeguarding_concern_hold set review_on = p_next where concern_id = p_id;
    insert into safeguarding_access (studio_id, user_id, concern_id, what) values (sid, auth.uid(), p_id, 'reviewed the legal hold on the concern and kept it');
  else
    raise exception 'INVALID: unknown hold' using errcode = 'check_violation';
  end if;
end $$;

-- ── 4. Retention holds the children linked to a kept concern ───────────────
-- As 0058, plus concerns the child is named in.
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
    when exists (select 1 from safeguarding_concern_child cc join safeguarding_concern c on c.id = cc.concern_id
                  where cc.student_id = p_student
                    and (c.status <> 'closed'
                         or exists (select 1 from safeguarding_concern_hold h where h.concern_id = c.id)
                         or p_concern_months is null or c.updated_at >= now() - make_interval(months => p_concern_months)))
      then 'Named in a safeguarding concern still kept'
  end;
$$;

-- Access-log rows of a deleted allegation stay hidden from its subject, also
-- when the subject is office staff or an owner with no staff record.
create or replace function app.concern_delete_detach() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if old.subject_user_id is not null then
    update safeguarding_access set concern_subject_user = old.subject_user_id
     where (concern_id = old.id or deleted_concern_id = old.id) and concern_subject_user is null;
  end if;
  return old;
end $$;
drop trigger if exists concern_delete_detach on safeguarding_concern;
create trigger concern_delete_detach before delete on safeguarding_concern
  for each row execute function app.concern_delete_detach();

-- Checks recorded against a login, once that person has left the staff
-- (no live staff role here): references cleared, then the checks deleted,
-- on the same periods as staff records (0058). Anyone a concern is about is
-- kept while it is. The 0059 run is kept under a new name and wrapped.
alter function app.retention_run(uuid, boolean, text[], timestamptz) rename to retention_run_media;

create or replace function app.retention_run(p_studio uuid, p_apply boolean, p_only text[] default null,
                                             p_as_of timestamptz default now())
  returns table (step text, student_id uuid, who text, left_on date, reason text, entity_id uuid)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare pol retention_policy; r record; d_del boolean; d_ref boolean;
begin
  return query select * from app.retention_run_media(p_studio, p_apply, p_only, p_as_of);

  select * into pol from retention_policy rp where rp.studio_id = p_studio;
  if pol.studio_id is null then return; end if;
  for r in
    select k.user_id, coalesce(u.full_name, 'Former member of staff') as name,
           (select max(m.deleted_at) from membership m where m.studio_id = p_studio and m.user_id = k.user_id
               and m.role in ('owner', 'admin', 'teacher'))::date as gone,
           bool_or(k.reference is not null or k.note is not null) as has_ref,
           exists (select 1 from safeguarding_concern c where c.studio_id = p_studio and c.subject_user_id = k.user_id) as has_concern
      from staff_check k left join user_account u on u.id = k.user_id
     where k.studio_id = p_studio and k.staff_id is null and k.user_id is not null
       and not app.staff_user_live(k.user_id, p_studio)
     group by k.user_id, u.full_name
  loop
    continue when r.gone is null;
    d_del := r.gone < current_date - make_interval(months => pol.staff_months);
    d_ref := r.has_ref and r.gone < current_date - make_interval(months => pol.staff_check_months);
    continue when not (d_del or d_ref);
    student_id := null; who := r.name; left_on := r.gone; entity_id := r.user_id; reason := null;
    if r.has_concern then
      step := 'held'; reason := 'Safeguarding record about this member of staff still kept'; return next; reason := null; continue;
    end if;
    if d_del then
      continue when p_only is not null and not app.retention_key('staff', r.user_id) = any(p_only);
      step := 'staff'; return next;
      if p_apply then
        delete from staff_check k where k.studio_id = p_studio and k.staff_id is null and k.user_id = r.user_id;
        insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
        values (p_studio, auth.uid(), 'retention', 'staff_check', r.user_id, 'Staff checks deleted: left ' || r.gone);
      end if;
    else
      continue when p_only is not null and not app.retention_key('staff_check', r.user_id) = any(p_only);
      step := 'staff_check'; return next;
      if p_apply then
        update staff_check k set reference = null, note = null where k.studio_id = p_studio and k.staff_id is null and k.user_id = r.user_id;
        insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
        values (p_studio, auth.uid(), 'retention', 'staff_check', r.user_id, 'Check references cleared: left ' || r.gone);
      end if;
    end if;
  end loop;
end $$;

-- ── 6. Outside links for media of children ─────────────────────────────────
-- With the setting on (the default), material marked as showing children
-- cannot be added as a link, or have its link changed: upload the file.
-- Server jobs (no signed-in user) are trusted, as elsewhere.
create or replace function app.child_media_link_guard() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if auth.uid() is not null and new.shows_children and new.url is not null
     and (tg_op = 'INSERT' or new.url is distinct from old.url)
     and coalesce((select s.block_child_media_links from studio s where s.id = new.studio_id), true) then
    raise exception 'FORBIDDEN: material that shows children cannot be a link to another site. Upload the file instead, so only the families allowed can see it.'
      using errcode = 'insufficient_privilege';
  end if;
  return new;
end $$;
drop trigger if exists child_media_link_guard on resource;
create trigger child_media_link_guard before insert or update of url, shows_children on resource
  for each row execute function app.child_media_link_guard();

-- As 0057, plus: while the setting is on, an outside link that shows children
-- never reaches families or students.
create or replace function app.resource_family_visible(p_resource uuid) returns boolean
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare r record; named int;
begin
  select res.id, res.kind, res.shows_children, res.no_identifiable_children, res.url, s.block_child_media_links as blocked
    into r from resource res join studio s on s.id = res.studio_id where res.id = p_resource;
  if r.id is null then return false; end if;
  if not r.shows_children then return true; end if;
  if r.url is not null and r.blocked then return false; end if;
  select count(*) into named from resource_child rc where rc.resource_id = p_resource;
  if named = 0 then return r.no_identifiable_children; end if;
  return not exists (
    select 1 from resource_child rc
     where rc.resource_id = p_resource
       and coalesce((select e.granted from app.consent_effective(rc.student_id, app.media_consent_kind(r.kind)) e), false) is not true);
end $$;

-- For the office and the lead: outside links marked as showing children.
create or replace function app.child_media_links(p_studio uuid)
  returns table (id uuid, title text, kind text, url text, added_by text, created_at timestamptz, hidden boolean)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if not (app.is_admin(p_studio) or app.is_safeguarding_lead(p_studio)) then return; end if;
  return query
  select r.id, r.title, r.kind::text, r.url, coalesce(u.full_name, 'The school'), r.created_at, s.block_child_media_links
    from resource r join studio s on s.id = r.studio_id left join user_account u on u.id = r.created_by
   where r.studio_id = p_studio and r.deleted_at is null and r.shows_children and r.url is not null
   order by r.created_at desc;
end $$;

create or replace function app.set_block_child_media_links(p_studio uuid, p_block boolean) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not (app.has_role(p_studio, 'owner') or app.is_safeguarding_lead(p_studio)) then
    raise exception 'FORBIDDEN: only the owner and the safeguarding lead change this' using errcode = 'insufficient_privilege';
  end if;
  update studio set block_child_media_links = coalesce(p_block, true), updated_at = now() where id = p_studio;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p_studio, auth.uid(), 'update', 'studio', p_studio,
          case when coalesce(p_block, true) then 'Outside links for media of children blocked'
               else 'Outside links for media of children allowed' end);
end $$;

-- ── 8. Consent snapshot for an event ───────────────────────────────────────
-- Internal: consent_effective (0047) as it stood at p_at.
create or replace function app.consent_effective_at(p_student uuid, p_kind text, p_at timestamptz)
  returns table (granted boolean, disputed boolean, changed_at timestamptz)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare fam uuid; o_granted boolean; o_at timestamptz; v record; n_yes int := 0; n_no int := 0; latest timestamptz;
begin
  select s.family_id into fam from student s where s.id = p_student;
  select c.granted, c.granted_at into o_granted, o_at from consent_record c
   where c.student_id = p_student and c.kind::text = p_kind and c.deleted_at is null and c.granted_at <= p_at
     and (c.expires_at is null or c.expires_at > p_at)
     and (c.granted_by is null or c.granted_by not in
            (select g.user_id from guardian g where g.family_id = fam and g.user_id is not null and g.deleted_at is null))
   order by c.granted_at desc, c.created_at desc limit 1;
  for v in select distinct on (c.granted_by) c.granted_by, c.granted, c.granted_at from consent_record c
            where c.student_id = p_student and c.kind::text = p_kind and c.deleted_at is null and c.granted_at <= p_at
              and (c.expires_at is null or c.expires_at > p_at)
              and c.granted_by in (select g.user_id from guardian g where g.family_id = fam and g.user_id is not null and g.deleted_at is null)
              and c.granted_at > coalesce(o_at, '-infinity'::timestamptz)
            order by c.granted_by, c.granted_at desc, c.created_at desc loop
    if v.granted then n_yes := n_yes + 1; else n_no := n_no + 1; end if;
    latest := greatest(latest, v.granted_at);
  end loop;
  if n_yes + n_no = 0 then
    granted := o_granted; disputed := false; changed_at := o_at;
  else
    granted := n_no = 0; disputed := n_yes > 0 and n_no > 0; changed_at := latest;
  end if;
  return next;
end $$;

-- Everyone invited to or going to an event, with photo, video and social
-- media consent as at p_as_of (now if empty or in the future). The office,
-- the lead and the event's own teacher. Not answered = null = not allowed.
create or replace function app.event_consent_snapshot(p_event uuid, p_as_of timestamptz default null)
  returns table (student_id uuid, name text, class_name text, participation text,
                 photography boolean, video boolean, social_media boolean, disputed boolean, as_of timestamptz)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare ev record; at_ts timestamptz := least(coalesce(p_as_of, now()), now());
begin
  select e.id, e.studio_id, sm.user_id as teacher_user into ev
    from studio_event e left join staff_member sm on sm.id = e.teacher_id where e.id = p_event and e.deleted_at is null;
  if ev.id is null or app.is_support_viewer(ev.studio_id)
     or not (app.is_admin(ev.studio_id) or app.is_safeguarding_lead(ev.studio_id)
             or (ev.teacher_user = auth.uid() and app.is_staff(ev.studio_id))) then
    raise exception 'FORBIDDEN: the office, the safeguarding lead and the event’s teacher see this list' using errcode = 'insufficient_privilege';
  end if;
  return query
  select s.id, s.first_name || ' ' || s.last_name, cl.name, ep.status::text,
         ph.granted, vd.granted, so.granted, coalesce(ph.disputed or vd.disputed or so.disputed, false), at_ts
    from event_participant ep
    join student s on s.id = ep.student_id and s.deleted_at is null
    left join class cl on cl.id = ep.invited_class_id
    left join lateral app.consent_effective_at(s.id, 'photography', at_ts) ph on true
    left join lateral app.consent_effective_at(s.id, 'video', at_ts) vd on true
    left join lateral app.consent_effective_at(s.id, 'social_media', at_ts) so on true
   where ep.event_id = p_event and ep.deleted_at is null and ep.status in ('confirmed', 'invited', 'requested')
   order by cl.name nulls last, s.last_name, s.first_name;
end $$;

-- ── The export, as 0047, plus links, routing, referrals and review dates ───
create or replace function app.safeguarding_export(p_studio uuid) returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare out jsonb;
begin
  if not app.is_safeguarding_lead(p_studio) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner export safeguarding records' using errcode = 'insufficient_privilege';
  end if;
  insert into safeguarding_access (studio_id, user_id, what) values (p_studio, auth.uid(), 'exported the safeguarding record');
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p_studio, auth.uid(), 'export', 'safeguarding', p_studio, 'Safeguarding record exported');
  select jsonb_build_object(
    'exported_at', now(),
    'exported_by', (select full_name from user_account where id = auth.uid()),
    'concerns', coalesce((select jsonb_agg(jsonb_build_object(
        'id', c.id, 'created_at', c.created_at, 'status', c.status, 'category', c.category, 'immediate_risk', c.immediate_risk,
        'subject_kind', c.subject_kind, 'allegation', c.allegation,
        'child', case when s.id is not null then s.first_name || ' ' || s.last_name end, 'child_id', c.student_id,
        'staff_member', coalesce(sm.display_name, su.full_name), 'subject_text', c.subject_text,
        'children_involved', coalesce((select jsonb_agg(k.first_name || ' ' || k.last_name) from safeguarding_concern_child cc
                                         join student k on k.id = cc.student_id where cc.concern_id = c.id), '[]'::jsonb),
        'summary', c.summary, 'raised_by', ru.full_name, 'routing_note', c.routing_note,
        'actions', coalesce((select jsonb_agg(jsonb_build_object('at', a.at, 'by', au.full_name, 'note', a.note, 'status_to', a.status_to,
                               'referred_to', a.referred_to, 'referred_on', a.referred_on, 'referral_ref', a.referral_ref, 'outcome', a.outcome) order by a.at)
                               from safeguarding_action a left join user_account au on au.id = a.by_user where a.concern_id = c.id), '[]'::jsonb))
        order by c.created_at)
      from safeguarding_concern c left join student s on s.id = c.student_id left join staff_member sm on sm.id = c.subject_staff_id
      left join user_account su on su.id = c.subject_user_id
      left join user_account ru on ru.id = c.raised_by
     where c.studio_id = p_studio and app.can_read_concern(c.id)), '[]'::jsonb),
    'staff_checks', coalesce((select jsonb_agg(jsonb_build_object('staff_member', coalesce(sm.display_name, u.full_name), 'kind', k.kind, 'reference', k.reference,
        'checked_on', k.checked_on, 'expires_on', k.expires_on, 'note', k.note) order by coalesce(sm.display_name, u.full_name), k.checked_on)
      from staff_check k left join staff_member sm on sm.id = k.staff_id left join user_account u on u.id = k.user_id
     where k.studio_id = p_studio and k.deleted_at is null), '[]'::jsonb),
    'legal_holds', coalesce((select jsonb_agg(jsonb_build_object('child', s.first_name || ' ' || s.last_name, 'reason', h.reason, 'set_at', h.set_at, 'review_on', h.review_on))
      from safeguarding_hold h join student s on s.id = h.student_id where h.studio_id = p_studio), '[]'::jsonb),
    'concern_holds', coalesce((select jsonb_agg(jsonb_build_object('concern_id', h.concern_id, 'reason', h.reason, 'set_at', h.set_at, 'review_on', h.review_on))
      from safeguarding_concern_hold h where h.studio_id = p_studio and app.can_read_concern(h.concern_id)), '[]'::jsonb),
    'access_log', coalesce((select jsonb_agg(jsonb_build_object('at', a.at, 'who', u.full_name, 'what', a.what, 'concern_id', coalesce(a.concern_id, a.deleted_concern_id)) order by a.at, a.id)
      from safeguarding_access a left join user_account u on u.id = a.user_id
     where a.studio_id = p_studio and (a.concern_id is null or app.can_read_concern(a.concern_id))
       and (a.concern_subject_user is null or a.concern_subject_user is distinct from auth.uid())), '[]'::jsonb),
    'audit_log', coalesce((select jsonb_agg(jsonb_build_object('at', l.at, 'who', u.full_name, 'action', l.action, 'entity', l.entity,
        'entity_id', l.entity_id, 'summary', l.summary) order by l.at, l.id)
      from audit_log l left join user_account u on u.id = l.actor_id where l.studio_id = p_studio), '[]'::jsonb)
  ) into out;
  return out;
end $$;

-- ── Grants ─────────────────────────────────────────────────────────────────
revoke all on function app.staff_user_live(uuid, uuid), app.consent_effective_at(uuid, text, timestamptz),
  app.tell_new_lead(uuid, uuid), app.concern_delete_detach(), app.child_media_link_guard() from public;
revoke all on function app.retention_run_media(uuid, boolean, text[], timestamptz) from public, authenticated, anon;
revoke all on function app.retention_run(uuid, boolean, text[], timestamptz) from public, authenticated, anon;
grant execute on function app.retention_run(uuid, boolean, text[], timestamptz), app.retention_hold_reason(uuid, smallint) to service_role;
revoke all on function app.concern_routing(uuid), app.safeguarding_staff(uuid),
  app.record_concern(uuid, text, uuid, uuid, uuid, text, text, text, boolean, uuid[]),
  app.link_concern_child(uuid, uuid, boolean), app.child_concerns(uuid), app.safeguarding_log(uuid, uuid),
  app.set_safeguarding_deputy(uuid), app.set_safeguarding_outside_route(uuid, text),
  app.staff_check_summary(uuid), app.record_concern_action(uuid, text, text, text, date, text, text),
  app.safeguarding_actions(uuid, uuid), app.concern_chronology(uuid, text), app.hold_reviews(uuid), app.review_hold(text, uuid, date),
  app.child_media_links(uuid), app.set_block_child_media_links(uuid, boolean),
  app.event_consent_snapshot(uuid, timestamptz) from public;
grant execute on function app.concern_routing(uuid), app.safeguarding_staff(uuid),
  app.record_concern(uuid, text, uuid, uuid, uuid, text, text, text, boolean, uuid[]),
  app.link_concern_child(uuid, uuid, boolean), app.child_concerns(uuid), app.safeguarding_log(uuid, uuid),
  app.set_safeguarding_deputy(uuid), app.set_safeguarding_outside_route(uuid, text),
  app.staff_check_summary(uuid), app.record_concern_action(uuid, text, text, text, date, text, text),
  app.safeguarding_actions(uuid, uuid), app.concern_chronology(uuid, text), app.hold_reviews(uuid), app.review_hold(text, uuid, date),
  app.child_media_links(uuid), app.set_block_child_media_links(uuid, boolean),
  app.event_consent_snapshot(uuid, timestamptz) to authenticated;

-- ── 0066_seasons.sql ──────────────────────────────────────────────────────
-- ============================================================================
-- 0066 · Seasons: one exam model, September re-enrolment, the show
--        production pack, and a uniform list per class (round 2 F2, F3, F7)
-- ----------------------------------------------------------------------------
-- F2 · One exam model. An exam session (0042) is the record; the "Exam" event
--   in families' diaries is its date. Each is created from the other, and an
--   entry (entered → confirmed → sat → result) keeps the child's place on the
--   event in step, so Events, the child card, the student timetable and
--   "Coming up" read the same thing. Fees bill once, through bill_exam, from
--   either screen. Examining bodies are free text.
-- F3 · Re-enrolment. The office picks the next term; every child in this
--   term's classes gets a proposed next class (by level progression and age;
--   editable). Families confirm or opt out by a deadline. Nothing is enrolled
--   until the office publishes, so a round can be closed, reopened or
--   cancelled. Publishing enrols the confirmed, puts the over-full on waiting
--   lists, releases the unanswered, and offers freed places to waiting lists.
-- F7 · Production pack. Running order with music, durations and quick-change
--   warnings; dancers per item; costume budget and charges billed once;
--   performer licence tracker (England and Wales rules; whether a licence is
--   needed is the school's decision); helpers and chaperones per item reuse
--   the helper rota (0050).
-- Uniform · what to wear per class, with an optional shop link, for the
--   public page, the class page and the family child card.
-- ============================================================================

-- ── F2 · One exam model ────────────────────────────────────────────────────
alter table exam_session add column event_id uuid unique references studio_event(id) on delete set null;
alter table exam_session add column fee_minor integer not null default 0 check (fee_minor >= 0);
alter table exam_entry add column confirmed_at timestamptz;
alter table exam_entry add column sits_at timestamptz;                 -- the examiner's timetable

create or replace function app.exam_syncing() returns boolean
  language sql stable as $$ select coalesce(current_setting('app.exam_sync', true), '') = 'on' $$;

-- An event title already naming the body keeps it; otherwise the body leads.
create or replace function app.exam_event_title(p_board text, p_title text) returns text
  language sql immutable as $$
  select case when position(lower(btrim(p_board)) in lower(p_title)) > 0 then p_title else btrim(p_board) || ' ' || p_title end
$$;

-- What grade a child is sitting, when nobody has typed it yet.
create or replace function app.exam_grade_guess(p_event uuid, p_student uuid, p_class uuid default null) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(
    initcap((regexp_match((select title from studio_event where id = p_event), '(?i)\m(grade\s*[0-9]+)'))[1]),
    (select l.name from class c join level l on l.id = c.level_id where c.id = p_class),
    (select l.name from enrolment en join class c on c.id = en.class_id join level l on l.id = c.level_id
      where en.student_id = p_student and en.status = 'active' and en.deleted_at is null and c.deleted_at is null
      order by l.sort_order desc limit 1),
    'To be confirmed')
$$;

-- A session made in the office gets its date in the diary.
create or replace function app.exam_session_diary() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare tz text; eid uuid;
begin
  if new.event_id is not null or new.imported or app.exam_syncing() then return new; end if;
  select timezone into tz from studio where id = new.studio_id;
  perform set_config('app.exam_sync', 'on', true);
  insert into studio_event (studio_id, kind, status, title, starts_at, venue, entries_close_on, requests_open, cost_minor, created_by)
  values (new.studio_id, 'exam', 'published', app.exam_event_title(new.board, new.title),
          (new.exam_on + time '09:00') at time zone coalesce(tz, 'Europe/London'), new.venue, new.entries_close_on,
          false, nullif(new.fee_minor, 0), coalesce(new.created_by, auth.uid()))
  returning id into eid;
  perform set_config('app.exam_sync', 'off', true);
  new.event_id := eid;
  return new;
end $$;
create trigger exam_session_diary before insert on exam_session for each row execute function app.exam_session_diary();

create or replace function app.exam_session_to_event() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.event_id is null or app.exam_syncing() then return null; end if;
  perform set_config('app.exam_sync', 'on', true);
  update studio_event set
         title = case when new.title is distinct from old.title or new.board is distinct from old.board
                      then app.exam_event_title(new.board, new.title) else title end,
         starts_at = starts_at + (new.exam_on - old.exam_on) * interval '1 day',
         ends_at = ends_at + (new.exam_on - old.exam_on) * interval '1 day',
         venue = new.venue, entries_close_on = new.entries_close_on, cost_minor = nullif(new.fee_minor, 0),
         deleted_at = new.deleted_at, updated_at = now()
   where id = new.event_id;
  if new.fee_minor is distinct from old.fee_minor then
    update exam_entry set fee_minor = new.fee_minor where session_id = new.id and invoice_id is null and fee_minor = old.fee_minor;
  end if;
  perform set_config('app.exam_sync', 'off', true);
  return null;
end $$;
create trigger exam_session_to_event after update of board, title, exam_on, venue, entries_close_on, fee_minor, deleted_at on exam_session
  for each row execute function app.exam_session_to_event();

-- An "Exam" event made on the Events screen is a session too.
create or replace function app.exam_event_to_session() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare tz text; x exam_session;
begin
  if app.exam_syncing() or new.kind <> 'exam' or new.parent_event_id is not null then return null; end if;
  select timezone into tz from studio where id = new.studio_id;
  select * into x from exam_session where event_id = new.id;
  perform set_config('app.exam_sync', 'on', true);
  if x.id is null then
    if new.deleted_at is null then
      insert into exam_session (studio_id, board, title, exam_on, venue, entries_close_on, fee_minor, event_id, created_by)
      values (new.studio_id, coalesce((regexp_match(new.title, '^([A-Z]{2,6})\M'))[1], 'Board to set'), new.title,
              (new.starts_at at time zone coalesce(tz, 'Europe/London'))::date, new.venue, new.entries_close_on,
              coalesce(new.cost_minor, 0), new.id, new.created_by);
    end if;
  else
    update exam_session set
           title = case when tg_op = 'UPDATE' and new.title is distinct from old.title then new.title else title end,
           exam_on = (new.starts_at at time zone coalesce(tz, 'Europe/London'))::date,
           venue = new.venue, entries_close_on = new.entries_close_on, fee_minor = coalesce(new.cost_minor, 0),
           deleted_at = new.deleted_at
     where id = x.id;
    if tg_op = 'UPDATE' and new.cost_minor is distinct from old.cost_minor then
      update exam_entry set fee_minor = coalesce(new.cost_minor, 0)
       where session_id = x.id and invoice_id is null and fee_minor = coalesce(old.cost_minor, 0);
    end if;
  end if;
  perform set_config('app.exam_sync', 'off', true);
  return null;
end $$;
create trigger exam_event_to_session after insert or update of kind, title, starts_at, venue, entries_close_on, cost_minor, deleted_at
  on studio_event for each row execute function app.exam_event_to_session();

-- A child's place on the event follows their entries: any confirmed or sat
-- entry → confirmed; only unconfirmed entries → invited (the family can
-- accept); all withdrawn → withdrawn.
create or replace function app.exam_sync_entry(p_session uuid, p_student uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare x exam_session; st participant_status;
begin
  select * into x from exam_session where id = p_session;
  if x.event_id is null then return; end if;
  select case when bool_or(status = 'sat' or (status = 'entered' and confirmed_at is not null)) then 'confirmed'
              when bool_or(status = 'entered') then 'invited' else 'withdrawn' end::participant_status
    into st from exam_entry where session_id = p_session and student_id = p_student;
  if st is null then return; end if;
  perform set_config('app.exam_sync', 'on', true);
  insert into event_participant (studio_id, event_id, student_id, status, decided_by, decided_at)
  values (x.studio_id, x.event_id, p_student, st, auth.uid(), now())
  on conflict (event_id, student_id) do update
     set status = excluded.status, deleted_at = null, decided_by = excluded.decided_by, decided_at = now(), updated_at = now()
   where event_participant.status is distinct from excluded.status or event_participant.deleted_at is not null;
  perform set_config('app.exam_sync', 'off', true);
end $$;

create or replace function app.exam_entry_to_participant() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.exam_syncing() then perform app.exam_sync_entry(new.session_id, new.student_id); end if;
  return null;
end $$;
create trigger exam_entry_to_participant after insert or update of status, confirmed_at on exam_entry
  for each row execute function app.exam_entry_to_participant();

-- And the other way: inviting a class, a family accepting, the office
-- confirming or declining on the Events screen all land on the entries.
create or replace function app.exam_sync_participant(p event_participant) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare x exam_session; inv uuid;
begin
  select * into x from exam_session where event_id = p.event_id and deleted_at is null;
  if x.id is null then return; end if;
  perform set_config('app.exam_sync', 'on', true);
  if p.deleted_at is not null or p.status in ('declined', 'withdrawn') then
    update exam_entry set status = 'withdrawn' where session_id = x.id and student_id = p.student_id and status = 'entered';
  elsif p.status in ('confirmed', 'invited') then
    if exists (select 1 from exam_entry where session_id = x.id and student_id = p.student_id) then
      update exam_entry set status = case when status = 'withdrawn' then 'entered' else status end,
             confirmed_at = case when p.status = 'confirmed' then coalesce(confirmed_at, now()) else confirmed_at end
       where session_id = x.id and student_id = p.student_id and status <> 'sat';
    else
      -- A fee already billed on the event counts as this entry's.
      select ii.invoice_id into inv from invoice_item ii join invoice i on i.id = ii.invoice_id
       where ii.event_id = p.event_id and ii.student_id = p.student_id and ii.deleted_at is null
         and i.deleted_at is null and i.status not in ('void', 'refunded') limit 1;
      insert into exam_entry (studio_id, session_id, student_id, grade, fee_minor, confirmed_at, invoice_id, entered_by)
      values (x.studio_id, x.id, p.student_id, app.exam_grade_guess(p.event_id, p.student_id, p.invited_class_id),
              x.fee_minor, case when p.status = 'confirmed' then coalesce(p.decided_at, now()) end, inv, auth.uid())
      on conflict (session_id, student_id, grade) do nothing;
    end if;
  end if;
  perform set_config('app.exam_sync', 'off', true);
end $$;

create or replace function app.exam_participant_to_entry() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.exam_syncing() then perform app.exam_sync_participant(new); end if;
  return null;
end $$;
create trigger exam_participant_to_entry after insert or update of status, deleted_at on event_participant
  for each row execute function app.exam_participant_to_entry();

-- Entering a child: no fee given means the session's fee.
create or replace function app.enter_exam(p_session uuid, p_student uuid, p_grade text, p_fee int default null, p_framework uuid default null) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare x exam_session; s student; eid uuid;
begin
  select * into x from exam_session where id = p_session and deleted_at is null;
  select * into s from student where id = p_student and deleted_at is null;
  if x.id is null or s.id is null or s.studio_id <> x.studio_id then raise exception 'NOT_FOUND: that exam' using errcode = 'no_data_found'; end if;
  if not (app.is_admin(x.studio_id) or (app.has_role(x.studio_id, 'teacher') and s.id in (select app.teacher_student_ids()))) then
    raise exception 'FORBIDDEN: you can enter children you teach' using errcode = 'insufficient_privilege';
  end if;
  if coalesce(btrim(p_grade), '') = '' then raise exception 'INVALID: which grade?' using errcode = 'check_violation'; end if;
  if x.entries_close_on is not null and x.entries_close_on < current_date and not app.is_admin(x.studio_id) then
    raise exception 'INVALID: entries for this exam have closed — ask the office' using errcode = 'check_violation';
  end if;
  insert into exam_entry (studio_id, session_id, student_id, grade, fee_minor, framework_id, entered_by)
  values (x.studio_id, x.id, s.id, btrim(p_grade), greatest(coalesce(p_fee, x.fee_minor, 0), 0), p_framework, auth.uid())
  on conflict (session_id, student_id, grade) do update set status = 'entered' returning id into eid;
  perform app.notify_family(s.family_id, 'milestone', s.first_name || ' is entered for ' || x.board || ' ' || btrim(p_grade),
                            to_char(x.exam_on, 'FMDay DD FMMonth') || coalesce(' at ' || x.venue, '') || ' · please confirm in Shows and events',
                            '/family/events');
  return eid;
end $$;

-- An exam already sat cannot be withdrawn from.
create or replace function app.withdraw_exam(p_entry uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare e exam_entry;
begin
  select * into e from exam_entry where id = p_entry;
  if e.id is null or not (app.is_admin(e.studio_id) or (app.has_role(e.studio_id, 'teacher') and e.student_id in (select app.teacher_student_ids()))) then
    raise exception 'FORBIDDEN: not your student' using errcode = 'insufficient_privilege';
  end if;
  if e.status = 'sat' then raise exception 'INVALID: this exam has been sat' using errcode = 'check_violation'; end if;
  update exam_entry set status = 'withdrawn' where id = e.id;
end $$;

-- Confirming an entry (the board has accepted it, or the family has said yes).
create or replace function app.confirm_exam_entry(p_entry uuid, p_yes boolean default true) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare e exam_entry;
begin
  select * into e from exam_entry where id = p_entry;
  if e.id is null or not (app.is_admin(e.studio_id) or (app.has_role(e.studio_id, 'teacher') and e.student_id in (select app.teacher_student_ids()))) then
    raise exception 'FORBIDDEN: not your student' using errcode = 'insufficient_privilege';
  end if;
  if e.status <> 'entered' then raise exception 'INVALID: only an entry not yet sat can be confirmed' using errcode = 'check_violation'; end if;
  update exam_entry set confirmed_at = case when p_yes then coalesce(confirmed_at, now()) end where id = e.id;
end $$;

-- Grade, fee and the candidate's time. A billed fee stays as billed.
create or replace function app.update_exam_entry(p_entry uuid, p_grade text, p_fee int, p_sits_at timestamptz) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare e exam_entry;
begin
  select * into e from exam_entry where id = p_entry;
  if e.id is null or not (app.is_admin(e.studio_id) or (app.has_role(e.studio_id, 'teacher') and e.student_id in (select app.teacher_student_ids()))) then
    raise exception 'FORBIDDEN: not your student' using errcode = 'insufficient_privilege';
  end if;
  if coalesce(btrim(p_grade), '') = '' then raise exception 'INVALID: which grade?' using errcode = 'check_violation'; end if;
  if p_fee is distinct from e.fee_minor then
    if not app.is_admin(e.studio_id) then raise exception 'FORBIDDEN: the office sets exam fees' using errcode = 'insufficient_privilege'; end if;
    if e.invoice_id is not null then raise exception 'INVALID: this fee is already billed — use a credit note to change it' using errcode = 'check_violation'; end if;
  end if;
  update exam_entry set grade = btrim(p_grade), fee_minor = greatest(coalesce(p_fee, e.fee_minor), 0), sits_at = p_sits_at where id = e.id;
end $$;

create or replace function app.exam_certificate(p_entry uuid, p_received boolean) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare e exam_entry;
begin
  select * into e from exam_entry where id = p_entry;
  if e.id is null or not (app.is_admin(e.studio_id) or (app.has_role(e.studio_id, 'teacher') and e.student_id in (select app.teacher_student_ids()))) then
    raise exception 'FORBIDDEN: not your student' using errcode = 'insufficient_privilege';
  end if;
  update exam_entry set certificate_received = p_received where id = e.id;
end $$;

-- One invoice per family, once per entry; the lines carry the event so the
-- Events screen and "Coming up" know they are billed.
create or replace function app.bill_exam(p_session uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare x exam_session; f record; inv uuid; n int := 0;
begin
  select * into x from exam_session where id = p_session;
  perform app.require_admin(x.studio_id);
  for f in select s.family_id, jsonb_agg(jsonb_build_object('kind', 'exam_fee', 'description', x.board || ' ' || e.grade || ' — ' || s.first_name,
                    'quantity', 1, 'unit_minor', e.fee_minor, 'student_id', s.id)) items, array_agg(e.id) ids
             from exam_entry e join student s on s.id = e.student_id
            where e.session_id = x.id and e.status <> 'withdrawn' and e.invoice_id is null and e.fee_minor > 0
            group by s.family_id loop
    inv := app.create_invoice(f.family_id, f.items, greatest(coalesce(x.entries_close_on, current_date + 14), current_date + 7), null, 0, true, null);
    update exam_entry set invoice_id = inv where id = any(f.ids);
    if x.event_id is not null then update invoice_item set event_id = x.event_id where invoice_id = inv; end if;
    n := n + 1;
  end loop;
  return n;
end $$;

-- "Bill the fee" on an exam event bills the entries, so nobody pays twice.
create or replace function app.bill_event(p_event uuid, p_due date default null) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare ev studio_event; f record; inv uuid; n int := 0; xs uuid;
begin
  select * into ev from studio_event where id = p_event and deleted_at is null;
  perform app.require_admin(ev.studio_id);
  select id into xs from exam_session where event_id = ev.id and deleted_at is null;
  if xs is not null then return app.bill_exam(xs); end if;
  if coalesce(ev.cost_minor, 0) = 0 then raise exception 'INVALID: this event has no fee' using errcode = 'check_violation'; end if;
  for f in select s.family_id, jsonb_agg(jsonb_build_object('kind', case ev.kind when 'exam' then 'exam_fee' when 'show' then 'show_fee' else 'workshop' end,
                    'description', ev.title || ' — ' || s.first_name, 'quantity', 1, 'unit_minor', ev.cost_minor, 'student_id', s.id)) items,
                  array_agg(s.id) kids
             from event_participant p join student s on s.id = p.student_id
            where p.event_id = ev.id and p.status = 'confirmed' and p.deleted_at is null
              and not exists (select 1 from invoice_item ii join invoice i on i.id = ii.invoice_id
                               where ii.event_id = ev.id and ii.student_id = s.id and ii.deleted_at is null
                                 and i.deleted_at is null and i.status not in ('void', 'refunded'))
            group by s.family_id loop
    inv := app.create_invoice(f.family_id, f.items, coalesce(p_due, (ev.starts_at::date - 7), current_date + 14), null, 0, true, null);
    update invoice_item set event_id = ev.id where invoice_id = inv;
    n := n + 1;
  end loop;
  return n;
end $$;

-- Exams already held as events or as sessions before this migration.
create or replace function app.reconcile_exams(p_studio uuid default null) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare ev studio_event; x exam_session; p event_participant; e record; tz text; n int := 0;
begin
  for ev in select * from studio_event se where se.kind = 'exam' and se.parent_event_id is null and se.deleted_at is null
              and (p_studio is null or se.studio_id = p_studio)
              and not exists (select 1 from exam_session s where s.event_id = se.id) loop
    select timezone into tz from studio where id = ev.studio_id;
    perform set_config('app.exam_sync', 'on', true);
    insert into exam_session (studio_id, board, title, exam_on, venue, entries_close_on, fee_minor, event_id, created_by)
    values (ev.studio_id, coalesce((regexp_match(ev.title, '^([A-Z]{2,6})\M'))[1], 'Board to set'), ev.title,
            (ev.starts_at at time zone coalesce(tz, 'Europe/London'))::date, ev.venue, ev.entries_close_on,
            coalesce(ev.cost_minor, 0), ev.id, ev.created_by);
    perform set_config('app.exam_sync', 'off', true);
    for p in select * from event_participant where event_id = ev.id loop perform app.exam_sync_participant(p); end loop;
    n := n + 1;
  end loop;
  for x in select * from exam_session s where s.event_id is null and not s.imported and s.deleted_at is null
             and (p_studio is null or s.studio_id = p_studio) loop
    select timezone into tz from studio where id = x.studio_id;
    perform set_config('app.exam_sync', 'on', true);
    insert into studio_event (studio_id, kind, status, title, starts_at, venue, entries_close_on, requests_open, cost_minor, created_by)
    values (x.studio_id, 'exam', 'published', app.exam_event_title(x.board, x.title),
            (x.exam_on + time '09:00') at time zone coalesce(tz, 'Europe/London'), x.venue, x.entries_close_on, false,
            nullif(x.fee_minor, 0), x.created_by)
    returning id into x.event_id;
    update exam_session set event_id = x.event_id where id = x.id;
    perform set_config('app.exam_sync', 'off', true);
    for e in select distinct student_id from exam_entry where session_id = x.id loop perform app.exam_sync_entry(x.id, e.student_id); end loop;
    n := n + 1;
  end loop;
  return n;
end $$;
select app.reconcile_exams();

revoke all on function app.confirm_exam_entry(uuid, boolean), app.update_exam_entry(uuid, text, int, timestamptz),
  app.exam_certificate(uuid, boolean), app.reconcile_exams(uuid), app.exam_sync_entry(uuid, uuid),
  app.exam_sync_participant(event_participant), app.exam_grade_guess(uuid, uuid, uuid) from public;
grant execute on function app.confirm_exam_entry(uuid, boolean), app.update_exam_entry(uuid, text, int, timestamptz),
  app.exam_certificate(uuid, boolean) to authenticated;
grant execute on function app.reconcile_exams(uuid) to service_role;

-- ── Uniform ────────────────────────────────────────────────────────────────
alter table class add column uniform text[] not null default '{}'
  check (cardinality(uniform) <= 20 and array_to_string(uniform, '') !~ '[<>]');
alter table class add column uniform_url text check (uniform_url is null or (uniform_url ~ '^https://' and length(uniform_url) <= 300));

create or replace function app.set_class_uniform(p_class uuid, p_items text[], p_url text) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare c class; items text[];
begin
  select * into c from class where id = p_class and deleted_at is null;
  if c.id is null then raise exception 'NOT_FOUND: that class' using errcode = 'no_data_found'; end if;
  perform app.require_admin(c.studio_id);
  items := array(select btrim(i) from unnest(coalesce(p_items, '{}')) i where btrim(i) <> '');
  if exists (select 1 from unnest(items) i where length(i) > 120) then
    raise exception 'INVALID: keep each item under 120 characters' using errcode = 'check_violation';
  end if;
  if nullif(btrim(p_url), '') is not null and btrim(p_url) !~ '^https://' then
    raise exception 'INVALID: the shop link must start with https://' using errcode = 'check_violation';
  end if;
  update class set uniform = items, uniform_url = nullif(btrim(p_url), ''), updated_at = now() where id = c.id;
end $$;

-- The public page: uniform by class name, for open classes only.
create or replace function app.public_class_uniform(p_slug text)
  returns table (class_name text, uniform text[], uniform_url text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select distinct on (c.name) c.name, c.uniform, c.uniform_url
    from class c join studio st on st.id = c.studio_id and st.slug = p_slug and st.deleted_at is null
    join term t on t.id = c.term_id and t.deleted_at is null and t.ends_on >= current_date
   where c.deleted_at is null and c.visibility = 'public' and (cardinality(c.uniform) > 0 or c.uniform_url is not null)
   order by c.name, t.starts_on
$$;

-- A family's children: the uniform for each class they are in.
create or replace function app.child_uniform(p_student uuid)
  returns table (class_id uuid, class_name text, uniform text[], uniform_url text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select c.id, c.name, c.uniform, c.uniform_url
    from enrolment e join class c on c.id = e.class_id and c.deleted_at is null
   where e.student_id = p_student and e.status = 'active' and e.deleted_at is null
     and (cardinality(c.uniform) > 0 or c.uniform_url is not null)
     and (p_student in (select app.guardian_student_ids()) or p_student = app.student_self_id() or app.is_staff(c.studio_id))
   order by c.day_of_week, c.start_time
$$;

-- A class carried into a new term keeps its uniform and public notes.
create or replace function app.class_copy_extras() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare src class;
begin
  if new.copied_from is null then return new; end if;
  select * into src from class where id = new.copied_from;
  if cardinality(new.uniform) = 0 then new.uniform := src.uniform; end if;
  new.uniform_url := coalesce(new.uniform_url, src.uniform_url);
  new.what_to_bring := coalesce(new.what_to_bring, src.what_to_bring);
  new.level_note := coalesce(new.level_note, src.level_note);
  return new;
end $$;
create trigger class_copy_extras before insert on class for each row execute function app.class_copy_extras();

revoke all on function app.set_class_uniform(uuid, text[], text), app.public_class_uniform(text), app.child_uniform(uuid) from public;
grant execute on function app.set_class_uniform(uuid, text[], text), app.child_uniform(uuid) to authenticated;
grant execute on function app.public_class_uniform(text) to authenticated, anon, service_role;

-- ── F3 · Re-enrolment and moving up ────────────────────────────────────────
alter table level add column next_level_id uuid references level(id) on delete set null;

create table reenrolment_round (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  from_term_id uuid not null references term(id) on delete cascade,
  to_term_id   uuid not null references term(id) on delete cascade,
  respond_by   date not null,
  status       text not null default 'draft' check (status in ('draft', 'open', 'closed', 'published', 'cancelled')),
  opened_at    timestamptz,
  closed_at    timestamptz,
  published_at timestamptz,
  created_by   uuid references user_account(id) on delete set null,
  created_at   timestamptz not null default now(),
  check (from_term_id <> to_term_id)
);
create unique index reenrolment_one_live_round on reenrolment_round (from_term_id, to_term_id) where status in ('draft', 'open', 'closed');

create table reenrolment_offer (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  round_id     uuid not null references reenrolment_round(id) on delete cascade,
  student_id   uuid not null references student(id) on delete cascade,
  from_class_id uuid references class(id) on delete set null,
  from_enrolment_id uuid references enrolment(id) on delete set null,
  class_id     uuid references class(id) on delete set null,      -- proposed; null = no class proposed
  reason       text not null default 'stays',                     -- moves_up, stays, by_age, office, none
  status       text not null default 'proposed'
               check (status in ('proposed', 'confirmed', 'declined', 'released', 'placed', 'waitlisted')),
  answered_by  uuid references user_account(id) on delete set null,
  answered_at  timestamptz,
  enrolment_id uuid references enrolment(id) on delete set null,
  waitlist_id  uuid references waitlist_entry(id) on delete set null,
  updated_at   timestamptz not null default now(),
  unique (round_id, from_enrolment_id)
);
create index reenrolment_offer_round on reenrolment_offer (round_id);
create index reenrolment_offer_student on reenrolment_offer (student_id);

alter table reenrolment_round enable row level security; alter table reenrolment_round force row level security;
alter table reenrolment_offer enable row level security; alter table reenrolment_offer force row level security;
-- Families read their own children's places once the office opens a round
-- (app.family_reenrolment); everything is changed through the functions below.
create or replace function app.reenrolment_shown(p_round uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (select 1 from reenrolment_round r where r.id = p_round and r.status in ('open', 'closed', 'published'))
$$;
create policy reenrol_round_admin on reenrolment_round for select using (app.is_admin(studio_id));
create policy reenrol_offer_read on reenrolment_offer for select using (
  app.is_admin(studio_id) or (student_id in (select app.guardian_student_ids()) and app.reenrolment_shown(round_id)));
grant select on reenrolment_round, reenrolment_offer to authenticated;
grant all on reenrolment_round, reenrolment_offer to service_role;

-- The class a child would go into next: the next level up in the same style
-- (the school's own "moves up to", or the next level by order), within its
-- age range; otherwise the same class carried on; otherwise any class of the
-- style that fits their age. Ties go to the same location and time.
create or replace function app.propose_next_class(p_student uuid, p_from_class uuid, p_to_term uuid,
                                                  out class_id uuid, out reason text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare s student; c class; t term; lv level; nxt uuid; yrs int;
begin
  select * into s from student where id = p_student;
  select * into c from class where id = p_from_class;
  select * into t from term where id = p_to_term;
  yrs := case when s.date_of_birth is null then null else extract(year from age(t.starts_on, s.date_of_birth))::int end;
  select * into lv from level where id = c.level_id;
  if lv.id is not null then
    nxt := coalesce(lv.next_level_id, (select l2.id from level l2 where l2.studio_id = c.studio_id and l2.deleted_at is null
                                        and l2.sort_order > lv.sort_order order by l2.sort_order limit 1));
  end if;
  -- 1. Moves up.
  if nxt is not null then
    select k.id into class_id from class k
     where k.term_id = p_to_term and k.deleted_at is null and k.pricing <> 'drop_in'
       and k.dance_style_id is not distinct from c.dance_style_id and k.level_id = nxt
       and (yrs is null or ((k.age_min is null or yrs >= k.age_min) and (k.age_max is null or yrs <= k.age_max)))
     order by (k.location_id = c.location_id) desc, (k.day_of_week = c.day_of_week) desc, abs(extract(epoch from k.start_time - c.start_time)), k.name
     limit 1;
    if class_id is not null then reason := 'moves_up'; return; end if;
  end if;
  -- 2. Stays in the same class, carried on.
  select k.id into class_id from class k
   where k.term_id = p_to_term and k.deleted_at is null and k.pricing <> 'drop_in'
     and (k.copied_from = c.id or (k.dance_style_id is not distinct from c.dance_style_id and k.level_id is not distinct from c.level_id
                                   and k.name = c.name))
     and (yrs is null or ((k.age_min is null or yrs >= k.age_min) and (k.age_max is null or yrs <= k.age_max)))
   order by (k.copied_from = c.id) desc limit 1;
  if class_id is not null then reason := 'stays'; return; end if;
  -- 3. Whatever of the style fits their age, nearest level first.
  select k.id into class_id from class k left join level kl on kl.id = k.level_id
   where k.term_id = p_to_term and k.deleted_at is null and k.pricing <> 'drop_in'
     and k.dance_style_id is not distinct from c.dance_style_id
     and (yrs is null or ((k.age_min is null or yrs >= k.age_min) and (k.age_max is null or yrs <= k.age_max)))
   order by abs(coalesce(kl.sort_order, 0) - coalesce(lv.sort_order, 0)), (k.location_id = c.location_id) desc, k.name
   limit 1;
  if class_id is not null then reason := 'by_age'; return; end if;
  reason := 'none';
end $$;

create or replace function app.start_reenrolment(p_from_term uuid, p_to_term uuid, p_respond_by date) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare ft term; tt term; rid uuid; e record; pr record;
begin
  select * into ft from term where id = p_from_term and deleted_at is null;
  select * into tt from term where id = p_to_term and deleted_at is null;
  if ft.id is null or tt.id is null or ft.studio_id <> tt.studio_id then raise exception 'NOT_FOUND: that term' using errcode = 'no_data_found'; end if;
  perform app.require_admin(ft.studio_id);
  if tt.starts_on <= ft.starts_on then raise exception 'INVALID: choose a term that starts after %', ft.name using errcode = 'check_violation'; end if;
  if p_respond_by is null or p_respond_by < current_date or p_respond_by >= tt.starts_on then
    raise exception 'INVALID: the reply date must be between today and the start of %', tt.name using errcode = 'check_violation';
  end if;
  if exists (select 1 from reenrolment_round where from_term_id = ft.id and to_term_id = tt.id and status in ('draft', 'open', 'closed')) then
    raise exception 'INVALID: re-enrolment into % is already under way' , tt.name using errcode = 'check_violation';
  end if;
  -- No classes in the new term yet: lay them down from this term's.
  if not exists (select 1 from class where term_id = tt.id and deleted_at is null) then
    perform app.copy_classes(array(select id from class where term_id = ft.id and deleted_at is null and pricing <> 'drop_in'), tt.id, false);
  end if;
  insert into reenrolment_round (studio_id, from_term_id, to_term_id, respond_by, created_by)
  values (ft.studio_id, ft.id, tt.id, p_respond_by, auth.uid()) returning id into rid;
  for e in select en.id, en.student_id, en.class_id from enrolment en
             join class c on c.id = en.class_id and c.term_id = ft.id and c.deleted_at is null and c.pricing <> 'drop_in'
             join student s on s.id = en.student_id and s.deleted_at is null
            where en.status = 'active' and en.deleted_at is null and (en.ended_on is null or en.ended_on >= ft.ends_on)
            order by en.started_on loop
    select * into pr from app.propose_next_class(e.student_id, e.class_id, tt.id);
    -- One place per child per class: two of this term's classes leading to
    -- the same next class give one proposal.
    continue when pr.class_id is not null and exists (select 1 from reenrolment_offer x where x.round_id = rid
                                                         and x.student_id = e.student_id and x.class_id = pr.class_id);
    insert into reenrolment_offer (studio_id, round_id, student_id, from_class_id, from_enrolment_id, class_id, reason)
    values (ft.studio_id, rid, e.student_id, e.class_id, e.id, pr.class_id, pr.reason);
  end loop;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (ft.studio_id, auth.uid(), 'create', 'term', tt.id, format('Re-enrolment from %s into %s prepared', ft.name, tt.name));
  return rid;
end $$;

create or replace function app.reenrolment_round_for(p_round uuid, p_states text[]) returns reenrolment_round
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare r reenrolment_round;
begin
  select * into r from reenrolment_round where id = p_round;
  if r.id is null then raise exception 'NOT_FOUND: that re-enrolment' using errcode = 'no_data_found'; end if;
  perform app.require_admin(r.studio_id);
  if not (r.status = any(p_states)) then
    raise exception 'INVALID: this re-enrolment is %', case r.status when 'published' then 'already published' when 'cancelled' then 'cancelled'
      when 'open' then 'open to families' when 'closed' then 'closed' else 'not open yet' end using errcode = 'check_violation';
  end if;
  return r;
end $$;

create or replace function app.set_reenrolment_class(p_offer uuid, p_class uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare o reenrolment_offer; r reenrolment_round;
begin
  select * into o from reenrolment_offer where id = p_offer;
  if o.id is null then raise exception 'NOT_FOUND: that place' using errcode = 'no_data_found'; end if;
  r := app.reenrolment_round_for(o.round_id, array['draft', 'open', 'closed']);
  if p_class is not null and not exists (select 1 from class where id = p_class and term_id = r.to_term_id and deleted_at is null) then
    raise exception 'INVALID: choose a class in the new term' using errcode = 'check_violation';
  end if;
  update reenrolment_offer set class_id = p_class, reason = case when p_class is null then 'none' else 'office' end,
         status = case when status in ('confirmed', 'declined', 'released') and p_class is distinct from o.class_id then 'proposed' else status end,
         answered_at = case when p_class is distinct from o.class_id then null else answered_at end,
         answered_by = case when p_class is distinct from o.class_id then null else answered_by end,
         updated_at = now()
   where id = o.id;
end $$;

-- One message per family, however many children.
create or replace function app.open_reenrolment(p_round uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r reenrolment_round; t term; f record; n int := 0;
begin
  r := app.reenrolment_round_for(p_round, array['draft']);
  select * into t from term where id = r.to_term_id;
  update reenrolment_round set status = 'open', opened_at = now() where id = r.id;
  for f in select s.family_id, string_agg(distinct s.first_name, ' and ') kids
             from reenrolment_offer o join student s on s.id = o.student_id
            where o.round_id = r.id and o.class_id is not null group by s.family_id loop
    perform app.notify_family(f.family_id, 'new_enrolment', 'Confirm ' || f.kids || '’s classes for ' || t.name,
      'Please confirm or let us know by ' || to_char(r.respond_by, 'FMDay DD FMMonth') || '. Places not confirmed are offered to others.', '/family');
    n := n + 1;
  end loop;
  return n;
end $$;

create or replace function app.answer_reenrolment(p_offer uuid, p_yes boolean) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare o reenrolment_offer; r reenrolment_round; office boolean;
begin
  select * into o from reenrolment_offer where id = p_offer;
  select * into r from reenrolment_round where id = o.round_id;
  office := r.id is not null and app.is_admin(r.studio_id);
  if o.id is null or not (o.student_id in (select app.guardian_student_ids()) or office) then
    raise exception 'FORBIDDEN: not your child' using errcode = 'insufficient_privilege';
  end if;
  if not (r.status = 'open' or (office and r.status in ('draft', 'closed'))) then
    raise exception 'INVALID: replies for % are closed — please contact the office', (select name from term where id = r.to_term_id) using errcode = 'check_violation';
  end if;
  if not office and current_date > r.respond_by then
    raise exception 'INVALID: the reply date has passed — please contact the office' using errcode = 'check_violation';
  end if;
  if o.class_id is null and p_yes then raise exception 'INVALID: no class is proposed yet — the office will be in touch' using errcode = 'check_violation'; end if;
  if o.status not in ('proposed', 'confirmed', 'declined', 'released') then
    raise exception 'INVALID: this place is already settled' using errcode = 'check_violation';
  end if;
  update reenrolment_offer set status = case when p_yes then 'confirmed' else 'declined' end,
         answered_by = auth.uid(), answered_at = now(), updated_at = now() where id = o.id;
  return case when p_yes then 'confirmed' else 'declined' end;
end $$;

-- After the reply date, unanswered places go back to the school.
create or replace function app.close_reenrolment(p_round uuid, p_early boolean default false) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r reenrolment_round; n int;
begin
  r := app.reenrolment_round_for(p_round, array['open']);
  if current_date <= r.respond_by and not p_early then
    raise exception 'INVALID: families have until % to reply', to_char(r.respond_by, 'FMDD FMMonth') using errcode = 'check_violation';
  end if;
  update reenrolment_offer set status = 'released', updated_at = now() where round_id = r.id and status = 'proposed';
  get diagnostics n = row_count;
  update reenrolment_round set status = 'closed', closed_at = now() where id = r.id;
  return n;
end $$;

-- Undo a close: released places are proposed again, families can reply.
create or replace function app.reopen_reenrolment(p_round uuid, p_respond_by date default null) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r reenrolment_round;
begin
  r := app.reenrolment_round_for(p_round, array['closed']);
  update reenrolment_offer set status = 'proposed', updated_at = now() where round_id = r.id and status = 'released';
  update reenrolment_round set status = 'open', closed_at = null,
         respond_by = greatest(coalesce(p_respond_by, r.respond_by), current_date) where id = r.id;
end $$;

create or replace function app.cancel_reenrolment(p_round uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r reenrolment_round;
begin
  r := app.reenrolment_round_for(p_round, array['draft', 'open', 'closed']);
  update reenrolment_round set status = 'cancelled' where id = r.id;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (r.studio_id, auth.uid(), 'cancel', 'term', r.to_term_id, 'Re-enrolment cancelled before publishing; nobody was enrolled');
end $$;

-- Publishing makes next term's enrolments: the confirmed, longest-standing
-- first, never beyond a class's places (the rest join its waiting list);
-- then free places are offered to waiting lists.
create or replace function app.publish_reenrolment(p_round uuid) returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r reenrolment_round; t term; o record; eid uuid; wid uuid; placed int := 0; waiting int := 0; released int := 0;
        offered int := 0; k record; nxt uuid; f record;
begin
  r := app.reenrolment_round_for(p_round, array['open', 'closed']);
  if r.status = 'open' then
    if current_date <= r.respond_by then
      raise exception 'INVALID: families have until % to reply — close replies early first', to_char(r.respond_by, 'FMDD FMMonth') using errcode = 'check_violation';
    end if;
    released := app.close_reenrolment(r.id);
  end if;
  select * into t from term where id = r.to_term_id;
  perform set_config('app.bulk_enrol', 'on', true);
  for o in select ro.*, s.first_name, s.family_id from reenrolment_offer ro
             join student s on s.id = ro.student_id and s.deleted_at is null
             left join enrolment fe on fe.id = ro.from_enrolment_id
            where ro.round_id = r.id and ro.status = 'confirmed' and ro.class_id is not null
            order by fe.started_on nulls last, ro.answered_at loop
    if exists (select 1 from enrolment where class_id = o.class_id and student_id = o.student_id and status = 'active' and deleted_at is null) then
      update reenrolment_offer set status = 'placed', updated_at = now() where id = o.id;
      placed := placed + 1;
    elsif app.class_free_places(o.class_id) > 0 then
      insert into enrolment (studio_id, class_id, student_id, status, started_on, note, created_by)
      values (r.studio_id, o.class_id, o.student_id, 'active', t.starts_on,
              'Re-enrolled from ' || coalesce((select name from class where id = o.from_class_id), 'last term'), auth.uid())
      returning id into eid;
      update reenrolment_offer set status = 'placed', enrolment_id = eid, updated_at = now() where id = o.id;
      placed := placed + 1;
    else
      select id into wid from waitlist_entry where class_id = o.class_id and student_id = o.student_id
         and status in ('waiting', 'offered') and deleted_at is null;
      if wid is null then
        insert into waitlist_entry (studio_id, class_id, student_id, status, position, note)
        values (r.studio_id, o.class_id, o.student_id, 'waiting', 0, 'Re-enrolment: confirmed, class full') returning id into wid;
      end if;
      update reenrolment_offer set status = 'waitlisted', waitlist_id = wid, updated_at = now() where id = o.id;
      waiting := waiting + 1;
    end if;
  end loop;
  perform set_config('app.bulk_enrol', 'off', true);
  -- Places nobody took go to whoever is waiting.
  for k in select id from class where term_id = r.to_term_id and deleted_at is null and waitlist_enabled loop
    loop
      nxt := app.offer_next_place(k.id);
      exit when nxt is null;
      offered := offered + 1;
    end loop;
  end loop;
  update reenrolment_round set status = 'published', published_at = now() where id = r.id;
  -- One note per family with a child placed.
  for f in select s.family_id, string_agg(distinct s.first_name, ' and ') kids from reenrolment_offer ro join student s on s.id = ro.student_id
            where ro.round_id = r.id and ro.status = 'placed' group by s.family_id loop
    perform app.notify_family(f.family_id, 'new_enrolment', f.kids || '’s classes for ' || t.name || ' are booked',
      'They start the week of ' || to_char(t.starts_on, 'FMDD FMMonth') || '.', '/family/children');
  end loop;
  perform app.notify_admins(r.studio_id, 'new_enrolment', 'Re-enrolment for ' || t.name || ' published',
    format('%s placed, %s on waiting lists, %s places released', placed, waiting,
           (select count(*) from reenrolment_offer where round_id = r.id and status = 'released')), '/classes');
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (r.studio_id, auth.uid(), 'create', 'term', r.to_term_id, format('Re-enrolment published: %s placed, %s waiting, %s offered from waiting lists', placed, waiting, offered));
  return jsonb_build_object('placed', placed, 'waitlisted', waiting, 'released',
    (select count(*) from reenrolment_offer where round_id = r.id and status = 'released'), 'offered', offered);
end $$;

-- Publishing enrols many children at once: one summary, not one note each.
create or replace function app.on_enrolment_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cname text; child text; teacher uuid;
begin
  if new.status <> 'active' or current_setting('app.bulk_enrol', true) = 'on' then return null; end if;
  select c.name, sm.user_id into cname, teacher
    from class c left join staff_member sm on sm.id = c.teacher_id where c.id = new.class_id;
  select first_name || ' ' || last_name into child from student where id = new.student_id;
  perform app.notify_admins(new.studio_id, 'new_enrolment', child || ' joined ' || cname,
    null, '/classes?id=' || new.class_id);
  perform app.notify_user(new.studio_id, teacher, 'new_enrolment', 'New in ' || cname,
    child || ' joins your class.', '/teach');
  return null;
end $$;

-- What a family sees: each child's proposed class for the next term.
create or replace function app.family_reenrolment()
  returns table (offer_id uuid, round_id uuid, student_id uuid, child text, from_class text, class_id uuid, class_name text,
                 day_of_week smallint, start_time time, location text, price_minor int, pricing text, reason text, status text,
                 respond_by date, term_name text, term_starts date, round_status text, uniform text[])
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select o.id, r.id, s.id, coalesce(s.preferred_name, s.first_name), fc.name, c.id, c.name, c.day_of_week, c.start_time,
         l.name, c.price_minor, c.pricing::text, o.reason, o.status, r.respond_by, t.name, t.starts_on, r.status, c.uniform
    from reenrolment_offer o join reenrolment_round r on r.id = o.round_id and r.status in ('open', 'closed', 'published')
    join term t on t.id = r.to_term_id
    join student s on s.id = o.student_id and s.deleted_at is null
    left join class fc on fc.id = o.from_class_id
    left join class c on c.id = o.class_id
    left join location l on l.id = c.location_id
   where o.student_id in (select app.guardian_student_ids())
     and (r.status <> 'published' or r.published_at > now() - interval '30 days')
   order by t.starts_on, s.first_name, c.day_of_week, c.start_time
$$;

revoke all on function app.propose_next_class(uuid, uuid, uuid), app.start_reenrolment(uuid, uuid, date),
  app.reenrolment_round_for(uuid, text[]), app.set_reenrolment_class(uuid, uuid), app.open_reenrolment(uuid),
  app.answer_reenrolment(uuid, boolean), app.close_reenrolment(uuid, boolean), app.reopen_reenrolment(uuid, date),
  app.cancel_reenrolment(uuid), app.publish_reenrolment(uuid), app.family_reenrolment(), app.reenrolment_shown(uuid) from public;
grant execute on function app.propose_next_class(uuid, uuid, uuid), app.start_reenrolment(uuid, uuid, date),
  app.set_reenrolment_class(uuid, uuid), app.open_reenrolment(uuid), app.answer_reenrolment(uuid, boolean),
  app.close_reenrolment(uuid, boolean), app.reopen_reenrolment(uuid, date), app.cancel_reenrolment(uuid),
  app.publish_reenrolment(uuid), app.family_reenrolment(), app.reenrolment_shown(uuid) to authenticated;

-- ── F7 · Show production pack ──────────────────────────────────────────────
alter table event_routine add column duration_sec smallint check (duration_sec is null or duration_sec between 5 and 3600);
alter table studio_event add column costume_budget_minor integer check (costume_budget_minor is null or costume_budget_minor >= 0);
alter table costume_item add column charge_families boolean not null default true;
alter table costume_order add column invoice_id uuid references invoice(id) on delete set null;
alter table event_helper_slot add column routine_id uuid references event_routine(id) on delete set null;

-- Adding a dancer who is already in an item is a no-op, not an error.
create or replace function app.routine_dancer_once() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if exists (select 1 from routine_dancer where routine_id = new.routine_id and student_id = new.student_id) then return null; end if;
  return new;
end $$;
create trigger routine_dancer_once before insert on routine_dancer for each row execute function app.routine_dancer_once();

-- Dancers in an item follow the class dancing it: confirmed dancers from
-- that class are added; a dancer who drops out of the show leaves its items.
create or replace function app.routine_fill_from_class() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.class_id is null or new.deleted_at is not null then return null; end if;
  if tg_op = 'UPDATE' and new.class_id is not distinct from old.class_id then return null; end if;
  insert into routine_dancer (routine_id, student_id)
  select new.id, p.student_id from event_participant p
   where p.event_id = new.event_id and p.status = 'confirmed' and p.deleted_at is null
     and (p.invited_class_id = new.class_id or exists (select 1 from enrolment en where en.class_id = new.class_id
            and en.student_id = p.student_id and en.status = 'active' and en.deleted_at is null))
  on conflict do nothing;
  return null;
end $$;
create trigger routine_fill_from_class after insert or update of class_id on event_routine
  for each row execute function app.routine_fill_from_class();

create or replace function app.participant_routines() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.status = 'confirmed' and new.deleted_at is null then
    insert into routine_dancer (routine_id, student_id)
    select r.id, new.student_id from event_routine r
     where r.event_id = new.event_id and r.deleted_at is null and r.class_id is not null
       and (new.invited_class_id = r.class_id or exists (select 1 from enrolment en where en.class_id = r.class_id
              and en.student_id = new.student_id and en.status = 'active' and en.deleted_at is null))
    on conflict do nothing;
  elsif tg_op = 'UPDATE' and old.status = 'confirmed' then
    delete from routine_dancer d using event_routine r
     where r.id = d.routine_id and r.event_id = new.event_id and d.student_id = new.student_id;
  end if;
  return null;
end $$;
create trigger participant_routines after insert or update of status, deleted_at on event_participant
  for each row execute function app.participant_routines();

-- The running order: what, who, music and running time, with a quick-change
-- warning when someone dances in two items in a row, and the helpers and
-- chaperones assigned to each item.
create or replace function app.running_order(p_event uuid)
  returns table (id uuid, item_no int, title text, class_id uuid, class_name text, music text, costume text, notes text,
                 duration_sec int, starts_after_sec int, dancers int, quick_change text, quick_change_count int, helpers text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare ev studio_event;
begin
  select * into ev from studio_event e where e.id = p_event and e.deleted_at is null;
  if ev.id is null or not app.is_staff(ev.studio_id) then raise exception 'FORBIDDEN: staff only' using errcode = 'insufficient_privilege'; end if;
  return query
  with items as (
    select r.*, row_number() over (order by r.position, r.title, r.id)::int n
      from event_routine r where r.event_id = ev.id and r.deleted_at is null
  )
  select i.id, i.n, i.title, i.class_id, c.name, i.music, i.costume, i.notes, i.duration_sec::int,
         coalesce(sum(i.duration_sec) over (order by i.n rows between unbounded preceding and 1 preceding), 0)::int,
         (select count(*)::int from routine_dancer d where d.routine_id = i.id),
         (select string_agg(coalesce(s.preferred_name, s.first_name) || ' ' || left(s.last_name, 1) || '.', ', ' order by s.first_name)
            from routine_dancer d join routine_dancer d2 on d2.student_id = d.student_id
            join items p on p.id = d2.routine_id and p.n = i.n - 1
            join student s on s.id = d.student_id where d.routine_id = i.id),
         (select count(*)::int from routine_dancer d join routine_dancer d2 on d2.student_id = d.student_id
            join items p on p.id = d2.routine_id and p.n = i.n - 1 where d.routine_id = i.id),
         (select string_agg(sl.role || ': ' || coalesce((select string_agg(u.name, ', ' order by u.created_at) from event_helper_signup u where u.slot_id = sl.id), 'nobody yet'), '; ' order by sl.role)
            from event_helper_slot sl where sl.routine_id = i.id and sl.deleted_at is null)
    from items i left join class c on c.id = i.class_id
   order by i.n;
end $$;

-- Costume budget: what the costumes cost, what families are charged, what
-- the school pays, and what has been billed.
create or replace function app.costume_budget(p_event uuid)
  returns table (budget_minor int, total_minor bigint, families_minor bigint, school_minor bigint, billed_minor bigint,
                 to_bill int, lines int, sized int)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare ev studio_event;
begin
  select * into ev from studio_event where id = p_event;
  if not app.is_staff(ev.studio_id) then raise exception 'FORBIDDEN: staff only' using errcode = 'insufficient_privilege'; end if;
  return query
  select ev.costume_budget_minor,
         coalesce(sum(i.price_minor), 0)::bigint,
         coalesce(sum(i.price_minor) filter (where i.charge_families), 0)::bigint,
         coalesce(sum(i.price_minor) filter (where not i.charge_families), 0)::bigint,
         coalesce(sum(i.price_minor) filter (where o.invoice_id is not null), 0)::bigint,
         (count(*) filter (where i.charge_families and i.price_minor > 0 and o.invoice_id is null))::int,
         count(l.*)::int, (count(*) filter (where l.size is not null))::int
    from app.costume_list(p_event) l join costume_item i on i.id = l.item_id
    left join costume_order o on o.item_id = l.item_id and o.student_id = l.student_id;
end $$;

-- Costume charges on families' accounts, once per dancer and item.
create or replace function app.bill_costumes(p_event uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare ev studio_event; f record; inv uuid; n int := 0;
begin
  select * into ev from studio_event where id = p_event and deleted_at is null;
  perform app.require_admin(ev.studio_id);
  for f in select s.family_id,
                  jsonb_agg(jsonb_build_object('kind', 'costume', 'description', i.name || ' — ' || ev.title || ' — ' || s.first_name,
                    'quantity', 1, 'unit_minor', i.price_minor, 'student_id', s.id)) items
             from app.costume_list(p_event) l join costume_item i on i.id = l.item_id
             join student s on s.id = l.student_id
             left join costume_order o on o.item_id = l.item_id and o.student_id = l.student_id
            where i.charge_families and i.price_minor > 0 and o.invoice_id is null
            group by s.family_id loop
    inv := app.create_invoice(f.family_id, f.items, greatest(ev.starts_at::date - 14, current_date + 7), null, 0, true, null);
    update invoice_item set event_id = ev.id where invoice_id = inv;
    insert into costume_order (item_id, student_id, invoice_id)
    select l.item_id, l.student_id, inv
      from app.costume_list(p_event) l join costume_item i on i.id = l.item_id
      join student s on s.id = l.student_id and s.family_id = f.family_id
      left join costume_order o on o.item_id = l.item_id and o.student_id = l.student_id
     where i.charge_families and i.price_minor > 0 and o.invoice_id is null
    on conflict (item_id, student_id) do update set invoice_id = excluded.invoice_id, updated_at = now();
    n := n + 1;
  end loop;
  return n;
end $$;

-- Child performance licences. In England and Wales many public performances
-- by children of compulsory school age need a licence from the local
-- authority, with exemptions; whether one is needed is the school's decision.
create table performer_licence (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  event_id    uuid not null references studio_event(id) on delete cascade,
  student_id  uuid not null references student(id) on delete cascade,
  needed      text not null default 'unknown' check (needed in ('unknown', 'needed', 'not_needed')),
  status      text not null default 'not_applied' check (status in ('not_applied', 'applied', 'issued', 'refused')),
  authority   text check (authority is null or length(authority) <= 120),
  reference   text check (reference is null or length(reference) <= 80),
  issued_on   date,
  expires_on  date,
  performance_days smallint check (performance_days is null or performance_days between 0 and 366),
  note        text check (note is null or length(note) <= 300),
  updated_by  uuid references user_account(id) on delete set null,
  updated_at  timestamptz not null default now(),
  unique (event_id, student_id),
  check (expires_on is null or issued_on is null or expires_on >= issued_on)
);
alter table performer_licence enable row level security; alter table performer_licence force row level security;
create policy performer_licence_staff on performer_licence for select using (app.is_staff(studio_id));
grant select on performer_licence to authenticated;
grant all on performer_licence to service_role;

create or replace function app.licence_tracker(p_event uuid)
  returns table (student_id uuid, dancer text, age_on_day int, items int, needed text, status text, authority text,
                 reference text, issued_on date, expires_on date, performance_days int, note text, flag text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare ev studio_event;
begin
  select * into ev from studio_event e where e.id = p_event and e.deleted_at is null;
  if ev.id is null or not app.is_staff(ev.studio_id) then raise exception 'FORBIDDEN: staff only' using errcode = 'insufficient_privilege'; end if;
  return query
  select s.id, s.first_name || ' ' || s.last_name,
         case when s.date_of_birth is null then null else extract(year from age(ev.starts_at::date, s.date_of_birth))::int end,
         (select count(*)::int from routine_dancer d join event_routine r on r.id = d.routine_id and r.event_id = ev.id and r.deleted_at is null
           where d.student_id = s.id),
         coalesce(l.needed, 'unknown'), coalesce(l.status, 'not_applied'), l.authority, l.reference, l.issued_on, l.expires_on,
         l.performance_days::int, l.note,
         case when coalesce(l.needed, 'unknown') = 'not_needed' then 'not_needed'
              when coalesce(l.needed, 'unknown') = 'unknown' then 'decide'
              when l.status = 'issued' and (l.expires_on is null or l.expires_on >= ev.starts_at::date) then 'ok'
              when l.status = 'issued' then 'expired'
              when l.status = 'refused' then 'refused'
              else 'missing' end
    from event_participant p join student s on s.id = p.student_id and s.deleted_at is null
    left join performer_licence l on l.event_id = ev.id and l.student_id = s.id
   where p.event_id = ev.id and p.status = 'confirmed' and p.deleted_at is null
   order by s.first_name, s.last_name;
end $$;

create or replace function app.set_licence(p_event uuid, p_student uuid, p_needed text, p_status text, p_authority text,
                                           p_reference text, p_issued date, p_expires date, p_days int, p_note text) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare ev studio_event;
begin
  select * into ev from studio_event where id = p_event and deleted_at is null;
  if ev.id is null then raise exception 'NOT_FOUND: that event' using errcode = 'no_data_found'; end if;
  perform app.require_admin(ev.studio_id);
  if not exists (select 1 from event_participant where event_id = ev.id and student_id = p_student and status = 'confirmed' and deleted_at is null) then
    raise exception 'INVALID: that dancer is not in this show' using errcode = 'check_violation';
  end if;
  if p_status = 'issued' and p_issued is null then raise exception 'INVALID: add the date the licence was issued' using errcode = 'check_violation'; end if;
  if p_expires is not null and p_issued is not null and p_expires < p_issued then
    raise exception 'INVALID: the licence cannot end before it was issued' using errcode = 'check_violation';
  end if;
  insert into performer_licence (studio_id, event_id, student_id, needed, status, authority, reference, issued_on, expires_on, performance_days, note, updated_by)
  values (ev.studio_id, ev.id, p_student, coalesce(p_needed, 'unknown'), coalesce(p_status, 'not_applied'), nullif(btrim(p_authority), ''),
          nullif(btrim(p_reference), ''), p_issued, p_expires, p_days, nullif(btrim(p_note), ''), auth.uid())
  on conflict (event_id, student_id) do update set needed = excluded.needed, status = excluded.status, authority = excluded.authority,
     reference = excluded.reference, issued_on = excluded.issued_on, expires_on = excluded.expires_on,
     performance_days = excluded.performance_days, note = excluded.note, updated_by = excluded.updated_by, updated_at = now();
end $$;

-- One decision for every dancer at once ("all need one", "none need one").
create or replace function app.set_licence_needed_all(p_event uuid, p_needed text) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare ev studio_event; n int;
begin
  select * into ev from studio_event where id = p_event and deleted_at is null;
  perform app.require_admin(ev.studio_id);
  if p_needed not in ('unknown', 'needed', 'not_needed') then raise exception 'INVALID: needed, not needed or unknown' using errcode = 'check_violation'; end if;
  insert into performer_licence (studio_id, event_id, student_id, needed, updated_by)
  select ev.studio_id, ev.id, p.student_id, p_needed, auth.uid() from event_participant p
   where p.event_id = ev.id and p.status = 'confirmed' and p.deleted_at is null
  on conflict (event_id, student_id) do update set needed = excluded.needed, updated_by = excluded.updated_by, updated_at = now();
  get diagnostics n = row_count;
  return n;
end $$;

revoke all on function app.running_order(uuid), app.costume_budget(uuid), app.bill_costumes(uuid), app.licence_tracker(uuid),
  app.set_licence(uuid, uuid, text, text, text, text, date, date, int, text), app.set_licence_needed_all(uuid, text) from public;
grant execute on function app.running_order(uuid), app.costume_budget(uuid), app.bill_costumes(uuid), app.licence_tracker(uuid),
  app.set_licence(uuid, uuid, text, text, text, text, date, date, int, text), app.set_licence_needed_all(uuid, text) to authenticated;

-- app.upcoming_costs: the exam and costume rules are folded into the 0060 version
-- (which also handles split-billing shares), so it is not redefined here.
revoke all on function app.upcoming_costs(uuid) from public;
grant execute on function app.upcoming_costs(uuid) to authenticated;

-- ── 0067_performance.sql ──────────────────────────────────────────────────
-- ============================================================================
-- 0067 · Attendance this term, without re-checking every row's security
-- ----------------------------------------------------------------------------
-- "Attendance this term" (teacher's My students, every register row) was a
-- subquery over attendance_record joined to class_session. Under row-level
-- security, each of those rows re-ran the full visibility rules of both
-- tables (which now include location limits, cover windows and media
-- rules), once per row, per child: about 0.7 s per child, 18 s for a class.
--
-- The figure is a summary of a child the caller can already see. So: check
-- that once (app.can_see_student), then count directly. Same result, same
-- access rule, measured in milliseconds.
-- ============================================================================

create or replace function app.term_attendance_pct(p_student uuid) returns int
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare sid uuid; v int;
begin
  if not app.can_see_student(p_student) then return null; end if;
  select studio_id into sid from student where id = p_student;
  select round(100.0 * count(*) filter (where a.status in ('present', 'late')) / nullif(count(*), 0))::int
    into v
    from attendance_record a join class_session s on s.id = a.session_id
   where a.student_id = p_student and a.deleted_at is null and s.deleted_at is null
     and s.starts_at <= now() and s.starts_at >= app.current_term_start(sid);
  return v;
end $$;

revoke all on function app.term_attendance_pct(uuid) from public;
grant execute on function app.term_attendance_pct(uuid) to authenticated;

-- The names of the caller's own classes a child is in (teacher's My students):
-- same idea, the class and enrolment rules are not re-run for every row.
create or replace function app.my_class_names_for(p_student uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select string_agg(distinct c.name, ', ')
    from enrolment e join class c on c.id = e.class_id and c.deleted_at is null
   where e.student_id = p_student and e.status = 'active' and e.deleted_at is null
     and c.id in (select app.teacher_class_ids());
$$;
revoke all on function app.my_class_names_for(uuid) from public;
grant execute on function app.my_class_names_for(uuid) to authenticated;

-- ── 0068_performance.sql ──────────────────────────────────────────────────
-- ============================================================================
-- 0068 · Screens in milliseconds: access checked once per query, not per row
-- ----------------------------------------------------------------------------
-- Measured (tests/perf-budget.test.ts): with the policies as they were, every
-- row of a table read by an owner or administrator ran app.is_admin(studio_id)
-- again: a security-definer function that looks up the caller's memberships,
-- the school's status, the chosen school and any location limit. About 0.2 ms
-- a row, so 1,700 register marks cost 350 ms before any real work, and a
-- report that touches the register four times took seconds. Postgres then
-- judged those plans expensive enough to compile them (JIT), adding ~0.4 s.
--
-- The answer to "is the caller an administrator of school X" does not depend
-- on the row, only on X. So each per-row call
--
--     app.is_admin(studio_id)
--
-- is rewritten to the same question asked once per query, as a set:
--
--     coalesce(studio_id in (select app.admin_studio_ids()), false)
--
-- where app.admin_studio_ids() is exactly the schools for which
-- app.is_admin() is true (it tests app.is_admin itself, over the caller's own
-- memberships, which is the only place a true answer can come from). The
-- coalesce keeps a null school answering false, as before, so the rewrite is
-- the same rule under NOT and OR too. The same is done for app.is_staff and
-- app.has_role(..., VARIADIC ARRAY[...]).
--
-- Nothing about who may see what changes; tests/perf-budget.test.ts restores
-- the original policies inside a transaction and checks every table returns
-- the same rows for every role.
--
-- app.speed_up_policies() does the rewrite and records each original in
-- app.policy_rewrite. It is idempotent: a later migration that adds a policy
-- in the old style can call it again.
-- ============================================================================

create or replace function app.admin_studio_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select distinct m.studio_id from app.memberships() m where app.is_admin(m.studio_id)
$$;

create or replace function app.staff_studio_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select distinct m.studio_id from app.memberships() m where app.is_staff(m.studio_id)
$$;

create or replace function app.role_studio_ids(p_roles app_role[]) returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select distinct m.studio_id from app.memberships() m where app.has_role(m.studio_id, variadic p_roles)
$$;

create table if not exists app.policy_rewrite (
  schemaname text not null, tablename text not null, policyname text not null,
  old_qual text, old_check text, new_qual text, new_check text,
  rewritten_at timestamptz not null default now(),
  primary key (schemaname, tablename, policyname)
);
revoke all on app.policy_rewrite from public;

create or replace function app.rewrite_policy_expr(p text) returns text
  language sql immutable as $$
  select regexp_replace(regexp_replace(regexp_replace(p,
    'app\.is_admin\(((?:\w+\.)?\w+)\)', 'COALESCE((\1 IN (SELECT app.admin_studio_ids())), false)', 'g'),
    'app\.is_staff\(((?:\w+\.)?\w+)\)', 'COALESCE((\1 IN (SELECT app.staff_studio_ids())), false)', 'g'),
    'app\.has_role\(((?:\w+\.)?\w+), VARIADIC (ARRAY\[[^]]*\])\)', 'COALESCE((\1 IN (SELECT app.role_studio_ids(\2))), false)', 'g')
$$;

create or replace function app.speed_up_policies() returns int
  language plpgsql as $$
declare r record; nq text; nc text; n int := 0; roles text;
begin
  for r in select * from pg_policies
            where schemaname = 'public'
              and (coalesce(qual, '') ~ 'app\.(is_admin|is_staff|has_role)\('
                   or coalesce(with_check, '') ~ 'app\.(is_admin|is_staff|has_role)\(')
  loop
    nq := case when r.qual is null then null else app.rewrite_policy_expr(r.qual) end;
    nc := case when r.with_check is null then null else app.rewrite_policy_expr(r.with_check) end;
    if nq is not distinct from r.qual and nc is not distinct from r.with_check then continue; end if;
    select string_agg(case when x = 'public' then 'public' else quote_ident(x) end, ', ') into roles
      from unnest(r.roles) x;
    insert into app.policy_rewrite (schemaname, tablename, policyname, old_qual, old_check, new_qual, new_check)
    values (r.schemaname, r.tablename, r.policyname, r.qual, r.with_check, nq, nc)
    on conflict (schemaname, tablename, policyname) do update
       set old_qual = excluded.old_qual, old_check = excluded.old_check,
           new_qual = excluded.new_qual, new_check = excluded.new_check, rewritten_at = now();
    execute format('drop policy %I on %I.%I', r.policyname, r.schemaname, r.tablename);
    execute format('create policy %I on %I.%I as %s for %s to %s%s%s',
      r.policyname, r.schemaname, r.tablename, r.permissive, r.cmd, roles,
      case when nq is null then '' else ' using (' || nq || ')' end,
      case when nc is null then '' else ' with check (' || nc || ')' end);
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function app.speed_up_policies() from public;

select app.speed_up_policies();

-- ============================================================================
-- Per-child summaries, for a whole list at once
-- ----------------------------------------------------------------------------
-- My students and the register showed, for every child, attendance this term
-- (app.term_attendance_pct), who may collect them (app.collection_brief) and
-- the teacher's classes they are in (app.my_class_names_for). Each of those
-- checks access for its one child, and each check rebuilds the caller's whole
-- set of children (app.teacher_student_ids and friends): ~10 ms a child, and
-- 8 s in the browser for a teacher's 23 children.
--
-- These take the list, work out once which of those children the caller may
-- see (the same rule as app.can_see_student / app.collection_brief, asked as a
-- set), then compute every child's figure in one pass. A child the caller may
-- not see simply has no row.
-- ============================================================================

-- Exactly the children in p_ids for whom app.can_see_student() is true.
create or replace function app.visible_student_ids(p_ids uuid[]) returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.id from student s
   where s.id = any(p_ids) and s.deleted_at is null and (
         s.studio_id in (select app.admin_studio_ids())
      or s.id = (select app.student_self_id())
      or s.id in (select app.guardian_student_ids())
      or (s.studio_id in (select app.role_studio_ids(array['teacher']::app_role[]))
          and s.id in (select app.teacher_student_ids())))
$$;

-- app.term_attendance_pct for many children.
create or replace function app.term_attendance_pcts(p_ids uuid[]) returns table (student_id uuid, pct int)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with v as (select s.id, app.current_term_start(s.studio_id) as since from student s
              where s.id in (select app.visible_student_ids(p_ids)))
  select v.id, round(100.0 * count(*) filter (where a.status in ('present', 'late')) / nullif(count(a.id), 0))::int
    from v
    left join attendance_record a on a.student_id = v.id and a.deleted_at is null
     and exists (select 1 from class_session s where s.id = a.session_id and s.deleted_at is null
                    and s.starts_at <= now() and s.starts_at >= v.since)
   group by v.id
$$;

-- app.collection_brief for many children.
create or replace function app.collection_briefs(p_ids uuid[]) returns table (student_id uuid, brief jsonb)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with s as (
    select s.id, s.family_id,
           (s.studio_id in (select app.admin_studio_ids())
            or (s.studio_id in (select app.role_studio_ids(array['teacher']::app_role[]))
                and (s.id in (select app.teacher_student_ids()) or s.id in (select app.teacher_event_student_ids())))) as staff
      from student s where s.id = any(p_ids) and s.deleted_at is null),
  ok as (select * from s where staff or id in (select app.guardian_student_ids()))
  select ok.id, coalesce((
    select jsonb_agg(jsonb_build_object('name', x.name, 'relationship', x.relationship, 'allowed', x.allowed)
                     order by x.allowed desc, x.name)
      from (select c.full_name as name, c.relationship, c.allowed from collection_permission c
             where c.student_id = ok.id and c.deleted_at is null and (c.allowed or ok.staff)
            union all
            select g.full_name, g.relationship, false from guardian g join guardian_access a on a.guardian_id = g.id
             where ok.staff and g.family_id = ok.family_id and g.deleted_at is null and not a.may_collect) x), '[]'::jsonb)
    from ok
$$;

-- app.my_class_names_for for many children.
create or replace function app.my_class_names(p_ids uuid[]) returns table (student_id uuid, names text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select e.student_id, string_agg(distinct c.name, ', ')
    from enrolment e join class c on c.id = e.class_id and c.deleted_at is null
   where e.student_id = any(p_ids) and e.status = 'active' and e.deleted_at is null
     and c.id in (select app.teacher_class_ids())
   group by e.student_id
$$;

-- app.consent_now for many children: the same visibility rule as
-- app.can_see_consent, asked as a set, then each visible child's consent.
create or replace function app.consents_now(p_ids uuid[], p_kind text) returns table (student_id uuid, granted boolean)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.id, (select e.granted from app.consent_effective(s.id, p_kind) e)
    from student s
   where s.id = any(p_ids) and s.deleted_at is null
     and not app.is_support_viewer(s.studio_id)
     and (s.studio_id in (select app.admin_studio_ids())
          or s.id in (select app.guardian_student_ids())
          or s.id = (select app.student_self_id())
          or (s.studio_id in (select app.role_studio_ids(array['teacher']::app_role[]))
              and (s.id in (select app.teacher_student_ids()) or s.id in (select app.teacher_event_student_ids()))))
$$;
revoke all on function app.consents_now(uuid[], text) from public;
grant execute on function app.consents_now(uuid[], text) to authenticated;

revoke all on function app.visible_student_ids(uuid[]) from public;
revoke all on function app.term_attendance_pcts(uuid[]) from public;
revoke all on function app.collection_briefs(uuid[]) from public;
revoke all on function app.my_class_names(uuid[]) from public;
grant execute on function app.visible_student_ids(uuid[]) to authenticated;
grant execute on function app.term_attendance_pcts(uuid[]) to authenticated;
grant execute on function app.collection_briefs(uuid[]) to authenticated;
grant execute on function app.my_class_names(uuid[]) to authenticated;

-- ============================================================================
-- No JIT compilation for this database
-- ----------------------------------------------------------------------------
-- Postgres compiles a query to machine code when its estimated cost passes
-- jit_above_cost. Row-level security makes the estimates of ordinary screen
-- queries look enormous (each policy function is costed as if it ran per row),
-- so small, fast queries were being compiled: 0.4 to 6 s of compiling for a
-- query that then ran in 20 ms (measured: the family home's children, the
-- student list). This app only runs short queries; JIT never pays for itself.
-- The in-browser database has no JIT, so this changes nothing there. Where the
-- migration may not alter the database (a hosted service), it says so and
-- carries on; set jit = off in the service's settings instead.
-- ============================================================================
do $$
begin
  execute format('alter database %I set jit = off', current_database());
exception when others then
  raise notice 'could not turn JIT off for this database (%); set jit = off in its settings', sqlerrm;
end $$;
-- And for the connection running the migrations, which has already started.
set jit = off;

-- ── 0070_register_reminders.sql ───────────────────────────────────────────
-- ============================================================================
-- 0070 · Reminders for registers left incomplete
-- ----------------------------------------------------------------------------
-- A register is complete when it has been closed (app.close_register refuses
-- while anyone is unmarked, so "closed" means every child is accounted for).
--
--   1. The morning after the class (default 08:00, school time), if the
--      register is still not complete, the teacher who took the class (the
--      cover teacher when there was one) is reminded.
--   2. If it is still not complete a set time after that (default 24 hours,
--      i.e. the next morning), the owner and administrators are told it is
--      incomplete and that the teacher was reminded.
--
-- Each step happens once per session (register_reminder). Cancelled classes
-- never count. Only classes in the last 14 days are looked at, so turning the
-- feature on does not flood anyone with old registers. Runs from app.tick.
-- ============================================================================

alter table studio
  add column if not exists register_reminders boolean not null default true,
  add column if not exists register_reminder_hour smallint not null default 8
    check (register_reminder_hour between 0 and 23),
  add column if not exists register_escalate_hours smallint not null default 24
    check (register_escalate_hours between 2 and 96);

create table if not exists register_reminder (
  session_id          uuid primary key references class_session(id) on delete cascade,
  studio_id           uuid not null references studio(id) on delete cascade,
  teacher_user_id     uuid references user_account(id) on delete set null,
  teacher_reminded_at timestamptz,
  escalated_at        timestamptz
);
alter table register_reminder enable row level security;
alter table register_reminder force row level security;
create policy register_reminder_office on register_reminder for select
  using (app.is_admin(studio_id));
grant select on register_reminder to authenticated;
grant all on register_reminder to service_role;

-- Sessions whose register is still incomplete, with when each step falls due.
create or replace function app.incomplete_registers(p_studio uuid, p_now timestamptz default now())
  returns table (session_id uuid, class_name text, starts_at timestamptz, teacher_user_id uuid, teacher_name text,
                 remind_at timestamptz, escalate_at timestamptz, teacher_reminded_at timestamptz, escalated_at timestamptz)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select cs.id, c.name, cs.starts_at,
         sm.user_id, sm.display_name,
         (((cs.starts_at at time zone st.timezone)::date + 1) + make_time(st.register_reminder_hour, 0, 0)) at time zone st.timezone,
         (((cs.starts_at at time zone st.timezone)::date + 1) + make_time(st.register_reminder_hour, 0, 0)) at time zone st.timezone
           + make_interval(hours => st.register_escalate_hours),
         rr.teacher_reminded_at, rr.escalated_at
    from class_session cs
    join class c on c.id = cs.class_id and c.deleted_at is null
    join studio st on st.id = cs.studio_id
    left join staff_member sm on sm.id = coalesce(cs.teacher_id, c.teacher_id)
    left join register_reminder rr on rr.session_id = cs.id
   where cs.studio_id = p_studio and cs.deleted_at is null and cs.status <> 'cancelled'
     and cs.register_closed_at is null
     and cs.ends_at < p_now and cs.starts_at > p_now - interval '14 days';
$$;

-- One pass for one school: remind teachers, then tell the office. Returns how many notices went out.
create or replace function app.register_reminders(p_studio uuid, p_now timestamptz default now()) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare st studio; r record; n int := 0; day text;
begin
  select * into st from studio where id = p_studio and deleted_at is null;
  if st.id is null or not st.register_reminders then return 0; end if;
  for r in select * from app.incomplete_registers(p_studio, p_now) loop
    day := to_char(r.starts_at at time zone st.timezone, 'FMDy FMDD FMMon');
    -- Step 1: the teacher, the morning after.
    if r.teacher_reminded_at is null and p_now >= r.remind_at and r.teacher_user_id is not null then
      perform app.notify_user(p_studio, r.teacher_user_id, 'register_overdue',
        'Register not completed: ' || r.class_name || ', ' || day,
        'Please mark everyone and close the register.', '/teach/register/?session=' || r.session_id);
      insert into register_reminder (session_id, studio_id, teacher_user_id, teacher_reminded_at)
      values (r.session_id, p_studio, r.teacher_user_id, p_now)
      on conflict (session_id) do update set teacher_reminded_at = excluded.teacher_reminded_at,
                                             teacher_user_id = excluded.teacher_user_id;
      n := n + 1;
    -- Step 2: the office, once the teacher has had the set time.
    elsif r.escalated_at is null and p_now >= r.escalate_at
          and (r.teacher_reminded_at is not null or r.teacher_user_id is null) then
      perform app.notify_admins(p_studio, 'register_overdue',
        'Incomplete register: ' || r.class_name || ', ' || day,
        coalesce(r.teacher_name, 'No teacher') ||
          case when r.teacher_reminded_at is not null then ' was reminded ' || to_char(r.teacher_reminded_at at time zone st.timezone, 'FMDy FMDD FMMon "at" HH24:MI') || '.'
               else ' was not set for this class.' end,
        '/teach/register/?session=' || r.session_id);
      insert into register_reminder (session_id, studio_id, teacher_user_id, escalated_at)
      values (r.session_id, p_studio, r.teacher_user_id, p_now)
      on conflict (session_id) do update set escalated_at = excluded.escalated_at;
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;

-- What the owner's Today shows: registers the office has been told about, still open.
create or replace function app.overdue_registers(p_studio uuid)
  returns table (session_id uuid, class_name text, starts_at timestamptz, teacher_name text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select i.session_id, i.class_name, i.starts_at, i.teacher_name
    from app.incomplete_registers(p_studio) i
   where app.is_admin(p_studio) and i.escalated_at is not null
   order by i.starts_at;
$$;

revoke all on function app.incomplete_registers(uuid, timestamptz) from public, authenticated, anon;
revoke all on function app.register_reminders(uuid, timestamptz) from public, authenticated, anon;
grant execute on function app.incomplete_registers(uuid, timestamptz), app.register_reminders(uuid, timestamptz) to service_role;
revoke all on function app.overdue_registers(uuid) from public;
grant execute on function app.overdue_registers(uuid) to authenticated;

-- The scheduled tick (as in 0058) also sends register reminders.
create or replace function app.tick() returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s record; auto int := 0; released int := 0; checks int := 0; holds int; digests int;
        due int := 0; offers int := 0; n int; moves int := 0; ret int := 0; regs int := 0;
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
    -- Registers left incomplete: the teacher, then the office (0070).
    begin
      regs := regs + coalesce(app.register_reminders(s.id), 0);
    exception when others then null;
    end;
  end loop;
  digests := app.send_digests();
  return jsonb_build_object('automations', auto, 'released', released, 'staff_checks', checks,
                            'holds_lapsed', holds, 'digests', digests, 'invoices_due', due,
                            'offers_expired', offers, 'moves', moves, 'retention', ret,
                            'register_reminders', regs, 'at', now());
end $$;

-- ── 0071_trial_feedback.sql ───────────────────────────────────────────────
-- ============================================================================
-- 0071 · The teacher's view of a trial
-- ----------------------------------------------------------------------------
-- A child on a trial is highlighted on the register, and the teacher (or the
-- cover teacher) can say how it went: a recommendation (ready to join, better
-- in another class, not ready yet) and comments. It is for the school's
-- decision about enrolling the child, so it is staff-only: the owner and
-- administrators and the class's teachers read it; families and students
-- never do. Saving it tells the office, and the trial shows the teacher's
-- view wherever the office sees it (enrolment, the class page, Today).
-- ============================================================================

create table if not exists trial_feedback (
  trial_id        uuid primary key references trial(id) on delete cascade,
  studio_id       uuid not null references studio(id) on delete cascade,
  recommendation  text check (recommendation in ('ready', 'other_class', 'not_ready')),
  comments        text check (comments is null or length(comments) <= 2000),
  written_by      uuid references user_account(id) on delete set null,
  written_by_name text,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  check (recommendation is not null or nullif(btrim(comments), '') is not null)
);
alter table trial_feedback enable row level security;
alter table trial_feedback force row level security;

-- Who may write it: the office, or a teacher of the class or the trial's session (cover included).
create or replace function app.can_write_trial_feedback(p_trial uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (
    select 1 from trial t
      left join class_session cs on cs.id = t.session_id
      left join staff_member sm on sm.id = cs.teacher_id and sm.deleted_at is null
     where t.id = p_trial and t.deleted_at is null and not app.is_support_viewer(t.studio_id)
       and (app.is_admin(t.studio_id)
            or t.class_id in (select app.teacher_class_ids())
            or sm.user_id = auth.uid()));
$$;

create policy trial_feedback_staff_read on trial_feedback for select
  using (app.can_write_trial_feedback(trial_id));
grant select on trial_feedback to authenticated;
grant all on trial_feedback to service_role;

create or replace function app.save_trial_feedback(p_trial uuid, p_recommendation text, p_comments text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare t record; who text; child text; word text; first boolean;
begin
  if not app.can_write_trial_feedback(p_trial) then
    raise exception 'FORBIDDEN: only the class''s teacher or the office can write about this trial' using errcode = 'insufficient_privilege';
  end if;
  if p_recommendation is not null and p_recommendation not in ('ready', 'other_class', 'not_ready') then
    raise exception 'INVALID: unknown recommendation' using errcode = 'check_violation';
  end if;
  if p_recommendation is null and nullif(btrim(p_comments), '') is null then
    raise exception 'INVALID: choose how it went or write a comment' using errcode = 'check_violation';
  end if;
  select tr.id, tr.studio_id, tr.student_id, c.name as class_name into t
    from trial tr join class c on c.id = tr.class_id where tr.id = p_trial;
  select coalesce(display_name, (select full_name from user_account where id = auth.uid())) into who
    from staff_member where user_id = auth.uid() and studio_id = t.studio_id and deleted_at is null limit 1;
  who := coalesce(who, (select full_name from user_account where id = auth.uid()), 'Staff');
  select coalesce(preferred_name, first_name) || ' ' || last_name into child from student where id = t.student_id;
  first := not exists (select 1 from trial_feedback where trial_id = p_trial);

  insert into trial_feedback (trial_id, studio_id, recommendation, comments, written_by, written_by_name)
  values (p_trial, t.studio_id, p_recommendation, nullif(btrim(p_comments), ''), auth.uid(), who)
  on conflict (trial_id) do update set recommendation = excluded.recommendation, comments = excluded.comments,
         written_by = excluded.written_by, written_by_name = excluded.written_by_name, updated_at = now();

  word := case p_recommendation when 'ready' then 'Ready to join' when 'other_class' then 'Better in another class'
                                when 'not_ready' then 'Not ready yet' else 'Comments' end;
  perform app.notify_admins(t.studio_id, 'trial_feedback',
    case when first then 'Trial feedback: ' else 'Trial feedback updated: ' end || coalesce(child, 'trial') || ' — ' || word,
    who || ' on ' || t.class_name || coalesce(': “' || left(nullif(btrim(p_comments), ''), 140) || '”', '.'),
    '/enrolment');
end $$;

-- For the office's Today: trials the teacher has written about, not yet decided.
create or replace function app.trials_to_decide(p_studio uuid)
  returns table (trial_id uuid, child text, class_name text, recommendation text, written_by_name text, updated_at timestamptz)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select tr.id, coalesce(s.preferred_name, s.first_name) || ' ' || s.last_name, c.name, f.recommendation, f.written_by_name, f.updated_at
    from trial_feedback f
    join trial tr on tr.id = f.trial_id and tr.deleted_at is null and tr.status in ('booked', 'attended')
    join class c on c.id = tr.class_id
    left join student s on s.id = tr.student_id
   where f.studio_id = p_studio and app.is_admin(p_studio)
   order by f.updated_at desc;
$$;

revoke all on function app.can_write_trial_feedback(uuid), app.save_trial_feedback(uuid, text, text), app.trials_to_decide(uuid) from public;
grant execute on function app.can_write_trial_feedback(uuid), app.save_trial_feedback(uuid, text, text), app.trials_to_decide(uuid) to authenticated;

-- ── 0072_exam_fees.sql ────────────────────────────────────────────────────
-- ============================================================================
-- 0072 · Exam fees: billing on entry, the exam-day register, unpaid reminders
-- ----------------------------------------------------------------------------
-- An exam session already has a fee per entry (0066), and "Bill N fees"
-- invoices the families (app.bill_exam). This adds:
--
--   1. Invoice on entry (optional, per exam): entering a child sends the
--      family an invoice for that child's fee straight away, whoever entered
--      them (the office or the child's teacher).
--   2. The exam-day register: each candidate in time order with whether
--      their fee is paid (Paid · Part paid · Unpaid · Not billed · No fee),
--      and Here / Absent for the day. For the office and the child's teachers.
--   3. Unpaid reminders: 24 hours before a candidate's exam (their time on
--      the examiner's timetable, or 09:00 on the day when none is set), if
--      the fee is not paid, the family is told and the office is told once
--      for that exam with who is unpaid. Each entry is reminded once. Runs
--      from app.tick. The office's Today shows unpaid fees for exams in the
--      next week.
-- ============================================================================

alter table exam_session add column if not exists bill_on_entry boolean not null default false;
alter table exam_entry
  add column if not exists attendance text check (attendance in ('here', 'absent')),
  add column if not exists attendance_at timestamptz,
  add column if not exists unpaid_reminded_at timestamptz;

-- When a candidate's exam starts, for reminders: their own time, else 09:00 school time on the day.
create or replace function app.exam_entry_starts_at(p_sits_at timestamptz, p_exam_on date, p_tz text) returns timestamptz
  language sql immutable as $$
  select coalesce(p_sits_at, (p_exam_on + time '09:00') at time zone coalesce(p_tz, 'Europe/London'));
$$;

-- The fee's state, in one word the screens share.
create or replace function app.exam_fee_state(p_fee int, p_invoice_status invoice_status, p_has_invoice boolean) returns text
  language sql immutable as $$
  select case
    when coalesce(p_fee, 0) = 0 then 'none'
    when not p_has_invoice or p_invoice_status in ('void', 'refunded') then 'unbilled'
    when p_invoice_status = 'paid' then 'paid'
    when p_invoice_status = 'part_paid' then 'part_paid'
    else 'unpaid' end;
$$;

-- Invoice-on-entry bills on the school's behalf when a teacher enters a child.
-- Only definer code in this migration can write this marker (nobody is granted
-- it), it lives for the one transaction, and it is removed straight after.
create table if not exists app.system_billing (tx bigint primary key);
revoke all on app.system_billing from public, authenticated, anon;

create or replace function app.require_admin(p_studio uuid) returns void
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if p_studio is null or not app.is_admin(p_studio) then
    if p_studio is not null and exists (select 1 from app.system_billing where tx = txid_current()) then return; end if;
    raise exception 'FORBIDDEN: only the studio office may change billing'
      using errcode = 'insufficient_privilege';
  end if;
end $$;

-- Billing, without the office check: used by "Bill N fees" and by invoice-on-entry.
create or replace function app.bill_exam_entries(p_session uuid, p_entry uuid default null) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare x exam_session; f record; inv uuid; n int := 0;
begin
  select * into x from exam_session where id = p_session;
  for f in select s.family_id, jsonb_agg(jsonb_build_object('kind', 'exam_fee', 'description', x.board || ' ' || e.grade || ' — ' || s.first_name,
                    'quantity', 1, 'unit_minor', e.fee_minor, 'student_id', s.id)) items, array_agg(e.id) ids
             from exam_entry e join student s on s.id = e.student_id
            where e.session_id = x.id and e.status <> 'withdrawn' and e.fee_minor > 0
              and (e.invoice_id is null
                   or exists (select 1 from invoice i where i.id = e.invoice_id and i.status in ('void', 'refunded')))
              and (p_entry is null or e.id = p_entry)
            group by s.family_id loop
    inv := app.create_invoice(f.family_id, f.items,
             greatest(least(coalesce(x.entries_close_on, x.exam_on - 7), x.exam_on - 2), current_date + 1), null, 0, true, null);
    update exam_entry set invoice_id = inv where id = any(f.ids);
    if x.event_id is not null then update invoice_item set event_id = x.event_id where invoice_id = inv; end if;
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function app.bill_exam_entries(uuid, uuid) from public, authenticated, anon;

create or replace function app.bill_exam(p_session uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare x exam_session;
begin
  select * into x from exam_session where id = p_session;
  perform app.require_admin(x.studio_id);
  return app.bill_exam_entries(p_session, null);
end $$;

-- The office sets whether entering a child invoices the family straight away.
create or replace function app.set_exam_billing(p_session uuid, p_bill_on_entry boolean) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare x exam_session;
begin
  select * into x from exam_session where id = p_session and deleted_at is null;
  if x.id is null then raise exception 'NOT_FOUND: that exam' using errcode = 'no_data_found'; end if;
  perform app.require_admin(x.studio_id);
  update exam_session set bill_on_entry = coalesce(p_bill_on_entry, false) where id = x.id;
end $$;

-- Entering a child (as 0066), then the invoice when the exam asks for it.
create or replace function app.enter_exam(p_session uuid, p_student uuid, p_grade text, p_fee int default null, p_framework uuid default null) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare x exam_session; s student; eid uuid;
begin
  select * into x from exam_session where id = p_session and deleted_at is null;
  select * into s from student where id = p_student and deleted_at is null;
  if x.id is null or s.id is null or s.studio_id <> x.studio_id then raise exception 'NOT_FOUND: that exam' using errcode = 'no_data_found'; end if;
  if not (app.is_admin(x.studio_id) or (app.has_role(x.studio_id, 'teacher') and s.id in (select app.teacher_student_ids()))) then
    raise exception 'FORBIDDEN: you can enter children you teach' using errcode = 'insufficient_privilege';
  end if;
  if coalesce(btrim(p_grade), '') = '' then raise exception 'INVALID: which grade?' using errcode = 'check_violation'; end if;
  if x.entries_close_on is not null and x.entries_close_on < current_date and not app.is_admin(x.studio_id) then
    raise exception 'INVALID: entries for this exam have closed — ask the office' using errcode = 'check_violation';
  end if;
  insert into exam_entry (studio_id, session_id, student_id, grade, fee_minor, framework_id, entered_by)
  values (x.studio_id, x.id, s.id, btrim(p_grade), greatest(coalesce(p_fee, x.fee_minor, 0), 0), p_framework, auth.uid())
  on conflict (session_id, student_id, grade) do update set status = 'entered' returning id into eid;
  perform app.notify_family(s.family_id, 'milestone', s.first_name || ' is entered for ' || x.board || ' ' || btrim(p_grade),
                            to_char(x.exam_on, 'FMDay DD FMMonth') || coalesce(' at ' || x.venue, '') || ' · please confirm in Shows and events',
                            '/family/events');
  if x.bill_on_entry then
    insert into app.system_billing values (txid_current()) on conflict do nothing;
    perform app.bill_exam_entries(x.id, eid);
    delete from app.system_billing where tx = txid_current();
  end if;
  return eid;
end $$;

-- The exam-day register: candidates in time order, with the fee's state.
create or replace function app.exam_register(p_session uuid)
  returns table (entry_id uuid, student_id uuid, student text, grade text, sits_at timestamptz, status text,
                 attendance text, fee_minor int, fee_state text, due_on date, paid_minor int)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select e.id, s.id, coalesce(s.preferred_name, s.first_name) || ' ' || s.last_name, e.grade, e.sits_at, e.status,
         e.attendance, e.fee_minor, app.exam_fee_state(e.fee_minor, i.status, i.id is not null), i.due_on,
         case when i.status in ('paid') then e.fee_minor end
    from exam_session x
    join exam_entry e on e.session_id = x.id and e.status <> 'withdrawn'
    join student s on s.id = e.student_id
    left join invoice i on i.id = e.invoice_id and i.deleted_at is null
   where x.id = p_session and x.deleted_at is null
     and not app.is_support_viewer(x.studio_id)
     and (app.is_admin(x.studio_id)
          or (app.has_role(x.studio_id, 'teacher') and e.student_id in (select app.teacher_student_ids())))
   order by e.sits_at nulls last, e.grade, s.last_name, s.first_name;
$$;

create or replace function app.mark_exam_attendance(p_entry uuid, p_mark text) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare e exam_entry;
begin
  select * into e from exam_entry where id = p_entry;
  if e.id is null or not (app.is_admin(e.studio_id) or (app.has_role(e.studio_id, 'teacher') and e.student_id in (select app.teacher_student_ids()))) then
    raise exception 'FORBIDDEN: not your student' using errcode = 'insufficient_privilege';
  end if;
  if p_mark is not null and p_mark not in ('here', 'absent') then
    raise exception 'INVALID: mark here or absent' using errcode = 'check_violation';
  end if;
  if e.status = 'withdrawn' then raise exception 'INVALID: this entry was withdrawn' using errcode = 'check_violation'; end if;
  update exam_entry set attendance = p_mark, attendance_at = case when p_mark is null then null else now() end where id = e.id;
end $$;

-- Exams on or after today, for the teacher's and office's register link.
create or replace function app.my_exam_days(p_from date default current_date, p_to date default current_date + 7)
  returns table (session_id uuid, board text, title text, exam_on date, venue text, candidates int, unpaid int)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select x.id, x.board, x.title, x.exam_on, x.venue, count(*)::int,
         count(*) filter (where app.exam_fee_state(e.fee_minor, i.status, i.id is not null) in ('unpaid', 'part_paid', 'unbilled'))::int
    from exam_session x
    join exam_entry e on e.session_id = x.id and e.status <> 'withdrawn'
    left join invoice i on i.id = e.invoice_id and i.deleted_at is null
   where x.deleted_at is null and x.exam_on between p_from and p_to
     and x.studio_id in (select app.studio_ids()) and not app.is_support_viewer(x.studio_id)
     and (app.is_admin(x.studio_id)
          or (app.has_role(x.studio_id, 'teacher') and e.student_id in (select app.teacher_student_ids())))
   group by x.id
   order by x.exam_on, x.title;
$$;

-- 24 hours before: one pass for one school. Returns how many notices went out.
create or replace function app.exam_fee_reminders(p_studio uuid, p_now timestamptz default now()) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare st studio; r record; ex record; n int := 0; owed text; tz text;
begin
  select * into st from studio where id = p_studio and deleted_at is null;
  if st.id is null then return 0; end if;
  tz := coalesce(st.timezone, 'Europe/London');
  create temporary table if not exists _exam_unpaid (session_id uuid, child text, grade text, fee int, state text) on commit drop;
  delete from _exam_unpaid;
  for r in
    select e.id, e.session_id, e.fee_minor, s.family_id, coalesce(s.preferred_name, s.first_name) child, s.last_name, e.grade,
           x.board, x.exam_on, x.venue, app.exam_entry_starts_at(e.sits_at, x.exam_on, tz) starts,
           app.exam_fee_state(e.fee_minor, i.status, i.id is not null) state, i.id invoice_id
      from exam_entry e
      join exam_session x on x.id = e.session_id and x.deleted_at is null
      join student s on s.id = e.student_id and s.deleted_at is null
      left join invoice i on i.id = e.invoice_id and i.deleted_at is null
     where e.studio_id = p_studio and e.status = 'entered' and e.fee_minor > 0 and e.unpaid_reminded_at is null
       and x.exam_on between (p_now at time zone tz)::date - 1 and (p_now at time zone tz)::date + 2
  loop
    continue when r.state not in ('unpaid', 'part_paid', 'unbilled');
    continue when not (p_now >= r.starts - interval '24 hours' and p_now < r.starts);
    owed := to_char(r.fee_minor / 100.0, 'FM£999,990.00');
    perform app.notify_family(r.family_id, 'exam_fee_unpaid',
      r.child || '’s exam fee is unpaid: ' || r.board || ' ' || r.grade,
      case r.state when 'unbilled' then 'The ' || owed || ' fee for ' || to_char(r.starts at time zone tz, 'FMDay DD FMMonth "at" HH24:MI')
                                         || ' has not been paid yet. Please contact the school before the exam.'
                   when 'part_paid' then 'Part of the ' || owed || ' fee is still owed for the exam on '
                                         || to_char(r.starts at time zone tz, 'FMDay DD FMMonth "at" HH24:MI') || '. Please pay before the exam.'
                   else 'The ' || owed || ' fee for the exam on ' || to_char(r.starts at time zone tz, 'FMDay DD FMMonth "at" HH24:MI')
                        || ' has not been paid. Please pay before the exam.' end,
      case when r.invoice_id is not null then '/family/payments' else '/family/events' end);
    update exam_entry set unpaid_reminded_at = p_now where id = r.id;
    insert into _exam_unpaid values (r.session_id, r.child || ' ' || r.last_name, r.grade, r.fee_minor, r.state);
    n := n + 1;
  end loop;
  -- The office: once per exam per pass, with who is unpaid.
  for ex in select u.session_id, xs.board, xs.title, xs.exam_on, count(*)::int k,
                  string_agg(u.child || ' (' || u.grade || case u.state when 'unbilled' then ', not billed' when 'part_paid' then ', part paid' else '' end || ')',
                             ', ' order by u.child) who
             from _exam_unpaid u join exam_session xs on xs.id = u.session_id group by u.session_id, xs.board, xs.title, xs.exam_on loop
    perform app.notify_admins(p_studio, 'exam_fee_unpaid',
      'Exam fees unpaid: ' || ex.k || ' for ' || case when ex.title ilike '%' || ex.board || '%' then ex.title else ex.board || ' ' || ex.title end
        || ', ' || to_char(ex.exam_on, 'FMDy DD FMMon'),
      left(ex.who, 400) || '. The families have been reminded.',
      '/exams/register/?session=' || ex.session_id);
    n := n + 1;
  end loop;
  return n;
end $$;

-- For the office's Today: unpaid exam fees for exams in the coming week.
create or replace function app.exam_fees_unpaid(p_studio uuid)
  returns table (session_id uuid, title text, exam_on date, unpaid int, unbilled int, owed_minor int)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select x.id, case when x.title ilike '%' || x.board || '%' then x.title else x.board || ' ' || x.title end, x.exam_on,
         count(*) filter (where st in ('unpaid', 'part_paid'))::int, count(*) filter (where st = 'unbilled')::int, sum(fee)::int
    from (select e.session_id, e.fee_minor fee, app.exam_fee_state(e.fee_minor, i.status, i.id is not null) st
            from exam_entry e left join invoice i on i.id = e.invoice_id and i.deleted_at is null
           where e.studio_id = p_studio and e.status = 'entered') q
    join exam_session x on x.id = q.session_id and x.deleted_at is null
   where app.is_admin(p_studio) and q.st in ('unpaid', 'part_paid', 'unbilled')
     and x.exam_on between current_date and current_date + 7
   group by x.id order by x.exam_on;
$$;

revoke all on function app.exam_fee_reminders(uuid, timestamptz) from public, authenticated, anon;
grant execute on function app.exam_fee_reminders(uuid, timestamptz) to service_role;
revoke all on function app.set_exam_billing(uuid, boolean), app.exam_register(uuid), app.mark_exam_attendance(uuid, text),
                       app.my_exam_days(date, date), app.exam_fees_unpaid(uuid) from public;
grant execute on function app.set_exam_billing(uuid, boolean), app.exam_register(uuid), app.mark_exam_attendance(uuid, text),
                          app.my_exam_days(date, date), app.exam_fees_unpaid(uuid),
                          app.exam_fee_state(int, invoice_status, boolean), app.exam_entry_starts_at(timestamptz, date, text) to authenticated;

-- The scheduled tick (as in 0070) also sends exam fee reminders.
create or replace function app.tick() returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s record; auto int := 0; released int := 0; checks int := 0; holds int; digests int;
        due int := 0; offers int := 0; n int; moves int := 0; ret int := 0; regs int := 0; exams int := 0;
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
    -- Registers left incomplete: the teacher, then the office (0070).
    begin
      regs := regs + coalesce(app.register_reminders(s.id), 0);
    exception when others then null;
    end;
    -- Exam fees unpaid 24 hours before the exam: the family and the office (0072).
    begin
      exams := exams + coalesce(app.exam_fee_reminders(s.id), 0);
    exception when others then null;
    end;
  end loop;
  digests := app.send_digests();
  return jsonb_build_object('automations', auto, 'released', released, 'staff_checks', checks,
                            'holds_lapsed', holds, 'digests', digests, 'invoices_due', due,
                            'offers_expired', offers, 'moves', moves, 'retention', ret,
                            'register_reminders', regs, 'exam_fee_reminders', exams, 'at', now());
end $$;

-- Policies added since 0068 (register_reminder in 0070) ask the office check
-- once per query too.
select app.speed_up_policies();

-- ── 0073_exam_event_details.sql ───────────────────────────────────────────
-- ============================================================================
-- 0073 · An exam made as an event keeps its examining body
-- ----------------------------------------------------------------------------
-- Since 0066 an "Exam" event is the exam session's public face, and creating
-- one makes the session. But the event form had no place for the examining
-- body (RAD, ISTD…), so the session guessed it from the title or said "Board
-- to set". The form now asks for it, and for invoice-on-entry (0072), and
-- saves both to the exam session behind the event.
-- ============================================================================

create or replace function app.set_exam_details(p_event uuid, p_board text, p_bill_on_entry boolean) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare x exam_session;
begin
  select * into x from exam_session where event_id = p_event and deleted_at is null;
  if x.id is null then raise exception 'NOT_FOUND: that exam' using errcode = 'no_data_found'; end if;
  perform app.require_admin(x.studio_id);
  update exam_session
     set board = coalesce(nullif(btrim(p_board), ''), board),
         bill_on_entry = coalesce(p_bill_on_entry, bill_on_entry)
   where id = x.id;
end $$;
revoke all on function app.set_exam_details(uuid, text, boolean) from public;
grant execute on function app.set_exam_details(uuid, text, boolean) to authenticated;

-- ── 0074_payment_exceptions.sql ───────────────────────────────────────────
-- ============================================================================
-- 0074 · Payment exceptions, duplicate protection, provider events
--        (expert panel: SW-003 payment reconciliation, SW-018 exceptions)
-- ----------------------------------------------------------------------------
-- 1. Duplicate protection. A payment the office records carries an
--    idempotency key (one per opened sheet): the same submission arriving
--    twice — a double tap, a retry after the connection dropped — returns the
--    first payment instead of taking the money twice. Every provider event is
--    kept by its event id (app.record_provider_event), so a webhook the
--    provider retries is applied once; payments stay unique on their
--    provider reference as before (0016).
-- 2. The provider's entry point. app.record_provider_event takes the raw
--    event as the provider sends it (Stripe's shape) and does everything:
--    payments, failures, refunds (with a credit note, as 0045 does for
--    money the office hands back), failed refunds, disputes and chargebacks,
--    and money that names no invoice we know. The live connection stays off;
--    this is what the webhook route calls once it is on (docs/PAYMENTS.md).
-- 3. Money that matched nothing. The office can record a bank line it cannot
--    place yet, and later match it to a family (and invoice). Provider money
--    for an unknown invoice lands in the same place.
-- 4. One queue: app.payment_exceptions(studio) lists failed cards, disputes,
--    chargebacks, failed refunds, unmatched money and real money left over
--    as credit — what happened, for whom, how much, and what resolves it.
--    app.resolve_payment_exception closes one with a note.
-- 5. Reconciliation fixes found by tests/payment-reconciliation.test.ts:
--    - money paid beyond what an invoice charges (a card payment landing
--      after a transfer for the same invoice) vanished from the family's
--      balance; it is now credit on their account;
--    - aged debt left an invoice with no due date out of every bucket, so the
--      buckets did not add up to the total;
--    - credit for a class the school cancelled ignored the child's own price
--      for the place (the value was looked up and then not used).
-- ============================================================================

-- ── 1. Columns ─────────────────────────────────────────────────────────────
alter table payment add column idempotency_key text;
create unique index payment_idempotency on payment (studio_id, idempotency_key) where idempotency_key is not null;
alter table payment add column dispute_status text check (dispute_status in ('open', 'won', 'lost'));
alter table payment add column disputed_minor bigint not null default 0 check (disputed_minor >= 0);
alter table payment add column dispute_reason text;
alter table payment add column disputed_at timestamptz;
-- Money a lost dispute took back. Part of refunded_minor, kept apart so the
-- provider's cumulative refund figure never overwrites it.
alter table payment add column charged_back_minor bigint not null default 0 check (charged_back_minor >= 0);

alter table refund add column status text not null default 'succeeded' check (status in ('succeeded', 'failed'));
alter table refund add column provider_ref text;
alter table refund add column failure_reason text;
alter table refund add column failed_at timestamptz;

-- ── 5a. Money beyond what an invoice charges is credit ─────────────────────
-- As 0016, plus what live invoices were paid beyond their total (a void
-- invoice charges nothing, so anything paid on it counts).
create or replace function app.family_available_credit(p_family uuid) returns bigint
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce((select sum(amount_minor - refunded_minor) from payment
                    where family_id = p_family and invoice_id is null
                      and succeeded_at is not null and deleted_at is null), 0)
       - coalesce((select sum(amount_minor - refunded_minor) from payment
                    where family_id = p_family and invoice_id is not null and method = 'account'
                      and succeeded_at is not null and deleted_at is null), 0)
       + coalesce((select sum(greatest(i.paid_minor - case when i.status = 'void' then 0 else i.total_minor end, 0))
                     from invoice i where i.family_id = p_family and i.deleted_at is null and i.status <> 'draft'), 0)
$$;

-- ── 5b. Aged debt: an invoice with no due date ages from when it was issued ─
create or replace function app.aged_debt(p_studio uuid)
  returns table (family_id uuid, family_name text, current_minor bigint, d31_60 bigint, d61_90 bigint, d90_plus bigint, total bigint)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  perform app.require_admin(p_studio);
  return query
  with o as (
    select i.family_id, i.total_minor - i.paid_minor as owed,
           current_date - coalesce(i.due_on, i.issued_on, i.created_at::date) as age
      from invoice i
     where i.studio_id = p_studio and i.deleted_at is null and i.status in ('issued', 'part_paid', 'refunded')
       and i.total_minor > i.paid_minor)
  select f.id, f.name,
         coalesce(sum(o.owed) filter (where o.age <= 30), 0)::bigint,
         coalesce(sum(o.owed) filter (where o.age between 31 and 60), 0)::bigint,
         coalesce(sum(o.owed) filter (where o.age between 61 and 90), 0)::bigint,
         coalesce(sum(o.owed) filter (where o.age > 90), 0)::bigint,
         sum(o.owed)::bigint
    from o join family f on f.id = o.family_id
   group by f.id, f.name order by 7 desc;
end $$;

-- ── 5c. Credit for a cancelled class, at the child's own price ─────────────
-- As 0052, with the per-class value worked out from each place's price.
create or replace function app.on_session_cancelled_credit() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare c class; per int; e record; pay uuid; n int;
begin
  if new.status <> 'cancelled' or old.status = 'cancelled' then return null; end if;
  if not (select credit_cancelled_classes from studio where id = new.studio_id) then return null; end if;
  select * into c from class where id = new.class_id;
  if c.pricing not in ('term', 'monthly') then return null; end if;
  n := greatest(1, (select count(*) from class_session x where x.class_id = c.id and x.deleted_at is null));
  for e in select s.id, s.family_id, s.first_name, coalesce(en.price_minor, c.price_minor) price from enrolment en join student s on s.id = en.student_id
            where en.class_id = c.id and en.status = 'active' and en.deleted_at is null loop
    continue when exists (select 1 from session_credit where session_id = new.id and student_id = e.id);
    continue when exists (select 1 from absence_credit where session_id = new.id and student_id = e.id and status = 'active');
    per := case c.pricing when 'term' then round(e.price::numeric / n)::int
                          else round(e.price::numeric * 12 / 52)::int end;
    continue when coalesce(per, 0) <= 0;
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

-- ── 1. Recording a payment once ─────────────────────────────────────────────
-- As record_payment_office (0016, renamed in 0062), with an idempotency key.
-- The same key with the same details returns the payment already recorded;
-- with different details it is refused, because that is a different payment.
create function app.record_payment_office(
  p_family uuid, p_amount_minor bigint, p_method text, p_invoice uuid, p_note text, p_key text)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; owed bigint; pid uuid; prev payment; k text := nullif(btrim(p_key), '');
begin
  select studio_id into sid from family where id = p_family and deleted_at is null;
  perform app.require_admin(sid);
  if k is not null then
    if length(k) < 8 or length(k) > 200 then
      raise exception 'INVALID: an idempotency key is 8 to 200 characters' using errcode = 'check_violation';
    end if;
    perform pg_advisory_xact_lock(hashtext('payment-key:' || sid::text || ':' || k));
    select * into prev from payment where studio_id = sid and idempotency_key = k;
    if prev.id is not null then
      if prev.family_id = p_family and prev.amount_minor = p_amount_minor and prev.method = p_method
         and prev.invoice_id is not distinct from p_invoice then
        return prev.id;
      end if;
      raise exception 'INVALID: this payment was already recorded with different details — open a new form to record another'
        using errcode = 'check_violation';
    end if;
  end if;
  if p_method not in ('bank_transfer', 'cash', 'credit') then
    raise exception 'INVALID: record bank transfers, cash or a credit here — card payments come from the provider'
      using errcode = 'check_violation';
  end if;
  if coalesce(p_amount_minor, 0) <= 0 then
    raise exception 'INVALID: the amount must be more than zero' using errcode = 'check_violation';
  end if;
  if p_method = 'credit' and p_invoice is not null then
    raise exception 'INVALID: a credit is held on account, not against one invoice'
      using errcode = 'check_violation';
  end if;
  if p_invoice is not null then
    select total_minor - paid_minor into owed from invoice
     where id = p_invoice and family_id = p_family and deleted_at is null
       and status in ('issued', 'part_paid', 'refunded');
    if owed is null then
      raise exception 'INVALID: that invoice is not open for this family' using errcode = 'check_violation';
    end if;
    if p_amount_minor > owed then
      raise exception 'INVALID: that is more than the % still owed on this invoice', owed
        using errcode = 'check_violation';
    end if;
  end if;

  insert into payment (studio_id, family_id, invoice_id, amount_minor, method, provider,
                       succeeded_at, note, recorded_by, idempotency_key)
  values (sid, p_family, p_invoice, p_amount_minor, p_method, 'manual', now(),
          nullif(btrim(p_note), ''), auth.uid(), k)
  returning id into pid;

  if p_invoice is null then perform app.allocate_account_credit(p_family); end if;
  return pid;
end $$;

-- The five-argument form is the same call without a key.
create or replace function app.record_payment_office(
  p_family uuid, p_amount_minor bigint, p_method text, p_invoice uuid default null, p_note text default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  return app.record_payment_office(p_family, p_amount_minor, p_method, p_invoice, p_note, null::text);
end $$;

create function app.record_payment(
  p_family uuid, p_amount_minor bigint, p_method text, p_invoice uuid, p_note text, p_key text) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g uuid; r uuid;
begin
  if p_invoice is null or (select family_id from invoice where id = p_invoice) = p_family then
    g := app.scope_open_family(p_family);
  end if;
  r := app.record_payment_office(p_family, p_amount_minor, p_method, p_invoice, p_note, p_key);
  perform app.scope_close(g);
  return r;
end $$;
revoke all on function app.record_payment_office(uuid, bigint, text, uuid, text, text) from public, authenticated, anon;
revoke all on function app.record_payment(uuid, bigint, text, uuid, text, text) from public;
grant execute on function app.record_payment(uuid, bigint, text, uuid, text, text) to authenticated;

-- ── 2. Provider money movements (internal) ──────────────────────────────────
-- A refund made at the provider. As the office's refunds (0045): money handed
-- back beyond what the invoice was overpaid means the family was charged
-- less, so it is a credit note and the invoice stays settled. p_cumulative
-- is the provider's running total refunded on the payment, so replaying an
-- event changes nothing.
create or replace function app.provider_refunded(p_payment uuid, p_cumulative bigint, p_refund_ref text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p payment; inv invoice; target bigint; delta bigint; over bigint; plain bigint; rest bigint;
        credited bigint; num text; cn uuid;
begin
  select * into p from payment where id = p_payment for update;
  target := least(greatest(coalesce(p_cumulative, p.amount_minor), 0) + p.charged_back_minor, p.amount_minor);
  delta := target - p.refunded_minor;
  if delta <= 0 then return; end if;

  plain := delta; rest := 0;
  if p.invoice_id is not null then
    select * into inv from invoice where id = p.invoice_id;
    if inv.status not in ('draft', 'void') then
      over := greatest(inv.paid_minor - inv.total_minor, 0);
      select coalesce(sum(amount_minor), 0) into credited from credit_note where invoice_id = inv.id;
      plain := least(delta, over);
      rest := least(delta - plain, greatest(inv.total_minor - credited, 0));
      plain := delta - rest;
    end if;
  end if;

  if rest > 0 then
    perform pg_advisory_xact_lock(hashtext('credit-note-number:' || inv.studio_id::text));
    select 'CN-' || lpad((coalesce(max(nullif(regexp_replace(number, '\D', '', 'g'), '')::int), 1000) + 1)::text, 4, '0')
      into num from credit_note where studio_id = inv.studio_id;
    insert into credit_note (studio_id, family_id, invoice_id, number, amount_minor, reason,
                             applied_minor, refunded_minor, account_minor)
    values (inv.studio_id, inv.family_id, inv.id, num, rest, 'Refunded by card', 0, rest, 0)
    returning id into cn;
    insert into payment (studio_id, family_id, invoice_id, amount_minor, method, provider, succeeded_at, note, credit_note_id)
    values (inv.studio_id, inv.family_id, inv.id, rest, 'credit', 'ledger', now(), num || ': refunded by card', cn);
  end if;

  update payment set refunded_minor = target,
                     note = concat_ws(' · ', note, 'Refunded ' || app.gbp(delta) || ' by the card provider')
   where id = p.id;
  insert into refund (studio_id, family_id, payment_id, credit_note_id, amount_minor, reason, status, provider_ref)
  values (p.studio_id, p.family_id, p.id, cn, delta, 'Refunded through the card provider', 'succeeded', p_refund_ref);
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p.studio_id, null, 'refund', 'payment', p.id, app.gbp(delta) || ' refunded by the card provider'
          || case when num is not null then ' (' || num || ')' else '' end);
  perform app.unwind_family_credit(p.family_id);
  perform app.recalc_family_balance(p.family_id);
end $$;

-- A refund the provider could not make: the money never left, so the ledger
-- takes the refund back. Any credit note stays: the family is still owed the
-- money, which now shows as credit on their account until it is handed back.
create or replace function app.provider_refund_failed(p_payment uuid, p_amount bigint, p_refund_ref text, p_reason text)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p payment; r refund; amt bigint;
begin
  select * into p from payment where id = p_payment for update;
  select * into r from refund where payment_id = p.id and status = 'succeeded'
     and ((p_refund_ref is not null and provider_ref = p_refund_ref)
          or (provider_ref is null and amount_minor = p_amount))
   order by (provider_ref = p_refund_ref) desc nulls last, created_at desc limit 1;
  if r.id is null then
    select * into r from refund where payment_id = p.id and provider_ref = p_refund_ref and status = 'failed';
    if r.id is not null then return r.id; end if;     -- already recorded
    -- The refund itself never reached us; record it as failed so the office sees it.
    insert into refund (studio_id, family_id, payment_id, amount_minor, reason, status, provider_ref, failure_reason, failed_at)
    values (p.studio_id, p.family_id, p.id, greatest(coalesce(p_amount, 1), 1), 'Refund through the card provider',
            'failed', p_refund_ref, p_reason, now())
    returning * into r;
    return r.id;
  end if;
  amt := least(r.amount_minor, p.refunded_minor - p.charged_back_minor);
  update refund set status = 'failed', failure_reason = p_reason, failed_at = now(),
                    provider_ref = coalesce(provider_ref, p_refund_ref)
   where id = r.id;
  if amt > 0 then
    update payment set refunded_minor = refunded_minor - amt,
                       note = concat_ws(' · ', note, 'Refund of ' || app.gbp(amt) || ' failed')
     where id = p.id;
  end if;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p.studio_id, null, 'refund_failed', 'payment', p.id,
          app.gbp(r.amount_minor) || ' refund failed' || coalesce(': ' || p_reason, ''));
  perform app.recalc_family_balance(p.family_id);
  return r.id;
end $$;

-- A dispute (chargeback). Opened: the office has to respond with the
-- provider. Lost: the money has gone back to the card holder, so the
-- invoice is owed again. Won: nothing changes.
create or replace function app.provider_dispute(p_payment uuid, p_status text, p_amount bigint, p_reason text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p payment; take bigint;
begin
  select * into p from payment where id = p_payment for update;
  if p_status = 'open' then
    update payment set dispute_status = 'open', disputed_minor = least(coalesce(p_amount, amount_minor), amount_minor),
                       dispute_reason = p_reason, disputed_at = coalesce(disputed_at, now())
     where id = p.id and dispute_status is distinct from 'lost';
  elsif p_status = 'won' then
    update payment set dispute_status = 'won' where id = p.id and dispute_status is distinct from 'lost';
  elsif p_status = 'lost' then
    if p.dispute_status = 'lost' then return; end if;
    take := least(coalesce(nullif(p_amount, 0), nullif(p.disputed_minor, 0), p.amount_minor), p.amount_minor - p.charged_back_minor);
    update payment set dispute_status = 'lost', disputed_minor = greatest(disputed_minor, take),
                       disputed_at = coalesce(disputed_at, now()),
                       dispute_reason = coalesce(p_reason, dispute_reason),
                       charged_back_minor = charged_back_minor + take,
                       refunded_minor = least(refunded_minor + take, amount_minor),
                       note = concat_ws(' · ', note, 'Charged back: ' || app.gbp(take))
     where id = p.id;
    insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
    values (p.studio_id, null, 'chargeback', 'payment', p.id, app.gbp(take) || ' charged back by the card provider');
    perform app.unwind_family_credit(p.family_id);
    perform app.recalc_family_balance(p.family_id);
  end if;
end $$;

-- As 0016, idempotent on (provider, reference), and now: a refund is
-- recorded as one (with its credit note), and money beyond what the invoice
-- wants is credit, applied to the family's other open invoices.
create or replace function app.apply_provider_event(
  p_provider text, p_ref text, p_invoice uuid, p_amount_minor bigint,
  p_outcome text, p_failure_code text default null, p_refunded_minor bigint default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare inv invoice; pid uuid;
begin
  if p_outcome not in ('succeeded', 'failed', 'refunded') then
    raise exception 'INVALID: unknown outcome %', p_outcome;
  end if;
  select * into inv from invoice where id = p_invoice and deleted_at is null;
  if inv.id is null then raise exception 'NOT_FOUND: invoice %', p_invoice; end if;

  perform pg_advisory_xact_lock(hashtext('provider-ref:' || p_provider || ':' || p_ref));
  select id into pid from payment where provider = p_provider and provider_ref = p_ref and deleted_at is null;
  if pid is null then
    insert into payment (studio_id, family_id, invoice_id, amount_minor, method, provider,
                         provider_ref, failure_code, succeeded_at)
    values (inv.studio_id, inv.family_id, inv.id, p_amount_minor, 'card', p_provider, p_ref,
            case when p_outcome = 'failed' then coalesce(p_failure_code, 'failed') end,
            case when p_outcome <> 'failed' then now() end)
    returning id into pid;
  elsif p_outcome = 'succeeded' then
    update payment set succeeded_at = coalesce(succeeded_at, now()), failure_code = null where id = pid;
  elsif p_outcome = 'failed' then
    update payment set failure_code = coalesce(p_failure_code, 'failed') where id = pid and succeeded_at is null;
  end if;

  if p_outcome = 'refunded' then
    perform app.provider_refunded(pid, p_refunded_minor, null);
  elsif p_outcome = 'succeeded' then
    perform app.allocate_account_credit_internal(inv.family_id);
    perform app.recalc_family_balance(inv.family_id);
  end if;
  return pid;
end $$;

revoke all on function app.provider_refunded(uuid, bigint, text), app.provider_refund_failed(uuid, bigint, text, text),
  app.provider_dispute(uuid, text, bigint, text) from public, authenticated, anon;

-- ── 3. Money that matched nothing ───────────────────────────────────────────
create table unmatched_payment (
  id              uuid primary key default gen_random_uuid(),
  studio_id       uuid not null references studio(id) on delete cascade,
  source          text not null check (source in ('bank_transfer', 'cash', 'card')),
  amount_minor    bigint not null check (amount_minor > 0),
  received_on     date not null default current_date,
  reference       text,
  note            text,
  provider        text,
  provider_ref    text,
  event_id        text,
  idempotency_key text,
  status          text not null default 'open' check (status in ('open', 'matched', 'dismissed')),
  payment_id      uuid references payment(id) on delete set null,
  family_id       uuid references family(id) on delete set null,
  resolved_note   text,
  resolved_by     uuid references user_account(id) on delete set null,
  resolved_at     timestamptz,
  created_by      uuid references user_account(id) on delete set null,
  created_at      timestamptz not null default now()
);
create unique index unmatched_payment_key on unmatched_payment (studio_id, idempotency_key) where idempotency_key is not null;
create unique index unmatched_payment_ref on unmatched_payment (provider, provider_ref) where provider_ref is not null;
create index unmatched_payment_open on unmatched_payment (studio_id) where status = 'open';

-- Every event a payment provider sent, by its own id: the record that makes
-- a retried webhook harmless, and the trail for reconciling with the bank.
create table provider_event (
  id          uuid primary key default gen_random_uuid(),
  provider    text not null,
  event_id    text not null,
  type        text not null,
  studio_id   uuid references studio(id) on delete cascade,
  payload     jsonb not null,
  outcome     text not null check (outcome in ('applied', 'ignored', 'unmatched')),
  payment_id  uuid references payment(id) on delete set null,
  unmatched_id uuid references unmatched_payment(id) on delete set null,
  note        text,
  received_at timestamptz not null default now(),
  unique (provider, event_id)
);
create index provider_event_studio on provider_event (studio_id, received_at desc);

create table payment_exception_resolution (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  key         text not null,
  kind        text not null,
  note        text not null,
  resolved_by uuid references user_account(id) on delete set null,
  resolved_at timestamptz not null default now(),
  unique (studio_id, key)
);

-- Staff-only, and only through the functions below: no client role can read
-- or write these tables directly.
alter table unmatched_payment enable row level security; alter table unmatched_payment force row level security;
alter table provider_event enable row level security; alter table provider_event force row level security;
alter table payment_exception_resolution enable row level security; alter table payment_exception_resolution force row level security;
revoke all on unmatched_payment, provider_event, payment_exception_resolution from public, authenticated, anon;
grant all on unmatched_payment, provider_event, payment_exception_resolution to service_role;

-- The office records a bank line (or cash) it cannot place yet.
create or replace function app.record_unmatched_payment(
  p_studio uuid, p_amount_minor bigint, p_method text, p_received_on date, p_reference text,
  p_note text default null, p_key text default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare id_ uuid; k text := nullif(btrim(p_key), '');
begin
  perform app.require_admin(p_studio);
  if k is not null then
    perform pg_advisory_xact_lock(hashtext('unmatched-key:' || p_studio::text || ':' || k));
    select id into id_ from unmatched_payment where studio_id = p_studio and idempotency_key = k;
    if id_ is not null then return id_; end if;
  end if;
  if p_method not in ('bank_transfer', 'cash') then
    raise exception 'INVALID: record a bank transfer or cash here — card money comes from the provider'
      using errcode = 'check_violation';
  end if;
  if coalesce(p_amount_minor, 0) <= 0 then
    raise exception 'INVALID: the amount must be more than zero' using errcode = 'check_violation';
  end if;
  if p_received_on is not null and p_received_on > current_date then
    raise exception 'INVALID: the money cannot arrive in the future' using errcode = 'check_violation';
  end if;
  insert into unmatched_payment (studio_id, source, amount_minor, received_on, reference, note, idempotency_key, created_by)
  values (p_studio, p_method, p_amount_minor, coalesce(p_received_on, current_date), nullif(btrim(p_reference), ''),
          nullif(btrim(p_note), ''), k, auth.uid())
  returning id into id_;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p_studio, auth.uid(), 'create', 'unmatched_payment', id_,
          app.gbp(p_amount_minor) || ' received, not yet matched' || coalesce(' (' || nullif(btrim(p_reference), '') || ')', ''));
  return id_;
end $$;

-- Match it: the money becomes the family's payment, against the invoice if
-- one is named (anything beyond what that invoice still wants goes on their
-- account and is applied to their oldest open invoices).
create or replace function app.match_unmatched_payment(p_id uuid, p_family uuid, p_invoice uuid default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare u unmatched_payment; fam family; owed bigint; pid uuid; first_ uuid; on_inv bigint;
begin
  select * into u from unmatched_payment where id = p_id for update;
  if u.id is null then raise exception 'NOT_FOUND: payment' using errcode = 'no_data_found'; end if;
  perform app.require_admin(u.studio_id);
  if u.status <> 'open' then
    raise exception 'INVALID: this payment has already been dealt with' using errcode = 'check_violation';
  end if;
  select * into fam from family where id = p_family and studio_id = u.studio_id and deleted_at is null;
  if fam.id is null then raise exception 'INVALID: choose a family at this school' using errcode = 'check_violation'; end if;
  if p_invoice is not null then
    select total_minor - paid_minor into owed from invoice
     where id = p_invoice and family_id = fam.id and deleted_at is null and status in ('issued', 'part_paid', 'refunded');
    if owed is null then
      raise exception 'INVALID: that invoice is not open for this family' using errcode = 'check_violation';
    end if;
  end if;

  if u.source = 'card' then
    insert into payment (studio_id, family_id, invoice_id, amount_minor, method, provider, provider_ref, succeeded_at, note, recorded_by)
    values (u.studio_id, fam.id, case when p_invoice is not null and u.amount_minor <= owed then p_invoice end,
            u.amount_minor, 'card', u.provider, u.provider_ref, now(), 'Matched by the office', auth.uid())
    returning id into pid;
    perform app.allocate_account_credit_internal(fam.id);
    perform app.recalc_family_balance(fam.id);
  else
    on_inv := case when p_invoice is null then 0 else least(u.amount_minor, owed) end;
    if on_inv > 0 then
      first_ := app.record_payment(fam.id, on_inv, u.source, p_invoice,
                                   concat_ws(' · ', u.reference, 'received ' || to_char(u.received_on, 'FMDD Mon YYYY')));
    end if;
    if u.amount_minor > on_inv then
      pid := app.record_payment(fam.id, u.amount_minor - on_inv, u.source, null,
                                concat_ws(' · ', u.reference, 'received ' || to_char(u.received_on, 'FMDD Mon YYYY')));
    end if;
    pid := coalesce(first_, pid);
  end if;

  update unmatched_payment set status = 'matched', payment_id = pid, family_id = fam.id,
         resolved_by = auth.uid(), resolved_at = now() where id = u.id;
  update provider_event set payment_id = pid where unmatched_id = u.id;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (u.studio_id, auth.uid(), 'match', 'unmatched_payment', u.id,
          app.gbp(u.amount_minor) || ' matched to ' || fam.name);
  return pid;
end $$;

-- ── 2. The provider's webhook entry point ──────────────────────────────────
-- p_payload is the event exactly as the provider sent it, after the webhook
-- has verified its signature. Idempotent on (provider, event id): a retried
-- event returns what the first one did. Returns
-- {duplicate, outcome, payment_id, unmatched_id}.
create or replace function app.record_provider_event(p_provider text, p_event_id text, p_type text, p_payload jsonb)
  returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare ev provider_event; o jsonb; inv invoice; sid uuid; pid uuid; uid_ uuid; outcome text := 'ignored';
        note_ text; ref text; amt bigint; raw_inv text; st text;
begin
  if coalesce(btrim(p_provider), '') = '' or coalesce(btrim(p_event_id), '') = '' or coalesce(btrim(p_type), '') = '' then
    raise exception 'INVALID: a provider event needs its provider, id and type' using errcode = 'check_violation';
  end if;
  perform pg_advisory_xact_lock(hashtext('provider-event:' || p_provider || ':' || p_event_id));
  select * into ev from provider_event where provider = p_provider and event_id = p_event_id;
  if ev.id is not null then
    return jsonb_build_object('duplicate', true, 'outcome', ev.outcome, 'payment_id', ev.payment_id, 'unmatched_id', ev.unmatched_id);
  end if;

  o := coalesce(p_payload->'data'->'object', '{}'::jsonb);
  raw_inv := o->'metadata'->>'invoice_id';
  if raw_inv ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    select * into inv from invoice where id = raw_inv::uuid and deleted_at is null;
  end if;
  sid := coalesce(inv.studio_id,
                  (select s.id from studio s where s.id::text = o->'metadata'->>'studio_id'));

  if p_type in ('checkout.session.completed', 'checkout.session.async_payment_succeeded', 'payment_intent.succeeded') then
    if p_type like 'checkout.%' then
      ref := o->>'payment_intent'; amt := (o->>'amount_total')::bigint;
      if o->>'payment_status' is distinct from 'paid' then ref := null; note_ := 'Not paid yet'; end if;
    else
      ref := o->>'id'; amt := coalesce((o->>'amount_received')::bigint, (o->>'amount')::bigint);
    end if;
    if ref is not null and coalesce(amt, 0) > 0 then
      if inv.id is not null then
        pid := app.apply_provider_event(p_provider, ref, inv.id, amt, 'succeeded');
        outcome := 'applied';
      elsif exists (select 1 from payment where provider = p_provider and provider_ref = ref and deleted_at is null) then
        select id into pid from payment where provider = p_provider and provider_ref = ref and deleted_at is null;
        outcome := 'applied'; note_ := 'Already recorded';
      elsif sid is not null then
        -- Money for an invoice we cannot find: the office matches it.
        insert into unmatched_payment (studio_id, source, amount_minor, received_on, reference, note, provider, provider_ref, event_id)
        values (sid, 'card', amt, current_date,
                coalesce(o->'customer_details'->>'name', o->>'description'),
                'Card payment naming no invoice we know' || coalesce(' (' || raw_inv || ')', ''), p_provider, ref, p_event_id)
        on conflict (provider, provider_ref) where provider_ref is not null do nothing
        returning id into uid_;
        if uid_ is null then select id into uid_ from unmatched_payment where provider = p_provider and provider_ref = ref; end if;
        outcome := 'unmatched';
      else
        outcome := 'unmatched'; note_ := 'No school or invoice named: for Swayvo support';
      end if;
    end if;

  elsif p_type in ('checkout.session.async_payment_failed', 'payment_intent.payment_failed') then
    ref := case when p_type like 'checkout.%' then o->>'payment_intent' else o->>'id' end;
    amt := coalesce((o->>'amount_total')::bigint, (o->>'amount')::bigint);
    if inv.id is not null and ref is not null then
      pid := app.apply_provider_event(p_provider, ref, inv.id, greatest(coalesce(amt, 1), 1), 'failed',
               coalesce(o->'last_payment_error'->>'code', case when p_type like 'checkout.%' then 'async_payment_failed' else 'payment_failed' end));
      outcome := 'applied';
    else
      note_ := 'Failed payment naming no invoice: nothing to record';
    end if;

  elsif p_type = 'charge.refunded' then
    ref := o->>'payment_intent';
    select id into pid from payment where provider = p_provider and provider_ref = ref and deleted_at is null;
    if pid is null and inv.id is not null then
      pid := app.apply_provider_event(p_provider, ref, inv.id, (o->>'amount')::bigint, 'succeeded');
    end if;
    if pid is not null then
      perform app.provider_refunded(pid, (o->>'amount_refunded')::bigint, o->'refunds'->'data'->0->>'id');
      outcome := 'applied';
    else
      note_ := 'Refund of a payment we have no record of';
    end if;

  elsif p_type in ('charge.refund.updated', 'refund.updated', 'refund.failed') then
    st := o->>'status';
    if st = 'failed' then
      ref := o->>'payment_intent';
      select id into pid from payment where provider = p_provider and provider_ref = ref and deleted_at is null;
      if pid is not null then
        perform app.provider_refund_failed(pid, (o->>'amount')::bigint, o->>'id', o->>'failure_reason');
        outcome := 'applied';
      else
        note_ := 'Failed refund of a payment we have no record of';
      end if;
    else
      note_ := 'Refund ' || coalesce(st, 'updated');
    end if;

  elsif p_type in ('charge.dispute.created', 'charge.dispute.updated', 'charge.dispute.closed') then
    ref := o->>'payment_intent';
    select id into pid from payment where provider = p_provider and provider_ref = ref and deleted_at is null;
    st := case when p_type = 'charge.dispute.closed' then
                 case when o->>'status' = 'won' then 'won' when o->>'status' = 'lost' then 'lost' end
               else 'open' end;
    if pid is not null and st is not null then
      perform app.provider_dispute(pid, st, (o->>'amount')::bigint, o->>'reason');
      outcome := 'applied';
    else
      note_ := case when pid is null then 'Dispute on a payment we have no record of' else 'Dispute closed: ' || coalesce(o->>'status', '?') end;
    end if;
  end if;

  if pid is not null then select studio_id into sid from payment where id = pid; end if;
  insert into provider_event (provider, event_id, type, studio_id, payload, outcome, payment_id, unmatched_id, note)
  values (p_provider, p_event_id, p_type, sid, p_payload, outcome, pid, uid_, note_);
  return jsonb_build_object('duplicate', false, 'outcome', outcome, 'payment_id', pid, 'unmatched_id', uid_);
end $$;
revoke all on function app.record_provider_event(text, text, text, jsonb) from public, authenticated, anon;
grant execute on function app.record_provider_event(text, text, text, jsonb) to service_role;

-- ── 4. The queue ───────────────────────────────────────────────────────────
-- One row per thing the office must sort out. `key` identifies it for
-- app.resolve_payment_exception; `action` is what resolves it:
--   open_invoice — chase or settle the invoice (it clears when paid)
--   respond      — answer the dispute with the card provider, then resolve
--   refund       — hand the money back another way, then resolve
--   match        — match the money to a family (app.match_unmatched_payment)
--   credit       — refund the credit or keep it for their next invoice
-- Owners and administrators only; an administrator limited to some
-- locations sees their own families' rows and no unplaced money.
create or replace function app.payment_exceptions(p_studio uuid)
  returns table (key text, kind text, family_id uuid, family_name text, invoice_id uuid, invoice_number text,
                 payment_id uuid, unmatched_id uuid, source text, amount_minor bigint, happened_at timestamptz,
                 headline text, detail text, action text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare full_ boolean; scoped boolean;
begin
  full_ := app.is_admin(p_studio);
  scoped := not full_ and app.is_scoped_admin(p_studio);
  if not full_ and not scoped then return; end if;
  return query
  with x as (
    -- A card that was declined, while its invoice is still owed.
    select 'failed:' || p.id::text as key, 'failed_card'::text as kind, p.family_id, i.id as invoice_id, i.number as invoice_number,
           p.id as payment_id, null::uuid as unmatched_id, p.method as source, p.amount_minor, p.created_at as happened_at,
           'Card payment declined'::text as headline,
           i.number || ' · ' || replace(coalesce(p.failure_code, 'declined'), '_', ' ') as detail, 'open_invoice'::text as action
      from payment p join invoice i on i.id = p.invoice_id
     where p.studio_id = p_studio and p.deleted_at is null and p.failure_code is not null and p.succeeded_at is null
       and i.deleted_at is null and i.status in ('issued', 'part_paid', 'refunded') and i.total_minor > i.paid_minor
    union all
    select 'dispute:' || p.id::text, 'disputed', p.family_id, i.id, i.number, p.id, null, p.method, p.disputed_minor, p.disputed_at,
           'Card payment disputed',
           concat_ws(' · ', i.number, nullif(replace(coalesce(p.dispute_reason, ''), '_', ' '), ''), 'Respond with the card provider before its deadline'),
           'respond'
      from payment p left join invoice i on i.id = p.invoice_id
     where p.studio_id = p_studio and p.deleted_at is null and p.dispute_status = 'open'
    union all
    select 'chargeback:' || p.id::text, 'charged_back', p.family_id, i.id, i.number, p.id, null, p.method, p.charged_back_minor, p.disputed_at,
           'Charged back to the card holder',
           concat_ws(' · ', i.number, 'The money has gone back; the invoice is owed again'),
           'open_invoice'
      from payment p left join invoice i on i.id = p.invoice_id
     where p.studio_id = p_studio and p.deleted_at is null and p.dispute_status = 'lost'
    union all
    select 'refund_failed:' || r.id::text, 'refund_failed', r.family_id, i.id, i.number, p.id, null, p.method, r.amount_minor, r.failed_at,
           'Refund failed',
           concat_ws(' · ', i.number, nullif(replace(coalesce(r.failure_reason, ''), '_', ' '), ''),
                     'The family has not had the money back; it is held as credit until you refund it another way'),
           'refund'
      from refund r join payment p on p.id = r.payment_id left join invoice i on i.id = p.invoice_id
     where r.studio_id = p_studio and r.status = 'failed'
    union all
    select 'unmatched:' || u.id::text, 'unmatched', null::uuid, null::uuid, null::text, null::uuid, u.id, u.source, u.amount_minor,
           u.received_on::timestamptz,
           case u.source when 'card' then 'Card payment matched no invoice' when 'cash' then 'Cash not matched to a family'
                         else 'Bank transfer not matched to a family' end,
           concat_ws(' · ', coalesce('Reference ' || u.reference, 'No reference'), u.note),
           'match'
      from unmatched_payment u
     where u.studio_id = p_studio and u.status = 'open' and full_
    union all
    -- Real money (not goodwill or absence credit) left over once every open
    -- invoice is paid: an overpayment, or a payment that named no invoice.
    select 'credit:' || f.id::text || ':' || (-f.balance_minor)::text, 'held_credit', f.id, null, null, null, null, null,
           -f.balance_minor,
           (select max(p.succeeded_at) from payment p where p.family_id = f.id and p.deleted_at is null and p.succeeded_at is not null
               and p.method in ('card', 'direct_debit', 'bank_transfer', 'cash')),
           'Overpaid: money held as credit',
           'More was paid than they owe. Refund it, or keep it for their next invoice', 'credit'
      from family f
     where f.studio_id = p_studio and f.deleted_at is null and f.balance_minor < 0
       and (exists (select 1 from payment p where p.family_id = f.id and p.deleted_at is null and p.succeeded_at is not null
                      and p.invoice_id is null and p.method in ('card', 'direct_debit', 'bank_transfer', 'cash')
                      and p.amount_minor > p.refunded_minor)
            or exists (select 1 from invoice i where i.family_id = f.id and i.deleted_at is null and i.status <> 'draft'
                         and i.paid_minor > case when i.status = 'void' then 0 else i.total_minor end))
  )
  select x.key, x.kind, x.family_id, f.name, x.invoice_id, x.invoice_number, x.payment_id, x.unmatched_id, x.source,
         x.amount_minor::bigint, x.happened_at, x.headline, x.detail, x.action
    from x left join family f on f.id = x.family_id
   where not exists (select 1 from payment_exception_resolution r where r.studio_id = p_studio and r.key = x.key)
     and (full_ or x.family_id in (select app.admin_scope_family_ids()))
   order by x.happened_at desc nulls last, x.key;
end $$;

-- Close one with a note: what was done about it. Unplaced money closed this
-- way is dismissed (sent back, not ours).
create or replace function app.resolve_payment_exception(p_studio uuid, p_key text, p_note text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare e record;
begin
  if not (app.is_admin(p_studio) or app.is_scoped_admin(p_studio)) then
    raise exception 'FORBIDDEN: only the studio office may resolve payment exceptions' using errcode = 'insufficient_privilege';
  end if;
  if coalesce(btrim(p_note), '') = '' then
    raise exception 'INVALID: say what was done about it' using errcode = 'check_violation';
  end if;
  select * into e from app.payment_exceptions(p_studio) x where x.key = p_key;
  if e.key is null then
    raise exception 'NOT_FOUND: that exception is not open' using errcode = 'no_data_found';
  end if;
  if e.kind = 'unmatched' then
    update unmatched_payment set status = 'dismissed', resolved_note = btrim(p_note), resolved_by = auth.uid(), resolved_at = now()
     where id = e.unmatched_id;
  end if;
  insert into payment_exception_resolution (studio_id, key, kind, note, resolved_by)
  values (p_studio, p_key, e.kind, btrim(p_note), auth.uid());
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p_studio, auth.uid(), 'resolve', 'payment_exception', coalesce(e.payment_id, e.unmatched_id, e.family_id),
          e.headline || ' (' || app.gbp(e.amount_minor) || coalesce(', ' || e.family_name, '') || '): ' || btrim(p_note));
end $$;

revoke all on function app.record_unmatched_payment(uuid, bigint, text, date, text, text, text),
  app.match_unmatched_payment(uuid, uuid, uuid), app.payment_exceptions(uuid),
  app.resolve_payment_exception(uuid, text, text) from public;
grant execute on function app.record_unmatched_payment(uuid, bigint, text, date, text, text, text),
  app.match_unmatched_payment(uuid, uuid, uuid), app.payment_exceptions(uuid),
  app.resolve_payment_exception(uuid, text, text) to authenticated;

-- Bring every balance into line with the new credit rule.
do $$ declare r record; begin
  for r in select id from family loop perform app.recalc_family_balance(r.id); end loop;
end $$;


commit;
