# Payments

## What works today

- Invoices with typed lines (tuition, term fee, exam fee, show fee, costume…),
  line and invoice discounts, drafts, issuing, voiding with a reason.
- **Billing runs** for a term or a month. A run never bills a family twice for
  a period: lines that name the class are matched child by child (so a
  mid-term joiner is still billed), and a family that already has any other
  tuition invoice for the period — imported, hand-made — is skipped and listed
  as "Already billed for this period". The office can include a skipped family
  with a reason, which is logged against the family (migration 0045).
- **Discounts:** sibling and multi-class rules, and per-family bursaries or
  staff rates. Ending a family discount stops it applying to any later run;
  its history is kept.
- **Bank transfer and cash** recorded by the office, against an invoice or on
  account ("Record payment" on the family's account). Money on account is
  applied to the oldest open invoice; anything over is held as credit.
- **Goodwill credit:** "Add credit" on the family's account, with a reason.
  It comes off what they owe now, then their next invoices.
- **Credit notes:** "Credit note" on an issued invoice lowers what it charges,
  with a reason. The value either comes off what is still owed (any rest is
  held as credit for the next invoice) or is handed back as a refund. Credit
  notes are numbered CN-1001…, appear on the family statement and in the Xero
  export (as negative sales invoices, which Xero imports as credit notes).
- **Refunds of money the studio took itself** (transfer, cash). Refunding a
  payment on an invoice issues a credit note and the invoice **stays settled**:
  the family was charged less, so nothing becomes owed and nobody is chased.
  A payment that was recorded by mistake can instead be reversed, which
  reopens the invoice. Every refund is its own dated row.
- **Family statement:** invoices, payments, credit notes, goodwill credit and
  refunds, oldest first, with a running balance (family record → Statement).
- Family balance, outstanding, overdue and failed-payment views — all derived
  in the database (migrations 0016, 0045).
- **Paying by transfer:** the owner enters the school's bank details (payee,
  sort code, account number, optional IBAN) in Settings → Money. Families see
  them under Payments → How to pay, each with a Copy button, with the invoice
  number as the reference — or, for several invoices, one family reference
  (for example `WRIGHT-0001`) that the office matches when recording it.
- **Coming up:** families see each child's expected costs — next term's fees
  (an estimate from this term's prices), confirmed event, competition and exam
  fees, costumes and private lessons — with dates, a total, and whether each
  is Expected, Invoiced or Paid. A confirmed private lesson with a price
  raises a draft invoice for the office to check and send.
- **In-app notifications** (respecting each family's preferences): a new
  invoice, a payment received, an invoice due within three days, and a
  confirmed event place. Email and push follow once delivery is connected.
- **Payment reminders** to every overdue family at once, with a preview of
  exactly what each family will read; one message each, logged per family.
- Parents see every invoice sent to them (never drafts), its lines and what
  has been paid against it.

## Card payments with Stripe Connect (B6, hosted mode)

No card data ever touches Swayvo. Each school has its own Stripe account
(Connect, made with **Accounts v2** and the **full Stripe dashboard**: Stripe
no longer lets new platforms create accounts with `POST /v1/accounts`, and an
Express dashboard would make Swayvo pay every school's card fees and carry
its losses); parents pay on Stripe's hosted Checkout **on the
school's account** (a direct charge: the school is the seller, the payment is
on its statement, Stripe's fee comes out of it, refunds and disputes are its
own). Swayvo's share is `STRIPE_PLATFORM_FEE_BPS` (basis points, default 0,
at most 1000). The static demo has no server, so it says card payments work
in the live app.

**The school (owner only): Studio › Money › Card payments.**
`POST /api/stripe/connect/ { studio, action }` (`lib/server/payments-route.ts`):

- `start` makes the account once (`POST /v2/core/accounts`, Stripe-Version
  `2026-11-18.endive`: GB, GBP, merchant configuration with card payments,
  fees and losses collected by Stripe; idempotency key
  `connect-account-v2:<studio>`), keeps it in `studio_stripe` (0096), and
  answers a one-use link to Stripe's onboarding. Stripe sends the owner back
  to `/studio/?stripe=back#money` (or `stripe=again` if the link expired), and
  the page asks `refresh`.
- `refresh` reads the account from Stripe and keeps `charges_enabled`,
  `payouts_enabled`, `details_submitted` and what is still due. The
  `account.updated` webhook keeps the same, whenever Stripe changes it.
- `dashboard` is the school's own Stripe dashboard at dashboard.stripe.com,
  signed in with the Stripe login made during sign-up (payouts,
  refunds, disputes).

The database decides who may, as the signed-in person
(`app.stripe_connect_state`, owner only); Stripe is called only after.

**The parent: Payments › "Pay £x by card"**, shown on each unpaid invoice once
the school's account can take cards (`app.cards_enabled`).
`POST /api/pay/ { invoice }` reads `app.invoice_checkout` **as the parent**:
it must be their own, issued and not hidden from them, with money still
owed, and the school must be able to take cards (else `NOT_FOUND`,
`NOTHING_OWED`, `NOT_READY`). The amount and the account come from the
database, never the browser. The Checkout Session (idempotency key
`checkout:<invoice>:<owed>:<user>`) carries the invoice id in its metadata;
back at `/family/payments/?paid=INV-…` the page says thank you and checks
for the payment for a minute.

