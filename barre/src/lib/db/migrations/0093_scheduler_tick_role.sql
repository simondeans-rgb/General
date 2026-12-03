-- ============================================================================
-- 0093 · The scheduled tick runs as the trusted server role
-- ----------------------------------------------------------------------------
-- pg_cron runs a job as the role that scheduled it (the project's `postgres`).
-- app.tick() calls app.run_automations(), which refuses anyone who is neither
-- the office nor `service_role` — so on the first real project every tick
-- failed with "only the office runs automations". The job now switches to
-- `service_role` for the tick, exactly as the tests and scripts/deliver.mts
-- call it, then switches back. Re-scheduling replaces the job by name.
-- ============================================================================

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
      ('swayvo-tick',         '* * * * *',  'set role service_role; select app.tick(); reset role;'),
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

-- Where pg_cron is enabled, replace the job now; elsewhere this says so and stops.
select app.schedule_jobs();
