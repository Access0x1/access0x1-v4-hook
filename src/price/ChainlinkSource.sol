// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IReferencePrice, ISources} from "../interfaces/IReferencePrice.sol";

/// @notice The part of a Chainlink aggregator this source reads.
interface IAggregator {
    function decimals() external view returns (uint8);
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}

interface IDecimals {
    function decimals() external view returns (uint8);
}

/// @title ChainlinkSource
/// @notice The default price source (the written design plan, parts C and D): every coin has one
///         Chainlink USD feed, and the price of a pair is one feed over the other. ADD-ONLY: a coin's feed can
///         never be changed or removed, and an added coin counts only after a public wait.
/// @dev It reads Chainlink Data Feeds (through their proxies) and nothing else. A coin's "feed" may also be a
///      PriceRelay, which has the same interface and is itself written only by Chainlink (a CRE workflow or a
///      CCIP mirror of a Data Feed), for chains that have no feed of their own.
///      It answers "no price" (a zero) instead of reverting wherever it can; the hook also treats a revert as
///      no price. The time it reports is the OLDER of the two feeds: the hook compares it with the pool's maxAge.
///      Each feed also has its OWN age limit, fixed when the coin is added (feeds beat at different rhythms: a pool's maxAge
///      has to fit the slow one, so on its own it would let the fast one go stale). A feed older than its limit is no price
///      (time 0), whatever age the pool allows; the pool's maxAge stays the outer limit.
///      It moves no money and holds none. The owner (a Safe) can only add.
contract ChainlinkSource is IReferencePrice, ISources {
    struct Feed {
        IAggregator aggregator;
        uint8 feedDecimals;
        uint8 tokenDecimals;
        uint40 activeAt; // when the coin starts to count (added + wait)
        uint32 ageLimit; // the oldest this feed's answer may be, in seconds; fixed with the feed, never changed
    }

    /// @notice The only account that may add a coin. It can do nothing else.
    address public immutable owner;
    /// @notice The public wait between adding a coin and the coin counting (testnet short, mainnet 24 hours).
    uint256 public immutable wait;
    /// @notice The chain's sequencer-uptime feed, or zero where Chainlink publishes none.
    IAggregator public immutable sequencer;
    /// @notice After the sequencer comes back, prices wait this long.
    uint256 public constant SEQUENCER_GRACE = 1 hours;

    mapping(Currency => Feed) public feeds;

    event CoinAdded(Currency indexed coin, address aggregator, uint256 ageLimit, uint256 activeAt);

    error NotOwner();
    error AlreadyAdded();
    error BadFeed();
    error BadWait();
    error BadAgeLimit();

    /// @dev A coin's start time is kept as a uint40: a wait above 2^32 seconds (136 years) is refused so that start
    ///      can never wrap into the past (the clock plus 2^32 fits 40 bits for some 34,000 years); a zero owner is refused because nobody could ever add a coin.
    constructor(address owner_, uint256 wait_, IAggregator sequencer_) {
        if (owner_ == address(0)) revert NotOwner();
        if (wait_ > type(uint32).max) revert BadWait();
        owner = owner_;
        wait = wait_;
        sequencer = sequencer_;
    }

    /// @notice ADD COIN: the feed must answer right now with a positive price and sane decimals. `ageLimit` is the oldest
    ///         its answer may be (the feed's heartbeat and a margin); it counts with the feed, after the same wait, and like
    ///         the feed it can never be changed. Zero is refused.
    function addCoin(Currency coin, IAggregator aggregator, uint32 ageLimit) external {
        if (msg.sender != owner) revert NotOwner();
        if (address(feeds[coin].aggregator) != address(0)) revert AlreadyAdded();
        if (ageLimit == 0) revert BadAgeLimit();
        uint8 feedDecimals = aggregator.decimals();
        uint8 tokenDecimals = coin.isAddressZero() ? 18 : IDecimals(Currency.unwrap(coin)).decimals();
        (uint80 roundId, int256 answer,, uint256 updatedAt,) = aggregator.latestRoundData();
        if (
            roundId == 0 || answer <= 0 || updatedAt == 0 || updatedAt > block.timestamp || feedDecimals > 18
                || tokenDecimals > 36
        ) {
            revert BadFeed();
        }
        uint40 activeAt = uint40(block.timestamp + wait);
        feeds[coin] = Feed(aggregator, feedDecimals, tokenDecimals, activeAt, ageLimit);
        emit CoinAdded(coin, address(aggregator), ageLimit, activeAt);
    }

    /// @notice This source vouches only for itself: a hook built with it as its list accepts it and nothing else.
    function isApproved(address source) external view returns (bool) {
        return source == address(this);
    }

    /// @inheritdoc IReferencePrice
    function price(Currency currency0, Currency currency1) external view returns (uint160, uint256) {
        Feed memory f0 = feeds[currency0];
        Feed memory f1 = feeds[currency1];
        if (f0.activeAt == 0 || f1.activeAt == 0) return (0, 0);
        if (block.timestamp < f0.activeAt || block.timestamp < f1.activeAt) return (0, 0);
        if (!_sequencerUp()) return (0, 0);
        (uint80 round0, int256 usd0,, uint256 at0,) = f0.aggregator.latestRoundData();
        (uint80 round1, int256 usd1,, uint256 at1,) = f1.aggregator.latestRoundData();
        // an unanswered round or a non-positive answer is no price (answeredInRound is deprecated and not read)
        if (round0 == 0 || round1 == 0 || usd0 <= 0 || usd1 <= 0) return (0, 0);
        // each feed against its own limit: one older than its limit is no price, however long the pool's maxAge
        if (_tooOld(at0, f0.ageLimit) || _tooOld(at1, f1.ageLimit)) return (0, 0);

        // raw token1 per raw token0 = (usd0 / 10^feed0) / (usd1 / 10^feed1) x 10^token1 / 10^token0
        uint256 numerator = uint256(usd0) * 10 ** (uint256(f1.feedDecimals) + f1.tokenDecimals);
        uint256 denominator = uint256(usd1) * 10 ** (uint256(f0.feedDecimals) + f0.tokenDecimals);
        // sqrtPriceX96 = sqrt(price) x 2^96 = sqrt(price x 2^192); a pair too far apart for this has no price
        if (numerator / denominator >= 2 ** 63) return (0, 0);
        uint256 sqrtPriceX96 = Math.sqrt(FullMath.mulDiv(numerator, 2 ** 192, denominator));
        return (uint160(sqrtPriceX96), at0 < at1 ? at0 : at1);
    }

    /// @dev A feed's answer is unusable when it is older than the feed's own limit, or stamped after this block: the pair's
    ///      reported time is the OLDER of the two, so one feed stamped in the future would otherwise hide behind the other.
    function _tooOld(uint256 updatedAt, uint256 limit) private view returns (bool) {
        return updatedAt > block.timestamp || block.timestamp - updatedAt > limit;
    }

    function _sequencerUp() private view returns (bool) {
        if (address(sequencer) == address(0)) return true;
        // answer 0 = up; startedAt = when the status last changed (0 or a future time = the feed is not ready)
        (, int256 down, uint256 startedAt,,) = sequencer.latestRoundData();
        if (down != 0 || startedAt == 0 || startedAt > block.timestamp) return false;
        return block.timestamp - startedAt > SEQUENCER_GRACE;
    }
}
