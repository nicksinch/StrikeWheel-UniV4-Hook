import { beforeAll, beforeEach, describe, expect, it } from 'vitest'
import { parseEventLogs } from 'viem'
import { strikewheelAbi } from './abi'
import { testClient } from './client'
import { sqrtPriceAtTick } from './math'
import { readVault } from './reads'
import {
  choppy,
  crashThroughPut,
  deposit,
  memorySnapshotStore,
  queueCuratorSettings,
  rallyThroughCall,
  reset,
  roll,
  setSnapshotStore,
  swapToTick,
  timeTravel,
  withdrawAll,
} from './actions'

describe('sqrtPriceAtTick (v4-core TickMath reference values)', () => {
  it('matches TickMath at 0, MIN_TICK and MAX_TICK', () => {
    expect(sqrtPriceAtTick(0)).toBe(79228162514264337593543950336n)
    expect(sqrtPriceAtTick(-887272)).toBe(4295128739n)
    expect(sqrtPriceAtTick(887272)).toBe(1461446703485210103287273052203988822378723970342n)
  })
})

describe.skipIf(!process.env.ANVIL)('actions (Anvil)', () => {
  const store = memorySnapshotStore()
  beforeAll(async () => {
    setSnapshotStore(store)
    store.set(await testClient.snapshot())
  })
  beforeEach(async () => {
    expect(await reset()).toBe(true)
  })

  it('deposit 100k USDC funds the PUT', async () => {
    await deposit(100_000_000_000n)
    const s = await readVault()
    expect(s.holdingsUsdc).toBeGreaterThanOrEqual(99_999_000_000n)
    expect(s.myShares).toBeGreaterThan(0n)
  })

  it('crash flips PUT → CALL, rally flips back to PUT', async () => {
    await deposit(100_000_000_000n)
    await crashThroughPut()
    let s = await readVault()
    expect(s.mode).toBe('CALL')
    expect(s.tickLower).toBeGreaterThan(s.tick)
    await rallyThroughCall()
    s = await readVault()
    expect(s.mode).toBe('PUT')
  })

  it('choppy market raises the fee and an hour of calm lowers it', async () => {
    await deposit(100_000_000_000n)
    await choppy()
    const high = (await readVault()).feePips
    expect(high).toBeGreaterThan(3000)
    await timeTravel(3600)
    expect((await readVault()).feePips).toBeLessThan(high)
  })

  it('roll refuses when there is nothing to roll, works after the epoch expires', async () => {
    await deposit(100_000_000_000n)
    await expect(roll()).rejects.toThrow('NothingToRoll')
    await timeTravel(7 * 86400)
    expect((await readVault()).canRoll).toBe(true)
    const receipt = await roll()
    const rolled = parseEventLogs({ abi: strikewheelAbi, logs: receipt.logs, eventName: 'Rolled' })
    expect(rolled.length).toBe(1)
  })

  it('deposit works when the last block is old (idle demo: next block is mined at wall-clock time)', async () => {
    // Without mining, the latest block keeps its old timestamp while the next block lands 2h later.
    await testClient.increaseTime({ seconds: 7200 })
    await deposit(100_000_000_000n)
    expect((await readVault()).myShares).toBeGreaterThan(0n)
  })

  it('curator settings wait for the next flip, then shape the new range', async () => {
    await deposit(100_000_000_000n)
    const before = await readVault()
    await queueCuratorSettings({ offsetTicks: 300, widthTicks: 600 })
    let s = await readVault()
    expect(s.curator.pending).toEqual({ offsetTicks: 300, widthTicks: 600 })
    expect([s.tickLower, s.tickUpper]).toEqual([before.tickLower, before.tickUpper]) // nothing moved yet
    const receipt = await crashThroughPut()
    expect(parseEventLogs({ abi: strikewheelAbi, logs: receipt!.logs, eventName: 'ParamsApplied' }).length).toBe(1)
    s = await readVault()
    expect(s.mode).toBe('CALL')
    expect(s.tickUpper - s.tickLower).toBe(600)
    expect(s.tickLower).toBe(before.tickLower + 300) // anchored to the PUT's lower strike, 300 ticks above
    expect(s.curator).toMatchObject({ active: { offsetTicks: 300, widthTicks: 600 }, pending: null })
  })

  it('the curator cannot go outside the owner’s limits', async () => {
    await expect(queueCuratorSettings({ offsetTicks: 3000, widthTicks: 1200 })).rejects.toThrow('OutOfBounds')
  })

  it('withdrawAll with no shares is a no-op', async () => {
    expect(await withdrawAll()).toBeNull()
  })

  it('withdrawAll after a deposit returns the shares', async () => {
    await deposit(100_000_000_000n)
    expect(await withdrawAll()).not.toBeNull()
    expect((await readVault()).myShares).toBe(0n)
  })

  it('deposit mid-conversion throws DepositUnavailable without sending', async () => {
    await deposit(100_000_000_000n)
    const s = await readVault()
    await swapToTick(Math.round((s.tickLower + s.tickUpper) / 2))
    expect((await readVault()).canDeposit).toBe(false)
    await expect(deposit(1_000_000_000n)).rejects.toThrow('DepositUnavailable')
  })

  it('reset falls back to the snapshot id written by the launcher when the stored one is stale', async () => {
    const good = store.get()!
    setSnapshotStore({ ...memorySnapshotStore('0xdead'), fallback: () => good })
    expect(await reset()).toBe(true)
    store.set(good) // keep the outer store usable: reset took a new snapshot
    setSnapshotStore(store)
    store.set(await testClient.snapshot())
  })

  it('reset with a bogus snapshot id returns false', async () => {
    const good = store.get()
    store.set('0xdead')
    expect(await reset()).toBe(false)
    store.set(good!)
  })
})
