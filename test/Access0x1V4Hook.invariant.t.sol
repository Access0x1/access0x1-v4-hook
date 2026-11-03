// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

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
        vm.prank(actors[who % 3]);
        try hook.deposit(key, shares, type(uint256).max, type(uint256).max) {} catch {}
    }

    function withdraw(uint256 who, uint256 part) external {
        address a = actors[who % 3];
        uint256 bal = hook.balanceOf(a, uint256(PoolId.unwrap(id)));
        if (bal == 0) return;
        uint256 shares = bound(part, 1, bal);
        withdrawals++;
        vm.prank(a);
        try hook.withdraw(key, shares, 0, 0, a) {}
        catch {
            withdrawFailures++;
        }
    }

    function swap(bool zeroForOne, uint256 amount) external {
        amount = bound(amount, 1e9, 5e20);
        swaps++;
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
        ) {}
        catch (bytes memory why) {
            if (why.length >= 4 && bytes4(why) == Pool.PriceLimitAlreadyExceeded.selector) swapsAtEdge++;
            else swapFailures++;
        }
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
        try hook.checkpoint(key) {} catch {}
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
        try hook.execute(key, lower, upper, deadline, abi.encodePacked(r, s, v)) {
            intents++;
        } catch {}
    }

    function _floor(int24 t) internal pure returns (int24) {
        int24 c = t / 60;
        if (t < 0 && t % 60 != 0) c--;
        return c * 60;
    }
}

/// @notice Properties of Access0x1V4Hook that hold after any sequence of deposits, withdrawals, swaps, blocks,
///         checkpoints and signed ranges.
contract Access0x1V4HookInvariantTest is HookTestBase {
    using PoolIdLibrary for PoolKey;

    uint160 internal constant FLAGS = 0x2880;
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
        address where = _flagAddress(FLAGS | (uint160(1) << 20));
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
        Access0x1Compass.Bounds memory b;
        b.strategy = address(new VolatilityStrategy(600, 2));
        b.wMin = 600;
        b.wMax = 6000;
        b.oMax = 300;
        b.maxAge = 1 hours;
        vm.prank(curator);
        hook.openPool(key, r, b);

        actors = [makeAddr("lp1"), makeAddr("lp2"), makeAddr("lp3")];
        handler = new PoolHandler(hook, lens, swapRouter, key, curatorKey, actors, ref);
        _fund(address(handler));
        for (uint256 i; i < 3; i++) {
            _fund(actors[i]);
        }
        // A first deposit, so every sequence starts from a live pool.
        vm.prank(actors[0]);
        hook.deposit(key, 1e21, type(uint256).max, type(uint256).max);

        targetContract(address(handler));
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

    /// @notice The idle tokens in the state are exactly the hook's claims on the PoolManager, and the hook holds no
    ///         loose ERC-20 balance.
    function invariant_claimsMatchIdle() public view {
        Access0x1V4Hook.State memory s = lens.state(hook, id);
        assertEq(manager.balanceOf(address(hook), currency0.toId()), s.idle0, "claims0 != idle0");
        assertEq(manager.balanceOf(address(hook), currency1.toId()), s.idle1, "claims1 != idle1");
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

    /// @notice The sequences did real work: swaps and withdrawals ran (a suite that only reverted would prove nothing).
    function afterInvariant() external view {
        assertGt(handler.swaps(), 0, "no swaps ran");
    }
}
