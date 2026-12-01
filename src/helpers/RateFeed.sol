// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IChainlinkFeed} from "./StockGate.sol";

/// @title RateFeed: a dollar price for a yield coin, built from two Chainlink feeds and nothing else
/// @notice answer = (coin per unit of the base, from Chainlink's exchange-rate feed) x (the base in dollars, from Chainlink's
///         dollar feed), in the dollar feed's decimals. Built for syrupUSDG on Robinhood Chain: Chainlink's "syrupUSDG / USDG
///         Exchange Rate" times the gate's own USDG / USD feed.
/// @dev Why it is there, for Uniswap: StockGate prices every coin it lets in by Chainlink. syrupUSDG has no dollar feed of its
///      own, so without this it cannot be listed, and its holders cannot bring it into Uniswap through StockLend's `lendWith`
///      (swapped to USDG through the syrupUSDG/USDG v4 pool, then lent into Mandate pools). Money flows into Uniswap, never
///      out of it: no part of Mandate deposits into Maple.
///
///      Time is Chainlink's: a round's `updatedAt` is the OLDER of the two feeds' times, so a stale rate or a stale dollar
///      price both read as stale to the gate's print limit. Round ids are the rate feed's; a past round is that round's rate
///      times the dollar feed's latest answer, so the gate's jump guard watches the rate (the dollar side has its own guard
///      where the gate prices USDG itself). No owner, nothing settable: both feeds are fixed at deployment.
contract RateFeed is IChainlinkFeed {
    IChainlinkFeed public immutable rate;
    IChainlinkFeed public immutable dollar;
    uint8 public immutable rateDecimals;
    uint8 public immutable override decimals;
    string public description;

    error BadFeed();

    constructor(IChainlinkFeed rate_, IChainlinkFeed dollar_, string memory description_) {
        if (address(rate_).code.length == 0 || address(dollar_).code.length == 0) revert BadFeed();
        uint8 rd = rate_.decimals();
        uint8 dd = dollar_.decimals();
        if (rd > 36 || dd > 36) revert BadFeed();
        rate = rate_;
        dollar = dollar_;
        rateDecimals = rd;
        decimals = dd;
        description = description_;
    }

    function latestRoundData()
        external
        view
        override
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)
    {
        int256 r;
        uint256 rAt;
        (roundId, r, startedAt, rAt, answeredInRound) = rate.latestRoundData();
        (answer, updatedAt) = _times(r, rAt);
    }

    function getRoundData(uint80 roundId)
        external
        view
        override
        returns (uint80, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)
    {
        int256 r;
        uint256 rAt;
        (, r, startedAt, rAt, answeredInRound) = rate.getRoundData(roundId);
        (answer, updatedAt) = _times(r, rAt);
        return (roundId, answer, startedAt, updatedAt, answeredInRound);
    }

    /// @dev rate x dollar, scaled from the rate's decimals away; 0 when either answer is not positive or the product does not
    ///      fit an int256 (the gate reads 0 as no price). The time is the older of the two; 0 when either is 0.
    function _times(int256 r, uint256 rAt) private view returns (int256 answer, uint256 at) {
        (, int256 d,, uint256 dAt,) = dollar.latestRoundData();
        if (r <= 0 || d <= 0 || rAt == 0 || dAt == 0) return (0, 0);
        uint256 q = (uint256(r) * uint256(d)) / 10 ** rateDecimals;
        if (q > uint256(type(int256).max)) return (0, 0); // too large to be a price: no price, never a wrapped answer
        answer = int256(q);
        at = rAt < dAt ? rAt : dAt;
    }
}
