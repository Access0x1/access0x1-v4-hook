// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";
import {FixOracleBase, FixOracleFeed} from "test/utils/FixOracle.sol";

/// @notice The price source on its own: what it reports when a feed's answer is dated ahead of the block, and what a
///         feed that answers in a wrong shape costs and does.
contract FixOracleSourceTest is Test {
    ChainlinkReferencePrice internal price;
    FixOracleFeed internal f0;
    FixOracleFeed internal f1;
    FixOracleFeed internal eth;
    Currency internal a;
    Currency internal b;
    Currency internal st; // priced in ETH
    address internal owner = makeAddr("owner");

    function setUp() public {
        vm.warp(1_800_000_000);
        f0 = new FixOracleFeed(8);
        f1 = new FixOracleFeed(8);
        eth = new FixOracleFeed(8);
        f0.set(1e8, block.timestamp, block.timestamp);
        f1.set(1e8, block.timestamp, block.timestamp);
        eth.set(3000e8, block.timestamp, block.timestamp);
        price = new ChainlinkReferencePrice(
            owner,
            IChainlinkFeed(address(0)),
            IChainlinkFeed(address(eth)),
            new Currency[](0),
            new IChainlinkFeed[](0),
            new bool[](0)
        );
        a = Currency.wrap(address(new MockERC20("A", "A", 18)));
        b = Currency.wrap(address(new MockERC20("B", "B", 18)));
        st = Currency.wrap(address(new MockERC20("S", "S", 18)));
        _add(a, f0, false);
        _add(b, f1, false);
        _add(st, f1, true);
    }

    function _add(Currency token, FixOracleFeed feed, bool inEth) internal {
        Currency[] memory tokens = new Currency[](1);
        IChainlinkFeed[] memory feeds = new IChainlinkFeed[](1);
        bool[] memory route = new bool[](1);
        (tokens[0], feeds[0], route[0]) = (token, IChainlinkFeed(address(feed)), inEth);
        vm.prank(owner);
        price.addTokens(tokens, feeds, route);
    }

    // RO-2 -------------------------------------------------------------------------------------------------------

    /// @notice A pair whose first feed is dated ahead of the block, with the other fresh, has no price. It must not be
    ///         reported as "made now".
    function test_RO2_firstFeedInTheFutureIsNoPrice() public {
        f0.set(1e8, block.timestamp + 1, block.timestamp + 1);
        (uint160 p, uint256 madeAt) = price.referencePrice(a, b);
        assertEq(p, 0, "a future-dated answer was priced");
        assertEq(madeAt, 0);
    }

    /// @notice The same for the second feed of the pair.
    function test_RO2_secondFeedInTheFutureIsNoPrice() public {
        f1.set(1e8, block.timestamp + 1, block.timestamp + 1);
        (uint160 p,) = price.referencePrice(a, b);
        assertEq(p, 0, "a future-dated answer was priced");
    }

    /// @notice The ETH/USD feed under an ETH-priced token counts as one of the feeds used.
    function test_RO2_ethFeedInTheFutureIsNoPrice() public {
        eth.set(3000e8, block.timestamp + 1, block.timestamp + 1);
        (uint160 p,) = price.referencePrice(st, a);
        assertEq(p, 0, "a future-dated ETH/USD answer was priced");
        (p,) = price.referencePrice(a, st);
        assertEq(p, 0, "a future-dated ETH/USD answer was priced (other side)");
    }

    /// @notice An answer made in this very block is not in the future: it is priced, and the oldest feed still governs.
    function test_RO2_aRoundMadeNowIsPriced_AndTheOlderFeedStillGoverns() public {
        f0.set(1e8, block.timestamp, block.timestamp);
        f1.set(1e8, block.timestamp - 700, block.timestamp - 700);
        (uint160 p, uint256 madeAt) = price.referencePrice(a, b);
        assertGt(p, 0);
        assertEq(madeAt, block.timestamp - 700, "the older feed no longer governs");
    }

    /// @notice Whatever the three times, a price is given only when none is ahead of the block, and then its time is
    ///         the oldest of the feeds used.
    function testFuzz_RO2_futureAnywhereIsNoPrice(uint32 t0, uint32 t1, uint32 tEth, bool viaEth) public {
        uint256 n = block.timestamp;
        uint256 u0 = n - 1_000_000 + t0 % 2_000_000; // some before, some after now
        uint256 u1 = n - 1_000_000 + t1 % 2_000_000;
        uint256 ue = n - 1_000_000 + tEth % 2_000_000;
        f0.set(1e8, u0, u0);
        f1.set(1e8, u1, u1);
        eth.set(3000e8, ue, ue);
        (uint160 p, uint256 madeAt) = viaEth ? price.referencePrice(a, st) : price.referencePrice(a, b);
        uint256 oldest = u0 < u1 ? u0 : u1;
        bool anyAhead = u0 > n || u1 > n;
        if (viaEth) {
            if (ue < oldest) oldest = ue;
            anyAhead = anyAhead || ue > n;
        }
        if (anyAhead) {
            assertEq(p, 0, "priced with a feed dated ahead");
            assertEq(madeAt, 0);
        } else {
            assertGt(p, 0);
            assertEq(madeAt, oldest, "the oldest feed does not govern");
        }
    }

    // RO-1 -------------------------------------------------------------------------------------------------------

    /// @dev What it costs to call a feed's `latestRoundData` and copy none of the answer: the feed's own work, which no
    ///      caller can avoid.
    function _rawCallGas(address feed) internal view returns (uint256 used) {
        bytes memory data = abi.encodeWithSelector(IChainlinkFeed.latestRoundData.selector);
        uint256 g = gasleft();
        assembly ("memory-safe") {
            pop(staticcall(gas(), feed, add(data, 0x20), mload(data), 0, 0))
        }
        used = g - gasleft();
    }

    /// @notice A feed that answers followed by a large blob costs the source no more than its own work plus a small
    ///         margin: nothing past the expected size is copied. (The feed's own work, here two raw calls, is the
    ///         floor: the blob makes the feed itself expand its memory, which no caller can avoid.)
    function test_RO1_aFeedBlobIsNotCopied() public {
        uint256 g = gasleft();
        price.referencePrice(a, b);
        uint256 honest = g - gasleft();
        f0.setMode(4);
        f1.setMode(4);
        uint256 floor = _rawCallGas(address(f0)) + _rawCallGas(address(f1));
        g = gasleft();
        (uint160 p,) = price.referencePrice(a, b);
        uint256 blob = g - gasleft();
        emit log_named_uint("honest read gas", honest);
        emit log_named_uint("blob read gas", blob);
        emit log_named_uint("the feeds' own work", floor);
        assertLt(blob, floor + 25_000, "the source paid to copy the feed's blob");
        assertEq(p, 0, "an oversize answer was accepted");
    }

    /// @notice A feed that reverts or answers too few bytes is no price, not a revert of the source.
    function test_RO1_aBrokenFeedIsNoPriceNotARevert() public {
        f0.setMode(1);
        (uint160 p, uint256 madeAt) = price.referencePrice(a, b);
        assertEq(p, 0);
        assertEq(madeAt, 0);
        f0.setMode(3);
        (p, madeAt) = price.referencePrice(a, b);
        assertEq(p, 0);
        assertEq(madeAt, 0);
        f0.setMode(0);
        (p,) = price.referencePrice(a, b);
        assertGt(p, 0, "an honest feed is not priced again once repaired");
    }
}

