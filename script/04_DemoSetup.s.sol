// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/Script.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";

import {Strikewheel} from "../src/Strikewheel.sol";
import {StrikewheelScript} from "./base/StrikewheelScript.sol";

/// @notice Anvil only: prepares the deployment from 01_DeployStrikewheel for the demo UI (`ui/`).
///         Deploys a PoolSwapTest router, mints mock USDC to the broadcaster and approves the hook and the router.
///         The router address is added to deployments/31337.json.
///         As the hook's owner, it also names a curator (Anvil account #1, a different key from the owner) and widens
///         the curator's bounds so it has something to tune: offset 300–1200 ticks (~3–12% from the price) and width
///         600–2400 ticks (~6–27%). The deployed defaults (600 / 1200) sit inside them.
///
///   forge script script/04_DemoSetup.s.sol --rpc-url anvil --broadcast --slow --private-key <anvil key>
contract DemoSetup is StrikewheelScript {
    /// @dev Anvil account #1 (public test account).
    address internal constant CURATOR = 0x70997970C51812dc3A010C7d01b50e0d17dc79C8;

    function run() external returns (PoolSwapTest router) {
        require(block.chainid == 31337, "Anvil demo only");
        Deployment memory d = _loadDeployment();
        address user = _broadcaster();
        MockERC20 usdc = MockERC20(d.usdc);

        vm.startBroadcast();
        router = new PoolSwapTest(IPoolManager(d.poolManager));
        usdc.mint(user, 10_000_000e6);
        usdc.approve(d.hook, type(uint256).max);
        usdc.approve(address(router), type(uint256).max);

        Strikewheel hook = Strikewheel(payable(d.hook));
        (,, int24 maxRollStep, uint32 epochLength) = hook.params();
        hook.setCurator(CURATOR);
        hook.setParamBounds(
            Strikewheel.ParamBounds({
                min: Strikewheel.Params(300, 600, maxRollStep, epochLength),
                max: Strikewheel.Params(1200, 2400, maxRollStep, epochLength)
            })
        );
        vm.stopBroadcast();

        d.router = address(router);
        _saveDeployment(d);
        console2.log("Router: ", address(router));
        console2.log("Curator:", CURATOR);
    }
}
