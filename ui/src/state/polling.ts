type PollerOpts = {
  getBlockNumber: () => Promise<bigint>
  onChange: (n: bigint) => void
  onError: (e: unknown) => void
  intervalMs: number
}

/**
 * Polls the block number and calls `onChange` whenever it differs from the last one seen, in either direction:
 * `evm_revert` (Reset) and an Anvil restart move it backwards, which viem's watchBlockNumber ignores.
 */
export function startBlockPoller({ getBlockNumber, onChange, onError, intervalMs }: PollerOpts): () => void {
  let last: bigint | null = null
  let stopped = false
  let timer: ReturnType<typeof setTimeout> | undefined
  const tick = async () => {
    try {
      const n = await getBlockNumber()
      if (!stopped && n !== last) {
        last = n
        onChange(n)
      }
    } catch (e) {
      last = null // force a refresh when the chain comes back
      if (!stopped) onError(e)
    }
    if (!stopped) timer = setTimeout(tick, intervalMs)
  }
  tick()
  return () => {
    stopped = true
    clearTimeout(timer)
  }
}

/** Wraps an async loader so callers can tell whether a result is still the newest one requested. */
export function latestOnly<A extends unknown[], T>(fn: (...args: A) => Promise<T>) {
  let seq = 0
  return async (...args: A): Promise<{ value: T; fresh: boolean }> => {
    const mine = ++seq
    const value = await fn(...args)
    return { value, fresh: mine === seq }
  }
}
