import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { decodeError } from '../chain/actions'
import { publicClient } from '../chain/client'
import { buildHistory, loadLogs, type Point, type TimelineItem } from '../chain/history'
import { readVault, type VaultState } from '../chain/reads'
import { latestOnly, startBlockPoller } from './polling'

export type Strikewheel = {
  state: VaultState | null
  points: Point[]
  timeline: TimelineItem[]
  /** Swap fees the vault has earned since deployment, in USDC. */
  premiumUsd: number
  busy: string | null
  error: string | null
  offline: boolean
  run(label: string, fn: () => Promise<unknown>): Promise<boolean>
  note(item: TimelineItem): void
  clearNotes(): void
  setError(msg: string | null): void
}

/** Live vault state + history rebuilt from chain logs on every new block. */
export function useStrikewheel(): Strikewheel {
  const [state, setState] = useState<VaultState | null>(null)
  const [points, setPoints] = useState<Point[]>([])
  const [chainTimeline, setChainTimeline] = useState<TimelineItem[]>([])
  const [premiumUsd, setPremiumUsd] = useState(0)
  const [notes, setNotes] = useState<TimelineItem[]>([])
  const [busy, setBusy] = useState<string | null>(null)
  const [error, setErrorState] = useState<string | null>(null)
  const [offline, setOffline] = useState(false)
  const errorTimer = useRef<ReturnType<typeof setTimeout>>(undefined)

  const setError = useCallback((msg: string | null) => {
    setErrorState(msg)
    clearTimeout(errorTimer.current)
    if (msg) errorTimer.current = setTimeout(() => setErrorState(null), 4000)
  }, [])

  // Refreshes overlap (a new block during a run); only the newest one may write state.
  const load = useMemo(() => latestOnly(() => Promise.all([readVault(), loadLogs()])), [])

  const refresh = useCallback(async () => {
    try {
      const { value: [s, logs], fresh } = await load()
      if (!fresh) return
      const h = buildHistory(logs)
      setState(s)
      setPoints(h.points)
      setChainTimeline(h.timeline)
      setPremiumUsd(h.premiumUsd)
      setOffline(false)
    } catch {
      setOffline(true)
    }
  }, [load])

  useEffect(
    () =>
      startBlockPoller({
        getBlockNumber: () => publicClient.getBlockNumber({ cacheTime: 0 }),
        onChange: () => refresh(),
        onError: () => setOffline(true),
        intervalMs: 500,
      }),
    [refresh],
  )

  const run = useCallback(
    async (label: string, fn: () => Promise<unknown>) => {
      setBusy(label)
      try {
        await fn()
        return true
      } catch (e) {
        setError(decodeError(e))
        return false
      } finally {
        setBusy(null)
        await refresh()
      }
    },
    [refresh, setError],
  )

  const timeline = [...chainTimeline, ...notes].sort((a, b) => (a.block === b.block ? 0 : a.block < b.block ? -1 : 1))

  return {
    state,
    points,
    timeline,
    premiumUsd,
    busy,
    error,
    offline,
    run,
    note: (item) => setNotes((n) => [...n, item]),
    clearNotes: () => setNotes([]),
    setError,
  }
}
