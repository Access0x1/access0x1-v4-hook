// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {Fixture} from "./utils/Fixture.sol";
import {Mandate} from "../src/Mandate.sol";
import {Hook} from "../src/Hook.sol";
import {ISources} from "../src/interfaces/IReferencePrice.sol";

/// The fixture with the routed build of the hook in Mandate's place: bits 0x28C0, no swap returns-delta.
abstract contract OnTheRoutedHook is Fixture {
    uint160 constant ROUTED_MASK = 0x28C0;

    function _newHook() internal virtual override returns (Mandate) {
        (, bytes32 salt) = HookMiner.find(
            address(this), ROUTED_MASK, type(Hook).creationCode, abi.encode(manager, sources)
        );
        return Mandate(address(new Hook{salt: salt}(manager, sources)));
    }
}

/// Mandate at the routed bits WITHOUT the refusal of park: the build this hook must never be. Test only.
contract ParksAtRoutedBits is Mandate {
    constructor(IPoolManager manager, ISources sources_) Mandate(manager, sources_) {}

    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p = super.getHookPermissions();
        p.beforeSwapReturnDelta = false;
    }
}

/// What is this hook's own: its bits, the refusal of park, and why that refusal is needed.
contract HookTest is OnTheRoutedHook {
    using PoolIdLibrary for PoolKey;

    address swapper = makeAddr("swapper");

    function setUp() public override {
        super.setUp();
        _open();
        _fund(alice);
        _fund(bob);
        _fundSwapper(swapper);
        _join(alice, 1e18);
    }

    function test_theBitsAreMandatesWithoutTheSwapReturnsDelta() public view {
        assertEq(
            ROUTED_MASK,
            Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
        );
        assertEq(ROUTED_MASK, MASK ^ Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG);
        assertEq(uint160(address(hook)) & Hooks.ALL_HOOK_MASK, ROUTED_MASK);
        Hooks.Permissions memory p = hook.getHookPermissions();
        assertTrue(p.beforeInitialize && p.beforeAddLiquidity && p.beforeSwap && p.afterSwap);
        assertFalse(p.beforeSwapReturnDelta || p.afterSwapReturnDelta);
        assertFalse(Hooks.hasPermission(IHooks(address(hook)), Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG));
    }

    /// A mismatch between bits and callbacks fails silently in v4, so the constructor refuses every other address.
    /// Three flips, each its own test (one mine of a 25 KB creation code is all a test's memory holds): Mandate's own
    /// bits, a callback this hook has (afterSwap) missing, a returns-delta bit it has not (afterSwap's) present.
    function _refusedAt(uint160 wrong) internal {
        (, bytes32 salt) =
            HookMiner.find(address(this), wrong, type(Hook).creationCode, abi.encode(manager, sources));
        vm.expectRevert();
        new Hook{salt: salt}(manager, sources);
    }

    function test_theConstructorRefusesMandatesOwnBits() public {
        _refusedAt(MASK);
    }

    function test_theConstructorRefusesAnAddressWithoutAfterSwap() public {
        _refusedAt(ROUTED_MASK ^ Hooks.AFTER_SWAP_FLAG);
    }

    function test_theConstructorRefusesAnAddressWithAfterSwapReturnsDelta() public {
        _refusedAt(ROUTED_MASK | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG);
    }

    function test_parkIsRefused_withOrWithoutValue() public {
        vm.prank(bob);
        vm.expectRevert(Hook.NoParkingInThisHook.selector);
        hook.park(key, false, 1e15, 0, 0);
        vm.deal(bob, 1 ether);
        vm.prank(bob);
        vm.expectRevert(Hook.NoParkingInThisHook.selector);
        hook.park{value: 1}(key, true, 1e15, 0, 0);
        assertEq(bob.balance, 1 ether);
    }

    /// A pool whose key carries v4's dynamic-fee flag is refused at open, with or without lists: this hook never
    /// returns a fee override.
    function test_aDynamicFeePoolIsRefusedAtOpen() public {
        PoolKey memory k = _keyWith(0x800000, SPACING);
        vm.prank(curator);
        vm.expectRevert(Hook.FixedFeeOnly.selector);
        hook.open(k, _settings(), 1200);
    }

    /// With nothing parked the pool fills every swap whole: what the swapper pays and gets is the pool's own delta.
    function test_aSwapEachWay_isFilledByThePoolAlone() public {
        (uint160 before,) = _poolPrice();
        BalanceDelta d = _swap(swapper, true, 4e14);
        assertEq(d.amount0(), -4e14);
        assertGt(d.amount1(), 0);
        (uint160 mid,) = _poolPrice();
        assertLt(mid, before); // the pool traded: its price moved
        d = _swap(swapper, false, 4e14);
        assertEq(d.amount1(), -4e14);
        assertGt(d.amount0(), 0);
    }

    /// SABOTAGE, kept as a test: the same bits without the refusal. A parked token is matched, the hook returns a
    /// delta, v4 ignores it at an address without the bit, and the swap cannot settle: every swap the other way
    /// reverts while the token is parked. This is the state the refusal of park makes unreachable.
    function test_withoutTheRefusal_oneParkedTokenStopsEverySwapTheOtherWay() public {
        (, bytes32 salt) = HookMiner.find(
            address(this), ROUTED_MASK, type(ParksAtRoutedBits).creationCode, abi.encode(manager, sources)
        );
        hook = Mandate(address(new ParksAtRoutedBits{salt: salt}(manager, sources)));
        key = _keyWith(FEE, SPACING);
        id = key.toId();
        _open();
        _fund(alice);
        _fund(bob);
        _fundSwapper(swapper);
        _join(alice, 1e18);
        _swap(swapper, true, 4e14); // nothing parked: fine
        vm.prank(bob);
        hook.park(key, false, 1e15, 0, 0);
        vm.prank(swapper);
        vm.expectRevert();
        router.swap(key, _params(true, 4e14), _plain(), "");
    }
}
