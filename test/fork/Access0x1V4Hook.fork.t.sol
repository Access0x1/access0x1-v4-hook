// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {AddressConstants} from "hookmate/constants/AddressConstants.sol";
import {IUniswapV4Router04} from "hookmate/interfaces/router/IUniswapV4Router04.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {ChainlinkReferencePrice, IChainlinkFeed} from "src/ChainlinkReferencePrice.sol";

/// @title Access0x1V4HookForkTest
/// @notice The whole life of a pool on a fork of Unichain Sepolia, against things this repository did not write: the
///         official PoolManager and v4 swap router, Chainlink's live ETH/USD and USDC/USD feeds, and the chain's own WETH
///         and USDC. Nothing is mocked. Run with `./run.sh fork` (FOUNDRY_PROFILE=fork); the offline suite never runs it.
contract Access0x1V4HookForkTest is Test {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    /// @dev The routed mode, 0x28C8, as 00_DeployHook mines it.
    uint160 internal constant FLAGS =
        Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
        | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG;

    string internal list;
    IPoolManager internal manager;
    IUniswapV4Router04 internal router;
    ChainlinkReferencePrice internal price;
    Access0x1V4Hook internal hook;
    Access0x1V4Lens internal lens;
    VolatilityStrategy internal strategy;
    address internal weth;
    address internal usdc;
    PoolKey internal key;
    PoolId internal id;
    address internal curator = makeAddr("curator");
    address internal alice = makeAddr("alice");

    function setUp() public {
        vm.createSelectFork("unichain-sepolia");
        assertEq(block.chainid, 1301, "not Unichain Sepolia");
        list = vm.readFile(string.concat(vm.projectRoot(), "/feeds/1301.json"));
        manager = IPoolManager(AddressConstants.getPoolManagerAddress(block.chainid));
        router = IUniswapV4Router04(payable(AddressConstants.getV4SwapRouterAddress(block.chainid)));
        assertGt(address(manager).code.length, 0, "no official PoolManager");
        assertGt(address(router).code.length, 0, "no official v4 router");

        // Born pricing the chain's list, as 00_DeployHook makes it.
        address[] memory t = vm.parseJsonAddressArray(list, ".register.tokens");
        address[] memory f = vm.parseJsonAddressArray(list, ".register.feeds");
        Currency[] memory tokens = new Currency[](t.length);
        IChainlinkFeed[] memory feeds = new IChainlinkFeed[](t.length);
        for (uint256 i; i < t.length; i++) {
            (tokens[i], feeds[i]) = (Currency.wrap(t[i]), IChainlinkFeed(f[i]));
        }
        price = new ChainlinkReferencePrice(
            address(this),
            IChainlinkFeed(address(0)),
            IChainlinkFeed(vm.parseJsonAddress(list, ".ethUsd")),
            tokens,
            feeds,
            vm.parseJsonBoolArray(list, ".register.inEth")
        );

        // The same mining and the same CREATE2 deployer 00_DeployHook uses on a real chain.
        bytes memory args = abi.encode(manager, price);
        (address predicted, bytes32 salt) =
            HookMiner.find(CREATE2_DEPLOYER, FLAGS, type(Access0x1V4Hook).creationCode, args);
        (bool ok,) = CREATE2_DEPLOYER.call(abi.encodePacked(salt, type(Access0x1V4Hook).creationCode, args));
        require(ok, "CREATE2 failed");
        hook = Access0x1V4Hook(payable(predicted));
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(600, 2);

        weth = vm.parseJsonAddress(list, ".tokens[1].token");
        usdc = vm.parseJsonAddress(list, ".tokens[0].token");
        (address t0, address t1) = weth < usdc ? (weth, usdc) : (usdc, weth);
        key = PoolKey(Currency.wrap(t0), Currency.wrap(t1), 3000, 60, IHooks(address(hook)));
        id = key.toId();
    }

    /// @notice The first test of every hook: the address carries exactly the permissions the hook declares.
    function test_fork_addressCarriesExactlyThePermissions() public view {
        assertEq(uint160(address(hook)) & Hooks.ALL_HOOK_MASK, FLAGS, "address bits are not the permissions");
        assertEq(address(hook.poolManager()), address(manager), "bound to another PoolManager");
    }

    /// @notice Open at Chainlink's price, deposit, swap through the official router, withdraw: every step settles.
    function test_fork_wholeLifeOnRealFeeds() public {
        _open();
        (bool live, uint160 refP,) = lens.price(hook, id);
        assertTrue(live, "Chainlink price is not live on the fork");
        (uint160 sqrtP,,,) = manager.getSlot0(id);
        assertEq(sqrtP, refP, "pool did not open at Chainlink's price");

        uint256 shares = _deposit(alice, 1 ether, 10_000e6);
        assertGt(shares, 0, "no shares");

        // Swap a little WETH for USDC through Uniswap's own v4 router.
        deal(weth, address(this), 0.01 ether);
        IERC20(weth).approve(address(router), type(uint256).max);
        uint256 usdcBefore = IERC20(usdc).balanceOf(address(this));
        router.swapExactTokensForTokens({
            amountIn: 0.01 ether,
            amountOutMin: 0,
            zeroForOne: Currency.unwrap(key.currency0) == weth,
            poolKey: key,
            hookData: "",
            receiver: address(this),
            deadline: block.timestamp + 300
        });
        assertGt(IERC20(usdc).balanceOf(address(this)), usdcBefore, "swap paid nothing");

        // The first deposit leaves 1,000 shares locked for good (no first-depositor inflation); every share alice
        // holds sells, in kind.
        uint256 held = hook.balanceOf(alice, uint256(PoolId.unwrap(id)));
        assertEq(held, shares - 1000, "first deposit did not lock exactly 1,000 shares");
        vm.prank(alice);
        (uint256 out0, uint256 out1) = hook.withdraw(key, held, 0, 0, alice);
        assertGt(out0 + out1, 0, "withdraw returned nothing");
        assertEq(hook.balanceOf(alice, uint256(PoolId.unwrap(id))), 0, "shares left");
    }

    /// @notice Fuzzed over the deposit budget: a deposit never takes more than its budget of either token.
    function testFuzz_fork_depositStaysInBudget(uint256 eth, uint256 dollars) public {
        eth = bound(eth, 0.001 ether, 50 ether);
        dollars = bound(dollars, 10e6, 200_000e6);
        _open();
        uint256 b0 = _balance(weth, alice) + eth;
        uint256 b1 = _balance(usdc, alice) + dollars;
        _deposit(alice, eth, dollars);
        assertLe(b0 - _balance(weth, alice), eth, "took more WETH than the budget");
        assertLe(b1 - _balance(usdc, alice), dollars, "took more USDC than the budget");
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    function _open() internal {
        Access0x1V4Hook.Rules memory r;
        r.curator = curator;
        r.minMove = 60;
        r.feeBps = 1000;
        r.vestPeriod = 7 days;
        r.capStart = type(uint128).max / 4;
        r.capMax = type(uint128).max / 2;
        Access0x1Compass.Bounds memory b;
        b.strategy = address(strategy);
        b.wMin = 600;
        b.wMax = 6000;
        b.oMax = 300;
        b.maxAge = uint24(vm.parseJsonUint(list, ".tokens[0].heartbeat") + 1 hours);
        vm.prank(curator);
        hook.openPool(key, r, b);
    }

    function _balance(address token, address who) internal view returns (uint256) {
        return IERC20(token).balanceOf(who);
    }

    /// @dev Gives `who` the budget, buys the shares it affords (a hundredth under), and returns them.
    function _deposit(address who, uint256 eth, uint256 dollars) internal returns (uint256 shares) {
        deal(weth, who, _balance(weth, who) + eth);
        deal(usdc, who, _balance(usdc, who) + dollars);
        (uint256 a0, uint256 a1) = Currency.unwrap(key.currency0) == weth ? (eth, dollars) : (dollars, eth);
        Access0x1V4Hook.State memory s = lens.state(hook, id);
        (, uint160 sqrtP,) = lens.price(hook, id);
        uint128 l = LiquidityAmounts.getLiquidityForAmounts(
            sqrtP, TickMath.getSqrtPriceAtTick(s.lower), TickMath.getSqrtPriceAtTick(s.upper), a0, a1
        );
        uint256 supply = hook.totalSupply(uint256(PoolId.unwrap(id)));
        uint256 total = lens.liquidity(hook, id);
        shares = (supply == 0 || total == 0 ? l : uint256(l) * supply / total) * 99 / 100;
        vm.assume(shares > 0);
        vm.startPrank(who);
        IERC20(weth).approve(address(hook), type(uint256).max);
        IERC20(usdc).approve(address(hook), type(uint256).max);
        hook.deposit(key, shares, a0, a1);
        vm.stopPrank();
    }
}
