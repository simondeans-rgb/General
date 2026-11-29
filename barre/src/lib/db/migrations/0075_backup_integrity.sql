-- ============================================================================
-- 0075 · One school's backup, restore and integrity check
--        (expert panel: SW-005; docs/operations/BACKUP-AND-RECOVERY.md)
-- ----------------------------------------------------------------------------
-- The database-wide backup is the hosting provider's (point-in-time
-- recovery). These functions are for one school: taking everything it holds
-- as one JSON document, putting it back into a database (or a school) that
-- does not have it, and checking that what is there adds up.
--
--   app.school_tables()            which tables hold a school's rows, found
--                                  from the catalogue, so a table added by a
--                                  later migration is included without
--                                  anyone remembering to list it
--   app.school_export(studio)      the owner (or an operator, as
--                                  service_role) takes it all
--   app.school_wipe(studio, name)  operators only: removes one school, to
--                                  restore over a broken copy (erasing a
--                                  cancelled school now uses the same
--                                  complete delete: it failed on refunds)
--   app.school_restore(document)   operators only: loads an export into a
--                                  database where that school is absent
--   app.integrity_check(studio)    ledger and balance mismatches, rows that
--                                  point at nothing or at another school,
--                                  live rows under deleted ones, classes
--                                  over capacity
-- ============================================================================

