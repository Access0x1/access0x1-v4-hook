// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console} from "forge-std/Script.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {BaseScript} from "./base/BaseScript.sol";

/// @title DepositScript
/// @notice Buys shares of the recorded pool with a tenth of the sender's balance of each token (v4-template's
///         02_AddLiquidity). Any account may deposit, up to the pool's capacity; a pool with a credential gate
///         admits only holders.
contract DepositScript is BaseScript {
    function run() external {
        Deployment memory d = _load();
        PoolKey memory key = _key(d);
        uint256 a0 = _part(_spendable(d.token0, msg.sender), _kit().depositBps);
        uint256 a1 = _part(_spendable(d.token1, msg.sender), _kit().depositBps);
        require(a0 > 0 && a1 > 0, "hold some of both tokens on this chain first");
        uint256 shares = _sharesFor(d, key, a0, a1);
        vm.startBroadcast();
        _approve(d.token0, d.poolHook);
        _approve(d.token1, d.poolHook);
        (uint256 in0, uint256 in1) =
            Access0x1V4Hook(payable(d.poolHook)).deposit{value: d.token0 == address(0) ? a0 : 0}(key, shares, a0, a1);
        vm.stopBroadcast();
        console.log("shares        ", shares);
        console.log("paid token0   ", in0);
        console.log("paid token1   ", in1);
    }
}
