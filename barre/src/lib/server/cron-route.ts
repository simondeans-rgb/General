/**
 * The every-minute worker as a server route: POST (or GET) /api/cron/deliver/.
 * Server only.
 *
 * Called by pg_cron through pg_net inside Supabase (migration 0091,
 * app.cron_deliver) — so it runs every minute on any Vercel plan — or by
 * Vercel Cron instead. Either way it must carry the shared secret:
 *
 *   Authorization: Bearer <CRON_SECRET>
 *
 * (Vercel Cron sends exactly that header when CRON_SECRET is set.) Without a
 * secret configured on the server the route refuses everything. Each run:
 *
 *   1. app.tick(), only when CRON_RUN_TICK=1 (with pg_cron, the database
 *      already runs it every minute itself: swayvo-tick)
 *   2. drains the email/text/push queue as scripts/deliver.mts does: claims
 *      up to 50 at a time (a message is claimed by one worker only, so two
 *      overlapping runs never send it twice), sends, records the result —
 *      until the queue is empty or the time budget is spent
 *   3. deletes objects queued for deletion (retention, replaced files,
 *      uploads never finished) from the private bucket
 */
import { createHash, timingSafeEqual } from 'node:crypto';
import { bearer } from './auth';
import { withService, type Q } from './caller';
import type { PoolLike } from './db-route';
import type { StorageAdmin } from './storage-admin';
import { deliverBatch, type Provider } from '../delivery/providers';

/** The sending domain only (never the whole setting), so a scheduler run shows which sender is live. */
export function fromDomain(v?: string): string | null {
  const m = /@([^>\s]+)>?\s*$/.exec(v ?? '');
  return m ? m[1]!.toLowerCase() : null;
}

export type Providers = { email: Provider; sms: Provider; push?: Provider };

export type CronDeps = {
  pool: PoolLike;
  /** CRON_SECRET. Unset or short: the route refuses every call. */
  secret: string | undefined;
  providers: (q: Q) => Providers;
  storage: StorageAdmin | null;
  runTick: boolean;
  /** How long to keep draining, ms (default 25 s: well inside a minute). */
  budgetMs?: number;
  log?: (msg: string, err?: unknown) => void;
};

const digest = (s: string) => createHash('sha256').update(s).digest();
/** Constant-time comparison of a presented secret with the configured one. */
export function secretMatches(presented: string | null | undefined, secret: string | undefined): boolean {
  if (!presented || !secret || secret.length < 32) return false;
  return timingSafeEqual(digest(presented), digest(secret));
}

export async function handleCron(authorization: string | null, deps: CronDeps): Promise<{ status: number; json: unknown }> {
  if (!deps.secret) return { status: 503, json: { error: 'NOT_READY: CRON_SECRET is not set on this server.' } };
  if (deps.secret.length < 32) return { status: 503, json: { error: `NOT_READY: CRON_SECRET on this server is too short (${deps.secret.length} characters; it needs at least 32).` } };
  if (!secretMatches(bearer(authorization), deps.secret)) return { status: 401, json: { error: 'FORBIDDEN' } };

  const started = Date.now();
  const budget = deps.budgetMs ?? 25_000;
  try {
    return await withService(deps.pool, async q => {
      let tick: unknown = null;
      if (deps.runTick) {
        try { tick = (await q(`select app.tick() as tick`))[0]?.tick ?? null; }
        catch (e) { deps.log?.('tick failed', e); tick = { error: true }; }
      }

      const providers = deps.providers(q);
      const delivery = { claimed: 0, sent: 0, failed: 0 };
      for (let i = 0; i < 40 && Date.now() - started < budget; i++) {
        const r = await deliverBatch(q, providers);
        delivery.claimed += r.claimed; delivery.sent += r.sent; delivery.failed += r.failed;
        if (r.claimed === 0) break;
      }

      const media = { claimed: 0, deleted: 0 };
      if (deps.storage && Date.now() - started < budget) {
        try {
          const due = await q(`select id::text, object_key from app.claim_media_deletions(100)`);
          media.claimed = due.length;
          if (due.length) {
            const gone = new Set(await deps.storage.remove(due.map(d => String(d.object_key))));
            const ids = due.filter(d => gone.has(String(d.object_key))).map(d => String(d.id));
            if (ids.length) media.deleted = Number((await q(`select app.media_deleted($1::uuid[]) as n`, [ids]))[0]?.n ?? 0);
          }
        } catch (e) { deps.log?.('media sweep failed', e); }
      }

      return { status: 200, json: { ok: true, tick, delivery: { ...delivery, email: providers.email.name, sms: providers.sms.name, from: fromDomain(process.env.DELIVERY_FROM) },
                                    media, ms: Date.now() - started } };
    });
  } catch (e) {
    deps.log?.('cron run failed', e);
    return { status: 500, json: { error: 'Something went wrong on the server.' } };
  }
}
