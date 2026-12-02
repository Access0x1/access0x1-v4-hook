// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {ISources} from "./interfaces/IReferencePrice.sol";
import {Opening} from "./libraries/Opening.sol";
import {Store} from "./libraries/Store.sol";
import {Mandate} from "./Mandate.sol";

/// @title Hook
/// @author Rensley Ramos (Access0x1)
/// @notice The Access0x1 Hook: a Uniswap v4 hook for managed liquidity priced by Chainlink. A pool opens only through
///         the hook, at Chainlink's price; the hook holds one range per pool and moves it back to that price inside
///         the swap; providers hold shares and can always leave. Fixed-fee pools only. It returns no swap delta and
///         needs no hookData. It has no owner, no pause and no upgrade.
/// @dev It is Mandate (src/Mandate.sol) with three differences and nothing else:
///      1. The address bits are 0x28C0: Mandate's 0x28C8 without beforeSwapReturnDelta (0x8).
///      2. `park` is refused. Mandate returns a swap delta only when a swap is filled from tokens parked the other
///         way, and `park` is the one way to park. With nothing parked the returned delta is always zero. (v4 ignores
///         a returned delta at an address without the bit, so a non-zero one would leave the swap unsettled: the
///         refusal is what makes that state unreachable. test/Hook.t.sol keeps the build without it as a test.)
///      3. A pool whose key carries v4's dynamic-fee flag is refused at `open`, so no fee override is ever returned:
///         every pool of this hook charges the fixed fee of its key.
///      Limits, stated: an exact-input or exact-output swap is filled by the pool alone; the first swap of a block
///      pays the gas of moving the range when the price has left it; a pool emptied to its locked shares should not
///      be joined again (finding S-1, ASSUMPTIONS.md).
contract Hook is Mandate {
    /// @notice This hook holds no parked tokens: a swap is always filled by the pool.
    error NoParkingInThisHook();
    /// @notice This hook opens fixed-fee pools only.
    error FixedFeeOnly();

    constructor(IPoolManager manager, ISources sources_) Mandate(manager, sources_) {}

    /// @notice Mandate's OPEN, for a fixed-fee pool only.
    function open(PoolKey calldata key, Store.Settings calldata settings, int24 width)
        external
        override
        guarded
        returns (PoolId)
    {
        if (key.fee == LPFeeLibrary.DYNAMIC_FEE_FLAG) revert FixedFeeOnly();
        return Opening.open(poolManager, sources, key, settings, width);
    }

    /// @notice Mandate's OPEN with its lists, for a fixed-fee pool only.
    function openWith(PoolKey calldata key, Store.Settings calldata settings, int24 width, Store.Lists calldata lists)
        external
        override
        guarded
        returns (PoolId)
    {
        if (key.fee == LPFeeLibrary.DYNAMIC_FEE_FLAG) revert FixedFeeOnly();
        return Opening.openWith(poolManager, sources, key, settings, width, lists);
    }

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
