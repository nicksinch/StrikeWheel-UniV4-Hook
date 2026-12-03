// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

import {Strikewheel} from "../src/Strikewheel.sol";
import {StrikewheelFixture} from "./utils/StrikewheelFixture.sol";

/// @notice Phase 4: a curator that tunes range parameters within owner-set bounds and can never touch funds.
contract StrikewheelCuratorTest is StrikewheelFixture {
    address internal curatorAddr = makeAddr("curator");

    int24 internal constant PUT_LOWER = -198060;
    int24 internal constant FAR_BELOW = START_TICK - 30_000;

    function setUp() public override {
        super.setUp();
        hook.setCurator(curatorAddr);
        hook.setParamBounds(
            Strikewheel.ParamBounds({
                min: Strikewheel.Params(60, 600, 600, 1 days), max: Strikewheel.Params(3000, 6000, 6000, 30 days)
            })
        );
    }

    // =============================================================================================================
    // Access control and bounds
    // =============================================================================================================

    function test_defaultBounds_lockParamsToInitialValues() public {
        (Strikewheel h,) = _freshHook();
        Strikewheel.ParamBounds memory b = h.paramBounds();
        assertEq(b.min.offsetTicks, OFFSET);
        assertEq(b.max.offsetTicks, OFFSET);
        assertEq(b.min.widthTicks, WIDTH);
        assertEq(b.max.epochLength, EPOCH);
    }

    function test_onlyOwner_setsCuratorAndBounds() public {
        Strikewheel.ParamBounds memory b = hook.paramBounds();
        vm.startPrank(curatorAddr);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, curatorAddr));
        hook.setCurator(curatorAddr);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, curatorAddr));
        hook.setParamBounds(b);
        vm.stopPrank();
    }

    function test_setParamBounds_validates() public {
        Strikewheel.ParamBounds memory b = hook.paramBounds();
        b.min.widthTicks = b.max.widthTicks + 60; // min > max
        vm.expectRevert(Strikewheel.InvalidParams.selector);
        hook.setParamBounds(b);

        b = hook.paramBounds();
        b.max.offsetTicks = 61; // not aligned to tick spacing
        vm.expectRevert(Strikewheel.InvalidParams.selector);
        hook.setParamBounds(b);
    }

    function test_onlyCurator_queuesParams() public {
        vm.prank(alice);
        vm.expectRevert(Strikewheel.NotCurator.selector);
        hook.setPendingParams(_params());

        vm.expectRevert(Strikewheel.NotCurator.selector); // not even the owner
        hook.setPendingParams(_params());
    }

    function test_curatorParams_mustBeWithinBoundsAndAligned() public {
        vm.startPrank(curatorAddr);
        vm.expectRevert(Strikewheel.OutOfBounds.selector);
        hook.setPendingParams(Strikewheel.Params(OFFSET, 6060, MAX_ROLL_STEP, EPOCH)); // width above max

        vm.expectRevert(Strikewheel.OutOfBounds.selector);
        hook.setPendingParams(Strikewheel.Params(OFFSET, WIDTH, MAX_ROLL_STEP, 1 hours)); // epoch below min

        vm.expectRevert(Strikewheel.InvalidParams.selector);
        hook.setPendingParams(Strikewheel.Params(OFFSET + 1, WIDTH, MAX_ROLL_STEP, EPOCH)); // unaligned
        vm.stopPrank();
    }

    // =============================================================================================================
    // Changes apply at the next flip or roll, never mid-epoch
    // =============================================================================================================

    function test_queuedParams_doNotMoveTheCurrentPosition() public {
        _deposit(alice, 100_000e6);
        int24 lower = hook.tickLower();
        uint128 l = hook.positionLiquidity();

        vm.prank(curatorAddr);
        hook.setPendingParams(Strikewheel.Params(1200, 2400, 1200, 14 days));

        assertTrue(hook.hasPendingParams());
        assertEq(hook.tickLower(), lower);
        assertEq(hook.positionLiquidity(), l);
        (int24 offset,,,) = hook.params();
        assertEq(offset, OFFSET, "not active yet");
    }

    function test_queuedParams_applyAtNextFlip() public {
        _deposit(alice, 100_000e6);
        vm.prank(curatorAddr);
        hook.setPendingParams(Strikewheel.Params(1200, 2400, 1200, 14 days));

        _swapToTick(true, FAR_BELOW); // flip PUT -> CALL

        assertFalse(hook.hasPendingParams());
        (int24 offset, int24 width,, uint32 epoch) = hook.params();
        assertEq(offset, 1200);
        assertEq(width, 2400);
        assertEq(epoch, 14 days);
        assertEq(hook.tickLower(), PUT_LOWER + 1200, "new offset from the crossed strike");
        assertEq(hook.tickUpper() - hook.tickLower(), 2400, "new width");
        assertEq(hook.epochExpiry(), vm.getBlockTimestamp() + 14 days, "new epoch length");
    }

    function test_queuedParams_applyAtNextRoll() public {
        _deposit(alice, 100_000e6);
        vm.prank(curatorAddr);
        hook.setPendingParams(Strikewheel.Params(OFFSET, 3000, MAX_ROLL_STEP, 2 days));

        vm.warp(hook.epochExpiry());
        vm.roll(vm.getBlockNumber() + 1);
        hook.roll();

        assertEq(hook.tickUpper(), -196860, "same offset from the same price");
        assertEq(hook.tickUpper() - hook.tickLower(), 3000, "re-placed with the curated width");
        assertEq(hook.epochExpiry(), vm.getBlockTimestamp() + 2 days);
        assertGt(hook.positionLiquidity(), 0);
    }

    function test_queuedParams_discardedIfBoundsTightenedBeforeApplying() public {
        _deposit(alice, 100_000e6);
        vm.prank(curatorAddr);
        hook.setPendingParams(Strikewheel.Params(3000, WIDTH, MAX_ROLL_STEP, EPOCH));

        Strikewheel.ParamBounds memory b = hook.paramBounds();
        b.max.offsetTicks = 1200; // owner tightens
        hook.setParamBounds(b);

        vm.expectEmit(address(hook));
        emit Strikewheel.ParamsDiscarded(Strikewheel.Params(3000, WIDTH, MAX_ROLL_STEP, EPOCH));
        _swapToTick(true, FAR_BELOW);

        (int24 offset,,,) = hook.params();
        assertEq(offset, OFFSET, "old params kept");
        assertEq(hook.tickLower(), PUT_LOWER + OFFSET);
    }

    // =============================================================================================================
    // The curator can never move funds
    // =============================================================================================================

    function test_curatorCannotMoveFunds() public {
        _deposit(alice, 100_000e6);
        (uint256 eth, uint256 usd) = hook.previewWithdraw(hook.totalSupply());

        // Everything the curator can call:
        vm.startPrank(curatorAddr);
        hook.setPendingParams(Strikewheel.Params(60, 6000, 6000, 1 days));
        vm.expectRevert(); // has no shares
        hook.withdraw(1, 0, 0, curatorAddr, vm.getBlockTimestamp());
        vm.expectRevert(Strikewheel.NothingToRoll.selector); // can't force a roll mid-epoch
        hook.roll();
        vm.stopPrank();

        (uint256 eth2, uint256 usd2) = hook.previewWithdraw(hook.totalSupply());
        assertEq(eth2, eth);
        assertEq(usd2, usd);
        assertEq(usdcToken.balanceOf(curatorAddr), 0);
        assertEq(hook.balanceOf(curatorAddr), 0);

        // Even the most extreme in-bounds params, once applied, keep the value in the vault (just re-placed).
        _swapToTick(true, FAR_BELOW);
        (uint256 total0,) = hook.previewWithdraw(hook.totalSupply());
        assertGt(total0, 0);
        (uint256 a0,) = _withdrawAll(alice);
        assertGt(a0, 0, "depositor exits normally");
    }

    // =============================================================================================================
    // Fuzz
    // =============================================================================================================

    /// Any in-bounds curation produces a valid, single-sided range at the next flip.
    function testFuzz_curatedParams_alwaysProduceValidRanges(uint8 o, uint8 w, uint8 r, uint32 e) public {
        Strikewheel.Params memory p = Strikewheel.Params(
            int24(uint24(bound(o, 1, 50))) * TICK_SPACING,
            int24(uint24(bound(w, 10, 100))) * TICK_SPACING,
            int24(uint24(bound(r, 10, 100))) * TICK_SPACING,
            uint32(bound(e, 1 days, 30 days))
        );
        _deposit(alice, 100_000e6);
        vm.prank(curatorAddr);
        hook.setPendingParams(p);

        _swapToTick(true, FAR_BELOW);
        assertEq(uint8(hook.mode()), uint8(Strikewheel.Mode.CALL));
        assertEq(hook.tickUpper() - hook.tickLower(), p.widthTicks);
        assertGt(hook.tickLower(), _tick(), "CALL above the price");
        assertEq(hook.tickLower() % TICK_SPACING, 0);
        assertTrue(hook.canDeposit());
    }

    function _freshHook() internal returns (Strikewheel h, address target) {
        target = address(HOOK_FLAGS ^ (0x7777 << 144));
        deployCodeTo(
            "Strikewheel.sol:Strikewheel",
            abi.encode(manager, usdc, TICK_SPACING, _feeParams(), _params(), address(this)),
            target
        );
        h = Strikewheel(payable(target));
    }
}
