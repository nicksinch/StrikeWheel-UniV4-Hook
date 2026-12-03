import * as A from '../chain/actions'
import type { VaultState } from '../chain/reads'
import type { Strikewheel } from '../state/useStrikewheel'

export const DEPOSIT_USDC = 100_000n * 10n ** 6n

/** `wrapped`: `run` already goes through sw.run (time travel adds a timeline note). */
type Btn = { label: string; run: () => Promise<unknown>; disabled?: string | false; tone?: string; wrapped?: boolean }

/** Shared by the control bar and story mode: time travel also leaves a note in the timeline. */
export function timeTravel(sw: Strikewheel, seconds: number, label: string) {
  return sw.run(`+${label}`, async () => {
    await A.timeTravel(seconds)
    const s = sw.state
    sw.note({ block: (s?.blockNumber ?? 0n) + 1n, ts: 0, kind: 'TimeTravel', caption: `${label} later, no trades` })
  })
}

export async function resetDemo(sw: Strikewheel) {
  const ok = await sw.run('Reset', async () => {
    if (!(await A.reset())) throw new Error('Reset failed: restart ./ui/demo.sh')
  })
  if (ok) sw.clearNotes()
  return ok
}

export function Controls({ s, sw }: { s: VaultState; sw: Strikewheel }) {
  const groups: { title: string; buttons: Btn[] }[] = [
    {
      title: 'Vault',
      buttons: [
        {
          label: 'Deposit 100k USDC',
          run: () => A.deposit(DEPOSIT_USDC),
          disabled: !s.canDeposit && 'Deposits open only while the range is untouched',
          tone: 'primary',
        },
        { label: 'Withdraw all', run: () => A.withdrawAll(), disabled: s.myShares === 0n && 'You have no shares' },
      ],
    },
    {
      title: 'Market',
      buttons: [
        { label: '−3%', run: () => A.movePct(-0.03) },
        { label: '+3%', run: () => A.movePct(0.03) },
        { label: 'Crash through PUT', run: A.crashThroughPut, disabled: s.mode !== 'PUT' && 'Vault is selling a CALL', tone: 'put' },
        { label: 'Rally through CALL', run: A.rallyThroughCall, disabled: s.mode !== 'CALL' && 'Vault is selling a PUT', tone: 'call' },
        { label: 'Choppy market', run: A.choppy },
      ],
    },
    {
      title: 'Time',
      buttons: [
        { label: '+1 hour', run: () => timeTravel(sw, 3600, '1 hour'), wrapped: true },
        { label: '+7 days', run: () => timeTravel(sw, 7 * 86400, '7 days'), wrapped: true },
        { label: 'Roll', run: A.roll, disabled: !s.canRoll && 'Epoch not expired, or price is inside the range' },
      ],
    },
  ]

  return (
    <div className="controls">
      {groups.map((g) => (
        <div className="group" key={g.title}>
          <span className="group-title">{g.title}</span>
          {g.buttons.map((b) => (
            <button
              key={b.label}
              className={b.tone ?? ''}
              disabled={!!sw.busy || !!b.disabled}
              title={b.disabled || undefined}
              onClick={() => (b.wrapped ? b.run() : sw.run(b.label, b.run))}
            >
              {sw.busy === b.label ? <span className="spin" /> : null}
              {b.label}
            </button>
          ))}
        </div>
      ))}
    </div>
  )
}
