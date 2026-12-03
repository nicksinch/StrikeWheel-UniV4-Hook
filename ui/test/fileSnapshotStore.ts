import { readFileSync, writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import type { SnapshotStore } from '../src/chain/actions'

const FILE = fileURLToPath(new URL('../../deployments/31337.snapshot', import.meta.url))

/** Tests: keep the launcher's snapshot file current, so the next run (and the UI's Reset) can still revert. */
export const fileSnapshotStore = (): SnapshotStore => ({
  get: () => readFileSync(FILE, 'utf8').trim() || null,
  set: (id) => writeFileSync(FILE, id),
})
