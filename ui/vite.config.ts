/// <reference types="vitest/config" />
import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

export default defineConfig({
  plugins: [react()],
  // The app imports ../deployments/31337.json (written by the Foundry scripts).
  server: { fs: { allow: ['..'] }, port: 5173 },
  test: { environment: 'node', globalSetup: ['./test/anvil-global-setup.ts'], exclude: ['**/node_modules/**', 'src/zz-*'], testTimeout: 60_000, hookTimeout: 60_000, fileParallelism: false },
})
