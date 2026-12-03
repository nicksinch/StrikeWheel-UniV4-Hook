// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {RangeMath} from "../src/libraries/RangeMath.sol";

contract RangeMathTest is Test {
    function test_floorCeil_examples() public pure {
        assertEq(RangeMath.floorToSpacing(125, 60), 120);
        assertEq(RangeMath.floorToSpacing(120, 60), 120);
        assertEq(RangeMath.floorToSpacing(-1, 60), -60);
        assertEq(RangeMath.floorToSpacing(-60, 60), -60);
        assertEq(RangeMath.floorToSpacing(-125, 60), -180);
        assertEq(RangeMath.ceilToSpacing(125, 60), 180);
        assertEq(RangeMath.ceilToSpacing(1, 60), 60);
        assertEq(RangeMath.ceilToSpacing(-1, 60), 0);
        assertEq(RangeMath.ceilToSpacing(-125, 60), -120);
        assertEq(RangeMath.ceilToSpacing(-120, 60), -120);
    }

    function testFuzz_floorToSpacing(int24 tick, int24 spacing) public pure {
        spacing = int24(bound(spacing, 1, 1000));
        tick = int24(bound(tick, TickMath.MIN_TICK, TickMath.MAX_TICK));
        int24 f = RangeMath.floorToSpacing(tick, spacing);
        assertEq(f % spacing, 0, "aligned");
        assertLe(f, tick, "floor <= tick");
        assertGt(int256(f) + spacing, tick, "tick < floor + spacing");
    }

    function testFuzz_ceilToSpacing(int24 tick, int24 spacing) public pure {
        spacing = int24(bound(spacing, 1, 1000));
        tick = int24(bound(tick, TickMath.MIN_TICK, TickMath.MAX_TICK));
        int24 c = RangeMath.ceilToSpacing(tick, spacing);
        assertEq(c % spacing, 0, "aligned");
        assertGe(c, tick, "ceil >= tick");
        assertLt(int256(c) - spacing, tick, "ceil - spacing < tick");
    }

    /// PUT: entirely below the tick (tick >= tickUpper => position holds only currency1), aligned, exact width.
    function testFuzz_putRange(int24 tick, uint8 offsetMul, uint8 widthMul, int24 spacing) public pure {
        spacing = int24(bound(spacing, 1, 200));
        tick = int24(bound(tick, TickMath.MIN_TICK, TickMath.MAX_TICK));
        int24 offset = int24(uint24(bound(offsetMul, 1, 50))) * spacing;
        int24 width = int24(uint24(bound(widthMul, 1, 50))) * spacing;
        (int24 lower, int24 upper, bool ok) = RangeMath.putRange(tick, offset, width, spacing);
        if (!ok) return;
        assertEq(upper - lower, width, "width");
        assertEq(upper % spacing, 0, "aligned");
        assertGe(tick, upper, "below price");
        assertLe(upper, int256(tick) - offset, "offset respected");
        assertGt(int256(upper) + spacing, int256(tick) - offset, "tightest aligned upper");
        assertGe(lower, TickMath.minUsableTick(spacing));
    }

    /// CALL: entirely above the tick (tick < tickLower => position holds only currency0), aligned, exact width.
    function testFuzz_callRange(int24 tick, uint8 offsetMul, uint8 widthMul, int24 spacing) public pure {
        spacing = int24(bound(spacing, 1, 200));
        tick = int24(bound(tick, TickMath.MIN_TICK, TickMath.MAX_TICK));
        int24 offset = int24(uint24(bound(offsetMul, 1, 50))) * spacing;
        int24 width = int24(uint24(bound(widthMul, 1, 50))) * spacing;
        (int24 lower, int24 upper, bool ok) = RangeMath.callRange(tick, offset, width, spacing);
        if (!ok) return;
        assertEq(upper - lower, width, "width");
        assertEq(lower % spacing, 0, "aligned");
        assertLt(tick, lower, "strictly above price");
        assertGe(lower, int256(tick) + offset, "offset respected");
        assertLe(upper, TickMath.maxUsableTick(spacing));
    }

    function test_ranges_outOfBounds_notOk() public pure {
        (,, bool ok) = RangeMath.putRange(TickMath.MIN_TICK + 10, 60, 600, 60);
        assertFalse(ok);
        (,, ok) = RangeMath.callRange(TickMath.MAX_TICK - 10, 60, 600, 60);
        assertFalse(ok);
    }
}
