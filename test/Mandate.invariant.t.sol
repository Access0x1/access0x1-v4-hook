// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {console2} from "forge-std/console2.sol";
import {Fixture} from "./utils/Fixture.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Mandate} from "../src/Mandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {SettablePrice} from "./mocks/PriceSources.sol";

/// The random sequence: three providers, a swapper, the clock, Chainlink's price, gifts.
contract Handler is Test {
    Mandate hook;
    IPoolManager manager;
    PoolSwapTest router;
    SettablePrice source;
    MockERC20 token0;
    MockERC20 token1;
    PoolKey key;
    PoolId id;
    uint256 shareId;
    address[3] public actors;
    address swapper = makeAddr("swapper");

    uint160 constant PRICE_ONE = 2 ** 96;
    /// tokens given to the hook itself, which nobody owns
    uint256 public gifted0;
    uint256 public gifted1;
    uint256 public joins;
    uint256 public exits;
    uint256 public failedExits;
    uint256 public swaps;
    uint256 public settles;
    uint256 public moves;
    uint256 public settlesWithUnreleasedFee;
    /// moves of the range seen by `jumpAndFirstSwap`, and how many of them left more than a grid step's worth idle
    uint256 public placedMoves;
    uint256 public idleOverAStep;

    struct World {
        Mandate hook;
        IPoolManager manager;
        PoolSwapTest router;
        SettablePrice source;
        MockERC20 token0;
        MockERC20 token1;
        PoolKey key;
        PoolId id;
    }

    constructor(World memory w) {
        hook = w.hook;
        manager = w.manager;
        router = w.router;
        source = w.source;
        token0 = w.token0;
        token1 = w.token1;
        key = w.key;
        id = w.id;
        shareId = uint256(PoolId.unwrap(id));
        actors = [makeAddr("alice"), makeAddr("bob"), makeAddr("carol")];
        for (uint256 i; i < 4; ++i) {
            address who = i < 3 ? actors[i] : swapper;
            token0.mint(who, 1e40);
            token1.mint(who, 1e40);
            vm.startPrank(who);
            token0.approve(address(hook), type(uint256).max);
            token1.approve(address(hook), type(uint256).max);
            token0.approve(address(router), type(uint256).max);
            token1.approve(address(router), type(uint256).max);
            vm.stopPrank();
        }
    }

    function join(uint256 who, uint256 shares) external {
        address actor = actors[who % 3];
        shares = bound(shares, 1001, 1e24);
        vm.prank(actor);
        try hook.join(key, shares, type(uint256).max, type(uint256).max, actor, block.timestamp) {
            ++joins;
        } catch {}
    }

    function exit(uint256 who, uint256 shares) external {
        address actor = actors[who % 3];
        uint256 held = hook.balanceOf(actor, shareId);
        if (held == 0) return;
        shares = bound(shares, 1, held);
        vm.prank(actor);
        try hook.exit(key, shares, 0, 0, actor, block.timestamp) {
            ++exits;
        } catch {
            ++failedExits; // an exit must never fail: the invariant below requires zero
        }
    }

    function swap(bool zeroForOne, uint256 amountIn) external {
        if (StateLibrary.getLiquidity(manager, id) == 0) return;
        // stay inside the hook's range: with one range in the pool a larger swap only runs the price to v4's edge
        (, int24 spot,,) = StateLibrary.getSlot0(manager, id);
        Store.Book memory b = hook.bookOf(id);
        if (zeroForOne ? spot <= b.lower : spot >= b.upper) return;
        amountIn = bound(amountIn, 1e9, 1e20);
        uint160 limit = TickMath.getSqrtPriceAtTick(zeroForOne ? b.lower : b.upper);
        vm.prank(swapper);
        try router.swap(
            key,
            SwapParams(zeroForOne, -int256(amountIn), limit),
            PoolSwapTest.TestSettings(false, false),
            ""
        ) {
            ++swaps;
        } catch {}
    }

    /// A burst of trading there and back: the range earns fees, which is where a curator fee comes from.
    function trade(uint256 amountIn, uint256 rounds) external {
        uint128 liquidity = StateLibrary.getLiquidity(manager, id);
        if (liquidity < 1e12) return;
        amountIn = bound(amountIn, liquidity / 1e6, liquidity / 200);
        rounds = bound(rounds, 1, 4);
        for (uint256 i; i < rounds; ++i) {
            vm.startPrank(swapper);
            try router.swap(
                key,
                SwapParams(true, -int256(amountIn), TickMath.MIN_SQRT_PRICE + 1),
                PoolSwapTest.TestSettings(false, false),
                ""
            ) {
                ++swaps;
            } catch {}
            try router.swap(
                key,
                SwapParams(false, -int256(amountIn), TickMath.MAX_SQRT_PRICE - 1),
                PoolSwapTest.TestSettings(false, false),
                ""
            ) {
                ++swaps;
            } catch {}
            vm.stopPrank();
        }
    }

    function settle() external {
        try hook.settle(key) {
            ++settles;
            if (hook.balanceOf(address(hook), shareId) != 0) ++settlesWithUnreleasedFee;
        } catch {}
    }

    /// Time passes and Chainlink reports again, somewhere within 4% of where the pool opened.
    function tick(uint256 wait, uint256 priceSeed) external {
        vm.warp(block.timestamp + bound(wait, 1, 3 days));
        uint256 sqrtP = uint256(PRICE_ONE) * bound(priceSeed, 980, 1020) / 1000;
        source.set(uint160(sqrtP), block.timestamp);
    }

    /// The market trades the pool's own price to Chainlink's, and a new block starts: the next swap may
    /// then re-centre the range by the rule.
    function arbitrageAndNextBlock() external {
        vm.roll(block.number + 1);
        if (StateLibrary.getLiquidity(manager, id) == 0) return;
        (uint160 spot,,,) = StateLibrary.getSlot0(manager, id);
        uint160 target = source.sqrtPriceX96();
        if (spot == target) return;
        vm.prank(swapper);
        try router.swap(
            key, SwapParams(target < spot, -1e30, target), PoolSwapTest.TestSettings(false, false), ""
        ) {
            ++swaps;
        } catch {}
        Store.Book memory b = hook.bookOf(id);
        if (b.movedBlock == block.number) ++moves;
    }

    /// Chainlink jumps up to about 3,300 ticks, the market follows (out of the range when the jump is wide), and the
    /// next block's first swap asks the rule. After a move (plan 16, D2) at most one grid step's worth of one coin may
    /// stay idle, valued at the price the move placed at: Chainlink's when the hook's own swap set a floating pool
    /// there, else the pool's price before the swap. The step is L x (sqrtP - sqrtP x 1.0001^(-spacing/2)) / 2^96, plus
    /// v4's rounding (one unit of liquidity and two wei of each coin).
    function jumpAndFirstSwap(uint256 priceSeed, bool zeroForOne) external {
        uint256 sqrtP = uint256(PRICE_ONE) * bound(priceSeed, 850, 1150) / 1000;
        source.set(uint160(sqrtP), block.timestamp);
        vm.roll(block.number + 1);
        (uint160 spot,,,) = StateLibrary.getSlot0(manager, id);
        uint160 target = source.sqrtPriceX96();
        if (spot != target) {
            vm.prank(swapper);
            try router.swap(key, SwapParams(target < spot, -1e30, target), PoolSwapTest.TestSettings(false, false), "") {
                ++swaps;
            } catch {}
        }
        vm.roll(block.number + 1);
        (spot,,,) = StateLibrary.getSlot0(manager, id);
        uint160 limit = zeroForOne ? spot - 1 : spot + 1;
        uint160 placedAt = spot;
        vm.recordLogs();
        vm.prank(swapper);
        try router.swap(key, SwapParams(zeroForOne, -1, limit), PoolSwapTest.TestSettings(false, false), "") {
            ++swaps;
        } catch {
            return;
        }
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 swapSig = keccak256("Swap(bytes32,address,int128,int128,uint160,uint128,int24,uint24)");
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(manager) || logs[i].topics[0] != swapSig) continue;
            if (address(uint160(uint256(logs[i].topics[2]))) != address(hook)) continue;
            (,, placedAt,,,) = abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
        }
        Store.Book memory b = hook.bookOf(id);
        if (b.movedBlock != block.number) return;
        ++placedMoves;
        uint128 liq = StateLibrary.getPositionLiquidity(
            manager, id, keccak256(abi.encodePacked(address(hook), b.lower, b.upper, bytes32(0)))
        );
        uint256 below = FullMath.mulDiv(placedAt, TickMath.getSqrtPriceAtTick(-key.tickSpacing), 2 ** 96);
        uint256 step = FullMath.mulDiv(liq, placedAt - below, 2 ** 96);
        uint256 idle = _value(placedAt, b.idle0, b.idle1);
        if (idle > step + _value(placedAt, 2, 2) + 2 * uint256(placedAt) / 2 ** 96 + 2) ++idleOverAStep;
    }

    function _value(uint160 sqrtP, uint256 a0, uint256 a1) internal pure returns (uint256) {
        return FullMath.mulDiv(FullMath.mulDiv(a0, sqrtP, 2 ** 96), sqrtP, 2 ** 96) + a1;
    }

    /// Time passes and Chainlink stays silent: the price goes stale.
    function silence(uint256 wait) external {
        vm.warp(block.timestamp + bound(wait, 3601, 5 days));
    }

    function transfer(uint256 from, uint256 to, uint256 amount) external {
        address a = actors[from % 3];
        uint256 held = hook.balanceOf(a, shareId);
        if (held == 0) return;
        vm.prank(a);
        hook.transfer(actors[to % 3], shareId, bound(amount, 0, held));
    }

    function gift(uint256 amount0, uint256 amount1) external {
        amount0 = bound(amount0, 0, 1e24);
        amount1 = bound(amount1, 0, 1e24);
        token0.mint(address(hook), amount0);
        token1.mint(address(hook), amount1);
        gifted0 += amount0;
        gifted1 += amount1;
    }
}

