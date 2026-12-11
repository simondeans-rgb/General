/* The office's view of the ledger. Every figure is a sum over rows the
   database derived (see migration 0016) — nothing here does arithmetic that
   could drift from what a family is shown. */

export type BillingSummary = {
  outstanding_minor: string; owing_families: number; overdue_minor: string; overdue_invoices: number;
  failed_payments: number; failed_minor: string; collected_30d_minor: string; credit_minor: string;
};

export const SUMMARY = `
select
  coalesce((select sum(balance_minor) from family where deleted_at is null and balance_minor > 0), 0)::bigint as outstanding_minor,
  (select count(*)::int from family where deleted_at is null and balance_minor > 0) as owing_families,
  coalesce((select sum(total_minor - paid_minor) from invoice where deleted_at is null
             and status in ('issued','part_paid','refunded') and due_on < current_date), 0)::bigint as overdue_minor,
  (select count(*)::int from invoice where deleted_at is null
     and status in ('issued','part_paid','refunded') and due_on < current_date) as overdue_invoices,
  (select count(*)::int from payment p where p.deleted_at is null and p.failure_code is not null
     and p.succeeded_at is null and exists (select 1 from invoice i where i.id = p.invoice_id
       and i.status in ('issued','part_paid'))) as failed_payments,
  coalesce((select sum(p.amount_minor) from payment p where p.deleted_at is null and p.failure_code is not null
     and p.succeeded_at is null and exists (select 1 from invoice i where i.id = p.invoice_id
       and i.status in ('issued','part_paid'))), 0)::bigint as failed_minor,
  coalesce((select sum(amount_minor - refunded_minor) from payment where deleted_at is null
     and succeeded_at >= now() - interval '30 days' and method not in ('account','credit')), 0)::bigint
     as collected_30d_minor,
  coalesce((select -sum(balance_minor) from family where deleted_at is null and balance_minor < 0), 0)::bigint as credit_minor`;

/** SUMMARY for one location ($1, its name), so the totals follow the
 *  location filter (U8). Money comes from location_money (0062): invoices
 *  split by their class lines, payments following their invoice. Families
 *  and invoices count at a location when an invoice has a class line there,
 *  or, with no class lines, when the family has a child in a class there. */
export const SUMMARY_AT = `
with loc as (select id from location where name = $1 and deleted_at is null),
m as (select lm.* from location_money lm where lm.location_id in (select id from loc)),
fam_here as (select distinct s.family_id from enrolment e join student s on s.id = e.student_id join class c on c.id = e.class_id
              where e.status = 'active' and e.deleted_at is null and c.location_id in (select id from loc)),
inv_here as (select i.* from invoice i where i.deleted_at is null and (
               exists (select 1 from invoice_item ii join class c on c.id = ii.class_id
                        where ii.invoice_id = i.id and ii.deleted_at is null and c.location_id in (select id from loc))
               or (not exists (select 1 from invoice_item ii where ii.invoice_id = i.id and ii.deleted_at is null and ii.class_id is not null)
                   and i.family_id in (select family_id from fam_here))))
select
  coalesce((select sum(outstanding_minor) from m), 0)::bigint as outstanding_minor,
  (select count(distinct family_id)::int from inv_here where status in ('issued','part_paid')) as owing_families,
  coalesce((select sum(overdue_minor) from m), 0)::bigint as overdue_minor,
  (select count(*)::int from inv_here where status in ('issued','part_paid','refunded') and due_on < current_date) as overdue_invoices,
  (select count(*)::int from payment p where p.deleted_at is null and p.failure_code is not null
     and p.succeeded_at is null and p.invoice_id in (select id from inv_here where status in ('issued','part_paid'))) as failed_payments,
  coalesce((select sum(p.amount_minor) from payment p where p.deleted_at is null and p.failure_code is not null
     and p.succeeded_at is null and p.invoice_id in (select id from inv_here where status in ('issued','part_paid'))), 0)::bigint as failed_minor,
  coalesce((select sum(collected_30d_minor) from m), 0)::bigint as collected_30d_minor,
  coalesce((select -sum(balance_minor) from family where deleted_at is null and balance_minor < 0
     and id in (select family_id from fam_here)), 0)::bigint as credit_minor`;

