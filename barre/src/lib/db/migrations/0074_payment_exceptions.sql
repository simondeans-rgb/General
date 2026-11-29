-- ============================================================================
-- 0074 · Payment exceptions, duplicate protection, provider events
--        (expert panel: SW-003 payment reconciliation, SW-018 exceptions)
-- ----------------------------------------------------------------------------
-- 1. Duplicate protection. A payment the office records carries an
--    idempotency key (one per opened sheet): the same submission arriving
--    twice — a double tap, a retry after the connection dropped — returns the
--    first payment instead of taking the money twice. Every provider event is
--    kept by its event id (app.record_provider_event), so a webhook the
--    provider retries is applied once; payments stay unique on their
--    provider reference as before (0016).
-- 2. The provider's entry point. app.record_provider_event takes the raw
--    event as the provider sends it (Stripe's shape) and does everything:
--    payments, failures, refunds (with a credit note, as 0045 does for
--    money the office hands back), failed refunds, disputes and chargebacks,
--    and money that names no invoice we know. The live connection stays off;
--    this is what the webhook route calls once it is on (docs/PAYMENTS.md).
-- 3. Money that matched nothing. The office can record a bank line it cannot
--    place yet, and later match it to a family (and invoice). Provider money
--    for an unknown invoice lands in the same place.
-- 4. One queue: app.payment_exceptions(studio) lists failed cards, disputes,
--    chargebacks, failed refunds, unmatched money and real money left over
--    as credit — what happened, for whom, how much, and what resolves it.
--    app.resolve_payment_exception closes one with a note.
-- 5. Reconciliation fixes found by tests/payment-reconciliation.test.ts:
--    - money paid beyond what an invoice charges (a card payment landing
--      after a transfer for the same invoice) vanished from the family's
--      balance; it is now credit on their account;
--    - aged debt left an invoice with no due date out of every bucket, so the
--      buckets did not add up to the total;
--    - credit for a class the school cancelled ignored the child's own price
--      for the place (the value was looked up and then not used).
-- ============================================================================

-- ── 1. Columns ─────────────────────────────────────────────────────────────
alter table payment add column idempotency_key text;
create unique index payment_idempotency on payment (studio_id, idempotency_key) where idempotency_key is not null;
alter table payment add column dispute_status text check (dispute_status in ('open', 'won', 'lost'));
alter table payment add column disputed_minor bigint not null default 0 check (disputed_minor >= 0);
alter table payment add column dispute_reason text;
alter table payment add column disputed_at timestamptz;
-- Money a lost dispute took back. Part of refunded_minor, kept apart so the
-- provider's cumulative refund figure never overwrites it.
alter table payment add column charged_back_minor bigint not null default 0 check (charged_back_minor >= 0);

alter table refund add column status text not null default 'succeeded' check (status in ('succeeded', 'failed'));
alter table refund add column provider_ref text;
alter table refund add column failure_reason text;
alter table refund add column failed_at timestamptz;

-- ── 5a. Money beyond what an invoice charges is credit ─────────────────────
-- As 0016, plus what live invoices were paid beyond their total (a void
-- invoice charges nothing, so anything paid on it counts).
create or replace function app.family_available_credit(p_family uuid) returns bigint
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce((select sum(amount_minor - refunded_minor) from payment
                    where family_id = p_family and invoice_id is null
                      and succeeded_at is not null and deleted_at is null), 0)
       - coalesce((select sum(amount_minor - refunded_minor) from payment
                    where family_id = p_family and invoice_id is not null and method = 'account'
                      and succeeded_at is not null and deleted_at is null), 0)
       + coalesce((select sum(greatest(i.paid_minor - case when i.status = 'void' then 0 else i.total_minor end, 0))
                     from invoice i where i.family_id = p_family and i.deleted_at is null and i.status <> 'draft'), 0)
$$;

-- ── 5b. Aged debt: an invoice with no due date ages from when it was issued ─
create or replace function app.aged_debt(p_studio uuid)
  returns table (family_id uuid, family_name text, current_minor bigint, d31_60 bigint, d61_90 bigint, d90_plus bigint, total bigint)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  perform app.require_admin(p_studio);
  return query
  with o as (
    select i.family_id, i.total_minor - i.paid_minor as owed,
           current_date - coalesce(i.due_on, i.issued_on, i.created_at::date) as age
      from invoice i
     where i.studio_id = p_studio and i.deleted_at is null and i.status in ('issued', 'part_paid', 'refunded')
       and i.total_minor > i.paid_minor)
  select f.id, f.name,
         coalesce(sum(o.owed) filter (where o.age <= 30), 0)::bigint,
         coalesce(sum(o.owed) filter (where o.age between 31 and 60), 0)::bigint,
         coalesce(sum(o.owed) filter (where o.age between 61 and 90), 0)::bigint,
         coalesce(sum(o.owed) filter (where o.age > 90), 0)::bigint,
         sum(o.owed)::bigint
    from o join family f on f.id = o.family_id
   group by f.id, f.name order by 7 desc;
end $$;

-- ── 5c. Credit for a cancelled class, at the child's own price ─────────────
-- As 0052, with the per-class value worked out from each place's price.
create or replace function app.on_session_cancelled_credit() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare c class; per int; e record; pay uuid; n int;
begin
  if new.status <> 'cancelled' or old.status = 'cancelled' then return null; end if;
  if not (select credit_cancelled_classes from studio where id = new.studio_id) then return null; end if;
  select * into c from class where id = new.class_id;
  if c.pricing not in ('term', 'monthly') then return null; end if;
  n := greatest(1, (select count(*) from class_session x where x.class_id = c.id and x.deleted_at is null));
  for e in select s.id, s.family_id, s.first_name, coalesce(en.price_minor, c.price_minor) price from enrolment en join student s on s.id = en.student_id
            where en.class_id = c.id and en.status = 'active' and en.deleted_at is null loop
    continue when exists (select 1 from session_credit where session_id = new.id and student_id = e.id);
    continue when exists (select 1 from absence_credit where session_id = new.id and student_id = e.id and status = 'active');
    per := case c.pricing when 'term' then round(e.price::numeric / n)::int
                          else round(e.price::numeric * 12 / 52)::int end;
    continue when coalesce(per, 0) <= 0;
    insert into payment (studio_id, family_id, amount_minor, method, succeeded_at, note, recorded_by)
    values (new.studio_id, e.family_id, per, 'credit', now(),
            'Credit: ' || c.name || ' cancelled ' || to_char(new.starts_at, 'FMDD Mon') || ' (' || e.first_name || ')', auth.uid())
    returning id into pay;
    insert into session_credit (session_id, student_id, payment_id, amount_minor) values (new.id, e.id, pay, per);
    perform app.allocate_account_credit(e.family_id);
    perform app.recalc_family_balance(e.family_id);
  end loop;
  return null;
end $$;

-- ── 1. Recording a payment once ─────────────────────────────────────────────
-- As record_payment_office (0016, renamed in 0062), with an idempotency key.
-- The same key with the same details returns the payment already recorded;
-- with different details it is refused, because that is a different payment.
create function app.record_payment_office(
  p_family uuid, p_amount_minor bigint, p_method text, p_invoice uuid, p_note text, p_key text)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; owed bigint; pid uuid; prev payment; k text := nullif(btrim(p_key), '');
begin
  select studio_id into sid from family where id = p_family and deleted_at is null;
  perform app.require_admin(sid);
  if k is not null then
    if length(k) < 8 or length(k) > 200 then
      raise exception 'INVALID: an idempotency key is 8 to 200 characters' using errcode = 'check_violation';
    end if;
    perform pg_advisory_xact_lock(hashtext('payment-key:' || sid::text || ':' || k));
    select * into prev from payment where studio_id = sid and idempotency_key = k;
    if prev.id is not null then
      if prev.family_id = p_family and prev.amount_minor = p_amount_minor and prev.method = p_method
         and prev.invoice_id is not distinct from p_invoice then
        return prev.id;
      end if;
      raise exception 'INVALID: this payment was already recorded with different details — open a new form to record another'
        using errcode = 'check_violation';
    end if;
  end if;
  if p_method not in ('bank_transfer', 'cash', 'credit') then
    raise exception 'INVALID: record bank transfers, cash or a credit here — card payments come from the provider'
      using errcode = 'check_violation';
  end if;
  if coalesce(p_amount_minor, 0) <= 0 then
    raise exception 'INVALID: the amount must be more than zero' using errcode = 'check_violation';
  end if;
  if p_method = 'credit' and p_invoice is not null then
    raise exception 'INVALID: a credit is held on account, not against one invoice'
      using errcode = 'check_violation';
  end if;
  if p_invoice is not null then
    select total_minor - paid_minor into owed from invoice
     where id = p_invoice and family_id = p_family and deleted_at is null
       and status in ('issued', 'part_paid', 'refunded');
    if owed is null then
      raise exception 'INVALID: that invoice is not open for this family' using errcode = 'check_violation';
    end if;
    if p_amount_minor > owed then
      raise exception 'INVALID: that is more than the % still owed on this invoice', owed
        using errcode = 'check_violation';
    end if;
  end if;

  insert into payment (studio_id, family_id, invoice_id, amount_minor, method, provider,
                       succeeded_at, note, recorded_by, idempotency_key)
  values (sid, p_family, p_invoice, p_amount_minor, p_method, 'manual', now(),
          nullif(btrim(p_note), ''), auth.uid(), k)
  returning id into pid;

  if p_invoice is null then perform app.allocate_account_credit(p_family); end if;
  return pid;
end $$;

-- The five-argument form is the same call without a key.
create or replace function app.record_payment_office(
  p_family uuid, p_amount_minor bigint, p_method text, p_invoice uuid default null, p_note text default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  return app.record_payment_office(p_family, p_amount_minor, p_method, p_invoice, p_note, null::text);
end $$;

create function app.record_payment(
  p_family uuid, p_amount_minor bigint, p_method text, p_invoice uuid, p_note text, p_key text) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g uuid; r uuid;
begin
  if p_invoice is null or (select family_id from invoice where id = p_invoice) = p_family then
    g := app.scope_open_family(p_family);
  end if;
  r := app.record_payment_office(p_family, p_amount_minor, p_method, p_invoice, p_note, p_key);
  perform app.scope_close(g);
  return r;
end $$;
revoke all on function app.record_payment_office(uuid, bigint, text, uuid, text, text) from public, authenticated, anon;
revoke all on function app.record_payment(uuid, bigint, text, uuid, text, text) from public;
grant execute on function app.record_payment(uuid, bigint, text, uuid, text, text) to authenticated;

-- ── 2. Provider money movements (internal) ──────────────────────────────────
-- A refund made at the provider. As the office's refunds (0045): money handed
-- back beyond what the invoice was overpaid means the family was charged
-- less, so it is a credit note and the invoice stays settled. p_cumulative
-- is the provider's running total refunded on the payment, so replaying an
-- event changes nothing.
create or replace function app.provider_refunded(p_payment uuid, p_cumulative bigint, p_refund_ref text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p payment; inv invoice; target bigint; delta bigint; over bigint; plain bigint; rest bigint;
        credited bigint; num text; cn uuid;
begin
  select * into p from payment where id = p_payment for update;
  target := least(greatest(coalesce(p_cumulative, p.amount_minor), 0) + p.charged_back_minor, p.amount_minor);
  delta := target - p.refunded_minor;
  if delta <= 0 then return; end if;

  plain := delta; rest := 0;
  if p.invoice_id is not null then
    select * into inv from invoice where id = p.invoice_id;
    if inv.status not in ('draft', 'void') then
      over := greatest(inv.paid_minor - inv.total_minor, 0);
      select coalesce(sum(amount_minor), 0) into credited from credit_note where invoice_id = inv.id;
      plain := least(delta, over);
      rest := least(delta - plain, greatest(inv.total_minor - credited, 0));
      plain := delta - rest;
    end if;
  end if;

  if rest > 0 then
    perform pg_advisory_xact_lock(hashtext('credit-note-number:' || inv.studio_id::text));
    select 'CN-' || lpad((coalesce(max(nullif(regexp_replace(number, '\D', '', 'g'), '')::int), 1000) + 1)::text, 4, '0')
      into num from credit_note where studio_id = inv.studio_id;
    insert into credit_note (studio_id, family_id, invoice_id, number, amount_minor, reason,
                             applied_minor, refunded_minor, account_minor)
    values (inv.studio_id, inv.family_id, inv.id, num, rest, 'Refunded by card', 0, rest, 0)
    returning id into cn;
    insert into payment (studio_id, family_id, invoice_id, amount_minor, method, provider, succeeded_at, note, credit_note_id)
    values (inv.studio_id, inv.family_id, inv.id, rest, 'credit', 'ledger', now(), num || ': refunded by card', cn);
  end if;

  update payment set refunded_minor = target,
                     note = concat_ws(' · ', note, 'Refunded ' || app.gbp(delta) || ' by the card provider')
   where id = p.id;
  insert into refund (studio_id, family_id, payment_id, credit_note_id, amount_minor, reason, status, provider_ref)
  values (p.studio_id, p.family_id, p.id, cn, delta, 'Refunded through the card provider', 'succeeded', p_refund_ref);
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p.studio_id, null, 'refund', 'payment', p.id, app.gbp(delta) || ' refunded by the card provider'
          || case when num is not null then ' (' || num || ')' else '' end);
  perform app.unwind_family_credit(p.family_id);
  perform app.recalc_family_balance(p.family_id);
end $$;

-- A refund the provider could not make: the money never left, so the ledger
-- takes the refund back. Any credit note stays: the family is still owed the
-- money, which now shows as credit on their account until it is handed back.
create or replace function app.provider_refund_failed(p_payment uuid, p_amount bigint, p_refund_ref text, p_reason text)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p payment; r refund; amt bigint;
begin
  select * into p from payment where id = p_payment for update;
  select * into r from refund where payment_id = p.id and status = 'succeeded'
     and ((p_refund_ref is not null and provider_ref = p_refund_ref)
          or (provider_ref is null and amount_minor = p_amount))
   order by (provider_ref = p_refund_ref) desc nulls last, created_at desc limit 1;
  if r.id is null then
    select * into r from refund where payment_id = p.id and provider_ref = p_refund_ref and status = 'failed';
    if r.id is not null then return r.id; end if;     -- already recorded
    -- The refund itself never reached us; record it as failed so the office sees it.
    insert into refund (studio_id, family_id, payment_id, amount_minor, reason, status, provider_ref, failure_reason, failed_at)
    values (p.studio_id, p.family_id, p.id, greatest(coalesce(p_amount, 1), 1), 'Refund through the card provider',
            'failed', p_refund_ref, p_reason, now())
    returning * into r;
    return r.id;
  end if;
  amt := least(r.amount_minor, p.refunded_minor - p.charged_back_minor);
  update refund set status = 'failed', failure_reason = p_reason, failed_at = now(),
                    provider_ref = coalesce(provider_ref, p_refund_ref)
   where id = r.id;
  if amt > 0 then
    update payment set refunded_minor = refunded_minor - amt,
                       note = concat_ws(' · ', note, 'Refund of ' || app.gbp(amt) || ' failed')
     where id = p.id;
  end if;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p.studio_id, null, 'refund_failed', 'payment', p.id,
          app.gbp(r.amount_minor) || ' refund failed' || coalesce(': ' || p_reason, ''));
  perform app.recalc_family_balance(p.family_id);
  return r.id;
end $$;

-- A dispute (chargeback). Opened: the office has to respond with the
-- provider. Lost: the money has gone back to the card holder, so the
-- invoice is owed again. Won: nothing changes.
create or replace function app.provider_dispute(p_payment uuid, p_status text, p_amount bigint, p_reason text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p payment; take bigint;
begin
  select * into p from payment where id = p_payment for update;
  if p_status = 'open' then
    update payment set dispute_status = 'open', disputed_minor = least(coalesce(p_amount, amount_minor), amount_minor),
                       dispute_reason = p_reason, disputed_at = coalesce(disputed_at, now())
     where id = p.id and dispute_status is distinct from 'lost';
  elsif p_status = 'won' then
    update payment set dispute_status = 'won' where id = p.id and dispute_status is distinct from 'lost';
  elsif p_status = 'lost' then
    if p.dispute_status = 'lost' then return; end if;
    take := least(coalesce(nullif(p_amount, 0), nullif(p.disputed_minor, 0), p.amount_minor), p.amount_minor - p.charged_back_minor);
    update payment set dispute_status = 'lost', disputed_minor = greatest(disputed_minor, take),
                       disputed_at = coalesce(disputed_at, now()),
                       dispute_reason = coalesce(p_reason, dispute_reason),
                       charged_back_minor = charged_back_minor + take,
                       refunded_minor = least(refunded_minor + take, amount_minor),
                       note = concat_ws(' · ', note, 'Charged back: ' || app.gbp(take))
     where id = p.id;
    insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
    values (p.studio_id, null, 'chargeback', 'payment', p.id, app.gbp(take) || ' charged back by the card provider');
    perform app.unwind_family_credit(p.family_id);
    perform app.recalc_family_balance(p.family_id);
  end if;
end $$;

-- As 0016, idempotent on (provider, reference), and now: a refund is
-- recorded as one (with its credit note), and money beyond what the invoice
-- wants is credit, applied to the family's other open invoices.
create or replace function app.apply_provider_event(
  p_provider text, p_ref text, p_invoice uuid, p_amount_minor bigint,
  p_outcome text, p_failure_code text default null, p_refunded_minor bigint default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare inv invoice; pid uuid;
begin
  if p_outcome not in ('succeeded', 'failed', 'refunded') then
    raise exception 'INVALID: unknown outcome %', p_outcome;
  end if;
  select * into inv from invoice where id = p_invoice and deleted_at is null;
  if inv.id is null then raise exception 'NOT_FOUND: invoice %', p_invoice; end if;

  perform pg_advisory_xact_lock(hashtext('provider-ref:' || p_provider || ':' || p_ref));
  select id into pid from payment where provider = p_provider and provider_ref = p_ref and deleted_at is null;
  if pid is null then
    insert into payment (studio_id, family_id, invoice_id, amount_minor, method, provider,
                         provider_ref, failure_code, succeeded_at)
    values (inv.studio_id, inv.family_id, inv.id, p_amount_minor, 'card', p_provider, p_ref,
            case when p_outcome = 'failed' then coalesce(p_failure_code, 'failed') end,
            case when p_outcome <> 'failed' then now() end)
    returning id into pid;
  elsif p_outcome = 'succeeded' then
    update payment set succeeded_at = coalesce(succeeded_at, now()), failure_code = null where id = pid;
  elsif p_outcome = 'failed' then
    update payment set failure_code = coalesce(p_failure_code, 'failed') where id = pid and succeeded_at is null;
  end if;

  if p_outcome = 'refunded' then
    perform app.provider_refunded(pid, p_refunded_minor, null);
  elsif p_outcome = 'succeeded' then
    perform app.allocate_account_credit_internal(inv.family_id);
    perform app.recalc_family_balance(inv.family_id);
  end if;
  return pid;
end $$;

revoke all on function app.provider_refunded(uuid, bigint, text), app.provider_refund_failed(uuid, bigint, text, text),
  app.provider_dispute(uuid, text, bigint, text) from public, authenticated, anon;

-- ── 3. Money that matched nothing ───────────────────────────────────────────
create table unmatched_payment (
  id              uuid primary key default gen_random_uuid(),
  studio_id       uuid not null references studio(id) on delete cascade,
  source          text not null check (source in ('bank_transfer', 'cash', 'card')),
  amount_minor    bigint not null check (amount_minor > 0),
  received_on     date not null default current_date,
  reference       text,
  note            text,
  provider        text,
  provider_ref    text,
  event_id        text,
  idempotency_key text,
  status          text not null default 'open' check (status in ('open', 'matched', 'dismissed')),
  payment_id      uuid references payment(id) on delete set null,
  family_id       uuid references family(id) on delete set null,
  resolved_note   text,
  resolved_by     uuid references user_account(id) on delete set null,
  resolved_at     timestamptz,
  created_by      uuid references user_account(id) on delete set null,
  created_at      timestamptz not null default now()
);
create unique index unmatched_payment_key on unmatched_payment (studio_id, idempotency_key) where idempotency_key is not null;
create unique index unmatched_payment_ref on unmatched_payment (provider, provider_ref) where provider_ref is not null;
create index unmatched_payment_open on unmatched_payment (studio_id) where status = 'open';

-- Every event a payment provider sent, by its own id: the record that makes
-- a retried webhook harmless, and the trail for reconciling with the bank.
create table provider_event (
  id          uuid primary key default gen_random_uuid(),
  provider    text not null,
  event_id    text not null,
  type        text not null,
  studio_id   uuid references studio(id) on delete cascade,
  payload     jsonb not null,
  outcome     text not null check (outcome in ('applied', 'ignored', 'unmatched')),
  payment_id  uuid references payment(id) on delete set null,
  unmatched_id uuid references unmatched_payment(id) on delete set null,
  note        text,
  received_at timestamptz not null default now(),
  unique (provider, event_id)
);
create index provider_event_studio on provider_event (studio_id, received_at desc);

create table payment_exception_resolution (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  key         text not null,
  kind        text not null,
  note        text not null,
  resolved_by uuid references user_account(id) on delete set null,
  resolved_at timestamptz not null default now(),
  unique (studio_id, key)
);

-- Staff-only, and only through the functions below: no client role can read
-- or write these tables directly.
alter table unmatched_payment enable row level security; alter table unmatched_payment force row level security;
alter table provider_event enable row level security; alter table provider_event force row level security;
alter table payment_exception_resolution enable row level security; alter table payment_exception_resolution force row level security;
revoke all on unmatched_payment, provider_event, payment_exception_resolution from public, authenticated, anon;
grant all on unmatched_payment, provider_event, payment_exception_resolution to service_role;

-- The office records a bank line (or cash) it cannot place yet.
create or replace function app.record_unmatched_payment(
  p_studio uuid, p_amount_minor bigint, p_method text, p_received_on date, p_reference text,
  p_note text default null, p_key text default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare id_ uuid; k text := nullif(btrim(p_key), '');
begin
  perform app.require_admin(p_studio);
  if k is not null then
    perform pg_advisory_xact_lock(hashtext('unmatched-key:' || p_studio::text || ':' || k));
    select id into id_ from unmatched_payment where studio_id = p_studio and idempotency_key = k;
    if id_ is not null then return id_; end if;
  end if;
  if p_method not in ('bank_transfer', 'cash') then
    raise exception 'INVALID: record a bank transfer or cash here — card money comes from the provider'
      using errcode = 'check_violation';
  end if;
  if coalesce(p_amount_minor, 0) <= 0 then
    raise exception 'INVALID: the amount must be more than zero' using errcode = 'check_violation';
  end if;
  if p_received_on is not null and p_received_on > current_date then
    raise exception 'INVALID: the money cannot arrive in the future' using errcode = 'check_violation';
  end if;
  insert into unmatched_payment (studio_id, source, amount_minor, received_on, reference, note, idempotency_key, created_by)
  values (p_studio, p_method, p_amount_minor, coalesce(p_received_on, current_date), nullif(btrim(p_reference), ''),
          nullif(btrim(p_note), ''), k, auth.uid())
  returning id into id_;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p_studio, auth.uid(), 'create', 'unmatched_payment', id_,
          app.gbp(p_amount_minor) || ' received, not yet matched' || coalesce(' (' || nullif(btrim(p_reference), '') || ')', ''));
  return id_;
end $$;

-- Match it: the money becomes the family's payment, against the invoice if
-- one is named (anything beyond what that invoice still wants goes on their
-- account and is applied to their oldest open invoices).
create or replace function app.match_unmatched_payment(p_id uuid, p_family uuid, p_invoice uuid default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare u unmatched_payment; fam family; owed bigint; pid uuid; first_ uuid; on_inv bigint;
begin
  select * into u from unmatched_payment where id = p_id for update;
  if u.id is null then raise exception 'NOT_FOUND: payment' using errcode = 'no_data_found'; end if;
  perform app.require_admin(u.studio_id);
  if u.status <> 'open' then
    raise exception 'INVALID: this payment has already been dealt with' using errcode = 'check_violation';
  end if;
  select * into fam from family where id = p_family and studio_id = u.studio_id and deleted_at is null;
  if fam.id is null then raise exception 'INVALID: choose a family at this school' using errcode = 'check_violation'; end if;
  if p_invoice is not null then
    select total_minor - paid_minor into owed from invoice
     where id = p_invoice and family_id = fam.id and deleted_at is null and status in ('issued', 'part_paid', 'refunded');
    if owed is null then
      raise exception 'INVALID: that invoice is not open for this family' using errcode = 'check_violation';
    end if;
  end if;

  if u.source = 'card' then
    insert into payment (studio_id, family_id, invoice_id, amount_minor, method, provider, provider_ref, succeeded_at, note, recorded_by)
    values (u.studio_id, fam.id, case when p_invoice is not null and u.amount_minor <= owed then p_invoice end,
            u.amount_minor, 'card', u.provider, u.provider_ref, now(), 'Matched by the office', auth.uid())
    returning id into pid;
    perform app.allocate_account_credit_internal(fam.id);
    perform app.recalc_family_balance(fam.id);
  else
    on_inv := case when p_invoice is null then 0 else least(u.amount_minor, owed) end;
    if on_inv > 0 then
      first_ := app.record_payment(fam.id, on_inv, u.source, p_invoice,
                                   concat_ws(' · ', u.reference, 'received ' || to_char(u.received_on, 'FMDD Mon YYYY')));
    end if;
    if u.amount_minor > on_inv then
      pid := app.record_payment(fam.id, u.amount_minor - on_inv, u.source, null,
                                concat_ws(' · ', u.reference, 'received ' || to_char(u.received_on, 'FMDD Mon YYYY')));
    end if;
    pid := coalesce(first_, pid);
  end if;

  update unmatched_payment set status = 'matched', payment_id = pid, family_id = fam.id,
         resolved_by = auth.uid(), resolved_at = now() where id = u.id;
  update provider_event set payment_id = pid where unmatched_id = u.id;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (u.studio_id, auth.uid(), 'match', 'unmatched_payment', u.id,
          app.gbp(u.amount_minor) || ' matched to ' || fam.name);
  return pid;
end $$;

-- ── 2. The provider's webhook entry point ──────────────────────────────────
-- p_payload is the event exactly as the provider sent it, after the webhook
-- has verified its signature. Idempotent on (provider, event id): a retried
-- event returns what the first one did. Returns
-- {duplicate, outcome, payment_id, unmatched_id}.
create or replace function app.record_provider_event(p_provider text, p_event_id text, p_type text, p_payload jsonb)
  returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare ev provider_event; o jsonb; inv invoice; sid uuid; pid uuid; uid_ uuid; outcome text := 'ignored';
        note_ text; ref text; amt bigint; raw_inv text; st text;
begin
  if coalesce(btrim(p_provider), '') = '' or coalesce(btrim(p_event_id), '') = '' or coalesce(btrim(p_type), '') = '' then
    raise exception 'INVALID: a provider event needs its provider, id and type' using errcode = 'check_violation';
  end if;
  perform pg_advisory_xact_lock(hashtext('provider-event:' || p_provider || ':' || p_event_id));
  select * into ev from provider_event where provider = p_provider and event_id = p_event_id;
  if ev.id is not null then
    return jsonb_build_object('duplicate', true, 'outcome', ev.outcome, 'payment_id', ev.payment_id, 'unmatched_id', ev.unmatched_id);
  end if;

  o := coalesce(p_payload->'data'->'object', '{}'::jsonb);
  raw_inv := o->'metadata'->>'invoice_id';
  if raw_inv ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    select * into inv from invoice where id = raw_inv::uuid and deleted_at is null;
  end if;
  sid := coalesce(inv.studio_id,
                  (select s.id from studio s where s.id::text = o->'metadata'->>'studio_id'));

  if p_type in ('checkout.session.completed', 'checkout.session.async_payment_succeeded', 'payment_intent.succeeded') then
    if p_type like 'checkout.%' then
      ref := o->>'payment_intent'; amt := (o->>'amount_total')::bigint;
      if o->>'payment_status' is distinct from 'paid' then ref := null; note_ := 'Not paid yet'; end if;
    else
      ref := o->>'id'; amt := coalesce((o->>'amount_received')::bigint, (o->>'amount')::bigint);
    end if;
    if ref is not null and coalesce(amt, 0) > 0 then
      if inv.id is not null then
        pid := app.apply_provider_event(p_provider, ref, inv.id, amt, 'succeeded');
        outcome := 'applied';
      elsif exists (select 1 from payment where provider = p_provider and provider_ref = ref and deleted_at is null) then
        select id into pid from payment where provider = p_provider and provider_ref = ref and deleted_at is null;
        outcome := 'applied'; note_ := 'Already recorded';
      elsif sid is not null then
        -- Money for an invoice we cannot find: the office matches it.
        insert into unmatched_payment (studio_id, source, amount_minor, received_on, reference, note, provider, provider_ref, event_id)
        values (sid, 'card', amt, current_date,
                coalesce(o->'customer_details'->>'name', o->>'description'),
                'Card payment naming no invoice we know' || coalesce(' (' || raw_inv || ')', ''), p_provider, ref, p_event_id)
        on conflict (provider, provider_ref) where provider_ref is not null do nothing
        returning id into uid_;
        if uid_ is null then select id into uid_ from unmatched_payment where provider = p_provider and provider_ref = ref; end if;
        outcome := 'unmatched';
      else
        outcome := 'unmatched'; note_ := 'No school or invoice named: for Swayvo support';
      end if;
    end if;

  elsif p_type in ('checkout.session.async_payment_failed', 'payment_intent.payment_failed') then
    ref := case when p_type like 'checkout.%' then o->>'payment_intent' else o->>'id' end;
    amt := coalesce((o->>'amount_total')::bigint, (o->>'amount')::bigint);
    if inv.id is not null and ref is not null then
      pid := app.apply_provider_event(p_provider, ref, inv.id, greatest(coalesce(amt, 1), 1), 'failed',
               coalesce(o->'last_payment_error'->>'code', case when p_type like 'checkout.%' then 'async_payment_failed' else 'payment_failed' end));
      outcome := 'applied';
    else
      note_ := 'Failed payment naming no invoice: nothing to record';
    end if;

  elsif p_type = 'charge.refunded' then
    ref := o->>'payment_intent';
    select id into pid from payment where provider = p_provider and provider_ref = ref and deleted_at is null;
    if pid is null and inv.id is not null then
      pid := app.apply_provider_event(p_provider, ref, inv.id, (o->>'amount')::bigint, 'succeeded');
    end if;
    if pid is not null then
      perform app.provider_refunded(pid, (o->>'amount_refunded')::bigint, o->'refunds'->'data'->0->>'id');
      outcome := 'applied';
    else
      note_ := 'Refund of a payment we have no record of';
    end if;

  elsif p_type in ('charge.refund.updated', 'refund.updated', 'refund.failed') then
    st := o->>'status';
    if st = 'failed' then
      ref := o->>'payment_intent';
      select id into pid from payment where provider = p_provider and provider_ref = ref and deleted_at is null;
      if pid is not null then
        perform app.provider_refund_failed(pid, (o->>'amount')::bigint, o->>'id', o->>'failure_reason');
        outcome := 'applied';
      else
        note_ := 'Failed refund of a payment we have no record of';
      end if;
    else
      note_ := 'Refund ' || coalesce(st, 'updated');
    end if;

  elsif p_type in ('charge.dispute.created', 'charge.dispute.updated', 'charge.dispute.closed') then
    ref := o->>'payment_intent';
    select id into pid from payment where provider = p_provider and provider_ref = ref and deleted_at is null;
    st := case when p_type = 'charge.dispute.closed' then
                 case when o->>'status' = 'won' then 'won' when o->>'status' = 'lost' then 'lost' end
               else 'open' end;
    if pid is not null and st is not null then
      perform app.provider_dispute(pid, st, (o->>'amount')::bigint, o->>'reason');
      outcome := 'applied';
    else
      note_ := case when pid is null then 'Dispute on a payment we have no record of' else 'Dispute closed: ' || coalesce(o->>'status', '?') end;
    end if;
  end if;

  if pid is not null then select studio_id into sid from payment where id = pid; end if;
  insert into provider_event (provider, event_id, type, studio_id, payload, outcome, payment_id, unmatched_id, note)
  values (p_provider, p_event_id, p_type, sid, p_payload, outcome, pid, uid_, note_);
  return jsonb_build_object('duplicate', false, 'outcome', outcome, 'payment_id', pid, 'unmatched_id', uid_);
end $$;
revoke all on function app.record_provider_event(text, text, text, jsonb) from public, authenticated, anon;
grant execute on function app.record_provider_event(text, text, text, jsonb) to service_role;

-- ── 4. The queue ───────────────────────────────────────────────────────────
-- One row per thing the office must sort out. `key` identifies it for
-- app.resolve_payment_exception; `action` is what resolves it:
--   open_invoice — chase or settle the invoice (it clears when paid)
--   respond      — answer the dispute with the card provider, then resolve
--   refund       — hand the money back another way, then resolve
--   match        — match the money to a family (app.match_unmatched_payment)
--   credit       — refund the credit or keep it for their next invoice
-- Owners and administrators only; an administrator limited to some
-- locations sees their own families' rows and no unplaced money.
create or replace function app.payment_exceptions(p_studio uuid)
  returns table (key text, kind text, family_id uuid, family_name text, invoice_id uuid, invoice_number text,
                 payment_id uuid, unmatched_id uuid, source text, amount_minor bigint, happened_at timestamptz,
                 headline text, detail text, action text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare full_ boolean; scoped boolean;
begin
  full_ := app.is_admin(p_studio);
  scoped := not full_ and app.is_scoped_admin(p_studio);
  if not full_ and not scoped then return; end if;
  return query
  with x as (
    -- A card that was declined, while its invoice is still owed.
    select 'failed:' || p.id::text as key, 'failed_card'::text as kind, p.family_id, i.id as invoice_id, i.number as invoice_number,
           p.id as payment_id, null::uuid as unmatched_id, p.method as source, p.amount_minor, p.created_at as happened_at,
           'Card payment declined'::text as headline,
           i.number || ' · ' || replace(coalesce(p.failure_code, 'declined'), '_', ' ') as detail, 'open_invoice'::text as action
      from payment p join invoice i on i.id = p.invoice_id
     where p.studio_id = p_studio and p.deleted_at is null and p.failure_code is not null and p.succeeded_at is null
       and i.deleted_at is null and i.status in ('issued', 'part_paid', 'refunded') and i.total_minor > i.paid_minor
    union all
    select 'dispute:' || p.id::text, 'disputed', p.family_id, i.id, i.number, p.id, null, p.method, p.disputed_minor, p.disputed_at,
           'Card payment disputed',
           concat_ws(' · ', i.number, nullif(replace(coalesce(p.dispute_reason, ''), '_', ' '), ''), 'Respond with the card provider before its deadline'),
           'respond'
      from payment p left join invoice i on i.id = p.invoice_id
     where p.studio_id = p_studio and p.deleted_at is null and p.dispute_status = 'open'
    union all
    select 'chargeback:' || p.id::text, 'charged_back', p.family_id, i.id, i.number, p.id, null, p.method, p.charged_back_minor, p.disputed_at,
           'Charged back to the card holder',
           concat_ws(' · ', i.number, 'The money has gone back; the invoice is owed again'),
           'open_invoice'
      from payment p left join invoice i on i.id = p.invoice_id
     where p.studio_id = p_studio and p.deleted_at is null and p.dispute_status = 'lost'
    union all
    select 'refund_failed:' || r.id::text, 'refund_failed', r.family_id, i.id, i.number, p.id, null, p.method, r.amount_minor, r.failed_at,
           'Refund failed',
           concat_ws(' · ', i.number, nullif(replace(coalesce(r.failure_reason, ''), '_', ' '), ''),
                     'The family has not had the money back; it is held as credit until you refund it another way'),
           'refund'
      from refund r join payment p on p.id = r.payment_id left join invoice i on i.id = p.invoice_id
     where r.studio_id = p_studio and r.status = 'failed'
    union all
    select 'unmatched:' || u.id::text, 'unmatched', null::uuid, null::uuid, null::text, null::uuid, u.id, u.source, u.amount_minor,
           u.received_on::timestamptz,
           case u.source when 'card' then 'Card payment matched no invoice' when 'cash' then 'Cash not matched to a family'
                         else 'Bank transfer not matched to a family' end,
           concat_ws(' · ', coalesce('Reference ' || u.reference, 'No reference'), u.note),
           'match'
      from unmatched_payment u
     where u.studio_id = p_studio and u.status = 'open' and full_
    union all
    -- Real money (not goodwill or absence credit) left over once every open
    -- invoice is paid: an overpayment, or a payment that named no invoice.
    select 'credit:' || f.id::text || ':' || (-f.balance_minor)::text, 'held_credit', f.id, null, null, null, null, null,
           -f.balance_minor,
           (select max(p.succeeded_at) from payment p where p.family_id = f.id and p.deleted_at is null and p.succeeded_at is not null
               and p.method in ('card', 'direct_debit', 'bank_transfer', 'cash')),
           'Overpaid: money held as credit',
           'More was paid than they owe. Refund it, or keep it for their next invoice', 'credit'
      from family f
     where f.studio_id = p_studio and f.deleted_at is null and f.balance_minor < 0
       and (exists (select 1 from payment p where p.family_id = f.id and p.deleted_at is null and p.succeeded_at is not null
                      and p.invoice_id is null and p.method in ('card', 'direct_debit', 'bank_transfer', 'cash')
                      and p.amount_minor > p.refunded_minor)
            or exists (select 1 from invoice i where i.family_id = f.id and i.deleted_at is null and i.status <> 'draft'
                         and i.paid_minor > case when i.status = 'void' then 0 else i.total_minor end))
  )
  select x.key, x.kind, x.family_id, f.name, x.invoice_id, x.invoice_number, x.payment_id, x.unmatched_id, x.source,
         x.amount_minor::bigint, x.happened_at, x.headline, x.detail, x.action
    from x left join family f on f.id = x.family_id
   where not exists (select 1 from payment_exception_resolution r where r.studio_id = p_studio and r.key = x.key)
     and (full_ or x.family_id in (select app.admin_scope_family_ids()))
   order by x.happened_at desc nulls last, x.key;
end $$;

-- Close one with a note: what was done about it. Unplaced money closed this
-- way is dismissed (sent back, not ours).
create or replace function app.resolve_payment_exception(p_studio uuid, p_key text, p_note text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare e record;
begin
  if not (app.is_admin(p_studio) or app.is_scoped_admin(p_studio)) then
    raise exception 'FORBIDDEN: only the studio office may resolve payment exceptions' using errcode = 'insufficient_privilege';
  end if;
  if coalesce(btrim(p_note), '') = '' then
    raise exception 'INVALID: say what was done about it' using errcode = 'check_violation';
  end if;
  select * into e from app.payment_exceptions(p_studio) x where x.key = p_key;
  if e.key is null then
    raise exception 'NOT_FOUND: that exception is not open' using errcode = 'no_data_found';
  end if;
  if e.kind = 'unmatched' then
    update unmatched_payment set status = 'dismissed', resolved_note = btrim(p_note), resolved_by = auth.uid(), resolved_at = now()
     where id = e.unmatched_id;
  end if;
  insert into payment_exception_resolution (studio_id, key, kind, note, resolved_by)
  values (p_studio, p_key, e.kind, btrim(p_note), auth.uid());
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p_studio, auth.uid(), 'resolve', 'payment_exception', coalesce(e.payment_id, e.unmatched_id, e.family_id),
          e.headline || ' (' || app.gbp(e.amount_minor) || coalesce(', ' || e.family_name, '') || '): ' || btrim(p_note));
end $$;

revoke all on function app.record_unmatched_payment(uuid, bigint, text, date, text, text, text),
  app.match_unmatched_payment(uuid, uuid, uuid), app.payment_exceptions(uuid),
  app.resolve_payment_exception(uuid, text, text) from public;
grant execute on function app.record_unmatched_payment(uuid, bigint, text, date, text, text, text),
  app.match_unmatched_payment(uuid, uuid, uuid), app.payment_exceptions(uuid),
  app.resolve_payment_exception(uuid, text, text) to authenticated;

-- Bring every balance into line with the new credit rule.
do $$ declare r record; begin
  for r in select id from family loop perform app.recalc_family_balance(r.id); end loop;
end $$;
