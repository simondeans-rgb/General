/**
 * The hosted routes' dependencies, from the environment. Server only.
 *
 *   DATABASE_URL                 pooled connection string (secret)
 *   NEXT_PUBLIC_SUPABASE_URL     the project, e.g. https://abcd.supabase.co
 *   NEXT_PUBLIC_SUPABASE_ANON_KEY  the project's public (anon) key
 *   SUPABASE_JWT_SECRET          optional: legacy HS256 signing secret (secret)
 *   SUPABASE_JWKS_URL            optional: where the signing keys are, if not the project's own
 *   SUPABASE_SERVICE_ROLE_KEY    optional: Supabase's secret key, to email invitations (secret)
 */
import { createRemoteJWKSet } from 'jose';
import { ALLOWLIST } from '@/lib/db/allowlist.generated';
import { confirmedEmail, makeVerifier, type Verifier } from './auth';
import { serverPool } from './pool';
import type { DbDeps } from './db-route';
import type { MeDeps } from './me-route';
import { supabaseInviteSender, type InviteDeps } from './invite-email-route';

let verifier: Verifier | null = null;
function verify(): Verifier {
  if (verifier) return verifier;
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  if (!url) throw new Error('NEXT_PUBLIC_SUPABASE_URL is not set');
  const jwksUrl = process.env.SUPABASE_JWKS_URL;
  verifier = makeVerifier({
    supabaseUrl: url,
    hsSecret: process.env.SUPABASE_JWT_SECRET || undefined,
    jwks: jwksUrl ? createRemoteJWKSet(new URL(jwksUrl)) : undefined,
  });
  return verifier;
}

const log = (msg: string, err?: unknown) =>
  console.error(`[swayvo] ${msg}`, err instanceof Error ? `${(err as { code?: string }).code ?? ''} ${err.message}` : err ?? '');

export const dbDeps = (): DbDeps => ({ pool: serverPool(), verify: verify(), allowlist: ALLOWLIST, log });
export const meDeps = (): MeDeps => ({
  pool: serverPool(), verify: verify(), log,
  confirmEmail: token => confirmedEmail(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY ?? '', token),
});
export const inviteDeps = (): InviteDeps => {
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
  return {
    pool: serverPool(), verify: verify(), log,
    send: key ? supabaseInviteSender(process.env.NEXT_PUBLIC_SUPABASE_URL!, key, process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY ?? '') : null,
  };
};
