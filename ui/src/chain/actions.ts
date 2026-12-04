import { BaseError, ContractFunctionRevertedError, type Hex, type TransactionReceipt } from 'viem'
import initialSnapshot from '../../../deployments/31337.snapshot?raw'
import { strikewheelAbi, swapRouterAbi } from './abi'
import { account, addresses, curatorWallet, publicClient, testClient, walletClient } from './client'
import { sqrtPriceAtTick } from './math'
import { getPoolKey, readVault, type RangeSettings } from './reads'

// ---------------------------------------------------------------------------------------------------------------
// Snapshot id storage (Anvil consumes a snapshot when you revert to it, so the id changes after every reset)
// ---------------------------------------------------------------------------------------------------------------

/** `fallback`: an id to try when the stored one is stale (the launcher's file, after a test run or a restart). */
export type SnapshotStore = { get(): string | null; set(id: string): void; fallback?(): string | null }

export function memorySnapshotStore(initial: string | null = null): SnapshotStore {
  let id = initial
  return { get: () => id, set: (v) => void (id = v) }
}

const KEY = 'strikewheel.snapshot'
const browserStore: SnapshotStore = {
  get: () => localStorage.getItem(KEY) ?? (initialSnapshot.trim() || null),
  set: (id) => localStorage.setItem(KEY, id),
  fallback: () => initialSnapshot.trim() || null,
}

let store: SnapshotStore = typeof localStorage === 'undefined' ? memorySnapshotStore() : browserStore
export const setSnapshotStore = (s: SnapshotStore) => void (store = s)

/** Reverts Anvil to the post-setup snapshot and takes a new one. False if the snapshot is gone (Anvil restarted). */
export async function reset(): Promise<boolean> {
  const ids = [store.get(), store.fallback?.() ?? null].filter((x, k, all): x is string => !!x && all.indexOf(x) === k)
  for (const id of ids) {
    if (await revertTo(id)) {
      store.set(await testClient.snapshot())
      return true
    }
  }
  return false
}

async function revertTo(id: string): Promise<boolean> {
  try {
    return (await testClient.request({ method: 'evm_revert', params: [id as Hex] } as never)) as boolean
  } catch {
    return false
  }
}

// ---------------------------------------------------------------------------------------------------------------
// Transactions
// ---------------------------------------------------------------------------------------------------------------

async function send(
  request: Parameters<typeof walletClient.writeContract>[0],
  wallet: typeof walletClient = walletClient,
): Promise<TransactionReceipt> {
  // simulate first so reverts surface with a decoded error name
  await publicClient.simulateContract({ ...request, account: wallet.account } as never)
  const hash = await wallet.writeContract(request)
  return publicClient.waitForTransactionReceipt({ hash })
}

/**
 * Anvil mines on demand, so the latest block can be hours old while the next one lands at wall-clock time; after
 * time travel the chain is instead ahead of the wall clock. Take the later of the two, plus a day.
 */
async function deadline(): Promise<bigint> {
  const block = await publicClient.getBlock()
  const wall = BigInt(Math.floor(Date.now() / 1000))
  return (block.timestamp > wall ? block.timestamp : wall) + 86_400n
}

const hook = { address: addresses.hook, abi: strikewheelAbi } as const

export async function deposit(usdcAmount: bigint): Promise<TransactionReceipt> {
  const can = await publicClient.readContract({ ...hook, functionName: 'canDeposit' })
  if (!can) throw new Error('DepositUnavailable')
  const liquidity = await publicClient.readContract({ ...hook, functionName: 'liquidityForAmount', args: [usdcAmount] })
  const [, q0, q1] = await publicClient.readContract({ ...hook, functionName: 'previewDeposit', args: [liquidity] })
  // Small buffers, like script/02_DemoWheel.s.sol: the idle charge can differ by a few wei. Excess ETH is refunded.
  return send({
    ...hook,
    functionName: 'deposit',
    args: [liquidity, q1 + 1_000_000n, account.address, await deadline()],
    value: q0 + 10n ** 16n,
  } as never)
}

