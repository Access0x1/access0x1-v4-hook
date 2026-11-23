// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Store} from "../src/libraries/Store.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

/// A token that keeps 1% of every transfer: what arrives at the PoolManager is less than what was sent.
contract KeepsAFee is MockERC20("Fee", "FEE", 18) {
    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        super.transferFrom(from, to, amount);
        balanceOf[to] -= amount / 100;
        return true;
    }
}

/// A caller that refuses ETH: it can join with exact ETH, never be refunded.
contract NoEth {
    function join(address hook, PoolKey calldata key, uint256 shares, uint256 max0) external payable {
        IMandateLike(hook).join{value: msg.value}(key, shares, max0, type(uint256).max, address(this), block.timestamp);
    }
}

interface IMandateLike {
    function join(PoolKey calldata, uint256, uint256, uint256, address, uint256)
        external
        payable
        returns (uint256, uint256);
}

/// Writes down the pool's whole book at the moment its ETH arrives (F2 A7).
contract BookWatcher {
    IBookLike immutable hook;
    PoolId immutable id;
    bytes public seen;

    constructor(IBookLike hook_, PoolId id_) {
        hook = hook_;
        id = id_;
    }

    receive() external payable {
        if (seen.length == 0) seen = abi.encode(hook.bookOf(id));
    }
}

interface IBookLike {
    function bookOf(PoolId id) external view returns (Store.Book memory);
}

