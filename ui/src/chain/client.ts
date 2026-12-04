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

/** Anvil account #1 (public test key): the demo's curator, a different key from the owner (#0). */
export const curatorAccount = privateKeyToAccount('0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d')
export const curatorWallet = createWalletClient({ chain: foundry, transport, account: curatorAccount })

export const addresses = deployment as { poolManager: Address; usdc: Address; hook: Address; router: Address }
