import { beforeAll, afterAll, describe, expect, it } from 'vitest';
import { asUser, closeDb, expectRejected, rebuild, USERS, STUDIO_ID, FAMILY, CLASS, type Q } from './helpers';
import { deliverBatch, recordReceipt, type Provider } from '../src/lib/delivery/providers';
import * as I from '../src/lib/repos/inbox';

/* SW-004 / SW-017: priority, preferences, sensitive content, delivery status. */

beforeAll(async () => { await rebuild(); }, 60_000);
afterAll(async () => { await closeDb(); });

const become = (svc: Q, user: string) =>
  svc(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: user, role: 'authenticated' })]);

/** A Junior Tap session moved to a few hours from now, so it is "today". */
async function sessionSoon(svc: Q, hours = 3) {
  const [s] = await svc(`select id from class_session where class_id = $1 and status <> 'cancelled' and starts_at > now()
                          and register_closed_at is null and deleted_at is null order by starts_at limit 1`, [CLASS.juniorTap]);
  await svc(`update class_session set starts_at = now() + make_interval(hours => $2), ends_at = now() + make_interval(hours => $2 + 1)
              where id = $1`, [s.id, hours]);
  return s.id as string;
}

/** Someone with a login whose family has nobody in Junior Tap. */
async function outsider(svc: Q) {
  const [g] = await svc(`select g.user_id from guardian g where g.user_id is not null and g.deleted_at is null and g.studio_id = $1
      and not exists (select 1 from enrolment e join student s on s.id = e.student_id
                       where s.family_id = g.family_id and e.class_id = $2 and e.status = 'active' and e.deleted_at is null)
      limit 1`, [STUDIO_ID, CLASS.juniorTap]);
  return g.user_id as string;
}

describe('urgent class changes (SW-017)', () => {
  it('a class cancelled today reaches the right families at once, through quiet hours, digest and by text', async () => {
    await asUser(USERS.guardianA, async (q, svc) => {
      await q(`select app.set_quiet_hours('00:00', '23:59')`);
      await q(`select app.set_email_digest(true)`);
      await q(`select app.set_sms_urgent(true)`);
      const id = await sessionSoon(svc);
      const other = await outsider(svc);
      await become(svc, USERS.admin);
      await q(`select app.cancel_session($1, 'Hall flooded')`, [id]);

      const [n] = await svc(`select priority, href, communication_id from notification where user_id = $1 and title like 'Cancelled:%'`, [USERS.guardianA]);
      expect(n).toMatchObject({ priority: 'urgent', href: '/family/schedule' });
      const [c] = await svc(`select session_id, priority from communication where id = $1`, [n.communication_id]);
      expect(c).toEqual({ session_id: id, priority: 'urgent' });

      const out = await svc(`select channel, not_before <= now() as now, body, communication_id from outbound_message where user_id = $1 order by channel`, [USERS.guardianA]);
      expect(out.map((o: any) => o.channel).sort()).toEqual(['email', 'sms']);
      expect(out.every((o: any) => o.now && o.communication_id === n.communication_id)).toBe(true);
      expect(out.find((o: any) => o.channel === 'sms').body).toMatch(/Cancelled: .*https:\/\/swayvo\.app\/family\/schedule/);

      // Nobody outside the class hears, and the office member who did it is not told about her own action.
      expect(await svc(`select 1 from notification where user_id = $1 and communication_id = $2`, [other, n.communication_id])).toHaveLength(0);
      expect(await svc(`select 1 from notification where user_id = $1 and communication_id = $2`, [USERS.admin, n.communication_id])).toHaveLength(0);
      // The teacher's link opens that session's register.
      const [t] = await svc(`select n.href from notification n where n.communication_id = $1 and n.user_id = $2`, [n.communication_id, USERS.teacherTap]);
      expect(t.href).toBe(`/teach/register/?session=${id}`);
    });
  });

  it('a cancellation next week is normal: it still arrives, but waits for quiet hours and the digest', async () => {
    await asUser(USERS.guardianA, async (q, svc) => {
      await q(`select app.set_quiet_hours('00:00', '23:59')`);
      await q(`select app.set_sms_urgent(true)`);
      const id = await sessionSoon(svc, 24 * 6);
      await become(svc, USERS.admin);
      await q(`select app.cancel_session($1, 'Half term')`, [id]);
      const [n] = await svc(`select priority from notification where user_id = $1 and title like 'Cancelled:%'`, [USERS.guardianA]);
      expect(n.priority).toBe('normal');
      const out = await svc(`select channel, not_before > now() as waits from outbound_message where user_id = $1`, [USERS.guardianA]);
      expect(out).toEqual([{ channel: 'email', waits: true }]);   // no text for a normal notice
    });
  });

  it('class changes cannot be switched off, so they arrive whatever the settings', async () => {
    await asUser(USERS.guardianA, async (q) => {
      expect(await expectRejected(() => q(`select app.set_notification_preference('schedule', false, false)`))).toMatch(/cannot be switched off/);
    });
  });
});

