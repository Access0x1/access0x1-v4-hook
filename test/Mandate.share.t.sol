// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";

/// A recipient that refuses every payment.
contract Refuses {
    receive() external payable {
        revert("no");
    }
}

/// M11, the swap-fee share, from the outside: a slice of every swap fee the range collects is credited to up to
/// eight named recipients, nothing is ever sent inside JOIN, LEAVE, SETTLE UP or a swap, and a recipient takes what
/// it is owed with CLAIM SHARE. What the hook holds is exactly the providers' idle plus what it owes.
contract MandateShareTest is Fixture {
    using PoolIdLibrary for PoolKey;

    address app = makeAddr("app");
    address charity = makeAddr("charity");
    address swapper = makeAddr("swapper");
    uint256 constant W = 10_000;

    function _lists(address[] memory to, uint16[] memory bps) internal pure returns (Store.Lists memory) {
        return Store.Lists(new address[](0), new uint16[](0), to, bps);
    }

    function _two(uint16 a, uint16 b) internal view returns (address[] memory to, uint16[] memory bps) {
        to = new address[](2);
        bps = new uint16[](2);
        (to[0], to[1], bps[0], bps[1]) = (app, charity, a, b);
    }

    function _openShare(PoolKey memory k, uint16 slice, uint16 a, uint16 b) internal {
        Store.Settings memory s = _settings();
        s.shareBps = slice;
        (address[] memory to, uint16[] memory bps) = _two(a, b);
        vm.prank(curator);
        hook.openWith(k, s, 1200, _lists(to, bps));
    }

    /// Every FeesCollected of the pool in the recorded logs, and what the rule says each recipient must be owed.
    function _expected(Vm.Log[] memory logs, uint16 slice, uint16 a, uint16 b)
        internal
        view
        returns (uint256[4] memory e, uint256 collects)
    {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics[0] != IMandate.FeesCollected.selector || logs[i].emitter != address(hook)) continue;
            (uint256 f0, uint256 f1) = abi.decode(logs[i].data, (uint256, uint256));
            uint256 c0 = f0 * slice / W;
            uint256 c1 = f1 * slice / W;
            e[0] += c0 * a / W;
            e[1] += c1 * a / W;
            e[2] += c0 * b / W;
            e[3] += c1 * b / W;
            ++collects;
        }
    }

    /// The hook's claims at the PoolManager for one currency: the providers' idle plus what the share owes.
    function _held(Currency c) internal view returns (uint256) {
        return manager.balanceOf(address(hook), c.toId());
    }

    function _owed(address who) internal view returns (uint256 a0, uint256 a1) {
        return hook.owedOf(id, who);
    }

    // ---- crediting ----

    function testFuzz_eachRecipient_isCreditedExactlyItsPartOfTheSlice_andTheHookHoldsIdlePlusOwed(
        uint16 slice,
        uint16 a,
        uint16 b,
        uint256 size
    ) public {
        slice = uint16(bound(slice, 1, 3_000));
        a = uint16(bound(a, 1, 9_999));
        b = uint16(bound(b, 1, 10_000 - a));
        size = bound(size, 1e15, 3e17);
        _openShare(key, slice, a, b);
        _fund(alice);
        _join(alice, 1e18);
        _fundSwapper(swapper);
        vm.recordLogs();
        _churn(swapper, size, 3);
        hook.settle(key);
        (uint256[4] memory e, uint256 collects) = _expected(vm.getRecordedLogs(), slice, a, b);
        assertGt(collects, 0);
        (uint256 app0, uint256 app1) = _owed(app);
        (uint256 ch0, uint256 ch1) = _owed(charity);
        assertEq(app0, e[0]);
        assertEq(app1, e[1]);
        assertEq(ch0, e[2]);
        assertEq(ch1, e[3]);
        Store.Book memory book = hook.bookOf(id);
        assertEq(_held(key.currency0), book.idle0 + app0 + ch0);
        assertEq(_held(key.currency1), book.idle1 + app1 + ch1);
    }

    function test_aPoolWithoutAShare_creditsNobody() public {
        _open();
        _fund(alice);
        _join(alice, 1e18);
        _fundSwapper(swapper);
        _churn(swapper, 1e17, 3);
        hook.settle(key);
        (uint256 a0, uint256 a1) = _owed(app);
        assertEq(a0 + a1, 0);
        Store.Book memory book = hook.bookOf(id);
        assertEq(_held(key.currency0), book.idle0);
        assertEq(_held(key.currency1), book.idle1);
    }

    function test_partsTooSmallToCredit_creditNobody_andStayWithTheProviders() public {
        _openShare(key, 1, 1, 1); // a slice of 1 bps split 1 bps each: any fee under 1e8 rounds every part to zero
        _fund(alice);
        _join(alice, 1e18);
        _fundSwapper(swapper);
        vm.recordLogs();
        _churn(swapper, 1e9, 3);
        hook.settle(key);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 collects;
        uint256 credits;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(hook)) continue;
            if (logs[i].topics[0] == IMandate.FeesCollected.selector) {
                (uint256 f0, uint256 f1) = abi.decode(logs[i].data, (uint256, uint256));
                assertLt(f0 + f1, 1e8);
                ++collects;
            }
            if (logs[i].topics[0] == IMandate.ShareCredited.selector) ++credits;
        }
        assertGt(collects, 0);
        assertEq(credits, 0);
        (uint256 a0, uint256 a1) = _owed(app);
        (uint256 c0, uint256 c1) = _owed(charity);
        assertEq(a0 + a1 + c0 + c1, 0);
        Store.Book memory book = hook.bookOf(id);
        assertEq(_held(key.currency0), book.idle0);
        assertEq(_held(key.currency1), book.idle1);
    }

    // ---- claiming ----

    function test_claim_paysExactlyWhatIsOwed_once_andLeavesTheProvidersValueAlone() public {
        _openShare(key, 3_000, 6_000, 4_000);
        _fund(alice);
        _join(alice, 1e18);
        _fundSwapper(swapper);
        _churn(swapper, 1e17, 3);
        hook.settle(key);
        (uint256 o0, uint256 o1) = _owed(app);
        assertGt(o0 + o1, 0);
        uint256 ratioBefore = _ratio();
        Store.Book memory before = hook.bookOf(id);

        vm.prank(app);
        (uint256 got0, uint256 got1) = hook.claimShare(key);
        assertEq(got0, o0);
        assertEq(got1, o1);
        assertEq(token0.balanceOf(app), o0);
        assertEq(token1.balanceOf(app), o1);
        (uint256 left0, uint256 left1) = _owed(app);
        assertEq(left0 + left1, 0);
        assertEq(_ratio(), ratioBefore);
        Store.Book memory after_ = hook.bookOf(id);
        assertEq(after_.idle0, before.idle0);
        assertEq(after_.idle1, before.idle1);
        (uint256 ch0, uint256 ch1) = _owed(charity);
        assertEq(_held(key.currency0), after_.idle0 + ch0);
        assertEq(_held(key.currency1), after_.idle1 + ch1);

        vm.prank(app);
        vm.expectRevert(IMandate.NothingPaid.selector);
        hook.claimShare(key);
        vm.prank(stranger);
        vm.expectRevert(IMandate.NothingPaid.selector);
        hook.claimShare(key);
    }

    function test_aRecipientThatRefusesPayment_blocksNothingButItsOwnClaim() public {
        Refuses bad = new Refuses();
        PoolKey memory k = PoolKey(Currency.wrap(address(0)), Currency.wrap(address(token1)), FEE, SPACING, IHooks(address(hook)));
        id = k.toId();
        Store.Settings memory s = _settings();
        s.shareBps = 2_000;
        address[] memory to = new address[](2);
        uint16[] memory bps = new uint16[](2);
        (to[0], to[1], bps[0], bps[1]) = (address(bad), app, 5_000, 5_000);
        vm.prank(curator);
        hook.openWith(k, s, 1200, _lists(to, bps));

        _fund(alice);
        vm.deal(alice, 1e30);
        vm.prank(alice);
        hook.join{value: 1e30}(k, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        _fundSwapper(swapper);
        vm.deal(swapper, 1e30);
        for (uint256 i; i < 3; ++i) {
            // small enough that the pool stays within offsetMax of Chainlink, so the JOIN below is allowed (02 F2 A3)
            vm.prank(swapper);
            router.swap{value: 1e15}(k, _params(true, 1e15), _plain(), "");
            vm.prank(swapper);
            router.swap(k, _params(false, 1e5), _plain(), "");
        }
        hook.settle(k); // SETTLE UP works
        (uint256 bad0,) = hook.owedOf(id, address(bad));
        assertGt(bad0, 0);
        vm.prank(address(bad));
        vm.expectRevert();
        hook.claimShare(k); // only its own claim fails
        vm.prank(app);
        hook.claimShare(k); // the other recipient is paid
        vm.deal(alice, 1e30);
        vm.prank(alice);
        hook.join{value: 1e30}(k, 1e17, type(uint256).max, type(uint256).max, alice, block.timestamp); // JOIN works
        vm.prank(alice);
        hook.exit(k, 5e17, 0, 0, alice, block.timestamp); // LEAVE works
        (uint256 still0,) = hook.owedOf(id, address(bad));
        assertGe(still0, bad0); // what it is owed waits for it
    }

    // ---- what OPEN refuses ----

    function test_open_refusesASliceAboveThirtyPercent_aSliceWithoutAList_andAListWithoutASlice() public {
        Store.Settings memory s = _settings();
        (address[] memory to, uint16[] memory bps) = _two(5_000, 5_000);
        vm.startPrank(curator);
        s.shareBps = 3_001;
        vm.expectRevert(IMandate.BadSplit.selector);
        hook.openWith(key, s, 1200, _lists(to, bps));
        s.shareBps = 1_000;
        vm.expectRevert(IMandate.BadSplit.selector);
        hook.openWith(key, s, 1200, _lists(new address[](0), new uint16[](0)));
        vm.expectRevert(IMandate.BadSplit.selector);
        hook.open(key, s, 1200);
        s.shareBps = 0;
        vm.expectRevert(IMandate.BadSplit.selector);
        hook.openWith(key, s, 1200, _lists(to, bps));
        vm.stopPrank();
        assertEq(hook.settingsOf(id).curator, address(0));
    }

    function test_open_refusesABadList() public {
        Store.Settings memory s = _settings();
        s.shareBps = 1_000;
        vm.startPrank(curator);
        (address[] memory to, uint16[] memory bps) = _two(6_000, 4_001); // more than the whole slice
        vm.expectRevert(IMandate.BadSplit.selector);
        hook.openWith(key, s, 1200, _lists(to, bps));
        address[] memory nine = new address[](9);
        uint16[] memory ones = new uint16[](9);
        for (uint256 i; i < 9; ++i) (nine[i], ones[i]) = (address(uint160(i + 1)), 1);
        vm.expectRevert(IMandate.BadSplit.selector);
        hook.openWith(key, s, 1200, _lists(nine, ones));
        (to, bps) = _two(5_000, 5_000);
        to[1] = address(hook);
        vm.expectRevert(IMandate.BadSplit.selector);
        hook.openWith(key, s, 1200, _lists(to, bps));
        vm.stopPrank();
    }

    function test_open_storesTheListAndSaysSo() public {
        (address[] memory to, uint16[] memory bps) = _two(7_000, 3_000);
        vm.expectEmit(true, false, false, true, address(hook));
        emit IMandate.ShareSet(id, 2_500, to, bps);
        _openShare(key, 2_500, 7_000, 3_000);
        Store.Split memory got = hook.shareOf(id);
        assertEq(got.to[0], app);
        assertEq(got.bps[1], 3_000);
        assertEq(hook.settingsOf(id).shareBps, 2_500);
    }
}
