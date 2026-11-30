// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test, console2} from "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {StockGate, IChainlinkFeed} from "../../src/helpers/StockGate.sol";
import {StockLend} from "../../src/helpers/StockLend.sol";
import {RateFeed} from "../../src/helpers/RateFeed.sol";

/// @notice Gate S1 on a fork of Robinhood Chain at its head: syrupUSDG brought BACK to Uniswap. RateFeed prices it from
///         Chainlink only (the "syrupUSDG / USDG Exchange Rate" feed times the gate's own USDG / USD feed); the Safe lists
///         it on the live gate with its route to USDG through the syrupUSDG/USDG v4 pool Arrakis runs; a holder lends
///         syrupUSDG to StockLend with `lendWith`, and USDG arrives in the pot. No feed is replaced: the real feeds answer.
///   ROBINHOOD_RPC=<node> forge test --match-path test/fork/Syrup.fork.t.sol -vv
/// @dev The Safe's two calls are made by impersonating it (fork only); the syrupUSDG comes from the PoolManager's own
///      balance on the fork.
contract SyrupForkTest is Test {
    Currency constant USDG = Currency.wrap(0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168);
    Currency constant SYRUP = Currency.wrap(0x40858070814a57FdF33a613ae84fE0a8b4a874f7);
    IChainlinkFeed constant RATE = IChainlinkFeed(0xDd194C66aDcb422F188a04434e4824D70c151cF0);
    uint256 constant MAX_PRINT = 25 hours; // the rate feed prints once a day

    bool onFork;
    StockGate gate;
    address safe;
    address manager;
    RateFeed feed;
    StockLend lend;
    address holder = makeAddr("syrup holder");

    function setUp() public {
        string memory rpc = vm.envOr("ROBINHOOD_RPC", string(""));
        if (bytes(rpc).length == 0) return;
        vm.createSelectFork(rpc);
        onFork = true;
        string memory rec = vm.readFile(string.concat(vm.projectRoot(), "/deployments/4663.mandate.json"));
        gate = StockGate(vm.parseJsonAddress(rec, ".gate"));
        safe = vm.parseJsonAddress(rec, ".safe");
        manager = 0x8366a39CC670B4001A1121B8F6A443A643e40951;
        (IChainlinkFeed usdgFeed,,,,,) = gate.coins(USDG);
        feed = new RateFeed(RATE, usdgFeed, "syrupUSDG / USD");

        vm.startPrank(safe);
        gate.addCoin(SYRUP, feed, MAX_PRINT);
        PoolKey[] memory hops = new PoolKey[](1);
        hops[0] = PoolKey(SYRUP, USDG, 800, 5, IHooks(address(0))); // Arrakis's syrupUSDG/USDG pool, no hook
        gate.addRoute(SYRUP, hops);
        vm.stopPrank();
        vm.warp(block.timestamp + gate.wait() + 60);

        (,,,,, uint32 maxPrint) = gate.coins(Currency.wrap(0x322F0929c4625eD5bAd873c95208D54E1c003b2d));
        lend = new StockLend(gate, USDG, 6000, 8000, 500, 200, 1800, uint256(maxPrint) + 1 hours, 1000, makeAddr("lender pot"));
        vm.prank(manager);
        IERC20(Currency.unwrap(SYRUP)).transfer(holder, 1000e6);
    }

    function test_S1_price_isChainlinksRateTimesUsdg() public view {
        if (!onFork) return;
        (, int256 r,,,) = RATE.latestRoundData();
        (IChainlinkFeed usdgFeed,,,,,) = gate.coins(USDG);
        (, int256 d,,,) = usdgFeed.latestRoundData();
        (, int256 answer,,,) = feed.latestRoundData();
        assertEq(uint256(answer), uint256(r) * uint256(d) / 1e18);
        assertGt(uint256(answer), 1e8, "syrupUSDG is worth more than a dollar");
        console2.log("syrupUSDG in dollars (8 decimals)", uint256(answer));
    }

    function test_S1_lendWith_syrup_comesBackToUniswap_asUsdgInThePot() public {
        if (!onFork) return;
        IERC20 usdg = IERC20(Currency.unwrap(USDG));
        uint256 managerUsdgBefore = usdg.balanceOf(manager);
        vm.startPrank(holder);
        IERC20(Currency.unwrap(SYRUP)).approve(address(lend), 1000e6);
        uint256 shares = lend.lendWith(SYRUP, 1000e6, 1, holder, block.timestamp + 1 hours);
        vm.stopPrank();
        uint256 inPot = lend.cash();
        (, int256 answer,,,) = feed.latestRoundData();
        uint256 fair = 1000e6 * uint256(answer) / 1e8; // dollars, 6 decimals (USDG is a dollar)
        console2.log("USDG in the pot for 1000 syrupUSDG", inPot);
        console2.log("Chainlink's value of 1000 syrupUSDG", fair);
        assertGt(shares, 0);
        assertEq(usdg.balanceOf(address(lend)), inPot);
        assertApproxEqRel(inPot, fair, 0.02e18, "within the gate's band of Chainlink's price");
        assertEq(usdg.balanceOf(manager), managerUsdgBefore - inPot, "the USDG came out of the Uniswap pool");
    }
}
