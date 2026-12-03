# Swayvo security model

For an independent reviewer or penetration tester (SW-001, SW-002). It says how
identity reaches the database, how each school is kept apart, how sensitive
access is recorded, what is tested, what was found and fixed, and what is
still missing before real data. `docs/SECURITY.md` is the shorter design
summary; where they differ, this document is the more recent.

**Status in one line.** Access control is built and tested in the database.
The demo lets anyone pick a seeded person; the **hosted build** (Supabase,
Vercel) has real sign-in and a server that runs only known statements as the
verified user (§1a). It is on staging with synthetic data; it protects real
data only after the items in §8 and the hosting guide's Part C.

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

## 1a. Hosted mode: from a browser request to the database

In the hosted build the browser has no database connection and never sends
SQL. Each statement goes to `POST /api/db` (`src/lib/server/db-route.ts`):

```
browser   POST /api/db/   Authorization: Bearer <Supabase access token>
          { mode: 'read' | 'write', hash: <sha256 of the statement, 16 hex>, params: [...], studio?: <uuid> }

server    statement := allowlist[hash]           unknown hash → 400, nothing runs
          who := verify(token)                   bad / expired / foreign token → 401
          begin [read only]                      'read' is read only, as in the demo
            set_config('statement_timeout', 15s)
            set local role service_role          look-up only
            app.auth_session_live(who.sessionId) session ended (signed out everywhere) → 401   (0090)
            account := user_account where auth_user_id = who.authId
            set_config('request.jwt.claims', { sub: account, role: 'authenticated', studio?, email? }, true)
            set local role authenticated
            <statement> with params bound        never interpolated
          commit (write) | rollback (read)
```

- **Only known statements.** `src/lib/db/allowlist.generated.ts` maps hash →
  exact text for every statement in the app (built from the source; see
  `docs/ARCHITECTURE.md`, "Hosted mode"). Arbitrary SQL would let a caller
  `reset role` to the connection's privileged role or set their own claims;
  with an allowlist there is no statement that does either. The allowlist
  module is imported only by the server route.
- **Verified identity.** The token must be signed by the project (its JWKS,
  RS256/ES256 via `jose`; or the legacy HS256 secret), issued by
  `<project>/auth/v1`, for audience `authenticated`, unexpired (with an `exp`),
  role `authenticated` and not anonymous. `alg: none`, the anon key, a
  service-role token, a different project's token, a tampered or expired token
  are all refused (`tests/hosted-auth.test.ts`). `sub` in the claims is the
  Swayvo account the server looked up, never anything in the request body
  (`tests/hosted-route.test.ts`: a forged `sub`, `userId` or `claims` in the
  body is ignored).
- **Linking a sign-in to an account** (0088): `app.link_auth_user`, callable
  only by `service_role`, links a Supabase user on first sign-in when Supabase
  confirms they control the email (asked of Supabase Auth's `/auth/v1/user`
  with their own token, not read from the token) and exactly one live,
  unlinked account has it. Otherwise nothing is linked and the person is asked
  to get an invitation. A trigger stops anyone setting `auth_user_id` from a
  signed-in session (people may edit their own `user_account` row).
- **Unlinked users** run under their own Supabase id, which owns nothing: they
  see nothing, and can accept an invitation (which creates their account under
  that id; it is then linked).
- **Ended sign-ins stop at once** (0090): a Supabase access token stays valid
  for its hour even after "sign out everywhere" or a password reset has ended
  its session. The server also checks the token's `session_id` against
  `auth.sessions` (`app.auth_session_live`, service role only), caching a
  live answer for 30 seconds, so an ended sign-in is refused within 30
  seconds on every device (`tests/hosted-route.test.ts`, and end to end in
  `scripts/hosted-e2e.mts`).
- **Invitations by email** (0090): `POST /api/invite-email` asks Supabase Auth
  (with the server-only secret key) to email an invitation. The person asking
  must be able to see it (`app.invitation_to_email` as them: the school's
  owners and administrators, Swayvo staff, or whoever made it), it must still
  be usable, and one invitation is emailed at most once a minute and five
  times in all, so nobody can use a school to flood an inbox.
- **No token** is a signed-out visitor, `{ role: 'anon' }`: public pages
  (`/join`, booking and trial links) keep working through `app.public_*`.
- **Reads are read only**, exactly as in the demo, so support viewing and
  suspended schools keep their guarantees.
