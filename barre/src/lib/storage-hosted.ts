/**
 * Hosted file storage, as the browser sees it: the app's own server routes,
 * never Supabase Storage with the person's sign-in.
 *
 * The bucket is private and refuses everyone but the service role
 * (supabase/storage.sql). The server (lib/server/files-route.ts) asks the
 * database, as the signed-in person, whether they may add or read a file
 * (migration 0092), and only then signs a URL:
 *
 *   upload    POST /api/files/upload/   → a one-off upload URL for an
 *             unguessable key under the school's folder; the bytes go
 *             straight to Storage (PUT), never through the app's server;
 *             POST /api/files/complete/ → the server checks the object
 *             arrived, and the database records it
 *   read      POST /api/files/download/ → a URL that lives 60 seconds,
 *             minted on each Play and never stored
 *
 * Withdrawing consent for a child in a video stops new URLs at once (the
 * database says no); one already handed out lapses within a minute.
 */
import { uploadProblem, MEDIA_URL_TTL_SECONDS, MEDIA_URL_TTL_MAX } from './storage-limits';

export { MEDIA_URL_TTL_SECONDS, MEDIA_URL_TTL_MAX };
export const OBJECT_PREFIX = 'object:';

export function objectKeyFromPath(path: string): string | null {
  return path.startsWith(OBJECT_PREFIX) ? path.slice(OBJECT_PREFIX.length) : null;
}

export type HostedFilesConfig = {
  /** Where the app is served from (NEXT_PUBLIC_BASE_PATH). */
  base: string;
  /** The signed-in person's Supabase access token. */
  token: () => Promise<string | null>;
  fetch?: typeof fetch;
  /** Send the bytes to a signed upload URL; XMLHttpRequest by default, for progress. */
  put?: (url: string, file: Blob, mime: string, onProgress?: (fraction: number) => void) => Promise<void>;
};

const SERVER_ERROR = 'Something went wrong on the server. Try again in a moment.';

/** PUT with upload progress (fetch cannot report it). */
export function xhrPut(url: string, file: Blob, mime: string, onProgress?: (fraction: number) => void): Promise<void> {
  return new Promise((resolve, reject) => {
    const x = new XMLHttpRequest();
    x.open('PUT', url);
    x.setRequestHeader('content-type', mime);
    x.setRequestHeader('x-upsert', 'false');
    x.setRequestHeader('cache-control', 'private, max-age=0');
    if (onProgress) x.upload.onprogress = e => { if (e.lengthComputable) onProgress(e.loaded / e.total); };
    x.onload = () => x.status >= 200 && x.status < 300 ? resolve() : reject(new Error('The file store refused the upload. Try again.'));
    x.onerror = () => reject(new Error('The upload stopped: check the connection and try again.'));
    x.send(file);
  });
}

export function createHostedFiles(cfg: HostedFilesConfig) {
  const f = cfg.fetch ?? fetch;
  const api = (p: string) => `${cfg.base}/api/files/${p}/`;

  async function call<T>(action: 'upload' | 'complete' | 'download', body: Record<string, unknown>): Promise<T> {
    const token = await cfg.token();
    if (!token) throw new Error('SIGNED_OUT: Sign in again to use files.');
    const res = await f(api(action), {
      method: 'POST', cache: 'no-store',
      headers: { 'content-type': 'application/json', authorization: `Bearer ${token}` },
      body: JSON.stringify(body),
    });
    let out: T & { error?: string };
    try { out = await res.json(); } catch { throw new Error(SERVER_ERROR); }
    if (!res.ok) throw new Error(out.error ?? SERVER_ERROR);
    return out;
  }

  return {
    async upload(file: File, mime: string, resourceId: string, studioId: string | null,
                 onProgress?: (fraction: number) => void): Promise<string> {
      const problem = uploadProblem(mime, file.size);
      if (problem) throw new Error(`${problem.code}: ${problem.message}`);
      const { upload, url } = await call<{ upload: string; url: string }>('upload',
        { resource: resourceId, name: file.name, type: mime, size: file.size, studio: studioId });
      await (cfg.put ?? xhrPut)(url, file, mime, onProgress);
      const { path } = await call<{ path: string }>('complete', { upload, studio: studioId });
      return path;
    },

    /** A short-lived URL for a file this person may have, or null. */
    async sign(path: string, studio: string | null): Promise<string | null> {
      const key = objectKeyFromPath(path);
      if (!key) return null;
      try {
        const { url } = await call<{ url: string }>('download', { path, studio });
        return url && !url.includes('/object/public/') ? url : null;
      } catch (e) {
        if (/^NOT_FOUND/.test((e as Error).message)) return null;
        throw e;
      }
    },
  };
}
