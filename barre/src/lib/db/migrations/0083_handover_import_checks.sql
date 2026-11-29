-- ============================================================================
-- 0083 · Teaching handover for cover, and import reconciliation
--        (SW-026, SW-014)
-- ----------------------------------------------------------------------------
-- SW-026  When the office arranges cover for one session (0023), the class's
--   usual teacher can leave a handover note for it: what to work on, the
--   music, who to keep an eye on. The covering teacher sees it on their
--   register and on Today, and can leave a note back. Medical information is
--   not written here: it stays in the safety brief, where it is kept up to
--   date and access is logged. Only those two teachers and the office can
--   read a handover; families, students and other teachers never see it.
--   The table has no policies: every read and write goes through the
--   functions below, which check who is asking once.
--
--   This replaces class_session.handover_note (0048, UR-27). That column sat
--   on a table families and students can read for their own classes, so a
--   note about "children to watch" reached their parents. Existing notes
--   move here; anything that still writes the column (arranging cover,
--   asking for cover) is caught by a trigger, kept here and the column left
--   empty. The agenda's "handover note" flag reads from here too.
--
-- SW-014  Import checks, on top of 0027 and 0050:
--   · app.import_families_review(rows): every row, before anything is
--     written, as new, invalid (with reasons), a duplicate within the file,
--     a child who is already at the school (same name and date of birth), or
--     a family already here (same parent email or phone).
--   · app.import_families_reconciled(rows, choices, skip_invalid): imports
--     with the school's choice for each duplicate — merge or skip — and,
--     when asked, leaves invalid rows out instead of refusing the file.
--     Returns a completion report: counts imported, merged, skipped and left
--     out, with an outcome for every row.
--   · app.import_opening_balances_reconciled(...): the file's totals beside
--     what reached the families' ledgers, with families skipped because they
--     already had an opening balance, so the two can be seen to agree.
--   · app.opening_balance_summary(): what the ledgers hold now.
-- ============================================================================

