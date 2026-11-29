/* Payment exceptions, duplicate protection and the provider's webhook entry
   point (SW-018, SW-003; migration 0074). */
import { beforeAll, afterAll, describe, expect, it } from 'vitest';
import { asUser, asService, closeDb, expectRejected, rebuild, USERS, FAMILY, STUDIO_ID } from './helpers';
import * as B from '../src/lib/repos/billing';
import { RECORD_EVENT_SQL, eventRecordParams } from '../src/lib/payments/stripe';

beforeAll(rebuild);
afterAll(closeDb);

type Q = (sql: string, p?: unknown[]) => Promise<any[]>;
const OTHER_OWNER = '00000002-0000-4000-8000-0000000000f1';

async function freshFamily(svc: Q, name = 'Exceptions') {
  const [{ id }] = await svc(`insert into family (studio_id, name) values ($1, $2) returning id`, [STUDIO_ID, name]);
  return id as string;
}
async function invoice(q: Q, family: string, unit: number) {
  const [{ id }] = await q(B.CREATE_INVOICE, [family,
    JSON.stringify([{ kind: 'tuition', description: 'Autumn tuition', quantity: 1, unit_minor: unit }]), null, null, 0, true]);
  return id as string;
}
const exceptions = (q: Q) => q(B.PAYMENT_EXCEPTIONS);
const balance = async (svc: Q, family: string) =>
  (await svc(`select balance_minor::int b from family where id = $1`, [family]))[0].b as number;
const invoiceRow = async (svc: Q, id: string) =>
  (await svc(`select status, total_minor::int total, paid_minor::int paid from invoice where id = $1`, [id]))[0];
/** A Stripe-shaped event, as the verified webhook would pass it on. */
const stripeEvent = (id: string, type: string, object: Record<string, unknown>) => ({ id, type, data: { object } });
const deliver = (svc: Q, e: ReturnType<typeof stripeEvent>) =>
  svc(RECORD_EVENT_SQL, eventRecordParams(e)).then(r => r[0].result);
const paid = (event: string, pi: string, invoiceId: string, amount: number) =>
  stripeEvent(event, 'checkout.session.completed', { payment_intent: pi, amount_total: amount, payment_status: 'paid',
    metadata: { invoice_id: invoiceId, studio_id: STUDIO_ID } });

describe('recording a payment twice', () => {
  it('with the same key records it once; the same key with other details is refused', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      const fam = await freshFamily(svc);
      const inv = await invoice(q, fam, 4000);
      const key = 'sheet-7d2a1f0e';
      const [a] = await q(B.RECORD_PAYMENT_ONCE, [fam, 1500, 'bank_transfer', inv, 'BACS 1', key]);
      const [b] = await q(B.RECORD_PAYMENT_ONCE, [fam, 1500, 'bank_transfer', inv, 'BACS 1', key]);
      expect(b.id).toBe(a.id);
      expect(await svc(`select 1 from payment where invoice_id = $1 and method = 'bank_transfer'`, [inv])).toHaveLength(1);
      expect((await invoiceRow(svc, inv)).paid).toBe(1500);
      expect(await balance(svc, fam)).toBe(2500);
      expect(await expectRejected(() => q(B.RECORD_PAYMENT_ONCE, [fam, 2500, 'bank_transfer', inv, null, key])))
        .toMatch(/already recorded with different details/);
      // A new form is a new key: a second instalment is recorded.
      await q(B.RECORD_PAYMENT_ONCE, [fam, 2500, 'bank_transfer', inv, null, 'sheet-99b0c3d4']);
      expect((await invoiceRow(svc, inv)).status).toBe('paid');
      expect(await balance(svc, fam)).toBe(0);
    });
  });

  it('on account, the second submission does not double the credit', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      const fam = await freshFamily(svc);
      await q(B.RECORD_PAYMENT_ONCE, [fam, 3000, 'cash', null, null, 'sheet-account-1']);
      await q(B.RECORD_PAYMENT_ONCE, [fam, 3000, 'cash', null, null, 'sheet-account-1']);
      expect(await balance(svc, fam)).toBe(-3000);
    });
  });

  it('a key is the school’s own: the same key at another school is another payment', async () => {
    await asService(async svc => {
      const [{ n }] = await svc(`select count(*)::int n from pg_indexes where indexname = 'payment_idempotency'
                                   and indexdef like '%(studio_id, idempotency_key)%'`);
      expect(n).toBe(1);
    });
  });
});

