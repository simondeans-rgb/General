# Loading Swayvo into Supabase

The files in `sql/` build Swayvo's whole database (all migrations, with every permission rule) in a Supabase
project. They are generated — rebuild them after any new migration with:

```sh
node scripts/build-supabase-sql.mjs --seed
```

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

## Not yet connected

Loading the database does not switch the app over: the app still runs its own in-browser database until Part B of
`docs/operations/HOSTING-SETUP.md` (sign-in, the server data layer, the scheduler) is done.