-- Every table with a studio_id, the studio row itself, and the tables that
-- hang off them without a studio_id of their own (a message's reads, a
-- session's credits), found through their foreign key.
create or replace function app.school_tables()
  returns table (table_name text, filter_column text, parent_table text, parent_column text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with base as (
    select c.oid, c.relname::text as t from pg_class c join pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public' and c.relkind in ('r', 'p')
       and c.relname <> 'scope_grant'),                 -- exists only inside one call (0062)
  scoped as (
    select b.oid, b.t from base b
     where exists (select 1 from pg_attribute a where a.attrelid = b.oid and a.attname = 'studio_id' and not a.attisdropped)),
  anchors as (select oid, t from scoped union all select oid, t from base where t = 'studio'),
  dep as (
    select distinct on (b.t) b.t, a.attname::text as col, p.t as parent, pa.attname::text as pcol
      from base b
      join pg_constraint k on k.conrelid = b.oid and k.contype = 'f' and cardinality(k.conkey) = 1
      join pg_attribute a on a.attrelid = b.oid and a.attnum = k.conkey[1]
      join anchors p on p.oid = k.confrelid
      join pg_attribute pa on pa.attrelid = k.confrelid and pa.attnum = k.confkey[1]
     where b.t not in (select t from anchors)
     order by b.t, (p.t = 'studio'), k.conname)
  select 'studio', 'id', null::text, null::text
  union all select t, 'studio_id', null, null from scoped
  union all select t, col, parent, pcol from dep
$$;

-- The WHERE clause that picks one school's rows of a table (alias x).
create or replace function app.school_filter(p_column text, p_parent text, p_parent_column text) returns text
  language sql immutable as $$
  select case when p_parent is null or p_parent = 'studio' then format('x.%I = $1', p_column)
              else format('x.%I in (select p.%I from %I p where p.studio_id = $1)', p_column, p_parent_column, p_parent) end
$$;

create or replace function app.is_service_role() returns boolean
  language sql stable as $$ select current_setting('role', true) = 'service_role' $$;

-- Figures to compare after a restore: if these match, the money matches.
create or replace function app.school_checksums(p_studio uuid) returns jsonb
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select jsonb_build_object(
    'families', (select count(*) from family where studio_id = p_studio),
    'students', (select count(*) from student where studio_id = p_studio),
    'invoices', (select count(*) from invoice where studio_id = p_studio),
    'payments', (select count(*) from payment where studio_id = p_studio),
    'balance_minor', (select coalesce(sum(balance_minor), 0) from family where studio_id = p_studio and deleted_at is null),
    'invoiced_minor', (select coalesce(sum(total_minor), 0) from invoice where studio_id = p_studio and deleted_at is null and status not in ('draft', 'void')),
    'paid_minor', (select coalesce(sum(paid_minor), 0) from invoice where studio_id = p_studio and deleted_at is null),
    'enrolments_active', (select count(*) from enrolment where studio_id = p_studio and status = 'active' and deleted_at is null))
$$;

-- ── Export ─────────────────────────────────────────────────────────────────
-- The owner gets everything except live secrets (calendar feed tokens: a
-- leaked file would otherwise show children's timetables to anyone). An
-- operator (service_role) gets everything, for a restore.
create or replace function app.school_export(p_studio uuid) returns jsonb
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare full_ boolean := app.is_service_role(); t record; rows_ jsonb; tables_ jsonb := '{}'; counts jsonb := '{}';
        omitted jsonb := '{}'; users_ jsonb; plans jsonb; s studio; ids text;
begin
  if not full_ and not app.has_role(p_studio, 'owner') then
    raise exception 'FORBIDDEN: only the school''s owner can export all of its data' using errcode = 'insufficient_privilege';
  end if;
  select * into s from studio where id = p_studio;
  if s.id is null then raise exception 'NOT_FOUND: school' using errcode = 'no_data_found'; end if;

  for t in select * from app.school_tables() order by 1 loop
    if not full_ and t.table_name in ('calendar_token') then
      omitted := omitted || jsonb_build_object(t.table_name, 'Calendar feed links are secrets: people make new ones after a restore');
      continue;
    end if;
    execute format('select coalesce(jsonb_agg(to_jsonb(x)), ''[]''::jsonb) from %I x where %s',
                   t.table_name, app.school_filter(t.filter_column, t.parent_table, t.parent_column))
      using p_studio into rows_;
    tables_ := tables_ || jsonb_build_object(t.table_name, rows_);
    counts := counts || jsonb_build_object(t.table_name, jsonb_array_length(rows_));
  end loop;

  -- The people the school's rows name (they may belong to other schools too,
  -- so a restore adds them only where missing), and the school's plan.
  select string_agg(format('select (r->>%L)::uuid from jsonb_array_elements($1->%L) r', a.attname, c.relname), ' union ')
    into ids
    from pg_constraint k
    join pg_class c on c.oid = k.conrelid
    join pg_attribute a on a.attrelid = k.conrelid and a.attnum = k.conkey[1]
   where k.contype = 'f' and k.confrelid = 'public.user_account'::regclass and cardinality(k.conkey) = 1
     and c.relname::text in (select jsonb_object_keys(tables_));
  execute format('select coalesce(jsonb_agg(to_jsonb(u)), ''[]''::jsonb) from user_account u where u.id in (%s)',
                 coalesce(ids, 'select null::uuid'))
    using tables_ into users_;
  select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) into plans from plan p where p.id = s.plan_id;

  return jsonb_build_object(
    'format', 'swayvo-school-export', 'version', 1,
    'exported_at', now(), 'studio_id', p_studio, 'school', s.name,
    'complete', full_, 'omitted', omitted,
    'counts', counts, 'checksums', app.school_checksums(p_studio),
    'globals', jsonb_build_object('user_account', users_, 'plan', plans),
    'tables', tables_);
end $$;

-- ── Wipe (operators) ───────────────────────────────────────────────────────
-- Removes every row of one school. Triggers and foreign keys are set aside
-- while it runs (as a restore loads rows exactly as they were), so nothing
-- else is touched: people who also belong to another school keep their
-- accounts. Internal; called by the two checked functions below.
create or replace function app.school_delete_rows(p_studio uuid, p_keep_audit boolean) returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare t record; n bigint; counts jsonb := '{}';
begin
  -- Erasure has always left the school's audit entries behind without the
  -- school (0019; RETENTION-POLICY-DRAFT §7). A wipe before a restore does
  -- not: the export brings them back.
  if p_keep_audit then update audit_log set studio_id = null where studio_id = p_studio; end if;
  perform set_config('session_replication_role', 'replica', true);
  -- Dependents first: they are found through rows that are about to go.
  for t in select * from app.school_tables() order by (parent_table is null), (table_name = 'studio'), table_name loop
    execute format('delete from %I x where %s', t.table_name, app.school_filter(t.filter_column, t.parent_table, t.parent_column))
      using p_studio;
    get diagnostics n = row_count;
    if n > 0 then counts := counts || jsonb_build_object(t.table_name, n); end if;
  end loop;
  perform set_config('session_replication_role', 'origin', true);
  delete from scope_grant where studio_id = p_studio;
  return counts;
end $$;
revoke all on function app.school_delete_rows(uuid, boolean) from public, authenticated, anon;

-- The first step of restoring a school over a broken copy.
create or replace function app.school_wipe(p_studio uuid, p_confirm_name text) returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s studio; counts jsonb;
begin
  if not app.is_service_role() then
    raise exception 'FORBIDDEN: only an operator can wipe a school' using errcode = 'insufficient_privilege';
  end if;
  select * into s from studio where id = p_studio;
  if s.id is null then raise exception 'NOT_FOUND: school' using errcode = 'no_data_found'; end if;
  if p_confirm_name is distinct from s.name then
    raise exception 'INVALID: type the school''s name exactly to confirm' using errcode = 'check_violation';
  end if;
  counts := app.school_delete_rows(p_studio, false);
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (null, null, 'purge', 'studio', p_studio, 'School wiped for a restore: ' || s.slug);
  return counts;
end $$;

-- Erasure after cancellation (as 0019), now with every table the school has
-- rows in. It used to delete a fixed list and rely on cascades, and failed
-- once a school had refunds or credit notes (they hold on to payments and
-- invoices), so a cancelled school with any refund could not be erased.
create or replace function app.platform_purge_studio(p_studio uuid, p_confirm_name text) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s studio;
begin
  if not app.is_platform_super() then
    raise exception 'FORBIDDEN: only a Swayvo super admin can erase a school' using errcode = 'insufficient_privilege';
  end if;
  select * into s from studio where id = p_studio;
  if s.id is null then raise exception 'NOT_FOUND: school' using errcode = 'no_data_found'; end if;
  if s.status <> 'cancelled' or s.data_deletion_due_on is null or s.data_deletion_due_on > current_date then
    raise exception 'INVALID: a school can be erased only once cancelled and its notice period (until %) has passed',
      coalesce(s.data_deletion_due_on::text, 'not set') using errcode = 'check_violation';
  end if;
  if p_confirm_name is distinct from s.name then
    raise exception 'INVALID: type the school''s name exactly to confirm' using errcode = 'check_violation';
  end if;
  perform app.school_delete_rows(p_studio, true);
  -- The erasure itself is recorded without the school: studio_id is gone.
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (null, auth.uid(), 'purge', 'studio', p_studio, 'School erased after cancellation: ' || s.slug);
end $$;

-- ── Restore (operators) ────────────────────────────────────────────────────
-- Loads an export into a database where that school does not exist: rows go
-- back exactly as they were (ids, derived figures, history), with triggers
-- set aside so nothing is recalculated, re-notified or re-logged. Columns
-- added by later migrations take their defaults; columns the export has
-- that this database no longer does are ignored. Returns the row counts,
-- the checksums before and after, and what the integrity check found.
create or replace function app.school_restore(p_data jsonb) returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid := (p_data->>'studio_id')::uuid; tname text; rows_ jsonb; cols text; n bigint;
        counts jsonb := '{}'; skipped jsonb := '[]'; seq record; problems jsonb;
begin
  if not app.is_service_role() then
    raise exception 'FORBIDDEN: only an operator can restore a school' using errcode = 'insufficient_privilege';
  end if;
  if p_data->>'format' is distinct from 'swayvo-school-export' or sid is null then
    raise exception 'INVALID: this is not a school export' using errcode = 'check_violation';
  end if;
  if exists (select 1 from studio where id = sid) then
    raise exception 'INVALID: this school already exists here — wipe it first (app.school_wipe)' using errcode = 'check_violation';
  end if;

  perform set_config('session_replication_role', 'replica', true);
  for tname, rows_ in
    select key, value from jsonb_each(coalesce(p_data->'globals', '{}')) union all
    select key, value from jsonb_each(p_data->'tables')
  loop
    if tname not in (select table_name from app.school_tables()) and tname not in ('user_account', 'plan') then
      skipped := skipped || to_jsonb(tname);
      continue;
    end if;
    continue when jsonb_array_length(rows_) = 0;
    select string_agg(quote_ident(a.attname), ', ' order by a.attnum) into cols
      from pg_attribute a
     where a.attrelid = format('public.%I', tname)::regclass and a.attnum > 0 and not a.attisdropped
       and a.attgenerated = '' and a.attname in (select jsonb_object_keys(rows_->0));
    execute format('insert into %I (%s) overriding system value select %s from jsonb_populate_recordset(null::%I, $1) %s',
                   tname, cols, cols, tname,
                   case when tname in ('user_account', 'plan') then 'on conflict do nothing' else '' end)
      using rows_;
    get diagnostics n = row_count;
    counts := counts || jsonb_build_object(tname, n);
  end loop;
  -- A plan that exists here under another id (each database seeds its own
  -- plans) is the same plan: the school keeps its plan by code.
  update studio s set plan_id = p.id
    from jsonb_array_elements(coalesce(p_data->'globals'->'plan', '[]')) x join plan p on p.code = x->>'code'
   where s.id = sid and s.plan_id = (x->>'id')::uuid and s.plan_id is distinct from p.id;
  perform set_config('session_replication_role', 'origin', true);

  -- Serial columns carry on after the highest restored value.
  for seq in
    select c.relname::text t, a.attname::text col, pg_get_serial_sequence(format('public.%I', c.relname), a.attname) s
      from pg_class c join pg_namespace ns on ns.oid = c.relnamespace join pg_attribute a on a.attrelid = c.oid
     where ns.nspname = 'public' and c.relname::text in (select jsonb_object_keys(p_data->'tables'))
       and a.attnum > 0 and not a.attisdropped
       and pg_get_serial_sequence(format('public.%I', c.relname), a.attname) is not null
  loop
    execute format('select setval(%L, greatest((select coalesce(max(%I), 0) from %I), (select last_value from %s)))',
                   seq.s, seq.col, seq.t, seq.s);
  end loop;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, null, 'restore', 'studio', sid, 'Restored from an export taken ' || coalesce(p_data->>'exported_at', '?'));

  select coalesce(jsonb_agg(to_jsonb(i)), '[]') into problems from app.integrity_check(sid) i where i.severity = 'error';
  return jsonb_build_object('studio_id', sid, 'counts', counts, 'skipped', skipped,
                            'checksums_exported', p_data->'checksums', 'checksums_restored', app.school_checksums(sid),
                            'integrity_errors', problems);
