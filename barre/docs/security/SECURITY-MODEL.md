# Swayvo security model

For an independent reviewer or penetration tester (SW-001, SW-002). It says how
identity reaches the database, how each school is kept apart, how sensitive
access is recorded, what is tested, what was found and fixed, and what is
still missing before real data. `docs/SECURITY.md` is the shorter design
summary; where they differ, this document is the more recent.

**Status in one line.** Access control is built and tested in the database.
Sign-in is not: the demo lets anyone pick a seeded person. Hosting is not
decided. Nothing here protects real data until production sign-in exists.

---

## 1. From a request to `auth.uid()`

Every query, read or write, runs like this (`runAs` / `readAs` in
`src/lib/db/client.ts`):

```
begin [read only]
  select set_config('request.jwt.claims', '{"sub": <user id>, "role": "authenticated", "studio": <chosen school>}', true)
  set local role authenticated          -- never the table owner
  <the query>
commit | rollback
```

- `auth.uid()` is `request.jwt.claims ->> 'sub'` (`0001_foundation.sql`). It is
  the only identity the database knows. `auth.jwt()` and `auth.role()` read the
  same claims.
- A signed-out visitor runs as the same `authenticated` role with claims
  `{"role": "anon"}` and no `sub`, so `auth.uid()` is null. Public pages
  (join, booking, trial forms) go through `app.public_*` functions that are
  written for a null user.
- The optional `studio` claim (or `x-barre-studio` header) chooses which of a
  person's schools they are looking at (`app.selected_studio`, 0032). It can
  only narrow access, never widen it: every membership check also requires the
  membership to exist.
- Reads run in `READ ONLY` transactions. Support access (section 5) depends on
  this.
- Background jobs (the delivery worker and scheduler, `scripts/deliver.mts`)
  connect with `set role service_role` and no claims. `service_role` has table
  grants but no user identity, so functions that check "is the caller the
  office" refuse it unless they explicitly allow the scheduler.

**What production needs (hosting decision pending, R-001, R-002).** Replace
the persona picker with real authentication that issues a signed token whose
`sub` is the `user_account.id`. On Supabase, PostgREST sets
`request.jwt.claims` and the `authenticated` / `anon` roles itself, so the
database side is unchanged. On plain Postgres, a server must verify the token
and set the claims exactly as above, over a connection that never runs user
SQL as the owner. Either way the server, not the browser, must hold the
database connection: in the demo the browser owns its database (PGlite), so
these controls are demonstrable but not a security boundary. Also needed:
account recovery, session timeout on shared family devices, a second factor
for owners and safeguarding leads, rate limits on public forms and sign-in,
and the provider webhooks (payments, delivery receipts) behind signature
checks.

## 2. Row level security and definer functions

- **Every table in `public` has row level security enabled and forced**
  (`FORCE ROW LEVEL SECURITY`), so even the table owner is filtered when it
  runs as itself. `tests/tenant-isolation.test.ts` asserts this for every
  table, so a new table without it fails the suite.
- **Repository SQL never filters by school.** A screen's query says what it
  wants; policies decide which rows exist. A missing policy therefore shows as
  too little or too much data in tests, not as a silent fix in one screen.
- **Policies resolve membership once per query**, through
  `app.admin_studio_ids()`, `app.staff_studio_ids()`, `app.role_studio_ids()`,
  `app.guardian_family_ids()`, `app.guardian_student_ids()`,
  `app.student_self_id()` and friends (0068 rewrote per-row checks; a later
  migration that adds a policy calls `app.speed_up_policies()`).
  `tests/perf-budget.test.ts` restores the original per-row policies inside a
  transaction and checks every role still sees exactly the same rows.
- **Writes with rules go through `SECURITY DEFINER` functions in schema
  `app`.** They run as the owner (bypassing RLS) and must check the caller
  themselves: typically `app.is_admin(studio)`, `app.is_staff(studio)`, a
  guardian check, or "the sender". They set `search_path` explicitly. Helpers
  that only triggers use (`app.notify_*`, `app.announce_session`, delivery
  helpers, the outbox worker functions) are revoked from users; the isolation
  test asserts this.
- **Derived money figures** are written only by triggers; card money enters
  only through `app.apply_provider_event` (service role). See `PAYMENTS.md`.
