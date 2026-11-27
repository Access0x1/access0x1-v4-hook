// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {StockDoor} from "../src/helpers/StockDoor.sol";
import {StockGate, IChainlinkFeed} from "../src/helpers/StockGate.sol";
import {MockFeed, MockStock} from "./mocks/StockMocks.sol";

/// A token that calls back into StockGate while it is being paid in.
contract ReenteringToken is MockERC20("Reenter", "RE", 18) {
    StockGate public gate;
    PoolKey public key;

    function aim(StockGate gate_, PoolKey memory key_) external {
        gate = gate_;
        key = key_;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (address(gate) != address(0)) {
            PoolKey memory k = key;
            gate.enter(k, true, Currency.wrap(address(this)), 1, 0, block.timestamp);
        }
        return super.transferFrom(from, to, amount);
    }
}

/// A token that calls back into StockGate ONCE, for nothing, while it is being paid in: refused at the guard (Busy)
/// when the outer call holds it, and only by the inner call's own check (NothingIn) when it does not.
contract ReenteringOnceToken is MockERC20("ReenterOnce", "RE1", 18) {
    StockGate public gate;
    PoolKey public key;
    bool private _done;

    function aim(StockGate gate_, PoolKey memory key_) external {
        gate = gate_;
        key = key_;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (address(gate) != address(0) && !_done) {
            _done = true;
            PoolKey memory k = key;
            gate.enter(k, true, Currency.wrap(address(this)), 0, 0, block.timestamp);
        }
        return super.transferFrom(from, to, amount);
    }
}

/// A token that calls back into StockGate's swap while it is being paid in.
contract ReenteringSwapToken is MockERC20("ReenterSwap", "RES", 18) {
    StockGate public gate;
    Currency public out;

    function aim(StockGate gate_, Currency out_) external {
        gate = gate_;
        out = out_;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (address(gate) != address(0)) gate.swap(Currency.wrap(address(this)), out, 1, 0, from, block.timestamp);
        return super.transferFrom(from, to, amount);
    }
}

/// A token that keeps 1% of every transfer it is asked to make.
contract FeeToken is MockERC20("Fee", "FEE", 18) {
    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        uint256 fee = amount / 100;
        _burn(from, fee);
        return super.transferFrom(from, to, amount - fee);
    }
}