export type InvoiceRow = {
  id: string; number: string; status: string; issued_on: string | null; due_on: string | null;
  total_minor: string; paid_minor: string; family_id: string; family_name: string;
  overdue: boolean; failed: boolean; lines: string | null;
  /** What credit notes took off, so it is not shown as money paid (U3). */
  credited_minor?: string;
  /** Where it belongs, for the location filter (UR-33). */
  locations: string[];
  /** The guardian a split family's invoice is addressed to; null is the whole family (UR-17). */
  billed_to?: string | null;
  /** Someone it is addressed to has looked at it in Swayvo (0095). */
  seen?: boolean;
};

/** The locations a family's children are in a class at now (UR-33). */
export const FAMILY_LOCATIONS = (fam: string) => `array(select distinct l.name from student s
   join enrolment e on e.student_id = s.id and e.status = 'active' and e.deleted_at is null
   join class c on c.id = e.class_id join location l on l.id = c.location_id
  where s.family_id = ${fam} and s.deleted_at is null order by l.name)`;
/** An invoice's locations: those of the classes it bills, else its family's. */
const INVOICE_LOCATIONS = `coalesce(nullif(array(select distinct l.name from invoice_item it
   join class c on c.id = it.class_id join location l on l.id = c.location_id
  where it.invoice_id = i.id and it.deleted_at is null order by l.name), '{}'), ${FAMILY_LOCATIONS('f.id')})`;


export const INVOICES = `
select i.id, i.number, i.status, i.issued_on, i.due_on, i.total_minor, i.paid_minor,
       f.id as family_id, f.name as family_name,
       (select g.full_name from guardian g where g.id = i.billed_guardian_id) as billed_to,
       (select coalesce(sum(p.amount_minor - p.refunded_minor), 0) from payment p
         where p.invoice_id = i.id and p.deleted_at is null and p.credit_note_id is not null)::bigint as credited_minor,
       (i.status in ('issued','part_paid','refunded') and i.due_on < current_date) as overdue,
       exists (select 1 from payment p where p.invoice_id = i.id and p.deleted_at is null
                and p.failure_code is not null and p.succeeded_at is null)
         and i.status in ('issued','part_paid') as failed,
       (select string_agg(description, ', ' order by created_at) from invoice_item it
         where it.invoice_id = i.id and it.deleted_at is null) as lines,
       exists (select 1 from invoice_view v where v.invoice_id = i.id) as seen,
       ${INVOICE_LOCATIONS} as locations
  from invoice i join family f on f.id = i.family_id
 where i.deleted_at is null
 order by (i.status = 'draft') desc,
          (i.status in ('issued','part_paid','refunded')) desc,
          i.due_on desc nulls last, i.number desc`;

export type InvoiceDetail = InvoiceRow & {
  subtotal_minor: string; discount_minor: string; note: string | null; void_reason: string | null;
  family_balance_minor: string; available_credit_minor: string;
};

export const INVOICE = `
select i.id, i.number, i.status, i.issued_on, i.due_on, i.total_minor, i.paid_minor,
       i.subtotal_minor, i.discount_minor, i.note, i.void_reason,
       f.id as family_id, f.name as family_name, f.balance_minor as family_balance_minor,
       (select g.full_name from guardian g where g.id = i.billed_guardian_id) as billed_to,
       app.family_available_credit(f.id) as available_credit_minor,
       (select coalesce(sum(p.amount_minor - p.refunded_minor), 0) from payment p
         where p.invoice_id = i.id and p.deleted_at is null and p.credit_note_id is not null)::bigint as credited_minor,
       (i.status in ('issued','part_paid','refunded') and i.due_on < current_date) as overdue
  from invoice i join family f on f.id = i.family_id
 where i.id = $1`;

export type ItemRow = { id: string; kind: string; description: string; quantity: string;
  unit_minor: number; discount_minor: number; total_minor: string; student_name: string | null };

