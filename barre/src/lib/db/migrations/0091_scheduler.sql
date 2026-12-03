-- ============================================================================
-- 0091 · The scheduler in the database: pg_cron and pg_net (hosted only)
-- ----------------------------------------------------------------------------
-- Hosted Swayvo needs two things every minute, on any Vercel plan:
--
--   swayvo-tick     select app.tick()          automations, reminders, digests,
--                                              retention (0085), inside Postgres
--   swayvo-deliver  select app.cron_deliver()  pg_net posts to the app's
--                                              /api/cron/deliver/ route, which
--                                              sends the email/text/push queue
--                                              and deletes media due to go
--
-- plus a nightly clean-up of pg_cron's own run log.
--
-- The deliver call carries a shared secret (CRON_SECRET in Vercel). It and
-- the route's address are read from Supabase Vault, never from a table
-- anyone can select and never from this file:
--
--   select vault.create_secret('<the CRON_SECRET value>', 'swayvo_cron_secret');
--   select vault.create_secret('https://<app>/api/cron/deliver/', 'swayvo_deliver_url');
--
-- and, only while the app sits behind Vercel's Deployment Protection (a
-- preview), Vercel's "Protection Bypass for Automation" secret:
--
--   select vault.create_secret('<bypass secret>', 'swayvo_vercel_bypass');
--
-- Where pg_cron is not installed (the demo's PGlite, the test databases, a
-- project that has not enabled it yet) this migration schedules nothing and
-- changes nothing else. Enable pg_cron and pg_net, then run
-- `select app.schedule_jobs();` — it is safe to run any number of times.
-- docs/DELIVERY.md, "The scheduler", has the steps and the checks.
-- ============================================================================

-- ── Ask Vault for a secret, if Vault is there ─────────────────────────────
-- Dynamic SQL, so this compiles (and returns null) where Vault is absent.
create or replace function app.vault_secret(p_name text) returns text
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare v text;
begin
  if to_regclass('vault.decrypted_secrets') is null then return null; end if;
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 order by created_at desc limit 1'
    into v using p_name;
  return nullif(btrim(v), '');
end $$;
revoke all on function app.vault_secret(text) from public, anon, authenticated, service_role;

-- ── The deliver trigger: one HTTPS POST to the app, through pg_net ────────
-- Returns pg_net's request id, or null when something is not set up yet (no
-- pg_net, no secret, no address): then it does nothing, quietly, and the
-- check in docs/DELIVERY.md shows why. pg_net sends the request after this
-- transaction commits and records the answer in net._http_response.
create or replace function app.cron_deliver() returns bigint
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare url text; secret text; bypass text; id bigint; hdrs jsonb;
begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'net' and p.proname = 'http_post') then
    return null;
  end if;
  url := app.vault_secret('swayvo_deliver_url');
  secret := app.vault_secret('swayvo_cron_secret');
  if url is null or secret is null then return null; end if;
  if url !~ '^https://[^/\s]+/\S*$' and url !~ '^http://(127\.0\.0\.1|localhost)(:[0-9]+)?/\S*$' then
    raise exception 'INVALID: swayvo_deliver_url must be the app''s https address' using errcode = 'check_violation';
  end if;
  hdrs := jsonb_build_object('content-type', 'application/json', 'authorization', 'Bearer ' || secret);
  bypass := app.vault_secret('swayvo_vercel_bypass');
  if bypass is not null then hdrs := hdrs || jsonb_build_object('x-vercel-protection-bypass', bypass); end if;
  execute 'select net.http_post(url := $1, body := $2, headers := $3, timeout_milliseconds := 55000)'
    into id using url, jsonb_build_object('from', 'pg_cron'), hdrs;
  return id;
end $$;
revoke all on function app.cron_deliver() from public, anon, authenticated, service_role;

-- ── Scheduling, idempotently ──────────────────────────────────────────────
-- Not security definer: pg_cron runs each job as the role that scheduled it,
-- which must be the project's `postgres` (the migration runner), not a
-- function owner chosen here. Each job is replaced by name, so running this
-- again (or after a change to a schedule) leaves exactly one of each.
create or replace function app.schedule_jobs() returns text
  language plpgsql set search_path = public, app, pg_temp as $$
declare j record;
begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'cron' and p.proname = 'schedule')
     or to_regclass('cron.job') is null then
    return 'pg_cron is not enabled here: nothing scheduled';
  end if;
  for j in select * from (values
      ('swayvo-tick',         '* * * * *',  'select app.tick()'),
      ('swayvo-deliver',      '* * * * *',  'select app.cron_deliver()'),
      ('swayvo-cron-cleanup', '17 3 * * *', 'delete from cron.job_run_details where end_time < now() - interval ''7 days''')
    ) as t(name, schedule, command)
  loop
    execute 'select cron.unschedule(jobid) from cron.job where jobname = $1' using j.name;
    execute 'select cron.schedule($1, $2, $3)' using j.name, j.schedule, j.command;
  end loop;
  return 'scheduled: swayvo-tick, swayvo-deliver, swayvo-cron-cleanup';
end $$;
revoke all on function app.schedule_jobs() from public, anon, authenticated, service_role;

-- Stop everything this file scheduled (for a project being retired, or to
-- hand the work to Vercel Cron instead): select app.unschedule_jobs();
create or replace function app.unschedule_jobs() returns integer
  language plpgsql set search_path = public, app, pg_temp as $$
declare n integer := 0;
begin
  if to_regclass('cron.job') is null then return 0; end if;
  execute $q$select count(cron.unschedule(jobid))::int from cron.job
              where jobname in ('swayvo-tick', 'swayvo-deliver', 'swayvo-cron-cleanup')$q$ into n;
  return n;
end $$;
revoke all on function app.unschedule_jobs() from public, anon, authenticated, service_role;

-- Where pg_cron is enabled, schedule now; elsewhere this says so and stops.
select app.schedule_jobs();
