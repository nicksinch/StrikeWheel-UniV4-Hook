import { Controls, resetDemo } from './components/Controls'
import { FeeGauge } from './components/FeeGauge'
import { Timeline } from './components/Timeline'
import { Toast } from './components/Toast'
import { VaultPanel } from './components/VaultPanel'
import { WheelChart } from './components/WheelChart'
import { fmtUsd } from './chain/math'
import { useStrikewheel } from './state/useStrikewheel'

export function App() {
  const sw = useStrikewheel()
  const s = sw.state

  if (!s) {
    return (
      <div className="splash">
        <Logo />
        <p>{sw.offline ? 'No chain at 127.0.0.1:8545. Start it with ./ui/demo.sh' : 'Connecting to Anvil…'}</p>
      </div>
    )
  }

  return (
    <div className={`app mode-${s.mode.toLowerCase()}`}>
      <header className="top">
        <div className="brand">
          <Logo />
          <div>
            <h1>Strikewheel</h1>
            <p>The options wheel, run by a Uniswap v4 hook</p>
          </div>
        </div>
        <div className="ticker">
          <span className="label">ETH / USDC</span>
          <span className="px">{fmtUsd(s.price)}</span>
          <span className={`pill ${s.mode.toLowerCase()}`}>{s.mode}</span>
        </div>
        <div className="chain">
          <span className={`led ${sw.offline ? 'off' : ''}`} />
          Anvil · block {s.blockNumber.toString()} · {new Date(s.blockTimestamp * 1000).toUTCString().slice(5, 22)} UTC
        </div>
        <button className="ghost" disabled={!!sw.busy} onClick={() => resetDemo(sw)} title="Revert Anvil to the freshly deployed state">
          ↺ Reset
        </button>
      </header>

      <main className="grid">
        <section className="panel chart-panel">
          <header>
            <h2>Price and the vault's range</h2>
            <span className="legend">
              <i className="sw put" /> PUT holds USDC below the price <i className="sw call" /> CALL holds ETH above it
              <span className="glyph">⇅</span> flip <span className="glyph">↻</span> roll
            </span>
          </header>
          <WheelChart points={sw.points} current={s} />
          <Controls s={s} sw={sw} />
        </section>
        <aside className="side">
          <VaultPanel s={s} />
          <FeeGauge s={s} points={sw.points} />
          <Timeline items={sw.timeline} />
        </aside>
      </main>
      <Toast message={sw.error} />
    </div>
  )
}

function Logo() {
  return (
    <svg className="logo" viewBox="0 0 40 40" aria-hidden>
      <circle cx="20" cy="20" r="16" fill="none" stroke="var(--put)" strokeWidth="4" strokeDasharray="50 100" />
      <circle cx="20" cy="20" r="16" fill="none" stroke="var(--call)" strokeWidth="4" strokeDasharray="50 100" strokeDashoffset="-50" />
      <circle cx="20" cy="20" r="5" fill="var(--text)" />
    </svg>
  )
}
