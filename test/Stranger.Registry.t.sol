// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {StrategyRegistry} from "src/StrategyRegistry.sol";
import {WorldHumanRegistry, IWorldIDVerifier} from "src/WorldHumanRegistry.sol";
import {FakeWorldID} from "test/utils/FakeWorldID.sol";

/// @notice Stranger tests for the Safe's strategy registry: only the Safe changes the list, every change waits the full
///         delay in public, and nobody else can force a removal, undo one, or run a change early.
contract StrangerRegistryListTest is Test {
    StrategyRegistry internal reg;
    address internal safe = makeAddr("safe");
    address internal stranger = makeAddr("stranger");
    address internal strat = makeAddr("strat");
    address internal other = makeAddr("other");

    function setUp() public {
        vm.warp(1_762_000_000);
        address[] memory born = new address[](1);
        born[0] = strat;
        reg = new StrategyRegistry(safe, born);
    }

    function _queue(address who, address s, bool listed) internal {
        vm.prank(who);
        reg.queue(s, listed);
    }

    /// @notice S4: a stranger can never queue a listing or a removal, whoever the stranger is and whatever it names.
    function testFuzz_stranger_S4_queueOnlyBySafe(address who, address s, bool listed) public {
        vm.assume(who != safe);
        vm.expectRevert(StrategyRegistry.NotSafe.selector);
        vm.prank(who);
        reg.queue(s, listed);
        assertEq(reg.readyAt(s), 0, "a stranger queued a change");
        assertFalse(reg.queuedListing(s), "a stranger set a queued value");
    }

    /// @notice S4: a stranger can never cancel the Safe's queued change (it would hide or stall a removal).
    function testFuzz_stranger_S4_cancelOnlyBySafe(address who) public {
        vm.assume(who != safe);
        _queue(safe, strat, false);
        uint256 ready = reg.readyAt(strat);
        vm.expectRevert(StrategyRegistry.NotSafe.selector);
        vm.prank(who);
        reg.cancel(strat);
        assertEq(reg.readyAt(strat), ready, "a stranger cancelled the Safe's change");
    }

    /// @notice S4: the stranger cannot cancel even when nothing is queued: the access check comes first, so the answer
    ///         never tells a stranger whether something is pending beyond what the public log already says.
    function test_stranger_S4_cancelRefusesBeforeLookingAtTheQueue() public {
        vm.expectRevert(StrategyRegistry.NotSafe.selector);
        vm.prank(stranger);
        reg.cancel(other);
    }

    /// @notice S4: nothing a stranger can call changes `isListed` on its own: with nothing queued, execute reverts and
    ///         the list is as it was, for the listed and the unlisted alike.
    function testFuzz_stranger_S4_executeWithNothingQueuedChangesNothing(address who, address s) public {
        vm.assume(who != safe);
        bool before = reg.isListed(s);
        vm.expectRevert(StrategyRegistry.NothingQueued.selector);
        vm.prank(who);
        reg.execute(s);
        assertEq(reg.isListed(s), before, "execute changed the list with nothing queued");
    }

    /// @notice S4: a removal cannot run before the delay: at every moment up to one second short of it, execute reverts
    ///         with the exact ready time and the strategy stays listed (LPs have two days' notice).
    function testFuzz_stranger_S4_noEarlyExecution(uint256 wait) public {
        wait = bound(wait, 0, reg.DELAY() - 1);
        _queue(safe, strat, false);
        uint256 ready = reg.readyAt(strat);
        assertEq(ready, block.timestamp + 48 hours, "the delay is not 48 hours");
        vm.warp(block.timestamp + wait);
        vm.expectRevert(abi.encodeWithSelector(StrategyRegistry.TooEarly.selector, ready));
        vm.prank(stranger);
        reg.execute(strat);
        assertTrue(reg.isListed(strat), "a removal took effect early");
        assertEq(reg.readyAt(strat), ready, "an early execute disturbed the queue");
    }

    /// @notice S4: one second short of the delay refuses, exactly at the delay a stranger may run it, and what runs is
    ///         exactly what the Safe queued.
    function test_stranger_S4_executeAtExactlyTheDelay() public {
        _queue(safe, strat, false);
        uint256 ready = reg.readyAt(strat);
        vm.warp(ready - 1);
        vm.expectRevert(abi.encodeWithSelector(StrategyRegistry.TooEarly.selector, ready));
        vm.prank(stranger);
        reg.execute(strat);
        vm.warp(ready);
        vm.expectEmit(true, false, false, true, address(reg));
        emit StrategyRegistry.Executed(strat, false);
        vm.prank(stranger);
        reg.execute(strat);
        assertFalse(reg.isListed(strat), "the removal did not run at the delay");
        assertEq(reg.readyAt(strat), 0, "the queue was not cleared");
    }

    /// @notice S4: a listing queued by the Safe waits just as long, and a stranger running it late lists exactly that
    ///         strategy and no other.
    function testFuzz_stranger_S4_listingTouchesOnlyItsStrategy(address s, uint256 late) public {
        vm.assume(s != strat && s != other && s != address(0) && s != stranger && s != safe && s != address(this));
        late = bound(late, 0, 365 days);
        _queue(safe, s, true);
        vm.warp(block.timestamp + 48 hours + late);
        vm.prank(stranger);
        reg.execute(s);
        assertTrue(reg.isListed(s), "the queued listing did not run");
        assertTrue(reg.isListed(strat), "a listing removed another strategy");
        address[5] memory bystanders = [other, stranger, safe, address(this), address(0)];
        for (uint256 i; i < bystanders.length; i++) {
            assertFalse(reg.isListed(bystanders[i]), "a listing listed another strategy");
        }
    }

    /// @notice S4: a change runs once. A second execute (a replay) reverts and cannot undo what the Safe has changed
    ///         since: the Safe re-lists the strategy, and a stranger replaying the old execute does not remove it again.
    function test_stranger_S4_executeTwiceDoesNothingTheSecondTime() public {
        _queue(safe, strat, false);
        vm.warp(block.timestamp + 48 hours);
        vm.prank(stranger);
        reg.execute(strat);
        vm.expectRevert(StrategyRegistry.NothingQueued.selector);
        vm.prank(stranger);
        reg.execute(strat);

        _queue(safe, strat, true);
        vm.warp(block.timestamp + 48 hours);
        reg.execute(strat);
        assertTrue(reg.isListed(strat), "the Safe could not re-list");
        vm.expectRevert(StrategyRegistry.NothingQueued.selector);
        vm.prank(stranger);
        reg.execute(strat);
        assertTrue(reg.isListed(strat), "a replay removed a re-listed strategy");
    }

    /// @notice S4: a queued change the Safe has already executed cannot be cancelled afterwards: cancel after execute
    ///         reverts and the result stands.
    function test_stranger_S4_cancelAfterExecuteChangesNothing() public {
        _queue(safe, strat, false);
        vm.warp(block.timestamp + 48 hours);
        reg.execute(strat);
        vm.expectRevert(StrategyRegistry.NothingQueued.selector);
        vm.prank(safe);
        reg.cancel(strat);
        assertFalse(reg.isListed(strat), "cancel after execute undid the change");
    }

    /// @notice S4: a cancelled change never runs, however late a stranger tries.
    function testFuzz_stranger_S4_cancelledNeverRuns(uint256 late) public {
        late = bound(late, 0, 5 * 365 days);
        _queue(safe, strat, false);
        vm.prank(safe);
        reg.cancel(strat);
        vm.warp(block.timestamp + 48 hours + late);
        vm.expectRevert(StrategyRegistry.NothingQueued.selector);
        vm.prank(stranger);
        reg.execute(strat);
        assertTrue(reg.isListed(strat), "a cancelled removal ran");
    }

    /// @notice S4: queueing the same entry twice restarts the wait: the first ready time is no longer enough, and the
    ///         later queued value is the one that runs. A stranger cannot use a stale ready time to run early.
    function test_stranger_S4_queueTwiceRestartsTheWaitAndKeepsTheLastValue() public {
        _queue(safe, strat, false);
        uint256 first = reg.readyAt(strat);
        vm.warp(block.timestamp + 24 hours);
        _queue(safe, strat, true);
        uint256 second = reg.readyAt(strat);
        assertEq(second, block.timestamp + 48 hours);
        assertGt(second, first, "a second queue did not restart the wait");
        vm.warp(first);
        vm.expectRevert(abi.encodeWithSelector(StrategyRegistry.TooEarly.selector, second));
        vm.prank(stranger);
        reg.execute(strat);
        vm.warp(second);
        reg.execute(strat);
        assertTrue(reg.isListed(strat), "the earlier removal ran instead of the later listing");
    }

    /// @notice S4: queued changes are per strategy: queueing, cancelling or running one never moves another's clock or
    ///         value.
    function test_stranger_S4_queuesAreIndependentPerStrategy() public {
        _queue(safe, strat, false);
        uint256 ready = reg.readyAt(strat);
        vm.warp(block.timestamp + 1 hours);
        _queue(safe, other, true);
        assertEq(reg.readyAt(strat), ready, "another queue moved this strategy's clock");
        vm.prank(safe);
        reg.cancel(other);
        assertEq(reg.readyAt(strat), ready, "a cancel moved another strategy's clock");
        assertTrue(reg.queuedListing(strat) == false);
        vm.warp(ready);
        vm.expectRevert(StrategyRegistry.NothingQueued.selector);
        reg.execute(other);
        reg.execute(strat);
        assertFalse(reg.isListed(strat));
    }

    /// @notice S4: a stranger can never undo a removal. After it has run, every route back (queue, an early execute, a
    ///         replay) is closed to the stranger, and only the Safe's own 48-hour listing brings the strategy back.
    function test_stranger_S4_aStrangerCannotUndoARemoval() public {
        _queue(safe, strat, false);
        vm.warp(block.timestamp + 48 hours);
        reg.execute(strat);
        vm.expectRevert(StrategyRegistry.NotSafe.selector);
        _queue(stranger, strat, true);
        vm.expectRevert(StrategyRegistry.NothingQueued.selector);
        vm.prank(stranger);
        reg.execute(strat);
        assertFalse(reg.isListed(strat), "a stranger re-listed a removed strategy");
    }

    /// @notice S4: the list given at birth is the whole list: nobody lists anything else without the Safe and 48 hours.
    function testFuzz_stranger_S4_onlyTheBornListIsListed(address s) public view {
        assertEq(reg.isListed(s), s == strat, "a strategy is listed that nobody listed");
    }

    /// @notice S4: the Safe is fixed for ever: there is no function that changes it, and the zero address cannot be it.
    function test_stranger_S4_safeIsFixedAndNeverZero() public {
        assertEq(reg.safe(), safe);
        vm.expectRevert(StrategyRegistry.NotSafe.selector);
        new StrategyRegistry(address(0), new address[](0));
    }
}

