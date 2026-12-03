import { describe, expect, it } from 'vitest'
import { decodeSlot0, fmtPct, priceToTick, tickToPrice } from './math'

describe('math', () => {
  it('tickToPrice matches the Anvil demo printout', () => {
    expect(Math.abs(tickToPrice(-196260) - 2998.9)).toBeLessThan(0.01)
  })

  it('priceToTick inverts tickToPrice on a spacing multiple', () => {
    expect(priceToTick(tickToPrice(-196260), 60)).toBe(-196260)
  })

  it('decodeSlot0 reads sqrtPrice and a negative tick', () => {
    const sqrtPriceX96 = 4339505179874779662909440n
    const tick = -196260
    const tick24 = BigInt(tick & 0xffffff)
    const word = ('0x' + ((tick24 << 160n) | sqrtPriceX96).toString(16).padStart(64, '0')) as `0x${string}`
    expect(decodeSlot0(word)).toEqual({ sqrtPriceX96, tick })
  })

  it('fmtPct formats fee pips', () => {
    expect(fmtPct(3000)).toBe('0.30%')
    expect(fmtPct(18996)).toBe('1.90%')
  })
})
