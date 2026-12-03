-- ============================================================================
-- 0076 · How urgent a notice is, and what may leave the app (SW-004, SW-017)
-- ----------------------------------------------------------------------------
-- What already existed: notifications (0017), per-category preferences with
-- class changes and safety locked on (0028), email copies and quiet hours
-- (0034), phone notifications (0035) and the daily digest (0041). "Urgent"
-- was guessed from a title starting "Cancelled" or "Urgent".
--
-- This makes priority a fact on every notification:
--
--   urgent   a class cancelled or moved today or tomorrow, a safeguarding
--            notice, or a message the office marks urgent. Goes straight
--            away on every channel the person allows, through quiet hours
--            and past the daily digest. Texts too, for people who asked.
--   normal   follows the person's preferences, quiet hours and digest.
--   low      "for the summary": in the app, and in the next daily summary
--            email, never an email or phone alert of its own.
--
-- The office chooses the priority of a message or notice; everything else
-- takes a priority from its kind. Families' preferences are respected,
-- except that class changes and safety cannot be switched off (0028).
--
-- Sensitive notices (medical, safeguarding, consent, contact details,
-- absences, money, or a message the office marks private) never carry their
-- detail outside the app: the email, text or phone alert says only that
-- there is something new, and links to it.
--
-- Class notices and studio-wide news sent straight away now reach families'
-- notifications as well (before, only scheduled ones did, on release).
-- ============================================================================

-- ── Where links in emails and texts point ──────────────────────────────────
-- A table, not a session setting: anyone can set a session setting, and a
-- link in someone else's email must not be steerable by the sender.
create table app.setting (key text primary key, value text not null);
revoke all on app.setting from public;
insert into app.setting values ('public_url', 'https://swayvo.app');

create or replace function app.app_url() returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select rtrim(coalesce((select value from app.setting where key = 'public_url'), 'https://swayvo.app'), '/')
$$;

-- ── Priority and sensitivity, by kind ──────────────────────────────────────
create or replace function app.kind_priority(p_kind text) returns text
  language sql immutable as $$
  select case
    when p_kind in ('safeguarding') then 'urgent'
    when p_kind in ('milestone', 'payment_received', 'new_enrolment', 'retention_applied') then 'low'
    else 'normal' end
$$;

create or replace function app.kind_sensitive(p_kind text) returns boolean
  language sql immutable as $$
  select p_kind in ('medical_updated', 'safeguarding', 'consent', 'consent_request', 'contact_updated',
                    'absence_reported', 'payment_failed', 'invoice_issued', 'payment_received',
                    'exam_fee_unpaid', 'request')
$$;

alter table communication add column priority text not null default 'normal'
  check (priority in ('urgent', 'normal', 'low'));
alter table communication add column sensitive boolean not null default false;
-- A notice about one class session (cancelled, moved, covered).
alter table communication add column session_id uuid references class_session(id) on delete set null;

alter table notification add column priority text check (priority in ('urgent', 'normal', 'low'));
alter table notification add column sensitive boolean;
alter table notification add column communication_id uuid references communication(id) on delete set null;
update notification set priority = app.kind_priority(kind), sensitive = app.kind_sensitive(kind);
alter table notification alter column priority set not null;
alter table notification alter column sensitive set not null;
create index notification_comm on notification (communication_id) where communication_id is not null;

-- Rows written directly (a few older paths insert notifications themselves)
-- take their kind's priority and sensitivity. A kind that is sensitive is
-- always treated as sensitive.
create or replace function app.notification_defaults() returns trigger
  language plpgsql as $$
begin
  new.priority := coalesce(new.priority, app.kind_priority(new.kind));
  new.sensitive := coalesce(new.sensitive, false) or app.kind_sensitive(new.kind);
  return new;
end $$;
create trigger notification_defaults before insert on notification
  for each row execute function app.notification_defaults();

