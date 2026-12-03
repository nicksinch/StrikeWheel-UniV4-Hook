// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

import {Strikewheel} from "../../src/Strikewheel.sol";

/// @notice Shared helpers for Strikewheel scripts: deployment file I/O and a human-readable state printout.
abstract contract StrikewheelScript is Script {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    struct Deployment {
        address poolManager;
        address usdc;
        address hook;
        address router; // PoolSwapTest used by the demo UI (04_DemoSetup); zero if not set up
    }

    function _deploymentPath() internal view returns (string memory) {
        return string.concat(vm.projectRoot(), "/deployments/", vm.toString(block.chainid), ".json");
    }

    function _saveDeployment(Deployment memory d) internal {
        string memory key = "deployment";
        vm.serializeAddress(key, "poolManager", d.poolManager);
        vm.serializeAddress(key, "usdc", d.usdc);
        vm.serializeAddress(key, "hook", d.hook);
        string memory json = vm.serializeAddress(key, "router", d.router);
        vm.writeJson(json, _deploymentPath());
        console2.log("Saved", _deploymentPath());
    }

    function _loadDeployment() internal view returns (Deployment memory d) {
        string memory json = vm.readFile(_deploymentPath());
        d.poolManager = vm.parseJsonAddress(json, ".poolManager");
        d.usdc = vm.parseJsonAddress(json, ".usdc");
        d.hook = vm.parseJsonAddress(json, ".hook");
        if (vm.keyExistsJson(json, ".router")) d.router = vm.parseJsonAddress(json, ".router");
    }

    /// @dev The address that broadcasts (from --private-key / --account / --sender).
    function _broadcaster() internal returns (address sender) {
        (, sender,) = vm.readCallers();
    }

    /// @dev USDC (6 decimals) per ETH (18 decimals), scaled by 1e6, for a sqrtPriceX96 of currency1/currency0.
    function _usdcPerEth(uint160 sqrtPriceX96) internal pure returns (uint256) {
        return FullMath.mulDiv(FullMath.mulDiv(sqrtPriceX96, sqrtPriceX96, 1 << 96), 1e18, 1 << 96);
    }

    function _priceAtTick(int24 tick) internal pure returns (uint256) {
        return _usdcPerEth(TickMath.getSqrtPriceAtTick(tick));
    }

    function _printState(Strikewheel hook, string memory title) internal view {
        IPoolManager pm = hook.poolManager();
        (uint160 sqrtP, int24 tick,,) = pm.getSlot0(hook.poolKey().toId());
        (uint256 eth, uint256 usd) = hook.previewWithdraw(hook.totalSupply());
        (uint256 fees0, uint256 fees1) = hook.pendingFees();
        uint24 fee = hook.currentFee();

        console2.log("");
        console2.log("==", title);
        console2.log(
            "  mode            ",
            hook.mode() == Strikewheel.Mode.PUT ? "PUT  (holds USDC below price)" : "CALL (holds ETH above price)"
        );
        console2.log(
            string.concat("  price           ", _fmt6(_usdcPerEth(sqrtP)), " USDC/ETH  (tick ", vm.toString(tick), ")")
        );
        console2.log(
            string.concat(
                "  range           ",
                _fmt6(_priceAtTick(hook.tickLower())),
                " - ",
                _fmt6(_priceAtTick(hook.tickUpper())),
                " USDC/ETH  (ticks ",
                vm.toString(hook.tickLower()),
                " .. ",
                vm.toString(hook.tickUpper()),
                ")"
            )
        );
        console2.log(string.concat("  vault holdings  ", _fmt18(eth), " ETH + ", _fmt6(usd), " USDC"));
        console2.log(string.concat("  idle            ", _fmt18(hook.idle0()), " ETH + ", _fmt6(hook.idle1()), " USDC"));
        console2.log(string.concat("  uncollected fees", " ", _fmt18(fees0), " ETH + ", _fmt6(fees1), " USDC"));
        console2.log(
            string.concat(
                "  swap fee        ",
                vm.toString(fee),
                " pips (",
                _fmtPct(fee),
                "%), volatility ",
                vm.toString(hook.currentVolatilityTicks()),
                " ticks"
            )
        );
        console2.log("  shares          ", hook.totalSupply());
        console2.log("  epoch expiry    ", uint256(hook.epochExpiry()));
    }

    function _fmt6(uint256 v) internal pure returns (string memory) {
        return _fmtDecimals(v, 6, 2);
    }

    function _fmt18(uint256 v) internal pure returns (string memory) {
        return _fmtDecimals(v, 18, 6);
    }

    function _fmtPct(uint24 pips) internal pure returns (string memory) {
        return _fmtDecimals(pips, 4, 3); // 1e6 pips = 100% => 1e4 pips = 1%
    }

    function _fmtDecimals(uint256 v, uint8 decimals, uint8 shown) internal pure returns (string memory) {
        uint256 unit = 10 ** decimals;
        uint256 frac = (v % unit) / 10 ** (decimals - shown);
        string memory f = vm.toString(frac);
        while (bytes(f).length < shown) f = string.concat("0", f);
        return string.concat(vm.toString(v / unit), ".", f);
    }
}
