-- Swayvo database, part 7 of 7: 0097_swayvo_billing.sql – 0098_plan_prices.sql
-- Run the parts in order. Each runs as one transaction: if anything fails, nothing in this part is kept.

begin;

-- ── 0097_swayvo_billing.sql ───────────────────────────────────────────────
-- ============================================================================
-- 0097  Schools pay Swayvo by card (B7, Stripe Billing).
--
-- Each school is a Stripe Customer of Swayvo's own Stripe account, with one
-- monthly subscription to its plan. The school's owner subscribes on Stripe
-- Checkout (card details never reach Swayvo) and manages the card, invoices,
-- plan and cancellation in Stripe's Customer Portal.
--
-- Stripe's subscription events (customer.subscription.*) arrive at the
-- webhook as service_role and keep `studio_billing` and the school's status
-- in step (app.billing_subscription_event):
--
--   Stripe subscription  →  school
--   trialing                trialling (trial end from Stripe)
--   active                  active (and reinstated if billing had suspended it)
--   past_due, unpaid        past_due: still fully usable, the owner is told
--   canceled, …expired      past_due: the subscription has ended
--
-- A school past due for 14 days is suspended (read-only, nothing deleted) by
-- app.billing_grace() in the scheduled tick, and reinstated as soon as a
-- payment succeeds. Suspensions and cancellations made by Swayvo staff in the
-- console are never undone by Stripe events.
-- ============================================================================

create table studio_billing (
  studio_id              uuid primary key references studio(id) on delete cascade,
  customer_id            text not null unique check (customer_id ~ '^cus_[A-Za-z0-9]+$'),
  subscription_id        text unique check (subscription_id ~ '^sub_[A-Za-z0-9]+$'),
  subscription_status    text,
  plan_code              text,
  current_period_end     timestamptz,
  cancel_at_period_end   boolean not null default false,
  past_due_since         timestamptz,
  suspended_for_billing  boolean not null default false,
  created_at             timestamptz not null default now(),
  updated_at             timestamptz not null default now()
);
alter table studio_billing enable row level security;
alter table studio_billing force row level security;
create policy studio_billing_read on studio_billing for select
  using (app.has_role(studio_id, 'owner') or app.is_platform_admin());
grant select on studio_billing to authenticated;
grant all on studio_billing to service_role;

