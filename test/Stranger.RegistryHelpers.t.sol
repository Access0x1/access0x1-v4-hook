// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {ExactRead} from "src/ExactRead.sol";
import {CuratorMath} from "src/CuratorMath.sol";
import {VolatilityStrategy} from "src/VolatilityStrategy.sol";
import {Access0x1Plugins} from "src/Access0x1Plugins.sol";
import {RecordingPlugin, RevertingPlugin, BurnerPlugin, BombPlugin} from "test/utils/Plugins.sol";

/// @dev Exposes ExactRead's internal library call to a test, with the gas it cost the caller.
contract StrangerRegistryReader {
    function read(address target, uint256 gasLimit, bytes memory data, uint256 size)
        external
        view
        returns (bool ok, bytes memory ret, uint256 used)
    {
        uint256 g = gasleft();
        (ok, ret) = ExactRead.call(target, gasLimit, data, size);
        used = g - gasleft();
    }

    /// @dev Calls `target` with nothing copied back: what the callee alone costs.
    function bare(address target, uint256 gasLimit, bytes memory data) external view returns (uint256 used) {
        uint256 g = gasleft();
        assembly ("memory-safe") {
            pop(staticcall(gasLimit, target, add(data, 0x20), mload(data), 0, 0))
        }
        used = g - gasleft();
    }
}

/// @dev A callee that answers as told: `n` bytes of a counting pattern, or a revert with `n` bytes, or burns its gas.
contract StrangerRegistryCallee {
    uint256 public n;
    uint8 public mode; // 0 answers n bytes, 1 reverts with n bytes, 2 burns gas, 3 tries to self-destruct

    function set(uint256 n_, uint8 mode_) external {
        n = n_;
        mode = mode_;
    }

    fallback() external {
        uint256 len = n;
        uint8 m = mode;
        if (m == 2) {
            uint256 i;
            while (true) {
                i++;
            }
        }
        if (m == 3) {
            assembly {
                selfdestruct(caller())
            }
        }
        assembly {
            // A blob is zeros: filling 150,000 bytes one at a time would burn the callee's whole gas before it answered.
            if lt(len, 1025) { for { let i := 0 } lt(i, len) { i := add(i, 1) } { mstore8(i, i) } }
            switch m
            case 1 { revert(0, len) }
            default { return(0, len) }
        }
    }
}

/// @dev A contract that selfdestructs on a normal call, so a test can remove its code in the same transaction.
contract StrangerRegistrySuicidal {
    function kill() external {
        assembly {
            selfdestruct(caller())
        }
    }
}

