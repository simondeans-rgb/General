/* Where to go after signing in (hosted): an invitation link asks for a
   sign-in first, and a magic link comes back to /signin, so the page to
   return to is kept for this tab. Only paths inside the app. */
const KEY = 'swayvo.next';
export function rememberNext(path: string) {
  try { if (path.startsWith('/') && !path.startsWith('//')) sessionStorage.setItem(KEY, path); } catch { /* not kept */ }
}
export function takeNext(): string | null {
  try {
    const v = sessionStorage.getItem(KEY);
    sessionStorage.removeItem(KEY);
    return v && v.startsWith('/') && !v.startsWith('//') ? v : null;
  } catch { return null; }
}
/** The page to return to, left in place (an emailed link carries it in its own URL). */
export function peekNext(): string | null {
  try {
    const v = sessionStorage.getItem(KEY);
    return v && v.startsWith('/') && !v.startsWith('//') ? v : null;
  } catch { return null; }
}
