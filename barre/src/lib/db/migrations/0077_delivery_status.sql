-- ============================================================================
-- 0077 · Did it arrive? Delivery status, receipts and problems (SW-004, SW-017)
-- ----------------------------------------------------------------------------
-- The outbox (0018, 0034, 0035) already queued, retried and recorded 'sent'
-- or 'failed'. What was missing:
--   · what happened after the provider took it: delivered, or bounced
--   · which message or notice each email, text and phone alert belongs to
--   · a list of problems for the office, with a reason and a way to fix it:
--     correct the address and resend, resend as it is, or record that the
--     family was phoned instead
--   · one function a provider's delivery webhook calls (stubbed in this
--     build; the function is real and idempotent, so a repeated webhook
--     changes nothing)
-- Also: links in notifications that pointed at a whole screen now open the
-- record they are about.
-- ============================================================================

alter table outbound_message drop constraint if exists outbound_message_status_check;
alter table outbound_message add constraint outbound_message_status_check
  check (status in ('queued', 'sent', 'delivered', 'failed', 'bounced', 'cancelled'));
alter table outbound_message add column communication_id uuid references communication(id) on delete set null;
alter table outbound_message add column delivered_at timestamptz;
alter table outbound_message add column failed_at timestamptz;
alter table outbound_message add column resolved_at timestamptz;
alter table outbound_message add column resolved_by uuid references user_account(id) on delete set null;
alter table outbound_message add column resolution text check (resolution in ('resent', 'corrected', 'phoned', 'dismissed'));
alter table outbound_message add column resolution_note text;
alter table outbound_message add column retry_of uuid references outbound_message(id) on delete set null;
create index outbound_comm on outbound_message (communication_id) where communication_id is not null;
create index outbound_ref on outbound_message (provider_ref) where provider_ref is not null;
create index outbound_problems on outbound_message (studio_id, created_at desc)
  where status in ('failed', 'bounced') and resolved_at is null;

-- Each copy knows the message it came from, through its notification.
create or replace function app.outbound_link() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.communication_id is null and new.notification_id is not null then
    select communication_id into new.communication_id from notification where id = new.notification_id;
  end if;
  return new;
end $$;
create trigger outbound_link before insert on outbound_message for each row execute function app.outbound_link();

-- As 0034, recording when it failed.
create or replace function app.outbound_result(p_id uuid, p_ok boolean, p_ref text default null, p_error text default null) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare m outbound_message;
begin
  select * into m from outbound_message where id = p_id;
  if p_ok then
    update outbound_message set status = 'sent', sent_at = now(), provider_ref = p_ref, error = null, claimed_until = null where id = p_id;
  elsif m.attempts >= 5 then
    update outbound_message set status = 'failed', failed_at = now(), error = p_error, claimed_until = null where id = p_id;
  else
    update outbound_message set error = p_error, claimed_until = null,
           not_before = now() + make_interval(mins => m.attempts * m.attempts) where id = p_id;
  end if;
end $$;

-- A permanent refusal (an address that does not exist) is a bounce, and is
-- not retried.
create or replace function app.outbound_result(p_id uuid, p_ok boolean, p_ref text, p_error text, p_permanent boolean) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if p_ok or not coalesce(p_permanent, false) then
    perform app.outbound_result(p_id, p_ok, p_ref, p_error);
  else
    update outbound_message set status = 'bounced', failed_at = now(), error = p_error, claimed_until = null where id = p_id;
  end if;
end $$;

-- ── Delivery receipts from a provider ──────────────────────────────────────
-- Postmark, Resend and Twilio each call a webhook when a message is
-- delivered or bounces. The webhook (not built: providers are off) verifies
-- the provider's signature and calls app.delivery_receipt. Each receipt is
-- kept once; a repeat is ignored, so retries by the provider are harmless.
create table delivery_receipt (
  id           uuid primary key default gen_random_uuid(),
  provider_ref text not null,
  event        text not null check (event in ('delivered', 'bounced', 'failed', 'complained')),
  reason       text,
  outbound_id  uuid references outbound_message(id) on delete cascade,
  received_at  timestamptz not null default now(),
  unique (provider_ref, event)
);
alter table delivery_receipt enable row level security;
alter table delivery_receipt force row level security;
grant all on delivery_receipt to service_role;

