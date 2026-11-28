// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {SwapParams, ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolDonateTest} from "@uniswap/v4-core/src/test/PoolDonateTest.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {Range} from "../src/libraries/Range.sol";

/// Fix round S11 (plan 16, part H, decisions D10 to D14): the second cold review's findings R2-1 to R2-5, each turned
/// into what MUST hold. The reviewer's tests (review-2, tree 77a3c71) passed exactly when the fault showed; here each
/// one fails while the fault is there, with the reviewer's own number as the bound to beat. Every test drives the hook
/// only from the outside: OPEN, JOIN, exit, steer, place, park, the book's view and swaps through v4's own test routers.
abstract contract Review2Base is Fixture {
    using PoolIdLibrary for PoolKey;

    uint256 constant CURATOR_KEY = 0xC0FFEE;
    uint256 constant Q96 = 2 ** 96;
    address swapper = makeAddr("swapper");
    PoolModifyLiquidityTest lp;

    bytes32 constant WIDTH_TYPEHASH =
        keccak256("Width(bytes32 pool,int24 width,address sender,uint256 nonce,uint256 deadline)");
    bytes32 constant SWAP_EVENT = keccak256("Swap(bytes32,address,int128,int128,uint160,uint128,int24,uint24)");

    function setUp() public virtual override {
        super.setUp();
        curator = vm.addr(CURATOR_KEY);
        lp = new PoolModifyLiquidityTest(manager);
        _fund(alice);
        _fund(bob);
        _fund(stranger);
        _fundSwapper(swapper);
        _fundSwapper(stranger);
        vm.startPrank(stranger);
        token0.approve(address(lp), type(uint256).max);
        token1.approve(address(lp), type(uint256).max);
        vm.stopPrank();
    }

    function _signWidth(PoolId pid, int24 width, address sender, uint256 nonce, uint256 deadline)
        internal
        view
        returns (bytes memory)
    {
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("Mandate"),
                keccak256("1"),
                block.chainid,
                address(hook)
            )
        );
        bytes32 data = keccak256(abi.encode(WIDTH_TYPEHASH, PoolId.unwrap(pid), width, sender, nonce, deadline));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(CURATOR_KEY, keccak256(abi.encodePacked("\x19\x01", domain, data)));
        return abi.encodePacked(r, s, v);
    }

    /// STEER by a width the curator signed for anyone (sender zero), sent by `by`.
    function _steer(address by, int24 width) internal returns (bool ok, bytes memory why) {
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _signWidth(id, width, address(0), hook.bookOf(id).nonce, deadline);
        PoolKey memory k = key;
        vm.prank(by);
        (ok, why) = address(hook).call(abi.encodeCall(hook.steer, (k, width, address(0), deadline, sig)));
    }

    /// The first swap of a new block: one unit up, its limit one step above the pool's price. It crosses nothing.
    function _nudgeUp() internal {
        vm.roll(block.number + 1);
        (uint160 p,) = _poolPrice();
        vm.prank(swapper);
        router.swap(key, SwapParams({zeroForOne: false, amountSpecified: -1, sqrtPriceLimitX96: p + 1}), _plain(), "");
    }

    function _countMoved(Vm.Log[] memory logs) internal view returns (uint256 n) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(hook) && logs[i].topics[0] == IMandate.Moved.selector) ++n;
        }
    }

    function _skippedWith(Vm.Log[] memory logs, bytes4 reason) internal view returns (bool) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(hook) && logs[i].topics[0] == IMandate.RecentreSkipped.selector) {
                if (bytes4(abi.decode(logs[i].data, (bytes4))) == reason) return true;
            }
        }
        return false;
    }

    /// True when the hook itself swapped (its price-setting swap) in these logs.
    function _hookSwapped(Vm.Log[] memory logs) internal view returns (bool) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(manager) || logs[i].topics[0] != SWAP_EVENT) continue;
            if (address(uint160(uint256(logs[i].topics[2]))) == address(hook)) return true;
        }
        return false;
    }

    function _wealth(address who) internal view returns (uint256) {
        // at Chainlink's price of the test (one raw unit for one raw unit) unless a test says otherwise
        return token0.balanceOf(who) + token1.balanceOf(who);
    }

    function _floor(int24 tick, int24 spacing) internal pure returns (int24) {
        int24 q = tick / spacing;
        if (tick % spacing < 0) q -= 1;
        return q * spacing;
    }

    function _min(int24 a, int24 b) internal pure returns (int24) {
        return a < b ? a : b;
    }

    function _max(int24 a, int24 b) internal pure returns (int24) {
        return a > b ? a : b;
    }

    function _refTick() internal view returns (int24) {
        return TickMath.getTickAtSqrtPrice(source.sqrtPriceX96());
    }

    /// a0 of token0 and a1 of token1, valued in token1 at a sqrt price
    function _value(uint160 sqrtP, uint256 a0, uint256 a1) internal pure returns (uint256) {
        return FullMath.mulDiv(FullMath.mulDiv(a0, sqrtP, Q96), sqrtP, Q96) + a1;
    }

    /// "One grid step's worth of one coin" at a sqrt price (as test/Mandate.review.place.t.sol measures it), in token1.
    function _step(uint160 sqrtP, int24 spacing) internal view returns (uint256) {
        uint256 below = FullMath.mulDiv(sqrtP, TickMath.getSqrtPriceAtTick(-spacing), Q96);
        return FullMath.mulDiv(_rangeLiquidity(), sqrtP - below, Q96);
    }

    /// v4's own rounding: one unit of liquidity and two wei of each coin.
    function _rounding(uint160 sqrtP) internal pure returns (uint256) {
        return _value(sqrtP, 2, 2) + 2 * uint256(sqrtP) / Q96 + 2;
    }

    /// The pool holds one coin, its range on that coin's side of BOTH prices (the pool's and Chainlink's), next to the
    /// nearer one, with liquidity in it and at most a grid step's worth idle. `token1` names the coin.
    function _assertOneSide(bool token1, int24 poolTick, int24 refTick, string memory where) internal view {
        Store.Book memory b = hook.bookOf(id);
        assertGt(_rangeLiquidity(), 0, string.concat(where, ": no range"));
        if (token1) {
            assertEq(b.idle0, 0, string.concat(where, ": not a one-coin pool"));
            // MUST NEVER HAPPEN: a one-coin range reaches above either price (it would sell token1 under Chainlink's)
            assertLe(b.upper, poolTick, string.concat(where, ": the range straddles the pool's price"));
            assertLe(b.upper, refTick, string.concat(where, ": the range straddles Chainlink's price"));
            assertEq(b.upper, _floor(_min(poolTick, refTick), key.tickSpacing), string.concat(where, ": not next to the nearer price"));
            uint160 u = TickMath.getSqrtPriceAtTick(b.upper);
            assertLe(b.idle1, _step(u, key.tickSpacing) + _rounding(u), string.concat(where, ": more than a grid step idle"));
        } else {
            assertEq(b.idle1, 0, string.concat(where, ": not a one-coin pool"));
            // MUST NEVER HAPPEN: a one-coin range reaches below either price (it would sell token0 under Chainlink's)
            assertGt(b.lower, poolTick, string.concat(where, ": the range straddles the pool's price"));
            assertGt(b.lower, refTick, string.concat(where, ": the range straddles Chainlink's price"));
            assertEq(
                b.lower, _floor(_max(poolTick, refTick), key.tickSpacing) + key.tickSpacing, string.concat(where, ": not next to the nearer price")
            );
            uint160 l = TickMath.getSqrtPriceAtTick(b.lower);
            assertLe(_value(l, b.idle0, 0), _step(l, key.tickSpacing) + _rounding(l), string.concat(where, ": more than a grid step idle"));
        }
    }
}

