// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

/// @title RangeMath
/// @notice Tick helpers for placing Strikewheel's single-sided "option" ranges.
/// @dev All results are aligned to `tickSpacing`. Rounding is done towards -infinity (floor) or
///      +infinity (ceil); Solidity's `/` truncates towards zero, so negative ticks need a correction.
library RangeMath {
    /// @notice Largest multiple of `spacing` that is <= `tick`.
    function floorToSpacing(int24 tick, int24 spacing) internal pure returns (int24) {
        int24 compressed = tick / spacing;
        if (tick < 0 && tick % spacing != 0) compressed--;
        return compressed * spacing;
    }

    /// @notice Smallest multiple of `spacing` that is >= `tick`.
    function ceilToSpacing(int24 tick, int24 spacing) internal pure returns (int24) {
        int24 compressed = tick / spacing;
        if (tick > 0 && tick % spacing != 0) compressed++;
        return compressed * spacing;
    }

    /// @notice PUT range: entirely below `refTick`, so it holds only currency1 (USDC).
    /// @dev tickUpper = floor(refTick - offset), tickLower = tickUpper - width.
    ///      Returns ok = false if the range would fall outside the usable tick bounds.
    function putRange(int24 refTick, int24 offset, int24 width, int24 spacing)
        internal
        pure
        returns (int24 tickLower, int24 tickUpper, bool ok)
    {
        int256 upper = int256(floorToSpacing(_clampTick(int256(refTick) - offset), spacing));
        int256 lower = upper - width;
        ok = lower >= TickMath.minUsableTick(spacing) && upper <= TickMath.maxUsableTick(spacing);
        if (ok) (tickLower, tickUpper) = (int24(lower), int24(upper));
    }

    /// @notice CALL range: entirely above `refTick`, so it holds only currency0 (ETH).
    /// @dev tickLower = ceil(refTick + offset), tickUpper = tickLower + width. Requires offset >= 1 so that
    ///      tickLower > refTick strictly (a range whose lower tick equals the current tick is "in range").
    ///      Returns ok = false if the range would fall outside the usable tick bounds.
    function callRange(int24 refTick, int24 offset, int24 width, int24 spacing)
        internal
        pure
        returns (int24 tickLower, int24 tickUpper, bool ok)
    {
        int256 lower = int256(ceilToSpacing(_clampTick(int256(refTick) + offset), spacing));
        int256 upper = lower + width;
        ok = lower >= TickMath.minUsableTick(spacing) && upper <= TickMath.maxUsableTick(spacing);
        if (ok) (tickLower, tickUpper) = (int24(lower), int24(upper));
    }

    /// @dev Keeps intermediate values inside int24 so the spacing helpers cannot overflow.
    function _clampTick(int256 tick) private pure returns (int24) {
        if (tick < TickMath.MIN_TICK) return TickMath.MIN_TICK;
        if (tick > TickMath.MAX_TICK) return TickMath.MAX_TICK;
        return int24(tick);
    }
}
