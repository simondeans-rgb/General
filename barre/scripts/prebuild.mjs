/* Before `next build`, by mode (NEXT_PUBLIC_DATA_MODE):
     demo    copy the in-browser database engine into public/ (copy-pglite.mjs)
     hosted  no engine (the browser never downloads it); rebuild the list of
             statements the server will run (build-query-allowlist.mts)      */
import { execFileSync } from 'node:child_process';
import { rmSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const run = (cmd, args) => execFileSync(cmd, args, { cwd: root, stdio: 'inherit' });

if (process.env.NEXT_PUBLIC_DATA_MODE === 'hosted') {
  rmSync(join(root, 'public/pglite'), { recursive: true, force: true });
  run('npx', ['tsx', 'scripts/build-query-allowlist.mts']);
} else {
  run('node', ['scripts/copy-pglite.mjs']);
}
