// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {IReferencePrice} from "src/interfaces/IReferencePrice.sol";

/// @notice A price source for tests. By default it answers tick 0, updated this very second (a live feed). `set` fixes
///         the price and the time it was made; time 0 means "now", whatever the test's clock says.
contract MockReference is IReferencePrice {
    uint160 public sqrtP = TickMath.getSqrtPriceAtTick(0);
    uint256 public updatedAt;

    function set(uint160 p, uint256 t) external {
        sqrtP = p;
        updatedAt = t;
    }

    function setTick(int24 tick) external {
        sqrtP = TickMath.getSqrtPriceAtTick(tick);
        updatedAt = 0;
    }

    function referencePrice(Currency, Currency) external view returns (uint160, uint256) {
        return (sqrtP, updatedAt == 0 ? block.timestamp : updatedAt);
    }
}