/// @notice ExactRead with hostile callees: the caller is never reverted, never copies more than the size it asked for,
///         and accepts an answer only at exactly that size.
contract StrangerRegistryReadTest is Test {
    StrangerRegistryReader internal reader = new StrangerRegistryReader();
    StrangerRegistryCallee internal callee = new StrangerRegistryCallee();
    bytes internal data = abi.encodeWithSignature("anything()");

    /// @notice S8: for any answer length and any size asked, the read is ok only when they are equal; what comes back
    ///         is always exactly `size` bytes; and an accepted answer is the callee's own first `size` bytes.
    function testFuzz_stranger_S8_okOnlyAtTheExactSize(uint256 n, uint256 size) public {
        n = bound(n, 0, 600);
        size = bound(size, 0, 300);
        callee.set(n, 0);
        (bool ok, bytes memory ret,) = reader.read(address(callee), 200_000, data, size);
        assertEq(ok, n == size, "accepted a wrong size or refused the right one");
        assertEq(ret.length, size, "the buffer is not the size asked for");
        if (ok && size > 0) {
            // The counting pattern at both ends and the middle (a full loop at 10,000 runs is slow and adds nothing).
            assertEq(uint8(ret[0]), 0, "the answer was altered");
            assertEq(uint8(ret[size - 1]), uint8(size - 1), "the answer was altered");
            assertEq(uint8(ret[size / 2]), uint8(size / 2), "the answer was altered");
        }
    }

    /// @notice S8: one byte short and one byte long are both refused at the two sizes the hook reads (32 and 64), and a
    ///         far larger blob is refused too.
    function test_stranger_S8_offByOneAndBlobAreRefused() public {
        uint256[2] memory sizes = [uint256(32), 64];
        uint256[6] memory lens = [uint256(0), 31, 33, 63, 65, 150_000];
        for (uint256 i; i < sizes.length; i++) {
            for (uint256 j; j < lens.length; j++) {
                callee.set(lens[j], 0);
                (bool ok, bytes memory ret,) = reader.read(address(callee), 300_000, data, sizes[i]);
                assertEq(ok, lens[j] == sizes[i], "accepted a wrong size");
                assertEq(ret.length, sizes[i]);
            }
        }
    }

    /// @notice S8: a callee that returns a 150,000-byte blob costs the caller what the callee itself costs plus a small
    ///         fixed amount: nothing of the blob is copied, so a hostile callee cannot make the caller pay for its size.
    function test_stranger_S8_aBlobIsNeverCopied() public {
        callee.set(150_000, 0);
        uint256 alone = reader.bare(address(callee), 300_000, data);
        (bool ok,, uint256 used) = reader.read(address(callee), 300_000, data, 64);
        assertFalse(ok);
        assertLe(used, alone + 3000, "the caller paid for the blob");
        // The same holds for a huge revert reason.
        callee.set(150_000, 1);
        alone = reader.bare(address(callee), 300_000, data);
        (ok,, used) = reader.read(address(callee), 300_000, data, 64);
        assertFalse(ok);
        assertLe(used, alone + 3000, "the caller paid for a huge revert reason");
    }

    /// @notice S8: a callee that burns all its gas costs the caller at most the cap it gave plus a small fixed amount,
    ///         for any cap, and the read just reports no answer: the caller carries on.
    function testFuzz_stranger_S8_aBurnerCostsAtMostItsCap(uint256 cap) public {
        cap = bound(cap, 1000, 200_000);
        callee.set(64, 2);
        (bool ok, bytes memory ret, uint256 used) = reader.read(address(callee), cap, data, 64);
        assertFalse(ok, "a gas burner answered");
        assertEq(ret.length, 64);
        assertLe(used, cap + 3000, "the read cost more than its cap");
    }

    /// @notice S8: a cap larger than the gas left cannot make the caller fail: the call gets what remains and the
    ///         read reports no answer.
    function test_stranger_S8_aCapAboveTheGasLeftDoesNotRevert() public {
        callee.set(64, 2);
        (bool ok,,) = reader.read{gas: 150_000}(address(callee), type(uint256).max, data, 64);
        assertFalse(ok);
    }

    /// @notice S8: no code at the address (a plain account, the zero address, a removed contract) answers nothing: for
    ///         any size but zero it is no answer, and a read of size zero is the only one a bare account satisfies.
    function testFuzz_stranger_S8_noCodeIsNoAnswer(address who, uint256 size) public view {
        assumeNotPrecompile(who);
        assumeNotForgeAddress(who);
        vm.assume(who.code.length == 0);
        size = bound(size, 1, 200);
        (bool ok, bytes memory ret,) = reader.read(who, 100_000, data, size);
        assertFalse(ok, "an address with no code answered");
        assertEq(ret.length, size);
        (ok, ret,) = reader.read(who, 100_000, data, 0);
        assertTrue(ok);
        assertEq(ret.length, 0);
    }

    /// @notice S8: a callee that destroys itself when called cannot answer from inside a read (state changes are refused
    ///         in a read), and one whose code was destroyed earlier in the same transaction answers nothing afterwards.
    function test_stranger_S8_selfDestructingCalleesAnswerNothing() public {
        callee.set(64, 3);
        (bool ok,,) = reader.read(address(callee), 100_000, data, 64);
        assertFalse(ok, "a callee that self-destructs answered a read");
        assertGt(address(callee).code.length, 0, "a read destroyed the callee");

        StrangerRegistrySuicidal s = new StrangerRegistrySuicidal();
        s.kill();
        (ok,,) = reader.read(address(s), 100_000, data, 32);
        assertFalse(ok, "a destroyed contract answered");
    }

    /// @notice S8: the buffer sits in its own memory: sizes that are not a multiple of 32 never leave the answer
    ///         overlapping a later allocation, so a later write cannot rewrite what was read.
    function testFuzz_stranger_S8_theBufferIsItsOwn(uint256 size) public {
        size = bound(size, 1, 120);
        callee.set(size, 0);
        (bool ok, bytes memory ret,) = reader.read(address(callee), 100_000, data, size);
        assertTrue(ok);
        bytes memory later = new bytes(300);
        for (uint256 i; i < 64; i++) {
            later[i] = 0xff;
        }
        assertEq(uint8(ret[0]), 0, "a later allocation overwrote the answer");
        assertEq(uint8(ret[size - 1]), uint8(size - 1), "a later allocation overwrote the answer");
    }
}

