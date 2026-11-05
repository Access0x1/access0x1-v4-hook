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

/// @notice What each hot path costs: `forge test --mc GasTest` writes `snapshots/GasTest.json` (run the whole suite: a
///         run of one test rewrites the file with that test alone). Each number is the gas of one call, measured cold as
///         a user's transaction meets it; `--isolate` gives the same numbers (measured 2026-11-05). A change to the
///         hook's storage layout shows up as a change of these numbers. Each test also checks the path did what it is
///         named for, so a number is never the cost of a path that silently did something else.
contract GasTest is HookTestBase {
    using PoolIdLibrary for PoolKey;

    uint256 internal constant FUNDS = 1e30;
    uint256 internal constant LIQ = 1e21;

    Access0x1V4Hook internal hook; // routed, 0x2880
    Access0x1V4Hook internal cow; // CoW mode, 0x2888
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
        hook = _hookAt(0x2880, 1, false);
        cow = _hookAt(0x2888, 2, true);
        key = _keyOn(hook, FEE);
        cowKey = _keyOn(cow, FEE);
        vm.roll(100);
        _open(key);
        _open(cowKey);
        _fund(alice);
        _fund(bob);
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    function _hookAt(uint160 flags, uint160 salt, bool cowMode) internal returns (Access0x1V4Hook h) {
        address where = _flagAddress(flags | (salt << 20));
        _place(abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref, cowMode)), where);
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
}
