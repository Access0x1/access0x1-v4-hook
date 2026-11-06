// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

/// @title IAccess0x1Book
/// @notice The order calls of Access0x1V4Hook. The hook has no function of these names: its fallback hands any call it
///         does not know to the library of its mode, which reads which one it is from the call's own data, so these
///         selectors work on the hook's address while the hook stays under the contract size limit. A call of the other
///         mode, or of anything else, reverts.
interface IAccess0x1Book {
    // ── CoW mode (0x2888, Access0x1CoW) ─────────────────────────────────────────────────────

    /// @notice Close a waiting order (`sell`, anyone, from its expiry block) or take it back (its owner, at any time).
    function order(PoolKey calldata key, uint256 orderId, bool sell) external;

    // ── routed mode (0x28C0, Access0x1Limits) ───────────────────────────────────────────────

    /// @notice Place a limit order in the one-tick bucket [tickLower, tickLower + tickSpacing): `zeroForOne` sells
    ///         currency0 for currency1 (the bucket must lie wholly above the price), otherwise currency1 for currency0
    ///         (wholly below). Pays at most `amount` of the currency it sells (approve the hook for an ERC-20; send native
    ///         ETH with the call, the rest is refunded). The order is filled when a swap carries the price past the whole
    ///         bucket; until then it is liquidity in the pool and earns its fees.
    ///         A bucket holds at most an eighth of the most liquidity the pool's tick spacing allows on a tick, so orders
    ///         never fill a tick the fund needs. An order more than its bucket has room for fills that bucket and goes on
    ///         into the next ones away from the price, each at a better price for the order, up to four buckets; each
    ///         part is an order of its own (a LimitPlaced each), cancelled and taken bucket by bucket. Reverts TooLarge
    ///         when four buckets cannot hold it or it would run past the usable ticks, TooSmall when nothing is placed.
    function place(PoolKey calldata key, int24 tickLower, bool zeroForOne, uint256 amount) external payable;

    /// @notice Take back the caller's order in the bucket's open epoch, as it stands: what is unsold and what is sold.
    ///         Its share of the fees the epoch has earned stays with the epoch, except for the last order out. An order
    ///         whose fill was skipped (FillSkipped) is still in its open epoch and can always be taken back this way.
    function cancel(PoolKey calldata key, int24 tickLower, bool zeroForOne) external;

    /// @notice Take the caller's share of a filled epoch: the proceeds and the fees it earned.
    function take(PoolKey calldata key, int24 tickLower, bool zeroForOne, uint64 epoch) external;
}
