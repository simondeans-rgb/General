/**
 * The persisted-query allowlist for hosted mode.
 *
 * In hosted mode the browser never sends SQL. It sends a hash and the bound
 * parameters; the server (src/app/api/db) runs only statements listed here.
 * This script finds every statement the app can send, two ways:
 *
 *  1. Runtime: every module under src/lib that loads in Node is imported and
 *     its exported strings (and strings inside exported objects and arrays)
 *     that are SQL statements are collected. This resolves SQL composed with
 *     helper functions (billing.ts builds INVOICES with FAMILY_LOCATIONS()).
 *  2. Static: every string and template literal in src/** that is a SQL
 *     statement is collected wherever it appears (q(...), readAs(...),
 *     useRows(...), sql= props, local constants). A template literal's ${...}
 *     parts are resolved only when they are module-level constants (or
 *     conditionals between them, or imported constants); anything else is a
 *     problem, and the build fails listing it, because the statement it makes
 *     at run time cannot be known here.
 *
 * Output: src/lib/db/allowlist.generated.ts, imported only by the server.
 *
 *   npx tsx scripts/build-query-allowlist.mts            write the file
 *   npx tsx scripts/build-query-allowlist.mts --check    fail if it is stale
 */
import ts from 'typescript';
import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync, readdirSync, statSync, existsSync } from 'node:fs';
import { join, dirname, relative } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const src = join(root, 'src');
const OUT = join(src, 'lib/db/allowlist.generated.ts');

/** The hash the client sends: sha256 of the exact text, first 16 hex digits.
 *  Same function as src/lib/db/sql-hash.ts (which uses Web Crypto). */
export const hashSql = (sql: string) => createHash('sha256').update(sql, 'utf8').digest('hex').slice(0, 16);

/** A SQL statement (not a fragment, not interface copy): lower-case statement
 *  keyword first, after any leading comments. */
