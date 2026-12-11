import type { NextConfig } from 'next';

/* Two builds from one codebase (src/lib/db/mode.ts):

   demo    (default) the static export published under a sub-path on GitHub
           Pages: the database runs in the browser, sign-in is choosing a
           seeded person.
   hosted  NEXT_PUBLIC_DATA_MODE=hosted: a server deployment (Vercel). Route
           handlers serve /api/db and /api/me, and people sign in with
           Supabase Auth. See docs/ARCHITECTURE.md, "Hosted mode".

   The server routes are files named route.hosted.ts. Only the hosted build
   counts `.hosted.ts` as a page extension, so the static export never sees
   them (a POST route cannot be exported) and the demo is exactly as before. */
const hosted = process.env.NEXT_PUBLIC_DATA_MODE === 'hosted';
const basePath = process.env.NEXT_PUBLIC_BASE_PATH ?? '';

const config: NextConfig = {
  ...(hosted ? {} : { output: 'export' as const }),
  pageExtensions: hosted ? ['hosted.ts', 'tsx', 'ts', 'jsx', 'js'] : ['tsx', 'ts', 'jsx', 'js'],
  basePath,
  assetPrefix: basePath || undefined,
  images: { unoptimized: true },
  trailingSlash: true,
  reactStrictMode: true,
  typedRoutes: false,
  // Dev-only: Next 16 blocks dev asset requests from origins it does not
  // recognise, and the headless browser used for testing hits 127.0.0.1.
  allowedDevOrigins: ['127.0.0.1', 'localhost'],
  // The hosted server runs under these headers; the static export cannot set any.
  ...(hosted ? {
    poweredByHeader: false,
    // On swayvo.co.uk the front page is the landing page. A vercel.json rewrite
    // runs only after Next's own "/" page has matched, so it must be here, as a
    // beforeFiles rewrite. vercel.json sends every other page on that host to
    // app.swayvo.co.uk.
    async rewrites() {
      return {
        beforeFiles: [{ source: '/', has: [{ type: 'host' as const, value: 'swayvo.co.uk' }], destination: '/welcome/' }],
        afterFiles: [],
        fallback: [],
      };
    },
    async headers() {
      return [{
        source: '/:path*',
        headers: [
          { key: 'X-Content-Type-Options', value: 'nosniff' },
          { key: 'Referrer-Policy', value: 'strict-origin-when-cross-origin' },
          { key: 'X-Frame-Options', value: 'DENY' },
          { key: 'Permissions-Policy', value: 'camera=(), microphone=(), geolocation=()' },
        ],
      }];
    },
  } : {}),
};

export default config;
