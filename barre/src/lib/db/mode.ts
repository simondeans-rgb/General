/**
 * Which runtime this build is.
 *
 *   demo    (the default) a static export; the database is PGlite in the
 *           browser and sign-in is choosing a seeded person
 *   hosted  a server deployment; the browser sends known statements (by hash)
 *           to /api/db, and people sign in with Supabase Auth
 *
 * Set at build time with NEXT_PUBLIC_DATA_MODE.
 */
export const DATA_MODE: 'demo' | 'hosted' = process.env.NEXT_PUBLIC_DATA_MODE === 'hosted' ? 'hosted' : 'demo';
export const HOSTED = DATA_MODE === 'hosted';
