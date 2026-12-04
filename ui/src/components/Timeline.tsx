import type { TimelineItem } from '../chain/history'

const ICON: Record<TimelineItem['kind'], string> = {
  Deposit: '＋',
  Withdraw: '−',
  Flipped: '⇅',
  Rolled: '↻',
  RangePlaced: '▭',
  VolatilityUpdated: '∿',
  TimeTravel: '⏩',
  ParamsQueued: '⚙',
  ParamsApplied: '⚙',
  ParamsDiscarded: '⚙',
}

export function Timeline({ items }: { items: TimelineItem[] }) {
  const shown = [...items].reverse().slice(0, 40)
  return (
    <section className="panel timeline">
      <header>
        <h2>On-chain events</h2>
        <span className="muted">newest first</span>
      </header>
      <ol>
        {shown.map((t, k) => (
          <li key={`${t.block}-${k}-${t.kind}`} className={`ev ${t.kind}`}>
            <span className="icon">{ICON[t.kind]}</span>
            <span className="cap">{t.caption}</span>
            <span className="blk">#{t.block.toString()}</span>
          </li>
        ))}
        {shown.length === 0 && <li className="empty">Nothing yet. Deposit to start the wheel.</li>}
      </ol>
    </section>
  )
}