/// Native ETH is address(0): a pool of ETH and token1. JOIN, PLACE and WAIT pay with the ETH the call sent and
/// return the rest; nothing else the hook holds can be spent; the exit, take and take back pay ETH out.
contract MandateNativeTest is Fixture {
    using PoolIdLibrary for PoolKey;

    address swapper = makeAddr("swapper");

    function setUp() public override {
        super.setUp();
        key.currency0 = Currency.wrap(address(0));
        key.currency1 = Currency.wrap(address(token1));
        id = key.toId();
        _open();
        _fund(alice);
        _fundSwapper(swapper);
        vm.deal(alice, 1e30);
        vm.deal(swapper, 1e30);
    }

    function _joinEth(address who, uint256 shares, uint256 value) internal returns (uint256 paid0, uint256 paid1) {
        vm.prank(who);
        return hook.join{value: value}(key, shares, value, type(uint256).max, who, block.timestamp);
    }

    function testFuzz_join_paysExactlyWhatItCosts_andTheRestComesBack(uint256 shares, uint256 extra) public {
        shares = bound(shares, 1e9, 1e24);
        extra = bound(extra, 0, 1e24);
        // what the shares cost, measured on a copy of the state
        uint256 snap = vm.snapshotState();
        (uint256 cost,) = _joinEth(alice, shares, 1e30);
        vm.revertToState(snap);
        uint256 before = alice.balance;
        (uint256 paid0,) = _joinEth(alice, shares, cost + extra);
        assertEq(paid0, cost);
        assertEq(before - alice.balance, cost); // the extra came back
        assertEq(address(hook).balance, 0); // the hook keeps nothing
    }

    function test_join_withTooLittleEth_reverts() public {
        uint256 snap = vm.snapshotState();
        (uint256 cost,) = _joinEth(alice, 1e18, 1e30);
        vm.revertToState(snap);
        vm.prank(alice);
        vm.expectRevert(); // the settle cannot pay more than was sent
        hook.join{value: cost - 1}(key, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
    }

    /// ETH someone forced into the hook can never pay for another person's join.
    function test_strayEthInTheHook_neverPaysForAJoin() public {
        vm.deal(address(hook), 100 ether);
        uint256 snap = vm.snapshotState();
        (uint256 cost,) = _joinEth(alice, 1e18, 1e30);
        vm.revertToState(snap);
        vm.prank(alice);
        vm.expectRevert(IMandate.ShortPayment.selector);
        hook.join{value: cost - 1}(key, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        assertEq(address(hook).balance, 100 ether);
        _joinEth(alice, 1e18, cost); // with what it costs, it works, and the stray ETH stays where it was
        assertEq(address(hook).balance, 100 ether);
    }

    function test_aCallerThatRefusesTheRefund_canStillJoinWithExactEth() public {
        NoEth caller = new NoEth();
        vm.deal(address(caller), 1e30);
        token1.mint(address(caller), 1e36);
        vm.prank(address(caller));
        token1.approve(address(hook), type(uint256).max);
        uint256 snap = vm.snapshotState();
        (uint256 cost,) = _joinEth(alice, 1e18, 1e30);
        vm.revertToState(snap);
        vm.expectRevert(IMandate.RefundFailed.selector);
        caller.join{value: cost + 1}(address(hook), key, 1e18, type(uint256).max);
        caller.join{value: cost}(address(hook), key, 1e18, type(uint256).max);
        assertGt(hook.balanceOf(address(caller), uint256(keccak256(abi.encode(key)))), 0);
    }

    function test_ethSentToAnErc20Pool_comesStraightBack() public {
        PoolKey memory plain = _keyWith(FEE, 10);
        vm.prank(curator);
        hook.open(plain, _settings(), 1200);
        uint256 before = alice.balance;
        vm.prank(alice);
        hook.join{value: 5 ether}(plain, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        assertEq(alice.balance, before);
        assertEq(address(hook).balance, 0);
    }

    function test_join_withATokenThatKeepsAFee_isRefusedByName() public {
        KeepsAFee fee = new KeepsAFee();
        (address a, address b) = address(fee) < address(token1) ? (address(fee), address(token1)) : (address(token1), address(fee));
        PoolKey memory k = PoolKey(Currency.wrap(a), Currency.wrap(b), FEE, 10, IHooks(address(hook)));
        _openPool(k, _settings(), 1200);
        fee.mint(alice, 1e36);
        token1.mint(alice, 1e36);
        vm.startPrank(alice);
        fee.approve(address(hook), type(uint256).max);
        token1.approve(address(hook), type(uint256).max);
        vm.expectRevert(IMandate.ShortPayment.selector);
        hook.join(k, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.stopPrank();
    }

    function test_exit_paysEthToTheReceiver() public {
        _joinEth(alice, 1e18, 1e30);
        address to = makeAddr("to");
        vm.prank(alice);
        (uint256 out0,) = hook.exit(key, 1e18 / 2, 0, 0, to, block.timestamp);
        assertGt(out0, 0);
        assertEq(to.balance, out0);
    }

    /// F2 A7: the exit changes every number of the book before any token leaves, so a receiver that is called
    /// with the ETH sees the book exactly as it ends (it could swap on the pool there).
    function test_exit_theBookIsFinalBeforeTheEthLeaves() public {
        _joinEth(alice, 1e18, 1e30);
        _swap(swapper, false, 1e15); // a swap, so the ratio has moved and the exit carries the marks
        BookWatcher watcher = new BookWatcher(IBookLike(address(hook)), id);
        vm.prank(alice);
        hook.exit(key, 333333333333333333, 0, 0, address(watcher), block.timestamp);
        assertGt(address(watcher).balance, 0);
        assertEq(keccak256(watcher.seen()), keccak256(abi.encode(hook.bookOf(id))));
    }

    function test_aSwap_inEth_bothWays() public {
        _joinEth(alice, 1e18, 1e30);
        vm.prank(swapper);
        BalanceDelta d = router.swap{value: 1e15}(key, _params(true, 1e15), _plain(), "");
        assertEq(d.amount0(), -1e15);
        assertGt(d.amount1(), 0);
        uint256 before = swapper.balance;
        _swap(swapper, false, 1e15);
        assertGt(swapper.balance, before);
    }

    function test_wait_inEth_parks_andTakesBack() public {
        _joinEth(alice, 1e18, 1e30);
        uint256 before = alice.balance;
        vm.prank(alice);
        uint256 number = hook.park{value: 3e15}(key, true, 1e15, 0, 0);
        assertEq(before - alice.balance, 1e15); // the rest came back
        assertEq(address(hook).balance, 0);
        vm.prank(alice);
        hook.takeBack(key, number);
        assertEq(alice.balance, before);
    }

    function test_limitOrder_inEth_placed_andCancelled() public {
        _joinEth(alice, 1e18, 1e30);
        uint256 before = alice.balance;
        vm.prank(alice);
        hook.place{value: 1 ether}(key, 600, true, 1e15);
        uint256 spent = before - alice.balance;
        assertGt(spent, 0);
        assertLt(spent, 1 ether);
        assertEq(address(hook).balance, 0);
        vm.prank(alice);
        hook.cancel(key, 600, true);
        assertApproxEqAbs(alice.balance, before, 1);
    }
}
