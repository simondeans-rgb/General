-- ============================================================================
-- 0092 · Files in hosted mode: uploads and downloads decided here, signed by
--        the server
-- ----------------------------------------------------------------------------
-- The demo keeps a file's bytes in resource_file (0012) and is unchanged.
-- Hosted Swayvo keeps them in a PRIVATE Supabase Storage bucket that nobody
-- but the service role can touch (deny-all policies: supabase/storage.sql).
-- The server signs short-lived URLs with the service role key, and only after
-- the database has said yes to the signed-in person, as that person:
--
--   upload    app.file_upload_begin(resource, name, type, size)
--             staff who may change that material, in a school open for
--             changes; type and size within the limits below. Returns an
--             unguessable object key under the school's own folder
--             (<school>/<resource>/<random>.<ext>) and records the upload as
--             pending in file_upload. The server signs a one-off upload URL.
--   finish    app.file_upload_finish(upload, size, type)
--             after the server has checked the object is really there and
--             what Storage says its size and type are: resource_file gets
--             the object key (no bytes) and resource.storage_path points at
--             it. A file replaced this way queues the old object for deletion.
--   download  app.file_download(object key)
--             SECURITY INVOKER on purpose: it reads resource_file joined to
--             resource under the caller's own row level security — the same
--             rules as every other read, including media of children only
--             while every named child has consent (0057). Nothing returned,
--             nothing signed. The server then signs a 60-second URL.
--
-- Uploads never finished (the browser closed, the network failed) lapse
-- after two hours; app.claim_media_deletions hands their keys, with those
-- queued by retention (0059), to the worker (/api/cron/deliver) to delete.
-- ============================================================================

-- ── What may be uploaded ──────────────────────────────────────────────────
-- 50 MB is the free Supabase plan's per-file ceiling (the project's global
-- limit); the bucket is created with the same limit and the same types, so
-- Storage refuses anything else even if this check were bypassed. Keep in
-- step with HOSTED_UPLOAD_MAX_BYTES and HOSTED_UPLOAD_TYPES in
-- src/lib/storage-limits.ts (tests/hosted-files.test.ts checks they agree).
create or replace function app.upload_max_bytes() returns bigint
  language sql immutable as $$ select 52428800::bigint $$;

create or replace function app.upload_types() returns text[]
  language sql immutable as $$
  select array['video/mp4', 'video/quicktime', 'video/webm', 'video/x-m4v',
               'audio/mpeg', 'audio/mp4', 'audio/x-m4a', 'audio/wav', 'audio/x-wav', 'audio/aac', 'audio/webm',
               'image/jpeg', 'image/png', 'image/webp',
               'application/pdf', 'application/msword',
               'application/vnd.openxmlformats-officedocument.wordprocessingml.document']
$$;

create or replace function app.upload_extension(p_mime text) returns text
  language sql immutable as $$
  select case p_mime
    when 'video/mp4' then 'mp4' when 'video/quicktime' then 'mov' when 'video/webm' then 'webm' when 'video/x-m4v' then 'm4v'
    when 'audio/mpeg' then 'mp3' when 'audio/mp4' then 'm4a' when 'audio/x-m4a' then 'm4a' when 'audio/wav' then 'wav'
    when 'audio/x-wav' then 'wav' when 'audio/aac' then 'aac' when 'audio/webm' then 'weba'
    when 'image/jpeg' then 'jpg' when 'image/png' then 'png' when 'image/webp' then 'webp'
    when 'application/pdf' then 'pdf' when 'application/msword' then 'doc'
    when 'application/vnd.openxmlformats-officedocument.wordprocessingml.document' then 'docx'
    else 'bin' end
$$;

revoke all on function app.upload_max_bytes(), app.upload_types(), app.upload_extension(text) from public, anon, authenticated;
grant execute on function app.upload_max_bytes(), app.upload_types(), app.upload_extension(text) to service_role;

-- ── Pending uploads ───────────────────────────────────────────────────────
-- Server-side bookkeeping only: no policy lets anyone but the service role
-- (and the functions below) read or write it.
create table if not exists file_upload (
  id            uuid primary key default gen_random_uuid(),
  studio_id     uuid not null references studio(id) on delete cascade,
  resource_id   uuid not null references resource(id) on delete cascade,
  object_key    text not null unique,
  file_name     text not null check (length(file_name) between 1 and 200),
  mime_type     text not null,
  size_bytes    bigint not null check (size_bytes > 0),
  requested_by  uuid references user_account(id) on delete set null,
  created_at    timestamptz not null default now(),
  expires_at    timestamptz not null default now() + interval '2 hours',
  finished_at   timestamptz,
  lapsed_at     timestamptz
);
create index if not exists file_upload_open on file_upload (expires_at) where finished_at is null and lapsed_at is null;
create index if not exists file_upload_by on file_upload (requested_by, created_at);
alter table file_upload enable row level security;
alter table file_upload force row level security;
revoke all on file_upload from public, anon, authenticated;
grant select, insert, update, delete on file_upload to service_role;

