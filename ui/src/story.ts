import * as A from './chain/actions'
import { DEPOSIT_USDC, timeTravel } from './components/Controls'
import type { Strikewheel } from './state/useStrikewheel'

export type StoryStep = { title: string; caption: string; action?: (sw: Strikewheel) => Promise<unknown> }

const tx = (label: string, fn: () => Promise<unknown>) => (sw: Strikewheel) => sw.run(label, fn)

/** The video script. Every action is a real transaction (or Anvil time travel) on the local chain. */
export const storySteps: StoryStep[] = [
  {
    title: 'The idea',
    caption:
      'Single-sided liquidity next to the price behaves like a sold option. Strikewheel is the only LP in this ETH/USDC pool and runs the options wheel for its depositors.',
  },
  {
    title: 'Deposit → sell a PUT',
    caption:
      'Depositors add USDC. The hook places it just below the price: a cash-secured PUT. Swap fees paid by traders crossing it are the option premium.',
    action: tx('Deposit 100k USDC', () => A.deposit(DEPOSIT_USDC)),
  },
  {
    title: 'Volatility raises the premium',
    caption:
      'A choppy market. The hook samples the price once per block and raises the swap fee with volatility, just as option premiums rise with implied vol.',
    action: tx('Choppy market', A.choppy),
  },
  {
    title: 'Price falls through the PUT',
    caption:
      'ETH drops through the range: traders buy the vault’s USDC for ETH. Inside that same swap, the hook flips the vault into the next option.',
    action: tx('Crash through PUT', A.crashThroughPut),
  },
  {
    title: 'Assigned: now a covered CALL',
    caption:
      'The vault now holds ETH, placed above the old PUT strike, never below its cost basis, so price manipulation cannot drain it.',
  },
  {
    title: 'Price rises through the CALL',
    caption:
      'ETH rallies through the CALL: the vault sells its ETH higher than it bought it and flips back to a PUT. One full turn of the wheel, with no keeper.',
    action: tx('Rally through CALL', A.rallyThroughCall),
  },
  {
    title: 'Calm market: fee decays',
    caption: 'An hour with no movement: the volatility estimate halves, and the premium drifts back toward the calm fee.',
    action: (sw) => timeTravel(sw, 3600, '1 hour'),
  },
  {
    title: 'Untouched epochs roll',
    caption:
      'A week passes and the option was never touched. Anyone can call roll(): the hook re-places the same option toward the price, one bounded step per epoch.',
    action: async (sw) => {
      await timeTravel(sw, 7 * 86400, '7 days')
      await sw.run('Roll', A.roll)
    },
  },
  {
    title: 'Withdraw',
    caption: 'Depositors can exit at any time and take their pro-rata share of USDC, ETH and the premium earned.',
    action: tx('Withdraw all', A.withdrawAll),
  },
]
