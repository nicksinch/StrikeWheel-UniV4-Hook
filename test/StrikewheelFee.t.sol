// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Vm} from "forge-std/Vm.sol";
import {console2} from "forge-std/console2.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";

import {Strikewheel} from "../src/Strikewheel.sol";
import {StrikewheelFixture} from "./utils/StrikewheelFixture.sol";

/// @notice Phase 3: the dynamic volatility fee.
contract StrikewheelFeeTest is StrikewheelFixture {
    uint256 internal constant BLOCK_TIME = 12;
    int24 internal constant MID_RANGE = -197460; // inside the initial PUT range

    // =============================================================================================================
    // Basics
    // =============================================================================================================

    function test_calmMarket_chargesBaseFee() public {
        assertEq(hook.currentFee(), BASE_FEE);
        assertEq(_moveTo(START_TICK + 100), BASE_FEE, "first swap: no history yet");
        _nextBlock(BLOCK_TIME);
        assertEq(_moveTo(START_TICK), BASE_FEE + 100 * FEE_PER_TICK, "previous block moved 100 ticks");
    }

    /// The fee each swap pays is exactly what `currentFee()` quoted just before it.
    function test_currentFee_predictsChargedFee() public {
        for (uint256 i; i < 5; i++) {
            _nextBlock(BLOCK_TIME);
            uint24 quoted = hook.currentFee();
            uint24 charged = _moveTo(i % 2 == 0 ? START_TICK + 300 : START_TICK);
            assertEq(charged, quoted);
        }
    }

    // =============================================================================================================
    // Rising with volatility
    // =============================================================================================================

    function test_feeRisesAfterVolatileBlocks() public {
        uint24 last = hook.currentFee();
        for (uint256 i; i < 5; i++) {
            _moveTo(i % 2 == 0 ? START_TICK + 200 : START_TICK); // 200-tick swing every block
            _nextBlock(BLOCK_TIME);
            uint24 fee = hook.currentFee();
            console2.log("block", i + 1, "fee (pips)", fee);
            assertGt(fee, last, "fee rises while the market keeps moving");
            last = fee;
        }
        // First sample adds exactly 200 ticks: 3000 + 200 * 10 = 5000 (checked via the first block below).
        assertLe(last, MAX_FEE);
    }

    function test_firstVolatileBlock_exactFee() public {
        _moveTo(START_TICK + 200);
        _nextBlock(BLOCK_TIME);
        assertEq(hook.currentFee(), 5_000, "3000 + 200 ticks * 10 pips");
        _moveTo(START_TICK);
        _nextBlock(BLOCK_TIME);
        // 200e6 decayed by 12s of a 1h half-life (linear part: 200e6 * 12 / 7200 = 333_333) + new 200e6 sample
        // vol = 399_666_667 (ticks * 1e6) => fee = 3000 + floor(399_666_667 * 10 / 1e6) = 3000 + 3996
        assertEq(hook.currentFee(), 6_996);
    }

    function test_feeClampedAtMax() public {
        for (uint256 i; i < 10; i++) {
            _moveTo(i % 2 == 0 ? START_TICK + 5_000 : START_TICK);
            _nextBlock(BLOCK_TIME);
        }
        assertEq(hook.currentFee(), MAX_FEE);
        assertEq(_moveTo(START_TICK + 100), MAX_FEE, "charged fee is clamped too");
    }

    function test_feeClampedAtMin() public {
        hook.setFeeParams(Strikewheel.FeeParams(100, MIN_FEE, MAX_FEE, FEE_PER_TICK, MAX_TICK_DELTA, HALF_LIFE));
        assertEq(hook.currentFee(), MIN_FEE);
    }

    // =============================================================================================================
    // Manipulation resistance
    // =============================================================================================================

    /// Swaps inside a block can't raise the fee that block pays, and a move out and back within one block leaves no
    /// trace in the estimate.
    function test_sameBlockSwaps_cannotPumpFee() public {
        _nextBlock(BLOCK_TIME);
        uint24 start = hook.currentFee();
        for (uint256 i; i < 10; i++) {
            uint24 charged = _moveTo(i % 2 == 0 ? START_TICK + 5_000 : START_TICK);
            assertEq(charged, start, "same block, same fee");
        }
        _nextBlock(BLOCK_TIME);
        assertEq(hook.currentFee(), start, "net move over the block was zero");
    }

    /// One block contributes at most `maxTickDelta` ticks, however far the price moved.
    function test_oneBlockSample_isCapped() public {
        _moveTo(START_TICK + 20_000);
        _nextBlock(BLOCK_TIME);
        assertEq(hook.currentFee(), BASE_FEE + MAX_TICK_DELTA * FEE_PER_TICK);
    }

    // =============================================================================================================
    // Decaying when calm
    // =============================================================================================================

    function test_feeDecaysWhenCalm() public {
        for (uint256 i; i < 4; i++) {
            _moveTo(i % 2 == 0 ? START_TICK + 300 : START_TICK);
            _nextBlock(BLOCK_TIME);
        }
        // First swap of this block records the last sample; moving back leaves a zero net move for the block.
        _moveTo(START_TICK + 60);
        _moveTo(START_TICK);
        uint256 vol = hook.currentVolatilityTicks();
        uint24 hot = hook.currentFee();
        assertGt(hot, BASE_FEE);

        _nextBlock(HALF_LIFE); // one quiet block, one half-life later
        assertApproxEqAbs(hook.currentVolatilityTicks(), vol / 2, 1, "halves after one half-life");
        uint24 cooled = hook.currentFee();
        assertApproxEqAbs(cooled - BASE_FEE, (hot - BASE_FEE) / 2, 1, "fee premium halves too");

        _nextBlock(20 * HALF_LIFE);
        assertEq(hook.currentFee(), BASE_FEE, "back to base when calm");
    }

    function testFuzz_decayIsMonotonic(uint32 dt1, uint32 dt2) public {
        dt1 = uint32(bound(dt1, 0, 30 days));
        dt2 = uint32(bound(dt2, 0, 30 days));
        _moveTo(START_TICK + 400);
        _nextBlock(BLOCK_TIME);
        _moveTo(START_TICK);

        vm.warp(vm.getBlockTimestamp() + dt1);
        uint256 a = hook.currentVolatilityTicks();
        uint24 feeA = hook.currentFee();
        vm.warp(vm.getBlockTimestamp() + dt2);
        assertLe(hook.currentVolatilityTicks(), a);
        assertLe(hook.currentFee(), feeA);
    }

    // =============================================================================================================
    // Premium
    // =============================================================================================================

    /// The same trade into the vault's range pays the vault more premium after a volatile period.
    function test_volatileMarket_earnsMorePremium() public {
        _deposit(alice, 100_000e6);
        uint256 snap = vm.snapshotState();

        _nextBlock(BLOCK_TIME);
        _moveTo(MID_RANGE);
        (uint256 calmFees,) = hook.pendingFees();

        vm.revertToState(snap);
        for (uint256 i; i < 4; i++) {
            _moveTo(i % 2 == 0 ? START_TICK + 400 : START_TICK); // free moves above the PUT
            _nextBlock(BLOCK_TIME);
        }
        uint24 fee = hook.currentFee();
        _moveTo(MID_RANGE);
        (uint256 hotFees,) = hook.pendingFees();

        console2.log("premium calm (wei ETH)", calmFees, "volatile", hotFees);
        assertGt(hotFees, calmFees);
        // Same price move => same net input; the fee is charged on the gross input, so fees = net * f / (1 - f).
        assertApproxEqRel(
            hotFees * BASE_FEE * (1e6 - fee), calmFees * fee * (1e6 - BASE_FEE), 1e15, "premium scales with f/(1-f)"
        );
    }

    // =============================================================================================================
    // Configuration
    // =============================================================================================================

    function test_setFeeParams_onlyOwner() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        hook.setFeeParams(_feeParams());
    }

    function test_setFeeParams_validates() public {
        Strikewheel.FeeParams memory fp = _feeParams();
        fp.maxFee = hook.MAX_FEE_CAP() + 1;
        vm.expectRevert(Strikewheel.InvalidParams.selector);
        hook.setFeeParams(fp);

        fp = _feeParams();
        fp.minFee = fp.maxFee + 1;
        vm.expectRevert(Strikewheel.InvalidParams.selector);
        hook.setFeeParams(fp);

        fp = _feeParams();
        fp.halfLife = 0;
        vm.expectRevert(Strikewheel.InvalidParams.selector);
        hook.setFeeParams(fp);
    }

    function test_setFeeParams_appliesToNextSwap() public {
        hook.setFeeParams(Strikewheel.FeeParams(10_000, MIN_FEE, MAX_FEE, FEE_PER_TICK, MAX_TICK_DELTA, HALF_LIFE));
        assertEq(_moveTo(START_TICK + 100), 10_000);
    }

    // =============================================================================================================
    // Fuzz
    // =============================================================================================================

    /// Over random markets, the charged fee always equals the quote and stays within [minFee, maxFee].
    function testFuzz_feeBoundedAndPredictable(uint256 seed) public {
        _deposit(alice, 100_000e6);
        for (uint256 i; i < 12; i++) {
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            if (r % 3 != 0) _nextBlock(r % 2 hours);
            int24 target = int24(int256(START_TICK) + int256((r >> 16) % 8_000) - 4_000);
            if (target == _tick()) continue;
            uint24 quoted = hook.currentFee();
            uint24 charged = _moveTo(target);
            assertEq(charged, quoted);
            assertGe(charged, MIN_FEE);
            assertLe(charged, MAX_FEE);
        }
    }

    // =============================================================================================================
    // Helpers
    // =============================================================================================================

    function _nextBlock(uint256 dt) internal {
        vm.roll(vm.getBlockNumber() + 1);
        vm.warp(vm.getBlockTimestamp() + dt);
    }

    /// @dev Swaps to `tick` and returns the LP fee the PoolManager charged (from its Swap event).
    function _moveTo(int24 tick) internal returns (uint24 fee) {
        vm.recordLogs();
        _swapToTick(tick < _tick(), tick);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter == address(manager) && logs[i].topics[0] == IPoolManager.Swap.selector) {
                (,,,,, fee) = abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
                return fee;
            }
        }
        revert("no Swap event");
    }
}
