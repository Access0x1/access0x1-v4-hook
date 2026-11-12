// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Access0x1CoW} from "./Access0x1CoW.sol";
import {Access0x1Limits} from "./Access0x1Limits.sol";
import {IAccess0x1Book} from "./interfaces/IAccess0x1Book.sol";

/// @title Access0x1Modes
/// @notice Which mode a pool runs in, and the one door from the hook to the mode's order library. The hook has ONE
///         address (flags 0x28C8); each pool is either routed (limit orders, Access0x1Limits, never a delta) or CoW
///         (waiting orders, Access0x1CoW), fixed when the pool is opened and never changed.
/// @dev A linked library: deployed once, no owner, no way to change. Access0x1V4Hook calls it by DELEGATECALL, so it
///      reads and writes the hook's own storage, at one ERC-7201 slot (MODES) so that no slot of the hook moves, and it
///      calls the two order libraries by DELEGATECALL in turn (msg.sender and msg.value stay the original caller's).
///      It finds the pool in the call's own data, by the call's selector, because the hook has a byte budget and five
///      separate places that look the mode up would not fit in it:
///      - beforeSwap and afterSwap: the key follows the sender word, at byte 36;
///      - an order call (order, place, cancel, take) and the hook's own fill: the key is the first argument, at byte 4;
///      - unlockCallback: the hook's own data (action, key, args) wrapped as bytes, so the key is at byte 100.
///      A call of the other mode's order functions reaches the wrong library, which refuses it (UnknownCall).
library Access0x1Modes {
    /// @dev keccak256(abi.encode(uint256(keccak256("access0x1.modes")) - 1)) & ~bytes32(uint256(0xff)), as ERC-7201 says.
    bytes32 internal constant MODES = 0xc529c288c10730e8170fef8689af3e815423842dbcf6f20e649ff266b4436600;

    // The first four bytes of each hash, by definition of a selector.
    // forge-lint: disable-next-line(unsafe-typecast)
    bytes4 internal constant ORDER = bytes4(keccak256("order((address,address,uint24,int24,address),uint256,bool)"));
    // forge-lint: disable-next-line(unsafe-typecast)
    bytes4 internal constant FILL = bytes4(keccak256("limitsFill((address,address,uint24,int24,address),bool,int24)"));

    error NotPoolManager();

    /// @custom:storage-location erc7201:access0x1.modes
    struct Layout {
        /// @dev True for a CoW pool. A pool that was never opened reads false, but no call for it gets past the library
        ///      of its (routed) mode.
        mapping(PoolId => bool) cow;
    }

    function _layout() private pure returns (Layout storage l) {
        bytes32 slot = MODES;
        assembly ("memory-safe") {
            l.slot := slot
        }
    }

    /// @notice What: records that the pool runs in CoW mode. The hook calls it once, from the call that opens the pool;
    ///         a pool is routed unless this was called, and nothing can call it again for an open pool (initialize
    ///         reverts on a pool that exists).
    function set(PoolId id, bool cow) external {
        _layout().cow[id] = cow;
    }

    /// @notice What: runs one call of the hook in the mode of the pool it is about.
    /// @param pm The PoolManager.
    /// @param data The hook's msg.data, exactly as the hook received it.
    /// @param action The hook's Action value for orders, with which the PoolManager's unlock comes back to the hook.
    /// @return The library's word as it stands: beforeSwap's delta (zero for a routed pool), or for afterSwap the word
    ///         whose first four bytes are the selector the PoolManager checks.
    function run(IPoolManager pm, bytes calldata data, uint8 action) external returns (BeforeSwapDelta) {
        bytes4 selector = bytes4(data[0:4]);
        uint256 keyAt = 4;
        if (selector == IHooks.beforeSwap.selector || selector == IHooks.afterSwap.selector) keyAt = 36;
        else if (selector == IUnlockCallback.unlockCallback.selector) keyAt = 100;
        else if (selector != ORDER && selector != FILL && selector != IAccess0x1Book.place.selector
                && selector != IAccess0x1Book.cancel.selector && selector != IAccess0x1Book.take.selector) {
            // Not a call of the hook's: the library refuses it (NoEther when it carries ETH, else UnknownCall).
            return Access0x1Limits.run(pm, data, action);
        }
        bool cow = _layout().cow[PoolId.wrap(keccak256(data[keyAt:keyAt + 160]))];

        // The CoW order call always goes to the CoW library: it finds the order by its id and refuses (NoSuchOrder) any
        // key the order does not belong to, a routed pool's or a stranger's included.
        if (selector == ORDER) return Access0x1CoW.run(pm, data, action);
        if (selector == IHooks.beforeSwap.selector && !cow) return BeforeSwapDeltaLibrary.ZERO_DELTA;
        if (selector == IHooks.afterSwap.selector && cow) {
            if (msg.sender != address(pm)) revert NotPoolManager();
            // The selector in the word's first four bytes; a bit pattern, not a number.
            // forge-lint: disable-next-line(unsafe-typecast)
            return BeforeSwapDelta.wrap(int256(uint256(bytes32(selector))));
        }
        if (cow) return Access0x1CoW.run(pm, data, action);
        return Access0x1Limits.run(pm, data, action);
    }
}
