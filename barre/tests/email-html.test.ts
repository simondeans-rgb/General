/**
 * The branded HTML version of the app's own emails (lib/delivery/email-html.ts):
 * school name first on its own colour (or Count blue), the words exactly as
 * written but safe, links tappable, a Swayvo sign-off; and the worker sends it
 * beside the text with the school's details filled in.
 */
import { beforeAll, afterAll, describe, expect, it } from 'vitest';
import { asUser, closeDb, rebuild, STUDIO_ID, USERS } from './helpers';
import { bandColour, COUNT_BLUE, renderEmail, textToHtml } from '../src/lib/delivery/email-html';
import { brevoEmail, deliverBatch, type Outbound, type Provider } from '../src/lib/delivery/providers';

beforeAll(async () => { await rebuild(); }, 60_000);
afterAll(async () => { await closeDb(); });

describe('branded emails', () => {
  it('lead with the school on its colour, when white reads well on it', () => {
    expect(bandColour('#5b46d9')).toBe('#5b46d9');
    expect(bandColour('#ffd400')).toBe(COUNT_BLUE);   // white on yellow is unreadable
    expect(bandColour(null)).toBe(COUNT_BLUE);
    expect(bandColour('red')).toBe(COUNT_BLUE);
    const html = renderEmail({ subject: 'Junior Tap is cancelled', body: 'Sorry, no class today.', school: 'Northstar Dance', colour: '#5b46d9' });
    expect(html).toMatch(/<html lang="en-GB">/);
    expect(html.indexOf('Northstar Dance')).toBeLessThan(html.indexOf('<h1'));
    expect(html).toContain('background:#5b46d9');
    expect(html.match(/<h1/g)).toHaveLength(1);
    expect(html).toContain('Sent by Northstar Dance with Swayvo');
    expect(html).toMatch(/alt="Swayvo"/);
    expect(html).toMatch(/prefers-color-scheme: dark/);
  });
  it('keep the words as written, safely, with links that work', () => {
    const h = textToHtml('Hi <b>Ana</b> & family,\nline two\n\nPay here: https://pay.example.com/i/1?a=1&b=2.');
    expect(h).toContain('Hi &lt;b&gt;Ana&lt;/b&gt; &amp; family,<br>line two');
    expect(h.match(/<p /g)).toHaveLength(2);
    expect(h).toContain('href="https://pay.example.com/i/1?a=1&amp;b=2"');
    expect(h).not.toContain('b=2."');
    expect(renderEmail({ subject: '<script>x</script>', body: 'b', school: '"Evil" <School>' })).not.toMatch(/<script>|<School>/);
  });
  it('Brevo gets the HTML beside the text', async () => {
    const calls: any[] = [];
    const f = (async (_u: string, init: any) => { calls.push(init); return new Response('{"messageId":"x"}', { status: 201 }); }) as any;
    await brevoEmail('k', 'Swayvo <s@x.io>', f).send({ id: '1', channel: 'email', to_name: null, to_address: 'a@x.io', subject: 'Hi', body: 'Hello', studio_name: 'Northstar' });
    const b = JSON.parse(calls[0].body);
    expect(b.textContent).toBe('Hello');
    expect(b.htmlContent).toContain('Northstar');
  });
  it('the worker fills in the school’s name and colour', async () => {
    await asUser(USERS.admin, async (_q, svc) => {
      await svc(`delete from outbound_message`);
      await svc(`update studio set brand_colour = '#5b46d9' where id = $1`, [STUDIO_ID]);
      await svc(`insert into outbound_message (studio_id, channel, to_address, subject, body) values ($1, 'email', 'a@x.io', 'Hi', 'Hello')`, [STUDIO_ID]);
      const seen: Outbound[] = [];
      const p: Provider = { name: 'spy', send: async m => { seen.push(m); return { ok: true, ref: 'r' }; } };
      await deliverBatch(svc, { email: p, sms: p });
      const [{ name }] = await svc(`select name from studio where id = $1`, [STUDIO_ID]);
      expect(seen[0]).toMatchObject({ studio_name: name, brand_colour: '#5b46d9' });
    });
  });
  it('only the service role can read the branding', async () => {
    await asUser(USERS.admin, async q => {
      await expect(q(`select * from app.outbound_branding(array[$1]::uuid[])`, [STUDIO_ID])).rejects.toThrow(/permission denied/);
    });
  });
});
