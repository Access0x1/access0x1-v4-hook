// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {HookTestBase} from "test/utils/HookTestBase.sol";
import {MockReference} from "test/utils/MockReference.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {IAccess0x1Book} from "src/interfaces/IAccess0x1Book.sol";
import {Access0x1Limits} from "src/Access0x1Limits.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1CoW} from "src/Access0x1CoW.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {SwapMath} from "@uniswap/v4-core/src/libraries/SwapMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {FixedPoint128} from "@uniswap/v4-core/src/libraries/FixedPoint128.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams, ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

/// @notice An order owner that, when the hook pays it ETH, tries from inside the payout to start a waiting swap and to
///         act on the fund.
contract ReentrantOwner {
    IPoolManager internal immutable manager;
    Access0x1V4Hook internal immutable hook;
    PoolKey internal key;
    bool internal armed;
    bytes public seenSwap;
    bytes public seenFund;

    constructor(IPoolManager manager_, Access0x1V4Hook hook_) {
        manager = manager_;
        hook = hook_;
    }

    function setKey(PoolKey memory k) external {
        key = k;
    }

    function withdraw(uint256 orderId) external {
        armed = true;
        IAccess0x1Book(address(hook)).order(key, orderId, false);
    }

    receive() external payable {
        if (!armed) return;
        armed = false;
        // The PoolManager is unlocked by the hook right now, so anyone could call swap directly.
        try manager.swap(
            key,
            SwapParams({zeroForOne: true, amountSpecified: -1e9, sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1}),
            abi.encode(address(this), uint256(10), int24(0))
        ) {
            seenSwap = "swapped";
        } catch (bytes memory reason) {
            seenSwap = reason;
        }
        try hook.checkpoint(key) {
            seenFund = "checkpointed";
        } catch (bytes memory reason) {
            seenFund = reason;
        }
    }
}

