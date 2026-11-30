// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Mandate} from "../../src/Mandate.sol";
import {IMandate} from "../../src/interfaces/IMandate.sol";
import {StockGate, IChainlinkFeed} from "../../src/helpers/StockGate.sol";
import {StockStarter} from "../../src/helpers/StockStarter.sol";
import {RobinhoodStocks} from "../../script/RobinhoodStocks.s.sol";
import {PotLists} from "../../script/utils/PotLists.sol";
import {FreshFeed} from "../../script/utils/FreshFeed.sol";
import {ISafe} from "../../script/utils/SafeOwner.sol";

/// @notice StockStarter on a fork of Robinhood Chain at its head, against the LIVE hook, gate and PoolManager: a holder of
///         ONE stock token starts its Mandate pool in one call (the swap through the gate's pinned route, the open at
///         Chainlink's price, the first deposit for the holder, the rest back), for a stock the gate lists today (NVDA)
///         and for one the Safe's listing batch adds (AAPL); never an open and empty pool, nothing left in the starter.
///         Runs only when ROBINHOOD_RPC is set:
///   ROBINHOOD_RPC=https://rpc.mainnet.chain.robinhood.com forge test --match-path test/fork/StockStarter.fork.t.sol -vv
/// @dev On a weekend the stock feeds have not printed for more than the gate's 12 hours: the FORK ONLY puts a stand-in at
///      each feed's address that answers the feed's last real answer at the fork's clock (script/utils/FreshFeed.sol, as
///      script/robinhood.sh does).
contract StockStarterForkTest is Test {
    using PoolIdLibrary for PoolKey;

    address constant DEPLOYER = 0xA121e1eF31BbF0826aa67dc01e7977e80Af58D73;
    address constant MULTISEND = 0x9641d764fc13c8B624c04430C7356C1C7C8102e2;
    Currency constant USDG = Currency.wrap(0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168);
    Currency constant NVDA = Currency.wrap(0xd0601CE157Db5bdC3162BbaC2a2C8aF5320D9EEC);
    Currency constant AAPL = Currency.wrap(0xaF3D76f1834A1d425780943C99Ea8A608f8a93f9);
    Currency constant ASML_LIKE = Currency.wrap(address(0xBEEF)); // a coin the gate does not list

    bool onFork;
    Mandate hook;
    StockGate gate;
    IPoolManager manager;
    StockStarter starter;
    address holder = makeAddr("holder");

    function setUp() public {
        string memory rpc = vm.envOr("ROBINHOOD_RPC", string(""));
        if (bytes(rpc).length == 0) return;
        vm.createSelectFork(rpc);
        onFork = true;
        string memory rec = vm.readFile(string.concat(vm.projectRoot(), "/deployments/4663.mandate.json"));
        hook = Mandate(vm.parseJsonAddress(rec, ".hook"));
        gate = StockGate(vm.parseJsonAddress(rec, ".gate"));
        manager = hook.poolManager();
        address[] memory owners = new address[](2);
        owners[0] = makeAddr("wallet a");
        owners[1] = makeAddr("wallet b");
        uint256[] memory w = new uint256[](2);
        (w[0], w[1]) = (5000, 5000);
        (address[] memory to, uint16[] memory bps) = PotLists.build(owners, w, vm.parseJsonAddress(rec, ".pot"));
        starter = new StockStarter(hook, gate, USDG, 1000, to, bps);
    }

    // ---- the fork's set-up ----

    function _list() internal {
        RobinhoodStocks script = new RobinhoodStocks();
        bytes memory data = abi.encodeWithSignature("multiSend(bytes)", script.batch(gate, script.coinRows(), script.routeRows()));
        bytes memory sig = abi.encodePacked(uint256(uint160(DEPLOYER)), uint256(0), uint8(1));
        ISafe safe = ISafe(gate.owner());
        vm.prank(DEPLOYER, DEPLOYER);
        assertTrue(safe.execTransaction(MULTISEND, 0, data, 1, 0, 0, 0, address(0), payable(address(0)), sig));
    }

    /// The gate's wait passed, then every feed of `coins` answering its last real answer now (fork only).
    function _fresh(Currency[] memory coins) internal {
        vm.warp(block.timestamp + gate.wait() + 60);
        for (uint256 i; i < coins.length; i++) {
            (IChainlinkFeed feed,,,,,) = gate.coins(coins[i]);
            (uint80 round, int256 answer,,,) = feed.latestRoundData();
            uint8 dec = feed.decimals();
            vm.etch(address(feed), type(FreshFeed).runtimeCode);
            vm.store(address(feed), bytes32(uint256(0)), bytes32(uint256(answer)));
            vm.store(address(feed), bytes32(uint256(1)), bytes32(uint256(dec)));
            vm.store(address(feed), bytes32(uint256(2)), bytes32(uint256(round)));
        }
    }

    function _fund(Currency stock, uint256 amount) internal {
        vm.prank(address(manager)); // fork only: the PoolManager's own balance of the stock
        IERC20(Currency.unwrap(stock)).transfer(holder, amount);
        vm.prank(holder);
        IERC20(Currency.unwrap(stock)).approve(address(starter), type(uint256).max);
    }

    function _ready(Currency stock, bool list) internal {
        if (list) _list();
        Currency[] memory c = new Currency[](2);
        (c[0], c[1]) = (stock, USDG);
        _fresh(c);
    }

    /// Dollars (18 decimals) of `amount` of `coin` at the gate's Chainlink price.
    function _usd(Currency coin, uint256 amount) internal view returns (uint256) {
        (IChainlinkFeed feed,,,,,) = gate.coins(coin);
        (, int256 answer,,,) = feed.latestRoundData();
        uint256 dec = IERC20(Currency.unwrap(coin)).decimals();
        return FullMath.mulDiv(amount, uint256(answer) * 1e18, 10 ** (dec + feed.decimals()));
    }

    // ---- the proofs ----

    function _startAndCheck(Currency stock, uint256 amountIn) internal returns (PoolKey memory key, uint256 shares) {
        _fund(stock, amountIn);
        key = starter.keyOf(stock);
        IERC20 s = IERC20(Currency.unwrap(stock));
        IERC20 u = IERC20(Currency.unwrap(USDG));
        uint256 u0 = u.balanceOf(holder);
        vm.prank(holder);
        PoolId id;
        (id, shares) = starter.start(stock, stock, amountIn, 1, holder, block.timestamp + 1 hours);
        assertEq(PoolId.unwrap(id), PoolId.unwrap(key.toId()), "the pool");
        uint256 sid = uint256(PoolId.unwrap(id));

        // open under the starter, with its curator's fee 0, and NOT empty: the holder's shares plus the 1,000 locked
        assertEq(hook.settingsOf(id).curator, address(starter), "curator");
        assertEq(hook.settingsOf(id).feeCapBps, 0, "the curator's fee");
        assertEq(hook.totalSupply(sid), shares + 1000, "supply");
        assertEq(hook.balanceOf(holder, sid), shares, "the holder's shares");
        assertGt(shares, 0);

        // the pool's price is Chainlink's
        (uint160 ref,) = gate.price(key.currency0, key.currency1);
        (uint160 sqrtP,,,) = StateLibrary.getSlot0(manager, id);
        assertApproxEqAbs(int256(TickMath.getTickAtSqrtPrice(sqrtP)), int256(TickMath.getTickAtSqrtPrice(ref)), 1, "price");

        // nothing stays in the starter
        assertEq(s.balanceOf(address(starter)), 0, "stock left");
        assertEq(u.balanceOf(address(starter)), 0, "USDG left");

        _worth(stock, key, shares, amountIn, u0);
    }

    function _worth(Currency stock, PoolKey memory key, uint256 shares, uint256 amountIn, uint256 u0) internal {
        // what the holder put in, net of what came back, is in the pool at Chainlink's price: at most 2% lost to the
        // route's fee, the gate's band and the hook's rounding (a route priced above Chainlink can leave it worth a little
        // MORE: the swap's USDG is the route's, not Chainlink's, so no upper bound is asserted)
        IERC20 u = IERC20(Currency.unwrap(USDG));
        uint256 back = IERC20(Currency.unwrap(stock)).balanceOf(holder);
        uint256 usdIn = _usd(stock, amountIn - back) - _usd(USDG, u.balanceOf(holder) - u0);
        (uint256 out0, uint256 out1) = _exitValue(key, shares);
        assertGe(out0 + out1, usdIn * 98 / 100, "the deposit's worth");
        emit log_named_uint("paid in, dollars x 1e18", usdIn);
        emit log_named_uint("an exit pays, dollars x 1e18", out0 + out1);
        // the swap took the range's share: what came back (stock and USDG) is at most 3% of what was brought
        uint256 usdBack = _usd(stock, back) + _usd(USDG, u.balanceOf(holder) - u0);
        assertLe(usdBack, _usd(stock, amountIn) * 3 / 100, "the split: most of the stock went into the pool");
        emit log_named_uint("came back, dollars x 1e18", usdBack);
    }

    /// The holder's shares are worth what an exit pays, in dollars: the exit is made and undone.
    function _exitValue(PoolKey memory key, uint256 shares) internal returns (uint256 usd0, uint256 usd1) {
        uint256 snap = vm.snapshotState();
        vm.prank(holder);
        (uint256 a0, uint256 a1) = hook.exit(key, shares, 0, 0, holder, block.timestamp + 1 hours);
        usd0 = _usd(key.currency0, a0);
        usd1 = _usd(key.currency1, a1);
        vm.revertToState(snap);
    }

    function test_oneCoin_startsTheNvdaPool_atChainlinksPrice_forTheHolder() public {
        if (!onFork) return;
        _ready(NVDA, false);
        _startAndCheck(NVDA, 2e18);
    }

    function test_usdgAlone_startsTheNvdaPool_atChainlinksPrice() public {
        if (!onFork) return;
        _ready(NVDA, true); // USDG to NVDA is a route the Safe's batch pins (the gate on chain holds only NVDA to USDG)
        uint256 amountIn = 300e6; // $300 of USDG, no stock at all
        _fund(USDG, amountIn);
        PoolKey memory key = starter.keyOf(NVDA);
        IERC20 s = IERC20(Currency.unwrap(NVDA));
        IERC20 u = IERC20(Currency.unwrap(USDG));
        uint256 s0 = s.balanceOf(holder);
        vm.prank(holder);
        (PoolId id, uint256 shares) = starter.start(NVDA, USDG, amountIn, 1, holder, block.timestamp + 1 hours);
        assertEq(PoolId.unwrap(id), PoolId.unwrap(key.toId()), "the pool");
        assertEq(hook.settingsOf(id).curator, address(starter), "curator");
        assertEq(hook.totalSupply(uint256(PoolId.unwrap(id))), shares + 1000, "supply");
        assertEq(s.balanceOf(address(starter)), 0, "stock left");
        assertEq(u.balanceOf(address(starter)), 0, "USDG left");
        uint256 usdIn = _usd(USDG, amountIn - u.balanceOf(holder)) - _usd(NVDA, s.balanceOf(holder) - s0);
        (uint256 out0, uint256 out1) = _exitValue(key, shares);
        assertGe(out0 + out1, usdIn * 98 / 100, "the deposit's worth");
        uint256 usdBack = _usd(USDG, u.balanceOf(holder)) + _usd(NVDA, s.balanceOf(holder) - s0);
        assertLe(usdBack, _usd(USDG, amountIn) * 3 / 100, "most of the USDG went into the pool");
        emit log_named_uint("USDG in, dollars x 1e18", usdIn);
        emit log_named_uint("an exit pays, dollars x 1e18", out0 + out1);
        emit log_named_uint("came back, dollars x 1e18", usdBack);
    }

    function test_aCoinWithNoRoute_isRefused_andTakesNothing() public {
        if (!onFork) return;
        _ready(NVDA, false);
        _fund(AAPL, 1e18); // AAPL is not listed on the gate before the Safe's batch: no route from it
        vm.prank(holder);
        vm.expectRevert(StockGate.NoRoute.selector);
        starter.start(NVDA, AAPL, 1e18, 1, holder, block.timestamp + 1 hours);
        assertEq(IERC20(Currency.unwrap(AAPL)).balanceOf(holder), 1e18, "nothing taken");
    }

    function test_oneCoin_startsAStockTheSafesBatchLists() public {
        if (!onFork) return;
        _ready(AAPL, true);
        _startAndCheck(AAPL, 2e18);
    }

    function test_aSecondStart_ofTheSameStock_isRefused_andTakesNothing() public {
        if (!onFork) return;
        _ready(NVDA, false);
        _startAndCheck(NVDA, 2e18);
        _fund(NVDA, 1e18);
        uint256 had = IERC20(Currency.unwrap(NVDA)).balanceOf(holder);
        vm.prank(holder);
        vm.expectRevert(IMandate.AlreadyOpen.selector);
        starter.start(NVDA, NVDA, 1e18, 1, holder, block.timestamp + 1 hours);
        assertEq(IERC20(Currency.unwrap(NVDA)).balanceOf(holder), had, "nothing taken");
    }

    function test_coinsSentToTheStarterBefore_neitherPayNorStopAStart() public {
        if (!onFork) return;
        _ready(NVDA, false);
        _fund(NVDA, 3e18);
        vm.startPrank(holder);
        IERC20(Currency.unwrap(NVDA)).transfer(address(starter), 1e18);
        vm.stopPrank();
        vm.prank(address(manager));
        IERC20(Currency.unwrap(USDG)).transfer(address(starter), 5e6);
        vm.prank(holder);
        (, uint256 shares) = starter.start(NVDA, NVDA, 2e18, 1, holder, block.timestamp + 1 hours);
        assertGt(shares, 0);
        assertEq(IERC20(Currency.unwrap(NVDA)).balanceOf(address(starter)), 1e18, "the gift stays, unspent");
        assertEq(IERC20(Currency.unwrap(USDG)).balanceOf(address(starter)), 5e6, "the gift stays, unspent");
    }

    function test_refused_aCoinTheGateDoesNotList_anExpiredDeadline_tooFewShares_tooLittle() public {
        if (!onFork) return;
        _ready(NVDA, false);
        _fund(NVDA, 2e18);
        vm.startPrank(holder);
        vm.expectRevert(StockStarter.NoPrice.selector);
        starter.start(ASML_LIKE, ASML_LIKE, 1e18, 1, holder, block.timestamp + 1 hours);
        vm.expectRevert(IMandate.Expired.selector);
        starter.start(NVDA, NVDA, 1e18, 1, holder, block.timestamp - 1);
        vm.expectRevert(StockStarter.NothingIn.selector);
        starter.start(NVDA, NVDA, 0, 1, holder, block.timestamp + 1 hours);
        vm.expectRevert(StockStarter.TooFewShares.selector);
        starter.start(NVDA, NVDA, 2e18, type(uint256).max, holder, block.timestamp + 1 hours);
        vm.expectRevert(StockStarter.SameCoin.selector);
        starter.start(USDG, USDG, 1e6, 1, holder, block.timestamp + 1 hours);
        vm.stopPrank();
        assertEq(hook.settingsOf(starter.keyOf(NVDA).toId()).curator, address(0), "no pool left open by a refused start");
    }

    function test_aStaleFeed_isRefused_beforeAnythingMoves() public {
        if (!onFork) return;
        _ready(NVDA, false);
        _fund(NVDA, 2e18);
        // the stock's feed last printed 13 hours ago: past the gate's 12-hour print limit for a stock
        (IChainlinkFeed feed,,,,,) = gate.coins(NVDA);
        (uint80 round, int256 answer,,,) = feed.latestRoundData();
        uint256 old = block.timestamp - 13 hours;
        vm.mockCall(
            address(feed), abi.encodeWithSelector(IChainlinkFeed.latestRoundData.selector), abi.encode(round, answer, old, old, round)
        );
        vm.prank(holder);
        vm.expectRevert(StockStarter.NoPrice.selector);
        starter.start(NVDA, NVDA, 2e18, 1, holder, block.timestamp + 1 hours);
    }

    /// forge-config: default.fuzz.runs = 12
    function testFuzz_anyAmount_startsAPool_orIsRefusedWhole(uint256 amountIn) public {
        if (!onFork) return;
        amountIn = bound(amountIn, 1e12, 20e18);
        _ready(NVDA, false);
        _fund(NVDA, amountIn);
        vm.prank(holder);
        try starter.start(NVDA, NVDA, amountIn, 1, holder, block.timestamp + 1 hours) returns (PoolId id, uint256 shares) {
            assertEq(hook.balanceOf(holder, uint256(PoolId.unwrap(id))), shares);
            assertEq(IERC20(Currency.unwrap(NVDA)).balanceOf(address(starter)), 0);
            assertEq(IERC20(Currency.unwrap(USDG)).balanceOf(address(starter)), 0);
        } catch {
            // refused whole: the holder keeps everything and no pool is open
            assertEq(IERC20(Currency.unwrap(NVDA)).balanceOf(holder), amountIn);
            assertEq(hook.settingsOf(starter.keyOf(NVDA).toId()).curator, address(0));
        }
    }
}
