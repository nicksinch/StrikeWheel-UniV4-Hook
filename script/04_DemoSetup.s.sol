// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/Script.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";

import {StrikewheelScript} from "./base/StrikewheelScript.sol";

/// @notice Anvil only: prepares the deployment from 01_DeployStrikewheel for the demo UI (`ui/`).
///         Deploys a PoolSwapTest router, mints mock USDC to the broadcaster and approves the hook and the router.
///         The router address is added to deployments/31337.json.
///
///   forge script script/04_DemoSetup.s.sol --rpc-url anvil --broadcast --slow --private-key <anvil key>
contract DemoSetup is StrikewheelScript {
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
        vm.stopBroadcast();

        d.router = address(router);
        _saveDeployment(d);
        console2.log("Router:", address(router));
    }
}
