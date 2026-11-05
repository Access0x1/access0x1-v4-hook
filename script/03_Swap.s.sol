// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console} from "forge-std/Script.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {BaseScript} from "./base/BaseScript.sol";

/// @title SwapScript
/// @notice Swaps a hundredth of the sender's token0 for token1 through the chain's official v4 swap router
///         (v4-template's 03_Swap). `--sig 'swap(bool)' false` swaps the other way. Swaps on this hook are never gated, and no
///         swap can move the managed range: only Chainlink's price does.
contract SwapScript is BaseScript {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for *;

    function run() external {
        swap(true);
    }

    /// @param zeroForOne true sells token0 for token1, false the other way.
    function swap(bool zeroForOne) public {
        Deployment memory d = _load();
        PoolKey memory key = _key(d);
        address tokenIn = zeroForOne ? d.token0 : d.token1;
        uint256 amountIn = _part(_spendable(tokenIn, msg.sender), _kit().swapBps);
        require(amountIn > 0, "hold some of the input token first");
        vm.startBroadcast();
        _approve(tokenIn, d.swapRouter);
        // Native ETH in is sent with the call: one transaction, no approval.
        _router(d).swapExactTokensForTokens{value: tokenIn == address(0) ? amountIn : 0}({
            amountIn: amountIn,
            amountOutMin: 0, // a demonstration: no price limit
            zeroForOne: zeroForOne,
            poolKey: key,
            hookData: "",
            receiver: msg.sender,
            deadline: block.timestamp + _kit().swapDeadline
        });
        vm.stopBroadcast();
        (, int24 tick,,) = _manager(d).getSlot0(key.toId());
        console.log("swapped in    ", amountIn);
        console.log("pool tick     ", vm.toString(tick));
    }
}