**Setting it up** (Stripe test mode first):

1. Stripe → Connect, platform name Swayvo. Everything else (status, the
   onboarding link, Checkout, webhooks) stays on the v1 API, which works with
   v2 accounts.
2. `STRIPE_SECRET_KEY` in Vercel (secret).
3. Two webhook endpoints at `/api/stripe/webhook/` (add the Vercel bypass
   query parameter on a protected preview): one for **your account** and one
   for **connected accounts**, each with `checkout.session.*`,
   `payment_intent.succeeded`, `payment_intent.payment_failed`,
   `charge.refunded`, `charge.refund.updated`, `charge.dispute.*`; the
   connected one also `account.updated`. Their signing secrets go in
   `STRIPE_WEBHOOK_SECRET` and `STRIPE_CONNECT_WEBHOOK_SECRET`.

Tested with a fake Stripe (`tests/stripe-connect.test.ts`).

**2. `POST /api/stripe/webhook/`** — built (hosted build only:
`src/app/api/stripe/webhook/route.hosted.ts`, `lib/server/stripe-route.ts`).
The raw body is checked against `Stripe-Signature` with
`STRIPE_WEBHOOK_SECRET` (or `STRIPE_CONNECT_WEBHOOK_SECRET` for the Connect
endpoint), signed in the last five minutes; only then is it parsed and passed
to `RECORD_EVENT_SQL` as `service_role`. 200 once recorded or a duplicate,
400 for a bad signature, 503 with no secret set, 500 if the database failed
(Stripe retries). Use the trailing slash in the endpoint URL. Tested with
locally signed payloads (`tests/hosted-jobs.test.ts`).

`app.record_provider_event(provider, event_id, type, payload)` (migration
0074) is executable by `service_role` only and does all of the ledger work:

| Stripe event | What the ledger does |
|---|---|
| `checkout.session.completed`, `…async_payment_succeeded`, `payment_intent.succeeded` | Records the card payment against the invoice in its metadata. Money beyond what the invoice still wants is credit, applied to the family's other open invoices. |
| `checkout.session.async_payment_failed`, `payment_intent.payment_failed` | Records the declined attempt (not money). It shows under **Payment exceptions** until the invoice is paid. |
| `charge.refunded` | Records the refund (cumulative, so replays change nothing). As with the office's own refunds, money handed back is a **credit note** — the invoice stays settled and the family is not chased. |
| `charge.refund.updated` / `refund.failed` with status `failed` | Takes the refund back off the ledger (the money never left) and lists **Refund failed**: the family is in credit until it is handed back another way. |
| `charge.dispute.created` / `.updated` | Lists **Disputed**: respond with Stripe before its deadline. |
| `charge.dispute.closed` | `lost`: the money is charged back, the invoice is owed again, listed as **Charged back**. `won`: nothing changes. |
| A paid event naming no invoice we know | Kept as **unmatched** money for the school in its metadata (`studio_id`), for the office to match to a family. |
| Anything else | Kept, ignored. |

**Duplicates cannot double-count.** Every event is stored once by its event
id: a retried webhook returns the first result (`duplicate: true`). The same
payment reported by two event types is one payment (unique on
`(provider, provider_ref)`). Payments the office records carry an
idempotency key, one per opened form, so a double tap or a retry after a
dropped connection records the money once.

All of this is tested now, with the live connection still off
(`tests/payment-exceptions.test.ts`, `tests/payment-reconciliation.test.ts`).
`apply_provider_event` remains for callers that already translate events
themselves (`toLedgerEvent`).

## Payment exceptions (office, Billing)

One queue on **Billing**, and an item on **Today** when it is not empty:
declined cards, disputes, chargebacks, refunds that failed, money nobody
can place (a bank line with no recognisable reference — the office can
record one with **Money we can’t place**), and real money left over as
credit after an overpayment. Each row says what happened, for whom, how
much, and offers what resolves it: open the invoice, match the money to a
family (and invoice), refund from the family's account, or mark it resolved
with a note, which is kept in the school's history. A declined card clears
itself once the invoice is paid. While cards are not connected, card rows
in the demo data are marked "(demo)" and are left off Today.

**Environment:** `STRIPE_SECRET_KEY` (server only), `STRIPE_WEBHOOK_SECRET`
(server only), `NEXT_PUBLIC_PAYMENTS_PROVIDER=stripe`. Use test mode keys
(`sk_test_…`) until the studio has been through Stripe's onboarding.

## Deliberately not built

- **Direct debit / recurring billing.** Monthly pricing exists on classes;
  automatic monthly invoicing is the next step and belongs in the scheduler.
- **Card refunds from Swayvo.** They are made in Stripe, and arrive here via
  the webhook, so the ledger can never claim a refund the bank has not made.
  Each one is recorded as a credit note and a refund (0074).
- **Due-date reminders on a schedule.** `app.notify_invoices_due()` is
  idempotent. In the demo it runs when a family opens the app; a server
  deployment should also call it from its scheduled job (`app.tick`).