/// ---------------------------------------------------------------- R2-1, D10: the move stays owed for MOVE_BLOCKS
/// blocks from the block it was first seen, so a dust swap cannot take it from the swaps behind it.
contract MandateReview2MoveTermTest is Review2Base {
    using PoolIdLibrary for PoolKey;

    uint24 constant BASE = 500;
    uint24 constant CAP = 10_000;
    uint24 constant GAP_SLOPE = 10;
    uint24 constant MOVE_SLOPE = 30;

    function setUp() public override {
        super.setUp();
        key = _keyWith(LPFeeLibrary.DYNAMIC_FEE_FLAG, SPACING);
        id = key.toId();
        Store.Settings memory s = _settings();
        (s.feeBase, s.feeCap, s.gapSlope, s.moveSlope, s.flow) = (BASE, CAP, GAP_SLOPE, MOVE_SLOPE, 1);
        _openPool(key, s, 1200);
        _join(alice, 1e21);
    }

    function _feeIn(Vm.Log[] memory logs) internal view returns (uint24 fee) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(manager) && logs[i].topics[0] == SWAP_EVENT) {
                (,,,,, fee) = abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
            }
        }
    }

    /// A swap toward Chainlink's price (no gap term on a flow-1 pool): only the base and the move term are paid.
    function _swapUp(address who, uint256 amountIn) internal returns (uint24 fee, uint256 out0) {
        vm.recordLogs();
        int256 a0 = _swap(who, false, amountIn).amount0();
        fee = _feeIn(vm.getRecordedLogs());
        out0 = uint256(a0);
    }

    /// The pool's last swap, then Chainlink moves 50 ticks two blocks on: the move is first seen in block `seen`.
    function _moveSeen() internal returns (uint256 seen) {
        _swap(swapper, true, 1e9);
        vm.roll(block.number + 2);
        _chainlinkAt(50);
        seen = block.number;
    }

    /// From the reviewer's R2-1 (there the real swap one block on paid 500 pips, 1,501 ppm of the swap more out).
    function test_D10_aDustSwapInTheBlockOfTheMove_doesNotTakeTheMoveTermFromTheNextBlocksSwap() public {
        _moveSeen();
        uint256 amountIn = 1e18;

        uint256 snap = vm.snapshotState();
        (uint24 feeHonest, uint256 outHonest) = _swapUp(swapper, amountIn);
        vm.revertToState(snap);

        (uint24 feeDust,) = _swapUp(stranger, 1000); // the dust swap, same block as the move
        vm.roll(block.number + 1);
        (uint24 feeNext, uint256 outNext) = _swapUp(stranger, amountIn);

        assertEq(feeHonest, BASE + 50 * MOVE_SLOPE, "control: the move is charged");
        assertEq(feeDust, BASE + 50 * MOVE_SLOPE, "the dust swap pays the move too");
        // MUST NEVER HAPPEN: a dust swap one block earlier lowers what the real swap pays (review: 2,000 to 500 pips)
        assertEq(feeNext, BASE + 50 * MOVE_SLOPE, "the real swap of the next block skipped the move term");
        // ... or lets it take more out than the honest swap (review: 1,497,008,232,790,784 raw more on 1e18 in)
        assertLe(outNext, outHonest, "the swap behind the dust got more out than the honest swap");
        emit log_named_uint("D10 fee of the swap behind the dust (pips)", feeNext);
        emit log_named_uint("D10 out of the honest swap (raw token0)", outHonest);
        emit log_named_uint("D10 out of the swap behind the dust (raw token0)", outNext);
    }

    /// The move is owed by the first swap of every block up to MOVE_BLOCKS (5) blocks from where it was seen, and is
    /// forgotten after: two blocks on and five blocks on it is still paid, six blocks on only the base.
    function test_D10_theMoveIsOwedTwoAndFiveBlocksOn_andForgottenSixBlocksOn() public {
        uint256 seen = _moveSeen();
        (uint24 feeDust,) = _swapUp(stranger, 1000);
        assertEq(feeDust, BASE + 50 * MOVE_SLOPE);
        uint24[3] memory fees;
        uint256[3] memory after_ = [uint256(2), 5, 6];
        for (uint256 i; i < 3; ++i) {
            uint256 snap = vm.snapshotState();
            vm.roll(seen + after_[i]);
            (fees[i],) = _swapUp(swapper, 1e15);
            vm.revertToState(snap);
        }
        assertEq(fees[0], BASE + 50 * MOVE_SLOPE, "two blocks on, the move is not paid");
        assertEq(fees[1], BASE + 50 * MOVE_SLOPE, "five blocks on, the move is not paid");
        // MUST NEVER HAPPEN: a move is charged for ever (the quiet-pool quote of D7 would show the cap again)
        assertEq(fees[2], BASE, "six blocks on, the move is still charged");
    }

    /// The same span holds across first swaps of later blocks that see no new move: a swap two blocks on pays the move
    /// and does not restart the span; five blocks on it is paid again, six blocks on it is forgotten.
    function test_D10_aSwapInBetweenNeitherDropsNorExtendsTheMove() public {
        uint256 seen = _moveSeen();
        _swapUp(stranger, 1000);
        vm.roll(seen + 2);
        (uint24 two,) = _swapUp(stranger, 1000);
        vm.roll(seen + 5);
        (uint24 five,) = _swapUp(stranger, 1000);
        vm.roll(seen + 6);
        (uint24 six,) = _swapUp(swapper, 1e15);
        assertEq(two, BASE + 50 * MOVE_SLOPE);
        assertEq(five, BASE + 50 * MOVE_SLOPE, "a swap in between dropped the move");
        assertEq(six, BASE, "a swap in between extended the move");
    }

    /// The reading S11 chose: the span runs from the last block in which the running move GREW. Chainlink moves 50
    /// ticks (seen in block B, a dust swap pays it) and 20 more four blocks on (another dust swap pays all 70): the
    /// real swap four blocks after the second move still pays all 70, and six blocks after it only the base.
    function test_D10_aMoveThatGrows_isOwedFromTheBlockItLastGrew() public {
        uint256 seen = _moveSeen();
        _swapUp(stranger, 1000);
        vm.roll(seen + 4);
        _chainlinkAt(70);
        (uint24 grown,) = _swapUp(stranger, 1000);
        assertEq(grown, BASE + 70 * MOVE_SLOPE, "the second dust swap pays both moves");
        uint256 snap = vm.snapshotState();
        vm.roll(seen + 8);
        (uint24 later,) = _swapUp(swapper, 1e15);
        vm.revertToState(snap);
        vm.roll(seen + 10);
        (uint24 forgotten,) = _swapUp(swapper, 1e15);
        // MUST NEVER HAPPEN: timing the real swap after a second move's dust swap skips the second move
        assertEq(later, BASE + 70 * MOVE_SLOPE, "the grown move was dropped");
        assertEq(forgotten, BASE);
    }
}

