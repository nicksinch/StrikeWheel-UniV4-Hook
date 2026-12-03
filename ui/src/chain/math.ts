import { encodeAbiParameters, keccak256, type Address, type Hex } from 'viem'

/** currency0 = native ETH (18 decimals), currency1 = USDC (6 decimals). */
const DECIMALS_SHIFT = 1e12

/** USDC per ETH at a pool tick. */
export function tickToPrice(tick: number): number {
  return Math.pow(1.0001, tick) * DECIMALS_SHIFT
}

/** Nearest tick for a USDC/ETH price, optionally rounded to a tick spacing. */
export function priceToTick(price: number, spacing = 1): number {
  const tick = Math.log(price / DECIMALS_SHIFT) / Math.log(1.0001)
  return Math.round(tick / spacing) * spacing
}

export type PoolKey = { currency0: Address; currency1: Address; fee: number; tickSpacing: number; hooks: Address }

export function poolId(key: PoolKey): Hex {
  return keccak256(
    encodeAbiParameters(
      [
        { type: 'address' },
        { type: 'address' },
        { type: 'uint24' },
        { type: 'int24' },
        { type: 'address' },
      ],
      [key.currency0, key.currency1, key.fee, key.tickSpacing, key.hooks],
    ),
  )
}

/** Storage slot of `pools[poolId]` in the PoolManager (StateLibrary.POOLS_SLOT = 6); its first word is slot0. */
export function poolStateSlot(id: Hex): Hex {
  return keccak256(encodeAbiParameters([{ type: 'bytes32' }, { type: 'uint256' }], [id, 6n]))
}

/** Slot0 packing: sqrtPriceX96 (160 bits) | tick (int24) | protocolFee (24) | lpFee (24). */
export function decodeSlot0(word: Hex): { sqrtPriceX96: bigint; tick: number } {
  const v = BigInt(word)
  const sqrtPriceX96 = v & ((1n << 160n) - 1n)
  let tick = Number((v >> 160n) & 0xffffffn)
  if (tick >= 0x800000) tick -= 0x1000000
  return { sqrtPriceX96, tick }
}

/** TickMath.getSqrtPriceAtTick, ported from v4-core (exact). */
export function sqrtPriceAtTick(tick: number): bigint {
  const absTick = BigInt(Math.abs(tick))
  if (absTick > 887272n) throw new Error('tick out of range')
  const mults: [bigint, bigint][] = [
    [0x2n, 0xfff97272373d413259a46990580e213an],
    [0x4n, 0xfff2e50f5f656932ef12357cf3c7fdccn],
    [0x8n, 0xffe5caca7e10e4e61c3624eaa0941cd0n],
    [0x10n, 0xffcb9843d60f6159c9db58835c926644n],
    [0x20n, 0xff973b41fa98c081472e6896dfb254c0n],
    [0x40n, 0xff2ea16466c96a3843ec78b326b52861n],
    [0x80n, 0xfe5dee046a99a2a811c461f1969c3053n],
    [0x100n, 0xfcbe86c7900a88aedcffc83b479aa3a4n],
    [0x200n, 0xf987a7253ac413176f2b074cf7815e54n],
    [0x400n, 0xf3392b0822b70005940c7a398e4b70f3n],
    [0x800n, 0xe7159475a2c29b7443b29c7fa6e889d9n],
    [0x1000n, 0xd097f3bdfd2022b8845ad8f792aa5825n],
    [0x2000n, 0xa9f746462d870fdf8a65dc1f90e061e5n],
    [0x4000n, 0x70d869a156d2a1b890bb3df62baf32f7n],
    [0x8000n, 0x31be135f97d08fd981231505542fcfa6n],
    [0x10000n, 0x9aa508b5b7a84e1c677de54f3e99bc9n],
    [0x20000n, 0x5d6af8dedb81196699c329225ee604n],
    [0x40000n, 0x2216e584f5fa1ea926041bedfe98n],
    [0x80000n, 0x48a170391f7dc42444e8fa2n],
  ]
  let ratio = absTick & 1n ? 0xfffcb933bd6fad37aa2d162d1a594001n : 1n << 128n
  for (const [bit, m] of mults) if (absTick & bit) ratio = (ratio * m) >> 128n
  if (tick > 0) ratio = ((1n << 256n) - 1n) / ratio
  return (ratio >> 32n) + (ratio % (1n << 32n) === 0n ? 0n : 1n)
}

/** A tick distance as a whole percentage of the price (1 tick = 0.01%, compounded). */
export const ticksPct = (ticks: number) => Math.round((Math.pow(1.0001, ticks) - 1) * 100)

/** "3% from the price, 6% wide" */
export const settingsText = (r: { offsetTicks: number; widthTicks: number }) =>
  `${ticksPct(Number(r.offsetTicks))}% from the price, ${ticksPct(Number(r.widthTicks))}% wide`

const nf = (digits: number) =>
  new Intl.NumberFormat('en-US', { minimumFractionDigits: digits, maximumFractionDigits: digits })

export const fmtUsd = (n: number, digits = 2) => nf(digits).format(n)
export const fmtEth = (n: number, digits = 4) => nf(digits).format(n)
/** Fee in pips (1e-6) → percent with two decimals. */
export const fmtPct = (pips: number) => `${(pips / 1e4).toFixed(2)}%`

export type Range = { mode: 'PUT' | 'CALL'; tickLower: number; tickUpper: number }

/**
 * Where the next option goes once the current one is fully crossed, mirroring Strikewheel._flip and RangeMath.
 * Flips are strike-anchored: a crossed PUT's price is below its lower edge, so the CALL is placed from that edge
 * (`max(tick, tickLower)`), and a crossed CALL's PUT from the CALL's upper edge. So it doesn't depend on how far
 * the crossing swap overshoots.
 */
export function nextRangeAfterFlip(r: Range, s: { offsetTicks: number; widthTicks: number }, spacing: number): Range {
  if (r.mode === 'PUT') {
    const lower = Math.ceil((r.tickLower + s.offsetTicks) / spacing) * spacing
    return { mode: 'CALL', tickLower: lower, tickUpper: lower + s.widthTicks }
  }
  const upper = Math.floor((r.tickUpper - s.offsetTicks) / spacing) * spacing
  return { mode: 'PUT', tickLower: upper - s.widthTicks, tickUpper: upper }
}