describe('the office chooses priority (SW-017)', () => {
  it('urgent goes at once past the digest; low goes only into the summary', async () => {
    await asUser(USERS.guardianA, async (q, svc) => {
      await q(`select app.set_email_digest(false)`);
      await q(`select app.set_quiet_hours('00:00', '23:59')`);
      await become(svc, USERS.admin);
      await q(I.COMPOSE_DIRECT, [FAMILY.a, 'Studio closed today', 'The heating has failed. No classes today.', null, 'urgent', false]);
      await q(I.COMPOSE_DIRECT, [FAMILY.a, 'New water bottles', 'They are in the shop.', null, 'low', false]);
      const notes = await svc(`select title, priority from notification where user_id = $1 and kind = 'message' order by created_at`, [USERS.guardianA]);
      expect(notes.map((n: any) => n.priority)).toEqual(['urgent', 'low']);
      const out = await svc(`select subject, not_before <= now() as now from outbound_message where user_id = $1 and channel = 'email'`, [USERS.guardianA]);
      expect(out).toEqual([{ subject: 'Urgent: Studio closed today', now: true }]);

      // The low one appears in the day's summary, even without "one email a day".
      await svc(`update user_account set last_digest_at = now() - interval '2 days' where id = $1`, [USERS.guardianA]);
      await svc(`update studio set timezone = (select name from pg_timezone_names
                  where extract(hour from now() at time zone name) between 18 and 22 limit 1) where id = $1`, [STUDIO_ID]);
      await svc(`select app.send_digests()`);
      const [mail] = await svc(`select body from outbound_message where user_id = $1 and subject like '%update%today' order by created_at desc limit 1`, [USERS.guardianA]);
      expect(mail.body).toMatch(/New water bottles/);
      expect(mail.body).not.toMatch(/Studio closed today/);   // already sent at once
    });
  });

  it('a family cannot mark its own message urgent or private', async () => {
    await asUser(USERS.guardianA, async (q, svc) => {
      const [m] = await q(`insert into communication (studio_id, kind, family_id, body, priority, sensitive)
                           values ($1, 'direct', $2, 'Hello', 'urgent', true) returning id`, [STUDIO_ID, FAMILY.a]);
      expect((await svc(`select priority, sensitive from communication where id = $1`, [m.id]))[0]).toEqual({ priority: 'normal', sensitive: false });
    });
  });

  it('preferences are respected: no email when switched off, but an urgent one still shows in the app', async () => {
    await asUser(USERS.guardianA, async (q, svc) => {
      await q(`select app.set_notification_preference('messages', false, false)`);
      await become(svc, USERS.admin);
      await q(I.COMPOSE_DIRECT, [FAMILY.a, 'Routine', 'Nothing much.', null, 'normal', false]);
      await q(I.COMPOSE_DIRECT, [FAMILY.a, 'Emergency', 'Please collect now.', null, 'urgent', false]);
      expect((await svc(`select title from notification where user_id = $1 and kind = 'message'`, [USERS.guardianA])).map((n: any) => n.title)).toEqual(['Emergency']);
      expect(await svc(`select 1 from outbound_message where user_id = $1 and channel = 'email'`, [USERS.guardianA])).toHaveLength(0);
    });
  });

  it('a class notice sent now reaches the families of that class only', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      const other = await outsider(svc);
      const [m] = await q(I.COMPOSE_CLASS, [CLASS.juniorTap, 'Show rehearsal', 'Bring tap shoes.', null, 'normal', false]);
      const got = await svc(`select user_id, href from notification where communication_id = $1`, [m.id]);
      expect(got.map((g: any) => g.user_id)).toContain(USERS.guardianA);
      expect(got.map((g: any) => g.user_id)).not.toContain(other);
      expect(got.every((g: any) => g.href === '/family/messages')).toBe(true);
    });
  });
});

