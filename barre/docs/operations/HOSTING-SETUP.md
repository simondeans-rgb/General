# Hosting Swayvo: setup guide

From the in-browser demo to a hosted service that dance schools subscribe to.
**Part A** is what you open and set up (accounts, a domain, contracts). **Part B** is the engineering, which Claude does
once Part A is done. **Part C** is the checklist before the first real school.

Prices are indicative (November 2026) — check each provider's pricing page when you sign up.

---

## What you end up with

```
            parents, teachers, owners (browser or phone)
                              │
               app.<your-domain>  ── Vercel (the Next.js app + small server routes)
                              │
     ┌────────────────────────┼─────────────────────────────┐
     │                        │                             │
 Supabase (London)        Stripe                     Postmark (email)
 · Postgres + all the      · Billing: schools pay      · sign-in emails
   permission rules          you a subscription        · notices, receipts
 · Auth (sign-in)          · Connect: parents pay      Twilio (text, urgent only)
 · Storage (private files)   each school directly
 · pg_cron (reminders,
   digests every minute)
```

Two copies of everything: **staging** (for you and pilot testing, Stripe in test mode) and **production** (real schools).
The current in-browser demo stays as a free "try it" site for sales.

---

## Part A · What you set up

Work through these in order. Each takes 10–30 minutes. Never paste a password or secret key into a chat — when Claude
needs a key, it asks through a secure form that stores it in the environment, and you can revoke it at any time.

