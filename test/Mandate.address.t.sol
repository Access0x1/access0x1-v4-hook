// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {V4PoolManagerDeployer} from "hookmate/artifacts/V4PoolManager.sol";
import {Mandate} from "../src/Mandate.sol";
import {ISources} from "../src/interfaces/IReferencePrice.sol";

/// The first test of the hook: its address bits are its permissions. A mismatch fails silently in v4
/// (the callback is never called), so the constructor must refuse every address but the right one.
contract MandateAddressTest is Test {
    /// The mask the design computes (the written design plan, section 12).
    uint160 constant MASK = 0x28C8;

    ISources constant SOURCES = ISources(address(0x50));
    IPoolManager manager;

    function setUp() public {
        vm.chainId(31337);
        manager = IPoolManager(V4PoolManagerDeployer.deploy(address(this)));
    }

    function _place(uint160 mask) internal view returns (address where, bytes32 salt) {
        (where, salt) = HookMiner.find(address(this), mask, type(Mandate).creationCode, abi.encode(manager, SOURCES));
    }

    function test_theMaskIsTheSumOfTheFiveFlagsOfTheDesign() public pure {
        assertEq(
            MASK,
            Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG
                | Hooks.AFTER_SWAP_FLAG | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG
        );
    }

    function test_theHookDeploysAtAnAddressWhoseBitsAreTheMask() public {
        (address where, bytes32 salt) = _place(MASK);
        Mandate hook = new Mandate{salt: salt}(manager, SOURCES);
        assertEq(address(hook), where);
        assertEq(uint160(address(hook)) & Hooks.ALL_HOOK_MASK, MASK);
        assertEq(address(hook.poolManager()), address(manager));
    }

    function test_everyAddressBitEqualsTheDeclaredPermission() public {
        (, bytes32 salt) = _place(MASK);
        Mandate hook = new Mandate{salt: salt}(manager, SOURCES);
        Hooks.Permissions memory p = hook.getHookPermissions();
        IHooks h = IHooks(address(hook));
        assertEq(Hooks.hasPermission(h, Hooks.BEFORE_INITIALIZE_FLAG), p.beforeInitialize);
        assertEq(Hooks.hasPermission(h, Hooks.AFTER_INITIALIZE_FLAG), p.afterInitialize);
        assertEq(Hooks.hasPermission(h, Hooks.BEFORE_ADD_LIQUIDITY_FLAG), p.beforeAddLiquidity);
        assertEq(Hooks.hasPermission(h, Hooks.AFTER_ADD_LIQUIDITY_FLAG), p.afterAddLiquidity);
        assertEq(Hooks.hasPermission(h, Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG), p.beforeRemoveLiquidity);
        assertEq(Hooks.hasPermission(h, Hooks.AFTER_REMOVE_LIQUIDITY_FLAG), p.afterRemoveLiquidity);
        assertEq(Hooks.hasPermission(h, Hooks.BEFORE_SWAP_FLAG), p.beforeSwap);
        assertEq(Hooks.hasPermission(h, Hooks.AFTER_SWAP_FLAG), p.afterSwap);
        assertEq(Hooks.hasPermission(h, Hooks.BEFORE_DONATE_FLAG), p.beforeDonate);
        assertEq(Hooks.hasPermission(h, Hooks.AFTER_DONATE_FLAG), p.afterDonate);
        assertEq(Hooks.hasPermission(h, Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG), p.beforeSwapReturnDelta);
        assertEq(Hooks.hasPermission(h, Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG), p.afterSwapReturnDelta);
        assertEq(Hooks.hasPermission(h, Hooks.AFTER_ADD_LIQUIDITY_RETURNS_DELTA_FLAG), p.afterAddLiquidityReturnDelta);
        assertEq(
            Hooks.hasPermission(h, Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG), p.afterRemoveLiquidityReturnDelta
        );
    }

    /// The exit guarantee is in the address: no callback can ever run around a removal of liquidity.
    function test_noRemoveLiquidityBitAndNoAfterAddBit() public pure {
        assertEq(MASK & Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG, 0);
        assertEq(MASK & Hooks.AFTER_REMOVE_LIQUIDITY_FLAG, 0);
        assertEq(MASK & Hooks.AFTER_ADD_LIQUIDITY_FLAG, 0);
        assertEq(MASK & Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG, 0);
    }

    /// A wrong mask fails: every one of the 14 bits is flipped once and the constructor must refuse.
    /// Each bit is mined and deployed in calls of their own (`this.place`, `this.build`): mining 14 salts in one frame runs the
    /// test out of memory (and, metered, out of gas), and a `new` straight after `vm.expectRevert` must be an external call to be checked every time
    /// (forge 1.8.3 with dynamic test linking checked only the first of the 14; toolkit knowledge/foundry/foundry.md).
    function test_aWrongMask_isRefusedForEachOfThe14Bits() public {
        vm.pauseGasMetering(); // 14 salt minings are set-up, not what is measured: metered, they pass the test's gas limit
        uint256 refused;
        for (uint160 bit = 1; bit <= 0x2000; bit <<= 1) {
            (address where, bytes32 salt) = this.place(MASK ^ bit);
            vm.expectRevert(abi.encodeWithSelector(Hooks.HookAddressNotValid.selector, where));
            this.build(salt);
            ++refused;
        }
        assertEq(refused, 14);
    }

    function place(uint160 mask) external view returns (address where, bytes32 salt) {
        return _place(mask);
    }

    function build(bytes32 salt) external returns (address) {
        return address(new Mandate{salt: salt}(manager, SOURCES));
    }

    /// The two masks of the earlier kit are not this hook's mask either.
    function test_theEarlierKitsMasks_areRefused() public {
        uint160[2] memory wrong = [uint160(0x28C0), uint160(0x2888)];
        for (uint256 i; i < wrong.length; ++i) {
            (address where, bytes32 salt) = this.place(wrong[i]);
            vm.expectRevert(abi.encodeWithSelector(Hooks.HookAddressNotValid.selector, where));
            this.build(salt);
        }
    }
}