create or replace function app.delivery_receipt(p_provider_ref text, p_event text, p_reason text default null) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare m outbound_message;
begin
  if p_event not in ('delivered', 'bounced', 'failed', 'complained') then
    raise exception 'INVALID: unknown delivery event %', p_event using errcode = 'check_violation';
  end if;
  select * into m from outbound_message where provider_ref = p_provider_ref order by created_at desc limit 1;
  if m.id is null then return null; end if;
  insert into delivery_receipt (provider_ref, event, reason, outbound_id)
  values (p_provider_ref, p_event, left(p_reason, 300), m.id)
  on conflict (provider_ref, event) do nothing;
  if not found then return m.status; end if;           -- seen before: nothing changes
  if p_event = 'delivered' and m.status = 'sent' then
    update outbound_message set status = 'delivered', delivered_at = now() where id = m.id returning * into m;
  elsif p_event <> 'delivered' and m.status in ('sent', 'delivered') then
    update outbound_message set status = case when p_event = 'failed' then 'failed' else 'bounced' end,
           failed_at = now(), error = coalesce(left(p_reason, 300), p_event) where id = m.id returning * into m;
  end if;
  return m.status;
end $$;

-- ── What the office sees ───────────────────────────────────────────────────
create or replace function app.delivery_reason(p_channel text, p_status text, p_error text) returns text
  language sql immutable as $$
  select case
    when p_status = 'bounced' and p_channel = 'email' then 'The email bounced: the address may be wrong'
    when p_status = 'bounced' and p_channel = 'sms' then 'The text was refused: the number may be wrong'
    when p_status = 'bounced' then 'The phone no longer accepts alerts'
    when p_status = 'failed' then 'Not delivered after five tries'
    else null end
  || coalesce(' (' || nullif(left(btrim(p_error), 140), '') || ')', '')
$$;

-- Each copy of one message or notice: who, how, and what happened. In-app
-- copies are listed too, as delivered (or read).
create or replace function app.message_delivery(p_comm uuid)
  returns table (id uuid, recipient text, family_name text, channel text, address text, status text,
                 reason text, at timestamptz, resolved boolean)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare c communication;
begin
  select * into c from communication where communication.id = p_comm and deleted_at is null;
  if c.id is null or not coalesce(app.is_admin(c.studio_id) or c.sent_by = auth.uid(), false) then
    raise exception 'FORBIDDEN: only the sender or the office can see how this was delivered' using errcode = 'insufficient_privilege';
  end if;
  return query
  select o.id, coalesce(o.to_name, u.full_name), f.name, o.channel::text, o.to_address, o.status,
         app.delivery_reason(o.channel::text, o.status, o.error),
         coalesce(o.failed_at, o.delivered_at, o.sent_at, o.created_at), o.resolved_at is not null
    from outbound_message o
    left join user_account u on u.id = o.user_id
    left join lateral (select fa.name from guardian g join family fa on fa.id = g.family_id
                        where g.user_id = o.user_id and g.studio_id = o.studio_id and g.deleted_at is null limit 1) f on true
   where o.communication_id = c.id and o.studio_id = c.studio_id
  union all
  select n.id, u.full_name, f.name, 'in_app', null::text, case when n.read_at is not null then 'read' else 'delivered' end,
         null::text, coalesce(n.read_at, n.created_at), false
    from notification n
    join user_account u on u.id = n.user_id
    left join lateral (select fa.name from guardian g join family fa on fa.id = g.family_id
                        where g.user_id = n.user_id and g.studio_id = n.studio_id and g.deleted_at is null limit 1) f on true
   where n.communication_id = c.id and n.studio_id = c.studio_id
   order by 3 nulls last, 2, 4;
end $$;

-- A per-message summary for lists: how many copies went out and how many
-- need the office.
create or replace function app.message_delivery_summary(p_ids uuid[])
  returns table (communication_id uuid, sent int, delivered int, problems int, waiting int)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select o.communication_id,
         count(*) filter (where o.status in ('sent', 'delivered'))::int,
         count(*) filter (where o.status = 'delivered')::int,
         count(*) filter (where o.status in ('failed', 'bounced') and o.resolved_at is null and o.channel <> 'push')::int,
         count(*) filter (where o.status = 'queued')::int
    from outbound_message o
    join communication c on c.id = o.communication_id
   where o.communication_id = any(p_ids)
     and (c.studio_id in (select app.admin_studio_ids()) or c.sent_by = auth.uid())
   group by o.communication_id
