import { addresses, account, publicClient } from './client'
import { poolManagerAbi, strikewheelAbi } from './abi'
import { decodeSlot0, poolId, poolStateSlot, tickToPrice, type PoolKey } from './math'

export type Mode = 'PUT' | 'CALL'

/** The part of the range settings the demo's curator tunes. */
export type RangeSettings = { offsetTicks: number; widthTicks: number }

export type CuratorState = {
  address: `0x${string}`
  active: RangeSettings
  /** Queued by the curator; applies at the next flip or roll. */
  pending: RangeSettings | null
  /** The owner's limits for the curator. */
  bounds: { min: RangeSettings; max: RangeSettings }
}

export type VaultState = {
  blockNumber: bigint
  blockTimestamp: number
  tick: number
  price: number
  mode: Mode
  tickLower: number
  tickUpper: number
  epochExpiry: number
  feePips: number
  /** Fee clamp and calm-market fee from the hook's fee parameters, in pips. */
  fee: { base: number; min: number; max: number }
  volTicks: number
  canRoll: boolean
  canDeposit: boolean
  totalShares: bigint
  myShares: bigint
  holdingsEth: bigint
  holdingsUsdc: bigint
  valueUsdc: number
  curator: CuratorState
  tickSpacing: number
}

let keyCache: { key: PoolKey; id: `0x${string}`; slot: `0x${string}` } | null = null

export async function getPoolKey() {
  if (!keyCache) {
    const key = (await publicClient.readContract({
      address: addresses.hook,
      abi: strikewheelAbi,
      functionName: 'poolKey',
    })) as PoolKey
    const id = poolId(key)
    keyCache = { key, id, slot: poolStateSlot(id) }
  }
  return keyCache
}

/** Reads everything the page shows, all pinned to one block. */
export async function readVault(): Promise<VaultState> {
  const block = await publicClient.getBlock()
  const blockNumber = block.number
  const { slot, key } = await getPoolKey()
  const hook = { address: addresses.hook, abi: strikewheelAbi, blockNumber } as const
  const read = <T>(functionName: string, args: unknown[] = []) =>
    publicClient.readContract({ ...hook, functionName, args } as never) as Promise<T>

  const [slot0, mode, tickLower, tickUpper, epochExpiry, fee, vol, canRoll, canDeposit, totalShares, myShares] =
    await Promise.all([
      publicClient.readContract({
        address: addresses.poolManager,
        abi: poolManagerAbi,
        functionName: 'extsload',
        args: [slot],
        blockNumber,
      }),
      read<number>('mode'),
      read<number>('tickLower'),
      read<number>('tickUpper'),
      read<bigint>('epochExpiry'),
      read<number>('currentFee'),
      read<bigint>('currentVolatilityTicks'),
      read<boolean>('canRoll'),
      read<boolean>('canDeposit'),
      read<bigint>('totalSupply'),
      read<bigint>('balanceOf', [account.address]),
    ])
  type P = readonly [number, number, number, number]
  type B = { min: { offsetTicks: number; widthTicks: number }; max: { offsetTicks: number; widthTicks: number } }
  const [[holdingsEth, holdingsUsdc], fp, curatorAddr, active, pending, hasPending, bounds] = await Promise.all([
    read<[bigint, bigint]>('previewWithdraw', [totalShares]),
    read<readonly number[]>('feeParams'),
    read<`0x${string}`>('curator'),
    read<P>('params'),
    read<P>('pendingParams'),
    read<boolean>('hasPendingParams'),
    read<B>('paramBounds'),
  ])
  const pick = (p: { offsetTicks: number; widthTicks: number }) => ({ offsetTicks: p.offsetTicks, widthTicks: p.widthTicks })
  const { tick } = decodeSlot0(slot0)
  const price = tickToPrice(tick)
  return {
    blockNumber,
    blockTimestamp: Number(block.timestamp),
    tick,
    price,
    mode: mode === 0 ? 'PUT' : 'CALL',
    tickLower,
    tickUpper,
    epochExpiry: Number(epochExpiry),
    feePips: fee,
    fee: { base: fp[0], min: fp[1], max: fp[2] },
    volTicks: Number(vol),
    canRoll,
    canDeposit,
    totalShares,
    myShares,
    holdingsEth,
    holdingsUsdc,
    valueUsdc: Number(holdingsUsdc) / 1e6 + (Number(holdingsEth) / 1e18) * price,
    tickSpacing: Number(key.tickSpacing),
    curator: {
      address: curatorAddr,
      active: { offsetTicks: active[0], widthTicks: active[1] },
      pending: hasPending ? { offsetTicks: pending[0], widthTicks: pending[1] } : null,
      bounds: { min: pick(bounds.min), max: pick(bounds.max) },
    },
  }
}
