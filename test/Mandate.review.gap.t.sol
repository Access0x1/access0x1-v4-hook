// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";

/// Plan 16, D1 (review finding 1), from the outside: every move of the range needs the pool's price within moveGap
/// ticks of Chainlink's, moveGap = the base fee in pips / 50 (a fee-curve pool: settings.feeBase; a fixed-fee pool:
/// key.fee). Inside that gap a push, a move and the trade back never pay the pusher; beyond it a signed width reverts
/// PoolPriceOff and the rule's move is skipped while the swap that asked goes through. A join keeps offsetMax.
/// From the review's T5 (the curator pushes, narrows by its own signature and trades back) and T8 (a stranger
/// sandwiches the curator's honest signed move). Driven only by join, the router's swaps, steer, place and the views.
contract MandateReviewGapTest is Fixture {
    using PoolIdLibrary for PoolKey;

    uint256 constant CURATOR_KEY = 0xC0FFEE;
    uint256 constant Q96 = 2 ** 96;
    address swapper = makeAddr("swapper");

    /// written out here, not read from the hook
    bytes32 constant WIDTH_TYPEHASH =
        keccak256("Width(bytes32 pool,int24 width,address sender,uint256 nonce,uint256 deadline)");

    function setUp() public override {
        super.setUp();
        curator = vm.addr(CURATOR_KEY);
        _fund(alice);
        _fund(bob);
        _fundSwapper(swapper);
        _fundSwapper(stranger);
        _fundSwapper(curator);
    }

    // ---------------------------------------------------------------- the two pools

    /// The live pool's settings (Ethereum, 2026-11-24): a fee curve on a base of 500 pips, spacing 10. moveGap = 10.
    function _openCurve(int24 width) internal {
        Store.Settings memory s = _settings();
        s.vestPeriod = 1 days;
        s.maxAge = 90_000;
        s.feeBase = 500;
        s.feeCap = 10_000;
        s.gapSlope = 10;
        s.moveSlope = 20;
        s.flow = 1;
        s.receipts = 1;
        s.standing = 1;
        key = _keyWith(LPFeeLibrary.DYNAMIC_FEE_FLAG, 10);
        id = key.toId();
        _openPool(key, s, width);
    }

    /// The fixture's fixed-fee pool: 3000 pips, spacing 60, offsetMax 120. moveGap = 60.
    function _openFixed(int24 width) internal {
        _openPool(key, _settings(), width);
    }

    // ---------------------------------------------------------------- what is measured

    /// a holder's coins valued in token1 at Chainlink's price
    function _worth(address who) internal view returns (uint256) {
        uint160 ref = source.sqrtPriceX96();
        uint256 a0 = token0.balanceOf(who);
        return FullMath.mulDiv(FullMath.mulDiv(a0, ref, Q96), ref, Q96) + token1.balanceOf(who);
    }

    // ---------------------------------------------------------------- how it is driven

    function _signWidth(int24 width, uint256 deadline) internal view returns (bytes memory) {
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("Mandate"),
                keccak256("1"),
                block.chainid,
                address(hook)
            )
        );
        bytes32 data =
            keccak256(abi.encode(WIDTH_TYPEHASH, PoolId.unwrap(id), width, address(0), hook.bookOf(id).nonce, deadline));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(CURATOR_KEY, keccak256(abi.encodePacked("\x19\x01", domain, data)));
        return abi.encodePacked(r, s, v);
    }

    /// The curator's signed width, sent by `by` (any sender: the signature names none).
    function _steer(address by, int24 width) internal returns (bool ok, bytes memory why) {
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _signWidth(width, deadline);
        vm.prank(by);
        (ok, why) = address(hook).call(abi.encodeCall(hook.steer, (key, width, address(0), deadline, sig)));
    }

    /// Pushes the pool's price to tick `ticks` (Chainlink's is 0 unless a test moves it), either way.
    function _push(address who, int24 ticks) internal {
        (uint160 spot,) = _poolPrice();
        uint160 target = TickMath.getSqrtPriceAtTick(ticks);
        if (spot == target) return;
        vm.prank(who);
        router.swap(
            key, SwapParams({zeroForOne: target < spot, amountSpecified: -1e30, sqrtPriceLimitX96: target}), _plain(), ""
        );
    }

    /// One push, the curator's signed width, the trade back to Chainlink's price. Returns the pusher's gain in token1
    /// at Chainlink's price, and fails the test if the signed move was refused (a refused move proves nothing here).
    function _pushMoveBack(address pusher, int24 ticks, int24 width) internal returns (int256 gain) {
        uint256 before = _worth(pusher);
        vm.roll(block.number + 1);
        _push(pusher, ticks);
        (, int24 landed) = _poolPrice();
        assertEq(landed, ticks, "control: the push did not land where it was aimed");
        (bool ok, bytes memory why) = _steer(curator, width);
        if (!ok) {
            emit log_named_bytes("steer refused", why);
            fail();
        }
        _push(pusher, 0);
        gain = int256(_worth(pusher)) - int256(before);
    }

    // ---------------------------------------------------------------- T5 and T8: inside moveGap, nobody is paid

    /// The review's T5 on the live pool: the widest range, the curator pushes 10 ticks (the whole moveGap) below
    /// Chainlink's price, narrows to 1200 by its own signature and trades back; three times. It gains nothing.
    function test_gap_theCuratorPushesInsideTheGap_narrowsTheRange_andTradesBack_gainsNothing() public {
        _openCurve(6000);
        _join(alice, 1e21);
        (, uint256 ratioBefore) = hook.ratioOf(key);
        for (uint256 i; i < 3; ++i) {
            int256 gain = _pushMoveBack(curator, -10, 1200);
            emit log_named_int("cycle: the curator's gain at Chainlink's price", gain);
            // MUST NEVER HAPPEN: the curator ends a push, a signed move and the trade back with more than it began
            assertLe(gain, 0, "the curator's push and move paid");
            vm.roll(block.number + 1);
            (bool ok,) = _steer(curator, 6000); // a later block: back to the wide range, at the fair price
            assertTrue(ok);
        }
        (, uint256 ratioAfter) = hook.ratioOf(key);
        emit log_named_uint("ratio before", ratioBefore);
        emit log_named_uint("ratio after", ratioAfter);
        assertGe(ratioAfter, ratioBefore, "the providers' value ratio fell");
    }

    /// The review's T8: a stranger sandwiches the curator's honest signed move, pushing the whole moveGap in front and
    /// trading back behind. It gains nothing.
    function test_gap_aStrangerSandwichesAnHonestSignedMove_insideTheGap_gainsNothing() public {
        _openCurve(1200);
        _join(alice, 1e21);
        int256 gain = _pushMoveBack(stranger, -10, 600);
        emit log_named_int("the stranger's gain at Chainlink's price", gain);
        // MUST NEVER HAPPEN: a sandwich around a signed move pays
        assertLe(gain, 0, "the sandwich paid");
    }

    /// FUZZ: either pool, a push either way of 1 tick up to the whole moveGap, any two widths on the grid inside the
    /// bounds, the pool's size, the curator or a stranger as the pusher: the pusher never ends with more.
    function testFuzz_gap_aPushInsideTheGap_aMove_andTheTradeBack_neverPayThePusher(
        bool curve,
        uint256 push,
        bool up,
        uint256 openSeed,
        uint256 signedSeed,
        uint256 size,
        bool curatorPushes
    ) public {
        int24 spacing = curve ? int24(10) : int24(60);
        int24 gap = curve ? int24(10) : int24(60); // 500 / 50 and 3000 / 50
        int24 w1 = int24(int256(bound(openSeed, uint256(int256(600 / spacing)), uint256(int256(6000 / spacing))))) * spacing;
        int24 w2 = int24(int256(bound(signedSeed, uint256(int256(600 / spacing)), uint256(int256(6000 / spacing))))) * spacing;
        if (curve) _openCurve(w1);
        else _openFixed(w1);
        _join(alice, bound(size, 1e15, 1e24));
        int24 d = int24(int256(bound(push, 1, uint256(int256(gap)))));
        address pusher = curatorPushes ? curator : stranger;
        int256 gain = _pushMoveBack(pusher, up ? d : -d, w2);
        // MUST NEVER HAPPEN: a push inside moveGap, a move and the trade back leave the pusher richer
        assertLe(gain, 0, "the push paid");
    }

    // ---------------------------------------------------------------- beyond moveGap: no move

    /// A signed width while the pool's price is beyond moveGap of Chainlink's (and inside the old offset limit of 120)
    /// reverts PoolPriceOff, either way, on both pools; nothing about the range changes.
    function testFuzz_gap_aSignedWidthBeyondTheGap_revertsPoolPriceOff(bool curve, uint256 push, bool up, uint256 widthSeed)
        public
    {
        int24 spacing = curve ? int24(10) : int24(60);
        int24 gap = curve ? int24(10) : int24(60);
        if (curve) _openCurve(1200);
        else _openFixed(1200);
        _join(alice, 1e21);
        int24 width = int24(int256(bound(widthSeed, uint256(int256(600 / spacing)), uint256(int256(6000 / spacing))))) * spacing;
        int24 d = int24(int256(bound(push, uint256(int256(gap)) + 1, 120)));
        vm.roll(block.number + 1);
        _push(stranger, up ? d : -d);
        (, int24 landed) = _poolPrice();
        assertEq(landed, up ? d : -d, "control: the push did not land where it was aimed");
        Store.Book memory before = hook.bookOf(id);
        (bool ok, bytes memory why) = _steer(curator, width);
        // MUST NEVER HAPPEN: a range is moved while the pool's price is beyond moveGap of Chainlink's
        assertFalse(ok, "a signed width was placed beyond moveGap");
        assertEq(bytes4(why), IMandate.PoolPriceOff.selector);
        Store.Book memory after_ = hook.bookOf(id);
        assertEq(after_.lower, before.lower);
        assertEq(after_.upper, before.upper);
        assertEq(after_.nonce, before.nonce);
    }

    /// The same signed width one tick inside moveGap is placed: the gap is the gap, not less.
    function test_gap_aSignedWidthAtTheEdgeOfTheGap_isPlaced() public {
        _openCurve(1200);
        _join(alice, 1e21);
        vm.roll(block.number + 1);
        _push(stranger, -10);
        (bool ok,) = _steer(curator, 600);
        assertTrue(ok, "a signed width exactly moveGap away was refused");
        vm.roll(block.number + 1);
        _push(stranger, 11);
        (ok,) = _steer(curator, 1200);
        assertFalse(ok, "a signed width 11 ticks away was placed");
    }

    /// The rule's move beyond moveGap. The market left the range; a limit order sits at the pool's price, so the pool
    /// does not float and the rule looks at the pool's own tick, 90 ticks from Chainlink's (beyond the fixed pool's
    /// moveGap of 60, inside its offsetMax of 120). The move is skipped with PoolPriceOff; the swap goes through.
    function test_gap_theRulesMoveBeyondTheGap_isSkipped_andTheSwapGoesThrough() public {
        _openFixed(1200);
        _join(alice, 1e18);
        // the range earns fees in both coins, a third of the pool's size, so the pool holds both in earnest after the
        // market leaves it: a pool whose other coin is worth under a grid step is placed with no gap check (fix rounds
        // D11, D11a; test/Mandate.review2.t.sol)
        _churn(swapper, 1e15, 2);
        _feesInBothCoins(1e16);
        _chainlinkAt(900);
        vm.roll(block.number + 1);
        _arbitrage(swapper); // the market follows Chainlink to 900, through the whole range
        _push(stranger, 1100); // the empty price, moved for nothing to 1100
        vm.prank(bob);
        hook.place(key, 960, false, 1e15); // an order between 960 and 1020, under the price
        vm.prank(stranger);
        router.swap(
            key, SwapParams({zeroForOne: true, amountSpecified: -1e30, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(990)}), _plain(), ""
        );
        (uint160 sitting, int24 landed) = _poolPrice();
        assertEq(landed, 990, "control: the price sits inside the order");
        Store.Book memory before = hook.bookOf(id);
        assertLt(before.upper, 960, "control: the range is a grid step or more away");

        vm.roll(block.number + 1);
        vm.expectEmit(address(hook));
        emit IMandate.RecentreSkipped(id, IMandate.PoolPriceOff.selector);
        vm.prank(swapper);
        router.swap(
            key, SwapParams({zeroForOne: false, amountSpecified: -1e9, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(1000)}), _plain(), ""
        );
        Store.Book memory after_ = hook.bookOf(id);
        // MUST NEVER HAPPEN: the rule moves the range while the pool's price is beyond moveGap of Chainlink's
        assertEq(after_.lower, before.lower, "the range moved");
        assertEq(after_.upper, before.upper);
        (uint160 nowAt,) = _poolPrice();
        assertGt(nowAt, sitting, "the swap that asked the rule did not go through");
    }

    /// A join is not a move: it keeps offsetMax. With the pool's price 90 ticks from Chainlink's (beyond moveGap,
    /// inside offsetMax) a second provider still joins.
    function test_gap_aJoinKeepsTheOffsetLimit() public {
        _openFixed(1200);
        _join(alice, 1e18);
        vm.roll(block.number + 1);
        _push(stranger, -90);
        (, int24 landed) = _poolPrice();
        assertEq(landed, -90);
        uint256 before = _shares(bob);
        _join(bob, 1e17);
        assertEq(_shares(bob), before + 1e17, "a join beyond moveGap but inside offsetMax was refused");
    }
}
