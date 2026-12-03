// @vitest-environment jsdom
import { cleanup, render, screen } from '@testing-library/react'
import { afterEach, expect, it } from 'vitest'
import type { VaultState } from '../chain/reads'
import { VaultPanel } from './VaultPanel'

afterEach(cleanup)

const s = {
  mode: 'PUT',
  price: 3000,
  holdingsEth: 0n,
  holdingsUsdc: 100_000_000_000n,
  valueUsdc: 100_000,
  totalShares: 1n,
  myShares: 1n,
  epochExpiry: 2_000,
  blockTimestamp: 1_000,
  canRoll: false,
} as VaultState

it('shows the premium the vault has earned from swap fees', () => {
  render(<VaultPanel s={s} premiumUsd={2400.4} />)
  expect(screen.getByText('Premium earned')).toBeTruthy()
  expect(screen.getByText('$2,400')).toBeTruthy()
})
