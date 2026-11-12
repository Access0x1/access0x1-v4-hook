// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Access0x1V4HookInvariantTest, PoolHandler} from "test/Access0x1V4Hook.invariant.t.sol";
import {MockReference} from "test/utils/MockReference.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {IAccess0x1Book} from "src/interfaces/IAccess0x1Book.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1CoW} from "src/Access0x1CoW.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Pool} from "@uniswap/v4-core/src/libraries/Pool.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";

/// @notice The fund's handler, plus what CoW mode adds: swaps that wait, owners taking orders back, and anyone closing
///         an order after its wait. Every plain swap the fund's handler sends is now a taker that may be matched.
contract CoWPoolHandler is PoolHandler {
    uint256 internal constant Q96 = 0x1000000000000000000000000;

    uint256[] internal open;

    uint256 public waits;
    /// @notice Waiting swaps that reverted for any reason but the price at its edge. A valid wait must never fail.
    uint256 public waitFailures;
    uint256 public orderExits;
    /// @notice An owner taking an order back, or anyone closing it after its wait, that reverted. Never allowed, but for
    ///         a close refused at the limit's edge with the order left whole (counted apart, below).
    uint256 public orderExitFailures;
    /// @notice Closes refused with BelowLimit at the very edge of the limit, each one checked: nothing moved and the
    ///         owner's withdrawal at that moment paid exactly what was owed.
    uint256 public closesRefusedAtLimit;
    bytes32 internal constant BELOW_LIMIT = keccak256(abi.encodeWithSelector(Access0x1CoW.BelowLimit.selector));
    /// @notice Why the last failed wait or order exit reverted, and which order and caller, kept for the failure message.
    bytes public lastFailure;
    string public lastFailureWhat;
    /// @notice Owners paid other than exactly what the book owed them (or, on a close, less than it).
    uint256 public paidWrong;
    uint256 public fills;
    /// @notice Matches, and closing sales, that paid a maker below its limit price.
    uint256 public fillsBelowLimit;
    string public lastBelowLimit;

    constructor(
        Access0x1V4Hook hook_,
        Access0x1V4Lens lens_,
        PoolSwapTest router_,
        PoolKey memory key_,
        uint256 curatorKey_,
        address[3] memory actors_,
        MockReference ref_
    ) PoolHandler(hook_, lens_, router_, key_, curatorKey_, actors_, ref_) {}

    function openOrders() external view returns (uint256[] memory) {
        return open;
    }

    /// @dev A swap that waits: any size, a few blocks, a limit within 3,000 ticks of the start, for one of the LPs.
    function wait(uint256 who, bool zeroForOne, uint256 amount, uint256 blocks, int256 limit) external {
        amount = bound(amount, 1e9, 5e19);
        blocks = bound(blocks, 1, 20);
        int24 t = int24(bound(limit, -3000, 3000));
        bytes memory data = lens.waitData(actors[who % 3], blocks, t);
        uint256 next = lens.nextOrderId(hook);
        waits++;
        Before memory b = _before();
        bool ok;
        try router.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                // amount is bounded above to 5e19, so the cast cannot truncate.
                // forge-lint: disable-next-line(unsafe-typecast)
                amountSpecified: -int256(amount),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            data
        ) {
            ok = true;
        } catch (bytes memory why) {
            if (why.length >= 4 && bytes4(why) == Pool.PriceLimitAlreadyExceeded.selector) {
                swapsAtEdge++;
            } else {
                waitFailures++;
                lastFailure = why;
                lastFailureWhat = string.concat("wait of ", vm.toString(amount), " at tick ", vm.toString(t));
            }
        }
        _after(b, ok);
        // A wait matched whole at once leaves no order behind.
        if (ok && lens.nextOrderId(hook) != next) open.push(next);
    }

    /// @dev An order leaves: its owner takes it back, or, once its wait is over and `close` is asked, anyone closes it.
    function leaveOrder(uint256 i, bool close) external {
        if (open.length == 0) return;
        i %= open.length;
        if (_exit(open[i], close)) {
            open[i] = open[open.length - 1];
            open.pop();
        }
    }

    function _exit(uint256 orderId, bool close) internal returns (bool ok) {
        Access0x1CoW.Order memory o = lens.order(hook, orderId);
        bool sell = close && block.number >= o.expiry;
        (Currency sold, Currency bought) =
            o.sellsCurrency0 ? (key.currency0, key.currency1) : (key.currency1, key.currency0);
        // owed unsold, owed proceeds, and the owner's two balances before
        uint256[4] memory n;
        (n[0], n[1]) = lens.owedTo(hook, orderId);
        n[2] = sold.balanceOf(o.owner);
        n[3] = bought.balanceOf(o.owner);
        orderExits++;
        Before memory b = _before();
        vm.prank(sell ? address(this) : o.owner);
        try IAccess0x1Book(address(hook)).order(key, orderId, sell) {
            ok = true;
        } catch (bytes memory why) {
            // The one refusal allowed: a close at the very edge of the limit, where the pool can take only a few units
            // and its rounding would pay under the limit. It sells nothing, and the owner can take the order back.
            if (sell && keccak256(why) == BELOW_LIMIT && _ownerTakesItBack(o, orderId, n[0], n[1])) {
                closesRefusedAtLimit++;
                _after(b, false);
                return false;
            }
            orderExitFailures++;
            lastFailure = why;
            lastFailureWhat = string.concat(
                sell ? "close of " : "withdraw of ",
                vm.toString(orderId),
                " tick ",
                vm.toString(o.tick),
                " sells0 ",
                o.sellsCurrency0 ? "yes" : "no",
                " block ",
                vm.toString(block.number),
                " expiry ",
                vm.toString(o.expiry)
            );
        }
        _after(b, ok);
        if (ok) _checkPaid(o, sell, n[0], n[1], sold.balanceOf(o.owner) - n[2], bought.balanceOf(o.owner) - n[3]);
    }

    /// @dev After a refused close, nothing moved: the book still owes the same, and the owner's withdrawal right now (on
    ///      a snapshot, undone after) pays exactly that.
    function _ownerTakesItBack(Access0x1CoW.Order memory o, uint256 orderId, uint256 unsold, uint256 proceeds)
        internal
        returns (bool)
    {
        (uint256 u, uint256 p) = lens.owedTo(hook, orderId);
        if (u != unsold || p != proceeds) return false;
        (Currency sold, Currency bought) =
            o.sellsCurrency0 ? (key.currency0, key.currency1) : (key.currency1, key.currency0);
        uint256 snap = vm.snapshotState();
        uint256 s0 = sold.balanceOf(o.owner);
        uint256 b0 = bought.balanceOf(o.owner);
        vm.prank(o.owner);
        (bool ok,) = address(hook).call(abi.encodeCall(IAccess0x1Book.order, (key, orderId, false)));
        ok = ok && sold.balanceOf(o.owner) - s0 == unsold && bought.balanceOf(o.owner) - b0 == proceeds;
        vm.revertToState(snap);
        return ok;
    }

    /// @dev A withdrawal pays exactly what the book owed; a close returns what it did not sell, pays the proceeds whole,
    ///      and sold the rest at no less than the order's limit.
    function _checkPaid(
        Access0x1CoW.Order memory o,
        bool sell,
        uint256 unsold,
        uint256 proceeds,
        uint256 back,
        uint256 got
    ) internal {
        if (!sell) {
            if (back != unsold || got != proceeds) paidWrong++;
        } else if (back > unsold || got < proceeds) {
            paidWrong++;
        } else {
            _checkLimit(o.sellsCurrency0, o.tick, unsold - back, got - proceeds, "close");
        }
    }

    function _read(Before memory b, Vm.Log[] memory logs) internal override {
        super._read(b, logs);
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter != address(hook) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] != Access0x1CoW.Matched.selector) continue;
            (bool sells0, int24 limitTick,, uint256 sold, uint256 got) =
                abi.decode(logs[i].data, (bool, int24, uint64, uint256, uint256));
            fills++;
            _checkLimit(sells0, limitTick, sold, got, "match");
        }
    }

    /// @dev `got` for `sold` is at least the limit price, rounded down on the bound so the check is exact to the unit.
    function _checkLimit(bool sells0, int24 limitTick, uint256 sold, uint256 got, string memory what) internal {
        uint160 l = TickMath.getSqrtPriceAtTick(limitTick);
        uint256 least = sells0
            ? FullMath.mulDiv(FullMath.mulDiv(sold, l, Q96), l, Q96)
            : FullMath.mulDiv(FullMath.mulDiv(sold, Q96, l), Q96, l);
        if (got < least) {
            fillsBelowLimit++;
            lastBelowLimit = string.concat(
                what, " at tick ", vm.toString(limitTick), ": sold ", vm.toString(sold), " got ", vm.toString(got)
            );
        }
    }
}

