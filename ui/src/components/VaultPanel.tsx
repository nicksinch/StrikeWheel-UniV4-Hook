import { fmtEth, fmtUsd } from '../chain/math'
import type { VaultState } from '../chain/reads'

/** `premiumUsd`: swap fees the vault has earned, from the chain's Swap logs (see swapPremiumUsd). */
export function VaultPanel({ s, premiumUsd }: { s: VaultState; premiumUsd: number }) {
  const eth = Number(s.holdingsEth) / 1e18
  const usdc = Number(s.holdingsUsdc) / 1e6
  const ethValue = eth * s.price
  const ethShare = s.valueUsdc > 0 ? ethValue / s.valueUsdc : 0
  const left = s.epochExpiry - s.blockTimestamp
  const myPct = s.totalShares > 0n ? Number((s.myShares * 10_000n) / s.totalShares) / 100 : 0

  return (
    <section className="panel vault">
      <header>
        <h2>Vault</h2>
        <span className={`pill ${s.mode.toLowerCase()}`}>{s.mode === 'PUT' ? 'Cash-secured PUT' : 'Covered CALL'}</span>
      </header>
      <div className="big">
        <span className="unit">$</span>
        {fmtUsd(s.valueUsdc, 0)}
      </div>
      <div className="split" aria-label="Holdings split">
        <div className="eth" style={{ width: `${ethShare * 100}%` }} />
        <div className="usdc" style={{ width: `${(1 - ethShare) * 100}%` }} />
      </div>
      <dl>
        <div>
          <dt>
            <i className="sw eth" /> ETH
          </dt>
          <dd>{fmtEth(eth)}</dd>
        </div>
        <div>
          <dt>
            <i className="sw usdc" /> USDC
          </dt>
          <dd>{fmtUsd(usdc)}</dd>
        </div>
        <div className="premium">
          <dt>Premium earned</dt>
          <dd>${fmtUsd(premiumUsd, 0)}</dd>
        </div>
        <div>
          <dt>Your share</dt>
          <dd>{s.totalShares > 0n ? `${myPct.toFixed(2)}%` : '—'}</dd>
        </div>
        <div>
          <dt>Epoch</dt>
          <dd>{left > 0 ? `expires in ${fmtDuration(left)}` : <span className="warn">expired · can roll</span>}</dd>
        </div>
      </dl>
    </section>
  )
}

export function fmtDuration(sec: number): string {
  const d = Math.floor(sec / 86400)
  const h = Math.floor((sec % 86400) / 3600)
  const m = Math.floor((sec % 3600) / 60)
  return d > 0 ? `${d}d ${h}h` : h > 0 ? `${h}h ${m}m` : `${m}m`
}