- **Session settings are not permissions.** Any session can set a custom
  setting, so none grants anything. `app.quiet` (used by imports to avoid
  notifying about history) is honoured only when there is no signed-in user.
  The link in outbound emails comes from a table (`app.setting`), not a
  session setting, so a sender cannot point someone else's email at another
  site (0076).

**A pattern to watch in definer functions.** `if not (app.is_admin(s) or x =
auth.uid()) then raise` passes when the comparison is null (a signed-out
caller, or an unrecorded author): `not (false or null)` is null, and an IF
treats null as false. Write `not coalesce(…, false)`. 0077 fixed five functions
with this shape (section 7).

## 3. Roles

| Role | Where it comes from | Sees |
|---|---|---|
| Owner | `membership.role = 'owner'` | Everything in their school, settings included |
| Admin | `membership.role = 'admin'`, optionally limited to locations (`membership_location`, 0054) | Everything operational; a location-limited admin only their locations, read-only for records there |
| Teacher | `membership.role = 'teacher'` + `staff_member.user_id` | Their classes and the children in them (`app.teacher_student_ids`), cover sessions on the day, a narrow safety brief, notices for their classes. Not family conversations, not money, not the medical record |
| Guardian | `guardian.user_id` in that school | Their own family, less anything the office restricts per guardian (`guardian_access`, 0046/0053) |
| Student (13+) | `student.user_id` with `login_enabled`, approved by a guardian | Their own timetable, feedback and notices |
| Safeguarding lead | `studio.dsl_user_id` / deputy (0030, 0065) | Concerns, through logged functions only; never an allegation about themselves |
| Platform admin | `platform_admin` | Account facts only; no family-level row without a support grant |

A person can hold different roles in different schools; each school is seen
separately (`app.memberships()`), and suspended or cancelled schools are
read-only (`app.studio_writable`).

## 4. School isolation

A school is a `studio` row; nearly every table carries `studio_id`, and
policies tie it to the caller's memberships. Rows written through a family,
class or session take the school from that parent row in a trigger (for
example `app.communication_stamp`), so a client cannot write a row into
another school by naming its id.

**How it is tested** (`tests/tenant-isolation.test.ts`):

1. A second school is created with its own owner, admin, teacher, parent and
   student. For **every table** in `public` (found from the catalogue, so new
   tables are included automatically), each of them, and a signed-out caller,
   must read **none of the rows that existed before that school did**: that
   is, nothing of any other school. Global reference tables are listed with a
   reason (only `plan`, the price list).
2. Updates and deletes on another school's key rows reach nothing; inserts
   naming another school are refused.
3. **Every `SECURITY DEFINER` function in `app` that takes a uuid and that
   users may execute** is called by each of the second school's roles and by a
   signed-out caller with the first school's ids (ids chosen by argument
   name). Each must refuse, or return nothing and write nothing (writes are
   measured from `pg_stat_xact_user_tables`). The few that answer are listed
   in the test with why that is acceptable: public timetable facts (places
   left, session times), facts about the caller, or a yes/no with no personal
   data.
4. Explicit tests for the main office actions (cancel, move, refund, credit,
   student login, guardian restrictions, invitations, members, reminders,
   soft delete, practice log).

The function sweep is heuristic: arguments are guessed from names, so a
function may refuse on validation before reaching its access check. It finds
the common mistakes (missing check, null-unsafe check, grant to everyone) but
does not replace reading each function.

## 5. Support access, and audit and access logging

- **Support access.** Only a school's owner can grant it, for at most 7 days
  with a reason. While granted, a Swayvo platform admin can view that school
  as an admin would, except: **read-only** (the support membership exists only
  inside a `READ ONLY` transaction, `app.support_studio_id`, 0019), **never
  health records** (both medical policies exclude a support viewer), and every
  opening is written to the school's audit log. It ends when revoked or
  expired.
- **Audit log.** `audit_log` is append-only (update and delete revoked).
  Triggers record changes to medical records, consents, enrolments, payments,
  memberships and staff; definer functions record office actions such as
  cancellations, refunds, retention runs, delivery resends and "contacted by
  phone" (0077). The owner sees it on the Account page with CSV export.
- **Sensitive reads are logged.** Opening a child's medical record writes
  `view_medical` (at most once an hour per person and child,
  `app.log_medical_view`, 0044). Every read of a safeguarding concern,
  export and chronology print is written to `safeguarding_access`
  (0030, 0047, 0065), readable by the owner and the safeguarding lead.
