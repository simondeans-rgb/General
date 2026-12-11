-- Swayvo database, part 3 of 7: 0045_billing_fixes.sql – 0051_integration.sql
-- Run the parts in order. Each runs as one transaction: if anything fails, nothing in this part is kept.

begin;

-- ── 0045_billing_fixes.sql ────────────────────────────────────────────────
-- ============================================================================
-- 0045 · Billing integrity, payment instructions, money notifications
--        (panel review: UR-10, UR-22, UR-23, UR-24, UR-46)
-- ----------------------------------------------------------------------------
-- 1. Credit notes. A refund on an invoice no longer turns a settled invoice
--    into debt: it issues a credit note that lowers what the invoice charges,
--    and records the money going back as a refund. A credit note can instead
--    be kept as credit on the family's account. Every refund is now a row,
--    so a family statement can list it with its date.
-- 2. Billing runs refuse to bill a family twice for a period. Invoices whose
--    lines name the class are still matched line by line (so a mid-term
--    joiner is billed); any other tuition invoice for the period — imported,
--    hand-made — skips the whole family, unless the office overrides it for
--    that family with a reason.
-- 3. Ending a family discount works. It used to soft-delete the row, which
--    the row-level policy then hid from its own RETURNING clause, so the
--    update failed. Ending now stamps ended_at and keeps the history.
-- 4. Goodwill credit has an entry point with a reason, and is logged.
-- 5. The school's bank details, so families can actually pay by transfer,
--    and a family reference for paying several invoices at once.
-- 6. Families hear about money in the app: a new invoice, a payment
--    received, an invoice due in three days, and a confirmed event place.
-- 7. A confirmed private lesson with a price raises a draft invoice, and
--    families can see everything coming up, with its state.
-- 8. Payment reminders to many overdue families at once, one per family,
--    each logged.
-- ============================================================================

-- Formatting money in messages written by the database.
create or replace function app.gbp(p_minor bigint) returns text
  language sql immutable as $$ select '£' || to_char(coalesce(p_minor, 0) / 100.0, 'FM999,999,990.00') $$;

-- ── 1. Credit notes and refunds ─────────────────────────────────────────────
create table credit_note (
  id             uuid primary key default gen_random_uuid(),
  studio_id      uuid not null references studio(id) on delete cascade,
  family_id      uuid not null references family(id) on delete restrict,
  invoice_id     uuid not null references invoice(id) on delete restrict,
  number         text not null,
  amount_minor   bigint not null check (amount_minor > 0),
  reason         text not null,
  -- Where the value went: off what the invoice still wanted, back to the
  -- family as money, or held on their account for the next invoice.
  applied_minor  bigint not null default 0,
  refunded_minor bigint not null default 0,
  account_minor  bigint not null default 0,
  created_by     uuid references user_account(id) on delete set null,
  created_at     timestamptz not null default now(),
  unique (studio_id, number),
  check (applied_minor + refunded_minor + account_minor = amount_minor)
);
create index credit_note_invoice on credit_note (invoice_id);
create index credit_note_family on credit_note (family_id);

create table refund (
  id             uuid primary key default gen_random_uuid(),
  studio_id      uuid not null references studio(id) on delete cascade,
  family_id      uuid not null references family(id) on delete restrict,
  payment_id     uuid not null references payment(id) on delete restrict,
  credit_note_id uuid references credit_note(id) on delete set null,
  amount_minor   bigint not null check (amount_minor > 0),
  reason         text not null,
  created_by     uuid references user_account(id) on delete set null,
  created_at     timestamptz not null default now()
);
create index refund_family on refund (family_id);
create index refund_payment on refund (payment_id);

-- The credit a credit note puts against an invoice (or on account) is a
-- `credit` payment row, as goodwill credit always was; this says which note.
alter table payment add column credit_note_id uuid references credit_note(id) on delete set null;

alter table credit_note enable row level security; alter table credit_note force row level security;
alter table refund      enable row level security; alter table refund      force row level security;
create policy credit_note_read on credit_note for select
  using (studio_id in (select app.studio_ids()) and (app.is_admin(studio_id) or family_id in (select app.guardian_family_ids())));
create policy refund_read on refund for select
  using (studio_id in (select app.studio_ids()) and (app.is_admin(studio_id) or family_id in (select app.guardian_family_ids())));
-- Written only by the functions below.
grant select on credit_note, refund to authenticated;
grant all on credit_note, refund to service_role;

-- Hand money back from an invoice's transfer and cash payments (newest
-- first, or the one named first). Card money goes back through the provider.
create or replace function app.refund_from_invoice(p_invoice uuid, p_amount bigint, p_reason text,
                                                   p_credit_note uuid, p_first uuid default null)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p record; left_ bigint := p_amount; take bigint; avail bigint;
begin
  select coalesce(sum(amount_minor - refunded_minor), 0) into avail from payment
   where invoice_id = p_invoice and deleted_at is null and succeeded_at is not null
     and method in ('bank_transfer', 'cash');
  if avail < p_amount then
    raise exception 'INVALID: only % of this invoice was paid by transfer or cash, so only that can be handed back here — keep the rest as credit, or refund a card through the payment provider', app.gbp(avail)
      using errcode = 'check_violation';
  end if;
  for p in select * from payment
            where invoice_id = p_invoice and deleted_at is null and succeeded_at is not null
              and method in ('bank_transfer', 'cash') and amount_minor > refunded_minor
            order by (id = p_first) desc nulls last, created_at desc
  loop
    exit when left_ <= 0;
    take := least(left_, p.amount_minor - p.refunded_minor);
    update payment set refunded_minor = refunded_minor + take,
                       note = concat_ws(' · ', note, 'Refunded ' || app.gbp(take) || ': ' || btrim(p_reason))
     where id = p.id;
    insert into refund (studio_id, family_id, payment_id, credit_note_id, amount_minor, reason, created_by)
    values (p.studio_id, p.family_id, p.id, p_credit_note, take, btrim(p_reason), auth.uid());
    left_ := left_ - take;
  end loop;
end $$;
revoke all on function app.refund_from_invoice(uuid, bigint, text, uuid, uuid) from public, authenticated, anon;

-- p_settle: 'refund' — the whole amount comes off the invoice and goes back
--           to the family as money;
--           'account' — it comes off what the invoice still wants, and any
--           rest is held on the family's account for their next invoices.
create or replace function app.credit_note_internal(p_invoice uuid, p_amount bigint, p_reason text,
                                                    p_settle text, p_refund_first uuid default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare inv invoice; credited bigint; owed bigint; applied bigint; rest bigint; num text; cn uuid;
begin
  select * into inv from invoice where id = p_invoice and deleted_at is null;
  if inv.id is null then raise exception 'NOT_FOUND: invoice' using errcode = 'no_data_found'; end if;
  if inv.status in ('draft', 'void') then
    raise exception 'INVALID: a credit note is for an issued invoice — change or void a draft instead'
      using errcode = 'check_violation';
  end if;
  if p_settle not in ('refund', 'account') then
    raise exception 'INVALID: say whether the money goes back or stays as credit' using errcode = 'check_violation';
  end if;
  if coalesce(btrim(p_reason), '') = '' then
    raise exception 'INVALID: say why the family is being credited' using errcode = 'check_violation';
  end if;
  select coalesce(sum(amount_minor), 0) into credited from credit_note where invoice_id = inv.id;
  if coalesce(p_amount, 0) <= 0 or p_amount > inv.total_minor - credited then
    raise exception 'INVALID: at most % can be credited on this invoice', app.gbp(greatest(inv.total_minor - credited, 0))
      using errcode = 'check_violation';
  end if;

  owed := greatest(inv.total_minor - inv.paid_minor, 0);
  applied := case when p_settle = 'refund' then 0 else least(p_amount, owed) end;
  rest := p_amount - applied;

  perform pg_advisory_xact_lock(hashtext('credit-note-number:' || inv.studio_id::text));
  select 'CN-' || lpad((coalesce(max(nullif(regexp_replace(number, '\D', '', 'g'), '')::int), 1000) + 1)::text, 4, '0')
    into num from credit_note where studio_id = inv.studio_id;

  insert into credit_note (studio_id, family_id, invoice_id, number, amount_minor, reason,
                           applied_minor, refunded_minor, account_minor, created_by)
  values (inv.studio_id, inv.family_id, inv.id, num, p_amount, btrim(p_reason),
          applied, case when p_settle = 'refund' then rest else 0 end,
          case when p_settle = 'account' then rest else 0 end, auth.uid())
  returning id into cn;

  -- The credit itself. Against the invoice it lowers what is owed; held on
  -- account it waits for the next invoice.
  if p_settle = 'refund' or applied > 0 then
    insert into payment (studio_id, family_id, invoice_id, amount_minor, method, provider, succeeded_at,
                         note, recorded_by, credit_note_id)
    values (inv.studio_id, inv.family_id, inv.id, case when p_settle = 'refund' then p_amount else applied end,
            'credit', 'ledger', now(), num || ': ' || btrim(p_reason), auth.uid(), cn);
  end if;
  if p_settle = 'account' and rest > 0 then
    insert into payment (studio_id, family_id, invoice_id, amount_minor, method, provider, succeeded_at,
                         note, recorded_by, credit_note_id)
    values (inv.studio_id, inv.family_id, null, rest, 'credit', 'ledger', now(),
            num || ' (' || inv.number || '): ' || btrim(p_reason), auth.uid(), cn);
  end if;
  -- The money that goes back.
  if p_settle = 'refund' then
    perform app.refund_from_invoice(inv.id, p_amount, p_reason, cn, p_refund_first);
  end if;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (inv.studio_id, auth.uid(), 'credit', 'invoice', inv.id,
          num || ' on ' || inv.number || ', ' || app.gbp(p_amount)
          || case when p_settle = 'refund' then ' refunded' else ' as credit' end || ': ' || btrim(p_reason));

  if p_settle = 'account' and rest > 0 then perform app.allocate_account_credit_internal(inv.family_id); end if;
  return cn;
end $$;
revoke all on function app.credit_note_internal(uuid, bigint, text, text, uuid) from public, authenticated, anon;

create or replace function app.issue_credit_note(p_invoice uuid, p_amount bigint, p_reason text, p_settle text default 'account')
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  perform app.require_admin((select studio_id from invoice where id = p_invoice));
  return app.credit_note_internal(p_invoice, p_amount, p_reason, p_settle);
end $$;

-- Refunds. On an invoice, handing money back means the family was charged
-- less: a credit note, and the invoice stays settled (p_mode 'credit_note',
-- the default). An overpayment is simply handed back. 'mistake' is for a
-- payment recorded in error: it is reversed and the invoice is owed again.
drop function if exists app.refund_payment(uuid, bigint, text);
create function app.refund_payment(p_payment uuid, p_amount_minor bigint, p_reason text,
                                   p_mode text default 'credit_note')
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p payment; left_ bigint; inv invoice; over bigint; plain bigint;
begin
  select * into p from payment where id = p_payment and deleted_at is null and succeeded_at is not null;
  if p.id is null then raise exception 'NOT_FOUND: payment' using errcode = 'no_data_found'; end if;
  perform app.require_admin(p.studio_id);
  if p.method in ('card', 'direct_debit') then
    raise exception 'INVALID: card and direct debit refunds are made with the payment provider'
      using errcode = 'check_violation';
  end if;
  if p.method in ('account', 'credit') then
    raise exception 'INVALID: credit is not money that can be refunded' using errcode = 'check_violation';
  end if;
  if p_mode not in ('credit_note', 'mistake') then
    raise exception 'INVALID: unknown kind of refund' using errcode = 'check_violation';
  end if;
  left_ := p.amount_minor - p.refunded_minor;
  if coalesce(p_amount_minor, 0) <= 0 or p_amount_minor > left_ then
    raise exception 'INVALID: a refund must be between 1p and the % not already refunded', app.gbp(left_)
      using errcode = 'check_violation';
  end if;
  if p.invoice_id is null and p_amount_minor > app.family_available_credit(p.family_id) then
    raise exception 'INVALID: that money has already been applied to invoices' using errcode = 'check_violation';
  end if;
  if coalesce(btrim(p_reason), '') = '' then
    raise exception 'INVALID: say why the payment is being refunded' using errcode = 'check_violation';
  end if;

  if p.invoice_id is not null and p_mode = 'credit_note' then
    select * into inv from invoice where id = p.invoice_id;
    over := greatest(inv.paid_minor - inv.total_minor, 0);
    plain := least(p_amount_minor, over);
  else
    plain := p_amount_minor;
  end if;

  if plain > 0 then
    update payment set refunded_minor = refunded_minor + plain,
                       note = concat_ws(' · ', note, 'Refunded ' || app.gbp(plain) || ': ' || btrim(p_reason))
     where id = p_payment;
    insert into refund (studio_id, family_id, payment_id, amount_minor, reason, created_by)
    values (p.studio_id, p.family_id, p.id, plain, btrim(p_reason), auth.uid());
    insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
    values (p.studio_id, auth.uid(), 'refund', 'payment', p.id,
            app.gbp(plain) || case when p_mode = 'mistake' then ' reversed (recorded by mistake): ' else ' refunded: ' end || btrim(p_reason));
  end if;
  if p_amount_minor > plain then
    perform app.credit_note_internal(p.invoice_id, p_amount_minor - plain, p_reason, 'refund', p.id);
  end if;
end $$;

-- ── 4. Goodwill credit, with a reason, logged ───────────────────────────────
create or replace function app.add_family_credit(p_family uuid, p_amount_minor bigint, p_reason text)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; pid uuid;
begin
  select studio_id into sid from family where id = p_family and deleted_at is null;
  perform app.require_admin(sid);
  if coalesce(btrim(p_reason), '') = '' then
    raise exception 'INVALID: say why the family is being given credit' using errcode = 'check_violation';
  end if;
  pid := app.record_payment(p_family, p_amount_minor, 'credit', null, btrim(p_reason));
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'credit', 'family', p_family, app.gbp(p_amount_minor) || ' credit: ' || btrim(p_reason));
  return pid;
end $$;

grant execute on function app.issue_credit_note(uuid, bigint, text, text),
                          app.refund_payment(uuid, bigint, text, text),
                          app.add_family_credit(uuid, bigint, text) to authenticated;

-- ── 2. Billing runs: one bill per family per period ────────────────────────
-- Live invoices for a period that the line-by-line check cannot see. For a
-- term: any invoice raised for that term (term_id) outside a billing run —
-- hand-made, imported, an opening balance that includes the term's fees —
-- and, with no term, tuition invoices whose lines name no class, dated from
-- four weeks before the term to its end (an opening balance with no term is
-- not counted). For a month: lines
-- that say they cover that month, or undated invoices from that month whose
-- line names the month.
create or replace function app.billing_period_invoices(p_term uuid, p_month date default null)
  returns table (family_id uuid, invoice_ids uuid[], numbers text, total_minor bigint)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with w as (
    select t.id, t.studio_id,
           case when p_month is null then t.starts_on - 28 else date_trunc('month', p_month)::date end w0,
           case when p_month is null then t.ends_on else (date_trunc('month', p_month) + interval '1 month - 1 day')::date end w1,
           date_trunc('month', p_month)::date pm,
           to_char(p_month, 'FMMonth') mname
      from term t where t.id = p_term and t.deleted_at is null)
  select i.family_id, array_agg(i.id order by i.number), string_agg(i.number, ', ' order by i.number),
         sum(i.total_minor)::bigint
    from invoice i, w
   where i.studio_id = w.studio_id and i.deleted_at is null and i.status <> 'void'
     and (
       -- Any invoice the office (or an import) raised for this very term,
       -- other than one from a billing run, which is matched line by line.
       (p_month is null and i.term_id = w.id and i.billing_run_id is null)
     or exists (
       select 1 from invoice_item ii
        where ii.invoice_id = i.id and ii.deleted_at is null and ii.class_id is null
          and ii.kind in ('tuition', 'term_fee')
          and case
                when p_month is null then
                  ii.period_start is null and (
                    i.term_id = w.id
                    or (i.term_id is null and coalesce(i.issued_on, i.due_on, i.created_at::date) between w.w0 and w.w1
                      -- An opening balance with no term does not cover the term.
                      and coalesce(i.note, '') not ilike 'Opening balance%'))
                else
                  ii.period_start = w.pm
                  or (ii.period_start is null and i.term_id is null
                      and coalesce(i.issued_on, i.due_on, i.created_at::date) between w.w0 and w.w1
                      and ii.description ilike '%' || w.mname || '%')
              end))
   group by i.family_id
$$;
revoke all on function app.billing_period_invoices(uuid, date) from public, authenticated, anon;

-- As 0039, with families already billed for the period left out unless the
-- office includes them (p_include).
drop function if exists app.billing_lines(uuid, date);
create function app.billing_lines(p_term uuid, p_month date default null, p_include uuid[] default null)
  returns table (family_id uuid, family_name text, student_id uuid, student_name text,
                 class_id uuid, class_name text, description text, quantity numeric,
                 unit_minor int, discount_minor int, discount_reason text, period_start date)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare sid uuid; t term; m0 date; m1 date; pstart date; skip uuid[];
begin
  select * into t from term where id = p_term and deleted_at is null;
  sid := t.studio_id;
  perform app.require_admin(sid);
  if p_month is not null then
    m0 := greatest(date_trunc('month', p_month)::date, t.starts_on);
    m1 := least((date_trunc('month', p_month) + interval '1 month - 1 day')::date, t.ends_on);
    if m0 > m1 then raise exception 'INVALID: that month is outside the term' using errcode = 'check_violation'; end if;
    pstart := date_trunc('month', p_month)::date;
  else
    m0 := t.starts_on; m1 := t.ends_on; pstart := t.starts_on;
  end if;
  skip := array(select g.family_id from app.billing_period_invoices(p_term, p_month) g
                 where not (g.family_id = any(coalesce(p_include, '{}'::uuid[]))));
  return query
  with base as (
    select f.id fam, f.name fname, s.id stu, s.first_name || ' ' || s.last_name sname,
           c.id cls, c.name cname, c.pricing,
           coalesce(e.price_minor, c.price_minor) price, greatest(e.started_on, m0) from_day,
           (select count(*) from class_session cs where cs.class_id = c.id and cs.deleted_at is null and cs.status <> 'cancelled'
              and cs.starts_at::date between m0 and m1) total_sessions,
           (select count(*) from class_session cs where cs.class_id = c.id and cs.deleted_at is null and cs.status <> 'cancelled'
              and cs.starts_at::date between greatest(e.started_on, m0) and m1) left_sessions
      from enrolment e
      join class c on c.id = e.class_id and c.deleted_at is null and c.term_id = t.id
      join student s on s.id = e.student_id and s.deleted_at is null
      join family f on f.id = s.family_id and f.deleted_at is null and not f.is_prospect
     where e.deleted_at is null and e.status = 'active' and e.started_on <= m1
       and coalesce(e.price_minor, c.price_minor) > 0
       and (case when p_month is null then c.pricing in ('term', 'one_off') else c.pricing = 'monthly' end)
       -- Already billed for this period by an invoice that does not name the class.
       and not (f.id = any(skip))
       -- Already billed for this period (a live invoice line for this child and class).
       and not exists (
         select 1 from invoice_item ii join invoice i on i.id = ii.invoice_id
          where ii.student_id = s.id and ii.class_id = c.id and ii.deleted_at is null
            and i.deleted_at is null and i.status not in ('void', 'refunded') and i.term_id = t.id
            and (p_month is null or ii.period_start = pstart))
  ),
  priced as (
    select b.*, 1::numeric qty,
      case when b.pricing in ('term', 'monthly') and b.from_day > m0 and b.total_sessions > 0
           then round(b.price::numeric * b.left_sessions / b.total_sessions)::int else b.price end unit,
      case when b.pricing = 'one_off' then b.cname || ' — course fee'
           when b.from_day > m0 and b.total_sessions > 0
             then format('%s — %s, %s of %s classes from %s', b.cname,
                         case when p_month is null then t.name else to_char(pstart, 'FMMonth YYYY') end,
                         b.left_sessions, b.total_sessions, to_char(b.from_day, 'FMDD Mon'))
           else b.cname || ' — ' || case when p_month is null then t.name else to_char(pstart, 'FMMonth YYYY') end end descr
      from base b
  ),
  ranked as (
    select p.*,
      dense_rank() over (partition by p.fam order by child_total desc, p.stu) child_rank,
      row_number() over (partition by p.stu order by p.unit * p.qty desc, p.cls) class_rank
      from (select p.*, sum(p.unit * p.qty) over (partition by p.stu) child_total from priced p) p
  ),
  rules as (
    select (select percent from discount_rule where studio_id = sid and kind = 'sibling' and enabled and deleted_at is null) sib_pct,
           (select from_nth from discount_rule where studio_id = sid and kind = 'sibling' and enabled and deleted_at is null) sib_n,
           (select percent from discount_rule where studio_id = sid and kind = 'multi_class' and enabled and deleted_at is null) mc_pct,
           (select from_nth from discount_rule where studio_id = sid and kind = 'multi_class' and enabled and deleted_at is null) mc_n
  ),
  disc as (
    select r.*,
      case when rules.sib_pct is not null and r.child_rank >= rules.sib_n then rules.sib_pct else 0 end sib,
      case when rules.mc_pct is not null and r.class_rank >= rules.mc_n then rules.mc_pct else 0 end mc,
      (select fd.pct from app.family_discounts_on(r.fam, m0, m1) fd) fam_pct
      from ranked r, rules
  )
  select d.fam, d.fname, d.stu, d.sname, d.cls, d.cname, d.descr, d.qty, d.unit,
         round(d.unit * d.qty * (1 - (1 - greatest(d.sib, d.mc) / 100.0) * (1 - d.fam_pct / 100.0)))::int,
         nullif(concat_ws(' + ',
           case when greatest(d.sib, d.mc) = 0 then null
                when d.sib >= d.mc then d.sib || '% sibling discount' else d.mc || '% multi-class discount' end,
           case when d.fam_pct > 0 then d.fam_pct || '% discount' end), ''),
         pstart
    from disc d
   order by d.fname, d.sname, d.cname;
end $$;

-- Who the run leaves out, what they were already billed, and what the run
-- would raise for them if included anyway.
create or replace function app.billing_skipped(p_term uuid, p_month date default null)
  returns table (family_id uuid, family_name text, invoices text, invoice_ids uuid[],
                 billed_minor bigint, would_raise_minor bigint)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare g uuid[];
begin
  perform app.require_admin((select studio_id from term where id = p_term));
  g := array(select x.family_id from app.billing_period_invoices(p_term, p_month) x);
  return query
  select b.family_id, f.name, b.numbers, b.invoice_ids, b.total_minor, l.amt
    from app.billing_period_invoices(p_term, p_month) b
    join family f on f.id = b.family_id
    join (select l.family_id, sum(round(l.quantity * l.unit_minor) - l.discount_minor)::bigint amt
            from app.billing_lines(p_term, p_month, g) l where l.family_id = any(g) group by l.family_id) l
      on l.family_id = b.family_id
   order by f.name;
end $$;

drop function if exists app.create_billing_run(uuid, date, date);
create function app.create_billing_run(p_term uuid, p_due date default null, p_month date default null,
                                       p_include uuid[] default null, p_reason text default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; run uuid; fam record; inv uuid; n int := 0; tot bigint := 0; fixed int;
        pm date := date_trunc('month', p_month)::date; t term; inc uuid[]; o record;
begin
  select * into t from term where id = p_term and deleted_at is null;
  sid := t.studio_id;
  perform app.require_admin(sid);
  if not app.studio_writable(sid) then
    raise exception 'FORBIDDEN: this school is read-only' using errcode = 'insufficient_privilege';
  end if;
  if exists (select 1 from billing_run where term_id = p_term and status = 'draft' and period_month is not distinct from pm) then
    raise exception 'INVALID: there is already a draft run for this period — issue or discard it first' using errcode = 'check_violation';
  end if;
  -- Only families that really were skipped count as overrides.
  inc := array(select g.family_id from app.billing_period_invoices(p_term, pm) g
                where g.family_id = any(coalesce(p_include, '{}'::uuid[])));
  if cardinality(inc) > 0 and length(coalesce(btrim(p_reason), '')) < 3 then
    raise exception 'INVALID: say why these families should be billed again for this period' using errcode = 'check_violation';
  end if;

  insert into billing_run (studio_id, term_id, due_on, created_by, period_month)
  values (sid, p_term, coalesce(p_due, current_date + 14), auth.uid(), pm) returning id into run;

  for fam in
    select l.family_id, jsonb_agg(jsonb_build_object(
             'kind', 'tuition', 'description', l.description, 'quantity', l.quantity,
             'unit_minor', l.unit_minor, 'discount_minor', l.discount_minor,
             'student_id', l.student_id, 'class_id', l.class_id)) items, min(l.period_start) ps
      from app.billing_lines(p_term, pm, inc) l group by l.family_id
  loop
    select fd.fixed into fixed from app.family_discounts_on(fam.family_id, coalesce(pm, t.starts_on),
                                                         coalesce((pm + interval '1 month - 1 day')::date, t.ends_on)) fd;
    inv := app.create_invoice(fam.family_id, fam.items, coalesce(p_due, current_date + 14), null,
                              least(coalesce(fixed, 0), (select sum((x ->> 'unit_minor')::int * (x ->> 'quantity')::numeric - (x ->> 'discount_minor')::int)
                                                          from jsonb_array_elements(fam.items) x)::int),
                              false, p_term);
    update invoice set billing_run_id = run where id = inv;
    update invoice_item set period_start = fam.ps where invoice_id = inv;
    n := n + 1;
    tot := tot + (select total_minor from invoice where id = inv);
  end loop;
  if n = 0 then
    delete from billing_run where id = run;
    raise exception 'INVALID: everyone has already been invoiced for this period' using errcode = 'check_violation';
  end if;
  update billing_run set invoice_count = n, total_minor = tot where id = run;
  for o in select g.family_id, g.numbers from app.billing_period_invoices(p_term, pm) g where g.family_id = any(inc) loop
    insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
    values (sid, auth.uid(), 'override', 'family', o.family_id,
            'Billed again for ' || coalesce(to_char(pm, 'FMMonth YYYY'), t.name) || ' despite ' || o.numbers || ': ' || btrim(p_reason));
  end loop;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'create', 'billing_run', run, n || ' draft invoices' || coalesce(' for ' || to_char(pm, 'FMMonth YYYY'), ''));
  return run;
end $$;

revoke all on function app.billing_lines(uuid, date, uuid[]), app.billing_skipped(uuid, date),
  app.create_billing_run(uuid, date, date, uuid[], text) from public;
grant execute on function app.billing_lines(uuid, date, uuid[]), app.billing_skipped(uuid, date),
  app.create_billing_run(uuid, date, date, uuid[], text) to authenticated;

-- ── 3. Ending a family discount ─────────────────────────────────────────────
alter table family_discount add column ended_at timestamptz;
alter table family_discount add column ended_by uuid references user_account(id) on delete set null;

-- An ended discount applies to no run from then on, whatever its dates said.
create or replace function app.family_discounts_on(p_family uuid, p_from date, p_to date)
  returns table (pct int, fixed int)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(max(amount) filter (where kind = 'percent'), 0)::int, coalesce(max(amount) filter (where kind = 'fixed'), 0)::int
    from family_discount where family_id = p_family and deleted_at is null and ended_at is null
     and starts_on <= p_to and (ends_on is null or ends_on >= p_from);
$$;

create or replace function app.end_family_discount(p_id uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare d family_discount; fam text;
begin
  select * into d from family_discount where id = p_id and deleted_at is null;
  if d.id is null then raise exception 'NOT_FOUND: that discount' using errcode = 'no_data_found'; end if;
  perform app.require_admin(d.studio_id);
  if d.ended_at is not null then
    raise exception 'INVALID: that discount has already ended' using errcode = 'check_violation';
  end if;
  update family_discount
     set ended_at = now(), ended_by = auth.uid(),
         ends_on = greatest(starts_on, least(coalesce(ends_on, current_date), current_date))
   where id = p_id;
  select name into fam from family where id = d.family_id;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (d.studio_id, auth.uid(), 'end', 'family_discount', d.id,
          fam || ': ' || case when d.kind = 'percent' then d.amount || '%' else app.gbp(d.amount) end || ' discount ended');
end $$;
revoke all on function app.end_family_discount(uuid) from public;
grant execute on function app.end_family_discount(uuid) to authenticated;

-- ── 5. Paying by bank transfer ──────────────────────────────────────────────
create table studio_bank_details (
  studio_id      uuid primary key references studio(id) on delete cascade,
  payee_name     text not null check (length(btrim(payee_name)) between 2 and 140),
  sort_code      text not null check (sort_code ~ '^\d{2}-\d{2}-\d{2}$'),
  account_number text not null check (account_number ~ '^\d{8}$'),
  iban           text check (iban is null or iban ~ '^[A-Z]{2}\d{2}[A-Z0-9]{11,30}$'),
  updated_by     uuid references user_account(id) on delete set null,
  updated_at     timestamptz not null default now()
);
alter table studio_bank_details enable row level security; alter table studio_bank_details force row level security;
-- Everyone at the school may read them: families need them to pay.
create policy bank_details_read on studio_bank_details for select using (studio_id in (select app.studio_ids()));
grant select on studio_bank_details to authenticated;
grant all on studio_bank_details to service_role;

-- Only the owner changes where the money goes.
create or replace function app.set_bank_details(p_studio uuid, p_payee text, p_sort_code text,
                                                p_account text, p_iban text default null)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sc text := regexp_replace(coalesce(p_sort_code, ''), '\D', '', 'g');
        acc text := regexp_replace(coalesce(p_account, ''), '\D', '', 'g');
        ib text := nullif(upper(regexp_replace(coalesce(p_iban, ''), '\s', '', 'g')), '');
begin
  if p_studio is null or not app.has_role(p_studio, 'owner') then
    raise exception 'FORBIDDEN: only the studio owner can change the bank details' using errcode = 'insufficient_privilege';
  end if;
  if coalesce(btrim(p_payee), '') = '' and sc = '' and acc = '' and ib is null then
    delete from studio_bank_details where studio_id = p_studio;
  else
    if length(coalesce(btrim(p_payee), '')) < 2 then
      raise exception 'INVALID: enter the name on the account' using errcode = 'check_violation';
    end if;
    if length(sc) <> 6 then raise exception 'INVALID: a sort code has six digits' using errcode = 'check_violation'; end if;
    if length(acc) <> 8 then raise exception 'INVALID: an account number has eight digits' using errcode = 'check_violation'; end if;
    if ib is not null and ib !~ '^[A-Z]{2}\d{2}[A-Z0-9]{11,30}$' then
      raise exception 'INVALID: that IBAN does not look right' using errcode = 'check_violation';
    end if;
    insert into studio_bank_details (studio_id, payee_name, sort_code, account_number, iban, updated_by, updated_at)
    values (p_studio, btrim(p_payee), substr(sc, 1, 2) || '-' || substr(sc, 3, 2) || '-' || substr(sc, 5, 2), acc, ib, auth.uid(), now())
    on conflict (studio_id) do update set payee_name = excluded.payee_name, sort_code = excluded.sort_code,
      account_number = excluded.account_number, iban = excluded.iban, updated_by = excluded.updated_by, updated_at = now();
  end if;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p_studio, auth.uid(), 'update', 'studio', p_studio, 'Bank details for payments changed');
