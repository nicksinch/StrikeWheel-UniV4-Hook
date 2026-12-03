import type { Point } from '../chain/history'
import { fmtPct } from '../chain/math'
import type { VaultState } from '../chain/reads'

const R = 78
const C = { x: 100, y: 96 }
const arc = (t: number) => {
  const a = Math.PI * (1 - t)
  return { x: C.x + R * Math.cos(a), y: C.y - R * Math.sin(a) }
}
const arcPath = (t0: number, t1: number) => {
  const p0 = arc(t0)
  const p1 = arc(t1)
  return `M${p0.x},${p0.y} A${R},${R} 0 0 1 ${p1.x},${p1.y}`
}

export function FeeGauge({ s, points }: { s: VaultState; points: Point[] }) {
  const { min, max, base } = s.fee
  // log scale so 0.05% .. 3% reads evenly
  const t = (pips: number) => Math.min(1, Math.max(0, Math.log(pips / min) / Math.log(max / min)))
  const fees = points.map((p) => p.feePips).filter((f) => f > 0).slice(-60)
  const fMax = Math.max(...fees, base)
  const fMin = Math.min(...fees, base)
  const spark = fees
    .map((f, k) => `${k ? 'L' : 'M'}${(k / Math.max(fees.length - 1, 1)) * 200},${36 - ((f - fMin) / (fMax - fMin || 1)) * 32}`)
    .join(' ')
  const hot = s.feePips > base

  return (
    <section className="panel fee">
      <header>
        <h2>Option premium</h2>
        <span className="muted">dynamic swap fee</span>
      </header>
      <div className="gauge-row">
        <svg viewBox="0 0 200 110" className="gauge">
          <path d={arcPath(0, 1)} className="track" />
          <path d={arcPath(0, Math.max(t(s.feePips), 0.001))} className={`fill ${hot ? 'hot' : ''}`} />
          <line
            className="base-tick"
            x1={arc(t(base)).x}
            y1={arc(t(base)).y}
            x2={C.x + (R - 14) * Math.cos(Math.PI * (1 - t(base)))}
            y2={C.y - (R - 14) * Math.sin(Math.PI * (1 - t(base)))}
          />
          <text x={C.x} y={C.y - 14} textAnchor="middle" className="gauge-value">
            {fmtPct(s.feePips)}
          </text>
          <text x={arc(0).x} y={C.y + 12} textAnchor="middle" className="gauge-end">
            {fmtPct(min)}
          </text>
          <text x={arc(1).x} y={C.y + 12} textAnchor="middle" className="gauge-end">
            {fmtPct(max)}
          </text>
        </svg>
        <dl>
          <div>
            <dt>Volatility</dt>
            <dd>{s.volTicks.toLocaleString('en-US')} ticks</dd>
          </div>
          <div>
            <dt>Calm fee</dt>
            <dd>{fmtPct(base)}</dd>
          </div>
        </dl>
      </div>
      {fees.length > 1 && (
        <svg viewBox="0 0 200 40" preserveAspectRatio="none" className="spark">
          <path d={spark} />
        </svg>
      )}
    </section>
  )
}
