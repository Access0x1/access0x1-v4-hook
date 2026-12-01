// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {StockDoor} from "../src/helpers/StockDoor.sol";
import {StockGate, IChainlinkFeed} from "../src/helpers/StockGate.sol";
import {StockStarter} from "../src/helpers/StockStarter.sol";
import {MockFeed, MockStock} from "./mocks/StockMocks.sol";

/// A coin that keeps 1% of every pull: what arrives is less than what was sent.
contract SkimCoin is MockERC20 {
    constructor() MockERC20("Skim", "SKIM", 18) {}

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        super.transferFrom(from, to, amount);
        _burn(to, amount / 100);
        return true;
    }
}

/// A coin that pays one unit back to `payer` whenever something is pulled from it: a coin that grows where it is spent.
contract CashbackCoin is MockERC20 {
    address public payer;

    constructor() MockERC20("Cashback", "CASH", 18) {}

    function setPayer(address who) external {
        payer = who;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        super.transferFrom(from, to, amount);
        if (from == payer) _mint(from, 1);
        return true;
    }
}

/// A coin that calls back into the starter while the starter pulls it.
contract ReenterCoin is MockERC20 {
    StockStarter public starter;
    Currency public stock;

    constructor() MockERC20("Reenter", "RENT", 18) {}

    function aim(StockStarter starter_, Currency stock_) external {
        starter = starter_;
        stock = stock_;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (to == address(starter)) starter.start(stock, Currency.wrap(address(this)), amount, 0, from, block.timestamp);
        return super.transferFrom(from, to, amount);
    }
}

