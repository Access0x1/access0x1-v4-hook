// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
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
