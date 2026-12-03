import type { Marker, Point } from '../chain/history'
import { fmtEth, fmtUsd, tickToPrice, type Range } from '../chain/math'
import type { VaultState } from '../chain/reads'
import { useSize } from './useSize'

const MAX_POINTS = 120
const PAD = { l: 64, t: 56, b: 28 }
/** Right-hand column for the strike labels and the price tag. */
const LABEL_COL = 92
/** Share of the plot width used by history; the rest is the "now" zone showing the live range. */
const HISTORY_SHARE = 0.72

type Props = {
  points: Point[]
  current: Pick<VaultState, 'tick' | 'price' | 'mode' | 'tickLower' | 'tickUpper' | 'holdingsEth' | 'holdingsUsdc'>
  /** The option the curator's queued settings will produce at the next flip; drawn as a dashed NEXT outline. */
  next?: Range | null
}

const GLYPH: Record<Marker, string> = { flip: '⇅', roll: '↻', deposit: '+', withdraw: '−' }

export function WheelChart({ points, current, next = null }: Props) {
  const [ref, { w, h }] = useSize<HTMLDivElement>({ w: 1000, h: 520 })
  const pts = points.slice(-MAX_POINTS)

  const plotRight = w - LABEL_COL
  const nowX = PAD.l + (plotRight - PAD.l) * HISTORY_SHARE
  const innerH = h - PAD.t - PAD.b
  const n = Math.max(pts.length, 2)
  const x = (k: number) => PAD.l + ((nowX - PAD.l) * k) / (n - 1)

  // y-domain: every price and band edge on screen, ±8%, log scale (equal % moves look equal)
  const lowerPx = tickToPrice(current.tickLower)
  const upperPx = tickToPrice(current.tickUpper)
  const prices = [current.price, lowerPx, upperPx]
  for (const p of pts) prices.push(p.price, tickToPrice(p.tickLower), tickToPrice(p.tickUpper))
  if (next) prices.push(tickToPrice(next.tickLower), tickToPrice(next.tickUpper))
  const lo = Math.min(...prices) * 0.92
  const hi = Math.max(...prices) * 1.08
  const y = (price: number) => PAD.t + innerH * (1 - (Math.log(price) - Math.log(lo)) / (Math.log(hi) - Math.log(lo)))

  const mode = current.mode.toLowerCase()
  const eth = Number(current.holdingsEth) / 1e18
  const usdc = Number(current.holdingsUsdc) / 1e6
  const funded = eth > 1e-6 || usdc > 0.01
  const bandTop = y(upperPx)
  const bandBottom = y(lowerPx)
  const bandMid = (bandTop + bandBottom) / 2
  const priceY = y(current.price)
  // with a queued next option, the zone splits: live range on the left, NEXT outline on the right
  const splitX = next ? nowX + (plotRight - nowX) * 0.6 : plotRight
  const liveLeft = nowX + 10
  const liveRight = next ? splitX - 5 : plotRight - 10
  const zoneMid = (liveLeft + liveRight) / 2

  const linePath =
    pts.length > 1
      ? pts.map((p, k) => `${k ? 'L' : 'M'}${x(k).toFixed(1)},${y(p.price).toFixed(1)}`).join(' ')
      : `M${PAD.l},${priceY} L${nowX},${priceY}`

  const gap = gapLabel(current.mode, current.price, lowerPx, upperPx)
  const gapEdgeY = current.mode === 'PUT' ? bandTop : bandBottom
  const ticks = niceTicks(lo, hi, 5)

  return (
    <div className="chart" ref={ref}>
      <svg width={w} height={h} role="img" aria-label="Price and the vault's option range over time">
        <defs>
          <linearGradient id="fill-put" x1="0" x2="0" y1="0" y2="1">
            <stop offset="0" stopColor="var(--put)" stopOpacity="0.34" />
            <stop offset="1" stopColor="var(--put)" stopOpacity="0.10" />
          </linearGradient>
          <linearGradient id="fill-call" x1="0" x2="0" y1="1" y2="0">
            <stop offset="0" stopColor="var(--call)" stopOpacity="0.34" />
            <stop offset="1" stopColor="var(--call)" stopOpacity="0.10" />
          </linearGradient>
          {/* user-space units: a bounding-box gradient draws nothing on a perfectly flat line */}
          <linearGradient id="line-fade" gradientUnits="userSpaceOnUse" x1={PAD.l} x2={nowX} y1="0" y2="0">
            <stop offset="0" stopColor="var(--accent)" stopOpacity="0.35" />
            <stop offset="1" stopColor="var(--accent)" stopOpacity="1" />
          </linearGradient>
          {/* user-space region too: a bounding-box filter region is empty for a flat line */}
          <filter id="glow" filterUnits="userSpaceOnUse" x="0" y="0" width={w} height={h}>
            <feGaussianBlur stdDeviation="3" result="b" />
            <feMerge>
              <feMergeNode in="b" />
              <feMergeNode in="SourceGraphic" />
            </feMerge>
          </filter>
        </defs>

        {ticks.map((t) => (
          <g key={t} className="axis">
            <line x1={PAD.l} x2={plotRight} y1={y(t)} y2={y(t)} />
            <text x={PAD.l - 10} y={y(t)} dy="0.32em" textAnchor="end">
              {fmtUsd(t, 0)}
            </text>
          </g>
        ))}

        {/* history: the range at each step, coloured by the mode at that time */}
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

        {/* the "now" zone */}
        <rect className="now-zone" x={nowX} y={PAD.t - 30} width={plotRight - nowX} height={innerH + 30} rx="10" />
        <text className="zone-label" x={zoneMid} y={PAD.t - 12} textAnchor="middle">
          NOW
        </text>
        {next && <NextOutline next={next} x0={splitX + 5} x1={plotRight - 10} y={y} labelY={PAD.t - 12} />}

        {/* the live range; re-keyed so a new range animates in */}
        <g key={`${current.mode}${current.tickLower}:${current.tickUpper}:${funded}`}>
          <rect
            data-testid="band"
            className={`band ${mode}${funded ? '' : ' empty'}`}
            x={liveLeft}
            width={liveRight - liveLeft}
            y={bandTop}
            height={Math.max(bandBottom - bandTop, 2)}
            rx="8"
          />
          <line className={`strike ${mode}`} x1={liveLeft} x2={plotRight + 6} y1={bandTop} y2={bandTop} />
          <line className={`strike ${mode}`} x1={liveLeft} x2={plotRight + 6} y1={bandBottom} y2={bandBottom} />
          <text className={`strike-label ${mode}`} x={plotRight + 12} y={bandTop} dy="0.32em">
            {fmtUsd(upperPx, 0)}
          </text>
          <text className={`strike-label ${mode}`} x={plotRight + 12} y={bandBottom} dy="0.32em">
            {fmtUsd(lowerPx, 0)}
          </text>
          <text className={`band-label ${mode}${next ? ' compact' : ''}`} x={zoneMid} y={bandMid - 8} textAnchor="middle">
            {funded ? holdsLabel(current.mode, eth, usdc) : `${current.mode} range · empty`}
          </text>
          <text className="band-sub" x={zoneMid} y={bandMid + 16} textAnchor="middle">
            {!funded
              ? 'deposit to fund it'
              : current.mode === 'PUT'
                ? next
                  ? 'buys ETH here'
                  : 'buys ETH if the price falls here'
                : next
                  ? 'sells ETH here'
                  : 'sells ETH if the price rises here'}
          </text>
        </g>

        {/* the gap between the price and the strike */}
        {gap.outside ? (
          <g className={`gap ${mode}`}>
            <line x1={zoneMid} x2={zoneMid} y1={priceY} y2={gapEdgeY} />
            <line x1={zoneMid - 5} x2={zoneMid + 5} y1={priceY} y2={priceY} />
            <line x1={zoneMid - 5} x2={zoneMid + 5} y1={gapEdgeY} y2={gapEdgeY} />
            {/* with a NEXT outline on the right, put the label on the left of the bracket */}
            <text
              data-testid="gap"
              x={next ? zoneMid - 10 : zoneMid + 10}
              textAnchor={next ? 'end' : 'start'}
              y={(priceY + gapEdgeY) / 2}
              dy="0.32em"
            >
              {gap.text}
            </text>
          </g>
        ) : (
          <text data-testid="gap" className="gap-inside" x={zoneMid} y={bandTop - 14} textAnchor="middle">
            {gap.text}
          </text>
        )}

        {/* markers: flips, rolls, deposits, withdrawals */}
        {pts.map((p, k) =>
          p.marker ? (
            <g key={`m-${p.i}`} className={`marker ${p.marker}`} transform={`translate(${x(k)},${PAD.t - 22})`}>
              <line y1="11" y2={innerH + 22} />
              <circle r="11" />
              <text dy="0.35em" textAnchor="middle">
                {GLYPH[p.marker]}
              </text>
            </g>
          ) : null,
        )}

        <path data-testid="price" className="price" d={linePath} filter="url(#glow)" />
        <line className="now" x1={nowX} x2={plotRight} y1={priceY} y2={priceY} />
        <circle className="dot-ring" cx={nowX} cy={priceY} r="10" />
        <circle className="dot" cx={nowX} cy={priceY} r="5" />
        <g transform={`translate(${plotRight + 6},${priceY})`} className="price-pill">
          <rect x="0" y="-13" width="72" height="26" rx="13" />
          <text x="36" dy="0.35em" textAnchor="middle">
            {fmtUsd(current.price, 0)}
          </text>
        </g>
      </svg>
    </div>
  )
}