$$;

-- Emails and texts that did not arrive, still to be dealt with. Phone alerts
-- to a device that has gone are not a problem to chase: the device is
-- forgotten (0035) and email still goes.
create or replace function app.delivery_problems(p_days int default 7)
  returns table (id uuid, channel text, status text, to_name text, to_address text, subject text, reason text,
                 failed_at timestamptz, communication_id uuid, family_id uuid, family_name text, phone text,
                 enquiry_id uuid, user_id uuid)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select o.id, o.channel::text, o.status, o.to_name, o.to_address, o.subject,
         app.delivery_reason(o.channel::text, o.status, o.error),
         coalesce(o.failed_at, o.created_at), o.communication_id, g.family_id, f.name,
         coalesce(case when o.user_id is not null then app.delivery_phone(o.user_id, o.studio_id) end,
                  g.phone, e.contact_phone),
         o.enquiry_id, o.user_id
    from outbound_message o
    left join lateral (select gd.family_id, gd.phone from guardian gd
                        where gd.studio_id = o.studio_id and gd.deleted_at is null
                          and (gd.user_id = o.user_id or (o.user_id is null and lower(gd.email) = lower(o.to_address)))
                        order by gd.is_primary desc limit 1) g on true
    left join family f on f.id = g.family_id
    left join enquiry e on e.id = o.enquiry_id
   where o.studio_id in (select app.admin_studio_ids())
     and o.status in ('failed', 'bounced') and o.resolved_at is null and o.channel <> 'push'
     and coalesce(o.failed_at, o.created_at) > now() - make_interval(days => greatest(coalesce(p_days, 7), 1))
   order by coalesce(o.failed_at, o.created_at) desc
$$;

-- Correct the address (optional) and send it again. A corrected address is
-- written to the school's own contact record for that person (guardian,
-- staff member or enquiry), never their sign-in.
create or replace function app.resend_delivery(p_id uuid, p_address text default null) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare m outbound_message; addr text; corrected boolean; nid uuid; n int := 0;
begin
  select * into m from outbound_message where id = p_id;
  if m.id is null or not app.is_admin(m.studio_id) then
    raise exception 'FORBIDDEN: only the office can resend' using errcode = 'insufficient_privilege';
  end if;
  if m.status not in ('failed', 'bounced') or m.resolved_at is not null then
    raise exception 'INVALID: only a message that did not arrive can be sent again' using errcode = 'check_violation';
  end if;
  if m.channel not in ('email', 'sms') then
    raise exception 'INVALID: phone alerts cannot be resent; the email copy still goes' using errcode = 'check_violation';
  end if;
  addr := coalesce(nullif(btrim(p_address), ''), m.to_address);
  if m.channel = 'email' and addr !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'INVALID: that does not look like an email address' using errcode = 'check_violation';
  end if;
  if m.channel = 'sms' and addr !~ '^\+?[0-9][0-9 ()-]{6,}$' then
    raise exception 'INVALID: that does not look like a phone number' using errcode = 'check_violation';
  end if;
  corrected := lower(addr) <> lower(m.to_address);
  if corrected then
    if m.user_id is not null then
      if m.channel = 'email' then
        update guardian set email = addr, updated_at = now() where user_id = m.user_id and studio_id = m.studio_id and deleted_at is null;
      else
        update guardian set phone = addr, updated_at = now() where user_id = m.user_id and studio_id = m.studio_id and deleted_at is null;
      end if;
      get diagnostics n = row_count;
      if n = 0 then
        if m.channel = 'email' then
          update staff_member set email = addr, updated_at = now() where user_id = m.user_id and studio_id = m.studio_id and deleted_at is null;
        else
          update staff_member set phone = addr, updated_at = now() where user_id = m.user_id and studio_id = m.studio_id and deleted_at is null;
        end if;
      end if;
    else
      if m.channel = 'email' then
        update guardian set email = addr, updated_at = now()
         where studio_id = m.studio_id and user_id is null and deleted_at is null and lower(email) = lower(m.to_address);
        update enquiry set contact_email = addr, updated_at = now() where id = m.enquiry_id and studio_id = m.studio_id;
      else
        update guardian set phone = addr, updated_at = now()
         where studio_id = m.studio_id and user_id is null and deleted_at is null and phone = m.to_address;
        update enquiry set contact_phone = addr, updated_at = now() where id = m.enquiry_id and studio_id = m.studio_id;
      end if;
    end if;
  end if;
  insert into outbound_message (studio_id, channel, to_name, to_address, subject, body, user_id, notification_id,
                                enquiry_id, communication_id, retry_of)
  values (m.studio_id, m.channel, m.to_name, addr, m.subject, m.body, m.user_id, m.notification_id,
          m.enquiry_id, m.communication_id, m.id)
  returning id into nid;
  update outbound_message set resolved_at = now(), resolved_by = auth.uid(),
         resolution = case when corrected then 'corrected' else 'resent' end where id = m.id;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (m.studio_id, auth.uid(), case when corrected then 'correct_resend' else 'resend' end, 'outbound_message', m.id,
          case when corrected then 'Resent to a corrected ' || case when m.channel = 'email' then 'email address' else 'phone number' end
               else 'Resent' end || coalesce(': ' || m.subject, ''));
  return nid;
