/* Payment reconciliation (SW-003, SW-018 acceptance, migration 0074).
   Every scenario checks the same three things at the end: the invoice's
   derived figures, the family's balance, and the aged-debt report — the three
   numbers an office reconciles against the bank. */
import { beforeAll, afterAll, describe, expect, it } from 'vitest';
import { asUser, closeDb, expectRejected, rebuild, USERS, FAMILY, STUDIO_ID, CLASS } from './helpers';
import * as B from '../src/lib/repos/billing';

beforeAll(rebuild);
afterAll(closeDb);

type Q = (sql: string, p?: unknown[]) => Promise<any[]>;

/** A fresh family with no history, so every figure starts at zero. */
async function freshFamily(svc: Q, name = 'Reconcile') {
  const [{ id }] = await svc(`insert into family (studio_id, name) values ($1, $2) returning id`, [STUDIO_ID, name]);
  return id as string;
}
async function invoice(q: Q, family: string, unit: number, opts: { discount?: number; due?: string | null } = {}) {
  const [{ id }] = await q(B.CREATE_INVOICE, [family,
    JSON.stringify([{ kind: 'tuition', description: 'Autumn tuition', quantity: 1, unit_minor: unit }]),
    opts.due ?? null, null, opts.discount ?? 0, true]);
  return id as string;
}
const inv = async (svc: Q, id: string) =>
  (await svc(`select status, total_minor::int total, paid_minor::int paid from invoice where id = $1`, [id]))[0];
const balance = async (svc: Q, family: string) =>
  (await svc(`select balance_minor::int b from family where id = $1`, [family]))[0].b as number;
const aged = async (q: Q, family: string) =>
  (await q(`select * from app.aged_debt($1)`, [STUDIO_ID])).find((r: any) => r.family_id === family);
const bucketsAddUp = (a: any) =>
  Number(a.current_minor) + Number(a.d31_60) + Number(a.d61_90) + Number(a.d90_plus) === Number(a.total);

describe('aged debt', () => {
  it('an open invoice with no due date (imported history) still lands in a bucket, so the buckets add up to the total', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const fam = await freshFamily(svc);
      const id = await invoice(q, fam, 5000);
      await svc(`update invoice set due_on = null where id = $1`, [id]);
      const a = await aged(q, fam);
      expect(Number(a.total)).toBe(5000);
      expect(bucketsAddUp(a)).toBe(true);
    });
  });
});

describe('credit when the school cancels a class', () => {
  it('is worth the child’s own price for the place, not the class’s list price', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      await svc(`update studio set credit_cancelled_classes = true where id = $1`, [STUDIO_ID]);
      const [c] = await svc(`select price_minor, pricing from class where id = $1`, [CLASS.juniorTap]);
      const [e] = await svc(`select e.id, e.student_id from enrolment e where e.class_id = $1 and e.status = 'active' and e.deleted_at is null limit 1`, [CLASS.juniorTap]);
      const half = Math.round(c.price_minor / 2);
      await svc(`update enrolment set price_minor = $2 where id = $1`, [e.id, half]);
      const [s] = await svc(`select id from class_session where class_id = $1 and starts_at > now() and status = 'scheduled' order by starts_at limit 1`, [CLASS.juniorTap]);
      const [{ n }] = await svc(`select count(*)::int n from class_session where class_id = $1 and deleted_at is null`, [CLASS.juniorTap]);
      await q(`select app.cancel_session($1, 'Hall flooded', null, false)`, [s.id]);
      const [mine] = await svc(`select amount_minor from session_credit where session_id = $1 and student_id = $2`, [s.id, e.student_id]);
      expect(c.pricing).toBe('term');
      expect(mine.amount_minor).toBe(Math.round(half / n));
    });
  });
});

describe('a card payment that arrives after the family already paid by transfer', () => {
  it('is not lost: the extra is held as credit on the family’s account', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const fam = await freshFamily(svc);
      const id = await invoice(q, fam, 6000);
      await q(`select app.record_payment($1, 6000, 'bank_transfer', $2)`, [fam, id]);
      await svc(`select app.apply_provider_event('stripe', 'pi_late_1', $1, 6000, 'succeeded')`, [id]);
      expect((await inv(svc, id)).paid).toBe(12000);
      expect(await balance(svc, fam)).toBe(-6000);
    });
  });
});


