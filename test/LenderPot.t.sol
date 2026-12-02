// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {LenderPot} from "../src/helpers/LenderPot.sol";
import {IHuman} from "../src/interfaces/IHuman.sol";

contract Humans is IHuman {
    mapping(address => bool) public yes;

    function set(address a, bool v) external {
        yes[a] = v;
    }

    function isHuman(address a) external view returns (bool) {
        return yes[a];
    }
}

/// A vault whose transferFrom calls back into the pot first, as a hostile vault token would.
contract ReenteringVault is MockERC20 {
    address public target;
    bytes public data;

    constructor() MockERC20("Vault", "VLT", 18) {}

    function arm(address target_, bytes calldata data_) external {
        (target, data) = (target_, data_);
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (target != address(0)) {
            (bool ok, bytes memory r) = target.call(data);
            if (!ok) {
                assembly ("memory-safe") {
                    revert(add(r, 32), mload(r))
                }
            }
        }
        return super.transferFrom(from, to, amount);
    }
}

/// Makes several of the pot's locked calls inside ONE call, as a contract or a wallet's batch would.
contract PotBatcher {
    function splitStakeWithdraw(LenderPot pot, IERC20 vault, uint256 amount) external returns (uint256 fresh) {
        vault.approve(address(pot), amount);
        fresh = pot.split();
        pot.stake(amount);
        pot.withdraw(amount);
    }

    function stake(LenderPot pot, IERC20 vault, uint256 amount) external {
        vault.approve(address(pot), amount);
        pot.stake(amount);
    }

    function claimThenWithdrawTwice(LenderPot pot, uint256 amount) external returns (uint256 claimed) {
        claimed = pot.claim();
        pot.withdraw(amount / 2);
        pot.withdraw(amount - amount / 2);
    }
}