-- The worker's bookkeeping on the deletion queue (0059).
alter table media_deletion add column if not exists attempted_at timestamptz;
alter table media_deletion add column if not exists attempts smallint not null default 0;
create index if not exists media_deletion_open on media_deletion (queued_at) where done_at is null;

-- Who may put a file on this piece of material: as the resource policies
-- (0012): the office, or the teacher who added it.
create or replace function app.can_attach_file(p_resource uuid) returns uuid
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare r record;
begin
  select id, studio_id, created_by into r from resource where id = p_resource and deleted_at is null;
  if r.id is null or auth.uid() is null then return null; end if;
  if not (app.is_admin(r.studio_id) or (app.has_role(r.studio_id, 'teacher') and r.created_by = auth.uid())) then
    return null;
  end if;
  return r.studio_id;
end $$;
revoke all on function app.can_attach_file(uuid) from public, anon;
grant execute on function app.can_attach_file(uuid) to authenticated, service_role;

-- ── 1. Begin an upload ────────────────────────────────────────────────────
create or replace function app.file_upload_begin(p_resource uuid, p_file_name text, p_mime text, p_size bigint)
  returns table (upload_id uuid, object_key text, max_bytes bigint)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; nm text := btrim(coalesce(p_file_name, '')); recent int; k text; uid_ uuid;
begin
  if auth.uid() is null then
    raise exception 'SIGNED_OUT: sign in to upload a file' using errcode = 'insufficient_privilege';
  end if;
  sid := app.can_attach_file(p_resource);
  if sid is null then
    raise exception 'FORBIDDEN: only the office, or whoever added this material, can add its file' using errcode = 'insufficient_privilege';
  end if;
  if not app.studio_writable(sid) then
    raise exception 'READ_ONLY: this school is read only at the moment' using errcode = 'insufficient_privilege';
  end if;
  if p_mime is null or not (p_mime = any (app.upload_types())) then
    raise exception 'UNSUPPORTED: that kind of file cannot be uploaded. Use a video (MP4, MOV, WebM), music (MP3, M4A, WAV), a photo (JPEG, PNG, WebP), a PDF or a Word document.'
      using errcode = 'check_violation';
  end if;
  if p_size is null or p_size < 1 then
    raise exception 'INVALID: that file is empty' using errcode = 'check_violation';
  end if;
  if p_size > app.upload_max_bytes() then
    raise exception 'TOO_LARGE: that file is over the % MB limit', app.upload_max_bytes() / 1048576 using errcode = 'check_violation';
  end if;
  if nm = '' then nm := 'file.' || app.upload_extension(p_mime); end if;
  nm := left(regexp_replace(nm, '[\x00-\x1f/\\]', '_', 'g'), 200);

  select count(*) into recent from file_upload f
   where f.requested_by = auth.uid() and f.created_at > now() - interval '1 hour' and f.finished_at is null;
  if recent >= 30 then
    raise exception 'SLOW_DOWN: too many unfinished uploads. Wait a while and try again.' using errcode = 'check_violation';
  end if;

  -- <school>/<resource>/<random>.<ext>: 122 random bits, nothing from the file name.
  k := sid || '/' || p_resource || '/' || gen_random_uuid() || '.' || app.upload_extension(p_mime);
  insert into file_upload (studio_id, resource_id, object_key, file_name, mime_type, size_bytes, requested_by)
  values (sid, p_resource, k, nm, p_mime, p_size, auth.uid())
  returning id into uid_;
  upload_id := uid_; object_key := k; max_bytes := app.upload_max_bytes();
  return next;
end $$;
revoke all on function app.file_upload_begin(uuid, text, text, bigint) from public, anon;
grant execute on function app.file_upload_begin(uuid, text, text, bigint) to authenticated, service_role;

-- ── 2. Finish it, once the object is in the bucket ────────────────────────
-- p_size and p_mime are what Storage itself reports for the object (the
-- server asks it), not what the browser said.
create or replace function app.file_upload_finish(p_upload uuid, p_size bigint, p_mime text)
  returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare u file_upload; sid uuid; old_key text; path text;
