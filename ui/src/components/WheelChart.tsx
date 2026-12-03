import type { Point } from '../chain/history'
import { fmtUsd, tickToPrice } from '../chain/math'
import type { VaultState } from '../chain/reads'
import { useSize } from './useSize'

const MAX_POINTS = 120
const PAD = { l: 64, r: 132, t: 24, b: 28 }

type Props = { points: Point[]; current: Pick<VaultState, 'tick' | 'price' | 'mode' | 'tickLower' | 'tickUpper'> }

export function WheelChart({ points, current }: Props) {
  const [ref, { w, h }] = useSize<HTMLDivElement>({ w: 1000, h: 520 })
  const pts = points.slice(-MAX_POINTS)

  // y-domain: every price and band edge on screen, ±8%
  const prices = [current.price, tickToPrice(current.tickLower), tickToPrice(current.tickUpper)]
  for (const p of pts) prices.push(p.price, tickToPrice(p.tickLower), tickToPrice(p.tickUpper))
  const lo = Math.min(...prices) * 0.92
  const hi = Math.max(...prices) * 1.08
  const innerW = w - PAD.l - PAD.r
  const innerH = h - PAD.t - PAD.b
  const y = (price: number) => PAD.t + innerH * (1 - (Math.log(price) - Math.log(lo)) / (Math.log(hi) - Math.log(lo)))
  const n = Math.max(pts.length, 2)
  const nowX = PAD.l + innerW
  const x = (k: number) => PAD.l + (innerW * k) / (n - 1)

  const linePath = pts.map((p, k) => `${k ? 'L' : 'M'}${x(k).toFixed(1)},${y(p.price).toFixed(1)}`).join(' ')
  const lastX = pts.length ? x(pts.length - 1) : PAD.l
  const bandTop = y(tickToPrice(current.tickUpper))
  const bandBottom = y(tickToPrice(current.tickLower))
  const mode = current.mode.toLowerCase()
  const ticks = niceTicks(lo, hi, 5)

  return (
    <div className="chart" ref={ref}>
      <svg width={w} height={h} role="img" aria-label="Price and the vault's option range over time">
        <defs>
          <linearGradient id="fade-put" x1="0" x2="1">
            <stop offset="0" stopColor="var(--put)" stopOpacity="0.04" />
            <stop offset="1" stopColor="var(--put)" stopOpacity="0.22" />
          </linearGradient>
          <linearGradient id="fade-call" x1="0" x2="1">
            <stop offset="0" stopColor="var(--call)" stopOpacity="0.04" />
            <stop offset="1" stopColor="var(--call)" stopOpacity="0.22" />
          </linearGradient>
          <filter id="glow" x="-20%" y="-20%" width="140%" height="140%">
            <feGaussianBlur stdDeviation="3" result="b" />
            <feMerge>
              <feMergeNode in="b" />
              <feMergeNode in="SourceGraphic" />
            </feMerge>
          </filter>
        </defs>

        {ticks.map((t) => (
          <g key={t} className="grid">
            <line x1={PAD.l} x2={nowX} y1={y(t)} y2={y(t)} />
            <text x={PAD.l - 10} y={y(t)} dy="0.32em" textAnchor="end">
              {fmtUsd(t, 0)}
            </text>
          </g>
        ))}

        {/* past ranges: one segment per step, coloured by the mode at that time */}
        {pts.slice(0, -1).map((p, k) => (
          <rect
            key={`seg-${p.i}`}
            className={`seg ${p.mode.toLowerCase()}`}
            x={x(k)}
            width={x(k + 1) - x(k) + 0.5}
            y={y(tickToPrice(p.tickUpper))}
            height={y(tickToPrice(p.tickLower)) - y(tickToPrice(p.tickUpper))}
          />
        ))}

        {/* the live range, extended into the "now" zone on the right; re-keyed so a new range animates in */}
        <g key={`${current.mode}${current.tickLower}:${current.tickUpper}`}>
        <rect
          data-testid="band"
          className={`band ${mode}`}
          x={lastX}
          width={w - PAD.r / 2 - lastX}
          y={bandTop}
          height={Math.max(bandBottom - bandTop, 2)}
          rx="4"
        />
        <line className={`strike ${mode}`} x1={lastX} x2={w - PAD.r / 2} y1={bandTop} y2={bandTop} />
        <line className={`strike ${mode}`} x1={lastX} x2={w - PAD.r / 2} y1={bandBottom} y2={bandBottom} />
        <text className={`strike-label ${mode}`} x={w - PAD.r / 2 + 6} y={bandTop} dy="0.32em">
          {fmtUsd(tickToPrice(current.tickUpper), 0)}
        </text>
        <text className={`strike-label ${mode}`} x={w - PAD.r / 2 + 6} y={bandBottom} dy="0.32em">
          {fmtUsd(tickToPrice(current.tickLower), 0)}
        </text>
        <text className={`band-label ${mode}`} x={(lastX + w - PAD.r / 2) / 2} y={(bandTop + bandBottom) / 2} dy="0.32em" textAnchor="middle">
          {current.mode === 'PUT' ? 'PUT · holds USDC' : 'CALL · holds ETH'}
        </text>
        </g>

        {pts.map((p, k) =>
          p.marker ? (
            <g key={`m-${p.i}`} className={`marker ${p.marker}`} transform={`translate(${x(k)},${PAD.t + 6})`}>
              <line y1="0" y2={innerH - 6} />
              <circle r="11" />
              <text dy="0.35em" textAnchor="middle">
                {p.marker === 'flip' ? '⇅' : '↻'}
              </text>
            </g>
          ) : null,
        )}

        {pts.length > 1 && <path data-testid="price" className="price" d={linePath} filter="url(#glow)" />}
        {pts.length <= 1 && <path data-testid="price" className="price" d={`M${PAD.l},${y(current.price)} L${lastX},${y(current.price)}`} />}

        <line className="now" x1={lastX} x2={w - PAD.r / 2} y1={y(current.price)} y2={y(current.price)} />
        <circle className="dot-ring" cx={lastX} cy={y(current.price)} r="10" />
        <circle className="dot" cx={lastX} cy={y(current.price)} r="5" />
        <g transform={`translate(${w - PAD.r / 2 + 4},${y(current.price)})`} className="price-pill">
          <rect x="0" y="-13" width="72" height="26" rx="13" />
          <text x="36" dy="0.35em" textAnchor="middle">
            {fmtUsd(current.price, 0)}
          </text>
        </g>
      </svg>
    </div>
  )
}

function niceTicks(lo: number, hi: number, count: number): number[] {
  const step0 = (hi - lo) / count
  const mag = 10 ** Math.floor(Math.log10(step0))
  const step = [1, 2, 2.5, 5, 10].map((m) => m * mag).find((s) => s >= step0)!
  const out: number[] = []
  for (let v = Math.ceil(lo / step) * step; v <= hi; v += step) out.push(v)
  return out
}
