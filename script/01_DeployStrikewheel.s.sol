// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {AddressConstants} from "hookmate/constants/AddressConstants.sol";
import {V4PoolManagerDeployer} from "hookmate/artifacts/V4PoolManager.sol";

import {Strikewheel} from "../src/Strikewheel.sol";
import {StrikewheelScript} from "./base/StrikewheelScript.sol";

/// @notice Deploys Strikewheel and creates its native-ETH / USDC pool.
///
///   Anvil:            forge script script/01_DeployStrikewheel.s.sol --rpc-url anvil --broadcast \
///                       --private-key <anvil key>
///   Unichain Sepolia: forge script script/01_DeployStrikewheel.s.sol --rpc-url unichain_sepolia --broadcast \
///                       --account <keystore>
///
/// - PoolManager: a fresh one on Anvil (chain 31337), the canonical deployment elsewhere (`POOL_MANAGER` overrides).
/// - USDC: a 6-decimal mock token minted to the deployer, unless `USDC` is set to an existing token.
/// - The hook address is mined so its low bits encode the hook permissions, then deployed through the standard
///   CREATE2 deployer (0x4e59b448...).
/// - The pool is initialized by the deployer (the hook's owner) at `INITIAL_TICK` (default -196260 ≈ 3000 USDC/ETH).
/// - Addresses are written to deployments/<chainId>.json for the other scripts.
contract DeployStrikewheel is StrikewheelScript {
    uint160 internal constant HOOK_FLAGS = uint160(
        Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
    );

    function run() external returns (Strikewheel hook) {
        address deployer = _broadcaster();
        int24 tickSpacing = int24(vm.envOr("TICK_SPACING", int256(60)));
        int24 initialTick = int24(vm.envOr("INITIAL_TICK", int256(-196_260)));
        Strikewheel.Params memory params = Strikewheel.Params({
            offsetTicks: int24(vm.envOr("OFFSET_TICKS", int256(600))), // ~6% from the price
            widthTicks: int24(vm.envOr("WIDTH_TICKS", int256(1200))), // ~12% wide
            maxRollStepTicks: int24(vm.envOr("MAX_ROLL_STEP_TICKS", int256(1200))),
            epochLength: uint32(vm.envOr("EPOCH_LENGTH", uint256(7 days)))
        });
        Strikewheel.FeeParams memory feeParams = Strikewheel.FeeParams({
            baseFee: 3000, // 0.30%
            minFee: 500, // 0.05%
            maxFee: 30_000, // 3%
            feePerTick: 10, // +0.001% per tick of volatility
            maxTickDelta: 500, // one block adds at most ~5% of movement
            halfLife: 1 hours
        });

        vm.startBroadcast();
        IPoolManager poolManager = _poolManager(deployer);
        Currency usdc = _usdc(deployer);

        bytes memory args = abi.encode(poolManager, usdc, tickSpacing, feeParams, params, deployer);
        (address expected, bytes32 salt) =
            HookMiner.find(CREATE2_FACTORY, HOOK_FLAGS, type(Strikewheel).creationCode, args);
        // Call the deterministic deployer explicitly (salt ++ initcode), so the address is the mined one on every
        // chain regardless of how forge routes `new{salt}`.
        (bool ok,) = CREATE2_FACTORY.call(abi.encodePacked(salt, type(Strikewheel).creationCode, args));
        require(ok && expected.code.length > 0, "hook deployment failed");
        hook = Strikewheel(payable(expected));

        PoolKey memory key =
            PoolKey(CurrencyLibrary.ADDRESS_ZERO, usdc, LPFeeLibrary.DYNAMIC_FEE_FLAG, tickSpacing, IHooks(hook));
        poolManager.initialize(key, TickMath.getSqrtPriceAtTick(initialTick));
        vm.stopBroadcast();

        // Only record real deployments (a dry run without --broadcast would otherwise overwrite the file).
        if (vm.isContext(VmSafe.ForgeContext.ScriptBroadcast)) {
            _saveDeployment(Deployment(address(poolManager), Currency.unwrap(usdc), address(hook), address(0)));
        }
        console2.log("PoolManager:", address(poolManager));
        console2.log("USDC:       ", Currency.unwrap(usdc));
        console2.log("Strikewheel:", address(hook));
        _printState(hook, "Deployed");
    }

    function _poolManager(address deployer) internal returns (IPoolManager) {
        address configured = vm.envOr("POOL_MANAGER", address(0));
        if (configured != address(0)) return IPoolManager(configured);
        if (block.chainid == 31337) return IPoolManager(V4PoolManagerDeployer.deploy(deployer));
        return IPoolManager(AddressConstants.getPoolManagerAddress(block.chainid));
    }

    function _usdc(address deployer) internal returns (Currency) {
        address configured = vm.envOr("USDC", address(0));
        if (configured != address(0)) return Currency.wrap(configured);
        MockERC20 token = new MockERC20("USD Coin (Strikewheel mock)", "USDC", 6);
        token.mint(deployer, 10_000_000e6);
        return Currency.wrap(address(token));
    }
}