-- Only the office sets a message's priority or marks it private. Anyone else
-- (a family, a teacher's class notice) sends at normal priority.
create or replace function app.communication_priority_guard() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if auth.uid() is not null and current_setting('role', true) is distinct from 'service_role'
     and not app.is_admin(new.studio_id) then
    new.priority := 'normal';
    new.sensitive := false;
  end if;
  return new;
end $$;
create trigger communication_priority_guard before insert on communication
  for each row execute function app.communication_priority_guard();

-- ── Texts for urgent notices, for those who ask ────────────────────────────
alter table user_account add column sms_urgent boolean not null default false;

create or replace function app.set_sms_urgent(p_on boolean) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if auth.uid() is null then raise exception 'FORBIDDEN: sign in first' using errcode = 'insufficient_privilege'; end if;
  update user_account set sms_urgent = coalesce(p_on, false), updated_at = now() where id = auth.uid();
end $$;

-- Where to reach someone, for one school. The school's own contact record
-- (a guardian's or staff member's details) comes first, so the office can
-- correct an address that bounced without touching the person's sign-in.
create or replace function app.delivery_email(p_user uuid, p_studio uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(
    (select btrim(g.email) from guardian g where g.user_id = p_user and g.studio_id = p_studio and g.deleted_at is null
        and btrim(coalesce(g.email, '')) ~ '^[^@\s]+@[^@\s]+$' order by g.is_primary desc, g.created_at limit 1),
    (select btrim(s.email) from staff_member s where s.user_id = p_user and s.studio_id = p_studio and s.deleted_at is null
        and btrim(coalesce(s.email, '')) ~ '^[^@\s]+@[^@\s]+$' limit 1),
    (select u.email from user_account u where u.id = p_user and u.deleted_at is null and coalesce(u.email, '') ~ '@'))
$$;

create or replace function app.delivery_phone(p_user uuid, p_studio uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(
    (select btrim(g.phone) from guardian g where g.user_id = p_user and g.studio_id = p_studio and g.deleted_at is null
        and btrim(coalesce(g.phone, '')) ~ '^\+?[0-9][0-9 ()-]{6,}$' order by g.is_primary desc, g.created_at limit 1),
    (select btrim(s.phone) from staff_member s where s.user_id = p_user and s.studio_id = p_studio and s.deleted_at is null
        and btrim(coalesce(s.phone, '')) ~ '^\+?[0-9][0-9 ()-]{6,}$' limit 1),
    (select btrim(u.phone) from user_account u where u.id = p_user and u.deleted_at is null
        and btrim(coalesce(u.phone, '')) ~ '^\+?[0-9][0-9 ()-]{6,}$'))
$$;

-- What an email, text or phone alert says. A sensitive notice says only
-- that there is something new, and where to read it.
create or replace function app.delivery_text(p_note notification, p_channel text, out subject text, out body text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare school text; link text;
begin
  select name into school from studio where id = p_note.studio_id;
  school := coalesce(school, 'your dance school');
  link := app.app_url() || coalesce(nullif(p_note.href, ''), '/');
  if p_note.sensitive then
    subject := 'New from ' || school;
    body := 'You have a new message from ' || school || ' — open Swayvo to read it.';
    if p_channel in ('email', 'sms') then body := body || E'\n' || link; end if;
    return;
  end if;
  subject := case when p_note.priority = 'urgent' and p_note.title !~* '^(urgent|cancelled|moved)'
                  then 'Urgent: ' || p_note.title else p_note.title end;
  if p_channel = 'sms' then
    body := school || ': ' || left(subject, 110) || '. Details: ' || link;
    subject := null;
  elsif p_channel = 'email' then
    body := coalesce(nullif(p_note.body, '') || E'\n\n', '') || 'Open Swayvo to see more: ' || link;
  else
    body := coalesce(p_note.body, '');
  end if;
end $$;

-- ── Writing notifications, with priority ───────────────────────────────────
-- The full form. The short forms (app.notify_user, app.notify_family) used
-- everywhere else call it with the kind's own priority.
create or replace function app.notify_user_full(
  p_studio uuid, p_user uuid, p_kind text, p_title text, p_body text, p_href text,
  p_priority text, p_comm uuid, p_sensitive boolean)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare pr text := coalesce(p_priority, app.kind_priority(p_kind));
begin
  if p_user is null or p_user is not distinct from auth.uid() then return; end if;
  if auth.uid() is null and current_setting('app.quiet', true) = 'on' then return; end if;
  -- Urgent notices always land in the app, whatever the category setting.
  if pr <> 'urgent' and not app.wants(p_user, p_kind, 'in_app') then return; end if;
  insert into notification (studio_id, user_id, kind, title, body, href, priority, communication_id, sensitive)
  values (p_studio, p_user, p_kind, p_title, p_body, p_href, pr, p_comm, coalesce(p_sensitive, false));
end $$;

create or replace function app.notify_user(
  p_studio uuid, p_user uuid, p_kind text, p_title text, p_body text, p_href text)
  returns void
  language sql security definer set search_path = public, app, pg_temp as $$
  select app.notify_user_full(p_studio, p_user, p_kind, p_title, p_body, p_href, null, null, null)
$$;

-- Office restrictions on a guardian (0046, UR-17) still apply: a guardian
-- the office may not contact is not told, however urgent.
create or replace function app.notify_family_full(
  p_family uuid, p_kind text, p_title text, p_body text, p_href text,
  p_priority text, p_comm uuid, p_sensitive boolean)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g record;
begin
  for g in select gd.studio_id, gd.user_id from guardian gd left join guardian_access a on a.guardian_id = gd.id
            where gd.family_id = p_family and gd.user_id is not null and gd.deleted_at is null
              and a.may_contact is not false
  loop
    perform app.notify_user_full(g.studio_id, g.user_id, p_kind, p_title, p_body, p_href, p_priority, p_comm, p_sensitive);
  end loop;
end $$;

create or replace function app.notify_family(
  p_family uuid, p_kind text, p_title text, p_body text, p_href text)
  returns void
  language sql security definer set search_path = public, app, pg_temp as $$
  select app.notify_family_full(p_family, p_kind, p_title, p_body, p_href, null, null, null)
$$;

-- Who a class notice or studio news reaches: parents and carers of children
-- in the class (or every non-prospect family), less any the office may not
-- contact.
create or replace function app.broadcast_user_ids(p_studio uuid, p_kind comm_kind, p_class uuid) returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select distinct g.user_id
    from guardian g
    join family f on f.id = g.family_id and f.deleted_at is null and not f.is_prospect
    left join guardian_access a on a.guardian_id = g.id
   where g.studio_id = p_studio and g.user_id is not null and g.deleted_at is null and a.may_contact is not false
     and (p_kind = 'studio_announcement'
          or (p_kind = 'class_broadcast' and exists (
                select 1 from enrolment e join student s on s.id = e.student_id
                 where e.class_id = p_class and s.family_id = g.family_id and e.status = 'active' and e.deleted_at is null)))
$$;

-- ── Messages and notices ───────────────────────────────────────────────────
create or replace function app.on_communication_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare fam text; u uuid;
begin
  if new.request_id is not null or new.sent_at > now() + interval '1 minute' then return null; end if;
  if new.inbound and new.family_id is not null then
    select name into fam from family where id = new.family_id;
    perform app.notify_admins(new.studio_id, 'message', 'Message from the ' || fam,
      coalesce(new.subject, left(new.body, 120)), '/inbox?family=' || new.family_id);
  elsif not new.inbound and new.kind = 'direct' and new.private_to is not null then
    if not exists (select 1 from guardian g left join guardian_access a on a.guardian_id = g.id
                    where g.family_id = new.family_id and g.user_id = new.private_to and g.deleted_at is null
                      and a.may_contact is false) then
      perform app.notify_user_full(new.studio_id, new.private_to, 'message',
        coalesce(new.subject, 'New message from the studio'), left(new.body, 120), '/family/messages',
        new.priority, new.id, new.sensitive);
    end if;
  elsif not new.inbound and new.kind = 'direct' then
    perform app.notify_family_full(new.family_id, 'message',
      coalesce(new.subject, 'New message from the studio'), left(new.body, 120), '/family/messages',
      new.priority, new.id, new.sensitive);
  elsif not new.inbound and new.kind in ('class_broadcast', 'studio_announcement') and new.session_id is null then
    -- A notice about one session tells its own people (app.announce_session).
    for u in select app.broadcast_user_ids(new.studio_id, new.kind, new.class_id) loop
      perform app.notify_user_full(new.studio_id, u, 'message',
        coalesce(new.subject, case when new.kind = 'class_broadcast' then 'A notice from your class' else 'News from the studio' end),
        left(new.body, 120), '/family/messages', new.priority, new.id, new.sensitive);
    end loop;
  end if;
  return null;
end $$;

-- Scheduled messages, as 0028, carrying their priority.
create or replace function app.release_scheduled(p_studio uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare c communication; n int := 0; u uuid;
begin
  if not app.is_staff(p_studio) and auth.uid() is not null then return 0; end if;
  for c in select * from communication x where x.studio_id = p_studio and x.deleted_at is null
             and x.sent_at <= now() and x.sent_at > x.created_at + interval '1 minute'
             and not exists (select 1 from scheduled_release r where r.communication_id = x.id) loop
    insert into scheduled_release (communication_id) values (c.id);
    if c.kind = 'direct' and not c.inbound then
      perform app.notify_family_full(c.family_id, 'message', coalesce(c.subject, 'New message from the studio'),
        left(c.body, 120), '/family/messages', c.priority, c.id, c.sensitive);
    elsif c.kind in ('class_broadcast', 'studio_announcement') then
      for u in select app.broadcast_user_ids(c.studio_id, c.kind, c.class_id) loop
        perform app.notify_user_full(c.studio_id, u, 'message',
          coalesce(c.subject, case when c.kind = 'class_broadcast' then 'A notice from your class' else 'News from the studio' end),
          left(c.body, 120), '/family/messages', c.priority, c.id, c.sensitive);
      end loop;
    end if;
    n := n + 1;
  end loop;
  return n;
end $$;

-- A class cancelled or moved today or tomorrow is urgent. Later changes,
-- and cover, are normal: they still cannot be switched off (0028).
create or replace function app.session_change_priority(p_session uuid, p_subject text) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select case when p_subject ~* '^urgent' then 'urgent'
              when p_subject ~* '^(cancelled|moved)' and exists (
                select 1 from class_session cs join studio st on st.id = cs.studio_id
                 cross join lateral (select (now() at time zone coalesce(st.timezone, 'Europe/London'))::date as today) d
                 where cs.id = p_session
                   and ((cs.starts_at at time zone coalesce(st.timezone, 'Europe/London'))::date between d.today and d.today + 1
                        or (cs.original_starts_at at time zone coalesce(st.timezone, 'Europe/London'))::date between d.today and d.today + 1))
              then 'urgent' else 'normal' end
$$;

-- As 0048, with the session and priority recorded, and links to the class.
create or replace function app.announce_session(p_session uuid, p_subject text, p_body text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; fam uuid; u uuid; pr text; mid uuid;
begin
  select s.*, c.name, c.teacher_id as class_teacher into cs
    from class_session s join class c on c.id = s.class_id where s.id = p_session;
  pr := app.session_change_priority(p_session, p_subject);
  insert into communication (studio_id, kind, channel, class_id, subject, body, session_id, priority)
  values (cs.studio_id, 'class_broadcast', 'in_app', cs.class_id, p_subject, p_body, p_session, pr)
  returning id into mid;
  for fam in
    select distinct st.family_id from enrolment e join student st on st.id = e.student_id
     where e.class_id = cs.class_id and e.status = 'active' and e.deleted_at is null
    union
    select distinct st.family_id from trial t join student st on st.id = t.student_id
     where t.session_id = cs.id and t.status = 'booked' and t.deleted_at is null
    union
    select distinct st.family_id from drop_in_booking d join student st on st.id = d.student_id
     where d.session_id = cs.id and d.status = 'booked'
  loop
    perform app.notify_family_full(fam, 'schedule_change', p_subject, left(p_body, 140), '/family/schedule', pr, mid, false);
  end loop;
  for u in
    select distinct st.user_id from student st
     where st.user_id is not null and st.login_enabled and st.deleted_at is null
       and (st.id in (select e.student_id from enrolment e where e.class_id = cs.class_id and e.status = 'active' and e.deleted_at is null)
            or st.id in (select d.student_id from drop_in_booking d where d.session_id = cs.id and d.status = 'booked'))
  loop
    perform app.notify_user_full(cs.studio_id, u, 'schedule_change', p_subject, left(p_body, 140), '/learn/timetable', pr, mid, false);
  end loop;
  for u in
    select distinct sm.user_id from staff_member sm
     where sm.id in (cs.class_teacher, cs.teacher_id) and sm.user_id is not null
  loop
    perform app.notify_user_full(cs.studio_id, u, 'schedule_change', p_subject, left(p_body, 140),
      '/teach/register/?session=' || p_session, pr, mid, false);
  end loop;
end $$;
revoke execute on function app.announce_session(uuid, text, text) from public, authenticated, anon;

-- ── Email, phone and text copies ───────────────────────────────────────────
-- app.quiet (a bulk import) is honoured only without a signed-in user, as in
-- app.notify_user: a user must not be able to silence what they send.
create or replace function app.on_notification_email() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare u user_account; addr text; t record; urgent boolean := new.priority = 'urgent';
begin
  if auth.uid() is null and current_setting('app.quiet', true) = 'on' then return null; end if;
  if new.priority = 'low' then return null; end if;                 -- for the summary only
  select * into u from user_account where id = new.user_id and deleted_at is null;
  if u.id is null then return null; end if;
  addr := app.delivery_email(u.id, new.studio_id);
  if addr is null then return null; end if;
  if not app.wants(new.user_id, new.kind, 'email') then return null; end if;
  if u.email_digest and not urgent then return null; end if;      -- waits for the day's digest
  select * into t from app.delivery_text(new, 'email');
  insert into outbound_message (studio_id, channel, to_name, to_address, subject, body, user_id, notification_id, not_before)
  values (new.studio_id, 'email', u.full_name, addr, t.subject, t.body, u.id, new.id,
          case when urgent then now() else app.after_quiet(u.id, new.studio_id) end);
  return null;
end $$;

-- Phone alerts follow the in-app preference (0035).
create or replace function app.on_notification_push() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p push_subscription; at timestamptz; t record;
begin
  if auth.uid() is null and current_setting('app.quiet', true) = 'on' then return null; end if;
  if new.priority = 'low' then return null; end if;
  if not app.wants(new.user_id, new.kind, 'in_app') then return null; end if;
  at := case when new.priority = 'urgent' then now() else app.after_quiet(new.user_id, new.studio_id) end;
  select * into t from app.delivery_text(new, 'push');
  for p in select * from push_subscription where user_id = new.user_id loop
    insert into outbound_message (studio_id, channel, to_address, subject, body, user_id, notification_id, not_before)
    values (new.studio_id, 'push', p.endpoint, t.subject,
            json_build_object('title', t.subject, 'body', t.body, 'href', coalesce(new.href, ''), 'tag', new.kind)::text,
            new.user_id, new.id, at);
  end loop;
  return null;
end $$;

-- Texts: urgent notices only, to people who asked for them.
create or replace function app.on_notification_sms() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare u user_account; ph text; t record;
begin
  if new.priority <> 'urgent' then return null; end if;
  if auth.uid() is null and current_setting('app.quiet', true) = 'on' then return null; end if;
  select * into u from user_account where id = new.user_id and deleted_at is null;
  if u.id is null or not u.sms_urgent then return null; end if;
  ph := app.delivery_phone(u.id, new.studio_id);
  if ph is null then return null; end if;
  select * into t from app.delivery_text(new, 'sms');
  insert into outbound_message (studio_id, channel, to_name, to_address, subject, body, user_id, notification_id, not_before)
  values (new.studio_id, 'sms', u.full_name, ph, null, t.body, u.id, new.id, now());
  return null;
end $$;
create trigger notification_sms after insert on notification for each row execute function app.on_notification_sms();

-- ── The daily summary ──────────────────────────────────────────────────────
-- As 0041, and now also the home of low-priority news: someone who has not
-- chosen one email a day still gets a summary, once a day, of the
-- low-priority things they have not seen. Urgent notices went at once, so
-- they are not repeated. Sensitive ones are listed without their detail.
create or replace function app.send_digests() returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r record; n int := 0;
begin
  for r in
    select u.id, u.full_name, u.email_digest, app.delivery_email(u.id, x.studio_id) addr, x.studio_id, st.name school,
           string_agg('• ' || case when x.sensitive then 'A private update — open Swayvo to read it'
                                   else x.title || coalesce(' — ' || left(x.body, 120), '') end,
                      E'\n' order by x.created_at) lines, count(*) k
      from user_account u
      join notification x on x.user_id = u.id and x.deleted_at is null and x.read_at is null
                          and x.created_at > coalesce(u.last_digest_at, now() - interval '1 day')
                          and x.priority <> 'urgent'
                          and (u.email_digest or x.priority = 'low')
      join studio st on st.id = x.studio_id
     where u.deleted_at is null
       and (now() at time zone coalesce(st.timezone, 'Europe/London'))::time >= time '17:00'
       and coalesce((u.last_digest_at at time zone coalesce(st.timezone, 'Europe/London'))::date, date '2000-01-01')
           < (now() at time zone coalesce(st.timezone, 'Europe/London'))::date
       and app.wants(u.id, x.kind, 'email')
     group by u.id, u.full_name, u.email_digest, x.studio_id, st.name
  loop
    continue when r.addr is null;
    insert into outbound_message (studio_id, channel, to_name, to_address, subject, body, user_id, not_before)
    values (r.studio_id, 'email', r.full_name, r.addr, r.school || ': ' || r.k || ' update' || case when r.k = 1 then '' else 's' end || ' today',
            'Here is what is new today:' || E'\n\n' || r.lines || E'\n\nOpen Swayvo to see more: ' || app.app_url() || '/'
              || case when r.email_digest then E'\nYou chose one email a day; change this in your notification settings.'
                      else E'\nThese are updates the school saves for one summary rather than an email each.' end,
            r.id, app.after_quiet(r.id, r.studio_id));
    update user_account set last_digest_at = now() where id = r.id;
    n := n + 1;
  end loop;
  return n;
end $$;

revoke all on function app.notify_user_full(uuid, uuid, text, text, text, text, text, uuid, boolean),
  app.notify_user(uuid, uuid, text, text, text, text),
  app.notify_family_full(uuid, text, text, text, text, text, uuid, boolean),
  app.notify_family(uuid, text, text, text, text),
  app.broadcast_user_ids(uuid, comm_kind, uuid), app.delivery_email(uuid, uuid), app.delivery_phone(uuid, uuid),
  app.delivery_text(notification, text), app.session_change_priority(uuid, text), app.send_digests(),
  app.app_url() from public, authenticated, anon;
revoke all on function app.set_sms_urgent(boolean) from public;
grant execute on function app.set_sms_urgent(boolean), app.kind_priority(text), app.kind_sensitive(text) to authenticated;
grant execute on function app.send_digests() to service_role;
