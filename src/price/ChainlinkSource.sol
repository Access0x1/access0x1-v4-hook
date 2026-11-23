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
///      It moves no money and holds none. The owner (a Safe) can only add.
contract ChainlinkSource is IReferencePrice, ISources {
    struct Feed {
        IAggregator aggregator;
        uint8 feedDecimals;
        uint8 tokenDecimals;
        uint64 activeAt; // when the coin starts to count (added + wait)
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

    event CoinAdded(Currency indexed coin, address aggregator, uint256 activeAt);

    error NotOwner();
    error AlreadyAdded();
    error BadFeed();
    error BadWait();

    /// @dev A coin's start time is kept as a uint64: a wait above 2^32 seconds (136 years) is refused so that start
    ///      can never wrap into the past; a zero owner is refused because nobody could ever add a coin.
    constructor(address owner_, uint256 wait_, IAggregator sequencer_) {
        if (owner_ == address(0)) revert NotOwner();
        if (wait_ > type(uint32).max) revert BadWait();
        owner = owner_;
        wait = wait_;
        sequencer = sequencer_;
    }

    /// @notice ADD COIN: the feed must answer right now with a positive price and sane decimals.
    function addCoin(Currency coin, IAggregator aggregator) external {
        if (msg.sender != owner) revert NotOwner();
        if (address(feeds[coin].aggregator) != address(0)) revert AlreadyAdded();
        uint8 feedDecimals = aggregator.decimals();
        uint8 tokenDecimals = coin.isAddressZero() ? 18 : IDecimals(Currency.unwrap(coin)).decimals();
        (uint80 roundId, int256 answer,, uint256 updatedAt,) = aggregator.latestRoundData();
        if (
            roundId == 0 || answer <= 0 || updatedAt == 0 || updatedAt > block.timestamp || feedDecimals > 18
                || tokenDecimals > 36
        ) {
            revert BadFeed();
        }
        uint64 activeAt = uint64(block.timestamp + wait);
        feeds[coin] = Feed(aggregator, feedDecimals, tokenDecimals, activeAt);
        emit CoinAdded(coin, address(aggregator), activeAt);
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

        // raw token1 per raw token0 = (usd0 / 10^feed0) / (usd1 / 10^feed1) x 10^token1 / 10^token0
        uint256 numerator = uint256(usd0) * 10 ** (uint256(f1.feedDecimals) + f1.tokenDecimals);
        uint256 denominator = uint256(usd1) * 10 ** (uint256(f0.feedDecimals) + f0.tokenDecimals);
        // sqrtPriceX96 = sqrt(price) x 2^96 = sqrt(price x 2^192); a pair too far apart for this has no price
        if (numerator / denominator >= 2 ** 63) return (0, 0);
        uint256 sqrtPriceX96 = Math.sqrt(FullMath.mulDiv(numerator, 2 ** 192, denominator));
        return (uint160(sqrtPriceX96), at0 < at1 ? at0 : at1);
    }

    function _sequencerUp() private view returns (bool) {
        if (address(sequencer) == address(0)) return true;
        // answer 0 = up; startedAt = when the status last changed (0 or a future time = the feed is not ready)
        (, int256 down, uint256 startedAt,,) = sequencer.latestRoundData();
        if (down != 0 || startedAt == 0 || startedAt > block.timestamp) return false;
        return block.timestamp - startedAt > SEQUENCER_GRACE;
    }
}
