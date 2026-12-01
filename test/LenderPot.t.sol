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
    function testFuzz_neverMoreThanNineTenthsAndAlwaysBacked(uint96 f1, uint96 f2, uint64 sa, uint64 sb, uint32 t1, uint32 t2)
        public
    {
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
        for (uint256 i; i < n; ++i) (o[i], b[i]) = (address(uint160(0x1000 + i)), each);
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
}