- **Outbound content is minimised.** Emails, texts and phone alerts about
  medical, safeguarding, consent, contact details, absences and money carry
  only "You have a new message from <school> — open Swayvo" and a link
  (0076, `tests/comms-priority.test.ts`). The outbox and delivery problems are
  office-only.

## 6. What an independent tester should try

Set up two schools and the five roles in each (the test file's fixture shows
how). Then, as each role and as a signed-out caller:

1. Read every table directly (`select * from <table>`), with and without the
   `studio` claim pointing at the other school.
2. Call every `app.*` function the role can execute with the other school's
   ids, with nulls, and with ids of the wrong kind. Look especially for checks
   that pass on null and for functions granted to `anon`/`public` by default
   (Postgres grants execute to `public` unless revoked).
3. Insert rows naming the other school's `studio_id`, or a parent row
   (family, class, session) from the other school, and check where they land.
4. Change your own claims mid-transaction (`set_config('request.jwt.claims',
   …)`): in production this must be impossible because the server sets claims
   from a verified token and the client never holds the connection.
5. Set custom session settings (`app.quiet`, `app.purging`, `app.bulk_enrol`,
   `request.headers`) and check none widens access or hides an audit entry.
6. Separated-parent cases: a restricted guardian (`guardian_access`) must not
   see medical, schedule, payments or messages they are restricted from,
   through any screen, export or function.
7. Teacher scope edges: a child moved out of a class (60 days), a cover
   session (that day only), drop-ins (30 days), an event.
8. Support access: no writes, no medical rows, expiry and revoke take effect
   at once, everything logged.
9. Outbound content: trigger each sensitive notification kind and read the
   queued email, text and push bodies in `outbound_message`.
10. Public forms: enumeration through booking tokens or school slugs, and
    flooding (there is no rate limit in the demo).
11. Hosting layer, once chosen: database administrators and backups bypass
    RLS; check who holds those credentials and how access is logged.

## 7. Found and fixed in this round (0077)

Found by the isolation test; each is now covered by it.

| What | Who could | Fix |
|---|---|---|
| Studio-wide news from **every** school | Any student with a login | `comm_student_read` limited to the student's school |
| Published school-wide events of **every** school | Any parent or student | `event_family_read` limited to the caller's schools (`app.family_studio_ids`) |
| General and school-wide resources of every school | Anyone, signed in or not | `app.resource_ids_for_student` only for a child the caller may see, and only that child's school |
| Log practice against any child of any school | Anyone signed in without a student login (null-unsafe check) | `coalesce(…, false)` |
| Who has read any message, and send reminders on it | A signed-out caller (null-unsafe "sender or office" check) | `app.message_reach`, `app.remind_unread` fixed; the same shape fixed in `app.event_consent_snapshot` and `app.request_media_consent` (same-school edge) |
| A family's credit on account, the amount it owes, whether it is within its account limit, next term's proposed class for a child | Anyone, given an id | `family_available_credit` now runs as the caller (payment RLS applies); `family_owed`, `on_account_ok`, `propose_next_class` no longer callable by users |
| Make sessions for any class; add default feedback chips to any school | Anyone | `generate_class_sessions` runs as the caller (office only); `ensure_young_chips` revoked |
| Run "invoice due" reminders for every school | A signed-out caller (treated as the scheduler) | Only the scheduler's own role counts as the scheduler |

## 8. Known limits

- **Sign-in is not real** (R-001). Until it is, none of this protects real
  people: anyone can choose any identity in the demo.
- **The browser owns its database** in the demo, so RLS there demonstrates the
  rules but is not a boundary. Production must keep the database on a server.
- Functions granted to `anon` by Postgres's default `public` grant still
  exist; in this app signed-out visitors run as `authenticated` without a
  user, and the sweep covers that. On Supabase, `anon` is a real role: revoke
  `public` execute on `app` by default and grant per function before going
  live (**decision needed**: do it schema-wide in one migration once the
  hosting choice is made).
- The function sweep guesses arguments; read new definer functions by hand.
- Delivery provider webhooks are not built; `app.delivery_receipt` (service
  role only, idempotent) is what they will call after verifying the
  provider's signature.