end $$;

-- ── Integrity check ────────────────────────────────────────────────────────
-- Errors: figures that disagree with the rows they are derived from, and
-- rows pointing at nothing or at another school. Warnings: live rows under
-- deleted ones, and classes holding more children than places.
create or replace function app.integrity_check(p_studio uuid)
  returns table (check_name text, severity text, entity text, entity_id uuid, detail text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare k record; n bigint; ex uuid; has_id boolean;
begin
  if not app.is_service_role() and not app.is_admin(p_studio) then
    raise exception 'FORBIDDEN: only the studio office can check the data' using errcode = 'insufficient_privilege';
  end if;

  -- The ledger (0016): every figure from the rows that justify it.
  return query
  select 'invoice_subtotal', 'error', 'invoice', i.id,
         i.number || ': subtotal ' || app.gbp(i.subtotal_minor) || ', lines add up to ' || app.gbp(s.sum_)
    from invoice i cross join lateral (select coalesce(sum(it.total_minor), 0)::bigint sum_ from invoice_item it
                                        where it.invoice_id = i.id and it.deleted_at is null) s
   where i.studio_id = p_studio and i.deleted_at is null and i.subtotal_minor <> s.sum_;
  return query
  select 'invoice_total', 'error', 'invoice', i.id,
         i.number || ': total ' || app.gbp(i.total_minor) || ', should be ' || app.gbp(greatest(i.subtotal_minor - i.discount_minor, 0))
    from invoice i where i.studio_id = p_studio and i.deleted_at is null
     and i.total_minor <> greatest(i.subtotal_minor - i.discount_minor, 0);
  return query
  select 'invoice_paid', 'error', 'invoice', i.id,
         i.number || ': paid ' || app.gbp(i.paid_minor) || ', payments add up to ' || app.gbp(s.sum_)
    from invoice i cross join lateral (select coalesce(sum(p.amount_minor - p.refunded_minor), 0)::bigint sum_ from payment p
                                        where p.invoice_id = i.id and p.deleted_at is null and p.succeeded_at is not null) s
   where i.studio_id = p_studio and i.deleted_at is null and i.paid_minor <> s.sum_;
  return query
  select 'family_balance', 'error', 'family', f.id,
         f.name || ': balance ' || app.gbp(f.balance_minor) || ', invoices and payments say ' || app.gbp(b.should)
    from family f cross join lateral (
      select coalesce((select sum(i.total_minor - i.paid_minor) from invoice i where i.family_id = f.id and i.deleted_at is null
                          and i.status in ('issued', 'part_paid', 'refunded')), 0)::bigint - app.family_available_credit(f.id) as should) b
   where f.studio_id = p_studio and f.balance_minor <> b.should;
  return query
  select 'credit_overallocated', 'error', 'family', f.id,
         f.name || ': ' || app.gbp(-app.family_available_credit(f.id)) || ' more credit applied to invoices than the family holds'
    from family f where f.studio_id = p_studio and f.deleted_at is null and app.family_available_credit(f.id) < 0;
  return query
  select 'refunds_exceed_payment', 'error', 'payment', p.id,
         'Refunds of ' || app.gbp(s.sum_) || ' recorded against a payment refunded ' || app.gbp(p.refunded_minor)
    from payment p cross join lateral (select coalesce(sum(r.amount_minor), 0)::bigint sum_ from refund r
                                        where r.payment_id = p.id and r.status = 'succeeded') s
   where p.studio_id = p_studio and p.deleted_at is null and s.sum_ > p.refunded_minor;

  -- Rows that point at nothing, or at another school's row. Every foreign
  -- key out of the school's tables, found from the catalogue.
  for k in
    select st.table_name as child, a.attname::text as col, pc.relname::text as parent, pa.attname::text as pcol,
           st.filter_column, st.parent_table, st.parent_column,
           exists (select 1 from pg_attribute x where x.attrelid = pc.oid and x.attname = 'studio_id' and not x.attisdropped)
             and st.filter_column = 'studio_id' and pc.relname <> 'studio' as both_scoped
      from app.school_tables() st
      join pg_constraint c on c.conrelid = format('public.%I', st.table_name)::regclass and c.contype = 'f' and cardinality(c.conkey) = 1
      join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
      join pg_class pc on pc.oid = c.confrelid
      join pg_attribute pa on pa.attrelid = c.confrelid and pa.attnum = c.confkey[1]
  loop
    has_id := exists (select 1 from pg_attribute x where x.attrelid = format('public.%I', k.child)::regclass
                        and x.attname = 'id' and x.atttypid = 'uuid'::regtype and not x.attisdropped);
    execute format('select count(*), %s from %I x where %s and x.%I is not null and not exists (select 1 from %I p where p.%I = x.%I)',
                   case when has_id then 'min(x.id::text)::uuid' else 'null::uuid' end,
                   k.child, app.school_filter(k.filter_column, k.parent_table, k.parent_column), k.col, k.parent, k.pcol, k.col)
      using p_studio into n, ex;
    if n > 0 then
      return query select 'missing_parent'::text, 'error'::text, k.child, ex,
                          format('%s %s row(s) point at a %s that does not exist (%s)', n, k.child, k.parent, k.col);
    end if;
    if k.both_scoped then
      execute format('select count(*), %s from %I x join %I p on p.%I = x.%I where x.studio_id = $1 and p.studio_id is distinct from x.studio_id',
                     case when has_id then 'min(x.id::text)::uuid' else 'null::uuid' end, k.child, k.parent, k.pcol, k.col)
        using p_studio into n, ex;
      if n > 0 then
        return query select 'other_school'::text, 'error'::text, k.child, ex,
                            format('%s %s row(s) point at another school''s %s (%s)', n, k.child, k.parent, k.col);
      end if;
    end if;
  end loop;

  -- Live rows under deleted ones.
  return query
  select 'live_under_deleted', 'warning', 'enrolment', e.id, 'An active place for a deleted child or class'
    from enrolment e left join student s on s.id = e.student_id left join class c on c.id = e.class_id
   where e.studio_id = p_studio and e.deleted_at is null and e.status = 'active'
     and (s.deleted_at is not null or c.deleted_at is not null);
  return query
  select 'live_under_deleted', 'warning', 'student', s.id, s.first_name || ' ' || s.last_name || ' belongs to a deleted family'
    from student s join family f on f.id = s.family_id
   where s.studio_id = p_studio and s.deleted_at is null and f.deleted_at is not null;
  return query
  select 'live_under_deleted', 'warning', 'invoice', i.id, i.number || ' is owed by a deleted family'
    from invoice i join family f on f.id = i.family_id
   where i.studio_id = p_studio and i.deleted_at is null and f.deleted_at is not null
     and i.status in ('issued', 'part_paid', 'refunded') and i.total_minor > i.paid_minor;

  -- More children than places.
  return query
  select 'over_capacity', 'warning', 'class', c.id,
         c.name || ': ' || count(*) || ' active places for ' || c.capacity
    from class c join enrolment e on e.class_id = c.id and e.status = 'active' and e.deleted_at is null
   where c.studio_id = p_studio and c.deleted_at is null and c.capacity is not null
   group by c.id, c.name, c.capacity having count(*) > c.capacity;
end $$;

revoke all on function app.school_tables(), app.school_filter(text, text, text), app.school_checksums(uuid),
  app.school_export(uuid), app.school_wipe(uuid, text), app.school_restore(jsonb), app.integrity_check(uuid) from public;
grant execute on function app.school_export(uuid), app.integrity_check(uuid) to authenticated, service_role;
grant execute on function app.school_wipe(uuid, text), app.school_restore(jsonb), app.school_checksums(uuid),
  app.school_tables(), app.school_filter(text, text, text) to service_role;
grant execute on function app.is_service_role() to authenticated, service_role;