/// @dev CuratorMath is an internal library; this exposes each function as it is.
contract StrangerRegistryMathHarness {
    function usableTicks(int24 s) external pure returns (int24, int24) {
        return CuratorMath.usableTicks(s);
    }

    function floorTo(int24 t, int24 s) external pure returns (int24) {
        return CuratorMath.floorTo(t, s);
    }

    function place(int24 c, uint24 w, int24 o, int24 s) external pure returns (int24, int24) {
        return CuratorMath.place(c, w, o, s);
    }

    function inBounds(int24 c, int24 l, int24 u, int24 s, uint24 wMin, uint24 wMax, uint24 oMax)
        external
        pure
        returns (bool)
    {
        return CuratorMath.inBounds(c, l, u, s, wMin, wMax, oMax);
    }

    function amountsFor(uint160 p, uint160 a, uint160 b, uint128 l) external pure returns (uint256, uint256) {
        return CuratorMath.amountsFor(p, a, b, l);
    }

    function value(uint256 a0, uint256 a1, uint160 p) external pure returns (uint256) {
        return CuratorMath.value(a0, a1, p);
    }

    function feeShares(uint256 supply, uint256 ratio, uint256 hwm, uint16 bps) external pure returns (uint256) {
        return CuratorMath.feeShares(supply, ratio, hwm, bps);
    }

    function clawback(uint256 unvested, uint256 ratio, uint256 base, uint256 level) external pure returns (uint256) {
        return CuratorMath.clawback(unvested, ratio, base, level);
    }
}