export function isSqlStatement(s: string): boolean {
  const t = s.replace(/^(\s+|--[^\n]*\n|\/\*[\s\S]*?\*\/)+/, '');
  if (!/^(select|with|insert|update|delete|values|table)\s/.test(t)) return false;
  if (/^select\s+(\d|'|\*|true\b|false\b|null\b)/.test(t)) return true;
  // Interface copy that happens to start with "select " has no SQL in it.
  return /(\bfrom\b|\bapp\.|\$\d|\(|\binto\b|\bset\b|\bvalues\b|::|\bwhere\b|\bas\b)/.test(t.slice(6));
}

function walk(dir: string, out: string[] = []): string[] {
  for (const f of readdirSync(dir)) {
    const p = join(dir, f);
    if (statSync(p).isDirectory()) walk(p, out);
    else if (/\.(ts|tsx)$/.test(f) && !f.endsWith('.d.ts') && !f.endsWith('.generated.ts')
             && !p.includes('/db/migrations/') && !p.includes('/db/seed/')) out.push(p);
  }
  return out;
}

export type Built = { entries: Map<string, string>; problems: string[]; runtime: number; static: number };

export async function buildAllowlist(): Promise<Built> {
  const files = walk(src);
  const entries = new Map<string, string>();   // hash -> sql
  const problems: string[] = [];
  const add = (sql: string) => {
    const h = hashSql(sql);
    const had = entries.get(h);
    if (had !== undefined && had !== sql) throw new Error(`hash collision on ${h}`);
    entries.set(h, sql);
  };

  // ── 1. Runtime: exported values of modules that load in Node ──────────────
  const runtime = new Map<string, Record<string, unknown>>();   // file -> exports
  let runtimeCount = 0;
  for (const f of files.filter(f => f.startsWith(join(src, 'lib')) && f.endsWith('.ts'))) {
    const text = readFileSync(f, 'utf8');
    if (/^\s*['"]use client['"]/.test(text)) continue;
    try {
      const mod = await import(pathToFileURL(f).href) as Record<string, unknown>;
      runtime.set(f, mod);
      const seen = new Set<unknown>();
      const visit = (v: unknown, depth: number) => {
        if (typeof v === 'string') { if (isSqlStatement(v)) { add(v); runtimeCount++; } return; }
        if (!v || typeof v !== 'object' || depth > 3 || seen.has(v)) return;
        seen.add(v);
        for (const x of Array.isArray(v) ? v : Object.values(v)) visit(x, depth + 1);
      };
      for (const v of Object.values(mod)) visit(v, 0);
    } catch { /* needs a browser (or React); the static pass covers it */ }
  }

  // ── 2. Static: every SQL literal anywhere in src ──────────────────────────
  const cfg = ts.parseJsonConfigFileContent(ts.readConfigFile(join(root, 'tsconfig.json'), ts.sys.readFile).config, ts.sys, root);
  const program = ts.createProgram(files, { ...cfg.options, noEmit: true, incremental: false });
  const checker = program.getTypeChecker();
  const MAX = 256;

  const memo = new Map<ts.Node, string[] | null>();
  function declOf(node: ts.Node): ts.Declaration | undefined {
    let sym = checker.getSymbolAtLocation(node);
    if (sym && sym.flags & ts.SymbolFlags.Alias) sym = checker.getAliasedSymbol(sym);
    return sym?.valueDeclaration ?? sym?.declarations?.[0];
  }
  function evaluate(e: ts.Expression, stack: Set<ts.Node> = new Set()): string[] | null {
    if (memo.has(e)) return memo.get(e)!;
    if (stack.has(e)) return null;
    stack.add(e);
    const r = evalInner(e, stack);
    stack.delete(e);
    memo.set(e, r);
    return r;
  }
  function product(parts: (string[] | null)[]): string[] | null {
    let acc = [''];
    for (const p of parts) {
      if (!p) return null;
      const next: string[] = [];
      for (const a of acc) for (const b of p) next.push(a + b);
      if (next.length > MAX) return null;
      acc = next;
    }
    return acc;
  }
  function evalInner(e: ts.Expression, stack: Set<ts.Node>): string[] | null {
    if (ts.isStringLiteral(e) || ts.isNoSubstitutionTemplateLiteral(e)) return [e.text];
    if (ts.isNumericLiteral(e)) return [String(Number(e.text))];
    if (ts.isParenthesizedExpression(e) || ts.isAsExpression(e) || ts.isSatisfiesExpression(e)) return evaluate(e.expression, stack);
    if (ts.isTemplateExpression(e)) {
      const parts: (string[] | null)[] = [[e.head.text]];
      for (const s of e.templateSpans) { parts.push(evaluate(s.expression, stack)); parts.push([s.literal.text]); }
      return product(parts);
    }
    if (ts.isConditionalExpression(e)) {
      const a = evaluate(e.whenTrue, stack), b = evaluate(e.whenFalse, stack);
      return a && b ? [...new Set([...a, ...b])] : null;
    }
    if (ts.isBinaryExpression(e) && e.operatorToken.kind === ts.SyntaxKind.PlusToken)
      return product([evaluate(e.left, stack), evaluate(e.right, stack)]);
    if (ts.isIdentifier(e) || ts.isPropertyAccessExpression(e)) {
      const d = declOf(ts.isPropertyAccessExpression(e) ? e.name : e) ?? declOf(e);
      if (!d) return null;
      // A value the runtime pass already resolved (an export of a module that loads in Node).
      if (ts.isVariableDeclaration(d) && ts.isIdentifier(d.name)) {
        const mod = runtime.get(d.getSourceFile().fileName);
        const v = mod?.[d.name.text];
        if (typeof v === 'string') return [v];
        const list = d.parent;
        const isConst = ts.isVariableDeclarationList(list) && (list.flags & ts.NodeFlags.Const) !== 0;
        // Module level only: a local const could be built from anything at run time.
        const moduleLevel = ts.isVariableStatement(list.parent) && ts.isSourceFile(list.parent.parent);
        if (isConst && moduleLevel && d.initializer) return evaluate(d.initializer, stack);
      }
      if (ts.isPropertyAssignment(d)) return evaluate(d.initializer, stack);
      return null;
    }
    return null;
  }

  // Skip literals that are a ${...} part of a larger template: the whole is what runs.
  const insideTemplate = (n: ts.Node) => {
    for (let p = n.parent; p; p = p.parent) if (ts.isTemplateSpan(p)) return true;
    return false;
  };
  const staticText = (n: ts.Node): string =>
    ts.isTemplateExpression(n) ? n.head.text + n.templateSpans.map(s => ' x ' + s.literal.text).join('') : (n as ts.StringLiteral).text;

  let staticCount = 0;
  for (const sf of program.getSourceFiles()) {
    if (!sf.fileName.startsWith(src) || sf.fileName.endsWith('.generated.ts')) continue;
    if (sf.fileName.includes('/db/migrations/') || sf.fileName.includes('/db/seed/')) continue;
    // The server's own statements (who is signed in, emailing an invitation) never come from the browser.
    if (sf.fileName.includes('/lib/server/')) continue;
    const visit = (n: ts.Node) => {
      if ((ts.isStringLiteral(n) || ts.isNoSubstitutionTemplateLiteral(n) || ts.isTemplateExpression(n))
          && !insideTemplate(n) && isSqlStatement(staticText(n))) {
        const vals = evaluate(n as ts.Expression);
        if (vals) { for (const v of vals) if (isSqlStatement(v)) { add(v); staticCount++; } }
        else if (!coveredAtRuntime(n)) {
          const { line } = sf.getLineAndCharacterOfPosition(n.getStart());
          problems.push(`${relative(root, sf.fileName)}:${line + 1}  ${staticText(n).trim().slice(0, 80).replace(/\s+/g, ' ')}`);
        }
      }
      ts.forEachChild(n, visit);
    };
    visit(sf);
  }

  /** SQL the runtime pass already has: an exported const's value, or a
   *  template inside a private helper (or a constant computed at load) of a
   *  module the runtime pass loaded, so it only ever builds that module's own
   *  constants, and whose shape matches statements that pass found. */
  function coveredAtRuntime(n: ts.Node): boolean {
    const sf = n.getSourceFile();
    const mod = runtime.get(sf.fileName);
    if (!mod) return false;
    const d = n.parent;
    if (d && ts.isVariableDeclaration(d) && ts.isIdentifier(d.name) && typeof mod[d.name.text] === 'string') return true;
    let top: ts.Node = n;
    while (top.parent && !ts.isSourceFile(top.parent)) top = top.parent;
    const exported = ts.canHaveModifiers(top) && ts.getModifiers(top)?.some(m => m.kind === ts.SyntaxKind.ExportKeyword);
    const isFn = ts.isFunctionDeclaration(top) || (ts.isVariableStatement(top) && top.declarationList.declarations.some(v =>
      !!v.initializer && (ts.isArrowFunction(v.initializer) || ts.isFunctionExpression(v.initializer))));
    // An exported helper could be called from anywhere with anything.
    if (exported && isFn) return false;
    if (!(ts.isFunctionDeclaration(top) || ts.isVariableStatement(top))) return false;
    if (!ts.isTemplateExpression(n)) return false;
    const esc = (x: string) => x.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const re = new RegExp([n.head.text, ...n.templateSpans.map(s => s.literal.text)].map(esc).join('[\\s\\S]*'));
    for (const v of entries.values()) if (re.test(v)) return true;
    return false;
  }

  return { entries, problems, runtime: runtimeCount, static: staticCount };
}

export function render(entries: Map<string, string>): string {
  const sorted = [...entries.entries()].sort(([a], [b]) => a.localeCompare(b));
  return `// GENERATED by scripts/build-query-allowlist.mts — do not edit.
// Every SQL statement the app can send, by the hash the browser sends instead
// (sha256, first 16 hex digits). Hosted mode runs only these. Server only:
// imported by src/lib/server/db-route.ts, never by browser code.
export const ALLOWLIST: ReadonlyMap<string, string> = new Map<string, string>([
${sorted.map(([h, s]) => `  [${JSON.stringify(h)}, ${JSON.stringify(s)}],`).join('\n')}
]);
`;
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  const built = await buildAllowlist();
  if (built.problems.length) {
    console.error(`SQL whose text cannot be known before it runs (move it into a module-level constant, or parameterise it):\n  ${built.problems.join('\n  ')}`);
    process.exit(1);
  }
  const text = render(built.entries);
  if (process.argv.includes('--check')) {
    const have = existsSync(OUT) ? readFileSync(OUT, 'utf8') : '';
    if (have !== text) { console.error('allowlist.generated.ts is stale: run npx tsx scripts/build-query-allowlist.mts'); process.exit(1); }
    console.log(`allowlist up to date: ${built.entries.size} statements`);
  } else {
    writeFileSync(OUT, text);
    console.log(`allowlist: ${built.entries.size} statements (${built.runtime} found at runtime, ${built.static} in the source)`);
  }
}