end $$;

-- Dealt with another way: the office rang them, or it no longer matters.
create or replace function app.resolve_delivery(p_id uuid, p_how text, p_note text default null) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare m outbound_message;
begin
  select * into m from outbound_message where id = p_id;
  if m.id is null or not app.is_admin(m.studio_id) then
    raise exception 'FORBIDDEN: only the office can do this' using errcode = 'insufficient_privilege';
  end if;
  if p_how not in ('phoned', 'dismissed') then
    raise exception 'INVALID: say how it was dealt with' using errcode = 'check_violation';
  end if;
  if m.resolved_at is not null then return; end if;
  update outbound_message set resolved_at = now(), resolved_by = auth.uid(), resolution = p_how,
         resolution_note = nullif(left(btrim(p_note), 300), '') where id = m.id;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (m.studio_id, auth.uid(), p_how, 'outbound_message', m.id,
          case when p_how = 'phoned' then 'Contacted by phone instead' else 'Delivery problem dismissed' end || coalesce(': ' || m.subject, ''));
end $$;

-- ── Links that open the record (SW-017) ────────────────────────────────────
-- As 0017: an enquiry or trial opens that enquiry; a teacher's trial or new
-- student opens the class.
create or replace function app.on_enquiry_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  perform app.notify_admins(new.studio_id, 'new_enquiry',
    'New enquiry' || coalesce(' for ' || new.child_name, ''),
    'From ' || new.contact_name || coalesce(' · via ' || new.source, ''), '/enrolment?enquiry=' || new.id);
  return null;
end $$;

create or replace function app.on_trial_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cname text; child text; teacher uuid;
begin
  select c.name, sm.user_id into cname, teacher
    from class c left join staff_member sm on sm.id = c.teacher_id where c.id = new.class_id;
  select first_name into child from student where id = new.student_id;
  perform app.notify_admins(new.studio_id, 'new_trial', 'Trial booked: ' || cname,
    coalesce(child, 'A new child') || ' is coming to try a class.',
    '/enrolment' || coalesce('?enquiry=' || new.enquiry_id, ''));
  perform app.notify_user(new.studio_id, teacher, 'new_trial', 'Trial in ' || cname,
    coalesce(child, 'A new child') || ' is joining for a trial.',
    coalesce('/teach/register/?session=' || new.session_id, '/class?id=' || new.class_id));
  return null;
end $$;

-- As 0066.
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
    child || ' joins your class.', '/class?id=' || new.class_id);
  return null;
end $$;

revoke all on function app.outbound_result(uuid, boolean, text, text, boolean), app.delivery_receipt(text, text, text)
  from public, authenticated, anon;