end $$;
revoke all on function app.set_bank_details(uuid, text, text, text, text) from public;
grant execute on function app.set_bank_details(uuid, text, text, text, text) to authenticated;

-- One reference for paying several invoices at once: the family's name and
-- the end of its id, short enough for any banking app (UK limit 18).
create or replace function app.payment_reference(p_name text, p_id uuid) returns text
  language sql immutable as $$
  select coalesce(nullif(upper(left(regexp_replace(regexp_replace(coalesce(p_name, ''), '\s+family\s*$', '', 'i'), '[^A-Za-z]', '', 'g'), 10)), ''), 'FAMILY')
         || '-' || upper(right(replace(p_id::text, '-', ''), 4))
$$;

-- ── 6. Notifications about money and places ─────────────────────────────────
-- What has already been announced, so nothing is said twice.
create table invoice_notice (
  invoice_id uuid not null references invoice(id) on delete cascade,
  kind       text not null check (kind in ('issued', 'due_soon')),
  sent_at    timestamptz not null default now(),
  primary key (invoice_id, kind)
);
alter table invoice_notice enable row level security; alter table invoice_notice force row level security;
grant all on invoice_notice to service_role;

-- A new invoice. Deferred to the end of the transaction, so the lines (and
-- any credit taken off) are in place when the total is read. Invoices dated
-- in the past (an import, the demo history) are not announced.
create or replace function app.on_invoice_issued_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare i invoice; what text;
begin
  select * into i from invoice where id = new.id;
  if i.id is null or i.deleted_at is not null or i.status not in ('issued', 'part_paid', 'paid') then return null; end if;
  if coalesce(i.issued_on, current_date) < current_date - 1 then return null; end if;
  insert into invoice_notice (invoice_id, kind) values (i.id, 'issued') on conflict do nothing;
  if not found then return null; end if;
  select string_agg(description, ', ' order by created_at) into what from invoice_item
   where invoice_id = i.id and deleted_at is null;
  perform app.notify_family(i.family_id, 'invoice_issued',
    'New invoice ' || i.number || ' ' || app.gbp(i.total_minor)
      || case when i.status = 'paid' then ', paid from your credit' else ' due ' || to_char(i.due_on, 'FMDD Mon') end,
    left(what, 140), '/family/payments');
  return null;
end $$;
create constraint trigger invoice_issued_notify after insert or update of status on invoice
  deferrable initially deferred
  for each row execute function app.on_invoice_issued_notify();

-- Money received (not credit moving about inside the ledger).
create or replace function app.on_payment_received_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare num text;
begin
  if new.succeeded_at is null or new.method not in ('card', 'direct_debit', 'bank_transfer', 'cash') then return null; end if;
  if tg_op = 'UPDATE' and old.succeeded_at is not null then return null; end if;
  select number into num from invoice where id = new.invoice_id;
  perform app.notify_family(new.family_id, 'payment_received', 'Payment received: ' || app.gbp(new.amount_minor),
    case when num is not null then 'Paid towards ' || num || '. Thank you.' else 'Held on your account for your next invoice. Thank you.' end,
    '/family/payments');
  return null;
end $$;
create trigger payment_received_notify after insert or update of succeeded_at on payment
  for each row execute function app.on_payment_received_notify();

-- Invoices due within three days. Each invoice is mentioned once. A family
-- calling it hears about their own invoices (the bell is where they look);
-- the office, or a scheduled job (no user), covers the whole school.
-- Unlike app.notify_family this does not skip the caller: they are asking.
create or replace function app.notify_invoices_due(p_studio uuid default null) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r record; g record; n int := 0;
begin
  for r in select i.* from invoice i
            where i.deleted_at is null and i.status in ('issued', 'part_paid') and i.total_minor > i.paid_minor
              and i.due_on between current_date and current_date + 3
              and (p_studio is null or i.studio_id = p_studio)
              and (auth.uid() is null or app.is_admin(i.studio_id) or i.family_id in (select app.guardian_family_ids()))
              and not exists (select 1 from invoice_notice x where x.invoice_id = i.id and x.kind = 'due_soon')
  loop
    insert into invoice_notice (invoice_id, kind) values (r.id, 'due_soon');
    for g in select gu.studio_id, gu.user_id from guardian gu
              where gu.family_id = r.family_id and gu.user_id is not null and gu.deleted_at is null loop
      continue when not app.wants(g.user_id, 'invoice_issued', 'in_app');
      insert into notification (studio_id, user_id, kind, title, body, href)
      values (g.studio_id, g.user_id, 'invoice_issued',
              r.number || ' is due ' || case when r.due_on = current_date then 'today' when r.due_on = current_date + 1 then 'tomorrow'
                                             else 'on ' || to_char(r.due_on, 'FMDay DD Mon') end,
              app.gbp(r.total_minor - r.paid_minor) || ' to pay. Bank details are in Payments.', '/family/payments');
    end loop;
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function app.notify_invoices_due(uuid) from public;
grant execute on function app.notify_invoices_due(uuid) to authenticated, service_role;

-- A place confirmed for an event, competition or show.
create or replace function app.on_participant_confirmed_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare ev studio_event; s student;
begin
  if new.status <> 'confirmed' or new.deleted_at is not null then return null; end if;
  if tg_op = 'UPDATE' and old.status = 'confirmed' then return null; end if;
  select * into ev from studio_event where id = new.event_id;
  select * into s from student where id = new.student_id;
  if ev.id is null or s.id is null or ev.starts_at < now() then return null; end if;
  perform app.notify_family(s.family_id, 'event_invite', s.first_name || '’s place is confirmed: ' || ev.title,
    to_char(ev.starts_at, 'FMDay DD FMMonth') || coalesce(' · ' || ev.venue, '')
      || case when coalesce(ev.cost_minor, 0) > 0 then ' · fee ' || app.gbp(ev.cost_minor) else '' end,
    '/family/events');
  return null;
end $$;
create trigger participant_confirmed_notify after insert or update of status on event_participant
  for each row execute function app.on_participant_confirmed_notify();

-- ── 7. Private lessons are charged, and families see what is coming ────────
-- A confirmed (published) private lesson with a price raises a draft invoice
-- for the office to check and send. A changed price updates the draft; a
-- cancelled lesson takes its draft away. Anything already sent is left to
-- the office (a credit note).
create or replace function app.on_private_lesson_charge() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; it record; inv uuid; descr text;
begin
  if new.kind <> 'private_lesson' or new.student_id is null then return null; end if;
  -- Loading history (an import, the demo) raises nothing.
  if auth.uid() is null and current_setting('app.quiet', true) = 'on' then return null; end if;
  select * into s from student where id = new.student_id;
  descr := 'Private lesson — ' || s.first_name || ', ' || to_char(new.starts_at, 'FMDy DD Mon');
  select ii.id, ii.invoice_id, i.status into it from invoice_item ii join invoice i on i.id = ii.invoice_id
   where ii.event_id = new.id and ii.deleted_at is null and i.deleted_at is null and i.status <> 'void'
   order by i.created_at desc limit 1;

  if new.status = 'published' and new.deleted_at is null and coalesce(new.cost_minor, 0) > 0 then
    if it.id is null then
      inv := app.create_invoice_internal(s.family_id, jsonb_build_array(jsonb_build_object(
               'kind', 'private_lesson', 'description', descr, 'quantity', 1,
               'unit_minor', new.cost_minor, 'student_id', s.id)),
             greatest(new.starts_at::date, current_date + 7), null, 0, false, null);
      update invoice_item set event_id = new.id where invoice_id = inv;
    elsif it.status = 'draft' then
      update invoice_item set unit_minor = new.cost_minor, description = descr where id = it.id;
    end if;
  elsif it.id is not null and it.status = 'draft' then
    update invoice set deleted_at = now() where id = it.invoice_id and status = 'draft';
  end if;
  return null;
end $$;
create trigger private_lesson_charge after insert or update of status, cost_minor, starts_at, deleted_at on studio_event
  for each row execute function app.on_private_lesson_charge();