/** Nothing in the ledger disagrees with itself (0075). */
const clean = async (q: Q) =>
  expect((await q(`select * from app.integrity_check($1)`, [STUDIO_ID])).filter((p: any) => p.severity === 'error')).toEqual([]);
const event = (svc: Q, id: string, type: string, object: Record<string, unknown>) =>
  svc(`select app.record_provider_event('stripe', $1, $2, $3::jsonb) r`, [id, type, JSON.stringify({ id, type, data: { object } })]);

describe('successful and failed payments', () => {
  it('a declined card leaves the invoice owed and in aged debt; the retry that succeeds settles both', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const fam = await freshFamily(svc);
      const id = await invoice(q, fam, 4500);
      await event(svc, 'evt_s1', 'payment_intent.payment_failed', { id: 'pi_s1', amount: 4500, last_payment_error: { code: 'insufficient_funds' }, metadata: { invoice_id: id } });
      expect(await inv(svc, id)).toEqual({ status: 'issued', total: 4500, paid: 0 });
      expect(await balance(svc, fam)).toBe(4500);
      expect(Number((await aged(q, fam)).total)).toBe(4500);
      await event(svc, 'evt_s2', 'checkout.session.completed', { payment_intent: 'pi_s2', amount_total: 4500, payment_status: 'paid', metadata: { invoice_id: id } });
      expect(await inv(svc, id)).toEqual({ status: 'paid', total: 4500, paid: 4500 });
      expect(await balance(svc, fam)).toBe(0);
      expect(await aged(q, fam)).toBeUndefined();
      await clean(q);
    });
  });

  it('a part payment by transfer leaves the rest owed, in the right aged bucket', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const fam = await freshFamily(svc);
      const id = await invoice(q, fam, 9000);
      await svc(`update invoice set due_on = current_date - 45 where id = $1`, [id]);
      await q(`select app.record_payment($1, 4000, 'bank_transfer', $2)`, [fam, id]);
      expect(await inv(svc, id)).toEqual({ status: 'part_paid', total: 9000, paid: 4000 });
      const a = await aged(q, fam);
      expect(Number(a.d31_60)).toBe(5000);
      expect(bucketsAddUp(a)).toBe(true);
      expect(await balance(svc, fam)).toBe(5000);
      await clean(q);
    });
  });
});

describe('duplicate submissions', () => {
  it('the same transfer submitted twice, and the same card event delivered twice, count once', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const fam = await freshFamily(svc);
      const a = await invoice(q, fam, 3000);
      const b = await invoice(q, fam, 3000);
      for (let n = 0; n < 2; n++) await q(B.RECORD_PAYMENT_ONCE, [fam, 3000, 'bank_transfer', a, null, 'form-dup-0001']);
      const pi = { payment_intent: 'pi_dup', amount_total: 3000, payment_status: 'paid', metadata: { invoice_id: b } };
      for (let n = 0; n < 2; n++) await event(svc, 'evt_dup', 'checkout.session.completed', pi);
      await event(svc, 'evt_dup_other_id', 'checkout.session.completed', pi);   // same payment, another event
      expect((await inv(svc, a)).paid).toBe(3000);
      expect((await inv(svc, b)).paid).toBe(3000);
      expect(await balance(svc, fam)).toBe(0);
      expect(await aged(q, fam)).toBeUndefined();
      await clean(q);
    });
  });
});

