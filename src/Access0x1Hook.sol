// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ISources} from "./interfaces/IReferencePrice.sol";
import {Mandate} from "./Mandate.sol";

/// @title Access0x1Hook
/// @notice The same hook as Mandate, in the form Uniswap's routing takes without its allowlist form: it never returns
///         a swap delta. Everything else is Mandate's own code, unchanged: a pool opens only at Chainlink's price, one
///         range per pool that follows the price inside the swap, shares, limit orders, the curator's limits, the exit.
/// @dev The address bits are 0x28C0: Mandate's 0x28C8 without beforeSwapReturnDelta (0x8). Mandate returns a delta
///      only when a swap is filled from tokens parked the other way (WAIT), and `park` is the one way to park, so this
///      hook refuses `park`: with nothing parked, Waits.matchSwap takes nothing and the returned delta is always
///      zero. v4 ignores a hook's returned delta at an address without the bit, so a non-zero one would leave the swap
///      unsettled; refusing `park` is what makes that impossible. For Uniswap to route a pool without the form the
///      pool must also be opened with a fixed fee (the fee is the pool key's field, chosen at `open`).
contract Access0x1Hook is Mandate {
    /// @notice This hook holds no parked tokens: a swap is always filled by the pool.
    error NoParkingInThisHook();

    constructor(IPoolManager manager, ISources sources_) Mandate(manager, sources_) {}

    /// @notice Refused in this hook (see the contract's note).
    function park(PoolKey calldata, bool, uint128, uint160, uint40) external payable override returns (uint256) {
        revert NoParkingInThisHook();
    }

    /// @notice Mandate's callbacks without beforeSwapReturnDelta. The constructor refuses an address whose bits differ.
    function getHookPermissions() public pure override returns (Hooks.Permissions memory) {
        return Hooks.Permissions({
            beforeInitialize: true,
            afterInitialize: false,
            beforeAddLiquidity: true,
            afterAddLiquidity: false,
            beforeRemoveLiquidity: false,
            afterRemoveLiquidity: false,
            beforeSwap: true,
            afterSwap: true,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: false,
            afterSwapReturnDelta: false,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }
}