grant execute on function app.outbound_result(uuid, boolean, text, text, boolean), app.delivery_receipt(text, text, text) to service_role;
revoke all on function app.message_delivery(uuid), app.message_delivery_summary(uuid[]), app.delivery_problems(int),
  app.resend_delivery(uuid, text), app.resolve_delivery(uuid, text, text) from public;
grant execute on function app.message_delivery(uuid), app.message_delivery_summary(uuid[]), app.delivery_problems(int),
  app.resend_delivery(uuid, text), app.resolve_delivery(uuid, text, text) to authenticated;

-- ============================================================================
-- School isolation fixes (SW-001, SW-002), found by tests/tenant-isolation.
-- ============================================================================

-- The schools a parent or a student with their own login belongs to.
create or replace function app.family_studio_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select g.studio_id from guardian g where g.user_id = auth.uid() and g.deleted_at is null and app.in_scope(g.studio_id)
  union
  select s.studio_id from student s where s.id = app.student_self_id()
$$;
grant execute on function app.family_studio_ids() to authenticated;

-- 1. A student with a login saw studio-wide news from every school.
drop policy comm_student_read on communication;
create policy comm_student_read on communication for select
  using (deleted_at is null and app.student_self_id() is not null
    and studio_id in (select app.family_studio_ids()) and (
    kind = 'studio_announcement'
    or (kind = 'class_broadcast' and class_id in (
          select e.class_id from enrolment e
           where e.student_id = app.student_self_id()
             and e.status = 'active' and e.deleted_at is null))));

-- 2. Any parent or student saw every school's published school-wide events.
drop policy event_family_read on studio_event;
create policy event_family_read on studio_event for select
  using (deleted_at is null and status = 'published' and (
    (student_id is null and studio_id in (select app.family_studio_ids()))
    or student_id = app.student_self_id()
    or student_id in (select app.guardian_student_ids())));

-- 3. Resources with no assignment, and those assigned to a whole school,
--    were offered for any student id — or none — so anyone, signed in or not,
--    could read every school's general resources. Now only for a student the
--    caller may see, and only that student's school.
create or replace function app.resource_ids_for_student(p_student uuid) returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with me as (
    select s.id, s.studio_id from student s
     where s.id = p_student and s.deleted_at is null
       and (s.id = app.student_self_id() or s.id in (select app.guardian_student_ids())
            or s.studio_id in (select app.staff_studio_ids()))
  )
  select x.id from (
    select r.id from resource r, me
     where r.studio_id = me.studio_id and r.deleted_at is null and not r.shows_children
       and not exists (select 1 from resource_assignment a
                        where a.resource_id = r.id and a.deleted_at is null)
    union
    select a.resource_id from resource_assignment a, me
     where a.deleted_at is null and (
       a.scope = 'studio'
       or (a.scope = 'student' and a.student_id = me.id)
       or (a.scope = 'class' and a.class_id in (
             select e.class_id from enrolment e
              where e.student_id = me.id and e.status = 'active' and e.deleted_at is null))
       or (a.scope = 'level' and a.level_id in (
             select c.level_id from enrolment e join class c on c.id = e.class_id
              where e.student_id = me.id and e.status = 'active' and e.deleted_at is null)))
  ) x
  join resource r on r.id = x.id and r.deleted_at is null
  join me on me.studio_id = r.studio_id
  where not r.shows_children
     or (app.resource_family_visible(r.id)
         and exists (select 1 from resource_assignment a
                      where a.resource_id = r.id and a.deleted_at is null and a.scope <> 'studio'
                        and (a.scope <> 'student' or a.student_id = me.id)
                        and (a.scope <> 'class' or a.class_id in (
                              select e.class_id from enrolment e
                               where e.student_id = me.id and e.status = 'active' and e.deleted_at is null))
                        and (a.scope <> 'level' or a.level_id in (
                              select c.level_id from enrolment e join class c on c.id = e.class_id
                               where e.student_id = me.id and e.status = 'active' and e.deleted_at is null))))
$$;