-- Everything a family can expect to pay soon, per child, with its state:
-- 'expected' (nothing sent yet), 'invoiced' or 'paid'.
create or replace function app.upcoming_costs(p_family uuid default null)
  returns table (family_id uuid, student_id uuid, child text, kind text, title text, due_on date,
                 amount_minor bigint, state text, invoice_number text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare fams uuid[]; nt term; cur term; nm date := (date_trunc('month', current_date) + interval '1 month')::date;
begin
  if p_family is not null then
    if not (p_family in (select app.guardian_family_ids())
            or app.is_admin((select f.studio_id from family f where f.id = p_family))) then
      raise exception 'FORBIDDEN: not your family' using errcode = 'insufficient_privilege';
    end if;
    fams := array[p_family];
  else
    fams := array(select app.guardian_family_ids());
  end if;

  return query
  with kids as (
    select s.id, s.family_id, s.first_name, s.studio_id from student s
     where s.family_id = any(fams) and s.deleted_at is null
  ),
  inv_state as (
    -- The state of an invoice line, by what it is for.
    select ii.student_id, ii.event_id, ii.class_id, ii.period_start, i.term_id, i.number, i.due_on, i.status
      from invoice_item ii join invoice i on i.id = ii.invoice_id
     where ii.deleted_at is null and i.deleted_at is null and i.status <> 'void'
       and i.family_id = any(fams)
  ),
  nxt as (
    select t.* from term t where t.deleted_at is null and t.starts_on > current_date
       and t.studio_id in (select k.studio_id from kids k)
     order by t.starts_on limit 1
  ),
  items as (
    -- Next term's fees: classes already set up for it, or an estimate from
    -- this term's term-priced classes.
    select k.family_id, k.id sid, k.first_name, 'term'::text kd,
           c.name || ' — ' || t.name title, t.starts_on d, coalesce(e.price_minor, c.price_minor)::bigint amt,
           x.status st, x.number num
      from kids k join enrolment e on e.student_id = k.id and e.deleted_at is null and e.status = 'active'
      join class c on c.id = e.class_id and c.deleted_at is null and c.pricing in ('term', 'one_off')
      join nxt t on t.id = c.term_id
      left join lateral (select s.status, s.number from inv_state s where s.student_id = k.id and s.class_id = c.id
                          and s.term_id = t.id order by s.status = 'paid' desc limit 1) x on true
     where coalesce(e.price_minor, c.price_minor) > 0
    union all
    select k.family_id, k.id, k.first_name, 'term',
           coalesce((select t.name from nxt t), 'Next term') || ' fees (estimate)',
           (select t.starts_on from nxt t),
           sum(coalesce(e.price_minor, c.price_minor))::bigint, null, null
      from kids k join enrolment e on e.student_id = k.id and e.deleted_at is null and e.status = 'active'
      join class c on c.id = e.class_id and c.deleted_at is null and c.pricing = 'term'
      join term t on t.id = c.term_id and current_date between t.starts_on and t.ends_on
     where not exists (select 1 from enrolment e2 join class c2 on c2.id = e2.class_id join nxt n on n.id = c2.term_id
                        where e2.student_id = k.id and e2.deleted_at is null)
     group by k.family_id, k.id, k.first_name
    union all
    -- Next month's fee for monthly classes.
    select k.family_id, k.id, k.first_name, 'month', c.name || ' — ' || to_char(nm, 'FMMonth'), nm,
           coalesce(e.price_minor, c.price_minor)::bigint, x.status, x.number
      from kids k join enrolment e on e.student_id = k.id and e.deleted_at is null and e.status = 'active'
      join class c on c.id = e.class_id and c.deleted_at is null and c.pricing = 'monthly'
      join term t on t.id = c.term_id and nm between t.starts_on and t.ends_on
      left join lateral (select s.status, s.number from inv_state s where s.student_id = k.id and s.class_id = c.id
                          and s.period_start = nm limit 1) x on true
     where coalesce(e.price_minor, c.price_minor) > 0
    union all
    -- Confirmed events, competitions and shows with a fee.
    select k.family_id, k.id, k.first_name, ev.kind::text, ev.title, coalesce(x.due_on, ev.starts_at::date),
           ev.cost_minor::bigint, x.status, x.number
      from kids k join event_participant p on p.student_id = k.id and p.status = 'confirmed' and p.deleted_at is null
      join studio_event ev on ev.id = p.event_id and ev.deleted_at is null and ev.status <> 'cancelled'
      left join lateral (select s.status, s.number, s.due_on from inv_state s where s.event_id = ev.id and s.student_id = k.id
                          order by s.status = 'paid' desc limit 1) x on true
     where coalesce(ev.cost_minor, 0) > 0 and ev.kind <> 'private_lesson'
       and (ev.starts_at >= current_date or (x.status is not null and x.status <> 'paid'))
    union all
    -- Private lessons.
    select k.family_id, k.id, k.first_name, 'private_lesson', 'Private lesson', coalesce(x.due_on, ev.starts_at::date),
           ev.cost_minor::bigint, x.status, x.number
      from kids k join studio_event ev on ev.student_id = k.id and ev.kind = 'private_lesson'
                   and ev.deleted_at is null and ev.status = 'published'
      left join lateral (select s.status, s.number, s.due_on from inv_state s where s.event_id = ev.id
                          order by s.status = 'paid' desc limit 1) x on true
     where coalesce(ev.cost_minor, 0) > 0
       and (ev.starts_at >= current_date or (x.status is not null and x.status not in ('paid', 'draft')))
    union all
    -- Exams entered.
    select k.family_id, k.id, k.first_name, 'exam', x0.board || ' ' || en.grade || ' exam', coalesce(i.due_on, x0.exam_on),
           en.fee_minor::bigint, i.status, i.number
      from kids k join exam_entry en on en.student_id = k.id and en.status = 'entered' and en.fee_minor > 0
      join exam_session x0 on x0.id = en.session_id and x0.deleted_at is null
      left join invoice i on i.id = en.invoice_id and i.deleted_at is null and i.status <> 'void'
     where x0.exam_on >= current_date or (i.status is not null and i.status <> 'paid')
    union all
    -- Costumes for upcoming shows (the office collects these separately).
    select k.family_id, k.id, k.first_name, 'costume', ci.name || ' — ' || ev.title, ev.starts_at::date,
           ci.price_minor::bigint, null, null
      from kids k join costume_order co on co.student_id = k.id and co.status <> 'returned'
      join costume_item ci on ci.id = co.item_id and ci.deleted_at is null and ci.price_minor > 0
      join studio_event ev on ev.id = ci.event_id and ev.deleted_at is null and ev.starts_at >= current_date
  )
  select r.family_id, r.sid, r.first_name, r.kd, r.title, r.d, r.amt,
         case when r.st = 'paid' then 'paid' when r.st in ('issued', 'part_paid', 'refunded') then 'invoiced' else 'expected' end,
         case when r.st in ('issued', 'part_paid', 'refunded', 'paid') then r.num end
    from items r
   order by r.first_name, r.d nulls last, r.title;
end $$;
revoke all on function app.upcoming_costs(uuid) from public;
grant execute on function app.upcoming_costs(uuid) to authenticated;

-- ── 8. Payment reminders, many families at once ─────────────────────────────
-- The same words for everyone, filled in per family from what they owe:
-- {{guardian_name}}, {{amount}}, {{invoice_number}}, {{due_date}}.
create or replace function app.fill_payment_reminder(p_family uuid, p_text text) returns text
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare f family; who text; amt bigint; nums text; due date;
begin
  select * into f from family where id = p_family and deleted_at is null;
  perform app.require_admin(f.studio_id);
  select split_part(full_name, ' ', 1) into who from guardian
   where family_id = p_family and deleted_at is null order by is_primary desc, created_at limit 1;
  select sum(total_minor - paid_minor), string_agg(number, ', ' order by due_on, number), min(due_on)
    into amt, nums, due from invoice
   where family_id = p_family and deleted_at is null and status in ('issued', 'part_paid', 'refunded')
     and total_minor > paid_minor and due_on < current_date;
  if amt is null then
    select sum(total_minor - paid_minor), string_agg(number, ', ' order by due_on, number), min(due_on)
      into amt, nums, due from invoice
     where family_id = p_family and deleted_at is null and status in ('issued', 'part_paid', 'refunded')
       and total_minor > paid_minor;
  end if;
  return replace(replace(replace(replace(coalesce(p_text, ''),
           '{{guardian_name}}', coalesce(who, 'there')),
           '{{amount}}', app.gbp(coalesce(amt, 0))),
           '{{invoice_number}}', coalesce(nums, '')),
           '{{due_date}}', coalesce(to_char(due, 'FMDD Mon'), ''));
end $$;

create or replace function app.send_payment_reminders(p_families uuid[], p_subject text, p_body text) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare fid uuid; f family; n int := 0; subj text; body text; cid uuid; owed bigint;
begin
  if length(coalesce(btrim(p_body), '')) < 10 or coalesce(btrim(p_subject), '') = '' then
    raise exception 'INVALID: a reminder needs a subject and a message' using errcode = 'check_violation';
  end if;
  foreach fid in array coalesce(p_families, '{}'::uuid[]) loop
    select * into f from family where id = fid and deleted_at is null;
    continue when f.id is null;
    perform app.require_admin(f.studio_id);
    select sum(total_minor - paid_minor) into owed from invoice
     where family_id = fid and deleted_at is null and status in ('issued', 'part_paid', 'refunded') and total_minor > paid_minor;
    continue when coalesce(owed, 0) <= 0;
    subj := app.fill_payment_reminder(fid, p_subject);
    body := app.fill_payment_reminder(fid, p_body);
    insert into communication (studio_id, kind, channel, family_id, subject, body, sent_by)
    values (f.studio_id, 'direct', 'in_app', fid, subj, body, auth.uid()) returning id into cid;
    insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
    values (f.studio_id, auth.uid(), 'remind', 'family', fid, 'Payment reminder, ' || app.gbp(owed) || ' owed');
    n := n + 1;
  end loop;
  return n;
end $$;
-- When the family was last sent one (the audit trail itself is the owner's).
create or replace function app.last_payment_reminder(p_family uuid) returns timestamptz
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select max(a.at) from audit_log a join family f on f.id = a.entity_id
   where a.entity = 'family' and a.entity_id = p_family and a.action = 'remind' and app.is_admin(f.studio_id)
$$;

revoke all on function app.fill_payment_reminder(uuid, text), app.send_payment_reminders(uuid[], text, text),
  app.last_payment_reminder(uuid) from public;
grant execute on function app.fill_payment_reminder(uuid, text), app.send_payment_reminders(uuid[], text, text),
  app.last_payment_reminder(uuid) to authenticated;

-- ── 0046_family_fixes.sql ─────────────────────────────────────────────────
-- ============================================================================
-- 0046 · Family fixes from the end-user panel review
-- ----------------------------------------------------------------------------
--   UR-03  Invitations link the guardian record the office already holds.
--   UR-05  A guardian edits only their own row, and only contact fields.
--   UR-06  A public adult drop-in books the adult, never a child; every
--          booking path enforces the class's age limits.
--   UR-16  Parents approve, or switch off, a teenager's own login; the
--          school sets the minimum age (13–18).
--   UR-17  Shared care: each guardian's messages to the studio are private
--          to them and the office; the office can restrict what a guardian
--          sees; each child has a collection list the teacher sees.
--   UR-21  Adult participants: a student row flagged as adult, linked to the
--          guardian row that is the same person. They sign in as that
--          guardian and use the family screens for their own bookings.
--   UR-54  Out-of-age class requests are refused with a clear reason.
-- ============================================================================

-- ── Columns ────────────────────────────────────────────────────────────────
alter table student add column is_adult boolean not null default false;
-- The guardian row that is this same person (an adult participant).
alter table student add column self_guardian_id uuid references guardian(id) on delete set null;
-- Who last switched a teenager's login off, and when (UR-16).
alter table student add column login_switched_off_by uuid references user_account(id) on delete set null;
alter table student add column login_switched_off_at timestamptz;
create unique index student_self_guardian_unique on student (self_guardian_id)
  where self_guardian_id is not null and deleted_at is null;

-- How a booking arrived, for the office (UR-06).
alter table drop_in_booking add column source_note text;

-- A direct message that belongs to one guardian's conversation with the
-- studio (UR-17). Null means the whole family sees it, as before.
alter table communication add column private_to uuid references user_account(id) on delete set null;

-- ── UR-06 · Age limits on every booking path ───────────────────────────────
create or replace function app.age_label(p_min smallint, p_max smallint) returns text
  language sql immutable as $$
  select case when p_min is not null and p_max is not null then 'ages ' || p_min || '–' || p_max
              when p_min is not null then 'ages ' || p_min || ' and over'
              else 'ages up to ' || p_max end
$$;

-- Raises when a person of this date of birth is outside the class's range on
-- the given day. Ages are whole years, as on the timetable.
--
-- p_office: the school office may place a child just outside a children's
-- range on purpose (moving up early, an imported history), but nobody puts
-- an under-18 into an adult class, or an adult into a children's class.
create or replace function app.check_class_age(p_class uuid, p_dob date, p_on date, p_name text, p_office boolean default false)
  returns void
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare c class; yrs int;
begin
  select * into c from class where id = p_class;
  if c.id is null or (c.age_min is null and c.age_max is null) or p_dob is null then return; end if;
  yrs := extract(year from age(coalesce(p_on, current_date), p_dob));
  if p_office and not ((c.age_min >= 18 and yrs < 18) or (c.age_max < 18 and yrs >= 18)) then return; end if;
  if (c.age_min is not null and yrs < c.age_min) or (c.age_max is not null and yrs > c.age_max) then
    raise exception 'INVALID: % is %, and % is for %', coalesce(p_name, 'This dancer'), yrs, c.name,
      app.age_label(c.age_min, c.age_max) using errcode = 'check_violation';
  end if;
end $$;

-- One trigger for enrolments, waiting lists, trials and drop-ins: every path,
-- whichever function or screen it comes from. Trusted server jobs
-- (service_role: the seed) are exempt; families, the public, students and
-- teachers are held to the class's range; the office to the adult boundary.
create or replace function app.enforce_class_age() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; on_day date; cls uuid; dob date; nm text;
begin
  if coalesce(current_setting('role', true), 'none') not in ('authenticated', 'anon') then return new; end if;
  if tg_table_name <> 'drop_in_booking' then cls := new.class_id; end if;
  if tg_table_name = 'enrolment' then
    if new.status <> 'active' then return new; end if;
    if tg_op = 'UPDATE' and new.class_id = old.class_id and new.student_id = old.student_id and old.status = 'active' then
      return new;
    end if;
    on_day := greatest(coalesce(new.started_on, current_date), current_date);
  elsif tg_table_name = 'waitlist_entry' then
    if new.status not in ('waiting', 'offered') then return new; end if;
    if tg_op = 'UPDATE' and new.class_id = old.class_id and new.student_id = old.student_id then return new; end if;
    on_day := current_date;
  elsif tg_table_name = 'trial' then
    if new.status not in ('requested', 'booked') then return new; end if;
    if tg_op = 'UPDATE' and new.class_id = old.class_id and new.student_id is not distinct from old.student_id
       and new.session_id is not distinct from old.session_id then return new; end if;
    select starts_at::date into on_day from class_session where id = new.session_id;
  else -- drop_in_booking
    if new.status not in ('booked', 'held') then return new; end if;
    select cs.class_id, cs.starts_at::date into cls, on_day from class_session cs where cs.id = new.session_id;
  end if;
  if tg_table_name = 'trial' and new.student_id is null then
    select e.child_dob, e.child_name into dob, nm from enquiry e where e.id = new.enquiry_id;
  else
    select * into s from student where id = new.student_id;
    dob := s.date_of_birth; nm := s.first_name;
  end if;
  perform app.check_class_age(cls, dob, on_day, nm, app.is_admin((select studio_id from class where id = cls)));
  return new;
end $$;

create trigger enrolment_age_check before insert or update of class_id, student_id, status on enrolment
  for each row execute function app.enforce_class_age();
create trigger waitlist_age_check before insert or update of class_id, student_id on waitlist_entry
  for each row execute function app.enforce_class_age();
create trigger trial_age_check before insert or update of class_id, student_id, session_id on trial
  for each row execute function app.enforce_class_age();
create trigger drop_in_age_check before insert on drop_in_booking
  for each row execute function app.enforce_class_age();

-- A request for a place is refused up front, with the same words (UR-54).
create or replace function app.request_class_place(p_student uuid, p_class uuid, p_note text default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; c class; rid uuid;
begin
  s := app.my_child(p_student);
  select * into c from class where id = p_class and studio_id = s.studio_id;
  if c.id is null or not app.class_open_to_family(p_class) then
    raise exception 'NOT_FOUND: that class' using errcode = 'no_data_found';
  end if;
  perform app.check_class_age(c.id, s.date_of_birth, current_date, s.first_name);
  if exists (select 1 from enrolment where student_id = s.id and class_id = c.id and status = 'active' and deleted_at is null) then
    raise exception 'INVALID: % is already in %', s.first_name, c.name using errcode = 'check_violation';
  end if;
  if exists (select 1 from studio_request where student_id = s.id and class_id = c.id and action = 'join_class'
              and status in ('open', 'in_progress') and deleted_at is null) then
    raise exception 'INVALID: you have already asked for this — the office will be in touch' using errcode = 'check_violation';
  end if;
  insert into studio_request (studio_id, family_id, student_id, class_id, kind, action, subject, body, raised_by)
  values (s.studio_id, s.family_id, s.id, c.id, 'other', 'join_class',
          'Place for ' || s.first_name || ' in ' || c.name,
          coalesce(nullif(btrim(p_note), ''), 'Please could ' || s.first_name || ' join ' || c.name || '?'), auth.uid())
  returning id into rid;
  return rid;
end $$;

-- ── UR-06 / UR-21 · The public adult drop-in books the adult ───────────────
-- The adult participant for a guardian row: reuse it, or make it.
create or replace function app.adult_participant_for(p_guardian uuid, p_dob date, p_emergency_name text, p_emergency_phone text)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g guardian; kid uuid; nm text;
begin
  select * into g from guardian where id = p_guardian and deleted_at is null;
  if g.id is null then raise exception 'NOT_FOUND: guardian' using errcode = 'no_data_found'; end if;
  select id into kid from student where self_guardian_id = g.id and deleted_at is null;
  if kid is not null then
    if p_dob is not null then
      update student set date_of_birth = p_dob where id = kid and date_of_birth is distinct from p_dob;
    end if;
    return kid;
  end if;
  nm := btrim(g.full_name);
  insert into student (studio_id, family_id, first_name, last_name, date_of_birth, is_adult, self_guardian_id)
  values (g.studio_id, g.family_id, split_part(nm, ' ', 1),
          coalesce(nullif(regexp_replace(nm, '^\S+\s*', ''), ''), '—'),
          -- An adult who did not give a date of birth has confirmed they are
          -- 18 or over; the record says so without inventing a birthday.
          coalesce(p_dob, make_date(extract(year from current_date)::int - 18, 1, 1)), true, g.id)
  returning id into kid;
  if coalesce(btrim(p_emergency_phone), '') <> '' then
    insert into emergency_contact (studio_id, student_id, full_name, phone, priority)
    values (g.studio_id, kid, coalesce(nullif(btrim(p_emergency_name), ''), 'Emergency contact'), btrim(p_emergency_phone), 1);
  end if;
  return kid;
end $$;
revoke all on function app.adult_participant_for(uuid, date, text, text) from public, authenticated, anon;

create or replace function app.public_adult_drop_in(p_slug text, p_session uuid, p_form jsonb) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare st studio; fam uuid; gid uuid; kid uuid; r jsonb; em text; dob date; famname text; cls class;
begin
  select * into st from studio where slug = lower(p_slug) and deleted_at is null;
  if st.id is null or not app.studio_writable(st.id) then raise exception 'NOT_FOUND: that school' using errcode = 'no_data_found'; end if;
  if coalesce(p_form ->> 'website', '') <> '' then return 'ok'; end if;
  if coalesce(btrim(p_form ->> 'name'), '') = '' or coalesce(btrim(p_form ->> 'phone'), '') = ''
     or coalesce(p_form ->> 'email', '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or coalesce(btrim(p_form ->> 'emergency_phone'), '') = '' then
    raise exception 'INVALID: please give your name, email, phone and someone to ring in an emergency' using errcode = 'check_violation';
  end if;
  if not exists (select 1 from app.drop_in_sessions(st.id) d where d.session_id = p_session) then
    raise exception 'INVALID: that class is full or no longer open — please pick another' using errcode = 'check_violation';
  end if;
  select c.* into cls from class c join class_session cs on cs.class_id = c.id where cs.id = p_session;
  begin
    dob := nullif(p_form ->> 'date_of_birth', '')::date;
  exception when others then
    raise exception 'INVALID: please check your date of birth' using errcode = 'check_violation';
  end;
  if dob is not null and (dob > current_date or dob < current_date - interval '110 years') then
    raise exception 'INVALID: please check your date of birth' using errcode = 'check_violation';
  end if;
  -- An adult class needs a date of birth or a plain "I am 18 or over".
  if coalesce(cls.age_min, 0) >= 18 and dob is null
     and coalesce(p_form ->> 'adult_confirm', '') not in ('true', 't', 'yes', 'on') then
    raise exception 'INVALID: please confirm you are 18 or over — this class is for adults' using errcode = 'check_violation';
  end if;
  perform app.public_guard(st.id, 'drop_in', p_form);
  em := lower(btrim(p_form ->> 'email'));
  -- The person is identified by their email. Prefer the row whose name also
  -- matches, so two adults sharing an address are kept apart.
  select g.id, g.family_id into gid, fam from guardian g
   where g.studio_id = st.id and lower(btrim(g.email)) = em and g.deleted_at is null
   order by (lower(btrim(g.full_name)) = lower(btrim(p_form ->> 'name'))) desc, g.created_at limit 1;
  if gid is null then
    insert into family (studio_id, name) values (st.id, regexp_replace(btrim(p_form ->> 'name'), '^.*\s', '') || ' (adult)') returning id into fam;
    insert into guardian (studio_id, family_id, full_name, email, phone, is_primary, relationship, marketing_consent)
    values (st.id, fam, btrim(p_form ->> 'name'), em, btrim(p_form ->> 'phone'), true, 'Self',
            coalesce(p_form ->> 'marketing', '') in ('true', 't', 'yes', 'on'))
    returning id into gid;
  else
    select name into famname from family where id = fam;
  end if;
  -- Never a child: the adult's own participant record.
  kid := app.adult_participant_for(gid, dob, p_form ->> 'emergency_name', p_form ->> 'emergency_phone');
  r := app.book_drop_in_unchecked(p_session, kid, true);
  update drop_in_booking set source_note = 'Booked by public form'
         || case when famname is not null then '; matched to existing family ' || famname else '' end
   where id = (r ->> 'id')::uuid;
  if famname is not null then
    insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
    values (st.id, null, 'book', 'drop_in_booking', (r ->> 'id')::uuid,
            'Public adult drop-in for ' || btrim(p_form ->> 'name') || ' matched to existing family ' || famname);
  end if;
  return case when r ->> 'paid_with' = 'hold' then 'held' else 'ok' end;
end $$;
grant execute on function app.public_adult_drop_in(text, uuid, jsonb) to anon, authenticated;

-- ── UR-05 · Guardians edit only their own row ──────────────────────────────
drop policy if exists guardian_self_update on guardian;
create policy guardian_self_update on guardian for update
  using (deleted_at is null and user_id = auth.uid())
  with check (user_id = auth.uid());

-- Linking fields and the office's own fields are the office's. SECURITY
-- INVOKER, like the column guards in 0038: a person updating a row directly
-- runs as 'authenticated' and is checked here. A trusted function runs as its
-- owner and may change contact fields, but linking a login to a row is still
-- allowed only inside app.accept_invitation, for the person accepting, on an
-- unlinked row whose family and email match an invitation they accepted in
-- this very transaction (UR-03).
create or replace function app.guardian_self_edit_guard() returns trigger
  language plpgsql security invoker set search_path = public, app, pg_temp as $$
declare me uuid := auth.uid();
begin
  if me is null or app.is_admin(old.studio_id) then return new; end if;
  if new.user_id is distinct from old.user_id then
    if old.user_id is null and new.user_id = me
       and current_user <> 'authenticated'
       and current_setting('app.accepting_invitation', true) = old.id::text
       and new.family_id = old.family_id and new.studio_id = old.studio_id
       and new.deleted_at is not distinct from old.deleted_at
       and exists (select 1 from studio_invitation i
                    where i.accepted_by = me and i.accepted_at = now() and i.studio_id = old.studio_id
                      and i.email = lower(btrim(old.email))
                      and (i.family_id = old.family_id
                           or exists (select 1 from student s where s.id = i.student_id and s.family_id = old.family_id))) then
      return new;
    end if;
    raise exception 'FORBIDDEN: only the office can change who is linked to a family' using errcode = 'insufficient_privilege';
  end if;
  if new.family_id is distinct from old.family_id or new.studio_id is distinct from old.studio_id
     or new.deleted_at is distinct from old.deleted_at then
    raise exception 'FORBIDDEN: only the office can change who is linked to a family' using errcode = 'insufficient_privilege';
  end if;
  if current_user = 'authenticated' and (new.is_primary is distinct from old.is_primary
     or new.receives_billing is distinct from old.receives_billing
     or new.relationship is distinct from old.relationship) then
    raise exception 'FORBIDDEN: only the office can change the main contact, who receives invoices or a relationship'
      using errcode = 'insufficient_privilege';
  end if;
  return new;
end $$;

-- "Ask the office to change" another guardian's details (UR-05).
create or replace function app.ask_to_change_guardian(p_guardian uuid, p_body text) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g guardian; rid uuid;
begin
  select * into g from guardian where id = p_guardian and deleted_at is null
     and family_id in (select app.guardian_family_ids());
  if g.id is null then raise exception 'FORBIDDEN: that is not someone in your family' using errcode = 'insufficient_privilege'; end if;
  if coalesce(btrim(p_body), '') = '' then
    raise exception 'INVALID: say what should change' using errcode = 'check_violation';
  end if;
  insert into studio_request (studio_id, family_id, kind, subject, body, raised_by)
  values (g.studio_id, g.family_id, 'other', 'Change details for ' || g.full_name, btrim(p_body), auth.uid())
  returning id into rid;
  return rid;
end $$;
grant execute on function app.ask_to_change_guardian(uuid, text) to authenticated;

-- ── UR-03 / UR-16 / UR-21 · Accepting an invitation ────────────────────────
-- Links the guardian row for an invitation's family and email, or makes one.
-- Refuses rather than guesses: two unlinked rows with the same email, a row
-- already linked to someone else, or an email that belongs to another family.
-- p_dry: check only (run before anything is written, so the person sees the
-- reason rather than a clash further on).
create or replace function app.link_invited_guardian(p_inv studio_invitation, p_family uuid, p_me uuid, p_name text,
                                                     p_dry boolean default false)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare gid uuid; n_free int; n_taken int; n_other int;
begin
  select id into gid from guardian where family_id = p_family and user_id = p_me and deleted_at is null limit 1;
  if gid is not null then return gid; end if;
  select count(*) filter (where family_id = p_family and user_id is null),
         count(*) filter (where family_id = p_family and user_id is not null),
         count(*) filter (where family_id <> p_family)
    into n_free, n_taken, n_other
    from guardian where studio_id = p_inv.studio_id and deleted_at is null and lower(btrim(email)) = p_inv.email;
  if n_free > 1 then
    raise exception 'INVALID: the school has two records with this email in the family — ask the office to merge them, then try again'
      using errcode = 'check_violation';
  elsif p_dry and (n_free = 1 or (n_taken = 0 and n_other = 0)) then
    return null;
  elsif n_free = 1 then
    select id into gid from guardian where family_id = p_family and user_id is null and deleted_at is null
       and lower(btrim(email)) = p_inv.email;
    perform set_config('app.accepting_invitation', gid::text, true);
    update guardian set user_id = p_me, updated_at = now() where id = gid;
    perform set_config('app.accepting_invitation', '', true);
  elsif n_taken > 0 then
    raise exception 'INVALID: this person already has an account — ask the office' using errcode = 'check_violation';
  elsif n_other > 0 then
    raise exception 'INVALID: this email belongs to a parent in another family at this school — ask the office to check the invitation'
      using errcode = 'check_violation';
  else
    insert into guardian (studio_id, family_id, user_id, full_name, email)
    values (p_inv.studio_id, p_family, p_me, p_name, p_inv.email) returning id into gid;
  end if;
  return gid;
end $$;
revoke all on function app.link_invited_guardian(studio_invitation, uuid, uuid, text, boolean) from public, authenticated, anon;

create or replace function app.accept_invitation(p_token text, p_full_name text)
  returns table (studio_id uuid, role app_role)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare inv studio_invitation; me uuid := auth.uid(); claimed text := lower(auth.jwt() ->> 'email');
        nm text := btrim(coalesce(p_full_name, '')); gid uuid; s student; eff app_role; adult boolean := false;
        by_guardian boolean;
begin
  if me is null then raise exception 'FORBIDDEN: sign in to accept an invitation' using errcode = 'insufficient_privilege'; end if;
  select * into inv from studio_invitation where token_hash = app.hash_token(p_token) for update;
  if inv.id is null then raise exception 'INVALID: this invitation link is not valid' using errcode = 'check_violation'; end if;
  if inv.accepted_at is not null then raise exception 'INVALID: this invitation has already been used' using errcode = 'check_violation'; end if;
  if inv.revoked_at is not null then raise exception 'INVALID: this invitation was withdrawn' using errcode = 'check_violation'; end if;
  if inv.expires_at <= now() then raise exception 'INVALID: this invitation has expired — ask for a new one' using errcode = 'check_violation'; end if;
  if not exists (select 1 from studio s where s.id = inv.studio_id and s.status not in ('suspended', 'cancelled')) then
    raise exception 'INVALID: this school is not taking new members at the moment' using errcode = 'check_violation';
  end if;
  if claimed is not null and claimed <> inv.email then
    raise exception 'FORBIDDEN: this invitation was sent to %', inv.email using errcode = 'insufficient_privilege';
  end if;
  if length(nm) < 2 then nm := coalesce(inv.full_name, split_part(inv.email, '@', 1)); end if;

  eff := inv.role;
  if inv.role = 'student' then
    select * into s from student where id = inv.student_id and deleted_at is null;
    if s.id is null then raise exception 'INVALID: this login is for a student who is no longer on the books' using errcode = 'check_violation'; end if;
    if s.user_id is not null and s.user_id <> me then
      raise exception 'INVALID: this person already has an account — ask the office' using errcode = 'check_violation';
    end if;
    -- An adult manages their own account: no guardian approval, and they use
    -- the family screens for their bookings and payments (UR-21).
    adult := s.is_adult or extract(year from age(current_date, s.date_of_birth)) >= 18;
    if adult then eff := 'guardian'; end if;
  end if;

  if inv.role = 'guardian' then
    perform app.link_invited_guardian(inv, inv.family_id, me, nm, true);
  elsif adult and (s.self_guardian_id is null or exists (select 1 from guardian where id = s.self_guardian_id
                     and (deleted_at is not null or (user_id is not null and user_id <> me)))) then
    perform app.link_invited_guardian(inv, s.family_id, me, nm, true);
  end if;

  insert into user_account (id, email, full_name) values (me, inv.email, nm)
  on conflict (id) do nothing;

  -- Revive a removed membership rather than duplicating it.
  update membership set deleted_at = null, updated_at = now()
   where user_id = me and membership.studio_id = inv.studio_id and membership.role = eff;
  if not found then
    insert into membership (user_id, studio_id, role) values (me, inv.studio_id, eff)
    on conflict do nothing;
  end if;

  -- Marked accepted before any linking, so the guardian guard can see that
  -- this transaction is accepting this invitation (UR-03).
  update studio_invitation set accepted_at = now(), accepted_by = me where id = inv.id;

  if inv.role = 'teacher' then
    update staff_member set user_id = me
     where id = (select id from staff_member where staff_member.studio_id = inv.studio_id
                   and lower(email) = inv.email and user_id is null and deleted_at is null limit 1);
    if not found and not exists (select 1 from staff_member where staff_member.studio_id = inv.studio_id and user_id = me) then
      insert into staff_member (studio_id, user_id, display_name, email) values (inv.studio_id, me, nm, inv.email);
    end if;
  elsif inv.role = 'guardian' then
    perform app.link_invited_guardian(inv, inv.family_id, me, nm);
  elsif inv.role = 'student' and adult then
    gid := s.self_guardian_id;
    if gid is null or exists (select 1 from guardian where id = gid and (deleted_at is not null or (user_id is not null and user_id <> me))) then
      gid := app.link_invited_guardian(inv, s.family_id, me, nm);
    elsif exists (select 1 from guardian where id = gid and user_id is null) then
      perform set_config('app.accepting_invitation', gid::text, true);
      update guardian set user_id = me, updated_at = now() where id = gid;
      perform set_config('app.accepting_invitation', '', true);
    end if;
    update student set user_id = me, is_adult = true, self_guardian_id = gid, login_enabled = true,
           login_approved_by = me, login_approved_at = now(), login_switched_off_by = null, login_switched_off_at = null
     where id = s.id;
  elsif inv.role = 'student' then
    -- A child's login stays off until a guardian approves it — unless the
    -- invitation came from that child's guardian.
    by_guardian := exists (select 1 from guardian g where g.family_id = s.family_id
                             and g.user_id = inv.invited_by and g.deleted_at is null);
    update student set user_id = me, login_enabled = by_guardian,
           login_approved_by = case when by_guardian then inv.invited_by end,
           login_approved_at = case when by_guardian then now() end,
           login_switched_off_by = null, login_switched_off_at = null
     where id = s.id;
    if not by_guardian then
      perform app.notify_family(s.family_id, 'student_login', s.first_name || ' is waiting for your approval',
        s.first_name || ' has accepted the school''s invitation. Their login stays off until you approve it.', '/family/children');
    end if;
  end if;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (inv.studio_id, me, 'accept', 'membership', inv.id, inv.role || ' joined: ' || inv.email);
  return query select inv.studio_id, eff;
end $$;

-- ── UR-16 · Teenagers' own logins ──────────────────────────────────────────
-- Each child's login, for their guardians.
--   too_young  below the school's minimum age
--   none       no login and no invitation
--   invited    an invitation is out, not yet accepted
--   pending    accepted; waiting for a guardian to approve
--   on         approved and working
--   off        a guardian switched it off
create or replace function app.my_children_logins()
  returns table (student_id uuid, first_name text, age int, min_age int, state text, email text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.id, s.first_name, extract(year from age(current_date, s.date_of_birth))::int, st.student_login_min_age::int,
         case when s.login_enabled then 'on'
              when s.user_id is not null and s.login_switched_off_at is not null then 'off'
              when s.user_id is not null then 'pending'
              when extract(year from age(current_date, s.date_of_birth)) < st.student_login_min_age then 'too_young'
              when exists (select 1 from studio_invitation i where i.student_id = s.id and i.accepted_at is null
                             and i.revoked_at is null and i.expires_at > now()) then 'invited'
              else 'none' end,
         coalesce((select u.email from user_account u where u.id = s.user_id),
                  (select i.email from studio_invitation i where i.student_id = s.id and i.accepted_at is null
                     and i.revoked_at is null and i.expires_at > now() order by i.created_at desc limit 1))
    from student s join studio st on st.id = s.studio_id
   where s.id in (select app.guardian_student_ids()) and not s.is_adult and s.deleted_at is null
   order by s.date_of_birth
$$;
grant execute on function app.my_children_logins() to authenticated;

-- Turning on needs one guardian; either guardian (or the office) may turn
-- it off, and the student's access ends at once (app.student_self_id).
create or replace function app.set_student_login(p_student uuid, p_on boolean) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; mine boolean;
begin
  select * into s from student where id = p_student and deleted_at is null;
  mine := s.id is not null and s.id in (select app.guardian_student_ids());
  if s.id is null or not (mine or (not p_on and app.is_admin(s.studio_id))) then
    raise exception 'FORBIDDEN: only a parent or carer can decide this' using errcode = 'insufficient_privilege';
  end if;
  if s.is_adult then raise exception 'INVALID: an adult manages their own login' using errcode = 'check_violation'; end if;
  if p_on then
    if s.user_id is null then
      raise exception 'INVALID: % has not accepted an invitation yet — invite them first', s.first_name using errcode = 'check_violation';
    end if;
    update student set login_enabled = true, login_approved_by = auth.uid(), login_approved_at = now(),
           login_switched_off_by = null, login_switched_off_at = null, updated_at = now()
     where id = s.id;
    insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
    values (s.studio_id, auth.uid(), 'approve', 'student_login', s.id, 'Login approved for ' || s.first_name);
    return 'on';
  end if;
  update student set login_enabled = false, login_approved_by = null, login_approved_at = null,
         login_switched_off_by = auth.uid(), login_switched_off_at = now(), updated_at = now()
   where id = s.id;
  -- An invitation not yet used is withdrawn too.
  update studio_invitation set revoked_at = now() where student_id = s.id and accepted_at is null and revoked_at is null;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (s.studio_id, auth.uid(), 'switch_off', 'student_login', s.id, 'Login switched off for ' || s.first_name);
  perform app.notify_family(s.family_id, 'student_login', s.first_name || '’s login is off',
    'A parent or carer switched off ' || s.first_name || '’s own login.', '/family/children');
  return 'off';
end $$;
grant execute on function app.set_student_login(uuid, boolean) to authenticated;

-- A guardian invites their own child: the login works as soon as it is
-- accepted, because the inviter is the approving guardian.
create or replace function app.guardian_invite_student(p_student uuid, p_email text) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; tok text; em text := lower(btrim(coalesce(p_email, ''))); min_age int;
begin
  s := app.my_child(p_student);
  if s.is_adult then raise exception 'INVALID: an adult manages their own login' using errcode = 'check_violation'; end if;
  select student_login_min_age into min_age from studio where id = s.studio_id;
  if extract(year from age(current_date, s.date_of_birth)) < min_age then
    raise exception 'INVALID: the school gives students their own login from age %', min_age using errcode = 'check_violation';
  end if;
  if em !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'INVALID: that does not look like an email address' using errcode = 'check_violation';
  end if;
  if s.user_id is not null then
    raise exception 'INVALID: % already has a login — switch it on or off instead', s.first_name using errcode = 'check_violation';
  end if;
  update studio_invitation set revoked_at = now()
   where student_id = s.id and accepted_at is null and revoked_at is null;
  tok := app.new_token();
  insert into studio_invitation (studio_id, email, full_name, role, student_id, token_hash, invited_by)
  values (s.studio_id, em, s.first_name || ' ' || s.last_name, 'student', s.id, app.hash_token(tok), auth.uid());
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (s.studio_id, auth.uid(), 'invite', 'studio_invitation', s.id, 'Student login invited by a parent: ' || em);
  return tok;
end $$;
grant execute on function app.guardian_invite_student(uuid, text) to authenticated;

-- The school's minimum age for a student's own login (13–18).
create or replace function app.set_student_login_min_age(p_studio uuid, p_age int) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.has_role(p_studio, 'owner') then
    raise exception 'FORBIDDEN: only an owner can change this' using errcode = 'insufficient_privilege';
  end if;
  if p_age is null or p_age < 13 or p_age > 18 then
    raise exception 'INVALID: choose an age from 13 to 18' using errcode = 'check_violation';
  end if;
  update studio set student_login_min_age = p_age, updated_at = now() where id = p_studio;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p_studio, auth.uid(), 'update', 'studio', p_studio, 'Student logins from age ' || p_age);
end $$;
grant execute on function app.set_student_login_min_age(uuid, int) to authenticated;

-- ── UR-17 · Message privacy ────────────────────────────────────────────────
-- A guardian's own message, a reply in their thread, and the mirror of a
-- request they raised belong to that guardian. Runs after communication_stamp
-- (trigger names fire in order), so sent_by and inbound are final.
create or replace function app.communication_privacy() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare raiser uuid; parent_private uuid;
begin
  if new.kind <> 'direct' or new.family_id is null then new.private_to := null; return new; end if;
  -- Only the office (or a trusted job) addresses a message to one guardian.
  if new.private_to is not null and auth.uid() is not null and not app.is_staff(new.studio_id)
     and coalesce(current_setting('role', true), 'none') in ('authenticated', 'anon') then
    new.private_to := null;
  end if;
  if new.private_to is not null and not exists (select 1 from guardian g where g.family_id = new.family_id
                                                  and g.user_id = new.private_to and g.deleted_at is null) then
    new.private_to := null;
  end if;
  if new.inbound and new.sent_by is not null and exists (select 1 from guardian g where g.family_id = new.family_id
                                                           and g.user_id = new.sent_by and g.deleted_at is null) then
    new.private_to := new.sent_by;
  elsif new.private_to is null and new.reply_to is not null then
    select private_to into parent_private from communication where id = new.reply_to;
    new.private_to := parent_private;
  elsif new.private_to is null and new.request_id is not null then
    select r.raised_by into raiser from studio_request r where r.id = new.request_id;
    if raiser is not null and exists (select 1 from guardian g where g.family_id = new.family_id
                                        and g.user_id = raiser and g.deleted_at is null) then
      new.private_to := raiser;
    end if;
  end if;
  return new;
end $$;
create trigger communication_to_guardian before insert on communication
  for each row execute function app.communication_privacy();

create policy comm_guardian_private on communication as restrictive for select
  using (private_to is null or private_to = auth.uid() or app.is_staff(studio_id));

-- Requests a guardian raised are theirs and the office's, like messages.
create or replace function app.other_guardian_user_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select g2.user_id from guardian g join guardian g2 on g2.family_id = g.family_id
   where g.user_id = auth.uid() and g.deleted_at is null and g2.deleted_at is null
     and g2.user_id is not null and g2.user_id <> auth.uid() and not app.is_staff(g.studio_id)
$$;
create policy request_guardian_private on studio_request as restrictive for select
  using (raised_by is null or raised_by not in (select app.other_guardian_user_ids()));

-- A private message notifies only its guardian.
create or replace function app.on_communication_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare fam text;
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
      perform app.notify_user(new.studio_id, new.private_to, 'message',
        coalesce(new.subject, 'New message from the studio'), left(new.body, 120), '/family/messages');
    end if;
  elsif not new.inbound and new.kind = 'direct' then
    perform app.notify_family(new.family_id, 'message',
      coalesce(new.subject, 'New message from the studio'), left(new.body, 120), '/family/messages');
  end if;
  return null;
end $$;

-- ── UR-17 · Office-set restrictions per guardian ───────────────────────────
create table guardian_access (
  guardian_id  uuid primary key references guardian(id) on delete cascade,
  studio_id    uuid not null references studio(id) on delete cascade,
  see_schedule boolean not null default true,
  see_payments boolean not null default true,
  see_feedback boolean not null default true,
  see_medical  boolean not null default true,
  may_contact  boolean not null default true,
  may_collect  boolean not null default true,
  -- e.g. the court order behind a restriction. Read by the safeguarding lead only.
  dsl_note     text,
  updated_by   uuid references user_account(id) on delete set null,
  updated_at   timestamptz not null default now()
);
alter table guardian_access enable row level security;
alter table guardian_access force row level security;
-- No direct policies: read and written through the functions below, so the
-- note never reaches anyone but the safeguarding lead.
grant select, insert, update, delete on guardian_access to service_role;

create or replace function app.set_guardian_access(p_guardian uuid, p_flags jsonb, p_note text default null)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g guardian; dsl boolean;
begin
  select * into g from guardian where id = p_guardian and deleted_at is null;
  if g.id is null or not app.is_admin(g.studio_id) then
    raise exception 'FORBIDDEN: only the office can set what a guardian sees' using errcode = 'insufficient_privilege';
  end if;
  dsl := app.is_safeguarding_lead(g.studio_id);
  insert into guardian_access (guardian_id, studio_id) values (g.id, g.studio_id) on conflict (guardian_id) do nothing;
  update guardian_access set
    see_schedule = coalesce((p_flags ->> 'see_schedule')::boolean, see_schedule),
    see_payments = coalesce((p_flags ->> 'see_payments')::boolean, see_payments),
    see_feedback = coalesce((p_flags ->> 'see_feedback')::boolean, see_feedback),
    see_medical  = coalesce((p_flags ->> 'see_medical')::boolean, see_medical),
    may_contact  = coalesce((p_flags ->> 'may_contact')::boolean, may_contact),
    may_collect  = coalesce((p_flags ->> 'may_collect')::boolean, may_collect),
    dsl_note     = case when dsl and p_note is not null then nullif(btrim(p_note), '') else dsl_note end,
    updated_by   = auth.uid(), updated_at = now()
   where guardian_id = g.id;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (g.studio_id, auth.uid(), 'update', 'guardian_access', g.id, 'Access set for ' || g.full_name);
end $$;
grant execute on function app.set_guardian_access(uuid, jsonb, text) to authenticated;

-- For the office: the flags, and the note when the reader is the DSL.
create or replace function app.guardian_access_for(p_guardian uuid)
  returns table (see_schedule boolean, see_payments boolean, see_feedback boolean, see_medical boolean,
                 may_contact boolean, may_collect boolean, has_note boolean, dsl_note text, can_note boolean)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(a.see_schedule, true), coalesce(a.see_payments, true), coalesce(a.see_feedback, true),
         coalesce(a.see_medical, true), coalesce(a.may_contact, true), coalesce(a.may_collect, true),
         a.dsl_note is not null,
         case when app.is_safeguarding_lead(g.studio_id) then a.dsl_note end,
         app.is_safeguarding_lead(g.studio_id)
    from guardian g left join guardian_access a on a.guardian_id = g.id
   where g.id = p_guardian and g.deleted_at is null and app.is_admin(g.studio_id)
$$;
grant execute on function app.guardian_access_for(uuid) to authenticated;

-- For the guardian: what this account may see (no note).
create or replace function app.my_access()
  returns table (see_schedule boolean, see_payments boolean, see_feedback boolean, see_medical boolean)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(bool_and(a.see_schedule), true), coalesce(bool_and(a.see_payments), true),
         coalesce(bool_and(a.see_feedback), true), coalesce(bool_and(a.see_medical), true)
    from guardian g left join guardian_access a on a.guardian_id = g.id
   where g.user_id = auth.uid() and g.deleted_at is null and app.in_scope(g.studio_id)
$$;
grant execute on function app.my_access() to authenticated;

-- Families and students this caller is a restricted guardian of, per area.
create or replace function app.denied_family_ids(p_what text) returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select g.family_id from guardian g join guardian_access a on a.guardian_id = g.id
   where g.user_id = auth.uid() and g.deleted_at is null and not app.is_staff(g.studio_id)
     and case p_what when 'schedule' then not a.see_schedule when 'payments' then not a.see_payments
                     when 'feedback' then not a.see_feedback when 'medical' then not a.see_medical else false end
$$;
create or replace function app.denied_student_ids(p_what text) returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.id from student s where s.family_id in (select app.denied_family_ids(p_what))
$$;
create or replace function app.denied_invoice_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select i.id from invoice i where i.family_id in (select app.denied_family_ids('payments'))
$$;
grant execute on function app.denied_family_ids(text), app.denied_student_ids(text), app.denied_invoice_ids() to authenticated;

-- Restrictive policies sit on top of every read policy, whoever owns it, so
-- a restriction holds on every path. Defaults (no row) restrict nothing.
create policy invoice_guardian_access on invoice as restrictive for select
  using (family_id is null or family_id not in (select app.denied_family_ids('payments')));
create policy payment_guardian_access on payment as restrictive for select
  using (family_id is null or family_id not in (select app.denied_family_ids('payments')));
create policy invoice_item_guardian_access on invoice_item as restrictive for select
  using (invoice_id not in (select app.denied_invoice_ids()));
create policy medical_guardian_access on medical_record as restrictive for select
  using (student_id not in (select app.denied_student_ids('medical')));
do $$
declare t text;
begin
  foreach t in array array['feedback_note', 'skill_assessment', 'progress_report', 'milestone'] loop
    execute format('create policy %I on %I as restrictive for select using (student_id not in (select app.denied_student_ids(''feedback'')))',
                   t || '_guardian_access', t);
  end loop;
  foreach t in array array['enrolment', 'waitlist_entry', 'drop_in_booking', 'attendance_record'] loop
    execute format('create policy %I on %I as restrictive for select using (student_id not in (select app.denied_student_ids(''schedule'')))',
                   t || '_guardian_access', t);
  end loop;
end $$;
create policy trial_guardian_access on trial as restrictive for select
  using (student_id is null or student_id not in (select app.denied_student_ids('schedule')));

-- "May not be contacted": the studio's notifications skip them.
create or replace function app.notify_family(
  p_family uuid, p_kind text, p_title text, p_body text, p_href text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g record;
begin
  for g in select gd.studio_id, gd.user_id from guardian gd left join guardian_access a on a.guardian_id = gd.id
            where gd.family_id = p_family and gd.user_id is not null and gd.deleted_at is null
              and a.may_contact is not false
  loop
    perform app.notify_user(g.studio_id, g.user_id, p_kind, p_title, p_body, p_href);
  end loop;
end $$;
revoke execute on function app.notify_family(uuid, text, text, text, text) from public, authenticated, anon;

-- ── UR-17 · Who may collect each child ─────────────────────────────────────
create table collection_permission (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  student_id   uuid not null references student(id) on delete cascade,
  full_name    text not null check (length(btrim(full_name)) > 1),
  relationship text,
  phone        text,
  allowed      boolean not null default true,
  added_by     uuid references user_account(id) on delete set null,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  deleted_at   timestamptz
);
create index collection_student on collection_permission (student_id) where deleted_at is null;
alter table collection_permission enable row level security;
alter table collection_permission force row level security;
grant select, insert, update, delete on collection_permission to authenticated, service_role;

create policy collection_admin on collection_permission for all
  using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
-- Parents keep the list of people who may collect. A "may not collect" entry
-- is the office's, and parents do not see it.
create policy collection_guardian_read on collection_permission for select
  using (deleted_at is null and allowed and student_id in (select app.guardian_student_ids()));
create policy collection_guardian_write on collection_permission for insert
  with check (allowed and student_id in (select app.guardian_student_ids()));
create policy collection_guardian_update on collection_permission for update
  using (deleted_at is null and allowed and student_id in (select app.guardian_student_ids()))
  with check (allowed and student_id in (select app.guardian_student_ids()));

create or replace function app.collection_stamp() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  select studio_id into new.studio_id from student where id = new.student_id;
  if tg_op = 'INSERT' then new.added_by := coalesce(auth.uid(), new.added_by); end if;
  new.updated_at := now();
  return new;
end $$;
create trigger collection_stamp before insert or update on collection_permission
  for each row execute function app.collection_stamp();

create or replace function app.remove_collection_person(p_id uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare c collection_permission;
begin
  select * into c from collection_permission where id = p_id and deleted_at is null;
  if c.id is null or not (app.is_admin(c.studio_id) or (c.allowed and c.student_id in (select app.guardian_student_ids()))) then
    raise exception 'FORBIDDEN: not yours to remove' using errcode = 'insufficient_privilege';
  end if;
  update collection_permission set deleted_at = now() where id = c.id;
end $$;
grant execute on function app.remove_collection_person(uuid) to authenticated;

-- The collection list for the register brief: names and whether they may
-- collect, never the reason. Guardians who may not collect are listed too.
-- Staff who can see the child get both lists; a guardian gets "may collect".
create or replace function app.collection_brief(p_student uuid) returns jsonb
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare s student; staff boolean;
begin
  select * into s from student where id = p_student and deleted_at is null;
  if s.id is null then return '[]'::jsonb; end if;
  staff := app.is_admin(s.studio_id) or (app.has_role(s.studio_id, 'teacher')
           and (s.id in (select app.teacher_student_ids()) or s.id in (select app.teacher_event_student_ids())));
  if not staff and s.id not in (select app.guardian_student_ids()) then return '[]'::jsonb; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('name', x.name, 'relationship', x.relationship, 'allowed', x.allowed)
                     order by x.allowed desc, x.name)
      from (select c.full_name as name, c.relationship, c.allowed from collection_permission c
             where c.student_id = s.id and c.deleted_at is null and (c.allowed or staff)
            union all
            select g.full_name, g.relationship, false from guardian g join guardian_access a on a.guardian_id = g.id
             where staff and g.family_id = s.family_id and g.deleted_at is null and not a.may_collect) x), '[]'::jsonb);
end $$;
grant execute on function app.collection_brief(uuid) to authenticated;

grant execute on function app.check_class_age(uuid, date, date, text, boolean), app.age_label(smallint, smallint) to authenticated, anon;

-- ── 0047_safeguarding_fixes.sql ───────────────────────────────────────────
-- ============================================================================
-- 0047 · Safeguarding fixes from the end-user panel review
--   UR-08  consent: capture, withdrawal and history; most restrictive wins
--   UR-09  office and DSL raise concerns, about a child, an adult or staff
--   UR-12  retention legal hold for safeguarding records
--   UR-28  the access log counts each opening once
--   UR-29  a DSL/owner-only safeguarding export, itself logged
--   UR-38  family data requests ("ask to delete")
--   UR-41  staff checks readable by admin and DSL; gaps on Today
--   UR-58  absence as a welfare signal, opt-in per child by the DSL
--
-- Note: new enum values ('video', 'data_request') may not be used as literals
-- in this file outside plpgsql bodies, because the migration runs as one
-- transaction and Postgres refuses a value added in the same transaction.
-- Kinds are therefore passed around as text and cast when written.
-- ============================================================================

-- ── UR-08 · Consent with history ───────────────────────────────────────────
alter type consent_kind add value if not exists 'video';

-- One row per change, never overwritten: the unique (student, kind) pair
-- made history impossible, so it goes. "Current" is always derived.
do $$ declare c text; begin
  for c in select conname from pg_constraint where conrelid = 'consent_record'::regclass and contype = 'u' loop
    execute format('alter table consent_record drop constraint %I', c);
  end loop;
end $$;
alter table consent_record add column source text check (source in ('family', 'office', 'paper', 'import'));
create index consent_student_kind on consent_record (student_id, kind, granted_at desc) where deleted_at is null;

-- Direct writes are for the office only (corrections, imports). Families
-- change consent through app.set_consent, which keeps the history and alerts
-- the office when guardians disagree.
drop policy if exists consent_write on consent_record;
create policy consent_admin_write on consent_record for all
  using (deleted_at is null and app.is_admin(studio_id))
  with check (app.is_admin(studio_id));

-- The current state of one consent for one child.
--   * Every row recorded by the office (on paper, at import, at the desk) is
--     the school's settled position and supersedes what came before.
--   * After it, each guardian's own latest choice counts. If any guardian has
--     withdrawn, consent is withdrawn (most restrictive), and if guardians
--     differ the state is "disputed" so the office can follow it up.
--   * No rows at all: null, shown as "Not recorded" and treated as no consent.
-- Internal: callable only from other definer functions.
create or replace function app.consent_effective(p_student uuid, p_kind text)
  returns table (granted boolean, disputed boolean, changed_at timestamptz)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare fam uuid; o_granted boolean; o_at timestamptz; v record; n_yes int := 0; n_no int := 0; latest timestamptz;
begin
  select s.family_id into fam from student s where s.id = p_student;
  select c.granted, c.granted_at into o_granted, o_at from consent_record c
   where c.student_id = p_student and c.kind::text = p_kind and c.deleted_at is null
     and (c.expires_at is null or c.expires_at > now())
     and (c.granted_by is null or c.granted_by not in
            (select g.user_id from guardian g where g.family_id = fam and g.user_id is not null and g.deleted_at is null))
   order by c.granted_at desc, c.created_at desc limit 1;
  for v in select distinct on (c.granted_by) c.granted_by, c.granted, c.granted_at from consent_record c
            where c.student_id = p_student and c.kind::text = p_kind and c.deleted_at is null
              and (c.expires_at is null or c.expires_at > now())
              and c.granted_by in (select g.user_id from guardian g where g.family_id = fam and g.user_id is not null and g.deleted_at is null)
              and c.granted_at > coalesce(o_at, '-infinity'::timestamptz)
            order by c.granted_by, c.granted_at desc, c.created_at desc loop
    if v.granted then n_yes := n_yes + 1; else n_no := n_no + 1; end if;
    latest := greatest(latest, v.granted_at);
  end loop;
  if n_yes + n_no = 0 then
    granted := o_granted; disputed := false; changed_at := o_at;
  else
    granted := n_no = 0; disputed := n_yes > 0 and n_no > 0; changed_at := latest;
  end if;
  return next;
end $$;

-- Who may know a child's consent: the office, the child's guardians, the
-- child, and a teacher of the child (the same people as the safety brief).
create or replace function app.can_see_consent(p_student uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (select 1 from student s where s.id = p_student and s.deleted_at is null
                   and not app.is_support_viewer(s.studio_id)
                   and (app.is_admin(s.studio_id)
                        or p_student in (select app.guardian_student_ids())
                        or p_student = app.student_self_id()
                        or (app.has_role(s.studio_id, 'teacher')
                            and (p_student in (select app.teacher_student_ids())
                                 or p_student in (select app.teacher_event_student_ids())))));
$$;

create or replace function app.consent_now(p_student uuid, p_kind text) returns boolean
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if not app.can_see_consent(p_student) then return null; end if;
  return (select e.granted from app.consent_effective(p_student, p_kind) e);
end $$;

-- The kinds a family manages in the app. Schools may rename them later.
create or replace function app.consent_kinds() returns text[]
  language sql immutable as $$ select array['photography', 'video', 'social_media'] $$;

create or replace function app.consents(p_student uuid)
  returns table (kind text, granted boolean, disputed boolean, changed_at timestamptz)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare k text;
begin
  if not app.can_see_consent(p_student) then return; end if;
  foreach k in array app.consent_kinds() loop
    kind := k;
    select e.granted, e.disputed, e.changed_at into granted, disputed, changed_at from app.consent_effective(p_student, k) e;
    return next;
  end loop;
end $$;

-- Every change, newest first, with who made it. Office and the family only.
create or replace function app.consent_history(p_student uuid)
  returns table (kind text, granted boolean, at timestamptz, by_name text, source text, note text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select s.studio_id into sid from student s where s.id = p_student and s.deleted_at is null;
  if sid is null or app.is_support_viewer(sid) or not (app.is_admin(sid) or p_student in (select app.guardian_student_ids())
                                                       or p_student is not distinct from app.student_self_id()) then
    return;
  end if;
  return query
  select c.kind::text, c.granted, c.granted_at, coalesce(u.full_name, case when c.source = 'import' or c.note = 'Imported' then 'Import' else 'The school' end),
         coalesce(c.source, case when c.note = 'Imported' then 'import' else 'office' end), c.note
    from consent_record c left join user_account u on u.id = c.granted_by
   where c.student_id = p_student and c.deleted_at is null
   order by c.granted_at desc, c.created_at desc;
end $$;

-- A guardian (in the app) or the office (in person, on paper) records a
-- choice. Each call adds a row; withdrawal takes effect at once.
create or replace function app.set_consent(p_student uuid, p_kind text, p_granted boolean, p_note text default null, p_paper boolean default false)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare st record; src text; before_ record; after_ record; label text;
begin
  select s.id, s.studio_id, s.first_name, s.last_name into st from student s where s.id = p_student and s.deleted_at is null;
  if st.id is null then raise exception 'FORBIDDEN: not your child' using errcode = 'insufficient_privilege'; end if;
  if p_student in (select app.guardian_student_ids()) then src := 'family';
  elsif app.is_admin(st.studio_id) and not app.is_support_viewer(st.studio_id) then src := case when p_paper then 'paper' else 'office' end;
  else raise exception 'FORBIDDEN: only the child''s guardians or the office record consent' using errcode = 'insufficient_privilege';
  end if;
  if p_granted is null then raise exception 'INVALID: say whether consent is given' using errcode = 'check_violation'; end if;
  if not (p_kind = any(app.consent_kinds())) then raise exception 'INVALID: unknown consent' using errcode = 'check_violation'; end if;
  select * into before_ from app.consent_effective(p_student, p_kind);
  insert into consent_record (studio_id, student_id, kind, granted, granted_by, granted_at, note, source)
  values (st.studio_id, p_student, p_kind::consent_kind, p_granted, auth.uid(), clock_timestamp(), nullif(btrim(p_note), ''), src);
  select * into after_ from app.consent_effective(p_student, p_kind);
  label := case p_kind when 'photography' then 'Photo' when 'video' then 'Video' else 'Social media' end;
  if after_.disputed and not coalesce(before_.disputed, false) then
    perform app.notify_admins(st.studio_id, 'consent', 'Guardians disagree: ' || lower(label) || ' consent for ' || st.first_name,
      'The most restrictive choice applies until you settle it with the family.', '/people?tab=students');
  elsif src = 'family' and after_.granted is distinct from before_.granted then
    perform app.notify_admins(st.studio_id, 'consent',
      label || ' consent ' || case when after_.granted then 'given' else 'withdrawn' end || ' for ' || st.first_name || ' ' || st.last_name,
      'Teachers see the change on their next load.', '/people?tab=students');
  end if;
end $$;

-- What a teacher sees changes only in how photo consent is worked out: the
-- latest settled state, most restrictive when guardians differ. Columns are
-- unchanged (the suite asserts them).
create or replace view student_safety_brief
  with (security_invoker = false) as
select s.id as student_id,
       s.studio_id,
       s.first_name,
       s.last_name,
       m.allergies,
       m.action_plan,
       m.requires_alert,
       (select ec.full_name from emergency_contact ec
         where ec.student_id = s.id and ec.deleted_at is null
         order by ec.priority limit 1) as emergency_contact_name,
       (select ec.phone from emergency_contact ec
         where ec.student_id = s.id and ec.deleted_at is null
         order by ec.priority limit 1) as emergency_contact_phone,
       m.conditions,
       m.medications,
       coalesce(m.requires_alert, false)
         or coalesce(nullif(btrim(m.allergies), ''), nullif(btrim(m.conditions), ''),
                     nullif(btrim(m.medications), ''), nullif(btrim(m.action_plan), '')) is not null
         as has_medical_need,
       coalesce((select jsonb_agg(jsonb_build_object(
                   'name', ec.full_name, 'relationship', ec.relationship, 'phone', ec.phone)
                   order by ec.priority, ec.created_at)
                  from emergency_contact ec where ec.student_id = s.id and ec.deleted_at is null),
                '[]'::jsonb) as emergency_contacts,
       app.consent_now(s.id, 'photography') as photo_consent
  from student s
  left join medical_record m on m.student_id = s.id and m.deleted_at is null
 where s.deleted_at is null
   and not app.is_support_viewer(s.studio_id)
   and (app.is_admin(s.studio_id)
        or (app.has_role(s.studio_id, 'teacher')
            and (s.id in (select app.teacher_student_ids())
                 or s.id in (select app.teacher_event_student_ids())))
        or s.id in (select app.guardian_student_ids())
        or s.id = app.student_self_id());
grant select on student_safety_brief to authenticated, service_role;

-- Show programmes follow the same rule.
create or replace function app.has_consent(p_student uuid, p_kind consent_kind) returns boolean
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  return coalesce((select e.granted from app.consent_effective(p_student, p_kind::text) e), false);
end $$;

-- ── UR-09 · Concerns from anyone on the staff, about anyone ────────────────
alter table safeguarding_concern add column subject_kind text not null default 'child'
  check (subject_kind in ('child', 'adult', 'staff'));
alter table safeguarding_concern add column subject_staff_id uuid references staff_member(id) on delete set null;
alter table safeguarding_concern add column subject_text text;
alter table safeguarding_concern add column allegation boolean not null default false;
do $$ declare c text; begin
  for c in select conname from pg_constraint where conrelid = 'safeguarding_concern'::regclass and contype = 'c'
              and pg_get_constraintdef(oid) like '%category%' loop
    execute format('alter table safeguarding_concern drop constraint %I', c);
  end loop;
end $$;
alter table safeguarding_concern add constraint safeguarding_concern_category_check
  check (category in ('wellbeing', 'injury', 'disclosure', 'behaviour', 'attendance', 'online', 'allegation', 'other'));
alter table safeguarding_access add column opening uuid;
create index safeguarding_access_opening on safeguarding_access (user_id, opening) where opening is not null;

-- The lead and the owner read concerns, except one about themselves: an
-- allegation is never visible to the member of staff it concerns, whatever
-- their role.
create or replace function app.can_read_concern(p_concern uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (select 1 from safeguarding_concern c
                  where c.id = p_concern and app.is_safeguarding_lead(c.studio_id)
                    and not exists (select 1 from staff_member sm where sm.id = c.subject_staff_id and sm.user_id = auth.uid()));
$$;

create or replace function app.raise_concern_about(
  p_studio uuid, p_subject_kind text, p_student uuid, p_staff uuid, p_subject_text text,
  p_category text, p_summary text, p_immediate boolean default false) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; cid uuid; u uuid; subject_user uuid; is_alleg boolean := false; t text;
begin
  if p_subject_kind = 'child' then
    select studio_id into sid from student where id = p_student and deleted_at is null;
  elsif p_subject_kind = 'staff' then
    select studio_id, user_id into sid, subject_user from staff_member where id = p_staff and deleted_at is null;
    is_alleg := true;
  elsif p_subject_kind = 'adult' then
    sid := p_studio;
    if length(btrim(coalesce(p_subject_text, ''))) < 2 then
      raise exception 'INVALID: say who the concern is about' using errcode = 'check_violation';
    end if;
  else
    raise exception 'INVALID: unknown subject' using errcode = 'check_violation';
  end if;
  if sid is null or not app.is_staff(sid) then
    raise exception 'FORBIDDEN: staff raise concerns at their own school' using errcode = 'insufficient_privilege';
  end if;
  insert into safeguarding_concern (studio_id, student_id, raised_by, category, summary, immediate_risk,
                                    subject_kind, subject_staff_id, subject_text, allegation)
  values (sid, case when p_subject_kind = 'child' then p_student end, auth.uid(),
          case when is_alleg and coalesce(p_category, 'other') in ('other', 'wellbeing') then 'allegation' else coalesce(p_category, 'other') end,
          btrim(p_summary), coalesce(p_immediate, false),
          p_subject_kind, case when p_subject_kind = 'staff' then p_staff end, nullif(btrim(p_subject_text), ''), is_alleg)
  returning id into cid;
  insert into safeguarding_access (studio_id, user_id, concern_id, what) values (sid, auth.uid(), cid, 'raised a concern');
  t := case when is_alleg then 'Allegation about a member of staff: follow the LADO process'
            when p_immediate then 'URGENT safeguarding concern raised' else 'Safeguarding concern raised' end;
  if is_alleg and p_immediate then t := 'URGENT allegation about a member of staff: follow the LADO process'; end if;
  -- The lead and the owners hear at once; the notification names nobody. The
  -- subject of an allegation is never told, so a lead who is the subject is
  -- skipped and it goes to the owner.
  for u in select distinct x from (select s.dsl_user_id x from studio s where s.id = sid
                                   union select m.user_id from membership m where m.studio_id = sid and m.role = 'owner' and m.deleted_at is null) y
            where x is not null and x is distinct from subject_user loop
    perform app.notify_user(sid, u, 'safeguarding', t, 'Open the safeguarding log to read it.', '/safeguarding');
  end loop;
  return cid;
end $$;

create or replace function app.raise_concern(p_student uuid, p_category text, p_summary text, p_immediate boolean default false)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  return app.raise_concern_about(null, 'child', p_student, null, null, p_category, p_summary, p_immediate);
end $$;

-- The log. p_opening identifies one look at the page: re-reading the list
-- after an action (same opening) is not a new look (UR-28).
drop function if exists app.safeguarding_log(uuid);
create function app.safeguarding_log(p_studio uuid, p_opening uuid default null)
  returns table (id uuid, student_name text, category text, summary text, immediate_risk boolean, status text,
                 raised_by text, created_at timestamptz, actions int, subject_kind text, subject_name text,
                 allegation boolean, student_id uuid)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_safeguarding_lead(p_studio) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner can read concerns' using errcode = 'insufficient_privilege';
  end if;
  if p_opening is null or not exists (select 1 from safeguarding_access a where a.user_id = auth.uid() and a.opening = p_opening
                                                                          and a.what = 'viewed the log') then
    insert into safeguarding_access (studio_id, user_id, what, opening) values (p_studio, auth.uid(), 'viewed the log', p_opening);
  end if;
  return query
  select c.id, s.first_name || ' ' || s.last_name, c.category, c.summary, c.immediate_risk, c.status,
         coalesce(u.full_name, 'Unknown'), c.created_at, (select count(*)::int from safeguarding_action a where a.concern_id = c.id),
         c.subject_kind,
         case c.subject_kind when 'child' then s.first_name || ' ' || s.last_name
                             when 'staff' then coalesce(sm.display_name, c.subject_text, 'Member of staff')
                             else coalesce(c.subject_text, 'An adult') end,
         c.allegation, c.student_id
    from safeguarding_concern c left join student s on s.id = c.student_id left join user_account u on u.id = c.raised_by
    left join staff_member sm on sm.id = c.subject_staff_id
   where c.studio_id = p_studio
     and (sm.user_id is null or sm.user_id <> auth.uid())
   order by (c.status = 'closed'), c.immediate_risk desc, c.created_at desc;
end $$;

-- Opening a concern is logged once per opening (UR-28). The one-argument
-- form logs every call, as before.
drop function if exists app.safeguarding_actions(uuid);
create function app.safeguarding_actions(p_concern uuid, p_opening uuid default null)
  returns table (note text, status_to text, by_name text, at timestamptz)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select c.studio_id into sid from safeguarding_concern c where c.id = p_concern;
  if sid is null or not app.can_read_concern(p_concern) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner can read concerns' using errcode = 'insufficient_privilege';
  end if;
  if p_opening is null or not exists (select 1 from safeguarding_access a where a.user_id = auth.uid() and a.opening = p_opening
                                                                          and a.concern_id = p_concern) then
    insert into safeguarding_access (studio_id, user_id, concern_id, what, opening) values (sid, auth.uid(), p_concern, 'opened a concern', p_opening);
  end if;
  return query select a.note, a.status_to, coalesce(u.full_name, 'Unknown'), a.at
    from safeguarding_action a left join user_account u on u.id = a.by_user where a.concern_id = p_concern order by a.at;
end $$;

create or replace function app.safeguarding_act(p_concern uuid, p_note text, p_status text default null) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select studio_id into sid from safeguarding_concern where id = p_concern;
  if sid is null or not app.can_read_concern(p_concern) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner act on concerns' using errcode = 'insufficient_privilege';
  end if;
  if coalesce(btrim(p_note), '') = '' then raise exception 'INVALID: record what was done' using errcode = 'check_violation'; end if;
  insert into safeguarding_action (concern_id, by_user, note, status_to) values (p_concern, auth.uid(), btrim(p_note), p_status);
  if p_status is not null then update safeguarding_concern set status = p_status, updated_at = now() where id = p_concern; end if;
  insert into safeguarding_access (studio_id, user_id, concern_id, what) values (sid, auth.uid(), p_concern, 'recorded an action');
end $$;

-- Who has looked: now for the lead as well as the owner, so each sees the
-- other's reads. Rows about a concern the viewer may not read are left out.
create or replace function app.safeguarding_access_log(p_studio uuid)
  returns table (who text, what text, concern uuid, at timestamptz)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_safeguarding_lead(p_studio) then
    raise exception 'FORBIDDEN: only the owner and the safeguarding lead review who has read the log' using errcode = 'insufficient_privilege';
  end if;
  return query select coalesce(u.full_name, 'Unknown'), a.what, a.concern_id, a.at from safeguarding_access a
    left join user_account u on u.id = a.user_id
   where a.studio_id = p_studio and (a.concern_id is null or app.can_read_concern(a.concern_id))
   order by a.at desc, a.id desc limit 500;
end $$;

-- Children a lead can pick for a hold or an absence watch (a lead may be a
-- teacher, who otherwise sees only their own students).
create or replace function app.safeguarding_students(p_studio uuid)
  returns table (id uuid, name text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_safeguarding_lead(p_studio) then return; end if;
  return query select s.id, s.first_name || ' ' || s.last_name from student s
   where s.studio_id = p_studio and s.deleted_at is null and s.first_name <> 'Former' order by s.last_name, s.first_name;
end $$;

-- ── UR-12 · Legal hold ─────────────────────────────────────────────────────
create table safeguarding_hold (
  student_id  uuid primary key references student(id) on delete cascade,
  studio_id   uuid not null references studio(id) on delete cascade,
  reason      text not null check (length(btrim(reason)) >= 3),
  set_by      uuid references user_account(id) on delete set null,
  set_at      timestamptz not null default now()
);
alter table safeguarding_hold enable row level security; alter table safeguarding_hold force row level security;
grant all on safeguarding_hold to service_role;

create or replace function app.set_safeguarding_hold(p_student uuid, p_reason text) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select studio_id into sid from student where id = p_student and deleted_at is null;
  if sid is null or not app.is_safeguarding_lead(sid) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner set a hold' using errcode = 'insufficient_privilege';
  end if;
  insert into safeguarding_hold (student_id, studio_id, reason, set_by) values (p_student, sid, btrim(p_reason), auth.uid())
  on conflict (student_id) do update set reason = excluded.reason, set_by = excluded.set_by, set_at = now();
  insert into safeguarding_access (studio_id, user_id, what) values (sid, auth.uid(), 'placed a legal hold');
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'update', 'safeguarding_hold', p_student, 'Legal hold placed');
end $$;

create or replace function app.release_safeguarding_hold(p_student uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select studio_id into sid from safeguarding_hold where student_id = p_student;
  if sid is null then return; end if;
  if not app.is_safeguarding_lead(sid) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner release a hold' using errcode = 'insufficient_privilege';
  end if;
  delete from safeguarding_hold where student_id = p_student;
  insert into safeguarding_access (studio_id, user_id, what) values (sid, auth.uid(), 'released a legal hold');
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'update', 'safeguarding_hold', p_student, 'Legal hold released');
end $$;

create or replace function app.safeguarding_holds(p_studio uuid)
  returns table (student_id uuid, name text, reason text, set_by text, set_at timestamptz)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_safeguarding_lead(p_studio) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner see holds' using errcode = 'insufficient_privilege';
  end if;
  return query select h.student_id, s.first_name || ' ' || s.last_name, h.reason, coalesce(u.full_name, 'Unknown'), h.set_at
    from safeguarding_hold h join student s on s.id = h.student_id left join user_account u on u.id = h.set_by
   where h.studio_id = p_studio order by h.set_at desc;
end $$;

-- Why a child's details must not be anonymised yet; null when nothing holds
-- them. Internal.
create or replace function app.retention_hold_reason(p_student uuid, p_concern_months smallint) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select case
    when exists (select 1 from safeguarding_hold h where h.student_id = p_student) then 'Legal hold set by the safeguarding lead'
    when exists (select 1 from safeguarding_concern c where c.student_id = p_student and c.status <> 'closed') then 'Safeguarding concern still open'
    when exists (select 1 from safeguarding_concern c where c.student_id = p_student and c.status = 'closed'
                   and (p_concern_months is null or c.updated_at >= now() - make_interval(months => p_concern_months)))
      then 'Safeguarding record still kept'
  end;
$$;

-- As 0040, plus: a held child is listed with the reason and not anonymised;
-- a prospect family with a held child is not removed; a closed concern about
-- a child under an explicit hold is not deleted.
drop function if exists app.apply_retention(uuid, boolean);
create function app.apply_retention(p_studio uuid, p_apply boolean default false)
  returns table (step text, student_id uuid, who text, left_on date, reason text)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare pol retention_policy; r record; held text;
begin
  if not app.has_role(p_studio, 'owner') then
    raise exception 'FORBIDDEN: only the owner runs data retention' using errcode = 'insufficient_privilege';
  end if;
  select * into pol from retention_policy where studio_id = p_studio;
  for r in select s.id, s.first_name || ' ' || s.last_name as who, app.leaver_since(s.id) as since,
                  exists (select 1 from medical_record m where m.student_id = s.id and m.deleted_at is null) as has_medical,
                  s.first_name = 'Former' as anonymised
             from student s join family f on f.id = s.family_id
            where s.studio_id = p_studio and s.deleted_at is null and not f.is_prospect loop
    continue when r.since is null;
    reason := null;
    if r.has_medical and r.since < current_date - make_interval(months => pol.medical_months) then
      step := 'medical'; student_id := r.id; who := r.who; left_on := r.since; return next;
      if p_apply then
        delete from medical_record where medical_record.student_id = r.id;
        insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
        values (p_studio, auth.uid(), 'retention', 'medical_record', r.id, 'Medical record deleted: left ' || r.since);
      end if;
    end if;
    if not r.anonymised and r.since < current_date - make_interval(months => pol.personal_months) then
      held := app.retention_hold_reason(r.id, pol.concern_months);
      if held is not null then
        step := 'held'; student_id := r.id; who := r.who; left_on := r.since; reason := held; return next;
        reason := null;
        continue;
      end if;
      step := 'anonymise'; student_id := r.id; who := r.who; left_on := r.since; return next;
      if p_apply then
        delete from emergency_contact where emergency_contact.student_id = r.id;
        delete from consent_record where consent_record.student_id = r.id;
        delete from student_reflection where student_reflection.student_id = r.id;
        delete from welfare_watch where welfare_watch.student_id = r.id;
        update feedback_note set private_note = null, going_well = null, work_on = null where feedback_note.student_id = r.id;
        update student set first_name = 'Former', last_name = 'student',
               date_of_birth = make_date(extract(year from date_of_birth)::int, 1, 1), user_id = null, login_enabled = false,
               updated_at = now() where id = r.id;
        insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
        values (p_studio, auth.uid(), 'retention', 'student', r.id, 'Details anonymised: left ' || r.since);
      end if;
    end if;
  end loop;
  reason := null;

  for r in select e.id, e.child_name, e.contact_name, greatest(e.updated_at, (select max(cs.starts_at) from trial t
                  join class_session cs on cs.id = t.session_id where t.enquiry_id = e.id))::date last_seen
             from enquiry e where e.studio_id = p_studio and e.deleted_at is null and e.stage <> 'enrolled' loop
    continue when r.last_seen >= current_date - pol.prospect_days;
    step := 'prospect'; student_id := null; who := coalesce(r.child_name, r.contact_name); left_on := r.last_seen; return next;
    if p_apply then
      delete from enquiry where id = r.id;
      insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
      values (p_studio, auth.uid(), 'retention', 'enquiry', r.id, 'Enquiry removed: no activity since ' || r.last_seen);
    end if;
  end loop;
  for r in select f.id, f.name, f.created_at::date made from family f
            where f.studio_id = p_studio and f.deleted_at is null and f.is_prospect
              and f.created_at < now() - make_interval(days => pol.prospect_days)
              and not exists (select 1 from student s join trial t on t.student_id = s.id join class_session cs on cs.id = t.session_id
                               where s.family_id = f.id and cs.starts_at > now() - make_interval(days => pol.prospect_days))
              and not exists (select 1 from invoice i where i.family_id = f.id and i.deleted_at is null)
              and not exists (select 1 from student s where s.family_id = f.id
                                and app.retention_hold_reason(s.id, pol.concern_months) is not null) loop
    step := 'prospect'; student_id := null; who := r.name; left_on := r.made; return next;
    if p_apply then
      delete from emergency_contact where emergency_contact.student_id in (select id from student where family_id = r.id);
      delete from medical_record where medical_record.student_id in (select id from student where family_id = r.id);
      update student set first_name = 'Former', last_name = 'prospect', date_of_birth = make_date(extract(year from date_of_birth)::int, 1, 1),
             deleted_at = now() where family_id = r.id;
      update guardian set full_name = 'Former prospect', email = null, phone = null, user_id = null, deleted_at = now() where family_id = r.id;
      update family set name = 'Former prospect', address_line1 = null, address_line2 = null, city = null, postcode = null,
             notes = null, deleted_at = now() where id = r.id;
      insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
      values (p_studio, auth.uid(), 'retention', 'family', r.id, 'Prospect record removed');
    end if;
  end loop;

  for r in select f.id, f.name, (select max(coalesce(i.issued_on, i.created_at::date)) from invoice i where i.family_id = f.id) last_inv
             from family f where f.studio_id = p_studio and f.deleted_at is null and not f.is_prospect and f.name <> 'Former family'
              and exists (select 1 from student s where s.family_id = f.id)
              and not exists (select 1 from student s where s.family_id = f.id and s.deleted_at is null and s.first_name <> 'Former') loop
    continue when r.last_inv is not null and r.last_inv >= current_date - make_interval(months => pol.financial_months);
    step := 'financial'; student_id := null; who := r.name; left_on := r.last_inv; return next;
    if p_apply then
      update guardian set full_name = 'Former guardian', email = null, phone = null, user_id = null where family_id = r.id;
      update family set name = 'Former family', address_line1 = null, address_line2 = null, city = null, postcode = null, notes = null
       where id = r.id;
      insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
      values (p_studio, auth.uid(), 'retention', 'family', r.id, 'Family details anonymised; invoices kept');
    end if;
  end loop;

  if pol.concern_months is not null then
    for r in select c.id, c.updated_at::date closed from safeguarding_concern c
              where c.studio_id = p_studio and c.status = 'closed'
                and c.updated_at < now() - make_interval(months => pol.concern_months)
                and not exists (select 1 from safeguarding_hold h where h.student_id = c.student_id) loop
      step := 'concern'; student_id := null; who := 'Closed concern'; left_on := r.closed; return next;
      if p_apply then
        delete from safeguarding_concern where id = r.id;
        insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
        values (p_studio, auth.uid(), 'retention', 'safeguarding_concern', r.id, 'Closed concern deleted: closed ' || r.closed);
      end if;
    end loop;
  end if;

  if p_apply then update retention_policy set last_run_at = now() where studio_id = p_studio; end if;
end $$;

-- ── UR-41 · Staff checks for the lead and the office ───────────────────────
-- The owner still records them; admins and the lead can read them.
create policy staff_check_read on staff_check for select
  using (deleted_at is null and (app.is_admin(studio_id) or app.is_safeguarding_lead(studio_id)));

-- Each active member of staff, their current DBS and anything due within 30
-- days. issue is null when nothing needs doing. Owner, admin and lead.
create or replace function app.staff_check_summary(p_studio uuid)
  returns table (staff_id uuid, name text, dbs_expires date, issue text, due date)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if not (app.is_admin(p_studio) or app.is_safeguarding_lead(p_studio)) then return; end if;
  return query
  with latest as (
    select distinct on (k.staff_id, k.kind) k.staff_id, k.kind, k.checked_on, k.expires_on
      from staff_check k where k.studio_id = p_studio and k.deleted_at is null
     order by k.staff_id, k.kind, k.checked_on desc, k.created_at desc)
  select sm.id, sm.display_name, d.expires_on,
         case when d.staff_id is null then 'No DBS on file'
              when d.expires_on is not null and d.expires_on < current_date then 'DBS expired'
              when soon.kind is not null then
                case when soon.expires_on < current_date then 'Expired: ' else 'Expires soon: ' end ||
                case soon.kind when 'dbs' then 'DBS' when 'safeguarding_training' then 'safeguarding training'
                               when 'first_aid' then 'first aid' else 'a check' end
         end,
         coalesce(case when d.expires_on < current_date then d.expires_on end, soon.expires_on)
    from staff_member sm
    left join latest d on d.staff_id = sm.id and d.kind = 'dbs'
    left join lateral (select l.kind, l.expires_on from latest l where l.staff_id = sm.id and l.expires_on is not null
                         and l.expires_on <= current_date + 30 order by l.expires_on limit 1) soon on true
   where sm.studio_id = p_studio and sm.deleted_at is null and sm.status = 'active'
   order by (d.staff_id is null) desc, coalesce(soon.expires_on, d.expires_on) nulls last, sm.display_name;
end $$;

-- The reminder now reaches the lead as well as the owner.
create or replace function app.remind_staff_checks(p_studio uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare c record; n int := 0; u uuid;
begin
  if auth.uid() is not null and not app.is_staff(p_studio) then return 0; end if;
  for c in select k.*, sm.display_name from staff_check k join staff_member sm on sm.id = k.staff_id and sm.deleted_at is null and sm.status = 'active'
            where k.studio_id = p_studio and k.deleted_at is null and k.reminded_at is null
              and k.expires_on is not null and k.expires_on <= current_date + 30
              and not exists (select 1 from staff_check newer where newer.staff_id = k.staff_id and newer.kind = k.kind
                                and newer.deleted_at is null and newer.checked_on > k.checked_on) loop
    for u in select distinct x from (select m.user_id x from membership m where m.studio_id = p_studio and m.role = 'owner' and m.deleted_at is null
                                     union select s.dsl_user_id from studio s where s.id = p_studio) y where x is not null loop
      perform app.notify_user(p_studio, u, 'staff_check_due',
        case when c.expires_on < current_date then 'Expired: ' else 'Due soon: ' end || c.display_name || '’s ' ||
        replace(case c.kind when 'dbs' then 'DBS check' else c.kind end, '_', ' '),
        'Expires ' || to_char(c.expires_on, 'FMDD Month YYYY'), '/people?tab=staff');
    end loop;
    update staff_check set reminded_at = now() where id = c.id;
    n := n + 1;
  end loop;
  return n;
end $$;

-- ── UR-58 · Absence as a welfare signal ────────────────────────────────────
-- Opt-in per child, by the lead: only watched children are looked at.
create table welfare_watch (
  student_id  uuid primary key references student(id) on delete cascade,
  studio_id   uuid not null references studio(id) on delete cascade,
  note        text,
  set_by      uuid references user_account(id) on delete set null,
  set_at      timestamptz not null default now()
);
alter table welfare_watch enable row level security; alter table welfare_watch force row level security;
grant all on welfare_watch to service_role;

create or replace function app.set_welfare_watch(p_student uuid, p_on boolean, p_note text default null) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select studio_id into sid from student where id = p_student and deleted_at is null;
  if sid is null or not app.is_safeguarding_lead(sid) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner watch attendance' using errcode = 'insufficient_privilege';
  end if;
  if p_on then
    insert into welfare_watch (student_id, studio_id, note, set_by) values (p_student, sid, nullif(btrim(p_note), ''), auth.uid())
    on conflict (student_id) do update set note = excluded.note;
    insert into safeguarding_access (studio_id, user_id, what) values (sid, auth.uid(), 'started watching a child’s attendance');
  else
    delete from welfare_watch where student_id = p_student;
    insert into safeguarding_access (studio_id, user_id, what) values (sid, auth.uid(), 'stopped watching a child’s attendance');
  end if;
end $$;

-- For each watched child: how many of their most recent sessions in a row
-- were missed without explanation ('absent'; 'excused' breaks the run).
create or replace function app.welfare_absences(p_studio uuid)
  returns table (student_id uuid, name text, note text, streak int, last_absent date, last_present date)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_safeguarding_lead(p_studio) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner see this' using errcode = 'insufficient_privilege';
  end if;
  return query
  select w.student_id, s.first_name || ' ' || s.last_name, w.note,
         coalesce((select count(*)::int from (
                     select ar.status, row_number() over (order by cs.starts_at desc) rn
                       from attendance_record ar join class_session cs on cs.id = ar.session_id and cs.deleted_at is null
                      where ar.student_id = w.student_id and ar.deleted_at is null and cs.starts_at < now()) m
                   where m.status = 'absent'
                     and m.rn < coalesce((select min(m2.rn) from (
                            select ar.status, row_number() over (order by cs.starts_at desc) rn
                              from attendance_record ar join class_session cs on cs.id = ar.session_id and cs.deleted_at is null
                             where ar.student_id = w.student_id and ar.deleted_at is null and cs.starts_at < now()) m2
                          where m2.status <> 'absent'), 2147483647)), 0),
         (select max(cs.starts_at)::date from attendance_record ar join class_session cs on cs.id = ar.session_id
           where ar.student_id = w.student_id and ar.deleted_at is null and ar.status = 'absent'),
         (select max(cs.starts_at)::date from attendance_record ar join class_session cs on cs.id = ar.session_id
           where ar.student_id = w.student_id and ar.deleted_at is null and ar.status in ('present', 'late'))
    from welfare_watch w join student s on s.id = w.student_id and s.deleted_at is null
   where w.studio_id = p_studio
   order by 4 desc, 2;
end $$;

-- ── UR-29 · Safeguarding export ────────────────────────────────────────────
-- For the lead and the owner only; an admin who is not the lead is refused.
-- The export is itself recorded in the access log and the audit trail.
create or replace function app.safeguarding_export(p_studio uuid) returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare out jsonb;
begin
  if not app.is_safeguarding_lead(p_studio) then
    raise exception 'FORBIDDEN: only the safeguarding lead and the owner export safeguarding records' using errcode = 'insufficient_privilege';
  end if;
  insert into safeguarding_access (studio_id, user_id, what) values (p_studio, auth.uid(), 'exported the safeguarding record');
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p_studio, auth.uid(), 'export', 'safeguarding', p_studio, 'Safeguarding record exported');
  select jsonb_build_object(
    'exported_at', now(),
    'exported_by', (select full_name from user_account where id = auth.uid()),
    'concerns', coalesce((select jsonb_agg(jsonb_build_object(
        'id', c.id, 'created_at', c.created_at, 'status', c.status, 'category', c.category, 'immediate_risk', c.immediate_risk,
        'subject_kind', c.subject_kind, 'allegation', c.allegation,
        'child', case when s.id is not null then s.first_name || ' ' || s.last_name end, 'child_id', c.student_id,
        'staff_member', sm.display_name, 'subject_text', c.subject_text,
        'summary', c.summary, 'raised_by', ru.full_name,
        'actions', coalesce((select jsonb_agg(jsonb_build_object('at', a.at, 'by', au.full_name, 'note', a.note, 'status_to', a.status_to) order by a.at)
                               from safeguarding_action a left join user_account au on au.id = a.by_user where a.concern_id = c.id), '[]'::jsonb))
        order by c.created_at)
      from safeguarding_concern c left join student s on s.id = c.student_id left join staff_member sm on sm.id = c.subject_staff_id
      left join user_account ru on ru.id = c.raised_by
     where c.studio_id = p_studio and (sm.user_id is null or sm.user_id <> auth.uid())), '[]'::jsonb),
    'staff_checks', coalesce((select jsonb_agg(jsonb_build_object('staff_member', sm.display_name, 'kind', k.kind, 'reference', k.reference,
        'checked_on', k.checked_on, 'expires_on', k.expires_on, 'note', k.note) order by sm.display_name, k.checked_on)
      from staff_check k join staff_member sm on sm.id = k.staff_id where k.studio_id = p_studio and k.deleted_at is null), '[]'::jsonb),
    'legal_holds', coalesce((select jsonb_agg(jsonb_build_object('child', s.first_name || ' ' || s.last_name, 'reason', h.reason, 'set_at', h.set_at))
      from safeguarding_hold h join student s on s.id = h.student_id where h.studio_id = p_studio), '[]'::jsonb),
    'access_log', coalesce((select jsonb_agg(jsonb_build_object('at', a.at, 'who', u.full_name, 'what', a.what, 'concern_id', a.concern_id) order by a.at, a.id)
      from safeguarding_access a left join user_account u on u.id = a.user_id
     where a.studio_id = p_studio and (a.concern_id is null or app.can_read_concern(a.concern_id))), '[]'::jsonb),
    'audit_log', coalesce((select jsonb_agg(jsonb_build_object('at', l.at, 'who', u.full_name, 'action', l.action, 'entity', l.entity,
        'entity_id', l.entity_id, 'summary', l.summary) order by l.at, l.id)
      from audit_log l left join user_account u on u.id = l.actor_id where l.studio_id = p_studio), '[]'::jsonb)
  ) into out;
  return out;
end $$;

-- ── UR-38 · "Ask to delete" ────────────────────────────────────────────────
alter type request_kind add value if not exists 'data_request';

create or replace function app.request_family_erasure(p_note text default null) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare f record; rid uuid;
begin
  select fm.id, fm.studio_id into f from family fm where fm.id in (select app.guardian_family_ids()) and fm.deleted_at is null limit 1;
  if f.id is null then raise exception 'FORBIDDEN: only a parent or carer can ask' using errcode = 'insufficient_privilege'; end if;
  insert into studio_request (studio_id, family_id, kind, subject, body, raised_by)
  values (f.studio_id, f.id, 'data_request'::text::request_kind, 'Please delete our family’s data',
          coalesce(nullif(btrim(p_note), '') || E'\n\n', '') ||
          'Asked from the Privacy page. Reply within one month. Some records must be kept for a set time (invoices for six years; '
          || 'safeguarding records as the school’s policy requires); everything else should be deleted or anonymised.',
          auth.uid())
  returning id into rid;
  perform app.notify_admins(f.studio_id, 'request', 'A family asked for their data to be deleted', 'Reply within one month.', '/requests');
  return rid;
end $$;

-- ── Grants ─────────────────────────────────────────────────────────────────
revoke all on function app.consent_effective(uuid, text), app.retention_hold_reason(uuid, smallint) from public;
revoke all on function app.can_see_consent(uuid), app.consent_now(uuid, text), app.consents(uuid), app.consent_history(uuid),
  app.set_consent(uuid, text, boolean, text, boolean), app.has_consent(uuid, consent_kind),
  app.can_read_concern(uuid), app.raise_concern_about(uuid, text, uuid, uuid, text, text, text, boolean), app.raise_concern(uuid, text, text, boolean),
  app.safeguarding_log(uuid, uuid), app.safeguarding_actions(uuid, uuid), app.safeguarding_act(uuid, text, text), app.safeguarding_access_log(uuid),
  app.safeguarding_students(uuid), app.set_safeguarding_hold(uuid, text), app.release_safeguarding_hold(uuid), app.safeguarding_holds(uuid),
  app.apply_retention(uuid, boolean), app.staff_check_summary(uuid), app.remind_staff_checks(uuid),
  app.set_welfare_watch(uuid, boolean, text), app.welfare_absences(uuid), app.safeguarding_export(uuid), app.request_family_erasure(text) from public;
grant execute on function app.can_see_consent(uuid), app.consent_now(uuid, text), app.consent_kinds(), app.consents(uuid), app.consent_history(uuid),
  app.set_consent(uuid, text, boolean, text, boolean), app.has_consent(uuid, consent_kind),
  app.can_read_concern(uuid), app.raise_concern_about(uuid, text, uuid, uuid, text, text, text, boolean), app.raise_concern(uuid, text, text, boolean),
  app.safeguarding_log(uuid, uuid), app.safeguarding_actions(uuid, uuid), app.safeguarding_act(uuid, text, text), app.safeguarding_access_log(uuid),
  app.safeguarding_students(uuid), app.set_safeguarding_hold(uuid, text), app.release_safeguarding_hold(uuid), app.safeguarding_holds(uuid),
  app.apply_retention(uuid, boolean), app.staff_check_summary(uuid), app.remind_staff_checks(uuid),
  app.set_welfare_watch(uuid, boolean, text), app.welfare_absences(uuid), app.safeguarding_export(uuid), app.request_family_erasure(text) to authenticated;

-- ── 0048_register_fixes.sql ───────────────────────────────────────────────
-- ============================================================================
-- 0048 · Register fixes from the end-user panel (UR-04, UR-07, UR-27, UR-36,
--        UR-37, UR-49, UR-54, UR-56)
-- ----------------------------------------------------------------------------
--  1. School settings: register window, travel between sites, make-ups.
--  2. Marks know what kind of mark they are, so a late "mark the rest" can
--     never overwrite a mark someone actually made (UR-04).
--  3. Registers can be changed only around the class; the office amends
--     later with a reason (UR-37).
--  4. Absence reports reach the session and the register (UR-07), and
--     students of 13 and over can report their own (UR-49).
--  5. Cancelling tells booked trial families before their trial is cancelled,
--     and asks the office to rebook (UR-36). Students hear about
--     cancellations and cover in their own bell (UR-49).
--  6. Cover: a clash check with travel time, a handover note, and access to
--     the children only on the day (UR-27).
--  7. Make-up offers after a cancellation or a reported absence (UR-56).
--  8. Small things: a session's state for a stale link, attendance "this
--     term" (UR-54).
-- ============================================================================

-- ── 1. Settings ────────────────────────────────────────────────────────────
alter table studio add column register_opens_before_min smallint not null default 30
  check (register_opens_before_min between 0 and 720);
alter table studio add column register_edit_days smallint not null default 7
  check (register_edit_days between 0 and 60);
alter table studio add column cover_travel_min smallint not null default 20
  check (cover_travel_min between 0 and 240);
-- off: no make-ups offered · cancelled: when the school cancels a class ·
-- cancelled_and_absence: also when a family reports an absence in advance.
alter table studio add column makeup_policy text not null default 'off'
  check (makeup_policy in ('off', 'cancelled', 'cancelled_and_absence'));
alter table studio add column makeup_window_days smallint not null default 28
  check (makeup_window_days between 1 and 120);

-- ── 2. What kind of mark ───────────────────────────────────────────────────
-- explicit: a teacher or the office tapped this child · reported: the family
-- said in advance · rest: "Mark the rest here". An explicit mark beats the
-- others whatever the clocks say; between marks of the same kind the later
-- device time wins (MARK_ATTENDANCE in lib/repos/teaching.ts).
alter table attendance_record add column mark_kind text not null default 'explicit'
  check (mark_kind in ('explicit', 'reported', 'rest'));

create or replace function app.mark_rank(p_kind text) returns int
  language sql immutable as $$
  select case p_kind when 'rest' then 0 when 'reported' then 1 else 2 end
$$;
grant execute on function app.mark_rank(text) to authenticated, service_role, anon;

-- ── 3. The register window ─────────────────────────────────────────────────
create or replace function app.register_window(p_session uuid)
  returns table (opens_at timestamptz, closes_at timestamptz, state text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select cs.starts_at - make_interval(mins => st.register_opens_before_min),
         cs.ends_at + make_interval(days => st.register_edit_days),
         case when now() < cs.starts_at - make_interval(mins => st.register_opens_before_min) then 'early'
              when now() > cs.ends_at + make_interval(days => st.register_edit_days) then 'late'
              else 'open' end
    from class_session cs join studio st on st.id = cs.studio_id
   where cs.id = p_session
$$;
revoke all on function app.register_window(uuid) from public;
grant execute on function app.register_window(uuid) to authenticated, service_role;

-- Writes outside the window are refused, for teachers and the office alike.
-- The office amends through app.amend_attendance, which records why.
-- Advance absence reports (mark_kind 'reported', before the class) and work
-- with no signed-in user or as the service role (the seed, imports, server
-- jobs) are not register-taking.
create or replace function app.guard_register_window() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare w record;
begin
  if auth.uid() is null or current_setting('role', true) = 'service_role' then return new; end if;
  -- Anyone else who may not write this register is refused by the policies.
  if not (app.is_admin(new.studio_id) or exists (select 1 from class_session cs where cs.id = new.session_id
            and cs.class_id in (select app.teacher_class_ids()))) and new.mark_kind <> 'reported' then
    return new;
  end if;
  select * into w from app.register_window(new.session_id);
  if w.state is null or w.state = 'open' then return new; end if;
  if new.mark_kind = 'reported' and w.state = 'early' then return new; end if;
  if app.is_admin(new.studio_id) and coalesce(current_setting('app.amend_reason', true), '') <> '' then return new; end if;
  if w.state = 'early' then
    raise exception 'REGISTER_LOCKED: this register opens at % — % minutes before the class',
      to_char(w.opens_at at time zone (select timezone from studio where id = new.studio_id), 'HH24:MI "on" FMDay FMDD FMMonth'),
      (select register_opens_before_min from studio where id = new.studio_id)
      using errcode = 'check_violation';
  end if;
  raise exception 'REGISTER_LOCKED: this register can no longer be changed — ask the office to amend it'
    using errcode = 'check_violation';
end $$;
create trigger attendance_window_guard before insert or update on attendance_record
  for each row execute function app.guard_register_window();

-- The office changes an old register, saying why. Audited.
create or replace function app.amend_attendance(p_session uuid, p_student uuid, p_status attendance_status, p_reason text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; lbl text;
begin
  select studio_id into sid from class_session where id = p_session and deleted_at is null;
  if sid is null then raise exception 'NOT_FOUND: session' using errcode = 'no_data_found'; end if;
  if not app.is_admin(sid) then raise exception 'FORBIDDEN: only the office can amend a register' using errcode = 'insufficient_privilege'; end if;
  if coalesce(btrim(p_reason), '') = '' then raise exception 'INVALID: say why the register is being amended' using errcode = 'check_violation'; end if;
  perform set_config('app.amend_reason', btrim(p_reason), true);
  insert into attendance_record (studio_id, session_id, student_id, status, marked_by, client_marked_at, mark_kind)
  values (sid, p_session, p_student, p_status, auth.uid(), now(), 'explicit')
  on conflict (session_id, student_id) do update
    set status = excluded.status, reason = null, marked_by = excluded.marked_by, marked_at = now(),
        client_marked_at = excluded.client_marked_at, mark_kind = 'explicit', reported_by_guardian = false,
        updated_at = now();
  perform set_config('app.amend_reason', '', true);
  lbl := app.session_label(p_session);
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'amend_register', 'class_session', p_session,
          lbl || ': ' || (select first_name || ' ' || last_name from student where id = p_student)
              || ' → ' || p_status::text || ' (' || btrim(p_reason) || ')');
end $$;
revoke all on function app.amend_attendance(uuid, uuid, attendance_status, text) from public;
grant execute on function app.amend_attendance(uuid, uuid, attendance_status, text) to authenticated, service_role;

-- Closing follows the same window for teachers.
create or replace function app.close_register(p_session uuid) returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; cid uuid; unmarked integer; w record;
begin
  select cs.studio_id, cs.class_id into sid, cid
    from class_session cs where cs.id = p_session and cs.deleted_at is null;
  if sid is null then return false; end if;

  if not (app.is_admin(sid) or cid in (select app.teacher_class_ids())) then
    raise exception 'FORBIDDEN: not your class' using errcode = 'insufficient_privilege';
  end if;
  select * into w from app.register_window(p_session);
  if w.state <> 'open' and not app.is_admin(sid) then
    raise exception 'REGISTER_LOCKED: %', case w.state when 'early' then 'this class has not started yet'
      else 'this register can no longer be changed — ask the office' end using errcode = 'check_violation';
  end if;

  select count(*)::int into unmarked
    from enrolment e
   where e.class_id = cid and e.status = 'active' and e.deleted_at is null
     and not exists (select 1 from attendance_record ar
                      where ar.session_id = p_session and ar.student_id = e.student_id
                        and ar.deleted_at is null);
  if unmarked > 0 then
    raise exception 'REGISTER_INCOMPLETE: % still unmarked', unmarked
      using errcode = 'check_violation';
  end if;

  update class_session set register_closed_at = now(), updated_at = now() where id = p_session;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'close_register', 'class_session', p_session, 'register closed');
  return true;
end $$;

-- ── 4. Absence reports ─────────────────────────────────────────────────────
create table absence_report (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  student_id   uuid not null references student(id) on delete cascade,
  session_id   uuid not null references class_session(id) on delete cascade,
  note         text,
  reporter     text not null check (reporter in ('guardian', 'student')),
  reported_by  uuid references user_account(id) on delete set null,
  status       text not null default 'active' check (status in ('active', 'withdrawn')),
  communication_id uuid references communication(id) on delete set null,
  created_at   timestamptz not null default now(),
  withdrawn_at timestamptz
);
create unique index absence_report_once on absence_report (session_id, student_id) where status = 'active';
create index absence_report_student on absence_report (student_id, created_at desc);
alter table absence_report enable row level security;
alter table absence_report force row level security;
-- Read: the office, the class's teachers (cover on the day), the child's own
-- guardians and the student. Writes go through the functions below.
create policy absence_report_read on absence_report for select using (
  studio_id in (select app.studio_ids()) and (
    app.is_admin(studio_id)
    or exists (select 1 from class_session cs where cs.id = absence_report.session_id
                 and cs.class_id in (select app.teacher_class_ids()))
    or student_id in (select app.guardian_student_ids())
    or student_id = app.student_self_id()));
grant select on absence_report to authenticated;
grant all on absence_report to service_role;

-- Who may report for a child: their own guardians, or the student when 13+.
create or replace function app.may_report_absence(p_student uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select case
    when p_student in (select app.guardian_student_ids()) then 'guardian'
    when p_student = app.student_self_id()
         and extract(year from age(current_date, (select date_of_birth from student where id = p_student))) >= 13 then 'student'
  end
$$;
grant execute on function app.may_report_absence(uuid) to authenticated;

-- The child's own classes still to come: enrolled classes, a booked trial,
-- drop-ins and make-ups. Only these days can be reported.
create or replace function app.absence_options(p_student uuid, p_days int default 42)
  returns table (session_id uuid, class_name text, starts_at timestamptz, ends_at timestamptz,
                 report_id uuid, note text, withdrawable boolean)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if app.may_report_absence(p_student) is null then
    raise exception 'FORBIDDEN: only a child''s own family can report an absence' using errcode = 'insufficient_privilege';
  end if;
  return query
  with mine as (
    select cs.id from class_session cs
      join enrolment e on e.class_id = cs.class_id and e.student_id = p_student and e.status = 'active' and e.deleted_at is null
    union select t.session_id from trial t where t.student_id = p_student and t.status = 'booked' and t.deleted_at is null and t.session_id is not null
    union select d.session_id from drop_in_booking d where d.student_id = p_student and d.status = 'booked'
  )
  select cs.id, c.name, cs.starts_at, cs.ends_at, r.id, r.note, (r.id is not null and cs.starts_at > now())
    from mine join class_session cs on cs.id = mine.id
    join class c on c.id = cs.class_id
    left join absence_report r on r.session_id = cs.id and r.student_id = p_student and r.status = 'active'
   where cs.deleted_at is null and cs.status = 'scheduled'
     and cs.starts_at > now() and cs.starts_at < now() + make_interval(days => greatest(1, least(p_days, 180)))
   order by cs.starts_at;
end $$;
revoke all on function app.absence_options(uuid, int) from public;
grant execute on function app.absence_options(uuid, int) to authenticated;

-- One report per session. It pre-marks the register "excused" (reported), a
-- mark the teacher can change on the day; a copy goes to the office inbox.
create or replace function app.report_absence(p_student uuid, p_sessions uuid[], p_note text default null)
  returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare who text; s student; sess record; n int := 0; days text[] := '{}'; cid uuid; note text; policy text;
begin
  who := app.may_report_absence(p_student);
  if who is null then
    raise exception 'FORBIDDEN: only a child''s own family can report an absence' using errcode = 'insufficient_privilege';
  end if;
  if coalesce(array_length(p_sessions, 1), 0) = 0 then
    raise exception 'INVALID: choose at least one class' using errcode = 'check_violation';
  end if;
  select * into s from student where id = p_student;
  note := nullif(btrim(coalesce(p_note, '')), '');
  for sess in
    select cs.id, cs.starts_at, c.name from class_session cs join class c on c.id = cs.class_id
     where cs.id = any (p_sessions) order by cs.starts_at
  loop
    if not exists (select 1 from app.absence_options(p_student, 180) o where o.session_id = sess.id) then
      raise exception 'INVALID: % on % is not a class % can be reported absent from — it has started, finished or is not theirs. Send a message instead.',
        sess.name, to_char(sess.starts_at, 'FMDD Mon'), s.first_name using errcode = 'check_violation';
    end if;
    insert into absence_report (studio_id, student_id, session_id, note, reporter, reported_by)
    values (s.studio_id, s.id, sess.id, note, who, auth.uid())
    on conflict (session_id, student_id) where status = 'active' do update set note = excluded.note;
    insert into attendance_record (studio_id, session_id, student_id, status, reason, reported_by_guardian,
                                   marked_by, client_marked_at, mark_kind)
    values (s.studio_id, sess.id, s.id, 'excused', note, true, auth.uid(), now(), 'reported')
    on conflict (session_id, student_id) do update
      set status = 'excused', reason = excluded.reason, reported_by_guardian = true, marked_by = excluded.marked_by,
          marked_at = now(), client_marked_at = excluded.client_marked_at, mark_kind = 'reported', updated_at = now()
      where app.mark_rank(attendance_record.mark_kind) <= 1;
    days := days || (sess.name || ' ' || to_char(sess.starts_at at time zone (select timezone from studio where id = s.studio_id), 'FMDy DD Mon'));
    n := n + 1;
  end loop;

  -- The office's copy, in the inbox as before.
  insert into communication (studio_id, kind, channel, family_id, subject, body, sent_by)
  values (s.studio_id, 'direct', 'in_app', s.family_id,
          'Absence: ' || s.first_name || ' — ' || array_to_string(days, ', '),
          coalesce(note, s.first_name || ' will not be at class.')
            || case when who = 'student' then E'\n\nReported by ' || s.first_name || ' in the student app.' else '' end,
          auth.uid())
  returning id into cid;
  update absence_report set communication_id = cid
   where student_id = s.id and session_id = any (p_sessions) and status = 'active';

  -- A student's own report also tells their family (UR-49); the office hears
  -- through the inbox copy above, as for any message from a family.
  if who = 'student' then
    perform app.notify_family(s.family_id, 'absence_reported', s.first_name || ' can’t make ' || array_to_string(days, ', '),
      coalesce(note, 'Reported in the student app.'), '/family/children');
  end if;

  select makeup_policy into policy from studio where id = s.studio_id;
  if policy = 'cancelled_and_absence' then
    perform app.offer_makeup(s.id, x, 'absence') from unnest(p_sessions) x;
  end if;
  return n;
end $$;
revoke all on function app.report_absence(uuid, uuid[], text) from public;
grant execute on function app.report_absence(uuid, uuid[], text) to authenticated;

-- Changed their mind: allowed until the class starts.
create or replace function app.withdraw_absence(p_report uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r absence_report; starts timestamptz; lbl text;
begin
  select * into r from absence_report where id = p_report and status = 'active';
  if r.id is null then raise exception 'NOT_FOUND: that report' using errcode = 'no_data_found'; end if;
  if app.may_report_absence(r.student_id) is null then
    raise exception 'FORBIDDEN: not your report' using errcode = 'insufficient_privilege';
  end if;
  select starts_at into starts from class_session where id = r.session_id;
  if starts <= now() then
    raise exception 'INVALID: the class has started, so the teacher has the register now — send the studio a message instead'
      using errcode = 'check_violation';
  end if;
  update absence_report set status = 'withdrawn', withdrawn_at = now() where id = r.id;
  -- Only the family's pre-mark goes; a mark the teacher made stays.
  delete from attendance_record where session_id = r.session_id and student_id = r.student_id and mark_kind = 'reported';
  update makeup_offer set status = 'withdrawn', updated_at = now()
   where from_session_id = r.session_id and student_id = r.student_id and reason = 'absence' and status = 'open';
  lbl := app.session_label(r.session_id);
  insert into communication (studio_id, kind, channel, family_id, subject, body, sent_by, reply_to)
  select r.studio_id, 'direct', 'in_app', s.family_id, 'Absence withdrawn: ' || s.first_name || ' — ' || lbl,
         s.first_name || ' will be at ' || lbl || ' after all.', auth.uid(), r.communication_id
    from student s where s.id = r.student_id;
end $$;
revoke all on function app.withdraw_absence(uuid) from public;
grant execute on function app.withdraw_absence(uuid) to authenticated;

-- ── 5. Cancelling: trial families first, then the office rebooks (UR-36) ──
-- Students with their own login hear about changes too (UR-49).
create or replace function app.announce_session(p_session uuid, p_subject text, p_body text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; fam uuid; u uuid;
begin
  select s.*, c.name, c.teacher_id as class_teacher into cs
    from class_session s join class c on c.id = s.class_id where s.id = p_session;
  insert into communication (studio_id, kind, channel, class_id, subject, body)
  values (cs.studio_id, 'class_broadcast', 'in_app', cs.class_id, p_subject, p_body);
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
    perform app.notify_family(fam, 'schedule_change', p_subject, left(p_body, 140), '/family/schedule');
  end loop;
  for u in
    select distinct st.user_id from student st
     where st.user_id is not null and st.login_enabled and st.deleted_at is null
       and (st.id in (select e.student_id from enrolment e where e.class_id = cs.class_id and e.status = 'active' and e.deleted_at is null)
            or st.id in (select d.student_id from drop_in_booking d where d.session_id = cs.id and d.status = 'booked'))
  loop
    perform app.notify_user(cs.studio_id, u, 'schedule_change', p_subject, left(p_body, 140), '/learn/timetable');
  end loop;
  for u in
    select distinct sm.user_id from staff_member sm
     where sm.id in (cs.class_teacher, cs.teacher_id) and sm.user_id is not null
  loop
    perform app.notify_user(cs.studio_id, u, 'schedule_change', p_subject, left(p_body, 140), '/teach');
  end loop;
end $$;

create or replace function app.cancel_session(p_session uuid, p_reason text, p_message text default null, p_notify boolean default true)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs class_session; lbl text; t record;
begin
  select * into cs from class_session where id = p_session and deleted_at is null;
  if cs.id is null then raise exception 'NOT_FOUND: session' using errcode = 'no_data_found'; end if;
  if not app.is_admin(cs.studio_id) then raise exception 'FORBIDDEN: only the office can cancel a class' using errcode = 'insufficient_privilege'; end if;
  if cs.status = 'cancelled' then raise exception 'INVALID: already cancelled' using errcode = 'check_violation'; end if;
  if cs.register_closed_at is not null then
    raise exception 'INVALID: this class has already been taught — its register is closed' using errcode = 'check_violation';
  end if;
  if coalesce(btrim(p_reason), '') = '' then raise exception 'INVALID: give a reason' using errcode = 'check_violation'; end if;
  lbl := app.session_label(p_session);
  -- Tell everyone while the trials are still booked, so trial families are
  -- among those told (announce_session selects booked trials).
  if p_notify then
    perform app.announce_session(p_session, 'Cancelled: ' || lbl,
      coalesce(nullif(btrim(p_message), ''), 'Sorry — ' || lbl || ' is cancelled (' || btrim(p_reason) || ').'));
  end if;
  -- Each trial needs a new date: the office is asked to rebook it.
  for t in
    select tr.id, tr.enquiry_id, st.first_name, st.last_name, st.family_id from trial tr join student st on st.id = tr.student_id
     where tr.session_id = p_session and tr.status = 'booked' and tr.deleted_at is null
  loop
    -- A trial family often has no login yet: their copy goes by email.
    if p_notify then
      insert into outbound_message (studio_id, channel, to_name, to_address, subject, body, enquiry_id)
      select cs.studio_id, 'email', g.full_name, g.email, 'Cancelled: ' || lbl,
             coalesce(nullif(btrim(p_message), ''), 'Sorry — ' || lbl || ' is cancelled (' || btrim(p_reason) || ').')
               || E'\n\nWe will be in touch to find ' || t.first_name || ' another date for their trial.', t.enquiry_id
        from guardian g
       where g.family_id = t.family_id and g.deleted_at is null and g.user_id is null and coalesce(g.email, '') ~ '@';
    end if;
    perform app.notify_admins(cs.studio_id, 'new_trial', 'Rebook a trial: ' || t.first_name || ' ' || t.last_name,
      'Their trial at ' || lbl || ' was cancelled (' || btrim(p_reason) || '). Offer another date.', '/enrolment');
  end loop;
  update class_session set status = 'cancelled', cancel_reason = btrim(p_reason),
         changed_at = now(), changed_by = auth.uid(), updated_at = now() where id = p_session;
  update trial set status = 'cancelled', outcome_note = 'Session cancelled: ' || btrim(p_reason) || ' — to rebook', updated_at = now()
   where session_id = p_session and status = 'booked';
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (cs.studio_id, auth.uid(), 'cancel', 'class_session', p_session, lbl || ': ' || btrim(p_reason));
end $$;

-- ── 6. Cover (UR-27) ───────────────────────────────────────────────────────
alter table class_session add column handover_note text;

create or replace function app.my_staff_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select id from staff_member where user_id = auth.uid() and deleted_at is null
$$;
grant execute on function app.my_staff_ids() to authenticated;

-- What the teacher is already doing around this session. Different sites
-- need travel time between them (studio.cover_travel_min).
create or replace function app.cover_clashes(p_session uuid, p_teacher uuid)
  returns table (session_id uuid, class_name text, starts_at timestamptz, ends_at timestamptz,
                 location text, needs_travel boolean)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select studio_id into sid from class_session where id = p_session;
  if sid is null or not app.is_admin(sid) then
    raise exception 'FORBIDDEN: only the office arranges cover' using errcode = 'insufficient_privilege';
  end if;
  return query
  select o.id, c2.name, o.starts_at, o.ends_at, l2.name, (c2.location_id is distinct from c.location_id)
    from class_session cs
    join class c on c.id = cs.class_id
    join studio st on st.id = cs.studio_id
    join class_session o on o.studio_id = cs.studio_id and o.id <> cs.id and o.deleted_at is null and o.status <> 'cancelled'
    join class c2 on c2.id = o.class_id and c2.deleted_at is null
    left join location l2 on l2.id = c2.location_id
   where cs.id = p_session
     and (coalesce(o.teacher_id, c2.teacher_id) = p_teacher or c2.assistant_id = p_teacher)
     and o.starts_at < cs.ends_at + case when c2.location_id is distinct from c.location_id
                                          then make_interval(mins => st.cover_travel_min) else interval '0' end
     and o.ends_at + case when c2.location_id is distinct from c.location_id
                          then make_interval(mins => st.cover_travel_min) else interval '0' end > cs.starts_at
   order by o.starts_at;
end $$;
revoke all on function app.cover_clashes(uuid, uuid) from public;
grant execute on function app.cover_clashes(uuid, uuid) to authenticated, service_role;

drop function if exists app.cover_session(uuid, uuid, text, boolean);
create function app.cover_session(p_session uuid, p_teacher uuid, p_message text default null,
                                  p_notify_families boolean default false, p_handover text default null,
                                  p_override boolean default false)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; who text; lbl text; u uuid; clash record; tz text;
begin
  select s.*, c.teacher_id as class_teacher into cs from class_session s join class c on c.id = s.class_id
   where s.id = p_session and s.deleted_at is null;
  if cs.id is null then raise exception 'NOT_FOUND: session' using errcode = 'no_data_found'; end if;
  if not app.is_admin(cs.studio_id) then raise exception 'FORBIDDEN: only the office can arrange cover' using errcode = 'insufficient_privilege'; end if;
  if cs.status = 'cancelled' then raise exception 'INVALID: that class is cancelled' using errcode = 'check_violation'; end if;
  if p_teacher is not null then
    select display_name, user_id into who, u from staff_member
     where id = p_teacher and studio_id = cs.studio_id and status = 'active' and deleted_at is null;
    if who is null then raise exception 'INVALID: choose an active teacher at this school' using errcode = 'check_violation'; end if;
    if not p_override then
      select * into clash from app.cover_clashes(p_session, p_teacher) limit 1;
      if clash.session_id is not null then
        tz := (select timezone from studio where id = cs.studio_id);
        raise exception '%', 'CLASH: ' || who || ' teaches ' || clash.class_name || ' from '
          || to_char(clash.starts_at at time zone tz, 'HH24:MI') || ' to ' || to_char(clash.ends_at at time zone tz, 'HH24:MI')
          || coalesce(' at ' || clash.location, '')
          || case when clash.needs_travel then ', a different site, so there is no time to travel' else '' end
          using errcode = 'check_violation';
      end if;
    end if;
    if p_teacher = cs.class_teacher then p_teacher := null; end if;   -- back to the usual teacher
  end if;
  lbl := app.session_label(p_session);
  update class_session set teacher_id = p_teacher,
         handover_note = coalesce(nullif(btrim(p_handover), ''), handover_note),
         changed_at = now(), changed_by = auth.uid(), updated_at = now()
   where id = p_session;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (cs.studio_id, auth.uid(), 'cover', 'class_session', p_session,
          lbl || coalesce(': covered by ' || who, ': back to the usual teacher')
             || case when p_override then ' (clash accepted)' else '' end);
  if p_teacher is not null then
    perform app.notify_user(cs.studio_id, u, 'cover_assigned', 'You are covering ' || lbl,
      coalesce(nullif(btrim(p_message), ''), 'The register, safety notes and handover are on your Today screen on the day.'), '/teach');
  end if;
  if p_notify_families and p_teacher is not null then
    perform app.announce_session(p_session, 'Cover: ' || lbl,
      coalesce(nullif(btrim(p_message), ''), who || ' will be teaching ' || lbl || '.'));
  end if;
  update studio_request set status = 'answered', answer = coalesce('Covered by ' || who, 'No cover needed'),
         answered_by = auth.uid(), answered_at = now()
   where session_id = p_session and status in ('open', 'in_progress');
end $$;
revoke all on function app.cover_session(uuid, uuid, text, boolean, text, boolean) from public;
grant execute on function app.cover_session(uuid, uuid, text, boolean, text, boolean) to authenticated, service_role;

-- A teacher asking for cover can leave the handover with the request.
drop function if exists app.request_cover(uuid, text);
create function app.request_cover(p_session uuid, p_reason text, p_handover text default null) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; rid uuid; me uuid;
begin
  select s.*, c.teacher_id as class_teacher into cs from class_session s join class c on c.id = s.class_id
   where s.id = p_session and s.deleted_at is null;
  select id into me from staff_member where user_id = auth.uid() and studio_id = cs.studio_id and deleted_at is null;
  if me is null or me <> coalesce(cs.teacher_id, cs.class_teacher) then
    raise exception 'FORBIDDEN: you can only ask for cover for a class you are teaching' using errcode = 'insufficient_privilege';
  end if;
  if cs.starts_at < now() then raise exception 'INVALID: that class has already started' using errcode = 'check_violation'; end if;
  insert into studio_request (studio_id, session_id, kind, subject, body, raised_by)
  values (cs.studio_id, p_session, 'other', 'Cover needed: ' || app.session_label(p_session),
          coalesce(nullif(btrim(p_reason), ''), 'Cover requested.')
            || coalesce(E'\n\nHandover: ' || nullif(btrim(p_handover), ''), ''), auth.uid())
  returning id into rid;
  if nullif(btrim(p_handover), '') is not null then
    update class_session set handover_note = btrim(p_handover), updated_at = now() where id = p_session;
  end if;
  return rid;
end $$;
revoke all on function app.request_cover(uuid, text, text) from public;
grant execute on function app.request_cover(uuid, text, text) to authenticated, service_role;

-- Cover gives the children's details on the session's day only (was two days
-- before to fourteen after). The covering teacher still sees the session
-- itself on their timetable ahead of time.
create or replace function app.teacher_class_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select c.id from class c
    join staff_member s on s.id in (c.teacher_id, c.assistant_id)
   where s.user_id = auth.uid() and s.deleted_at is null and c.deleted_at is null
     and app.studio_writable(c.studio_id) and app.in_scope(c.studio_id)
  union
  select cs.class_id from class_session cs
    join staff_member s on s.id = cs.teacher_id
    join studio st on st.id = cs.studio_id
   where s.user_id = auth.uid() and s.deleted_at is null and cs.deleted_at is null
     and cs.status <> 'cancelled'
     and (cs.starts_at at time zone st.timezone)::date = (now() at time zone st.timezone)::date
     and app.studio_writable(cs.studio_id) and app.in_scope(cs.studio_id)
$$;

create policy session_cover_read on class_session for select
  using (deleted_at is null and teacher_id in (select app.my_staff_ids()) and app.in_scope(studio_id));

-- ── 7. Make-up offers (UR-56) ──────────────────────────────────────────────
-- Kept small: an offer per child per missed session, booked into a suitable
-- class with space as a free drop-in. Account credit for cancellations stays
-- with billing (studio.credit_cancelled_classes); when that is on, it is the
-- remedy and no make-up is offered for a cancellation.
create table makeup_offer (
  id               uuid primary key default gen_random_uuid(),
  studio_id        uuid not null references studio(id) on delete cascade,
  student_id       uuid not null references student(id) on delete cascade,
  from_session_id  uuid not null references class_session(id) on delete cascade,
  reason           text not null check (reason in ('cancelled', 'absence')),
  status           text not null default 'open' check (status in ('open', 'booked', 'declined', 'withdrawn')),
  booking_id       uuid references drop_in_booking(id) on delete set null,
  booked_session_id uuid references class_session(id) on delete set null,
  expires_on       date not null,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  unique (from_session_id, student_id)
);
alter table makeup_offer enable row level security;
alter table makeup_offer force row level security;
create policy makeup_offer_read on makeup_offer for select using (
  studio_id in (select app.studio_ids()) and (
    app.is_admin(studio_id) or student_id in (select app.guardian_student_ids()) or student_id = app.student_self_id()));
grant select on makeup_offer to authenticated;
grant all on makeup_offer to service_role;

create or replace function app.offer_makeup(p_student uuid, p_from uuid, p_reason text) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare st studio; s student; oid uuid; lbl text;
begin
  select x.* into st from studio x join class_session cs on cs.studio_id = x.id where cs.id = p_from;
  select * into s from student where id = p_student and deleted_at is null;
  if st.id is null or s.id is null or st.makeup_policy = 'off' then return null; end if;
  if p_reason = 'absence' and st.makeup_policy <> 'cancelled_and_absence' then return null; end if;
  insert into makeup_offer (studio_id, student_id, from_session_id, reason, expires_on)
  values (st.id, s.id, p_from, p_reason, current_date + st.makeup_window_days)
  on conflict (from_session_id, student_id) do update set status = 'open', reason = excluded.reason, updated_at = now()
    where makeup_offer.status in ('withdrawn', 'declined')
  returning id into oid;
  if oid is not null then
    lbl := app.session_label(p_from);
    perform app.notify_family(s.family_id, 'makeup_offer', 'A make-up class for ' || s.first_name,
      'Instead of ' || lbl || ', choose another class with space by ' || to_char(current_date + st.makeup_window_days, 'FMDD Mon') || '.',
      '/family');
  end if;
  return oid;
end $$;
revoke all on function app.offer_makeup(uuid, uuid, text) from public, authenticated, anon;

create or replace function app.on_session_cancelled_makeup() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare st studio; e record;
begin
  if new.status <> 'cancelled' or old.status = 'cancelled' then return null; end if;
  select * into st from studio where id = new.studio_id;
  if st.makeup_policy = 'off' or st.credit_cancelled_classes then return null; end if;
  for e in select en.student_id from enrolment en
            where en.class_id = new.class_id and en.status = 'active' and en.deleted_at is null loop
    perform app.offer_makeup(e.student_id, new.id, 'cancelled');
  end loop;
  return null;
end $$;
create trigger session_cancelled_makeup after update of status on class_session
  for each row execute function app.on_session_cancelled_makeup();

create or replace function app.may_book_makeup(p_offer uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (select 1 from makeup_offer o where o.id = p_offer and (
    app.is_admin(o.studio_id) or o.student_id in (select app.guardian_student_ids()) or o.student_id = app.student_self_id()))
$$;

-- Suitable: the same dance style, the child's age fits, still to come before
-- the offer runs out, a place free, and not a class they are already in.
create or replace function app.makeup_options(p_offer uuid)
  returns table (session_id uuid, class_name text, starts_at timestamptz, location text, spaces int)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare o makeup_offer; src record; dob date;
begin
  if not app.may_book_makeup(p_offer) then
    raise exception 'FORBIDDEN: not your offer' using errcode = 'insufficient_privilege';
  end if;
  select * into o from makeup_offer where id = p_offer;
  select c.dance_style_id into src from class_session cs join class c on c.id = cs.class_id where cs.id = o.from_session_id;
  select date_of_birth into dob from student where id = o.student_id;
  return query
  select cs.id, c.name, cs.starts_at, l.name, (c.capacity - app.session_taken(cs.id))::int
    from class_session cs join class c on c.id = cs.class_id and c.deleted_at is null
    left join location l on l.id = c.location_id
   where cs.studio_id = o.studio_id and cs.deleted_at is null and cs.status = 'scheduled'
     and cs.id <> o.from_session_id
     and cs.starts_at > now() and (cs.starts_at)::date <= o.expires_on
     and c.dance_style_id is not distinct from src.dance_style_id
     and (c.age_min is null or extract(year from age(cs.starts_at::date, dob)) >= c.age_min)
     and (c.age_max is null or extract(year from age(cs.starts_at::date, dob)) <= c.age_max)
     and app.session_taken(cs.id) < c.capacity
     and not exists (select 1 from enrolment e where e.class_id = c.id and e.student_id = o.student_id
                       and e.status = 'active' and e.deleted_at is null)
     and not exists (select 1 from drop_in_booking d where d.session_id = cs.id and d.student_id = o.student_id
                       and d.status in ('booked', 'held'))
   order by cs.starts_at
   limit 8;
end $$;
revoke all on function app.makeup_options(uuid) from public;
grant execute on function app.makeup_options(uuid) to authenticated;

create or replace function app.book_makeup(p_offer uuid, p_session uuid) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare o makeup_offer; bid uuid; lbl text; s student;
begin
  if not app.may_book_makeup(p_offer) then
    raise exception 'FORBIDDEN: not your offer' using errcode = 'insufficient_privilege';
  end if;
  select * into o from makeup_offer where id = p_offer for update;
  if o.status <> 'open' then raise exception 'INVALID: this make-up has already been used' using errcode = 'check_violation'; end if;
  if o.expires_on < current_date then raise exception 'INVALID: this make-up offer has run out' using errcode = 'check_violation'; end if;
  if not exists (select 1 from app.makeup_options(p_offer) x where x.session_id = p_session) then
    raise exception 'INVALID: that class is not open for a make-up — it may have filled' using errcode = 'check_violation';
  end if;
  insert into drop_in_booking (studio_id, session_id, student_id, price_minor, booked_by)
  values (o.studio_id, p_session, o.student_id, 0, auth.uid())
  returning id into bid;
  update makeup_offer set status = 'booked', booking_id = bid, booked_session_id = p_session, updated_at = now()
   where id = o.id;
  select * into s from student where id = o.student_id;
  lbl := app.session_label(p_session);
  perform app.notify_admins(o.studio_id, 'new_enrolment', 'Make-up booked: ' || s.first_name || ' ' || s.last_name,
    lbl || ', instead of ' || app.session_label(o.from_session_id) || '.', '/schedule');
  return bid;
end $$;
revoke all on function app.book_makeup(uuid, uuid) from public;
grant execute on function app.book_makeup(uuid, uuid) to authenticated;

create or replace function app.decline_makeup(p_offer uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.may_book_makeup(p_offer) then
    raise exception 'FORBIDDEN: not your offer' using errcode = 'insufficient_privilege';
  end if;
  update makeup_offer set status = 'declined', updated_at = now() where id = p_offer and status = 'open';
end $$;
revoke all on function app.decline_makeup(uuid) from public;
grant execute on function app.decline_makeup(uuid) to authenticated;

-- A make-up booking that is cancelled gives the offer back.
create or replace function app.on_makeup_booking_cancelled() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.status = 'cancelled' and old.status <> 'cancelled' then
    update makeup_offer set status = 'open', booking_id = null, booked_session_id = null, updated_at = now()
     where booking_id = new.id and status = 'booked';
  end if;
  return null;
end $$;
create trigger makeup_booking_cancelled after update of status on drop_in_booking
  for each row execute function app.on_makeup_booking_cancelled();

-- ── 8. Small things (UR-54) ────────────────────────────────────────────────
-- Why a register link shows nothing: it does not exist, it is someone else's
-- class, or it is a cover that opens on the day. Says no more than that.
create or replace function app.session_access(p_session uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select case
    when cs.id is null then 'missing'
    when app.is_admin(cs.studio_id) then 'ok'
    when not app.in_scope(cs.studio_id) then 'not_yours'
    when cs.class_id in (select app.teacher_class_ids()) then 'ok'
    when cs.teacher_id in (select app.my_staff_ids()) then 'cover_later'
    else 'not_yours' end
    from (select 1) one
    left join class_session cs on cs.id = p_session and cs.deleted_at is null
$$;
revoke all on function app.session_access(uuid) from public;
grant execute on function app.session_access(uuid) to authenticated;

-- "This term": from the start of the term the school is in now (or the most
-- recent one) to today.
create or replace function app.current_term_start(p_studio uuid) returns date
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select max(starts_on) from term where studio_id = p_studio and deleted_at is null and starts_on <= current_date
$$;
grant execute on function app.current_term_start(uuid) to authenticated;

-- ── 0049_progress_fixes.sql ───────────────────────────────────────────────
-- ============================================================================
-- 0049 · Progress fixes from the end-user panel (UR-25, UR-43, UR-44, UR-45,
--        UR-48, UR-54 in part, UR-55)
-- ----------------------------------------------------------------------------
--   UR-25  feedback keeps its parts (chips, note, own words) so a teacher can
--          reopen it; saving merges instead of replacing; an edit to shared
--          feedback is stamped edited_at for families to see.
--   UR-44  chip sets a teacher owns per class, an under-8 preset with simple
--          words and stickers, and the class's effective set in one call.
--   UR-48  a school setting: skill levels reach families at once, or with the
--          share step (the default).
--   UR-55  tracking depth per class (notes / notes + skills / full), defaulted
--          by age band; families can opt a child out of skill tracking.
--   UR-43  a dated history of every level, and "to work on" linked to a
--          library resource.
--   UR-45  support notes the office sets, and a support-needs summary for a
--          teacher's own students. Staff only.
--   UR-54  trial and drop-in children can receive class feedback; the
--          notification about feedback opens the child it was about.
-- ============================================================================

-- ── Tracking depth (UR-55) ─────────────────────────────────────────────────
alter table class add column tracking_depth text
  check (tracking_depth is null or tracking_depth in ('notes', 'notes_skills', 'full'));
alter table student add column skill_tracking_opt_out boolean not null default false;

create or replace function app.depth_rank(p_depth text) returns int
  language sql immutable as $$
  select case p_depth when 'notes' then 1 when 'notes_skills' then 2 when 'full' then 3 else 3 end
$$;

-- By age band unless the class says otherwise: up to 8 notes only, up to 12
-- notes and skills, older (or no upper age) everything.
create or replace function app.age_band_depth(p_age_max int) returns text
  language sql immutable as $$
  select case when p_age_max is null then 'full' when p_age_max <= 8 then 'notes'
              when p_age_max <= 12 then 'notes_skills' else 'full' end
$$;

create or replace function app.class_depth(p_class uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(c.tracking_depth, app.age_band_depth(c.age_max)) from class c where c.id = p_class
$$;

-- How deeply one child's progress in one style is tracked: the deepest of the
-- classes they take in it; in a style they no longer take, by their age.
create or replace function app.style_depth(p_student uuid, p_style uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(
    (select c2.d from (select app.class_depth(c.id) d from enrolment e join class c on c.id = e.class_id
                        where e.student_id = p_student and e.status = 'active' and e.deleted_at is null
                          and c.dance_style_id = p_style) c2
      order by app.depth_rank(c2.d) desc limit 1),
    (select case when a < 8 then 'notes' when a < 13 then 'notes_skills' else 'full' end
       from (select extract(year from age(current_date, s.date_of_birth))::int a from student s where s.id = p_student) x))
$$;

create or replace function app.set_class_depth(p_class uuid, p_depth text) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare c class;
begin
  select * into c from class where id = p_class and deleted_at is null;
  if c.id is null or not (app.is_admin(c.studio_id) or c.id in (select app.teacher_class_ids())) then
    raise exception 'FORBIDDEN: not your class' using errcode = 'insufficient_privilege';
  end if;
  if p_depth is not null and p_depth not in ('notes', 'notes_skills', 'full') then
    raise exception 'INVALID: tracking is notes, notes_skills or full' using errcode = 'check_violation';
  end if;
  update class set tracking_depth = p_depth, updated_at = now() where id = c.id;
  return app.class_depth(c.id);
end $$;

-- A family chooses whether their child's skill levels are recorded at all.
-- Notes and milestones carry on either way.
create or replace function app.set_skill_tracking(p_student uuid, p_tracked boolean) returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student;
begin
  select * into s from student where id = p_student and deleted_at is null;
  if s.id is null or not (app.is_admin(s.studio_id) or s.id in (select app.guardian_student_ids())) then
    raise exception 'FORBIDDEN: only the family or the office can change this' using errcode = 'insufficient_privilege';
  end if;
  update student set skill_tracking_opt_out = not p_tracked, updated_at = now() where id = s.id;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (s.studio_id, auth.uid(), 'update', 'student', s.id,
          case when p_tracked then 'skill tracking switched on' else 'skill tracking switched off by the family' end);
  return p_tracked;
end $$;

create or replace function app.skills_tracked(p_student uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce((select not s.skill_tracking_opt_out from student s where s.id = p_student), true)
$$;

-- ── Draft-then-publish skill levels (UR-48) ────────────────────────────────
alter table studio add column skill_publish text not null default 'with_share'
  check (skill_publish in ('immediate', 'with_share'));
-- Everything recorded before this setting existed has already been seen.
alter table skill_assessment add column published_at timestamptz default now();

create or replace function app.set_skill_publish(p_studio uuid, p_mode text) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_admin(p_studio) then
    raise exception 'FORBIDDEN: a school setting' using errcode = 'insufficient_privilege';
  end if;
  update studio set skill_publish = p_mode, updated_at = now() where id = p_studio;
  return p_mode;
end $$;

-- Families and students see a level once it is published; staff see drafts.
drop policy if exists assessment_student_read on skill_assessment;
create policy assessment_student_read on skill_assessment for select
  using (deleted_at is null and published_at is not null and student_id = app.student_self_id()
         and app.skills_tracked(student_id));
drop policy if exists assessment_guardian_read on skill_assessment;
create policy assessment_guardian_read on skill_assessment for select
  using (deleted_at is null and published_at is not null and student_id in (select app.guardian_student_ids())
         and app.skills_tracked(student_id));

create or replace function app.is_student_staff(p_student uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (select 1 from student s where s.id = p_student and (app.is_admin(s.studio_id)
    or (app.has_role(s.studio_id, 'teacher') and s.id in (select app.teacher_student_ids()))))
$$;

-- Record a level. Teachers record in the styles they teach; nothing is
-- recorded for a child whose family opted out, or in a notes-only class.
create or replace function app.record_skill(p_student uuid, p_skill uuid, p_level assessment_level,
                                            p_note text default null, p_feedback uuid default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; k record; aid uuid; staff uuid; mode text;
begin
  select * into s from student where id = p_student and deleted_at is null;
  if s.id is null or not (app.is_admin(s.studio_id)
       or (app.has_role(s.studio_id, 'teacher') and s.id in (select app.teacher_student_ids()))) then
    raise exception 'FORBIDDEN: you record skills for children you teach' using errcode = 'insufficient_privilege';
  end if;
  select fs.id, fs.name, f.dance_style_id into k from framework_skill fs join skill_framework f on f.id = fs.framework_id
   where fs.id = p_skill and fs.studio_id = s.studio_id and fs.deleted_at is null;
  if k.id is null then raise exception 'NOT_FOUND: that skill' using errcode = 'no_data_found'; end if;
  if s.skill_tracking_opt_out then
    raise exception 'INVALID: the family has chosen not to have skill levels recorded' using errcode = 'check_violation';
  end if;
  if not app.is_admin(s.studio_id) and k.dance_style_id not in
       (select c.dance_style_id from class c where c.id in (select app.teacher_class_ids()) and c.dance_style_id is not null) then
    raise exception 'FORBIDDEN: you record skills in the styles you teach' using errcode = 'insufficient_privilege';
  end if;
  if app.depth_rank(app.style_depth(s.id, k.dance_style_id)) < 2 then
    raise exception 'INVALID: this class keeps notes only, not skill levels' using errcode = 'check_violation';
  end if;
  select id into staff from staff_member where user_id = auth.uid() and studio_id = s.studio_id and deleted_at is null limit 1;
  if exists (select 1 from skill_assessment a where a.student_id = s.id and a.skill_id = k.id and a.deleted_at is null
              and a.assessed_on = current_date and a.level = p_level) then
    return null;
  end if;
  select skill_publish into mode from studio where id = s.studio_id;
  insert into skill_assessment (studio_id, student_id, feedback_id, dance_style_id, skill, skill_id, level, assessed_by,
                                assessed_on, note, published_at)
  values (s.studio_id, s.id, p_feedback, k.dance_style_id, k.name, k.id, p_level, staff, current_date,
          nullif(btrim(p_note), ''), case when mode = 'immediate' then now() end)
  returning id into aid;
  return aid;
end $$;

-- Share a child's unshared skill changes with their family.
create or replace function app.share_skills(p_student uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare n int;
begin
  if not app.is_student_staff(p_student) then
    raise exception 'FORBIDDEN: not your student' using errcode = 'insufficient_privilege';
  end if;
  update skill_assessment set published_at = now(), updated_at = now()
   where student_id = p_student and published_at is null and deleted_at is null;
  get diagnostics n = row_count;
  return n;
end $$;

-- A child's current level in each skill of the styles they dance. Teachers
-- see the styles they teach the child (D11); families see published levels
-- only, and only where the class tracks skills; nothing if they opted out.
create or replace function app.student_skills(p_student uuid)
  returns table (framework_id uuid, framework text, skill_id uuid, skill text, ord smallint,
                 level assessment_level, assessed_on date, previous assessment_level)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare st student; adm boolean; staff boolean;
begin
  if not app.can_see_student(p_student) then return; end if;
  select * into st from student s where s.id = p_student;
  if st.skill_tracking_opt_out then return; end if;
  adm := app.is_admin(st.studio_id);
  staff := app.is_student_staff(p_student);
  return query
  with mine as (select distinct c.dance_style_id from enrolment e join class c on c.id = e.class_id
                 where e.student_id = p_student and e.status = 'active' and e.deleted_at is null
                   and app.depth_rank(app.class_depth(c.id)) >= 2
                   and (adm or not staff or c.id in (select app.teacher_class_ids()))),
       asm as (select a.skill_id sid, a.level lv, a.assessed_on dt, a.created_at ca from skill_assessment a
                where a.student_id = p_student and a.deleted_at is null and (staff or a.published_at is not null))
  select f.id, f.name, fs.id, fs.name, fs.position, l.lv, l.dt,
         (select b.lv from asm b where b.sid = fs.id order by b.dt desc, b.ca desc offset 1 limit 1)
    from skill_framework f join framework_skill fs on fs.framework_id = f.id and fs.deleted_at is null
    left join lateral (select a.lv, a.dt from asm a where a.sid = fs.id order by a.dt desc, a.ca desc limit 1) l on true
   where f.deleted_at is null and f.dance_style_id in (select m.dance_style_id from mine m)
   order by f.name, fs.position;
end $$;

-- Every level ever recorded, dated (UR-43), with the style, whether the child
-- still dances it (D6: orphaned skills) and how deeply that style is tracked.
create or replace function app.skill_history(p_student uuid)
  returns table (skill_id uuid, skill text, style_id uuid, style text, level assessment_level, assessed_on date,
                 current_style boolean, depth text, published boolean)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare st student; staff boolean;
begin
  if not app.can_see_student(p_student) then return; end if;
  select * into st from student s where s.id = p_student;
  if st.skill_tracking_opt_out then return; end if;
  staff := app.is_student_staff(p_student);
  return query
  select a.skill_id, coalesce(fs.name, a.skill), a.dance_style_id, ds.name, a.level, a.assessed_on,
         exists (select 1 from enrolment e join class c on c.id = e.class_id where e.student_id = p_student
                   and e.status = 'active' and e.deleted_at is null and c.dance_style_id = a.dance_style_id),
         app.style_depth(p_student, a.dance_style_id), a.published_at is not null
    from skill_assessment a
    left join framework_skill fs on fs.id = a.skill_id
    left join dance_style ds on ds.id = a.dance_style_id
   where a.student_id = p_student and a.deleted_at is null and (staff or a.published_at is not null)
     and (staff or app.depth_rank(app.style_depth(p_student, a.dance_style_id)) >= 2)
   order by a.assessed_on, a.created_at;
end $$;

-- ── Feedback that keeps its parts (UR-25) ──────────────────────────────────
alter table feedback_note
  add column going_well_chips text[],
  add column work_on_chips    text[],
  add column note             text,     -- the teacher's own words under "going well"
  add column work_on_note     text,     -- and under "to work on"
  add column edited_at        timestamptz,
  add column work_on_resource_id uuid references resource(id) on delete set null;

-- Split text written before the parts were kept: "Chip, Chip. Own words"
-- becomes chips and words when every leading phrase is one of the school's.
create or replace function app.split_feedback(p_studio uuid, p_text text, out chips text[], out rest text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare pos int; head text; pieces text[];
begin
  chips := '{}'; rest := null;
  if p_text is null or btrim(p_text) = '' then return; end if;
  pos := strpos(p_text, '. ');
  head := case when pos > 0 then left(p_text, pos - 1) else p_text end;
  pieces := string_to_array(head, ', ');
  if pieces <@ array(select fc.label from feedback_chip fc where fc.studio_id = p_studio) then
    chips := pieces;
    rest := case when pos > 0 then nullif(btrim(substr(p_text, pos + 2)), '') end;
  else
    rest := p_text;
  end if;
end $$;

create or replace function app.compose_feedback(p_chips text[], p_words text) returns text
  language sql immutable as $$
  select nullif(concat_ws('. ', nullif(array_to_string(coalesce(p_chips, '{}'), ', '), ''), nullif(btrim(p_words), '')), '')
$$;

-- Keeps the parts and the text in step whoever writes the row, and marks an
-- edit to something a family has already seen.
create or replace function app.feedback_note_parts() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p record;
begin
  if tg_op = 'INSERT' then
    if new.going_well_chips is null and new.note is null then
      select * into p from app.split_feedback(new.studio_id, new.going_well);
      new.going_well_chips := p.chips; new.note := p.rest;
    end if;
    if new.work_on_chips is null and new.work_on_note is null then
      select * into p from app.split_feedback(new.studio_id, new.work_on);
      new.work_on_chips := p.chips; new.work_on_note := p.rest;
    end if;
    return new;
  end if;
  -- A writer that changed the text and not the parts (an older screen, or
  -- erasure under the retention policy): the parts follow the text.
  if new.going_well is distinct from old.going_well and new.going_well_chips is not distinct from old.going_well_chips
     and new.note is not distinct from old.note then
    select * into p from app.split_feedback(new.studio_id, new.going_well);
    new.going_well_chips := case when new.going_well is null then null else p.chips end;
    new.note := p.rest;
  end if;
  if new.work_on is distinct from old.work_on and new.work_on_chips is not distinct from old.work_on_chips
     and new.work_on_note is not distinct from old.work_on_note then
    select * into p from app.split_feedback(new.studio_id, new.work_on);
    new.work_on_chips := case when new.work_on is null then null else p.chips end;
    new.work_on_note := p.rest;
  end if;
  if old.shared_at is not null and (new.going_well is distinct from old.going_well or new.work_on is distinct from old.work_on
       or new.work_on_resource_id is distinct from old.work_on_resource_id) then
    new.edited_at := now();
  end if;
  return new;
end $$;
create trigger feedback_note_parts before insert or update on feedback_note
  for each row execute function app.feedback_note_parts();

update feedback_note f set going_well_chips = (app.split_feedback(f.studio_id, f.going_well)).chips,
                           note = (app.split_feedback(f.studio_id, f.going_well)).rest,
                           work_on_chips = (app.split_feedback(f.studio_id, f.work_on)).chips,
                           work_on_note = (app.split_feedback(f.studio_id, f.work_on)).rest
 where going_well_chips is null;

-- Who may receive feedback for a session: the enrolled, and anyone trialling
-- or dropping in to it (D12).
create or replace function app.session_has_student(p_session uuid, p_student uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (select 1 from class_session cs join enrolment e on e.class_id = cs.class_id and e.deleted_at is null
                  where cs.id = p_session and e.student_id = p_student)
      or exists (select 1 from trial t where t.session_id = p_session and t.student_id = p_student and t.deleted_at is null
                    and t.status in ('booked', 'attended', 'converted'))
      or exists (select 1 from drop_in_booking d where d.session_id = p_session and d.student_id = p_student and d.status = 'booked')
$$;

-- Save a class's feedback. p_items: [{student_id, going_well:[..], work_on:[..],
-- note?, work_on_note?, private_note?, work_on_resource_id?, skills?:[{skill_id, level}],
-- replace?}]. Without "replace" a save MERGES into what is there: chips are
-- added, never dropped, and new words join the old ones. With "replace" (the
-- screen loaded the saved parts and the teacher edited them) the item is the
-- whole new state. Keys that are absent leave their column alone.
create or replace function app.save_class_feedback(p_session uuid, p_items jsonb, p_share boolean default false)
  returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; it jsonb; sk jsonb; f feedback_note; fid uuid; staff uuid; n int := 0; sid uuid;
        in_gw text[]; in_wo text[]; in_note text; in_wnote text; repl boolean;
        gw text[]; wo text[]; nt text; wn text; pn text; res uuid; style uuid;
begin
  select x.id, x.class_id, c.studio_id, c.name, c.dance_style_id into cs
    from class_session x join class c on c.id = x.class_id where x.id = p_session;
  if cs.id is null or not (app.is_admin(cs.studio_id) or cs.class_id in (select app.teacher_class_ids())) then
    raise exception 'FORBIDDEN: not your class' using errcode = 'insufficient_privilege';
  end if;
  select id into staff from staff_member where user_id = auth.uid() and studio_id = cs.studio_id and deleted_at is null limit 1;
  for it in select * from jsonb_array_elements(p_items) loop
    sid := (it ->> 'student_id')::uuid;
    if not app.session_has_student(cs.id, sid) then
      raise exception 'INVALID: a child in the list is not in this class' using errcode = 'check_violation';
    end if;
    in_gw := array(select jsonb_array_elements_text(coalesce(it -> 'going_well', '[]')));
    in_wo := array(select jsonb_array_elements_text(coalesce(it -> 'work_on', '[]')));
    in_note := nullif(btrim(it ->> 'note'), '');
    in_wnote := nullif(btrim(it ->> 'work_on_note'), '');
    repl := coalesce((it ->> 'replace')::boolean, false);
    select * into f from feedback_note where session_id = cs.id and student_id = sid and deleted_at is null;

    if f.id is null or repl then
      gw := in_gw; wo := in_wo; nt := in_note; wn := in_wnote;
    else
      gw := coalesce(f.going_well_chips, '{}') || array(select x from unnest(in_gw) x where not x = any(coalesce(f.going_well_chips, '{}')));
      wo := coalesce(f.work_on_chips, '{}') || array(select x from unnest(in_wo) x where not x = any(coalesce(f.work_on_chips, '{}')));
      nt := case when in_note is null or in_note = f.note then f.note when f.note is null then in_note
                 when position(f.note in in_note) = 1 then in_note else f.note || ' ' || in_note end;
      wn := case when in_wnote is null or in_wnote = f.work_on_note then f.work_on_note when f.work_on_note is null then in_wnote
                 when position(f.work_on_note in in_wnote) = 1 then in_wnote else f.work_on_note || ' ' || in_wnote end;
    end if;
    pn := case when it ? 'private_note' then nullif(btrim(it ->> 'private_note'), '') else f.private_note end;
    res := case when it ? 'work_on_resource_id' then nullif(it ->> 'work_on_resource_id', '')::uuid else f.work_on_resource_id end;

    if f.id is null and coalesce(array_length(gw, 1), 0) = 0 and coalesce(array_length(wo, 1), 0) = 0 and nt is null and wn is null
       and coalesce(jsonb_array_length(it -> 'skills'), 0) = 0 then
      continue;
    end if;

    if f.id is null then
      insert into feedback_note (studio_id, student_id, class_id, session_id, author_id, headline, going_well, work_on,
                                 going_well_chips, work_on_chips, note, work_on_note, private_note, work_on_resource_id, shared_at)
      values (cs.studio_id, sid, cs.class_id, cs.id, staff, cs.name, app.compose_feedback(gw, nt), app.compose_feedback(wo, wn),
              gw, wo, nt, wn, pn, res, case when p_share then now() end)
      returning id into fid;
    else
      fid := f.id;
      update feedback_note set going_well = app.compose_feedback(gw, nt), work_on = app.compose_feedback(wo, wn),
             going_well_chips = gw, work_on_chips = wo, note = nt, work_on_note = wn, private_note = pn,
             work_on_resource_id = res,
             shared_at = case when p_share then coalesce(shared_at, now()) else shared_at end, updated_at = now()
       where id = fid;
    end if;
    for sk in select * from jsonb_array_elements(coalesce(it -> 'skills', '[]')) loop
      -- A notes-only class (UR-55), or a family that opted out, records no levels.
      select f2.dance_style_id into style from framework_skill fs2 join skill_framework f2 on f2.id = fs2.framework_id
       where fs2.id = (sk ->> 'skill_id')::uuid;
      if app.skills_tracked(sid) and app.depth_rank(app.style_depth(sid, style)) >= 2 then
        perform app.record_skill(sid, (sk ->> 'skill_id')::uuid, (sk ->> 'level')::assessment_level, null, fid);
      end if;
    end loop;
    if p_share then
      update skill_assessment set published_at = now() where feedback_id = fid and published_at is null;
    end if;
    n := n + 1;
  end loop;
  return n;
end $$;

-- Sharing a session's feedback also shares the skill levels recorded with it.
create or replace function app.share_session_feedback(p_session uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; n int;
begin
  select x.id, x.class_id, c.studio_id into cs from class_session x join class c on c.id = x.class_id where x.id = p_session;
  if cs.id is null or not (app.is_admin(cs.studio_id) or cs.class_id in (select app.teacher_class_ids())) then
    raise exception 'FORBIDDEN: not your class' using errcode = 'insufficient_privilege';
  end if;
  update feedback_note set shared_at = now() where session_id = p_session and shared_at is null and deleted_at is null;
  get diagnostics n = row_count;
  update skill_assessment set published_at = now()
   where published_at is null and deleted_at is null
     and feedback_id in (select id from feedback_note where session_id = p_session and deleted_at is null);
  return n;
end $$;

-- The notice about feedback opens the child it is about (parents D14).
create or replace function app.on_feedback_shared() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student;
begin
  if new.shared_at is not null and (tg_op = 'INSERT' or old.shared_at is null) then
    select * into s from student where id = new.student_id;
    if new.share_with_guardian then
      perform app.notify_family(s.family_id, 'feedback_published', 'Feedback for ' || s.first_name,
                                coalesce(left(new.going_well, 120), 'From ' || coalesce(new.headline, 'class')),
                                '/family/feedback?child=' || s.id);
    end if;
    if new.share_with_student and s.user_id is not null and s.login_enabled then
      perform app.notify_user(s.studio_id, s.user_id, 'feedback_published', 'New feedback from your teacher',
                              coalesce(left(new.going_well, 120), ''), '/learn/feedback');
    end if;
  end if;
  return null;
end $$;

-- ── Chip sets (UR-44) ──────────────────────────────────────────────────────
alter table feedback_chip
  add column class_id   uuid references class(id) on delete cascade,
  add column band       text not null default 'standard' check (band in ('standard', 'under_8')),
  add column sticker    text check (sticker is null or length(sticker) <= 8),
  add column created_by uuid references user_account(id) on delete set null;
create index feedback_chip_class on feedback_chip (class_id) where deleted_at is null;

-- A teacher keeps their own set for a class they teach.
drop policy if exists chip_teacher on feedback_chip;
create policy chip_teacher on feedback_chip for all
  using (deleted_at is null and class_id in (select app.teacher_class_ids()))
  with check (class_id in (select app.teacher_class_ids()));

-- Simple words, with a sticker each, for the youngest classes.
create or replace function app.ensure_young_chips(p_studio uuid) returns void
  language sql security definer set search_path = public, app, pg_temp as $$
  insert into feedback_chip (studio_id, kind, label, position, band, sticker)
  select p_studio, k, l, n, 'under_8', st from (values
    ('going_well', 'Listened beautifully', 1, '👂'), ('going_well', 'Tried something new', 2, '🌱'),
    ('going_well', 'Lovely pointed toes', 3, '🩰'), ('going_well', 'Kind to friends', 4, '💛'),
    ('going_well', 'Danced to the music', 5, '🎵'), ('going_well', 'Kept trying', 6, '⭐'),
    ('work_on', 'Good listening', 1, '👂'), ('work_on', 'Pointy toes', 2, '🦶'),
    ('work_on', 'Moving to the beat', 3, '🥁'), ('work_on', 'Taking turns', 4, '🤝'),
    ('work_on', 'Show a grown-up at home', 5, '🏠'), ('work_on', 'Being brave', 6, '🦁')) v(k, l, n, st)
  where not exists (select 1 from feedback_chip c where c.studio_id = p_studio and c.band = 'under_8' and c.class_id is null);
$$;
select app.ensure_young_chips(id) from studio;
create or replace function app.on_studio_young_chips() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin perform app.ensure_young_chips(new.id); return null; end $$;
create trigger studio_young_chips after insert on studio for each row execute function app.on_studio_young_chips();

create or replace function app.class_band(p_class uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select case when c.age_max is not null and c.age_max <= 8 then 'under_8' else 'standard' end from class c where c.id = p_class
$$;

-- The phrases for one class: its own set if the teacher made one, otherwise
-- the school's set for the class's age band.
create or replace function app.class_chips(p_class uuid)
  returns table (id uuid, kind text, label text, sticker text, chip_position smallint, own boolean)
  language sql stable security invoker set search_path = public, app, pg_temp as $$
  select fc.id, fc.kind, fc.label, fc.sticker, fc.position, true from feedback_chip fc
   where fc.class_id = p_class and fc.deleted_at is null
  union all
  select fc.id, fc.kind, fc.label, fc.sticker, fc.position, false from feedback_chip fc
   where fc.class_id is null and fc.deleted_at is null and fc.band = app.class_band(p_class)
     and fc.studio_id = (select c.studio_id from class c where c.id = p_class)
     and not exists (select 1 from feedback_chip o where o.class_id = p_class and o.deleted_at is null)
  order by 2, 5, 3
$$;

create or replace function app.check_class_teacher(p_class uuid) returns class
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare c class;
begin
  select * into c from class where id = p_class and deleted_at is null;
  if c.id is null or not (app.is_admin(c.studio_id) or c.id in (select app.teacher_class_ids())) then
    raise exception 'FORBIDDEN: not your class' using errcode = 'insufficient_privilege';
  end if;
  return c;
end $$;

-- Start a class's own set from what it uses now (does nothing if it has one).
create or replace function app.customise_class_chips(p_class uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare c class; n int := 0;
begin
  c := app.check_class_teacher(p_class);
  if exists (select 1 from feedback_chip where class_id = c.id and deleted_at is null) then return 0; end if;
  insert into feedback_chip (studio_id, class_id, kind, label, position, band, sticker, created_by)
  select c.studio_id, c.id, fc.kind, fc.label, fc.position, fc.band, fc.sticker, auth.uid() from feedback_chip fc
   where fc.studio_id = c.studio_id and fc.class_id is null and fc.deleted_at is null and fc.band = app.class_band(c.id);
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function app.add_class_chip(p_class uuid, p_kind text, p_label text, p_sticker text default null) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare c class; cid uuid;
begin
  c := app.check_class_teacher(p_class);
  if p_kind not in ('going_well', 'work_on') or length(btrim(coalesce(p_label, ''))) not between 2 and 40 then
    raise exception 'INVALID: a phrase is 2 to 40 characters' using errcode = 'check_violation';
  end if;
  perform app.customise_class_chips(c.id);
  select id into cid from feedback_chip where class_id = c.id and kind = p_kind and lower(label) = lower(btrim(p_label)) and deleted_at is null;
  if cid is not null then return cid; end if;
  insert into feedback_chip (studio_id, class_id, kind, label, position, band, sticker, created_by)
  values (c.studio_id, c.id, p_kind, btrim(p_label),
          coalesce((select max(position) + 1 from feedback_chip where class_id = c.id and kind = p_kind and deleted_at is null), 1),
          app.class_band(c.id), nullif(btrim(p_sticker), ''), auth.uid())
  returning id into cid;
  return cid;
end $$;

create or replace function app.remove_class_chip(p_class uuid, p_kind text, p_label text) returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare c class;
begin
  c := app.check_class_teacher(p_class);
  perform app.customise_class_chips(c.id);
  update feedback_chip set deleted_at = now()
   where class_id = c.id and kind = p_kind and label = p_label and deleted_at is null;
  return found;
end $$;

-- Back to the school's phrases.
create or replace function app.reset_class_chips(p_class uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare c class; n int;
begin
  c := app.check_class_teacher(p_class);
  update feedback_chip set deleted_at = now() where class_id = c.id and deleted_at is null;
  get diagnostics n = row_count;
  return n;
end $$;

-- ── Support needs (UR-45) ──────────────────────────────────────────────────
-- Set by the office, read by the child's teachers. Never shown to a family
-- or the child: it is a note for the people teaching them.
create table student_support_note (
  student_id uuid primary key references student(id) on delete cascade,
  studio_id  uuid not null references studio(id) on delete cascade,
  note       text not null check (length(btrim(note)) between 1 and 500),
  updated_by uuid references user_account(id) on delete set null,
  updated_at timestamptz not null default now()
);
alter table student_support_note enable row level security; alter table student_support_note force row level security;
create policy support_admin on student_support_note for all
  using (app.is_admin(studio_id)) with check (app.is_admin(studio_id));
create policy support_teacher_read on student_support_note for select
  using (app.has_role(studio_id, 'teacher') and student_id in (select app.teacher_student_ids()));
grant select on student_support_note to authenticated;
grant all on student_support_note to service_role;

create or replace function app.set_support_note(p_student uuid, p_note text) returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student;
begin
  select * into s from student where id = p_student and deleted_at is null;
  if s.id is null or not app.is_admin(s.studio_id) then
    raise exception 'FORBIDDEN: support notes are set by the office' using errcode = 'insufficient_privilege';
  end if;
  if nullif(btrim(p_note), '') is null then
    delete from student_support_note where student_id = s.id;
  else
    insert into student_support_note (student_id, studio_id, note, updated_by) values (s.id, s.studio_id, btrim(p_note), auth.uid())
    on conflict (student_id) do update set note = excluded.note, updated_by = excluded.updated_by, updated_at = now();
  end if;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (s.studio_id, auth.uid(), 'update', 'student_support_note', s.id, 'support note updated');
  return true;
end $$;

-- For each of the caller's own students (every student, for the office): the
-- run of absences up to the latest register in the caller's classes, skills
-- assessed "not started", and the office's support note.
create or replace function app.support_needs()
  returns table (student_id uuid, absence_streak int, last_here date, not_yet int, support_note text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with mine as (
    select s.id, s.studio_id, app.is_admin(s.studio_id) adm from student s
     where s.deleted_at is null and app.in_scope(s.studio_id)
       and (app.is_admin(s.studio_id) or (app.has_role(s.studio_id, 'teacher') and s.id in (select app.teacher_student_ids())))
  )
  select m.id,
         (select count(*)::int from (
            select a.status, count(*) filter (where a.status in ('present', 'late'))
                     over (order by cs.starts_at desc rows unbounded preceding) seen
              from attendance_record a join class_session cs on cs.id = a.session_id
             where a.student_id = m.id and a.deleted_at is null and cs.starts_at <= now()
               and (m.adm or cs.class_id in (select app.teacher_class_ids()))) x
           where x.seen = 0 and x.status in ('absent', 'excused')),
         (select max(cs.starts_at)::date from attendance_record a join class_session cs on cs.id = a.session_id
           where a.student_id = m.id and a.deleted_at is null and a.status in ('present', 'late')),
         (select count(*)::int from (
            select distinct on (a.skill_id) a.level from skill_assessment a
             where a.student_id = m.id and a.deleted_at is null and a.skill_id is not null
             order by a.skill_id, a.assessed_on desc, a.created_at desc) l where l.level = 'not_started'),
         (select n.note from student_support_note n where n.student_id = m.id)
    from mine m
$$;

-- ── Grants ─────────────────────────────────────────────────────────────────
revoke all on function app.split_feedback(uuid, text), app.session_has_student(uuid, uuid), app.check_class_teacher(uuid)
  from public;
grant execute on function app.depth_rank(text), app.age_band_depth(int), app.class_depth(uuid), app.style_depth(uuid, uuid),
  app.set_class_depth(uuid, text), app.set_skill_tracking(uuid, boolean), app.skills_tracked(uuid),
  app.set_skill_publish(uuid, text), app.is_student_staff(uuid), app.share_skills(uuid), app.skill_history(uuid),
  app.compose_feedback(text[], text), app.class_band(uuid), app.class_chips(uuid), app.customise_class_chips(uuid),
  app.add_class_chip(uuid, text, text, text), app.remove_class_chip(uuid, text, text), app.reset_class_chips(uuid),
  app.set_support_note(uuid, text), app.support_needs() to authenticated;
grant execute on function app.split_feedback(uuid, text), app.session_has_student(uuid, uuid), app.check_class_teacher(uuid)
  to authenticated;

-- ── 0050_public_fixes.sql ─────────────────────────────────────────────────
-- ============================================================================
-- 0050 · Public page, one diary, events, owner reports, migration toolkit
--        (UR-20, UR-42, UR-26, UR-50, UR-33, UR-34, UR-51, UR-32)
-- ----------------------------------------------------------------------------
-- Public page (/join)
--   · Each class can say what level it is in plain words and what to wear or
--     bring; with its description, ages and ongoing price these reach the
--     public page through app.public_class_info().
--   · The school's arrival advice and cancellation policy, and how to reach
--     it, come from app.public_school_info() (sensible defaults until a
--     school writes its own).
--   · A trial booking may carry the child's allergies or medical needs, a
--     second emergency contact and the family's photo choice. They are
--     written to the child's medical record, emergency contacts and
--     consent_record ('photography'), so the teacher's register brief shows
--     them for the trial exactly as for any other child.
--
-- One diary
--   · app.diary_items(user, from, to): every class, drop-in, rehearsal,
--     performance, competition, private lesson and exam a person's children
--     (or the student themselves) are down for, labelled by type. The
--     family schedule, the student timetable and the calendar feed all read
--     it, so the three cannot disagree.
--
-- Events
--   · app.event_places(event): places taken and left, counted past RLS, so a
--     parent sees the true number rather than only their own child.
--   · app.my_event_status(): each of my children's status on each event.
--   · Notices can name an event (communication.event_id).
--   · A simple helper rota: slots with a role, time and number needed;
--     guardians sign up and withdraw themselves; the office sees who.
--
-- Migration toolkit
--   · app.import_classes(rows, commit): a timetable CSV, all-or-nothing,
--     re-runnable without duplicates.
--   · app.import_opening_balances(rows, as_at, commit): per family, a clearly
--     labelled "Opening balance" invoice (money owed) or credit (money held),
--     once per family per import, so a later billing run does not bill the
--     same history again.
-- ============================================================================

-- ── Public page ────────────────────────────────────────────────────────────
alter table class add column level_note text check (level_note is null or length(level_note) <= 200);
alter table class add column what_to_bring text check (what_to_bring is null or length(what_to_bring) <= 400);
alter table studio add column public_arrival_note text check (public_arrival_note is null or length(public_arrival_note) <= 400);
alter table studio add column public_cancellation_note text check (public_cancellation_note is null or length(public_cancellation_note) <= 600);

-- What a prospect needs to choose a class. Only public classes with a session
-- in the next three weeks, one row per class name.
create or replace function app.public_class_info(p_slug text)
  returns table (class_name text, style text, description text, level text, level_note text, what_to_bring text,
                 age_min smallint, age_max smallint, price_minor int, pricing text, trial_price_minor int,
                 prerequisites text, location text, address text, postcode text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select distinct on (c.name)
         c.name, ds.name, c.description, lv.name,
         coalesce(c.level_note, case when c.prerequisites is null and (lv.name is null or lv.name ~* 'beginner|open|pre|intro|baby|tots|1$')
                                     then 'No experience needed' end),
         c.what_to_bring, c.age_min, c.age_max, c.price_minor, c.pricing::text, c.trial_price_minor,
         c.prerequisites, l.name,
         nullif(concat_ws(', ', nullif(btrim(l.address_line1), ''), nullif(btrim(l.address_line2), ''), nullif(btrim(l.city), '')), ''),
         l.postcode
    from studio st
    join class c on c.studio_id = st.id and c.deleted_at is null and c.visibility = 'public'
    join class_session cs on cs.class_id = c.id and cs.deleted_at is null and cs.status = 'scheduled'
         and cs.starts_at between now() and now() + interval '21 days'
    left join dance_style ds on ds.id = c.dance_style_id
    left join level lv on lv.id = c.level_id
    left join location l on l.id = c.location_id
   where st.slug = lower(p_slug) and st.deleted_at is null and app.studio_writable(st.id)
   order by c.name, cs.starts_at;
$$;

create or replace function app.public_school_info(p_slug text)
  returns table (contact_email text, contact_phone text, arrival_note text, cancellation_note text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.contact_email, s.contact_phone,
         coalesce(s.public_arrival_note, 'Please arrive 10 minutes early. The teacher will meet you at the door and show you where to change.'),
         coalesce(s.public_cancellation_note, 'If you can’t come, please let the school know at least 24 hours before, so the place can go to someone else.')
    from studio s where s.slug = lower(p_slug) and s.deleted_at is null and app.studio_writable(s.id);
$$;
revoke all on function app.public_class_info(text), app.public_school_info(text) from public;
grant execute on function app.public_class_info(text), app.public_school_info(text) to authenticated, anon, service_role;

-- The 0040 booking, plus the child's safety details (UR-42).
-- Extra p_form keys, all optional: allergies, medical, emergency_name,
-- emergency_phone, emergency_relationship, photo_consent ('true' | 'false').
create or replace function app.public_book_trial(p_slug text, p_session uuid, p_form jsonb) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare st studio; cs record; enq uuid; tid uuid; dob date; kid uuid;
        v_all text := nullif(btrim(p_form ->> 'allergies'), ''); v_med text := nullif(btrim(p_form ->> 'medical'), '');
        v_en text := nullif(btrim(p_form ->> 'emergency_name'), ''); v_ep text := nullif(btrim(p_form ->> 'emergency_phone'), '');
        v_photo text := nullif(p_form ->> 'photo_consent', '');
begin
  select * into st from studio where slug = lower(p_slug) and deleted_at is null;
  if st.id is null or not app.studio_writable(st.id) then
    raise exception 'NOT_FOUND: that school' using errcode = 'no_data_found';
  end if;
  if coalesce(p_form ->> 'website', '') <> '' then return 'ok'; end if;   -- quietly drop bots
  if coalesce(btrim(p_form ->> 'contact_name'), '') = '' or coalesce(btrim(p_form ->> 'child_name'), '') = ''
     or coalesce(btrim(p_form ->> 'contact_phone'), '') = '' or coalesce(p_form ->> 'contact_email', '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'INVALID: please give your name, email, a phone number and your child''s name' using errcode = 'check_violation';
  end if;
  dob := (p_form ->> 'child_dob')::date;
  if dob is null or dob > current_date or dob < current_date - interval '100 years' then
    raise exception 'INVALID: please check your child''s date of birth' using errcode = 'check_violation';
  end if;
  if length(coalesce(v_all, '')) > 500 or length(coalesce(v_med, '')) > 1000 or length(coalesce(v_en, '')) > 120 or length(coalesce(v_ep, '')) > 40 then
    raise exception 'INVALID: please shorten the medical or emergency details' using errcode = 'check_violation';
  end if;
  if (v_en is null) <> (v_ep is null) then
    raise exception 'INVALID: please give both a name and a phone number for the emergency contact' using errcode = 'check_violation';
  end if;
  select s.id, s.class_id, c.trial_price_minor into cs
    from app.public_trial_sessions(p_slug) p join class_session s on s.id = p.session_id
    join class c on c.id = s.class_id where p.session_id = p_session;
  if cs.id is null then
    raise exception 'INVALID: that class is full or no longer open for trials — please pick another' using errcode = 'check_violation';
  end if;
  -- One booking per email per session, so a double-click is not two trials.
  if exists (select 1 from trial t join enquiry e on e.id = t.enquiry_id
              where t.session_id = cs.id and lower(e.contact_email) = lower(btrim(p_form ->> 'contact_email'))
                and lower(e.child_name) = lower(btrim(p_form ->> 'child_name')) and t.deleted_at is null) then
    return 'ok';
  end if;
  perform app.public_guard(st.id, 'trial', p_form);
  insert into enquiry (studio_id, stage, contact_name, contact_email, contact_phone, child_name, child_dob,
                       interest_class_id, source, marketing_consent)
  values (st.id, 'trial_booked', btrim(p_form ->> 'contact_name'), lower(btrim(p_form ->> 'contact_email')),
          btrim(p_form ->> 'contact_phone'), btrim(p_form ->> 'child_name'), dob, cs.class_id, 'website',
          coalesce(p_form ->> 'marketing', '') in ('true', 't', 'yes', 'on'))
  returning id into enq;
  insert into trial (studio_id, class_id, session_id, enquiry_id, status, price_minor)
  values (st.id, cs.class_id, cs.id, enq, 'booked', cs.trial_price_minor)
  returning id into tid;
  kid := app.ensure_trial_student(tid);

  -- The safety details go where the register brief already looks.
  if kid is not null then
    if v_all is not null or v_med is not null then
      insert into medical_record (studio_id, student_id, allergies, conditions)
      values (st.id, kid, v_all, v_med)
      on conflict (student_id) do update set allergies = coalesce(excluded.allergies, medical_record.allergies),
             conditions = coalesce(excluded.conditions, medical_record.conditions), updated_at = now();
    end if;
    if v_ep is not null then
      insert into emergency_contact (studio_id, student_id, full_name, relationship, phone, priority)
      values (st.id, kid, v_en, coalesce(nullif(btrim(p_form ->> 'emergency_relationship'), ''), 'Emergency contact'), v_ep, 2);
    end if;
    if v_photo in ('true', 'false') then
      insert into consent_record (studio_id, student_id, kind, granted, note)
      -- Consent is a history (0047): each choice is a new row; the latest wins.
      values (st.id, kid, 'photography', v_photo = 'true', 'Given on the trial booking form');
    end if;
  end if;
  return 'ok';
end $$;

-- ── One diary (UR-26) ──────────────────────────────────────────────────────
-- Not callable directly: it trusts p_user. app.my_diary and app.calendar_feed
-- are the two ways in.
create or replace function app.diary_items(p_user uuid, p_from timestamptz, p_to timestamptz)
  returns table (uid text, item_kind text, title text, starts_at timestamptz, ends_at timestamptz,
                 location text, status text, student_id uuid, child text, class_id uuid, ref_id uuid,
                 style text, colour text, teacher text, detail text, studio_id uuid)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with kids as (
    select s.id, s.first_name, s.studio_id from student s
     where s.deleted_at is null and (
           s.family_id in (select g.family_id from guardian g where g.user_id = p_user and g.deleted_at is null)
        or (s.user_id = p_user and s.login_enabled))
  ),
  shows as (   -- events each child has a confirmed place on
    select p.event_id, k.id as kid from event_participant p join kids k on k.id = p.student_id
     where p.status = 'confirmed' and p.deleted_at is null
  )
  -- Classes
  select cs.id::text, 'class', c.name, cs.starts_at, cs.ends_at,
         nullif(concat_ws(', ', coalesce(sr.name, r.name), l.name), ''),
         cs.status::text, k.id, k.first_name, c.id, cs.id, ds.name, ds.colour,
         coalesce(cover.display_name, tm.display_name), null::text, c.studio_id
    from kids k
    join enrolment e on e.student_id = k.id and e.status = 'active' and e.deleted_at is null
    join class c on c.id = e.class_id
    join class_session cs on cs.class_id = c.id and cs.deleted_at is null
    left join dance_style ds on ds.id = c.dance_style_id
    left join staff_member tm on tm.id = c.teacher_id
    left join staff_member cover on cover.id = cs.teacher_id
    left join room r on r.id = c.room_id
    left join room sr on sr.id = cs.room_id
    left join location l on l.id = c.location_id
   where cs.starts_at >= p_from and cs.starts_at < p_to
  union all
  -- Drop-ins
  select cs.id::text, 'class', c.name, cs.starts_at, cs.ends_at,
         nullif(concat_ws(', ', coalesce(sr.name, r.name), l.name), ''),
         cs.status::text, k.id, k.first_name, c.id, cs.id, ds.name, ds.colour,
         coalesce(cover.display_name, tm.display_name), 'Drop-in', c.studio_id
    from kids k
    join drop_in_booking d on d.student_id = k.id and d.status = 'booked'
    join class_session cs on cs.id = d.session_id and cs.deleted_at is null
    join class c on c.id = cs.class_id
    left join dance_style ds on ds.id = c.dance_style_id
    left join staff_member tm on tm.id = c.teacher_id
    left join staff_member cover on cover.id = cs.teacher_id
    left join room r on r.id = c.room_id
    left join room sr on sr.id = cs.room_id
    left join location l on l.id = c.location_id
   where cs.starts_at >= p_from and cs.starts_at < p_to
  union all
  -- Shows, competitions, workshops, exam days and private lessons with a
  -- confirmed place
  select ev.id::text, ev.kind::text, ev.title, ev.starts_at, ev.ends_at,
         coalesce(ev.venue, l.name), ev.status::text, k.id, k.first_name, null::uuid, ev.id, null, null,
         tm.display_name, null, ev.studio_id
    from shows sh join kids k on k.id = sh.kid
    join studio_event ev on ev.id = sh.event_id and ev.deleted_at is null and ev.parent_event_id is null
         and ev.status in ('published', 'cancelled')
    left join location l on l.id = ev.location_id
    left join staff_member tm on tm.id = ev.teacher_id
   where ev.starts_at >= p_from and ev.starts_at < p_to
  union all
  -- Rehearsals for those shows
  select r.id::text, 'rehearsal', r.title, r.starts_at, r.ends_at,
         coalesce(r.venue, sh_ev.venue), r.status::text, k.id, k.first_name, null::uuid, r.id, null, null,
         null, sh_ev.title, r.studio_id
    from shows sh join kids k on k.id = sh.kid
    join studio_event sh_ev on sh_ev.id = sh.event_id and sh_ev.deleted_at is null
    join studio_event r on r.parent_event_id = sh_ev.id and r.deleted_at is null and r.status in ('published', 'cancelled')
   where r.starts_at >= p_from and r.starts_at < p_to
  union all
  -- Exams entered (a day, not a time: shown from 09:00 in the school's zone)
  select 'exam-' || en.id::text, 'exam', x.title || ' — ' || en.grade,
         (x.exam_on + time '09:00') at time zone st.timezone, (x.exam_on + time '17:00') at time zone st.timezone,
         x.venue, case en.status when 'withdrawn' then 'cancelled' else 'scheduled' end,
         k.id, k.first_name, null::uuid, x.id, null, null, null,
         nullif(concat_ws(' · ', x.board, case when en.result is not null then initcap(replace(en.result, '_', ' ')) end), ''),
         x.studio_id
    from kids k
    join exam_entry en on en.student_id = k.id and en.status <> 'withdrawn'
    join exam_session x on x.id = en.session_id and x.deleted_at is null
    join studio st on st.id = x.studio_id
   where (x.exam_on + time '09:00') at time zone st.timezone >= p_from
     and (x.exam_on + time '09:00') at time zone st.timezone < p_to;
$$;
revoke all on function app.diary_items(uuid, timestamptz, timestamptz) from public, authenticated, anon;

create or replace function app.my_diary(p_from timestamptz, p_to timestamptz)
  returns table (uid text, item_kind text, title text, starts_at timestamptz, ends_at timestamptz,
                 location text, status text, student_id uuid, child text, class_id uuid, ref_id uuid,
                 style text, colour text, teacher text, detail text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select d.uid, d.item_kind, d.title, d.starts_at, d.ends_at, d.location, d.status, d.student_id, d.child,
         d.class_id, d.ref_id, d.style, d.colour, d.teacher, d.detail
    from app.diary_items(auth.uid(), p_from, p_to) d
   where auth.uid() is not null and app.studio_writable(d.studio_id) and app.in_scope(d.studio_id)
   order by d.starts_at, d.child;
$$;
revoke all on function app.my_diary(timestamptz, timestamptz) from public;
grant execute on function app.my_diary(timestamptz, timestamptz) to authenticated;

-- The calendar feed: staff unchanged; families and students read the diary.
create or replace function app.calendar_feed(p_token text)
  returns table (uid text, title text, starts_at timestamptz, ends_at timestamptz, location text, status text, description text, calendar_name text)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare t calendar_token; sname text;
begin
  select * into t from calendar_token where token = p_token and revoked_at is null;
  if t.token is null then raise exception 'NOT_FOUND: that calendar link has been replaced or turned off' using errcode = 'no_data_found'; end if;
  update calendar_token set last_used_at = now() where token = p_token;
  select name into sname from studio where id = t.studio_id;
  if t.role = 'staff' then
    return query
    select cs.id::text || '@sanaa', c.name, cs.starts_at, cs.ends_at, coalesce(r.name || ', ', '') || coalesce(l.name, ''),
           case when cs.status = 'cancelled' then 'CANCELLED' else 'CONFIRMED' end,
           case when cs.status = 'cancelled' then 'This class is cancelled.' else null end, sname
      from class_session cs join class c on c.id = cs.class_id
      join staff_member sm on sm.id = coalesce(cs.teacher_id, c.teacher_id)
      left join room r on r.id = coalesce(cs.room_id, c.room_id)
      left join location l on l.id = c.location_id
     where sm.user_id = t.user_id and c.studio_id = t.studio_id and cs.deleted_at is null
       and cs.starts_at between now() - interval '14 days' and now() + interval '120 days'
     order by cs.starts_at;
    return;
  end if;
  return query
  select d.uid || '@sanaa',
         case d.item_kind when 'class' then '' when 'rehearsal' then 'Rehearsal: ' when 'exam' then 'Exam: '
              when 'competition' then 'Competition: ' when 'show' then 'Show: ' when 'private_lesson' then ''
              else initcap(replace(d.item_kind, '_', ' ')) || ': ' end
           || d.title || coalesce(' — ' || string_agg(distinct d.child, ', '), ''),
         d.starts_at, d.ends_at, d.location,
         case when d.status = 'cancelled' then 'CANCELLED' else 'CONFIRMED' end,
         case when d.status = 'cancelled' then 'This is cancelled.' else max(d.detail) end, sname
    from app.diary_items(t.user_id, now() - interval '14 days', now() + interval '120 days') d
   where d.studio_id = t.studio_id
   group by d.uid, d.item_kind, d.title, d.starts_at, d.ends_at, d.location, d.status
   order by d.starts_at;
end $$;

-- ── Events (UR-50) ─────────────────────────────────────────────────────────
-- Places taken, counted past RLS: a parent otherwise counts only their own
-- children and never sees "full".
create or replace function app.event_places(p_event uuid) returns int
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select count(*)::int from event_participant p join studio_event e on e.id = p.event_id
   where p.event_id = p_event and p.status = 'confirmed' and p.deleted_at is null
     and e.studio_id in (select app.studio_ids());
$$;
revoke all on function app.event_places(uuid) from public;
grant execute on function app.event_places(uuid) to authenticated;

-- Notices about an event go to the families of everyone invited or going.
alter table communication add column event_id uuid references studio_event(id) on delete set null;
create index communication_event on communication (event_id) where event_id is not null;

create or replace function app.send_event_notice(p_event uuid, p_subject text, p_body text) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare ev studio_event; n int;
begin
  select * into ev from studio_event where id = p_event and deleted_at is null;
  if ev.id is null or not app.is_admin(ev.studio_id) then
    raise exception 'FORBIDDEN: only the office can send event notices' using errcode = 'insufficient_privilege';
  end if;
  if coalesce(btrim(p_body), '') = '' then raise exception 'INVALID: write the notice first' using errcode = 'check_violation'; end if;
  insert into communication (studio_id, kind, channel, family_id, subject, body, sent_by, event_id)
  select distinct ev.studio_id, 'direct'::comm_kind, 'in_app'::comm_channel, s.family_id,
         coalesce(nullif(btrim(p_subject), ''), ev.title), btrim(p_body), auth.uid(), ev.id
    from event_participant p join student s on s.id = p.student_id and s.deleted_at is null
   where p.event_id = ev.id and p.deleted_at is null and p.status in ('invited', 'confirmed', 'requested');
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function app.send_event_notice(uuid, text, text) from public;
grant execute on function app.send_event_notice(uuid, text, text) to authenticated;

-- A helper rota: front of house, backstage, costumes, chaperones…
create table event_helper_slot (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  event_id    uuid not null references studio_event(id) on delete cascade,
  role        text not null check (length(btrim(role)) between 2 and 80),
  starts_at   timestamptz,
  ends_at     timestamptz,
  needed      smallint not null default 1 check (needed between 1 and 50),
  note        text check (note is null or length(note) <= 300),
  created_at  timestamptz not null default now(),
  deleted_at  timestamptz
);
create table event_helper_signup (
  id          uuid primary key default gen_random_uuid(),
  slot_id     uuid not null references event_helper_slot(id) on delete cascade,
  user_id     uuid not null references user_account(id) on delete cascade,
  name        text not null,
  phone       text,
  created_at  timestamptz not null default now(),
  unique (slot_id, user_id)
);
alter table event_helper_slot enable row level security;   alter table event_helper_slot force row level security;
alter table event_helper_signup enable row level security; alter table event_helper_signup force row level security;
create policy helper_slot_read on event_helper_slot for select using (deleted_at is null and studio_id in (select app.studio_ids()));
create policy helper_slot_admin on event_helper_slot for all using (app.is_admin(studio_id)) with check (app.is_admin(studio_id));
create policy helper_signup_read on event_helper_signup for select using (
  user_id = auth.uid() or exists (select 1 from event_helper_slot sl where sl.id = slot_id and app.is_staff(sl.studio_id)));
create policy helper_signup_admin on event_helper_signup for delete using (
  exists (select 1 from event_helper_slot sl where sl.id = slot_id and app.is_admin(sl.studio_id)));
grant select, insert, update, delete on event_helper_slot to authenticated;
grant select, delete on event_helper_signup to authenticated;
grant all on event_helper_slot, event_helper_signup to service_role;

-- Slot fill counts for anyone in the school; names only for staff.
create or replace function app.helper_slots(p_event uuid)
  returns table (id uuid, role text, starts_at timestamptz, ends_at timestamptz, needed int, note text,
                 filled int, mine boolean, helpers text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select sl.id, sl.role, sl.starts_at, sl.ends_at, sl.needed::int, sl.note,
         (select count(*)::int from event_helper_signup u where u.slot_id = sl.id),
         exists (select 1 from event_helper_signup u where u.slot_id = sl.id and u.user_id = auth.uid()),
         case when app.is_staff(sl.studio_id) then
           (select string_agg(u.name || coalesce(' (' || u.phone || ')', ''), ', ' order by u.created_at)
              from event_helper_signup u where u.slot_id = sl.id) end
    from event_helper_slot sl
   where sl.event_id = p_event and sl.deleted_at is null and sl.studio_id in (select app.studio_ids())
   order by sl.starts_at nulls first, sl.role;
$$;

-- A parent signs up (or drops out). Full slots refuse; one sign-up per person.
create or replace function app.volunteer(p_slot uuid, p_on boolean) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sl event_helper_slot; g guardian; taken int;
begin
  select * into sl from event_helper_slot where id = p_slot and deleted_at is null for update;
  if sl.id is null then raise exception 'NOT_FOUND: that helper slot' using errcode = 'no_data_found'; end if;
  select * into g from guardian where user_id = auth.uid() and studio_id = sl.studio_id and deleted_at is null
   order by is_primary desc limit 1;
  if g.id is null and not app.is_staff(sl.studio_id) then
    raise exception 'FORBIDDEN: only families and staff of the school can help' using errcode = 'insufficient_privilege';
  end if;
  if not p_on then
    delete from event_helper_signup where slot_id = sl.id and user_id = auth.uid();
  else
    select count(*) into taken from event_helper_signup where slot_id = sl.id;
    if not exists (select 1 from event_helper_signup where slot_id = sl.id and user_id = auth.uid()) then
      if taken >= sl.needed then raise exception 'INVALID: that slot is already filled — thank you for offering' using errcode = 'check_violation'; end if;
      insert into event_helper_signup (slot_id, user_id, name, phone)
      values (sl.id, auth.uid(), coalesce(g.full_name, (select full_name from user_account where id = auth.uid()), 'Helper'), g.phone);
    end if;
  end if;
  return (select count(*)::int from event_helper_signup where slot_id = sl.id);
end $$;
revoke all on function app.helper_slots(uuid), app.volunteer(uuid, boolean) from public;
grant execute on function app.helper_slots(uuid), app.volunteer(uuid, boolean) to authenticated;

-- ── Migration toolkit (UR-32) ──────────────────────────────────────────────
-- Day names as schools type them: Monday, mon, Mon., 1 (Monday) … 0/7 Sunday.
create or replace function app.parse_weekday(p text) returns smallint
  language sql immutable as $$
  select case
    when btrim(coalesce(p, '')) ~ '^[0-7]$' then (btrim(p)::int % 7)::smallint
    else (array_position(array['su','mo','tu','we','th','fr','sa'], left(lower(btrim(coalesce(p, ''))), 2)) - 1)::smallint end;
$$;

-- A timetable, one row per class. Keys (all text):
--   name*, style*, level, day*, time*, duration (minutes, default 60), location,
--   room, teacher, capacity*, age_min, age_max, price (pounds), pricing
--   (term | monthly | one_off | drop_in), term (name; default the newest open term)
-- Styles and rooms that do not exist yet are created (and listed as warnings);
-- a teacher not on the staff list is left unassigned with a warning. A class
-- with the same name, term, day and time is already here and is skipped.
create or replace function app.import_classes(p_rows jsonb, p_commit boolean default false)
  returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  sid uuid; r jsonb; i int := 0; errs jsonb := '[]'::jsonb; warns jsonb := '[]'::jsonb;
  v_day smallint; v_time time; v_dur int; v_cap int; v_amin int; v_amax int; v_price numeric;
  v_term uuid; v_style uuid; v_level uuid; v_loc uuid; v_room uuid; v_teacher uuid; v_pricing text;
  cid uuid; n_new int := 0; n_skip int := 0; n_sessions int := 0; made int;
  new_styles text[] := '{}'; new_rooms text[] := '{}'; no_teacher text[] := '{}';
begin
  select id into sid from studio where deleted_at is null and app.is_admin(id) and app.in_scope(id) limit 1;
  perform app.require_admin(sid);
  if p_commit and not app.studio_writable(sid) then
    raise exception 'FORBIDDEN: this school is read-only' using errcode = 'insufficient_privilege';
  end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    raise exception 'INVALID: the file has no rows' using errcode = 'check_violation';
  end if;
  if jsonb_array_length(p_rows) > 500 then
    raise exception 'INVALID: import at most 500 classes at a time' using errcode = 'check_violation';
  end if;

  for pass in 1..2 loop
    exit when pass = 2 and (not p_commit or jsonb_array_length(errs) > 0);
    i := 0;
    for r in select * from jsonb_array_elements(p_rows) loop
      i := i + 1;
      if pass = 1 then
        if coalesce(btrim(r ->> 'name'), '') = '' then errs := errs || jsonb_build_object('row', i, 'message', 'No class name'); end if;
        if coalesce(btrim(r ->> 'style'), '') = '' then errs := errs || jsonb_build_object('row', i, 'message', 'No dance style'); end if;
      end if;
      v_day := app.parse_weekday(r ->> 'day');
      if v_day is null and pass = 1 then
        errs := errs || jsonb_build_object('row', i, 'message', 'Cannot read the day "' || coalesce(r ->> 'day', '') || '" — use Monday, Tuesday…'); end if;
      begin v_time := nullif(btrim(r ->> 'time'), '')::time;
      exception when others then v_time := null; end;
      if v_time is null and pass = 1 then
        errs := errs || jsonb_build_object('row', i, 'message', 'Cannot read the time "' || coalesce(r ->> 'time', '') || '" — use 17:30'); end if;
      begin
        v_dur := coalesce(nullif(btrim(r ->> 'duration'), '')::int, 60);
        v_cap := nullif(btrim(r ->> 'capacity'), '')::int;
        v_amin := nullif(btrim(r ->> 'age_min'), '')::int;
        v_amax := nullif(btrim(r ->> 'age_max'), '')::int;
        v_price := coalesce(nullif(regexp_replace(coalesce(r ->> 'price', ''), '[£,\s]', '', 'g'), '')::numeric, 0);
      exception when others then
        if pass = 1 then errs := errs || jsonb_build_object('row', i, 'message', 'Duration, places, ages and price must be numbers'); end if;
        continue;
      end;
      if pass = 1 then
        if v_dur not between 15 and 300 then errs := errs || jsonb_build_object('row', i, 'message', 'Duration must be 15 to 300 minutes'); end if;
        if v_cap is null or v_cap < 1 then errs := errs || jsonb_build_object('row', i, 'message', 'Places must be 1 or more'); end if;
        if v_amin is not null and v_amax is not null and v_amax < v_amin then errs := errs || jsonb_build_object('row', i, 'message', 'The oldest age is below the youngest'); end if;
        if v_price < 0 then errs := errs || jsonb_build_object('row', i, 'message', 'Price cannot be negative'); end if;
      end if;
      v_pricing := coalesce(nullif(lower(replace(btrim(r ->> 'pricing'), ' ', '_')), ''), 'term');
      if v_pricing in ('per_term', 'termly') then v_pricing := 'term'; elsif v_pricing in ('per_month', 'month') then v_pricing := 'monthly';
      elsif v_pricing in ('drop-in', 'per_class', 'payg') then v_pricing := 'drop_in'; elsif v_pricing in ('course', 'one-off') then v_pricing := 'one_off'; end if;
      if v_pricing not in ('term', 'monthly', 'one_off', 'drop_in') and pass = 1 then
        errs := errs || jsonb_build_object('row', i, 'message', 'Pricing "' || (r ->> 'pricing') || '" — use term, monthly, one-off or drop-in'); end if;

      v_term := null;
      if nullif(btrim(r ->> 'term'), '') is not null then
        select id into v_term from term where studio_id = sid and deleted_at is null and lower(name) = lower(btrim(r ->> 'term'))
         order by starts_on desc limit 1;
        if v_term is null and pass = 1 then errs := errs || jsonb_build_object('row', i, 'message', 'No term called "' || (r ->> 'term') || '"'); end if;
      else
        select id into v_term from term where studio_id = sid and deleted_at is null and status <> 'archived' order by starts_on desc limit 1;
        if v_term is null and pass = 1 then errs := errs || jsonb_build_object('row', i, 'message', 'Add a term first, so the classes have dates'); end if;
      end if;

      v_loc := null;
      if nullif(btrim(r ->> 'location'), '') is not null then
        select id into v_loc from location where studio_id = sid and deleted_at is null and lower(name) = lower(btrim(r ->> 'location')) limit 1;
        if v_loc is null and pass = 1 then errs := errs || jsonb_build_object('row', i, 'message', 'No location called "' || (r ->> 'location') || '" — add it in Studio first'); end if;
      else
        select id into v_loc from location where studio_id = sid and deleted_at is null order by created_at limit 1;
        if v_loc is null and pass = 1 then errs := errs || jsonb_build_object('row', i, 'message', 'Add a location first'); end if;
      end if;

      select id into v_style from dance_style where studio_id = sid and deleted_at is null and lower(name) = lower(btrim(r ->> 'style')) limit 1;
      if v_style is null and nullif(btrim(r ->> 'style'), '') is not null and not (initcap(btrim(r ->> 'style')) = any(new_styles)) then
        new_styles := new_styles || initcap(btrim(r ->> 'style'));
      end if;
      select id into v_level from level where studio_id = sid and deleted_at is null and lower(name) = lower(btrim(r ->> 'level')) limit 1;
      v_room := null;
      if nullif(btrim(r ->> 'room'), '') is not null and v_loc is not null then
        select id into v_room from room where location_id = v_loc and deleted_at is null and lower(name) = lower(btrim(r ->> 'room')) limit 1;
        if v_room is null and not (btrim(r ->> 'room') = any(new_rooms)) then new_rooms := new_rooms || btrim(r ->> 'room'); end if;
      end if;
      v_teacher := null;
      if nullif(btrim(r ->> 'teacher'), '') is not null then
        select id into v_teacher from staff_member where studio_id = sid and deleted_at is null and lower(display_name) = lower(btrim(r ->> 'teacher')) limit 1;
        if v_teacher is null and not (btrim(r ->> 'teacher') = any(no_teacher)) then no_teacher := no_teacher || btrim(r ->> 'teacher'); end if;
      end if;

      if pass = 2 then
        if exists (select 1 from class where studio_id = sid and deleted_at is null and term_id = v_term
                     and lower(name) = lower(btrim(r ->> 'name')) and day_of_week = v_day and start_time = v_time) then
          n_skip := n_skip + 1; continue;
        end if;
        if v_style is null then
          insert into dance_style (studio_id, name) values (sid, initcap(btrim(r ->> 'style'))) returning id into v_style;
        end if;
        if v_room is null and nullif(btrim(r ->> 'room'), '') is not null then
          insert into room (studio_id, location_id, name) values (sid, v_loc, btrim(r ->> 'room')) returning id into v_room;
        end if;
        insert into class (studio_id, term_id, dance_style_id, level_id, location_id, room_id, teacher_id, name,
                           day_of_week, start_time, duration_min, capacity, age_min, age_max, price_minor, pricing, created_by)
        values (sid, v_term, v_style, v_level, v_loc, v_room, v_teacher, btrim(r ->> 'name'), v_day, v_time, v_dur, v_cap,
                v_amin, v_amax, round(v_price * 100)::int, v_pricing::pricing_model, auth.uid())
        returning id into cid;
        made := app.generate_class_sessions(cid);
        n_new := n_new + 1; n_sessions := n_sessions + coalesce(made, 0);
      end if;
    end loop;
  end loop;

  if array_length(new_styles, 1) > 0 then warns := warns || jsonb_build_object('message', 'New dance styles will be added: ' || array_to_string(new_styles, ', ')); end if;
  if array_length(new_rooms, 1) > 0 then warns := warns || jsonb_build_object('message', 'New rooms will be added: ' || array_to_string(new_rooms, ', ')); end if;
  if array_length(no_teacher, 1) > 0 then warns := warns || jsonb_build_object('message', 'Not on your staff list, so left without a teacher: ' || array_to_string(no_teacher, ', ')); end if;

  if not p_commit or jsonb_array_length(errs) > 0 then
    if p_commit then
      raise exception 'INVALID: % row(s) need fixing before anything is imported', jsonb_array_length(errs) using errcode = 'check_violation';
    end if;
    return jsonb_build_object('ok', jsonb_array_length(errs) = 0, 'rows', i, 'errors', errs, 'warnings', warns);
  end if;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'import', 'class', null, format('Imported %s classes with %s sessions; %s already here', n_new, n_sessions, n_skip));
  return jsonb_build_object('ok', true, 'rows', i, 'classes', n_new, 'sessions', n_sessions, 'skipped', n_skip,
                            'errors', '[]'::jsonb, 'warnings', warns);
end $$;

-- Opening balances. One per family, ever: re-running a file skips families
-- that already have one.
create table opening_balance (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  family_id   uuid not null unique references family(id) on delete cascade,
  as_at       date not null,
  owed_minor  bigint not null default 0 check (owed_minor >= 0),
  credit_minor bigint not null default 0 check (credit_minor >= 0),
  invoice_id  uuid references invoice(id) on delete set null,
  payment_id  uuid references payment(id) on delete set null,
  term_id     uuid references term(id) on delete set null,
  imported_by uuid references user_account(id) on delete set null,
  created_at  timestamptz not null default now()
);
alter table opening_balance enable row level security; alter table opening_balance force row level security;
create policy opening_balance_read on opening_balance for select using (app.is_admin(studio_id));
grant select on opening_balance to authenticated;
grant all on opening_balance to service_role;

-- Keys (all text): parent_email or family (one of them*), balance (pounds owed;
-- a negative figure is credit), credit (pounds held, optional).
-- p_term: when the old system had already billed that term, the term whose
-- fees are covered — each child's classes that term get a £0 line on the
-- opening-balance invoice, which is what a billing run looks for when it
-- decides who has already been billed. Leave it null otherwise.
create or replace function app.import_opening_balances(p_rows jsonb, p_as_at date, p_commit boolean default false, p_term uuid default null)
  returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  sid uuid; r jsonb; i int := 0; errs jsonb := '[]'::jsonb; warns jsonb := '[]'::jsonb;
  fam uuid; owed numeric; cred numeric; seen uuid[] := '{}'; inv uuid; pay uuid; items jsonb;
  n_inv int := 0; n_cred int := 0; n_skip int := 0; total_owed bigint := 0; total_cred bigint := 0; lbl text;
begin
  select id into sid from studio where deleted_at is null and app.is_admin(id) and app.in_scope(id) limit 1;
  perform app.require_admin(sid);
  if p_commit and not app.studio_writable(sid) then
    raise exception 'FORBIDDEN: this school is read-only' using errcode = 'insufficient_privilege';
  end if;
  if p_as_at is null or p_as_at > current_date then
    raise exception 'INVALID: give the date the balances are "as at" — today or earlier' using errcode = 'check_violation';
  end if;
  if p_term is not null and not exists (select 1 from term where id = p_term and studio_id = sid and deleted_at is null) then
    raise exception 'INVALID: that term is not this school''s' using errcode = 'check_violation';
  end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    raise exception 'INVALID: the file has no rows' using errcode = 'check_violation';
  end if;
  lbl := 'Opening balance as at ' || to_char(p_as_at, 'FMDD Mon YYYY');

  for pass in 1..2 loop
    exit when pass = 2 and (not p_commit or jsonb_array_length(errs) > 0);
    i := 0; seen := '{}';
    for r in select * from jsonb_array_elements(p_rows) loop
      i := i + 1;
      fam := null;
      if nullif(btrim(r ->> 'parent_email'), '') is not null then
        select g.family_id into fam from guardian g join family f on f.id = g.family_id and f.deleted_at is null
         where g.studio_id = sid and g.deleted_at is null and lower(g.email) = lower(btrim(r ->> 'parent_email')) limit 1;
      end if;
      if fam is null and nullif(btrim(r ->> 'family'), '') is not null then
        select id into fam from family where studio_id = sid and deleted_at is null
           and (lower(name) = lower(btrim(r ->> 'family')) or lower(name) = lower(btrim(r ->> 'family')) || ' family');
      end if;
      begin
        owed := coalesce(nullif(regexp_replace(coalesce(r ->> 'balance', ''), '[£,\s]', '', 'g'), '')::numeric, 0);
        cred := coalesce(nullif(regexp_replace(coalesce(r ->> 'credit', ''), '[£,\s]', '', 'g'), '')::numeric, 0);
      exception when others then
        if pass = 1 then errs := errs || jsonb_build_object('row', i, 'message', 'Balance and credit must be amounts, like 45.00'); end if;
        continue;
      end;
      if owed < 0 then cred := cred - owed; owed := 0; end if;
      if pass = 1 then
        if fam is null then
          errs := errs || jsonb_build_object('row', i, 'message', 'No family with ' ||
            coalesce('the email "' || nullif(btrim(r ->> 'parent_email'), '') || '"', 'the name "' || coalesce(r ->> 'family', '') || '"') || ' — import families first');
        elsif fam = any(seen) then
          errs := errs || jsonb_build_object('row', i, 'message', 'This family is in the file twice');
        end if;
        if cred < 0 then errs := errs || jsonb_build_object('row', i, 'message', 'Credit cannot be negative'); end if;
        if fam is not null and exists (select 1 from opening_balance where family_id = fam) then
          warns := warns || jsonb_build_object('message', 'Row ' || i || ': this family already has an opening balance and will be left alone');
        end if;
        seen := seen || fam;
        continue;
      end if;

      -- pass 2: write
      if exists (select 1 from opening_balance where family_id = fam) then n_skip := n_skip + 1; continue; end if;
      inv := null; pay := null;
      if owed > 0 or p_term is not null then
        items := jsonb_build_array(jsonb_build_object('kind', 'other', 'description', lbl || ' (brought forward from your previous system)',
                                                      'unit_minor', round(owed * 100)::int));
        if p_term is not null then
          items := items || coalesce((select jsonb_agg(jsonb_build_object('kind', 'tuition', 'student_id', s.id, 'class_id', c.id, 'unit_minor', 0,
                      'description', c.name || ' — ' || t.name || ' fees, billed in your previous system (' || s.first_name || ')'))
                     from enrolment e join class c on c.id = e.class_id and c.term_id = p_term and c.deleted_at is null
                     join term t on t.id = c.term_id
                     join student s on s.id = e.student_id and s.family_id = fam and s.deleted_at is null
                    where e.status = 'active' and e.deleted_at is null), '[]'::jsonb);
        end if;
        if owed > 0 or jsonb_array_length(items) > 1 then
          inv := app.create_invoice_internal(fam, items, greatest(current_date, p_as_at + 14), lbl, 0, true, p_term);
          update invoice set issued_on = p_as_at where id = inv;
          update invoice_item set period_start = date_trunc('month', p_as_at)::date
           where invoice_id = inv and class_id is not null
             and (select pricing from class where id = invoice_item.class_id) = 'monthly';
          n_inv := n_inv + 1; total_owed := total_owed + round(owed * 100)::bigint;
        end if;
      end if;
      if cred > 0 then
        insert into payment (studio_id, family_id, amount_minor, method, succeeded_at, note, recorded_by)
        values (sid, fam, round(cred * 100)::bigint, 'credit', p_as_at::timestamptz, 'Opening credit as at ' || to_char(p_as_at, 'FMDD Mon YYYY') || ' (brought forward)', auth.uid())
        returning id into pay;
        perform app.allocate_account_credit_internal(fam);
        n_cred := n_cred + 1; total_cred := total_cred + round(cred * 100)::bigint;
      end if;
      perform app.recalc_family_balance(fam);
      insert into opening_balance (studio_id, family_id, as_at, owed_minor, credit_minor, invoice_id, payment_id, term_id, imported_by)
      values (sid, fam, p_as_at, round(owed * 100)::bigint, round(cred * 100)::bigint, inv, pay, p_term, auth.uid());
    end loop;
  end loop;

  if not p_commit or jsonb_array_length(errs) > 0 then
    if p_commit then
      raise exception 'INVALID: % row(s) need fixing before anything is imported', jsonb_array_length(errs) using errcode = 'check_violation';
    end if;
    return jsonb_build_object('ok', jsonb_array_length(errs) = 0, 'rows', i, 'errors', errs, 'warnings', warns);
  end if;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'import', 'invoice', null,
          format('%s: %s families owe £%s, %s hold £%s credit; %s already had one', lbl, n_inv, to_char(total_owed / 100.0, 'FM999999990.00'),
                 n_cred, to_char(total_cred / 100.0, 'FM999999990.00'), n_skip));
  return jsonb_build_object('ok', true, 'rows', i, 'invoices', n_inv, 'credits', n_cred, 'skipped', n_skip,
                            'owed_minor', total_owed, 'credit_minor', total_cred, 'errors', '[]'::jsonb, 'warnings', warns);
end $$;

revoke all on function app.import_classes(jsonb, boolean), app.import_opening_balances(jsonb, date, boolean, uuid), app.parse_weekday(text) from public;
grant execute on function app.import_classes(jsonb, boolean), app.import_opening_balances(jsonb, date, boolean, uuid), app.parse_weekday(text) to authenticated;

-- ── 0051_integration.sql ──────────────────────────────────────────────────
-- ============================================================================
-- 0051 · Joining up the panel-review fixes (0044–0050)
-- ----------------------------------------------------------------------------
-- The fixes were built in parallel. This migration connects the pieces that
-- each stream deliberately left to whoever brought them together:
--   · the scheduled tick now sends "invoice due in 3 days" notices (0045) and
--     expires waiting-list offers that have run out (0044), so the next family
--     is offered the place without anyone opening the app.
-- ============================================================================

create or replace function app.tick() returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s record; auto int := 0; released int := 0; checks int := 0; holds int; digests int;
        due int := 0; offers int := 0; n int;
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
    due := due + coalesce(app.notify_invoices_due(s.id), 0);
  end loop;
  digests := app.send_digests();
  return jsonb_build_object('automations', auto, 'released', released, 'staff_checks', checks,
                            'holds_lapsed', holds, 'digests', digests, 'invoices_due', due,
                            'offers_expired', offers, 'at', now());
end $$;


commit;
