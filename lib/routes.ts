/**
 * Pages Vercel runs a function for on every visit, because they read a filter from
 * the address or show what people enter. Everything else is a file on the CDN.
 *
 * Next preloads a page as soon as a link to it scrolls into view. For a file that
 * is free. For these it runs a function, and usually Neon queries, for a page
 * nobody asked for: the SBR queue alone set off 40 of them per visit. Pass
 * `preload(href)` to a link's `prefetch`, or write `prefetch={false}` when the
 * address is fixed.
 */
const PER_VISIT = ['/assistance', '/contracting', '/funds-control', '/program', '/sbr'];

export const preload = (href: string): false | undefined =>
  PER_VISIT.some((p) => href === p || /^[/?#]/.test(href.slice(p.length)) && href.startsWith(p))
    ? false : undefined;
