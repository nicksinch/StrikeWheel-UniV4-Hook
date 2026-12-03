# Strikewheel

A Uniswap v4 hook that runs the **options wheel** for a pooled vault of depositors, on a native-ETH / USDC pool.
Built for the Uniswap Hook Incubator hookathon ("Active Management and Curated Liquidity").

## The idea

Single-sided concentrated liquidity next to the price behaves like a sold option:

| Vault mode | Holds | Range | Behaves like | If price crosses the range |
|---|---|---|---|---|
| **PUT**  | USDC | just **below** the price | cash-secured put | USDC is gradually converted into ETH |
| **CALL** | ETH  | just **above** the price | covered call     | ETH is gradually converted into USDC |

The wheel alternates between the two: a PUT that is fully crossed leaves the vault holding ETH, which becomes a
CALL; a CALL that is fully crossed leaves the vault holding USDC, which becomes a PUT. Swap fees are the option
premium.

Strikewheel is a hook because the flip must happen **inside the swap that crosses the range** (a keeper could be
late and let the position convert back), only a hook can set a dynamic fee, and expiry/rolling can then be driven
by swaps without a keeper.

## Status

| Phase | Scope | Status |
|---|---|---|
| 0 | Project setup from v4-template, source review, plan | done |
| 1 | Vault core: permissions, pool init, deposit / withdraw, the PUT position, access control | done |
| 2 | Flips in both directions, expiry roll, `roll()` | done |
| 3 | Dynamic volatility fee | done |
| 4 | Curator with bounded parameters (no performance fee) | done |
| 5 | Deploy + demo scripts (Anvil, Unichain Sepolia) | done |
| 6 | Backtest vs 50/50 hold (optional) | not planned for now |

## Quick start

```shell
forge test                                   # 85 tests (unit + fuzz)

anvil                                        # in another terminal
export PK=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80   # anvil account #0 (public test key)
forge script script/01_DeployStrikewheel.s.sol --rpc-url anvil --broadcast --slow --private-key $PK
forge script script/02_DemoWheel.s.sol        --rpc-url anvil --broadcast --slow --private-key $PK
```

