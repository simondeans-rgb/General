/**
 * Writes Swayvo's sign-in email templates for Supabase Auth to
 * supabase/email-templates/*.html, from one layout, so the six stay alike.
 * Paste each into Supabase (Authentication → Emails → Templates) with the
 * subject in supabase/email-templates/README.md; see HOSTING-SETUP.md, B3.
 *
 *   node scripts/build-email-templates.mjs           write them
 *   node scripts/build-email-templates.mjs --check   fail if a file is stale
 *
 * Every link goes to the address the app asked for ({{ .RedirectTo }}, which
 * is /auth/confirm/?next=…) with the token in the fragment, so it never
 * reaches a server log, and works in any browser on any device (no PKCE
 * verifier needed). /auth/confirm spends it only when the person taps the
 * button, so a mail scanner that opens links cannot use it up.
 *
 * Plain, accessible HTML with inline styles: a real heading, 16px text,
 * contrast of at least 4.5:1, one button with its address written out too,
 * and dark-mode colours for the mail apps that honour them (the light ones
 * also survive the apps that invert colours themselves).
 */
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const OUT = join(dirname(fileURLToPath(import.meta.url)), '..', 'supabase', 'email-templates');
const C = { blue: '#2638F0', ink: '#121521', ink2: '#3C4150', ink3: '#5B6072', studio: '#F4F5F8', white: '#FFFFFF', line: '#DCDFE6' };
const FONT = `-apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif`;
/**
 * The logo for the blue band at the top: public/brand/email/swayvo-logo-email.png (white on Count blue, 2x),
 * served from a public place because mail apps fetch it without signing in. Staging: the project's public
 * "brand" bucket (supabase/storage.sql). Production: build with EMAIL_LOGO_URL set to its own copy.
 * Mail apps that block images show the alt text, "Swayvo", in white on the same blue.
 */
const LOGO = process.env.EMAIL_LOGO_URL
  ?? 'https://thvqiwqswnzutvponkzo.supabase.co/storage/v1/object/public/brand/swayvo-logo-email.png';
const link = type => `{{ .RedirectTo }}#token_hash={{ .TokenHash }}&amp;type=${type}`;

