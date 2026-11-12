// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {StrangerHookGapsBase} from "test/utils/StrangerHookGaps.sol";

/// @notice `checkpoint(key)` is open to everyone. A key that is not a pool of this hook must be refused by name and
///         change nothing (never opened, made up, naming another hook, opened by another hook), a stale price must stop
///         it, and on a real pool it must do the same for any caller, give the caller nothing, tell no plug-in, mint no
///         fee without a gain and vest no faster than the clock.
abstract contract StrangerHookGapsCheckpointBase is StrangerHookGapsBase {
    using PoolIdLibrary for PoolKey;

    function _setUpPools() internal {
        _setUpGaps();
        PoolKey[3] memory ks = _pools();
        for (uint256 i; i < 3; i++) {
            _deposit(ks[i], alice, 1e21);
            _deposit(ks[i], bob, 5e20);
            hook.checkpoint(ks[i]); // sets the mark and charges nothing
        }
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────

    function _pools() internal view returns (PoolKey[3] memory ks) {
        ks = [key, keyP, keyS];
    }

    function _gainAll() internal {
        PoolKey[3] memory ks = _pools();
        for (uint256 i; i < 3; i++) {
            _churn(ks[i], 25, 1e19);
        }
    }

    /// @dev A pool's whole record, a share balance of the curator and of the hook, read through public getters.
    function _fp(Access0x1V4Hook h, PoolKey memory k) internal view returns (bytes32) {
        PoolId pid = k.toId();
        uint256 sid = uint256(PoolId.unwrap(pid));
        return keccak256(
            abi.encode(
                lens.state(h, pid),
                h.totalSupply(sid),
                h.balanceOf(curator, sid),
                h.balanceOf(address(h), sid),
                lens.nonce(h, pid),
                lens.rules(h, pid)
            )
        );
    }

    /// @dev A second hook of the same mode over the same PoolManager, with a pool of its own and a depositor in it.
    function _otherHookPool() internal returns (Access0x1V4Hook h2, PoolKey memory k2) {
        h2 = _deployMode(3);
        k2 = PoolKey({
            currency0: currency0, currency1: currency1, fee: 3000, tickSpacing: TICK_SPACING, hooks: IHooks(address(h2))
        });
        vm.prank(curator);
        h2.openPool(k2, _rules(curator), _bounds(address(strategy), address(0)));
        vm.startPrank(alice);
        _tok(currency0).approve(address(h2), type(uint256).max);
        _tok(currency1).approve(address(h2), type(uint256).max);
        h2.deposit(k2, 1e21, type(uint256).max, type(uint256).max);
        vm.stopPrank();
    }

    function _everyPoolFingerprint(Access0x1V4Hook h2, PoolKey memory k2) internal view returns (bytes32) {
        return keccak256(abi.encode(_fp(hook, key), _fp(hook, keyP), _fp(hook, keyS), _fp(h2, k2)));
    }
}

/// @dev The tests about keys, and a pool that earned nothing: no gain in the books.
abstract contract StrangerHookGapsCheckpointKeysTests is StrangerHookGapsCheckpointBase {
    using PoolIdLibrary for PoolKey;

    Access0x1V4Hook internal h2;
    PoolKey internal k2;

    function setUp() public {
        _setUpPools();
        (h2, k2) = _otherHookPool();
    }

    /// @dev The cheap version for fuzzing: every pool's supply and the curators' and the hooks' shares in it.
    function _supplies() internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                hook.totalSupply(_sid(key)),
                hook.totalSupply(_sid(keyP)),
                hook.totalSupply(_sid(keyS)),
                h2.totalSupply(_sid(k2)),
                hook.balanceOf(address(hook), _sid(key)),
                hook.balanceOf(curator, _sid(keyP))
            )
        );
    }

    // ── S4: a key that is not a pool of this hook ────────────────────────────────────────────

    /// @notice The exact refusal for every key that is not a pool of this hook: never opened, made up, native ETH,
    ///         reversed, another fee or tick spacing, naming no hook, naming a hook that does not exist, naming
    ///         another hook that has not opened it, and a key another hook DID open. The hook itself raises
    ///         UnknownPool (from `_known`, inside the unlock callback; the PoolManager passes it through unwrapped);
    ///         the same key works on the hook that opened it, so the refusal is this hook's own books, not a bad
    ///         key. Nothing in any pool changes.
    function test_stranger_S4_checkpointRefusesEveryKeyThatIsNotAPoolOfThisHook() public {
        bytes32 before_ = _everyPoolFingerprint(h2, k2);

        PoolKey[11] memory bad;
        bad[0] = _key(1234); // never opened
        bad[1] =
            PoolKey(Currency.wrap(address(0x1111)), Currency.wrap(address(0x2222)), 3000, 60, IHooks(address(hook))); // made up
        bad[2] = PoolKey(Currency.wrap(address(0)), currency1, 3000, 60, IHooks(address(hook))); // native, never opened
        bad[3] = PoolKey(currency1, currency0, 3000, 60, IHooks(address(hook))); // the real pair, reversed
        bad[4] = _key(3001); // the real pool's fee, plus one
        bad[5] = PoolKey(currency0, currency1, 3000, 61, IHooks(address(hook))); // the real pool's spacing, plus one
        bad[6] = PoolKey(currency0, currency1, 3000, 60, IHooks(address(0))); // naming no hook
        bad[7] = PoolKey(currency0, currency1, 3000, 60, IHooks(address(0xBEEF))); // naming nothing that exists
        bad[8] = PoolKey(currency0, currency1, 3000, 60, IHooks(address(h2))); // the key another hook opened
        bad[9] = PoolKey(currency0, currency1, 500, 60, IHooks(address(h2))); // another hook, unopened
        bad[10] = PoolKey(currency0, currency1, 3000, 60, IHooks(address(this))); // naming a test contract
        for (uint256 i; i < bad.length; i++) {
            vm.prank(mallory);
            vm.expectRevert(Access0x1V4Hook.UnknownPool.selector);
            hook.checkpoint(bad[i]);
        }
        assertEq(_everyPoolFingerprint(h2, k2), before_, "a refused checkpoint changed a pool");

        // The control: the key another hook opened is a pool on that hook, and a poke there goes through.
        vm.prank(mallory);
        h2.checkpoint(k2);
        // And the other direction: this hook's pool is unknown to the other hook.
        vm.prank(mallory);
        vm.expectRevert(Access0x1V4Hook.UnknownPool.selector);
        h2.checkpoint(key);
    }

    /// @notice Any key at all, with random currencies, fee, spacing and hook (this hook, another, or a stranger's
    ///         address), is refused with UnknownPool unless it really is a pool this hook opened. A refused call
    ///         changes no pool.
    function testFuzz_stranger_S4_checkpointRefusesAnyKeyThatWasNeverOpened(
        address c0,
        address c1,
        uint24 fee,
        int24 spacing,
        uint8 hookPick,
        address anyHook
    ) public {
        address[3] memory hooks = [address(hook), address(h2), anyHook];
        PoolKey memory k = PoolKey(Currency.wrap(c0), Currency.wrap(c1), fee, spacing, IHooks(hooks[hookPick % 3]));
        PoolId pid = k.toId();
        vm.assume(lens.rules(hook, pid).curator == address(0)); // not one of the pools this hook opened
        bytes32 before_ = _supplies();
        vm.prank(mallory);
        vm.expectRevert(Access0x1V4Hook.UnknownPool.selector);
        hook.checkpoint(k);
        assertEq(_supplies(), before_, "a refused checkpoint changed a pool");
    }

    /// @notice A pool that earned nothing does not change at all when poked, by anyone, however often: not the
    ///         supply, not the mark, not the curator's shares, not the vesting books.
    function test_stranger_S12_aPokeOnAPoolWithNoGainChangesNothing() public {
        PoolKey[3] memory ks = _pools();
        for (uint256 i; i < 3; i++) {
            bytes32 before_ = _fp(hook, ks[i]);
            for (uint256 j; j < 4; j++) {
                vm.prank(j % 2 == 0 ? mallory : alice);
                hook.checkpoint(ks[i]);
            }
            assertEq(_fp(hook, ks[i]), before_, "a poke with no gain changed the pool");
        }
    }
}

