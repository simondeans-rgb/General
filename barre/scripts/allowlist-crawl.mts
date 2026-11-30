/**
 * Completeness check for the hosted allowlist: every SQL statement the demo
 * actually runs must be in src/lib/db/allowlist.generated.ts, or hosted mode
 * would refuse it.
 *
 * Opens every role's main screens in the demo (the route list of
 * scripts/a11y.mts, plus a few records each list links to), clicks every tab,
 * and collects each statement the in-browser database ran — reads and the
 * statements inside writes — from globalThis.__barreQueryLog (lib/db/client.ts).
 * Fails listing any statement the allowlist does not have.
 *
 *   NEXT_PUBLIC_BASE_PATH=/General npm run build           (the demo's static export, in out/)
 *   NODE_PATH=/opt/node-tools/node_modules npx tsx scripts/allowlist-crawl.mts --serve out --base /General
 *   BASE_URL=http://localhost:3000 … scripts/allowlist-crawl.mts   (a running demo instead)
 */
import { createServer } from 'node:http';
import { readFileSync, existsSync, statSync } from 'node:fs';
import { createRequire } from 'node:module';
import { join, extname, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { uid, NS, OTHER_STUDIOS } from '../src/lib/db/seed/data';
import { ALLOWLIST } from '../src/lib/db/allowlist.generated';
import { hashSql } from './build-query-allowlist.mts';

const require = createRequire(import.meta.url);
const { chromium } = require('playwright');
const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const arg = (n: string) => { const i = process.argv.indexOf(n); return i >= 0 ? process.argv[i + 1] : undefined; };

// ── A static server for the export (so no other tool is needed) ────────────
let BASE = process.env.BASE_URL ?? 'http://localhost:3000';
let server: ReturnType<typeof createServer> | null = null;
const serveDir = arg('--serve');
if (serveDir) {
  const dir = join(root, serveDir);
  const prefix = arg('--base') ?? '';
  const TYPES: Record<string, string> = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.json': 'application/json',
    '.svg': 'image/svg+xml', '.png': 'image/png', '.wasm': 'application/wasm', '.txt': 'text/plain', '.woff2': 'font/woff2',
    '.webmanifest': 'application/manifest+json', '.gz': 'application/gzip', '.data': 'application/octet-stream' };
  server = createServer((req, res) => {
    let p = decodeURIComponent((req.url ?? '/').split('?')[0]!);
    if (prefix && p.startsWith(prefix)) p = p.slice(prefix.length) || '/';
    let f = join(dir, p);
    if (existsSync(f) && statSync(f).isDirectory()) f = join(f, 'index.html');
    if (!existsSync(f)) { res.writeHead(404); res.end(); return; }
    res.writeHead(200, { 'content-type': TYPES[extname(f)] ?? 'application/octet-stream' });
    res.end(readFileSync(f));
  });
  await new Promise<void>(r => server!.listen(3711, '127.0.0.1', r));
  BASE = `http://127.0.0.1:3711${prefix}`;
}

// The same people and screens as the accessibility check (scripts/a11y.mts).
const ROUTES: [number | null, string, string, string[], string?][] = [
  [null, '', '', ['/', '/welcome', '/join?school=northstar', '/start']],
  [1, 'owner', 'Freya', ['/today', '/schedule', '/classes', '/events', '/people', '/enrolment', '/inbox', '/requests', '/billing',
                         '/reports', '/studio', '/safeguarding', '/account', '/onboarding', '/exams', '/reenrolment', '/summary']],
  [2, 'teacher', 'Marcus', ['/teach', '/teach/students', '/teach/messages', '/teach/material', '/teach/reports', '/teach/feedback']],
  [5, 'admin', 'Nadia', ['/today', '/people', '/billing', '/studio#money']],
  [40, 'student', 'Amir', ['/learn', '/learn/timetable', '/learn/library', '/learn/feedback', '/learn/events']],
  [190, 'platform', 'Jordan Ellis', ['/platform', '/platform/plans', '/platform/pilot']],
  [11, 'guardian', 'Hannah', ['/family', '/family/schedule', '/family/messages', '/family/payments', '/family/children', '/family/events']],
  [3, 'teacher', 'Priya', ['/teach', '/teach/students', '/teach/messages'], OTHER_STUDIOS.kestrel],
];