export const INVOICE_ITEMS = `
select it.id, it.kind, it.description, it.quantity, it.unit_minor, it.discount_minor, it.total_minor,
       s.first_name as student_name
  from invoice_item it left join student s on s.id = it.student_id
 where it.invoice_id = $1 and it.deleted_at is null
 order by it.created_at`;

export type PaymentRow = { id: string; amount_minor: string; refunded_minor: string; method: string;
  provider: string | null; failure_code: string | null; succeeded_at: string | null;
  created_at: string; note: string | null; credit_note_id?: string | null };

export const INVOICE_PAYMENTS = `
select id, amount_minor, refunded_minor, method, provider, failure_code, succeeded_at, created_at, note, credit_note_id
  from payment where invoice_id = $1 and deleted_at is null
 order by created_at`;

export type FamilyOption = { id: string; name: string; balance_minor: string; guardian: string | null;
  children?: string | null; postcode?: string | null };
export const FAMILY_OPTIONS = `
select f.id, f.name, f.balance_minor,
       (select g.full_name from guardian g
         where g.family_id = f.id and g.deleted_at is null order by g.is_primary desc, g.created_at limit 1) as guardian,
       (select string_agg(s.first_name, ', ' order by s.first_name) from student s
         where s.family_id = f.id and s.deleted_at is null) as children,
       f.postcode
  from family f where f.deleted_at is null order by f.name`;

/** What a family is enrolled in, priced — the raw material for a term invoice. */
export type BillableRow = { student_id: string; student_name: string; class_id: string;
  class_name: string; price_minor: number; pricing: string };
export const FAMILY_BILLABLE = `
select s.id as student_id, s.first_name as student_name, c.id as class_id, c.name as class_name,
       coalesce(e.price_minor, c.price_minor) as price_minor, c.pricing
  from enrolment e
  join student s on s.id = e.student_id
  join class c on c.id = e.class_id
 where s.family_id = $1 and e.status = 'active' and e.deleted_at is null and c.deleted_at is null
 order by s.first_name, c.name`;

export const CREATE_INVOICE =
  `select app.create_invoice($1, $2::jsonb, $3::date, $4, $5, $6) as id`;
export const ISSUE_INVOICE = `select app.issue_invoice($1)`;
export const VOID_INVOICE = `select app.void_invoice($1, $2)`;
export const RECORD_PAYMENT = `select app.record_payment($1, $2, $3, $4, $5) as id`;
/** p_mode 'credit_note' (default): the family was charged less — a credit note,
 *  the invoice stays settled. 'mistake': the payment was recorded in error. */
export const REFUND_PAYMENT = `select app.refund_payment($1, $2, $3, $4)`;

/* ── Credit notes, credit on account and the family statement (0045) ───── */
export type CreditNoteRow = { id: string; number: string; amount_minor: string; reason: string;
  applied_minor: string; refunded_minor: string; account_minor: string; created_at: string };
export const INVOICE_CREDIT_NOTES = `
select id, number, amount_minor, reason, applied_minor, refunded_minor, account_minor, created_at
  from credit_note where invoice_id = $1 order by created_at`;
/** p_settle 'account' (off what is owed, any rest held on account) or 'refund'. */
export const ISSUE_CREDIT_NOTE = `select app.issue_credit_note($1, $2, $3, $4) as id`;
export const ADD_FAMILY_CREDIT = `select app.add_family_credit($1, $2, $3) as id`;

export type FamilyAccount = { id: string; name: string; balance_minor: string; credit_minor: string;
  open_minor: string; reference: string };
export const FAMILY_ACCOUNT = `
select f.id, f.name, f.balance_minor, app.family_available_credit(f.id) as credit_minor,
       coalesce((select sum(total_minor - paid_minor) from invoice i where i.family_id = f.id and i.deleted_at is null
                  and i.status in ('issued','part_paid','refunded')), 0)::bigint as open_minor,
       app.payment_reference(f.name, f.id) as reference
  from family f where f.id = $1 and f.deleted_at is null`;

