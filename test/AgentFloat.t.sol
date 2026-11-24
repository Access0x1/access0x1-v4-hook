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
import {IMandate} from "../src/interfaces/IMandate.sol";
import {Store} from "../src/libraries/Store.sol";
import {StockDoor} from "../src/helpers/StockDoor.sol";
import {StockGate, IChainlinkFeed} from "../src/helpers/StockGate.sol";
import {AgentFloat} from "../src/helpers/AgentFloat.sol";
import {MockFeed, MockStock} from "./mocks/StockMocks.sol";

/// A dollar token that is also the agent: while it is being moved it calls `pay` again, as the agent.
contract ReenterCash is MockERC20("Reenter", "RE", 6) {
    AgentFloat public f;
    uint256 public id;
    address public to;
    bool public armed;

    function aim(AgentFloat f_, uint256 id_, address to_) external {
        f = f_;
        id = id_;
        to = to_;
    }

    function go() external {
        armed = true;
        f.pay(id, to, 1e6, 0);
    }

    function transferFrom(address from, address to_, uint256 amount) public override returns (bool) {
        if (armed) {
            armed = false;
            f.pay(id, to, 1, 0);
        }
        return super.transferFrom(from, to_, amount);
    }
}

/// A dollar token that keeps 1% of every transfer it is asked to make.
contract FeeCash is MockERC20("Fee", "FEE", 6) {
    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        uint256 fee = amount / 100;
        _burn(from, fee);
        return super.transferFrom(from, to, amount - fee);
    }
}