/** The next option the curator's queued settings will produce: a dashed outline with its edge prices. */
function NextOutline({ next, x0, x1, y, labelY }: { next: Range; x0: number; x1: number; y: (p: number) => number; labelY: number }) {
  const top = y(tickToPrice(next.tickUpper))
  const bottom = y(tickToPrice(next.tickLower))
  const mid = (x0 + x1) / 2
  const m = next.mode.toLowerCase()
  return (
    <g className={`next ${m}`}>
      <text className="zone-label" x={mid} y={labelY} textAnchor="middle">
        NEXT
      </text>
      <rect data-testid="next-band" className={`next-band ${m}`} x={x0} width={x1 - x0} y={top} height={Math.max(bottom - top, 2)} rx="8" />
      <text className="next-edge" x={mid} y={top + 16} textAnchor="middle">
        {fmtUsd(tickToPrice(next.tickUpper), 0)}
      </text>
      <text className="next-title" x={mid} y={(top + bottom) / 2 - 2} textAnchor="middle">
        {next.mode} if assigned
      </text>
      <text className="next-sub" x={mid} y={(top + bottom) / 2 + 14} textAnchor="middle">
        curator’s settings
      </text>
      <text className="next-edge" x={mid} y={bottom - 8} textAnchor="middle">
        {fmtUsd(tickToPrice(next.tickLower), 0)}
      </text>
    </g>
  )
}