/// ---------------------------------------------------------------- R2-2, D11: a one-coin pool is placed on that coin's
/// side of both prices, with no reset and no gap check, so a stranger's dust cannot freeze it.
contract MandateReview2FreezeTest is Review2Base {
    using PoolIdLibrary for PoolKey;

    /// From the reviewer's R2-2a (there 20 blocks in a row were skipped with PoolPriceOff, and the steer refused, for
    /// 3,388 raw units of the stranger's): the market leaves the range (Chainlink 2,000 ticks up, arbitraged), the
    /// stranger moves the empty price to 3,000 for nothing and leaves a dust limit order at 2,400.
    function test_D11_aDustLimitOrder_doesNotFreezeAOneCoinPool_norTheCuratorsSteer() public {
        _open();
        _join(alice, 1e18);
        _chainlinkAt(2000);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        vm.startPrank(stranger);
        router.swap(
            key, SwapParams({zeroForOne: false, amountSpecified: -1, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(3000)}), _plain(), ""
        );
        hook.place(key, 2400, false, 1e6);
        vm.stopPrank();
        (, int24 pushed) = _poolPrice();

        vm.recordLogs();
        _nudgeUp();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        // MUST NEVER HAPPEN: a stranger's dust order stops the providers' range from moving
        assertFalse(_skippedWith(logs, IMandate.PoolPriceOff.selector), "the rule was skipped");
        assertEq(_countMoved(logs), 1, "the range did not move");
        assertFalse(_hookSwapped(logs), "a one-coin pool was reset");
        _assertOneSide(true, pushed, 2000, "after the move");
        Store.Book memory placed = hook.bookOf(id);

        for (uint256 i; i < 19; ++i) {
            vm.recordLogs();
            _nudgeUp();
            logs = vm.getRecordedLogs();
            assertEq(_countMoved(logs), 0, "a placed one-coin range moved again");
            assertFalse(_skippedWith(logs, IMandate.PoolPriceOff.selector));
        }
        assertEq(hook.bookOf(id).lower, placed.lower);

        vm.roll(block.number + 1);
        (bool ok,) = _steer(stranger, 1800);
        // MUST NEVER HAPPEN: the curator's signed width is refused because of a stranger's dust
        assertTrue(ok, "the curator's steer was refused");
        _assertOneSide(true, pushed, 2000, "after the steer");
        assertEq(hook.bookOf(id).upper - hook.bookOf(id).lower, 1800);

        _soldThroughAtNoBetterThanChainlink();
    }

    /// A trader sells token0 from far above down through the whole range: the providers' token1 goes at prices no better
    /// for the trader than Chainlink's.
    function _soldThroughAtNoBetterThanChainlink() internal {
        Store.Book memory b = hook.bookOf(id);
        uint128 liq = _rangeLiquidity();
        (uint160 p,) = _poolPrice();
        (, uint256 had1) = Range.amountsAt(p, b.lower, b.upper, liq);
        vm.roll(block.number + 1);
        vm.prank(swapper);
        router.swap(
            key, SwapParams({zeroForOne: true, amountSpecified: -1e30, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(b.lower - 60)}), _plain(), ""
        );
        (p,) = _poolPrice();
        (uint256 got0,) = Range.amountsAt(p, b.lower, b.upper, liq);
        // MUST NEVER HAPPEN: the range's token1 is sold for less than its worth at Chainlink's price
        assertGe(_value(source.sqrtPriceX96(), got0, 0), had1, "the range sold under Chainlink's price");
    }

    /// From the reviewer's R2-2b (an open pool, gate NONE): a dust full-range position means the pool never floats; the
    /// stranger pushes the price 100 ticks past Chainlink's, beyond the 60-tick move gap. There 20 blocks were skipped
    /// and the steer refused, for a net cost of -10,323,797 raw.
    function test_D11_aDustOutsidePosition_doesNotFreezeAOneCoinPool_inAnOpenPool() public {
        _open();
        vm.prank(stranger);
        lp.modifyLiquidity(
            key, ModifyLiquidityParams(TickMath.minUsableTick(SPACING), TickMath.maxUsableTick(SPACING), 1e9, 0), ""
        );
        _join(alice, 1e18);
        _chainlinkAt(2000);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        vm.prank(stranger);
        router.swap(
            key, SwapParams({zeroForOne: false, amountSpecified: -1e30, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(2100)}), _plain(), ""
        );
        (, int24 pushed) = _poolPrice();
        assertGt(StateLibrary.getLiquidity(manager, id), 0, "control: the pool does not float");

        vm.recordLogs();
        _nudgeUp();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        // MUST NEVER HAPPEN: a stranger's dust position stops the providers' range from moving
        assertFalse(_skippedWith(logs, IMandate.PoolPriceOff.selector), "the rule was skipped");
        assertEq(_countMoved(logs), 1, "the range did not move");
        _assertOneSide(true, pushed, 2000, "after the move");

        for (uint256 i; i < 5; ++i) {
            vm.recordLogs();
            _nudgeUp();
            assertEq(_countMoved(vm.getRecordedLogs()), 0, "a placed one-coin range moved again");
        }
        vm.roll(block.number + 1);
        (bool ok,) = _steer(stranger, 1200);
        assertTrue(ok, "the curator's steer was refused");
    }

    // ---------------------------------------------------------------- the one-coin placement from both sides

    /// The market jumps `sign` x 2,000 ticks and is arbitraged through the whole range (one coin left); a stranger then
    /// moves the floating price `push` ticks further for nothing, and Chainlink moves to `sign` x `refAfter`.
    function _oneCoin(int24 sign, int24 push, int24 refAfter) internal {
        _open();
        _join(alice, 1e18); // no churn: the range earns fees in the coin it is paid in only
        _chainlinkAt(2000 * sign);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        if (push != 0) {
            vm.prank(stranger);
            router.swap(
                key,
                SwapParams({
                    zeroForOne: sign < 0, amountSpecified: -1, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick((2000 + push) * sign)
                }),
                _plain(),
                ""
            );
        }
        if (refAfter != 2000) _chainlinkAt(refAfter * sign);
        (, int24 poolTick) = _poolPrice();
        vm.recordLogs();
        _nudgeUp();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(_countMoved(logs), 1, "the range did not move");
        // MUST NEVER HAPPEN: a one-coin pool's price is set by the hook (D11: no reset), or checked against the gap
        assertFalse(_hookSwapped(logs), "a one-coin pool was reset");
        assertFalse(_skippedWith(logs, IMandate.PoolPriceOff.selector), "a one-coin pool was checked against the gap");
        _assertOneSide(sign > 0, poolTick, _refTick(), "one coin");
    }

    function test_D11_token1_chainlinkBelowThePoolsPrice() public {
        _oneCoin(1, 500, 2000); // pool 2,500, Chainlink 2,000: the range ends at 1,980
        assertEq(hook.bookOf(id).upper, 1980);
    }

    function test_D11_token1_chainlinkAboveThePoolsPrice() public {
        _oneCoin(1, 300, 2700); // pool 2,300, Chainlink 2,700: the range ends at 2,280
        assertEq(hook.bookOf(id).upper, 2280);
    }

    function test_D11_token0_chainlinkAboveThePoolsPrice() public {
        _oneCoin(-1, 500, 2000); // pool -2,500, Chainlink -2,000: the range starts at -1,980
        assertEq(hook.bookOf(id).lower, -1980);
    }

    function test_D11_token0_chainlinkBelowThePoolsPrice() public {
        _oneCoin(-1, 300, 2700); // pool -2,300, Chainlink -2,700: the range starts at -2,280
        assertEq(hook.bookOf(id).lower, -2280);
    }

    /// A one-coin pool whose placement would leave the usable ticks: the pool holds token1 at 2,000 and Chainlink
    /// answers a price at the lowest usable tick, so the range would end there and start a width below it. The move is
    /// skipped with OutOfBounds, the range stays where it was and the swap goes on.
    function test_D11_aOneCoinPlacementOutsideTheUsableTicks_isSkipped() public {
        _open();
        _join(alice, 1e18);
        _chainlinkAt(2000);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        int24 low = TickMath.minUsableTick(SPACING);
        _chainlinkAt(low + 10);
        Store.Book memory before = hook.bookOf(id);
        vm.recordLogs();
        _nudgeUp();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(_countMoved(logs), 0, "a range was placed past the usable ticks");
        assertTrue(_skippedWith(logs, IMandate.OutOfBounds.selector), "skipped for another reason");
        // MUST NEVER HAPPEN: a range is placed outside the ticks v4 allows
        assertEq(hook.bookOf(id).lower, before.lower);
        assertEq(hook.bookOf(id).upper, before.upper);
    }

    /// FUZZ: wherever the market jumps (both ways, past the range), wherever a stranger then moves the floating price
    /// for nothing, and wherever Chainlink moves after, the next block's first swap places a one-coin range on that
    /// coin's side of both prices, next to the nearer one, holding it all but under a grid step's worth.
    function testFuzz_D11_aOneCoinRangeNeverStraddlesEitherPrice(
        bool up,
        uint256 jumpSeed,
        uint256 pushSeed,
        int256 refSeed,
        uint256 widthSeed
    ) public {
        int24 width = int24(int256(600 + 60 * bound(widthSeed, 0, 90)));
        vm.prank(curator);
        hook.open(key, _settings(), width);
        _join(alice, 1e18);
        int24 sign = up ? int24(1) : int24(-1);
        int24 jump = int24(int256(bound(jumpSeed, uint256(int256(width / 2 + 60)), 20_000)));
        _chainlinkAt(jump * sign);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        int24 push = int24(int256(bound(pushSeed, 0, 1000)));
        if (push != 0) {
            vm.prank(stranger);
            router.swap(
                key,
                SwapParams({zeroForOne: !up, amountSpecified: -1, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick((jump + push) * sign)}),
                _plain(),
                ""
            );
        }
        _chainlinkAt((jump + int24(bound(refSeed, -1000, 1000))) * sign);
        (, int24 poolTick) = _poolPrice();
        vm.recordLogs();
        _nudgeUp();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertFalse(_hookSwapped(logs), "a one-coin pool was reset");
        assertFalse(_skippedWith(logs, IMandate.PoolPriceOff.selector), "a one-coin pool was checked against the gap");
        _assertOneSide(up, poolTick, _refTick(), "fuzz");
    }
}

