// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/console2.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";

import {Strikewheel} from "../src/Strikewheel.sol";
import {StrikewheelFixture} from "./utils/StrikewheelFixture.sol";

/// @notice Phase 2: flips in both directions, the full wheel cycle, expiry rolls and `roll()`.
contract StrikewheelWheelTest is StrikewheelFixture {
    // Ranges for the fixture (start tick -196260, offset 600, width 1200, spacing 60).
    int24 internal constant PUT_LOWER = -198060;
    int24 internal constant PUT_UPPER = -196860;
    int24 internal constant CALL_LOWER = -197460; // ceil(PUT_LOWER + 600): anchored to the crossed PUT edge
    int24 internal constant CALL_UPPER = -196260;
    int24 internal constant FAR_BELOW = START_TICK - 30_000;
    int24 internal constant FAR_ABOVE = START_TICK + 30_000;

    // =============================================================================================================
    // Flips
    // =============================================================================================================

    function test_flip_putToCall_whenPriceFallsThrough() public {
        _deposit(alice, 100_000e6);
        uint128 putLiquidity = hook.positionLiquidity();
        uint256 sharesBefore = hook.totalSupply();
        vm.warp(vm.getBlockTimestamp() + 1 days);

        _swapToTick(true, FAR_BELOW); // overshoots far below the range

        assertEq(uint8(hook.mode()), uint8(Strikewheel.Mode.CALL));
        assertEq(hook.tickLower(), CALL_LOWER, "anchored to the crossed strike, not the overshot spot");
        assertEq(hook.tickUpper(), CALL_UPPER);
        assertEq(hook.epochExpiry(), vm.getBlockTimestamp() + EPOCH, "new epoch");
        assertEq(hook.totalSupply(), sharesBefore, "flips never mint or burn shares");
        assertTrue(hook.canDeposit(), "single-sided again");

        // Everything is now ETH: the PUT principal converted at the PUT prices, plus the ETH fees.
        uint256 converted = SqrtPriceMath.getAmount0Delta(
            TickMath.getSqrtPriceAtTick(PUT_LOWER), TickMath.getSqrtPriceAtTick(PUT_UPPER), putLiquidity, false
        );
        (uint256 eth, uint256 usd) = _vaultTotals();
        assertEq(usd, 0, "no USDC left");
        assertGt(eth, converted, "principal + fees");
        assertApproxEqRel(eth, converted * 1_003 / 1_000, 1e15, "fees ~= 0.3% of the input");
        _assertClaimsCoverIdle();
    }

    function test_flip_callToPut_whenPriceRisesThrough() public {
        _deposit(alice, 100_000e6);
        _swapToTick(true, FAR_BELOW);
        _swapToTick(false, FAR_ABOVE);

        assertEq(uint8(hook.mode()), uint8(Strikewheel.Mode.PUT));
        // floor(min(tick, CALL_UPPER) - 600) = the original PUT again
        assertEq(hook.tickUpper(), PUT_UPPER);
        assertEq(hook.tickLower(), PUT_LOWER);
        (uint256 eth, uint256 usd) = _vaultTotals();
        assertGt(usd, 0);
        assertEq(eth, hook.idle0(), "only idle ETH (fees not in the held asset) remains");
        _assertClaimsCoverIdle();
    }

    function test_noFlip_whilePriceInsideRange() public {
        _deposit(alice, 100_000e6);
        uint128 l = hook.positionLiquidity();
        _swapToTick(true, PUT_LOWER + 60); // deep inside, not through
        assertEq(uint8(hook.mode()), uint8(Strikewheel.Mode.PUT));
        assertEq(hook.positionLiquidity(), l);
        assertEq(hook.tickLower(), PUT_LOWER);
    }

    function test_flip_emptyVault_onlyMovesRange() public {
        _swapToTick(true, FAR_BELOW);
        assertEq(uint8(hook.mode()), uint8(Strikewheel.Mode.CALL));
        assertEq(hook.tickLower(), CALL_LOWER);
        assertEq(hook.positionLiquidity(), 0);
    }

    function test_depositAndWithdrawInCallMode_useETH() public {
        _deposit(alice, 100_000e6);
        _swapToTick(true, FAR_BELOW);

        uint256 ethBefore = bob.balance;
        (uint256 shares, uint256 paid0, uint256 paid1,) = _deposit(bob, 10 ether);
        assertGt(shares, 0);
        assertApproxEqRel(paid0, 10 ether, 1e16, "principal in ETH (+ pro-rata idle)");
        assertEq(paid1, 0);
        assertEq(ethBefore - bob.balance, paid0);

        (uint256 out0, uint256 out1) = _withdrawAll(bob);
        assertLe(out0, paid0, "rounding favours the vault");
        // Rounding is one liquidity unit, which in an ETH range at ~3000 USDC/ETH is ~1.1e3 wei.
        assertApproxEqAbs(out0, paid0, 1e4);
        assertEq(out1, 0);
    }

    // =============================================================================================================
    // The wheel
    // =============================================================================================================

    /// Price falls through the PUT -> vault holds ETH in a CALL -> price rises through the CALL -> vault holds USDC
    /// in a PUT again, with more USDC than it started with (bought low in the PUT, sold higher in the CALL, plus fees).
    function test_fullWheelCycle() public {
        (uint256 sharesA,, uint256 paidA,) = _deposit(alice, 100_000e6);
        (uint256 sharesB,, uint256 paidB,) = _deposit(bob, 50_000e6);
        uint256 supply = hook.totalSupply();
        _log("0. deposited (PUT)");

        // 1. Price falls through the PUT: USDC -> ETH, flip to CALL.
        vm.warp(vm.getBlockTimestamp() + 2 days);
        vm.roll(vm.getBlockNumber() + 1);
        _swapToTick(true, FAR_BELOW);
        _log("1. price fell through PUT -> CALL");
        assertEq(uint8(hook.mode()), uint8(Strikewheel.Mode.CALL));
        (uint256 eth1, uint256 usd1) = _vaultTotals();
        assertEq(usd1, 0);
        assertGt(eth1, 0);
        assertEq(hook.totalSupply(), supply);

        // 2. Price rises through the CALL: ETH -> USDC, flip back to PUT.
        vm.warp(vm.getBlockTimestamp() + 2 days);
        vm.roll(vm.getBlockNumber() + 1);
        _swapToTick(false, FAR_ABOVE);
        _log("2. price rose through CALL -> PUT");
        assertEq(uint8(hook.mode()), uint8(Strikewheel.Mode.PUT));
        (uint256 eth2, uint256 usd2) = _vaultTotals();
        assertGt(usd2, paidA + paidB, "the wheel made money: CALL strikes above PUT strikes, plus fees");
        assertLt(eth2, 1e12, "only fee dust left in ETH");
        assertEq(hook.totalSupply(), supply);

        // 3. Everyone exits pro-rata.
        (uint256 a0, uint256 a1) = _withdrawAll(alice);
        (uint256 b0, uint256 b1) = _withdrawAll(bob);
        console2.log("alice out USDC", a1, "ETH", a0);
        console2.log("bob   out USDC", b1, "ETH", b0);
        assertGt(a1, paidA);
        assertGt(b1, paidB);
        assertApproxEqRel(a1 * sharesB, b1 * sharesA, 1e12, "pro-rata to shares");
        _assertClaimsCoverIdle();
    }

    /// The attack spot-anchored flips would allow: sell through the PUT, overshoot the price to near zero for free,
    /// then buy the vault's ETH back from a CALL placed at the fake price. With strike anchoring the CALL sits above
    /// the PUT strike, so the round trip costs the attacker money on both legs.
    function test_overshootAttack_isUnprofitable() public {
        _deposit(alice, 100_000e6);
        uint256 eth0 = trader.balance;
        uint256 usd0 = usdcToken.balanceOf(trader);

        // Leg 1: sell ETH through the PUT and push the price far below for free.
        _swapToTick(true, TickMath.MIN_TICK + 1_000);
        assertEq(uint8(hook.mode()), uint8(Strikewheel.Mode.CALL));
        assertEq(hook.tickLower(), CALL_LOWER, "CALL not placed at the manipulated price");

        // Leg 2: buy all the vault's ETH back.
        _swapToTick(false, FAR_ABOVE);

        assertLt(trader.balance, eth0, "attacker lost ETH");
        assertLt(usdcToken.balanceOf(trader), usd0, "attacker lost USDC");
        (, uint256 usd) = _vaultTotals();
        assertGt(usd, 100_000e6, "vault gained");
    }

    // =============================================================================================================
    // Rolls
    // =============================================================================================================

    function test_roll_putFollowsPriceUp_cappedAtMaxStep() public {
        _deposit(alice, 100_000e6);
        (, uint256 usdBefore) = _vaultTotals();
        _swapToTick(false, START_TICK + 5_000); // free move up, no liquidity above the PUT

        vm.warp(hook.epochExpiry());
        vm.roll(vm.getBlockNumber() + 1);
        vm.prank(makeAddr("anyone"));
        hook.roll();

        // target upper = floor(START+5000 - 600) = -191860, capped at old upper + 1200
        assertEq(hook.tickUpper(), PUT_UPPER + MAX_ROLL_STEP);
        assertEq(hook.tickLower(), PUT_UPPER + MAX_ROLL_STEP - WIDTH);
        assertEq(uint8(hook.mode()), uint8(Strikewheel.Mode.PUT));
        assertEq(hook.epochExpiry(), vm.getBlockTimestamp() + EPOCH);
        (, uint256 usdAfter) = _vaultTotals();
        assertLe(usdAfter, usdBefore);
        assertApproxEqAbs(usdAfter, usdBefore, 2, "USDC carried over to the new range");
        _assertClaimsCoverIdle();
    }

    function test_roll_putWithinStep_followsPriceExactly() public {
        _deposit(alice, 100_000e6);
        _swapToTick(false, START_TICK + 300);
        vm.warp(hook.epochExpiry());
        vm.roll(vm.getBlockNumber() + 1);
        hook.roll();
        assertEq(hook.tickUpper(), PUT_UPPER + 300, "floor(START+300 - 600)");
    }

    /// A push inside the rolling block is ignored: the roll uses min(live tick, start-of-block tick) for a PUT.
    function test_roll_sameBlockPriceManipulation_isIgnored() public {
        _deposit(alice, 100_000e6);
        vm.warp(hook.epochExpiry());
        vm.roll(vm.getBlockNumber() + 1);

        // The attacker's own swap pushes the price up and triggers the roll in afterSwap.
        _swapToTick(false, START_TICK + 5_000);

        assertEq(hook.refTick(), START_TICK, "reference = start of block");
        assertEq(hook.tickUpper(), PUT_UPPER, "range did not chase the manipulated price");
        assertEq(hook.epochExpiry(), vm.getBlockTimestamp() + EPOCH, "epoch renewed");
    }

    /// Moving a PUT down (buying ETH cheaper) is the safe direction and is not capped.
    function test_roll_putMovesDown_uncapped() public {
        _deposit(alice, 100_000e6);
        _swapToTick(true, START_TICK - 300); // falls, but stays above the PUT (free move)
        vm.warp(hook.epochExpiry());
        vm.roll(vm.getBlockNumber() + 1);
        hook.roll();
        assertEq(hook.tickUpper(), PUT_UPPER - 300, "floor(START-300 - 600)");
    }

    function test_roll_callWalksDown_oneStepPerEpoch() public {
        _deposit(alice, 100_000e6);
        _swapToTick(true, FAR_BELOW); // flip to CALL at the strike; spot is far below
        (uint256 ethBefore,) = _vaultTotals();

        for (uint256 i = 1; i <= 3; i++) {
            vm.warp(hook.epochExpiry());
            vm.roll(vm.getBlockNumber() + 1);
            hook.roll();
            assertEq(hook.tickLower(), CALL_LOWER - int24(int256(i)) * MAX_ROLL_STEP, "one step per epoch");
            assertEq(hook.tickUpper() - hook.tickLower(), WIDTH);
        }
        (uint256 ethAfter,) = _vaultTotals();
        assertApproxEqAbs(ethAfter, ethBefore, 10, "ETH carried over");
    }

    function test_roll_waitsWhilePriceInRange_thenRollsOnExit() public {
        _deposit(alice, 100_000e6);
        vm.warp(hook.epochExpiry() + 1);
        vm.roll(vm.getBlockNumber() + 1);

        _swapToTick(true, PUT_LOWER + 600); // into the range, expired: nothing happens
        assertEq(hook.tickUpper(), PUT_UPPER);
        assertFalse(hook.canRoll());
        vm.expectRevert(Strikewheel.NothingToRoll.selector);
        hook.roll();

        vm.roll(vm.getBlockNumber() + 1);
        _swapToTick(false, START_TICK); // exits on the uncrossed side: the same swap rolls
        assertEq(uint8(hook.mode()), uint8(Strikewheel.Mode.PUT));
        // ref = start of this block (inside the old range) => the PUT moves down (safe side), not up
        assertEq(hook.tickUpper(), PUT_LOWER);
        assertEq(hook.epochExpiry(), vm.getBlockTimestamp() + EPOCH);
    }

    function test_roll_revertsBeforeExpiry() public {
        _deposit(alice, 100_000e6);
        assertFalse(hook.canRoll());
        vm.expectRevert(Strikewheel.NothingToRoll.selector);
        hook.roll();
    }

    function test_roll_unchangedRange_onlyRenewsEpoch() public {
        _deposit(alice, 100_000e6);
        uint128 l = hook.positionLiquidity();
        vm.warp(hook.epochExpiry());
        vm.roll(vm.getBlockNumber() + 1);
        hook.roll();
        assertEq(hook.tickUpper(), PUT_UPPER);
        assertEq(hook.positionLiquidity(), l, "no liquidity moved");
        assertEq(hook.epochExpiry(), vm.getBlockTimestamp() + EPOCH);
    }

    // =============================================================================================================
    // Gas and robustness
    // =============================================================================================================

    function test_flipGasOverhead() public {
        _deposit(alice, 100_000e6);
        uint256 g = gasleft();
        _swapToTick(true, PUT_LOWER + 60); // no flip
        uint256 plain = g - gasleft();
        _swapToTick(false, START_TICK);
        g = gasleft();
        _swapToTick(true, FAR_BELOW); // flip
        uint256 flipping = g - gasleft();
        console2.log("swap gas without flip", plain);
        console2.log("swap gas with flip   ", flipping);
        assertLt(flipping - plain, 400_000, "bounded: one remove + one add + claims");
    }

    /// Random swap sequences across both flips and rolls never revert, keep the vault consistent, and let everyone
    /// exit at the end.
    function testFuzz_randomSwaps_neverRevert_andStayConsistent(uint256 seed) public {
        _deposit(alice, 100_000e6);
        _deposit(bob, 30_000e6);

        for (uint256 i; i < 8; i++) {
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            bool down = r % 2 == 0;
            int24 target = int24(int256(START_TICK) + int256(r >> 8) % 20_000);
            vm.warp(vm.getBlockTimestamp() + (r >> 40) % 10 days);
            vm.roll(vm.getBlockNumber() + 1);
            int24 t = _tick();
            if (down ? target >= t : target <= t) continue;
            _swapToTick(down, target);

            // Invariants after every swap: never left in a crossed state, claims back the idle counters.
            int24 tick = _tick();
            if (hook.mode() == Strikewheel.Mode.PUT) assertGe(tick, hook.tickLower(), "PUT crossed but not flipped");
            else assertLt(tick, hook.tickUpper(), "CALL crossed but not flipped");
            _assertClaimsCoverIdle();
        }

        _withdrawAll(alice);
        _withdrawAll(bob);
        assertEq(hook.totalSupply(), hook.DEAD_SHARES());
        _assertClaimsCoverIdle();
    }

    // =============================================================================================================
    // Helpers
    // =============================================================================================================

    /// @dev Everything the vault owns (position at the current price + idle), as if all shares were burned.
    function _vaultTotals() internal view returns (uint256 eth, uint256 usd) {
        return hook.previewWithdraw(hook.totalSupply());
    }

    function _assertClaimsCoverIdle() internal view {
        assertGe(manager.balanceOf(address(hook), CurrencyLibrary.ADDRESS_ZERO.toId()), hook.idle0(), "ETH claims");
        assertGe(manager.balanceOf(address(hook), usdc.toId()), hook.idle1(), "USDC claims");
    }

    function _log(string memory step) internal view {
        (uint256 eth, uint256 usd) = _vaultTotals();
        console2.log(step);
        console2.log("  mode (0=PUT,1=CALL)", uint8(hook.mode()));
        console2.log("  range", vm.toString(hook.tickLower()), vm.toString(hook.tickUpper()));
        console2.log("  tick ", vm.toString(_tick()));
        console2.log("  vault ETH (wei)", eth, "USDC (6dp)", usd);
        console2.log("  idle ETH", hook.idle0(), "idle USDC", hook.idle1());
    }
}
