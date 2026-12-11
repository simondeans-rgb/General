-- Swayvo database, part 2 of 7: 0027_import.sql – 0044_office_fixes.sql
-- Run the parts in order. Each runs as one transaction: if anything fails, nothing in this part is kept.

begin;

-- ── 0027_import.sql ───────────────────────────────────────────────────────
-- ============================================================================
-- 0027 · Importing families from a spreadsheet (R-013)
-- ----------------------------------------------------------------------------
-- One row per child. The browser maps the school's columns onto ours and
-- sends rows as JSON objects with these keys (all text):
--   parent_name*, parent_email, parent_phone, second_parent_name,
--   second_parent_email, second_parent_phone, child_first_name*,
--   child_last_name, child_dob*, emergency_name, emergency_phone,
--   allergies, medical_notes, photo_consent, classes (names separated by ; or ,)
--
-- Rows are grouped into families by the parent's email (else phone, else
-- name). A family whose parent email already exists here is added to, not
-- duplicated (matched by email, else phone); a child already in that family (same name and birthday) is
-- skipped, so a file can be imported twice safely.
--
-- p_commit = false validates only and returns the problems row by row; it
-- writes nothing. p_commit = true imports everything or nothing: one bad row
-- and the whole import is refused. Plan limits are enforced by the existing
-- student trigger, so an import that would pass the plan fails cleanly.
-- Medical notes are written to the medical record and the import is audited.
-- ============================================================================

create or replace function app.import_families(p_rows jsonb, p_commit boolean default false)
  returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  sid uuid; r jsonb; i int := 0; errs jsonb := '[]'::jsonb; warns jsonb := '[]'::jsonb;
  fam_key text; fam_id uuid; kid uuid; dob date; cls text; cid uuid;
  fams jsonb := '{}'::jsonb; n_fam int := 0; n_kid int := 0; n_enrol int := 0; n_skip int := 0; n_med int := 0;
  existing uuid; adds jsonb := '{}'::jsonb; ecphone text;
begin
  select id into sid from studio where deleted_at is null and app.is_admin(id) limit 1;
  perform app.require_admin(sid);
  if p_commit and not app.studio_writable(sid) then
    raise exception 'FORBIDDEN: this school is read-only' using errcode = 'insufficient_privilege';
  end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    raise exception 'INVALID: the file has no rows' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_rows) > 2000 then
    raise exception 'INVALID: import at most 2,000 rows at a time' using errcode = 'check_violation';
  end if;

  -- ── Pass 1: check every row; write nothing ──
  for r in select * from jsonb_array_elements(p_rows) loop
    i := i + 1;
    if coalesce(btrim(r ->> 'parent_name'), '') = '' then
      errs := errs || jsonb_build_object('row', i, 'message', 'No parent name'); end if;
    if coalesce(btrim(r ->> 'child_first_name'), '') = '' then
      errs := errs || jsonb_build_object('row', i, 'message', 'No child first name'); end if;
    begin
      dob := app.parse_date(r ->> 'child_dob');
      if dob is null then errs := errs || jsonb_build_object('row', i, 'message', 'No date of birth');
      elsif dob > current_date or dob < current_date - interval '100 years' then
        errs := errs || jsonb_build_object('row', i, 'message', 'Date of birth ' || (r ->> 'child_dob') || ' does not look right'); end if;
    exception when others then
      errs := errs || jsonb_build_object('row', i, 'message', 'Cannot read the date of birth "' || (r ->> 'child_dob') || '" — use DD/MM/YYYY');
    end;
    if nullif(btrim(r ->> 'parent_email'), '') is not null and btrim(r ->> 'parent_email') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
      errs := errs || jsonb_build_object('row', i, 'message', 'Email "' || (r ->> 'parent_email') || '" is not valid'); end if;
    if coalesce(nullif(btrim(r ->> 'emergency_phone'), ''), nullif(btrim(r ->> 'parent_phone'), '')) is null then
      errs := errs || jsonb_build_object('row', i, 'message', 'No phone number to ring in an emergency'); end if;
    for cls in select btrim(x) from regexp_split_to_table(coalesce(r ->> 'classes', ''), '[;,]') x where btrim(x) <> '' loop
      select id into cid from class where studio_id = sid and deleted_at is null and lower(name) = lower(cls)
        order by (select starts_on from term where id = class.term_id) desc limit 1;
      if cid is null then
        errs := errs || jsonb_build_object('row', i, 'message', 'No class called "' || cls || '"');
      else
        adds := jsonb_set(adds, array[cid::text], to_jsonb(coalesce((adds ->> cid::text)::int, 0) + 1));
      end if;
    end loop;
  end loop;

  -- Classes the import would overfill.
  for cid in select (k)::uuid from jsonb_object_keys(adds) k loop
    if app.class_enrolled_count(cid) + (adds ->> cid::text)::int > (select capacity from class where id = cid) then
      warns := warns || jsonb_build_object('message', (select name from class where id = cid) || ' would be over its '
               || (select capacity from class where id = cid) || ' places — the extra children go on its waiting list');
    end if;
  end loop;

  if not p_commit or jsonb_array_length(errs) > 0 then
    if p_commit then
      raise exception 'INVALID: % row(s) need fixing before anything is imported', jsonb_array_length(errs)
        using errcode = 'check_violation';
    end if;
    return jsonb_build_object('ok', jsonb_array_length(errs) = 0, 'rows', i, 'errors', errs, 'warnings', warns,
      'families', (select count(distinct coalesce(nullif(lower(btrim(x ->> 'parent_email')), ''),
                                                  nullif(regexp_replace(x ->> 'parent_phone', '\D', '', 'g'), ''),
                                                  lower(btrim(x ->> 'parent_name'))))
                     from jsonb_array_elements(p_rows) x));
  end if;

  -- ── Pass 2: import ──
  i := 0;
  for r in select * from jsonb_array_elements(p_rows) loop
    i := i + 1;
    fam_key := coalesce(nullif(lower(btrim(r ->> 'parent_email')), ''),
                        nullif(regexp_replace(r ->> 'parent_phone', '\D', '', 'g'), ''), lower(btrim(r ->> 'parent_name')));
    fam_id := (fams ->> fam_key)::uuid;
    if fam_id is null then
      -- An existing family: same parent email, else same parent phone number.
      select g.family_id into fam_id from guardian g where g.studio_id = sid and g.deleted_at is null
         and ((nullif(lower(btrim(r ->> 'parent_email')), '') is not null and lower(g.email) = lower(btrim(r ->> 'parent_email')))
           or (length(regexp_replace(coalesce(r ->> 'parent_phone', ''), '\D', '', 'g')) >= 6
               and regexp_replace(coalesce(g.phone, ''), '\D', '', 'g') = regexp_replace(r ->> 'parent_phone', '\D', '', 'g')))
       order by (lower(g.email) = lower(btrim(r ->> 'parent_email'))) desc nulls last limit 1;
      if fam_id is null then
        insert into family (studio_id, name, created_by)
        values (sid, coalesce(nullif(btrim(r ->> 'child_last_name'), ''),
                              regexp_replace(btrim(r ->> 'parent_name'), '^.*\s', '')) || ' family', auth.uid())
        returning id into fam_id;
        insert into guardian (studio_id, family_id, full_name, email, phone, is_primary)
        values (sid, fam_id, btrim(r ->> 'parent_name'), nullif(lower(btrim(r ->> 'parent_email')), ''),
                nullif(btrim(r ->> 'parent_phone'), ''), true);
        if nullif(btrim(r ->> 'second_parent_name'), '') is not null then
          insert into guardian (studio_id, family_id, full_name, email, phone, is_primary)
          values (sid, fam_id, btrim(r ->> 'second_parent_name'), nullif(lower(btrim(r ->> 'second_parent_email')), ''),
                  nullif(btrim(r ->> 'second_parent_phone'), ''), false);
        end if;
        n_fam := n_fam + 1;
      end if;
      fams := jsonb_set(fams, array[fam_key], to_jsonb(fam_id::text));
    end if;

    dob := app.parse_date(r ->> 'child_dob');
    select id into existing from student where family_id = fam_id and deleted_at is null
       and lower(first_name) = lower(btrim(r ->> 'child_first_name')) and date_of_birth = dob;
    if existing is not null then n_skip := n_skip + 1; continue; end if;

    insert into student (studio_id, family_id, first_name, last_name, date_of_birth, created_by)
    values (sid, fam_id, btrim(r ->> 'child_first_name'),
            coalesce(nullif(btrim(r ->> 'child_last_name'), ''), regexp_replace(btrim(r ->> 'parent_name'), '^.*\s', '')),
            dob, auth.uid())
    returning id into kid;
    n_kid := n_kid + 1;

    ecphone := coalesce(nullif(btrim(r ->> 'emergency_phone'), ''), btrim(r ->> 'parent_phone'));
    insert into emergency_contact (studio_id, student_id, full_name, relationship, phone, priority)
    values (sid, kid, coalesce(nullif(btrim(r ->> 'emergency_name'), ''), btrim(r ->> 'parent_name')),
            case when nullif(btrim(r ->> 'emergency_name'), '') is null then 'Parent/carer' end, ecphone, 1);

    if nullif(btrim(r ->> 'allergies'), '') is not null or nullif(btrim(r ->> 'medical_notes'), '') is not null then
      insert into medical_record (studio_id, student_id, allergies, conditions, requires_alert, updated_by)
      values (sid, kid, nullif(btrim(r ->> 'allergies'), ''), nullif(btrim(r ->> 'medical_notes'), ''),
              nullif(btrim(r ->> 'allergies'), '') is not null and lower(btrim(r ->> 'allergies')) not in ('none', 'no', 'n/a', 'none known'),
              auth.uid());
      n_med := n_med + 1;
    end if;

    if lower(coalesce(r ->> 'photo_consent', '')) in ('yes', 'y', 'true', '1', 'no', 'n', 'false', '0') then
      insert into consent_record (studio_id, student_id, kind, granted, granted_by, note)
      values (sid, kid, 'photography', lower(r ->> 'photo_consent') in ('yes', 'y', 'true', '1'), auth.uid(), 'Imported');
    end if;

    for cls in select btrim(x) from regexp_split_to_table(coalesce(r ->> 'classes', ''), '[;,]') x where btrim(x) <> '' loop
      select id into cid from class where studio_id = sid and deleted_at is null and lower(name) = lower(cls)
        order by (select starts_on from term where id = class.term_id) desc limit 1;
      if app.class_enrolled_count(cid) < (select capacity from class where id = cid) then
        insert into enrolment (studio_id, class_id, student_id, status, note, created_by)
        values (sid, cid, kid, 'active', 'Imported', auth.uid());
        n_enrol := n_enrol + 1;
      else
        insert into waitlist_entry (studio_id, class_id, student_id, status, position, note)
        values (sid, cid, kid, 'waiting', 0, 'Imported — class was full');
      end if;
    end loop;
  end loop;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'import', 'family', null,
          format('Imported %s families, %s children (%s with medical notes), %s enrolments; %s already here', n_fam, n_kid, n_med, n_enrol, n_skip));

  return jsonb_build_object('ok', true, 'rows', i, 'families', n_fam, 'children', n_kid, 'enrolled', n_enrol,
                            'skipped', n_skip, 'medical', n_med, 'errors', '[]'::jsonb, 'warnings', warns);
end $$;

-- Dates as schools actually type them: 2018-03-14, 14/03/2018, 14-03-2018, 14.3.18.
create or replace function app.parse_date(p text) returns date
  language plpgsql immutable as $$
declare t text := btrim(coalesce(p, '')); m text[];
begin
  if t = '' then return null; end if;
  if t ~ '^\d{4}-\d{1,2}-\d{1,2}$' then return t::date; end if;
  m := regexp_match(t, '^(\d{1,2})[/.\-](\d{1,2})[/.\-](\d{2}|\d{4})$');
  if m is null then raise exception 'unreadable date'; end if;
  return make_date(case when length(m[3]) = 2 then
                     case when m[3]::int > extract(year from current_date)::int % 100 then 1900 else 2000 end + m[3]::int
                   else m[3]::int end, m[2]::int, m[1]::int);
end $$;

revoke all on function app.import_families(jsonb, boolean) from public;
grant execute on function app.import_families(jsonb, boolean) to authenticated;
grant execute on function app.parse_date(text) to authenticated;

-- ── 0028_comms.sql ────────────────────────────────────────────────────────
-- ============================================================================
-- 0028 · Communication: who has seen it, what people want to hear about,
--        teachers writing to families, requests in the conversation, and
--        messages sent later (R-018, R-019, R-028, R-037)
-- ============================================================================

-- ── R-018 · Who has seen a message ─────────────────────────────────────────
-- One row per family the message reached. "Seen" means any parent or carer
-- in that family opened it. Families with nobody signed up cannot see
-- anything in the app, and say so rather than counting as "not seen".
-- Only the office, or the person who sent it, may ask.
create or replace function app.message_reach(p_comm uuid)
  returns table (family_id uuid, family_name text, has_login boolean, seen boolean, seen_at timestamptz)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare c communication;
begin
  select * into c from communication where id = p_comm and deleted_at is null;
  if c.id is null or not (app.is_admin(c.studio_id) or c.sent_by = auth.uid()) then
    raise exception 'FORBIDDEN: only the sender or the office can see who has read this' using errcode = 'insufficient_privilege';
  end if;
  return query
  with reached as (
    select f.id, f.name from family f
     where f.studio_id = c.studio_id and f.deleted_at is null and not f.is_prospect and (
           (c.kind = 'direct' and f.id = c.family_id)
        or (c.kind = 'studio_announcement')
        or (c.kind = 'class_broadcast' and exists (
              select 1 from enrolment e join student s on s.id = e.student_id
               where e.class_id = c.class_id and s.family_id = f.id and e.deleted_at is null
                 and (e.status = 'active' or (e.ended_on is not null and e.ended_on >= c.sent_at::date)))))
  )
  select r.id, r.name,
         exists (select 1 from guardian g where g.family_id = r.id and g.user_id is not null and g.deleted_at is null),
         exists (select 1 from communication_read cr join guardian g on g.user_id = cr.user_id
                  where cr.communication_id = c.id and g.family_id = r.id),
         (select min(cr.read_at) from communication_read cr join guardian g on g.user_id = cr.user_id
           where cr.communication_id = c.id and g.family_id = r.id)
    from reached r order by 4, r.name;
end $$;

-- Nudge everyone who has not opened it yet. Once per message per hour, so a
-- nervous double-tap does not send two.
create table message_reminder (
  id uuid primary key default gen_random_uuid(),
  communication_id uuid not null references communication(id) on delete cascade,
  sent_by uuid references user_account(id) on delete set null,
  families int not null,
  sent_at timestamptz not null default now()
);
alter table message_reminder enable row level security;
alter table message_reminder force row level security;
create policy message_reminder_read on message_reminder for select
  using (exists (select 1 from communication c where c.id = communication_id and (app.is_admin(c.studio_id) or c.sent_by = auth.uid())));
grant select on message_reminder to authenticated;
grant all on message_reminder to service_role;

