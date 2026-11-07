// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {IReferencePrice} from "./interfaces/IReferencePrice.sol";
import {ExactRead} from "./ExactRead.sol";

/// @notice The read side of a Chainlink price feed (AggregatorV3Interface).
interface IChainlinkFeed {
    function decimals() external view returns (uint8);
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}

/// @title ChainlinkReferencePrice
/// @notice Every token's dollar price from Chainlink, and from those any pair's price as the sqrtPriceX96 a Uniswap v4
///         pool of that pair uses. A token is priced by its own USD feed, or by its ETH feed times the chain's ETH/USD
///         feed. Once two tokens are added, every pool of the pair is priced: nothing is set up per pair.
/// @dev Tokens are given at birth or added by the owner, once each, through the same checks: on a mainnet the owner is a
///      Safe, and the list it starts with needs no transaction of its own. A token's feed can never be changed or
///      removed, so a pool always reads
///      the feeds it opened with. The time reported is the oldest of the feeds used, and an answer dated after the
///      current block is no price at all (a feed never dates a round ahead of the chain). Every feed is read through
///      `ExactRead`: only an answer of exactly the five words of `latestRoundData` is used, and a feed that reverts, runs
///      out of gas, or answers any other size is no price. On a rollup, an optional sequencer
///      uptime feed makes every price stale while the sequencer is down and for GRACE seconds after it comes back. The
///      hook decides what is too old (each pool's maxAge); this contract reports when each answer was made, and never
///      reverts on any answer a feed gives.
contract ChainlinkReferencePrice is IReferencePrice {
    /// @notice How long after the sequencer comes back every price stays stale, so feeds can catch up first.
    uint256 public constant GRACE = 3600;
    /// @dev Dollar prices are carried with 18 decimals and must stay under 2^128 (any real token's does).
    uint256 internal constant LIMIT = 1 << 128;

    struct Feed {
        IChainlinkFeed feed; // the token in USD, or in ETH when `inEth`
        bool inEth;
        uint8 decimals; // the token's own decimals
    }

    /// @notice Who may add tokens. It cannot change a token once added.
    address public immutable owner;
    /// @notice The rollup's sequencer uptime feed (0 = not a rollup, or no feed).
    IChainlinkFeed public immutable sequencer;
    /// @notice The chain's ETH/USD feed, used for tokens priced in ETH (0 = none on this chain).
    IChainlinkFeed public immutable ethUsd;

    mapping(Currency => Feed) public feeds;

    event TokenAdded(Currency indexed token, address feed, bool inEth, uint8 decimals);

    error NotOwner();
    error TokenExists();
    error BadToken();

    /// @param tokens, feeds_, inEth The tokens priced from the first block, as `addTokens` takes them (may be empty).
    constructor(
        address owner_,
        IChainlinkFeed sequencer_,
        IChainlinkFeed ethUsd_,
        Currency[] memory tokens,
        IChainlinkFeed[] memory feeds_,
        bool[] memory inEth
    ) {
        if (owner_ == address(0)) revert NotOwner();
        owner = owner_;
        sequencer = sequencer_;
        ethUsd = ethUsd_;
        if (tokens.length != feeds_.length || tokens.length != inEth.length) revert BadToken();
        // An immutable cannot be read during construction, so the ETH/USD feed is handed to each check.
        for (uint256 i; i < tokens.length; i++) {
            _add(tokens[i], feeds_[i], inEth[i], ethUsd_);
        }
    }

    /// @notice What: add tokens and their feeds, for ever, in one call. Each token's decimals are read from the token
    ///         (native ETH, the zero address, has 18).
    function addTokens(Currency[] calldata tokens, IChainlinkFeed[] calldata feeds_, bool[] calldata inEth) external {
        if (msg.sender != owner) revert NotOwner();
        if (tokens.length != feeds_.length || tokens.length != inEth.length) revert BadToken();
        for (uint256 i; i < tokens.length; i++) {
            _add(tokens[i], feeds_[i], inEth[i], ethUsd);
        }
    }

    /// @dev Called once per token from the constructor's list or the owner's batch; any bad token reverts the whole list,
    ///      so a partial list is never added. The reads of the feed's and token's decimals are the check that the
    ///      addresses are what they say. `eth` is the ETH/USD feed, passed in because the constructor cannot read it.
    function _add(Currency token, IChainlinkFeed feed, bool inEth, IChainlinkFeed eth) internal {
        // forge-lint: disable-next-line(require-revert-in-loop)
        if (address(feeds[token].feed) != address(0)) revert TokenExists();
        // forge-lint: disable-next-line(calls-loop)
        if (address(feed) == address(0) || feed.decimals() > 18 || (inEth && address(eth) == address(0))) {
            // forge-lint: disable-next-line(require-revert-in-loop)
            revert BadToken();
        }
        // forge-lint: disable-next-line(calls-loop)
        uint8 dec = token.isAddressZero() ? 18 : IERC20Metadata(Currency.unwrap(token)).decimals();
        // forge-lint: disable-next-line(require-revert-in-loop)
        if (dec > 18) revert BadToken();
        feeds[token] = Feed(feed, inEth, dec);
        emit TokenAdded(token, address(feed), inEth, dec);
    }

    /// @inheritdoc IReferencePrice
    /// @dev Raw token1 per raw token0 = usd0 / usd1 * 10^(d1 - d0). An unknown token, a non-positive or absurd answer,
    ///      a down sequencer, or a price outside what a pool can hold answers (0, 0): no price.
    function referencePrice(Currency c0, Currency c1) external view returns (uint160 sqrtPriceX96, uint256 updatedAt) {
        Feed memory f0 = feeds[c0];
        Feed memory f1 = feeds[c1];
        if (address(f0.feed) == address(0) || address(f1.feed) == address(0) || !_sequencerUp()) return (0, 0);
        (uint256 u0, uint256 t0) = _usd(f0);
        (uint256 u1, uint256 t1) = _usd(f1);
        if (u0 == 0 || u1 == 0) return (0, 0);
        bool up = f1.decimals >= f0.decimals;
        uint256 x = _priceX128(u0, u1, up, up ? f1.decimals - f0.decimals : f0.decimals - f1.decimals);
        uint256 root = Math.sqrt(x) << 32; // sqrt(price * 2^128) * 2^32 = sqrt(price) * 2^96
        if (root < TickMath.MIN_SQRT_PRICE || root >= TickMath.MAX_SQRT_PRICE) return (0, 0);
        // Inside the pool's sqrt price bounds, so it fits uint160.
        // forge-lint: disable-next-line(unsafe-typecast)
        sqrtPriceX96 = uint160(root);
        updatedAt = t0 < t1 ? t0 : t1;
    }

    /// @dev One whole token in USD with 18 decimals and the time of the oldest feed used, or 0 when no answer is usable.
    function _usd(Feed memory f) internal view returns (uint256 usd, uint256 updatedAt) {
        (usd, updatedAt) = _read(f.feed);
        if (usd == 0 || !f.inEth) return (usd, updatedAt);
        (uint256 eth, uint256 ethAt) = _read(ethUsd);
        if (eth == 0) return (0, 0);
        // Both are below 2^128, so the product fits before the division.
        usd = FullMath.mulDiv(usd, eth, 1e18);
        if (usd == 0 || usd >= LIMIT) return (0, 0);
        if (ethAt < updatedAt) updatedAt = ethAt;
    }

    /// @dev One `latestRoundData` read of `feed`, taken only at its exact size (five words), whatever the feed does. The
    ///      words are decoded as plain numbers, so no value in them can make the decode revert.
    function _round(IChainlinkFeed feed)
        internal
        view
        returns (bool ok, int256 answer, uint256 startedAt, uint256 updatedAt)
    {
        bytes memory ret;
        (ok, ret) = ExactRead.call(address(feed), gasleft(), abi.encodeCall(IChainlinkFeed.latestRoundData, ()), 160);
        if (!ok) return (false, 0, 0, 0);
        (, answer, startedAt, updatedAt,) = abi.decode(ret, (uint256, int256, uint256, uint256, uint256));
    }

    /// @dev A feed's answer with 18 decimals and its time, or (0, 0) when the feed gives no answer, the answer is not
    ///      positive or not below 2^128 once scaled, or its time is after this block.
    function _read(IChainlinkFeed feed) internal view returns (uint256 v, uint256 updatedAt) {
        // Only the answer and its time are used; round ids are not needed to judge a price's age.
        (bool ok, int256 a,, uint256 t) = _round(feed);
        // A round dated ahead of the chain cannot be real: it must not be hidden by an honest feed's newer-looking age.
        if (!ok || t > block.timestamp) return (0, 0);
        // LIMIT is 2^128, which an int256 holds exactly.
        // forge-lint: disable-next-line(unsafe-typecast)
        if (a <= 0 || a >= int256(LIMIT)) return (0, 0);
        // Positive and below 2^128 here, and feed decimals are at most 18: the product is below 2^188.
        // forge-lint: disable-next-line(unsafe-typecast)
        v = uint256(a) * 10 ** (18 - feed.decimals());
        if (v >= LIMIT) return (0, 0);
        updatedAt = t;
    }

    /// @dev a0 / a1 * 10^(+-d) * 2^128, or 0 when it would not fit (no pool price is that large). Every product below
    ///      is checked to fit before it is taken; 10^18 * 2^128 < 2^188.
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
        (bool ok, int256 down, uint256 since,) = _round(sequencer);
        return ok && down == 0 && since != 0 && since < block.timestamp && block.timestamp - since > GRACE;
    }
}
