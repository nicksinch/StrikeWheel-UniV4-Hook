import { describe, expect, it } from 'vitest'
import { buildHistory, captionFor, type ChainLog } from './history'

let idx = 0
const log = (block: number, eventName: string, args: Record<string, unknown>, tx = `0x${block}`): ChainLog => ({
  eventName,
  args,
  blockNumber: BigInt(block),
  logIndex: idx++,
  transactionHash: tx as `0x${string}`,
  blockTimestamp: 1_000 + block,
})

const fixture: ChainLog[] = [
  log(1, 'Initialize', { tick: -196260 }),
  log(1, 'RangePlaced', { mode: 0, tickLower: -198060, tickUpper: -196860 }),
  log(2, 'Deposit', { amount0: 0n, amount1: 100_000_000_000n }),
  log(3, 'Swap', { tick: -195860, fee: 3000 }),
  log(4, 'Swap', { tick: -196260, fee: 3000 }),
  log(5, 'Swap', { tick: -199260, fee: 7000 }, '0xflip'),
  log(5, 'Flipped', { newMode: 1, tick: -199260 }, '0xflip'),
  log(5, 'RangePlaced', { mode: 1, tickLower: -197460, tickUpper: -196260 }, '0xflip'),
  log(6, 'Swap', { tick: -199000, fee: 7000 }),
]

describe('buildHistory', () => {
  it('emits one point per swap, range placement and deposit, in chain order', () => {
    const { points } = buildHistory(fixture)
    expect(points.length).toBe(7)
    expect(points.map((p) => p.i)).toEqual([0, 1, 2, 3, 4, 5, 6])
    expect(points[0]).toMatchObject({ tick: -196260, mode: 'PUT', tickLower: -198060, ts: 1001 })
  })

  it('carries the latest range forward and marks the flip', () => {
    const { points } = buildHistory(fixture)
    const last = points[points.length - 1]
    expect(last.mode).toBe('CALL')
    expect(last.tickLower).toBe(-197460)
    expect(points[5].marker).toBe('flip')
  })

  it('a swap that triggers a flip is drawn with the range it crossed', () => {
    const { points } = buildHistory(fixture)
    expect(points[4]).toMatchObject({ tick: -199260, mode: 'PUT' })
  })

  it('timeline has plain-English captions', () => {
    const { timeline } = buildHistory(fixture)
    const flip = timeline.find((t) => t.kind === 'Flipped')!
    // the range that was crossed (the old PUT: 2,505–2,824), not the post-swap overshoot price
    expect(flip.caption).toBe('PUT assigned across 2,505–2,824: vault bought ETH and now sells a covered CALL')
    expect(timeline.find((t) => t.kind === 'Deposit')!.caption).toBe(
      'Deposited 100,000 USDC → vault sells a cash-secured PUT',
    )
    // the RangePlaced that belongs to a flip is not repeated in the timeline
    expect(timeline.filter((t) => t.kind === 'RangePlaced').length).toBe(1)
  })

  it('captions for the other events', () => {
    expect(
      captionFor({ eventName: 'Flipped', args: { newMode: 0, tick: -195000 } } as unknown as ChainLog, 'CALL', {
        mode: 'CALL',
        tickLower: -197460,
        tickUpper: -196260,
      }),
    ).toBe('CALL called away across 2,660–2,999: vault sold its ETH and is back to selling a PUT')
    expect(captionFor({ eventName: 'Rolled', args: { mode: 0 } } as unknown as ChainLog, 'PUT')).toBe(
      'Epoch expired untouched → PUT rolled toward the price',
    )
    expect(
      captionFor({ eventName: 'VolatilityUpdated', args: { volatility: 1_199_000_000n, fee: 18996 } } as unknown as ChainLog, 'PUT'),
    ).toBe('Volatility 1,199 ticks → swap fee 1.90%')
    expect(
      captionFor({ eventName: 'Withdraw', args: { amount0: 10n ** 18n, amount1: 5_000_000_000n } } as unknown as ChainLog, 'PUT'),
    ).toBe('Withdrew 5,000 USDC + 1.0000 ETH')
  })
})

