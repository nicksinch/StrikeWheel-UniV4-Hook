// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import type { CuratorState } from '../chain/reads'
import type { Strikewheel } from '../state/useStrikewheel'
import { CuratorCard } from './CuratorCard'

afterEach(cleanup)

const curator: CuratorState = {
  address: '0x70997970C51812dc3A010C7d01b50e0d17dc79C8',
  active: { offsetTicks: 600, widthTicks: 1200 },
  pending: null,
  bounds: { min: { offsetTicks: 300, widthTicks: 600 }, max: { offsetTicks: 1200, widthTicks: 2400 } },
}

const fakeSw = () => {
  const runs: string[] = []
  const sw = { busy: null, run: async (label: string) => (runs.push(label), true) } as unknown as Strikewheel
  return { sw, runs }
}

describe('CuratorCard', () => {
  it('shows the active settings and the owner’s limits in plain percent', () => {
    render(<CuratorCard c={curator} sw={fakeSw().sw} />)
    expect(screen.getByText('6% from the price, 13% wide')).toBeTruthy()
    expect(screen.getByText('3–13% from the price, 6–27% wide')).toBeTruthy()
  })

  it('offers the owner’s tightest and widest settings, and an out-of-limits attempt', async () => {
    const { sw, runs } = fakeSw()
    render(<CuratorCard c={curator} sw={sw} />)
    await act(async () => fireEvent.click(screen.getByText('Tighter')))
    await act(async () => fireEvent.click(screen.getByText('Wider')))
    await act(async () => fireEvent.click(screen.getByText('Try outside the limits')))
    expect(runs).toEqual(['Curator: tighter', 'Curator: wider', 'Curator: outside the limits'])
  })

  it('shows queued settings and when they apply', () => {
    render(<CuratorCard c={{ ...curator, pending: { offsetTicks: 300, widthTicks: 600 } }} sw={fakeSw().sw} />)
    expect(screen.getByText('3% from the price, 6% wide')).toBeTruthy()
    expect(screen.getByText(/applies at the next flip or roll/)).toBeTruthy()
  })
})
