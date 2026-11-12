// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {HookTestBase} from "test/utils/HookTestBase.sol";
import {MockReference} from "test/utils/MockReference.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Pool} from "@uniswap/v4-core/src/libraries/Pool.sol";
import {Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {Vm} from "forge-std/Vm.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {Access0x1Limits} from "src/Access0x1Limits.sol";
import {Access0x1CoW} from "src/Access0x1CoW.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {IAccess0x1Book} from "src/interfaces/IAccess0x1Book.sol";

/// @notice The routed mode's one-tick limit orders (Access0x1Limits, address flags 0x28C8), from the outside: what an
///         order pays, when it fills and at what price, who may take what, and that nothing a swapper sends (its
///         direction, its size, its gas) leaves an order the price has passed unfilled while the swap goes through.
///         Each test names what must never happen; none reads the library's internals except through the lens.
contract Access0x1V4HookLimitsTest is HookTestBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    /// @dev The one address: beforeInitialize | beforeAddLiquidity | beforeSwap | afterSwap | beforeSwapReturnDelta.
    uint160 internal constant ROUTED = 0x28C8;
    int24 internal constant S = TICK_SPACING;
    uint256 internal constant Q96 = 0x1000000000000000000000000;
    uint256 internal constant LIQ = 100e18;
    uint256 internal constant FUNDS = 1e30;
    // forge-lint: disable-next-line(unsafe-typecast)
    bytes32 internal constant ASK_SALT = bytes32("A0X1 ask");
    // forge-lint: disable-next-line(unsafe-typecast)
    bytes32 internal constant BID_SALT = bytes32("A0X1 bid");

    Access0x1V4Hook internal hook;
    IAccess0x1Book internal book;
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
        address where = _flagAddress(ROUTED | (uint160(4) << 20));
        _place(_initcode(), where);
        hook = Access0x1V4Hook(payable(where));
        book = IAccess0x1Book(where);
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(600, 2);
        key = PoolKey({
            currency0: currency0, currency1: currency1, fee: FEE, tickSpacing: S, hooks: IHooks(address(hook))
        });
        id = key.toId();
        _fund(lp);
        _fund(alice);
        _fund(bob);
        _fund(carol);
        vm.roll(100);
        _openAndFill(key, 0);
        // Off tick 0, so the nearest buckets each side are [60, 120) and [-120, -60).
        _swap(key, false, 1e16);
        vm.roll(101);
        assertGt(_tick(), 0, "setup: the price did not move off tick 0");
        assertLt(_tick(), S, "setup: the price left the bucket [0, 60)");
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    function _initcode() internal view returns (bytes memory) {
        return abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref));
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

    function _fund(address who) internal {
        MockERC20(Currency.unwrap(currency0)).mint(who, FUNDS);
        MockERC20(Currency.unwrap(currency1)).mint(who, FUNDS);
        vm.deal(who, 1000 ether);
        vm.startPrank(who);
        MockERC20(Currency.unwrap(currency0)).approve(address(hook), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(hook), type(uint256).max);
        MockERC20(Currency.unwrap(currency0)).approve(address(swapRouter), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(swapRouter), type(uint256).max);
        vm.stopPrank();
    }

    function _openAndFill(PoolKey memory k, uint256 value) internal {
        vm.prank(curator);
        hook.openPool(k, _rules(), _bounds());
        vm.prank(lp);
        hook.deposit{value: value}(k, LIQ, type(uint256).max, type(uint256).max);
        pools.push(k);
    }

    function _tick() internal view returns (int24 t) {
        (, t,,) = manager.getSlot0(id);
    }

    function _sqrt(int24 t) internal pure returns (uint160) {
        return TickMath.getSqrtPriceAtTick(t);
    }

    /// @dev The order's liquidity in the pool, as the PoolManager holds it.
    function _inPool(PoolKey memory k, bool asks, int24 lower) internal view returns (uint128) {
        bytes32 pos = Position.calculatePositionKey(address(hook), lower, lower + S, asks ? ASK_SALT : BID_SALT);
        return manager.getPositionLiquidity(k.toId(), pos);
    }

    function _bal(Currency c, address who) internal view returns (uint256) {
        return c.balanceOf(who);
    }

    /// @dev Places and returns what the owner paid, read from its balance.
    function _place(address who, int24 lower, bool asks, uint256 amount) internal returns (uint256 paid) {
        Currency sold = asks ? currency0 : currency1;
        uint256 before = _bal(sold, who);
        vm.prank(who);
        book.place(key, lower, asks, amount);
        paid = before - _bal(sold, who);
    }

    /// @dev The test contract swaps up (currency1 in) or down (currency0 in) until the price is exactly `sqrtLimit`.
    function _swapTo(bool zeroForOne, uint160 sqrtLimit) internal returns (BalanceDelta) {
        return _swap(key, zeroForOne, 1e27, sqrtLimit);
    }

    /// @dev The hook's claims in each currency are always its pools' idle amounts plus what the limit book holds, the
    ///      CoW book holds nothing, and the hook holds no loose token or ETH: checked after every step that moves money.
    function _booksBalance() internal view {
        Currency[3] memory cs = [currency0, currency1, Currency.wrap(address(0))];
        for (uint256 c; c < 3; c++) {
            uint256 idle;
            for (uint256 i; i < pools.length; i++) {
                Access0x1V4Hook.State memory st = lens.state(hook, pools[i].toId());
                if (pools[i].currency0 == cs[c]) idle += st.idle0;
                if (pools[i].currency1 == cs[c]) idle += st.idle1;
            }
            assertEq(
                manager.balanceOf(address(hook), cs[c].toId()),
                idle + lens.limitHeld(hook, cs[c]),
                "claims != idle + held"
            );
            assertEq(lens.held(hook, cs[c]), 0, "the CoW book holds something");
        }
        assertEq(_bal(currency0, address(hook)), 0, "loose token0");
        assertEq(_bal(currency1, address(hook)), 0, "loose token1");
        assertEq(address(hook).balance, 0, "loose ETH");
    }

    /// @dev What a PoolManager-wrapped revert from one of the hook's callbacks looks like.
    function _wrapped(bytes4 callback, bytes memory reason) internal view returns (bytes memory) {
        return abi.encodeWithSelector(
            CustomRevert.WrappedError.selector,
            address(hook),
            callback,
            reason,
            abi.encodeWithSelector(Hooks.HookCallFailed.selector)
        );
    }

    // ── 1. permissions <-> address: the first test of every hook ─────────────────────────────

    function test_Address_MatchesDeclaredPermissions() public view {
        assertEq(
            ROUTED,
            Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG
                | Hooks.AFTER_SWAP_FLAG | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG,
            "the mask is not beforeInitialize, beforeAddLiquidity, beforeSwap, afterSwap, beforeSwapReturnDelta"
        );
        assertEq(uint160(address(hook)) & Hooks.ALL_HOOK_MASK, ROUTED, "the address does not carry 0x28C8");
        Hooks.Permissions memory p = hook.getHookPermissions();
        assertEq(_maskOf(p), ROUTED, "the hook declares something other than 0x28C8");
        assertTrue(p.afterSwap, "no afterSwap: no order would ever fill");
        assertFalse(p.afterSwapReturnDelta, "the hook declares a delta from afterSwap, which it never returns");
        assertFalse(lens.cow(hook, id), "the lens sees CoW mode on a routed pool");
    }

    /// @notice A routed pool never returns a delta from beforeSwap, whatever the swap asks, even with the hook data that
    ///         asks a CoW pool to wait. (The bit is declared on the one address; a routed pool never uses it.)
    function testFuzz_RoutedPool_NeverReturnsADelta(int256 amount, bool zeroForOne, uint256 blocks, int24 tickLimit)
        public
    {
        amount = bound(amount, -1e20, 1e20);
        SwapParams memory params = SwapParams({
            zeroForOne: zeroForOne,
            amountSpecified: amount,
            sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
        });
        bytes[3] memory datas = [bytes(""), lens.waitData(alice, blocks, tickLimit), hex"01020304"];
        for (uint256 i; i < datas.length; i++) {
            vm.prank(address(manager));
            (bytes4 sel, BeforeSwapDelta delta, uint24 feeOverride) = hook.beforeSwap(alice, key, params, datas[i]);
            assertEq(sel, IHooks.beforeSwap.selector, "wrong selector");
            assertEq(BeforeSwapDelta.unwrap(delta), 0, "a routed pool returned a delta");
            assertEq(feeOverride, 0, "a routed pool overrode the fee");
        }
    }

    /// @dev Sabotage of the test above: the hook at any other mask never deploys, the earlier two-address masks (0x28C0,
    ///      0x2888) and the address before limit orders (0x2880) among them; each refusal is the address check.
    function test_RevertWhen_TheHookSitsAtAnyOtherMask() public {
        uint160[5] memory wrong = [
            uint160(0x2880), // the address before limit orders
            uint160(0x28C0), // the earlier routed address
            uint160(0x2888), // the earlier CoW address
            ROUTED | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG,
            ROUTED & ~Hooks.BEFORE_SWAP_FLAG
        ];
        for (uint256 i; i < wrong.length; i++) {
            (bool ok, bytes memory ret) =
                _tryPlace(_initcode(), _flagAddress(wrong[i] | (uint160(0xa0 + i) << 20)));
            assertFalse(ok, "the hook deployed at a wrong mask");
            assertEq(bytes4(ret), Hooks.HookAddressNotValid.selector, "refused, but not for the address");
        }
    }

    /// @notice Why the address check matters, shown: the routed runtime copied to an address without the afterSwap bit
    ///         (0x2880, the constructor's check skipped) opens a pool and takes an order, and the PoolManager never
    ///         calls afterSwap: the price passes the whole bucket and nothing fills, with no revert anywhere.
    function test_Sabotage_WithoutTheAfterSwapBit_AnOrderThePriceHasPassedNeverFills() public {
        address where = _flagAddress(0x2880 | (uint160(0xbb) << 20));
        vm.etch(where, address(hook).code);
        Access0x1V4Hook wrong = Access0x1V4Hook(payable(where));
        PoolKey memory k = key;
        k.hooks = IHooks(where);
        vm.prank(curator);
        wrong.openPool(k, _rules(), _bounds());
        vm.startPrank(lp);
        MockERC20(Currency.unwrap(currency0)).approve(where, type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(where, type(uint256).max);
        wrong.deposit(k, LIQ, type(uint256).max, type(uint256).max);
        vm.stopPrank();
        vm.startPrank(alice);
        MockERC20(Currency.unwrap(currency0)).approve(where, type(uint256).max);
        IAccess0x1Book(where).place(k, 60, true, 1e18);
        vm.stopPrank();
        _swap(k, false, 1e27, _sqrt(600));
        (, int24 t,,) = manager.getSlot0(k.toId());
        assertGe(t, 120, "the price did not pass the bucket");
        bytes32 pos = Position.calculatePositionKey(where, 60, 120, ASK_SALT);
        assertGt(manager.getPositionLiquidity(k.toId(), pos), 0, "the order was taken out: afterSwap ran after all");
        (uint64 e,) = lens.limitOpenEpoch(wrong, k.toId(), true, 60);
        assertEq(e, 0, "the bucket moved to a new epoch: something filled it");
        assertEq(lens.limitSides(wrong, k.toId()).asks, 1, "the bucket left the side: something filled it");
    }

    // ── 2. the one door ──────────────────────────────────────────────────────────────────────

    /// @notice Anything the hook has no function for, that is not an order call of the routed mode, reverts: the CoW
    ///         mode's order call, a made-up selector, and plain calldata.
    function test_RevertWhen_AnUnknownCallReachesTheFallback() public {
        vm.expectRevert(Access0x1Limits.UnknownCall.selector);
        book.order(key, 1, false);
        (bool ok, bytes memory ret) = address(hook).call(abi.encodeWithSelector(bytes4(0xdeadbeef), uint256(1)));
        assertFalse(ok, "a made-up selector answered");
        assertEq(bytes4(ret), Access0x1Limits.UnknownCall.selector, "refused, but not as an unknown call");
        (ok,) = address(hook).call(hex"01");
        assertFalse(ok, "three missing bytes of a selector answered");
    }

    /// @notice afterSwap answers only the PoolManager, the fill only the hook itself, and unlockCallback only the
    ///         PoolManager.
    function test_RevertWhen_AfterSwapTheFillOrTheCallbackCome_FromAnyoneElse() public {
        SwapParams memory sp = SwapParams({zeroForOne: false, amountSpecified: -1, sqrtPriceLimitX96: MAX_PRICE_LIMIT});
        vm.expectRevert(Access0x1Limits.NotPoolManager.selector);
        IHooks(address(hook)).afterSwap(address(this), key, sp, BalanceDelta.wrap(0), "");
        (bool ok, bytes memory ret) =
            address(hook).call(abi.encodeWithSelector(Access0x1Limits.FILL, key, true, int24(1000)));
        assertFalse(ok, "the fill answered someone other than the hook");
        assertEq(bytes4(ret), Access0x1Limits.NotSelf.selector, "refused, but not as not the hook itself");
        vm.expectRevert(Access0x1V4Hook.NotPoolManager.selector);
        IUnlockCallback(address(hook)).unlockCallback(abi.encode(uint8(4), key, ""));
    }

    /// @notice Native ETH is taken only by place, and only for an order that sells native ETH: cancel and take with
    ///         ETH revert, place on an ERC-20 pool with ETH reverts, and the CoW mode refuses ETH with its order call.
    function test_RevertWhen_EtherIsSentWithAnythingButAPlaceThatSellsIt() public {
        _place(alice, 60, true, 1e18);
        vm.startPrank(alice);
        (bool ok, bytes memory ret) =
            address(hook).call{value: 1}(abi.encodeCall(IAccess0x1Book.cancel, (key, int24(60), true)));
        assertFalse(ok, "a cancel took ETH");
        assertEq(bytes4(ret), Access0x1Limits.NoEther.selector, "a cancel with ETH refused, but not for the ETH");
        (ok, ret) = address(hook).call{value: 1}(abi.encodeCall(IAccess0x1Book.take, (key, int24(60), true, 0)));
        assertFalse(ok, "a take took ETH");
        assertEq(bytes4(ret), Access0x1Limits.NoEther.selector, "a take with ETH refused, but not for the ETH");
        vm.expectRevert(Access0x1Limits.NoEther.selector);
        book.place{value: 1}(key, 120, true, 1e18);
        vm.stopPrank();

        // A CoW pool on the same hook: its order call reaches the CoW library, which refuses ETH.
        PoolKey memory k = key;
        k.fee = FEE + 100;
        vm.prank(curator);
        hook.openPoolCow(k, _rules(), _bounds());
        (ok, ret) = address(hook).call{value: 1}(abi.encodeCall(IAccess0x1Book.order, (k, 1, false)));
        assertFalse(ok, "the CoW order call took ETH");
        assertEq(bytes4(ret), Access0x1CoW.NoEther.selector, "the CoW order call refused ETH, but not for the ETH");
    }

    // ── 2b. one hook, a mode per pool ───────────────────────────────────────────────────────

    /// @dev Opens a CoW pool (the mode is chosen here, once) on the one hook and funds it from the lp.
    function _openCowPool() internal returns (PoolKey memory k) {
        k = key;
        k.fee = FEE + 100;
        vm.prank(curator);
        hook.openPoolCow(k, _rules(), _bounds());
        vm.prank(lp);
        hook.deposit(k, LIQ, type(uint256).max, type(uint256).max);
    }

    /// @notice A routed pool and a CoW pool live on the one hook at once, each by its own rules: an ask on the routed
    ///         pool fills when a swap carries the price past it and is taken whole, while a wait on the CoW pool is
    ///         recorded and held; neither pool's book shows in the other's.
    function test_OneHook_ARoutedPoolFillsLimitOrders_WhileACoWPoolHoldsWaits() public {
        PoolKey memory k = _openCowPool();
        assertTrue(lens.cow(hook, k.toId()), "the CoW pool is not marked CoW");
        assertFalse(lens.cow(hook, id), "the routed pool is marked CoW");

        _place(alice, 60, true, 1e18);
        uint256 orderId = lens.nextOrderId(hook);
        vm.prank(bob);
        swapRouter.swap(
            k,
            SwapParams({zeroForOne: true, amountSpecified: -1e17, sqrtPriceLimitX96: MIN_PRICE_LIMIT}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            lens.waitData(bob, 10, int24(-600))
        );
        assertEq(lens.order(hook, orderId).owner, bob, "the CoW pool did not record the wait");

        _swapTo(false, _sqrt(120));
        assertEq(_inPool(key, true, 60), 0, "the routed pool's ask did not fill");
        uint256 c1 = _bal(currency1, alice);
        vm.prank(alice);
        book.take(key, 60, true, 0);
        assertGt(_bal(currency1, alice), c1, "the ask's owner took nothing");
        assertEq(lens.order(hook, orderId).owner, bob, "the routed pool's fill touched the CoW pool's order");
    }

    /// @notice The routed calls refuse a CoW pool, each of the three, and the same for ETH.
    function test_RevertWhen_ARoutedOrderCallIsMadeOnACoWPool() public {
        PoolKey memory k = _openCowPool();
        vm.startPrank(alice);
        vm.expectRevert(Access0x1CoW.UnknownCall.selector);
        book.place(k, 60, true, 1e18);
        vm.expectRevert(Access0x1CoW.UnknownCall.selector);
        book.cancel(k, 60, true);
        vm.expectRevert(Access0x1CoW.UnknownCall.selector);
        book.take(k, 60, true, 0);
        vm.stopPrank();
    }

    /// @notice A pool's mode is fixed when it opens: the other open call reverts on a pool that exists, and the mode
    ///         reads the same afterwards.
    function test_RevertWhen_APoolIsOpenedAgainInTheOtherMode() public {
        PoolKey memory k = _openCowPool();
        vm.prank(curator);
        vm.expectRevert();
        hook.openPool(k, _rules(), _bounds());
        vm.prank(curator);
        vm.expectRevert();
        hook.openPoolCow(key, _rules(), _bounds());
        assertTrue(lens.cow(hook, k.toId()), "the CoW pool changed mode");
        assertFalse(lens.cow(hook, id), "the routed pool changed mode");
    }

    /// @notice afterSwap on a CoW pool does nothing but answer with its selector, and only to the PoolManager.
    function test_AfterSwapOnACoWPool_AnswersOnlyThePoolManager_AndChangesNothing() public {
        PoolKey memory k = _openCowPool();
        bytes memory call_ = abi.encodeCall(
            IHooks.afterSwap,
            (alice, k, SwapParams(false, -1, MAX_PRICE_LIMIT), BalanceDelta.wrap(0), bytes(""))
        );
        (bool ok, bytes memory ret) = address(hook).call(call_);
        assertFalse(ok, "afterSwap answered someone other than the PoolManager");
        assertEq(bytes4(ret), Access0x1V4Hook.NotPoolManager.selector, "refused, but not as not the PoolManager");
        bytes32 before = keccak256(abi.encode(lens.limitSides(hook, k.toId())));
        vm.prank(address(manager));
        (ok, ret) = address(hook).call(call_);
        assertTrue(ok, "afterSwap on a CoW pool reverted for the PoolManager");
        assertEq(bytes4(ret), IHooks.afterSwap.selector, "the word does not start with afterSwap's selector");
        assertEq(keccak256(abi.encode(lens.limitSides(hook, k.toId()))), before, "afterSwap changed a book");
    }

    // ── 3. place ─────────────────────────────────────────────────────────────────────────────

    /// @notice An ask is liquidity in its one bucket above the price, all currency0; its owner pays at most its amount
    ///         and nothing in currency1; the book and the side count it; the hook holds no loose token.
    function test_PlaceAnAsk_PaysAtMostItsAmount_AndIsLiquidityInItsBucket() public {
        uint256 amount = 1e18;
        uint128 l = LiquidityAmounts.getLiquidityForAmount0(_sqrt(60), _sqrt(120), amount);
        uint256 owed = SqrtPriceMath.getAmount0Delta(_sqrt(60), _sqrt(120), l, true);
        uint256 c1 = _bal(currency1, alice);
        vm.expectEmit(address(hook));
        emit Access0x1Limits.LimitPlaced(id, alice, true, 60, 0, l, owed);
        uint256 paid = _place(alice, 60, true, amount);
        assertEq(paid, owed, "paid other than its bucket's amount for its liquidity");
        assertLe(paid, amount, "paid more than its amount");
        assertGe(paid, amount - 2, "paid well under its amount: the liquidity was rounded too far down");
        assertEq(_bal(currency1, alice), c1, "an ask paid currency1");
        assertEq(_inPool(key, true, 60), l, "the order is not its liquidity in the pool");
        assertEq(lens.limitSize(hook, id, true, 60, 0, alice), l, "the book does not hold the order");
        assertEq(lens.limitEpoch(hook, id, true, 60, 0).liquidity, l, "the epoch does not hold the order");
        assertTrue(lens.limitLive(hook, id, true, 60, S), "the bucket is not marked");
        Access0x1Limits.Side memory side = lens.limitSides(hook, id);
        assertEq(side.asks, 1, "the side does not count the bucket");
        assertEq(side.askFloor, 60, "the floor is not the bucket");
        assertEq(side.bids, 0, "an ask counted as a bid");
        _booksBalance();
    }

    function test_PlaceABid_PaysAtMostItsAmount_AndIsLiquidityInItsBucket() public {
        uint256 amount = 1e18;
        uint128 l = LiquidityAmounts.getLiquidityForAmount1(_sqrt(-120), _sqrt(-60), amount);
        uint256 owed = SqrtPriceMath.getAmount1Delta(_sqrt(-120), _sqrt(-60), l, true);
        uint256 c0 = _bal(currency0, bob);
        uint256 paid = _place(bob, -120, false, amount);
        assertEq(paid, owed, "paid other than its bucket's amount for its liquidity");
        assertLe(paid, amount, "paid more than its amount");
        assertEq(_bal(currency0, bob), c0, "a bid paid currency0");
        assertEq(_inPool(key, false, -120), l, "the order is not its liquidity in the pool");
        Access0x1Limits.Side memory side = lens.limitSides(hook, id);
        assertEq(side.bids, 1, "the side does not count the bucket");
        assertEq(side.bidTop, -120, "the top is not the bucket");
        assertTrue(lens.limitLive(hook, id, false, -120, S), "the bucket is not marked");
        _booksBalance();
    }

    /// @notice Orders in one bucket share its epoch, each holding its own part; a bucket counts once however many
    ///         orders it holds; the floor is the lowest bucket holding asks.
    function test_OrdersInABucket_ShareItsEpoch_AndTheSideCountsBucketsNotOrders() public {
        _place(alice, 120, true, 1e18);
        _place(bob, 120, true, 2e18);
        _place(carol, 60, true, 1e18);
        uint128 a = lens.limitSize(hook, id, true, 120, 0, alice);
        uint128 b = lens.limitSize(hook, id, true, 120, 0, bob);
        assertApproxEqAbs(uint256(b), 2 * uint256(a), 1, "bob's part is not twice alice's");
        assertEq(lens.limitEpoch(hook, id, true, 120, 0).liquidity, a + b, "the epoch is not the sum of its orders");
        assertEq(_inPool(key, true, 120), a + b, "the pool does not hold both orders");
        Access0x1Limits.Side memory side = lens.limitSides(hook, id);
        assertEq(side.asks, 2, "two buckets, not two");
        assertEq(side.askFloor, 60, "the floor is not the lowest bucket");
    }

    /// @notice An order must lie wholly on its side of the price: an ask in the bucket holding the price or below it,
    ///         and a bid in that bucket or above it, revert.
    function test_RevertWhen_AnOrderIsOnTheWrongSideOfThePrice() public {
        vm.startPrank(alice);
        vm.expectRevert(Access0x1Limits.WrongSide.selector);
        book.place(key, 0, true, 1e18); // the price is in [0, 60)
        vm.expectRevert(Access0x1Limits.WrongSide.selector);
        book.place(key, -60, true, 1e18);
        vm.expectRevert(Access0x1Limits.WrongSide.selector);
        book.place(key, 0, false, 1e18);
        vm.expectRevert(Access0x1Limits.WrongSide.selector);
        book.place(key, 60, false, 1e18);
        vm.stopPrank();
    }

    /// @notice An order's bucket is on the tick grid, and its whole width inside the ticks the pool can use.
    function test_RevertWhen_AnOrderIsOffTheGrid_OrOutsideTheUsableTicks() public {
        int24 maxLower = TickMath.maxUsableTick(S) - S;
        int24 minLower = TickMath.minUsableTick(S);
        vm.startPrank(alice);
        vm.expectRevert(Access0x1Limits.BadTick.selector);
        book.place(key, 61, true, 1e18);
        vm.expectRevert(Access0x1Limits.BadTick.selector);
        book.place(key, maxLower + S, true, 1e18);
        vm.expectRevert(Access0x1Limits.BadTick.selector);
        book.place(key, minLower - S, false, 1e18);
        vm.expectRevert(Access0x1Limits.BadTick.selector);
        book.place(key, -61, false, 1e18);
        // The edges themselves are allowed (small amounts: one tick spacing at the edge holds a vast liquidity).
        book.place(key, maxLower, true, 1e3);
        book.place(key, minLower, false, 1e3);
        vm.stopPrank();
    }

    /// @notice An amount too small to buy one unit of liquidity reverts; it never places an empty order.
    function test_RevertWhen_AnOrderIsTooSmall() public {
        vm.startPrank(alice);
        vm.expectRevert(Access0x1Limits.TooSmall.selector);
        book.place(key, 60, true, 0);
        vm.expectRevert(Access0x1Limits.TooSmall.selector);
        book.place(key, -120, false, 0);
        vm.stopPrank();
    }

    /// @dev What an ask (currency0) or a bid (currency1) must sell for `liquidity` in the bucket at `lower`, rounded down,
    ///      so the order buys at most that.
    function _amountFor(bool asks, int24 lower, uint256 liquidity) internal pure returns (uint256) {
        uint160 a = _sqrt(lower);
        uint160 b = _sqrt(lower + S);
        return asks
            ? SqrtPriceMath.getAmount0Delta(a, b, uint128(liquidity), false)
            : SqrtPriceMath.getAmount1Delta(a, b, uint128(liquidity), false);
    }

    function _richer(address who) internal {
        MockERC20(Currency.unwrap(currency0)).mint(who, 1e33);
        MockERC20(Currency.unwrap(currency1)).mint(who, 1e33);
    }

    /// @notice An order more than its bucket has room for fills it to maxBucketLiquidity and goes on into the next
    ///         buckets away from the price, nearest first, each full before the next: an ask upward, a bid downward.
    function test_AnOrderMoreThanItsBucketHolds_GoesOnIntoTheNextBuckets_AwayFromThePrice() public {
        uint256 cap = Access0x1Limits.maxBucketLiquidity(S);
        _richer(alice);
        uint256 ask = _amountFor(true, 2 * S, cap) + _amountFor(true, 3 * S, cap) + _amountFor(true, 4 * S, cap / 2);
        uint256 paid = _place(alice, 2 * S, true, ask + 3);
        assertLe(paid, ask + 3, "paid more than the amount");
        assertGe(_inPool(key, true, 2 * S), cap - 1, "the first bucket is not full");
        assertGe(_inPool(key, true, 3 * S), cap - 1, "the second bucket is not full");
        // Each full bucket is paid rounded up, so the rest is a few units short of half: one part in a billion.
        assertApproxEqRel(_inPool(key, true, 4 * S), cap / 2, 1e9, "the third bucket does not hold the rest");
        assertEq(_inPool(key, true, 5 * S), 0, "a fourth bucket was taken");
        assertLe(_inPool(key, true, 2 * S), cap, "a bucket holds more than its cap");
        assertEq(lens.limitSides(hook, id).asks, 3, "the side does not count the three buckets");
        assertEq(lens.limitSides(hook, id).askFloor, 2 * S, "the floor is not the nearest bucket");
        for (int24 l = 2 * S; l <= 4 * S; l += S) {
            assertEq(
                lens.limitSize(hook, id, true, l, 0, alice), _inPool(key, true, l), "the owner's part != the bucket"
            );
        }

        uint256 bid = _amountFor(false, -3 * S, cap) + _amountFor(false, -4 * S, cap / 4);
        _place(alice, -3 * S, false, bid + 3);
        assertGe(_inPool(key, false, -3 * S), cap - 1, "the first bid bucket is not full");
        assertApproxEqRel(_inPool(key, false, -4 * S), cap / 4, 1e9, "the next bid bucket down does not hold the rest");
        assertEq(_inPool(key, false, -2 * S), 0, "a bid went toward the price");
        assertEq(lens.limitSides(hook, id).bids, 2, "the side does not count the two bid buckets");

        // Each part is its own order: filled together by one swap and taken bucket by bucket.
        _swap(key, false, 1e34, _sqrt(6 * S));
        for (int24 l = 2 * S; l <= 4 * S; l += S) {
            assertEq(_inPool(key, true, l), 0, "a part did not fill");
            vm.prank(alice);
            book.take(key, l, true, 0);
        }
        _booksBalance();
    }

    /// @notice An order is refused (TooLarge) when four buckets from its first, away from the price, have no room for
    ///         all of it, when it would run past the usable ticks first, and when its amount is beyond 128 bits; and a
    ///         bucket another order already filled sends the next order on to the bucket after it.
    function test_RevertWhen_AnOrderIsMoreThanFourBucketsHold_OrRunsPastTheUsableTicks() public {
        uint256 cap = Access0x1Limits.maxBucketLiquidity(S);
        _richer(alice);
        _richer(bob);
        uint256 five;
        for (int24 l = S; l <= 5 * S; l += S) {
            five += _amountFor(true, l, cap);
        }
        vm.startPrank(alice);
        vm.expectRevert(Access0x1Limits.TooLarge.selector);
        book.place(key, S, true, five);
        vm.expectRevert(Access0x1Limits.TooLarge.selector);
        book.place(key, S, true, uint256(type(uint128).max) + 1);
        int24 maxLower = TickMath.maxUsableTick(S) - S;
        vm.expectRevert(Access0x1Limits.TooLarge.selector);
        book.place(key, maxLower, true, 1e15);
        vm.stopPrank();

        // Alice all but fills the bucket at S; Bob's order there tops it up to exactly its cap and goes on to 2S.
        _place(alice, S, true, _amountFor(true, S, cap));
        uint128 atS = _inPool(key, true, S);
        assertLe(atS, cap, "a bucket holds more than its cap");
        _place(bob, S, true, 1e18);
        assertEq(_inPool(key, true, S), cap, "the bucket at S was not topped up to its cap");
        assertEq(lens.limitSize(hook, id, true, S, 0, bob), cap - atS, "bob's part at S is not the room that was left");
        assertGt(lens.limitSize(hook, id, true, 2 * S, 0, bob), 0, "bob's order did not go on to the next bucket");
        _place(carol, S, true, 1e18);
        assertEq(lens.limitSize(hook, id, true, S, 0, carol), 0, "an order went into a full bucket");
        assertGt(lens.limitSize(hook, id, true, 2 * S, 0, carol), 0, "carol's order did not go to the next bucket");
        _booksBalance();
    }

    /// @notice Orders can never take more than half of any tick, so the fund always has room to deposit and to move:
    ///         four buckets meet at one tick (an ask and a bid bucket each side of it); filled to their caps at the
    ///         fund's own upper tick, an LP still deposits and swaps still go through.
    function test_OrdersAtTheirCaps_LeaveTheFundHalfOfEveryTick() public {
        Access0x1V4Hook.State memory st = lens.state(hook, id);
        int24 u = st.upper;
        uint256 cap = Access0x1Limits.maxBucketLiquidity(S);
        assertLe(4 * cap, Pool.tickSpacingToMaxLiquidityPerTick(S) / 2, "four full buckets take more than half a tick");
        assertGt(u - 5 * S, _tick(), "setup: the fund's upper tick is too near the price");
        _richer(alice);
        // Four small asks nearer the price, so the swap below fills those and leaves the full asks past the price.
        for (int24 l = u - 5 * S; l < u - S; l += S) {
            _place(alice, l, true, 1e17);
        }
        _place(alice, u - S, true, _amountFor(true, u - S, cap));
        _place(alice, u, true, _amountFor(true, u, cap));
        _swap(key, false, 1e34, _sqrt(u + 2 * S));
        assertEq(_tick(), u + 2 * S, "the swap did not reach past the full asks");
        assertGt(_inPool(key, true, u), 0, "setup: the full ask at u filled");
        assertGt(_inPool(key, true, u - S), 0, "setup: the full ask below u filled");
        _place(alice, u - S, false, _amountFor(false, u - S, cap));
        _place(alice, u, false, _amountFor(false, u, cap));

        (uint128 gross,) = manager.getTickLiquidity(id, u);
        uint256 fund = lens.liquidity(hook, id);
        assertApproxEqRel(gross - fund, 4 * cap, 1e9, "setup: the tick does not carry four full buckets");
        assertLe(gross - fund, Pool.tickSpacingToMaxLiquidityPerTick(S) / 2, "orders hold more than half the tick");

        vm.prank(lp);
        hook.deposit(key, LIQ, type(uint256).max, type(uint256).max);
        assertGt(lens.liquidity(hook, id), fund, "the LP's deposit did not land");
        _swap(key, true, 1e34, _sqrt(u - 7 * S));
        assertEq(_inPool(key, false, u), 0, "the full bid at u did not fill");
        assertEq(_inPool(key, false, u - S), 0, "the full bid below u did not fill");
        _booksBalance();
    }

    /// @notice Any order up to four buckets' worth: it pays at most its amount, its buckets are the nearest ones from
    ///         its first, each full before the next, and the books balance.
    function testFuzz_AnyLargeOrder_FillsTheNearestBucketsFirst_EachFullBeforeTheNext(uint256 amount, bool asks)
        public
    {
        uint256 cap = Access0x1Limits.maxBucketLiquidity(S);
        int24 first = asks ? S : -2 * S;
        int24 step = asks ? S : -S;
        uint256 four;
        for (int24 i; i < 4; i++) {
            four += _amountFor(asks, first + i * step, cap);
        }
        amount = bound(amount, 1e9, four);
        _richer(alice);
        uint256 paid = _place(alice, first, asks, amount);
        assertLe(paid, amount, "paid more than the amount");
        bool open = true;
        for (int24 i; i < 4; i++) {
            uint128 l = _inPool(key, asks, first + i * step);
            assertLe(l, cap, "a bucket holds more than its cap");
            if (!open) assertEq(l, 0, "a bucket after a part-full one was taken");
            if (l + 1 < cap) open = false;
        }
        assertEq(_inPool(key, asks, first + 4 * step), 0, "a fifth bucket was taken");
        _booksBalance();
    }

    /// @notice An order goes only into a pool of this hook that is open.
    function test_RevertWhen_ThePoolIsAnotherHooks_OrNotOpen() public {
        PoolKey memory other = key;
        other.hooks = IHooks(address(0xbeef));
        vm.prank(alice);
        vm.expectRevert(Access0x1Limits.NotThisHook.selector);
        book.place(other, 60, true, 1e18);
        PoolKey memory closed = key;
        closed.fee = 500;
        vm.prank(alice);
        vm.expectRevert(Access0x1Limits.UnknownPool.selector);
        book.place(closed, 60, true, 1e18);
    }

    // ── 4. native ETH ────────────────────────────────────────────────────────────────────────

    function _ethPool() internal returns (PoolKey memory k) {
        k = PoolKey({
            currency0: Currency.wrap(address(0)), currency1: currency1, fee: FEE, tickSpacing: S, hooks: key.hooks
        });
        _openAndFill(k, 10 ether);
        _swap(k, false, 1e16, MAX_PRICE_LIMIT);
        vm.roll(block.number + 1);
    }

    /// @notice An ask selling native ETH pays from what came with it and gets the rest back by call; it never keeps a
    ///         wei more than the order's amount, and an order sent with too little reverts.
    function test_NativeEth_AnAskSellingEth_PaysWhatItOwes_AndGetsTheRestBack() public {
        PoolKey memory k = _ethPool();
        uint128 l = LiquidityAmounts.getLiquidityForAmount0(_sqrt(60), _sqrt(120), 1e17);
        uint256 owed = SqrtPriceMath.getAmount0Delta(_sqrt(60), _sqrt(120), l, true);
        uint256 before = alice.balance;
        vm.prank(alice);
        book.place{value: 1 ether}(k, 60, true, 1e17);
        assertEq(before - alice.balance, owed, "paid other than what the order owed");
        assertEq(address(hook).balance, 0, "the hook kept loose ETH");
        assertEq(_inPool(k, true, 60), l, "the order is not its liquidity in the pool");
        _booksBalance();

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(Access0x1Limits.NotEnoughEther.selector, owed - 1, owed));
        book.place{value: owed - 1}(k, 60, true, 1e17);

        // A bid sells currency1, an ERC-20: ETH sent with it is refused.
        vm.prank(bob);
        vm.expectRevert(Access0x1Limits.NoEther.selector);
        book.place{value: 1}(k, -120, false, 1e17);
    }

    /// @notice A refund that cannot be paid reverts the whole order: nothing is placed and nothing kept.
    function test_NativeEth_RevertWhen_TheRefundCannotBePaid() public {
        PoolKey memory k = _ethPool();
        RefusesEther payer = new RefusesEther(book);
        vm.deal(address(payer), 1 ether);
        vm.expectRevert(Access0x1Limits.EtherRefundFailed.selector);
        payer.place(k, 60, 1e17, 1 ether);
        assertEq(_inPool(k, true, 60), 0, "an order was placed");
    }

    // ── 5. fill ──────────────────────────────────────────────────────────────────────────────

    /// @notice A swap that stops exactly at an ask's upper tick has carried the price past the whole bucket: the bucket
    ///         is all currency1 and afterSwap takes it out whole. The order is paid at no worse than its own lower
    ///         tick's price, the bucket moves to a new epoch, and the claims stay idle plus held.
    function test_AnAskFills_WhenASwapStopsExactlyAtItsUpperTick_AtNoWorseThanItsPrice() public {
        uint256 paid = _place(alice, 60, true, 1e18);
        uint128 l = _inPool(key, true, 60);
        _swapTo(false, _sqrt(120));
        assertEq(_tick(), 120, "the swap did not stop at the upper tick");
        assertEq(_inPool(key, true, 60), 0, "the bucket is still in the pool");
        Access0x1Limits.Epoch memory e = lens.limitEpoch(hook, id, true, 60, 0);
        assertEq(e.liquidity, l, "the filled epoch does not owe its orders");
        uint256 floorPrice = FullMath.mulDiv(paid, uint256(_sqrt(60)) * _sqrt(60), Q96 * Q96);
        assertGe(e.out, floorPrice, "the ask sold below its lower tick's price");
        assertGe(e.out, SqrtPriceMath.getAmount1Delta(_sqrt(60), _sqrt(120), l, false), "less than the bucket's amount");
        (uint64 open,) = lens.limitOpenEpoch(hook, id, true, 60);
        assertEq(open, 1, "the bucket did not move to a new epoch");
        assertFalse(lens.limitLive(hook, id, true, 60, S), "the bucket is still marked");
        assertEq(lens.limitSides(hook, id).asks, 0, "the side still counts the bucket");
        assertEq(lens.limitHeld(hook, currency1), e.out, "the book does not hold the proceeds");
        _booksBalance();

        uint256 c1 = _bal(currency1, alice);
        vm.prank(alice);
        book.take(key, 60, true, 0);
        assertEq(_bal(currency1, alice) - c1, e.out, "the only order did not take all the proceeds");
        assertEq(lens.limitHeld(hook, currency1), 0, "the book still holds something");
        _booksBalance();
    }

    /// @notice A swap that stops exactly at a bid's lower tick crosses it: the tick is one below, the bucket is all
    ///         currency0, and it fills, at no worse than its upper tick's price.
    function test_ABidFills_WhenASwapStopsExactlyAtItsLowerTick_AtNoWorseThanItsPrice() public {
        uint256 paid = _place(bob, -120, false, 1e18);
        uint128 l = _inPool(key, false, -120);
        _swapTo(true, _sqrt(-120));
        assertEq(_tick(), -121, "the swap did not cross the lower tick");
        assertEq(_inPool(key, false, -120), 0, "the bucket is still in the pool");
        Access0x1Limits.Epoch memory e = lens.limitEpoch(hook, id, false, -120, 0);
        // A bid buys currency0 with currency1: at worst its upper tick's price, paid / P(upper).
        uint256 floorOut = FullMath.mulDiv(paid, Q96 * Q96, uint256(_sqrt(-60)) * _sqrt(-60));
        assertGe(e.out, floorOut, "the bid bought at a worse price than its upper tick's");
        assertGe(
            e.out, SqrtPriceMath.getAmount0Delta(_sqrt(-120), _sqrt(-60), l, false), "less than the bucket's amount"
        );
        assertEq(lens.limitSides(hook, id).bids, 0, "the side still counts the bucket");
        _booksBalance();
    }

    /// @notice A swap that only enters a bucket fills nothing: the order is still liquidity, now in both currencies,
    ///         and its owner can take it back as it stands. A swap that ends at the bucket's lower tick is not in it.
    function test_APriceInsideTheBucket_FillsNothing_AndTheOrderCancelsInBothCurrencies() public {
        uint256 paid = _place(alice, 60, true, 1e18);
        uint128 l = _inPool(key, true, 60);
        _swapTo(false, _sqrt(60));
        assertEq(_inPool(key, true, 60), l, "a swap that reached the lower tick filled the ask");
        _swapTo(false, _sqrt(90));
        assertEq(_tick(), 90, "the swap did not stop inside the bucket");
        assertEq(_inPool(key, true, 60), l, "a swap inside the bucket filled the ask");
        assertEq(lens.limitSides(hook, id).asks, 1, "the side lost the bucket");

        uint256 c0 = _bal(currency0, alice);
        uint256 c1 = _bal(currency1, alice);
        vm.prank(alice);
        book.cancel(key, 60, true);
        uint256 got0 = _bal(currency0, alice) - c0;
        uint256 got1 = _bal(currency1, alice) - c1;
        assertGt(got0, 0, "nothing unsold came back");
        assertGt(got1, 0, "nothing sold came back");
        assertLt(got0, paid, "all of it came back unsold, though the price went half through");
        assertEq(_inPool(key, true, 60), 0, "the bucket is still in the pool");
        assertEq(lens.limitSides(hook, id).asks, 0, "the side still counts the emptied bucket");
        _booksBalance();
    }

    /// @notice One swap fills at most four buckets, nearest first; the next swap the same way fills the rest while the
    ///         price is still past them, however small it is.
    function test_OneSwapFillsAtMostFourBuckets_AndTheNextSwapFillsTheRest() public {
        for (int24 b = 1; b <= 5; b++) {
            _place(alice, b * S, true, 1e17);
        }
        _swapTo(false, _sqrt(7 * S));
        for (int24 b = 1; b <= 4; b++) {
            assertEq(_inPool(key, true, b * S), 0, "one of the four nearest buckets did not fill");
        }
        assertGt(_inPool(key, true, 5 * S), 0, "a fifth bucket filled in the same swap");
        Access0x1Limits.Side memory side = lens.limitSides(hook, id);
        assertEq(side.asks, 1, "the side does not count the one left");
        assertEq(side.askFloor, 4 * S + 1, "the floor did not move past the last bucket filled");

        _swap(key, false, 1);
        assertEq(_inPool(key, true, 5 * S), 0, "the next swap the same way did not fill the rest");
        assertEq(lens.limitSides(hook, id).asks, 0, "the side still counts a bucket");
        _booksBalance();
    }

    /// @notice One swap searches at most two bitmap words holding no order (2 x 256 tick spacings); the bound moves
    ///         past what was searched, and the next swap the same way searches on and fills.
    function test_OneSwapSearchesAtMostTwoEmptyWords_AndTheNextSearchesOn() public {
        int24 far = 3 * 256 * S + S; // the fourth word from the price
        _place(alice, S, true, 1e17);
        _place(alice, far, true, 1e17);
        vm.prank(alice);
        book.cancel(key, S, true); // the floor stays at S, a bound, not the nearest bucket
        assertEq(lens.limitSides(hook, id).askFloor, S, "the floor moved on a cancel");

        _swapTo(false, _sqrt(far + 2 * S));
        assertGt(_inPool(key, true, far), 0, "one swap searched more than two empty words");
        int24 floor1 = lens.limitSides(hook, id).askFloor;
        assertGt(floor1, S, "the floor did not move past the words searched");
        assertLe(floor1, far, "the floor moved past a bucket holding asks");

        _swap(key, false, 1);
        assertEq(_inPool(key, true, far), 0, "the next swap the same way did not search on and fill");
        _booksBalance();
    }

    /// @notice A fill that fails although it had all of FILL_GAS leaves the swap whole: the swap goes through,
    ///         FillSkipped is reported, the order waits, and the next swap the same way fills it.
    function test_AFillThatFails_IsSkipped_TheSwapGoesThrough_AndTheNextSwapFills() public {
        _place(alice, 60, true, 1e18);
        uint128 l = _inPool(key, true, 60);
        _swap(key, false, 1); // this block's first swap re-centres; the mock below must not meet the re-centre
        vm.mockCallRevert(address(manager), abi.encodeWithSelector(IPoolManager.modifyLiquidity.selector), "no");
        vm.expectEmit(address(hook));
        emit Access0x1Limits.FillSkipped(id, true, 120);
        _swapTo(false, _sqrt(120));
        assertEq(_tick(), 120, "the swap did not go through");
        vm.clearMockedCalls();
        assertEq(_inPool(key, true, 60), l, "a skipped fill took the order out");
        assertEq(lens.limitSides(hook, id).asks, 1, "a skipped fill moved the side");
        _swap(key, false, 1);
        assertEq(_inPool(key, true, 60), 0, "the next swap the same way did not fill");
        _booksBalance();
    }

    /// @notice No gas limit lets a swap through past an order it leaves unfilled: at every gas limit across the whole
    ///         range where the fill could run short, a swap that lands has filled the order; below it, the swap reverts,
    ///         for the fill's gas (FillOutOfGas) or earlier.
    function test_NoGasLimit_LetsASwapThroughPastAnOrderItLeavesUnfilled() public {
        for (int24 b = 1; b <= 4; b++) {
            _place(alice, b * S, true, 1e17);
        }
        _swap(key, false, 1); // the block's re-centre, out of the way
        SwapParams memory sp = SwapParams({zeroForOne: false, amountSpecified: -1e27, sqrtPriceLimitX96: _sqrt(6 * S)});
        PoolSwapTest.TestSettings memory ts = PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});
        uint256 landed;
        uint256 refused;
        uint256 refusedForTheFill;
        for (uint256 g = 200_000; g <= 3_000_000; g += 20_000) {
            uint256 snap = vm.snapshotState();
            try swapRouter.swap{gas: g}(key, sp, ts, "") {
                landed++;
                for (int24 b = 1; b <= 4; b++) {
                    assertEq(_inPool(key, true, b * S), 0, string.concat("landed at gas ", vm.toString(g), " unfilled"));
                }
            } catch (bytes memory why) {
                refused++;
                if (
                    keccak256(why)
                        == keccak256(
                            _wrapped(
                                IHooks.afterSwap.selector, abi.encodeWithSelector(Access0x1Limits.FillOutOfGas.selector)
                            )
                        )
                ) refusedForTheFill++;
            }
            vm.revertToState(snap);
        }
        assertGt(landed, 0, "no gas limit in the range let the swap land: the sweep proves nothing");
        assertGt(refusedForTheFill, 0, "no swap was refused for the fill's gas: the sweep missed the edge");
        assertGt(refused, refusedForTheFill, "the sweep did not start below what the swap itself needs");
    }

    /// @notice The fill runs with exactly FILL_GAS, whatever gas the swap was sent with.
    function test_TheFillRunsWithExactlyItsFixedGas_WhateverTheSwapWasSentWith() public {
        int24[2] memory lower = [S, 3 * S];
        _place(alice, lower[0], true, 1e17);
        _place(alice, lower[1], true, 1e17);
        _swap(key, false, 1); // the block's re-centre, out of the way
        SwapParams memory sp = SwapParams({zeroForOne: false, amountSpecified: -1e27, sqrtPriceLimitX96: 0});
        PoolSwapTest.TestSettings memory ts = PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});
        uint64 fixedGas = uint64(Access0x1Limits.FILL_GAS);
        uint256[2] memory sent = [uint256(3_000_000), 25_000_000];
        vm.expectCall(address(hook), 0, fixedGas, abi.encodePacked(Access0x1Limits.FILL), 2);
        for (uint256 i; i < 2; i++) {
            // Each swap carries the price past one ask only, so each makes one fill.
            sp.sqrtPriceLimitX96 = _sqrt(lower[i] + S);
            swapRouter.swap{gas: sent[i]}(key, sp, ts, "");
            assertEq(_inPool(key, true, lower[i]), 0, "the order did not fill");
        }
        assertEq(lens.limitSides(hook, id).asks, 0, "the side counts a bucket");
        _booksBalance();
    }

    /// @dev Lays four orders far-first, takes each bucket into the price and back so it holds fees in both currencies,
    ///      then carries the price past all four with the fill made to fail: the four wait, and the fill that would
    ///      have run is returned.
    function _fourWaiting(bool asks, int24[4] memory lowers) internal returns (bytes memory fill) {
        for (uint256 i; i < 4; i++) {
            _place(alice, lowers[i], asks, 1e17);
            _swapTo(!asks, _sqrt(lowers[i] + S / 2));
            _swapTo(asks, _sqrt(S / 2));
        }
        vm.mockCallRevert(address(hook), abi.encodePacked(Access0x1Limits.FILL), "");
        _swapTo(!asks, _sqrt(asks ? lowers[0] + 2 * S : lowers[0] - S));
        vm.clearMockedCalls();
        for (uint256 i; i < 4; i++) {
            assertGt(_inPool(key, asks, lowers[i]), 0, "an order filled before it was measured");
        }
        fill = abi.encodeWithSelector(Access0x1Limits.FILL, key, asks, _tick());
    }

    /// @dev Runs the fill the way afterSwap does, as the hook's own call inside a PoolManager unlock, with every account
    ///      it touches cold; checks all four filled and the books balance; returns the gas it used.
    function _measureFill(bool asks, int24[4] memory lowers) internal returns (uint256 used) {
        bytes memory fill = _fourWaiting(asks, lowers);
        FillMeter meter = new FillMeter(manager);
        vm.cool(address(manager));
        vm.cool(address(hook));
        vm.cool(Currency.unwrap(currency0));
        vm.cool(Currency.unwrap(currency1));
        used = meter.measure(address(hook), fill);
        for (uint256 i; i < 4; i++) {
            assertEq(_inPool(key, asks, lowers[i]), 0, "the measured fill left an order in the pool");
        }
        assertEq(asks ? lens.limitSides(hook, id).asks : lens.limitSides(hook, id).bids, 0, "the side counts a bucket");
        _booksBalance();
    }

    /// @notice The most a fill does in one swap, four buckets each holding fees in both currencies, every account and
    ///         slot cold, uses under half of FILL_GAS: asks in one bitmap word.
    function test_TheFill_FourAsksInOneWord_UsesUnderHalfItsFixedGas() public {
        uint256 used = _measureFill(true, [4 * S, 3 * S, 2 * S, S]);
        emit log_named_uint("fill gas, four asks in one word, cold", used);
        assertLt(used, Access0x1Limits.FILL_GAS / 2, "the fill used half its fixed gas or more");
    }

    /// @notice The same with the four asks across two bitmap words and the empty end of the first searched between
    ///         them: the most words one fill of four reads (a second empty word ends the search).
    function test_TheFill_FourAsksInTwoWords_UsesUnderHalfItsFixedGas() public {
        uint256 used = _measureFill(true, [257 * S, 256 * S, 2 * S, S]);
        emit log_named_uint("fill gas, four asks in two words, cold", used);
        assertLt(used, Access0x1Limits.FILL_GAS / 2, "the fill used half its fixed gas or more");
    }

    /// @notice The same for bids, in one bitmap word and in two.
    function test_TheFill_FourBids_UsesUnderHalfItsFixedGas() public {
        uint256 snap = vm.snapshotState();
        uint256 one = _measureFill(false, [-4 * S, -3 * S, -2 * S, -S]);
        vm.revertToState(snap);
        uint256 two = _measureFill(false, [-258 * S, -257 * S, -2 * S, -S]);
        emit log_named_uint("fill gas, four bids in one word, cold", one);
        emit log_named_uint("fill gas, four bids in two words, cold", two);
        assertLt(one, Access0x1Limits.FILL_GAS / 2, "the fill used half its fixed gas or more");
        assertLt(two, Access0x1Limits.FILL_GAS / 2, "the fill used half its fixed gas or more");
    }

    // ── 6. cancel ────────────────────────────────────────────────────────────────────────────

    /// @notice Before any swap reaches it, a cancelled order gets back its amount, less at most the pool's rounding.
    function test_CancelBeforeAnySwapReachesIt_ReturnsWhatItPaid() public {
        uint256 paid = _place(alice, 60, true, 1e18);
        uint256 c0 = _bal(currency0, alice);
        uint256 c1 = _bal(currency1, alice);
        vm.prank(alice);
        book.cancel(key, 60, true);
        assertApproxEqAbs(_bal(currency0, alice) - c0, paid, 2, "did not get back what it paid");
        assertLe(_bal(currency0, alice) - c0, paid, "got back more than it paid");
        assertEq(_bal(currency1, alice), c1, "got currency1 for an order no swap reached");
        assertEq(lens.limitSize(hook, id, true, 60, 0, alice), 0, "the book still holds the order");
        assertFalse(lens.limitLive(hook, id, true, 60, S), "the emptied bucket is still marked");
        _booksBalance();
    }

    /// @notice Fees a bucket earns while it waits are shared, by liquidity, among the orders that were in it while they
    ///         were earned: an order leaving early takes its principal and its share of them; the last one out takes the
    ///         rest. (This replaces the earlier rule that a leaving order forfeited them, which let a stranger's
    ///         one-unit order, placed beside an owner's and cancelled last, take everything the owner earned.)
    function test_ALeavingOrderTakesItsShareOfTheFees_AndTheLastOneOutTakesTheRest() public {
        _place(alice, 60, true, 1e18);
        _place(bob, 60, true, 1e18);
        // Swaps through the bucket and back: the bucket earns fees in both currencies, ending all currency0 again.
        for (uint256 i; i < 3; i++) {
            _swapTo(false, _sqrt(100));
            _swapTo(true, _sqrt(30));
        }
        uint256 a0 = _bal(currency0, alice);
        uint256 a1 = _bal(currency1, alice);
        vm.prank(alice);
        book.cancel(key, 60, true);
        uint256 aliceGot0 = _bal(currency0, alice) - a0;
        uint256 aliceGot1 = _bal(currency1, alice) - a1;
        assertGt(aliceGot1, 0, "the leaving order took none of the currency1 fees");
        Access0x1Limits.Epoch memory kept = lens.limitEpoch(hook, id, true, 60, 0);
        assertGt(kept.back + kept.out, 0, "the epoch kept nothing for the order still in it");
        _booksBalance();

        uint256 b0 = _bal(currency0, bob);
        uint256 b1 = _bal(currency1, bob);
        vm.prank(bob);
        book.cancel(key, 60, true);
        // The same amount placed, for the same time: the same principal back (to the pool's rounding) and the same fees.
        assertApproxEqAbs(
            _bal(currency0, bob) - b0, aliceGot0, 4, "the last one out did not take an equal share (currency0)"
        );
        assertApproxEqAbs(
            _bal(currency1, bob) - b1, aliceGot1, 4, "the last one out did not take an equal share (currency1)"
        );
        assertEq(_bal(currency1, bob) - b1, kept.out, "the last one out did not take what the epoch kept (currency1)");
        assertEq(lens.limitHeld(hook, currency0) + lens.limitHeld(hook, currency1), 0, "fees left in the book");
        _booksBalance();
    }

    /// @notice Only an order's owner takes it back; an order that filled cannot be cancelled (it is taken); nobody
    ///         cancels what is not there.
    function test_RevertWhen_SomeoneElseCancels_OrTheOrderFilled_OrThereIsNone() public {
        _place(alice, 60, true, 1e18);
        vm.prank(bob);
        vm.expectRevert(Access0x1Limits.NothingToCancel.selector);
        book.cancel(key, 60, true);
        vm.prank(alice);
        vm.expectRevert(Access0x1Limits.NothingToCancel.selector);
        book.cancel(key, 120, true);
        _swapTo(false, _sqrt(180));
        vm.prank(alice);
        vm.expectRevert(Access0x1Limits.NothingToCancel.selector);
        book.cancel(key, 60, true);
    }

    /// @notice A bucket its last order left is unmarked and uncounted, and takes new orders in the same epoch.
    function test_ABucketEmptiedByCancels_TakesNewOrdersAgain() public {
        _place(alice, 60, true, 1e18);
        vm.prank(alice);
        book.cancel(key, 60, true);
        assertEq(lens.limitSides(hook, id).asks, 0, "the side still counts the emptied bucket");
        _place(bob, 60, true, 1e18);
        (uint64 open,) = lens.limitOpenEpoch(hook, id, true, 60);
        assertEq(open, 0, "an emptied bucket moved to a new epoch");
        assertEq(lens.limitSides(hook, id).asks, 1, "the side does not count the bucket again");
        assertTrue(lens.limitLive(hook, id, true, 60, S), "the bucket is not marked again");
        _swapTo(false, _sqrt(120));
        assertEq(_inPool(key, true, 60), 0, "the bucket did not fill");
    }

    // ── 7. take ──────────────────────────────────────────────────────────────────────────────

    /// @notice After a fill each owner takes its share of the epoch by its part, rounded down, and the last one takes
    ///         the rest: together they take exactly what the epoch holds, and the book ends at zero.
    function test_TakeAfterAFill_PaysEachOwnerItsShare_AndTheLastTakesTheRest() public {
        _place(alice, 60, true, 1e18);
        _place(bob, 60, true, 3e18);
        _place(carol, 60, true, 7e17);
        _swapTo(false, _sqrt(200));
        Access0x1Limits.Epoch memory e = lens.limitEpoch(hook, id, true, 60, 0);
        address[3] memory who = [alice, bob, carol];
        uint256 total;
        for (uint256 i; i < 3; i++) {
            uint128 size = lens.limitSize(hook, id, true, 60, 0, who[i]);
            (uint256 o0, uint256 o1) = lens.limitOwed(hook, id, true, 60, 0, who[i]);
            uint256 before = _bal(currency1, who[i]);
            vm.prank(who[i]);
            book.take(key, 60, true, 0);
            uint256 got = _bal(currency1, who[i]) - before;
            assertEq(got, o1, "paid other than the lens said");
            assertEq(o0, 0, "an ask filled whole owes currency0 without any swap back through it");
            uint256 share = FullMath.mulDiv(e.out, size, e.liquidity);
            // Each earlier owner's rounding leaves at most one unit more for the later ones.
            if (i < 2) assertApproxEqAbs(got, share, 1, "not its share, rounded down");
            assertGe(got, share, "less than its share");
            total += got;
        }
        assertEq(total, e.out, "the owners together did not take exactly what the epoch held");
        Access0x1Limits.Epoch memory end = lens.limitEpoch(hook, id, true, 60, 0);
        assertEq(end.liquidity + end.out + end.back, 0, "the epoch did not end at zero");
        assertEq(lens.limitHeld(hook, currency1), 0, "the book still holds something");
        _booksBalance();
    }

    /// @notice An epoch still open cannot be taken; an order is taken once; nobody takes what is not theirs.
    function test_RevertWhen_TakingAnOpenEpoch_OrTwice_OrSomeoneElses() public {
        _place(alice, 60, true, 1e18);
        vm.prank(alice);
        vm.expectRevert(Access0x1Limits.NotFilled.selector);
        book.take(key, 60, true, 0);
        vm.prank(alice);
        vm.expectRevert(Access0x1Limits.NotFilled.selector);
        book.take(key, 120, true, 0); // never used
        _swapTo(false, _sqrt(180));
        vm.prank(bob);
        vm.expectRevert(Access0x1Limits.NothingToTake.selector);
        book.take(key, 60, true, 0);
        vm.prank(alice);
        book.take(key, 60, true, 0);
        vm.prank(alice);
        vm.expectRevert(Access0x1Limits.NothingToTake.selector);
        book.take(key, 60, true, 0);
        vm.prank(alice);
        vm.expectRevert(Access0x1Limits.NotFilled.selector);
        book.take(key, 60, true, 1); // the bucket's open epoch now
    }

    /// @notice An order placed in a bucket after it filled joins a new epoch and never shares the proceeds before it.
    function test_AnOrderAfterAFill_NeverSharesTheProceedsBeforeIt() public {
        _place(alice, 60, true, 1e18);
        _swapTo(false, _sqrt(180));
        Access0x1Limits.Epoch memory first = lens.limitEpoch(hook, id, true, 60, 0);
        _swapTo(true, _sqrt(30));
        _place(bob, 60, true, 1e18);
        assertEq(lens.limitSize(hook, id, true, 60, 1, bob), _inPool(key, true, 60), "bob is not in the new epoch");
        assertEq(lens.limitSize(hook, id, true, 60, 0, bob), 0, "bob joined the filled epoch");
        vm.prank(bob);
        vm.expectRevert(Access0x1Limits.NothingToTake.selector);
        book.take(key, 60, true, 0);
        uint256 before = _bal(currency1, alice);
        vm.prank(alice);
        book.take(key, 60, true, 0);
        assertEq(_bal(currency1, alice) - before, first.out, "alice did not get the whole first epoch");
        _booksBalance();
    }

    // ── 8. the fund ──────────────────────────────────────────────────────────────────────────

    /// @notice Orders are never the fund's: placing, filling, cancelling and taking leave the fund's liquidity, idle
    ///         amounts and shares as they were, and every LP can take everything out with orders live.
    function test_OrdersNeverTouchTheFund_AndEveryLpExitsWithOrdersLive() public {
        uint128 fundL = lens.liquidity(hook, id);
        Access0x1V4Hook.State memory s0 = lens.state(hook, id);
        _place(alice, 60, true, 1e18);
        _place(bob, -120, false, 1e18);
        assertEq(lens.liquidity(hook, id), fundL, "an order changed the fund's liquidity");
        Access0x1V4Hook.State memory s1 = lens.state(hook, id);
        assertEq(s1.idle0, s0.idle0, "an order changed the fund's idle0");
        assertEq(s1.idle1, s0.idle1, "an order changed the fund's idle1");
        _swapTo(false, _sqrt(200)); // fills the ask
        assertEq(lens.liquidity(hook, id), fundL, "a fill changed the fund's liquidity");
        _booksBalance();

        uint256 shares = hook.balanceOf(lp, uint256(PoolId.unwrap(id)));
        vm.prank(lp);
        hook.withdraw(key, shares, 0, 0, lp);
        assertEq(hook.balanceOf(lp, uint256(PoolId.unwrap(id))), 0, "the LP could not take everything out");
        assertGt(_inPool(key, false, -120), 0, "the LP's exit took a bid out");
        uint256 before = _bal(currency1, alice);
        vm.prank(alice);
        book.take(key, 60, true, 0);
        assertGt(_bal(currency1, alice), before, "the ask's owner was not paid after the LP left");
        vm.prank(bob);
        book.cancel(key, -120, false);
        _booksBalance();
    }

    // ── 9. fuzz ──────────────────────────────────────────────────────────────────────────────

    /// @dev Any ask of any size in any of the eight buckets above the price: it pays at most its amount, and a swap
    ///      past it fills it at no worse than its lower tick's price, the book balanced at every step.
    function testFuzz_AnyAsk_PaysAtMostItsAmount_AndFillsAtNoWorseThanItsPrice(uint256 amount, uint8 bucket) public {
        amount = bound(amount, 1e6, 1e24);
        int24 lower = S * int24(uint24(bound(bucket, 1, 8)));
        uint256 paid = _place(alice, lower, true, amount);
        assertLe(paid, amount, "paid more than its amount");
        _booksBalance();
        _swapTo(false, _sqrt(lower + S));
        assertEq(_inPool(key, true, lower), 0, "a swap to its upper tick did not fill it");
        Access0x1Limits.Epoch memory e = lens.limitEpoch(hook, id, true, lower, 0);
        assertGe(e.out, FullMath.mulDiv(paid, uint256(_sqrt(lower)) * _sqrt(lower), Q96 * Q96), "sold below its price");
        _booksBalance();
        vm.prank(alice);
        book.take(key, lower, true, 0);
        _booksBalance();
    }

    /// @dev Any bid of any size in any of the eight buckets below the price, the same way down.
    function testFuzz_AnyBid_PaysAtMostItsAmount_AndFillsAtNoWorseThanItsPrice(uint256 amount, uint8 bucket) public {
        amount = bound(amount, 1e6, 1e24);
        int24 lower = -S * int24(uint24(bound(bucket, 2, 9)));
        uint256 paid = _place(bob, lower, false, amount);
        assertLe(paid, amount, "paid more than its amount");
        _swapTo(true, _sqrt(lower));
        assertEq(_inPool(key, false, lower), 0, "a swap to its lower tick did not fill it");
        Access0x1Limits.Epoch memory e = lens.limitEpoch(hook, id, false, lower, 0);
        assertGe(
            e.out,
            FullMath.mulDiv(paid, Q96 * Q96, uint256(_sqrt(lower + S)) * _sqrt(lower + S)),
            "bought above its price"
        );
        _booksBalance();
    }

    /// @dev Any order, any swap after it either way and of any size, then the owner cancels or takes: the owner never
    ///      gets out more than the pool and the book can pay (every claim stays idle plus held, the hook keeps no loose
    ///      token), and a cancel or a take of one's own order never fails.
    function testFuzz_AnyOrderAnySwap_ThenItsOwnerLeaves_TheBooksBalance(
        uint256 amount,
        bool asks,
        uint8 bucket,
        bool zeroForOne,
        uint256 swapIn
    ) public {
        amount = bound(amount, 1e9, 1e22);
        int24 lower = asks ? S * int24(uint24(bound(bucket, 1, 6))) : -S * int24(uint24(bound(bucket, 2, 7)));
        _place(carol, lower, asks, amount);
        swapIn = bound(swapIn, 1, 1e21);
        _swap(key, zeroForOne, swapIn);
        _booksBalance();
        (uint64 open,) = lens.limitOpenEpoch(hook, id, asks, lower);
        vm.prank(carol);
        if (open == 0) book.cancel(key, lower, asks);
        else book.take(key, lower, asks, 0);
        assertEq(_inPool(key, asks, lower), 0, "the order is still in the pool");
        assertEq(lens.limitHeld(hook, currency0) + lens.limitHeld(hook, currency1), 0, "the book holds a remainder");
        _booksBalance();
    }
}

