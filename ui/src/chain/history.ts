import type { Hex } from 'viem'
import { parseAbi } from 'viem'
import { poolManagerAbi, strikewheelAbi } from './abi'
import { addresses, publicClient } from './client'
import { fmtEth, fmtPct, fmtUsd, settingsText, tickToPrice } from './math'
import { getPoolKey, type Mode } from './reads'

/** A decoded log from the PoolManager (Initialize, Swap) or the hook, as viem's getLogs returns it. */
export type ChainLog = {
  eventName: string
  args: Record<string, unknown>
  blockNumber: bigint
  logIndex: number
  transactionHash: Hex
  blockTimestamp?: number
}

export type Marker = 'flip' | 'roll' | 'deposit' | 'withdraw'

export type Point = {
  i: number
  block: bigint
  ts: number
  tick: number
  price: number
  feePips: number
  mode: Mode
  tickLower: number
  tickUpper: number
  /** A flip or roll (on the range placement it produced), or a deposit / withdrawal. */
  marker?: Marker
}

export type TimelineKind =
  | 'Deposit'
  | 'Withdraw'
  | 'Flipped'
  | 'Rolled'
  | 'RangePlaced'
  | 'VolatilityUpdated'
  | 'TimeTravel'
  | 'ParamsQueued'
  | 'ParamsApplied'
  | 'ParamsDiscarded'

export type TimelineItem = { block: bigint; ts: number; kind: TimelineKind; caption: string; tx?: Hex }

const modeOf = (m: unknown): Mode => (Number(m) === 0 ? 'PUT' : 'CALL')
const usd = (raw: unknown) => fmtUsd(Number(raw as bigint) / 1e6, 0)
const eth = (raw: unknown) => fmtEth(Number(raw as bigint) / 1e18)
const priceAt = (tick: unknown) => fmtUsd(tickToPrice(Number(tick)), 0)

type Range = { mode: Mode; tickLower: number; tickUpper: number }

const across = (r: Range) => `${priceAt(r.tickLower)}–${priceAt(r.tickUpper)}`

/**
 * Plain-English one-liner for a timeline event. `mode` is the vault's mode before the event; `crossed` is the range a
 * flip crossed (the vault traded across all of it, not at the post-swap price, which can overshoot far past it).
 */
export function captionFor(log: ChainLog, mode: Mode, crossed?: Range): string {
  const a = log.args
  switch (log.eventName) {
    case 'Deposit':
      return mode === 'PUT'
        ? `Deposited ${usd(a.amount1)} USDC → vault sells a cash-secured PUT`
        : `Deposited ${eth(a.amount0)} ETH → vault sells a covered CALL`
    case 'Withdraw':
      return `Withdrew ${usd(a.amount1)} USDC + ${eth(a.amount0)} ETH`
    case 'Flipped':
      if (!crossed) return modeOf(a.newMode) === 'CALL' ? 'PUT assigned: vault now sells a covered CALL' : 'CALL called away: back to selling a PUT'
      return modeOf(a.newMode) === 'CALL'
        ? `PUT assigned across ${across(crossed)}: vault bought ETH and now sells a covered CALL`
        : `CALL called away across ${across(crossed)}: vault sold its ETH and is back to selling a PUT`
    case 'Rolled':
      return `Epoch expired untouched → ${modeOf(a.mode)} rolled toward the price`
    case 'VolatilityUpdated':
      return `Volatility ${fmtUsd(Number(a.volatility as bigint) / 1e6, 0)} ticks → swap fee ${fmtPct(Number(a.fee))}`
    case 'ParamsQueued':
      return `Curator queued: ${settingsText(a.params as never)} · applies at the next flip or roll`
    case 'ParamsApplied':
      return `Curator’s settings now active: ${settingsText(a.params as never)}`
    case 'ParamsDiscarded':
      return 'Curator’s queued settings dropped: outside the owner’s limits'
    case 'RangePlaced':
      return `${modeOf(a.mode)} range placed at ${priceAt(a.tickLower)} – ${priceAt(a.tickUpper)} USDC/ETH`
    default:
      return log.eventName
  }
}

/**
 * Swap fee the vault earned on one swap, in USDC. The hook is the pool's only LP, so the whole LP fee goes to the
 * vault; a swap through the empty space outside the range trades nothing and earns nothing. Amounts are from the
 * trader's side (negative = paid in); the fee (pips) is charged on what was paid in. ETH paid in is valued at the
 * swap's own average price (USDC out / ETH in).
 */
export function swapPremiumUsd(a: Record<string, unknown>): number {
  const a0 = BigInt((a.amount0 as bigint | undefined) ?? 0n)
  const a1 = BigInt((a.amount1 as bigint | undefined) ?? 0n)
  const rate = Number(a.fee ?? 0) / 1e6
  if (a1 < 0n) return (Number(-a1) / 1e6) * rate
  if (a0 < 0n) {
    const ethIn = Number(-a0) / 1e18
    const price = a1 > 0n ? Number(a1) / 1e6 / ethIn : tickToPrice(Number(a.tick))
    return ethIn * price * rate
  }
  return 0
}

const TIMELINE: TimelineKind[] = [
  'Deposit',
  'Withdraw',
  'Flipped',
  'Rolled',
  'RangePlaced',
  'VolatilityUpdated',
  'ParamsQueued',
  'ParamsApplied',
  'ParamsDiscarded',
]

