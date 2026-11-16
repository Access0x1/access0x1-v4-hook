// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IReferencePrice, ISources} from "../../src/interfaces/IReferencePrice.sol";

/// A source whose answer the test sets. It stands in for a Chainlink-backed source.
contract SettablePrice is IReferencePrice {
    uint160 public sqrtPriceX96;
    uint256 public updatedAt;

    function set(uint160 sqrtPriceX96_, uint256 updatedAt_) external {
        sqrtPriceX96 = sqrtPriceX96_;
        updatedAt = updatedAt_;
    }

    function price(Currency, Currency) external view returns (uint160, uint256) {
        return (sqrtPriceX96, updatedAt);
    }
}

/// A source that works until the test breaks it: it can then revert or burn all the gas it is given.
contract FlakyPrice is IReferencePrice {
    uint160 public sqrtPriceX96;
    uint256 public updatedAt;
    uint256 public mode; // 0 answers, 1 reverts, 2 burns gas

    function set(uint160 sqrtPriceX96_, uint256 updatedAt_) external {
        sqrtPriceX96 = sqrtPriceX96_;
        updatedAt = updatedAt_;
    }

    function breakIt(uint256 mode_) external {
        mode = mode_;
    }

    function price(Currency, Currency) external view returns (uint160, uint256) {
        if (mode == 1) revert("dead feed");
        if (mode == 2) {
            uint256 i;
            while (true) i++;
        }
        return (sqrtPriceX96, updatedAt);
    }
}

contract RevertingPrice {
    function price(Currency, Currency) external pure returns (uint160, uint256) {
        revert("dead feed");
    }
}

contract GasBurningPrice {
    function price(Currency, Currency) external pure returns (uint160, uint256) {
        uint256 i;
        while (true) i++;
        return (0, i);
    }
}

/// Answers with one word, three words, or a first word too big for a uint160.
contract MalformedPrice {
    uint256 public mode;
    uint256 public stamp;

    constructor(uint256 mode_, uint256 stamp_) {
        mode = mode_;
        stamp = stamp_;
    }

    fallback() external {
        uint256 m = mode;
        uint256 s = stamp;
        assembly {
            switch m
            case 1 {
                mstore(0, shl(96, 1))
                return(0, 32)
            }
            case 3 {
                mstore(0, shl(96, 1))
                mstore(32, s)
                mstore(64, 7)
                return(0, 96)
            }
            default {
                mstore(0, add(shl(96, 1), shl(200, 1)))
                mstore(32, s)
                return(0, 64)
            }
        }
    }
}

/// The approved list, as a plain add-only mapping for the tests.
contract ApprovedSources is ISources {
    mapping(address => bool) public isApproved;

    function approve(address source) external {
        isApproved[source] = true;
    }
}