### A1. Business basics (before Stripe)
- [ ] A trading entity (sole trader or limited company) and a business bank account. Stripe pays out to it.
- [ ] Register with the ICO as a data controller (you process children's data). The fee is small; it is a legal requirement.
- [ ] Note your VAT position: you charge schools a subscription, so VAT applies once you pass the threshold. Stripe Tax can
      calculate it when you do.

### A2. A domain
- [ ] Buy a domain (for example from Cloudflare Registrar or Namecheap). You'll use:
  - `app.<domain>` — the app
  - `staging.<domain>` — the staging app
  - `<domain>` — the marketing site (already built in `barre/`, the `/welcome` page)
  - `mail.<domain>` — the sending domain for email
- [ ] Keep the DNS at the registrar (Cloudflare DNS is free and fast). You'll add records for Vercel and Postmark.

### A3. GitHub
- [ ] The code is in `simondeans-rgb/General`. Optionally move the app into its own repository (e.g. `swayvo`) before
      launch — tidier for hosting and for anyone you hire. Claude can do the move.
- [ ] Turn on two-factor authentication on your GitHub account.

### A4. Supabase (database, sign-in, files)
- [ ] Sign up at supabase.com with your business email; turn on two-factor authentication.
- [ ] Create an **organisation** "Swayvo" and choose the **Pro** plan (about $25/month; needed for daily backups and
      no pausing).
- [ ] Create two **projects**, both in region **London (eu-west-2)**:
  - `swayvo-staging`
  - `swayvo-production`
  Use a long generated database password for each and keep it in a password manager.
- [ ] Production only: add **Point-in-Time Recovery** (a project add-on) when the first paying school is close —
      about $100/month for 7 days of recovery. Staging doesn't need it.
- [ ] Sign Supabase's **Data Processing Addendum** (linked from their legal pages; signed through the dashboard) and keep a copy for
      the DPIA.
- [ ] Give Claude access: Claude will ask (via the secure form) for each project's **connection string** and
      **service role key**. Nothing else.

### A5. Vercel (the app)
- [ ] Sign up at vercel.com, **Pro** plan (about $20/month per member — you're the only member). Pro allows commercial
      use and cron jobs.
- [ ] Connect your GitHub account and import the repository. Set the **root directory** to `barre`.
- [ ] Create two environments: Production (`app.<domain>`) and a Preview/Staging deployment (`staging.<domain>`).
- [ ] Add the domains in Vercel and copy the DNS records it shows into your DNS (A2).
- [ ] Region: set functions to **London (lhr1)** so server routes run next to the database.

### A6. Stripe (payments)
- [ ] Sign up at stripe.com, complete the business details (A1), turn on two-factor authentication.
- [ ] Stay in **test mode** until Part C.
- [ ] **Billing** (schools pay you): create Products for your plans — they already exist in Swayvo as plans on the
      platform screen (`/platform/plans`). Claude can create the matching Stripe Products and Prices from those.
- [ ] **Connect** (parents pay schools): enable Connect, choose **Express** accounts (Stripe hosts each school's
      onboarding and payout dashboard), platform name "Swayvo", branding and support email. Decide whether you take a
      platform fee on parents' payments (many platforms charge 0–1%); you can start at 0.
- [ ] Turn on **Stripe Tax** if you're VAT registered.
- [ ] Give Claude the **test** secret key and, later, the webhook signing secrets (Claude creates the webhooks).

### A7. Postmark (email)
- [ ] Sign up at postmarkapp.com (free trial, then about $15/month for 10,000 emails).
- [ ] Add the sending domain `mail.<domain>` and add the DKIM and Return-Path DNS records it gives you. Add an SPF
      record and a DMARC record (`v=DMARC1; p=none; rua=mailto:dmarc@<domain>` to start).
- [ ] Create two **message streams**: "transactional" (notices, receipts, sign-in links) and "broadcasts" (school
      announcements, digests). This keeps sign-in emails reliable.
- [ ] Postmark reviews new accounts before sending to anyone outside your domain — say it is a school management app
      sending operational messages to parents who are registered with a school.
- [ ] Give Claude the **server API token** for each stream.

### A8. Twilio (text messages — optional at pilot)
- [ ] Only needed when schools want urgent texts (cancellations). Sign up, buy a UK sender (an alphanumeric sender
      ID "Swayvo" or a UK number), top up £20.
- [ ] Give Claude the Account SID, auth token and sender.

### A9. Contracts and documents (in parallel)
- [ ] A specialist reviews `barre/docs/compliance/DPIA-DRAFT.md` and `RETENTION-POLICY-DRAFT.md` and resolves the
      DECISION NEEDED points.
- [ ] Your terms with schools (Terms of Service + a **Data Processing Agreement**: you are the schools' processor;
      each school is the controller for its families' data) and a privacy notice. A solicitor or a template service
      for UK SaaS, adapted for children's data.
- [ ] Record each provider (Supabase, Vercel, Stripe, Postmark, Twilio) as a sub-processor in the DPA and DPIA.

---

## Part B · The engineering (Claude does this)

Each step ends with a check that must pass before the next.

| # | Step | Check |
|---|---|---|
| B1 | **Server mode.** ✅ **Built.** `NEXT_PUBLIC_DATA_MODE=hosted` builds a server app (no `output: 'export'`); `readAs`/`runAs` send each statement as a hash to `/api/db`, which runs only allowlisted SQL as the verified user. The demo build is unchanged (the default). See `docs/ARCHITECTURE.md`, "Hosted mode". | ✅ Full suite passes; demo still builds as a static export; hosted build passes the end-to-end check (`scripts/hosted-e2e.mts`). |
| B2 | **Database.** Staging loaded from `supabase/sql` (done by you). New migrations from now on: `scripts/supabase-apply.mts` (see `supabase/README.md`); 0088 and 0089 are the first. Then run the full suite against staging. | 923+ tests pass against Supabase. |
| B3 | **Sign-in.** ✅ **Built:** Supabase Auth with a password, or a link or code by email (`/signin`); `/api/me` maps the verified sign-in to the Swayvo account; first sign-in links by confirmed email (0088); people no school has are asked to get an invitation. Password reset (`/signin` → email → `/auth/confirm` → `/reset`); **Sign-in and security** (`/security`, every role: the sign-in email, set or change a password, sign out here or everywhere; "everywhere" takes effect within 30 seconds, 0090); "This is a shared device" (sessionStorage, signed out after 30 idle minutes) and an 8-hour inactivity sign-out for office roles; invitations emailed by Supabase Auth and accepted with a real sign-in (0090); sign-in emails in Swayvo's voice (`supabase/email-templates`). **You:** paste the templates, switch Supabase's email to Brevo (custom SMTP), and the Auth settings below ("Sign-in emails", "Supabase Auth settings"). | ✅ Locally (`scripts/hosted-e2e.mts`, against a stand-in for Supabase Auth): each role sees only what the rules allow, a stranger sees nothing, forged tokens are refused; a code by email, setting a password, password sign-in, sign out everywhere, a password reset, a shared device's idle sign-out, "too many requests", and an invitation emailed, accepted and linked. On staging: once deployed (below). |
| B4 | **Files.** ✅ **Built.** One private bucket (`supabase/storage.sql`: deny-all for everyone but the service role, 50 MB, the app's file types). The server signs one-off upload URLs and 60-second read URLs with `SUPABASE_SERVICE_ROLE_KEY`, only after the database says yes as the signed-in person (0092; `/api/files/*`). `resource_file` keeps the object key. | ✅ Locally (tests, and the end-to-end check against a stand-in Storage): a family opens their class's material, consent rules hold, nobody else can, links expire. On staging: once the bucket and the key are set (below). |
| B5 | **Scheduler.** ✅ **Built.** `pg_cron` runs `app.tick()` every minute and, through `pg_net`, calls `/api/cron/deliver/` (secret `CRON_SECRET`, kept in Vault) to send the queue (0091; `supabase/scheduler.sql`; Vercel Cron as an alternative). Delivery receipts at `/api/delivery/receipt/<provider>/` and Stripe's webhook at `/api/stripe/webhook/`, each behind its provider's signature. Providers stay log-only until keys exist. See `docs/DELIVERY.md`, "The scheduler". | ✅ Locally (tests). On staging: `cron.job_run_details` shows both jobs succeeding every minute; reminders, digests and urgent notices arrive once providers are connected; a bounced address shows on the Delivery tab. |
| B6 | **Parents pay schools (Stripe Connect).** School onboarding to Stripe Express from Settings; Checkout on each invoice charged to the school's account; the webhook route records payments, refunds and disputes (`app.record_provider_event`, already built and tested); payment exceptions fill from real events. | Test-mode card payments, refunds and a dispute reconcile; duplicates are ignored. |
| B7 | **Schools pay you (Stripe Billing).** Plans → Stripe Prices; trial → subscription; the Customer Portal for card and invoices; failed-payment handling (read-only after a grace period — `studio_writable` exists); the platform screen shows MRR and status. | A test school can start a trial, subscribe, fail a payment and recover. |
| B8 | **Backups.** Nightly logical export to a separate store (in addition to Supabase's backups); a monthly restore test into staging using `app.school_restore`; `app.integrity_check` nightly with an alert. | A restore drill is documented in `BACKUP-AND-RECOVERY.md`. |
| B9 | **Monitoring.** Error tracking (Sentry, EU region), uptime checks on `app.<domain>`, alerts to your email/phone; the performance budget test runs against staging weekly. | A forced error and an outage both alert you. |
| B10 | **Security pass.** Revoke default public execute on internal functions (decision in `SECURITY-MODEL.md`), rate limits on sign-in and public forms, security headers, dependency audit; then book an independent penetration test. | Isolation and permission tests green; pen test findings fixed. |

### Deploying the hosted app to Vercel (B1/B3)

What you do once (A5): import the repository in Vercel and set

- **Root directory:** `barre`  ·  **Framework:** Next.js  ·  **Build command:** `npm run build` (the default)  ·
  **Install:** `npm ci`  ·  **Node:** 22. Functions run in London (`barre/vercel.json`).
- **Environment variables** (Settings → Environment Variables; same values for build and runtime):

| Variable | Value | Secret? |
|---|---|---|
| `NEXT_PUBLIC_DATA_MODE` | `hosted` | no — without it Vercel would build the demo |
| `NEXT_PUBLIC_SUPABASE_URL` | `https://<project-ref>.supabase.co` (Project Settings → API) | no |
| `NEXT_PUBLIC_SUPABASE_ANON_KEY` | the project's **anon / publishable** key (Project Settings → API) | no, public by design |
| `DATABASE_URL` | the **transaction pooler** connection string, port 6543 (Project Settings → Database → Connection string → Transaction pooler), with the database password | **yes** |
| `DATABASE_CA_CERT` | optional: the project's SSL certificate (Database → SSL), so the server checks it is talking to Supabase; without it the connection is encrypted but not verified | no |
| `SUPABASE_JWT_SECRET` | only for an older project that signs with the legacy shared secret (Project Settings → API → JWT secret). New projects use published signing keys and need nothing here | **yes** |
| `DATABASE_POOL_MAX` | optional, default 3 | no |
| `SUPABASE_SERVICE_ROLE_KEY` | the project's **service role / secret** key (Project Settings → API keys). Signs file upload and download URLs and emails invitations; nothing in the browser uses it. Without it, file routes refuse (503) | **yes** — server only, never `NEXT_PUBLIC_` |
| `SUPABASE_STORAGE_BUCKET` | optional, default `media` (the bucket `supabase/storage.sql` makes) | no |
| `CRON_SECRET` | 32+ random characters (`openssl rand -hex 32`); the same value goes in Supabase Vault as `swayvo_cron_secret` (`supabase/scheduler.sql`) | **yes** |
| `CRON_RUN_TICK` | `1` only if Vercel Cron replaces pg_cron (then the route runs `app.tick()` too); unset with pg_cron | no |
| `STRIPE_SECRET_KEY` | card payments (B6): the platform's secret key (`sk_test_…` until live). Without it, Pay by card and Connect answer 503 | **yes** |
| `STRIPE_PLATFORM_FEE_BPS` | optional: Swayvo's share of each parent payment in basis points; default 0, at most 1000 | no |
| `STRIPE_WEBHOOK_SECRET`, `STRIPE_CONNECT_WEBHOOK_SECRET` | when Stripe is connected (B6): each endpoint's signing secret | **yes** |
| `BREVO_WEBHOOK_SECRET` (or `POSTMARK_WEBHOOK_SECRET`, `RESEND_WEBHOOK_SECRET`) | when that email provider is connected: the receipts webhook's password / signing secret (`docs/DELIVERY.md`) | **yes** |
| `EMAIL_LOGO_URL` | optional: the Swayvo logo in the foot of the app's emails; default the staging project's public `brand` bucket (`docs/DELIVERY.md`, "How emails look"). Set it for production | no |
| `NEXT_PUBLIC_APP_URL` | production only: `https://app.swayvo.co.uk`. On swayvo.co.uk the front page is the landing page (`vercel.json` rewrites `/` to `/welcome/` and sends every other page to the app host), so the landing page's Sign in and Find your school links name the app host | no |
| `NEXT_PUBLIC_DEMO_URL` | where the landing page's Try the demo goes: the static demo, `https://simondeans-rgb.github.io/General/studio/` | no |
| `NEXT_PUBLIC_OFFICE_IDLE_MINUTES` | optional: minutes without activity before owners, administrators and Swayvo staff are signed out; default 480 (8 hours), kept between 5 and 10080 | no |

Never set `NEXT_PUBLIC_AUTH_TEST_HOOK` or `NEXT_PUBLIC_BASE_PATH` on Vercel (the first is for the local end-to-end
check; the second is the demo's GitHub Pages sub-path).

In Supabase (Authentication → URL Configuration): **Site URL** `https://staging.<domain>`; **Redirect URLs**
`https://staging.<domain>/auth/confirm/**` (every sign-in email lands there) and, while testing, the exact Vercel
preview address with `/auth/confirm/**` — not a wildcard over `vercel.app` (see "Supabase Auth settings").
Authentication → Providers → Email: on, "Confirm email" on.

To sign in to staging as a demo person (their emails are made up), give one a real address you own, then use a magic
link at `/signin` with it:

```sh
DATABASE_URL=<direct connection string> npx tsx scripts/link-staging-user.mts --staging owner you@example.com
```

(`owner`, `admin`, `teacher`, `parent`, `student`, `platform`; `you+parent@example.com` style addresses work for
several.) The first sign-in links your Supabase login to that person.

### Files and the scheduler on a project (B4, B5)

Once, per project, in this order (each step is safe to repeat):

1. **Migrations 0091 and 0092**: `DATABASE_URL=<direct, 5432> npx tsx scripts/supabase-apply.mts`
   (or `--print --after 0089` and run the output in the SQL Editor). 0091 schedules nothing until step 3.
2. **Storage**: run `supabase/storage.sql` in the SQL Editor (the private `media` bucket and its deny-all rules).
3. **Scheduler**: edit the two placeholders in `supabase/scheduler.sql` (the `CRON_SECRET` value and
   `https://<app>/api/cron/deliver/`), plus the Vercel bypass secret while the app is a protected preview, and run it.
4. **Vercel**: set `SUPABASE_SERVICE_ROLE_KEY` and `CRON_SECRET` (both secret), then redeploy.
5. **Check**: `select jobname, status, start_time from cron.job_run_details join cron.job using (jobid) order by start_time desc limit 5;`
   shows `succeeded` each minute, and `select status_code, content from net._http_response order by created desc limit 3;`
   shows `200 {"ok":true,…}`. Add material with a file on a class; it plays from a link that stops working after a minute.
### Sign-in emails (B3)

Supabase Auth sends the sign-in emails: a sign-in link (with a code to type), the first sign-in's confirmation, a
password reset, an invitation, an email change and the code that confirms a password change. Swayvo's versions are in
`barre/supabase/email-templates/` (generated by `scripts/build-email-templates.mjs`; edit the script, then run it).

**Free plan:** Supabase only accepts custom templates once custom SMTP (Brevo, step (b)) is set up, or on a paid
plan. Until then its standard emails are sent, and they still work: `/auth/confirm` also accepts their links
(a `?code=` or `#token_hash=`). Staging status (3 Dec 2026): minimum password length 10, secure password change on,
"password changed" and "email changed" notices on, redirect URLs = the exact preview address only; templates
waiting for Brevo.

**(a) Paste the templates** — for each project (staging, then production), Supabase → **Authentication → Emails →
Templates**:

| Template in Supabase | Paste the file | Subject |
|---|---|---|
| Confirm signup | `confirm-signup.html` | `Sign in to Swayvo` |
| Invite user | `invite.html` | `{{ if .Data.studio_name }}{{ .Data.studio_name }} has invited you to Swayvo{{ else }}You’re invited to Swayvo{{ end }}` |
| Magic Link | `magic-link.html` | `Your Swayvo sign-in link` |
| Change Email Address | `change-email.html` | `Confirm your new email for Swayvo` |
| Reset Password | `reset-password.html` | `Choose a new Swayvo password` |
| Reauthentication | `reauthentication.html` | `{{ .Token }} is your Swayvo code` |

Open the file on GitHub → **Raw** → select all → copy → paste into the template's body (the "Source" view), set the
subject, **Save**. Then send yourself a sign-in link from `/signin` to check it. The links go to
`{{ .RedirectTo }}#token_hash=…`: the app's own `/auth/confirm` page, which works in any browser on any device and
uses the link only when the person taps the button (so a mail scanner that opens links cannot use it up). Until the
templates are pasted, Supabase's default emails still work, but only in the browser that asked for them.

**(b) Send them through Brevo** (custom SMTP; the same Brevo account the app's own emails use, see
`docs/DELIVERY.md`, "Brevo"). First, in Brevo → **Senders, Domains & Dedicated IPs**, add and verify the sending
domain (e.g. `mail.<domain>`) and add the SPF, DKIM and DMARC records Brevo shows to your DNS. Then Supabase →
**Authentication → Emails → SMTP Settings** → **Enable custom SMTP**:

| Field | Value |
|---|---|
| Sender email | an address on the domain verified in Brevo, e.g. `signin@mail.<domain>` (a monitored reply address is kinder: people do reply) |
| Sender name | `Swayvo` |
| Host | `smtp-relay.brevo.com` |
| Port number | `587` (STARTTLS) |
| Minimum interval between emails | `60` seconds (per address; the sign-in page also waits a minute before "Send it again") |
| Username | your Brevo **SMTP login** (Brevo → SMTP & API → SMTP) |
| Password | a Brevo **SMTP key** made for Supabase on the same page (one key per use, so it can be revoked on its own) |

In Brevo's transactional settings, keep **click tracking and open tracking off** for these emails if your account
has them on: tracking rewrites the link (and a scanner following it could spend it) and is not something to do to
parents and children. Then raise Supabase's email limit (Authentication → Rate Limits → "Rate limit for sending
emails") from the built-in 2 an hour to about 100 an hour for a pilot (within your Brevo plan's daily allowance).
The SMTP key is a secret: paste it only into Supabase, never into the repository or a chat. Check with
mail-tester.com that SPF, DKIM and DMARC pass.

Until (b) is done, Supabase's built-in email sends only to the project's own team members and only 2 an hour: an
invitation to anyone else is refused, and the office is told to copy the link and send it themselves.

### Supabase Auth settings (B3)

Read from the staging project on 3 December 2026 (Management API, read only). Change them in Authentication →
Providers → Email, Authentication → Rate Limits, and Authentication → URL Configuration:

| Setting | Now | Recommended | Why |
|---|---|---|---|
| Minimum password length | 6 | **10** | The app asks for 10; length beats rules about symbols (NCSC). Supabase should refuse what the app refuses. |
| Password requirements | none | none | Length matters more than character classes, which push people to predictable patterns. |
| Leaked password protection (HaveIBeenPwned) | off | **on** (Pro plan) | Refuses passwords already in public breaches; the app explains why. Not available on the free plan staging is on. |
| Secure password change | off | **on** | Someone with a stolen session cannot change the password without the emailed code (the app asks for it; Reauthentication template). |
| Require current password to update | off | off | People who sign in by email link have no password to give; secure password change covers this. |
| Secure email change | on | on | Both addresses must confirm. (The app does not offer email changes: schools change a person's email.) |
| Confirm email | on | on | First sign-in proves the address, which is what links a Swayvo account (0088). |
| Allow new users to sign up | on | on | Needed: an invited or already-known person's first email sign-in creates their Supabase user. A stranger who signs up sees nothing and is asked for an invitation. |
| Email OTP expiry / length | 3600 s / 8 digits | keep | An hour for a link or code; the templates say so. |
| Email notifications: password changed, email changed | off | **on** | A person learns at once if their password or email was changed without them. (Default Supabase wording until templated.) |
| Rate limit: emails | 2 an hour (built-in email) | about **100 an hour** once on Brevo | The built-in limit is for testing. |
| Rate limits: sign-ins and sign-ups, token verifications, token refreshes | 30 and 30 per 5 minutes per IP address, 150 | keep | Supabase's defaults; the app turns "too many requests" into a kind sentence with when to try again. |
| CAPTCHA | off | off for now; **Cloudflare Turnstile** if abuse appears | Needs a widget on /signin; worth it only if the rate limits are not enough. |
| Sessions: inactivity timeout, time-box | none | optional (Pro plan), e.g. 30 days | The app already signs out shared devices after 30 idle minutes and office roles after 8 hours; this would be the server-side backstop. |
| Site URL | the preview address | `https://staging.<domain>` once it exists | Where links fall back to; `/` forwards a sign-in link to `/auth/confirm`. |
| Redirect URLs | `https://*-simon-s-projects23.vercel.app/**`, the preview address, `http://localhost:3000/**` | **exact** addresses only: `https://staging.<domain>/auth/confirm/**` (and the preview address while testing) | A wildcard over `vercel.app` also matches another Vercel account's project named `<anything>-simon-s-projects23`: someone could ask for a password reset for a real person with their own site as the redirect, and receive the link when that person taps it. Drop `localhost` in production. |

**Abuse and rate limits on /signin.** Supabase limits sign-in attempts, email sends and code checks per IP address and
per project (above); the app adds a one-minute wait before "Send it again" and shows Supabase's "too many" answers
as "wait a few minutes" or "you can ask for another in 37 seconds", never Supabase's own words. "Forgot your
password?" answers the same whether or not the address has a sign-in, so it cannot be used to find out who has one.
An invitation is emailed at most once a minute and five times in all (0090). If someone does hammer /signin,
turn on Turnstile (CAPTCHA) and lower the sign-in limit; the app needs a small change to show the widget.

### Environment variables

Set in Vercel (server-only unless marked public) and in the Supabase scheduled job:

| Variable | Where | What |
|---|---|---|
| `NEXT_PUBLIC_DATA_MODE` | public | `hosted` (the demo build leaves it unset) |
| `NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_ANON_KEY` | public | the Supabase project |
| `SUPABASE_SERVICE_ROLE_KEY` | server only | signs Storage URLs for files (B4) and emails invitations |
| `SUPABASE_STORAGE_BUCKET` | server only | optional, default `media` |
| `CRON_SECRET`, `CRON_RUN_TICK` | server only | the every-minute worker route (B5); the secret also in Supabase Vault |
| `BREVO_WEBHOOK_SECRET` (or `POSTMARK_WEBHOOK_SECRET`, `RESEND_WEBHOOK_SECRET`, `TWILIO_STATUS_CALLBACK_URL`) | server only | delivery receipts |
| `NEXT_PUBLIC_OFFICE_IDLE_MINUTES` | public, optional | inactivity sign-out for office roles, minutes (default 480) |
| `DATABASE_URL` | server only | the app: the transaction pooler (6543). Migrations and jobs: the direct connection (5432) |
| `SUPABASE_JWT_SECRET` | server only | legacy projects only: the HS256 signing secret |
| `DATABASE_CA_CERT` | server only | optional: verify the database's certificate |
| `NEXT_PUBLIC_PAYMENTS_PROVIDER` | public | `stripe` |
| `STRIPE_SECRET_KEY`, `STRIPE_WEBHOOK_SECRET`, `STRIPE_CONNECT_WEBHOOK_SECRET` | server only | payments |
| `DELIVERY_EMAIL=postmark`, `POSTMARK_TOKEN`, `POSTMARK_BROADCAST_TOKEN`, `DELIVERY_FROM` | server only | email |
| `DELIVERY_SMS=twilio`, `TWILIO_SID`, `TWILIO_TOKEN`, `TWILIO_FROM` | server only | text (optional) |
| `VAPID_PUBLIC_KEY` / `NEXT_PUBLIC_VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`, `VAPID_SUBJECT` | public / server | phone notifications |
| `NEXT_PUBLIC_CONTACT_EMAIL` | public | your support address (decision still open) |
| `SENTRY_DSN` | server and public | error tracking |

Secrets never go in the repository or the browser. Staging and production have different keys.

---

## Part C · Before the first real school

- [ ] Staging has run for at least two weeks with you and one friendly school using it daily (registers, feedback,
      invoices, messages) — the pilot the panel recommended.
- [ ] Specialist has signed off the DPIA and retention policy; terms, DPA and privacy notice are published.
- [ ] Independent penetration test done and findings fixed.
- [ ] Production project has Point-in-Time Recovery on; a restore drill has been done.
- [ ] Stripe switched to **live mode**: live keys and webhooks set in production; one real £1 payment made and refunded.
- [ ] Postmark approved for sending; SPF, DKIM and DMARC passing (check with mail-tester.com).
- [ ] Monitoring and alerts reach your phone.
- [ ] A support routine: where schools report problems, how quickly you reply, and how you'd tell schools about an outage.
- [ ] Data migration for the first school rehearsed on staging with their real spreadsheet (import review and
      reconciliation report, SW-014), then repeated on production.

---

## Running costs (indicative)

| | Pilot (1–5 schools) | ~50 schools |
|---|---|---|
| Supabase (Pro; production compute and PITR later) | $25 | $100–150 |
| Vercel Pro | $20 | $20 |
| Postmark | $15 | $15–50 |
| Twilio (texts) | pennies per text | ~£10–30 |
| Sentry, uptime monitoring | free tiers | ~$30 |
| Domain | ~£15/year | ~£15/year |
| **Monthly, before payment fees** | **~£50–60** | **~£150–250** |
| Stripe | ~1.5% + 20p per UK card; Billing ~0.7% of subscription revenue; Connect fees per active school account | |

Annual one-offs to budget: ICO fee, legal templates or solicitor for terms/DPA, DPIA review, penetration test
(often £3–8k for an app this size).

---

## Who owns what

| You | Claude (on request) |
|---|---|
| Accounts, contracts, billing details, legal and data protection sign-off | Code changes, migrations, tests |
| Deciding plans, prices and platform fees | Wiring Stripe, Postmark, Twilio, Supabase |
| Approving each deployment to production (merge = deploy) | Staging deployments and checks |
| Talking to schools; support | Runbooks, monitoring set-up, restore drills |
