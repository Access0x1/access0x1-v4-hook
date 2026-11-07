// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {StrangerBooksRoutedBase} from "test/utils/StrangerBooks.sol";

/// @notice What a limit order is paid when it leaves, and what a late joiner never shares: fees go to the orders that
///         were in the bucket while they were earned, by liquidity, and the sum paid never exceeds what the epoch holds.
contract FixLimits03 is StrangerBooksRoutedBase {
    /// @dev Swaps through the bucket at [S, 2S) and back, so the bucket earns fees in both currencies.
    function _earn(uint256 rounds) internal {
        for (uint256 i; i < rounds; i++) {
            _swapTo(false, _sqrt(100));
            _swapTo(true, _sqrt(30));
        }
    }

    function _cancelOf(address who) internal returns (uint256 got0, uint256 got1) {
        uint256 b0 = _bal(currency0, who);
        uint256 b1 = _bal(currency1, who);
        vm.prank(who);
        book.cancel(key, S, true);
        got0 = _bal(currency0, who) - b0;
        got1 = _bal(currency1, who) - b1;
    }

    /// @notice A big order placed just before the owner cancels, and taken straight back, takes none of the owner's fees.
    function test_aBigOrderPlacedBeforeACancelTakesNoneOfTheFees() public {
        _put(alice, S, true, 1e18);
        _earn(3);
        uint256 snap = vm.snapshotState();
        (uint256 solo0, uint256 solo1) = _cancelOf(alice);
        assertGt(solo1, 1e12, "setup: the bucket earned no fees");
        vm.revertToState(snap);

        _put(mallory, S, true, 1000e18);
        (uint256 a0, uint256 a1) = _cancelOf(alice);
        (uint256 m0, uint256 m1) = _cancelOf(mallory);
        assertGe(a0 + 1000, solo0, "the owner lost currency0");
        assertGe(a1 + 1000, solo1, "the owner lost currency1");
        assertLe(m0, 1000e18, "the big order took more than it put in (currency0)");
        assertLe(m1, 1000, "the big order took fees (currency1)");
        _booksBalance();
        assertEq(lens.limitHeld(hook, currency0), 0, "claims left behind (currency0)");
        assertEq(lens.limitHeld(hook, currency1), 0, "claims left behind (currency1)");
    }

    /// @notice Fees earned before an order came are the earlier order's; after it came, they are shared by liquidity.
    function test_feesAreSharedOnlyFromTheTimeAnOrderCame() public {
        _put(alice, S, true, 1e18);
        _earn(3);
        uint256 snap = vm.snapshotState();
        (, uint256 solo1) = _cancelOf(alice);
        vm.revertToState(snap);

        _put(bob, S, true, 1e18);
        uint256 bobSize = lens.limitSize(hook, id, true, S, 0, bob);
        uint256 aliceSize = lens.limitSize(hook, id, true, S, 0, alice);
        assertEq(bobSize, aliceSize, "setup: equal orders");
        uint256 snap2 = vm.snapshotState();
        // No more fees: bob leaves with nothing of alice's, alice with all of hers.
        (, uint256 b1) = _cancelOf(bob);
        assertEq(b1, 0, "bob took fees earned before he came");
        (, uint256 a1) = _cancelOf(alice);
        assertApproxEqAbs(a1, solo1, 2, "alice lost fees");
        vm.revertToState(snap2);

        // More fees after bob came: shared half and half (they hold the same liquidity).
        _earn(3);
        (, uint256 bob1) = _cancelOf(bob);
        (, uint256 alice1) = _cancelOf(alice);
        assertGt(bob1, 0, "bob earned nothing in his time");
        assertGt(alice1, solo1, "alice earned nothing more");
        assertApproxEqRel(alice1 - solo1, bob1, 1e15, "the shares of the later fees are not equal");
        assertEq(lens.limitHeld(hook, currency1), 0, "claims left behind (currency1)");
        _booksBalance();
    }

    /// @notice The same, when the bucket fills: a late joiner's take holds none of the fees earned before it came.
    function test_aFilledEpochPaysEachOrderOnlyForItsTime() public {
        _put(alice, S, true, 1e18);
        _earn(3);
        _put(bob, S, true, 1e18);
        _swapTo(false, _sqrt(3 * S));
        uint256 b0 = _bal(currency0, bob);
        vm.prank(bob);
        book.take(key, S, true, 0);
        assertEq(_bal(currency0, bob) - b0, 0, "bob took currency0 fees earned before he came");
        uint256 al0 = _bal(currency0, alice);
        vm.prank(alice);
        book.take(key, S, true, 0);
        assertGt(_bal(currency0, alice) - al0, 0, "alice was not paid the fees she earned");
        assertEq(lens.limitHeld(hook, currency0), 0, "claims left behind (currency0)");
        assertEq(lens.limitHeld(hook, currency1), 0, "claims left behind (currency1)");
        _booksBalance();
    }

    /// @notice An owner who places twice in an epoch earns on both orders from the time each came.
    function test_aSecondOrderByTheSameOwnerEarnsFromItsOwnTime() public {
        _put(alice, S, true, 1e18);
        _earn(2);
        _put(alice, S, true, 1e18);
        _put(bob, S, true, 1e18);
        _earn(2);
        (, uint256 a1) = _cancelOf(alice);
        (, uint256 b1) = _cancelOf(bob);
        assertGt(a1, b1, "two orders should earn more than one that came with the second");
        assertEq(lens.limitHeld(hook, currency1), 0, "claims left behind (currency1)");
        _booksBalance();
    }

    /// @notice Whatever the sizes and the order of leaving, what the owners are paid never exceeds what the epoch held,
    ///         nothing is left behind, and a dust order never takes more than its liquidity share.
    function testFuzz_leavingPaysEachItsShareAndLeavesNothing(uint256 a, uint256 m, uint8 rounds, bool malFirst)
        public
    {
        a = bound(a, 1e15, 1e21);
        m = bound(m, 1, 1e21);
        rounds = uint8(bound(rounds, 1, 4));
        _put(alice, S, true, a);
        _earn(1);
        _put(mallory, S, true, m);
        _earn(rounds);
        uint256 al = lens.limitSize(hook, id, true, S, 0, alice);
        uint256 ml = lens.limitSize(hook, id, true, S, 0, mallory);
        uint256 a1;
        uint256 m1;
        if (malFirst) {
            (, m1) = _cancelOf(mallory);
            (, a1) = _cancelOf(alice);
        } else {
            (, a1) = _cancelOf(alice);
            (, m1) = _cancelOf(mallory);
        }
        // Currency1 is what an ask's owners buy: all of it is fees here. The later order's part is at most its liquidity
        // share of all that was earned (it was in the bucket for only some of it), whichever of them leaves last.
        assertLe(m1, FullMath.mulDiv(a1 + m1, ml, al + ml) + 2, "the later order took more than its share of the fees");
        assertEq(lens.limitHeld(hook, currency0), 0, "claims left behind (currency0)");
        assertEq(lens.limitHeld(hook, currency1), 0, "claims left behind (currency1)");
        _booksBalance();
    }

    /// @notice The lens says what a take pays, to the unit, when the orders came together.
    function test_theLensSaysWhatATakePays_WhenOrdersCameTogether() public {
        _put(alice, S, true, 1e18);
        _put(bob, S, true, 3e18);
        _earn(2);
        _swapTo(false, _sqrt(3 * S));
        address[2] memory who = [alice, bob];
        for (uint256 i; i < 2; i++) {
            (uint256 o0, uint256 o1) = lens.limitOwed(hook, id, true, S, 0, who[i]);
            uint256 b0 = _bal(currency0, who[i]);
            uint256 b1 = _bal(currency1, who[i]);
            vm.prank(who[i]);
            book.take(key, S, true, 0);
            assertApproxEqAbs(_bal(currency0, who[i]) - b0, o0, 2, "the lens said another amount (currency0)");
            assertApproxEqAbs(_bal(currency1, who[i]) - b1, o1, 2, "the lens said another amount (currency1)");
        }
        assertEq(lens.limitHeld(hook, currency0), 0, "claims left behind (currency0)");
        assertEq(lens.limitHeld(hook, currency1), 0, "claims left behind (currency1)");
    }

    /// @notice The same when the orders came at different times, in a different size, with fees before, between and
    ///         after: the lens mirrors the epoch's per-order fee accounting.
    function test_theLensSaysWhatATakePays_WhenOrdersCameAtDifferentTimes() public {
        _put(alice, S, true, 1e18);
        _earn(3);
        _put(bob, S, true, 5e17);
        _earn(3);
        _put(mallory, S, true, 7e17);
        _earn(2);
        _swapTo(false, _sqrt(3 * S));
        address[3] memory who = [bob, alice, mallory];
        for (uint256 i; i < 3; i++) {
            (uint256 o0, uint256 o1) = lens.limitOwed(hook, id, true, S, 0, who[i]);
            uint256 b0 = _bal(currency0, who[i]);
            uint256 b1 = _bal(currency1, who[i]);
            vm.prank(who[i]);
            book.take(key, S, true, 0);
            assertEq(_bal(currency0, who[i]) - b0, o0, "the lens said another amount (currency0)");
            assertEq(_bal(currency1, who[i]) - b1, o1, "the lens said another amount (currency1)");
        }
        assertEq(lens.limitHeld(hook, currency0), 0, "claims left behind (currency0)");
        assertEq(lens.limitHeld(hook, currency1), 0, "claims left behind (currency1)");
    }
}
