// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {StrangerHookLpBase} from "test/utils/StrangerHookLp.sol";
import {SettableCredential} from "test/utils/SettableCredential.sol";
import {Access0x1V4Hook} from "src/Access0x1V4Hook.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";

/// @notice A pool's capacity (the value in token1 its LPs may hold, `Rules.capStart` = `capMax` here) as a stranger meets
///         it, with the credential gate taken out of the way: every participant holds the credential, or the pool has
///         none, so a refusal can only be the capacity. A deposit over it and a migration into it revert with
///         CapacityReached, a deposit that lands exactly on it succeeds, and no run of deposits, share transfers,
///         migrations and withdrawals ends with the pool above it at the price that values it. Runs in both modes.
abstract contract StrangerBooksGapsCapacitySuite is StrangerHookLpBase {
    using PoolIdLibrary for PoolKey;

    /// @dev The first deposit, and the room (in shares) the capacity leaves above it: the capacity is the value of the
    ///      pool after FIRST + ROOM shares, measured on a twin before the capped pools open.
    uint256 internal constant FIRST = 1e21;
    uint256 internal constant ROOM = 4e20;
    bytes32 internal constant CRED = keccak256("LP");

    address internal carol = makeAddr("carol");
    address internal dave = makeAddr("dave");

    PoolKey internal gated; // capped, with a credential every participant but dave holds
    PoolKey internal open; // capped, no credential
    SettableCredential internal cred;
    uint256 internal capacity;

    function setUp() public virtual override {
        super.setUp();
        _fund(carol);
        _fund(dave);
        capacity = _valueAfter(160, FIRST, ROOM);
        assertEq(capacity, _valueAfter(161, FIRST, ROOM), "the twin's value depends on its fee");
        (gated, cred) = _capped(160, true);
        (open,) = _capped(161, false);
        // Everyone holds shares of the uncapped pool too, the source of every migration.
        address[4] memory who = [alice, bob, mallory, carol];
        for (uint256 i; i < who.length; i++) {
            _dep(key, who[i], SHARES);
        }
    }

    // ── fixtures ─────────────────────────────────────────────────────────────────────────────

    /// @dev The value of a pool with no capacity worth speaking of after `first` and then `more` shares, measured and
    ///      undone: the capacity the real pools are opened with.
    function _valueAfter(uint24 fee, uint256 first, uint256 more) internal returns (uint256 v) {
        uint256 snap = vm.snapshotState();
        PoolKey memory k = _keyOf(currency0, fee);
        Access0x1V4Hook.Rules memory r = _rules(curatorB);
        vm.prank(curatorB);
        hook.openPool(k, r, _bounds());
        _dep(k, bob, first);
        _dep(k, bob, more);
        (v,) = lens.valueAndCap(hook, k.toId());
        vm.revertToState(snap);
    }

    /// @dev A pool whose capacity is `capacity`, with bob's first deposit in it. A gated pool is credentialed for every
    ///      account but dave.
    function _capped(uint24 fee, bool withCredential) internal returns (PoolKey memory k, SettableCredential c) {
        k = _keyOf(currency0, fee);
        Access0x1V4Hook.Rules memory r = _rules(curatorB);
        // forge-lint: disable-next-line(unsafe-typecast)
        r.capStart = uint128(capacity);
        r.capMax = r.capStart;
        if (withCredential) {
            c = new SettableCredential();
            r.credential = address(c);
            r.credentialId = CRED;
            address[4] memory who = [alice, bob, mallory, carol];
            for (uint256 i; i < who.length; i++) {
                c.set(who[i], CRED, true);
            }
        }
        vm.prank(curatorB);
        hook.openPool(k, r, _bounds());
        if (withCredential) assertFalse(c.held(dave, CRED), "setup: dave holds the credential");
        _dep(k, bob, FIRST);
    }

    function _try(PoolKey memory k, address who, uint256 shares) internal returns (bool ok, bytes memory why) {
        vm.prank(who);
        try hook.deposit(k, shares, type(uint256).max, type(uint256).max) returns (uint256, uint256) {
            ok = true;
        } catch (bytes memory reason) {
            why = reason;
        }
    }

    function _tryMigrate(PoolKey memory to, address who, uint256 shares) internal returns (bool ok, bytes memory why) {
        vm.prank(who);
        try hook.migrate(key, to, shares, 0) returns (uint256) {
            ok = true;
        } catch (bytes memory reason) {
            why = reason;
        }
    }

    function _vc(PoolKey memory k) internal view returns (uint256 v, uint256 cap) {
        return lens.valueAndCap(hook, k.toId());
    }

    /// @dev `why` is the bare CapacityReached(v, cap) error, with the value above the cap and the cap the pool's own.
    function _assertCapacityError(bytes memory why, string memory what) internal view {
        assertEq(bytes4(why), Access0x1V4Hook.CapacityReached.selector, what);
        assertEq(why.length, 4 + 64, "the capacity error carries other data");
        bytes memory tail = new bytes(64);
        for (uint256 i; i < 64; i++) {
            tail[i] = why[i + 4];
        }
        (uint256 v, uint256 cap) = abi.decode(tail, (uint256, uint256));
        assertGt(v, cap, "the capacity error reports a value that is not above the cap");
        assertEq(cap, capacity, "the capacity error reports another cap");
    }

    function _snapshot(PoolKey memory k, address[] memory who) internal view returns (bytes32 h) {
        (uint256 v, uint256 cap) = _vc(k);
        h = keccak256(abi.encode(hook.totalSupply(_sid(k)), v, cap));
        for (uint256 i; i < who.length; i++) {
            (uint256 b0, uint256 b1) = _tok(who[i]);
            h = keccak256(abi.encode(h, _shares(k, who[i]), b0, b1, who[i].balance));
        }
    }

    function _extras() internal view returns (address[] memory e) {
        e = new address[](2);
        e[0] = carol;
        e[1] = dave;
    }

    function _people() internal view returns (address[] memory p) {
        p = new address[](5);
        p[0] = alice;
        p[1] = bob;
        p[2] = mallory;
        p[3] = carol;
        p[4] = dave;
    }

    // ── a deposit over the capacity, and exactly on it (S4) ──────────────────────────────────

    /// @notice In a pool every depositor is credentialed for, the pool fills to exactly its capacity (the last deposit
    ///         lands on it and succeeds), and then every deposit over it, of any size and by any holder (a stranger, an
    ///         LP, a share transferee), reverts with CapacityReached carrying a value above the pool's own cap, and
    ///         moves nothing. A holder who exits makes room again. It is the capacity that refuses: the same call by an
    ///         account without the credential is refused by the credential first, and by the capacity as soon as it
    ///         holds one.
    function test_stranger_S4_gatedPoolWithEveryoneCredentialed_overCapacityRevertsExactlyOnCapacity() public {
        (uint256 v, uint256 cap) = _vc(gated);
        assertLt(v, cap, "setup: the pool starts full");
        uint256 supply0 = hook.totalSupply(_sid(gated));

        // The last deposit that fits lands exactly on the capacity.
        (bool ok, bytes memory why) = _try(gated, mallory, ROOM);
        assertTrue(ok, string(why));
        (v, cap) = _vc(gated);
        assertEq(v, cap, "a deposit that fills the pool did not land exactly on its capacity");
        assertEq(hook.totalSupply(_sid(gated)), supply0 + ROOM);

        // Over the capacity: every size, every kind of holder.
        vm.prank(mallory);
        hook.transfer(carol, _sid(gated), ROOM / 2); // carol is a transferee holding shares she never bought
        bytes32 before = _snapshot(gated, _people());
        uint256[4] memory sizes = [uint256(1e12), 1e15, 1e18, 1e22];
        address[4] memory who = [mallory, alice, carol, bob];
        for (uint256 i; i < who.length; i++) {
            for (uint256 j; j < sizes.length; j++) {
                (ok, why) = _try(gated, who[i], sizes[j]);
                assertFalse(ok, "a deposit over the capacity went through");
                _assertCapacityError(why, "refused, but not by the capacity");
            }
        }
        assertEq(_snapshot(gated, _people()), before, "a refused deposit moved something");

        // The credential comes first for an account without one; once it has one, only the capacity is left.
        (ok, why) = _try(gated, dave, 1e18);
        assertFalse(ok);
        assertEq(bytes4(why), Access0x1V4Hook.NotCredentialed.selector, "dave was not refused by the credential");
        cred.set(dave, CRED, true);
        (ok, why) = _try(gated, dave, 1e18);
        assertFalse(ok);
        _assertCapacityError(why, "a credentialed stranger was not refused by the capacity");

        // Exits stay open, and a freed room is usable again.
        vm.prank(bob);
        hook.withdraw(gated, ROOM / 2, 0, 0, bob);
        (v, cap) = _vc(gated);
        assertLt(v, cap);
        (ok, why) = _try(gated, dave, ROOM / 4);
        assertTrue(ok, string(why));
        (v, cap) = _vc(gated);
        assertLe(v, cap, "the pool is above its capacity");
        _assertBooks(_extras());
    }

    /// @notice The same in a pool with no credential at all: the pool fills to exactly its capacity, and a deposit over
    ///         it by anyone reverts with CapacityReached and moves nothing.
    function test_stranger_S4_poolWithoutACredential_overCapacityRevertsExactlyOnCapacity() public {
        (bool ok, bytes memory why) = _try(open, dave, ROOM);
        assertTrue(ok, string(why));
        (uint256 v, uint256 cap) = _vc(open);
        assertEq(v, cap, "a deposit that fills the pool did not land exactly on its capacity");
        bytes32 before = _snapshot(open, _people());
        address[3] memory who = [dave, mallory, bob];
        for (uint256 i; i < who.length; i++) {
            (ok, why) = _try(open, who[i], 1e15);
            assertFalse(ok, "a deposit over the capacity went through");
            _assertCapacityError(why, "refused, but not by the capacity");
        }
        assertEq(_snapshot(open, _people()), before, "a refused deposit moved something");
    }

    // ── a migration into a full pool (S4) ────────────────────────────────────────────────────

    /// @notice A migration into a pool at its capacity, by a holder who owns far more shares of the source than the
    ///         target has room for, reverts with CapacityReached and burns nothing; one that fits succeeds and leaves
    ///         the target at or below its capacity. The size that fits is found by halving: the largest migration that
    ///         lands and the next one that does not are a hair apart, so it is the capacity, not a size rule, that
    ///         decides. Pool with a credential, everyone credentialed; and a pool without.
    function test_stranger_S4_migrationOverCapacityRevertsExactlyOnCapacity() public {
        _migrationLegs(gated);
        _migrationLegs(open);
    }

    function _migrationLegs(PoolKey memory target) internal {
        uint256 held = _shares(key, mallory);
        uint256 snap = vm.snapshotState();
        // Far over the room the target has: refused by the capacity, nothing burned or paid.
        bytes32 before = _snapshot(target, _people());
        bytes32 beforeSrc = _snapshot(key, _people());
        (bool ok, bytes memory why) = _tryMigrate(target, mallory, held);
        assertFalse(ok, "a migration far over the capacity went through");
        _assertCapacityError(why, "refused, but not by the capacity");
        assertEq(_snapshot(target, _people()), before, "a refused migration moved something");
        assertEq(_snapshot(key, _people()), beforeSrc, "a refused migration burned shares");

        // The largest migration that lands, found by halving; the next size up must be refused by the capacity.
        uint256 lo;
        uint256 hi = held;
        while (hi - lo > 1e9) {
            uint256 mid = (lo + hi) / 2;
            uint256 probe = vm.snapshotState();
            (ok, why) = _tryMigrate(target, mallory, mid);
            vm.revertToState(probe);
            if (ok) {
                lo = mid;
            } else {
                _assertCapacityError(why, "a migration was refused, but not by the capacity");
                hi = mid;
            }
        }
        assertGt(lo, 0, "no migration fits at all");
        (ok, why) = _tryMigrate(target, mallory, hi);
        assertFalse(ok, "the first size over the boundary went through");
        _assertCapacityError(why, "refused, but not by the capacity");
        (ok, why) = _tryMigrate(target, mallory, lo);
        assertTrue(ok, string(why));
        (uint256 v, uint256 cap) = _vc(target);
        assertLe(v, cap, "a migration left the pool above its capacity");
        // Tight: what is left of the room is below what 1e9 shares of the source are worth in the target, give or take
        // the sizing margin of a migration, so the capacity (and nothing else) stopped the next size up.
        assertLt(cap - v, cap / 1e6, "the capacity left a wide gap that a bigger migration could not use");
        assertEq(_shares(key, mallory), held - lo, "the migration burned other than what it was given");
        vm.revertToState(snap);
    }

    // ── the capacity is an entry rule (S4, S3) ───────────────────────────────────────────────

    /// @notice The capacity is valued at the Chainlink price and gates entry only. When the price rises and the pool's
    ///         value goes above the capacity without anyone depositing, every deposit and every migration into it is
    ///         refused by CapacityReached, whatever its size, and every exit stays open: the holders withdraw, and once
    ///         the pool is back under its capacity a deposit that fits succeeds again.
    function test_stranger_S3_aPriceRiseAboveCapacityStopsEntryNeverExits() public {
        (bool ok, bytes memory why) = _try(gated, mallory, ROOM);
        assertTrue(ok, string(why));
        ref.setTick(3000);
        (uint256 v, uint256 cap) = _vc(gated);
        assertGt(v, cap, "setup: the price rise did not put the pool above its capacity");
        bytes32 before = _snapshot(gated, _people());
        uint256[3] memory sizes = [uint256(1e12), 1e18, 1e21];
        for (uint256 i; i < sizes.length; i++) {
            (ok, why) = _try(gated, mallory, sizes[i]);
            assertFalse(ok, "a deposit went through above the capacity");
            _assertCapacityError(why, "refused, but not by the capacity");
        }
        (ok, why) = _tryMigrate(gated, mallory, 1e20);
        assertFalse(ok, "a migration went through above the capacity");
        _assertCapacityError(why, "refused, but not by the capacity");
        assertEq(_snapshot(gated, _people()), before, "a refused call moved something");

        // Exits stay open for everyone, at any size, above the capacity: even one that leaves the pool above it still.
        uint256 held = _shares(gated, mallory);
        (uint256 t0, uint256 t1) = _wd(gated, mallory, 1e15);
        assertGt(t0 + t1, 0, "a tiny exit above the capacity paid nothing");
        (v, cap) = _vc(gated);
        assertGt(v, cap, "setup: the tiny exit brought the pool under its capacity");
        (uint256 o0, uint256 o1) = _wd(gated, mallory, held / 2);
        assertGt(o0 + o1, 0, "an exit above the capacity paid nothing");
        (o0, o1) = _wd(gated, bob, _shares(gated, bob) / 2);
        assertGt(o0 + o1, 0, "an exit above the capacity paid nothing");
        (v, cap) = _vc(gated);
        assertLt(v, cap, "setup: the exits did not make room");
        (ok, why) = _try(gated, carol, 1e18);
        assertTrue(ok, string(why));
        (v, cap) = _vc(gated);
        assertLe(v, cap, "the pool is above its capacity");
    }

    // ── fuzz around the boundary, and sequences (S4) ─────────────────────────────────────────

    /// @notice Whatever the size, a deposit into either capped pool that is within the room succeeds and leaves the pool
    ///         at or below its capacity; one beyond the room (and its rounding band) reverts with CapacityReached; one
    ///         in between does either, never above the capacity.
    function testFuzz_stranger_S4_depositsAroundTheBoundaryLandOnOrUnderTheCapacity(uint256 extra, bool useGated)
        public
    {
        extra = bound(extra, 1e15, 3 * ROOM);
        PoolKey memory k = useGated ? gated : open;
        (bool ok, bytes memory why) = _try(k, mallory, extra);
        (uint256 v, uint256 cap) = _vc(k);
        assertLe(v, cap, "the pool is above its capacity");
        if (extra <= ROOM) {
            assertTrue(ok, string(why));
        } else if (extra > ROOM + ROOM / 1e4) {
            assertFalse(ok, "a deposit beyond the room went through");
            _assertCapacityError(why, "refused, but not by the capacity");
        } else if (!ok) {
            _assertCapacityError(why, "refused, but not by the capacity");
        }
    }

    /// @dev Ten calls chosen by the seed among four credentialed accounts: a deposit, a transfer of shares, a migration
    ///      into the pool, a withdrawal, or a deposit into the uncapped source. After each, the pool is at or below its
    ///      capacity at the price that values it, and every refused deposit or migration was refused by the capacity (or,
    ///      for a migration too small to buy a share, by Slippage).
    function _sequence(uint256 seed, bool useGated) internal {
        PoolKey memory k = useGated ? gated : open;
        address[4] memory who = [alice, bob, mallory, carol];
        for (uint256 step; step < 10; step++) {
            uint256 r = uint256(keccak256(abi.encode(seed, step)));
            address a = who[r % 4];
            address b = who[(r >> 8) % 4];
            uint256 op = (r >> 16) % 5;
            uint256 amount = bound(r >> 32, 1e15, 2 * ROOM);
            bool ok;
            bytes memory why;
            if (op == 0) {
                (ok, why) = _try(k, a, amount);
                if (!ok) _assertCapacityError(why, "a deposit was refused, but not by the capacity");
            } else if (op == 1) {
                uint256 bal = _shares(k, a);
                vm.prank(a);
                hook.transfer(b, _sid(k), bal == 0 ? 0 : bound(r >> 64, 0, bal));
            } else if (op == 2) {
                (ok, why) = _tryMigrate(k, a, bound(r >> 32, 1e15, _shares(key, a)));
                if (!ok) {
                    bytes4 sel = bytes4(why);
                    assertTrue(
                        sel == Access0x1V4Hook.CapacityReached.selector || sel == Access0x1V4Hook.Slippage.selector,
                        "a migration was refused by something other than the capacity"
                    );
                }
            } else if (op == 3) {
                uint256 bal = _shares(k, a);
                if (bal > 0) {
                    vm.prank(a);
                    hook.withdraw(k, bound(r >> 64, 1, bal), 0, 0, a);
                }
            } else {
                _try(key, a, bound(r >> 32, 1e15, ROOM));
            }
            (uint256 v, uint256 cap) = _vc(k);
            assertLe(v, cap, "a run of calls left the pool above its capacity");
        }
    }
}

contract StrangerBooksGapsCapacityRouted is StrangerBooksGapsCapacitySuite {
    function _cow() internal pure override returns (bool) {
        return false;
    }

    /// @notice No run of deposits, share transfers, migrations into the pool and withdrawals leaves the capped pool
    ///         above its capacity.
    /// forge-config: default.fuzz.runs = 1500
    function testFuzz_stranger_S4_noSequenceLeavesTheCappedPoolAboveItsCapacity(uint256 seed, bool useGated) public {
        _sequence(seed, useGated);
    }
}

contract StrangerBooksGapsCapacityCoW is StrangerBooksGapsCapacitySuite {
    function _cow() internal pure override returns (bool) {
        return true;
    }

    /// @notice The same in CoW mode.
    /// forge-config: default.fuzz.runs = 1500
    function testFuzz_stranger_S4_noSequenceLeavesTheCappedPoolAboveItsCapacity(uint256 seed, bool useGated) public {
        _sequence(seed, useGated);
    }
}
