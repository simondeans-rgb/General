/**
 * What may be uploaded in hosted mode, and for how long a file link lives.
 * Shared by the upload form (to say so before anyone waits for an upload),
 * the server routes, and the bucket set-up (supabase/storage.sql). The
 * database has the same numbers (migration 0092, app.upload_max_bytes and
 * app.upload_types) and is what actually decides; tests/hosted-files.test.ts
 * keeps the two in step.
 */

/** 50 MB: the free Supabase plan's per-file ceiling. */
export const HOSTED_UPLOAD_MAX_BYTES = 50 * 1024 * 1024;

export const HOSTED_UPLOAD_TYPES = [
  'video/mp4', 'video/quicktime', 'video/webm', 'video/x-m4v',
  'audio/mpeg', 'audio/mp4', 'audio/x-m4a', 'audio/wav', 'audio/x-wav', 'audio/aac', 'audio/webm',
  'image/jpeg', 'image/png', 'image/webp',
  'application/pdf', 'application/msword',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
] as const;

/** For the file picker. */
export const HOSTED_UPLOAD_ACCEPT = 'video/mp4,video/quicktime,video/webm,.m4v,audio/*,image/jpeg,image/png,image/webp,.pdf,.doc,.docx';

/** How long a signed download link lives. Long enough to start playback. */
export const MEDIA_URL_TTL_SECONDS = 60;
/** Never sign for longer than this, whatever the caller asks. */
export const MEDIA_URL_TTL_MAX = 300;

/** Why a file cannot be uploaded, or null. The same rules the database applies. */
export function uploadProblem(mime: string, size: number): { code: 'UNSUPPORTED' | 'INVALID' | 'TOO_LARGE'; message: string } | null {
  if (!(HOSTED_UPLOAD_TYPES as readonly string[]).includes(mime)) {
    return { code: 'UNSUPPORTED', message: 'That kind of file cannot be uploaded. Use a video (MP4, MOV, WebM), music (MP3, M4A, WAV), a photo (JPEG, PNG, WebP), a PDF or a Word document.' };
  }
  if (!(size > 0)) return { code: 'INVALID', message: 'That file is empty.' };
  if (size > HOSTED_UPLOAD_MAX_BYTES) return { code: 'TOO_LARGE', message: `That file is over the ${HOSTED_UPLOAD_MAX_BYTES / 1048576} MB limit.` };
  return null;
}
