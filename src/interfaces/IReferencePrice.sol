// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";

/// @title IReferencePrice
/// @notice The price a hook values a pool at: Chainlink, through ChainlinkReferencePrice. The hook never uses the pool's
///         own price or any average of it: a flash loan or a run of swaps moves both.
/// @dev Keyed by the currency pair, not by the pool id. A pool id depends on the hook's address, and the hook's
///      address depends on its constructor arguments, which include this contract. Keying by the pair breaks that
///      circle, and every pool of the pair, whatever its fee or tick spacing, shares one reference.
interface IReferencePrice {
    /// @notice What: the reference for the pair, as a sqrtPriceX96 in the pair's currency order, and when it was set.
    /// @dev Why: it is the only price the hook centres, values and charges at. The hook treats a zero price, a future or
    ///      too old timestamp, a revert or a malformed answer as "no price": swaps and exits go through, and nothing that
    ///      values money runs until the price is live again.
    /// @param currency0 the lower currency of the pair (the order a PoolKey uses)
    /// @param currency1 the higher currency of the pair
    /// @return sqrtPriceX96 0 when the pair has no price.
    /// @return updatedAt the timestamp of that reference.
    function referencePrice(Currency currency0, Currency currency1)
        external
        view
        returns (uint160 sqrtPriceX96, uint256 updatedAt);
}