describe('provider events, by their event id', () => {
  it('a retried webhook is applied once; the same payment reported by two event types is one payment', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const fam = await freshFamily(svc);
      const inv = await invoice(q, fam, 5500);
      const first = await deliver(svc, paid('evt_a1', 'pi_a1', inv, 5500));
      expect(first).toMatchObject({ duplicate: false, outcome: 'applied' });
      const again = await deliver(svc, paid('evt_a1', 'pi_a1', inv, 5500));
      expect(again).toMatchObject({ duplicate: true, outcome: 'applied', payment_id: first.payment_id });
      await deliver(svc, stripeEvent('evt_a2', 'payment_intent.succeeded', { id: 'pi_a1', amount_received: 5500, metadata: { invoice_id: inv } }));
      expect(await svc(`select 1 from payment where provider_ref = 'pi_a1'`)).toHaveLength(1);
      expect(await svc(`select 1 from provider_event where event_id in ('evt_a1', 'evt_a2')`)).toHaveLength(2);
      expect((await invoiceRow(svc, inv)).status).toBe('paid');
      expect(await balance(svc, fam)).toBe(0);
    });
  });

  it('cannot be called by anyone signed in, however senior', async () => {
    await asUser(USERS.owner, async q => {
      expect(await expectRejected(() => q(RECORD_EVENT_SQL, eventRecordParams(paid('evt_x', 'pi_x', FAMILY.a, 1))))).toMatch(/permission denied/);
    });
  });

  it('ignores event types it does not act on, and keeps them', async () => {
    await asService(async svc => {
      const r = await deliver(svc, stripeEvent('evt_i1', 'customer.created', { id: 'cus_1' }));
      expect(r).toMatchObject({ outcome: 'ignored', payment_id: null });
    });
  });
});

