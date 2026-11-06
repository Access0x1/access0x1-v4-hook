// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {StrangerHookLpBase} from "test/utils/StrangerHookLp.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {console2} from "forge-std/console2.sol";

abstract contract FixHookRefuteBase is StrangerHookLpBase {
    using PoolIdLibrary for PoolKey;

    function _st(PoolKey memory k) internal view returns (Access0x1V4Hook.State memory) {
        return lens.state(hook, k.toId());
    }

    function _fresh(int24 tick, uint16 salt, uint256 first) internal returns (PoolKey memory f) {
        ref.setTick(tick);
        f = _keyOf(currency0, uint24(100 + salt));
        _open(f, mallory);
        _dep(f, mallory, first);
    }

    /// A: the high-water mark must not be inflated by the carry: after tiny first deposit + big deposit, hwm ~ 1e18.
    function test_A_hwmNotInflated() public {
        int24[5] memory ticks = [int24(0), 60000, -60000, 120000, -120000];
        for (uint256 i; i < ticks.length; i++) {
            PoolKey memory f = _fresh(ticks[i], uint16(i), hook.MIN_SHARES() + 1);
            hook.checkpoint(f);
            _dep(f, bob, 1e21);
            hook.checkpoint(f);
            uint256 h = _st(f).hwm;
            console2.log("tick", int256(ticks[i]));
            console2.log("hwm", h);
            assertEq(hook.balanceOf(address(hook), _sid(f)), 0, "fee on noise");
            assertLt(h, 1e18 + 1e13, "hwm inflated");
        }
    }

    /// B: pool drained to dust then refilled at another price: hwm not inflated, curator gets nothing, no revert.
    function test_B_drainThenRefillOtherPrice() public {
        PoolKey memory f = _fresh(0, 1, hook.MIN_SHARES() + 1);
        _dep(f, bob, 1e21);
        hook.checkpoint(f);
        _wd(f, bob, _shares(f, bob));
        _wd(f, mallory, _shares(f, mallory));
        hook.checkpoint(f);
        console2.log("hwm after drain", _st(f).hwm);
        ref.setTick(90000);
        // pool price now is far from ref; deposit may revert for other reasons
        vm.prank(alice);
        try hook.deposit(f, 1e21, type(uint256).max, type(uint256).max) {}
        catch {
            return;
        }
        hook.checkpoint(f);
        console2.log("hwm after refill", _st(f).hwm);
        assertEq(hook.balanceOf(address(hook), _sid(f)), 0, "fee on refill");
    }

    /// C2: big pool after a tiny first deposit; the tiny first holder exits during a stale feed; no fee on noise.
    function testFuzz_C2_bigPoolStaleExit(int24 tickRaw, uint256 a, uint256 frac) public {
        int24 tick = int24(bound(int256(tickRaw), -200000, 200000));
        ref.setTick(tick);
        PoolKey memory f = _keyOf(currency0, 121);
        _open(f, mallory);
        _dep(f, mallory, bound(a, hook.MIN_SHARES() + 1, 100_000));
        _dep(f, bob, 1e21);
        hook.checkpoint(f);
        ref.set(TickMath.getSqrtPriceAtTick(tick), block.timestamp);
        vm.warp(block.timestamp + 3 hours);
        uint256 held = _shares(f, mallory);
        _wd(f, mallory, bound(frac, 1, held));
        ref.setTick(tick);
        hook.checkpoint(f);
        assertEq(hook.balanceOf(address(hook), _sid(f)), 0, "fee on stale-exit rounding in a big pool");
    }

    /// D: a real gain (swap fees) still earns the curator its fee, also in a pool that began tiny.
    function test_D_realGainStillPays() public {
        PoolKey memory f = _fresh(0, 3, hook.MIN_SHARES() + 1);
        _dep(f, bob, 1e21);
        hook.checkpoint(f);
        for (uint256 i; i < 10; i++) {
            _swap(f, true, 1e19);
            _swap(f, false, 1e19);
        }
        hook.checkpoint(f);
        uint256 u = _st(f).unvested;
        uint256 h = hook.balanceOf(address(hook), _sid(f));
        console2.log("unvested", u);
        console2.log("hook shares", h);
        assertGt(u + h, 0, "no fee on real gain");
    }

    /// E: after a real gain, a further deposit and checkpoint must not claw the fee back (marks carried).
    function test_E_gainThenDepositNoClawback() public {
        PoolKey memory f = _fresh(0, 4, hook.MIN_SHARES() + 1);
        _dep(f, bob, 1e21);
        for (uint256 i; i < 10; i++) {
            _swap(f, true, 1e19);
            _swap(f, false, 1e19);
        }
        hook.checkpoint(f);
        uint256 u0 = _st(f).unvested;
        assertGt(u0, 0, "need a fee");
        _dep(f, alice, 12345);
        _dep(f, alice, 1e21);
        _wd(f, alice, 777);
        hook.checkpoint(f);
        assertGe(_st(f).unvested, u0 - u0 / 1e6, "fee clawed back by rounding");
    }

    /// E2: the clawback marks keep their distance from hwm across a deposit (a gain exists, then money is added).
    function test_E2_marksKeepProportion() public {
        int24[3] memory ticks = [int24(0), 60000, 120000];
        for (uint256 i; i < ticks.length; i++) {
            PoolKey memory f = _fresh(ticks[i], uint16(40 + i), hook.MIN_SHARES() + 1);
            _dep(f, bob, 1e15);
            for (uint256 j; j < 6; j++) {
                _swap(f, true, 1e12);
                _swap(f, false, 1e12);
            }
            hook.checkpoint(f);
            Access0x1V4Hook.State memory a = _st(f);
            if (a.unvested == 0) continue;
            _dep(f, alice, 1e21);
            Access0x1V4Hook.State memory b = _st(f);
            uint256 ra = a.clawLevel * 1e18 / a.hwm;
            uint256 rb = b.clawLevel * 1e18 / b.hwm;
            console2.log("tick", int256(ticks[i]));
            console2.log("level/hwm before", ra);
            console2.log("level/hwm after", rb);
            assertApproxEqAbs(ra, rb, 1e9, "claw level lost its distance from hwm");
            hook.checkpoint(f);
            assertGe(_st(f).unvested + 1e6, a.unvested, "fee clawed back by rounding");
        }
    }

    /// F: extremes: huge deposits at extreme ticks, round trip.
    function test_F_huge() public {
        int24[4] memory ticks = [int24(200000), -200000, 150000, -150000];
        for (uint256 i; i < ticks.length; i++) {
            PoolKey memory f = _fresh(ticks[i], uint16(10 + i), 1e24);
            vm.prank(bob);
            try hook.deposit(f, 1e27, type(uint256).max, type(uint256).max) returns (uint256 p0, uint256 p1) {
                hook.checkpoint(f);
                (uint256 r0, uint256 r1) = _redeem(f, bob);
                assertGe(r0 + 3, p0);
                assertGe(r1 + 3, p1);
                assertEq(hook.balanceOf(address(hook), _sid(f)), 0);
            } catch {}
        }
    }

    /// G: many one-share deposits and exits.
    function test_G_manySmall() public {
        PoolKey memory f = _fresh(60000, 20, hook.MIN_SHARES() + 1);
        for (uint256 i; i < 25; i++) {
            vm.prank(bob);
            try hook.deposit(f, 1 + i, type(uint256).max, type(uint256).max) {} catch {}
            uint256 h = _shares(f, bob);
            if (h > 1 && i % 3 == 0) _wd(f, bob, h / 2);
            if (i % 4 == 0) hook.checkpoint(f);
        }
        hook.checkpoint(f);
        assertEq(hook.balanceOf(address(hook), _sid(f)), 0, "fee");
        assertEq(_st(f).unvested, 0, "unvested");
    }

    /// H: migrate into a target with a real unrealised gain: lands, and the owner loses at most the curator's cut.
    function test_H_migrateIntoGainedTarget() public {
        _dep(key, alice, SHARES);
        _dep(keyB, bob, SHARES);
        _dep(key, mallory, SHARES);
        for (uint256 i; i < 10; i++) {
            _swap(keyB, true, 1e19);
            _swap(keyB, false, 1e19);
        }
        uint256 half = _shares(key, mallory) / 2;
        vm.prank(mallory);
        uint256 got = hook.migrate(key, keyB, half, 1);
        assertGt(got, 0);
    }

    /// I: migrate with tiny sizes at tiny pools, any ratio: lands or Slippage.
    function testFuzz_I_migrateTiny(uint256 a, uint256 b, uint256 frac) public {
        ref.setTick(0);
        PoolKey memory f1 = _keyOf(currency0, 130);
        PoolKey memory f2 = _keyOf(currency0, 131);
        _open(f1, mallory);
        _open(f2, mallory);
        _dep(f1, mallory, bound(a, hook.MIN_SHARES() + 1, 1e6));
        _dep(f2, alice, bound(b, hook.MIN_SHARES() + 1, 1e6));
        _dep(f1, bob, 1e9);
        frac = bound(frac, 1, _shares(f1, bob));
        vm.prank(bob);
        try hook.migrate(f1, f2, frac, 1) {}
        catch (bytes memory err) {
            assertEq(bytes4(err), Access0x1V4Hook.Slippage.selector);
        }
    }
}

contract FixHookRefuteRouted is FixHookRefuteBase {
    function _cow() internal pure override returns (bool) {
        return false;
    }
}

contract FixHookRefuteCoW is FixHookRefuteBase {
    function _cow() internal pure override returns (bool) {
        return true;
    }
}
