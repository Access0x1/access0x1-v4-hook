// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";

/// @title IReferencePrice
/// @notice The one question the hook asks about prices (pseudocode/08-PRICE-AND-GROWTH.md, part C).
///         A source answers from Chainlink; the hook never learns which feed or which kind of feed.
interface IReferencePrice {
    /// @return sqrtPriceX96 the price of currency0 in currency1 as a Q64.96 square root (0 means no price)
    /// @return updatedAt when that price was set
    function price(Currency currency0, Currency currency1)
        external
        view
        returns (uint160 sqrtPriceX96, uint256 updatedAt);
}

/// @title ISources
/// @notice The add-only list of price sources a pool may name when it opens.
interface ISources {
    function isApproved(address source) external view returns (bool);
}
