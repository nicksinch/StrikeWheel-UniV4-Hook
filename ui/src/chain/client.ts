import { createPublicClient, createTestClient, createWalletClient, http, type Address } from 'viem'
import { privateKeyToAccount } from 'viem/accounts'
import { foundry } from 'viem/chains'
import deployment from '../../../deployments/31337.json'

export const RPC_URL = 'http://127.0.0.1:8545'

/** Anvil account #0: a public, well-known test key. Local chain only. */
export const account = privateKeyToAccount('0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80')

const transport = http(RPC_URL)
export const publicClient = createPublicClient({ chain: foundry, transport, pollingInterval: 500 })
export const walletClient = createWalletClient({ chain: foundry, transport, account })
export const testClient = createTestClient({ chain: foundry, transport, mode: 'anvil' })

export const addresses = deployment as { poolManager: Address; usdc: Address; hook: Address; router: Address }