describe.skipIf(!process.env.ANVIL)('loadLogs (Anvil)', () => {
  it('rebuilds the opening PUT range from chain logs', async () => {
    const { reset, setSnapshotStore } = await import('./actions')
    const { fileSnapshotStore } = await import('../../test/fileSnapshotStore')
    setSnapshotStore(fileSnapshotStore())
    expect(await reset()).toBe(true)
    const { loadLogs } = await import('./history')
    const { points, timeline } = buildHistory(await loadLogs())
    expect(points.length).toBeGreaterThanOrEqual(1)
    expect(points[0].mode).toBe('PUT')
    expect(points[0].ts).toBeGreaterThan(0)
    expect(timeline[0].kind).toBe('RangePlaced')
  })
})

describe('buildHistory with the hook’s real event order (RangePlaced before Flipped/Rolled)', () => {
  const real: ChainLog[] = [
    log(1, 'Initialize', { tick: -196260 }),
    log(1, 'RangePlaced', { mode: 0, tickLower: -198060, tickUpper: -196860 }),
    log(5, 'Swap', { tick: -199260, fee: 7000 }, '0xf'),
    log(5, 'RangePlaced', { mode: 1, tickLower: -197460, tickUpper: -196260 }, '0xf'),
    log(5, 'Flipped', { newMode: 1, tick: -199260 }, '0xf'),
    log(9, 'RangePlaced', { mode: 1, tickLower: -197000, tickUpper: -195800 }, '0xr'),
    log(9, 'Rolled', { mode: 1, tick: -199000, refTick: -199000 }, '0xr'),
  ]
  it('marks the flip and the roll on their range placements', () => {
    const { points } = buildHistory(real)
    expect(points.map((p) => p.marker ?? null)).toEqual([null, null, 'flip', 'roll'])
  })
  it('does not list the flip’s or roll’s RangePlaced separately', () => {
    const { timeline } = buildHistory(real)
    expect(timeline.map((t) => t.kind)).toEqual(['RangePlaced', 'Flipped', 'Rolled'])
    // even though the new range was placed first, the caption names the PUT that was crossed
    expect(timeline[1].caption).toBe('PUT assigned across 2,505–2,824: vault bought ETH and now sells a covered CALL')
  })
})

describe('timeline noise', () => {
  it('skips volatility updates whose block sample was zero', () => {
    const { timeline } = buildHistory([
      log(1, 'VolatilityUpdated', { sampleTicks: 0n, volatility: 0n, fee: 3000 }),
      log(2, 'VolatilityUpdated', { sampleTicks: 400n, volatility: 400_000_000n, fee: 7000 }),
    ])
    expect(timeline.length).toBe(1)
    expect(timeline[0].caption).toBe('Volatility 400 ticks → swap fee 0.70%')
  })
})

