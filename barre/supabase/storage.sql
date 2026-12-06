-- ============================================================================
-- Swayvo · the private file store (Supabase Storage). Run once per project,
-- in the SQL Editor (or the Management API's SQL endpoint), as `postgres`.
-- Safe to run again: it creates what is missing and resets the rules.
--
-- One PRIVATE bucket, `media`, for everything people upload: class material,
-- videos and photos of children. Nobody reads or writes it with their own
-- sign-in. The app's server signs one-off upload URLs and 60-second read URLs
-- with the service role key, and only after the database has said yes to
-- that person (migration 0092; lib/server/files-route.ts). So:
--
--   · the bucket is not public: no /object/public/ URL ever works
--   · limits are on the bucket too: 50 MB, and only the types the app
--     accepts (src/lib/storage-limits.ts), so Storage itself refuses the rest
--   · RESTRICTIVE policies deny anon and authenticated everything in this
--     bucket — even if someone later adds a permissive policy for it by
--     mistake. The service role bypasses row level security, which is how
--     the server's signed URLs work.
--
-- Object keys are made by the database: <school id>/<material id>/<random>.<ext>.
-- If the bucket name is not `media`, set SUPABASE_STORAGE_BUCKET in Vercel.
-- ============================================================================
begin;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('media', 'media', false, 52428800, array[
  'video/mp4', 'video/quicktime', 'video/webm', 'video/x-m4v',
  'audio/mpeg', 'audio/mp4', 'audio/x-m4a', 'audio/wav', 'audio/x-wav', 'audio/aac', 'audio/webm',
  'image/jpeg', 'image/png', 'image/webp',
  'application/pdf', 'application/msword',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document'])
on conflict (id) do update
  set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

-- Earlier drafts (docs/SECURITY.md before round 8) let signed-in staff write
-- through the storage API under the bucket's own policies. Those are gone.
drop policy if exists media_read on storage.objects;
drop policy if exists media_write on storage.objects;
drop policy if exists media_delete on storage.objects;

-- Deny-all for everyone but the service role, on objects and on the bucket row.
drop policy if exists swayvo_media_deny on storage.objects;
create policy swayvo_media_deny on storage.objects as restrictive for all to anon, authenticated
  using (bucket_id <> 'media') with check (bucket_id <> 'media');

drop policy if exists swayvo_media_bucket_deny on storage.buckets;
create policy swayvo_media_bucket_deny on storage.buckets as restrictive for all to anon, authenticated
  using (id <> 'media') with check (id <> 'media');

commit;

-- Check (read only):
--   select id, public, file_size_limit, allowed_mime_types from storage.buckets;
--     → media | false | 52428800 | {video/mp4,…}
--   select policyname, permissive, roles, cmd from pg_policies where schemaname = 'storage';
--     → swayvo_media_deny and swayvo_media_bucket_deny, RESTRICTIVE, {anon,authenticated}, ALL

-- ---------------------------------------------------------------------------
-- The public "brand" bucket: the logo the sign-in emails show
-- (scripts/build-email-templates.mjs). Public read, PNG only, 1 MB; nothing
-- else goes in it, and nobody but the service role can write to it. Upload
-- public/brand/email/swayvo-logo-email.png as swayvo-logo-email.png with the
-- dashboard (Storage → brand → Upload) or the service role.
--
--   insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
--   values ('brand', 'brand', true, 1048576, array['image/png'])
--   on conflict (id) do update set public = true, file_size_limit = 1048576, allowed_mime_types = array['image/png'];
--
-- Check: https://<ref>.supabase.co/storage/v1/object/public/brand/swayvo-logo-email.png answers 200.
