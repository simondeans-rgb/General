/**
 * Files in hosted mode: POST /api/files/upload/, /complete/, /download/.
 * Server only.
 *
 * The browser never talks to Storage with its own sign-in, and never gets a
 * permanent or public URL. For each request the server verifies the Supabase
 * token, asks the database AS THAT PERSON (asCaller: the same claims and role
 * as /api/db) whether they may, and only then signs a URL with the service
 * role key (storage-admin.ts):
 *
 *   upload    { resource, name, type, size, studio? }
 *             → app.file_upload_begin (0092) → { upload, url, maxBytes }
 *             the browser PUTs the bytes to `url` (one use, this key only)
 *   complete  { upload, studio? }
 *             → Storage is asked whether the object arrived, its size and
 *               type → app.file_upload_finish → { path }
 *   download  { path, studio? }
 *             → app.file_download under the caller's own row level security
 *               (media of children only with every named child's consent)
 *             → { url, expiresIn }   a 60-second signed URL
 */
import { bearer, type Verifier, type Identity } from './auth';
import { asCaller, type Q } from './caller';
import { publicError, rateLimited, type PoolLike } from './db-route';
import { validKey, type StorageAdmin } from './storage-admin';
import { MEDIA_URL_TTL_SECONDS, uploadProblem } from '../storage-limits';

export type FilesDeps = {
  pool: PoolLike;
  verify: Verifier;
  /** null when SUPABASE_SERVICE_ROLE_KEY is not set: every request is refused. */
  storage: StorageAdmin | null;
  log?: (msg: string, err?: unknown) => void;
  perMinute?: number;
};
export type FilesAction = 'upload' | 'complete' | 'download';
export type FilesRequest = { authorization: string | null; body: string; ip?: string | null };
export type FilesResponse = { status: number; json: unknown };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const GENERIC = 'Something went wrong on the server. Try again in a moment.';
const fail = (status: number, error: string): FilesResponse => ({ status, json: { error } });

export async function handleFiles(action: FilesAction, req: FilesRequest, deps: FilesDeps): Promise<FilesResponse> {
  if (!deps.storage) return fail(503, 'NOT_READY: file storage is not set up on this server yet.');
  if (req.body.length > 4096) return fail(413, 'TOO_LARGE: That is more than can be sent at once.');
  let body: Record<string, unknown>;
  try { body = JSON.parse(req.body); } catch { return fail(400, 'BAD_REQUEST: the request could not be read.'); }
  if (!body || typeof body !== 'object' || Array.isArray(body)) return fail(400, 'BAD_REQUEST: the request could not be read.');
  const studio = body.studio == null || body.studio === '' ? null : body.studio;
  if (studio !== null && (typeof studio !== 'string' || !UUID.test(studio))) return fail(400, 'BAD_REQUEST: unknown school.');

  const token = bearer(req.authorization);
  if (!token) return fail(401, 'SIGNED_OUT: sign in first.');
  const who = await deps.verify(token);
  if (!who) return fail(401, 'SIGNED_OUT: your sign-in has expired. Sign in again.');
  if (rateLimited(`files:${who.authId}`, deps.perMinute ?? 120)) {
    return fail(429, 'SLOW_DOWN: too many requests at once. Wait a moment and try again.');
  }

  try {
    if (action === 'upload') return await upload(body, who, studio, deps);
    if (action === 'complete') return await complete(body, who, studio, deps);
    return await download(body, who, studio, deps);
  } catch (e) {
    const pe = publicError(e);
    if (pe.status === 500) deps.log?.(`files ${action} failed`, e);
    return fail(pe.status, pe.status === 500 ? GENERIC : pe.message);
  }
}

async function upload(body: Record<string, unknown>, who: Identity, studio: string | null, deps: FilesDeps): Promise<FilesResponse> {
  const { resource, name, type, size } = body;
  if (typeof resource !== 'string' || !UUID.test(resource)) return fail(400, 'BAD_REQUEST: unknown material.');
  if (typeof name !== 'string' || name.length > 300 || typeof type !== 'string' || type.length > 120
      || typeof size !== 'number' || !Number.isSafeInteger(size)) return fail(400, 'BAD_REQUEST: wrong file details.');
  const refused = uploadProblem(type, size);
  if (refused) return fail(422, `${refused.code}: ${refused.message}`);

  const [row] = await asCaller(deps.pool, who, studio, 'write', (q: Q) =>
    q(`select upload_id::text, object_key, max_bytes from app.file_upload_begin($1, $2, $3, $4)`, [resource, name, type, size]));
  const key = String(row?.object_key ?? '');
  if (!row || !validKey(key)) throw new Error('file_upload_begin returned no key');
  let url: string;
  try { url = await deps.storage!.signUpload(key); }
  catch (e) { deps.log?.('storage sign upload failed', e); return fail(503, 'NOT_READY: the file store did not answer. Try again in a moment.'); }
  return { status: 200, json: { upload: row.upload_id, url, maxBytes: Number(row.max_bytes) } };
}

async function complete(body: Record<string, unknown>, who: Identity, studio: string | null, deps: FilesDeps): Promise<FilesResponse> {
  const id = body.upload;
  if (typeof id !== 'string' || !UUID.test(id)) return fail(400, 'BAD_REQUEST: unknown upload.');
  // The object this person's own upload is for. file_upload is readable only
  // by the service role, so the lookup names the account the token maps to.
  const [pending] = await asCaller(deps.pool, who, studio, 'read', (q: Q) =>
    q(`select object_key from app.file_upload_pending($1)`, [id]));
  if (!pending) return fail(422, 'NOT_FOUND: that upload was not found');
  const key = String(pending.object_key);
  const info = await deps.storage!.info(key).catch(e => { deps.log?.('storage info failed', e); return null; });
  if (!info) return fail(409, 'NOT_UPLOADED: the file did not arrive. Try again.');
  if (info.size == null) return fail(409, 'NOT_UPLOADED: the file store could not say how big the file is. Try again.');
  const [row] = await asCaller(deps.pool, who, studio, 'write', (q: Q) =>
    q(`select app.file_upload_finish($1, $2, $3) as path`, [id, info.size, info.mime]));
  return { status: 200, json: { path: row?.path } };
}

async function download(body: Record<string, unknown>, who: Identity, studio: string | null, deps: FilesDeps): Promise<FilesResponse> {
  const path = body.path;
  const key = typeof path === 'string' && path.startsWith('object:') ? path.slice(7) : null;
  if (!key || !validKey(key)) return fail(400, 'BAD_REQUEST: unknown file.');
  const [file] = await asCaller(deps.pool, who, studio, 'read', (q: Q) =>
    q(`select file_name, mime_type, shows_children from app.file_download($1)`, [key]));
  if (!file) return fail(404, 'NOT_FOUND: That file is no longer available.');
  const mime = String(file.mime_type ?? '');
  const media = /^(video|audio|image)\//.test(mime);
  // Media plays in place; a document downloads under its own name — unless
  // it shows children, which is never offered as a file.
  const downloadAs = !media && !file.shows_children ? String(file.file_name ?? '') || null : null;
  const url = await deps.storage!.signDownload(key, { ttlSeconds: MEDIA_URL_TTL_SECONDS, downloadAs });
  if (!url) return fail(503, 'NOT_READY: the file store did not answer. Try again in a moment.');
  return { status: 200, json: { url, expiresIn: MEDIA_URL_TTL_SECONDS } };
}