/// @notice Every property of the fund, again on the CoW mode (0x28C8), now with orders waiting, matched, taken back
///         and closed in between; plus what CoW mode itself promises: the hook's claims are the fund's idle claims
///         plus what the orders hold, what they hold always covers what they are owed, every fill honours its limit,
///         every owner is paid exactly what is owed and can always leave, and no LP exit takes any of it.
contract Access0x1V4HookCoWInvariantTest is Access0x1V4HookInvariantTest {
    function _cowMode() internal pure override returns (bool) {
        return true;
    }

    function _newHandler(uint256 curatorKey) internal override returns (PoolHandler) {
        return new CoWPoolHandler(hook, lens, swapRouter, key, curatorKey, actors, ref);
    }

    function _cowHandler() internal view returns (CoWPoolHandler) {
        return CoWPoolHandler(address(handler));
    }

    /// @notice A valid wait never reverts, an owner's withdrawal never reverts, and a close reverts only with BelowLimit
    ///         at the very edge of the limit, with nothing moved and the owner's withdrawal at that moment paying exactly
    ///         what is owed (found on seed 202: 19 units sellable before the stop, the pool's rounding paid 17 where the
    ///         limit asks 18).
    function invariant_waitsAndOrderExitsNeverFail() public view {
        string memory why =
            string.concat(_cowHandler().lastFailureWhat(), ": ", vm.toString(_cowHandler().lastFailure()));
        assertEq(_cowHandler().waitFailures(), 0, string.concat("a waiting swap reverted: ", why));
        assertEq(_cowHandler().orderExitFailures(), 0, string.concat("an order could not leave: ", why));
    }

    function invariant_everyFillHonoursItsLimit() public view {
        assertEq(
            _cowHandler().fillsBelowLimit(),
            0,
            string.concat("a maker was paid below its limit: ", _cowHandler().lastBelowLimit())
        );
    }

    function invariant_ownersArePaidWhatTheyAreOwed() public view {
        assertEq(_cowHandler().paidWrong(), 0, "an owner was paid other than what the book owed");
    }

    /// @notice What the orders hold in each currency covers every open order's unsold part and proceeds.
    function invariant_heldCoversWhatIsOwed() public view {
        uint256[] memory ids = _cowHandler().openOrders();
        uint256 owed0;
        uint256 owed1;
        for (uint256 i; i < ids.length; i++) {
            Access0x1CoW.Order memory o = lens.order(hook, ids[i]);
            (uint256 unsold, uint256 proceeds) = lens.owedTo(hook, ids[i]);
            if (o.sellsCurrency0) {
                owed0 += unsold;
                owed1 += proceeds;
            } else {
                owed1 += unsold;
                owed0 += proceeds;
            }
        }
        assertLe(owed0, lens.held(hook, currency0), "currency0 owed beyond what is held");
        assertLe(owed1, lens.held(hook, currency1), "currency1 owed beyond what is held");
    }

    /// @notice From whatever state the sequence reached, every owner takes every order back at once, is paid exactly
    ///         what is owed, and then nothing is held and the hook's claims are the fund's idle claims alone.
    function invariant_everyOwnerCanLeaveNow() public {
        uint256 snap = vm.snapshotState();
        uint256[] memory ids = _cowHandler().openOrders();
        for (uint256 i; i < ids.length; i++) {
            Access0x1CoW.Order memory o = lens.order(hook, ids[i]);
            (uint256 unsold, uint256 proceeds) = lens.owedTo(hook, ids[i]);
            (Currency sold, Currency bought) = o.sellsCurrency0 ? (currency0, currency1) : (currency1, currency0);
            uint256 s0 = sold.balanceOf(o.owner);
            uint256 g0 = bought.balanceOf(o.owner);
            vm.prank(o.owner);
            IAccess0x1Book(address(hook)).order(key, ids[i], false);
            assertEq(sold.balanceOf(o.owner) - s0, unsold, "an owner's unsold part");
            assertEq(bought.balanceOf(o.owner) - g0, proceeds, "an owner's proceeds");
        }
        assertEq(lens.held(hook, currency0), 0, "currency0 held after every order left");
        assertEq(lens.held(hook, currency1), 0, "currency1 held after every order left");
        Access0x1V4Hook.State memory s = lens.state(hook, id);
        assertEq(manager.balanceOf(address(hook), currency0.toId()), s.idle0, "claims0 != idle0 once orders left");
        assertEq(manager.balanceOf(address(hook), currency1.toId()), s.idle1, "claims1 != idle1 once orders left");
        vm.revertToState(snap);
    }

    function afterInvariant() external view override {
        CoWPoolHandler h = _cowHandler();
        assertGt(h.swaps() + h.withdrawals() + h.intents() + h.waits() + h.orderExits(), 0, "no real action ran");
    }
}
