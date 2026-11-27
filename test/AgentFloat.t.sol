// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Fixture} from "./utils/Fixture.sol";
import {VmSafe} from "forge-std/Vm.sol";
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
import {IMandatePlugin} from "../src/libraries/Plugins.sol";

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

/// A coin that keeps 1% of every plain transfer, except the PoolManager's: a route's output reaches StockGate whole,
/// and the owner gets 1% less than the route paid.
contract FeeStock is MockERC20("Fee Stock", "FST", 18) {
    address public immutable pm;

    constructor(address pm_) {
        pm = pm_;
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        if (msg.sender == pm) return super.transfer(to, amount);
        uint256 fee = amount / 100;
        _burn(msg.sender, fee);
        return super.transfer(to, amount - fee);
    }
}

/// A dollar token that is also the agent: while `pay` moves it, it calls `trip` (or `resume`) and keeps the error.
contract TripCash is MockERC20("Trip", "TR", 6) {
    AgentFloat public f;
    uint256 public id;
    address public to;
    bool public armed;
    bool public resumeIt;
    bytes4 public inner;

    function aim(AgentFloat f_, uint256 id_, address to_) external {
        f = f_;
        id = id_;
        to = to_;
    }

    function go(bool resume_) external {
        armed = true;
        resumeIt = resume_;
        inner = 0;
        f.pay(id, to, 1e6, 0);
    }

    function transferFrom(address from, address to_, uint256 amount) public override returns (bool) {
        if (armed) {
            armed = false;
            if (resumeIt) {
                try f.resume(id) {}
                catch (bytes memory r) {
                    inner = bytes4(r);
                }
            } else {
                try f.trip(id) {}
                catch (bytes memory r) {
                    inner = bytes4(r);
                }
            }
        }
        return super.transferFrom(from, to_, amount);
    }
}

