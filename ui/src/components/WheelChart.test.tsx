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
  holdingsEth: 0n,
  holdingsUsdc: 100_000_000_000n,
} as VaultState
const empty = { ...current, holdingsUsdc: 0n }

const text = (c: HTMLElement) => c.textContent ?? ''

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

describe('WheelChart: what the band holds and where it sits', () => {
  it('an empty vault draws an unfilled range that asks for a deposit', () => {
    const { container } = render(<WheelChart points={[]} current={empty} />)
    expect(container.querySelector('[data-testid=band]')!.getAttribute('class')).toContain('empty')
    expect(text(container)).toContain('PUT range · empty')
  })

  it('a funded PUT is labelled with the USDC it holds', () => {
    const { container } = render(<WheelChart points={[]} current={current} />)
    expect(container.querySelector('[data-testid=band]')!.getAttribute('class')).not.toContain('empty')
    expect(text(container)).toContain('PUT · 100,000 USDC')
  })

  it('a funded CALL is labelled with the ETH it holds', () => {
    const call = { ...current, mode: 'CALL', tickLower: -195660, tickUpper: -194460, holdingsUsdc: 0n, holdingsEth: 38_324_700_000_000_000_000n } as VaultState
    const { container } = render(<WheelChart points={[]} current={call} />)
    expect(text(container)).toContain('CALL · 38.32 ETH')
  })

  it('brackets the gap between the price and the strike', () => {
    const { container } = render(<WheelChart points={[]} current={current} />)
    // strike 2,824 is 1 − 1.0001^−600 ≈ 5.8% below 2,999
    expect(container.querySelector('[data-testid=gap]')!.textContent).toBe('5.8% below the price')
  })

  it('says when the price is inside the range', () => {
    const inside = { ...current, tick: -197400, price: 1.0001 ** -197400 * 1e12, holdingsEth: 10n ** 18n }
    const { container } = render(<WheelChart points={[]} current={inside} />)
    expect(container.querySelector('[data-testid=gap]')!.textContent).toBe('price inside the range · converting')
  })

  it('marks deposits on the chart', () => {
    const { container } = render(
      <WheelChart points={[pt(0, -196260), { ...pt(1, -196260), marker: 'deposit' }]} current={current} />,
    )
    expect(container.querySelector('.marker.deposit')).not.toBeNull()
  })
})

describe('WheelChart: the next option queued by the curator', () => {
  const next = { mode: 'CALL' as const, tickLower: -197760, tickUpper: -197160 }

  it('draws a dashed NEXT outline with its prices when settings are queued', () => {
    const { container } = render(<WheelChart points={[]} current={current} next={next} />)
    const ghost = container.querySelector('[data-testid=next-band]')!
    expect(ghost.getAttribute('class')).toContain('call')
    expect(text(container)).toContain('NEXT')
    expect(text(container)).toContain('CALL if assigned')
    expect(text(container)).toContain('2,741')
    expect(text(container)).toContain('2,581')
  })

  it('draws nothing extra when nothing is queued', () => {
    const { container } = render(<WheelChart points={[]} current={current} next={null} />)
    expect(container.querySelector('[data-testid=next-band]')).toBeNull()
  })
})