begin
  select * into u from file_upload where id = p_upload for update;
  if u.id is null or auth.uid() is null or u.requested_by is distinct from auth.uid() then
    raise exception 'NOT_FOUND: that upload was not found' using errcode = 'no_data_found';
  end if;
  path := 'object:' || u.object_key;
  if u.finished_at is not null then return path; end if;          -- finished already: same answer
  if u.lapsed_at is not null or u.expires_at < now() then
    raise exception 'EXPIRED: that upload took too long. Try again.' using errcode = 'check_violation';
  end if;
  sid := app.can_attach_file(u.resource_id);
  if sid is null or sid <> u.studio_id then
    raise exception 'FORBIDDEN: only the office, or whoever added this material, can add its file' using errcode = 'insufficient_privilege';
  end if;
  if not app.studio_writable(sid) then
    raise exception 'READ_ONLY: this school is read only at the moment' using errcode = 'insufficient_privilege';
  end if;
  if p_size is null or p_size < 1 or p_size > app.upload_max_bytes() then
    raise exception 'TOO_LARGE: that file is over the % MB limit', app.upload_max_bytes() / 1048576 using errcode = 'check_violation';
  end if;
  if p_mime is not null and p_mime <> u.mime_type then
    raise exception 'UNSUPPORTED: the file stored is not the kind that was announced' using errcode = 'check_violation';
  end if;

  select object_key into old_key from resource_file where resource_id = u.resource_id;
  insert into resource_file (studio_id, resource_id, file_name, mime_type, size_bytes, object_key, bytes, uploaded_by)
  values (sid, u.resource_id, u.file_name, u.mime_type, p_size, u.object_key, null, auth.uid())
  on conflict (resource_id) do update
    set file_name = excluded.file_name, mime_type = excluded.mime_type, size_bytes = excluded.size_bytes,
        object_key = excluded.object_key, bytes = null, uploaded_by = excluded.uploaded_by,
        deleted_at = null, updated_at = now();
  if old_key is not null and old_key <> u.object_key then
    insert into media_deletion (studio_id, object_key) values (sid, old_key);
  end if;
  update resource set storage_path = path, url = null, updated_at = now() where id = u.resource_id;
  update file_upload set finished_at = now(), size_bytes = p_size where id = u.id;
  return path;
end $$;
revoke all on function app.file_upload_finish(uuid, bigint, text) from public, anon;
grant execute on function app.file_upload_finish(uuid, bigint, text) to authenticated, service_role;

-- The object an upload of the caller's own is for (the server asks Storage
-- about it before finishing). Nothing for anyone else's upload.
create or replace function app.file_upload_pending(p_upload uuid) returns table (object_key text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select f.object_key from file_upload f
   where f.id = p_upload and auth.uid() is not null and f.requested_by = auth.uid() and f.lapsed_at is null
$$;
revoke all on function app.file_upload_pending(uuid) from public, anon;
grant execute on function app.file_upload_pending(uuid) to authenticated, service_role;

-- ── 3. May this person have this file? ────────────────────────────────────
-- Under the caller's own policies (invoker): no row, no URL.
create or replace function app.file_download(p_object text)
  returns table (file_name text, mime_type text, size_bytes integer, shows_children boolean)
  language sql stable security invoker set search_path = public, app, pg_temp as $$
  select f.file_name, f.mime_type, f.size_bytes, r.shows_children
    from resource_file f
    join resource r on r.id = f.resource_id and r.deleted_at is null
   where f.object_key = p_object and f.deleted_at is null and f.bytes is null
$$;
revoke all on function app.file_download(text) from public, anon;
grant execute on function app.file_download(text) to authenticated, service_role;

-- ── 4. The worker: objects to delete ──────────────────────────────────────
-- Lapsed uploads join the queue; then up to p_limit keys are handed out,
-- each to one worker at a time (a key not confirmed within ten minutes is
-- handed out again, at most eight times).
create or replace function app.claim_media_deletions(p_limit int default 100)
  returns table (id uuid, object_key text)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  with lapsed as (
    update file_upload f set lapsed_at = now()
     where f.finished_at is null and f.lapsed_at is null and f.expires_at < now()
    returning f.studio_id, f.object_key)
  insert into media_deletion (studio_id, object_key) select l.studio_id, l.object_key from lapsed l;

  return query
  with picked as (
    select d.id from media_deletion d
     where d.done_at is null and d.attempts < 8
       and (d.attempted_at is null or d.attempted_at < now() - interval '10 minutes')
     order by d.queued_at
     limit greatest(1, least(coalesce(p_limit, 100), 1000))
     for update skip locked)
  update media_deletion d set attempted_at = now(), attempts = d.attempts + 1
    from picked where d.id = picked.id
  returning d.id, d.object_key;
end $$;

create or replace function app.media_deleted(p_ids uuid[]) returns integer
  language sql security definer set search_path = public, app, pg_temp as $$
  with done as (update media_deletion set done_at = now() where id = any (p_ids) and done_at is null returning 1)
  select count(*)::int from done
$$;

revoke all on function app.claim_media_deletions(int), app.media_deleted(uuid[]) from public, anon, authenticated;
grant execute on function app.claim_media_deletions(int), app.media_deleted(uuid[]) to service_role;