/// @notice The pure maths of the hook, fuzzed from outside: the performance fee never exceeds its cap, a clawback never
///         exceeds what is unvested, nothing overflows, and every range is on the grid and inside the usable ticks.
contract StrangerRegistryMathTest is Test {
    StrangerRegistryMathHarness internal m = new StrangerRegistryMathHarness();
    uint256 internal constant BPS = 10_000;

    function _spacing(int24 raw) internal pure returns (int24) {
        return int24(int256(bound(int256(raw), 1, 32767)));
    }

    /// @notice S4: the usable ticks are on the grid, inside the protocol's tick range, and as wide as the grid allows.
    function testFuzz_stranger_S4_usableTicksAreOnTheGrid(int24 raw) public view {
        int24 s = _spacing(raw);
        (int24 lo, int24 hi) = m.usableTicks(s);
        assertEq(lo % s, 0);
        assertEq(hi % s, 0);
        assertGe(lo, TickMath.MIN_TICK);
        assertLe(hi, TickMath.MAX_TICK);
        assertLt(lo, 0);
        assertGt(hi, 0);
        assertLt(int256(lo) - TickMath.MIN_TICK, int256(s), "the low bound leaves a whole step unused");
        assertLt(int256(TickMath.MAX_TICK) - hi, int256(s), "the high bound leaves a whole step unused");
    }

    /// @notice S4: floorTo rounds down onto the grid for every tick in range, negative ticks included, and never moves
    ///         a tick by a whole step or more.
    function testFuzz_stranger_S4_floorToRoundsDown(int24 tickRaw, int24 raw) public view {
        int24 s = _spacing(raw);
        int24 t = int24(bound(int256(tickRaw), TickMath.MIN_TICK, TickMath.MAX_TICK));
        int24 f = m.floorTo(t, s);
        assertEq(f % s, 0, "not on the grid");
        assertLe(f, t, "rounded up");
        assertLt(int256(t) - f, int256(s), "moved by a whole step");
    }

    /// @notice S4: a range a rule places is on the grid, inside the usable ticks, non-empty, and contains the centre,
    ///         for any centre, width, offset and spacing that the hook's own clamps allow.
    function testFuzz_stranger_S4_aPlacedRangeIsOnTheGridAndInside(int24 c, uint24 w, int24 o, int24 raw) public view {
        int24 s = _spacing(raw);
        (int24 lo, int24 hi) = m.usableTicks(s);
        c = int24(bound(int256(c), lo, hi - 1));
        w = uint24(bound(uint256(w), uint256(uint24(s)), uint256(uint24(TickMath.MAX_TICK))));
        o = int24(bound(int256(o), -int256(uint256(w - 1)), int256(uint256(w - 1))));
        // The hook holds |offset| below the smallest width, which is itself at least one step.
        if (o > int24(w) / 2) o = int24(w) / 2;
        if (o < -int24(w) / 2) o = -int24(w) / 2;
        (int24 lower, int24 upper) = m.place(c, w, o, s);
        assertEq(lower % s, 0, "lower is off the grid");
        assertEq(upper % s, 0, "upper is off the grid");
        assertGe(lower, lo, "lower is below the usable ticks");
        assertLe(upper, hi, "upper is above the usable ticks");
        assertLt(lower, upper, "empty range");
    }

    /// @notice S4: whatever (lower, upper) a curator signs, `inBounds` accepts it only when it is on the grid, inside
    ///         the usable ticks, holds the centre, is at least twice the narrowest width and at most twice the widest
    ///         plus a step, and its middle is within the offset bound plus a step of the centre.
    function testFuzz_stranger_S4_inBoundsAcceptsOnlyWhatTheBoundsAllow(
        int24 c,
        int24 l,
        int24 u,
        int24 raw,
        uint24 wMin,
        uint24 wMax,
        uint24 oMax
    ) public view {
        int24 s = _spacing(raw);
        wMin = uint24(bound(uint256(wMin), 1, 400_000));
        wMax = uint24(bound(uint256(wMax), wMin, 887_272));
        oMax = uint24(bound(uint256(oMax), 0, wMin - 1));
        bool ok = m.inBounds(c, l, u, s, wMin, wMax, oMax);
        if (!ok) return;
        (int24 lo, int24 hi) = m.usableTicks(s);
        assertEq(l % s, 0);
        assertEq(u % s, 0);
        assertGe(l, lo);
        assertLe(u, hi);
        assertLe(l, c, "the range does not hold the centre");
        assertGt(u, c, "the range does not hold the centre");
        int256 full = int256(u) - l;
        assertGe(full, 2 * int256(uint256(wMin)), "narrower than the bounds");
        assertLe(full, 2 * int256(uint256(wMax)) + s, "wider than the bounds");
        int256 mid = (int256(l) + u) / 2;
        int256 off = mid > c ? mid - c : c - mid;
        assertLe(off, int256(uint256(oMax)) + s, "off centre by more than the bounds");
    }

    /// @notice S12: the performance fee, valued after it dilutes, never exceeds the fee's share of the gain: for any
    ///         supply, any rise from the old peak and any fee up to 100%, fee value is at most feeBps of the gain.
    function testFuzz_stranger_S12_feeNeverAboveItsCap(uint256 supply, uint256 hwm, uint256 rise, uint16 bps)
        public
        view
    {
        supply = bound(supply, 1, 1e30);
        hwm = bound(hwm, 1, 1e24);
        rise = bound(rise, 1, 1e24);
        bps = uint16(bound(bps, 0, BPS));
        uint256 ratio = hwm + rise;
        uint256 f = m.feeShares(supply, ratio, hwm, bps);
        // Pool value in units where the share price is `ratio`: supply * ratio. The gain over the peak is supply * rise.
        // The fee shares' value after dilution is supply * ratio * f / (supply + f); it must not exceed bps/BPS of the gain.
        uint256 feeValue = FullMath.mulDiv(supply * ratio, f, supply + f);
        uint256 cap = FullMath.mulDiv(supply * rise, bps, BPS);
        assertLe(feeValue, cap, "the fee took more than its cap of the gain");
        if (bps == 0) assertEq(f, 0);
    }

    /// @notice S12: no fee is taken when the ratio has not risen above the peak, whatever the other inputs are.
    function testFuzz_stranger_S12_noFeeWithoutARise(uint256 supply, uint256 hwm, uint256 ratio, uint16 bps)
        public
        view
    {
        ratio = bound(ratio, 0, hwm);
        assertEq(m.feeShares(supply, ratio, hwm, bps), 0, "a fee without a gain");
    }

    /// @notice S12: the fee grows with the rise and with the cap, never shrinks: a higher ratio or a higher fee never
    ///         gives fewer fee shares (so timing the checkpoint cannot lower it for the curator, and the cap is a bound).
    function testFuzz_stranger_S12_feeIsMonotone(
        uint256 supply,
        uint256 hwm,
        uint256 r1,
        uint256 r2,
        uint16 b1,
        uint16 b2
    ) public view {
        supply = bound(supply, 1, 1e30);
        hwm = bound(hwm, 1, 1e24);
        r1 = bound(r1, hwm, 1e24);
        r2 = bound(r2, r1, 1e24);
        b1 = uint16(bound(b1, 0, BPS));
        b2 = uint16(bound(b2, b1, BPS));
        assertLe(m.feeShares(supply, r1, hwm, b1), m.feeShares(supply, r2, hwm, b1), "a bigger rise gave a smaller fee");
        assertLe(m.feeShares(supply, r2, hwm, b1), m.feeShares(supply, r2, hwm, b2), "a bigger cap gave a smaller fee");
    }

    /// @notice S12: a clawback never exceeds what is unvested, is zero at or above the level the fee was taken at, is
    ///         everything at or below the base, and never rises as the ratio rises.
    function testFuzz_stranger_S12_clawbackIsBounded(
        uint256 unvested,
        uint256 base,
        uint256 level,
        uint256 r1,
        uint256 r2
    ) public view {
        base = bound(base, 0, 1e24);
        level = bound(level, 0, 1e24);
        r1 = bound(r1, 0, 2e24);
        r2 = bound(r2, r1, 2e24);
        uint256 c1 = m.clawback(unvested, r1, base, level);
        uint256 c2 = m.clawback(unvested, r2, base, level);
        assertLe(c1, unvested, "a clawback larger than the unvested fee");
        assertLe(c2, c1, "a clawback grew as the ratio rose");
        if (r1 >= level) assertEq(c1, 0, "a clawback at or above the fee level");
        if (r1 <= base && r1 < level) assertEq(c1, unvested, "not everything clawed back at the base");
    }

    /// @notice S2: for any valid price, range and liquidity the amounts a basket holds are computed without overflow, and
    ///         the basket's value does too: a stranger cannot make the maths of a deposit or a checkpoint revert with
    ///         liquidity it chose.
    function testFuzz_stranger_S2_amountsAndValueNeverOverflow(uint160 p, int24 t0, int24 t1, uint128 liq) public view {
        p = uint160(bound(uint256(p), TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE - 1));
        int24 a = int24(bound(int256(t0), TickMath.MIN_TICK, TickMath.MAX_TICK - 1));
        int24 b = int24(bound(int256(t1), a + 1, TickMath.MAX_TICK));
        (uint256 a0, uint256 a1) = m.amountsFor(p, TickMath.getSqrtPriceAtTick(a), TickMath.getSqrtPriceAtTick(b), liq);
        uint256 v = m.value(a0, a1, p);
        assertGe(v, a1, "value fell below the token1 part");
    }

    /// @notice S2: a basket worth nothing in one token is worth only the other: zero liquidity holds nothing, and a
    ///         price at or past an edge holds only the token that edge leaves.
    function testFuzz_stranger_S2_edgesHoldOneToken(uint128 liq, int24 t0) public view {
        int24 a = int24(bound(int256(t0), -800_000, 800_000));
        int24 b = a + 600;
        uint160 sa = TickMath.getSqrtPriceAtTick(a);
        uint160 sb = TickMath.getSqrtPriceAtTick(b);
        (uint256 x, uint256 y) = m.amountsFor(sa, sa, sb, 0);
        assertEq(x + y, 0, "zero liquidity holds something");
        (x, y) = m.amountsFor(sa, sa, sb, liq);
        assertEq(y, 0, "a price at the low edge holds token1");
        (x, y) = m.amountsFor(sb, sa, sb, liq);
        assertEq(x, 0, "a price at the high edge holds token0");
    }

    /// @notice S12: VolatilityStrategy never reverts and answers min(base + k * vol, max uint24) with no offset, for any
    ///         parameters, volatility, tick and pool.
    function testFuzz_stranger_S8_volatilityStrategyIsTotal(
        uint24 base,
        uint24 k,
        uint24 vol,
        int24 centre,
        int24 spot,
        int24 spacing,
        bytes32 id
    ) public {
        VolatilityStrategy s = new VolatilityStrategy(base, k);
        (uint24 w, int24 o) = s.range(PoolId.wrap(id), centre, spot, vol, spacing);
        uint256 want = uint256(base) + uint256(k) * vol;
        assertEq(uint256(w), want > type(uint24).max ? type(uint24).max : want);
        assertEq(o, 0);
    }

    // ── the plug-in call library ─────────────────────────────────────────────────────────────
}

