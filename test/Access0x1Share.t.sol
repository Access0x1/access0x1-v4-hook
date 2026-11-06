// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {HookTestBase} from "./utils/HookTestBase.sol";
import {MockReference} from "./utils/MockReference.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {Access0x1V4Lens} from "src/Access0x1V4Lens.sol";
import {Access0x1Compass} from "src/Access0x1Compass.sol";
import {Access0x1Share} from "src/Access0x1Share.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";

/// @title Access0x1ShareTest
/// @notice The ERC-20 face of a pool's shares: one for one in and out, the hook's share count unchanged by the wrap,
///         a rebalance never changes a wrapped balance, and the wrapped shares still exit through the hook.
contract Access0x1ShareTest is HookTestBase {
    using PoolIdLibrary for PoolKey;

    uint160 internal constant FLAGS = 0x28C0;

    Access0x1V4Hook internal hook;
    Access0x1V4Lens internal lens;
    MockReference internal ref;
    VolatilityStrategy internal strategy;
    Access0x1Share internal share;
    PoolKey internal key;
    uint256 internal sid;
    address internal curator;
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        _deployV4();
        curator = makeAddr("curator");
        ref = new MockReference();
        bytes memory initcode = abi.encodePacked(type(Access0x1V4Hook).creationCode, abi.encode(manager, ref, false));
        _place(initcode, _flagAddress(FLAGS | (uint160(1) << 20)));
        hook = Access0x1V4Hook(payable(_flagAddress(FLAGS | (uint160(1) << 20))));
        lens = new Access0x1V4Lens();
        strategy = new VolatilityStrategy(600, 2);
        key = PoolKey(currency0, currency1, FEE, TICK_SPACING, IHooks(address(hook)));
        sid = uint256(PoolId.unwrap(key.toId()));
        Access0x1V4Hook.Rules memory r;
        r.curator = curator;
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
        hook.openPool(key, r, b);
        share = new Access0x1Share(hook, key.toId(), "Access0x1 ETH/USDC curated", "a0x1-ETHUSDC");
        MockERC20(Currency.unwrap(currency0)).mint(alice, 1e24);
        MockERC20(Currency.unwrap(currency1)).mint(alice, 1e24);
        vm.startPrank(alice);
        MockERC20(Currency.unwrap(currency0)).approve(address(hook), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(hook), type(uint256).max);
        hook.deposit(key, 1e21, type(uint256).max, type(uint256).max);
        hook.approve(address(share), sid, type(uint256).max);
        vm.stopPrank();
    }

    /// @notice Wrap and unwrap are one for one; the hook's supply of the pool's shares never changes.
    function test_share_oneForOneAndTheSupplyStays() public {
        uint256 supply = hook.totalSupply(sid);
        uint256 held = hook.balanceOf(alice, sid);
        vm.prank(alice);
        share.wrap(4e20, bob);
        assertEq(share.balanceOf(bob), 4e20, "bob did not get the ERC-20");
        assertEq(hook.balanceOf(alice, sid), held - 4e20, "alice's shares did not go in");
        assertEq(hook.balanceOf(address(share), sid), 4e20, "the wrapper does not hold the shares");
        assertEq(hook.totalSupply(sid), supply, "the pool's share supply moved");
        vm.prank(bob);
        share.unwrap(1e20, bob);
        assertEq(share.balanceOf(bob), 3e20);
        assertEq(hook.balanceOf(bob, sid), 1e20, "bob did not get the shares back");
        assertEq(share.totalSupply(), 3e20);
        assertEq(hook.balanceOf(address(share), sid), 3e20);
    }

    /// @notice A rebalance (a move of the range) changes what a wrapped share is worth, never how many there are.
    function test_share_balanceNeverChangesInARebalance() public {
        vm.prank(alice);
        share.wrap(5e20, bob);
        Access0x1V4Hook.State memory before = lens.state(hook, key.toId());
        ref.setTick(-1500);
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 12);
        _swap(key, false, 1);
        Access0x1V4Hook.State memory later = lens.state(hook, key.toId());
        assertEq(later.moves, before.moves + 1, "no move happened (the test proves nothing)");
        assertTrue(later.lower != before.lower, "the range did not move");
        assertEq(share.balanceOf(bob), 5e20, "a wrapped balance changed in a rebalance");
        assertEq(share.totalSupply(), 5e20);
    }

    /// @notice Wrapped shares still leave through the hook: unwrap, then withdraw, in every state.
    function test_share_exitIsStillTheHooks() public {
        vm.prank(alice);
        share.wrap(2e20, bob);
        vm.startPrank(bob);
        share.unwrap(2e20, bob);
        (uint256 a0, uint256 a1) = hook.withdraw(key, 2e20, 0, 0, bob);
        vm.stopPrank();
        assertGt(a0 + a1, 0, "the exit paid nothing");
        assertEq(hook.balanceOf(bob, sid), 0);
    }

    /// @notice Nobody unwraps more than they hold, and the wrapper takes no shares it was not given.
    function test_share_refusesMoreThanHeld() public {
        vm.prank(alice);
        share.wrap(1e20, bob);
        vm.prank(bob);
        vm.expectRevert();
        share.unwrap(1e20 + 1, bob);
        vm.prank(bob);
        vm.expectRevert();
        share.wrap(1, bob); // bob holds no 6909 shares and gave no approval
    }
}
