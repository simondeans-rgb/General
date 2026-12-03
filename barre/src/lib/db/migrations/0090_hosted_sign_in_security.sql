-- ============================================================================
-- 0090 · Hosted sign-in: signing out everywhere, and invitations by email
-- ----------------------------------------------------------------------------
--   app.auth_session_live()     is this Supabase sign-in still current? server only
--   app.invitation_to_email()   who an invitation goes to, for the server to
--                               ask Supabase Auth to email it; counts sends
--
-- Hosted mode only in practice. In the demo (and the test database) there is
-- no auth.sessions table, so every sign-in counts as current.
-- ============================================================================

-- ── Signing out everywhere takes effect at once ───────────────────────────
-- A Supabase access token stays valid until it expires (an hour), even after
-- "sign out everywhere" has ended its session. The server asks this before
-- trusting a token: the session it names must still exist and not have run
-- out. Runs as its owner (Supabase's `postgres`, who can read auth.sessions).
create or replace function app.auth_session_live(p_session uuid)
  returns boolean
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare live boolean;
begin
  if p_session is null then return true; end if;   -- a token with no session id (not one Supabase issues)
  if to_regclass('auth.sessions') is null then return true; end if;
  execute 'select exists (select 1 from auth.sessions s where s.id = $1 and (s.not_after is null or s.not_after > now()))'
    into live using p_session;
  return live;
end $$;

revoke all on function app.auth_session_live(uuid) from public, anon, authenticated;
grant execute on function app.auth_session_live(uuid) to service_role;

-- ── An invitation, emailed by Supabase Auth ───────────────────────────────
-- The office (or whoever made the invitation) asks the server to email it.
-- The server calls this as that person: it says who the invitation is for,
-- only to someone allowed to see it, only while it can still be used, and
-- not too often (a person cannot be flooded with emails from a school).
alter table studio_invitation add column if not exists emailed_at timestamptz;
alter table studio_invitation add column if not exists times_emailed integer not null default 0;

create or replace function app.invitation_to_email(p_token text)
  returns table (email text, studio_name text, role app_role)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare inv studio_invitation;
begin
  if auth.uid() is null then
    raise exception 'FORBIDDEN: sign in to send an invitation' using errcode = 'insufficient_privilege';
  end if;
  select * into inv from studio_invitation where token_hash = app.hash_token(coalesce(p_token, '')) for update;
  if inv.id is null
     or not (app.is_admin(inv.studio_id) or app.is_platform_admin() or inv.invited_by = auth.uid()) then
    raise exception 'INVALID: this invitation link is not valid' using errcode = 'check_violation';
  end if;
  if inv.accepted_at is not null or inv.revoked_at is not null or inv.expires_at <= now() then
    raise exception 'INVALID: this invitation can no longer be used — make a new one' using errcode = 'check_violation';
  end if;
  if inv.emailed_at is not null and inv.emailed_at > now() - interval '1 minute' then
    raise exception 'SLOW_DOWN: this invitation was emailed a moment ago. Wait a minute before sending it again.'
      using errcode = 'check_violation';
  end if;
  if inv.times_emailed >= 5 then
    raise exception 'SLOW_DOWN: this invitation has been emailed five times. Copy the link and send it yourself, or make a new one.'
      using errcode = 'check_violation';
  end if;
  update studio_invitation set emailed_at = now(), times_emailed = times_emailed + 1 where id = inv.id;
  return query select inv.email, s.name, inv.role from studio s where s.id = inv.studio_id;
end $$;

revoke all on function app.invitation_to_email(text) from public, anon;
grant execute on function app.invitation_to_email(text) to authenticated, service_role;
