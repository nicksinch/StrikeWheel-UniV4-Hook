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
    expect(s.canDeposit).toBe(true)
    expect(Math.abs(s.price - 2998.9)).toBeLessThan(1)
  })

  it('uses the latest block timestamp, not the wall clock', async () => {
    const s = await readVault()
    const block = await publicClient.getBlock()
    expect(s.blockTimestamp).toBe(Number(block.timestamp))
  })
})