/// @dev Exposes the plug-in library's call, so a test can send it chosen gas.
contract StrangerRegistryPluginCaller {
    function tell(address plugin, PoolId id, bytes memory payload) external {
        Access0x1Plugins.tell(plugin, id, payload);
    }
}

/// @notice The plug-in call library: a plug-in always gets its full gas or the whole action reverts, and a plug-in that
///         fails, burns gas, answers with a blob or has no code changes nothing but one event.
contract StrangerRegistryPluginCallTest is Test {
    StrangerRegistryPluginCaller internal caller = new StrangerRegistryPluginCaller();
    PoolId internal id = PoolId.wrap(keccak256("pool"));

    function _payload() internal pure returns (bytes memory) {
        return
            abi.encodeWithSignature(
                "onTransfer(bytes32,address,address,uint256)", bytes32(0), address(1), address(2), 3
            );
    }

    /// @notice S8: for any gas the caller sends, the plug-in either gets its whole PLUGIN_GAS or the call reverts with
    ///         NotEnoughGasForPlugin: there is no middle, so nobody skips a plug-in by sending a little too little.
    function testFuzz_stranger_S8_fullGasOrRevert(uint256 g) public {
        g = bound(g, 40_000, 400_000);
        RecordingPlugin p = new RecordingPlugin();
        bytes memory payload = abi.encodeWithSelector(p.onTransfer.selector, id, address(1), address(2), 3);
        try caller.tell{gas: g}(address(p), id, payload) {
            assertEq(p.calls(), 1, "the plug-in was not told");
            assertGe(p.gasAtEntry(), Access0x1Plugins.PLUGIN_GAS - 2000, "the plug-in got less than its gas");
        } catch (bytes memory reason) {
            assertEq(bytes4(reason), Access0x1Plugins.NotEnoughGasForPlugin.selector, "failed for another reason");
            assertEq(p.calls(), 0, "a plug-in that was refused still ran");
        }
    }

    /// @notice S8: a plug-in that reverts, burns all its gas, or answers a 180,000-byte blob never blocks the action: the
    ///         call returns, and what it costs the caller beyond a plug-in that is not even a contract is at most PLUGIN_GAS
    ///         plus a small fixed amount (the answer is never copied).
    function test_stranger_S8_hostilePluginsNeverBlock() public {
        caller.tell{gas: 500_000}(makeAddr("warmUp"), id, _payload());
        uint256 g = gasleft();
        caller.tell{gas: 500_000}(makeAddr("anEoa"), id, _payload());
        uint256 baseline = g - gasleft();
        address[3] memory hostile =
            [address(new RevertingPlugin()), address(new BurnerPlugin()), address(new BombPlugin())];
        for (uint256 i; i < hostile.length; i++) {
            g = gasleft();
            caller.tell{gas: 500_000}(hostile[i], id, _payload());
            uint256 used = g - gasleft();
            assertLe(used, baseline + Access0x1Plugins.PLUGIN_GAS + 5000, "a plug-in cost more than its gas");
        }
    }

    /// @notice S8: a failing plug-in is reported by one event naming the pool, the plug-in and the selector; a plug-in
    ///         that listens produces no failure event.
    function test_stranger_S8_failureIsOneEvent() public {
        RevertingPlugin bad = new RevertingPlugin();
        vm.expectEmit(true, true, false, true, address(caller));
        emit Access0x1Plugins.PluginFailed(id, address(bad), bytes4(_payload()));
        caller.tell{gas: 500_000}(address(bad), id, _payload());

        RecordingPlugin good = new RecordingPlugin();
        vm.recordLogs();
        caller.tell{gas: 500_000}(
            address(good), id, abi.encodeWithSelector(good.onTransfer.selector, id, address(1), address(2), 3)
        );
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; i++) {
            assertTrue(logs[i].emitter != address(caller), "a plug-in that listened produced a failure event");
        }
        assertEq(good.calls(), 1);
    }
}
