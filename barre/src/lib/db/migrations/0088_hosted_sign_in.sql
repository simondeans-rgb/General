-- ============================================================================
-- 0088 · Hosted mode: real sign-in, and migrations recorded as they apply
-- ----------------------------------------------------------------------------
-- In hosted mode people sign in with Supabase Auth. The server verifies their
-- access token and maps the Supabase user to a Swayvo user_account through
-- auth_user_id; only then does it set `sub` (the user_account id) in
-- request.jwt.claims. The browser never chooses `sub`.
--
--   user_account.auth_user_id   which Supabase Auth user this person signs in as
--   app.link_auth_user()        first sign-in: link by verified email, server only
--   app.auth_session()          who a signed-in Supabase user is here, server only
--   app.schema_migrations       which migrations a hosted database has had
--
-- The demo is unchanged: it has no Supabase users, so auth_user_id stays null.
-- ============================================================================

alter table user_account add column if not exists auth_user_id uuid unique;

-- Only the server links an account. A person may edit their own user_account
-- row (user_self_update, 0006), so without this they could point it at any
-- Supabase user and sign in as themselves from someone else's login.
create or replace function app.guard_auth_user_id() returns trigger
  language plpgsql as $$
begin
  if current_user in ('authenticated', 'anon')
     and new.auth_user_id is distinct from (case when tg_op = 'UPDATE' then old.auth_user_id end) then
    raise exception 'FORBIDDEN: only Swayvo can link a sign-in to an account' using errcode = 'insufficient_privilege';
  end if;
  return new;
end $$;

drop trigger if exists user_account_auth_guard on user_account;
create trigger user_account_auth_guard before insert or update of auth_user_id on user_account
  for each row execute function app.guard_auth_user_id();

-- ── First sign-in: link by verified email ─────────────────────────────────
-- The server calls this only after Supabase has confirmed that the person
-- controls p_email (a magic link, or a confirmed sign-up). It links when
-- exactly one live account has that email and it is not linked to anyone
-- else; otherwise it links nothing and the person is asked to get an
-- invitation from their school. Returns the user_account id, or null.
--
-- An account created by accepting an invitation in hosted mode already has
-- id = the Supabase user's id (the server signs such a person in under their
-- own Supabase id until they are linked); that account is linked too.
create or replace function app.link_auth_user(p_auth uuid, p_email text)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare v uuid; n int;
begin
  if p_auth is null then return null; end if;
  select id into v from user_account where auth_user_id = p_auth;
  if v is not null then return v; end if;

  -- Created by an invitation accepted under this Supabase id (see above).
  update user_account set auth_user_id = p_auth, updated_at = now()
   where id = p_auth and auth_user_id is null and deleted_at is null
  returning id into v;
  if v is not null then return v; end if;

  if p_email is null or btrim(p_email) = '' then return null; end if;
  select count(*), min(id::text)::uuid into n, v from user_account
   where lower(email) = lower(btrim(p_email)) and deleted_at is null;
  if n <> 1 then return null; end if;
  update user_account set auth_user_id = p_auth, updated_at = now()
   where id = v and auth_user_id is null
  returning id into v;
  return v;   -- null when that account is already someone else's
end $$;

-- ── Who a Supabase user is here ───────────────────────────────────────────
-- One row when the Supabase user is linked: the account, whether they run
-- Swayvo itself, and the schools they belong to with their role in each.
create or replace function app.auth_session(p_auth uuid)
  returns table (user_id uuid, full_name text, email text, platform boolean, memberships jsonb)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select u.id, u.full_name, u.email,
         exists (select 1 from platform_admin p where p.user_id = u.id),
         coalesce((select jsonb_agg(jsonb_build_object('studio_id', m.studio_id, 'studio_name', s.name, 'role', m.role)
                                    order by array_position(array['owner','admin','teacher','guardian','student']::app_role[], m.role), s.name)
                     from membership m join studio s on s.id = m.studio_id
                    where m.user_id = u.id and m.deleted_at is null and s.deleted_at is null), '[]'::jsonb)
    from user_account u
   where u.auth_user_id = p_auth and u.deleted_at is null
$$;

-- Server only. Postgres lets everyone execute a new function unless told
-- otherwise; these must never be callable from a signed-in session.
revoke all on function app.link_auth_user(uuid, text) from public, anon, authenticated;
revoke all on function app.auth_session(uuid) from public, anon, authenticated;
grant execute on function app.link_auth_user(uuid, text) to service_role;
grant execute on function app.auth_session(uuid) to service_role;

-- ── Migrations, recorded ──────────────────────────────────────────────────
-- scripts/supabase-apply.mts applies the migrations newer than those listed
-- here and records each one. Not readable by any signed-in session.
create table if not exists app.schema_migrations (
  name        text primary key,
  applied_at  timestamptz not null default now()
);
revoke all on app.schema_migrations from public, anon, authenticated;
grant select, insert on app.schema_migrations to service_role;
