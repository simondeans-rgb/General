/**
 * One key per opened payment form (0074, SW-003). The database records a
 * payment once per key, so a double tap, or a retry after the connection
 * dropped, cannot take the same money twice. A fresh form is a fresh key.
 */
export function newIdempotencyKey(): string {
  const c = globalThis.crypto;
  if (c && typeof c.randomUUID === 'function') return `pay-${c.randomUUID()}`;
  const bytes = new Uint8Array(16);
  if (c && typeof c.getRandomValues === 'function') c.getRandomValues(bytes);
  else for (let i = 0; i < bytes.length; i++) bytes[i] = Math.floor(Math.random() * 256);
  return `pay-${[...bytes].map(b => b.toString(16).padStart(2, '0')).join('')}`;
}
