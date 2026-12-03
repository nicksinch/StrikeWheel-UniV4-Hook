// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/Script.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";

import {Strikewheel} from "../src/Strikewheel.sol";
import {StrikewheelScript} from "./base/StrikewheelScript.sol";

/// @notice Runs a full wheel cycle on Anvil against the deployment from 01_DeployStrikewheel and prints the vault
///         at every step:
///         deposit (PUT) -> choppy market raises the fee -> price falls through the PUT (flip to CALL)
///         -> price rises through the CALL (flip back to PUT) -> withdraw.
///
///   forge script script/02_DemoWheel.s.sol --rpc-url anvil --broadcast --slow --private-key <anvil key>
///
/// `--slow` sends one transaction at a time, so each lands in its own block (like the simulation below assumes).
///
/// The printout comes from forge's local simulation of the same transactions. Each simulated step is moved to a new
/// block (like Anvil's auto-mining), so the volatility fee evolves the same way it does on-chain.
contract DemoWheel is StrikewheelScript {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    uint256 internal constant DEPOSIT_USDC = 100_000e6;

    Strikewheel internal hook;
    IPoolManager internal poolManager;
    MockERC20 internal usdc;
    PoolSwapTest internal router;
    address internal user;

    function run() external {
        require(block.chainid == 31337, "Anvil demo only");
        Deployment memory d = _loadDeployment();
        hook = Strikewheel(payable(d.hook));
        poolManager = IPoolManager(d.poolManager);
        usdc = MockERC20(d.usdc);
        user = _broadcaster();

        vm.startBroadcast();
        router = new PoolSwapTest(poolManager);
        usdc.mint(user, 2_000_000e6);
        usdc.approve(address(hook), type(uint256).max);
        usdc.approve(address(router), type(uint256).max);
        vm.stopBroadcast();

        int24 start = _tick();
        _printState(hook, "0. Start");

        // 1. Deposit 100k USDC into the PUT.
        uint128 liquidity = hook.liquidityForAmount(DEPOSIT_USDC);
        (, uint256 q0, uint256 q1) = hook.previewDeposit(liquidity);
        _nextBlock();
        vm.broadcast();
        // Small buffers: the on-chain idle charge can differ by a few wei from the simulation. Excess ETH is refunded.
        (uint256 shares,, uint256 paid1) =
            hook.deposit{value: q0 + 0.01 ether}(liquidity, q1 + 1e6, user, vm.getBlockTimestamp() + 1 hours);
        console2.log("");
        console2.log(string.concat(">> deposited ", _fmt6(paid1), " USDC for ", vm.toString(shares), " shares"));
        _printState(hook, "1. Deposited: vault sells a cash-secured PUT");

        // 2. A choppy market above the range (no liquidity there, so these trades are free) raises the fee.
        for (uint256 i; i < 4; i++) {
            _swapTo(i % 2 == 0 ? start + 400 : start);
        }
        _nextBlock(); // the last move is sampled at the start of the next block
        _printState(hook, "2. After a choppy market: the option premium (swap fee) went up");

        // 3. The price falls through the PUT: USDC -> ETH, the hook flips to a CALL inside the same swap.
        _swapTo(start - 3_000);
        _printState(hook, "3. Price fell through the PUT: assigned ETH, now selling a covered CALL");

        // 4. The price rises through the CALL: ETH -> USDC, flip back to a PUT.
        _swapTo(start + 3_000);
        _printState(hook, "4. Price rose through the CALL: ETH called away, back to a PUT");

        // 5. Exit.
        _nextBlock();
        vm.broadcast();
        (uint256 out0, uint256 out1) = hook.withdraw(shares, 0, 0, user, vm.getBlockTimestamp() + 1 hours);
        console2.log("");
        console2.log("== 5. Withdrew all shares");
        console2.log(string.concat("  deposited ", _fmt6(paid1), " USDC"));
        console2.log(string.concat("  received  ", _fmt6(out1), " USDC + ", _fmt18(out0), " ETH"));
        if (out1 >= paid1) console2.log(string.concat("  profit    ", _fmt6(out1 - paid1), " USDC (+ the ETH above)"));
    }

    /// @dev Exact-input swap that moves the price to `tick` (stops there if liquidity runs out first).
    function _swapTo(int24 tick) internal {
        bool zeroForOne = tick < _tick();
        uint256 amountIn = zeroForOne ? 1_000 ether : 1_000_000e6;
        PoolKey memory key = hook.poolKey(); // read before broadcasting: only the swap itself is a transaction
        SwapParams memory params = SwapParams({
            zeroForOne: zeroForOne,
            amountSpecified: -int256(amountIn),
            sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(tick)
        });
        _nextBlock();
        vm.broadcast();
        router.swap{value: zeroForOne ? amountIn : 0}(
            key, params, PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}), ""
        );
    }

    function _tick() internal view returns (int24 tick) {
        (, tick,,) = poolManager.getSlot0(hook.poolKey().toId());
    }

    /// @dev Simulation only: Anvil mines every transaction in its own block.
    function _nextBlock() internal {
        vm.roll(vm.getBlockNumber() + 1);
        vm.warp(vm.getBlockTimestamp() + 1);
    }
}
