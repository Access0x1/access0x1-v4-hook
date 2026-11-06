// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {StrangerHookLpBase} from "test/utils/StrangerHookLp.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";

/// @notice A tiny first deposit must not make the next depositor pay a performance fee on rounding noise. With no
///         price change a deposit followed by an exit returns what was paid, less a few wei.
abstract contract FixHookLp01Base is StrangerHookLpBase {
    using PoolIdLibrary for PoolKey;

    function _roundTrip(int24 tick, uint256 first, uint256 victim, uint16 salt) internal {
        ref.setTick(tick);
        PoolKey memory fresh = _keyOf(currency0, uint24(100 + salt));
        _open(fresh, mallory);
        vm.prank(mallory);
        hook.deposit(fresh, first, type(uint256).max, type(uint256).max);
        vm.prank(bob);
        (uint256 p0, uint256 p1) = hook.deposit(fresh, victim, type(uint256).max, type(uint256).max);
        hook.checkpoint(fresh);
        (uint256 r0, uint256 r1) = _redeem(fresh, bob);
        assertGe(r0 + 3, p0, "the depositor lost token0 to a fee on no gain");
        assertGe(r1 + 3, p1, "the depositor lost token1 to a fee on no gain");
    }

    function test_aTinyFirstDepositChargesNoFeeOnNoise_atEveryPrice() public {
        int24[6] memory ticks = [int24(0), 60000, -60000, 120000, -120000, -200000];
        for (uint256 i; i < ticks.length; i++) {
            _roundTrip(ticks[i], hook.MIN_SHARES() + 1, 1e21, uint16(i));
        }
    }

    function test_theCuratorGetsNoFeeSharesWhenNothingHappened() public {
        ref.setTick(120000);
        PoolKey memory fresh = _keyOf(currency0, 104);
        _open(fresh, mallory);
        uint256 smallest = hook.MIN_SHARES() + 1;
        vm.prank(mallory);
        hook.deposit(fresh, smallest, type(uint256).max, type(uint256).max);
        vm.prank(bob);
        hook.deposit(fresh, 1e21, type(uint256).max, type(uint256).max);
        hook.checkpoint(fresh);
        Access0x1V4Hook.State memory st = lens.state(hook, fresh.toId());
        assertEq(st.unvested, 0, "a fee was minted with no gain");
        assertEq(hook.balanceOf(address(hook), _sid(fresh)), 0, "fee shares exist with no gain");
    }

    /// @dev Any first deposit, any price, several depositors one after another, no price change: nobody pays a fee.
    function testFuzz_noPriceChange_noFee(int24 tickRaw, uint256 first, uint256 second, uint256 third) public {
        int24 tick = int24(bound(int256(tickRaw), -200000, 200000));
        first = bound(first, hook.MIN_SHARES() + 1, 1e22);
        second = bound(second, 1, 1e22);
        third = bound(third, 1, 1e22);
        ref.setTick(tick);
        PoolKey memory fresh = _keyOf(currency0, 150);
        _open(fresh, mallory);
        vm.prank(mallory);
        hook.deposit(fresh, first, type(uint256).max, type(uint256).max);
        vm.prank(bob);
        try hook.deposit(fresh, second, type(uint256).max, type(uint256).max) {}
        catch {
            return;
        }
        hook.checkpoint(fresh);
        vm.prank(alice);
        try hook.deposit(fresh, third, type(uint256).max, type(uint256).max) {}
        catch {
            return;
        }
        hook.checkpoint(fresh);
        assertEq(hook.balanceOf(address(hook), _sid(fresh)), 0, "fee shares minted with no price change");
        assertEq(lens.state(hook, fresh.toId()).unvested, 0, "unvested fee with no price change");
    }

    /// @dev The pool is drained to its locked dust and filled again: the return of money is not a gain.
    function test_aDrainedPoolTakingMoneyAgainChargesNoFee() public {
        ref.setTick(60000);
        PoolKey memory fresh = _keyOf(currency0, 160);
        _open(fresh, mallory);
        uint256 smallest = hook.MIN_SHARES() + 1;
        _dep(fresh, mallory, smallest);
        _dep(fresh, bob, 1e21);
        hook.checkpoint(fresh);
        _wd(fresh, bob, _shares(fresh, bob));
        hook.checkpoint(fresh);
        (uint256 p0, uint256 p1) = _dep(fresh, alice, 1e21);
        hook.checkpoint(fresh);
        assertEq(hook.balanceOf(address(hook), _sid(fresh)), 0, "fee shares minted with no price change");
        (uint256 r0, uint256 r1) = _redeem(fresh, alice);
        assertGe(r0 + 3, p0, "token0 lost");
        assertGe(r1 + 3, p1, "token1 lost");
    }

    /// @dev Small pools, where rounding is large: an exit followed by a checkpoint, no price change, mints no fee.
    function testFuzz_smallPool_exitThenCheckpoint_noFee(int24 tickRaw, uint256 a, uint256 b, uint256 c) public {
        ref.setTick(int24(bound(int256(tickRaw), -200000, 200000)));
        PoolKey memory fresh = _keyOf(currency0, 180);
        _open(fresh, mallory);
        _dep(fresh, mallory, bound(a, hook.MIN_SHARES() + 1, 200_000));
        vm.prank(bob);
        try hook.deposit(fresh, bound(b, 1, 200_000), type(uint256).max, type(uint256).max) {}
        catch {
            return;
        }
        uint256 held = _shares(fresh, bob);
        if (held == 0) return;
        _wd(fresh, bob, bound(c, 1, held));
        hook.checkpoint(fresh);
        assertEq(hook.balanceOf(address(hook), _sid(fresh)), 0, "fee shares minted with no price change");
        assertEq(lens.state(hook, fresh.toId()).unvested, 0, "unvested fee with no price change");
    }

    /// @dev A sequence the fuzzer found: tiny deposits and exits mixed, where an exit's rounding raised the ratio.
    function test_regression_smallDepositsAndExitsMixed() public {
        uint256[6] memory sizes = [uint256(0), 2, 37771, 1, 134395, 77706274640828846538];
        testFuzz_afterAnySequence_aNewDepositorLosesNothing(-3318601, sizes, 57);
    }

    /// @dev Deposits and exits in any order, any sizes, no price change; then an ordinary depositor joins and leaves at
    ///      once. It gets back what it paid, less rounding: whatever happened before, it is charged no fee on noise.
    function testFuzz_afterAnySequence_aNewDepositorLosesNothing(int24 tickRaw, uint256[6] memory sizes, uint8 order)
        public
    {
        ref.setTick(int24(bound(int256(tickRaw), -200000, 200000)));
        PoolKey memory fresh = _keyOf(currency0, 170);
        _open(fresh, mallory);
        uint256 smallest = hook.MIN_SHARES() + 1;
        _dep(fresh, mallory, bound(sizes[0], smallest, 1e21));
        address[3] memory who = [bob, alice, mallory];
        for (uint256 i = 1; i < 6; i++) {
            address a = who[(order + i) % 3];
            uint256 held = _shares(fresh, a);
            if ((order >> i) & 1 == 1 && held > 1) {
                _wd(fresh, a, bound(sizes[i], 1, held));
            } else {
                vm.prank(a);
                try hook.deposit(fresh, bound(sizes[i], 1, 1e22), type(uint256).max, type(uint256).max) {} catch {}
            }
            if (i % 2 == 0) hook.checkpoint(fresh);
        }
        address victim = makeAddr("victim");
        _fund(victim);
        (uint256 p0, uint256 p1) = _dep(fresh, victim, 1e21);
        hook.checkpoint(fresh);
        (uint256 r0, uint256 r1) = _redeem(fresh, victim);
        assertGe(r0 + 3, p0, "the depositor lost token0 to a fee on no gain");
        assertGe(r1 + 3, p1, "the depositor lost token1 to a fee on no gain");
    }
}

contract FixHookLp01Routed is FixHookLp01Base {
    function _cow() internal pure override returns (bool) {
        return false;
    }
}

contract FixHookLp01CoW is FixHookLp01Base {
    function _cow() internal pure override returns (bool) {
        return true;
    }
}
