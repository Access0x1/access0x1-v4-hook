// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {IMandate} from "../interfaces/IMandate.sol";
import {Store} from "./Store.sol";
import {PoolMath} from "./PoolMath.sol";
import {Ledger} from "./Ledger.sol";
import {Price} from "./Price.sol";
import {Range} from "./Range.sol";
import {Curation} from "./Curation.sol";
import {Orders} from "./Orders.sol";
import {Waits} from "./Waits.sol";
import {Pay} from "./Pay.sol";
import {Standing} from "./Standing.sol";
import {Gate} from "./Gate.sol";
import {Plugins} from "./Plugins.sol";

/// @title Money
/// @notice JOIN and the exit (LEAVE in 02 section 4). Runs by DELEGATECALL from the hook.
///         A share is a slice of the range and of idle; joining pays for that slice rounded up,
///         leaving is paid that slice rounded down, in kind.
library Money {
    using PoolIdLibrary for PoolKey;

    /// @dev A standing order's tip is in basis points of what the exit pays out.
    uint256 internal constant BPS = 10_000;
    uint8 internal constant JOIN = 1;
    uint8 internal constant EXIT = 2;
    uint8 internal constant SWITCH = 5;
    /// @dev 11: above every other action (Waits takes everything from 9 up, so this one is matched first)
    uint8 internal constant ORDER = 11;
    /// @dev 12: CLAIM SHARE (M11), matched before the ranges below as ORDER is
    uint8 internal constant CLAIM = 12;

    struct Call {
        PoolKey key;
        address actor; // who pays (JOIN) or whose shares are burned (exit)
        address to; // who gets the shares (JOIN) or the tokens (exit)
        uint256 shares;
        uint256 limit0; // the most to pay (JOIN) or the least to get (exit)
        uint256 limit1;
        bool held; // SWITCH: the tokens stay inside the PoolManager between the exit and the join
    }

    /// @dev A standing order on its way through the unlock (M14).
    struct Run {
        Call c;
        address keeper;
        uint16 tipBps;
        uint8 kind;
        uint256 min0;
        uint256 min1;
        bytes32 hash;
    }

    /// @notice JOIN: pay for `shares` of the pool. At most `max0` and `max1` are taken from the caller.
    function join(
        IPoolManager manager,
        PoolKey calldata key,
        uint256 shares,
        uint256 max0,
        uint256 max1,
        address to,
        uint256 deadline
    ) external returns (uint256 paid0, uint256 paid1) {
        if (block.timestamp > deadline) revert IMandate.Expired();
        if (to == address(0)) revert IMandate.BadRecipient();
        bytes memory answer = _unlockAndTell(
            manager,
            abi.encode(JOIN, abi.encode(Call(key, msg.sender, to, shares, max0, max1, false))),
            PoolId.wrap(0),
            0,
            key.toId(),
            to
        );
        return abi.decode(answer, (uint256, uint256));
    }

    /// @notice The exit: burn the caller's `shares` and pay their slice in kind to `to`.
    ///         No gate, no pause, no fee, no price needed.
    function exit(
        IPoolManager manager,
        PoolKey calldata key,
        uint256 shares,
        uint256 min0,
        uint256 min1,
        address to,
        uint256 deadline
    ) external returns (uint256 out0, uint256 out1) {
        if (block.timestamp > deadline) revert IMandate.Expired();
        bytes memory answer =
            manager.unlock(abi.encode(EXIT, abi.encode(Call(key, msg.sender, to, shares, min0, min1, false))));
        Plugins.tell(key.toId(), Plugins.LEFT, msg.sender, to, shares);
        return abi.decode(answer, (uint256, uint256));
    }

    /// @notice SWITCH: leave pool `from` and join pool `to` (same pair) in one go. The caller names the shares
    ///         to burn and the shares wanted; the exit must give at least `min0` and `min1` (F2 A3) and cover what
    ///         the join costs, and the rest comes back to the caller. Nothing reaches the caller's wallet in between.
    /// @return back0 token0 that came back to the caller
    /// @return back1 token1 that came back to the caller
    function switchPool(
        IPoolManager manager,
        PoolKey calldata from,
        PoolKey calldata to,
        uint256 sharesOut,
        uint256 sharesIn,
        uint256 min0,
        uint256 min1,
        uint256 deadline
    ) external returns (uint256 back0, uint256 back1) {
        if (block.timestamp > deadline) revert IMandate.Expired();
        if (!(from.currency0 == to.currency0) || !(from.currency1 == to.currency1)) revert IMandate.NotSamePair();
        bytes memory answer = _unlockAndTell(manager, 
            abi.encode(
                SWITCH,
                abi.encode(
                    Call(from, msg.sender, msg.sender, sharesOut, min0, min1, true),
                    Call(to, msg.sender, msg.sender, sharesIn, type(uint256).max, type(uint256).max, true)
                )
            ),
            from.toId(),
            sharesOut,
            to.toId(),
            msg.sender
        );
        return abi.decode(answer, (uint256, uint256));
    }

    /// @dev Unlocks, then tells the plug-ins (M9): first the LEAVE of `left` (if `sharesOut` is not zero), then the JOIN
    ///      of `into` with what `holder` GOT, measured (a first deposit locks a few of the shares for ever).
    function _unlockAndTell(
        IPoolManager manager,
        bytes memory payload,
        PoolId left,
        uint256 sharesOut,
        PoolId into,
        address holder
    ) private returns (bytes memory answer) {
        mapping(uint256 => uint256) storage bal = Store.store().balanceOf[holder];
        uint256 held = bal[uint256(PoolId.unwrap(into))];
        answer = manager.unlock(payload);
        if (sharesOut != 0) Plugins.tell(left, Plugins.LEFT, msg.sender, msg.sender, sharesOut);
        Plugins.tell(into, Plugins.JOINED, msg.sender, holder, bal[uint256(PoolId.unwrap(into))] - held);
    }

    /// @notice RUN a provider's standing order (M14): every check of Standing, then the owner's `shares` leave the
    ///         pool exactly as an exit would, the keeper (the caller) gets the signed tip and the owner the rest.
    function runOrder(IPoolManager manager, Standing.Order calldata order, bytes calldata signature)
        external
        returns (uint256 out0, uint256 out1)
    {
        Run memory r;
        r.hash = Standing.check(order, signature);
        r.c = Call(order.key, order.owner, order.owner, order.shares, 0, 0, true);
        r.keeper = msg.sender;
        r.tipBps = order.tipBps;
        r.min0 = order.min0;
        r.min1 = order.min1;
        r.kind = order.kind;
        bytes memory answer = manager.unlock(abi.encode(ORDER, abi.encode(r)));
        Plugins.tell(order.key.toId(), Plugins.LEFT, order.owner, order.owner, order.shares);
        return abi.decode(answer, (uint256, uint256));
    }

    /// @dev The exit of a standing order: the tokens stay as the hook's credit, the tip (rounded down) goes to the
    ///      keeper, the rest to the owner, who must get at least what the order named.
    function _order(IPoolManager manager, bytes memory args) private returns (bytes memory) {
        Run memory r = abi.decode(args, (Run));
        (uint256 out0, uint256 out1) = _exit(manager, r.c);
        uint256 tip0 = out0 * r.tipBps / BPS;
        uint256 tip1 = out1 * r.tipBps / BPS;
        out0 -= tip0;
        out1 -= tip1;
        if (out0 < r.min0 || out1 < r.min1) revert IMandate.Slippage();
        if (tip0 != 0) manager.take(r.c.key.currency0, r.keeper, tip0);
        if (tip1 != 0) manager.take(r.c.key.currency1, r.keeper, tip1);
        if (out0 != 0) manager.take(r.c.key.currency0, r.c.to, out0);
        if (out1 != 0) manager.take(r.c.key.currency1, r.c.to, out1);
        emit IMandate.OrderRun(r.c.key.toId(), r.c.actor, r.hash, r.kind, r.c.shares, tip0, tip1, r.keeper);
        return abi.encode(out0, out1);
    }

    /// @notice CLAIM SHARE (M11): the caller takes what the pool's swap-fee share has credited it, in both currencies.
    function claimShare(IPoolManager manager, PoolKey calldata key) external returns (uint256 amount0, uint256 amount1) {
        bytes memory answer = manager.unlock(abi.encode(CLAIM, abi.encode(key, msg.sender)));
        return abi.decode(answer, (uint256, uint256));
    }

    /// @dev Zero first, then burn the hook's claims and pay the caller (native ETH by the PoolManager's call).
    function _claim(IPoolManager manager, bytes memory args) private returns (bytes memory) {
        (PoolKey memory key, address recipient) = abi.decode(args, (PoolKey, address));
        PoolId id = key.toId();
        Store.Owed storage o = Store.store().owed[id][recipient];
        uint256 amount0 = o.amount0;
        uint256 amount1 = o.amount1;
        if (amount0 == 0 && amount1 == 0) revert IMandate.NothingPaid();
        o.amount0 = 0;
        o.amount1 = 0;
        Range.unpark(manager, key.currency0, amount0);
        Range.unpark(manager, key.currency1, amount1);
        if (amount0 != 0) manager.take(key.currency0, recipient, amount0);
        if (amount1 != 0) manager.take(key.currency1, recipient, amount1);
        emit IMandate.ShareClaimed(id, recipient, amount0, amount1);
        return abi.encode(amount0, amount1);
    }

    /// @dev The exit's tokens stay as the hook's credit at the PoolManager, the join spends that credit, and
    ///      what is left is paid out. A join that costs more than the exit gave reverts: the caller adds no
    ///      money in a SWITCH.
    function _switch(IPoolManager manager, bytes memory args) private returns (bytes memory) {
        (Call memory leaving, Call memory enter) = abi.decode(args, (Call, Call));
        (uint256 out0, uint256 out1) = _exit(manager, leaving);
        (uint256 owed0, uint256 owed1) = _join(manager, enter);
        if (owed0 > out0 || owed1 > out1) revert IMandate.Slippage();
        uint256 back0 = out0 - owed0;
        uint256 back1 = out1 - owed1;
        if (back0 != 0) manager.take(leaving.key.currency0, leaving.actor, back0);
        if (back1 != 0) manager.take(leaving.key.currency1, leaving.actor, back1);
        emit IMandate.Switched(leaving.key.toId(), enter.key.toId(), leaving.actor, back0, back1);
        return abi.encode(back0, back1);
    }

    /// @notice The hook's unlock callback: everything that moves money happens in here.
    function onUnlock(IPoolManager manager, bytes calldata data) external returns (bytes memory) {
        (uint8 action, bytes memory args) = abi.decode(data, (uint8, bytes));
        if (action == ORDER) return _order(manager, args);
        if (action == CLAIM) return _claim(manager, args);
        if (action == Curation.SETTLE || action == Curation.STEER) {
            Curation.onUnlock(manager, action, args);
            return "";
        }
        if (action >= Waits.WAIT) return Waits.onUnlock(manager, action, args);
        if (action >= Orders.PLACE) {
            Orders.onUnlock(manager, action, args);
            return "";
        }
        if (action == SWITCH) return _switch(manager, args);
        if (action != JOIN && action != EXIT) revert IMandate.BadAction();
        Call memory c = abi.decode(args, (Call));
        (uint256 amount0, uint256 amount1) = action == JOIN ? _join(manager, c) : _exit(manager, c);
        return abi.encode(amount0, amount1);
    }

    // ---- JOIN ----

    function _join(IPoolManager manager, Call memory c) private returns (uint256 owed0, uint256 owed1) {
        PoolId id = c.key.toId();
        Store.Layout storage s = Store.store();
        Store.Settings storage set = s.settings[id];
        if (set.curator == address(0)) revert IMandate.UnknownPool();
        // M10: a curator the registry no longer lists makes the pool close-only (asked here, never on the way out)
        if (set.registry != address(0) && !Plugins.listed(set.registry, set.curator)) revert IMandate.CloseOnly();
        // M8: the gate asks about the account that will HOLD the shares, never the payer (D2)
        if (!Gate.allows(id, set, c.to)) revert IMandate.NotAllowed();
        // new money needs a trusted price
        (bool live, uint160 sqrtRefX96) = Price.read(set.source, c.key.currency0, c.key.currency1, set.maxAge);
        if (!live) revert IMandate.NoPrice();
        _near(manager, id, set.offsetMax, sqrtRefX96);

        Store.Book storage book = s.book[id];
        Range.collect(manager, c.key, id, book);
        // settle the curator's fee first, so a newcomer never pays for an old gain
        uint256 before = Curation.settle(manager, id, sqrtRefX96);

        uint256 shareId = uint256(PoolId.unwrap(id));
        uint256 supply = s.totalSupply[shareId];
        (owed0, owed1) = supply == 0 ? _first(manager, c, id, book, sqrtRefX96) : _more(manager, c, id, book, supply);
        if (owed0 == 0 && owed1 == 0) revert IMandate.NothingPaid();
        if (owed0 > c.limit0 || owed1 > c.limit1) revert IMandate.Slippage();
        if (!c.held) {
            Pay.pull(manager, c.key.currency0, c.actor, owed0);
            Pay.pull(manager, c.key.currency1, c.actor, owed1);
        }
        if (s.totalSupply[shareId] > set.capacity) revert IMandate.OverCapacity();
        if (supply != 0) Curation.carry(manager, id, sqrtRefX96, before);
        emit IMandate.Joined(id, c.actor, c.to, c.shares, owed0, owed1);
    }

    /// @dev F2 A3: new money goes in only near Chainlink's price. A pool price pushed further than offsetMax (the
    ///      test STEER uses) would sell the joiner's deposit at the pushed price.
    function _near(IPoolManager manager, PoolId id, int24 offsetMax, uint160 sqrtRefX96) private view {
        (, int24 spot,,) = StateLibrary.getSlot0(manager, id);
        int256 gap = int256(spot) - TickMath.getTickAtSqrtPrice(sqrtRefX96);
        if (gap > offsetMax || -gap > offsetMax) revert IMandate.PoolPriceOff();
    }

    /// @dev The first deposit: one share per unit of liquidity. A few shares are locked for ever, so the
    ///      share price can never be inflated by whoever comes first. The hold basket starts as what the
    ///      range holds at Chainlink's price, so the ratio starts at exactly one.
    function _first(IPoolManager manager, Call memory c, PoolId id, Store.Book storage book, uint160 sqrtRefX96)
        private
        returns (uint256 owed0, uint256 owed1)
    {
        if (c.shares <= PoolMath.LOCKED_SHARES || c.shares > type(uint128).max) revert IMandate.BadFirstDeposit();
        (owed0, owed1) = Range.add(manager, c.key, id, book, c.shares);
        (book.hold0, book.hold1) = Range.amountsAt(sqrtRefX96, book.lower, book.upper, uint128(c.shares));
        uint256 shareId = uint256(PoolId.unwrap(id));
        Ledger.mint(c.actor, address(0), shareId, PoolMath.LOCKED_SHARES);
        Ledger.mint(c.actor, c.to, shareId, c.shares - PoolMath.LOCKED_SHARES);
    }

    /// @dev A later deposit pays for its slice of the range and of idle, each rounded up.
    function _more(IPoolManager manager, Call memory c, PoolId id, Store.Book storage book, uint256 supply)
        private
        returns (uint256 owed0, uint256 owed1)
    {
        uint256 moreLiquidity = PoolMath.costOf(Range.liquidity(manager, id, book), c.shares, supply);
        uint256 idle0 = PoolMath.costOf(book.idle0, c.shares, supply);
        uint256 idle1 = PoolMath.costOf(book.idle1, c.shares, supply);
        (owed0, owed1) = Range.add(manager, c.key, id, book, moreLiquidity);
        Range.park(manager, c.key.currency0, idle0);
        Range.park(manager, c.key.currency1, idle1);
        book.idle0 += idle0;
        book.idle1 += idle1;
        owed0 += idle0;
        owed1 += idle1;
        // the hold basket grows with the shares
        book.hold0 = FullMath.mulDivRoundingUp(book.hold0, supply + c.shares, supply);
        book.hold1 = FullMath.mulDivRoundingUp(book.hold1, supply + c.shares, supply);
        Ledger.mint(c.actor, c.to, uint256(PoolId.unwrap(id)), c.shares);
    }

    // ---- EXIT ----

    function _exit(IPoolManager manager, Call memory c) private returns (uint256 out0, uint256 out1) {
        PoolId id = c.key.toId();
        Store.Layout storage s = Store.store();
        Store.Settings storage set = s.settings[id];
        if (set.curator == address(0)) revert IMandate.UnknownPool();
        if (c.shares == 0) revert IMandate.NothingPaid();

        Store.Book storage book = s.book[id];
        // fees are collected even when Chainlink's price is stale
        Range.collect(manager, c.key, id, book);
        // leaving never waits for a price, and nothing inside SETTLE UP can stop it. No gas floor: a try that
        // runs out of gas leaves 1/64 of it, too little to finish the exit, so SETTLE UP cannot be skipped
        // by choosing the gas (a test sweeps the gas limits)
        (bool live, uint160 sqrtRefX96) = Price.read(set.source, c.key.currency0, c.key.currency1, set.maxAge);
        uint256 before = 0;
        if (live) {
            try Curation.settle(manager, id, sqrtRefX96) returns (uint256 ratio) {
                before = ratio;
            } catch {
                emit IMandate.SettleSkipped(id);
            }
        }

        uint256 shareId = uint256(PoolId.unwrap(id));
        uint256 supply = s.totalSupply[shareId];
        Ledger.burn(c.actor, c.actor, shareId, c.shares);
        (out0, out1) = _pay(manager, c, id, book, supply);
        if (out0 < c.limit0 || out1 < c.limit1) revert IMandate.Slippage();
        if (before != 0) {
            try Curation.carry(manager, id, sqrtRefX96, before) {} catch {}
        }
        emit IMandate.Exited(id, c.actor, c.to, c.shares, out0, out1);
        // F2 A7: tokens leave last, after every book change (a native-ETH payout calls the receiver)
        if (c.held) return (out0, out1);
        if (out0 != 0) manager.take(c.key.currency0, c.to, out0);
        if (out1 != 0) manager.take(c.key.currency1, c.to, out1);
    }

    /// @dev Frees the slice of the range and of idle, each rounded down, as the hook's credit; the exit pays it.
    function _pay(IPoolManager manager, Call memory c, PoolId id, Store.Book storage book, uint256 supply)
        private
        returns (uint256 out0, uint256 out1)
    {
        uint256 lessLiquidity = PoolMath.payoutOf(Range.liquidity(manager, id, book), c.shares, supply);
        uint256 idle0 = PoolMath.payoutOf(book.idle0, c.shares, supply);
        uint256 idle1 = PoolMath.payoutOf(book.idle1, c.shares, supply);
        (out0, out1) = Range.remove(manager, c.key, id, book, lessLiquidity);
        Range.unpark(manager, c.key.currency0, idle0);
        Range.unpark(manager, c.key.currency1, idle1);
        book.idle0 -= idle0;
        book.idle1 -= idle1;
        out0 += idle0;
        out1 += idle1;
        // the hold basket shrinks with the shares
        book.hold0 = FullMath.mulDiv(book.hold0, supply - c.shares, supply);
        book.hold1 = FullMath.mulDiv(book.hold1, supply - c.shares, supply);
    }
}