/// ---------------------------------------------------------------- R2-3, D12: the first deposit needs the pool's price
/// within the move gap of Chainlink's, not offsetMax.
contract MandateReview2FirstDepositTest is Review2Base {
    using PoolIdLibrary for PoolKey;

    /// From the reviewer's R2-3: the stranger's net gain was 17,997,297,394,224 raw, 304 ppm of the deposit.
    int256 constant REVIEW_GAIN = 17_997_297_394_224;

    function _dustAndPush(int24 tick) internal {
        vm.startPrank(stranger);
        lp.modifyLiquidity(
            key, ModifyLiquidityParams(TickMath.minUsableTick(SPACING), TickMath.maxUsableTick(SPACING), 1e9, 0), ""
        );
        router.swap(
            key, SwapParams({zeroForOne: false, amountSpecified: -1e30, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(tick)}), _plain(), ""
        );
        vm.stopPrank();
    }

    function _arbBackAndLeave() internal {
        vm.roll(block.number + 1);
        vm.startPrank(stranger);
        router.swap(key, SwapParams({zeroForOne: true, amountSpecified: -1e30, sqrtPriceLimitX96: PRICE_ONE}), _plain(), "");
        lp.modifyLiquidity(
            key, ModifyLiquidityParams(TickMath.minUsableTick(SPACING), TickMath.maxUsableTick(SPACING), -1e9, 0), ""
        );
        vm.stopPrank();
    }

    /// The reviewer's push: 120 ticks, inside offsetMax (120), beyond the 0.30% pool's move gap (3,000 / 50 = 60).
    function test_D12_aFirstDepositAtAStrangersPriceBeyondTheMoveGap_isRefused() public {
        _open();
        _dustAndPush(120);
        (, int24 pushed) = _poolPrice();
        assertEq(pushed, 120);
        vm.prank(alice);
        // MUST NEVER HAPPEN: the first deposit goes in at a price a stranger set for nothing, 120 ticks off
        vm.expectRevert(IMandate.PoolPriceOff.selector);
        hook.join(key, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        // the way in: anyone trades the dust back to Chainlink's price, then the first deposit goes in there
        vm.prank(stranger);
        router.swap(key, SwapParams({zeroForOne: true, amountSpecified: -1e30, sqrtPriceLimitX96: PRICE_ONE}), _plain(), "");
        _join(alice, 1e18);
        (uint160 landed,) = _poolPrice();
        assertEq(landed, PRICE_ONE, "the first deposit did not go in at Chainlink's price");
    }

    /// One tick inside the gap's edge is refused just past it: 60 ticks go in, 61 do not.
    function test_D12_theGapsEdge_60In_61Out() public {
        _open();
        uint256 snap = vm.snapshotState();
        _dustAndPush(61);
        vm.prank(alice);
        vm.expectRevert(IMandate.PoolPriceOff.selector);
        hook.join(key, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.revertToState(snap);
        _dustAndPush(60);
        _join(alice, 1e18);
        assertGt(_supply(), 0);
    }

    /// Inside the gap the stranger's push, the first deposit and the trade back: the stranger's gain must be under the
    /// reviewer's (17,997,297,394,224 raw at 120 ticks). Measured and printed at 30 and 60 ticks.
    function test_D12_insideTheGap_theStrangersGainIsUnderTheReviewers() public {
        _open();
        int24[2] memory pushes = [int24(30), 60];
        for (uint256 i; i < 2; ++i) {
            uint256 snap = vm.snapshotState();
            uint256 start = _wealth(stranger);
            _dustAndPush(pushes[i]);
            (uint256 paid0, uint256 paid1) = _join(alice, 1e18);
            _arbBackAndLeave();
            int256 gain = int256(_wealth(stranger)) - int256(start);
            // MUST NEVER HAPPEN: a first deposit priced by a stranger pays them what the review measured, or more
            assertLt(gain, REVIEW_GAIN, "the stranger gains as much as the review measured");
            emit log_named_int("D12 push (ticks)", pushes[i]);
            emit log_named_int("D12 stranger's net gain (raw)", gain);
            emit log_named_int("D12 gain, ppm of the deposit", gain * 1e6 / int256(paid0 + paid1));
            vm.revertToState(snap);
        }
    }

    /// A later join keeps offsetMax: after an honest first deposit, a join 100 ticks off (beyond the 60-tick move gap,
    /// inside offsetMax 120) still goes in.
    function test_D12_aLaterJoinKeepsOffsetMax() public {
        _open();
        _join(alice, 1e18);
        vm.prank(swapper);
        router.swap(
            key, SwapParams({zeroForOne: false, amountSpecified: -1e30, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(100)}), _plain(), ""
        );
        (, int24 tick) = _poolPrice();
        assertEq(tick, 100);
        _join(bob, 1e18);
        assertGt(_shares(bob), 0);
    }
}

/// ---------------------------------------------------------------- R2-4, D13: OPEN refuses a base fee under 50 pips.
contract MandateReview2ZeroGapTest is Review2Base {
    using PoolIdLibrary for PoolKey;

    function _openCurve(uint24 base) internal returns (bool ok, bytes memory why) {
        key = _keyWith(LPFeeLibrary.DYNAMIC_FEE_FLAG, SPACING);
        id = key.toId();
        Store.Settings memory s = _settings();
        (s.feeBase, s.feeCap) = (base, 1000);
        vm.prank(curator);
        (ok, why) = address(hook).call(abi.encodeCall(hook.open, (key, s, 1200)));
    }

    function _openFixed(uint24 fee) internal returns (bool ok, bytes memory why) {
        key = _keyWith(fee, SPACING);
        id = key.toId();
        vm.prank(curator);
        (ok, why) = address(hook).call(abi.encodeCall(hook.open, (key, _settings(), 1200)));
    }

    /// From the reviewer's R2-4: a 40-pip curve pool opened, its move gap was 0, and a width 3 ticks off was refused.
    function test_D13_aCurvePoolUnder50Pips_isRefusedAtOpen() public {
        uint256 snap = vm.snapshotState();
        (bool ok40, bytes memory why40) = _openCurve(40);
        // MUST NEVER HAPPEN: a pool opens whose move gap is 0 ticks
        assertFalse(ok40, "a 40-pip curve pool opened");
        assertEq(bytes4(why40), IMandate.BadCurve.selector);
        vm.revertToState(snap);
        (bool ok49, bytes memory why49) = _openCurve(49);
        assertFalse(ok49, "a 49-pip curve pool opened");
        assertEq(bytes4(why49), IMandate.BadCurve.selector);
        vm.revertToState(snap);
        (bool ok50,) = _openCurve(50);
        assertTrue(ok50, "a 50-pip curve pool was refused");
    }

    function test_D13_aFixedFeeUnder50Pips_isRefusedAtOpen() public {
        uint256 snap = vm.snapshotState();
        (bool ok0, bytes memory why0) = _openFixed(0);
        assertFalse(ok0, "a fee-free pool opened");
        assertEq(bytes4(why0), IMandate.BadCurve.selector);
        vm.revertToState(snap);
        (bool ok49, bytes memory why49) = _openFixed(49);
        assertFalse(ok49, "a 49-pip pool opened");
        assertEq(bytes4(why49), IMandate.BadCurve.selector);
        vm.revertToState(snap);
        (bool ok50,) = _openFixed(50);
        assertTrue(ok50, "a 50-pip pool was refused");
    }

    /// The reviewer's control: a 500-pip curve pool 3 ticks off takes the width (its gap is 10 ticks).
    function test_D13_control_a500PipPool3TicksOff_takesTheWidth() public {
        (bool opened,) = _openCurve(500);
        assertTrue(opened);
        _join(alice, 1e18);
        vm.prank(swapper);
        router.swap(
            key, SwapParams({zeroForOne: false, amountSpecified: -1e30, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(3)}), _plain(), ""
        );
        vm.roll(block.number + 1);
        (bool ok,) = _steer(stranger, 1200);
        assertTrue(ok);
    }
}

/// ---------------------------------------------------------------- R2-5, D14: align takes the range out before it
/// re-points the ticks, and the first deposit counts what was taken out.
contract MandateReview2OrphanTest is Review2Base {
    using PoolIdLibrary for PoolKey;

    /// From the reviewer's R2-5: a wait's half fee, idle before anyone joined, was placed by the rule, and the first
    /// JOIN's alignment re-pointed the book's ticks over it: 23,330,914,694,341 liquidity orphaned for ever.
    function test_D14_theFirstDepositsAlignment_takesTheRangeOut_andNothingIsOrphaned() public {
        _open();
        vm.prank(bob);
        hook.park(key, false, 1e18, 0, 0); // bob waits to sell token1
        vm.roll(block.number + 1);
        _swap(swapper, true, 1e15); // filled by bob's wait; the half fee is idle in a pool with no shares
        Store.Book memory b0 = hook.bookOf(id);
        assertGt(b0.idle1, 0, "the wait's fee is idle");
        assertEq(_supply(), 0);

        // the empty price is moved for nothing, Chainlink moves; the next block's first swap asks the rule
        vm.prank(stranger);
        router.swap(
            key, SwapParams({zeroForOne: false, amountSpecified: -1, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(3000)}), _plain(), ""
        );
        _chainlinkAt(2000);
        vm.recordLogs();
        _nudgeUp();
        assertEq(_countMoved(vm.getRecordedLogs()), 1, "the rule placed the idle fee");
        Store.Book memory b1 = hook.bookOf(id);
        bytes32 oldPos = keccak256(abi.encodePacked(address(hook), b1.lower, b1.upper, bytes32(0)));
        uint128 placed = StateLibrary.getPositionLiquidity(manager, id, oldPos);
        assertGt(placed, 0);

        (, uint256 paid1) = _join(alice, 1e18); // the first deposit: align re-centres the book on Chainlink's 2,000
        Store.Book memory b2 = hook.bookOf(id);
        assertTrue(b2.lower != b1.lower, "the book's range moved");
        // MUST NEVER HAPPEN: liquidity stays under the hook at ticks no book entry points at (review: 23,330,914,694,341)
        assertEq(StateLibrary.getPositionLiquidity(manager, id, oldPos), 0, "the old range still holds liquidity");
        assertGe(b2.idle1, b0.idle1 - 2, "what was taken out is not idle");
        // the first deposit counts it: the value ratio starts at exactly one, so no curator fee is ever paid on it
        assertEq(_ratio(), 1e18, "the hold basket does not count the idle coin");

        uint256 shares = _shares(alice);
        (, uint256 x1) = _exit(alice, shares);
        // ... and the providers own it: the full exit pays the slice of it
        assertGe(x1 + 2, FullMath.mulDiv(paid1 + b2.idle1, shares, shares + 1000), "the exit did not pay the idle coin");
        emit log_named_uint("D14 liquidity taken out by align", placed);
        emit log_named_uint("D14 idle1 after the first deposit, raw token1", b2.idle1);
    }
}

/// ---------------------------------------------------------------- R2-2 again, D11a: "one coin" means the other coin is
/// worth less than one grid step's worth (the invariant's measure for what a move may leave idle), not exactly zero. A
/// pool that earned a fee in the other coin, or kept the wei a placement holds back, is placed on its larger coin's
/// side of both prices with no reset and no gap check; a pool over the measure keeps both.
contract MandateReview2TraceTest is Review2Base {
    using PoolIdLibrary for PoolKey;

    PoolDonateTest donor;
    address pusher = makeAddr("pusher");

    function setUp() public override {
        super.setUp();
        donor = new PoolDonateTest(manager);
        _fundSwapper(pusher);
        vm.startPrank(swapper);
        token0.approve(address(donor), type(uint256).max);
        token1.approve(address(donor), type(uint256).max);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- the measure, from the outside

    /// What a move would hold once it took the range out: idle, the range at the pool's price and the fees the range
    /// earned and has not collected (read from the PoolManager's fee growth).
    function _holdings() internal view returns (uint256 t0, uint256 t1) {
        Store.Book memory b = hook.bookOf(id);
        uint128 liq = _rangeLiquidity();
        (uint160 p,) = _poolPrice();
        (t0, t1) = Range.amountsAt(p, b.lower, b.upper, liq);
        (uint256 g0, uint256 g1) = StateLibrary.getFeeGrowthInside(manager, id, b.lower, b.upper);
        (, uint256 last0, uint256 last1) =
            StateLibrary.getPositionInfo(manager, id, address(hook), b.lower, b.upper, bytes32(0));
        unchecked {
            t0 += FullMath.mulDiv(g0 - last0, liq, 1 << 128) + b.idle0;
            t1 += FullMath.mulDiv(g1 - last1, liq, 1 << 128) + b.idle1;
        }
    }

    /// D11a's measure, written again from test/Mandate.invariant.t.sol: the smaller coin's value at the sqrt price `p`
    /// against one grid step's worth, L x (sqrtP - sqrtP x 1.0001^(-spacing/2)) / 2^96, of the range the larger coin
    /// makes on its side of both prices (the range a one-coin move places). Since D15 (S13) `p` is Chainlink's price.
    function _measure(uint160 p, int24 tick, int24 ref, int24 width, uint256 t0, uint256 t1)
        internal
        pure
        returns (bool token1, uint256 small, uint256 step)
    {
        small = _value(p, t0, 0);
        token1 = t1 >= small;
        if (!token1) small = t1;
        int24 lower = token1 ? _floor(_min(tick, ref), SPACING) - width : _floor(_max(tick, ref), SPACING) + SPACING;
        step = _liquidityOf(token1, lower, width, t0, t1);
        step = FullMath.mulDiv(step, p - FullMath.mulDiv(p, TickMath.getSqrtPriceAtTick(-SPACING), Q96), Q96);
    }

    /// The liquidity the larger coin pays for in [lower, lower + width), the range wholly on its side of the price.
    function _liquidityOf(bool token1, int24 lower, int24 width, uint256 t0, uint256 t1) internal pure returns (uint256) {
        uint256 a = TickMath.getSqrtPriceAtTick(lower);
        uint256 b = TickMath.getSqrtPriceAtTick(lower + width);
        return token1 ? FullMath.mulDiv(t1, Q96, b - a) : FullMath.mulDiv(FullMath.mulDiv(t0, a, Q96), b, b - a);
    }

    /// The measure now, at Chainlink's price (fix round D15: never the pool's, which a stranger moves for gas).
    function _measureNow() internal view returns (bool token1, uint256 small, uint256 step) {
        (uint256 t0, uint256 t1) = _holdings();
        (, int24 tick) = _poolPrice();
        Store.Book memory b = hook.bookOf(id);
        return _measure(source.sqrtPriceX96(), tick, _refTick(), b.upper - b.lower, t0, t1);
    }

    /// A one-coin range on `token1`'s side of BOTH prices, next to the nearer one, with liquidity in it, and the idle
    /// (the trace and the wei held back) within the invariant's bound, valued at Chainlink's price (D15).
    function _assertTraceSide(bool token1, int24 poolTick, int24 refTick, string memory where)
        internal
        view
    {
        Store.Book memory b = hook.bookOf(id);
        assertGt(_rangeLiquidity(), 0, string.concat(where, ": no range"));
        if (token1) {
            // MUST NEVER HAPPEN: a range placed by side reaches above either price
            assertLe(b.upper, poolTick, string.concat(where, ": the range straddles the pool's price"));
            assertLe(b.upper, refTick, string.concat(where, ": the range straddles Chainlink's price"));
            assertEq(b.upper, _floor(_min(poolTick, refTick), SPACING), string.concat(where, ": not next to the nearer price"));
        } else {
            // MUST NEVER HAPPEN: a range placed by side reaches below either price
            assertGt(b.lower, poolTick, string.concat(where, ": the range straddles the pool's price"));
            assertGt(b.lower, refTick, string.concat(where, ": the range straddles Chainlink's price"));
            assertEq(b.lower, _floor(_max(poolTick, refTick), SPACING) + SPACING, string.concat(where, ": not next to the nearer price"));
        }
        // MUST NEVER HAPPEN: more than one grid step's worth stays idle after a move (the invariant's bound)
        uint160 r = source.sqrtPriceX96();
        assertLe(_value(r, b.idle0, b.idle1), _step(r, SPACING) + _rounding(r), string.concat(where, ": more than a grid step idle"));
    }

    /// The first swap of a new block, one unit toward Chainlink's price, its limit just past it (so the hook's own swap
    /// to Chainlink's price is never past the limit of the swap that asked).
    function _nudgeToward() internal {
        vm.roll(block.number + 1);
        (uint160 p,) = _poolPrice();
        uint160 r = source.sqrtPriceX96();
        bool down = r < p;
        uint160 limit = r == p ? p + 1 : (down ? r - 1 : r + 1);
        vm.prank(swapper);
        router.swap(key, SwapParams({zeroForOne: down, amountSpecified: -1, sqrtPriceLimitX96: limit}), _plain(), "");
    }

    function _assertFreeMove(Vm.Log[] memory logs, string memory where) internal view {
        // MUST NEVER HAPPEN: a stranger's dust stops a one-coin pool's range from moving, or it is reset
        assertFalse(_skippedWith(logs, IMandate.PoolPriceOff.selector), string.concat(where, ": the rule was skipped"));
        assertEq(_countMoved(logs), 1, string.concat(where, ": the range did not move"));
        assertFalse(_hookSwapped(logs), string.concat(where, ": a one-coin pool was reset"));
    }

    // ---------------------------------------------------------------- the reviewer's R2-2a, churned

    /// The stranger moves the empty price to 3,000 for nothing and leaves a dust limit order at 2,400.
    function _strangerPushesAndLeavesDust() internal {
        vm.startPrank(stranger);
        router.swap(
            key, SwapParams({zeroForOne: false, amountSpecified: -1, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(3000)}), _plain(), ""
        );
        hook.place(key, 2400, false, 1e6);
        vm.stopPrank();
    }

    /// The reviewer's R2-2a exactly: the range earned fees in both coins (two round trips of 1e15), Chainlink jumps
    /// 2,000 ticks, the market follows, the stranger leaves dust in the way. Under the exact-zero reading 20 of 20
    /// blocks were skipped with PoolPriceOff and the steer refused.
    function test_D11a_R22a_aChurnedPool_isNotFrozenByADustLimitOrder_norTheSteer() public {
        _open();
        _join(alice, 1e18);
        _churn(swapper, 1e15, 2);
        _chainlinkAt(2000);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        _strangerPushesAndLeavesDust();
        (uint256 t0, uint256 t1) = _holdings();
        assertGt(t0, 0, "control: the pool holds token0 (fees)");
        assertGt(t1, 0, "control: the pool holds token1");
        (, int24 pushed) = _poolPrice();

        vm.recordLogs();
        _nudgeUp();
        _assertFreeMove(vm.getRecordedLogs(), "churned");
        _assertTraceSide(true, pushed, 2000, "churned");
        assertGt(hook.bookOf(id).idle0, 0, "the trace did not stay idle");

        for (uint256 i; i < 19; ++i) {
            vm.recordLogs();
            _nudgeUp();
            Vm.Log[] memory logs = vm.getRecordedLogs();
            assertEq(_countMoved(logs), 0, "a placed range moved again");
            assertFalse(_skippedWith(logs, IMandate.PoolPriceOff.selector), "a later block was skipped");
        }
        vm.roll(block.number + 1);
        (bool ok,) = _steer(stranger, 1800);
        // MUST NEVER HAPPEN: the curator's signed width is refused because of a stranger's dust
        assertTrue(ok, "the curator's steer was refused");
        assertEq(hook.bookOf(id).upper - hook.bookOf(id).lower, 1800);
        _assertTraceSide(true, pushed, 2000, "after the steer");
    }

    /// R2-2b churned: an open pool with a stranger's dust full-range position (it never floats), the price pushed 100
    /// ticks past Chainlink's, beyond the 60-tick move gap.
    function test_D11a_R22b_aChurnedPool_isNotFrozenByADustOutsidePosition() public {
        _open();
        vm.prank(stranger);
        lp.modifyLiquidity(
            key, ModifyLiquidityParams(TickMath.minUsableTick(SPACING), TickMath.maxUsableTick(SPACING), 1e9, 0), ""
        );
        _join(alice, 1e18);
        _churn(swapper, 1e15, 2);
        _chainlinkAt(2000);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        vm.prank(stranger);
        router.swap(
            key, SwapParams({zeroForOne: false, amountSpecified: -1e30, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(2100)}), _plain(), ""
        );
        (uint256 t0,) = _holdings();
        assertGt(t0, 0, "control: the pool holds token0 (fees)");
        (, int24 pushed) = _poolPrice();

        vm.recordLogs();
        _nudgeUp();
        _assertFreeMove(vm.getRecordedLogs(), "outside position");
        _assertTraceSide(true, pushed, 2000, "outside position");
        vm.roll(block.number + 1);
        (bool ok,) = _steer(stranger, 1200);
        assertTrue(ok, "the curator's steer was refused");
    }

    /// The wei a placement holds back: a one-coin move keeps a wei of token1 idle; the market then comes back down
    /// through the range (it holds token0 now, beside that wei), Chainlink follows to 0, and the stranger moves the
    /// empty price to -1,000 for nothing with a dust order selling token0 at -420 in the way.
    function test_D11a_theWeiHeldBack_doesNotFreezeAOneCoinPool() public {
        _open();
        _join(alice, 1e18);
        _chainlinkAt(2000);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        _nudgeUp(); // the one-coin move: token1 under both prices
        assertGt(hook.bookOf(id).idle1, 0, "control: a wei of token1 is held back");
        vm.roll(block.number + 1);
        vm.prank(swapper);
        router.swap(
            key, SwapParams({zeroForOne: true, amountSpecified: -1e30, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(0)}), _plain(), ""
        );
        _chainlinkAt(0);
        vm.startPrank(stranger);
        router.swap(
            key, SwapParams({zeroForOne: true, amountSpecified: -1, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(-1000)}), _plain(), ""
        );
        hook.place(key, -420, true, 1e6);
        vm.stopPrank();
        (uint256 t0, uint256 t1) = _holdings();
        assertGt(t0, 0, "control: the pool holds token0");
        assertGt(t1, 0, "control: the pool holds the wei of token1");
        (, int24 pushed) = _poolPrice();

        vm.recordLogs();
        _nudgeUp();
        _assertFreeMove(vm.getRecordedLogs(), "held-back wei");
        _assertTraceSide(false, pushed, 0, "held-back wei");
        vm.roll(block.number + 1);
        (bool ok,) = _steer(stranger, 1800);
        assertTrue(ok, "the curator's steer was refused");
    }

    // ---------------------------------------------------------------- both sides of the measure

    /// R2-2a with a trace of an exact size: `d0` of token0 is given to the range as a fee while it holds the price (a
    /// donation), then the jump, the market and the stranger's dust as in R2-2a.
    function _r22a(uint256 d0) internal {
        _open();
        _join(alice, 1e18);
        if (d0 != 0) {
            vm.prank(swapper);
            donor.donate(key, d0, 0, "");
        }
        _chainlinkAt(2000);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        _strangerPushesAndLeavesDust();
    }

    /// The token0 that is exactly one grid step's worth in R2-2a's pool, at Chainlink's price (D15).
    function _threshold0() internal returns (uint256 thr) {
        uint256 snap = vm.snapshotState();
        _r22a(0);
        (,, uint256 step) = _measureNow();
        uint160 p = source.sqrtPriceX96();
        thr = FullMath.mulDiv(FullMath.mulDiv(step, Q96, p), Q96, p);
        vm.revertToState(snap);
    }

    function test_D11a_justUnderTheMeasure_aTraceOfToken0_isPlacedBySide() public {
        uint256 thr = _threshold0();
        _r22a(thr * 99 / 100);
        (, uint256 small, uint256 step) = _measureNow();
        assertLt(small, step, "control: under the measure");
        assertGt(small * 100, step * 98, "control: just under");
        (, int24 pushed) = _poolPrice();
        vm.recordLogs();
        _nudgeUp();
        _assertFreeMove(vm.getRecordedLogs(), "just under");
        _assertTraceSide(true, pushed, 2000, "just under");
    }

    /// Just over the measure the pool holds both coins in earnest: the move still sets the floating price to
    /// Chainlink's, so the stranger's dust stops it (PoolPriceOff) and the range stays; its way out is the curator's
    /// signed width in the same bundle as the swap that clears the dust (ASSUMPTIONS).
    function test_D11a_justOverTheMeasure_keepsTheResetAndTheGap() public {
        uint256 thr = _threshold0();
        _r22a(thr * 101 / 100);
        (, uint256 small, uint256 step) = _measureNow();
        assertGt(small, step, "control: over the measure");
        assertLt(small * 100, step * 102, "control: just over");
        Store.Book memory before = hook.bookOf(id);
        vm.recordLogs();
        _nudgeUp();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        // MUST NEVER HAPPEN: a pool holding both coins skips D1's reset
        assertTrue(_skippedWith(logs, IMandate.PoolPriceOff.selector), "a two-coin pool was not reset");
        assertEq(_countMoved(logs), 0);
        assertEq(hook.bookOf(id).lower, before.lower);
        vm.roll(block.number + 1);
        (bool ok,) = _steer(stranger, 1800);
        assertFalse(ok, "a two-coin pool's signed width skipped the reset");
    }

    /// An open pool with a stranger's dust full-range position (it never floats), the trace just over the measure; the
    /// pusher moves the price 50 ticks past Chainlink's (inside the 60-tick move gap).
    function _pushed(uint256 d0) internal {
        _open();
        vm.prank(stranger);
        lp.modifyLiquidity(
            key, ModifyLiquidityParams(TickMath.minUsableTick(SPACING), TickMath.maxUsableTick(SPACING), 1e9, 0), ""
        );
        _join(alice, 1e18);
        if (d0 != 0) {
            vm.prank(swapper);
            donor.donate(key, d0, 0, "");
        }
        _chainlinkAt(2000);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        vm.prank(pusher);
        router.swap(
            key, SwapParams({zeroForOne: false, amountSpecified: -1e30, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(2050)}), _plain(), ""
        );
    }

    /// Over the measure D1 still guards the move: the range is placed by both coins at the pushed price and the pusher
    /// sells back to Chainlink's price. Valued at Chainlink's price, the pusher ends with no more than it began with.
    function test_D11a_justOverTheMeasure_aPusherGainsNothing() public {
        uint256 thr;
        {
            uint256 snap = vm.snapshotState();
            _pushed(0);
            (,, uint256 s) = _measureNow();
            uint160 q = source.sqrtPriceX96();
            thr = FullMath.mulDiv(FullMath.mulDiv(s, Q96, q), Q96, q);
            vm.revertToState(snap);
        }
        uint160 ref = TickMath.getSqrtPriceAtTick(2000);
        uint256 before = _value(ref, token0.balanceOf(pusher), token1.balanceOf(pusher));
        _pushed(thr * 101 / 100);
        (, uint256 small, uint256 step) = _measureNow();
        assertGt(small, step, "control: over the measure");
        assertLt(small * 100, step * 102, "control: just over");

        vm.recordLogs();
        _nudgeUp();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(_countMoved(logs), 1, "control: the range moved inside the gap");
        vm.prank(pusher);
        router.swap(key, SwapParams({zeroForOne: true, amountSpecified: -1e30, sqrtPriceLimitX96: ref}), _plain(), "");
        uint256 afterAll = _value(ref, token0.balanceOf(pusher), token1.balanceOf(pusher));
        emit log_named_int("D11a pusher's net at Chainlink's price, raw token1", int256(afterAll) - int256(before));
        // MUST NEVER HAPPEN: a pusher gains from a move of a pool that holds both coins
        assertLe(afterAll, before, "the pusher gained");
    }

    /// FUZZ: a trace of the smaller coin from nothing to about three times the measure, the market jumping either way,
    /// a stranger moving the empty price for nothing and Chainlink moving after. Under the measure the range is placed by
    /// side (no reset, never across either price); over it the floating price is first set to Chainlink's. Either way
    /// what stays idle is within the invariant's bound at the price the range was placed at.
    function testFuzz_D11a_aTraceOnEitherSideOfTheMeasure(
        bool up,
        uint256 jumpSeed,
        uint256 pushSeed,
        int256 refSeed,
        uint256 traceSeed
    ) public {
        _open();
        _join(alice, 1e18);
        int24 sign = up ? int24(1) : int24(-1);
        int24 jump = int24(int256(bound(jumpSeed, 700, 20_000)));
        int24 push = int24(int256(bound(pushSeed, 0, 1000)));
        int24 refAfter = (jump + int24(bound(refSeed, -600, 1000))) * sign;
        // the trace's scale: what the measure would be, from what the range will hold once the market is through it
        uint256 thr;
        {
            Store.Book memory b = hook.bookOf(id);
            uint160 pAt = TickMath.getSqrtPriceAtTick(refAfter); // the measure is at Chainlink's price (D15)
            (uint256 r0, uint256 r1) = Range.amountsAt(up ? TickMath.MAX_SQRT_PRICE - 1 : TickMath.MIN_SQRT_PRICE, b.lower, b.upper, _rangeLiquidity());
            (,, thr) = _measure(pAt, (jump + push) * sign, refAfter, 1200, r0 + b.idle0, r1 + b.idle1);
            if (up) thr = FullMath.mulDiv(FullMath.mulDiv(thr, Q96, pAt), Q96, pAt);
        }
        uint256 trace = bound(traceSeed, 0, thr * 3);
        if (trace != 0) {
            vm.prank(swapper);
            donor.donate(key, up ? trace : 0, up ? 0 : trace, "");
        }
        _chainlinkAt(jump * sign);
        vm.roll(block.number + 1);
        _arbitrage(swapper);
        if (push != 0) {
            vm.prank(stranger);
            router.swap(
                key,
                SwapParams({zeroForOne: !up, amountSpecified: -1, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick((jump + push) * sign)}),
                _plain(),
                ""
            );
        }
        _chainlinkAt(refAfter);
        (bool token1, uint256 small, uint256 step) = _measureNow();
        if (small * 1000 >= step * 999 && small * 1000 <= step * 1001) return; // v4's rounding decides at the edge
        (uint160 p, int24 poolTick) = _poolPrice();
        uint160 r = source.sqrtPriceX96();
        vm.recordLogs();
        _nudgeToward();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertFalse(_skippedWith(logs, IMandate.PoolPriceOff.selector), "the move was skipped");
        // the rule sees what the range holds and idle; the range's uncollected fees are counted by the move itself. A
        // range already where the one-coin placement puts it is not due (it is on the safe side of both prices).
        if (small < step || _countMoved(logs) == 0) {
            assertFalse(_hookSwapped(logs), "a pool under the measure was reset");
            _assertTraceSide(token1, poolTick, _refTick(), small < step ? "under" : "over, not due");
        } else {
            // MUST NEVER HAPPEN: a pool over the measure is moved without its floating price set to Chainlink's
            if (p != r) assertTrue(_hookSwapped(logs), "a pool over the measure was not reset");
            Store.Book memory b = hook.bookOf(id);
            assertLe(_value(r, b.idle0, b.idle1), _step(r, SPACING) + _rounding(r), "over: more than a grid step idle");
        }
    }
}
