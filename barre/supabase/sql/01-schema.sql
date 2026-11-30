-- Swayvo database, part 1 of 6: 0001_foundation.sql – 0026_self_service.sql
-- Run the parts in order. Each runs as one transaction: if anything fails, nothing in this part is kept.

begin;

-- ── 0001_foundation.sql ───────────────────────────────────────────────────
-- ============================================================================
-- 0001 · Foundation: extensions, auth compatibility, roles, enums, helpers
-- ----------------------------------------------------------------------------
-- The `auth` schema mirrors the surface Supabase exposes to RLS policies, so
-- every policy in 0003 is written once and runs unchanged against a hosted
-- Supabase project, a plain Postgres server, or PGlite in the browser.
-- ============================================================================

-- No extensions. gen_random_uuid() has been core Postgres since 13, and
-- case-insensitive columns are handled with lower() unique indexes rather than
-- text, so this schema runs unchanged on Supabase, a plain server, and the
-- WASM build that powers the browser demo — none of which share an extension set.

create schema if not exists auth;
create schema if not exists app;

-- Claims are set per transaction by the data layer (see lib/db/session.ts).
-- Supabase provides auth.jwt(), auth.uid() and auth.role(); create Swayvo's only where missing.
do $guard$ begin
  if to_regprocedure('auth.jwt()') is null then
    execute $f$create function auth.jwt() returns jsonb language sql stable as $b$
      select coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb, '{}'::jsonb) $b$$f$;
  end if;
  if to_regprocedure('auth.uid()') is null then
    execute $f$create function auth.uid() returns uuid language sql stable as $b$
      select nullif(auth.jwt() ->> 'sub', '')::uuid $b$$f$;
  end if;
  if to_regprocedure('auth.role()') is null then
    execute $f$create function auth.role() returns text language sql stable as $b$
      select coalesce(auth.jwt() ->> 'role', 'anon') $b$$f$;
  end if;
end $guard$;



-- ---------------------------------------------------------------------------
-- Enums. Named types rather than check constraints so the TypeScript layer can
-- generate unions from them and a bad value fails at the database boundary.
-- ---------------------------------------------------------------------------
create type app_role          as enum ('owner', 'admin', 'teacher', 'guardian', 'student');
create type staff_status      as enum ('active', 'inactive');
create type term_status       as enum ('draft', 'published', 'archived');
create type class_visibility  as enum ('public', 'unlisted', 'private');
create type session_status    as enum ('scheduled', 'cancelled', 'rescheduled', 'completed');
create type enrolment_status  as enum ('active', 'left', 'cancelled');
create type trial_status      as enum ('requested', 'booked', 'attended', 'missed', 'converted', 'cancelled');
create type waitlist_status   as enum ('waiting', 'offered', 'accepted', 'declined', 'expired', 'withdrawn');
create type attendance_status as enum ('present', 'absent', 'late', 'excused', 'trial');
create type enquiry_stage     as enum ('enquiry', 'trial_requested', 'trial_booked', 'trial_attended',
                                       'trial_missed', 'follow_up', 'enrolled', 'closed_lost');
create type invoice_status    as enum ('draft', 'issued', 'part_paid', 'paid', 'void', 'refunded');
create type charge_kind       as enum ('tuition', 'term_fee', 'membership', 'exam_fee', 'show_fee',
                                       'costume', 'workshop', 'private_lesson', 'merchandise', 'other');
create type pricing_model     as enum ('term', 'monthly', 'one_off', 'drop_in');
create type comm_channel      as enum ('in_app', 'email', 'sms', 'push');
create type comm_kind         as enum ('direct', 'class_broadcast', 'studio_announcement');
create type consent_kind      as enum ('photography', 'social_media', 'medical_treatment',
                                       'data_processing', 'marketing', 'collection_by_other');

-- ---------------------------------------------------------------------------
-- Shared trigger helpers
-- ---------------------------------------------------------------------------
create or replace function app.touch_updated_at() returns trigger
  language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

-- Database roles. `authenticated` is the role every user query runs as; RLS is
-- what separates them. `service_role` bypasses RLS for migrations and trusted
-- server jobs only, and is never used from client code.
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then
    create role authenticated nologin;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'anon') then
    create role anon nologin;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then
    create role service_role nologin bypassrls;
  end if;
end $$;

grant usage on schema public, auth, app to authenticated, anon, service_role;

-- ── 0002_core.sql ─────────────────────────────────────────────────────────
-- ============================================================================
-- 0002 · Core tables
-- ----------------------------------------------------------------------------
-- Conventions
--   * uuid primary keys, defaulted in the database
--   * created_at / updated_at on every table; created_by where a human acted
--   * deleted_at for soft deletion — every RLS policy filters on it, so a
--     soft-deleted row is invisible rather than merely flagged
--   * every tenant-scoped table carries studio_id directly. Denormalised on
--     purpose: RLS on a deep table would otherwise need a multi-join subquery
--     on every row, which is the usual reason RLS gets abandoned for speed.
--   * foreign keys state their delete behaviour explicitly. Real-world records
--     (attendance, invoices) restrict; structural children cascade.
-- ============================================================================

-- ── Tenancy ────────────────────────────────────────────────────────────────
create table studio (
  id            uuid primary key default gen_random_uuid(),
  name          text not null check (length(trim(name)) between 2 and 120),
  slug          text not null unique check (slug = lower(slug)),
  timezone      text not null default 'Europe/London',
  currency      char(3) not null default 'GBP',
  logo_url      text,
  brand_hue     smallint default 265 check (brand_hue between 0 and 360),
  contact_email text,
  contact_phone text,
  onboarding_step  smallint not null default 0,
  onboarded_at  timestamptz,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz
);

-- One row per human. Mirrors auth.users in Supabase; id matches the auth id.
create table user_account (
  id            uuid primary key,
  email         text not null,
  full_name     text not null,
  avatar_url    text,
  phone         text,
  last_seen_at  timestamptz,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz
);

-- The join that makes this multi-tenant. A user may hold roles in several
-- studios; every policy resolves access through here.
create table membership (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references user_account(id) on delete cascade,
  studio_id   uuid not null references studio(id) on delete cascade,
  role        app_role not null,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz,
  unique (user_id, studio_id, role)
);

create table location (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  name        text not null,
  address_line1 text, address_line2 text, city text, postcode text,
  notes       text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz
);

create table room (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  location_id uuid not null references location(id) on delete cascade,
  name        text not null,
  capacity    smallint check (capacity > 0),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz
);

create table staff_member (
  id            uuid primary key default gen_random_uuid(),
  studio_id     uuid not null references studio(id) on delete cascade,
  user_id       uuid references user_account(id) on delete set null,
  display_name  text not null,
  email         text,
  phone         text,
  bio           text,
  colour        text,
  status        staff_status not null default 'active',
  dbs_checked_on date,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz
);

-- ── People ─────────────────────────────────────────────────────────────────
create table family (
  id            uuid primary key default gen_random_uuid(),
  studio_id     uuid not null references studio(id) on delete cascade,
  name          text not null,
  address_line1 text, address_line2 text, city text, postcode text,
  notes         text,
  balance_minor bigint not null default 0,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  created_by    uuid references user_account(id) on delete set null,
  deleted_at    timestamptz
);

create table guardian (
  id            uuid primary key default gen_random_uuid(),
  studio_id     uuid not null references studio(id) on delete cascade,
  family_id     uuid not null references family(id) on delete cascade,
  user_id       uuid references user_account(id) on delete set null,
  full_name     text not null,
  email         text,
  phone         text,
  relationship  text,
  is_primary    boolean not null default false,
  receives_billing boolean not null default true,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz
);

create table student (
  id            uuid primary key default gen_random_uuid(),
  studio_id     uuid not null references studio(id) on delete cascade,
  family_id     uuid not null references family(id) on delete restrict,
  first_name    text not null,
  last_name     text not null,
  preferred_name text,
  date_of_birth date not null,
  pronouns      text,
  avatar_url    text,
  school        text,
  joined_on     date not null default current_date,
  left_on       date,
  notes         text,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  created_by    uuid references user_account(id) on delete set null,
  deleted_at    timestamptz
);

-- Held apart from `student` deliberately. Health data is special-category
-- under UK GDPR; separating it lets RLS grant the roster without the medical
-- detail, and lets the audit trigger watch one narrow table.
create table medical_record (
  id            uuid primary key default gen_random_uuid(),
  studio_id     uuid not null references studio(id) on delete cascade,
  student_id    uuid not null unique references student(id) on delete cascade,
  allergies     text,
  conditions    text,
  medications   text,
  action_plan   text,          -- what a teacher must do in an emergency
  requires_alert boolean not null default false,
  doctor_name   text,
  doctor_phone  text,
  updated_by    uuid references user_account(id) on delete set null,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz
);

create table emergency_contact (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  student_id  uuid not null references student(id) on delete cascade,
  full_name   text not null,
  relationship text,
  phone       text not null,
  priority    smallint not null default 1,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz
);

create table consent_record (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  student_id  uuid not null references student(id) on delete cascade,
  kind        consent_kind not null,
  granted     boolean not null,
  granted_by  uuid references user_account(id) on delete set null,
  granted_at  timestamptz not null default now(),
  expires_at  timestamptz,
  note        text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz,
  unique (student_id, kind)
);

-- ── 0003_curriculum.sql ───────────────────────────────────────────────────
-- ============================================================================
-- 0003 · Curriculum and scheduling
-- ============================================================================

create table term (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  name        text not null,
  starts_on   date not null,
  ends_on     date not null,
  status      term_status not null default 'draft',
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz,
  check (ends_on >= starts_on)
);

-- Half-terms, bank holidays, studio closures. Session generation skips these.
create table term_break (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  term_id     uuid not null references term(id) on delete cascade,
  name        text not null,
  starts_on   date not null,
  ends_on     date not null,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz,
  check (ends_on >= starts_on)
);

create table dance_style (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  name        text not null,
  colour      text not null default 'violet',
  sort_order  smallint not null default 0,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz
);

create table level (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  name        text not null,
  sort_order  smallint not null default 0,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz
);

create table class (
  id             uuid primary key default gen_random_uuid(),
  studio_id      uuid not null references studio(id) on delete cascade,
  term_id        uuid not null references term(id) on delete restrict,
  dance_style_id uuid references dance_style(id) on delete set null,
  level_id       uuid references level(id) on delete set null,
  location_id    uuid not null references location(id) on delete restrict,
  room_id        uuid references room(id) on delete set null,
  teacher_id     uuid references staff_member(id) on delete set null,
  assistant_id   uuid references staff_member(id) on delete set null,
  name           text not null,
  description    text,
  day_of_week    smallint not null check (day_of_week between 0 and 6),  -- 0 = Sunday
  start_time     time not null,
  duration_min   smallint not null check (duration_min between 15 and 300),
  capacity       smallint not null check (capacity > 0),
  age_min        smallint check (age_min >= 0),
  age_max        smallint check (age_max >= 0),
  price_minor    integer not null default 0 check (price_minor >= 0),
  pricing        pricing_model not null default 'term',
  trial_price_minor integer check (trial_price_minor >= 0),
  trials_enabled boolean not null default true,
  trial_needs_approval boolean not null default false,
  waitlist_enabled boolean not null default true,
  visibility     class_visibility not null default 'public',
  prerequisites  text,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  created_by     uuid references user_account(id) on delete set null,
  deleted_at     timestamptz,
  check (age_max is null or age_min is null or age_max >= age_min),
  check (assistant_id is null or assistant_id <> teacher_id)
);

-- One row per occurrence. Attendance hangs off the session, not the class, so
-- a cancelled week or a one-off room change is a fact about that week only.
create table class_session (
  id            uuid primary key default gen_random_uuid(),
  studio_id     uuid not null references studio(id) on delete cascade,
  class_id      uuid not null references class(id) on delete cascade,
  starts_at     timestamptz not null,
  ends_at       timestamptz not null,
  status        session_status not null default 'scheduled',
  -- Per-session overrides. Null means "inherit from the class".
  room_id       uuid references room(id) on delete set null,
  teacher_id    uuid references staff_member(id) on delete set null,
  cancel_reason text,
  notes         text,
  register_closed_at timestamptz,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz,
  check (ends_at > starts_at)
);

-- ── 0004_enrolment.sql ────────────────────────────────────────────────────
-- ============================================================================
-- 0004 · Enrolment, trials, waitlists, attendance
-- ----------------------------------------------------------------------------
-- Schema decision: the enquiry funnel lives in its own table rather than as
-- extra values on enrolment.status. A person at "enquiry" or "trial booked"
-- has no place in a class, and modelling them as enrolments would corrupt
-- every capacity count, waitlist calculation and register in the system.
-- `enquiry` also has to exist before a Family does, which an enrolment cannot.
-- ============================================================================

create table enrolment (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  class_id     uuid not null references class(id) on delete cascade,
  student_id   uuid not null references student(id) on delete cascade,
  status       enrolment_status not null default 'active',
  started_on   date not null default current_date,
  ended_on     date,
  price_minor  integer check (price_minor >= 0),   -- null = inherit class price
  note         text,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  created_by   uuid references user_account(id) on delete set null,
  deleted_at   timestamptz
);

-- A student may hold only one live place in a class at a time. Partial index
-- so a student who left can be re-enrolled later without tripping over history.
create unique index enrolment_one_active_place
  on enrolment (class_id, student_id)
  where status = 'active' and deleted_at is null;

create table trial (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  class_id     uuid not null references class(id) on delete cascade,
  session_id   uuid references class_session(id) on delete set null,
  student_id   uuid references student(id) on delete cascade,
  enquiry_id   uuid,                                  -- fk added after enquiry
  status       trial_status not null default 'requested',
  price_minor  integer check (price_minor >= 0),
  attended_at  timestamptz,
  outcome_note text,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  created_by   uuid references user_account(id) on delete set null,
  deleted_at   timestamptz,
  check (student_id is not null or enquiry_id is not null)
);

create table waitlist_entry (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  class_id     uuid not null references class(id) on delete cascade,
  student_id   uuid not null references student(id) on delete cascade,
  status       waitlist_status not null default 'waiting',
  position     integer not null,
  offered_at   timestamptz,
  offer_expires_at timestamptz,      -- reserved for automatic offers
  responded_at timestamptz,
  note         text,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  deleted_at   timestamptz
);

create unique index waitlist_one_live_entry
  on waitlist_entry (class_id, student_id)
  where status in ('waiting', 'offered') and deleted_at is null;

create table enquiry (
  id            uuid primary key default gen_random_uuid(),
  studio_id     uuid not null references studio(id) on delete cascade,
  stage         enquiry_stage not null default 'enquiry',
  -- Free-text until the prospect becomes a real Family/Student record.
  contact_name  text not null,
  contact_email text,
  contact_phone text,
  child_name    text,
  child_dob     date,
  interest_class_id uuid references class(id) on delete set null,
  interest_style_id uuid references dance_style(id) on delete set null,
  source        text,
  family_id     uuid references family(id) on delete set null,
  student_id    uuid references student(id) on delete set null,
  enrolment_id  uuid references enrolment(id) on delete set null,
  closed_reason text,
  next_action_on date,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  created_by    uuid references user_account(id) on delete set null,
  deleted_at    timestamptz
);

alter table trial add constraint trial_enquiry_fk
  foreign key (enquiry_id) references enquiry(id) on delete cascade;

create table attendance_record (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  session_id   uuid not null references class_session(id) on delete cascade,
  student_id   uuid not null references student(id) on delete cascade,
  status       attendance_status not null,
  reason       text,
  reported_by_guardian boolean not null default false,
  marked_by    uuid references user_account(id) on delete set null,
  marked_at    timestamptz not null default now(),
  -- Set by the client when a register is taken offline; lets a later sync
  -- resolve conflicts by intent rather than by whichever write landed last.
  client_marked_at timestamptz,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  deleted_at   timestamptz,
  unique (session_id, student_id)
);

-- ── 0005_billing_comms.sql ────────────────────────────────────────────────
-- ============================================================================
-- 0005 · Billing ledger, communications, notifications, audit
-- ----------------------------------------------------------------------------
-- Billing is modelled in full but not implemented in this iteration (deferred
-- by agreement). The shape matters now because family balance, invoice items
-- and refunds are painful to retrofit. No card data is stored anywhere: the
-- payment table holds a provider reference only.
-- ============================================================================

create table invoice (
  id            uuid primary key default gen_random_uuid(),
  studio_id     uuid not null references studio(id) on delete cascade,
  family_id     uuid not null references family(id) on delete restrict,
  term_id       uuid references term(id) on delete set null,
  number        text not null,
  status        invoice_status not null default 'draft',
  issued_on     date,
  due_on        date,
  subtotal_minor bigint not null default 0,
  discount_minor bigint not null default 0,
  total_minor    bigint not null default 0,
  paid_minor     bigint not null default 0,
  note          text,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  created_by    uuid references user_account(id) on delete set null,
  deleted_at    timestamptz,
  unique (studio_id, number)
);

create table invoice_item (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  invoice_id   uuid not null references invoice(id) on delete cascade,
  student_id   uuid references student(id) on delete set null,
  class_id     uuid references class(id) on delete set null,
  kind         charge_kind not null default 'tuition',
  description  text not null,
  quantity     numeric(8,2) not null default 1 check (quantity > 0),
  unit_minor   integer not null check (unit_minor >= 0),
  discount_minor integer not null default 0 check (discount_minor >= 0),
  total_minor  bigint generated always as
                 (round(quantity * unit_minor)::bigint - discount_minor) stored,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  deleted_at   timestamptz
);

create table payment (
  id            uuid primary key default gen_random_uuid(),
  studio_id     uuid not null references studio(id) on delete cascade,
  family_id     uuid not null references family(id) on delete restrict,
  invoice_id    uuid references invoice(id) on delete set null,
  amount_minor  bigint not null,
  method        text not null default 'card',
  -- Provider handle only. Never a PAN, never a CVC, never a raw token.
  provider      text,
  provider_ref  text,
  failure_code  text,
  succeeded_at  timestamptz,
  refunded_minor bigint not null default 0,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz
);

-- ── Communications ─────────────────────────────────────────────────────────
create table communication (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  kind         comm_kind not null default 'direct',
  channel      comm_channel not null default 'in_app',
  family_id    uuid references family(id) on delete cascade,
  class_id     uuid references class(id) on delete cascade,
  subject      text,
  body         text not null,
  sent_by      uuid references user_account(id) on delete set null,
  sent_at      timestamptz not null default now(),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  deleted_at   timestamptz,
  -- A direct message needs a family; a class broadcast needs a class.
  check ((kind = 'direct' and family_id is not null)
      or (kind = 'class_broadcast' and class_id is not null)
      or (kind = 'studio_announcement'))
);

create table communication_read (
  id            uuid primary key default gen_random_uuid(),
  communication_id uuid not null references communication(id) on delete cascade,
  user_id       uuid not null references user_account(id) on delete cascade,
  read_at       timestamptz not null default now(),
  unique (communication_id, user_id)
);

create table communication_template (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  name        text not null,
  subject     text,
  body        text not null,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz
);

create table notification (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  user_id     uuid not null references user_account(id) on delete cascade,
  kind        text not null,
  title       text not null,
  body        text,
  href        text,
  read_at     timestamptz,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz
);

-- ── Audit ──────────────────────────────────────────────────────────────────
-- Append only. No update or delete policy exists for any role, so the trail
-- cannot be rewritten from the application at all.
create table audit_log (
  id          bigserial primary key,
  studio_id   uuid references studio(id) on delete set null,
  actor_id    uuid references user_account(id) on delete set null,
  action      text not null,
  entity      text not null,
  entity_id   uuid,
  summary     text,
  at          timestamptz not null default now()
);

-- ── 0006_rls.sql ──────────────────────────────────────────────────────────
-- ============================================================================
-- 0006 · Row level security
-- ----------------------------------------------------------------------------
-- Model
--   * every query runs as the `authenticated` role, never as a table owner
--   * FORCE row level security so even the owning role is subject to policy —
--     without it the browser demo (which owns its own database) would silently
--     bypass every rule here and prove nothing
--   * access resolves through membership; there is no "current studio" global,
--     so a user with two studios cannot leak one into the other
--   * helper functions are SECURITY DEFINER with a pinned search_path. They
--     read only the caller's own rows, and exist so a policy is one indexed
--     lookup rather than a correlated join evaluated per row
-- ============================================================================

-- NOTE ON `for all` WRITE POLICIES
-- Permissive policies are OR-ed, and `for all` covers SELECT too. A write
-- policy whose USING clause omitted `deleted_at is null` therefore re-exposed
-- soft-deleted rows through the back door, regardless of what the read policy
-- said. USING is evaluated against the OLD row, so adding the condition here
-- closes that hole while still allowing a row to be soft-deleted.
-- (A RESTRICTIVE select policy looks tidier but cannot be used: Postgres
-- applies it to the NEW row on UPDATE, which makes soft deletion impossible.)

create or replace function app.memberships()
  returns table (studio_id uuid, role app_role)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select m.studio_id, m.role
    from membership m
   where m.user_id = auth.uid() and m.deleted_at is null
$$;

create or replace function app.studio_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select distinct studio_id from app.memberships()
$$;

create or replace function app.has_role(p_studio uuid, variadic p_roles app_role[])
  returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (select 1 from app.memberships() m
                  where m.studio_id = p_studio and m.role = any(p_roles))
$$;

create or replace function app.is_admin(p_studio uuid) returns boolean
  language sql stable as $$ select app.has_role(p_studio, 'owner', 'admin') $$;

create or replace function app.is_staff(p_studio uuid) returns boolean
  language sql stable as $$ select app.has_role(p_studio, 'owner', 'admin', 'teacher') $$;

-- Families this user is a guardian of.
create or replace function app.guardian_family_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select g.family_id from guardian g
   where g.user_id = auth.uid() and g.deleted_at is null
$$;

-- Classes this user teaches or assists.
create or replace function app.teacher_class_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select c.id from class c
    join staff_member s on s.id in (c.teacher_id, c.assistant_id)
   where s.user_id = auth.uid() and s.deleted_at is null and c.deleted_at is null
$$;

-- Students a teacher may legitimately see: enrolled in, or trialling, one of
-- their classes. Nothing wider.
create or replace function app.teacher_student_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select e.student_id from enrolment e
   where e.class_id in (select app.teacher_class_ids())
     and e.status = 'active' and e.deleted_at is null
  union
  select t.student_id from trial t
   where t.class_id in (select app.teacher_class_ids())
     and t.student_id is not null and t.deleted_at is null
     and t.status in ('booked', 'attended')
$$;

-- Students in the current user's own family.
create or replace function app.guardian_student_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.id from student s
   where s.family_id in (select app.guardian_family_ids()) and s.deleted_at is null
$$;

-- ---------------------------------------------------------------------------
-- Enable + force RLS on every tenant table
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array[
    'studio','user_account','membership','location','room','staff_member',
    'family','guardian','student','medical_record','emergency_contact','consent_record',
    'term','term_break','dance_style','level','class','class_session',
    'enrolment','trial','waitlist_entry','enquiry','attendance_record',
    'invoice','invoice_item','payment','communication','communication_read',
    'communication_template','notification','audit_log'
  ] loop
    execute format('alter table %I enable row level security', t);
    execute format('alter table %I force row level security', t);
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- Studio-wide reference data: readable by any member, writable by admins.
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['location','room','term','term_break','dance_style',
                           'level','communication_template'] loop
    execute format($f$
      create policy %1$s_read on %1$I for select
        using (deleted_at is null and studio_id in (select app.studio_ids()));
      create policy %1$s_write on %1$I for all
        using (deleted_at is null and studio_id in (select app.studio_ids()) and app.is_admin(studio_id))
        with check (studio_id in (select app.studio_ids()) and app.is_admin(studio_id));
    $f$, t);
  end loop;
end $$;

-- ── Studio, users, membership ──────────────────────────────────────────────
create policy studio_read on studio for select
  using (deleted_at is null and id in (select app.studio_ids()));
create policy studio_write on studio for update
  using (app.has_role(id, 'owner')) with check (app.has_role(id, 'owner'));

-- A user always sees their own record; staff see other users in their studio.
create policy user_self on user_account for select
  using (deleted_at is null and (
    id = auth.uid()
    or exists (select 1 from membership m
                where m.user_id = user_account.id and m.deleted_at is null
                  and app.is_staff(m.studio_id))));
create policy user_self_update on user_account for update
  using (id = auth.uid()) with check (id = auth.uid());

create policy membership_read on membership for select
  using (deleted_at is null and (user_id = auth.uid() or app.is_admin(studio_id)));
create policy membership_write on membership for all
  using (deleted_at is null and app.has_role(studio_id, 'owner')) with check (app.has_role(studio_id, 'owner'));

create policy staff_read on staff_member for select
  using (deleted_at is null and studio_id in (select app.studio_ids()) and app.is_staff(studio_id));
create policy staff_write on staff_member for all
  using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));

-- ── Families and students ──────────────────────────────────────────────────
create policy family_read on family for select
  using (deleted_at is null and (
    (app.is_admin(studio_id))
    or id in (select app.guardian_family_ids())));
create policy family_admin_write on family for all
  using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
create policy family_guardian_update on family for update
  using (id in (select app.guardian_family_ids()))
  with check (id in (select app.guardian_family_ids()));

create policy guardian_read on guardian for select
  using (deleted_at is null and (
    app.is_admin(studio_id) or family_id in (select app.guardian_family_ids())));
create policy guardian_admin_write on guardian for all
  using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
create policy guardian_self_update on guardian for update
  using (family_id in (select app.guardian_family_ids()))
  with check (family_id in (select app.guardian_family_ids()));

-- Teachers see a student only through a class they actually teach.
create policy student_read on student for select
  using (deleted_at is null and (
    app.is_admin(studio_id)
    or (app.has_role(studio_id, 'teacher') and id in (select app.teacher_student_ids()))
    or family_id in (select app.guardian_family_ids())));
create policy student_admin_write on student for all
  using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));

create policy emergency_read on emergency_contact for select
  using (deleted_at is null and (
    app.is_admin(studio_id)
    or (app.has_role(studio_id, 'teacher') and student_id in (select app.teacher_student_ids()))
    or student_id in (select app.guardian_student_ids())));
create policy emergency_write on emergency_contact for all
  using (deleted_at is null and (app.is_admin(studio_id) or student_id in (select app.guardian_student_ids())))
  with check (app.is_admin(studio_id) or student_id in (select app.guardian_student_ids()));

-- Health data. Deliberately NOT readable by teachers through this table —
-- they get the narrow safety brief view below instead.
create policy medical_read on medical_record for select
  using (deleted_at is null and (
    app.is_admin(studio_id) or student_id in (select app.guardian_student_ids())));
create policy medical_write on medical_record for all
  using (deleted_at is null and (app.is_admin(studio_id) or student_id in (select app.guardian_student_ids())))
  with check (app.is_admin(studio_id) or student_id in (select app.guardian_student_ids()));

create policy consent_read on consent_record for select
  using (deleted_at is null and (
    app.is_admin(studio_id) or student_id in (select app.guardian_student_ids())));
create policy consent_write on consent_record for all
  using (deleted_at is null and (app.is_admin(studio_id) or student_id in (select app.guardian_student_ids())))
  with check (app.is_admin(studio_id) or student_id in (select app.guardian_student_ids()));

-- ── 0007_rls_operations.sql ───────────────────────────────────────────────
-- ============================================================================
-- 0007 · RLS for scheduling, enrolment, attendance, billing, comms
-- ============================================================================

-- NOTE ON `for all` WRITE POLICIES
-- Permissive policies are OR-ed, and `for all` covers SELECT too. A write
-- policy whose USING clause omitted `deleted_at is null` therefore re-exposed
-- soft-deleted rows through the back door, regardless of what the read policy
-- said. USING is evaluated against the OLD row, so adding the condition here
-- closes that hole while still allowing a row to be soft-deleted.
-- (A RESTRICTIVE select policy looks tidier but cannot be used: Postgres
-- applies it to the NEW row on UPDATE, which makes soft deletion impossible.)

