/**
 * The HTML version of the app's own emails (reminders, messages, invoices…),
 * sent alongside the plain text, which stays the message itself.
 *
 * Brand guidelines (docs/brand/GUIDELINES.md, "Email"): the school's name
 * first, a Swayvo sign-off, and nothing that needs images. So the top band is
 * the school's name in white on the school's own colour (Count blue when it
 * has none, or when white on its colour would be hard to read); the subject is
 * the one heading; the words are the text as written, with links made
 * tappable; and the foot says the school sent it with Swayvo, beside the
 * small Swayvo logo (its alt text reads the same if images are blocked).
 *
 * Inline styles and tables, as mail apps need, with dark-mode colours for the
 * apps that honour them; the same look as the sign-in emails
 * (scripts/build-email-templates.mjs).
 */

export const COUNT_BLUE = '#2638F0';
const C = { ink: '#121521', ink2: '#3C4150', ink3: '#5B6072', studio: '#F4F5F8', white: '#FFFFFF', line: '#DCDFE6' };
const FONT = `-apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif`;

/** The Swayvo logo for the foot: public, because mail apps fetch it without signing in. */
export const EMAIL_LOGO_URL = 'https://thvqiwqswnzutvponkzo.supabase.co/storage/v1/object/public/brand/swayvo-logo-email.png';

export const escapeHtml = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
  .replace(/"/g, '&quot;').replace(/'/g, '&#39;');

/** Relative luminance (WCAG) of a #rrggbb colour. */
function luminance(hex: string): number {
  const ch = [1, 3, 5].map(i => parseInt(hex.slice(i, i + 2), 16) / 255)
    .map(c => (c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4));
  return 0.2126 * ch[0]! + 0.7152 * ch[1]! + 0.0722 * ch[2]!;
}

/** The band's colour: the school's own when white text on it reads at 4.5:1 or better, else Count blue. */
export function bandColour(colour?: string | null): string {
  if (!colour || !/^#[0-9a-fA-F]{6}$/.test(colour)) return COUNT_BLUE;
  return 1.05 / (luminance(colour) + 0.05) >= 4.5 ? colour : COUNT_BLUE;
}

/** Text as written: paragraphs at blank lines, line breaks kept, web addresses tappable. */
export function textToHtml(text: string, linkColour = COUNT_BLUE): string {
  const linkify = (s: string) => escapeHtml(s).replace(/https?:\/\/[^\s<>"']+[^\s<>"'.,;:!?)\]]/g,
    u => `<a class="sw-link" href="${u}" style="color:${linkColour};word-break:break-word;">${u}</a>`);
  return text.replace(/\r\n/g, '\n').trim().split(/\n{2,}/).map(par =>
    `<p class="sw-text" style="margin:0 0 16px;font-size:16px;line-height:1.5;color:${C.ink2};">${par.split('\n').map(linkify).join('<br>')}</p>`,
  ).join('\n');
}

export type EmailParts = { subject: string; body: string; school?: string | null; colour?: string | null; logoUrl?: string };

export function renderEmail({ subject, body, school, colour, logoUrl = EMAIL_LOGO_URL }: EmailParts): string {
  const band = bandColour(colour);
  const from = school?.trim() || 'Swayvo';
  const name = escapeHtml(from);
  const title = escapeHtml(subject);
  const preheader = escapeHtml(body.replace(/\s+/g, ' ').trim().slice(0, 110));
  return `<!doctype html>
<html lang="en-GB">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<meta name="supported-color-schemes" content="light dark">
<title>${title}</title>
<style>
  @media (prefers-color-scheme: dark) {
    .sw-page { background: #0E1017 !important; }
    .sw-card { background: #171A24 !important; }
    .sw-head { color: #F4F5F8 !important; }
    .sw-text { color: #C9CCD6 !important; }
    .sw-meta { color: #A3A8B6 !important; }
    .sw-link { color: #9EA8FF !important; }
    .sw-rule { border-color: #3C4150 !important; }
  }
</style>
</head>
<body class="sw-page" style="margin:0;padding:0;background:${C.studio};">
<div style="display:none;max-height:0;overflow:hidden;mso-hide:all;">${preheader}</div>
<table role="presentation" class="sw-page" width="100%" cellpadding="0" cellspacing="0" border="0" style="background:${C.studio};">
<tr><td align="center" style="padding:24px 16px;">
<table role="presentation" class="sw-card" width="100%" cellpadding="0" cellspacing="0" border="0" style="max-width:560px;background:${C.white};border-radius:12px;">
<tr><td bgcolor="${band}" style="padding:20px 28px;background:${band};border-radius:12px 12px 0 0;font-family:${FONT};">
<p style="margin:0;font-size:20px;line-height:1.3;font-weight:800;color:${C.white};">${name}</p>
</td></tr>
<tr><td style="padding:28px 28px 12px;font-family:${FONT};">
<h1 class="sw-head" style="margin:0 0 16px;font-size:22px;line-height:1.25;font-weight:800;color:${C.ink};">${title}</h1>
${textToHtml(body)}
</td></tr>
<tr><td class="sw-rule" style="padding:16px 28px 24px;font-family:${FONT};border-top:1px solid ${C.line};">
<table role="presentation" cellpadding="0" cellspacing="0" border="0"><tr>
<td style="padding:0 12px 0 0;vertical-align:middle;"><img src="${escapeHtml(logoUrl)}" width="96" height="18" alt="Swayvo" style="display:block;width:96px;height:18px;border:0;border-radius:4px;font-family:${FONT};font-size:13px;line-height:18px;font-weight:800;color:${COUNT_BLUE};"></td>
<td class="sw-meta" style="vertical-align:middle;font-size:14px;line-height:1.4;color:${C.ink3};">${school?.trim() ? `Sent by ${name} with Swayvo` : 'Sent by Swayvo'}</td>
</tr></table>
</td></tr>
</table>
</td></tr>
</table>
</body>
</html>
`;
}
