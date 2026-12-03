# Strikewheel: voiceover script (≈ 4:50)

## 1. Intro (0:00–0:25)

This is Strikewheel, a Uniswap v4 hook that runs the options wheel for a pool of depositors. It sells cash-secured puts and covered calls with concentrated liquidity, and the hook itself turns the wheel. No keeper, no off-chain bot.

## 2. The idea (0:25–0:50)

The key observation: single-sided liquidity just below the price behaves like a sold put. If ETH falls through it, your USDC gets converted into ETH at those prices, exactly like being assigned. Liquidity above the price is a covered call. Traders crossing the range pay swap fees, and those fees are the option premium.

## 3. Deposit, selling a PUT (0:50–1:10)

A depositor adds 100k USDC. The hook is the only LP in this pool and places all of it below the price as a PUT. Shares are proportional to liquidity, so no price oracle is used to mint them.

## 4. Volatility raises the premium (1:10–1:55)

Real option premiums rise with volatility, so this pool's fee does too. The hook measures how far the price moved once per block, before the block's first swap, so a trade can never raise the fee it pays itself. The fee is capped at 3%.

Notice these trades happen above our range. The vault isn't paid for them, and neither is anyone else: there's no liquidity there, which is why 'Premium earned' is still zero. They only raise the rate, and the next trader who actually reaches our range pays it.

## 5. A curator tunes the next option (1:55–2:20)

Strikewheel also has a curator: a separate key that tunes how far out of the money and how wide the options are. It can only choose within limits the owner sets, and it has no function that touches funds. Its choice never moves the live option. It's queued for the next flip or roll, and the dashed outline shows where that next call will go.

*(Optional, after clicking **Try outside the limits**:)* And if it asks for more than the owner allows, the hook refuses.

## 6. Price falls through the PUT, the flip (2:20–3:00)

ETH crashes through the put. The seller took our USDC across the whole range, so we were assigned ETH. This is where the vault gets paid: the seller paid 1.9% on everything they traded with us, about nineteen hundred dollars, instead of 0.3% in a calm market. That's the premium.

And inside that very swap, in afterSwap, the hook flips the vault into a covered call. This is why it has to be a hook. A keeper could be late, and the position would convert back before anyone re-placed it. Notice the new call is narrower: that's the curator's setting, applied at this flip.

## 7. Why the CALL sits where it does (3:00–3:20)

Notice the call isn't placed at the crash price. Since the hook is the only LP, anyone can push the price around for free outside the range. If we re-placed at spot, an attacker could crash the price, let us sell ETH cheap, and buy it back. So flips are anchored to the strike, and the tests run that exact attack and show it loses money.

## 8. Price rises through the CALL, one full turn (3:20–3:55)

ETH rallies through the call. The vault sells the ETH it was assigned, higher than it bought it, and the buyer pays the premium again. Then it flips back to a put. One full turn of the wheel. The depositor earns twice: the spread from buying low through the put and selling high through the call, plus the swap fees every time the price crosses the range.

## 9. Untouched epochs roll (3:55–4:15)

If an option expires untouched, anyone can call the permissionless roll, or the next swap does it automatically. The range moves toward the price, but at most one bounded step per epoch, so the price can't be walked around in a single block.

## 10. Withdraw (4:15–4:30)

Depositors can leave at any time, even mid-conversion, and get their pro-rata share of both tokens and the premium earned.

## 11. Outro (4:30–4:50)

Everything you saw was real transactions against the real hook on a local chain. The repo has 85 Foundry tests, including fuzzing and the manipulation attack, plus deploy scripts for Unichain Sepolia. That's Strikewheel: the options wheel, run by a Uniswap v4 hook.