describe('sensitive content stays in the app (SW-004)', () => {
  it('medical detail never goes by email, text or phone alert', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      await q(`select app.save_push_subscription('https://push.example/admin', 'p', 'a')`);
      await svc(`update user_account set sms_urgent = true, phone = '07700900005' where id = $1`, [USERS.admin]);
      await svc(`insert into notification (studio_id, user_id, kind, title, body, href, priority)
                 values ($1, $2, 'medical_updated', 'Medical details updated: Amir Khan', 'New: severe peanut allergy, carries an EpiPen', '/people?id=x', 'urgent')`,
                [STUDIO_ID, USERS.admin]);
      const out = await svc(`select channel, subject, body from outbound_message where user_id = $1 order by channel::text`, [USERS.admin]);
      expect(out.map((o: any) => o.channel)).toEqual(['email', 'push', 'sms']);
      for (const o of out) {
        expect(`${o.subject ?? ''} ${o.body}`).not.toMatch(/peanut|EpiPen|Amir/);
        expect(o.body).toMatch(/You have a new message from Northstar/);
      }
      expect(out[0].body).toMatch(/https:\/\/swayvo\.app\/people\?id=x/);
      expect(JSON.parse(out[1].body).href).toBe('/people?id=x');
      // In the app the detail is there, for the person allowed to see it.
      expect((await q(`select body from notification where kind = 'medical_updated' and title like '%Amir%'`))[0].body).toMatch(/peanut/);
    });
  });

  it('money amounts and a message the office marks private are kept out too; the digest lists them without detail', async () => {
    await asUser(USERS.guardianA, async (q, svc) => {
      await become(svc, USERS.admin);
      await q(I.COMPOSE_DIRECT, [FAMILY.a, 'About Lily', 'We have a concern about her wellbeing.', null, 'normal', true]);
      await svc(`insert into notification (studio_id, user_id, kind, title, body, href) values ($1, $2, 'payment_received', 'Payment received: £120.00', 'Thank you', '/family/payments')`,
                [STUDIO_ID, USERS.guardianA]);
      const mails = await svc(`select subject, body from outbound_message where user_id = $1 and channel = 'email'`, [USERS.guardianA]);
      expect(mails).toHaveLength(1);    // the payment is low priority: summary only
      expect(mails[0].subject).toBe('New from Northstar Dance Academy');
      expect(mails[0].body).not.toMatch(/wellbeing|Lily/);
      await svc(`update user_account set last_digest_at = now() - interval '2 days' where id = $1`, [USERS.guardianA]);
      await svc(`update studio set timezone = (select name from pg_timezone_names
                  where extract(hour from now() at time zone name) between 18 and 22 limit 1) where id = $1`, [STUDIO_ID]);
      await svc(`select app.send_digests()`);
      const [d] = await svc(`select body from outbound_message where user_id = $1 and subject like '%today' order by created_at desc limit 1`, [USERS.guardianA]);
      expect(d.body).toMatch(/A private update/);
      expect(d.body).not.toMatch(/£120/);
    });
  });
});

