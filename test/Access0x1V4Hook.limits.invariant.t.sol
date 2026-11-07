// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Access0x1V4HookInvariantTest, PoolHandler} from "test/Access0x1V4Hook.invariant.t.sol";
import {MockReference} from "test/utils/MockReference.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Limits} from "src/Access0x1Limits.sol";
import {IAccess0x1Book} from "src/interfaces/IAccess0x1Book.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Pool} from "@uniswap/v4-core/src/libraries/Pool.sol";
import {Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

/// @notice The fund's handler, plus what the routed mode's limit orders add: the LPs place asks and bids near the
///         price, take them back while they wait, take their share once filled, and swaps run to a price a few buckets
///         away so buckets are left part-crossed, crossed and filled. Every plain swap may now fill orders.
contract LimitsPoolHandler is PoolHandler {
    uint256 internal constant Q96 = 0x1000000000000000000000000;
    // forge-lint: disable-next-line(unsafe-typecast)
    bytes32 internal constant ASK_SALT = bytes32("A0X1 ask");
    // forge-lint: disable-next-line(unsafe-typecast)
    bytes32 internal constant BID_SALT = bytes32("A0X1 bid");
    bytes32 internal constant TOO_SMALL = keccak256(abi.encodeWithSelector(Access0x1Limits.TooSmall.selector));
    bytes32 internal constant TOO_LARGE = keccak256(abi.encodeWithSelector(Access0x1Limits.TooLarge.selector));

    struct Order {
        address owner;
        bool asks;
        int24 lower;
        uint64 epoch;
    }

    struct Bucket {
        bool asks;
        int24 lower;
    }

    Order[] internal orders;
    Bucket[] internal buckets;
    mapping(bytes32 => bool) internal seen;

    uint256 public places;
    /// @notice Places refused with TooSmall (an amount that buys no liquidity in its bucket) or TooLarge (more than four
    ///         buckets hold, or past the usable ticks): the two refusals allowed.
    uint256 public placesTooSmall;
    uint256 public placesTooLarge;
    /// @notice Places that took more than one bucket.
    uint256 public spills;
    /// @notice Places of a valid bucket on its side of the price that reverted for any other reason. Never allowed.
    uint256 public placeFailures;
    uint256 public cancels;
    uint256 public takes;
    /// @notice An owner's cancel of its own waiting order, or take of its own filled one, that reverted. Never allowed.
    uint256 public leaveFailures;
    /// @notice Owners paid other than what the event said, a take paid other than what the book owed, or a cancel that
    ///         took other than the order's own liquidity out of the pool.
    uint256 public paidWrong;
    uint256 public fills;
    /// @notice Fills of a bucket the price had not passed whole at the end of the swap.
    uint256 public fillsOutOfPlace;
    /// @notice Fills that paid less than the bucket's own worst price for what its orders sold.
    uint256 public fillsBelowPrice;
    /// @notice Fills that failed with all of FILL_GAS. Never allowed: nothing in these runs makes one fail.
    uint256 public skips;
    bytes public lastFailure;
    string public lastFailureWhat;
    string public lastBadFill;
    /// @dev How many buckets the place being made took.
    uint256 internal placedNow;
    /// @dev What the last LimitCancelled or LimitTaken said it paid.
    uint256 internal said0;
    uint256 internal said1;

    constructor(
        Access0x1V4Hook hook_,
        Access0x1V4Lens lens_,
        PoolSwapTest router_,
        PoolKey memory key_,
        uint256 curatorKey_,
        address[3] memory actors_,
        MockReference ref_
    ) PoolHandler(hook_, lens_, router_, key_, curatorKey_, actors_, ref_) {
        // Enough to swap through buckets filled to their caps.
        MockERC20(Currency.unwrap(key_.currency0)).mint(address(this), 1e36);
        MockERC20(Currency.unwrap(key_.currency1)).mint(address(this), 1e36);
    }

    function allOrders() external view returns (Order[] memory) {
        return orders;
    }

    function allBuckets() external view returns (Bucket[] memory) {
        return buckets;
    }

    /// @dev An ask or a bid by one of the LPs, one to eight buckets from the price on its own side, of any size.
    function placeOrder(uint256 who, bool asks, uint256 dist, uint256 amount) external {
        (bool usable, int24 lower) = _bucket(asks, dist);
        if (!usable) return;
        _tryPlace(actors[who % 3], asks, lower, bound(amount, 1e9, 1e20));
    }

    /// @dev An order of a tenth to four and a half times what one bucket may hold, so it fills buckets to their cap and
    ///         goes on into the next ones, or is refused when four have no room for it.
    function placeLarge(uint256 who, bool asks, uint256 dist, uint256 tenths) external {
        (bool usable, int24 lower) = _bucket(asks, dist);
        if (!usable) return;
        uint256 liquidity = Access0x1Limits.maxBucketLiquidity(key.tickSpacing) * bound(tenths, 1, 45) / 10;
        uint160 a = TickMath.getSqrtPriceAtTick(lower);
        uint160 b = TickMath.getSqrtPriceAtTick(lower + key.tickSpacing);
        // An amount past 128 bits is TooLarge by name; keep it to what one bucket's price can express.
        if (liquidity > type(uint128).max) return;
        uint256 amount = asks
            ? SqrtPriceMath.getAmount0Delta(a, b, uint128(liquidity), false)
            : SqrtPriceMath.getAmount1Delta(a, b, uint128(liquidity), false);
        if (amount == 0 || amount > type(uint128).max) return;
        address owner = actors[who % 3];
        MockERC20(Currency.unwrap(asks ? key.currency0 : key.currency1)).mint(owner, amount);
        _tryPlace(owner, asks, lower, amount);
    }

    function _bucket(bool asks, uint256 dist) internal view returns (bool usable, int24 lower) {
        int24 s = key.tickSpacing;
        int24 n = int24(int256(bound(dist, 1, 8)));
        int24 base = _floor(_spotTick());
        lower = asks ? base + n * s : base - n * s;
        usable = lower >= TickMath.minUsableTick(s) && lower <= TickMath.maxUsableTick(s) - s;
    }

    function _tryPlace(address owner, bool asks, int24 lower, uint256 amount) internal {
        places++;
        placedNow = 0;
        Before memory b = _before();
        bool ok;
        vm.prank(owner);
        try IAccess0x1Book(address(hook)).place(key, lower, asks, amount) {
            ok = true;
        } catch (bytes memory why) {
            if (keccak256(why) == TOO_SMALL) {
                placesTooSmall++;
            } else if (keccak256(why) == TOO_LARGE) {
                placesTooLarge++;
            } else {
                placeFailures++;
                lastFailure = why;
                lastFailureWhat = string.concat(
                    "place ", asks ? "ask" : "bid", " at ", vm.toString(lower), " of ", vm.toString(amount)
                );
            }
        }
        // _read records every bucket the place took, from its LimitPlaced events.
        _after(b, ok);
        if (placedNow > 1) spills++;
    }

    /// @dev Records one part of a place: the owner's order in one bucket's open epoch.
    function _record(address owner, bool asks, int24 lower, uint64 e) internal {
        placedNow++;
        orders.push(Order(owner, asks, lower, e));
        bytes32 k = keccak256(abi.encode(asks, lower));
        if (!seen[k]) {
            seen[k] = true;
            buckets.push(Bucket(asks, lower));
        }
    }

    /// @dev An order leaves: its owner cancels it while its epoch is open, or takes its share once it filled.
    function leaveOrder(uint256 i) external {
        if (orders.length == 0) return;
        i %= orders.length;
        Order memory o = orders[i];
        orders[i] = orders[orders.length - 1];
        orders.pop();
        if (lens.limitSize(hook, id, o.asks, o.lower, o.epoch, o.owner) == 0) return;
        (uint64 open,) = lens.limitOpenEpoch(hook, id, o.asks, o.lower);
        if (o.epoch == open) _cancel(o);
        else _take(o);
    }

    function _cancel(Order memory o) internal {
        uint128 size = lens.limitSize(hook, id, o.asks, o.lower, o.epoch, o.owner);
        uint128 inPool = _inPool(o.asks, o.lower);
        uint256 b0 = key.currency0.balanceOf(o.owner);
        uint256 b1 = key.currency1.balanceOf(o.owner);
        cancels++;
        Before memory b = _before();
        bool ok;
        vm.prank(o.owner);
        try IAccess0x1Book(address(hook)).cancel(key, o.lower, o.asks) {
            ok = true;
        } catch (bytes memory why) {
            _leaveFailed(why, "cancel", o);
        }
        _after(b, ok);
        if (!ok) return;
        if (
            _inPool(o.asks, o.lower) != inPool - size || key.currency0.balanceOf(o.owner) - b0 != said0
                || key.currency1.balanceOf(o.owner) - b1 != said1
        ) paidWrong++;
    }

    function _take(Order memory o) internal {
        (uint256 owed0, uint256 owed1) = lens.limitOwed(hook, id, o.asks, o.lower, o.epoch, o.owner);
        uint256 b0 = key.currency0.balanceOf(o.owner);
        uint256 b1 = key.currency1.balanceOf(o.owner);
        takes++;
        Before memory b = _before();
        bool ok;
        vm.prank(o.owner);
        try IAccess0x1Book(address(hook)).take(key, o.lower, o.asks, o.epoch) {
            ok = true;
        } catch (bytes memory why) {
            _leaveFailed(why, "take", o);
        }
        _after(b, ok);
        if (!ok) return;
        uint256 got0 = key.currency0.balanceOf(o.owner) - b0;
        uint256 got1 = key.currency1.balanceOf(o.owner) - b1;
        if (got0 != owed0 || got1 != owed1 || got0 != said0 || got1 != said1) paidWrong++;
    }

    function _leaveFailed(bytes memory why, string memory what, Order memory o) internal {
        leaveFailures++;
        lastFailure = why;
        lastFailureWhat = string.concat(
            what, o.asks ? " ask at " : " bid at ", vm.toString(o.lower), " epoch ", vm.toString(o.epoch)
        );
    }

    /// @dev A swap to a price one to twelve buckets away, so it stops inside a bucket or just past one.
    function swapTo(bool zeroForOne, uint256 dist) external {
        int24 t = _spotTick();
        int24 n = int24(int256(bound(dist, 1, 12)));
        int24 target = zeroForOne ? t - n * key.tickSpacing : t + n * key.tickSpacing;
        if (target <= TickMath.MIN_TICK || target >= TickMath.MAX_TICK) return;
        swaps++;
        Before memory b = _before();
        bool ok;
        try router.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne, amountSpecified: -1e34, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(target)
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        ) {
            ok = true;
        } catch (bytes memory why) {
            if (why.length >= 4 && bytes4(why) == Pool.PriceLimitAlreadyExceeded.selector) swapsAtEdge++;
            else swapFailures++;
        }
        _after(b, ok);
    }

    function _inPool(bool asks, int24 lower) internal view returns (uint128) {
        bytes32 pos =
            Position.calculatePositionKey(address(hook), lower, lower + key.tickSpacing, asks ? ASK_SALT : BID_SALT);
        return StateLibrary.getPositionLiquidity(hook.poolManager(), id, pos);
    }

    function _read(Before memory b, Vm.Log[] memory logs) internal override {
        super._read(b, logs);
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter != address(hook) || logs[i].topics.length == 0) continue;
            bytes32 sig = logs[i].topics[0];
            if (sig == Access0x1Limits.LimitPlaced.selector) {
                (bool asks, int24 lower, uint64 e,,) = abi.decode(logs[i].data, (bool, int24, uint64, uint128, uint256));
                _record(address(uint160(uint256(logs[i].topics[2]))), asks, lower, e);
            } else if (sig == Access0x1Limits.LimitFilled.selector) {
                _checkFill(logs[i].data);
            } else if (sig == Access0x1Limits.LimitCancelled.selector) {
                (,,,, said0, said1) = abi.decode(logs[i].data, (bool, int24, uint64, uint128, uint256, uint256));
            } else if (sig == Access0x1Limits.LimitTaken.selector) {
                (,,, said0, said1) = abi.decode(logs[i].data, (bool, int24, uint64, uint256, uint256));
            } else if (sig == Access0x1Limits.FillSkipped.selector) {
                skips++;
            }
        }
    }

    /// @dev A filled bucket: the price ended past it whole, and its orders got at least the bucket's worst price for what
    ///      they put in (an ask its lower tick's price, a bid its upper tick's), rounded down on the bound.
    function _checkFill(bytes memory data) internal {
        (bool asks, int24 lower, uint64 e, uint256 a0, uint256 a1) =
            abi.decode(data, (bool, int24, uint64, uint256, uint256));
        fills++;
        int24 s = key.tickSpacing;
        int24 t = _spotTick();
        if (asks ? t < lower + s : t >= lower) {
            fillsOutOfPlace++;
            lastBadFill = string.concat("filled at ", vm.toString(lower), " with the price at ", vm.toString(t));
        }
        uint128 liquidity = lens.limitEpoch(hook, id, asks, lower, e).liquidity;
        uint160 sa = TickMath.getSqrtPriceAtTick(lower);
        uint160 sb = TickMath.getSqrtPriceAtTick(lower + s);
        uint256 least;
        uint256 got;
        if (asks) {
            uint256 sold = SqrtPriceMath.getAmount0Delta(sa, sb, liquidity, true);
            least = FullMath.mulDiv(FullMath.mulDiv(sold, sa, Q96), sa, Q96);
            got = a1;
        } else {
            uint256 sold = SqrtPriceMath.getAmount1Delta(sa, sb, liquidity, true);
            least = FullMath.mulDiv(FullMath.mulDiv(sold, Q96, sb), Q96, sb);
            got = a0;
        }
        // What an order sold is rounded up and what the pool pays out is rounded down, each by at most one unit of its
        // currency, and the handler's prices are within a factor of two of one: so a dust order may fall two units short
        // of the bound and no more. (Found by a run with an order of 10^4 wei at tick -480: it sold 1 and was paid 0.)
        if (got + 2 < least) {
            fillsBelowPrice++;
            lastBadFill = string.concat(
                "fill at ", vm.toString(lower), " paid ", vm.toString(got), " below ", vm.toString(least)
            );
        }
    }
}

