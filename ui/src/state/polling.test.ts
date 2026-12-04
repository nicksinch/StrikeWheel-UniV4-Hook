import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { latestOnly, startBlockPoller } from './polling'

describe('startBlockPoller', () => {
  beforeEach(() => vi.useFakeTimers())
  afterEach(() => vi.useRealTimers())

  it('fires on every change of block number, including a revert to a lower block', async () => {
    const seq = [10n, 10n, 12n, 5n]
    let k = 0
    const seen: bigint[] = []
    const stop = startBlockPoller({
      getBlockNumber: async () => seq[Math.min(k++, seq.length - 1)],
      onChange: (n) => seen.push(n),
      onError: () => {},
      intervalMs: 500,
    })
    await vi.advanceTimersByTimeAsync(2000)
    stop()
    expect(seen).toEqual([10n, 12n, 5n])
  })

  it('reports errors (chain down) and recovers', async () => {
    let up = false
    const errors: unknown[] = []
    const seen: bigint[] = []
    const stop = startBlockPoller({
      getBlockNumber: async () => {
        if (!up) throw new Error('ECONNREFUSED')
        return 1n
      },
      onChange: (n) => seen.push(n),
      onError: (e) => errors.push(e),
      intervalMs: 500,
    })
    await vi.advanceTimersByTimeAsync(600)
    up = true
    await vi.advanceTimersByTimeAsync(600)
    stop()
    expect(errors.length).toBeGreaterThan(0)
    expect(seen).toEqual([1n])
  })
})

describe('latestOnly', () => {
  it('drops the result of a call that finished after a newer call', async () => {
    const applied: string[] = []
    let release!: () => void
    const slow = new Promise<void>((r) => (release = r))
    const load = latestOnly(async (label: string, wait?: Promise<void>) => {
      if (wait) await wait
      return label
    })
    const first = load('old', slow).then((r) => r.fresh && applied.push(r.value))
    await load('new').then((r) => r.fresh && applied.push(r.value))
    release()
    await first
    expect(applied).toEqual(['new'])
  })
})
