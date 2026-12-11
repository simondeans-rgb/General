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
