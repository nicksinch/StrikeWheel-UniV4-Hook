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
  it('emits one point per swap and per range placement, in chain order', () => {
    const { points } = buildHistory(fixture)
    expect(points.length).toBe(6)
    expect(points.map((p) => p.i)).toEqual([0, 1, 2, 3, 4, 5])
    expect(points[0]).toMatchObject({ tick: -196260, mode: 'PUT', tickLower: -198060, ts: 1001 })
  })

  it('carries the latest range forward and marks the flip', () => {
    const { points } = buildHistory(fixture)
    const last = points[points.length - 1]
    expect(last.mode).toBe('CALL')
    expect(last.tickLower).toBe(-197460)
    expect(points[4].marker).toBe('flip')
  })

  it('a swap that triggers a flip is drawn with the range it crossed', () => {
    const { points } = buildHistory(fixture)
    expect(points[3]).toMatchObject({ tick: -199260, mode: 'PUT' })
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
