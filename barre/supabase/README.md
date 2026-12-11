# Loading Swayvo into Supabase

The files in `sql/` build Swayvo's whole database (all migrations, with every permission rule) in a Supabase
project. They are generated — rebuild them after any new migration with:

```sh
node scripts/build-supabase-sql.mjs --seed
```

They are for loading a **new, empty** project. A project already loaded gets new migrations with
`scripts/supabase-apply.mts` (below), never by running these files again.

They have been run in a Supabase-like database (sign-in functions owned by an admin role, run as a non-superuser) and
load cleanly; the permission checks behave as in the test suite.

## Run them in the SQL Editor (no tools needed)

1. Open the project in Supabase → **SQL Editor** → **New query**.
2. Open `sql/01-schema.sql` (on GitHub: open the file → **Raw** → select all → copy). Paste it into the editor and
   press **Run**. Wait for "Success. No rows returned".
3. Repeat, in order, for `02-schema.sql` … `06-schema.sql`. Each part is one transaction: if one fails, nothing in
   that part is kept — stop and send the error message.
4. **Staging only (optional):** run `99-demo-school.sql` to load the demo school, Northstar Dance Academy. It is
   synthetic data; never run it on a production project with real schools.

Then check: **Table Editor** lists about 130 tables, each marked as protected by RLS.

## Or with psql

```sh
for f in supabase/sql/*.sql; do psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f "$f" || break; done
```

`DATABASE_URL` is the project's connection string (Project Settings → Database), with the database password.

## What's different from the local database

Only one thing: Supabase already provides `auth.jwt()`, `auth.uid()` and `auth.role()` (they read the same
`request.jwt.claims` setting Swayvo uses), so Swayvo's own copies are created only when they are missing.

## New migrations: apply only what is new

A database loaded from these files has every migration up to the files' last one. From migration 0088 on, a hosted
database records what it has in `app.schema_migrations`, and `scripts/supabase-apply.mts` applies only the
migrations newer than that, each in its own transaction, recording each one.

**The first time** (staging was loaded from these files at 0087, before the record existed), say so once:

```sh
DATABASE_URL=<direct connection string, port 5432> npx tsx scripts/supabase-apply.mts --baseline 0087
```

That records 0001 … 0087 as applied and applies 0088 and 0089. **After that**, whenever a migration is added:

```sh
DATABASE_URL=… npx tsx scripts/supabase-apply.mts --dry-run   # what is pending
DATABASE_URL=… npx tsx scripts/supabase-apply.mts             # apply it
```

**Without a connection string** (the SQL Editor, or the Management API's SQL endpoint), print the pending SQL and
run that:

```sh
npx tsx scripts/supabase-apply.mts --print --baseline 0087 > pending.sql   # first time: records 0001–0087, then 0088+
npx tsx scripts/supabase-apply.mts --print --after 0089 > pending.sql      # later: everything after 0089
```

Each migration in the printed file is its own `begin … commit` and records itself, and 0088/0089 are written to be
safe to run twice. Use the direct connection or the session pooler for migrations, not the transaction pooler.

| Migration | What it adds |
|---|---|
| 0088 | hosted sign-in: `user_account.auth_user_id`, `app.link_auth_user` and `app.auth_session` (service role only), a guard so nobody links their own account, `app.schema_migrations` |
| 0089 | saves that must land whole as one call: `app.save_class`, `app.create_first_timetable`, `app.create_student_with_consent` |
| 0090 | sign-in security: `app.auth_session_live` (service role only: is a sign-in still current, for "sign out everywhere"), `app.invitation_to_email` and two columns on `studio_invitation` (emailing invitations through Supabase Auth) |
| 0091 | the scheduler: `app.schedule_jobs()` (pg_cron: `app.tick()` and `app.cron_deliver()` every minute), `app.cron_deliver()` (pg_net → `/api/cron/deliver/`, secret from Vault). Schedules nothing where pg_cron is not enabled — then run `supabase/scheduler.sql` |
| 0092 | files in hosted mode: `file_upload` (pending uploads, service role only), `app.file_upload_begin` / `_finish` / `app.file_download` (the permission decisions), the deletion queue's worker functions. The bucket itself: `supabase/storage.sql` |
| 0093 | the scheduler's tick runs as the service role (`app.schedule_jobs`) |
| 0094 | `app.outbound_branding` (service role only): each school's name and colour for the branded emails |
| 0095 | has the family seen the invoice: `invoice_view` (office reads, written only by `app.mark_invoices_seen`), `notification.invoice_id`, `app.invoice_seen_summary` (who it is for, email delivery, when they looked) |
| 0096 | Stripe Connect: `studio_stripe` (each school's Express account and what Stripe says it may do; office reads), `app.stripe_connect_state` (owner), `app.stripe_connect_saved` / `app.stripe_account_updated` (service only), `app.cards_enabled`, `app.invoice_checkout` (the parent's own invoice: amount owed and the school's account) |
| 0097 | schools pay Swayvo by card (Stripe Billing): `studio_billing` (owner and Swayvo read), `app.billing_state` / `app.billing_plan_choice` (owner), `app.billing_customer_saved`, `app.billing_subscription_event`, `app.billing_grace` (service only), `app.tick` with the 14-day grace period, `app.change_plan` refused while a card subscription runs |
| 0098 | new plan prices: Starter £39, Studio £79, Academy £139 a month (only rows still at the original prices) |

## Files and the scheduler

Two scripts that are not migrations, because they touch Supabase's own schemas (`storage`, `cron`, `vault`) — run each
once in the SQL Editor after 0091/0092 are applied: `storage.sql` (the private `media` bucket, deny-all for everyone but
the service role) and `scheduler.sql` (pg_cron and pg_net, the worker's secret in Vault, the jobs). Both say how to check
them. `docs/operations/HOSTING-SETUP.md`, "Files and the scheduler on a project", has the order.

`email-templates/` holds the sign-in emails to paste into Supabase (Authentication → Emails); see
`docs/operations/HOSTING-SETUP.md`, "Sign-in emails".

## The app

The hosted build (`NEXT_PUBLIC_DATA_MODE=hosted`, deployed to Vercel) uses this database through its own server
routes; see `docs/operations/HOSTING-SETUP.md`, "Deploying the hosted app to Vercel", for the settings. The
in-browser demo is unchanged and never touches it.

The same set-up is tested locally by `scripts/hosted-e2e.mts`: an `auth` schema owned by another role with
Supabase's own `auth.uid()`, these files run as a non-superuser with BYPASSRLS, 0088+ applied with
`supabase-apply.mts --baseline 0087`, then the hosted app in a browser.
