import type { MetadataRoute } from 'next';
const ROUTES = ['', '/execution', '/program', '/traceability', '/linkage', '/jbook', '/reconciliation', '/funds-control', '/contracting',
  '/assistance', '/budget', '/audit', '/nfr', '/sbr', '/ppbe', '/congressional', '/sources', '/raw-data', '/definitions',
  '/controls', '/regulation'];
export default function sitemap(): MetadataRoute.Sitemap {
  const site = process.env.NEXT_PUBLIC_SITE_URL || 'https://datamatter.vercel.app';
  // Built once per deployment, and the site only changes when refresh.sh loads
  // (monthly). "daily" invited crawlers to come back far more often than that.
  const built = new Date();
  return ROUTES.map((r) => ({ url: `${site}${r}`, lastModified: built,
    changeFrequency: 'monthly' as const, priority: r === '' ? 1 : 0.7 }));
}
