-- Swayvo database, part 6 of 7: 0075_backup_integrity.sql – 0096_stripe_connect.sql
-- Run the parts in order. Each runs as one transaction: if anything fails, nothing in this part is kept.

begin;

-- ── 0075_backup_integrity.sql ─────────────────────────────────────────────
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

-- ── 0076_comms_priority.sql ───────────────────────────────────────────────
-- ============================================================================
-- 0076 · How urgent a notice is, and what may leave the app (SW-004, SW-017)
-- ----------------------------------------------------------------------------
-- What already existed: notifications (0017), per-category preferences with
-- class changes and safety locked on (0028), email copies and quiet hours
-- (0034), phone notifications (0035) and the daily digest (0041). "Urgent"
-- was guessed from a title starting "Cancelled" or "Urgent".
--
-- This makes priority a fact on every notification:
--
--   urgent   a class cancelled or moved today or tomorrow, a safeguarding
--            notice, or a message the office marks urgent. Goes straight
--            away on every channel the person allows, through quiet hours
--            and past the daily digest. Texts too, for people who asked.
--   normal   follows the person's preferences, quiet hours and digest.
--   low      "for the summary": in the app, and in the next daily summary
--            email, never an email or phone alert of its own.
--
-- The office chooses the priority of a message or notice; everything else
-- takes a priority from its kind. Families' preferences are respected,
-- except that class changes and safety cannot be switched off (0028).
--
-- Sensitive notices (medical, safeguarding, consent, contact details,
-- absences, money, or a message the office marks private) never carry their
-- detail outside the app: the email, text or phone alert says only that
-- there is something new, and links to it.
--
-- Class notices and studio-wide news sent straight away now reach families'
-- notifications as well (before, only scheduled ones did, on release).
-- ============================================================================

-- ── Where links in emails and texts point ──────────────────────────────────
-- A table, not a session setting: anyone can set a session setting, and a
-- link in someone else's email must not be steerable by the sender.
create table app.setting (key text primary key, value text not null);
revoke all on app.setting from public;
insert into app.setting values ('public_url', 'https://swayvo.app');

create or replace function app.app_url() returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select rtrim(coalesce((select value from app.setting where key = 'public_url'), 'https://swayvo.app'), '/')
$$;

-- ── Priority and sensitivity, by kind ──────────────────────────────────────
create or replace function app.kind_priority(p_kind text) returns text
  language sql immutable as $$
  select case
    when p_kind in ('safeguarding') then 'urgent'
    when p_kind in ('milestone', 'payment_received', 'new_enrolment', 'retention_applied') then 'low'
    else 'normal' end
$$;

create or replace function app.kind_sensitive(p_kind text) returns boolean
  language sql immutable as $$
  select p_kind in ('medical_updated', 'safeguarding', 'consent', 'consent_request', 'contact_updated',
                    'absence_reported', 'payment_failed', 'invoice_issued', 'payment_received',
                    'exam_fee_unpaid', 'request')
$$;

alter table communication add column priority text not null default 'normal'
  check (priority in ('urgent', 'normal', 'low'));
alter table communication add column sensitive boolean not null default false;
-- A notice about one class session (cancelled, moved, covered).
alter table communication add column session_id uuid references class_session(id) on delete set null;

alter table notification add column priority text check (priority in ('urgent', 'normal', 'low'));
alter table notification add column sensitive boolean;
alter table notification add column communication_id uuid references communication(id) on delete set null;
update notification set priority = app.kind_priority(kind), sensitive = app.kind_sensitive(kind);
alter table notification alter column priority set not null;
alter table notification alter column sensitive set not null;
create index notification_comm on notification (communication_id) where communication_id is not null;

-- Rows written directly (a few older paths insert notifications themselves)
-- take their kind's priority and sensitivity. A kind that is sensitive is
-- always treated as sensitive.
create or replace function app.notification_defaults() returns trigger
  language plpgsql as $$
begin
  new.priority := coalesce(new.priority, app.kind_priority(new.kind));
  new.sensitive := coalesce(new.sensitive, false) or app.kind_sensitive(new.kind);
  return new;
end $$;
create trigger notification_defaults before insert on notification
  for each row execute function app.notification_defaults();

