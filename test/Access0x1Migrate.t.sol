// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {HookTestBase} from "./utils/HookTestBase.sol";
import {MockReference} from "./utils/MockReference.sol";
import {MockV3PositionManager, MockWETH9} from "./utils/MockV3PositionManager.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {Access0x1Migrate} from "src/Access0x1Migrate.sol";
import {IV3PositionManager} from "src/interfaces/IV3PositionManager.sol";
import {IAccess0x1Plugin} from "src/IAccess0x1Plugin.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";

/// @title Access0x1MigrateTest
/// @notice A v3-style position comes into a curated pool in one call: principal and fees out, the most shares they buy
///         in, the dust back, the NFT burned; WETH becomes ETH; another pair, too few shares, an expired plan and a
///         stranger's NFT are refused. The position manager here pays exactly what it owes, as the real ones do.
contract Access0x1MigrateTest is HookTestBase {
    using PoolIdLibrary for PoolKey;

    uint160 internal constant FLAGS = 0x28C0;

    Access0x1V4Hook internal hook;
    Access0x1V4Lens internal lens;
    MockReference internal ref;
    VolatilityStrategy internal strategy;
    Access0x1Migrate internal migrate;
    MockWETH9 internal weth;
    MockV3PositionManager internal pm;
    PoolKey internal key; // currency0 / currency1
    PoolKey internal keyN; // native ETH / currency1
    address internal curator;
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    receive() external payable {}

    function setUp() public {
        _deployV4();
        curator = makeAddr("curator");
        ref = new MockReference();
        bytes memory initcode = abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref, false));
        _place(initcode, _flagAddress(FLAGS | (uint160(1) << 20)));
        hook = Access0x1V4Hook(payable(_flagAddress(FLAGS | (uint160(1) << 20))));
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(600, 2);
        migrate = new Access0x1Migrate(lens);
        weth = new MockWETH9();
        pm = new MockV3PositionManager(address(weth));
        key = PoolKey(currency0, currency1, FEE, TICK_SPACING, IHooks(address(hook)));
        keyN = PoolKey(Currency.wrap(address(0)), currency1, FEE, TICK_SPACING, IHooks(address(hook)));
        _open(key);
        _open(keyN);
        // Someone is already in each pool, so the migrating holder is not the first depositor.
        _token(currency0).mint(bob, 1e24);
        _token(currency1).mint(bob, 1e24);
        vm.deal(bob, 1e24);
        vm.startPrank(bob);
        _token(currency0).approve(address(hook), type(uint256).max);
        _token(currency1).approve(address(hook), type(uint256).max);
        hook.deposit(key, 1e21, type(uint256).max, type(uint256).max);
        hook.deposit{value: 1e23}(keyN, 1e21, 1e23, type(uint256).max);
        vm.stopPrank();
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    function _open(PoolKey memory k) internal {
        _openWith(k, address(0));
    }

    function _openWith(PoolKey memory k, address plugin) internal {
        Access0x1V4Hook.Rules memory r;
        r.curator = curator;
        r.plugin = plugin;
        r.minMove = 60;
        r.feeBps = 1000;
        r.vestPeriod = 7 days;
        r.capStart = 1e36;
        r.capMax = 1e36;
        Access0x1Compass.Bounds memory b;
        b.strategy = address(strategy);
        b.wMin = 600;
        b.wMax = 6000;
        b.oMax = 300;
        b.maxAge = 1 hours;
        vm.prank(curator);
        hook.openPool(k, r, b);
    }

    function _token(Currency c) internal pure returns (MockERC20) {
        return MockERC20(Currency.unwrap(c));
    }

    /// @dev A v3 position of alice's in t0/t1: `p0`, `p1` of principal and `f0`, `f1` of fees, backed by real tokens.
    function _position(address t0, address t1, uint256 p0, uint256 p1, uint128 f0, uint128 f1)
        internal
        returns (uint256 id)
    {
        MockERC20(t0).mint(address(pm), p0 + f0);
        MockERC20(t1).mint(address(pm), p1 + f1);
        id = pm.mint(alice, t0, t1, 1e18, p0, p1, f0, f1);
    }

    function _plan(PoolKey memory k, uint256 minShares, address to) internal view returns (bytes memory) {
        return abi.encode(Access0x1Migrate.Plan(hook, k, minShares, block.timestamp + 1 hours, to));
    }

    function _sid(PoolKey memory k) internal pure returns (uint256) {
        return uint256(PoolId.unwrap(k.toId()));
    }

    function _nothingStays() internal view {
        assertEq(_token(currency0).balanceOf(address(migrate)), 0, "token0 stayed");
        assertEq(_token(currency1).balanceOf(address(migrate)), 0, "token1 stayed");
        assertEq(weth.balanceOf(address(migrate)), 0, "weth stayed");
        assertEq(address(migrate).balance, 0, "eth stayed");
        assertEq(hook.balanceOf(address(migrate), _sid(key)), 0, "shares stayed");
        assertEq(hook.balanceOf(address(migrate), _sid(keyN)), 0, "shares stayed");
    }

    // ── tests ────────────────────────────────────────────────────────────────────────────────

    /// @notice One signature: the holder sends the NFT with the plan; the position's whole holding (principal and
    ///         fees) buys the most shares the amounts allow, the dust comes back, the NFT is gone.
    function test_migrate_oneCallBySafeTransfer() public {
        uint256 id = _position(Currency.unwrap(currency0), Currency.unwrap(currency1), 1e20, 7e19, 1e18, 2e18);
        hook.checkpoint(key);
        uint256 expect = lens.sharesFor(hook, key.toId(), 1e20 + 1e18, 7e19 + 2e18);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), expect);
        vm.prank(alice);
        pm.safeTransferFrom(alice, address(migrate), id, _plan(key, expect, address(0)));
        assertEq(hook.balanceOf(alice, _sid(key)), expect, "alice did not get the most shares");
        assertEq(_token(currency0).balanceOf(alice), 1e20 + 1e18 - c0, "the token0 dust did not come back");
        assertEq(_token(currency1).balanceOf(alice), 7e19 + 2e18 - c1, "the token1 dust did not come back");
        vm.expectRevert(MockV3PositionManager.NotOwner.selector);
        pm.ownerOf(id);
        _nothingStays();
    }

    /// @notice A pool's plug-in is code its curator chose, and the hook runs it inside the move while this contract holds
    ///         the holder's dust. It cannot start another move through either door: the guard answers first.
    function test_migrate_aPluginCannotReenterEitherDoor() public {
        ReenteringPlugin plugin = new ReenteringPlugin(migrate, IV3PositionManager(address(pm)));
        PoolKey memory kp = PoolKey(currency0, currency1, FEE + 1, TICK_SPACING, IHooks(address(hook)));
        _openWith(kp, address(plugin));
        vm.prank(bob);
        hook.deposit(kp, 1e21, type(uint256).max, type(uint256).max);
        for (uint8 door = 1; door <= 2; door++) {
            uint256 id = _position(Currency.unwrap(currency0), Currency.unwrap(currency1), 1e20, 7e19, 0, 0);
            hook.checkpoint(kp);
            uint256 expect = lens.sharesFor(hook, kp.toId(), 1e20, 7e19);
            plugin.aim(door);
            vm.prank(alice);
            pm.safeTransferFrom(alice, address(migrate), id, _plan(kp, expect, address(0)));
            assertEq(plugin.door(), 0, "the plug-in was never told: nothing was proved");
            assertEq(
                plugin.failure(),
                ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector,
                "not refused as a re-entry"
            );
        }
        _nothingStays();
    }

    /// @notice Two steps: approve this contract for the NFT, then call; the shares go to whom the plan names.
    function test_migrate_byApprovalToAnotherRecipient() public {
        uint256 id = _position(Currency.unwrap(currency0), Currency.unwrap(currency1), 5e19, 5e19, 0, 0);
        hook.checkpoint(key);
        uint256 expect = lens.sharesFor(hook, key.toId(), 5e19, 5e19);
        uint256 had = hook.balanceOf(bob, _sid(key));
        vm.startPrank(alice);
        pm.approve(address(migrate), id);
        migrate.migrate(
            IV3PositionManager(address(pm)),
            id,
            Access0x1Migrate.Plan(hook, key, expect, block.timestamp + 1 hours, bob)
        );
        vm.stopPrank();
        assertEq(hook.balanceOf(bob, _sid(key)) - had, expect);
        assertEq(hook.balanceOf(alice, _sid(key)), 0);
        _nothingStays();
    }

    /// @notice WETH on the v3 side becomes native ETH in the pool, whichever side WETH sat on.
    function test_migrate_wethBecomesEth() public {
        bool wethFirst = address(weth) < Currency.unwrap(currency1);
        (address t0, address t1) =
            wethFirst ? (address(weth), Currency.unwrap(currency1)) : (Currency.unwrap(currency1), address(weth));
        vm.deal(address(this), 2e20);
        weth.deposit{value: 2e20}();
        weth.transfer(address(pm), 2e20);
        _token(currency1).mint(address(pm), 1e20);
        uint256 id =
            wethFirst ? pm.mint(alice, t0, t1, 1e18, 2e20, 1e20, 0, 0) : pm.mint(alice, t0, t1, 1e18, 1e20, 2e20, 0, 0);
        hook.checkpoint(keyN);
        uint256 expect = lens.sharesFor(hook, keyN.toId(), 2e20, 1e20);
        (uint256 c0,) = lens.cost(hook, keyN.toId(), expect);
        uint256 eth = alice.balance;
        vm.prank(alice);
        pm.safeTransferFrom(alice, address(migrate), id, _plan(keyN, expect, address(0)));
        assertEq(hook.balanceOf(alice, _sid(keyN)), expect, "shares of the ETH pool");
        assertEq(alice.balance - eth, 2e20 - c0, "the ETH dust did not come back as ETH");
        _nothingStays();
    }

    /// @notice A position of another pair is refused and nothing moves; the NFT stays with its holder.
    function test_migrate_refusesAnotherPair() public {
        MockERC20 other = new MockERC20("Other", "OTH", 18);
        uint256 id = _position(address(other), Currency.unwrap(currency1), 1e19, 1e19, 0, 0);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(Access0x1Migrate.PairMismatch.selector, address(other), Currency.unwrap(currency1))
        );
        pm.safeTransferFrom(alice, address(migrate), id, _plan(key, 0, address(0)));
        assertEq(pm.ownerOf(id), alice);
    }

    /// @notice Below the holder's minimum, the move is refused whole.
    function test_migrate_refusesTooFewShares() public {
        uint256 id = _position(Currency.unwrap(currency0), Currency.unwrap(currency1), 1e19, 1e19, 0, 0);
        hook.checkpoint(key);
        uint256 most = lens.sharesFor(hook, key.toId(), 1e19, 1e19);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Access0x1Migrate.TooFewShares.selector, most, most + 1));
        pm.safeTransferFrom(alice, address(migrate), id, _plan(key, most + 1, address(0)));
        assertEq(pm.ownerOf(id), alice);
    }

    /// @notice An expired plan and a stranger's NFT are refused.
    function test_migrate_refusesExpiredAndStranger() public {
        uint256 id = _position(Currency.unwrap(currency0), Currency.unwrap(currency1), 1e19, 1e19, 0, 0);
        bytes memory expired = abi.encode(Access0x1Migrate.Plan(hook, key, 0, block.timestamp - 1, address(0)));
        vm.prank(alice);
        vm.expectRevert(Access0x1Migrate.Expired.selector);
        pm.safeTransferFrom(alice, address(migrate), id, expired);
        vm.prank(bob);
        vm.expectRevert(Access0x1Migrate.NotTheOwner.selector);
        migrate.migrate(
            IV3PositionManager(address(pm)), id, Access0x1Migrate.Plan(hook, key, 0, block.timestamp + 1, address(0))
        );
    }

    /// @notice Over fuzzed holdings: the shares are the most the amounts buy, what the pool took is exactly their cost,
    ///         and the rest came back to the wei.
    function testFuzz_migrate_usesTheMost(uint256 p0, uint256 p1, uint64 f0, uint64 f1) public {
        p0 = bound(p0, 1e15, 1e22);
        p1 = bound(p1, 1e15, 1e22);
        uint256 id = _position(Currency.unwrap(currency0), Currency.unwrap(currency1), p0, p1, f0, f1);
        _swap(key, true, 1e18);
        _swap(key, false, 1e18);
        hook.checkpoint(key);
        uint256 expect = lens.sharesFor(hook, key.toId(), p0 + f0, p1 + f1);
        (uint256 c0, uint256 c1) = lens.cost(hook, key.toId(), expect);
        vm.prank(alice);
        pm.safeTransferFrom(alice, address(migrate), id, _plan(key, expect, address(0)));
        assertEq(hook.balanceOf(alice, _sid(key)), expect);
        assertEq(_token(currency0).balanceOf(alice), p0 + f0 - c0);
        assertEq(_token(currency1).balanceOf(alice), p1 + f1 - c1);
        _nothingStays();
    }
}

