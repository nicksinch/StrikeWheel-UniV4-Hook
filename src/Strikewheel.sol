// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/src/base/BaseHook.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {FixedPoint128} from "@uniswap/v4-core/src/libraries/FixedPoint128.sol";
import {Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";

import {RangeMath} from "./libraries/RangeMath.sol";

/// @title Strikewheel
/// @notice A Uniswap v4 hook that runs the options "wheel" for a pooled vault of depositors on a native-ETH / USDC
///         pool. The hook is the pool's only liquidity provider and holds exactly one single-sided range:
///         - PUT mode: all USDC, in a range just below the price (≈ a cash-secured put).
///         - CALL mode: all ETH, in a range just above the price (≈ a covered call).
///         Swap fees are the option premium.
/// @dev Vault shares are ERC20 tokens denominated in units of pool liquidity. Deposits are only accepted while the
///      position is single-sided and "uncrossed" (PUT: price above the range; CALL: price below the range), so the
///      share price does not depend on the spot price. A new depositor also pays their pro-rata share of the idle
///      balances (collected fees, dust), Uniswap-v2 style, so existing holders are never diluted.
contract Strikewheel is BaseHook, ERC20, Ownable, IUnlockCallback {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;
    using SafeERC20 for IERC20;

    // ---------------------------------------------------------------------------------------------------------------
    // Types
    // ---------------------------------------------------------------------------------------------------------------

    /// @notice Which "option" the vault is currently selling.
    enum Mode {
        PUT, // holds USDC (currency1) below the price
        CALL // holds ETH (currency0) above the price
    }

    /// @notice Range placement parameters. All tick values are multiples of the pool's tick spacing.
    struct Params {
        int24 offsetTicks; // distance from the reference tick to the near edge of the range (> 0)
        int24 widthTicks; // width of the range (> 0)
        int24 maxRollStepTicks; // max distance a roll may move the range towards the price (> 0)
        uint32 epochLength; // seconds until a position may be rolled
    }

    /// @notice Dynamic fee parameters. fee = clamp(baseFee + feePerTick * volatility, minFee, maxFee).
    struct FeeParams {
        uint24 baseFee; // pips (1e6 = 100%) charged when the market is calm
        uint24 minFee; // lower clamp, pips
        uint24 maxFee; // upper clamp, pips (<= MAX_FEE_CAP)
        uint24 feePerTick; // pips added per tick of volatility
        uint24 maxTickDelta; // cap on one block's sample, in ticks (limits how much one block can pump the fee)
        uint32 halfLife; // seconds for the volatility estimate to halve when nothing moves
    }

    /// @notice Owner-defined limits for the curator. Every field of a curated `Params` must lie in [min, max].
    struct ParamBounds {
        Params min;
        Params max;
    }

    enum Action {
        DEPOSIT,
        WITHDRAW,
        ROLL
    }

    struct DepositData {
        address payer;
        address to;
        uint128 liquidity;
        uint256 maxAmount0; // == msg.value
        uint256 maxAmount1;
    }

    struct WithdrawData {
        address owner;
        uint256 shares;
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Constants / immutables
    // ---------------------------------------------------------------------------------------------------------------

    /// @notice Shares permanently locked on the first deposit (share-inflation guard, like Uniswap v2).
    uint256 public constant DEAD_SHARES = 1_000;
    /// @notice Minimum liquidity of the first deposit; makes DEAD_SHARES a negligible fraction of it.
    uint128 public constant MIN_INITIAL_LIQUIDITY = 1e9;
    /// @notice Recipient of DEAD_SHARES.
    address public constant DEAD_ADDRESS = 0x000000000000000000000000000000000000dEaD;
    /// @notice Salt of the hook's single position in the PoolManager.
    bytes32 public constant POSITION_SALT = bytes32(0);

    /// @notice currency1 of the pool (USDC). currency0 is always native ETH.
    Currency public immutable usdc;
    /// @notice Tick spacing the pool must be created with.
    int24 public immutable tickSpacing;

    /// @notice Highest fee the owner can ever configure (10%).
    uint24 public constant MAX_FEE_CAP = 100_000;
    /// @notice Fixed-point precision of `volatility` (volatility / VOL_PRECISION = ticks).
    uint256 public constant VOL_PRECISION = 1e6;

    // ---------------------------------------------------------------------------------------------------------------
    // State
    // ---------------------------------------------------------------------------------------------------------------

    PoolKey internal _poolKey;
    /// @notice True once the (single) pool this hook serves has been initialized.
    bool public poolInitialized;

    /// @notice Range placement parameters.
    Params public params;

    /// @notice Current mode of the wheel.
    Mode public mode;
    /// @notice Lower tick of the vault's current range.
    int24 public tickLower;
    /// @notice Upper tick of the vault's current range.
    int24 public tickUpper;
    /// @notice Timestamp after which the current position may be rolled.
    uint64 public epochExpiry;

    /// @notice ETH owned by shareholders but not deployed in the position (held as PoolManager ERC-6909 claims).
    uint256 public idle0;
    /// @notice USDC owned by shareholders but not deployed in the position (held as PoolManager ERC-6909 claims).
    uint256 public idle1;

    /// @notice Pool tick at the start of block `refBlock` (i.e. where the previous block left the price).
    /// @dev Rolls use it instead of the live tick in the unsafe direction, so a same-block price push can't steer
    ///      them. Updated at most once per block, before the block's first swap or roll.
    int24 public refTick;
    /// @notice Block in which `refTick` was recorded.
    uint64 public refBlock;

    /// @notice Dynamic fee parameters.
    FeeParams public feeParams;
    /// @notice Volatility estimate in ticks * VOL_PRECISION: an exponentially decaying sum of per-block |tick moves|.
    uint256 public volatility;
    /// @notice Timestamp `volatility` was last updated (decayed to).
    uint64 public volUpdatedAt;

    /// @notice May queue new range parameters within `paramBounds`. Has no access to funds.
    address public curator;
    /// @notice Limits the curator must stay within (set by the owner). Defaults to exactly the initial params.
    ParamBounds internal _paramBounds;
    /// @notice Parameters queued by the curator, applied at the next flip or roll.
    Params public pendingParams;
    /// @notice Whether `pendingParams` is waiting to be applied.
    bool public hasPendingParams;

    bool private transient _entered;

    // ---------------------------------------------------------------------------------------------------------------
    // Events / errors
    // ---------------------------------------------------------------------------------------------------------------

    event RangePlaced(Mode indexed mode, int24 tickLower, int24 tickUpper, uint128 liquidity, uint64 epochExpiry);
    event Deposit(
        address indexed payer, address indexed to, uint128 liquidity, uint256 shares, uint256 amount0, uint256 amount1
    );
    event Withdraw(address indexed owner, address indexed to, uint256 shares, uint256 amount0, uint256 amount1);
    /// @notice The range was fully crossed and the vault switched to the other option.
    event Flipped(Mode indexed newMode, int24 tick);
    /// @notice The epoch expired without the range being crossed and the vault re-placed the same option.
    event Rolled(Mode indexed mode, int24 tick, int24 refTick);
    event FeeParamsUpdated(FeeParams feeParams);
    event CuratorUpdated(address indexed curator);
    event ParamBoundsUpdated(ParamBounds bounds);
    /// @notice The curator queued new parameters; they apply at the next flip or roll.
    event ParamsQueued(Params params);
    /// @notice Queued parameters became active.
    event ParamsApplied(Params params);
    /// @notice Queued parameters were dropped because they no longer fit the bounds when they were due.
    event ParamsDiscarded(Params params);
    /// @notice A new per-block volatility sample was folded into the estimate.
    event VolatilityUpdated(uint256 sampleTicks, uint256 volatility, uint24 fee);

    error InvalidParams();
    error InvalidPoolKey();
    error PoolAlreadyInitialized();
    error PoolNotInitialized();
    error NotInitializer();
    error InvalidRange();
    error OnlyHookLiquidity();
    error PositionNotSingleSided();
    error DepositTooSmall();
    error ZeroShares();
    error ZeroLiquidity();
    error EmptyPosition();
    error Slippage();
    error Expired();
    error Reentrancy();
    error NativeTransferNotAllowed();
    error NothingToRoll();
    error NotCurator();
    error OutOfBounds();

    // ---------------------------------------------------------------------------------------------------------------
    // Construction
    // ---------------------------------------------------------------------------------------------------------------

    /// @param _poolManager The Uniswap v4 PoolManager.
    /// @param _usdc currency1 of the pool (must be an ERC20; currency0 is native ETH).
    /// @param _tickSpacing Tick spacing of the pool.
    /// @param _feeParams Dynamic fee parameters.
    /// @param _params Initial range placement parameters.
    /// @param _owner Owner; the only address allowed to initialize the pool.
    constructor(
        IPoolManager _poolManager,
        Currency _usdc,
        int24 _tickSpacing,
        FeeParams memory _feeParams,
        Params memory _params,
        address _owner
    ) BaseHook(_poolManager) ERC20("Strikewheel ETH/USDC Vault", "swETH-USDC") Ownable(_owner) {
        if (_usdc.isAddressZero()) revert InvalidParams();
        if (_tickSpacing < TickMath.MIN_TICK_SPACING || _tickSpacing > TickMath.MAX_TICK_SPACING) {
            revert InvalidParams();
        }
        _validateParams(_params, _tickSpacing);
        _validateFeeParams(_feeParams);
        usdc = _usdc;
        tickSpacing = _tickSpacing;
        params = _params;
        feeParams = _feeParams;
        _paramBounds = ParamBounds(_params, _params);
    }

    /// @inheritdoc BaseHook
    function getHookPermissions() public pure override returns (Hooks.Permissions memory) {
        return Hooks.Permissions({
            beforeInitialize: false,
            afterInitialize: true, // validate the pool key, place the first PUT range
            beforeAddLiquidity: true, // block every LP except the hook itself
            afterAddLiquidity: false,
            beforeRemoveLiquidity: false,
            afterRemoveLiquidity: false,
            beforeSwap: true, // set the LP fee
            afterSwap: true, // flip / roll / volatility (later phases)
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: false,
            afterSwapReturnDelta: false,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }

    modifier nonReentrant() {
        if (_entered) revert Reentrancy();
        _entered = true;
        _;
        _entered = false;
    }

    /// @dev Only the PoolManager sends ETH to the hook (via `take`). Deposits pay ETH through `deposit`.
    receive() external payable {
        if (msg.sender != address(poolManager)) revert NativeTransferNotAllowed();
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Hook callbacks
    // ---------------------------------------------------------------------------------------------------------------

    /// @dev Accepts exactly one pool: native ETH / `usdc`, dynamic fee, `tickSpacing`, created by the owner.
    ///      The owner check stops anyone from front-running pool creation at a manipulated starting price.
    function _afterInitialize(address sender, PoolKey calldata key, uint160, int24 tick)
        internal
        override
        returns (bytes4)
    {
        if (poolInitialized) revert PoolAlreadyInitialized();
        if (sender != owner()) revert NotInitializer();
        if (
            !key.currency0.isAddressZero() || !(key.currency1 == usdc) || key.fee != LPFeeLibrary.DYNAMIC_FEE_FLAG
                || key.tickSpacing != tickSpacing
        ) revert InvalidPoolKey();

        _poolKey = key;
        poolInitialized = true;

        (int24 lower, int24 upper, bool ok) =
            RangeMath.putRange(tick, params.offsetTicks, params.widthTicks, tickSpacing);
        if (!ok) revert InvalidRange();
        _setRange(Mode.PUT, lower, upper, 0);
        refTick = tick;
        refBlock = uint64(block.number);
        volUpdatedAt = uint64(block.timestamp);

        return this.afterInitialize.selector;
    }

    /// @dev Only the hook may provide liquidity. The hook's own `modifyLiquidity` calls never reach this callback
    ///      (v4-core `Hooks.noSelfCall`), so this can revert unconditionally.
    function _beforeAddLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        pure
        override
        returns (bytes4)
    {
        revert OnlyHookLiquidity();
    }

    /// @dev On the block's first swap, records the reference tick and folds the previous block's price move into
    ///      the volatility estimate (before this swap moves the price). Returns the volatility fee with the override
    ///      flag so it applies to this swap only.
    function _beforeSwap(address, PoolKey calldata, SwapParams calldata, bytes calldata)
        internal
        override
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        _observe();
        return (
            this.beforeSwap.selector,
            BeforeSwapDeltaLibrary.ZERO_DELTA,
            _feeFor(volatility, feeParams) | LPFeeLibrary.OVERRIDE_FEE_FLAG
        );
    }

    /// @dev Flips the position if this swap fully crossed it, or rolls it if the epoch expired. The PoolManager is
    ///      already unlocked, so the hook modifies its position directly and clears its own deltas with `take` only.
    ///      Bounded work: at most one remove and one add.
    function _afterSwap(address, PoolKey calldata, SwapParams calldata, BalanceDelta, bytes calldata)
        internal
        override
        returns (bytes4, int128)
    {
        _rebalance(_currentTick());
        return (this.afterSwap.selector, 0);
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Vault: deposit / withdraw
    // ---------------------------------------------------------------------------------------------------------------

    /// @notice Deposit into the vault by adding `liquidity` units to the vault's position.
    /// @dev Only allowed while the position is single-sided and uncrossed. The caller pays:
    ///      - the position principal for `liquidity` (USDC in PUT mode, ETH in CALL mode), plus
    ///      - `liquidity / totalLiquidity` of the vault's idle ETH and USDC (rounded up).
    ///      ETH is paid with `msg.value` (the excess is refunded); USDC is pulled with `transferFrom`.
    ///      Use {previewDeposit} to get the exact amounts and {liquidityForAmount} to size `liquidity`.
    /// @param liquidity Liquidity units to add.
    /// @param maxAmount1 Maximum USDC to pay. The maximum ETH is `msg.value`.
    /// @param to Recipient of the shares.
    /// @param deadline Timestamp after which the deposit reverts.
    function deposit(uint128 liquidity, uint256 maxAmount1, address to, uint256 deadline)
        external
        payable
        nonReentrant
        returns (uint256 shares, uint256 amount0, uint256 amount1)
    {
        if (block.timestamp > deadline) revert Expired();
        if (liquidity == 0) revert ZeroLiquidity();
        bytes memory result = poolManager.unlock(
            abi.encode(Action.DEPOSIT, abi.encode(DepositData(msg.sender, to, liquidity, msg.value, maxAmount1)))
        );
        (shares, amount0, amount1) = abi.decode(result, (uint256, uint256, uint256));
        if (msg.value > amount0) CurrencyLibrary.ADDRESS_ZERO.transfer(msg.sender, msg.value - amount0);
    }

    /// @notice Burn `shares` and receive the proportional part of the position plus the idle balances.
    /// @dev Allowed at any time, including while the price is inside the range (you then receive both tokens).
    /// @param shares Shares to burn.
    /// @param minAmount0 Minimum ETH to receive.
    /// @param minAmount1 Minimum USDC to receive.
    /// @param to Recipient of the tokens.
    /// @param deadline Timestamp after which the withdrawal reverts.
    function withdraw(uint256 shares, uint256 minAmount0, uint256 minAmount1, address to, uint256 deadline)
        external
        nonReentrant
        returns (uint256 amount0, uint256 amount1)
    {
        if (block.timestamp > deadline) revert Expired();
        if (shares == 0) revert ZeroShares();
        bytes memory result =
            poolManager.unlock(abi.encode(Action.WITHDRAW, abi.encode(WithdrawData(msg.sender, shares))));
        (amount0, amount1) = abi.decode(result, (uint256, uint256));
        if (amount0 < minAmount0 || amount1 < minAmount1) revert Slippage();

        // Pay out after the PoolManager is locked again, so the recipient cannot act inside our unlock.
        if (amount0 > 0) CurrencyLibrary.ADDRESS_ZERO.transfer(to, amount0);
        if (amount1 > 0) usdc.transfer(to, amount1);
        emit Withdraw(msg.sender, to, shares, amount0, amount1);
    }

    /// @notice Flip or roll the position without waiting for a swap. Permissionless.
    /// @dev Does exactly what `afterSwap` would do: flips if the range has been crossed, rolls if the epoch has
    ///      expired and the price is outside the range on the uncrossed side. Reverts if there is nothing to do.
    function roll() external nonReentrant {
        if (!poolInitialized) revert PoolNotInitialized();
        poolManager.unlock(abi.encode(Action.ROLL, bytes("")));
    }

    /// @inheritdoc IUnlockCallback
    /// @dev Only reachable through `poolManager.unlock` called by this contract.
    function unlockCallback(bytes calldata data) external onlyPoolManager returns (bytes memory) {
        (Action action, bytes memory inner) = abi.decode(data, (Action, bytes));
        if (action == Action.DEPOSIT) return _handleDeposit(abi.decode(inner, (DepositData)));
        if (action == Action.WITHDRAW) return _handleWithdraw(abi.decode(inner, (WithdrawData)));
        _observe();
        if (!_rebalance(_currentTick())) revert NothingToRoll();
        return "";
    }

    function _handleDeposit(DepositData memory d) internal returns (bytes memory) {
        if (!poolInitialized) revert PoolNotInitialized();
        if (!_isUncrossed(_currentTick())) revert PositionNotSingleSided();

        uint128 totalLiquidity = positionLiquidity();
        uint256 supply = totalSupply();

        // Adding liquidity also collects the position's accrued fees; they belong to the existing holders,
        // so they are booked as idle *before* the depositor's pro-rata charge is computed.
        (BalanceDelta callerDelta, BalanceDelta fees) = _modifyPosition(int256(uint256(d.liquidity)));
        _bookFees(fees);

        uint256 shares;
        uint256 charge0;
        uint256 charge1;
        if (supply == 0) {
            if (d.liquidity < MIN_INITIAL_LIQUIDITY) revert DepositTooSmall();
            shares = d.liquidity - DEAD_SHARES;
            _mint(DEAD_ADDRESS, DEAD_SHARES);
        } else {
            if (totalLiquidity == 0) revert EmptyPosition();
            shares = FullMath.mulDiv(d.liquidity, supply, totalLiquidity);
            charge0 = FullMath.mulDivRoundingUp(idle0, d.liquidity, totalLiquidity);
            charge1 = FullMath.mulDivRoundingUp(idle1, d.liquidity, totalLiquidity);
        }
        if (shares == 0) revert ZeroShares();

        // principal owed = fees - callerDelta (callerDelta = -principal + fees)
        uint256 amount0 = uint256(int256(fees.amount0()) - callerDelta.amount0()) + charge0;
        uint256 amount1 = uint256(int256(fees.amount1()) - callerDelta.amount1()) + charge1;
        if (amount0 > d.maxAmount0 || amount1 > d.maxAmount1) revert Slippage();

        idle0 += charge0;
        idle1 += charge1;
        _mint(d.to, shares);

        // ETH is already here (msg.value). Pull USDC, pay everything into the PoolManager; what is left over after
        // the principal (collected fees + the depositor's idle charge) is kept as ERC-6909 claims.
        if (amount1 > 0) IERC20(Currency.unwrap(usdc)).safeTransferFrom(d.payer, address(this), amount1);
        _pay(_poolKey.currency0, amount0);
        _pay(_poolKey.currency1, amount1);
        _resolve(_poolKey.currency0, int256(callerDelta.amount0()) + int256(amount0), 0);
        _resolve(_poolKey.currency1, int256(callerDelta.amount1()) + int256(amount1), 0);

        emit Deposit(d.payer, d.to, d.liquidity, shares, amount0, amount1);
        return abi.encode(shares, amount0, amount1);
    }

    function _handleWithdraw(WithdrawData memory w) internal returns (bytes memory) {
        uint256 supply = totalSupply();
        uint128 totalLiquidity = positionLiquidity();
        uint256 liquidityOut = FullMath.mulDiv(w.shares, totalLiquidity, supply);
        _burn(w.owner, w.shares);

        BalanceDelta callerDelta;
        BalanceDelta fees;
        if (totalLiquidity > 0) {
            // A zero-liquidity call is a "poke" that still collects fees for everyone.
            (callerDelta, fees) = _modifyPosition(-int256(liquidityOut));
            _bookFees(fees);
        }

        uint256 idleOut0 = FullMath.mulDiv(idle0, w.shares, supply);
        uint256 idleOut1 = FullMath.mulDiv(idle1, w.shares, supply);
        idle0 -= idleOut0;
        idle1 -= idleOut1;

        // Principal = callerDelta - fees. Take principal + idle share as real tokens (paid out after the unlock);
        // the fees stay as claims, and any idle share not covered by them is burned from the hook's claims.
        uint256 amount0 = uint256(int256(callerDelta.amount0() - fees.amount0())) + idleOut0;
        uint256 amount1 = uint256(int256(callerDelta.amount1() - fees.amount1())) + idleOut1;
        _resolve(_poolKey.currency0, callerDelta.amount0(), amount0);
        _resolve(_poolKey.currency1, callerDelta.amount1(), amount1);
        return abi.encode(amount0, amount1);
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Wheel logic: flip / roll
    // ---------------------------------------------------------------------------------------------------------------

    /// @dev Must never revert when called from `afterSwap`, or nobody could trade through the range. Unplaceable
    ///      ranges (near the tick bounds) are skipped rather than reverting.
    /// @return acted True if the position was flipped or rolled.
    function _rebalance(int24 tick) internal returns (bool acted) {
        Mode m = mode;
        bool crossed = m == Mode.PUT ? tick < tickLower : tick >= tickUpper;
        if (crossed) return _flip(m, tick);
        if (block.timestamp >= epochExpiry && _isUncrossed(tick)) return _roll(m, tick);
        return false;
    }

    /// @dev The range was fully crossed, so the position now holds only the other asset. The new range is anchored
    ///      to the edge that was crossed (the "strike"), not to the spot price: a swap that overshoots far beyond the
    ///      range (free, since the hook is the only LP) cannot make the vault sell back below where it just bought.
    ///      PUT -> CALL: tickLower = ceil(max(tick, put.tickLower) + offset)  (tick < put.tickLower here)
    ///      CALL -> PUT: tickUpper = floor(min(tick, call.tickUpper) - offset) (tick >= call.tickUpper here)
    function _flip(Mode m, int24 tick) internal returns (bool) {
        Params memory p = _applyPendingParams();
        int24 lower;
        int24 upper;
        bool ok;
        Mode newMode;
        if (m == Mode.PUT) {
            newMode = Mode.CALL;
            (lower, upper, ok) = RangeMath.callRange(_max(tick, tickLower), p.offsetTicks, p.widthTicks, tickSpacing);
        } else {
            newMode = Mode.PUT;
            (lower, upper, ok) = RangeMath.putRange(_min(tick, tickUpper), p.offsetTicks, p.widthTicks, tickSpacing);
        }
        if (!ok) return false;

        uint128 newLiquidity = _moveLiquidity(lower, upper, newMode);
        _setRange(newMode, lower, upper, newLiquidity);
        emit Flipped(newMode, tick);
        return true;
    }

    /// @dev The epoch expired and the range was not crossed: re-place the same option at the configured offset.
    ///      The target is computed from the live tick or the block's reference tick, whichever is safer for the
    ///      vault (PUT: the lower one, so the vault never buys ETH higher than the start-of-block price; CALL: the
    ///      higher one). Moves towards the price (PUT up, CALL down) are capped at `maxRollStepTicks` per roll.
    function _roll(Mode m, int24 tick) internal returns (bool) {
        Params memory p = _applyPendingParams();
        int24 ref = refTick;
        int24 lower;
        int24 upper;
        bool ok;
        if (m == Mode.PUT) {
            (lower, upper, ok) = RangeMath.putRange(_min(tick, ref), p.offsetTicks, p.widthTicks, tickSpacing);
            if (ok && upper > tickUpper + p.maxRollStepTicks) {
                upper = tickUpper + p.maxRollStepTicks;
                lower = upper - p.widthTicks;
            }
        } else {
            (lower, upper, ok) = RangeMath.callRange(_max(tick, ref), p.offsetTicks, p.widthTicks, tickSpacing);
            if (ok && lower < tickLower - p.maxRollStepTicks) {
                lower = tickLower - p.maxRollStepTicks;
                upper = lower + p.widthTicks;
            }
        }
        if (!ok) return false;

        uint128 newLiquidity =
            (lower == tickLower && upper == tickUpper) ? positionLiquidity() : _moveLiquidity(lower, upper, m);
        _setRange(m, lower, upper, newLiquidity);
        emit Rolled(m, tick, ref);
        return true;
    }

    /// @dev Removes all liquidity from the current range and re-adds the freed principal + fees of the asset that
    ///      `newMode` holds into [lower, upper]. Fees in the other asset (and rounding dust) become idle.
    ///      Only the tokens freed by the removal are reused, so the hook is never in debt to the PoolManager and
    ///      clears its deltas with `take` alone (no `sync`/`settle` in the middle of someone else's swap).
    function _moveLiquidity(int24 lower, int24 upper, Mode newMode) internal returns (uint128 newLiquidity) {
        uint128 oldLiquidity = positionLiquidity();
        if (oldLiquidity == 0) return 0;

        (BalanceDelta removed,) = _modify(tickLower, tickUpper, -int256(uint256(oldLiquidity)));
        bool holdsEth = newMode == Mode.CALL;
        uint256 available = uint256(int256(holdsEth ? removed.amount0() : removed.amount1()));

        newLiquidity = _liquidityForAmount(lower, upper, available, holdsEth);
        BalanceDelta net = removed;
        if (newLiquidity > 0) {
            (BalanceDelta added,) = _modify(lower, upper, int256(uint256(newLiquidity)));
            net = net + added;
        }
        // Both components are >= 0: the removal credits, the add costs at most `available`. The leftover is kept
        // as ERC-6909 claims (`mint`), which moves no tokens: inside a swap the PoolManager may not hold the
        // swapper's input yet, so a `take` here could fail.
        idle0 += uint128(net.amount0());
        idle1 += uint128(net.amount1());
        _resolve(_poolKey.currency0, net.amount0(), 0);
        _resolve(_poolKey.currency1, net.amount1(), 0);
    }

    /// @dev Largest liquidity whose cost (as the PoolManager rounds it, up) fits in `amount` of the held asset.
    function _liquidityForAmount(int24 lower, int24 upper, uint256 amount, bool holdsEth)
        internal
        pure
        returns (uint128 liquidity)
    {
        uint160 sqrtLower = TickMath.getSqrtPriceAtTick(lower);
        uint160 sqrtUpper = TickMath.getSqrtPriceAtTick(upper);
        liquidity = holdsEth
            ? LiquidityAmounts.getLiquidityForAmount0(sqrtLower, sqrtUpper, amount)
            : LiquidityAmounts.getLiquidityForAmount1(sqrtLower, sqrtUpper, amount);
        // Defensive: the rounding above already guarantees cost <= amount; never let a flip revert on 1 wei.
        if (liquidity > 0 && _cost(sqrtLower, sqrtUpper, liquidity, holdsEth) > amount) liquidity--;
    }

    function _cost(uint160 sqrtLower, uint160 sqrtUpper, uint128 liquidity, bool holdsEth)
        internal
        pure
        returns (uint256)
    {
        return holdsEth
            ? SqrtPriceMath.getAmount0Delta(sqrtLower, sqrtUpper, liquidity, true)
            : SqrtPriceMath.getAmount1Delta(sqrtLower, sqrtUpper, liquidity, true);
    }

    /// @dev Once per block, before the block's first swap or roll moves the price:
    ///      - sample = min(|tick now - tick at the start of the last observed block|, maxTickDelta)
    ///        i.e. how far the price moved since the previous observation;
    ///      - volatility = volatility * 2^(-elapsed / halfLife) + sample;
    ///      - the current tick becomes the new reference tick.
    ///      A block's own swaps can't change the fee they pay, and a move out and back within one block is invisible.
    function _observe() internal {
        if (block.number == refBlock) return;
        int24 tick = _currentTick();
        FeeParams memory fp = feeParams;
        uint256 sample = _sample(tick, refTick, fp.maxTickDelta);
        uint256 vol = _decay(volatility, block.timestamp - volUpdatedAt, fp.halfLife) + sample * VOL_PRECISION;
        volatility = vol;
        volUpdatedAt = uint64(block.timestamp);
        refTick = tick;
        refBlock = uint64(block.number);
        emit VolatilityUpdated(sample, vol, _feeFor(vol, fp));
    }

    function _sample(int24 tick, int24 ref, uint24 cap) internal pure returns (uint256) {
        int256 diff = int256(tick) - int256(ref);
        uint256 move = uint256(diff < 0 ? -diff : diff);
        return move > cap ? cap : move;
    }

    /// @dev v * 2^(-dt / halfLife). Whole half-lives are exact (bit shifts); the fractional part is interpolated
    ///      linearly between them (2^-x ≈ 1 - x/2 for x in [0, 1), exact at both ends, max error ~4%).
    function _decay(uint256 v, uint256 dt, uint32 halfLife) internal pure returns (uint256) {
        uint256 halvings = dt / halfLife;
        if (halvings >= 128) return 0;
        v >>= halvings;
        return v - (v * (dt % halfLife)) / (2 * uint256(halfLife));
    }

    function _feeFor(uint256 vol, FeeParams memory fp) internal pure returns (uint24) {
        uint256 fee = uint256(fp.baseFee) + (vol * fp.feePerTick) / VOL_PRECISION;
        if (fee < fp.minFee) return fp.minFee;
        if (fee > fp.maxFee) return fp.maxFee;
        return uint24(fee);
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Curator: bounded range parameters
    // ---------------------------------------------------------------------------------------------------------------

    /// @notice Set (or clear, with address(0)) the curator.
    function setCurator(address newCurator) external onlyOwner {
        curator = newCurator;
        emit CuratorUpdated(newCurator);
    }

    /// @notice Set the limits the curator must stay within. Does not change the active parameters.
    function setParamBounds(ParamBounds calldata b) external onlyOwner {
        _validateParams(b.min, tickSpacing);
        _validateParams(b.max, tickSpacing);
        if (
            b.min.offsetTicks > b.max.offsetTicks || b.min.widthTicks > b.max.widthTicks
                || b.min.maxRollStepTicks > b.max.maxRollStepTicks || b.min.epochLength > b.max.epochLength
        ) revert InvalidParams();
        _paramBounds = b;
        emit ParamBoundsUpdated(b);
    }

    /// @notice Queue new range parameters. They take effect at the next flip or roll (never mid-epoch), so the
    ///         current position is never moved by a parameter change.
    function setPendingParams(Params calldata p) external {
        if (msg.sender != curator) revert NotCurator();
        _validateParams(p, tickSpacing);
        if (!_withinBounds(p)) revert OutOfBounds();
        pendingParams = p;
        hasPendingParams = true;
        emit ParamsQueued(p);
    }

    /// @notice The curator's limits.
    function paramBounds() external view returns (ParamBounds memory) {
        return _paramBounds;
    }

    /// @dev Called at the start of every flip/roll. Re-checks the bounds, which the owner may have tightened since.
    function _applyPendingParams() internal returns (Params memory p) {
        if (hasPendingParams) {
            hasPendingParams = false;
            Params memory next = pendingParams;
            if (_withinBounds(next)) {
                params = next;
                emit ParamsApplied(next);
            } else {
                emit ParamsDiscarded(next);
            }
        }
        return params;
    }

    function _withinBounds(Params memory p) internal view returns (bool) {
        ParamBounds memory b = _paramBounds;
        return p.offsetTicks >= b.min.offsetTicks && p.offsetTicks <= b.max.offsetTicks
            && p.widthTicks >= b.min.widthTicks && p.widthTicks <= b.max.widthTicks
            && p.maxRollStepTicks >= b.min.maxRollStepTicks && p.maxRollStepTicks <= b.max.maxRollStepTicks
            && p.epochLength >= b.min.epochLength && p.epochLength <= b.max.epochLength;
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Owner: fee configuration
    // ---------------------------------------------------------------------------------------------------------------

    /// @notice Update the dynamic fee parameters. The owner cannot move funds; fees are capped at MAX_FEE_CAP.
    /// @dev The current estimate is decayed with the old half-life up to now first, so the change is not retroactive.
    function setFeeParams(FeeParams calldata fp) external onlyOwner {
        _validateFeeParams(fp);
        volatility = _decay(volatility, block.timestamp - volUpdatedAt, feeParams.halfLife);
        volUpdatedAt = uint64(block.timestamp);
        feeParams = fp;
        emit FeeParamsUpdated(fp);
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------------------------------------------------

    /// @notice LP fee (pips) the next swap would pay if it happened now.
    /// @dev Simulates the once-per-block observation the swap would trigger.
    function currentFee() external view returns (uint24) {
        FeeParams memory fp = feeParams;
        if (!poolInitialized || block.number == refBlock) return _feeFor(volatility, fp);
        uint256 vol = _decay(volatility, block.timestamp - volUpdatedAt, fp.halfLife)
            + _sample(_currentTick(), refTick, fp.maxTickDelta) * VOL_PRECISION;
        return _feeFor(vol, fp);
    }

    /// @notice Volatility estimate in ticks (decayed to now, excluding the current block's pending sample).
    function currentVolatilityTicks() external view returns (uint256) {
        return _decay(volatility, block.timestamp - volUpdatedAt, feeParams.halfLife) / VOL_PRECISION;
    }

    /// @notice Whether `roll()` would flip or roll the position right now.
    function canRoll() external view returns (bool) {
        if (!poolInitialized) return false;
        int24 tick = _currentTick();
        if (mode == Mode.PUT ? tick < tickLower : tick >= tickUpper) return true;
        return block.timestamp >= epochExpiry && _isUncrossed(tick);
    }

    /// @notice The pool this hook serves.
    function poolKey() external view returns (PoolKey memory) {
        return _poolKey;
    }

    /// @notice Liquidity currently held in the vault's position.
    function positionLiquidity() public view returns (uint128 liquidity) {
        if (!poolInitialized) return 0;
        bytes32 positionKey = Position.calculatePositionKey(address(this), tickLower, tickUpper, POSITION_SALT);
        return poolManager.getPositionLiquidity(_poolKey.toId(), positionKey);
    }

    /// @notice Fees accrued in the position that have not been collected into the idle balances yet.
    function pendingFees() public view returns (uint256 fees0, uint256 fees1) {
        if (!poolInitialized) return (0, 0);
        PoolId id = _poolKey.toId();
        (uint128 liquidity, uint256 last0, uint256 last1) =
            poolManager.getPositionInfo(id, address(this), tickLower, tickUpper, POSITION_SALT);
        (uint256 inside0, uint256 inside1) = poolManager.getFeeGrowthInside(id, tickLower, tickUpper);
        unchecked {
            fees0 = FullMath.mulDiv(inside0 - last0, liquidity, FixedPoint128.Q128);
            fees1 = FullMath.mulDiv(inside1 - last1, liquidity, FixedPoint128.Q128);
        }
    }

    /// @notice Whether deposits are currently accepted (position single-sided and uncrossed).
    function canDeposit() public view returns (bool) {
        if (!poolInitialized) return false;
        return _isUncrossed(_currentTick());
    }

    /// @notice Liquidity units obtained from `amount` of the asset the vault currently holds
    ///         (USDC in PUT mode, ETH in CALL mode). Rounded down. Excludes the idle charge.
    function liquidityForAmount(uint256 amount) external view returns (uint128) {
        uint160 sqrtLower = TickMath.getSqrtPriceAtTick(tickLower);
        uint160 sqrtUpper = TickMath.getSqrtPriceAtTick(tickUpper);
        return mode == Mode.PUT
            ? LiquidityAmounts.getLiquidityForAmount1(sqrtLower, sqrtUpper, amount)
            : LiquidityAmounts.getLiquidityForAmount0(sqrtLower, sqrtUpper, amount);
    }

    /// @notice Exact shares and token amounts for depositing `liquidity` right now.
    function previewDeposit(uint128 liquidity)
        external
        view
        returns (uint256 shares, uint256 amount0, uint256 amount1)
    {
        uint160 sqrtLower = TickMath.getSqrtPriceAtTick(tickLower);
        uint160 sqrtUpper = TickMath.getSqrtPriceAtTick(tickUpper);
        if (mode == Mode.PUT) amount1 = SqrtPriceMath.getAmount1Delta(sqrtLower, sqrtUpper, liquidity, true);
        else amount0 = SqrtPriceMath.getAmount0Delta(sqrtLower, sqrtUpper, liquidity, true);

        uint256 supply = totalSupply();
        if (supply == 0) return (liquidity > DEAD_SHARES ? liquidity - DEAD_SHARES : 0, amount0, amount1);

        uint128 totalLiquidity = positionLiquidity();
        if (totalLiquidity == 0) return (0, amount0, amount1);
        (uint256 fees0, uint256 fees1) = pendingFees();
        shares = FullMath.mulDiv(liquidity, supply, totalLiquidity);
        amount0 += FullMath.mulDivRoundingUp(idle0 + fees0, liquidity, totalLiquidity);
        amount1 += FullMath.mulDivRoundingUp(idle1 + fees1, liquidity, totalLiquidity);
    }

    /// @notice Token amounts received for burning `shares` at the current price.
    function previewWithdraw(uint256 shares) external view returns (uint256 amount0, uint256 amount1) {
        uint256 supply = totalSupply();
        if (supply == 0) return (0, 0);
        uint128 liquidityOut = uint128(FullMath.mulDiv(shares, positionLiquidity(), supply));
        (uint160 sqrtPrice,,,) = poolManager.getSlot0(_poolKey.toId());
        (amount0, amount1) = _amountsForLiquidity(sqrtPrice, liquidityOut);
        (uint256 fees0, uint256 fees1) = pendingFees();
        amount0 += FullMath.mulDiv(idle0 + fees0, shares, supply);
        amount1 += FullMath.mulDiv(idle1 + fees1, shares, supply);
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Internal helpers
    // ---------------------------------------------------------------------------------------------------------------

    /// @dev PUT holds only USDC while tick >= tickUpper; CALL holds only ETH while tick < tickLower
    ///      (v4-core Pool.modifyLiquidity). Those are the only states in which deposits are priced by liquidity alone.
    function _isUncrossed(int24 tick) internal view returns (bool) {
        return mode == Mode.PUT ? tick >= tickUpper : tick < tickLower;
    }

    function _modifyPosition(int256 liquidityDelta) internal returns (BalanceDelta callerDelta, BalanceDelta fees) {
        return _modify(tickLower, tickUpper, liquidityDelta);
    }

    function _modify(int24 lower, int24 upper, int256 liquidityDelta)
        internal
        returns (BalanceDelta callerDelta, BalanceDelta fees)
    {
        return poolManager.modifyLiquidity(
            _poolKey,
            ModifyLiquidityParams({
                tickLower: lower, tickUpper: upper, liquidityDelta: liquidityDelta, salt: POSITION_SALT
            }),
            ""
        );
    }

    function _currentTick() internal view returns (int24 tick) {
        (, tick,,) = poolManager.getSlot0(_poolKey.toId());
    }

    function _min(int24 a, int24 b) internal pure returns (int24) {
        return a < b ? a : b;
    }

    function _max(int24 a, int24 b) internal pure returns (int24) {
        return a > b ? a : b;
    }

    function _bookFees(BalanceDelta fees) internal {
        idle0 += uint128(fees.amount0());
        idle1 += uint128(fees.amount1());
    }

    /// @dev Pays `amount` real tokens held by the hook into the PoolManager (credits the hook's delta).
    ///      Only used inside the hook's own unlock (deposits), never during someone else's swap.
    function _pay(Currency currency, uint256 amount) internal {
        if (amount == 0) return;
        if (currency.isAddressZero()) {
            poolManager.settle{value: amount}();
        } else {
            poolManager.sync(currency);
            currency.transfer(address(poolManager), amount);
            poolManager.settle();
        }
    }

    /// @dev Clears the hook's `delta` in `currency` (positive = owed to the hook): takes `takeAmount` as real
    ///      tokens and books the remainder as ERC-6909 claims (mint), or covers a shortfall from claims (burn).
    ///      Idle balances therefore live in the PoolManager as claims; `idle0`/`idle1` count the vault's share.
    function _resolve(Currency currency, int256 delta, uint256 takeAmount) internal {
        if (takeAmount > 0) poolManager.take(currency, address(this), takeAmount);
        int256 rest = delta - int256(takeAmount);
        if (rest > 0) poolManager.mint(address(this), currency.toId(), uint256(rest));
        else if (rest < 0) poolManager.burn(address(this), currency.toId(), uint256(-rest));
    }

    function _setRange(Mode newMode, int24 lower, int24 upper, uint128 liquidity) internal {
        mode = newMode;
        tickLower = lower;
        tickUpper = upper;
        uint64 expiry = uint64(block.timestamp) + params.epochLength;
        epochExpiry = expiry;
        emit RangePlaced(newMode, lower, upper, liquidity, expiry);
    }

    function _amountsForLiquidity(uint160 sqrtPrice, uint128 liquidity)
        internal
        view
        returns (uint256 amount0, uint256 amount1)
    {
        uint160 sqrtLower = TickMath.getSqrtPriceAtTick(tickLower);
        uint160 sqrtUpper = TickMath.getSqrtPriceAtTick(tickUpper);
        if (sqrtPrice <= sqrtLower) {
            amount0 = SqrtPriceMath.getAmount0Delta(sqrtLower, sqrtUpper, liquidity, false);
        } else if (sqrtPrice < sqrtUpper) {
            amount0 = SqrtPriceMath.getAmount0Delta(sqrtPrice, sqrtUpper, liquidity, false);
            amount1 = SqrtPriceMath.getAmount1Delta(sqrtLower, sqrtPrice, liquidity, false);
        } else {
            amount1 = SqrtPriceMath.getAmount1Delta(sqrtLower, sqrtUpper, liquidity, false);
        }
    }

    function _validateFeeParams(FeeParams memory fp) internal pure {
        if (fp.maxFee > MAX_FEE_CAP || fp.minFee > fp.maxFee) revert InvalidParams();
        if (fp.halfLife == 0 || fp.maxTickDelta == 0) revert InvalidParams();
    }

    function _validateParams(Params memory p, int24 spacing) internal pure {
        if (p.offsetTicks <= 0 || p.offsetTicks % spacing != 0) revert InvalidParams();
        if (p.widthTicks <= 0 || p.widthTicks % spacing != 0) revert InvalidParams();
        if (p.maxRollStepTicks <= 0 || p.maxRollStepTicks % spacing != 0) revert InvalidParams();
        if (p.epochLength == 0) revert InvalidParams();
    }
}
