// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {PoolDonateTest} from "@uniswap/v4-core/src/test/PoolDonateTest.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {V4PoolManagerDeployer} from "hookmate/artifacts/V4PoolManager.sol";
import {Mandate} from "../../src/Mandate.sol";
import {Access0x1Hook} from "../../src/Access0x1Hook.sol";
import {Store} from "../../src/libraries/Store.sol";
import {SettablePrice, ApprovedSources} from "../mocks/PriceSources.sol";

/// A PoolManager, two tokens, an approved price source and the hook at its mined address.
abstract contract Fixture is Test {
    using PoolIdLibrary for PoolKey;

    uint160 constant MASK = 0x28C8;
    uint256 constant NOW = 1_800_000_000;
    int24 constant SPACING = 60;
    uint24 constant FEE = 3000;
    /// Chainlink's price at the start: one for one.
    uint160 constant PRICE_ONE = 2 ** 96;

    IPoolManager manager;
    Mandate hook;
    PoolSwapTest router;
    SettablePrice source;
    ApprovedSources sources;
    MockERC20 token0;
    MockERC20 token1;
    PoolKey key;
    PoolId id;

    address curator = makeAddr("curator");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address stranger = makeAddr("stranger");

    function setUp() public virtual {
        vm.chainId(31337);
        vm.warp(NOW);
        manager = IPoolManager(V4PoolManagerDeployer.deploy(address(this)));
        sources = new ApprovedSources();
        source = new SettablePrice();
        source.set(PRICE_ONE, NOW);
        sources.approve(address(source));

        hook = _newHook();

        MockERC20 a = new MockERC20("Token A", "A", 18);
        MockERC20 b = new MockERC20("Token B", "B", 6);
        (token0, token1) = address(a) < address(b) ? (a, b) : (b, a);
        key = _keyWith(FEE, SPACING);
        id = key.toId();
        router = new PoolSwapTest(manager);
    }

    /// The hook under test, at an address whose bits are its permissions. A suite for the other build of the hook
    /// (Access0x1Hook) is chosen by ROUTED_HOOK, or by overriding this (test/Access0x1Hook.t.sol).
    function _newHook() internal virtual returns (Mandate) {
        // ROUTED_HOOK=1 runs every suite built on this fixture on the other build of the hook (Access0x1Hook, bits 0x28C0):
        //   ROUTED_HOOK=1 forge test --no-match-path 'test/fork/*'
        // The suites that park a token or assert Mandate's own bits are the ones that must then fail (test/Access0x1Hook.t.sol).
        if (vm.envOr("ROUTED_HOOK", false)) {
            (, bytes32 routedSalt) = HookMiner.find(
                address(this), MASK ^ 0x8, type(Access0x1Hook).creationCode, abi.encode(manager, sources)
            );
            return Mandate(address(new Access0x1Hook{salt: routedSalt}(manager, sources)));
        }
        (, bytes32 salt) =
            HookMiner.find(address(this), MASK, type(Mandate).creationCode, abi.encode(manager, sources));
        return new Mandate{salt: salt}(manager, sources);
    }

    function _keyWith(uint24 fee, int24 spacing) internal view returns (PoolKey memory) {
        return PoolKey({
            currency0: Currency.wrap(address(token0)),
            currency1: Currency.wrap(address(token1)),
            fee: fee,
            tickSpacing: spacing,
            hooks: IHooks(address(hook))
        });
    }

    /// Settings a careful curator would choose: 20% cap, 30 days of vesting, a one-hour price.
    function _settings() internal view returns (Store.Settings memory) {
        return Store.Settings({
            curator: curator,
            feeCapBps: 2000,
            vestPeriod: 30 days,
            maxAge: 3600,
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

    function _open() internal {
        vm.prank(curator);
        hook.open(key, _settings(), 1200);
    }

    function _openPool(PoolKey memory k, Store.Settings memory s, int24 width) internal {
        vm.prank(s.curator);
        hook.open(k, s, width);
    }

    /// Gives `who` plenty of both tokens and lets the hook take them.
    function _fund(address who) internal {
        token0.mint(who, 1e36);
        token1.mint(who, 1e36);
        vm.startPrank(who);
        token0.approve(address(hook), type(uint256).max);
        token1.approve(address(hook), type(uint256).max);
        vm.stopPrank();
    }

    function _join(address who, uint256 shares) internal returns (uint256 paid0, uint256 paid1) {
        vm.prank(who);
        return hook.join(key, shares, type(uint256).max, type(uint256).max, who, block.timestamp);
    }

    /// Gives a swapper tokens and lets the test router take them.
    function _fundSwapper(address who) internal {
        token0.mint(who, 1e36);
        token1.mint(who, 1e36);
        vm.startPrank(who);
        token0.approve(address(router), type(uint256).max);
        token1.approve(address(router), type(uint256).max);
        vm.stopPrank();
    }

    /// An exact-input swap through an ordinary router.
    function _swap(address who, bool zeroForOne, uint256 amountIn) internal returns (BalanceDelta) {
        vm.prank(who);
        return router.swap(key, _params(zeroForOne, amountIn), _plain(), "");
    }

    function _params(bool zeroForOne, uint256 amountIn) internal pure returns (SwapParams memory) {
        return SwapParams({
            zeroForOne: zeroForOne,
            amountSpecified: -int256(amountIn),
            sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
        });
    }

    function _plain() internal pure returns (PoolSwapTest.TestSettings memory) {
        return PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false});
    }

    /// Swaps there and back `rounds` times, so the range earns fees and the price ends near where it began.
    function _churn(address who, uint256 amountIn, uint256 rounds) internal {
        for (uint256 i; i < rounds; ++i) {
            BalanceDelta there = _swap(who, true, amountIn);
            _swap(who, false, uint256(uint128(there.amount1())));
        }
    }

    /// Gives the range a fee of `amount` of EACH coin while it holds the price (a donation through v4's own test
    /// router), so the pool holds both coins in earnest once the market has left the range: over D11a's measure (the
    /// other coin worth a grid step or more), where a move still sets a floating price and checks the gap.
    function _feesInBothCoins(uint256 amount) internal {
        PoolDonateTest donor = new PoolDonateTest(manager);
        token0.mint(address(this), amount);
        token1.mint(address(this), amount);
        token0.approve(address(donor), amount);
        token1.approve(address(donor), amount);
        donor.donate(key, amount, amount, "");
    }

    /// Chainlink reports a new price, given as a tick.
    function _chainlinkAt(int24 tick) internal {
        source.set(TickMath.getSqrtPriceAtTick(tick), block.timestamp);
    }

    /// An arbitrageur trades the pool's own price to Chainlink's, as the market would.
    function _arbitrage(address who) internal {
        (uint160 spot,) = _poolPrice();
        uint160 target = source.sqrtPriceX96();
        if (spot == target) return;
        vm.prank(who);
        router.swap(
            key,
            SwapParams({zeroForOne: target < spot, amountSpecified: -1e30, sqrtPriceLimitX96: target}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    function _ratio() internal view returns (uint256 ratio) {
        (, ratio) = hook.ratioOf(key);
    }

    function _exit(address who, uint256 shares) internal returns (uint256 out0, uint256 out1) {
        vm.prank(who);
        return hook.exit(key, shares, 0, 0, who, block.timestamp);
    }

    function _shares(address who) internal view returns (uint256) {
        return hook.balanceOf(who, uint256(PoolId.unwrap(id)));
    }

    function _supply() internal view returns (uint256) {
        return hook.totalSupply(uint256(PoolId.unwrap(id)));
    }

    /// The liquidity of the hook's range inside the PoolManager.
    function _rangeLiquidity() internal view returns (uint128) {
        Store.Book memory b = hook.bookOf(id);
        return StateLibrary.getPositionLiquidity(
            manager, id, keccak256(abi.encodePacked(address(hook), b.lower, b.upper, bytes32(0)))
        );
    }

    function _poolPrice() internal view returns (uint160 sqrtPriceX96, int24 tick) {
        (sqrtPriceX96, tick,,) = StateLibrary.getSlot0(manager, id);
    }
}
