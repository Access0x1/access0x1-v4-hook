// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";

/// @title PoolMath
/// @notice The maths that any Uniswap v4 hook, app or chain can compute in the same way, so two parties never disagree.
///         It is a helper beside the hook, not a part of it: `Access0x1V4Hook` is 24,533 of 24,576 bytes and does not
///         import this file, and `CuratorMath` (the hook's own rules) is untouched. No storage, no calls, no owner.
///
///         1. NAMES, THE ENS WAY. ENS names a thing by hashing it, label by label, into a `node`
///            (`node = keccak256(parentNode, keccak256(label))`). The same step names a pool: its label is its `PoolId`
///            as 64 lowercase hex characters, so every pool of every hook has one name that any resolver, app or chain
///            works out alone, with no registry to ask. Under a parent such as `pools.v4hook.access0x1.eth` the pool's
///            node is `nodeOf(parent, poolId)`.
///         2. SHARES, ROUNDED AGAINST THE ACTOR. A deposit mints rounded down and a withdrawal pays rounded down, so
///            neither can take more than their part, and many tiny withdrawals can never add up to more than one big
///            one (the lesson of an earlier v4 hook that lost money to rounding).
///         3. THE FEE CAP, AS ONE CHECK. A fee is within its cap when it is at most `capBps` of the gain.
library PoolMath {
    uint256 internal constant BPS = 10_000;

    bytes16 private constant HEX = "0123456789abcdef";

    // ------------------------------------------------------------------------------------------------ names

    /// @notice The ENS label of a pool: its id as 64 lowercase hex characters, with no `0x`.
    function labelOf(PoolId id) internal pure returns (bytes memory label) {
        bytes32 raw = PoolId.unwrap(id);
        label = new bytes(64);
        for (uint256 i; i < 32; ++i) {
            uint8 b = uint8(raw[i]);
            label[2 * i] = bytes1(HEX[b >> 4]);
            label[2 * i + 1] = bytes1(HEX[b & 0x0f]);
        }
    }

    /// @notice The ENS labelhash of a pool: `keccak256` of its label.
    function labelhashOf(PoolId id) internal pure returns (bytes32) {
        return keccak256(labelOf(id));
    }

    /// @notice One step of ENS's namehash: the node of `labelhash` under `parentNode`. With `parentNode == 0` and the
    ///         labelhash of "eth" this is ENS's own node for `eth`.
    function child(bytes32 parentNode, bytes32 labelhash) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(parentNode, labelhash));
    }

    /// @notice The ENS node of a pool under `parentNode`.
    function nodeOf(bytes32 parentNode, PoolId id) internal pure returns (bytes32) {
        return child(parentNode, labelhashOf(id));
    }

    // ----------------------------------------------------------------------------------------------- shares

    /// @notice Shares minted for `valueIn`, when the pool holds `totalValue` and `supply` shares exist. Rounds DOWN, so a
    ///         depositor never gets more than they paid for. The first deposit mints one share per unit of value. A
    ///         pool that holds shares but no value mints nothing: a deposit there would be a gift to the old holders.
    function sharesForValue(uint256 valueIn, uint256 totalValue, uint256 supply) internal pure returns (uint256) {
        if (supply == 0) return valueIn;
        if (totalValue == 0) return 0;
        return FullMath.mulDiv(valueIn, supply, totalValue);
    }

    /// @notice Value paid for `shares`. Rounds DOWN, so a withdrawer never takes more than their part.
    function valueForShares(uint256 shares, uint256 totalValue, uint256 supply) internal pure returns (uint256) {
        if (supply == 0) return 0;
        return FullMath.mulDiv(shares, totalValue, supply);
    }

    /// @notice The two amounts paid in kind for `shares` of `supply`. Each rounds DOWN on its own.
    function amountsForShares(uint256 shares, uint256 supply, uint256 amount0, uint256 amount1)
        internal
        pure
        returns (uint256 out0, uint256 out1)
    {
        if (supply == 0) return (0, 0);
        out0 = FullMath.mulDiv(shares, amount0, supply);
        out1 = FullMath.mulDiv(shares, amount1, supply);
    }

    // ------------------------------------------------------------------------------------------------- fee

    /// @notice True when `fee` is at most `capBps` of `gain` (both in the same unit). Exact, with no overflow.
    function feeWithinCap(uint256 fee, uint256 gain, uint256 capBps) internal pure returns (bool) {
        return fee <= FullMath.mulDiv(gain, capBps, BPS);
    }
}