See [Deploy and demo](#deploy-and-demo) for the output and for Unichain Sepolia.

**Visual demo:** `./ui/demo.sh` starts Anvil, deploys, and opens a live demo page. See [Demo UI](#demo-ui).

## How the vault works

### One position, one pool
- The hook serves exactly one pool: `currency0` = native ETH, `currency1` = USDC, `fee = DYNAMIC_FEE_FLAG`.
  Only the hook's **owner** can initialize it (checked in `afterInitialize`), so nobody can front-run pool
  creation at a fake starting price.
- The hook is the **only** LP. `beforeAddLiquidity` always reverts. The hook's own `modifyLiquidity` calls do not
  trigger its callbacks (v4-core `Hooks.noSelfCall`), so it can still add liquidity itself.
- At initialization the vault places a PUT range below the starting price:
  `tickUpper = floorToSpacing(tick - offsetTicks)`, `tickLower = tickUpper - widthTicks`.
  A CALL range is `tickLower = ceilToSpacing(tick + offsetTicks)`, `tickUpper = tickLower + widthTicks`.
  Rounding goes towards −∞ / +∞, which is correct for negative ticks too (ETH/USDC with 6-decimal USDC sits
  around tick −196,000). `offsetTicks ≥ tickSpacing`, so a CALL's lower tick is always strictly above the price.

Verified by test (`test_rangeSides_belowHoldsUSDC_aboveHoldsETH`): a range entirely below the current tick takes
only USDC, a range entirely above takes only ETH.

### Shares
Shares are ERC20 (`swETH-USDC`) and are denominated in **units of pool liquidity**.

- **Deposits** are accepted only while the position is single-sided and *uncrossed* (PUT: price above the range;
  CALL: price below it). The depositor chooses an amount of liquidity `l` and pays:
  - the position principal for `l` (USDC in PUT mode, ETH in CALL mode), and
  - `l / totalLiquidity` of the vault's idle ETH and USDC (collected fees and dust), rounded up.

  They receive `l × totalShares / totalLiquidity` shares, rounded down. This is a Uniswap-v2-style proportional
  mint: no price is used anywhere, so the spot price can't be manipulated to mint cheap shares. Fees accrued in the
  position are collected *before* the charge is computed, so they stay with the existing holders.
  Use `liquidityForAmount(amount)` and `previewDeposit(l)` to size a deposit.
- **Withdrawals** are allowed at any time, including mid-conversion (you then get both tokens). Burning `s` shares
  removes `s / totalShares` of the liquidity and pays out the same fraction of the idle balances.
- **Idle balances** (fees in the asset the vault isn't holding, depositors' idle charges, rounding dust) are kept
  as **ERC-6909 claims in the PoolManager** and counted in storage (`idle0`, `idle1`), not read from a balance,
  so tokens or claims sent straight to the hook cannot move the share price. Why claims: see "Flips settle with
  claims" below.

### The wheel: flips and rolls
After every swap, `afterSwap` checks the position (at most one remove + one add, so the work is bounded):

| Situation | Action |
|---|---|
| PUT and `tick < tickLower` (fully converted to ETH) | **Flip** to a CALL: `tickLower = ceil(max(tick, put.tickLower) + offset)` |
| CALL and `tick >= tickUpper` (fully converted to USDC) | **Flip** to a PUT: `tickUpper = floor(min(tick, call.tickUpper) - offset)` |
| Price inside the range | Nothing — the position is mid-conversion. At expiry, wait until it exits. |
| Epoch expired, price outside on the uncrossed side | **Roll**: re-place the same option at `offset` from `min(tick, refTick)` (PUT) / `max(tick, refTick)` (CALL); moves towards the price capped at `maxRollStepTicks` |

A flip or roll removes all liquidity, collects the fees, and re-adds the principal plus the fees *in the held asset*
to the new range; fees in the other asset become idle. Every flip and roll starts a new epoch.

`roll()` is a permissionless function that does the same through `poolManager.unlock` when no swaps happen.
`canRoll()` tells keepers/UIs whether it would do anything.

One cycle in the tests (`test_fullWheelCycle`, 150k USDC deposited, 0.30% fee): the PUT buys 56.56 ETH at an
average of ~2,652 USDC/ETH, the CALL sells it at ~2,833, and the vault ends with 160,235 USDC (+6.8%), paid out
pro-rata to shares.

### Dynamic volatility fee (the option premium)
Real option premiums rise with volatility, so the pool's LP fee does too. `beforeSwap` returns
`fee | OVERRIDE_FEE_FLAG` on every swap:

```
fee = clamp(baseFee + feePerTick × volatility, minFee, maxFee)
```

**Estimator.** Once per block, before the block's first swap (or `roll()`) moves the price:

```
sample     = min(|tick now − tick at the start of the last observed block|, maxTickDelta)
volatility = volatility × 2^(−elapsed / halfLife) + sample
```

So `volatility` is an exponentially decaying sum of per-block price moves, in ticks (1 tick ≈ 0.01%). It rises
while the price keeps moving and halves every `halfLife` seconds when it doesn't — quiet time is measured from the
timestamps, so a swap after a long calm pays a decayed fee even though nothing updated in between. 2^(−x) uses exact
bit shifts for whole half-lives and linear interpolation inside one (exact at the ends, max error ~4%).

Why this estimator:
- **Cheap and bounded:** one storage update per block, no arrays or ring buffers (~6k gas on the block's first swap).
- **A block can't raise its own fee:** the sample is taken *before* the block's first swap, from the previous
  block's movement. This is a deliberate change from "update in `afterSwap`": measuring at the start of the next
  block sees the same tick change, but the swaps in the current block can never affect what they pay.
- **Round trips inside a block are invisible:** only start-of-block prices are compared.
- **One block adds at most `maxTickDelta`**, however far the price was pushed.
- **Simple to reason about:** `currentFee()` returns exactly what the next swap will pay (fuzz-tested).

Example with the test parameters (base 0.30%, 10 pips/tick, cap 500 ticks, half-life 1h, clamp 0.05%–3%): a market
swinging 200 ticks every block raises the fee 0.50% → 0.70% → 0.90% → 1.10% → 1.30%; one hour of calm halves the
premium above base. In `test_volatileMarket_earnsMorePremium` the same trade into the vault's range pays ~6.4× more
premium after a volatile period.

The owner can change the fee parameters with `setFeeParams` (validated; `maxFee ≤ MAX_FEE_CAP` = 10%). The owner
has no way to move funds.

### Curator: bounded, delayed, fund-less
A **curator** tunes the wheel (`offsetTicks`, `widthTicks`, `maxRollStepTicks`, `epochLength`) — "how far out of
the money, how wide, how often" — within limits the owner sets.

| Role | Can | Cannot |
|---|---|---|
| Owner | initialize the pool once; set the curator; set the curator's min/max bounds; set fee parameters (≤ 10%) | move or withdraw depositor funds; change active range parameters directly |
| Curator | queue new range parameters within the bounds (`setPendingParams`) | move funds; apply parameters mid-epoch; exceed the bounds |
| Anyone | deposit, withdraw own shares, `roll()` | — |

- Bounds default to exactly the deployment parameters, so the curator can change nothing until the owner widens them.
- Queued parameters take effect at the **next flip or roll** — the current position is never moved by a parameter
  change. They are re-checked against the bounds when applied, and dropped (`ParamsDiscarded`) if the owner has
  tightened the bounds since.
- There is no performance fee: the curator earns nothing from the vault and has no function that touches tokens.
- Worst case for a malicious curator: choose the least favourable parameters *inside* the bounds (e.g. a far offset
  so the vault rarely trades). The bounds are the owner's guarantee of how bad that can be.

## Design decisions

### Price manipulation: the pool price is free to move
Because the hook is the only LP, there is **no liquidity outside the vault's range**, so a swap there moves the
price at zero cost (`test_priceMovesForFreeOutsideRange` moves it +50,000 ticks for free). Even an honest exact-input
swap that runs out of liquidity overshoots straight to its price limit
(`test_sellThroughPut_positionAllETH_andPriceOvershoots`).

So placing a new range "at an offset from the *current* price" would let an attacker drain the vault in one
transaction: sell ETH through the PUT, push the price to near zero for free, let the flip place the CALL just above
that fake price, then buy the vault's ETH for nothing.

Strikewheel therefore:
- **anchors flips to the strike**: after a PUT is crossed, the CALL starts at
  `ceil(max(currentTick, put.tickLower) + offset)`, so the vault never sells ETH below the range it bought it in
  (the PUT after a CALL mirrors this with `min`). For an honest swap that stops at the range edge this is exactly
  the formula above;
- **makes rolls manipulation-resistant**: rolls use a reference tick updated at most once per block, and the range
  can move towards the price by at most `maxRollStepTicks` per roll (moves away from the price are not capped).
  The residual risk — someone moving the price over many blocks to walk the range step by step — is limited to one
  step per epoch.

`test_overshootAttack_isUnprofitable` runs the attack: the attacker sells through the PUT, pushes the price to near
the minimum tick, then buys the vault's ETH back. The CALL sits above the PUT strike, so the attacker loses both ETH
and USDC and the vault gains. `test_roll_sameBlockPriceManipulation_isIgnored` shows a same-block push cannot steer
a roll.

**Trade-off:** after a real crash far below the PUT, the CALL sits well above the market (like holding assigned
shares and writing calls at your cost basis). It walks down one `maxRollStepTicks` per epoch until it is near the
price again (`test_roll_callWalksDown_oneStepPerEpoch`). Moves in the safe direction (PUT down, CALL up) are not
capped.

### Flips settle with claims, not tokens
Inside `afterSwap` the PoolManager may not hold the swapper's input yet — routers pay after `swap` returns. A
flip that `take`s the ETH it just bought fails with `OutOfFunds` (found by the tests). So a flip only re-deploys
the tokens freed by its own removal (the hook is never in debt) and keeps the leftover as ERC-6909 claims with
`poolManager.mint`, which moves no tokens. It also never calls `sync`/`settle` mid-swap, which could interfere with
a router that synced before swapping. Deposits and withdrawals convert between claims and real tokens inside the
hook's own `unlock`.

### Share inflation
The first deposit must be at least `MIN_INITIAL_LIQUIDITY` (1e9 liquidity units, a fraction of a cent), and
`DEAD_SHARES` (1,000) are minted to `0x…dEaD`. Liquidity can only enter the position through the hook, so there is
no way to "donate" into the share price; idle donations are ignored.

### Rounding always favours the vault
Shares minted round down; idle charges round up; liquidity and idle paid out on withdrawal round down; the
PoolManager rounds token amounts in the pool's favour. Fuzz tests check that nobody withdraws more than they paid.

## Security notes (kept up to date per phase)

- **Reentrancy:** `deposit` / `withdraw` go through `poolManager.unlock`, so they cannot run inside someone else's
  swap or unlock (`AlreadyUnlocked`). They also have a transient-storage guard. Withdrawals pay out *after* the
  PoolManager is locked again, so a recipient contract cannot act inside the vault's unlock.
- **Callback access:** every hook callback and `unlockCallback` is `onlyPoolManager`; the PoolManager only calls
  `unlockCallback` on the contract that called `unlock`. `receive()` only accepts ETH from the PoolManager.
- **`sender` in callbacks is the router, not the user.** The hook never uses it for identity; vault users call the
  hook directly.
- **Permissions:** `afterInitialize`, `beforeAddLiquidity`, `beforeSwap`, `afterSwap`. No return-delta flags, so the
  hook can never take a cut of a swap's input or output.
- **Slippage / deadlines:** deposits take `maxAmount1` (and `msg.value` as the ETH maximum, excess refunded);
  withdrawals take `minAmount0` / `minAmount1`; both take a deadline.
- **Gas bounds in `afterSwap`:** at most one `modifyLiquidity` remove, one add, and two claim mints/burns. Measured:
  a swap through the range costs ~204k gas without a flip and ~505k with one (`test_flipGasOverhead`, optimized
  build); the swapper pays it. The volatility update adds a few thousand gas to the first swap of each block.
- **`afterSwap` must never revert**, or nobody could trade through the range. New ranges that would fall outside the
  usable ticks are skipped instead of reverting; liquidity for the new range is sized so its cost never exceeds the
  freed tokens; only `mint`/`burn` of claims (no token transfers) happen mid-swap. A fuzz test runs random swap
  sequences across flips and rolls and checks no swap reverts, the vault is never left in a crossed state, and the
  hook's claims always cover `idle0`/`idle1`.
- **Large swaps far beyond the range:** handled by strike anchoring (above). The swapper gets nothing for the
  overshoot because there is no liquidity there.
- **Admin power:** neither the owner nor the curator has any function that transfers vault tokens or shares; see the
  role table above. `test_curatorCannotMoveFunds` exercises everything the curator can call.
- **Bytecode size:** the hook is 22.9 KB (EIP-170 limit 24 KB) with via-IR + optimizer. Forge tests don't enforce the
  limit, so `test_bytecodeFitsEip170` does, and CI runs `forge build --sizes`.
- **Manipulating the volatility estimate.** Moving the price outside the range is free, so anyone can raise the fee
  by pushing the price each block. Limits: one sample per block, at most `maxTickDelta` per sample, a round trip
  inside one block counts as zero, and the estimate decays with `halfLife`. The fee is clamped to `maxFee`. Raising
  the fee only costs swappers (and the attacker's gas) and pays the vault more premium; it cannot extract funds.
  Lowering the fee below its natural decay is impossible. Griefing (keeping the fee at `maxFee` to deter trading)
  costs a transaction per block.

## Deploy and demo

### Scripts
| Script | What it does |
|---|---|
| `script/01_DeployStrikewheel.s.sol` | Deploys a PoolManager (Anvil only; canonical one elsewhere), a 6-decimal mock USDC (unless `USDC` is set), mines the hook address and deploys it through the standard CREATE2 deployer, initializes the ETH/USDC pool at ~3000 USDC/ETH, writes `deployments/<chainId>.json` |
| `script/02_DemoWheel.s.sol` | Anvil only: runs a full wheel cycle and prints the vault at every step |
| `script/03_Roll.s.sol` | Calls the permissionless `roll()` if there is anything to roll, printing before/after |
| `script/04_DemoSetup.s.sol` | Anvil only: deploys a `PoolSwapTest` router for the demo UI, mints mock USDC to the broadcaster, approves the hook and router, names Anvil account #1 as the curator and widens its bounds (offset 300–1200, width 600–2400 ticks), adds `router` to `deployments/31337.json` |

Optional environment overrides for the deploy script: `POOL_MANAGER`, `USDC`, `TICK_SPACING`, `INITIAL_TICK`,
`OFFSET_TICKS`, `WIDTH_TICKS`, `MAX_ROLL_STEP_TICKS`, `EPOCH_LENGTH`.

Use `--slow` on Anvil: it sends one transaction at a time, so each lands in its own block. Without it Anvil may pack
several transactions into one block, and the volatility fee (sampled once per block) evolves differently from the
printed simulation.

### Anvil demo output (abridged, from an actual run)
```
== 1. Deposited: vault sells a cash-secured PUT
  mode             PUT  (holds USDC below price)
  price           2998.90 USDC/ETH  (tick -196260)
  range           2504.91 - 2824.27 USDC/ETH  (ticks -198060 .. -196860)
  vault holdings  0.000000 ETH + 99999.99 USDC
  swap fee        3000 pips (0.300%), volatility 0 ticks
== 2. After a choppy market: the option premium (swap fee) went up
  swap fee        18996 pips (1.899%), volatility 1199 ticks
== 3. Price fell through the PUT: assigned ETH, now selling a covered CALL
  mode             CALL (holds ETH above price)
  price           2221.67 USDC/ETH  (tick -199260)
  range           2659.80 - 2998.90 USDC/ETH  (ticks -197460 .. -196260)
  vault holdings  38.324709 ETH + 0.00 USDC
== 4. Price rose through the CALL: ETH called away, back to a PUT
  mode             PUT  (holds USDC below price)
  price           4048.03 USDC/ETH  (tick -193260)
  range           2504.91 - 2824.27 USDC/ETH  (ticks -198060 .. -196860)
  vault holdings  0.000000 ETH + 110900.05 USDC
== 5. Withdrew all shares
  deposited 100000.00 USDC
  received  110900.05 USDC + 0.000000 ETH
```
(In the demo one account is both the depositor and the trader, so its overall balance doesn't change; the 10.9%
is what the trading side paid the vault: buying ETH from the PUT low and back from the CALL high, plus the fees, which
were high because the market had just been choppy. The on-chain withdrawal was 110,900.40 USDC, slightly more than
simulated because real fees were slightly higher.)

To demo a roll, expire the epoch and run the roll script:
```shell
cast rpc evm_increaseTime 604800 --rpc-url anvil && cast rpc evm_mine --rpc-url anvil
forge script script/03_Roll.s.sol --rpc-url anvil --broadcast --slow --private-key $PK
```
After the demo the price (~4048) is far above the PUT, so the roll moves it up by exactly one `maxRollStepTicks`.

### Unichain Sepolia
```shell
cast wallet import strikewheel --interactive          # once
forge script script/01_DeployStrikewheel.s.sol --rpc-url unichain_sepolia --account strikewheel --broadcast
```
Uses the canonical Unichain Sepolia PoolManager (`0x00B036B58a818B1BC34d502D3fE730Db729e62AC`) and deploys a mock
USDC minted to the deployer (pass `USDC=<address>` to use an existing token). A dry run (without `--broadcast`)
completes against the live chain and estimates ~8.5M gas. Only `--broadcast` runs write `deployments/<chainId>.json`.

### Demo UI
![Strikewheel demo UI after one full turn of the wheel](ui/screenshot.png)

A local page that drives the **real** hook on Anvil. Every number on it is read from the chain, and every button sends
a real transaction (or moves Anvil's clock).

```shell
./ui/demo.sh      # needs Foundry, Node 20+ and pnpm. Ctrl-C stops Anvil and the page.
```
It starts Anvil, runs `01_DeployStrikewheel` and `04_DemoSetup`, snapshots the chain, and opens
`http://localhost:5173`.

- **Chart:** the ETH price with the vault's range as a band: green = PUT (holds USDC below the price), amber = CALL
  (holds ETH above it). ⇅ marks a flip, ↻ a roll. History is rebuilt from the PoolManager's `Swap` logs and the hook's
  events, so it survives reloads.
- **Panels:** vault value and holdings, epoch countdown (chain time), the dynamic fee against its clamp, and a
  plain-English list of the hook's events.
- **Controls:** deposit 100k USDC, withdraw, move the price ±3%, crash through the PUT, rally through the CALL, a
  choppy market (four moves, one per block), +1 hour, +7 days, `roll()`. **Reset** reverts Anvil to the freshly
  deployed state, which makes re-recording quick.
- **Curator card:** the curator (Anvil account #1, a different key from the owner) queues closer/narrower or
  further/wider options within the owner's limits; they apply at the next flip or roll. **Try outside the limits**
  shows the hook refusing (`OutOfBounds`).
- **Story mode** (`▶ Story`, the `S` key, or open `http://localhost:5173/?story`): nine captioned steps for a
  video walkthrough. Each **Next** runs the next step's transactions.

The page signs with Anvil account #0 (a public test key), so only use it against a local chain.
Tests: `pnpm --dir ui test` (unit), or `SETUP_ONLY=1 ./ui/demo.sh` in one terminal and
`ANVIL=1 pnpm --dir ui test` in another (also runs the chain tests).

## Development

```shell
forge build
forge test
```

Stack: Foundry, the official [v4-template](https://github.com/uniswapfoundation/v4-template) layout,
OpenZeppelin `uniswap-hooks` (v4-core + v4-periphery), `hookmate`. v4-core pins `PoolManager` to solc 0.8.26
while this project uses 0.8.30 (needed for `transient` state variables), so tests deploy the PoolManager from
hookmate's precompiled bytecode and use v4-core's `PoolSwapTest` / `PoolModifyLiquidityTest` routers.

The project compiles with via-IR and the optimizer (needed to fit the size limit). Under via-IR, tests read the
block with `vm.getBlockNumber()` / `vm.getBlockTimestamp()` instead of `block.number` / `block.timestamp`, which the
optimizer may cache within a test function.

| Path | What |
|---|---|
| `src/Strikewheel.sol` | The hook + vault |
| `src/libraries/RangeMath.sol` | Tick rounding and PUT/CALL range placement |
| `test/Strikewheel.t.sol` | Vault, pool-mechanics and access-control tests (unit + fuzz) |
| `test/StrikewheelWheel.t.sol` | Flips, full wheel cycle, overshoot attack, rolls, random-swap fuzz |
| `test/StrikewheelFee.t.sol` | Volatility fee: rising, decaying, clamps, manipulation limits, premium, fuzz |
| `test/StrikewheelCurator.t.sol` | Curator access, bounds, delayed application, no access to funds, fuzz |
| `test/RangeMath.t.sol` | Range math unit + fuzz tests |
| `script/` | Deploy, demo and roll scripts (see above); `script/base/StrikewheelScript.sol` has the shared helpers |
| `test/utils/StrikewheelFixture.sol` | Shared test setup (pool at ~3000 USDC/ETH) |