/** Every movement on a family's account, oldest first, with a running balance:
 *  invoices, money received, credit notes, goodwill credit and refunds. Credit
 *  moving inside the ledger (credit on account applied to an invoice) is not a
 *  movement and is left out. Positive is owed by the family. */
export type StatementLine = { on_date: string; kind: 'invoice' | 'payment' | 'credit' | 'credit_note' | 'refund';
  ref: string | null; detail: string | null; amount_minor: string; balance_minor: string };
export const FAMILY_STATEMENT = `
with l as (
  select i.created_at as at, coalesce(i.issued_on, i.created_at::date) as on_date, 'invoice' as kind, i.number as ref,
         (select string_agg(it.description, ', ' order by it.created_at) from invoice_item it
           where it.invoice_id = i.id and it.deleted_at is null) as detail,
         i.total_minor as amount_minor
    from invoice i where i.family_id = $1 and i.deleted_at is null and i.status not in ('draft', 'void')
  union all
  select p.succeeded_at, p.succeeded_at::date, 'payment', i.number, p.method, -p.amount_minor
    from payment p left join invoice i on i.id = p.invoice_id
   where p.family_id = $1 and p.deleted_at is null and p.succeeded_at is not null
     and p.method in ('card', 'direct_debit', 'bank_transfer', 'cash')
  union all
  select p.succeeded_at, p.succeeded_at::date, 'credit', null, p.note, -p.amount_minor
    from payment p where p.family_id = $1 and p.deleted_at is null and p.succeeded_at is not null
     and p.method = 'credit' and p.credit_note_id is null
  union all
  select cn.created_at, cn.created_at::date, 'credit_note', cn.number, i.number || ' · ' || cn.reason, -cn.amount_minor
    from credit_note cn join invoice i on i.id = cn.invoice_id where cn.family_id = $1
  union all
  select r.created_at, r.created_at::date, 'refund', i.number, r.reason, r.amount_minor
    from refund r join payment p on p.id = r.payment_id left join invoice i on i.id = p.invoice_id
   where r.family_id = $1 and r.status = 'succeeded'
  union all
  -- Refunds from before they were itemised, and chargebacks. A refund that
  -- failed (0074) is not money handed back.
  select p.updated_at, p.updated_at::date, 'refund', i.number, null,
         p.refunded_minor - coalesce((select sum(r.amount_minor) from refund r where r.payment_id = p.id and r.status = 'succeeded'), 0)
    from payment p left join invoice i on i.id = p.invoice_id
   where p.family_id = $1 and p.deleted_at is null
     and p.refunded_minor > coalesce((select sum(r.amount_minor) from refund r where r.payment_id = p.id and r.status = 'succeeded'), 0)
)
select on_date, kind, ref, detail, amount_minor,
       sum(amount_minor) over (order by at, array_position(array['invoice','payment','credit','credit_note','refund'], kind)
                               rows unbounded preceding) as balance_minor
  from l order by at, array_position(array['invoice','payment','credit','credit_note','refund'], kind)`;

/* ── Payment reminders to many families (0045) ───────────────────────────── */
export type OverdueFamily = { family_id: string; family_name: string; overdue_minor: string; invoices: string;
  oldest_due: string; last_reminded: string | null; uses_app: boolean; locations: string[] };
export const OVERDUE_FAMILIES = `
select f.id as family_id, f.name as family_name, sum(i.total_minor - i.paid_minor)::bigint as overdue_minor,
       string_agg(i.number, ', ' order by i.due_on, i.number) as invoices, min(i.due_on) as oldest_due,
       app.last_payment_reminder(f.id) as last_reminded,
       exists (select 1 from guardian g where g.family_id = f.id and g.user_id is not null and g.deleted_at is null) as uses_app,
       ${FAMILY_LOCATIONS('f.id')} as locations
  from invoice i join family f on f.id = i.family_id
 where i.deleted_at is null and i.status in ('issued','part_paid','refunded')
   and i.total_minor > i.paid_minor and i.due_on < current_date
 group by f.id, f.name order by min(i.due_on), f.name`;