create or replace function app.remind_unread(p_comm uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare c communication; f record; n int := 0;
begin
  select * into c from communication where id = p_comm and deleted_at is null;
  if c.id is null or not (app.is_admin(c.studio_id) or c.sent_by = auth.uid()) then
    raise exception 'FORBIDDEN: only the sender or the office can send a reminder' using errcode = 'insufficient_privilege';
  end if;
  if exists (select 1 from message_reminder where communication_id = c.id and sent_at > now() - interval '1 hour') then
    raise exception 'INVALID: a reminder went less than an hour ago' using errcode = 'check_violation';
  end if;
  for f in select * from app.message_reach(p_comm) r where not r.seen and r.has_login loop
    perform app.notify_family(f.family_id, 'message_reminder', 'Reminder: ' || coalesce(c.subject, 'a message from the studio'),
                              left(c.body, 120), case when c.kind = 'direct' then '/family/messages' else '/family' end);
    n := n + 1;
  end loop;
  insert into message_reminder (communication_id, sent_by, families) values (c.id, auth.uid(), n);
  return n;
end $$;

-- ── R-019 · What each person wants to hear about ───────────────────────────
-- Categories group the notification kinds. Two can never be switched off
-- in the app: schedule changes (a cancelled class) and safety (medical and
-- emergency-contact changes reaching the office).
create or replace function app.notification_category(p_kind text) returns text
  language sql immutable as $$
  select case
    when p_kind in ('message', 'message_reminder', 'request', 'request_answered') then 'messages'
    when p_kind in ('payment_failed', 'invoice_issued', 'payment_received') then 'payments'
    when p_kind in ('schedule_change', 'cover_assigned') then 'schedule'
    when p_kind in ('feedback', 'feedback_published', 'milestone', 'report_shared') then 'progress'
    when p_kind in ('new_enquiry', 'new_trial', 'new_enrolment', 'waitlist', 'waitlist_offer', 'teacher_changed') then 'enrolment'
    when p_kind in ('medical_updated', 'contact_updated', 'safeguarding', 'staff_check_due') then 'safety'
    else 'other' end;
$$;

create table notification_preference (
  user_id   uuid not null references user_account(id) on delete cascade,
  category  text not null check (category in ('messages', 'payments', 'schedule', 'progress', 'enrolment', 'safety', 'other')),
  in_app    boolean not null default true,
  email     boolean not null default true,
  updated_at timestamptz not null default now(),
  primary key (user_id, category),
  -- What cannot be switched off.
  check (category not in ('schedule', 'safety') or (in_app and email))
);
alter table notification_preference enable row level security;
alter table notification_preference force row level security;
create policy notification_preference_own on notification_preference for all
  using (user_id = auth.uid()) with check (user_id = auth.uid());
grant select, insert, update, delete on notification_preference to authenticated;
grant all on notification_preference to service_role;

-- Quiet hours: when push and email (once connected) wait until morning. The
-- in-app list is silent anyway, so it is not affected.
alter table user_account add column quiet_from time;
alter table user_account add column quiet_to time;

create or replace function app.wants(p_user uuid, p_kind text, p_channel text default 'in_app') returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce((select case when p_channel = 'email' then p.email else p.in_app end
                     from notification_preference p
                    where p.user_id = p_user and p.category = app.notification_category(p_kind)), true);
$$;

create or replace function app.notify_user(
  p_studio uuid, p_user uuid, p_kind text, p_title text, p_body text, p_href text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if p_user is null or p_user is not distinct from auth.uid() then return; end if;
  if auth.uid() is null and current_setting('app.quiet', true) = 'on' then return; end if;
  if not app.wants(p_user, p_kind, 'in_app') then return; end if;
  insert into notification (studio_id, user_id, kind, title, body, href)
  values (p_studio, p_user, p_kind, p_title, p_body, p_href);
end $$;
revoke execute on function app.notify_user(uuid, uuid, text, text, text, text) from public, authenticated, anon;

create or replace function app.set_notification_preference(p_category text, p_in_app boolean, p_email boolean) returns void
  language plpgsql security invoker set search_path = public, app, pg_temp as $$
begin
  if p_category in ('schedule', 'safety') and not (p_in_app and p_email) then
    raise exception 'INVALID: changes to classes and safety notices cannot be switched off' using errcode = 'check_violation';
  end if;
  insert into notification_preference (user_id, category, in_app, email)
  values (auth.uid(), p_category, p_in_app, p_email)
  on conflict (user_id, category) do update set in_app = excluded.in_app, email = excluded.email, updated_at = now();
end $$;

create or replace function app.set_quiet_hours(p_from time, p_to time) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if (p_from is null) <> (p_to is null) then
    raise exception 'INVALID: give both a start and an end, or neither' using errcode = 'check_violation';
  end if;
  update user_account set quiet_from = p_from, quiet_to = p_to, updated_at = now() where id = auth.uid();
end $$;

-- ── R-028 · Teachers write to families; requests live in the conversation ──
-- A teacher may write to the family of a child they teach. The message sits
-- in the family's conversation, so the office sees it — there are no private
-- channels between staff and children's families. Replies come to the office.
alter table communication add column request_id uuid references studio_request(id) on delete set null;

create or replace function app.teacher_message_family(p_student uuid, p_subject text, p_body text) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; mid uuid;
begin
  select * into s from student where id = p_student and deleted_at is null;
  if s.id is null or not (app.is_admin(s.studio_id)
       or (app.has_role(s.studio_id, 'teacher') and s.id in (select app.teacher_student_ids()))) then
    raise exception 'FORBIDDEN: you can write to the families of children you teach' using errcode = 'insufficient_privilege';
  end if;
  if coalesce(btrim(p_body), '') = '' then raise exception 'INVALID: a message needs something in it' using errcode = 'check_violation'; end if;
  insert into communication (studio_id, kind, family_id, subject, body, sent_by)
  values (s.studio_id, 'direct', s.family_id, coalesce(nullif(btrim(p_subject), ''), 'About ' || s.first_name), btrim(p_body), auth.uid())
  returning id into mid;
  return mid;
end $$;

-- A teacher reads what they sent (and can see it was read); nothing else
-- in a family's conversation.
create policy comm_teacher_own_direct on communication for select
  using (deleted_at is null and kind = 'direct' and sent_by = auth.uid());

-- Requests appear in the family's conversation too, so the story of a
-- medical update and its acknowledgement reads in one place. The copy is
-- marked with request_id: it is handled in Requests, so it never counts as
-- an unread message for the office.
create or replace function app.on_request_mirror() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.family_id is null then return null; end if;
  if tg_op = 'INSERT' and new.raised_by is not null and not app.is_staff(new.studio_id) then
    insert into communication (studio_id, kind, family_id, subject, body, sent_by, inbound, request_id)
    values (new.studio_id, 'direct', new.family_id, new.subject, new.body, coalesce(auth.uid(), new.raised_by), true, new.id);
  elsif tg_op = 'UPDATE' and new.answer is not null and new.answer is distinct from old.answer then
    insert into communication (studio_id, kind, family_id, subject, body, sent_by, inbound, request_id)
    values (new.studio_id, 'direct', new.family_id, 'Re: ' || new.subject, new.answer, coalesce(auth.uid(), new.answered_by), false, new.id);
  end if;
  return null;
end $$;
create trigger request_mirror after insert or update of answer on studio_request
  for each row execute function app.on_request_mirror();

-- The mirror must not notify twice: the request already notified the office,
-- and the answer already notified the family.
create or replace function app.on_communication_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare fam text;
begin
  if new.request_id is not null or new.sent_at > now() + interval '1 minute' then return null; end if;
  if new.inbound and new.family_id is not null then
    select name into fam from family where id = new.family_id;
    perform app.notify_admins(new.studio_id, 'message', 'Message from the ' || fam,
      coalesce(new.subject, left(new.body, 120)), '/inbox?family=' || new.family_id);
  elsif not new.inbound and new.kind = 'direct' then
    perform app.notify_family(new.family_id, 'message',
      coalesce(new.subject, 'New message from the studio'), left(new.body, 120), '/family/messages');
  end if;
  return null;
end $$;

-- The stamp trigger normally forces sent_by to the caller; the mirror writes
-- as the parent who raised the request (or the person who answered), so it
-- runs with no user and is trusted. Allow that one path explicitly.
create or replace function app.communication_stamp() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.family_id is not null then
    select studio_id into new.studio_id from family where id = new.family_id;
  end if;
  if pg_trigger_depth() > 1 and new.request_id is not null then
    null;   -- written by app.on_request_mirror as the caller (see there)
  elsif auth.uid() is not null and current_setting('role', true) is distinct from 'service_role' then
    if new.sent_by is not null and new.sent_by <> auth.uid() then
      raise exception 'FORBIDDEN: a message is sent as yourself' using errcode = 'insufficient_privilege';
    end if;
    new.sent_by := auth.uid();
    new.inbound := not app.is_staff(new.studio_id);
  end if;
  if coalesce(btrim(new.body), '') = '' then
    raise exception 'INVALID: a message needs something in it' using errcode = 'check_violation';
  end if;
  return new;
end $$;

-- ── R-037 · Send later ─────────────────────────────────────────────────────
-- A message with sent_at in the future is scheduled. Until then only the
-- office and its author can see it; a restrictive policy applies on top of
-- every read policy, so no other path can reveal it early.
create policy comm_not_before_time on communication as restrictive for select
  using (sent_at <= now() or app.is_admin(studio_id) or sent_by = auth.uid());

create table scheduled_release (
  communication_id uuid primary key references communication(id) on delete cascade,
  released_at timestamptz not null default now()
);
alter table scheduled_release enable row level security;
alter table scheduled_release force row level security;
grant all on scheduled_release to service_role;

-- Tell people about scheduled messages whose time has come. Called by the
-- automation runner and whenever the office opens the app; idempotent.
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
      perform app.notify_family(c.family_id, 'message', coalesce(c.subject, 'New message from the studio'), left(c.body, 120), '/family/messages');
    elsif c.kind = 'class_broadcast' then
      for u in select distinct g.user_id from enrolment e join student s on s.id = e.student_id
                 join guardian g on g.family_id = s.family_id and g.user_id is not null and g.deleted_at is null
                where e.class_id = c.class_id and e.status = 'active' and e.deleted_at is null loop
        perform app.notify_user(c.studio_id, u, 'message', coalesce(c.subject, 'A notice from your class'), left(c.body, 120), '/family');
      end loop;
    elsif c.kind = 'studio_announcement' then
      for u in select distinct g.user_id from guardian g join family f on f.id = g.family_id and not f.is_prospect
                where g.studio_id = c.studio_id and g.user_id is not null and g.deleted_at is null loop
        perform app.notify_user(c.studio_id, u, 'message', coalesce(c.subject, 'News from the studio'), left(c.body, 120), '/family');
      end loop;
    end if;
    n := n + 1;
  end loop;
  return n;
end $$;

-- Scheduling is a staff thing, and only into the future.
create or replace function app.check_schedule() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.sent_at > now() + interval '1 minute' then
    if not app.is_staff(new.studio_id) and auth.uid() is not null then new.sent_at := now(); end if;
    if new.sent_at > now() + interval '60 days' then
      raise exception 'INVALID: schedule a message at most 60 days ahead' using errcode = 'check_violation';
    end if;
  elsif new.sent_at < now() - interval '1 minute' and auth.uid() is not null then
    new.sent_at := now();
  end if;
  return new;
end $$;
create trigger communication_schedule before insert on communication
  for each row execute function app.check_schedule();

revoke all on function app.message_reach(uuid), app.remind_unread(uuid), app.teacher_message_family(uuid, text, text),
  app.release_scheduled(uuid), app.set_quiet_hours(time, time) from public;
grant execute on function app.message_reach(uuid), app.remind_unread(uuid), app.teacher_message_family(uuid, text, text),
  app.release_scheduled(uuid), app.set_notification_preference(text, boolean, boolean), app.set_quiet_hours(time, time),
  app.notification_category(text) to authenticated;

-- ── 0029_progress.sql ─────────────────────────────────────────────────────
-- ============================================================================
-- 0029 · Progress: skills, quick class feedback, term reports, a timeline,
--        goals, reflections and milestones (R-020 – R-026)
-- ----------------------------------------------------------------------------
-- Principles kept throughout:
--   · Nothing reaches a family until a teacher shares it.
--   · Teachers record for the children they teach, not the whole school.
--   · Celebrate without pressure: milestones count what a child has done,
--     never what they missed, and nobody is ranked against anyone else.
-- ============================================================================

-- ── R-020 · Skill frameworks ───────────────────────────────────────────────
create table skill_framework (
  id             uuid primary key default gen_random_uuid(),
  studio_id      uuid not null references studio(id) on delete cascade,
  dance_style_id uuid references dance_style(id) on delete cascade,
  level_id       uuid references level(id) on delete set null,
  name           text not null,
  exam_board     text,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  deleted_at     timestamptz
);
create table framework_skill (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  framework_id uuid not null references skill_framework(id) on delete cascade,
  name         text not null,
  description  text,
  position     smallint not null default 0,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  deleted_at   timestamptz
);
alter table skill_assessment add column skill_id uuid references framework_skill(id) on delete set null;
create index skill_assessment_student_idx on skill_assessment (student_id, skill_id, assessed_on desc);

alter table skill_framework enable row level security;  alter table skill_framework force row level security;
alter table framework_skill enable row level security;  alter table framework_skill force row level security;
create policy framework_read on skill_framework for select using (deleted_at is null and studio_id in (select app.studio_ids()));
create policy framework_admin on skill_framework for all using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
create policy framework_skill_read on framework_skill for select using (deleted_at is null and studio_id in (select app.studio_ids()));
create policy framework_skill_admin on framework_skill for all using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
grant select, insert, update on skill_framework, framework_skill to authenticated;
grant all on skill_framework, framework_skill to service_role;

-- Teachers assess the children they teach; the office anyone. (0010 let any
-- member of staff write any child's assessment.)
drop policy assessment_staff on skill_assessment;
create policy assessment_admin on skill_assessment for all
  using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
create policy assessment_teacher_read on skill_assessment for select
  using (deleted_at is null and app.has_role(studio_id, 'teacher') and student_id in (select app.teacher_student_ids()));

-- Sensible starting frameworks, one per style, for the school to edit.
create or replace function app.ensure_frameworks(p_studio uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare ds record; fw uuid; n int := 0; skills text[]; i int;
begin
  for ds in select * from dance_style d where d.studio_id = p_studio and d.deleted_at is null
             and not exists (select 1 from skill_framework f where f.dance_style_id = d.id and f.deleted_at is null) loop
    skills := case
      when ds.name ilike '%ballet%' then array['Posture and placement', 'Turnout', 'Pointed feet', 'Pliés', 'Port de bras', 'Pirouettes', 'Allegro', 'Musicality', 'Performance']
      when ds.name ilike '%tap%' then array['Shuffles', 'Flaps', 'Paradiddles', 'Time steps', 'Rhythm and timing', 'Clarity of sounds', 'Performance']
      when ds.name ilike '%street%' or ds.name ilike '%hip%' then array['Grooves', 'Isolations', 'Footwork', 'Freestyle', 'Remembering choreography', 'Musicality', 'Performance']
      when ds.name ilike '%jazz%' then array['Isolations', 'Kicks', 'Turns', 'Leaps', 'Flexibility', 'Style', 'Performance']
      when ds.name ilike '%contemporary%' or ds.name ilike '%modern%' then array['Floorwork', 'Contraction and release', 'Spirals', 'Balance', 'Travelling', 'Musicality', 'Performance']
      else array['Technique', 'Musicality', 'Remembering choreography', 'Performance'] end;
    insert into skill_framework (studio_id, dance_style_id, name) values (p_studio, ds.id, ds.name || ' skills') returning id into fw;
    for i in 1 .. array_length(skills, 1) loop
      insert into framework_skill (studio_id, framework_id, name, position) values (p_studio, fw, skills[i], i);
    end loop;
    n := n + 1;
  end loop;
  return n;
end $$;
select app.ensure_frameworks(id) from studio;

-- Record a level. A new row each time, so the timeline can show the change.
create or replace function app.record_skill(p_student uuid, p_skill uuid, p_level assessment_level,
                                            p_note text default null, p_feedback uuid default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; k record; aid uuid; staff uuid;
begin
  select * into s from student where id = p_student and deleted_at is null;
  if s.id is null or not (app.is_admin(s.studio_id)
       or (app.has_role(s.studio_id, 'teacher') and s.id in (select app.teacher_student_ids()))) then
    raise exception 'FORBIDDEN: you record skills for children you teach' using errcode = 'insufficient_privilege';
  end if;
  select fs.id, fs.name, f.dance_style_id into k from framework_skill fs join skill_framework f on f.id = fs.framework_id
   where fs.id = p_skill and fs.studio_id = s.studio_id and fs.deleted_at is null;
  if k.id is null then raise exception 'NOT_FOUND: that skill' using errcode = 'no_data_found'; end if;
  select id into staff from staff_member where user_id = auth.uid() and studio_id = s.studio_id and deleted_at is null limit 1;
  -- Same skill, same level, same day: nothing new to say.
  if exists (select 1 from skill_assessment a where a.student_id = s.id and a.skill_id = k.id and a.deleted_at is null
              and a.assessed_on = current_date and a.level = p_level) then
    return null;
  end if;
  insert into skill_assessment (studio_id, student_id, feedback_id, dance_style_id, skill, skill_id, level, assessed_by, assessed_on, note)
  values (s.studio_id, s.id, p_feedback, k.dance_style_id, k.name, k.id, p_level, staff, current_date, nullif(btrim(p_note), ''))
  returning id into aid;
  return aid;
end $$;

-- A child's current level in each skill of the styles they dance, with the
-- level before it. Anyone who may see the child may ask.
create or replace function app.can_see_student(p_student uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (select 1 from student s where s.id = p_student and s.deleted_at is null and (
    app.is_admin(s.studio_id) or s.id = app.student_self_id() or s.id in (select app.guardian_student_ids())
    or (app.has_role(s.studio_id, 'teacher') and s.id in (select app.teacher_student_ids()))));
$$;

create or replace function app.student_skills(p_student uuid)
  returns table (framework_id uuid, framework text, skill_id uuid, skill text, ord smallint,
                 level assessment_level, assessed_on date, previous assessment_level)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if not app.can_see_student(p_student) then return; end if;
  return query
  with mine as (select distinct c.dance_style_id from enrolment e join class c on c.id = e.class_id
                 where e.student_id = p_student and e.status = 'active' and e.deleted_at is null)
  select f.id, f.name, fs.id, fs.name, fs.position, l.level, l.assessed_on,
         (select a.level from skill_assessment a where a.student_id = p_student and a.skill_id = fs.id and a.deleted_at is null
           order by a.assessed_on desc, a.created_at desc offset 1 limit 1)
    from skill_framework f join framework_skill fs on fs.framework_id = f.id and fs.deleted_at is null
    left join lateral (select a.level, a.assessed_on from skill_assessment a
                        where a.student_id = p_student and a.skill_id = fs.id and a.deleted_at is null
                        order by a.assessed_on desc, a.created_at desc limit 1) l on true
   where f.deleted_at is null and f.dance_style_id in (select dance_style_id from mine)
   order by f.name, fs.position;
end $$;

-- ── R-021 · Class feedback in minutes ──────────────────────────────────────
-- Quick phrases the school chooses, in two kinds.
create table feedback_chip (
  id         uuid primary key default gen_random_uuid(),
  studio_id  uuid not null references studio(id) on delete cascade,
  kind       text not null check (kind in ('going_well', 'work_on')),
  label      text not null,
  position   smallint not null default 0,
  deleted_at timestamptz
);
alter table feedback_chip enable row level security; alter table feedback_chip force row level security;
create policy chip_read on feedback_chip for select using (deleted_at is null and studio_id in (select app.studio_ids()));
create policy chip_admin on feedback_chip for all using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
grant select, insert, update on feedback_chip to authenticated;
grant all on feedback_chip to service_role;

create or replace function app.ensure_chips(p_studio uuid) returns void
  language sql security definer set search_path = public, app, pg_temp as $$
  insert into feedback_chip (studio_id, kind, label, position)
  select p_studio, k, l, n from (values
    ('going_well', 'Great focus', 1), ('going_well', 'Lovely posture', 2), ('going_well', 'Brilliant timing', 3),
    ('going_well', 'Remembered the routine', 4), ('going_well', 'Big improvement', 5), ('going_well', 'Kind to others', 6),
    ('work_on', 'Pointed feet', 1), ('work_on', 'Listening to the music', 2), ('work_on', 'Practise at home', 3),
    ('work_on', 'Spotting in turns', 4), ('work_on', 'Using the whole space', 5), ('work_on', 'Confidence', 6)) v(k, l, n)
  where not exists (select 1 from feedback_chip c where c.studio_id = p_studio);
$$;
select app.ensure_chips(id) from studio;

-- Save a whole class's feedback at once. p_items: [{student_id, going_well:[..],
-- work_on:[..], note?, private_note?, skills?: [{skill_id, level}]}]. Drafts
-- unless p_share; a teacher can share later from the same screen.
create or replace function app.save_class_feedback(p_session uuid, p_items jsonb, p_share boolean default false)
  returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; it jsonb; sk jsonb; fid uuid; staff uuid; n int := 0; gw text; wo text;
begin
  select x.id, x.class_id, c.studio_id into cs from class_session x join class c on c.id = x.class_id where x.id = p_session;
  if cs.id is null or not (app.is_admin(cs.studio_id) or cs.class_id in (select app.teacher_class_ids())) then
    raise exception 'FORBIDDEN: not your class' using errcode = 'insufficient_privilege';
  end if;
  select id into staff from staff_member where user_id = auth.uid() and studio_id = cs.studio_id and deleted_at is null limit 1;
  for it in select * from jsonb_array_elements(p_items) loop
    if not exists (select 1 from enrolment e where e.class_id = cs.class_id and e.student_id = (it ->> 'student_id')::uuid and e.deleted_at is null)
       and not exists (select 1 from trial t where t.session_id = cs.id and t.student_id = (it ->> 'student_id')::uuid) then
      raise exception 'INVALID: a child in the list is not in this class' using errcode = 'check_violation';
    end if;
    gw := nullif(concat_ws('. ', nullif(array_to_string(array(select jsonb_array_elements_text(coalesce(it -> 'going_well', '[]'))), ', '), ''),
                                 nullif(btrim(it ->> 'note'), '')), '');
    wo := nullif(array_to_string(array(select jsonb_array_elements_text(coalesce(it -> 'work_on', '[]'))), ', '), '');
    if gw is null and wo is null and coalesce(jsonb_array_length(it -> 'skills'), 0) = 0 then continue; end if;
    -- One note per child per session: saving again updates the draft.
    select id into fid from feedback_note where session_id = cs.id and student_id = (it ->> 'student_id')::uuid and deleted_at is null;
    if fid is null then
      insert into feedback_note (studio_id, student_id, class_id, session_id, author_id, headline, going_well, work_on, private_note, shared_at)
      values (cs.studio_id, (it ->> 'student_id')::uuid, cs.class_id, cs.id, staff,
              (select name from class where id = cs.class_id), gw, wo, nullif(btrim(it ->> 'private_note'), ''),
              case when p_share then now() end)
      returning id into fid;
    else
      update feedback_note set going_well = gw, work_on = wo, private_note = nullif(btrim(it ->> 'private_note'), ''),
             shared_at = case when p_share then coalesce(shared_at, now()) else shared_at end, updated_at = now()
       where id = fid;
    end if;
    for sk in select * from jsonb_array_elements(coalesce(it -> 'skills', '[]')) loop
      perform app.record_skill((it ->> 'student_id')::uuid, (sk ->> 'skill_id')::uuid, (sk ->> 'level')::assessment_level, null, fid);
    end loop;
    n := n + 1;
  end loop;
  return n;
end $$;

create or replace function app.share_session_feedback(p_session uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; n int;
begin
  select x.id, x.class_id, c.studio_id into cs from class_session x join class c on c.id = x.class_id where x.id = p_session;
  if cs.id is null or not (app.is_admin(cs.studio_id) or cs.class_id in (select app.teacher_class_ids())) then
    raise exception 'FORBIDDEN: not your class' using errcode = 'insufficient_privilege';
  end if;
  update feedback_note set shared_at = now() where session_id = p_session and shared_at is null and deleted_at is null;
  get diagnostics n = row_count;
  return n;
end $$;

-- Families hear when feedback is shared with them.
create or replace function app.on_feedback_shared() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student;
begin
  if new.shared_at is not null and (tg_op = 'INSERT' or old.shared_at is null) then
    select * into s from student where id = new.student_id;
    if new.share_with_guardian then
      perform app.notify_family(s.family_id, 'feedback_published', 'Feedback for ' || s.first_name,
                                coalesce(left(new.going_well, 120), 'From ' || coalesce(new.headline, 'class')), '/family/feedback');
    end if;
    if new.share_with_student and s.user_id is not null and s.login_enabled then
      perform app.notify_user(s.studio_id, s.user_id, 'feedback_published', 'New feedback from your teacher',
                              coalesce(left(new.going_well, 120), ''), '/learn/feedback');
    end if;
  end if;
  return null;
end $$;
create trigger feedback_shared after insert or update of shared_at on feedback_note
  for each row execute function app.on_feedback_shared();

-- ── R-022 · Term reports ───────────────────────────────────────────────────
create table progress_report (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  student_id  uuid not null references student(id) on delete cascade,
  term_id     uuid not null references term(id) on delete cascade,
  class_id    uuid references class(id) on delete set null,
  summary     jsonb not null,          -- what the term's notes and skills say, assembled
  comment     text,                    -- the teacher's own words
  status      text not null default 'draft' check (status in ('draft', 'shared')),
  author_id   uuid references staff_member(id) on delete set null,
  shared_at   timestamptz,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz,
  unique (student_id, term_id, class_id)
);
alter table progress_report enable row level security; alter table progress_report force row level security;
create policy report_admin on progress_report for all using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
create policy report_teacher on progress_report for all
  using (deleted_at is null and app.has_role(studio_id, 'teacher') and student_id in (select app.teacher_student_ids()))
  with check (app.has_role(studio_id, 'teacher') and student_id in (select app.teacher_student_ids()));
create policy report_family_read on progress_report for select
  using (deleted_at is null and status = 'shared' and (student_id in (select app.guardian_student_ids()) or student_id = app.student_self_id()));
grant select, update on progress_report to authenticated;
grant all on progress_report to service_role;

-- Draft one report per child in a class for its term, from the term's shared
-- and unshared notes, chips and skill changes. Existing drafts are refreshed;
-- shared reports are left alone.
create or replace function app.draft_class_reports(p_class uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare c class; t term; s record; summary jsonb; staff uuid; n int := 0;
begin
  select * into c from class where id = p_class and deleted_at is null;
  if c.id is null or not (app.is_admin(c.studio_id) or c.id in (select app.teacher_class_ids())) then
    raise exception 'FORBIDDEN: not your class' using errcode = 'insufficient_privilege';
  end if;
  select * into t from term where id = c.term_id;
  select id into staff from staff_member where user_id = auth.uid() and studio_id = c.studio_id and deleted_at is null limit 1;
  for s in select st.* from enrolment e join student st on st.id = e.student_id and st.deleted_at is null
            where e.class_id = c.id and e.status = 'active' and e.deleted_at is null loop
    summary := jsonb_build_object(
      'attendance', (select jsonb_build_object('present', count(*) filter (where a.status in ('present', 'late')), 'of', count(*))
                       from attendance_record a join class_session cs on cs.id = a.session_id
                      where a.student_id = s.id and cs.class_id = c.id and a.deleted_at is null),
      'going_well', (select coalesce(jsonb_agg(distinct x), '[]') from feedback_note f,
                       lateral regexp_split_to_table(coalesce(f.going_well, ''), '[,.]\s*') x
                      where f.student_id = s.id and f.class_id = c.id and f.deleted_at is null and btrim(x) <> ''
                        and f.created_at >= t.starts_on),
      'work_on', (select coalesce(jsonb_agg(distinct x), '[]') from feedback_note f,
                    lateral regexp_split_to_table(coalesce(f.work_on, ''), ',\s*') x
                   where f.student_id = s.id and f.class_id = c.id and f.deleted_at is null and btrim(x) <> ''
                     and f.created_at >= t.starts_on),
      'skills', (select coalesce(jsonb_agg(jsonb_build_object('skill', k.skill, 'level', k.level, 'from', k.from_level) order by k.position), '[]')
                   from (select fs.name skill, fs.position,
                                (select a.level from skill_assessment a where a.student_id = s.id and a.skill_id = fs.id and a.deleted_at is null
                                  order by a.assessed_on desc, a.created_at desc limit 1) level,
                                (select a.level from skill_assessment a where a.student_id = s.id and a.skill_id = fs.id and a.deleted_at is null
                                    and a.assessed_on < t.starts_on order by a.assessed_on desc limit 1) from_level
                           from skill_framework f join framework_skill fs on fs.framework_id = f.id and fs.deleted_at is null
                          where f.dance_style_id = c.dance_style_id and f.deleted_at is null) k
                  where k.level is not null));
    insert into progress_report (studio_id, student_id, term_id, class_id, summary, author_id)
    values (c.studio_id, s.id, t.id, c.id, summary, staff)
    on conflict (student_id, term_id, class_id) do update set summary = excluded.summary, updated_at = now()
      where progress_report.status = 'draft';
    n := n + 1;
  end loop;
  return n;
end $$;

create or replace function app.share_reports(p_ids uuid[]) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r progress_report; n int := 0;
begin
  for r in select * from progress_report where id = any(p_ids) and status = 'draft' and deleted_at is null loop
    if not (app.is_admin(r.studio_id) or (app.has_role(r.studio_id, 'teacher') and r.student_id in (select app.teacher_student_ids()))) then
      raise exception 'FORBIDDEN: not your student' using errcode = 'insufficient_privilege';
    end if;
    update progress_report set status = 'shared', shared_at = now(), updated_at = now() where id = r.id;
    perform app.notify_family((select family_id from student where id = r.student_id), 'report_shared',
      'Term report for ' || (select first_name from student where id = r.student_id), coalesce(left(r.comment, 120), ''), '/family/feedback');
    n := n + 1;
  end loop;
  return n;
end $$;

-- ── R-024 · Goals ──────────────────────────────────────────────────────────
create table student_goal (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  student_id  uuid not null references student(id) on delete cascade,
  term_id     uuid references term(id) on delete set null,
  text        text not null check (length(btrim(text)) between 3 and 200),
  status      text not null default 'proposed' check (status in ('proposed', 'agreed', 'achieved', 'dropped')),
  proposed_by uuid references user_account(id) on delete set null,
  agreed_by   uuid references user_account(id) on delete set null,
  review_note text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz
);
alter table student_goal enable row level security; alter table student_goal force row level security;
create policy goal_staff on student_goal for all
  using (deleted_at is null and (app.is_admin(studio_id) or (app.has_role(studio_id, 'teacher') and student_id in (select app.teacher_student_ids()))))
  with check (app.is_admin(studio_id) or (app.has_role(studio_id, 'teacher') and student_id in (select app.teacher_student_ids())));
create policy goal_student on student_goal for select using (deleted_at is null and student_id = app.student_self_id());
create policy goal_student_propose on student_goal for insert
  with check (student_id = app.student_self_id() and status = 'proposed' and proposed_by = auth.uid());
create policy goal_family_read on student_goal for select
  using (deleted_at is null and status <> 'proposed' and student_id in (select app.guardian_student_ids()));
grant select, insert, update on student_goal to authenticated;
grant all on student_goal to service_role;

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
  return new;
end $$;
create trigger goal_stamp before insert or update on student_goal for each row execute function app.goal_stamp();

-- ── R-025 · Reflections ────────────────────────────────────────────────────
-- For students thirteen and over. Seen by the student and their teachers only
-- — not parents, not other students. A worrying reflection is something a
-- teacher acts on through safeguarding (0030), never by sharing it here.
create table student_reflection (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  student_id  uuid not null references student(id) on delete cascade,
  session_id  uuid references class_session(id) on delete set null,
  mood        smallint not null check (mood between 1 and 5),
  text        text check (text is null or length(text) <= 280),
  created_at  timestamptz not null default now(),
  deleted_at  timestamptz
);
alter table student_reflection enable row level security; alter table student_reflection force row level security;
create policy reflection_student on student_reflection for select using (deleted_at is null and student_id = app.student_self_id());
create policy reflection_teacher on student_reflection for select
  using (deleted_at is null and app.has_role(studio_id, 'teacher') and student_id in (select app.teacher_student_ids()));
grant select on student_reflection to authenticated;
grant all on student_reflection to service_role;

create or replace function app.add_reflection(p_session uuid, p_mood int, p_text text default null) returns uuid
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
  insert into student_reflection (studio_id, student_id, session_id, mood, text)
  values (s.studio_id, s.id, p_session, p_mood, nullif(btrim(p_text), '')) returning id into rid;
  return rid;
end $$;

-- ── R-026 · Milestones ─────────────────────────────────────────────────────
create table milestone (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  student_id  uuid not null references student(id) on delete cascade,
  kind        text not null,      -- first_class, classes_10, classes_25, …, one_year, first_show, exam
  title       text not null,
  reached_on  date not null default current_date,
  unique (student_id, kind)
);
alter table milestone enable row level security; alter table milestone force row level security;
create policy milestone_read on milestone for select using (
  app.is_admin(studio_id) or student_id = app.student_self_id() or student_id in (select app.guardian_student_ids())
  or (app.has_role(studio_id, 'teacher') and student_id in (select app.teacher_student_ids())));
grant select on milestone to authenticated;
grant all on milestone to service_role;

create or replace function app.award_milestone(p_student uuid, p_kind text, p_title text, p_on date default current_date) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; mid uuid;
begin
  select * into s from student where id = p_student;
  insert into milestone (studio_id, student_id, kind, title, reached_on) values (s.studio_id, s.id, p_kind, p_title, p_on)
  on conflict (student_id, kind) do nothing returning id into mid;
  if mid is not null and p_on >= current_date - 1 then
    perform app.notify_family(s.family_id, 'milestone', s.first_name || ': ' || p_title, 'Well done!', '/family/feedback');
    if s.user_id is not null and s.login_enabled then
      perform app.notify_user(s.studio_id, s.user_id, 'milestone', p_title, 'Well done!', '/learn');
    end if;
  end if;
end $$;

-- Counting classes attended. Absences never take anything away.
create or replace function app.on_attendance_milestone() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare n int; first_day date; d date;
begin
  if new.status not in ('present', 'late') or new.deleted_at is not null then return null; end if;
  -- Count up to and including this class, so a register entered late (or a
  -- history loaded in one go) still awards each milestone on the right day.
  select cs.starts_at::date into d from class_session cs where cs.id = new.session_id;
  select count(*), min(cs.starts_at::date) into n, first_day from attendance_record a join class_session cs on cs.id = a.session_id
   where a.student_id = new.student_id and a.status in ('present', 'late') and a.deleted_at is null
     and cs.starts_at <= (select starts_at from class_session where id = new.session_id);
  if n = 1 then perform app.award_milestone(new.student_id, 'first_class', 'First class', d); end if;
  if n in (10, 25, 50, 100, 200, 300, 500) then
    perform app.award_milestone(new.student_id, 'classes_' || n, n || ' classes', d);
  end if;
  if first_day <= d - interval '1 year' then
    perform app.award_milestone(new.student_id, 'one_year', 'One year of dancing', d);
  end if;
  return null;
end $$;
create trigger attendance_milestone after insert or update of status on attendance_record
  for each row execute function app.on_attendance_milestone();

-- Shows and exams, once they have happened.
create or replace function app.award_event_milestones(p_studio uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p record; n int := 0;
begin
  for p in select ep.student_id, e.kind, e.title, e.starts_at::date d from event_participant ep
             join studio_event e on e.id = ep.event_id and e.deleted_at is null and e.starts_at < now()
            where ep.studio_id = p_studio and ep.status = 'confirmed' and ep.deleted_at is null and e.kind in ('show', 'exam', 'competition')
            order by e.starts_at loop
    perform app.award_milestone(p.student_id, case p.kind when 'show' then 'first_show' when 'exam' then 'first_exam' else 'first_competition' end,
      case p.kind when 'show' then 'First show: ' when 'exam' then 'First exam: ' else 'First competition: ' end || p.title, p.d);
    n := n + 1;
  end loop;
  return n;
end $$;

-- New styles get a starting framework; new schools get the starting phrases.
create or replace function app.on_style_added() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin perform app.ensure_frameworks(new.studio_id); return null; end $$;
create trigger style_framework after insert on dance_style for each row execute function app.on_style_added();
create or replace function app.on_studio_chips() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin perform app.ensure_chips(new.id); return null; end $$;
create trigger studio_chips after insert on studio for each row execute function app.on_studio_chips();

-- ── R-023 · One timeline ───────────────────────────────────────────────────
-- Everything about a child's progress in date order. Security invoker: each
-- branch is filtered by the caller's own access, so a parent sees shared
-- feedback and never a draft, and a student never sees what was kept from them.
create or replace function app.student_timeline(p_student uuid)
  returns table (at timestamptz, kind text, title text, detail text, level text, previous text)
  language sql stable security invoker set search_path = public, app, pg_temp as $$
  select a.assessed_on::timestamptz, 'skill', a.skill, a.note, a.level::text,
         (select b.level::text from skill_assessment b where b.student_id = a.student_id and b.skill_id = a.skill_id and b.deleted_at is null
            and (b.assessed_on, b.created_at) < (a.assessed_on, a.created_at) order by b.assessed_on desc, b.created_at desc limit 1)
    from skill_assessment a where a.student_id = p_student and a.deleted_at is null
  union all
  select coalesce(f.shared_at, f.created_at), 'feedback', coalesce(f.headline, 'Feedback'),
         concat_ws(' · ', nullif(f.going_well, ''), case when f.work_on is not null then 'Next: ' || f.work_on end), null, null
    from feedback_note f where f.student_id = p_student and f.deleted_at is null
  union all
  select m.reached_on::timestamptz, 'milestone', m.title, null, null, null from milestone m where m.student_id = p_student
  union all
  select g.updated_at, 'goal', g.text, g.status, null, null from student_goal g where g.student_id = p_student and g.deleted_at is null
  union all
  select r.shared_at, 'report', 'Term report', r.comment, null, null from progress_report r
   where r.student_id = p_student and r.deleted_at is null and r.status = 'shared'
  order by 1 desc;
$$;

-- Soft delete now covers the progress settings too (RLS hides a deleted row
-- from its own update, so removal goes through this checked function).
create or replace function app.soft_delete(p_table text, p_id uuid)
  returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  sid uuid;
  allowed constant text[] := array[
    'family','guardian','student','emergency_contact','consent_record','medical_record',
    'location','room','staff_member','term','term_break','dance_style','level',
    'class','class_session','enrolment','trial','waitlist_entry','enquiry',
    'invoice','invoice_item','communication','communication_template','notification',
    'skill_framework','framework_skill','feedback_chip'];
begin
  if not (p_table = any(allowed)) then
    raise exception 'SOFT_DELETE_UNSUPPORTED: %', p_table using errcode = 'feature_not_supported';
  end if;

  execute format('select studio_id from %I where id = $1 and deleted_at is null', p_table)
    into sid using p_id;
  if sid is null then return false; end if;         -- absent or already deleted

  if not app.is_admin(sid) then
    raise exception 'FORBIDDEN: soft delete requires owner or admin' using errcode = 'insufficient_privilege';
  end if;

  execute format('update %I set deleted_at = now() where id = $1', p_table) using p_id;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'soft_delete', p_table, p_id, 'soft deleted');
  return true;
end $$;

revoke all on function app.ensure_frameworks(uuid), app.ensure_chips(uuid), app.award_milestone(uuid, text, text, date),
  app.award_event_milestones(uuid) from public;
grant execute on function app.ensure_frameworks(uuid), app.ensure_chips(uuid), app.award_event_milestones(uuid) to service_role;
grant execute on function app.record_skill(uuid, uuid, assessment_level, text, uuid), app.student_skills(uuid),
  app.save_class_feedback(uuid, jsonb, boolean), app.share_session_feedback(uuid), app.draft_class_reports(uuid),
  app.share_reports(uuid[]), app.add_reflection(uuid, int, text), app.student_timeline(uuid) to authenticated;

-- ── 0030_safeguarding.sql ─────────────────────────────────────────────────
-- ============================================================================
-- 0030 · Safeguarding concerns, staff checks and leaver retention
--        (R-033, R-035, R-041)
-- ============================================================================

-- ── R-033 · Safeguarding concern log ───────────────────────────────────────
-- Any member of staff can raise a concern. Only the owner and the school's
-- Designated Safeguarding Lead can read the log, and every time they do it is
-- recorded. The tables have no read policy at all: the only way in is through
-- the functions below, which check who is asking and write the access log.
alter table studio add column dsl_user_id uuid references user_account(id) on delete set null;

create table safeguarding_concern (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  student_id  uuid references student(id) on delete set null,
  raised_by   uuid references user_account(id) on delete set null,
  category    text not null check (category in ('wellbeing', 'injury', 'disclosure', 'behaviour', 'attendance', 'online', 'other')),
  summary     text not null check (length(btrim(summary)) >= 10),
  immediate_risk boolean not null default false,
  status      text not null default 'open' check (status in ('open', 'monitoring', 'referred', 'closed')),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create table safeguarding_action (
  id          uuid primary key default gen_random_uuid(),
  concern_id  uuid not null references safeguarding_concern(id) on delete cascade,
  by_user     uuid references user_account(id) on delete set null,
  note        text not null,
  status_to   text,
  at          timestamptz not null default now()
);
create table safeguarding_access (
  id          bigserial primary key,
  studio_id   uuid not null references studio(id) on delete cascade,
  user_id     uuid references user_account(id) on delete set null,
  concern_id  uuid references safeguarding_concern(id) on delete cascade,
  what        text not null,
  at          timestamptz not null default now()
);
alter table safeguarding_concern enable row level security; alter table safeguarding_concern force row level security;
alter table safeguarding_action  enable row level security; alter table safeguarding_action  force row level security;
alter table safeguarding_access  enable row level security; alter table safeguarding_access  force row level security;
grant all on safeguarding_concern, safeguarding_action, safeguarding_access to service_role;

create or replace function app.is_safeguarding_lead(p_studio uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select auth.uid() is not null and (app.has_role(p_studio, 'owner')
    or exists (select 1 from studio s where s.id = p_studio and s.dsl_user_id = auth.uid() and app.is_staff(p_studio)));
$$;

create or replace function app.raise_concern(p_student uuid, p_category text, p_summary text, p_immediate boolean default false)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; cid uuid; u uuid;
begin
  select studio_id into sid from student where id = p_student and deleted_at is null;
  if sid is null or not app.is_staff(sid) then
    raise exception 'FORBIDDEN: staff raise concerns about children at their school' using errcode = 'insufficient_privilege';
  end if;
  insert into safeguarding_concern (studio_id, student_id, raised_by, category, summary, immediate_risk)
  values (sid, p_student, auth.uid(), p_category, btrim(p_summary), coalesce(p_immediate, false)) returning id into cid;
  -- The lead and the owner hear at once; the notification names no child.
  for u in select distinct x from (select s.dsl_user_id x from studio s where s.id = sid
                                   union select m.user_id from membership m where m.studio_id = sid and m.role = 'owner' and m.deleted_at is null) y
            where x is not null loop
    perform app.notify_user(sid, u, 'safeguarding', case when p_immediate then 'URGENT safeguarding concern raised' else 'Safeguarding concern raised' end,
                            'Open the safeguarding log to read it.', '/safeguarding');
  end loop;
  return cid;
end $$;

create or replace function app.safeguarding_log(p_studio uuid)
  returns table (id uuid, student_name text, category text, summary text, immediate_risk boolean, status text,
                 raised_by text, created_at timestamptz, actions int)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_safeguarding_lead(p_studio) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner can read concerns' using errcode = 'insufficient_privilege';
  end if;
  insert into safeguarding_access (studio_id, user_id, what) values (p_studio, auth.uid(), 'viewed the log');
  return query
  select c.id, s.first_name || ' ' || s.last_name, c.category, c.summary, c.immediate_risk, c.status,
         coalesce(u.full_name, 'Unknown'), c.created_at, (select count(*)::int from safeguarding_action a where a.concern_id = c.id)
    from safeguarding_concern c left join student s on s.id = c.student_id left join user_account u on u.id = c.raised_by
   where c.studio_id = p_studio order by (c.status = 'closed'), c.immediate_risk desc, c.created_at desc;
end $$;

create or replace function app.safeguarding_actions(p_concern uuid)
  returns table (note text, status_to text, by_name text, at timestamptz)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select studio_id into sid from safeguarding_concern where id = p_concern;
  if sid is null or not app.is_safeguarding_lead(sid) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner can read concerns' using errcode = 'insufficient_privilege';
  end if;
  insert into safeguarding_access (studio_id, user_id, concern_id, what) values (sid, auth.uid(), p_concern, 'opened a concern');
  return query select a.note, a.status_to, coalesce(u.full_name, 'Unknown'), a.at
    from safeguarding_action a left join user_account u on u.id = a.by_user where a.concern_id = p_concern order by a.at;
end $$;

create or replace function app.safeguarding_act(p_concern uuid, p_note text, p_status text default null) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select studio_id into sid from safeguarding_concern where id = p_concern;
  if sid is null or not app.is_safeguarding_lead(sid) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner act on concerns' using errcode = 'insufficient_privilege';
  end if;
  if coalesce(btrim(p_note), '') = '' then raise exception 'INVALID: record what was done' using errcode = 'check_violation'; end if;
  insert into safeguarding_action (concern_id, by_user, note, status_to) values (p_concern, auth.uid(), btrim(p_note), p_status);
  if p_status is not null then update safeguarding_concern set status = p_status, updated_at = now() where id = p_concern; end if;
  insert into safeguarding_access (studio_id, user_id, concern_id, what) values (sid, auth.uid(), p_concern, 'recorded an action');
end $$;

create or replace function app.safeguarding_access_log(p_studio uuid)
  returns table (who text, what text, concern uuid, at timestamptz)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.has_role(p_studio, 'owner') then
    raise exception 'FORBIDDEN: only the owner reviews who has read the log' using errcode = 'insufficient_privilege';
  end if;
  return query select coalesce(u.full_name, 'Unknown'), a.what, a.concern_id, a.at from safeguarding_access a
    left join user_account u on u.id = a.user_id where a.studio_id = p_studio order by a.at desc limit 200;
end $$;

create or replace function app.set_safeguarding_lead(p_user uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select m.studio_id into sid from membership m where m.user_id = auth.uid() and m.role = 'owner' and m.deleted_at is null limit 1;
  if sid is null then raise exception 'FORBIDDEN: only the owner names the safeguarding lead' using errcode = 'insufficient_privilege'; end if;
  if p_user is not null and not exists (select 1 from membership m where m.user_id = p_user and m.studio_id = sid
                                          and m.role in ('owner', 'admin', 'teacher') and m.deleted_at is null) then
    raise exception 'INVALID: the lead must be a member of staff' using errcode = 'check_violation';
  end if;
  update studio set dsl_user_id = p_user, updated_at = now() where id = sid;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'update', 'studio', sid, 'Safeguarding lead changed');
end $$;

-- ── R-035 · Staff checks ───────────────────────────────────────────────────
-- DBS, safeguarding training and first aid, with expiry dates. Owner only: a
-- certificate number is sensitive. The owner hears 30 days before anything
-- runs out, once per check.
create table staff_check (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  staff_id    uuid not null references staff_member(id) on delete cascade,
  kind        text not null check (kind in ('dbs', 'safeguarding_training', 'first_aid', 'other')),
  reference   text,
  checked_on  date not null,
  expires_on  date,
  note        text,
  reminded_at timestamptz,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz,
  check (expires_on is null or expires_on >= checked_on)
);
alter table staff_check enable row level security; alter table staff_check force row level security;
create policy staff_check_owner on staff_check for all
  using (deleted_at is null and app.has_role(studio_id, 'owner')) with check (app.has_role(studio_id, 'owner'));
grant select, insert, update on staff_check to authenticated;
grant all on staff_check to service_role;

create or replace function app.staff_check_stamp() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  select studio_id into new.studio_id from staff_member where id = new.staff_id;
  if tg_op = 'UPDATE' and new.expires_on is distinct from old.expires_on then new.reminded_at := null; end if;
  return new;
end $$;
create trigger staff_check_stamp before insert or update on staff_check for each row execute function app.staff_check_stamp();

-- Called by the office's open app (and by the scheduler, once hosted).
create or replace function app.remind_staff_checks(p_studio uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare c record; n int := 0; u uuid;
begin
  if auth.uid() is not null and not app.is_staff(p_studio) then return 0; end if;
  for c in select k.*, sm.display_name from staff_check k join staff_member sm on sm.id = k.staff_id and sm.deleted_at is null and sm.status = 'active'
            where k.studio_id = p_studio and k.deleted_at is null and k.reminded_at is null
              and k.expires_on is not null and k.expires_on <= current_date + 30
              and not exists (select 1 from staff_check newer where newer.staff_id = k.staff_id and newer.kind = k.kind
                                and newer.deleted_at is null and newer.checked_on > k.checked_on) loop
    for u in select m.user_id from membership m where m.studio_id = p_studio and m.role = 'owner' and m.deleted_at is null loop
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

-- ── R-041 · Keeping leavers' data only as long as needed ───────────────────
-- A leaver is a child with no live enrolment, waiting-list place or trial,
-- whose last class ended some time ago. Periods are per school, with
-- defaults to confirm with the school's own adviser:
--   medical record deleted          12 months after leaving
--   child's details anonymised      36 months after leaving
--   family financial records kept   72 months (six years) after the last invoice
create table retention_policy (
  studio_id         uuid primary key references studio(id) on delete cascade,
  medical_months    smallint not null default 12 check (medical_months between 1 and 120),
  personal_months   smallint not null default 36 check (personal_months between 6 and 240),
  financial_months  smallint not null default 72 check (financial_months between 12 and 240),
  last_run_at       timestamptz,
  updated_at        timestamptz not null default now()
);
alter table retention_policy enable row level security; alter table retention_policy force row level security;
create policy retention_owner on retention_policy for all
  using (app.has_role(studio_id, 'owner')) with check (app.has_role(studio_id, 'owner'));
create policy retention_admin_read on retention_policy for select using (app.is_admin(studio_id));
grant select, insert, update on retention_policy to authenticated;
grant all on retention_policy to service_role;
insert into retention_policy (studio_id) select id from studio on conflict do nothing;
create or replace function app.on_studio_retention() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin insert into retention_policy (studio_id) values (new.id) on conflict do nothing; return null; end $$;
create trigger studio_retention after insert on studio for each row execute function app.on_studio_retention();

create or replace function app.leaver_since(p_student uuid) returns date
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select case when exists (select 1 from enrolment e where e.student_id = p_student and e.status = 'active' and e.deleted_at is null)
                or exists (select 1 from waitlist_entry w where w.student_id = p_student and w.status in ('waiting', 'offered') and w.deleted_at is null)
                or exists (select 1 from trial t where t.student_id = p_student and t.status in ('booked', 'requested') and t.deleted_at is null)
              then null
              else coalesce((select max(coalesce(e.ended_on, e.updated_at::date)) from enrolment e where e.student_id = p_student),
                            (select max(t.created_at::date) from trial t where t.student_id = p_student),
                            (select created_at::date from student where id = p_student)) end;
$$;

-- What a run would do (p_apply = false), or does it. Each step is audited.
create or replace function app.apply_retention(p_studio uuid, p_apply boolean default false)
  returns table (step text, student_id uuid, who text, left_on date)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare pol retention_policy; r record;
begin
  if not app.has_role(p_studio, 'owner') then
    raise exception 'FORBIDDEN: only the owner runs data retention' using errcode = 'insufficient_privilege';
  end if;
  select * into pol from retention_policy where studio_id = p_studio;
  for r in select s.id, s.first_name || ' ' || s.last_name as who, app.leaver_since(s.id) as since,
                  exists (select 1 from medical_record m where m.student_id = s.id and m.deleted_at is null) as has_medical,
                  s.first_name = 'Former' as anonymised
             from student s where s.studio_id = p_studio and s.deleted_at is null loop
    continue when r.since is null;
    if r.has_medical and r.since < current_date - make_interval(months => pol.medical_months) then
      step := 'medical'; student_id := r.id; who := r.who; left_on := r.since; return next;
      if p_apply then
        delete from medical_record where medical_record.student_id = r.id;
        insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
        values (p_studio, auth.uid(), 'retention', 'medical_record', r.id, 'Medical record deleted: left ' || r.since);
      end if;
    end if;
    if not r.anonymised and r.since < current_date - make_interval(months => pol.personal_months) then
      step := 'anonymise'; student_id := r.id; who := r.who; left_on := r.since; return next;
      if p_apply then
        delete from emergency_contact where emergency_contact.student_id = r.id;
        delete from consent_record where consent_record.student_id = r.id;
        delete from student_reflection where student_reflection.student_id = r.id;
        update feedback_note set private_note = null, going_well = null, work_on = null where feedback_note.student_id = r.id;
        update student set first_name = 'Former', last_name = 'student',
               date_of_birth = make_date(extract(year from date_of_birth)::int, 1, 1), user_id = null, login_enabled = false,
               updated_at = now() where id = r.id;
        insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
        values (p_studio, auth.uid(), 'retention', 'student', r.id, 'Details anonymised: left ' || r.since);
      end if;
    end if;
  end loop;
  if p_apply then update retention_policy set last_run_at = now() where studio_id = p_studio; end if;
end $$;

revoke all on function app.is_safeguarding_lead(uuid), app.raise_concern(uuid, text, text, boolean), app.safeguarding_log(uuid),
  app.safeguarding_actions(uuid), app.safeguarding_act(uuid, text, text), app.safeguarding_access_log(uuid),
  app.set_safeguarding_lead(uuid), app.remind_staff_checks(uuid), app.leaver_since(uuid), app.apply_retention(uuid, boolean) from public;
grant execute on function app.is_safeguarding_lead(uuid), app.raise_concern(uuid, text, text, boolean), app.safeguarding_log(uuid),
  app.safeguarding_actions(uuid), app.safeguarding_act(uuid, text, text), app.safeguarding_access_log(uuid),
  app.set_safeguarding_lead(uuid), app.remind_staff_checks(uuid), app.apply_retention(uuid, boolean) to authenticated;

-- ── 0031_events.sql ───────────────────────────────────────────────────────
-- ============================================================================
-- 0031 · Shows and events, run from the office (R-015)
-- ----------------------------------------------------------------------------
-- The office creates a show (or exam, competition, workshop), invites whole
-- classes, and families accept or decline. Rehearsals hang off the show and
-- appear in families' and teachers' diaries. Routines give the running order,
-- with a costume note and who dances in each. Chaperones are listed against
-- the event. Fees are billed in one step to every confirmed dancer's family,
-- once each.
-- ============================================================================

alter table studio_event add column parent_event_id uuid references studio_event(id) on delete cascade;
alter table event_participant add column invited_class_id uuid references class(id) on delete set null;
alter table invoice_item add column event_id uuid references studio_event(id) on delete set null;

create table event_routine (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  event_id    uuid not null references studio_event(id) on delete cascade,
  class_id    uuid references class(id) on delete set null,
  title       text not null,
  position    smallint not null default 0,
  costume     text,
  music       text,
  notes       text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz
);
create table routine_dancer (
  routine_id  uuid not null references event_routine(id) on delete cascade,
  student_id  uuid not null references student(id) on delete cascade,
  primary key (routine_id, student_id)
);
create table event_chaperone (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  event_id    uuid not null references studio_event(id) on delete cascade,
  name        text not null,
  phone       text,
  role        text,
  checked     boolean not null default false,     -- DBS or equivalent seen by the office
  created_at  timestamptz not null default now(),
  deleted_at  timestamptz
);

alter table event_routine enable row level security;   alter table event_routine force row level security;
alter table routine_dancer enable row level security;  alter table routine_dancer force row level security;
alter table event_chaperone enable row level security; alter table event_chaperone force row level security;

create policy routine_admin on event_routine for all using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
create policy routine_read on event_routine for select using (deleted_at is null and studio_id in (select app.studio_ids())
  and exists (select 1 from studio_event e where e.id = event_id and e.deleted_at is null and (e.status = 'published' or app.is_staff(e.studio_id))));
create policy dancer_admin on routine_dancer for all
  using (exists (select 1 from event_routine r where r.id = routine_id and app.is_admin(r.studio_id)))
  with check (exists (select 1 from event_routine r where r.id = routine_id and app.is_admin(r.studio_id)));
create policy dancer_read on routine_dancer for select
  using (student_id in (select app.guardian_student_ids()) or student_id = app.student_self_id()
         or exists (select 1 from event_routine r where r.id = routine_id and app.is_staff(r.studio_id)));
-- Chaperone phone numbers are for the office and the teachers on the day.
create policy chaperone_staff on event_chaperone for select using (deleted_at is null and app.is_staff(studio_id));
create policy chaperone_admin on event_chaperone for all using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));

grant select, insert, update, delete on event_routine, routine_dancer, event_chaperone to authenticated;
grant all on event_routine, routine_dancer, event_chaperone to service_role;

create or replace function app.stamp_event_child() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin select studio_id into new.studio_id from studio_event where id = new.event_id; return new; end $$;
create trigger routine_stamp before insert on event_routine for each row execute function app.stamp_event_child();
create trigger chaperone_stamp before insert on event_chaperone for each row execute function app.stamp_event_child();

-- Invite whole classes. Families are told; each child appears as "invited".
create or replace function app.invite_classes(p_event uuid, p_classes uuid[]) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare ev studio_event; n int := 0; r record; fam uuid;
begin
  select * into ev from studio_event where id = p_event and deleted_at is null;
  perform app.require_admin(ev.studio_id);
  for r in select distinct on (e.student_id) e.student_id, e.class_id, s.family_id, s.first_name
             from enrolment e join student s on s.id = e.student_id and s.deleted_at is null
            where e.class_id = any(p_classes) and e.status = 'active' and e.deleted_at is null
              and exists (select 1 from class c where c.id = e.class_id and c.studio_id = ev.studio_id) loop
    insert into event_participant (studio_id, event_id, student_id, status, invited_class_id, decided_by, decided_at)
    values (ev.studio_id, ev.id, r.student_id, 'invited', r.class_id, auth.uid(), now())
    on conflict (event_id, student_id) do nothing;
    if found then
      n := n + 1;
      perform app.notify_family(r.family_id, 'event_invite', r.first_name || ' is invited: ' || ev.title,
        to_char(ev.starts_at, 'FMDay DD Month') || coalesce(' · ' || ev.venue, ''), '/family/events');
    end if;
  end loop;
  return n;
end $$;

-- A family answers an invitation.
create or replace function app.answer_invitation(p_participant uuid, p_yes boolean) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p event_participant;
begin
  select * into p from event_participant where id = p_participant and deleted_at is null;
  if p.id is null or p.student_id not in (select app.guardian_student_ids()) then
    raise exception 'FORBIDDEN: not your child' using errcode = 'insufficient_privilege';
  end if;
  if p.status <> 'invited' then raise exception 'INVALID: that invitation has already been answered' using errcode = 'check_violation'; end if;
  update event_participant set status = case when p_yes then 'confirmed' else 'declined' end::participant_status,
         decided_at = now(), updated_at = now() where id = p.id;
  return case when p_yes then 'confirmed' else 'declined' end;
end $$;

-- Bill every confirmed dancer's family the event fee, once.
create or replace function app.bill_event(p_event uuid, p_due date default null) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare ev studio_event; f record; inv uuid; n int := 0;
begin
  select * into ev from studio_event where id = p_event and deleted_at is null;
  perform app.require_admin(ev.studio_id);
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

-- Rehearsals in the diary: a family sees those of shows their child is in;
-- a teacher those of shows their classes are invited to.
create or replace function app.my_rehearsals(p_from timestamptz, p_to timestamptz)
  returns table (id uuid, title text, show_title text, starts_at timestamptz, ends_at timestamptz, venue text, child text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select r.id, r.title, sh.title, r.starts_at, r.ends_at, coalesce(r.venue, sh.venue),
         (select string_agg(distinct s.first_name, ' & ') from event_participant p join student s on s.id = p.student_id
           where p.event_id = sh.id and p.status = 'confirmed' and p.deleted_at is null and s.id in (select app.guardian_student_ids()))
    from studio_event r join studio_event sh on sh.id = r.parent_event_id and sh.deleted_at is null
   where r.deleted_at is null and r.status = 'published' and r.starts_at >= p_from and r.starts_at < p_to
     and (exists (select 1 from event_participant p where p.event_id = sh.id and p.status = 'confirmed' and p.deleted_at is null
                   and (p.student_id in (select app.guardian_student_ids()) or p.student_id = app.student_self_id()))
       or exists (select 1 from event_participant p where p.event_id = sh.id and p.invited_class_id in (select app.teacher_class_ids()))
       or app.is_admin(r.studio_id))
   order by r.starts_at;
$$;

revoke all on function app.invite_classes(uuid, uuid[]), app.answer_invitation(uuid, boolean), app.bill_event(uuid, date),
  app.my_rehearsals(timestamptz, timestamptz) from public;
grant execute on function app.invite_classes(uuid, uuid[]), app.answer_invitation(uuid, boolean), app.bill_event(uuid, date),
  app.my_rehearsals(timestamptz, timestamptz) to authenticated;

-- ── 0032_school_switch.sql ────────────────────────────────────────────────
-- ============================================================================
-- 0032 · People in more than one school (R-031)
-- ----------------------------------------------------------------------------
-- A teacher who works at two schools, or a parent with children at two, uses
-- one login. The app sends which school they are looking at; every access
-- helper then narrows to it, so no screen can mix one school's data into
-- another's — however a query is written.
--
-- This is a filter, never a grant: app.in_scope() can only ever remove
-- schools from what a person may already see. Sending another school's id
-- simply shows nothing, because the person has no membership there.
-- In production the selection travels as the x-barre-studio request header.
-- ============================================================================

create or replace function app.selected_studio() returns uuid
  language plpgsql stable as $$
declare v text;
begin
  v := coalesce(auth.jwt() ->> 'studio',
                nullif(current_setting('request.headers', true), '')::json ->> 'x-barre-studio');
  if v is null or v = '' then return null; end if;
  return v::uuid;
exception when others then return null;
end $$;

create or replace function app.in_scope(p_studio uuid) returns boolean
  language sql stable as $$ select app.selected_studio() is null or app.selected_studio() = p_studio $$;

create or replace function app.memberships()
  returns table (studio_id uuid, role app_role)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select m.studio_id, m.role
    from membership m
   where m.user_id = auth.uid() and m.deleted_at is null and app.studio_writable(m.studio_id) and app.in_scope(m.studio_id)
  union
  select app.support_studio_id(), 'admin'::app_role
   where app.support_studio_id() is not null
$$;

create or replace function app.guardian_family_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select g.family_id from guardian g
   where g.user_id = auth.uid() and g.deleted_at is null and app.studio_writable(g.studio_id) and app.in_scope(g.studio_id)
$$;

create or replace function app.teacher_class_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select c.id from class c
    join staff_member s on s.id in (c.teacher_id, c.assistant_id)
   where s.user_id = auth.uid() and s.deleted_at is null and c.deleted_at is null
     and app.studio_writable(c.studio_id) and app.in_scope(c.studio_id)
  union
  select cs.class_id from class_session cs
    join staff_member s on s.id = cs.teacher_id
   where s.user_id = auth.uid() and s.deleted_at is null and cs.deleted_at is null
     and cs.status <> 'cancelled'
     and cs.starts_at between now() - interval '2 days' and now() + interval '14 days'
     and app.studio_writable(cs.studio_id) and app.in_scope(cs.studio_id)
$$;

create or replace function app.student_self_id() returns uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.id from student s
   where s.user_id = auth.uid() and s.login_enabled and s.deleted_at is null
     and app.studio_writable(s.studio_id) and app.in_scope(s.studio_id)
   limit 1
$$;

-- Every school a person belongs to, whatever is selected: for the switcher.
create or replace function app.my_schools()
  returns table (studio_id uuid, name text, logo_url text, brand_colour text, roles text[], since timestamptz)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.id, s.name, s.logo_url, s.brand_colour, array_agg(distinct r order by r), min(x.since)
    from (select m.studio_id, m.role::text r, m.created_at since from membership m where m.user_id = auth.uid() and m.deleted_at is null
          union select g.studio_id, 'guardian', g.created_at from guardian g where g.user_id = auth.uid() and g.deleted_at is null
          union select st.studio_id, 'student', st.created_at from student st where st.user_id = auth.uid() and st.login_enabled and st.deleted_at is null) x
    join studio s on s.id = x.studio_id and s.deleted_at is null and app.studio_writable(s.id)
   group by s.id order by min(x.since), s.name;
$$;
grant execute on function app.my_schools(), app.selected_studio(), app.in_scope(uuid) to authenticated;

-- ── 0033_dropin_credit.sql ────────────────────────────────────────────────
-- ============================================================================
-- 0033 · Drop-in classes, class packs, adult learners (R-034), and credit
--        when the school cancels a class
-- ----------------------------------------------------------------------------
-- Pay-as-you-go classes ('drop_in' pricing) are booked a session at a time.
-- A booking is paid from a class pack if the dancer has one with classes
-- left, otherwise it is invoiced at the class price. Card payment for those
-- invoices arrives through the payments module once it is connected
-- (docs/PAYMENTS.md); until then the family pays on their account.
--
-- An adult learner is simply a family whose dancer is the parent: the same
-- screens serve them, and the public page lets an adult book for themselves.
-- ============================================================================

create or replace function app.allocate_account_credit_internal(p_family uuid) returns bigint
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  sid uuid; avail bigint; inv record; take bigint; total bigint := 0;
begin
  select studio_id into sid from family where id = p_family and deleted_at is null;
  avail := app.family_available_credit(p_family);
  for inv in
    select id, total_minor - paid_minor as owed from invoice
     where family_id = p_family and deleted_at is null
       and status in ('issued', 'part_paid', 'refunded') and total_minor > paid_minor
     order by due_on nulls last, issued_on, number
  loop
    exit when avail <= 0;
    take := least(avail, inv.owed);
    insert into payment (studio_id, family_id, invoice_id, amount_minor, method,
                         provider, succeeded_at, note, recorded_by)
    values (sid, p_family, inv.id, take, 'account', 'ledger', now(),
            'Credit on account applied', auth.uid());
    avail := avail - take; total := total + take;
  end loop;
  return total;
end $$;
revoke all on function app.allocate_account_credit_internal(uuid) from public, authenticated, anon;

-- Invoices raised by the system on a family's behalf (a drop-in, a pack):
-- the same as app.create_invoice without the office check. Never granted to
-- users; only callable from the checked functions below.
create or replace function app.create_invoice_internal(
  p_family uuid, p_items jsonb, p_due date default null, p_note text default null,
  p_discount_minor bigint default 0, p_issue boolean default true, p_term uuid default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  sid uuid; inv uuid; num text; it jsonb; n int := 0;
begin
  select studio_id into sid from family where id = p_family and deleted_at is null;

  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'INVALID: an invoice needs at least one line' using errcode = 'check_violation';
  end if;
  if coalesce(p_discount_minor, 0) < 0 then
    raise exception 'INVALID: a discount cannot be negative' using errcode = 'check_violation';
  end if;

  -- Sequential per studio. The advisory lock stops two people raising
  -- invoices at the same moment from being handed the same number.
  perform pg_advisory_xact_lock(hashtext('invoice-number:' || sid::text));
  select 'INV-' || lpad((coalesce(max(nullif(regexp_replace(number, '\D', '', 'g'), '')::int), 1000) + 1)::text, 4, '0')
    into num from invoice where studio_id = sid;

  insert into invoice (studio_id, family_id, term_id, number, status, issued_on, due_on,
                       discount_minor, note, created_by)
  values (sid, p_family, p_term, num, case when p_issue then 'issued' else 'draft' end::invoice_status,
          case when p_issue then current_date end,
          coalesce(p_due, current_date + 14), coalesce(p_discount_minor, 0),
          nullif(btrim(p_note), ''), auth.uid())
  returning id into inv;

  for it in select * from jsonb_array_elements(p_items) loop
    n := n + 1;
    if coalesce(btrim(it->>'description'), '') = '' then
      raise exception 'INVALID: line % needs a description', n using errcode = 'check_violation';
    end if;
    -- A line about a child must be about a child in this family.
    if it->>'student_id' is not null and not exists (
         select 1 from student s where s.id = (it->>'student_id')::uuid
            and s.family_id = p_family and s.deleted_at is null) then
      raise exception 'INVALID: line % names a student outside this family', n
        using errcode = 'check_violation';
    end if;
    insert into invoice_item (studio_id, invoice_id, student_id, class_id, kind, description,
                              quantity, unit_minor, discount_minor)
    values (sid, inv, (it->>'student_id')::uuid, (it->>'class_id')::uuid,
            coalesce(it->>'kind', 'other')::charge_kind, btrim(it->>'description'),
            coalesce((it->>'quantity')::numeric, 1), (it->>'unit_minor')::int,
            coalesce((it->>'discount_minor')::int, 0));
  end loop;

  if exists (select 1 from invoice_item where invoice_id = inv and total_minor < 0) then
    raise exception 'INVALID: a line discount is larger than the line' using errcode = 'check_violation';
  end if;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'create', 'invoice', inv, num);

  if p_issue then perform app.allocate_account_credit_internal(p_family); end if;
  return inv;
end $$;
revoke all on function app.create_invoice_internal(uuid, jsonb, date, text, bigint, boolean, uuid) from public, authenticated, anon;

-- ── Packs ──────────────────────────────────────────────────────────────────
create table class_pack (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  name        text not null,
  classes     smallint not null check (classes between 1 and 100),
  price_minor integer not null check (price_minor >= 0),
  valid_days  smallint not null default 90 check (valid_days between 7 and 730),
  active      boolean not null default true,
  created_at  timestamptz not null default now(),
  deleted_at  timestamptz
);
create table pack_purchase (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  pack_id     uuid not null references class_pack(id) on delete restrict,
  family_id   uuid not null references family(id) on delete cascade,
  student_id  uuid not null references student(id) on delete cascade,
  remaining   smallint not null check (remaining >= 0),
  expires_on  date not null,
  invoice_id  uuid references invoice(id) on delete set null,
  created_at  timestamptz not null default now()
);
create table drop_in_booking (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  session_id  uuid not null references class_session(id) on delete cascade,
  student_id  uuid not null references student(id) on delete cascade,
  status      text not null default 'booked' check (status in ('booked', 'cancelled')),
  pack_purchase_id uuid references pack_purchase(id) on delete set null,
  invoice_id  uuid references invoice(id) on delete set null,
  price_minor integer not null default 0,
  booked_by   uuid references user_account(id) on delete set null,
  created_at  timestamptz not null default now(),
  cancelled_at timestamptz
);
create unique index drop_in_once on drop_in_booking (session_id, student_id) where status = 'booked';

alter table class_pack enable row level security;      alter table class_pack force row level security;
alter table pack_purchase enable row level security;   alter table pack_purchase force row level security;
alter table drop_in_booking enable row level security; alter table drop_in_booking force row level security;
create policy pack_read on class_pack for select using (deleted_at is null and studio_id in (select app.studio_ids()));
create policy pack_admin on class_pack for all using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
create policy purchase_read on pack_purchase for select
  using (app.is_admin(studio_id) or family_id in (select app.guardian_family_ids()));
create policy dropin_read on drop_in_booking for select
  using (app.is_admin(studio_id) or student_id in (select app.guardian_student_ids())
         or (app.has_role(studio_id, 'teacher') and session_id in (select id from class_session where class_id in (select app.teacher_class_ids()))));
grant select, insert, update on class_pack to authenticated;
grant select on pack_purchase, drop_in_booking to authenticated;
grant all on class_pack, pack_purchase, drop_in_booking to service_role;

-- Teachers see drop-in dancers in their classes, as they do trialists.
create or replace function app.teacher_student_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select e.student_id from enrolment e
   where e.class_id in (select app.teacher_class_ids()) and e.status = 'active' and e.deleted_at is null
  union
  select t.student_id from trial t
   where t.class_id in (select app.teacher_class_ids()) and t.student_id is not null and t.deleted_at is null
     and t.status in ('booked', 'attended')
  union
  select d.student_id from drop_in_booking d join class_session cs on cs.id = d.session_id
   where cs.class_id in (select app.teacher_class_ids()) and d.status = 'booked'
     and cs.starts_at > now() - interval '30 days'
$$;

-- Places taken in one session: the enrolled, plus trials and drop-ins for it.
create or replace function app.session_taken(p_session uuid) returns int
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select app.class_enrolled_count(cs.class_id)
       + (select count(*)::int from trial t where t.session_id = cs.id and t.status = 'booked' and t.deleted_at is null)
       + (select count(*)::int from drop_in_booking d where d.session_id = cs.id and d.status = 'booked')
    from class_session cs where cs.id = p_session;
$$;

create or replace function app.buy_pack(p_pack uuid, p_student uuid) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare k class_pack; s student; inv uuid; pid uuid;
begin
  select * into k from class_pack where id = p_pack and active and deleted_at is null;
  select * into s from student where id = p_student and deleted_at is null;
  if k.id is null or s.id is null or s.studio_id <> k.studio_id then raise exception 'NOT_FOUND: that pack' using errcode = 'no_data_found'; end if;
  if not (s.id in (select app.guardian_student_ids()) or app.is_admin(s.studio_id)) then
    raise exception 'FORBIDDEN: not your dancer' using errcode = 'insufficient_privilege';
  end if;
  inv := app.create_invoice_internal(s.family_id, jsonb_build_array(jsonb_build_object('kind', 'other', 'description', k.name || ' — ' || s.first_name,
           'quantity', 1, 'unit_minor', k.price_minor, 'student_id', s.id)), current_date + 7, null, 0, true, null);
  insert into pack_purchase (studio_id, pack_id, family_id, student_id, remaining, expires_on, invoice_id)
  values (s.studio_id, k.id, s.family_id, s.id, k.classes, current_date + k.valid_days, inv) returning id into pid;
  return pid;
end $$;

-- Book one drop-in session. Uses a pack if there is one, else invoices.
create or replace function app.book_drop_in(p_session uuid, p_student uuid) returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not exists (select 1 from student s where s.id = p_student and s.deleted_at is null
                   and (s.id in (select app.guardian_student_ids()) or app.is_admin(s.studio_id))) then
    raise exception 'FORBIDDEN: not your dancer' using errcode = 'insufficient_privilege';
  end if;
  return app.book_drop_in_unchecked(p_session, p_student);
end $$;

-- The booking itself; callers have already checked who may book.
create or replace function app.book_drop_in_unchecked(p_session uuid, p_student uuid) returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; s student; pk pack_purchase; inv uuid; bid uuid;
begin
  select x.*, c.name cname, c.price_minor, c.pricing, c.capacity, c.studio_id sid into cs
    from class_session x join class c on c.id = x.class_id where x.id = p_session and x.deleted_at is null;
  select * into s from student where id = p_student and deleted_at is null;
  if cs.id is null or s.id is null or s.studio_id <> cs.sid then raise exception 'NOT_FOUND: that class' using errcode = 'no_data_found'; end if;
  if cs.pricing <> 'drop_in' then raise exception 'INVALID: % is booked by the term, not class by class', cs.cname using errcode = 'check_violation'; end if;
  if cs.status <> 'scheduled' or cs.starts_at < now() then raise exception 'INVALID: that class is not open for booking' using errcode = 'check_violation'; end if;
  if app.session_taken(cs.id) >= cs.capacity then raise exception 'INVALID: that class is full — try another date' using errcode = 'check_violation'; end if;
  if exists (select 1 from drop_in_booking where session_id = cs.id and student_id = s.id and status = 'booked') then
    raise exception 'INVALID: % is already booked in', s.first_name using errcode = 'check_violation';
  end if;
  if not exists (select 1 from emergency_contact where student_id = s.id and deleted_at is null) then
    raise exception 'INVALID: add an emergency contact for % first', s.first_name using errcode = 'check_violation';
  end if;
  select * into pk from pack_purchase where student_id = s.id and remaining > 0 and expires_on >= cs.starts_at::date
   order by expires_on limit 1 for update;
  if pk.id is not null then
    update pack_purchase set remaining = remaining - 1 where id = pk.id;
  elsif cs.price_minor > 0 then
    inv := app.create_invoice_internal(s.family_id, jsonb_build_array(jsonb_build_object('kind', 'tuition',
             'description', cs.cname || ' — ' || to_char(cs.starts_at, 'FMDD Mon') || ' — ' || s.first_name,
             'quantity', 1, 'unit_minor', cs.price_minor, 'student_id', s.id, 'class_id', cs.class_id)), cs.starts_at::date, null, 0, true, null);
  end if;
  insert into drop_in_booking (studio_id, session_id, student_id, pack_purchase_id, invoice_id, price_minor, booked_by)
  values (s.studio_id, cs.id, s.id, pk.id, inv, case when pk.id is null then cs.price_minor else 0 end, auth.uid())
  returning id into bid;
  return jsonb_build_object('id', bid, 'paid_with', case when pk.id is not null then 'pack' when inv is not null then 'invoice' else 'free' end,
                            'pack_left', case when pk.id is not null then pk.remaining - 1 end);
end $$;

-- Cancel a drop-in more than 24 hours ahead: the pack class comes back, or
-- the invoice is voided. Later than that, the place is still released.
create or replace function app.cancel_drop_in(p_booking uuid) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare b drop_in_booking; starts timestamptz; refunded boolean := false;
begin
  select * into b from drop_in_booking where id = p_booking and status = 'booked';
  if b.id is null then raise exception 'INVALID: that booking is not live' using errcode = 'check_violation'; end if;
  if not (b.student_id in (select app.guardian_student_ids()) or app.is_admin(b.studio_id)) then
    raise exception 'FORBIDDEN: not your booking' using errcode = 'insufficient_privilege';
  end if;
  select starts_at into starts from class_session where id = b.session_id;
  update drop_in_booking set status = 'cancelled', cancelled_at = now() where id = b.id;
  if starts > now() + interval '24 hours' then
    if b.pack_purchase_id is not null then
      update pack_purchase set remaining = remaining + 1 where id = b.pack_purchase_id; refunded := true;
    elsif b.invoice_id is not null and (select paid_minor from invoice where id = b.invoice_id) = 0 then
      update invoice set status = 'void', voided_at = now(), void_reason = 'Drop-in cancelled in good time' where id = b.invoice_id;
      perform app.recalc_family_balance((select family_id from invoice where id = b.invoice_id));
      refunded := true;
    end if;
  end if;
  return case when refunded then 'refunded' else 'released' end;
end $$;

-- Drop-in sessions open to book, for a family's dancer (or anyone, publicly).
create or replace function app.drop_in_sessions(p_studio uuid, p_days int default 21)
  returns table (session_id uuid, class_name text, style text, starts_at timestamptz, ends_at timestamptz,
                 price_minor int, places_left int, age_min smallint, age_max smallint)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select cs.id, c.name, ds.name, cs.starts_at, cs.ends_at, c.price_minor, (c.capacity - app.session_taken(cs.id))::int, c.age_min, c.age_max
    from class c join class_session cs on cs.class_id = c.id and cs.deleted_at is null and cs.status = 'scheduled'
    left join dance_style ds on ds.id = c.dance_style_id
   where c.studio_id = p_studio and c.deleted_at is null and c.pricing = 'drop_in' and c.visibility <> 'private'
     and cs.starts_at between now() + interval '1 hour' and now() + make_interval(days => p_days)
     and app.session_taken(cs.id) < c.capacity
   order by cs.starts_at;
$$;

-- An adult books their own first class from the public page: they are both
-- the family and the dancer.
create or replace function app.public_adult_drop_in(p_slug text, p_session uuid, p_form jsonb) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare st studio; fam uuid; kid uuid; r jsonb;
begin
  select * into st from studio where slug = lower(p_slug) and deleted_at is null;
  if st.id is null or not app.studio_writable(st.id) then raise exception 'NOT_FOUND: that school' using errcode = 'no_data_found'; end if;
  if coalesce(p_form ->> 'website', '') <> '' then return 'ok'; end if;
  if coalesce(btrim(p_form ->> 'name'), '') = '' or coalesce(btrim(p_form ->> 'phone'), '') = ''
     or coalesce(p_form ->> 'email', '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or coalesce(btrim(p_form ->> 'emergency_phone'), '') = '' then
    raise exception 'INVALID: please give your name, email, phone and someone to ring in an emergency' using errcode = 'check_violation';
  end if;
  if not exists (select 1 from app.drop_in_sessions(st.id) d where d.session_id = p_session) then
    raise exception 'INVALID: that class is full or no longer open — please pick another' using errcode = 'check_violation';
  end if;
  select g.family_id into fam from guardian g where g.studio_id = st.id and lower(g.email) = lower(btrim(p_form ->> 'email')) and g.deleted_at is null limit 1;
  if fam is null then
    insert into family (studio_id, name) values (st.id, regexp_replace(btrim(p_form ->> 'name'), '^.*\s', '') || ' (adult)') returning id into fam;
    insert into guardian (studio_id, family_id, full_name, email, phone, is_primary, relationship)
    values (st.id, fam, btrim(p_form ->> 'name'), lower(btrim(p_form ->> 'email')), btrim(p_form ->> 'phone'), true, 'Self');
    insert into student (studio_id, family_id, first_name, last_name, date_of_birth)
    values (st.id, fam, split_part(btrim(p_form ->> 'name'), ' ', 1),
            coalesce(nullif(regexp_replace(btrim(p_form ->> 'name'), '^\S+\s*', ''), ''), '—'),
            coalesce((p_form ->> 'date_of_birth')::date, current_date - interval '30 years')) returning id into kid;
    insert into emergency_contact (studio_id, student_id, full_name, phone, priority)
    values (st.id, kid, coalesce(nullif(btrim(p_form ->> 'emergency_name'), ''), 'Emergency contact'), btrim(p_form ->> 'emergency_phone'), 1);
  else
    select id into kid from student where family_id = fam and deleted_at is null order by created_at limit 1;
  end if;
  r := app.book_drop_in_unchecked(p_session, kid);
  return 'ok';
end $$;

-- ── Credit when the school cancels a class ─────────────────────────────────
-- Off by default; when on, every family with a child enrolled in a term- or
-- month-priced class gets that class's per-session value back as account
-- credit, once per child per cancelled session. Drop-ins are refunded by
-- cancelling the booking instead.
alter table studio add column credit_cancelled_classes boolean not null default false;
create table session_credit (
  session_id uuid not null references class_session(id) on delete cascade,
  student_id uuid not null references student(id) on delete cascade,
  payment_id uuid references payment(id) on delete set null,
  amount_minor integer not null,
  primary key (session_id, student_id)
);
alter table session_credit enable row level security; alter table session_credit force row level security;
create policy session_credit_read on session_credit for select using (
  exists (select 1 from class_session cs where cs.id = session_id and app.is_admin(cs.studio_id)) or student_id in (select app.guardian_student_ids()));
grant select on session_credit to authenticated;
grant all on session_credit to service_role;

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
create trigger session_cancelled_credit after update of status on class_session
  for each row execute function app.on_session_cancelled_credit();

revoke all on function app.buy_pack(uuid, uuid), app.book_drop_in(uuid, uuid), app.cancel_drop_in(uuid),
  app.drop_in_sessions(uuid, int), app.public_adult_drop_in(text, uuid, jsonb), app.session_taken(uuid) from public;
revoke all on function app.book_drop_in_unchecked(uuid, uuid) from public, authenticated, anon;
grant execute on function app.buy_pack(uuid, uuid), app.book_drop_in(uuid, uuid), app.cancel_drop_in(uuid),
  app.drop_in_sessions(uuid, int), app.session_taken(uuid) to authenticated, service_role;
grant execute on function app.drop_in_sessions(uuid, int) to anon;
grant execute on function app.public_adult_drop_in(text, uuid, jsonb) to authenticated, anon;

-- A family sees the sessions it has booked into, as it does its enrolled ones.
create or replace function app.my_drop_in_session_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select d.session_id from drop_in_booking d where d.status = 'booked'
     and (d.student_id in (select app.guardian_student_ids()) or d.student_id = app.student_self_id());
$$;
grant execute on function app.my_drop_in_session_ids() to authenticated;
create policy session_dropin_read on class_session for select
  using (deleted_at is null and id in (select app.my_drop_in_session_ids()));

create or replace function app.public_drop_in_sessions(p_slug text)
  returns table (session_id uuid, class_name text, style text, starts_at timestamptz, ends_at timestamptz,
                 price_minor int, places_left int, age_min smallint, age_max smallint)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select d.* from studio s, app.drop_in_sessions(s.id) d
   where s.slug = lower(p_slug) and s.deleted_at is null and app.studio_writable(s.id);
$$;
grant execute on function app.public_drop_in_sessions(text) to authenticated, anon;

-- ── 0034_delivery.sql ─────────────────────────────────────────────────────
-- ============================================================================
-- 0034 · Delivering email and text (R-003), and the server's clock (R-002)
-- ----------------------------------------------------------------------------
-- The queue was already there (0018). This adds what a delivery worker needs:
--   · claiming a batch safely, so two workers never send the same message
--   · retries with back-off, and a final 'failed' after five attempts
--   · quiet hours: a message for someone in their quiet hours waits
--   · email copies of notifications, for people who asked for email in their
--     preferences (0028)
-- and one function the hosted scheduler calls every few minutes.
--
-- The worker itself (scripts/deliver.mts) talks to the provider. Which
-- provider is configuration: Postmark, Resend or Twilio, chosen by
-- environment variables, or 'log' to print instead of sending.
-- ============================================================================

alter table outbound_message add column user_id uuid references user_account(id) on delete set null;
alter table outbound_message add column attempts smallint not null default 0;
alter table outbound_message add column not_before timestamptz not null default now();
alter table outbound_message add column claimed_until timestamptz;
alter table outbound_message add column notification_id uuid references notification(id) on delete set null;
create index outbound_due on outbound_message (not_before) where status = 'queued';

-- When a user's quiet hours end, in the school's time zone.
create or replace function app.after_quiet(p_user uuid, p_studio uuid, p_at timestamptz default now()) returns timestamptz
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare u user_account; tz text; local_t time; local_d date;
begin
  select * into u from user_account where id = p_user;
  if u.id is null or u.quiet_from is null or u.quiet_to is null then return p_at; end if;
  select coalesce(timezone, 'Europe/London') into tz from studio where id = p_studio;
  local_t := (p_at at time zone tz)::time;
  local_d := (p_at at time zone tz)::date;
  if u.quiet_from < u.quiet_to then                         -- e.g. 13:00–14:00
    if local_t >= u.quiet_from and local_t < u.quiet_to then return (local_d + u.quiet_to) at time zone tz; end if;
  else                                                       -- e.g. 21:00–07:00, across midnight
    if local_t >= u.quiet_from then return (local_d + 1 + u.quiet_to) at time zone tz; end if;
    if local_t < u.quiet_to then return (local_d + u.quiet_to) at time zone tz; end if;
  end if;
  return p_at;
end $$;

-- Email copies of notifications, for those who asked. Safety and schedule
-- notices always go (they cannot be switched off), and ignore quiet hours
-- only when they are about a class today.
create or replace function app.on_notification_email() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare u user_account; urgent boolean;
begin
  if current_setting('app.quiet', true) = 'on' then return null; end if;
  select * into u from user_account where id = new.user_id and deleted_at is null;
  if u.id is null or coalesce(u.email, '') !~ '@' then return null; end if;
  if not app.wants(new.user_id, new.kind, 'email') then return null; end if;
  urgent := new.kind in ('schedule_change', 'safeguarding') and new.title ~* '^(cancelled|urgent)';
  insert into outbound_message (studio_id, channel, to_name, to_address, subject, body, user_id, notification_id, not_before)
  values (new.studio_id, 'email', u.full_name, u.email, new.title,
          coalesce(new.body, '') || E'\n\nOpen Swayvo to see more.', u.id, new.id,
          case when urgent then now() else app.after_quiet(u.id, new.studio_id) end);
  return null;
end $$;
create trigger notification_email after insert on notification for each row execute function app.on_notification_email();

-- The worker claims a batch: due, queued, not claimed by someone else.
create or replace function app.claim_outbound(p_limit int default 50, p_lease interval default '5 minutes')
  returns setof outbound_message
  language sql security definer set search_path = public, app, pg_temp as $$
  update outbound_message o set claimed_until = now() + p_lease, attempts = o.attempts + 1
   where o.id in (select id from outbound_message
                   where status = 'queued' and not_before <= now() and (claimed_until is null or claimed_until < now())
                   order by not_before limit p_limit for update skip locked)
  returning o.*;
$$;

create or replace function app.outbound_result(p_id uuid, p_ok boolean, p_ref text default null, p_error text default null) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare m outbound_message;
begin
  select * into m from outbound_message where id = p_id;
  if p_ok then
    update outbound_message set status = 'sent', sent_at = now(), provider_ref = p_ref, error = null, claimed_until = null where id = p_id;
  elsif m.attempts >= 5 then
    update outbound_message set status = 'failed', error = p_error, claimed_until = null where id = p_id;
  else
    -- 1, 4, 9, 16 minutes.
    update outbound_message set error = p_error, claimed_until = null,
           not_before = now() + make_interval(mins => m.attempts * m.attempts) where id = p_id;
  end if;
end $$;

-- Everything time-driven, for every school, in one call. The hosted
-- scheduler runs it every five minutes; it is safe to run more often.
create or replace function app.tick() returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s record; auto int := 0; released int := 0; checks int := 0;
begin
  for s in select id from studio where deleted_at is null and app.studio_writable(id) loop
    auto := auto + coalesce(app.run_automations(s.id), 0);
    released := released + app.release_scheduled(s.id);
    checks := checks + app.remind_staff_checks(s.id);
    perform app.award_event_milestones(s.id);
  end loop;
  return jsonb_build_object('automations', auto, 'released', released, 'staff_checks', checks, 'at', now());
end $$;

revoke all on function app.after_quiet(uuid, uuid, timestamptz), app.claim_outbound(int, interval),
  app.outbound_result(uuid, boolean, text, text), app.tick() from public, authenticated, anon;
grant execute on function app.claim_outbound(int, interval), app.outbound_result(uuid, boolean, text, text), app.tick() to service_role;

-- ── 0035_push.sql ─────────────────────────────────────────────────────────
-- ============================================================================
-- 0035 · Phone notifications (R-017)
-- ----------------------------------------------------------------------------
-- A device that accepts notifications stores its push subscription here. When
-- a notification is written, each of the person's devices gets a push queued
-- in outbound_message (channel 'push'), sent by the worker with the
-- server's VAPID key. Push follows the in-app preference and quiet hours,
-- except same-day cancellations and urgent safeguarding notices.
-- ============================================================================
create table push_subscription (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references user_account(id) on delete cascade,
  endpoint   text not null unique check (endpoint ~ '^https://'),
  p256dh     text not null,
  auth       text not null,
  user_agent text,
  created_at timestamptz not null default now(),
  last_ok_at timestamptz
);
alter table push_subscription enable row level security; alter table push_subscription force row level security;
create policy push_own on push_subscription for all using (user_id = auth.uid()) with check (user_id = auth.uid());
grant select, insert, delete on push_subscription to authenticated;
grant all on push_subscription to service_role;

create or replace function app.save_push_subscription(p_endpoint text, p_p256dh text, p_auth text, p_agent text default null) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if auth.uid() is null then raise exception 'FORBIDDEN: sign in first' using errcode = 'insufficient_privilege'; end if;
  insert into push_subscription (user_id, endpoint, p256dh, auth, user_agent)
  values (auth.uid(), p_endpoint, p_p256dh, p_auth, left(p_agent, 200))
  on conflict (endpoint) do update set user_id = auth.uid(), p256dh = excluded.p256dh, auth = excluded.auth;
end $$;
grant execute on function app.save_push_subscription(text, text, text, text) to authenticated;

create or replace function app.on_notification_push() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p push_subscription; urgent boolean; at timestamptz;
begin
  if current_setting('app.quiet', true) = 'on' then return null; end if;
  urgent := new.kind in ('schedule_change', 'safeguarding') and new.title ~* '^(cancelled|urgent)';
  at := case when urgent then now() else app.after_quiet(new.user_id, new.studio_id) end;
  for p in select * from push_subscription where user_id = new.user_id loop
    insert into outbound_message (studio_id, channel, to_address, subject, body, user_id, notification_id, not_before)
    values (new.studio_id, 'push', p.endpoint, new.title,
            json_build_object('title', new.title, 'body', coalesce(new.body, ''), 'href', coalesce(new.href, ''), 'tag', new.kind)::text,
            new.user_id, new.id, at);
  end loop;
  return null;
end $$;
create trigger notification_push after insert on notification for each row execute function app.on_notification_push();

alter table outbound_message drop constraint if exists outbound_message_channel_check;
alter table outbound_message add constraint outbound_message_channel_check check (channel in ('email', 'sms', 'push'));

-- The worker reads the keys for a push it is about to send.
create or replace function app.push_keys(p_endpoint text) returns table (p256dh text, auth text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select p256dh, auth from push_subscription where endpoint = p_endpoint;
$$;
revoke all on function app.push_keys(text) from public, authenticated, anon;
grant execute on function app.push_keys(text) to service_role;

-- ── 0036_pilot.sql ────────────────────────────────────────────────────────
-- ============================================================================
-- 0036 · Pilot schools and activation (R-040)
-- ----------------------------------------------------------------------------
-- What the platform team needs to run a pilot: which schools are in it, and
-- how far each has got with the things that predict a school staying —
-- set up, families in, registers taken weekly, parents signed in, invoices
-- sent, messages flowing. Counts only, never names: a school's people are the
-- school's data (0019).
-- ============================================================================

alter table studio add column pilot_cohort text;
alter table studio add column pilot_started_on date;
alter table studio add column pilot_notes text;

create or replace function app.platform_activation()
  returns table (id uuid, name text, status text, pilot_cohort text, pilot_started_on date, days_in int,
                 classes int, families int, parents_signed_in_pct int, registers_7d int, registers_28d int,
                 invoices_sent int, messages_28d int, feedback_shared_28d int,
                 setup_done boolean, families_in boolean, registers_weekly boolean, parents_on boolean,
                 billing_on boolean, talking boolean, score int, stuck_on text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  perform app.require_platform_admin();
  return query
  with base as (
    select s.id, s.name, s.status, s.pilot_cohort, s.pilot_started_on,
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
           (select count(*)::int from feedback_note f where f.studio_id = s.id and f.shared_at > now() - interval '28 days') fb
      from studio s where s.deleted_at is null
  ), flags as (
    select b.*, b.classes >= 3 setup, b.families >= 10 fam, b.reg7 >= 1 and b.reg28 >= 4 reg,
           coalesce(b.parents_pct, 0) >= 50 parents, b.invoices >= 1 billing, b.msgs >= 4 talk
      from base b
  )
  select f.id, f.name, f.status, f.pilot_cohort, f.pilot_started_on, f.days_in, f.classes, f.families, f.parents_pct,
         f.reg7, f.reg28, f.invoices, f.msgs, f.fb, f.setup, f.fam, f.reg, f.parents, f.billing, f.talk,
         (f.setup::int + f.fam::int + f.reg::int + f.parents::int + f.billing::int + f.talk::int) * 100 / 6,
         case when not f.setup then 'Setting up classes' when not f.fam then 'Bringing families in'
              when not f.reg then 'Taking registers each week' when not f.parents then 'Getting parents signed in'
              when not f.billing then 'Sending invoices' when not f.talk then 'Messaging families' end
    from flags f
   order by f.pilot_cohort nulls last, f.name;
end $$;

create or replace function app.platform_set_pilot(p_studio uuid, p_cohort text, p_started date, p_notes text) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  perform app.require_platform_admin();
  update studio set pilot_cohort = nullif(btrim(p_cohort), ''), pilot_started_on = case when nullif(btrim(p_cohort), '') is null then null else coalesce(p_started, current_date) end,
         pilot_notes = nullif(btrim(p_notes), ''), updated_at = now() where id = p_studio;
end $$;

revoke all on function app.platform_activation(), app.platform_set_pilot(uuid, text, date, text) from public;
grant execute on function app.platform_activation(), app.platform_set_pilot(uuid, text, date, text) to authenticated;

-- ── 0037_themes.sql ───────────────────────────────────────────────────────
-- ============================================================================
-- 0037 · School themes: Classic or Urban, then the school's own colours
-- ============================================================================
alter table studio add column theme text not null default 'classic' check (theme in ('classic', 'urban'));
alter table studio add column brand_secondary text check (brand_secondary is null or brand_secondary ~ '^#[0-9a-f]{6}$');

-- The public page shows the school in its own theme too.
drop function if exists app.public_school(text);
create function app.public_school(p_slug text)
  returns table (name text, brand_colour text, logo_url text, open boolean, theme text, brand_secondary text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.name, s.brand_colour, s.logo_url, app.studio_writable(s.id), s.theme, s.brand_secondary
    from studio s where s.slug = lower(p_slug) and s.deleted_at is null;
$$;
revoke all on function app.public_school(text) from public;
grant execute on function app.public_school(text) to authenticated, anon;

-- The switcher shows each school's look.
drop function if exists app.my_schools();
create function app.my_schools()
  returns table (studio_id uuid, name text, logo_url text, brand_colour text, roles text[], since timestamptz, theme text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.id, s.name, s.logo_url, s.brand_colour, array_agg(distinct r order by r), min(x.since), s.theme
    from (select m.studio_id, m.role::text r, m.created_at since from membership m where m.user_id = auth.uid() and m.deleted_at is null
          union select g.studio_id, 'guardian', g.created_at from guardian g where g.user_id = auth.uid() and g.deleted_at is null
          union select st.studio_id, 'student', st.created_at from student st where st.user_id = auth.uid() and st.login_enabled and st.deleted_at is null) x
    join studio s on s.id = x.studio_id and s.deleted_at is null and app.studio_writable(s.id)
   group by s.id order by min(x.since), s.name;
$$;
grant execute on function app.my_schools() to authenticated;

-- ── 0038_column_guards.sql ────────────────────────────────────────────────
-- ============================================================================
-- 0038 · Column guards found by the second expert review (R-045, R-046)
-- ----------------------------------------------------------------------------
-- Row policies decide WHICH rows a person may update; they say nothing about
-- WHICH COLUMNS. Two tables let people change columns that are not theirs:
--
--   studio  an owner could change their own plan, status, trial end and
--           deletion date (R-045)
--   family  a parent could overwrite the family's stored balance (R-046)
--
-- The guards below are SECURITY INVOKER on purpose. When a person updates a
-- row directly, current_user is 'authenticated' and the guard applies. When
-- a trusted database function does it (a platform action, a balance
-- recalculation after a payment), current_user is that function's owner and
-- the change goes through. So the rules live in the functions, as intended.
-- ============================================================================

create or replace function app.guard_studio_columns() returns trigger
  language plpgsql security invoker set search_path = public, app, pg_temp as $$
begin
  if current_user = 'authenticated' and (
       new.id is distinct from old.id or new.slug is distinct from old.slug
    or new.plan_id is distinct from old.plan_id or new.status is distinct from old.status
    or new.status_reason is distinct from old.status_reason or new.trial_ends_on is distinct from old.trial_ends_on
    or new.suspended_at is distinct from old.suspended_at or new.cancelled_at is distinct from old.cancelled_at
    or new.data_deletion_due_on is distinct from old.data_deletion_due_on or new.currency is distinct from old.currency
    or new.pilot_cohort is distinct from old.pilot_cohort or new.pilot_started_on is distinct from old.pilot_started_on
    or new.pilot_notes is distinct from old.pilot_notes
    or new.created_at is distinct from old.created_at or new.created_by is distinct from old.created_by
    or new.deleted_at is distinct from old.deleted_at) then
    raise exception 'FORBIDDEN: plan, account status and dates are managed by Swayvo' using errcode = 'insufficient_privilege';
  end if;
  return new;
end $$;
create trigger studio_column_guard before update on studio
  for each row execute function app.guard_studio_columns();

create or replace function app.guard_family_columns() returns trigger
  language plpgsql security invoker set search_path = public, app, pg_temp as $$
begin
  if current_user = 'authenticated' then
    -- Nobody writes the balance directly: it is derived from invoices and payments.
    if new.balance_minor is distinct from old.balance_minor then
      raise exception 'FORBIDDEN: the balance is worked out from invoices and payments' using errcode = 'insufficient_privilege';
    end if;
    if not app.is_admin(old.studio_id) and (
         new.studio_id is distinct from old.studio_id or new.is_prospect is distinct from old.is_prospect
      or new.deleted_at is distinct from old.deleted_at or new.created_at is distinct from old.created_at) then
      raise exception 'FORBIDDEN: only the office can change that' using errcode = 'insufficient_privilege';
    end if;
  end if;
  return new;
end $$;
create trigger family_column_guard before update on family
  for each row execute function app.guard_family_columns();

-- ── 0039_billing_periods.sql ──────────────────────────────────────────────
-- ============================================================================
-- 0039 · Monthly billing runs, family discounts, aged debt (R-050, R-056, R-055)
-- ----------------------------------------------------------------------------
-- Billing runs now cover a period: the term, or one month of it.
--   · A term run bills term-priced and course-priced classes.
--   · A month run bills monthly-priced classes for that month only, pro rata
--     by sessions for a child who joins part-way through the month.
-- Each line records the period it covers, so re-running a period raises
-- nothing new — exactly as term runs already behaved.
--
-- Family discounts sit alongside the school-wide rules: a bursary or staff
-- rate as a percentage (applied after the sibling/multi-class rule) or a
-- fixed amount off each invoice. A bursary is shown to the family simply as
-- "Discount", never with its reason.
-- ============================================================================

alter table invoice_item add column period_start date;
alter table billing_run add column period_month date;

create table family_discount (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  family_id   uuid not null references family(id) on delete cascade,
  kind        text not null check (kind in ('percent', 'fixed')),
  amount      integer not null check (amount > 0),            -- percent (1–100) or pence per invoice
  reason      text not null check (reason in ('bursary', 'staff', 'loyalty', 'other')),
  note        text,                                            -- office only
  starts_on   date not null default current_date,
  ends_on     date,
  created_by  uuid references user_account(id) on delete set null,
  created_at  timestamptz not null default now(),
  deleted_at  timestamptz,
  check (kind <> 'percent' or amount <= 100),
  check (ends_on is null or ends_on >= starts_on)
);
alter table family_discount enable row level security; alter table family_discount force row level security;
create policy family_discount_admin on family_discount for all
  using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
grant select, insert, update on family_discount to authenticated;
grant all on family_discount to service_role;
create or replace function app.stamp_family_discount() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin select studio_id into new.studio_id from family where id = new.family_id; new.created_by := coalesce(new.created_by, auth.uid()); return new; end $$;
create trigger family_discount_stamp before insert on family_discount for each row execute function app.stamp_family_discount();

-- The discount a family has during a period (one of each kind at most counts).
create or replace function app.family_discounts_on(p_family uuid, p_from date, p_to date)
  returns table (pct int, fixed int)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(max(amount) filter (where kind = 'percent'), 0)::int, coalesce(max(amount) filter (where kind = 'fixed'), 0)::int
    from family_discount where family_id = p_family and deleted_at is null
     and starts_on <= p_to and (ends_on is null or ends_on >= p_from);
$$;

drop function if exists app.billing_lines(uuid);
create function app.billing_lines(p_term uuid, p_month date default null)
  returns table (family_id uuid, family_name text, student_id uuid, student_name text,
                 class_id uuid, class_name text, description text, quantity numeric,
                 unit_minor int, discount_minor int, discount_reason text, period_start date)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare sid uuid; t term; m0 date; m1 date; pstart date;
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
  return query
  with base as (
    select f.id fam, f.name fname, s.id stu, s.first_name || ' ' || s.last_name sname,
           c.id cls, c.name cname, c.pricing,
           coalesce(e.price_minor, c.price_minor) price, greatest(e.started_on, m0) from_day,
           (select count(*) from class_session cs where cs.class_id = c.id and cs.deleted_at is null and cs.status <> 'cancelled'
              and cs.starts_at::date between m0 and m1) total_sessions,
           (select count(*) from class_session cs where cs.class_id = c.id and cs.deleted_at is null and cs.status <> 'cancelled'
              and cs.starts_at::date between greatest(e.started_on, m0) and m1) left_sessions
      from enrolment e
      join class c on c.id = e.class_id and c.deleted_at is null and c.term_id = t.id
      join student s on s.id = e.student_id and s.deleted_at is null
      join family f on f.id = s.family_id and f.deleted_at is null and not f.is_prospect
     where e.deleted_at is null and e.status = 'active' and e.started_on <= m1
       and coalesce(e.price_minor, c.price_minor) > 0
       and (case when p_month is null then c.pricing in ('term', 'one_off') else c.pricing = 'monthly' end)
       -- Already billed for this period.
       and not exists (
         select 1 from invoice_item ii join invoice i on i.id = ii.invoice_id
          where ii.student_id = s.id and ii.class_id = c.id and ii.deleted_at is null
            and i.deleted_at is null and i.status not in ('void', 'refunded') and i.term_id = t.id
            and (p_month is null or ii.period_start = pstart))
  ),
  priced as (
    select b.*, 1::numeric qty,
      case when b.pricing in ('term', 'monthly') and b.from_day > m0 and b.total_sessions > 0
           then round(b.price::numeric * b.left_sessions / b.total_sessions)::int else b.price end unit,
      case when b.pricing = 'one_off' then b.cname || ' — course fee'
           when b.from_day > m0 and b.total_sessions > 0
             then format('%s — %s, %s of %s classes from %s', b.cname,
                         case when p_month is null then t.name else to_char(pstart, 'FMMonth YYYY') end,
                         b.left_sessions, b.total_sessions, to_char(b.from_day, 'FMDD Mon'))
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
  )
  select d.fam, d.fname, d.stu, d.sname, d.cls, d.cname, d.descr, d.qty, d.unit,
         -- The rule first, then the family's own percentage on what remains.
         round(d.unit * d.qty * (1 - (1 - greatest(d.sib, d.mc) / 100.0) * (1 - d.fam_pct / 100.0)))::int,
         nullif(concat_ws(' + ',
           case when greatest(d.sib, d.mc) = 0 then null
                when d.sib >= d.mc then d.sib || '% sibling discount' else d.mc || '% multi-class discount' end,
           case when d.fam_pct > 0 then d.fam_pct || '% discount' end), ''),
         pstart
    from disc d
   order by d.fname, d.sname, d.cname;
end $$;

drop function if exists app.create_billing_run(uuid, date);
create function app.create_billing_run(p_term uuid, p_due date default null, p_month date default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; run uuid; fam record; inv uuid; n int := 0; tot bigint := 0; fixed int; pm date := date_trunc('month', p_month)::date; t term;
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
  insert into billing_run (studio_id, term_id, due_on, created_by, period_month)
  values (sid, p_term, coalesce(p_due, current_date + 14), auth.uid(), pm) returning id into run;

  for fam in
    select l.family_id, jsonb_agg(jsonb_build_object(
             'kind', 'tuition', 'description', l.description, 'quantity', l.quantity,
             'unit_minor', l.unit_minor, 'discount_minor', l.discount_minor,
             'student_id', l.student_id, 'class_id', l.class_id)) items, min(l.period_start) ps
      from app.billing_lines(p_term, pm) l group by l.family_id
  loop
    select fd.fixed into fixed from app.family_discounts_on(fam.family_id, coalesce(pm, t.starts_on),
                                                         coalesce((pm + interval '1 month - 1 day')::date, t.ends_on)) fd;
    inv := app.create_invoice(fam.family_id, fam.items, coalesce(p_due, current_date + 14), null,
                              least(coalesce(fixed, 0), (select sum((x ->> 'unit_minor')::int * (x ->> 'quantity')::numeric - (x ->> 'discount_minor')::int)
                                                          from jsonb_array_elements(fam.items) x)::int),
                              false, p_term);
    update invoice set billing_run_id = run where id = inv;
    update invoice_item set period_start = fam.ps where invoice_id = inv;
    n := n + 1;
    tot := tot + (select total_minor from invoice where id = inv);
  end loop;
  if n = 0 then
    delete from billing_run where id = run;
    raise exception 'INVALID: everyone has already been invoiced for this period' using errcode = 'check_violation';
  end if;
  update billing_run set invoice_count = n, total_minor = tot where id = run;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'create', 'billing_run', run, n || ' draft invoices' || coalesce(' for ' || to_char(pm, 'FMMonth YYYY'), ''));
  return run;
end $$;

-- Who owes what, by how long it has been owed (R-055).
create or replace function app.aged_debt(p_studio uuid)
  returns table (family_id uuid, family_name text, current_minor bigint, d31_60 bigint, d61_90 bigint, d90_plus bigint, total bigint)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  perform app.require_admin(p_studio);
  return query
  select f.id, f.name,
         coalesce(sum(i.total_minor - i.paid_minor) filter (where current_date - i.due_on <= 30), 0)::bigint,
         coalesce(sum(i.total_minor - i.paid_minor) filter (where current_date - i.due_on between 31 and 60), 0)::bigint,
         coalesce(sum(i.total_minor - i.paid_minor) filter (where current_date - i.due_on between 61 and 90), 0)::bigint,
         coalesce(sum(i.total_minor - i.paid_minor) filter (where current_date - i.due_on > 90), 0)::bigint,
         sum(i.total_minor - i.paid_minor)::bigint
    from invoice i join family f on f.id = i.family_id
   where i.studio_id = p_studio and i.deleted_at is null and i.status in ('issued', 'part_paid', 'refunded')
     and i.total_minor > i.paid_minor
   group by f.id, f.name order by 7 desc;
end $$;

revoke all on function app.billing_lines(uuid, date), app.create_billing_run(uuid, date, date), app.aged_debt(uuid),
  app.family_discounts_on(uuid, date, date) from public;
grant execute on function app.billing_lines(uuid, date), app.create_billing_run(uuid, date, date), app.aged_debt(uuid) to authenticated;

-- ── 0040_public_safety_retention.sql ──────────────────────────────────────
-- ============================================================================
-- 0040 · Public forms, pay before use, retention completeness
--        (R-048, R-049, R-052)
-- ----------------------------------------------------------------------------
-- Public forms
--   · The form must confirm the visitor has read who collects their data and
--     why (the school's privacy notice, linked from the form). Contact for
--     news and offers is a separate, unticked choice.
--   · A submission log limits each email and each network address to five
--     public bookings an hour, and each school to 100. The hosted server
--     route that fronts these functions passes the caller's address as
--     `_ip`; the browser's own value is overwritten there.
--
-- Pay before use (school setting, off by default)
--   · A class pack can be used once its invoice is paid, or while the family
--     owes no more than the school's "on account" limit.
--   · A drop-in with no pack needs the same: within the limit, or paid first.
--   · A public adult booking is held for 30 minutes against its invoice and
--     confirmed when the invoice is paid; an unpaid hold lapses.
--
-- Retention
--   · Prospects: enquiries with no activity for 90 days (school-adjustable),
--     and the prospect records made for their trials, are removed.
--   · Financial: once every child in a family has been anonymised and the
--     newest invoice is older than the financial period, the family and
--     guardian names and contact details are replaced; amounts stay.
--   · Closed safeguarding concerns: kept until the school sets a period from
--     its safeguarding policy (often until the child is 25); then deleted.
-- ============================================================================

-- ── Public forms ───────────────────────────────────────────────────────────
alter table studio add column privacy_notice_url text
  check (privacy_notice_url is null or privacy_notice_url ~ '^https?://');
alter table enquiry add column marketing_consent boolean not null default false;
alter table guardian add column marketing_consent boolean not null default false;

create table public_submission (
  id         bigint generated always as identity primary key,
  studio_id  uuid not null references studio(id) on delete cascade,
  kind       text not null,
  email      text,
  ip         text,
  at         timestamptz not null default now()
);
create index public_submission_recent on public_submission (studio_id, at);
alter table public_submission enable row level security; alter table public_submission force row level security;
grant all on public_submission to service_role;   -- no user reads it

create or replace function app.public_guard(p_studio uuid, p_kind text, p_form jsonb) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare em text := lower(btrim(p_form ->> 'contact_email')); v_ip text := nullif(btrim(p_form ->> '_ip'), '');
begin
  em := coalesce(em, lower(btrim(p_form ->> 'email')));
  if coalesce(p_form ->> 'privacy_ack', '') not in ('true', 't', 'yes', 'on') then
    raise exception 'INVALID: please confirm you have read how the school uses your details' using errcode = 'check_violation';
  end if;
  delete from public_submission where at < now() - interval '1 day';
  if (select count(*) from public_submission ps where ps.studio_id = p_studio and ps.at > now() - interval '1 hour'
        and ((em is not null and ps.email = em) or (v_ip is not null and ps.ip = v_ip))) >= 5
     or (select count(*) from public_submission where studio_id = p_studio and at > now() - interval '1 hour') >= 100 then
    raise exception 'RATE_LIMITED: too many bookings in a short time — please try again later or call the school'
      using errcode = 'check_violation';
  end if;
  insert into public_submission (studio_id, kind, email, ip) values (p_studio, p_kind, em, v_ip);
end $$;
revoke all on function app.public_guard(uuid, text, jsonb) from public, authenticated, anon;

drop function if exists app.public_school(text);
create function app.public_school(p_slug text)
  returns table (name text, brand_colour text, logo_url text, open boolean, theme text, brand_secondary text, privacy_notice_url text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.name, s.brand_colour, s.logo_url, app.studio_writable(s.id), s.theme, s.brand_secondary, s.privacy_notice_url
    from studio s where s.slug = lower(p_slug) and s.deleted_at is null;
$$;
revoke all on function app.public_school(text) from public;
grant execute on function app.public_school(text) to authenticated, anon;

create or replace function app.public_book_trial(p_slug text, p_session uuid, p_form jsonb) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare st studio; cs record; enq uuid; tid uuid; dob date;
begin
  select * into st from studio where slug = lower(p_slug) and deleted_at is null;
  if st.id is null or not app.studio_writable(st.id) then
    raise exception 'NOT_FOUND: that school' using errcode = 'no_data_found';
  end if;
  if coalesce(p_form ->> 'website', '') <> '' then return 'ok'; end if;   -- quietly drop bots
  if coalesce(btrim(p_form ->> 'contact_name'), '') = '' or coalesce(btrim(p_form ->> 'child_name'), '') = ''
     or coalesce(btrim(p_form ->> 'contact_phone'), '') = '' or coalesce(p_form ->> 'contact_email', '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'INVALID: please give your name, email, a phone number and your child''s name' using errcode = 'check_violation';
  end if;
  dob := (p_form ->> 'child_dob')::date;
  if dob is null or dob > current_date or dob < current_date - interval '100 years' then
    raise exception 'INVALID: please check your child''s date of birth' using errcode = 'check_violation';
  end if;
  select s.id, s.class_id, c.trial_price_minor into cs
    from app.public_trial_sessions(p_slug) p join class_session s on s.id = p.session_id
    join class c on c.id = s.class_id where p.session_id = p_session;
  if cs.id is null then
    raise exception 'INVALID: that class is full or no longer open for trials — please pick another' using errcode = 'check_violation';
  end if;
  -- One booking per email per session, so a double-click is not two trials.
  if exists (select 1 from trial t join enquiry e on e.id = t.enquiry_id
              where t.session_id = cs.id and lower(e.contact_email) = lower(btrim(p_form ->> 'contact_email'))
                and lower(e.child_name) = lower(btrim(p_form ->> 'child_name')) and t.deleted_at is null) then
    return 'ok';
  end if;
  perform app.public_guard(st.id, 'trial', p_form);
  insert into enquiry (studio_id, stage, contact_name, contact_email, contact_phone, child_name, child_dob,
                       interest_class_id, source, marketing_consent)
  values (st.id, 'trial_booked', btrim(p_form ->> 'contact_name'), lower(btrim(p_form ->> 'contact_email')),
          btrim(p_form ->> 'contact_phone'), btrim(p_form ->> 'child_name'), dob, cs.class_id, 'website',
          coalesce(p_form ->> 'marketing', '') in ('true', 't', 'yes', 'on'))
  returning id into enq;
  insert into trial (studio_id, class_id, session_id, enquiry_id, status, price_minor)
  values (st.id, cs.class_id, cs.id, enq, 'booked', cs.trial_price_minor)
  returning id into tid;
  perform app.ensure_trial_student(tid);
  return 'ok';
end $$;

-- ── Pay before use ─────────────────────────────────────────────────────────
alter table studio add column pay_before_use boolean not null default false;
alter table studio add column account_limit_minor integer not null default 0 check (account_limit_minor >= 0);

alter table drop_in_booking drop constraint drop_in_booking_status_check;
alter table drop_in_booking add constraint drop_in_booking_status_check check (status in ('booked', 'held', 'cancelled'));
alter table drop_in_booking add column held_until timestamptz;
drop index drop_in_once;
create unique index drop_in_once on drop_in_booking (session_id, student_id) where status in ('booked', 'held');

create or replace function app.family_owed(p_family uuid) returns bigint
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(sum(total_minor - paid_minor), 0)::bigint from invoice
   where family_id = p_family and deleted_at is null and status in ('issued', 'part_paid') and total_minor > paid_minor;
$$;

-- May this family take something worth p_extra now and pay later?
create or replace function app.on_account_ok(p_family uuid, p_extra bigint) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select not st.pay_before_use or app.family_owed(f.id) + p_extra <= st.account_limit_minor
    from family f join studio st on st.id = f.studio_id where f.id = p_family;
$$;

-- Lapsed holds give their place back and their invoice is voided.
create or replace function app.expire_held_drop_ins() returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare b record; n int := 0;
begin
  for b in update drop_in_booking set status = 'cancelled', cancelled_at = now()
            where status = 'held' and held_until < now() returning invoice_id loop
    n := n + 1;
    if b.invoice_id is not null then
      update invoice set status = 'void', voided_at = now(), void_reason = 'Unpaid booking hold lapsed'
       where id = b.invoice_id and paid_minor = 0 and status = 'issued';
      perform app.recalc_family_balance((select family_id from invoice where id = b.invoice_id));
    end if;
  end loop;
  return n;
end $$;

create or replace function app.session_taken(p_session uuid) returns int
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select app.class_enrolled_count(cs.class_id)
       + (select count(*)::int from trial t where t.session_id = cs.id and t.status = 'booked' and t.deleted_at is null)
       + (select count(*)::int from drop_in_booking d where d.session_id = cs.id
            and (d.status = 'booked' or (d.status = 'held' and d.held_until > now())))
    from class_session cs where cs.id = p_session;
$$;

-- p_hold: a public booking that waits for payment instead of being refused.
drop function if exists app.book_drop_in_unchecked(uuid, uuid);
create function app.book_drop_in_unchecked(p_session uuid, p_student uuid, p_hold boolean default false) returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; s student; pk pack_purchase; inv uuid; bid uuid; held boolean := false;
begin
  perform app.expire_held_drop_ins();
  select x.*, c.name cname, c.price_minor, c.pricing, c.capacity, c.studio_id sid into cs
    from class_session x join class c on c.id = x.class_id where x.id = p_session and x.deleted_at is null;
  select * into s from student where id = p_student and deleted_at is null;
  if cs.id is null or s.id is null or s.studio_id <> cs.sid then raise exception 'NOT_FOUND: that class' using errcode = 'no_data_found'; end if;
  if cs.pricing <> 'drop_in' then raise exception 'INVALID: % is booked by the term, not class by class', cs.cname using errcode = 'check_violation'; end if;
  if cs.status <> 'scheduled' or cs.starts_at < now() then raise exception 'INVALID: that class is not open for booking' using errcode = 'check_violation'; end if;
  if app.session_taken(cs.id) >= cs.capacity then raise exception 'INVALID: that class is full — try another date' using errcode = 'check_violation'; end if;
  if exists (select 1 from drop_in_booking where session_id = cs.id and student_id = s.id and status in ('booked', 'held')) then
    raise exception 'INVALID: % is already booked in', s.first_name using errcode = 'check_violation';
  end if;
  if not exists (select 1 from emergency_contact where student_id = s.id and deleted_at is null) then
    raise exception 'INVALID: add an emergency contact for % first', s.first_name using errcode = 'check_violation';
  end if;
  -- A pack counts once paid, or while the family is within its limit.
  select p.* into pk from pack_purchase p left join invoice i on i.id = p.invoice_id
   where p.student_id = s.id and p.remaining > 0 and p.expires_on >= cs.starts_at::date
     and (i.id is null or i.status = 'paid' or app.on_account_ok(s.family_id, 0))
   order by p.expires_on limit 1 for update of p;
  if pk.id is not null then
    update pack_purchase set remaining = remaining - 1 where id = pk.id;
  elsif cs.price_minor > 0 then
    if not app.on_account_ok(s.family_id, cs.price_minor) then
      if not p_hold then
        raise exception 'INVALID: PAY_FIRST: please settle what is owed before booking more classes on account' using errcode = 'check_violation';
      end if;
      held := true;
    end if;
    inv := app.create_invoice_internal(s.family_id, jsonb_build_array(jsonb_build_object('kind', 'tuition',
             'description', cs.cname || ' — ' || to_char(cs.starts_at, 'FMDD Mon') || ' — ' || s.first_name,
             'quantity', 1, 'unit_minor', cs.price_minor, 'student_id', s.id, 'class_id', cs.class_id)),
             case when held then current_date else cs.starts_at::date end, null, 0, true, null);
  end if;
  insert into drop_in_booking (studio_id, session_id, student_id, pack_purchase_id, invoice_id, price_minor, booked_by, status, held_until)
  values (s.studio_id, cs.id, s.id, pk.id, inv, case when pk.id is null then cs.price_minor else 0 end, auth.uid(),
          case when held then 'held' else 'booked' end, case when held then now() + interval '30 minutes' end)
  returning id into bid;
  return jsonb_build_object('id', bid, 'paid_with', case when held then 'hold' when pk.id is not null then 'pack' when inv is not null then 'invoice' else 'free' end,
                            'invoice_id', inv, 'pack_left', case when pk.id is not null then pk.remaining - 1 end);
end $$;
revoke all on function app.book_drop_in_unchecked(uuid, uuid, boolean) from public, authenticated, anon;

create or replace function app.book_drop_in(p_session uuid, p_student uuid) returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not exists (select 1 from student s where s.id = p_student and s.deleted_at is null
                   and (s.id in (select app.guardian_student_ids()) or app.is_admin(s.studio_id))) then
    raise exception 'FORBIDDEN: not your dancer' using errcode = 'insufficient_privilege';
  end if;
  return app.book_drop_in_unchecked(p_session, p_student, false);
end $$;

-- Paying the invoice confirms a held place.
create or replace function app.on_invoice_paid_confirm_hold() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.status = 'paid' and old.status <> 'paid' then
    update drop_in_booking set status = 'booked', held_until = null where invoice_id = new.id and status = 'held';
  end if;
  return null;
end $$;
create trigger invoice_paid_confirm_hold after update of status on invoice
  for each row execute function app.on_invoice_paid_confirm_hold();

create or replace function app.public_adult_drop_in(p_slug text, p_session uuid, p_form jsonb) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare st studio; fam uuid; kid uuid; r jsonb;
begin
  select * into st from studio where slug = lower(p_slug) and deleted_at is null;
  if st.id is null or not app.studio_writable(st.id) then raise exception 'NOT_FOUND: that school' using errcode = 'no_data_found'; end if;
  if coalesce(p_form ->> 'website', '') <> '' then return 'ok'; end if;
  if coalesce(btrim(p_form ->> 'name'), '') = '' or coalesce(btrim(p_form ->> 'phone'), '') = ''
     or coalesce(p_form ->> 'email', '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or coalesce(btrim(p_form ->> 'emergency_phone'), '') = '' then
    raise exception 'INVALID: please give your name, email, phone and someone to ring in an emergency' using errcode = 'check_violation';
  end if;
  if not exists (select 1 from app.drop_in_sessions(st.id) d where d.session_id = p_session) then
    raise exception 'INVALID: that class is full or no longer open — please pick another' using errcode = 'check_violation';
  end if;
  perform app.public_guard(st.id, 'drop_in', p_form);
  select g.family_id into fam from guardian g where g.studio_id = st.id and lower(g.email) = lower(btrim(p_form ->> 'email')) and g.deleted_at is null limit 1;
  if fam is null then
    insert into family (studio_id, name) values (st.id, regexp_replace(btrim(p_form ->> 'name'), '^.*\s', '') || ' (adult)') returning id into fam;
    insert into guardian (studio_id, family_id, full_name, email, phone, is_primary, relationship, marketing_consent)
    values (st.id, fam, btrim(p_form ->> 'name'), lower(btrim(p_form ->> 'email')), btrim(p_form ->> 'phone'), true, 'Self',
            coalesce(p_form ->> 'marketing', '') in ('true', 't', 'yes', 'on'));
    insert into student (studio_id, family_id, first_name, last_name, date_of_birth)
    values (st.id, fam, split_part(btrim(p_form ->> 'name'), ' ', 1),
            coalesce(nullif(regexp_replace(btrim(p_form ->> 'name'), '^\S+\s*', ''), ''), '—'),
            coalesce((p_form ->> 'date_of_birth')::date, current_date - interval '30 years')) returning id into kid;
    insert into emergency_contact (studio_id, student_id, full_name, phone, priority)
    values (st.id, kid, coalesce(nullif(btrim(p_form ->> 'emergency_name'), ''), 'Emergency contact'), btrim(p_form ->> 'emergency_phone'), 1);
  else
    select id into kid from student where family_id = fam and deleted_at is null order by created_at limit 1;
  end if;
  r := app.book_drop_in_unchecked(p_session, kid, true);
  return case when r ->> 'paid_with' = 'hold' then 'held' else 'ok' end;
end $$;

-- ── Retention ──────────────────────────────────────────────────────────────
alter table retention_policy add column prospect_days smallint not null default 90 check (prospect_days between 30 and 730);
alter table retention_policy add column concern_months smallint check (concern_months is null or concern_months between 12 and 600);

drop function if exists app.apply_retention(uuid, boolean);
create function app.apply_retention(p_studio uuid, p_apply boolean default false)
  returns table (step text, student_id uuid, who text, left_on date)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare pol retention_policy; r record;
begin
  if not app.has_role(p_studio, 'owner') then
    raise exception 'FORBIDDEN: only the owner runs data retention' using errcode = 'insufficient_privilege';
  end if;
  select * into pol from retention_policy where studio_id = p_studio;
  for r in select s.id, s.first_name || ' ' || s.last_name as who, app.leaver_since(s.id) as since,
                  exists (select 1 from medical_record m where m.student_id = s.id and m.deleted_at is null) as has_medical,
                  s.first_name = 'Former' as anonymised
             from student s join family f on f.id = s.family_id
            where s.studio_id = p_studio and s.deleted_at is null and not f.is_prospect loop
    continue when r.since is null;
    if r.has_medical and r.since < current_date - make_interval(months => pol.medical_months) then
      step := 'medical'; student_id := r.id; who := r.who; left_on := r.since; return next;
      if p_apply then
        delete from medical_record where medical_record.student_id = r.id;
        insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
        values (p_studio, auth.uid(), 'retention', 'medical_record', r.id, 'Medical record deleted: left ' || r.since);
      end if;
    end if;
    if not r.anonymised and r.since < current_date - make_interval(months => pol.personal_months) then
      step := 'anonymise'; student_id := r.id; who := r.who; left_on := r.since; return next;
      if p_apply then
        delete from emergency_contact where emergency_contact.student_id = r.id;
        delete from consent_record where consent_record.student_id = r.id;
        delete from student_reflection where student_reflection.student_id = r.id;
        update feedback_note set private_note = null, going_well = null, work_on = null where feedback_note.student_id = r.id;
        update student set first_name = 'Former', last_name = 'student',
               date_of_birth = make_date(extract(year from date_of_birth)::int, 1, 1), user_id = null, login_enabled = false,
               updated_at = now() where id = r.id;
        insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
        values (p_studio, auth.uid(), 'retention', 'student', r.id, 'Details anonymised: left ' || r.since);
      end if;
    end if;
  end loop;

  -- Prospects who never went further.
  for r in select e.id, e.child_name, e.contact_name, greatest(e.updated_at, (select max(cs.starts_at) from trial t
                  join class_session cs on cs.id = t.session_id where t.enquiry_id = e.id))::date last_seen
             from enquiry e where e.studio_id = p_studio and e.deleted_at is null and e.stage <> 'enrolled' loop
    continue when r.last_seen >= current_date - pol.prospect_days;
    step := 'prospect'; student_id := null; who := coalesce(r.child_name, r.contact_name); left_on := r.last_seen; return next;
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
              and not exists (select 1 from invoice i where i.family_id = f.id and i.deleted_at is null) loop
    step := 'prospect'; student_id := null; who := r.name; left_on := r.made; return next;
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

  -- Families whose children have all been anonymised and whose last invoice
  -- is past the financial period.
  for r in select f.id, f.name, (select max(coalesce(i.issued_on, i.created_at::date)) from invoice i where i.family_id = f.id) last_inv
             from family f where f.studio_id = p_studio and f.deleted_at is null and not f.is_prospect and f.name <> 'Former family'
              and exists (select 1 from student s where s.family_id = f.id)
              and not exists (select 1 from student s where s.family_id = f.id and s.deleted_at is null and s.first_name <> 'Former') loop
    continue when r.last_inv is not null and r.last_inv >= current_date - make_interval(months => pol.financial_months);
    step := 'financial'; student_id := null; who := r.name; left_on := r.last_inv; return next;
    if p_apply then
      update guardian set full_name = 'Former guardian', email = null, phone = null, user_id = null where family_id = r.id;
      update family set name = 'Former family', address_line1 = null, address_line2 = null, city = null, postcode = null, notes = null
       where id = r.id;
      insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
      values (p_studio, auth.uid(), 'retention', 'family', r.id, 'Family details anonymised; invoices kept');
    end if;
  end loop;

  -- Closed safeguarding concerns, once the school has set a period.
  if pol.concern_months is not null then
    for r in select c.id, c.updated_at::date closed from safeguarding_concern c
              where c.studio_id = p_studio and c.status = 'closed'
                and c.updated_at < now() - make_interval(months => pol.concern_months) loop
      step := 'concern'; student_id := null; who := 'Closed concern'; left_on := r.closed; return next;
      if p_apply then
        delete from safeguarding_concern where id = r.id;
        insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
        values (p_studio, auth.uid(), 'retention', 'safeguarding_concern', r.id, 'Closed concern deleted: closed ' || r.closed);
      end if;
    end loop;
  end if;

  if p_apply then update retention_policy set last_run_at = now() where studio_id = p_studio; end if;
end $$;

create or replace function app.tick() returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s record; auto int := 0; released int := 0; checks int := 0; holds int;
begin
  holds := app.expire_held_drop_ins();
  for s in select id from studio where deleted_at is null and app.studio_writable(id) loop
    auto := auto + coalesce(app.run_automations(s.id), 0);
    released := released + app.release_scheduled(s.id);
    checks := checks + app.remind_staff_checks(s.id);
    perform app.award_event_milestones(s.id);
  end loop;
  return jsonb_build_object('automations', auto, 'released', released, 'staff_checks', checks, 'holds_lapsed', holds, 'at', now());
end $$;

revoke all on function app.family_owed(uuid), app.on_account_ok(uuid, bigint), app.expire_held_drop_ins(), app.apply_retention(uuid, boolean) from public;
revoke all on function app.expire_held_drop_ins() from authenticated, anon;
grant execute on function app.family_owed(uuid), app.on_account_ok(uuid, bigint) to authenticated;
grant execute on function app.apply_retention(uuid, boolean) to authenticated;
grant execute on function app.expire_held_drop_ins() to service_role;

-- ── 0041_threads_scope_digest_feed.sql ────────────────────────────────────
-- ============================================================================
-- 0041 · Teacher threads, notifications per school, daily digest, calendar
--        subscription (R-054, R-051, R-037, R-036)
-- ----------------------------------------------------------------------------
-- Teacher threads: a family replying to a teacher's message marks it as a
-- reply. The teacher who wrote the original reads that reply (and can answer
-- it); the office reads everything in the family's conversation as before.
-- There is still no private channel: every message sits in the family's
-- conversation with the studio.
--
-- Notifications follow the chosen school. People in two schools see a count
-- for the other one instead, and switch to read it.
--
-- Digest: someone who prefers fewer emails gets one a day, at 5pm school
-- time, listing what is new. Urgent notices (a class cancelled today, a
-- safeguarding alert) still go straight away.
--
-- Calendar: each person can make a private subscription link. The link
-- carries a random token, not who they are; making a new link retires the
-- old one. The hosted server renders the feed (server/calendar-feed.mts)
-- from app.calendar_feed().
-- ============================================================================

-- ── Teacher threads ────────────────────────────────────────────────────────
alter table communication add column reply_to uuid references communication(id) on delete set null;
create index communication_reply_to on communication (reply_to) where reply_to is not null;

-- Messages a teacher wrote, through any number of replies, stay theirs to read.
create or replace function app.my_thread_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with recursive t(id) as (
    select c.id from communication c where c.kind = 'direct' and c.sent_by = auth.uid() and c.deleted_at is null
       and app.in_scope(c.studio_id) and app.is_staff(c.studio_id)
    union
    select c.id from communication c join t on c.reply_to = t.id where c.deleted_at is null
  )
  select id from t;
$$;
create policy comm_teacher_thread on communication for select
  using (deleted_at is null and kind = 'direct' and id in (select app.my_thread_ids()));

-- The threads, with the family's name (teachers cannot read the family table).
create or replace function app.my_threads()
  returns table (id uuid, reply_to uuid, family_id uuid, family_name text, subject text, body text,
                 sent_at timestamptz, inbound boolean, sender text, mine boolean)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select c.id, c.reply_to, c.family_id, f.name, c.subject, c.body, c.sent_at, c.inbound,
         app.sender_name(c.sent_by, c.studio_id), c.sent_by = auth.uid()
    from communication c join family f on f.id = c.family_id
   where c.id in (select app.my_thread_ids()) order by c.sent_at;
$$;

-- A family's reply must answer a message in their own conversation.
create or replace function app.check_reply_to() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.reply_to is null then return new; end if;
  if not exists (select 1 from communication p where p.id = new.reply_to and p.family_id is not distinct from new.family_id and p.kind = 'direct') then
    raise exception 'INVALID: that reply does not belong to this conversation' using errcode = 'check_violation';
  end if;
  return new;
end $$;
create trigger communication_reply_check before insert on communication for each row execute function app.check_reply_to();

-- The teacher hears about a reply.
create or replace function app.on_reply_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p communication; fam text;
begin
  if new.reply_to is null or not new.inbound then return null; end if;
  select * into p from communication where id = new.reply_to;
  if p.sent_by is null or not app.is_staff_user(p.sent_by, p.studio_id) or app.is_admin_user(p.sent_by, p.studio_id) then return null; end if;
  select name into fam from family where id = new.family_id;
  insert into notification (studio_id, user_id, kind, title, body, href)
  values (new.studio_id, p.sent_by, 'message', 'Reply from the ' || coalesce(fam, 'family'), left(new.body, 140), '/teach/messages');
  return null;
end $$;
create trigger communication_reply_notify after insert on communication for each row execute function app.on_reply_notify();

create or replace function app.is_staff_user(p_user uuid, p_studio uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (select 1 from membership m where m.user_id = p_user and m.studio_id = p_studio and m.deleted_at is null
                   and m.role in ('owner', 'admin', 'teacher'));
$$;
create or replace function app.is_admin_user(p_user uuid, p_studio uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (select 1 from membership m where m.user_id = p_user and m.studio_id = p_studio and m.deleted_at is null
                   and m.role in ('owner', 'admin'));
$$;

-- A teacher answers a reply in the same thread.
create or replace function app.teacher_reply(p_to uuid, p_body text) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r communication; mid uuid;
begin
  select * into r from communication where id = p_to and deleted_at is null;
  if r.id is null or not (r.id in (select app.my_thread_ids())) or not app.is_staff(r.studio_id) then
    raise exception 'FORBIDDEN: you can answer replies to your own messages' using errcode = 'insufficient_privilege';
  end if;
  if coalesce(btrim(p_body), '') = '' then raise exception 'INVALID: a message needs something in it' using errcode = 'check_violation'; end if;
  insert into communication (studio_id, kind, family_id, subject, body, sent_by, reply_to)
  values (r.studio_id, 'direct', r.family_id, case when r.subject is null then null when r.subject ~ '^Re: ' then r.subject else 'Re: ' || r.subject end,
          btrim(p_body), auth.uid(), r.id)
  returning id into mid;
  return mid;
end $$;

-- ── Notifications follow the chosen school ─────────────────────────────────
drop policy notification_own on notification;
create policy notification_own on notification for select
  using (deleted_at is null and user_id = auth.uid() and app.in_scope(studio_id));
drop policy notification_own_update on notification;
create policy notification_own_update on notification for update
  using (user_id = auth.uid() and app.in_scope(studio_id)) with check (user_id = auth.uid());

create or replace function app.other_school_notifications()
  returns table (studio_id uuid, name text, unread int)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select n.studio_id, s.name, count(*)::int from notification n join studio s on s.id = n.studio_id
   where n.user_id = auth.uid() and n.deleted_at is null and n.read_at is null and not app.in_scope(n.studio_id)
   group by n.studio_id, s.name order by s.name;
$$;

-- ── Daily digest ───────────────────────────────────────────────────────────
alter table user_account add column email_digest boolean not null default false;
alter table user_account add column last_digest_at timestamptz;

create or replace function app.set_email_digest(p_on boolean) returns void
  language sql security definer set search_path = public, app, pg_temp as $$
  update user_account set email_digest = p_on, last_digest_at = coalesce(last_digest_at, now()) where id = auth.uid();
$$;

create or replace function app.on_notification_email() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare u user_account; urgent boolean;
begin
  if current_setting('app.quiet', true) = 'on' then return null; end if;
  select * into u from user_account where id = new.user_id and deleted_at is null;
  if u.id is null or coalesce(u.email, '') !~ '@' then return null; end if;
  if not app.wants(new.user_id, new.kind, 'email') then return null; end if;
  urgent := new.kind in ('schedule_change', 'safeguarding') and new.title ~* '^(cancelled|urgent)';
  if u.email_digest and not urgent then return null; end if;      -- waits for the day's digest
  insert into outbound_message (studio_id, channel, to_name, to_address, subject, body, user_id, notification_id, not_before)
  values (new.studio_id, 'email', u.full_name, u.email, new.title,
          coalesce(new.body, '') || E'\n\nOpen Swayvo to see more.', u.id, new.id,
          case when urgent then now() else app.after_quiet(u.id, new.studio_id) end);
  return null;
end $$;

-- One email per person per school per day, from 5pm school time, listing
-- what arrived since the last one and is still unread.
create or replace function app.send_digests() returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r record; n int := 0;
begin
  for r in
    select u.id, u.full_name, u.email, x.studio_id, st.name school,
           string_agg('• ' || x.title || coalesce(' — ' || left(x.body, 120), ''), E'\n' order by x.created_at) lines, count(*) k
      from user_account u
      join notification x on x.user_id = u.id and x.deleted_at is null and x.read_at is null
                          and x.created_at > coalesce(u.last_digest_at, now() - interval '1 day')
      join studio st on st.id = x.studio_id
     where u.email_digest and u.deleted_at is null and coalesce(u.email, '') ~ '@'
       and (now() at time zone coalesce(st.timezone, 'Europe/London'))::time >= time '17:00'
       and coalesce((u.last_digest_at at time zone coalesce(st.timezone, 'Europe/London'))::date, date '2000-01-01')
           < (now() at time zone coalesce(st.timezone, 'Europe/London'))::date
       and app.wants(u.id, x.kind, 'email')
     group by u.id, u.full_name, u.email, x.studio_id, st.name
  loop
    insert into outbound_message (studio_id, channel, to_name, to_address, subject, body, user_id, not_before)
    values (r.studio_id, 'email', r.full_name, r.email, r.school || ': ' || r.k || ' update' || case when r.k = 1 then '' else 's' end || ' today',
            'Here is what is new today:' || E'\n\n' || r.lines || E'\n\nOpen Swayvo to see more. You chose one email a day; change this in your notification settings.',
            r.id, app.after_quiet(r.id, r.studio_id));
    update user_account set last_digest_at = now() where id = r.id;
    n := n + 1;
  end loop;
  return n;
end $$;

create or replace function app.tick() returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s record; auto int := 0; released int := 0; checks int := 0; holds int; digests int;
begin
  holds := app.expire_held_drop_ins();
  for s in select id from studio where deleted_at is null and app.studio_writable(id) loop
    auto := auto + coalesce(app.run_automations(s.id), 0);
    released := released + app.release_scheduled(s.id);
    checks := checks + app.remind_staff_checks(s.id);
    perform app.award_event_milestones(s.id);
  end loop;
  digests := app.send_digests();
  return jsonb_build_object('automations', auto, 'released', released, 'staff_checks', checks,
                            'holds_lapsed', holds, 'digests', digests, 'at', now());
end $$;

-- ── Calendar subscription ─────────────────────────────────────────────────
create table calendar_token (
  token      text primary key,
  user_id    uuid not null references user_account(id) on delete cascade,
  studio_id  uuid not null references studio(id) on delete cascade,
  role       text not null,
  created_at timestamptz not null default now(),
  revoked_at timestamptz,
  last_used_at timestamptz
);
create unique index calendar_token_live on calendar_token (user_id, studio_id) where revoked_at is null;
alter table calendar_token enable row level security; alter table calendar_token force row level security;
create policy calendar_token_own on calendar_token for select using (user_id = auth.uid() and revoked_at is null);
grant select on calendar_token to authenticated;
grant all on calendar_token to service_role;

-- A new link (and the old one stops working).
create or replace function app.issue_calendar_token(p_studio uuid) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare tok text; r text;
begin
  r := case when app.is_staff(p_studio) then 'staff'
            when exists (select 1 from guardian g where g.user_id = auth.uid() and g.studio_id = p_studio and g.deleted_at is null) then 'guardian'
            when exists (select 1 from student s where s.user_id = auth.uid() and s.studio_id = p_studio and s.deleted_at is null) then 'student' end;
  if auth.uid() is null or r is null then raise exception 'FORBIDDEN: not a member of that school' using errcode = 'insufficient_privilege'; end if;
  update calendar_token set revoked_at = now() where user_id = auth.uid() and studio_id = p_studio and revoked_at is null;
  tok := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  insert into calendar_token (token, user_id, studio_id, role) values (tok, auth.uid(), p_studio, r);
  return tok;
end $$;

create or replace function app.revoke_calendar_token(p_studio uuid) returns void
  language sql security definer set search_path = public, app, pg_temp as $$
  update calendar_token set revoked_at = now() where user_id = auth.uid() and studio_id = p_studio and revoked_at is null;
$$;

-- The feed: the next 120 days and the last 14, cancellations included so a
-- calendar app can mark them. Only ever what that person could see in the app.
create or replace function app.calendar_feed(p_token text)
  returns table (uid text, title text, starts_at timestamptz, ends_at timestamptz, location text, status text, description text, calendar_name text)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare t calendar_token; sname text;
begin
  select * into t from calendar_token where token = p_token and revoked_at is null;
  if t.token is null then raise exception 'NOT_FOUND: that calendar link has been replaced or turned off' using errcode = 'no_data_found'; end if;
  update calendar_token set last_used_at = now() where token = p_token;
  select name into sname from studio where id = t.studio_id;
  return query
  with mine as (
    -- Staff: classes they teach or cover.
    select cs.id sid, null::text who from class_session cs join class c on c.id = cs.class_id
      join staff_member sm on sm.id = coalesce(cs.teacher_id, c.teacher_id)
     where t.role = 'staff' and sm.user_id = t.user_id and c.studio_id = t.studio_id
    union
    -- Families: each child's classes, and their drop-ins.
    select cs.id, s.first_name from class_session cs join enrolment e on e.class_id = cs.class_id and e.status = 'active' and e.deleted_at is null
      join student s on s.id = e.student_id and s.deleted_at is null
      join guardian g on g.family_id = s.family_id and g.user_id = t.user_id and g.deleted_at is null
     where t.role = 'guardian' and s.studio_id = t.studio_id
    union
    select d.session_id, s.first_name from drop_in_booking d join student s on s.id = d.student_id
      join guardian g on g.family_id = s.family_id and g.user_id = t.user_id and g.deleted_at is null
     where t.role = 'guardian' and d.status = 'booked' and s.studio_id = t.studio_id
    union
    select cs.id, null from class_session cs join enrolment e on e.class_id = cs.class_id and e.status = 'active' and e.deleted_at is null
      join student s on s.id = e.student_id and s.user_id = t.user_id and s.deleted_at is null
     where t.role = 'student' and s.studio_id = t.studio_id
  )
  select cs.id::text || '@sanaa', c.name || coalesce(' — ' || string_agg(distinct m.who, ', '), ''),
         cs.starts_at, cs.ends_at, coalesce(r.name || ', ', '') || coalesce(l.name, ''),
         case when cs.status = 'cancelled' then 'CANCELLED' else 'CONFIRMED' end,
         case when cs.status = 'cancelled' then 'This class is cancelled.' else null end, sname
    from mine m join class_session cs on cs.id = m.sid and cs.deleted_at is null
    join class c on c.id = cs.class_id
    left join room r on r.id = coalesce(cs.room_id, c.room_id)
    left join location l on l.id = c.location_id
   where cs.starts_at between now() - interval '14 days' and now() + interval '120 days'
   group by cs.id, c.name, cs.starts_at, cs.ends_at, r.name, l.name, cs.status
   order by cs.starts_at;
end $$;

revoke all on function app.my_thread_ids(), app.my_threads(), app.teacher_reply(uuid, text), app.other_school_notifications(),
  app.set_email_digest(boolean), app.send_digests(), app.issue_calendar_token(uuid), app.revoke_calendar_token(uuid),
  app.calendar_feed(text), app.is_staff_user(uuid, uuid), app.is_admin_user(uuid, uuid) from public;
grant execute on function app.my_thread_ids(), app.my_threads(), app.teacher_reply(uuid, text), app.other_school_notifications(),
  app.set_email_digest(boolean), app.issue_calendar_token(uuid), app.revoke_calendar_token(uuid) to authenticated;
grant execute on function app.calendar_feed(text) to anon, authenticated, service_role;
grant execute on function app.send_digests() to service_role;

-- ── 0042_exams_events_practice.sql ────────────────────────────────────────
-- ============================================================================
-- 0042 · Exams, show depth, practice (R-058, R-057, R-059)
-- ----------------------------------------------------------------------------
-- Exams: a school records an exam session (board, date, venue, fee) and
-- enters children for a grade. Grade names are typed by the school — no
-- syllabus text is copied. Results arrive as a band (pass, merit,
-- distinction…) and an optional mark; a pass becomes a milestone. Fees go
-- on the family's account in one step.
--
-- Shows: costume items with each dancer's size and where the costume is;
-- a register for rehearsals with medical markers; a printable programme that
-- names a child only with their family's photography consent; and audience
-- tickets, which families book against an invoice (card payment comes with
-- the payments module).
--
-- Practice: a student (or their parent) logs practice; their teachers see a
-- weekly total. A teacher or the office can attach a demonstration link to a
-- skill. Students never upload video.
-- ============================================================================

-- ── Exams ──────────────────────────────────────────────────────────────────
create table exam_session (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  board       text not null,                         -- RAD, ISTD, IDTA, BTDA, or the school's own
  title       text not null,
  exam_on     date not null,
  venue       text,
  entries_close_on date,
  created_by  uuid references user_account(id) on delete set null,
  created_at  timestamptz not null default now(),
  deleted_at  timestamptz
);
create table exam_entry (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  session_id  uuid not null references exam_session(id) on delete cascade,
  student_id  uuid not null references student(id) on delete cascade,
  grade       text not null,                         -- "Grade 3", "Intermediate Foundation"…
  framework_id uuid references skill_framework(id) on delete set null,
  fee_minor   integer not null default 0 check (fee_minor >= 0),
  status      text not null default 'entered' check (status in ('entered', 'withdrawn', 'sat')),
  result      text check (result is null or result in ('distinction', 'merit', 'pass', 'commended', 'highly_commended', 'not_yet')),
  mark        smallint check (mark is null or mark between 0 and 100),
  certificate_received boolean not null default false,
  invoice_id  uuid references invoice(id) on delete set null,
  entered_by  uuid references user_account(id) on delete set null,
  created_at  timestamptz not null default now(),
  unique (session_id, student_id, grade)
);
alter table exam_session enable row level security; alter table exam_session force row level security;
alter table exam_entry enable row level security;   alter table exam_entry force row level security;
create policy exam_session_read on exam_session for select using (deleted_at is null and studio_id in (select app.studio_ids()));
create policy exam_session_admin on exam_session for all using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
create policy exam_entry_read on exam_entry for select using (
  app.is_admin(studio_id) or student_id in (select app.guardian_student_ids()) or student_id = app.student_self_id()
  or (app.has_role(studio_id, 'teacher') and student_id in (select app.teacher_student_ids())));
grant select, insert, update on exam_session to authenticated;
grant select on exam_entry to authenticated;
grant all on exam_session, exam_entry to service_role;
create or replace function app.stamp_exam_session() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin new.created_by := coalesce(new.created_by, auth.uid()); return new; end $$;
create trigger exam_session_stamp before insert on exam_session for each row execute function app.stamp_exam_session();

-- Teachers enter children they teach; the office anyone.
create or replace function app.enter_exam(p_session uuid, p_student uuid, p_grade text, p_fee int default 0, p_framework uuid default null) returns uuid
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
  values (x.studio_id, x.id, s.id, btrim(p_grade), greatest(coalesce(p_fee, 0), 0), p_framework, auth.uid())
  on conflict (session_id, student_id, grade) do update set status = 'entered' returning id into eid;
  perform app.notify_family(s.family_id, 'milestone', s.first_name || ' is entered for ' || x.board || ' ' || btrim(p_grade),
                            to_char(x.exam_on, 'FMDay DD FMMonth') || coalesce(' at ' || x.venue, ''), '/family/children');
  return eid;
end $$;

create or replace function app.exam_result(p_entry uuid, p_result text, p_mark int default null) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare e exam_entry; x exam_session; s student;
begin
  select * into e from exam_entry where id = p_entry;
  select * into x from exam_session where id = e.session_id;
  select * into s from student where id = e.student_id;
  if e.id is null or not (app.is_admin(e.studio_id) or (app.has_role(e.studio_id, 'teacher') and e.student_id in (select app.teacher_student_ids()))) then
    raise exception 'FORBIDDEN: not your student' using errcode = 'insufficient_privilege';
  end if;
  update exam_entry set result = p_result, mark = p_mark, status = 'sat' where id = e.id;
  if p_result is not null and p_result <> 'not_yet' then
    perform app.award_milestone(s.id, 'exam:' || lower(x.board) || ':' || lower(e.grade),
      x.board || ' ' || e.grade || ' — ' || initcap(replace(p_result, '_', ' ')), x.exam_on);
  end if;
end $$;

create or replace function app.withdraw_exam(p_entry uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare e exam_entry;
begin
  select * into e from exam_entry where id = p_entry;
  if e.id is null or not (app.is_admin(e.studio_id) or (app.has_role(e.studio_id, 'teacher') and e.student_id in (select app.teacher_student_ids()))) then
    raise exception 'FORBIDDEN: not your student' using errcode = 'insufficient_privilege';
  end if;
  update exam_entry set status = 'withdrawn' where id = e.id;
end $$;

-- One invoice per family for the session's fees, once each.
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
    n := n + 1;
  end loop;
  return n;
end $$;

-- ── Shows: costumes ────────────────────────────────────────────────────────
create table costume_item (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  event_id    uuid not null references studio_event(id) on delete cascade,
  routine_id  uuid references event_routine(id) on delete cascade,
  name        text not null,
  sizes       text[] not null default array['Age 3–4', 'Age 5–6', 'Age 7–8', 'Age 9–10', 'Age 11–12', 'Age 13+', 'Adult S', 'Adult M', 'Adult L'],
  price_minor integer not null default 0 check (price_minor >= 0),
  created_at  timestamptz not null default now(),
  deleted_at  timestamptz
);
create table costume_order (
  item_id     uuid not null references costume_item(id) on delete cascade,
  student_id  uuid not null references student(id) on delete cascade,
  size        text,
  status      text not null default 'needed' check (status in ('needed', 'ordered', 'arrived', 'given', 'returned')),
  note        text,
  updated_at  timestamptz not null default now(),
  primary key (item_id, student_id)
);
alter table costume_item enable row level security;  alter table costume_item force row level security;
alter table costume_order enable row level security; alter table costume_order force row level security;
create policy costume_item_read on costume_item for select using (deleted_at is null and studio_id in (select app.studio_ids()));
create policy costume_item_admin on costume_item for all using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
create policy costume_order_read on costume_order for select using (
  student_id in (select app.guardian_student_ids())
  or exists (select 1 from costume_item i where i.id = item_id and app.is_staff(i.studio_id)));
create policy costume_order_admin on costume_order for all
  using (exists (select 1 from costume_item i where i.id = item_id and app.is_admin(i.studio_id)))
  with check (exists (select 1 from costume_item i where i.id = item_id and app.is_admin(i.studio_id)));
grant select, insert, update on costume_item to authenticated;
grant select, insert, update, delete on costume_order to authenticated;
grant all on costume_item, costume_order to service_role;
create trigger costume_item_stamp before insert on costume_item for each row execute function app.stamp_event_child();

-- Who needs what: every dancer in the routine (or, with no routine, every
-- confirmed dancer in the show) gets a line.
create or replace function app.costume_list(p_event uuid)
  returns table (item_id uuid, item text, routine text, student_id uuid, dancer text, size text, status text, sizes text[])
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare ev studio_event;
begin
  select * into ev from studio_event where id = p_event;
  if not app.is_staff(ev.studio_id) then raise exception 'FORBIDDEN: staff only' using errcode = 'insufficient_privilege'; end if;
  return query
  select i.id, i.name, r.title, s.id, s.first_name || ' ' || s.last_name, o.size, coalesce(o.status, 'needed'), i.sizes
    from costume_item i
    left join event_routine r on r.id = i.routine_id
    join student s on s.id in (
      select rd.student_id from routine_dancer rd where rd.routine_id = i.routine_id
      union select p.student_id from event_participant p where i.routine_id is null and p.event_id = i.event_id
             and p.status = 'confirmed' and p.deleted_at is null)
    left join costume_order o on o.item_id = i.id and o.student_id = s.id
   where i.event_id = p_event and i.deleted_at is null
   order by i.name, s.first_name, s.last_name;
end $$;

-- A parent gives their child's size; the office tracks the rest.
create or replace function app.set_costume_size(p_item uuid, p_student uuid, p_size text) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare i costume_item;
begin
  select * into i from costume_item where id = p_item and deleted_at is null;
  if i.id is null or not (p_student in (select app.guardian_student_ids()) or app.is_admin(i.studio_id)) then
    raise exception 'FORBIDDEN: not your dancer' using errcode = 'insufficient_privilege';
  end if;
  if p_size is not null and not (p_size = any(i.sizes)) then raise exception 'INVALID: choose one of the sizes listed' using errcode = 'check_violation'; end if;
  insert into costume_order (item_id, student_id, size) values (i.id, p_student, p_size)
  on conflict (item_id, student_id) do update set size = excluded.size, updated_at = now();
end $$;

-- ── Shows: rehearsal registers ─────────────────────────────────────────────
create table rehearsal_attendance (
  rehearsal_id uuid not null references studio_event(id) on delete cascade,
  student_id   uuid not null references student(id) on delete cascade,
  status       attendance_status not null,
  marked_by    uuid references user_account(id) on delete set null,
  marked_at    timestamptz not null default now(),
  primary key (rehearsal_id, student_id)
);
alter table rehearsal_attendance enable row level security; alter table rehearsal_attendance force row level security;
create policy rehearsal_attendance_read on rehearsal_attendance for select using (
  student_id in (select app.guardian_student_ids())
  or exists (select 1 from studio_event e where e.id = rehearsal_id and app.is_staff(e.studio_id)));
grant select on rehearsal_attendance to authenticated;
grant all on rehearsal_attendance to service_role;

create or replace function app.rehearsal_register(p_rehearsal uuid)
  returns table (student_id uuid, first_name text, last_name text, routines text, status attendance_status,
                 has_medical boolean, requires_alert boolean)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare r studio_event;
begin
  select * into r from studio_event where id = p_rehearsal and parent_event_id is not null and deleted_at is null;
  if r.id is null then raise exception 'NOT_FOUND: that rehearsal' using errcode = 'no_data_found'; end if;
  if not app.is_staff(r.studio_id) then raise exception 'FORBIDDEN: staff only' using errcode = 'insufficient_privilege'; end if;
  return query
  select s.id, coalesce(s.preferred_name, s.first_name), s.last_name,
         (select string_agg(rt.title, ', ' order by rt.position) from event_routine rt join routine_dancer rd on rd.routine_id = rt.id
           where rt.event_id = r.parent_event_id and rd.student_id = s.id and rt.deleted_at is null),
         ra.status,
         exists (select 1 from medical_record m where m.student_id = s.id and m.deleted_at is null),
         coalesce((select bool_or(m.requires_alert) from medical_record m where m.student_id = s.id and m.deleted_at is null), false)
    from event_participant p join student s on s.id = p.student_id and s.deleted_at is null
    left join rehearsal_attendance ra on ra.rehearsal_id = r.id and ra.student_id = s.id
   where p.event_id = r.parent_event_id and p.status = 'confirmed' and p.deleted_at is null
   order by s.first_name, s.last_name;
end $$;

create or replace function app.mark_rehearsal(p_rehearsal uuid, p_student uuid, p_status attendance_status) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r studio_event;
begin
  select * into r from studio_event where id = p_rehearsal and parent_event_id is not null;
  if r.id is null or not app.is_staff(r.studio_id) then raise exception 'FORBIDDEN: staff only' using errcode = 'insufficient_privilege'; end if;
  if not exists (select 1 from event_participant p where p.event_id = r.parent_event_id and p.student_id = p_student and p.status = 'confirmed') then
    raise exception 'INVALID: that dancer is not in this show' using errcode = 'check_violation';
  end if;
  insert into rehearsal_attendance (rehearsal_id, student_id, status, marked_by) values (r.id, p_student, p_status, auth.uid())
  on conflict (rehearsal_id, student_id) do update set status = excluded.status, marked_by = excluded.marked_by, marked_at = now();
end $$;

-- ── Shows: programme ───────────────────────────────────────────────────────
-- Names appear only with photography consent (the school's proxy for being
-- identified at a public performance); otherwise the routine says how many
-- other dancers are in it.
create or replace function app.event_programme(p_event uuid)
  returns table (running_order smallint, routine text, class_name text, dancers text, unnamed int)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare ev studio_event;
begin
  select * into ev from studio_event where id = p_event and deleted_at is null;
  if ev.id is null or not app.is_staff(ev.studio_id) then raise exception 'FORBIDDEN: staff only' using errcode = 'insufficient_privilege'; end if;
  return query
  select r.position, r.title, c.name,
         string_agg(coalesce(s.preferred_name, s.first_name) || ' ' || left(s.last_name, 1) || '.', ', ' order by s.first_name)
           filter (where app.has_consent(s.id, 'photography')),
         (count(s.id) filter (where not app.has_consent(s.id, 'photography')))::int
    from event_routine r left join class c on c.id = r.class_id
    left join routine_dancer rd on rd.routine_id = r.id
    left join student s on s.id = rd.student_id and s.deleted_at is null
   where r.event_id = ev.id and r.deleted_at is null
   group by r.id, r.position, r.title, c.name
   order by r.position, r.title;
end $$;

create or replace function app.has_consent(p_student uuid, p_kind consent_kind) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce((select c.granted from consent_record c where c.student_id = p_student and c.kind = p_kind
                    order by c.created_at desc limit 1), false);
$$;

-- ── Shows: audience tickets ────────────────────────────────────────────────
create table ticket_type (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  event_id    uuid not null references studio_event(id) on delete cascade,
  name        text not null,                         -- "Adult", "Child", "Matinee — adult"
  price_minor integer not null check (price_minor >= 0),
  capacity    integer check (capacity is null or capacity > 0),
  per_family_max smallint not null default 6 check (per_family_max between 1 and 50),
  created_at  timestamptz not null default now(),
  deleted_at  timestamptz
);
create table ticket_booking (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  ticket_type_id uuid not null references ticket_type(id) on delete cascade,
  family_id   uuid not null references family(id) on delete cascade,
  quantity    smallint not null check (quantity > 0),
  invoice_id  uuid references invoice(id) on delete set null,
  status      text not null default 'booked' check (status in ('booked', 'cancelled')),
  booked_by   uuid references user_account(id) on delete set null,
  created_at  timestamptz not null default now()
);
alter table ticket_type enable row level security;    alter table ticket_type force row level security;
alter table ticket_booking enable row level security; alter table ticket_booking force row level security;
create policy ticket_type_read on ticket_type for select using (deleted_at is null and studio_id in (select app.studio_ids()));
create policy ticket_type_admin on ticket_type for all using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
create policy ticket_booking_read on ticket_booking for select using (app.is_admin(studio_id) or family_id in (select app.guardian_family_ids()));
grant select, insert, update on ticket_type to authenticated;
grant select on ticket_booking to authenticated;
grant all on ticket_type, ticket_booking to service_role;
create trigger ticket_type_stamp before insert on ticket_type for each row execute function app.stamp_event_child();

create or replace function app.tickets_left(p_type uuid) returns int
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select case when t.capacity is null then null
              else t.capacity - coalesce((select sum(quantity) from ticket_booking b where b.ticket_type_id = t.id and b.status = 'booked'), 0) end::int
    from ticket_type t where t.id = p_type;
$$;

create or replace function app.book_tickets(p_type uuid, p_quantity int) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare t ticket_type; ev studio_event; fam uuid; had int; bid uuid; inv uuid;
begin
  select * into t from ticket_type where id = p_type and deleted_at is null for update;
  select * into ev from studio_event where id = t.event_id and deleted_at is null;
  if t.id is null or ev.id is null or ev.starts_at < now() then raise exception 'INVALID: tickets for this show are not on sale' using errcode = 'check_violation'; end if;
  select g.family_id into fam from guardian g where g.user_id = auth.uid() and g.studio_id = t.studio_id and g.deleted_at is null limit 1;
  if fam is null then raise exception 'FORBIDDEN: tickets are booked by families of the school' using errcode = 'insufficient_privilege'; end if;
  if coalesce(p_quantity, 0) < 1 then raise exception 'INVALID: how many tickets?' using errcode = 'check_violation'; end if;
  select coalesce(sum(quantity), 0) into had from ticket_booking where ticket_type_id = t.id and family_id = fam and status = 'booked';
  if had + p_quantity > t.per_family_max then
    raise exception 'INVALID: up to % % tickets per family', t.per_family_max, lower(t.name) using errcode = 'check_violation';
  end if;
  if app.tickets_left(t.id) is not null and app.tickets_left(t.id) < p_quantity then
    raise exception 'INVALID: only % left', app.tickets_left(t.id) using errcode = 'check_violation';
  end if;
  if t.price_minor > 0 then
    inv := app.create_invoice_internal(fam, jsonb_build_array(jsonb_build_object('kind', 'show_fee',
             'description', ev.title || ' — ' || p_quantity || ' × ' || t.name || ' ticket' || case when p_quantity = 1 then '' else 's' end,
             'quantity', p_quantity, 'unit_minor', t.price_minor, 'event_id', ev.id)), least(ev.starts_at::date, current_date + 7), null, 0, true, null);
  end if;
  insert into ticket_booking (studio_id, ticket_type_id, family_id, quantity, invoice_id, booked_by)
  values (t.studio_id, t.id, fam, p_quantity, inv, auth.uid()) returning id into bid;
  return bid;
end $$;

-- ── Practice and demonstrations ────────────────────────────────────────────
alter table framework_skill add column demo_url text check (demo_url is null or demo_url ~ '^https://');

create table practice_log (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  student_id  uuid not null references student(id) on delete cascade,
  practised_on date not null default current_date,
  minutes     smallint not null check (minutes between 1 and 600),
  what        text check (what is null or length(what) <= 200),
  logged_by   uuid references user_account(id) on delete set null,
  created_at  timestamptz not null default now(),
  check (practised_on <= current_date + 1)
);
create index practice_student on practice_log (student_id, practised_on desc);
alter table practice_log enable row level security; alter table practice_log force row level security;
create policy practice_read on practice_log for select using (
  student_id = app.student_self_id() or student_id in (select app.guardian_student_ids()) or app.is_admin(studio_id)
  or (app.has_role(studio_id, 'teacher') and student_id in (select app.teacher_student_ids())));
create policy practice_own_delete on practice_log for delete using (logged_by = auth.uid());
grant select, delete on practice_log to authenticated;
grant all on practice_log to service_role;

create or replace function app.log_practice(p_student uuid, p_minutes int, p_what text default null, p_on date default current_date) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; pid uuid;
begin
  select * into s from student where id = p_student and deleted_at is null;
  if s.id is null or not (s.id = app.student_self_id() or s.id in (select app.guardian_student_ids())) then
    raise exception 'FORBIDDEN: log practice for yourself or your own child' using errcode = 'insufficient_privilege';
  end if;
  insert into practice_log (studio_id, student_id, practised_on, minutes, what, logged_by)
  values (s.studio_id, s.id, coalesce(p_on, current_date), p_minutes, nullif(btrim(p_what), ''), auth.uid()) returning id into pid;
  return pid;
end $$;

-- Weekly totals for the children a teacher teaches (or the office: all).
create or replace function app.practice_weekly(p_weeks int default 4)
  returns table (student_id uuid, student_name text, week_start date, minutes int, sessions int)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.id, s.first_name || ' ' || s.last_name, date_trunc('week', p.practised_on)::date, sum(p.minutes)::int, count(*)::int
    from practice_log p join student s on s.id = p.student_id
   where p.practised_on >= date_trunc('week', current_date)::date - (greatest(p_weeks, 1) - 1) * 7
     and app.in_scope(p.studio_id)
     and (app.is_admin(p.studio_id) or (app.has_role(p.studio_id, 'teacher') and s.id in (select app.teacher_student_ids()))
          or s.id = app.student_self_id() or s.id in (select app.guardian_student_ids()))
   group by s.id, s.first_name, s.last_name, 3
   order by 3 desc, 2;
$$;

-- Teachers set a demonstration link on a skill in a framework they teach.
create or replace function app.set_skill_demo(p_skill uuid, p_url text) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare k framework_skill;
begin
  select * into k from framework_skill where id = p_skill and deleted_at is null;
  if k.id is null or not app.is_staff(k.studio_id) then raise exception 'FORBIDDEN: staff only' using errcode = 'insufficient_privilege'; end if;
  if p_url is not null and p_url !~ '^https://' then raise exception 'INVALID: use a secure link (https://)' using errcode = 'check_violation'; end if;
  update framework_skill set demo_url = nullif(btrim(p_url), ''), updated_at = now() where id = k.id;
end $$;

revoke all on function app.enter_exam(uuid, uuid, text, int, uuid), app.exam_result(uuid, text, int), app.withdraw_exam(uuid),
  app.bill_exam(uuid), app.costume_list(uuid), app.set_costume_size(uuid, uuid, text), app.rehearsal_register(uuid),
  app.mark_rehearsal(uuid, uuid, attendance_status), app.event_programme(uuid), app.has_consent(uuid, consent_kind),
  app.tickets_left(uuid), app.book_tickets(uuid, int), app.log_practice(uuid, int, text, date), app.practice_weekly(int),
  app.set_skill_demo(uuid, text) from public;
grant execute on function app.enter_exam(uuid, uuid, text, int, uuid), app.exam_result(uuid, text, int), app.withdraw_exam(uuid),
  app.bill_exam(uuid), app.costume_list(uuid), app.set_costume_size(uuid, uuid, text), app.rehearsal_register(uuid),
  app.mark_rehearsal(uuid, uuid, attendance_status), app.event_programme(uuid), app.tickets_left(uuid), app.book_tickets(uuid, int),
  app.log_practice(uuid, int, text, date), app.practice_weekly(int), app.set_skill_demo(uuid, text) to authenticated;

-- ── 0043_school_imagery.sql ───────────────────────────────────────────────
-- ============================================================================
-- 0043 · School imagery: a hero photo and a light logo (R-060)
-- ----------------------------------------------------------------------------
-- A hero photo for the public page and the family and student home screens,
-- and an optional light version of the logo for the dark Urban style. Both
-- are redrawn and compressed on the owner's device before they are stored,
-- exactly as the logo is (0022), so only pixels are kept.
-- ============================================================================
alter table studio add column hero_url text check (
  hero_url is null
  or (hero_url ~ '^data:image/(jpeg|webp);base64,[A-Za-z0-9+/=]+$' and length(hero_url) <= 700000)
  or hero_url ~ '^https://');
alter table studio add column logo_light_url text check (
  logo_light_url is null
  or (logo_light_url ~ '^data:image/(png|jpeg|webp);base64,[A-Za-z0-9+/=]+$' and length(logo_light_url) <= 400000)
  or logo_light_url ~ '^https://');

drop function if exists app.public_school(text);
create function app.public_school(p_slug text)
  returns table (name text, brand_colour text, logo_url text, open boolean, theme text, brand_secondary text,
                 privacy_notice_url text, hero_url text, logo_light_url text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.name, s.brand_colour, s.logo_url, app.studio_writable(s.id), s.theme, s.brand_secondary, s.privacy_notice_url,
         s.hero_url, s.logo_light_url
    from studio s where s.slug = lower(p_slug) and s.deleted_at is null;
$$;
revoke all on function app.public_school(text) from public;
grant execute on function app.public_school(text) to authenticated, anon;

-- ── 0044_office_fixes.sql ─────────────────────────────────────────────────
-- ============================================================================
-- 0044 · Office fixes from the end-user panel review
-- ----------------------------------------------------------------------------
--   UR-18  enquiry → trial → enrolment stay linked
--   UR-19  waiting-list offers never promise more places than exist
--   UR-35  a readable history of changes, and of who opened health records
--   UR-39  a plan limit becomes a request to upgrade, not an error
--   UR-53  onboarding knows whether a school holds sample data (UR-11)
--   UR-54  trial outcomes wait for the trial (D9)
--   UR-57  duplicate families found, merged with a full trail, and undone
-- ============================================================================

-- ── Settings ───────────────────────────────────────────────────────────────
-- How long a family has to answer a waiting-list offer before it passes on.
alter table studio add column waitlist_offer_days integer not null default 3
  check (waitlist_offer_days between 1 and 30);
-- True only for a school created with the demo's sample records.
alter table studio add column sample_data boolean not null default false;

-- ════════════════════════════════════════════════════════════════════════════
-- UR-19 · Waiting-list offers respect capacity
-- ════════════════════════════════════════════════════════════════════════════
-- A place is free when nobody holds it: not an active enrolment, and not an
-- offer still waiting for an answer. Lapsed offers no longer hold a place even
-- before the automation run marks them expired.
create or replace function app.class_live_offers(p_class uuid, p_except uuid default null) returns integer
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select count(*)::int from waitlist_entry
   where class_id = p_class and status = 'offered' and deleted_at is null
     and (offer_expires_at is null or offer_expires_at > now())
     and (p_except is null or id <> p_except)
$$;

create or replace function app.class_free_places(p_class uuid) returns integer
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce((select capacity from class where id = p_class), 0)
         - app.class_enrolled_count(p_class) - app.class_live_offers(p_class)
$$;

-- Offering: only into a free place, for the school's chosen number of days.
create or replace function app.offer_waitlist_place(p_id uuid, p_days integer default null)
  returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare w record; days integer; out_now integer;
begin
  select * into w from waitlist_entry
   where id = p_id and status = 'waiting' and deleted_at is null;
  if w.id is null then return false; end if;
  if auth.uid() is not null and not app.is_admin(w.studio_id) then
    raise exception 'FORBIDDEN: only the office may offer a place' using errcode = 'insufficient_privilege';
  end if;
  if app.class_free_places(w.class_id) <= 0 then
    out_now := app.class_live_offers(w.class_id);
    raise exception 'NO_FREE_PLACE: There is no free place to offer%.',
      case when out_now = 1 then ' — 1 offer is already out'
           when out_now > 1 then format(' — %s offers are already out', out_now)
           else ': the class is full' end
      using errcode = 'check_violation';
  end if;
  days := greatest(1, coalesce(p_days, (select waitlist_offer_days from studio where id = w.studio_id), 3));

  update waitlist_entry
     set status = 'offered', offered_at = now(),
         offer_expires_at = now() + make_interval(days => days), updated_at = now()
   where id = p_id;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (w.studio_id, auth.uid(), 'offer', 'waitlist_entry', p_id,
          format('place offered, expires in %s days', days));
  return true;
end $$;

-- Offer the next free place, if there is one. Returns the entry offered.
create or replace function app.offer_next_place(p_class uuid) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare nxt uuid;
begin
  if app.class_free_places(p_class) <= 0 then return null; end if;
  select id into nxt from waitlist_entry
   where class_id = p_class and status = 'waiting' and deleted_at is null
   order by position limit 1;
  if nxt is not null then perform app.offer_waitlist_place(nxt); end if;
  return nxt;
end $$;

create or replace function app.withdraw_enrolment(p_id uuid, p_reason text default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; cid uuid;
begin
  select studio_id, class_id into sid, cid
    from enrolment where id = p_id and status = 'active' and deleted_at is null;
  if sid is null then return null; end if;
  if not app.is_admin(sid) then
    raise exception 'FORBIDDEN: only the office may withdraw a place'
      using errcode = 'insufficient_privilege';
  end if;

  update enrolment
     set status = 'left', ended_on = current_date,
         note = coalesce(nullif(btrim(p_reason), ''), note), updated_at = now()
   where id = p_id;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'withdraw', 'enrolment', p_id, coalesce(p_reason, 'place given up'));

  -- Offered only if the freed place is not already promised to someone.
  return app.offer_next_place(cid);
end $$;

-- Taking a place: an offered family always fits, because its offer held the
-- place. Taking one without an offer needs a place nobody else is holding.
create or replace function app.accept_waitlist_place(p_id uuid) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare w record; new_id uuid; held boolean;
begin
  select * into w from waitlist_entry
   where id = p_id and status in ('waiting','offered') and deleted_at is null;
  if not found then return null; end if;
  if not app.is_admin(w.studio_id) then
    raise exception 'FORBIDDEN: only the office may accept a place'
      using errcode = 'insufficient_privilege';
  end if;
  held := w.status = 'offered' and (w.offer_expires_at is null or w.offer_expires_at > now());
  if not held and app.class_free_places(w.class_id) <= 0 then
    raise exception 'NO_FREE_PLACE: There is no free place%.',
      case when app.class_live_offers(w.class_id) > 0 then ' — the free places are held by families with an offer'
           else ': the class is full' end
      using errcode = 'check_violation';
  end if;

  insert into enrolment (studio_id, class_id, student_id, status, started_on, created_by, note)
  values (w.studio_id, w.class_id, w.student_id, 'active', current_date, auth.uid(), 'From the waiting list')
  returning id into new_id;

  update waitlist_entry set status = 'accepted', responded_at = now(), updated_at = now() where id = p_id;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (w.studio_id, auth.uid(), 'accept', 'waitlist_entry', p_id, 'place taken up');
  return new_id;
end $$;

create or replace function app.decline_waitlist_place(p_id uuid, p_note text default null)
  returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; cid uuid;
begin
  select studio_id, class_id into sid, cid from waitlist_entry
   where id = p_id and status in ('waiting','offered') and deleted_at is null;
  if sid is null then return false; end if;
  if not app.is_admin(sid) then
    raise exception 'FORBIDDEN: only the office may close a waiting-list entry'
      using errcode = 'insufficient_privilege';
  end if;

  update waitlist_entry
     set status = 'declined', responded_at = now(),
         note = coalesce(nullif(btrim(p_note), ''), note), updated_at = now()
   where id = p_id;

  perform app.offer_next_place(cid);

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'decline', 'waitlist_entry', p_id, 'place declined');
  return true;
end $$;

create or replace function app.expire_waitlist_offers(p_studio uuid, p_now timestamptz default now())
  returns integer
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare e record; n integer := 0;
begin
  for e in select id, class_id from waitlist_entry
            where studio_id = p_studio and status = 'offered' and deleted_at is null
              and offer_expires_at is not null and offer_expires_at <= p_now
  loop
    update waitlist_entry set status = 'expired', responded_at = p_now where id = e.id;
    insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
    values (p_studio, auth.uid(), 'expire', 'waitlist_entry', e.id, 'offer lapsed unanswered');
    n := n + 1;
    perform app.offer_next_place(e.class_id);
  end loop;
  return n;
end $$;

-- A place held by an offer cannot be taken by a direct enrolment either, so
-- the family that was offered it can always take it up.
create or replace function app.enforce_capacity() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cap integer; taken integer; held integer;
begin
  if new.status <> 'active' or new.deleted_at is not null then return new; end if;
  if tg_op = 'UPDATE' and old.status = 'active' and old.class_id = new.class_id then
    return new;
  end if;
  select capacity into cap from class where id = new.class_id;
  if cap is null then return new; end if;
  select count(*) into taken from enrolment
   where class_id = new.class_id and status = 'active' and deleted_at is null and id <> new.id;
  select count(*) into held from waitlist_entry
   where class_id = new.class_id and status = 'offered' and deleted_at is null
     and (offer_expires_at is null or offer_expires_at > now())
     and student_id <> new.student_id;
  if taken + held >= cap then
    raise exception 'CLASS_FULL: class % is at capacity (%/%)%', new.class_id, taken + held, cap,
      case when held > 0 then format(', %s held by an offer', held) else '' end
      using errcode = 'check_violation';
  end if;
  return new;
end $$;

-- Who may be added to a class's waiting list, or enrolled: not already in it,
-- not already waiting, with their age and whether it suits the class.
create or replace function app.class_candidates(p_class uuid)
  returns table (id uuid, first_name text, last_name text, date_of_birth date, family_name text,
                 age integer, in_range boolean, enrolled boolean, waiting boolean)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.id, s.first_name, s.last_name, s.date_of_birth, f.name,
         extract(year from age(current_date, s.date_of_birth))::int,
         (c.age_min is null or extract(year from age(current_date, s.date_of_birth)) >= c.age_min)
           and (c.age_max is null or extract(year from age(current_date, s.date_of_birth)) <= c.age_max),
         exists (select 1 from enrolment e where e.student_id = s.id and e.class_id = c.id
                   and e.status = 'active' and e.deleted_at is null),
         exists (select 1 from waitlist_entry w where w.student_id = s.id and w.class_id = c.id
                   and w.status in ('waiting','offered') and w.deleted_at is null)
    from class c
    join student s on s.studio_id = c.studio_id and s.deleted_at is null and s.left_on is null
    join family f on f.id = s.family_id and f.deleted_at is null
   where c.id = p_class and app.is_admin(c.studio_id)
   order by s.last_name, s.first_name
$$;

-- ════════════════════════════════════════════════════════════════════════════
-- UR-18 · Enquiry → trial → enrolment
-- ════════════════════════════════════════════════════════════════════════════
-- Booking a trial now carries its enquiry whichever child it is for, moves the
-- enquiry to "Trial booked", and refuses a second live trial for one enquiry.
create or replace function app.book_trial(p_session uuid, p_student uuid default null, p_child jsonb default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; kid uuid := p_student; fam uuid; tid uuid; enq uuid := nullif(p_child ->> 'enquiry_id', '')::uuid;
        ephone text; ename text;
begin
  select s.*, c.trial_price_minor, c.name as class_name into cs
    from class_session s join class c on c.id = s.class_id
   where s.id = p_session and s.deleted_at is null;
  if cs.id is null then raise exception 'NOT_FOUND: that session' using errcode = 'no_data_found'; end if;
  if not app.is_admin(cs.studio_id) then
    raise exception 'FORBIDDEN: only the office books trials here' using errcode = 'insufficient_privilege';
  end if;
  if cs.status = 'cancelled' then raise exception 'INVALID: that session is cancelled' using errcode = 'check_violation'; end if;

  if enq is not null then
    if not exists (select 1 from enquiry where id = enq and studio_id = cs.studio_id and deleted_at is null) then
      raise exception 'NOT_FOUND: that enquiry' using errcode = 'no_data_found';
    end if;
    if exists (select 1 from trial where enquiry_id = enq and deleted_at is null and status in ('requested','booked')) then
      raise exception 'ALREADY_BOOKED: this enquiry already has a trial booked' using errcode = 'check_violation';
    end if;
  end if;

  if kid is null then
    if p_child is null or coalesce(btrim(p_child ->> 'first_name'), '') = ''
       or (p_child ->> 'date_of_birth') is null or coalesce(btrim(p_child ->> 'contact_name'), '') = '' then
      raise exception 'INVALID: a new child needs a name, date of birth and a parent or carer' using errcode = 'check_violation';
    end if;
    ephone := coalesce(nullif(btrim(p_child ->> 'emergency_phone'), ''), nullif(btrim(p_child ->> 'contact_phone'), ''));
    if ephone is null then
      raise exception 'INVALID: a phone number to ring in an emergency is needed before a child joins a class'
        using errcode = 'check_violation';
    end if;
    insert into family (studio_id, name, is_prospect, created_by)
    values (cs.studio_id, coalesce(nullif(btrim(p_child ->> 'last_name'), ''), split_part(p_child ->> 'contact_name', ' ', 2), 'New') || ' family', true, auth.uid())
    returning id into fam;
    insert into guardian (studio_id, family_id, full_name, email, phone, is_primary)
    values (cs.studio_id, fam, btrim(p_child ->> 'contact_name'), nullif(btrim(p_child ->> 'contact_email'), ''),
            nullif(btrim(p_child ->> 'contact_phone'), ''), true);
    insert into student (studio_id, family_id, first_name, last_name, date_of_birth, created_by)
    values (cs.studio_id, fam, btrim(p_child ->> 'first_name'), coalesce(nullif(btrim(p_child ->> 'last_name'), ''), '—'),
            (p_child ->> 'date_of_birth')::date, auth.uid())
    returning id into kid;
    ename := coalesce(nullif(btrim(p_child ->> 'emergency_name'), ''), btrim(p_child ->> 'contact_name'));
    insert into emergency_contact (studio_id, student_id, full_name, relationship, phone, priority)
    values (cs.studio_id, kid, ename, case when ename = btrim(p_child ->> 'contact_name') then 'Parent/carer' end, ephone, 1);
  else
    if not exists (select 1 from student where id = kid and studio_id = cs.studio_id and deleted_at is null) then
      raise exception 'NOT_FOUND: that child' using errcode = 'no_data_found';
    end if;
    if not exists (select 1 from emergency_contact where student_id = kid and deleted_at is null) then
      raise exception 'INVALID: % has no emergency contact — add one before they join a class',
        (select first_name from student where id = kid) using errcode = 'check_violation';
    end if;
    select family_id into fam from student where id = kid;
  end if;

  if enq is not null then
    update enquiry set family_id = coalesce(family_id, fam), student_id = coalesce(student_id, kid),
                       interest_class_id = coalesce(interest_class_id, cs.class_id),
                       stage = 'trial_booked', updated_at = now()
     where id = enq;
  end if;

  insert into trial (studio_id, class_id, session_id, student_id, enquiry_id, status, price_minor, created_by)
  values (cs.studio_id, cs.class_id, cs.id, kid, enq, 'booked', cs.trial_price_minor, auth.uid())
  returning id into tid;
  return tid;
end $$;

-- ── UR-54 (D9) · An outcome waits for the trial ────────────────────────────
-- "Came", "No show" and "Joining" describe a class that has happened. Before
-- the session starts, only cancelling is possible. Checked on the row itself,
-- so every path (record_trial_outcome, convert_trial, a future one) obeys it.
create or replace function app.guard_trial_outcome_time() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare starts timestamptz;
begin
  if new.status is distinct from old.status
     and new.status in ('attended', 'missed', 'converted')
     and old.status in ('requested', 'booked')
     and new.session_id is not null then
    select starts_at into starts from class_session where id = new.session_id;
    if starts is not null and starts > now() then
      raise exception 'TOO_EARLY: The trial is on %. Record how it went after the class.',
        to_char(starts at time zone coalesce((select timezone from studio where id = new.studio_id), 'Europe/London'),
                'FMDay FMDD FMMonth')
        using errcode = 'check_violation';
    end if;
  end if;
  return new;
end $$;
create trigger trial_outcome_time before update of status on trial
  for each row execute function app.guard_trial_outcome_time();

-- A trial that is cancelled or comes to nothing closes its enquiry with a reason.
create or replace function app.close_enquiry(p_id uuid, p_reason text) returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select studio_id into sid from enquiry where id = p_id and deleted_at is null;
  if sid is null then return false; end if;
  if not app.is_admin(sid) then
    raise exception 'FORBIDDEN: only the office may close an enquiry' using errcode = 'insufficient_privilege';
  end if;
  update enquiry set stage = 'closed_lost', closed_reason = nullif(btrim(p_reason), ''), updated_at = now()
   where id = p_id;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'close', 'enquiry', p_id, coalesce('closed: ' || nullif(btrim(p_reason), ''), 'closed'));
  return true;
end $$;

-- ════════════════════════════════════════════════════════════════════════════
-- UR-35 · History of changes and of health-record reads
-- ════════════════════════════════════════════════════════════════════════════
-- The trail now says which fields changed (never their values: the log holds
-- ids and names of columns, as SECURITY.md promises), and skips a write that
-- changed nothing but timestamps. A soft delete is logged by app.soft_delete.
create or replace function app.write_audit() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare rec record; sid uuid; changed text;
begin
  rec := coalesce(new, old);
  begin sid := rec.studio_id; exception when others then sid := null; end;
  if sid is not null and not exists (select 1 from studio where id = sid) then return rec; end if;
  if tg_op = 'UPDATE' then
    select string_agg(n.key, ', ' order by n.key) into changed
      from jsonb_each(to_jsonb(new)) n
     where n.value is distinct from (to_jsonb(old) -> n.key)
       and n.key not in ('updated_at', 'updated_by', 'deleted_at', 'balance_minor');
    if changed is null then return rec; end if;
  end if;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), lower(tg_op), tg_table_name, rec.id,
          case tg_op when 'DELETE' then 'removed' when 'INSERT' then 'created'
                     else 'changed ' || changed end);
  return rec;
end $$;

do $$
declare t text;
begin
  foreach t in array array['family', 'guardian', 'student', 'emergency_contact', 'studio', 'class'] loop
    execute format('drop trigger if exists %1$s_audit on %1$I', t);
    execute format(
      'create trigger %1$s_audit after insert or update or delete on %1$I
         for each row execute function app.write_audit()', t);
  end loop;
end $$;

-- Opening a child's full medical record, as the owner or an administrator,
-- leaves a "viewed" entry. Teachers' safety briefs are not logged here: they
-- are the point of the brief. One entry per person, child and hour.
create or replace function app.log_medical_view(p_student uuid) returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select studio_id into sid from student where id = p_student and deleted_at is null;
  if sid is null or auth.uid() is null or not app.is_admin(sid) then return false; end if;
  if exists (select 1 from audit_log where actor_id = auth.uid() and entity = 'student' and entity_id = p_student
               and action = 'view_medical' and at > now() - interval '1 hour') then
    return false;
  end if;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'view_medical', 'student', p_student, 'opened the medical record');
  return true;
end $$;

-- A name for whatever a log row is about, worked out at read time.
create or replace function app.audit_record_label(p_entity text, p_id uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select case p_entity
    when 'family'            then (select name from family where id = p_id)
    when 'student'           then (select first_name || ' ' || last_name from student where id = p_id)
    when 'guardian'          then (select g.full_name || ' (' || f.name || ')' from guardian g join family f on f.id = g.family_id where g.id = p_id)
    when 'emergency_contact' then (select 'Emergency contact for ' || s.first_name || ' ' || s.last_name
                                     from emergency_contact e join student s on s.id = e.student_id where e.id = p_id)
    when 'medical_record'    then (select 'Medical record of ' || s.first_name || ' ' || s.last_name
                                     from medical_record m join student s on s.id = m.student_id where m.id = p_id)
    when 'consent_record'    then (select 'Consent for ' || s.first_name || ' ' || s.last_name
                                     from consent_record c join student s on s.id = c.student_id where c.id = p_id)
    when 'enrolment'         then (select s.first_name || ' ' || s.last_name || ' in ' || c.name
                                     from enrolment e join student s on s.id = e.student_id join class c on c.id = e.class_id where e.id = p_id)
    when 'invoice'           then (select number from invoice where id = p_id)
    when 'payment'           then (select 'Payment from ' || f.name from payment p join family f on f.id = p.family_id where p.id = p_id)
    when 'class'             then (select name from class where id = p_id)
    when 'studio'            then 'School settings'
    when 'membership'        then (select 'Access for ' || u.full_name from membership m join user_account u on u.id = m.user_id where m.id = p_id)
    when 'staff_member'      then (select display_name from staff_member where id = p_id)
    when 'enquiry'           then (select 'Enquiry from ' || contact_name from enquiry where id = p_id)
    when 'waitlist_entry'    then (select 'Waiting list: ' || s.first_name || ' ' || s.last_name
                                     from waitlist_entry w join student s on s.id = w.student_id where w.id = p_id)
    else null end
$$;

-- The school's history, for the owner: filter by who, by kind of record, by
-- a word in the record's name, and by date.
create or replace function app.audit_history(p_actor uuid default null, p_entity text default null,
                                             p_text text default null, p_from date default null,
                                             p_to date default null, p_limit integer default 200)
  returns table (id bigint, at timestamptz, actor_id uuid, actor text, action text, entity text,
                 entity_id uuid, record_label text, summary text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select * from (
    select a.id, a.at, a.actor_id,
           coalesce(u.full_name, case when a.actor_id is null then 'Swayvo (automatic)' else 'Former staff' end) as actor,
           a.action, a.entity, a.entity_id, app.audit_record_label(a.entity, a.entity_id) as record_label, a.summary
      from audit_log a left join user_account u on u.id = a.actor_id
     where a.studio_id in (select m.studio_id from app.memberships() m where m.role = 'owner')
       and (p_actor is null or a.actor_id = p_actor)
       and (p_entity is null or a.entity = p_entity)
       and (p_from is null or a.at >= p_from)
       and (p_to is null or a.at < p_to + 1)
     order by a.at desc, a.id desc
     limit 2000) h
   where p_text is null or btrim(p_text) = '' or lower(coalesce(h.record_label, '')) like '%' || lower(btrim(p_text)) || '%'
   limit greatest(1, least(coalesce(p_limit, 200), 1000))
$$;

-- One record's history, for the office: a family with its guardians and
-- children, or a child with their health record, contacts and places. Reads of
-- health records are shown to the owner only.
create or replace function app.record_history(p_entity text, p_id uuid)
  returns table (id bigint, at timestamptz, actor text, action text, entity text, record_label text, summary text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare sid uuid; is_owner boolean; ids uuid[];
begin
  if p_entity = 'family' then
    select studio_id into sid from family where family.id = p_id;
    ids := array[p_id]
      || coalesce((select array_agg(g.id) from guardian g where g.family_id = p_id), '{}')
      || coalesce((select array_agg(s.id) from student s where s.family_id = p_id), '{}')
      || coalesce((select array_agg(i.id) from invoice i where i.family_id = p_id), '{}')
      || coalesce((select array_agg(p.id) from payment p where p.family_id = p_id), '{}');
  elsif p_entity = 'student' then
    select studio_id into sid from student where student.id = p_id;
    ids := array[p_id]
      || coalesce((select array_agg(m.id) from medical_record m where m.student_id = p_id), '{}')
      || coalesce((select array_agg(e.id) from emergency_contact e where e.student_id = p_id), '{}')
      || coalesce((select array_agg(c.id) from consent_record c where c.student_id = p_id), '{}')
      || coalesce((select array_agg(e.id) from enrolment e where e.student_id = p_id), '{}');
  else
    raise exception 'INVALID: history is kept for families and students' using errcode = 'check_violation';
  end if;
  if sid is null or not app.is_admin(sid) then return; end if;
  is_owner := app.has_role(sid, 'owner');
  return query
    select a.id, a.at,
           coalesce(u.full_name, case when a.actor_id is null then 'Swayvo (automatic)' else 'Former staff' end),
           a.action, a.entity, app.audit_record_label(a.entity, a.entity_id), a.summary
      from audit_log a left join user_account u on u.id = a.actor_id
     where a.studio_id = sid and a.entity_id = any(ids)
       and (is_owner or a.action <> 'view_medical')
     order by a.at desc, a.id desc
     limit 200;
end $$;

-- People who appear in the owner's history, for the filter.
create or replace function app.audit_actors()
  returns table (id uuid, name text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select distinct u.id, u.full_name from audit_log a join user_account u on u.id = a.actor_id
   where a.studio_id in (select m.studio_id from app.memberships() m where m.role = 'owner')
   order by u.full_name
$$;

-- ════════════════════════════════════════════════════════════════════════════
-- UR-39 · Asking to upgrade
-- ════════════════════════════════════════════════════════════════════════════
-- Recorded on the school's account history, which the platform console reads
-- (app.platform_events shows every account decision). Once a day is enough.
create or replace function app.request_plan_upgrade(p_reason text) returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select m.studio_id into sid from app.memberships() m where m.role in ('owner', 'admin') limit 1;
  if sid is null then
    raise exception 'FORBIDDEN: only the office can ask for a larger plan' using errcode = 'insufficient_privilege';
  end if;
  if exists (select 1 from audit_log where studio_id = sid and action = 'upgrade_request' and at > now() - interval '1 day') then
    return false;
  end if;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'upgrade_request', 'studio', sid,
          'Asked for a larger plan: ' || coalesce(nullif(btrim(p_reason), ''), 'plan limit reached'));
  return true;
end $$;

-- ════════════════════════════════════════════════════════════════════════════
-- UR-57 · Duplicate families
-- ════════════════════════════════════════════════════════════════════════════
-- Likely duplicates: the same guardian email or phone in two families, a child
-- of the same first name and birthday, or simply the same family name.
create or replace function app.family_duplicates()
  returns table (keep_id uuid, keep_name text, other_id uuid, other_name text, reason text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with mine as (select f.* from family f where f.deleted_at is null and app.is_admin(f.studio_id)),
  g as (select g.family_id, lower(btrim(g.email)) as email,
               nullif(right(regexp_replace(coalesce(g.phone, ''), '\D', '', 'g'), 10), '') as phone
          from guardian g join mine on mine.id = g.family_id where g.deleted_at is null),
  pairs as (
    select a.family_id as x, b.family_id as y, 'Same email: ' || a.email as reason
      from g a join g b on a.email = b.email and a.family_id < b.family_id where a.email is not null and a.email <> ''
    union all
    select a.family_id, b.family_id, 'Same phone number'
      from g a join g b on a.phone = b.phone and a.family_id < b.family_id where a.phone is not null and length(a.phone) >= 7
    union all
    select s1.family_id, s2.family_id, 'A child called ' || s1.first_name || ' with the same birthday'
      from student s1 join student s2 on s1.family_id < s2.family_id and s1.studio_id = s2.studio_id
       and lower(s1.first_name) = lower(s2.first_name) and s1.date_of_birth = s2.date_of_birth
      join mine f1 on f1.id = s1.family_id join mine f2 on f2.id = s2.family_id
     where s1.deleted_at is null and s2.deleted_at is null
    union all
    select f1.id, f2.id, 'Same family name'
      from mine f1 join mine f2 on f1.id < f2.id and f1.studio_id = f2.studio_id
       and lower(btrim(f1.name)) = lower(btrim(f2.name))
  ),
  grouped as (select x, y, string_agg(distinct reason, '; ') as reason from pairs group by x, y)
  -- Keep the older record: it is the one invoices and logins most likely point at.
  select case when fx.created_at <= fy.created_at then fx.id else fy.id end,
         case when fx.created_at <= fy.created_at then fx.name else fy.name end,
         case when fx.created_at <= fy.created_at then fy.id else fx.id end,
         case when fx.created_at <= fy.created_at then fy.name else fx.name end,
         g.reason
    from grouped g join mine fx on fx.id = g.x join mine fy on fy.id = g.y
   where fx.studio_id = fy.studio_id
   order by 2
$$;

-- Every row a merge moved, so it can be put back.
create table family_merge (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  kept_id     uuid not null references family(id) on delete cascade,
  merged_id   uuid not null references family(id) on delete cascade,
  moved       jsonb not null default '{}'::jsonb,   -- { table: [ids] }
  merged_by   uuid references user_account(id) on delete set null,
  merged_at   timestamptz not null default now(),
  undone_at   timestamptz,
  undone_by   uuid references user_account(id) on delete set null
);
alter table family_merge enable row level security;
alter table family_merge force row level security;
create policy family_merge_read on family_merge for select using (app.is_admin(studio_id));
grant select on family_merge to authenticated;
grant all on family_merge to service_role;

-- What a merge would move, without moving it.
create or replace function app.family_merge_preview(p_keep uuid, p_merge uuid)
  returns table (tbl text, n integer)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare t text; sid uuid; c integer;
begin
  select studio_id into sid from family where id = p_merge and deleted_at is null;
  if sid is null or not app.is_admin(sid)
     or not exists (select 1 from family where id = p_keep and studio_id = sid and deleted_at is null) then
    raise exception 'FORBIDDEN: choose two families at your school' using errcode = 'insufficient_privilege';
  end if;
  for t in select table_name from information_schema.columns
            where table_schema = 'public' and column_name = 'family_id' and table_name <> 'family_merge'
            order by table_name loop
    execute format('select count(*)::int from %I where family_id = $1', t) into c using p_merge;
    if c > 0 then tbl := t; n := c; return next; end if;
  end loop;
end $$;

create or replace function app.merge_families(p_keep uuid, p_merge uuid) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare t text; sid uuid; moved jsonb := '{}'::jsonb; ids jsonb; mid uuid; kname text; mname text;
begin
  if p_keep = p_merge then raise exception 'INVALID: choose two different families' using errcode = 'check_violation'; end if;
  select studio_id, name into sid, mname from family where id = p_merge and deleted_at is null;
  select name into kname from family where id = p_keep and studio_id = sid and deleted_at is null;
  if sid is null or kname is null then
    raise exception 'NOT_FOUND: both families must exist at the same school' using errcode = 'no_data_found';
  end if;
  if not app.is_admin(sid) then
    raise exception 'FORBIDDEN: only the office may merge families' using errcode = 'insufficient_privilege';
  end if;

  for t in select table_name from information_schema.columns
            where table_schema = 'public' and column_name = 'family_id' and table_name <> 'family_merge'
            order by table_name loop
    execute format('with m as (update %I set family_id = $1 where family_id = $2 returning id)
                    select coalesce(jsonb_agg(id), ''[]''::jsonb) from m', t)
      into ids using p_keep, p_merge;
    if jsonb_array_length(ids) > 0 then moved := moved || jsonb_build_object(t, ids); end if;
  end loop;

  -- One main contact is enough; the kept family's stays.
  if exists (select 1 from guardian where family_id = p_keep and is_primary and deleted_at is null
               and id::text not in (select jsonb_array_elements_text(coalesce(moved -> 'guardian', '[]')))) then
    update guardian set is_primary = false
     where id::text in (select jsonb_array_elements_text(coalesce(moved -> 'guardian', '[]'))) and is_primary;
  end if;

  update family set deleted_at = now(),
         notes = concat_ws(E'\n', notes, 'Merged into ' || kname || ' on ' || to_char(now(), 'DD Mon YYYY'))
   where id = p_merge;
  update family set is_prospect = false where id = p_keep and is_prospect
     and exists (select 1 from family where id = p_merge and not is_prospect);
  perform app.recalc_family_balance(p_keep);

  insert into family_merge (studio_id, kept_id, merged_id, moved, merged_by)
  values (sid, p_keep, p_merge, moved, auth.uid()) returning id into mid;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'merge', 'family', p_keep, format('merged %s into this family (%s records moved)', mname,
          (select coalesce(sum(jsonb_array_length(v)), 0) from jsonb_each(moved) e(k, v))));
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'merge', 'family', p_merge, 'merged into ' || kname);
  return mid;
end $$;

-- Undo, within 30 days: the merged family comes back with exactly the rows that
-- were moved. Anything created since stays with the family that was kept.
create or replace function app.undo_family_merge(p_merge uuid) returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare m family_merge; t text; ids jsonb;
begin
  select * into m from family_merge where id = p_merge;
  if m.id is null then raise exception 'NOT_FOUND: that merge' using errcode = 'no_data_found'; end if;
  if not app.is_admin(m.studio_id) then
    raise exception 'FORBIDDEN: only the office may undo a merge' using errcode = 'insufficient_privilege';
  end if;
  if m.undone_at is not null then return false; end if;
  if m.merged_at < now() - interval '30 days' then
    raise exception 'TOO_LATE: a merge can be undone for 30 days' using errcode = 'check_violation';
  end if;
  update family set deleted_at = null,
         notes = nullif(regexp_replace(coalesce(notes, ''), E'\\n?Merged into [^\\n]*$', ''), '')
   where id = m.merged_id;
  for t, ids in select key, value from jsonb_each(m.moved) loop
    execute format('update %I set family_id = $1 where family_id = $2 and id::text in (select jsonb_array_elements_text($3))', t)
      using m.merged_id, m.kept_id, ids;
  end loop;
  perform app.recalc_family_balance(m.kept_id);
  perform app.recalc_family_balance(m.merged_id);
  update family_merge set undone_at = now(), undone_by = auth.uid() where id = p_merge;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (m.studio_id, auth.uid(), 'unmerge', 'family', m.merged_id, 'merge undone: records returned to this family');
  return true;
end $$;

-- ── Grants ─────────────────────────────────────────────────────────────────
do $$
declare f text;
begin
  foreach f in array array[
    'class_live_offers(uuid, uuid)', 'class_free_places(uuid)', 'offer_waitlist_place(uuid, integer)',
    'offer_next_place(uuid)', 'withdraw_enrolment(uuid, text)', 'accept_waitlist_place(uuid)',
    'decline_waitlist_place(uuid, text)', 'class_candidates(uuid)', 'book_trial(uuid, uuid, jsonb)',
    'close_enquiry(uuid, text)', 'log_medical_view(uuid)', 'audit_record_label(text, uuid)',
    'audit_history(uuid, text, text, date, date, integer)', 'record_history(text, uuid)', 'audit_actors()',
    'request_plan_upgrade(text)', 'family_duplicates()', 'family_merge_preview(uuid, uuid)',
    'merge_families(uuid, uuid)', 'undo_family_merge(uuid)'] loop
    execute format('revoke all on function app.%s from public', f);
    execute format('grant execute on function app.%s to authenticated, service_role', f);
  end loop;
end $$;


commit;