function holdsLabel(mode: 'PUT' | 'CALL', eth: number, usdc: number): string {
  const main = mode === 'PUT' ? `${fmtUsd(usdc, 0)} USDC` : `${fmtEth(eth, 2)} ETH`
  const other = mode === 'PUT' ? (eth > 1e-4 ? ` + ${fmtEth(eth, 2)} ETH` : '') : usdc >= 1 ? ` + ${fmtUsd(usdc, 0)} USDC` : ''
  return `${mode} · ${main}${other}`
}

/** How far the strike is from the price, or that the price is inside the range. */
function gapLabel(mode: 'PUT' | 'CALL', price: number, lowerPx: number, upperPx: number) {
  if (mode === 'PUT' && price > upperPx) return { outside: true, text: `${((1 - upperPx / price) * 100).toFixed(1)}% below the price` }
  if (mode === 'CALL' && price < lowerPx) return { outside: true, text: `${((lowerPx / price - 1) * 100).toFixed(1)}% above the price` }
  return { outside: false, text: 'price inside the range · converting' }
}

function niceTicks(lo: number, hi: number, count: number): number[] {
  const step0 = (hi - lo) / count
  const mag = 10 ** Math.floor(Math.log10(step0))
  const step = [1, 2, 2.5, 5, 10].map((m) => m * mag).find((s) => s >= step0)!
  const out: number[] = []
  for (let v = Math.ceil(lo / step) * step; v <= hi; v += step) out.push(v)
  return out
}
