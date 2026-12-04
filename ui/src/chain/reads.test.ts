import { beforeAll, describe, expect, it } from 'vitest'
import { fileSnapshotStore } from '../../test/fileSnapshotStore'
import { reset, setSnapshotStore } from './actions'
import { publicClient } from './client'
import { readVault } from './reads'

describe.skipIf(!process.env.ANVIL)('readVault (Anvil, fresh setup)', () => {
  beforeAll(async () => {
    setSnapshotStore(fileSnapshotStore())
    expect(await reset()).toBe(true)
  })

  it('reads the initial PUT vault', async () => {
    const s = await readVault()
    expect(s.mode).toBe('PUT')
    expect(s.tickUpper).toBeLessThan(s.tick)
    expect(s.feePips).toBe(3000)
    expect(s.fee).toEqual({ base: 3000, min: 500, max: 30000 })
    expect(s.tickSpacing).toBe(60)
    expect(s.canDeposit).toBe(true)
    expect(Math.abs(s.price - 2998.9)).toBeLessThan(1)
  })

  it('reads the curator, its settings and the owner’s limits', async () => {
    const { curator } = await readVault()
    expect(curator.address.toLowerCase()).toBe('0x70997970c51812dc3a010c7d01b50e0d17dc79c8')
    expect(curator.active).toEqual({ offsetTicks: 600, widthTicks: 1200 })
    expect(curator.pending).toBeNull()
    expect(curator.bounds).toEqual({ min: { offsetTicks: 300, widthTicks: 600 }, max: { offsetTicks: 1200, widthTicks: 2400 } })
  })

  it('uses the latest block timestamp, not the wall clock', async () => {
    const s = await readVault()
    const block = await publicClient.getBlock()
    expect(s.blockTimestamp).toBe(Number(block.timestamp))
  })
})