/** One email. `body` is paragraphs (HTML), `code` shows {{ .Token }} to type instead. */
function page({ title, preheader, heading, body, button, href, code, why }) {
  const p = (html, colour = C.ink2) => `<p class="sw-text" style="margin:0 0 16px;font-size:16px;line-height:1.5;color:${colour};">${html}</p>`;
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
    .sw-band { background: #2638F0 !important; }
    .sw-code { background: #0E1017 !important; color: #F4F5F8 !important; border-color: #3C4150 !important; }
    .sw-link { color: #9EA8FF !important; }
    .sw-rule { border-color: #3C4150 !important; }
  }
</style>
</head>
<body class="sw-page" style="margin:0;padding:0;background:${C.studio};">
<div style="display:none;max-height:0;overflow:hidden;mso-hide:all;">${preheader}</div>
<table role="presentation" class="sw-page" width="100%" cellpadding="0" cellspacing="0" border="0" style="background:${C.studio};">
<tr><td align="center" style="padding:24px 16px;">
<table role="presentation" class="sw-card" width="100%" cellpadding="0" cellspacing="0" border="0" style="max-width:520px;background:${C.white};border-radius:12px;">
<tr><td class="sw-band" bgcolor="${C.blue}" style="padding:22px 28px;background:${C.blue};border-radius:12px 12px 0 0;">
<img src="${LOGO}" width="160" height="30" alt="Swayvo" style="display:block;width:160px;height:30px;border:0;outline:none;text-decoration:none;font-family:${FONT};font-size:22px;line-height:30px;font-weight:800;color:${C.white};">
</td></tr>
<tr><td style="padding:28px 28px 8px;font-family:${FONT};">
<h1 class="sw-head" style="margin:0 0 16px;font-size:24px;line-height:1.2;font-weight:800;color:${C.ink};">${heading}</h1>
${body.map(b => p(b)).join('\n')}
<table role="presentation" cellpadding="0" cellspacing="0" border="0" style="margin:8px 0 24px;">
<tr><td style="border-radius:8px;background:${C.blue};">
<a href="${href}" style="display:inline-block;padding:14px 24px;font-family:${FONT};font-size:16px;line-height:1.2;font-weight:700;color:${C.white};text-decoration:none;border-radius:8px;">${button}</a>
</td></tr>
</table>
${code ? `${p('Or, on the sign-in page, type this code:')}
<p class="sw-code" style="margin:0 0 24px;padding:12px 16px;font-family:${FONT};font-size:24px;line-height:1.2;font-weight:700;letter-spacing:0.2em;color:${C.ink};background:${C.studio};border:1px solid ${C.line};border-radius:8px;display:inline-block;">{{ .Token }}</p>` : ''}
<p class="sw-meta" style="margin:0 0 16px;font-size:14px;line-height:1.5;color:${C.ink3};">If the button does not work, copy this address into your browser:<br><a class="sw-link" href="${href}" style="color:${C.blue};word-break:break-all;">${href}</a></p>
</td></tr>
<tr><td class="sw-rule" style="padding:8px 28px 28px;font-family:${FONT};border-top:1px solid ${C.line};">
<p class="sw-meta" style="margin:16px 0 0;font-size:14px;line-height:1.5;color:${C.ink3};">${why}</p>
<p class="sw-meta" style="margin:12px 0 0;font-size:14px;line-height:1.5;color:${C.ink3};">Swayvo runs classes, registers, payments and messages for dance schools.</p>
</td></tr>
</table>
</td></tr>
</table>
</body>
</html>
`;
}

/** A code on its own (reauthentication: no link). */
function codePage({ title, preheader, heading, body, why }) {
  return page({ title, preheader, heading, body, button: '', href: '', code: false, why })
    .replace(/<table role="presentation" cellpadding="0" cellspacing="0" border="0" style="margin:8px 0 24px;">[\s\S]*?<\/table>\n/, `<p class="sw-code" style="margin:0 0 24px;padding:12px 16px;font-family:${FONT};font-size:28px;line-height:1.2;font-weight:700;letter-spacing:0.2em;color:${C.ink};background:${C.studio};border:1px solid ${C.line};border-radius:8px;display:inline-block;">{{ .Token }}</p>\n`)
    .replace(/<p class="sw-meta"[^>]*>If the button does not work[\s\S]*?<\/p>\n/, '');
}

const IGNORE = 'If you did not ask for this, you can ignore this email: nothing changes unless the link is used.';

export const TEMPLATES = {
  'magic-link': {
    subject: 'Your Swayvo sign-in link',
    html: page({
      title: 'Your Swayvo sign-in link', preheader: 'Sign in to Swayvo. The link works once, for a short while.',
      heading: 'Sign in to Swayvo',
      body: ['Here’s your link to sign in. It works once, and only for an hour, so use it soon.'],
      button: 'Sign in', href: link('email'), code: true,
      why: `We sent this to {{ .Email }} because someone asked to sign in to Swayvo with it. ${IGNORE}`,
    }),
  },
  'confirm-signup': {
    subject: 'Sign in to Swayvo',
    html: page({
      title: 'Sign in to Swayvo', preheader: 'Confirm it’s your email, and you’re in.',
      heading: 'Confirm your email',
      body: ['Tap the button to confirm this is your email address and sign in to Swayvo. The link works once, for an hour.'],
      button: 'Confirm and sign in', href: link('email'), code: true,
      why: `We sent this to {{ .Email }} because someone used it to sign in to Swayvo for the first time. ${IGNORE}`,
    }),
  },
  'reset-password': {
    subject: 'Choose a new Swayvo password',
    html: page({
      title: 'Choose a new Swayvo password', preheader: 'Use this link to choose a new password.',
      heading: 'Choose a new password',
      body: ['Someone (we hope you) asked to choose a new password for Swayvo. Tap the button, then type your new password.',
             'The link works once, for an hour, and only in the browser that opens it.'],
      button: 'Choose a new password', href: link('recovery'), code: false,
      why: `We sent this to {{ .Email }}. If you did not ask for a new password, ignore this email: your password stays as it is.`,
    }),
  },
  invite: {
    subject: '{{ if .Data.studio_name }}{{ .Data.studio_name }} has invited you to Swayvo{{ else }}You’re invited to Swayvo{{ end }}',
    html: page({
      title: 'You’re invited to Swayvo', preheader: 'Your dance school has invited you to join it on Swayvo.',
      heading: '{{ if .Data.studio_name }}Join {{ .Data.studio_name }} on Swayvo{{ else }}Join your dance school on Swayvo{{ end }}',
      body: ['{{ if .Data.studio_name }}{{ .Data.studio_name }}{{ else }}Your dance school{{ end }} uses Swayvo for classes, registers, payments and messages, and has invited you to join.',
             'Tap the button to see your invitation and accept it. If the button has run out by the time you use it, it still takes you to your invitation, and you sign in there with this email.'],
      button: 'See your invitation', href: link('invite'), code: false,
      why: `We sent this to {{ .Email }} at your school’s request. If you were not expecting it, you can ignore it: nothing happens unless you accept.`,
    }),
  },
  'change-email': {
    subject: 'Confirm your new email for Swayvo',
    html: page({
      title: 'Confirm your new email for Swayvo', preheader: 'Confirm the change to the email you sign in with.',
      heading: 'Confirm your new email',
      body: ['Someone asked to change the email for a Swayvo sign-in from {{ .Email }} to {{ .NewEmail }}. Tap the button to confirm.',
             'For your safety we email both addresses, and the change happens only when both are confirmed.'],
      button: 'Confirm the change', href: link('email_change'), code: false,
      why: 'If you did not ask for this, do not confirm, and tell your dance school: someone may know your password.',
    }),
  },
  reauthentication: {
    subject: '{{ .Token }} is your Swayvo code',
    html: codePage({
      title: 'Your Swayvo code', preheader: 'Type this code to confirm it’s you.',
      heading: 'Your code',
      body: ['To check it’s really you before changing your password, type this code on the page you were on. It works for a short while.'],
      why: 'If you were not changing your password, someone may be signed in as you: open Swayvo, choose Sign-in and security, and sign out everywhere.',
    }),
  },
};

const check = process.argv.includes('--check');
mkdirSync(OUT, { recursive: true });
let stale = 0;
for (const [name, t] of Object.entries(TEMPLATES)) {
  const file = join(OUT, `${name}.html`);
  let had = ''; try { had = readFileSync(file, 'utf8'); } catch { /* new */ }
  if (had === t.html) continue;
  if (check) { console.error(`stale: supabase/email-templates/${name}.html`); stale++; } else writeFileSync(file, t.html);
}
const readme = `# Sign-in emails (Supabase Auth)

Generated by \`node scripts/build-email-templates.mjs\` — edit the script, not these files.
How to use them: \`docs/operations/HOSTING-SETUP.md\`, "Sign-in emails".

| Paste this file | Supabase template | Subject |
|---|---|---|
${Object.entries(TEMPLATES).map(([n, t]) => `| \`${n}.html\` | ${({ 'magic-link': 'Magic Link', 'confirm-signup': 'Confirm signup', 'reset-password': 'Reset Password', invite: 'Invite user', 'change-email': 'Change Email Address', reauthentication: 'Reauthentication' })[n]} | ${t.subject.replace(/\|/g, '\\|')} |`).join('\n')}

Each link goes to \`{{ .RedirectTo }}#token_hash={{ .TokenHash }}&type=…\`: the page the app asked for
(\`/auth/confirm/?next=…\`) with the token in the fragment. \`/auth/confirm\` uses it only when the person taps
the button, so a mail scanner that opens links does not use it up, and it works on any device or browser.
`;
const readmeFile = join(OUT, 'README.md');
let hadReadme = ''; try { hadReadme = readFileSync(readmeFile, 'utf8'); } catch { /* new */ }
if (hadReadme !== readme) { if (check) { console.error('stale: supabase/email-templates/README.md'); stale++; } else writeFileSync(readmeFile, readme); }
if (check && stale) process.exit(1);
console.log(check ? 'email templates: up to date' : `email templates: ${Object.keys(TEMPLATES).length} written to supabase/email-templates`);
