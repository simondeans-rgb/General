/**
 * The name a statement goes by in hosted mode: sha256 of its exact text,
 * first 16 hex digits. The browser sends this instead of the SQL; the server
 * looks it up in the allowlist (scripts/build-query-allowlist.mts computes
 * the same hash with Node's crypto).
 */
const cache = new Map<string, Promise<string>>();

export function sqlHash(sql: string): Promise<string> {
  let h = cache.get(sql);
  if (!h) {
    h = crypto.subtle.digest('SHA-256', new TextEncoder().encode(sql)).then(buf =>
      Array.from(new Uint8Array(buf).slice(0, 8), b => b.toString(16).padStart(2, '0')).join(''));
    cache.set(sql, h);
  }
  return h;
}
