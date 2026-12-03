import { describe, expect, it } from 'vitest'
import { storySteps } from './story'

describe('story mode', () => {
  it('has the nine video steps in order', () => {
    expect(storySteps.map((s) => s.title)).toEqual([
      'The idea',
      'Deposit → sell a PUT',
      'Volatility raises the premium',
      'Price falls through the PUT',
      'Assigned: now a covered CALL',
      'Price rises through the CALL',
      'Calm market: fee decays',
      'Untouched epochs roll',
      'Withdraw',
    ])
  })

  it('steps 0 and 4 only narrate', () => {
    expect(storySteps[0].action).toBeUndefined()
    expect(storySteps[4].action).toBeUndefined()
    expect(storySteps.filter((s) => s.action).length).toBe(7)
  })

  it('the assignment caption states the contract’s guarantee, not a parameter-dependent one', () => {
    // Strikewheel anchors the CALL to the PUT's lower strike (README "Price manipulation"); "cost basis" only holds
    // for some offset/width settings.
    expect(storySteps[4].caption).not.toMatch(/cost basis/)
    expect(storySteps[4].caption).toMatch(/above the PUT’s lower strike/)
  })

  it('captions fit on two lines', () => {
    for (const s of storySteps) expect(s.caption.length).toBeLessThanOrEqual(190)
  })
})

describe.skipIf(!process.env.ANVIL)('story mode on Anvil', () => {
  it('plays every step without an error and ends with the shares withdrawn', async () => {
    const { reset, setSnapshotStore } = await import('./chain/actions')
    const { readVault } = await import('./chain/reads')
    const { fileSnapshotStore } = await import('../test/fileSnapshotStore')
    setSnapshotStore(fileSnapshotStore())
    expect(await reset()).toBe(true)
    const errors: string[] = []
    const modes: string[] = []
    const sw = {
      state: null,
      run: async (label: string, fn: () => Promise<unknown>) => {
        try {
          await fn()
          return true
        } catch (e) {
          errors.push(`${label}: ${(e as Error).message}`)
          return false
        }
      },
      note: () => {},
    } as never
    for (const step of storySteps) {
      if (step.action) await step.action(sw)
      modes.push((await readVault()).mode)
    }
    expect(errors).toEqual([])
    expect(modes).toEqual(['PUT', 'PUT', 'PUT', 'CALL', 'CALL', 'PUT', 'PUT', 'PUT', 'PUT'])
    expect((await readVault()).myShares).toBe(0n)
  })
})
