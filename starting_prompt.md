# Task: build my Uniswap v4 hookathon project, an "options wheel" vault hook

I'm a Solidity / DeFi engineer taking part in the Uniswap Hook Incubator (Atrium Academy).
The hookathon theme is "Active Management and Curated Liquidity". Help me build my hook in
phases. Start in plan mode: read the relevant source, propose a plan, and wait for my approval
before writing code. Stop at the end of every phase, summarise what you did, and wait for me.

[Optional: Atrium's AI tools / reference repo: <ADD LINK>]

## The idea (plain version)

One-sided concentrated liquidity next to the current price behaves like a sold option:
- USDC placed in a range just BELOW the price ≈ a cash-secured PUT (if price falls through,
  the USDC is gradually converted into ETH).
- ETH placed in a range just ABOVE the price ≈ a COVERED CALL (if price rises through,
  the ETH is gradually converted into USDC).

The "wheel" strategy alternates between the two. My hook runs the wheel automatically for a
pooled vault of depositors:
1. Users deposit into the hook and receive vault shares.
2. The hook holds ONE liquidity position in the pool (it is the only LP).
3. PUT mode: all assets are USDC, in a range just below the current price.
4. If the price falls fully through the range, the vault now holds only ETH. In the same
   swap (afterSwap), the hook removes that liquidity and re-adds it as a CALL range just
   above the new price.
5. If the price rises fully through the CALL range, the vault now holds only USDC, and the
   hook flips back to a PUT range below the price. Repeat.
6. Each position has an expiry (epoch, e.g. 7 days). After expiry, if the range has not been
   crossed, the position is "rolled": re-placed in the same mode at the same distance from the
   new current price.
7. Swap fees act as the option premium, so the pool uses a DYNAMIC fee that rises with
   recent volatility (like real option premiums do).
8. (Optional later phase) A curator can choose strike distance, range width and epoch length,
   but only within bounds enforced by the hook, and can never withdraw depositor funds.

Why it must be a hook: the flip has to happen inside the swap that crosses the range (a keeper
bot could be late, letting the position convert back); only a hook can set a dynamic fee in a v4
pool; expiry/rolling is triggered by swaps with no keeper; curator limits are enforced by the pool.

## Tech stack and ground rules

- Foundry. Start from the official Uniswap v4 template (v4-template) with v4-core and v4-periphery.
- IMPORTANT: Do not rely on memory for v4 APIs. Read the installed source for: BaseHook
  (location and override style), Hooks.sol (permission flags, and confirm that a hook's own calls
  to the PoolManager skip its callbacks), PoolManager.modifyLiquidity / swap / unlock / settle /
  take / sync, BalanceDelta, BeforeSwapDelta, LPFeeLibrary (DYNAMIC_FEE_FLAG, OVERRIDE_FEE_FLAG),
  StateLibrary (getSlot0, etc.), TickMath, LiquidityAmounts, and HookMiner for address mining.
- Pool: native ETH (currency0 = address(0)) / USDC (currency1), with fee = DYNAMIC_FEE_FLAG.
  Use mock tokens in tests. Price is currency1 per currency0 (USDC per ETH).
- Verify with a test, don't assume: a range entirely below the current tick holds only currency1
  (USDC); a range entirely above holds only currency0 (ETH).
- Keep it simple. No oracles, no off-chain keepers, no cross-chain, no EigenLayer/Reactive/etc.
  No frontend unless I ask.
- Write clear NatSpec and a README explaining the design in plain language.
- Tests: unit tests plus fuzz tests where useful. Every phase ends with all tests passing.

## Design details

### Vault and access
- ERC20 shares. Only the hook may add liquidity to the pool: beforeAddLiquidity always reverts
  (the hook's own modifyLiquidity calls skip its callbacks; confirm in Hooks.sol).
- Deposits are allowed ONLY when the current price is outside the vault's range (i.e. the
  position is single-asset). The depositor supplies the asset the vault currently holds (USDC in
  PUT mode, ETH in CALL mode). Shares are minted pro-rata on liquidity units:
  newShares = liquidityAdded * totalShares / totalLiquidity. This doesn't depend on spot price
  while the price is outside the range, which makes it resistant to manipulation. Explain if you
  see a problem with this.
- Withdrawals are allowed at any time: burn shares, remove the proportional liquidity, and return
  the tokens plus the pro-rata share of any idle balances held by the hook.
- Guard against the first-depositor / share-inflation attack (virtual shares or a minimum
  initial deposit). Rounding must always favour the vault.

### Range placement
- Parameters: offsetTicks (distance from current tick to the near edge of the range) and
  widthTicks, both aligned to tickSpacing.
- PUT range: tickUpper = floor-to-spacing(currentTick - offsetTicks), tickLower = tickUpper - widthTicks.
- CALL range: tickLower = ceil-to-spacing(currentTick + offsetTicks), tickUpper = tickLower + widthTicks.
- Handle negative ticks correctly in rounding.

### Flip logic (afterSwap)
- PUT mode and currentTick < tickLower → fully converted to ETH → remove all liquidity, place a
  CALL range above the current price, switch mode, start a new epoch.
- CALL mode and currentTick >= tickUpper → fully converted to USDC → place a PUT range below
  the price, switch mode, start a new epoch.
- If the price is INSIDE the range, do nothing (the position is mid-conversion).
- The PoolManager is already unlocked during the swap, so the hook can call modifyLiquidity
  directly. The hook must settle its own deltas inside the callback (remove then add, then
  settle/take the net), leaving zero outstanding delta. Accrued LP fees come back in the
  remove delta. Add them to the new position, or keep them as idle balance shared pro-rata.
- Keep the work bounded: at most one remove and one add per swap.

### Expiry / roll
- Each epoch has an expiry timestamp. On the first swap after expiry (in afterSwap), if the
  price is outside the range and the range has not been crossed, re-place the same mode at the
  same offset from the current price.
- If the price is inside the range at expiry, wait until it exits, then flip or roll.
- Also add a permissionless roll() that does the same thing through PoolManager.unlock +
  unlockCallback, for when no swaps happen.

### Dynamic volatility fee
- beforeSwap returns the fee with OVERRIDE_FEE_FLAG.
- Maintain a simple volatility estimate updated in afterSwap from tick changes over time (for
  example an exponentially weighted average of |tick change| scaled by elapsed time). Update it
  at most once per block, so a single block can't pump it.
- fee = clamp(baseFee + k * volatility, minFee, maxFee). Make the parameters configurable and
  explain your estimator choice in the README.

### Curator (optional phase, only after I approve)
- A curator role can set offsetTicks, widthTicks and epochLength within owner-defined bounds,
  with changes taking effect at the next flip or roll. The curator has no way to move funds.
  Optionally a performance fee on swap fees earned.

## Phases (stop after each one)

0. Set up the project from v4-template. Read the source listed above. Write a short plan and
   list any open questions or design concerns. Wait for me.
1. Vault core: hook permissions and address mining, pool init with dynamic fee, deposit and
   withdraw, the single PUT position, access control. Tests.
2. Flip logic in both directions, expiry roll in afterSwap, and roll(). Tests, including a full
   multi-flip "wheel cycle" scenario (price falls through the put → flips to call → price rises
   through the call → flips back to put), checking balances, shares and fees at each step.
3. Dynamic volatility fee. Tests showing the fee rising after volatile swaps and decaying when calm.
4. (Optional) Curator with bounded parameters. Tests.
5. A deploy script for local Anvil and Unichain Sepolia, plus a demo script that runs a full
   wheel cycle on Anvil and prints mode, range, holdings and fees at each step.
6. (Optional) A backtest script (Python or TypeScript, off-chain) comparing the wheel vault with
   simply holding 50/50 ETH/USDC, using historical ETH prices from a CSV I'll provide.

## Security checklist to address in the README
Reentrancy, rounding direction, share inflation, gas bounds inside swap callbacks, the fact that
`sender` in callbacks is the router (not the user), price-manipulation risks around deposits,
flips and the volatility estimate, and what happens if a large swap pushes the price far
beyond the range.