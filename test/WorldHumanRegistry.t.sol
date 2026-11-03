// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {WorldHumanRegistry} from "src/WorldHumanRegistry.sol";
import {FakeWorldID} from "test/utils/FakeWorldID.sol";

/// @notice What must never happen with the human registry: an account counted as human without an Orb proof made for
///         it, this year, used once.
contract WorldHumanRegistryTest is Test {
    FakeWorldID internal world;
    WorldHumanRegistry internal reg;
    uint64 internal constant RP = 7;
    uint64 internal constant PRESENCE = 11;
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    uint256[5] internal proof = [uint256(1), 2, 3, 4, 5];
    bytes32 internal human;

    function setUp() public {
        vm.chainId(480);
        vm.warp(1_762_000_000); // 2026-11-01
        world = new FakeWorldID();
        reg = new WorldHumanRegistry(world, RP, "human");
        human = reg.HUMAN();
    }

    function _epoch() internal view returns (uint256) {
        return vm.getBlockTimestamp() / reg.EPOCH();
    }

    function _issue(address account, uint256 nullifier, uint64 expiresAtMin, uint64 schema, uint256 epoch) internal {
        world.issue(nullifier, reg.actionOf(epoch), RP, 9, reg.signalOf(account), expiresAtMin, schema, proof);
    }

    function _farExpiry() internal view returns (uint64) {
        return uint64(vm.getBlockTimestamp() + 3 * 365 days);
    }

    function test_provenAccountIsHuman() public {
        _issue(alice, 100, _farExpiry(), 1, _epoch());
        reg.prove(alice, 100, 9, _farExpiry(), proof);
        assertTrue(reg.hasValidCredential(alice, human));
        assertFalse(reg.hasValidCredential(bob, human));
        assertTrue(reg.nullifierUsed(100));
    }

    /// @notice Anyone may relay a proof, and relaying it credentials the account it was made for, not the relayer.
    function test_anyoneCanRelayOnlyForTheProvenAccount() public {
        _issue(alice, 100, _farExpiry(), 1, _epoch());
        vm.prank(bob);
        reg.prove(alice, 100, 9, _farExpiry(), proof);
        assertTrue(reg.hasValidCredential(alice, human));
        assertFalse(reg.hasValidCredential(bob, human));
    }

    /// @notice A proof made for alice can never credential bob, even submitted by alice.
    function test_aProofNeverMovesToAnotherAccount() public {
        _issue(alice, 100, _farExpiry(), 1, _epoch());
        vm.prank(alice);
        vm.expectRevert(FakeWorldID.InvalidProof.selector);
        reg.prove(bob, 100, 9, _farExpiry(), proof);
        assertFalse(reg.hasValidCredential(bob, human));
    }

    /// @notice A valid Proof of Presence (the selfie credential) is not a Proof of Human and is refused.
    function test_onlyTheOrbCounts() public {
        _issue(alice, 100, _farExpiry(), PRESENCE, _epoch());
        vm.expectRevert(FakeWorldID.InvalidProof.selector);
        reg.prove(alice, 100, 9, _farExpiry(), proof);
        assertFalse(reg.hasValidCredential(alice, human));
    }

    /// @notice One person, one account: the same nullifier (same person, same year) cannot prove a second account,
    ///         and cannot be replayed for the first.
    function test_onePersonOneAccountAYear() public {
        _issue(alice, 100, _farExpiry(), 1, _epoch());
        _issue(bob, 100, _farExpiry(), 1, _epoch());
        reg.prove(alice, 100, 9, _farExpiry(), proof);
        vm.expectRevert(WorldHumanRegistry.NullifierUsed.selector);
        reg.prove(bob, 100, 9, _farExpiry(), proof);
        vm.expectRevert(WorldHumanRegistry.NullifierUsed.selector);
        reg.prove(alice, 100, 9, _farExpiry(), proof);
        assertFalse(reg.hasValidCredential(bob, human));
    }

    /// @notice A proof for last year's action, or next year's, is refused.
    function test_onlyThisYearsActionCounts() public {
        uint256 e = _epoch();
        _issue(alice, 100, _farExpiry(), 1, e - 1);
        vm.expectRevert(FakeWorldID.InvalidProof.selector);
        reg.prove(alice, 100, 9, _farExpiry(), proof);
        _issue(alice, 101, _farExpiry(), 1, e + 1);
        vm.expectRevert(FakeWorldID.InvalidProof.selector);
        reg.prove(alice, 101, 9, _farExpiry(), proof);
    }

    /// @notice The account counts until the year ends, then needs this year's proof again.
    function test_humanUntilTheYearEnds() public {
        uint256 e = _epoch();
        uint64 end = uint64((e + 1) * reg.EPOCH());
        _issue(alice, 100, _farExpiry(), 1, e);
        reg.prove(alice, 100, 9, _farExpiry(), proof);
        assertEq(reg.humanUntil(alice), end);
        vm.warp(end - 1);
        assertTrue(reg.hasValidCredential(alice, human));
        vm.warp(end);
        assertFalse(reg.hasValidCredential(alice, human));

        // The new year's proof (a new nullifier) brings the account back.
        uint64 exp = uint64(vm.getBlockTimestamp() + 365 days);
        _issue(alice, 200, exp, 1, _epoch());
        reg.prove(alice, 200, 9, exp, proof);
        assertTrue(reg.hasValidCredential(alice, human));
    }

    /// @notice A credential that expires before the year ends stops counting when it expires.
    function test_humanUntilTheCredentialExpires() public {
        uint64 exp = uint64(vm.getBlockTimestamp() + 10 days);
        _issue(alice, 100, exp, 1, _epoch());
        reg.prove(alice, 100, 9, exp, proof);
        assertEq(reg.humanUntil(alice), exp);
        vm.warp(exp);
        assertFalse(reg.hasValidCredential(alice, human));
    }

    function test_expiredProofIsRefused() public {
        uint64 exp = uint64(vm.getBlockTimestamp());
        _issue(alice, 100, exp, 1, _epoch());
        vm.expectRevert(WorldHumanRegistry.ProofExpired.selector);
        reg.prove(alice, 100, 9, exp, proof);
    }

    function test_otherCredentialIdsAreNo() public {
        _issue(alice, 100, _farExpiry(), 1, _epoch());
        reg.prove(alice, 100, 9, _farExpiry(), proof);
        assertFalse(reg.hasValidCredential(alice, keccak256("LP")));
        assertFalse(reg.hasValidCredential(alice, bytes32(0)));
    }

    function test_noVerifierNoRegistry() public {
        vm.expectRevert(WorldHumanRegistry.NoVerifier.selector);
        new WorldHumanRegistry(FakeWorldID(address(0)), RP, "human");
    }

    /// @notice The action and signal follow World ID's hash_to_field (Keccak-256 >> 8), pinned to World's published
    ///         test vector, and the signal is the account's 20 raw bytes (how IDKit 4.6.0 hashes a 0x… signal).
    function test_hashesAreWorldIdsOwn() public view {
        assertEq(uint256(keccak256("hello")) >> 8, 0x001c8aff950685c2ed4bc3174f3472287b56d9517b9c948127319a09a7a36dea);
        assertEq(reg.actionText(55), "human-55");
        assertEq(reg.actionOf(55), uint256(keccak256("human-55")) >> 8);
        assertEq(reg.signalOf(alice), uint256(keccak256(abi.encodePacked(alice))) >> 8);
        assertLt(reg.actionOf(55), uint256(1) << 248); // always inside the proof's field
    }

    /// @notice Without a proof, no account is human at any time.
    function testFuzz_noProofNoHuman(address who, uint64 t) public {
        vm.warp(t);
        assertFalse(reg.hasValidCredential(who, human));
    }

    /// @notice Whatever the credential's expiry and the time, a proven account never counts past the year's end or
    ///         past its credential.
    function testFuzz_neverPastYearOrCredential(uint64 exp, uint32 later) public {
        exp = uint64(bound(exp, vm.getBlockTimestamp() + 1, type(uint64).max));
        _issue(alice, 100, exp, 1, _epoch());
        reg.prove(alice, 100, 9, exp, proof);
        uint256 end = (_epoch() + 1) * reg.EPOCH();
        uint64 until = reg.humanUntil(alice);
        assertLe(until, exp);
        assertLe(until, end);
        uint256 t = vm.getBlockTimestamp() + later;
        vm.warp(t);
        assertEq(reg.hasValidCredential(alice, human), t < until);
    }
}
