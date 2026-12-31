/** @type {import('next').NextConfig} */
// No remote image hosts are configured: the site imports next/image nowhere, and
// a wildcard remotePatterns entry turns the optimizer into an open proxy.
const HOURLY = [{ key: 'Vercel-CDN-Cache-Control', value: 's-maxage=3600' }];
const nextConfig = {
  poweredByHeader: false,
  // A build opens one database pool per worker and Next starts a worker per core,
  // so the Mac Studio's core count alone could exhaust the small Neon compute.
  experimental: { cpus: 4 },
  async headers() {
    return [{
      source: '/:path*',
      headers: [
        { key: 'X-Content-Type-Options', value: 'nosniff' },
        { key: 'Referrer-Policy', value: 'strict-origin-when-cross-origin' },
        { key: 'X-Frame-Options', value: 'SAMEORIGIN' },
      ],
    },
    // Read from the database on request, and it only changes when a load does.
    // Vercel keeps each address for an hour and drops them all on a deploy. It
    // does not keep errors. /sbr and /api/sbr are left out: people edit cases.
    { source: '/:page(assistance|contracting|funds-control|program)', headers: HOURLY },
    { source: '/api/exec/:path*', headers: HOURLY },
    { source: '/api/pb/:path*', headers: HOURLY }];
  },
};
module.exports = nextConfig;