-- What the owner's Account page and the subscribe route need. Owner only.
create or replace function app.billing_state(p_studio uuid)
  returns table (studio_id uuid, studio_name text, owner_email text, status text, trial_ends_on date,
                 plan_code text, customer_id text, subscription_id text, subscription_status text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if p_studio is null or not app.has_role(p_studio, 'owner') then
    raise exception 'FORBIDDEN: only the school owner manages the Swayvo subscription' using errcode = 'insufficient_privilege';
  end if;
  return query
    select s.id, s.name, u.email, s.status, s.trial_ends_on, p.code,
           b.customer_id, b.subscription_id, b.subscription_status
      from studio s
      left join plan p on p.id = s.plan_id
      left join studio_billing b on b.studio_id = s.id
      left join user_account u on u.id = auth.uid()
     where s.id = p_studio and s.deleted_at is null;
end $$;
revoke all on function app.billing_state(uuid) from public, anon;
grant execute on function app.billing_state(uuid) to authenticated;

-- A plan the owner may subscribe or move to: on offer, paid, and big enough
-- for the school as it is now (the same rule as app.change_plan). Owner only.
create or replace function app.billing_plan_choice(p_studio uuid, p_plan_code text)
  returns table (code text, name text, price_minor integer)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare np plan; n_students int; n_loc int; n_staff int; too text[] := '{}';
begin
  if p_studio is null or not app.has_role(p_studio, 'owner') then
    raise exception 'FORBIDDEN: only the school owner manages the Swayvo subscription' using errcode = 'insufficient_privilege';
  end if;
  select * into np from plan where plan.code = p_plan_code and active;
  if np.id is null or np.is_trial or np.price_minor <= 0 then
    raise exception 'INVALID: choose one of the plans on offer' using errcode = 'check_violation';
  end if;
  n_students := app.plan_student_count(p_studio);
  select count(*) into n_loc from location where location.studio_id = p_studio and deleted_at is null;
  select count(*) into n_staff from staff_member where staff_member.studio_id = p_studio and deleted_at is null;
  if np.max_students is not null and n_students > np.max_students then too := too || format('%s students', n_students); end if;
  if np.max_locations is not null and n_loc > np.max_locations then too := too || format('%s locations', n_loc); end if;
  if np.max_staff is not null and n_staff > np.max_staff then too := too || format('%s staff', n_staff); end if;
  if cardinality(too) > 0 then
    raise exception 'INVALID: % is too small: the school has % now', np.name, array_to_string(too, ', ') using errcode = 'check_violation';
  end if;
  return query select np.code, np.name, np.price_minor;
end $$;
revoke all on function app.billing_plan_choice(uuid, text) from public, anon;
grant execute on function app.billing_plan_choice(uuid, text) to authenticated;

create or replace function app.billing_customer_saved(p_studio uuid, p_customer text) returns void
  language sql security definer set search_path = public, app, pg_temp as $$
  insert into studio_billing (studio_id, customer_id) values (p_studio, p_customer)
  on conflict (studio_id) do nothing;
$$;
revoke all on function app.billing_customer_saved(uuid, text) from public, anon, authenticated;
grant execute on function app.billing_customer_saved(uuid, text) to service_role;

-- A subscription event from Stripe. The school is found by the subscription's
-- metadata (swayvo_studio_id) or else its customer. Returns what happened.
create or replace function app.billing_subscription_event(
  p_event text, p_studio uuid, p_customer text, p_subscription text, p_status text, p_plan_code text,
  p_period_end timestamptz, p_cancel_at_period_end boolean, p_trial_end timestamptz)
  returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; st studio; b studio_billing; pid uuid; pname text; summary text; result text := 'recorded';
begin
  sid := coalesce((select id from studio where id = p_studio and deleted_at is null),
                  (select studio_id from studio_billing where customer_id = p_customer));
  if sid is null then return 'no school'; end if;
  perform pg_advisory_xact_lock(hashtext('billing:' || sid::text));
  -- Events can arrive out of order: a newer subscription is never replaced by an older, ended one.
  select * into b from studio_billing where studio_id = sid;
  if b.subscription_id is not null and b.subscription_id <> p_subscription
     and p_status in ('canceled', 'incomplete_expired') then
    return 'older subscription';
  end if;

  insert into studio_billing (studio_id, customer_id, subscription_id, subscription_status, plan_code,
                              current_period_end, cancel_at_period_end, updated_at)
  values (sid, p_customer, p_subscription, p_status, p_plan_code, p_period_end, coalesce(p_cancel_at_period_end, false), now())
  on conflict (studio_id) do update
     set customer_id = excluded.customer_id, subscription_id = excluded.subscription_id,
         subscription_status = excluded.subscription_status,
         plan_code = coalesce(excluded.plan_code, studio_billing.plan_code),
         current_period_end = excluded.current_period_end,
         cancel_at_period_end = excluded.cancel_at_period_end, updated_at = now();
  select * into b from studio_billing where studio_id = sid;
  select * into st from studio where id = sid;

  -- The plan follows the subscription (a change made in Stripe's portal included).
  if p_plan_code is not null then
    select id, name into pid, pname from plan where code = p_plan_code;
    if pid is not null and pid is distinct from st.plan_id then
      update studio set plan_id = pid, updated_at = now() where id = sid;
      perform app.platform_log(sid, 'plan', 'studio', sid, 'Plan is now ' || pname || ' (Swayvo subscription)');
    end if;
  end if;

  -- Swayvo staff decisions stand: Stripe never moves a school out of a
  -- suspension or cancellation it did not cause.
  if st.status = 'cancelled' or (st.status = 'suspended' and not b.suspended_for_billing) then
    return 'status kept: ' || st.status;
  end if;

  if p_status = 'trialing' then
    if st.status <> 'trialling' or st.trial_ends_on is distinct from p_trial_end::date then
      update studio set status = 'trialling', trial_ends_on = coalesce(p_trial_end::date, trial_ends_on),
                        status_reason = null, updated_at = now() where id = sid;
      summary := 'Free trial, card on file; first payment on ' || to_char(p_trial_end, 'FMDD Mon YYYY');
    end if;
    update studio_billing set past_due_since = null where studio_id = sid;
  elsif p_status = 'active' then
    if st.status <> 'active' then
      update studio set status = 'active', status_reason = null, suspended_at = null, updated_at = now() where id = sid;
      summary := case when b.suspended_for_billing then 'Reinstated: the Swayvo subscription is paid'
                      else 'Swayvo subscription active' end;
    end if;
    update studio_billing set past_due_since = null, suspended_for_billing = false where studio_id = sid;
  elsif p_status in ('past_due', 'unpaid', 'canceled', 'incomplete_expired') then
    update studio_billing set past_due_since = coalesce(past_due_since, now()) where studio_id = sid;
    if st.status in ('trialling', 'active') then
      update studio set status = 'past_due',
             status_reason = case when p_status in ('canceled', 'incomplete_expired')
               then 'The Swayvo subscription has ended. Subscribe again under Account › Plan to keep making changes.'
               else 'The last payment for Swayvo did not go through. Update the card under Account › Plan › Manage billing.' end,
             updated_at = now()
       where id = sid;
      summary := case when p_status in ('canceled', 'incomplete_expired') then 'Swayvo subscription ended'
                      else 'Swayvo payment failed: past due' end;
    end if;
  end if;
  if summary is not null then
    perform app.platform_log(sid, 'status', 'studio', sid, summary);
    result := summary;
  end if;
  return result;
end $$;
revoke all on function app.billing_subscription_event(text, uuid, text, text, text, text, timestamptz, boolean, timestamptz)
  from public, anon, authenticated;
grant execute on function app.billing_subscription_event(text, uuid, text, text, text, text, timestamptz, boolean, timestamptz)
  to service_role;

-- Past due for 14 days: read-only until a payment succeeds. Run by app.tick().
create or replace function app.billing_grace(p_days integer default 14) returns integer
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r record; n integer := 0;
begin
  for r in
    select s.id from studio s join studio_billing b on b.studio_id = s.id
     where s.status = 'past_due' and s.deleted_at is null
       and b.past_due_since < now() - make_interval(days => p_days)
  loop
    update studio set status = 'suspended', suspended_at = now(),
           status_reason = 'Swayvo has not been paid for ' || p_days || ' days, so the school is read-only. '
                           || 'Nothing is deleted: update the card under Account › Plan › Manage billing to carry on.',
           updated_at = now()
     where id = r.id;
    update studio_billing set suspended_for_billing = true where studio_id = r.id;
    perform app.platform_log(r.id, 'status', 'studio', r.id, 'Suspended: Swayvo unpaid for ' || p_days || ' days');
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function app.billing_grace(integer) from public, anon, authenticated;
grant execute on function app.billing_grace(integer) to service_role;

-- The scheduled tick (0085), now with the billing grace period at the end.
create or replace function app.tick() returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s record; auto int := 0; released int := 0; checks int := 0; holds int; digests int;
        due int := 0; offers int := 0; n int; moves int := 0; ret int := 0; regs int := 0; exams int := 0; fb int := 0; acts int := 0; setup int := 0;
        unpaid int := 0;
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
  -- Schools that have not paid Swayvo for 14 days become read-only (0097).
  begin
    unpaid := app.billing_grace();
  exception when others then null;
  end;
  return jsonb_build_object('automations', auto, 'released', released, 'staff_checks', checks,
                            'holds_lapsed', holds, 'digests', digests, 'invoices_due', due,
                            'offers_expired', offers, 'moves', moves, 'retention', ret,
                            'register_reminders', regs, 'exam_fee_reminders', exams, 'feedback_reminders', fb, 'actions', acts, 'setup', setup,
                            'billing_suspended', unpaid, 'at', now());
end $$;

-- The owner's own plan change (0062): not while a card subscription is running.
create or replace function app.change_plan(p_plan_code text) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; st studio; np plan; op plan; n_students int; n_loc int; n_staff int; too text[] := '{}';
begin
  select m.studio_id into sid from app.memberships() m where m.role = 'owner' limit 1;
  if sid is null then
    raise exception 'FORBIDDEN: only an owner can change the plan' using errcode = 'insufficient_privilege';
  end if;
  if app.in_read_only_tx() then
    raise exception 'FORBIDDEN: read-only' using errcode = 'insufficient_privilege';
  end if;
  select * into st from studio where id = sid;
  -- A school paying by card changes plan through Stripe, so the bill follows (0097).
  if exists (select 1 from studio_billing b where b.studio_id = sid
              and b.subscription_status in ('trialing', 'active', 'past_due', 'unpaid')) then
    raise exception 'INVALID: change the plan with Manage billing, so your card is charged the new price' using errcode = 'check_violation';
  end if;
  if st.status not in ('trialling', 'active') then
    raise exception 'INVALID: this account is %; Swayvo changes its plan', replace(st.status, '_', ' ') using errcode = 'check_violation';
  end if;
  select * into np from plan where code = p_plan_code and active;
  if np.id is null or np.is_trial then
    raise exception 'INVALID: choose one of the plans on offer' using errcode = 'check_violation';
  end if;
  select * into op from plan where id = st.plan_id;
  if op.id = np.id then return np.name; end if;
  n_students := app.plan_student_count(sid);
  select count(*) into n_loc from location where studio_id = sid and deleted_at is null;
  select count(*) into n_staff from staff_member where studio_id = sid and deleted_at is null;
  if np.max_students is not null and n_students > np.max_students then too := too || format('%s students', n_students); end if;
  if np.max_locations is not null and n_loc > np.max_locations then too := too || format('%s locations', n_loc); end if;
  if np.max_staff is not null and n_staff > np.max_staff then too := too || format('%s staff', n_staff); end if;
  if cardinality(too) > 0 then
    raise exception 'INVALID: % is too small: the school has % now', np.name, array_to_string(too, ', ') using errcode = 'check_violation';
  end if;
  update studio set plan_id = np.id, updated_at = now() where id = sid;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'plan', 'studio', sid,
          format('Plan changed by the owner from %s to %s (%s a month). Swayvo invoices the school; card payment for plans is not connected',
                 coalesce(op.name, 'none'), np.name, '£' || to_char(np.price_minor / 100.0, 'FM999,990.00')));
  return np.name;
end $$;
revoke all on function app.change_plan(text) from public;
grant execute on function app.change_plan(text) to authenticated;

select app.speed_up_policies();

-- ── 0098_plan_prices.sql ──────────────────────────────────────────────────
-- ============================================================================
-- 0098  New plan prices: Starter £39, Studio £79, Academy £139 a month.
--
-- Only rows still at the original prices change, so a price Swayvo has set
-- by hand in the platform console is left alone. Stripe prices are found by
-- lookup key (swayvo_<code>_<pence>_gbp_month), so new subscriptions pick
-- up the new amount; existing subscriptions keep theirs until moved.
-- ============================================================================

update plan set price_minor = 3900,  updated_at = now() where code = 'starter' and price_minor = 4900;
update plan set price_minor = 7900,  updated_at = now() where code = 'studio'  and price_minor = 9900;
update plan set price_minor = 13900, updated_at = now() where code = 'academy' and price_minor = 17900;


commit;