describe('delivery status and problems (SW-004)', () => {
  const ok: Provider = { name: 'ok', send: async m => ({ ok: true, ref: `ref-${m.id}` }) };
  const bounce: Provider = { name: 'bounce', send: async () => ({ ok: false, error: '422 Inactive recipient', permanent: true }) };

  it('receipts move a message to delivered or bounced, once; the office sees each copy', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      await svc(`delete from outbound_message`);
      const [m] = await q(I.COMPOSE_DIRECT, [FAMILY.a, 'Costume fitting', 'Saturday at 10.', null, 'normal', false]);
      await deliverBatch(svc, { email: ok, sms: ok });
      const [o] = await svc(`select id, provider_ref, status from outbound_message where communication_id = $1 and channel = 'email'`, [m.id]);
      expect(o.status).toBe('sent');
      expect(await recordReceipt(svc, o.provider_ref, 'delivered')).toBe('delivered');
      expect(await recordReceipt(svc, o.provider_ref, 'delivered')).toBe('delivered');      // a repeat changes nothing
      expect((await svc(`select count(*)::int n from delivery_receipt where provider_ref = $1`, [o.provider_ref]))[0].n).toBe(1);
      expect(await recordReceipt(svc, 'never-sent', 'bounced')).toBeNull();
      // Later the mailbox bounces it; a second copy of that receipt is ignored too.
      expect(await recordReceipt(svc, o.provider_ref, 'bounced', 'mailbox full')).toBe('bounced');
      expect(await recordReceipt(svc, o.provider_ref, 'bounced', 'mailbox full')).toBe('bounced');

      const rows = await q(I.MESSAGE_DELIVERY, [m.id]);
      expect(rows.find((r: any) => r.channel === 'email')).toMatchObject({ status: 'bounced', reason: expect.stringMatching(/bounced.*mailbox full/) });
      expect(rows.find((r: any) => r.channel === 'in_app')).toMatchObject({ status: 'delivered' });
      // Only the service role records receipts.
      await become(svc, USERS.admin);
      expect(await expectRejected(() => q(`select app.delivery_receipt($1, 'delivered')`, [o.provider_ref]))).toMatch(/permission denied/);
    });
  });

  it('a bounce is listed with its reason; correcting the address fixes the record and resends', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      await svc(`delete from outbound_message`);
      const [m] = await q(I.COMPOSE_DIRECT, [FAMILY.a, 'Show tickets', 'On sale now.', null, 'normal', false]);
      expect(await deliverBatch(svc, { email: bounce, sms: bounce })).toMatchObject({ failed: expect.any(Number) });
      const problems = await q(I.DELIVERY_PROBLEMS);
      const p = problems.find((x: any) => x.communication_id === m.id);
      expect(p).toMatchObject({ channel: 'email', status: 'bounced', family_id: FAMILY.a, phone: '07700100000' });
      expect(p.reason).toMatch(/bounced.*Inactive recipient/);
      expect((await q(I.ATTENTION_DELIVERY))[0].n).toBeGreaterThan(0);
      expect((await q(I.DELIVERY_SUMMARY, [[m.id]]))[0]).toMatchObject({ problems: expect.any(Number) });

      expect(await expectRejected(() => q(I.RESEND_DELIVERY, [p.id, 'not-an-email']))).toMatch(/does not look like an email/);
      await q(I.RESEND_DELIVERY, [p.id, 'hannah.new@example.com']);
      expect((await svc(`select email from guardian where user_id = $1`, [USERS.guardianA]))[0].email).toBe('hannah.new@example.com');
      expect((await svc(`select email from user_account where id = $1`, [USERS.guardianA]))[0].email).toBe('hannah.wright@example.com');  // sign-in untouched
      const [again] = await svc(`select to_address, status, retry_of from outbound_message where retry_of = $1`, [p.id]);
      expect(again).toEqual({ to_address: 'hannah.new@example.com', status: 'queued', retry_of: p.id });
      expect((await q(I.DELIVERY_PROBLEMS)).find((x: any) => x.id === p.id)).toBeUndefined();
      expect(await expectRejected(() => q(I.RESEND_DELIVERY, [p.id, null]))).toMatch(/did not arrive/);
      expect((await svc(`select action from audit_log where entity_id = $1`, [p.id]))[0].action).toBe('correct_resend');
    });
  });

  it('marking "contacted by phone" clears the problem and is recorded', async () => {
    await asUser(USERS.admin, async (q, svc) => {
      await svc(`delete from outbound_message`);
      await q(I.COMPOSE_DIRECT, [FAMILY.a, 'Rehearsal', 'Moved to 3pm.', null, 'normal', false]);
      await deliverBatch(svc, { email: bounce, sms: bounce });
      const [p] = await q(I.DELIVERY_PROBLEMS);
      expect(await expectRejected(() => q(I.RESOLVE_DELIVERY, [p.id, 'ignored', null]))).toMatch(/say how/);
      await q(I.RESOLVE_DELIVERY, [p.id, 'phoned', 'Spoke to Hannah']);
      expect(await q(I.DELIVERY_PROBLEMS)).toHaveLength(0);
      expect((await svc(`select resolution, resolution_note from outbound_message where id = $1`, [p.id]))[0])
        .toEqual({ resolution: 'phoned', resolution_note: 'Spoke to Hannah' });
    });
  });

  it('nobody but the office sees delivery problems, and another school sees none', async () => {
    let id = '', comm = '';
    await asUser(USERS.admin, async (q, svc) => {
      await svc(`delete from outbound_message`);
      [{ id: comm }] = await q(I.COMPOSE_DIRECT, [FAMILY.a, 'Fees', 'Due Friday.', null, 'normal', false]);
      await deliverBatch(svc, { email: bounce, sms: bounce });
      id = (await q(I.DELIVERY_PROBLEMS))[0].id;
      for (const who of [USERS.teacherTap, USERS.guardianA, USERS.guardianB, USERS.stranger]) {
        await become(svc, who);
        expect(await q(I.DELIVERY_PROBLEMS)).toHaveLength(0);
        expect(await q(`select id from outbound_message`)).toHaveLength(0);
        expect(await expectRejected(() => q(I.MESSAGE_DELIVERY, [comm]))).toMatch(/FORBIDDEN/);
        expect(await q(I.DELIVERY_SUMMARY, [[comm]])).toHaveLength(0);
        expect(await expectRejected(() => q(I.RESEND_DELIVERY, [id, null]))).toMatch(/FORBIDDEN/);
        expect(await expectRejected(() => q(I.RESOLVE_DELIVERY, [id, 'phoned', null]))).toMatch(/FORBIDDEN/);
      }
    });
  });
});

