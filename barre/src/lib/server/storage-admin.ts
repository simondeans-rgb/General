/**
 * Supabase Storage, as the server sees it. Server only.
 *
 * The bucket is private and its policies deny everyone but the service role
 * (supabase/storage.sql), so the browser can neither list, read nor write it
 * with its own sign-in. Everything goes through URLs this file signs with
 * the service role key (SUPABASE_SERVICE_ROLE_KEY) — and the routes that call
 * it do so only after the database has said yes to the signed-in person
 * (lib/server/files-route.ts, migration 0092).
 *
 * Written against the Storage REST API, so it needs no extra dependency:
 *
 *   POST   /storage/v1/object/upload/sign/<bucket>/<key>   one-off upload URL
 *   POST   /storage/v1/object/sign/<bucket>/<key>          download URL, expiresIn seconds
 *   GET    /storage/v1/object/info/<bucket>/<key>          is it there, its size and type
 *   DELETE /storage/v1/object/<bucket>   { prefixes }      delete objects
 *
 * Rules kept here: never an /object/public/ URL, never a download link that
 * lives longer than MEDIA_URL_TTL_MAX, never a key outside <school>/….
 */
import { MEDIA_URL_TTL_SECONDS, MEDIA_URL_TTL_MAX } from '../storage-limits';

export type StorageAdminConfig = {
  /** https://<project>.supabase.co */
  url: string;
  /** The service role (secret) key. Server only, never logged. */
  serviceKey: string;
  /** A PRIVATE bucket. */
  bucket: string;
  fetch?: typeof fetch;
};

export type ObjectInfo = { size: number | null; mime: string | null };

export type StorageAdmin = {
  /** A URL the browser PUTs the bytes to, once. */
  signUpload(key: string): Promise<string>;
  /** A URL that reads the object for ttl seconds (at most MEDIA_URL_TTL_MAX). */
  signDownload(key: string, opt?: { ttlSeconds?: number; downloadAs?: string | null }): Promise<string | null>;
  /** The object's size and type as Storage holds them, or null if it is not there. */
  info(key: string): Promise<ObjectInfo | null>;
  /** Delete objects; returns the keys Storage confirmed (or that were already gone). */
  remove(keys: string[]): Promise<string[]>;
};

const KEY = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/[0-9a-f-]{36}\/[0-9a-f-]{36}\.[a-z0-9]{1,8}$/;
/** Only keys the database makes (0092): <school uuid>/<resource uuid>/<random uuid>.<ext>. */
export const validKey = (key: string) => KEY.test(key);
const encodeKey = (key: string) => key.split('/').map(encodeURIComponent).join('/');

export function makeStorageAdmin(cfg: StorageAdminConfig): StorageAdmin {
  const f = cfg.fetch ?? fetch;
  const base = `${cfg.url.replace(/\/+$/, '')}/storage/v1`;
  const bucket = encodeURIComponent(cfg.bucket);
  const headers = (extra: Record<string, string> = {}) =>
    ({ apikey: cfg.serviceKey, authorization: `Bearer ${cfg.serviceKey}`, ...extra });
  const absolute = (rel: string) => rel.startsWith('http') ? rel : `${base}${rel.startsWith('/') ? '' : '/'}${rel}`;
  const guard = (key: string) => { if (!validKey(key)) throw new Error('not a key this app made'); };

  return {
    async signUpload(key) {
      guard(key);
      const res = await f(`${base}/object/upload/sign/${bucket}/${encodeKey(key)}`, {
        method: 'POST', headers: headers({ 'content-type': 'application/json', 'x-upsert': 'false' }), body: '{}',
        signal: AbortSignal.timeout(10_000),
      });
      if (!res.ok) throw new Error(`storage refused to sign an upload (${res.status})`);
      const json = await res.json() as { url?: string; signedURL?: string };
      const rel = json.url ?? json.signedURL;
      if (!rel || !/[?&]token=/.test(rel) || rel.includes('/object/public/')) throw new Error('storage gave no upload URL');
      return absolute(rel);
    },

    async signDownload(key, opt = {}) {
      guard(key);
      const ttl = Math.max(1, Math.min(opt.ttlSeconds ?? MEDIA_URL_TTL_SECONDS, MEDIA_URL_TTL_MAX));
      const res = await f(`${base}/object/sign/${bucket}/${encodeKey(key)}`, {
        method: 'POST', headers: headers({ 'content-type': 'application/json' }), body: JSON.stringify({ expiresIn: ttl }),
        signal: AbortSignal.timeout(10_000),
      });
      if (!res.ok) return null;
      const json = await res.json() as { signedURL?: string; signedUrl?: string };
      const rel = json.signedURL ?? json.signedUrl;
      if (!rel || !/[?&]token=/.test(rel) || rel.includes('/object/public/')) return null;
      const url = absolute(rel);
      return opt.downloadAs ? `${url}&download=${encodeURIComponent(opt.downloadAs)}` : url;
    },

    async info(key) {
      guard(key);
      const res = await f(`${base}/object/info/${bucket}/${encodeKey(key)}`, { headers: headers(), signal: AbortSignal.timeout(10_000) });
      if (!res.ok) return null;
      const j = await res.json() as Record<string, any>;
      const size = Number(j.size ?? j.metadata?.size ?? j.metadata?.contentLength);
      const mime = j.content_type ?? j.contentType ?? j.metadata?.mimetype ?? null;
      return { size: Number.isFinite(size) && size > 0 ? size : null, mime: typeof mime === 'string' ? mime.split(';')[0]!.trim() : null };
    },

    async remove(keys) {
      const ok = keys.filter(validKey);
      if (!ok.length) return [];
      const res = await f(`${base}/object/${bucket}`, {
        method: 'DELETE', headers: headers({ 'content-type': 'application/json' }), body: JSON.stringify({ prefixes: ok }),
        signal: AbortSignal.timeout(20_000),
      });
      if (!res.ok) return [];
      // Storage lists what it deleted; a key it does not list was not there,
      // which for a deletion is done too.
      return ok;
    },
  };
}
