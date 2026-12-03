// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";

import {Strikewheel} from "../src/Strikewheel.sol";
import {StrikewheelFixture} from "./utils/StrikewheelFixture.sol";

contract StrikewheelTest is StrikewheelFixture {
    using StateLibrary for IPoolManager;

    int24 internal constant PUT_UPPER = -196860; // floor(-196260 - 600)
    int24 internal constant PUT_LOWER = -198060; // PUT_UPPER - 1200
    int24 internal constant MID_RANGE = -197460;

    /// @dev Routers refund unused ETH to the caller.
    receive() external payable {}

    // =============================================================================================================
    // Deployment, permissions, pool initialization
    // =============================================================================================================

    function test_hookAddressEncodesPermissions() public view {
        IHooks h = IHooks(address(hook));
        assertTrue(Hooks.hasPermission(h, Hooks.AFTER_INITIALIZE_FLAG));
        assertTrue(Hooks.hasPermission(h, Hooks.BEFORE_ADD_LIQUIDITY_FLAG));
        assertTrue(Hooks.hasPermission(h, Hooks.BEFORE_SWAP_FLAG));
        assertTrue(Hooks.hasPermission(h, Hooks.AFTER_SWAP_FLAG));
        assertFalse(Hooks.hasPermission(h, Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG));
        assertFalse(Hooks.hasPermission(h, Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG));
        assertFalse(Hooks.hasPermission(h, Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG));
    }

    /// Forge tests don't enforce the contract size limit, so check it explicitly: the hook must be deployable.
    function test_bytecodeFitsEip170() public view {
        assertLt(address(hook).code.length, 24_576);
    }

    function test_hookMiner_findsDeployableAddress() public {
        bytes memory args = abi.encode(manager, usdc, TICK_SPACING, _feeParams(), _params(), address(this));
        (address mined, bytes32 salt) = HookMiner.find(address(this), HOOK_FLAGS, type(Strikewheel).creationCode, args);
        Strikewheel h = new Strikewheel{salt: salt}(manager, usdc, TICK_SPACING, _feeParams(), _params(), address(this));
        assertEq(address(h), mined);
        assertEq(uint160(address(h)) & Hooks.ALL_HOOK_MASK, HOOK_FLAGS);
    }

    function test_constructor_rejectsBadParams() public {
        address target = address(HOOK_FLAGS ^ (0x5555 << 144));
        Strikewheel.Params[5] memory bad = [
            Strikewheel.Params(0, WIDTH, MAX_ROLL_STEP, EPOCH), // zero offset
            Strikewheel.Params(OFFSET + 1, WIDTH, MAX_ROLL_STEP, EPOCH), // unaligned offset
            Strikewheel.Params(OFFSET, 0, MAX_ROLL_STEP, EPOCH), // zero width
            Strikewheel.Params(OFFSET, WIDTH, 0, EPOCH), // zero roll step
            Strikewheel.Params(OFFSET, WIDTH, MAX_ROLL_STEP, 0) // zero epoch
        ];
        // deployCodeTo wraps constructor reverts, so match any revert, then prove the same target deploys fine
        // with valid params (i.e. the revert came from the params check, not the address).
        for (uint256 i; i < bad.length; i++) {
            bytes memory args = abi.encode(manager, usdc, TICK_SPACING, _feeParams(), bad[i], address(this));
            vm.expectRevert();
            this.deployAt(args, target);
        }
        this.deployAt(abi.encode(manager, usdc, TICK_SPACING, _feeParams(), _params(), address(this)), target);
    }

    function deployAt(bytes memory args, address target) external {
        deployCodeTo("Strikewheel.sol:Strikewheel", args, target);
    }

    function test_init_placesPutRangeBelowPrice() public view {
        assertTrue(hook.poolInitialized());
        assertEq(uint8(hook.mode()), uint8(Strikewheel.Mode.PUT));
        assertEq(hook.tickUpper(), PUT_UPPER);
        assertEq(hook.tickLower(), PUT_LOWER);
        assertEq(hook.epochExpiry(), vm.getBlockTimestamp() + EPOCH);
        assertGe(_tick(), hook.tickUpper());
        assertTrue(hook.canDeposit());
    }

    function test_init_revertsIfNotOwner() public {
        (Strikewheel h, PoolKey memory k) = _freshHookAndKey(0x5555);
        vm.prank(alice);
        vm.expectRevert(_wrapped(h, IHooks.afterInitialize.selector, Strikewheel.NotInitializer.selector));
        manager.initialize(k, TickMath.getSqrtPriceAtTick(START_TICK));
    }

    function test_init_revertsOnSecondPool() public {
        PoolKey memory k = poolKey;
        k.tickSpacing = 10; // different pool id, same hook
        vm.expectRevert(_wrapped(hook, IHooks.afterInitialize.selector, Strikewheel.PoolAlreadyInitialized.selector));
        manager.initialize(k, TickMath.getSqrtPriceAtTick(START_TICK));
    }

    function test_init_revertsOnWrongKey() public {
        (Strikewheel h, PoolKey memory k) = _freshHookAndKey(0x6666);
        uint160 sqrtP = TickMath.getSqrtPriceAtTick(START_TICK);
        bytes memory err = _wrapped(h, IHooks.afterInitialize.selector, Strikewheel.InvalidPoolKey.selector);

        PoolKey memory staticFee = k;
        staticFee.fee = 3000;
        vm.expectRevert(err);
        manager.initialize(staticFee, sqrtP);

        PoolKey memory wrongSpacing = k;
        wrongSpacing.tickSpacing = 10;
        vm.expectRevert(err);
        manager.initialize(wrongSpacing, sqrtP);

        // ERC20 / ERC20 pair instead of native ETH / USDC
        Currency other = Currency.wrap(address(new MockERC20("Other", "OTH", 18)));
        PoolKey memory noNative = k;
        (noNative.currency0, noNative.currency1) = other < usdc ? (other, usdc) : (usdc, other);
        vm.expectRevert(err);
        manager.initialize(noNative, sqrtP);
    }

    function test_beforeAddLiquidity_revertsForExternalLPs() public {
        vm.expectRevert(_wrapped(hook, IHooks.beforeAddLiquidity.selector, Strikewheel.OnlyHookLiquidity.selector));
        modifyLiquidityRouter.modifyLiquidity{value: 1 ether}(
            poolKey, ModifyLiquidityParams(PUT_LOWER, PUT_UPPER, 1e12, 0), ""
        );
    }

    function test_beforeSwap_returnsOverrideFee() public {
        vm.prank(address(manager));
        (bytes4 sel, BeforeSwapDelta delta, uint24 fee) =
            hook.beforeSwap(address(swapRouter), poolKey, SwapParams(true, -1, 0), "");
        assertEq(sel, IHooks.beforeSwap.selector);
        assertEq(BeforeSwapDelta.unwrap(delta), 0);
        assertEq(fee, BASE_FEE | LPFeeLibrary.OVERRIDE_FEE_FLAG);
    }

    function test_hookCallbacks_onlyPoolManager() public {
        vm.expectRevert();
        hook.beforeSwap(address(this), poolKey, SwapParams(true, -1, 0), "");
        vm.expectRevert();
        hook.unlockCallback("");
    }

    function test_receive_rejectsDirectETH() public {
        vm.prank(alice);
        (bool ok,) = address(hook).call{value: 1 ether}("");
        assertFalse(ok);
    }

    // =============================================================================================================
    // Pool mechanics the design relies on (verified, not assumed)
    // =============================================================================================================

    /// A range entirely below the current tick needs only currency1 (USDC); entirely above needs only currency0 (ETH).
    function test_rangeSides_belowHoldsUSDC_aboveHoldsETH() public {
        PoolKey memory plain = PoolKey(CurrencyLibrary.ADDRESS_ZERO, usdc, 3000, TICK_SPACING, IHooks(address(0)));
        manager.initialize(plain, TickMath.getSqrtPriceAtTick(START_TICK));
        usdcToken.mint(address(this), 1e15);
        usdcToken.approve(address(modifyLiquidityRouter), type(uint256).max);

        BalanceDelta below = modifyLiquidityRouter.modifyLiquidity{value: 1 ether}(
            plain, ModifyLiquidityParams(PUT_LOWER, PUT_UPPER, 1e15, 0), ""
        );
        assertEq(below.amount0(), 0, "below: no ETH");
        assertLt(below.amount1(), 0, "below: USDC paid");

        BalanceDelta above = modifyLiquidityRouter.modifyLiquidity{value: 100 ether}(
            plain, ModifyLiquidityParams(-195660, -194460, 1e15, 0), ""
        );
        assertLt(above.amount0(), 0, "above: ETH paid");
        assertEq(above.amount1(), 0, "above: no USDC");
    }

    /// The hook is the only LP, so outside its range the price moves for free. This is why ranges must never be
    /// placed relative to the spot price alone (see README, "price manipulation").
    function test_priceMovesForFreeOutsideRange() public {
        _deposit(alice, 100_000e6);
        uint256 usdcBefore = usdcToken.balanceOf(trader);
        uint256 ethBefore = trader.balance;

        BalanceDelta d = _swap(false, 1e6, TickMath.getSqrtPriceAtTick(START_TICK + 50_000));

        assertEq(d.amount0(), 0);
        assertEq(d.amount1(), 0);
        assertEq(_tick(), START_TICK + 50_000, "price moved +50k ticks");
        assertEq(usdcToken.balanceOf(trader), usdcBefore, "cost nothing");
        assertEq(trader.balance, ethBefore);
    }

    /// Selling ETH all the way through the PUT converts the position entirely to ETH, and the swap overshoots to its
    /// price limit far below the range (no other liquidity stops it).
    function test_sellThroughPut_positionAllETH_andPriceOvershoots() public {
        _deposit(alice, 100_000e6);
        _swapToTick(true, START_TICK - 30_000);

        assertEq(_tick(), START_TICK - 30_000, "overshot to the limit");
        (uint256 out0, uint256 out1) = hook.previewWithdraw(hook.balanceOf(alice));
        assertGt(out0, 0, "holds ETH");
        assertEq(out1, 0, "no USDC left");
    }

    // =============================================================================================================
    // Deposits
    // =============================================================================================================

    function test_firstDeposit_mintsLiquiditySharesAndLocksDeadShares() public {
        uint256 usdcBefore = usdcToken.balanceOf(alice);
        (uint256 shares, uint256 paid0, uint256 paid1, uint128 liquidity) = _deposit(alice, 100_000e6);

        assertEq(shares, liquidity - hook.DEAD_SHARES());
        assertEq(hook.balanceOf(hook.DEAD_ADDRESS()), hook.DEAD_SHARES());
        assertEq(hook.totalSupply(), liquidity);
        assertEq(hook.positionLiquidity(), liquidity);
        assertEq(paid0, 0, "PUT deposit needs no ETH");
        assertLe(paid1, 100_000e6);
        assertApproxEqAbs(paid1, 100_000e6, 1e3);
        assertEq(usdcBefore - usdcToken.balanceOf(alice), paid1);
        assertEq(usdcToken.balanceOf(address(hook)), 0, "everything is in the pool");
        assertEq(hook.idle0(), 0);
        assertEq(hook.idle1(), 0);
    }

    function test_deposit_matchesPreview() public {
        _deposit(alice, 50_000e6);
        uint128 l = hook.liquidityForAmount(12_345e6);
        (uint256 s, uint256 a0, uint256 a1) = hook.previewDeposit(l);
        vm.prank(bob);
        (uint256 shares, uint256 paid0, uint256 paid1) = hook.deposit(l, a1, bob, vm.getBlockTimestamp());
        assertEq(shares, s);
        assertEq(paid0, a0);
        assertEq(paid1, a1);
    }

    function test_deposit_secondDepositorIsProRata() public {
        (,,, uint128 lA) = _deposit(alice, 100_000e6);
        (uint256 sharesB,,, uint128 lB) = _deposit(bob, 50_000e6);
        // shares/liquidity ratio is 1 while there are no flips
        assertEq(sharesB, lB);
        assertEq(hook.positionLiquidity(), lA + lB);
    }

    function test_deposit_revertsIfFirstDepositTooSmall() public {
        uint128 l = hook.MIN_INITIAL_LIQUIDITY() - 1;
        vm.prank(alice);
        vm.expectRevert(Strikewheel.DepositTooSmall.selector);
        hook.deposit(l, type(uint256).max, alice, vm.getBlockTimestamp());
    }

    function test_deposit_revertsWhilePriceInRange() public {
        _deposit(alice, 100_000e6);
        _swapToTick(true, MID_RANGE);
        assertFalse(hook.canDeposit());
        uint128 l = hook.liquidityForAmount(1_000e6);
        vm.prank(bob);
        vm.expectRevert(Strikewheel.PositionNotSingleSided.selector);
        hook.deposit{value: 1 ether}(l, type(uint256).max, bob, vm.getBlockTimestamp());
    }

    function test_deposit_revertsOnSlippageAndDeadline() public {
        _deposit(alice, 100_000e6);
        uint128 l = hook.liquidityForAmount(1_000e6);
        (,, uint256 a1) = hook.previewDeposit(l);

        vm.prank(bob);
        vm.expectRevert(Strikewheel.Slippage.selector);
        hook.deposit(l, a1 - 1, bob, vm.getBlockTimestamp());

        vm.prank(bob);
        vm.expectRevert(Strikewheel.Expired.selector);
        hook.deposit(l, a1, bob, vm.getBlockTimestamp() - 1);
    }

    function test_deposit_refundsExcessETH() public {
        _deposit(alice, 100_000e6);
        uint128 l = hook.liquidityForAmount(1_000e6);
        uint256 ethBefore = bob.balance;
        vm.prank(bob);
        hook.deposit{value: 5 ether}(l, type(uint256).max, bob, vm.getBlockTimestamp());
        assertEq(bob.balance, ethBefore, "PUT deposit with no idle ETH refunds all ETH");
    }

    // =============================================================================================================
    // Withdrawals
    // =============================================================================================================

    function test_withdraw_roundTripReturnsDepositMinusRounding() public {
        _deposit(alice, 1_000e6); // first depositor, absorbs the dead shares
        (, uint256 paid0, uint256 paid1,) = _deposit(bob, 100_000e6);
        (uint256 out0, uint256 out1) = _withdrawAll(bob);
        assertEq(out0, paid0);
        assertLe(out1, paid1, "rounding favours the vault");
        assertApproxEqAbs(out1, paid1, 2);
        assertEq(hook.balanceOf(bob), 0);
    }

    function test_withdraw_midRange_returnsBothTokens_matchesPreview() public {
        _deposit(alice, 100_000e6);
        _deposit(bob, 100_000e6);
        _swapToTick(true, MID_RANGE);

        uint256 half = hook.balanceOf(alice) / 2;
        (uint256 p0, uint256 p1) = hook.previewWithdraw(half);
        uint256 ethBefore = alice.balance;
        uint256 usdcBefore = usdcToken.balanceOf(alice);
        vm.prank(alice);
        (uint256 out0, uint256 out1) = hook.withdraw(half, p0, p1, alice, vm.getBlockTimestamp());

        assertGt(out0, 0, "got ETH");
        assertGt(out1, 0, "got USDC");
        assertEq(out0, p0);
        assertEq(out1, p1);
        assertEq(alice.balance - ethBefore, out0);
        assertEq(usdcToken.balanceOf(alice) - usdcBefore, out1);
    }

    function test_withdraw_revertsOnSlippageAndDeadline() public {
        _deposit(alice, 100_000e6);
        uint256 shares = hook.balanceOf(alice);
        (, uint256 p1) = hook.previewWithdraw(shares);

        vm.prank(alice);
        vm.expectRevert(Strikewheel.Slippage.selector);
        hook.withdraw(shares, 0, p1 + 1, alice, vm.getBlockTimestamp());

        vm.prank(alice);
        vm.expectRevert(Strikewheel.Expired.selector);
        hook.withdraw(shares, 0, 0, alice, vm.getBlockTimestamp() - 1);
    }

    function test_withdraw_reentrancyBlocked() public {
        _deposit(alice, 100_000e6);
        _swapToTick(true, MID_RANGE); // so the withdrawal pays out ETH
        Reenterer r = new Reenterer(hook);
        uint256 shares = hook.balanceOf(alice);
        vm.prank(alice);
        vm.expectRevert(); // ETH transfer to `r` fails because its re-entry reverts with Reentrancy()
        hook.withdraw(shares, 0, 0, address(r), vm.getBlockTimestamp());
    }

    // =============================================================================================================
    // Fees and idle balances
    // =============================================================================================================

    /// Fees earned before a deposit belong to the existing holders: the late depositor pays for their share of them
    /// and gets back what they paid; the early depositor keeps all the fees.
    function test_feesBelongToExistingHolders_lateDepositorPaysProRataIdle() public {
        (,, uint256 aPaid1, uint128 lA) = _deposit(alice, 100_000e6);

        // Price dips into the PUT range and comes back: fees in ETH (sell leg) and USDC (buy leg).
        _swapToTick(true, MID_RANGE);
        _swapToTick(false, START_TICK);
        (uint256 f0, uint256 f1) = hook.pendingFees();
        assertGt(f0, 0);
        assertGt(f1, 0);

        _bobDepositsSameLiquidityAndExits(lA, f0);

        (uint256 a0, uint256 a1) = _withdrawAll(alice);
        assertApproxEqRel(a0, f0, 1e15, "alice keeps the ETH fees"); // minus dead-share fraction
        assertGt(a1, aPaid1, "alice earned USDC fees");
    }

    /// @dev Bob adds the same liquidity as Alice, so he pays ~100% of the current idle on top of principal,
    ///      and gets back exactly what he paid (minus rounding).
    function _bobDepositsSameLiquidityAndExits(uint128 lB, uint256 aliceFees0) internal {
        (uint256 s, uint256 q0, uint256 q1) = hook.previewDeposit(lB);
        vm.prank(bob);
        (uint256 sharesB, uint256 bPaid0, uint256 bPaid1) = hook.deposit{value: q0}(lB, q1, bob, vm.getBlockTimestamp());
        assertEq(sharesB, s);
        assertApproxEqAbs(bPaid0, aliceFees0, 1, "bob pays alice's ETH fees");
        assertEq(hook.idle0(), aliceFees0 + bPaid0, "fees collected into idle + bob's charge");

        (uint256 b0, uint256 b1) = _withdrawAll(bob);
        assertLe(b0, bPaid0, "bob gains nothing");
        assertLe(b1, bPaid1, "bob gains nothing");
        assertApproxEqAbs(b0, bPaid0, 2);
        assertApproxEqAbs(b1, bPaid1, 2);
    }

    /// Tokens sent straight to the hook are not counted as vault assets, so they cannot move the share price.
    function test_donationsDoNotChangeSharePrice() public {
        _deposit(alice, 1_000e6);
        usdcToken.mint(address(hook), 1_000_000e6); // "donation"
        assertEq(hook.idle1(), 0);
        (uint256 sharesB,, uint256 paidB, uint128 lB) = _deposit(bob, 10_000e6);
        assertEq(sharesB, lB, "1 share per liquidity unit, unaffected by the donation");
        (, uint256 outB) = _withdrawAll(bob);
        assertApproxEqAbs(outB, paidB, 2);
    }

    // =============================================================================================================
    // Fuzz
    // =============================================================================================================

    /// Nobody can withdraw more than they put in when no swaps happen (rounding always favours the vault).
    function testFuzz_depositWithdraw_noFreeValue(uint256 amountA, uint256 amountB) public {
        amountA = bound(amountA, 10e6, 100_000_000e6);
        amountB = bound(amountB, 1, 100_000_000e6);

        (,, uint256 aPaid1,) = _deposit(alice, amountA);
        uint128 lB = hook.liquidityForAmount(amountB);
        vm.assume(lB > 0);
        (,, uint256 bPaid1,) = _deposit(bob, amountB);

        (, uint256 b1) = _withdrawAll(bob);
        (, uint256 a1) = _withdrawAll(alice);
        assertLe(b1, bPaid1);
        assertLe(a1, aPaid1);
        assertApproxEqAbs(b1, bPaid1, 2);
        // the pool still holds the dead shares' liquidity, so it is never drained
        assertGt(hook.positionLiquidity(), 0);
    }

    /// Share accounting stays consistent while the position is partly converted and fees accrue.
    function testFuzz_withdrawAfterSwaps_neverExceedsPreview(uint256 depositAmt, int24 midTick, uint256 frac) public {
        depositAmt = bound(depositAmt, 10e6, 10_000_000e6);
        midTick = int24(bound(midTick, PUT_LOWER - 5_000, START_TICK - 1)); // a swap needs a limit below the price
        frac = bound(frac, 1, 1e18);

        _deposit(alice, depositAmt);
        _deposit(bob, depositAmt / 2 + 1e6);
        _swapToTick(true, midTick);

        uint256 shares = hook.balanceOf(alice) * frac / 1e18;
        vm.assume(shares > 0);
        (uint256 p0, uint256 p1) = hook.previewWithdraw(shares);
        vm.prank(alice);
        (uint256 out0, uint256 out1) = hook.withdraw(shares, 0, 0, alice, vm.getBlockTimestamp());
        assertEq(out0, p0);
        assertEq(out1, p1);
    }

    // =============================================================================================================
    // Helpers
    // =============================================================================================================

    function _freshHookAndKey(uint160 ns) internal returns (Strikewheel h, PoolKey memory k) {
        address target = address(HOOK_FLAGS ^ (ns << 144));
        bytes memory args = abi.encode(manager, usdc, TICK_SPACING, _feeParams(), _params(), address(this));
        deployCodeTo("Strikewheel.sol:Strikewheel", args, target);
        h = Strikewheel(payable(target));
        k = PoolKey(CurrencyLibrary.ADDRESS_ZERO, usdc, LPFeeLibrary.DYNAMIC_FEE_FLAG, TICK_SPACING, IHooks(h));
    }

    /// @dev Error the PoolManager raises when a hook callback reverts with `err`.
    function _wrapped(Strikewheel h, bytes4 callbackSelector, bytes4 err) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(
            CustomRevert.WrappedError.selector,
            address(h),
            callbackSelector,
            abi.encodeWithSelector(err),
            abi.encodeWithSelector(Hooks.HookCallFailed.selector)
        );
    }
}

/// @dev Tries to re-enter the vault when it receives ETH.
contract Reenterer {
    Strikewheel internal immutable vault;

    constructor(Strikewheel _vault) {
        vault = _vault;
    }

    receive() external payable {
        vault.withdraw(1, 0, 0, address(this), block.timestamp);
    }
}