- **Errors**: the browser gets the database's sentence ("FORBIDDEN: …",
  "INVALID: …", row-level security, read-only, constraint messages) and
  nothing else — no SQL, no detail, no stack. Anything unexpected is "Something
  went wrong on the server" and is logged server side with the statement's hash.
- **Limits**: body 2 MB, 64 parameters, 20,000 rows, 900 requests a minute per
  person (per address when signed out, per server instance), 15 s per
  statement.
- **Secrets** stay on the server: `DATABASE_URL`, `SUPABASE_JWT_SECRET`. The
  browser gets only `NEXT_PUBLIC_SUPABASE_URL` and the anon key (public by
  design). Checked by searching the built client chunks.

**Threat model, in short.** Attacker in the browser (any signed-in person, or
anyone): can send any hash and parameters. They can run only the app's own
statements, as themselves, so RLS and the definer functions decide exactly as
in the test suite. Stolen token: as good as the session until it expires
(Supabase default one hour), or until "sign out everywhere" (Sign-in and
security) ends the session, which the server notices within 30 seconds.
Forged token: refused. Compromised server or `DATABASE_URL`:
full access, as with any backend — keep it in Vercel's encrypted environment
and rotate on suspicion. Transaction pooler: claims and role are `local` to
each transaction, so nothing carries between requests on a shared connection.

**Sign-in on shared devices.** "This is a shared device" on /signin keeps the
sign-in in sessionStorage (gone when the browser closes) and signs out after
30 minutes without activity; owners, administrators and Swayvo staff are
signed out after 8 hours without activity anywhere
(`NEXT_PUBLIC_OFFICE_IDLE_MINUTES`). Both run in the browser
(`src/lib/auth/idle.ts`, `device-storage.ts`); Supabase's own "inactivity
timeout" and "time-box" session settings (Pro plan) are the server-side
equivalent and can be set as well.

**Sign-in emails** (`supabase/email-templates`): every link carries its token
in the URL fragment to `/auth/confirm`, which spends it only when the person
taps the button (a mail scanner that opens links cannot use it up) and works
in any browser on any device. Redirects are limited to Supabase's Redirect
URLs list: keep it to exact addresses in production (a wildcard over a
shared hosting domain would let someone else's site receive sign-in links;
HOSTING-SETUP.md, "Supabase Auth settings").

**Still needed before real data** (R-001, R-002): a second factor for owners
and safeguarding leads, rate limits on public forms, the provider webhooks
behind signature checks, and the schema-wide revoke of default `public`
execute (§8). Supabase Auth's own settings: see HOSTING-SETUP.md.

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

- **Sign-in in the demo is not real** (R-001): anyone can choose any identity
  there. The hosted build has real sign-in (§1a); real people's data belongs
  only there.
- **The browser owns its database** in the demo, so RLS there demonstrates the
  rules but is not a boundary. The hosted build keeps it on the server.
- **Hosted writes of several statements** run one transaction per statement;
  the saves that must land whole are single calls (0089), and the rest are
  listed in `docs/ARCHITECTURE.md` with what a part-done save leaves.
- **The allowlist is checked by crawling** the main screens of every role and
  by static analysis; a statement reached only by an action neither performs
  and built from a run-time value would be refused in hosted mode (a visible
  error, not a gap).
- **Rate limits are per server instance** (in memory). Behind several
  instances they are a ceiling per instance; a shared limiter (e.g. Upstash)
  is the upgrade if abuse appears.
- Functions granted to `anon` by Postgres's default `public` grant still
  exist; in this app signed-out visitors run as `authenticated` without a
  user, and the sweep covers that. On Supabase, `anon` is a real role: revoke
  `public` execute on `app` by default and grant per function before going
  live (**decision needed**: do it schema-wide in one migration once the
  hosting choice is made).
- The function sweep guesses arguments; read new definer functions by hand.
- Server jobs and provider webhooks (`/api/cron/deliver/`,
  `/api/delivery/receipt/<provider>/`, `/api/stripe/webhook/`) run as
  `service_role`, so each is gated before anything is read: a shared secret
  compared in constant time (`CRON_SECRET`, kept in Supabase Vault for
  pg_net), or the provider's own signature. A route whose secret is not set
  refuses everything. Files are signed with the service role key only after
  the database said yes as the signed-in person (docs/SECURITY.md, "Media of
  children").