/// @dev A verifier that accepts every proof, or rejects every one, as its switch says.
contract StrangerRegistryToggleWorld is IWorldIDVerifier {
    bool public accept = true;

    error Rejected();

    function setAccept(bool a) external {
        accept = a;
    }

    function verify(uint256, uint256, uint64, uint256, uint256, uint64, uint64, uint256, uint256[5] calldata)
        external
        view
    {
        if (!accept) revert Rejected();
    }
}

/// @notice Stranger tests for the human registry: a proof is bound to one account, one year and one use, the Orb is the
///         only credential, and the time an account counts as human never goes down and never outlives its year.
contract StrangerRegistryHumanTest is Test {
    FakeWorldID internal world;
    WorldHumanRegistry internal reg;
    uint64 internal constant RP = 7;
    uint256 internal constant NONCE = 9;
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal stranger = makeAddr("stranger");
    uint256[5] internal proof = [uint256(1), 2, 3, 4, 5];
    bytes32 internal human;
    StrangerRegistryToggleWorld internal toggle;
    WorldHumanRegistry internal openReg;

    function setUp() public {
        vm.chainId(480);
        vm.warp(1_762_000_000); // 2026-11-01
        world = new FakeWorldID();
        reg = new WorldHumanRegistry(world, RP, "human");
        human = reg.HUMAN();
        toggle = new StrangerRegistryToggleWorld();
        openReg = new WorldHumanRegistry(toggle, RP, "human");
    }

    function _epoch() internal view returns (uint256) {
        return block.timestamp / reg.EPOCH();
    }

    function _end() internal view returns (uint64) {
        return uint64((_epoch() + 1) * reg.EPOCH());
    }

    function _issue(address who, uint256 nullifier, uint64 exp, uint256 epoch) internal {
        world.issue(nullifier, reg.actionOf(epoch), RP, NONCE, reg.signalOf(who), exp, 1, proof);
    }

    function _prove(address caller, address who, uint256 nullifier, uint64 exp) internal {
        vm.prank(caller);
        reg.prove(who, nullifier, NONCE, exp, proof);
    }

    /// @notice S1: a proof made for one account never credentials another, whoever submits it and whatever the
    ///         submitter pays: the signal the verifier checks is the named account's.
    function testFuzz_stranger_S1_aProofBindsItsAccount(address victim, address who, uint256 nullifier) public {
        vm.assume(victim != alice && who != address(0));
        uint64 exp = _end();
        _issue(alice, nullifier, exp, _epoch());
        vm.expectRevert(FakeWorldID.InvalidProof.selector);
        _prove(who, victim, nullifier, exp);
        assertFalse(reg.hasValidCredential(victim, human), "a proof for alice credentialed another account");
        assertFalse(reg.nullifierUsed(nullifier), "a refused proof burned its nullifier");
        assertEq(reg.humanUntil(victim), 0);
        // Even alice herself cannot point her own proof at another account.
        vm.expectRevert(FakeWorldID.InvalidProof.selector);
        _prove(alice, victim, nullifier, exp);
        assertFalse(reg.hasValidCredential(victim, human), "alice's proof credentialed another account");
    }

    /// @notice S1: a stranger who copies alice's proof out of the mempool and submits it first credentials alice and only
    ///         alice: nothing is gained, and alice is not locked out (she is already a proven human).
    function test_stranger_S1_aCopiedProofOnlyCredentialsItsOwner() public {
        uint64 exp = _end();
        _issue(alice, 100, exp, _epoch());
        _prove(stranger, alice, 100, exp);
        assertTrue(reg.hasValidCredential(alice, human));
        assertFalse(reg.hasValidCredential(stranger, human), "the relayer was credentialed");
        assertEq(reg.humanUntil(stranger), 0);
        assertTrue(reg.hasValidCredential(alice, human), "the relay did not credential the owner");
    }

    /// @notice S1: a stranger cannot extend or shorten another account's time: a proof for the stranger's own account
    ///         changes only the stranger's, and the victim's expiry stays where it was.
    function testFuzz_stranger_S1_aStrangerCannotMoveAnotherAccountsExpiry(uint64 shortBy) public {
        uint64 exp = uint64(block.timestamp + bound(shortBy, 1 days, 100 days));
        _issue(alice, 100, exp, _epoch());
        _prove(alice, alice, 100, exp);
        uint64 before = reg.humanUntil(alice);
        _issue(stranger, 200, _end(), _epoch());
        _prove(stranger, stranger, 200, _end());
        assertEq(reg.humanUntil(alice), before, "a stranger's proof moved alice's expiry");
        assertEq(reg.humanUntil(stranger), _end());
        // A proof for the stranger that is submitted naming alice is refused by the verifier.
        uint64 end = _end();
        _issue(stranger, 201, end, _epoch());
        vm.expectRevert(FakeWorldID.InvalidProof.selector);
        _prove(stranger, alice, 201, end);
        assertEq(reg.humanUntil(alice), before, "a refused proof still moved alice's expiry");
    }

    /// @notice S1: every public input of the proof is bound by the registry itself: the nullifier, the action text of
    ///         the current year, the registry's own rp id, the nonce, the account's signal, the expiry, the Orb schema and
    ///         no genesis bound. A proof issued with any one of them different is refused.
    function test_stranger_S1_everyInputIsBound() public {
        uint64 exp = _end();
        // Right account and nullifier, but a wrong action (last year's), rp id, nonce, expiry or schema: all refused.
        world.issue(300, reg.actionOf(_epoch() - 1), RP, NONCE, reg.signalOf(alice), exp, 1, proof);
        world.issue(300, reg.actionOf(_epoch()), RP + 1, NONCE, reg.signalOf(alice), exp, 1, proof);
        world.issue(300, reg.actionOf(_epoch()), RP, NONCE + 1, reg.signalOf(alice), exp, 1, proof);
        world.issue(300, reg.actionOf(_epoch()), RP, NONCE, reg.signalOf(alice), exp + 1, 1, proof);
        world.issue(300, reg.actionOf(_epoch()), RP, NONCE, reg.signalOf(alice), exp, 11, proof);
        vm.expectRevert(FakeWorldID.InvalidProof.selector);
        _prove(stranger, alice, 300, exp);
        assertFalse(reg.hasValidCredential(alice, human), "a proof with a wrong input credentialed alice");
        // The one proof with every input right works.
        _issue(alice, 300, exp, _epoch());
        _prove(stranger, alice, 300, exp);
        assertTrue(reg.hasValidCredential(alice, human));
    }

    /// @notice S1: even a verifier that accepts every proof cannot make the registry credential a different account than
    ///         the one named, because the account only reaches the verifier as the signal and the registry credentials
    ///         the named account alone.
    function testFuzz_stranger_S1_anAcceptingVerifierCredentialsOnlyTheNamedAccount(address named, address caller)
        public
    {
        vm.assume(named != caller && named != address(0));
        WorldHumanRegistry r = openReg;
        vm.prank(caller);
        r.prove(named, 1, NONCE, _end(), proof);
        assertTrue(r.hasValidCredential(named, human));
        assertFalse(r.hasValidCredential(caller, human), "the caller was credentialed");
    }

    /// @notice S1: a verifier that rejects everything credentials nobody and burns no nullifier: a failed proof leaves
    ///         no trace, so it cannot be used to lock a nullifier.
    function testFuzz_stranger_S1_aRejectingVerifierChangesNothing(address who, uint256 nullifier) public {
        toggle.setAccept(false);
        WorldHumanRegistry r = openReg;
        uint64 end = _end();
        vm.expectRevert(StrangerRegistryToggleWorld.Rejected.selector);
        vm.prank(stranger);
        r.prove(who, nullifier, NONCE, end, proof);
        assertFalse(r.nullifierUsed(nullifier), "a rejected proof burned its nullifier");
        assertEq(r.humanUntil(who), 0);
    }

    /// @notice S1: a nullifier is used once. Replayed for the same account, or offered for another account with a valid
    ///         proof of its own, it is refused, and the second account is not credentialed.
    function test_stranger_S1_aNullifierWorksOnce() public {
        uint64 exp = _end();
        _issue(alice, 100, exp, _epoch());
        _issue(bob, 100, exp, _epoch());
        _prove(stranger, alice, 100, exp);
        vm.expectRevert(WorldHumanRegistry.NullifierUsed.selector);
        _prove(stranger, alice, 100, exp);
        vm.expectRevert(WorldHumanRegistry.NullifierUsed.selector);
        _prove(stranger, bob, 100, exp);
        assertFalse(reg.hasValidCredential(bob, human), "one person made two proven accounts");
    }

    /// @notice S1: a used nullifier stays used across the year boundary: a proof made for the new year with last year's
    ///         nullifier is refused, so one nullifier never credentials a second account later.
    function test_stranger_S1_aNullifierIsNotReusableInTheNextYear() public {
        uint64 exp = _end();
        _issue(alice, 100, exp, _epoch());
        _prove(alice, alice, 100, exp);
        vm.warp(_end());
        uint64 exp2 = _end();
        _issue(bob, 100, exp2, _epoch());
        vm.expectRevert(WorldHumanRegistry.NullifierUsed.selector);
        _prove(bob, bob, 100, exp2);
        assertFalse(reg.hasValidCredential(bob, human));
    }

    /// @notice S1: a proof made for last year's action is refused once the year has turned, and an account's credential
    ///         ends exactly with its year: valid one second before, gone at the second.
    function test_stranger_S1_theYearBoundary() public {
        uint64 end = _end();
        uint256 oldEpoch = _epoch();
        uint64 farExpiry = uint64(block.timestamp + 3 * 365 days);
        _issue(alice, 100, farExpiry, oldEpoch);
        _issue(bob, 101, farExpiry, oldEpoch);
        _prove(stranger, alice, 100, farExpiry);
        assertEq(reg.humanUntil(alice), end, "the credential outlives its year");
        vm.warp(end - 1);
        assertTrue(reg.hasValidCredential(alice, human), "the credential ended early");
        vm.warp(end);
        assertFalse(reg.hasValidCredential(alice, human), "the credential outlived its year by a second");
        // Bob's proof, made for the old year's action, is refused in the new year.
        vm.expectRevert(FakeWorldID.InvalidProof.selector);
        _prove(stranger, bob, 101, farExpiry);
        assertFalse(reg.hasValidCredential(bob, human));
        // Made for the new year it works.
        _issue(bob, 102, farExpiry, _epoch());
        _prove(stranger, bob, 102, farExpiry);
        assertEq(reg.humanUntil(bob), end + reg.EPOCH());
    }

    /// @notice S1: the proof's own expiry bounds the credential: at or below now it is refused, below the end of the year
    ///         it is what counts, at or above the end of the year the end counts.
    function testFuzz_stranger_S1_expiryAtBelowAndAboveTheEnd(uint64 exp) public {
        uint64 end = _end();
        exp = uint64(bound(exp, block.timestamp - 10 days, uint256(end) + 10 days));
        _issue(alice, 100, exp, _epoch());
        if (exp <= block.timestamp) {
            vm.expectRevert(WorldHumanRegistry.ProofExpired.selector);
            _prove(stranger, alice, 100, exp);
            assertEq(reg.humanUntil(alice), 0);
            assertFalse(reg.nullifierUsed(100), "an expired proof burned its nullifier");
            return;
        }
        _prove(stranger, alice, 100, exp);
        assertEq(reg.humanUntil(alice), exp < end ? exp : end, "the credential is not min(expiry, end of year)");
        assertLe(reg.humanUntil(alice), end);
        assertGt(reg.humanUntil(alice), block.timestamp);
    }

    /// @notice S1: the exact expiry edges: now is refused, one second later counts for one second, the end of the year is
    ///         taken whole, and one second past it is cut back to the end.
    function test_stranger_S1_expiryEdges() public {
        uint64 end = _end();
        uint64 nowTs = uint64(block.timestamp);
        _issue(alice, 1, nowTs, _epoch());
        vm.expectRevert(WorldHumanRegistry.ProofExpired.selector);
        _prove(stranger, alice, 1, nowTs);
        _issue(alice, 2, nowTs + 1, _epoch());
        _prove(stranger, alice, 2, nowTs + 1);
        assertEq(reg.humanUntil(alice), nowTs + 1);
        assertTrue(reg.hasValidCredential(alice, human));
        vm.warp(nowTs + 1);
        assertFalse(reg.hasValidCredential(alice, human), "valid at its own expiry second");
        vm.warp(nowTs);
        _issue(bob, 3, end, _epoch());
        _prove(stranger, bob, 3, end);
        assertEq(reg.humanUntil(bob), end);
        _issue(stranger, 4, end + 1, _epoch());
        _prove(stranger, stranger, 4, end + 1);
        assertEq(reg.humanUntil(stranger), end, "an expiry past the year end was not cut back");
    }

    /// @notice S1: an expiry near the top of uint64 is cut to the year's end and never overflows.
    function test_stranger_S1_hugeExpiryIsCutToTheYear() public {
        _issue(alice, 1, type(uint64).max, _epoch());
        _prove(stranger, alice, 1, type(uint64).max);
        assertEq(reg.humanUntil(alice), _end());
    }

    /// @notice S1: `humanUntil` never goes down: a later proof with a shorter expiry (a second nullifier in the same
    ///         year, or after the first lapsed) leaves the longer time in place.
    function testFuzz_stranger_S1_humanUntilNeverDecreases(uint64 e1, uint64 e2, uint64 e3) public {
        uint64 nowTs = uint64(block.timestamp);
        e1 = uint64(bound(e1, nowTs + 1, nowTs + 3 * 365 days));
        e2 = uint64(bound(e2, nowTs + 1, nowTs + 3 * 365 days));
        e3 = uint64(bound(e3, nowTs + 1, nowTs + 3 * 365 days));
        uint64[3] memory exps = [e1, e2, e3];
        uint64 top;
        for (uint256 i; i < 3; i++) {
            _issue(alice, 10 + i, exps[i], _epoch());
            _prove(stranger, alice, 10 + i, exps[i]);
            uint64 got = reg.humanUntil(alice);
            assertGe(got, top, "humanUntil went down");
            top = got;
        }
    }

    /// @notice S1: a later proof with a shorter expiry (made near the end of the year) cannot lower the time the account
    ///         already has.
    function test_stranger_S1_aLaterShorterProofNeverLowersTheTime() public {
        uint64 end = _end();
        _issue(alice, 1, end, _epoch());
        _prove(alice, alice, 1, end);
        vm.warp(block.timestamp + 20 days);
        uint64 soon = uint64(block.timestamp + 1 days);
        _issue(alice, 2, soon, _epoch());
        _prove(stranger, alice, 2, soon);
        assertEq(reg.humanUntil(alice), end, "a shorter proof lowered the time");
    }

    /// @notice S1: only the Proof of Human id is answered true, for any other id, any account, any time; and an account
    ///         never proven is never true.
    function testFuzz_stranger_S1_onlyTheHumanIdIsTrue(bytes32 anyId, address who) public {
        vm.assume(anyId != human);
        _issue(alice, 1, _end(), _epoch());
        _prove(stranger, alice, 1, _end());
        assertTrue(reg.hasValidCredential(alice, human));
        assertFalse(reg.hasValidCredential(alice, anyId), "another credential id answered true");
        if (who != alice) assertFalse(reg.hasValidCredential(who, human), "an unproven account is human");
        assertFalse(reg.hasValidCredential(who, anyId));
    }

    /// @notice S1: the registry has no owner and no setter: it answers every public read the same for any caller, and
    ///         the only state change reachable is `prove`.
    function testFuzz_stranger_S1_readsDoNotDependOnTheCaller(address who) public {
        vm.assume(who != alice);
        _issue(alice, 1, _end(), _epoch());
        _prove(stranger, alice, 1, _end());
        vm.prank(who);
        assertTrue(reg.hasValidCredential(alice, human));
        vm.prank(who);
        assertEq(reg.humanUntil(alice), _end());
    }
}