describe('links open the record (SW-017)', () => {
  it('a new enquiry links to that enquiry', async () => {
    await asUser(null, async (_q, svc) => {
      const [e] = await svc(`insert into enquiry (studio_id, contact_name, contact_email, child_name) values ($1, 'Pat', 'pat@example.com', 'Sam') returning id`, [STUDIO_ID]);
      const [n] = await svc(`select href from notification where user_id = $1 and kind = 'new_enquiry' order by created_at desc limit 1`, [USERS.owner]);
      expect(n.href).toBe(`/enrolment?enquiry=${e.id}`);
    });
  });

  it('every notification kind written by the database has a label in the notification centre', async () => {
    const fs = await import('node:fs');
    const path = await import('node:path');
    const dir = path.join(__dirname, '../src/lib/db/migrations');
    const kinds = new Set<string>();
    for (const f of fs.readdirSync(dir).filter(f => f.endsWith('.sql'))) {
      const s = fs.readFileSync(path.join(dir, f), 'utf8');
      for (const m of s.matchAll(/app\.notify_(?:user|admins|family|user_full|family_full|invoice_payer)\([^;]*?'([a-z_]+)'/g)) kinds.add(m[1]!);
    }
    const ui = fs.readFileSync(path.join(__dirname, '../src/components/app/notifications.tsx'), 'utf8');
    const missing = [...kinds].filter(k => !new RegExp(`\\b${k}:`).test(ui));
    expect(missing).toEqual([]);
  });
});
