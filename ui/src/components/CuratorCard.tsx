import { queueCuratorSettings } from '../chain/actions'
import { settingsText, ticksPct } from '../chain/math'
import type { CuratorState, RangeSettings } from '../chain/reads'
import type { Strikewheel } from '../state/useStrikewheel'

const same = (a: RangeSettings | null, b: RangeSettings) =>
  !!a && a.offsetTicks === b.offsetTicks && a.widthTicks === b.widthTicks

/**
 * The curator (its own key, no access to funds) picks how far from the price and how wide the next option is,
 * within the owner's limits. Queued settings apply at the next flip or roll, never to the live position.
 */
export function CuratorCard({ c, sw }: { c: CuratorState; sw: Strikewheel }) {
  const { min, max } = c.bounds
  // the next option uses the queued settings if any, else the active ones
  const next = c.pending ?? c.active
  // an attempt the hook must refuse: twice the owner's maximum distance
  const outside = { offsetTicks: max.offsetTicks * 2, widthTicks: c.active.widthTicks }

  const buttons = [
    { label: 'Tighter', run: 'Curator: tighter', target: min, hint: `closer and narrower: ${settingsText(min)}` },
    { label: 'Wider', run: 'Curator: wider', target: max, hint: `further and wider: ${settingsText(max)}` },
  ]

  return (
    <section className="panel curator">
      <header>
        <h2>Curator</h2>
        <span className="muted">tunes the next option · can’t touch funds</span>
      </header>
      <dl>
        <div>
          <dt>Now</dt>
          <dd>{settingsText(c.active)}</dd>
        </div>
        {c.pending && (
          <div className="queued">
            <dt>Queued · applies at the next flip or roll</dt>
            <dd>{settingsText(c.pending)}</dd>
          </div>
        )}
        <div>
          <dt>Owner’s limits</dt>
          <dd className="limits">
            {ticksPct(min.offsetTicks)}–{ticksPct(max.offsetTicks)}% from the price, {ticksPct(min.widthTicks)}–
            {ticksPct(max.widthTicks)}% wide
          </dd>
        </div>
      </dl>
      <div className="curator-actions">
        {buttons.map((b) => (
          <button
            key={b.label}
            title={b.hint}
            disabled={!!sw.busy || same(next, b.target)}
            onClick={() => sw.run(b.run, () => queueCuratorSettings(b.target))}
          >
            {b.label}
          </button>
        ))}
        <button
          className="ghost"
          title={`asks for ${ticksPct(outside.offsetTicks)}% from the price: the hook refuses (OutOfBounds)`}
          disabled={!!sw.busy}
          onClick={() => sw.run('Curator: outside the limits', () => queueCuratorSettings(outside))}
        >
          Try outside the limits
        </button>
      </div>
    </section>
  )
}
