import { readFileSync, writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

const SNAPSHOT_FILE = fileURLToPath(new URL('../../deployments/31337.snapshot', import.meta.url))
const RPC = 'http://127.0.0.1:8545'

async function rpc(method: string, params: unknown[] = []) {
  const res = await fetch(RPC, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
  })
  return (await res.json()).result
}

/** With ANVIL=1, start every test run from the post-setup state that ./ui/demo.sh snapshotted. */
export default async function setup() {
  if (!process.env.ANVIL) return
  const id = readFileSync(SNAPSHOT_FILE, 'utf8').trim()
  if (!(await rpc('evm_revert', [id]))) {
    throw new Error(`Anvil snapshot ${id} is gone. Restart with: SETUP_ONLY=1 ./ui/demo.sh`)
  }
  // Anvil consumes a snapshot on revert: take a new one and record it for the next run (and for the UI's Reset).
  writeFileSync(SNAPSHOT_FILE, String(await rpc('evm_snapshot')))
}