describe('premium (swap fees the vault earned)', () => {
  // Swap amounts are from the trader's side: negative = paid into the pool. Fee is in pips (1e-6).
  const tx = [
    log(1, 'Initialize', { tick: -196260 }),
    log(1, 'RangePlaced', { mode: 0, tickLower: -198060, tickUpper: -196860 }),
    // a free move above the range: nothing traded, nothing earned
    log(2, 'Swap', { tick: -195860, fee: 7000, amount0: 0n, amount1: 0n }),
    // the crash: trader pays 37.8 ETH, receives 100,000 USDC, at 2.4% → premium 2.4% of 37.8 ETH at 2,645.5 USDC/ETH
    log(3, 'Swap', { tick: -199260, fee: 24000, amount0: -37_800_000_000_000_000_000n, amount1: 100_000_000_000n }, '0xc'),
    log(3, 'RangePlaced', { mode: 1, tickLower: -197460, tickUpper: -196260 }, '0xc'),
    log(3, 'Flipped', { newMode: 1, tick: -199260 }, '0xc'),
    // the rally: trader pays 110,000 USDC at 1.0% → 1,100 USDC
    log(4, 'Swap', { tick: -195000, fee: 10000, amount0: 37_000_000_000_000_000_000n, amount1: -110_000_000_000n }, '0xr'),
    log(4, 'RangePlaced', { mode: 0, tickLower: -198060, tickUpper: -196860 }, '0xr'),
    log(4, 'Flipped', { newMode: 0, tick: -195000 }, '0xr'),
  ]

  it('totals the premium in USDC, valuing ETH at the swap’s own average price', () => {
    const { premiumUsd } = buildHistory(tx)
    expect(premiumUsd).toBeCloseTo(0.024 * 100_000 + 1_100, 6)
  })

  it('shows each flip’s premium in its caption', () => {
    const flips = buildHistory(tx).timeline.filter((t) => t.kind === 'Flipped')
    expect(flips[0].caption).toBe(
      'PUT assigned across 2,505–2,824: vault bought ETH and now sells a covered CALL · +$2,400 premium',
    )
    expect(flips[1].caption).toBe(
      'CALL called away across 2,660–2,999: vault sold its ETH and is back to selling a PUT · +$1,100 premium',
    )
  })
})

describe.skipIf(!process.env.ANVIL)('premium on Anvil', () => {
  it('moves outside the range earn ~nothing; crossing the range earns the fee', async () => {
    const A = await import('./actions')
    const { fileSnapshotStore } = await import('../../test/fileSnapshotStore')
    const { loadLogs } = await import('./history')
    A.setSnapshotStore(fileSnapshotStore())
    expect(await A.reset()).toBe(true)
    await A.deposit(100_000_000_000n)
    await A.choppy()
    const afterChoppy = buildHistory(await loadLogs()).premiumUsd
    expect(afterChoppy).toBeLessThan(1)
    await A.crashThroughPut()
    const { premiumUsd, timeline } = buildHistory(await loadLogs())
    // ~100k USDC converted at a fee near 2% → about $2k
    expect(premiumUsd - afterChoppy).toBeGreaterThan(1_000)
    expect(timeline.find((t) => t.kind === 'Flipped')!.caption).toMatch(/· \+\$[\d,]+ premium$/)
  })
})

describe('deposits and withdrawals on the chart', () => {
  it('adds a marked point for each, at the current price and range', () => {
    const { points } = buildHistory([
      log(1, 'Initialize', { tick: -196260 }),
      log(1, 'RangePlaced', { mode: 0, tickLower: -198060, tickUpper: -196860 }),
      log(2, 'Deposit', { amount0: 0n, amount1: 100_000_000_000n }),
      log(3, 'Withdraw', { amount0: 0n, amount1: 100_000_000_000n }),
    ])
    expect(points.map((p) => p.marker ?? null)).toEqual([null, 'deposit', 'withdraw'])
    expect(points[1]).toMatchObject({ tick: -196260, mode: 'PUT', tickUpper: -196860 })
  })
})

describe('curator events', () => {
  const p = (offsetTicks: number, widthTicks: number) => ({ params: { offsetTicks, widthTicks, maxRollStepTicks: 1200, epochLength: 604800 } })
  it('captions queued, applied and discarded settings in percent', () => {
    const { timeline } = buildHistory([
      log(1, 'ParamsQueued', p(300, 600)),
      log(2, 'ParamsApplied', p(300, 600)),
      log(3, 'ParamsDiscarded', p(1200, 2400)),
    ])
    expect(timeline.map((t) => [t.kind, t.caption])).toEqual([
      ['ParamsQueued', 'Curator queued: 3% from the price, 6% wide · applies at the next flip or roll'],
      ['ParamsApplied', 'Curator’s settings now active: 3% from the price, 6% wide'],
      ['ParamsDiscarded', 'Curator’s queued settings dropped: outside the owner’s limits'],
    ])
  })
})
