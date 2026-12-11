# Email, text and the scheduler

Swayvo queues every email and text in `outbound_message`. Nothing leaves the
database until a worker sends it, so the app works the same with or without a
provider connected.

## The worker

`scripts/deliver.mts` runs on the server, as the service role:

1. `app.tick()` — runs automations, releases scheduled messages, reminds the
   owner about expiring staff checks and awards show/exam milestones, for every
   school.
2. Drains the queue: claims up to 50 due messages at a time (two workers can
   never send the same one), sends them, and records the result.

Run it every minute (cron, a Supabase scheduled function, or a small worker):

```sh
DATABASE_URL=postgres://… DELIVERY_EMAIL=postmark POSTMARK_TOKEN=… \
DELIVERY_FROM="Northstar Dance <hello@northstar.example>" npx tsx scripts/deliver.mts
```

| Variable | Values |
|---|---|
| `DELIVERY_EMAIL` | `brevo` (recommended), `postmark`, `resend`, or unset for log-only |
| `BREVO_API_KEY` / `POSTMARK_TOKEN` / `RESEND_API_KEY` | the provider key (secret) |
| `DELIVERY_SMS` | `brevo` (recommended), `twilio`, or unset for log-only |
| `BREVO_SMS_SENDER` | the name texts come from: up to 11 letters and numbers, e.g. `Northstar` |
| `BREVO_WEBHOOK_SECRET` | the secret Brevo's delivery reports must carry (secret, 32+ characters) |
| `TWILIO_SID`, `TWILIO_TOKEN`, `TWILIO_FROM` | Twilio account and sending number |
| `DELIVERY_FROM` | the From line |
| `DELIVERY_ONLY_TO` | staging: only these addresses, `@domain`s and phone numbers (comma-separated) are sent to; everything else is marked "not sent" |
| `DELIVERY_ALLOW_TEST_DOMAINS` | `1` to allow mail to reserved test domains (`example.com`, `*.example`, `*.test`); off by default, so the demo school is never mailed |

Without keys the worker only prints what it would send.

## The scheduler (hosted)

Hosted Swayvo needs both halves every minute, on any Vercel plan, so the
clock is in the database (migration 0091):

| pg_cron job | When | What |
|---|---|---|
| `swayvo-tick` | every minute | `select app.tick()` — inside Postgres, nothing leaves it |
| `swayvo-deliver` | every minute | `select app.cron_deliver()` — pg_net POSTs to `https://<app>/api/cron/deliver/` with `Authorization: Bearer <CRON_SECRET>` |
| `swayvo-cron-cleanup` | 03:17 daily | keeps `cron.job_run_details` to seven days |

`/api/cron/deliver/` (hosted build only; `lib/server/cron-route.ts`) refuses
any call without the secret, and refuses everything when `CRON_SECRET` is not
set (or shorter than 32 characters). Each run drains the queue exactly as
`scripts/deliver.mts` does — up to 50 messages a claim, each claimed by one
run only, so overlapping runs never send twice — for up to 25 seconds, then
deletes objects queued for deletion from the file store. Providers stay
log-only until their keys are set.

The secret and the address live in **Supabase Vault**, never in a table or a
migration: `swayvo_cron_secret` (the same value as `CRON_SECRET` in Vercel),
`swayvo_deliver_url`, and — only while the app is behind Vercel's Deployment
Protection, as previews are — `swayvo_vercel_bypass` (Vercel's "Protection
Bypass for Automation" secret, sent as `x-vercel-protection-bypass`). Until
both of the first two exist, `app.cron_deliver()` does nothing.

Setting it up on a project: `supabase/scheduler.sql` (enable `pg_cron` and
`pg_net`, store the two secrets, `select app.schedule_jobs();`). Where pg_cron
is not installed (PGlite, the test databases) migration 0091 schedules
nothing; `app.schedule_jobs()` can be run again at any time and leaves one of
each job. `select app.unschedule_jobs();` stops them.

Is it running?

```sql
select jobname, schedule, active from cron.job order by jobname;
select j.jobname, d.status, d.return_message, d.start_time
  from cron.job_run_details d join cron.job j using (jobid)
 order by d.start_time desc limit 5;                         -- 'succeeded', every minute
select status_code, left(content, 200), error_msg, created
  from net._http_response order by created desc limit 5;     -- 200 {"ok":true,…}
```

**Vercel Cron instead** (Pro plan; Hobby allows one run a day): set
`CRON_SECRET` and `CRON_RUN_TICK=1` (no pg_cron to run the tick), and add to
`vercel.json`:

```json
"crons": [{ "path": "/api/cron/deliver/", "schedule": "* * * * *" }]
```

Vercel sends `Authorization: Bearer <CRON_SECRET>` itself. Running both is
harmless (each message is claimed once) but pointless: pick one. It is not in
`vercel.json` by default because a Hobby project refuses an every-minute cron.

## How emails look

Every email the app sends goes as plain text (the message itself) with an HTML version beside it
(`src/lib/delivery/email-html.ts`): the school's name in white on the school's brand colour (Count blue when it has
none, or when white on it would read below 4.5:1), the subject as the one heading, the words as written with links
made tappable, and "Sent by <school> with Swayvo" beside the small Swayvo logo. The worker reads each school's name and
colour with `app.outbound_branding` (0094, service role only). The logo comes from the Supabase project's public
`brand` bucket (`supabase/storage.sql`); set `EMAIL_LOGO_URL` (not secret) to use another copy. Sign-in emails have
their own templates (`supabase/email-templates/`).

## Has the family seen the invoice?

An invoice's panel in Billing shows, for each parent it is addressed to, whether the email about it arrived (its
delivery receipt, through `notification.invoice_id`) and when they first and last looked at it in Swayvo; the list
marks unpaid invoices "Seen" or "Not seen yet" (0095). A look is recorded when Payments shows the invoice in full
(unpaid ones always are; older ones when opened). There are no tracking pixels: email opens are guesses (Apple Mail
opens every message itself) and need consent under UK rules (PECR).

