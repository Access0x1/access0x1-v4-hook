// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Vm} from "forge-std/Vm.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {CuratorMath} from "src/CuratorMath.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {StrangerHookCuratorBase} from "test/utils/StrangerHookCurator.sol";

/// @notice The curator's performance fee against a stranger who may call `checkpoint` whenever they like: the fee is
///         never above its cap, the high-water mark never falls, nothing is charged without a gain, vesting cannot be
///         hurried, a clawback cannot be dodged, and timing a deposit or an exit around a poke earns nothing.
contract StrangerHookCuratorFeeTest is StrangerHookCuratorBase {
    using PoolIdLibrary for PoolKey;

    bytes32 internal constant FEE_TOPIC = keccak256("PerformanceFee(bytes32,uint256,uint256)");
    uint256 internal constant BPS = 10_000;

    function setUp() public {
        _setUpHook();
        _deposit(key, alice, 1e21);
        hook.checkpoint(key); // the first checkpoint with shares sets the mark and charges nothing
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    /// @dev A poke by a stranger. Returns the performance fee it minted (0 if none) and the ratio it used.
    function _poke() internal returns (uint256 fee, uint256 ratio) {
        vm.recordLogs();
        vm.prank(mallory);
        hook.checkpoint(key);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].topics[0] == FEE_TOPIC && logs[i].emitter == address(hook)) {
                (fee, ratio) = abi.decode(logs[i].data, (uint256, uint256));
            }
        }
    }

    /// @dev Pokes and checks, from the outside, everything a poke may and may not do to the fee books.
    function _pokeChecked() internal returns (uint256 fee) {
        uint256 hwm0 = _st(key).hwm;
        uint256 supply0 = hook.totalSupply(_sid(key));
        uint16 bps = lens.rules(hook, id).feeBps;
        uint256 ratio;
        (fee, ratio) = _poke();
        uint256 hwm1 = _st(key).hwm;
        assertGe(hwm1, hwm0, "the high-water mark fell");
        if (fee > 0) {
            assertGt(ratio, hwm0 + hook.RATIO_DEADBAND(), "a fee without a gain above the mark");
            assertEq(hwm1, ratio, "the mark did not rise to the ratio that was charged");
            // The ratio the hook charged on is the one Chainlink's price gives (the lens reads it independently).
            assertEq(lens.ratio(hook, id), ratio, "the hook charged on a ratio that is not Chainlink's");
            // shares/(supply) of the pool is at most feeBps of (ratio - mark)/ratio, exactly as the cap says
            assertLe(fee * BPS * ratio, supply0 * uint256(bps) * (ratio - hwm0), "the fee is above its cap");
            assertEq(hook.totalSupply(_sid(key)), supply0 + fee, "the fee shares are not exactly what was minted");
        } else {
            assertLe(hook.totalSupply(_sid(key)), supply0, "shares were minted with no fee event");
        }
    }

    function _gain(uint256 n, uint256 amount) internal {
        _churn(key, n, amount);
    }

    // ── S12: the cap, the mark, no fee without a gain ────────────────────────────────────────

    /// @notice A pool that has earned nothing pays nothing, however often and whenever a stranger pokes it.
    function test_stranger_S12_noGainNoFeeHoweverOftenItIsPoked() public {
        for (uint256 i; i < 6; i++) {
            assertEq(_pokeChecked(), 0);
            _nextBlock();
        }
        vm.warp(block.timestamp + 30 days);
        assertEq(_pokeChecked(), 0);
        assertEq(_st(key).unvested, 0);
        assertEq(_shares(key, curator), 0);
    }

    /// @notice What a gain pays is exactly capped: at most the pool's rate of the gain above the mark, and the mark
    ///         rises to the ratio charged, so the same gain is never charged twice however often it is poked.
    function test_stranger_S12_aGainIsChargedOnceAndAtMostTheCap() public {
        _gain(25, 1e19);
        uint256 fee = _pokeChecked();
        assertGt(fee, 0, "no fee on a real gain");
        for (uint256 i; i < 4; i++) {
            assertEq(_pokeChecked(), 0, "the same gain was charged twice");
        }
        assertEq(_st(key).unvested, fee);
    }

    /// @notice Fee never above its cap, mark never falling, nothing charged without a gain: through a random life of
    ///         swaps, Chainlink moves, time, other people's deposits and exits, share transfers and a stranger's pokes.
    /// forge-config: default.fuzz.runs = 500
    function testFuzz_stranger_S12_theFeeBooksHoldThroughARandomLife(uint256 seed) public {
        for (uint256 i; i < 10; i++) {
            seed = uint256(keccak256(abi.encode(seed, i)));
            _lifeStep(seed);
            _pokeChecked();
        }
        // The curator's whole claim, vested and not, is at most the cap's share of the pool.
        uint256 supply = hook.totalSupply(_sid(key));
        uint256 claim = _shares(key, curator) + _st(key).unvested;
        uint256 cap = lens.rules(hook, id).feeBps;
        assertLe(claim * BPS, supply * cap, "the curator's claim is above the cap's share of the pool");
    }

    function _lifeStep(uint256 seed) internal {
        uint256 op = seed % 7;
        uint256 amt = 1e16 + (seed >> 8) % 3e19;
        if (op == 0) {
            _swapSafe(key, (seed >> 20) % 2 == 0, amt);
        } else if (op == 1) {
            _nextBlock();
            ref.setAllTick(int24(int256((seed >> 30) % 2400)) - 1200);
        } else if (op == 2) {
            vm.warp(block.timestamp + (seed >> 40) % 4 days);
        } else if (op == 3) {
            vm.prank(bob);
            try hook.deposit(key, 2000 + amt, type(uint256).max, type(uint256).max) {} catch {}
        } else if (op == 4) {
            uint256 have = _shares(key, bob);
            if (have > 0) _withdraw(key, bob, 1 + (seed >> 50) % have);
        } else if (op == 5) {
            uint256 part = _shares(key, alice) / (2 + (seed >> 60) % 5);
            vm.prank(alice);
            hook.transfer(bob, _sid(key), part);
        } else {
            for (uint256 j; j < 6; j++) {
                _swapSafe(key, j % 2 == 0, amt);
            }
        }
    }

    function _swapSafe(PoolKey memory k, bool zeroForOne, uint256 amount) internal {
        try swapRouter.swap(
            k,
            SwapParams(zeroForOne, -int256(amount % 1e19 + 1), zeroForOne ? MIN_PRICE_LIMIT : MAX_PRICE_LIMIT),
            PoolSwapTest.TestSettings(false, false),
            ""
        ) {}
            catch {}
    }

    // ── S12: poking at a peak ────────────────────────────────────────────────────────────────

    /// @notice A stranger pokes at the top, and then the gain goes away: what the curator keeps is only the part that
    ///         had already vested (time passed, not the stranger's choosing), and the rest of the fee is burned back
    ///         to the pool by the next poke.
    function test_stranger_S12_aPokeAtAPeakKeepsOnlyWhatVestedWhenTheGainIsGone() public {
        _gain(25, 1e19);
        uint256 fee = _pokeChecked();
        assertGt(fee, 0);
        uint256 supplyAtPeak = hook.totalSupply(_sid(key));
        vm.warp(block.timestamp + 1 hours);
        _nextBlock();
        ref.setAllTick(-3000); // the price runs away: the range is worth less than holding
        assertLt(lens.ratio(hook, id), _st(key).clawLevel, "the gain did not go away");
        _pokeChecked();
        uint256 kept = _shares(key, curator);
        assertLe(kept, fee * (1 hours + 12) / 7 days + 1, "more vested than the time allows");
        assertLt(_st(key).unvested, fee, "nothing was burned back");
        assertLt(hook.totalSupply(_sid(key)), supplyAtPeak, "the burned fee shares left the supply");
        // Poked again at the same low price: nothing more is burned, nothing is charged.
        uint256 supply = hook.totalSupply(_sid(key));
        _pokeChecked();
        assertEq(hook.totalSupply(_sid(key)), supply, "a second poke at the same price burned or minted");
    }

    /// @notice The fee cannot be vested faster by poking: at no moment does the curator hold more than the time allows,
    ///         whatever schedule of pokes a stranger keeps; a poke in the block that charged the fee vests nothing;
    ///         and at the end of the vesting period the curator holds exactly the fee.
    /// forge-config: default.fuzz.runs = 500
    function testFuzz_stranger_S12_pokingNeverHurriesVesting(uint256 seed) public {
        _gain(25, 1e19);
        uint256 fee = _pokeChecked();
        assertGt(fee, 0);
        uint256 t0 = block.timestamp;
        uint256 period = lens.rules(hook, id).vestPeriod;
        _poke();
        assertEq(_shares(key, curator), 0, "the fee vested in the block it was charged");
        uint256 t = t0;
        for (uint256 i; i < 6; i++) {
            seed = uint256(keccak256(abi.encode(seed, i)));
            t += 1 + seed % (period / 5);
            vm.warp(t);
            _poke();
            uint256 allowed = t >= t0 + period ? fee : fee * (t - t0) / period;
            assertLe(_shares(key, curator), allowed, "vested faster than time allows");
            assertEq(_shares(key, curator) + _st(key).unvested, fee, "the fee shares went missing");
        }
        vm.warp(t0 + period);
        _poke();
        assertEq(_shares(key, curator), fee, "the whole fee did not vest at the end");
        assertEq(_st(key).unvested, 0);
    }

    /// @notice The fee shares waiting to vest, and the curator's vested shares, are out of a stranger's reach: no
    ///         transfer, no allowance, no operator of the stranger's making moves them.
    function test_stranger_S1_unvestedAndVestedFeeSharesCannotBeTaken() public {
        _gain(25, 1e19);
        uint256 fee = _pokeChecked();
        assertGt(fee, 0);
        uint256 sid = _sid(key);
        vm.startPrank(mallory);
        vm.expectRevert();
        hook.transferFrom(address(hook), mallory, sid, 1);
        vm.expectRevert();
        hook.transfer(mallory, sid, 1);
        hook.setOperator(address(hook), true); // makes the stranger's own account the hook's operator, which is nothing
        vm.expectRevert();
        hook.transferFrom(address(hook), mallory, sid, 1);
        vm.stopPrank();
        vm.warp(block.timestamp + 7 days);
        _poke();
        assertEq(_shares(key, curator), fee);
        vm.prank(mallory);
        vm.expectRevert();
        hook.transferFrom(curator, mallory, sid, 1);
        assertEq(_shares(key, mallory), 0);
        assertEq(hook.balanceOf(address(hook), sid), 0);
    }

    // ── S10 and S12: timing a deposit or an exit around a poke ───────────────────────────────

    /// @notice Deposit just before the fee is charged, poke, withdraw just after: the round trip never pays more than
    ///         it cost (valued at Chainlink's price), and the holder who stayed is paid exactly what they would have been
    ///         paid had the round trip never happened (to a few units of rounding).
    /// forge-config: default.fuzz.runs = 500
    function testFuzz_stranger_S12_aRoundTripAroundAPokeEarnsNothingAndCostsNoOneElse(uint256 shares, uint8 churns)
        public
    {
        shares = bound(shares, 2000, 1e22);
        _gain(5 + churns % 25, 1e19);
        uint256 snap = vm.snapshotState();
        uint256 sid = _sid(key);

        vm.prank(bob);
        (uint256 in0, uint256 in1) = hook.deposit(key, shares, type(uint256).max, type(uint256).max);
        _poke();
        uint256 mine = _shares(key, bob);
        (uint256 out0, uint256 out1) = _withdraw(key, bob, mine);
        uint256 p = _chainlinkPriceX96();
        assertLe(_valueOf(out0, out1, p), _valueOf(in0, in1, p), "a round trip around a poke made money");
        (uint256 a0, uint256 a1) = _withdraw(key, alice, _shares(key, alice));
        uint256 withRoundTrip = _valueOf(a0, a1, p);
        assertGt(sid, 0);

        vm.revertToState(snap);
        (a0, a1) = _withdraw(key, alice, _shares(key, alice));
        uint256 without = _valueOf(a0, a1, p);
        assertGe(withRoundTrip + 2, without, "the round trip took value from the holder who stayed");
    }

    function _chainlinkPriceX96() internal view returns (uint256 px) {
        (, uint160 sqrtP,) = lens.price(hook, id);
        px = uint256(sqrtP);
    }

    /// @dev Value in token1 at a sqrt price, by the same maths as the hook's own (CuratorMath is a public library).
    function _valueOf(uint256 a0, uint256 a1, uint256 sqrtP) internal pure returns (uint256) {
        // forge-lint: disable-next-line(unsafe-typecast)
        return CuratorMath.value(a0, a1, uint160(sqrtP));
    }

    /// @notice Moving shares between accounts around a poke changes nothing about the fee books: the fee, the mark and
    ///         the unvested amount are the same with or without the transfers.
    function test_stranger_S12_shareTransfersAroundAPokeDoNotChangeTheFee() public {
        _gain(25, 1e19);
        uint256 snap = vm.snapshotState();
        uint256 half = _shares(key, alice) / 2;
        vm.prank(alice);
        hook.transfer(mallory, _sid(key), half);
        uint256 f1 = _pokeChecked();
        vm.prank(mallory);
        hook.transfer(alice, _sid(key), half);
        bytes32 books1 = keccak256(abi.encode(_st(key).hwm, _st(key).unvested, hook.totalSupply(_sid(key))));
        vm.revertToState(snap);
        uint256 f2 = _pokeChecked();
        bytes32 books2 = keccak256(abi.encode(_st(key).hwm, _st(key).unvested, hook.totalSupply(_sid(key))));
        assertEq(f1, f2, "transfers changed the fee");
        assertEq(books1, books2, "transfers changed the fee books");
    }

    // ── S9 and S12: the pool's own price values nothing ──────────────────────────────────────

    /// @notice A stranger's swaps, to either edge of the pool's price, change neither the value against holding nor
    ///         the capacity, nor what a poke charges: only Chainlink and the fees the range has earned do.
    function test_stranger_S9_swapsToTheEdgesMoveNoValuation() public {
        _gain(25, 1e19);
        hook.checkpoint(key); // the fees so far are collected and charged
        _gain(25, 1e19);
        uint256 ratio0 = lens.ratio(hook, id);
        (uint256 v0, uint256 cap0) = lens.valueAndCap(hook, id);
        _swap(key, true, 1e27);
        _swap(key, false, 1e27);
        _swap(key, true, 1e27);
        assertEq(lens.ratio(hook, id), ratio0, "a swap moved the value against holding");
        (uint256 v1, uint256 cap1) = lens.valueAndCap(hook, id);
        assertEq(v1, v0, "a swap moved the pool's value");
        assertEq(cap1, cap0, "a swap moved the capacity");
        // The fees those swaps earned are real and are charged as gain, at Chainlink's ratio and not the pool's.
        uint256 fee = _pokeChecked();
        assertGt(fee, 0, "the swaps earned nothing");
    }

    // ── zero and dust shares (S12) ───────────────────────────────────────────────────────────

    /// @notice A pool nobody has deposited into, and one that everyone but the locked shares has left, can be poked
    ///         any number of times: no revert, no division by zero, no fee, no growth of the supply.
    function test_stranger_S12_emptyAndDustPoolsTakeNoFeeAndNoRevert() public {
        PoolKey memory empty = _key(500);
        _open(empty, _rules(curator), _bounds(address(strategy), address(0)));
        for (uint256 i; i < 3; i++) {
            vm.prank(mallory);
            hook.checkpoint(empty);
        }
        assertEq(hook.totalSupply(_sid(empty)), 0);
        assertEq(_st(empty).hwm, 0, "the mark was set with no shares outstanding");

        _gain(10, 1e19);
        _poke();
        _withdraw(key, alice, _shares(key, alice));
        uint256 supply = hook.totalSupply(_sid(key));
        for (uint256 i; i < 3; i++) {
            _nextBlock();
            _poke();
        }
        assertLe(hook.totalSupply(_sid(key)), supply, "the supply grew with only the locked shares left");
        assertEq(_shares(key, mallory), 0);
    }
}
