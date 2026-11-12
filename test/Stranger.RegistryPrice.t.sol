// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {StrangerRegistryBase, StrangerRegistryFeed, StrangerRegistryRegistry} from "test/utils/StrangerRegistry.sol";

/// @notice A stranger's view of the Chainlink price source: nobody but the owner adds a token, a token's feed can never
///         be moved once pools may use it, and no answer a feed can give (zero, negative, huge, stale, future, odd
///         decimals, a failing sequencer feed) produces a price that is not the feeds' own.
contract StrangerRegistryPriceTest is Test {
    ChainlinkReferencePrice internal price;
    StrangerRegistryFeed internal usdcUsd;
    StrangerRegistryFeed internal ethUsd;
    Currency internal usdc;
    Currency internal weth;
    Currency internal constant NATIVE = Currency.wrap(address(0));
    address internal owner = makeAddr("owner");
    address internal stranger = makeAddr("stranger");
    uint256 internal constant LIMIT = 1 << 128;
    // One token of every decimals (two sets, so a pair can share its decimals) and two spare feeds, made once.
    Currency[19] internal tokA;
    Currency[19] internal tokB;
    StrangerRegistryFeed internal fx;
    StrangerRegistryFeed internal fy;

    function setUp() public {
        vm.warp(1_800_000_000);
        usdcUsd = new StrangerRegistryFeed(8);
        ethUsd = new StrangerRegistryFeed(8);
        usdcUsd.set(1e8, block.timestamp, block.timestamp);
        ethUsd.set(3000e8, block.timestamp, block.timestamp);
        price = _source(IChainlinkFeed(address(0)));
        usdc = _token(6);
        weth = _token(18);
        for (uint8 i; i <= 18; i++) {
            tokA[i] = _token(i);
            tokB[i] = _token(i);
        }
        fx = new StrangerRegistryFeed(8);
        fy = new StrangerRegistryFeed(8);
        _add(price, usdc, usdcUsd, false);
        _add(price, weth, ethUsd, false);
    }

    function _source(IChainlinkFeed seq) internal returns (ChainlinkReferencePrice) {
        return new ChainlinkReferencePrice(
            owner, seq, IChainlinkFeed(address(ethUsd)), new Currency[](0), new IChainlinkFeed[](0), new bool[](0)
        );
    }

    function _token(uint8 d) internal returns (Currency) {
        return Currency.wrap(address(new MockERC20("T", "T", d)));
    }

    function _one(Currency t, IChainlinkFeed f, bool inEth)
        internal
        pure
        returns (Currency[] memory ts, IChainlinkFeed[] memory fs, bool[] memory rs)
    {
        ts = new Currency[](1);
        fs = new IChainlinkFeed[](1);
        rs = new bool[](1);
        (ts[0], fs[0], rs[0]) = (t, f, inEth);
    }

    function _add(ChainlinkReferencePrice p, Currency t, StrangerRegistryFeed f, bool inEth) internal {
        (Currency[] memory ts, IChainlinkFeed[] memory fs, bool[] memory rs) =
            _one(t, IChainlinkFeed(address(f)), inEth);
        vm.prank(owner);
        p.addTokens(ts, fs, rs);
    }

    function _feeds(Currency t) internal view returns (address f, bool inEth, uint8 d) {
        (IChainlinkFeed feed, bool e, uint8 dd) = price.feeds(t);
        return (address(feed), e, dd);
    }

    // ── addTokens ────────────────────────────────────────────────────────────────────────────

    /// @notice S4: no stranger adds a token, whatever it names: the call reverts with NotOwner and the token stays
    ///         unpriced.
    function testFuzz_stranger_S4_addTokensOnlyByOwner(address who, address token, address feed, bool inEth) public {
        vm.assume(who != owner);
        (Currency[] memory ts, IChainlinkFeed[] memory fs, bool[] memory rs) =
            _one(Currency.wrap(token), IChainlinkFeed(feed), inEth);
        vm.expectRevert(ChainlinkReferencePrice.NotOwner.selector);
        vm.prank(who);
        price.addTokens(ts, fs, rs);
        (address f,,) = _feeds(Currency.wrap(token));
        assertTrue(f == address(0) || token == Currency.unwrap(usdc) || token == Currency.unwrap(weth));
    }

    /// @notice S9: lists of unequal length never add anything, for any mix of lengths, even from the owner: the
    ///         refusal comes before the first token is touched.
    function testFuzz_stranger_S9_lengthMismatchAddsNothing(uint8 a, uint8 b, uint8 c) public {
        a = uint8(bound(a, 0, 3));
        b = uint8(bound(b, 0, 3));
        c = uint8(bound(c, 0, 3));
        vm.assume(!(a == b && b == c));
        Currency[] memory ts = new Currency[](a);
        for (uint256 i; i < a; i++) {
            ts[i] = _token(18);
        }
        vm.expectRevert(ChainlinkReferencePrice.BadToken.selector);
        vm.prank(owner);
        price.addTokens(ts, new IChainlinkFeed[](b), new bool[](c));
        for (uint256 i; i < a; i++) {
            (address f,,) = _feeds(ts[i]);
            assertEq(f, address(0), "a token of a refused list was added");
        }
    }

    /// @notice S9: a token twice in one list refuses the whole list: neither the earlier nor the later token of the batch
    ///         is added, so a partial list never exists.
    function test_stranger_S9_duplicateInABatchAddsNothing() public {
        Currency fresh = _token(18);
        Currency other = _token(6);
        Currency[] memory ts = new Currency[](3);
        IChainlinkFeed[] memory fs = new IChainlinkFeed[](3);
        (ts[0], ts[1], ts[2]) = (fresh, other, fresh);
        (fs[0], fs[1], fs[2]) =
        (IChainlinkFeed(address(usdcUsd)), IChainlinkFeed(address(usdcUsd)), IChainlinkFeed(address(ethUsd)));
        vm.expectRevert(ChainlinkReferencePrice.TokenExists.selector);
        vm.prank(owner);
        price.addTokens(ts, fs, new bool[](3));
        (address f0,,) = _feeds(fresh);
        (address f1,,) = _feeds(other);
        assertEq(f0, address(0), "a token of a refused batch was added");
        assertEq(f1, address(0), "a token of a refused batch was added");
    }

    /// @notice S9: a token's feed can never be repointed: once a token is priced, adding it again with any other feed, of
    ///         any decimals and either route, reverts TokenExists and leaves feed, route and decimals as they were, and the
    ///         price a pool reads is unchanged.
    function testFuzz_stranger_S9_aPricedTokenCannotBeRepointed(uint8 feedDecimals, bool inEth, int256 answer) public {
        StrangerRegistryFeed other = new StrangerRegistryFeed(uint8(bound(feedDecimals, 0, 18)));
        other.set(answer, block.timestamp, block.timestamp);
        (address f0, bool e0, uint8 d0) = _feeds(usdc);
        (uint160 before,) = price.referencePrice(usdc, weth);
        (Currency[] memory ts, IChainlinkFeed[] memory fs, bool[] memory rs) =
            _one(usdc, IChainlinkFeed(address(other)), inEth);
        vm.expectRevert(ChainlinkReferencePrice.TokenExists.selector);
        vm.prank(owner);
        price.addTokens(ts, fs, rs);
        (address f1, bool e1, uint8 d1) = _feeds(usdc);
        assertEq(f1, f0, "the feed was repointed");
        assertEq(e1, e0, "the route was changed");
        assertEq(d1, d0, "the decimals were changed");
        (uint160 afterPrice,) = price.referencePrice(usdc, weth);
        assertEq(afterPrice, before, "a refused repoint moved the price");
    }

    /// @notice S9: neither the owner nor a stranger can add the native token twice, or a token in a different list
    ///         position, to move it: the check is per token, not per call.
    function test_stranger_S9_theNativeTokenIsAddOnceToo() public {
        _add(price, NATIVE, ethUsd, false);
        (address f,,) = _feeds(NATIVE);
        assertEq(f, address(ethUsd));
        (Currency[] memory ts, IChainlinkFeed[] memory fs, bool[] memory rs) =
            _one(NATIVE, IChainlinkFeed(address(usdcUsd)), false);
        vm.expectRevert(ChainlinkReferencePrice.TokenExists.selector);
        vm.prank(owner);
        price.addTokens(ts, fs, rs);
        (f,,) = _feeds(NATIVE);
        assertEq(f, address(ethUsd), "the native token's feed was repointed");
    }

    /// @notice S9: a feed with no address, a feed or a token with more than 18 decimals, and an ETH-priced token on a
    ///         chain with no ETH/USD feed are refused, and what is refused is not added.
    function testFuzz_stranger_S9_badFeedsAndTokensAreRefused(uint8 big) public {
        big = uint8(bound(big, 19, 255));
        Currency t = _token(18);
        (Currency[] memory ts, IChainlinkFeed[] memory fs, bool[] memory rs) =
            _one(t, IChainlinkFeed(address(0)), false);
        vm.startPrank(owner);
        vm.expectRevert(ChainlinkReferencePrice.BadToken.selector);
        price.addTokens(ts, fs, rs);
        fs[0] = IChainlinkFeed(address(new StrangerRegistryFeed(big)));
        vm.expectRevert(ChainlinkReferencePrice.BadToken.selector);
        price.addTokens(ts, fs, rs);
        fs[0] = IChainlinkFeed(address(usdcUsd));
        ts[0] = _token(big);
        vm.expectRevert(ChainlinkReferencePrice.BadToken.selector);
        price.addTokens(ts, fs, rs);
        vm.stopPrank();
        ChainlinkReferencePrice noEth = new ChainlinkReferencePrice(
            owner,
            IChainlinkFeed(address(0)),
            IChainlinkFeed(address(0)),
            new Currency[](0),
            new IChainlinkFeed[](0),
            new bool[](0)
        );
        rs[0] = true;
        ts[0] = t;
        vm.expectRevert(ChainlinkReferencePrice.BadToken.selector);
        vm.prank(owner);
        noEth.addTokens(ts, fs, rs);
        (IChainlinkFeed f,,) = noEth.feeds(t);
        assertEq(address(f), address(0));
    }

    /// @notice S9: every decimals from 0 to 18, for feed and token, is accepted and recorded as read from the token.
    function testFuzz_stranger_S9_extremeDecimalsAreRecordedExactly(uint8 feedDec, uint8 tokenDec) public {
        feedDec = uint8(bound(feedDec, 0, 18));
        tokenDec = uint8(bound(tokenDec, 0, 18));
        fx.setDecimals(feedDec);
        Currency t = tokA[tokenDec];
        _add(price, t, fx, false);
        (address feed, bool inEth, uint8 d) = _feeds(t);
        assertEq(feed, address(fx));
        assertFalse(inEth);
        assertEq(d, tokenDec, "the token's decimals are not what the token says");
    }

    /// @notice S9: a token that is not a contract, and a feed that is not a contract or whose decimals call fails, are
    ///         refused (the decimals read is the check that the address is what it says).
    function test_stranger_S9_notAContractIsRefused() public {
        address eoa = makeAddr("anEoa");
        (Currency[] memory ts, IChainlinkFeed[] memory fs, bool[] memory rs) =
            _one(Currency.wrap(eoa), IChainlinkFeed(address(usdcUsd)), false);
        vm.startPrank(owner);
        vm.expectRevert();
        price.addTokens(ts, fs, rs);
        (ts, fs, rs) = _one(_token(18), IChainlinkFeed(eoa), false);
        vm.expectRevert();
        price.addTokens(ts, fs, rs);
        StrangerRegistryFeed broken = new StrangerRegistryFeed(8);
        broken.setMode(5);
        (ts, fs, rs) = _one(_token(18), IChainlinkFeed(address(broken)), false);
        vm.expectRevert();
        price.addTokens(ts, fs, rs);
        vm.stopPrank();
    }

    // ── price reads: every answer a feed can give ─────────────────────────────────────────────

    /// @notice S9: whatever one feed answers (any int256, any time, even the end of time), the source returns without
    ///         reverting, gives no price for a non-positive or oversize answer, and when it does give one it is inside the
    ///         pool's price range and dated by the older of the feeds.
    function testFuzz_stranger_S9_anyAnswerIsNoPriceOrAValidOne(int256 answer, uint256 started, uint256 madeAt) public {
        usdcUsd.set(answer, started, madeAt);
        (uint160 p, uint256 t) = price.referencePrice(usdc, weth);
        (uint160 q, uint256 u) = price.referencePrice(weth, usdc);
        if (answer <= 0 || answer >= int256(LIMIT)) {
            assertEq(p, 0, "a non-positive or oversize answer gave a price");
            assertEq(t, 0);
            assertEq(q, 0);
            assertEq(u, 0);
        }
        if (p != 0) {
            assertGe(p, TickMath.MIN_SQRT_PRICE);
            assertLt(p, TickMath.MAX_SQRT_PRICE);
            assertEq(t, madeAt < block.timestamp ? madeAt : block.timestamp, "not the older of the two times");
        }
    }

    /// @notice S9: the time reported is the older of the feeds used, exactly, for any two times up to now; an answer
    ///         dated after this block is no price at all (a feed never dates a round ahead of the chain), whichever feed
    ///         it is and whatever the other says.
    function testFuzz_stranger_S9_timeIsTheOlderOfTheTwo(uint256 t0, uint256 t1) public {
        usdcUsd.set(1e8, 0, t0);
        ethUsd.set(3000e8, 0, t1);
        (uint160 p, uint256 madeAt) = price.referencePrice(usdc, weth);
        if (t0 > block.timestamp || t1 > block.timestamp) {
            assertEq(p, 0, "a future-dated answer gave a price");
            assertEq(madeAt, 0);
        } else {
            assertGt(p, 0);
            assertEq(madeAt, t0 < t1 ? t0 : t1);
        }
    }

    /// @notice S9: the named bad answers: zero, minus one, the most negative, the largest, exactly 2^128 and the biggest
    ///         that fits only before scaling, each give no price in either direction.
    function test_stranger_S9_theNamedBadAnswers() public {
        int256[6] memory bad = [int256(0), -1, type(int256).min, type(int256).max, int256(LIMIT), int256(LIMIT) - 1];
        for (uint256 i; i < bad.length; i++) {
            usdcUsd.set(bad[i], block.timestamp, block.timestamp);
            (uint160 p,) = price.referencePrice(usdc, weth);
            (uint160 q,) = price.referencePrice(weth, usdc);
            assertEq(p, 0, "a bad answer gave a price");
            assertEq(q, 0, "a bad answer gave a price (reverse)");
        }
    }

    /// @notice S9: the feed's decimals are read at the time of the answer: a feed that starts to report more than 18
    ///         decimals after the token was added gives no price (the call reverts, which the hook reads as no price),
    ///         never a wrongly scaled one.
    function test_stranger_S9_aFeedThatGrowsPastEighteenDecimalsGivesNoPrice() public {
        usdcUsd.setDecimals(19);
        try price.referencePrice(usdc, weth) returns (uint160 p, uint256) {
            assertEq(p, 0, "a feed with 19 decimals gave a price");
        } catch {}
    }

    /// @notice S9: a feed that reverts, returns too few bytes, or burns its gas gives no price: the source answers "no
    ///         price" (or, when the feed burned the gas, runs out of what it was given), and never returns a price. The
    ///         hook caps this call and reads a failure as no price (checked end to end in the hook tests).
    function test_stranger_S9_aFailingFeedNeverGivesAPrice() public {
        uint8[3] memory modes = [1, 3, 2];
        for (uint256 i; i < modes.length; i++) {
            usdcUsd.setMode(modes[i]);
            (bool ok, bytes memory ret) = address(price).staticcall{gas: 300_000}(
                abi.encodeCall(ChainlinkReferencePrice.referencePrice, (usdc, weth))
            );
            if (ok) {
                (uint160 p,) = abi.decode(ret, (uint160, uint256));
                assertEq(p, 0, "a failing feed gave a price");
            }
            assertEq(ret.length < 256, true, "the price source copied a large failure");
        }
    }

    /// @notice S9: a feed that answers correctly and then adds a large blob is no price (only an answer of exactly the
    ///         five words is read), and the whole read stays inside the
    ///         gas the hook gives the price source (PRICE_GAS). (Finding RO-1, fixed.)
    function test_stranger_S9_aBlobAfterTheAnswerIsNoPrice() public {
        (uint160 honest,) = price.referencePrice(usdc, weth);
        assertGt(honest, 0);
        usdcUsd.setMode(4);
        uint256 g = gasleft();
        (uint160 withBlob,) = price.referencePrice(usdc, weth);
        uint256 used = g - gasleft();
        assertEq(withBlob, 0, "an answer with extra bytes gave a price");
        assertLt(used, 300_000, "a blob after the answer took more than the hook gives the price source");
    }

    // ── the sequencer ────────────────────────────────────────────────────────────────────────

    function _rollup() internal returns (ChainlinkReferencePrice l2, StrangerRegistryFeed seq) {
        seq = new StrangerRegistryFeed(0);
        l2 = _source(IChainlinkFeed(address(seq)));
        _add(l2, usdc, usdcUsd, false);
        _add(l2, weth, ethUsd, false);
    }

    /// @notice S9: the sequencer's edges: down, status other than 0 or 1, no start time, a start time now or in the
    ///         future, exactly the grace period and one second more. A price exists only one second past the grace period.
    function test_stranger_S9_sequencerEdges() public {
        (ChainlinkReferencePrice l2, StrangerRegistryFeed seq) = _rollup();
        uint256 g = l2.GRACE();
        assertEq(g, 3600);
        int256[5] memory statuses = [int256(1), 2, -1, type(int256).max, type(int256).min];
        for (uint256 i; i < statuses.length; i++) {
            seq.set(statuses[i], block.timestamp - 1 days, block.timestamp);
            (uint160 p,) = l2.referencePrice(usdc, weth);
            assertEq(p, 0, "a price while the sequencer status is not 0");
        }
        uint256[5] memory since =
            [uint256(0), block.timestamp + 1, block.timestamp, block.timestamp - g, type(uint256).max];
        for (uint256 i; i < since.length; i++) {
            seq.set(0, since[i], block.timestamp);
            (uint160 p,) = l2.referencePrice(usdc, weth);
            assertEq(p, 0, "a price inside the grace period or with no start time");
        }
        seq.set(0, block.timestamp - g - 1, block.timestamp);
        (uint160 ok,) = l2.referencePrice(usdc, weth);
        assertGt(ok, 0, "no price one second after the grace period");
    }

    /// @notice S9: the grace period covers every pair and every route, the ETH-priced tokens and a token against itself
    ///         included: while the sequencer is just back, nothing is priced.
    function test_stranger_S9_theGraceCoversEveryPair() public {
        (ChainlinkReferencePrice l2, StrangerRegistryFeed seq) = _rollup();
        StrangerRegistryFeed stEth = new StrangerRegistryFeed(18);
        stEth.set(1e18, block.timestamp, block.timestamp);
        Currency st = _token(18);
        _add(l2, st, stEth, true);
        seq.set(0, block.timestamp - 100, block.timestamp - 100);
        Currency[3] memory all = [usdc, weth, st];
        for (uint256 i; i < 3; i++) {
            for (uint256 j; j < 3; j++) {
                (uint160 p,) = l2.referencePrice(all[i], all[j]);
                assertEq(p, 0, "a pair was priced inside the grace period");
            }
        }
    }

    /// @notice S9: a sequencer feed that fails (reverts or returns too little) gives no price: the source never returns
    ///         a price on an unknown sequencer.
    function test_stranger_S9_aFailingSequencerFeedNeverGivesAPrice() public {
        (ChainlinkReferencePrice l2, StrangerRegistryFeed seq) = _rollup();
        seq.set(0, block.timestamp - 2 days, block.timestamp);
        (uint160 up,) = l2.referencePrice(usdc, weth);
        assertGt(up, 0);
        uint8[2] memory modes = [1, 3];
        for (uint256 i; i < modes.length; i++) {
            seq.setMode(modes[i]);
            (bool ok, bytes memory ret) = address(l2).staticcall{gas: 300_000}(
                abi.encodeCall(ChainlinkReferencePrice.referencePrice, (usdc, weth))
            );
            if (ok) {
                (uint160 p,) = abi.decode(ret, (uint160, uint256));
                assertEq(p, 0, "a failing sequencer feed gave a price");
            }
        }
    }

    // ── ETH-routed tokens ────────────────────────────────────────────────────────────────────

    /// @notice S9: a token priced in ETH is valued through the chain's ETH/USD feed, and when that feed gives a bad
    ///         answer (zero, negative, oversize) the token has no price, while a token priced in dollars is unaffected.
    function testFuzz_stranger_S9_ethRoutedTokenFollowsTheEthFeed(int256 ethAnswer, uint256 ethTime) public {
        StrangerRegistryFeed stEth = new StrangerRegistryFeed(18);
        stEth.set(1e18, block.timestamp, block.timestamp);
        Currency st = _token(18);
        _add(price, st, stEth, true);
        ethUsd.set(ethAnswer, 0, ethTime);
        (uint160 p, uint256 t) = price.referencePrice(st, usdc);
        if (ethAnswer <= 0 || ethAnswer >= int256(LIMIT)) {
            assertEq(p, 0, "an ETH-priced token has a price with no ETH/USD answer");
        } else if (p != 0) {
            assertEq(t, ethTime < block.timestamp ? ethTime : block.timestamp, "the ETH/USD time is not used");
        }
        (uint160 direct,) = price.referencePrice(usdc, _token(18));
        assertEq(direct, 0, "an unknown token has a price");
    }

    /// @notice S9: the ETH route multiplies two answers: for any two answers the result is no price or a valid one, and
    ///         never a revert, even when the product passes 2^128.
    function testFuzz_stranger_S9_ethRouteProductNeverOverflows(uint128 tokenAnswer, uint128 ethAnswer, uint8 dec)
        public
    {
        dec = uint8(bound(dec, 0, 18));
        StrangerRegistryFeed stEth = new StrangerRegistryFeed(dec);
        stEth.set(int256(uint256(tokenAnswer)), 0, block.timestamp);
        ethUsd.set(int256(uint256(ethAnswer)), 0, block.timestamp);
        Currency st = _token(18);
        _add(price, st, stEth, true);
        (uint160 p,) = price.referencePrice(st, usdc);
        if (p != 0) {
            assertGe(p, TickMath.MIN_SQRT_PRICE);
            assertLt(p, TickMath.MAX_SQRT_PRICE);
        }
    }

    // ── the price's meaning ──────────────────────────────────────────────────────────────────

    /// @notice S9: the price of a pair and of its reverse are exact inverses within the root's precision, for any
    ///         decimals of the tokens and feeds and any prices, by either route: a decimals or direction error would
    ///         show as a ratio far from one.
    function testFuzz_stranger_S9_reversePairIsTheInverse(
        uint8 d0,
        uint8 d1,
        uint8 f0,
        uint8 f1,
        uint64 a0,
        uint64 a1,
        bool viaEth
    ) public {
        fx.setDecimals(uint8(bound(f0, 0, 18)));
        fy.setDecimals(uint8(bound(f1, 0, 18)));
        fx.set(int256(bound(a0, 1, type(uint64).max)), 0, block.timestamp);
        fy.set(int256(bound(a1, 1, type(uint64).max)), 0, block.timestamp);
        Currency c0 = tokA[bound(d0, 0, 18)];
        Currency c1 = tokB[bound(d1, 0, 18)];
        _add(price, c0, fx, viaEth);
        _add(price, c1, fy, !viaEth);
        (uint160 p,) = price.referencePrice(c0, c1);
        (uint160 q,) = price.referencePrice(c1, c0);
        // Both must exist, or neither is trusted by this check; a small root has too few bits to compare.
        if (p < (uint160(1) << 80) || q < (uint160(1) << 80)) return;
        uint256 one = FullMath.mulDiv(p, q, 1 << 96);
        assertApproxEqRel(one, 1 << 96, 1e11, "the pair and its reverse are not inverses");
    }

    /// @notice S9: two tokens that are each worth exactly one dollar are priced by their decimals alone: raw token1 per
    ///         raw token0 is 10^(decimals1 - decimals0), for every pair of decimals, so a decimals or direction mistake
    ///         cannot hide behind a pair and its reverse agreeing.
    function testFuzz_stranger_S9_equalDollarPricesScaleByDecimals(uint8 d0, uint8 d1) public {
        d0 = uint8(bound(d0, 0, 18));
        d1 = uint8(bound(d1, 0, 18));
        fx.set(1e8, 0, block.timestamp);
        fy.set(1e8, 0, block.timestamp);
        Currency c0 = tokA[d0];
        Currency c1 = tokB[d1];
        _add(price, c0, fx, false);
        _add(price, c1, fy, false);
        (uint160 p,) = price.referencePrice(c0, c1);
        uint256 got = FullMath.mulDiv(FullMath.mulDiv(p, p, 1 << 96), 1e36, 1 << 96);
        uint256 want = d1 >= d0 ? 1e36 * 10 ** (d1 - d0) : 1e36 / 10 ** (d0 - d1);
        assertApproxEqRel(got, want, 1e11, "the price is not the ratio of the decimals");
    }

    /// @notice S9: a higher price for currency1 never raises the pool price of the pair (token1 per token0 falls as
    ///         token1 gets dearer), for any decimals.
    function testFuzz_stranger_S9_dearerQuoteMeansFewerOfThem(uint64 a, uint64 b, uint8 d1) public {
        a = uint64(bound(a, 1, type(uint64).max - 1));
        b = uint64(bound(b, a, type(uint64).max));
        Currency c0 = usdc;
        Currency c1 = tokA[bound(d1, 0, 18)];
        _add(price, c1, fy, false);
        fy.set(int256(uint256(a)), 0, block.timestamp);
        (uint160 pa,) = price.referencePrice(c0, c1);
        fy.set(int256(uint256(b)), 0, block.timestamp);
        (uint160 pb,) = price.referencePrice(c0, c1);
        if (pa != 0 && pb != 0) assertLe(pb, pa, "the pair's price rose when its quote got dearer");
    }
}