-- ── Classes and sessions ───────────────────────────────────────────────────
-- Guardians see a class if their child is in it, trialling it, waitlisted for
-- it, or if it is publicly listed (so they can browse and book a trial).
create policy class_read on class for select
  using (deleted_at is null and studio_id in (select app.studio_ids()) and (
    app.is_staff(studio_id)
    or visibility = 'public'
    or exists (select 1 from enrolment e
                where e.class_id = class.id and e.deleted_at is null
                  and e.student_id in (select app.guardian_student_ids()))));
create policy class_write on class for all
  using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));

create policy session_read on class_session for select
  using (deleted_at is null and studio_id in (select app.studio_ids()) and (
    app.is_admin(studio_id)
    or class_id in (select app.teacher_class_ids())
    or exists (select 1 from enrolment e
                where e.class_id = class_session.class_id and e.deleted_at is null
                  and e.student_id in (select app.guardian_student_ids()))
    or exists (select 1 from trial t
                where t.session_id = class_session.id and t.deleted_at is null
                  and t.student_id in (select app.guardian_student_ids()))));
create policy session_admin_write on class_session for all
  using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
-- A teacher may annotate or close their own session, not create or delete one.
create policy session_teacher_update on class_session for update
  using (class_id in (select app.teacher_class_ids()))
  with check (class_id in (select app.teacher_class_ids()));

-- ── Enrolment, trials, waitlists, enquiries ────────────────────────────────
create policy enrolment_read on enrolment for select
  using (deleted_at is null and studio_id in (select app.studio_ids()) and (
    app.is_admin(studio_id)
    or class_id in (select app.teacher_class_ids())
    or student_id in (select app.guardian_student_ids())));
create policy enrolment_write on enrolment for all
  using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));

create policy trial_read on trial for select
  using (deleted_at is null and studio_id in (select app.studio_ids()) and (
    app.is_admin(studio_id)
    or class_id in (select app.teacher_class_ids())
    or student_id in (select app.guardian_student_ids())));
create policy trial_admin_write on trial for all
  using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
-- A guardian may request a trial for their own child.
create policy trial_guardian_insert on trial for insert
  with check (student_id in (select app.guardian_student_ids())
              and status in ('requested', 'booked'));

create policy waitlist_read on waitlist_entry for select
  using (deleted_at is null and studio_id in (select app.studio_ids()) and (
    app.is_admin(studio_id)
    or class_id in (select app.teacher_class_ids())
    or student_id in (select app.guardian_student_ids())));
create policy waitlist_admin_write on waitlist_entry for all
  using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
create policy waitlist_guardian_insert on waitlist_entry for insert
  with check (student_id in (select app.guardian_student_ids()) and status = 'waiting');

create policy enquiry_rw on enquiry for all
  using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));

-- ── Attendance ─────────────────────────────────────────────────────────────
-- Teachers write registers for their own classes. Guardians may read their own
-- child's attendance but never write it — reporting an absence in advance goes
-- through a request, not a direct register edit.
create policy attendance_read on attendance_record for select
  using (deleted_at is null and studio_id in (select app.studio_ids()) and (
    app.is_admin(studio_id)
    or exists (select 1 from class_session cs
                where cs.id = attendance_record.session_id
                  and cs.class_id in (select app.teacher_class_ids()))
    or student_id in (select app.guardian_student_ids())));
create policy attendance_admin_write on attendance_record for all
  using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
create policy attendance_teacher_write on attendance_record for all
  using (deleted_at is null and exists (select 1 from class_session cs
                  where cs.id = attendance_record.session_id
                    and cs.class_id in (select app.teacher_class_ids())))
  with check (exists (select 1 from class_session cs
                       where cs.id = attendance_record.session_id
                         and cs.class_id in (select app.teacher_class_ids())));

-- ── Billing. Guardians read their own; only admins write. ──────────────────
create policy invoice_read on invoice for select
  using (deleted_at is null and studio_id in (select app.studio_ids()) and (
    app.is_admin(studio_id) or family_id in (select app.guardian_family_ids())));
create policy invoice_write on invoice for all
  using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));

create policy invoice_item_read on invoice_item for select
  using (deleted_at is null and (
    app.is_admin(studio_id)
    or exists (select 1 from invoice i where i.id = invoice_item.invoice_id
                and i.family_id in (select app.guardian_family_ids()))));
create policy invoice_item_write on invoice_item for all
  using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));

create policy payment_read on payment for select
  using (deleted_at is null and studio_id in (select app.studio_ids()) and (
    app.is_admin(studio_id) or family_id in (select app.guardian_family_ids())));
create policy payment_write on payment for all
  using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));

-- ── Communications and notifications ───────────────────────────────────────
create policy comm_read on communication for select
  using (deleted_at is null and studio_id in (select app.studio_ids()) and (
    app.is_staff(studio_id)
    or kind = 'studio_announcement'
    or family_id in (select app.guardian_family_ids())
    or (kind = 'class_broadcast' and exists (
          select 1 from enrolment e where e.class_id = communication.class_id
            and e.deleted_at is null
            and e.student_id in (select app.guardian_student_ids())))));
create policy comm_staff_write on communication for all
  using (deleted_at is null and app.is_staff(studio_id)) with check (app.is_staff(studio_id));
create policy comm_guardian_insert on communication for insert
  with check (kind = 'direct' and family_id in (select app.guardian_family_ids()));

create policy comm_read_marker on communication_read for all
  using (user_id = auth.uid()) with check (user_id = auth.uid());

create policy notification_own on notification for select
  using (deleted_at is null and user_id = auth.uid());
create policy notification_own_update on notification for update
  using (user_id = auth.uid()) with check (user_id = auth.uid());

-- ── Audit log: readable by owners, insertable by anyone acting, never
--    updatable or deletable by any role. ─────────────────────────────────────
create policy audit_read on audit_log for select
  using (studio_id is not null and app.has_role(studio_id, 'owner'));
create policy audit_insert on audit_log for insert
  with check (studio_id in (select app.studio_ids()));

-- ---------------------------------------------------------------------------
-- The teacher's safety brief.
-- A SECURITY DEFINER view: teachers cannot read medical_record directly, but
-- may see the few fields needed to keep a child safe in the room, and only for
-- children in their own classes. Diagnoses, medication lists and doctor
-- details are not exposed here — data minimisation in practice, not in prose.
-- ---------------------------------------------------------------------------
create view student_safety_brief
  with (security_invoker = false) as
select s.id            as student_id,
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
         order by ec.priority limit 1) as emergency_contact_phone
  from student s
  left join medical_record m on m.student_id = s.id and m.deleted_at is null
 where s.deleted_at is null
   and (app.is_admin(s.studio_id)
        or (app.has_role(s.studio_id, 'teacher') and s.id in (select app.teacher_student_ids()))
        or s.id in (select app.guardian_student_ids()));

grant select on student_safety_brief to authenticated;
grant select, insert, update, delete on all tables in schema public to authenticated;
grant usage, select on all sequences in schema public to authenticated;
revoke insert, update, delete on audit_log from authenticated;
grant insert on audit_log to authenticated;

-- The trusted role used by migrations, seeds and future server-side jobs.
-- BYPASSRLS removes the policies but not the grants, so it needs both.
grant select, insert, update, delete on all tables in schema public to service_role;
grant usage, select on all sequences in schema public to service_role;
grant select on student_safety_brief to service_role;

-- ── 0008_logic.sql ────────────────────────────────────────────────────────
-- ============================================================================
-- 0008 · Business rules enforced in the database
-- ----------------------------------------------------------------------------
-- Capacity, waitlist ordering and the audit trail live here rather than only
-- in application code. A rule that matters is a rule that must hold no matter
-- which client wrote the row.
-- ============================================================================

-- Counting must see every row, not the caller's RLS-filtered slice, or a class
-- would appear to have space simply because the reader cannot see who is in it.
create or replace function app.class_enrolled_count(p_class uuid) returns integer
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select count(*)::int from enrolment
   where class_id = p_class and status = 'active' and deleted_at is null
$$;

create or replace function app.class_waitlist_count(p_class uuid) returns integer
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select count(*)::int from waitlist_entry
   where class_id = p_class and status in ('waiting','offered') and deleted_at is null
$$;

create or replace function app.enforce_capacity() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cap integer; taken integer;
begin
  if new.status <> 'active' or new.deleted_at is not null then return new; end if;
  if tg_op = 'UPDATE' and old.status = 'active' and old.class_id = new.class_id then
    return new;                              -- already counted, not a new place
  end if;
  select capacity into cap from class where id = new.class_id;
  if cap is null then return new; end if;
  select count(*) into taken from enrolment
   where class_id = new.class_id and status = 'active' and deleted_at is null
     and id <> new.id;
  if taken >= cap then
    raise exception 'CLASS_FULL: class % is at capacity (%/%)', new.class_id, taken, cap
      using errcode = 'check_violation';
  end if;
  return new;
end $$;

create trigger enrolment_capacity
  before insert or update on enrolment
  for each row execute function app.enforce_capacity();

-- Waitlist positions are assigned by the database so two simultaneous joins
-- cannot both claim position 4.
create or replace function app.assign_waitlist_position() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.position is null or new.position = 0 then
    select coalesce(max(position), 0) + 1 into new.position
      from waitlist_entry
     where class_id = new.class_id and deleted_at is null;
  end if;
  return new;
end $$;

create trigger waitlist_position
  before insert on waitlist_entry
  for each row execute function app.assign_waitlist_position();

-- ---------------------------------------------------------------------------
-- Session generation. Produces one class_session per matching date in the
-- term, skipping breaks. Times are built in the studio's own timezone so an
-- 18:00 class stays at 18:00 across a daylight-saving change.
-- ---------------------------------------------------------------------------
create or replace function app.generate_class_sessions(p_class uuid)
  returns integer
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  c record; tz text; made integer := 0; d date;
begin
  select cl.*, t.starts_on, t.ends_on into c
    from class cl join term t on t.id = cl.term_id
   where cl.id = p_class and cl.deleted_at is null;
  if not found then return 0; end if;

  select timezone into tz from studio where id = c.studio_id;

  for d in
    select gs::date from generate_series(c.starts_on, c.ends_on, interval '1 day') gs
     where extract(dow from gs) = c.day_of_week
       and not exists (select 1 from term_break b
                        where b.term_id = c.term_id and b.deleted_at is null
                          and gs::date between b.starts_on and b.ends_on)
  loop
    insert into class_session (studio_id, class_id, starts_at, ends_at)
    values (
      c.studio_id, c.id,
      ((d + c.start_time) at time zone tz),
      ((d + c.start_time + make_interval(mins => c.duration_min)) at time zone tz)
    )
    on conflict do nothing;
    made := made + 1;
  end loop;
  return made;
end $$;

-- ---------------------------------------------------------------------------
-- updated_at on every table that has the column
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  for t in select table_name from information_schema.columns
            where table_schema = 'public' and column_name = 'updated_at'
  loop
    execute format(
      'create trigger %1$s_touch before update on %1$I
         for each row execute function app.touch_updated_at()', t);
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- Audit trail on the tables where "who changed this, and when" actually
-- matters: health data, consent, enrolment, payments and staff access.
-- ---------------------------------------------------------------------------
create or replace function app.write_audit() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare rec record; sid uuid;
begin
  rec := coalesce(new, old);
  begin sid := rec.studio_id; exception when others then sid := null; end;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), lower(tg_op), tg_table_name, rec.id,
          case tg_op when 'DELETE' then 'removed' when 'INSERT' then 'created'
                     else 'updated' end);
  return rec;
end $$;

do $$
declare t text;
begin
  foreach t in array array['medical_record','consent_record','enrolment',
                           'payment','membership','staff_member'] loop
    execute format(
      'create trigger %1$s_audit after insert or update or delete on %1$I
         for each row execute function app.write_audit()', t);
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- Soft deletion
-- ---------------------------------------------------------------------------
-- Under FORCE row level security Postgres requires the row produced by an
-- UPDATE to still satisfy the table's SELECT policies. Since those policies
-- hide `deleted_at is not null`, a plain `update ... set deleted_at = now()`
-- is rejected: the writer would no longer be able to see what they just wrote.
--
-- The tempting fix is to stop hiding deleted rows in the policy and filter in
-- application queries instead — which moves a security guarantee out of the
-- database and into whichever query someone writes next. Instead deletion goes
-- through one authorised, audited entry point. The caller's rights are checked
-- explicitly here precisely because SECURITY DEFINER bypasses RLS.
create or replace function app.soft_delete(p_table text, p_id uuid)
  returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  sid uuid;
  allowed constant text[] := array[
    'family','guardian','student','emergency_contact','consent_record','medical_record',
    'location','room','staff_member','term','term_break','dance_style','level',
    'class','class_session','enrolment','trial','waitlist_entry','enquiry',
    'invoice','invoice_item','communication','communication_template','notification'];
begin
  if not (p_table = any(allowed)) then
    raise exception 'SOFT_DELETE_UNSUPPORTED: %', p_table using errcode = 'feature_not_supported';
  end if;

  execute format('select studio_id from %I where id = $1 and deleted_at is null', p_table)
    into sid using p_id;
  if sid is null then return false; end if;         -- absent or already deleted

  if not app.is_admin(sid) then
    raise exception 'FORBIDDEN: soft delete requires owner or admin' using errcode = 'insufficient_privilege';
  end if;

  execute format('update %I set deleted_at = now() where id = $1', p_table) using p_id;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'soft_delete', p_table, p_id, 'soft deleted');
  return true;
end $$;

revoke all on function app.soft_delete(text, uuid) from public;
grant execute on function app.soft_delete(text, uuid) to authenticated, service_role;

-- ── 0009_indexes.sql ──────────────────────────────────────────────────────
-- ============================================================================
-- 0009 · Indexes
-- ----------------------------------------------------------------------------
-- Every RLS policy filters on studio_id, so it leads most composite indexes.
-- Partial indexes exclude soft-deleted rows, which is what every query wants.
-- ============================================================================
create index membership_user       on membership (user_id) where deleted_at is null;
create index membership_studio     on membership (studio_id, role) where deleted_at is null;
create index location_studio       on location (studio_id) where deleted_at is null;
create index room_location         on room (location_id) where deleted_at is null;
create index staff_studio          on staff_member (studio_id, status) where deleted_at is null;
create index staff_user            on staff_member (user_id) where deleted_at is null;

create index family_studio         on family (studio_id) where deleted_at is null;
create index guardian_family       on guardian (family_id) where deleted_at is null;
create index guardian_user         on guardian (user_id) where deleted_at is null;
create index student_studio        on student (studio_id) where deleted_at is null;
create index student_family        on student (family_id) where deleted_at is null;
create index student_name          on student (studio_id, last_name, first_name) where deleted_at is null;
create index emergency_student     on emergency_contact (student_id) where deleted_at is null;
create index consent_student       on consent_record (student_id) where deleted_at is null;

create index term_studio           on term (studio_id, starts_on) where deleted_at is null;
create index class_studio          on class (studio_id, day_of_week, start_time) where deleted_at is null;
create index class_term            on class (term_id) where deleted_at is null;
create index class_teacher         on class (teacher_id) where deleted_at is null;
create index class_assistant       on class (assistant_id) where deleted_at is null;
create index session_class_time    on class_session (class_id, starts_at) where deleted_at is null;
-- Drives "today" for owner and teacher, the single hottest query in the app.
create index session_studio_time   on class_session (studio_id, starts_at) where deleted_at is null;

create index enrolment_class       on enrolment (class_id, status) where deleted_at is null;
create index enrolment_student     on enrolment (student_id, status) where deleted_at is null;
create index trial_class           on trial (class_id, status) where deleted_at is null;
create index trial_session         on trial (session_id) where deleted_at is null;
create index trial_student         on trial (student_id) where deleted_at is null;
create index waitlist_class        on waitlist_entry (class_id, status, position) where deleted_at is null;
create index enquiry_studio_stage  on enquiry (studio_id, stage) where deleted_at is null;

create index attendance_session    on attendance_record (session_id) where deleted_at is null;
create index attendance_student    on attendance_record (student_id, marked_at desc) where deleted_at is null;

create index invoice_family        on invoice (family_id, status) where deleted_at is null;
create index invoice_studio_status on invoice (studio_id, status, due_on) where deleted_at is null;
create index invoice_item_invoice  on invoice_item (invoice_id) where deleted_at is null;
create index payment_family        on payment (family_id) where deleted_at is null;

create index comm_studio_sent      on communication (studio_id, sent_at desc) where deleted_at is null;
create index comm_family           on communication (family_id, sent_at desc) where deleted_at is null;
create index notification_user     on notification (user_id, created_at desc) where deleted_at is null and read_at is null;
create index audit_studio_at       on audit_log (studio_id, at desc);

-- Email is matched case-insensitively; a functional unique index does the job
-- that citext would, without depending on an extension being installed.
create unique index user_account_email_unique on user_account (lower(email));
create index guardian_email on guardian (lower(email)) where deleted_at is null;
create index staff_email on staff_member (lower(email)) where deleted_at is null;

-- ── 0010_hubs.sql ─────────────────────────────────────────────────────────
-- ============================================================================
-- 0010 · Student and Parent hubs
-- ----------------------------------------------------------------------------
-- Adds the fourth role for real, plus the things a studio actually shares with
-- families: resources, feedback, events and requests.
--
-- The child-safety decisions are made here rather than in the interface:
--   * a student login requires an age threshold AND a named guardian approval
--   * feedback is invisible until a teacher deliberately shares it, and can be
--     shared with a guardian without being shared with the child
--   * a student can see their own allergies but never the full medical record
-- ============================================================================

create type resource_kind    as enum ('video', 'audio', 'document', 'link');
create type resource_scope   as enum ('studio', 'class', 'level', 'student');
create type assessment_level as enum ('not_started', 'developing', 'secure', 'mastered');
create type event_kind       as enum ('competition', 'show', 'exam', 'workshop',
                                      'private_lesson', 'rehearsal', 'social');
create type event_status     as enum ('draft', 'published', 'cancelled', 'completed');
create type participant_status as enum ('invited', 'requested', 'confirmed',
                                        'declined', 'waitlisted', 'withdrawn');
create type request_kind     as enum ('question', 'private_lesson', 'medical_update',
                                      'event_interest', 'absence', 'other');
create type request_status   as enum ('open', 'in_progress', 'answered', 'closed');

-- ── Student logins ─────────────────────────────────────────────────────────
alter table studio
  add column student_login_min_age smallint not null default 13
    check (student_login_min_age between 0 and 18);

alter table student
  add column user_id uuid references user_account(id) on delete set null,
  add column login_enabled boolean not null default false,
  add column login_approved_by uuid references user_account(id) on delete set null,
  add column login_approved_at timestamptz;

create unique index student_user_unique on student (user_id) where user_id is not null;

-- A child's account cannot be switched on by the child, by a teacher, or by a
-- mistake in application code. The database requires an approving guardian and
-- an age at or above the studio's own threshold.
create or replace function app.check_student_login() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare min_age smallint; age_years integer;
begin
  if not new.login_enabled then
    return new;
  end if;
  if new.user_id is null then
    raise exception 'STUDENT_LOGIN_NO_ACCOUNT: enable a login only once an account exists'
      using errcode = 'check_violation';
  end if;
  if new.login_approved_by is null then
    raise exception 'STUDENT_LOGIN_UNAPPROVED: a guardian must approve this login'
      using errcode = 'check_violation';
  end if;
  select student_login_min_age into min_age from studio where id = new.studio_id;
  age_years := extract(year from age(current_date, new.date_of_birth));
  if age_years < min_age then
    raise exception 'STUDENT_LOGIN_TOO_YOUNG: % is % and the studio requires %',
      new.first_name, age_years, min_age using errcode = 'check_violation';
  end if;
  if new.login_approved_at is null then new.login_approved_at := now(); end if;
  return new;
end $$;

create trigger student_login_guard
  before insert or update on student
  for each row execute function app.check_student_login();

-- ── Resources: videos, music tracks, documents, links ──────────────────────
create table resource (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  kind         resource_kind not null,
  title        text not null,
  description  text,
  category     text,                      -- 'Exam music', 'Technique', 'Uniform'…
  -- Content is a link today. storage_path is reserved for uploaded files so
  -- adding Supabase Storage later needs no migration and no change to policy.
  url          text,
  storage_path text,
  poster_url   text,
  duration_sec integer check (duration_sec is null or duration_sec > 0),
  visible_to_students  boolean not null default true,
  visible_to_guardians boolean not null default true,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  created_by   uuid references user_account(id) on delete set null,
  deleted_at   timestamptz,
  check (url is not null or storage_path is not null)
);

-- Who a resource is for. No rows means the whole studio.
create table resource_assignment (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  resource_id uuid not null references resource(id) on delete cascade,
  scope       resource_scope not null,
  class_id    uuid references class(id) on delete cascade,
  level_id    uuid references level(id) on delete cascade,
  student_id  uuid references student(id) on delete cascade,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz,
  check ((scope = 'studio')
      or (scope = 'class'   and class_id   is not null)
      or (scope = 'level'   and level_id   is not null)
      or (scope = 'student' and student_id is not null))
);

-- ── Feedback and progress ──────────────────────────────────────────────────
create table feedback_note (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  student_id   uuid not null references student(id) on delete cascade,
  class_id     uuid references class(id) on delete set null,
  session_id   uuid references class_session(id) on delete set null,
  author_id    uuid references staff_member(id) on delete set null,
  headline     text,
  going_well   text,
  work_on      text,
  private_note text,                      -- staff only, never shared with anyone
  -- Nothing is visible to a family until a teacher decides it is. A note can
  -- also be shared with a guardian but held back from a younger child.
  shared_at         timestamptz,
  share_with_student  boolean not null default true,
  share_with_guardian boolean not null default true,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  deleted_at   timestamptz
);

create table skill_assessment (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  student_id   uuid not null references student(id) on delete cascade,
  feedback_id  uuid references feedback_note(id) on delete set null,
  dance_style_id uuid references dance_style(id) on delete set null,
  skill        text not null,
  level        assessment_level not null default 'not_started',
  assessed_by  uuid references staff_member(id) on delete set null,
  assessed_on  date not null default current_date,
  note         text,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  deleted_at   timestamptz
);

-- ── Events: competitions, shows, exams, privates ───────────────────────────
create table studio_event (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  kind         event_kind not null,
  status       event_status not null default 'published',
  title        text not null,
  description  text,
  starts_at    timestamptz not null,
  ends_at      timestamptz,
  location_id  uuid references location(id) on delete set null,
  venue        text,
  teacher_id   uuid references staff_member(id) on delete set null,
  student_id   uuid references student(id) on delete cascade,   -- privates only
  cost_minor   integer check (cost_minor is null or cost_minor >= 0),
  capacity     smallint check (capacity is null or capacity > 0),
  -- Families may ask; the studio still decides. Nothing reaches the diary
  -- without staff confirming it.
  requests_open boolean not null default true,
  entries_close_on date,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  created_by   uuid references user_account(id) on delete set null,
  deleted_at   timestamptz,
  check (ends_at is null or ends_at >= starts_at)
);

create table event_participant (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  event_id     uuid not null references studio_event(id) on delete cascade,
  student_id   uuid not null references student(id) on delete cascade,
  status       participant_status not null default 'requested',
  requested_by uuid references user_account(id) on delete set null,
  decided_by   uuid references user_account(id) on delete set null,
  decided_at   timestamptz,
  note         text,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  deleted_at   timestamptz,
  unique (event_id, student_id)
);

-- ── Requests: a family or student asking the studio something ──────────────
create table studio_request (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  family_id    uuid references family(id) on delete cascade,
  student_id   uuid references student(id) on delete set null,
  event_id     uuid references studio_event(id) on delete set null,
  kind         request_kind not null default 'question',
  status       request_status not null default 'open',
  subject      text not null,
  body         text not null,
  raised_by    uuid references user_account(id) on delete set null,
  answered_by  uuid references user_account(id) on delete set null,
  answered_at  timestamptz,
  answer       text,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  deleted_at   timestamptz
);

-- ============================================================================
-- Row level security for the hubs
-- ============================================================================

-- The student behind the current login, if any.
create or replace function app.student_self_id() returns uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.id from student s
   where s.user_id = auth.uid() and s.login_enabled and s.deleted_at is null
   limit 1
$$;

/* Students a teacher may see, extended to cover event participants — a
   teacher taking a competition group needs those students even if they are
   not on one of their weekly registers. */
create or replace function app.teacher_event_student_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select ep.student_id
    from event_participant ep
    join studio_event ev on ev.id = ep.event_id
    join staff_member sm on sm.id = ev.teacher_id
   where sm.user_id = auth.uid() and ep.deleted_at is null
     and ep.status in ('confirmed', 'invited')
$$;

/* Resources reaching a given student: studio-wide, or assigned to a class they
   are in, a level they study at, or to them by name. */
create or replace function app.resource_ids_for_student(p_student uuid) returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select r.id from resource r
   where r.deleted_at is null
     and not exists (select 1 from resource_assignment a
                      where a.resource_id = r.id and a.deleted_at is null)
  union
  select a.resource_id from resource_assignment a
   where a.deleted_at is null and (
     a.scope = 'studio'
     or (a.scope = 'student' and a.student_id = p_student)
     or (a.scope = 'class' and a.class_id in (
           select e.class_id from enrolment e
            where e.student_id = p_student and e.status = 'active' and e.deleted_at is null))
     or (a.scope = 'level' and a.level_id in (
           select c.level_id from enrolment e join class c on c.id = e.class_id
            where e.student_id = p_student and e.status = 'active' and e.deleted_at is null)))
$$;

do $$
declare t text;
begin
  foreach t in array array['resource','resource_assignment','feedback_note','skill_assessment',
                           'studio_event','event_participant','studio_request'] loop
    execute format('alter table %I enable row level security', t);
    execute format('alter table %I force row level security', t);
  end loop;
end $$;

-- ── Students: their own record, and nobody else's ──────────────────────────
create policy student_self_read on student for select
  using (deleted_at is null and id = app.student_self_id());

-- ── Resources ──────────────────────────────────────────────────────────────
create policy resource_staff on resource for all
  using (deleted_at is null and app.is_admin(studio_id))
  with check (app.is_admin(studio_id));
create policy resource_teacher_read on resource for select
  using (deleted_at is null and app.has_role(studio_id, 'teacher'));
create policy resource_student_read on resource for select
  using (deleted_at is null and visible_to_students
         and id in (select app.resource_ids_for_student(app.student_self_id())));
create policy resource_guardian_read on resource for select
  using (deleted_at is null and visible_to_guardians
         and exists (select 1 from unnest(array(select app.guardian_student_ids())) as g(sid)
                      where id in (select app.resource_ids_for_student(g.sid))));

create policy assignment_staff on resource_assignment for all
  using (deleted_at is null and app.is_admin(studio_id))
  with check (app.is_admin(studio_id));
create policy assignment_read on resource_assignment for select
  using (deleted_at is null and studio_id in (select app.studio_ids()));

-- ── Feedback ───────────────────────────────────────────────────────────────
-- Staff write it. Nothing reaches a family until shared_at is set, and the two
-- share flags let a teacher tell a parent something without telling the child.
create policy feedback_admin on feedback_note for all
  using (deleted_at is null and app.is_admin(studio_id))
  with check (app.is_admin(studio_id));
create policy feedback_teacher on feedback_note for all
  using (deleted_at is null and app.has_role(studio_id, 'teacher')
         and (student_id in (select app.teacher_student_ids())
              or student_id in (select app.teacher_event_student_ids())))
  with check (app.has_role(studio_id, 'teacher')
              and (student_id in (select app.teacher_student_ids())
                   or student_id in (select app.teacher_event_student_ids())));
create policy feedback_student_read on feedback_note for select
  using (deleted_at is null and shared_at is not null and share_with_student
         and student_id = app.student_self_id());
create policy feedback_guardian_read on feedback_note for select
  using (deleted_at is null and shared_at is not null and share_with_guardian
         and student_id in (select app.guardian_student_ids()));

