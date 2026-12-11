/**
 * 0095: the office can see whether a family has looked at an invoice in
 * Swayvo, and whether the email about it arrived. Only the parent's own
 * issued invoices can be marked; only the office can read who looked.
 */
import { beforeAll, afterAll, describe, expect, it } from 'vitest';
import { asUser, closeDb, rebuild, USERS, FAMILY, type Q } from './helpers';
import * as B from '../src/lib/repos/billing';

beforeAll(async () => { await rebuild(); }, 60_000);
afterAll(async () => { await closeDb(); });

const as = (q: Q, user: string) => q(`select set_config('request.jwt.claims', $1, true)`,
  [JSON.stringify({ sub: user, role: 'authenticated' })]);
const items = JSON.stringify([{ kind: 'workshop', description: 'Winter workshop', unit_minor: 2500 }]);
const flush = (q: Q) => q('set constraints all immediate');

describe('has the family seen the invoice?', () => {
  it('a parent looking at it shows on the invoice for the office, with when', async () => {
    await asUser(USERS.admin, async q => {
      const [{ id }] = await q(`select app.create_invoice($1, $2::jsonb) as id`, [FAMILY.a, items]);
      await flush(q);
      const before = await q(B.INVOICE_SEEN, [id]);
      expect(before.length).toBeGreaterThan(0);
      expect(before.every((r: any) => r.first_seen_at === null)).toBe(true);
      expect((await q(B.INVOICES)).find((i: any) => i.id === id).seen).toBe(false);

      await as(q, USERS.guardianA);
      expect((await q(B.MARK_INVOICES_SEEN, [[id]]))[0].n).toBe(1);
      await q(B.MARK_INVOICES_SEEN, [[id]]);   // reloading the page is the same look
      await as(q, USERS.admin);

      const after = await q(B.INVOICE_SEEN, [id]);
      const hannah = after.find((r: any) => r.name === 'Hannah Wright');
      expect(hannah).toMatchObject({ on_swayvo: true, times: 1 });
      expect(hannah.first_seen_at).not.toBeNull();
      expect((await q(B.INVOICES)).find((i: any) => i.id === id).seen).toBe(true);
    });
  });

  it('the email about it is linked, so its delivery shows too', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      const [{ id }] = await q(`select app.create_invoice($1, $2::jsonb) as id`, [FAMILY.a, items]);
      await flush(q);
      const tagged = await svc(`select n.id from notification n where n.invoice_id = $1`, [id]);
      expect(tagged.length).toBeGreaterThan(0);
      const mail = await svc(`select o.id from outbound_message o where o.notification_id = any($1::uuid[]) and o.channel = 'email'`,
        [tagged.map((t: any) => t.id)]);
      expect(mail.length).toBeGreaterThan(0);
      await svc(`update outbound_message set status = 'delivered', delivered_at = now() where id = $1`, [mail[0].id]);
      const rows = await q(B.INVOICE_SEEN, [id]);
      expect(rows.some((r: any) => r.email_status === 'delivered')).toBe(true);
    });
  });

  it('a parent cannot mark another family’s invoice, or a draft', async () => {
    await asUser(USERS.admin, async q => {
      const [{ id: other }] = await q(`select app.create_invoice($1, $2::jsonb) as id`, [FAMILY.b, items]);
      const [{ id: draft }] = await q(`select app.create_invoice($1, $2::jsonb, null, null, 0, false) as id`, [FAMILY.a, items]);
      await as(q, USERS.guardianA);
      expect((await q(B.MARK_INVOICES_SEEN, [[other, draft]]))[0].n).toBe(0);
      await as(q, USERS.admin);
      expect(await q(`select * from invoice_view where invoice_id = any($1::uuid[])`, [[other, draft]])).toHaveLength(0);
    });
  });

  it('only the office can see who looked', async () => {
    await asUser(USERS.admin, async q => {
      const [{ id }] = await q(`select app.create_invoice($1, $2::jsonb) as id`, [FAMILY.a, items]);
      await as(q, USERS.guardianA);
      await q(B.MARK_INVOICES_SEEN, [[id]]);
      expect(await q(`select * from invoice_view`)).toHaveLength(0);
      expect(await q(B.INVOICE_SEEN, [id])).toHaveLength(0);
      await as(q, USERS.teacherTap);
      expect(await q(B.INVOICE_SEEN, [id])).toHaveLength(0);
      await expect(q(`insert into invoice_view (invoice_id, user_id, studio_id) select $1, $2, studio_id from invoice where id = $1`,
        [id, USERS.guardianA])).rejects.toThrow();
    });
  });
});