/// @notice The lens against a real hook over the real price source.
contract FixOracleLensTest is FixOracleBase {
    using PoolIdLibrary for PoolKey;

    // RO-2 at the hook ------------------------------------------------------------------------------------------

    /// @notice One future-dated feed beside an honest one stops a deposit: the hook sees no price.
    function test_RO2_hook_oneFutureFeedStopsDeposits() public {
        PoolKey memory k = _open(800, address(strategy), address(registry), address(0));
        _deposit(k, alice, 1e21);
        _nextBlock();
        feed1.set(answer1, block.timestamp + 1, block.timestamp + 1);
        vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
        vm.prank(carol);
        hook.deposit(k, 1e18, type(uint256).max, type(uint256).max);
        // Exits go on.
        (uint256 a0, uint256 a1) = _withdrawAll(k, alice);
        assertGt(a0 + a1, 0, "an exit was blocked");
    }

    // RO-3 ------------------------------------------------------------------------------------------------------

    /// @notice After a checkpoint the lens names exactly what the hook takes, whatever the trading before it.
    function testFuzz_RO3_costIsExactAfterACheckpoint(uint256 swapIn, uint256 shares, uint8 n) public {
        PoolKey memory k = _open(1200, address(strategy), address(0), address(0));
        _deposit(k, alice, 1e21);
        swapIn = bound(swapIn, 1e14, 1e18);
        shares = bound(shares, 1e15, 1e21);
        for (uint256 i; i < bound(n, 1, 4); i++) {
            _nextBlock();
            _swap(k, i % 2 == 0, swapIn);
        }
        _nextBlock();
        hook.checkpoint(k);
        (uint256 c0, uint256 c1) = lens.cost(hook, k.toId(), shares);
        vm.prank(bob);
        (uint256 a0, uint256 a1) = hook.deposit(k, shares, type(uint256).max, type(uint256).max);
        assertEq(a0, c0, "token0 differs from the lens after a checkpoint");
        assertEq(a1, c1, "token1 differs from the lens after a checkpoint");
    }

    // RO-4 ------------------------------------------------------------------------------------------------------

    /// @notice On a pool with no shares, a budget of one wei of each token buys a count the hook would refuse: the
    ///         lens answers 0 instead.
    function test_RO4_tinyBudgetOnAFreshPoolIsZero() public {
        _nextBlock();
        PoolKey memory fresh = _open(1210, address(strategy), address(0), address(0));
        assertEq(lens.sharesFor(hook, fresh.toId(), 1, 1), 0);
        assertEq(lens.sharesFor(hook, fresh.toId(), 0, 0), 0);
    }

    /// @notice On a pool with no shares, whatever the budget, the lens answers 0 or a count the hook accepts, and the
    ///         deposit of that count goes through within the budget.
    function testFuzz_RO4_freshPoolAnswerIsAlwaysTakeable(uint256 a0, uint256 a1) public {
        a0 = bound(a0, 0, 1e24);
        a1 = bound(a1, 0, 1e24);
        _nextBlock();
        PoolKey memory fresh = _open(1210, address(strategy), address(0), address(0));
        uint256 s = lens.sharesFor(hook, fresh.toId(), a0, a1);
        if (s == 0) return;
        assertGt(s, hook.MIN_SHARES(), "an answer the hook cannot take");
        vm.prank(alice);
        (uint256 u0, uint256 u1) = hook.deposit(fresh, s, a0, a1);
        assertLe(u0, a0);
        assertLe(u1, a1);
    }

    /// @notice The edge: a budget that buys exactly MIN_SHARES is refused by the hook, so the lens says 0; one that buys
    ///         more is answered. Found by growing the budget until the count first exceeds MIN_SHARES.
    function test_RO4_theEdgeIsMinShares() public {
        _nextBlock();
        PoolKey memory fresh = _open(1210, address(strategy), address(0), address(0));
        uint256 min = hook.MIN_SHARES();
        uint256 lastZero;
        uint256 firstAnswer;
        for (uint256 w = 1; w < 2000; w++) {
            uint256 s = lens.sharesFor(hook, fresh.toId(), w, w);
            if (s == 0) {
                lastZero = w;
            } else {
                assertGt(s, min);
                firstAnswer = w;
                break;
            }
        }
        assertGt(firstAnswer, 0, "no budget in range was answered");
        assertEq(firstAnswer, lastZero + 1, "answers and refusals interleave");
    }
}
