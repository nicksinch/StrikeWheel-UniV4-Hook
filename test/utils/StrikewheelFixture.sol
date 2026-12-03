// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {V4PoolManagerDeployer} from "hookmate/artifacts/V4PoolManager.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {Strikewheel} from "../../src/Strikewheel.sol";

/// @notice Shared setup: fresh PoolManager (deployed from hookmate's bytecode artifact, since v4-core pins
///         solc 0.8.26) + v4-core test routers, mock 6-decimal USDC, Strikewheel hook and an
///         ETH/USDC pool initialized at ~3000 USDC per ETH (tick -196260, i.e. negative ticks).
abstract contract StrikewheelFixture is Test {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    int24 internal constant TICK_SPACING = 60;
    int24 internal constant OFFSET = 600; // ~6% below/above
    int24 internal constant WIDTH = 1200; // ~12% wide
    int24 internal constant MAX_ROLL_STEP = 1200; // a roll may move the range towards the price by one width
    uint32 internal constant EPOCH = 7 days;
    uint24 internal constant BASE_FEE = 3000; // 0.30%
    uint24 internal constant MIN_FEE = 500; // 0.05%
    uint24 internal constant MAX_FEE = 30_000; // 3%
    uint24 internal constant FEE_PER_TICK = 10; // +0.001% per tick of volatility (100 ticks ≈ 1% move => +0.1%)
    uint24 internal constant MAX_TICK_DELTA = 500; // one block contributes at most ~5% of price move
    uint32 internal constant HALF_LIFE = 1 hours;
    int24 internal constant START_TICK = -196260; // ≈ 3000 USDC (6 dec) per ETH (18 dec)

    uint160 internal constant HOOK_FLAGS = uint160(
        Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
    );

    IPoolManager internal manager;
    PoolSwapTest internal swapRouter;
    PoolModifyLiquidityTest internal modifyLiquidityRouter;

    MockERC20 internal usdcToken;
    Currency internal usdc;
    Strikewheel internal hook;
    PoolKey internal poolKey;
    PoolId internal poolId;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal trader = makeAddr("trader");

    function setUp() public virtual {
        manager = IPoolManager(V4PoolManagerDeployer.deploy(address(this)));
        swapRouter = new PoolSwapTest(manager);
        modifyLiquidityRouter = new PoolModifyLiquidityTest(manager);

        usdcToken = new MockERC20("USD Coin", "USDC", 6);
        usdc = Currency.wrap(address(usdcToken));

        hook = _deployHook(address(this));
        poolKey = PoolKey(CurrencyLibrary.ADDRESS_ZERO, usdc, LPFeeLibrary.DYNAMIC_FEE_FLAG, TICK_SPACING, IHooks(hook));
        poolId = poolKey.toId();
        manager.initialize(poolKey, TickMath.getSqrtPriceAtTick(START_TICK));

        _fund(alice);
        _fund(bob);
        _fund(trader);
        vm.prank(trader);
        usdcToken.approve(address(swapRouter), type(uint256).max);
    }

    function _deployHook(address owner) internal returns (Strikewheel h) {
        address target = address(HOOK_FLAGS ^ (0x4444 << 144)); // namespaced so it can't collide with other code
        bytes memory args = abi.encode(manager, usdc, TICK_SPACING, _feeParams(), _params(), owner);
        deployCodeTo("Strikewheel.sol:Strikewheel", args, target);
        h = Strikewheel(payable(target));
    }

    function _feeParams() internal pure returns (Strikewheel.FeeParams memory) {
        return Strikewheel.FeeParams(BASE_FEE, MIN_FEE, MAX_FEE, FEE_PER_TICK, MAX_TICK_DELTA, HALF_LIFE);
    }

    function _params() internal pure returns (Strikewheel.Params memory) {
        return Strikewheel.Params(OFFSET, WIDTH, MAX_ROLL_STEP, EPOCH);
    }

    function _fund(address user) internal {
        vm.deal(user, 1_000_000 ether);
        usdcToken.mint(user, 1e9 * 1e6); // 1B USDC
        vm.prank(user);
        usdcToken.approve(address(hook), type(uint256).max);
    }

    // --- vault helpers -------------------------------------------------------------------------------------------

    /// @dev Deposits exactly what previewDeposit quotes for the liquidity bought by `amount` of the held asset.
    function _deposit(address user, uint256 amount)
        internal
        returns (uint256 shares, uint256 paid0, uint256 paid1, uint128 liquidity)
    {
        liquidity = hook.liquidityForAmount(amount);
        (, uint256 q0, uint256 q1) = hook.previewDeposit(liquidity);
        vm.prank(user);
        (shares, paid0, paid1) = hook.deposit{value: q0}(liquidity, q1, user, vm.getBlockTimestamp());
    }

    function _withdrawAll(address user) internal returns (uint256 out0, uint256 out1) {
        uint256 shares = hook.balanceOf(user);
        vm.prank(user);
        (out0, out1) = hook.withdraw(shares, 0, 0, user, vm.getBlockTimestamp());
    }

    // --- swap helpers --------------------------------------------------------------------------------------------

    /// @dev Exact-input swap by `trader`. zeroForOne = sell ETH (price down).
    function _swap(bool zeroForOne, uint256 amountIn, uint160 sqrtPriceLimit) internal returns (BalanceDelta delta) {
        SwapParams memory p =
            SwapParams({zeroForOne: zeroForOne, amountSpecified: -int256(amountIn), sqrtPriceLimitX96: sqrtPriceLimit});
        vm.prank(trader);
        delta = swapRouter.swap{value: zeroForOne ? amountIn : 0}(
            poolKey, p, PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}), ""
        );
    }

    function _swapToTick(bool zeroForOne, int24 tick) internal returns (BalanceDelta) {
        return _swap(zeroForOne, 100_000 ether, TickMath.getSqrtPriceAtTick(tick));
    }

    function _tick() internal view returns (int24 tick) {
        (, tick,,) = manager.getSlot0(poolId);
    }
}
