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
| B1 | **Server mode.** Drop `output: 'export'`; swap the in-browser database adapter (`src/lib/db/client.ts`) for a server one that runs every query as the signed-in user (same `runAs`/`readAs`); the demo build stays available behind a flag for the sales site. | The full test suite passes; the demo still builds. |
| B2 | **Database.** Apply all migrations to staging (`supabase db push`); run the full suite against the staging database. | 923+ tests pass against Supabase. |
| B3 | **Sign-in.** Replace the "pick a person" demo sign-in (`src/lib/auth/session.tsx`) with Supabase Auth: email magic link and password, invitations (schools invite staff and families — the invite flow exists), password reset, sign-out everywhere. Sign-in emails go through Postmark (custom SMTP). | Each role can sign in only to what the permission rules allow; the tenant isolation test passes on staging. |
| B4 | **Files.** Private Storage bucket and signed links (`hostedStorageAdapter`, already written), bucket rules from `docs/SECURITY.md`. | A family can open their class's video; nobody else can; links expire. |
| B5 | **Scheduler.** `pg_cron` runs `app.tick()` every minute; a scheduled job sends the email/text queue (`scripts/deliver.mts` logic as a server route or Supabase function) and receives delivery receipts. | Reminders, digests and urgent notices arrive on staging; a bounced address shows on the Delivery tab. |
| B6 | **Parents pay schools (Stripe Connect).** School onboarding to Stripe Express from Settings; Checkout on each invoice charged to the school's account; the webhook route records payments, refunds and disputes (`app.record_provider_event`, already built and tested); payment exceptions fill from real events. | Test-mode card payments, refunds and a dispute reconcile; duplicates are ignored. |
| B7 | **Schools pay you (Stripe Billing).** Plans → Stripe Prices; trial → subscription; the Customer Portal for card and invoices; failed-payment handling (read-only after a grace period — `studio_writable` exists); the platform screen shows MRR and status. | A test school can start a trial, subscribe, fail a payment and recover. |
| B8 | **Backups.** Nightly logical export to a separate store (in addition to Supabase's backups); a monthly restore test into staging using `app.school_restore`; `app.integrity_check` nightly with an alert. | A restore drill is documented in `BACKUP-AND-RECOVERY.md`. |
| B9 | **Monitoring.** Error tracking (Sentry, EU region), uptime checks on `app.<domain>`, alerts to your email/phone; the performance budget test runs against staging weekly. | A forced error and an outage both alert you. |
| B10 | **Security pass.** Revoke default public execute on internal functions (decision in `SECURITY-MODEL.md`), rate limits on sign-in and public forms, security headers, dependency audit; then book an independent penetration test. | Isolation and permission tests green; pen test findings fixed. |

### Environment variables

Set in Vercel (server-only unless marked public) and in the Supabase scheduled job:

| Variable | Where | What |
|---|---|---|
| `NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_ANON_KEY` | public | the Supabase project |
| `SUPABASE_SERVICE_ROLE_KEY` | server only | for the scheduler and webhooks only |
| `DATABASE_URL` | server only | direct connection for migrations and jobs |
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
