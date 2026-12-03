import * as A from './chain/actions'
import { readVault } from './chain/reads'
import { DEPOSIT_USDC, timeTravel } from './components/Controls'
import type { Strikewheel } from './state/useStrikewheel'

/** `action` resolves true when every transaction of the step succeeded (the bar only advances then). */
export type StoryStep = { title: string; caption: string; action?: (sw: Strikewheel) => Promise<boolean> }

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
      'A choppy market above the range. The vault isn’t paid for these trades (there’s no liquidity there), but each block’s move raises the fee the next trader into the range pays.',
    action: tx('Choppy market', A.choppy),
  },
  {
    title: 'A curator tunes the next option',
    caption:
      'The curator, a separate key that can’t touch funds, picks a closer, narrower option within the owner’s limits. The live range doesn’t move: it applies at the next flip.',
    action: tx('Curator: tighter', async () => A.queueCuratorSettings((await readVault()).curator.bounds.min)),
  },
  {
    title: 'Price falls through the PUT',
    caption:
      'ETH drops through the range: the seller takes the vault’s USDC and pays the raised fee, which is the vault’s premium. In that same swap the hook flips into the next option.',
    action: tx('Crash through PUT', A.crashThroughPut),
  },
  {
    title: 'Assigned: now a covered CALL',
    caption:
      'The vault now holds ETH and sells it as a CALL that starts above the PUT’s lower strike, not at the crash price, so pushing the price down cannot drain it.',
  },
  {
    title: 'Price rises through the CALL',
    caption:
      'ETH rallies through the CALL: the vault sells its ETH higher than it bought it and flips back to a PUT. One full turn of the wheel, with no keeper.',
    action: tx('Rally through CALL', A.rallyThroughCall),
  },
  {
    title: 'Untouched epochs roll',
    caption:
      'A week passes and the option was never touched. Anyone can call roll(): the hook re-places the same option toward the price, one bounded step per epoch.',
    action: async (sw) => (await timeTravel(sw, 7 * 86400, '7 days')) && sw.run('Roll', A.roll),
  },
  {
    title: 'Withdraw',
    caption: 'Depositors can exit at any time and take their pro-rata share of USDC, ETH and the premium earned.',
    action: tx('Withdraw all', A.withdrawAll),
  },
]
