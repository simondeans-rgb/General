/**
 * The sign-in email templates for Supabase Auth (supabase/email-templates):
 * up to date with their generator, each link the form /auth/confirm reads
 * (lib/auth/confirm-url.ts), and the basics of an accessible email.
 */
import { describe, expect, it } from 'vitest';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { parseConfirm } from '../src/lib/auth/confirm-url';

const DIR = join(__dirname, '..', 'supabase', 'email-templates');
const read = (n: string) => readFileSync(join(DIR, `${n}.html`), 'utf8');
const LINKS: Record<string, string> = {
  'magic-link': 'email', 'confirm-signup': 'email', 'reset-password': 'recovery', invite: 'invite', 'change-email': 'email_change',
};

describe('sign-in email templates', () => {
  it('match their generator', () => {
    expect(() => execFileSync('node', ['scripts/build-email-templates.mjs', '--check'], { cwd: join(__dirname, '..'), stdio: 'pipe' })).not.toThrow();
  });

  for (const [name, type] of Object.entries(LINKS)) {
    it(`${name}: links to the app's own page with the token in the fragment, as /auth/confirm reads it`, () => {
      const html = read(name);
      expect(html).not.toMatch(/ConfirmationURL/);
      const hrefs = [...html.matchAll(/href="([^"]+)"/g)].map(m => m[1]!.replace(/&amp;/g, '&'));
      expect(hrefs.length).toBe(2);   // the button, and the address written out
      for (const h of hrefs) expect(h).toBe(`{{ .RedirectTo }}#token_hash={{ .TokenHash }}&type=${type}`);
      // As Supabase fills it in for an app redirect:
      const filled = hrefs[0]!.replace('{{ .RedirectTo }}', 'https://staging.example.com/auth/confirm/?next=%2Ffamily%2F')
        .replace('{{ .TokenHash }}', 'pkce_0123456789abcdef');
      expect(parseConfirm(filled)).toMatchObject({ kind: 'token', next: '/family/' });
    });
  }

  it('magic link and first sign-in also give the code to type', () => {
    for (const n of ['magic-link', 'confirm-signup']) expect(read(n)).toContain('{{ .Token }}');
    expect(read('reauthentication')).toContain('{{ .Token }}');
  });

  it('are accessible emails: language, one heading, readable sizes, dark-mode colours', () => {
    for (const n of [...Object.keys(LINKS), 'reauthentication']) {
      const html = read(n);
      expect(html).toMatch(/<html lang="en-GB">/);
      expect(html.match(/<h1/g)).toHaveLength(1);
      expect(html).toMatch(/role="presentation"/);
      expect(html).toMatch(/prefers-color-scheme: dark/);
      expect(html).not.toMatch(/font-size:(1[0-3]|[0-9])px/);
      expect(html.replace(/<!doctype html>/i, '')).not.toMatch(/!(?!important)/);   // no exclamation marks in the words
    }
  });
});