describe('the payment exceptions queue', () => {
  it('a declined card is listed, with the invoice and what to do; it clears once the invoice is paid', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      const fam = await freshFamily(svc, 'Declined');
      const inv = await invoice(q, fam, 4200);
      await deliver(svc, stripeEvent('evt_f1', 'payment_intent.payment_failed', { id: 'pi_f1', amount: 4200,
        last_payment_error: { code: 'card_declined' }, metadata: { invoice_id: inv } }));
      const row = (await exceptions(q)).find((e: any) => e.invoice_id === inv);
      expect(row).toMatchObject({ kind: 'failed_card', family_name: 'Declined', amount_minor: '4200', action: 'open_invoice' });
      expect(row.detail).toMatch(/card declined/);
      expect((await invoiceRow(svc, inv)).status).toBe('issued');
      expect(await balance(svc, fam)).toBe(4200);
      await deliver(svc, paid('evt_f2', 'pi_f2', inv, 4200));
      expect((await exceptions(q)).find((e: any) => e.invoice_id === inv)).toBeUndefined();
      expect(await balance(svc, fam)).toBe(0);
    });
  });

  it('a bank transfer nobody can place is listed, and matching it pays the invoice; the rest becomes credit to sort out', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      const fam = await freshFamily(svc, 'Matched');
      const inv = await invoice(q, fam, 3000);
      const [{ id: u }] = await q(B.RECORD_UNMATCHED, [STUDIO_ID, 5000, 'bank_transfer', null, 'J SMITH DANCE', null, 'sheet-unm-1']);
      const [{ id: u2 }] = await q(B.RECORD_UNMATCHED, [STUDIO_ID, 5000, 'bank_transfer', null, 'J SMITH DANCE', null, 'sheet-unm-1']);
      expect(u2).toBe(u);
      const row = (await exceptions(q)).find((e: any) => e.unmatched_id === u);
      expect(row).toMatchObject({ kind: 'unmatched', family_id: null, amount_minor: '5000', action: 'match' });
      expect(row.detail).toMatch(/J SMITH DANCE/);

      await q(B.MATCH_UNMATCHED, [u, fam, inv]);
      expect((await invoiceRow(svc, inv)).status).toBe('paid');
      expect(await balance(svc, fam)).toBe(-2000);
      const now = await exceptions(q);
      expect(now.find((e: any) => e.unmatched_id === u)).toBeUndefined();
      const credit = now.find((e: any) => e.family_id === fam);
      expect(credit).toMatchObject({ kind: 'held_credit', amount_minor: '2000', action: 'credit' });
      expect(await expectRejected(() => q(B.MATCH_UNMATCHED, [u, fam, null]))).toMatch(/already been dealt with/);

      expect(await expectRejected(() => q(B.RESOLVE_EXCEPTION, [STUDIO_ID, credit.key, '  ']))).toMatch(/say what was done/);
      await q(B.RESOLVE_EXCEPTION, [STUDIO_ID, credit.key, 'Keeping it for the spring term']);
      expect((await exceptions(q)).find((e: any) => e.family_id === fam)).toBeUndefined();
      const [log] = await svc(`select summary from audit_log where entity = 'payment_exception' order by at desc limit 1`);
      expect(log.summary).toMatch(/Keeping it for the spring term/);
    });
  });

  it('unplaced money can be dismissed with a note (sent back to the payer)', async () => {
    await asUser(USERS.owner, async (q, svc) => {
      const [{ id: u }] = await q(B.RECORD_UNMATCHED, [STUDIO_ID, 1200, 'bank_transfer', null, 'UNKNOWN', null, null]);
      await q(B.RESOLVE_EXCEPTION, [STUDIO_ID, `unmatched:${u}`, 'Not ours: returned to the sender']);
      const [r] = await svc(`select status, resolved_note from unmatched_payment where id = $1`, [u]);
      expect(r).toEqual({ status: 'dismissed', resolved_note: 'Not ours: returned to the sender' });
      expect(await expectRejected(() => q(B.RESOLVE_EXCEPTION, [STUDIO_ID, `unmatched:${u}`, 'again']))).toMatch(/not open/);
    });
  });

  it('a card payment naming an invoice we do not know is unmatched money; matched, it becomes the family’s card payment', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      const fam = await freshFamily(svc, 'Card unknown');
      const inv = await invoice(q, fam, 2500);
      const r = await deliver(svc, stripeEvent('evt_u1', 'checkout.session.completed', { payment_intent: 'pi_u1', amount_total: 2500,
        payment_status: 'paid', customer_details: { name: 'A Parent' },
        metadata: { invoice_id: '00000000-0000-4000-8000-00000000dead', studio_id: STUDIO_ID } }));
      expect(r.outcome).toBe('unmatched');
      const row = (await exceptions(q)).find((e: any) => e.unmatched_id === r.unmatched_id);
      expect(row).toMatchObject({ kind: 'unmatched', source: 'card', headline: 'Card payment matched no invoice' });
      // The provider retrying the event does not add a second row.
      await deliver(svc, stripeEvent('evt_u1', 'checkout.session.completed', {}));
      expect(await svc(`select 1 from unmatched_payment where provider_ref = 'pi_u1'`)).toHaveLength(1);
      await q(B.MATCH_UNMATCHED, [r.unmatched_id, fam, inv]);
      const [p] = await svc(`select method, provider_ref, invoice_id from payment where provider_ref = 'pi_u1'`);
      expect(p).toEqual({ method: 'card', provider_ref: 'pi_u1', invoice_id: inv });
      expect((await invoiceRow(svc, inv)).status).toBe('paid');
    });
  });

  it('a dispute is listed; lost, the money goes back, the invoice is owed again and the chargeback is listed', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      const fam = await freshFamily(svc, 'Disputed');
      const inv = await invoice(q, fam, 6000);
      await deliver(svc, paid('evt_d0', 'pi_d1', inv, 6000));
      await deliver(svc, stripeEvent('evt_d1', 'charge.dispute.created', { payment_intent: 'pi_d1', amount: 6000, reason: 'product_not_received' }));
      let row = (await exceptions(q)).find((e: any) => e.family_id === fam);
      expect(row).toMatchObject({ kind: 'disputed', amount_minor: '6000', action: 'respond' });
      expect(row.detail).toMatch(/product not received/);
      expect(await balance(svc, fam)).toBe(0);

      await deliver(svc, stripeEvent('evt_d2', 'charge.dispute.closed', { payment_intent: 'pi_d1', amount: 6000, status: 'lost' }));
      await deliver(svc, stripeEvent('evt_d2', 'charge.dispute.closed', { payment_intent: 'pi_d1', amount: 6000, status: 'lost' }));
      row = (await exceptions(q)).find((e: any) => e.family_id === fam && e.kind !== 'failed_card');
      expect(row).toMatchObject({ kind: 'charged_back', amount_minor: '6000', action: 'open_invoice' });
      expect((await invoiceRow(svc, inv)).paid).toBe(0);
      expect(await balance(svc, fam)).toBe(6000);
      // A later refund report (cumulative, without the chargeback) cannot erase it.
      await deliver(svc, stripeEvent('evt_d3', 'charge.refunded', { payment_intent: 'pi_d1', amount: 6000, amount_refunded: 0 }));
      expect((await invoiceRow(svc, inv)).paid).toBe(0);
    });
  });

  it('a won dispute changes nothing and leaves the queue', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      const fam = await freshFamily(svc, 'Won');
      const inv = await invoice(q, fam, 3000);
      await deliver(svc, paid('evt_w0', 'pi_w1', inv, 3000));
      await deliver(svc, stripeEvent('evt_w1', 'charge.dispute.created', { payment_intent: 'pi_w1', amount: 3000, reason: 'fraudulent' }));
      await deliver(svc, stripeEvent('evt_w2', 'charge.dispute.closed', { payment_intent: 'pi_w1', amount: 3000, status: 'won' }));
      expect((await exceptions(q)).find((e: any) => e.family_id === fam)).toBeUndefined();
      expect((await invoiceRow(svc, inv)).status).toBe('paid');
    });
  });

  it('a refund the provider could not make is listed; the money is the family’s credit until refunded another way', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      const fam = await freshFamily(svc, 'Refund failed');
      const inv = await invoice(q, fam, 8000);
      await deliver(svc, paid('evt_r0', 'pi_r1', inv, 8000));
      await deliver(svc, stripeEvent('evt_r1', 'charge.refunded', { payment_intent: 'pi_r1', amount: 8000, amount_refunded: 2000,
        refunds: { data: [{ id: 're_1' }] } }));
      expect((await invoiceRow(svc, inv)).status).toBe('paid');
      expect(await balance(svc, fam)).toBe(0);
      await deliver(svc, stripeEvent('evt_r2', 'charge.refund.updated', { id: 're_1', payment_intent: 'pi_r1', amount: 2000,
        status: 'failed', failure_reason: 'expired_or_canceled_card' }));
      await deliver(svc, stripeEvent('evt_r2', 'charge.refund.updated', { id: 're_1', payment_intent: 'pi_r1', amount: 2000, status: 'failed' }));
      const rows = (await exceptions(q)).filter((e: any) => e.family_id === fam);
      expect(rows.map((e: any) => e.kind).sort()).toEqual(['held_credit', 'refund_failed']);
      const failed = rows.find((e: any) => e.kind === 'refund_failed');
      expect(failed).toMatchObject({ amount_minor: '2000', action: 'refund' });
      expect(failed.detail).toMatch(/expired or canceled card/);
      expect(await balance(svc, fam)).toBe(-2000);
      const [p] = await svc(`select refunded_minor::int r from payment where provider_ref = 'pi_r1'`);
      expect(p.r).toBe(0);
      // The family's statement agrees: no refund went out, so they are in credit.
      const st = await q(B.FAMILY_STATEMENT, [fam]);
      expect(st.some((l: any) => l.kind === 'refund')).toBe(false);
      expect(Number(st[st.length - 1].balance_minor)).toBe(-2000);
    });
  });
});