export const REMINDER_PREVIEW = `
select app.fill_payment_reminder($1, $2) as subject, app.fill_payment_reminder($1, $3) as body`;
export const SEND_REMINDERS = `select app.send_payment_reminders($1::uuid[], $2, $3) as sent`;

/* ── Bank details and the family reference (0045) ────────────────────────── */
export type BankDetails = { studio_id: string; payee_name: string; sort_code: string; account_number: string;
  iban: string | null; updated_at: string };
export const BANK_DETAILS = `
select b.studio_id, b.payee_name, b.sort_code, b.account_number, b.iban, b.updated_at
  from studio_bank_details b where b.studio_id = $1`;
export const SET_BANK_DETAILS = `select app.set_bank_details($1, $2, $3, $4, $5)`;

/** What a family needs to pay by transfer. */
export type PaymentInfo = { family_id: string; reference: string; payee_name: string | null;
  sort_code: string | null; account_number: string | null; iban: string | null;
  /** The school takes card payments through Stripe (0096). */
  cards?: boolean };
export const MY_PAYMENT_INFO = `
select f.id as family_id, app.payment_reference(f.name, f.id) as reference,
       b.payee_name, b.sort_code, b.account_number, b.iban, app.cards_enabled(f.studio_id) as cards
  from family f left join studio_bank_details b on b.studio_id = f.studio_id
 where f.deleted_at is null and f.id in (select app.guardian_family_ids())
 order by f.created_at limit 1`;

/* ── What is coming up for a family (0045) ───────────────────────────────── */
export type UpcomingCost = { family_id: string; student_id: string; child: string; kind: string; title: string;
  due_on: string | null; amount_minor: string; state: 'expected' | 'invoiced' | 'paid'; invoice_number: string | null };
export const UPCOMING_COSTS = `select * from app.upcoming_costs($1::uuid)`;
/** Invoices due within three days, told once, in the bell (UR-23). Idempotent. */
export const NOTIFY_DUE = `select app.notify_invoices_due() as n`;

export const REMINDER_TEMPLATE = `
select subject, body from communication_template
 where name = 'Payment reminder' and deleted_at is null limit 1`;
export const PRIMARY_GUARDIAN = `
select split_part(full_name, ' ', 1) as first_name from guardian
 where family_id = $1 and deleted_at is null order by is_primary desc limit 1`;
export const SEND_DIRECT = `
insert into communication (studio_id, kind, channel, family_id, subject, body, sent_by)
select studio_id, 'direct', 'in_app', id, $2, $3, auth.uid() from family where id = $1
returning id`;

/* ── Term billing runs and discount rules (migration 0024) ──────────────── */
export type BillingLine = {
  family_id: string; family_name: string; student_id: string; student_name: string;
  class_id: string; class_name: string; description: string; quantity: string;
  unit_minor: number; discount_minor: number; discount_reason: string | null; period_start: string | null;
};
export type DiscountRule = { id: string; kind: 'sibling' | 'multi_class'; from_nth: number; percent: number; enabled: boolean };
export type BillingRun = { id: string; term_name: string; period_month: string | null; status: string; due_on: string; invoice_count: number; total_minor: string; created_at: string; issued_at: string | null };

export const BILLING_TERMS = `select id, name, starts_on, ends_on from term where deleted_at is null order by starts_on desc`;
export const BILLING_LINES = `select * from app.billing_lines($1, $2::date, $3::uuid[])`;
/** Each class's location, to narrow the run preview by location (UR-33). */
export const CLASS_LOCATIONS = `select c.id, l.name as location from class c join location l on l.id = c.location_id where c.deleted_at is null`;
export const DISCOUNT_RULES = `select id, kind, from_nth, percent, enabled from discount_rule order by kind desc`;
export const SET_DISCOUNT_RULE = `update discount_rule set enabled = $2, percent = $3, from_nth = $4 where id = $1 returning id`;
export const BILLING_RUNS = `
select r.id, t.name as term_name, r.period_month, r.status, r.due_on, r.invoice_count, r.total_minor, r.created_at, r.issued_at
  from billing_run r join term t on t.id = r.term_id
 where r.status <> 'discarded' order by r.created_at desc limit 10`;