-- 4. Logging practice: with no student login, the check came out null and
--    so passed: anyone signed in could log practice against any child of
--    any school.
create or replace function app.log_practice(p_student uuid, p_minutes int, p_what text default null, p_on date default current_date) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; pid uuid;
begin
  select * into s from student where id = p_student and deleted_at is null;
  if s.id is null or not coalesce(s.id = app.student_self_id() or s.id in (select app.guardian_student_ids()), false) then
    raise exception 'FORBIDDEN: log practice for yourself or your own child' using errcode = 'insufficient_privilege';
  end if;
  insert into practice_log (studio_id, student_id, practised_on, minutes, what, logged_by)
  values (s.studio_id, s.id, coalesce(p_on, current_date), p_minutes, nullif(btrim(p_what), ''), auth.uid()) returning id into pid;
  return pid;
end $$;

-- 5. A family's credit on account could be read for any family id, by
--    anyone. Run as the caller instead, so payments row security applies:
--    the office sees its families, a parent their own. Functions that use it
--    internally run as the owner, so they see the same as before.
alter function app.family_available_credit(uuid) security invoker;

-- 6. Making a class's sessions: anyone could ask for any class. Now run as
--    the caller: only the office can read the class and write its sessions.
alter function app.generate_class_sessions(uuid) security invoker;

-- 7. Default feedback chips could be added to any school by anyone. Only
--    the trigger on a new school (0049) needs it, and that runs as the owner.
revoke all on function app.ensure_young_chips(uuid) from public, anon, authenticated;

-- 8. "Invoice due" reminders: a caller with no user (anyone not signed in)
--    was treated as the scheduler and ran them for every school. Only the
--    scheduler's own role counts as the scheduler now.
do $$
declare src text;
begin
  select pg_get_functiondef('app.notify_invoices_due(uuid)'::regprocedure) into src;
  if position('(auth.uid() is null or app.is_admin(i.studio_id)' in src) = 0 then
    raise exception 'notify_invoices_due changed; update 0077';
  end if;
  execute replace(src, '(auth.uid() is null or app.is_admin(i.studio_id)',
                  '((auth.uid() is null and current_setting(''role'', true) is distinct from ''authenticated'') or app.is_admin(i.studio_id)');
end $$;
revoke all on function app.notify_invoices_due(uuid) from public, anon;
grant execute on function app.notify_invoices_due(uuid) to authenticated, service_role;

-- 9a. What a family owes, whether they are within their account limit, and
--    the class proposed for a child next term could be asked about any
--    family or child. Only other database functions use them.
revoke all on function app.family_owed(uuid), app.on_account_ok(uuid, bigint), app.propose_next_class(uuid, uuid, uuid)
  from public, anon, authenticated;

-- 9. "Only the sender or the office": for someone not signed in, the
--    sender test came out null, and `not (false or null)` is null, which an
--    IF treats as passing. So anyone could see who had read any message,
--    and send reminders on it. The same shape is closed in the event consent
--    list and media consent requests (a same-school teacher could pass when
--    no teacher or author was recorded).
create function app.patch_function(p_fn regprocedure, p_old text, p_new text) returns void
  language plpgsql as $$
declare src text := pg_get_functiondef(p_fn);
begin
  if position(p_old in src) = 0 then raise exception 'patch_function: % no longer contains the text to change', p_fn; end if;
  execute replace(src, p_old, p_new);
end $$;
select app.patch_function('app.message_reach(uuid)'::regprocedure,
  'not (app.is_admin(c.studio_id) or c.sent_by = auth.uid())', 'not coalesce(app.is_admin(c.studio_id) or c.sent_by = auth.uid(), false)');
select app.patch_function('app.remind_unread(uuid)'::regprocedure,
  'not (app.is_admin(c.studio_id) or c.sent_by = auth.uid())', 'not coalesce(app.is_admin(c.studio_id) or c.sent_by = auth.uid(), false)');
select app.patch_function('app.event_consent_snapshot(uuid, timestamptz)'::regprocedure,
  '(ev.teacher_user = auth.uid() and app.is_staff(ev.studio_id))', 'coalesce(ev.teacher_user = auth.uid() and app.is_staff(ev.studio_id), false)');
select app.patch_function('app.request_media_consent(uuid)'::regprocedure,
  'r.created_by = auth.uid()', 'coalesce(r.created_by = auth.uid(), false)');
drop function app.patch_function(regprocedure, text, text);

select app.speed_up_policies();
