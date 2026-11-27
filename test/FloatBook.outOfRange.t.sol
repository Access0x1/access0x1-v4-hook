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
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {Store} from "../src/libraries/Store.sol";
import {StockDoor} from "../src/helpers/StockDoor.sol";
import {StockGate, IChainlinkFeed} from "../src/helpers/StockGate.sol";
import {AgentFloat} from "../src/helpers/AgentFloat.sol";
import {FloatBook} from "../src/helpers/FloatBook.sol";
import {MockFeed, MockStock} from "./mocks/StockMocks.sol";

/// FloatBook's up-rounded worth of a float's pool shares (what `leavePool`'s own loss check reads) when Chainlink's
/// price stands OUTSIDE the Mandate pool's range: below the lower bound the range is all token0, above the upper all
/// token1. Must never happen: the worth the book reports for a leave is less than what an exit of those shares really
/// pays, valued at Chainlink's price; a leave whose dollars back fall short of that worth by more than the loss cap runs.
///
/// The state: Chainlink's NVDA moves 10% in one print, more than the pool's offset limit (120 ticks) and more than half
/// the range's width (1,200 ticks). An arbitrageur trades the Mandate pool's price to Chainlink's in the same block. That
/// swap is the block's first, so the hook tries to re-centre before it, and the try is refused (`PoolPriceOff`): when
/// the swap began, the pool's own price stood further from Chainlink's than the offset limit. The swap then goes on with
/// the old range and carries the price past its bound. Until the next block's first swap, the range stays where it was:
/// a float that leaves in that block meets Chainlink's price outside the range. Every sharp print followed by an arb in
/// its block is this state.
contract FloatBookOutOfRangeTest is Fixture {
    StockGate gate;
    StockDoor door;
    AgentFloat float_;
    PoolModifyLiquidityTest liq;
    address safe = makeAddr("safe");
    address owner = makeAddr("owner"); // a wallet kept for the float
    address agent = makeAddr("agent");
    address arber = makeAddr("arber");

    MockStock nvda;
    MockStock tsla;
    MockERC20 usdg;
    MockFeed fNvda;
    MockFeed fTsla;
    MockFeed fUsdg;

    PoolKey mkey; // the Mandate NVDA/USDG pool
    PoolId mid;
    PoolKey rkey; // hookless TSLA/USDG
    PoolKey nkey; // hookless NVDA/USDG
    bool usdgIs0;
    PoolSwapTest swapper;

    uint104 constant TRADE = 5_000e6;
    uint104 constant LOSS = 1_000e6;
    uint128 constant BUFFER = 200e6;
    int256 constant NVDA0 = 180e8;

    function setUp() public override {
        super.setUp(); // vm.chainId(31337) and the clock, in the Fixture
        door = new StockDoor(hook);
        gate = new StockGate(safe, 0, door, 3600, 2500, 200);
        sources.approve(address(gate));
        liq = new PoolModifyLiquidityTest(manager);
        float_ = new AgentFloat(gate);
        swapper = new PoolSwapTest(manager);

        nvda = new MockStock("NVIDIA", "NVDA");
        tsla = new MockStock("Tesla", "TSLA");
        usdg = new MockERC20("Global Dollar", "USDG", 6);
        fNvda = _feed(NVDA0);
        fTsla = _feed(400e8);
        fUsdg = _feed(1e8);
        vm.startPrank(safe);
        gate.addCoin(c(nvda), IChainlinkFeed(address(fNvda)), 4 hours);
        gate.addCoin(c(tsla), IChainlinkFeed(address(fTsla)), 4 hours);
        gate.addCoin(c(usdg), IChainlinkFeed(address(fUsdg)), 0);
        vm.stopPrank();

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

        _mintAll(address(this), address(liq));
        _mintAll(arber, address(swapper));
        rkey = _hookless(c(tsla));
        nkey = _hookless(c(nvda));
        _seed(rkey, 1e22);
        _seed(nkey, 1e22);
        vm.startPrank(safe);
        _route(c(tsla), rkey);
        _route(c(usdg), rkey);
        _route(c(nvda), nkey);
        vm.stopPrank();

        usdg.mint(owner, 10_000e6);
        vm.startPrank(owner);
        usdg.approve(address(float_), type(uint256).max);
        nvda.approve(address(float_), type(uint256).max);
        hook.approve(address(float_), uint256(PoolId.unwrap(mid)), type(uint256).max);
        vm.stopPrank();
    }

    // ---- the two branches ----

    /// Chainlink's price below the range's lower bound (FloatBook `_amountsUp`, `if (sqrtP <= a)`): the shares are
    /// valued as token0 only.
    function test_chainlinkBelowTheRange_theLeavesWorthIsNotLessThanTheExit() public {
        uint256 shares = _joined();
        Store.Book memory was = hook.bookOf(mid);
        // the pool's tick falls when the price of token1 in token0 falls: NVDA up when USDG is token0, down otherwise
        _move(usdgIs0 ? int256(198e8) : int256(162e8));
        uint160 chain = _chainlink();
        _sameRange(was);
        assertLe(chain, TickMath.getSqrtPriceAtTick(was.lower), "Chainlink is not at or below the lower bound");
        _theLeaveIsHeldToTheWorth(shares);
    }

    /// Chainlink's price above the range's upper bound (FloatBook `_amountsUp`, the last `else`): the shares are
    /// valued as token1 only.
    function test_chainlinkAboveTheRange_theLeavesWorthIsNotLessThanTheExit() public {
        uint256 shares = _joined();
        Store.Book memory was = hook.bookOf(mid);
        _move(usdgIs0 ? int256(162e8) : int256(198e8));
        uint160 chain = _chainlink();
        _sameRange(was);
        assertGe(chain, TickMath.getSqrtPriceAtTick(was.upper), "Chainlink is not at or above the upper bound");
        _theLeaveIsHeldToTheWorth(shares);
    }

    /// A pool calls a price stale sooner than the gate does (the pool's own `maxAge`, one hour here, against the gate's
    /// SWAP_MAX_AGE): in between, the gate still answers a price but the pool has no live ratio, so the curator fee and the
    /// clawback an exit would settle cannot be counted. Must never happen: the float marks or leaves the position on that
    /// ratio. The float's priced actions stop (`NoPrice`), and the owner's own exit stays open.
    function test_aPriceStaleForThePool_isNotMarked_andTheOwnerStillExits() public {
        uint256 shares = _joined();
        vm.warp(NOW + 2 hours); // past the pool's maxAge (3,600 s); fresh for the gate (4 hours a coin, SWAP_MAX_AGE 90,000 s)
        (uint160 sqrtP, uint256 oldest) = gate.price(mkey.currency0, mkey.currency1);
        assertGt(sqrtP, 0, "CONTROL: the gate no longer answers a price");
        assertLe(block.timestamp - oldest, gate.SWAP_MAX_AGE(), "CONTROL: the price is stale for the gate too");
        (bool live,) = hook.ratioOf(mkey);
        assertFalse(live, "CONTROL: the pool still calls its price live");

        vm.expectRevert(FloatBook.NoPrice.selector);
        FloatBook.poolOut(gate, c(usdg), owner, mkey, shares, 0, true);
        vm.expectRevert(FloatBook.NoPrice.selector);
        FloatBook.poolOut(gate, c(usdg), owner, mkey, shares, 0, false);

        uint256 probe = _floatSlip(LOSS, 300);
        vm.prank(agent);
        vm.expectRevert(FloatBook.NoPrice.selector);
        float_.leavePool(probe, mkey, shares, 0, block.timestamp);
        assertEq(_midShares(owner), shares, "the shares moved");

        // exits stay open: the owner leaves the pool directly, and that needs no price
        vm.prank(owner);
        hook.exit(mkey, shares, 0, 0, owner, block.timestamp);
        assertEq(_midShares(owner), 0, "the owner could not leave");
    }

    /// Any move of Chainlink's NVDA, up or down by up to half (bounded as the float's own loss fuzz bounds it), then an
    /// arbitrageur in the same block: below, inside or above the range, the worth the leave reads is never less than
    /// what an exit of the shares really pays at Chainlink's price.
    function testFuzz_anyChainlinkPrice_theLeavesWorthIsNeverLessThanTheExit(int256 moveBps) public {
        moveBps = bound(moveBps, -5_000, 5_000);
        uint256 shares = _joined();
        _move(NVDA0 * (10_000 + moveBps) / 10_000);
        (uint256 worthAll,) = FloatBook.poolOut(gate, c(usdg), owner, mkey, shares, 0, true);
        (uint256 exitTimes1e20,,) = _exitAtChainlink(shares);
        assertGe(worthAll * 1e20, exitTimes1e20, "the book's worth is under what the exit pays");
    }

    // ---- the rule, from the outside ----

    /// The worth FloatBook reports for the shares (rounded up) is at least what the owner's own exit of them pays, valued
    /// at Chainlink's price; and `leavePool`'s own check reads exactly that worth: with the loss cap one dollar unit
    /// under (worth less the dollars the leave brings back) the leave does not run, at the cap it runs.
    function _theLeaveIsHeldToTheWorth(uint256 shares) internal {
        (uint256 worthAll,) = FloatBook.poolOut(gate, c(usdg), owner, mkey, shares, 0, true);
        (uint256 exitTimes1e20,,) = _exitAtChainlink(shares);
        assertGe(worthAll * 1e20, exitTimes1e20, "the book's worth is under what the exit pays");

        uint256 snap = vm.snapshotState();
        uint256 probe = _floatSlip(LOSS, 300);
        uint256 cash0 = usdg.balanceOf(owner);
        vm.prank(agent);
        float_.leavePool(probe, mkey, shares, 0, block.timestamp);
        uint256 back = usdg.balanceOf(owner) - cash0;
        vm.revertToState(snap);
        assertGe(worthAll, back, "a leave brought back more than the book's worth");
        uint256 gap = worthAll - back;
        if (gap >= 2) {
            snap = vm.snapshotState();
            uint256 tight = _floatSlip(uint104(gap - 1), 300);
            vm.prank(agent);
            vm.expectRevert(AgentFloat.LossOver.selector);
            float_.leavePool(tight, mkey, shares, 0, block.timestamp);
            assertEq(_midShares(owner), shares);
            vm.revertToState(snap);
        }
        uint256 atCap = _floatSlip(uint104(gap == 0 ? 1 : gap), 300);
        vm.prank(agent);
        float_.leavePool(atCap, mkey, shares, 0, block.timestamp);
        assertEq(_midShares(owner), 0);
        _nothingHeld();
    }

    /// What the owner's own exit of `shares` pays (run, then undone), at Chainlink's price, times 1e20 so nothing is
    /// rounded: the dollars as they are, the NVDA at the feed's answer (USDG's answer is one dollar).
    function _exitAtChainlink(uint256 shares)
        internal
        returns (uint256 times1e20, uint256 cashPart, uint256 coinPart)
    {
        uint256 snap = vm.snapshotState();
        vm.prank(owner);
        (uint256 out0, uint256 out1) = hook.exit(mkey, shares, 0, 0, owner, block.timestamp);
        vm.revertToState(snap);
        (cashPart, coinPart) = usdgIs0 ? (out0, out1) : (out1, out0);
        (, int256 answer,,,) = fNvda.latestRoundData();
        times1e20 = cashPart * 1e20 + coinPart * uint256(answer);
    }

    // ---- the state ----

    /// The owner's shares, joined by a float of its own before the move.
    function _joined() internal returns (uint256 shares) {
        uint256 other = _floatSlip(LOSS, 300);
        vm.prank(agent);
        shares = float_.joinPool(other, mkey, 4_000e6, 1, block.timestamp);
        assertGt(shares, 0);
    }

    /// Chainlink's NVDA moves to `to`; in the same block an arbitrageur trades both NVDA pools (the Mandate pool and the
    /// route's hookless one) to Chainlink's price.
    function _move(int256 to) internal {
        _walk(fNvda, NVDA0, to);
        _arbitrage(mkey);
        _arbitrage(nkey);
        (uint160 spot,,,) = StateLibrary.getSlot0(manager, mid);
        assertEq(spot, _chainlink(), "the Mandate pool is not at Chainlink's price");
    }

    function _arbitrage(PoolKey memory k) internal {
        (uint160 target,) = gate.price(k.currency0, k.currency1);
        (uint160 spot,,,) = StateLibrary.getSlot0(manager, k.toId());
        if (spot == target) return;
        vm.prank(arber);
        swapper.swap(
            k,
            SwapParams({zeroForOne: target < spot, amountSpecified: -1e30, sqrtPriceLimitX96: target}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    function _chainlink() internal view returns (uint160 sqrtP) {
        (sqrtP,) = gate.price(mkey.currency0, mkey.currency1);
    }

    /// The arb's re-centre was refused: the range is the one the float joined.
    function _sameRange(Store.Book memory was) internal view {
        Store.Book memory nowB = hook.bookOf(mid);
        assertEq(nowB.lower, was.lower, "the range moved");
        assertEq(nowB.upper, was.upper, "the range moved");
    }

    // ---- fixtures, as AgentFloat.t.sol has them ----

    function c(MockERC20 t) internal pure returns (Currency) {
        return Currency.wrap(address(t));
    }

    function _feed(int256 answer) internal returns (MockFeed f) {
        f = new MockFeed();
        f.set(answer, NOW);
    }

    function _floatSlip(uint104 lossCap, uint16 slip) internal returns (uint256 fid) {
        AgentFloat.Terms memory t = AgentFloat.Terms({
            agent: agent,
            cash: c(usdg),
            expiry: uint40(NOW + 30 days),
            period: 1 days,
            spendCap: 100e6,
            burstWindow: 1 days,
            burstCap: 100e6,
            tradeCap: TRADE,
            tradeMax: TRADE,
            lossCap: lossCap,
            buffer: BUFFER,
            slipBps: slip,
            anyPayee: false
        });
        vm.startPrank(owner);
        fid = float_.open(t);
        float_.setCoin(fid, c(nvda), true);
        vm.stopPrank();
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

    function _hookless(Currency stock) internal view returns (PoolKey memory) {
        return Currency.unwrap(stock) < address(usdg)
            ? PoolKey(stock, c(usdg), FEE, SPACING, IHooks(address(0)))
            : PoolKey(c(usdg), stock, FEE, SPACING, IHooks(address(0)));
    }

    function _seed(PoolKey memory k, int256 liquidity) internal {
        (uint160 sqrtPriceX96,) = gate.price(k.currency0, k.currency1);
        manager.initialize(k, sqrtPriceX96);
        liq.modifyLiquidity(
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

    function _route(Currency tokenIn, PoolKey memory k) internal {
        PoolKey[] memory hops = new PoolKey[](1);
        hops[0] = k;
        gate.addRoute(tokenIn, hops);
    }

    function _midShares(address who) internal view returns (uint256) {
        return hook.balanceOf(who, uint256(PoolId.unwrap(mid)));
    }

    /// A feed walks from `from` to `to` in steps of at most a fifth, each printed twice, so no print jumps past
    /// StockGate's jump limit.
    function _walk(MockFeed f, int256 from, int256 to) internal {
        int256 p = from;
        while (p != to) {
            int256 step = p / 5;
            p = to < p ? (p - step < to ? to : p - step) : (p + step > to ? to : p + step);
            f.set(p, block.timestamp);
            f.set(p, block.timestamp);
        }
    }

    /// Nothing stays with the float contract or the agent: no token, no shares, no approval left open.
    function _nothingHeld() internal view {
        address[2] memory holders = [address(float_), agent];
        for (uint256 i; i < 2; ++i) {
            address h = holders[i];
            assertEq(usdg.balanceOf(h) + tsla.balanceOf(h) + nvda.balanceOf(h), 0, "a token stayed");
            assertEq(_midShares(h), 0, "shares stayed");
        }
        address[2] memory spenders = [address(gate), address(door)];
        for (uint256 i; i < 2; ++i) {
            address sp = spenders[i];
            assertEq(
                usdg.allowance(address(float_), sp) + tsla.allowance(address(float_), sp)
                    + nvda.allowance(address(float_), sp),
                0,
                "an approval stayed open"
            );
        }
    }
}