export const CREATE_BILLING_RUN = `select app.create_billing_run($1, $2::date, $3::date, $4::uuid[], $5) as id`;
/** Families the run leaves out because they already have an invoice for the
 *  period that does not name the class (imported, hand-made). */
export type SkippedFamily = { family_id: string; family_name: string; invoices: string; invoice_ids: string[];
  billed_minor: string; would_raise_minor: string };
export const BILLING_SKIPPED = `select * from app.billing_skipped($1, $2::date)`;
export const ISSUE_BILLING_RUN = `select app.issue_billing_run($1) as n`;
export const DISCARD_BILLING_RUN = `select app.discard_billing_run($1)`;

/* ── Family discounts, aged debt and Xero (migration 0039) ───────────────── */
export type FamilyDiscount = { id: string; family_id: string; family_name: string; kind: 'percent' | 'fixed'; amount: number;
  reason: 'bursary' | 'staff' | 'loyalty' | 'other'; note: string | null; starts_on: string; ends_on: string | null };
export const FAMILY_DISCOUNTS = `
select d.id, d.family_id, f.name as family_name, d.kind, d.amount, d.reason, d.note, d.starts_on, d.ends_on
  from family_discount d join family f on f.id = d.family_id
 where d.deleted_at is null and d.ended_at is null and (d.ends_on is null or d.ends_on >= current_date)
 order by f.name`;
export const ADD_FAMILY_DISCOUNT = `
insert into family_discount (family_id, kind, amount, reason, note, starts_on, ends_on)
values ($1, $2, $3, $4, nullif($5, ''), coalesce($6::date, current_date), $7::date) returning id`;
/** Through a function: a soft delete with RETURNING was hidden by the row's own
 *  policy, so ending silently failed (UR-10, admins D2). */
export const END_FAMILY_DISCOUNT = `select app.end_family_discount($1)`;
/** Families for a picker, with what tells two of the same name apart (U8). */
export type FamilyPick = { id: string; name: string; guardian: string | null; children: string | null; postcode: string | null };
export const FAMILY_PICK = `
select f.id, f.name,
       (select g.full_name from guardian g
         where g.family_id = f.id and g.deleted_at is null order by g.is_primary desc, g.created_at limit 1) as guardian,
       (select string_agg(s.first_name, ', ' order by s.first_name) from student s
         where s.family_id = f.id and s.deleted_at is null) as children,
       f.postcode
  from family f where f.deleted_at is null and not f.is_prospect order by f.name`;

export type AgedDebt = { family_id: string; family_name: string; current_minor: string; d31_60: string; d61_90: string; d90_plus: string; total: string };
const MY_STUDIO = `(select id from studio where app.is_admin(id) order by name limit 1)`;
export const AGED_DEBT = `select * from app.aged_debt(${MY_STUDIO})`;

/** Sales invoices in Xero's import layout: one row per line, UK dates. */
export const XERO_EXPORT = `
with lines as (
  select i.id, i.number, f.name as contact, (select g.email from guardian g where g.family_id = f.id and g.deleted_at is null
            order by g.is_primary desc, g.created_at limit 1) as email,
         coalesce(i.issued_on, i.created_at::date) as inv_date, i.due_on, t.name as term,
         ii.description, ii.quantity, ii.total_minor, ii.created_at, 0 as ord
    from invoice i join family f on f.id = i.family_id join invoice_item ii on ii.invoice_id = i.id and ii.deleted_at is null
    left join term t on t.id = i.term_id
   where i.deleted_at is null and i.status not in ('draft', 'void')
  union all
  select i.id, i.number, f.name, null, coalesce(i.issued_on, i.created_at::date), i.due_on, t.name,
         'Discount', 1, -i.discount_minor, i.created_at, 1
    from invoice i join family f on f.id = i.family_id left join term t on t.id = i.term_id
   where i.deleted_at is null and i.status not in ('draft', 'void') and i.discount_minor > 0
  union all
  -- Credit notes: a negative sales invoice, which Xero imports as a credit note.
  select cn.id, cn.number, f.name, null, cn.created_at::date, cn.created_at::date, i.number,
         'Credit note for ' || i.number || ': ' || cn.reason, 1, -cn.amount_minor, cn.created_at, 2
    from credit_note cn join invoice i on i.id = cn.invoice_id join family f on f.id = cn.family_id
)
select contact as "*ContactName", coalesce(email, '') as "EmailAddress", number as "*InvoiceNumber", coalesce(term, '') as "Reference",
       to_char(inv_date, 'DD/MM/YYYY') as "*InvoiceDate", to_char(due_on, 'DD/MM/YYYY') as "*DueDate",
       description as "*Description", quantity as "*Quantity", round(total_minor / quantity / 100.0, 2) as "*UnitAmount",
       '200' as "*AccountCode", 'No VAT' as "*TaxType", 'GBP' as "Currency"
  from lines order by number, ord, created_at`;