/// @notice A contract that places an ask selling native ETH and cannot take ETH back.
contract RefusesEther {
    IAccess0x1Book internal immutable book;

    constructor(IAccess0x1Book book_) {
        book = book_;
    }

    function place(PoolKey calldata key, int24 tickLower, uint256 amount, uint256 value) external {
        book.place{value: value}(key, tickLower, true, amount);
    }
}

/// @notice Runs one fill the way afterSwap makes it: inside a PoolManager unlock, as the hook's call to itself, with
///         FILL_GAS. Returns the gas the call used.
contract FillMeter is IUnlockCallback {
    Vm internal constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    IPoolManager internal immutable pm;

    constructor(IPoolManager pm_) {
        pm = pm_;
    }

    function measure(address hook, bytes calldata fill) external returns (uint256) {
        return abi.decode(pm.unlock(abi.encode(hook, fill)), (uint256));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(pm), "not the PoolManager");
        (address hook, bytes memory fill) = abi.decode(data, (address, bytes));
        uint256 fixedGas = Access0x1Limits.FILL_GAS;
        VM.prank(hook);
        uint256 g = gasleft();
        bool ok;
        assembly ("memory-safe") {
            ok := call(fixedGas, hook, 0, add(fill, 0x20), mload(fill), 0, 0)
        }
        uint256 used = g - gasleft();
        require(ok, "the fill failed with all of FILL_GAS");
        return abi.encode(used);
    }
}
