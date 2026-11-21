// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Test, console} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {Mandate} from "../../src/Mandate.sol";
import {ISources} from "../../src/interfaces/IReferencePrice.sol";
import {Store} from "../../src/libraries/Store.sol";
import {StockDoor} from "../../src/helpers/StockDoor.sol";
import {StockGate, IChainlinkFeed} from "../../src/helpers/StockGate.sol";

interface IFeedProxy {
    function aggregator() external view returns (address);
}

/// StockGate, the hook and the door against the REAL Robinhood Chain (4663): its PoolManager, its NVDA, TSLA and USDG
/// tokens, their Chainlink feeds and the hookless TSLA/USDG pool. It runs only when ROBINHOOD_RPC is set (`forge test`
/// stays keyless and offline otherwise) and sends nothing: the contracts are deployed on the fork, the tokens a person
/// holds are moved to them from the PoolManager's own balance on the fork.
///   ROBINHOOD_RPC=https://rpc.mainnet.chain.robinhood.com forge test --match-path test/fork/RobinhoodChain.fork.t.sol -vv
/// The feeds are 24/5: run it while the US market is open, or the price is older than the pool's maxAge and the
/// refusals below are what you see instead.
contract RobinhoodChainForkTest is Test {
    using PoolIdLibrary for PoolKey;

    IPoolManager constant MANAGER = IPoolManager(0x8366a39CC670B4001A1121B8F6A443A643e40951);
    address constant NVDA = 0xd0601CE157Db5bdC3162BbaC2a2C8aF5320D9EEC;
    address constant TSLA = 0x322F0929c4625eD5bAd873c95208D54E1c003b2d;
    address constant USDG = 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168;
    address constant NVDA_USD = 0x379EC4f7C378F34a1B47E4F3cbeBCbAC3E8E9F15;
    address constant TSLA_USD = 0x4A1166a659A55625345e9515b32adECea5547C38;
    address constant USDG_USD = 0x61B7e5650328764B076A108EFF5fa7282a1B9aD2;
    // the stock tokens' beacon and implementation (verified "Stock" code), read 11-20
    address constant STOCK_BEACON = 0xe10b6f6B275de231345c20D14Ab812db62151b00;
    address constant STOCK_IMPL = 0xb35490d6f9163DE4F80d88dc75c3516eb64C5aE2;
    bytes32 constant TSLA_USDG_POOL = 0x8517f8071ae5b831b738052f12125e8e3d6c158b78728aa44ce3b25e5104d32e;
    bytes32 constant NVDA_USDG_POOL = 0x3bb34a44f1b2b5f32c034c38a53065a521a47b199700fa9bd19d60985ff24bf1;
    uint256 constant PRINT = 4 hours; // a stock's print limit
    uint256 constant HOOK_PRICE_GAS = 150_000; // Price.READ_GAS: what the hook gives a price read

    Mandate hook;
    StockDoor door;
    StockGate gate;
    PoolKey mkey; // the Mandate USDG/NVDA pool, priced by StockGate
    PoolKey route; // the hookless TSLA/USDG pool
    bool onFork;
    address curator = makeAddr("curator");
    address alice = makeAddr("alice");
    address carol = makeAddr("carol");

    function setUp() public {
        string memory rpc = vm.envOr("ROBINHOOD_RPC", string(""));
        if (bytes(rpc).length == 0) return; // offline: every test below returns at once
        vm.createSelectFork(rpc);
        onFork = true;
        require(block.chainid == 4663, "not Robinhood Chain");
        require(address(MANAGER).code.length != 0, "no PoolManager here");

        // The circle (plan 02 section 13): the hook is built naming its sources list, which is StockGate; StockGate is
        // built naming the door, which is built naming the hook. The deployer's next CREATE addresses break it: the hook
        // (CREATE2) takes nonce n, the door n + 1 and StockGate n + 2, so StockGate's address is known before the hook.
        uint256 n = vm.getNonce(address(this));
        address predicted = vm.computeCreateAddress(address(this), n + 2);
        (, bytes32 salt) =
            HookMiner.find(address(this), 0x28C8, type(Mandate).creationCode, abi.encode(MANAGER, predicted));
        hook = new Mandate{salt: salt}(MANAGER, ISources(predicted));
        door = new StockDoor(hook);
        gate = new StockGate(address(this), 0, door, 3600, 2500, 200);
        require(address(gate) == predicted, "StockGate is not where the hook looks");

        gate.addCoin(Currency.wrap(NVDA), IChainlinkFeed(NVDA_USD), PRINT);
        gate.addCoin(Currency.wrap(TSLA), IChainlinkFeed(TSLA_USD), PRINT);
        gate.addCoin(Currency.wrap(USDG), IChainlinkFeed(USDG_USD), 0);
        route = PoolKey(Currency.wrap(TSLA), Currency.wrap(USDG), 3000, 60, IHooks(address(0)));
        require(PoolId.unwrap(route.toId()) == TSLA_USDG_POOL, "not the live TSLA/USDG pool");
        PoolKey[] memory hops = new PoolKey[](1);
        hops[0] = route;
        gate.addRoute(Currency.wrap(TSLA), hops);

        mkey = PoolKey(Currency.wrap(USDG), Currency.wrap(NVDA), 3000, 60, IHooks(address(hook)));
        vm.prank(curator);
        hook.open(mkey, _settings(), 1200);
        _give(USDG, alice, 20_000e6);
        _give(NVDA, alice, 100e18);
        vm.startPrank(alice);
        IERC20(USDG).approve(address(hook), type(uint256).max);
        IERC20(NVDA).approve(address(hook), type(uint256).max);
        hook.join(mkey, 1e16, 20_000e6, 100e18, alice, block.timestamp);
        vm.stopPrank();
        _give(TSLA, carol, 5e18);
    }

    function _settings() internal view returns (Store.Settings memory) {
        return Store.Settings({
            curator: curator,
            feeCapBps: 2000,
            vestPeriod: 30 days,
            maxAge: 2 days, // the feeds' heartbeat is one day
            source: address(gate),
            widthMin: 600,
            widthMax: 6000,
            offsetMax: 120,
            capacity: 1e30,
            feeBase: 0,
            feeCap: 0,
            gapSlope: 0,
            moveSlope: 0,
            flow: 0,
            receipts: 0,
            payeeRegistry: address(0),
            windowStart: 0,
            windowEnd: 0,
            router: address(0),
            standing: 0,
            shareBps: 0,
            registry: address(0),
            plugin: address(0),
            gate: 0,
            gateRoot: bytes32(0),
            gateVerifier: address(0)
        });
    }

    /// On the fork only: the PoolManager's own balance pays the test's people (a fresh address can hold these tokens).
    function _give(address token, address to, uint256 amount) internal {
        vm.prank(address(MANAGER));
        require(IERC20(token).transfer(to, amount), "transfer refused");
    }

    function _shareOf(address who) internal view returns (uint256) {
        return hook.balanceOf(who, uint256(PoolId.unwrap(mkey.toId())));
    }

    /// G-RH1: the real tokens answer the two stock reads and the dollar does not; the price StockGate gives the hook is
    /// within 1% of the live hookless NVDA/USDG pool, a market the gate never reads.
    function test_fork_theRealTokensAndFeeds_priceNVDAlikeTheMarket() public view {
        if (!onFork) return;
        (,,, bool nvdaStock,,) = gate.coins(Currency.wrap(NVDA));
        (,,, bool tslaStock,,) = gate.coins(Currency.wrap(TSLA));
        (,,, bool usdgStock,,) = gate.coins(Currency.wrap(USDG));
        assertTrue(nvdaStock && tslaStock, "a stock token not marked");
        assertFalse(usdgStock, "the dollar marked a stock");
        PoolKey memory nvdaPool = PoolKey(Currency.wrap(USDG), Currency.wrap(NVDA), 3000, 60, IHooks(address(0)));
        assertEq(PoolId.unwrap(nvdaPool.toId()), NVDA_USDG_POOL, "not the live NVDA/USDG pool");
        (uint160 ours,) = gate.price(Currency.wrap(USDG), Currency.wrap(NVDA));
        (uint160 market,,,) = StateLibrary.getSlot0(MANAGER, nvdaPool.toId());
        assertGt(ours, 0, "no price");
        // 1% in price is about 0.5% in its square root
        uint256 apart = ours > market ? ours - market : market - ours;
        assertLt(apart * 1000, uint256(market) * 5, "more than 1% from the live pool");
        console.log("StockGate sqrtPriceX96", ours);
        console.log("live pool sqrtPriceX96", market);
    }

    /// G-RH5: the price read of a pool of TWO stock tokens (four token reads, two feeds and their rounds before), with
    /// every account cold, fits the hook's budget with room to spare.
    function test_fork_aTwoStockPrice_fitsTheHooksReadBudget_cold() public {
        if (!onFork) return;
        _coolAll();
        uint256 before = gasleft();
        (uint160 p,) = gate.price(Currency.wrap(TSLA), Currency.wrap(NVDA));
        uint256 two = before - gasleft();
        assertGt(p, 0, "no price");
        _coolAll();
        before = gasleft();
        (p,) = gate.price(Currency.wrap(USDG), Currency.wrap(NVDA));
        uint256 one = before - gasleft();
        assertGt(p, 0, "no price");
        console.log("gas, two stock coins, cold:", two);
        console.log("gas, one stock coin, cold: ", one);
        assertLt(two, HOOK_PRICE_GAS * 3 / 4, "less than a quarter of the hook's budget to spare");
        // and with exactly the hook's budget, as the hook calls it
        _coolAll();
        (bool ok, bytes memory out) = address(gate).staticcall{gas: HOOK_PRICE_GAS}(
            abi.encodeCall(gate.price, (Currency.wrap(TSLA), Currency.wrap(NVDA)))
        );
        assertTrue(ok);
        (p,) = abi.decode(out, (uint160, uint256));
        assertGt(p, 0, "no price within the hook's budget");
    }

    function _coolAll() internal {
        address[10] memory all = [
            NVDA,
            TSLA,
            USDG,
            STOCK_BEACON,
            STOCK_IMPL,
            NVDA_USD,
            TSLA_USD,
            USDG_USD,
            address(gate),
            address(0)
        ];
        for (uint256 i; i < all.length; ++i) {
            if (all[i] != address(0)) vm.cool(all[i]);
        }
        vm.cool(IFeedProxy(NVDA_USD).aggregator());
        vm.cool(IFeedProxy(TSLA_USD).aggregator());
        vm.cool(IFeedProxy(USDG_USD).aggregator());
    }

    /// A person pays with TSLA through the live hookless TSLA/USDG pool and gets shares of the NVDA/USDG Mandate pool;
    /// StockGate and the door hold nothing after; what leaving pays plus what came back is worth what was paid, at
    /// Chainlink's prices, less the band, the fees and the rounding.
    function test_fork_aPersonPaysWithTSLA_andHoldsSharesOfTheNVDAPool() public {
        if (!onFork) return;
        vm.startPrank(carol);
        IERC20(TSLA).approve(address(gate), 1e18);
        uint256 shares = gate.enter(mkey, true, Currency.wrap(TSLA), 1e18, 1, block.timestamp);
        vm.stopPrank();
        assertGt(shares, 0);
        assertEq(_shareOf(carol), shares);
        address[2] memory helpers = [address(gate), address(door)];
        for (uint256 i; i < 2; ++i) {
            address h = helpers[i];
            assertEq(IERC20(NVDA).balanceOf(h) + IERC20(TSLA).balanceOf(h) + IERC20(USDG).balanceOf(h), 0);
            assertEq(_shareOf(h), 0);
        }
        uint256 usdgBack = IERC20(USDG).balanceOf(carol);
        uint256 nvdaBack = IERC20(NVDA).balanceOf(carol);
        vm.prank(carol);
        (uint256 out0, uint256 out1) = hook.exit(mkey, shares, 0, 0, carol, block.timestamp);
        // dollars of 6 decimals at the feeds' prices
        (, int256 tslaUsd,,,) = IChainlinkFeed(TSLA_USD).latestRoundData();
        (, int256 nvdaUsd,,,) = IChainlinkFeed(NVDA_USD).latestRoundData();
        (, int256 usdgUsd,,,) = IChainlinkFeed(USDG_USD).latestRoundData();
        uint256 paid = uint256(tslaUsd) / 100; // 1 TSLA, 8 feed decimals to 6
        uint256 worth = (usdgBack + out0) * uint256(usdgUsd) / 1e8 + (nvdaBack + out1) * uint256(nvdaUsd) / 1e20;
        console.log("paid, USD 6 decimals:", paid);
        console.log("worth after leaving: ", worth);
        assertGe(worth, paid * 97 / 100, "lost more than the band, the fees and the rounding");
        assertLe(worth, paid * 101 / 100, "worth more than was paid");
    }

    /// Leaving never needs StockGate: with its code gone and every feed stale, a member still leaves and is paid.
    function test_fork_exitWorksWithStockGateGone() public {
        if (!onFork) return;
        vm.startPrank(carol);
        IERC20(TSLA).approve(address(gate), 1e18);
        uint256 shares = gate.enter(mkey, true, Currency.wrap(TSLA), 1e18, 1, block.timestamp);
        vm.stopPrank();
        vm.etch(address(gate), hex"60006000fd");
        vm.warp(block.timestamp + 30 days);
        vm.prank(carol);
        (uint256 out0, uint256 out1) = hook.exit(mkey, shares, 0, 0, carol, block.timestamp);
        assertGt(out0 + out1, 0);
        assertEq(_shareOf(carol), 0);
    }

    /// The route is pinned: a price pushed in the live TSLA/USDG pool beyond the band refuses the entry.
    function test_fork_aPushedRoutePool_isRefusedBelowTheFeed() public {
        if (!onFork) return;
        // move the live pool's price far down by a large TSLA sale, made on the fork from the PoolManager's balance
        (uint160 sqrtBefore,,,) = StateLibrary.getSlot0(MANAGER, PoolId.wrap(TSLA_USDG_POOL));
        PoolSwapTest swapper = new PoolSwapTest(MANAGER);
        address dumper = makeAddr("dumper");
        _give(TSLA, dumper, 250e18);
        vm.startPrank(dumper);
        IERC20(TSLA).approve(address(swapper), type(uint256).max);
        swapper.swap(
            route,
            SwapParams({zeroForOne: true, amountSpecified: -250e18, sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        vm.stopPrank();
        (uint160 sqrtAfter,,,) = StateLibrary.getSlot0(MANAGER, PoolId.wrap(TSLA_USDG_POOL));
        assertLt(uint256(sqrtAfter) * 100, uint256(sqrtBefore) * 98, "the pool did not move enough to matter");
        vm.startPrank(carol);
        IERC20(TSLA).approve(address(gate), 1e18);
        vm.expectRevert(StockGate.BelowFeed.selector);
        gate.enter(mkey, true, Currency.wrap(TSLA), 1e18, 1, block.timestamp);
        vm.stopPrank();
    }
}
