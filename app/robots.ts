import type { MetadataRoute } from 'next';
export default function robots(): MetadataRoute.Robots {
  const site = process.env.NEXT_PUBLIC_SITE_URL || 'https://datamatter.vercel.app';
  // Every URL below renders per request and queries Neon. /program alone has
  // unbounded filter, sort, page and line/code/system combinations, and
  // crawlers walking them kept the database awake around the clock until the
  // Neon compute quota ran out (2026-11-28). The bare pages stay crawlable.
  return {
    rules: [{
      userAgent: '*',
      allow: '/',
      disallow: [
        '/api/',
        '/ask',
        '/program?',
        '/sbr/',
        '/sbr?',
        '/assistance?',
        '/contracting?',
        '/funds-control?',
        '/jbook?',
      ],
    }],
    sitemap: `${site}/sitemap.xml`,
  };
}