-- ── SW-026 Handover ────────────────────────────────────────────────────────
create table cover_handover (
  session_id uuid primary key references class_session(id) on delete cascade,
  studio_id  uuid not null references studio(id) on delete cascade,
  note       text check (note is null or length(note) <= 2000),
  note_by    uuid references user_account(id) on delete set null,
  note_at    timestamptz,
  reply      text check (reply is null or length(reply) <= 2000),
  reply_by   uuid references user_account(id) on delete set null,
  reply_at   timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index cover_handover_studio on cover_handover (studio_id);
alter table cover_handover enable row level security; alter table cover_handover force row level security;
grant select, insert, update, delete on cover_handover to service_role;

-- Who the caller is to this session's handover: the covering teacher, the
-- class's usual teacher, the office, or nobody. Cover means the session has
-- a teacher of its own who is not the class's teacher.
create or replace function app.handover_part(p_session uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select case
    when cs.teacher_id is not null and cs.teacher_id is distinct from c.teacher_id
     and exists (select 1 from staff_member s where s.id = cs.teacher_id and s.user_id = auth.uid() and s.deleted_at is null) then 'cover'
    when exists (select 1 from staff_member s where s.id = c.teacher_id and s.user_id = auth.uid() and s.deleted_at is null) then 'regular'
    when app.is_admin(cs.studio_id) then 'office'
  end
    from class_session cs join class c on c.id = cs.class_id
   where cs.id = p_session and cs.deleted_at is null and cs.status <> 'cancelled' and app.in_scope(cs.studio_id)
$$;
revoke all on function app.handover_part(uuid) from public;

-- Writes to the old column land here instead (see above).
create or replace function app.keep_handover_private() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if nullif(btrim(coalesce(new.handover_note, '')), '') is not null then
    insert into cover_handover (session_id, studio_id, note, note_by, note_at)
    values (new.id, new.studio_id, left(btrim(new.handover_note), 2000), auth.uid(), now())
    on conflict (session_id) do update set note = excluded.note, note_by = excluded.note_by, note_at = excluded.note_at, updated_at = now();
  end if;
  if tg_op = 'INSERT' then
    -- After the row exists (the handover refers to it), empty the column.
    if new.handover_note is not null then update class_session set handover_note = null where id = new.id; end if;
    return null;
  end if;
  new.handover_note := null;
  return new;
end $$;

insert into cover_handover (session_id, studio_id, note, note_at)
select id, studio_id, left(btrim(handover_note), 2000), updated_at from class_session
 where nullif(btrim(coalesce(handover_note, '')), '') is not null
on conflict do nothing;
update class_session set handover_note = null where handover_note is not null;
create trigger class_session_handover_private before update of handover_note on class_session
  for each row execute function app.keep_handover_private();
create trigger class_session_handover_private_new after insert on class_session
  for each row when (new.handover_note is not null) execute function app.keep_handover_private();

create or replace function app.set_handover_note(p_session uuid, p_note text) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare part text := app.handover_part(p_session); cs record; u uuid; note text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if part is null or part = 'cover' then
    raise exception 'FORBIDDEN: only the class''s usual teacher or the office can leave a handover note' using errcode = 'insufficient_privilege';
  end if;
  select s.*, c.name class_name into cs from class_session s join class c on c.id = s.class_id where s.id = p_session;
  if not app.studio_writable(cs.studio_id) then
    raise exception 'FORBIDDEN: this school is read-only' using errcode = 'insufficient_privilege';
  end if;
  if cs.ends_at < now() - interval '1 day' then
    raise exception 'INVALID: that class has already happened' using errcode = 'check_violation';
  end if;
  if length(note) > 2000 then raise exception 'INVALID: keep the note under 2,000 characters' using errcode = 'check_violation'; end if;
  insert into cover_handover (session_id, studio_id, note, note_by, note_at)
  values (p_session, cs.studio_id, note, auth.uid(), now())
  on conflict (session_id) do update set note = excluded.note, note_by = excluded.note_by, note_at = excluded.note_at, updated_at = now();
  select sm.user_id into u from staff_member sm join class c on c.id = cs.class_id
   where sm.id = cs.teacher_id and cs.teacher_id is distinct from c.teacher_id;
  if u is not null and note is not null then
    perform app.notify_user(cs.studio_id, u, 'handover_note', 'Handover for ' || app.session_label(p_session),
      'The usual teacher has left notes for the class you are covering.', '/teach/register?session=' || p_session);
  end if;
end $$;

create or replace function app.reply_handover(p_session uuid, p_reply text) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare part text := app.handover_part(p_session); cs record; u uuid; reply text := nullif(btrim(coalesce(p_reply, '')), '');
begin
  if part is distinct from 'cover' then
    raise exception 'FORBIDDEN: only the covering teacher can reply to a handover' using errcode = 'insufficient_privilege';
  end if;
  select s.*, c.teacher_id class_teacher into cs from class_session s join class c on c.id = s.class_id where s.id = p_session;
  if not app.studio_writable(cs.studio_id) then
    raise exception 'FORBIDDEN: this school is read-only' using errcode = 'insufficient_privilege';
  end if;
  if length(reply) > 2000 then raise exception 'INVALID: keep the note under 2,000 characters' using errcode = 'check_violation'; end if;
  insert into cover_handover (session_id, studio_id, reply, reply_by, reply_at)
  values (p_session, cs.studio_id, reply, auth.uid(), now())
  on conflict (session_id) do update set reply = excluded.reply, reply_by = excluded.reply_by, reply_at = excluded.reply_at, updated_at = now();
  select user_id into u from staff_member where id = cs.class_teacher;
  if u is not null and reply is not null then
    perform app.notify_user(cs.studio_id, u, 'handover_reply', 'Cover notes for ' || app.session_label(p_session),
      'The teacher who covered your class left a note for you.', '/teach');
  end if;
end $$;

-- Handovers the caller is part of. With p_session: that one session, for
-- its usual teacher, its cover teacher or the office (cover arranged or
-- not). Without: covered sessions the caller teaches or covers, from two
-- days ago to a fortnight ahead.
create or replace function app.cover_handovers(p_session uuid default null)
  returns table (session_id uuid, class_name text, starts_at timestamptz, part text,
                 regular_name text, cover_name text, note text, note_at timestamptz, reply text, reply_at timestamptz,
                 can_note boolean, can_reply boolean)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select cs.id, c.name, cs.starts_at, p.part, rs.display_name,
         case when cs.teacher_id is distinct from c.teacher_id then cv.display_name end,
         h.note, h.note_at, h.reply, h.reply_at,
         p.part in ('regular', 'office') and cs.ends_at > now() - interval '1 day',
         p.part = 'cover'
    from class_session cs
    join class c on c.id = cs.class_id
    cross join lateral (select app.handover_part(cs.id) part) p
    left join staff_member rs on rs.id = c.teacher_id
    left join staff_member cv on cv.id = cs.teacher_id
    left join cover_handover h on h.session_id = cs.id
   where cs.deleted_at is null and cs.status <> 'cancelled' and p.part is not null
     and (case when p_session is not null then cs.id = p_session
               else cs.starts_at between now() - interval '2 days' and now() + interval '14 days'
                    and cs.teacher_id is not null and cs.teacher_id is distinct from c.teacher_id
                    and p.part in ('regular', 'cover')
                    -- a teacher's own classes appear only when there is something to read or write
                    and (p.part = 'cover' or h.session_id is not null or cs.starts_at > now()) end)
   order by cs.starts_at
$$;

-- The agenda's "handover note" flag (0055), read from the private table.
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
         exists (select 1 from cover_handover h where h.session_id = cs.id and (h.note is not null or h.reply is not null)),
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

revoke all on function app.set_handover_note(uuid, text), app.reply_handover(uuid, text), app.cover_handovers(uuid) from public;
grant execute on function app.set_handover_note(uuid, text), app.reply_handover(uuid, text), app.cover_handovers(uuid) to authenticated;

-- ── SW-014 Import review ───────────────────────────────────────────────────
create or replace function app.import_families_review(p_rows jsonb) returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  sid uuid; base jsonb; r jsonb; i int := 0; review jsonb := '[]'::jsonb; reasons jsonb; st text; dob date;
  key_ text; seen jsonb := '{}'::jsonb; fam_id uuid; fam_name text; kid_id uuid; kid_name text; kid_fam text; n_new int := 0; n_bad int := 0; n_dup int := 0; n_fam int := 0;
  v_email text; v_phone text;
begin
  -- The full dry run: checks rights, row limits and every row's problems.
  base := app.import_families(p_rows, false);
  select id into sid from studio where deleted_at is null and app.is_admin(id) and app.in_scope(id) limit 1;
  for r in select * from jsonb_array_elements(p_rows) loop
    i := i + 1;
    reasons := coalesce((select jsonb_agg(e -> 'message') from jsonb_array_elements(base -> 'errors') e where (e ->> 'row')::int = i), '[]'::jsonb);
    fam_id := null; fam_name := null; kid_id := null; kid_name := null; kid_fam := null; dob := null;
    begin dob := app.parse_date(r ->> 'child_dob'); exception when others then dob := null; end;
    v_email := nullif(lower(btrim(r ->> 'parent_email')), '');
    v_phone := nullif(regexp_replace(coalesce(r ->> 'parent_phone', ''), '\D', '', 'g'), '');
    if length(v_phone) < 6 then v_phone := null; end if;
    key_ := lower(btrim(coalesce(r ->> 'child_first_name', ''))) || '|' || lower(btrim(coalesce(r ->> 'child_last_name', ''))) || '|' || coalesce(dob::text, '');
    -- An existing family by parent email, else phone.
    select f.id, f.name into fam_id, fam_name from guardian g join family f on f.id = g.family_id and f.deleted_at is null
     where g.studio_id = sid and g.deleted_at is null
       and ((v_email is not null and lower(g.email) = v_email) or (v_phone is not null and regexp_replace(coalesce(g.phone, ''), '\D', '', 'g') = v_phone))
     order by (v_email is not null and lower(g.email) = v_email) desc limit 1;
    -- The same child already here: first name and birthday, with the same
    -- surname or in the family the parent matched.
    if dob is not null and coalesce(btrim(r ->> 'child_first_name'), '') <> '' then
      select s.id, s.first_name || ' ' || s.last_name, f.name into kid_id, kid_name, kid_fam
        from student s join family f on f.id = s.family_id
       where s.studio_id = sid and s.deleted_at is null and s.date_of_birth = dob
         and lower(s.first_name) = lower(btrim(r ->> 'child_first_name'))
         and (lower(s.last_name) = lower(btrim(coalesce(nullif(r ->> 'child_last_name', ''), s.last_name))) or s.family_id = fam_id)
       order by (s.family_id = fam_id) desc nulls last limit 1;
    end if;
    st := case when jsonb_array_length(reasons) > 0 then 'invalid'
               when dob is not null and seen ? key_ then 'duplicate_in_file'
               when kid_id is not null then 'child_exists'
               when fam_id is not null then 'family_exists'
               else 'new' end;
    if st = 'invalid' then n_bad := n_bad + 1; elsif st = 'new' then n_new := n_new + 1;
    elsif st = 'family_exists' then n_fam := n_fam + 1; else n_dup := n_dup + 1; end if;
    review := review || jsonb_build_object('row', i, 'status', st, 'reasons', reasons,
      'child', btrim(coalesce(r ->> 'child_first_name', '') || ' ' || coalesce(r ->> 'child_last_name', '')),
      'match', case st when 'duplicate_in_file' then 'Same child as row ' || (seen ->> key_)
                       when 'child_exists' then kid_name || ' is already here, in the ' || kid_fam
                       when 'family_exists' then 'Parent already here: the ' || fam_name end,
      'default', case when st in ('duplicate_in_file', 'child_exists') then 'skip' when st = 'family_exists' then 'merge' end);
    if dob is not null and not seen ? key_ then seen := jsonb_set(seen, array[key_], to_jsonb(i)); end if;
  end loop;
  return base || jsonb_build_object('review', review,
    'counts', jsonb_build_object('new', n_new, 'invalid', n_bad, 'duplicates', n_dup, 'existing_families', n_fam));
end $$;

-- p_choices: { "<row number>": "merge" | "skip" } for rows the review marked
-- as duplicates or existing families; anything not chosen takes the review's
-- default (existing family: merge; duplicate child: skip).
create or replace function app.import_families_reconciled(p_rows jsonb, p_choices jsonb default '{}'::jsonb, p_skip_invalid boolean default false)
  returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  sid uuid; rev jsonb; x jsonb; r jsonb; keep jsonb := '[]'::jsonb; outcomes jsonb := '[]'::jsonb; res jsonb := '{}'::jsonb;
  choice text; st text; n_merged int := 0; n_skipped int := 0; n_invalid int := 0; n_child_merged int := 0;
  kid uuid; dob date; cls text; cid uuid; n_enrol int := 0;
begin
  rev := app.import_families_review(p_rows);
  select id into sid from studio where deleted_at is null and app.is_admin(id) and app.in_scope(id) limit 1;
  if not app.studio_writable(sid) then
    raise exception 'FORBIDDEN: this school is read-only' using errcode = 'insufficient_privilege';
  end if;
  if (rev -> 'counts' ->> 'invalid')::int > 0 and not p_skip_invalid then
    raise exception 'INVALID: % row(s) need fixing before anything is imported', (rev -> 'counts' ->> 'invalid')
      using errcode = 'check_violation';
  end if;

  for x in select * from jsonb_array_elements(rev -> 'review') loop
    st := x ->> 'status';
    r := p_rows -> ((x ->> 'row')::int - 1);
    choice := coalesce(case when p_choices ->> (x ->> 'row') in ('merge', 'skip') then p_choices ->> (x ->> 'row') end, x ->> 'default');
    if st = 'invalid' then
      n_invalid := n_invalid + 1;
      outcomes := outcomes || jsonb_build_object('row', x -> 'row', 'child', x -> 'child', 'outcome', 'Left out',
        'detail', (select string_agg(m #>> '{}', '; ') from jsonb_array_elements(x -> 'reasons') m));
    elsif st = 'new' then
      keep := keep || r;
      outcomes := outcomes || jsonb_build_object('row', x -> 'row', 'child', x -> 'child', 'outcome', 'Imported', 'detail', 'New');
    elsif choice = 'skip' then
      n_skipped := n_skipped + 1;
      outcomes := outcomes || jsonb_build_object('row', x -> 'row', 'child', x -> 'child', 'outcome', 'Skipped', 'detail', x -> 'match');
    elsif st = 'family_exists' then
      keep := keep || r; n_merged := n_merged + 1;
      outcomes := outcomes || jsonb_build_object('row', x -> 'row', 'child', x -> 'child', 'outcome', 'Merged', 'detail', x -> 'match');
    elsif st = 'child_exists' then
      -- Merge into the child already here: their classes, and medical notes
      -- or photo consent only where none is recorded. Nothing is overwritten.
      dob := app.parse_date(r ->> 'child_dob');
      select s.id into kid from student s
       where s.studio_id = sid and s.deleted_at is null and s.date_of_birth = dob
         and lower(s.first_name) = lower(btrim(r ->> 'child_first_name'))
       order by (lower(s.last_name) = lower(btrim(coalesce(r ->> 'child_last_name', '')))) desc limit 1;
      for cls in select btrim(c) from regexp_split_to_table(coalesce(r ->> 'classes', ''), '[;,]') c where btrim(c) <> '' loop
        select id into cid from class where studio_id = sid and deleted_at is null and lower(name) = lower(cls)
          order by (select starts_on from term where id = class.term_id) desc limit 1;
        if cid is not null and not exists (select 1 from enrolment e where e.class_id = cid and e.student_id = kid
                                             and e.deleted_at is null and e.status = 'active') then
          if app.class_enrolled_count(cid) < (select capacity from class where id = cid) then
            insert into enrolment (studio_id, class_id, student_id, status, note, created_by)
            values (sid, cid, kid, 'active', 'Imported (merged)', auth.uid());
            n_enrol := n_enrol + 1;
          elsif not exists (select 1 from waitlist_entry w where w.class_id = cid and w.student_id = kid and w.status = 'waiting') then
            insert into waitlist_entry (studio_id, class_id, student_id, status, position, note)
            values (sid, cid, kid, 'waiting', 0, 'Imported — class was full');
          end if;
        end if;
      end loop;
      if (nullif(btrim(r ->> 'allergies'), '') is not null or nullif(btrim(r ->> 'medical_notes'), '') is not null)
         and not exists (select 1 from medical_record m where m.student_id = kid) then
        insert into medical_record (studio_id, student_id, allergies, conditions, requires_alert, updated_by)
        values (sid, kid, nullif(btrim(r ->> 'allergies'), ''), nullif(btrim(r ->> 'medical_notes'), ''),
                nullif(btrim(r ->> 'allergies'), '') is not null and lower(btrim(r ->> 'allergies')) not in ('none', 'no', 'n/a', 'none known'),
                auth.uid());
      end if;
      n_child_merged := n_child_merged + 1; n_merged := n_merged + 1;
      outcomes := outcomes || jsonb_build_object('row', x -> 'row', 'child', x -> 'child', 'outcome', 'Merged', 'detail', x -> 'match');
    else  -- a duplicate within the file, merged: it is the same child, so once is enough
      n_skipped := n_skipped + 1;
      outcomes := outcomes || jsonb_build_object('row', x -> 'row', 'child', x -> 'child', 'outcome', 'Skipped', 'detail', x -> 'match');
    end if;
  end loop;

  if jsonb_array_length(keep) > 0 then res := app.import_families(keep, true); end if;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'import', 'family', null,
          format('Import report: %s rows; %s children added, %s merged, %s skipped, %s left out as invalid',
                 jsonb_array_length(p_rows), coalesce((res ->> 'children')::int, 0), n_merged, n_skipped, n_invalid));

  return jsonb_build_object('ok', true, 'rows', jsonb_array_length(p_rows),
    'families', coalesce((res ->> 'families')::int, 0), 'children', coalesce((res ->> 'children')::int, 0),
    'enrolled', coalesce((res ->> 'enrolled')::int, 0) + n_enrol, 'medical', coalesce((res ->> 'medical')::int, 0),
    'already_here', coalesce((res ->> 'skipped')::int, 0), 'merged', n_merged, 'children_merged', n_child_merged,
    'skipped', n_skipped, 'invalid', n_invalid,
    'errors', '[]'::jsonb, 'warnings', coalesce(res -> 'warnings', rev -> 'warnings', '[]'::jsonb), 'outcomes', outcomes);
end $$;

-- ── SW-014 Opening balances, reconciled ────────────────────────────────────
create or replace function app.import_opening_balances_reconciled(p_rows jsonb, p_as_at date, p_commit boolean default false, p_term uuid default null)
  returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  sid uuid; res jsonb; r jsonb; fam uuid; owed numeric; cred numeric;
  f_owed bigint := 0; f_cred bigint := 0; s_owed bigint := 0; s_cred bigint := 0; l_owed bigint := 0; l_cred bigint := 0;
  before_ids uuid[];
begin
  select id into sid from studio where deleted_at is null and app.is_admin(id) and app.in_scope(id) limit 1;
  select coalesce(array_agg(id), '{}') into before_ids from opening_balance where studio_id = sid;
  -- The file's own totals, read the same way the import reads them, and what
  -- belongs to families that already have an opening balance (left alone).
  for r in select * from jsonb_array_elements(case when jsonb_typeof(p_rows) = 'array' then p_rows else '[]'::jsonb end) loop
    begin
      owed := coalesce(nullif(regexp_replace(coalesce(r ->> 'balance', ''), '[£,\s]', '', 'g'), '')::numeric, 0);
      cred := coalesce(nullif(regexp_replace(coalesce(r ->> 'credit', ''), '[£,\s]', '', 'g'), '')::numeric, 0);
    exception when others then continue;
    end;
    if owed < 0 then cred := cred - owed; owed := 0; end if;
    f_owed := f_owed + round(owed * 100)::bigint; f_cred := f_cred + round(cred * 100)::bigint;
    fam := null;
    if nullif(btrim(r ->> 'parent_email'), '') is not null then
      select g.family_id into fam from guardian g join family f on f.id = g.family_id and f.deleted_at is null
       where g.studio_id = sid and g.deleted_at is null and lower(g.email) = lower(btrim(r ->> 'parent_email')) limit 1;
    end if;
    if fam is null and nullif(btrim(r ->> 'family'), '') is not null then
      select id into fam from family where studio_id = sid and deleted_at is null
         and (lower(name) = lower(btrim(r ->> 'family')) or lower(name) = lower(btrim(r ->> 'family')) || ' family') limit 1;
    end if;
    if fam is not null and exists (select 1 from opening_balance where family_id = fam) then
      s_owed := s_owed + round(owed * 100)::bigint; s_cred := s_cred + round(cred * 100)::bigint;
    end if;
  end loop;

  res := app.import_opening_balances(p_rows, p_as_at, p_commit, p_term);

  if p_commit then
    -- What actually reached the ledgers: the invoices and credits written.
    select coalesce(sum(i.total_minor), 0), coalesce(sum(p.amount_minor), 0) into l_owed, l_cred
      from opening_balance ob
      left join invoice i on i.id = ob.invoice_id
      left join payment p on p.id = ob.payment_id
     where ob.studio_id = sid and not ob.id = any(before_ids);
  end if;
  return res || jsonb_build_object('file_owed_minor', f_owed, 'file_credit_minor', f_cred,
    'skipped_owed_minor', s_owed, 'skipped_credit_minor', s_cred,
    'ledger_owed_minor', case when p_commit then l_owed end, 'ledger_credit_minor', case when p_commit then l_cred end,
    'reconciled', case when p_commit then l_owed = f_owed - s_owed and l_cred = f_cred - s_cred end);
end $$;

-- What the ledgers hold from opening balances now, for the office.
create or replace function app.opening_balance_summary()
  returns table (families int, owed_minor bigint, invoiced_minor bigint, still_owed_minor bigint, credit_minor bigint, credited_minor bigint)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select id into sid from studio where deleted_at is null and app.is_admin(id) and app.in_scope(id) limit 1;
  perform app.require_admin(sid);
  return query
  select count(*)::int, coalesce(sum(ob.owed_minor), 0)::bigint, coalesce(sum(i.total_minor), 0)::bigint,
         coalesce(sum(greatest(i.total_minor - i.paid_minor, 0)) filter (where i.status not in ('void')), 0)::bigint,
         coalesce(sum(ob.credit_minor), 0)::bigint, coalesce(sum(p.amount_minor), 0)::bigint
    from opening_balance ob
    left join invoice i on i.id = ob.invoice_id and i.deleted_at is null
    left join payment p on p.id = ob.payment_id
   where ob.studio_id = sid;
end $$;

revoke all on function app.import_families_review(jsonb), app.import_families_reconciled(jsonb, jsonb, boolean),
  app.import_opening_balances_reconciled(jsonb, date, boolean, uuid), app.opening_balance_summary() from public;
grant execute on function app.import_families_review(jsonb), app.import_families_reconciled(jsonb, jsonb, boolean),
  app.import_opening_balances_reconciled(jsonb, date, boolean, uuid), app.opening_balance_summary() to authenticated;