/// AgentFloat from the outside: an owner gives an AI agent bounded powers over dollars, Robinhood Chain stocks and
/// Mandate stock pools. Must never happen: the agent (or this contract) ends up holding money, a payment reaches a
/// payee the owner did not allow, a period's caps are passed, a trade gives less than Chainlink's price less the owner's
/// slip, a join or leave runs while the pool stands off Chainlink's price, the buffer is spent on stocks, anyone but the
/// agent acts, the agent acts after close or expiry, the owner's own exit depends on this contract.
contract AgentFloatTest is Fixture {
    StockGate gate;
    StockDoor door;
    AgentFloat float_;
    PoolModifyLiquidityTest liq;
    address safe = makeAddr("safe");
    address owner = makeAddr("owner"); // a wallet kept for the float
    address agent = makeAddr("agent");
    address api = makeAddr("api"); // a seller the agent pays per request
    address dumper = makeAddr("dumper");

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
    uint256 fid;

    uint104 constant SPEND = 100e6; // $100 of payments a day
    uint104 constant BURST = 10e6; // $10 a minute, in the burst tests' own float
    uint104 constant TRADE = 5_000e6; // $5,000 of trades a day
    uint128 constant BUFFER = 200e6; // $200 kept in dollars
    uint16 constant SLIP = 100; // 1% off Chainlink at most
    uint104 constant LOSS = 1_000e6; // the shared float stops after a $1,000 trading loss

    function setUp() public override {
        super.setUp();
        door = new StockDoor(hook);
        gate = new StockGate(safe, 0, door, 3600, 2500, 200);
        sources.approve(address(gate));
        liq = new PoolModifyLiquidityTest(manager);
        float_ = new AgentFloat(gate);

        nvda = new MockStock("NVIDIA", "NVDA");
        tsla = new MockStock("Tesla", "TSLA");
        usdg = new MockERC20("Global Dollar", "USDG", 6);
        fNvda = _feed(180e8);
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
        rkey = _hookless(c(tsla));
        nkey = _hookless(c(nvda));
        _seed(rkey, 1e22);
        _seed(nkey, 1e22);
        vm.startPrank(safe);
        _route(c(tsla), rkey);
        _route(c(usdg), rkey); // dollars to TSLA
        _route(c(nvda), nkey);
        vm.stopPrank();

        // the owner's float wallet: $10,000, 10 TSLA, everything approved to the float contract
        usdg.mint(owner, 10_000e6);
        tsla.mint(owner, 10e18);
        vm.startPrank(owner);
        usdg.approve(address(float_), type(uint256).max);
        tsla.approve(address(float_), type(uint256).max);
        nvda.approve(address(float_), type(uint256).max);
        hook.approve(address(float_), uint256(PoolId.unwrap(mid)), type(uint256).max);
        fid = float_.open(_terms());
        float_.setPayee(fid, api, true);
        float_.setCoin(fid, c(tsla), true);
        float_.setCoin(fid, c(nvda), true);
        vm.stopPrank();
    }

    // ---- fixtures ----

    function c(MockERC20 t) internal pure returns (Currency) {
        return Currency.wrap(address(t));
    }

    function _feed(int256 answer) internal returns (MockFeed f) {
        f = new MockFeed();
        f.set(answer, NOW);
    }

    function _terms() internal view returns (AgentFloat.Terms memory) {
        return AgentFloat.Terms({
            agent: agent,
            cash: c(usdg),
            expiry: uint40(NOW + 30 days),
            period: 1 days,
            spendCap: SPEND,
            burstWindow: 1 days, // the shared float: no tighter window, so the period tests see the period alone
            burstCap: SPEND,
            tradeCap: TRADE,
            tradeMax: TRADE, // no tighter per-trade line in the shared float
            lossCap: LOSS,
            buffer: BUFFER,
            slipBps: SLIP,
            anyPayee: false
        });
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

    // ---- pay ----

    function test_pay_movesTheOwnersDollarsToTheAllowedPayee_andTheAgentHoldsNothing() public {
        vm.prank(agent);
        float_.pay(fid, api, 2_500_000, keccak256("GET /v1/quote"));
        assertEq(usdg.balanceOf(api), 2_500_000);
        assertEq(usdg.balanceOf(owner), 10_000e6 - 2_500_000);
        _nothingHeld();
        (uint256 spendLeft,,) = float_.left(fid);
        assertEq(spendLeft, SPEND - 2_500_000);
    }

    function test_pay_refusesAPayeeTheOwnerDidNotName_theAgentItself_andAddressZero() public {
        vm.startPrank(agent);
        vm.expectRevert(AgentFloat.NotPayee.selector);
        float_.pay(fid, stranger, 1e6, 0);
        vm.expectRevert(AgentFloat.NotPayee.selector);
        float_.pay(fid, agent, 1e6, 0);
        vm.expectRevert(AgentFloat.NotPayee.selector);
        float_.pay(fid, address(0), 1e6, 0);
        vm.stopPrank();
        // and the owner cannot name the agent either
        vm.prank(owner);
        vm.expectRevert(AgentFloat.NotPayee.selector);
        float_.setPayee(fid, agent, true);
    }

    function test_pay_anyPayee_stillNeverTheAgent() public {
        AgentFloat.Terms memory t = _terms();
        t.anyPayee = true;
        vm.prank(owner);
        uint256 open2 = float_.open(t);
        vm.startPrank(agent);
        float_.pay(open2, stranger, 1e6, 0);
        assertEq(usdg.balanceOf(stranger), 1e6);
        vm.expectRevert(AgentFloat.NotPayee.selector);
        float_.pay(open2, agent, 1e6, 0);
        vm.stopPrank();
    }

    function test_pay_overThePeriodsCap_reverts_andTheNextPeriodStartsFromZero() public {
        vm.startPrank(agent);
        float_.pay(fid, api, SPEND - 1, 0);
        vm.expectRevert(AgentFloat.OverSpend.selector);
        float_.pay(fid, api, 2, 0);
        float_.pay(fid, api, 1, 0); // exactly the cap
        vm.warp(NOW + 1 days);
        float_.pay(fid, api, SPEND, 0);
        vm.stopPrank();
        assertEq(usdg.balanceOf(api), 2 * uint256(SPEND));
    }

    /// Any order of payments in one period: they pass while the period's sum is at most the cap, and no later.
    function testFuzz_pay_neverPassesTheCapInAPeriod(uint64[6] memory amounts, uint8 days_) public {
        uint256 sum;
        vm.startPrank(agent);
        for (uint256 i; i < amounts.length; ++i) {
            uint256 a = bound(amounts[i], 1, 2 * uint256(SPEND));
            if (sum + a > SPEND) {
                vm.expectRevert(AgentFloat.OverSpend.selector);
                float_.pay(fid, api, a, 0);
            } else {
                float_.pay(fid, api, a, 0);
                sum += a;
            }
        }
        assertEq(usdg.balanceOf(api), sum);
        // a later period has the whole cap again
        vm.warp(NOW + 1 days * (1 + uint256(days_) % 28));
        float_.pay(fid, api, SPEND, 0);
        vm.stopPrank();
        _nothingHeld();
    }

    // ---- who may act, and when ----

    function test_onlyTheAgentActs_notTheOwner_notAStranger() public {
        vm.prank(stranger);
        vm.expectRevert(AgentFloat.NotAgent.selector);
        float_.pay(fid, api, 1e6, 0);
        vm.prank(owner);
        vm.expectRevert(AgentFloat.NotAgent.selector);
        float_.pay(fid, api, 1e6, 0);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.NotAgent.selector);
        float_.pay(fid + 1, api, 1e6, 0); // a float that does not exist
    }

    function test_onlyTheOwnerSetsAndCloses() public {
        vm.startPrank(agent);
        vm.expectRevert(AgentFloat.NotOwner.selector);
        float_.setPayee(fid, stranger, true);
        vm.expectRevert(AgentFloat.NotOwner.selector);
        float_.setCoin(fid, c(usdg), true);
        vm.expectRevert(AgentFloat.NotOwner.selector);
        float_.close(fid);
        vm.stopPrank();
    }

    function test_closeAndExpiry_endTheAgentsPower() public {
        vm.prank(owner);
        float_.close(fid);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.Over.selector);
        float_.pay(fid, api, 1e6, 0);

        vm.prank(owner);
        uint256 open2 = float_.open(_terms());
        vm.prank(owner);
        float_.setPayee(open2, api, true);
        vm.warp(NOW + 30 days + 1);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.Over.selector);
        float_.pay(open2, api, 1e6, 0);
    }

    function test_open_refusesBadTerms() public {
        AgentFloat.Terms memory t = _terms();
        t.agent = owner; // the owner as its own agent
        vm.prank(owner);
        vm.expectRevert(AgentFloat.BadTerms.selector);
        float_.open(t);
        t = _terms();
        t.slipBps = 1_001;
        vm.prank(owner);
        vm.expectRevert(AgentFloat.BadTerms.selector);
        float_.open(t);
        t = _terms();
        t.period = 0;
        vm.prank(owner);
        vm.expectRevert(AgentFloat.BadTerms.selector);
        float_.open(t);
        t = _terms();
        t.expiry = uint40(NOW);
        vm.prank(owner);
        vm.expectRevert(AgentFloat.BadTerms.selector);
        float_.open(t);
        t = _terms();
        t.cash = Currency.wrap(address(0));
        vm.prank(owner);
        vm.expectRevert(AgentFloat.BadTerms.selector);
        float_.open(t);
        t = _terms();
        t.burstWindow = 0;
        vm.prank(owner);
        vm.expectRevert(AgentFloat.BadTerms.selector);
        float_.open(t);
        t = _terms();
        t.burstWindow = 1 days + 1; // longer than the period
        vm.prank(owner);
        vm.expectRevert(AgentFloat.BadTerms.selector);
        float_.open(t);
        t = _terms();
        t.burstCap = 0;
        vm.prank(owner);
        vm.expectRevert(AgentFloat.BadTerms.selector);
        float_.open(t);
        t = _terms();
        t.burstCap = SPEND + 1; // more than the period allows
        vm.prank(owner);
        vm.expectRevert(AgentFloat.BadTerms.selector);
        float_.open(t);
    }

    // ---- the burst window: an agent stuck in a loop ----

    function _burstFloat() internal returns (uint256 id) {
        AgentFloat.Terms memory t = _terms();
        t.burstWindow = 60;
        t.burstCap = BURST;
        vm.startPrank(owner);
        id = float_.open(t);
        float_.setPayee(id, api, true);
        vm.stopPrank();
    }

    function test_pay_aLoopIsStoppedAtTheBurstCap_andTheNextMinuteOpensAgain() public {
        uint256 id = _burstFloat();
        vm.startPrank(agent);
        for (uint256 i; i < 10; ++i) {
            float_.pay(id, api, 1e6, bytes32(i)); // ten $1 calls in the same second
        }
        vm.expectRevert(AgentFloat.OverBurst.selector);
        float_.pay(id, api, 1, 0);
        (uint256 payLeft, uint256 ends) = float_.burstLeft(id);
        assertEq(payLeft, 0);
        assertEq(ends, NOW + 60);
        vm.warp(NOW + 59);
        vm.expectRevert(AgentFloat.OverBurst.selector);
        float_.pay(id, api, 1, 0);
        vm.warp(NOW + 60);
        float_.pay(id, api, BURST, 0);
        vm.stopPrank();
        assertEq(usdg.balanceOf(api), 2 * uint256(BURST));
        (uint256 spendLeft,,) = float_.left(id);
        assertEq(spendLeft, SPEND - 2 * uint256(BURST), "the period counts every payment too");
    }

    /// The period's cap still binds when the windows do not: ten minutes of full bursts reach the day's $100 and stop.
    function test_pay_theBurstNeverLiftsThePeriodsCap() public {
        uint256 id = _burstFloat();
        vm.startPrank(agent);
        for (uint256 m; m < 10; ++m) {
            vm.warp(NOW + m * 60);
            float_.pay(id, api, BURST, 0);
        }
        vm.warp(NOW + 10 * 60);
        (uint256 payLeft,) = float_.burstLeft(id);
        assertEq(payLeft, BURST, "a new window has room");
        vm.expectRevert(AgentFloat.OverSpend.selector);
        float_.pay(id, api, 1, 0);
        vm.stopPrank();
    }

    /// Any payments at any times: no window ever pays more than the burst cap.
    function testFuzz_pay_neverPassesTheBurstCapInAWindow(uint64[8] memory amounts, uint16[8] memory gaps) public {
        uint256 id = _burstFloat();
        uint256 t = NOW;
        uint256 window;
        uint256 inWindow;
        vm.startPrank(agent);
        for (uint256 i; i < 8; ++i) {
            t += uint256(gaps[i]) % 90;
            vm.warp(t);
            uint256 w = (t - NOW) / 60;
            if (w != window) (window, inWindow) = (w, 0);
            uint256 a = bound(amounts[i], 1, 2 * uint256(BURST));
            (uint256 spendLeft,,) = float_.left(id);
            if (a > spendLeft) {
                vm.expectRevert(AgentFloat.OverSpend.selector); // the period is counted first
                float_.pay(id, api, a, 0);
            } else if (inWindow + a > BURST) {
                vm.expectRevert(AgentFloat.OverBurst.selector);
                float_.pay(id, api, a, 0);
            } else {
                float_.pay(id, api, a, 0);
                inWindow += a;
            }
            assertLe(inWindow, BURST);
        }
        vm.stopPrank();
    }

    // ---- buy and sell stocks ----

    function test_buy_givesTheOwnerTheStock_atChainlinkLessTheSlipAtWorst_andNothingStays() public {
        vm.prank(agent);
        uint256 out = float_.buy(fid, c(tsla), 1_000e6, 0, block.timestamp);
        assertEq(tsla.balanceOf(owner), 10e18 + out);
        // $1,000 at $400 is 2.5 TSLA; the slip is 1%
        assertGe(out, 2.5e18 * 99 / 100);
        assertEq(usdg.balanceOf(owner), 9_000e6);
        _nothingHeld();
    }

    function test_buy_refusesACoinTheOwnerDidNotAllow() public {
        MockStock amzn = new MockStock("Amazon", "AMZN");
        vm.prank(agent);
        vm.expectRevert(AgentFloat.NotCoin.selector);
        float_.buy(fid, Currency.wrap(address(amzn)), 1_000e6, 0, block.timestamp);
        vm.prank(owner);
        float_.setCoin(fid, c(tsla), false);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.NotCoin.selector);
        float_.buy(fid, c(tsla), 1_000e6, 0, block.timestamp);
    }

    function test_buy_neverSpendsTheBuffer() public {
        uint256 spendable = 10_000e6 - BUFFER;
        vm.prank(agent);
        vm.expectRevert(AgentFloat.UnderBuffer.selector);
        float_.buy(fid, c(tsla), spendable + 1, 0, block.timestamp);
    }

    function test_buy_refusesAStalePrice() public {
        // the TSLA feed's last print is older than its 4-hour print limit: the market is closed
        vm.warp(NOW + 5 hours);
        fUsdg.set(1e8, block.timestamp);
        vm.prank(agent);
        vm.expectRevert(StockGate.NoPrice.selector);
        float_.buy(fid, c(tsla), 1_000e6, 0, block.timestamp);
    }

    /// Chainlink's TSLA moves 1% while the route's pool stays at $400, so the route pays about 98.7% of Chainlink's
    /// price: inside StockGate's 2% band, outside the owner's 1% slip. The owner's slip is the one that holds.
    function test_buyAndSell_refuseUnderTheOwnersSlip_evenWhereStockGateWouldAccept() public {
        // buying at the pool's ~$400 when Chainlink says $396
        fTsla.set(396e8, block.timestamp);
        vm.startPrank(agent);
        vm.expectRevert(StockGate.TooLittle.selector);
        float_.buy(fid, c(tsla), 1_000e6, 0, block.timestamp);
        // selling at the pool's ~$400 when Chainlink says $404
        fTsla.set(404e8, block.timestamp);
        vm.expectRevert(StockGate.TooLittle.selector);
        float_.sell(fid, c(tsla), 1e18, 0, block.timestamp);
        vm.stopPrank();
        assertEq(usdg.balanceOf(owner), 10_000e6);
        assertEq(tsla.balanceOf(owner), 10e18);
    }

    function test_buy_refusesATokenThatArrivesShort() public {
        FeeCash fee = new FeeCash();
        fee.mint(owner, 10_000e6);
        AgentFloat.Terms memory t = _terms();
        t.cash = Currency.wrap(address(fee));
        vm.startPrank(owner);
        fee.approve(address(float_), type(uint256).max);
        uint256 open2 = float_.open(t);
        float_.setCoin(open2, c(tsla), true);
        vm.stopPrank();
        vm.prank(agent);
        vm.expectRevert(AgentFloat.ShortArrival.selector);
        float_.buy(open2, c(tsla), 1_000e6, 0, block.timestamp);
    }

    function test_aSecondCallInsideACall_isRefused() public {
        ReenterCash cash = new ReenterCash();
        AgentFloat.Terms memory t = _terms();
        t.agent = address(cash); // the token is the agent, so its inner call passes the agent check
        t.cash = Currency.wrap(address(cash));
        cash.mint(owner, 10_000e6);
        vm.startPrank(owner);
        cash.approve(address(float_), type(uint256).max);
        uint256 open2 = float_.open(t);
        float_.setPayee(open2, api, true);
        vm.stopPrank();
        cash.aim(float_, open2, api);
        vm.expectRevert(AgentFloat.Busy.selector);
        cash.go();
    }

    function test_buy_refusesARouteThatPaysUnderTheSlip() public {
        // the route pool now pays well under Chainlink's TSLA price: someone dumped dollars for TSLA
        _dump(rkey, c(usdg), 2e16);
        vm.prank(agent);
        vm.expectRevert(); // StockGate's own floor or this contract's: either way nothing moves
        float_.buy(fid, c(tsla), 1_000e6, 0, block.timestamp);
        assertEq(usdg.balanceOf(owner), 10_000e6);
    }

    function test_sell_givesTheOwnerDollars_atChainlinkLessTheSlipAtWorst() public {
        vm.prank(agent);
        uint256 cashOut = float_.sell(fid, c(tsla), 1e18, 0, block.timestamp);
        assertGe(cashOut, 400e6 * 99 / 100);
        assertEq(usdg.balanceOf(owner), 10_000e6 + cashOut);
        assertEq(tsla.balanceOf(owner), 9e18);
        _nothingHeld();
    }

    function test_trades_countAgainstTheTradeCap() public {
        vm.startPrank(agent);
        float_.buy(fid, c(tsla), 4_000e6, 0, block.timestamp);
        vm.expectRevert(AgentFloat.OverTrade.selector);
        float_.buy(fid, c(tsla), 1_001e6, 0, block.timestamp);
        vm.stopPrank();
    }

    // ---- join and leave a Mandate stock pool ----

    function test_join_givesTheOwnerShares_andLeave_bringsThemBackAsDollars() public {
        vm.prank(agent);
        uint256 shares = float_.joinPool(fid, mkey, 2_000e6, 1, block.timestamp);
        assertGt(shares, 0);
        assertEq(_midShares(owner), shares);
        _nothingHeld();

        uint256 before = usdg.balanceOf(owner);
        vm.prank(agent);
        uint256 cashOut = float_.leavePool(fid, mkey, shares, 0, block.timestamp);
        assertEq(_midShares(owner), 0);
        assertEq(usdg.balanceOf(owner), before + cashOut);
        // in and out again loses at most the slip on the stock part, the pools' fees and rounding: under 3%
        assertGe(cashOut, 2_000e6 * 97 / 100);
        _nothingHeld();
    }

    function test_join_refusesAPoolStandingOffChainlink_eitherWay() public {
        // NVDA's Chainlink price moves 5% up, then 5% down: the pool has not followed
        fNvda.set(189e8, block.timestamp);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.Away.selector);
        float_.joinPool(fid, mkey, 2_000e6, 1, block.timestamp);
        fNvda.set(180e8, block.timestamp);
        fNvda.set(171e8, block.timestamp);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.Away.selector);
        float_.joinPool(fid, mkey, 2_000e6, 1, block.timestamp);
    }

    function test_leave_refusesAPoolStandingOffChainlink() public {
        vm.prank(agent);
        uint256 shares = float_.joinPool(fid, mkey, 2_000e6, 1, block.timestamp);
        fNvda.set(189e8, block.timestamp);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.Away.selector);
        float_.leavePool(fid, mkey, shares, 0, block.timestamp);
        assertEq(_midShares(owner), shares);
    }

    /// Chainlink's NVDA moves up 0.9%: the Mandate pool is still within the 1% slip, but the route sells NVDA for about
    /// 98.8% of Chainlink's price, under the owner's floor and over StockGate's.
    function test_leave_sellsTheCoinsPartAtTheOwnersFloorAtWorst() public {
        vm.prank(agent);
        uint256 shares = float_.joinPool(fid, mkey, 2_000e6, 1, block.timestamp);
        fNvda.set(1816e7, block.timestamp);
        vm.prank(agent);
        vm.expectRevert(StockGate.TooLittle.selector);
        float_.leavePool(fid, mkey, shares, 0, block.timestamp);
    }

    function test_leave_refusesLessThanTheAgentsMinimum() public {
        vm.prank(agent);
        uint256 shares = float_.joinPool(fid, mkey, 2_000e6, 1, block.timestamp);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.TooLittle.selector);
        float_.leavePool(fid, mkey, shares, 2_000e6, block.timestamp);
    }

    /// Two hours after the last prints: StockGate still prices NVDA (its print limit is four hours) but the pool takes a
    /// price only up to one hour old, and so does the float's leave.
    function test_leave_refusesAPriceOlderThanThePoolAllows() public {
        vm.prank(agent);
        uint256 shares = float_.joinPool(fid, mkey, 2_000e6, 1, block.timestamp);
        vm.warp(NOW + 2 hours);
        fUsdg.set(1e8, block.timestamp);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.NoPrice.selector);
        float_.leavePool(fid, mkey, shares, 0, block.timestamp);
    }

    function test_join_refusesAPoolWithoutTheFloatsDollars_orWithACoinNotAllowed() public {
        vm.prank(owner);
        float_.setCoin(fid, c(nvda), false);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.NotCoin.selector);
        float_.joinPool(fid, mkey, 2_000e6, 1, block.timestamp);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.NotCashPool.selector);
        float_.joinPool(fid, nkey, 2_000e6, 1, block.timestamp); // hookless: not a Mandate pool
    }

    function test_join_neverSpendsTheBuffer() public {
        vm.prank(agent);
        vm.expectRevert(AgentFloat.UnderBuffer.selector);
        float_.joinPool(fid, mkey, 10_000e6 - BUFFER + 1e6, 1, block.timestamp);
    }

    function test_leave_needsTheOwnersShareApproval() public {
        vm.prank(agent);
        uint256 shares = float_.joinPool(fid, mkey, 2_000e6, 1, block.timestamp);
        vm.prank(owner);
        hook.approve(address(float_), uint256(PoolId.unwrap(mid)), 0);
        vm.prank(agent);
        vm.expectRevert(IMandate.InsufficientAllowance.selector);
        float_.leavePool(fid, mkey, shares, 0, block.timestamp);
    }

    /// The owner's own way out never goes through the float: with the float closed and the price stale, the owner exits
    /// straight through the hook.
    function test_theOwnersExit_neverDependsOnTheFloat() public {
        vm.prank(agent);
        uint256 shares = float_.joinPool(fid, mkey, 2_000e6, 1, block.timestamp);
        vm.prank(owner);
        float_.close(fid);
        vm.warp(NOW + 2 days); // every feed stale
        vm.prank(owner);
        (uint256 out0, uint256 out1) = hook.exit(mkey, shares, 0, 0, owner, block.timestamp);
        assertGt(out0 + out1, 0);
        assertEq(_midShares(owner), 0);
    }

    // ---- the float rule ----

    function test_plan_bringsBackUnderOneBuffer_putsAwayOverTwo_andRestsBetween() public {
        (uint256 cashNow, uint256 raise, uint256 spare) = float_.plan(fid);
        assertEq(cashNow, 10_000e6);
        assertEq(raise, 0);
        assertEq(spare, 10_000e6 - 300e6); // down to one and a half buffers

        vm.prank(owner);
        usdg.transfer(stranger, 10_000e6 - 150e6); // the owner now has $150, under the $200 buffer
        (cashNow, raise, spare) = float_.plan(fid);
        assertEq(cashNow, 150e6);
        assertEq(raise, 150e6); // up to $300
        assertEq(spare, 0);

        usdg.mint(owner, 200e6); // $350: between one and two buffers
        (, raise, spare) = float_.plan(fid);
        assertEq(raise + spare, 0);
    }

    // ---- edges ----

    /// The owner cannot allow the native coin or the float's own dollars as a coin to trade.
    function test_setCoin_refusesTheNativeCoinAndTheFloatsOwnDollars() public {
        vm.startPrank(owner);
        vm.expectRevert(AgentFloat.NotCoin.selector);
        float_.setCoin(fid, Currency.wrap(address(0)), true);
        vm.expectRevert(AgentFloat.NotCoin.selector);
        float_.setCoin(fid, c(usdg), true);
        vm.stopPrank();
    }

    /// Zero is never a payment, a sale, a buy, a join or a leave.
    function test_zero_isNeverAPaymentABuyASaleOrALeave() public {
        vm.startPrank(agent);
        vm.expectRevert(AgentFloat.NothingIn.selector);
        float_.pay(fid, api, 0, 0);
        vm.expectRevert(AgentFloat.NothingIn.selector);
        float_.buy(fid, c(tsla), 0, 0, block.timestamp);
        vm.expectRevert(AgentFloat.NothingIn.selector);
        float_.sell(fid, c(tsla), 0, 0, block.timestamp);
        vm.expectRevert(AgentFloat.NothingIn.selector);
        float_.leavePool(fid, mkey, 0, 0, block.timestamp);
        vm.expectRevert(AgentFloat.NothingIn.selector);
        float_.joinPool(fid, mkey, 0, 0, block.timestamp);
        vm.stopPrank();
    }

    /// The agent cannot sell a coin the owner did not allow, nor one the owner stopped.
    function test_sell_refusesACoinTheOwnerDidNotAllow() public {
        MockStock amzn = new MockStock("Amazon", "AMZN");
        vm.prank(agent);
        vm.expectRevert(AgentFloat.NotCoin.selector);
        float_.sell(fid, Currency.wrap(address(amzn)), 1e18, 0, block.timestamp);
        vm.prank(owner);
        float_.setCoin(fid, c(tsla), false);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.NotCoin.selector);
        float_.sell(fid, c(tsla), 1e18, 0, block.timestamp);
    }

    /// A pool of the hook with the native coin, or with neither side in the float's dollars, is refused.
    function test_join_refusesANativePool_andAMandatePoolWithoutTheFloatsDollars() public {
        PoolKey memory native = PoolKey(Currency.wrap(address(0)), c(usdg), FEE, SPACING, IHooks(address(hook)));
        vm.prank(agent);
        vm.expectRevert(AgentFloat.NotForNative.selector);
        float_.joinPool(fid, native, 2_000e6, 1, block.timestamp);
        (Currency a, Currency b) = address(nvda) < address(tsla) ? (c(nvda), c(tsla)) : (c(tsla), c(nvda));
        PoolKey memory stocks = PoolKey(a, b, FEE, SPACING, IHooks(address(hook)));
        vm.prank(agent);
        vm.expectRevert(AgentFloat.NotCashPool.selector);
        float_.joinPool(fid, stocks, 2_000e6, 1, block.timestamp);
    }

    /// A pool standing more than twice off Chainlink in the square root (four times in the price) is refused before
    /// any ratio is worked out, in either direction.
    function test_join_refusesAPoolFarOffChainlink_eitherWay() public {
        _walk(fNvda, 180e8, 40e8); // NVDA's Chainlink price falls to $40 from $180: 4.5 times lower
        vm.prank(agent);
        vm.expectRevert(AgentFloat.Away.selector);
        float_.joinPool(fid, mkey, 2_000e6, 1, block.timestamp);
        _walk(fNvda, 40e8, 800e8); // and up to $800: 4.4 times higher than the pool
        vm.prank(agent);
        vm.expectRevert(AgentFloat.Away.selector);
        float_.joinPool(fid, mkey, 2_000e6, 1, block.timestamp);
    }

    /// Moves a feed from `from` to `to` the way StockGate accepts it: steps of at most a fifth, each printed twice, so
    /// no print is more than its jump limit from either of the two before it.
    function _walk(MockFeed f, int256 from, int256 to) internal {
        int256 p = from;
        while (p != to) {
            int256 step = p / 5;
            p = to < p ? (p - step < to ? to : p - step) : (p + step > to ? to : p + step);
            f.set(p, block.timestamp);
            f.set(p, block.timestamp);
        }
    }

    /// An owner whose slip is at or over StockGate's band gets StockGate's own floor: never less than it.
    function test_buy_withASlipOverTheGatesBand_isHeldToTheGatesFloor() public {
        AgentFloat.Terms memory t = _terms();
        t.slipBps = uint16(gate.bandBps()) + 100;
        vm.startPrank(owner);
        uint256 wide = float_.open(t);
        float_.setCoin(wide, c(tsla), true);
        vm.stopPrank();
        uint256 gateFloor = gate.minOut(c(usdg), c(tsla), 1_000e6, gate.SWAP_MAX_AGE());
        vm.prank(agent);
        uint256 out = float_.buy(wide, c(tsla), 1_000e6, 0, block.timestamp);
        assertGe(out, gateFloor);
        _nothingHeld();
    }

    /// The reads: a float's terms and owner as opened, and for a float that does not exist, nothing left to spend, no
    /// burst room and no plan.
    function test_reads_aFloatAsOpened_andNothingForAFloatThatDoesNotExist() public {
        AgentFloat.Float memory f = float_.floatOf(fid);
        assertEq(f.owner, owner);
        assertEq(f.terms.agent, agent);
        assertEq(Currency.unwrap(f.terms.cash), address(usdg));
        assertEq(f.terms.spendCap, SPEND);
        assertEq(f.start, NOW);
        assertFalse(f.closed);
        uint256 none = fid + 1000;
        assertEq(float_.floatOf(none).owner, address(0));
        (uint256 spendLeft, uint256 tradeLeft, uint256 periodEnds) = float_.left(none);
        assertEq(spendLeft + tradeLeft + periodEnds, 0);
        (uint256 payLeft, uint256 windowEnds) = float_.burstLeft(none);
        assertEq(payLeft + windowEnds, 0);
        (uint256 cashNow, uint256 raise, uint256 spare) = float_.plan(none);
        assertEq(cashNow + raise + spare, 0);
    }

    // ---- the per-trade cap and the loss stop (2026-11-24) ----

    /// A second float of the same owner wallet, with its own per-trade cap, loss cap and daily trade cap.
    function _float(uint104 tradeMax, uint104 lossCap, uint104 tradeCap) internal returns (uint256 id) {
        AgentFloat.Terms memory t = _terms();
        t.tradeMax = tradeMax;
        t.lossCap = lossCap;
        t.tradeCap = tradeCap;
        vm.startPrank(owner);
        id = float_.open(t);
        float_.setCoin(id, c(tsla), true);
        float_.setCoin(id, c(nvda), true);
        vm.stopPrank();
    }

    function test_open_refusesAPerTradeCapOverTheDailyCap_orATradingFloatWithoutItsLimits() public {
        AgentFloat.Terms memory t = _terms();
        t.tradeMax = TRADE + 1;
        vm.prank(owner);
        vm.expectRevert(AgentFloat.BadTerms.selector);
        float_.open(t);
        t = _terms();
        t.tradeMax = 0;
        vm.prank(owner);
        vm.expectRevert(AgentFloat.BadTerms.selector);
        float_.open(t);
        t = _terms();
        t.lossCap = 0;
        vm.prank(owner);
        vm.expectRevert(AgentFloat.BadTerms.selector);
        float_.open(t);
    }

    function test_aPayOnlyFloat_needsNoTradeLimits_paysAndNeverTrades() public {
        AgentFloat.Terms memory t = _terms();
        t.tradeCap = 0;
        t.tradeMax = 0;
        t.lossCap = 0;
        vm.startPrank(owner);
        uint256 id = float_.open(t);
        float_.setPayee(id, api, true);
        float_.setCoin(id, c(tsla), true);
        vm.stopPrank();
        vm.startPrank(agent);
        float_.pay(id, api, 1e6, 0);
        vm.expectRevert(AgentFloat.OverTradeMax.selector);
        float_.buy(id, c(tsla), 1e6, 0, block.timestamp);
        vm.stopPrank();
        assertEq(usdg.balanceOf(api), 1e6);
    }

    function test_buy_overThePerTradeCap_reverts_andAtItPasses() public {
        uint256 id = _float(1_000e6, LOSS, TRADE);
        vm.startPrank(agent);
        vm.expectRevert(AgentFloat.OverTradeMax.selector);
        float_.buy(id, c(tsla), 1_000e6 + 1, 0, block.timestamp);
        float_.buy(id, c(tsla), 1_000e6, 0, block.timestamp);
        vm.stopPrank();
    }

    function test_sell_whoseDollarsPassThePerTradeCap_reverts() public {
        uint256 id = _float(1_000e6, LOSS, TRADE);
        vm.startPrank(agent);
        // 3 TSLA at $400 bring about $1,188 back, over the $1,000 line
        vm.expectRevert(AgentFloat.OverTradeMax.selector);
        float_.sell(id, c(tsla), 3e18, 0, block.timestamp);
        float_.sell(id, c(tsla), 2e18, 0, block.timestamp);
        vm.stopPrank();
        _nothingHeld();
    }

    function test_lossStop_aFallOverTheCap_stopsTrading_anyoneTrips_onlyTheOwnerResumes() public {
        uint256 id = _float(TRADE, 300e6, TRADE);
        vm.prank(agent);
        float_.buy(id, c(tsla), 2_000e6, 0, block.timestamp); // about 5 TSLA
        (uint256 putIn,,,) = float_.bookOf(id);
        assertEq(putIn, 10_000e6 - usdg.balanceOf(owner), "the book counts the dollars the buy took");
        uint256 units = float_.unitsOf(id, bytes32(uint256(uint160(address(tsla)))));
        assertLt(float_.lossOf(id), 300e6, "a fresh buy is not a loss");
        vm.prank(dumper);
        vm.expectRevert(AgentFloat.NotOver.selector);
        float_.trip(id);

        _walk(fTsla, 400e8, 300e8); // TSLA falls a quarter, in prints the gate accepts: about $500 lost
        // the loss is what the buy took less its coins at Chainlink's full price (the owner's earlier 10 TSLA count 0)
        assertApproxEqAbs(float_.lossOf(id), putIn - units * 300 / 1e12, 1e6);
        assertGt(float_.lossOf(id), 300e6);
        vm.startPrank(agent);
        vm.expectRevert(AgentFloat.LossOver.selector);
        float_.buy(id, c(tsla), 10e6, 0, block.timestamp);
        vm.expectRevert(AgentFloat.LossOver.selector);
        float_.sell(id, c(tsla), 1e18, 0, block.timestamp);
        vm.expectRevert(AgentFloat.LossOver.selector);
        float_.joinPool(id, mkey, 100e6, 1, block.timestamp);
        // paying is not trading: it stays inside its own caps
        vm.stopPrank();

        vm.prank(dumper); // a stranger, a keeper or the owner's app may make the stop stick
        float_.trip(id);
        (,, bool stopped,) = float_.bookOf(id);
        assertTrue(stopped);
        vm.prank(dumper);
        vm.expectRevert(AgentFloat.Stopped.selector);
        float_.trip(id); // once is enough
        _walk(fTsla, 300e8, 400e8); // the price comes back: the stop stays
        vm.prank(agent);
        vm.expectRevert(AgentFloat.Stopped.selector);
        float_.buy(id, c(tsla), 10e6, 0, block.timestamp);
        vm.prank(dumper);
        vm.expectRevert(AgentFloat.NotOwner.selector);
        float_.resume(id);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.NotOwner.selector);
        float_.resume(id);

        _walk(fTsla, 400e8, 300e8);
        vm.prank(owner);
        float_.resume(id); // the book starts again at what the positions are worth now
        assertEq(float_.lossOf(id), 0);
        _walk(fTsla, 300e8, 240e8); // a fifth more: about $300 from the restart, at the line
        uint256 loss = float_.lossOf(id);
        assertGt(loss, 250e6);
        _walk(fTsla, 240e8, 230e8); // past it
        assertGt(float_.lossOf(id), 300e6);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.LossOver.selector);
        float_.sell(id, c(tsla), 1e18, 0, block.timestamp);
    }

    /// The owner's wallet held 10 TSLA before the float. Selling them must not count as the agent's winnings, or a
    /// later loss would hide behind them.
    function test_lossStop_sellingTheOwnersEarlierCoins_buysNoRoomToLose() public {
        uint256 id = _float(20_000e6, 300e6, 20_000e6);
        vm.startPrank(agent);
        float_.buy(id, c(tsla), 1_000e6, 0, block.timestamp);
        float_.sell(id, c(tsla), tsla.balanceOf(owner), 0, block.timestamp); // its own and the owner's earlier 10
        float_.buy(id, c(tsla), 1_000e6, 0, block.timestamp);
        vm.stopPrank();
        assertLt(float_.lossOf(id), 50e6, "a fresh buy after a sale is not a loss");
        (,,, uint256 positions) = float_.bookOf(id);
        assertEq(positions, 1);
        _walk(fTsla, 400e8, 240e8); // the second buy loses about $400
        assertGt(float_.lossOf(id), 300e6, "the owner's own coins hid the loss");
        vm.prank(agent);
        vm.expectRevert(AgentFloat.LossOver.selector);
        float_.buy(id, c(tsla), 10e6, 0, block.timestamp);
    }

    function test_lossStop_countsAPoolPosition_atChainlinksPrice() public {
        uint256 id = _float(TRADE, 300e6, TRADE);
        uint256 before = usdg.balanceOf(owner);
        vm.prank(agent);
        float_.joinPool(id, mkey, 2_000e6, 1, block.timestamp);
        (uint256 putIn,,,) = float_.bookOf(id);
        assertEq(putIn, before - usdg.balanceOf(owner), "the book counts the dollars that stayed in the pool");
        assertLt(float_.lossOf(id), 100e6, "a fresh join is not a loss");
        _walk(fNvda, 180e8, 90e8); // NVDA halves at Chainlink; the pool's part in NVDA loses with it
        assertGt(float_.lossOf(id), 300e6);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.LossOver.selector);
        float_.buy(id, c(tsla), 10e6, 0, block.timestamp);
    }

    /// Leaving a pool is a trade too: over the cap, and once tripped, the agent cannot take the owner's shares out (the
    /// owner's own exit stays open). The pool is first traded to Chainlink's price, so only the stop can refuse the leave.
    function test_lossStop_overTheCap_andTripped_aLeaveIsRefused() public {
        uint256 id = _float(TRADE, 300e6, TRADE);
        vm.prank(agent);
        uint256 shares = float_.joinPool(id, mkey, 2_000e6, 1, block.timestamp);
        vm.prank(owner);
        hook.approve(address(float_), uint256(PoolId.unwrap(mid)), shares);
        _walk(fNvda, 180e8, 90e8);
        _toChainlink(mkey);
        assertGt(float_.lossOf(id), 300e6);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.LossOver.selector);
        float_.leavePool(id, mkey, shares, 0, block.timestamp);
        vm.prank(dumper);
        float_.trip(id);
        _walk(fNvda, 90e8, 180e8); // the price comes back: the stop stays
        _toChainlink(mkey);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.Stopped.selector);
        float_.leavePool(id, mkey, shares, 0, block.timestamp);
        vm.prank(owner);
        hook.exit(mkey, shares, 0, 0, owner, block.timestamp);
    }

    /// A pool share is marked at what an exit of it pays when the pool stands at Chainlink's price: its slice of the range
    /// AND of idle (the fees the range collected). Fees are earned on both sides and collected into idle; the pool is then
    /// traded to Chainlink's price, and the owner's own exit pays what the book counted.
    function test_lossStop_aPoolShare_isMarkedAtWhatItsExitPays_idleIncluded() public {
        uint256 id = _float(TRADE, 1_000e6, TRADE);
        vm.prank(agent);
        uint256 shares = float_.joinPool(id, mkey, 2_000e6, 1, block.timestamp);
        for (uint256 i; i < 3; ++i) {
            _dump(mkey, c(usdg), 20_000e6);
            _dump(mkey, c(nvda), 110e18);
        }
        _walk(fNvda, 180e8, 175e8); // a small fall, so the book shows a loss and the worth behind it can be read
        _toChainlink(mkey);
        hook.settle(mkey); // collects the range's fees into idle
        Store.Book memory b = hook.bookOf(mid);
        assertGt(b.idle0, 0, "no idle0 to count");
        assertGt(b.idle1, 0, "no idle1 to count");
        (uint256 putIn, uint256 tookOut,,) = float_.bookOf(id);
        uint256 loss = float_.lossOf(id);
        assertGt(loss, 0);
        uint256 worth = putIn - tookOut - loss;

        uint256 cash0 = usdg.balanceOf(owner);
        uint256 coin0 = nvda.balanceOf(owner);
        vm.prank(owner);
        hook.exit(mkey, shares, 0, 0, owner, block.timestamp);
        uint256 coinOut = nvda.balanceOf(owner) - coin0;
        uint256 paid = usdg.balanceOf(owner) - cash0 + _fair(c(nvda), coinOut);
        assertApproxEqAbs(worth, paid, 10, "the mark is not what the exit pays");
    }

    /// `amount` of `coin` in dollars at Chainlink's price: StockGate's floor with its band given back.
    function _fair(Currency coin, uint256 amount) internal view returns (uint256) {
        uint256 gateFloor = gate.minOut(coin, c(usdg), amount, gate.SWAP_MAX_AGE());
        return gateFloor * 10_000 / (10_000 - gate.bandBps());
    }

    /// An arbitrageur trades the pool to Chainlink's price, exactly.
    function _toChainlink(PoolKey memory k) internal {
        (uint160 target,) = gate.price(k.currency0, k.currency1);
        (uint160 spot,,,) = StateLibrary.getSlot0(manager, k.toId());
        if (spot == target) return;
        bool zeroForOne = target < spot;
        MockERC20 tokenIn = MockERC20(Currency.unwrap(zeroForOne ? k.currency0 : k.currency1));
        tokenIn.mint(dumper, 1e30);
        PoolSwapTest swapper = new PoolSwapTest(manager);
        vm.startPrank(dumper);
        tokenIn.approve(address(swapper), 1e30);
        swapper.swap(
            k,
            SwapParams({zeroForOne: zeroForOne, amountSpecified: -1e30, sqrtPriceLimitX96: target}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        vm.stopPrank();
        (spot,,,) = StateLibrary.getSlot0(manager, k.toId());
        assertEq(spot, target, "the pool did not reach Chainlink's price");
    }

    /// The pool's own price, which one swap can move, never enters the book: a swap that pushes the pool off Chainlink
    /// neither trips the stop (anyone may call trip, so a flash swap could) nor hides a loss.
    function test_lossStop_aSwapThatMovesThePool_neitherTripsNorHides() public {
        uint256 id = _float(TRADE, 100e6, TRADE);
        vm.prank(agent);
        float_.joinPool(id, mkey, 2_000e6, 1, block.timestamp);
        uint256 before = float_.lossOf(id);
        (uint160 p0,,,) = StateLibrary.getSlot0(manager, mid);
        _dump(mkey, c(nvda), 200_000e18); // a large sale of NVDA into the pool pushes its price off Chainlink's
        (uint160 p1,,,) = StateLibrary.getSlot0(manager, mid);
        uint256 moved = p1 > p0 ? p1 - p0 : p0 - p1;
        assertGt(moved * 100, uint256(p0), "the pool moved over 1% in the square root");
        assertEq(float_.lossOf(id), before, "the pool's own price entered the book");
        vm.prank(dumper);
        vm.expectRevert(AgentFloat.NotOver.selector);
        float_.trip(id);
    }

    /// Coins the owner moves out of the wallet count as gone: the book errs toward stopping.
    function test_lossStop_coinsTheOwnerMovesOut_countAsGone() public {
        uint256 id = _float(TRADE, 300e6, TRADE);
        vm.prank(agent);
        float_.buy(id, c(tsla), 2_000e6, 0, block.timestamp);
        uint256 all = tsla.balanceOf(owner);
        vm.prank(owner);
        tsla.transfer(dumper, all);
        assertGt(float_.lossOf(id), 1_900e6);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.LossOver.selector);
        float_.buy(id, c(tsla), 10e6, 0, block.timestamp);
    }

    /// A pool left in full frees its place, and shares the owner moves out count as gone.
    function test_lossStop_aPoolLeft_freesItsPlace_andSharesMovedOut_countAsGone() public {
        uint256 id = _float(TRADE, 300e6, TRADE);
        vm.startPrank(agent);
        uint256 shares = float_.joinPool(id, mkey, 1_000e6, 1, block.timestamp);
        (,,, uint256 positions) = float_.bookOf(id);
        assertEq(positions, 1);
        float_.leavePool(id, mkey, shares, 0, block.timestamp);
        (,,, positions) = float_.bookOf(id);
        assertEq(positions, 0, "a pool left in full keeps its place");
        assertEq(float_.unitsOf(id, PoolId.unwrap(mid)), 0);
        shares = float_.joinPool(id, mkey, 1_000e6, 1, block.timestamp);
        vm.stopPrank();
        uint256 held = float_.lossOf(id);
        vm.prank(owner);
        hook.transfer(dumper, uint256(PoolId.unwrap(mid)), shares);
        assertGt(float_.lossOf(id), held + 900e6, "shares the owner moved out still counted");
    }

    /// The owner's own shares in the same pool, joined without the float, hide none of the float's loss.
    function test_lossStop_theOwnersOwnShares_hideNothing() public {
        _mintAll(owner, address(hook));
        vm.prank(owner);
        hook.join(mkey, 1e19, type(uint256).max, type(uint256).max, owner, block.timestamp);
        uint256 id = _float(TRADE, 300e6, TRADE);
        vm.prank(agent);
        float_.joinPool(id, mkey, 2_000e6, 1, block.timestamp);
        _walk(fNvda, 180e8, 90e8);
        assertGt(float_.lossOf(id), 300e6, "the owner's own shares hid the loss");
    }

    function test_lossStop_aHeldCoinWithNoFreshPrice_stopsTrading_butNotPaying() public {
        uint256 id = _float(TRADE, 300e6, TRADE);
        vm.prank(owner);
        float_.setPayee(id, api, true);
        vm.prank(agent);
        float_.buy(id, c(tsla), 1_000e6, 0, block.timestamp);
        vm.warp(NOW + 5 hours); // TSLA's last print is past its 4-hour limit; NVDA and the dollar are fresh
        fUsdg.set(1e8, block.timestamp);
        fNvda.set(180e8, block.timestamp);
        vm.startPrank(agent);
        vm.expectRevert(StockGate.NoPrice.selector);
        float_.joinPool(id, mkey, 100e6, 1, block.timestamp);
        float_.pay(id, api, 1e6, 0);
        vm.stopPrank();
    }

    function test_lossStop_holdsAtMostEightPositions() public {
        uint256 id = _float(20_000e6, LOSS, 20_000e6);
        vm.prank(agent);
        float_.buy(id, c(tsla), 100e6, 0, block.timestamp);
        for (uint256 i; i < 7; ++i) {
            MockStock s = _listedStock(i);
            vm.prank(owner);
            float_.setCoin(id, c(s), true);
            vm.prank(agent);
            float_.buy(id, c(s), 100e6, 0, block.timestamp);
        }
        (,,, uint256 positions) = float_.bookOf(id);
        assertEq(positions, 8);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.TooMany.selector);
        float_.joinPool(id, mkey, 100e6, 1, block.timestamp);
        // selling a position out frees its place
        vm.startPrank(agent);
        float_.sell(id, c(tsla), tsla.balanceOf(owner), 0, block.timestamp);
        float_.joinPool(id, mkey, 100e6, 1, block.timestamp);
        vm.stopPrank();
        (,,, positions) = float_.bookOf(id);
        assertEq(positions, 8);
        _nothingHeld();
    }

    /// The stop marks every position before each trade. With all eight places full (seven coins and a pool) a buy still
    /// costs well under a million gas; both figures are logged (forge test -vv), the ceiling is the check.
    function test_lossStop_eightPositions_aBuyStaysUnderAMillionGas() public {
        uint256 id = _float(20_000e6, LOSS, 20_000e6);
        vm.startPrank(agent);
        float_.buy(id, c(tsla), 100e6, 0, block.timestamp);
        uint256 g = gasleft();
        float_.buy(id, c(tsla), 100e6, 0, block.timestamp);
        uint256 one = g - gasleft();
        vm.stopPrank();
        for (uint256 i; i < 6; ++i) {
            MockStock s = _listedStock(i);
            vm.prank(owner);
            float_.setCoin(id, c(s), true);
            vm.prank(agent);
            float_.buy(id, c(s), 100e6, 0, block.timestamp);
        }
        vm.startPrank(agent);
        float_.joinPool(id, mkey, 100e6, 1, block.timestamp);
        (,,, uint256 positions) = float_.bookOf(id);
        assertEq(positions, 8);
        g = gasleft();
        float_.buy(id, c(tsla), 100e6, 0, block.timestamp);
        uint256 eight = g - gasleft();
        vm.stopPrank();
        emit log_named_uint("buy gas, one position held", one);
        emit log_named_uint("buy gas, eight positions held", eight);
        assertLt(eight, 1_000_000);
    }

    /// Whatever the fall, no trade completes while the loss stands over the cap, and every trade under it does.
    function testFuzz_lossStop_noTradeWhileOverTheCap(uint16 fallBps) public {
        fallBps = uint16(bound(fallBps, 0, 9_000));
        uint256 id = _float(TRADE, 300e6, TRADE);
        vm.prank(agent);
        float_.buy(id, c(tsla), 2_000e6, 0, block.timestamp);
        _walk(fTsla, 400e8, int256(400e8 * uint256(10_000 - fallBps) / 10_000));
        uint256 loss = float_.lossOf(id);
        if (loss > 300e6) vm.expectRevert(AgentFloat.LossOver.selector);
        vm.prank(agent);
        float_.sell(id, c(tsla), 1e17, 0, block.timestamp);
    }

    /// One more listed stock, its own $100 feed, a seeded hookless pool against the dollar and a route each way.
    function _listedStock(uint256 i) internal returns (MockStock s) {
        s = new MockStock(string(abi.encodePacked("Stock ", bytes1(uint8(65 + i)))), "STK");
        MockFeed f = _feed(100e8);
        vm.prank(safe);
        gate.addCoin(c(s), IChainlinkFeed(address(f)), 4 hours);
        s.mint(address(this), 1e36);
        s.approve(address(liq), type(uint256).max);
        PoolKey memory k = _hookless(c(s));
        _seed(k, 1e22);
        vm.startPrank(safe);
        _route(c(s), k);
        _route(c(usdg), k);
        vm.stopPrank();
    }

    // ---- helpers ----

    /// Swap `amountIn` of `tokenIn` into a hookless pool, moving its price.
    function _dump(PoolKey memory k, Currency tokenIn, uint256 amountIn) internal {
        MockERC20(Currency.unwrap(tokenIn)).mint(dumper, amountIn);
        PoolSwapTest swapper = new PoolSwapTest(manager);
        vm.startPrank(dumper);
        MockERC20(Currency.unwrap(tokenIn)).approve(address(swapper), amountIn);
        bool zeroForOne = tokenIn == k.currency0;
        swapper.swap(
            k,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        vm.stopPrank();
    }
}
