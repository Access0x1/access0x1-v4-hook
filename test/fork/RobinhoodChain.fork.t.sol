// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test, console} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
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
import {IMandate} from "../../src/interfaces/IMandate.sol";
import {ISources} from "../../src/interfaces/IReferencePrice.sol";
import {Store} from "../../src/libraries/Store.sol";
import {StockDoor} from "../../src/helpers/StockDoor.sol";
import {StockGate, IChainlinkFeed} from "../../src/helpers/StockGate.sol";
import {StockLens, IStockReads} from "../../src/helpers/StockLens.sol";
import {StockShelf} from "../../src/helpers/StockShelf.sol";
import {AgentFloat} from "../../src/helpers/AgentFloat.sol";

interface IFeedProxy {
    function aggregator() external view returns (address);
}

interface IBeacon {
    function implementation() external view returns (address);
}

/// StockGate, the hook and the door against the REAL Robinhood Chain (4663): its PoolManager, its NVDA, TSLA and USDG
/// tokens, their Chainlink feeds and the hookless TSLA/USDG pool. It runs only when ROBINHOOD_RPC is set (`forge test`
/// stays keyless and offline otherwise) and sends nothing: the contracts are deployed on the fork, the tokens a person
/// holds are moved to them from the PoolManager's own balance on the fork.
///   ROBINHOOD_RPC=https://rpc.mainnet.chain.robinhood.com forge test --match-path test/fork/RobinhoodChain.fork.t.sol -vv
/// The feeds are 24/5. While the US market is closed the stocks' last print is older than their print limit and the
/// gate gives no price (that is the guard working). So that the suite still runs then, setUp sets the fork's clock back
/// to one minute after the newest of the three feeds' last prints and says so ("REPLAY"): every test then prices off
/// the last print, as it would have a minute after it. The pools are as they are at the forked block, so on a replay
/// a pool that kept trading after the close can be further from the feed than the checks allow.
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
    uint256 forkBlock; // Robinhood Chain's own block number the fork was made at
    bool replay; // the market is closed: the clock was set back to just after the last print
    PoolKey tkey; // a Mandate TSLA/USDG pool, priced by StockGate
    address dave = makeAddr("dave");
    address erin = makeAddr("erin");
    PoolSwapTest swapper;
    bytes32 constant BEACON_SLOT = 0xa3f0ad74e5423aebfd80d3ef4346578335a9a72aeaee59ff6cb3582b35133d50;
    address curator = makeAddr("curator");
    address alice = makeAddr("alice");
    address carol = makeAddr("carol");

    function setUp() public {
        string memory rpc = vm.envOr("ROBINHOOD_RPC", string(""));
        if (bytes(rpc).length == 0) return; // offline: every test below returns at once
        // Pinned to the head as it is now, so the block every figure below was measured at is known. (On this chain the
        // EVM's block.number is the L1 block, not the chain's own.)
        bytes memory head = vm.rpc(rpc, "eth_blockNumber", "[]");
        for (uint256 i; i < head.length; ++i) {
            forkBlock = (forkBlock << 8) | uint8(head[i]);
        }
        vm.createSelectFork(rpc, forkBlock);
        onFork = true;
        require(block.chainid == 4663, "not Robinhood Chain");
        require(address(MANAGER).code.length != 0, "no PoolManager here");
        console.log("forked at Robinhood Chain block", forkBlock);
        {
            (,,, uint256 tAt,) = IChainlinkFeed(TSLA_USD).latestRoundData();
            (,,, uint256 nAt,) = IChainlinkFeed(NVDA_USD).latestRoundData();
            (,,, uint256 uAt,) = IChainlinkFeed(USDG_USD).latestRoundData();
            uint256 oldest = tAt < nAt ? tAt : nAt;
            if (block.timestamp - oldest > PRINT / 2) {
                uint256 newest = tAt > nAt ? tAt : nAt;
                if (uAt > newest) newest = uAt;
                console.log("REPLAY: the stock feeds are quiet; clock set back from", block.timestamp, "to", newest + 60);
                vm.warp(newest + 60);
                replay = true;
            }
        }

        // The circle: the hook is built naming its sources list, which is StockGate; StockGate is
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
        swapper = new PoolSwapTest(MANAGER);
    }

    /// A Mandate TSLA/USDG pool (TSLA is currency0), priced by StockGate, seeded by alice with `shares`.
    function _openTsla(uint256 shares) internal {
        tkey = PoolKey(Currency.wrap(TSLA), Currency.wrap(USDG), 3000, 60, IHooks(address(hook)));
        vm.prank(curator);
        hook.open(tkey, _settings(), 1200);
        _give(TSLA, alice, 400e18);
        _give(USDG, alice, 200_000e6);
        vm.startPrank(alice);
        IERC20(TSLA).approve(address(hook), type(uint256).max);
        hook.join(tkey, shares, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.stopPrank();
    }

    function _slot0(PoolKey memory k) internal view returns (uint160 p) {
        (p,,,) = StateLibrary.getSlot0(MANAGER, k.toId());
    }

    function _usd(address feed) internal view returns (uint256) {
        (, int256 answer,,,) = IChainlinkFeed(feed).latestRoundData();
        return uint256(answer);
    }

    function _swapIn(address who, PoolKey memory k, bool zeroForOne, uint256 amountIn) internal {
        vm.prank(who);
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

    /// G-RH1: the real tokens answer the two stock reads and the dollar does not, and the price StockGate gives the hook
    /// is the live feeds' price, worked out here from the feeds' and the tokens' own decimals (read from them, not from
    /// the gate). The live hookless NVDA/USDG pool, a market the gate never reads, is printed beside it, not asserted:
    /// it is thin and drifts from Chainlink when the market is shut (inside 1% at block 119,565,986; NVDA 1.26% cheaper
    /// there at 119,593,279, a Friday night).
    function test_fork_theRealTokensAndFeeds_priceNVDAatTheFeeds() public view {
        if (!onFork) return;
        (,,, bool nvdaStock,,) = gate.coins(Currency.wrap(NVDA));
        (,,, bool tslaStock,,) = gate.coins(Currency.wrap(TSLA));
        (,,, bool usdgStock,,) = gate.coins(Currency.wrap(USDG));
        assertTrue(nvdaStock && tslaStock, "a stock token not marked");
        assertFalse(usdgStock, "the dollar marked a stock");
        PoolKey memory nvdaPool = PoolKey(Currency.wrap(USDG), Currency.wrap(NVDA), 3000, 60, IHooks(address(0)));
        assertEq(PoolId.unwrap(nvdaPool.toId()), NVDA_USDG_POOL, "not the live NVDA/USDG pool");
        (uint160 ours,) = gate.price(Currency.wrap(USDG), Currency.wrap(NVDA));
        assertGt(ours, 0, "no price");
        // raw NVDA per raw USDG = (USDG's dollars / NVDA's dollars) x 10^(NVDA feed + token decimals) / 10^(USDG's)
        uint256 num = _usd(USDG_USD) * 10 ** (uint256(IChainlinkFeed(NVDA_USD).decimals()) + IERC20Metadata(NVDA).decimals());
        uint256 den = _usd(NVDA_USD) * 10 ** (uint256(IChainlinkFeed(USDG_USD).decimals()) + IERC20Metadata(USDG).decimals());
        assertEq(ours, uint160(Math.sqrt(FullMath.mulDiv(num, 2 ** 192, den))), "not the live feeds' price");
        (uint160 market,,,) = StateLibrary.getSlot0(MANAGER, nvdaPool.toId());
        uint256 apart = ours > market ? ours - market : market - ours;
        console.log("StockGate sqrtPriceX96", ours);
        console.log("live pool sqrtPriceX96", market);
        // a gap in a square root is about half the gap in the price
        console.log("the live pool apart from the feeds, basis points of price:", apart * 20_000 / market);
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

    /// Finding 5e: the two reads the price guard makes are pinned. NVDA and TSLA sit behind the beacon and the
    /// implementation recorded here, and each read answers one word inside the gas the gate gives it. If the issuer
    /// upgrades the code or renames a read, this fails, instead of the gate silently counting a failed read as clear.
    function test_fork_theStockReadsArePinned_theBeaconItsCodeAndBothReads() public view {
        if (!onFork) return;
        address[2] memory stocks = [NVDA, TSLA];
        for (uint256 i; i < 2; ++i) {
            address beacon = address(uint160(uint256(vm.load(stocks[i], BEACON_SLOT))));
            assertEq(beacon, STOCK_BEACON, "the stock token names another beacon");
            bytes4[2] memory reads = [bytes4(keccak256("oraclePaused()")), bytes4(keccak256("effectiveAt()"))];
            for (uint256 j; j < 2; ++j) {
                (bool ok, bytes memory out) = stocks[i].staticcall{gas: gate.TOKEN_READ_GAS()}(abi.encodeWithSelector(reads[j]));
                assertTrue(ok, "a stock read no longer answers");
                assertEq(out.length, 32, "a stock read no longer answers one word");
            }
            // the reads the lens shows a holder
            bytes4[3] memory shown =
                [bytes4(keccak256("uiMultiplier()")), bytes4(keccak256("newUIMultiplier()")), bytes4(keccak256("paused()"))];
            for (uint256 j; j < 3; ++j) {
                (bool ok, bytes memory out) = stocks[i].staticcall(abi.encodeWithSelector(shown[j]));
                assertTrue(ok && out.length == 32, "a read the lens shows no longer answers");
            }
        }
        assertEq(IBeacon(STOCK_BEACON).implementation(), STOCK_IMPL, "the stock tokens' code was upgraded: read it again");
    }

    /// Finding 5b on the real feed: one second past TSLA's print limit the gate has no price for it, while the pool
    /// here would still allow that print for two days.
    function test_fork_pastTheRealFeedsPrintLimit_thereIsNoPrice() public {
        if (!onFork) return;
        (,,, uint256 tAt,) = IChainlinkFeed(TSLA_USD).latestRoundData();
        (uint160 p,) = gate.price(Currency.wrap(TSLA), Currency.wrap(USDG));
        assertGt(p, 0, "no price inside the limit");
        vm.warp(tAt + PRINT + 1);
        (p,) = gate.price(Currency.wrap(TSLA), Currency.wrap(USDG));
        assertEq(p, 0, "a print past its limit priced");
        assertLt(block.timestamp - tAt, _settings().maxAge);
    }

    /// Build 6a: a holder parks 20 real TSLA in a Mandate TSLA/USDG pool. Four buyers' swaps are filled from it at
    /// Chainlink's price: the Mandate pool's own price does not move, the live hookless TSLA/USDG pool is not touched,
    /// and the holder is paid exactly the dollars the buyers sent, which is the Chainlink value of the TSLA sold (never
    /// less, and more only by rounding). Each buyer gets less than Chainlink's value: half the pool's fee stays with the
    /// pool's providers.
    function test_fork_aHolderParksTSLA_andBuyersFillItAtChainlinksPrice_noPoolMoves() public {
        if (!onFork) return;
        _openTsla(5e16);
        _give(TSLA, dave, 20e18);
        vm.startPrank(dave);
        IERC20(TSLA).approve(address(hook), 20e18);
        uint256 number = hook.park(tkey, true, 20e18, 0, 0);
        vm.stopPrank();
        assertEq(IERC20(TSLA).balanceOf(dave), 0);

        uint160 mandateBefore = _slot0(tkey);
        uint160 liveBefore = _slot0(route);
        uint256 idle0Before = hook.bookOf(tkey.toId()).idle0;
        _give(USDG, erin, 4_000e6);
        vm.prank(erin);
        IERC20(USDG).approve(address(swapper), type(uint256).max);
        for (uint256 i; i < 4; ++i) {
            _swapIn(erin, tkey, false, 1_000e6);
        }
        assertEq(_slot0(tkey), mandateBefore, "the Mandate pool's price moved: the wait did not fill the swaps");
        assertEq(_slot0(route), liveBefore, "the live hookless pool moved");

        vm.prank(dave);
        hook.takeBack(tkey, number);
        uint256 got = IERC20(USDG).balanceOf(dave);
        uint256 sold = 20e18 - IERC20(TSLA).balanceOf(dave);
        assertEq(got, 4_000e6, "the holder was not paid exactly what the buyers sent");
        // the Chainlink value of what was sold, in USDG (6 decimals): TSLA/USD over USDG/USD, both 8 decimals
        uint256 value = sold * _usd(TSLA_USD) / _usd(USDG_USD) / 1e12;
        console.log("TSLA sold (18 decimals):       ", sold);
        console.log("USDG received (6 decimals):    ", got);
        console.log("Chainlink value of the TSLA:   ", value);
        assertGe(got, value, "the holder got less than Chainlink's value");
        assertLe(got - value, 4, "more than the rounding of four fills");
        // the buyer: less than Chainlink's value, by half the 0.30% fee, which is now the providers'
        uint256 bought = IERC20(TSLA).balanceOf(erin);
        uint256 fee = hook.bookOf(tkey.toId()).idle0 - idle0Before;
        assertEq(bought + fee, sold, "TSLA went somewhere else");
        assertGe(fee * 1_000_000, sold * 1_500);
        assertLe(fee * 1_000_000, sold * 1_500 + 4_000_000);
        console.log("TSLA to the buyers:            ", bought);
        console.log("TSLA fee to the providers:     ", fee);
    }

    /// Build 6b: a Mandate pool of TWO stock tokens, TSLA against NVDA, with no dollar in it. It opens at the gate's
    /// cross price (two feeds, four token reads), takes a join, swaps both ways within 1% of the Chainlink cross price
    /// less the 0.30% fee, takes a one-token join, and pays its members out with the gate's code gone.
    function test_fork_aPoolOfTwoStocks_opensJoinsSwapsBothWays_andExitsWithTheGateGone() public {
        if (!onFork) return;
        PoolKey memory pair = PoolKey(Currency.wrap(TSLA), Currency.wrap(NVDA), 3000, 60, IHooks(address(hook)));
        vm.prank(curator);
        hook.open(pair, _settings(), 1200);
        (uint160 cross,) = gate.price(Currency.wrap(TSLA), Currency.wrap(NVDA));
        // opened inside one tick of the gate's price
        assertEq(TickMath.getTickAtSqrtPrice(_slot0(pair)), TickMath.getTickAtSqrtPrice(cross), "not opened at the gate's price");
        _give(TSLA, alice, 100e18);
        _give(NVDA, alice, 300e18);
        vm.startPrank(alice);
        IERC20(TSLA).approve(address(hook), type(uint256).max);
        hook.join(pair, 2e21, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.stopPrank();
        uint256 pairId = uint256(PoolId.unwrap(pair.toId()));

        // 1 TSLA for NVDA, then 1 NVDA for TSLA, each against the Chainlink cross
        uint256 tslaUsd = _usd(TSLA_USD);
        uint256 nvdaUsd = _usd(NVDA_USD);
        _give(TSLA, erin, 1e18);
        vm.startPrank(erin);
        IERC20(TSLA).approve(address(swapper), type(uint256).max);
        IERC20(NVDA).approve(address(swapper), type(uint256).max);
        vm.stopPrank();
        _swapIn(erin, pair, true, 1e18);
        uint256 nvdaOut = IERC20(NVDA).balanceOf(erin);
        uint256 fair = 1e18 * tslaUsd / nvdaUsd;
        console.log("1 TSLA bought NVDA (18 decimals):", nvdaOut);
        console.log("Chainlink cross for 1 TSLA:      ", fair);
        assertGe(nvdaOut, fair * 987 / 1000);
        assertLe(nvdaOut, fair);
        _swapIn(erin, pair, false, 1e18);
        uint256 tslaOut = IERC20(TSLA).balanceOf(erin);
        fair = 1e18 * nvdaUsd / tslaUsd;
        console.log("1 NVDA bought TSLA (18 decimals):", tslaOut);
        console.log("Chainlink cross for 1 NVDA:      ", fair);
        assertGe(tslaOut, fair * 987 / 1000);
        assertLe(tslaOut, fair * 1003 / 1000); // the first swap left the pool a little cheap in TSLA

        // a holder of TSLA alone joins through the door
        vm.startPrank(carol);
        IERC20(TSLA).approve(address(door), 1e18);
        (uint256 shares,,) = door.joinOne(pair, true, 1e18, 1, carol, block.timestamp);
        vm.stopPrank();
        assertEq(hook.balanceOf(carol, pairId), shares);

        vm.etch(address(gate), hex"60006000fd");
        vm.warp(block.timestamp + 30 days);
        vm.prank(carol);
        (uint256 out0, uint256 out1) = hook.exit(pair, shares, 0, 0, carol, block.timestamp);
        assertGt(out0, 0);
        assertGt(out1, 0);
        uint256 all = hook.balanceOf(alice, pairId);
        vm.prank(alice);
        hook.exit(pair, all, 0, 0, alice, block.timestamp);
        assertEq(hook.balanceOf(alice, pairId), 0);
    }

    /// Build 6c on the real chain: 1 TSLA for USDG through the pinned live pool, inside the band of Chainlink; after a
    /// 250 TSLA sale pushes that pool, the same swap is refused.
    function test_fork_swapTSLAForUSDG_withinTheBand_andRefusedOnAPushedPool() public {
        if (!onFork) return;
        vm.startPrank(carol);
        IERC20(TSLA).approve(address(gate), 2e18);
        uint256 out = gate.swap(Currency.wrap(TSLA), Currency.wrap(USDG), 1e18, 0, carol, block.timestamp);
        vm.stopPrank();
        uint256 value = 1e18 * _usd(TSLA_USD) / _usd(USDG_USD) / 1e12;
        console.log("1 TSLA swapped for USDG:", out);
        console.log("Chainlink value:        ", value);
        assertEq(IERC20(USDG).balanceOf(carol), out);
        assertGe(out, value * 98 / 100);
        assertLe(out, value * 101 / 100);
        assertEq(IERC20(TSLA).balanceOf(address(gate)) + IERC20(USDG).balanceOf(address(gate)), 0);
        _give(TSLA, dave, 250e18);
        vm.prank(dave);
        IERC20(TSLA).approve(address(swapper), type(uint256).max);
        _swapIn(dave, route, true, 250e18);
        vm.prank(carol);
        vm.expectRevert(StockGate.BelowFeed.selector);
        gate.swap(Currency.wrap(TSLA), Currency.wrap(USDG), 1e18, 0, carol, block.timestamp);
    }

    /// Build 6d on the real tokens: the lens shows each stock's multiplier and its last change exactly as the token
    /// answers them, neither pause set, the feed's answer, and a member's NVDA in underlying shares.
    function test_fork_theLens_showsTheRealMultipliers_andAPositionInUnderlyingShares() public {
        if (!onFork) return;
        StockLens lens = new StockLens(gate);
        address[2] memory stocks = [NVDA, TSLA];
        for (uint256 i; i < 2; ++i) {
            StockLens.CoinView memory v = lens.coin(Currency.wrap(stocks[i]));
            assertTrue(v.listed && v.stock);
            assertEq(v.multiplier, IStockReads(stocks[i]).uiMultiplier());
            assertEq(v.newMultiplier, IStockReads(stocks[i]).newUIMultiplier());
            assertEq(v.effectiveAt, IStockReads(stocks[i]).effectiveAt());
            assertGe(v.multiplier, 1e18);
            assertFalse(v.oraclePaused);
            assertFalse(v.tokenPaused);
            assertFalse(v.changePending);
            assertEq(v.maxPrint, PRINT);
            assertLe(v.printAge, PRINT);
            console.log("multiplier (18 decimals):", v.multiplier);
            console.log("last change applied at:  ", v.effectiveAt);
            console.log("feed answer (8 decimals):", v.usd);
        }
        StockLens.Position memory p = lens.position(mkey, alice); // USDG is currency0, NVDA currency1
        assertTrue(p.priced);
        assertEq(p.underlying0, 0);
        assertEq(p.underlying1, p.amount1 * p.coin1.multiplier / 1e18);
        console.log("alice's NVDA in the pool (18 decimals):", p.amount1);
        console.log("the same in underlying shares:         ", p.underlying1);
        vm.prank(alice);
        (uint256 out0, uint256 out1) = hook.exit(mkey, p.shares, 0, 0, alice, block.timestamp);
        assertEq(out0, p.amount0);
        assertEq(out1, p.amount1);
    }

    /// Build 6e on the real token: a holder of 100 TSLA and not one USDG shelves ten rungs of 10 TSLA above the price
    /// of a Mandate TSLA/USDG pool, while the gate has no price at all (the stock's print is past its limit, as on a
    /// weekend). A buyer carries the pool's price across three rungs; the holder is paid USDG for exactly those three,
    /// never under the rungs' own prices; the shelf holds nothing.
    function test_fork_aHolderOfTSLAOnly_shelvesTenRungs_withNoPrice_andIsPaidForTheThreeCrossed() public {
        if (!onFork) return;
        _openTsla(5e16);
        StockShelf shelf = new StockShelf(hook);
        (,,, uint256 tAt,) = IChainlinkFeed(TSLA_USD).latestRoundData();
        vm.warp(tAt + PRINT + 1);
        (uint160 none,) = gate.price(Currency.wrap(TSLA), Currency.wrap(USDG));
        assertEq(none, 0, "the gate still has a price: this is not the closed-market case");

        (, int24 spot,,) = StateLibrary.getSlot0(MANAGER, tkey.toId());
        int24 first = (spot / 60) * 60; // ticks are negative here: this rounds toward zero, to the grid line above
        if (first <= spot) first += 60;
        _give(TSLA, dave, 100e18);
        vm.startPrank(dave);
        IERC20(TSLA).approve(address(shelf), 100e18);
        vm.recordLogs();
        uint256 spent = shelf.shelve(tkey, true, first, 10, 10e18, block.timestamp);
        vm.stopPrank();
        Vm.Log[] memory placed = vm.getRecordedLogs();
        assertEq(IERC20(USDG).balanceOf(dave), 0);
        assertEq(IERC20(TSLA).balanceOf(dave), 100e18 - spent);
        assertLe(100e18 - spent, 10_000, "more than the rounding of ten rungs came back");
        assertEq(IERC20(TSLA).balanceOf(address(shelf)), 0);

        _give(USDG, erin, 100_000e6);
        vm.startPrank(erin);
        IERC20(USDG).approve(address(swapper), type(uint256).max);
        swapper.swap(
            tkey,
            SwapParams({zeroForOne: false, amountSpecified: -100_000e6, sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(first + 190)}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        vm.stopPrank();

        int24[] memory ticks = new int24[](3);
        (ticks[0], ticks[1], ticks[2]) = (first, first + 60, first + 120);
        shelf.takeAll(tkey, true, ticks, _epochsPlaced(placed, ticks), dave);
        {
            uint256 got = IERC20(USDG).balanceOf(dave);
            // 30 TSLA at no less than the first rung's own price (USDG units per TSLA wei is 1.0001^tick)
            uint256 p = uint256(TickMath.getSqrtPriceAtTick(first));
            uint256 least = 30e18 * p / 2 ** 96 * p / 2 ** 96;
            console.log("USDG paid for the three rungs (6 decimals):", got);
            console.log("30 TSLA at the first rung's price:         ", least);
            assertGe(got, least * 9999 / 10000, "paid under the rungs' own prices");
        }
        ticks = new int24[](1);
        ticks[0] = first + 180;
        uint256[] memory fourthEpoch = _epochsPlaced(placed, ticks);
        vm.expectRevert();
        shelf.takeAll(tkey, true, ticks, fourthEpoch, dave);
        assertEq(IERC20(USDG).balanceOf(address(shelf)) + IERC20(TSLA).balanceOf(address(shelf)), 0);
    }

    /// Each tick's epoch, read from the OrderPlaced events the hook wrote while the shelf placed the ladder (never typed).
    function _epochsPlaced(Vm.Log[] memory logs, int24[] memory ticks) internal view returns (uint256[] memory epochs) {
        epochs = new uint256[](ticks.length);
        for (uint256 k; k < ticks.length; ++k) {
            bool found;
            for (uint256 i; i < logs.length; ++i) {
                if (logs[i].emitter != address(hook) || logs[i].topics[0] != IMandate.OrderPlaced.selector) continue;
                (int24 t,, uint256 e,) = abi.decode(logs[i].data, (int24, bool, uint256, uint128));
                if (t == ticks[k]) (epochs[k], found) = (e, true);
            }
            assertTrue(found, "no rung was placed at this tick");
        }
    }

    // ---- item 7: the one-call ceilings, measured (not arithmetic) ----

    function _trySwap(uint256 amount) external returns (uint256) {
        require(msg.sender == address(this));
        _give(TSLA, erin, amount);
        // one prank per call: a prank left open by an attempt that reverts would break the next attempt
        vm.prank(erin);
        IERC20(TSLA).approve(address(gate), amount);
        vm.prank(erin);
        return gate.swap(Currency.wrap(TSLA), Currency.wrap(USDG), amount, 0, erin, block.timestamp);
    }

    function _tryJoinOne(uint256 amount) external returns (uint256) {
        require(msg.sender == address(this));
        _give(TSLA, erin, amount);
        vm.prank(erin);
        IERC20(TSLA).approve(address(door), amount);
        vm.prank(erin);
        (uint256 shares,,) = door.joinOne(tkey, true, amount, 1, erin, block.timestamp);
        return shares;
    }

    /// The largest amount (to 1e15, a thousandth of a TSLA) for which `attempt` does not revert, between 0 and `high`.
    function _ceiling(function(uint256) external returns (uint256) attempt, uint256 high) internal returns (uint256 low) {
        while (high - low > 1e15) {
            uint256 mid = (low + high) / 2;
            uint256 snap = vm.snapshotState();
            bool ok;
            try attempt(mid) returns (uint256) {
                ok = true;
            } catch {}
            vm.revertToState(snap);
            if (ok) low = mid;
            else high = mid;
        }
    }

    /// The most TSLA one call can sell through the pinned live TSLA/USDG pool before what arrives falls under
    /// Chainlink's price less the 2% band. This is the route's ceiling for ENTER (paying TSLA into another pool) and
    /// for SWAP. Logged with the block; the live pool's depth sets it, so it moves with that pool.
    function test_fork_measured_theCeilingOfOneCallThroughTheLiveTSLAPool() public {
        if (!onFork) return;
        uint256 top = this._ceilingOfSwap();
        console.log("ceiling of one swap or entry with TSLA through the live pool (18 decimals):", top);
        console.log("at Robinhood Chain block", forkBlock);
        assertGt(top, 1e18, "the live pool takes less than 1 TSLA inside the band");
        assertLt(top, 1_000e18, "the live pool takes 1,000 TSLA inside the band: the finding no longer holds");
    }

    function _ceilingOfSwap() external returns (uint256) {
        return _ceiling(this._trySwap, 2_000e18);
    }

    function _ceilingOfJoinOne() external returns (uint256) {
        return _ceiling(this._tryJoinOne, 400e18);
    }

    /// The most TSLA one `joinOne` can pay into a Mandate TSLA/USDG pool (width 1,200 ticks, offsetMax 120) before
    /// the door's own swap leaves the pool further than offsetMax from Chainlink and the hook refuses the join. Given
    /// as an amount and against what the pool held, so it carries to a pool of another size.
    function test_fork_measured_theCeilingOfAOneTokenJoin_againstThePoolsSize() public {
        if (!onFork) return;
        _openTsla(5e16);
        uint256 tslaHeld = 400e18 - IERC20(TSLA).balanceOf(alice);
        uint256 usdgHeld = 200_000e6 - IERC20(USDG).balanceOf(alice);
        uint256 poolValue = tslaHeld * _usd(TSLA_USD) / 1e20 + usdgHeld * _usd(USDG_USD) / 1e8; // USD, 6 decimals
        uint256 top = this._ceilingOfJoinOne();
        uint256 topValue = top * _usd(TSLA_USD) / 1e20;
        console.log("the pool holds TSLA (18 decimals):", tslaHeld);
        console.log("the pool holds USDG (6 decimals): ", usdgHeld);
        console.log("the pool's value, USD 6 decimals: ", poolValue);
        console.log("ceiling of one joinOne, TSLA:     ", top);
        console.log("its value, USD 6 decimals:        ", topValue);
        console.log("as parts per 10,000 of the pool:  ", topValue * 10_000 / poolValue);
        console.log("at Robinhood Chain block", forkBlock);
        assertGt(top, 0);
        assertLt(topValue, poolValue, "a one-token join larger than the whole pool passed");
    }

    /// The agent float on the real chain: an agent pays an API in USDG, buys TSLA for its owner at Chainlink's
    /// price, puts dollars in the Mandate USDG/NVDA pool for the owner and takes them out again. Every coin and share
    /// lands in the owner's wallet; the float contract and the agent hold nothing after any step.
    function test_fork_anAgentFloat_paysBuysTSLA_joinsAndLeavesTheNVDAPool_holdingNothing() public {
        if (!onFork) return;
        // the routes a float needs beyond setUp's TSLA -> USDG: USDG -> TSLA for a buy, NVDA -> USDG for a leave's coin part
        PoolKey[] memory hops = new PoolKey[](1);
        hops[0] = route;
        gate.addRoute(Currency.wrap(USDG), hops);
        hops[0] = PoolKey(Currency.wrap(USDG), Currency.wrap(NVDA), 3000, 60, IHooks(address(0)));
        require(PoolId.unwrap(hops[0].toId()) == NVDA_USDG_POOL, "not the live NVDA/USDG pool");
        gate.addRoute(Currency.wrap(NVDA), hops);

        AgentFloat float_ = new AgentFloat(gate);
        address holder = makeAddr("holder");
        address bot = makeAddr("bot");
        address api = makeAddr("api");
        uint256 sid = uint256(PoolId.unwrap(mkey.toId()));
        _give(USDG, holder, 5_000e6);
        vm.startPrank(holder);
        IERC20(USDG).approve(address(float_), type(uint256).max);
        IERC20(TSLA).approve(address(float_), type(uint256).max);
        IERC20(NVDA).approve(address(float_), type(uint256).max);
        hook.approve(address(float_), sid, type(uint256).max);
        uint256 id = float_.open(
            AgentFloat.Terms({
                agent: bot,
                cash: Currency.wrap(USDG),
                expiry: uint40(block.timestamp + 7 days),
                period: 1 days,
                spendCap: 100e6,
                burstWindow: 60,
                burstCap: 10e6,
                tradeCap: 2_000e6,
                tradeMax: 500e6,
                lossCap: 100e6,
                buffer: 1_000e6,
                slipBps: 200, // the gate's own band: the live pools' fee and depth are not ours to tighten here
                anyPayee: false
            })
        );
        float_.setPayee(id, api, true);
        float_.setCoin(id, Currency.wrap(TSLA), true);
        float_.setCoin(id, Currency.wrap(NVDA), true);
        vm.stopPrank();
        uint256 deadline = block.timestamp + 1 hours;

        // pay: 5 USDG to the API, straight from the holder's wallet
        vm.prank(bot);
        float_.pay(id, api, 5e6, keccak256("request 1"));
        assertEq(IERC20(USDG).balanceOf(api), 5e6, "the API was not paid");
        _floatHoldsNothing(float_, bot, sid);

        // buy: 500 USDG of TSLA through the live hookless TSLA/USDG pool, the TSLA to the holder
        vm.prank(bot);
        uint256 tsla = float_.buy(id, Currency.wrap(TSLA), 500e6, 0, deadline);
        uint256 tslaWorth = tsla * _usd(TSLA_USD) / 1e20; // USD, 6 decimals
        console.log("500 USDG bought TSLA:", tsla);
        console.log("its Chainlink worth: ", tslaWorth);
        assertEq(IERC20(TSLA).balanceOf(holder), tsla, "the TSLA is not the holder's");
        assertGe(tslaWorth, 500e6 * 97 / 100, "bought under Chainlink less the band and the fee");
        assertLe(tslaWorth, 500e6 * 101 / 100);
        _floatHoldsNothing(float_, bot, sid);

        // join: 200 USDG into the Mandate USDG/NVDA pool through the door, the shares to the holder
        vm.prank(bot);
        uint256 shares = float_.joinPool(id, mkey, 200e6, 1, deadline);
        assertGt(shares, 0);
        assertEq(hook.balanceOf(holder, sid), shares, "the shares are not the holder's");
        _floatHoldsNothing(float_, bot, sid);

        // leave: all of them back to USDG; the NVDA part is sold through the live NVDA/USDG pool at the floor
        uint256 usdgBefore = IERC20(USDG).balanceOf(holder);
        vm.prank(bot);
        uint256 cash = float_.leavePool(id, mkey, shares, 190e6, deadline);
        console.log("200 USDG joined, then left as USDG:", cash);
        assertEq(IERC20(USDG).balanceOf(holder) - usdgBefore, cash, "the dollars are not the holder's");
        assertEq(hook.balanceOf(holder, sid), 0);
        assertGe(cash * _usd(USDG_USD) / 1e8, 200e6 * 97 / 100, "lost more than the band, the fees and the rounding");
        _floatHoldsNothing(float_, bot, sid);

        (uint256 spendLeft, uint256 tradeLeft,) = float_.left(id);
        assertEq(spendLeft, 95e6);
        console.log("trade cap left, USDG:", tradeLeft);
        console.log("at Robinhood Chain block", forkBlock);
    }

    function _floatHoldsNothing(AgentFloat float_, address bot, uint256 sid) internal view {
        address[2] memory who = [address(float_), bot];
        for (uint256 i; i < 2; ++i) {
            address w = who[i];
            assertEq(IERC20(USDG).balanceOf(w) + IERC20(TSLA).balanceOf(w) + IERC20(NVDA).balanceOf(w), 0, "holds a coin");
            assertEq(hook.balanceOf(w, sid), 0, "holds a share");
        }
    }
}