/// A pool plug-in that tries to trip a float while the hook is in the middle of an action (a curator's hostile choice).
contract TripsFloat is IMandatePlugin {
    AgentFloat public f;
    uint256 public id;

    function aim(AgentFloat f_, uint256 id_) external {
        f = f_;
        id = id_;
    }

    function onMandate(PoolId, uint8, address, address, uint256) external {
        if (address(f) != address(0)) try f.trip(id) {} catch {}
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

    /// Coins and pools a test brings in beyond USDG, TSLA, NVDA and the Mandate NVDA/USDG pool, so the G14 check covers
    /// every coin and every share the test moves.
    address[] internal _moreCoins;
    uint256[] internal _morePools;

    function _watch(address coin) internal {
        _moreCoins.push(coin);
    }

    function _watchPool(PoolKey memory k) internal {
        _morePools.push(uint256(PoolId.unwrap(k.toId())));
    }

    /// G14, the last line of every test: AgentFloat holds nothing between calls (src/helpers/AgentFloat.sol:21-23, "holds
    /// nothing after a call"; :216, "Nothing is held here"). Neither the float contract nor the agent's key keeps native
    /// ETH, any coin the test moved, any PoolManager claim, or any Mandate pool share, and the float leaves no approval
    /// open to StockGate or StockDoor. `_nothingHeld` covers USDG, TSLA, NVDA and the main pool; this adds the rest.
    function _floatHoldsNothing() internal view {
        _nothingHeld();
        address[2] memory holders = [address(float_), agent];
        for (uint256 i; i < 2; ++i) {
            address h = holders[i];
            assertEq(h.balance, 0, "native ETH stayed");
            assertEq(manager.balanceOf(h, 0), 0, "a native claim stayed");
            assertEq(manager.balanceOf(h, uint256(uint160(address(usdg)))), 0, "a USDG claim stayed");
            assertEq(manager.balanceOf(h, uint256(uint160(address(tsla)))), 0, "a TSLA claim stayed");
            assertEq(manager.balanceOf(h, uint256(uint160(address(nvda)))), 0, "an NVDA claim stayed");
            for (uint256 j; j < _moreCoins.length; ++j) {
                address coin = _moreCoins[j];
                assertEq(MockERC20(coin).balanceOf(h), 0, "another coin stayed");
                assertEq(manager.balanceOf(h, uint256(uint160(coin))), 0, "another coin's claim stayed");
            }
            for (uint256 j; j < _morePools.length; ++j) {
                assertEq(hook.balanceOf(h, _morePools[j]), 0, "another pool's shares stayed");
            }
        }
        for (uint256 j; j < _moreCoins.length; ++j) {
            MockERC20 coin = MockERC20(_moreCoins[j]);
            assertEq(
                coin.allowance(address(float_), address(gate)) + coin.allowance(address(float_), address(door)),
                0,
                "an approval of another coin stayed open"
            );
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

    // ---- pay ----

    function test_pay_movesTheOwnersDollarsToTheAllowedPayee_andTheAgentHoldsNothing() public {
        vm.prank(agent);
        float_.pay(fid, api, 2_500_000, keccak256("GET /v1/quote"));
        assertEq(usdg.balanceOf(api), 2_500_000);
        assertEq(usdg.balanceOf(owner), 10_000e6 - 2_500_000);
        _nothingHeld();
        (uint256 spendLeft,,) = float_.left(fid);
        assertEq(spendLeft, SPEND - 2_500_000);
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
    }

    function test_buy_refusesACoinTheOwnerDidNotAllow() public {
        MockStock amzn = new MockStock("Amazon", "AMZN");
        _watch(address(amzn));
        vm.prank(agent);
        vm.expectRevert(AgentFloat.NotCoin.selector);
        float_.buy(fid, Currency.wrap(address(amzn)), 1_000e6, 0, block.timestamp);
        vm.prank(owner);
        float_.setCoin(fid, c(tsla), false);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.NotCoin.selector);
        float_.buy(fid, c(tsla), 1_000e6, 0, block.timestamp);
        _floatHoldsNothing();
    }

    function test_buy_neverSpendsTheBuffer() public {
        uint256 spendable = 10_000e6 - BUFFER;
        vm.prank(agent);
        vm.expectRevert(AgentFloat.UnderBuffer.selector);
        float_.buy(fid, c(tsla), spendable + 1, 0, block.timestamp);
        _floatHoldsNothing();
    }

    function test_buy_refusesAStalePrice() public {
        // the TSLA feed's last print is older than its 4-hour print limit: the market is closed
        vm.warp(NOW + 5 hours);
        fUsdg.set(1e8, block.timestamp);
        vm.prank(agent);
        vm.expectRevert(StockGate.NoPrice.selector);
        float_.buy(fid, c(tsla), 1_000e6, 0, block.timestamp);
        _floatHoldsNothing();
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
        _floatHoldsNothing();
    }

    function test_buy_refusesATokenThatArrivesShort() public {
        FeeCash fee = new FeeCash();
        _watch(address(fee));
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
        _floatHoldsNothing();
    }

    function test_aSecondCallInsideACall_isRefused() public {
        ReenterCash cash = new ReenterCash();
        _watch(address(cash));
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
        _floatHoldsNothing();
    }

    function test_buy_refusesARouteThatPaysUnderTheSlip() public {
        // the route pool now pays well under Chainlink's TSLA price: someone dumped dollars for TSLA
        _dump(rkey, c(usdg), 2e16);
        vm.prank(agent);
        vm.expectRevert(); // StockGate's own floor or this contract's: either way nothing moves
        float_.buy(fid, c(tsla), 1_000e6, 0, block.timestamp);
        assertEq(usdg.balanceOf(owner), 10_000e6);
        _floatHoldsNothing();
    }

    function test_sell_givesTheOwnerDollars_atChainlinkLessTheSlipAtWorst() public {
        vm.prank(agent);
        uint256 cashOut = float_.sell(fid, c(tsla), 1e18, 0, block.timestamp);
        assertGe(cashOut, 400e6 * 99 / 100);
        assertEq(usdg.balanceOf(owner), 10_000e6 + cashOut);
        assertEq(tsla.balanceOf(owner), 9e18);
        _nothingHeld();
        _floatHoldsNothing();
    }

    function test_trades_countAgainstTheTradeCap() public {
        vm.startPrank(agent);
        float_.buy(fid, c(tsla), 4_000e6, 0, block.timestamp);
        vm.expectRevert(AgentFloat.OverTrade.selector);
        float_.buy(fid, c(tsla), 1_001e6, 0, block.timestamp);
        vm.stopPrank();
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
    }

    function test_leave_refusesAPoolStandingOffChainlink() public {
        vm.prank(agent);
        uint256 shares = float_.joinPool(fid, mkey, 2_000e6, 1, block.timestamp);
        fNvda.set(189e8, block.timestamp);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.Away.selector);
        float_.leavePool(fid, mkey, shares, 0, block.timestamp);
        assertEq(_midShares(owner), shares);
        _floatHoldsNothing();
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
        _floatHoldsNothing();
    }

    function test_leave_refusesLessThanTheAgentsMinimum() public {
        vm.prank(agent);
        uint256 shares = float_.joinPool(fid, mkey, 2_000e6, 1, block.timestamp);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.TooLittle.selector);
        float_.leavePool(fid, mkey, shares, 2_000e6, block.timestamp);
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
    }

    function test_join_neverSpendsTheBuffer() public {
        vm.prank(agent);
        vm.expectRevert(AgentFloat.UnderBuffer.selector);
        float_.joinPool(fid, mkey, 10_000e6 - BUFFER + 1e6, 1, block.timestamp);
        _floatHoldsNothing();
    }

    function test_leave_needsTheOwnersShareApproval() public {
        vm.prank(agent);
        uint256 shares = float_.joinPool(fid, mkey, 2_000e6, 1, block.timestamp);
        vm.prank(owner);
        hook.approve(address(float_), uint256(PoolId.unwrap(mid)), 0);
        vm.prank(agent);
        vm.expectRevert(IMandate.InsufficientAllowance.selector);
        float_.leavePool(fid, mkey, shares, 0, block.timestamp);
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
    }

    /// The agent cannot sell a coin the owner did not allow, nor one the owner stopped.
    function test_sell_refusesACoinTheOwnerDidNotAllow() public {
        MockStock amzn = new MockStock("Amazon", "AMZN");
        _watch(address(amzn));
        vm.prank(agent);
        vm.expectRevert(AgentFloat.NotCoin.selector);
        float_.sell(fid, Currency.wrap(address(amzn)), 1e18, 0, block.timestamp);
        vm.prank(owner);
        float_.setCoin(fid, c(tsla), false);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.NotCoin.selector);
        float_.sell(fid, c(tsla), 1e18, 0, block.timestamp);
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
    }

    function test_buy_overThePerTradeCap_reverts_andAtItPasses() public {
        uint256 id = _float(1_000e6, LOSS, TRADE);
        vm.startPrank(agent);
        vm.expectRevert(AgentFloat.OverTradeMax.selector);
        float_.buy(id, c(tsla), 1_000e6 + 1, 0, block.timestamp);
        float_.buy(id, c(tsla), 1_000e6, 0, block.timestamp);
        vm.stopPrank();
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        // one-sided: the mark rounds down, so the loss is never under the fall worked out here
        assertGe(float_.lossOf(id), putIn - units * 300 / 1e12, "the loss is under the fall");
        assertLe(float_.lossOf(id), putIn - units * 300 / 1e12 + 1e6);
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        // the owner's slice of idle is more than the tolerance below, so a mark that skips idle cannot pass
        uint256 supply = hook.totalSupply(uint256(PoolId.unwrap(mid)));
        assertGt(uint256(b.idle0) * shares / supply, 10, "the owner's idle0 slice is within the tolerance");
        assertGt(uint256(b.idle1) * shares / supply, 10, "the owner's idle1 slice is within the tolerance");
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
        // one-sided: the mark rounds down, never above what the exit pays
        assertLe(worth, paid, "the mark is above what the exit pays");
        assertLe(paid - worth, 10, "the mark is further than 10 units under what the exit pays");
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        _floatHoldsNothing();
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
        // Under `forge coverage` the build is instrumented and not optimised, so its gas is not the contract's (1,114,808 there on
        // 2026-11-27, and script/coverage.sh stopped on this line): the ceiling is checked by `forge test`, where the build is the real one.
        if (!vm.isContext(VmSafe.ForgeContext.Coverage)) assertLt(eight, 1_000_000);
        _floatHoldsNothing();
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
        _floatHoldsNothing();
    }

    // ---- the cold review of the limits (plan 11 G2, 2026-11-24) ----

    /// A float like `_float`, with its own slip (at or over StockGate's 2% band, the gate's own floor is the one that holds).
    function _floatSlip(uint104 tradeMax, uint104 lossCap, uint104 tradeCap, uint16 slip) internal returns (uint256 id) {
        AgentFloat.Terms memory t = _terms();
        t.tradeMax = tradeMax;
        t.lossCap = lossCap;
        t.tradeCap = tradeCap;
        t.slipBps = slip;
        vm.startPrank(owner);
        id = float_.open(t);
        float_.setCoin(id, c(tsla), true);
        float_.setCoin(id, c(nvda), true);
        float_.setPayee(id, api, true);
        vm.stopPrank();
    }

    /// `amount` raw units of an 18-decimal coin at a Chainlink answer of 8 decimals, in 6-decimal dollars, rounded down.
    function _at(uint256 amount, int256 answer) internal pure returns (uint256) {
        return amount * uint256(answer) / 1e20;
    }

    function _stopped(uint256 id) internal view returns (bool stopped) {
        (,, stopped,) = float_.bookOf(id);
    }

    /// D1: a pool plug-in, told by the hook in the middle of leavePool's share move, tries to trip the float while the
    /// owner's shares sit in the float and the leave's dollars are not yet booked. The stop reads only a settled book.
    function test_D1_aPluginInsideALeave_cannotTripTheFloat() public {
        TripsFloat plug = new TripsFloat();
        PoolKey memory pkey = usdgIs0
            ? PoolKey(c(usdg), c(nvda), 500, SPACING, IHooks(address(hook)))
            : PoolKey(c(nvda), c(usdg), 500, SPACING, IHooks(address(hook)));
        Store.Settings memory s = _settings();
        s.source = address(gate);
        s.plugin = address(plug);
        _openPool(pkey, s, 1200);
        _watchPool(pkey);
        vm.prank(alice);
        hook.join(pkey, 1e20, type(uint256).max, type(uint256).max, alice, block.timestamp);
        uint256 id = _float(TRADE, 300e6, TRADE);
        plug.aim(float_, id);
        vm.prank(owner);
        hook.approve(address(float_), uint256(PoolId.unwrap(pkey.toId())), type(uint256).max);
        vm.prank(agent);
        uint256 shares = float_.joinPool(id, pkey, 2_000e6, 1, block.timestamp);
        uint256 before = usdg.balanceOf(owner);
        vm.prank(agent);
        uint256 cashOut = float_.leavePool(id, pkey, shares, 0, block.timestamp);
        assertEq(usdg.balanceOf(owner), before + cashOut);
        assertFalse(_stopped(id), "a plug-in tripped the float inside a leave");
        assertLe(float_.lossOf(id), 300e6);
        _floatHoldsNothing();
    }

    /// D1: trip and resume take the float's lock, so a dollar token that is the agent cannot trip or resume mid-call.
    function test_D1_tripAndResume_refuseACallInsideACall() public {
        TripCash cash = new TripCash();
        _watch(address(cash));
        AgentFloat.Terms memory t = _terms();
        t.agent = address(cash);
        t.cash = Currency.wrap(address(cash));
        cash.mint(owner, 10_000e6);
        vm.startPrank(owner);
        cash.approve(address(float_), type(uint256).max);
        uint256 id = float_.open(t);
        float_.setPayee(id, api, true);
        vm.stopPrank();
        cash.aim(float_, id, api);
        cash.go(false); // trip from inside pay
        assertEq(cash.inner(), AgentFloat.Busy.selector, "trip ran inside a call");
        cash.go(true); // resume from inside pay (the token is not the owner, so only the lock can answer first)
        assertEq(cash.inner(), AgentFloat.Busy.selector, "resume ran inside a call");
        _floatHoldsNothing();
    }

    /// D2: selling the owner's own earlier coins at the gate's floor loses against Chainlink, and the book sees it.
    function test_D2_sellingTheOwnersOwnCoinsAtTheFloor_showsTheLoss() public {
        uint256 id = _floatSlip(TRADE, LOSS, TRADE, 300);
        fTsla.set(406e8, block.timestamp); // the route still pays about $400 less its fee: 98.2% of Chainlink
        uint256 cash0 = usdg.balanceOf(owner);
        vm.prank(agent);
        float_.sell(id, c(tsla), 10e18, 0, block.timestamp); // the owner's 10, none of them the float's
        uint256 back = usdg.balanceOf(owner) - cash0;
        uint256 shortfall = _at(10e18, 406e8) - back;
        assertGt(shortfall, 50e6);
        (uint256 putIn, uint256 tookOut,,) = float_.bookOf(id);
        assertEq(tookOut, 0, "the owner's own coins earned the book credit");
        assertGe(float_.lossOf(id), shortfall, "the owner's own sale hid its loss");
        assertLe(float_.lossOf(id), shortfall + 2);
        assertEq(putIn, float_.lossOf(id));
        _floatHoldsNothing();
    }

    /// D2: leaving the owner's own shares (joined by another float of the same wallet) at the floor shows the loss.
    function test_D2_leavingTheOwnersOwnShares_showsTheLoss() public {
        uint256 other = _float(TRADE, LOSS, TRADE);
        vm.prank(agent);
        uint256 shares = float_.joinPool(other, mkey, 1_000e6, 1, block.timestamp);
        uint256 id = _floatSlip(TRADE, LOSS, TRADE, 300);
        fNvda.set(1816e7, block.timestamp); // the coin part sells at about 98.8% of Chainlink
        vm.prank(agent);
        float_.leavePool(id, mkey, shares, 0, block.timestamp);
        (uint256 putIn, uint256 tookOut,,) = float_.bookOf(id);
        assertEq(tookOut, 0, "the owner's own shares earned the book credit");
        assertGt(float_.lossOf(id), 1e6, "the owner's own leave hid its loss");
        assertEq(putIn, float_.lossOf(id));
        _floatHoldsNothing();
    }

    /// D3: a buy filled under Chainlink cannot carry the loss past the cap in one trade.
    function test_D3_aBuyAtTheFloor_overTheCap_reverts_andUnderItPasses() public {
        fTsla.set(394e8, block.timestamp); // the route sells TSLA at about $400 while Chainlink says $394
        uint256 tight = _floatSlip(TRADE, 10e6, TRADE, 300);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.LossOver.selector);
        float_.buy(tight, c(tsla), 1_000e6, 0, block.timestamp);
        assertEq(usdg.balanceOf(owner), 10_000e6);
        uint256 room = _floatSlip(TRADE, 30e6, TRADE, 300);
        uint256 coin0 = tsla.balanceOf(owner);
        vm.prank(agent);
        float_.buy(room, c(tsla), 1_000e6, 0, block.timestamp);
        uint256 units = tsla.balanceOf(owner) - coin0;
        assertGe(float_.lossOf(room), 1_000e6 - _at(units, 394e8));
        assertGt(float_.lossOf(room), 10e6);
        assertLe(float_.lossOf(room), 30e6);
        _floatHoldsNothing();
    }

    /// D3: a sale and a leave are held the same way: one trade that would end over the cap does not run.
    function test_D3_aSaleAndALeave_thatWouldEndOverTheCap_revert() public {
        uint256 id = _floatSlip(TRADE, 40e6, TRADE, 300);
        fTsla.set(406e8, block.timestamp);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.LossOver.selector); // the owner's 10 TSLA at 98.2% of Chainlink: about $72
        float_.sell(id, c(tsla), 10e18, 0, block.timestamp);
        assertEq(tsla.balanceOf(owner), 10e18);

        uint256 other = _float(TRADE, LOSS, TRADE);
        vm.prank(agent);
        uint256 shares = float_.joinPool(other, mkey, 4_000e6, 1, block.timestamp);
        uint256 leaver = _floatSlip(TRADE, 5e6, TRADE, 300);
        fNvda.set(1816e7, block.timestamp);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.LossOver.selector);
        float_.leavePool(leaver, mkey, shares, 0, block.timestamp);
        assertEq(_midShares(owner), shares);
        _floatHoldsNothing();
    }

    /// D3: a trade's own check adds its shortfall to the loss the guard read before it. A buy whose own shortfall is under
    /// the cap, but over the room the first buy left, does not run; on a fresh float the same buy runs.
    function test_D3_aTradeIsHeldWithTheLossBeforeIt() public {
        fTsla.set(394e8, block.timestamp); // the route sells TSLA at about $400 while Chainlink says $394
        uint104 cap = 30e6;
        uint256 id = _floatSlip(TRADE, cap, TRADE, 300);
        vm.prank(agent);
        float_.buy(id, c(tsla), 1_000e6, 0, block.timestamp);
        uint256 before = float_.lossOf(id);
        assertGt(before, 0);
        assertLt(before, cap);
        // a buy whose own shortfall is about halfway between the room left and the whole cap
        uint256 x = 1_000e6 * ((cap - before + cap) / 2) / before;
        uint256 snap = vm.snapshotState();
        vm.prank(agent);
        vm.expectRevert(AgentFloat.LossOver.selector);
        float_.buy(id, c(tsla), x, 0, block.timestamp);
        vm.revertToState(snap);
        uint256 fresh = _floatSlip(TRADE, cap, TRADE, 300);
        vm.prank(agent);
        float_.buy(fresh, c(tsla), x, 0, block.timestamp);
        assertGt(float_.lossOf(fresh), cap - before, "the probe's own shortfall is not over the room");
        _floatHoldsNothing();
    }

    /// D3: a join is held too: the dollars kept in the pool against the shares' worth at Chainlink.
    function test_D3_aJoinThatWouldEndOverTheCap_reverts() public {
        // the swap part of a one-sided join pays the pool's fee, so the shares are worth a little less than the dollars
        uint256 tight = _floatSlip(TRADE, 1, TRADE, 300);
        uint256 cash0 = usdg.balanceOf(owner);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.LossOver.selector);
        float_.joinPool(tight, mkey, 2_000e6, 1, block.timestamp);
        assertEq(usdg.balanceOf(owner), cash0);
        uint256 room = _floatSlip(TRADE, LOSS, TRADE, 300);
        vm.prank(agent);
        float_.joinPool(room, mkey, 2_000e6, 1, block.timestamp);
        assertGt(float_.lossOf(room), 1, "the join's shortfall is not over the tight cap");
        _floatHoldsNothing();
    }

    /// D3: a sale's worth is rounded up. With the cap one unit under ceil(the true worth) less the dollars back, the sale
    /// of the owner's own coins does not run; a few units more and it runs.
    function test_D3_aSalesWorth_isRoundedUp() public {
        fTsla.set(406e8, block.timestamp);
        uint256 amount = 10e18 - 1; // amount x 406e8 is not a whole number of dollar units
        uint256 snap = vm.snapshotState();
        uint256 probe = _floatSlip(TRADE, LOSS, TRADE, 300);
        uint256 cash0 = usdg.balanceOf(owner);
        vm.prank(agent);
        float_.sell(probe, c(tsla), amount, 0, block.timestamp);
        uint256 back = usdg.balanceOf(owner) - cash0;
        vm.revertToState(snap);
        uint256 ceilTrue = (amount * 406e8 + 1e20 - 1) / 1e20;
        assertGt(ceilTrue, back + 1);
        uint104 cap = uint104(ceilTrue - back - 1);
        snap = vm.snapshotState();
        uint256 id = _floatSlip(TRADE, cap, TRADE, 300);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.LossOver.selector);
        float_.sell(id, c(tsla), amount, 0, block.timestamp);
        vm.revertToState(snap);
        id = _floatSlip(TRADE, cap + 3, TRADE, 300);
        vm.prank(agent);
        float_.sell(id, c(tsla), amount, 0, block.timestamp);
        _floatHoldsNothing();
    }

    /// D3: a leave's worth is rounded up: with the cap at the shortfall against the down-rounded mark (read from the float
    /// that joined the shares, once its owner resumes it), the leave of those shares does not run.
    function test_D3_aLeavesWorth_isRoundedUp() public {
        uint256 other = _float(TRADE, LOSS, TRADE);
        vm.prank(agent);
        uint256 shares = float_.joinPool(other, mkey, 4_000e6, 1, block.timestamp);
        fNvda.set(1816e7, block.timestamp);
        vm.prank(owner);
        float_.resume(other); // the book starts again at what its one position (these shares) is worth, rounded down
        (uint256 worthDown,,,) = float_.bookOf(other);
        uint256 snap = vm.snapshotState();
        uint256 probe = _floatSlip(TRADE, LOSS, TRADE, 300);
        uint256 cash0 = usdg.balanceOf(owner);
        vm.prank(agent);
        float_.leavePool(probe, mkey, shares, 0, block.timestamp);
        uint256 back = usdg.balanceOf(owner) - cash0;
        vm.revertToState(snap);
        assertGt(worthDown, back);
        uint256 id = _floatSlip(TRADE, uint104(worthDown - back), TRADE, 300);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.LossOver.selector);
        float_.leavePool(id, mkey, shares, 0, block.timestamp);
        _floatHoldsNothing();
    }

    /// A join into a pool whose price is older than the pool allows is refused by the float itself, even when the float
    /// holds nothing to mark.
    function test_join_refusesAPriceOlderThanThePoolAllows() public {
        uint256 id = _float(TRADE, LOSS, TRADE);
        vm.warp(NOW + 2 hours);
        fUsdg.set(1e8, block.timestamp);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.NoPrice.selector);
        float_.joinPool(id, mkey, 2_000e6, 1, block.timestamp);
        _floatHoldsNothing();
    }

    /// A pool with no curator fee needs no fresh ratio to be marked, and the hook's exit needs no price: the float's own
    /// age check is what refuses a leave on a price older than the pool allows.
    function test_leave_aPoolWithNoCuratorFee_refusesAPriceOlderThanThePoolAllows() public {
        PoolKey memory pkey = usdgIs0
            ? PoolKey(c(usdg), c(nvda), 500, SPACING, IHooks(address(hook)))
            : PoolKey(c(nvda), c(usdg), 500, SPACING, IHooks(address(hook)));
        Store.Settings memory st = _settings();
        st.source = address(gate);
        st.feeCapBps = 0;
        _openPool(pkey, st, 1200);
        _watchPool(pkey);
        vm.prank(alice);
        hook.join(pkey, 1e20, type(uint256).max, type(uint256).max, alice, block.timestamp);
        uint256 id = _float(TRADE, LOSS, TRADE);
        vm.prank(owner);
        hook.approve(address(float_), uint256(PoolId.unwrap(pkey.toId())), type(uint256).max);
        vm.prank(agent);
        uint256 shares = float_.joinPool(id, pkey, 2_000e6, 1, block.timestamp);
        vm.warp(NOW + 2 hours);
        fUsdg.set(1e8, block.timestamp);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.NoPrice.selector);
        float_.leavePool(id, pkey, shares, 0, block.timestamp);
        _floatHoldsNothing();
    }

    /// D4: a pool position is marked at most at what its exit pays when a curator fee is pending. Fees are collected
    /// while Chainlink is too old for the pool (an exit then skips SETTLE UP), so the pool's ratio stands above its mark.
    function test_D4_aPendingCuratorFee_theMarkIsAtMostWhatTheExitPays() public {
        uint256 id = _float(TRADE, LOSS, TRADE);
        vm.prank(agent);
        uint256 shares = float_.joinPool(id, mkey, 2_000e6, 1, block.timestamp);
        for (uint256 i; i < 10; ++i) {
            _dump(mkey, c(usdg), 20_000e6);
            _dump(mkey, c(nvda), 110e18);
        }
        vm.warp(NOW + 2 hours); // past the pool's one-hour age: alice's exit collects the fees and settles nothing
        vm.prank(alice);
        hook.exit(mkey, 1e15, 0, 0, alice, block.timestamp);
        fUsdg.set(1e8, block.timestamp);
        fTsla.set(400e8, block.timestamp);
        fNvda.set(180e8, block.timestamp);
        _toChainlink(mkey);
        (bool live, uint256 ratio) = hook.ratioOf(mkey);
        assertTrue(live);
        emit log_named_uint("ratio over the high-water mark, 1e18", ratio - hook.bookOf(mid).marks.hwm);
        assertGt(ratio, hook.bookOf(mid).marks.hwm, "no curator fee pending");
        (uint256 putIn, uint256 tookOut,,) = float_.bookOf(id);
        uint256 loss = float_.lossOf(id);
        assertGt(loss, 0);
        uint256 worth = putIn - tookOut - loss;

        uint256 cash0 = usdg.balanceOf(owner);
        uint256 coin0 = nvda.balanceOf(owner);
        vm.prank(owner);
        hook.exit(mkey, shares, 0, 0, owner, block.timestamp);
        uint256 paid = usdg.balanceOf(owner) - cash0 + _at(nvda.balanceOf(owner) - coin0, 180e8);
        assertLe(worth, paid, "the mark is above what the exit pays");
        _floatHoldsNothing();
    }

    /// D5: a coin that takes a fee on its way to the owner is booked at what arrived, not at the route's output.
    function test_D5_aFeeCoin_booksWhatArrived() public {
        FeeStock fs = new FeeStock(address(manager));
        _watch(address(fs));
        MockFeed f = _feed(100e8);
        vm.prank(safe);
        gate.addCoin(c(fs), IChainlinkFeed(address(f)), 0);
        fs.mint(address(this), 1e36);
        fs.approve(address(liq), type(uint256).max);
        PoolKey memory k = _hookless(c(fs));
        _seed(k, 1e22);
        vm.startPrank(safe);
        _route(c(fs), k);
        _route(c(usdg), k);
        vm.stopPrank();
        fs.mint(owner, 1_000e18); // the owner's own, earlier: min(units, balance) cannot catch the fee
        uint256 id = _float(TRADE, LOSS, TRADE);
        vm.prank(owner);
        float_.setCoin(id, c(fs), true);
        uint256 coin0 = fs.balanceOf(owner);
        vm.prank(agent);
        uint256 out = float_.buy(id, c(fs), 1_000e6, 0, block.timestamp);
        uint256 arrived = fs.balanceOf(owner) - coin0;
        assertLt(arrived, out, "the coin took no fee");
        assertEq(float_.unitsOf(id, bytes32(uint256(uint160(address(fs))))), arrived);
        assertGe(float_.lossOf(id), 1_000e6 - _at(arrived, 100e8), "the fee hid in the book");
        _floatHoldsNothing();
    }

    /// D5: a join books the shares that reached the owner (the same as the door's here; the lower of the two counts).
    function test_D5_aJoin_booksTheSharesThatReachedTheOwner() public {
        uint256 id = _float(TRADE, LOSS, TRADE);
        uint256 s0 = _midShares(owner);
        vm.prank(agent);
        uint256 shares = float_.joinPool(id, mkey, 1_000e6, 1, block.timestamp);
        assertEq(float_.unitsOf(id, PoolId.unwrap(mid)), _midShares(owner) - s0);
        assertEq(float_.unitsOf(id, PoolId.unwrap(mid)), shares);
        _floatHoldsNothing();
    }

    /// D6: eight positions the owner moved out of the wallet no longer hold places: a ninth buy passes, and the loss,
    /// which already counted them as gone, does not move.
    function test_D6_eightPositionsMovedOut_aNinthBuyPasses() public {
        uint256 id = _float(20_000e6, LOSS, 20_000e6);
        vm.prank(agent);
        float_.buy(id, c(tsla), 100e6, 0, block.timestamp);
        MockStock[] memory s = new MockStock[](7);
        for (uint256 i; i < 7; ++i) {
            s[i] = _listedStock(i);
            vm.prank(owner);
            float_.setCoin(id, c(s[i]), true);
            vm.prank(agent);
            float_.buy(id, c(s[i]), 100e6, 0, block.timestamp);
        }
        vm.startPrank(owner);
        tsla.transfer(dumper, tsla.balanceOf(owner));
        for (uint256 i; i < 7; ++i) {
            s[i].transfer(dumper, s[i].balanceOf(owner));
        }
        vm.stopPrank();
        uint256 lossBefore = float_.lossOf(id);
        assertGt(lossBefore, 790e6);
        MockStock ninth = _listedStock(7);
        vm.prank(owner);
        float_.setCoin(id, c(ninth), true);
        vm.prank(agent);
        float_.buy(id, c(ninth), 100e6, 0, block.timestamp);
        (,,, uint256 positions) = float_.bookOf(id);
        assertEq(positions, 1);
        assertEq(float_.unitsOf(id, bytes32(uint256(uint160(address(tsla))))), 0);
        assertGe(float_.lossOf(id), lossBefore);
        assertLe(float_.lossOf(id), lossBefore + 1e6);
        _floatHoldsNothing();
    }

    /// A full book drops only the positions the owner holds none of: a coin moved out frees its place and the pool still
    /// held keeps its own; then the pool's shares moved out free the pool's place, its units set to 0.
    function test_D6_aFullBook_prunesOnlyWhatTheOwnerHoldsNoneOf() public {
        uint256 id = _float(20_000e6, LOSS, 20_000e6);
        vm.startPrank(agent);
        float_.joinPool(id, mkey, 100e6, 1, block.timestamp);
        float_.buy(id, c(tsla), 100e6, 0, block.timestamp);
        vm.stopPrank();
        MockStock[] memory s = new MockStock[](8);
        for (uint256 i; i < 8; ++i) {
            s[i] = _listedStock(i);
            vm.prank(owner);
            float_.setCoin(id, c(s[i]), true);
        }
        for (uint256 i; i < 6; ++i) {
            vm.prank(agent);
            float_.buy(id, c(s[i]), 100e6, 0, block.timestamp);
        }
        (,,, uint256 positions) = float_.bookOf(id);
        assertEq(positions, 8);
        vm.startPrank(owner);
        tsla.transfer(dumper, tsla.balanceOf(owner));
        vm.stopPrank();
        vm.prank(agent);
        float_.buy(id, c(s[6]), 100e6, 0, block.timestamp);
        (,,, positions) = float_.bookOf(id);
        assertEq(positions, 8, "a held position was dropped, or none was");
        assertEq(float_.unitsOf(id, bytes32(uint256(uint160(address(tsla))))), 0);
        assertGt(float_.unitsOf(id, PoolId.unwrap(mid)), 0, "the held pool lost its units");
        vm.startPrank(owner);
        hook.transfer(dumper, uint256(PoolId.unwrap(mid)), hook.balanceOf(owner, uint256(PoolId.unwrap(mid))));
        vm.stopPrank();
        vm.prank(agent);
        float_.buy(id, c(s[7]), 100e6, 0, block.timestamp);
        (,,, positions) = float_.bookOf(id);
        assertEq(positions, 8);
        assertEq(float_.unitsOf(id, PoolId.unwrap(mid)), 0, "a pool moved out kept its units");
        _floatHoldsNothing();
    }

    /// The per-trade line on a join and a leave, and at the line on a sale: at it passes, one unit over reverts.
    function test_tradeMax_atAndOverTheLine_onJoinLeaveAndSell() public {
        // a join counts the dollars that stayed in the pool
        uint256 snap = vm.snapshotState();
        uint256 a = _float(TRADE, LOSS, TRADE);
        vm.prank(agent);
        float_.joinPool(a, mkey, 1_000e6, 1, block.timestamp);
        (uint256 kept,,,) = float_.bookOf(a);
        vm.revertToState(snap);
        uint256 over = _float(uint104(kept - 1), LOSS, TRADE);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.OverTradeMax.selector);
        float_.joinPool(over, mkey, 1_000e6, 1, block.timestamp);
        uint256 atLine = _float(uint104(kept), LOSS, TRADE);
        vm.prank(agent);
        uint256 shares = float_.joinPool(atLine, mkey, 1_000e6, 1, block.timestamp);
        (, uint256 tradeLeft,) = float_.left(atLine);
        assertEq(tradeLeft, TRADE - kept);

        // a leave counts the dollars that came out
        snap = vm.snapshotState();
        uint256 m = _float(TRADE, LOSS, TRADE);
        uint256 cash0 = usdg.balanceOf(owner);
        vm.prank(agent);
        float_.leavePool(m, mkey, shares, 0, block.timestamp);
        uint256 out = usdg.balanceOf(owner) - cash0;
        vm.revertToState(snap);
        over = _float(uint104(out - 1), LOSS, TRADE);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.OverTradeMax.selector);
        float_.leavePool(over, mkey, shares, 0, block.timestamp);
        atLine = _float(uint104(out), LOSS, TRADE);
        vm.prank(agent);
        float_.leavePool(atLine, mkey, shares, 0, block.timestamp);
        assertEq(usdg.balanceOf(owner) - cash0, out);

        // a sale counts the dollars that came back
        snap = vm.snapshotState();
        m = _float(TRADE, LOSS, TRADE);
        cash0 = usdg.balanceOf(owner);
        vm.prank(agent);
        float_.sell(m, c(tsla), 2e18, 0, block.timestamp);
        out = usdg.balanceOf(owner) - cash0;
        vm.revertToState(snap);
        over = _float(uint104(out - 1), LOSS, TRADE);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.OverTradeMax.selector);
        float_.sell(over, c(tsla), 2e18, 0, block.timestamp);
        atLine = _float(uint104(out), LOSS, TRADE);
        vm.prank(agent);
        float_.sell(atLine, c(tsla), 2e18, 0, block.timestamp);
        assertEq(usdg.balanceOf(owner) - cash0, out);
        _floatHoldsNothing();
    }

    /// resume restarts the book: what was brought back before counts no more, and a fall of the cap and a dollar from
    /// the restart stops trading.
    function test_resume_resetsWhatWasBroughtBack() public {
        uint256 id = _float(TRADE, 300e6, TRADE);
        vm.startPrank(agent);
        float_.buy(id, c(tsla), 2_000e6, 0, block.timestamp);
        float_.sell(id, c(tsla), 1e18, 0, block.timestamp); // the float's own: the book takes it back
        vm.stopPrank();
        (, uint256 tookOut,,) = float_.bookOf(id);
        assertGt(tookOut, 0);
        _walk(fTsla, 400e8, 300e8);
        vm.prank(dumper);
        float_.trip(id);
        vm.prank(owner);
        float_.resume(id);
        uint256 putIn;
        bool stopped;
        (putIn, tookOut, stopped,) = float_.bookOf(id);
        assertEq(tookOut, 0, "resume kept what was brought back");
        assertFalse(stopped);
        uint256 units = float_.unitsOf(id, bytes32(uint256(uint160(address(tsla)))));
        assertLe(putIn, _at(units, 300e8));
        assertGe(putIn + 2, _at(units, 300e8));
        assertEq(float_.lossOf(id), 0);
        // a price at which the positions are worth the cap and a dollar less than at the restart
        int256 p = int256((putIn - 301e6) * 1e20 / units);
        _walk(fTsla, 300e8, p);
        assertGt(float_.lossOf(id), 300e6);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.LossOver.selector);
        float_.sell(id, c(tsla), 1e17, 0, block.timestamp);
        _floatHoldsNothing();
    }

    /// The line itself: a loss exactly at the cap still trades and cannot be tripped; one unit over cannot trade and
    /// can be tripped.
    function test_lossStop_exactlyAtTheCap_andOneUnitOver() public {
        uint256 snap = vm.snapshotState();
        uint256 id = _float(TRADE, 300e6, TRADE);
        vm.prank(agent);
        float_.buy(id, c(tsla), 2_000e6, 0, block.timestamp);
        _walk(fTsla, 400e8, 300e8);
        uint256 line = float_.lossOf(id);
        vm.revertToState(snap);

        snap = vm.snapshotState();
        id = _float(TRADE, uint104(line), TRADE);
        vm.prank(agent);
        float_.buy(id, c(tsla), 2_000e6, 0, block.timestamp);
        _walk(fTsla, 400e8, 300e8);
        assertEq(float_.lossOf(id), line);
        vm.prank(dumper);
        vm.expectRevert(AgentFloat.NotOver.selector);
        float_.trip(id);
        vm.prank(agent);
        float_.sell(id, c(tsla), 1e17, 0, block.timestamp); // at the line a trade runs (this one sells above Chainlink)
        vm.revertToState(snap);

        id = _float(TRADE, uint104(line - 1), TRADE);
        vm.prank(agent);
        float_.buy(id, c(tsla), 2_000e6, 0, block.timestamp);
        _walk(fTsla, 400e8, 300e8);
        assertEq(float_.lossOf(id), line);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.LossOver.selector);
        float_.sell(id, c(tsla), 1e17, 0, block.timestamp);
        vm.prank(dumper);
        float_.trip(id);
        assertTrue(_stopped(id));
        _floatHoldsNothing();
    }

    /// Paying is not trading: it runs while the loss is over the cap and while the stop is tripped.
    function test_pay_runsOverTheCap_andWhileStopped() public {
        uint256 id = _floatSlip(TRADE, 300e6, TRADE, SLIP);
        vm.prank(agent);
        float_.buy(id, c(tsla), 2_000e6, 0, block.timestamp);
        _walk(fTsla, 400e8, 300e8);
        assertGt(float_.lossOf(id), 300e6);
        vm.prank(agent);
        float_.pay(id, api, 1e6, 0);
        vm.prank(dumper);
        float_.trip(id);
        vm.prank(agent);
        float_.pay(id, api, 2e6, 0);
        assertEq(usdg.balanceOf(api), 3e6);
        _floatHoldsNothing();
    }

    /// After close no trade of any kind runs.
    function test_close_endsEveryTrade() public {
        uint256 id = _float(TRADE, LOSS, TRADE);
        vm.prank(agent);
        uint256 shares = float_.joinPool(id, mkey, 1_000e6, 1, block.timestamp);
        vm.prank(owner);
        float_.close(id);
        vm.startPrank(agent);
        vm.expectRevert(AgentFloat.Over.selector);
        float_.buy(id, c(tsla), 10e6, 0, block.timestamp);
        vm.expectRevert(AgentFloat.Over.selector);
        float_.sell(id, c(tsla), 1e17, 0, block.timestamp);
        vm.expectRevert(AgentFloat.Over.selector);
        float_.joinPool(id, mkey, 10e6, 1, block.timestamp);
        vm.expectRevert(AgentFloat.Over.selector);
        float_.leavePool(id, mkey, shares, 0, block.timestamp);
        vm.stopPrank();
        _floatHoldsNothing();
    }

    /// A held POOL position with no fresh price stops trading: probed with a buy, which never asks the pool's price.
    function test_lossStop_aHeldPoolWithNoFreshPrice_stopsABuy() public {
        uint256 id = _float(TRADE, 300e6, TRADE);
        vm.prank(agent);
        float_.joinPool(id, mkey, 1_000e6, 1, block.timestamp);
        vm.warp(NOW + 5 hours); // NVDA past its four-hour print limit; the dollar and TSLA fresh
        fUsdg.set(1e8, block.timestamp);
        fTsla.set(400e8, block.timestamp);
        vm.prank(agent);
        vm.expectRevert(AgentFloat.NoPrice.selector);
        float_.buy(id, c(tsla), 10e6, 0, block.timestamp);
        _floatHoldsNothing();
    }

    /// A held COIN with no fresh price stops a buy of another coin too (the coin test above probes with a join).
    function test_lossStop_aHeldCoinWithNoFreshPrice_stopsABuy() public {
        uint256 id = _float(TRADE, 300e6, TRADE);
        vm.prank(agent);
        float_.buy(id, c(tsla), 1_000e6, 0, block.timestamp);
        vm.warp(NOW + 5 hours);
        fUsdg.set(1e8, block.timestamp);
        fNvda.set(180e8, block.timestamp);
        vm.prank(agent);
        vm.expectRevert(StockGate.NoPrice.selector);
        float_.buy(id, c(nvda), 10e6, 0, block.timestamp);
        _floatHoldsNothing();
    }

    /// Any buy, any part of it sold back, any move of Chainlink's price up or down: the loss is worked out here, in
    /// integer maths from the feed's answer and the amounts that moved, and a probe trade (one that itself loses nothing
    /// against Chainlink) reverts LossOver exactly when that loss is over the cap.
    /// forge-config: default.fuzz.runs = 10000
    function testFuzz_lossStop_aProbeRevertsIffTheLossWorkedOutHereIsOver(uint256 buyAmt, uint256 sellBps, int256 moveBps)
        public
    {
        buyAmt = bound(buyAmt, 100e6, 4_000e6);
        sellBps = bound(sellBps, 0, 10_000);
        moveBps = bound(moveBps, -5_000, 5_000);
        uint256 id = _float(TRADE, 300e6, 20_000e6);
        uint256 coin0 = tsla.balanceOf(owner);
        vm.prank(agent);
        float_.buy(id, c(tsla), buyAmt, 0, block.timestamp);
        uint256 units = tsla.balanceOf(owner) - coin0;
        uint256 sold = units * sellBps / 10_000;
        uint256 back;
        if (sold != 0) {
            uint256 cash0 = usdg.balanceOf(owner);
            vm.prank(agent);
            float_.sell(id, c(tsla), sold, 0, block.timestamp);
            back = usdg.balanceOf(owner) - cash0;
        }
        int256 p = 400e8 * (10_000 + moveBps) / 10_000;
        _walk(fTsla, 400e8, p);
        uint256 held = _at(units - sold, p);
        uint256 loss = buyAmt > back + held ? buyAmt - back - held : 0;
        // the contract's own figure errs toward a larger loss, by at most the gate's two roundings
        assertGe(float_.lossOf(id), loss);
        assertLe(float_.lossOf(id), loss + 2);
        vm.assume(loss > 300e6 || loss + 2 <= 300e6);
        bool over = loss > 300e6;
        vm.prank(agent);
        if (over) vm.expectRevert(AgentFloat.LossOver.selector);
        // the probe buys after a rise and sells after a fall, so it fills above Chainlink's price
        if (moveBps >= 0) float_.buy(id, c(tsla), 1_000, 0, block.timestamp);
        else float_.sell(id, c(tsla), 1e12, 0, block.timestamp);
        _floatHoldsNothing();
    }

    /// One more listed stock, its own $100 feed, a seeded hookless pool against the dollar and a route each way.
    function _listedStock(uint256 i) internal returns (MockStock s) {
        s = new MockStock(string(abi.encodePacked("Stock ", bytes1(uint8(65 + i)))), "STK");
        _watch(address(s));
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

    // ---- G14: the float holds nothing, whatever the amounts ----

    /// ERC-20, a coin each way: any buy, then any part of what it bought sold back. The dollars and the coin pass through
    /// the float on their way to StockGate and back to the owner; after both, the float and the agent hold nothing.
    function testFuzz_buyThenSellAnyAmount_theFloatHoldsNothing(uint256 cashIn, uint256 sellBps) public {
        cashIn = bound(cashIn, 10e6, 4_000e6);
        sellBps = bound(sellBps, 1, 10_000);
        uint256 id = _float(TRADE, LOSS, 2 * TRADE);
        uint256 cash0 = usdg.balanceOf(owner);
        uint256 coin0 = tsla.balanceOf(owner);
        vm.prank(agent);
        uint256 out = float_.buy(id, c(tsla), cashIn, 0, block.timestamp);
        assertEq(usdg.balanceOf(owner), cash0 - cashIn, "the buy took other than its dollars");
        assertEq(tsla.balanceOf(owner), coin0 + out, "the bought coin did not all reach the owner");
        _floatHoldsNothing();
        uint256 sold = out * sellBps / 10_000;
        cash0 = usdg.balanceOf(owner);
        vm.prank(agent);
        uint256 back = float_.sell(id, c(tsla), sold, 0, block.timestamp);
        assertEq(usdg.balanceOf(owner), cash0 + back, "the sale's dollars did not all reach the owner");
        assertEq(tsla.balanceOf(owner), coin0 + out - sold, "the sale took other than its coin");
        _floatHoldsNothing();
    }

    /// ERC-20 shares and both coins of a pool: any join, then any part of its shares left. A leave is the one call that
    /// brings the owner's shares, the exit's two coins and the coin part's sale through the float itself; after it the
    /// float and the agent hold nothing, and every dollar the leave reports reached the owner.
    function testFuzz_joinThenLeaveAnyAmount_theFloatHoldsNothing(uint256 cashIn, uint256 leaveBps) public {
        cashIn = bound(cashIn, 10e6, 4_000e6);
        leaveBps = bound(leaveBps, 1, 10_000);
        uint256 id = _float(TRADE, LOSS, 2 * TRADE);
        uint256 cash0 = usdg.balanceOf(owner);
        vm.prank(agent);
        uint256 shares = float_.joinPool(id, mkey, cashIn, 1, block.timestamp);
        assertEq(_midShares(owner), shares, "the shares did not all reach the owner");
        assertLe(cash0 - usdg.balanceOf(owner), cashIn, "the join took more than its dollars");
        _floatHoldsNothing();
        uint256 leave = bound(shares * leaveBps / 10_000, 1, shares);
        cash0 = usdg.balanceOf(owner);
        uint256 coinBefore = nvda.balanceOf(owner);
        vm.prank(agent);
        uint256 back = float_.leavePool(id, mkey, leave, 0, block.timestamp);
        assertEq(usdg.balanceOf(owner), cash0 + back, "the leave's dollars did not all reach the owner");
        assertEq(nvda.balanceOf(owner), coinBefore, "the leave paid the owner in the coin");
        assertEq(_midShares(owner), shares - leave, "the leave took other than its shares");
        _floatHoldsNothing();
    }

    /// Native ETH: AgentFloat has no native path. It has no receive or fallback and no payable function, its terms refuse
    /// the native coin as the dollars (src/helpers/AgentFloat.sol:205) and as a coin (:234), and a native pool is refused
    /// (:513). Any amount sent, bare or with a call, bounces, and the float holds no ETH.
    function testFuzz_native_anyAmountSent_isRefused_andTheFloatHoldsNothing(uint256 amount) public {
        amount = bound(amount, 1, 1e24);
        vm.deal(stranger, amount);
        vm.deal(agent, amount);
        vm.prank(stranger);
        (bool ok,) = address(float_).call{value: amount}("");
        assertFalse(ok, "the float took bare ETH");
        vm.prank(agent);
        (ok,) = address(float_).call{value: amount}(abi.encodeCall(AgentFloat.pay, (fid, api, 1e6, bytes32(0))));
        assertFalse(ok, "the float took ETH with a payment");
        vm.prank(agent);
        (ok,) = address(float_).call{value: amount}(
            abi.encodeCall(AgentFloat.buy, (fid, c(tsla), 1_000e6, 0, block.timestamp))
        );
        assertFalse(ok, "the float took ETH with a buy");
        assertEq(stranger.balance, amount, "the bare ETH did not come back");
        vm.deal(agent, 0); // the agent's key was handed ETH only to try sending it; it holds none after the test
        _floatHoldsNothing();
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
