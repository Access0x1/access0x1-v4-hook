// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IReferencePrice} from "./interfaces/IReferencePrice.sol";

/// @notice The read side of a Chainlink price feed (AggregatorV3Interface).
interface IChainlinkFeed {
    function decimals() external view returns (uint8);
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}

/// @title ChainlinkReferencePrice
/// @notice A pair's price from two Chainlink feeds that share a quote (for example ETH/USD and USDC/USD), as the
///         sqrtPriceX96 a Uniswap v4 pool of that pair uses, with the older of the two feeds' update times.
/// @dev Pairs are added by the owner, once each: a pair's feeds can never be changed or removed, so a pool that opened
///      on a pair always reads the same feeds. On a rollup, an optional sequencer uptime feed makes every price stale
///      while the sequencer is down and for GRACE seconds after it comes back. The hook decides what is too old
///      (each pool's maxAge); this contract only reports when each answer was made.
contract ChainlinkReferencePrice is IReferencePrice {
    /// @notice How long after the sequencer comes back every price stays stale, so feeds can catch up first.
    uint256 public constant GRACE = 3600;

    struct Pair {
        IChainlinkFeed feed0; // currency0 in the shared quote
        IChainlinkFeed feed1; // currency1 in the shared quote
        uint8 decimals0; // currency0's token decimals
        uint8 decimals1;
    }

    /// @notice Who may add pairs. It cannot change a pair once added.
    address public immutable owner;
    /// @notice The rollup's sequencer uptime feed (0 = not a rollup, or no feed).
    IChainlinkFeed public immutable sequencer;

    mapping(Currency => mapping(Currency => Pair)) public pairs;

    event PairAdded(Currency indexed currency0, Currency indexed currency1, address feed0, address feed1);

    error NotOwner();
    error PairExists();
    error BadPair();

    constructor(address owner_, IChainlinkFeed sequencer_) {
        if (owner_ == address(0)) revert NotOwner();
        owner = owner_;
        sequencer = sequencer_;
    }

    /// @notice What: add a pair's two feeds and token decimals, for ever.
    function addPair(Currency c0, Currency c1, IChainlinkFeed feed0, IChainlinkFeed feed1, uint8 dec0, uint8 dec1)
        external
    {
        if (msg.sender != owner) revert NotOwner();
        if (Currency.unwrap(c0) >= Currency.unwrap(c1) || address(feed0) == address(0) || address(feed1) == address(0))
        {
            revert BadPair();
        }
        if (dec0 > 18 || dec1 > 18 || feed0.decimals() > 18 || feed1.decimals() > 18) revert BadPair();
        Pair storage p = pairs[c0][c1];
        if (address(p.feed0) != address(0)) revert PairExists();
        pairs[c0][c1] = Pair(feed0, feed1, dec0, dec1);
        emit PairAdded(c0, c1, address(feed0), address(feed1));
    }

    /// @inheritdoc IReferencePrice
    /// @dev Raw token1 per raw token0 = (a0 / 10^f0) / (a1 / 10^f1) * 10^(d1 - d0) = a0 / a1 * 10^(e1 - e0), with
    ///      e = feed decimals + token decimals (each at most 18, so |e1 - e0| <= 36). An unknown pair, a non-positive
    ///      answer, a down sequencer, or a price too large or too small for a pool answers (0, 0): no price. It never
    ///      reverts on any answer a feed gives.
    function referencePrice(Currency c0, Currency c1) external view returns (uint160 sqrtPriceX96, uint256 updatedAt) {
        Pair memory p = pairs[c0][c1];
        if (address(p.feed0) == address(0) || !_sequencerUp()) return (0, 0);
        // Only the answer and its time are used; round ids are not needed to judge a price's age.
        // forge-lint: disable-next-line(unused-return)
        (, int256 a0,, uint256 t0,) = p.feed0.latestRoundData();
        // forge-lint: disable-next-line(unused-return)
        (, int256 a1,, uint256 t1,) = p.feed1.latestRoundData();
        if (a0 <= 0 || a1 <= 0) return (0, 0);
        uint256 e0 = uint256(p.feed0.decimals()) + p.decimals0;
        uint256 e1 = uint256(p.feed1.decimals()) + p.decimals1;
        // Both answers are positive here, so the casts are exact.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 x = _priceX128(uint256(a0), uint256(a1), e1 >= e0, e1 >= e0 ? e1 - e0 : e0 - e1);
        uint256 root = Math.sqrt(x) << 32; // sqrt(price * 2^128) * 2^32 = sqrt(price) * 2^96
        if (root < TickMath.MIN_SQRT_PRICE || root >= TickMath.MAX_SQRT_PRICE) return (0, 0);
        // Inside the pool's sqrt price bounds, so it fits uint160.
        // forge-lint: disable-next-line(unsafe-typecast)
        sqrtPriceX96 = uint160(root);
        updatedAt = t0 < t1 ? t0 : t1;
    }

    /// @dev a0 / a1 * 10^(+-d) * 2^128, or 0 when it would not fit (no pool price is that large). Every product below
    ///      is checked to fit before it is taken; 10^36 * 2^128 < 2^248.
    function _priceX128(uint256 a0, uint256 a1, bool up, uint256 d) internal pure returns (uint256) {
        uint256 scale = 10 ** d;
        if (up) {
            if (a0 / a1 >= (uint256(1) << 127) / scale) return 0;
            return FullMath.mulDiv(a0, scale << 128, a1);
        }
        if (a0 / a1 >= uint256(1) << 127) return 0;
        return FullMath.mulDiv(a0, uint256(1) << 128, a1) / scale;
    }

    /// @dev With no sequencer feed, always up. Chainlink's uptime feed answers 0 when up, 1 when down; startedAt is
    ///      when that status began.
    function _sequencerUp() internal view returns (bool) {
        if (address(sequencer) == address(0)) return true;
        // forge-lint: disable-next-line(unused-return)
        (, int256 down, uint256 since,,) = sequencer.latestRoundData();
        return down == 0 && since != 0 && since < block.timestamp && block.timestamp - since > GRACE;
    }
}
