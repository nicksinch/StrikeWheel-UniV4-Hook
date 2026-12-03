// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import type { Strikewheel } from '../state/useStrikewheel'
import { StoryBar } from './StoryBar'

afterEach(cleanup)

const fakeSw = (ok: boolean) =>
  ({ busy: null, state: null, run: async () => ok, note: () => {}, clearNotes: () => {} }) as unknown as Strikewheel

describe('StoryBar', () => {
  it('advances when the step’s transaction succeeds', async () => {
    render(<StoryBar sw={fakeSw(true)} onClose={() => {}} />)
    await act(async () => fireEvent.click(screen.getByText(/^Next:/)))
    expect(screen.getByText('2 / 9')).toBeTruthy()
  })

  it('stays on the current step when the transaction fails', async () => {
    render(<StoryBar sw={fakeSw(false)} onClose={() => {}} />)
    await act(async () => fireEvent.click(screen.getByText(/^Next:/)))
    expect(screen.getByText('1 / 9')).toBeTruthy()
  })
})
