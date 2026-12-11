import { describe, expect, it } from 'vitest';
import { brevoEmail, brevoSms, fromEnv, internationalPhone, parseFrom, twilio } from '../src/lib/delivery/providers';
import { brevoAuthorised, handleReceipt, parseBrevo } from '../src/lib/server/receipt-route';

const fake = (status: number, json: unknown) => {
  const calls: { url: string; init: any }[] = [];
  const f = (async (url: string, init: any) => { calls.push({ url, init }); return new Response(JSON.stringify(json), { status }); }) as unknown as typeof fetch;
  return { f, calls };
};
const m = { id: 'm1', channel: 'email' as const, to_name: 'Hannah Wright', to_address: 'h@example.com', subject: 'Class cancelled', body: 'Junior Tap is off today.' };

describe('phone numbers for text providers', () => {
  it('turns UK numbers as schools write them into international ones', () => {
    expect(internationalPhone('07700 900111')).toBe('447700900111');
    expect(internationalPhone('+44 7700 900111')).toBe('447700900111');
    expect(internationalPhone('0044 (7700) 900-111')).toBe('447700900111');
    expect(internationalPhone('+353 87 123 4567')).toBe('353871234567');
    expect(internationalPhone('12345')).toBeNull();
    expect(internationalPhone('not a phone')).toBeNull();
  });
  it('reads a From line', () => {
    expect(parseFrom('Northstar Dance <hello@northstar.example>')).toEqual({ name: 'Northstar Dance', email: 'hello@northstar.example' });
    expect(parseFrom('hello@northstar.example')).toEqual({ email: 'hello@northstar.example' });
  });
});

describe('Brevo', () => {
  it('sends email the way Brevo’s API expects', async () => {
    const b = fake(201, { messageId: '<2026@smtp-relay.mailin.fr>' });
    expect(await brevoEmail('key-1', 'Northstar Dance <hello@northstar.example>', b.f).send(m)).toEqual({ ok: true, ref: '<2026@smtp-relay.mailin.fr>' });
    expect(b.calls[0]!.url).toBe('https://api.brevo.com/v3/smtp/email');
    expect(b.calls[0]!.init.headers['api-key']).toBe('key-1');
    const body = JSON.parse(b.calls[0]!.init.body);
    expect(body.sender).toEqual({ name: 'Northstar Dance', email: 'hello@northstar.example' });
    expect(body.to).toEqual([{ email: 'h@example.com', name: 'Hannah Wright' }]);
    expect(body.textContent).toBe('Junior Tap is off today.');
  });
  it('sends a text to the international number, and refuses one that cannot be texted', async () => {
    const b = fake(201, { reference: 'ab12', messageId: 1511882900176220 });
    expect(await brevoSms('key-1', 'Northstar', b.f).send({ ...m, channel: 'sms', to_address: '07700 900111' })).toEqual({ ok: true, ref: '1511882900176220' });
    const body = JSON.parse(b.calls[0]!.init.body);
    expect(body).toMatchObject({ sender: 'Northstar', recipient: '447700900111', type: 'transactional', content: 'Class cancelled: Junior Tap is off today.' });
    expect(await brevoSms('k', 'Northstar', fake(201, {}).f).send({ ...m, channel: 'sms', to_address: 'landline?' }))
      .toEqual({ ok: false, error: 'Not a mobile number we can text', permanent: true });
  });
  it('Twilio gets the same international number, with a +', async () => {
    const t = fake(201, { sid: 'SM1' });
    await twilio('AC1', 'tk', '+4470000', t.f).send({ ...m, channel: 'sms', to_address: '07700 900111' });
    expect(new URLSearchParams(t.calls[0]!.init.body).get('To')).toBe('+447700900111');
  });
  it('is chosen by configuration, and only with its keys', () => {
    expect(fromEnv({ DELIVERY_EMAIL: 'brevo', BREVO_API_KEY: 'k' }).email.name).toBe('brevo');
    expect(fromEnv({ DELIVERY_EMAIL: 'brevo' }).email.name).toBe('log');
    expect(fromEnv({ DELIVERY_SMS: 'brevo', BREVO_API_KEY: 'k', BREVO_SMS_SENDER: 'Northstar' }).sms.name).toBe('brevo');
    expect(fromEnv({ DELIVERY_SMS: 'brevo', BREVO_API_KEY: 'k' }).sms.name).toBe('log');
  });
  it('a bad request is permanent; Brevo being busy is retried', async () => {
    expect(await brevoEmail('k', 'a@b.c', fake(400, {}).f).send(m)).toMatchObject({ ok: false, permanent: true });
    expect(await brevoEmail('k', 'a@b.c', fake(502, {}).f).send(m)).toMatchObject({ ok: false, permanent: false });
  });
});

