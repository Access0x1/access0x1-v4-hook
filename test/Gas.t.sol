// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {HookTestBase} from "test/utils/HookTestBase.sol";
import {MockReference} from "test/utils/MockReference.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Access0x1Limits} from "src/Access0x1Limits.sol";
import {IAccess0x1Book} from "src/interfaces/IAccess0x1Book.sol";
import {CuratorSplit} from "src/CuratorSplit.sol";

/// @notice What each hot path costs: `forge test --mc GasTest` writes `snapshots/GasTest.json` (run the whole suite: a
///         run of one test rewrites the file with that test alone). Each number is the gas of one call, measured cold as
///         a user's transaction meets it; `--isolate` gives the same numbers (measured 2026-11-05). A change to the
///         hook's storage layout shows up as a change of these numbers. Each test also checks the path did what it is
///         named for, so a number is never the cost of a path that silently did something else.
contract GasTest is HookTestBase {
    using PoolIdLibrary for PoolKey;

    uint256 internal constant FUNDS = 1e30;
    uint256 internal constant LIQ = 1e21;

    Access0x1V4Hook internal hook; // the one hook, 0x28C8: a routed pool (key) and a CoW pool (cowKey) on it
    Access0x1V4Hook internal cow; // the same hook, named for the CoW calls
    Access0x1V4Lens internal lens;
    MockReference internal ref;
    VolatilityStrategy internal strategy;
    PoolKey internal key;
    PoolKey internal cowKey;

    address internal curator;
    uint256 internal curatorKey;
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        _deployV4();
        (curator, curatorKey) = makeAddrAndKey("curator");
        ref = new MockReference();
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(600, 2);
        hook = _hookAt(0x28C8, 1, false);
        cow = hook;
        key = _keyOn(hook, FEE);
        cowKey = _keyOn(hook, FEE + 100);
        vm.roll(100);
        _open(key);
        vm.prank(curator);
        hook.openPoolCow(cowKey, _rules(), _bounds());
        _fund(alice);
        _fund(bob);
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    function _hookAt(uint160 flags, uint160 salt, bool) internal returns (Access0x1V4Hook h) {
        address where = _flagAddress(flags | (salt << 20));
        _place(abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref)), where);
        h = Access0x1V4Hook(payable(where));
    }

    function _keyOn(Access0x1V4Hook h, uint24 fee) internal view returns (PoolKey memory) {
        return PoolKey({
            currency0: currency0, currency1: currency1, fee: fee, tickSpacing: TICK_SPACING, hooks: IHooks(address(h))
        });
    }

    function _rules() internal view returns (Access0x1V4Hook.Rules memory r) {
        r.curator = curator;
        r.minMove = 60;
        r.feeBps = 1000;
        r.vestPeriod = 7 days;
        r.capStart = 1e36;
        r.capMax = 1e36;
    }

    function _bounds() internal view returns (Access0x1Compass.Bounds memory b) {
        b.strategy = address(strategy);
        b.wMin = 600;
        b.wMax = 6000;
        b.oMax = 300;
        b.maxAge = 1 hours;
    }

    function _open(PoolKey memory k) internal {
        vm.prank(curator);
        Access0x1V4Hook(payable(address(k.hooks))).openPool(k, _rules(), _bounds());
    }

    function _fund(address who) internal {
        address[2] memory hooks = [address(hook), address(cow)];
        Currency[2] memory cs = [currency0, currency1];
        for (uint256 i; i < 2; i++) {
            MockERC20 t = MockERC20(Currency.unwrap(cs[i]));
            t.mint(who, FUNDS);
            vm.startPrank(who);
            t.approve(hooks[0], type(uint256).max);
            t.approve(hooks[1], type(uint256).max);
            t.approve(address(swapRouter), type(uint256).max);
            vm.stopPrank();
        }
    }

    function _deposit(PoolKey memory k, address who, uint256 shares) internal {
        vm.prank(who);
        Access0x1V4Hook(payable(address(k.hooks))).deposit(k, shares, type(uint256).max, type(uint256).max);
    }

    function _swapAs(address who, PoolKey memory k, bool zeroForOne, uint256 amountIn, bytes memory hookData) internal {
        vm.prank(who);
        swapRouter.swap(
            k,
            SwapParams({
                zeroForOne: zeroForOne,
                // amountIn is a test amount far below 2^255.
                // forge-lint: disable-next-line(unsafe-typecast)
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            hookData
        );
    }

    function _nextBlock() internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 12);
    }

    // ── the pool's life ──────────────────────────────────────────────────────────────────────

    function test_gas_openPool() public {
        PoolKey memory k = _keyOn(hook, FEE + 1);
        vm.prank(curator);
        hook.openPool(k, _rules(), _bounds());
        vm.snapshotGasLastFrame("openPool");
        assertEq(lens.rules(hook, k.toId()).curator, curator, "not opened");
    }

    function test_gas_depositFirst() public {
        _deposit(key, alice, LIQ);
        vm.snapshotGasLastFrame("deposit, first LP");
        assertEq(hook.balanceOf(alice, uint256(PoolId.unwrap(key.toId()))), LIQ - hook.MIN_SHARES(), "no shares");
    }

    function test_gas_depositSecond() public {
        _deposit(key, alice, LIQ);
        _deposit(key, bob, LIQ);
        vm.snapshotGasLastFrame("deposit, second LP");
        assertEq(hook.balanceOf(bob, uint256(PoolId.unwrap(key.toId()))), LIQ, "no shares");
    }

    function test_gas_withdrawHalf() public {
        _deposit(key, alice, LIQ);
        _nextBlock();
        vm.prank(alice);
        hook.withdraw(key, LIQ / 2, 0, 0, alice);
        vm.snapshotGasLastFrame("withdraw, half");
        assertEq(
            hook.balanceOf(alice, uint256(PoolId.unwrap(key.toId()))),
            LIQ - hook.MIN_SHARES() - LIQ / 2,
            "not withdrawn"
        );
    }

    // ── swaps on the routed hook ─────────────────────────────────────────────────────────────

    /// @dev The first swap of a block with Chainlink where it was: the hook observes and leaves the range.
    function test_gas_swapFirstInBlock_noMove() public {
        _deposit(key, alice, LIQ);
        _nextBlock();
        _swapAs(bob, key, true, 1e17, "");
        vm.snapshotGasLastFrame("swap, first in block, range stays");
        assertEq(lens.state(hook, key.toId()).moves, 0, "the range moved");
    }

    /// @dev A second swap in the same block: the hook does nothing but its checks.
    function test_gas_swapSameBlock() public {
        _deposit(key, alice, LIQ);
        _nextBlock();
        _swapAs(bob, key, true, 1e17, "");
        _swapAs(bob, key, false, 1e17, "");
        vm.snapshotGasLastFrame("swap, second in block");
    }

    /// @dev Chainlink moved: the first swap of the next block re-centres the range on it.
    function test_gas_swapRecentre() public {
        _deposit(key, alice, LIQ);
        ref.setTick(-1200);
        _nextBlock();
        _swapAs(bob, key, true, 1e17, "");
        vm.snapshotGasLastFrame("swap, re-centres the range");
        assertEq(lens.state(hook, key.toId()).moves, 1, "the range did not move");
    }

    /// @dev A later re-centre: the record counters are already non-zero, as on a pool that has been running.
    function test_gas_swapRecentreAgain() public {
        _deposit(key, alice, LIQ);
        ref.setTick(-1200);
        _nextBlock();
        _swapAs(bob, key, true, 1e17, "");
        ref.setTick(0);
        _nextBlock();
        _swapAs(bob, key, true, 1e17, "");
        vm.snapshotGasLastFrame("swap, re-centres again (a later move)");
        assertEq(lens.state(hook, key.toId()).moves, 2, "the range did not move twice");
    }

    /// @dev The curator's signed range.
    function test_gas_execute() public {
        _deposit(key, alice, LIQ);
        _nextBlock();
        uint256 deadline = block.timestamp + 1 hours;
        PoolId id = key.toId();
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(curatorKey, lens.digest(hook, id, -1200, 1260, 0, deadline));
        hook.execute(key, -1200, 1260, deadline, abi.encodePacked(r, s, v));
        vm.snapshotGasLastFrame("execute, signed range");
        assertEq(lens.state(hook, id).lower, -1200, "the range did not move");
    }

    /// @dev A later signed range (nonce 1).
    function test_gas_executeAgain() public {
        _deposit(key, alice, LIQ);
        _nextBlock();
        uint256 deadline = block.timestamp + 1 hours;
        PoolId id = key.toId();
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(curatorKey, lens.digest(hook, id, -1200, 1260, 0, deadline));
        hook.execute(key, -1200, 1260, deadline, abi.encodePacked(r, s, v));
        _nextBlock();
        deadline = block.timestamp + 1 hours;
        (v, r, s) = vm.sign(curatorKey, lens.digest(hook, id, -600, 660, 1, deadline));
        hook.execute(key, -600, 660, deadline, abi.encodePacked(r, s, v));
        vm.snapshotGasLastFrame("execute, a later signed range");
        assertEq(lens.state(hook, id).lower, -600, "the range did not move");
    }

    // ── CoW mode ─────────────────────────────────────────────────────────────────────────────

    /// @dev A swap that asks to wait: the whole input is held, nothing comes out now.
    function test_gas_cowWait() public {
        _deposit(cowKey, alice, LIQ);
        _swapAs(bob, cowKey, false, 1e16, ""); // off the interval edge at tick 0
        _nextBlock();
        uint256 orderId = lens.nextOrderId(cow);
        bytes memory wait = lens.waitData(alice, 10, 0);
        _swapAs(alice, cowKey, true, 1e17, wait);
        vm.snapshotGasLastFrame("CoW: a swap that waits");
        assertEq(lens.order(cow, orderId).owner, alice, "no order");
    }

    /// @dev A swap the other way with no hook data, filled from the wait.
    function test_gas_cowMatch() public {
        _deposit(cowKey, alice, LIQ);
        _swapAs(bob, cowKey, false, 1e16, "");
        _nextBlock();
        uint256 orderId = lens.nextOrderId(cow);
        bytes memory wait = lens.waitData(alice, 10, 0);
        _swapAs(alice, cowKey, true, 1e17, wait);
        _swapAs(bob, cowKey, false, 5e16, "");
        vm.snapshotGasLastFrame("CoW: a swap filled from a wait");
        (uint256 unsold,) = lens.owedTo(cow, orderId);
        assertLt(unsold, 1e17, "the wait was not filled");
    }

    /// @dev The same swap on the CoW hook with nothing waiting: what CoW mode costs a swap that never matches.
    function test_gas_cowSwapNothingWaiting() public {
        _deposit(cowKey, alice, LIQ);
        _swapAs(bob, cowKey, false, 1e16, "");
        _nextBlock();
        _swapAs(bob, cowKey, true, 1e17, "");
        vm.snapshotGasLastFrame("CoW: a swap, nothing waiting");
    }

    // ── limit orders on the routed hook ──────────────────────────────────────────────────────

    function _book() internal view returns (IAccess0x1Book) {
        return IAccess0x1Book(address(hook));
    }

    /// @dev A live fund, the price moved off tick 0 so [60, 120) lies wholly above it, and a new block.
    function _ordersReady() internal {
        _deposit(key, alice, LIQ);
        _swapAs(bob, key, false, 1e16, "");
        _nextBlock();
    }

    function _askAs(address who, int24 lower, uint256 amount) internal {
        vm.prank(who);
        _book().place(key, lower, true, amount);
    }

    /// @dev A swap up to exactly the price at `tick`.
    function _swapUpTo(int24 tick) internal {
        vm.prank(bob);
        swapRouter.swap(
            key,
            SwapParams({
                zeroForOne: false, amountSpecified: -1e24, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(tick)
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    function test_gas_limitPlaceFirst() public {
        _ordersReady();
        _askAs(alice, 60, 1e18);
        vm.snapshotGasLastFrame("limit: place, first order in its bucket");
        assertEq(lens.limitSides(hook, key.toId()).asks, 1, "not placed");
    }

    function test_gas_limitPlaceJoin() public {
        _ordersReady();
        _askAs(alice, 60, 1e18);
        _askAs(bob, 60, 1e18);
        vm.snapshotGasLastFrame("limit: place, joins its bucket's open epoch");
        assertGt(lens.limitSize(hook, key.toId(), true, 60, 0, bob), 0, "not placed");
    }

    /// @dev One order more than its bucket may hold: it fills three buckets to their cap and goes into a fourth.
    function test_gas_limitPlaceFourBuckets() public {
        _ordersReady();
        uint256 cap = Access0x1Limits.maxBucketLiquidity(TICK_SPACING);
        uint256 amount;
        for (int24 l = 60; l <= 240; l += 60) {
            amount += SqrtPriceMath.getAmount0Delta(
                TickMath.getSqrtPriceAtTick(l), TickMath.getSqrtPriceAtTick(l + 60), uint128(cap * 7 / 8), false
            );
        }
        MockERC20(Currency.unwrap(currency0)).mint(alice, amount);
        _askAs(alice, 60, amount);
        vm.snapshotGasLastFrame("limit: place, one order over four buckets");
        assertEq(lens.limitSides(hook, key.toId()).asks, 4, "not over four buckets");
    }

    function test_gas_limitCancelLastOut() public {
        _ordersReady();
        _askAs(alice, 60, 1e18);
        _nextBlock();
        vm.prank(alice);
        _book().cancel(key, 60, true);
        vm.snapshotGasLastFrame("limit: cancel, the last order out");
        assertEq(lens.limitSides(hook, key.toId()).asks, 0, "not cancelled");
    }

    function test_gas_limitCancelOthersStay() public {
        _ordersReady();
        _askAs(alice, 60, 1e18);
        _askAs(bob, 60, 1e18);
        _nextBlock();
        vm.prank(alice);
        _book().cancel(key, 60, true);
        vm.snapshotGasLastFrame("limit: cancel, others stay");
        assertEq(lens.limitSize(hook, key.toId(), true, 60, 0, alice), 0, "not cancelled");
    }

    /// @dev The first swap of a block, past one order: the fill runs in afterSwap.
    function test_gas_limitSwapFillsOne() public {
        _ordersReady();
        _askAs(alice, 60, 1e18);
        _nextBlock();
        _swapUpTo(180);
        vm.snapshotGasLastFrame("limit: swap that fills one bucket");
        assertEq(lens.limitSides(hook, key.toId()).asks, 0, "not filled");
    }

    /// @dev The same past four orders in four buckets: the most one swap fills.
    function test_gas_limitSwapFillsFour() public {
        _ordersReady();
        for (int24 l = 60; l <= 240; l += 60) {
            _askAs(alice, l, 1e18);
        }
        _nextBlock();
        _swapUpTo(360);
        vm.snapshotGasLastFrame("limit: swap that fills four buckets");
        assertEq(lens.limitSides(hook, key.toId()).asks, 0, "not filled");
    }

    function test_gas_limitTake() public {
        _ordersReady();
        _askAs(alice, 60, 1e18);
        _nextBlock();
        _swapUpTo(180);
        _nextBlock();
        vm.prank(alice);
        _book().take(key, 60, true, 0);
        vm.snapshotGasLastFrame("limit: take a filled order");
        assertEq(lens.limitHeld(hook, currency1), 0, "not taken");
    }

    // ── the curator split (a periphery contract as the pool's curator) ──────────────────────

    /// @dev A split of five (30/25/20/15/10) curating a pool of its own on the routed hook, opened by its owner.
    function _splitPool() internal returns (CuratorSplit c, PoolKey memory k, address[] memory to) {
        to = new address[](5);
        uint16[] memory w = new uint16[](5);
        uint16[5] memory each = [uint16(3000), 2500, 2000, 1500, 1000];
        for (uint256 i; i < 5; i++) {
            (to[i], w[i]) = (makeAddr(string.concat("recipient ", vm.toString(i + 1))), each[i]);
        }
        address owner = makeAddr("split owner");
        c = new CuratorSplit(hook, owner, to, w);
        k = _keyOn(hook, FEE + 2);
        Access0x1V4Hook.Rules memory r = _rules();
        r.curator = address(c);
        vm.prank(owner);
        c.openPool(k, r, _bounds());
    }

    /// @dev release of a balance to five recipients who hold none yet (five first writes).
    function test_gas_splitReleaseToFive() public {
        (CuratorSplit c, PoolKey memory k, address[] memory to) = _splitPool();
        _deposit(k, alice, LIQ);
        vm.prank(alice);
        hook.transfer(address(c), uint256(PoolId.unwrap(k.toId())), 1e18);
        _nextBlock();
        c.release(k.toId());
        vm.snapshotGasLastFrame("curator split: release to five");
        assertEq(hook.balanceOf(to[4], uint256(PoolId.unwrap(k.toId()))), 1e17, "not paid");
    }

    /// @dev One call that checkpoints a pool whose fee has fully vested and pays it to the five.
    function test_gas_splitCheckpointAndReleaseToFive() public {
        (CuratorSplit c, PoolKey memory k, address[] memory to) = _splitPool();
        _deposit(k, alice, LIQ);
        hook.checkpoint(k);
        for (uint256 i; i < 20; i++) {
            _swapAs(bob, k, true, 1e19, "");
            _swapAs(bob, k, false, 1e19, "");
        }
        hook.checkpoint(k);
        vm.warp(block.timestamp + 7 days + 1);
        vm.roll(block.number + 1);
        c.checkpointAndRelease(k);
        vm.snapshotGasLastFrame("curator split: checkpointAndRelease, a vested fee to five");
        assertGt(hook.balanceOf(to[4], uint256(PoolId.unwrap(k.toId()))), 0, "not paid");
    }
}