/// @notice Access0x1V4Hook in CoW mode (0x2888) end to end on the official PoolManager: the permissions, a swap that
///         waits, any swap the other way filled from what waits at the pool's own price for half its fee, epochs,
///         leaving, native ETH, re-entry, bounded gas, and how all of it sits beside the fund: the hook's claims are
///         always the fund's idle claims plus what the orders hold, an LP exit takes none of the orders' money, matched
///         flow pays the fund's LPs, and a re-centre and a match share one swap. The routed mode (0x28C0) ignores wait
///         data. These are Workshop 10's waiting-hook tests (uniswap-uhi11 test/W10CoWWait.t.sol), carried over to the
///         one hook.
contract Access0x1V4HookCoWTest is HookTestBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    /// @dev beforeInitialize | beforeAddLiquidity | beforeSwap | beforeSwapReturnDelta.
    uint160 internal constant FLAGS = 0x2888;
    uint160 internal constant ROUTED = 0x28C0;
    /// @dev The three callbacks both modes declare: beforeInitialize, beforeAddLiquidity, beforeSwap.
    uint160 internal constant SHARED = 0x2880;
    uint256 internal constant Q96 = 0x1000000000000000000000000;
    uint24 internal constant HALF_FEE = FEE / 2;
    /// @dev The fund's liquidity near the price, the same depth the workshop's pool had.
    uint256 internal constant LIQ = 100e18;
    uint256 internal constant FUNDS = 1e30;

    Access0x1V4Hook internal hook;
    Access0x1V4Lens internal lens;
    MockReference internal ref;
    VolatilityStrategy internal strategy;
    PoolKey internal key;
    PoolId internal id;
    PoolKey[] internal pools;

    address internal curator = makeAddr("curator");
    address internal lp = makeAddr("lp");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");

    receive() external payable {}

    function setUp() public {
        _deployV4();
        ref = new MockReference();
        address where = _flagAddress(FLAGS | (uint160(2) << 20));
        _place(_initcode(true), where);
        hook = Access0x1V4Hook(payable(where));
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(600, 2);

        _fundLp();
        vm.roll(100);
        key = PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: FEE,
            tickSpacing: TICK_SPACING,
            hooks: IHooks(address(hook))
        });
        id = key.toId();
        _openAndFill(key, 0);
        // Move the price off the interval edge at tick 0, where nothing could be matched downwards.
        _swap(key, false, 1e16);
        vm.roll(101);

        address[3] memory people = [alice, bob, carol];
        for (uint256 i = 0; i < 3; i++) {
            MockERC20(Currency.unwrap(currency0)).mint(people[i], 100e18);
            MockERC20(Currency.unwrap(currency1)).mint(people[i], 100e18);
            vm.startPrank(people[i]);
            MockERC20(Currency.unwrap(currency0)).approve(address(swapRouter), type(uint256).max);
            MockERC20(Currency.unwrap(currency1)).approve(address(swapRouter), type(uint256).max);
            vm.stopPrank();
        }
    }

    // ── helpers: the fund ────────────────────────────────────────────────────────────────────

    function _initcode(bool cow) internal view returns (bytes memory) {
        return abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref, cow));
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

    function _fundLp() internal {
        MockERC20(Currency.unwrap(currency0)).mint(lp, FUNDS);
        MockERC20(Currency.unwrap(currency1)).mint(lp, FUNDS);
        vm.deal(lp, 1000 ether);
        vm.startPrank(lp);
        MockERC20(Currency.unwrap(currency0)).approve(address(hook), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(hook), type(uint256).max);
        vm.stopPrank();
    }

    /// @notice Opens `k` on the hook at the reference price and puts the fund's liquidity in it.
    function _openAndFill(PoolKey memory k, uint256 value) internal {
        vm.prank(curator);
        hook.openPool(k, _rules(), _bounds());
        vm.prank(lp);
        hook.deposit{value: value}(k, LIQ, type(uint256).max, type(uint256).max);
        pools.push(k);
    }

    // ── helpers: swaps ───────────────────────────────────────────────────────────────────────

    function _settings() internal pure returns (PoolSwapTest.TestSettings memory) {
        return PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});
    }

    function _swapAs(address who, PoolKey memory k, bool zeroForOne, int256 amountSpecified, bytes memory hookData)
        internal
        returns (BalanceDelta d)
    {
        vm.prank(who);
        d = swapRouter.swap(
            k,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: amountSpecified,
                sqrtPriceLimitX96: zeroForOne ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT
            }),
            _settings(),
            hookData
        );
    }

    /// @notice `who` swaps `amount` in and asks it to wait `blocks` blocks, never filled past `limitTick`. Nothing on
    ///         the other side is reachable, so the whole input is held and nothing comes out now.
    function _wait(address who, bool sells0, uint256 amount, uint256 blocks, int24 limitTick)
        internal
        returns (uint256 orderId)
    {
        orderId = lens.nextOrderId(hook);
        bytes memory data = lens.waitData(who, blocks, limitTick);
        // amount is a test amount far below 2^255.
        // forge-lint: disable-next-line(unsafe-typecast)
        BalanceDelta d = _swapAs(who, key, sells0, -int256(amount), data);
        assertEq(
            int256(sells0 ? d.amount0() : d.amount1()), -int256(amount), "the waiting swap did not pay its whole input"
        );
        assertEq(int256(sells0 ? d.amount1() : d.amount0()), 0, "the waiting swap got something out now");
        assertEq(lens.order(hook, orderId).owner, who, "no order was recorded");
    }

    /// @notice An exact-input swap with no hook data, as any router or bot would send.
    function _take(address who, bool zeroForOne, uint256 amountIn) internal returns (BalanceDelta) {
        // forge-lint: disable-next-line(unsafe-typecast)
        return _swapAs(who, key, zeroForOne, -int256(amountIn), "");
    }

    function _out(BalanceDelta d, bool zeroForOne) internal pure returns (uint256) {
        // An exact-input swap's output is positive.
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint256(int256(zeroForOne ? d.amount1() : d.amount0()));
    }

    /// @notice What the same swap gets from the pool as it stands now, measured and then undone.
    function _measure(bool zeroForOne, uint256 amountIn) internal returns (uint256 out) {
        uint256 snap = vm.snapshotState();
        out = _out(_take(carol, zeroForOne, amountIn), zeroForOne);
        vm.revertToState(snap);
    }

    function _measureExactOut(bool zeroForOne, uint256 amountOut) internal returns (uint256 paid) {
        uint256 snap = vm.snapshotState();
        // forge-lint: disable-next-line(unsafe-typecast)
        BalanceDelta d = _swapAs(carol, key, zeroForOne, int256(amountOut), "");
        // forge-lint: disable-next-line(unsafe-typecast)
        paid = uint256(-int256(zeroForOne ? d.amount0() : d.amount1()));
        vm.revertToState(snap);
    }

    // ── helpers: reading ─────────────────────────────────────────────────────────────────────

    function _claims(Currency c) internal view returns (uint256) {
        return manager.balanceOf(address(hook), c.toId());
    }

    /// @notice The fund's idle claims in `c`, over every pool this test opened.
    function _idle(Currency c) internal view returns (uint256 sum) {
        for (uint256 i = 0; i < pools.length; i++) {
            Access0x1V4Hook.State memory s = lens.state(hook, pools[i].toId());
            if (Currency.unwrap(pools[i].currency0) == Currency.unwrap(c)) sum += s.idle0;
            if (Currency.unwrap(pools[i].currency1) == Currency.unwrap(c)) sum += s.idle1;
        }
    }

    /// @notice The hook's claims in `c` are the fund's idle claims plus what the orders hold, exactly.
    function _assertClaims(Currency c) internal view {
        assertEq(_claims(c), _idle(c) + lens.held(hook, c), "claims != the fund's idle + what the orders hold");
    }

    function _sqrtPrice() internal view returns (uint160 p) {
        (p,,,) = manager.getSlot0(id);
    }

    function _tick() internal view returns (int24 t) {
        (, t,,) = manager.getSlot0(id);
    }

    function _bal(Currency c, address who) internal view returns (uint256) {
        return c.balanceOf(who);
    }

    function _epoch(bool sells0, int24 tick, uint64 i) internal view returns (Access0x1CoW.Epoch memory) {
        return lens.epoch(hook, id, sells0, tick, i);
    }

    function _ticks(int24 a) internal pure returns (int24[] memory t) {
        t = new int24[](1);
        t[0] = a;
    }

    function _none() internal pure returns (int24[] memory) {
        return new int24[](0);
    }

    function _grid() internal pure returns (int24[] memory t) {
        t = new int24[](5);
        for (uint256 i = 0; i < 5; i++) {
            // forge-lint: disable-next-line(unsafe-typecast)
            t[i] = int24(int256(i) * 60 - 120);
        }
    }

    /// @notice A bucket's unsold and proceeds summed over all its epochs; its live total must be the unsold sum.
    function _bucketTotals(bool sells0, int24 tick) internal view returns (uint256 unsold, uint256 proceeds) {
        Access0x1CoW.Bucket memory b = lens.bucket(hook, id, sells0, tick);
        for (uint64 i = 0; i <= b.tail; i++) {
            Access0x1CoW.Epoch memory e = _epoch(sells0, tick, i);
            unsold += e.remaining;
            proceeds += e.output;
        }
        assertEq(unsold, b.live, "a bucket's live total is not the sum of its epochs' unsold parts");
    }

    /// @notice What the orders hold, in each currency, is exactly what their epochs owe; and the hook's claims are the
    ///         fund's idle claims plus that.
    function _assertBooks(int24[] memory ticks0, int24[] memory ticks1) internal view {
        uint256 owed0;
        uint256 owed1;
        for (uint256 j = 0; j < ticks0.length; j++) {
            (uint256 u, uint256 p) = _bucketTotals(true, ticks0[j]);
            owed0 += u;
            owed1 += p;
        }
        for (uint256 j = 0; j < ticks1.length; j++) {
            (uint256 u, uint256 p) = _bucketTotals(false, ticks1[j]);
            owed1 += u;
            owed0 += p;
        }
        assertEq(lens.held(hook, currency0), owed0, "currency0 held != what the epochs owe");
        assertEq(lens.held(hook, currency1), owed1, "currency1 held != what the epochs owe");
        _assertClaims(currency0);
        _assertClaims(currency1);
    }

    /// @notice `got` for `sold` is at least the limit price: currency1 per currency0 for a seller of currency0, the
    ///         inverse for a seller of currency1. Rounded down on the bound, so the check is exact to the unit.
    function _assertAtLeastLimit(uint256 sold, uint256 got, bool sells0, int24 limitTick, string memory why)
        internal
        pure
    {
        uint160 l = TickMath.getSqrtPriceAtTick(limitTick);
        uint256 least = sells0
            ? FullMath.mulDiv(FullMath.mulDiv(sold, l, Q96), l, Q96)
            : FullMath.mulDiv(FullMath.mulDiv(sold, Q96, l), Q96, l);
        assertGe(got, least, why);
    }

    /// @notice Every fill this swap logged paid its makers at least their limit.
    function _assertFillsHonourLimits(Vm.Log[] memory logs) internal pure returns (uint256 fills) {
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics.length == 0 || logs[i].topics[0] != Access0x1CoW.Matched.selector) continue;
            (bool sells0, int24 limitTick,, uint256 sold, uint256 got) =
                abi.decode(logs[i].data, (bool, int24, uint64, uint256, uint256));
            _assertAtLeastLimit(sold, got, sells0, limitTick, "a maker was filled below its limit");
            fills++;
        }
    }

    /// @notice The sqrt price where one more unit after a fee of `fee` pips pays exactly the limit, as the spec gives it:
    ///         limit / sqrt(1 - fee) selling currency0, limit * sqrt(1 - fee) selling currency1, strict side.
    function _afterFee(bool sells0, int24 limitTick, uint256 fee) internal pure returns (uint160) {
        uint160 l = TickMath.getSqrtPriceAtTick(limitTick);
        uint256 root = Math.sqrt((1e6 - fee) * 1e18 / 1e6);
        // Each is at most the limit times about 1.0016, far inside uint160 for the ticks used here.
        // forge-lint: disable-next-line(unsafe-typecast)
        return sells0 ? uint160(FullMath.mulDivRoundingUp(l, 1e9, root)) : uint160(FullMath.mulDiv(l, root, 1e9));
    }

    function _hookRevert(bytes memory reason) internal view returns (bytes memory) {
        return abi.encodeWithSelector(
            CustomRevert.WrappedError.selector,
            address(hook),
            IHooks.beforeSwap.selector,
            reason,
            abi.encodeWithSelector(Hooks.HookCallFailed.selector)
        );
    }

    function _withdraw(address who, uint256 orderId) internal {
        vm.prank(who);
        IAccess0x1Book(address(hook)).order(key, orderId, false);
    }

    function _close(address who, uint256 orderId) internal {
        vm.prank(who);
        IAccess0x1Book(address(hook)).order(key, orderId, true);
    }

    // ── 1. permissions <-> address: the first test of every hook ─────────────────────────────

    function test_Address_MatchesDeclaredPermissions() public view {
        assertEq(FLAGS, SHARED | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG, "CoW mode is the shared mask plus returns-delta");
        assertEq(ROUTED, SHARED | Hooks.AFTER_SWAP_FLAG, "the routed mode is the shared mask plus afterSwap");
        assertEq(uint160(address(hook)) & Hooks.ALL_HOOK_MASK, FLAGS, "address does not carry 0x2888");
        assertEq(_maskOf(hook.getHookPermissions()), FLAGS, "the CoW build declares something other than 0x2888");
        assertTrue(lens.cow(hook), "the lens does not see CoW mode");
    }

    /// @dev Sabotage of the test above, both ways: a CoW build at any mask but 0x2888, and a routed build at 0x2888,
    ///      never deploy; each refusal is the address check.
    function test_RevertWhen_AModeIsPlacedAtTheOtherModesAddress_OrAnyOtherMask() public {
        uint160[5] memory wrong = [
            ROUTED,
            FLAGS & ~Hooks.BEFORE_SWAP_FLAG,
            FLAGS | Hooks.AFTER_SWAP_FLAG,
            FLAGS | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG,
            FLAGS & ~Hooks.BEFORE_INITIALIZE_FLAG
        ];
        for (uint256 i = 0; i < wrong.length; i++) {
            (bool ok, bytes memory ret) = _tryPlace(_initcode(true), _flagAddress(wrong[i] | (uint160(0x90 + i) << 20)));
            assertFalse(ok, "a CoW build deployed at a wrong mask");
            assertEq(bytes4(ret), Hooks.HookAddressNotValid.selector, "refused, but not for the address");
        }
        (bool okRouted, bytes memory retRouted) =
            _tryPlace(_initcode(false), _flagAddress(FLAGS | (uint160(0x9f) << 20)));
        assertFalse(okRouted, "a routed build deployed at the CoW address");
        assertEq(bytes4(retRouted), Hooks.HookAddressNotValid.selector, "refused, but not for the address");
    }

    /// @notice The library dispatches the hook's order() by its selector: the two must be the same four bytes.
    function test_TheLibrarysOrderSelector_IsTheHooksOrder() public pure {
        assertEq(Access0x1CoW.ORDER, IAccess0x1Book.order.selector, "the library would refuse the book's order()");
    }

    /// @notice The library runs only on the hook's storage, by DELEGATECALL: called directly, anything reverts.
    function testFuzz_RevertWhen_TheLibraryIsCalledDirectly(bytes calldata data) public {
        (bool ok,) = address(Access0x1CoW).call(abi.encodeWithSelector(Access0x1CoW.run.selector, manager, data, 5));
        assertFalse(ok, "the library ran outside the hook");
    }

    // ── 2. a swap that waits ─────────────────────────────────────────────────────────────────

    function test_Wait_HoldsTheWholeInput_GivesNothingOut_MovesNoPrice_AndEarnsNoFee() public {
        uint160 p = _sqrtPrice();
        (uint256 g0, uint256 g1) = manager.getFeeGrowthGlobals(id);
        uint256 a0 = _bal(currency0, alice);
        uint256 a1 = _bal(currency1, alice);

        vm.expectEmit(true, true, true, true, address(hook));
        emit Access0x1CoW.Waiting(1, alice, id, true, 0, 0, 1e17, 111);
        uint256 orderId = _wait(alice, true, 1e17, 10, 0);

        assertEq(_sqrtPrice(), p, "the waiting swap moved the price");
        (uint256 h0, uint256 h1) = manager.getFeeGrowthGlobals(id);
        assertEq(h0, g0, "the waiting swap paid an LP fee in currency0");
        assertEq(h1, g1, "the waiting swap paid an LP fee in currency1");
        assertEq(a0 - _bal(currency0, alice), 1e17, "alice did not pay exactly her input");
        assertEq(_bal(currency1, alice), a1, "alice received currency1 now");

        Access0x1CoW.Order memory o = lens.order(hook, orderId);
        assertEq(o.owner, alice, "owner");
        assertEq(o.expiry, 111, "expiry is the block the wait ends");
        assertTrue(o.sellsCurrency0, "direction");
        assertEq(o.tick, 0, "limit tick");
        assertEq(o.epoch, 0, "epoch");
        assertEq(o.deposit, 1e17, "deposit");
        assertEq(PoolId.unwrap(o.poolId), PoolId.unwrap(id), "pool");

        (uint256 unsold, uint256 proceeds) = lens.owedTo(hook, orderId);
        assertEq(unsold, 1e17, "owed unsold");
        assertEq(proceeds, 0, "owed proceeds");
        assertEq(lens.held(hook, currency0), 1e17, "the hook does not hold her input");
        _assertBooks(_ticks(0), _none());
    }

    function test_Wait_LimitRoundsToTheSpacing_TowardsTheStricterSide() public {
        // Selling currency0 needs the price at or above the limit: rounding goes UP.
        _assertRounded(true, 1, 60);
        _assertRounded(true, 0, 0);
        _assertRounded(true, -1, 0);
        _assertRounded(true, -60, -60);
        _assertRounded(true, -61, -60);
        // Selling currency1 needs the price at or below the limit: rounding goes DOWN.
        _assertRounded(false, 1, 0);
        _assertRounded(false, 59, 0);
        _assertRounded(false, 60, 60);
        _assertRounded(false, -1, -60);
    }

    function _assertRounded(bool sells0, int24 limit, int24 expected) internal {
        uint256 snap = vm.snapshotState();
        uint256 orderId = _wait(alice, sells0, 1e15, 10, limit);
        assertEq(lens.order(hook, orderId).tick, expected, "limit not rounded to the stricter side");
        vm.revertToState(snap);
    }

    function test_RevertWhen_A96ByteWaitIsMalformed_OrAsksForExactOutput() public {
        _expectInvalidWait(abi.encode(address(0), uint256(10), int24(0)), true);
        _expectInvalidWait(abi.encode(address(hook), uint256(10), int24(0)), true);
        _expectInvalidWait(abi.encode(address(manager), uint256(10), int24(0)), true);
        _expectInvalidWait(abi.encode(uint256(type(uint160).max) + 1, uint256(10), int24(0)), true);
        _expectInvalidWait(abi.encode(alice, uint256(0), int24(0)), true);
        _expectInvalidWait(abi.encode(alice, uint256(type(uint32).max) + 1, int24(0)), true);
        _expectInvalidWait(abi.encode(alice, uint256(10), int256(TickMath.MAX_TICK) + 1), true);
        _expectInvalidWait(abi.encode(alice, uint256(10), int256(TickMath.MIN_TICK) - 1), false);
        // In range, but rounding to the spacing on the strict side leaves the range.
        _expectInvalidWait(abi.encode(alice, uint256(10), TickMath.MAX_TICK), true);
        _expectInvalidWait(abi.encode(alice, uint256(10), TickMath.MIN_TICK), false);

        // A valid wait on an exact-output swap: it would receive its output now, so it cannot wait.
        bytes memory valid = lens.waitData(alice, 10, 0);
        vm.expectRevert(_hookRevert(abi.encodeWithSelector(Access0x1CoW.InvalidWait.selector)));
        _swapAs(alice, key, true, 1e15, valid);
    }

    function _expectInvalidWait(bytes memory data, bool sells0) internal {
        assertEq(data.length, 96, "not a wait-length payload");
        vm.expectRevert(_hookRevert(abi.encodeWithSelector(Access0x1CoW.InvalidWait.selector)));
        _swapAs(alice, key, sells0, -1e15, data);
    }

    function test_OtherHookDataLengths_AndExactOutput_AreAnOrdinarySwap() public {
        uint256 alone = _measure(true, 1e15);
        uint256 aloneOut = _measureExactOut(false, 1e15);
        _wait(bob, false, 1e17, 10, 60); // something waiting on the other side of both swaps
        uint256 n = lens.nextOrderId(hook);

        uint256[6] memory lengths = [uint256(0), 1, 32, 95, 97, 128];
        for (uint256 i = 0; i < lengths.length; i++) {
            uint256 snap = vm.snapshotState();
            bytes memory data = new bytes(lengths[i]);
            if (lengths[i] >= 20) data[19] = 0x01; // an address-looking first word: still not a wait
            BalanceDelta d = _swapAs(alice, key, true, -1e15, data);
            if (lengths[i] == 0 || lengths[i] == 97 || lengths[i] == 95) {
                assertGe(_out(d, true), alone, "an ordinary swap got less than the pool alone");
            }
            assertEq(lens.nextOrderId(hook), n, "hook data of another length created an order");
            assertEq(-int256(d.amount0()), 1e15, "an ordinary swap did not spend its input");
            vm.revertToState(snap);
        }

        // An exact-output swap with no hook data is the pool's alone, even with something waiting to fill it.
        uint256 snap2 = vm.snapshotState();
        _wait(alice, true, 1e17, 10, 0);
        BalanceDelta e = _swapAs(carol, key, false, 1e15, "");
        assertEq(uint256(int256(e.amount0())), 1e15, "exact output not delivered");
        assertEq(uint256(-int256(e.amount1())), aloneOut, "an exact-output swap was matched");
        vm.revertToState(snap2);
    }

    // ── 3. any swap the other way fills it, with no hook data ────────────────────────────────

    function test_Taker_WithNoHookData_IsFilledOnThePoolsCurve_AtHalfTheFee_DonatedToLps() public {
        uint256 alone = _measure(false, 5e16);
        uint256 orderId = _wait(alice, true, 1e17, 10, 0);

        uint160 p = _sqrtPrice();
        uint128 liquidity = manager.getLiquidity(id);
        (, uint256 g1) = manager.getFeeGrowthGlobals(id);
        // The spec: one step along the pool's own curve from its price, at half its LP fee, to the interval's edge.
        (, uint256 pay, uint256 get, uint256 fee) =
            SwapMath.computeSwapStep(p, TickMath.getSqrtPriceAtTick(60), liquidity, -5e16, HALF_FEE);

        BalanceDelta d = _take(carol, false, 5e16);

        assertEq(-int256(d.amount1()), 5e16, "the taker did not spend its input");
        assertEq(_out(d, false), get, "the taker's output is not the pool's curve at half the fee");
        assertGt(get, alone, "the taker got no more than from the pool alone");
        assertEq(pay + fee, 5e16, "the match did not use the taker's whole input");
        assertEq(_sqrtPrice(), p, "a matched swap moved the pool's price");

        (uint256 unsold, uint256 proceeds) = lens.owedTo(hook, orderId);
        assertEq(unsold, 1e17 - get, "alice's unsold part");
        assertEq(proceeds, pay, "alice's proceeds are not what the taker paid less the fee");
        _assertAtLeastLimit(1e17 - unsold, proceeds, true, 0, "alice filled below her limit");

        (, uint256 h1) = manager.getFeeGrowthGlobals(id);
        assertEq(h1 - g1, FullMath.mulDiv(fee, FixedPoint128.Q128, liquidity), "the half fee was not donated to LPs");
        _assertBooks(_ticks(0), _none());
    }

    /// @dev Past the edge of the current tick-spacing interval the pool's liquidity may change, so the curve the match
    ///      follows would no longer be the pool's. The match must stop at the edge exactly; the rest goes to the pool.
    function test_Match_StopsAtTheEdgeOfTheCurrentTickInterval_AndTheRestGoesToThePool() public {
        uint256 orderId = _wait(alice, true, 1e18, 10, 0);
        uint160 p = _sqrtPrice();
        uint160 edge = TickMath.getSqrtPriceAtTick(60);
        (uint160 next, uint256 pay, uint256 get, uint256 fee) =
            SwapMath.computeSwapStep(p, edge, manager.getLiquidity(id), -5e17, HALF_FEE);
        assertEq(next, edge, "not the case under test: the step should reach the edge");
        assertLt(pay + fee, 5e17, "not the case under test: something should be left for the pool");

        _take(carol, false, 5e17);

        (uint256 unsold, uint256 proceeds) = lens.owedTo(hook, orderId);
        assertEq(1e18 - unsold, get, "the match did not stop at the interval's edge");
        assertEq(proceeds, pay, "alice's proceeds are not the curve's up to the edge");
        assertGt(_sqrtPrice(), p, "the rest did not go to the pool");
        _assertBooks(_ticks(0), _none());
    }

    function test_PartialMatch_FillsTheWaitWhole_SendsTheRestToThePool_AndAnEmptiedLimitRefills() public {
        uint256 alone = _measure(false, 5e16);
        uint256 orderId = _wait(alice, true, 1e16, 10, 0);
        uint160 p = _sqrtPrice();

        BalanceDelta d = _take(carol, false, 5e16);

        (uint256 unsold, uint256 proceeds) = lens.owedTo(hook, orderId);
        assertEq(unsold, 0, "alice's order was not filled whole");
        _assertAtLeastLimit(1e16, proceeds, true, 0, "alice filled below her limit");
        assertEq(lens.bucket(hook, id, true, 0).live, 0, "the emptied bucket still says it holds something");
        assertGt(_sqrtPrice(), p, "the rest did not reach the pool");
        assertGt(_out(d, false), alone, "the taker got no more than from the pool alone");

        // The same limit, emptied and filled again, is matched again (its bitmap bit was cleared and set, not lost).
        vm.roll(102);
        uint256 again = _wait(bob, true, 1e16, 10, 0);
        assertEq(lens.order(hook, again).epoch, 1, "a filled epoch took a new order");
        vm.roll(103);
        _take(carol, false, 5e15);
        (unsold,) = lens.owedTo(hook, again);
        assertLt(unsold, 1e16, "a refilled limit was never matched again");
        _assertBooks(_ticks(0), _none());
    }

    function test_TwoWaits_TheLaterIsFilledFromTheEarlier_OnlyWhereItsLimitHoldsAfterTheFee() public {
        _wait(alice, true, 1e18, 10, 0); // sells currency0 at 1 or better
        uint160 p = _sqrtPrice();
        uint128 liquidity = manager.getLiquidity(id);

        // Bob sells currency1 for currency0 at no more than 1.0001^60 a unit, AFTER the half fee he pays.
        uint160 bobStop = _afterFee(false, 60, HALF_FEE);
        (, uint256 pay, uint256 get, uint256 fee) = SwapMath.computeSwapStep(p, bobStop, liquidity, -3e17, HALF_FEE);
        uint256 bobOrder = lens.nextOrderId(hook);
        BalanceDelta d = _swapAs(bob, key, false, -3e17, lens.waitData(bob, 10, 60));

        assertEq(_out(d, false), get, "bob was not filled exactly up to his limit after the fee");
        assertEq(lens.order(hook, bobOrder).deposit, 3e17 - pay - fee, "bob's unmatched rest is not what waits");
        _assertAtLeastLimit(pay + fee, get, false, 60, "bob paid more than his limit");
        assertEq(_sqrtPrice(), p, "the match moved the pool's price");
        _assertBooks(_ticks(0), _ticks(60));
    }

    function test_Maker_IsNeverFilledBelowItsLimit_AndIsFilledOnceThePriceReachesIt() public {
        uint256 alone = _measure(false, 5e16);
        uint256 orderId = _wait(alice, true, 1e17, 50, 60); // needs at least 1.0001^60 a unit
        assertEq(_out(_take(carol, false, 5e16), false), alone, "a maker was filled below its limit");
        (uint256 unsold, uint256 proceeds) = lens.owedTo(hook, orderId);
        assertEq(unsold, 1e17, "alice's order was touched below her limit");
        assertEq(proceeds, 0, "alice was paid below her limit");

        vm.roll(102);
        _swap(key, false, 4e17); // the pool's price moves past tick 60
        assertGt(_tick(), 60, "the price did not reach the limit");
        vm.roll(103);
        vm.recordLogs();
        _take(carol, false, 1e16);
        assertGt(_assertFillsHonourLimits(vm.getRecordedLogs()), 0, "nothing was filled once the price reached it");
        (unsold, proceeds) = lens.owedTo(hook, orderId);
        assertLt(unsold, 1e17, "alice was not filled once the price reached her limit");
        _assertAtLeastLimit(1e17 - unsold, proceeds, true, 60, "alice filled below her limit");
    }

    function test_NoMatch_WhenThePriceWasPushedMoreThanTenTicksThisBlock() public {
        uint256 orderId = _wait(alice, false, 1e17, 50, 60); // sells currency1 while the price is at most 1.0001^60
        vm.roll(102);
        _swap(key, false, 1e12); // the block's first swap notes the open
        int24 open = _tick();
        _swap(key, false, 2e17); // then the price is pushed up
        assertGt(_tick() - open, 10, "the push was not more than ten ticks");

        vm.recordLogs();
        _take(carol, true, 1e16);
        assertEq(_assertFillsHonourLimits(vm.getRecordedLogs()), 0, "matched after a push of more than ten ticks");
        (uint256 unsold,) = lens.owedTo(hook, orderId);
        assertEq(unsold, 1e17, "alice's order was touched after the push");

        vm.roll(103); // next block: matching resumes
        _take(carol, true, 1e16);
        (unsold,) = lens.owedTo(hook, orderId);
        assertLt(unsold, 1e17, "matching did not resume in the next block");
    }

    // ── 4. epochs: nobody shares proceeds earned before they arrived ─────────────────────────

    function test_LateJoiner_GetsNoneOfTheProceedsEarnedBeforeIt_AndTheOldestEpochFillsFirst() public {
        uint256 first = _wait(alice, true, 1e17, 10, 0);
        _take(carol, false, 2e16);
        (, uint256 aliceProceeds) = lens.owedTo(hook, first);
        assertGt(aliceProceeds, 0, "alice was not filled");

        uint256 late = _wait(bob, true, 1e17, 10, 0);
        assertEq(lens.order(hook, late).epoch, 1, "the late order joined an epoch that had already been filled");
        (uint256 u, uint256 pr) = lens.owedTo(hook, late);
        assertEq(u, 1e17, "the late order's unsold part");
        assertEq(pr, 0, "the late order shares proceeds earned before it arrived");

        vm.roll(102);
        _take(carol, false, 2e16);
        (u, pr) = lens.owedTo(hook, late);
        assertEq(u, 1e17, "the newer epoch was filled before the older one");
        assertEq(pr, 0, "the newer epoch was paid before the older one");
        (, uint256 aliceProceeds2) = lens.owedTo(hook, first);
        assertGt(aliceProceeds2, aliceProceeds, "the older epoch was not filled first");

        uint256 b0 = _bal(currency0, bob);
        uint256 b1 = _bal(currency1, bob);
        _withdraw(bob, late);
        assertEq(_bal(currency0, bob) - b0, 1e17, "bob did not get his whole deposit back");
        assertEq(_bal(currency1, bob), b1, "bob was paid proceeds he did not earn");
        _assertBooks(_ticks(0), _none());
    }

    function test_Epoch_StaysClosed_WhileItHoldsProceeds_EvenWhenRoundingMakesItLookUnfilled() public {
        uint256 a = _wait(alice, true, 2, 10, 0);
        _wait(bob, true, 1, 10, 0);
        _take(carol, false, 3); // sells one unit of the three: proceeds 2 on the curve
        Access0x1CoW.Epoch memory e = _epoch(true, 0, 0);
        assertEq(e.input, 3, "epoch input");
        assertEq(e.remaining, 2, "epoch remaining");
        assertEq(e.output, 2, "epoch output");

        _withdraw(alice, a); // rounds down: alice takes 1 of the 2 unsold and 1 of the 2 proceeds
        e = _epoch(true, 0, 0);
        assertEq(e.input, e.remaining, "not the case under test: the epoch should look unfilled");
        assertGt(e.output, 0, "not the case under test: the epoch should still hold proceeds");

        uint256 c = _wait(carol, true, 1e18, 10, 0);
        assertEq(lens.order(hook, c).epoch, 1, "a new order joined an epoch holding proceeds it did not earn");
        (, uint256 proceeds) = lens.owedTo(hook, c);
        assertEq(proceeds, 0, "the new order shares earlier proceeds");
        _assertBooks(_ticks(0), _none());
    }

    // ── 5. leaving: the owner at any time, anyone after the wait ─────────────────────────────

    function test_RevertWhen_SomeoneElseWithdraws_AndTheOwnerGetsExactlyWhatIsOwed() public {
        uint256 orderId = _wait(alice, true, 1e17, 10, 0);
        _take(carol, false, 2e16);

        vm.expectRevert(Access0x1CoW.NotTheOwner.selector);
        _withdraw(bob, orderId);

        PoolKey memory other = key;
        other.fee = 500;
        vm.expectRevert(Access0x1CoW.NoSuchOrder.selector);
        vm.prank(alice);
        IAccess0x1Book(address(hook)).order(other, orderId, false);

        (uint256 unsold, uint256 proceeds) = lens.owedTo(hook, orderId);
        uint256 a0 = _bal(currency0, alice);
        uint256 a1 = _bal(currency1, alice);
        vm.expectEmit(true, true, true, true, address(hook));
        emit Access0x1CoW.Closed(orderId, alice, unsold, proceeds, 0, 0);
        _withdraw(alice, orderId);
        assertEq(_bal(currency0, alice) - a0, unsold, "alice's unsold part");
        assertEq(_bal(currency1, alice) - a1, proceeds, "alice's proceeds");
        assertEq(lens.held(hook, currency0), 0, "the hook kept currency0 for her");
        assertEq(lens.held(hook, currency1), 0, "the hook kept currency1 for her");
        _assertClaims(currency0);
        _assertClaims(currency1);
        (uint256 u2, uint256 p2) = lens.owedTo(hook, orderId);
        assertEq(u2 + p2, 0, "a closed order still says it is owed something");

        vm.expectRevert(Access0x1CoW.NoSuchOrder.selector);
        _withdraw(alice, orderId);
    }

    function test_RevertWhen_ClosedBeforeItsWaitIsOver() public {
        uint256 orderId = _wait(alice, true, 1e17, 5, -120);
        vm.expectRevert(abi.encodeWithSelector(Access0x1CoW.NotExpired.selector, uint64(106)));
        _close(carol, orderId);
        vm.roll(105);
        vm.expectRevert(abi.encodeWithSelector(Access0x1CoW.NotExpired.selector, uint64(106)));
        _close(carol, orderId);
        vm.roll(106);
        _close(carol, orderId);
    }

    function test_CloseExpired_SellsAtOrAboveTheLimit_AndPaysOnlyTheOwner() public {
        uint256 orderId = _wait(alice, true, 1e17, 5, -120);
        vm.roll(106);
        uint256 c0 = _bal(currency0, carol);
        uint256 c1 = _bal(currency1, carol);
        uint256 a0 = _bal(currency0, alice);
        uint256 a1 = _bal(currency1, alice);

        _close(carol, orderId);

        assertEq(_bal(currency0, carol), c0, "the closer received currency0");
        assertEq(_bal(currency1, carol), c1, "the closer received currency1");
        assertEq(_bal(currency0, alice), a0, "a sale the pool could fill whole was returned in part");
        uint256 got = _bal(currency1, alice) - a1;
        _assertAtLeastLimit(1e17, got, true, -120, "the sale paid below the limit");
        assertEq(lens.held(hook, currency0) + lens.held(hook, currency1), 0, "the hook kept something for her");
        _assertClaims(currency0);
        _assertClaims(currency1);
        assertEq(lens.order(hook, orderId).owner, address(0), "the order was not deleted");
    }

    function test_CloseExpired_SellsOnlyAsFarAsTheLimitHoldsAfterThePoolsFee_AndReturnsTheRest() public {
        uint256 orderId = _wait(alice, true, 5e17, 5, -120);
        vm.roll(106);
        uint256 a0 = _bal(currency0, alice);
        uint256 a1 = _bal(currency1, alice);
        _close(carol, orderId);

        uint256 back = _bal(currency0, alice) - a0;
        uint256 got = _bal(currency1, alice) - a1;
        assertGt(back, 0, "nothing was returned: the sale ran past where the limit holds");
        assertGt(got, 0, "nothing was sold");
        _assertAtLeastLimit(5e17 - back, got, true, -120, "the sale paid below the limit");
        // It stopped exactly where one more unit, after the pool's 0.3% fee, would pay the limit.
        assertEq(_sqrtPrice(), _afterFee(true, -120, FEE), "the sale did not stop where the limit holds after the fee");
        _assertMarginalAtLimit(true, -120, FEE);
    }

    function test_CloseExpired_CountsTheProtocolFee_InWhereTheSaleStops() public {
        manager.setProtocolFeeController(address(this));
        manager.setProtocolFee(key, 1000); // 0.1% on zeroForOne, none the other way
        uint256 orderId = _wait(alice, true, 5e17, 5, -120);
        vm.roll(106);
        _close(carol, orderId);
        // LP 0.3% + protocol 0.1%, added: never below the pool's combined fee (3997 pips).
        assertEq(_sqrtPrice(), _afterFee(true, -120, FEE + 1000), "the protocol fee was not counted");
        _assertMarginalAtLimit(true, -120, FEE + 1000);
    }

    /// @notice At the pool's price now, one more unit after `fee` pays at least the limit, and no more than the spec's
    ///         precision above it (sqrt(1 - fee) to 9 decimals is 1e-9 on the sqrt price, so 2e-9 on the price; 3e-9
    ///         with the roundings): the sale stopped where the limit holds, not short of it.
    function _assertMarginalAtLimit(bool sells0, int24 limitTick, uint256 fee) internal view {
        uint256 s = _sqrtPrice();
        uint256 l = TickMath.getSqrtPriceAtTick(limitTick);
        uint256 marginal = FullMath.mulDiv(FullMath.mulDiv(s, s, Q96), 1e6 - fee, 1e6);
        uint256 limit = FullMath.mulDiv(l, l, Q96);
        if (sells0) {
            assertGe(marginal, limit, "the next unit pays below the limit");
            assertLe(marginal, limit + limit * 3 / 1e9, "the sale stopped short of the limit");
        }
    }

    function test_CloseExpired_ReturnsTheOrderWhole_WhenThePoolPaysBelowTheLimit() public {
        uint256 orderId = _wait(alice, true, 1e17, 5, 0); // 1 a unit, but the pool pays less after its fee
        vm.roll(106);
        uint256 a0 = _bal(currency0, alice);
        uint256 a1 = _bal(currency1, alice);
        vm.expectEmit(true, true, true, true, address(hook));
        emit Access0x1CoW.Closed(orderId, alice, 1e17, 0, 0, 0);
        _close(carol, orderId);
        assertEq(_bal(currency0, alice) - a0, 1e17, "alice did not get her order back whole");
        assertEq(_bal(currency1, alice), a1, "alice was sold below her limit");
    }

    /// @notice At the very edge of the limit the pool can take only a few units, and its rounding (output down, input
    ///         and fee up) can pay a unit under the limit on so small a sale. The close then refuses with BelowLimit and
    ///         sells nothing: the order stays whole and its owner takes it back. Further from the edge it sells at the
    ///         limit or better. Tried with the price placed 2^k above where the sale stops, k from 0 to 79. Measured
    ///         2026-11-05 on this pool: refused for k 0 to 61 (the sqrt price within a relative 2.9e-11 of the stop,
    ///         where the pool can take some 2.9e9 units at most); sold from k 62 (5,891,032,524 units) to k 79
    ///         (772,143,497,311,698 units).
    function test_CloseAtTheEdge_RefusesWithBelowLimit_AndTheOwnerTakesTheOrderBackWhole() public {
        uint256 orderId = _wait(alice, true, 1e17, 5, -120);
        vm.roll(106);
        uint160 stop = _afterFee(true, -120, FEE);
        uint256 sales;
        uint256 refusals;
        for (uint256 k = 0; k < 80; k++) {
            uint256 snap = vm.snapshotState();
            uint160 placed = stop + uint160(1 << k);
            vm.prank(carol);
            swapRouter.swap(
                key, SwapParams({zeroForOne: true, amountSpecified: -1e20, sqrtPriceLimitX96: placed}), _settings(), ""
            );
            assertEq(_sqrtPrice(), placed, "the price was not placed");
            uint256 a0 = _bal(currency0, alice);
            uint256 a1 = _bal(currency1, alice);
            vm.prank(carol);
            try IAccess0x1Book(address(hook)).order(key, orderId, true) {
                uint256 back = _bal(currency0, alice) - a0;
                _assertAtLeastLimit(
                    1e17 - back, _bal(currency1, alice) - a1, true, -120, "a close paid below the limit"
                );
                if (back < 1e17) sales++;
            } catch (bytes memory why) {
                assertEq(why, abi.encodeWithSelector(Access0x1CoW.BelowLimit.selector), "a close failed another way");
                refusals++;
                (uint256 unsold, uint256 proceeds) = lens.owedTo(hook, orderId);
                assertEq(unsold, 1e17, "a refused close moved the order");
                assertEq(proceeds, 0, "a refused close left proceeds");
                _withdraw(alice, orderId);
                assertEq(_bal(currency0, alice) - a0, 1e17, "the owner did not take the order back whole");
                assertEq(_bal(currency1, alice), a1, "the owner was paid in the other currency");
            }
            vm.revertToState(snap);
        }
        assertGt(refusals, 0, "no price tried was at the edge: the search proved nothing");
        assertGt(sales, 0, "no price tried was far enough to sell: the search proved nothing");
    }

    /// @notice No gas limit a closer picks turns a sale the pool would fill into a return. The pool here is deep in
    ///         positions, so the sale crosses about 200 initialized ticks and costs far more than a return.
    function test_NoGasLimitACloserPicks_TurnsASaleIntoAReturn() public {
        for (int24 k = 2; k <= 202; k++) {
            liquidityRouter.modifyLiquidity(
                key,
                ModifyLiquidityParams({
                    tickLower: -60 * (k + 1), tickUpper: -60 * k, liquidityDelta: 1e15, salt: bytes32(0)
                }),
                ""
            );
        }
        uint256 orderId = _wait(alice, true, 7e17, 5, -12180);
        vm.roll(106);
        bytes memory call = abi.encodeCall(IAccess0x1Book.order, (key, orderId, true));

        uint256 full;
        {
            uint256 snap = vm.snapshotState();
            uint256 g = gasleft();
            vm.prank(carol);
            (bool ok,) = address(hook).call{gas: 30_000_000}(call);
            full = g - gasleft();
            assertTrue(ok, "the close failed with plenty of gas");
            vm.revertToState(snap);
        }

        uint256 sales;
        uint256 refusals;
        for (uint256 i = 0; i <= 60; i++) {
            uint256 g = full * (25 + i) / 75; // a third of the cost up to more than all of it
            uint256 snap = vm.snapshotState();
            uint256 a1 = _bal(currency1, alice);
            vm.prank(carol);
            (bool ok,) = address(hook).call{gas: g}(call);
            if (ok) {
                assertGt(_bal(currency1, alice) - a1, 0, "a gas limit turned the sale into a return");
                sales++;
            } else {
                refusals++;
            }
            vm.revertToState(snap);
        }
        assertGt(sales, 0, "no gas limit tried was enough for the sale");
        assertGt(refusals, 0, "every gas limit tried was enough: the search proved nothing");
    }

    // ── 6. native ETH, re-entry, and who may call what ───────────────────────────────────────

    function _ethPool() internal returns (PoolKey memory ethKey) {
        ethKey = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: currency1,
            fee: FEE,
            tickSpacing: TICK_SPACING,
            hooks: IHooks(address(hook))
        });
        _openAndFill(ethKey, 10 ether);
        swapRouter.swap(
            ethKey,
            SwapParams({zeroForOne: false, amountSpecified: -1e16, sqrtPriceLimitX96: MAX_PRICE_LIMIT}),
            _settings(),
            ""
        ); // off the edge
        vm.roll(block.number + 1);
    }

    function test_NativeEth_AWaitSellingEth_IsFilledByATokenTaker_AndWithdrawnInEth() public {
        PoolKey memory ethKey = _ethPool();
        Currency eth = Currency.wrap(address(0));
        vm.deal(alice, 1 ether);
        uint256 orderId = lens.nextOrderId(hook);
        bytes memory wait = lens.waitData(alice, 10, 0); // before the prank: a call in the arguments would use it up
        vm.prank(alice);
        swapRouter.swap{value: 1e17}(
            ethKey,
            SwapParams({zeroForOne: true, amountSpecified: -1e17, sqrtPriceLimitX96: MIN_PRICE_LIMIT}),
            _settings(),
            wait
        );
        assertEq(alice.balance, 1 ether - 1e17, "alice did not pay her ETH");
        assertEq(lens.held(hook, eth), 1e17, "the hook does not hold her ETH as claims");
        _assertClaims(eth);

        uint256 c = carol.balance;
        vm.prank(carol);
        swapRouter.swap(
            ethKey,
            SwapParams({zeroForOne: false, amountSpecified: -5e16, sqrtPriceLimitX96: MAX_PRICE_LIMIT}),
            _settings(),
            ""
        );
        assertGt(carol.balance - c, 0, "the token taker got no ETH");

        (uint256 unsold, uint256 proceeds) = lens.owedTo(hook, orderId);
        assertGt(proceeds, 0, "alice's ETH was not matched");
        uint256 a = alice.balance;
        uint256 a1 = _bal(currency1, alice);
        vm.prank(alice);
        IAccess0x1Book(address(hook)).order(ethKey, orderId, false);
        assertEq(alice.balance - a, unsold, "alice's unsold ETH");
        assertEq(_bal(currency1, alice) - a1, proceeds, "alice's token proceeds");
        assertEq(lens.held(hook, eth), 0, "the hook kept her ETH");
        _assertClaims(eth);
        _assertClaims(currency1);
    }

    function test_AWaitingSwapOrAFundAction_SentFromInsideAPayout_IsRefused_AndThePayoutCompletes() public {
        PoolKey memory ethKey = _ethPool();
        ReentrantOwner owner = new ReentrantOwner(manager, hook);
        owner.setKey(ethKey);
        vm.deal(alice, 1 ether);
        uint256 orderId = lens.nextOrderId(hook);
        bytes memory wait = lens.waitData(address(owner), 10, 0);
        vm.prank(alice);
        swapRouter.swap{value: 1e17}(
            ethKey,
            SwapParams({zeroForOne: true, amountSpecified: -1e17, sqrtPriceLimitX96: MIN_PRICE_LIMIT}),
            _settings(),
            wait
        );
        assertEq(alice.balance, 1 ether - 1e17, "alice did not pay for the wait");

        owner.withdraw(orderId);

        assertEq(address(owner).balance, 1e17, "the payout did not complete");
        assertEq(
            owner.seenSwap(),
            _hookRevert(abi.encodeWithSelector(Access0x1CoW.Reentered.selector)),
            "a waiting swap from inside the payout was not refused"
        );
        assertEq(
            owner.seenFund(),
            abi.encodeWithSelector(IPoolManager.AlreadyUnlocked.selector),
            "a fund action from inside the payout was not refused"
        );
        _assertClaims(Currency.wrap(address(0)));
    }

    function testFuzz_RevertWhen_CallerIsNotPoolManager(address caller) public {
        vm.assume(caller != address(manager));
        SwapParams memory params = SwapParams({zeroForOne: true, amountSpecified: -1, sqrtPriceLimitX96: 0});
        // Built before the prank: a call in the arguments would use the prank up and take the expected revert.
        bytes memory wait = lens.waitData(caller, 1, 0);
        vm.expectRevert(Access0x1V4Hook.NotPoolManager.selector);
        vm.prank(caller);
        hook.beforeSwap(caller, key, params, wait);
        // An order's settlement can only come back from the PoolManager's own unlock of the hook.
        vm.expectRevert(Access0x1V4Hook.NotPoolManager.selector);
        vm.prank(caller);
        hook.unlockCallback(abi.encode(Access0x1V4Hook.Action.Order, key, abi.encode(false, uint256(1))));
    }

    function testFuzz_RevertWhen_NoSuchOrder(uint256 orderId, bool sell) public {
        vm.assume(orderId != 0);
        vm.expectRevert(Access0x1CoW.NoSuchOrder.selector);
        IAccess0x1Book(address(hook)).order(key, orderId, sell);
    }

    // ── 7. gas does not grow with what is waiting ────────────────────────────────────────────

    function test_Gas_DoesNotGrowWithHowManyOrdersOrLimitsAreWaiting() public {
        uint256 snap = vm.snapshotState();
        for (int24 k = 0; k < 4; k++) {
            _wait(alice, true, 1e15, 10, -60 * k);
        }
        uint256 fourLimits = _gasOfTake(false, 1e17);
        vm.revertToState(snap);

        for (int24 k = 0; k < 40; k++) {
            _wait(alice, true, 1e15, 10, -60 * k);
        }
        uint256 fortyLimits = _gasOfTake(false, 1e17);
        vm.revertToState(snap);

        _wait(alice, true, 4e16, 10, 0);
        uint256 oneOrder = _gasOfTake(false, 1e16);
        vm.revertToState(snap);

        for (uint256 i = 0; i < 40; i++) {
            _wait(i % 2 == 0 ? alice : bob, true, 1e15, 10, 0);
        }
        uint256 fortyOrders = _gasOfTake(false, 1e16);

        assertLe(fortyLimits, fourLimits + 5_000, "gas grew with the number of limits waiting");
        assertLe(fortyOrders, oneOrder + 5_000, "gas grew with the number of orders at one limit");
    }

    function _gasOfTake(bool zeroForOne, uint256 amountIn) internal returns (uint256 used) {
        uint256 g = gasleft();
        _take(carol, zeroForOne, amountIn);
        used = g - gasleft();
    }

    // ── 8. beside the fund ───────────────────────────────────────────────────────────────────

    /// @notice An LP leaving takes its share of the range and of the idle claims, never the orders' money: with orders
    ///         waiting and filled, the LP leaves whole, and then each order owner takes exactly what is owed.
    function test_AnLpExit_TakesNoneOfTheOrders_AndEveryOwnerIsPaidInFull() public {
        uint256 a = _wait(alice, true, 1e17, 10, 0);
        // Bob buys currency0 only at 1.0001^-120 or better: below the pool's price, so his order waits whole (a limit
        // of 60 would be filled from alice's at once, which is the match, not this test).
        uint256 b = _wait(bob, false, 1e17, 10, -120);
        _take(carol, false, 2e16);
        _assertBooks(_ticks(0), _ticks(-120));

        uint256 shares = hook.balanceOf(lp, uint256(PoolId.unwrap(id)));
        vm.prank(lp);
        hook.withdraw(key, shares, 0, 0, lp);
        _assertBooks(_ticks(0), _ticks(-120));

        (uint256 au, uint256 ap) = lens.owedTo(hook, a);
        (uint256 bu, uint256 bp) = lens.owedTo(hook, b);
        uint256 a0 = _bal(currency0, alice);
        uint256 a1 = _bal(currency1, alice);
        uint256 b0 = _bal(currency0, bob);
        uint256 b1 = _bal(currency1, bob);
        _withdraw(alice, a);
        _withdraw(bob, b);
        assertEq(_bal(currency0, alice) - a0, au, "alice's unsold part");
        assertEq(_bal(currency1, alice) - a1, ap, "alice's proceeds");
        assertEq(_bal(currency1, bob) - b1, bu, "bob's unsold part");
        assertEq(_bal(currency0, bob) - b0, bp, "bob's proceeds");
        assertEq(lens.held(hook, currency0) + lens.held(hook, currency1), 0, "something is still held");
        _assertClaims(currency0);
        _assertClaims(currency1);
    }

    /// @notice The half fee a matched taker pays is donated to the in-range liquidity, here all the fund's: the fund
    ///         collects it as fees at its next checkpoint.
    function test_MatchedFlow_PaysTheFundsLps_TheHalfFee() public {
        _wait(alice, true, 1e17, 10, 0);
        uint128 liquidity = manager.getLiquidity(id);
        (, uint256 pay,, uint256 fee) =
            SwapMath.computeSwapStep(_sqrtPrice(), TickMath.getSqrtPriceAtTick(60), liquidity, -5e16, HALF_FEE);
        assertGt(pay, 0, "not the case under test: the taker should be matched");
        // Bank what the range earned before (setUp's own swap paid the full 0.3%), so only the match is measured.
        hook.checkpoint(key);
        uint256 before = lens.state(hook, id).fees1;

        _take(carol, false, 5e16);
        hook.checkpoint(key);

        uint256 earned = lens.state(hook, id).fees1 - before;
        // The pool's fee growth rounds down once per unit of liquidity: at most one unit is lost.
        assertLe(earned, fee, "the fund collected more than the half fee");
        assertGe(earned + 1, fee, "the fund did not collect the half fee");
        _assertBooks(_ticks(0), _none());
    }

    /// @notice At a block's first swap the hook re-centres on Chainlink first, then the swap meets what waits, in the
    ///         same beforeSwap: the move happens, every fill honours its limit, and the books still hold.
    function test_Recentre_ThenMatch_InOneSwap_KeepsEveryPromise() public {
        uint256 orderId = _wait(alice, true, 1e17, 10, 0);
        Access0x1V4Hook.State memory s = lens.state(hook, id);
        ref.setTick(120); // Chainlink moves: the rule range moves by two spacings at the next block's first swap
        vm.roll(102);

        vm.recordLogs();
        _take(carol, false, 5e16);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        bool moved;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics[0] == Access0x1V4Hook.Moved.selector) moved = true;
        }
        assertTrue(moved, "not the case under test: the range should have moved in this swap");
        Access0x1V4Hook.State memory t = lens.state(hook, id);
        assertTrue(t.lower != s.lower || t.upper != s.upper, "the range did not move");
        assertGt(_assertFillsHonourLimits(logs), 0, "nothing was matched after the move");
        (uint256 unsold,) = lens.owedTo(hook, orderId);
        assertLt(unsold, 1e17, "alice was not filled");
        _assertBooks(_ticks(0), _none());
    }

    /// @notice The routed mode (0x28C0) never runs the CoW library: a 96-byte wait is an ordinary swap, it gets the
    ///         pool's price, no order is recorded, and order() finds nothing.
    function test_RoutedMode_IgnoresAWait_AndHasNoOrders() public {
        address where = _flagAddress(ROUTED | (uint160(3) << 20));
        _place(_initcode(false), where);
        Access0x1V4Hook routed = Access0x1V4Hook(payable(where));
        assertFalse(lens.cow(routed), "the routed build says CoW");
        assertEq(_maskOf(routed.getHookPermissions()), ROUTED, "the routed build declares something other than 0x28C0");

        vm.startPrank(lp);
        MockERC20(Currency.unwrap(currency0)).approve(where, type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(where, type(uint256).max);
        vm.stopPrank();
        PoolKey memory k = PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: FEE,
            tickSpacing: TICK_SPACING,
            hooks: IHooks(address(routed))
        });
        vm.prank(curator);
        routed.openPool(k, _rules(), _bounds());
        vm.prank(lp);
        routed.deposit(k, LIQ, type(uint256).max, type(uint256).max);

        uint256 snap = vm.snapshotState();
        uint256 plain = _out(_swapAs(alice, k, true, -1e16, ""), true);
        vm.revertToState(snap);
        BalanceDelta d = _swapAs(alice, k, true, -1e16, lens.waitData(alice, 10, 0));
        assertEq(_out(d, true), plain, "a wait in the routed mode was not an ordinary swap");
        assertEq(lens.nextOrderId(routed), 1, "the routed mode recorded an order");
        assertEq(lens.held(routed, currency0), 0, "the routed mode holds something");

        vm.expectRevert(Access0x1Limits.UnknownCall.selector); // the routed library has no CoW order call
        vm.prank(alice);
        IAccess0x1Book(address(routed)).order(k, 1, false);
    }

    // ── 9. fuzz ──────────────────────────────────────────────────────────────────────────────

    /// @dev One wait and one taker the other way, of any size and limit. The taker never gets less than from the pool
    ///      alone, and more whenever it was matched; every fill pays its maker at least its limit; the hook holds what
    ///      it owes beside the fund's idle claims; and the owner leaving takes exactly what is owed, leaving nothing held.
    function testFuzz_AWaitAndATaker_KeepEveryPromise(
        uint256 makerAmount,
        uint256 takerAmount,
        int24 limitTick,
        bool makerSells0
    ) public {
        makerAmount = bound(makerAmount, 1e9, 1e18);
        takerAmount = bound(takerAmount, 1e9, 3e17);
        limitTick = int24(bound(limitTick, -600, 600));
        bool takerZeroForOne = !makerSells0;

        uint256 alone = _measure(takerZeroForOne, takerAmount);
        uint256 orderId = _wait(alice, makerSells0, makerAmount, 10, limitTick);
        int24 bucketTick = lens.order(hook, orderId).tick;

        vm.recordLogs();
        uint256 out = _out(_take(carol, takerZeroForOne, takerAmount), takerZeroForOne);
        uint256 fills = _assertFillsHonourLimits(vm.getRecordedLogs());

        (uint256 unsold, uint256 proceeds) = lens.owedTo(hook, orderId);
        if (fills == 0) {
            assertEq(out, alone, "an unmatched taker did not get exactly the pool's price");
            assertEq(unsold, makerAmount, "an unmatched order changed");
        } else {
            assertGt(out, alone, "a matched taker got no more than from the pool alone");
            _assertAtLeastLimit(makerAmount - unsold, proceeds, makerSells0, bucketTick, "maker below its limit");
        }
        _assertBooks(makerSells0 ? _ticks(bucketTick) : _none(), makerSells0 ? _none() : _ticks(bucketTick));

        _withdraw(alice, orderId);
        assertEq(lens.held(hook, currency0) + lens.held(hook, currency1), 0, "something is held after the owner left");
        _assertClaims(currency0);
        _assertClaims(currency1);
    }

    /// @dev Any sequence of waits, takers, withdrawals, closes and LP deposits and exits, across blocks. After every step
    ///      every fill honoured its maker's limit and the hook's claims are exactly the fund's idle claims plus what the
    ///      epochs owe; after everyone leaves, nothing is held.
    function testFuzz_AnySequence_SettlesEverything_AndTheBooksMatchTheClaims(uint256 seed) public {
        uint256[] memory open = new uint256[](10);
        uint256 n;
        for (uint256 step = 0; step < 10; step++) {
            uint256 r = uint256(keccak256(abi.encode(seed, step)));
            uint256 action = r % 5;
            vm.recordLogs();
            if (action < 2) {
                address who = (r >> 80) & 1 == 1 ? alice : bob;
                uint256 before = lens.nextOrderId(hook);
                _swapAs(
                    who,
                    key,
                    (r >> 8) & 1 == 1,
                    // forge-lint: disable-next-line(unsafe-typecast)
                    -int256(1e12 + (r >> 32) % 5e16),
                    // forge-lint: disable-next-line(unsafe-typecast)
                    lens.waitData(who, 1 + (r >> 96) % 5, int24(int256((r >> 16) % 5) * 60 - 120))
                );
                if (lens.nextOrderId(hook) != before) open[n++] = before;
            } else if (action == 2) {
                _take(carol, (r >> 8) & 1 == 1, 1e12 + (r >> 32) % 5e16);
            } else if (action == 3) {
                _lpMoves(r);
            } else if (n != 0) {
                uint256 i = (r >> 8) % n;
                _leave(open[i], (r >> 16) & 1 == 1);
                open[i] = open[--n];
            }
            _assertFillsHonourLimits(vm.getRecordedLogs());
            _assertBooks(_grid(), _grid());
            vm.roll(block.number + 1 + (r >> 200) % 3);
        }
        for (uint256 i = 0; i < n; i++) {
            _leave(open[i], false);
        }
        assertEq(lens.held(hook, currency0), 0, "currency0 held after everyone left");
        assertEq(lens.held(hook, currency1), 0, "currency1 held after everyone left");
        _assertClaims(currency0);
        _assertClaims(currency1);
    }

    /// @dev The fund's LP adds or takes out a part of its shares, never all (the first deposit's lock stays).
    function _lpMoves(uint256 r) internal {
        uint256 shares = hook.balanceOf(lp, uint256(PoolId.unwrap(id)));
        vm.prank(lp);
        if ((r >> 40) & 1 == 1 || shares < 1e18) {
            hook.deposit(key, 1e18 + (r >> 48) % 1e19, type(uint256).max, type(uint256).max);
        } else {
            hook.withdraw(key, shares / 4, 0, 0, lp);
        }
    }

    function _leave(uint256 orderId, bool close) internal {
        Access0x1CoW.Order memory o = lens.order(hook, orderId);
        if (close && block.number >= o.expiry) _close(carol, orderId);
        else _withdraw(o.owner, orderId);
    }
}
