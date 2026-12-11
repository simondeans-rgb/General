# Running Swayvo for many schools

Swayvo is sold to dance schools. Each school is a separate account (a
`studio`) with its own people in five roles — owner, administrator, teacher,
parent, student. Above them sits the **platform**: Swayvo's own staff, who set
schools up, manage plans and status, and help when asked.

## Who can do what

| | Swayvo staff | Owner | Administrator | Teacher | Parent / student |
|---|---|---|---|---|---|
| Create a school, invite its owner | ✓ | | | | |
| Change a school's plan or status | ✓ | | | | |
| Edit plan prices and limits | super admin | | | | |
| Erase a cancelled school | super admin, after 30 days | | | | |
| Invite owners and administrators | ✓ (when setting up) | ✓ | | | |
| Invite teachers, parents, students | | ✓ | ✓ | | |
| Change staff roles | | ✓ | | | |
| Remove someone's access | | ✓ | teachers, parents, students | | |
| Let Swayvo support in | | ✓ | | | |
| Export all the school's data | | ✓ | | | |
| See inside a school | only with the owner's grant, read-only, no health records | ✓ | ✓ | own classes | own family |

## Each school's brand

Every school shows its own **name, logo and colour** to its owner, staff,
parents and students, with a small "powered by Swayvo" credit (under the
name in the sidebar; at the foot of each page on a phone). Swayvo's own
console keeps Swayvo's colours. The owner sets it under **Account → Your
brand**, with a live preview; it is also a step in Setup.

- **One colour, used exactly.** The school picks a preset or enters the exact
  hex code from its brand guidelines (with or without `#`, 3 or 6 digits), or
  chooses visually. That exact colour is used for every coloured surface. To
  keep it readable, the text on it is white or black, whichever passes WCAG AA
  — one always does — and the thin details drawn in the brand colour on white
  (links, focus outlines) use a deeper shade of it only if the exact colour
  would be too faint. The owner is told when either applies.
- **Logo upload.** Any PNG, JPG, WebP or SVG up to 5 MB. It is redrawn in the
  browser to a PNG no larger than 256 px before it is saved, so scripts in an
  SVG, photo metadata and huge originals never reach the database. The
  database also refuses anything but a PNG/JPEG/WebP data URL (the demo) or an
  https link (file storage, in production).
- Only the owner can change the brand, and not while the account is paused.

## The console (`/platform`)

- **Schools** — every school with its owner, plan, status and usage against
  the plan's limits; monthly revenue from paying plans; trials ending soon;
  schools overdue or suspended.
- **A school** — change plan; extend a trial; mark paid or overdue; suspend
  or cancel (with a reason the owner sees); reinstate; erase once a
  cancellation's notice period is over. Counts of people by role, never
  names. Owner and administrator invitations, with fresh links. Open a
  read-only support view when the owner has allowed it. The account's
  history.
- **Plans** — price and limits for each plan. Moving a school down a plan
  never deletes anything; it only stops additions over the new limit.

## A school's Account page (`/account`)

Plan and usage; everyone with access, grouped by role, with role changes and
removal; pending invitations; Swayvo support access (owner only); export
everything as JSON (owner only).

## Lifecycle

```
created ──▶ trialling ──▶ active ◀──▶ past_due
                │            │            │
                └────────────┴──▶ suspended ──▶ cancelled ──(30 days)──▶ erased
                                      ▲  reinstate  │
                                      └─────────────┘
```

Suspended and cancelled schools are **read-only**: everyone can still sign in
and look, the owner can export, nothing can change. This is enforced by
Postgres — their memberships only exist inside read-only transactions.

## Schools paying Swayvo (B7, hosted mode)

Each school pays monthly by card through **Stripe Billing on Swayvo's own
Stripe account**. Card details stay with Stripe.

- **Account › Plan** (owner): each paid plan that fits the school has
  **Pay for <plan> by card**, or **Add card for <plan>** during a free trial.
  That opens Stripe Checkout for a monthly subscription
  (`POST /api/billing/`, `lib/server/billing-route.ts`). A trial ending more
  than two days away is kept: the card is saved and the first payment is
  taken when the trial ends.
- Once subscribed, **Manage billing** opens Stripe's Customer Portal: the
  card, invoices and receipts, a change of plan (the next payment follows the
  new price, prorated) and cancellation (at the end of the month paid for).
  The owner's own **Move to** is refused while a subscription runs, so the
  plan and the bill never disagree.
- Stripe's `customer.subscription.*`, `invoice.paid`,
  `invoice.payment_failed` and subscription `checkout.session.completed`
  events reach `/api/stripe/webhook/`, which **reads the subscription from
  Stripe as it is now** (events can arrive out of order) and calls
  `app.billing_subscription_event` (0097): the plan follows the
  subscription's price, and the status follows its state:

  | Stripe | School |
  |---|---|
  | trialing | trialling, trial end from Stripe |
  | active | active; reinstated if billing had suspended it |
  | past_due, unpaid | past_due: fully usable, the owner sees what to do |
  | canceled, incomplete_expired | past_due: the subscription has ended |

- **Grace period:** past due for 14 days → suspended (read-only, nothing
  deleted) by `app.billing_grace()` in the scheduled tick; the first
  successful payment reinstates it. A suspension or cancellation made by
  Swayvo staff in the console is never undone by Stripe.
- Prices: one Stripe product per plan (`swayvo_plan_<code>`) and a monthly
  GBP price with the lookup key `swayvo_<code>_<pence>_gbp_month`, made on
  first use. Changing a plan's price in the console makes a new Stripe price
  for new subscriptions; existing subscribers keep theirs until moved.
- Not included: VAT (Stripe Tax is off) and Swayvo's own emails about failed
  payments (turn on Stripe's customer emails in Stripe → Settings → Billing).

## Invitations

Single-use links valid for 14 days. The database stores a SHA-256 hash, not
the token, so the link is shown once when created ("New link" makes another
and withdraws the old). In production the person creates their login with
Supabase Auth first; if their sign-in email differs from the invited
address, acceptance is refused. A parent is invited into a specific family; a
student's login stays off until a parent approves it.

## What is not built yet

- **Sending invitation emails.** Links are copied by hand today.
- **Self-serve sign-up.** Chosen against for now: Swayvo creates schools.
- **Automatic trial expiry.** Trials show their end date; moving an expired
  trial on is a manual decision in the console.