/** $1: a location name, or null for every location (UR-33). */
export const AGED_DEBT_EXPORT = `
select family_name as family, round(current_minor / 100.0, 2) as "0-30 days", round(d31_60 / 100.0, 2) as "31-60 days",
       round(d61_90 / 100.0, 2) as "61-90 days", round(d90_plus / 100.0, 2) as "90+ days", round(total / 100.0, 2) as total
  from app.aged_debt(${MY_STUDIO}) a
 where $1::text is null or $1::text = any(${FAMILY_LOCATIONS('a.family_id')})`;

/** Every invoice, flat, for the accountant (R-012). */
export const INVOICES_EXPORT = `
select i.number, f.name as family, i.status::text as status, i.issued_on, i.due_on,
       round(i.subtotal_minor / 100.0, 2) as subtotal, round(i.discount_minor / 100.0, 2) as discount,
       round(i.total_minor / 100.0, 2) as total, round(i.paid_minor / 100.0, 2) as paid,
       round((i.total_minor - i.paid_minor) / 100.0, 2) as outstanding, t.name as term
  from invoice i join family f on f.id = i.family_id left join term t on t.id = i.term_id
 where i.deleted_at is null order by i.number`;
export const PAYMENTS_EXPORT = `
select p.succeeded_at::date as date, f.name as family, i.number as invoice, p.method,
       round(p.amount_minor / 100.0, 2) as amount,
       case when p.failure_code is not null then 'failed' when p.succeeded_at is null then 'pending' else 'succeeded' end as status,
       p.provider_ref as reference
  from payment p join family f on f.id = p.family_id left join invoice i on i.id = p.invoice_id
 where p.deleted_at is null order by p.created_at`;

/* ── Who pays: split billing between guardians (UR-17, 0052) ─────────────── */
export type FamilyBilling = { mode: 'family' | 'one' | 'percent' | 'per_child'; guardian_a: string | null;
  guardian_b: string | null; percent_a: number | null };
/** Always one row: the family's setting, or 'family' when none is set. */
export const FAMILY_BILLING = `
select coalesce(b.mode, 'family') as mode, b.guardian_a, b.guardian_b, b.percent_a
  from family f left join family_billing b on b.family_id = f.id
 where f.id = $1`;
export const FAMILY_GUARDIANS = `
select id, full_name from guardian where family_id = $1 and deleted_at is null order by is_primary desc, full_name`;
export const FAMILY_BILLING_CHILDREN = `
select s.id, s.first_name, x.guardian_id
  from student s left join family_billing_child x on x.student_id = s.id
 where s.family_id = $1 and s.deleted_at is null order by s.date_of_birth`;
export const SET_FAMILY_BILLING = `select app.set_family_billing($1, $2, $3, $4, $5, $6::jsonb)`;

/* ── Credit for reported absences (UR-56, 0052) ──────────────────────────── */
export type AbsenceCreditRow = { id: string; created_at: string; family_id: string; family_name: string; child: string;
  session_label: string; amount_minor: number; status: 'active' | 'reversed' };