-- Only the office sets a message's priority or marks it private. Anyone else
-- (a family, a teacher's class notice) sends at normal priority.
create or replace function app.communication_priority_guard() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if auth.uid() is not null and current_setting('role', true) is distinct from 'service_role'
     and not app.is_admin(new.studio_id) then
    new.priority := 'normal';
    new.sensitive := false;
  end if;
  return new;
end $$;
create trigger communication_priority_guard before insert on communication
  for each row execute function app.communication_priority_guard();

-- ── Texts for urgent notices, for those who ask ────────────────────────────
alter table user_account add column sms_urgent boolean not null default false;

create or replace function app.set_sms_urgent(p_on boolean) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if auth.uid() is null then raise exception 'FORBIDDEN: sign in first' using errcode = 'insufficient_privilege'; end if;
  update user_account set sms_urgent = coalesce(p_on, false), updated_at = now() where id = auth.uid();
end $$;

-- Where to reach someone, for one school. The school's own contact record
-- (a guardian's or staff member's details) comes first, so the office can
-- correct an address that bounced without touching the person's sign-in.
create or replace function app.delivery_email(p_user uuid, p_studio uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(
    (select btrim(g.email) from guardian g where g.user_id = p_user and g.studio_id = p_studio and g.deleted_at is null
        and btrim(coalesce(g.email, '')) ~ '^[^@\s]+@[^@\s]+$' order by g.is_primary desc, g.created_at limit 1),
    (select btrim(s.email) from staff_member s where s.user_id = p_user and s.studio_id = p_studio and s.deleted_at is null
        and btrim(coalesce(s.email, '')) ~ '^[^@\s]+@[^@\s]+$' limit 1),
    (select u.email from user_account u where u.id = p_user and u.deleted_at is null and coalesce(u.email, '') ~ '@'))
$$;

create or replace function app.delivery_phone(p_user uuid, p_studio uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(
    (select btrim(g.phone) from guardian g where g.user_id = p_user and g.studio_id = p_studio and g.deleted_at is null
        and btrim(coalesce(g.phone, '')) ~ '^\+?[0-9][0-9 ()-]{6,}$' order by g.is_primary desc, g.created_at limit 1),
    (select btrim(s.phone) from staff_member s where s.user_id = p_user and s.studio_id = p_studio and s.deleted_at is null
        and btrim(coalesce(s.phone, '')) ~ '^\+?[0-9][0-9 ()-]{6,}$' limit 1),
    (select btrim(u.phone) from user_account u where u.id = p_user and u.deleted_at is null
        and btrim(coalesce(u.phone, '')) ~ '^\+?[0-9][0-9 ()-]{6,}$'))
$$;

-- What an email, text or phone alert says. A sensitive notice says only
-- that there is something new, and where to read it.
create or replace function app.delivery_text(p_note notification, p_channel text, out subject text, out body text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare school text; link text;
begin
  select name into school from studio where id = p_note.studio_id;
  school := coalesce(school, 'your dance school');
  link := app.app_url() || coalesce(nullif(p_note.href, ''), '/');
  if p_note.sensitive then
    subject := 'New from ' || school;
    body := 'You have a new message from ' || school || ' — open Swayvo to read it.';
    if p_channel in ('email', 'sms') then body := body || E'\n' || link; end if;
    return;
  end if;
  subject := case when p_note.priority = 'urgent' and p_note.title !~* '^(urgent|cancelled|moved)'
                  then 'Urgent: ' || p_note.title else p_note.title end;
  if p_channel = 'sms' then
    body := school || ': ' || left(subject, 110) || '. Details: ' || link;
    subject := null;
  elsif p_channel = 'email' then
    body := coalesce(nullif(p_note.body, '') || E'\n\n', '') || 'Open Swayvo to see more: ' || link;
  else
    body := coalesce(p_note.body, '');
  end if;
end $$;

-- ── Writing notifications, with priority ───────────────────────────────────
-- The full form. The short forms (app.notify_user, app.notify_family) used
-- everywhere else call it with the kind's own priority.
create or replace function app.notify_user_full(
  p_studio uuid, p_user uuid, p_kind text, p_title text, p_body text, p_href text,
  p_priority text, p_comm uuid, p_sensitive boolean)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare pr text := coalesce(p_priority, app.kind_priority(p_kind));
begin
  if p_user is null or p_user is not distinct from auth.uid() then return; end if;
  if auth.uid() is null and current_setting('app.quiet', true) = 'on' then return; end if;
  -- Urgent notices always land in the app, whatever the category setting.
  if pr <> 'urgent' and not app.wants(p_user, p_kind, 'in_app') then return; end if;
  insert into notification (studio_id, user_id, kind, title, body, href, priority, communication_id, sensitive)
  values (p_studio, p_user, p_kind, p_title, p_body, p_href, pr, p_comm, coalesce(p_sensitive, false));
end $$;

create or replace function app.notify_user(
  p_studio uuid, p_user uuid, p_kind text, p_title text, p_body text, p_href text)
  returns void
  language sql security definer set search_path = public, app, pg_temp as $$
  select app.notify_user_full(p_studio, p_user, p_kind, p_title, p_body, p_href, null, null, null)
$$;

-- Office restrictions on a guardian (0046, UR-17) still apply: a guardian
-- the office may not contact is not told, however urgent.
create or replace function app.notify_family_full(
  p_family uuid, p_kind text, p_title text, p_body text, p_href text,
  p_priority text, p_comm uuid, p_sensitive boolean)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g record;
begin
  for g in select gd.studio_id, gd.user_id from guardian gd left join guardian_access a on a.guardian_id = gd.id
            where gd.family_id = p_family and gd.user_id is not null and gd.deleted_at is null
              and a.may_contact is not false
  loop
    perform app.notify_user_full(g.studio_id, g.user_id, p_kind, p_title, p_body, p_href, p_priority, p_comm, p_sensitive);
  end loop;
end $$;

create or replace function app.notify_family(
  p_family uuid, p_kind text, p_title text, p_body text, p_href text)
  returns void
  language sql security definer set search_path = public, app, pg_temp as $$
  select app.notify_family_full(p_family, p_kind, p_title, p_body, p_href, null, null, null)
$$;

-- Who a class notice or studio news reaches: parents and carers of children
-- in the class (or every non-prospect family), less any the office may not
-- contact.
create or replace function app.broadcast_user_ids(p_studio uuid, p_kind comm_kind, p_class uuid) returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select distinct g.user_id
    from guardian g
    join family f on f.id = g.family_id and f.deleted_at is null and not f.is_prospect
    left join guardian_access a on a.guardian_id = g.id
   where g.studio_id = p_studio and g.user_id is not null and g.deleted_at is null and a.may_contact is not false
     and (p_kind = 'studio_announcement'
          or (p_kind = 'class_broadcast' and exists (
                select 1 from enrolment e join student s on s.id = e.student_id
                 where e.class_id = p_class and s.family_id = g.family_id and e.status = 'active' and e.deleted_at is null)))
$$;

-- ── Messages and notices ───────────────────────────────────────────────────
create or replace function app.on_communication_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare fam text; u uuid;
begin
  if new.request_id is not null or new.sent_at > now() + interval '1 minute' then return null; end if;
  if new.inbound and new.family_id is not null then
    select name into fam from family where id = new.family_id;
    perform app.notify_admins(new.studio_id, 'message', 'Message from the ' || fam,
      coalesce(new.subject, left(new.body, 120)), '/inbox?family=' || new.family_id);
  elsif not new.inbound and new.kind = 'direct' and new.private_to is not null then
    if not exists (select 1 from guardian g left join guardian_access a on a.guardian_id = g.id
                    where g.family_id = new.family_id and g.user_id = new.private_to and g.deleted_at is null
                      and a.may_contact is false) then
      perform app.notify_user_full(new.studio_id, new.private_to, 'message',
        coalesce(new.subject, 'New message from the studio'), left(new.body, 120), '/family/messages',
        new.priority, new.id, new.sensitive);
    end if;
  elsif not new.inbound and new.kind = 'direct' then
    perform app.notify_family_full(new.family_id, 'message',
      coalesce(new.subject, 'New message from the studio'), left(new.body, 120), '/family/messages',
      new.priority, new.id, new.sensitive);
  elsif not new.inbound and new.kind in ('class_broadcast', 'studio_announcement') and new.session_id is null then
    -- A notice about one session tells its own people (app.announce_session).
    for u in select app.broadcast_user_ids(new.studio_id, new.kind, new.class_id) loop
      perform app.notify_user_full(new.studio_id, u, 'message',
        coalesce(new.subject, case when new.kind = 'class_broadcast' then 'A notice from your class' else 'News from the studio' end),
        left(new.body, 120), '/family/messages', new.priority, new.id, new.sensitive);
    end loop;
  end if;
  return null;
end $$;

-- Scheduled messages, as 0028, carrying their priority.
create or replace function app.release_scheduled(p_studio uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare c communication; n int := 0; u uuid;
begin
  if not app.is_staff(p_studio) and auth.uid() is not null then return 0; end if;
  for c in select * from communication x where x.studio_id = p_studio and x.deleted_at is null
             and x.sent_at <= now() and x.sent_at > x.created_at + interval '1 minute'
             and not exists (select 1 from scheduled_release r where r.communication_id = x.id) loop
    insert into scheduled_release (communication_id) values (c.id);
    if c.kind = 'direct' and not c.inbound then
      perform app.notify_family_full(c.family_id, 'message', coalesce(c.subject, 'New message from the studio'),
        left(c.body, 120), '/family/messages', c.priority, c.id, c.sensitive);
    elsif c.kind in ('class_broadcast', 'studio_announcement') then
      for u in select app.broadcast_user_ids(c.studio_id, c.kind, c.class_id) loop
        perform app.notify_user_full(c.studio_id, u, 'message',
          coalesce(c.subject, case when c.kind = 'class_broadcast' then 'A notice from your class' else 'News from the studio' end),
          left(c.body, 120), '/family/messages', c.priority, c.id, c.sensitive);
      end loop;
    end if;
    n := n + 1;
  end loop;
  return n;
end $$;

-- A class cancelled or moved today or tomorrow is urgent. Later changes,
-- and cover, are normal: they still cannot be switched off (0028).
create or replace function app.session_change_priority(p_session uuid, p_subject text) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select case when p_subject ~* '^urgent' then 'urgent'
              when p_subject ~* '^(cancelled|moved)' and exists (
                select 1 from class_session cs join studio st on st.id = cs.studio_id
                 cross join lateral (select (now() at time zone coalesce(st.timezone, 'Europe/London'))::date as today) d
                 where cs.id = p_session
                   and ((cs.starts_at at time zone coalesce(st.timezone, 'Europe/London'))::date between d.today and d.today + 1
                        or (cs.original_starts_at at time zone coalesce(st.timezone, 'Europe/London'))::date between d.today and d.today + 1))
              then 'urgent' else 'normal' end
$$;

-- As 0048, with the session and priority recorded, and links to the class.
create or replace function app.announce_session(p_session uuid, p_subject text, p_body text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; fam uuid; u uuid; pr text; mid uuid;
begin
  select s.*, c.name, c.teacher_id as class_teacher into cs
    from class_session s join class c on c.id = s.class_id where s.id = p_session;
  pr := app.session_change_priority(p_session, p_subject);
  insert into communication (studio_id, kind, channel, class_id, subject, body, session_id, priority)
  values (cs.studio_id, 'class_broadcast', 'in_app', cs.class_id, p_subject, p_body, p_session, pr)
  returning id into mid;
  for fam in
    select distinct st.family_id from enrolment e join student st on st.id = e.student_id
     where e.class_id = cs.class_id and e.status = 'active' and e.deleted_at is null
    union
    select distinct st.family_id from trial t join student st on st.id = t.student_id
     where t.session_id = cs.id and t.status = 'booked' and t.deleted_at is null
    union
    select distinct st.family_id from drop_in_booking d join student st on st.id = d.student_id
     where d.session_id = cs.id and d.status = 'booked'
  loop
    perform app.notify_family_full(fam, 'schedule_change', p_subject, left(p_body, 140), '/family/schedule', pr, mid, false);
  end loop;
  for u in
    select distinct st.user_id from student st
     where st.user_id is not null and st.login_enabled and st.deleted_at is null
       and (st.id in (select e.student_id from enrolment e where e.class_id = cs.class_id and e.status = 'active' and e.deleted_at is null)
            or st.id in (select d.student_id from drop_in_booking d where d.session_id = cs.id and d.status = 'booked'))
  loop
    perform app.notify_user_full(cs.studio_id, u, 'schedule_change', p_subject, left(p_body, 140), '/learn/timetable', pr, mid, false);
  end loop;
  for u in
    select distinct sm.user_id from staff_member sm
     where sm.id in (cs.class_teacher, cs.teacher_id) and sm.user_id is not null
  loop
    perform app.notify_user_full(cs.studio_id, u, 'schedule_change', p_subject, left(p_body, 140),
      '/teach/register/?session=' || p_session, pr, mid, false);
  end loop;
end $$;
revoke execute on function app.announce_session(uuid, text, text) from public, authenticated, anon;

-- ── Email, phone and text copies ───────────────────────────────────────────
-- app.quiet (a bulk import) is honoured only without a signed-in user, as in
-- app.notify_user: a user must not be able to silence what they send.
create or replace function app.on_notification_email() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare u user_account; addr text; t record; urgent boolean := new.priority = 'urgent';
begin
  if auth.uid() is null and current_setting('app.quiet', true) = 'on' then return null; end if;
  if new.priority = 'low' then return null; end if;                 -- for the summary only
  select * into u from user_account where id = new.user_id and deleted_at is null;
  if u.id is null then return null; end if;
  addr := app.delivery_email(u.id, new.studio_id);
  if addr is null then return null; end if;
  if not app.wants(new.user_id, new.kind, 'email') then return null; end if;
  if u.email_digest and not urgent then return null; end if;      -- waits for the day's digest
  select * into t from app.delivery_text(new, 'email');
  insert into outbound_message (studio_id, channel, to_name, to_address, subject, body, user_id, notification_id, not_before)
  values (new.studio_id, 'email', u.full_name, addr, t.subject, t.body, u.id, new.id,
          case when urgent then now() else app.after_quiet(u.id, new.studio_id) end);
  return null;
end $$;

-- Phone alerts follow the in-app preference (0035).
create or replace function app.on_notification_push() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p push_subscription; at timestamptz; t record;
begin
  if auth.uid() is null and current_setting('app.quiet', true) = 'on' then return null; end if;
  if new.priority = 'low' then return null; end if;
  if not app.wants(new.user_id, new.kind, 'in_app') then return null; end if;
  at := case when new.priority = 'urgent' then now() else app.after_quiet(new.user_id, new.studio_id) end;
  select * into t from app.delivery_text(new, 'push');
  for p in select * from push_subscription where user_id = new.user_id loop
    insert into outbound_message (studio_id, channel, to_address, subject, body, user_id, notification_id, not_before)
    values (new.studio_id, 'push', p.endpoint, t.subject,
            json_build_object('title', t.subject, 'body', t.body, 'href', coalesce(new.href, ''), 'tag', new.kind)::text,
            new.user_id, new.id, at);
  end loop;
  return null;
end $$;

-- Texts: urgent notices only, to people who asked for them.
create or replace function app.on_notification_sms() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare u user_account; ph text; t record;
begin
  if new.priority <> 'urgent' then return null; end if;
  if auth.uid() is null and current_setting('app.quiet', true) = 'on' then return null; end if;
  select * into u from user_account where id = new.user_id and deleted_at is null;
  if u.id is null or not u.sms_urgent then return null; end if;
  ph := app.delivery_phone(u.id, new.studio_id);
  if ph is null then return null; end if;
  select * into t from app.delivery_text(new, 'sms');
  insert into outbound_message (studio_id, channel, to_name, to_address, subject, body, user_id, notification_id, not_before)
  values (new.studio_id, 'sms', u.full_name, ph, null, t.body, u.id, new.id, now());
  return null;
end $$;
create trigger notification_sms after insert on notification for each row execute function app.on_notification_sms();

-- ── The daily summary ──────────────────────────────────────────────────────
-- As 0041, and now also the home of low-priority news: someone who has not
-- chosen one email a day still gets a summary, once a day, of the
-- low-priority things they have not seen. Urgent notices went at once, so
-- they are not repeated. Sensitive ones are listed without their detail.
create or replace function app.send_digests() returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r record; n int := 0;
begin
  for r in
    select u.id, u.full_name, u.email_digest, app.delivery_email(u.id, x.studio_id) addr, x.studio_id, st.name school,
           string_agg('• ' || case when x.sensitive then 'A private update — open Swayvo to read it'
                                   else x.title || coalesce(' — ' || left(x.body, 120), '') end,
                      E'\n' order by x.created_at) lines, count(*) k
      from user_account u
      join notification x on x.user_id = u.id and x.deleted_at is null and x.read_at is null
                          and x.created_at > coalesce(u.last_digest_at, now() - interval '1 day')
                          and x.priority <> 'urgent'
                          and (u.email_digest or x.priority = 'low')
      join studio st on st.id = x.studio_id
     where u.deleted_at is null
       and (now() at time zone coalesce(st.timezone, 'Europe/London'))::time >= time '17:00'
       and coalesce((u.last_digest_at at time zone coalesce(st.timezone, 'Europe/London'))::date, date '2000-01-01')
           < (now() at time zone coalesce(st.timezone, 'Europe/London'))::date
       and app.wants(u.id, x.kind, 'email')
     group by u.id, u.full_name, u.email_digest, x.studio_id, st.name
  loop
    continue when r.addr is null;
    insert into outbound_message (studio_id, channel, to_name, to_address, subject, body, user_id, not_before)
    values (r.studio_id, 'email', r.full_name, r.addr, r.school || ': ' || r.k || ' update' || case when r.k = 1 then '' else 's' end || ' today',
            'Here is what is new today:' || E'\n\n' || r.lines || E'\n\nOpen Swayvo to see more: ' || app.app_url() || '/'
              || case when r.email_digest then E'\nYou chose one email a day; change this in your notification settings.'
                      else E'\nThese are updates the school saves for one summary rather than an email each.' end,
            r.id, app.after_quiet(r.id, r.studio_id));
    update user_account set last_digest_at = now() where id = r.id;
    n := n + 1;
  end loop;
  return n;
end $$;

revoke all on function app.notify_user_full(uuid, uuid, text, text, text, text, text, uuid, boolean),
  app.notify_user(uuid, uuid, text, text, text, text),
  app.notify_family_full(uuid, text, text, text, text, text, uuid, boolean),
  app.notify_family(uuid, text, text, text, text),
  app.broadcast_user_ids(uuid, comm_kind, uuid), app.delivery_email(uuid, uuid), app.delivery_phone(uuid, uuid),
  app.delivery_text(notification, text), app.session_change_priority(uuid, text), app.send_digests(),
  app.app_url() from public, authenticated, anon;
revoke all on function app.set_sms_urgent(boolean) from public;
grant execute on function app.set_sms_urgent(boolean), app.kind_priority(text), app.kind_sensitive(text) to authenticated;
grant execute on function app.send_digests() to service_role;

-- ── 0077_delivery_status.sql ──────────────────────────────────────────────
-- ============================================================================
-- 0077 · Did it arrive? Delivery status, receipts and problems (SW-004, SW-017)
-- ----------------------------------------------------------------------------
-- The outbox (0018, 0034, 0035) already queued, retried and recorded 'sent'
-- or 'failed'. What was missing:
--   · what happened after the provider took it: delivered, or bounced
--   · which message or notice each email, text and phone alert belongs to
--   · a list of problems for the office, with a reason and a way to fix it:
--     correct the address and resend, resend as it is, or record that the
--     family was phoned instead
--   · one function a provider's delivery webhook calls (stubbed in this
--     build; the function is real and idempotent, so a repeated webhook
--     changes nothing)
-- Also: links in notifications that pointed at a whole screen now open the
-- record they are about.
-- ============================================================================

alter table outbound_message drop constraint if exists outbound_message_status_check;
alter table outbound_message add constraint outbound_message_status_check
  check (status in ('queued', 'sent', 'delivered', 'failed', 'bounced', 'cancelled'));
alter table outbound_message add column communication_id uuid references communication(id) on delete set null;
alter table outbound_message add column delivered_at timestamptz;
alter table outbound_message add column failed_at timestamptz;
alter table outbound_message add column resolved_at timestamptz;
alter table outbound_message add column resolved_by uuid references user_account(id) on delete set null;
alter table outbound_message add column resolution text check (resolution in ('resent', 'corrected', 'phoned', 'dismissed'));
alter table outbound_message add column resolution_note text;
alter table outbound_message add column retry_of uuid references outbound_message(id) on delete set null;
create index outbound_comm on outbound_message (communication_id) where communication_id is not null;
create index outbound_ref on outbound_message (provider_ref) where provider_ref is not null;
create index outbound_problems on outbound_message (studio_id, created_at desc)
  where status in ('failed', 'bounced') and resolved_at is null;

-- Each copy knows the message it came from, through its notification.
create or replace function app.outbound_link() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.communication_id is null and new.notification_id is not null then
    select communication_id into new.communication_id from notification where id = new.notification_id;
  end if;
  return new;
end $$;
create trigger outbound_link before insert on outbound_message for each row execute function app.outbound_link();

-- As 0034, recording when it failed.
create or replace function app.outbound_result(p_id uuid, p_ok boolean, p_ref text default null, p_error text default null) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare m outbound_message;
begin
  select * into m from outbound_message where id = p_id;
  if p_ok then
    update outbound_message set status = 'sent', sent_at = now(), provider_ref = p_ref, error = null, claimed_until = null where id = p_id;
  elsif m.attempts >= 5 then
    update outbound_message set status = 'failed', failed_at = now(), error = p_error, claimed_until = null where id = p_id;
  else
    update outbound_message set error = p_error, claimed_until = null,
           not_before = now() + make_interval(mins => m.attempts * m.attempts) where id = p_id;
  end if;
end $$;

-- A permanent refusal (an address that does not exist) is a bounce, and is
-- not retried.
create or replace function app.outbound_result(p_id uuid, p_ok boolean, p_ref text, p_error text, p_permanent boolean) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if p_ok or not coalesce(p_permanent, false) then
    perform app.outbound_result(p_id, p_ok, p_ref, p_error);
  else
    update outbound_message set status = 'bounced', failed_at = now(), error = p_error, claimed_until = null where id = p_id;
  end if;
end $$;

-- ── Delivery receipts from a provider ──────────────────────────────────────
-- Postmark, Resend and Twilio each call a webhook when a message is
-- delivered or bounces. The webhook (not built: providers are off) verifies
-- the provider's signature and calls app.delivery_receipt. Each receipt is
-- kept once; a repeat is ignored, so retries by the provider are harmless.
create table delivery_receipt (
  id           uuid primary key default gen_random_uuid(),
  provider_ref text not null,
  event        text not null check (event in ('delivered', 'bounced', 'failed', 'complained')),
  reason       text,
  outbound_id  uuid references outbound_message(id) on delete cascade,
  received_at  timestamptz not null default now(),
  unique (provider_ref, event)
);
alter table delivery_receipt enable row level security;
alter table delivery_receipt force row level security;
grant all on delivery_receipt to service_role;

create or replace function app.delivery_receipt(p_provider_ref text, p_event text, p_reason text default null) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare m outbound_message;
begin
  if p_event not in ('delivered', 'bounced', 'failed', 'complained') then
    raise exception 'INVALID: unknown delivery event %', p_event using errcode = 'check_violation';
  end if;
  select * into m from outbound_message where provider_ref = p_provider_ref order by created_at desc limit 1;
  if m.id is null then return null; end if;
  insert into delivery_receipt (provider_ref, event, reason, outbound_id)
  values (p_provider_ref, p_event, left(p_reason, 300), m.id)
  on conflict (provider_ref, event) do nothing;
  if not found then return m.status; end if;           -- seen before: nothing changes
  if p_event = 'delivered' and m.status = 'sent' then
    update outbound_message set status = 'delivered', delivered_at = now() where id = m.id returning * into m;
  elsif p_event <> 'delivered' and m.status in ('sent', 'delivered') then
    update outbound_message set status = case when p_event = 'failed' then 'failed' else 'bounced' end,
           failed_at = now(), error = coalesce(left(p_reason, 300), p_event) where id = m.id returning * into m;
  end if;
  return m.status;
end $$;

-- ── What the office sees ───────────────────────────────────────────────────
create or replace function app.delivery_reason(p_channel text, p_status text, p_error text) returns text
  language sql immutable as $$
  select case
    when p_status = 'bounced' and p_channel = 'email' then 'The email bounced: the address may be wrong'
    when p_status = 'bounced' and p_channel = 'sms' then 'The text was refused: the number may be wrong'
    when p_status = 'bounced' then 'The phone no longer accepts alerts'
    when p_status = 'failed' then 'Not delivered after five tries'
    else null end
  || coalesce(' (' || nullif(left(btrim(p_error), 140), '') || ')', '')
$$;

-- Each copy of one message or notice: who, how, and what happened. In-app
-- copies are listed too, as delivered (or read).
create or replace function app.message_delivery(p_comm uuid)
  returns table (id uuid, recipient text, family_name text, channel text, address text, status text,
                 reason text, at timestamptz, resolved boolean)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare c communication;
begin
  select * into c from communication where communication.id = p_comm and deleted_at is null;
  if c.id is null or not coalesce(app.is_admin(c.studio_id) or c.sent_by = auth.uid(), false) then
    raise exception 'FORBIDDEN: only the sender or the office can see how this was delivered' using errcode = 'insufficient_privilege';
  end if;
  return query
  select o.id, coalesce(o.to_name, u.full_name), f.name, o.channel::text, o.to_address, o.status,
         app.delivery_reason(o.channel::text, o.status, o.error),
         coalesce(o.failed_at, o.delivered_at, o.sent_at, o.created_at), o.resolved_at is not null
    from outbound_message o
    left join user_account u on u.id = o.user_id
    left join lateral (select fa.name from guardian g join family fa on fa.id = g.family_id
                        where g.user_id = o.user_id and g.studio_id = o.studio_id and g.deleted_at is null limit 1) f on true
   where o.communication_id = c.id and o.studio_id = c.studio_id
  union all
  select n.id, u.full_name, f.name, 'in_app', null::text, case when n.read_at is not null then 'read' else 'delivered' end,
         null::text, coalesce(n.read_at, n.created_at), false
    from notification n
    join user_account u on u.id = n.user_id
    left join lateral (select fa.name from guardian g join family fa on fa.id = g.family_id
                        where g.user_id = n.user_id and g.studio_id = n.studio_id and g.deleted_at is null limit 1) f on true
   where n.communication_id = c.id and n.studio_id = c.studio_id
   order by 3 nulls last, 2, 4;
end $$;

-- A per-message summary for lists: how many copies went out and how many
-- need the office.
create or replace function app.message_delivery_summary(p_ids uuid[])
  returns table (communication_id uuid, sent int, delivered int, problems int, waiting int)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select o.communication_id,
         count(*) filter (where o.status in ('sent', 'delivered'))::int,
         count(*) filter (where o.status = 'delivered')::int,
         count(*) filter (where o.status in ('failed', 'bounced') and o.resolved_at is null and o.channel <> 'push')::int,
         count(*) filter (where o.status = 'queued')::int
    from outbound_message o
    join communication c on c.id = o.communication_id
   where o.communication_id = any(p_ids)
     and (c.studio_id in (select app.admin_studio_ids()) or c.sent_by = auth.uid())
   group by o.communication_id
$$;

-- Emails and texts that did not arrive, still to be dealt with. Phone alerts
-- to a device that has gone are not a problem to chase: the device is
-- forgotten (0035) and email still goes.
create or replace function app.delivery_problems(p_days int default 7)
  returns table (id uuid, channel text, status text, to_name text, to_address text, subject text, reason text,
                 failed_at timestamptz, communication_id uuid, family_id uuid, family_name text, phone text,
                 enquiry_id uuid, user_id uuid)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select o.id, o.channel::text, o.status, o.to_name, o.to_address, o.subject,
         app.delivery_reason(o.channel::text, o.status, o.error),
         coalesce(o.failed_at, o.created_at), o.communication_id, g.family_id, f.name,
         coalesce(case when o.user_id is not null then app.delivery_phone(o.user_id, o.studio_id) end,
                  g.phone, e.contact_phone),
         o.enquiry_id, o.user_id
    from outbound_message o
    left join lateral (select gd.family_id, gd.phone from guardian gd
                        where gd.studio_id = o.studio_id and gd.deleted_at is null
                          and (gd.user_id = o.user_id or (o.user_id is null and lower(gd.email) = lower(o.to_address)))
                        order by gd.is_primary desc limit 1) g on true
    left join family f on f.id = g.family_id
    left join enquiry e on e.id = o.enquiry_id
   where o.studio_id in (select app.admin_studio_ids())
     and o.status in ('failed', 'bounced') and o.resolved_at is null and o.channel <> 'push'
     and coalesce(o.failed_at, o.created_at) > now() - make_interval(days => greatest(coalesce(p_days, 7), 1))
   order by coalesce(o.failed_at, o.created_at) desc
$$;

-- Correct the address (optional) and send it again. A corrected address is
-- written to the school's own contact record for that person (guardian,
-- staff member or enquiry), never their sign-in.
create or replace function app.resend_delivery(p_id uuid, p_address text default null) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare m outbound_message; addr text; corrected boolean; nid uuid; n int := 0;
begin
  select * into m from outbound_message where id = p_id;
  if m.id is null or not app.is_admin(m.studio_id) then
    raise exception 'FORBIDDEN: only the office can resend' using errcode = 'insufficient_privilege';
  end if;
  if m.status not in ('failed', 'bounced') or m.resolved_at is not null then
    raise exception 'INVALID: only a message that did not arrive can be sent again' using errcode = 'check_violation';
  end if;
  if m.channel not in ('email', 'sms') then
    raise exception 'INVALID: phone alerts cannot be resent; the email copy still goes' using errcode = 'check_violation';
  end if;
  addr := coalesce(nullif(btrim(p_address), ''), m.to_address);
  if m.channel = 'email' and addr !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'INVALID: that does not look like an email address' using errcode = 'check_violation';
  end if;
  if m.channel = 'sms' and addr !~ '^\+?[0-9][0-9 ()-]{6,}$' then
    raise exception 'INVALID: that does not look like a phone number' using errcode = 'check_violation';
  end if;
  corrected := lower(addr) <> lower(m.to_address);
  if corrected then
    if m.user_id is not null then
      if m.channel = 'email' then
        update guardian set email = addr, updated_at = now() where user_id = m.user_id and studio_id = m.studio_id and deleted_at is null;
      else
        update guardian set phone = addr, updated_at = now() where user_id = m.user_id and studio_id = m.studio_id and deleted_at is null;
      end if;
      get diagnostics n = row_count;
      if n = 0 then
        if m.channel = 'email' then
          update staff_member set email = addr, updated_at = now() where user_id = m.user_id and studio_id = m.studio_id and deleted_at is null;
        else
          update staff_member set phone = addr, updated_at = now() where user_id = m.user_id and studio_id = m.studio_id and deleted_at is null;
        end if;
      end if;
    else
      if m.channel = 'email' then
        update guardian set email = addr, updated_at = now()
         where studio_id = m.studio_id and user_id is null and deleted_at is null and lower(email) = lower(m.to_address);
        update enquiry set contact_email = addr, updated_at = now() where id = m.enquiry_id and studio_id = m.studio_id;
      else
        update guardian set phone = addr, updated_at = now()
         where studio_id = m.studio_id and user_id is null and deleted_at is null and phone = m.to_address;
        update enquiry set contact_phone = addr, updated_at = now() where id = m.enquiry_id and studio_id = m.studio_id;
      end if;
    end if;
  end if;
  insert into outbound_message (studio_id, channel, to_name, to_address, subject, body, user_id, notification_id,
                                enquiry_id, communication_id, retry_of)
  values (m.studio_id, m.channel, m.to_name, addr, m.subject, m.body, m.user_id, m.notification_id,
          m.enquiry_id, m.communication_id, m.id)
  returning id into nid;
  update outbound_message set resolved_at = now(), resolved_by = auth.uid(),
         resolution = case when corrected then 'corrected' else 'resent' end where id = m.id;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (m.studio_id, auth.uid(), case when corrected then 'correct_resend' else 'resend' end, 'outbound_message', m.id,
          case when corrected then 'Resent to a corrected ' || case when m.channel = 'email' then 'email address' else 'phone number' end
               else 'Resent' end || coalesce(': ' || m.subject, ''));
  return nid;
end $$;

-- Dealt with another way: the office rang them, or it no longer matters.
create or replace function app.resolve_delivery(p_id uuid, p_how text, p_note text default null) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare m outbound_message;
begin
  select * into m from outbound_message where id = p_id;
  if m.id is null or not app.is_admin(m.studio_id) then
    raise exception 'FORBIDDEN: only the office can do this' using errcode = 'insufficient_privilege';
  end if;
  if p_how not in ('phoned', 'dismissed') then
    raise exception 'INVALID: say how it was dealt with' using errcode = 'check_violation';
  end if;
  if m.resolved_at is not null then return; end if;
  update outbound_message set resolved_at = now(), resolved_by = auth.uid(), resolution = p_how,
         resolution_note = nullif(left(btrim(p_note), 300), '') where id = m.id;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (m.studio_id, auth.uid(), p_how, 'outbound_message', m.id,
          case when p_how = 'phoned' then 'Contacted by phone instead' else 'Delivery problem dismissed' end || coalesce(': ' || m.subject, ''));
end $$;

-- ── Links that open the record (SW-017) ────────────────────────────────────
-- As 0017: an enquiry or trial opens that enquiry; a teacher's trial or new
-- student opens the class.
create or replace function app.on_enquiry_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  perform app.notify_admins(new.studio_id, 'new_enquiry',
    'New enquiry' || coalesce(' for ' || new.child_name, ''),
    'From ' || new.contact_name || coalesce(' · via ' || new.source, ''), '/enrolment?enquiry=' || new.id);
  return null;
end $$;

create or replace function app.on_trial_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cname text; child text; teacher uuid;
begin
  select c.name, sm.user_id into cname, teacher
    from class c left join staff_member sm on sm.id = c.teacher_id where c.id = new.class_id;
  select first_name into child from student where id = new.student_id;
  perform app.notify_admins(new.studio_id, 'new_trial', 'Trial booked: ' || cname,
    coalesce(child, 'A new child') || ' is coming to try a class.',
    '/enrolment' || coalesce('?enquiry=' || new.enquiry_id, ''));
  perform app.notify_user(new.studio_id, teacher, 'new_trial', 'Trial in ' || cname,
    coalesce(child, 'A new child') || ' is joining for a trial.',
    coalesce('/teach/register/?session=' || new.session_id, '/class?id=' || new.class_id));
  return null;
end $$;

-- As 0066.
create or replace function app.on_enrolment_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cname text; child text; teacher uuid;
begin
  if new.status <> 'active' or current_setting('app.bulk_enrol', true) = 'on' then return null; end if;
  select c.name, sm.user_id into cname, teacher
    from class c left join staff_member sm on sm.id = c.teacher_id where c.id = new.class_id;
  select first_name || ' ' || last_name into child from student where id = new.student_id;
  perform app.notify_admins(new.studio_id, 'new_enrolment', child || ' joined ' || cname,
    null, '/classes?id=' || new.class_id);
  perform app.notify_user(new.studio_id, teacher, 'new_enrolment', 'New in ' || cname,
    child || ' joins your class.', '/class?id=' || new.class_id);
  return null;
end $$;

revoke all on function app.outbound_result(uuid, boolean, text, text, boolean), app.delivery_receipt(text, text, text)
  from public, authenticated, anon;
grant execute on function app.outbound_result(uuid, boolean, text, text, boolean), app.delivery_receipt(text, text, text) to service_role;
revoke all on function app.message_delivery(uuid), app.message_delivery_summary(uuid[]), app.delivery_problems(int),
  app.resend_delivery(uuid, text), app.resolve_delivery(uuid, text, text) from public;
grant execute on function app.message_delivery(uuid), app.message_delivery_summary(uuid[]), app.delivery_problems(int),
  app.resend_delivery(uuid, text), app.resolve_delivery(uuid, text, text) to authenticated;

-- ============================================================================
-- School isolation fixes (SW-001, SW-002), found by tests/tenant-isolation.
-- ============================================================================

-- The schools a parent or a student with their own login belongs to.
create or replace function app.family_studio_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select g.studio_id from guardian g where g.user_id = auth.uid() and g.deleted_at is null and app.in_scope(g.studio_id)
  union
  select s.studio_id from student s where s.id = app.student_self_id()
$$;
grant execute on function app.family_studio_ids() to authenticated;

-- 1. A student with a login saw studio-wide news from every school.
drop policy comm_student_read on communication;
create policy comm_student_read on communication for select
  using (deleted_at is null and app.student_self_id() is not null
    and studio_id in (select app.family_studio_ids()) and (
    kind = 'studio_announcement'
    or (kind = 'class_broadcast' and class_id in (
          select e.class_id from enrolment e
           where e.student_id = app.student_self_id()
             and e.status = 'active' and e.deleted_at is null))));

-- 2. Any parent or student saw every school's published school-wide events.
drop policy event_family_read on studio_event;
create policy event_family_read on studio_event for select
  using (deleted_at is null and status = 'published' and (
    (student_id is null and studio_id in (select app.family_studio_ids()))
    or student_id = app.student_self_id()
    or student_id in (select app.guardian_student_ids())));

-- 3. Resources with no assignment, and those assigned to a whole school,
--    were offered for any student id — or none — so anyone, signed in or not,
--    could read every school's general resources. Now only for a student the
--    caller may see, and only that student's school.
create or replace function app.resource_ids_for_student(p_student uuid) returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with me as (
    select s.id, s.studio_id from student s
     where s.id = p_student and s.deleted_at is null
       and (s.id = app.student_self_id() or s.id in (select app.guardian_student_ids())
            or s.studio_id in (select app.staff_studio_ids()))
  )
  select x.id from (
    select r.id from resource r, me
     where r.studio_id = me.studio_id and r.deleted_at is null and not r.shows_children
       and not exists (select 1 from resource_assignment a
                        where a.resource_id = r.id and a.deleted_at is null)
    union
    select a.resource_id from resource_assignment a, me
     where a.deleted_at is null and (
       a.scope = 'studio'
       or (a.scope = 'student' and a.student_id = me.id)
       or (a.scope = 'class' and a.class_id in (
             select e.class_id from enrolment e
              where e.student_id = me.id and e.status = 'active' and e.deleted_at is null))
       or (a.scope = 'level' and a.level_id in (
             select c.level_id from enrolment e join class c on c.id = e.class_id
              where e.student_id = me.id and e.status = 'active' and e.deleted_at is null)))
  ) x
  join resource r on r.id = x.id and r.deleted_at is null
  join me on me.studio_id = r.studio_id
  where not r.shows_children
     or (app.resource_family_visible(r.id)
         and exists (select 1 from resource_assignment a
                      where a.resource_id = r.id and a.deleted_at is null and a.scope <> 'studio'
                        and (a.scope <> 'student' or a.student_id = me.id)
                        and (a.scope <> 'class' or a.class_id in (
                              select e.class_id from enrolment e
                               where e.student_id = me.id and e.status = 'active' and e.deleted_at is null))
                        and (a.scope <> 'level' or a.level_id in (
                              select c.level_id from enrolment e join class c on c.id = e.class_id
                               where e.student_id = me.id and e.status = 'active' and e.deleted_at is null))))
$$;

-- 4. Logging practice: with no student login, the check came out null and
--    so passed: anyone signed in could log practice against any child of
--    any school.
create or replace function app.log_practice(p_student uuid, p_minutes int, p_what text default null, p_on date default current_date) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; pid uuid;
begin
  select * into s from student where id = p_student and deleted_at is null;
  if s.id is null or not coalesce(s.id = app.student_self_id() or s.id in (select app.guardian_student_ids()), false) then
    raise exception 'FORBIDDEN: log practice for yourself or your own child' using errcode = 'insufficient_privilege';
  end if;
  insert into practice_log (studio_id, student_id, practised_on, minutes, what, logged_by)
  values (s.studio_id, s.id, coalesce(p_on, current_date), p_minutes, nullif(btrim(p_what), ''), auth.uid()) returning id into pid;
  return pid;
end $$;

-- 5. A family's credit on account could be read for any family id, by
--    anyone. Run as the caller instead, so payments row security applies:
--    the office sees its families, a parent their own. Functions that use it
--    internally run as the owner, so they see the same as before.
alter function app.family_available_credit(uuid) security invoker;

-- 6. Making a class's sessions: anyone could ask for any class. Now run as
--    the caller: only the office can read the class and write its sessions.
alter function app.generate_class_sessions(uuid) security invoker;

-- 7. Default feedback chips could be added to any school by anyone. Only
--    the trigger on a new school (0049) needs it, and that runs as the owner.
revoke all on function app.ensure_young_chips(uuid) from public, anon, authenticated;

-- 8. "Invoice due" reminders: a caller with no user (anyone not signed in)
--    was treated as the scheduler and ran them for every school. Only the
--    scheduler's own role counts as the scheduler now.
do $$
declare src text;
begin
  select pg_get_functiondef('app.notify_invoices_due(uuid)'::regprocedure) into src;
  if position('(auth.uid() is null or app.is_admin(i.studio_id)' in src) = 0 then
    raise exception 'notify_invoices_due changed; update 0077';
  end if;
  execute replace(src, '(auth.uid() is null or app.is_admin(i.studio_id)',
                  '((auth.uid() is null and current_setting(''role'', true) is distinct from ''authenticated'') or app.is_admin(i.studio_id)');
end $$;
revoke all on function app.notify_invoices_due(uuid) from public, anon;
grant execute on function app.notify_invoices_due(uuid) to authenticated, service_role;

-- 9a. What a family owes, whether they are within their account limit, and
--    the class proposed for a child next term could be asked about any
--    family or child. Only other database functions use them.
revoke all on function app.family_owed(uuid), app.on_account_ok(uuid, bigint), app.propose_next_class(uuid, uuid, uuid)
  from public, anon, authenticated;

-- 9. "Only the sender or the office": for someone not signed in, the
--    sender test came out null, and `not (false or null)` is null, which an
--    IF treats as passing. So anyone could see who had read any message,
--    and send reminders on it. The same shape is closed in the event consent
--    list and media consent requests (a same-school teacher could pass when
--    no teacher or author was recorded).
create function app.patch_function(p_fn regprocedure, p_old text, p_new text) returns void
  language plpgsql as $$
declare src text := pg_get_functiondef(p_fn);
begin
  if position(p_old in src) = 0 then raise exception 'patch_function: % no longer contains the text to change', p_fn; end if;
  execute replace(src, p_old, p_new);
end $$;
select app.patch_function('app.message_reach(uuid)'::regprocedure,
  'not (app.is_admin(c.studio_id) or c.sent_by = auth.uid())', 'not coalesce(app.is_admin(c.studio_id) or c.sent_by = auth.uid(), false)');
select app.patch_function('app.remind_unread(uuid)'::regprocedure,
  'not (app.is_admin(c.studio_id) or c.sent_by = auth.uid())', 'not coalesce(app.is_admin(c.studio_id) or c.sent_by = auth.uid(), false)');
select app.patch_function('app.event_consent_snapshot(uuid, timestamptz)'::regprocedure,
  '(ev.teacher_user = auth.uid() and app.is_staff(ev.studio_id))', 'coalesce(ev.teacher_user = auth.uid() and app.is_staff(ev.studio_id), false)');
select app.patch_function('app.request_media_consent(uuid)'::regprocedure,
  'r.created_by = auth.uid()', 'coalesce(r.created_by = auth.uid(), false)');
drop function app.patch_function(regprocedure, text, text);

select app.speed_up_policies();

-- ── 0078_development_loop.sql ─────────────────────────────────────────────
-- ============================================================================
-- 0078 · The development loop (SW-009, SW-010, SW-022, SW-024)
-- ----------------------------------------------------------------------------
-- Builds on 0029 (goals, reflections, feedback), 0042 (practice), 0049
-- (tracking depth, feedback parts, "to work on" linked to material) and 0057
-- (who sees library material). Nothing here is a second version of those.
--
--   Tracking intensity   class.tracking_depth (0049) keeps its three values;
--                        the screens call them Light (notes), Structured
--                        (notes_skills) and Advanced (full). A school can now
--                        set its own default; without one the age band
--                        decides, as before.
--   Templates (SW-024)   ready-made skill lists per style that a school copies
--                        and then edits as its own; ensure_frameworks starts
--                        new styles from them, Musical theatre included.
--   Goals (SW-009)       a goal can name a skill and a piece of library
--                        material to practise with; achieved_at dates it for
--                        the term summary; reflections can say which goal
--                        they are about.
--   Class comment        one comment for the whole class (SW-010), copied
--                        onto each child's note so it travels under the same
--                        sharing rules as the note itself.
--   Feedback to finish   per teacher, the classes of the last week whose
--                        feedback is started or due, at a pace that follows
--                        the class's tracking intensity.
--   Now working on       one read for the student's and family's home.
--   Summary (SW-022)     a child's term in one printable read.
--
-- Reads that families use run as the caller (security invoker), so the row
-- rules already on feedback, goals, levels, material and practice decide what
-- each person sees; nothing here widens them.
-- ============================================================================

-- ── Tracking intensity: a school default ──────────────────────────────────
alter table studio add column if not exists tracking_default text
  check (tracking_default is null or tracking_default in ('notes', 'notes_skills', 'full'));

-- The class's own choice, else the school's, else the age band (0049).
create or replace function app.default_class_depth(p_class uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(st.tracking_default, app.age_band_depth(c.age_max))
    from class c join studio st on st.id = c.studio_id where c.id = p_class
$$;

create or replace function app.class_depth(p_class uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(c.tracking_depth, st.tracking_default, app.age_band_depth(c.age_max))
    from class c join studio st on st.id = c.studio_id where c.id = p_class
$$;

create or replace function app.set_tracking_default(p_studio uuid, p_depth text) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_admin(p_studio) then
    raise exception 'FORBIDDEN: a school setting' using errcode = 'insufficient_privilege';
  end if;
  if p_depth is not null and p_depth not in ('notes', 'notes_skills', 'full') then
    raise exception 'INVALID: tracking is notes, notes_skills or full' using errcode = 'check_violation';
  end if;
  update studio set tracking_default = p_depth, updated_at = now() where id = p_studio;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p_studio, auth.uid(), 'update', 'studio', p_studio,
          'default tracking set to ' || coalesce(p_depth, 'by age band'));
  return p_depth;
end $$;

-- How deeply a child is tracked overall: the deepest of their classes now,
-- else by age (as app.style_depth does for a style they no longer take).
create or replace function app.student_depth(p_student uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(
    (select x.d from (select app.class_depth(e.class_id) d from enrolment e
                       where e.student_id = p_student and e.status = 'active' and e.deleted_at is null) x
      order by app.depth_rank(x.d) desc limit 1),
    (select case when a < 8 then 'notes' when a < 13 then 'notes_skills' else 'full' end
       from (select extract(year from age(current_date, s.date_of_birth))::int a from student s where s.id = p_student) y))
$$;

-- ── SW-024 · Skill framework templates ─────────────────────────────────────
-- Reference lists, the same for every school. A school copies one and the
-- copy is its own to rename, add to and remove from (FrameworkSettings).
create table if not exists framework_template (
  key      text primary key,
  style    text not null,
  name     text not null,
  summary  text not null,
  match    text not null,       -- which style names it suits (case-insensitive pattern)
  position smallint not null default 0,
  skills   jsonb not null       -- [{name, description}]
);
alter table framework_template enable row level security;
alter table framework_template force row level security;
drop policy if exists framework_template_read on framework_template;
create policy framework_template_read on framework_template for select using (true);
grant select on framework_template to authenticated;
grant all on framework_template to service_role;

insert into framework_template (key, style, name, summary, match, position, skills) values
('ballet', 'Ballet', 'Ballet skills', 'Classical technique from first steps to pre-vocational.', 'ballet', 1, '[
  {"name": "Posture and placement", "description": "Standing tall, shoulders down, hips square."},
  {"name": "Turnout", "description": "Rotating from the hips, not forcing the feet."},
  {"name": "Pointed feet", "description": "Stretching through the whole foot."},
  {"name": "Pliés and tendus", "description": "Clean, controlled barre work."},
  {"name": "Port de bras", "description": "Soft, rounded arms that move with the music."},
  {"name": "Adage and balance", "description": "Slow control and holding a position."},
  {"name": "Pirouettes", "description": "Spotting, a strong retiré and a clean finish."},
  {"name": "Allegro", "description": "Jumps with a quiet landing through the foot."},
  {"name": "Musicality", "description": "Dancing with the music, not just to the counts."},
  {"name": "Performance", "description": "Using the face and eyes, and sharing the dance."}]'),
('tap', 'Tap', 'Tap skills', 'Rhythm, clarity of sound and the classic steps.', '\mtap', 2, '[
  {"name": "Shuffles", "description": "Two clear sounds from a loose ankle."},
  {"name": "Flaps", "description": "Brush and step, travelling forwards."},
  {"name": "Paradiddles", "description": "Even four-sound patterns."},
  {"name": "Time steps", "description": "Single, double and triple, in time."},
  {"name": "Pick-ups", "description": "Lifting off the floor with a clear sound."},
  {"name": "Rhythm and timing", "description": "Keeping the beat and the shape of a phrase."},
  {"name": "Clarity of sounds", "description": "Every tap heard, none swallowed."},
  {"name": "Improvisation", "description": "Making up short rhythms of your own."},
  {"name": "Performance", "description": "Style, energy and enjoying the sound."}]'),
('jazz', 'Jazz', 'Jazz skills', 'Isolations, kicks, turns and leaps with style.', 'jazz', 3, '[
  {"name": "Isolations", "description": "Moving one part of the body at a time."},
  {"name": "Kicks", "description": "Straight legs, height with control."},
  {"name": "Turns", "description": "Spotting and finishing on balance."},
  {"name": "Leaps", "description": "Split leaps and travelling jumps."},
  {"name": "Flexibility", "description": "Safe stretching, worked on steadily."},
  {"name": "Strength and control", "description": "Core strength for kicks and balances."},
  {"name": "Style and attack", "description": "Sharp, clear movement with intention."},
  {"name": "Remembering choreography", "description": "Holding a routine from week to week."},
  {"name": "Performance", "description": "Projection and confidence."}]'),
('contemporary', 'Contemporary', 'Contemporary skills', 'Floorwork, weight and expressive movement. Suits Modern and Lyrical too.', 'contemporary|modern|lyrical', 4, '[
  {"name": "Floorwork", "description": "Getting to and from the floor safely and smoothly."},
  {"name": "Contraction and release", "description": "Moving from the centre of the body."},
  {"name": "Spirals", "description": "Twisting through the spine."},
  {"name": "Balance and off-balance", "description": "Finding and playing with balance."},
  {"name": "Travelling", "description": "Covering the space with control."},
  {"name": "Weight and momentum", "description": "Using gravity and swing."},
  {"name": "Improvisation", "description": "Responding to a task or the music."},
  {"name": "Musicality", "description": "Phrasing and dynamics."},
  {"name": "Performance", "description": "Intention and expression."}]'),
('street', 'Street / Commercial', 'Street and commercial skills', 'Grooves, footwork and performing a routine. Suits hip hop and commercial classes.', 'street|hip|commercial|urban', 5, '[
  {"name": "Grooves", "description": "Bounce and rock, in time with the beat."},
  {"name": "Isolations", "description": "Head, chest and hips moving on their own."},
  {"name": "Footwork", "description": "Clean steps and changes of direction."},
  {"name": "Freestyle", "description": "Confident moves of your own."},
  {"name": "Formations and spacing", "description": "Knowing your spot and moving between them."},
  {"name": "Remembering choreography", "description": "Holding a routine from week to week."},
  {"name": "Musicality", "description": "Hitting accents and changes in the track."},
  {"name": "Performance and attitude", "description": "Energy and character."}]'),
('musical_theatre', 'Musical theatre', 'Musical theatre skills', 'Singing, acting and dancing together.', 'musical|theatre|theater', 6, '[
  {"name": "Singing in tune", "description": "Pitch and listening to the accompaniment."},
  {"name": "Breath and voice", "description": "Support, projection and diction."},
  {"name": "Acting through song", "description": "Telling the story of the song."},
  {"name": "Characterisation", "description": "Becoming someone else on stage."},
  {"name": "Dance technique", "description": "Clean musical theatre style steps."},
  {"name": "Remembering choreography", "description": "Holding staging and routines."},
  {"name": "Ensemble awareness", "description": "Working with and listening to others."},
  {"name": "Stage presence", "description": "Confidence and focus in front of an audience."}]')
on conflict (key) do update set style = excluded.style, name = excluded.name, summary = excluded.summary,
  match = excluded.match, position = excluded.position, skills = excluded.skills;

-- New styles start from the template that suits them (was a fixed list in
-- 0029, without Musical theatre).
create or replace function app.ensure_frameworks(p_studio uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare ds record; fw uuid; n int := 0; t framework_template; sk jsonb; i int;
begin
  for ds in select * from dance_style d where d.studio_id = p_studio and d.deleted_at is null
             and not exists (select 1 from skill_framework f where f.dance_style_id = d.id and f.deleted_at is null) loop
    select * into t from framework_template ft where ds.name ~* ft.match order by ft.position limit 1;
    insert into skill_framework (studio_id, dance_style_id, name) values (p_studio, ds.id, ds.name || ' skills') returning id into fw;
    i := 0;
    for sk in select * from jsonb_array_elements(coalesce(t.skills,
        '[{"name": "Technique"}, {"name": "Musicality"}, {"name": "Remembering choreography"}, {"name": "Performance"}]'::jsonb)) loop
      i := i + 1;
      insert into framework_skill (studio_id, framework_id, name, description, position)
      values (p_studio, fw, sk ->> 'name', sk ->> 'description', i);
    end loop;
    n := n + 1;
  end loop;
  return n;
end $$;

-- Copy a template into a school. With a style: onto that style's list (only
-- the skills it lacks, so copying twice changes nothing). Without one: into
-- the style of the template's name, adding the style if the school has none.
create or replace function app.copy_framework_template(p_studio uuid, p_template text, p_style uuid default null)
  returns table (framework_id uuid, added int)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare t framework_template; st uuid; fw uuid; sk jsonb; pos int; n int := 0;
begin
  if not app.is_admin(p_studio) then
    raise exception 'FORBIDDEN: frameworks are set by the office' using errcode = 'insufficient_privilege';
  end if;
  select * into t from framework_template where key = p_template;
  if t.key is null then raise exception 'NOT_FOUND: that template' using errcode = 'no_data_found'; end if;
  if p_style is not null then
    select id into st from dance_style where id = p_style and studio_id = p_studio and deleted_at is null;
    if st is null then raise exception 'NOT_FOUND: that style' using errcode = 'no_data_found'; end if;
  else
    select id into st from dance_style where studio_id = p_studio and deleted_at is null and lower(name) = lower(t.style) limit 1;
    if st is null then
      insert into dance_style (studio_id, name) values (p_studio, t.style) returning id into st;
    end if;
  end if;
  select id into fw from skill_framework where dance_style_id = st and deleted_at is null order by created_at limit 1;
  if fw is null then
    insert into skill_framework (studio_id, dance_style_id, name) values (p_studio, st, t.name) returning id into fw;
  end if;
  select coalesce(max(position), 0) into pos from framework_skill where framework_id = fw and deleted_at is null;
  for sk in select * from jsonb_array_elements(t.skills) loop
    continue when exists (select 1 from framework_skill where framework_id = fw and deleted_at is null
                           and lower(name) = lower(sk ->> 'name'));
    pos := pos + 1; n := n + 1;
    insert into framework_skill (studio_id, framework_id, name, description, position)
    values (p_studio, fw, sk ->> 'name', sk ->> 'description', pos);
  end loop;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p_studio, auth.uid(), 'update', 'skill_framework', fw, format('copied %s template (%s skills added)', t.style, n));
  framework_id := fw; added := n;
  return next;
end $$;

-- ── SW-009 · Goals that point at a skill and something to practise ─────────
alter table student_goal
  add column if not exists skill_id    uuid references framework_skill(id) on delete set null,
  add column if not exists resource_id uuid references resource(id) on delete set null,
  add column if not exists achieved_at timestamptz;
update student_goal set achieved_at = updated_at where status = 'achieved' and achieved_at is null;

-- As 0029, plus: the date a goal was met; only staff link material; a skill
-- or material from another school is refused.
create or replace function app.goal_stamp() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if tg_op = 'INSERT' then
    select studio_id into new.studio_id from student where id = new.student_id;
    new.proposed_by := coalesce(auth.uid(), new.proposed_by);
    new.term_id := coalesce(new.term_id, (select t.id from term t where t.studio_id = new.studio_id
                                            and current_date between t.starts_on and t.ends_on and t.deleted_at is null limit 1));
    if (select count(*) from student_goal g where g.student_id = new.student_id and g.term_id is not distinct from new.term_id
          and g.status in ('proposed', 'agreed') and g.deleted_at is null) >= 2 then
      raise exception 'INVALID: two goals a term is plenty — finish or drop one first' using errcode = 'check_violation';
    end if;
  end if;
  if new.status = 'agreed' and (tg_op = 'INSERT' or old.status <> 'agreed') then new.agreed_by := auth.uid(); end if;
  if new.status = 'achieved' and (tg_op = 'INSERT' or old.status <> 'achieved') then new.achieved_at := now();
  elsif new.status <> 'achieved' then new.achieved_at := null;
  end if;
  if new.resource_id is not null and (tg_op = 'INSERT' or new.resource_id is distinct from old.resource_id) then
    if auth.uid() is not null and not app.is_student_staff(new.student_id) then
      raise exception 'FORBIDDEN: teachers link material to a goal' using errcode = 'insufficient_privilege';
    end if;
    if not exists (select 1 from resource r where r.id = new.resource_id and r.studio_id = new.studio_id and r.deleted_at is null) then
      raise exception 'NOT_FOUND: that material' using errcode = 'no_data_found';
    end if;
  end if;
  if new.skill_id is not null and (tg_op = 'INSERT' or new.skill_id is distinct from old.skill_id)
     and not exists (select 1 from framework_skill k where k.id = new.skill_id and k.studio_id = new.studio_id and k.deleted_at is null) then
    raise exception 'NOT_FOUND: that skill' using errcode = 'no_data_found';
  end if;
  return new;
end $$;

-- Reflections can say which goal they are about (the student's own).
alter table student_reflection add column if not exists goal_id uuid references student_goal(id) on delete set null;
drop function if exists app.add_reflection(uuid, int, text);
create or replace function app.add_reflection(p_session uuid, p_mood int, p_text text default null, p_goal uuid default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; rid uuid;
begin
  select * into s from student where id = app.student_self_id();
  if s.id is null then raise exception 'FORBIDDEN: reflections are for students' using errcode = 'insufficient_privilege'; end if;
  if extract(year from age(current_date, s.date_of_birth)) < 13 then
    raise exception 'INVALID: reflections are for students aged 13 and over' using errcode = 'check_violation';
  end if;
  if p_session is not null and not exists (select 1 from attendance_record a where a.session_id = p_session and a.student_id = s.id
                                             and a.status in ('present', 'late') and a.deleted_at is null) then
    raise exception 'INVALID: reflect on a class you were at' using errcode = 'check_violation';
  end if;
  if p_goal is not null and not exists (select 1 from student_goal g where g.id = p_goal and g.student_id = s.id and g.deleted_at is null) then
    raise exception 'INVALID: reflect on one of your own goals' using errcode = 'check_violation';
  end if;
  insert into student_reflection (studio_id, student_id, session_id, mood, text, goal_id)
  values (s.studio_id, s.id, p_session, p_mood, nullif(btrim(p_text), ''), p_goal) returning id into rid;
  return rid;
end $$;

-- ── SW-010 · One comment for the whole class ───────────────────────────────
-- Held per session for staff, and copied onto each child's note, so a family
-- reads it with their own child's feedback and only once that is shared.
create table if not exists session_feedback (
  session_id    uuid primary key references class_session(id) on delete cascade,
  studio_id     uuid not null references studio(id) on delete cascade,
  class_comment text check (class_comment is null or length(class_comment) <= 600),
  updated_by    uuid references user_account(id) on delete set null,
  updated_at    timestamptz not null default now()
);
alter table session_feedback enable row level security;
alter table session_feedback force row level security;
-- No policies for signed-in users: read and written through the two
-- functions below, which check the class once.
grant all on session_feedback to service_role;

alter table feedback_note add column if not exists class_comment text;

create or replace function app.feedback_class_comment() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.class_comment is null and new.session_id is not null then
    new.class_comment := (select sf.class_comment from session_feedback sf where sf.session_id = new.session_id);
  end if;
  return new;
end $$;
drop trigger if exists feedback_class_comment on feedback_note;
create trigger feedback_class_comment before insert on feedback_note
  for each row execute function app.feedback_class_comment();

create or replace function app.session_class_comment(p_session uuid) returns text
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare cs record;
begin
  select x.id, x.class_id, c.studio_id into cs from class_session x join class c on c.id = x.class_id where x.id = p_session;
  if cs.id is null or not (app.is_admin(cs.studio_id) or cs.class_id in (select app.teacher_class_ids())) then return null; end if;
  return (select class_comment from session_feedback where session_id = p_session);
end $$;

create or replace function app.set_session_comment(p_session uuid, p_text text) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; t text := nullif(btrim(p_text), '');
begin
  select x.id, x.class_id, c.studio_id into cs from class_session x join class c on c.id = x.class_id where x.id = p_session;
  if cs.id is null or not (app.is_admin(cs.studio_id) or cs.class_id in (select app.teacher_class_ids())) then
    raise exception 'FORBIDDEN: not your class' using errcode = 'insufficient_privilege';
  end if;
  if length(t) > 600 then raise exception 'INVALID: keep the class comment to 600 characters' using errcode = 'check_violation'; end if;
  insert into session_feedback (session_id, studio_id, class_comment, updated_by)
  values (cs.id, cs.studio_id, t, auth.uid())
  on conflict (session_id) do update set class_comment = excluded.class_comment, updated_by = excluded.updated_by, updated_at = now();
  -- Families already shown the note see it marked as edited, as for any edit.
  update feedback_note set class_comment = t,
         edited_at = case when shared_at is not null then now() else edited_at end, updated_at = now()
   where session_id = cs.id and deleted_at is null and class_comment is distinct from t;
  return t;
end $$;

-- As 0049, plus: with a class comment, every child marked present gets it,
-- even those with nothing personal written (absent children get nothing).
create or replace function app.share_session_feedback(p_session uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; n int; cmt text; staff uuid;
begin
  select x.id, x.class_id, c.studio_id, c.name into cs from class_session x join class c on c.id = x.class_id where x.id = p_session;
  if cs.id is null or not (app.is_admin(cs.studio_id) or cs.class_id in (select app.teacher_class_ids())) then
    raise exception 'FORBIDDEN: not your class' using errcode = 'insufficient_privilege';
  end if;
  select class_comment into cmt from session_feedback where session_id = cs.id;
  if cmt is not null then
    select id into staff from staff_member where user_id = auth.uid() and studio_id = cs.studio_id and deleted_at is null limit 1;
    insert into feedback_note (studio_id, student_id, class_id, session_id, author_id, headline, class_comment)
    select cs.studio_id, a.student_id, cs.class_id, cs.id, staff, cs.name, cmt
      from attendance_record a
     where a.session_id = cs.id and a.deleted_at is null and a.status in ('present', 'late')
       and app.session_has_student(cs.id, a.student_id)
       and not exists (select 1 from feedback_note f where f.session_id = cs.id and f.student_id = a.student_id and f.deleted_at is null);
  end if;
  update feedback_note set shared_at = now() where session_id = p_session and shared_at is null and deleted_at is null;
  get diagnostics n = row_count;
  update skill_assessment set published_at = now()
   where published_at is null and deleted_at is null
     and feedback_id in (select id from feedback_note where session_id = p_session and deleted_at is null);
  return n;
end $$;

-- As 0049; a note with only the class comment says that, not "From class".
create or replace function app.on_feedback_shared() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; body text;
begin
  if new.shared_at is not null and (tg_op = 'INSERT' or old.shared_at is null) then
    select * into s from student where id = new.student_id;
    body := coalesce(left(new.going_well, 120), left(new.class_comment, 120), 'From ' || coalesce(new.headline, 'class'));
    if new.share_with_guardian then
      perform app.notify_family(s.family_id, 'feedback_published', 'Feedback for ' || s.first_name, body,
                                '/family/feedback?child=' || s.id);
    end if;
    if new.share_with_student and s.user_id is not null and s.login_enabled then
      perform app.notify_user(s.studio_id, s.user_id, 'feedback_published', 'New feedback from your teacher', body, '/learn/feedback');
    end if;
  end if;
  return null;
end $$;

-- ── Feedback to finish, at the class's pace ────────────────────────────────
-- Advanced: every class. Structured: when none has been shared for three
-- weeks. Light: once a term, in its last three weeks. Feedback started and
-- not yet shared is always listed. Only the last seven days are looked at.
create or replace function app.feedback_cadence_days(p_depth text) returns int
  language sql immutable as $$
  select case p_depth when 'full' then 7 when 'notes_skills' then 21 else null end
$$;

create or replace function app.feedback_due_rows(p_studio uuid, p_now timestamptz default now())
  returns table (session_id uuid, class_id uuid, class_name text, starts_at timestamptz, teacher_user_id uuid,
                 depth text, present int, written int, shared int, reason text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with s as materialized (
    select cs.id, cs.class_id, c.name, cs.starts_at, sm.user_id, app.class_depth(c.id) d, t.starts_on ts, t.ends_on te
      from class_session cs
      join class c on c.id = cs.class_id and c.deleted_at is null
      join staff_member sm on sm.id = coalesce(cs.teacher_id, c.teacher_id) and sm.deleted_at is null and sm.user_id is not null
      left join term t on t.id = c.term_id
     where cs.studio_id = p_studio and cs.deleted_at is null and cs.status <> 'cancelled'
       and cs.ends_at <= p_now and cs.starts_at > p_now - interval '7 days'
  ),
  n as (
    select s.*,
           (select count(*) from attendance_record a where a.session_id = s.id and a.deleted_at is null
              and a.status in ('present', 'late'))::int pr,
           (select count(*) from feedback_note f where f.session_id = s.id and f.deleted_at is null)::int wr,
           (select count(*) from feedback_note f where f.session_id = s.id and f.deleted_at is null and f.shared_at is not null)::int sh,
           (select max(f.shared_at) from feedback_note f where f.class_id = s.class_id and f.deleted_at is null
              and f.shared_at is not null) last_shared
      from s
  ),
  flagged as (
    select n.*, case
      when n.wr > n.sh then 'drafts'
      when n.sh > 0 then null
      when n.d = 'full' then 'due'
      when n.d = 'notes_skills' and (n.last_shared is null or n.last_shared < p_now - interval '21 days') then 'due'
      when n.d = 'notes' and n.te is not null and p_now::date >= n.te - 21
           and (n.last_shared is null or n.last_shared::date < n.ts) then 'due'
    end why
      from n where n.pr > 0
  )
  -- Advanced lists each class; the others only their latest.
  select f.id, f.class_id, f.name, f.starts_at, f.user_id, f.d, f.pr, f.wr, f.sh, f.why
    from flagged f
   where f.why is not null
     and (f.d = 'full' or f.why = 'drafts'
          or not exists (select 1 from flagged g where g.class_id = f.class_id and g.why is not null and g.starts_at > f.starts_at))
   order by f.starts_at desc
$$;

-- The caller's own list, across the schools they teach at.
create or replace function app.my_feedback_to_finish()
  returns table (session_id uuid, class_id uuid, class_name text, starts_at timestamptz, depth text,
                 present int, written int, shared int, reason text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select r.session_id, r.class_id, r.class_name, r.starts_at, r.depth, r.present, r.written, r.shared, r.reason
    from (select id from studio where id in (select app.studio_ids())) st
    cross join lateral app.feedback_due_rows(st.id) r
   where r.teacher_user_id = auth.uid()
   order by r.starts_at desc
$$;

-- Reminders, once per class per pace: weekly, every three weeks, once a term.
-- The morning after at the earliest, and never to a "just registers" teacher.
create table if not exists feedback_reminder (
  class_id   uuid not null references class(id) on delete cascade,
  user_id    uuid not null references user_account(id) on delete cascade,
  studio_id  uuid not null references studio(id) on delete cascade,
  sent_at    timestamptz not null,
  primary key (class_id, user_id)
);
alter table feedback_reminder enable row level security;
alter table feedback_reminder force row level security;
grant all on feedback_reminder to service_role;

create or replace function app.tick_develop(p_studio uuid, p_now timestamptz default now()) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare st studio; r record; n int := 0; last timestamptz; gap int; term_start date; day text;
begin
  select * into st from studio where id = p_studio and deleted_at is null;
  if st.id is null then return 0; end if;
  for r in select * from app.feedback_due_rows(p_studio, p_now) d
            where d.reason = 'due' and d.starts_at < p_now - interval '12 hours'
              and not exists (select 1 from staff_member sm where sm.user_id = d.teacher_user_id
                                and sm.studio_id = p_studio and sm.register_only) loop
    select fr.sent_at into last from feedback_reminder fr where fr.class_id = r.class_id and fr.user_id = r.teacher_user_id;
    gap := app.feedback_cadence_days(r.depth);
    if gap is null then
      select t.starts_on into term_start from class c join term t on t.id = c.term_id where c.id = r.class_id;
      continue when last is not null and last::date >= coalesce(term_start, p_now::date - 90);
    else
      continue when last is not null and last > p_now - make_interval(days => gap);
    end if;
    day := to_char(r.starts_at at time zone st.timezone, 'FMDy');
    perform app.notify_user(p_studio, r.teacher_user_id, 'feedback_due',
      'Feedback to finish: ' || r.class_name || ', ' || day,
      case r.depth when 'full' then 'A few words for each child while it is fresh.'
                   when 'notes_skills' then 'Nothing shared with families for three weeks. One round takes a couple of minutes.'
                   else 'One round of encouragement before the end of term is plenty.' end,
      '/teach/feedback/?session=' || r.session_id);
    insert into feedback_reminder (class_id, user_id, studio_id, sent_at) values (r.class_id, r.teacher_user_id, p_studio, p_now)
    on conflict (class_id, user_id) do update set sent_at = excluded.sent_at;
    n := n + 1;
  end loop;
  return n;
end $$;

-- ── SW-009 · Now working on ────────────────────────────────────────────────
-- Next class and the end of term, for anyone who may see the child.
create or replace function app.student_next(p_student uuid)
  returns table (class_name text, starts_at timestamptz, term_name text, term_ends date)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if not app.can_see_student(p_student) then return; end if;
  return query
  select (select c.name from enrolment e join class c on c.id = e.class_id join class_session cs on cs.class_id = c.id
           where e.student_id = p_student and e.status = 'active' and e.deleted_at is null and cs.deleted_at is null
             and cs.status <> 'cancelled' and cs.starts_at > now() order by cs.starts_at limit 1),
         (select cs.starts_at from enrolment e join class_session cs on cs.class_id = e.class_id
           where e.student_id = p_student and e.status = 'active' and e.deleted_at is null and cs.deleted_at is null
             and cs.status <> 'cancelled' and cs.starts_at > now() order by cs.starts_at limit 1),
         t.name, t.ends_on
    from (select 1) one
    left join lateral (select t2.name, t2.ends_on from enrolment e join class c on c.id = e.class_id join term t2 on t2.id = c.term_id
                        where e.student_id = p_student and e.status = 'active' and e.deleted_at is null
                          and t2.deleted_at is null and t2.ends_on >= current_date order by t2.ends_on limit 1) t on true;
end $$;

-- Weeks in a row with practice, up to p_until (this week, or last week if
-- nothing is logged yet this week). Counts what was done, never what wasn't.
create or replace function app.practice_streak(p_student uuid, p_until date default current_date) returns int
  language plpgsql stable security invoker set search_path = public, app, pg_temp as $$
declare wk date := date_trunc('week', p_until)::date; n int := 0;
begin
  if not exists (select 1 from practice_log p where p.student_id = p_student
                   and p.practised_on >= wk and p.practised_on <= p_until) then
    wk := wk - 7;
  end if;
  while exists (select 1 from practice_log p where p.student_id = p_student
                  and p.practised_on >= wk and p.practised_on < wk + 7 and p.practised_on <= p_until) loop
    n := n + 1; wk := wk - 7;
    exit when n >= 260;
  end loop;
  return n;
end $$;

-- As the caller: the row rules decide which goals, notes, levels, material
-- and practice come back, exactly as on the screens that show them singly.
create or replace function app.now_working_on(p_student uuid) returns jsonb
  language plpgsql stable security invoker set search_path = public, app, pg_temp as $$
declare d text; r jsonb; nx record;
begin
  if not app.can_see_student(p_student) then return null; end if;
  d := app.student_depth(p_student);
  select * into nx from app.student_next(p_student);
  select jsonb_build_object(
    'depth', d,
    'goals', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', g.id, 'text', g.text, 'status', g.status, 'since', g.created_at,
               'skill', k.name,
               'level', case when d <> 'notes' then (select a.level from skill_assessment a
                          where a.student_id = p_student and a.skill_id = g.skill_id and a.deleted_at is null and a.published_at is not null
                          order by a.assessed_on desc, a.created_at desc limit 1) end,
               'demo_url', k.demo_url,
               'resource', case when res.id is not null then jsonb_build_object('id', res.id, 'title', res.title, 'kind', res.kind, 'url', res.url) end)
             order by g.created_at)
        from student_goal g
        left join framework_skill k on k.id = g.skill_id and k.deleted_at is null
        left join resource res on res.id = g.resource_id and res.deleted_at is null
       where g.student_id = p_student and g.deleted_at is null and g.status in ('proposed', 'agreed')), '[]'::jsonb),
    'achieved', (select jsonb_build_object('text', g.text, 'at', g.achieved_at) from student_goal g
                  where g.student_id = p_student and g.deleted_at is null and g.status = 'achieved'
                    and g.achieved_at > now() - interval '30 days' order by g.achieved_at desc limit 1),
    'feedback', (select jsonb_build_object('id', f.id, 'class_name', c.name, 'shared_at', f.shared_at, 'going_well', f.going_well,
                          'work_on', f.work_on, 'class_comment', f.class_comment, 'author', sm.display_name,
                          'resource', case when res.id is not null then jsonb_build_object('id', res.id, 'title', res.title, 'kind', res.kind, 'url', res.url) end)
                   from feedback_note f
                   left join class c on c.id = f.class_id
                   left join staff_member sm on sm.id = f.author_id
                   left join resource res on res.id = f.work_on_resource_id and res.deleted_at is null
                  where f.student_id = p_student and f.deleted_at is null and f.shared_at is not null
                  order by f.shared_at desc limit 1),
    'practice', jsonb_build_object(
      'week_minutes', (select coalesce(sum(p.minutes), 0)::int from practice_log p where p.student_id = p_student
                         and p.practised_on >= date_trunc('week', current_date)::date),
      'streak', app.practice_streak(p_student),
      'recent', coalesce((select jsonb_agg(jsonb_build_object('on', x.practised_on, 'minutes', x.minutes, 'what', x.what) order by x.practised_on desc)
                            from (select p.practised_on, p.minutes, p.what from practice_log p where p.student_id = p_student
                                   order by p.practised_on desc, p.created_at desc limit 3) x), '[]'::jsonb)),
    'next_class', case when nx.starts_at is not null then jsonb_build_object('name', nx.class_name, 'starts_at', nx.starts_at) end,
    'next_report', case when nx.term_ends is not null then jsonb_build_object('term', nx.term_name, 'ends_on', nx.term_ends) end
  ) into r;
  return r;
end $$;

-- ── SW-022 · A child's term, in one page ───────────────────────────────────
-- What the family would see: shared notes, published levels where the class
-- tracks them, goals agreed and met. Staff get the same page, so what they
-- print is what the family gets. Run as the caller.
create or replace function app.development_summary(p_student uuid, p_term uuid default null) returns jsonb
  language plpgsql stable security invoker set search_path = public, app, pg_temp as $$
declare s record; t record; r jsonb; d text;
begin
  if not app.can_see_student(p_student) then return null; end if;
  select st.id, st.studio_id, coalesce(st.preferred_name, st.first_name) as first_name, st.last_name, st.skill_tracking_opt_out
    into s from student st where st.id = p_student;
  if s.id is null then return null; end if;
  select tm.id, tm.name, tm.starts_on, tm.ends_on into t from term tm
   where tm.studio_id = s.studio_id and tm.deleted_at is null and (tm.id = p_term or (p_term is null and tm.starts_on <= current_date))
   order by (current_date between tm.starts_on and tm.ends_on) desc, tm.starts_on desc limit 1;
  if t.id is null then return null; end if;
  d := app.student_depth(p_student);
  select jsonb_build_object(
    'student', jsonb_build_object('id', s.id, 'first_name', s.first_name, 'last_name', s.last_name),
    'term', jsonb_build_object('id', t.id, 'name', t.name, 'starts_on', t.starts_on, 'ends_on', t.ends_on),
    'depth', d,
    'goals_met', coalesce((select jsonb_agg(jsonb_build_object('text', g.text, 'at', g.achieved_at) order by g.achieved_at)
                             from student_goal g where g.student_id = p_student and g.deleted_at is null and g.status = 'achieved'
                              and (g.term_id = t.id or g.achieved_at::date between t.starts_on and t.ends_on)), '[]'::jsonb),
    'goals_next', coalesce((select jsonb_agg(g.text order by g.created_at) from student_goal g
                             where g.student_id = p_student and g.deleted_at is null and g.status = 'agreed'), '[]'::jsonb),
    'skills', case when s.skill_tracking_opt_out then '[]'::jsonb else coalesce((
      select jsonb_agg(jsonb_build_object('skill', x.skill, 'style', x.style, 'level', x.lvl, 'from', x.before) order by x.style, x.pos)
        from (select k.name skill, ds.name style, k.position pos,
                     (select a.level from skill_assessment a where a.student_id = p_student and a.skill_id = k.id and a.deleted_at is null
                         and a.published_at is not null and a.assessed_on <= t.ends_on order by a.assessed_on desc, a.created_at desc limit 1) lvl,
                     (select a.level from skill_assessment a where a.student_id = p_student and a.skill_id = k.id and a.deleted_at is null
                         and a.published_at is not null and a.assessed_on < t.starts_on order by a.assessed_on desc, a.created_at desc limit 1) before
                from framework_skill k
                join skill_framework fw on fw.id = k.framework_id and fw.deleted_at is null
                left join dance_style ds on ds.id = fw.dance_style_id
               where k.deleted_at is null and fw.studio_id = s.studio_id
                 and app.depth_rank(app.style_depth(p_student, fw.dance_style_id)) >= 2
                 and exists (select 1 from skill_assessment a where a.student_id = p_student and a.skill_id = k.id and a.deleted_at is null
                               and a.published_at is not null and a.assessed_on between t.starts_on and t.ends_on)) x
       where x.lvl is not null), '[]'::jsonb) end,
    'highlights', coalesce((select jsonb_agg(jsonb_build_object('text', h.going_well, 'class_name', h.cname, 'at', h.shared_at, 'author', h.author)
                                               order by h.shared_at desc)
                              from (select f.going_well, c.name cname, f.shared_at, sm.display_name author from feedback_note f
                                      left join class c on c.id = f.class_id left join staff_member sm on sm.id = f.author_id
                                     where f.student_id = p_student and f.deleted_at is null and f.shared_at is not null
                                       and f.going_well is not null and f.shared_at::date between t.starts_on and t.ends_on + 14
                                     order by f.shared_at desc limit 4) h), '[]'::jsonb),
    'report_comments', coalesce((select jsonb_agg(jsonb_build_object('class_name', c.name, 'comment', pr.comment))
                                   from progress_report pr left join class c on c.id = pr.class_id
                                  where pr.student_id = p_student and pr.term_id = t.id and pr.deleted_at is null
                                    and pr.status = 'shared' and pr.comment is not null), '[]'::jsonb),
    'attendance', (select jsonb_build_object('present', count(*) filter (where a.status in ('present', 'late')), 'of', count(*))
                     from attendance_record a join class_session cs on cs.id = a.session_id
                    where a.student_id = p_student and a.deleted_at is null
                      and cs.starts_at::date between t.starts_on and t.ends_on),
    'practice', jsonb_build_object(
      'minutes', (select coalesce(sum(p.minutes), 0)::int from practice_log p where p.student_id = p_student
                    and p.practised_on between t.starts_on and t.ends_on),
      'weeks', (select count(distinct date_trunc('week', p.practised_on))::int from practice_log p where p.student_id = p_student
                  and p.practised_on between t.starts_on and t.ends_on),
      'streak', app.practice_streak(p_student, least(t.ends_on, current_date))),
    'milestones', coalesce((select jsonb_agg(jsonb_build_object('title', m.title, 'on', m.reached_on) order by m.reached_on)
                              from milestone m where m.student_id = p_student and m.reached_on between t.starts_on and t.ends_on), '[]'::jsonb)
  ) into r;
  return r;
end $$;

-- ── Grants ─────────────────────────────────────────────────────────────────
revoke all on function app.feedback_due_rows(uuid, timestamptz), app.tick_develop(uuid, timestamptz) from public, authenticated, anon;
grant execute on function app.feedback_due_rows(uuid, timestamptz), app.tick_develop(uuid, timestamptz) to service_role;
revoke all on function app.default_class_depth(uuid), app.set_tracking_default(uuid, text), app.student_depth(uuid),
  app.copy_framework_template(uuid, text, uuid), app.add_reflection(uuid, int, text, uuid),
  app.session_class_comment(uuid), app.set_session_comment(uuid, text), app.my_feedback_to_finish(),
  app.student_next(uuid), app.practice_streak(uuid, date), app.now_working_on(uuid), app.development_summary(uuid, uuid) from public;
grant execute on function app.default_class_depth(uuid), app.set_tracking_default(uuid, text), app.student_depth(uuid),
  app.copy_framework_template(uuid, text, uuid), app.add_reflection(uuid, int, text, uuid),
  app.session_class_comment(uuid), app.set_session_comment(uuid, text), app.my_feedback_to_finish(),
  app.student_next(uuid), app.practice_streak(uuid, date), app.now_working_on(uuid), app.development_summary(uuid, uuid),
  app.feedback_cadence_days(text) to authenticated;

select app.speed_up_policies();

-- ── 0080_action_centres.sql ───────────────────────────────────────────────
-- ============================================================================
-- 0080 · Action centres, retention signals and trial follow-up
--        (round 6 panel: SW-011, SW-012, SW-015, SW-025)
-- ----------------------------------------------------------------------------
-- SW-011 · Owner action centre. Today's "Needs attention" already lists the
--   exceptions; most of its queries read through row-level security, so a
--   location-limited administrator sees only their locations. Three read
--   through SECURITY DEFINER functions that answered only the whole-school
--   office (registers left incomplete, trials to decide): they now answer a
--   limited administrator too, for the classes at their locations. The
--   overdue accounts item is plain SQL in lib/repos/dashboard.ts.
--
-- SW-012 · Family action centre. app.my_actions(): one list of what a
--   guardian has to do, across all their children, each naming the child and
--   the activity, with where it is done. It clears itself: every row is
--   derived from the live records (an invoice paid, a consent answered, an
--   invitation replied to), nothing is stored. A guardian sees only invoices
--   addressed to them or to the whole family (split billing, 0052/0060), and
--   nothing in an area the office has closed to them (guardian_access).
--
-- SW-015 · Retention signals. Transparent rules, no predictions:
--     · attendance: came to at least 75% of a class earlier in its term and
--       missed 2 or more of the last 3; or missed the last 3 in a row (the
--       old Today "lapsed" rule, now with its reason in words);
--     · not re-enrolled: no answer near the re-enrolment reply date, said no,
--       or the place was released; or, with no round, nothing booked for a
--       term that starts within four weeks;
--     · the family has an invoice past its due date.
--   The office records a follow-up (called, emailed, not needed) with who and
--   when; a signal with a follow-up since it began is no longer open.
--
-- SW-025 · Trial follow-up. A trial attended and not converted reminds the
--   office after the school's chosen number of days (default 3), once, and
--   stays on Today until the child joins or the enquiry is closed.
-- ============================================================================

-- ── Who the office is, for one school ─────────────────────────────────────
-- null: the whole school (owner, all-location administrator). An array: the
-- classes a location-limited administrator covers. Empty: not the office.
create or replace function app.office_class_scope(p_studio uuid) returns uuid[]
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select case when app.is_admin(p_studio) then null
              when app.is_scoped_admin(p_studio) then
                coalesce(array(select c from app.admin_scope_class_ids() c), '{}'::uuid[])
              else '{}'::uuid[] end
$$;
revoke all on function app.office_class_scope(uuid) from public;
grant execute on function app.office_class_scope(uuid) to authenticated;

-- ════════════════════════════════════════════════════════════════════════════
-- SW-011 · Today for a location-limited administrator
-- ════════════════════════════════════════════════════════════════════════════
create or replace function app.overdue_registers(p_studio uuid)
  returns table (session_id uuid, class_name text, starts_at timestamptz, teacher_name text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with sc as (select app.office_class_scope(p_studio) s)
  select i.session_id, i.class_name, i.starts_at, i.teacher_name
    from app.incomplete_registers(p_studio) i
    join class_session cs on cs.id = i.session_id
    cross join sc
   where i.escalated_at is not null and (sc.s is null or cs.class_id = any(sc.s))
   order by i.starts_at;
$$;

create or replace function app.trials_to_decide(p_studio uuid)
  returns table (trial_id uuid, child text, class_name text, recommendation text, written_by_name text, updated_at timestamptz)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with sc as (select app.office_class_scope(p_studio) s)
  select tr.id, coalesce(s.preferred_name, s.first_name) || ' ' || s.last_name, c.name, f.recommendation, f.written_by_name, f.updated_at
    from trial_feedback f
    join trial tr on tr.id = f.trial_id and tr.deleted_at is null and tr.status in ('booked', 'attended')
    join class c on c.id = tr.class_id
    left join student s on s.id = tr.student_id
    cross join sc
   where f.studio_id = p_studio and (sc.s is null or tr.class_id = any(sc.s))
   order by f.updated_at desc;
$$;

-- ════════════════════════════════════════════════════════════════════════════
-- SW-025 · Trial follow-up
-- ════════════════════════════════════════════════════════════════════════════
alter table studio add column if not exists trial_follow_up_days smallint not null default 3
  check (trial_follow_up_days between 1 and 30);
alter table trial add column if not exists follow_up_reminded_at timestamptz;

-- Trials attended, not converted, whose follow-up day has come. Looks back
-- 60 days so turning this on does not bring up last year.
create or replace function app.trials_due_follow_up(p_studio uuid, p_now timestamptz default now())
  returns table (trial_id uuid, enquiry_id uuid, child text, class_name text, attended_on date, days int,
                 recommendation text, reminded_at timestamptz, class_id uuid)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select tr.id, tr.enquiry_id,
         coalesce(coalesce(s.preferred_name, s.first_name) || ' ' || s.last_name, eq.child_name, eq.contact_name),
         c.name, (coalesce(tr.attended_at, cs.starts_at, tr.updated_at) at time zone st.timezone)::date,
         ((p_now at time zone st.timezone)::date - (coalesce(tr.attended_at, cs.starts_at, tr.updated_at) at time zone st.timezone)::date)::int,
         f.recommendation, tr.follow_up_reminded_at, tr.class_id
    from trial tr
    join studio st on st.id = tr.studio_id
    join class c on c.id = tr.class_id
    left join class_session cs on cs.id = tr.session_id
    left join student s on s.id = tr.student_id
    left join enquiry eq on eq.id = tr.enquiry_id
    left join trial_feedback f on f.trial_id = tr.id
   where tr.studio_id = p_studio and tr.deleted_at is null and tr.status = 'attended'
     and coalesce(tr.attended_at, cs.starts_at, tr.updated_at) <= p_now - make_interval(days => st.trial_follow_up_days)
     and coalesce(tr.attended_at, cs.starts_at, tr.updated_at) > p_now - interval '60 days'
     and (eq.id is null or (eq.deleted_at is null and eq.stage not in ('enrolled', 'closed_lost')))
     and not exists (select 1 from enrolment e where e.student_id = tr.student_id and e.class_id = tr.class_id
                      and e.status = 'active' and e.deleted_at is null)
   order by 5;
$$;
revoke all on function app.trials_due_follow_up(uuid, timestamptz) from public, authenticated, anon;

-- What Today shows: for the office, at their locations.
create or replace function app.trials_to_follow_up(p_studio uuid)
  returns table (trial_id uuid, enquiry_id uuid, child text, class_name text, attended_on date, days int,
                 recommendation text, reminded_at timestamptz)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with sc as (select app.office_class_scope(p_studio) s)
  select t.trial_id, t.enquiry_id, t.child, t.class_name, t.attended_on, t.days, t.recommendation, t.reminded_at
    from app.trials_due_follow_up(p_studio) t cross join sc
   where sc.s is null or t.class_id = any(sc.s);
$$;
revoke all on function app.trials_to_follow_up(uuid) from public;
grant execute on function app.trials_to_follow_up(uuid) to authenticated;

-- Once per trial: tell the office it is time to follow up.
create or replace function app.trial_follow_up_reminders(p_studio uuid, p_now timestamptz default now()) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r record; n int := 0;
begin
  for r in select * from app.trials_due_follow_up(p_studio, p_now) where reminded_at is null loop
    perform app.notify_admins(p_studio, 'trial_follow_up',
      'Follow up: ' || r.child || ', ' || r.class_name,
      'Came to a trial ' || r.days || ' day' || case when r.days = 1 then '' else 's' end || ' ago and has not joined yet.'
        || case r.recommendation when 'ready' then ' The teacher says ready to join.'
                                 when 'other_class' then ' The teacher suggests another class.'
                                 when 'not_ready' then ' The teacher says not ready yet.' else '' end,
      '/enrolment' || coalesce('?enquiry=' || r.enquiry_id, ''));
    update trial set follow_up_reminded_at = p_now where id = r.trial_id;
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function app.trial_follow_up_reminders(uuid, timestamptz) from public, authenticated, anon;
grant execute on function app.trial_follow_up_reminders(uuid, timestamptz) to service_role;

create or replace function app.set_trial_follow_up_days(p_studio uuid, p_days int) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  perform app.require_admin(p_studio);
  if p_days is null or p_days not between 1 and 30 then
    raise exception 'INVALID: choose between 1 and 30 days' using errcode = 'check_violation';
  end if;
  update studio set trial_follow_up_days = p_days where id = p_studio;
end $$;
revoke all on function app.set_trial_follow_up_days(uuid, int) from public;
grant execute on function app.set_trial_follow_up_days(uuid, int) to authenticated;

-- ════════════════════════════════════════════════════════════════════════════
-- SW-015 · Retention signals and follow-ups
-- ════════════════════════════════════════════════════════════════════════════
create table if not exists retention_follow_up (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  student_id   uuid not null references student(id) on delete cascade,
  family_id    uuid not null references family(id) on delete cascade,
  signal       text not null check (signal in ('attendance', 'not_reenrolled', 'overdue')),
  outcome      text not null check (outcome in ('called', 'emailed', 'not_needed')),
  note         text check (note is null or length(note) <= 300),
  recorded_by  uuid references user_account(id) on delete set null,
  recorded_by_name text,
  recorded_at  timestamptz not null default now()
);
create index if not exists retention_follow_up_student on retention_follow_up (student_id, signal, recorded_at desc);
create index if not exists retention_follow_up_family on retention_follow_up (family_id, signal, recorded_at desc);
-- Read and written only through the functions below.
alter table retention_follow_up enable row level security;
alter table retention_follow_up force row level security;
grant all on retention_follow_up to service_role;

create or replace function app.retention_signals(p_studio uuid)
  returns table (student_id uuid, student text, family_id uuid, family text, class_id uuid, class_name text,
                 signal text, reason text, since date, open boolean,
                 follow_up text, follow_up_note text, follow_up_by text, follow_up_at timestamptz)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare sc uuid[] := app.office_class_scope(p_studio); tz text;
begin
  if sc is not null and cardinality(sc) = 0 then return; end if;
  select timezone into tz from studio where id = p_studio;
  return query
  with active as (
    -- Children in a class now, at the caller's locations.
    select distinct e.student_id sid from enrolment e join class c on c.id = e.class_id and c.deleted_at is null
     where e.studio_id = p_studio and e.status = 'active' and e.deleted_at is null
       and (sc is null or e.class_id = any(sc))
  ),
  marks as (
    select ar.student_id sid, cs.class_id cid, cs.starts_at, ar.status,
           ar.status in ('present', 'late') came,
           row_number() over (partition by ar.student_id, cs.class_id order by cs.starts_at desc) rn
      from attendance_record ar
      join class_session cs on cs.id = ar.session_id and cs.deleted_at is null and cs.status <> 'cancelled'
      join enrolment e on e.class_id = cs.class_id and e.student_id = ar.student_id and e.status = 'active' and e.deleted_at is null
     where ar.studio_id = p_studio and ar.deleted_at is null and ar.status <> 'trial'
       and cs.starts_at < now() and cs.starts_at > now() - interval '6 months'
       and (sc is null or cs.class_id = any(sc))
  ),
  agg as (
    select m.sid, m.cid,
           count(*) filter (where m.rn <= 3)::int n3,
           count(*) filter (where m.rn <= 3 and not m.came)::int miss3,
           count(*) filter (where m.rn <= 4)::int n4,
           count(*) filter (where m.rn <= 4 and not m.came)::int miss4,
           count(*) filter (where m.rn <= 4 and m.status = 'excused')::int excused4,
           count(*) filter (where m.rn > 3)::int n_before,
           count(*) filter (where m.rn > 3 and m.came)::int came_before,
           (min(m.starts_at) filter (where m.rn <= 3 and not m.came) at time zone tz)::date first_miss
      from marks m group by m.sid, m.cid
  ),
  att as (
    select a.sid, a.cid, c.name cname,
           case when a.miss3 = 3 and a.n4 = 4 and a.miss4 = 4 then 'Missed the last 4 ' || c.name || ' classes in a row'
                when a.miss3 = 3 then 'Missed the last 3 ' || c.name || ' classes in a row'
                when a.n4 = 4 and a.miss4 > a.miss3 then 'Missed ' || a.miss4 || ' of the last 4 ' || c.name || ' classes'
                else 'Missed ' || a.miss3 || ' of the last 3 ' || c.name || ' classes' end
           || case when a.n_before >= 2 and a.miss3 < 3 then ', after coming to ' || round(100.0 * a.came_before / a.n_before) || '% before' else '' end
           || case when a.excused4 > 0 then ' (' || a.excused4 || ' reported in advance)' else '' end reason,
           a.first_miss
      from agg a join class c on c.id = a.cid
     where a.n3 = 3 and (a.miss3 = 3 or (a.miss3 >= 2 and a.n_before >= 2 and a.came_before * 4 >= a.n_before * 3))
  ),
  reen as (
    select distinct on (o.student_id) o.student_id sid, o.from_class_id cid, fc.name cname,
           case o.status
             when 'proposed' then 'Has not answered re-enrolment for ' || t.name || ' (reply by ' || to_char(r.respond_by, 'FMDD FMMon') || ')'
             when 'declined' then 'Said no to ' || t.name || ' in re-enrolment'
             else 'Did not reply to re-enrolment for ' || t.name || ', so the place was released' end reason,
           coalesce(r.opened_at, r.created_at)::date since_d
      from reenrolment_offer o
      join reenrolment_round r on r.id = o.round_id and r.status in ('open', 'closed') and r.studio_id = p_studio
      join term t on t.id = r.to_term_id
      left join class fc on fc.id = o.from_class_id
     where o.status in ('proposed', 'declined', 'released')
       and (o.status <> 'proposed' or current_date >= r.respond_by - 7)
       and o.student_id in (select active.sid from active)
       and (sc is null or o.from_class_id = any(sc))
     order by o.student_id, r.created_at desc
  ),
  nxt as (
    select t.* from term t where t.studio_id = p_studio and t.deleted_at is null
       and t.starts_on > current_date and t.starts_on <= current_date + 28
       and exists (select 1 from class c where c.term_id = t.id and c.deleted_at is null)
       and not exists (select 1 from reenrolment_round r where r.to_term_id = t.id and r.status in ('draft', 'open', 'closed', 'published'))
     order by t.starts_on limit 1
  ),
  unbooked as (
    select a.sid, null::uuid cid, null::text cname,
           'Not booked into any class for ' || n.name || ' yet (starts ' || to_char(n.starts_on, 'FMDD FMMon') || ')' reason,
           (n.starts_on - 28) since_d
      from active a cross join nxt n
     where not exists (select 1 from enrolment e join class c on c.id = e.class_id and c.term_id = n.id
                        where e.student_id = a.sid and e.status = 'active' and e.deleted_at is null)
       and a.sid not in (select reen.sid from reen)
  ),
  owed as (
    select i.family_id fid, sum(i.total_minor - i.paid_minor)::bigint amt, min(i.due_on) first_due
      from invoice i
     where i.studio_id = p_studio and i.deleted_at is null and i.status in ('issued', 'part_paid')
       and i.due_on < current_date and i.total_minor > i.paid_minor
     group by i.family_id
  ),
  sig as (
    select att.sid, att.cid, att.cname, 'attendance'::text sg, att.reason, att.first_miss since_d from att
    union all select reen.sid, reen.cid, reen.cname, 'not_reenrolled', reen.reason, reen.since_d from reen
    union all select unbooked.sid, unbooked.cid, unbooked.cname, 'not_reenrolled', unbooked.reason, unbooked.since_d from unbooked
    union all
    select s.id, null, null, 'overdue', 'The family has ' || app.gbp(o.amt) || ' overdue, since ' || to_char(o.first_due, 'FMDD FMMon'), o.first_due
      from owed o join student s on s.family_id = o.fid and s.deleted_at is null
     where s.id in (select active.sid from active)
  )
  select s.id, coalesce(s.preferred_name, s.first_name) || ' ' || s.last_name, f.id, f.name, sig.cid, sig.cname,
         sig.sg, sig.reason, sig.since_d, fu.id is null,
         fu.outcome, fu.note, fu.recorded_by_name, fu.recorded_at
    from sig
    join student s on s.id = sig.sid and s.deleted_at is null
    join family f on f.id = s.family_id
    left join lateral (
      select x.* from retention_follow_up x
       where x.signal = sig.sg and x.recorded_at >= sig.since_d
         and (case when sig.sg = 'overdue' then x.family_id = f.id else x.student_id = s.id end)
       order by x.recorded_at desc limit 1) fu on true
   order by fu.id is not null, sig.since_d desc nulls last, 2;
end $$;
revoke all on function app.retention_signals(uuid) from public;
grant execute on function app.retention_signals(uuid) to authenticated;

create or replace function app.record_retention_follow_up(p_student uuid, p_signal text, p_outcome text, p_note text default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; sc uuid[]; id_ uuid; who text;
begin
  select * into s from student where id = p_student and deleted_at is null;
  if s.id is null then raise exception 'FORBIDDEN: not the office for this child' using errcode = 'insufficient_privilege'; end if;
  sc := app.office_class_scope(s.studio_id);
  if not app.studio_writable(s.studio_id) or app.is_support_viewer(s.studio_id)
     or (sc is not null and not exists (select 1 from enrolment e where e.student_id = s.id and e.class_id = any(sc)
                                          and e.status = 'active' and e.deleted_at is null)) then
    raise exception 'FORBIDDEN: not the office for this child' using errcode = 'insufficient_privilege';
  end if;
  if p_signal is null or p_signal not in ('attendance', 'not_reenrolled', 'overdue') then
    raise exception 'INVALID: unknown signal' using errcode = 'check_violation';
  end if;
  if p_outcome is null or p_outcome not in ('called', 'emailed', 'not_needed') then
    raise exception 'INVALID: say what was done' using errcode = 'check_violation';
  end if;
  select full_name into who from user_account where id = auth.uid();
  insert into retention_follow_up (studio_id, student_id, family_id, signal, outcome, note, recorded_by, recorded_by_name)
  values (s.studio_id, s.id, s.family_id, p_signal, p_outcome, nullif(btrim(p_note), ''), auth.uid(), who)
  returning id into id_;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (s.studio_id, auth.uid(), 'create', 'student', s.id,
          format('Retention follow-up for %s %s: %s (%s)', s.first_name, s.last_name, replace(p_outcome, '_', ' '), replace(p_signal, '_', ' ')));
  return id_;
end $$;
revoke all on function app.record_retention_follow_up(uuid, text, text, text) from public;
grant execute on function app.record_retention_follow_up(uuid, text, text, text) to authenticated;

-- ════════════════════════════════════════════════════════════════════════════
-- SW-012 · The family's To do
-- ════════════════════════════════════════════════════════════════════════════
-- For one user (the weekly summary uses it without a session); app.my_actions
-- is the caller's.
create or replace function app.family_actions_for(p_user uuid)
  returns table (key text, kind text, student_id uuid, child text, activity text, title text, detail text,
                 due_on date, amount_minor bigint, href text, urgent boolean)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with g as (
    -- This user's guardian records, and what the office lets each one see.
    select gd.id gid, gd.family_id fid, gd.studio_id sid, coalesce(a.see_payments, true) pay,
           coalesce(a.see_schedule, true) sched, coalesce(a.see_medical, true) med
      from guardian gd left join guardian_access a on a.guardian_id = gd.id
     where gd.user_id = p_user and gd.deleted_at is null and app.studio_writable(gd.studio_id)
       and (p_user is distinct from auth.uid() or app.in_scope(gd.studio_id))
  ),
  kids as (
    select s.id, s.family_id, coalesce(s.preferred_name, s.first_name) nm, s.studio_id, s.is_adult, g.sched, g.med
      from student s join g on g.fid = s.family_id where s.deleted_at is null
  ),
  inv as (
    -- Invoices to the whole family or to this guardian (split billing).
    select i.*, g.gid from invoice i join g on g.fid = i.family_id and g.pay
     where i.deleted_at is null and i.status in ('issued', 'part_paid') and i.total_minor > i.paid_minor
       and (i.billed_guardian_id is null or i.billed_guardian_id = g.gid)
  ),
  inv_lines as (
    select i.id, i.number, i.due_on, (i.total_minor - i.paid_minor)::bigint owed,
           (select string_agg(distinct k.nm, ' and ') from invoice_item ii join kids k on k.id = ii.student_id
             where ii.invoice_id = i.id and ii.deleted_at is null) children,
           (select min(ii.student_id::text)::uuid from invoice_item ii where ii.invoice_id = i.id and ii.deleted_at is null
             having count(distinct ii.student_id) = 1) one_child,
           (select string_agg(x.what, '; ' order by x.what) from (
              select distinct case when ii.kind = 'exam_fee' and ii.description !~* 'exam' then 'Exam fee: '
                                   when ii.kind = 'costume' and ii.description !~* 'costume' then 'Costume: '
                                   when ii.kind = 'show_fee' and ii.description !~* 'show' then 'Show fee: '
                                   else '' end || ii.description what
                from invoice_item ii where ii.invoice_id = i.id and ii.deleted_at is null) x) what,
           (select bool_and(ii.kind = 'exam_fee') from invoice_item ii where ii.invoice_id = i.id and ii.deleted_at is null) exam
      from inv i
  )
  select 'pay-' || l.id, case when l.exam then 'exam_fee' else 'payment' end, l.one_child, l.children,
         coalesce(l.what, 'Invoice ' || l.number),
         'Pay ' || app.gbp(l.owed) || coalesce(' for ' || l.what, ''),
         l.number || case when l.due_on < current_date then ' · overdue since ' || to_char(l.due_on, 'FMDD FMMon')
                          when l.due_on is not null then ' · due ' || to_char(l.due_on, 'FMDD FMMon') else '' end,
         l.due_on, l.owed, '/family/payments', coalesce(l.due_on < current_date, false)
    from inv_lines l
  union all
  -- Consent nobody in the family has answered yet.
  select 'consent-' || k.id, 'consent', k.id, k.nm, string_agg(lower(coalesce(cl.label, (app.default_consent_label(x.kind)).label)), ', ' order by x.ord),
         'Answer ' || string_agg(lower(coalesce(cl.label, (app.default_consent_label(x.kind)).label)), ', ' order by x.ord)
           || ' consent',
         'Say yes or no, so teachers know before photos or filming', null, null,
         '/family/children#child-' || k.id, false
    from kids k
    cross join lateral unnest(app.consent_kinds()) with ordinality x(kind, ord)
    left join consent_label cl on cl.studio_id = k.studio_id and cl.kind = x.kind
   where not k.is_adult and (select e.granted from app.consent_effective(k.id, x.kind) e) is null
   group by k.id, k.nm
  union all
  -- Event and exam invitations to answer.
  select 'invite-' || p.id, 'invitation', k.id, k.nm, e.title,
         'Reply to the invitation: ' || e.title,
         to_char(e.starts_at at time zone st.timezone, 'FMDy FMDD FMMon')
           || coalesce(' · reply by ' || to_char(e.entries_close_on, 'FMDD FMMon'), ''),
         coalesce(e.entries_close_on, (e.starts_at at time zone st.timezone)::date), null,
         '/family/events', coalesce(e.entries_close_on <= current_date + 2, false)
    from kids k join event_participant p on p.student_id = k.id and p.status = 'invited' and p.deleted_at is null
    join studio_event e on e.id = p.event_id and e.deleted_at is null and e.status = 'published' and e.starts_at >= now()
    join studio st on st.id = e.studio_id
   where k.sched
  union all
  -- Costume sizes still to give.
  select 'costume-' || ci.id || '-' || k.id, 'costume', k.id, k.nm, e.title,
         'Choose a costume size: ' || ci.name,
         e.title || ' · ' || to_char(e.starts_at at time zone st.timezone, 'FMDy FMDD FMMon'),
         (e.starts_at at time zone st.timezone)::date, null, '/family/events', false
    from kids k join costume_order co on co.student_id = k.id and co.size is null and co.status = 'needed'
    join costume_item ci on ci.id = co.item_id and ci.deleted_at is null
    join studio_event e on e.id = ci.event_id and e.deleted_at is null and e.starts_at >= now()
    join studio st on st.id = e.studio_id
   where k.sched
  union all
  -- Next term's class to confirm (re-enrolment, 0066).
  select 'reenrol-' || o.id, 'reenrolment', k.id, k.nm, coalesce(c.name, fc.name),
         'Confirm ' || t.name || ': ' || coalesce(c.name, 'choose a class'),
         'Reply by ' || to_char(r.respond_by, 'FMDy FMDD FMMon'), r.respond_by, null,
         '/family#reenrol-h', r.respond_by <= current_date + 2
    from kids k join reenrolment_offer o on o.student_id = k.id and o.status = 'proposed'
    join reenrolment_round r on r.id = o.round_id and r.status = 'open'
    join term t on t.id = r.to_term_id
    left join class c on c.id = o.class_id
    left join class fc on fc.id = o.from_class_id
   where k.sched
  union all
  -- Make-up classes to book (0048).
  select 'makeup-' || mo.id, 'makeup', k.id, k.nm, c.name,
         'Book a make-up class for ' || c.name,
         'For ' || to_char(cs.starts_at at time zone st.timezone, 'FMDy FMDD FMMon')
           || case when mo.reason = 'cancelled' then ' (cancelled)' else ' (absence)' end
           || ' · book by ' || to_char(mo.expires_on, 'FMDD FMMon'),
         mo.expires_on, null, '/family#makeup-h', mo.expires_on <= current_date + 2
    from kids k join makeup_offer mo on mo.student_id = k.id and mo.status = 'open' and mo.expires_on >= current_date
    join class_session cs on cs.id = mo.from_session_id
    join class c on c.id = cs.class_id
    join studio st on st.id = c.studio_id
   where k.sched
  union all
  -- Emergency contact missing.
  select 'contact-' || k.id, 'form', k.id, k.nm, 'Emergency contact',
         'Add an emergency contact',
         'The studio needs someone to call if you cannot be reached', null, null,
         '/family/children#child-' || k.id, true
    from kids k
   where k.med and not exists (select 1 from emergency_contact ec where ec.student_id = k.id and ec.deleted_at is null)
     and exists (select 1 from enrolment e where e.student_id = k.id and e.status = 'active' and e.deleted_at is null)
  union all
  -- Medical details not checked for a year.
  select 'medical-' || k.id, 'form', k.id, k.nm, 'Medical details',
         'Check medical details',
         'Last checked ' || to_char(m.updated_at, 'FMDD FMMon YYYY') || '. Allergies, conditions and medication still right?',
         null, null, '/family/children#child-' || k.id, false
    from kids k join medical_record m on m.student_id = k.id and m.deleted_at is null
   where k.med and m.updated_at < now() - interval '12 months'
     and exists (select 1 from enrolment e where e.student_id = k.id and e.status = 'active' and e.deleted_at is null)
$$;
revoke all on function app.family_actions_for(uuid) from public, authenticated, anon;

create or replace function app.my_actions()
  returns table (key text, kind text, student_id uuid, child text, activity text, title text, detail text,
                 due_on date, amount_minor bigint, href text, urgent boolean)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select a.* from app.family_actions_for(auth.uid()) a where auth.uid() is not null
   order by a.urgent desc, a.due_on nulls last, a.child, a.title
$$;
revoke all on function app.my_actions() from public;
grant execute on function app.my_actions() to authenticated;

-- ── 0081_term_preview_readiness_weekly.sql ────────────────────────────────
-- ============================================================================
-- 0081 · Term transition preview, event readiness, the weekly family summary
--        (round 6 panel: SW-016, SW-023, SW-021), and app.tick_actions
-- ----------------------------------------------------------------------------
-- SW-016 · Before "Start next term" (app.copy_classes, 0025) the office sees
--   what will happen: each class and its places next term, who would not
--   fit, rooms and teachers booked twice, each family's term fees before and
--   after, re-enrolment replies still missing (0066), and what stays exactly
--   as it is. The preview reads only; copying never touches the old term.
--
-- SW-023 · Event readiness. Per dancer on a show or event: consent given,
--   fee paid, costume size, rehearsals attended, a chaperone, and a licence
--   where one is needed. The office sees everyone; a family sees only their
--   own children.
--
-- SW-021 · Weekly family summary. As well as the daily digest (0041), a
--   family can choose one email a week, on the day they pick, at 5pm: the
--   coming week across their children (classes, shows and rehearsals,
--   deadlines, money due). app.my_week_summary() shows the same lines in the
--   app.
--
-- app.tick_actions(p_studio) runs the scheduled parts of this stream (trial
-- follow-up reminders, 0080; weekly summaries). It is not yet called by
-- app.tick: the lead wires it in at merge time.
-- ============================================================================

-- ════════════════════════════════════════════════════════════════════════════
-- SW-016 · Term transition preview
-- ════════════════════════════════════════════════════════════════════════════
-- A class's term fee: its price for a termly or one-off class, the monthly
-- price for each month the term touches.
create or replace function app.term_fee(p_price int, p_pricing pricing_model, p_term uuid) returns bigint
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select case p_pricing
           when 'monthly' then coalesce(p_price, 0)::bigint * (select (extract(year from age(date_trunc('month', t.ends_on), date_trunc('month', t.starts_on))) * 12
                                                                      + extract(month from age(date_trunc('month', t.ends_on), date_trunc('month', t.starts_on))) + 1)::int
                                                                 from term t where t.id = p_term)
           when 'drop_in' then 0
           else coalesce(p_price, 0)::bigint end
$$;
revoke all on function app.term_fee(int, pricing_model, uuid) from public, authenticated, anon;

create or replace function app.term_transition_preview(p_classes uuid[], p_term uuid, p_reenrol boolean default true)
  returns jsonb
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare t term; from_term uuid; res jsonb;
begin
  select * into t from term where id = p_term and deleted_at is null;
  if t.id is null then raise exception 'INVALID: no such term' using errcode = 'check_violation'; end if;
  perform app.require_admin(t.studio_id);
  if exists (select 1 from class c where c.id = any(p_classes) and c.studio_id <> t.studio_id) then
    raise exception 'FORBIDDEN: that class belongs to another school' using errcode = 'insufficient_privilege';
  end if;
  select min(c.term_id::text)::uuid into from_term from class c where c.id = any(p_classes) and c.deleted_at is null;

  with src as (
    select c.*, (c.term_id <> p_term and exists (select 1 from class x where x.copied_from = c.id and x.term_id = p_term and x.deleted_at is null)) skipped
      from class c where c.id = any(p_classes) and c.deleted_at is null
  ),
  roll as (
    -- Who comes with each class, longest-standing first, as copy_classes takes them.
    select s.id cid, e.student_id, st.family_id, coalesce(e.price_minor, s.price_minor) price,
           coalesce(st.preferred_name, st.first_name) || ' ' || st.last_name nm,
           row_number() over (partition by s.id order by e.started_on, e.created_at) n
      from src s join enrolment e on e.class_id = s.id and e.status = 'active' and e.deleted_at is null
      join student st on st.id = e.student_id and st.deleted_at is null
     where p_reenrol and s.term_id <> p_term and not s.skipped
  ),
  incoming as (
    -- The classes next term will have: those already there, and those being copied in.
    select c.id, c.name, c.day_of_week, c.start_time, c.duration_min, c.room_id, c.teacher_id, c.assistant_id, false copied
      from class c where c.term_id = p_term and c.deleted_at is null
    union all
    select s.id, s.name, s.day_of_week, s.start_time, s.duration_min, s.room_id, s.teacher_id, s.assistant_id, true
      from src s where not s.skipped
  ),
  rooms as (
    select a.name a_name, b.name b_name, r.name || coalesce(' · ' || l.name, '') room, a.day_of_week dow,
           greatest(a.start_time, b.start_time) at_time
      from incoming a join incoming b on a.room_id = b.room_id and a.day_of_week = b.day_of_week and (a.copied or b.copied)
       and (a.id::text < b.id::text) and a.start_time < b.start_time + make_interval(mins => b.duration_min)
       and b.start_time < a.start_time + make_interval(mins => a.duration_min)
      join room r on r.id = a.room_id left join location l on l.id = r.location_id
  ),
  staff as (
    select x.a_name, x.b_name, sm.display_name teacher, x.dow, x.at_time from (
      select a.name a_name, b.name b_name, ta.tid, a.day_of_week dow, greatest(a.start_time, b.start_time) at_time
        from incoming a cross join lateral (values (a.teacher_id), (a.assistant_id)) ta(tid)
        join incoming b on a.day_of_week = b.day_of_week and (a.copied or b.copied) and a.id::text < b.id::text
         and ta.tid in (b.teacher_id, b.assistant_id)
         and a.start_time < b.start_time + make_interval(mins => b.duration_min)
         and b.start_time < a.start_time + make_interval(mins => a.duration_min)
       where ta.tid is not null) x
      join staff_member sm on sm.id = x.tid
  ),
  fam_old as (
    select st.family_id fid, sum(app.term_fee(coalesce(e.price_minor, c.price_minor), c.pricing, c.term_id)) amt
      from enrolment e join class c on c.id = e.class_id and c.deleted_at is null and c.term_id = from_term
      join student st on st.id = e.student_id and st.deleted_at is null
     where e.status = 'active' and e.deleted_at is null
     group by st.family_id
  ),
  fam_new as (
    select q.fid, sum(q.amt) amt from (
      select st.family_id fid, app.term_fee(coalesce(e.price_minor, c.price_minor), c.pricing, p_term) amt
        from enrolment e join class c on c.id = e.class_id and c.deleted_at is null and c.term_id = p_term
        join student st on st.id = e.student_id and st.deleted_at is null
       where e.status = 'active' and e.deleted_at is null
      union all
      select r.family_id, app.term_fee(r.price, s.pricing, p_term)
        from roll r join src s on s.id = r.cid where r.n <= s.capacity
         and not exists (select 1 from enrolment e join class c on c.id = e.class_id and c.copied_from = s.id and c.term_id = p_term
                          where e.student_id = r.student_id and e.status = 'active' and e.deleted_at is null)) q
     group by q.fid
  ),
  fees as (
    select f.id, f.name, coalesce(o.amt, 0) old_minor, coalesce(n.amt, 0) new_minor
      from family f left join fam_old o on o.fid = f.id left join fam_new n on n.fid = f.id
     where f.studio_id = t.studio_id and f.deleted_at is null and (o.fid is not null or n.fid is not null)
  ),
  waiting as (
    select coalesce(st.preferred_name, st.first_name) || ' ' || st.last_name child, coalesce(c.name, fc.name) class_name, r.respond_by, r.status round_status
      from reenrolment_round r join reenrolment_offer o on o.round_id = r.id and o.status = 'proposed'
      join student st on st.id = o.student_id and st.deleted_at is null
      left join class c on c.id = o.class_id left join class fc on fc.id = o.from_class_id
     where r.to_term_id = p_term and r.status in ('draft', 'open', 'closed')
  )
  select jsonb_build_object(
    'term', jsonb_build_object('id', t.id, 'name', t.name, 'starts_on', t.starts_on, 'ends_on', t.ends_on),
    'classes', coalesce((select jsonb_agg(jsonb_build_object(
        'id', s.id, 'name', s.name, 'day_of_week', s.day_of_week, 'start_time', to_char(s.start_time, 'HH24:MI'),
        'capacity', s.capacity, 'skipped', s.skipped,
        'carried', (select count(*) from roll r where r.cid = s.id and r.n <= s.capacity),
        'not_fitted', coalesce((select jsonb_agg(r.nm order by r.n) from roll r where r.cid = s.id and r.n > s.capacity), '[]'::jsonb),
        'price_minor', s.price_minor, 'pricing', s.pricing)
        order by s.day_of_week, s.start_time, s.name) from src s), '[]'::jsonb),
    'room_clashes', coalesce((select jsonb_agg(jsonb_build_object('a', r.a_name, 'b', r.b_name, 'room', r.room,
        'day_of_week', r.dow, 'at', to_char(r.at_time, 'HH24:MI'))) from rooms r), '[]'::jsonb),
    'teacher_clashes', coalesce((select jsonb_agg(jsonb_build_object('a', x.a_name, 'b', x.b_name, 'teacher', x.teacher,
        'day_of_week', x.dow, 'at', to_char(x.at_time, 'HH24:MI'))) from staff x), '[]'::jsonb),
    'fees', coalesce((select jsonb_agg(jsonb_build_object('family_id', f.id, 'family', f.name,
        'old_minor', f.old_minor, 'new_minor', f.new_minor) order by abs(f.new_minor - f.old_minor) desc, f.name)
        from fees f where f.old_minor <> f.new_minor), '[]'::jsonb),
    'fees_unchanged', (select count(*) from fees f where f.old_minor = f.new_minor),
    'unanswered', coalesce((select jsonb_agg(jsonb_build_object('child', w.child, 'class', w.class_name,
        'respond_by', w.respond_by, 'round_status', w.round_status) order by w.child) from waiting w), '[]'::jsonb),
    'kept', jsonb_build_object(
        'registers', (select count(*) from attendance_record ar join class_session cs on cs.id = ar.session_id
                       join class c on c.id = cs.class_id where c.term_id = from_term and ar.deleted_at is null),
        'enrolments', (select count(*) from enrolment e join class c on c.id = e.class_id where c.term_id = from_term and e.deleted_at is null),
        'invoices', (select count(*) from invoice i where i.term_id = from_term and i.deleted_at is null),
        'feedback', (select count(*) from feedback_note fn where fn.studio_id = t.studio_id and fn.deleted_at is null))
  ) into res;
  return res;
end $$;
revoke all on function app.term_transition_preview(uuid[], uuid, boolean) from public;
grant execute on function app.term_transition_preview(uuid[], uuid, boolean) to authenticated;

-- ════════════════════════════════════════════════════════════════════════════
-- SW-023 · Event readiness
-- ════════════════════════════════════════════════════════════════════════════
create or replace function app.event_readiness(p_event uuid)
  returns table (student_id uuid, student text, class_name text,
                 consent_ok boolean, consent text, fee text, costume text, costume_detail text,
                 rehearsals_held int, rehearsals_attended int, chaperone_ok boolean, chaperone text,
                 licence text, ready boolean, missing text[])
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare ev studio_event; sc uuid[]; mine boolean := false;
begin
  select * into ev from studio_event where id = p_event and deleted_at is null;
  if ev.id is null then return; end if;
  sc := app.office_class_scope(ev.studio_id);
  if sc is not null and cardinality(sc) = 0 then
    mine := true;     -- a family: their own children only
  end if;
  return query
  with dancers as (
    select p.student_id sid, coalesce(s.preferred_name, s.first_name) || ' ' || s.last_name nm
      from event_participant p join student s on s.id = p.student_id and s.deleted_at is null
     where p.event_id = ev.id and p.status = 'confirmed' and p.deleted_at is null
       and (not mine or p.student_id in (select app.guardian_student_ids()))
       and (mine or sc is null or p.student_id in (select app.admin_scope_student_ids()))
  ),
  routines as (
    select d.sid, r.id rid from dancers d join routine_dancer rd on rd.student_id = d.sid
      join event_routine r on r.id = rd.routine_id and r.event_id = ev.id and r.deleted_at is null
  ),
  reh as (
    select r.id from studio_event r where r.parent_event_id = ev.id and r.deleted_at is null and r.status <> 'cancelled' and r.starts_at < now()
  ),
  x as (
    select d.sid, d.nm,
           (select string_agg(distinct c.name, ', ') from enrolment e join class c on c.id = e.class_id
             where e.student_id = d.sid and e.status = 'active' and e.deleted_at is null
               and c.id in (select r.class_id from event_routine r where r.event_id = ev.id and r.deleted_at is null)) cls,
           (select e.granted from app.consent_effective(d.sid, 'photography') e) photo,
           (select e.disputed from app.consent_effective(d.sid, 'photography') e) photo_d,
           (select e.granted from app.consent_effective(d.sid, 'video') e) video,
           (select e.disputed from app.consent_effective(d.sid, 'video') e) video_d,
           case
             when exists (select 1 from exam_session xs where xs.event_id = ev.id and xs.deleted_at is null) then
               coalesce((select app.exam_fee_state(en.fee_minor, i.status, i.id is not null)
                           from exam_session xs join exam_entry en on en.session_id = xs.id and en.student_id = d.sid and en.status <> 'withdrawn'
                           left join invoice i on i.id = en.invoice_id and i.deleted_at is null
                          where xs.event_id = ev.id limit 1), 'none')
             when coalesce(ev.cost_minor, 0) = 0 then 'none'
             else coalesce((select case i.status when 'paid' then 'paid' when 'part_paid' then 'part_paid' else 'unpaid' end
                              from invoice_item ii join invoice i on i.id = ii.invoice_id and i.deleted_at is null
                             where ii.event_id = ev.id and ii.student_id = d.sid and ii.deleted_at is null
                               and i.status not in ('void', 'refunded', 'draft')
                             order by i.status = 'paid' desc limit 1), 'unbilled') end fee,
           (select count(*)::int from costume_item ci where ci.event_id = ev.id and ci.deleted_at is null
              and (ci.routine_id is null or ci.routine_id in (select rid from routines r where r.sid = d.sid))) items,
           (select count(*)::int from costume_item ci join costume_order co on co.item_id = ci.id and co.student_id = d.sid
             where ci.event_id = ev.id and ci.deleted_at is null and co.size is not null
               and (ci.routine_id is null or ci.routine_id in (select rid from routines r where r.sid = d.sid))) sized,
           (select string_agg(ci.name || ': ' || coalesce(co.size, 'size not given'), ', ' order by ci.name)
              from costume_item ci left join costume_order co on co.item_id = ci.id and co.student_id = d.sid
             where ci.event_id = ev.id and ci.deleted_at is null
               and (ci.routine_id is null or ci.routine_id in (select rid from routines r where r.sid = d.sid))) cos_detail,
           (select count(*)::int from reh) held,
           (select count(*)::int from rehearsal_attendance ra where ra.student_id = d.sid and ra.rehearsal_id in (select id from reh)
              and ra.status in ('present', 'late')) came,
           (select bool_and(coalesce((select count(*) from event_helper_signup su where su.slot_id = sl.id), 0) >= sl.needed)
              from event_helper_slot sl where sl.event_id = ev.id and sl.deleted_at is null and sl.role ~* 'chaperon'
               and (sl.routine_id is null or sl.routine_id in (select rid from routines r where r.sid = d.sid))) slot_ok,
           (select string_agg(distinct su.name, ', ') from event_helper_slot sl join event_helper_signup su on su.slot_id = sl.id
             where sl.event_id = ev.id and sl.deleted_at is null and sl.role ~* 'chaperon'
               and (sl.routine_id is null or sl.routine_id in (select rid from routines r where r.sid = d.sid))) slot_names,
           (select string_agg(ch.name, ', ' order by ch.name) from event_chaperone ch where ch.event_id = ev.id and ch.deleted_at is null and ch.checked) checked_names,
           (select pl.needed || ':' || pl.status from performer_licence pl where pl.event_id = ev.id and pl.student_id = d.sid) lic,
           -- Shows and competitions need a chaperone; anything else only if the office has planned one.
           (ev.kind in ('show', 'competition')
             or exists (select 1 from event_helper_slot sl where sl.event_id = ev.id and sl.deleted_at is null and sl.role ~* 'chaperon')
             or exists (select 1 from event_chaperone ch where ch.event_id = ev.id and ch.deleted_at is null)) needs_ch
      from dancers d
  ),
  y as (
    select x.*,
           (x.photo is not null and x.video is not null and not coalesce(x.photo_d, false) and not coalesce(x.video_d, false)) c_ok,
           (not x.needs_ch or coalesce(x.slot_ok, x.checked_names is not null)) ch_ok,
           case when x.items = 0 then 'none' when x.sized >= x.items then 'set' else 'missing' end cos,
           case when x.lic is null or x.lic like 'not_needed:%' then 'not_needed'
                when x.lic like 'unknown:%' then 'unknown'
                when x.lic like '%:issued' then 'issued' else 'needed' end li
      from x
  )
  select y.sid, y.nm, y.cls, y.c_ok,
         'Photos ' || case when y.photo_d then 'disputed' when y.photo then 'yes' when y.photo is false then 'no' else 'not answered' end
           || ' · Video ' || case when y.video_d then 'disputed' when y.video then 'yes' when y.video is false then 'no' else 'not answered' end,
         y.fee, y.cos, y.cos_detail, y.held, y.came, y.ch_ok,
         case when not y.needs_ch then 'Not needed'
              -- A family is told whether one is arranged, not who.
              when mine then case when y.ch_ok then 'Arranged' else 'Not arranged yet' end
              when y.slot_names is not null then y.slot_names
              when y.slot_ok is not null then 'Chaperone place not filled'
              when y.checked_names is not null then y.checked_names
              else 'No checked chaperone yet' end,
         y.li,
         y.c_ok and y.fee in ('none', 'paid') and y.cos <> 'missing' and y.ch_ok and y.li <> 'needed',
         array_remove(array[
           case when not y.c_ok then 'consent' end,
           case when y.fee not in ('none', 'paid') then 'fee' end,
           case when y.cos = 'missing' then 'costume' end,
           case when not y.ch_ok then 'chaperone' end,
           case when y.li = 'needed' then 'licence' end], null)
    from y order by 14, 2;
end $$;
revoke all on function app.event_readiness(uuid) from public;
grant execute on function app.event_readiness(uuid) to authenticated;

-- A family's own children, on every show or event ahead they are dancing in.
create or replace function app.my_event_readiness()
  returns table (event_id uuid, event_title text, starts_at timestamptz, student_id uuid, student text,
                 consent_ok boolean, consent text, fee text, costume text, costume_detail text,
                 rehearsals_held int, rehearsals_attended int, chaperone_ok boolean, chaperone text,
                 licence text, ready boolean, missing text[])
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select e.id, e.title, e.starts_at, r.student_id, r.student, r.consent_ok, r.consent, r.fee, r.costume, r.costume_detail,
         r.rehearsals_held, r.rehearsals_attended, r.chaperone_ok, r.chaperone, r.licence, r.ready, r.missing
    from studio_event e
    cross join lateral app.event_readiness(e.id) r
   where e.deleted_at is null and e.status = 'published' and e.parent_event_id is null and e.starts_at >= now()
     and e.kind in ('show', 'competition', 'workshop', 'exam')
     and e.id in (select p.event_id from event_participant p where p.student_id in (select app.guardian_student_ids())
                   and p.status = 'confirmed' and p.deleted_at is null)
     and r.student_id in (select app.guardian_student_ids())
   order by e.starts_at, r.student
$$;
revoke all on function app.my_event_readiness() from public;
grant execute on function app.my_event_readiness() to authenticated;

-- ════════════════════════════════════════════════════════════════════════════
-- SW-021 · Weekly family summary
-- ════════════════════════════════════════════════════════════════════════════
alter table user_account add column if not exists weekly_summary boolean not null default false;
alter table user_account add column if not exists weekly_summary_dow smallint not null default 0
  check (weekly_summary_dow between 0 and 6);                                       -- 0 = Sunday
alter table user_account add column if not exists last_weekly_at timestamptz;

create or replace function app.set_weekly_summary(p_on boolean, p_dow int default 0) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if auth.uid() is null then raise exception 'FORBIDDEN: sign in first' using errcode = 'insufficient_privilege'; end if;
  if p_dow is null or p_dow not between 0 and 6 then raise exception 'INVALID: choose a day' using errcode = 'check_violation'; end if;
  update user_account set weekly_summary = coalesce(p_on, false), weekly_summary_dow = p_dow where id = auth.uid();
end $$;
revoke all on function app.set_weekly_summary(boolean, int) from public;
grant execute on function app.set_weekly_summary(boolean, int) to authenticated;

-- The week from p_from for one person's children: one line each, in sections.
create or replace function app.family_week_summary(p_user uuid, p_from date)
  returns table (section text, ord int, child text, line text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with g as (
    select gd.id gid, gd.family_id fid, gd.studio_id sid, coalesce(a.see_schedule, true) sched, coalesce(a.see_payments, true) pay
      from guardian gd left join guardian_access a on a.guardian_id = gd.id
     where gd.user_id = p_user and gd.deleted_at is null and app.studio_writable(gd.studio_id)
  ),
  kids as (
    select s.id, coalesce(s.preferred_name, s.first_name) nm from student s join g on g.fid = s.family_id and g.sched
     where s.deleted_at is null
  ),
  win as (select p_from d0, p_from + 7 d1)
  select 'Classes', 1, k.nm,
         string_agg(c.name || ' ' || to_char(cs.starts_at at time zone st.timezone, 'FMDy HH24:MI')
                    || case when cs.status = 'cancelled' then ' (cancelled)' else '' end, ', ' order by cs.starts_at)
    from kids k join enrolment e on e.student_id = k.id and e.status = 'active' and e.deleted_at is null
    join class c on c.id = e.class_id and c.deleted_at is null
    join class_session cs on cs.class_id = c.id and cs.deleted_at is null
    join studio st on st.id = c.studio_id, win
   where (cs.starts_at at time zone st.timezone)::date >= win.d0 and (cs.starts_at at time zone st.timezone)::date < win.d1
   group by k.nm
  union all
  select 'Shows and events', 2, k.nm,
         ev.title || ', ' || to_char(ev.starts_at at time zone st.timezone, 'FMDy FMDD FMMon HH24:MI') || coalesce(' at ' || ev.venue, '')
    from kids k join event_participant p on p.student_id = k.id and p.status = 'confirmed' and p.deleted_at is null
    join studio_event top on top.id = p.event_id and top.deleted_at is null
    join studio_event ev on (ev.id = top.id or ev.parent_event_id = top.id) and ev.deleted_at is null and ev.status = 'published'
    join studio st on st.id = ev.studio_id, win
   where (ev.starts_at at time zone st.timezone)::date >= win.d0 and (ev.starts_at at time zone st.timezone)::date < win.d1
  union all
  select 'To do', 3, a.child, a.title || coalesce(' (' || case when a.due_on < p_from then 'overdue' else 'by ' || to_char(a.due_on, 'FMDy FMDD FMMon') end || ')', '')
    from app.family_actions_for(p_user) a, win
   where a.kind not in ('payment', 'exam_fee') and (a.due_on is null or a.due_on < win.d1)
  union all
  select 'Money', 4, a.child, a.title || ' · ' || a.detail
    from app.family_actions_for(p_user) a, win
   where a.kind in ('payment', 'exam_fee') and (a.due_on is null or a.due_on < win.d1)
  order by 2, 3, 4
$$;
revoke all on function app.family_week_summary(uuid, date) from public, authenticated, anon;

-- In the app: the week ahead, as the email would put it.
create or replace function app.my_week_summary()
  returns table (section text, ord int, child text, line text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select * from app.family_week_summary(auth.uid(), current_date) where auth.uid() is not null
$$;
revoke all on function app.my_week_summary() from public;
grant execute on function app.my_week_summary() to authenticated;

-- One email per person per school on their chosen day, from 5pm school time.
create or replace function app.send_weekly_summaries(p_studio uuid, p_now timestamptz default now()) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare st studio; u record; body text; local_now timestamp; n int := 0;
begin
  select * into st from studio where id = p_studio and deleted_at is null;
  if st.id is null then return 0; end if;
  local_now := p_now at time zone st.timezone;
  if local_now::time < time '17:00' then return 0; end if;
  for u in select distinct ua.id, ua.full_name, ua.email
             from user_account ua join guardian g on g.user_id = ua.id and g.studio_id = p_studio and g.deleted_at is null
            where ua.weekly_summary and ua.deleted_at is null and coalesce(ua.email, '') ~ '@'
              and ua.weekly_summary_dow = extract(dow from local_now)::int
              and coalesce((ua.last_weekly_at at time zone st.timezone)::date, date '2000-01-01') < local_now::date loop
    select string_agg(x.block, E'\n\n' order by x.ord) into body from (
      select s.ord, s.section || E'\n' || string_agg('• ' || coalesce(s.child || ': ', '') || s.line, E'\n' order by s.child, s.line) block
        from app.family_week_summary(u.id, local_now::date + 1) s group by s.ord, s.section) x;
    update user_account set last_weekly_at = p_now where id = u.id;
    continue when body is null;
    insert into outbound_message (studio_id, channel, to_name, to_address, subject, body, user_id, not_before)
    values (p_studio, 'email', u.full_name, u.email, st.name || ': your week ahead',
            'Here is the week ahead, from ' || to_char(local_now::date + 1, 'FMDay FMDD FMMonth') || E':\n\n' || body
              || E'\n\nOpen Swayvo to see more. You chose a weekly summary; change this in your notification settings.',
            u.id, app.after_quiet(u.id, p_studio, p_now));
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function app.send_weekly_summaries(uuid, timestamptz) from public, authenticated, anon;
grant execute on function app.send_weekly_summaries(uuid, timestamptz) to service_role;

-- ════════════════════════════════════════════════════════════════════════════
-- The scheduled parts of this stream, for one school
-- ════════════════════════════════════════════════════════════════════════════
create or replace function app.tick_actions(p_studio uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare n int := 0;
begin
  begin
    n := n + coalesce(app.trial_follow_up_reminders(p_studio), 0);
  exception when others then null;   -- one job's failure must not stop the other
  end;
  begin
    n := n + coalesce(app.send_weekly_summaries(p_studio), 0);
  exception when others then null;
  end;
  return n;
end $$;
revoke all on function app.tick_actions(uuid) from public, authenticated, anon;
grant execute on function app.tick_actions(uuid) to service_role;

-- ── 0082_school_profile.sql ───────────────────────────────────────────────
-- ============================================================================
-- 0082 · School profile, simpler mode, the getting-started checklist and
--        adoption counts (SW-013, SW-028, SW-027)
-- ----------------------------------------------------------------------------
-- SW-013 / SW-028  A school says how big it is (small, growing, large or
--   multi-site) and whether it does exams, shows or competitions. Small and
--   growing schools start in simpler mode: the screens keep everything, but
--   advanced tools (other sites, billing runs and discount rules,
--   automations, the Xero file, legal holds and the like) wait behind
--   "Show advanced settings". Nothing is deleted or switched off; simpler
--   mode only changes what is shown first. Safeguarding basics are never
--   hidden.
--
--   The getting-started checklist is seven facts the database can check:
--   school profile chosen, classes added, families in, payment instructions
--   set, safeguarding lead named, first register taken, parents invited. It
--   is computed, never typed, so it cannot drift. The first time each fact
--   becomes true is kept in setup_milestone, so the platform team can see
--   how long schools take to get going (extends 0036's activation view).
--
-- SW-027  Product adoption: per school, per week, how much each part of the
--   product was used — registers taken, feedback published, invoices sent,
--   messages, families active, bookings. Counted from records the school
--   already has; no one is tracked, no names or ids leave, and nothing goes
--   to a third party. The platform sees every school; a school's office sees
--   only its own.
--
-- app.tick_setup(p_studio) records milestones for one school; the lead wires
-- it into app.tick.
-- ============================================================================

alter table studio add column school_size text check (school_size in ('small', 'growing', 'large'));
alter table studio add column school_offers text[] not null default '{}'
  check (school_offers <@ array['exams', 'shows', 'competitions']::text[]);
alter table studio add column simple_mode boolean not null default false;

-- ── Profile ────────────────────────────────────────────────────────────────
create or replace function app.set_school_profile(p_size text, p_offers text[], p_simple boolean default null)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; offers text[];
begin
  select id into sid from studio where deleted_at is null and app.is_admin(id) and app.in_scope(id) limit 1;
  if sid is null then
    raise exception 'FORBIDDEN: only the school office can change this' using errcode = 'insufficient_privilege';
  end if;
  if not app.studio_writable(sid) then
    raise exception 'FORBIDDEN: this school is read-only' using errcode = 'insufficient_privilege';
  end if;
  if p_size is null or p_size not in ('small', 'growing', 'large') then
    raise exception 'INVALID: choose small, growing or large' using errcode = 'check_violation';
  end if;
  select coalesce(array_agg(distinct o order by o), '{}') into offers
    from unnest(coalesce(p_offers, '{}')) o where o in ('exams', 'shows', 'competitions');
  update studio set school_size = p_size, school_offers = offers,
         simple_mode = coalesce(p_simple, p_size <> 'large'), updated_at = now()
   where id = sid;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'update', 'studio', sid,
          'School profile: ' || p_size || case when cardinality(offers) > 0 then ', with ' || array_to_string(offers, ', ') else '' end
          || case when coalesce(p_simple, p_size <> 'large') then '; simpler mode on' else '; all settings shown' end);
end $$;

-- Starting a school online, saying what kind it is at the same time.
create or replace function app.start_school_profile(p_name text, p_owner_name text, p_owner_email text,
                                                    p_size text default null, p_offers text[] default '{}')
  returns table (studio_id uuid, invitation_token text, trial_ends_on date)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare r record;
begin
  if p_size is not null and p_size not in ('small', 'growing', 'large') then
    raise exception 'INVALID: choose small, growing or large' using errcode = 'check_violation';
  end if;
  select * into r from app.start_school(p_name, p_owner_name, p_owner_email);
  if p_size is not null then
    update studio set school_size = p_size,
           school_offers = (select coalesce(array_agg(distinct o order by o), '{}') from unnest(coalesce(p_offers, '{}')) o
                             where o in ('exams', 'shows', 'competitions')),
           simple_mode = p_size <> 'large'
     where id = r.studio_id;
  end if;
  return query select r.studio_id, r.invitation_token, r.trial_ends_on;
end $$;

-- ── Getting-started checklist ──────────────────────────────────────────────
create table setup_milestone (
  studio_id uuid not null references studio(id) on delete cascade,
  key       text not null,
  done_at   timestamptz not null default now(),
  primary key (studio_id, key)
);
-- Read and written only through the functions below.
alter table setup_milestone enable row level security; alter table setup_milestone force row level security;
grant select, insert, update, delete on setup_milestone to service_role;

create or replace function app.setup_facts(p_studio uuid)
  returns table (key text, sort int, label text, hint text, href text, n int)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select * from (values
    ('profile', 1, 'Say what kind of school you are', 'Size, and whether you do exams, shows or competitions. It decides what Swayvo shows first.', '/studio',
       (select (school_size is not null)::int from studio where id = p_studio)),
    ('classes', 2, 'Add your classes', 'Day, time, places and price. Sessions are made for you.', '/onboarding#ob-timetable',
       (select count(*)::int from class where studio_id = p_studio and deleted_at is null)),
    ('families', 3, 'Bring your families in', 'Import the spreadsheet you keep, or add families one by one.', '/people?import=1',
       (select count(*)::int from family where studio_id = p_studio and deleted_at is null and not is_prospect)),
    ('payments', 4, 'Tell families how to pay', 'Your bank details, shown to families on every invoice.', '/studio#money',
       (select count(*)::int from studio_bank_details where studio_id = p_studio)),
    ('safeguarding', 5, 'Name your safeguarding lead', 'Until a lead is named, concerns come only to the owner.', '/safeguarding',
       (select (dsl_user_id is not null)::int from studio where id = p_studio)),
    ('register', 6, 'Take your first register', 'On the day, from Today or the teacher''s app.', '/today',
       (select count(*)::int from class_session where studio_id = p_studio and register_closed_at is not null)),
    ('parents', 7, 'Invite parents to the app', 'Invitation links for every parent with an email address.', '/people?import=1',
       (select count(*)::int from guardian where studio_id = p_studio and user_id is not null and deleted_at is null))
  ) v(key, sort, label, hint, href, n)
$$;
revoke all on function app.setup_facts(uuid) from public;

create or replace function app.setup_checklist()
  returns table (key text, label text, hint text, href text, done boolean, n int, done_at timestamptz)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select id into sid from studio where deleted_at is null and app.is_admin(id) and app.in_scope(id) limit 1;
  if sid is null then
    raise exception 'FORBIDDEN: only the school office can see setup' using errcode = 'insufficient_privilege';
  end if;
  return query
  select f.key, f.label, f.hint, f.href, f.n > 0, f.n, m.done_at
    from app.setup_facts(sid) f
    left join setup_milestone m on m.studio_id = sid and m.key = f.key
   order by f.sort;
end $$;

-- Keep the first time each fact came true. Returns how many were new.
create or replace function app.record_setup_milestones_for(p_studio uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare k int;
begin
  insert into setup_milestone (studio_id, key)
  select p_studio, f.key from app.setup_facts(p_studio) f where f.n > 0
  on conflict do nothing;
  get diagnostics k = row_count;
  return k;
end $$;
revoke all on function app.record_setup_milestones_for(uuid) from public;

create or replace function app.record_setup_progress() returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select id into sid from studio where deleted_at is null and app.is_admin(id) and app.in_scope(id) limit 1;
  if sid is null then
    raise exception 'FORBIDDEN: only the school office can see setup' using errcode = 'insufficient_privilege';
  end if;
  if not app.studio_writable(sid) then return 0; end if;
  perform app.record_setup_milestones_for(sid);
  return (select (count(*) filter (where n > 0) * 100 / count(*))::int from app.setup_facts(sid));
end $$;

-- For app.tick: the lead wires this in.
create or replace function app.tick_setup(p_studio uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if p_studio is null or not exists (select 1 from studio where id = p_studio and deleted_at is null) then return 0; end if;
  return app.record_setup_milestones_for(p_studio);
end $$;
revoke all on function app.tick_setup(uuid) from public;
grant execute on function app.tick_setup(uuid) to service_role;

-- ── Activation, extended (0036) ────────────────────────────────────────────
-- Adds what the school said it is, the checklist and how many days it took
-- to take a first register. Counts only, never names.
drop function app.platform_activation();
create function app.platform_activation()
  returns table (id uuid, name text, status text, pilot_cohort text, pilot_started_on date, days_in int,
                 classes int, families int, parents_signed_in_pct int, registers_7d int, registers_28d int,
                 invoices_sent int, messages_28d int, feedback_shared_28d int,
                 setup_done boolean, families_in boolean, registers_weekly boolean, parents_on boolean,
                 billing_on boolean, talking boolean, score int, stuck_on text,
                 school_size text, school_offers text[], simple_mode boolean,
                 checklist_done int, checklist_total int, checklist_pct int, checklist_next text,
                 days_to_first_register int)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  perform app.require_platform_admin();
  return query
  with base as (
    select s.id, s.name, s.status, s.pilot_cohort, s.pilot_started_on, s.created_at, s.school_size, s.school_offers, s.simple_mode,
           (current_date - coalesce(s.pilot_started_on, s.created_at::date))::int days_in,
           (select count(*)::int from class c where c.studio_id = s.id and c.deleted_at is null) classes,
           (select count(*)::int from family f where f.studio_id = s.id and f.deleted_at is null and not f.is_prospect) families,
           (select round(100.0 * count(*) filter (where exists (select 1 from guardian g where g.family_id = f.id and g.user_id is not null and g.deleted_at is null))
                    / nullif(count(*), 0))::int
              from family f where f.studio_id = s.id and f.deleted_at is null and not f.is_prospect) parents_pct,
           (select count(*)::int from class_session cs where cs.studio_id = s.id and cs.register_closed_at > now() - interval '7 days') reg7,
           (select count(*)::int from class_session cs where cs.studio_id = s.id and cs.register_closed_at > now() - interval '28 days') reg28,
           (select count(*)::int from invoice i where i.studio_id = s.id and i.deleted_at is null and i.status <> 'draft') invoices,
           (select count(*)::int from communication c where c.studio_id = s.id and c.deleted_at is null and c.sent_at > now() - interval '28 days') msgs,
           (select count(*)::int from feedback_note f where f.studio_id = s.id and f.shared_at > now() - interval '28 days') fb,
           (select min(cs.register_closed_at) from class_session cs where cs.studio_id = s.id and cs.register_closed_at is not null) first_reg
      from studio s where s.deleted_at is null
  ), flags as (
    select b.*, b.classes >= 3 setup, b.families >= 10 fam, b.reg7 >= 1 and b.reg28 >= 4 reg,
           coalesce(b.parents_pct, 0) >= 50 parents, b.invoices >= 1 billing, b.msgs >= 4 talk
      from base b
  ), check_ as (
    select f.id, count(*) filter (where x.n > 0)::int done_n, count(*)::int total_n,
           (array_agg(x.label order by x.sort) filter (where x.n = 0))[1] next_label
      from flags f cross join lateral app.setup_facts(f.id) x group by f.id
  )
  select f.id, f.name, f.status, f.pilot_cohort, f.pilot_started_on, f.days_in, f.classes, f.families, f.parents_pct,
         f.reg7, f.reg28, f.invoices, f.msgs, f.fb, f.setup, f.fam, f.reg, f.parents, f.billing, f.talk,
         (f.setup::int + f.fam::int + f.reg::int + f.parents::int + f.billing::int + f.talk::int) * 100 / 6,
         case when not f.setup then 'Setting up classes' when not f.fam then 'Bringing families in'
              when not f.reg then 'Taking registers each week' when not f.parents then 'Getting parents signed in'
              when not f.billing then 'Sending invoices' when not f.talk then 'Messaging families' end,
         f.school_size, f.school_offers, f.simple_mode,
         c.done_n, c.total_n, c.done_n * 100 / greatest(c.total_n, 1), c.next_label,
         case when f.first_reg is not null then greatest((f.first_reg::date - f.created_at::date), 0)::int end
    from flags f join check_ c on c.id = f.id
   order by f.pilot_cohort nulls last, f.name;
end $$;

-- ── Adoption counts (SW-027) ───────────────────────────────────────────────
-- One row per week, oldest first. Counts only.
create or replace function app.adoption_weeks(p_studio uuid, p_weeks int)
  returns table (week_start date, registers int, feedback int, invoices int, messages int, families_active int, bookings int)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with w as (
    select d::date ws, (d + interval '7 days') we
      from generate_series(date_trunc('week', now()) - make_interval(weeks => greatest(least(coalesce(p_weeks, 8), 26), 1) - 1),
                           date_trunc('week', now()), interval '7 days') d
  ), fam_users as (
    select g.user_id, g.family_id from guardian g
     where g.studio_id = p_studio and g.user_id is not null and g.deleted_at is null
  )
  select w.ws,
    (select count(*)::int from class_session cs where cs.studio_id = p_studio and cs.register_closed_at >= w.ws and cs.register_closed_at < w.we),
    (select count(*)::int from feedback_note f where f.studio_id = p_studio and f.deleted_at is null and f.shared_at >= w.ws and f.shared_at < w.we),
    (select count(*)::int from invoice i where i.studio_id = p_studio and i.deleted_at is null and i.status <> 'draft'
        and i.issued_on >= w.ws and i.issued_on < w.we::date),
    (select count(*)::int from communication c where c.studio_id = p_studio and c.deleted_at is null and c.sent_at >= w.ws and c.sent_at < w.we),
    (select count(distinct fu.family_id)::int from fam_users fu
      where exists (select 1 from notification n where n.studio_id = p_studio and n.user_id = fu.user_id and n.read_at >= w.ws and n.read_at < w.we)
         or exists (select 1 from communication c where c.studio_id = p_studio and c.sent_by = fu.user_id and c.sent_at >= w.ws and c.sent_at < w.we)
         or exists (select 1 from drop_in_booking b where b.studio_id = p_studio and b.booked_by = fu.user_id and b.created_at >= w.ws and b.created_at < w.we)),
    (select count(*)::int from drop_in_booking b where b.studio_id = p_studio and b.status = 'booked' and b.created_at >= w.ws and b.created_at < w.we)
      + (select count(*)::int from trial t where t.studio_id = p_studio and t.created_at >= w.ws and t.created_at < w.we)
    from w order by w.ws
$$;
revoke all on function app.adoption_weeks(uuid, int) from public;

-- Every school, for the platform team.
create or replace function app.platform_adoption(p_weeks int default 8)
  returns table (studio_id uuid, name text, week_start date, registers int, feedback int, invoices int,
                 messages int, families_active int, bookings int)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  perform app.require_platform_admin();
  return query
  select s.id, s.name, a.* from studio s cross join lateral app.adoption_weeks(s.id, p_weeks) a
   where s.deleted_at is null order by s.name, a.week_start;
end $$;

-- One school's own figures, for its office. Never another school's.
create or replace function app.school_adoption(p_weeks int default 8)
  returns table (week_start date, registers int, feedback int, invoices int, messages int, families_active int, bookings int)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select id into sid from studio where deleted_at is null and app.is_admin(id) and app.in_scope(id) limit 1;
  if sid is null then
    raise exception 'FORBIDDEN: only the school office can see this' using errcode = 'insufficient_privilege';
  end if;
  return query select * from app.adoption_weeks(sid, p_weeks);
end $$;

revoke all on function app.set_school_profile(text, text[], boolean), app.start_school_profile(text, text, text, text, text[]),
  app.setup_checklist(), app.record_setup_progress(), app.platform_activation(), app.platform_adoption(int), app.school_adoption(int) from public;
grant execute on function app.set_school_profile(text, text[], boolean), app.setup_checklist(), app.record_setup_progress(),
  app.platform_activation(), app.platform_adoption(int), app.school_adoption(int) to authenticated;
grant execute on function app.start_school_profile(text, text, text, text, text[]) to anon, authenticated;

-- ── 0083_handover_import_checks.sql ───────────────────────────────────────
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

-- ── 0084_private_note.sql ─────────────────────────────────────────────────
-- ============================================================================
-- 0084 · A teacher's private note stays private
-- ----------------------------------------------------------------------------
-- feedback_note.private_note is for staff only and is never shared, but row
-- rules let a family or student select a shared note's whole row, so the
-- column itself was readable. Reading it is now refused for every signed-in
-- user: the column is left out of the table's select grant. Nothing in the
-- app reads it back (the composer only writes it); the database's own
-- functions (export, retention) still can.
-- ============================================================================

revoke select on feedback_note from authenticated;
grant select (id, studio_id, student_id, class_id, session_id, author_id, headline, going_well, work_on, shared_at, share_with_student, share_with_guardian, created_at, updated_at, deleted_at, going_well_chips, work_on_chips, note, work_on_note, edited_at, work_on_resource_id, class_comment) on feedback_note to authenticated;

-- ── 0085_tick_round6.sql ──────────────────────────────────────────────────
-- ============================================================================
-- 0085 · The scheduled tick runs round 6's jobs
-- ----------------------------------------------------------------------------
-- As in 0072, plus: feedback reminders at each class's tracking pace
-- (app.tick_develop, 0078), and trial follow-ups and weekly family summaries
-- (app.tick_actions, 0080/0081), and setup milestones (app.tick_setup, 0082). Each school's jobs are isolated so one
-- failing never stops the rest.
-- ============================================================================

create or replace function app.tick() returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s record; auto int := 0; released int := 0; checks int := 0; holds int; digests int;
        due int := 0; offers int := 0; n int; moves int := 0; ret int := 0; regs int := 0; exams int := 0; fb int := 0; acts int := 0; setup int := 0;
begin
  holds := app.expire_held_drop_ins();
  for s in select id from studio where deleted_at is null and app.studio_writable(id) loop
    auto := auto + coalesce(app.run_automations(s.id), 0);
    released := released + app.release_scheduled(s.id);
    checks := checks + app.remind_staff_checks(s.id);
    perform app.award_event_milestones(s.id);
    -- Waiting-list offers past their expiry go to the next family (UR-19).
    begin
      n := app.expire_waitlist_offers(s.id);
      offers := offers + coalesce(n, 0);
    exception when others then null;   -- one school's data must not stop the rest
    end;
    -- Planned class moves whose day has come (UR-52).
    begin
      moves := moves + coalesce(app.complete_class_moves(s.id), 0);
    exception when others then null;
    end;
    due := due + coalesce(app.notify_invoices_due(s.id), 0);
    -- Monthly retention preview, and the opt-in automatic apply.
    begin
      if app.retention_tick(s.id) is not null then ret := ret + 1; end if;
    exception when others then null;
    end;
    -- Registers left incomplete: the teacher, then the office (0070).
    begin
      regs := regs + coalesce(app.register_reminders(s.id), 0);
    exception when others then null;
    end;
    -- Exam fees unpaid 24 hours before the exam: the family and the office (0072).
    begin
      exams := exams + coalesce(app.exam_fee_reminders(s.id), 0);
    exception when others then null;
    end;
    -- Feedback reminders at each class's pace (0078).
    begin
      fb := fb + coalesce(app.tick_develop(s.id), 0);
    exception when others then null;
    end;
    -- Trial follow-ups and weekly family summaries (0080/0081).
    begin
      acts := acts + coalesce(app.tick_actions(s.id), 0);
    exception when others then null;
    end;
    -- Setup milestones for the getting-started checklist (0082).
    begin
      setup := setup + coalesce(app.tick_setup(s.id), 0);
    exception when others then null;
    end;
  end loop;
  digests := app.send_digests();
  return jsonb_build_object('automations', auto, 'released', released, 'staff_checks', checks,
                            'holds_lapsed', holds, 'digests', digests, 'invoices_due', due,
                            'offers_expired', offers, 'moves', moves, 'retention', ret,
                            'register_reminders', regs, 'exam_fee_reminders', exams, 'feedback_reminders', fb, 'actions', acts, 'setup', setup, 'at', now());
end $$;

-- Whether a child is on a session's register is only asked by the feedback
-- functions (0049, 0078), which run as the database. Signed-in users could
-- call it with any ids and learn whether a child of another school was
-- booked into a class (found by the isolation test, SW-001).
revoke execute on function app.session_has_student(uuid, uuid) from public, anon, authenticated;

-- ── 0086_session_notes.sql ────────────────────────────────────────────────
-- ============================================================================
-- 0086 · A teacher's notes on a class stay with staff
-- ----------------------------------------------------------------------------
-- class_session.notes ("Notes on this class: you and the office only") sat on
-- a table families and students can read for their own classes' times, so a
-- parent could read them through the row rules (found while merging round 6;
-- the old handover_note column had the same problem and 0083 moved it out).
-- Both columns are now left out of the table's select grant, and staff read
-- the notes through app.session_notes, which answers only the office, the
-- class's teachers and the session's cover teacher.
-- ============================================================================

revoke select on class_session from authenticated;
grant select (id, studio_id, class_id, starts_at, ends_at, status, room_id, teacher_id, cancel_reason, register_closed_at, created_at, updated_at, deleted_at, original_starts_at, changed_at, changed_by) on class_session to authenticated;

create or replace function app.session_notes(p_session uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select cs.notes
    from class_session cs
    left join staff_member sm on sm.id = cs.teacher_id and sm.deleted_at is null
   where cs.id = p_session and cs.deleted_at is null and not app.is_support_viewer(cs.studio_id)
     and (app.is_admin(cs.studio_id)
          or cs.class_id in (select app.teacher_class_ids())
          or sm.user_id = auth.uid());
$$;
revoke all on function app.session_notes(uuid) from public;
grant execute on function app.session_notes(uuid) to authenticated;

-- ── 0087_force_enquiry_note.sql ───────────────────────────────────────────
-- ============================================================================
-- 0087 · enquiry_note: row security forced, like every other table
-- ----------------------------------------------------------------------------
-- Row security was enabled on enquiry_note (the reception call log, 0050) but
-- not forced, so it did not also bind the table's owner. Found while loading
-- the schema into a Supabase-like database for hosting.
-- ============================================================================
alter table enquiry_note force row level security;

-- ── 0088_hosted_sign_in.sql ───────────────────────────────────────────────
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

-- ── 0089_single_call_saves.sql ────────────────────────────────────────────
-- ============================================================================
-- 0089 · Saves that must land whole, as one call
-- ----------------------------------------------------------------------------
-- In the demo a save that takes several statements runs in one transaction in
-- the browser. In hosted mode each statement is its own request (the browser
-- may send only known statements, one at a time), so a save that stopped half
-- way would leave half a change. The saves where that would leave the data
-- wrong are one database call each here:
--
--   app.save_class                a class, its public extras, and its sessions
--   app.create_first_timetable    a first location, term, style and classes
--   app.create_student_with_consent  a child and the consent the family gave
--
-- (Messaging a list of families is one statement: inbox.ts, SEND_DIRECT_MANY.)
--
-- All are SECURITY INVOKER: they run as the caller, so every row level
-- security policy applies exactly as it did to the separate statements.
-- ============================================================================

-- ── A class: create or update, with its extras and sessions ────────────────
-- p_args is the class fields in the order the class form keeps them (the
-- same order as classes.ts CREATE_CLASS / UPDATE_CLASS, $2 … $23):
--   style, level, location, room, teacher, name, day, start, minutes,
--   capacity, age_min, age_max, price_minor, trials, waitlist, visibility,
--   pricing, trial_price_minor, assistant, prerequisites, description,
--   trial_needs_approval
-- Creating (p_class null) adds the term's sessions; updating rebuilds the
-- timetable only when p_reschedule says the time moved. No row back means
-- the caller may not do it (or the class/term is not theirs).
create or replace function app.save_class(p_class uuid, p_term uuid, p_args jsonb,
                                          p_level_note text, p_bring text, p_reschedule boolean default false)
  returns table (id uuid, made int, net int)
  language plpgsql security invoker set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare a jsonb := p_args; v uuid; n_made int; n_net int;
begin
  if jsonb_typeof(a) <> 'array' or jsonb_array_length(a) <> 22 then
    raise exception 'INVALID: a class needs all of its details' using errcode = 'check_violation';
  end if;
  if p_class is null then
    insert into class (studio_id, term_id, dance_style_id, level_id, location_id, room_id,
                       teacher_id, name, day_of_week, start_time, duration_min, capacity,
                       age_min, age_max, price_minor, pricing, trials_enabled, waitlist_enabled,
                       visibility, trial_price_minor, assistant_id, prerequisites,
                       description, trial_needs_approval)
    select t.studio_id, t.id, (a->>0)::uuid, (a->>1)::uuid, (a->>2)::uuid, (a->>3)::uuid, (a->>4)::uuid,
           a->>5, (a->>6)::smallint, (a->>7)::time, (a->>8)::smallint, (a->>9)::smallint,
           (a->>10)::smallint, (a->>11)::smallint, (a->>12)::integer, (a->>16)::pricing_model,
           (a->>13)::boolean, (a->>14)::boolean, (a->>15)::class_visibility,
           (a->>17)::integer, (a->>18)::uuid, nullif(btrim(coalesce(a->>19, '')), ''),
           nullif(btrim(coalesce(a->>20, '')), ''), (a->>21)::boolean
      from term t where t.id = p_term
    returning class.id into v;
    if v is null then return; end if;
  else
    update class set dance_style_id = (a->>0)::uuid, level_id = (a->>1)::uuid, location_id = (a->>2)::uuid,
                     room_id = (a->>3)::uuid, teacher_id = (a->>4)::uuid, name = a->>5,
                     day_of_week = (a->>6)::smallint, start_time = (a->>7)::time,
                     duration_min = (a->>8)::smallint, capacity = (a->>9)::smallint,
                     age_min = (a->>10)::smallint, age_max = (a->>11)::smallint,
                     price_minor = (a->>12)::integer, trials_enabled = (a->>13)::boolean,
                     waitlist_enabled = (a->>14)::boolean, visibility = (a->>15)::class_visibility,
                     pricing = (a->>16)::pricing_model, trial_price_minor = (a->>17)::integer,
                     assistant_id = (a->>18)::uuid, prerequisites = nullif(btrim(coalesce(a->>19, '')), ''),
                     description = nullif(btrim(coalesce(a->>20, '')), ''),
                     trial_needs_approval = (a->>21)::boolean, updated_at = now()
     where class.id = p_class
    returning class.id into v;
    if v is null then return; end if;
  end if;

  update class set level_note = nullif(btrim(coalesce(p_level_note, '')), ''),
                   what_to_bring = nullif(btrim(coalesce(p_bring, '')), ''), updated_at = now()
   where class.id = v;

  if p_class is null then
    n_made := app.generate_class_sessions(v);
  elsif p_reschedule then
    n_net := app.reschedule_class(v);
  end if;
  return query select v, n_made, n_net;
end $$;

-- ── A school's first timetable (onboarding) ───────────────────────────────
-- What the first-timetable card saves: optionally a first location, term and
-- dance style, then each class with its sessions. Either all of it or none,
-- so a second try never adds a second "first" location.
--   p jsonb: { place?: text, term?: {name, from, to}, term_id?: uuid,
--              style?: text, location_id?: uuid,
--              classes: [ {name, day, start, minutes, places, price_minor, style?} ] }
create or replace function app.create_first_timetable(p jsonb)
  returns table (classes int, sessions int)
  language plpgsql security invoker set search_path = public, app, pg_temp as $$
declare loc uuid := (p->>'location_id')::uuid; trm uuid := (p->>'term_id')::uuid; sty uuid;
        c jsonb; r record; n int := 0; s int := 0;
begin
  if nullif(btrim(coalesce(p->>'place', '')), '') is not null then
    insert into location (studio_id, name)
    select id, btrim(p->>'place') from studio where deleted_at is null limit 1
    returning id into loc;
  end if;
  if p ? 'term' and jsonb_typeof(p->'term') = 'object' then
    insert into term (studio_id, name, starts_on, ends_on, status)
    select id, btrim(p->'term'->>'name'), (p->'term'->>'from')::date, (p->'term'->>'to')::date, 'published'
      from studio where deleted_at is null limit 1
    returning id into trm;
  end if;
  if nullif(btrim(coalesce(p->>'style', '')), '') is not null then
    insert into dance_style (studio_id, name, colour, sort_order)
    select id, btrim(p->>'style'), 'violet',
           coalesce((select max(sort_order) + 1 from dance_style where deleted_at is null), 0)
      from studio where deleted_at is null limit 1
    returning id into sty;
  end if;
  if loc is null or trm is null then
    raise exception 'INVALID: add a location and a term first' using errcode = 'check_violation';
  end if;

  for c in select * from jsonb_array_elements(coalesce(p->'classes', '[]'::jsonb)) loop
    select * into r from app.save_class(null, trm, jsonb_build_array(
      coalesce(sty, (c->>'style')::uuid), null, loc, null, null, btrim(c->>'name'), (c->>'day')::int,
      c->>'start', (c->>'minutes')::int, (c->>'places')::int, null, null, coalesce((c->>'price_minor')::int, 0),
      true, true, 'public', 'term', null, null, '', '', false), '', '');
    if r.id is null then
      raise exception 'INVALID: A class could not be added to that term.' using errcode = 'check_violation';
    end if;
    n := n + 1; s := s + coalesce(r.made, 0);
  end loop;
  return query select n, s;
end $$;

-- ── A child, with the consent the family gave on joining (UR-08) ──────────
-- The same fields as people.ts CREATE_STUDENT ($1 … $9), and p_consent as
-- { kind: true | false }. Returns the new student's id; no row back means
-- the caller may not add a child to that family.
create or replace function app.create_student_with_consent(
    p_family uuid, p_first text, p_last text, p_preferred text, p_dob date, p_pronouns text,
    p_school text, p_joined date, p_notes text, p_consent jsonb default '{}'::jsonb)
  returns table (id uuid)
  language plpgsql security invoker set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare v uuid; k text; g text;
begin
  insert into student (studio_id, family_id, first_name, last_name, preferred_name,
                       date_of_birth, pronouns, school, joined_on, notes, created_by)
  select f.studio_id, f.id, p_first, p_last, nullif(btrim(p_preferred), ''), p_dob, nullif(btrim(p_pronouns), ''),
         nullif(btrim(p_school), ''), coalesce(p_joined, current_date), nullif(btrim(p_notes), ''), auth.uid()
    from family f where f.id = p_family
  returning student.id into v;
  if v is null then return; end if;
  for k, g in select key, value from jsonb_each_text(coalesce(p_consent, '{}'::jsonb)) loop
    perform app.set_consent(v, k, g::boolean, 'Recorded when the child was added', false);
  end loop;
  return query select v;
end $$;

-- ── 0090_hosted_sign_in_security.sql ──────────────────────────────────────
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

-- ── 0091_scheduler.sql ────────────────────────────────────────────────────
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

-- ── 0092_hosted_files.sql ─────────────────────────────────────────────────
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

-- ── 0093_scheduler_tick_role.sql ──────────────────────────────────────────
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

-- ── 0094_outbound_branding.sql ────────────────────────────────────────────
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

-- ── 0095_invoice_seen.sql ─────────────────────────────────────────────────
-- ============================================================================
-- 0095: has the family seen the invoice?
-- ----------------------------------------------------------------------------
-- The office can see, for each invoice, whether each parent it is addressed to
-- has looked at it in Swayvo, and whether the email about it arrived:
--
--   invoice_view       a parent's first and last look at an invoice in Swayvo
--                      (Payments shows unpaid invoices line by line; an older
--                      one counts when it is opened). Written only by
--                      app.mark_invoices_seen, for the parent's own invoices;
--                      the office reads it, nobody edits it.
--   notification.invoice_id
--                      which invoice an "invoice issued" message was about, so
--                      its email (outbound_message.notification_id) and that
--                      email's delivery receipt can be shown on the invoice.
--   app.invoice_seen_summary(invoice)
--                      for the office: one row per parent the invoice is for,
--                      with when it was emailed, whether it was delivered or
--                      bounced, and when they first and last looked.
--
-- No tracking pixels: email "opens" are guesses (Apple Mail opens every
-- message itself) and need consent under UK rules. Seeing it in Swayvo is
-- certain, and is what the school needs to know.
-- ============================================================================

create table invoice_view (
  invoice_id    uuid not null references invoice(id) on delete cascade,
  user_id       uuid not null references user_account(id) on delete cascade,
  studio_id     uuid not null references studio(id) on delete cascade,
  first_seen_at timestamptz not null default now(),
  last_seen_at  timestamptz not null default now(),
  times         int not null default 1,
  primary key (invoice_id, user_id)
);
create index invoice_view_studio on invoice_view (studio_id);
alter table invoice_view enable row level security;
alter table invoice_view force row level security;
create policy invoice_view_office on invoice_view for select using (app.is_admin(studio_id));
grant select on invoice_view to authenticated;
grant all on invoice_view to service_role;

alter table notification add column invoice_id uuid references invoice(id) on delete set null;
create index notification_invoice on notification (invoice_id) where invoice_id is not null;

-- A parent has looked at these invoices. Only their own, issued ones count;
-- one look per half hour adds to the count, so reloading the page is one look.
create or replace function app.mark_invoices_seen(p_ids uuid[]) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare n int;
begin
  if auth.uid() is null then return 0; end if;
  insert into invoice_view as v (invoice_id, user_id, studio_id)
  select i.id, auth.uid(), i.studio_id from invoice i
   where i.id = any(p_ids) and i.deleted_at is null and i.status not in ('draft', 'void')
     and i.family_id in (select app.guardian_family_ids())
     and i.id not in (select app.payer_hidden_invoice_ids())
  on conflict (invoice_id, user_id) do update
    set last_seen_at = now(),
        times = v.times + case when v.last_seen_at < now() - interval '30 minutes' then 1 else 0 end;
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function app.mark_invoices_seen(uuid[]) from public, anon;
grant execute on function app.mark_invoices_seen(uuid[]) to authenticated;

-- Tag the "invoice issued" messages with their invoice (latest definition: 0052).
create or replace function app.notify_invoice_payer(p_invoice uuid, p_kind text, p_title text, p_body text, p_href text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare i invoice; g record;
begin
  select * into i from invoice where id = p_invoice;
  if i.id is null then return; end if;
  if i.billed_guardian_id is null then
    perform app.notify_family(i.family_id, p_kind, p_title, p_body, p_href);
  else
    for g in select gd.studio_id, gd.user_id from guardian gd left join guardian_access a on a.guardian_id = gd.id
              where gd.id = i.billed_guardian_id and gd.user_id is not null and gd.deleted_at is null
                and a.may_contact is not false loop
      perform app.notify_user(g.studio_id, g.user_id, p_kind, p_title, p_body, p_href);
    end loop;
  end if;
  update notification set invoice_id = p_invoice
   where studio_id = i.studio_id and kind = p_kind and title = p_title and created_at = now() and invoice_id is null;
end $$;
revoke all on function app.notify_invoice_payer(uuid, text, text, text, text) from public, authenticated, anon;

-- For the office: who the invoice is for, whether the email about it arrived,
-- and whether they have looked at it.
create or replace function app.invoice_seen_summary(p_invoice uuid)
  returns table (guardian_id uuid, name text, on_swayvo boolean, emailed_at timestamptz, email_status text,
                 email_problem text, first_seen_at timestamptz, last_seen_at timestamptz, times int)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select g.id, g.full_name, g.user_id is not null,
         o.created_at, o.status, o.error,
         v.first_seen_at, v.last_seen_at, v.times
    from invoice i
    join guardian g on g.family_id = i.family_id and g.deleted_at is null
                   and (case when i.billed_guardian_id is null then g.receives_billing else g.id = i.billed_guardian_id end)
    left join lateral (
      select om.created_at, om.status, om.error from outbound_message om
        join notification n on n.id = om.notification_id
       where n.invoice_id = i.id and n.user_id = g.user_id and om.channel = 'email'
       order by om.created_at desc limit 1) o on true
    left join invoice_view v on v.invoice_id = i.id and v.user_id = g.user_id
   where i.id = p_invoice and app.is_admin(i.studio_id)
   order by g.is_primary desc nulls last, g.full_name;
$$;
revoke all on function app.invoice_seen_summary(uuid) from public, anon;
grant execute on function app.invoice_seen_summary(uuid) to authenticated;

select app.speed_up_policies();

-- ── 0096_stripe_connect.sql ───────────────────────────────────────────────
-- ============================================================================
-- 0096: parents pay schools by card (Stripe Connect, Express accounts)
-- ----------------------------------------------------------------------------
-- Each school that takes cards has its own Stripe account; Swayvo's platform
-- account creates it, sends the owner to Stripe's own onboarding, and makes
-- each Checkout payment ON the school's account (a "direct charge": the
-- school is the seller, its name is on the parent's statement, Stripe's fee
-- comes from its money). Card details never reach Swayvo.
--
--   studio_stripe            the school's Stripe account and what Stripe says
--                            it may do (cards, payouts). The office reads it;
--                            only the service role writes it, from Stripe's
--                            own answers (the server routes and the webhook).
--   app.stripe_connect_state the owner's starting point (server route, as the
--                            owner): the school, the owner's email, its
--                            account if it has one. Owner only.
--   app.stripe_connect_saved / app.stripe_account_updated
--                            service role: the new account; what Stripe says
--                            about it (account.updated events).
--   app.invoice_checkout     a parent paying (server route, as the parent):
--                            their own invoice, what is still owed, and the
--                            school's account. The amount comes from here,
--                            never from the browser.
--   app.cards_enabled        may families of this school pay by card?
-- ============================================================================

create table studio_stripe (
  studio_id          uuid primary key references studio(id) on delete cascade,
  account_id         text not null unique check (account_id ~ '^acct_[A-Za-z0-9]+$'),
  charges_enabled    boolean not null default false,
  payouts_enabled    boolean not null default false,
  details_submitted  boolean not null default false,
  requirements_due   text[] not null default '{}',
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now()
);
alter table studio_stripe enable row level security;
alter table studio_stripe force row level security;
create policy studio_stripe_office on studio_stripe for select using (app.is_admin(studio_id));
grant select on studio_stripe to authenticated;
grant all on studio_stripe to service_role;

create or replace function app.stripe_connect_state(p_studio uuid)
  returns table (studio_id uuid, studio_name text, owner_email text, account_id text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if p_studio is null or not app.has_role(p_studio, 'owner') then
    raise exception 'FORBIDDEN: only the studio owner can set up card payments' using errcode = 'insufficient_privilege';
  end if;
  return query
    select s.id, s.name, u.email, ss.account_id
      from studio s
      left join studio_stripe ss on ss.studio_id = s.id
      left join user_account u on u.id = auth.uid()
     where s.id = p_studio and s.deleted_at is null;
end $$;
revoke all on function app.stripe_connect_state(uuid) from public, anon;
grant execute on function app.stripe_connect_state(uuid) to authenticated;

create or replace function app.stripe_connect_saved(p_studio uuid, p_account text) returns void
  language sql security definer set search_path = public, app, pg_temp as $$
  insert into studio_stripe (studio_id, account_id) values (p_studio, p_account)
  on conflict (studio_id) do nothing;
$$;
revoke all on function app.stripe_connect_saved(uuid, text) from public, anon, authenticated;
grant execute on function app.stripe_connect_saved(uuid, text) to service_role;

create or replace function app.stripe_account_updated(p_account text, p_charges boolean, p_payouts boolean,
  p_details boolean, p_due text[]) returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  update studio_stripe set charges_enabled = p_charges, payouts_enabled = p_payouts, details_submitted = p_details,
         requirements_due = coalesce(p_due, '{}'), updated_at = now()
   where account_id = p_account;
  return found;
end $$;
revoke all on function app.stripe_account_updated(text, boolean, boolean, boolean, text[]) from public, anon, authenticated;
grant execute on function app.stripe_account_updated(text, boolean, boolean, boolean, text[]) to service_role;

create or replace function app.cards_enabled(p_studio uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce((select charges_enabled from studio_stripe where studio_id = p_studio
                    and p_studio in (select app.studio_ids())), false);
$$;
revoke all on function app.cards_enabled(uuid) from public, anon;
grant execute on function app.cards_enabled(uuid) to authenticated;

create or replace function app.invoice_checkout(p_invoice uuid)
  returns table (invoice_id uuid, number text, outstanding_minor bigint, family_id uuid, studio_id uuid,
                 studio_name text, account_id text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare i invoice; acct text; sname text;
begin
  select * into i from invoice v
   where v.id = p_invoice and v.deleted_at is null
     and v.family_id in (select app.guardian_family_ids())
     and v.id not in (select app.payer_hidden_invoice_ids());
  if i.id is null then
    raise exception 'NOT_FOUND: that invoice is not one of yours' using errcode = 'no_data_found';
  end if;
  if i.status not in ('issued', 'part_paid') or i.total_minor - i.paid_minor <= 0 then
    raise exception 'NOTHING_OWED: there is nothing left to pay on %', i.number using errcode = 'check_violation';
  end if;
  select ss.account_id, s.name into acct, sname from studio s
    left join studio_stripe ss on ss.studio_id = s.id and ss.charges_enabled
   where s.id = i.studio_id;
  if acct is null then
    raise exception 'NOT_READY: % does not take card payments yet', sname using errcode = 'feature_not_supported';
  end if;
  return query select i.id, i.number, (i.total_minor - i.paid_minor)::bigint, i.family_id, i.studio_id, sname, acct;
end $$;
revoke all on function app.invoice_checkout(uuid) from public, anon;
grant execute on function app.invoice_checkout(uuid) to authenticated;

select app.speed_up_policies();


commit;
