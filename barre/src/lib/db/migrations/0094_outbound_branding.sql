-- ============================================================================
-- 0094: what a branded email needs to know about its school
-- ----------------------------------------------------------------------------
-- The delivery worker (lib/delivery/providers.ts, deliverBatch) sends each
-- email with an HTML version that leads with the school's name on its own
-- colour (lib/delivery/email-html.ts). This gives the worker, as the service
-- role only, the name and brand colour of the schools in a batch: nothing
-- else about them.
-- ============================================================================

create or replace function app.outbound_branding(p_studios uuid[])
  returns table (studio_id uuid, name text, brand_colour text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.id, s.name, s.brand_colour from studio s where s.id = any(p_studios);
$$;
revoke all on function app.outbound_branding(uuid[]) from public;
grant execute on function app.outbound_branding(uuid[]) to service_role;