/// ENTER, from the outside: a person pays with a stock, a dollar or native ETH and gets shares of a Mandate
/// stock pool in one call. Must never happen: StockGate or the door keeps a token, the shares go to anyone but the
/// person, a route outside the table is taken, an entry passes on a stale or guarded price or below the Chainlink
/// minimum, an exit depends on StockGate.
contract StockGateEnterTest is Fixture {
    StockGate gate;
    StockDoor door;
    PoolModifyLiquidityTest liq;
    address safe = makeAddr("safe");
    address carol = makeAddr("carol");
    address dumper = makeAddr("dumper");

    MockStock nvda;
    MockStock tsla;
    MockERC20 usdg;
    MockFeed fNvda;
    MockFeed fTsla;
    MockFeed fUsdg;
    MockFeed fEth;
    Currency constant ETH = Currency.wrap(address(0));

    PoolKey mkey; // the Mandate NVDA/USDG pool
    PoolId mid;
    PoolKey rkey; // hookless TSLA/USDG, the route's pool
    PoolKey ekey; // hookless ETH/USDG
    bool usdgIs0;

    function setUp() public override {
        super.setUp();
        door = new StockDoor(hook);
        gate = new StockGate(safe, 0, door, 3600, 2500, 200);
        sources.approve(address(gate));
        liq = new PoolModifyLiquidityTest(manager);

        nvda = new MockStock("NVIDIA", "NVDA");
        tsla = new MockStock("Tesla", "TSLA");
        usdg = new MockERC20("Global Dollar", "USDG", 6);
        fNvda = _feed(180e8);
        fTsla = _feed(400e8);
        fUsdg = _feed(1e8);
        fEth = _feed(3000e8);
        vm.startPrank(safe);
        gate.addCoin(c(nvda), IChainlinkFeed(address(fNvda)), 4 hours);
        gate.addCoin(c(tsla), IChainlinkFeed(address(fTsla)), 4 hours);
        gate.addCoin(c(usdg), IChainlinkFeed(address(fUsdg)), 0);
        gate.addCoin(ETH, IChainlinkFeed(address(fEth)), 0);
        vm.stopPrank();

        // the Mandate pool, priced by StockGate, seeded deep by alice
        usdgIs0 = address(usdg) < address(nvda);
        mkey = usdgIs0
            ? PoolKey(c(usdg), c(nvda), FEE, SPACING, IHooks(address(hook)))
            : PoolKey(c(nvda), c(usdg), FEE, SPACING, IHooks(address(hook)));
        mid = mkey.toId();
        Store.Settings memory s = _settings();
        s.source = address(gate);
        _openPool(mkey, s, 1200);
        _mintAll(alice, address(hook));
        vm.prank(alice);
        hook.join(mkey, 1e20, type(uint256).max, type(uint256).max, alice, block.timestamp);

        // the route's pools, hookless, at the Chainlink price, deep
        _mintAll(address(this), address(liq));
        rkey = address(tsla) < address(usdg)
            ? PoolKey(c(tsla), c(usdg), FEE, SPACING, IHooks(address(0)))
            : PoolKey(c(usdg), c(tsla), FEE, SPACING, IHooks(address(0)));
        _seed(rkey, 1e22, 0);
        ekey = PoolKey(ETH, c(usdg), FEE, SPACING, IHooks(address(0)));
        vm.deal(address(this), 1e26);
        _seed(ekey, 1e20, 1e25);
        PoolKey[] memory hops = new PoolKey[](1);
        hops[0] = rkey;
        vm.prank(safe);
        gate.addRoute(c(tsla), hops);
        hops[0] = ekey;
        vm.prank(safe);
        gate.addRoute(ETH, hops);

        // the person
        tsla.mint(carol, 1e21);
        usdg.mint(carol, 1e12);
        vm.deal(carol, 100 ether);
        vm.startPrank(carol);
        tsla.approve(address(gate), type(uint256).max);
        usdg.approve(address(gate), type(uint256).max);
        vm.stopPrank();
    }

    /// The liquidity router hands back the native value a seed did not use.
    receive() external payable {}

    function c(MockERC20 t) internal pure returns (Currency) {
        return Currency.wrap(address(t));
    }

    function _feed(int256 answer) internal returns (MockFeed f) {
        f = new MockFeed();
        f.set(answer, NOW);
    }

    function _mintAll(address who, address spender) internal {
        nvda.mint(who, 1e36);
        tsla.mint(who, 1e36);
        usdg.mint(who, 1e36);
        vm.startPrank(who);
        nvda.approve(spender, type(uint256).max);
        tsla.approve(spender, type(uint256).max);
        usdg.approve(spender, type(uint256).max);
        vm.stopPrank();
    }

    function _seed(PoolKey memory k, int256 liquidity, uint256 value) internal {
        (uint160 sqrtPriceX96,) = gate.price(k.currency0, k.currency1);
        manager.initialize(k, sqrtPriceX96);
        liq.modifyLiquidity{value: value}(
            k,
            ModifyLiquidityParams({
                tickLower: TickMath.minUsableTick(SPACING),
                tickUpper: TickMath.maxUsableTick(SPACING),
                liquidityDelta: liquidity,
                salt: bytes32(0)
            }),
            ""
        );
    }

    function _shareOf(address who) internal view returns (uint256) {
        return hook.balanceOf(who, uint256(PoolId.unwrap(mid)));
    }

    /// Nothing stays with StockGate or the door: no token, no native value, no shares, no approval left open.
    function _nothingStays() internal view {
        address[2] memory helpers = [address(gate), address(door)];
        for (uint256 i; i < 2; ++i) {
            address h = helpers[i];
            assertEq(nvda.balanceOf(h) + tsla.balanceOf(h) + usdg.balanceOf(h), 0, "a token stayed");
            assertEq(h.balance, 0, "native value stayed");
            assertEq(_shareOf(h), 0, "shares stayed");
        }
        assertEq(usdg.allowance(address(gate), address(door)) + nvda.allowance(address(gate), address(door)), 0);
        assertEq(tsla.allowance(address(gate), address(door)), 0, "the gate left the door a TSLA approval");
        for (uint256 i; i < 2; ++i) {
            address h = helpers[i];
            assertEq(
                usdg.allowance(h, address(hook)) + nvda.allowance(h, address(hook)) + tsla.allowance(h, address(hook)),
                0,
                "an approval to the hook stayed open"
            );
        }
    }

    /// What `who` holds, in dollars at the feed prices (6 decimals).
    function _dollars(uint256 nvdaAmount, uint256 usdgAmount) internal pure returns (uint256) {
        return nvdaAmount * 180 / 1e12 + usdgAmount;
    }

    function _exitAll(address who) internal returns (uint256 nvdaOut, uint256 usdgOut) {
        uint256 shares = _shareOf(who);
        vm.prank(who);
        (uint256 out0, uint256 out1) = hook.exit(mkey, shares, 0, 0, who, block.timestamp);
        (usdgOut, nvdaOut) = usdgIs0 ? (out0, out1) : (out1, out0);
    }

    // ---- what one call does ----

    function test_enter_withAnotherStock_givesThePersonShares_andNothingStays() public {
        uint256 tslaBefore = tsla.balanceOf(carol);
        vm.prank(carol);
        uint256 shares = gate.enter(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp);
        assertGt(shares, 0);
        assertEq(_shareOf(carol), shares);
        assertEq(tslaBefore - tsla.balanceOf(carol), 1e18);
        _nothingStays();
        // what came back plus what leaving pays is worth the $400 paid, less the band, the fees and the rounding
        uint256 nvdaBack = nvda.balanceOf(carol);
        uint256 usdgBack = usdg.balanceOf(carol) - 1e12;
        (uint256 nvdaOut, uint256 usdgOut) = _exitAll(carol);
        uint256 worth = _dollars(nvdaBack + nvdaOut, usdgBack + usdgOut);
        assertGe(worth, 400e6 * 97 / 100);
        assertLe(worth, 400e6);
    }

    function test_enter_withThePoolsOwnDollar_needsNoRoute() public {
        vm.prank(carol);
        uint256 shares = gate.enter(mkey, usdgIs0, c(usdg), 400e6, 1, block.timestamp);
        assertEq(_shareOf(carol), shares);
        assertGt(shares, 0);
        _nothingStays();
    }

    function test_enter_withNativeETH_throughItsPinnedPool() public {
        uint256 ethBefore = carol.balance;
        vm.prank(carol);
        uint256 shares = gate.enter{value: 0.1 ether}(mkey, usdgIs0, ETH, 0.1 ether, 1, block.timestamp);
        assertEq(_shareOf(carol), shares);
        assertGt(shares, 0);
        assertEq(ethBefore - carol.balance, 0.1 ether);
        _nothingStays();
    }

    /// Two pools, the second one the Mandate pool itself: TSLA to USDG to NVDA, then the join on the NVDA side.
    function test_enter_throughTwoPools_oneOfThemTheMandatePool() public {
        PoolKey[] memory hops = new PoolKey[](2);
        hops[0] = rkey;
        hops[1] = mkey;
        vm.prank(safe);
        // a second route from TSLA, to NVDA this time
        gate.addRoute(c(tsla), hops);
        vm.prank(carol);
        uint256 shares = gate.enter(mkey, !usdgIs0, c(tsla), 1e18, 1, block.timestamp);
        assertEq(_shareOf(carol), shares);
        assertGt(shares, 0);
        _nothingStays();
    }

    function testFuzz_enter_anyAmount_sharesToThePerson_nothingStays(uint256 amount) public {
        amount = bound(amount, 1e16, 2e19); // $4 to $8,000 of TSLA
        vm.prank(carol);
        uint256 shares = gate.enter(mkey, usdgIs0, c(tsla), amount, 1, block.timestamp);
        assertGt(shares, 0);
        assertEq(_shareOf(carol), shares);
        _nothingStays();
    }

    // ---- what it refuses ----

    function test_enter_withATokenWithoutARoute_isRefused() public {
        // ETH has a route to USDG only; asking for the NVDA side has none
        vm.prank(carol);
        vm.expectRevert(StockGate.NoRoute.selector);
        gate.enter{value: 0.1 ether}(mkey, !usdgIs0, ETH, 0.1 ether, 1, block.timestamp);
        MockERC20 stranger_ = new MockERC20("Unlisted", "UNL", 18);
        stranger_.mint(carol, 1e18);
        vm.startPrank(carol);
        stranger_.approve(address(gate), 1e18);
        vm.expectRevert(StockGate.NoRoute.selector);
        gate.enter(mkey, usdgIs0, c(stranger_), 1e18, 1, block.timestamp);
        vm.stopPrank();
    }

    /// Someone dumped TSLA into the route's pool: what one TSLA buys there is now far under the Chainlink price.
    function test_enter_whenTheRoutePoolWasPushed_isRefusedBelowTheFeed() public {
        _mintAll(dumper, address(router));
        bool tslaIs0 = rkey.currency0 == c(tsla);
        vm.prank(dumper);
        router.swap(
            rkey,
            SwapParams({
                zeroForOne: tslaIs0,
                amountSpecified: -int256(2e26),
                sqrtPriceLimitX96: tslaIs0 ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        vm.prank(carol);
        vm.expectRevert(StockGate.BelowFeed.selector);
        gate.enter(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp);
    }

    /// The route's pool holds only a thin band of liquidity: it cannot take the whole amount, and the entry ends there
    /// instead of keeping part of the person's payment or paying back less than they sent.
    function test_enter_throughAPoolThatCannotTakeItAll_isRefused() public {
        StockGate thin = new StockGate(safe, 0, door, 3600, 2500, 200);
        PoolKey memory k = address(tsla) < address(usdg)
            ? PoolKey(c(tsla), c(usdg), 500, 10, IHooks(address(0)))
            : PoolKey(c(usdg), c(tsla), 500, 10, IHooks(address(0)));
        vm.startPrank(safe);
        thin.addCoin(c(tsla), IChainlinkFeed(address(fTsla)), 4 hours);
        thin.addCoin(c(usdg), IChainlinkFeed(address(fUsdg)), 0);
        vm.stopPrank();
        (uint160 sqrtPriceX96,) = thin.price(k.currency0, k.currency1);
        manager.initialize(k, sqrtPriceX96);
        int24 lower = (TickMath.getTickAtSqrtPrice(sqrtPriceX96) / 10) * 10 - 20;
        liq.modifyLiquidity(
            k, ModifyLiquidityParams({tickLower: lower, tickUpper: lower + 40, liquidityDelta: 1e12, salt: 0}), ""
        );
        PoolKey[] memory hops = new PoolKey[](1);
        hops[0] = k;
        vm.prank(safe);
        thin.addRoute(c(tsla), hops);
        uint256 before = tsla.balanceOf(carol);
        vm.startPrank(carol);
        tsla.approve(address(thin), type(uint256).max);
        vm.expectRevert(StockGate.PartFilled.selector);
        thin.enter(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp);
        vm.stopPrank();
        assertEq(tsla.balanceOf(carol), before);
    }

    function test_enter_onAStaleFeed_isRefused() public {
        vm.warp(NOW + 3601);
        vm.prank(carol);
        vm.expectRevert(StockGate.NoPrice.selector);
        gate.enter(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp);
    }

    function test_enter_whileAStocksOracleIsPaused_isRefused() public {
        tsla.setPaused(true);
        vm.prank(carol);
        vm.expectRevert(StockGate.NoPrice.selector);
        gate.enter(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp);
        tsla.setPaused(false);
        // the pool's own stock paused: StockGate gives the hook no price, so the hook refuses the join
        nvda.setPaused(true);
        vm.prank(carol);
        vm.expectRevert(IMandate.NoPrice.selector);
        gate.enter(mkey, usdgIs0, c(usdg), 400e6, 1, block.timestamp);
    }

    function test_enter_refusesTheWrongCall() public {
        vm.startPrank(carol);
        vm.expectRevert(IMandate.Expired.selector);
        gate.enter(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp - 1);

        PoolKey memory hookless = rkey;
        vm.expectRevert(StockGate.NotMandatePool.selector);
        gate.enter(hookless, true, c(tsla), 1e18, 1, block.timestamp);

        PoolKey memory native = PoolKey(ETH, c(usdg), FEE, SPACING, IHooks(address(hook)));
        vm.expectRevert(StockGate.NotForNative.selector);
        gate.enter(native, false, c(usdg), 400e6, 1, block.timestamp);
        // native ETH paid into the native side: refused with the same plain error, not a failed token call
        vm.expectRevert(StockGate.NotForNative.selector);
        gate.enter{value: 1 ether}(native, true, ETH, 1 ether, 1, block.timestamp);

        vm.expectRevert(StockGate.NothingIn.selector);
        gate.enter(mkey, usdgIs0, c(tsla), 0, 1, block.timestamp);

        vm.expectRevert(StockGate.BadValue.selector);
        gate.enter{value: 1}(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp);
        vm.expectRevert(StockGate.BadValue.selector);
        gate.enter{value: 0.1 ether}(mkey, usdgIs0, ETH, 0.2 ether, 1, block.timestamp);
        // more ETH than the amount is refused too: the extra would stay in the gate, which must hold nothing
        vm.expectRevert(StockGate.BadValue.selector);
        gate.enter{value: 0.3 ether}(mkey, usdgIs0, ETH, 0.2 ether, 1, block.timestamp);

        vm.expectRevert(StockDoor.TooFewShares.selector);
        gate.enter(mkey, usdgIs0, c(tsla), 1e18, type(uint256).max, block.timestamp);
        vm.stopPrank();
    }

    /// A token that arrives short (it keeps a part of every transfer) is refused before anything is routed.
    function test_enter_withATokenThatArrivesShort_isRefused() public {
        FeeToken fee = new FeeToken();
        fee.mint(carol, 1e18);
        vm.startPrank(carol);
        fee.approve(address(gate), 1e18);
        vm.expectRevert(StockGate.ShortArrival.selector);
        gate.enter(mkey, usdgIs0, Currency.wrap(address(fee)), 1e18, 1, block.timestamp);
        vm.stopPrank();
    }

    function test_enter_cannotBeEnteredAgainFromInside() public {
        ReenteringToken re = new ReenteringToken();
        re.aim(gate, mkey);
        re.mint(carol, 1e18);
        vm.startPrank(carol);
        re.approve(address(gate), 1e18);
        vm.expectRevert(StockGate.Busy.selector);
        gate.enter(mkey, usdgIs0, Currency.wrap(address(re)), 1e18, 1, block.timestamp);
        vm.stopPrank();
    }

    function test_unlockCallback_fromAStranger_isRefused() public {
        bytes memory data = abi.encode(gate.routeId(c(tsla), c(usdg)), c(tsla), uint256(1e18));
        vm.prank(stranger);
        vm.expectRevert(StockGate.NotManager.selector);
        gate.unlockCallback(data);
    }

    /// The exit never needs StockGate: with its code gone, a member still leaves through the hook and is paid.
    function test_exit_worksWithStockGateGone() public {
        vm.prank(carol);
        gate.enter(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp);
        vm.etch(address(gate), hex"60006000fd"); // every call reverts
        vm.etch(address(door), hex"60006000fd");
        vm.warp(NOW + 30 days); // and every feed is stale
        (uint256 nvdaOut, uint256 usdgOut) = _exitAll(carol);
        assertGt(nvdaOut + usdgOut, 0);
        assertEq(_shareOf(carol), 0);
    }

    // ---- SWAP: one listed token for another, through the pinned route, under the Chainlink minimum ----

    function _pushRoutePool() internal {
        _mintAll(dumper, address(router));
        bool tslaIs0 = rkey.currency0 == c(tsla);
        vm.prank(dumper);
        router.swap(
            rkey,
            SwapParams({
                zeroForOne: tslaIs0,
                amountSpecified: -int256(2e26),
                sqrtPriceLimitX96: tslaIs0 ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    function _twoPoolRoute() internal {
        PoolKey[] memory hops = new PoolKey[](2);
        hops[0] = rkey;
        hops[1] = mkey;
        vm.prank(safe);
        gate.addRoute(c(tsla), hops); // TSLA to USDG to NVDA, the second pool the Mandate pool
    }

    /// One TSLA at $400 for dollars: what arrives is at least the Chainlink value less the 2% band and never more
    /// than the Chainlink value; it goes to the address named, and nothing stays with the gate.
    function test_swap_aStockForTheDollar_paysTheNamedAddress_withinTheBandOfChainlink() public {
        address payee = makeAddr("payee");
        uint256 tslaBefore = tsla.balanceOf(carol);
        vm.prank(carol);
        uint256 out = gate.swap(c(tsla), c(usdg), 1e18, 0, payee, block.timestamp);
        assertEq(tslaBefore - tsla.balanceOf(carol), 1e18);
        assertEq(usdg.balanceOf(payee), out);
        assertEq(usdg.balanceOf(carol), 1e12, "the caller was paid, not the named address");
        assertGe(out, 392e6);
        assertLe(out, 400e6);
        _nothingStays();
    }

    /// Stock for stock through two pools, the second one the Mandate pool: one TSLA is 400/180 NVDA at Chainlink.
    function test_swap_aStockForAStock_throughTheMandatePool() public {
        _twoPoolRoute();
        vm.prank(carol);
        uint256 out = gate.swap(c(tsla), c(nvda), 1e18, 0, carol, block.timestamp);
        assertEq(nvda.balanceOf(carol), out);
        assertGe(out, uint256(1e18) * 400 / 180 * 98 / 100);
        assertLe(out, uint256(1e18) * 400 / 180);
        _nothingStays();
    }

    /// A sale of NVDA waits in the Mandate pool. The swap's second pool is that pool, so the buyer is filled from the
    /// wait at Chainlink's price and the Mandate pool's own price does not move.
    function test_swap_isFilledFromASaleWaitingInTheMandatePool_atChainlinksPrice() public {
        _twoPoolRoute();
        address dave = makeAddr("dave");
        nvda.mint(dave, 10e18);
        vm.startPrank(dave);
        nvda.approve(address(hook), 10e18);
        uint256 number = hook.park(mkey, !usdgIs0, 10e18, 0, 0);
        vm.stopPrank();
        uint160 before = _priceOf(mkey);
        vm.prank(carol);
        uint256 out = gate.swap(c(tsla), c(nvda), 1e18, 0, carol, block.timestamp);
        assertEq(_priceOf(mkey), before, "the wait did not fill the swap");
        assertGe(out, uint256(1e18) * 400 / 180 * 98 / 100);
        uint256 usdgBefore = usdg.balanceOf(dave);
        vm.prank(dave);
        hook.takeBack(mkey, number);
        uint256 got = usdg.balanceOf(dave) - usdgBefore;
        uint256 sold = 10e18 - nvda.balanceOf(dave);
        // the waiting seller is paid Chainlink's $180 for every NVDA sold, never less
        assertGe(got, sold * 180 / 1e12);
        assertLe(got, sold * 180 / 1e12 + 1);
        _nothingStays();
    }

    function test_swap_withNativeETH_forTheDollar() public {
        uint256 ethBefore = carol.balance;
        vm.prank(carol);
        uint256 out = gate.swap{value: 0.1 ether}(ETH, c(usdg), 0.1 ether, 0, carol, block.timestamp);
        assertEq(ethBefore - carol.balance, 0.1 ether);
        assertEq(usdg.balanceOf(carol) - 1e12, out);
        assertGe(out, 294e6); // 0.1 ETH at $3,000 is 300 USDG, less 2%
        assertLe(out, 300e6);
        _nothingStays();
    }

    function testFuzz_swap_anyAmount_withinTheBand_nothingStays(uint256 amount) public {
        amount = bound(amount, 1e12, 2e19);
        vm.prank(carol);
        uint256 out = gate.swap(c(tsla), c(usdg), amount, 0, carol, block.timestamp);
        assertGe(out, gate.minOut(c(tsla), c(usdg), amount, 90_000));
        assertLe(out, amount * 400 / 1e12);
        _nothingStays();
    }

    /// Native ETH, any amount: the person pays exactly the call's value, the shares are the person's, nothing stays.
    function testFuzz_enter_withNativeETH_anyAmount_sharesToThePerson_nothingStays(uint256 amount) public {
        amount = bound(amount, 2e15, 2e18); // $6 to $6,000 of ETH
        uint256 ethBefore = carol.balance;
        vm.prank(carol);
        uint256 shares = gate.enter{value: amount}(mkey, usdgIs0, ETH, amount, 1, block.timestamp);
        assertGt(shares, 0);
        assertEq(_shareOf(carol), shares);
        assertEq(ethBefore - carol.balance, amount, "the person paid other than the call's value");
        _nothingStays();
    }

    /// Native ETH for the dollar, any amount: inside the band of Chainlink, paid to the named address, nothing stays.
    function testFuzz_swap_withNativeETH_anyAmount_withinTheBand_nothingStays(uint256 amount) public {
        amount = bound(amount, 1, 2e18); // from 1 wei: a dust amount either swaps or is refused whole
        uint256 ethBefore = carol.balance;
        uint256 usdgBefore = usdg.balanceOf(carol);
        vm.prank(carol);
        uint256 out;
        try gate.swap{value: amount}(ETH, c(usdg), amount, 0, carol, block.timestamp) returns (uint256 got) {
            out = got;
        } catch {
            assertEq(carol.balance, ethBefore, "a refused swap kept the person's ETH");
            assertEq(usdg.balanceOf(carol), usdgBefore);
            _nothingStays();
            return;
        }
        assertEq(ethBefore - carol.balance, amount, "the person paid other than the call's value");
        assertEq(usdg.balanceOf(carol) - usdgBefore, out, "the dollars did not reach the named address");
        assertGe(out, gate.minOut(ETH, c(usdg), amount, 90_000));
        assertLe(out, amount * 3000 / 1e12);
        _nothingStays();
    }

    function test_swap_whenTheRoutePoolWasPushed_isRefusedBelowTheFeed() public {
        _pushRoutePool();
        uint256 before = tsla.balanceOf(carol);
        vm.prank(carol);
        vm.expectRevert(StockGate.BelowFeed.selector);
        gate.swap(c(tsla), c(usdg), 1e18, 0, carol, block.timestamp);
        assertEq(tsla.balanceOf(carol), before);
    }

    function test_swap_refusesLessThanTheCallersOwnMinimum_andTheWrongCall() public {
        vm.startPrank(carol);
        vm.expectRevert(StockGate.TooLittle.selector);
        gate.swap(c(tsla), c(usdg), 1e18, 400e6, carol, block.timestamp); // the pool's fee alone keeps it under $400
        vm.expectRevert(IMandate.Expired.selector);
        gate.swap(c(tsla), c(usdg), 1e18, 0, carol, block.timestamp - 1);
        vm.expectRevert(StockGate.NothingIn.selector);
        gate.swap(c(tsla), c(usdg), 0, 0, carol, block.timestamp);
        vm.expectRevert(StockGate.NoRoute.selector); // USDG to TSLA was never pinned
        gate.swap(c(usdg), c(tsla), 400e6, 0, carol, block.timestamp);
        vm.expectRevert(StockGate.NoRoute.selector);
        gate.swap(c(tsla), c(tsla), 1e18, 0, carol, block.timestamp);
        vm.expectRevert(StockGate.NotForNative.selector);
        gate.swap(c(usdg), ETH, 400e6, 0, carol, block.timestamp);
        vm.expectRevert(StockGate.BadValue.selector);
        gate.swap{value: 1}(c(tsla), c(usdg), 1e18, 0, carol, block.timestamp);
        vm.expectRevert(StockGate.BadValue.selector);
        gate.swap{value: 0.1 ether}(ETH, c(usdg), 0.2 ether, 0, carol, block.timestamp);
        vm.expectRevert(StockGate.BadValue.selector); // and more than the amount: the extra would stay in the gate
        gate.swap{value: 0.3 ether}(ETH, c(usdg), 0.2 ether, 0, carol, block.timestamp);
        vm.stopPrank();
    }

    /// A stock's print past its limit, and a dollar pair's print past a day and an hour: no swap on either.
    function test_swap_onAnOldPrint_isRefused() public {
        vm.warp(NOW + 4 hours + 1);
        vm.prank(carol);
        vm.expectRevert(StockGate.NoPrice.selector);
        gate.swap(c(tsla), c(usdg), 1e18, 0, carol, block.timestamp);
        vm.warp(NOW + 90_000);
        vm.prank(carol);
        gate.swap{value: 0.1 ether}(ETH, c(usdg), 0.1 ether, 0, carol, block.timestamp); // exactly at the limit
        vm.warp(NOW + 90_001);
        vm.prank(carol);
        vm.expectRevert(StockGate.NoPrice.selector);
        gate.swap{value: 0.1 ether}(ETH, c(usdg), 0.1 ether, 0, carol, block.timestamp);
    }

    function test_swap_cannotBeEnteredAgainFromInside() public {
        ReenteringSwapToken re = new ReenteringSwapToken();
        re.aim(gate, c(usdg));
        re.mint(carol, 1e18);
        vm.startPrank(carol);
        re.approve(address(gate), 1e18);
        vm.expectRevert(StockGate.Busy.selector);
        gate.swap(Currency.wrap(address(re)), c(usdg), 1e18, 0, carol, block.timestamp);
        vm.stopPrank();
    }

    // ---- a closed market (finding 5b) ----

    /// A Mandate pool on a feed with a one-day heartbeat has to allow a price older than a day (here two days), so
    /// by the pool's own rule Friday's last print would stay live through the weekend. The stock's print limit (four
    /// hours here) stops it: inside the limit a buyer's swap is filled from a waiting sale at Chainlink's price; past
    /// it the wait is left alone, a join is refused, and swaps and exits carry on.
    function test_aClosedMarket_stopsWaitsAndJoinsOnTheLastPrint_thoughThePoolWouldStillAllowIt() public {
        PoolKey memory wkey = PoolKey(mkey.currency0, mkey.currency1, 500, SPACING, IHooks(address(hook)));
        Store.Settings memory s = _settings();
        s.source = address(gate);
        s.maxAge = 2 days;
        _openPool(wkey, s, 1200);
        vm.prank(alice);
        hook.join(wkey, 1e20, type(uint256).max, type(uint256).max, alice, block.timestamp);

        address dave = makeAddr("dave");
        nvda.mint(dave, 10e18);
        vm.startPrank(dave);
        nvda.approve(address(hook), 10e18);
        uint256 number = hook.park(wkey, !usdgIs0, 10e18, 0, 0); // sells NVDA to buyers, at Chainlink's price
        vm.stopPrank();
        _mintAll(dumper, address(router));
        SwapParams memory buy = SwapParams({
            zeroForOne: usdgIs0,
            amountSpecified: -int256(180e6), // 180 USDG buys one NVDA at $180
            sqrtPriceLimitX96: usdgIs0 ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
        });
        PoolSwapTest.TestSettings memory plain = PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});

        vm.warp(NOW + 3 hours); // the last print is three hours old: inside the limit
        uint160 before = _priceOf(wkey);
        vm.prank(dumper);
        router.swap(wkey, buy, plain, "");
        assertEq(_priceOf(wkey), before, "inside the limit the wait did not fill the swap");

        vm.warp(NOW + 5 hours); // past the limit; the pool itself would allow this price for two days
        (uint160 p,) = gate.price(wkey.currency0, wkey.currency1);
        assertEq(p, 0);
        vm.prank(dumper);
        router.swap(wkey, buy, plain, "");
        assertTrue(_priceOf(wkey) != before, "past the limit the swap did not trade in the pool");
        vm.prank(alice);
        vm.expectRevert(IMandate.NoPrice.selector);
        hook.join(wkey, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);

        // the wait was filled once, by the first swap only: 180 USDG in, one NVDA out of the ten
        uint256 usdgBefore = usdg.balanceOf(dave);
        vm.prank(dave);
        hook.takeBack(wkey, number);
        assertEq(usdg.balanceOf(dave) - usdgBefore, 180e6, "the wait was filled on the old print");
        assertGe(nvda.balanceOf(dave), 9e18);
        assertLt(nvda.balanceOf(dave), 9e18 + 1e12);
        // and leaving is open
        uint256 shares = hook.balanceOf(alice, uint256(PoolId.unwrap(wkey.toId())));
        vm.prank(alice);
        hook.exit(wkey, shares, 0, 0, alice, block.timestamp);
    }

    // ---- the route table ----

    function test_addRoute_checksEveryPoolWhenItIsAdded() public {
        PoolKey[] memory hops = new PoolKey[](1);
        hops[0] = rkey;
        vm.expectRevert(StockGate.NotOwner.selector);
        gate.addRoute(c(usdg), hops);

        vm.startPrank(safe);
        vm.expectRevert(StockGate.BadRoute.selector); // no pools
        gate.addRoute(c(usdg), new PoolKey[](0));

        PoolKey[] memory four = new PoolKey[](4);
        (four[0], four[1], four[2], four[3]) = (rkey, rkey, rkey, rkey);
        vm.expectRevert(StockGate.BadRoute.selector); // more than three
        gate.addRoute(c(tsla), four);

        hops[0] = ekey;
        vm.expectRevert(StockGate.BadRoute.selector); // the pool does not hold the coin paid in
        gate.addRoute(c(tsla), hops);

        hops[0] = PoolKey(c(tsla), c(usdg), 500, 10, IHooks(address(0)));
        if (address(usdg) < address(tsla)) hops[0] = PoolKey(c(usdg), c(tsla), 500, 10, IHooks(address(0)));
        vm.expectRevert(StockGate.BadRoute.selector); // not initialized
        gate.addRoute(c(tsla), hops);

        // an initialized pool with another hook (a flagless hook address is valid with a dynamic fee)
        PoolKey memory foreign = PoolKey(rkey.currency0, rkey.currency1, LPFeeLibrary.DYNAMIC_FEE_FLAG, SPACING, IHooks(address(0xBEEF << 14)));
        manager.initialize(foreign, TickMath.getSqrtPriceAtTick(0));
        hops[0] = foreign;
        vm.expectRevert(StockGate.BadRoute.selector);
        gate.addRoute(c(tsla), hops);

        MockERC20 unlisted = new MockERC20("Unlisted", "UNL", 18);
        PoolKey memory toUnlisted = address(unlisted) < address(usdg)
            ? PoolKey(c(unlisted), c(usdg), FEE, SPACING, IHooks(address(0)))
            : PoolKey(c(usdg), c(unlisted), FEE, SPACING, IHooks(address(0)));
        manager.initialize(toUnlisted, TickMath.getSqrtPriceAtTick(0));
        hops[0] = toUnlisted;
        vm.expectRevert(StockGate.BadRoute.selector); // an end with no Chainlink price
        gate.addRoute(c(usdg), hops);

        PoolKey[] memory roundTrip = new PoolKey[](2);
        (roundTrip[0], roundTrip[1]) = (rkey, rkey);
        vm.expectRevert(StockGate.BadRoute.selector); // ends where it began
        gate.addRoute(c(tsla), roundTrip);

        hops[0] = rkey;
        vm.expectRevert(StockGate.AlreadyAdded.selector); // a pair has one route: a second is a replacement
        gate.addRoute(c(tsla), hops);
        vm.stopPrank();
    }

    // ---- replacing a route: only through the wait ----

    /// A second hookless TSLA/USDG pool, deep, at the Chainlink price.
    function _secondPool() internal returns (PoolKey memory k) {
        k = address(tsla) < address(usdg)
            ? PoolKey(c(tsla), c(usdg), 500, SPACING, IHooks(address(0)))
            : PoolKey(c(usdg), c(tsla), 500, SPACING, IHooks(address(0)));
        _seed(k, 1e22, 0);
    }

    function _priceOf(PoolKey memory k) internal view returns (uint160 p) {
        (p,,,) = StateLibrary.getSlot0(manager, k.toId());
    }

    /// The gate here was built with a wait of zero, and a replaced route still waits a day: the entry goes through the
    /// route in place until the day has passed and someone applies the queued one. Which pool traded is read from the
    /// pools' own prices.
    function test_replaceRoute_theRouteInPlaceIsTaken_untilTheWaitHasPassedAndSomeoneApplies() public {
        PoolKey memory second = _secondPool();
        PoolKey[] memory hops = new PoolKey[](1);
        hops[0] = second;
        vm.prank(safe);
        gate.replaceRoute(c(tsla), hops);
        (uint64 queuedAt, PoolKey[] memory queued) = gate.queuedRouteOf(c(tsla), c(usdg));
        assertEq(queuedAt, NOW + 1 days);
        assertEq(queued.length, 1);
        vm.expectRevert(StockGate.TooEarly.selector);
        gate.applyRoute(c(tsla), c(usdg));

        (uint160 first0, uint160 second0) = (_priceOf(rkey), _priceOf(second));
        vm.prank(carol);
        gate.enter(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp);
        assertTrue(_priceOf(rkey) != first0, "the route in place did not trade");
        assertEq(_priceOf(second), second0, "the queued route traded before it was applied");

        vm.warp(NOW + 1 days - 1);
        vm.expectRevert(StockGate.TooEarly.selector);
        gate.applyRoute(c(tsla), c(usdg));
        vm.warp(NOW + 1 days);
        _fresh();
        vm.prank(stranger);
        gate.applyRoute(c(tsla), c(usdg)); // anyone
        (uint64 activeAt, PoolKey[] memory pinned) = gate.routeOf(c(tsla), c(usdg));
        assertEq(activeAt, NOW + 1 days);
        assertEq(pinned.length, 1);
        assertEq(pinned[0].fee, 500);
        (queuedAt, queued) = gate.queuedRouteOf(c(tsla), c(usdg));
        assertEq(queuedAt, 0);
        assertEq(queued.length, 0);

        first0 = _priceOf(rkey);
        vm.prank(carol);
        gate.enter(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp);
        assertEq(_priceOf(rkey), first0, "the replaced route traded");
        assertTrue(_priceOf(second) != second0, "the new route did not trade");
        _nothingStays();
        vm.expectRevert(StockGate.NothingQueued.selector);
        gate.applyRoute(c(tsla), c(usdg));
    }

    /// A longer route replaced by a shorter one leaves none of the old pools in it.
    function test_replaceRoute_aTwoPoolRouteReplacedByOnePool_keepsNoneOfTheOldPools() public {
        PoolKey memory second = _secondPool();
        PoolKey[] memory two = new PoolKey[](2);
        two[0] = rkey;
        two[1] = mkey;
        vm.prank(safe);
        gate.addRoute(c(tsla), two); // TSLA to NVDA through two pools
        PoolKey memory direct = address(tsla) < address(nvda)
            ? PoolKey(c(tsla), c(nvda), FEE, SPACING, IHooks(address(0)))
            : PoolKey(c(nvda), c(tsla), FEE, SPACING, IHooks(address(0)));
        _seed(direct, 1e22, 0);
        PoolKey[] memory one = new PoolKey[](1);
        one[0] = direct;
        vm.prank(safe);
        gate.replaceRoute(c(tsla), one);
        vm.warp(NOW + 1 days);
        _fresh();
        gate.applyRoute(c(tsla), c(nvda));
        (, PoolKey[] memory pinned) = gate.routeOf(c(tsla), c(nvda));
        assertEq(pinned.length, 1);
        uint160 first0 = _priceOf(rkey);
        vm.prank(carol);
        uint256 shares = gate.enter(mkey, !usdgIs0, c(tsla), 1e18, 1, block.timestamp);
        assertGt(shares, 0);
        assertEq(_priceOf(rkey), first0, "a pool of the replaced route traded");
        _nothingStays();
        second; // the second TSLA/USDG pool is not on any route here
    }

    function test_replaceRoute_isTheOwnersOnly_ofAnAddedPairOnly_andChecksTheRoute() public {
        PoolKey memory second = _secondPool();
        PoolKey[] memory hops = new PoolKey[](1);
        hops[0] = second;
        vm.expectRevert(StockGate.NotOwner.selector);
        gate.replaceRoute(c(tsla), hops);
        vm.startPrank(safe);
        vm.expectRevert(StockGate.NotAdded.selector); // USDG to TSLA was never added
        gate.replaceRoute(c(usdg), hops);
        PoolKey memory foreign = PoolKey(rkey.currency0, rkey.currency1, LPFeeLibrary.DYNAMIC_FEE_FLAG, SPACING, IHooks(address(0xBEEF << 14)));
        manager.initialize(foreign, TickMath.getSqrtPriceAtTick(0));
        hops[0] = foreign;
        vm.expectRevert(StockGate.BadRoute.selector);
        gate.replaceRoute(c(tsla), hops);
        vm.stopPrank();
        vm.expectRevert(StockGate.NothingQueued.selector);
        gate.applyRoute(c(tsla), c(usdg));
    }

    /// Whatever wait the gate was built with, a queued route cannot be applied before the replacement wait.
    function testFuzz_replaceRoute_neverCountsBeforeTheReplacementWait(uint256 wait_, uint256 passed) public {
        wait_ = bound(wait_, 0, 30 days);
        uint256 need = wait_ < 1 days ? 1 days : wait_;
        passed = bound(passed, 0, need - 1);
        StockGate g = new StockGate(safe, wait_, door, 3600, 2500, 200);
        PoolKey memory second = _secondPool();
        PoolKey[] memory hops = new PoolKey[](1);
        hops[0] = rkey;
        vm.startPrank(safe);
        g.addCoin(c(tsla), IChainlinkFeed(address(fTsla)), 4 hours);
        g.addCoin(c(usdg), IChainlinkFeed(address(fUsdg)), 0);
        g.addRoute(c(tsla), hops);
        hops[0] = second;
        g.replaceRoute(c(tsla), hops);
        vm.stopPrank();
        vm.warp(NOW + passed);
        vm.expectRevert(StockGate.TooEarly.selector);
        g.applyRoute(c(tsla), c(usdg));
        (, PoolKey[] memory pinned) = g.routeOf(c(tsla), c(usdg));
        assertEq(pinned[0].fee, FEE, "the queued route is in place before its wait");
    }

    /// Every feed publishes again at the block's time.
    function _fresh() internal {
        fNvda.set(180e8, block.timestamp);
        fTsla.set(400e8, block.timestamp);
        fUsdg.set(1e8, block.timestamp);
        fEth.set(3000e8, block.timestamp);
        source.set(PRICE_ONE, block.timestamp);
    }

    function test_aRoute_countsOnlyAfterThePublicWait() public {
        StockGate slow = new StockGate(safe, 1 days, door, 3600, 2500, 200);
        PoolKey[] memory hops = new PoolKey[](1);
        hops[0] = rkey;
        vm.startPrank(safe);
        slow.addCoin(c(tsla), IChainlinkFeed(address(fTsla)), 4 hours);
        slow.addCoin(c(usdg), IChainlinkFeed(address(fUsdg)), 0);
        slow.addRoute(c(tsla), hops);
        vm.stopPrank();
        vm.startPrank(carol);
        tsla.approve(address(slow), type(uint256).max);
        vm.expectRevert(StockGate.NoRoute.selector);
        slow.enter(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp);
        vm.stopPrank();
        (uint64 activeAt, PoolKey[] memory pinned) = slow.routeOf(c(tsla), c(usdg));
        assertEq(activeAt, NOW + 1 days);
        assertEq(pinned.length, 1);
    }

    // ---- ENTER WITH PERMIT (EIP-2612): a free signature and ONE transaction, never an approval transaction ----

    bytes32 constant PERMIT_TYPEHASH =
        keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");

    /// The person's own permit, signed with their key, as their wallet would sign it.
    function _permit(uint256 key, address owner_, address spender, uint256 value, uint256 deadline)
        internal
        view
        returns (StockGate.Permit memory p)
    {
        bytes32 digest = keccak256(
            abi.encodePacked(
                "\x19\x01",
                tsla.DOMAIN_SEPARATOR(),
                keccak256(abi.encode(PERMIT_TYPEHASH, owner_, spender, value, tsla.nonces(owner_), deadline))
            )
        );
        (uint8 v, bytes32 r, bytes32 s_) = vm.sign(key, digest);
        p = StockGate.Permit(deadline, v, r, s_);
    }

    /// A holder who never approved anything: only TSLA, and gas.
    function _holder() internal returns (address who, uint256 key) {
        (who, key) = makeAddrAndKey("dana");
        tsla.mint(who, 1e21);
        assertEq(tsla.allowance(who, address(gate)), 0);
    }

    function test_enterWithPermit_oneTransaction_noApprovalBefore_nothingStays_noApprovalLeft() public {
        (address dana, uint256 key) = _holder();
        StockGate.Permit memory p = _permit(key, dana, address(gate), 1e18, block.timestamp);
        uint256 before = tsla.balanceOf(dana);
        vm.prank(dana);
        uint256 shares = gate.enterWithPermit(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp, p);
        assertGt(shares, 0);
        assertEq(hook.balanceOf(dana, uint256(PoolId.unwrap(mid))), shares);
        assertEq(before - tsla.balanceOf(dana), 1e18);
        assertEq(tsla.allowance(dana, address(gate)), 0, "the permit's approval was spent to the last unit");
        assertEq(tsla.nonces(dana), 1);
        _nothingStays();
    }

    function test_enterWithPermit_givesTheSameSharesAsApproveThenEnter() public {
        (address dana, uint256 key) = _holder();
        uint256 snap = vm.snapshotState();
        vm.startPrank(dana);
        tsla.approve(address(gate), 1e18);
        uint256 viaApprove = gate.enter(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp);
        vm.stopPrank();
        vm.revertToState(snap);
        StockGate.Permit memory p = _permit(key, dana, address(gate), 1e18, block.timestamp);
        vm.prank(dana);
        assertEq(gate.enterWithPermit(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp, p), viaApprove);
        _nothingStays();
    }

    /// EIP-2612's known front-run: someone who saw the signed permit submits it first. The approval it made is there,
    /// so the person's entry still goes through; the permit landing twice is not a reason to fail.
    function test_enterWithPermit_whenSomeoneSubmittedThePermitFirst_stillEnters() public {
        (address dana, uint256 key) = _holder();
        StockGate.Permit memory p = _permit(key, dana, address(gate), 1e18, block.timestamp);
        vm.prank(dumper);
        tsla.permit(dana, address(gate), 1e18, p.deadline, p.v, p.r, p.s);
        vm.prank(dana);
        uint256 shares = gate.enterWithPermit(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp, p);
        assertGt(shares, 0);
        assertEq(tsla.allowance(dana, address(gate)), 0);
        _nothingStays();
    }

    function test_enterWithPermit_refusesAPermitThatDoesNotCoverTheAmount() public {
        (address dana, uint256 key) = _holder();
        // signed for less than is paid in
        StockGate.Permit memory less = _permit(key, dana, address(gate), 1e18 - 1, block.timestamp);
        vm.prank(dana);
        vm.expectRevert(StockGate.PermitFailed.selector);
        gate.enterWithPermit(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp, less);
        // signed for another spender
        StockGate.Permit memory elsewhere = _permit(key, dana, dumper, 1e18, block.timestamp);
        vm.prank(dana);
        vm.expectRevert(StockGate.PermitFailed.selector);
        gate.enterWithPermit(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp, elsewhere);
        // signed by someone else's key
        (, uint256 otherKey) = makeAddrAndKey("mallory");
        StockGate.Permit memory forged = _permit(otherKey, dana, address(gate), 1e18, block.timestamp);
        vm.prank(dana);
        vm.expectRevert(StockGate.PermitFailed.selector);
        gate.enterWithPermit(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp, forged);
        // its own deadline passed
        StockGate.Permit memory late = _permit(key, dana, address(gate), 1e18, block.timestamp - 1);
        vm.prank(dana);
        vm.expectRevert(StockGate.PermitFailed.selector);
        gate.enterWithPermit(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp, late);
        assertEq(tsla.allowance(dana, address(gate)), 0);
        assertEq(hook.balanceOf(dana, uint256(PoolId.unwrap(mid))), 0);
    }

    /// Someone else's permit cannot spend the signer's coins: the permit names the signer, and the entry pulls from the
    /// caller. A caller with no approval of their own is refused, and the signer keeps everything.
    function test_enterWithPermit_someoneElsesPermit_cannotSpendTheSignersCoins() public {
        (address dana, uint256 key) = _holder();
        StockGate.Permit memory p = _permit(key, dana, address(gate), 1e18, block.timestamp);
        uint256 before = tsla.balanceOf(dana);
        vm.prank(dumper);
        vm.expectRevert(StockGate.PermitFailed.selector);
        gate.enterWithPermit(mkey, usdgIs0, c(tsla), 1e18, 1, block.timestamp, p);
        assertEq(tsla.balanceOf(dana), before);
    }

    function test_enterWithPermit_refusesNativeETH_aBadPool_andTooFewShares() public {
        (address dana, uint256 key) = _holder();
        StockGate.Permit memory p = _permit(key, dana, address(gate), 1e18, block.timestamp);
        vm.startPrank(dana);
        vm.expectRevert(StockGate.NotForNative.selector);
        gate.enterWithPermit(mkey, usdgIs0, ETH, 1e18, 1, block.timestamp, p);
        PoolKey memory notOurs = rkey;
        vm.expectRevert(StockGate.NotMandatePool.selector);
        gate.enterWithPermit(notOurs, usdgIs0, c(tsla), 1e18, 1, block.timestamp, p);
        vm.expectRevert(StockDoor.TooFewShares.selector);
        gate.enterWithPermit(mkey, usdgIs0, c(tsla), 1e18, type(uint256).max, block.timestamp, p);
        vm.stopPrank();
        assertEq(tsla.allowance(dana, address(gate)), 0, "a refused entry keeps no approval");
    }

    /// A token that calls back into StockGate while it is paid in through a permit entry is refused (Busy).
    function test_enterWithPermit_cannotBeEnteredAgainFromInside() public {
        ReenteringOnceToken re = new ReenteringOnceToken();
        re.aim(gate, mkey);
        (address dana, uint256 key) = makeAddrAndKey("dana");
        re.mint(dana, 1e18);
        bytes32 digest = keccak256(
            abi.encodePacked(
                "\x19\x01",
                re.DOMAIN_SEPARATOR(),
                keccak256(abi.encode(PERMIT_TYPEHASH, dana, address(gate), 1e18, re.nonces(dana), block.timestamp))
            )
        );
        (uint8 v, bytes32 r, bytes32 s_) = vm.sign(key, digest);
        vm.prank(dana);
        vm.expectRevert(StockGate.Busy.selector);
        gate.enterWithPermit(mkey, usdgIs0, Currency.wrap(address(re)), 1e18, 1, block.timestamp, StockGate.Permit(block.timestamp, v, r, s_));
    }

    function testFuzz_enterWithPermit_anyAmount_sharesToThePerson_nothingStays(uint256 amount) public {
        amount = bound(amount, 1e16, 2e19); // $4 to $8,000 of TSLA
        (address dana, uint256 key) = _holder();
        StockGate.Permit memory p = _permit(key, dana, address(gate), amount, block.timestamp);
        vm.prank(dana);
        uint256 shares = gate.enterWithPermit(mkey, usdgIs0, c(tsla), amount, 1, block.timestamp, p);
        assertGt(shares, 0);
        assertEq(hook.balanceOf(dana, uint256(PoolId.unwrap(mid))), shares);
        assertEq(tsla.allowance(dana, address(gate)), 0);
        _nothingStays();
    }
}