/// STOCKSTARTER, from the outside, with no chain: one coin in (the stock, USDG, or a third coin the gate routes), and the
/// stock's Mandate pool is open at Chainlink's price with its first deposit for the holder and the rest back. Never an
/// open and empty pool, never a coin or an approval left in the starter, and every refusal is refused whole: the holder
/// keeps everything and no pool is open. The fork suite (test/fork/StockStarter.fork.t.sol) runs the same against
/// Robinhood Chain's live hook and gate; this one runs everywhere, so coverage counts it.
contract StockStarterTest is Fixture {
    using PoolIdLibrary for PoolKey;

    StockGate gate;
    StockStarter starter;
    PoolModifyLiquidityTest liq;
    address safe = makeAddr("safe");
    address holder = makeAddr("holder");

    MockERC20 usdg;
    MockStock lo; // below USDG: the stock is currency0 of its pool
    MockStock hi; // above USDG: the stock is currency1
    MockStock tsla; // a third coin, routed to each stock and to USDG
    MockFeed fLo;
    MockFeed fUsdg;
    PoolKey pLo; // hookless LOW/USDG, the routes' pool
    PoolKey pHi; // hookless HIGH/USDG

    function setUp() public override {
        super.setUp();
        gate = new StockGate(safe, 0, new StockDoor(hook), 3600, 2500, 200);
        sources.approve(address(gate));
        liq = new PoolModifyLiquidityTest(manager);
        usdg = new MockERC20("Global Dollar", "USDG", 6);
        lo = _stockAt(address(0x10000), "Low", "LOW");
        hi = _stockAt(address(uint160(type(uint160).max - 99)), "High", "HIGH");
        tsla = new MockStock("Tesla", "TSLA");
        fLo = _list(c(lo), 180e8, 4 hours);
        _list(c(hi), 400e8, 4 hours);
        _list(c(tsla), 250e8, 4 hours);
        fUsdg = _list(c(usdg), 1e8, 0);

        // the routes: hookless pools at Chainlink's price, deep; each stock both ways with USDG, the third coin to all three
        pLo = _seeded(c(lo), c(usdg));
        pHi = _seeded(c(hi), c(usdg));
        PoolKey memory pTsla = _seeded(c(tsla), c(usdg));
        _route(c(lo), pLo);
        _route(c(usdg), pLo);
        _route(c(hi), pHi);
        _route(c(usdg), pHi);
        _route(c(tsla), pTsla);
        _route2(c(tsla), pTsla, pLo);
        _route2(c(tsla), pTsla, pHi);

        starter = new StockStarter(hook, gate, c(usdg), 0, new address[](0), new uint16[](0));
        _fundHolder(address(starter));
    }

    // ---- the set-up ----

    function c(MockERC20 t) internal pure returns (Currency) {
        return Currency.wrap(address(t));
    }

    function _stockAt(address where, string memory name, string memory symbol) internal returns (MockStock s) {
        deployCodeTo("StockMocks.sol:MockStock", abi.encode(name, symbol), where);
        s = MockStock(where);
    }

    function _list(Currency coin, int256 answer, uint256 maxPrint) internal returns (MockFeed f) {
        f = new MockFeed();
        f.set(answer, NOW);
        vm.prank(safe);
        gate.addCoin(coin, IChainlinkFeed(address(f)), maxPrint);
    }

    function _seeded(Currency a, Currency b) internal returns (PoolKey memory k) {
        (Currency c0, Currency c1) = a < b ? (a, b) : (b, a);
        k = PoolKey(c0, c1, FEE, SPACING, IHooks(address(0)));
        MockERC20[2] memory both = [MockERC20(Currency.unwrap(c0)), MockERC20(Currency.unwrap(c1))];
        for (uint256 i; i < 2; ++i) {
            both[i].mint(address(this), 1e36);
            both[i].approve(address(liq), type(uint256).max);
        }
        (uint160 sqrtPriceX96,) = gate.price(c0, c1);
        manager.initialize(k, sqrtPriceX96);
        liq.modifyLiquidity(
            k,
            ModifyLiquidityParams({
                tickLower: TickMath.minUsableTick(SPACING),
                tickUpper: TickMath.maxUsableTick(SPACING),
                liquidityDelta: 1e22,
                salt: bytes32(0)
            }),
            ""
        );
    }

    function _route(Currency tokenIn, PoolKey memory k) internal {
        PoolKey[] memory hops = new PoolKey[](1);
        hops[0] = k;
        vm.prank(safe);
        gate.addRoute(tokenIn, hops);
    }

    function _route2(Currency tokenIn, PoolKey memory k1, PoolKey memory k2) internal {
        PoolKey[] memory hops = new PoolKey[](2);
        (hops[0], hops[1]) = (k1, k2);
        vm.prank(safe);
        gate.addRoute(tokenIn, hops);
    }

    function _fundHolder(address spender) internal {
        MockERC20[4] memory all = [MockERC20(lo), MockERC20(hi), MockERC20(tsla), usdg];
        for (uint256 i; i < 4; ++i) {
            all[i].mint(holder, address(all[i]) == address(usdg) ? 1e24 : 1e30);
            vm.prank(holder);
            all[i].approve(spender, type(uint256).max);
        }
    }

    function _give(MockERC20 t, uint256 amount) internal {
        t.mint(holder, amount);
        vm.prank(holder);
        t.approve(address(starter), type(uint256).max);
    }

    // ---- what a start must leave true ----

    /// Dollars (18 decimals) of `amount` of `coin` at its feed's price.
    function _usd(Currency coin, uint256 amount) internal view returns (uint256) {
        (IChainlinkFeed feed,,,,,) = gate.coins(coin);
        (, int256 answer,,,) = feed.latestRoundData();
        uint256 dec = uint256(MockERC20(Currency.unwrap(coin)).decimals()) + feed.decimals();
        return FullMath.mulDiv(amount, uint256(answer) * 1e18, 10 ** dec);
    }

    /// What the holder holds of the start's coins, in dollars.
    function _holderUsd(MockERC20 stock, MockERC20 tokenIn) internal view returns (uint256 v) {
        v = _usd(c(stock), stock.balanceOf(holder)) + _usd(c(usdg), usdg.balanceOf(holder));
        if (address(tokenIn) != address(stock) && address(tokenIn) != address(usdg)) {
            v += _usd(c(tokenIn), tokenIn.balanceOf(holder));
        }
    }

    /// What an exit of the holder's shares pays, in dollars: the exit is made and undone.
    function _exitValue(PoolKey memory k, uint256 shares) internal returns (uint256 usd) {
        uint256 snap = vm.snapshotState();
        vm.prank(holder);
        (uint256 a0, uint256 a1) = hook.exit(k, shares, 0, 0, holder, block.timestamp);
        usd = _usd(k.currency0, a0) + _usd(k.currency1, a1);
        vm.revertToState(snap);
    }

    /// One start by the holder, then every check a start must pass.
    function _start(MockERC20 stock, MockERC20 tokenIn, uint256 amountIn) internal returns (PoolId id, uint256 shares) {
        PoolKey memory k = starter.keyOf(c(stock));
        uint256 valueBefore = _holderUsd(stock, tokenIn);
        uint256 inBefore = tokenIn.balanceOf(holder);
        vm.recordLogs();
        vm.prank(holder);
        (id, shares) = starter.start(c(stock), c(tokenIn), amountIn, 1, holder, block.timestamp);
        _checkEvent(id, c(stock), c(tokenIn), amountIn, shares);
        _checkPool(k, id, c(stock), shares);
        _nothingStays(stock);
        _nothingStays(usdg);
        _nothingStays(tokenIn);
        assertLe(inBefore - tokenIn.balanceOf(holder), amountIn, "took more than amountIn");
        _checkWorth(k, shares, valueBefore - _holderUsd(stock, tokenIn), _usd(c(tokenIn), amountIn));
    }

    function _checkEvent(PoolId id, Currency stock, Currency tokenIn, uint256 amountIn, uint256 shares) internal view {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 seen;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(starter) || logs[i].topics[0] != StockStarter.Started.selector) continue;
            seen++;
            assertEq(logs[i].topics[1], PoolId.unwrap(id), "Started: the pool");
            assertEq(logs[i].topics[2], bytes32(uint256(uint160(holder))), "Started: the holder");
            assertEq(logs[i].data, abi.encode(stock, tokenIn, amountIn, shares), "Started: the coins and amounts");
        }
        assertEq(seen, 1, "one Started per start");
    }

    /// The pool is the stock against USDG, opened under the starter with its settings, at Chainlink's price, in the kit's
    /// range around it, and NOT empty: the holder's shares and the 1,000 the hook locks.
    function _checkPool(PoolKey memory k, PoolId id, Currency stock, uint256 shares) internal view {
        assertEq(PoolId.unwrap(id), PoolId.unwrap(k.toId()), "the pool is keyOf(stock)");
        assertEq(k.fee, LPFeeLibrary.DYNAMIC_FEE_FLAG, "a changing fee");
        assertEq(k.tickSpacing, starter.SPACING(), "the kit's spacing");
        assertEq(address(k.hooks), address(hook), "Mandate's pool");
        assertTrue(k.currency0 < k.currency1, "sorted");
        assertTrue(k.currency0 == stock || k.currency1 == stock, "the stock");
        assertTrue(k.currency0 == c(usdg) || k.currency1 == c(usdg), "against USDG");
        Store.Settings memory got = hook.settingsOf(id);
        assertEq(keccak256(abi.encode(got)), keccak256(abi.encode(starter.settings())), "the starter's settings");
        assertEq(got.curator, address(starter), "the starter is the curator");
        assertEq(got.feeCapBps, 0, "and takes no curator's fee");
        assertEq(got.source, address(gate), "priced by the gate");
        uint256 sid = uint256(PoolId.unwrap(id));
        assertGt(shares, 0);
        assertEq(hook.totalSupply(sid), shares + 1000, "open and not empty");
        assertEq(hook.balanceOf(holder, sid), shares, "the holder's shares");
        (uint160 ref,) = gate.price(k.currency0, k.currency1);
        (uint160 sqrtP,,,) = StateLibrary.getSlot0(manager, id);
        int24 refTick = TickMath.getTickAtSqrtPrice(ref);
        assertApproxEqAbs(int256(TickMath.getTickAtSqrtPrice(sqrtP)), int256(refTick), 1, "at Chainlink's price");
        Store.Book memory b = hook.bookOf(id);
        assertEq(int256(b.upper) - b.lower, int256(starter.WIDTH()), "the kit's width");
        assertLe(b.lower, refTick, "Chainlink's price is in the range");
        assertGt(b.upper, refTick, "Chainlink's price is in the range");
    }

    /// Nothing of a start stays in the starter: no coin, no approval to the gate or the hook.
    function _nothingStays(MockERC20 t) internal view {
        assertEq(t.balanceOf(address(starter)), 0, "a coin stayed in the starter");
        assertEq(t.allowance(address(starter), address(gate)), 0, "an approval to the gate stayed open");
        assertEq(t.allowance(address(starter), address(hook)), 0, "an approval to the hook stayed open");
    }

    /// What went in, net of what came back, is in the pool: an exit pays at least 98% of it at Chainlink's prices (the
    /// route's fee and the hook's rounding) and never more; what came back is at most 3% of what was brought.
    function _checkWorth(PoolKey memory k, uint256 shares, uint256 netIn, uint256 brought) internal {
        uint256 out = _exitValue(k, shares);
        assertGe(out, netIn * 98 / 100, "the deposit's worth");
        assertLe(out, netIn, "an exit paid more than went in");
        assertLe(brought - netIn, brought * 3 / 100, "most of what was brought went into the pool");
    }

    /// A refused start takes nothing, opens nothing and leaves nothing in the starter.
    function _refused(MockERC20 stock, MockERC20 tokenIn, uint256 amountIn, uint256 minShares, uint256 deadline, bytes4 why)
        internal
    {
        uint256 had = tokenIn.balanceOf(holder);
        vm.prank(holder);
        vm.expectRevert(why);
        starter.start(c(stock), c(tokenIn), amountIn, minShares, holder, deadline);
        assertEq(tokenIn.balanceOf(holder), had, "a refused start took something");
        _nothingStays(tokenIn);
        if (address(stock) != address(usdg)) {
            assertEq(hook.settingsOf(starter.keyOf(c(stock)).toId()).curator, address(0), "a refused start left a pool open");
        }
    }

    // ---- what one start does ----

    function test_start_withTheStockAlone_opensItsPool_atChainlinksPrice_forTheHolder_onEitherSideOfUsdg() public {
        assertTrue(starter.keyOf(c(lo)).currency0 == c(lo), "LOW is currency0 of its pool");
        assertTrue(starter.keyOf(c(hi)).currency1 == c(hi), "HIGH is currency1 of its pool");
        uint256 usdgBefore = usdg.balanceOf(holder);
        uint256 loBefore = lo.balanceOf(holder);
        _start(lo, lo, 2e18);
        // what the deposit did not need came back in both coins
        assertGt(usdg.balanceOf(holder), usdgBefore, "USDG came back");
        assertGt(lo.balanceOf(holder), loBefore - 2e18, "stock came back");
        _start(hi, hi, 1e18);
    }

    function test_start_withUsdgAlone_buysTheStockSide_throughTheGate() public {
        uint256 hiBefore = hi.balanceOf(holder);
        uint256 usdgBefore = usdg.balanceOf(holder);
        _start(hi, usdg, 1000e6);
        assertGt(hi.balanceOf(holder), hiBefore, "the stock the deposit did not need came back");
        assertLt(usdgBefore - usdg.balanceOf(holder), 1000e6, "and some USDG");
        _start(lo, usdg, 500e6);
    }

    function test_start_withAThirdCoin_spendsItWhole_andBuysBothSides() public {
        uint256 had = tsla.balanceOf(holder);
        uint256 loBefore = lo.balanceOf(holder);
        uint256 usdgBefore = usdg.balanceOf(holder);
        _start(lo, tsla, 3e18);
        assertEq(had - tsla.balanceOf(holder), 3e18, "the third coin is spent whole");
        assertGt(lo.balanceOf(holder), loBefore, "what came back is stock, not the third coin");
        assertGt(usdg.balanceOf(holder), usdgBefore, "and USDG");
        _start(hi, tsla, 3e18);
    }

    /// The one-start-at-a-time flag lives in transient storage and a start clears it at its end. A test function is one
    /// transaction, so a second start in it is refused (`Busy`) unless the first cleared the flag.
    function test_twoStarts_inOneTransaction_bothOpen() public {
        _start(lo, lo, 2e18);
        _start(hi, usdg, 500e6);
    }

    /// Coins someone sent the starter before neither pay for a start nor stop one: they stay, unspent.
    function test_coinsSentBefore_neitherPayForNorStopAStart() public {
        vm.startPrank(holder);
        lo.transfer(address(starter), 1e18);
        usdg.transfer(address(starter), 5e6);
        tsla.transfer(address(starter), 7e18);
        (, uint256 shares) = starter.start(c(lo), c(lo), 2e18, 1, holder, block.timestamp);
        assertGt(shares, 0);
        (, shares) = starter.start(c(hi), c(tsla), 3e18, 1, holder, block.timestamp);
        assertGt(shares, 0);
        vm.stopPrank();
        assertEq(lo.balanceOf(address(starter)), 1e18, "the stock gift stays, unspent");
        assertEq(usdg.balanceOf(address(starter)), 5e6, "the USDG gift stays, unspent");
        assertEq(tsla.balanceOf(address(starter)), 7e18, "the third coin's gift stays, unspent");
    }

    /// A starter's swap-fee share lists are every pool's it opens, for ever; the hook checks them at the first start.
    function test_theStartersShareLists_areEveryPoolsItOpens() public {
        address[] memory to = new address[](2);
        (to[0], to[1]) = (makeAddr("pot"), makeAddr("wallet"));
        uint16[] memory bps = new uint16[](2);
        (bps[0], bps[1]) = (6000, 4000);
        StockStarter s2 = new StockStarter(hook, gate, c(usdg), 1000, to, bps);
        (address[] memory gotTo, uint16[] memory gotBps) = s2.lists();
        assertEq(gotTo, to);
        assertEq(gotBps.length, 2);
        assertEq(uint256(gotBps[0]) * 1e5 + gotBps[1], 6000 * 1e5 + 4000);
        assertEq(s2.settings().shareBps, 1000);
        _fundHolder(address(s2));
        vm.prank(holder);
        (PoolId id,) = s2.start(c(lo), c(lo), 2e18, 1, holder, block.timestamp);
        Store.Split memory share = hook.shareOf(id);
        assertEq(share.to, to, "the pool's share list is the starter's");
        assertEq(uint256(share.bps[0]) * 1e5 + share.bps[1], 6000 * 1e5 + 4000);
        assertEq(hook.settingsOf(id).shareBps, 1000);

        // a slice with no list to receive it: the hook refuses the open, and the start is refused whole
        StockStarter bad = new StockStarter(hook, gate, c(usdg), 1000, new address[](0), new uint16[](0));
        _fundHolder(address(bad));
        uint256 had = hi.balanceOf(holder);
        vm.prank(holder);
        vm.expectRevert(IMandate.BadSplit.selector);
        bad.start(c(hi), c(hi), 1e18, 1, holder, block.timestamp);
        assertEq(hi.balanceOf(holder), had);
    }

    // ---- what is refused, whole ----

    function test_refused_theDollarAsTheStock() public {
        vm.expectRevert(StockStarter.SameCoin.selector);
        starter.keyOf(c(usdg));
        _refused(usdg, usdg, 1e6, 1, block.timestamp, StockStarter.SameCoin.selector);
    }

    function test_refused_pastTheDeadline() public {
        _refused(lo, lo, 2e18, 1, block.timestamp - 1, IMandate.Expired.selector);
    }

    function test_refused_nothingIn() public {
        _refused(lo, lo, 0, 1, block.timestamp, StockStarter.NothingIn.selector);
    }

    function test_refused_nativeEth() public {
        vm.prank(holder);
        vm.expectRevert(StockStarter.NativeIn.selector);
        starter.start(c(lo), Currency.wrap(address(0)), 1 ether, 1, holder, block.timestamp);
    }

    function test_refused_aStockTheGateDoesNotPrice() public {
        MockStock aapl = new MockStock("Apple", "AAPL"); // not listed
        _give(aapl, 1e18);
        _refused(aapl, aapl, 1e18, 1, block.timestamp, StockStarter.NoPrice.selector);
    }

    function test_refused_aStockWhoseFeedIsPastTheGatesPrintLimit() public {
        fLo.set(180e8, block.timestamp - 4 hours - 1);
        _refused(lo, lo, 2e18, 1, block.timestamp, StockStarter.NoPrice.selector);
    }

    function test_refused_aStockWhoseOracleIsPaused() public {
        lo.setPaused(true);
        _refused(lo, lo, 2e18, 1, block.timestamp, StockStarter.NoPrice.selector);
    }

    function test_refused_fewerSharesThanAsked() public {
        _refused(lo, lo, 2e18, type(uint256).max, block.timestamp, StockStarter.TooFewShares.selector);
    }

    /// One unit of the stock: its dollar side rounds to nothing, so the coins buy no liquidity at all.
    function test_refused_tooSmall_noLiquidity() public {
        _refused(lo, lo, 1, 1, block.timestamp, StockStarter.TooSmall.selector);
    }

    /// $0.000216 of the stock buys more than a hundred times the locked shares, but holds under the hook's dust floor
    /// (MIN_HOLD, 1,000 units) of USDG.
    function test_refused_tooSmall_underTheHooksDustFloor() public {
        _refused(lo, lo, 1.2e12, 1, block.timestamp, StockStarter.TooSmall.selector);
    }

    function test_refused_aCoinWithNoRoute() public {
        MockStock aapl = new MockStock("Apple", "AAPL");
        _list(c(aapl), 200e8, 4 hours); // listed and priced, routed to nothing
        _give(aapl, 1e18);
        _refused(lo, aapl, 1e18, 1, block.timestamp, StockGate.NoRoute.selector);
    }

    function test_refused_aSecondStartOfTheSameStock_andAKeySomeoneElseOpened() public {
        (PoolId id,) = _start(lo, lo, 2e18);
        uint256 supply = hook.totalSupply(uint256(PoolId.unwrap(id)));
        uint256 had = lo.balanceOf(holder);
        vm.prank(holder);
        vm.expectRevert(IMandate.AlreadyOpen.selector);
        starter.start(c(lo), c(lo), 1e18, 1, holder, block.timestamp);
        assertEq(lo.balanceOf(holder), had, "nothing taken");
        assertEq(hook.totalSupply(uint256(PoolId.unwrap(id))), supply, "nothing added");

        // anyone may open a starter's key first, as its curator: the start then costs the holder only gas
        Store.Settings memory s = starter.settings();
        s.curator = curator;
        PoolKey memory k = starter.keyOf(c(hi)); // read before the prank: the prank is for the next call only
        vm.prank(curator);
        hook.open(k, s, 1200);
        had = hi.balanceOf(holder);
        vm.prank(holder);
        vm.expectRevert(IMandate.AlreadyOpen.selector);
        starter.start(c(hi), c(hi), 1e18, 1, holder, block.timestamp);
        assertEq(hi.balanceOf(holder), had, "nothing taken");
    }

    function test_refused_aCoinThatCallsBackIntoTheStarter() public {
        ReenterCoin rc = new ReenterCoin();
        rc.aim(starter, c(lo));
        _give(rc, 1e18);
        _refused(lo, rc, 1e18, 1, block.timestamp, StockStarter.Busy.selector);
    }

    function test_refused_aCoinThatArrivesShort() public {
        SkimCoin skim = new SkimCoin();
        _give(skim, 1e18);
        _refused(lo, skim, 1e18, 1, block.timestamp, StockStarter.ShortArrival.selector);
    }

    /// A third coin that pays its payer back as it is spent would leave some of itself in the starter: refused.
    function test_refused_aThirdCoinThatLeavesSomeOfItselfBehind() public {
        CashbackCoin cash = new CashbackCoin();
        _list(c(cash), 10e8, 0);
        PoolKey memory p = _seeded(c(cash), c(usdg));
        _route(c(cash), p);
        _route2(c(cash), p, pLo);
        cash.setPayer(address(starter));
        _give(cash, 10e18);
        _refused(lo, cash, 10e18, 1, block.timestamp, StockStarter.ShortArrival.selector);
    }

    /// A stock that pays its payer back when the hook pulls the first deposit would leave some of itself in the starter
    /// after the deposit: refused.
    function test_refused_aStockThatLeavesSomeOfItselfBehind_afterTheDeposit() public {
        CashbackCoin cash = new CashbackCoin();
        _list(c(cash), 10e8, 0);
        _route(c(usdg), _seeded(c(cash), c(usdg)));
        cash.setPayer(address(starter));
        _refused(cash, usdg, 100e6, 1, block.timestamp, StockStarter.ShortArrival.selector);
    }

    // ---- any amount ----

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_anyAmount_startsAPool_orIsRefusedWhole(uint256 amountIn, uint8 pick) public {
        MockStock stock = pick % 2 == 0 ? lo : hi;
        uint256 way = (pick / 2) % 3;
        MockERC20 tokenIn = way == 0 ? MockERC20(stock) : (way == 1 ? usdg : MockERC20(tsla));
        amountIn = bound(amountIn, 1, way == 1 ? 1e15 : 1e24);
        uint256 had = tokenIn.balanceOf(holder);
        vm.prank(holder);
        try starter.start(c(stock), c(tokenIn), amountIn, 1, holder, block.timestamp) returns (PoolId id, uint256 shares) {
            assertEq(hook.balanceOf(holder, uint256(PoolId.unwrap(id))), shares);
            assertEq(hook.totalSupply(uint256(PoolId.unwrap(id))), shares + 1000, "open and not empty");
            assertLe(had - tokenIn.balanceOf(holder), amountIn);
            _nothingStays(stock);
            _nothingStays(usdg);
            _nothingStays(tokenIn);
        } catch (bytes memory why) {
            assertEq(tokenIn.balanceOf(holder), had, "a refused start took something");
            assertEq(hook.settingsOf(starter.keyOf(c(stock)).toId()).curator, address(0), "a refused start left a pool open");
            // an honest amount is refused only as too small, or by the gate's Chainlink floor; and dust of a third coin
            // routed through two pools, where the first pays nothing on to the second and v4 refuses a swap of nothing
            bytes4 sel = bytes4(why);
            assertTrue(
                sel == StockStarter.TooSmall.selector || sel == StockGate.BelowFeed.selector
                    || (way == 2 && sel == IPoolManager.SwapAmountCannotBeZero.selector),
                "an unexpected refusal"
            );
        }
    }
}
