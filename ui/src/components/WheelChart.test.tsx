// @vitest-environment jsdom
import { cleanup, render } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import type { Point } from '../chain/history'
import type { VaultState } from '../chain/reads'
import { WheelChart } from './WheelChart'

afterEach(cleanup)

const pt = (i: number, tick: number, mode: 'PUT' | 'CALL' = 'PUT'): Point => ({
  i,
  block: BigInt(i + 1),
  ts: 1000 + i,
  tick,
  price: 1.0001 ** tick * 1e12,
  feePips: 3000,
  mode,
  tickLower: mode === 'PUT' ? -198060 : -195600,
  tickUpper: mode === 'PUT' ? -196860 : -194400,
})

const current = {
  tick: -196260,
  price: 2998.9,
  mode: 'PUT',
  tickLower: -198060,
  tickUpper: -196860,
} as VaultState

describe('WheelChart', () => {
  it('draws a green PUT band and the price line', () => {
    const { container } = render(<WheelChart points={[pt(0, -196260), pt(1, -196000), pt(2, -196300)]} current={current} />)
    const band = container.querySelector('[data-testid=band]')!
    expect(band.getAttribute('class')).toContain('put')
    expect(container.querySelector('path[data-testid=price]')).not.toBeNull()
  })

  it('colours the band amber once the vault is a CALL', () => {
    const { container } = render(
      <WheelChart points={[pt(0, -196260), pt(1, -199000, 'CALL')]} current={{ ...current, mode: 'CALL' }} />,
    )
    expect(container.querySelector('[data-testid=band]')!.getAttribute('class')).toContain('call')
  })

  it('with no history still shows the current band', () => {
    const { container } = render(<WheelChart points={[]} current={current} />)
    expect(container.querySelector('[data-testid=band]')).not.toBeNull()
  })
})
