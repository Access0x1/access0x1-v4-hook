// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {console} from "forge-std/console.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Sizes} from "./utils/Sizes.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";

/// Whales and little fish, thin pools and heavy pools, on the hook as deployed. Every cell of the matrix either
/// completes with the books right, or refuses by one of the hook's own names; nobody is ever stuck; rounding never pays
/// the one who acts. The rounding bound of a payout is one unit of liquidity's worth plus 3 raw (Sizes._exitChecked).
contract MandateSizesTest is Sizes {
    function setUp() public override {
        super.setUp();
    }

    // ------------------------------------------------------------------ 1. THE MATRIX

    /// depth: from the least first deposit the hook takes to its capacity (1e30 shares); actor: 1 raw unit to far
    /// more than the pool holds; JOIN, EXIT, and SWAP each way exact in and exact out; five coin pairs (18, 8, 6 decimals).
    function testFuzz_matrix_everyCellCompletesOrRefusesByName(
        uint8 kind,
        uint256 depthSeed,
        uint256 sizeSeed,
        uint8 action
    ) public {
        _setUpKind(kind);
        uint256 depth = _logPick(depthSeed, _minFirst(), CAPACITY);
        (bool ok,,, bytes4 why) = _tryJoin(alice, depth);
        assertTrue(ok || why == IMandate.OverCapacity.selector, "first deposit inside capacity refused");
        if (!ok) return;
        // some life first: a swap each way, so the range carries uncollected fees
        (uint256 r0, uint256 r1) = _inRange();
        _swapChecked(swapper, true, false, r0 / 1000 + 1, 0);
        _swapChecked(swapper, false, false, r1 / 1000 + 1, 0);
        vm.roll(block.number + 1);

        action %= 6;
        if (action == 0) {
            uint256 n = _logPick(sizeSeed, 1, CAPACITY + CAPACITY / 5);
            (bool joined, uint256 p0, uint256 p1, bytes4 no) = _tryJoin(bob, n);
            if (joined) {
                assertEq(_shares(bob), n, "joiner did not get the shares named");
                assertGt(p0 + p1, 0, "shares for nothing");
                assertLe(_supply(), CAPACITY, "a join went past the capacity");
                // ROUNDING NEVER PAYS THE ACTOR: out at once never beats in
                vm.prank(bob);
                (uint256 o0, uint256 o1) = hook.exit(key, n, 0, 0, bob, block.timestamp);
                assertLe(o0, p0, "join-exit gained token0");
                assertLe(o1, p1, "join-exit gained token1");
            } else {
                assertTrue(
                    no == IMandate.OverCapacity.selector || no == IMandate.PoolPriceOff.selector, "join refused oddly"
                );
                if (no == IMandate.OverCapacity.selector) assertGt(_supply() + n, CAPACITY);
            }
        } else if (action == 1) {
            uint256 held = _shares(alice);
            uint256 n = _logPick(sizeSeed, 1, held * 2);
            _settleNow();
            if (n > held) {
                vm.prank(alice);
                vm.expectRevert(IMandate.InsufficientBalance.selector);
                hook.exit(key, n, 0, 0, alice, block.timestamp);
            } else {
                _exitChecked(alice, n);
            }
        } else {
            bool zf1 = action < 4;
            bool exactOut = action % 2 == 1;
            _swapChecked(swapper, zf1, exactOut, _logPick(sizeSeed, 1, 1e36), 0);
        }
        // NOBODY IS BRICKED: everyone leaves, with the books right
        vm.roll(block.number + 1);
        _settleNow();
        _exitAllChecked(bob);
        _exitAllChecked(alice);
        _assertSolvent();
        assertGe(_supply(), 1000);
    }

    // ------------------------------------------------------------------ 2. NOBODY IS BRICKED

    /// After any run of whale and dust joins, exits and swaps, Chainlink moves, blocks and time, with the price then
    /// gone stale, every provider exits all its shares and gets its share of what the pool holds.
    function testFuzz_nobodyIsBricked_afterAnyWhaleAndDustRun_evenStale(uint8 kind, uint256 seed) public {
        _setUpKind(kind);
        uint256 first = _logPick(seed, _minFirst(), 1e28);
        _join(alice, first);
        address[3] memory who = [alice, bob, carol];
        for (uint256 i; i < 14; ++i) {
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            uint256 op = r % 8;
            if (op == 0) {
                // a fish joins dust, or a whale joins big
                bool fish = (r >> 8) % 2 == 0;
                _tryJoin(fish ? bob : carol, fish ? _logPick(r >> 16, 1, 1e12) : _logPick(r >> 16, 1e18, 1e29));
            } else if (op == 1) {
                address a = who[(r >> 8) % 3];
                uint256 bal = _shares(a);
                if (bal != 0) {
                    vm.prank(a);
                    hook.exit(key, 1 + (r >> 16) % bal, 0, 0, a, block.timestamp); // must not revert
                }
            } else if (op == 2 || op == 3) {
                _swapChecked(swapper, (r >> 8) % 2 == 0, (r >> 9) % 2 == 0, _logPick(r >> 16, 1, 1e36), 0);
            } else if (op == 4) {
                vm.roll(block.number + 1 + (r >> 8) % 3);
            } else if (op == 5) {
                int256 delta = int256((r >> 8) % 6001) - 3000;
                source.set(TickMath.getSqrtPriceAtTick(_clampTick(int256(_refTick()) + delta)), block.timestamp);
            } else if (op == 6) {
                vm.warp(block.timestamp + (r >> 8) % 2 days);
            } else {
                // an arbitrageur trades the pool back to Chainlink
                _arbitrage(swapper);
            }
        }
        // collect every fee and settle at a fresh price, then let the price go stale for good
        (uint160 ref,) = source.price(key.currency0, key.currency1);
        source.set(ref, block.timestamp);
        vm.roll(block.number + 1);
        _settleNow();
        vm.warp(block.timestamp + LIVE_MAX_AGE + 1);
        vm.prank(bob);
        vm.expectRevert(IMandate.NoPrice.selector);
        hook.join(key, 1e18, type(uint256).max, type(uint256).max, bob, block.timestamp);
        _exitAllChecked(carol);
        _exitAllChecked(bob);
        _exitAllChecked(alice);
        _exitAllChecked(curator);
        _assertSolvent();
        assertEq(_supply(), 1000 + _shares(address(hook)), "only the locked and the unvested fee shares stay");
    }

    // ------------------------------------------------------------------ 3. ROUNDING NEVER PAYS THE ACTOR

    function testFuzz_dustJoinExitLoop_neverGainsARawUnit(uint8 kind, uint256 depthSeed, uint256 n, uint8 loops)
        public
    {
        _setUpKind(kind);
        _join(alice, _logPick(depthSeed, _minFirst(), 1e29));
        n = _logPick(n, 1, 1e9);
        loops = uint8(bound(loops, 1, 40));
        uint256 in0;
        uint256 in1;
        uint256 out0;
        uint256 out1;
        for (uint256 i; i < loops; ++i) {
            (uint256 p0, uint256 p1) = _join(bob, n);
            (uint256 o0, uint256 o1) = _exit(bob, n);
            (in0, in1, out0, out1) = (in0 + p0, in1 + p1, out0 + o0, out1 + o1);
        }
        assertLe(out0, in0, "dust loop gained token0");
        assertLe(out1, in1, "dust loop gained token1");
    }

    function testFuzz_dustSwapLoop_neverGainsARawUnit(
        uint8 kind,
        uint256 depthSeed,
        uint256 n,
        uint8 loops,
        bool startWith0,
        bool exactOut
    ) public {
        _setUpKind(kind);
        _join(alice, _logPick(depthSeed, _minFirst(), 1e29));
        n = _logPick(n, 1, 1e9);
        loops = uint8(bound(loops, 1, 30));
        uint256 b0 = token0.balanceOf(swapper);
        uint256 b1 = token1.balanceOf(swapper);
        for (uint256 i; i < loops; ++i) {
            (, uint256 got,) = _swapChecked(swapper, startWith0, exactOut, n, 0);
            if (exactOut) {
                if (got != 0) _swapChecked(swapper, !startWith0, false, got, 0); // sell back what came out
            } else if (got != 0) {
                _swapChecked(swapper, !startWith0, false, got, 0);
            }
            vm.roll(block.number + 1);
        }
        // every round trip ends in the coin it started with: the other coin is back where it was or lower
        assertLe(token0.balanceOf(swapper), b0, "dust swaps gained token0");
        assertLe(token1.balanceOf(swapper), b1, "dust swaps gained token1");
    }

    // ------------------------------------------------------------------ 4. THE BIG AND THE SMALL SIDE BY SIDE

    /// A whale with a billion times a fish's shares: both earn the same per share, within the rounding bound; the
    /// fish's exit is not blocked by the whale.
    function testFuzz_billionToOne_feesInProportion(uint8 kind, uint256 fishSeed, uint256 churnSeed) public {
        _setUpKind(kind);
        _join(alice, _minFirst() * 1000);
        uint256 fish = _logPick(fishSeed, 1, 1e20);
        uint256 whale = fish * 1e9;
        _join(bob, fish);
        _join(carol, whale);
        for (uint256 i; i < 6; ++i) {
            (uint256 r0, uint256 r1) = _inRange();
            uint256 cut = 10 + (uint256(keccak256(abi.encode(churnSeed, i))) % 90); // 1% to 10% of the range
            _swapChecked(swapper, true, false, r0 * cut / 1000 + 1, 0);
            _swapChecked(swapper, false, false, r1 * cut / 1000 + 1, 0);
            vm.roll(block.number + 1);
        }
        _settleNow();
        (,, uint256 per0, uint256 per1) = _holdings();
        (uint256 f0, uint256 f1) = _exitChecked(bob, fish);
        (uint256 w0, uint256 w1) = _exitChecked(carol, whale);
        uint256 fair0 = w0 / 1e9;
        uint256 fair1 = w1 / 1e9;
        assertLe(f0, fair0 + 3, "fish got more token0 per share than the whale");
        assertLe(f1, fair1 + 3, "fish got more token1 per share than the whale");
        assertGe(f0 + per0 + 3, fair0, "fish got less token0 per share than the whale");
        assertGe(f1 + per1 + 3, fair1, "fish got less token1 per share than the whale");
        _exitAllChecked(alice);
        _assertSolvent();
    }

    /// A whale that joins after fees were earned but before anyone collected them, then leaves at once, gets back no
    /// more than it paid: the fees earned before it came stay with those who were there.
    function testFuzz_whaleJoiningBeforeACollect_takesNoEarlierFee(uint8 kind, uint256 whaleSeed, uint256 churn)
        public
    {
        _setUpKind(kind);
        uint256 depth = _minFirst() * 1e6;
        _join(alice, depth);
        for (uint256 i; i < 4; ++i) {
            (uint256 r0, uint256 r1) = _inRange();
            uint256 cut = 10 + (uint256(keccak256(abi.encode(churn, i))) % 200);
            _swapChecked(swapper, true, false, r0 * cut / 1000 + 1, 0);
            _swapChecked(swapper, false, false, r1 * cut / 1000 + 1, 0);
        }
        uint256 whale = _logPick(whaleSeed, 1, 1e29);
        (bool ok, uint256 p0, uint256 p1, bytes4 why) = _tryJoin(carol, whale);
        if (!ok) {
            assertTrue(why == IMandate.PoolPriceOff.selector || why == IMandate.OverCapacity.selector);
            return;
        }
        vm.prank(carol);
        (uint256 o0, uint256 o1) = hook.exit(key, whale, 0, 0, carol, block.timestamp);
        assertLe(o0, p0, "whale took token0 earned before it came");
        assertLe(o1, p1, "whale took token1 earned before it came");
    }

    /// Measured, not a pass/fail on fairness: a whale that joins just before one swap and leaves just after takes its
    /// pro-rata share of that swap's fee (no hold time). It never takes more than that share.
    function test_jitWhale_takesItsProRataShareOfOneSwapsFee_andNoMore() public {
        _setUpKind(0);
        uint256 depth = _minFirst() * 1e6;
        _join(alice, depth);
        uint256 whale = depth * 99; // 99% of the pool
        (uint256 p0, uint256 p1) = _join(carol, whale);
        (uint256 r0,) = _inRange();
        uint256 s0 = token0.balanceOf(swapper);
        uint256 s1 = token1.balanceOf(swapper);
        (, uint256 got,) = _swapChecked(swapper, true, false, r0 / 10, 0);
        _swapChecked(swapper, false, false, got, 0); // there and back: the swapper's loss is the fee
        uint256 swapperLoss = _value(s0, s1) - _value(token0.balanceOf(swapper), token1.balanceOf(swapper));
        vm.prank(carol);
        (uint256 o0, uint256 o1) = hook.exit(key, whale, 0, 0, carol, block.timestamp);
        uint256 gain = _value(o0, o1) > _value(p0, p1) ? _value(o0, o1) - _value(p0, p1) : 0;
        console.log("swapper's round-trip loss (raw token1 value)", swapperLoss);
        console.log("JIT whale's gain at 99% of the shares      ", gain);
        assertLe(gain, swapperLoss * whale / (depth + whale) + 2, "the whale took more than its share of the fee");
    }

    // ------------------------------------------------------------------ 5. THIN POOL, WHALE SWAP

    function testFuzz_thinPool_whaleSwap_fillsTheRange_feeCapped_rangeComesBack_exitsWork(
        uint8 kind,
        bool zf1,
        bool exactOut,
        uint256 sizeSeed
    ) public {
        _setUpKind(kind);
        _join(alice, _minFirst());
        (uint256 r0, uint256 r1) = _inRange();
        uint256 inRangeOut = zf1 ? r1 : r0;
        uint256 size = _logPick(sizeSeed, 1e6, 1e36);
        (, uint256 got,) = _swapChecked(swapper, zf1, exactOut, size, 0);
        assertLe(got, inRangeOut + 1);
        // the next block's first swap runs the hook's rule, and never stops the swap
        vm.roll(block.number + 1);
        _swapChecked(swapper, !zf1, false, 1000, 0);
        vm.roll(block.number + 1);
        _settleNow();
        _exitAllChecked(alice);
        _assertSolvent();
    }

    /// One concrete whale swap on the thinnest pool, measured and printed: what the range held, what came out, the fee,
    /// where the next block's first swap put the range.
    function test_thinPool_millionTimesThePool_measured() public {
        _setUpKind(0);
        uint256 first = _minFirst();
        _join(alice, first);
        (uint256 r0, uint256 r1) = _inRange();
        Store.Book memory b = hook.bookOf(id);
        console.log("least first deposit, shares:", first);
        console.log("range holds token0, token1:", r0, r1);
        (uint256 paid, uint256 got, uint24 fee) = _swapChecked(swapper, true, false, r0 * 1e6, 0);
        console.log("whale swap token0 in, token1 out, fee pips:", paid, got, fee);
        assertLe(got, r1 + 1);
        (, int24 tickAfter) = _poolPrice();
        console.log("pool tick after; Chainlink tick:");
        console.logInt(tickAfter);
        console.logInt(_refTick());
        vm.roll(block.number + 1);
        vm.recordLogs();
        _swapChecked(swapper, false, false, 1000, 0);
        Store.Book memory a = hook.bookOf(id);
        console.log("range before -> after the next block's first swap:");
        console.logInt(b.lower);
        console.logInt(a.lower);
        console.log("movedBlock", a.movedBlock);
        vm.roll(block.number + 1);
        _settleNow();
        (uint256 o0, uint256 o1) = _exitAllChecked(alice);
        console.log("first depositor's exit token0, token1:", o0, o1);
    }

    // ------------------------------------------------------------------ 6. HEAVY POOL, DUST SWAP

    function testFuzz_heavyPool_dustSwap_completesAndNeverPaysOutMore(
        uint8 kind,
        uint256 depthSeed,
        uint256 n,
        bool zf1,
        bool exactOut
    ) public {
        _setUpKind(kind);
        _join(alice, _logPick(depthSeed, 1e27, 1e29));
        n = bound(n, 1, 1e6);
        _swapChecked(swapper, zf1, exactOut, n, 0);
        _assertSolvent();
    }

    /// Printed for the pages: on an ETH/USDC-like pool, what the smallest swaps return.
    function test_heavyPool_smallestSwaps_measured() public {
        _setUpKind(0);
        _join(alice, 1e24);
        uint256[6] memory ns = [uint256(1), 2, 3, 10, 1000, 1e9];
        for (uint256 i; i < ns.length; ++i) {
            (uint256 p0, uint256 g1,) = _swapChecked(swapper, true, false, ns[i], 0);
            (uint256 p1, uint256 g0,) = _swapChecked(swapper, false, false, ns[i], 0);
            console.log("n, token0 in -> token1 out:", ns[i], p0, g1);
            console.log("n, token1 in -> token0 out:", ns[i], p1, g0);
        }
    }
}
