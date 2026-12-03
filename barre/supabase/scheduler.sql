-- ============================================================================
-- Swayvo · the every-minute scheduler (pg_cron + pg_net). Run once per
-- project, in the SQL Editor, as `postgres`, AFTER migration 0091 is applied
-- (scripts/supabase-apply.mts). Steps 1 and 3 are safe to run again.
--
--   swayvo-tick     every minute   select app.tick()          (inside Postgres)
--   swayvo-deliver  every minute   select app.cron_deliver()  → pg_net POSTs to
--                                  https://<app>/api/cron/deliver/ with the
--                                  CRON_SECRET, which sends the email/text/push
--                                  queue and deletes media due to go
--   swayvo-cron-cleanup  03:17     keeps pg_cron's run log to 7 days
--
-- docs/DELIVERY.md, "The scheduler", explains each part.
-- ============================================================================

-- 1. The extensions (Database → Extensions in the dashboard does the same).
create extension if not exists pg_cron;
create extension if not exists pg_net;

-- 2. The secret and the address, in Vault (encrypted; only `postgres` reads
--    them). Use the SAME value as CRON_SECRET in Vercel: 32+ random
--    characters, e.g. `openssl rand -hex 32`. Replace both placeholders.
--    To change one later: select vault.update_secret(id, '<new>') using the
--    id from vault.secrets.
select vault.create_secret('<CRON_SECRET value>', 'swayvo_cron_secret', 'Swayvo: bearer secret for /api/cron/deliver');
select vault.create_secret('https://<app address>/api/cron/deliver/', 'swayvo_deliver_url', 'Swayvo: the worker route pg_cron calls');
-- Only while the app is behind Vercel's Deployment Protection (previews): the
-- project's "Protection Bypass for Automation" secret (Vercel → Settings →
-- Deployment Protection). Leave it out for a public production address.
-- select vault.create_secret('<bypass secret>', 'swayvo_vercel_bypass', 'Swayvo: Vercel protection bypass for pg_net');

-- 3. Schedule (replaces any earlier copy of each job, by name).
select app.schedule_jobs();

-- Checks (read only):
--   select jobname, schedule, command, active from cron.job order by jobname;
--   select j.jobname, d.status, d.return_message, d.start_time
--     from cron.job_run_details d join cron.job j using (jobid)
--    order by d.start_time desc limit 10;               -- 'succeeded' every minute
--   select id, status_code, left(content, 200) as body, error_msg, created
--     from net._http_response order by created desc limit 5;   -- 200 {"ok":true,…}
--
-- To stop:  select app.unschedule_jobs();