export async function withdrawAll(): Promise<TransactionReceipt | null> {
  const shares = await publicClient.readContract({ ...hook, functionName: 'balanceOf', args: [account.address] })
  if (shares === 0n) return null
  return send({ ...hook, functionName: 'withdraw', args: [shares, 0n, 0n, account.address, await deadline()] } as never)
}

/** Exact-input swap that moves the price to `target` (stops there if liquidity runs out first). */
export async function swapToTick(target: number): Promise<TransactionReceipt | null> {
  const { tick } = await readVault()
  if (target === tick) return null
  const zeroForOne = target < tick
  const amountIn = zeroForOne ? 1000n * 10n ** 18n : 1_000_000n * 10n ** 6n
  const { key } = await getPoolKey()
  return send({
    address: addresses.router,
    abi: swapRouterAbi,
    functionName: 'swap',
    args: [
      key,
      { zeroForOne, amountSpecified: -amountIn, sqrtPriceLimitX96: sqrtPriceAtTick(target) },
      { takeClaims: false, settleUsingBurn: false },
      '0x',
    ],
    value: zeroForOne ? amountIn : 0n,
  } as never)
}

export async function movePct(pct: number) {
  const { tick } = await readVault()
  return swapToTick(tick + Math.round(Math.log(1 + pct) / Math.log(1.0001)))
}

export async function crashThroughPut() {
  const s = await readVault()
  if (s.mode !== 'PUT') throw new Error('NotPut')
  return swapToTick(s.tickLower - 600)
}

export async function rallyThroughCall() {
  const s = await readVault()
  if (s.mode !== 'CALL') throw new Error('NotCall')
  return swapToTick(s.tickUpper + 600)
}

/** Four back-and-forth moves of 400 ticks (one per block), then a block so the last move is sampled. */
export async function choppy() {
  const { tick: start } = await readVault()
  for (let i = 0; i < 4; i++) await swapToTick(i % 2 === 0 ? start + 400 : start)
  await testClient.mine({ blocks: 1 })
}

export async function timeTravel(seconds: number) {
  await testClient.increaseTime({ seconds })
  await testClient.mine({ blocks: 1 })
}

export async function roll(): Promise<TransactionReceipt> {
  const can = await publicClient.readContract({ ...hook, functionName: 'canRoll' })
  if (!can) throw new Error('NothingToRoll')
  return send({ ...hook, functionName: 'roll' } as never)
}

/**
 * Signed by the curator's key: queue a new distance from the price and range width. Nothing moves now; the hook
 * applies them at the next flip or roll. Roll step and epoch length stay as they are.
 */
export async function queueCuratorSettings(r: RangeSettings): Promise<TransactionReceipt> {
  const [, , maxRollStepTicks, epochLength] = await publicClient.readContract({ ...hook, functionName: 'params' })
  return send(
    {
      ...hook,
      functionName: 'setPendingParams',
      args: [{ offsetTicks: r.offsetTicks, widthTicks: r.widthTicks, maxRollStepTicks, epochLength }],
    } as never,
    curatorWallet as unknown as typeof walletClient,
  )
}

const EXPLAIN: Record<string, string> = {
  OutOfBounds: 'Refused by the hook: outside the owner’s limits',
  NotCurator: 'Refused by the hook: only the curator can do that',
  NothingToRoll: 'Nothing to roll yet: the epoch hasn’t expired',
  DepositUnavailable: 'Deposits open only while the range is untouched',
  Expired: 'The transaction’s deadline passed',
}

/** A sentence for the hook's refusals, keeping the contract error name in brackets. */
export function explainError(name: string): string {
  return EXPLAIN[name] ? `${EXPLAIN[name]} (${name})` : name
}

/** Short human-readable reason for a failed action. */
export function decodeError(e: unknown): string {
  if (e instanceof BaseError) {
    const reverted = e.walk((x) => x instanceof ContractFunctionRevertedError)
    if (reverted instanceof ContractFunctionRevertedError) return explainError(reverted.data?.errorName ?? reverted.shortMessage)
    return e.shortMessage
  }
  return explainError(e instanceof Error ? e.message : String(e))
}
