import { fmtT } from '@/components/format';
import type { AccountMonth } from '@/lib/execution';

const MONTHS = ['Oct', 'Nov', 'Dec', 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep'];

/**
 * Direct obligations to date at each month's end, one line per fiscal year.
 *
 * A line joins only months that follow each other. Where a month is not held the
 * line breaks, so a gap in the collection never reads as steady spending.
 */
export function MonthCurve({ months, liveYear }: { months: AccountMonth[]; liveYear: number }) {
  const pts = months.filter((m) => m.direct !== null);
  if (!pts.length) return null;
  const years = Array.from(new Set(pts.map((p) => p.fiscalYear))).sort();
  const maxY = Math.max(...pts.map((p) => p.direct as number)) * 1.06;
  const W = 900, H = 300, L = 62, R = 44, T = 12, B = 30;
  const x = (m: number) => L + ((m - 1) / 11) * (W - L - R);
  const y = (v: number) => T + (1 - v / maxY) * (H - T - B);
  const colour = (fy: number, i: number) =>
    (fy === liveYear ? 'var(--series-1)' : `rgba(148,163,184,${0.35 + i * 0.12})`);

  // Year labels sit at each line's end. Two that would overlap are moved apart.
  const labelY = new Map<number, number>();
  let floor = -Infinity;
  years.map((fy) => ({ fy, y: y(pts.filter((p) => p.fiscalYear === fy).slice(-1)[0].direct as number) + 3 }))
    .sort((a, b) => a.y - b.y)
    .forEach((l) => { floor = Math.max(l.y, floor + 11); labelY.set(l.fy, floor); });

  return (
    <div className="scroll-x">
      <svg viewBox={`0 0 ${W} ${H}`} className="w-full min-w-[640px]" role="img"
           aria-label={`Direct obligations to date by month, FY${years[0]} to FY${years[years.length - 1]}`}>
        {[0.25, 0.5, 0.75, 1].map((f) => (
          <g key={f}>
            <line x1={L} x2={W - R} y1={y(maxY * f)} y2={y(maxY * f)} stroke="currentColor"
                  className="text-navy-800" strokeWidth="1" />
            <text x={L - 8} y={y(maxY * f) + 4} textAnchor="end"
                  className="fill-navy-500 text-[10px] tnum">{fmtT(maxY * f)}</text>
          </g>
        ))}
        {MONTHS.map((label, i) => (
          <text key={label} x={x(i + 1)} y={H - B + 16} textAnchor="middle"
                className="fill-navy-500 text-[10px]">{label}</text>
        ))}
        {years.map((fy, i) => {
          const ps = pts.filter((p) => p.fiscalYear === fy);
          const last = ps[ps.length - 1];
          const path = ps.map((p, j) =>
            `${j && ps[j - 1].fiscalMonth === p.fiscalMonth - 1 ? 'L' : 'M'}`
            + `${x(p.fiscalMonth).toFixed(1)},${y(p.direct as number).toFixed(1)}`).join(' ');
          return (
            <g key={fy}>
              <path d={path} fill="none" stroke={colour(fy, i)} strokeWidth={fy === liveYear ? 2.6 : 1.5} />
              {ps.map((p) => (
                <circle key={p.fiscalMonth} cx={x(p.fiscalMonth)} cy={y(p.direct as number)}
                        r={fy === liveYear ? 3.5 : 2.5} fill={colour(fy, i)}>
                  <title>{`FY${fy} to ${p.monthEnd}: ${fmtT(p.direct as number)} direct`}</title>
                </circle>
              ))}
              <text x={x(last.fiscalMonth) + 8} y={labelY.get(fy)}
                    className={`text-[10px] tnum ${fy === liveYear ? 'fill-accent-400' : 'fill-navy-500'}`}>
                FY{String(fy).slice(2)}
              </text>
            </g>
          );
        })}
      </svg>
    </div>
  );
}