describe('who sees the queue', () => {
  it('teachers, families and students get nothing, and cannot resolve or record', async () => {
    let key = '';
    await asUser(USERS.admin, async (q, svc) => {
      const [{ id }] = await q(B.RECORD_UNMATCHED, [STUDIO_ID, 999, 'cash', null, 'Till', null, null]);
      key = `unmatched:${id}`;
      for (const who of [USERS.teacherTap, USERS.guardianA, '00000002-0000-4000-8000-000000000040']) {
        await svc(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: who, role: 'authenticated' })]);
        expect(await q(`select * from app.payment_exceptions($1)`, [STUDIO_ID])).toHaveLength(0);
        expect(await expectRejected(() => q(B.RESOLVE_EXCEPTION, [STUDIO_ID, key, 'mine now']))).toMatch(/FORBIDDEN/);
        expect(await expectRejected(() => q(B.RECORD_UNMATCHED, [STUDIO_ID, 100, 'cash', null, null, null, null]))).toMatch(/FORBIDDEN/);
        expect(await expectRejected(() => q(B.MATCH_UNMATCHED, [id, FAMILY.a, null]))).toMatch(/FORBIDDEN/);
      }
    });
  });

  it('no client role can read the tables behind it', async () => {
    for (const who of [USERS.owner, USERS.guardianA]) {
      await asUser(who, async q => {
        for (const t of ['unmatched_payment', 'provider_event', 'payment_exception_resolution']) {
          expect(await expectRejected(() => q(`select * from ${t}`))).toMatch(/permission denied/);
        }
      });
    }
  });

  it('another school’s owner sees none of ours', async () => {
    await asUser(USERS.admin, async q => { await q(B.RECORD_UNMATCHED, [STUDIO_ID, 4321, 'cash', null, 'Ours', null, null]); });
    await asUser(OTHER_OWNER, async (q, svc) => {
      const [other] = await svc(`select studio_id from membership where role = 'owner' and studio_id <> $1 limit 1`, [STUDIO_ID]);
      const [{ user_id }] = await svc(`select user_id from membership where role = 'owner' and studio_id = $1 limit 1`, [other.studio_id]);
      await svc(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: user_id, role: 'authenticated' })]);
      expect(await q(`select * from app.payment_exceptions($1)`, [STUDIO_ID])).toHaveLength(0);
      expect((await q(`select * from app.payment_exceptions($1)`, [other.studio_id])).some((e: any) => e.detail?.includes('Ours'))).toBe(false);
    });
  });
});
