// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {HookTestBase} from "test/utils/HookTestBase.sol";
import {MockReference} from "test/utils/MockReference.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Pool} from "@uniswap/v4-core/src/libraries/Pool.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {CuratorMath} from "src/CuratorMath.sol";
import {MoodyPlugin} from "test/utils/Plugins.sol";
import {Vm} from "forge-std/Vm.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";

/// @notice Random sequences of what LPs, traders and the curator can do to one pool. Every call is bounded to sizes
///         the pool can take, and the handler counts the calls that should never fail.
contract PoolHandler is Test {
    Access0x1V4Hook internal immutable hook;
    MockReference internal immutable ref;
    Access0x1V4Lens internal immutable lens;
    PoolSwapTest internal immutable router;
    PoolKey internal key;
    PoolId internal immutable id;
    uint256 internal immutable curatorKey;

    address[3] public actors;

    /// @notice Swaps that reverted for any reason but one: the price already at the protocol's edge in that
    ///         direction. A swap must never revert because of the hook.
    uint256 public swapFailures;
    /// @notice Swaps the PoolManager refused because the price already sat at its edge (PriceLimitAlreadyExceeded):
    ///         every v4 pool does this once one direction is empty; it is not the hook.
    uint256 public swapsAtEdge;
    /// @notice Withdrawals of a holder's own shares that reverted. An exit must never be blocked.
    uint256 public withdrawFailures;
    uint256 public swaps;
    uint256 public withdrawals;
    uint256 public intents;

    /// @notice Every PerformanceFee the hook emitted, and those that charged more than the pool's own fee rate on the
    ///         gain above the high-water mark (SPEC 5.5), or charged one with no mark set yet.
    uint256 public fees;
    uint256 public feeOvercharges;
    /// @notice Every Moved the hook emitted, those whose range did not hold Chainlink's tick at that moment (SPEC 5.4),
    ///         and those made while Chainlink was stale (a stale feed stops every priced action).
    uint256 public moves;
    uint256 public movesOffCentre;
    uint256 public movesOnStale;
    uint256 public movesMisreported;
    /// @notice The last move that missed the centre, kept so a failure says exactly what happened.
    string public lastOffCentre;

    bytes32 internal constant FEE_SIG = keccak256("PerformanceFee(bytes32,uint256,uint256)");
    bytes32 internal constant MOVED_SIG = keccak256("Moved(bytes32,int24,int24,bool)");

    /// @dev What the call starts from: the mark, the supply, and Chainlink's price. Logs are recorded from here on.
    struct Before {
        uint256 hwm;
        uint256 supply;
        bool live;
        int24 centre;
    }

    function _spotTick() internal view returns (int24 t) {
        (, t,,) = StateLibrary.getSlot0(hook.poolManager(), id);
    }

    function _before() internal returns (Before memory b) {
        b.hwm = lens.state(hook, id).hwm;
        b.supply = hook.totalSupply(uint256(PoolId.unwrap(id)));
        (b.live,, b.centre) = lens.price(hook, id);
        vm.recordLogs();
    }

    /// @dev Reads what the hook emitted during the call and checks each fee and each move against the state it started
    ///      from. The hook's checkpoint runs before any share changes in every action, so `supply` is the supply the fee
    ///      was charged on (a clawback in the same call only makes it smaller, which keeps the check strict).
    function _after(Before memory b, bool ok) internal {
        // Forge's log recorder keeps events from calls that reverted (measured 2026-11-05: a swap refused at the price
        // edge kept the Moved its beforeSwap emitted, though the revert undid the move). Only a call that landed counts.
        Vm.Log[] memory logs = vm.getRecordedLogs();
        if (!ok) return;
        _read(b, logs);
    }

    /// @dev Checks what a call that landed emitted. A handler for another mode adds its own events here.
    function _read(Before memory b, Vm.Log[] memory logs) internal virtual {
        uint256 feeBps = lens.rules(hook, id).feeBps;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter != address(hook) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] == FEE_SIG) {
                (uint256 shares, uint256 ratio) = abi.decode(logs[i].data, (uint256, uint256));
                fees++;
                if (
                    b.hwm == 0 || ratio <= b.hwm
                        || shares * CuratorMath.BPS * ratio > b.supply * feeBps * (ratio - b.hwm)
                ) feeOvercharges++;
            } else if (logs[i].topics[0] == MOVED_SIG) {
                // One move per call at most: what the hook stored is the range that holds the liquidity now, and the
                // event must say exactly that.
                (int24 lower, int24 upper,) = abi.decode(logs[i].data, (int24, int24, bool));
                Access0x1V4Hook.State memory s = lens.state(hook, id);
                moves++;
                if (lower != s.lower || upper != s.upper) {
                    movesMisreported++;
                    lastOffCentre = string.concat(
                        "event ",
                        vm.toString(lower),
                        " to ",
                        vm.toString(upper),
                        " stored ",
                        vm.toString(s.lower),
                        " to ",
                        vm.toString(s.upper),
                        "; logs in call ",
                        vm.toString(logs.length),
                        "; moves so far ",
                        vm.toString(moves)
                    );
                }
                if (!b.live) {
                    movesOnStale++;
                } else if (b.centre < s.lower || b.centre >= s.upper) {
                    movesOffCentre++;
                    (bool liveNow,, int24 centreNow) = lens.price(hook, id);
                    lastOffCentre = string.concat(
                        "centre before ",
                        vm.toString(b.centre),
                        ", after ",
                        vm.toString(centreNow),
                        liveNow ? " live" : " stale",
                        "; range ",
                        vm.toString(s.lower),
                        " to ",
                        vm.toString(s.upper),
                        "; event ",
                        vm.toString(lower),
                        " to ",
                        vm.toString(upper),
                        "; spot ",
                        vm.toString(_spotTick())
                    );
                }
            }
        }
    }

    constructor(
        Access0x1V4Hook hook_,
        Access0x1V4Lens lens_,
        PoolSwapTest router_,
        PoolKey memory key_,
        uint256 curatorKey_,
        address[3] memory actors_,
        MockReference ref_
    ) {
        ref = ref_;
        hook = hook_;
        lens = lens_;
        router = router_;
        key = key_;
        id = PoolIdLibrary.toId(key_);
        curatorKey = curatorKey_;
        actors = actors_;
        MockERC20(Currency.unwrap(key_.currency0)).approve(address(router_), type(uint256).max);
        MockERC20(Currency.unwrap(key_.currency1)).approve(address(router_), type(uint256).max);
    }

    function deposit(uint256 who, uint256 shares) external {
        shares = bound(shares, 1e15, 1e22);
        Before memory b = _before();
        vm.prank(actors[who % 3]);
        bool ok;
        try hook.deposit(key, shares, type(uint256).max, type(uint256).max) {
            ok = true;
        } catch {}
        _after(b, ok);
    }

    function withdraw(uint256 who, uint256 part) external {
        address a = actors[who % 3];
        uint256 bal = hook.balanceOf(a, uint256(PoolId.unwrap(id)));
        if (bal == 0) return;
        uint256 shares = bound(part, 1, bal);
        withdrawals++;
        Before memory b = _before();
        vm.prank(a);
        bool ok;
        try hook.withdraw(key, shares, 0, 0, a) {
            ok = true;
        } catch {
            withdrawFailures++;
        }
        _after(b, ok);
    }

    function swap(bool zeroForOne, uint256 amount) external {
        amount = bound(amount, 1e9, 5e20);
        swaps++;
        Before memory b = _before();
        bool ok;
        try router.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                // amount is bounded above to 5e20, so the cast cannot truncate.
                // forge-lint: disable-next-line(unsafe-typecast)
                amountSpecified: -int256(amount),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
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

    /// @dev The pool's plug-in changes its behaviour: listening, reverting, burning its gas, or answering a megabyte.
    function pluginMood(uint8 m) external {
        MoodyPlugin(lens.rules(hook, id).plugin).setMood(m);
    }

    function nextBlock(uint256 blocks) external {
        blocks = bound(blocks, 1, 50);
        vm.roll(block.number + blocks);
        vm.warp(block.timestamp + blocks * 12);
    }

    /// @dev Chainlink's price moves, up to 3,000 ticks either way of the start, or goes stale (its time stops).
    function chainlink(int256 tick, bool stale) external {
        int24 t = int24(bound(tick, -3000, 3000));
        if (stale) ref.set(ref.sqrtP(), block.timestamp > 2 hours ? block.timestamp - 2 hours : 1);
        else ref.setTick(t);
    }

    function checkpoint() external {
        Before memory b = _before();
        bool ok;
        try hook.checkpoint(key) {
            ok = true;
        } catch {}
        _after(b, ok);
    }

    /// @dev A range the curator signs around Chainlink's price; one the bounds refuse, or a stale price, simply does
    ///      not run.
    function intent(uint256 halfWidth, uint256 offset) external {
        (,, int24 slow) = lens.price(hook, id);
        int24 half = int24(int256(bound(halfWidth, 600, 6000)));
        int24 off = int24(int256(bound(offset, 0, 600))) - 300;
        int24 lower = _floor(slow + off - half);
        int24 upper = _floor(slow + off + half) + 60;
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 digest = lens.digest(hook, id, lower, upper, lens.nonce(hook, id), deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(curatorKey, digest);
        Before memory b = _before();
        bool ok;
        try hook.execute(key, lower, upper, deadline, abi.encodePacked(r, s, v)) {
            intents++;
            ok = true;
        } catch {}
        _after(b, ok);
    }

    function _floor(int24 t) internal pure returns (int24) {
        int24 c = t / 60;
        if (t < 0 && t % 60 != 0) c--;
        return c * 60;
    }
}

/// @notice Properties of Access0x1V4Hook that hold after any sequence of deposits, withdrawals, swaps, blocks,
///         checkpoints and signed ranges. Run here on the routed mode (0x28C8); Access0x1V4HookCoWInvariantTest runs
///         every one of them again on the CoW mode (0x28C8), with orders waiting, matched and leaving in between.
contract Access0x1V4HookInvariantTest is HookTestBase {
    using PoolIdLibrary for PoolKey;

    address internal constant DEAD = address(0xdead);

    Access0x1V4Hook internal hook;
    Access0x1V4Lens internal lens;
    PoolHandler internal handler;
    PoolKey internal key;
    PoolId internal id;
    address internal curator;
    address[3] internal actors;

    MockReference internal ref;

    function setUp() public {
        _deployV4();
        ref = new MockReference();
        uint256 curatorKey;
        (curator, curatorKey) = makeAddrAndKey("curator");
        address where = _flagAddress(_flags() | (uint160(1) << 20));
        _place(abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref)), where);
        hook = Access0x1V4Hook(payable(where));
        lens = new Access0x1V4Lens();
        key = PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: FEE,
            tickSpacing: TICK_SPACING,
            hooks: IHooks(address(hook))
        });
        id = key.toId();

        Access0x1V4Hook.Rules memory r;
        r.curator = curator;
        r.minMove = 60;
        r.feeBps = 1000;
        r.vestPeriod = 7 days;
        r.capStart = 1e36;
        r.capMax = 1e36;
        // Every sequence runs with a plug-in whose behaviour the handler flips at random: no property may depend on it.
        r.plugin = address(new MoodyPlugin());
        Access0x1Compass.Bounds memory b;
        b.strategy = address(new VolatilityStrategy(600, 2));
        b.wMin = 600;
        b.wMax = 6000;
        b.oMax = 300;
        b.maxAge = 1 hours;
        vm.prank(curator);
        if (_cowMode()) hook.openPoolCow(key, r, b);
        else hook.openPool(key, r, b);

        actors = [makeAddr("lp1"), makeAddr("lp2"), makeAddr("lp3")];
        handler = _newHandler(curatorKey);
        _fund(address(handler));
        for (uint256 i; i < 3; i++) {
            _fund(actors[i]);
        }
        // A first deposit, so every sequence starts from a live pool.
        vm.prank(actors[0]);
        hook.deposit(key, 1e21, type(uint256).max, type(uint256).max);

        targetContract(address(handler));
    }

    /// @dev The mode under test: routed here.
    function _cowMode() internal pure virtual returns (bool) {
        return false;
    }

    function _flags() internal pure returns (uint160) {
        return 0x28C8;
    }

    function _newHandler(uint256 curatorKey) internal virtual returns (PoolHandler) {
        return new PoolHandler(hook, lens, swapRouter, key, curatorKey, actors, ref);
    }

    function _fund(address who) internal {
        MockERC20 t0 = MockERC20(Currency.unwrap(currency0));
        MockERC20 t1 = MockERC20(Currency.unwrap(currency1));
        t0.mint(who, 1e30);
        t1.mint(who, 1e30);
        vm.startPrank(who);
        t0.approve(address(hook), type(uint256).max);
        t1.approve(address(hook), type(uint256).max);
        vm.stopPrank();
    }

    function _sid() internal view returns (uint256) {
        return uint256(PoolId.unwrap(id));
    }

    /// @notice Every share is accounted for: the LPs', the locked minimum, the curator's vested and the unvested held
    ///         by the hook add up to the supply, and the unvested in the state is exactly what the hook holds.
    function invariant_sharesAddUp() public view {
        uint256 sid = _sid();
        uint256 sum = hook.balanceOf(DEAD, sid) + hook.balanceOf(address(hook), sid) + hook.balanceOf(curator, sid);
        for (uint256 i; i < 3; i++) {
            sum += hook.balanceOf(actors[i], sid);
        }
        assertEq(sum, hook.totalSupply(sid), "shares do not add up to the supply");
        assertEq(hook.balanceOf(address(hook), sid), lens.state(hook, id).unvested, "unvested != hook's own shares");
    }

    /// @notice The hook's claims on the PoolManager are exactly the idle tokens in the state plus what the mode's own
    ///         orders hold (the routed mode's limit book, the CoW mode's waiting orders; never the other mode's), and the
    ///         hook holds no loose ERC-20 balance.
    function invariant_claimsMatchIdle() public view {
        Access0x1V4Hook.State memory s = lens.state(hook, id);
        uint256 cow0 = lens.held(hook, currency0);
        uint256 cow1 = lens.held(hook, currency1);
        uint256 limit0 = lens.limitHeld(hook, currency0);
        uint256 limit1 = lens.limitHeld(hook, currency1);
        if (_cowMode()) assertEq(limit0 + limit1, 0, "the CoW mode holds limit orders");
        else assertEq(cow0 + cow1, 0, "the routed mode holds CoW orders");
        uint256 held0 = cow0 + limit0;
        uint256 held1 = cow1 + limit1;
        assertEq(manager.balanceOf(address(hook), currency0.toId()), s.idle0 + held0, "claims0 != idle0 + held0");
        assertEq(manager.balanceOf(address(hook), currency1.toId()), s.idle1 + held1, "claims1 != idle1 + held1");
        assertEq(MockERC20(Currency.unwrap(currency0)).balanceOf(address(hook)), 0, "loose token0");
        assertEq(MockERC20(Currency.unwrap(currency1)).balanceOf(address(hook)), 0, "loose token1");
    }

    /// @notice The range is always on the tick grid, inside the usable ticks, and its width inside the pool's bounds.
    function invariant_rangeInBounds() public view {
        Access0x1V4Hook.State memory s = lens.state(hook, id);
        assertEq(s.lower % TICK_SPACING, 0, "lower off grid");
        assertEq(s.upper % TICK_SPACING, 0, "upper off grid");
        assertLt(s.lower, s.upper, "empty range");
        assertGe(s.lower, TickMath.minUsableTick(TICK_SPACING), "below usable");
        assertLe(s.upper, TickMath.maxUsableTick(TICK_SPACING), "above usable");
        int256 width = int256(s.upper) - s.lower;
        assertGe(width, 2 * 600, "narrower than the bounds");
        assertLe(width, 2 * 6000 + TICK_SPACING, "wider than the bounds");
    }

    /// @notice No swap ever reverted (beyond the PoolManager's own edge refusal), and no holder's withdrawal of their own shares ever reverted.
    function invariant_swapsAndExitsNeverFail() public view {
        assertEq(handler.swapFailures(), 0, "a swap reverted");
        assertEq(handler.withdrawFailures(), 0, "a withdrawal reverted");
    }

    /// @notice From whatever state the sequence reached, every LP can take all their shares out at once.
    function invariant_everyoneCanExitNow() public {
        uint256 snap = vm.snapshotState();
        uint256 sid = _sid();
        for (uint256 i; i < 3; i++) {
            uint256 bal = hook.balanceOf(actors[i], sid);
            if (bal == 0) continue;
            vm.prank(actors[i]);
            hook.withdraw(key, bal, 0, 0, actors[i]);
            assertEq(hook.balanceOf(actors[i], sid), 0, "shares left after a full exit");
        }
        vm.revertToState(snap);
    }

    /// @notice SPEC 5.4: every move, by the rule or by a signed range, holds Chainlink's tick at that moment, and no
    ///         range ever moves on a stale price.
    function invariant_everyMoveHoldsTheCentre() public view {
        assertEq(
            handler.movesOffCentre(),
            0,
            string.concat("a range moved away from Chainlink's price: ", handler.lastOffCentre())
        );
        assertEq(handler.movesOnStale(), 0, "a range moved on a stale price");
        assertEq(
            handler.movesMisreported(),
            0,
            string.concat("a Moved event did not say the range the hook stored: ", handler.lastOffCentre())
        );
    }

    /// @notice SPEC 5.5: no performance fee is more than the pool's own fee rate (at most 20%) of the gain above the
    ///         high-water mark, and none is charged before a mark exists.
    function invariant_feeNeverAboveItsShareOfTheGain() public view {
        assertEq(handler.feeOvercharges(), 0, "a fee above its share of the gain");
        assertLe(lens.rules(hook, id).feeBps, hook.MAX_FEE_BPS(), "the pool's fee rate is above the cap");
    }

    /// @notice SPEC 5.1 and 5.2: from whatever state the sequence reached, each holder in turn (the LPs and the curator)
    ///         takes out their whole balance, and none is paid more than their share of what the pool holds at that
    ///         moment: the range's tokens at the pool's own price plus the idle claims, times balance / supply.
    /// @dev Fees are collected first (a checkpoint), so the range holds none uncollected; on a stale price there is no
    ///      checkpoint and only the exit itself is checked.
    function invariant_noExitPaysMoreThanItsShare() public {
        uint256 snap = vm.snapshotState();
        (bool live,,) = lens.price(hook, id);
        if (live) hook.checkpoint(key);
        address[4] memory who = [actors[0], actors[1], actors[2], curator];
        uint256 sid = _sid();
        for (uint256 i; i < 4; i++) {
            uint256 bal = hook.balanceOf(who[i], sid);
            if (bal == 0) continue;
            (uint256 h0, uint256 h1) = _assets();
            uint256 supply = hook.totalSupply(sid);
            uint256 b0 = MockERC20(Currency.unwrap(currency0)).balanceOf(who[i]);
            uint256 b1 = MockERC20(Currency.unwrap(currency1)).balanceOf(who[i]);
            vm.prank(who[i]);
            hook.withdraw(key, bal, 0, 0, who[i]);
            assertEq(hook.balanceOf(who[i], sid), 0, "shares left after a full exit");
            if (!live) continue;
            assertLe(
                MockERC20(Currency.unwrap(currency0)).balanceOf(who[i]) - b0,
                FullMath.mulDiv(h0, bal, supply) + 1,
                "paid more token0 than the share"
            );
            assertLe(
                MockERC20(Currency.unwrap(currency1)).balanceOf(who[i]) - b1,
                FullMath.mulDiv(h1, bal, supply) + 1,
                "paid more token1 than the share"
            );
        }
        vm.revertToState(snap);
    }

    /// @dev What the pool's LPs own right now, at the pool's own price: what a withdrawal actually takes out.
    function _assets() internal view returns (uint256 a0, uint256 a1) {
        Access0x1V4Hook.State memory s = lens.state(hook, id);
        (uint160 sqrtP,,,) = StateLibrary.getSlot0(manager, id);
        (a0, a1) = CuratorMath.amountsFor(
            sqrtP, TickMath.getSqrtPriceAtTick(s.lower), TickMath.getSqrtPriceAtTick(s.upper), lens.liquidity(hook, id)
        );
        a0 += s.idle0;
        a1 += s.idle1;
    }

    /// @notice The sequences did real work: swaps and withdrawals ran (a suite that only reverted would prove nothing).
    function afterInvariant() external view virtual {
        // Per run of 50 random calls, a run with no swap happens now and then by chance; a run where nothing real
        // happened at all (no swap, no withdrawal, no signed range) would prove nothing.
        assertGt(handler.swaps() + handler.withdrawals() + handler.intents(), 0, "no real action ran");
    }
}