/// @notice Every property of the fund, again on the routed mode (0x28C0) with limit orders placed, part-crossed,
///         filled, cancelled and taken in between; plus what the order book itself promises: each bucket's position in
///         the pool is exactly its open epoch, the bitmap and the side counts mark exactly the buckets holding orders,
///         what the book holds is exactly what its epochs keep, every fill is past its bucket at no worse than the
///         bucket's price, every owner is paid exactly what is owed, and every owner can always leave.
contract Access0x1V4HookLimitsInvariantTest is Access0x1V4HookInvariantTest {
    // forge-lint: disable-next-line(unsafe-typecast)
    bytes32 internal constant ASK_SALT = bytes32("A0X1 ask");
    // forge-lint: disable-next-line(unsafe-typecast)
    bytes32 internal constant BID_SALT = bytes32("A0X1 bid");

    function _newHandler(uint256 curatorKey) internal override returns (PoolHandler) {
        return new LimitsPoolHandler(hook, lens, swapRouter, key, curatorKey, actors, ref);
    }

    function _limits() internal view returns (LimitsPoolHandler) {
        return LimitsPoolHandler(address(handler));
    }

    function _inPool(bool asks, int24 lower) internal view returns (uint128) {
        bytes32 pos =
            Position.calculatePositionKey(address(hook), lower, lower + TICK_SPACING, asks ? ASK_SALT : BID_SALT);
        return StateLibrary.getPositionLiquidity(manager, id, pos);
    }

    /// @notice A valid place is refused only for an amount that buys no liquidity, and an owner's cancel or take never
    ///         reverts; no fill that had all of FILL_GAS ever failed.
    function invariant_orderCallsNeverFail() public view {
        string memory why = string.concat(_limits().lastFailureWhat(), ": ", vm.toString(_limits().lastFailure()));
        assertEq(_limits().placeFailures(), 0, string.concat("a valid place reverted: ", why));
        assertEq(_limits().leaveFailures(), 0, string.concat("an owner could not leave: ", why));
        assertEq(_limits().skips(), 0, "a fill with all of its gas failed");
    }

    function invariant_everyFillIsPastItsBucket_AtNoWorseThanItsPrice() public view {
        assertEq(
            _limits().fillsOutOfPlace(), 0, string.concat("a fill before the price passed: ", _limits().lastBadFill())
        );
        assertEq(_limits().fillsBelowPrice(), 0, string.concat("a fill below its price: ", _limits().lastBadFill()));
    }

    function invariant_ownersArePaidWhatTheyAreOwed() public view {
        assertEq(_limits().paidWrong(), 0, "an owner was paid other than what the book owed");
    }

    /// @notice Each bucket an order ever joined: its position in the pool is exactly its open epoch's liquidity, its bit
    ///         is set exactly when that is not zero, the side counts exactly the buckets set, and no live ask lies below
    ///         the floor nor any live bid above the top.
    function invariant_bucketsAreExactlyTheirOpenEpochs() public view {
        LimitsPoolHandler.Bucket[] memory bs = _limits().allBuckets();
        Access0x1Limits.Side memory side = lens.limitSides(hook, id);
        uint256 liveAsks;
        uint256 liveBids;
        for (uint256 i; i < bs.length; i++) {
            (uint64 e, bool used) = lens.limitOpenEpoch(hook, id, bs[i].asks, bs[i].lower);
            assertTrue(used, "a bucket an order joined reads as never used");
            uint128 liquidity = lens.limitEpoch(hook, id, bs[i].asks, bs[i].lower, e).liquidity;
            assertEq(_inPool(bs[i].asks, bs[i].lower), liquidity, "a bucket's position != its open epoch");
            bool live = lens.limitLive(hook, id, bs[i].asks, bs[i].lower, TICK_SPACING);
            assertEq(live, liquidity != 0, "a bucket's bit != whether its open epoch holds orders");
            if (!live) continue;
            if (bs[i].asks) {
                liveAsks++;
                assertGe(bs[i].lower, side.askFloor, "a live ask below the floor");
            } else {
                liveBids++;
                assertLe(bs[i].lower, side.bidTop, "a live bid above the top");
            }
        }
        assertEq(side.asks, liveAsks, "the ask count != the buckets holding asks");
        assertEq(side.bids, liveBids, "the bid count != the buckets holding bids");
    }

    /// @notice What the book holds in each currency is exactly what its epochs keep, open (fees kept) and filled
    ///         (proceeds and fees not yet taken).
    function invariant_heldIsExactlyWhatTheEpochsKeep() public view {
        LimitsPoolHandler.Bucket[] memory bs = _limits().allBuckets();
        uint256 h0;
        uint256 h1;
        for (uint256 i; i < bs.length; i++) {
            (uint64 open,) = lens.limitOpenEpoch(hook, id, bs[i].asks, bs[i].lower);
            for (uint64 e; e <= open; e++) {
                Access0x1Limits.Epoch memory ep = lens.limitEpoch(hook, id, bs[i].asks, bs[i].lower, e);
                if (bs[i].asks) {
                    h1 += ep.out;
                    h0 += ep.back;
                } else {
                    h0 += ep.out;
                    h1 += ep.back;
                }
            }
        }
        assertEq(lens.limitHeld(hook, currency0), h0, "currency0 held != what the epochs keep");
        assertEq(lens.limitHeld(hook, currency1), h1, "currency1 held != what the epochs keep");
    }

    /// @notice From whatever state the sequence reached, every owner takes every order out at once (a cancel while its
    ///         epoch is open, a take once it filled), and then the book holds nothing, no bucket is in the pool or
    ///         counted, and the hook's claims are the fund's idle claims alone.
    function invariant_everyOwnerCanLeaveNow() public {
        uint256 snap = vm.snapshotState();
        LimitsPoolHandler.Order[] memory os = _limits().allOrders();
        for (uint256 i; i < os.length; i++) {
            LimitsPoolHandler.Order memory o = os[i];
            if (lens.limitSize(hook, id, o.asks, o.lower, o.epoch, o.owner) == 0) continue;
            (uint64 open,) = lens.limitOpenEpoch(hook, id, o.asks, o.lower);
            vm.prank(o.owner);
            if (o.epoch == open) IAccess0x1Book(address(hook)).cancel(key, o.lower, o.asks);
            else IAccess0x1Book(address(hook)).take(key, o.lower, o.asks, o.epoch);
        }
        assertEq(lens.limitHeld(hook, currency0), 0, "currency0 held after every order left");
        assertEq(lens.limitHeld(hook, currency1), 0, "currency1 held after every order left");
        Access0x1Limits.Side memory side = lens.limitSides(hook, id);
        assertEq(uint256(side.asks) + side.bids, 0, "a bucket still counted after every order left");
        LimitsPoolHandler.Bucket[] memory bs = _limits().allBuckets();
        for (uint256 i; i < bs.length; i++) {
            assertEq(_inPool(bs[i].asks, bs[i].lower), 0, "a bucket still in the pool after every order left");
        }
        Access0x1V4Hook.State memory s = lens.state(hook, id);
        assertEq(manager.balanceOf(address(hook), currency0.toId()), s.idle0, "claims0 != idle0 once orders left");
        assertEq(manager.balanceOf(address(hook), currency1.toId()), s.idle1, "claims1 != idle1 once orders left");
        vm.revertToState(snap);
    }

    /// @notice Each bucket's open epoch holds at most maxBucketLiquidity, so orders never hold more than half of a tick.
    function invariant_noBucketHoldsMoreThanItsCap() public view {
        LimitsPoolHandler.Bucket[] memory bs = _limits().allBuckets();
        uint256 cap = Access0x1Limits.maxBucketLiquidity(TICK_SPACING);
        for (uint256 i; i < bs.length; i++) {
            assertLe(_inPool(bs[i].asks, bs[i].lower), cap, "a bucket holds more than its cap");
        }
    }

    function afterInvariant() external view override {
        LimitsPoolHandler h = _limits();
        assertGt(
            h.swaps() + h.withdrawals() + h.intents() + h.places() + h.cancels() + h.takes(), 0, "no real action ran"
        );
    }
}
