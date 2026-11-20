// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";

/// @title FeeSplit
/// @notice The optional split of a released curator fee (02 section 5, M4). Pure: it checks a list and divides an
///         amount. The listed recipients' shares add up to at most 100% of the fee, and the curator keeps the rest,
///         so a split never makes the fee bigger. Every division rounds down and what rounding leaves is the curator's.
library FeeSplit {
    /// @notice The most recipients a pool may name besides its curator.
    uint256 internal constant MAX_RECIPIENTS = 8;
    /// @notice The largest slice of the swap fees a pool may give its share list (M11): 3,000 bps, 30%.
    uint16 internal constant MAX_SHARE_BPS = 3_000;
    /// @notice 100% in basis points.
    uint256 internal constant WHOLE = 10_000;

    /// @notice Whether a list is allowed: the same length, at most eight, no zero address, no recipient that is
    ///         `hook` itself (shares sent there would never be released), every share above zero, a total of
    ///         at most 10,000. An empty list is allowed: the curator then gets the whole fee.
    function valid(address[] memory to, uint16[] memory bps, address hook) internal pure returns (bool) {
        if (to.length != bps.length || to.length > MAX_RECIPIENTS) return false;
        uint256 total = 0;
        for (uint256 i; i < to.length; ++i) {
            if (to[i] == address(0) || to[i] == hook || bps[i] == 0) return false;
            total += bps[i];
        }
        return total <= WHOLE;
    }

    /// @notice Divides `amount` by the list. `parts[i]` goes to recipient i, `rest` to the curator;
    ///         the parts and the rest always add up to `amount`.
    function divide(uint256 amount, uint16[] memory bps) internal pure returns (uint256[] memory parts, uint256 rest) {
        parts = new uint256[](bps.length);
        rest = amount;
        for (uint256 i; i < bps.length; ++i) {
            parts[i] = FullMath.mulDiv(amount, bps[i], WHOLE);
            rest -= parts[i];
        }
    }
}
