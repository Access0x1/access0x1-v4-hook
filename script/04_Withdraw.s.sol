// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console} from "forge-std/Script.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {BaseScript} from "./base/BaseScript.sol";

/// @title WithdrawScript
/// @notice Sells half of the sender's shares of the recorded pool, in kind; `--sig 'sell(uint256)' 10000` sells all. A withdrawal
///         is never blocked: no setting, strategy, registry or stale price can stop it.
contract WithdrawScript is BaseScript {
    using PoolIdLibrary for PoolKey;

    function run() external {
        _readKit();
        sell(_kit().withdrawBps);
    }

    /// @param bps the part of the sender's shares to sell, in basis points (10000 = all).
    function sell(uint256 bps) public {
        require(bps > 0 && bps <= 10_000, "bps must be 1..10000");
        Deployment memory d = _load();
        PoolKey memory key = _key(d);
        Access0x1V4Hook hook = Access0x1V4Hook(payable(d.poolHook));
        uint256 held = hook.balanceOf(msg.sender, uint256(PoolId.unwrap(key.toId())));
        uint256 shares = held * bps / 10_000;
        require(shares > 0, "no shares of this pool to sell");
        vm.broadcast();
        (uint256 out0, uint256 out1) = hook.withdraw(key, shares, 0, 0, msg.sender);
        console.log("sold shares   ", shares);
        console.log("got token0    ", out0);
        console.log("got token1    ", out1);
    }
}
