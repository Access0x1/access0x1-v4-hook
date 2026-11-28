// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {Range} from "../src/libraries/Range.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";

/// Plan 16, D2 (review findings 2 and 6), from the outside: the range is placed by what the pool holds, never as pairs
/// with a rest left idle. The rule moves the range only when the price has left it by a grid step or more; a floating
/// pool is first set to Chainlink's price by the hook's own swap, which moves no coin; a curator signs a WIDTH and the
/// hook places it. Every test drives the hook only through join, the router's swaps, steer and the book's view.
/// From the review's T4a, T4b, T9a and T9c (toolkit knowledge/the-hook/review-2026-11-27).
contract MandateReviewPlaceTest is Fixture {
    using PoolIdLibrary for PoolKey;

    uint256 constant CURATOR_KEY = 0xC0FFEE;
    uint256 constant Q96 = 2 ** 96;
    address swapper = makeAddr("swapper");

    /// The signed width's type string, written out here and not read from the hook, so a change on one side shows.
    bytes32 constant WIDTH_TYPEHASH =
        keccak256("Width(bytes32 pool,int24 width,address sender,uint256 nonce,uint256 deadline)");

    function setUp() public override {
        super.setUp();
        curator = vm.addr(CURATOR_KEY);
        _fund(alice);
        _fund(bob);
        _fundSwapper(swapper);
        _fundSwapper(stranger);
    }

    // ---------------------------------------------------------------- what is measured

    /// a0 of token0 and a1 of token1, valued in token1 at a sqrt price
    function _value(uint160 sqrtP, uint256 a0, uint256 a1) internal pure returns (uint256) {
        return FullMath.mulDiv(FullMath.mulDiv(a0, sqrtP, Q96), sqrtP, Q96) + a1;
    }

    /// what the hook's range holds at a sqrt price (rounded down)
    function _inRange(uint160 sqrtP) internal view returns (uint256 a0, uint256 a1) {
        Store.Book memory b = hook.bookOf(id);
        return Range.amountsAt(sqrtP, b.lower, b.upper, _rangeLiquidity());
    }

    function _idleValue(uint160 sqrtP) internal view returns (uint256) {
        Store.Book memory b = hook.bookOf(id);
        return _value(sqrtP, b.idle0, b.idle1);
    }

    /// "One grid step's worth of one coin": the coin a range of the range's liquidity holds over one spacing next to
    /// the price. Below the price it is token1, L x (sqrtP - sqrtP x 1.0001^(-spacing/2)); above it is token0 of the same
    /// value at the price. So one number, in token1.
    function _step(uint160 sqrtP, int24 spacing) internal view returns (uint256) {
        uint256 below = FullMath.mulDiv(sqrtP, TickMath.getSqrtPriceAtTick(-spacing), Q96);
        return FullMath.mulDiv(_rangeLiquidity(), sqrtP - below, Q96);
    }

    /// v4's own rounding, the only slack allowed on top of a grid step: one unit of liquidity (worth at most 2 x
    /// sqrtP / 2^96 in token1, both coins) and two wei of each coin (the wei kept back, the cost rounded up).
    function _rounding(uint160 sqrtP) internal pure returns (uint256) {
        return _value(sqrtP, 2, 2) + 2 * uint256(sqrtP) / Q96 + 2;
    }

    function _poolValueInRange(uint160 sqrtP) internal view returns (uint256 inRange, uint256 all) {
        (uint256 a0, uint256 a1) = _inRange(sqrtP);
        inRange = _value(sqrtP, a0, a1);
        all = inRange + _idleValue(sqrtP);
    }

    function _floor(int24 tick, int24 spacing) internal pure returns (int24) {
        int24 q = tick / spacing;
        if (tick % spacing < 0) q -= 1;
        return q * spacing;
    }

    /// The range is next to tick t: not a grid step or more away from it (the rule would not be due).
    function _nextTo(int24 t, int24 spacing) internal view returns (bool) {
        Store.Book memory b = hook.bookOf(id);
        int24 g = _floor(t, spacing);
        return b.upper >= g && b.lower <= g + spacing;
    }

    // ---------------------------------------------------------------- how it is driven

    /// The first swap of a new block, as small as a swap gets: one unit, its limit one step past the pool's price,
    /// so it moves (almost) nothing itself and only asks the rule.
    function _nudge(bool zeroForOne) internal {
        vm.roll(block.number + 1);
        (uint160 p,) = _poolPrice();
        vm.prank(swapper);
        router.swap(
            key, SwapParams({zeroForOne: zeroForOne, amountSpecified: -1, sqrtPriceLimitX96: zeroForOne ? p - 1 : p + 1}), _plain(), ""
        );
    }

    function _signWidth(int24 width, address sender, uint256 nonce, uint256 deadline) internal view returns (bytes memory) {
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("Mandate"),
                keccak256("1"),
                block.chainid,
                address(hook)
            )
        );
        bytes32 data = keccak256(abi.encode(WIDTH_TYPEHASH, PoolId.unwrap(id), width, sender, nonce, deadline));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(CURATOR_KEY, keccak256(abi.encodePacked("\x19\x01", domain, data)));
        return abi.encodePacked(r, s, v);
    }

    /// STEER by a signed width: steer(key, width, sender, deadline, signature). Called by its selector so this file
    /// compiles against a hook that has no such verb (the code before the fix), where every call simply fails.
    function _steer(int24 signedWidth, int24 sentWidth) internal returns (bool ok, bytes memory why) {
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _signWidth(signedWidth, address(0), hook.bookOf(id).nonce, deadline);
        (ok, why) = address(hook).call(
            abi.encodeWithSignature(
                "steer((address,address,uint24,int24,address),int24,address,uint256,bytes)",
                key,
                sentWidth,
                address(0),
                deadline,
                sig
            )
        );
    }

    function _steerOk(int24 width) internal {
        (bool ok, bytes memory why) = _steer(width, width);
        if (!ok) {
            emit log_named_bytes("steer refused", why);
            fail();
        }
    }

    /// A pool with the fixture's settings, its first deposit honest, its range earning a little.
    function _funded() internal {
        _open(); // range -600..600, spacing 60
        _join(alice, 1e18);
        _churn(swapper, 1e15, 2);
    }

    function _gap(uint256 a, uint256 b) internal pure returns (uint256) {
        return a > b ? a - b : b - a;
    }

    /// Funded, and fees in both coins of a third of the pool's size: once the market has left the range the pool holds
    /// both in earnest (D11a: a pool whose other coin is worth under a grid step is never reset)
    function _bothCoins() internal {
        _funded();
        _feesInBothCoins(1e16);
    }

    // ---------------------------------------------------------------- T4b: one gap wider than half the range

    /// Chainlink gaps 700 ticks, the market follows through the whole range (it holds only token1 now), and the next
    /// block's first swap asks the rule: the range is placed by what the pool holds, under the price, with all of it.
    function test_place_afterA700TickGap_atLeast99PercentOfThePoolIsInTheRange() public {
        _funded();
        _chainlinkAt(700);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        _nudge(true);

        uint160 ref = source.sqrtPriceX96();
        (uint256 inRange, uint256 all) = _poolValueInRange(ref);
        emit log_named_uint("value in the range at Chainlink's price (token1)", inRange);
        emit log_named_uint("value of the pool at Chainlink's price (token1)", all);
        // MUST NEVER HAPPEN: a move leaves a funded pool's money idle (the review measured under a thousandth in range)
        assertGe(inRange * 100, all * 99, "under 99% of the pool's value is in the range");
        assertGt(_rangeLiquidity(), 0);
        assertTrue(_nextTo(700, SPACING), "the range is not next to the price");
        assertLe(_idleValue(ref), _step(ref, SPACING) + _rounding(ref), "more than one grid step's worth stays idle");
    }

    /// The same pool then takes a swap back into its range and holds both coins again; inside the range it stays put.
    function test_place_afterTheGap_aSwapBackMakesTheRangeHoldBothCoinsAgain_andTheRangeStays() public {
        _funded();
        _chainlinkAt(700);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        _nudge(true);
        Store.Book memory placed = hook.bookOf(id);

        _swap(stranger, true, 1e16); // the price comes back down into the range
        (uint160 p, int24 tick) = _poolPrice();
        assertGe(tick, placed.lower);
        assertLt(tick, placed.upper);
        (uint256 a0, uint256 a1) = _inRange(p);
        // MUST NEVER HAPPEN: a pool whose price is back inside its range holds only one coin there
        assertGt(a0, 0, "no token0 in the range");
        assertGt(a1, 0, "no token1 in the range");

        _nudge(true); // the next block's first swap: the price is inside the range, the rule leaves it alone
        Store.Book memory after_ = hook.bookOf(id);
        assertEq(after_.lower, placed.lower);
        assertEq(after_.upper, placed.upper);
    }

    // ---------------------------------------------------------------- T4a, T9c: a one-coin pool

    /// Wherever the market jumps beyond the range, either way, the pool holds one coin; the next block's first swap
    /// places a range that holds it: liquidity above 0, at least 99% of the value in it, at most a grid step idle.
    function testFuzz_place_aOneCoinPool_alwaysGetsARangeThatHoldsIt(uint256 jump, bool up) public {
        _funded();
        int24 move = int24(int256(bound(jump, 700, 20_000)));
        int24 to = up ? move : -move;
        _chainlinkAt(to);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        _nudge(up); // a swap toward the old range, the smallest there is

        uint160 ref = source.sqrtPriceX96();
        // MUST NEVER HAPPEN: a pool that holds one coin is left with no range (review finding 2: "for good")
        assertGt(_rangeLiquidity(), 0, "no range");
        (uint256 inRange, uint256 all) = _poolValueInRange(ref);
        assertGe(inRange * 100, all * 99, "under 99% of the pool's value is in the range");
        assertTrue(_nextTo(to, SPACING), "the range is not next to the price");
        assertLe(_idleValue(ref), _step(ref, SPACING) + _rounding(ref), "more than one grid step's worth stays idle");
    }

    // ---------------------------------------------------------------- inside the range: never moved

    /// Chainlink moves 300 ticks and the market follows: the price is still inside the range, which holds everything
    /// already. The rule leaves it alone (re-centring it is what stranded the money).
    function test_rule_whileThePriceIsInsideTheRange_theRangeIsLeftAlone() public {
        _funded();
        _chainlinkAt(300);
        _arbitrage(swapper);
        _nudge(true);
        Store.Book memory b = hook.bookOf(id);
        // MUST NEVER HAPPEN: the range moves while the price is inside it
        assertEq(b.lower, -600);
        assertEq(b.upper, 600);
    }

    function testFuzz_rule_whileThePriceIsInsideTheRange_theRangeNeverMoves(int24 tick, bool zeroForOne, uint8 blocks)
        public
    {
        _funded();
        tick = int24(bound(tick, -599, 599));
        _chainlinkAt(tick);
        _arbitrage(swapper);
        for (uint256 i; i < bound(blocks, 1, 4); ++i) {
            (, int24 now_) = _poolPrice();
            if (now_ <= -599 || now_ >= 599) break; // a nudge from the very edge could step out of the range
            _nudge(zeroForOne);
            zeroForOne = !zeroForOne;
        }
        Store.Book memory b = hook.bookOf(id);
        // MUST NEVER HAPPEN: the range moves while the price is inside it
        assertEq(b.lower, -600);
        assertEq(b.upper, 600);
    }

    // ---------------------------------------------------------------- a floating pool

    /// After the market left the range there is no liquidity at the price: anyone moves the price for nothing. The
    /// rule then looks at Chainlink's tick, the hook's own swap sets the pool's price to Chainlink's and moves no
    /// coin, and the range is placed there, next to it. A range next to the price is then not due again. Both ways.
    function test_place_aFloatingPool_isSetToChainlinksPriceByTheHooksOwnSwap_andNoCoinMoves_up() public {
        _floating(1);
    }

    function test_place_aFloatingPool_isSetToChainlinksPriceByTheHooksOwnSwap_andNoCoinMoves_down() public {
        _floating(-1);
    }

    function _floating(int24 sign) internal {
        // the range earns fees in both coins, so the pool holds both in earnest once the market has left the range. A
        // pool that holds one coin is never reset (fix rounds D11, D11a; test/Mandate.review2.t.sol)
        _bothCoins();
        _chainlinkAt(2000 * sign);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        // the same block: a stranger moves the empty price 1,000 ticks further, for nothing
        vm.prank(stranger);
        router.swap(
            key,
            SwapParams({zeroForOne: sign < 0, amountSpecified: -1, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(3000 * sign)}),
            _plain(),
            ""
        );
        (, int24 pushed) = _poolPrice();
        assertEq(pushed, 3000 * sign);
        assertEq(StateLibrary.getLiquidity(manager, id), 0, "control: the pool floats");

        uint160 ref = source.sqrtPriceX96();
        (uint256 inBefore,) = _poolValueInRange(ref);
        uint256 valueBefore = inBefore + _idleValue(ref);
        uint256 held0 = token0.balanceOf(address(manager));
        uint256 held1 = token1.balanceOf(address(manager));
        uint256 swapper0 = token0.balanceOf(swapper);
        uint256 swapper1 = token1.balanceOf(swapper);

        // the next block's first swap: one unit toward the old range, its limit at 1990 ticks, between Chainlink's
        // 2000 and where the range goes
        vm.roll(block.number + 1);
        vm.recordLogs();
        vm.prank(swapper);
        router.swap(
            key,
            SwapParams({zeroForOne: sign > 0, amountSpecified: -1, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(1990 * sign)}),
            _plain(),
            ""
        );
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 swapSig = keccak256("Swap(bytes32,address,int128,int128,uint160,uint128,int24,uint24)");
        bool reset;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(manager) || logs[i].topics[0] != swapSig) continue;
            if (address(uint160(uint256(logs[i].topics[2]))) != address(hook)) continue;
            (int128 a0, int128 a1, uint160 landed,,,) =
                abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
            // MUST NEVER HAPPEN: the hook's own swap takes or gives a coin, or lands anywhere but Chainlink's price
            assertEq(a0, 0, "the hook's swap moved token0");
            assertEq(a1, 0, "the hook's swap moved token1");
            assertEq(landed, ref, "the hook's swap did not land on Chainlink's price");
            reset = true;
        }
        assertTrue(reset, "the hook did not set the floating pool's price");
        // nothing else moved but the asking swap's own one unit, which may trade with the range just placed (the pool
        // holds both coins in earnest, D11a, so the range reaches the price)
        assertLe(_gap(token0.balanceOf(address(manager)), held0), 1, "a coin moved");
        assertLe(_gap(token1.balanceOf(address(manager)), held1), 1, "a coin moved");
        assertLe(_gap(token0.balanceOf(swapper), swapper0), 1);
        assertLe(_gap(token1.balanceOf(swapper), swapper1), 1);
        // the range is placed next to Chainlink's price, with everything the pool holds
        assertTrue(_nextTo(2000 * sign, SPACING), "the range is not next to Chainlink's price");
        assertGt(_rangeLiquidity(), 0);
        (uint256 inAfter,) = _poolValueInRange(ref);
        assertGe(inAfter + _idleValue(ref) + _rounding(ref), valueBefore, "the pool's value fell in the move");
        // what stays idle is under one grid step's worth (the invariant's bound; with fees of a third of the pool in
        // both coins the remainder is 1.5% of the value here, not the under-1% of a pool holding one coin)
        assertLe(_idleValue(ref), _step(ref, SPACING) + _rounding(ref), "more than one grid step's worth stays idle");

        // the next block: the price (1990) floats beside a range next to Chainlink's 2000. Not due: nothing moves.
        Store.Book memory placed = hook.bookOf(id);
        vm.recordLogs();
        _nudge(sign > 0);
        logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            // MUST NEVER HAPPEN: a range already next to the price is moved again
            assertTrue(logs[i].emitter != address(hook) || logs[i].topics[0] != IMandate.Moved.selector, "moved again");
        }
        assertEq(hook.bookOf(id).lower, placed.lower);

        _pushedAgainNothingMoves(sign, placed.lower);
    }

    /// A stranger pushes the floating price 1,000 ticks away again, for nothing. While it floats the rule looks at
    /// Chainlink's tick, which the range is still next to: the next block's first swap moves nothing.
    function _pushedAgainNothingMoves(int24 sign, int24 placedLower) internal {
        vm.prank(stranger);
        router.swap(
            key,
            SwapParams({zeroForOne: sign < 0, amountSpecified: -1, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(3000 * sign)}),
            _plain(),
            ""
        );
        vm.roll(block.number + 1);
        vm.recordLogs();
        vm.prank(swapper);
        router.swap(
            key,
            SwapParams({zeroForOne: sign > 0, amountSpecified: -1, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(1990 * sign)}),
            _plain(),
            ""
        );
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            // MUST NEVER HAPPEN: a price nobody holds liquidity at decides where the range goes
            assertTrue(logs[i].emitter != address(hook) || logs[i].topics[0] != IMandate.Moved.selector, "moved by a floating price");
        }
        assertEq(hook.bookOf(id).lower, placedLower);
    }

    /// The swap that asks the rule is the market's arbitrage, its limit exactly at Chainlink's price (as a router sends
    /// it). Setting the floating price there first would leave the swap nowhere to go, and v4 would refuse it
    /// (PriceLimitAlreadyExceeded). So that move waits: it is skipped with PoolPriceOff, the arbitrage goes through to
    /// Chainlink's price, and the next block's first swap moves the range there.
    function test_place_aFloatingPool_theArbitrageToChainlinkIsNeverRefused_andTheNextBlockMoves() public {
        _bothCoins(); // both coins held in earnest (a one-coin pool is never reset, fix rounds D11, D11a)
        _chainlinkAt(2000);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        vm.prank(stranger);
        router.swap(
            key, SwapParams({zeroForOne: false, amountSpecified: -1, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(3000)}), _plain(), ""
        );
        vm.roll(block.number + 1);
        vm.expectEmit(address(hook));
        emit IMandate.RecentreSkipped(id, IMandate.PoolPriceOff.selector);
        // MUST NEVER HAPPEN: the rule makes v4 refuse the swap that asked it
        _arbitrage(swapper);
        (uint160 p,) = _poolPrice();
        assertEq(p, source.sqrtPriceX96(), "the arbitrage did not reach Chainlink's price");
        assertEq(hook.bookOf(id).lower, -600, "the move did not wait");
        _nudge(true);
        assertTrue(_nextTo(2000, SPACING), "the next block's first swap did not move the range");
    }

    /// Gate G-F1: a limit order in the way of the hook's own swap. The swap would trade it, so the move is skipped
    /// with PoolPriceOff, the order is untouched by the hook, and the swap that asked the rule still goes through.
    function test_place_aFloatingPoolWithALimitOrderInTheWay_theMoveIsSkipped_andTheSwapGoesThrough() public {
        _bothCoins(); // both coins held in earnest (a one-coin pool is never reset, fix rounds D11, D11a)
        _chainlinkAt(2000);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        vm.prank(stranger);
        router.swap(
            key, SwapParams({zeroForOne: false, amountSpecified: -1, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(3000)}), _plain(), ""
        );
        vm.prank(bob);
        hook.place(key, 2400, false, 1e15); // buys token0 with token1 between Chainlink's price and the pool's
        Store.Book memory before = hook.bookOf(id);

        vm.roll(block.number + 1);
        vm.expectEmit(address(hook));
        emit IMandate.RecentreSkipped(id, IMandate.PoolPriceOff.selector);
        vm.prank(swapper);
        router.swap(
            key, SwapParams({zeroForOne: true, amountSpecified: -1e12, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(2500)}), _plain(), ""
        );
        Store.Book memory after_ = hook.bookOf(id);
        // MUST NEVER HAPPEN: the hook's price-setting swap trades through someone's order
        assertEq(after_.lower, before.lower, "the range moved");
        assertEq(after_.upper, before.upper);
        (, int24 tick) = _poolPrice();
        assertEq(tick, 2500, "the swap that asked the rule did not go through");
    }

    /// The same with the order right next to Chainlink's price (1980 to 2040), and the swap that asks the rule aimed
    /// past Chainlink's price, so the only thing that can refuse the move is the hook's own swap trading one unit into
    /// the order. The move is skipped with PoolPriceOff, the range and the order stay, the swap goes through.
    function test_place_aFloatingPoolWithALimitOrderNextToChainlink_theHooksSwapTouchesIt_andTheMoveIsSkipped() public {
        _bothCoins(); // both coins held in earnest (a one-coin pool is never reset, fix rounds D11, D11a)
        _chainlinkAt(2000);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        vm.prank(stranger);
        router.swap(
            key, SwapParams({zeroForOne: false, amountSpecified: -1, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(3000)}), _plain(), ""
        );
        vm.prank(bob);
        hook.place(key, 1980, false, 1e15);
        Store.Book memory before = hook.bookOf(id);
        uint256 held0 = token0.balanceOf(address(manager));
        uint256 held1 = token1.balanceOf(address(manager));

        vm.roll(block.number + 1);
        vm.expectEmit(address(hook));
        emit IMandate.RecentreSkipped(id, IMandate.PoolPriceOff.selector);
        vm.prank(swapper);
        router.swap(
            key, SwapParams({zeroForOne: true, amountSpecified: -1, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(1900)}), _plain(), ""
        );
        Store.Book memory after_ = hook.bookOf(id);
        // MUST NEVER HAPPEN: a move goes on after the hook's own swap took or gave a coin
        assertEq(after_.lower, before.lower, "the range moved");
        assertEq(after_.upper, before.upper);
        assertEq(after_.idle0, before.idle0);
        assertEq(after_.idle1, before.idle1);
        assertEq(token0.balanceOf(address(manager)), held0 + 1, "only the swap's own unit came in");
        assertEq(token1.balanceOf(address(manager)) <= held1, true);
    }

    // ---------------------------------------------------------------- a move forgets no coin

    /// Any price inside the range (any split of the two coins), Chainlink agreeing, any width signed: after the move,
    /// what the hook holds as claims at the PoolManager is exactly what its book says is idle (no order, no wait, no
    /// fee here), and the sole provider leaving takes everything but the locked first shares' part.
    function testFuzz_place_aMoveForgetsNoCoin(uint256 amount, bool zeroForOne, uint256 widthSeed) public {
        _open();
        _join(alice, 1e18);
        vm.prank(swapper);
        router.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(bound(amount, 1, 1e30)),
                sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(zeroForOne ? int24(-540) : int24(540))
            }),
            _plain(),
            ""
        );
        (uint160 p,) = _poolPrice();
        source.set(p, block.timestamp);
        vm.roll(block.number + 1);
        _steerOk(int24(int256(bound(widthSeed, 10, 100))) * SPACING);

        Store.Book memory b = hook.bookOf(id);
        uint256 claims0 = manager.balanceOf(address(hook), uint256(uint160(address(token0))));
        uint256 claims1 = manager.balanceOf(address(hook), uint256(uint160(address(token1))));
        // MUST NEVER HAPPEN: a move leaves coin at the hook that its book no longer counts (nobody could take it out)
        assertEq(claims0, b.idle0, "token0 held but not booked");
        assertEq(claims1, b.idle1, "token1 held but not booked");

        _exit(alice, _shares(alice));
        b = hook.bookOf(id);
        assertEq(manager.balanceOf(address(hook), uint256(uint160(address(token0)))), b.idle0);
        assertEq(manager.balanceOf(address(hook), uint256(uint160(address(token1)))), b.idle1);
    }

    // ---------------------------------------------------------------- STEER signs a width

    /// The curator signs a width; the hook places it by what the pool holds. A balanced pool gets the centred range.
    function test_steer_aSignedWidthIsPlacedByTheHook() public {
        _open();
        _join(alice, 1e18);
        vm.roll(block.number + 1);
        vm.expectEmit(address(hook));
        emit IMandate.Moved(id, -300, 300, true);
        _steerOk(600);
        Store.Book memory b = hook.bookOf(id);
        assertEq(b.lower, -300, "a balanced pool gets the centred range");
        assertEq(b.upper, 300);
        assertEq(b.nonce, 1);
        uint160 p = PRICE_ONE;
        // MUST NEVER HAPPEN: a signed move leaves more than a grid step's worth idle
        assertLe(_idleValue(p), _step(p, SPACING) + _rounding(p));
    }

    /// The width is the curator's only choice and it is bounded: under widthMin, over widthMax or off the grid is
    /// OutOfBounds, though signed; a signature over one width does not move another.
    function test_steer_theWidthIsBounded_andSigned() public {
        _open();
        _join(alice, 1e18);
        vm.roll(block.number + 1);
        int24[3] memory bad = [int24(540), int24(6060), int24(630)];
        for (uint256 i; i < 3; ++i) {
            (bool ok, bytes memory why) = _steer(bad[i], bad[i]);
            // MUST NEVER HAPPEN: a signed width outside the pool's bounds is placed
            assertFalse(ok, "a width outside the bounds was placed");
            assertEq(bytes4(why), IMandate.OutOfBounds.selector);
        }
        (bool okOther, bytes memory whyOther) = _steer(600, 1200);
        // MUST NEVER HAPPEN: a signature over one width moves the range to another
        assertFalse(okOther, "a signature over 600 placed 1200");
        assertEq(bytes4(whyOther), IMandate.BadSignature.selector);
        Store.Book memory b = hook.bookOf(id);
        assertEq(b.lower, -600);
        assertEq(b.upper, 600);
    }

    // ---------------------------------------------------------------- FUZZ: any split, width, spacing, place on the grid

    /// A pool of any spacing whose price sits anywhere in its range (so it holds the coins in any split, 0% to 100%);
    /// Chainlink agrees with it; the curator signs any width: after the move at most one grid step's worth is idle,
    /// the range holds liquidity and it is next to the price.
    function testFuzz_place_afterEveryMove_atMostOneGridStepIsIdle(uint8 spacingSeed, uint256 placeSeed, uint256 widthSeed)
        public
    {
        int24[4] memory spacings = [int24(1), int24(10), int24(60), int24(200)];
        int24 s = spacings[spacingSeed % 4];
        key = _keyWith(FEE, s);
        id = key.toId();
        Store.Settings memory set = _settings();
        (set.offsetMax, set.widthMin, set.widthMax) = (s, 3 * s, 400 * s);
        _openPool(key, set, 20 * s);
        _join(alice, 1e18);
        Store.Book memory b = hook.bookOf(id);
        // the price anywhere in the range, edges included: the split of the holdings goes from all token0 to all token1
        uint160 sqrtA = TickMath.getSqrtPriceAtTick(b.lower);
        uint160 sqrtB = TickMath.getSqrtPriceAtTick(b.upper);
        uint160 target = uint160(sqrtA + (uint256(sqrtB - sqrtA) * bound(placeSeed, 0, 1e6)) / 1e6);
        (uint160 spot,) = _poolPrice();
        if (target != spot) {
            vm.prank(swapper);
            router.swap(key, SwapParams({zeroForOne: target < spot, amountSpecified: -1e30, sqrtPriceLimitX96: target}), _plain(), "");
        }
        (spot,) = _poolPrice();
        source.set(spot, block.timestamp); // Chainlink agrees with the pool
        int24 width = int24(int256(bound(widthSeed, 3, 400))) * s;

        vm.roll(block.number + 1);
        _steerOk(width);
        b = hook.bookOf(id);
        (uint160 p, int24 tick) = _poolPrice();
        assertEq(b.upper - b.lower, width);
        // judged at the price's own tick too: a price exactly on a crossed tick reads one tick under it in slot0, and a
        // one-coin pool is placed by the price (fix round D11)
        assertTrue(_nextTo(tick, s) || _nextTo(TickMath.getTickAtSqrtPrice(p), s), "the range is not next to the price");
        assertGt(_rangeLiquidity(), 0);
        // MUST NEVER HAPPEN: a move leaves more than one grid step's worth of one coin idle
        assertLe(_idleValue(p), _step(p, s) + _rounding(p), "more than one grid step's worth stays idle");
    }
}
