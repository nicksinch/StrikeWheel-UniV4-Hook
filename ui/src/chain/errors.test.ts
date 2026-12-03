import { describe, expect, it } from 'vitest'
import { explainError } from './actions'

describe('explainError', () => {
  it('turns the hook’s refusals into a sentence, keeping the contract error name', () => {
    expect(explainError('OutOfBounds')).toBe('Refused by the hook: outside the owner’s limits (OutOfBounds)')
    expect(explainError('NothingToRoll')).toBe('Nothing to roll yet: the epoch hasn’t expired (NothingToRoll)')
  })
  it('passes unknown messages through', () => {
    expect(explainError('Something else')).toBe('Something else')
  })
})