type Logged = { sql: string; kind?: string; role: string | null };
const seen = new Map<string, { sql: string; where: string }>();
const browser = await chromium.launch();
const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } });
const page = await ctx.newPage();
if (process.argv.includes('--debug')) page.on('response', (r: any) => { if (r.status() >= 400) console.log('HTTP', r.status(), r.url()); });
await page.addInitScript(() => { (globalThis as { __barreQueryLog?: unknown[] }).__barreQueryLog = []; });

const settle = async () => {
  // The demo's loader (components/app/database-gate.tsx) until the database is open.
  await page.waitForFunction(() => !/Downloading the database engine|Starting the database|Creating the tables|Adding the sample school|Setting up (Northstar|a real)/
    .test(document.body.innerText) && !document.querySelector('[aria-label="Opening"]'), null, { timeout: 240_000 })
    .catch(() => console.log(`\nstill loading: ${page.url()}`));
  await page.waitForLoadState('networkidle').catch(() => undefined);
  await page.waitForTimeout(900);
};
const harvest = async (where: string) => {
  const log: Logged[] = await page.evaluate(() => {
    const g = globalThis as { __barreQueryLog?: Logged[] };
    const l = g.__barreQueryLog ?? []; g.__barreQueryLog = []; return l;
  });
  if (process.argv.includes('--debug')) console.log(`\n${where}: ${log.length} statements; ${(await page.evaluate(() => document.body.innerText)).slice(0, 160).replace(/\s+/g, ' ')}`);
  for (const e of log) if (!seen.has(e.sql)) seen.set(e.sql, { sql: e.sql, where });
};

let pages = 0;
for (const [n, role, name, paths, studio] of ROUTES) {
  await page.goto(BASE + '/');
  await page.evaluate(([k, v]: string[]) => v ? localStorage.setItem(k, v) : localStorage.removeItem(k),
    ['barre.session.v1', n ? JSON.stringify({ userId: uid(NS.user, n), role, name, ...(studio ? { studio } : {}) }) : '']);
  for (const path of paths) {
    const where = `${role || 'public'} ${path}`;
    await page.goto(BASE + path); await settle(); pages++;
    // Every tab on the screen.
    const tabs = await page.locator('[role=tab]').all();
    for (const t of tabs.slice(0, 12)) { await t.click({ timeout: 2000 }).catch(() => undefined); await page.waitForTimeout(500); }
    await harvest(where);
    // A few of the records the screen links to (?id=…, ?session=…).
    const links: string[] = await page.$$eval('a[href*="?"]', (as: HTMLAnchorElement[]) =>
      [...new Set(as.map(a => a.href).filter(h => h.startsWith(location.origin) && /[?&](id|session|family|student|class|thread|event)=/.test(h)))].slice(0, 3));
    for (const href of links) {
      await page.goto(href); await settle(); pages++;
      await harvest(`${where} → ${href.replace(BASE, '')}`);
    }
    process.stdout.write('.');
  }
}
await browser.close();
server?.close();

const missing = [...seen.values()].filter(e => !ALLOWLIST.has(hashSql(e.sql)));
console.log(`\n${pages} screens, ${seen.size} distinct statements run, ${seen.size - missing.length} in the allowlist (${ALLOWLIST.size} listed)`);
for (const m of missing) console.log(`MISSING  ${m.where}\n         ${m.sql.trim().slice(0, 160).replace(/\s+/g, ' ')}`);
process.exit(missing.length ? 1 : 0);