describe('Brevo delivery reports', () => {
  const basic = (pw: string) => new Headers({ authorization: 'Basic ' + Buffer.from(`swayvo:${pw}`).toString('base64') });
  it('need the shared secret, as a Basic password or a Bearer token', () => {
    expect(brevoAuthorised(basic('s3cret-value'), 's3cret-value')).toBe(true);
    expect(brevoAuthorised(new Headers({ authorization: 'Bearer s3cret-value' }), 's3cret-value')).toBe(true);
    expect(brevoAuthorised(basic('wrong'), 's3cret-value')).toBe(false);
    expect(brevoAuthorised(new Headers(), 's3cret-value')).toBe(false);
    const at = 'https://app.example.com/api/delivery/receipt/brevo/';
    expect(brevoAuthorised(new Headers(), 's3cret-value', `${at}?key=s3cret-value&x-vercel-protection-bypass=b`)).toBe(true);
    expect(brevoAuthorised(new Headers(), 's3cret-value', `${at}?key=wrong`)).toBe(false);
    expect(brevoAuthorised(new Headers({ authorization: 'Bearer s3cret-value' }), 's3cret-value', `${at}?key=wrong`)).toBe(false);
    expect(brevoAuthorised(new Headers(), 's3cret-value', at)).toBe(false);
  });
  it('read email and text events', () => {
    expect(parseBrevo({ event: 'delivered', 'message-id': '<a@b>' })).toEqual({ ref: '<a@b>', event: 'delivered' });
    expect(parseBrevo({ event: 'hard_bounce', 'message-id': '<a@b>', reason: 'mailbox does not exist' }))
      .toEqual({ ref: '<a@b>', event: 'bounced', reason: 'mailbox does not exist' });
    expect(parseBrevo({ event: 'spam', 'message-id': '<a@b>' })).toMatchObject({ event: 'complained' });
    expect(parseBrevo({ event: 'soft_bounce', 'message-id': '<a@b>' })).toBeNull();
    expect(parseBrevo({ msg_status: 'delivered', messageId: 1511882900176220 })).toEqual({ ref: '1511882900176220', event: 'delivered' });
    expect(parseBrevo({ msg_status: 'hardBounce', messageId: 15 })).toMatchObject({ ref: '15', event: 'bounced' });
    expect(parseBrevo({ event: 'opened' })).toBeNull();
  });
  it('are refused without the secret, and until Brevo is connected', async () => {
    const pool = { connect: async () => { throw new Error('should not reach the database'); } } as any;
    const req = { url: 'https://app/api/delivery/receipt/brevo/', headers: basic('nope'), body: '{"event":"delivered","message-id":"x"}' };
    expect((await handleReceipt('brevo', req, { pool, secrets: { brevo: 's3cret-value' } })).status).toBe(401);
    expect((await handleReceipt('brevo', req, { pool, secrets: {} })).status).toBe(503);
  });
});

describe('who may be sent to', () => {
  it('never a reserved test domain; with DELIVERY_ONLY_TO, only those listed', async () => {
    const { blockedReason, onlyFromEnv } = await import('../src/lib/delivery/providers');
    const e = (to: string) => ({ channel: 'email' as const, to_address: to });
    expect(blockedReason(e('freya@northstardance.example'))).toMatch(/test address/);
    expect(blockedReason(e('hannah@example.com'))).toMatch(/test address/);
    expect(blockedReason(e('x@school.test'))).toMatch(/test address/);
    expect(blockedReason(e('real@gmail.com'))).toBeNull();
    const only = onlyFromEnv({ DELIVERY_ONLY_TO: 'simon@simondeans.com, @swayvo.simondeans.com, 07700 900111' });
    expect(blockedReason(e('simon@simondeans.com'), only)).toBeNull();
    expect(blockedReason(e('Simon@SimonDeans.com'), only)).toBeNull();
    expect(blockedReason(e('hello@swayvo.simondeans.com'), only)).toBeNull();
    expect(blockedReason(e('someone@gmail.com'), only)).toMatch(/test list/);
    expect(blockedReason({ channel: 'sms', to_address: '+44 7700 900111' }, only)).toBeNull();
    expect(blockedReason({ channel: 'sms', to_address: '07700 900222' }, only)).toMatch(/test list/);
    expect(blockedReason({ channel: 'push', to_address: 'https://push.example/abc' }, only)).toBeNull();
    expect(onlyFromEnv({})).toBeUndefined();
  });
  it('a blocked message is never handed to the provider, and is marked not sent', async () => {
    const { deliverBatch } = await import('../src/lib/delivery/providers');
    const sent: string[] = [];
    const email = { name: 'brevo', send: async (m: any) => { sent.push(m.to_address); return { ok: true as const, ref: 'r' }; } };
    const results: unknown[][] = [];
    const q = async (sql: string, p?: unknown[]) => {
      if (sql.includes('claim_outbound')) return [
        { id: '1', channel: 'email', to_name: null, to_address: 'freya@northstardance.example', subject: 's', body: 'b' },
        { id: '2', channel: 'email', to_name: null, to_address: 'simon@simondeans.com', subject: 's', body: 'b' },
        { id: '3', channel: 'email', to_name: null, to_address: 'parent@gmail.com', subject: 's', body: 'b' },
      ];
      if (sql.includes('outbound_result')) results.push([sql.includes(', false,') ? 'failed' : 'sent', ...(p ?? [])]);
      return [];
    };
    const r = await deliverBatch(q, { email, sms: email, only: ['simon@simondeans.com'], blockTestDomains: true });
    expect(sent).toEqual(['simon@simondeans.com']);
    expect(r).toMatchObject({ claimed: 3, sent: 1, failed: 2 });
    expect(results.filter(x => x[0] === 'failed').map(x => x[1])).toEqual(['1', '3']);
    expect(String(results.find(x => x[1] === '1')![2])).toMatch(/test address/);
  });
});