/** Rebuilds the chart series and the timeline from chain logs (any order; sorted here). Pure. */
export function buildHistory(logs: ChainLog[]): { points: Point[]; timeline: TimelineItem[]; premiumUsd: number } {
  const sorted = [...logs].sort((x, y) =>
    x.blockNumber === y.blockNumber ? x.logIndex - y.logIndex : x.blockNumber < y.blockNumber ? -1 : 1,
  )
  const points: Point[] = []
  const timeline: TimelineItem[] = []
  let tick: number | null = null
  let fee = 0
  let range: Range | null = null
  // the range in force before each transaction's first RangePlaced (a flip's caption names the range it crossed)
  const rangeBeforeTx = new Map<Hex, Range | null>()
  // The hook emits RangePlaced before Flipped/Rolled in the same transaction, so find those transactions first.
  const markerByTx = new Map<Hex, 'flip' | 'roll'>()
  const premiumByTx = new Map<Hex, number>()
  let premiumUsd = 0
  for (const l of sorted) {
    if (l.eventName === 'Swap') {
      const p = swapPremiumUsd(l.args)
      premiumUsd += p
      premiumByTx.set(l.transactionHash, (premiumByTx.get(l.transactionHash) ?? 0) + p)
    }
    if (l.eventName === 'Flipped') markerByTx.set(l.transactionHash, 'flip')
    if (l.eventName === 'Rolled') markerByTx.set(l.transactionHash, 'roll')
  }

  const push = (l: ChainLog, marker?: Marker) => {
    if (tick === null || range === null) return
    points.push({
      i: points.length,
      block: l.blockNumber,
      ts: l.blockTimestamp ?? 0,
      tick,
      price: tickToPrice(tick),
      feePips: fee,
      ...range,
      ...(marker ? { marker } : {}),
    })
  }

  for (const l of sorted) {
    const a = l.args
    const modeBefore = range?.mode ?? 'PUT'
    switch (l.eventName) {
      case 'Initialize':
        tick = Number(a.tick)
        break
      case 'Swap':
        tick = Number(a.tick)
        fee = Number(a.fee)
        push(l)
        break
      case 'VolatilityUpdated':
        fee = Number(a.fee)
        break
      case 'Deposit':
        push(l, 'deposit')
        break
      case 'Withdraw':
        push(l, 'withdraw')
        break
      case 'Rolled':
        tick = Number(a.tick)
        break
      case 'RangePlaced':
        if (!rangeBeforeTx.has(l.transactionHash)) rangeBeforeTx.set(l.transactionHash, range)
        range = { mode: modeOf(a.mode), tickLower: Number(a.tickLower), tickUpper: Number(a.tickUpper) }
        push(l, markerByTx.get(l.transactionHash))
        break
    }
    if (TIMELINE.includes(l.eventName as TimelineKind)) {
      const partOfFlipOrRoll = l.eventName === 'RangePlaced' && markerByTx.has(l.transactionHash)
      const quietSample = l.eventName === 'VolatilityUpdated' && BigInt(a.sampleTicks as bigint) === 0n
      if (!partOfFlipOrRoll && !quietSample) {
        let caption = captionFor(
          l,
          modeBefore,
          (rangeBeforeTx.has(l.transactionHash) ? rangeBeforeTx.get(l.transactionHash) : range) ?? undefined,
        )
        const earned = l.eventName === 'Flipped' ? (premiumByTx.get(l.transactionHash) ?? 0) : 0
        if (earned >= 0.5) caption += ` · +$${fmtUsd(earned, 0)} premium`
        timeline.push({
          block: l.blockNumber,
          ts: l.blockTimestamp ?? 0,
          kind: l.eventName as TimelineKind,
          caption,
          tx: l.transactionHash,
        })
      }
    }
  }
  return { points, timeline, premiumUsd }
}

const initializeAbi = parseAbi([
  'event Initialize(bytes32 indexed id, address indexed currency0, address indexed currency1, uint24 fee, int24 tickSpacing, address hooks, uint160 sqrtPriceX96, int24 tick)',
])

/** All logs the page needs, from block 0 (a local demo chain is small). */
export async function loadLogs(): Promise<ChainLog[]> {
  const { id } = await getPoolKey()
  const [pool, init, hook] = await Promise.all([
    publicClient.getContractEvents({
      address: addresses.poolManager,
      abi: poolManagerAbi,
      eventName: 'Swap',
      args: { id },
      fromBlock: 0n,
    }),
    publicClient.getContractEvents({
      address: addresses.poolManager,
      abi: initializeAbi,
      eventName: 'Initialize',
      args: { id },
      fromBlock: 0n,
    }),
    publicClient.getContractEvents({ address: addresses.hook, abi: strikewheelAbi, fromBlock: 0n }),
  ])
  return [...pool, ...init, ...hook].map((l) => {
    const raw = l as unknown as { blockTimestamp?: bigint | string | number }
    return {
      eventName: l.eventName,
      args: l.args as Record<string, unknown>,
      blockNumber: l.blockNumber,
      logIndex: l.logIndex,
      transactionHash: l.transactionHash,
      blockTimestamp: raw.blockTimestamp === undefined ? undefined : Number(BigInt(raw.blockTimestamp)),
    }
  })
}
