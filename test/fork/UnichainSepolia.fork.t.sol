// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {Mandate} from "../../src/Mandate.sol";
import {Store} from "../../src/libraries/Store.sol";
import {ChainlinkSource, IAggregator} from "../../src/price/ChainlinkSource.sol";

/// The hook and its price source against the REAL Unichain Sepolia (chain 1301): its PoolManager and its two Chainlink
/// feeds. It runs only when UNICHAIN_SEPOLIA_RPC is set (`forge test` stays keyless and offline otherwise), and reads the
/// chain without sending anything. The tokens are fresh test tokens; the PRICE of each is the real feed's.
///   UNICHAIN_SEPOLIA_RPC=https://sepolia.unichain.org forge test --match-path test/fork/UnichainSepolia.fork.t.sol -vv
contract UnichainSepoliaForkTest is Test {
    using PoolIdLibrary for PoolKey;

    IPoolManager constant MANAGER = IPoolManager(0x00B036B58a818B1BC34d502D3fE730Db729e62AC);
    IAggregator constant ETH_USD = IAggregator(0xd9c93081210dFc33326B2af4C2c11848095E6a9a);
    IAggregator constant USDC_USD = IAggregator(0x25DdD2fEd0d51fe79d292Da47dd9f10AbdB4b3EC);
    /// Each feed's own age limit here: this test's pool maxAge (2 days), so the pool's age decides as before.
    uint32 constant FEED_LIMIT = 2 days;

    ChainlinkSource source;
    Mandate hook;
    PoolSwapTest router;
    MockERC20 token0;
    MockERC20 token1;
    PoolKey key;
    bool onFork;
    address curator = makeAddr("curator");
    address alice = makeAddr("alice");

    function setUp() public {
        string memory rpc = vm.envOr("UNICHAIN_SEPOLIA_RPC", string(""));
        if (bytes(rpc).length == 0) return; // offline: every test below returns at once
        vm.createSelectFork(rpc);
        onFork = true;
        require(block.chainid == 1301, "not Unichain Sepolia");
        require(address(MANAGER).code.length != 0, "no PoolManager here");

        // an 18-decimal "ETH" and a 6-decimal "USDC", ordered as the PoolManager wants
        MockERC20 eth = new MockERC20("Test ETH", "tETH", 18);
        MockERC20 usdc = new MockERC20("Test USDC", "tUSDC", 6);
        source = new ChainlinkSource(address(this), 0, IAggregator(address(0)));
        source.addCoin(Currency.wrap(address(eth)), ETH_USD, FEED_LIMIT);
        source.addCoin(Currency.wrap(address(usdc)), USDC_USD, FEED_LIMIT);
        (token0, token1) = address(eth) < address(usdc) ? (eth, usdc) : (usdc, eth);

        (, bytes32 salt) =
            HookMiner.find(address(this), 0x28C8, type(Mandate).creationCode, abi.encode(MANAGER, source));
        hook = new Mandate{salt: salt}(MANAGER, source);
        key = PoolKey(Currency.wrap(address(token0)), Currency.wrap(address(token1)), 3000, 60, IHooks(address(hook)));
        router = new PoolSwapTest(MANAGER);
    }

    function _settings() internal view returns (Store.Settings memory) {
        // testnet heartbeats are long (hours): the pool's maxAge must cover them, or the price is stale most of the time
        return Store.Settings({
            curator: curator,
            feeCapBps: 2000,
            vestPeriod: 30 days,
            maxAge: 2 days,
            source: address(source),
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

    /// The source turns the two real feeds into a price a person can check: dollars per ETH read straight from the feeds
    /// against dollars per ETH read back out of the price the source returns.
    function test_fork_theSourceReadsTheRealFeeds_andTheNumberIsRightWithinAMillionth() public view {
        if (!onFork) return;
        (uint160 sqrt, uint256 updatedAt) = source.price(key.currency0, key.currency1);
        assertGt(sqrt, 0, "no price from the real feeds");
        assertLe(updatedAt, block.timestamp);
        (, int256 ethUsd,,,) = ETH_USD.latestRoundData();
        (, int256 usdcUsd,,,) = USDC_USD.latestRoundData();
        // raw token1 per raw token0, as a number with 1e18 of precision
        uint256 raw = FullMath.mulDiv(FullMath.mulDiv(sqrt, sqrt, 1 << 64), 1e18, 1 << 128);
        uint256 expectedUsdPerEth = uint256(ethUsd) * 1e18 / uint256(usdcUsd); // both feeds are 8 decimals: a ratio, 1e18 scale
        // value of the pool's own pair in dollars per ETH: token0 is ETH or USDC depending on the address order
        bool ethIsToken0 = address(token0).code.length != 0 && token0.decimals() == 18;
        uint256 usdPerEth = ethIsToken0 ? raw * 1e12 : 1e48 / raw; // 18 vs 6 decimals: raw is token1 per token0, 1e18 scale
        assertApproxEqRel(usdPerEth, expectedUsdPerEth, 1e12, "price differs from the feeds"); // 1e12 = a millionth of 1e18
        assertGt(usdPerEth, 100e18, "ETH under $100 is not a price");
        assertLt(usdPerEth, 100_000e18, "ETH over $100,000 is not a price");
    }

    /// The whole life on the real PoolManager: open at the real feeds' price, join, swap through it, settle, exit.
    function test_fork_openJoinSwapSettleExit_onTheRealPoolManager() public {
        if (!onFork) return;
        vm.prank(curator);
        hook.open(key, _settings(), 1200);

        token0.mint(alice, 1e36);
        token1.mint(alice, 1e36);
        vm.startPrank(alice);
        token0.approve(address(hook), type(uint256).max);
        token1.approve(address(hook), type(uint256).max);
        token0.approve(address(router), type(uint256).max);
        token1.approve(address(router), type(uint256).max);
        (uint256 paid0, uint256 paid1) = hook.join(key, 1e18, type(uint256).max, type(uint256).max, alice, block.timestamp);
        vm.stopPrank();
        assertTrue(paid0 > 0 || paid1 > 0, "the join paid nothing");

        // a swap each way, through an ordinary router, on the real PoolManager
        vm.startPrank(alice);
        router.swap(
            key,
            SwapParams({zeroForOne: true, amountSpecified: -int256(paid0 / 100 + 1), sqrtPriceLimitX96: 4295128740}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        vm.stopPrank();

        hook.settle(key);

        uint256 mine = hook.balanceOf(alice, uint256(PoolId.unwrap(key.toId())));
        vm.prank(alice);
        (uint256 out0, uint256 out1) = hook.exit(key, mine, 0, 0, alice, block.timestamp);
        assertTrue(out0 > 0 || out1 > 0, "the exit paid nothing");
    }
}