/// @dev A pool's plug-in written by the pool's curator. Told what a provider did, with 100,000 gas, it tries to start
///      another move through the door it is aimed at.
contract ReenteringPlugin is IAccess0x1Plugin {
    Access0x1Migrate internal immutable migration;
    IV3PositionManager internal immutable positions;
    uint8 public door; // 0 idle, 1 migrate, 2 onERC721Received
    bytes4 public failure; // the first four bytes of what the attempt reverted with

    constructor(Access0x1Migrate m, IV3PositionManager p) {
        migration = m;
        positions = p;
    }

    function aim(uint8 d) external {
        door = d;
        failure = bytes4(0);
    }

    function onDeposit(PoolId, address, uint256, uint256, uint256) external {
        uint8 d = door;
        if (d == 0) return;
        door = 0;
        Access0x1Migrate.Plan memory plan; // empty: a re-entry never gets past the guard to read it
        if (d == 1) {
            try migration.migrate(positions, 1, plan) {}
            catch (bytes memory r) {
                failure = bytes4(r);
            }
        } else {
            try migration.onERC721Received(address(0), address(0), 1, abi.encode(plan)) {}
            catch (bytes memory r) {
                failure = bytes4(r);
            }
        }
    }

    function onWithdraw(PoolId, address, uint256, uint256, uint256) external {}
    function onMigrate(PoolId, PoolId, address, uint256, uint256) external {}
    function onTransfer(PoolId, address, address, uint256) external {}
}