export const ABSENCE_CREDITS = `
select ac.id, ac.created_at, ac.family_id, f.name as family_name, s.first_name as child,
       app.session_label(ac.session_id) as session_label, ac.amount_minor, ac.status
  from absence_credit ac join family f on f.id = ac.family_id join student s on s.id = ac.student_id
 order by ac.created_at desc limit 50`;
export const ABSENCE_CREDIT_SETTING = `
select id, absence_credit, absence_credit_fixed_minor, makeup_policy from studio where id in (select app.studio_ids()) limit 1`;
export const SET_ABSENCE_CREDIT = `
update studio set absence_credit = $2, absence_credit_fixed_minor = $3 where id = $1 returning id`;

/* ── Payment exceptions and duplicate protection (0074, SW-018) ─────────── */
/** As RECORD_PAYMENT, with an idempotency key ($6): one per opened form, so a
 *  double tap or a retry after a dropped connection records the money once. */
export const RECORD_PAYMENT_ONCE = `select app.record_payment($1, $2, $3, $4, $5, $6) as id`;

export type PaymentExceptionKind = 'failed_card' | 'disputed' | 'charged_back' | 'refund_failed' | 'unmatched' | 'held_credit';
export type PaymentException = {
  key: string; kind: PaymentExceptionKind; family_id: string | null; family_name: string | null;
  invoice_id: string | null; invoice_number: string | null; payment_id: string | null; unmatched_id: string | null;
  source: string | null; amount_minor: string; happened_at: string | null; headline: string; detail: string | null;
  action: 'open_invoice' | 'respond' | 'refund' | 'match' | 'credit';
};
const THIS_STUDIO = `(select id from studio where id in (select app.studio_ids()) limit 1)`;
export const PAYMENT_EXCEPTIONS = `select * from app.payment_exceptions(${THIS_STUDIO})`;
/** $1 studio, $2 amount, $3 'bank_transfer' | 'cash', $4 received on, $5 reference, $6 note, $7 key. */
export const RECORD_UNMATCHED = `select app.record_unmatched_payment($1, $2, $3, $4::date, $5, $6, $7) as id`;
export const RECORD_UNMATCHED_HERE = `select app.record_unmatched_payment(${THIS_STUDIO}, $1, $2, $3::date, $4, $5, $6) as id`;
/** $1 unmatched payment, $2 family, $3 invoice (optional). */
export const MATCH_UNMATCHED = `select app.match_unmatched_payment($1, $2, $3) as id`;
export const RESOLVE_EXCEPTION = `select app.resolve_payment_exception($1, $2, $3)`;
export const RESOLVE_EXCEPTION_HERE = `select app.resolve_payment_exception(${THIS_STUDIO}, $1, $2)`;
/** A family's open invoices, for matching money to one. */
export const FAMILY_OPEN_INVOICES = `
select id, number, total_minor - paid_minor as owed_minor, due_on from invoice
 where family_id = $1 and deleted_at is null and status in ('issued','part_paid','refunded') and total_minor > paid_minor
 order by due_on nulls last, number`;

/** A parent has looked at these invoices (Payments shows them; 0095). Their own only; the rest are ignored. */
export const MARK_INVOICES_SEEN = `select app.mark_invoices_seen($1::uuid[]) as n`;

/** For the office: each parent an invoice is for, whether its email arrived, and when they looked at it. */
export type SeenRow = { guardian_id: string; name: string; on_swayvo: boolean; emailed_at: string | null;
  email_status: string | null; email_problem: string | null; first_seen_at: string | null; last_seen_at: string | null; times: number | null };
export const INVOICE_SEEN = `select * from app.invoice_seen_summary($1)`;

/** The school's Stripe account, for the office (0096); no row until the owner starts. */
export type StripeState = { account_id: string; charges_enabled: boolean; payouts_enabled: boolean;
  details_submitted: boolean; requirements_due: string[]; updated_at: string };
export const STRIPE_STATE = `select account_id, charges_enabled, payouts_enabled, details_submitted, requirements_due, updated_at
  from studio_stripe where studio_id = $1`;