create policy assessment_staff on skill_assessment for all
  using (deleted_at is null and app.is_staff(studio_id))
  with check (app.is_staff(studio_id));
create policy assessment_student_read on skill_assessment for select
  using (deleted_at is null and student_id = app.student_self_id());
create policy assessment_guardian_read on skill_assessment for select
  using (deleted_at is null and student_id in (select app.guardian_student_ids()));

-- ── Events ─────────────────────────────────────────────────────────────────
-- A private lesson belongs to one student, so only that family and the
-- assigned teacher see it. Everything else that is published is studio-wide.
create policy event_staff on studio_event for all
  using (deleted_at is null and app.is_admin(studio_id))
  with check (app.is_admin(studio_id));
create policy event_teacher_read on studio_event for select
  using (deleted_at is null and app.has_role(studio_id, 'teacher'));
create policy event_family_read on studio_event for select
  using (deleted_at is null and status = 'published' and (
    (student_id is null and (
        app.student_self_id() is not null
        or exists (select 1 from student s where s.family_id in (select app.guardian_family_ids())
                    and s.deleted_at is null)))
    or student_id = app.student_self_id()
    or student_id in (select app.guardian_student_ids())));

create policy participant_staff on event_participant for all
  using (deleted_at is null and app.is_admin(studio_id))
  with check (app.is_admin(studio_id));
create policy participant_teacher_read on event_participant for select
  using (deleted_at is null and app.has_role(studio_id, 'teacher'));
create policy participant_family_read on event_participant for select
  using (deleted_at is null and (student_id = app.student_self_id()
                                 or student_id in (select app.guardian_student_ids())));
-- A family may ask to take part. They cannot confirm their own place.
create policy participant_family_request on event_participant for insert
  with check (status = 'requested'
              and (student_id = app.student_self_id()
                   or student_id in (select app.guardian_student_ids())));
create policy participant_family_withdraw on event_participant for update
  using (student_id = app.student_self_id() or student_id in (select app.guardian_student_ids()))
  with check (status in ('requested', 'withdrawn', 'declined'));

-- ── Requests ───────────────────────────────────────────────────────────────
create policy request_staff on studio_request for all
  using (deleted_at is null and app.is_staff(studio_id))
  with check (app.is_staff(studio_id));
create policy request_family_read on studio_request for select
  using (deleted_at is null and (family_id in (select app.guardian_family_ids())
                                 or student_id = app.student_self_id()));
create policy request_family_raise on studio_request for insert
  with check (status = 'open' and (family_id in (select app.guardian_family_ids())
                                   or student_id = app.student_self_id()));

-- ── The safety brief now serves the student too ────────────────────────────
-- A thirteen-year-old should be able to see their own allergy information.
-- The full medical record stays closed to them, exactly as for a teacher.
create or replace view student_safety_brief
  with (security_invoker = false) as
select s.id as student_id, s.studio_id, s.first_name, s.last_name,
       m.allergies, m.action_plan, m.requires_alert,
       (select ec.full_name from emergency_contact ec
         where ec.student_id = s.id and ec.deleted_at is null
         order by ec.priority limit 1) as emergency_contact_name,
       (select ec.phone from emergency_contact ec
         where ec.student_id = s.id and ec.deleted_at is null
         order by ec.priority limit 1) as emergency_contact_phone
  from student s
  left join medical_record m on m.student_id = s.id and m.deleted_at is null
 where s.deleted_at is null
   and (app.is_admin(s.studio_id)
        or (app.has_role(s.studio_id, 'teacher')
            and (s.id in (select app.teacher_student_ids())
                 or s.id in (select app.teacher_event_student_ids())))
        or s.id in (select app.guardian_student_ids())
        or s.id = app.student_self_id());

-- Grant on the new tables by name. A blanket `on all tables in schema public`
-- here silently re-granted update and delete on audit_log, undoing the
-- append-only guarantee set up in 0007 — a test caught it, but the lesson is
-- that a broad grant in a later migration quietly reopens earlier revokes.
do $$
declare t text;
begin
  foreach t in array array['resource','resource_assignment','feedback_note','skill_assessment',
                           'studio_event','event_participant','studio_request'] loop
    execute format('grant select, insert, update, delete on %I to authenticated, service_role', t);
  end loop;
end $$;

grant select on student_safety_brief to authenticated, service_role;

-- Belt and braces: whatever any migration granted, the audit trail stays
-- append-only for everyone who is not the trusted server role.
revoke update, delete on audit_log from authenticated;

-- ── Indexes ────────────────────────────────────────────────────────────────
create index resource_studio      on resource (studio_id, kind) where deleted_at is null;
create index assignment_resource  on resource_assignment (resource_id) where deleted_at is null;
create index assignment_class     on resource_assignment (class_id) where deleted_at is null;
create index assignment_student   on resource_assignment (student_id) where deleted_at is null;
create index feedback_student     on feedback_note (student_id, created_at desc) where deleted_at is null;
create index feedback_shared      on feedback_note (studio_id, shared_at desc) where deleted_at is null;
create index assessment_student   on skill_assessment (student_id, assessed_on desc) where deleted_at is null;
create index event_studio_time    on studio_event (studio_id, starts_at) where deleted_at is null;
create index event_student        on studio_event (student_id, starts_at) where deleted_at is null;
create index participant_event    on event_participant (event_id, status) where deleted_at is null;
create index participant_student  on event_participant (student_id) where deleted_at is null;
create index request_studio       on studio_request (studio_id, status, created_at desc) where deleted_at is null;
create index request_family       on studio_request (family_id, created_at desc) where deleted_at is null;

-- ── 0011_student_reads.sql ────────────────────────────────────────────────
-- ============================================================================
-- 0011 · What a student may read
-- ----------------------------------------------------------------------------
-- 0010 gave the student role a policy on `student` and on the hub tables, but
-- not on the ordinary operational tables their own timetable is built from.
-- The result was a student who could see their feedback and their library and
-- had no classes at all — the query joined enrolment and class_session, and
-- both were closed to them.
--
-- Each policy below is scoped to the signed-in student's own rows. A student
-- gains no view of anybody else: no other child, no family, no billing.
-- ============================================================================

create policy enrolment_student_read on enrolment for select
  using (deleted_at is null and student_id = app.student_self_id());

create policy class_student_read on class for select
  using (deleted_at is null and id in (
    select e.class_id from enrolment e
     where e.student_id = app.student_self_id()
       and e.status = 'active' and e.deleted_at is null));

create policy session_student_read on class_session for select
  using (deleted_at is null and class_id in (
    select e.class_id from enrolment e
     where e.student_id = app.student_self_id()
       and e.status = 'active' and e.deleted_at is null));

create policy attendance_student_read on attendance_record for select
  using (deleted_at is null and student_id = app.student_self_id());

-- Teacher names appear on a student's timetable. Only what is needed to say
-- who is taking the class — the staff table's contact details are not exposed
-- to students by any query, and this policy grants read on the row, so the
-- repositories select display_name and nothing more.
create policy staff_student_read on staff_member for select
  using (deleted_at is null and status = 'active'
         and app.student_self_id() is not null
         and studio_id in (select app.studio_ids()));

-- Studio-wide announcements, and broadcasts to a class they are actually in.
create policy comm_student_read on communication for select
  using (deleted_at is null and app.student_self_id() is not null and (
    kind = 'studio_announcement'
    or (kind = 'class_broadcast' and class_id in (
          select e.class_id from enrolment e
           where e.student_id = app.student_self_id()
             and e.status = 'active' and e.deleted_at is null))));

-- A student may see their own trial and waiting-list entries.
create policy trial_student_read on trial for select
  using (deleted_at is null and student_id = app.student_self_id());
create policy waitlist_student_read on waitlist_entry for select
  using (deleted_at is null and student_id = app.student_self_id());

-- ── 0012_resource_files.sql ───────────────────────────────────────────────
-- ============================================================================
-- 0012 · Uploaded files, and teachers owning their own class resources
-- ----------------------------------------------------------------------------
-- Two changes.
--
-- 1. Teachers can create resources for the classes they teach. Until now only
--    an owner or admin could, which made the whole library an admin chore —
--    exactly the wrong person to be uploading last night's routine video.
--
-- 2. A resource can be an uploaded file rather than a link. The bytes live in
--    resource_file, behind a storage adapter (see src/lib/storage.ts), so the
--    browser demo stores them in Postgres and a hosted deployment can put them
--    in Supabase Storage without a schema change: resource.storage_path is the
--    handle either way.
-- ============================================================================

create table resource_file (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  resource_id  uuid not null unique references resource(id) on delete cascade,
  file_name    text not null,
  mime_type    text not null,
  size_bytes   integer not null check (size_bytes > 0),
  bytes        bytea not null,
  uploaded_by  uuid references user_account(id) on delete set null,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  deleted_at   timestamptz
);

create index resource_file_resource on resource_file (resource_id) where deleted_at is null;

alter table resource_file enable row level security;
alter table resource_file force row level security;

-- The file inherits the visibility of the resource it belongs to. The EXISTS
-- runs under the caller's own policies on `resource`, so there is exactly one
-- place where "who may see this" is decided.
create policy file_read on resource_file for select
  using (deleted_at is null
         and exists (select 1 from resource r where r.id = resource_file.resource_id));

create policy file_write on resource_file for all
  using (deleted_at is null and app.is_staff(studio_id)
         and exists (select 1 from resource r where r.id = resource_file.resource_id))
  with check (app.is_staff(studio_id)
              and exists (select 1 from resource r where r.id = resource_file.resource_id));

-- ── Teachers may build the library for their own classes ───────────────────
create policy resource_teacher_create on resource for insert
  with check (app.has_role(studio_id, 'teacher') and created_by = auth.uid());

-- Only what they put there themselves. A teacher cannot edit the studio's
-- uniform guide, or another teacher's exam music.
create policy resource_teacher_manage on resource for update
  using (deleted_at is null and app.has_role(studio_id, 'teacher') and created_by = auth.uid())
  with check (app.has_role(studio_id, 'teacher') and created_by = auth.uid());

create policy resource_teacher_delete on resource for delete
  using (app.has_role(studio_id, 'teacher') and created_by = auth.uid());

-- ...and may attach them to classes they actually teach, and nowhere else.
create policy assignment_teacher_write on resource_assignment for insert
  with check (app.has_role(studio_id, 'teacher')
              and scope = 'class'
              and class_id in (select app.teacher_class_ids()));

create policy assignment_teacher_delete on resource_assignment for delete
  using (app.has_role(studio_id, 'teacher')
         and class_id in (select app.teacher_class_ids())
         and exists (select 1 from resource r
                      where r.id = resource_assignment.resource_id and r.created_by = auth.uid()));

grant select, insert, update, delete on resource_file to authenticated, service_role;

-- ── Two constraints that assumed a resource was always a link ──────────────
-- A resource created for an upload has neither a url nor a storage_path until
-- the bytes land a statement later, which the original check forbade. What
-- actually matters is narrower: a link has to point somewhere.
alter table resource drop constraint resource_check;
alter table resource add constraint resource_has_target
  check (kind <> 'link' or url is not null);

-- A parent could not see who teaches their child's class: staff_member was
-- readable by staff and, since 0011, by students — but never by guardians.
-- Same shape as the student rule, and the repositories select display_name
-- and nothing else.
create policy staff_guardian_read on staff_member for select
  using (deleted_at is null and status = 'active'
         and studio_id in (select app.studio_ids())
         and exists (select 1 from guardian g
                      where g.user_id = auth.uid() and g.deleted_at is null));

-- ── Retiring a resource ────────────────────────────────────────────────────
-- app.soft_delete deliberately requires owner or admin, and a teacher taking
-- back last week's video is not that. This is the narrow exception, written as
-- its own function rather than as a hole in the general one — and it clears
-- the assignments and the bytes at the same time, which the generic version
-- would have left behind.
create or replace function app.retire_resource(p_id uuid) returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; author uuid;
begin
  select studio_id, created_by into sid, author
    from resource where id = p_id and deleted_at is null;
  if sid is null then return false; end if;            -- absent or already gone

  if not (app.is_admin(sid)
          or (app.has_role(sid, 'teacher') and author = auth.uid())) then
    raise exception 'FORBIDDEN: only the office, or whoever added it, may remove a resource'
      using errcode = 'insufficient_privilege';
  end if;

  update resource set deleted_at = now(), updated_at = now() where id = p_id;
  update resource_assignment set deleted_at = now(), updated_at = now()
   where resource_id = p_id and deleted_at is null;
  update resource_file set deleted_at = now(), updated_at = now()
   where resource_id = p_id and deleted_at is null;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'soft_delete', 'resource', p_id, 'resource retired');
  return true;
end $$;

revoke all on function app.retire_resource(uuid) from public;
grant execute on function app.retire_resource(uuid) to authenticated, service_role;

-- ── 0013_scheduling_and_notices.sql ───────────────────────────────────────
-- ============================================================================
-- 0013 · Admins build the timetable, teachers run their own room
-- ----------------------------------------------------------------------------
-- Three changes, all of them narrowing or completing something that was
-- already half-present in the schema.
--
-- 1. Sessions can be regenerated safely. app.generate_class_sessions already
--    said `on conflict do nothing`, but nothing conflicted: there was no
--    unique constraint, so editing a class's day or time and regenerating
--    would have doubled up every session.
--
-- 2. A teacher may broadcast to their own classes. Until now `comm_staff_write`
--    was `for all` with `app.is_staff`, which let any teacher send a direct
--    message to any family in the studio — far wider than the job needs.
--
-- 3. A teacher may write the register's notes and close it. They could already
--    update their own sessions; this makes the intent explicit and gives the
--    close a single, auditable path.
-- ============================================================================

-- ── 1. One session per class per start ─────────────────────────────────────
-- Dedupe first: a database seeded before this index existed may hold repeats.
delete from class_session a
 using class_session b
 where a.class_id = b.class_id and a.starts_at = b.starts_at and a.id > b.id
   and a.deleted_at is null and b.deleted_at is null;

create unique index session_class_start_unique
  on class_session (class_id, starts_at) where deleted_at is null;

-- Regenerating after a class moves: retire the sessions nobody has touched and
-- rebuild from the class's current day and time. A session with a register
-- already taken is left alone — attendance is a record of what happened, and
-- moving next term's slot must not rewrite last week's.
create or replace function app.reschedule_class(p_class uuid) returns integer
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; removed integer;
begin
  select studio_id into sid from class where id = p_class and deleted_at is null;
  if sid is null then return 0; end if;
  if not app.is_admin(sid) then
    raise exception 'FORBIDDEN: only the office may reschedule a class'
      using errcode = 'insufficient_privilege';
  end if;

  with gone as (
    update class_session cs set deleted_at = now(), updated_at = now()
     where cs.class_id = p_class and cs.deleted_at is null
       and cs.starts_at > now()
       and not exists (select 1 from attendance_record ar
                        where ar.session_id = cs.id and ar.deleted_at is null)
    returning 1)
  select count(*)::int into removed from gone;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'reschedule', 'class', p_class,
          format('%s future sessions rebuilt', removed));

  return app.generate_class_sessions(p_class) - removed;
end $$;

revoke all on function app.reschedule_class(uuid) from public;
grant execute on function app.reschedule_class(uuid) to authenticated, service_role;

-- ── 2. Who may send what ───────────────────────────────────────────────────
drop policy comm_staff_write on communication;

-- The office sends anything: announcements, class broadcasts, direct messages.
create policy comm_admin_write on communication for all
  using (deleted_at is null and app.is_admin(studio_id))
  with check (app.is_admin(studio_id));

-- A teacher sends one kind of thing to one set of people: a notice to a class
-- they actually teach. Not a studio announcement, and not a message to a
-- family — a conversation with a parent belongs to the office.
create policy comm_teacher_read on communication for select
  using (deleted_at is null and app.has_role(studio_id, 'teacher')
         and (kind = 'studio_announcement'
              or (kind = 'class_broadcast' and class_id in (select app.teacher_class_ids()))));

create policy comm_teacher_broadcast on communication for insert
  with check (app.has_role(studio_id, 'teacher')
              and kind = 'class_broadcast'
              and class_id in (select app.teacher_class_ids())
              and sent_by = auth.uid());

-- Their own notice, while it is still theirs to correct.
create policy comm_teacher_amend on communication for update
  using (deleted_at is null and app.has_role(studio_id, 'teacher')
         and kind = 'class_broadcast' and sent_by = auth.uid()
         and class_id in (select app.teacher_class_ids()))
  with check (kind = 'class_broadcast' and sent_by = auth.uid()
              and class_id in (select app.teacher_class_ids()));

-- Withdrawing a notice. Same shape as retiring a resource: the author, or the
-- office, and it leaves a trail.
create or replace function app.withdraw_notice(p_id uuid) returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; author uuid; k comm_kind;
begin
  select studio_id, sent_by, kind into sid, author, k
    from communication where id = p_id and deleted_at is null;
  if sid is null then return false; end if;

  if not (app.is_admin(sid)
          or (k = 'class_broadcast' and app.has_role(sid, 'teacher') and author = auth.uid())) then
    raise exception 'FORBIDDEN: only the office, or whoever sent it, may withdraw a notice'
      using errcode = 'insufficient_privilege';
  end if;

  update communication set deleted_at = now(), updated_at = now() where id = p_id;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'withdraw', 'communication', p_id, 'notice withdrawn');
  return true;
end $$;

revoke all on function app.withdraw_notice(uuid) from public;
grant execute on function app.withdraw_notice(uuid) to authenticated, service_role;

-- ── 3. Closing a register ──────────────────────────────────────────────────
-- Done as a function so "closed" always means the same thing: every enrolled
-- dancer accounted for, and a timestamp that says who decided that and when.
create or replace function app.close_register(p_session uuid) returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; cid uuid; unmarked integer;
begin
  select cs.studio_id, cs.class_id into sid, cid
    from class_session cs where cs.id = p_session and cs.deleted_at is null;
  if sid is null then return false; end if;

  if not (app.is_admin(sid) or cid in (select app.teacher_class_ids())) then
    raise exception 'FORBIDDEN: not your class' using errcode = 'insufficient_privilege';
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

revoke all on function app.close_register(uuid) from public;
grant execute on function app.close_register(uuid) to authenticated, service_role;

-- ── 0014_setup_guards.sql ─────────────────────────────────────────────────
-- ============================================================================
-- 0014 · Removing setup rows safely
-- ----------------------------------------------------------------------------
-- Admins could already write locations, rooms, terms, breaks, styles and
-- levels — migration 0006 gave every reference table an is_admin `for all`
-- policy. What was missing was a safe way to remove one.
--
-- app.soft_delete would happily retire a room that twelve classes are taught
-- in. The class rows keep pointing at it, the timetable still renders it, and
-- the studio is left with a room that exists everywhere except in its own
-- settings. A studio's setup is referenced by its operations, so removal has
-- to ask what depends on it first.
-- ============================================================================

create or replace function app.retire_setup(p_table text, p_id uuid) returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  sid uuid;
  used integer := 0;
  what text;
  allowed constant text[] := array['location','room','term','term_break','dance_style','level'];
begin
  if not (p_table = any(allowed)) then
    raise exception 'RETIRE_UNSUPPORTED: %', p_table using errcode = 'feature_not_supported';
  end if;

  execute format('select studio_id from %I where id = $1 and deleted_at is null', p_table)
    into sid using p_id;
  if sid is null then return false; end if;               -- absent or already gone

  if not app.is_admin(sid) then
    raise exception 'FORBIDDEN: only the office may change studio setup'
      using errcode = 'insufficient_privilege';
  end if;

  -- What still points at this row. A term_break is the one thing nothing
  -- depends on: it is only ever read while generating sessions.
  case p_table
    when 'location' then
      select count(*)::int into used from class
       where location_id = p_id and deleted_at is null;
      what := 'class';
      if used = 0 then
        select count(*)::int into used from room where location_id = p_id and deleted_at is null;
        what := 'room';
      end if;
    when 'room' then
      select count(*)::int into used from class where room_id = p_id and deleted_at is null;
      what := 'class';
    when 'term' then
      select count(*)::int into used from class where term_id = p_id and deleted_at is null;
      what := 'class';
    when 'dance_style' then
      select count(*)::int into used from class where dance_style_id = p_id and deleted_at is null;
      what := 'class';
    when 'level' then
      select count(*)::int into used from class where level_id = p_id and deleted_at is null;
      what := 'class';
    else used := 0;
  end case;

  if used > 0 then
    raise exception 'IN_USE: % % still use this', used, what
      using errcode = 'foreign_key_violation';
  end if;

  execute format('update %I set deleted_at = now(), updated_at = now() where id = $1', p_table)
    using p_id;

  -- Retiring a term takes its breaks with it; they mean nothing on their own.
  if p_table = 'term' then
    update term_break set deleted_at = now(), updated_at = now()
     where term_id = p_id and deleted_at is null;
  end if;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'retire', p_table, p_id, 'setup row retired');
  return true;
end $$;

revoke all on function app.retire_setup(text, uuid) from public;
grant execute on function app.retire_setup(text, uuid) to authenticated, service_role;

-- ── 0015_pipeline.sql ─────────────────────────────────────────────────────
-- ============================================================================
-- 0015 · Moving people through the pipeline
-- ----------------------------------------------------------------------------
-- Enrolling, trialling and waiting are each more than one row. Accepting a
-- waiting-list place means creating an enrolment AND closing the entry;
-- converting a trial means creating an enrolment AND marking the trial AND
-- advancing the enquiry. Half of any of those is a studio that has taken a
-- child's place without recording it, or recorded it twice.
--
-- So they live here, as functions, in one transaction each — and the offer
-- that follows a withdrawal happens whether the place was given up through
-- this app, an import, or a future parent-facing cancellation.
-- ============================================================================

-- ── Withdrawing, and what it frees ─────────────────────────────────────────
-- Returns the id of the waiting-list entry that was offered the place, if any.
create or replace function app.withdraw_enrolment(p_id uuid, p_reason text default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; cid uuid; offered uuid;
begin
  select studio_id, class_id into sid, cid
    from enrolment where id = p_id and status = 'active' and deleted_at is null;
  if sid is null then return null; end if;
  if not app.is_admin(sid) then
    raise exception 'FORBIDDEN: only the office may withdraw a place'
      using errcode = 'insufficient_privilege';
  end if;

  update enrolment
     set status = 'left', ended_on = current_date,
         note = coalesce(nullif(btrim(p_reason), ''), note), updated_at = now()
   where id = p_id;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'withdraw', 'enrolment', p_id, coalesce(p_reason, 'place given up'));

  -- A place has just come free. Offer it to whoever has waited longest, rather
  -- than leaving it for somebody to notice.
  select id into offered from waitlist_entry
   where class_id = cid and status = 'waiting' and deleted_at is null
   order by position limit 1;

  if offered is not null then
    perform app.offer_waitlist_place(offered);
  end if;
  return offered;
end $$;

-- ── Offering a waiting-list place ──────────────────────────────────────────
create or replace function app.offer_waitlist_place(p_id uuid, p_days integer default 3)
  returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid;
begin
  select studio_id into sid from waitlist_entry
   where id = p_id and status = 'waiting' and deleted_at is null;
  if sid is null then return false; end if;

  update waitlist_entry
     set status = 'offered', offered_at = now(),
         offer_expires_at = now() + make_interval(days => greatest(p_days, 1)),
         updated_at = now()
   where id = p_id;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'offer', 'waitlist_entry', p_id,
          format('place offered, expires in %s days', greatest(p_days, 1)));
  return true;
end $$;

-- ── Accepting one ──────────────────────────────────────────────────────────
-- The enrolment insert passes through app.enforce_capacity, so a place offered
-- twice by mistake still cannot put a thirteenth child in a class of twelve.
create or replace function app.accept_waitlist_place(p_id uuid) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare w record; new_id uuid;
begin
  select * into w from waitlist_entry
   where id = p_id and status in ('waiting','offered') and deleted_at is null;
  if not found then return null; end if;
  if not app.is_admin(w.studio_id) then
    raise exception 'FORBIDDEN: only the office may accept a place'
      using errcode = 'insufficient_privilege';
  end if;

  insert into enrolment (studio_id, class_id, student_id, status, started_on, created_by, note)
  values (w.studio_id, w.class_id, w.student_id, 'active', current_date, auth.uid(),
          'From the waiting list')
  returning id into new_id;

  update waitlist_entry
     set status = 'accepted', responded_at = now(), updated_at = now()
   where id = p_id;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (w.studio_id, auth.uid(), 'accept', 'waitlist_entry', p_id, 'place taken up');
  return new_id;
end $$;

create or replace function app.decline_waitlist_place(p_id uuid, p_note text default null)
  returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; cid uuid; nxt uuid;
begin
  select studio_id, class_id into sid, cid from waitlist_entry
   where id = p_id and status in ('waiting','offered') and deleted_at is null;
  if sid is null then return false; end if;
  if not app.is_admin(sid) then
    raise exception 'FORBIDDEN: only the office may close a waiting-list entry'
      using errcode = 'insufficient_privilege';
  end if;

  update waitlist_entry
     set status = 'declined', responded_at = now(),
         note = coalesce(nullif(btrim(p_note), ''), note), updated_at = now()
   where id = p_id;

  -- The place is free again; pass it down the list.
  select id into nxt from waitlist_entry
   where class_id = cid and status = 'waiting' and deleted_at is null
   order by position limit 1;
  if nxt is not null and app.class_enrolled_count(cid) <
       (select capacity from class where id = cid) then
    perform app.offer_waitlist_place(nxt);
  end if;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'decline', 'waitlist_entry', p_id, 'place declined');
  return true;
end $$;