/// @notice LenderPot from the outside: the fee a vault pays it is split 90/10 and the 10 reaches only verified stakers.
contract LenderPotTest is Test {
    MockERC20 vault;
    Humans humans;
    LenderPot pot;
    address constant OWNER_A = address(0xA121);
    address constant OWNER_B = address(0x19E5);
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address eve = makeAddr("eve");

    function setUp() public {
        vm.chainId(4663);
        vault = new MockERC20("Vault", "VLT", 18);
        humans = new Humans();
        address[] memory o = new address[](2);
        (o[0], o[1]) = (OWNER_A, OWNER_B);
        uint16[] memory b = new uint16[](2);
        (b[0], b[1]) = (4500, 4500);
        pot = new LenderPot(IERC20(address(vault)), humans, o, b);
        humans.set(alice, true);
        humans.set(bob, true);
        for (uint256 i; i < 3; ++i) {
            address w = [alice, bob, eve][i];
            vault.mint(w, 1000e18);
            vm.prank(w);
            vault.approve(address(pot), type(uint256).max);
        }
    }

    function _fee(uint256 amount) internal {
        vault.mint(address(pot), amount); // the vault mints its fee to its fee receiver
    }

    function test_ownersGetNineTenthsAndThePotOneTenth() public {
        _fee(1000e18);
        pot.split();
        assertEq(vault.balanceOf(OWNER_A), 450e18);
        assertEq(vault.balanceOf(OWNER_B), 450e18);
        assertEq(pot.potHeld(), 100e18);
    }

    function test_onlyAHumanCanStake() public {
        vm.prank(eve);
        vm.expectRevert(LenderPot.NotHuman.selector);
        pot.stake(1e18);
    }

    function test_theTenthReachesStakersOverTheStream() public {
        vm.prank(alice);
        pot.stake(300e18);
        vm.prank(bob);
        pot.stake(100e18);
        _fee(1000e18);
        pot.split();
        skip(pot.STREAM());
        vm.prank(alice);
        uint256 a = pot.claim();
        vm.prank(bob);
        uint256 b = pot.claim();
        assertApproxEqAbs(a, 75e18, 1e12); // three quarters of the 100
        assertApproxEqAbs(b, 25e18, 1e12);
        assertLe(a + b, 100e18);
    }

    function test_aLateFlashStakerGetsOnlyItsSeconds() public {
        vm.prank(alice);
        pot.stake(100e18);
        _fee(1000e18);
        pot.split();
        skip(pot.STREAM() - 1);
        vm.prank(bob);
        pot.stake(100e18);
        skip(1);
        vm.prank(bob);
        uint256 b = pot.claim();
        assertLt(b, 1e15); // half of one second of a 7-day stream of 100
    }

    /// @notice Anyone may call split with a dust fee. That must not restart the stream: a stranger sending one unit and
    ///         splitting every hour for a week must not hold the stakers' pot back past the stream's end.
    function test_dustSplitsDoNotHoldThePotBack() public {
        vm.prank(alice);
        pot.stake(100e18);
        _fee(1000e18);
        pot.split(); // 100e18 to the pot, streamed until now + STREAM
        uint256 end = pot.streamEnd();
        for (uint256 i; i < 168; ++i) {
            skip(1 hours);
            _fee(1); // the stranger's one unit
            pot.split();
        }
        skip(end + 1 hours - block.timestamp);
        vm.prank(alice);
        assertGe(pot.claim(), 100e18 - 1e12); // the whole pot, less rounding
    }

    function test_nothingIsPaidToNobody() public {
        _fee(1000e18);
        pot.split(); // nobody stakes for three days: the stream waits
        skip(3 days);
        vm.prank(alice);
        pot.stake(1e18);
        skip(pot.STREAM());
        vm.prank(alice);
        assertApproxEqAbs(pot.claim(), 100e18, 1e12);
    }

    function test_aStakeIsNeverTrapped() public {
        vm.prank(alice);
        pot.stake(50e18);
        humans.set(alice, false); // her check lapses
        vm.prank(alice);
        pot.withdraw(50e18);
        assertEq(vault.balanceOf(alice), 1000e18);
    }

    function test_stakesAreNeverSplit() public {
        vm.prank(alice);
        pot.stake(500e18);
        vm.expectRevert(LenderPot.NothingIn.selector);
        pot.split();
        assertEq(vault.balanceOf(OWNER_A), 0);
    }

    function test_badOwnerListsAreRefused() public {
        address[] memory o = new address[](2);
        (o[0], o[1]) = (OWNER_A, OWNER_B);
        uint16[] memory b = new uint16[](2);
        (b[0], b[1]) = (5000, 4500); // 9500: more than nine tenths
        vm.expectRevert(LenderPot.BadOwners.selector);
        new LenderPot(IERC20(address(vault)), humans, o, b);
        (b[0], b[1]) = (4500, 4500);
        o[1] = OWNER_A;
        vm.expectRevert(LenderPot.BadOwners.selector);
        new LenderPot(IERC20(address(vault)), humans, o, b);
    }

    /// @notice Whatever the fees, stakes and times: owners never get more than nine tenths, everything paid out is
    ///         backed, and every staker can always take its stake back.
    function testFuzz_neverMoreThanNineTenthsAndAlwaysBacked(
        uint96 f1,
        uint96 f2,
        uint64 sa,
        uint64 sb,
        uint32 t1,
        uint32 t2
    ) public {
        uint256 fee1 = bound(f1, 1, 1e24);
        uint256 fee2 = bound(f2, 1, 1e24);
        uint256 stA = bound(sa, 1, 1000e18);
        uint256 stB = bound(sb, 1, 1000e18);
        vm.prank(alice);
        pot.stake(stA);
        _fee(fee1);
        pot.split();
        skip(bound(t1, 0, 30 days));
        vm.prank(bob);
        pot.stake(stB);
        _fee(fee2);
        pot.split();
        skip(bound(t2, 0, 30 days));
        uint256 owners = vault.balanceOf(OWNER_A) + vault.balanceOf(OWNER_B);
        assertLe(owners * 10, (fee1 + fee2) * 9);
        assertLe(pot.earned(alice) + pot.earned(bob), pot.potHeld());
        vm.prank(alice);
        pot.withdraw(stA);
        vm.prank(bob);
        pot.withdraw(stB);
        if (pot.earned(alice) > 0) {
            vm.prank(alice);
            pot.claim();
        }
        if (pot.earned(bob) > 0) {
            vm.prank(bob);
            pot.claim();
        }
        assertEq(pot.totalStaked(), 0);
        assertGe(vault.balanceOf(address(pot)), pot.potHeld());
    }

    function _list(uint256 n, uint16 each) internal pure returns (address[] memory o, uint16[] memory b) {
        o = new address[](n);
        b = new uint16[](n);
        for (uint256 i; i < n; ++i) {
            (o[i], b[i]) = (address(uint160(0x1000 + i)), each);
        }
    }

    /// Every way a list can be wrong is refused, each on its own; the edges that are right are taken.
    function test_constructor_refusesEachBadInput_andTakesTheEdges() public {
        (address[] memory o, uint16[] memory b) = _list(2, 4500);
        vm.expectRevert(LenderPot.BadOwners.selector);
        new LenderPot(IERC20(address(0xBEEF)), humans, o, b); // a vault with no code
        vm.expectRevert(LenderPot.BadOwners.selector);
        new LenderPot(IERC20(address(vault)), IHuman(address(0xBEEF)), o, b); // a human check with no code
        (address[] memory none, uint16[] memory noBps) = _list(0, 0);
        vm.expectRevert(LenderPot.BadOwners.selector);
        new LenderPot(IERC20(address(vault)), humans, none, noBps); // nobody
        (address[] memory nine, uint16[] memory nineBps) = _list(9, 1000);
        vm.expectRevert(LenderPot.BadOwners.selector);
        new LenderPot(IERC20(address(vault)), humans, nine, nineBps); // past MAX_OWNERS, even adding up to 9000
        uint16[] memory one = new uint16[](1);
        one[0] = 9000;
        vm.expectRevert(LenderPot.BadOwners.selector);
        new LenderPot(IERC20(address(vault)), humans, o, one); // two owners, one weight
        o[0] = address(0);
        vm.expectRevert(LenderPot.BadOwners.selector);
        new LenderPot(IERC20(address(vault)), humans, o, b); // a zero owner
        o[0] = OWNER_A;
        (b[0], b[1]) = (0, 9000);
        vm.expectRevert(LenderPot.BadOwners.selector);
        new LenderPot(IERC20(address(vault)), humans, o, b); // a zero weight
        (b[0], b[1]) = (4500, 4499);
        vm.expectRevert(LenderPot.BadOwners.selector);
        new LenderPot(IERC20(address(vault)), humans, o, b); // short of nine tenths
        (address[] memory eight, uint16[] memory eightBps) = _list(8, 1125);
        LenderPot full = new LenderPot(IERC20(address(vault)), humans, eight, eightBps); // MAX_OWNERS exactly
        (address[] memory got, uint16[] memory gotBps) = full.owners();
        assertEq(got.length, 8);
        assertEq(got[7], eight[7]);
        assertEq(gotBps[7], 1125);
        address[] memory single = new address[](1);
        single[0] = OWNER_A;
        new LenderPot(IERC20(address(vault)), humans, single, one); // one owner with all nine tenths
    }

    function test_owners_readsTheListAndWeights() public view {
        (address[] memory o, uint16[] memory b) = pot.owners();
        assertEq(o.length, 2);
        assertEq(o[0], OWNER_A);
        assertEq(o[1], OWNER_B);
        assertEq(b[0], 4500);
        assertEq(b[1], 4500);
    }

    /// unsplit is only the fee that arrived since the last split: never a stake, never the pot's held part.
    function test_unsplit_isOnlyTheFreshFee() public {
        vm.prank(alice);
        pot.stake(200e18);
        assertEq(pot.unsplit(), 0);
        _fee(70e18);
        assertEq(pot.unsplit(), 70e18);
        assertEq(pot.split(), 70e18);
        assertEq(pot.unsplit(), 0);
        assertEq(pot.potHeld(), 7e18);
    }

    function test_nothingIn_andTooMuch_areRefused() public {
        vm.startPrank(alice);
        vm.expectRevert(LenderPot.NothingIn.selector);
        pot.stake(0);
        vm.expectRevert(LenderPot.NothingIn.selector);
        pot.withdraw(0);
        pot.stake(5e18);
        vm.expectRevert(LenderPot.TooMuch.selector);
        pot.withdraw(5e18 + 1);
        vm.expectRevert(LenderPot.NothingIn.selector);
        pot.claim(); // staked, but nothing paid yet
        pot.withdraw(5e18); // exactly the stake is fine
        vm.stopPrank();
        assertEq(pot.stakeOf(alice), 0);
    }

    /// A vault that calls back into the pot mid-call finds it locked, for each locked function.
    function test_reentry_isRefused() public {
        ReenteringVault rv = new ReenteringVault();
        (address[] memory o, uint16[] memory b) = _list(2, 4500);
        LenderPot p2 = new LenderPot(IERC20(address(rv)), humans, o, b);
        rv.mint(alice, 10e18);
        vm.prank(alice);
        rv.approve(address(p2), type(uint256).max);
        rv.arm(address(p2), abi.encodeCall(LenderPot.split, ()));
        vm.prank(alice);
        vm.expectRevert(LenderPot.Busy.selector);
        p2.stake(1e18);
        rv.arm(address(p2), abi.encodeCall(LenderPot.claim, ()));
        vm.prank(alice);
        vm.expectRevert(LenderPot.Busy.selector);
        p2.stake(1e18);
        rv.arm(address(p2), abi.encodeCall(LenderPot.withdraw, (1)));
        vm.prank(alice);
        vm.expectRevert(LenderPot.Busy.selector);
        p2.stake(1e18);
        rv.arm(address(p2), abi.encodeCall(LenderPot.stake, (1)));
        vm.prank(alice);
        vm.expectRevert(LenderPot.Busy.selector);
        p2.stake(1e18);
        rv.arm(address(0), "");
        vm.prank(alice);
        p2.stake(1e18); // unarmed, the same call goes through
        assertEq(p2.stakeOf(alice), 1e18);
    }

    // ── found untested by the mutation run of 2026-12-01 (script/mutate-lending.sh LenderPot): each test below fails on at
    //    least one mutant that every earlier test let through ──

    /// @notice The lock is let go when a call ends: a contract may make one locked call after another in the same
    ///         transaction. The lock lives in transient storage, so only calls inside ONE transaction can meet a lock
    ///         that was never let go.
    function test_lockedCallsOneAfterAnotherInOneTransaction_allGoThrough() public {
        PotBatcher batch = new PotBatcher();
        humans.set(address(batch), true);
        vault.mint(address(batch), 8e18);
        _fee(100e18);
        uint256 fresh = batch.splitStakeWithdraw(pot, IERC20(address(vault)), 8e18); // split, then stake, then withdraw
        assertEq(fresh, 100e18);
        assertEq(pot.stakeOf(address(batch)), 0);
        assertEq(vault.balanceOf(address(batch)), 8e18);
        batch.stake(pot, IERC20(address(vault)), 8e18);
        skip(1 days);
        uint256 claimed = batch.claimThenWithdrawTwice(pot, 8e18); // claim, then withdraw, then withdraw
        assertGt(claimed, 0);
        assertEq(pot.stakeOf(address(batch)), 0);
        assertEq(vault.balanceOf(address(batch)), 8e18 + claimed);
    }

    /// @notice A second fee while a stream runs: what is left and the new tenth pay out together, over a time weighted
    ///         between "what was left of the week" and "a fresh week", to the second.
    function test_aSecondFeeMidStream_blendsTheTwoStreamsExactly() public {
        vm.warp(1_800_000_000);
        vm.prank(alice);
        pot.stake(100e18);
        _fee(1000e18);
        pot.split(); // 100e18 to the pot over a week
        uint256 week = pot.STREAM();
        assertEq(pot.streamEnd(), block.timestamp + week);
        assertEq(pot.rate(), 100e18 * 1e18 / week);
        skip(2 days);
        uint256 remaining = pot.streamEnd() - block.timestamp;
        assertEq(remaining, 5 days);
        uint256 left = remaining * pot.rate() / 1e18;
        _fee(500e18);
        pot.split(); // 50e18 more to the pot
        uint256 total = 50e18 + left;
        uint256 lasts = (left * remaining + 50e18 * week) / total;
        assertEq(pot.streamEnd(), block.timestamp + lasts);
        assertEq(pot.rate(), total * 1e18 / lasts);
        assertGt(lasts, remaining); // longer than what was left alone
        assertLt(lasts, week); // shorter than a fresh week
        assertEq(pot.potHeld(), 150e18);
    }

    /// @notice Adding to a stake or taking some out settles what was earned first: it neither rewrites the past nor
    ///         loses it. Two stakers, so a wrong share shows.
    function test_changingAStakeKeepsWhatWasEarned() public {
        vm.prank(alice);
        pot.stake(100e18);
        vm.prank(bob);
        pot.stake(100e18);
        _fee(1000e18);
        pot.split();
        skip(1 days);
        uint256 a = pot.earned(alice);
        uint256 b = pot.earned(bob);
        assertGt(a, 0);
        assertEq(a, b);
        vm.prank(alice);
        pot.stake(300e18); // alice now holds four fifths
        assertEq(pot.earned(alice), a, "a top-up does not rewrite the past");
        vm.prank(bob);
        pot.withdraw(50e18); // bob takes half out
        assertEq(pot.earned(bob), b, "a withdrawal does not lose what was earned");
        skip(1 days);
        // from here alice holds 400 of 450 and bob 50 of 450
        uint256 day = 1 days * pot.rate() / 1e18;
        assertApproxEqAbs(pot.earned(alice) - a, day * 400 / 450, 1e6);
        assertApproxEqAbs(pot.earned(bob) - b, day * 50 / 450, 1e6);
    }

    /// @notice A claim reaches the staker's wallet, comes out of the pot, and is paid once.
    function test_aClaimPaysTheStakerExactlyOnce() public {
        vm.prank(alice);
        pot.stake(100e18);
        _fee(1000e18);
        pot.split();
        skip(3 days);
        uint256 owed = pot.earned(alice);
        assertGt(owed, 0);
        uint256 wallet = vault.balanceOf(alice);
        uint256 inPot = vault.balanceOf(address(pot));
        uint256 heldBefore = pot.potHeld();
        vm.prank(alice);
        uint256 paid = pot.claim();
        assertEq(paid, owed);
        assertEq(vault.balanceOf(alice), wallet + paid, "the claim reached the staker's wallet");
        assertEq(vault.balanceOf(address(pot)), inPot - paid);
        assertEq(pot.potHeld(), heldBefore - paid);
        assertEq(pot.earned(alice), 0);
        assertEq(pot.earned_(alice), 0);
        vm.prank(alice);
        vm.expectRevert(LenderPot.NothingIn.selector);
        pot.claim(); // the same second: nothing more to pay
    }

    /// @notice While nobody is staked the stream waits, to the second, and reading what an account earned answers 0 (it
    ///         does not divide by the nothing that is staked). The first staker meets the whole week; a pot left empty
    ///         mid-stream keeps exactly what was left for whoever comes next.
    function test_theStreamWaitsToTheSecondWhileNobodyIsStaked() public {
        vm.warp(1_800_000_000);
        _fee(1000e18);
        pot.split();
        uint256 week = pot.STREAM();
        assertEq(pot.streamEnd(), block.timestamp + week);
        skip(3 days);
        assertEq(pot.totalStaked(), 0);
        assertEq(pot.earned(alice), 0); // a stream is running and nobody is staked
        vm.prank(alice);
        pot.stake(100e18);
        assertEq(pot.streamEnd(), block.timestamp + week, "the whole week is still ahead of the first staker");
        assertEq(pot.lastUpdate(), block.timestamp);
        skip(2 days);
        vm.prank(alice);
        pot.withdraw(100e18); // everyone leaves with five days of the stream left
        assertEq(pot.streamEnd(), block.timestamp + 5 days);
        skip(4 days);
        vm.prank(bob);
        pot.stake(100e18);
        assertEq(pot.streamEnd(), block.timestamp + 5 days, "the five days waited for the next staker");
        skip(5 days);
        vm.prank(alice);
        uint256 a = pot.claim();
        vm.prank(bob);
        uint256 b = pot.claim();
        assertApproxEqAbs(a, uint256(100e18) * 2 / 7, 1e12);
        assertApproxEqAbs(b, uint256(100e18) * 5 / 7, 1e12);
        assertLe(a + b, 100e18);
    }

    /// @notice A split settles nobody: it keeps no book for the zero address.
    function test_aSplitKeepsNoBookForTheZeroAddress() public {
        vm.prank(alice);
        pot.stake(100e18);
        _fee(1000e18);
        pot.split();
        skip(2 days);
        _fee(1000e18);
        pot.split();
        assertGt(pot.perShare(), 0);
        assertEq(pot.perSharePaid(address(0)), 0);
        assertEq(pot.earned_(address(0)), 0);
    }
}