describe('partial refunds after a family discount', () => {
  it('handing back part of a discounted invoice paid by transfer is a credit note: settled, nothing owed', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const fam = await freshFamily(svc);
      const id = await invoice(q, fam, 10000, { discount: 1000 });   // 10% family discount
      expect((await inv(svc, id)).total).toBe(9000);
      const [{ id: pay }] = await q(`select app.record_payment($1, 9000, 'bank_transfer', $2) as id`, [fam, id]);
      await q(B.REFUND_PAYMENT, [pay, 3000, 'Two classes cancelled', 'credit_note']);
      expect(await inv(svc, id)).toEqual({ status: 'paid', total: 9000, paid: 9000 });
      const [cn] = await svc(`select amount_minor::int a, refunded_minor::int r from credit_note where invoice_id = $1`, [id]);
      expect(cn).toEqual({ a: 3000, r: 3000 });
      expect(await balance(svc, fam)).toBe(0);
      expect(await aged(q, fam)).toBeUndefined();
      // At most what the family was charged after the discount can come back.
      expect(await expectRejected(() => q(B.REFUND_PAYMENT, [pay, 6001, 'Too much', 'credit_note']))).toMatch(/INVALID/);
      const st = await q(B.FAMILY_STATEMENT, [fam]);
      expect(Number(st[st.length - 1].balance_minor)).toBe(0);
      await clean(q);
    });
  });

  it('the same refund made at the card provider is a credit note too', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const fam = await freshFamily(svc);
      const id = await invoice(q, fam, 10000, { discount: 1000 });
      await event(svc, 'evt_pr1', 'checkout.session.completed', { payment_intent: 'pi_pr', amount_total: 9000, payment_status: 'paid', metadata: { invoice_id: id } });
      await event(svc, 'evt_pr2', 'charge.refunded', { payment_intent: 'pi_pr', amount: 9000, amount_refunded: 3000, refunds: { data: [{ id: 're_pr' }] } });
      await event(svc, 'evt_pr2', 'charge.refunded', { payment_intent: 'pi_pr', amount: 9000, amount_refunded: 3000 });
      expect(await inv(svc, id)).toEqual({ status: 'paid', total: 9000, paid: 9000 });
      expect(await svc(`select r.amount_minor::int a from refund r join payment p on p.id = r.payment_id where p.provider_ref = 'pi_pr'`)).toEqual([{ a: 3000 }]);
      expect(await balance(svc, fam)).toBe(0);
      await clean(q);
    });
  });
});

describe('credit from a cancelled class', () => {
  it('comes off what the family owes, and aged debt agrees with the balance', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      await svc(`update studio set credit_cancelled_classes = true where id = $1`, [STUDIO_ID]);
      const [e] = await svc(`select s.family_id from enrolment e join student s on s.id = e.student_id
          where e.class_id = $1 and e.status = 'active' and e.deleted_at is null limit 1`, [CLASS.juniorTap]);
      const fam = e.family_id as string;
      const id = await invoice(q, fam, 20000);
      const before = await balance(svc, fam);
      const [s] = await svc(`select id from class_session where class_id = $1 and starts_at > now() and status = 'scheduled' order by starts_at limit 1`, [CLASS.juniorTap]);
      await q(`select app.cancel_session($1, 'Teacher unwell', null, false)`, [s.id]);
      const [{ credit }] = await svc(`select coalesce(sum(sc.amount_minor), 0)::int credit from session_credit sc join student st on st.id = sc.student_id
          where sc.session_id = $1 and st.family_id = $2`, [s.id, fam]);
      expect(credit).toBeGreaterThan(0);
      expect(await balance(svc, fam)).toBe(before - credit);
      expect((await inv(svc, id)).paid).toBeGreaterThanOrEqual(0);
      const a = await aged(q, fam);
      expect(Number(a.total)).toBe(await balance(svc, fam));
      expect(bucketsAddUp(a)).toBe(true);
      await clean(q);
    });
  });
});

describe('voided invoices', () => {
  it('leave the balance and aged debt; one with money against it cannot be voided', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const fam = await freshFamily(svc);
      const a = await invoice(q, fam, 2500);
      const b = await invoice(q, fam, 4000);
      await q(B.VOID_INVOICE, [a, 'Raised twice']);
      expect(await balance(svc, fam)).toBe(4000);
      expect(Number((await aged(q, fam)).total)).toBe(4000);
      await q(`select app.record_payment($1, 1000, 'cash', $2)`, [fam, b]);
      expect(await expectRejected(() => q(B.VOID_INVOICE, [b, 'Mistake']))).toMatch(/refund them first/);
      await clean(q);
    });
  });

  it('a card payment that lands on an invoice already voided is the family’s credit, not lost', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const fam = await freshFamily(svc);
      const a = await invoice(q, fam, 2500);
      await q(B.VOID_INVOICE, [a, 'Raised in error']);
      await event(svc, 'evt_v1', 'checkout.session.completed', { payment_intent: 'pi_v1', amount_total: 2500, payment_status: 'paid', metadata: { invoice_id: a } });
      expect(await balance(svc, fam)).toBe(-2500);
      const row = (await q(B.PAYMENT_EXCEPTIONS)).find((e: any) => e.family_id === fam);
      expect(row).toMatchObject({ kind: 'held_credit', amount_minor: '2500' });
      // The next invoice takes it.
      const b = await invoice(q, fam, 4000);
      expect((await inv(svc, b)).paid).toBe(2500);
      expect(await balance(svc, fam)).toBe(1500);
      await clean(q);
    });
  });
});
