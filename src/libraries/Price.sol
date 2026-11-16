// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {IReferencePrice} from "../interfaces/IReferencePrice.sol";

/// @title Price
/// @notice Reads a pool's price source and decides "live" or "no price" (08, part C). It never reverts:
///         a source that reverts, lies about the shape of its answer or burns gas simply has no price.
library Price {
    /// @notice The gas a price source may use. A source that needs more has no price.
    uint256 internal constant READ_GAS = 150_000;
    /// @notice The oldest a price may ever be allowed to be: 3 days (02 section 2).
    uint256 internal constant MAX_PRICE_AGE = 259_200;

    /// @notice Asks `source` for the price of the pair.
    /// @return live false for: a revert, an answer that is not exactly two words, a price of zero or outside
    ///         v4's price range, a price from the future, a price older than `maxAge`.
    /// @return sqrtPriceX96 the price when live, else 0
    function read(address source, Currency currency0, Currency currency1, uint256 maxAge)
        internal
        view
        returns (bool live, uint160 sqrtPriceX96)
    {
        bytes memory ask = abi.encodeCall(IReferencePrice.price, (currency0, currency1));
        bool ok;
        uint256 size;
        uint256 answer;
        uint256 updatedAt;
        uint256 gasCap = READ_GAS;
        assembly ("memory-safe") {
            // the answer is copied into two words of scratch space only: a huge answer cannot cost memory
            ok := staticcall(gasCap, source, add(ask, 0x20), mload(ask), 0x00, 0x40)
            size := returndatasize()
            answer := mload(0x00)
            updatedAt := mload(0x20)
        }
        if (!ok || size != 64) return (false, 0);
        if (answer < TickMath.MIN_SQRT_PRICE || answer >= TickMath.MAX_SQRT_PRICE) return (false, 0);
        if (updatedAt > block.timestamp || block.timestamp - updatedAt > maxAge) return (false, 0);
        return (true, uint160(answer));
    }
}