/// @dev The tests about a poke on a real pool with a gain waiting.
abstract contract StrangerHookGapsCheckpointPokeTests is StrangerHookGapsCheckpointBase {
    using PoolIdLibrary for PoolKey;

    function setUp() public {
        _setUpPools();
        _gainAll();
    }

    // ── S9: a stale price stops the poke ─────────────────────────────────────────────────────

    /// @notice With the price stale, a poke on a real pool with a gain waiting reverts NoPrice and changes nothing: no
    ///         fee is charged on a price nobody can vouch for. Once the price is live the same poke goes through.
    function test_stranger_S9_aStalePriceStopsThePokeAndChargesNothing() public {
        PoolKey[3] memory ks = _pools();
        vm.warp(block.timestamp + 2 hours);
        ref.setAll(ref.sqrtP(), 1, 0); // an answer from the first second of time
        for (uint256 i; i < 3; i++) {
            bytes32 before_ = _fp(hook, ks[i]);
            vm.prank(mallory);
            vm.expectRevert(Access0x1V4Hook.NoPrice.selector);
            hook.checkpoint(ks[i]);
            assertEq(_fp(hook, ks[i]), before_, "a stale poke changed the books");
            assertEq(_st(ks[i]).unvested, 0, "a fee was charged on a stale price");
        }
        ref.setAll(ref.sqrtP(), 0, 0); // live again
        for (uint256 i; i < 3; i++) {
            vm.prank(mallory);
            hook.checkpoint(ks[i]);
            assertGt(_st(ks[i]).unvested, 0, "the live poke charged nothing");
        }
    }

    // ── S12: a poke on a real pool ───────────────────────────────────────────────────────────

    /// @notice The result of a poke does not depend on who calls it: the books after a stranger's poke, after the
    ///         curator's and after an LP's are the same, and the stranger ends with no share and no token more or
    ///         less than before. A plug-in is told nothing by a poke (the recording plug-in counts the same, the
    ///         points plug-in's points are what the clock gives).
    function test_stranger_S12_aPokeGivesTheCallerNothingAndDoesNotDependOnWhoCalls() public {
        PoolKey[3] memory ks = _pools();
        for (uint256 i; i < 3; i++) {
            PoolKey memory k = ks[i];
            uint256 sid = _sid(k);
            vm.warp(block.timestamp + 1 hours);
            uint256 snap = vm.snapshotState();

            vm.prank(curator);
            hook.checkpoint(k);
            bytes32 byCurator = _fp(hook, k);
            assertTrue(vm.revertToState(snap));
            vm.prank(alice);
            hook.checkpoint(k);
            bytes32 byLp = _fp(hook, k);
            assertTrue(vm.revertToState(snap));

            uint256 callsBefore = spy.calls();
            uint256 pointsBefore = points.points(idP, alice);
            uint256[3] memory mine =
                [_shares(k, mallory), _tok(currency0).balanceOf(mallory), _tok(currency1).balanceOf(mallory)];
            vm.prank(mallory);
            hook.checkpoint(k);
            assertGt(_st(k).unvested, 0, "the scenario charged no fee");
            assertEq(_fp(hook, k), byCurator, "a stranger's poke differs from the curator's");
            assertEq(_fp(hook, k), byLp, "a stranger's poke differs from an LP's");
            assertEq(_shares(k, mallory), mine[0], "the stranger gained or lost shares");
            assertEq(_tok(currency0).balanceOf(mallory), mine[1], "the stranger's token0 moved");
            assertEq(_tok(currency1).balanceOf(mallory), mine[2], "the stranger's token1 moved");
            assertEq(hook.balanceOf(address(hook), sid), _st(k).unvested, "the hook's fee shares left its books");
            assertEq(spy.calls(), callsBefore, "a poke told the plug-in");
            assertEq(points.points(idP, alice), pointsBefore, "a poke changed someone's points");
        }
    }

    /// @notice On every pool and in both modes, the curator never holds more than the clock allows, whatever pokes a
    ///         stranger makes and whenever it makes them; and when the period is over the curator holds exactly the fee.
    function testFuzz_stranger_S12_aStrangersPokesNeverVestFasterThanTheClock(uint256 seed, uint8 poolPick) public {
        PoolKey memory k = _pools()[poolPick % 3];
        uint256 sid = _sid(k);
        vm.prank(mallory);
        hook.checkpoint(k);
        uint256 fee = hook.balanceOf(address(hook), sid);
        assertGt(fee, 0, "no fee on a real gain");
        uint256 t0 = block.timestamp;
        uint256 period = lens.rules(hook, k.toId()).vestPeriod;
        uint256 t = t0;
        for (uint256 i; i < 4; i++) {
            seed = uint256(keccak256(abi.encode(seed, i)));
            t += 1 + seed % (period / 3);
            vm.warp(t);
            vm.prank(mallory);
            hook.checkpoint(k);
            uint256 allowed = t >= t0 + period ? fee : fee * (t - t0) / period;
            uint256 vested = hook.balanceOf(curator, sid);
            assertLe(vested, allowed, "vested faster than the clock allows");
            assertEq(vested + hook.balanceOf(address(hook), sid), fee, "fee shares went missing");
        }
        vm.warp(t0 + period);
        vm.prank(mallory);
        hook.checkpoint(k);
        assertEq(hook.balanceOf(curator, sid), fee, "the whole fee did not vest at the end");
        assertEq(hook.balanceOf(address(hook), sid), 0);
    }
}

/// @dev The routed hook (0x28C8).
contract StrangerHookGapsCheckpointKeysRoutedTest is StrangerHookGapsCheckpointKeysTests {
    function _cow() internal pure override returns (bool) {
        return false;
    }
}

/// @dev The CoW hook (0x28C8).
contract StrangerHookGapsCheckpointKeysCowTest is StrangerHookGapsCheckpointKeysTests {
    function _cow() internal pure override returns (bool) {
        return true;
    }
}

/// @dev The routed hook (0x28C8). The one fuzz test here runs 1,000 times: each run is ten checkpoints.
/// forge-config: default.fuzz.runs = 1000
contract StrangerHookGapsCheckpointPokeRoutedTest is StrangerHookGapsCheckpointPokeTests {
    function _cow() internal pure override returns (bool) {
        return false;
    }
}

/// @dev The CoW hook (0x28C8). The one fuzz test here runs 1,000 times: each run is ten checkpoints.
/// forge-config: default.fuzz.runs = 1000
contract StrangerHookGapsCheckpointPokeCowTest is StrangerHookGapsCheckpointPokeTests {
    function _cow() internal pure override returns (bool) {
        return true;
    }
}
