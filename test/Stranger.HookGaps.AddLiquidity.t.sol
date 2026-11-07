// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {StrategyRegistry} from "src/StrategyRegistry.sol";
import {
    StrangerHookGapsBase,
    StrangerHookGapsRegistry,
    StrangerHookGapsStrategyRegistry
} from "test/utils/StrangerHookGaps.sol";

/// @notice Liquidity added to the pool from OUTSIDE the hook (a router, a vault: anything that calls the PoolManager's
///         modifyLiquidity itself) passes through `beforeAddLiquidity`. The callback is the PoolManager's alone; a
///         close-only pool refuses outside money and still lets everyone out; a credential-gated pool asks its registry
///         about the contract that calls the PoolManager, and a registry that fails counts as "no"; swaps and exits are
///         never asked.
abstract contract StrangerHookGapsLiquidityTests is StrangerHookGapsBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    bytes32 internal constant LP = keccak256("LP");
    int24 internal constant LO = -600;
    int24 internal constant HI = 600;
    /// @dev A refusal costs the registry's capped read (60,000) plus the router's and the PoolManager's work.
    uint256 internal constant GAS_BOUND = 400_000;

    PoolModifyLiquidityTest internal router2;
    StrategyRegistry internal registry;
    StrangerHookGapsStrategyRegistry internal wobbly;
    StrangerHookGapsRegistry internal cred;
    address internal safe = makeAddr("registry safe");
    PoolKey internal kReg; // a registry that can delist the strategy
    PoolKey internal kWob; // a registry that misbehaves on command
    PoolKey internal kCred; // a credential gate

    function setUp() public {
        _setUpGaps();
        router2 = new PoolModifyLiquidityTest(manager);
        address[] memory listed = new address[](1);
        listed[0] = address(strategy);
        registry = new StrategyRegistry(safe, listed);
        wobbly = new StrangerHookGapsStrategyRegistry();
        cred = new StrangerHookGapsRegistry();

        kReg = _key(2500);
        kWob = _key(2600);
        kCred = _key(2700);
        _open(kReg, _rules(curator), _bounds(address(strategy), address(registry)));
        _open(kWob, _rules(curator), _bounds(address(strategy), address(wobbly)));
        Access0x1V4Hook.Rules memory r = _rules(curator);
        r.credential = address(cred);
        r.credentialId = LP;
        _open(kCred, r, _bounds(address(strategy), address(0)));

        cred.set(alice, true);
        _deposit(kReg, alice, 1e21);
        _deposit(kWob, alice, 1e21);
        _deposit(kCred, alice, 1e21);
        _deposit(key, alice, 1e21);
        address[3] memory who = [alice, bob, mallory];
        for (uint256 i; i < 3; i++) {
            vm.startPrank(who[i]);
            for (uint256 j; j < 2; j++) {
                _tok(j == 0 ? currency0 : currency1).approve(address(liquidityRouter), type(uint256).max);
                _tok(j == 0 ? currency0 : currency1).approve(address(router2), type(uint256).max);
            }
            vm.stopPrank();
        }
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    function _params(int256 delta) internal pure returns (ModifyLiquidityParams memory) {
        return ModifyLiquidityParams({tickLower: LO, tickUpper: HI, liquidityDelta: delta, salt: 0});
    }

    function _add(PoolModifyLiquidityTest r, PoolKey memory k, address who, int256 delta) internal {
        vm.prank(who);
        r.modifyLiquidity(k, _params(delta), "");
    }

    function _wrapped(bytes4 callback, bytes memory reason) internal view returns (bytes memory) {
        return abi.encodeWithSelector(
            CustomRevert.WrappedError.selector,
            address(hook),
            callback,
            reason,
            abi.encodeWithSelector(Hooks.HookCallFailed.selector)
        );
    }

    function _refusedAs(bytes4 reason) internal view returns (bytes memory) {
        return _wrapped(IHooks.beforeAddLiquidity.selector, abi.encodeWithSelector(reason));
    }

    /// @dev The liquidity a router holds in the test range (position owner = the router, salt 0).
    function _held(PoolModifyLiquidityTest r, PoolKey memory k) internal view returns (uint128) {
        return manager.getPositionLiquidity(k.toId(), Position.calculatePositionKey(address(r), LO, HI, bytes32(0)));
    }

    /// @dev A refused outside add, as a raw call so the exact refusal and the gas it cost can both be read. The gas is
    ///      a bound on what a hostile registry can make a refusal cost: its own capped read, not the transaction.
    function _refuse(PoolModifyLiquidityTest r, PoolKey memory k, address who, bytes4 reason)
        internal
        returns (uint256 used)
    {
        bytes memory call = abi.encodeWithSignature(
            "modifyLiquidity((address,address,uint24,int24,address),(int24,int24,int256,bytes32),bytes)",
            k,
            _params(1e18),
            ""
        );
        vm.prank(who);
        uint256 g = gasleft();
        (bool ok, bytes memory ret) = address(r).call(call);
        used = g - gasleft();
        assertFalse(ok, "an add that must be refused went through");
        assertEq(ret, _refusedAs(reason), "the refusal is not the one named");
    }

    function _delist() internal {
        vm.prank(safe);
        registry.queue(address(strategy), false);
        vm.warp(block.timestamp + 48 hours);
        registry.execute(address(strategy));
    }

    /// @dev What a pool's money and shares look like from outside, to compare before and after a refused add.
    function _outside(PoolKey memory k, address who) internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                manager.getLiquidity(k.toId()),
                _held(liquidityRouter, k),
                _held(router2, k),
                hook.totalSupply(_sid(k)),
                _tok(currency0).balanceOf(who),
                _tok(currency1).balanceOf(who),
                _claims(currency0),
                _claims(currency1)
            )
        );
    }

    // ── S4: the callback is the PoolManager's alone ──────────────────────────────────────────

    /// @notice A stranger (or any contract, the hook itself, the router, the zero address) who calls
    ///         `beforeAddLiquidity` directly gets the exact NotPoolManager error, whoever it names as `sender`, whatever
    ///         key, and on a pool that is close-only or credential-gated too: the caller check comes before either, so
    ///         the answer never depends on the pool. The same add through the real path goes through on an open pool.
    function test_stranger_S4_beforeAddLiquidityIsTheManagersAloneWhateverThePool() public {
        _delist();
        PoolKey[4] memory ks = [key, kReg, kCred, _key(777)]; // open, close-only, gated, never opened
        address[7] memory callers =
            [mallory, alice, curator, address(hook), address(liquidityRouter), address(0), address(this)];
        bytes memory refusal = abi.encodeWithSelector(Access0x1V4Hook.NotPoolManager.selector);
        for (uint256 i; i < ks.length; i++) {
            for (uint256 j; j < callers.length; j++) {
                for (uint256 s; s < 3; s++) {
                    address named = s == 0 ? callers[j] : (s == 1 ? alice : address(liquidityRouter));
                    vm.prank(callers[j]);
                    (bool ok, bytes memory ret) =
                        address(hook).call(abi.encodeCall(IHooks.beforeAddLiquidity, (named, ks[i], _params(1e18), "")));
                    assertFalse(ok, "a stranger ran the callback");
                    assertEq(ret, refusal, "the refusal is not NotPoolManager");
                }
            }
        }
        // The real path, through the PoolManager, goes through on the open pool.
        _add(liquidityRouter, key, mallory, 1e18);
        assertEq(_held(liquidityRouter, key), 1e18, "the control add did not land");
    }

    /// @notice Whoever calls, whatever they name as sender, with any liquidity delta and any hook data, on any key:
    ///         NotPoolManager, exactly.
    function testFuzz_stranger_S4_beforeAddLiquidityRefusesEveryCaller(
        address caller,
        address named,
        int256 delta,
        bytes calldata data,
        uint8 poolPick
    ) public {
        vm.assume(caller != address(manager));
        PoolKey[4] memory ks = [key, kReg, kCred, keyP];
        vm.prank(caller);
        (bool ok, bytes memory ret) = address(hook)
            .call(abi.encodeCall(IHooks.beforeAddLiquidity, (named, ks[poolPick % 4], _params(delta), data)));
        assertFalse(ok);
        assertEq(ret, abi.encodeWithSelector(Access0x1V4Hook.NotPoolManager.selector));
    }

    // ── S3: close-only through outside liquidity ─────────────────────────────────────────────

    /// @notice After the strategy is delisted, a stranger adding liquidity through a router is refused with the exact
    ///         CloseOnly error, whichever router, and nothing moves (no position, no pool liquidity, no tokens). The
    ///         outside LP who was in before can still collect and remove everything, the hook's LP can still withdraw,
    ///         and swaps still trade.
    function test_stranger_S3_closeOnlyRefusesOutsideMoneyAndNeverBlocksAnExit() public {
        _add(liquidityRouter, kReg, mallory, 1e18); // in before the delisting
        assertEq(_held(liquidityRouter, kReg), 1e18);
        _delist();
        assertTrue(lens.closeOnly(hook, kReg.toId()), "the pool did not close");

        bytes32 before_ = _outside(kReg, mallory);
        vm.prank(mallory);
        vm.expectRevert(_refusedAs(Access0x1V4Hook.CloseOnly.selector));
        liquidityRouter.modifyLiquidity(kReg, _params(1e18), "");
        vm.prank(bob);
        vm.expectRevert(_refusedAs(Access0x1V4Hook.CloseOnly.selector));
        router2.modifyLiquidity(kReg, _params(5e17), "");
        vm.prank(mallory);
        vm.expectRevert(_refusedAs(Access0x1V4Hook.CloseOnly.selector));
        router2.modifyLiquidity(kReg, _params(1), "");
        assertEq(_outside(kReg, mallory), before_, "a refused outside add moved something");
        assertEq(_held(liquidityRouter, kReg), 1e18);

        // The pool's own deposit is refused by the same rule (the control that the delisting is the cause).
        vm.prank(bob);
        vm.expectRevert(Access0x1V4Hook.CloseOnly.selector);
        hook.deposit(kReg, 1e18, type(uint256).max, type(uint256).max);

        // Exits: the outside LP collects (no liquidity change) and removes the whole position; the hook's LP leaves.
        uint256 m0 = _tok(currency0).balanceOf(mallory);
        uint256 m1 = _tok(currency1).balanceOf(mallory);
        _add(liquidityRouter, kReg, mallory, 0);
        _add(liquidityRouter, kReg, mallory, -1e18);
        assertEq(_held(liquidityRouter, kReg), 0, "the outside LP could not remove its liquidity");
        assertGt(
            _tok(currency0).balanceOf(mallory) + _tok(currency1).balanceOf(mallory), m0 + m1, "no tokens came back"
        );
        (uint256 o0, uint256 o1) = _withdraw(kReg, alice, _shares(kReg, alice));
        assertGt(o0 + o1, 0, "the hook's LP could not leave");

        // Swaps are not asked about anything.
        _nextBlock();
        _swap(kReg, true, 1e15);
        _swap(kReg, false, 1e15);
    }

    /// @notice A strategy registry that reverts, burns its gas, answers 96 bytes or lists nothing closes the pool the
    ///         same way: outside money is refused with CloseOnly (never an out-of-gas, never admitted), and exits and
    ///         swaps still work. When the registry lists the strategy again the pool takes outside money again.
    function test_stranger_S3_aRegistryThatFailsClosesThePoolAndNothingElse() public {
        _add(liquidityRouter, kWob, mallory, 1e18);
        uint8[4] memory modes = [1, 2, 3, 4];
        for (uint256 i; i < modes.length; i++) {
            wobbly.setMode(modes[i]);
            assertTrue(lens.closeOnly(hook, kWob.toId()), "a failing registry did not close the pool");
            bytes32 before_ = _outside(kWob, bob);
            uint256 used = _refuse(router2, kWob, bob, Access0x1V4Hook.CloseOnly.selector);
            assertLt(used, GAS_BOUND, "a registry made the refusal cost more than its capped read");
            assertEq(_outside(kWob, bob), before_, "a refused outside add moved something");
            _nextBlock();
            _swap(kWob, i % 2 == 0, 1e15);
        }
        // An exit through the worst of them.
        wobbly.setMode(3);
        _add(liquidityRouter, kWob, mallory, -1e18);
        (uint256 o0, uint256 o1) = _withdraw(kWob, alice, _shares(kWob, alice));
        assertGt(o0 + o1, 0, "the hook's LP could not leave while the registry burned its gas");
        // Listed again: open again.
        wobbly.setMode(0);
        assertFalse(lens.closeOnly(hook, kWob.toId()));
        _add(router2, kWob, bob, 1e18);
        assertEq(_held(router2, kWob), 1e18, "an open pool refused outside money");
    }

    // ── S4: the credential gate through outside liquidity ────────────────────────────────────

    /// @notice On a gated pool the registry is asked about the contract that calls the PoolManager. A router the
    ///         registry does not know is refused with NotCredentialed, even when the account behind it is credentialed;
    ///         a router it knows is admitted; take the credential away and it is refused again. The same call on a pool
    ///         with no gate goes through for the same router (the gate is the cause). Nothing moves on a refusal.
    function test_stranger_S4_gatedPoolAsksTheRegistryAboutTheContractThatCallsTheManager() public {
        // alice holds the credential herself; the router she uses does not.
        bytes32 before_ = _outside(kCred, alice);
        vm.prank(alice);
        vm.expectRevert(_refusedAs(Access0x1V4Hook.NotCredentialed.selector));
        liquidityRouter.modifyLiquidity(kCred, _params(1e18), "");
        vm.prank(mallory);
        vm.expectRevert(_refusedAs(Access0x1V4Hook.NotCredentialed.selector));
        router2.modifyLiquidity(kCred, _params(1e18), "");
        assertEq(_outside(kCred, alice), before_, "a refused outside add moved something");

        // The same router on a pool with no gate is admitted.
        _add(liquidityRouter, key, mallory, 1e18);
        assertEq(_held(liquidityRouter, key), 1e18);

        // A router the registry knows is admitted; revoked, it is refused again.
        cred.set(address(router2), true);
        _add(router2, kCred, alice, 1e18);
        assertEq(_held(router2, kCred), 1e18, "a credentialed router was refused");
        cred.set(address(router2), false);
        vm.prank(alice);
        vm.expectRevert(_refusedAs(Access0x1V4Hook.NotCredentialed.selector));
        router2.modifyLiquidity(kCred, _params(1e18), "");
        assertEq(_held(router2, kCred), 1e18);
        // What it already put in can still be taken out: the gate is on adding only.
        _add(router2, kCred, alice, -1e18);
        assertEq(_held(router2, kCred), 0, "an uncredentialed router could not take its liquidity out");
    }

    /// @notice A credential registry that reverts, burns its gas or answers 96 bytes counts as "no credential":
    ///         outside money is refused with NotCredentialed (never out of gas, never admitted). Swaps by anyone and
    ///         the exit of a hook LP whose own credential is gone and whose registry is broken both still work.
    function test_stranger_S3_aBrokenRegistryRefusesOutsideMoneyButNeverASwapOrAnExit() public {
        cred.set(address(router2), true);
        uint8[3] memory modes = [1, 2, 3];
        for (uint256 i; i < modes.length; i++) {
            cred.setMode(modes[i]);
            bytes32 before_ = _outside(kCred, alice);
            uint256 used = _refuse(router2, kCred, alice, Access0x1V4Hook.NotCredentialed.selector);
            assertLt(used, GAS_BOUND, "a registry made the refusal cost more than its capped read");
            assertEq(_outside(kCred, alice), before_, "a refused outside add moved something");
            _nextBlock();
            _swap(kCred, i % 2 == 0, 1e15); // this test contract is on no list
            _swap(kCred, i % 2 != 0, 1e15);
        }
        cred.set(alice, false);
        (uint256 o0, uint256 o1) = _withdraw(kCred, alice, _shares(kCred, alice));
        assertGt(o0 + o1, 0, "an LP whose credential is gone could not leave");
        // Working again, the same router is admitted: the refusals above were the broken registry.
        cred.setMode(0);
        _add(router2, kCred, alice, 1e18);
        assertEq(_held(router2, kCred), 1e18);
    }
}

/// @dev The routed hook (0x28C0).
contract StrangerHookGapsLiquidityRoutedTest is StrangerHookGapsLiquidityTests {
    function _cow() internal pure override returns (bool) {
        return false;
    }
}

/// @dev The CoW hook (0x2888).
contract StrangerHookGapsLiquidityCowTest is StrangerHookGapsLiquidityTests {
    function _cow() internal pure override returns (bool) {
        return true;
    }
}
