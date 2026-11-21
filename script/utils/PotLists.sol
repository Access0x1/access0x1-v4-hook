// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Store} from "../../src/libraries/Store.sol";

interface IUsdFeed {
    function decimals() external view returns (uint8);
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}

interface ICoinDecimals {
    function decimals() external view returns (uint8);
}

/// @title PotLists
/// @notice The pot of plan 08 part R (src/helpers/HumanRebate.sol) in a kit's pool lists, for script/MainnetKit.s.sol and
///         script/RobinhoodChain.s.sol alike. Pool lists are fixed when a pool opens, so the pot is named there or never:
///         - both lists (the curator-fee split and the swap-fee share) carry the same names and weights;
///         - every owner wallet of the private split file at 9/10 of its file weight, then the pot at 1,000 of 10,000;
///         - the weights sum to exactly 10,000, so the curator keeps nothing beside the lists.
///         The pot's daily cap per caller is 5 dollars' worth of each coin, in that coin's own units, from its Chainlink feed
///         at the moment the pool opens (the pot itself never reads a price).
library PotLists {
    /// @notice The pot's weight on each list: a tenth of what the lists pay.
    uint16 internal constant POT_BPS = 1000;
    /// @notice The hook names at most eight wallets on a list; the pot is the eighth.
    uint256 internal constant MAX_OWNERS = 7;
    /// @notice What one caller may be paid back in a day, in dollars' worth of each coin.
    uint256 internal constant DAILY_DOLLARS = 5;

    /// @notice One list: the owner wallets at 9/10 of their file weights, then the pot. A file weight must be a multiple
    ///         of 10 basis points, so 9/10 of it is exact and the list sums to 10,000 with nothing rounded away.
    function build(address[] memory owners, uint256[] memory fileBps, address pot)
        internal
        pure
        returns (address[] memory to, uint16[] memory bps)
    {
        require(owners.length != 0 && owners.length <= MAX_OWNERS, "1 to 7 owner wallets: the pot is the eighth name");
        require(owners.length == fileBps.length, "as many weights as wallets");
        require(pot != address(0), "no pot");
        to = new address[](owners.length + 1);
        bps = new uint16[](owners.length + 1);
        uint256 file;
        uint256 total;
        for (uint256 i; i < owners.length; ++i) {
            require(fileBps[i] != 0 && fileBps[i] <= 10_000 && fileBps[i] % 10 == 0, "a weight of 10 to 10,000 bps, in tens");
            require(owners[i] != pot, "the pot is not an owner wallet");
            to[i] = owners[i];
            bps[i] = uint16(fileBps[i] * 9 / 10);
            file += fileBps[i];
            total += bps[i];
        }
        require(file == 10_000, "the split file must sum to 10,000 basis points");
        to[owners.length] = pot;
        bps[owners.length] = POT_BPS;
        total += POT_BPS;
        require(total == 10_000, "the lists must sum to 10,000 basis points");
    }

    /// @notice Read back one list from the hook, against the file it was built from: the same wallets in the same order,
    ///         each owner at exactly 9/10 of its file weight, the pot last at exactly 1,000.
    function check(Store.Split memory got, address[] memory owners, uint256[] memory fileBps, address pot) internal pure {
        require(got.to.length == owners.length + 1 && got.bps.length == got.to.length, "the list's length");
        for (uint256 i; i < owners.length; ++i) {
            require(got.to[i] == owners[i], "an owner wallet moved");
            require(uint256(got.bps[i]) * 10 == fileBps[i] * 9, "an owner is not at 9/10 of its file weight");
        }
        require(got.to[owners.length] == pot, "the pot is not the last name");
        require(got.bps[owners.length] == 1000, "the pot is not at 1,000 of 10,000");
    }

    /// @notice 5 dollars' worth of `coin` (address(0) = the chain's native coin, 18 decimals) at its feed's last answer,
    ///         refused when the answer is not positive or older than `maxAge`.
    function dailyCap(address coin, address feed, uint256 maxAge) internal view returns (uint112) {
        (, int256 answer,, uint256 updatedAt,) = IUsdFeed(feed).latestRoundData();
        require(answer > 0 && updatedAt + maxAge >= block.timestamp, "the coin's feed is stale");
        uint256 coinDecimals = coin == address(0) ? 18 : ICoinDecimals(coin).decimals();
        uint256 cap = DAILY_DOLLARS * 10 ** coinDecimals * 10 ** IUsdFeed(feed).decimals() / uint256(answer);
        require(cap != 0 && cap <= type(uint112).max, "the cap does not fit");
        return uint112(cap);
    }
}
