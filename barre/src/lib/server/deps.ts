/**
 * The hosted routes' dependencies, from the environment. Server only.
 *
 *   DATABASE_URL                 pooled connection string (secret)
 *   NEXT_PUBLIC_SUPABASE_URL     the project, e.g. https://abcd.supabase.co
 *   NEXT_PUBLIC_SUPABASE_ANON_KEY  the project's public (anon) key
 *   SUPABASE_JWT_SECRET          optional: legacy HS256 signing secret (secret)
 *   SUPABASE_JWKS_URL            optional: where the signing keys are, if not the project's own
 *   SUPABASE_SERVICE_ROLE_KEY    signs Storage URLs (files) and emails invitations; without it those refuse (secret)
 *   SUPABASE_STORAGE_BUCKET      optional: the private bucket, default `media`
 *   CRON_SECRET                  the every-minute worker's shared secret, 32+ characters (secret)
 *   CRON_RUN_TICK                optional: 1 = the worker also runs app.tick() (only without pg_cron)
 *   STRIPE_SECRET_KEY            the platform's Stripe secret key, sk_test_… / sk_live_… (secret)
 *   STRIPE_PLATFORM_FEE_BPS      optional: Swayvo's share of each parent payment, in basis points; default 0
 *   STRIPE_WEBHOOK_SECRET, STRIPE_CONNECT_WEBHOOK_SECRET   Stripe signing secrets (secret)
 *   BREVO_WEBHOOK_SECRET, POSTMARK_WEBHOOK_SECRET, RESEND_WEBHOOK_SECRET, TWILIO_TOKEN   delivery receipts (secret)
 *   DELIVERY_*, POSTMARK_TOKEN, RESEND_API_KEY, TWILIO_*, VAPID_*   sending (docs/DELIVERY.md)
 */
import { createRemoteJWKSet } from 'jose';
import { ALLOWLIST } from '@/lib/db/allowlist.generated';
import { confirmedEmail, makeVerifier, type Verifier } from './auth';
import webpush from 'web-push';
import { fromEnv, webPush } from '@/lib/delivery/providers';
import { serverPool } from './pool';
import type { DbDeps } from './db-route';
import type { MeDeps } from './me-route';
import type { FilesDeps } from './files-route';
import type { CronDeps } from './cron-route';
import type { ReceiptDeps } from './receipt-route';
import type { StripeDeps } from './stripe-route';
import type { PaymentsDeps } from './payments-route';
import { makeStripeApi } from './stripe-api';
import { makeStorageAdmin, type StorageAdmin } from './storage-admin';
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

let storageAdmin: StorageAdmin | null | undefined;
/** The Storage client, or null until SUPABASE_SERVICE_ROLE_KEY is set. */
function storage(): StorageAdmin | null {
  if (storageAdmin !== undefined) return storageAdmin;
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL, key = process.env.SUPABASE_SERVICE_ROLE_KEY;
  storageAdmin = url && key ? makeStorageAdmin({ url, serviceKey: key, bucket: process.env.SUPABASE_STORAGE_BUCKET || 'media' }) : null;
  return storageAdmin;
}

export const filesDeps = (): FilesDeps => ({ pool: serverPool(), verify: verify(), storage: storage(), log });

export const cronDeps = (): CronDeps => ({
  pool: serverPool(), secret: process.env.CRON_SECRET, storage: storage(), log,
  runTick: process.env.CRON_RUN_TICK === '1',
  providers: q => {
    const p: ReturnType<typeof fromEnv> = fromEnv(process.env);
    // Phone notifications, once VAPID keys are set (npx web-push generate-vapid-keys).
    if (process.env.VAPID_PUBLIC_KEY && process.env.VAPID_PRIVATE_KEY) {
      webpush.setVapidDetails(process.env.VAPID_SUBJECT ?? 'mailto:support@swayvo.example', process.env.VAPID_PUBLIC_KEY, process.env.VAPID_PRIVATE_KEY);
      p.push = webPush((sub, payload) => webpush.sendNotification(sub, payload, { TTL: 3600 }),
        async e => ((await q(`select * from app.push_keys($1)`, [e]))[0] as { p256dh: string; auth: string } | undefined) ?? null);
    }
    return p;
  },
});

export const receiptDeps = (): ReceiptDeps => ({
  pool: serverPool(), log,
  secrets: { brevo: process.env.BREVO_WEBHOOK_SECRET, postmark: process.env.POSTMARK_WEBHOOK_SECRET, resend: process.env.RESEND_WEBHOOK_SECRET,
             twilio: process.env.TWILIO_TOKEN, twilioUrl: process.env.TWILIO_STATUS_CALLBACK_URL },
});

export const stripeDeps = (): StripeDeps => {
  const key = process.env.STRIPE_SECRET_KEY;
  return {
    pool: serverPool(), log, secrets: [process.env.STRIPE_WEBHOOK_SECRET, process.env.STRIPE_CONNECT_WEBHOOK_SECRET],
    ...(key ? { subscription: (id: string) => makeStripeApi(key).getSubscription(id) } : {}),
  };
};
export const inviteDeps = (): InviteDeps => {
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
  return {
    pool: serverPool(), verify: verify(), log,
    send: key ? supabaseInviteSender(process.env.NEXT_PUBLIC_SUPABASE_URL!, key, process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY ?? '') : null,
  };
};

export const paymentsDeps = (): PaymentsDeps => {
  const key = process.env.STRIPE_SECRET_KEY;
  const bps = Number(process.env.STRIPE_PLATFORM_FEE_BPS ?? 0);
  return { pool: serverPool(), verify: verify(), log, stripe: key ? makeStripeApi(key) : null,
           feeBps: Number.isFinite(bps) && bps >= 0 && bps <= 1000 ? bps : 0 };
};
