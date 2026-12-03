// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/Script.sol";

import {Strikewheel} from "../src/Strikewheel.sol";
import {StrikewheelScript} from "./base/StrikewheelScript.sol";

/// @notice Calls the permissionless `roll()` if it has anything to do, printing the vault before and after.
///
///   On Anvil, expire the epoch first:  cast rpc evm_increaseTime 604800 && cast rpc evm_mine
///   forge script script/03_Roll.s.sol --rpc-url anvil --broadcast --private-key <key>
contract Roll is StrikewheelScript {
    function run() external {
        Strikewheel hook = Strikewheel(payable(_loadDeployment().hook));
        _printState(hook, "Before");
        if (!hook.canRoll()) {
            console2.log("");
            console2.log("Nothing to roll: epoch not expired, or the price is inside the range.");
            return;
        }
        vm.broadcast();
        hook.roll();
        _printState(hook, "After roll()");
    }
}