## Delivery receipts

`POST /api/delivery/receipt/<provider>/` (`lib/server/receipt-route.ts`)
records what the provider says happened through `app.delivery_receipt`
(idempotent: the same receipt twice changes nothing). Each provider must
prove the call is theirs; one whose secret is not set is refused (503).

| Provider | Webhook URL | Proof | Secret (Vercel, secret) |
|---|---|---|---|
| Postmark | `https://swayvo:<secret>@<app>/api/delivery/receipt/postmark/` (Delivery, Bounce, Spam complaint) | HTTP Basic auth; the password must match | `POSTMARK_WEBHOOK_SECRET` |
| Resend | `https://<app>/api/delivery/receipt/resend/` (email.delivered, email.bounced, email.complained) | Svix signature, at most 5 minutes old | `RESEND_WEBHOOK_SECRET` (`whsec_…`) |
| Twilio | the message's status callback `https://<app>/api/delivery/receipt/twilio/` | `X-Twilio-Signature` with the auth token, over the exact URL | `TWILIO_TOKEN` (and `TWILIO_STATUS_CALLBACK_URL` if a proxy changes the address) |

Delivered marks the message delivered; a hard bounce, a refused text or a
spam complaint marks it bounced and lists it for the office under Delivery
problems. Soft bounces are ignored (the provider retries).

Note the trailing slash on every route: the app redirects without it, and
providers do not follow redirects.

## Rules the queue keeps

- **Retries:** a failure is retried after 1, 4, 9 and 16 minutes; after five
  attempts the message is marked `failed` and shows in the office's outbox.
  A 4xx from the provider (bad address) is not retried.
- **Preferences:** a notification is also emailed only if the person wants
  email for that category (Notification settings). Class changes and safety
  notices cannot be switched off.
- **Quiet hours:** email waits until a person's quiet hours end — except a
  cancellation for today, which goes at once.
- **No secrets in the browser:** provider keys live only in the worker's
  environment.

The demo build has no server, so its office "Run automations" button and the
office's open app stand in for the scheduler.

## Branded templates (ready, not yet wired)

`src/lib/branded-print.ts` renders each kind of message a school sends (a class
moves or is cancelled, a cover teacher, a fee due, an invitation, an absence
received) as `{ subject, text, html }` from data: white, the school's name
first, its colour on the rule and the button, the Notice word leading the
subject ("MOVED: Grade 2 Ballet…"), plain text first, Swayvo signing off.
Every value is escaped. Preview them for the sample schools on `/design`
("School documents"). Nothing calls them yet: when delivery is decided
(R-003), the worker passes `html` as Postmark's `HtmlBody` / Resend's `html`
beside the existing text body.

## Daily digest and calendar feed

- People who choose **one email a day** get their routine notifications as a single email at 5pm school
  time; `app.send_digests()` runs from `app.tick()`. Urgent notices (a class cancelled today, a safety
  alert) are still sent straight away.
- **Calendar subscription:** `scripts/calendar-feed.mts` serves `GET /calendar/<token>.ics` from
  `app.calendar_feed()`. Run it behind the same HTTPS front door as the app (`DATABASE_URL`, `PORT`).
  Tokens are random, one per person per school, and replaced or turned off from the app.

## Brevo (chosen for email and texts)

Brevo is EU-based and sends both email and texts, so one account covers both.

- **Sending:** `DELIVERY_EMAIL=brevo`, `DELIVERY_SMS=brevo`, `BREVO_API_KEY` (Brevo → SMTP & API → API keys),
  `BREVO_SMS_SENDER` (e.g. `Northstar`; UK networks show it as the sender), `DELIVERY_FROM`
  (an address on the domain you verified in Brevo).
- **Phone numbers** are sent in international form: `07700 900111` becomes `447700900111`
  (`internationalPhone` in `src/lib/delivery/providers.ts`; Twilio gets the same with a `+`). A number that cannot be
  a mobile is not sent and is listed under Delivery problems.
- **Delivery reports:** Brevo does not sign its webhooks, so the webhook URL carries a secret. In Brevo →
  Transactional → Settings → Webhooks (and the SMS webhook), add
  `https://<app>/api/delivery/receipt/brevo/?key=<BREVO_WEBHOOK_SECRET>` (note the slash before `?`), or
  `https://swayvo:<BREVO_WEBHOOK_SECRET>@<app>/api/delivery/receipt/brevo/`, or the plain URL with the secret as its
  Bearer token. While the app is a protected Vercel preview, also add
  `&x-vercel-protection-bypass=<bypass secret>` (Vercel → Settings → Deployment Protection → Protection Bypass for
  Automation). Events used: delivered, hard bounce, invalid email, blocked, spam
  complaint, error; for texts delivered, hard bounce, rejected, blacklisted. Soft bounces are retried by Brevo and
  ignored here.
- **Sign-in emails** (Supabase Auth) go through Brevo's SMTP relay: host `smtp-relay.brevo.com`, port `587`, user =
  your Brevo SMTP login, password = an SMTP key (Brevo → SMTP & API → SMTP). See HOSTING-SETUP.md.
- Free plan: about 300 emails a day — enough for the pilot. Texts are paid per message from SMS credits.
