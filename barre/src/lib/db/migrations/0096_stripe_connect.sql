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