/// The accounting promises as stateful invariants, over random sequences.
contract MandateInvariantTest is Fixture {
    Handler handler;
    uint256 shareId;

    function setUp() public override {
        super.setUp();
        _open();
        shareId = uint256(PoolId.unwrap(id));
        handler = new Handler(Handler.World(hook, manager, router, source, token0, token1, key, id));
        targetContract(address(handler));
    }

    function _holders() internal view returns (address[6] memory) {
        return [handler.actors(0), handler.actors(1), handler.actors(2), curator, address(hook), address(0)];
    }

    /// Share totals: every share is held by a provider, the curator, the hook (unreleased fee) or locked.
    function invariant_theSharesOfAllHoldersAddUpToTheSupply() public view {
        address[6] memory holders = _holders();
        uint256 sum;
        for (uint256 i; i < 6; ++i) {
            sum += hook.balanceOf(holders[i], shareId);
        }
        assertEq(sum, hook.totalSupply(shareId));
    }

    /// The buckets are labelled: what the hook holds for the curator is exactly the unreleased fee.
    function invariant_theHookHoldsExactlyTheUnreleasedFee() public view {
        assertEq(hook.balanceOf(address(hook), shareId), hook.bookOf(id).marks.unvested);
    }

    /// The books never claim more than the hook really has at the PoolManager.
    function invariant_theIdleBookIsCoveredByTheHooksClaims() public view {
        Store.Book memory b = hook.bookOf(id);
        assertGe(manager.balanceOf(address(hook), key.currency0.toId()), b.idle0);
        assertGe(manager.balanceOf(address(hook), key.currency1.toId()), b.idle1);
    }

    /// The hook never keeps tokens itself: only gifts are there, and nobody can claim them.
    function invariant_theHookHoldsNoTokensButGifts() public view {
        assertEq(token0.balanceOf(address(hook)), handler.gifted0());
        assertEq(token1.balanceOf(address(hook)), handler.gifted1());
    }

    /// "An exit never fails", inside the sequence itself: in any state, live price or stale.
    function invariant_noExitOfTheSequenceEverFailed() public view {
        assertEq(handler.failedExits(), 0);
    }

    /// Plan 16, D2: after every move of the range at most one grid step's worth of one coin stays idle.
    function invariant_afterEveryMoveAtMostOneGridStepIsIdle() public view {
        assertEq(handler.idleOverAStep(), 0);
    }

    function invariant_theMarksStayOrdered() public view {
        Store.Book memory b = hook.bookOf(id);
        assertLe(b.marks.clawBase, b.marks.clawTop);
        assertLe(b.marks.clawTop, b.marks.hwm);
    }

    /// "An exit never fails": after any sequence, every holder leaves with everything, one after the
    /// other, with a live price and with a stale one, and the PoolManager can pay them all.
    function invariant_everyHolderCanLeave_withAnyPrice() public {
        uint256 snap = vm.snapshotState();
        _everyoneLeaves();
        vm.revertToState(snap);
        vm.warp(block.timestamp + 10 days); // Chainlink has been silent for ten days
        _everyoneLeaves();
        vm.revertToState(snap);
    }

    function _everyoneLeaves() internal {
        address[6] memory holders = _holders();
        for (uint256 i; i < 4; ++i) {
            uint256 held = hook.balanceOf(holders[i], shareId);
            if (held == 0) continue;
            vm.prank(holders[i]);
            hook.exit(key, held, 0, 0, holders[i], block.timestamp);
            uint256 left = hook.balanceOf(holders[i], shareId);
            if (left != 0) {
                // only the curator: SETTLE UP inside its exit vested fee shares to it after `held` was read
                // (found by seed 0xdd11db1d…2c71 on 2026-11-17, on the code before and after the audit fixes)
                assertEq(holders[i], curator);
                vm.prank(holders[i]);
                hook.exit(key, left, 0, 0, holders[i], block.timestamp);
            }
            assertEq(hook.balanceOf(holders[i], shareId), 0);
        }
    }

    /// Printed after a run, so a green run can be checked for sequences that really joined, swapped and left.
    function afterInvariant() public view {
        console2.log("joins", handler.joins());
        console2.log("exits", handler.exits());
        console2.log("swaps", handler.swaps());
        console2.log("settles", handler.settles());
        console2.log("moves of the range seen", handler.moves());
        console2.log("moves placed and measured", handler.placedMoves());
        console2.log("settles that left an unreleased fee", handler.settlesWithUnreleasedFee());
    }
}
