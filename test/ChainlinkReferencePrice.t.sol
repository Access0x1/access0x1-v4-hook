// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";

/// @notice A Chainlink feed whose decimals, answer and times the test sets.
contract FakeFeed {
    uint8 public decimals;
    int256 internal answer;
    uint256 internal startedAt;
    uint256 internal updatedAt;

    constructor(uint8 d) {
        decimals = d;
    }

    function set(int256 a, uint256 started, uint256 updated) external {
        answer = a;
        startedAt = started;
        updatedAt = updated;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, answer, startedAt, updatedAt, 1);
    }
}

/// @notice What must hold for the Chainlink price source, whatever the feeds answer.
contract ChainlinkReferencePriceTest is Test {
    ChainlinkReferencePrice internal price;
    FakeFeed internal usdcUsd; // 8 decimals
    FakeFeed internal ethUsd; // 8 decimals
    Currency internal usdc; // a 6-decimal dollar token
    Currency internal weth; // an 18-decimal ETH token
    Currency internal constant NATIVE = Currency.wrap(address(0));
    address internal owner = makeAddr("owner");

    function setUp() public {
        vm.warp(1_800_000_000);
        usdcUsd = new FakeFeed(8);
        ethUsd = new FakeFeed(8);
        usdcUsd.set(1e8, block.timestamp, block.timestamp);
        ethUsd.set(3000e8, block.timestamp, block.timestamp);
        price = new ChainlinkReferencePrice(
            owner, IChainlinkFeed(address(0)), IChainlinkFeed(address(ethUsd)), _no(), _noFeeds(), _noRoute()
        );
        usdc = Currency.wrap(address(new MockERC20("Dollar", "USD", 6)));
        weth = Currency.wrap(address(new MockERC20("Ether", "ETH", 18)));
        _add(price, usdc, usdcUsd, false);
        _add(price, weth, ethUsd, false);
    }

    function _add(ChainlinkReferencePrice p, Currency token, FakeFeed feed, bool inEth) internal {
        Currency[] memory tokens = new Currency[](1);
        IChainlinkFeed[] memory feeds = new IChainlinkFeed[](1);
        bool[] memory route = new bool[](1);
        (tokens[0], feeds[0], route[0]) = (token, IChainlinkFeed(address(feed)), inEth);
        vm.prank(owner);
        p.addTokens(tokens, feeds, route);
    }

    /// @dev The empty list: a price source born with no tokens, which the owner adds with addTokens.
    function _no() internal pure returns (Currency[] memory) {
        return new Currency[](0);
    }

    function _noFeeds() internal pure returns (IChainlinkFeed[] memory) {
        return new IChainlinkFeed[](0);
    }

    function _noRoute() internal pure returns (bool[] memory) {
        return new bool[](0);
    }

    /// @dev A price source built with `tokens` already added, on a chain with an ETH/USD feed and no sequencer.
    function _bornWith(Currency[] memory tokens, IChainlinkFeed[] memory feeds, bool[] memory route)
        internal
        returns (ChainlinkReferencePrice)
    {
        return new ChainlinkReferencePrice(
            owner, IChainlinkFeed(address(0)), IChainlinkFeed(address(ethUsd)), tokens, feeds, route
        );
    }

    function _token(uint8 decimals) internal returns (Currency) {
        return Currency.wrap(address(new MockERC20("T", "T", decimals)));
    }

    /// @dev sqrtP^2 / 2^192 * 1e18: the price, raw token1 per raw token0, with 18 decimals of its own.
    function _price18(uint160 sqrtP) internal pure returns (uint256) {
        return FullMath.mulDiv(FullMath.mulDiv(sqrtP, sqrtP, 1 << 96), 1e18, 1 << 96);
    }

    /// @notice $1 of a 6-decimal token buys 1/3000 of an 18-decimal ETH token: raw price 1e12 / 3000.
    function test_priceIsWhatTheFeedsSay() public view {
        (uint160 sqrtP, uint256 madeAt) = price.referencePrice(usdc, weth);
        assertApproxEqRel(_price18(sqrtP), uint256(1e12) * 1e18 / 3000, 1e9, "wrong price"); // within 1e-9
        assertEq(madeAt, block.timestamp);
    }

    /// @notice Two tokens added one by one price as a pair in either order, with nothing set up for the pair.
    function test_anyTwoTokensAreAPair() public view {
        (uint160 sqrtP,) = price.referencePrice(weth, usdc);
        assertApproxEqRel(_price18(sqrtP), 3000e6, 1e9, "wrong price"); // 1 ETH (1e18 raw) = 3000e6 raw dollars
    }

    /// @notice A token with only an ETH feed is priced through the chain's ETH/USD feed.
    function test_tokenPricedInEth() public {
        FakeFeed stEth = new FakeFeed(18);
        stEth.set(0.999e18, block.timestamp, block.timestamp);
        Currency st = _token(18);
        _add(price, st, stEth, true);
        (uint160 sqrtP,) = price.referencePrice(st, usdc);
        assertApproxEqRel(_price18(sqrtP), 2997e6, 1e9, "wrong price"); // 0.999 ETH * $3000 = $2,997
        (sqrtP,) = price.referencePrice(st, weth);
        assertApproxEqRel(_price18(sqrtP), 0.999e18, 1e9, "wrong price against ETH");
    }

    /// @notice Native ETH (the zero address) has 18 decimals and needs no token contract.
    function test_nativeEth() public {
        _add(price, NATIVE, ethUsd, false);
        (uint160 sqrtP,) = price.referencePrice(NATIVE, usdc);
        assertApproxEqRel(_price18(sqrtP), 3000e6, 1e9, "wrong price");
        (, bool inEth, uint8 dec) = price.feeds(NATIVE);
        assertFalse(inEth);
        assertEq(dec, 18);
    }

    /// @notice The time reported is the oldest of every feed used, the ETH/USD feed included for an ETH-priced token.
    function test_timeIsTheOldestFeed() public {
        FakeFeed stEth = new FakeFeed(18);
        stEth.set(1e18, block.timestamp - 100, block.timestamp - 100);
        Currency st = _token(18);
        _add(price, st, stEth, true);
        (, uint256 madeAt) = price.referencePrice(st, usdc);
        assertEq(madeAt, block.timestamp - 100, "the token feed's time is not used");
        ethUsd.set(3000e8, block.timestamp - 500, block.timestamp - 500);
        (, madeAt) = price.referencePrice(st, usdc);
        assertEq(madeAt, block.timestamp - 500, "the ETH/USD feed's time is not used");
        usdcUsd.set(1e8, block.timestamp - 900, block.timestamp - 900);
        (, madeAt) = price.referencePrice(st, usdc);
        assertEq(madeAt, block.timestamp - 900, "the other token's time is not used");
    }

    /// @notice An unknown token, a zero or negative answer, a broken ETH/USD feed under an ETH-priced token: no price,
    ///         never a revert.
    function test_noPriceCases() public {
        (uint160 p, uint256 madeAt) = price.referencePrice(usdc, _token(18));
        assertEq(p, 0, "an unknown token has a price");
        assertEq(madeAt, 0);
        (p,) = price.referencePrice(usdc, usdc);
        assertGt(p, 0, "a token against itself is 1:1"); // harmless: no pool has the same token twice

        FakeFeed stEth = new FakeFeed(18);
        stEth.set(1e18, block.timestamp, block.timestamp);
        Currency st = _token(18);
        _add(price, st, stEth, true);
        ethUsd.set(0, block.timestamp, block.timestamp);
        (p,) = price.referencePrice(st, usdc);
        assertEq(p, 0, "an ETH-priced token has a price with no ETH/USD answer");

        ethUsd.set(-1, block.timestamp, block.timestamp);
        (p,) = price.referencePrice(weth, usdc);
        assertEq(p, 0, "a negative answer is a price");
        ethUsd.set(3000e8, block.timestamp, block.timestamp);
        usdcUsd.set(0, block.timestamp, block.timestamp);
        (p,) = price.referencePrice(weth, usdc);
        assertEq(p, 0, "a zero answer is a price");
    }

    /// @notice Only the owner adds tokens; a token's feed can never be replaced; a bad feed or token is refused.
    function test_tokensAreAddOnly() public {
        FakeFeed other = new FakeFeed(8);
        Currency[] memory tokens = new Currency[](1);
        IChainlinkFeed[] memory feeds = new IChainlinkFeed[](1);
        bool[] memory route = new bool[](1);
        (tokens[0], feeds[0]) = (usdc, IChainlinkFeed(address(other)));

        vm.expectRevert(ChainlinkReferencePrice.NotOwner.selector);
        price.addTokens(tokens, feeds, route);

        vm.startPrank(owner);
        vm.expectRevert(ChainlinkReferencePrice.TokenExists.selector);
        price.addTokens(tokens, feeds, route);

        tokens[0] = _token(18);
        feeds[0] = IChainlinkFeed(address(0));
        vm.expectRevert(ChainlinkReferencePrice.BadToken.selector);
        price.addTokens(tokens, feeds, route); // no feed

        feeds[0] = IChainlinkFeed(address(new FakeFeed(19)));
        vm.expectRevert(ChainlinkReferencePrice.BadToken.selector);
        price.addTokens(tokens, feeds, route); // feed with more than 18 decimals

        tokens[0] = _token(19);
        feeds[0] = IChainlinkFeed(address(other));
        vm.expectRevert(ChainlinkReferencePrice.BadToken.selector);
        price.addTokens(tokens, feeds, route); // token with more than 18 decimals

        vm.expectRevert(ChainlinkReferencePrice.BadToken.selector);
        price.addTokens(tokens, feeds, new bool[](2)); // lengths differ
        vm.stopPrank();

        ChainlinkReferencePrice noEth = new ChainlinkReferencePrice(
            owner, IChainlinkFeed(address(0)), IChainlinkFeed(address(0)), _no(), _noFeeds(), _noRoute()
        );
        (tokens[0], route[0]) = (_token(18), true);
        vm.prank(owner);
        vm.expectRevert(ChainlinkReferencePrice.BadToken.selector);
        noEth.addTokens(tokens, feeds, route); // priced in ETH on a chain with no ETH/USD feed

        vm.expectRevert(ChainlinkReferencePrice.NotOwner.selector);
        new ChainlinkReferencePrice(
            address(0), IChainlinkFeed(address(0)), IChainlinkFeed(address(0)), _no(), _noFeeds(), _noRoute()
        );
    }

    // ── born with its tokens: on a mainnet the owner is a Safe, and it never has to send a transaction to start ──

    /// @notice Tokens given to the constructor are priced from the first block, through the same checks and with the
    ///         same event as addTokens, an ETH-priced one through the ETH/USD feed; the owner can still add more after.
    function test_bornWithItsTokens() public {
        FakeFeed stEth = new FakeFeed(18);
        stEth.set(0.999e18, block.timestamp, block.timestamp);
        Currency st = _token(18);
        Currency[] memory tokens = new Currency[](3);
        IChainlinkFeed[] memory feeds = new IChainlinkFeed[](3);
        bool[] memory route = new bool[](3);
        (tokens[0], feeds[0]) = (usdc, IChainlinkFeed(address(usdcUsd)));
        (tokens[1], feeds[1]) = (NATIVE, IChainlinkFeed(address(ethUsd)));
        (tokens[2], feeds[2], route[2]) = (st, IChainlinkFeed(address(stEth)), true);

        // The new contract's address is not known before it exists, so the emitter is not checked; the events are.
        vm.expectEmit(true, false, false, true);
        emit ChainlinkReferencePrice.TokenAdded(usdc, address(usdcUsd), false, 6);
        vm.expectEmit(true, false, false, true);
        emit ChainlinkReferencePrice.TokenAdded(NATIVE, address(ethUsd), false, 18);
        vm.expectEmit(true, false, false, true);
        emit ChainlinkReferencePrice.TokenAdded(st, address(stEth), true, 18);
        ChainlinkReferencePrice born = _bornWith(tokens, feeds, route);

        (uint160 sqrtP, uint256 madeAt) = born.referencePrice(NATIVE, usdc);
        assertApproxEqRel(_price18(sqrtP), 3000e6, 1e9, "a token given at birth has no price");
        assertEq(madeAt, block.timestamp);
        (sqrtP,) = born.referencePrice(st, usdc);
        assertApproxEqRel(
            _price18(sqrtP), 2997e6, 1e9, "an ETH-priced token given at birth is not priced through ETH/USD"
        );
        (,, uint8 dec) = born.feeds(usdc);
        assertEq(dec, 6, "the decimals were not read from the token");

        _add(born, weth, ethUsd, false);
        (sqrtP,) = born.referencePrice(weth, usdc);
        assertGt(sqrtP, 0, "the owner cannot add a token after birth");
    }

    /// @notice A bad list at birth deploys nothing: lists of different lengths, a token given twice, no feed, a feed
    ///         or a token with more than 18 decimals, or an ETH-priced token on a chain with no ETH/USD feed.
    function test_bornRefusesABadList() public {
        Currency[] memory one = new Currency[](1);
        IChainlinkFeed[] memory feeds = new IChainlinkFeed[](1);
        bool[] memory route = new bool[](1);
        (one[0], feeds[0]) = (usdc, IChainlinkFeed(address(usdcUsd)));
        IChainlinkFeed[] memory two = new IChainlinkFeed[](2);
        (two[0], two[1]) = (feeds[0], feeds[0]);

        vm.expectRevert(ChainlinkReferencePrice.BadToken.selector);
        _bornWith(one, two, route); // more feeds than tokens
        vm.expectRevert(ChainlinkReferencePrice.BadToken.selector);
        _bornWith(one, feeds, new bool[](2)); // more routes than tokens

        Currency[] memory twice = new Currency[](2);
        (twice[0], twice[1]) = (usdc, usdc);
        vm.expectRevert(ChainlinkReferencePrice.TokenExists.selector);
        _bornWith(twice, two, new bool[](2));

        feeds[0] = IChainlinkFeed(address(0));
        vm.expectRevert(ChainlinkReferencePrice.BadToken.selector);
        _bornWith(one, feeds, route); // no feed
        feeds[0] = IChainlinkFeed(address(new FakeFeed(19)));
        vm.expectRevert(ChainlinkReferencePrice.BadToken.selector);
        _bornWith(one, feeds, route); // a feed with more than 18 decimals
        (one[0], feeds[0]) = (_token(19), IChainlinkFeed(address(usdcUsd)));
        vm.expectRevert(ChainlinkReferencePrice.BadToken.selector);
        _bornWith(one, feeds, route); // a token with more than 18 decimals

        (one[0], route[0]) = (_token(18), true);
        vm.expectRevert(ChainlinkReferencePrice.BadToken.selector);
        new ChainlinkReferencePrice(owner, IChainlinkFeed(address(0)), IChainlinkFeed(address(0)), one, feeds, route);
    }

    /// @notice Many tokens in one call, each priced against every other.
    function test_manyTokensInOneCall() public {
        uint256 n = 5;
        Currency[] memory tokens = new Currency[](n);
        IChainlinkFeed[] memory feeds = new IChainlinkFeed[](n);
        bool[] memory route = new bool[](n);
        for (uint256 i; i < n; i++) {
            FakeFeed f = new FakeFeed(8);
            f.set(int256((i + 1) * 1e8), block.timestamp, block.timestamp);
            (tokens[i], feeds[i]) = (_token(uint8(6 + 3 * i)), IChainlinkFeed(address(f)));
        }
        vm.prank(owner);
        price.addTokens(tokens, feeds, route);
        for (uint256 i; i < n; i++) {
            for (uint256 j; j < n; j++) {
                if (i == j) continue;
                (uint160 p,) = price.referencePrice(tokens[i], tokens[j]);
                assertGt(p, 0, "a pair of added tokens has no price");
            }
        }
    }

    /// @notice On a rollup: no price while the sequencer is down, nor for an hour after it comes back.
    function test_sequencerDownOrJustBackIsNoPrice() public {
        FakeFeed seq = new FakeFeed(0);
        ChainlinkReferencePrice l2 = new ChainlinkReferencePrice(
            owner, IChainlinkFeed(address(seq)), IChainlinkFeed(address(ethUsd)), _no(), _noFeeds(), _noRoute()
        );
        _add(l2, usdc, usdcUsd, false);
        _add(l2, weth, ethUsd, false);

        seq.set(1, block.timestamp - 1 days, block.timestamp - 1 days); // down for a day
        (uint160 p,) = l2.referencePrice(usdc, weth);
        assertEq(p, 0, "a price while the sequencer is down");

        seq.set(0, block.timestamp - 3600, block.timestamp - 3600); // back exactly an hour ago
        (p,) = l2.referencePrice(usdc, weth);
        assertEq(p, 0, "a price inside the grace period");

        seq.set(0, block.timestamp - 3601, block.timestamp - 3601);
        (p,) = l2.referencePrice(usdc, weth);
        assertGt(p, 0, "no price long after the sequencer came back");
    }

    /// @notice Whatever the feeds answer, whatever their decimals and the tokens', by either route, the source never
    ///         reverts, and any price it gives is a valid pool price.
    function testFuzz_neverRevertsAlwaysValid(
        int256 a0,
        int256 a1,
        int256 eth,
        uint8 f0,
        uint8 f1,
        uint8 d0,
        uint8 d1,
        bool e0,
        bool e1
    ) public {
        FakeFeed x = new FakeFeed(uint8(bound(f0, 0, 18)));
        FakeFeed y = new FakeFeed(uint8(bound(f1, 0, 18)));
        x.set(a0, block.timestamp, block.timestamp);
        y.set(a1, block.timestamp, block.timestamp);
        ethUsd.set(eth, block.timestamp, block.timestamp);
        Currency a = _token(uint8(bound(d0, 0, 18)));
        Currency b = _token(uint8(bound(d1, 0, 18)));
        _add(price, a, x, e0);
        _add(price, b, y, e1);
        (uint160 p,) = price.referencePrice(a, b);
        if (p != 0) {
            assertGe(p, TickMath.MIN_SQRT_PRICE, "below the pool's range");
            assertLt(p, TickMath.MAX_SQRT_PRICE, "above the pool's range");
        }
    }

    /// @notice Whatever a sequencer uptime feed answers (any status, any time, even in the future), the source never
    ///         reverts, and it gives a price only when the sequencer has been up for longer than the grace period.
    function testFuzz_anySequencerAnswer(int256 status, uint256 since) public {
        FakeFeed seq = new FakeFeed(0);
        ChainlinkReferencePrice l2 = new ChainlinkReferencePrice(
            owner, IChainlinkFeed(address(seq)), IChainlinkFeed(address(ethUsd)), _no(), _noFeeds(), _noRoute()
        );
        _add(l2, usdc, usdcUsd, false);
        _add(l2, weth, ethUsd, false);
        seq.set(status, since, since);
        (uint160 p,) = l2.referencePrice(usdc, weth);
        bool up = status == 0 && since != 0 && since < block.timestamp && block.timestamp - since > 3600;
        assertEq(p != 0, up, "a price while the sequencer is not known to be up");
    }

    /// @notice A higher dollar price for currency0 never gives a lower pool price, by either route.
    function testFuzz_monotonic(uint256 a, uint256 b, bool viaEth) public {
        a = bound(a, 1, 1e20);
        b = bound(b, a, 1e20);
        FakeFeed f = new FakeFeed(8);
        Currency t = _token(18);
        _add(price, t, f, viaEth);
        f.set(int256(a), block.timestamp, block.timestamp);
        (uint160 pa,) = price.referencePrice(t, usdc);
        f.set(int256(b), block.timestamp, block.timestamp);
        (uint160 pb,) = price.referencePrice(t, usdc);
        if (pa != 0 && pb != 0) assertGe(pb, pa, "price fell when currency0 rose");
    }
}