/// @notice The lens is the read side a depositor trusts before sending money: it never answers a number the hook would
///         not take, never reverts a close-only read on a hostile registry, refuses to value on a price that is not live,
///         and its record lists a curator's own pools once each.
contract StrangerRegistryLensTest is StrangerRegistryBase {
    using PoolIdLibrary for PoolKey;

    PoolKey internal k;
    PoolId internal id;

    function setUp() public override {
        super.setUp();
        k = _open(1200, address(strategy), address(0), address(0));
        id = k.toId();
        _deposit(k, alice, 1e21);
    }

    // ── closeOnly: a registry never makes the read revert ────────────────────────────────────

    /// @notice S3: the lens's close-only answer follows the hook's rule for every registry behaviour: a pool with no
    ///         registry is never closed; a registry that lists the strategy keeps it open; one that does not, reverts,
    ///         burns gas, answers 2, answers a blob or too few bytes closes it; and no registry makes the read revert.
    function test_stranger_S3_closeOnlyFollowsTheRegistryWhateverItDoes() public {
        assertFalse(lens.closeOnly(hook, id), "no registry is close-only");
        StrangerRegistryRegistry reg = new StrangerRegistryRegistry();
        PoolKey memory kr = _open(1201, address(strategy), address(reg), address(0));
        assertFalse(lens.closeOnly(hook, kr.toId()), "a listing registry closed the pool");
        reg.setListed(false);
        assertTrue(lens.closeOnly(hook, kr.toId()), "an unlisting registry did not close the pool");
        reg.setListed(true);
        for (uint256 mode = 1; mode <= 5; mode++) {
            reg.setMode(uint8(mode));
            assertTrue(lens.closeOnly(hook, kr.toId()), "a failing registry did not close the pool");
        }
        reg.setMode(0);
        assertFalse(lens.closeOnly(hook, kr.toId()));
    }

    // ── price: live or not, never a wrong number ─────────────────────────────────────────────

    /// @notice S9: the lens reports a price only while it is live: with a fresh feed it is live at the pool's tick; with a
    ///         stale, zero, reverting or burning feed it says not live and returns no price, and never reverts.
    function test_stranger_S9_lensPriceIsLiveOrNothing() public {
        (bool live, uint160 sqrtP, int24 tick) = lens.price(hook, id);
        assertTrue(live);
        assertGt(sqrtP, 0);
        assertEq(tick, lens.priceTick(hook, id));
        uint256[4] memory how = [uint256(1), 2, 6, 7];
        for (uint256 i; i < how.length; i++) {
            _nextBlock();
            if (how[i] == 1) feed1.set(answer1, block.timestamp - 2 hours, block.timestamp - 2 hours);
            if (how[i] == 2) feed1.set(0, block.timestamp, block.timestamp);
            if (how[i] == 6) feed1.setMode(1);
            if (how[i] == 7) feed1.setMode(2);
            (live, sqrtP, tick) = lens.price(hook, id);
            assertFalse(live, "a failing feed gave a live price");
            assertEq(sqrtP, 0);
            assertEq(tick, 0);
            feed1.setMode(0);
        }
    }

    /// @notice S9: every lens read that values money (cost, ratio, value and capacity, shares for a budget) reverts
    ///         NoPrice when the price is not live, instead of answering with a stale number.
    function test_stranger_S9_valuingReadsRefuseAStalePrice() public {
        _nextBlock();
        feed1.set(answer1, block.timestamp - 2 hours, block.timestamp - 2 hours);
        vm.expectRevert(Access0x1Compass.NoPrice.selector);
        lens.cost(hook, id, 1e18);
        vm.expectRevert(Access0x1Compass.NoPrice.selector);
        lens.ratio(hook, id);
        vm.expectRevert(Access0x1Compass.NoPrice.selector);
        lens.valueAndCap(hook, id);
        vm.expectRevert(Access0x1Compass.NoPrice.selector);
        lens.sharesFor(hook, id, 1e20, 1e20);
        // Reads that value nothing still answer.
        assertGt(lens.liquidity(hook, id), 0);
        (uint256 a0, uint256 a1) = lens.holdings(hook, id);
        assertGt(a0 + a1, 0);
    }

    // ── cost and sharesFor: exactly what the hook takes ──────────────────────────────────────

    /// @notice S10: after a checkpoint, the lens's cost for a deposit is, to the wei, what the hook then takes, for any size
    ///         and after any swap history: a depositor is never charged more or less than it was shown.
    /// forge-config: default.fuzz.runs = 200
    function testFuzz_stranger_S10_costIsExactlyWhatDepositTakes(uint256 shares, uint256 swaps, bool dir) public {
        shares = bound(shares, 1e6, 1e22);
        swaps = bound(swaps, 0, 3);
        for (uint256 i; i < swaps; i++) {
            _nextBlock();
            _swap(k, dir, 1e17);
        }
        _nextBlock();
        // The periphery checkpoints first (it collects earned fees into the pool's idle tokens); the lens reads the pool as
        // it stands, so only after a checkpoint is its cost the hook's (finding RO-3).
        hook.checkpoint(k);
        (uint256 c0, uint256 c1) = lens.cost(hook, id, shares);
        vm.prank(bob);
        (uint256 a0, uint256 a1) = hook.deposit(k, shares, type(uint256).max, type(uint256).max);
        assertEq(a0, c0, "the lens did not predict token0");
        assertEq(a1, c1, "the lens did not predict token1");
    }

    /// @notice S10: `sharesFor` returns a count whose cost fits both budgets and one more share does not: a migration
    ///         brings exactly what the lens said and never overspends.
    /// forge-config: default.fuzz.runs = 200
    function testFuzz_stranger_S10_sharesForIsTheMostThatFits(uint256 b0, uint256 b1) public {
        b0 = bound(b0, 1e9, 1e24);
        b1 = bound(b1, 1e9, 1e24);
        _nextBlock();
        uint256 s = lens.sharesFor(hook, id, b0, b1);
        (uint256 c0, uint256 c1) = lens.cost(hook, id, s);
        assertLe(c0, b0, "the count costs more token0 than the budget");
        assertLe(c1, b1, "the count costs more token1 than the budget");
        (c0, c1) = lens.cost(hook, id, s + 1);
        assertTrue(c0 > b0 || c1 > b1, "one more share would have fit");
    }

    /// @notice S10: the edges of `sharesFor`: a zero budget buys nothing where a side is needed, and a big budget on a fresh
    ///         pool buys a first deposit the hook accepts and the lens's cost for it fits the budget.
    function test_stranger_S10_sharesForEdges() public {
        _nextBlock();
        assertEq(lens.sharesFor(hook, id, 0, 0), 0, "nothing buys something");
        assertEq(lens.sharesFor(hook, id, 1e20, 0), 0, "one budget at zero bought shares of a pool needing both");
        // A fresh pool has no shares yet: the first deposit is priced by the range alone.
        PoolKey memory fresh = _open(1210, address(strategy), address(0), address(0));
        uint256 s = lens.sharesFor(hook, fresh.toId(), 1e24, 1e24);
        assertGt(s, hook.MIN_SHARES(), "the first deposit is a count the hook accepts");
        (uint256 c0, uint256 c1) = lens.cost(hook, fresh.toId(), s);
        assertLe(c0, 1e24);
        assertLe(c1, 1e24);
    }

    // ── the record ───────────────────────────────────────────────────────────────────────────

    function _increasing(PoolId a, PoolId b) internal pure returns (PoolId[] memory ids) {
        ids = new PoolId[](2);
        (ids[0], ids[1]) = uint256(PoolId.unwrap(a)) < uint256(PoolId.unwrap(b)) ? (a, b) : (b, a);
    }

    /// @notice S13: a curator's record counts only its own pools (another curator's, and pools that do not exist, add
    ///         nothing), counts each pool once (ids must be strictly increasing), and refuses the zero curator.
    function test_stranger_S13_theRecordCountsOnlyTheCuratorsOwnPools() public {
        PoolKey memory mine2 = _open(1220, address(strategy), address(0), address(0));
        // A pool of another curator, opened by it.
        PoolKey memory theirs = _key(1221);
        Access0x1V4Hook.Rules memory r = _rules(address(0));
        r.curator = bob;
        vm.prank(bob);
        hook.openPool(theirs, r, _bounds(address(strategy), address(0)));
        PoolId ghost = PoolId.wrap(keccak256("never opened"));

        PoolId[] memory ids = new PoolId[](4);
        PoolId[4] memory all = [id, mine2.toId(), theirs.toId(), ghost];
        for (uint256 i; i < 4; i++) {
            ids[i] = all[i];
        }
        // Sort ascending.
        for (uint256 i = 1; i < 4; i++) {
            for (uint256 j = i; j > 0 && PoolId.unwrap(ids[j - 1]) > PoolId.unwrap(ids[j]); j--) {
                (ids[j - 1], ids[j]) = (ids[j], ids[j - 1]);
            }
        }
        Access0x1V4Lens.Record memory rec = lens.record(hook, curator, ids);
        assertEq(rec.pools, 2, "another curator's or a missing pool was counted");
        assertEq(rec.priced, 1, "only the pool holding money has a ratio");
        assertEq(rec.ratioSum, lens.ratio(hook, id));
        Access0x1V4Lens.Record memory theirsOnly = lens.record(hook, bob, ids);
        assertEq(theirsOnly.pools, 1);
        assertEq(theirsOnly.priced, 0, "an empty pool has no record to judge");
        Access0x1V4Lens.Record memory nobody = lens.record(hook, stranger, ids);
        assertEq(nobody.pools, 0);
        assertEq(lens.record(hook, curator, new PoolId[](0)).pools, 0);

        PoolId[] memory twice = new PoolId[](2);
        (twice[0], twice[1]) = (id, id);
        vm.expectRevert(Access0x1V4Lens.NotIncreasing.selector);
        lens.record(hook, curator, twice);
        PoolId[] memory down = _increasing(id, mine2.toId());
        (down[0], down[1]) = (down[1], down[0]);
        vm.expectRevert(Access0x1V4Lens.NotIncreasing.selector);
        lens.record(hook, curator, down);
        vm.expectRevert(Access0x1V4Lens.NoCurator.selector);
        lens.record(hook, address(0), ids);
    }

    /// @notice S9: a pool whose price is not live is counted as the curator's but is not judged: the record never
    ///         reads a ratio off a stale price.
    function test_stranger_S9_theRecordSkipsAPoolWithoutALivePrice() public {
        _nextBlock();
        feed1.set(answer1, block.timestamp - 2 hours, block.timestamp - 2 hours);
        PoolId[] memory ids = new PoolId[](1);
        ids[0] = id;
        Access0x1V4Lens.Record memory rec = lens.record(hook, curator, ids);
        assertEq(rec.pools, 1);
        assertEq(rec.priced, 0, "a stale pool was judged");
        assertEq(rec.ratioSum, 0);
        assertEq(rec.aboveHold, 0);
    }

    // ── the waiting and limit books of a pool that has none ──────────────────────────────────

    /// @notice S1: the order books read empty for a pool that has no orders, for any tick including negative ticks off the
    ///         grid, so a read never invents an order, a bucket or an amount owed.
    function testFuzz_stranger_S1_emptyBooksReadEmpty(int24 tick, uint64 index, address owner, uint256 orderId)
        public
        view
    {
        assertFalse(lens.cow(hook, id), "the routed pool reports CoW mode");
        assertFalse(lens.limitLive(hook, id, true, tick, TICK_SPACING));
        assertFalse(lens.limitLive(hook, id, false, tick, TICK_SPACING));
        (uint256 o0, uint256 o1) = lens.limitOwed(hook, id, true, tick, index, owner);
        assertEq(o0 + o1, 0);
        (o0, o1) = lens.owedTo(hook, orderId);
        assertEq(o0 + o1, 0);
        assertEq(lens.order(hook, orderId).owner, address(0));
        assertEq(lens.limitSize(hook, id, true, tick, index, owner), 0);
        assertEq(lens.limitHeld(hook, currency0), 0);
        assertEq(lens.held(hook, currency1), 0);
        assertEq(lens.bucket(hook, id, true, tick).live, 0);
        assertEq(lens.epoch(hook, id, true, tick, index).input, 0);
        (, bool used) = lens.limitOpenEpoch(hook, id, true, tick);
        assertFalse(used);
        assertEq(lens.limitSides(hook, id).asks, 0);
        assertEq(lens.nextOrderId(hook), 1);
    }

    /// @notice S11: the digest a curator signs is bound to the hook, the pool, the range, the nonce and the deadline:
    ///         changing any one changes the digest, and a pool's nonce starts at zero.
    function testFuzz_stranger_S11_digestBindsEveryField(int24 lo, int24 hi, uint256 n, uint256 d) public view {
        lo = int24(bound(int256(lo), -800_000, 800_000));
        hi = int24(bound(int256(hi), -800_000, 800_000));
        n = bound(n, 0, type(uint256).max - 1);
        d = bound(d, 0, type(uint256).max - 1);
        bytes32 base = lens.digest(hook, id, lo, hi, n, d);
        assertTrue(base != lens.digest(hook, id, lo, hi, n, d + 1), "the deadline is not signed");
        assertTrue(base != lens.digest(hook, id, lo, hi, n + 1, d), "the nonce is not signed");
        assertTrue(base != lens.digest(hook, id, lo, hi + 1, n, d), "the upper tick is not signed");
        assertTrue(base != lens.digest(hook, id, lo + 1, hi, n, d), "the lower tick is not signed");
        PoolId other = PoolId.wrap(bytes32(uint256(PoolId.unwrap(id)) ^ 1));
        assertTrue(base != lens.digest(hook, other, lo, hi, n, d), "the pool is not signed");
        assertEq(lens.nonce(hook, id), 0);
    }
}