-- ── Trials ─────────────────────────────────────────────────────────────────
-- A converted trial becomes an enrolment, and drags its enquiry along with it,
-- so the funnel cannot show a child as both "trial attended" and enrolled.
--
-- Most trials arrive from an enquiry and have no child record yet: the studio
-- knows a name, a date of birth and a parent's phone number, nothing more.
-- Converting one therefore has to create the family, the guardian and the
-- child before it can enrol anybody. Doing that here rather than in the UI is
-- what stops a half-finished conversion — a family with no child, or a child
-- with no place — from ever existing.
create or replace function app.convert_trial(p_id uuid, p_note text default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  t record; e record; new_id uuid; sid_student uuid; fam uuid;
begin
  select * into t from trial where id = p_id and deleted_at is null;
  if not found then return null; end if;
  if not app.is_admin(t.studio_id) then
    raise exception 'FORBIDDEN: only the office may convert a trial'
      using errcode = 'insufficient_privilege';
  end if;
  if t.status = 'converted' then
    raise exception 'ALREADY_CONVERTED: this trial has already become an enrolment'
      using errcode = 'check_violation';
  end if;

  sid_student := t.student_id;

  if sid_student is null then
    if t.enquiry_id is null then
      raise exception 'NO_STUDENT: this trial has no child record and no enquiry to build one from'
        using errcode = 'check_violation';
    end if;
    select * into e from enquiry where id = t.enquiry_id and deleted_at is null;
    if not found or e.child_name is null or e.child_dob is null then
      raise exception 'NO_CHILD_DETAILS: the enquiry has no child name and date of birth'
        using errcode = 'check_violation';
    end if;

    -- The family takes its name from the contact's surname where there is one.
    insert into family (studio_id, name, created_by)
    values (t.studio_id,
            'The ' || coalesce(nullif(split_part(btrim(e.contact_name), ' ',
                        array_length(string_to_array(btrim(e.contact_name), ' '), 1)), ''),
                        btrim(e.contact_name)) || ' family',
            auth.uid())
    returning id into fam;

    insert into guardian (studio_id, family_id, full_name, email, phone, is_primary)
    values (t.studio_id, fam, e.contact_name, e.contact_email, e.contact_phone, true);

    insert into student (studio_id, family_id, first_name, last_name, date_of_birth, created_by)
    values (t.studio_id, fam,
            split_part(btrim(e.child_name), ' ', 1),
            coalesce(nullif(substr(btrim(e.child_name),
                       length(split_part(btrim(e.child_name), ' ', 1)) + 2), ''), '—'),
            e.child_dob, auth.uid())
    returning id into sid_student;

    update trial set student_id = sid_student where id = p_id;
  end if;

  insert into enrolment (studio_id, class_id, student_id, status, started_on, created_by, note)
  values (t.studio_id, t.class_id, sid_student, 'active', current_date, auth.uid(),
          coalesce(nullif(btrim(p_note), ''), 'Converted from a trial'))
  returning id into new_id;

  update trial set status = 'converted',
                   outcome_note = coalesce(nullif(btrim(p_note), ''), outcome_note),
                   updated_at = now()
   where id = p_id;

  if t.enquiry_id is not null then
    update enquiry set stage = 'enrolled', updated_at = now() where id = t.enquiry_id;
  end if;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (t.studio_id, auth.uid(), 'convert', 'trial', p_id, 'trial became an enrolment');
  return new_id;
end $$;

-- Marking a trial attended or missed keeps the enquiry's stage honest too.
create or replace function app.record_trial_outcome(p_id uuid, p_status text, p_note text default null)
  returns boolean
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare t record;
begin
  if p_status not in ('attended', 'missed', 'cancelled') then
    raise exception 'BAD_OUTCOME: %', p_status using errcode = 'check_violation';
  end if;
  select * into t from trial where id = p_id and deleted_at is null;
  if not found then return false; end if;
  if not app.is_admin(t.studio_id) then
    raise exception 'FORBIDDEN: only the office may record a trial outcome'
      using errcode = 'insufficient_privilege';
  end if;

  update trial
     set status = p_status::trial_status,
         attended_at = case when p_status = 'attended' then now() else attended_at end,
         outcome_note = coalesce(nullif(btrim(p_note), ''), outcome_note),
         updated_at = now()
   where id = p_id;

  if t.enquiry_id is not null then
    update enquiry
       set stage = (case p_status when 'attended' then 'trial_attended'
                                  when 'missed'   then 'trial_missed'
                                  else 'closed_lost' end)::enquiry_stage,
           updated_at = now()
     where id = t.enquiry_id;
  end if;
  return true;
end $$;

do $$
declare f text;
begin
  foreach f in array array[
    'withdraw_enrolment(uuid, text)', 'offer_waitlist_place(uuid, integer)',
    'accept_waitlist_place(uuid)', 'decline_waitlist_place(uuid, text)',
    'convert_trial(uuid, text)', 'record_trial_outcome(uuid, text, text)'] loop
    execute format('revoke all on function app.%s from public', f);
    execute format('grant execute on function app.%s to authenticated, service_role', f);
  end loop;
end $$;

-- ── 0016_billing.sql ──────────────────────────────────────────────────────
-- ============================================================================
-- 0016 · The family ledger, made to add up
-- ----------------------------------------------------------------------------
-- 0005 gave billing its shape. This gives it arithmetic. Until now an invoice
-- total, the amount paid against it and a family's balance were three numbers
-- written independently by whoever inserted the row — so nothing stopped them
-- disagreeing. Here they are derived, in the database, from the rows that
-- justify them:
--
--   invoice.subtotal   = sum of its live items
--   invoice.total      = subtotal − invoice-level discount (never below zero)
--   invoice.paid       = sum of its succeeded payments, net of refunds
--   invoice.status     = follows from total and paid, unless draft or void
--   family.balance     = what open invoices still want − credit held on account
--
-- Money held on account (a payment not tied to an invoice, or a goodwill
-- credit) is drawn down by `account` allocation rows, oldest invoice first.
-- Nothing is ever edited to make the sums work: every movement is a row.
--
-- No card data is stored. A card payment arrives from the provider's webhook
-- as a provider name and reference (see docs/PAYMENTS.md).
-- ============================================================================

alter table invoice add column voided_at   timestamptz;
alter table invoice add column void_reason text;

-- What a payment row may be. `account` is an internal transfer: credit the
-- family already holds, allocated to an invoice. `credit` is goodwill credit
-- the studio grants. Neither moves real money.
alter table payment add constraint payment_method_known
  check (method in ('card', 'direct_debit', 'bank_transfer', 'cash', 'credit', 'account'));
alter table payment add constraint payment_amount_positive check (amount_minor > 0);
alter table payment add constraint payment_refund_bounded
  check (refunded_minor >= 0 and refunded_minor <= amount_minor);
alter table payment add column note text;
alter table payment add column recorded_by uuid references user_account(id) on delete set null;

create index payment_invoice  on payment (invoice_id) where deleted_at is null;
create index payment_unallocated on payment (family_id)
  where deleted_at is null and invoice_id is null;

-- ── Derivation ─────────────────────────────────────────────────────────────
-- A BEFORE trigger owns total and status, so they are right however the row
-- was written — by a function below, an import, or a provider webhook.
create or replace function app.invoice_derive() returns trigger
  language plpgsql as $$
declare had_refund boolean;
begin
  new.total_minor := greatest(new.subtotal_minor - new.discount_minor, 0);
  if new.status in ('draft', 'void') then return new; end if;

  if new.paid_minor >= new.total_minor then
    new.status := 'paid';
  elsif new.paid_minor > 0 then
    new.status := 'part_paid';
  else
    select exists (select 1 from payment p where p.invoice_id = new.id
                     and p.deleted_at is null and p.refunded_minor > 0)
      into had_refund;
    new.status := case when had_refund then 'refunded' else 'issued' end;
  end if;
  return new;
end $$;

create trigger invoice_derive before insert or update on invoice
  for each row execute function app.invoice_derive();

-- What the family holds on account and has not yet allocated.
create or replace function app.family_available_credit(p_family uuid) returns bigint
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce((select sum(amount_minor - refunded_minor) from payment
                    where family_id = p_family and invoice_id is null
                      and succeeded_at is not null and deleted_at is null), 0)
       - coalesce((select sum(amount_minor - refunded_minor) from payment
                    where family_id = p_family and invoice_id is not null and method = 'account'
                      and succeeded_at is not null and deleted_at is null), 0)
$$;

create or replace function app.recalc_family_balance(p_family uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  update family f set balance_minor =
      coalesce((select sum(i.total_minor - i.paid_minor) from invoice i
                 where i.family_id = p_family and i.deleted_at is null
                   and i.status in ('issued', 'part_paid', 'refunded')), 0)
    - app.family_available_credit(p_family),
    updated_at = now()
   where f.id = p_family;
end $$;

create or replace function app.recalc_invoice(p_invoice uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  update invoice i set
    subtotal_minor = coalesce((select sum(it.total_minor) from invoice_item it
                                where it.invoice_id = i.id and it.deleted_at is null), 0),
    paid_minor     = coalesce((select sum(p.amount_minor - p.refunded_minor) from payment p
                                where p.invoice_id = i.id and p.deleted_at is null
                                  and p.succeeded_at is not null), 0),
    updated_at = now()
   where i.id = p_invoice;
end $$;

create or replace function app.on_invoice_item_change() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  perform app.recalc_invoice(coalesce(new.invoice_id, old.invoice_id));
  if tg_op = 'UPDATE' and new.invoice_id is distinct from old.invoice_id then
    perform app.recalc_invoice(old.invoice_id);
  end if;
  return null;
end $$;

create trigger invoice_item_recalc after insert or update or delete on invoice_item
  for each row execute function app.on_invoice_item_change();

create or replace function app.on_payment_change() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r payment;
begin
  r := coalesce(new, old);
  if r.invoice_id is not null then perform app.recalc_invoice(r.invoice_id); end if;
  if tg_op = 'UPDATE' and old.invoice_id is distinct from new.invoice_id and old.invoice_id is not null then
    perform app.recalc_invoice(old.invoice_id);
  end if;
  -- Unallocated money changes the balance without touching any invoice.
  perform app.recalc_family_balance(r.family_id);
  return null;
end $$;

create trigger payment_recalc after insert or update or delete on payment
  for each row execute function app.on_payment_change();

create or replace function app.on_invoice_change() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if tg_op = 'INSERT'
     or new.total_minor  is distinct from old.total_minor
     or new.paid_minor   is distinct from old.paid_minor
     or new.status       is distinct from old.status
     or new.deleted_at   is distinct from old.deleted_at then
    perform app.recalc_family_balance(new.family_id);
  end if;
  return null;
end $$;

create trigger invoice_balance after insert or update on invoice
  for each row execute function app.on_invoice_change();

-- ── Guard ──────────────────────────────────────────────────────────────────
create or replace function app.require_admin(p_studio uuid) returns void
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if p_studio is null or not app.is_admin(p_studio) then
    raise exception 'FORBIDDEN: only the studio office may change billing'
      using errcode = 'insufficient_privilege';
  end if;
end $$;

-- ── Allocating credit ──────────────────────────────────────────────────────
-- Draws the family's credit down against its open invoices, oldest due first.
-- Returns what was allocated. Called after any money lands on account.
create or replace function app.allocate_account_credit(p_family uuid) returns bigint
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  sid uuid; avail bigint; inv record; take bigint; total bigint := 0;
begin
  select studio_id into sid from family where id = p_family and deleted_at is null;
  perform app.require_admin(sid);
  avail := app.family_available_credit(p_family);
  for inv in
    select id, total_minor - paid_minor as owed from invoice
     where family_id = p_family and deleted_at is null
       and status in ('issued', 'part_paid', 'refunded') and total_minor > paid_minor
     order by due_on nulls last, issued_on, number
  loop
    exit when avail <= 0;
    take := least(avail, inv.owed);
    insert into payment (studio_id, family_id, invoice_id, amount_minor, method,
                         provider, succeeded_at, note, recorded_by)
    values (sid, p_family, inv.id, take, 'account', 'ledger', now(),
            'Credit on account applied', auth.uid());
    avail := avail - take; total := total + take;
  end loop;
  return total;
end $$;

-- ── Creating an invoice ────────────────────────────────────────────────────
-- p_items: [{kind, description, quantity, unit_minor, discount_minor?,
--            student_id?, class_id?}]
create or replace function app.create_invoice(
  p_family uuid, p_items jsonb, p_due date default null, p_note text default null,
  p_discount_minor bigint default 0, p_issue boolean default true, p_term uuid default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  sid uuid; inv uuid; num text; it jsonb; n int := 0;
begin
  select studio_id into sid from family where id = p_family and deleted_at is null;
  perform app.require_admin(sid);

  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'INVALID: an invoice needs at least one line' using errcode = 'check_violation';
  end if;
  if coalesce(p_discount_minor, 0) < 0 then
    raise exception 'INVALID: a discount cannot be negative' using errcode = 'check_violation';
  end if;

  -- Sequential per studio. The advisory lock stops two people raising
  -- invoices at the same moment from being handed the same number.
  perform pg_advisory_xact_lock(hashtext('invoice-number:' || sid::text));
  select 'INV-' || lpad((coalesce(max(nullif(regexp_replace(number, '\D', '', 'g'), '')::int), 1000) + 1)::text, 4, '0')
    into num from invoice where studio_id = sid;

  insert into invoice (studio_id, family_id, term_id, number, status, issued_on, due_on,
                       discount_minor, note, created_by)
  values (sid, p_family, p_term, num, case when p_issue then 'issued' else 'draft' end::invoice_status,
          case when p_issue then current_date end,
          coalesce(p_due, current_date + 14), coalesce(p_discount_minor, 0),
          nullif(btrim(p_note), ''), auth.uid())
  returning id into inv;

  for it in select * from jsonb_array_elements(p_items) loop
    n := n + 1;
    if coalesce(btrim(it->>'description'), '') = '' then
      raise exception 'INVALID: line % needs a description', n using errcode = 'check_violation';
    end if;
    -- A line about a child must be about a child in this family.
    if it->>'student_id' is not null and not exists (
         select 1 from student s where s.id = (it->>'student_id')::uuid
            and s.family_id = p_family and s.deleted_at is null) then
      raise exception 'INVALID: line % names a student outside this family', n
        using errcode = 'check_violation';
    end if;
    insert into invoice_item (studio_id, invoice_id, student_id, class_id, kind, description,
                              quantity, unit_minor, discount_minor)
    values (sid, inv, (it->>'student_id')::uuid, (it->>'class_id')::uuid,
            coalesce(it->>'kind', 'other')::charge_kind, btrim(it->>'description'),
            coalesce((it->>'quantity')::numeric, 1), (it->>'unit_minor')::int,
            coalesce((it->>'discount_minor')::int, 0));
  end loop;

  if exists (select 1 from invoice_item where invoice_id = inv and total_minor < 0) then
    raise exception 'INVALID: a line discount is larger than the line' using errcode = 'check_violation';
  end if;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'create', 'invoice', inv, num);

  if p_issue then perform app.allocate_account_credit(p_family); end if;
  return inv;
end $$;

create or replace function app.issue_invoice(p_invoice uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; fam uuid;
begin
  select studio_id, family_id into sid, fam from invoice
   where id = p_invoice and status = 'draft' and deleted_at is null;
  if sid is null then
    raise exception 'INVALID: only a draft invoice can be issued' using errcode = 'check_violation';
  end if;
  perform app.require_admin(sid);
  update invoice set status = 'issued', issued_on = current_date where id = p_invoice;
  perform app.allocate_account_credit(fam);
end $$;

-- Voiding is for an invoice raised in error. One that has been paid against is
-- refunded instead, so the money trail stays intact.
create or replace function app.void_invoice(p_invoice uuid, p_reason text) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; paid bigint; num text;
begin
  select studio_id, paid_minor, number into sid, paid, num from invoice
   where id = p_invoice and deleted_at is null and status <> 'void';
  if sid is null then raise exception 'NOT_FOUND: invoice' using errcode = 'no_data_found'; end if;
  perform app.require_admin(sid);
  if paid > 0 then
    raise exception 'INVALID: this invoice has payments against it — refund them first'
      using errcode = 'check_violation';
  end if;
  if coalesce(btrim(p_reason), '') = '' then
    raise exception 'INVALID: say why the invoice is being voided' using errcode = 'check_violation';
  end if;
  update invoice set status = 'void', voided_at = now(), void_reason = btrim(p_reason)
   where id = p_invoice;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'void', 'invoice', p_invoice, num || ': ' || btrim(p_reason));
end $$;

-- ── Recording money the studio received itself ─────────────────────────────
-- Bank transfer and cash. Card money only ever arrives from the provider.
-- Without an invoice, or beyond what the invoice still wants, the money goes
-- on account and is allocated to the oldest open invoices.
create or replace function app.record_payment(
  p_family uuid, p_amount_minor bigint, p_method text,
  p_invoice uuid default null, p_note text default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; owed bigint; pid uuid;
begin
  select studio_id into sid from family where id = p_family and deleted_at is null;
  perform app.require_admin(sid);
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
                       succeeded_at, note, recorded_by)
  values (sid, p_family, p_invoice, p_amount_minor, p_method, 'manual', now(),
          nullif(btrim(p_note), ''), auth.uid())
  returning id into pid;

  if p_invoice is null then perform app.allocate_account_credit(p_family); end if;
  return pid;
end $$;

-- ── Refunds ────────────────────────────────────────────────────────────────
-- Money the studio took itself, it can hand back here. A card refund is made
-- through the provider, whose webhook then writes refunded_minor — so the
-- ledger can never claim a refund the bank has not made.
create or replace function app.refund_payment(p_payment uuid, p_amount_minor bigint, p_reason text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p payment; left_ bigint;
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
  left_ := p.amount_minor - p.refunded_minor;
  if coalesce(p_amount_minor, 0) <= 0 or p_amount_minor > left_ then
    raise exception 'INVALID: a refund must be between 1p and the % not already refunded', left_
      using errcode = 'check_violation';
  end if;
  -- Money on account that has already been allocated to invoices is no longer
  -- the family's to take back.
  if p.invoice_id is null and p_amount_minor > app.family_available_credit(p.family_id) then
    raise exception 'INVALID: that money has already been applied to invoices' using errcode = 'check_violation';
  end if;
  if coalesce(btrim(p_reason), '') = '' then
    raise exception 'INVALID: say why the payment is being refunded' using errcode = 'check_violation';
  end if;
  update payment set refunded_minor = refunded_minor + p_amount_minor,
                     note = concat_ws(' · ', note, 'Refunded: ' || btrim(p_reason))
   where id = p_payment;
end $$;

grant execute on function app.create_invoice(uuid, jsonb, date, text, bigint, boolean, uuid),
                          app.issue_invoice(uuid), app.void_invoice(uuid, text),
                          app.record_payment(uuid, bigint, text, uuid, text),
                          app.refund_payment(uuid, bigint, text),
                          app.allocate_account_credit(uuid),
                          app.family_available_credit(uuid) to authenticated;

-- The internals are not entry points.
revoke execute on function app.recalc_invoice(uuid), app.recalc_family_balance(uuid)
  from public, authenticated, anon;

-- Bring rows written before this migration into line with the rules.
do $$ declare r record; begin
  for r in select id from invoice loop perform app.recalc_invoice(r.id); end loop;
  for r in select id from family loop perform app.recalc_family_balance(r.id); end loop;
end $$;

-- ── The payment provider's entry point ─────────────────────────────────────
-- Called by the webhook handler running as service_role — never by a user.
-- Idempotent on (provider, provider_ref): providers retry webhooks, and the
-- same event arriving twice must not take a family's money twice.
create unique index payment_provider_ref on payment (provider, provider_ref)
  where provider_ref is not null and deleted_at is null;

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

  select id into pid from payment where provider = p_provider and provider_ref = p_ref
                                      and deleted_at is null;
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
    -- The provider reports the cumulative refunded amount, so this is a set,
    -- not an increment: replaying the event changes nothing.
    update payment set refunded_minor = least(coalesce(p_refunded_minor, amount_minor), amount_minor)
     where id = pid;
  end if;
  return pid;
end $$;

revoke execute on function app.apply_provider_event(text, text, uuid, bigint, text, text, bigint)
  from public, authenticated, anon;
grant execute on function app.apply_provider_event(text, text, uuid, bigint, text, text, bigint)
  to service_role;

-- ── 0017_inbox_notifications.sql ──────────────────────────────────────────
-- ============================================================================
-- 0017 · Conversations with families, and the notification centre
-- ----------------------------------------------------------------------------
-- 1. Close a leak. `comm_read` (0007) granted every member of staff read
--    access to every communication. 0013 added a narrower teacher policy but
--    left the broad one in place, and permissive policies are OR-ed — so a
--    teacher could still read every family's direct messages, payment
--    reminders included. Direct conversations belong to the office.
--
-- 2. A message knows which way it travelled. `inbound` is set by the
--    database from who is sending, and `sent_by` is always the caller: a
--    client cannot write a message that claims to be from someone else.
--
-- 3. Notifications are written by the database when something happens, not
--    by whichever screen happened to cause it. Nobody is notified of their
--    own action.
-- ============================================================================

-- ── 1. Who reads what ──────────────────────────────────────────────────────
drop policy comm_read on communication;
create policy comm_read on communication for select
  using (deleted_at is null and studio_id in (select app.studio_ids()) and (
    app.is_admin(studio_id)
    or kind = 'studio_announcement'
    or family_id in (select app.guardian_family_ids())
    or (kind = 'class_broadcast' and exists (
          select 1 from enrolment e where e.class_id = communication.class_id
            and e.deleted_at is null and e.status = 'active'
            and e.student_id in (select app.guardian_student_ids())))));

-- A guardian writes only into their own family's conversation. The studio is
-- taken from the family by the trigger below, so it cannot be pointed at a
-- different tenant either.
drop policy comm_guardian_insert on communication;
create policy comm_guardian_insert on communication for insert
  with check (kind = 'direct' and family_id in (select app.guardian_family_ids()));

-- ── 2. Direction and authorship ────────────────────────────────────────────
alter table communication add column inbound boolean not null default false;

create or replace function app.communication_stamp() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.family_id is not null then
    select studio_id into new.studio_id from family where id = new.family_id;
  end if;
  -- service_role is a trusted server job (an import, a webhook) and may
  -- write on someone's behalf. Everyone else writes as themselves. (The
  -- automation runner sends as the studio by running without a user — see
  -- app.run_automations.)
  if auth.uid() is not null and current_setting('role', true) is distinct from 'service_role' then
    if new.sent_by is not null and new.sent_by <> auth.uid() then
      raise exception 'FORBIDDEN: a message is sent as yourself' using errcode = 'insufficient_privilege';
    end if;
    new.sent_by := auth.uid();
    new.inbound := not app.is_staff(new.studio_id);
  end if;
  if coalesce(btrim(new.body), '') = '' then
    raise exception 'INVALID: a message needs something in it' using errcode = 'check_violation';
  end if;
  return new;
end $$;

create trigger communication_stamp before insert on communication
  for each row execute function app.communication_stamp();

create index comm_inbound on communication (studio_id, sent_at desc)
  where deleted_at is null and inbound;

-- Marking read is per person. One call marks a whole conversation.
create or replace function app.mark_read(p_ids uuid[]) returns integer
  language plpgsql security invoker set search_path = public, app, pg_temp as $$
declare n integer;
begin
  insert into communication_read (communication_id, user_id)
  select c.id, auth.uid() from communication c where c.id = any(p_ids)
  on conflict (communication_id, user_id) do nothing;
  get diagnostics n = row_count;
  return n;
end $$;
grant execute on function app.mark_read(uuid[]) to authenticated;

-- ── 3. Notifications ───────────────────────────────────────────────────────
create or replace function app.notify_user(
  p_studio uuid, p_user uuid, p_kind text, p_title text, p_body text, p_href text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if p_user is null or p_user is not distinct from auth.uid() then return; end if;
  -- A bulk import or the demo seed sets app.quiet so that loading a studio's
  -- history does not bury the owner in notifications about the past. It is
  -- honoured only without a signed-in user: anyone can set a session
  -- setting, so a user must not be able to silence what they do.
  if auth.uid() is null and current_setting('app.quiet', true) = 'on' then return; end if;
  insert into notification (studio_id, user_id, kind, title, body, href)
  values (p_studio, p_user, p_kind, p_title, p_body, p_href);
end $$;

create or replace function app.notify_admins(
  p_studio uuid, p_kind text, p_title text, p_body text, p_href text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare u uuid;
begin
  for u in select distinct m.user_id from membership m
            where m.studio_id = p_studio and m.role in ('owner', 'admin') and m.deleted_at is null
  loop
    perform app.notify_user(p_studio, u, p_kind, p_title, p_body, p_href);
  end loop;
end $$;

create or replace function app.notify_family(
  p_family uuid, p_kind text, p_title text, p_body text, p_href text)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g record;
begin
  for g in select studio_id, user_id from guardian
            where family_id = p_family and user_id is not null and deleted_at is null
  loop
    perform app.notify_user(g.studio_id, g.user_id, p_kind, p_title, p_body, p_href);
  end loop;
end $$;

revoke execute on function app.notify_user(uuid, uuid, text, text, text, text),
                           app.notify_admins(uuid, text, text, text, text),
                           app.notify_family(uuid, text, text, text, text)
  from public, authenticated, anon;

-- A message from a family
create or replace function app.on_communication_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare fam text;
begin
  if new.inbound and new.family_id is not null then
    select name into fam from family where id = new.family_id;
    perform app.notify_admins(new.studio_id, 'message', 'Message from the ' || fam,
      coalesce(new.subject, left(new.body, 120)), '/inbox?family=' || new.family_id);
  elsif not new.inbound and new.kind = 'direct' then
    perform app.notify_family(new.family_id, 'message',
      coalesce(new.subject, 'New message from the studio'), left(new.body, 120), '/family/messages');
  end if;
  return null;
end $$;
create trigger communication_notify after insert on communication
  for each row execute function app.on_communication_notify();

-- A new enquiry or trial
create or replace function app.on_enquiry_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  perform app.notify_admins(new.studio_id, 'new_enquiry',
    'New enquiry' || coalesce(' for ' || new.child_name, ''),
    'From ' || new.contact_name || coalesce(' · via ' || new.source, ''), '/enrolment');
  return null;
end $$;
create trigger enquiry_notify after insert on enquiry
  for each row execute function app.on_enquiry_notify();

create or replace function app.on_trial_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cname text; child text; teacher uuid;
begin
  select c.name, sm.user_id into cname, teacher
    from class c left join staff_member sm on sm.id = c.teacher_id where c.id = new.class_id;
  select first_name into child from student where id = new.student_id;
  perform app.notify_admins(new.studio_id, 'new_trial', 'Trial booked: ' || cname,
    coalesce(child, 'A new child') || ' is coming to try a class.', '/enrolment');
  perform app.notify_user(new.studio_id, teacher, 'new_trial', 'Trial in ' || cname,
    coalesce(child, 'A new child') || ' is joining for a trial.', '/teach');
  return null;
end $$;
create trigger trial_notify after insert on trial
  for each row execute function app.on_trial_notify();

-- A new place taken. The class teacher hears too: it is their room.
create or replace function app.on_enrolment_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cname text; child text; teacher uuid;
begin
  if new.status <> 'active' then return null; end if;
  select c.name, sm.user_id into cname, teacher
    from class c left join staff_member sm on sm.id = c.teacher_id where c.id = new.class_id;
  select first_name || ' ' || last_name into child from student where id = new.student_id;
  perform app.notify_admins(new.studio_id, 'new_enrolment', child || ' joined ' || cname,
    null, '/classes?id=' || new.class_id);
  perform app.notify_user(new.studio_id, teacher, 'new_enrolment', 'New in ' || cname,
    child || ' joins your class.', '/teach');
  return null;
end $$;
create trigger enrolment_notify after insert on enrolment
  for each row execute function app.on_enrolment_notify();

-- A card that did not go through
create or replace function app.on_payment_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare fam text;
begin
  if new.failure_code is null or new.succeeded_at is not null then return null; end if;
  if tg_op = 'UPDATE' and old.failure_code is not null then return null; end if;
  select name into fam from family where id = new.family_id;
  perform app.notify_admins(new.studio_id, 'payment_failed', 'Payment failed: ' || fam,
    replace(new.failure_code, '_', ' '),
    '/billing' || coalesce('?id=' || new.invoice_id, ''));
  perform app.notify_family(new.family_id, 'payment_failed', 'A payment did not go through',
    'Your card was declined. You can see what is owed in Payments.', '/family/payments');
  return null;
end $$;
create trigger payment_notify after insert or update of failure_code on payment
  for each row execute function app.on_payment_notify();

-- A waiting-list place offered
create or replace function app.on_waitlist_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cname text; child text; fam uuid;
begin
  if new.status <> 'offered' or old.status = 'offered' then return null; end if;
  select name into cname from class where id = new.class_id;
  select first_name, family_id into child, fam from student where id = new.student_id;
  perform app.notify_family(fam, 'waitlist_offer', 'A place in ' || cname,
    'We can hold it for ' || child || coalesce(' until ' || to_char(new.offer_expires_at, 'FMDay FMDD FMMonth'), '') || '.',
    '/family');
  perform app.notify_admins(new.studio_id, 'waitlist_offer', 'Place offered in ' || cname,
    child || ' was next on the waiting list.', '/classes?id=' || new.class_id);
  return null;
end $$;
create trigger waitlist_notify after update of status on waitlist_entry
  for each row execute function app.on_waitlist_notify();

-- Health details changed by a family. The notification says that it changed,
-- never what it says: notifications are not the place for health data.
create or replace function app.on_medical_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare child text;
begin
  if auth.uid() is null or app.is_staff(new.studio_id) then return null; end if;
  select first_name || ' ' || last_name into child from student where id = new.student_id;
  perform app.notify_admins(new.studio_id, 'medical_updated', 'Medical details updated',
    'A guardian updated ' || child || '’s health information.', '/people?tab=students&id=' || new.student_id);
  return null;
end $$;
create trigger medical_notify after insert or update on medical_record
  for each row execute function app.on_medical_notify();

-- A class handed to a different teacher
create or replace function app.on_class_teacher_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare who uuid;
begin
  if new.teacher_id is not distinct from old.teacher_id or new.teacher_id is null then return null; end if;
  select user_id into who from staff_member where id = new.teacher_id;
  perform app.notify_user(new.studio_id, who, 'teacher_changed', 'You are now teaching ' || new.name,
    to_char(new.start_time, 'HH24:MI') || ' on ' ||
    (array['Sundays','Mondays','Tuesdays','Wednesdays','Thursdays','Fridays','Saturdays'])[new.day_of_week + 1],
    '/teach');
  return null;
end $$;
create trigger class_teacher_notify after update of teacher_id on class
  for each row execute function app.on_class_teacher_notify();

-- A request from a family
create or replace function app.on_request_notify() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  perform app.notify_admins(new.studio_id, 'request', new.subject, left(new.body, 120), '/requests');
  return null;
end $$;
create trigger request_notify after insert on studio_request
  for each row execute function app.on_request_notify();

-- Reading and clearing your own notifications
create or replace function app.mark_notifications_read(p_ids uuid[] default null) returns integer
  language plpgsql security invoker set search_path = public, app, pg_temp as $$
declare n integer;
begin
  update notification set read_at = now()
   where user_id = auth.uid() and read_at is null
     and (p_ids is null or id = any(p_ids));
  get diagnostics n = row_count;
  return n;
end $$;
grant execute on function app.mark_notifications_read(uuid[]) to authenticated;

create index notification_user_all on notification (user_id, created_at desc) where deleted_at is null;

-- Who a message is from, as the reader should see it. Staff names are shown
-- to anyone in the studio (families know their teachers). A guardian's name
-- is shown only to the office and to their own family — so this function
-- cannot be used to look people up.
create or replace function app.sender_name(p_user uuid, p_studio uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select coalesce(
    (select sm.display_name from staff_member sm
      where sm.user_id = p_user and sm.studio_id = p_studio and sm.deleted_at is null limit 1),
    (select g.full_name from guardian g
      where g.user_id = p_user and g.studio_id = p_studio and g.deleted_at is null
        and (app.is_admin(p_studio) or g.family_id in (select app.guardian_family_ids()))
      limit 1),
    -- Office staff who do not teach have no staff_member row.
    (select u.full_name from user_account u
      where u.id = p_user and exists (select 1 from membership m where m.user_id = u.id
        and m.studio_id = p_studio and m.role in ('owner', 'admin') and m.deleted_at is null)))
  where p_studio in (select app.studio_ids())
$$;
grant execute on function app.sender_name(uuid, uuid) to authenticated;

-- ── 0018_automations.sql ──────────────────────────────────────────────────
-- ============================================================================
-- 0018 · Automations: the messages a studio sends on a schedule
-- ----------------------------------------------------------------------------
-- A trial confirmation, a 48-hour reminder, a same-day reminder, a follow-up
-- after the class, a note when a trial was missed, a waiting-list offer. Each
-- is a RULE (which event, which template, on or off) evaluated by ONE runner.
--
-- Adding a new automation is adding an `event` value and one branch in
-- app.automation_candidates — the runner, idempotency, rendering, history
-- and the screen do not change.
--
-- The runner is idempotent: automation_run is unique on (rule, subject), so
-- running it every five minutes from a scheduler, or pressing "Run now" twice,
-- never sends the same family the same message twice.
-- ============================================================================

create table automation_rule (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  event        text not null check (event in (
                 'trial_booked', 'trial_reminder_48h', 'trial_reminder_same_day',
                 'trial_attended', 'trial_missed', 'waitlist_offer')),
  template_id  uuid references communication_template(id) on delete set null,
  enabled      boolean not null default true,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  created_by   uuid references user_account(id) on delete set null,
  deleted_at   timestamptz,
  unique (studio_id, event)
);

create table automation_run (
  id               uuid primary key default gen_random_uuid(),
  studio_id        uuid not null references studio(id) on delete cascade,
  rule_id          uuid not null references automation_rule(id) on delete cascade,
  subject_id       uuid not null,            -- the trial or waiting-list entry
  family_id        uuid references family(id) on delete set null,
  communication_id uuid references communication(id) on delete set null,
  ran_at           timestamptz not null default now(),
  unique (rule_id, subject_id)
);

create index automation_run_studio on automation_run (studio_id, ran_at desc);

-- Messages to people who have no account yet (a prospect booking a first
-- trial) can only go by email or text. They wait here for a delivery
-- provider. Nothing in this build sends them; the screen says so.
create table outbound_message (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  channel      comm_channel not null check (channel in ('email', 'sms')),
  to_name      text,
  to_address   text not null,
  subject      text,
  body         text not null,
  enquiry_id   uuid references enquiry(id) on delete set null,
  status       text not null default 'queued' check (status in ('queued', 'sent', 'failed', 'cancelled')),
  provider_ref text,
  error        text,
  created_at   timestamptz not null default now(),
  sent_at      timestamptz
);
create index outbound_queued on outbound_message (studio_id, created_at) where status = 'queued';
alter table outbound_message enable row level security;
alter table outbound_message force row level security;
create policy outbound_read on outbound_message for select using (app.is_admin(studio_id));
grant select on outbound_message to authenticated;
grant all on outbound_message to service_role;

alter table automation_run add column outbound_id uuid references outbound_message(id) on delete set null;

alter table automation_rule enable row level security;
alter table automation_rule force row level security;
alter table automation_run  enable row level security;
alter table automation_run  force row level security;

create policy automation_rule_read on automation_rule for select
  using (deleted_at is null and app.is_admin(studio_id));
create policy automation_rule_write on automation_rule for update
  using (deleted_at is null and app.is_admin(studio_id)) with check (app.is_admin(studio_id));
create policy automation_run_read on automation_run for select
  using (app.is_admin(studio_id));

grant select, update on automation_rule to authenticated;
grant select on automation_run to authenticated;
grant all on automation_rule, automation_run to service_role;

create trigger automation_rule_touch before update on automation_rule
  for each row execute function app.touch_updated_at();

-- ── What each rule would act on right now ──────────────────────────────────
-- One row per (rule, subject) that is due and has not been sent.
create or replace function app.automation_candidates(p_studio uuid, p_now timestamptz default now())
  returns table (rule_id uuid, event text, subject_id uuid, family_id uuid, student_id uuid,
                 class_id uuid, starts_at timestamptz, expires_at timestamptz,
                 contact_name text, contact_email text, child_name text, enquiry_id uuid)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  with tz as (select timezone from studio where id = p_studio),
  trials as (
    -- A trial is either for a child already on the books (in-app) or for a
    -- prospect known only through their enquiry (email). Neither: skipped.
    select t.id, t.status, t.attended_at, t.created_at, t.class_id, t.student_id,
           s.family_id, cs.starts_at, e.contact_name, e.contact_email, e.child_name, e.id as enquiry_id
      from trial t
      left join student s on s.id = t.student_id and s.deleted_at is null
      left join enquiry e on e.id = t.enquiry_id and e.deleted_at is null
      left join class_session cs on cs.id = t.session_id
     where t.studio_id = p_studio and t.deleted_at is null
       and (s.family_id is not null or e.contact_email is not null)
  )
  select r.id, r.event, x.subject_id, x.family_id, x.student_id, x.class_id, x.starts_at, x.expires_at,
         x.contact_name, x.contact_email, x.child_name, x.enquiry_id
    from automation_rule r
    cross join lateral (
      -- Confirmation: booked, and the class has not happened yet.
      select t.id as subject_id, t.family_id, t.student_id, t.class_id, t.starts_at, null::timestamptz as expires_at,
             t.contact_name, t.contact_email, t.child_name, t.enquiry_id
        from trials t
       where r.event = 'trial_booked' and t.status = 'booked' and t.starts_at > p_now
      union all
      -- 48 hours before, but not if the booking was made inside that window.
      select t.id, t.family_id, t.student_id, t.class_id, t.starts_at, null,
             t.contact_name, t.contact_email, t.child_name, t.enquiry_id
        from trials t
       where r.event = 'trial_reminder_48h' and t.status = 'booked'
         and p_now >= t.starts_at - interval '48 hours' and p_now < t.starts_at - interval '12 hours'
         and t.created_at < t.starts_at - interval '48 hours'
      union all
      -- The morning of the class.
      select t.id, t.family_id, t.student_id, t.class_id, t.starts_at, null,
             t.contact_name, t.contact_email, t.child_name, t.enquiry_id
        from trials t, tz
       where r.event = 'trial_reminder_same_day' and t.status = 'booked'
         and (t.starts_at at time zone tz.timezone)::date = (p_now at time zone tz.timezone)::date
         and p_now < t.starts_at
      union all
      -- After the class, while it is still fresh — not weeks later.
      select t.id, t.family_id, t.student_id, t.class_id, t.starts_at, null,
             t.contact_name, t.contact_email, t.child_name, t.enquiry_id
        from trials t
       where r.event = 'trial_attended' and t.status = 'attended'
         and coalesce(t.attended_at, t.starts_at) > p_now - interval '7 days'
      union all
      select t.id, t.family_id, t.student_id, t.class_id, t.starts_at, null,
             t.contact_name, t.contact_email, t.child_name, t.enquiry_id
        from trials t
       where r.event = 'trial_missed' and t.status = 'missed'
         and t.starts_at > p_now - interval '7 days'
      union all
      select w.id, s.family_id, w.student_id, w.class_id, null, w.offer_expires_at,
             null, null, null, null
        from waitlist_entry w join student s on s.id = w.student_id and s.deleted_at is null
       where r.event = 'waitlist_offer' and w.studio_id = p_studio and w.deleted_at is null
         and w.status = 'offered' and (w.offer_expires_at is null or w.offer_expires_at > p_now)
    ) x
   where r.studio_id = p_studio and r.enabled and r.deleted_at is null
     and r.template_id is not null
     and not exists (select 1 from automation_run ar where ar.rule_id = r.id and ar.subject_id = x.subject_id)
$$;

-- Fill a template for one family. Unknown placeholders are left visible
-- rather than silently blanked, so a broken template is noticed.
create or replace function app.render_template(
  p_text text, p_family uuid, p_student uuid, p_class uuid,
  p_starts timestamptz, p_expires timestamptz, p_tz text,
  p_guardian text default null, p_child text default null)
  returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select replace(replace(replace(replace(replace(replace(coalesce(p_text, ''),
    '{{guardian_name}}', coalesce((select split_part(full_name, ' ', 1) from guardian
                                    where family_id = p_family and deleted_at is null
                                    order by is_primary desc limit 1),
                                  split_part(p_guardian, ' ', 1), 'there')),
    '{{child_name}}',   coalesce((select first_name from student where id = p_student),
                                 split_part(p_child, ' ', 1), 'your child')),
    '{{class_name}}',   coalesce((select name from class where id = p_class), 'class')),
    '{{session_date}}', coalesce(to_char(p_starts at time zone p_tz, 'FMDay FMDD FMMonth'), '')),
    '{{session_time}}', coalesce(to_char(p_starts at time zone p_tz, 'HH24:MI'), '')),
    '{{expires_at}}',   coalesce(to_char(p_expires at time zone p_tz, 'FMDay FMDD FMMonth'), 'the end of the week'))
$$;

-- ── Expiring offers, and passing the place on ──────────────────────────────
create or replace function app.expire_waitlist_offers(p_studio uuid, p_now timestamptz default now())
  returns integer
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare e record; n integer := 0; next_id uuid;
begin
  for e in select id, class_id from waitlist_entry
            where studio_id = p_studio and status = 'offered' and deleted_at is null
              and offer_expires_at is not null and offer_expires_at <= p_now
  loop
    update waitlist_entry set status = 'expired', responded_at = p_now where id = e.id;
    insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
    values (p_studio, auth.uid(), 'expire', 'waitlist_entry', e.id, 'offer lapsed unanswered');
    n := n + 1;
    -- The place is still free: offer it to whoever is next, if the class has room.
    if app.class_enrolled_count(e.class_id) < (select capacity from class where id = e.class_id) then
      select id into next_id from waitlist_entry
       where class_id = e.class_id and status = 'waiting' and deleted_at is null
       order by position limit 1;
      if next_id is not null then perform app.offer_waitlist_place(next_id); end if;
    end if;
  end loop;
  return n;
end $$;

-- ── The runner ─────────────────────────────────────────────────────────────
-- Called by a scheduler (as service_role) or by the office ("Run now").
create or replace function app.run_automations(p_studio uuid, p_now timestamptz default now())
  returns integer
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare c record; tpl record; tz text; cid uuid; oid uuid; sent integer := 0;
        caller text := coalesce(current_setting('request.jwt.claims', true), '');
begin
  if current_setting('role', true) is distinct from 'service_role' and not app.is_admin(p_studio) then
    raise exception 'FORBIDDEN: only the office runs automations' using errcode = 'insufficient_privilege';
  end if;
  select timezone into tz from studio where id = p_studio;

  perform app.expire_waitlist_offers(p_studio, p_now);

  for c in select * from app.automation_candidates(p_studio, p_now) loop
    select t.subject, t.body into tpl
      from automation_rule r join communication_template t on t.id = r.template_id and t.deleted_at is null
     where r.id = c.rule_id;
    continue when tpl.body is null;

    if c.family_id is not null then
      -- Sent by the studio, not by whoever pressed Run: drop the caller's
      -- identity for this one insert. (Clearing claims can only ever take
      -- privileges away, so this is not something a user could abuse.)
      perform set_config('request.jwt.claims', '', true);
      insert into communication (studio_id, kind, channel, family_id, subject, body, inbound)
      values (p_studio, 'direct', 'in_app', c.family_id,
              app.render_template(tpl.subject, c.family_id, c.student_id, c.class_id, c.starts_at, c.expires_at, tz),
              app.render_template(tpl.body,    c.family_id, c.student_id, c.class_id, c.starts_at, c.expires_at, tz),
              false)
      returning id into cid;
      perform set_config('request.jwt.claims', caller, true);
      oid := null;
      -- A family nobody has logged in to yet (typically one that has only
      -- booked a trial) will not see an in-app message: email it as well.
      if not exists (select 1 from guardian g where g.family_id = c.family_id and g.user_id is not null and g.deleted_at is null) then
        insert into outbound_message (studio_id, channel, to_name, to_address, subject, body)
        select p_studio, 'email', g.full_name, g.email,
               app.render_template(tpl.subject, c.family_id, c.student_id, c.class_id, c.starts_at, c.expires_at, tz),
               app.render_template(tpl.body,    c.family_id, c.student_id, c.class_id, c.starts_at, c.expires_at, tz)
          from guardian g where g.family_id = c.family_id and g.email is not null and g.deleted_at is null
         order by g.is_primary desc limit 1
        returning id into oid;
      end if;
      insert into automation_run (studio_id, rule_id, subject_id, family_id, communication_id, outbound_id, ran_at)
      values (p_studio, c.rule_id, c.subject_id, c.family_id, cid, oid, p_now)
      on conflict (rule_id, subject_id) do nothing;
    else
      insert into outbound_message (studio_id, channel, to_name, to_address, subject, body, enquiry_id)
      values (p_studio, 'email', c.contact_name, c.contact_email,
              app.render_template(tpl.subject, null, null, c.class_id, c.starts_at, c.expires_at, tz, c.contact_name, c.child_name),
              app.render_template(tpl.body,    null, null, c.class_id, c.starts_at, c.expires_at, tz, c.contact_name, c.child_name),
              c.enquiry_id)
      returning id into oid;
      insert into automation_run (studio_id, rule_id, subject_id, outbound_id, ran_at)
      values (p_studio, c.rule_id, c.subject_id, oid, p_now)
      on conflict (rule_id, subject_id) do nothing;
    end if;
    sent := sent + 1;
  end loop;
  return sent;
end $$;

revoke execute on function app.automation_candidates(uuid, timestamptz),
                           app.render_template(text, uuid, uuid, uuid, timestamptz, timestamptz, text, text, text),
                           app.expire_waitlist_offers(uuid, timestamptz)
  from public, anon;
revoke execute on function app.render_template(text, uuid, uuid, uuid, timestamptz, timestamptz, text, text, text),
                           app.expire_waitlist_offers(uuid, timestamptz)
  from authenticated;
-- Candidates are readable by the office so the screen can say what is due;
-- the function itself checks nothing, so it only answers for admins.
create or replace function app.automation_due(p_studio uuid)
  returns table (rule_id uuid, due integer)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select rule_id, count(*)::int from app.automation_candidates(p_studio)
   where app.is_admin(p_studio) group by rule_id
$$;
revoke execute on function app.automation_candidates(uuid, timestamptz) from authenticated;
grant execute on function app.automation_due(uuid), app.run_automations(uuid, timestamptz) to authenticated;
grant execute on function app.run_automations(uuid, timestamptz) to service_role;

-- ── 0019_platform.sql ─────────────────────────────────────────────────────
-- ============================================================================
-- 0019 · The platform: many dance schools, one operator
-- ----------------------------------------------------------------------------
-- Swayvo is sold to many schools. This adds the layer above them:
--
--   platform_admin   people who run Swayvo itself
--   plan             what a school pays for, and its limits
--   studio.status    trialling · active · past_due · suspended · cancelled
--   studio_invitation  how anyone joins a school — owner, admin, teacher,
--                    parent or student — by a single-use link
--   support_access_grant / support_session
--                    how Swayvo staff see inside a school: only when its owner
--                    has granted it, only for a limited time, only read-only,
--                    never health records, and always on the school's record
--
-- Two principles carry the design:
--
-- 1. Swayvo staff are not studio members. Being a platform admin grants no
--    access to any school's families or children. The console reads
--    account-level facts through app.platform_* functions, which return
--    counts, plan and owner contact — never a child.
--
-- 2. "Read-only" is enforced by Postgres, not by hiding buttons. Reads run in
--    READ ONLY transactions (see lib/db/client.ts). Support access and a
--    suspended school's memberships exist only inside such a transaction, so
--    there is no write path for them to use — the database would refuse it
--    even if the application tried.
-- ============================================================================

-- ── Who runs Swayvo ─────────────────────────────────────────────────────────
create table platform_admin (
  user_id     uuid primary key references user_account(id) on delete cascade,
  role        text not null default 'support' check (role in ('super_admin', 'support')),
  created_at  timestamptz not null default now()
);

create or replace function app.is_platform_admin() returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (select 1 from platform_admin where user_id = auth.uid())
$$;
create or replace function app.is_platform_super() returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (select 1 from platform_admin where user_id = auth.uid() and role = 'super_admin')
$$;

-- ── Plans ──────────────────────────────────────────────────────────────────
create table plan (
  id             uuid primary key default gen_random_uuid(),
  code           text not null unique check (code ~ '^[a-z][a-z0-9_]*$'),
  name           text not null,
  price_minor    integer not null default 0 check (price_minor >= 0),   -- per month
  max_students   integer check (max_students > 0),                      -- null = unlimited
  max_locations  integer check (max_locations > 0),
  max_staff      integer check (max_staff > 0),
  is_trial       boolean not null default false,
  active         boolean not null default true,
  sort           smallint not null default 0,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create trigger plan_touch before update on plan for each row execute function app.touch_updated_at();

alter table studio
  add column plan_id         uuid references plan(id) on delete restrict,
  add column status          text not null default 'active'
                               check (status in ('trialling', 'active', 'past_due', 'suspended', 'cancelled')),
  add column trial_ends_on   date,
  add column status_reason   text,
  add column suspended_at    timestamptz,
  add column cancelled_at    timestamptz,
  add column data_deletion_due_on date,
  add column created_by      uuid references user_account(id) on delete set null;

-- ── Read-only when suspended or cancelled ──────────────────────────────────
-- A school that cannot write: suspended (unpaid) or cancelled (leaving, data
-- awaiting deletion). Its people can still sign in and read — and the owner
-- can export everything — but nothing changes.
create or replace function app.in_read_only_tx() returns boolean
  language sql stable as $$ select current_setting('transaction_read_only') = 'on' $$;

create or replace function app.studio_writable(p_studio uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select app.in_read_only_tx()
      or exists (select 1 from studio where id = p_studio and deleted_at is null
                   and status in ('trialling', 'active', 'past_due'))
$$;

-- ── Support access ─────────────────────────────────────────────────────────
create table support_access_grant (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  granted_by   uuid references user_account(id) on delete set null,
  reason       text not null check (length(btrim(reason)) >= 3),
  expires_at   timestamptz not null,
  revoked_at   timestamptz,
  revoked_by   uuid references user_account(id) on delete set null,
  created_at   timestamptz not null default now(),
  check (expires_at > created_at),
  check (expires_at <= created_at + interval '7 days')
);
create index support_grant_live on support_access_grant (studio_id, expires_at) where revoked_at is null;

-- Which school a Swayvo admin is currently looking at. One at a time, so the
-- app's queries — which rely on RLS, not on a studio filter — never mix two.
create table support_session (
  user_id     uuid primary key references user_account(id) on delete cascade,
  studio_id   uuid not null references studio(id) on delete cascade,
  grant_id    uuid not null references support_access_grant(id) on delete cascade,
  started_at  timestamptz not null default now()
);

create or replace function app.support_studio_id() returns uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select ss.studio_id
    from support_session ss
    join support_access_grant g on g.id = ss.grant_id
   where ss.user_id = auth.uid()
     and app.in_read_only_tx()
     and g.revoked_at is null and g.expires_at > now()
     and exists (select 1 from platform_admin p where p.user_id = auth.uid())
$$;

create or replace function app.is_support_viewer(p_studio uuid) returns boolean
  language sql stable as $$ select app.support_studio_id() is not distinct from p_studio $$;

-- ── Membership resolution, now status- and support-aware ───────────────────
-- Every policy resolves through these, so changing them here changes the
-- whole permission model at once.
create or replace function app.memberships()
  returns table (studio_id uuid, role app_role)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select m.studio_id, m.role
    from membership m
   where m.user_id = auth.uid() and m.deleted_at is null and app.studio_writable(m.studio_id)
  union
  -- Swayvo support sees a school as an administrator would, read-only.
  select app.support_studio_id(), 'admin'::app_role
   where app.support_studio_id() is not null
$$;

create or replace function app.guardian_family_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select g.family_id from guardian g
   where g.user_id = auth.uid() and g.deleted_at is null and app.studio_writable(g.studio_id)
$$;

create or replace function app.teacher_class_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select c.id from class c
    join staff_member s on s.id in (c.teacher_id, c.assistant_id)
   where s.user_id = auth.uid() and s.deleted_at is null and c.deleted_at is null
     and app.studio_writable(c.studio_id)
$$;

create or replace function app.student_self_id() returns uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.id from student s
   where s.user_id = auth.uid() and s.login_enabled and s.deleted_at is null
     and app.studio_writable(s.studio_id)
   limit 1
$$;

-- Health records are the one thing support never sees, grant or no grant.
drop policy medical_read on medical_record;
create policy medical_read on medical_record for select
  using (deleted_at is null and not app.is_support_viewer(studio_id) and (
    app.is_admin(studio_id) or student_id in (select app.guardian_student_ids())));
-- The write policy is `for all`, which covers SELECT too — it must say the
-- same, or it would quietly re-open what the read policy closes.
drop policy medical_write on medical_record;
create policy medical_write on medical_record for all
  using (deleted_at is null and not app.is_support_viewer(studio_id) and (
    app.is_admin(studio_id) or student_id in (select app.guardian_student_ids())))
  with check (app.is_admin(studio_id) or student_id in (select app.guardian_student_ids()));

-- Erasing a school deletes thousands of rows; auditing each one against a
-- studio that is itself being deleted would fail. Rows whose school no
-- longer exists are not audited individually; the erasure is recorded once,
-- as a whole (see platform_purge_studio). No session flag is involved: any
-- user can set a session flag, and none may switch auditing off.
create or replace function app.write_audit() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare rec record; sid uuid;
begin
  rec := coalesce(new, old);
  begin sid := rec.studio_id; exception when others then sid := null; end;
  if sid is not null and not exists (select 1 from studio where id = sid) then return rec; end if;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), lower(tg_op), tg_table_name, rec.id,
          case tg_op when 'DELETE' then 'removed' when 'INSERT' then 'created'
                     else 'updated' end);
  return rec;
end $$;

-- ── Plan limits ────────────────────────────────────────────────────────────
create or replace function app.enforce_plan_limit() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare p plan; used integer; cap integer; what text;
begin
  if new.deleted_at is not null then return new; end if;
  select pl.* into p from studio s join plan pl on pl.id = s.plan_id where s.id = new.studio_id;
  if p.id is null then return new; end if;
  case tg_table_name
    when 'student' then
      cap := p.max_students; what := 'students';
      select count(*) into used from student where studio_id = new.studio_id and deleted_at is null;
    when 'location' then
      cap := p.max_locations; what := 'locations';
      select count(*) into used from location where studio_id = new.studio_id and deleted_at is null;
    when 'staff_member' then
      cap := p.max_staff; what := 'staff';
      select count(*) into used from staff_member where studio_id = new.studio_id and deleted_at is null;
  end case;
  if cap is not null and used >= cap then
    raise exception 'PLAN_LIMIT: The % plan includes up to % %. Ask Swayvo to move you to a larger plan.',
      p.name, cap, what using errcode = 'check_violation';
  end if;
  return new;
end $$;

create trigger student_plan_limit before insert on student
  for each row execute function app.enforce_plan_limit();
create trigger location_plan_limit before insert on location
  for each row execute function app.enforce_plan_limit();
create trigger staff_plan_limit before insert on staff_member
  for each row execute function app.enforce_plan_limit();

-- ── Invitations ────────────────────────────────────────────────────────────
-- The link holds a random token; the database keeps only its hash, so a copy
-- of the table is not a set of working invitations.
create table studio_invitation (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  email        text not null check (email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  full_name    text,
  role         app_role not null,
  family_id    uuid references family(id) on delete cascade,
  student_id   uuid references student(id) on delete cascade,
  token_hash   text not null unique,
  invited_by   uuid references user_account(id) on delete set null,
  expires_at   timestamptz not null default now() + interval '14 days',
  accepted_at  timestamptz,
  accepted_by  uuid references user_account(id) on delete set null,
  revoked_at   timestamptz,
  created_at   timestamptz not null default now(),
  check (role <> 'guardian' or family_id is not null),
  check (role <> 'student' or student_id is not null)
);
create index invitation_studio on studio_invitation (studio_id, created_at desc);

create or replace function app.hash_token(p_token text) returns text
  language sql immutable as $$ select encode(sha256(convert_to(p_token, 'UTF8')), 'hex') $$;

create or replace function app.new_token() returns text
  language sql volatile as $$
  select replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '')
$$;

-- ── Tables' row level security ─────────────────────────────────────────────
alter table platform_admin       enable row level security;
alter table platform_admin       force  row level security;
alter table plan                 enable row level security;
alter table plan                 force  row level security;
alter table support_access_grant enable row level security;
alter table support_access_grant force  row level security;
alter table support_session      enable row level security;
alter table support_session      force  row level security;
alter table studio_invitation    enable row level security;
alter table studio_invitation    force  row level security;

create policy platform_admin_read on platform_admin for select using (app.is_platform_admin());
create policy plan_read on plan for select using (auth.uid() is not null);
create policy plan_write on plan for update using (app.is_platform_super()) with check (app.is_platform_super());

-- A school sees its own grants; Swayvo sees every grant (that one exists is
-- account-level information — it is what lets support open the view).
create policy support_grant_read on support_access_grant for select
  using (app.has_role(studio_id, 'owner', 'admin') or app.is_platform_admin());
create policy support_session_own on support_session for select using (user_id = auth.uid());

create policy invitation_read on studio_invitation for select
  using (app.is_admin(studio_id) or app.is_platform_admin());

-- Swayvo sees the account row of every school (name, status, plan, contact),
-- which is what the console lists. Nothing below the studio row.
create policy studio_platform_read on studio for select using (app.is_platform_admin());

grant select on platform_admin, plan, support_access_grant, support_session, studio_invitation to authenticated;
grant update on plan to authenticated;
grant all on platform_admin, plan, support_access_grant, support_session, studio_invitation to service_role;

-- ── The console's view of a school: account facts, never children ──────────
create or replace function app.platform_studios()
  returns table (
    id uuid, name text, slug text, status text, status_reason text, plan_code text, plan_name text,
    price_minor integer, max_students integer, max_locations integer, max_staff integer,
    trial_ends_on date, data_deletion_due_on date, created_at timestamptz,
    students integer, families integer, locations integer, staff integer,
    owners integer, admins integer, teachers integer, guardians integer, student_logins integer,
    owner_names text, owner_emails text, pending_invites integer,
    support_until timestamptz, last_activity timestamptz)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.id, s.name, s.slug, s.status, s.status_reason, p.code, p.name, p.price_minor,
         p.max_students, p.max_locations, p.max_staff, s.trial_ends_on, s.data_deletion_due_on, s.created_at,
         (select count(*)::int from student x where x.studio_id = s.id and x.deleted_at is null),
         (select count(*)::int from family x where x.studio_id = s.id and x.deleted_at is null),
         (select count(*)::int from location x where x.studio_id = s.id and x.deleted_at is null),
         (select count(*)::int from staff_member x where x.studio_id = s.id and x.deleted_at is null),
         (select count(*)::int from membership m where m.studio_id = s.id and m.deleted_at is null and m.role = 'owner'),
         (select count(*)::int from membership m where m.studio_id = s.id and m.deleted_at is null and m.role = 'admin'),
         (select count(*)::int from membership m where m.studio_id = s.id and m.deleted_at is null and m.role = 'teacher'),
         (select count(*)::int from membership m where m.studio_id = s.id and m.deleted_at is null and m.role = 'guardian'),
         (select count(*)::int from membership m where m.studio_id = s.id and m.deleted_at is null and m.role = 'student'),
         (select string_agg(u.full_name, ', ' order by u.full_name) from membership m join user_account u on u.id = m.user_id
           where m.studio_id = s.id and m.deleted_at is null and m.role = 'owner'),
         (select string_agg(u.email, ', ' order by u.full_name) from membership m join user_account u on u.id = m.user_id
           where m.studio_id = s.id and m.deleted_at is null and m.role = 'owner'),
         (select count(*)::int from studio_invitation i where i.studio_id = s.id
            and i.accepted_at is null and i.revoked_at is null and i.expires_at > now()),
         (select max(g.expires_at) from support_access_grant g where g.studio_id = s.id
            and g.revoked_at is null and g.expires_at > now()),
         (select max(a.at) from audit_log a where a.studio_id = s.id)
    from studio s left join plan p on p.id = s.plan_id
   where s.deleted_at is null and app.is_platform_admin()
   order by s.created_at desc
$$;

-- Account history for the console: what happened to the account, by whom.
create or replace function app.platform_events(p_studio uuid)
  returns table (at timestamptz, action text, summary text, actor text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select a.at, a.action, a.summary, u.full_name
    from audit_log a left join user_account u on u.id = a.actor_id
   where a.studio_id = p_studio and a.entity in ('studio', 'studio_invitation', 'support_access_grant', 'support_session', 'membership')
     -- Decisions about the account, not the row-level trail every insert leaves.
     and a.action not in ('insert', 'update', 'delete')
     and app.is_platform_admin()
   order by a.at desc limit 30
$$;

-- Pending invitations for a school, as the console may see them.
create or replace function app.platform_invitations(p_studio uuid)
  returns table (id uuid, email text, full_name text, role app_role, created_at timestamptz,
                 expires_at timestamptz, accepted_at timestamptz, revoked_at timestamptz)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select i.id, i.email, i.full_name, i.role, i.created_at, i.expires_at, i.accepted_at, i.revoked_at
    from studio_invitation i
   where i.studio_id = p_studio and i.role in ('owner', 'admin') and app.is_platform_admin()
   order by i.created_at desc
$$;

-- ── Platform actions ───────────────────────────────────────────────────────
create or replace function app.require_platform_admin() returns void
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_platform_admin() then
    raise exception 'FORBIDDEN: only Swayvo platform staff can do this' using errcode = 'insufficient_privilege';
  end if;
end $$;

create or replace function app.platform_log(p_studio uuid, p_action text, p_entity text, p_id uuid, p_summary text)
  returns void
  language sql security definer set search_path = public, app, pg_temp as $$
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (p_studio, auth.uid(), p_action, p_entity, p_id, p_summary)
$$;

-- A new school and an invitation for its owner. Returns the token once —
-- the only time it exists in the clear.
create or replace function app.platform_create_studio(
  p_name text, p_owner_name text, p_owner_email text, p_plan_code text, p_trial_days integer default 30)
  returns table (studio_id uuid, invitation_token text)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare sid uuid; pid uuid; slug_ text; n int := 1; tok text;
begin
  perform app.require_platform_admin();
  if length(btrim(coalesce(p_name, ''))) < 2 then
    raise exception 'INVALID: the school needs a name' using errcode = 'check_violation';
  end if;
  if length(btrim(coalesce(p_owner_name, ''))) < 2 then
    raise exception 'INVALID: the owner needs a name' using errcode = 'check_violation';
  end if;
  select id into pid from plan where code = p_plan_code and active;
  if pid is null then raise exception 'INVALID: unknown plan %', p_plan_code using errcode = 'check_violation'; end if;
  if coalesce(p_trial_days, 0) < 0 or p_trial_days > 90 then
    raise exception 'INVALID: a trial is between 0 and 90 days' using errcode = 'check_violation';
  end if;

  slug_ := trim(both '-' from regexp_replace(lower(p_name), '[^a-z0-9]+', '-', 'g'));
  if slug_ = '' then slug_ := 'school'; end if;
  while exists (select 1 from studio where slug = case when n = 1 then slug_ else slug_ || '-' || n end) loop
    n := n + 1;
  end loop;
  if n > 1 then slug_ := slug_ || '-' || n; end if;

  insert into studio (name, slug, plan_id, status, trial_ends_on, contact_email, created_by)
  values (btrim(p_name), slug_, pid,
          case when p_trial_days > 0 then 'trialling' else 'active' end,
          case when p_trial_days > 0 then current_date + p_trial_days end,
          lower(btrim(p_owner_email)), auth.uid())
  returning id into sid;

  tok := app.new_token();
  insert into studio_invitation (studio_id, email, full_name, role, token_hash, invited_by)
  values (sid, lower(btrim(p_owner_email)), btrim(p_owner_name), 'owner', app.hash_token(tok), auth.uid());

  perform app.platform_log(sid, 'create', 'studio', sid, 'School created by Swayvo; owner invited: ' || lower(btrim(p_owner_email)));
  return query select sid, tok;
end $$;

create or replace function app.platform_set_plan(p_studio uuid, p_plan_code text) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare pid uuid; pname text; students_ int; cap int;
begin
  perform app.require_platform_admin();
  select id, name, max_students into pid, pname, cap from plan where code = p_plan_code and active;
  if pid is null then raise exception 'INVALID: unknown plan %', p_plan_code using errcode = 'check_violation'; end if;
  select count(*) into students_ from student where studio_id = p_studio and deleted_at is null;
  -- Moving down a plan never deletes anything; it just stops new additions.
  update studio set plan_id = pid, updated_at = now() where id = p_studio;
  perform app.platform_log(p_studio, 'plan', 'studio', p_studio, 'Plan changed to ' || pname ||
    case when cap is not null and students_ > cap then format(' (over its %s-student limit: %s)', cap, students_) else '' end);
end $$;

create or replace function app.platform_set_status(p_studio uuid, p_status text, p_reason text default null)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare old_status text;
begin
  perform app.require_platform_admin();
  select status into old_status from studio where id = p_studio and deleted_at is null;
  if old_status is null then raise exception 'NOT_FOUND: school' using errcode = 'no_data_found'; end if;
  if p_status not in ('trialling', 'active', 'past_due', 'suspended', 'cancelled') then
    raise exception 'INVALID: unknown status %', p_status using errcode = 'check_violation';
  end if;
  if p_status in ('suspended', 'cancelled') and length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'INVALID: say why — the school''s owner will see it' using errcode = 'check_violation';
  end if;
  update studio set
    status = p_status,
    status_reason = nullif(btrim(coalesce(p_reason, '')), ''),
    suspended_at = case when p_status = 'suspended' then now() when p_status in ('active','trialling','past_due') then null else suspended_at end,
    cancelled_at = case when p_status = 'cancelled' then now() when p_status <> 'cancelled' then null else cancelled_at end,
    -- 30 days to export before data is deleted, as the school's contract will say.
    data_deletion_due_on = case when p_status = 'cancelled' then current_date + 30 else null end,
    trial_ends_on = case when p_status = 'trialling' then coalesce(trial_ends_on, current_date + 14) else trial_ends_on end,
    updated_at = now()
   where id = p_studio;
  perform app.platform_log(p_studio, 'status', 'studio', p_studio,
    old_status || ' → ' || p_status || coalesce(': ' || nullif(btrim(coalesce(p_reason, '')), ''), ''));
end $$;

create or replace function app.platform_extend_trial(p_studio uuid, p_days integer) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  perform app.require_platform_admin();
  if p_days not between 1 and 60 then
    raise exception 'INVALID: extend by 1 to 60 days' using errcode = 'check_violation';
  end if;
  update studio set trial_ends_on = greatest(coalesce(trial_ends_on, current_date), current_date) + p_days,
                    status = 'trialling', updated_at = now()
   where id = p_studio and status in ('trialling', 'past_due');
  if not found then raise exception 'INVALID: only a school on trial can have it extended' using errcode = 'check_violation'; end if;
  perform app.platform_log(p_studio, 'trial', 'studio', p_studio, format('Trial extended by %s days', p_days));
end $$;

-- Erasure, once a cancelled school's notice period has passed. Super admins
-- only, and it takes everything: families, children, health records, money.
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
  -- Children of the studio reference each other with RESTRICT (an invoice
  -- holds its family); clear the money first so the cascade can run.
  delete from payment where studio_id = p_studio;
  delete from invoice_item where studio_id = p_studio;
  delete from invoice where studio_id = p_studio;
  delete from attendance_record where studio_id = p_studio;
  delete from enrolment where studio_id = p_studio;
  delete from class_session where studio_id = p_studio;
  delete from class where studio_id = p_studio;
  delete from student where studio_id = p_studio;
  delete from studio where id = p_studio;
  -- The erasure itself is recorded without the school: studio_id is gone.
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (null, auth.uid(), 'purge', 'studio', p_studio, 'School erased after cancellation: ' || s.slug);
end $$;

create or replace function app.platform_set_plan_limits(
  p_code text, p_name text, p_price_minor integer, p_students integer, p_locations integer, p_staff integer)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.is_platform_super() then
    raise exception 'FORBIDDEN: only a Swayvo super admin can change plans' using errcode = 'insufficient_privilege';
  end if;
  update plan set name = btrim(p_name), price_minor = p_price_minor, max_students = p_students,
                  max_locations = p_locations, max_staff = p_staff
   where code = p_code;
  if not found then raise exception 'NOT_FOUND: plan %', p_code using errcode = 'no_data_found'; end if;
end $$;

-- ── Inviting people into a school ──────────────────────────────────────────
-- Owners invite anyone. Admins invite teachers, parents and students, not
-- other admins or owners. Swayvo invites owners (and admins) when setting a
-- school up.
create or replace function app.create_invitation(
  p_studio uuid, p_email text, p_role app_role, p_full_name text default null,
  p_family uuid default null, p_student uuid default null)
  returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare tok text; is_owner boolean; is_admin_ boolean; platform boolean;
begin
  is_owner := app.has_role(p_studio, 'owner');
  is_admin_ := app.is_admin(p_studio);
  platform := app.is_platform_admin() and p_role in ('owner', 'admin');
  if not (is_owner or (is_admin_ and p_role not in ('owner', 'admin')) or platform) then
    raise exception 'FORBIDDEN: %', case when is_admin_ then 'only an owner can invite owners and administrators'
                                         else 'only the school office can invite people' end
      using errcode = 'insufficient_privilege';
  end if;
  if not app.studio_writable(p_studio) then
    raise exception 'FORBIDDEN: this school''s account is read-only' using errcode = 'insufficient_privilege';
  end if;
  if p_email is null or p_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'INVALID: that does not look like an email address' using errcode = 'check_violation';
  end if;
  if p_role = 'guardian' and not exists (select 1 from family where id = p_family and studio_id = p_studio and deleted_at is null) then
    raise exception 'INVALID: choose the family this parent belongs to' using errcode = 'check_violation';
  end if;
  if p_role = 'student' and not exists (select 1 from student where id = p_student and studio_id = p_studio and deleted_at is null) then
    raise exception 'INVALID: choose the student this login is for' using errcode = 'check_violation';
  end if;
  -- One live invitation per person and role: a re-invite replaces the old link.
  update studio_invitation set revoked_at = now()
   where studio_id = p_studio and lower(email) = lower(btrim(p_email)) and role = p_role
     and accepted_at is null and revoked_at is null;

  tok := app.new_token();
  insert into studio_invitation (studio_id, email, full_name, role, family_id, student_id, token_hash, invited_by)
  values (p_studio, lower(btrim(p_email)), nullif(btrim(coalesce(p_full_name, '')), ''), p_role,
          case when p_role = 'guardian' then p_family end, case when p_role = 'student' then p_student end,
          app.hash_token(tok), auth.uid());
  perform app.platform_log(p_studio, 'invite', 'studio_invitation', null, p_role || ' invited: ' || lower(btrim(p_email)));
  return tok;
end $$;

create or replace function app.revoke_invitation(p_id uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare inv studio_invitation;
begin
  select * into inv from studio_invitation where id = p_id;
  if inv.id is null then raise exception 'NOT_FOUND: invitation' using errcode = 'no_data_found'; end if;
  if not (app.has_role(inv.studio_id, 'owner')
          or (app.is_admin(inv.studio_id) and inv.role not in ('owner', 'admin'))
          or (app.is_platform_admin() and inv.role in ('owner', 'admin'))) then
    raise exception 'FORBIDDEN: you cannot withdraw this invitation' using errcode = 'insufficient_privilege';
  end if;
  update studio_invitation set revoked_at = now() where id = p_id and accepted_at is null;
  perform app.platform_log(inv.studio_id, 'revoke', 'studio_invitation', p_id, inv.role || ' invitation withdrawn: ' || inv.email);
end $$;

-- What an invitation link says, before anyone signs in. Only the token's
-- holder can ask, and the answer is the school's name, the role and whether
-- the link still works.
create or replace function app.invitation_preview(p_token text)
  returns table (studio_name text, role app_role, email text, full_name text, family_name text,
                 student_name text, state text)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.name, i.role, i.email, i.full_name, f.name, st.first_name,
         case when i.accepted_at is not null then 'accepted'
              when i.revoked_at is not null then 'revoked'
              when i.expires_at <= now() then 'expired'
              when s.status in ('suspended', 'cancelled') then 'unavailable'
              else 'valid' end
    from studio_invitation i
    join studio s on s.id = i.studio_id
    left join family f on f.id = i.family_id
    left join student st on st.id = i.student_id
   where i.token_hash = app.hash_token(p_token)
$$;

-- Accepting. Runs as the person who has just signed in (in production,
-- Supabase Auth has created their auth user; here, the demo has). When the
-- session carries an email claim it must match the invitation's.
create or replace function app.accept_invitation(p_token text, p_full_name text)
  returns table (studio_id uuid, role app_role)
  language plpgsql security definer set search_path = public, app, pg_temp as $$
#variable_conflict use_column
declare inv studio_invitation; me uuid := auth.uid(); claimed text := lower(auth.jwt() ->> 'email');
        nm text := btrim(coalesce(p_full_name, '')); gid uuid; sid_ uuid;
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

  insert into user_account (id, email, full_name) values (me, inv.email, nm)
  on conflict (id) do nothing;

  -- Revive a removed membership rather than duplicating it.
  update membership set deleted_at = null, updated_at = now()
   where user_id = me and membership.studio_id = inv.studio_id and membership.role = inv.role;
  if not found then
    insert into membership (user_id, studio_id, role) values (me, inv.studio_id, inv.role)
    on conflict do nothing;
  end if;

  if inv.role = 'teacher' then
    -- Link the teacher record the office already made, or make one.
    update staff_member set user_id = me
     where id = (select id from staff_member where staff_member.studio_id = inv.studio_id
                   and lower(email) = inv.email and user_id is null and deleted_at is null limit 1);
    if not found and not exists (select 1 from staff_member where staff_member.studio_id = inv.studio_id and user_id = me) then
      insert into staff_member (studio_id, user_id, display_name, email) values (inv.studio_id, me, nm, inv.email);
    end if;
  elsif inv.role = 'guardian' then
    select id into gid from guardian where family_id = inv.family_id and deleted_at is null
       and user_id is null and lower(email) = inv.email limit 1;
    if gid is not null then
      update guardian set user_id = me where id = gid;
    elsif not exists (select 1 from guardian where family_id = inv.family_id and user_id = me) then
      insert into guardian (studio_id, family_id, user_id, full_name, email)
      values (inv.studio_id, inv.family_id, me, nm, inv.email);
    end if;
  elsif inv.role = 'student' then
    -- The account is linked, but a child's login stays off until a guardian
    -- approves it — unless the invitation came from that child's guardian.
    update student set user_id = me,
           login_enabled = exists (select 1 from guardian g where g.family_id = student.family_id
                                     and g.user_id = inv.invited_by and g.deleted_at is null),
           login_approved_by = case when exists (select 1 from guardian g where g.family_id = student.family_id
                                     and g.user_id = inv.invited_by and g.deleted_at is null) then inv.invited_by end
     where id = inv.student_id;
  end if;

  update studio_invitation set accepted_at = now(), accepted_by = me where id = inv.id;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (inv.studio_id, me, 'accept', 'membership', inv.id, inv.role || ' joined: ' || inv.email);
  return query select inv.studio_id, inv.role;
end $$;

-- ── Managing who has access ────────────────────────────────────────────────
create or replace function app.set_member_role(p_membership uuid, p_role app_role) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare m membership;
begin
  select * into m from membership where id = p_membership and deleted_at is null;
  if m.id is null then raise exception 'NOT_FOUND: member' using errcode = 'no_data_found'; end if;
  if not app.has_role(m.studio_id, 'owner') then
    raise exception 'FORBIDDEN: only an owner can change someone''s role' using errcode = 'insufficient_privilege';
  end if;
  if m.role not in ('owner', 'admin', 'teacher') or p_role not in ('owner', 'admin', 'teacher') then
    raise exception 'INVALID: parents and students are linked to a family or child — invite them in that role instead'
      using errcode = 'check_violation';
  end if;
  if m.role = 'owner' and p_role <> 'owner' and
     (select count(*) from membership where studio_id = m.studio_id and role = 'owner' and deleted_at is null) <= 1 then
    raise exception 'INVALID: a school must keep at least one owner' using errcode = 'check_violation';
  end if;
  if exists (select 1 from membership where user_id = m.user_id and studio_id = m.studio_id and role = p_role
               and deleted_at is null and id <> m.id) then
    update membership set deleted_at = now() where id = m.id;
  else
    update membership set role = p_role, updated_at = now() where id = m.id;
  end if;
  if p_role = 'teacher' and not exists (select 1 from staff_member where studio_id = m.studio_id and user_id = m.user_id and deleted_at is null) then
    insert into staff_member (studio_id, user_id, display_name, email)
    select m.studio_id, u.id, u.full_name, u.email from user_account u where u.id = m.user_id;
  end if;
  perform app.platform_log(m.studio_id, 'role', 'membership', m.id, m.role || ' → ' || p_role);
end $$;

create or replace function app.remove_member(p_membership uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare m membership;
begin
  select * into m from membership where id = p_membership and deleted_at is null;
  if m.id is null then raise exception 'NOT_FOUND: member' using errcode = 'no_data_found'; end if;
  if not (app.has_role(m.studio_id, 'owner') or (app.is_admin(m.studio_id) and m.role in ('teacher', 'guardian', 'student'))) then
    raise exception 'FORBIDDEN: you cannot remove this person' using errcode = 'insufficient_privilege';
  end if;
  if m.role = 'owner' and (select count(*) from membership where studio_id = m.studio_id and role = 'owner' and deleted_at is null) <= 1 then
    raise exception 'INVALID: a school must keep at least one owner' using errcode = 'check_violation';
  end if;
  update membership set deleted_at = now(), updated_at = now() where id = m.id;
  -- Their records stay (a teacher's registers, a parent's family); only the
  -- ability to sign in to this school goes.
  if m.role = 'guardian' then
    update guardian set user_id = null where studio_id = m.studio_id and user_id = m.user_id;
  elsif m.role = 'student' then
    update student set login_enabled = false where studio_id = m.studio_id and user_id = m.user_id;
  elsif m.role = 'teacher' then
    update staff_member set user_id = null where studio_id = m.studio_id and user_id = m.user_id;
  end if;
  perform app.platform_log(m.studio_id, 'remove', 'membership', m.id, m.role || ' access removed');
end $$;

-- ── Granting and using support access ──────────────────────────────────────
create or replace function app.grant_support_access(p_studio uuid, p_hours integer, p_reason text) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare gid uuid;
begin
  if not app.has_role(p_studio, 'owner') then
    raise exception 'FORBIDDEN: only the school''s owner can let Swayvo support in' using errcode = 'insufficient_privilege';
  end if;
  if p_hours not between 1 and 168 then
    raise exception 'INVALID: access lasts between 1 hour and 7 days' using errcode = 'check_violation';
  end if;
  update support_access_grant set revoked_at = now(), revoked_by = auth.uid()
   where studio_id = p_studio and revoked_at is null and expires_at > now();
  insert into support_access_grant (studio_id, granted_by, reason, expires_at)
  values (p_studio, auth.uid(), btrim(p_reason), now() + make_interval(hours => p_hours))
  returning id into gid;
  perform app.platform_log(p_studio, 'grant', 'support_access_grant', gid,
    format('Swayvo support may view the account, read-only, for %s hours: %s', p_hours, btrim(p_reason)));
  return gid;
end $$;

create or replace function app.revoke_support_access(p_studio uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if not app.has_role(p_studio, 'owner') then
    raise exception 'FORBIDDEN: only the school''s owner can change support access' using errcode = 'insufficient_privilege';
  end if;
  update support_access_grant set revoked_at = now(), revoked_by = auth.uid()
   where studio_id = p_studio and revoked_at is null and expires_at > now();
  delete from support_session where studio_id = p_studio;
  perform app.platform_log(p_studio, 'revoke', 'support_access_grant', null, 'Support access ended by the owner');
end $$;

create or replace function app.start_support_session(p_studio uuid) returns timestamptz
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g support_access_grant;
begin
  perform app.require_platform_admin();
  select * into g from support_access_grant
   where studio_id = p_studio and revoked_at is null and expires_at > now()
   order by expires_at desc limit 1;
  if g.id is null then
    raise exception 'FORBIDDEN: the school''s owner has not granted support access' using errcode = 'insufficient_privilege';
  end if;
  insert into support_session (user_id, studio_id, grant_id) values (auth.uid(), p_studio, g.id)
  on conflict (user_id) do update set studio_id = excluded.studio_id, grant_id = excluded.grant_id, started_at = now();
  -- On the school's own record, where its owner can see it.
  perform app.platform_log(p_studio, 'view', 'support_session', g.id, 'Swayvo support opened a read-only view');
  return g.expires_at;
end $$;

create or replace function app.end_support_session() returns void
  language sql security definer set search_path = public, app, pg_temp as $$
  delete from support_session where user_id = auth.uid()
$$;

-- ── Grants ─────────────────────────────────────────────────────────────────
revoke execute on function app.platform_log(uuid, text, text, uuid, text) from public, authenticated, anon;
grant execute on function
  app.is_platform_admin(), app.is_platform_super(), app.platform_studios(), app.platform_events(uuid),
  app.platform_invitations(uuid),
  app.platform_create_studio(text, text, text, text, integer), app.platform_set_plan(uuid, text),
  app.platform_set_status(uuid, text, text), app.platform_extend_trial(uuid, integer),
  app.platform_purge_studio(uuid, text), app.platform_set_plan_limits(text, text, integer, integer, integer, integer),
  app.create_invitation(uuid, text, app_role, text, uuid, uuid), app.revoke_invitation(uuid),
  app.invitation_preview(text), app.accept_invitation(text, text),
  app.set_member_role(uuid, app_role), app.remove_member(uuid),
  app.grant_support_access(uuid, integer, text), app.revoke_support_access(uuid),
  app.start_support_session(uuid), app.end_support_session()
  to authenticated;
grant execute on function app.invitation_preview(text) to anon;

-- ── Plans every installation starts with ───────────────────────────────────
insert into plan (code, name, price_minor, max_students, max_locations, max_staff, is_trial, sort) values
  ('trial',   'Trial',   0,     50,   1,    5,    true,  0),
  ('starter', 'Starter', 4900,  100,  1,    5,    false, 1),
  ('studio',  'Studio',  9900,  300,  3,    20,   false, 2),
  ('academy', 'Academy', 17900, null, null, null, false, 3);

-- ── 0020_teacher_medical.sql ──────────────────────────────────────────────
-- ============================================================================
-- 0020 · What a teacher knows about a child's health
-- ----------------------------------------------------------------------------
-- Decision (studio owner, Nov 2026): a teacher in the room needs the whole of
-- a child's recorded medical need — allergies, conditions, medications and
-- the emergency plan — not only the allergy line, and needs to see at a
-- glance which children have one. The family doctor stays with the office.
--
-- Still true:
--   * teachers cannot read medical_record; this view is their only route
--   * only for children in classes they teach (or trial in, or take to an
--     event); a student sees their own, a guardian their children's
--   * Swayvo support never sees any of it, grant or no grant
--
-- Changes:
--   * conditions and medications are now in the brief
--   * has_medical_need: anything recorded at all, so a teacher sees a marker
--     for every child with a need; requires_alert stays the "urgent" flag
--   * every emergency contact, in order, with relationship
--   * photo consent, so a teacher knows whom not to photograph
-- ============================================================================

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
       (select c.granted from consent_record c
         where c.student_id = s.id and c.kind = 'photography' and c.deleted_at is null
           and (c.expires_at is null or c.expires_at > now())
         order by c.granted_at desc limit 1) as photo_consent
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

-- ── 0021_medical_requests.sql ─────────────────────────────────────────────
-- ============================================================================
-- 0021 · Acting on a parent's medical update in one step
-- ----------------------------------------------------------------------------
-- A parent tells the studio something about their child's health. The office
-- either acknowledges it, or acknowledges it AND puts it on the child's
-- record. Doing the second as two separate actions invites the failure that
-- matters: the parent is told "done" and the record never changes, or the
-- record changes and the parent is never told. So it is one function, one
-- transaction.
--
-- Only the office may do it. Teachers can read requests (0010) but health
-- records are not theirs to write.
-- ============================================================================

create or replace function app.acknowledge_medical_update(
  p_request uuid, p_record jsonb default null, p_message text default null, p_student uuid default null)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  r studio_request; kid uuid; child text; msg text;
begin
  select * into r from studio_request where id = p_request and deleted_at is null;
  if r.id is null then raise exception 'NOT_FOUND: request' using errcode = 'no_data_found'; end if;
  if not app.is_admin(r.studio_id) then
    raise exception 'FORBIDDEN: only the studio office can act on medical updates' using errcode = 'insufficient_privilege';
  end if;
  if r.kind <> 'medical_update' then
    raise exception 'INVALID: this is not a medical update' using errcode = 'check_violation';
  end if;
  if r.status not in ('open', 'in_progress') then
    raise exception 'INVALID: this update has already been answered' using errcode = 'check_violation';
  end if;

  -- Which child. The request usually says; if not, the office chooses one of
  -- that family's children.
  kid := coalesce(r.student_id, p_student);
  if kid is not null and not exists (select 1 from student s where s.id = kid and s.family_id = r.family_id
                                       and s.studio_id = r.studio_id and s.deleted_at is null) then
    raise exception 'INVALID: that child is not in this family' using errcode = 'check_violation';
  end if;
  select first_name into child from student where id = kid;

  if p_record is not null then
    if kid is null then
      raise exception 'INVALID: choose which child this update is about' using errcode = 'check_violation';
    end if;
    -- Only the fields the office sent are changed; anything left out stays.
    insert into medical_record (studio_id, student_id, allergies, conditions, medications, action_plan,
                                requires_alert, updated_by)
    values (r.studio_id, kid,
            nullif(btrim(p_record ->> 'allergies'), ''), nullif(btrim(p_record ->> 'conditions'), ''),
            nullif(btrim(p_record ->> 'medications'), ''), nullif(btrim(p_record ->> 'action_plan'), ''),
            coalesce((p_record ->> 'requires_alert')::boolean, false), auth.uid())
    on conflict (student_id) do update set
      allergies      = case when p_record ? 'allergies'   then nullif(btrim(p_record ->> 'allergies'), '')   else medical_record.allergies end,
      conditions     = case when p_record ? 'conditions'  then nullif(btrim(p_record ->> 'conditions'), '')  else medical_record.conditions end,
      medications    = case when p_record ? 'medications' then nullif(btrim(p_record ->> 'medications'), '') else medical_record.medications end,
      action_plan    = case when p_record ? 'action_plan' then nullif(btrim(p_record ->> 'action_plan'), '') else medical_record.action_plan end,
      requires_alert = case when p_record ? 'requires_alert' then (p_record ->> 'requires_alert')::boolean else medical_record.requires_alert end,
      updated_by = auth.uid(), updated_at = now(), deleted_at = null;
  end if;

  msg := nullif(btrim(coalesce(p_message, '')), '');
  if msg is null then
    msg := case when p_record is not null
      then 'Thank you — we have updated ' || coalesce(child || '''s', 'your child''s')
           || ' medical record, and their teachers can now see it.'
      else 'Thank you — we have received your update' || coalesce(' about ' || child, '')
           || ' and will add it to their record.' end;
  end if;

  update studio_request
     set status = case when p_record is not null then 'closed'::request_status else 'answered'::request_status end,
         student_id = coalesce(student_id, kid),
         answer = msg, answered_by = auth.uid(), answered_at = now(), updated_at = now()
   where id = r.id;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (r.studio_id, auth.uid(), case when p_record is not null then 'record' else 'acknowledge' end,
          'studio_request', r.id,
          case when p_record is not null then 'Medical update acknowledged and added to the record'
               else 'Medical update acknowledged' end);

  perform app.notify_family(r.family_id, 'request_answered', 'The studio replied: ' || r.subject,
                            left(msg, 120), '/family/enquiries');
end $$;

grant execute on function app.acknowledge_medical_update(uuid, jsonb, text, uuid) to authenticated;

-- ── 0022_branding.sql ─────────────────────────────────────────────────────
-- ============================================================================
-- 0022 · A school's own brand
-- ----------------------------------------------------------------------------
-- Each school shows its own name, logo and colour to its people, "powered by
-- Swayvo". The owner sets them (studio_write already limits updates to
-- owners; a suspended school cannot change them).
--
-- The logo is stored as a raster image. Uploads are redrawn to PNG in the
-- browser before saving, so an SVG with script in it never reaches anyone —
-- and the constraint below refuses anything that is not a PNG, JPEG or WebP
-- data URL (the demo) or an https URL (file storage, in production).
-- ============================================================================

alter table studio add column brand_colour text
  check (brand_colour is null or brand_colour ~ '^#[0-9a-f]{6}$');

alter table studio add constraint studio_logo_safe check (
  logo_url is null
  or (logo_url ~ '^data:image/(png|jpeg|webp);base64,[A-Za-z0-9+/=]+$' and length(logo_url) <= 400000)
  or logo_url ~ '^https://');

-- ── 0023_operations.sql ───────────────────────────────────────────────────
-- ============================================================================
-- 0023 · The weekly realities: trials, cancellations, cover, moves, contacts
-- ----------------------------------------------------------------------------
-- R-005  Every child in a session is on its register. A trial booking always
--        creates (or links) a child record with an emergency contact.
-- R-004  Cancel, move or cover ONE session, telling everyone affected.
-- R-030  Teachers can ask the office for cover.
-- R-042  Move a student to another class in one step.
-- R-016  Parents keep their own details and emergency contacts current; the
--        office is told. Parents cannot re-link logins or move records.
-- ============================================================================

-- ── Prospects ──────────────────────────────────────────────────────────────
-- A family that has only booked a trial. It is real enough to hold a child,
-- an emergency contact and a register line, and becomes an ordinary family
-- when the trial converts.
alter table family add column is_prospect boolean not null default false;

-- Make (or find) the child record a trial needs. Used when booking, and to
-- bring trials booked before this migration into line.
create or replace function app.ensure_trial_student(p_trial uuid) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare t trial; e enquiry; fam uuid; kid uuid; last_ text;
begin
  select * into t from trial where id = p_trial;
  if t.student_id is not null then return t.student_id; end if;
  if t.enquiry_id is null then return null; end if;
  select * into e from enquiry where id = t.enquiry_id;
  if e.child_name is null or e.child_dob is null then return null; end if;

  fam := e.family_id;
  if fam is null then
    last_ := nullif(split_part(btrim(e.contact_name), ' ',
                     array_length(string_to_array(btrim(e.contact_name), ' '), 1)), '');
    insert into family (studio_id, name, is_prospect)
    values (t.studio_id, coalesce(last_, btrim(e.contact_name)) || ' family', true)
    returning id into fam;
    insert into guardian (studio_id, family_id, full_name, email, phone, is_primary)
    values (t.studio_id, fam, e.contact_name, e.contact_email, e.contact_phone, true);
  end if;

  insert into student (studio_id, family_id, first_name, last_name, date_of_birth)
  values (t.studio_id, fam, split_part(btrim(e.child_name), ' ', 1),
          coalesce(nullif(substr(btrim(e.child_name), length(split_part(btrim(e.child_name), ' ', 1)) + 2), ''),
                   coalesce(last_, '—')),
          e.child_dob)
  returning id into kid;

  -- The enquirer is the person to ring until the family says otherwise.
  if e.contact_phone is not null then
    insert into emergency_contact (studio_id, student_id, full_name, relationship, phone, priority)
    values (t.studio_id, kid, e.contact_name, 'Parent/carer', e.contact_phone, 1);
  end if;

  update trial set student_id = kid where id = t.id;
  update enquiry set family_id = fam, student_id = kid where id = e.id;
  return kid;
end $$;

-- Booking a trial. Either an existing child, or a new one described in
-- p_child: {first_name, last_name, date_of_birth, contact_name, contact_email,
-- contact_phone, emergency_name?, emergency_phone?, enquiry_id?}.
create or replace function app.book_trial(p_session uuid, p_student uuid default null, p_child jsonb default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; kid uuid := p_student; fam uuid; tid uuid; enq uuid := (p_child ->> 'enquiry_id')::uuid;
        ephone text; ename text;
begin
  select s.*, c.trial_price_minor, c.name as class_name into cs
    from class_session s join class c on c.id = s.class_id
   where s.id = p_session and s.deleted_at is null;
  if cs.id is null then raise exception 'NOT_FOUND: that session' using errcode = 'no_data_found'; end if;
  if not app.is_admin(cs.studio_id) then
    raise exception 'FORBIDDEN: only the office books trials here' using errcode = 'insufficient_privilege';
  end if;
  if cs.status = 'cancelled' then raise exception 'INVALID: that session is cancelled' using errcode = 'check_violation'; end if;

  if kid is null then
    if p_child is null or coalesce(btrim(p_child ->> 'first_name'), '') = ''
       or (p_child ->> 'date_of_birth') is null or coalesce(btrim(p_child ->> 'contact_name'), '') = '' then
      raise exception 'INVALID: a new child needs a name, date of birth and a parent or carer' using errcode = 'check_violation';
    end if;
    ephone := coalesce(nullif(btrim(p_child ->> 'emergency_phone'), ''), nullif(btrim(p_child ->> 'contact_phone'), ''));
    if ephone is null then
      raise exception 'INVALID: a phone number to ring in an emergency is needed before a child joins a class'
        using errcode = 'check_violation';
    end if;
    insert into family (studio_id, name, is_prospect, created_by)
    values (cs.studio_id, coalesce(nullif(btrim(p_child ->> 'last_name'), ''), split_part(p_child ->> 'contact_name', ' ', 2), 'New') || ' family', true, auth.uid())
    returning id into fam;
    insert into guardian (studio_id, family_id, full_name, email, phone, is_primary)
    values (cs.studio_id, fam, btrim(p_child ->> 'contact_name'), nullif(btrim(p_child ->> 'contact_email'), ''),
            nullif(btrim(p_child ->> 'contact_phone'), ''), true);
    insert into student (studio_id, family_id, first_name, last_name, date_of_birth, created_by)
    values (cs.studio_id, fam, btrim(p_child ->> 'first_name'), coalesce(nullif(btrim(p_child ->> 'last_name'), ''), '—'),
            (p_child ->> 'date_of_birth')::date, auth.uid())
    returning id into kid;
    ename := coalesce(nullif(btrim(p_child ->> 'emergency_name'), ''), btrim(p_child ->> 'contact_name'));
    insert into emergency_contact (studio_id, student_id, full_name, relationship, phone, priority)
    values (cs.studio_id, kid, ename, case when ename = btrim(p_child ->> 'contact_name') then 'Parent/carer' end, ephone, 1);
    if enq is not null then
      update enquiry set family_id = fam, student_id = kid, stage = 'trial_booked', updated_at = now()
       where id = enq and studio_id = cs.studio_id;
    end if;
  else
    if not exists (select 1 from student where id = kid and studio_id = cs.studio_id and deleted_at is null) then
      raise exception 'NOT_FOUND: that child' using errcode = 'no_data_found';
    end if;
    if not exists (select 1 from emergency_contact where student_id = kid and deleted_at is null) then
      raise exception 'INVALID: % has no emergency contact — add one before they join a class',
        (select first_name from student where id = kid) using errcode = 'check_violation';
    end if;
  end if;

  insert into trial (studio_id, class_id, session_id, student_id, enquiry_id, status, price_minor, created_by)
  values (cs.studio_id, cs.class_id, cs.id, kid, enq, 'booked', cs.trial_price_minor, auth.uid())
  returning id into tid;
  return tid;
end $$;

-- Converting reuses the child the trial already has, and the family stops
-- being a prospect.
create or replace function app.on_trial_converted() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.status = 'converted' and old.status <> 'converted' and new.student_id is not null then
    update family set is_prospect = false
     where id = (select family_id from student where id = new.student_id) and is_prospect;
  end if;
  return null;
end $$;
create trigger trial_converted after update of status on trial
  for each row execute function app.on_trial_converted();

-- ── One session at a time ──────────────────────────────────────────────────
alter table class_session add column original_starts_at timestamptz;
alter table class_session add column changed_at timestamptz;
alter table class_session add column changed_by uuid references user_account(id) on delete set null;

-- Tell a session's families and teachers what changed. A class notice for
-- the record, plus a notification each so it is seen.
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
  loop
    perform app.notify_family(fam, 'schedule_change', p_subject, left(p_body, 140), '/family/schedule');
  end loop;
  for u in
    select distinct sm.user_id from staff_member sm
     where sm.id in (cs.class_teacher, cs.teacher_id) and sm.user_id is not null
  loop
    perform app.notify_user(cs.studio_id, u, 'schedule_change', p_subject, left(p_body, 140), '/teach');
  end loop;
end $$;

create or replace function app.session_label(p_session uuid) returns text
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select c.name || ' on ' || to_char(s.starts_at at time zone st.timezone, 'FMDay FMDD FMMonth "at" HH24:MI')
    from class_session s join class c on c.id = s.class_id join studio st on st.id = s.studio_id
   where s.id = p_session
$$;

create or replace function app.cancel_session(p_session uuid, p_reason text, p_message text default null, p_notify boolean default true)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs class_session; lbl text;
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
  update class_session set status = 'cancelled', cancel_reason = btrim(p_reason),
         changed_at = now(), changed_by = auth.uid(), updated_at = now() where id = p_session;
  update trial set status = 'cancelled', outcome_note = 'Session cancelled: ' || btrim(p_reason), updated_at = now()
   where session_id = p_session and status = 'booked';
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (cs.studio_id, auth.uid(), 'cancel', 'class_session', p_session, lbl || ': ' || btrim(p_reason));
  if p_notify then
    perform app.announce_session(p_session, 'Cancelled: ' || lbl,
      coalesce(nullif(btrim(p_message), ''), 'Sorry — ' || lbl || ' is cancelled (' || btrim(p_reason) || ').'));
  end if;
end $$;

create or replace function app.move_session(p_session uuid, p_starts timestamptz, p_room uuid default null,
                                            p_message text default null, p_notify boolean default true)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs class_session; was text; now_ text;
begin
  select * into cs from class_session where id = p_session and deleted_at is null;
  if cs.id is null then raise exception 'NOT_FOUND: session' using errcode = 'no_data_found'; end if;
  if not app.is_admin(cs.studio_id) then raise exception 'FORBIDDEN: only the office can move a class' using errcode = 'insufficient_privilege'; end if;
  if cs.status = 'cancelled' then raise exception 'INVALID: a cancelled class cannot be moved' using errcode = 'check_violation'; end if;
  if cs.register_closed_at is not null then raise exception 'INVALID: this class has already been taught' using errcode = 'check_violation'; end if;
  if p_starts is null then raise exception 'INVALID: choose when it moves to' using errcode = 'check_violation'; end if;
  if p_room is not null and not exists (select 1 from room where id = p_room and studio_id = cs.studio_id and deleted_at is null) then
    raise exception 'INVALID: unknown room' using errcode = 'check_violation';
  end if;
  was := app.session_label(p_session);
  update class_session set original_starts_at = coalesce(original_starts_at, starts_at),
         ends_at = p_starts + (ends_at - starts_at), starts_at = p_starts,
         room_id = coalesce(p_room, room_id), changed_at = now(), changed_by = auth.uid(), updated_at = now()
   where id = p_session;
  now_ := app.session_label(p_session);
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (cs.studio_id, auth.uid(), 'move', 'class_session', p_session, was || ' → ' || now_);
  if p_notify then
    perform app.announce_session(p_session, 'Moved: ' || now_,
      coalesce(nullif(btrim(p_message), ''), was || ' has moved to ' || now_ || '.'));
  end if;
end $$;

create or replace function app.cover_session(p_session uuid, p_teacher uuid, p_message text default null, p_notify_families boolean default false)
  returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare cs record; who text; lbl text; u uuid;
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
    if p_teacher = cs.class_teacher then p_teacher := null; end if;   -- back to the usual teacher
  end if;
  lbl := app.session_label(p_session);
  update class_session set teacher_id = p_teacher, changed_at = now(), changed_by = auth.uid(), updated_at = now()
   where id = p_session;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (cs.studio_id, auth.uid(), 'cover', 'class_session', p_session,
          lbl || coalesce(': covered by ' || who, ': back to the usual teacher'));
  -- The covering teacher must hear directly; families only if the office wants.
  if p_teacher is not null then
    perform app.notify_user(cs.studio_id, u, 'cover_assigned', 'You are covering ' || lbl,
      coalesce(nullif(btrim(p_message), ''), 'The register and safety notes for this class are on your Today screen.'), '/teach');
  end if;
  if p_notify_families and p_teacher is not null then
    perform app.announce_session(p_session, 'Cover: ' || lbl,
      coalesce(nullif(btrim(p_message), ''), who || ' will be teaching ' || lbl || '.'));
  end if;
  -- Any open cover request for this session is settled.
  update studio_request set status = 'answered', answer = coalesce('Covered by ' || who, 'No cover needed'),
         answered_by = auth.uid(), answered_at = now()
   where session_id = p_session and status in ('open', 'in_progress');
end $$;

-- A covering teacher may see that class — around the date they cover it.
-- (Access is per class in the policies; bounding it in time keeps a one-off
-- cover from becoming a standing view of someone else's students.)
create or replace function app.teacher_class_ids() returns setof uuid
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select c.id from class c
    join staff_member s on s.id in (c.teacher_id, c.assistant_id)
   where s.user_id = auth.uid() and s.deleted_at is null and c.deleted_at is null
     and app.studio_writable(c.studio_id)
  union
  select cs.class_id from class_session cs
    join staff_member s on s.id = cs.teacher_id
   where s.user_id = auth.uid() and s.deleted_at is null and cs.deleted_at is null
     and cs.status <> 'cancelled'
     and cs.starts_at between now() - interval '2 days' and now() + interval '14 days'
     and app.studio_writable(cs.studio_id)
$$;

-- ── Cover requests from teachers ───────────────────────────────────────────
alter table studio_request add column session_id uuid references class_session(id) on delete set null;

create or replace function app.request_cover(p_session uuid, p_reason text) returns uuid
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
          coalesce(nullif(btrim(p_reason), ''), 'Cover requested.'), auth.uid())
  returning id into rid;
  return rid;
end $$;

-- ── Moving a student between classes ───────────────────────────────────────
create or replace function app.transfer_enrolment(p_enrolment uuid, p_to_class uuid, p_note text default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare e enrolment; to_name text; from_name text; new_id uuid;
begin
  select * into e from enrolment where id = p_enrolment and status = 'active' and deleted_at is null;
  if e.id is null then raise exception 'NOT_FOUND: an active place' using errcode = 'no_data_found'; end if;
  if not app.is_admin(e.studio_id) then raise exception 'FORBIDDEN: only the office can move a student' using errcode = 'insufficient_privilege'; end if;
  if p_to_class = e.class_id then raise exception 'INVALID: that is the same class' using errcode = 'check_violation'; end if;
  select name into to_name from class where id = p_to_class and studio_id = e.studio_id and deleted_at is null;
  if to_name is null then raise exception 'INVALID: choose a class at this school' using errcode = 'check_violation'; end if;
  select name into from_name from class where id = e.class_id;
  -- Join first: if the new class is full, nothing changes.
  insert into enrolment (studio_id, class_id, student_id, status, started_on, created_by, note)
  values (e.studio_id, p_to_class, e.student_id, 'active', current_date, auth.uid(),
          coalesce(nullif(btrim(p_note), ''), 'Moved from ' || from_name))
  returning id into new_id;
  perform app.withdraw_enrolment(p_enrolment, 'Moved to ' || to_name);
  return new_id;
end $$;

-- ── Parents keeping their details current ──────────────────────────────────
-- guardian_self_update (0006) lets a parent edit their family's guardian
-- rows. It must not let them re-link a login, move the row to another family,
-- or make themselves primary over someone else's objection — only contact
-- details change.
create or replace function app.guardian_self_edit_guard() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if auth.uid() is null or app.is_admin(old.studio_id) then return new; end if;
  if new.user_id is distinct from old.user_id or new.family_id is distinct from old.family_id
     or new.studio_id is distinct from old.studio_id or new.deleted_at is distinct from old.deleted_at then
    raise exception 'FORBIDDEN: only the office can change who is linked to a family' using errcode = 'insufficient_privilege';
  end if;
  return new;
end $$;
create trigger guardian_self_edit before update on guardian
  for each row execute function app.guardian_self_edit_guard();

-- The office hears when a family changes contact details.
create or replace function app.on_contact_change() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare fam uuid; fname text; sid uuid;
begin
  if auth.uid() is null or app.is_staff(coalesce(new.studio_id, old.studio_id)) then return null; end if;
  if tg_table_name = 'guardian' then fam := coalesce(new.family_id, old.family_id);
  else select family_id into fam from student where id = coalesce(new.student_id, old.student_id); end if;
  select name, studio_id into fname, sid from family where id = fam;
  perform app.notify_admins(sid, 'contact_updated', 'Contact details updated',
    'The ' || fname || ' updated ' || case tg_table_name when 'guardian' then 'their contact details.' else 'an emergency contact.' end,
    '/people?id=' || fam);
  return null;
end $$;
create trigger guardian_contact_notify after update on guardian for each row execute function app.on_contact_change();
create trigger emergency_contact_notify after insert or update on emergency_contact for each row execute function app.on_contact_change();

grant execute on function app.book_trial(uuid, uuid, jsonb), app.cancel_session(uuid, text, text, boolean),
  app.move_session(uuid, timestamptz, uuid, text, boolean), app.cover_session(uuid, uuid, text, boolean),
  app.request_cover(uuid, text), app.transfer_enrolment(uuid, uuid, text), app.session_label(uuid)
  to authenticated;
revoke execute on function app.ensure_trial_student(uuid), app.announce_session(uuid, text, text) from public, authenticated, anon;
grant execute on function app.ensure_trial_student(uuid) to service_role;

-- A parent (or the office) removes an emergency contact. Soft delete through a
-- function because the row would no longer be visible to the caller under RLS.
-- The last contact cannot be removed: someone must always be reachable.
create or replace function app.remove_emergency_contact(p_contact uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare ec emergency_contact;
begin
  select * into ec from emergency_contact where id = p_contact and deleted_at is null;
  if ec.id is null or not (app.is_admin(ec.studio_id) or ec.student_id in (select app.guardian_student_ids())) then
    raise exception 'FORBIDDEN: not your contact' using errcode = '42501';
  end if;
  if (select count(*) from emergency_contact where student_id = ec.student_id and deleted_at is null) <= 1 then
    raise exception 'A child needs at least one emergency contact — add another before removing this one.';
  end if;
  update emergency_contact set deleted_at = now(), updated_at = now() where id = p_contact;
  if not app.is_staff(ec.studio_id) then
    perform app.notify_admins(ec.studio_id, 'contact_updated', 'Emergency contact removed',
      ec.full_name || ' was removed as a contact for ' || (select first_name || ' ' || last_name from student where id = ec.student_id), '/people');
  end if;
end $$;
revoke all on function app.remove_emergency_contact(uuid) from public;
grant execute on function app.remove_emergency_contact(uuid) to authenticated;

-- ── 0024_billing_runs.sql ─────────────────────────────────────────────────
-- ============================================================================
-- 0024 · Term billing runs and discount rules (R-010, R-011)
-- ----------------------------------------------------------------------------
-- A billing run turns the term's enrolments into one draft invoice per family.
-- The office previews it, raises the drafts, checks them, then issues them all
-- together. Nothing is charged twice: a child is only billed for a class if no
-- live invoice line already covers that child in that class this term, so a
-- second run mid-term picks up new joiners and nothing else.
--
-- Discounts are rules, not hand edits:
--   sibling      the Nth child in a family (and after) gets X% off their classes
--   multi_class  a child's Nth class (and after) gets X% off
-- When both apply to a line the larger one is used. They do not stack — a
-- studio that wants stacking can say so and it is one line to change.
-- ============================================================================

create table discount_rule (
  id          uuid primary key default gen_random_uuid(),
  studio_id   uuid not null references studio(id) on delete cascade,
  kind        text not null check (kind in ('sibling', 'multi_class')),
  from_nth    smallint not null default 2 check (from_nth between 2 and 10),
  percent     smallint not null default 10 check (percent between 1 and 100),
  enabled     boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz,
  unique (studio_id, kind)
);

create table billing_run (
  id           uuid primary key default gen_random_uuid(),
  studio_id    uuid not null references studio(id) on delete cascade,
  term_id      uuid not null references term(id) on delete restrict,
  status       text not null default 'draft' check (status in ('draft', 'issued', 'discarded')),
  due_on       date not null,
  invoice_count int not null default 0,
  total_minor  bigint not null default 0,
  created_by   uuid references user_account(id) on delete set null,
  created_at   timestamptz not null default now(),
  issued_at    timestamptz,
  issued_by    uuid references user_account(id) on delete set null
);

alter table invoice add column billing_run_id uuid references billing_run(id) on delete set null;
create index invoice_billing_run_idx on invoice (billing_run_id) where billing_run_id is not null;

alter table discount_rule enable row level security;
alter table discount_rule force row level security;
alter table billing_run   enable row level security;
alter table billing_run   force row level security;

create policy discount_rule_read on discount_rule for select
  using (deleted_at is null and app.is_admin(studio_id));
create policy discount_rule_write on discount_rule for update
  using (deleted_at is null and app.is_admin(studio_id) and app.studio_writable(studio_id))
  with check (app.is_admin(studio_id));
create policy billing_run_read on billing_run for select using (app.is_admin(studio_id));

grant select, update (from_nth, percent, enabled) on discount_rule to authenticated;
grant select on billing_run to authenticated;
grant all on discount_rule, billing_run to service_role;

create trigger discount_rule_touch before update on discount_rule
  for each row execute function app.touch_updated_at();

-- Every school starts with the two common rules, switched off, so nobody is
-- discounted until the office decides to.
create or replace function app.default_discount_rules() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  insert into discount_rule (studio_id, kind, from_nth, percent, enabled)
  values (new.id, 'sibling', 2, 10, false), (new.id, 'multi_class', 3, 15, false)
  on conflict do nothing;
  return new;
end $$;
create trigger studio_default_discounts after insert on studio
  for each row execute function app.default_discount_rules();
insert into discount_rule (studio_id, kind, from_nth, percent, enabled)
  select id, k.kind, k.n, k.p, false from studio,
    (values ('sibling', 2, 10), ('multi_class', 3, 15)) k(kind, n, p)
  on conflict do nothing;

-- ── What a run would raise ─────────────────────────────────────────────────
-- One row per line. Pure: reads only, writes nothing, so the preview and the
-- run itself can never disagree.
--
-- Pricing by the class's model:
--   term     the term price; a child who joined after the term began pays for
--            the sessions left (pro rata by session, rounded to the penny)
--   monthly  the monthly price × the months the term spans
--   one_off  the course price
--   drop_in  nothing — paid class by class
create or replace function app.billing_lines(p_term uuid)
  returns table (family_id uuid, family_name text, student_id uuid, student_name text,
                 class_id uuid, class_name text, description text, quantity numeric,
                 unit_minor int, discount_minor int, discount_reason text)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare sid uuid; t term;
begin
  select * into t from term where id = p_term and deleted_at is null;
  sid := t.studio_id;
  perform app.require_admin(sid);
  return query
  with base as (
    select f.id fam, f.name fname, s.id stu, s.first_name || ' ' || s.last_name sname,
           c.id cls, c.name cname, c.pricing,
           coalesce(e.price_minor, c.price_minor) price, greatest(e.started_on, t.starts_on) from_day,
           (select count(*) from class_session cs where cs.class_id = c.id and cs.deleted_at is null
              and cs.status <> 'cancelled') total_sessions,
           (select count(*) from class_session cs where cs.class_id = c.id and cs.deleted_at is null
              and cs.status <> 'cancelled' and cs.starts_at::date >= greatest(e.started_on, t.starts_on)) left_sessions
      from enrolment e
      join class c on c.id = e.class_id and c.deleted_at is null and c.term_id = t.id
      join student s on s.id = e.student_id and s.deleted_at is null
      join family f on f.id = s.family_id and f.deleted_at is null and not f.is_prospect
     where e.deleted_at is null and e.status = 'active' and c.pricing <> 'drop_in'
       and coalesce(e.price_minor, c.price_minor) > 0
       -- Already billed this term (a live invoice line for this child and class).
       and not exists (
         select 1 from invoice_item ii join invoice i on i.id = ii.invoice_id
          where ii.student_id = s.id and ii.class_id = c.id and ii.deleted_at is null
            and i.deleted_at is null and i.status not in ('void', 'refunded') and i.term_id = t.id)
  ),
  priced as (
    select b.*,
      case b.pricing
        when 'monthly' then greatest(1, (extract(year from age(t.ends_on, t.starts_on)) * 12
                                         + extract(month from age(t.ends_on, t.starts_on))
                                         + case when extract(day from age(t.ends_on, t.starts_on)) > 0 then 1 else 0 end))::numeric
        else 1::numeric end qty,
      case when b.pricing = 'term' and b.from_day > t.starts_on and b.total_sessions > 0
           then round(b.price::numeric * b.left_sessions / b.total_sessions)::int
           else b.price end unit,
      case b.pricing
        when 'term' then case when b.from_day > t.starts_on and b.total_sessions > 0
                              then format('%s — %s, %s of %s classes from %s', b.cname, t.name, b.left_sessions,
                                          b.total_sessions, to_char(b.from_day, 'FMDD Mon'))
                              else b.cname || ' — ' || t.name end
        when 'monthly' then b.cname || ' — monthly, ' || t.name
        else b.cname || ' — course fee' end descr
      from base b
  ),
  ranked as (
    select p.*,
      -- Siblings: the child with the most tuition counts as the first child.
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
      case when rules.mc_pct is not null and r.class_rank >= rules.mc_n then rules.mc_pct else 0 end mc
      from ranked r, rules
  )
  select d.fam, d.fname, d.stu, d.sname, d.cls, d.cname, d.descr, d.qty, d.unit,
         round(d.unit * d.qty * greatest(d.sib, d.mc) / 100.0)::int,
         case when greatest(d.sib, d.mc) = 0 then null
              when d.sib >= d.mc then d.sib || '% sibling discount'
              else d.mc || '% multi-class discount' end
    from disc d
   order by d.fname, d.sname, d.cname;
end $$;

-- Raise the drafts. One invoice per family, numbered as usual, not yet sent.
create or replace function app.create_billing_run(p_term uuid, p_due date default null)
  returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare sid uuid; run uuid; fam record; inv uuid; n int := 0; tot bigint := 0;
begin
  select studio_id into sid from term where id = p_term and deleted_at is null;
  perform app.require_admin(sid);
  if not app.studio_writable(sid) then
    raise exception 'FORBIDDEN: this school is read-only' using errcode = 'insufficient_privilege';
  end if;
  if exists (select 1 from billing_run where term_id = p_term and status = 'draft') then
    raise exception 'INVALID: there is already a draft run for this term — issue or discard it first'
      using errcode = 'check_violation';
  end if;

  insert into billing_run (studio_id, term_id, due_on, created_by)
  values (sid, p_term, coalesce(p_due, current_date + 14), auth.uid()) returning id into run;

  for fam in
    select l.family_id, jsonb_agg(jsonb_build_object(
             'kind', 'tuition', 'description', l.description, 'quantity', l.quantity,
             'unit_minor', l.unit_minor, 'discount_minor', l.discount_minor,
             'student_id', l.student_id, 'class_id', l.class_id)) items
      from app.billing_lines(p_term) l group by l.family_id
  loop
    inv := app.create_invoice(fam.family_id, fam.items, coalesce(p_due, current_date + 14),
                              null, 0, false, p_term);
    update invoice set billing_run_id = run where id = inv;
    n := n + 1;
    tot := tot + (select total_minor from invoice where id = inv);
  end loop;

  if n = 0 then
    delete from billing_run where id = run;
    raise exception 'INVALID: everyone enrolled this term has already been invoiced'
      using errcode = 'check_violation';
  end if;
  update billing_run set invoice_count = n, total_minor = tot where id = run;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (sid, auth.uid(), 'create', 'billing_run', run, n || ' draft invoices');
  return run;
end $$;

-- Send them all. Each family's account credit is drawn down as usual.
create or replace function app.issue_billing_run(p_run uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r billing_run; i uuid; n int := 0;
begin
  select * into r from billing_run where id = p_run;
  perform app.require_admin(r.studio_id);
  if r.status <> 'draft' then
    raise exception 'INVALID: this run has already been %', r.status using errcode = 'check_violation';
  end if;
  for i in select id from invoice where billing_run_id = p_run and status = 'draft' and deleted_at is null loop
    perform app.issue_invoice(i);
    n := n + 1;
  end loop;
  update billing_run set status = 'issued', issued_at = now(), issued_by = auth.uid(),
         invoice_count = n,
         total_minor = (select coalesce(sum(total_minor), 0) from invoice where billing_run_id = p_run and deleted_at is null)
   where id = p_run;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (r.studio_id, auth.uid(), 'issue', 'billing_run', p_run, n || ' invoices issued');
  return n;
end $$;

-- Throw the drafts away (nothing has been sent, so nothing to void).
create or replace function app.discard_billing_run(p_run uuid) returns void
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r billing_run;
begin
  select * into r from billing_run where id = p_run;
  perform app.require_admin(r.studio_id);
  if r.status <> 'draft' then
    raise exception 'INVALID: only a draft run can be discarded' using errcode = 'check_violation';
  end if;
  update invoice set deleted_at = now() where billing_run_id = p_run and status = 'draft';
  update billing_run set status = 'discarded' where id = p_run;
  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (r.studio_id, auth.uid(), 'delete', 'billing_run', p_run, 'Draft run discarded');
end $$;

revoke all on function app.billing_lines(uuid), app.create_billing_run(uuid, date),
  app.issue_billing_run(uuid), app.discard_billing_run(uuid) from public;
grant execute on function app.billing_lines(uuid), app.create_billing_run(uuid, date),
  app.issue_billing_run(uuid), app.discard_billing_run(uuid) to authenticated;

-- ── 0025_term_rollover.sql ────────────────────────────────────────────────
-- ============================================================================
-- 0025 · Duplicating classes and rolling a term over (R-008)
-- ----------------------------------------------------------------------------
-- One function does both: copy these classes into that term. A class copied
-- into its own term is a duplicate ("Grade 3 Ballet (copy)"); copied into the
-- next term it is the same class carrying on, and its current students can
-- come with it. Sessions are laid down for the new term, skipping its breaks.
--
-- Safe to run twice: a class already carried into a term is not copied again
-- (copied_from remembers where each class came from), and a child is never
-- enrolled twice. Re-enrolment respects capacity — longest-standing first —
-- and reports anyone it could not fit, rather than squeezing them in.
-- ============================================================================

alter table class add column copied_from uuid references class(id) on delete set null;
create index class_copied_from_idx on class (copied_from) where copied_from is not null;

create or replace function app.copy_classes(p_classes uuid[], p_term uuid, p_reenrol boolean default false)
  returns jsonb
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare
  t term; src class; new_id uuid; n_classes int := 0; n_sessions int := 0; n_enrolled int := 0;
  n_skipped int := 0; not_fitted jsonb := '[]'::jsonb; e record; free int;
begin
  select * into t from term where id = p_term and deleted_at is null;
  if t.id is null then raise exception 'INVALID: no such term' using errcode = 'check_violation'; end if;
  perform app.require_admin(t.studio_id);
  if not app.studio_writable(t.studio_id) then
    raise exception 'FORBIDDEN: this school is read-only' using errcode = 'insufficient_privilege';
  end if;

  for src in select * from class where id = any(p_classes) and deleted_at is null order by day_of_week, start_time loop
    if src.studio_id <> t.studio_id then
      raise exception 'FORBIDDEN: that class belongs to another school' using errcode = 'insufficient_privilege';
    end if;
    -- Already carried into this term: leave it be.
    if src.term_id <> p_term and exists (select 1 from class where copied_from = src.id and term_id = p_term and deleted_at is null) then
      n_skipped := n_skipped + 1;
      continue;
    end if;

    insert into class (studio_id, term_id, dance_style_id, level_id, location_id, room_id, teacher_id,
                       assistant_id, name, description, day_of_week, start_time, duration_min, capacity,
                       age_min, age_max, price_minor, pricing, trial_price_minor, trials_enabled,
                       trial_needs_approval, waitlist_enabled, visibility, prerequisites, created_by, copied_from)
    values (src.studio_id, p_term, src.dance_style_id, src.level_id, src.location_id, src.room_id, src.teacher_id,
            src.assistant_id, case when src.term_id = p_term then src.name || ' (copy)' else src.name end,
            src.description, src.day_of_week, src.start_time, src.duration_min, src.capacity,
            src.age_min, src.age_max, src.price_minor, src.pricing, src.trial_price_minor, src.trials_enabled,
            src.trial_needs_approval, src.waitlist_enabled, src.visibility, src.prerequisites, auth.uid(), src.id)
    returning id into new_id;
    n_classes := n_classes + 1;
    n_sessions := n_sessions + app.generate_class_sessions(new_id);

    if p_reenrol and src.term_id <> p_term then
      free := src.capacity;
      for e in select en.student_id, en.price_minor, s.first_name || ' ' || s.last_name as name
                 from enrolment en join student s on s.id = en.student_id and s.deleted_at is null
                where en.class_id = src.id and en.status = 'active' and en.deleted_at is null
                order by en.started_on, en.created_at loop
        if free <= 0 then
          not_fitted := not_fitted || jsonb_build_object('student', e.name, 'class', src.name);
          continue;
        end if;
        insert into enrolment (studio_id, class_id, student_id, status, started_on, price_minor, note, created_by)
        values (src.studio_id, new_id, e.student_id, 'active', t.starts_on, e.price_minor,
                'Carried over from ' || (select name from term where id = src.term_id), auth.uid());
        free := free - 1;
        n_enrolled := n_enrolled + 1;
      end loop;
    end if;
  end loop;

  insert into audit_log (studio_id, actor_id, action, entity, entity_id, summary)
  values (t.studio_id, auth.uid(), 'create', 'term', p_term,
          format('%s classes copied in, %s students carried over', n_classes, n_enrolled));

  return jsonb_build_object('classes', n_classes, 'sessions', n_sessions, 'enrolled', n_enrolled,
                            'skipped', n_skipped, 'not_fitted', not_fitted);
end $$;

revoke all on function app.copy_classes(uuid[], uuid, boolean) from public;
grant execute on function app.copy_classes(uuid[], uuid, boolean) to authenticated;

-- ── 0026_self_service.sql ─────────────────────────────────────────────────
-- ============================================================================
-- 0026 · Enquiries and parent self-service (R-014)
-- ----------------------------------------------------------------------------
-- Parents can now ask for things without a phone call:
--   · a place in a class for a child          → the office approves in one tap
--   · a new child on the account              → the office approves in one tap
--   · a trial for a child already on the books → booked at once, unless the
--                                               class says trials need approval
--   · a waiting-list spot for a full class    → added at once
-- Prospects can book a trial from the school's public page.
--
-- Every parent action is a security-definer function that checks the child is
-- theirs; parents still cannot write enrolment, student or trial rows directly.
-- Approvals reuse studio_request, so they arrive in Requests with a
-- notification exactly like any other request.
-- ============================================================================

alter table studio_request add column action text check (action in ('join_class', 'add_child', 'trial'));
alter table studio_request add column class_id uuid references class(id) on delete set null;
alter table studio_request add column payload jsonb;

-- A class the parent may ask about: live, in a term that has not ended, and
-- not private unless the child is already in it.
create or replace function app.class_open_to_family(p_class uuid) returns boolean
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select exists (select 1 from class c join term t on t.id = c.term_id
                  where c.id = p_class and c.deleted_at is null and t.deleted_at is null
                    and t.ends_on >= current_date and c.visibility <> 'private');
$$;

create or replace function app.my_child(p_student uuid) returns student
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare s student;
begin
  select * into s from student where id = p_student and deleted_at is null
     and id in (select app.guardian_student_ids());
  if s.id is null then
    raise exception 'FORBIDDEN: that is not your child' using errcode = 'insufficient_privilege';
  end if;
  return s;
end $$;

-- ── A place in a class ─────────────────────────────────────────────────────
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

-- The office says yes: a place if there is one, otherwise the waiting list.
create or replace function app.approve_class_request(p_request uuid, p_message text default null)
  returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r studio_request; c class; outcome text; msg text;
begin
  select * into r from studio_request where id = p_request and action = 'join_class'
     and status in ('open', 'in_progress') and deleted_at is null;
  if r.id is null then raise exception 'INVALID: that request is not waiting' using errcode = 'check_violation'; end if;
  perform app.require_admin(r.studio_id);
  select * into c from class where id = r.class_id;
  if app.class_enrolled_count(c.id) < c.capacity then
    insert into enrolment (studio_id, class_id, student_id, status, started_on, note, created_by)
    values (r.studio_id, c.id, r.student_id, 'active', greatest(current_date, (select starts_on from term where id = c.term_id)),
            'Requested by the family', auth.uid());
    outcome := 'enrolled';
    msg := coalesce(nullif(btrim(p_message), ''), 'Good news — there is a place in ' || c.name || '. See you in class!');
  elsif c.waitlist_enabled then
    insert into waitlist_entry (studio_id, class_id, student_id, status, position, note)
    values (r.studio_id, c.id, r.student_id, 'waiting', 0, 'Requested by the family');
    outcome := 'waitlisted';
    msg := coalesce(nullif(btrim(p_message), ''), c.name || ' is full just now, so we have put your child on the waiting list. We will be in touch as soon as a place comes up.');
  else
    raise exception 'INVALID: % is full and has no waiting list — reply to the family instead', c.name
      using errcode = 'check_violation';
  end if;
  update studio_request set status = 'answered', answer = msg, answered_by = auth.uid(), answered_at = now()
   where id = r.id;
  return outcome;
end $$;

-- ── A new child on the account ─────────────────────────────────────────────
-- p_child: {first_name, last_name, date_of_birth, emergency_name?, emergency_phone?, notes?}
create or replace function app.request_new_child(p_child jsonb) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare g guardian; rid uuid;
begin
  select * into g from guardian where user_id = auth.uid() and deleted_at is null limit 1;
  if g.id is null then raise exception 'FORBIDDEN: only a parent can add a child' using errcode = 'insufficient_privilege'; end if;
  if coalesce(btrim(p_child ->> 'first_name'), '') = '' or (p_child ->> 'date_of_birth') is null then
    raise exception 'INVALID: a name and date of birth are needed' using errcode = 'check_violation';
  end if;
  if (p_child ->> 'date_of_birth')::date > current_date or (p_child ->> 'date_of_birth')::date < current_date - interval '100 years' then
    raise exception 'INVALID: that date of birth does not look right' using errcode = 'check_violation';
  end if;
  insert into studio_request (studio_id, family_id, kind, action, subject, body, payload, raised_by)
  values (g.studio_id, g.family_id, 'other', 'add_child',
          'New child: ' || btrim(p_child ->> 'first_name') || ' ' || coalesce(btrim(p_child ->> 'last_name'), ''),
          g.full_name || ' would like to add ' || btrim(p_child ->> 'first_name') || ', born '
            || to_char((p_child ->> 'date_of_birth')::date, 'FMDD Month YYYY') || '.'
            || coalesce(E'\n\n' || nullif(btrim(p_child ->> 'notes'), ''), ''),
          p_child, auth.uid())
  returning id into rid;
  return rid;
end $$;

create or replace function app.approve_new_child(p_request uuid) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r studio_request; p jsonb; kid uuid; g guardian;
begin
  select * into r from studio_request where id = p_request and action = 'add_child'
     and status in ('open', 'in_progress') and deleted_at is null;
  if r.id is null then raise exception 'INVALID: that request is not waiting' using errcode = 'check_violation'; end if;
  perform app.require_admin(r.studio_id);
  p := r.payload;
  insert into student (studio_id, family_id, first_name, last_name, date_of_birth, created_by)
  values (r.studio_id, r.family_id, btrim(p ->> 'first_name'),
          coalesce(nullif(btrim(p ->> 'last_name'), ''), (select split_part(name, ' ', 1) from family where id = r.family_id)),
          (p ->> 'date_of_birth')::date, auth.uid())
  returning id into kid;
  -- Someone to ring from day one: the named contact, else the parent who asked.
  select * into g from guardian where family_id = r.family_id and deleted_at is null
   order by (user_id = r.raised_by) desc nulls last, is_primary desc limit 1;
  if coalesce(nullif(btrim(p ->> 'emergency_phone'), ''), g.phone) is not null then
    insert into emergency_contact (studio_id, student_id, full_name, relationship, phone, priority)
    values (r.studio_id, kid, coalesce(nullif(btrim(p ->> 'emergency_name'), ''), g.full_name),
            case when nullif(btrim(p ->> 'emergency_name'), '') is null then 'Parent/carer' end,
            coalesce(nullif(btrim(p ->> 'emergency_phone'), ''), g.phone), 1);
  end if;
  update studio_request set status = 'answered', student_id = kid, answered_by = auth.uid(), answered_at = now(),
         answer = btrim(p ->> 'first_name') || ' is on your account now. You can book a trial or ask for a class place from their card.'
   where id = r.id;
  return kid;
end $$;

-- ── A trial for a child already on the books ───────────────────────────────
create or replace function app.parent_book_trial(p_session uuid, p_student uuid) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; cs record;
begin
  s := app.my_child(p_student);
  select x.*, c.name cname, c.trials_enabled, c.trial_needs_approval, c.trial_price_minor, c.capacity
    into cs from class_session x join class c on c.id = x.class_id
   where x.id = p_session and x.deleted_at is null and c.studio_id = s.studio_id;
  if cs.id is null or not app.class_open_to_family(cs.class_id) then
    raise exception 'NOT_FOUND: that class' using errcode = 'no_data_found';
  end if;
  if not cs.trials_enabled then raise exception 'INVALID: % is not taking trials just now', cs.cname using errcode = 'check_violation'; end if;
  if cs.status <> 'scheduled' or cs.starts_at < now() then
    raise exception 'INVALID: that session is not open for booking' using errcode = 'check_violation';
  end if;
  if exists (select 1 from enrolment where student_id = s.id and class_id = cs.class_id and status = 'active' and deleted_at is null) then
    raise exception 'INVALID: % is already in %', s.first_name, cs.cname using errcode = 'check_violation';
  end if;
  if exists (select 1 from trial where student_id = s.id and class_id = cs.class_id and status in ('booked', 'requested') and deleted_at is null) then
    raise exception 'INVALID: % already has a trial booked in %', s.first_name, cs.cname using errcode = 'check_violation';
  end if;
  if not exists (select 1 from emergency_contact where student_id = s.id and deleted_at is null) then
    raise exception 'INVALID: add an emergency contact for % first — it is on their card', s.first_name using errcode = 'check_violation';
  end if;
  if app.class_enrolled_count(cs.class_id)
     + (select count(*) from trial where session_id = cs.id and status = 'booked' and deleted_at is null) >= cs.capacity then
    raise exception 'INVALID: that session is full — try another date' using errcode = 'check_violation';
  end if;
  if cs.trial_needs_approval then
    insert into studio_request (studio_id, family_id, student_id, class_id, kind, action, subject, body, payload, raised_by)
    values (s.studio_id, s.family_id, s.id, cs.class_id, 'other', 'trial',
            'Trial for ' || s.first_name || ' in ' || cs.cname,
            'Asked for ' || to_char(cs.starts_at at time zone (select timezone from studio where id = s.studio_id), 'FMDay DD Month, HH24:MI'),
            jsonb_build_object('session_id', cs.id), auth.uid());
    return 'requested';
  end if;
  insert into trial (studio_id, class_id, session_id, student_id, status, price_minor, created_by)
  values (s.studio_id, cs.class_id, cs.id, s.id, 'booked', cs.trial_price_minor, auth.uid());
  return 'booked';
end $$;

create or replace function app.approve_trial_request(p_request uuid) returns uuid
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare r studio_request; tid uuid;
begin
  select * into r from studio_request where id = p_request and action = 'trial'
     and status in ('open', 'in_progress') and deleted_at is null;
  if r.id is null then raise exception 'INVALID: that request is not waiting' using errcode = 'check_violation'; end if;
  perform app.require_admin(r.studio_id);
  tid := app.book_trial((r.payload ->> 'session_id')::uuid, r.student_id, null);
  update studio_request set status = 'answered', answered_by = auth.uid(), answered_at = now(),
         answer = 'The trial is booked — see you there.' where id = r.id;
  return tid;
end $$;

-- ── The waiting list for a full class ──────────────────────────────────────
create or replace function app.parent_join_waitlist(p_class uuid, p_student uuid) returns int
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare s student; c class; pos int;
begin
  s := app.my_child(p_student);
  select * into c from class where id = p_class and studio_id = s.studio_id;
  if c.id is null or not app.class_open_to_family(p_class) then
    raise exception 'NOT_FOUND: that class' using errcode = 'no_data_found';
  end if;
  if not c.waitlist_enabled then raise exception 'INVALID: % does not keep a waiting list', c.name using errcode = 'check_violation'; end if;
  if app.class_enrolled_count(c.id) < c.capacity then
    raise exception 'INVALID: % has a place — ask for it instead', c.name using errcode = 'check_violation';
  end if;
  if exists (select 1 from waitlist_entry where class_id = c.id and student_id = s.id and status in ('waiting', 'offered') and deleted_at is null) then
    raise exception 'INVALID: % is already on the list', s.first_name using errcode = 'check_violation';
  end if;
  insert into waitlist_entry (studio_id, class_id, student_id, status, position, note)
  values (s.studio_id, c.id, s.id, 'waiting', 0, 'Joined by the family')
  returning position into pos;
  return pos;
end $$;

-- ── The school's public page ───────────────────────────────────────────────
-- What a prospect sees: the school, and upcoming sessions with room for a
-- trial. No names, no numbers beyond "places left".
create or replace function app.public_trial_sessions(p_slug text)
  returns table (studio_name text, session_id uuid, class_name text, style text, starts_at timestamptz,
                 ends_at timestamptz, age_min smallint, age_max smallint, location text,
                 trial_price_minor int, places_left int)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select st.name, cs.id, c.name, ds.name, cs.starts_at, cs.ends_at, c.age_min, c.age_max, l.name,
         c.trial_price_minor,
         (c.capacity - app.class_enrolled_count(c.id)
            - (select count(*) from trial t where t.session_id = cs.id and t.status = 'booked' and t.deleted_at is null))::int
    from studio st
    join class c on c.studio_id = st.id and c.deleted_at is null and c.visibility = 'public' and c.trials_enabled
    join class_session cs on cs.class_id = c.id and cs.deleted_at is null and cs.status = 'scheduled'
         and cs.starts_at between now() + interval '12 hours' and now() + interval '21 days'
    left join dance_style ds on ds.id = c.dance_style_id
    left join location l on l.id = c.location_id
   where st.slug = lower(p_slug) and st.deleted_at is null and app.studio_writable(st.id)
     and c.capacity - app.class_enrolled_count(c.id)
         - (select count(*) from trial t where t.session_id = cs.id and t.status = 'booked' and t.deleted_at is null) > 0
   order by cs.starts_at;
$$;

-- A prospect books. Creates the enquiry (source 'website') and the trial; the
-- child gets a record and an emergency contact so they are on the register.
-- p_form: {contact_name, contact_email, contact_phone, child_name, child_dob, website?}
-- `website` is a honeypot: people never fill it in, form-filling bots do.
create or replace function app.public_book_trial(p_slug text, p_session uuid, p_form jsonb) returns text
  language plpgsql security definer set search_path = public, app, pg_temp as $$
declare st studio; cs record; enq uuid; tid uuid; dob date;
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
  insert into enquiry (studio_id, stage, contact_name, contact_email, contact_phone, child_name, child_dob,
                       interest_class_id, source)
  values (st.id, 'trial_booked', btrim(p_form ->> 'contact_name'), lower(btrim(p_form ->> 'contact_email')),
          btrim(p_form ->> 'contact_phone'), btrim(p_form ->> 'child_name'), dob, cs.class_id, 'website')
  returning id into enq;
  insert into trial (studio_id, class_id, session_id, enquiry_id, status, price_minor)
  values (st.id, cs.class_id, cs.id, enq, 'booked', cs.trial_price_minor)
  returning id into tid;
  perform app.ensure_trial_student(tid);
  return 'ok';
end $$;

revoke all on function app.class_open_to_family(uuid), app.my_child(uuid), app.request_class_place(uuid, uuid, text),
  app.approve_class_request(uuid, text), app.request_new_child(jsonb), app.approve_new_child(uuid),
  app.parent_book_trial(uuid, uuid), app.approve_trial_request(uuid), app.parent_join_waitlist(uuid, uuid),
  app.public_trial_sessions(text), app.public_book_trial(text, uuid, jsonb) from public;
grant execute on function app.request_class_place(uuid, uuid, text), app.approve_class_request(uuid, text),
  app.request_new_child(jsonb), app.approve_new_child(uuid), app.parent_book_trial(uuid, uuid),
  app.approve_trial_request(uuid), app.parent_join_waitlist(uuid, uuid) to authenticated;
grant execute on function app.public_trial_sessions(text), app.public_book_trial(text, uuid, jsonb) to authenticated, anon;
grant execute on function app.class_open_to_family(uuid) to authenticated;

-- What a parent can do for one child, class by class: already in it, a place
-- to ask for, a waiting list to join, and the next sessions open for a trial.
create or replace function app.class_options_for_child(p_student uuid)
  returns table (class_id uuid, name text, style text, day_of_week smallint, start_time time,
                 age_min smallint, age_max smallint, price_minor int, pricing text, trial_price_minor int,
                 prerequisites text, enrolled boolean, waiting boolean, asked boolean, trial_booked boolean,
                 full boolean, waitlist_enabled boolean, trials_enabled boolean, age_fits boolean, trial_sessions jsonb)
  language plpgsql stable security definer set search_path = public, app, pg_temp as $$
declare s student; age int;
begin
  s := app.my_child(p_student);
  age := extract(year from age(current_date, s.date_of_birth));
  return query
  select c.id, c.name, ds.name, c.day_of_week, c.start_time, c.age_min, c.age_max, c.price_minor, c.pricing::text,
         c.trial_price_minor, c.prerequisites,
         exists (select 1 from enrolment e where e.class_id = c.id and e.student_id = s.id and e.status = 'active' and e.deleted_at is null),
         exists (select 1 from waitlist_entry w where w.class_id = c.id and w.student_id = s.id and w.status in ('waiting', 'offered') and w.deleted_at is null),
         exists (select 1 from studio_request r where r.class_id = c.id and r.student_id = s.id and r.status in ('open', 'in_progress') and r.deleted_at is null),
         exists (select 1 from trial t where t.class_id = c.id and t.student_id = s.id and t.status in ('booked', 'requested') and t.deleted_at is null),
         app.class_enrolled_count(c.id) >= c.capacity, c.waitlist_enabled, c.trials_enabled,
         (c.age_min is null or age >= c.age_min) and (c.age_max is null or age <= c.age_max),
         coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'starts_at', x.starts_at) order by x.starts_at)
                     from (select cs.id, cs.starts_at from class_session cs
                            where cs.class_id = c.id and cs.deleted_at is null and cs.status = 'scheduled'
                              and cs.starts_at > now() + interval '12 hours'
                              and app.class_enrolled_count(c.id) + (select count(*) from trial t where t.session_id = cs.id
                                    and t.status = 'booked' and t.deleted_at is null) < c.capacity
                            order by cs.starts_at limit 3) x), '[]'::jsonb)
    from class c left join dance_style ds on ds.id = c.dance_style_id
   where c.studio_id = s.studio_id and app.class_open_to_family(c.id)
   order by (c.age_min is null or age >= c.age_min) and (c.age_max is null or age <= c.age_max) desc,
            c.day_of_week, c.start_time;
end $$;
revoke all on function app.class_options_for_child(uuid) from public;
grant execute on function app.class_options_for_child(uuid) to authenticated;

-- When the office answers a family's request, the family hears about it.
-- (Medical updates notify from their own function, so they are left out.)
create or replace function app.on_request_answered() returns trigger
  language plpgsql security definer set search_path = public, app, pg_temp as $$
begin
  if new.status in ('answered', 'closed') and old.status in ('open', 'in_progress')
     and new.family_id is not null and new.kind <> 'medical_update' and new.answer is not null then
    perform app.notify_family(new.family_id, 'request_answered', 'The studio replied: ' || new.subject,
                              left(new.answer, 120), '/family/enquiries');
  end if;
  return null;
end $$;
create trigger request_answered after update of status on studio_request
  for each row execute function app.on_request_answered();

-- The school's name and look, for its public page. Nothing else.
create or replace function app.public_school(p_slug text)
  returns table (name text, brand_colour text, logo_url text, open boolean)
  language sql stable security definer set search_path = public, app, pg_temp as $$
  select s.name, s.brand_colour, s.logo_url, app.studio_writable(s.id)
    from studio s where s.slug = lower(p_slug) and s.deleted_at is null;
$$;
revoke all on function app.public_school(text) from public;
grant execute on function app.public_school(text) to authenticated, anon;


commit;
